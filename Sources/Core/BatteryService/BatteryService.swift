import Foundation
import IOKit

/// A2：电池健康。循环次数走 IORegistry `AppleSmartBattery` 与 `ioreg` 双来源交叉核对；
/// 健康度优先采用 macOS 自己报告的 Maximum Capacity（与「系统设置 > 电池 > 电池健康」一致），
/// 原始容量只作参考——长期插电并开启「优化电池充电」时，原始读数会随电量/温度漂移。
enum BatteryService {

    private static func openBatteryService() -> io_service_t {
        IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
    }

    private static func ioKitProperties() -> [String: Any] {
        let service = openBatteryService()
        guard service != 0 else { return [:] }
        defer { IOObjectRelease(service) }

        var propsUnmanaged: Unmanaged<CFMutableDictionary>?
        let result = IORegistryEntryCreateCFProperties(service, &propsUnmanaged, kCFAllocatorDefault, 0)
        guard result == KERN_SUCCESS, let props = propsUnmanaged?.takeRetainedValue() as? [String: Any] else {
            return [:]
        }
        return props
    }

    /// Apple 从 macOS 27 起把容量字段挪进 BatteryData 字典；优先顶层，再查嵌套。
    private static func intValue(_ key: String, from props: [String: Any]) -> Int? {
        if let v = props[key] as? Int { return v }
        if let bd = props["BatteryData"] as? [String: Any], let v = bd[key] as? Int { return v }
        return nil
    }

    /// 温度在部分机型上位于 AppleSmartBatteryPack 子节点的 BatteryData 里。
    private static func batteryTemperatureC(props: [String: Any]) -> Double? {
        if let raw = intValue("Temperature", from: props), raw > 0 { return Double(raw) / 100.0 }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBatteryPack"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var unmanaged: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &unmanaged, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let pack = unmanaged?.takeRetainedValue() as? [String: Any],
              let raw = intValue("Temperature", from: pack), raw > 0 else { return nil }
        return Double(raw) / 100.0
    }

    /// Mac mini / Mac Studio 也会注册一个 AppleSmartBattery 服务，但 BatteryInstalled=No、
    /// 所有容量字段为 0。只判断属性字典非空会把台式机误报成「循环 0 次」。
    private static func hasBattery(_ props: [String: Any]) -> Bool {
        if let installed = props["BatteryInstalled"] as? Bool { return installed }
        if let installed = props["BatteryInstalled"] as? String {
            return installed.lowercased() == "yes" || installed == "1"
        }
        if let packs = intValue("BatteryPackCount", from: props), packs > 0 { return true }
        return (intValue("DesignCapacity", from: props) ?? 0) > 0 || (intValue("CycleCount", from: props) ?? 0) > 0
    }

    /// 第二来源：直接解析 `ioreg` 命令行文本输出中的 CycleCount，走独立的数据管道。
    private static func ioregCycleCount() -> Int? {
        let output = ShellRunner.run("/usr/sbin/ioreg", ["-rd1", "-c", "AppleSmartBattery"])
        guard let range = output.range(of: "\"CycleCount\" = ") else { return nil }
        let tail = output[range.upperBound...]
        let numberString = tail.prefix { $0.isNumber }
        return Int(numberString)
    }

    /// 系统自己报告的最大容量百分比——与「系统信息 > 电源 > 电池信息 > 最大容量」同源。
    /// Apple 官方明确建议以该值为准（原始读数未经温度/老化的补偿）。
    /// 优先解析 `-json` 的稳定英文键 sppower_battery_health_maximum_capacity，
    /// 纯文本匹配仅作兜底：App 进程内文本管道偶发读不到完整输出，JSON 更可靠。
    private static func systemMaximumCapacityPercent() -> Int? {
        // 主路径：JSON 键名不受系统语言影响
        let json = ShellRunner.run("/usr/sbin/system_profiler", ["SPPowerDataType", "-json"])
        if let data = json.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let items = obj["SPPowerDataType"] as? [[String: Any]] {
            for item in items {
                if let s = item["sppower_battery_health_maximum_capacity"] as? String {
                    let digits = s.filter { $0.isNumber }
                    if let v = Int(digits), v > 0, v <= 100 { return v }
                }
            }
        }
        // 兜底：纯文本 "Maximum Capacity: 92%"
        let output = ShellRunner.run("/usr/sbin/system_profiler", ["SPPowerDataType"])
        guard let range = output.range(of: "Maximum Capacity:") else { return nil }
        let tail = output[range.upperBound...]
        let numberString = tail.prefix { $0.isNumber }
        guard let value = Int(numberString), value > 0, value <= 100 else { return nil }
        return value
    }

    static func runAll() -> [CheckResult] {
        let props = ioKitProperties()
        guard hasBattery(props) else {
            // 台式机没有电池：两项统一显示「无」，状态 unsupported，报告评分会跳过
            let noneSummary = L("无电池（台式机）", "No battery (desktop Mac)")
            let model = ShellRunner.run("/usr/sbin/sysctl", ["-n", "hw.model"])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let details: [String: String] = model.isEmpty ? [:] : [L("机型标识", "Model identifier"): model]
            return [
                CheckResult(
                    id: "battery.cycleCount",
                    title: L("电池循环次数", "Battery cycle count"),
                    status: .unsupported,
                    summary: noneSummary,
                    rawDetails: details
                ),
                CheckResult(
                    id: "battery.health",
                    title: L("电池健康", "Battery health"),
                    status: .unsupported,
                    summary: noneSummary,
                    rawDetails: details
                )
            ]
        }

        var results: [CheckResult] = []

        let cycleCount = intValue("CycleCount", from: props) ?? 0
        let designCapacity = intValue("DesignCapacity", from: props) ?? 0
        let rawMaxCapacity = intValue("AppleRawMaxCapacity", from: props) ?? 0
        let nominalCapacity = intValue("NominalChargeCapacity", from: props) ?? 0
        /// 注意：Apple Silicon 上这是 0-100 的「充电上限」而非健康度，开启优化电池充电时常为 80。
        let chargeLimitPercent = intValue("MaxCapacity", from: props)
        let stateOfCharge = intValue("CurrentCapacity", from: props)
        let isCharging = (props["IsCharging"] as? Bool) ?? false
        let externalConnected = (props["ExternalConnected"] as? Bool) ?? false

        // 健康度：来源优先级 系统报告 > 标称容量 > 原始容量
        // 原始容量会随电量/温度漂移，且不含电池保留容量，只作为最后兜底并明确标注。
        let systemPercent = systemMaximumCapacityPercent()
        var health: Double?
        var healthSource: String = ""
        if let systemPercent {
            health = Double(systemPercent)
            healthSource = L("macOS 系统报告的最大容量", "Maximum Capacity reported by macOS")
        } else if designCapacity > 0 && nominalCapacity > 0 {
            health = Double(nominalCapacity) / Double(designCapacity) * 100.0
            healthSource = L("标称容量 ÷ 设计容量（近似系统显示值）", "Nominal capacity ÷ design capacity (close to what macOS shows)")
        } else if designCapacity > 0 && rawMaxCapacity > 0 {
            health = Double(rawMaxCapacity) / Double(designCapacity) * 100.0
            healthSource = L("原始容量 ÷ 设计容量（未经补偿，仅供参考）", "Raw capacity ÷ design capacity (uncompensated, for reference only)")
        }

        var details: [String: String] = [
            L("循环次数", "Cycle count"): "\(cycleCount)",
            L("设计容量(mAh)", "Design capacity (mAh)"): designCapacity > 0 ? "\(designCapacity)" : "N/A",
            L("标称满充容量(mAh)", "Nominal charge capacity (mAh)"): nominalCapacity > 0 ? "\(nominalCapacity)" : "N/A",
            L("原始满充容量(mAh)", "Raw max capacity (mAh)"): rawMaxCapacity > 0 ? "\(rawMaxCapacity)" : "N/A",
        ]
        if let systemPercent {
            details[L("系统报告最大容量", "System-reported maximum capacity")] = "\(systemPercent)%"
        }
        if let limit = chargeLimitPercent, limit > 0 && limit <= 100 {
            // 这是充电上限，不是健康度。长期插电+优化电池充电时系统会主动压到 80% 左右。
            details[L("当前充电上限", "Current charge limit")] = "\(limit)%"
        }
        if let soc = stateOfCharge {
            details[L("当前电量", "Current charge")] = "\(soc)%"
        }
        if let temperature = batteryTemperatureC(props: props) {
            details[L("电池温度", "Battery temperature")] = String(format: "%.1f °C", temperature)
        }
        details[L("是否充电中", "Charging")] = isCharging ? L("是", "Yes") : L("否", "No")
        details[L("是否接电源", "Power connected")] = externalConnected ? L("是", "Yes") : L("否", "No")
        if externalConnected && !isCharging {
            details[L("供电说明", "Power note")] = L(
                "已接电源但未在充电：macOS 的「优化电池充电」会长期把电量限制在 80% 左右以减缓老化，这属于系统正常的电池保护策略，不代表电池故障，也不影响上面的健康度数值。",
                "Powered but not charging: macOS Optimized Battery Charging intentionally holds the charge near 80% during long periods on power to slow aging. This is normal protection, not a fault, and does not affect the health figure above."
            )
        }
        if let serial = props["BatterySerialNumber"] as? String {
            details[L("电池序列号", "Battery serial number")] = serial
        }
        if let adapterDetails = props["AdapterDetails"] as? [String: Any],
           let watts = adapterDetails["Watts"] as? Int {
            details[L("当前充电器功率", "Charger wattage")] = "\(watts)W"
        }

        // 循环次数交叉核对
        if let ioregCount = ioregCycleCount(), ioregCount != cycleCount {
            results.append(CheckResult(
                id: "battery.cycleCount.crosscheck",
                title: L("电池循环次数交叉核对", "Battery cycle count cross-check"),
                status: .redFlag,
                summary: L("两种方式读到的循环次数不一致（\(cycleCount) vs \(ioregCount)），电池数据可能被篡改", "Two independent readings of the cycle count disagree (\(cycleCount) vs \(ioregCount)). The battery data may have been tampered with."),
                rawDetails: [L("IOKit 读取", "IOKit reading"): "\(cycleCount)", L("ioreg 读取", "ioreg reading"): "\(ioregCount)"],
                isRedFlagHeadline: L("⛔ 电池循环次数两种读取方式结果不一致，可能被人为修改过，不要仅凭软件显示的数字判断电池成色，建议实际观察续航表现。", "⛔ The battery cycle count reads differently from two sources and may have been altered. Don't judge the battery by the number on screen alone; check how long it actually lasts.")
            ))
        }

        // 循环次数本体判断（大白话换算：iPhone/Mac 电池设计寿命常见参考线在 1000 次左右）
        let cycleStatus: CheckStatus = cycleCount > 1000 ? .warning : .pass
        let usageHint: String
        switch cycleCount {
        case 0...30: usageHint = L("几乎全新，使用时间很短", "nearly new, barely used")
        case 31...200: usageHint = L("轻度使用，大约几个月到一年", "light use, roughly a few months to a year")
        case 201...500: usageHint = L("中度使用，属于正常二手成色", "moderate use, normal for a used Mac")
        case 501...1000: usageHint = L("使用较多，电池已有一定衰减", "heavy use, the battery has worn somewhat")
        default: usageHint = L("循环次数偏高，电池健康度可能明显下降，建议议价或准备换电池", "high cycle count, battery health may be noticeably lower; negotiate the price or plan for a battery replacement")
        }
        results.append(CheckResult(
            id: "battery.cycleCount",
            title: L("电池循环次数", "Battery cycle count"),
            status: cycleStatus,
            summary: L("循环 \(cycleCount) 次 —— \(usageHint)", "\(cycleCount) cycles — \(usageHint)"),
            rawDetails: details
        ))

        // 电池健康度
        if let health {
            let healthStatus: CheckStatus = health >= 80 ? .pass : (health >= 60 ? .warning : .redFlag)
            let headline: String? = health < 60
                ? L("⛔ 电池健康度仅 \(Int(health))%，日常使用可能出现续航明显缩水或自动关机，建议购买前要求更换电池或大幅议价。", "⛔ Battery health is only \(Int(health))%. Expect much shorter battery life or sudden shutdowns. Ask for a battery replacement or a big discount before buying.")
                : nil
            var healthDetails = details
            healthDetails[L("健康度数据来源", "Health data source")] = healthSource
            // 系统报告值与系统设置一致时，明确在摘要里标出来源，用户一眼能看到那个 92%。
            let summary: String
            if let systemPercent {
                summary = L("系统报告最大容量 \(systemPercent)%", "System-reported maximum capacity \(systemPercent)%")
                    + (health >= 80 ? L("，状态良好", ", in good shape") : health >= 60 ? L("，有明显衰减但可用", ", noticeably worn but usable") : L("，衰减严重", ", badly worn"))
            } else {
                summary = L("健康度约 \(Int(health))%", "Health about \(Int(health))%")
                    + (health >= 80 ? L("，状态良好", ", in good shape") : health >= 60 ? L("，有明显衰减但可用", ", noticeably worn but usable") : L("，衰减严重", ", badly worn"))
            }
            results.append(CheckResult(
                id: "battery.health",
                title: L("电池健康", "Battery health"),
                status: healthStatus,
                summary: summary,
                rawDetails: healthDetails,
                isRedFlagHeadline: headline
            ))
        } else {
            results.append(CheckResult(
                id: "battery.health",
                title: L("电池健康", "Battery health"),
                status: .warning,
                summary: L("本机型未提供标准健康度数据，仅供参考原始容量数值", "This model doesn't report a standard health figure; see the raw capacity numbers for reference"),
                rawDetails: details
            ))
        }

        return results
    }
}
