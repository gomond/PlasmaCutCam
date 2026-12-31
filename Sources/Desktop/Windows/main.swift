import WinSDK
import Foundation
import CAMCore

// PlasmaCutCam for Windows: native Win32 front end on CAMCore.

_ = UI.threadID   // remember the UI thread before anything runs in the background

var icc = INITCOMMONCONTROLSEX(dwSize: DWORD(MemoryLayout<INITCOMMONCONTROLSEX>.size),
                               dwICC: DWORD(ICC_WIN95_CLASSES | ICC_STANDARD_CLASSES | ICC_BAR_CLASSES | ICC_TAB_CLASSES |
                                            ICC_LISTVIEW_CLASSES | ICC_PROGRESS_CLASS))
InitCommonControlsEx(&icc)
OleInitialize(nil)
GdiPlus.start()

let model = AppModel()
let mainWindow = MainWindow(model: model)
mainWindow.show(maximized: false)

// Files given on the command line (Open With, file association): jobs open, drawings are imported.
for arg in CommandLine.arguments.dropFirst() where !arg.hasPrefix("-") {
    let url = URL(fileURLWithPath: arg)
    UI.async { model.openAsked(url: url) }
}
DebugSnapshot.scheduleIfRequested(mainWindow)
SplashWindow.showAtLaunchIfWanted(over: mainWindow)

var msg = MSG()
while GetMessageW(&msg, nil, 0, 0) {
    if msg.message == UI.postMessage && msg.hwnd == nil { UI.drain(); continue }
    if SplashWindow.handleKey(msg) { continue }
    if mainWindow.handleShortcut(msg) { continue }
    // Tab moves between the sidebar's fields
    if msg.message == UINT(WM_KEYDOWN) && Int32(msg.wParam) == VK_TAB, let h = mainWindow.hwnd, IsDialogMessageW(h, &msg) { continue }
    TranslateMessage(&msg)
    DispatchMessageW(&msg)
}
GdiPlus.stop()
