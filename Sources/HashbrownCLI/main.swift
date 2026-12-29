import Foundation
#if canImport(HashbrownCore)
import HashbrownCore
#endif

// The `hashbrown` command: what the app knows about Markdown, for scripts and coding agents.
// Output is plain text for people and --json for programs. Exit status: 0 fine, 1 problems found, 2 misuse.

let usage = """
hashbrown: Markdown for the Mac, from the command line

  hashbrown open <file> [--heading <text>]     Show a file in Hashbrown, at a heading if one is named
                 [--line <n>]                  or at a line (also written file.md:120 or file.md#L120),
                 [--from <name>] [--model <m>] in the From agents window, under who sent it;
                 [--link]                      --link prints the hashbrown:// link and opens nothing
  hashbrown check <path>... [--web] [--json]   Find links that lead nowhere, in files or whole folders
  hashbrown outline <file> [--json]            List a file's headings, with their levels, lines and anchors
  hashbrown comments <file> [--json]           List comments in a file, answer one, or resolve it
                     [--reply <ID> <text> [--by <name>]]
                     [--resolve <ID>]
  hashbrown chat <file> [--json]               Read the chat about a file, or answer the person in Hashbrown;
                 [--reply <text> [--by <name>]] --reply - reads the answer from standard input
  hashbrown pdf <file> [-o <out.pdf>]          Export a file as a PDF
  hashbrown html <file> [-o <out.html>]        Export Markdown to a new HTML file
  hashbrown workspaces [--json]                List the workspaces saved in Hashbrown: names, folders, hidden folders
  hashbrown theme guide                        Print the offline guide to making a theme
  hashbrown theme example                      Print the Harbor theme as JSON
  hashbrown theme check <file> [--json]        Validate a theme without importing it
  hashbrown --version

check looks at links to files, pictures and #headings without leaving this Mac; --web also asks each web
address's server. It exits 1 when a link leads nowhere, so it can gate a commit or a CI job.
"""

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(2)
}

func printJSON(_ value: Any) {
    let data = (try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data("[]".utf8)
    print(String(decoding: data, as: UTF8.self))
}

func fileURL(_ path: String) -> URL {
    URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
}

func read(_ url: URL) -> String {
    guard let data = try? Data(contentsOf: url) else { fail("hashbrown: can't read \(url.path)") }
    return FilePrep.decode(data)
}

/// The first line that mentions `needle`, counted from 1.
func line(of needle: String, in text: String) -> Int? {
    guard !needle.isEmpty else { return nil }
    return text.components(separatedBy: "\n").firstIndex { $0.contains(needle) }.map { $0 + 1 }
}

var arguments = Array(CommandLine.arguments.dropFirst())
/// Takes a flag out of the arguments, with its value if it has one.
func flag(_ names: String..., value: Bool = false) -> String? {
    guard let index = arguments.firstIndex(where: names.contains) else { return nil }
    arguments.remove(at: index)
    guard value else { return "" }
    guard index < arguments.count else { fail("hashbrown: \(names[0]) needs a value") }
    return arguments.remove(at: index)
}

/// Takes a two-value flag (`--reply <ID> <text>`) out of the arguments.
func flagPair(_ name: String) -> (String, String)? {
    guard let index = arguments.firstIndex(of: name) else { return nil }
    arguments.remove(at: index)
    guard index + 1 < arguments.count else { fail("hashbrown: \(name) needs an ID and text") }
    let first = arguments.remove(at: index)
    let second = arguments.remove(at: index)
    return (first, second)
}

func readExactUTF8(_ url: URL) -> String {
    guard let data = try? Data(contentsOf: url) else { fail("hashbrown: can't read \(url.path)") }
    // Decoded this way a byte-order mark stays in the text; `String(data:encoding:)` drops it.
    let text = String(decoding: data, as: UTF8.self)
    guard Data(text.utf8) == data else { fail("hashbrown comments: \(url.path) isn't UTF-8") }
    return text
}

/// Puts `text` in place of the file's in one step, keeping its permissions, extended attributes (Finder tags) and,
/// for a link, the link: a plain atomic write left the attributes behind.
func writeExactUTF8(_ text: String, to url: URL) {
    let target = url.resolvingSymlinksInPath()
    do {
        let folder = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: target, create: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let written = folder.appendingPathComponent(target.lastPathComponent)
        try Data(text.utf8).write(to: written)
        _ = try FileManager.default.replaceItemAt(target, withItemAt: written)
    } catch {
        fail("hashbrown comments: couldn't write \(target.path): \(error.localizedDescription)")
    }
}

/// The argv of each process above this one, nearest first: the shell, then the agent that ran it, and so on up.
func ancestors(limit: Int = 12) -> [[String]] {
    func parent(of pid: pid_t) -> pid_t? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&name, 4, &info, &size, nil, 0) == 0, size > 0, info.kp_eproc.e_ppid > 1 else { return nil }
        return info.kp_eproc.e_ppid
    }
    // KERN_PROCARGS2: argc, the program's path, padding, then argc strings, each ended by a zero.
    func argv(of pid: pid_t) -> [String] {
        var name: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&name, 3, nil, &size, nil, 0) == 0, size > 4 else { return [] }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctl(&name, 3, &bytes, &size, nil, 0) == 0, size > 4 else { return [] }
        let count = bytes.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        var index = 4
        while index < size, bytes[index] != 0 { index += 1 }
        while index < size, bytes[index] == 0 { index += 1 }
        var found: [String] = []
        while found.count < count, index < size {
            let start = index
            while index < size, bytes[index] != 0 { index += 1 }
            found.append(String(decoding: bytes[start..<index], as: UTF8.self))
            index += 1
        }
        return found
    }
    var found: [[String]] = []
    var pid = getpid()
    while found.count < limit, let next = parent(of: pid) {
        found.append(argv(of: next))
        pid = next
    }
    return found
}

/// What `rex` answers. Asked for two seconds at most: `open` never waits on Rex.
func askRex(_ arguments: [String]) -> Data? {
    let rex = Process()
    rex.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    rex.arguments = ["rex"] + arguments
    let out = Pipe()
    rex.standardOutput = out
    rex.standardError = FileHandle.nullDevice
    rex.standardInput = FileHandle.nullDevice
    guard (try? rex.run()) != nil else { return nil }
    // Read on a thread of its own, so a full pipe can't hold Rex up while this waits.
    let done = DispatchSemaphore(value: 0)
    let box = DataBox()
    Thread {
        box.data = out.fileHandleForReading.readDataToEndOfFile()
        done.signal()
    }.start()
    guard done.wait(timeout: .now() + 2) == .success else {
        rex.terminate()
        return nil
    }
    return box.data
}

/// The label of the Rex pane this runs in, from `rex block ls`, which lists every pane of the session.
func paneLabel(_ block: String?) -> String? {
    guard let block, !block.isEmpty, let data = askRex(["block", "ls", "-s", block, "--json"]),
          let listing = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let blocks = listing["blocks"] as? [[String: Any]] else { return nil }
    return blocks.first { $0["block_id"] as? String == block }?["label"] as? String
}

/// What Hashbrown's chat calls the agent in this pane, so its answers have the name it was picked by.
func agentName(_ block: String?) -> String? {
    let label = paneLabel(block)
    guard let block, !block.isEmpty else { return label }
    let ask = { askRex(["block", "call", "-s", block, "-b", block, $0]) }
    guard let status = ask("program_status"), let process = ask("process"), let title = ask("title") else { return label }
    return AgentPane.listed(pane: block, label: label ?? "", status: status, process: process, title: title)?.name ?? label
}

final class DataBox: @unchecked Sendable { var data = Data() }

guard let command = arguments.first else {
    print(usage)
    exit(0)
}
arguments.removeFirst()
let json = flag("--json") != nil

switch command {
case "--help", "-h", "help":
    print(usage)

case "--version", "version":
    // The app's version (Support/Info.plist), and the commit scripts/build.sh recorded in the app this is inside.
    let contents = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent()
    let info = contents.flatMap { NSDictionary(contentsOf: $0.appendingPathComponent("Info.plist")) }
    let version = info?["CFBundleShortVersionString"] as? String ?? "1.3.0"
    print("hashbrown \(version)" + ((info?["HashbrownGitCommit"] as? String).map { " (\($0))" } ?? ""))

case "open":
    let heading = flag("--heading", value: true)
    let from = flag("--from", value: true)
    let model = flag("--model", value: true)
    let printLink = flag("--link") != nil
    var line: Int?
    if let given = flag("--line", value: true) {
        guard let number = Int(given), number > 0 else { fail("hashbrown open: --line takes a line number, counting from 1") }
        line = number
    }
    guard var path = arguments.first else { fail("hashbrown open: which file?") }
    // `notes.md:120` and `notes.md#L120`, as agents cite lines, when there's no file by that whole name.
    if !FileManager.default.fileExists(atPath: fileURL(path).path), let lined = LinkCheck.lineTarget(path), !lined.path.isEmpty {
        path = lined.path
        line = line ?? lined.line
    }
    let file = fileURL(path)
    guard FileManager.default.fileExists(atPath: file.path) else { fail("hashbrown open: no file at \(file.path)") }
    let environment = ProcessInfo.processInfo.environment
    let sender = AgentSender.detect(from: from, model: model, paneLabel: paneLabel(environment["REX_BLOCK"]),
                                    processes: ancestors(), aiAgent: environment["AI_AGENT"])
    // The pane goes with the file, for the chat about it.
    guard let link = OpenLink.url(path: file.path, heading: heading, line: line, sender: sender, pane: environment["REX_BLOCK"]) else { fail("hashbrown open: can't make a link to \(file.path)") }
    if printLink {
        print(link.absoluteString)
        exit(0)
    }
    // Inside the app, this tool is at Hashbrown.app/Contents/Helpers/hashbrown: open with that copy of the app.
    let own = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let open = Process()
    open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    open.arguments = (own.pathExtension == "app" ? ["-a", own.path] : ["-b", AppIdentity.bundle]) + [link.absoluteString]
    do { try open.run() } catch { fail("hashbrown open: \(error.localizedDescription)") }
    open.waitUntilExit()
    exit(open.terminationStatus == 0 ? 0 : 1)

case "check":
    let web = flag("--web") != nil
    guard !arguments.isEmpty else { fail("hashbrown check: which files or folders?") }
    var files: [URL] = []
    for path in arguments {
        let url = fileURL(path)
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) else { fail("hashbrown check: nothing at \(url.path)") }
        files += isFolder.boolValue ? FolderScan.scan(url).files : [url]
    }
    var found: [[String: Any]] = []
    var links = 0
    let wiki = files.count > 1 ? WikiFiles(files) : nil
    for file in files {
        let text = read(file)
        let document = MDDocument.parse(text)
        let all = LinkCheck.links(in: document)
        links += all.count
        var issues = LinkCheck.localIssues(in: document, base: file.deletingLastPathComponent(), wikiFiles: wiki)
        if web { issues += await LinkCheck.checkWeb(all) }
        for issue in issues.sorted(by: { $0.link.block < $1.link.block }) {
            var entry: [String: Any] = ["file": file.path, "text": issue.link.text, "target": issue.link.target, "problem": issue.problem, "image": issue.link.image]
            if let line = line(of: issue.link.target, in: text) { entry["line"] = line }
            found.append(entry)
        }
    }
    if json {
        printJSON(["files": files.count, "links": links, "web": web, "issues": found])
    } else {
        for issue in found {
            let place = (issue["line"] as? Int).map { ":\($0)" } ?? ""
            print("\(issue["file"] ?? "")\(place): [\(issue["text"] ?? "")](\(issue["target"] ?? "")): \(issue["problem"] ?? "")")
        }
        let checked = "\(links) link\(links == 1 ? "" : "s") in \(files.count) file\(files.count == 1 ? "" : "s")"
        print(found.isEmpty ? "\(checked): all lead somewhere\(web ? "" : " (web addresses not asked; add --web)")" : "\(checked): \(found.count) lead\(found.count == 1 ? "s" : "") nowhere")
    }
    exit(found.isEmpty ? 0 : 1)

case "outline":
    guard let path = arguments.first else { fail("hashbrown outline: which file?") }
    let headings: [[String: Any]] = HeadingOutline.entries(read(fileURL(path))).map {
        ["level": $0.level, "title": $0.title, "anchor": $0.anchor, "line": $0.line]
    }
    if json {
        printJSON(headings)
    } else {
        for heading in headings {
            let level = heading["level"] as? Int ?? 1
            print(String(repeating: "  ", count: level - 1) + "\(heading["title"] ?? "")  #\(heading["anchor"] ?? "")")
        }
    }

case "comments":
    let reply = flagPair("--reply")
    let by = flag("--by", value: true)
    let resolveID = flag("--resolve", value: true)
    if reply != nil && resolveID != nil {
        fail("hashbrown comments: use either --reply or --resolve, not both")
    }
    if by != nil && reply == nil {
        fail("hashbrown comments: --by is used with --reply")
    }
    if let unknown = arguments.first(where: { $0.hasPrefix("-") }) {
        fail("hashbrown comments: unknown option “\(unknown)”")
    }
    guard arguments.count == 1, let path = arguments.first else {
        fail(arguments.isEmpty ? "hashbrown comments: which file?" : "hashbrown comments: expected one file")
    }
    let file = fileURL(path)
    if let (id, text) = reply {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { fail("hashbrown comments: reply text is empty") }
        let author = (by?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? NSUserName()
        let original = readExactUTF8(file)
        guard let updated = MarkdownComments.reply(in: original, id: id, text: trimmed, author: author) else {
            FileHandle.standardError.write(Data("hashbrown comments: no comment with ID \(id)\n".utf8))
            exit(1)
        }
        writeExactUTF8(updated, to: file)
        if json {
            printJSON(["action": "reply", "author": author, "file": file.path, "id": id])
        } else {
            print("Replied to \(id) in \(file.path)")
        }
    } else if let id = resolveID {
        let original = readExactUTF8(file)
        guard let updated = MarkdownComments.resolve(in: original, id: id) else {
            FileHandle.standardError.write(Data("hashbrown comments: no comment with ID \(id)\n".utf8))
            exit(1)
        }
        writeExactUTF8(updated, to: file)
        if json {
            printJSON(["action": "resolve", "file": file.path, "id": id])
        } else {
            print("Resolved \(id) in \(file.path)")
        }
    } else {
        let items = MarkdownComments.comments(in: read(file))
        func status(of item: DocumentComment) -> String {
            if item.hasMarkers && item.hasEntries { return "open" }
            if item.hasMarkers { return "markers-without-lines" }
            return "lines-without-markers"
        }
        if json {
            let encoded: [[String: Any]] = items.map { item in
                var obj: [String: Any] = [
                    "id": item.id,
                    "hasMarkers": item.hasMarkers,
                    "hasEntries": item.hasEntries,
                    "status": status(of: item),
                    "entries": item.entries.map { ["author": $0.author, "date": $0.date, "text": $0.text] }
                ]
                if let words = item.words { obj["words"] = words }
                if let line = item.line { obj["line"] = line }
                return obj
            }
            printJSON(encoded)
        } else if items.isEmpty {
            print("No comments.")
        } else {
            for (index, item) in items.enumerated() {
                if index > 0 { print("") }
                if item.hasMarkers, let line = item.line {
                    let note = item.hasEntries ? "" : "  (markers without lines)"
                    print("\(item.id)  line \(line)  “\(item.words ?? "")”\(note)")
                } else {
                    print("\(item.id)  (lines without markers)")
                }
                for entry in item.entries {
                    let body = entry.text.replacingOccurrences(of: "\n", with: "\n    ")
                    print("  \(entry.author) · \(entry.date) · \(body)")
                }
            }
        }
    }

case "chat":
    let reply = flag("--reply", value: true)
    let by = flag("--by", value: true)
    if by != nil && reply == nil { fail("hashbrown chat: --by is used with --reply") }
    if let unknown = arguments.first(where: { $0.hasPrefix("-") }) { fail("hashbrown chat: unknown option “\(unknown)”") }
    guard arguments.count == 1 else { fail(arguments.isEmpty ? "hashbrown chat: which file?" : "hashbrown chat: expected one file") }
    let path = AgentChat.current(AgentChat.path(fileURL(arguments[0])))
    let messages = AgentChat.messages(path)
    if let reply {
        let text = (reply == "-" ? String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self) : reply)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { fail("hashbrown chat: the answer is empty") }
        // An answer to a file nobody asked about would never be read: a mistyped path is said, not kept.
        guard !messages.isEmpty else {
            FileHandle.standardError.write(Data("hashbrown chat: no chat about \(path)\n".utf8))
            exit(1)
        }
        let environment = ProcessInfo.processInfo.environment
        let sender = AgentSender.detect(from: by, model: nil, paneLabel: agentName(environment["REX_BLOCK"]), processes: ancestors(), aiAgent: environment["AI_AGENT"])
        do { try AgentChat.append(ChatMessage(sender: sender, text: text), to: path) }
        catch { fail("hashbrown chat: couldn't keep the answer: \(error.localizedDescription)") }
        DistributedNotificationCenter.default().postNotificationName(AgentChat.answered, object: path, userInfo: nil, deliverImmediately: true)
        if json { printJSON(["action": "reply", "author": sender.name, "file": path]) } else { print("Answered in Hashbrown, in the chat about \(path)") }
    } else if json {
        printJSON(messages.map { ["author": $0.sender?.name ?? "person", "date": ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: $0.date)), "text": $0.text] })
    } else if messages.isEmpty {
        print("No chat about \(path).")
    } else {
        for message in messages {
            print("\(message.sender?.name ?? "person") · \(ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: message.date))) · \(message.text.replacingOccurrences(of: "\n", with: "\n    "))")
        }
    }

case "theme":
    if arguments.first == "check", arguments.count == 2 {
        do {
            let theme = try ThemeFile(url: fileURL(arguments[1]))
            if json { printJSON(["valid": true, "name": theme.name]) }
            else { print("Valid Hashbrown theme: \(theme.name)") }
        } catch {
            if json { printJSON(["valid": false, "error": error.localizedDescription]) }
            else { FileHandle.standardError.write(Data(("hashbrown theme: \(error.localizedDescription)\n").utf8)) }
            exit(1)
        }
    } else if arguments.isEmpty || arguments == ["guide"] || arguments == ["example"] {
        let name = arguments == ["example"] ? "Harbor.json" : "themes.md"
        #if SWIFT_PACKAGE
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("docs")
        #else
        guard let executable = Bundle.main.executableURL else { fail("hashbrown theme: cannot locate the app") }
        let folder = executable.resolvingSymlinksInPath().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Resources")
        #endif
        print(read(folder.appendingPathComponent(name)), terminator: "")
    } else {
        fail("usage: hashbrown theme guide | example | check <file> [--json]")
    }

case "html":
    let output = flag("-o", "--output", value: true)
    guard arguments.count == 1, !json else { fail("usage: hashbrown html <file.md> [-o <out.html>]") }
    let file = fileURL(arguments[0])
    guard FilePrep.detect(filename: file.lastPathComponent).isMarkdown else {
        fail("hashbrown html: choose a Markdown file")
    }
    let target = output.map(fileURL) ?? file.deletingPathExtension().appendingPathExtension("html")
    guard FilePrep.detect(filename: target.lastPathComponent) == .html else {
        fail("hashbrown html: use an .html or .htm output name")
    }
    do {
        let page = try HTMLExporter.page(markdown: read(file), title: file.deletingPathExtension().lastPathComponent, beside: file)
        try Data(page.utf8).write(to: target, options: .withoutOverwriting)
        print(target.path)
    } catch {
        FileHandle.standardError.write(Data(("hashbrown html: \(error.localizedDescription)\n").utf8))
        exit(1)
    }

case "pdf":
    let output = flag("-o", "--output", value: true)
    guard let path = arguments.first else { fail("hashbrown pdf: which file?") }
    let file = fileURL(path)
    let target = output.map(fileURL) ?? file.deletingPathExtension().appendingPathExtension("pdf")
    let document = PDFExporter.document(text: read(file), filename: file.lastPathComponent, baseURL: file.deletingLastPathComponent())
    guard document.write(to: target) else { fail("hashbrown pdf: couldn't write \(target.path)") }
    print(target.path)

case "workspaces":
    // Read from the app's settings; nothing is changed.
    let saved = Workspace.saved()
    if json {
        printJSON(saved.map { workspace -> [String: Any] in
            ["name": workspace.name ?? "", "folders": workspace.folders.map(\.path), "hidden": workspace.hidden.map(\.path).sorted(),
             "includeJSON": workspace.includeJSON, "includeHTML": workspace.includeHTML]
        })
    } else if saved.isEmpty {
        print("No saved workspaces. In Hashbrown, File › Save Workspace saves a window's folders as one.")
    } else {
        for workspace in saved {
            let lists = [workspace.includeJSON ? "JSON" : nil, workspace.includeHTML ? "HTML" : nil].compactMap { $0 }
            print((workspace.name ?? "") + (lists.isEmpty ? "" : "  (also lists \(lists.joined(separator: " and ")) files)"))
            for folder in workspace.folders { print("  \(folder.path)") }
            for folder in workspace.hidden.map(\.path).sorted() { print("  hidden: \(folder)") }
        }
    }

default:
    fail("hashbrown: unknown command “\(command)”\n\n" + usage)
}
