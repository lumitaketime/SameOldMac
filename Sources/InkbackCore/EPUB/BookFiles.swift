import Foundation

/// 書檔的共用工具：打開、解開、算指紋、把資料夾形式的 EPUB 打包成單一檔案。
public enum BookFiles {
    /// EPUB 可能是 ZIP 檔，也可能是已經解開的資料夾（例如 Apple「書籍」裡的書）
    public static func openSource(_ url: URL) throws -> EPUBSource {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
            throw EPUBError.missing(url.lastPathComponent)
        }
        if isDir.boolValue { return DirectorySource(root: url) }
        do {
            return try ZipArchive(url: url)
        } catch let e as ZipError {
            throw EPUBError.notEPUB(e.localizedDescription)
        }
    }

    /// 解開 EPUB 到資料夾。已經解開、而且來源檔案沒變（大小與修改時間相同）就跳過。
    public static func extract(epub: URL, to directory: URL) throws {
        // 書庫和閱讀視窗可能同時要解開同一本書；一次只做一個，後來的會看到已經解好了
        extractLock.lock()
        defer { extractLock.unlock() }
        let fm = FileManager.default
        let marker = directory.appendingPathComponent(".inkback-source")
        let stamp = try sourceStamp(epub)
        if let old = try? String(contentsOf: marker, encoding: .utf8), old == stamp,
           fm.fileExists(atPath: directory.appendingPathComponent("META-INF/container.xml").path) {
            return
        }
        if fm.fileExists(atPath: directory.path) { try fm.removeItem(at: directory) }
        let temp = directory.deletingLastPathComponent()
            .appendingPathComponent(".\(directory.lastPathComponent)-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: temp) }
        try ZipArchive(url: epub).extractAll(to: temp)
        try stamp.write(to: temp.appendingPathComponent(".inkback-source"), atomically: true, encoding: .utf8)
        try fm.createDirectory(at: directory.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.moveItem(at: temp, to: directory)
    }

    private static let extractLock = NSLock()

    static func sourceStamp(_ url: URL) throws -> String {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attrs[.size] as? NSNumber)?.intValue ?? 0
        let date = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return "\(size)-\(Int(date))"
    }

    /// 檔案內容的指紋（FNV-1a 64 位元，十六進位）。只用來辨認同一本書，不是安全用途。
    public static func fingerprint(_ data: Data) -> String {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        data.withUnsafeBytes { (buf: UnsafeRawBufferPointer) in
            for b in buf {
                h ^= UInt64(b)
                h = h &* 0x0000_0100_0000_01B3
            }
        }
        return String(format: "%016llx", h)
    }

    /// 把資料夾形式的 EPUB 打包成單一 .epub 檔（mimetype 放第一個、不壓縮）
    public static func pack(directory: URL) throws -> Data {
        let fm = FileManager.default
        guard let walker = fm.enumerator(at: directory, includingPropertiesForKeys: [.isDirectoryKey],
                                         options: [.skipsHiddenFiles]) else {
            throw EPUBError.missing(directory.lastPathComponent)
        }
        var files: [String] = []
        let base = directory.standardizedFileURL.path
        for case let url as URL in walker {
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDir { continue }
            var rel = url.standardizedFileURL.path
            if rel.hasPrefix(base) { rel = String(rel.dropFirst(base.count)) }
            while rel.hasPrefix("/") { rel.removeFirst() }
            if rel == "mimetype" || rel.isEmpty { continue }
            files.append(rel)
        }
        files.sort()
        var zip = ZipWriter()
        zip.add(path: "mimetype", string: "application/epub+zip")
        for rel in files {
            zip.add(path: rel, data: try Data(contentsOf: directory.appendingPathComponent(rel)))
        }
        return zip.finish()
    }
}
