import Foundation

/// 侧边栏导航项。概览 + 系统自动检测分类 + 硬件交互测试。
enum SidebarItem: String, CaseIterable, Identifiable, Hashable {
    case overview
    // 系统自动检测
    case specs, battery, security, storage, network, ports
    // 硬件交互测试
    case keyboard, screen, audio, microphone, camera, touchID, trackpad, performance, diskSpeed, portsLive
    case aiModels
    case history
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: return L("概览", "Overview")
        case .specs: return L("硬件规格", "Specs")
        case .battery: return L("电池", "Battery")
        case .security: return L("安全与锁定", "Security & Locks")
        case .storage: return L("存储", "Storage")
        case .network: return L("网络", "Network")
        case .ports: return L("接口", "Ports")
        case .keyboard: return L("键盘", "Keyboard")
        case .screen: return L("屏幕", "Display")
        case .audio: return L("扬声器 / 耳机", "Speakers / Headphones")
        case .microphone: return L("麦克风", "Microphone")
        case .camera: return L("摄像头", "Camera")
        case .touchID: return "Touch ID"
        case .trackpad: return L("触控板", "Trackpad")
        case .performance: return L("性能压测", "Stress Test")
        case .diskSpeed: return L("硬盘测速", "Disk Speed")
        case .portsLive: return L("接口逐口实测", "Port-by-Port Test")
        case .aiModels: return L("AI 大模型", "AI Models")
        case .history: return L("历史记录", "History")
        case .settings: return L("设置", "Settings")
        }
    }

    var icon: String {
        switch self {
        case .overview: return "square.grid.2x2.fill"
        case .specs: return "cpu.fill"
        case .battery: return "battery.100.bolt"
        case .security: return "lock.shield.fill"
        case .storage: return "internaldrive.fill"
        case .network: return "wifi"
        case .ports: return "cable.connector"
        case .keyboard: return "keyboard.fill"
        case .screen: return "display"
        case .audio: return "speaker.wave.3.fill"
        case .microphone: return "mic.fill"
        case .camera: return "camera.fill"
        case .touchID: return "touchid"
        case .trackpad: return "rectangle.and.hand.point.up.left.fill"
        case .performance: return "gauge.with.dots.needle.67percent"
        case .diskSpeed: return "speedometer"
        case .portsLive: return "cable.connector.horizontal"
        case .aiModels: return "sparkles"
        case .history: return "clock.arrow.circlepath"
        case .settings: return "gearshape.fill"
        }
    }

    var isInteractive: Bool {
        switch self {
        case .keyboard, .screen, .audio, .microphone, .camera, .touchID, .trackpad, .performance, .diskSpeed, .portsLive: return true
        default: return false
        }
    }

    /// 需要全屏接管的测试（其余交互测试在详情面板内进行）。
    var needsFullscreen: Bool { self == .keyboard || self == .screen }

    /// 该分类对应的结果 id（用于聚合状态与详情展示）。
    var resultIDs: [String] {
        switch self {
        case .overview, .specs: return []
        case .battery: return ["battery.cycleCount", "battery.health"]
        case .security: return ["hardware.serial", "hardware.securityChip", "management.mdm", "management.appleID", "management.activationLock"]
        case .storage: return ["storage"]
        case .network: return ["network.wifi", "network.bluetooth"]
        case .ports: return ["ports"]
        case .keyboard: return ["keyboard"]
        case .screen: return ["screen"]
        case .audio: return ["audio"]
        case .microphone: return ["microphone"]
        case .camera: return ["camera"]
        case .touchID: return ["touchID"]
        case .trackpad: return ["trackpad"]
        case .performance: return ["performance"]
        case .diskSpeed: return ["diskSpeed"]
        case .portsLive: return ["portsLive"]
        case .aiModels: return []
        case .history: return []
        case .settings: return []
        }
    }

    static let autoCategories: [SidebarItem] = [.specs, .battery, .security, .storage, .network, .ports]
    static let interactiveTests: [SidebarItem] = [.keyboard, .screen, .audio, .microphone, .camera, .touchID, .trackpad, .performance, .diskSpeed, .portsLive]
}

enum FullscreenTest: Identifiable {
    case keyboard, screen
    var id: String { self == .keyboard ? "keyboard" : "screen" }
}

/// 待用户确认归属的 Apple ID。作为 alert 的 item，扫描完成即自动弹出。
struct AccountConfirmationPrompt: Identifiable {
    let account: String        // 内部稳定 key，用于记忆归属，不展示
    let display: String?       // 可读邮箱；nil 时用模糊问法，不提账号
    var id: String { account }
}

@MainActor
final class AppModel: ObservableObject {
    @Published var selection: SidebarItem? = .overview
    @Published var fullscreenTest: FullscreenTest?
    @Published var isScanning = true
    @Published var profile: DeviceProfile?
    @Published private(set) var autoResults: [String: CheckResult] = [:]
    @Published private(set) var testResults: [String: CheckResult] = [:]
    @Published var generatedAt = Date()
    @Published private(set) var history: [SavedReport] = HistoryStore.load()
    /// 检测到未确认归属的 Apple ID 时自动弹出；用户可稍后处理，也可从概览页再次唤起。
    @Published var pendingAccountConfirmation: AccountConfirmationPrompt?

    private var hasScanned = false
    /// 同一个账号在当前 App 生命周期内只自动弹一次，避免重扫/切语言反复打扰。
    private var promptedAccounts: Set<String> = []

    private static var appVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0.1.0"
    }

    func scanIfNeeded() async {
        guard !hasScanned else { return }
        await rescan()
    }

    func rescan() async {
        isScanning = true
        let (profile, results) = await Task.detached(priority: .userInitiated) { () -> (DeviceProfile, [CheckResult]) in
            let p = HardwareProbe.buildProfile()
            var all: [CheckResult] = []
            all.append(contentsOf: HardwareProbe.runAll())
            all.append(contentsOf: SecurityChipService.runAll())
            all.append(contentsOf: BatteryService.runAll())
            all.append(contentsOf: ManagementService.runAll())
            all.append(contentsOf: StorageService.runAll())
            all.append(contentsOf: NetworkService.runAll())
            all.append(contentsOf: PortService.runAll())
            return (p, all)
        }.value
        self.profile = profile
        self.autoResults = Dictionary(uniqueKeysWithValues: results.map { ($0.id, $0) })
        self.generatedAt = Date()
        self.isScanning = false
        self.hasScanned = true
        promptForUnconfirmedAccountIfNeeded()
    }

    /// 扫描发现已登录 Apple ID 且用户尚未回答时，自动弹窗确认归属。同一账号本次启动只自动弹一次。
    private func promptForUnconfirmedAccountIfNeeded() {
        guard let result = autoResults["management.appleID"],
              result.needsAccountConfirmation,
              let account = result.accountID, !account.isEmpty,
              AccountOwnership.answer(for: account) == nil,
              !promptedAccounts.contains(account) else { return }
        promptedAccounts.insert(account)
        pendingAccountConfirmation = AccountConfirmationPrompt(account: account, display: result.accountDisplay)
    }

    /// 概览页/详情页的「立即确认」入口：主动重新唤起弹窗（不受自动弹一次的限制）。
    func presentAccountConfirmation() {
        guard let result = autoResults["management.appleID"],
              result.needsAccountConfirmation,
              let account = result.accountID, !account.isEmpty,
              AccountOwnership.answer(for: account) == nil else { return }
        pendingAccountConfirmation = AccountConfirmationPrompt(account: account, display: result.accountDisplay)
    }

    /// 用户回答"这个 Apple ID 是不是你的账号"，记忆答案后重扫，让判定即时生效。
    func confirmAccount(_ account: String, isMine: Bool) async {
        AccountOwnership.set(account, isMine: isMine)
        promptedAccounts.insert(account)
        if pendingAccountConfirmation?.account == account {
            pendingAccountConfirmation = nil
        }
        await rescan()
    }

    func recordTest(_ result: CheckResult) {
        testResults[result.id] = result
        generatedAt = Date()
    }

    func result(id: String) -> CheckResult? {
        autoResults[id] ?? testResults[id]
    }

    func results(for item: SidebarItem) -> [CheckResult] {
        item.resultIDs.compactMap { result(id: $0) }
    }

    /// 分类聚合状态：取该分类下最严重的一项；无结果返回 nil（交互测试尚未进行）。
    func status(for item: SidebarItem) -> CheckStatus? {
        let statuses = results(for: item).map(\.status)
        guard !statuses.isEmpty else { return nil }
        if statuses.contains(.redFlag) { return .redFlag }
        if statuses.contains(.warning) { return .warning }
        if statuses.allSatisfy({ $0 == .skipped || $0 == .unsupported }) { return statuses.first }
        return .pass
    }

    var allResults: [CheckResult] {
        var ordered: [CheckResult] = []
        for item in SidebarItem.autoCategories + SidebarItem.interactiveTests {
            ordered.append(contentsOf: results(for: item))
        }
        return ordered
    }

    // MARK: - 历史记录

    func currentBatteryCycles() -> Int? {
        autoResults["battery.cycleCount"]?.rawDetails[L("循环次数", "Cycle count")].flatMap { Int($0) }
    }

    func currentBatteryHealth() -> String? {
        guard let summary = autoResults["battery.health"]?.summary,
              let r = summary.range(of: #"\d+%"#, options: .regularExpression) else { return nil }
        return String(summary[r])
    }

    func saveCurrentToHistory() {
        guard let profile else { return }
        let snapshot = SavedReport(
            id: UUID(),
            savedAt: Date(),
            deviceName: profile.marketingName,
            serial: profile.serialNumber,
            score: report.score,
            batteryCycles: currentBatteryCycles(),
            batteryHealth: currentBatteryHealth(),
            report: report
        )
        history.insert(snapshot, at: 0)
        HistoryStore.save(history)
    }

    func deleteHistory(_ id: UUID) {
        history.removeAll { $0.id == id }
        HistoryStore.save(history)
    }

    var report: MacCheckReport {
        var rep = MacCheckReport(generatedAt: generatedAt, appVersion: Self.appVersion)
        rep.results = allResults
        return rep
    }

    var completedTestCount: Int { SidebarItem.interactiveTests.filter { status(for: $0) != nil }.count }
}
