import Foundation

/// 账号归属确认：检测到 Apple ID 后由用户回答"是不是你的账号"，按账号记忆答案。
/// nil=尚未回答，true=我的，false=不是我的。答案按账号分别保存，换账号不会串。
enum AccountOwnership {
    static let storageKeyPrefix = "accountOwnership."

    static func answer(for account: String) -> Bool? {
        let key = storageKeyPrefix + account
        guard UserDefaults.standard.object(forKey: key) != nil else { return nil }
        return UserDefaults.standard.bool(forKey: key)
    }

    static func set(_ account: String, isMine: Bool) {
        UserDefaults.standard.set(isMine, forKey: storageKeyPrefix + account)
    }
}

/// A7：监管与锁定检测——二手交易里最容易被忽视、后果最重的一类问题。
/// 企业 MDM 监管命中即红旗（重装系统也解决不了），不随账号确认降级。
/// Apple ID / 激活锁则先问用户"是不是你的账号"：是则忽略，否则报警。
enum ManagementService {

    // MARK: - MDM 监管

    private struct MDMEnrollmentStatus {
        var enrolledViaDEP: Bool?
        var mdmEnrolled: Bool?
        var rawOutput: String
    }

    private static func mdmEnrollmentStatus() -> MDMEnrollmentStatus {
        let output = ShellRunner.run("/usr/bin/profiles", ["status", "-type", "enrollment"])
        func flag(after marker: String) -> Bool? {
            guard let range = output.range(of: marker) else { return nil }
            let tail = output[range.upperBound...].trimmingCharacters(in: .whitespaces)
            if tail.hasPrefix("Yes") { return true }
            if tail.hasPrefix("No") { return false }
            return nil
        }
        return MDMEnrollmentStatus(
            enrolledViaDEP: flag(after: "Enrolled via DEP:"),
            mdmEnrolled: flag(after: "MDM enrollment:"),
            rawOutput: output
        )
    }

    private static func installedConfigurationProfilesSummary() -> (count: Int?, rawOutput: String) {
        let output = ShellRunner.run("/usr/bin/profiles", ["list", "-all"])
        // 无管理员权限时该命令通常直接报错或输出为空，如实降级而不是伪造结果。
        let profileLines = output.components(separatedBy: "\n").filter { $0.contains("profileIdentifier") }
        if output.isEmpty || output.lowercased().contains("you need to run this tool as root") {
            return (nil, output)
        }
        return (profileLines.count, output)
    }

    // MARK: - MDM 绕过痕迹（issue #2）

    /// 与设备注册/MDM 相关的 Apple 域名。绕过脚本会在 hosts 里把它们指向 0.0.0.0，
    /// 让机器「联系不上」DEP 服务器，从而表面上显示「未监管」。
    static let enrollmentDomains = [
        "deviceenrollment.apple.com",
        "mdmenrollment.apple.com",
        "iprofiles.apple.com",
        "acmdm.apple.com",
    ]

    struct MDMBypassEvidence {
        var blockedHosts: [String] = []      // hosts 中被重定向的注册域名（原始行）
        var forgedMarkers: [String] = []     // 被伪造的云配置标记文件
        var isSuspicious: Bool { !blockedHosts.isEmpty || !forgedMarkers.isEmpty }
    }

    /// 解析 hosts 文本，找出把注册域名重定向到任意地址的有效行（忽略注释）。纯函数，便于测试。
    static func blockedEnrollmentHosts(inHostsFile text: String) -> [String] {
        var hits: [String] = []
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.components(separatedBy: "#").first?.trimmingCharacters(in: .whitespaces) ?? ""
            let tokens = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map { $0.lowercased() }
            guard tokens.count >= 2 else { continue }
            let hostnames = tokens.dropFirst().map { $0.hasSuffix(".") ? String($0.dropLast()) : $0 }
            if hostnames.contains(where: { enrollmentDomains.contains($0) }) {
                hits.append(line)
            }
        }
        return hits
    }

    private static let cloudConfigDir = "/var/db/ConfigurationProfiles/Settings"

    private static func mdmBypassEvidence(mdmEnrolled: Bool?) -> MDMBypassEvidence {
        var evidence = MDMBypassEvidence()
        if let hosts = try? String(contentsOfFile: "/etc/hosts", encoding: .utf8) {
            evidence.blockedHosts = blockedEnrollmentHosts(inHostsFile: hosts)
        }
        // 正常机器只会有 .cloudConfigNoActivationRecord（无 DEP 记录）或 .cloudConfigHasActivationRecord（有记录）。
        // 绕过脚本的固定套路是：删掉 HasActivationRecord / RecordFound，再 touch
        // .cloudConfigProfileInstalled + .cloudConfigRecordNotFound 伪装成「描述文件已装好、查无记录」。
        // 「声称已装描述文件」却又「没有被 MDM 监管」，两者自相矛盾，即为伪造痕迹。
        let fm = FileManager.default
        func exists(_ name: String) -> Bool { fm.fileExists(atPath: "\(cloudConfigDir)/\(name)") }
        if exists(".cloudConfigProfileInstalled"), exists(".cloudConfigRecordNotFound"), mdmEnrolled != true {
            evidence.forgedMarkers = [".cloudConfigProfileInstalled", ".cloudConfigRecordNotFound"]
        }
        return evidence
    }

    // MARK: - Apple ID / 查找我的 Mac

    /// 读出当前登录的 Apple ID 账号（邮箱）。读不到返回 nil（未登录或无法解析）。
    private static func signedInAppleID() -> String? {
        let output = ShellRunner.run("/usr/bin/defaults", ["read", "MobileMeAccounts", "Accounts"])
        // defaults 输出形如：AccountID = "hfgang@gmail.com";
        guard let r = output.range(of: #"AccountID\s*=\s*"[^"]+""#, options: .regularExpression) else {
            return output.contains("AccountID") ? "" : nil // 有字段但解析不出，用空串代表"已登录但账号未知"
        }
        let matched = String(output[r])
        guard let q1 = matched.firstIndex(of: "\""), let q2 = matched.lastIndex(of: "\""), q1 < q2 else {
            return ""
        }
        return String(matched[matched.index(after: q1)..<q2])
    }

    /// 区分「系统里根本没有账号」和「有账号字段但没解析出来」，避免把读取失败误当未登录。
    private static func appleIDStoreDescription() -> String {
        let storePath = NSHomeDirectory() + "/Library/Preferences/MobileMeAccounts.plist"
        guard FileManager.default.fileExists(atPath: storePath) else {
            return L("未找到系统账号配置文件（通常表示未登录）", "No system account store file (usually means not signed in)")
        }
        let output = ShellRunner.run("/usr/bin/defaults", ["read", "MobileMeAccounts", "Accounts"])
        if output.contains("AccountID") {
            return L("检测到账号字段但无法读出账号，请到「系统设置 > 用户与群组」确认", "Account field found but couldn’t be read; check System Settings > Users & Groups")
        }
        return L("系统账号为空（未登录 Apple ID）", "System account store is empty (not signed in)")
    }

    // MARK: - 激活锁

    private static func activationLockStatus() -> String {
        let sp = HardwareProbe.systemProfilerHardwareJSON()
        return (sp["activation_lock_status"] as? String) ?? ""
    }

    // MARK: - 汇总检测

    static func runAll() -> [CheckResult] {
        var results: [CheckResult] = []

        // MDM 监管是客观事实，与账号归属无关，始终独立报警。
        let mdm = mdmEnrollmentStatus()
        let profiles = installedConfigurationProfilesSummary()
        var mdmDetails: [String: String] = [
            L("DEP 自动注册", "DEP auto-enrollment"): mdm.enrolledViaDEP.map { $0 ? L("是", "Yes") : L("否", "No") } ?? L("未知", "Unknown"),
            L("MDM 已监管", "MDM supervised"): mdm.mdmEnrolled.map { $0 ? L("是", "Yes") : L("否", "No") } ?? L("未知", "Unknown"),
        ]
        if let count = profiles.count {
            mdmDetails[L("已安装配置描述文件数量", "Installed configuration profiles")] = "\(count)"
        } else {
            mdmDetails[L("配置描述文件列表", "Configuration profiles")] = L("需要管理员权限，本次未能读取完整列表", "Admin rights needed; the full list couldn’t be read this time")
        }

        let bypass = mdmBypassEvidence(mdmEnrolled: mdm.mdmEnrolled)
        mdmDetails[L("hosts 屏蔽注册域名", "Enrollment domains blocked in hosts")] =
            bypass.blockedHosts.isEmpty ? L("无", "None") : bypass.blockedHosts.joined(separator: "; ")
        mdmDetails[L("伪造的云配置标记", "Forged cloud-config markers")] =
            bypass.forgedMarkers.isEmpty ? L("无", "None") : bypass.forgedMarkers.joined(separator: ", ")

        if mdm.mdmEnrolled != true, bypass.isSuspicious {
            var clues: [String] = []
            if !bypass.blockedHosts.isEmpty {
                clues.append(L("hosts 文件屏蔽了 Apple 设备注册服务器", "the hosts file blocks Apple's device-enrollment servers"))
            }
            if !bypass.forgedMarkers.isEmpty {
                clues.append(L("系统里有被手工伪造的「已跳过注册」标记文件", "hand-forged \"enrollment skipped\" marker files exist"))
            }
            results.append(CheckResult(
                id: "management.mdm",
                title: L("MDM 设备监管", "MDM Supervision"),
                status: .redFlag,
                summary: L("疑似已用脚本绕过 MDM：", "MDM appears to have been bypassed with a script: ")
                    + clues.joined(separator: L("；", "; ")),
                rawDetails: mdmDetails,
                isRedFlagHeadline: L(
                    "⛔ 这台机器表面显示「未监管」，但发现了绕过 MDM 的痕迹（\(clues.joined(separator: "、"))）。这通常意味着它属于某个企业/学校、仍在 Apple 的设备注册名单里，只是被脚本临时挡住了。一旦抹掉重装、升级系统或 hosts 被还原，就会被重新锁回原单位的管理。请向单位 IT 确认这台设备的监管归属，或要求卖家提供从原单位解绑的证明。",
                    "⛔ This Mac looks unsupervised, but there are signs that MDM was bypassed (\(clues.joined(separator: "; "))). This usually means it still belongs to a company or school and remains in Apple's device-enrollment program — the enrollment is only being blocked by a script. Erasing, reinstalling or updating macOS, or restoring the hosts file, will put it back under the organization's management. Check with your IT department, or ask the seller for proof it was released by the original organization."
                )
            ))
        } else if mdm.mdmEnrolled == true {
            results.append(CheckResult(
                id: "management.mdm",
                title: L("MDM 设备监管", "MDM Supervision"),
                status: .redFlag,
                summary: L("此机已被 MDM（移动设备管理）监管", "This Mac is under MDM (mobile device management) supervision"),
                rawDetails: mdmDetails,
                isRedFlagHeadline: L("⛔ 此机正被企业/学校的 MDM 系统监管，对方可以远程施加限制、甚至远程抹除数据，重装系统通常也无法解除（尤其是 DEP 自动注册的情况）。请向单位 IT 确认归属，或要求卖家提供从原单位解绑的证明。", "⛔ This Mac is managed by a company or school MDM system. They can restrict it remotely or even erase it, and reinstalling macOS usually won’t remove this (especially with DEP auto-enrollment). Check with your IT department, or ask the seller for proof it was released by the original organization.")
            ))
        } else if mdm.enrolledViaDEP == true {
            results.append(CheckResult(
                id: "management.mdm",
                title: L("MDM 设备监管", "MDM Supervision"),
                status: .warning,
                summary: L("此机存在 DEP 自动注册记录，虽当前未监管，但重装后可能被自动拉回监管", "This Mac has a DEP auto-enrollment record. It isn’t supervised now, but it may be pulled back under management after a reinstall"),
                rawDetails: mdmDetails,
                isRedFlagHeadline: L("⚠️ 此机在 Apple 的 DEP 名单中有记录，一旦联网重装系统，有可能被原企业自动重新监管。建议交易前让卖家联系原企业从 DEP 中移除此设备。", "⚠️ This Mac is listed in Apple’s DEP program. If macOS is reinstalled while online, the original organization may automatically manage it again. Before buying, ask the seller to have that organization remove it from DEP.")
            ))
        } else if mdm.mdmEnrolled == nil {
            results.append(CheckResult(
                id: "management.mdm",
                title: L("MDM 设备监管", "MDM Supervision"),
                status: .warning,
                summary: L("未能确认监管状态（命令执行异常），建议手动检查「系统设置 > 隐私与安全性 > 描述文件与设备管理」", "Couldn’t confirm supervision status (the command failed). Check manually in System Settings > Privacy & Security > Profiles & Device Management"),
                rawDetails: mdmDetails
            ))
        } else {
            results.append(CheckResult(
                id: "management.mdm",
                title: L("MDM 设备监管", "MDM Supervision"),
                status: .pass,
                summary: L("未检测到 MDM 监管", "No MDM supervision found"),
                rawDetails: mdmDetails
            ))
        }

        // Apple ID：显示账号，问用户"是不是你的"，答案按账号记忆。
        let account = signedInAppleID()
        let appleIDResult: CheckResult
        if let account = account, !account.isEmpty {
            let answer = AccountOwnership.answer(for: account)
            var details = [L("当前登录账号", "Signed-in account"): account]
            switch answer {
            case .some(true):
                appleIDResult = CheckResult(
                    id: "management.appleID",
                    title: L("Apple ID 登录状态", "Apple ID Sign-in"),
                    status: .pass,
                    summary: L("已登录 \(account) —— 已确认是你自己的账号，忽略此项", "Signed in as \(account) — confirmed as yours, ignoring this item"),
                    rawDetails: details
                )
            case .some(false):
                details[L("你的确认", "Your answer")] = L("不是我的账号", "Not my account")
                appleIDResult = CheckResult(
                    id: "management.appleID",
                    title: L("Apple ID 登录状态", "Apple ID Sign-in"),
                    status: .redFlag,
                    summary: L("已登录 \(account) —— 已确认不是你的账号", "Signed in as \(account) — confirmed not yours"),
                    rawDetails: details,
                    isRedFlagHeadline: L("⛔ 本机登录着 \(account)，而你确认这不是你的账号。这说明原机主没有退出登录——过户前必须让对方在「系统设置 > 用户」里退出 Apple ID，否则你无法正常使用 iCloud、App Store 等服务，机器也可能被远程锁定。", "⛔ \(account) is signed in and you confirmed it isn’t yours. The previous owner never signed out. Have them sign out in System Settings before the handover, or you won’t be able to use iCloud / the App Store and the Mac may be locked remotely.")
                )
            case nil:
                appleIDResult = CheckResult(
                    id: "management.appleID",
                    title: L("Apple ID 登录状态", "Apple ID Sign-in"),
                    status: .warning,
                    summary: L("检测到已登录账号 \(account) —— 请确认这是不是你的账号", "Signed in as \(account) — please confirm whether this is your account"),
                    rawDetails: details,
                    needsAccountConfirmation: true,
                    accountID: account
                )
            }
        } else if account != nil {
            // 读到了账号字段但解析不出邮箱：不能当成"没登录"，提示用户手动确认
            appleIDResult = CheckResult(
                id: "management.appleID",
                title: L("Apple ID 登录状态", "Apple ID Sign-in"),
                status: .warning,
                summary: L("检测到账号字段，但无法读出具体账号，请手动确认", "An account field exists but the address couldn’t be read; please check manually"),
                rawDetails: [L("账号配置状态", "Account store status"): appleIDStoreDescription()]
            )
        } else {
            appleIDResult = CheckResult(
                id: "management.appleID",
                title: L("Apple ID 登录状态", "Apple ID Sign-in"),
                status: .pass,
                summary: L("未登录 Apple ID", "No Apple ID signed in"),
                rawDetails: [L("iCloud 账户", "iCloud account"): appleIDStoreDescription()]
            )
        }
        results.append(appleIDResult)

        // 激活锁：与账号确认联动；未确认前不报警，只提示先回答上面的账号问题。
        let lockStatus = activationLockStatus()
        let isLocked = lockStatus.lowercased().contains("enabled")
        if !lockStatus.isEmpty {
            let lockResult: CheckResult
            let sharedDetails = [L("激活锁原始状态", "Activation Lock raw status"): lockStatus]
            let accountOwned = account.flatMap { AccountOwnership.answer(for: $0) }
            if isLocked && accountOwned == .some(true) {
                lockResult = CheckResult(
                    id: "management.activationLock",
                    title: L("查找我的 Mac / 激活锁", "Find My Mac / Activation Lock"),
                    status: .pass,
                    summary: L("查找我的 Mac 已开启 —— 已确认是你自己的账号，属正常防盗保护", "Find My Mac is on — your confirmed account, normal theft protection"),
                    rawDetails: sharedDetails
                )
            } else if isLocked && accountOwned == .some(false) {
                lockResult = CheckResult(
                    id: "management.activationLock",
                    title: L("查找我的 Mac / 激活锁", "Find My Mac / Activation Lock"),
                    status: .redFlag,
                    summary: L("激活锁开启，且账号不是你的", "Activation Lock is on and the account isn’t yours"),
                    rawDetails: sharedDetails,
                    isRedFlagHeadline: L("⛔ 此机的激活锁（查找我的 Mac）仍处于开启状态，且登录账号不是你的。卖家必须当场用自己的 Apple ID 密码关闭并退出，否则这台机器有很大风险被锁定无法使用，切勿付款。", "⛔ Activation Lock is still on and the signed-in account isn’t yours. The seller must turn it off and sign out on the spot, or this Mac may be locked and unusable. Do not pay.")
                )
            } else if isLocked {
                // 账号还没确认：先提示，不直接报警
                lockResult = CheckResult(
                    id: "management.activationLock",
                    title: L("查找我的 Mac / 激活锁", "Find My Mac / Activation Lock"),
                    status: .warning,
                    summary: L("激活锁已开启 —— 请先确认上面的账号是不是你的", "Activation Lock is on — first confirm whether the account above is yours"),
                    rawDetails: sharedDetails
                )
            } else {
                lockResult = CheckResult(
                    id: "management.activationLock",
                    title: L("查找我的 Mac / 激活锁", "Find My Mac / Activation Lock"),
                    status: .pass,
                    summary: L("激活锁已关闭", "Activation Lock is off"),
                    rawDetails: sharedDetails
                )
            }
            results.append(lockResult)
        }

        return results
    }
}
