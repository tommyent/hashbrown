import AppKit
import SwiftUI
import WebKit

/// WebKit supplies the CSS layout agent reports use. It receives only sanitized markup and data URLs.
@MainActor
struct HTMLFileView: NSViewRepresentable {
    var source: String
    var fileURL: URL?
    var zoom: CGFloat = 1

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        view.setAccessibilityLabel("HTML preview")
        view.pageZoom = zoom
        context.coordinator.update(view, source: source, fileURL: fileURL)
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        view.pageZoom = zoom
        context.coordinator.update(view, source: source, fileURL: fileURL)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    /// The app that opens web pages: the default browser, never Hashbrown, which may be the app for `.html` files.
    static func browser() -> URL? {
        URL(string: "https://example.com").flatMap { NSWorkspace.shared.urlForApplication(toOpen: $0) }
            .flatMap { Bundle(url: $0)?.bundleIdentifier == Bundle.main.bundleIdentifier ? nil : $0 }
    }

    /// The file as its author made it, scripts and all, in the browser (the owner's A16: the preview stays script-free).
    static func openInBrowser(_ file: URL) {
        guard let browser = browser() else { return }
        NSWorkspace.shared.open([file], withApplicationAt: browser, configuration: NSWorkspace.OpenConfiguration())
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        private var input: String?
        private var rulesReady = false
        private var blocked = false
        private var pending: String?
        private var folder: URL?

        func update(_ view: WKWebView, source: String, fileURL: URL?) {
            let key = source + "\0" + (fileURL?.path ?? "")
            guard input != key else { return }
            input = key
            let resolved = fileURL.flatMap { realpath($0.deletingLastPathComponent().path, nil) }
            folder = resolved.map { URL(fileURLWithPath: String(cString: $0), isDirectory: true) }
            free(resolved)
            pending = HTMLFilePreview.make(source, beside: fileURL)
            if rulesReady { load(view) }
            else if !blocked {
                blocked = true
                // The page is not loaded until the network rule is installed.
                let rules = #"[{"trigger":{"url-filter":"^http"},"action":{"type":"block"}},{"trigger":{"url-filter":"^ws"},"action":{"type":"block"}},{"trigger":{"url-filter":"^ftp"},"action":{"type":"block"}},{"trigger":{"url-filter":"^file"},"action":{"type":"block"}}]"#
                WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "hashbrown-html-no-network", encodedContentRuleList: rules) { [weak self, weak view] list, _ in
                    DispatchQueue.main.async {
                        guard let self, let view else { return }
                        guard let list else {
                            view.loadHTMLString("<p>Preview unavailable. Choose Source to read this file.</p>", baseURL: nil)
                            return
                        }
                        view.configuration.userContentController.add(list)
                        self.rulesReady = true
                        self.load(view)
                    }
                }
            }
        }

        private func load(_ view: WKWebView) {
            guard let pending else { return }
            self.pending = nil
            view.loadHTMLString(pending, baseURL: nil)
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if action.navigationType == .linkActivated, let url = action.request.url, mayOpen(url) {
                NSWorkspace.shared.open(url)
            }
            decisionHandler(action.request.url?.scheme == "about" && action.navigationType == .other ? .allow : .cancel)
        }

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if action.navigationType == .linkActivated, let url = action.request.url, mayOpen(url) {
                NSWorkspace.shared.open(url)
            }
            return nil
        }

        func mayOpen(_ url: URL) -> Bool {
            if ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") { return true }
            guard url.isFileURL, let folder else { return false }
            return HTMLFilePreview.safeLocalLink(url, inside: folder) != nil
        }
    }
}
