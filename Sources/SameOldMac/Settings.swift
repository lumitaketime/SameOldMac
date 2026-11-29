import Foundation

/// 介面語言：系統偏好語言是中文就用中文，其他一律英文。
let isChinese: Bool = Locale.preferredLanguages.first?.hasPrefix("zh") ?? false

/// 小型在地化工具：L("中文", "English")
func L(_ zh: String, _ en: String) -> String { isChinese ? zh : en }

/// 專案網址（上傳 GitHub 後改成你自己的帳號）
let projectURL = URL(string: "https://github.com/lumitaketime/SameOldMac")!

/// 遮蔽樣式
enum HideMode: String, CaseIterable, Sendable {
    /// 舊款瀏海＋透明選單列（macOS 26 之後的選單列樣子）
    case classicNotch
    /// 舊款瀏海＋半透明毛玻璃選單列（macOS 12–15 的舊機樣子）
    case classicNotchFrosted
    /// 整條選單列變黑（TopNotch 的做法）
    case fullBar

    var title: String {
        switch self {
        case .classicNotch:
            return L("仿舊款瀏海（透明選單列）", "Classic notch – clear menu bar")
        case .classicNotchFrosted:
            return L("仿舊款瀏海＋半透明選單列", "Classic notch – translucent menu bar")
        case .fullBar:
            return L("全黑選單列", "Black menu bar")
        }
    }

    var drawsNotch: Bool { self != .fullBar }
    var frosted: Bool { self == .classicNotchFrosted }
}

/// 使用者設定（存在 UserDefaults）
final class Settings {
    static let shared = Settings()
    private let d = UserDefaults.standard

    private init() {
        d.register(defaults: [
            "enabled": true,
            "mode": HideMode.classicNotch.rawValue,
            "extraHeight": 0.0,
            "notchWidth": 0.0,          // 0 = 自動（依靈動島保留區寬度）
            "includeExternal": false,   // 預設只處理內建螢幕
            "restoreOnQuit": true,
            "hideMenuIcon": false,
        ])
    }

    var enabled: Bool {
        get { d.bool(forKey: "enabled") }
        set { d.set(newValue, forKey: "enabled") }
    }

    var mode: HideMode {
        get { HideMode(rawValue: d.string(forKey: "mode") ?? "") ?? .classicNotch }
        set { d.set(newValue.rawValue, forKey: "mode") }
    }

    /// 黑色區域額外加高（pt），可為負值
    var extraHeight: Double {
        get { d.double(forKey: "extraHeight") }
        set { d.set(newValue, forKey: "extraHeight") }
    }

    /// 仿瀏海寬度（pt），0 = 自動
    var notchWidth: Double {
        get { d.double(forKey: "notchWidth") }
        set { d.set(newValue, forKey: "notchWidth") }
    }

    var includeExternal: Bool {
        get { d.bool(forKey: "includeExternal") }
        set { d.set(newValue, forKey: "includeExternal") }
    }

    var restoreOnQuit: Bool {
        get { d.bool(forKey: "restoreOnQuit") }
        set { d.set(newValue, forKey: "restoreOnQuit") }
    }

    /// 隱藏選單列上的 SameOldMac 圖示（再從「應用程式」打開一次就會出現）
    var hideMenuIcon: Bool {
        get { d.bool(forKey: "hideMenuIcon") }
        set { d.set(newValue, forKey: "hideMenuIcon") }
    }

    /// 背面 Apple 標誌：上次由本 App 設定的狀態（nil = 沒設定過 / 不知道）
    var logoGlowOff: Bool? {
        get { d.object(forKey: "logoGlowOff") as? Bool }
        set { d.set(newValue, forKey: "logoGlowOff") }
    }

    /// 產生出來的桌布檔名 → 原始桌布資訊（用來還原、或設定改變時重畫）
    var originals: [String: OriginalInfo] {
        get {
            guard let data = d.data(forKey: "originals"),
                  let map = try? JSONDecoder().decode([String: OriginalInfo].self, from: data)
            else { return [:] }
            return map
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) {
                d.set(data, forKey: "originals")
            }
        }
    }
}

/// 原始桌布的路徑與顯示方式
struct OriginalInfo: Codable, Sendable {
    var path: String
    /// NSImageScaling 的 rawValue
    var scaling: UInt
    var clip: Bool
    /// 背景填色（sRGB 0–1），沒有就是 nil
    var fill: [Double]?
}
