import Foundation

public enum EPUBError: Error, LocalizedError, Equatable {
    case notEPUB(String)
    case drmProtected
    case badXML(String)
    case missing(String)

    public var errorDescription: String? {
        switch self {
        case .notEPUB(let why): return "這不是能讀的 EPUB：\(why)"
        case .drmProtected: return "這本書有 DRM 版權保護，Inkback 不能打開。請改用沒有 DRM 的 EPUB。"
        case .badXML(let why): return "EPUB 裡的 XML 格式錯誤：\(why)"
        case .missing(let path): return "EPUB 裡缺少 \(path)"
        }
    }
}

/// 從 EPUB 讀檔：ZIP 檔或已經解開的資料夾
public protocol EPUBSource {
    func data(at path: String) throws -> Data
    func exists(_ path: String) -> Bool
    /// 檔案大小（解壓後）；不知道就回傳 nil
    func size(of path: String) -> Int?
}

extension ZipArchive: EPUBSource {
    public func data(at path: String) throws -> Data { try contents(of: path) }
    public func exists(_ path: String) -> Bool { contains(path) }
    public func size(of path: String) -> Int? { entry(path)?.uncompressedSize }
}

public struct DirectorySource: EPUBSource {
    public let root: URL
    public init(root: URL) { self.root = root }

    private func url(_ path: String) throws -> URL {
        let safe = try ZipArchive.safeRelativePath(path)
        return root.appendingPathComponent(safe)
    }
    public func data(at path: String) throws -> Data {
        do { return try Data(contentsOf: url(path)) } catch { throw EPUBError.missing(path) }
    }
    public func exists(_ path: String) -> Bool {
        guard let u = try? url(path) else { return false }
        return FileManager.default.fileExists(atPath: u.path)
    }
    public func size(of path: String) -> Int? {
        guard let u = try? url(path),
              let attrs = try? FileManager.default.attributesOfItem(atPath: u.path) else { return nil }
        return (attrs[.size] as? NSNumber)?.intValue
    }
}

public enum PageProgression: String, Codable, Sendable {
    case ltr, rtl, unspecified
}

public struct ManifestItem: Sendable, Equatable {
    public let id: String
    /// EPUB 根目錄開始的完整路徑（已經解碼 %xx）
    public let path: String
    public let mediaType: String
    public let properties: [String]
}

public struct SpineItem: Sendable, Equatable {
    public let idref: String
    public let path: String
    public let mediaType: String
    public let linear: Bool
}

public struct TOCEntry: Sendable, Equatable, Identifiable {
    public let id: Int
    public let title: String
    public let path: String
    public let fragment: String?
    public let level: Int
    /// 對應到 spine 的第幾項；目錄指到 spine 以外的檔案時是 nil
    public let spineIndex: Int?
}

public struct EPUBBook: Sendable {
    public var identifier: String?
    public var title: String
    public var creators: [String]
    public var language: String?
    public var publisher: String?
    public var opfPath: String
    public var manifest: [ManifestItem]
    public var spine: [SpineItem]
    public var toc: [TOCEntry]
    public var coverPath: String?
    public var pageProgression: PageProgression
    /// 樣式表或內文有 `vertical-rl`；實際是不是直排，以閱讀器排出來的結果為準
    public var hasVerticalWriting: Bool
    public var isFixedLayout: Bool
    /// 每個 spine 項目的大小（位元組），用來估算讀到全書的幾 %
    public var spineSizes: [Int]

    public var author: String { creators.joined(separator: "、") }
    public var isRightToLeft: Bool { pageProgression == .rtl }

    public func spineIndex(of path: String) -> Int? {
        spine.firstIndex { $0.path == path }
    }

    /// 全書的進度（0～1）：前面各章的大小，加上這一章讀到的比例
    public func progress(spine index: Int, fraction: Double) -> Double {
        let total = spineSizes.reduce(0, +)
        guard total > 0, index >= 0, index < spineSizes.count else { return 0 }
        let before = spineSizes[..<index].reduce(0, +)
        let f = min(max(fraction, 0), 1)
        return min(1, (Double(before) + f * Double(spineSizes[index])) / Double(total))
    }
}

// MARK: - 解析

public enum EPUBParser {
    public static func parse(_ source: EPUBSource) throws -> EPUBBook {
        try checkDRM(source)

        guard source.exists("META-INF/container.xml") else {
            throw EPUBError.notEPUB("找不到 META-INF/container.xml")
        }
        let container = try XMLTree.parse(source.data(at: "META-INF/container.xml"))
        guard let rootfile = container.descendants("rootfile").first(where: {
                  ($0.attr("media-type") ?? "application/oebps-package+xml") == "application/oebps-package+xml"
              }) ?? container.descendants("rootfile").first,
              let opfHref = rootfile.attr("full-path"), !opfHref.isEmpty else {
            throw EPUBError.notEPUB("container.xml 沒有指出 OPF 檔")
        }
        let opfPath = try ZipArchive.safeRelativePath(opfHref.removingPercentEncoding ?? opfHref)
        guard source.exists(opfPath) else { throw EPUBError.missing(opfPath) }
        let opf = try XMLTree.parse(source.data(at: opfPath))

        // 書目
        let metadata = opf.child("metadata") ?? opf.firstDescendant("metadata")
        func meta(_ name: String) -> [String] {
            (metadata?.descendants(name) ?? []).map { $0.allText }.filter { !$0.isEmpty }
        }
        let title = meta("title").first ?? ""
        let creators = meta("creator")
        let language = meta("language").first
        let publisher = meta("publisher").first
        var identifier: String?
        if let uidID = opf.attr("unique-identifier"),
           let idNode = metadata?.descendants("identifier").first(where: { $0.attr("id") == uidID }) {
            identifier = idNode.allText
        } else {
            identifier = meta("identifier").first
        }
        let metas = metadata?.descendants("meta") ?? []
        let isFixed = metas.contains {
            $0.attr("property") == "rendition:layout" && $0.allText == "pre-paginated"
        }

        // 清單
        var manifest: [ManifestItem] = []
        var byID: [String: ManifestItem] = [:]
        for item in opf.descendants("item") {
            guard let id = item.attr("id"), let href = item.attr("href") else { continue }
            let resolved = resolve(href, relativeTo: opfPath)
            let mi = ManifestItem(id: id, path: resolved.path,
                                  mediaType: item.attr("media-type") ?? "",
                                  properties: (item.attr("properties") ?? "").split(separator: " ").map(String.init))
            manifest.append(mi)
            if byID[id] == nil { byID[id] = mi }
        }

        // 閱讀順序
        let spineNode = opf.child("spine") ?? opf.firstDescendant("spine")
        var spine: [SpineItem] = []
        for ref in spineNode?.children("itemref") ?? [] {
            guard let idref = ref.attr("idref"), let item = byID[idref] else { continue }
            spine.append(SpineItem(idref: idref, path: item.path, mediaType: item.mediaType,
                                   linear: ref.attr("linear") != "no"))
        }
        if spine.isEmpty { throw EPUBError.notEPUB("spine 是空的，沒有任何章節") }
        let progression = PageProgression(rawValue: spineNode?.attr("page-progression-direction") ?? "") ?? .unspecified

        // 封面
        var cover = manifest.first { $0.properties.contains("cover-image") }?.path
        if cover == nil, let coverID = metas.first(where: { $0.attr("name") == "cover" })?.attr("content") {
            if let item = byID[coverID], item.mediaType.hasPrefix("image/") { cover = item.path }
        }
        if cover == nil {
            cover = manifest.first {
                $0.mediaType.hasPrefix("image/") && $0.id.lowercased().contains("cover")
            }?.path
        }
        if let c = cover, !source.exists(c) { cover = nil }

        // 目錄：EPUB 3 的 nav 優先，沒有才用 EPUB 2 的 NCX
        var toc: [TOCEntry] = []
        if let nav = manifest.first(where: { $0.properties.contains("nav") }), source.exists(nav.path) {
            toc = (try? parseNav(source.data(at: nav.path), navPath: nav.path, spine: spine)) ?? []
        }
        if toc.isEmpty {
            let ncxItem = spineNode?.attr("toc").flatMap { byID[$0] }
                ?? manifest.first { $0.mediaType == "application/x-dtbncx+xml" }
            if let ncx = ncxItem, source.exists(ncx.path) {
                toc = (try? parseNCX(source.data(at: ncx.path), ncxPath: ncx.path, spine: spine)) ?? []
            }
        }

        // 直排：看樣式表與第一章
        var vertical = false
        let sheets = manifest.filter { $0.mediaType == "text/css" }.prefix(8)
        for sheet in sheets {
            if let d = try? source.data(at: sheet.path), let s = String(data: d, encoding: .utf8),
               s.contains("vertical-rl") { vertical = true; break }
        }
        if !vertical, let first = spine.first(where: { $0.linear }) ?? spine.first,
           let d = try? source.data(at: first.path), let s = String(data: d, encoding: .utf8),
           s.contains("vertical-rl") {
            vertical = true
        }

        let sizes = spine.map { source.size(of: $0.path) ?? 1 }

        return EPUBBook(identifier: identifier, title: title, creators: creators, language: language,
                        publisher: publisher, opfPath: opfPath, manifest: manifest, spine: spine, toc: toc,
                        coverPath: cover, pageProgression: progression, hasVerticalWriting: vertical,
                        isFixedLayout: isFixed, spineSizes: sizes)
    }

    /// 有 DRM 的書：encryption.xml 裡有字型混淆以外的加密，或有 Adobe、Apple 的授權檔
    static func checkDRM(_ source: EPUBSource) throws {
        if source.exists("META-INF/rights.xml") || source.exists("META-INF/sinf.xml") {
            throw EPUBError.drmProtected
        }
        guard source.exists("META-INF/encryption.xml"),
              let tree = try? XMLTree.parse(source.data(at: "META-INF/encryption.xml")) else { return }
        let fontObfuscation: Set<String> = [
            "http://www.idpf.org/2008/embedding",
            "http://ns.adobe.com/pdf/enc#RC",
        ]
        for method in tree.descendants("EncryptionMethod") {
            if let alg = method.attr("Algorithm"), !fontObfuscation.contains(alg) {
                throw EPUBError.drmProtected
            }
        }
    }

    /// 把 href 換成從 EPUB 根目錄開始的路徑，並拆出 # 後面的錨點
    public static func resolve(_ href: String, relativeTo basePath: String) -> (path: String, fragment: String?) {
        var h = href.trimmingCharacters(in: .whitespacesAndNewlines)
        var fragment: String?
        if let hash = h.firstIndex(of: "#") {
            let f = String(h[h.index(after: hash)...])
            fragment = f.isEmpty ? nil : (f.removingPercentEncoding ?? f)
            h = String(h[..<hash])
        }
        if let q = h.firstIndex(of: "?") { h = String(h[..<q]) }
        h = h.removingPercentEncoding ?? h
        if h.isEmpty { return (basePath, fragment) }

        var parts: [String]
        if h.hasPrefix("/") {
            parts = []
        } else {
            parts = basePath.split(separator: "/").map(String.init)
            if !parts.isEmpty { parts.removeLast() }
        }
        for p in h.split(separator: "/", omittingEmptySubsequences: true) {
            if p == "." { continue }
            if p == ".." { if !parts.isEmpty { parts.removeLast() }; continue }
            parts.append(String(p))
        }
        return (parts.joined(separator: "/"), fragment)
    }

    static func parseNav(_ data: Data, navPath: String, spine: [SpineItem]) throws -> [TOCEntry] {
        let tree = try XMLTree.parse(data)
        let navs = tree.descendants("nav")
        guard let nav = navs.first(where: { ($0.attr("type") ?? "").split(separator: " ").contains("toc") })
                ?? navs.first,
              let ol = nav.firstDescendant("ol") else { return [] }
        var out: [TOCEntry] = []
        func walk(_ list: XMLTree, level: Int) {
            for li in list.children("li") {
                let link = li.child("a") ?? li.child("span")
                let title = link?.allText ?? ""
                if let a = link, let href = a.attr("href"), !title.isEmpty {
                    let r = resolve(href, relativeTo: navPath)
                    out.append(TOCEntry(id: out.count, title: title, path: r.path, fragment: r.fragment,
                                        level: level, spineIndex: spine.firstIndex { $0.path == r.path }))
                } else if !title.isEmpty, let sub = li.child("ol"),
                          let firstHref = sub.firstDescendant("a")?.attr("href") {
                    // 只有標題沒有連結的分組：指到底下第一個連結
                    let r = resolve(firstHref, relativeTo: navPath)
                    out.append(TOCEntry(id: out.count, title: title, path: r.path, fragment: r.fragment,
                                        level: level, spineIndex: spine.firstIndex { $0.path == r.path }))
                }
                if let sub = li.child("ol") { walk(sub, level: level + 1) }
            }
        }
        walk(ol, level: 0)
        return out
    }

    static func parseNCX(_ data: Data, ncxPath: String, spine: [SpineItem]) throws -> [TOCEntry] {
        let tree = try XMLTree.parse(data)
        guard let navMap = tree.firstDescendant("navMap") else { return [] }
        var out: [TOCEntry] = []
        func walk(_ node: XMLTree, level: Int) {
            for point in node.children("navPoint") {
                let title = point.child("navLabel")?.firstDescendant("text")?.allText ?? ""
                if let src = point.child("content")?.attr("src"), !title.isEmpty {
                    let r = resolve(src, relativeTo: ncxPath)
                    out.append(TOCEntry(id: out.count, title: title, path: r.path, fragment: r.fragment,
                                        level: level, spineIndex: spine.firstIndex { $0.path == r.path }))
                }
                walk(point, level: level + 1)
            }
        }
        walk(navMap, level: 0)
        return out
    }
}
