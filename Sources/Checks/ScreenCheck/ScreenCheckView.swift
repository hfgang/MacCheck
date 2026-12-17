import SwiftUI
import AppKit

/// 屏幕坏点/色带/残影测试：全屏轮播纯色与图案，点按或空格切换，随时可标记异常。
struct ScreenCheckView: View {
    @StateObject private var model = ScreenCheckModel()
    // onKeyPress 是 macOS 14+；用 AppKit 本地事件监听覆盖全版本
    @State private var keyMonitor: Any?
    let onFinish: (CheckResult) -> Void

    var body: some View {
        ZStack {
            stageBackground(for: model.currentStage)
                .ignoresSafeArea()

            VStack {
                Spacer()
                overlayBar
            }
        }
        .onAppear {
            NSCursor.setHiddenUntilMouseMoves(true) // 指针也会挡住坏点
            installKeyMonitor()
        }
        .onDisappear {
            if let monitor = keyMonitor { NSEvent.removeMonitor(monitor) }
            keyMonitor = nil
            NSCursor.setHiddenUntilMouseMoves(false)
        }
        .onTapGesture { model.advance() }
    }

    /// keyCode: 49=空格 124=右箭头 53=Esc；其余按字符匹配 F。
    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            switch event.keyCode {
            case 49, 124:
                model.advance()
                return nil // 吞掉事件，避免触发系统默认行为
            case 53:
                finish(exitedEarly: !model.isLastStage)
                return nil
            default:
                if let chars = event.characters?.lowercased(), chars == "f" {
                    model.flagCurrent()
                    return nil
                }
                return event
            }
        }
    }

    @ViewBuilder
    private func stageBackground(for stage: ScreenStage) -> some View {
        switch stage {
        case .black: Color.black
        case .white: Color.white
        case .red: Color.red
        case .green: Color.green
        case .blue: Color.blue
        case .grayGradient:
            LinearGradient(colors: [.black, .white], startPoint: .leading, endPoint: .trailing)
        case .checkerboard:
            CheckerboardView()
        }
    }

    private var overlayBar: some View {
        VStack(spacing: 10) {
            Text(model.currentStage.title)
                .font(.system(size: 16, weight: .semibold))
            Text(L("第 \(model.currentIndex + 1) / \(model.stages.count) 项 · 点按屏幕或按空格切换下一项 · 按 F 标记异常 · Esc 结束",
                   "\(model.currentIndex + 1) of \(model.stages.count) · Click or press Space for next · Press F to flag a problem · Esc to finish"))
                .font(.system(size: 12))
                .opacity(0.75)
            HStack(spacing: 12) {
                Button(L("标记此画面异常", "Flag a Problem Here")) { model.flagCurrent() }
                Button(model.isLastStage ? L("完成测试", "Finish Test") : L("下一项", "Next")) {
                    if model.isLastStage {
                        finish(exitedEarly: false)
                    } else {
                        model.advance()
                    }
                }
            }
            .buttonStyle(.bordered)
        }
        .padding(16)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
        .foregroundStyle(model.currentStage == .white || model.currentStage == .green ? .black : .white)
        .padding(.bottom, 40)
    }

    private func finish(exitedEarly: Bool) {
        onFinish(model.buildResult(exitedEarly: exitedEarly))
    }
}

private struct CheckerboardView: View {
    var body: some View {
        Canvas { context, size in
            let cell: CGFloat = 40
            let cols = Int((size.width / cell).rounded(.up))
            let rows = Int((size.height / cell).rounded(.up))
            for r in 0..<rows {
                for c in 0..<cols {
                    let isBlack = (r + c).isMultiple(of: 2)
                    let rect = CGRect(x: CGFloat(c) * cell, y: CGFloat(r) * cell, width: cell, height: cell)
                    context.fill(Path(rect), with: .color(isBlack ? .black : .white))
                }
            }
        }
    }
}
