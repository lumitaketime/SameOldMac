import Foundation

/// 使用者拖進來的東西：檔案直接收，資料夾（含子資料夾）找出裡面的 EPUB 和 PDF
public struct FileCollector: Equatable, Sendable {
    public private(set) var pdfs: [URL] = []
    /// EPUB，以及不認得的單一檔案（交給匯入那一步說明為什麼不行）
    public private(set) var books: [URL] = []

    public init(_ urls: [URL]) {
        for url in urls {
            if Self.isFolder(url) { collect(folder: url) } else { add(url) }
        }
    }

    public var isEmpty: Bool { pdfs.isEmpty && books.isEmpty }

    private mutating func add(_ url: URL) {
        if url.pathExtension.lowercased() == "pdf" { pdfs.append(url) } else { books.append(url) }
    }

    /// 沒有打包成單一檔案的 EPUB 也是資料夾，當成一本書
    private static func isFolder(_ url: URL) -> Bool {
        var dir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &dir) else { return false }
        return dir.boolValue && url.pathExtension.lowercased() != "epub"
    }

    private mutating func collect(folder: URL) {
        guard let items = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return }
        var found: [URL] = []
        for case let url as URL in items {
            switch url.pathExtension.lowercased() {
            case "pdf": found.append(url)
            case "epub":
                found.append(url)
                items.skipDescendants()
            default: break
            }
        }
        // 照檔名排，「第2冊」排在「第10冊」前面
        for url in found.sorted(by: { $0.path.localizedStandardCompare($1.path) == .orderedAscending }) { add(url) }
    }
}
