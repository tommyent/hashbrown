#if APP_CHECKS
import AppKit

extension AppChecks {
    /// Settings → Command Line → Install: a folder Hashbrown can write gets the link at once; one it can't goes to
    /// macOS's administrator dialog (a stand-in here, so no dialog comes up), whose Cancel says it isn't installed and
    /// whose failure hands over the commands to run. The real script, run without privileges, makes a missing folder
    /// and the link with spaces and quotes in every path. Nothing goes on the clipboard.
    static func checkCommandLineInstall() {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("hashbrown cli \(UUID().uuidString)", isDirectory: true).resolvingSymlinksInPath()
        let locked = root.appendingPathComponent("locked", isDirectory: true)
        try? fm.createDirectory(at: locked, withIntermediateDirectories: true)
        try? fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        let oldRun = CommandLineTool.asAdministrator
        defer {
            CommandLineTool.asAdministrator = oldRun
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
            try? fm.removeItem(at: root)
        }
        let tool = root.appendingPathComponent("it's the \"tool\"")
        fm.createFile(atPath: tool.path, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])
        let clipboard = NSPasteboard.general.changeCount

        final class Asked: @unchecked Sendable { var arguments: [[String]] = [] }
        let asked = Asked()
        func install(_ tool: URL, at link: URL, answer: CommandLineTool.Outcome = .done) -> String {
            CommandLineTool.asAdministrator = { asked.arguments.append($0); return answer }
            var said: String?
            Task { said = await CommandLineTool.install(tool, at: link) }
            let end = Date().addingTimeInterval(10)
            while said == nil, Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
            return said ?? "(no answer in 10 s)"
        }
        func target(_ link: URL) -> String? { try? fm.destinationOfSymbolicLink(atPath: link.path) }
        let installed = "Installed. Try `hashbrown --help` in a new Terminal window."

        let missing = install(root.appendingPathComponent("no such tool"), at: root.appendingPathComponent("bin/hashbrown"))
        expect(missing == "This build of Hashbrown doesn’t include the command-line tool." && asked.arguments.isEmpty,
               "cli: a build without the command says so and asks for nothing", missing)

        let open = root.appendingPathComponent("open bin/hashbrown")
        var said = install(tool, at: open)
        expect(said == installed && target(open) == tool.path && asked.arguments.isEmpty,
               "cli: a folder Hashbrown can write gets the link without the dialog", "\(said) \(target(open) ?? "no link") \(asked.arguments)")
        said = install(tool, at: open)
        expect(said == installed && target(open) == tool.path, "cli: installing again replaces the link", said)

        let shut = locked.appendingPathComponent("bin/hashbrown")
        said = install(tool, at: shut)
        expect(said == installed && asked.arguments == [[shut.deletingLastPathComponent().path, tool.path, shut.path]],
               "cli: a folder it can't write goes to the administrator's dialog with the folder, the command and the link",
               "\(said) \(asked.arguments)")
        said = install(tool, at: shut, answer: .cancelled)
        expect(said == "Not installed.", "cli: Cancel in the dialog says it isn't installed", said)
        said = install(tool, at: shut, answer: .failed)
        let quotedTool = "'" + tool.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        expect(said.hasPrefix("macOS didn’t install it.")
               && said.contains("sudo mkdir -p '\(shut.deletingLastPathComponent().path)' && sudo ln -sf \(quotedTool) '\(shut.path)'"),
               "cli: a failed dialog hands over the commands, the paths quoted", said)

        let deep = root.appendingPathComponent("made by it/it's \"deep\"", isDirectory: true)
        let link = deep.appendingPathComponent("hash brown")
        let ran = CommandLineTool.osascript(CommandLineTool.script(privileged: false), [deep.path, tool.path, link.path])
        expect(ran == .done && target(link) == tool.path, "cli: the script makes the missing folder and the link, whatever the names",
               "\(ran) \(target(link) ?? "no link")")
        expect(CommandLineTool.osascript(CommandLineTool.script(privileged: false), [deep.path, tool.path, link.path]) == .done
               && target(link) == tool.path, "cli: the script replaces a link that's there")
        expect(CommandLineTool.osascript(["error number -128"], []) == .cancelled, "cli: a cancelled script reads as Cancel")
        expect(CommandLineTool.osascript(["error \"no\" number 1"], []) == .failed, "cli: another error reads as a failure")
        expect(CommandLineTool.script(privileged: true)[1].hasSuffix(" with administrator privileges")
               && !CommandLineTool.script(privileged: false)[1].contains("administrator"),
               "cli: only the installer's script asks for an administrator")
        expect(NSPasteboard.general.changeCount == clipboard, "cli: nothing goes on the clipboard")
    }
}
#endif
