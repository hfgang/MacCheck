import SwiftUI
import AppKit

/// 窗口初始尺寸：macOS 13 的 `.defaultSize` 在低版本不可用，
/// 统一用 AppDelegate 设置窗口大小，覆盖 macOS 12+ 全部版本。
final class WindowSizeDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // SwiftUI 的窗口在 AppDelegate 回调时可能尚未挂载，延后一拍再找窗口。
        DispatchQueue.main.async {
            let candidates = NSApp.windows.filter { $0.contentViewController != nil }
            guard let window = candidates.first ?? NSApp.windows.first else { return }
            if window.frame.size.width < 900 {
                window.setContentSize(NSSize(width: 1040, height: 720))
                window.center()
            }
        }
    }
}

@main
struct MacCheckApp: App {
    @NSApplicationDelegateAdaptor(WindowSizeDelegate.self) private var windowDelegate

    var body: some Scene {
        WindowGroup {
            RootView()
                .frame(minWidth: 720, minHeight: 520)
        }
    }
}
