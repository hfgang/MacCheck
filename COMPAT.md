# macOS 12 兼容移植说明

本 fork 基于 [andyhuo520/MacCheck](https://github.com/andyhuo520/MacCheck)，将最低系统版本从 **macOS 14.0 下调到 12.0 Monterey**，使 2015 款 MacBook Pro 等老机型可原生运行。

## 改了什么

| 文件 | 改动 |
|---|---|
| `project.yml`、`project.pbxproj` | deployment target 14.0 → 12.0 |
| `MacCheckApp.swift` | 用 AppDelegate 设置窗口尺寸，替代 macOS 13+ 的 `.windowResizability` / `.defaultSize` |
| `RootView.swift` | `NavigationSplitView`（13+）用 `if #available` 回退到 `NavigationView`（12 双栏） |
| `SidebarView.swift` | `navigationSplitViewColumnWidth`（13+）回退到 `frame` |
| `ScreenCheckView.swift` | `onKeyPress`（14+）改用 AppKit `NSEvent` 本地监听，保留空格/方向键/Esc/F 操作 |
| `KeyboardTestModel.swift` | `Task.sleep(for: .milliseconds)`（13+）改用 `Task.sleep(nanoseconds:)` |
| `DiskSpeedCheckView.swift` | `Text + Text` 改 `HStack`，规避 macOS 12 上被迫走 14+ 的 `foregroundStyle` 重载 |
| `Info.plist` | 新增 `LSMinimumSystemVersion = 12.0` |
| `build_and_notarize.sh` | DMG 输出路径支持 `MACCHECK_DMG_OUT` 环境变量覆盖 |

## 验证

- 用 Xcode 27.3 / Swift 6.4 对 macOS 12 target 做类型检查，**arm64 与 x86_64 双架构零系统版本不兼容错误**。
- `if #available` 分支保证 macOS 13/14 仍走原生新 API，行为与上游一致。

## 已知边界（诚实说明）

- **最低 macOS 12，不是 10.13**。App 基于 SwiftUI（10.15+），而 2010 年前后的 Mac 官方最高只到 macOS 10.13 High Sierra。要覆盖到 10.13 必须用 AppKit 重写整个 UI 层（约 5000 行），属重写而非移植，本 fork 不含。
- 未做真机实跑（无老机型硬件），仅保证编译层面兼容；建议在你的目标机器上跑一遍交互测试（见 `docs/TESTING.md`）。

## 构建

```bash
./scripts/build_and_notarize.sh
# 或指定输出路径
MACCHECK_DMG_OUT=~/MacCheck-macOS12.dmg ./scripts/build_and_notarize.sh
```

产物为 Universal（arm64 + x86_64）。无 Developer ID 证书时产出 ad-hoc DMG，本地可运行；对外分发建议配置签名与公证。
