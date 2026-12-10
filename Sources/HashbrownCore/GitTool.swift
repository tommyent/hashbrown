import Foundation

/// Runs git, to look and never to change anything of the user's.
///
/// A repository's own settings can name programs for git to run (`core.fsmonitor`, a clean or process filter,
/// `gpg.program` with `log.showSignature`, a hook, `core.sshCommand` for a partial clone's lazy fetch). A folder that
/// arrived with its `.git` must not run anything because Hashbrown showed it, nor have anything changed. So git runs
/// inside a sandbox (`confined`) where it can start no program but itself, reach no network and write no file,
/// whatever the repository's config names; the settings below switch off what they can as well, and a git that hangs
/// is stopped. The sandbox is `sandbox-exec`, deprecated by Apple: an interim boundary, kept to `confined` and
/// `profile` so it can be swapped for another.
public enum GitTool {
    /// The git Hashbrown runs: the real file, found outside the sandbox, and checked once to start inside it. Nil
    /// without the developer tools, without `sandbox-exec`, or where the sandbox is refused (inside another).
    static let git: String? = usableGit(environment: ProcessInfo.processInfo.environment)

    /// Whether git can run, in its sandbox.
    public static var available: Bool { git != nil }

    /// The git the developer tools hold, as `xcrun --find git` names it (it follows DEVELOPER_DIR and xcode-select,
    /// a symlinked folder or one with a space in its name), as its real path: the one file the sandbox lets start.
    /// `launcher` runs the check inside something else (the checks' outer sandbox).
    static func usableGit(environment: [String: String], launcher: [String] = []) -> String? {
        // Without the developer tools, /usr/bin/git and xcrun only offer to install them; xcode-select says so quietly.
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/sandbox-exec"),
              execute("/usr/bin/xcode-select", ["-p"], environment: environment, timeout: 10) != nil,
              let found = execute("/usr/bin/xcrun", ["--find", "git"], environment: environment, timeout: 10),
              let real = realpath(String(decoding: found, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines), nil) else { return nil }
        defer { free(real) }
        let git = String(cString: real)
        let (executable, arguments) = confined(git, ["--version"])
        let check = launcher + [executable] + arguments
        return execute(check[0], Array(check.dropFirst()), environment: cleanEnvironment, timeout: 10) != nil ? git : nil
    }

    /// The command that runs `git` with these arguments inside the boundary.
    static func confined(_ git: String, _ arguments: [String]) -> (String, [String]) {
        ("/usr/bin/sandbox-exec", ["-p", profile(git), git] + arguments)
    }

    /// What git may do: read, and nothing else. It can start no program but itself (a filter, an fsmonitor, a hook,
    /// gpg, ssh, another developer tool fail with "Operation not permitted", whatever their names), reach no network,
    /// and write no file (git's reads need none: status leaves the index alone under GIT_OPTIONAL_LOCKS=0), so git
    /// starting git can't change the repository or the disk either.
    static func profile(_ git: String) -> String {
        let quoted = git.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "(version 1)(allow default)(deny network*)(deny process-exec*)(allow process-exec (literal \"\(quoted)\"))"
            + "(deny file-write*)(allow file-write* (literal \"/dev/null\"))"
    }

    /// Settings no repository can change for these commands, each one a program git would otherwise start.
    /// `core.fsmonitor=false` is what stops an fsmonitor script; `hooksPath` alone doesn't. No transport is allowed
    /// (with GIT_ALLOW_PROTOCOL, which git checks first), so a partial clone's missing object is never fetched.
    static let guarded = ["core.fsmonitor=false", "core.hooksPath=/dev/null", "core.pager=cat", "log.showSignature=false",
                          "diff.external=", "status.submoduleSummary=false", "submodule.recurse=false", "protocol.allow=never"]
        .flatMap { ["-c", $0] }
        + ["file", "git", "ssh", "http", "https", "ftp", "ftps", "ext", "fd"].flatMap { ["-c", "protocol.\($0).allow=never"] }

    /// How long a command may take before it's stopped: `log --follow` on a large repository takes seconds,
    /// and a repository on a share that stopped answering would otherwise hold its caller for good.
    public static let timeout: TimeInterval = 20

    /// What a git command printed, or nil if it failed, was stopped, or git isn't there.
    public static func run(_ arguments: [String], in folder: URL, timeout: TimeInterval = timeout) -> Data? {
        guard let git else { return nil }
        var arguments = arguments
        switch arguments.first {
        case "log", "show":
            arguments.insert(contentsOf: ["--no-ext-diff", "--no-textconv"], at: 1)
        case "status":
            // A submodule is a repository of its own: the sidebar asks it separately.
            arguments.insert("--ignore-submodules=all", at: 1)
        default:
            break
        }
        let (executable, confinedArguments) = confined(git, ["-C", folder.path] + guarded + arguments)
        return execute(executable, confinedArguments, environment: cleanEnvironment, timeout: timeout)
    }

    /// The app's environment without the variables that steer git (`GIT_DIR`, `GIT_EXTERNAL_DIFF`, …): a
    /// launch from a shell mustn't point these commands at another repository or program.
    static var cleanEnvironment: [String: String] {
        var environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
        // Looking must never hold the repository's lock: someone may be committing in it right now.
        environment["GIT_OPTIONAL_LOCKS"] = "0"
        // No transport at all: an empty allow-list, which git (2.39 too) checks before any protocol's own setting.
        environment["GIT_ALLOW_PROTOCOL"] = ""
        // A partial clone's missing object stays missing (git 2.44 and later).
        environment["GIT_NO_LAZY_FETCH"] = "1"
        return environment
    }

    /// What a program printed, or nil if it failed or didn't finish in time. One deadline covers both its output
    /// ending and the program exiting: a program can close its output and go on running.
    static func execute(_ executable: String, _ arguments: [String], environment: [String: String], timeout: TimeInterval) -> Data? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        guard (try? process.run()) != nil else { return nil }
        let deadline = DispatchTime.now() + timeout
        // Read while it writes, or a long output fills the pipe and it waits on it. On a thread of its own: callers
        // wait here from many tasks at once (a workspace's folders scanned together), and a reader queued behind
        // them on the shared pool never ran, so each command ended at its timeout with nothing (2026-12-09).
        let output = Output()
        let read = DispatchSemaphore(value: 0)
        Thread {
            output.data = pipe.fileHandleForReading.readDataToEndOfFile()
            read.signal()
        }.start()
        guard read.wait(timeout: deadline) == .success, exited.wait(timeout: deadline) == .success else {
            // It leads a process group of its own (Process starts it so): this stops what it started too, which
            // could otherwise keep the pipe open.
            kill(-process.processIdentifier, SIGKILL)
            process.terminate()
            _ = read.wait(timeout: .now() + 2)
            return nil
        }
        return process.terminationStatus == 0 ? output.data : nil
    }

    private final class Output: @unchecked Sendable {
        var data = Data()
    }
}
