import CGtk
import Foundation

/// Version and build details. build_linux.sh writes build-info.json next to the program; a
/// development build (swift build / swift run) has none and says so.
enum AppInfo {
    private struct BuildInfo: Decodable {
        var version: String?
        var commit: String?
        var date: String?
    }

    private static let info: BuildInfo? = {
        guard let d = try? Data(contentsOf: exeFolder.appendingPathComponent("build-info.json")) else { return nil }
        return try? JSONDecoder().decode(BuildInfo.self, from: d)
    }()

    static var version: String { info?.version.flatMap { $0.isEmpty ? nil : $0 } ?? "development build" }

    static var buildLine: String? {
        let parts = [info?.commit.flatMap { $0.isEmpty ? nil : "commit \($0)" },
                     info?.date.flatMap { $0.isEmpty ? nil : "built \($0)" }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " \u{00B7} ")
    }

    static var systemLine: String {
        var name = "Linux"
        if let os = try? String(contentsOfFile: "/etc/os-release", encoding: .utf8),
           let line = os.split(separator: "\n").first(where: { $0.hasPrefix("PRETTY_NAME=") }) {
            name = line.dropFirst("PRETTY_NAME=".count).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        }
        #if arch(arm64)
        let arch = "ARM64"
        #else
        let arch = "x86-64"
        #endif
        return "\(name) \u{00B7} \(arch) \u{00B7} GTK \(gtk_get_major_version()).\(gtk_get_minor_version()).\(gtk_get_micro_version())"
    }
}

enum About {
    static func show(over window: W) {
        let d = gtk_about_dialog_new()!
        let a = OpaquePointer(d)
        gtk_about_dialog_set_program_name(a, "PlasmaCutCam")
        gtk_about_dialog_set_version(a, AppInfo.version)
        var comments = "CAM for CNC plasma tables: import DXF and SVG drawings, nest parts, set lead-ins and pierce points, simulate the cut and post G-code."
        comments += "\n\n" + ([AppInfo.buildLine, AppInfo.systemLine].compactMap { $0 }.joined(separator: "\n"))
        gtk_about_dialog_set_comments(a, comments)
        gtk_about_dialog_set_website(a, "https://github.com/gomond/PlasmaCutCam")
        gtk_about_dialog_set_website_label(a, "github.com/gomond/PlasmaCutCam")
        gtk_about_dialog_set_logo_icon_name(a, "plasmacutcam")
        gtk_window_set_transient_for(d.window, window.window)
        gtk_window_set_modal(d.window, 1)
        gtk_window_present(d.window)
    }
}
