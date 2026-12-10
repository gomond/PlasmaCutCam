import Foundation

/// Recently opened or saved jobs and imported drawings, for File ▸ Open Recent.
/// Windows port: kept as a JSON list of paths in the app's data folder (no bookmarks).
struct RecentFiles {
    static let maxPerKind = 10

    let file: URL

    /// PCC_RECENTS_KEY lets test runs use their own list.
    static func standard() -> RecentFiles {
        let key = ProcessInfo.processInfo.environment["PCC_RECENTS_KEY"] ?? "recent"
        return RecentFiles(file: AppFolders.data.appendingPathComponent(key + ".json"))
    }

    static func isJob(_ url: URL) -> Bool { url.pathExtension.lowercased() == "pcc" }

    private func entries() -> [String] {
        guard let data = try? Data(contentsOf: file), let list = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return list
    }

    private func store(_ list: [String]) {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(list) { try? data.write(to: file) }
    }

    private static func same(_ a: String, _ b: String) -> Bool {
        URL(fileURLWithPath: a).standardizedFileURL.path.lowercased() == URL(fileURLWithPath: b).standardizedFileURL.path.lowercased()
    }

    /// The remembered files, newest first (files that no longer exist are left out).
    func load() -> [URL] {
        entries().map { URL(fileURLWithPath: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Puts `url` at the top of its list (jobs and drawings are capped separately).
    func add(_ url: URL) -> [URL] {
        let p = url.standardizedFileURL.path
        var list = entries().filter { !Self.same($0, p) }
        list.insert(p, at: 0)
        var jobs = 0, drawings = 0
        list = list.filter { e in
            if Self.isJob(URL(fileURLWithPath: e)) { jobs += 1; return jobs <= Self.maxPerKind }
            drawings += 1
            return drawings <= Self.maxPerKind
        }
        store(list)
        return load()
    }

    func remove(_ url: URL) -> [URL] {
        let p = url.standardizedFileURL.path
        store(entries().filter { !Self.same($0, p) })
        return load()
    }

    func clear() { store([]) }

    /// Menu titles: the file name, plus its folder when two entries share a name.
    static func titles(_ urls: [URL]) -> [String] {
        let names = urls.map { $0.lastPathComponent.lowercased() }
        return urls.map { u in
            names.filter { $0 == u.lastPathComponent.lowercased() }.count > 1
                ? "\(u.lastPathComponent) \u{2014} \(u.deletingLastPathComponent().lastPathComponent)"
                : u.lastPathComponent
        }
    }
}

enum AppFolders {
    /// %APPDATA%\PlasmaCutCam (the same place CAMCore keeps custom posts).
    static var data: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("PlasmaCutCam", isDirectory: true)
    }
}

/// Native Windows path (backslashes) for display and the shell.
func nativePath(_ url: URL) -> String {
    url.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } ?? url.path }
        .replacingOccurrences(of: "/", with: "\\")
}

func timeString(_ s: Double) -> String {
    let t = Int(s.rounded())
    if t >= 3600 { return String(format: "%d:%02d:%02d", t / 3600, (t / 60) % 60, t % 60) }
    return String(format: "%d:%02d", t / 60, t % 60)
}

enum ScaleChoice: String, CaseIterable, Identifiable {
    case mm, inch, cm, custom
    var id: String { rawValue }
    var label: String {
        switch self {
        case .mm: return "As imported"
        case .inch: return "Inches (\u{00D7}25.4)"
        case .cm: return "Centimetres (\u{00D7}10)"
        case .custom: return "Custom"
        }
    }
    var factor: Double {
        switch self {
        case .mm: return 1
        case .inch: return 25.4
        case .cm: return 10
        case .custom: return 1
        }
    }
    static func from(_ s: Double) -> ScaleChoice {
        if abs(s - 1) < 1e-9 { return .mm }
        if abs(s - 25.4) < 1e-9 { return .inch }
        if abs(s - 10) < 1e-9 { return .cm }
        return .custom
    }
}
