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
