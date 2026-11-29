import AppKit

/// 控制 PROLED MacBook Pro 背面發光的 Apple 標誌。
/// 使用 Apple 官方支援文件公布的方法（support.apple.com/149248）：
///   關閉：sudo defaults write com.apple.CoreBrightness LEBacklightMode -int 0
///   恢復：sudo defaults delete com.apple.CoreBrightness LEBacklightMode
/// 需要管理者密碼，由 macOS 原生的密碼視窗詢問；本 App 不會看到或儲存密碼。
enum LogoLight {
    enum Outcome {
        case done
        case cancelled
        case failed(String)
    }

    static func setGlow(off: Bool) -> Outcome {
        let command = off
            ? "/usr/bin/defaults write com.apple.CoreBrightness LEBacklightMode -int 0"
            : "/usr/bin/defaults delete com.apple.CoreBrightness LEBacklightMode 2>/dev/null; exit 0"
        let prompt = off
            ? L("SameOldMac 要關閉背面 Apple 標誌的發光。", "SameOldMac wants to turn off the glowing Apple logo.")
            : L("SameOldMac 要恢復背面 Apple 標誌的發光。", "SameOldMac wants to restore the glowing Apple logo.")
        return Admin.run(command, prompt: prompt)
    }
}

/// 以管理者權限執行一行指令；密碼由 macOS 原生視窗詢問，App 看不到也不會儲存。
enum Admin {
    static func run(_ command: String, prompt: String) -> LogoLight.Outcome {
        let source = "do shell script \"\(command)\" with prompt \"\(prompt)\" with administrator privileges"
        var error: NSDictionary?
        guard let script = NSAppleScript(source: source) else { return .failed("AppleScript") }
        script.executeAndReturnError(&error)
        if let error {
            if (error[NSAppleScript.errorNumber] as? Int) == -128 { return .cancelled }   // 使用者按取消
            return .failed(error[NSAppleScript.errorMessage] as? String ?? "\(error)")
        }
        return .done
    }
}

/// macOS 27.3 的「系統與 App 保護覆寫」透明度指示（動態島／選單列裡的藍色圖示＋數字）。
/// 方法來自 9to5Mac 公開的做法：關閉內部功能旗標 AX_TRANSPARENCY_INDICATOR，重新開機後生效。
/// 這不會撤銷任何 App 的權限，只是不再顯示提示。
enum TransparencyIndicator {
    static func setHidden(_ hidden: Bool) -> LogoLight.Outcome {
        let command = hidden
            ? "/bin/mkdir -p /Library/Preferences/FeatureFlags/Domain && /usr/bin/defaults write /Library/Preferences/FeatureFlags/Domain/TCC AX_TRANSPARENCY_INDICATOR -dict Enabled -bool false"
            : "/usr/bin/defaults delete /Library/Preferences/FeatureFlags/Domain/TCC AX_TRANSPARENCY_INDICATOR 2>/dev/null; exit 0"
        let prompt = hidden
            ? L("SameOldMac 要隱藏「系統與 App 保護覆寫」指示。", "SameOldMac wants to hide the System & App Protection Override indicator.")
            : L("SameOldMac 要恢復顯示「系統與 App 保護覆寫」指示。", "SameOldMac wants to show the System & App Protection Override indicator again.")
        return Admin.run(command, prompt: prompt)
    }

    /// 隱私權與安全性設定
    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension")!
}
