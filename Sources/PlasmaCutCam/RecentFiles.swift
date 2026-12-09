import Foundation
import AppKit

/// Recently opened or saved jobs and imported drawings, for File ▸ Open Recent.
/// Stored in the app's preferences with a bookmark per file, so a file that was moved or renamed is still found.
struct RecentFiles {
    static let maxPerKind = 10

    private struct Entry: Codable {
        var path: String
        var bookmark: Data?
    }

    let defaults: UserDefaults
    let key: String
    /// Also add files to macOS's own list (shown when right-clicking the Dock icon).
    let noteToSystem: Bool

    /// Normal runs use "recentFiles"; PCC_RECENTS_KEY lets test runs use their own list.
    static func standard() -> RecentFiles {
        let env = ProcessInfo.processInfo.environment
        return RecentFiles(defaults: .standard, key: env["PCC_RECENTS_KEY"] ?? "recentFiles",
                           noteToSystem: env["PCC_SNAPSHOT"] == nil)
    }

    static func isJob(_ url: URL) -> Bool { url.pathExtension.lowercased() == "pcc" }

    private func entries() -> [Entry] {
        guard let data = defaults.data(forKey: key),
              let list = try? JSONDecoder().decode([Entry].self, from: data) else { return [] }
        return list
    }

    private func store(_ list: [Entry]) {
        if let data = try? JSONEncoder().encode(list) { defaults.set(data, forKey: key) }
    }

    private func resolve(_ e: Entry) -> URL {
        if let b = e.bookmark {
            var stale = false
            if let u = try? URL(resolvingBookmarkData: b, options: [.withoutUI, .withoutMounting],
                                relativeTo: nil, bookmarkDataIsStale: &stale) { return u }
        }
        return URL(fileURLWithPath: e.path)
    }

    /// The remembered files, newest first (files that no longer exist are left out).
    func load() -> [URL] {
        entries().map(resolve).filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Puts `url` at the top of its list (jobs and drawings are capped separately).
    func add(_ url: URL) -> [URL] {
        let u = url.standardizedFileURL
        var list = entries().filter { resolve($0).standardizedFileURL.path != u.path && $0.path != u.path }
        list.insert(Entry(path: u.path, bookmark: try? u.bookmarkData()), at: 0)
        var jobs = 0, drawings = 0
        list = list.filter { e in
            if Self.isJob(URL(fileURLWithPath: e.path)) { jobs += 1; return jobs <= Self.maxPerKind }
            drawings += 1
            return drawings <= Self.maxPerKind
        }
        store(list)
        if noteToSystem { NSDocumentController.shared.noteNewRecentDocumentURL(u) }
        return load()
    }

    func remove(_ url: URL) -> [URL] {
        let p = url.standardizedFileURL.path
        store(entries().filter { resolve($0).standardizedFileURL.path != p && $0.path != p })
        return load()
    }

    func clear() {
        store([])
        if noteToSystem { NSDocumentController.shared.clearRecentDocuments(nil) }
    }

    /// Menu titles: the file name, plus its folder when two entries share a name.
    static func titles(_ urls: [URL]) -> [String] {
        let names = urls.map { $0.lastPathComponent }
        return urls.map { u in
            names.filter { $0 == u.lastPathComponent }.count > 1
                ? "\(u.lastPathComponent) \u{2014} \(u.deletingLastPathComponent().lastPathComponent)"
                : u.lastPathComponent
        }
    }
}
