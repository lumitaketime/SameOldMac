import Foundation
import InkbackCore

/// 注入每一章的樣式：字級、字型、行距、背景與文字顏色、圖片大小。
/// 分頁用的多欄設定由 Paginator 的 JavaScript 依直排或橫排另外加上。
public enum ReaderCSS {
    public static func make(_ a: ReaderAppearance, theme: ReaderTheme) -> String {
        var css = """
        html {
          font-size: \(Int(a.fontSize))px !important;
          -webkit-text-size-adjust: none !important;
          background-color: \(theme.paper.css) !important;
          color: \(theme.ink.css) !important;
          -webkit-font-smoothing: antialiased;
        }
        body {
          color: \(theme.ink.css) !important;
          background: transparent !important;
          overflow-wrap: break-word;
        }
        body p, body div, body li, body blockquote, body dd, body dt, body td, body th {
          line-height: \(String(format: "%.3f", a.lineHeight)) !important;
        }
        img, svg, video, canvas {
          max-width: 100% !important;
          max-height: 100vh !important;
          object-fit: contain;
          break-inside: avoid;
        }
        img { height: auto !important; }
        figure, table, pre { break-inside: avoid; }
        a { color: \(theme.link.css) !important; text-decoration: none; }
        ::selection { background: rgba(255, 196, 0, 0.35); }

        """
        if let family = a.font.cssFamily {
            css += """
            body, body * { font-family: \(family) !important; }
            body code, body pre, body kbd, body samp, body tt { font-family: ui-monospace, Menlo, monospace !important; }

            """
        }
        css += marks(theme)
        if theme.isDark {
            // 深色背景：書裡自己指定的深色文字也改成淺色，否則看不到
            css += """
            body * { color: inherit !important; background-color: transparent !important; border-color: \(theme.secondary.css) !important; }
            body a, body a * { color: \(theme.link.css) !important; }

            """
        }
        return css
    }

    /// 螢光筆在網頁裡的名字：有筆記的多一條點狀底線
    static func markName(_ c: MarkColor, hasNote: Bool) -> String { "ib-\(c.rawValue)" + (hasNote ? "-note" : "") }
    /// 搜尋跳過去的那幾個字
    static let findName = "ib-find"

    /// 顏色（紅、綠、藍 0～255）；底線那一種是線的顏色
    public static func rgb(_ c: MarkColor) -> (Int, Int, Int) {
        switch c {
        case .yellow: return (255, 209, 26)
        case .green: return (92, 201, 92)
        case .blue: return (84, 166, 255)
        case .pink: return (255, 107, 150)
        case .purple: return (173, 112, 232)
        case .underline: return (226, 68, 62)
        }
    }

    private static func marks(_ theme: ReaderTheme) -> String {
        var css = ""
        for c in MarkColor.allCases {
            let (r, g, b) = rgb(c)
            let fill = c == .underline ? "" : "background-color: rgba(\(r), \(g), \(b), \(theme.isDark ? 0.36 : 0.4)); "
            let line = "text-decoration-line: underline; text-decoration-thickness: 2px; text-decoration-color: rgb(\(r), \(g), \(b)); "
            css += "::highlight(\(markName(c, hasNote: false))) { \(fill)\(c == .underline ? line : "")}\n"
            css += "::highlight(\(markName(c, hasNote: true))) { \(fill)\(line)text-decoration-style: \(c == .underline ? "double" : "dotted"); }\n"
        }
        return css + "::highlight(\(findName)) { background-color: rgba(255, 149, 0, \(theme.isDark ? 0.6 : 0.5)); }\n"
    }
}
