import Foundation

/// The user guide: the HTML pages in the Help folder, opened in the default browser.
enum Help {
    /// Help next to the program (installed copy), else the repository's Help folder (development builds).
    static let folder: URL? = {
        let fm = FileManager.default
        let candidates = [
            exeFolder.appendingPathComponent("Help"),
            URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Help"),
        ]
        return candidates.first { fm.fileExists(atPath: $0.appendingPathComponent("index.html").path) }
    }()

    static func show(_ page: String) {
        guard let folder else {
            Dialogs.alert("Help isn't installed", "The help pages are missing from this copy of PlasmaCutCam.")
            return
        }
        Dialogs.open(nativePath(folder.appendingPathComponent(page)))
    }
}
