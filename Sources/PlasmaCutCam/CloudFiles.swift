import SwiftUI
import Foundation

/// Files kept in iCloud Drive (including Desktop & Documents in iCloud) whose contents macOS has moved
/// off this Mac to save space. Only a placeholder is on disk, and reading it makes macOS download it
/// first; done on the main thread, that froze the app for as long as the download took, or for good
/// when iCloud couldn't fetch it.
enum CloudFiles {
    /// SF_DATALESS from <sys/stat.h>: the file's contents aren't on this Mac.
    private static let datalessFlag: UInt32 = 0x4000_0000

    /// True when `url` is a placeholder whose contents still have to come from iCloud.
    static func needsDownload(_ url: URL) -> Bool {
        var st = stat()
        if lstat(url.path, &st) == 0, st.st_flags & datalessFlag != 0 { return true }
        if let v = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]),
           v.isUbiquitousItem == true, let s = v.ubiquitousItemDownloadingStatus, s == .notDownloaded {
            return true
        }
        return false
    }
}

/// A file being fetched from iCloud before it opens or imports.
struct CloudDownload: Identifiable, Equatable {
    let id = UUID()
    let url: URL
    let started = Date()
    var name: String { url.lastPathComponent }
}

/// Shown over the window while a file comes down from iCloud; Cancel gives up waiting.
struct CloudDownloadBanner: View {
    let download: CloudDownload
    let cancel: () -> Void

    var body: some View {
        TimelineView(.periodic(from: download.started, by: 1)) { ctx in
            let slow = ctx.date.timeIntervalSince(download.started) > 20
            HStack(alignment: .top, spacing: 10) {
                ProgressView().controlSize(.small)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Downloading \u{201C}\(download.name)\u{201D} from iCloud\u{2026}")
                        .font(.callout.weight(.medium))
                    Text(slow
                         ? "This is taking a while. If it doesn\u{2019}t finish, check iCloud in System Settings, or try Download Now on the file in the Finder."
                         : "It opens as soon as it\u{2019}s on this Mac. You can keep working meanwhile.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button("Cancel", action: cancel)
            }
            .padding(12)
            .frame(maxWidth: 520)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.separator))
            .shadow(radius: 6, y: 2)
        }
    }
}
