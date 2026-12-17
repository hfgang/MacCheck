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

## 本 fork 的判定修正（相对上游）

- **电池健康度来源**：上游用 `AppleRawMaxCapacity / DesignCapacity` 的原始比值，长期插电且开启「优化电池充电」时该原始读数会随电量/温度漂移，且 Apple Silicon 上 `MaxCapacity` 实为「充电上限」（常被限在 80%）而非健康度，会被误当 100%。现改为优先取 `system_profiler SPPowerDataType -json` 的稳定英文键 `sppower_battery_health_maximum_capacity`（与系统设置一致，不受语言/管道影响），纯文本 `Maximum Capacity:` 作兜底，再退到 `NominalChargeCapacity / DesignCapacity`，最后才用原始值并标注为参考；兼容 macOS 27 的 `BatteryData` 嵌套字段布局。系统报告值直接显示在健康度摘要里。
- **账号归属判定**：不做预设场景。检测到 Apple ID 登录后**立即弹出系统对话框**，显示具体账号并询问「这是你的账号吗」；选「稍后处理」关掉后，概览页会持续显示醒目确认条，详情里也保留确认按钮。选择按账号存 `UserDefaults`：是自己的则 Apple ID 与激活锁均降为正常提示（不再报异常），不是自己的才作为红旗报警；未回答前只作黄色提示不报警（避免误报）。同一账号单次启动只自动弹一次，重扫/切换语言不会反复打扰。企业 MDM 监管与账号无关，始终独立报警。
- **账号登录检测位置**：不同 macOS 版本账号存放位置不同。优先读 `MobileMeAccounts.plist` 拿邮箱（老版本 / 部分机型）；新版 macOS 把邮箱放进受系统保护的账号库、第三方应用读不到时，改用不依赖「完全磁盘访问权限」的旁证判定登录：`~/Library/Application Support/iCloud/Accounts/` 的 DSID 缓存、`dscl` 本地用户记录里的 Apple ID 关联项；`~/Library/Mobile Documents` 的 `iCloud~` 容器只作旁证、不单独判定（退出后可能残留）。拿不到邮箱时只用 DSID 作**内部**归属记忆 key（换账号会重新询问），界面不展示这串数字，改问「你是否在这台 Mac 上登录了自己的 Apple 账号」，避免用户被未知标识迷惑。因此 Mac mini / Mac Studio 上已登录 iCloud 不再误报「未登录」，也不会弹出看不懂的账号 ID。邮箱本身请到「系统设置 > 用户与群组」查看。
- **无电池机型**：Mac mini / Mac Studio / Mac Pro 等读不到 `AppleSmartBattery` 时，电池循环次数与电池健康两项统一显示「无电池（台式机）」，状态 `unsupported`，报告评分自动跳过，不扣分。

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
