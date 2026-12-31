import WinSDK
import Foundation

/// File dialogs, message boxes, the clipboard and the shell.
enum Dialogs {
    static var owner: HWND?
    /// What the system's file browser is called, for messages.
    static let fileManagerName = "File Explorer"

    /// `filters`: (description, "*.dxf;*.svg") pairs.
    static func openFiles(title: String, filters: [(String, String)], multiple: Bool) -> [URL] {
        var buf = [WCHAR](repeating: 0, count: 32768)
        let filter = filterString(filters)
        let t = title.wide
        var ofn = OPENFILENAMEW()
        ofn.lStructSize = DWORD(MemoryLayout<OPENFILENAMEW>.size)
        ofn.hwndOwner = owner
        ofn.nMaxFile = DWORD(buf.count)
        ofn.Flags = dw(OFN_EXPLORER | OFN_FILEMUSTEXIST | OFN_PATHMUSTEXIST | OFN_HIDEREADONLY) | (multiple ? dw(OFN_ALLOWMULTISELECT) : 0)
        let ok: Bool = filter.withUnsafeBufferPointer { f in
            t.withUnsafeBufferPointer { tp in
                buf.withUnsafeMutableBufferPointer { b in
                    ofn.lpstrFilter = f.baseAddress
                    ofn.lpstrTitle = tp.baseAddress
                    ofn.lpstrFile = b.baseAddress
                    return GetOpenFileNameW(&ofn)
                }
            }
        }
        guard ok else { return [] }
        // "dir\0file1\0file2\0\0" for several files, "path\0\0" for one
        var parts: [String] = []
        var start = 0
        for i in 0..<buf.count where buf[i] == 0 {
            if i == start { break }
            parts.append(String(decoding: buf[start..<i], as: UTF16.self))
            start = i + 1
        }
        if parts.count <= 1 { return parts.map { URL(fileURLWithPath: $0) } }
        let dir = URL(fileURLWithPath: parts[0], isDirectory: true)
        return parts.dropFirst().map { dir.appendingPathComponent($0) }
    }

    static func saveFile(title: String, name: String, filters: [(String, String)], defaultExt: String, overwritePrompt: Bool = true) -> URL? {
        var buf = [WCHAR](repeating: 0, count: 4096)
        for (i, c) in name.utf16.prefix(4000).enumerated() { buf[i] = c }
        let filter = filterString(filters)
        let t = title.wide, ext = defaultExt.wide
        var ofn = OPENFILENAMEW()
        ofn.lStructSize = DWORD(MemoryLayout<OPENFILENAMEW>.size)
        ofn.hwndOwner = owner
        ofn.nMaxFile = DWORD(buf.count)
        ofn.Flags = dw(OFN_EXPLORER | OFN_PATHMUSTEXIST | OFN_HIDEREADONLY) | (overwritePrompt ? dw(OFN_OVERWRITEPROMPT) : 0)
        let ok: Bool = filter.withUnsafeBufferPointer { f in
            t.withUnsafeBufferPointer { tp in
                ext.withUnsafeBufferPointer { e in
                    buf.withUnsafeMutableBufferPointer { b in
                        ofn.lpstrFilter = f.baseAddress
                        ofn.lpstrTitle = tp.baseAddress
                        ofn.lpstrDefExt = defaultExt.isEmpty ? nil : e.baseAddress
                        ofn.lpstrFile = b.baseAddress
                        return GetSaveFileNameW(&ofn)
                    }
                }
            }
        }
        guard ok else { return nil }
        return URL(fileURLWithPath: String(wide: buf))
    }

    private static func filterString(_ filters: [(String, String)]) -> [WCHAR] {
        var out: [WCHAR] = []
        for (d, p) in filters { out += Array(d.utf16) + [0] + Array(p.utf16) + [0] }
        return out + [0]
    }

    static func alert(_ title: String, _ text: String, warning: Bool = true) {
        _ = withWide(text.isEmpty ? title : "\(title)\n\n\(text)") { m in
            withWide("PlasmaCutCam") { t in
                MessageBoxW(owner, m, t, UINT(warning ? MB_ICONWARNING : MB_ICONINFORMATION) | UINT(MB_OK))
            }
        }
    }

    enum Answer { case yes, no, cancel }

    /// Yes / No / Cancel question (e.g. "Save changes?").
    static func ask(_ text: String, cancel: Bool = true) -> Answer {
        let r = withWide(text) { m in
            withWide("PlasmaCutCam") { t in
                MessageBoxW(owner, m, t, UINT(MB_ICONQUESTION) | UINT(cancel ? MB_YESNOCANCEL : MB_YESNO))
            }
        }
        switch r {
        case IDYES: return .yes
        case IDNO: return .no
        default: return .cancel
        }
    }

    static func copyToClipboard(_ s: String) {
        guard OpenClipboard(owner) else { return }
        defer { CloseClipboard() }
        EmptyClipboard()
        let w = s.wide
        let bytes = w.count * MemoryLayout<WCHAR>.size
        guard let mem = GlobalAlloc(UINT(GMEM_MOVEABLE), SIZE_T(bytes)) else { return }
        guard let p = GlobalLock(mem) else { GlobalFree(mem); return }
        w.withUnsafeBytes { src in p.copyMemory(from: src.baseAddress!, byteCount: bytes) }
        GlobalUnlock(mem)
        // The clipboard owns the memory only if SetClipboardData succeeds.
        if SetClipboardData(UINT(CF_UNICODETEXT), mem) == nil { GlobalFree(mem) }
    }

    /// Opens a file or URL with its default program.
    static func open(_ target: String) {
        _ = withWide("open") { verb in withWide(target) { f in ShellExecuteW(owner, verb, f, nil, nil, SW_SHOWNORMAL) } }
    }

    /// Shows a file selected in File Explorer.
    static func reveal(_ url: URL) {
        let args = "/select,\"\(url.path.replacingOccurrences(of: "/", with: "\\"))\""
        _ = withWide("open") { verb in
            withWide("explorer.exe") { exe in withWide(args) { a in ShellExecuteW(owner, verb, exe, a, nil, SW_SHOWNORMAL) } }
        }
    }
}
