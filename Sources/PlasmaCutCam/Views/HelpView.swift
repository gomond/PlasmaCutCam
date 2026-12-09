import AppKit
import Observation
import SwiftUI
import WebKit

/// One page of the user guide (an HTML file in the app's Resources/Help folder).
struct HelpTopic: Identifiable, Hashable {
    let file: String
    let title: String
    let symbol: String
    var id: String { file }

    static let all: [HelpTopic] = [
        HelpTopic(file: "index.html", title: "Welcome", symbol: "house"),
        HelpTopic(file: "getting-started.html", title: "Getting started", symbol: "flag"),
        HelpTopic(file: "importing.html", title: "Importing drawings", symbol: "square.and.arrow.down"),
        HelpTopic(file: "parts-and-nesting.html", title: "Parts and nesting", symbol: "square.grid.3x3"),
        HelpTopic(file: "drawing-editor.html", title: "The drawing editor", symbol: "pencil.and.ruler"),
        HelpTopic(file: "lead-ins.html", title: "Lead-ins and pierce points", symbol: "arrow.turn.down.right"),
        HelpTopic(file: "tools.html", title: "Tools (cut chart)", symbol: "flame"),
        HelpTopic(file: "operations.html", title: "Operations", symbol: "list.number"),
        HelpTopic(file: "job-settings.html", title: "Job settings", symbol: "gearshape"),
        HelpTopic(file: "simulation.html", title: "Checking the job", symbol: "play.circle"),
        HelpTopic(file: "masso-and-gcode.html", title: "MASSO and G-code", symbol: "doc.text"),
        HelpTopic(file: "post-processors.html", title: "Post processors", symbol: "slider.horizontal.3"),
        HelpTopic(file: "keyboard-shortcuts.html", title: "Keyboard shortcuts", symbol: "keyboard"),
        HelpTopic(file: "troubleshooting.html", title: "Troubleshooting", symbol: "wrench.and.screwdriver"),
    ]
}

/// Which help page is showing. Shared so the Help menu can open the window at a topic.
@Observable
final class HelpCenter {
    static let shared = HelpCenter()

    var page = "index.html"
    var query = ""
    var canGoBack = false
    var canGoForward = false
    @ObservationIgnored weak var webView: WKWebView?
    /// Plain text of every page, for the search field.
    @ObservationIgnored private(set) lazy var pageText: [String: String] = loadText()

    /// The help folder: Contents/Resources/Help in the app; the repository's Help folder in debug builds.
    static let folder: URL? = {
        let fm = FileManager.default
        if let r = Bundle.main.resourceURL?.appendingPathComponent("Help"),
           fm.fileExists(atPath: r.appendingPathComponent("index.html").path) { return r }
        #if DEBUG
        let dev = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Help")
        if fm.fileExists(atPath: dev.appendingPathComponent("index.html").path) { return dev }
        #endif
        return nil
    }()

    /// Topics whose title or text contains every word of the search.
    var matches: [HelpTopic] {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return HelpTopic.all }
        return HelpTopic.all.filter { t in
            let hay = t.title.lowercased() + " " + (pageText[t.file] ?? "")
            return words.allSatisfy { hay.contains($0) }
        }
    }

    private func loadText() -> [String: String] {
        guard let folder = Self.folder else { return [:] }
        var out: [String: String] = [:]
        for t in HelpTopic.all {
            guard let html = try? String(contentsOf: folder.appendingPathComponent(t.file), encoding: .utf8) else { continue }
            var s = html.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
            for (e, c) in ["&amp;": "&", "&lt;": "<", "&gt;": ">", "&nbsp;": " ", "&#39;": "'", "&quot;": "\""] {
                s = s.replacingOccurrences(of: e, with: c)
            }
            out[t.file] = s.lowercased()
        }
        return out
    }

    /// Highlights the first match of the search on the showing page.
    func findQueryOnPage() {
        guard let webView, !query.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        let word = query.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? query
        let cfg = WKFindConfiguration()
        cfg.caseSensitive = false
        cfg.wraps = true
        webView.find(word, configuration: cfg) { _ in }
    }
}

extension Notification.Name {
    /// Posted (with an optional page file name as the object) to open the Help window.
    static let pccShowHelp = Notification.Name("pccShowHelp")
}

/// Help ▸ menu items: the guide and a few direct topics.
struct HelpMenuItems: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("PlasmaCutCam Help") { show("index.html") }
            .keyboardShortcut("?", modifiers: .command)
        Divider()
        Button("Getting Started") { show("getting-started.html") }
        Button("Importing Drawings") { show("importing.html") }
        Button("The Drawing Editor") { show("drawing-editor.html") }
        Button("Lead-ins and Pierce Points") { show("lead-ins.html") }
        Button("MASSO and G-code") { show("masso-and-gcode.html") }
        Divider()
        Button("Keyboard Shortcuts") { show("keyboard-shortcuts.html") }
        Button("Troubleshooting") { show("troubleshooting.html") }
    }

    private func show(_ page: String) {
        HelpCenter.shared.query = ""
        HelpCenter.shared.page = page
        openWindow(id: "help")
    }
}

/// The Help window: topics and search on the left, the page on the right.
struct HelpView: View {
    @Bindable var center = HelpCenter.shared

    var body: some View {
        NavigationSplitView {
            List(selection: Binding(get: { Optional(center.page) }, set: { if let p = $0 { center.page = p } })) {
                ForEach(center.matches) { t in
                    Label(t.title, systemImage: t.symbol).tag(t.file)
                }
            }
            .overlay {
                if center.matches.isEmpty {
                    Text("No pages mention\n\u{201C}\(center.query)\u{201D}")
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                        .padding()
                }
            }
            .searchable(text: $center.query, placement: .sidebar, prompt: "Search help")
            .onSubmit(of: .search) {
                if let first = center.matches.first, !center.matches.contains(where: { $0.file == center.page }) {
                    center.page = first.file
                } else {
                    center.findQueryOnPage()
                }
            }
            .onChange(of: center.query) { center.findQueryOnPage() }
            .navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 320)
        } detail: {
            if let folder = HelpCenter.folder {
                HelpWebView(center: center, folder: folder)
                    .toolbar {
                        ToolbarItemGroup(placement: .navigation) {
                            Button { center.webView?.goBack() } label: { Image(systemName: "chevron.left") }
                                .help("Back")
                                .disabled(!center.canGoBack)
                            Button { center.webView?.goForward() } label: { Image(systemName: "chevron.right") }
                                .help("Forward")
                                .disabled(!center.canGoForward)
                        }
                    }
            } else {
                ContentUnavailableView("Help isn't installed",
                                       systemImage: "questionmark.circle",
                                       description: Text("The help pages are missing from this copy of PlasmaCutCam."))
            }
        }
        .navigationTitle("PlasmaCutCam Help")
        .navigationSubtitle(HelpTopic.all.first { $0.file == center.page }?.title ?? "")
        .frame(minWidth: 720, minHeight: 480)
    }
}

/// Shows the bundled HTML pages. Links between pages stay in the window; web links open in the browser.
struct HelpWebView: NSViewRepresentable {
    let center: HelpCenter
    let folder: URL

    func makeCoordinator() -> Coordinator { Coordinator(center: center) }

    func makeNSView(context: Context) -> WKWebView {
        let web = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        web.navigationDelegate = context.coordinator
        web.allowsMagnification = true
        center.webView = web
        load(center.page, in: web)
        return web
    }

    func updateNSView(_ web: WKWebView, context: Context) {
        // Load a page chosen in the sidebar or the Help menu (not one the web view is already showing).
        if web.url?.lastPathComponent != center.page { load(center.page, in: web) }
    }

    private func load(_ page: String, in web: WKWebView) {
        let url = folder.appendingPathComponent(page)
        web.loadFileURL(url, allowingReadAccessTo: folder)
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        let center: HelpCenter
        init(center: HelpCenter) { self.center = center }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if let url = action.request.url, !url.isFileURL {
                if action.navigationType == .linkActivated { NSWorkspace.shared.open(url) }
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            if let page = webView.url?.lastPathComponent, HelpTopic.all.contains(where: { $0.file == page }),
               center.page != page {
                center.page = page   // a link was followed: keep the sidebar in step
            }
            center.canGoBack = webView.canGoBack
            center.canGoForward = webView.canGoForward
            center.findQueryOnPage()
        }
    }
}
