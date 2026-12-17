import SwiftUI
import AppKit

struct RootView: View {
    @StateObject private var model = AppModel()
    @AppStorage("appTheme") private var themeRawValue = AppTheme.system.rawValue
    @AppStorage(AppLanguage.storageKey) private var languageRawValue = AppLanguage.system.rawValue

    private var preferredScheme: ColorScheme? {
        (AppTheme(rawValue: themeRawValue) ?? .system).colorScheme
    }

    var body: some View {
        ZStack {
            navigationContainer
                .disabled(model.fullscreenTest != nil)
                // 语言切换后整棵视图重建，所有 L(...) 文案即时刷新
                .id(languageRawValue)
        }
        .environmentObject(model)
        .preferredColorScheme(preferredScheme)
        .task { await model.scanIfNeeded() }
        // 检测到已登录 Apple ID 就直接弹原生对话框问归属，不用用户先进详情页才发现
        // 用 AppKit NSAlert：SwiftUI 三按钮 Alert 在 macOS 12 不可用
        .onChange(of: model.pendingAccountConfirmation?.id) { _ in
            if let prompt = model.pendingAccountConfirmation {
                Task { @MainActor in presentAccountConfirmationDialog(prompt) }
            }
        }
        // 单参数闭包是 macOS 12 的 onChange 签名；零参数会被解析成 macOS 14 版本
        .onChange(of: languageRawValue) { _ in
            // 自动检测结果的文案是扫描时生成的，切换语言后重扫一遍
            Task { await model.rescan() }
        }
        .onChange(of: model.fullscreenTest?.id) { _ in
            if let test = model.fullscreenTest {
                let screen = NSApp.keyWindow?.screen ?? NSApp.mainWindow?.screen
                FullscreenPresenter.present(fullscreenContent(test), on: screen)
            } else {
                FullscreenPresenter.dismiss()
            }
        }
    }

    /// NavigationSplitView 仅 macOS 13+；12 上回退到双栏 NavigationView。
    @ViewBuilder
    private var navigationContainer: some View {
        if #available(macOS 13.0, *) {
            NavigationSplitView {
                SidebarView()
            } detail: {
                DetailRouter()
            }
        } else {
            NavigationView {
                SidebarView()
                DetailRouter()
            }
            .navigationViewStyle(.automatic)
        }
    }

    /// 原生三按钮对话框：是我的 / 不是我的 / 稍后处理（Esc 等同稍后处理）。
    private func presentAccountConfirmationDialog(_ prompt: AccountConfirmationPrompt) {
        let alert = NSAlert()
        alert.messageText = L("确认 Apple ID 归属", "Confirm Apple ID ownership")
        // 邮箱可读就显示账号；读不到则不展示任何未知标识，只问"是不是你登录的"。
        let lede: String
        if let display = prompt.display {
            lede = L("检测到本机登录了 \(display)。", "This Mac is signed in to \(display).")
        } else {
            lede = L("检测到本机登录了一个 Apple 账号。", "An Apple account is signed in on this Mac.")
        }
        alert.informativeText = lede + L(
            "\n\n这是你自己的账号吗？选「是我的账号」后不再提示；选「不是我的账号」会作为重点问题提示。选择会记住，不上传。",
            "\n\nIs this your own account? Choose Yes to ignore it from now on, or No to flag it as a major issue. Your answer stays on this Mac."
        )
        alert.alertStyle = .warning

        _ = alert.addButton(withTitle: L("是我的账号", "Yes, it's mine"))          // 1000，默认 Return
        _ = alert.addButton(withTitle: L("不是我的账号", "No, not mine"))          // 1001
        let later = alert.addButton(withTitle: L("稍后处理", "Later"))             // 1002
        later.keyEquivalent = "\u{1B}"                                            // Esc = 稍后处理

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            Task { await model.confirmAccount(prompt.account, isMine: true) }
        case .alertSecondButtonReturn:
            Task { await model.confirmAccount(prompt.account, isMine: false) }
        default:
            // 稍后处理：概览页会持续显示确认入口，不会藏起来
            model.pendingAccountConfirmation = nil
        }
    }

    @ViewBuilder
    private func fullscreenContent(_ test: FullscreenTest) -> some View {
        switch test {
        case .keyboard:
            KeyboardCheckView { result in
                model.recordTest(result)
                model.fullscreenTest = nil
            }
        case .screen:
            ScreenCheckView { result in
                model.recordTest(result)
                model.fullscreenTest = nil
            }
        }
    }
}
