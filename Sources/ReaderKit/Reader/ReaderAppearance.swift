import Foundation

/// 閱讀外觀（Aa 彈出視窗裡的選項）。存在使用者偏好裡，所有書共用。
public struct ReaderAppearance: Codable, Equatable, Sendable {
    public static let fontSizes: [Double] = [14, 16, 18, 20, 22, 24, 27, 30, 34, 38, 44]

    public var fontSizeIndex: Int = 4
    public var font: ReaderFont = .original
    public var theme: ReaderTheme = .white
    /// 系統是深色模式時一律用夜間
    public var autoNight: Bool = true
    /// 行距：字高的幾倍
    public var lineHeight: Double = 1.8
    /// 左右邊界：頁寬的幾分之幾
    public var margin: Double = 0.085
    public var turnStyle: PageTurnStyle = .curl
    public var layout: LayoutMode = .auto
    /// 灰、夜間背景時，PDF 的黑字白底反過來
    public var invertsPages: Bool = true

    public static let lineHeightRange = 1.3 ... 2.6
    public static let marginRange = 0.02 ... 0.22

    public init() {}

    enum CodingKeys: String, CodingKey {
        case fontSizeIndex, font, theme, autoNight, lineHeight, turnStyle, layout, invertsPages
        case margin = "marginRatio"
    }

    /// 0.3.0 以前：行距、邊界各三段
    private enum OldKeys: String, CodingKey { case lineSpacing, margin }

    public var fontSize: Double {
        Self.fontSizes[min(max(fontSizeIndex, 0), Self.fontSizes.count - 1)]
    }
    public var canGrow: Bool { fontSizeIndex < Self.fontSizes.count - 1 }
    public var canShrink: Bool { fontSizeIndex > 0 }

    public func effectiveTheme(systemIsDark: Bool) -> ReaderTheme {
        autoNight && systemIsDark ? .night : theme
    }

    // 舊版存的設定少了欄位時，用預設值補上
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ReaderAppearance()
        fontSizeIndex = (try? c.decodeIfPresent(Int.self, forKey: .fontSizeIndex)) ?? d.fontSizeIndex
        font = (try? c.decodeIfPresent(ReaderFont.self, forKey: .font)) ?? d.font
        theme = (try? c.decodeIfPresent(ReaderTheme.self, forKey: .theme)) ?? d.theme
        autoNight = (try? c.decodeIfPresent(Bool.self, forKey: .autoNight)) ?? d.autoNight
        let old = try? decoder.container(keyedBy: OldKeys.self)
        func number(_ key: CodingKeys, _ oldKey: OldKeys, _ steps: [Double], _ range: ClosedRange<Double>, _ def: Double) -> Double {
            if let v = (try? c.decodeIfPresent(Double.self, forKey: key)) ?? nil, v.isFinite { return min(max(v, range.lowerBound), range.upperBound) }
            if let i = (try? old?.decodeIfPresent(Int.self, forKey: oldKey)) ?? nil { return steps[min(max(i, 0), steps.count - 1)] }
            return def
        }
        lineHeight = number(.lineHeight, .lineSpacing, [1.55, 1.8, 2.1], Self.lineHeightRange, d.lineHeight)
        margin = number(.margin, .margin, [0.055, 0.085, 0.12], Self.marginRange, d.margin)
        invertsPages = (try? c.decodeIfPresent(Bool.self, forKey: .invertsPages)) ?? d.invertsPages
        turnStyle = (try? c.decodeIfPresent(PageTurnStyle.self, forKey: .turnStyle)) ?? d.turnStyle
        layout = (try? c.decodeIfPresent(LayoutMode.self, forKey: .layout)) ?? d.layout
    }
}

public enum ReaderFont: String, Codable, CaseIterable, Sendable, Identifiable {
    case original, pingFang, song, kai, hei

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .original: return "原書字型"
        case .pingFang: return "蘋方"
        case .song: return "宋體"
        case .kai: return "楷體"
        case .hei: return "黑體"
        }
    }

    /// CSS 的 font-family；原書字型是 nil（不覆寫）
    public var cssFamily: String? {
        switch self {
        case .original: return nil
        case .pingFang: return "\"PingFang TC\", sans-serif"
        case .song: return "\"Songti TC\", \"LiSong Pro\", serif"
        case .kai: return "\"Kaiti TC\", \"BiauKai\", serif"
        case .hei: return "\"Heiti TC\", \"PingFang TC\", sans-serif"
        }
    }

    /// 這個字型需要的字體家族（第一個有裝就能用）；用來提示要去「字體簿」下載
    public var familyNames: [String] {
        switch self {
        case .original: return []
        case .pingFang: return ["PingFang TC"]
        case .song: return ["Songti TC", "LiSong Pro"]
        case .kai: return ["Kaiti TC", "BiauKai"]
        case .hei: return ["Heiti TC", "PingFang TC"]
        }
    }
}

public struct ReaderRGB: Codable, Equatable, Sendable {
    public var r: Double, g: Double, b: Double

    public init(hex: UInt32) {
        r = Double((hex >> 16) & 0xFF) / 255
        g = Double((hex >> 8) & 0xFF) / 255
        b = Double(hex & 0xFF) / 255
    }

    public var css: String {
        String(format: "#%02x%02x%02x", Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded()))
    }
}

public enum ReaderTheme: String, Codable, CaseIterable, Sendable, Identifiable {
    case white, sepia, gray, night

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .white: return "白"
        case .sepia: return "米黃"
        case .gray: return "灰"
        case .night: return "夜間"
        }
    }

    public var paper: ReaderRGB {
        switch self {
        case .white: return ReaderRGB(hex: 0xFFFFFF)
        case .sepia: return ReaderRGB(hex: 0xF8F1E3)
        case .gray: return ReaderRGB(hex: 0x4A4A4D)
        case .night: return ReaderRGB(hex: 0x121212)
        }
    }

    public var ink: ReaderRGB {
        switch self {
        case .white: return ReaderRGB(hex: 0x1D1D1F)
        case .sepia: return ReaderRGB(hex: 0x5B4636)
        case .gray: return ReaderRGB(hex: 0xE5E5EA)
        case .night: return ReaderRGB(hex: 0xB4B4B4)
        }
    }

    /// 頁碼這類次要文字
    public var secondary: ReaderRGB {
        switch self {
        case .white: return ReaderRGB(hex: 0x8E8E93)
        case .sepia: return ReaderRGB(hex: 0xA08D77)
        case .gray: return ReaderRGB(hex: 0xA1A1A6)
        case .night: return ReaderRGB(hex: 0x6E6E73)
        }
    }

    public var link: ReaderRGB {
        switch self {
        case .white: return ReaderRGB(hex: 0x0A60C8)
        case .sepia: return ReaderRGB(hex: 0x8A4B12)
        case .gray: return ReaderRGB(hex: 0x9CC3FF)
        case .night: return ReaderRGB(hex: 0x6F9FDB)
        }
    }

    public var isDark: Bool { self == .gray || self == .night }

    /// PDF 書頁底下的桌面：比紙深一點，看得出紙的邊
    public var desk: ReaderRGB {
        switch self {
        case .white: return ReaderRGB(hex: 0xE4E2DE)
        case .sepia: return ReaderRGB(hex: 0xDDD0B8)
        case .gray: return ReaderRGB(hex: 0x2E2E30)
        case .night: return ReaderRGB(hex: 0x050505)
        }
    }
}

public enum PageTurnStyle: String, Codable, CaseIterable, Sendable, Identifiable {
    case curl, slide, fade, none

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .curl: return "仿真"
        case .slide: return "滑動"
        case .fade: return "淡入"
        case .none: return "無"
        }
    }
}

public enum LayoutMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case auto, single, spread

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .auto: return "自動"
        case .single: return "單頁"
        case .spread: return "雙頁"
        }
    }
}

/// 讀到哪：第幾章＋章內第幾個字。換字級或視窗大小後，找回同一個字所在的頁。
public struct BookPosition: Codable, Equatable, Sendable {
    public var spine: Int
    public var offset: Int
    /// 章內讀到的比例（0～1），算全書進度用
    public var fraction: Double

    public init(spine: Int, offset: Int, fraction: Double) {
        self.spine = spine
        self.offset = offset
        self.fraction = fraction
    }
}
