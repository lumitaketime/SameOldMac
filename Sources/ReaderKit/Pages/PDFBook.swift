import AppKit
import PDFKit
import InkbackCore

public enum PDFBookError: LocalizedError {
    case cannotOpen, locked, empty

    public var errorDescription: String? {
        switch self {
        case .cannotOpen: return "這份 PDF 打不開，檔案可能壞了"
        case .locked: return "這份 PDF 有密碼保護，請先用「預覽程式」另存一份沒有密碼的"
        case .empty: return "這份 PDF 沒有任何頁面"
        }
    }
}

/// 直接拿來讀的 PDF
public final class PDFBook: PageImageSource, @unchecked Sendable {
    public let url: URL
    public let pageCount: Int
    public let aspect: Double
    public let title: String?
    public let author: String?

    /// CGPDFDocument 不能同時從兩個執行緒畫：開幾份，輪流用
    private var free: [CGPDFDocument]
    private let lock = NSLock()
    private let textLock = NSLock()
    private var textDocument: PDFDocument?
    private var texts: [Int: String] = [:]

    public init(url: URL) throws {
        func open() throws -> CGPDFDocument {
            guard let doc = CGPDFDocument(url as CFURL) else { throw PDFBookError.cannotOpen }
            if doc.isEncrypted, !doc.isUnlocked, !doc.unlockWithPassword("") { throw PDFBookError.locked }
            return doc
        }
        let doc = try open()
        guard doc.numberOfPages > 0 else { throw PDFBookError.empty }
        self.url = url
        pageCount = doc.numberOfPages
        // 掃描的書每一頁大小會差一點：取中間值
        let n = doc.numberOfPages, step = max(1, n / 40)
        let ratios = stride(from: 1, through: n, by: step).compactMap { i -> Double? in
            guard let page = doc.page(at: i) else { return nil }
            let s = Self.displaySize(page)
            return s.width > 0 && s.height > 0 ? Double(s.width / s.height) : nil
        }.sorted()
        aspect = ratios.isEmpty ? 0.7 : ratios[ratios.count / 2]
        (title, author) = (Self.info(doc, "Title"), Self.info(doc, "Author"))
        free = [doc]
        for _ in 0 ..< 2 { if let more = try? open() { free.append(more) } }
    }

    private static func info(_ doc: CGPDFDocument, _ key: String) -> String? {
        guard let info = doc.info else { return nil }
        var s: CGPDFStringRef?
        guard CGPDFDictionaryGetString(info, key, &s), let s, let text = CGPDFStringCopyTextString(s) else { return nil }
        let t = (text as String).trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    /// 頁面轉正之後的大小（點）
    private static func displaySize(_ page: CGPDFPage) -> CGSize {
        let box = page.getBoxRect(.cropBox)
        return page.rotationAngle % 180 == 0 ? box.size : CGSize(width: box.height, height: box.width)
    }

    private func borrow() -> CGPDFDocument? {
        lock.lock(); defer { lock.unlock() }
        return free.popLast()
    }

    private func giveBack(_ doc: CGPDFDocument) {
        lock.lock(); free.append(doc); lock.unlock()
    }

    public func draw(page index: Int, in ctx: CGContext, width: CGFloat, height: CGFloat) {
        // 都有人在用：臨時再開一份
        guard let doc = borrow() ?? CGPDFDocument(url as CFURL) else { return }
        defer { giveBack(doc) }
        if doc.isEncrypted, !doc.isUnlocked { _ = doc.unlockWithPassword("") }
        guard let page = doc.page(at: index + 1) else { return }
        let size = Self.displaySize(page)
        guard size.width > 0, size.height > 0 else { return }
        // 比例和整本差不多的頁面剛好填滿，差很多的（例如折頁地圖）放在中間
        let sx = width / size.width, sy = height / size.height
        let same = abs(sx / sy - 1) < 0.06
        let fit = min(sx, sy)
        let w = same ? width : size.width * fit, h = same ? height : size.height * fit
        ctx.translateBy(x: (width - w) / 2, y: (height - h) / 2)
        ctx.scaleBy(x: w / size.width, y: h / size.height)
        ctx.clip(to: CGRect(origin: .zero, size: size))
        ctx.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: size), rotate: 0, preserveAspectRatio: true))
        ctx.drawPDFPage(page)
    }

    /// 書架封面：第一頁
    public func cover(maxHeight: Int = 900) -> CGImage? {
        let h = maxHeight, w = max(1, Int((Double(h) * aspect).rounded()))
        return PagePainter.image(self, page: 0, width: w, height: h, style: PageImageStyle(theme: .white, inverts: false, spine: .none))
    }

    // MARK: - 目錄與文字（PDFKit）

    private func withText<T>(_ body: (PDFDocument) -> T, or fallback: T) -> T {
        textLock.lock(); defer { textLock.unlock() }
        if textDocument == nil {
            textDocument = PDFDocument(url: url)
            if let d = textDocument, d.isLocked { _ = d.unlock(withPassword: "") }
        }
        return textDocument.map(body) ?? fallback
    }

    /// PDF 自己帶的目錄
    public func outline() -> [PageBook.OutlineItem] {
        withText({ doc in
            var out: [PageBook.OutlineItem] = []
            func walk(_ node: PDFOutline, _ level: Int) {
                guard level < 6 else { return }
                for i in 0 ..< node.numberOfChildren {
                    guard out.count < 3000, let child = node.child(at: i) else { continue }
                    let title = (child.label ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    if !title.isEmpty, let page = child.destination?.page {
                        let index = doc.index(for: page)
                        if index != NSNotFound { out.append(.init(title: title, level: level, page: index)) }
                    }
                    walk(child, level + 1)
                }
            }
            if let root = doc.outlineRoot { walk(root, 0) }
            return out
        }, or: [])
    }

    /// 一頁的文字；掃描檔沒有文字層，是空的
    public func text(page index: Int) -> String {
        withText({ doc in
            if let t = self.texts[index] { return t }
            let t = doc.page(at: index)?.string ?? ""
            self.texts[index] = t
            return t
        }, or: "")
    }

    /// 有沒有文字層：抽幾頁看看
    public func hasText() -> Bool {
        let n = min(pageCount, 12)
        let letters = (0 ..< n).reduce(0) { sum, i in
            sum + text(page: pageCount * i / n).unicodeScalars.filter { !$0.properties.isWhitespace }.count
        }
        return letters >= n * 5
    }
}
