import Foundation

/// 介面語言：選單裡可選「自動／繁體中文／English／日本語」。
/// 自動 = 系統偏好語言是中文就用中文、日文就用日文，其他一律英文。
enum UILanguage: String, CaseIterable {
    case auto, zh, en, ja

    var title: String {
        switch self {
        case .auto: return L("自動（跟隨系統）", "Automatic (system)")
        case .zh: return "繁體中文"
        case .en: return "English"
        case .ja: return "日本語"
        }
    }

    static var current: UILanguage {
        get { UILanguage(rawValue: UserDefaults.standard.string(forKey: "language") ?? "") ?? .auto }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "language") }
    }

    /// 實際使用的語言
    static var resolved: UILanguage {
        if current != .auto { return current }
        let pref = Locale.preferredLanguages.first ?? "en"
        if pref.hasPrefix("zh") { return .zh }
        if pref.hasPrefix("ja") { return .ja }
        return .en
    }
}

var isChinese: Bool { UILanguage.resolved == .zh }

/// 在地化：L("中文", "English")；日文從 Japanese.swift 的對照表用英文原句查，
/// 含變數的句子直接傳 ja: 參數。
func L(_ zh: String, _ en: String, ja: String? = nil) -> String {
    switch UILanguage.resolved {
    case .zh: return zh
    case .ja: return ja ?? japanese[en] ?? en
    default: return en
    }
}

/// 專案與作者網址
let authorURL = URL(string: "https://github.com/lumitaketime")!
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
            "notchWidth": 0.0,          // 0 = 自動（依動態島保留區寬度）
            "includeExternal": false,   // 預設只處理內建螢幕
            "restoreOnQuit": true,
            "hideMenuIcon": false,
            "alwaysOverlay": false,
            "notchOnTop": true,
            "tidyMenuBar": false,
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

    /// 一律用浮層（不改桌布）。預設只有影片桌布才用浮層。
    var alwaysOverlay: Bool {
        get { d.bool(forKey: "alwaysOverlay") }
        set { d.set(newValue, forKey: "alwaysOverlay") }
    }

    /// 瀏海另外畫在最上層（選單列與動態島之上）
    var notchOnTop: Bool {
        get { d.bool(forKey: "notchOnTop") }
        set { d.set(newValue, forKey: "notchOnTop") }
    }

    /// 收納選單列圖示（Hidden Bar 式的分隔線）
    var tidyMenuBar: Bool {
        get { d.bool(forKey: "tidyMenuBar") }
        set { d.set(newValue, forKey: "tidyMenuBar") }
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
    /// 存成 ~/Library/Application Support/SameOldMac/originals.json，跟產生的桌布放在一起，
    /// 這樣就算 App 改版、設定被重置，也找得回原本的桌布。
    var originals: [String: OriginalInfo] {
        get {
            if let data = try? Data(contentsOf: Self.originalsFile),
               let map = try? JSONDecoder().decode([String: OriginalInfo].self, from: data) {
                return map
            }
            // 舊版存在 UserDefaults
            if let data = d.data(forKey: "originals"),
               let map = try? JSONDecoder().decode([String: OriginalInfo].self, from: data) {
                return map
            }
            return [:]
        }
        set {
            guard let data = try? JSONEncoder().encode(newValue) else { return }
            try? FileManager.default.createDirectory(at: Self.originalsFile.deletingLastPathComponent(),
                                                     withIntermediateDirectories: true)
            try? data.write(to: Self.originalsFile, options: .atomic)
        }
    }

    static let originalsFile: URL = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("SameOldMac/originals.json")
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
