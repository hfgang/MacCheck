import SwiftUI

struct RootView: View {
    @StateObject private var model = AppModel()
    @AppStorage("appTheme") private var themeRawValue = AppTheme.system.rawValue
    @AppStorage(AppLanguage.storageKey) private var languageRawValue = AppLanguage.system.rawValue
    @AppStorage(DetectionScenario.storageKey) private var scenarioRawValue = DetectionScenario.secondHand.rawValue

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
        // 单参数闭包是 macOS 12 的 onChange 签名；零参数会被解析成 macOS 14 版本
        .onChange(of: languageRawValue) { _ in
            // 自动检测结果的文案是扫描时生成的，切换语言后重扫一遍
            Task { await model.rescan() }
        }
        .onChange(of: scenarioRawValue) { _ in
            // 检测场景决定账号/锁定项的判定，切换后按新场景重扫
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
