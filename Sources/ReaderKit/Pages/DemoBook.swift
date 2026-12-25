import AppKit
import InkbackCore

/// 設定 → 翻頁：試翻用的示範書。直接畫出來，不用排版引擎。
final class DemoBook: PageImageSource, @unchecked Sendable {
    let aspect = 0.72
    /// 每頁的段落；第 0 頁是封面
    private let pages: [(title: String?, lines: [String])]

    init() {
        var all: [(title: String?, lines: [String])] = [(nil, [])]
        for chapter in SampleBooks.demoText {
            var lines: [String] = [], size = 0, first = true
            for p in chapter.passages {
                if size + p.count > (first ? 170 : 210), !lines.isEmpty {
                    all.append((first ? chapter.title : nil, lines))
                    (lines, size, first) = ([], 0, false)
                }
                lines.append(p)
                size += p.count + 12
            }
            if !lines.isEmpty { all.append((first ? chapter.title : nil, lines)) }
        }
        pages = all
    }

    var pageCount: Int { pages.count }

    func draw(page: Int, in ctx: CGContext, width: CGFloat, height: CGFloat) {
        guard pages.indices.contains(page) else { return }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        func font(_ size: CGFloat, bold: Bool = false) -> NSFont {
            NSFont(name: bold ? "Songti TC Bold" : "Songti TC", size: size) ?? NSFont(name: "PingFang TC", size: size) ?? NSFont.systemFont(ofSize: size)
        }
        func text(_ s: String, _ f: NSFont, _ color: NSColor, spacing: CGFloat = 1.2, indent: CGFloat = 0, center: Bool = false) -> NSAttributedString {
            let p = NSMutableParagraphStyle()
            p.lineHeightMultiple = spacing
            p.firstLineHeadIndent = indent
            p.alignment = center ? .center : .justified
            p.paragraphSpacing = f.pointSize * 0.35
            return NSAttributedString(string: s, attributes: [.font: f, .foregroundColor: color, .paragraphStyle: p])
        }
        let ink = NSColor(srgbRed: 0.12, green: 0.11, blue: 0.1, alpha: 1)
        if page == 0 {
            ctx.setFillColor(CGColor(srgbRed: 0.02, green: 0.33, blue: 0.44, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            let cream = NSColor(srgbRed: 0.97, green: 0.92, blue: 0.82, alpha: 1)
            ctx.setStrokeColor(cream.cgColor)
            ctx.setLineWidth(max(1, width * 0.004))
            ctx.stroke(CGRect(x: width * 0.08, y: height * 0.06, width: width * 0.84, height: height * 0.88))
            text("論語", font(width * 0.17, bold: true), cream, center: true)
                .draw(with: CGRect(x: 0, y: height * 0.5, width: width, height: height * 0.24), options: [.usesLineFragmentOrigin])
            text("試翻用的示範書", font(width * 0.05), cream, center: true)
                .draw(with: CGRect(x: 0, y: height * 0.38, width: width, height: height * 0.08), options: [.usesLineFragmentOrigin])
            return
        }
        let (title, lines) = pages[page]
        let side = width * 0.12, size = width * 0.047
        var top = height * 0.91
        if let title {
            text(title, font(width * 0.075, bold: true), ink, center: true)
                .draw(with: CGRect(x: side, y: top - height * 0.1, width: width - side * 2, height: height * 0.1), options: [.usesLineFragmentOrigin])
            top -= height * 0.13
        }
        text(lines.joined(separator: "\n"), font(size), ink, spacing: 1.45, indent: size * 2)
            .draw(with: CGRect(x: side, y: height * 0.08, width: width - side * 2, height: top - height * 0.08), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        text("\(page)", font(width * 0.032), NSColor(srgbRed: 0.45, green: 0.42, blue: 0.4, alpha: 1), center: true)
            .draw(with: CGRect(x: 0, y: height * 0.025, width: width, height: height * 0.04), options: [.usesLineFragmentOrigin])
    }
}
