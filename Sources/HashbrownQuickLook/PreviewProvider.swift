import Foundation
import PDFKit
import QuickLookUI

@objc(PreviewProvider)
final class PreviewProvider: QLPreviewProvider, QLPreviewingController {
    func providePreview(for request: QLFilePreviewRequest, completionHandler handler: @escaping (QLPreviewReply?, Error?) -> Void) {
        let url = request.fileURL
        let ext = url.pathExtension.lowercased()
        if !QuickLookGate.allows(extension: ext) {
            let reply = QLPreviewReply(dataOfContentType: .plainText, contentSize: CGSize(width: 680, height: 800)) { _ in
                (try? Data(contentsOf: url)) ?? Data()
            }
            handler(reply, nil)
            return
        }
        let reply = QLPreviewReply(forPDFWithPageSize: PDFExporter.pageSize) { _ in
            let data = (try? Data(contentsOf: url)) ?? Data()
            let prepared = FilePrep.prepare(data: data, filename: url.lastPathComponent)
            return PDFExporter.document(prepared: prepared, baseURL: url.deletingLastPathComponent(), theme: QuickLookGate.theme, quickLook: true)
        }
        handler(reply, nil)
    }
}

enum QuickLookGate {
    static func allows(extension ext: String) -> Bool {
        let settings = load().compactMapValues { $0 as? Bool }
        switch ext {
        case "md", "markdown", "mdown", "mkd", "mkdn":
            return settings["markdown"] ?? true
        case "qmd":
            return settings["quarto"] ?? true
        case "json":
            return settings["json"] ?? true
        case "yaml", "yml":
            return settings["yaml"] ?? true
        case "csv":
            return settings["csv"] ?? true
        default:
            return settings["plain"] ?? true
        }
    }

    /// The app's Page setting when it pins one, otherwise the Mac's light or dark appearance.
    static var theme: HBTheme {
        let settings = load()
        let dark = settings["dark"] as? Bool == true
            || (settings["paper"] as? Bool != true && UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark")
        let id = settings[dark ? "darkTheme" : "lightTheme"] as? String
        if let id, let source = (settings["customThemes"] as? [String: String])?[id],
           let data = Data(base64Encoded: source), let file = try? ThemeFile(data: data), file.id == id {
            return file.look(dark: dark)
        }
        return HBTheme.named(id, dark: dark)
    }

    private static func load() -> [String: Any] {
        // In the sandbox the home folder is the extension's container; the app writes to the person's own.
        let home = getpwuid(getuid()).flatMap { $0.pointee.pw_dir.map { String(cString: $0) } } ?? NSHomeDirectory()
        let url = URL(fileURLWithPath: home).appendingPathComponent("Library/Application Support/Hashbrown/ql.json")
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        return object
    }
}
