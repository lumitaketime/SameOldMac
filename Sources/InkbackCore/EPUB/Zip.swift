import Foundation
#if canImport(Compression)
import Compression
#endif

/// ZIP 讀寫。EPUB 就是 ZIP，這裡只做 EPUB 需要的部分：
/// 讀取「不壓縮」與「Deflate」兩種格式（含 ZIP64），寫入只寫「不壓縮」。
public enum ZipError: Error, LocalizedError, Equatable {
    case notZip
    case corrupt(String)
    case unsupportedMethod(UInt16)
    case encrypted(String)
    case entryNotFound(String)
    case unsafePath(String)
    case inflateUnavailable

    public var errorDescription: String? {
        switch self {
        case .notZip: return "這不是 ZIP 檔（EPUB 應該是 ZIP 格式）"
        case .corrupt(let why): return "ZIP 檔損壞：\(why)"
        case .unsupportedMethod(let m): return "不支援的壓縮方式（\(m)）"
        case .encrypted(let path): return "檔案有加密：\(path)"
        case .entryNotFound(let path): return "ZIP 裡找不到 \(path)"
        case .unsafePath(let path): return "不安全的檔名：\(path)"
        case .inflateUnavailable: return "這個平台不能解壓縮"
        }
    }
}

public struct ZipEntry: Sendable, Equatable {
    public let path: String
    public let method: UInt16
    public let flags: UInt16
    public let crc32: UInt32
    public let compressedSize: Int
    public let uncompressedSize: Int
    public let localHeaderOffset: Int

    public var isDirectory: Bool { path.hasSuffix("/") }
    public var isEncrypted: Bool { flags & 0x1 != 0 }
}

/// 讀 ZIP：整個檔案以記憶體對應（mmap）讀進來，只在需要時解壓單一檔案。
public final class ZipArchive {
    public let entries: [ZipEntry]
    private let data: Data
    private let index: [String: Int]

    public convenience init(url: URL) throws {
        try self.init(data: Data(contentsOf: url, options: .alwaysMapped))
    }

    public init(data: Data) throws {
        self.data = data
        let reader = ByteReader(data)
        let entries = try ZipArchive.readCentralDirectory(reader)
        self.entries = entries
        var index: [String: Int] = [:]
        for (i, e) in entries.enumerated() where index[e.path] == nil {
            index[e.path] = i
        }
        self.index = index
    }

    public func entry(_ path: String) -> ZipEntry? {
        index[path].map { entries[$0] }
    }

    public func contains(_ path: String) -> Bool { index[path] != nil }

    public func contents(of path: String) throws -> Data {
        guard let e = entry(path) else { throw ZipError.entryNotFound(path) }
        return try contents(of: e)
    }

    public func contents(of e: ZipEntry) throws -> Data {
        if e.isEncrypted { throw ZipError.encrypted(e.path) }
        let reader = ByteReader(data)
        let o = e.localHeaderOffset
        guard reader.u32(o) == 0x04034b50 else { throw ZipError.corrupt("本機標頭錯誤：\(e.path)") }
        let nameLength = Int(reader.u16(o + 26))
        let extraLength = Int(reader.u16(o + 28))
        let start = o + 30 + nameLength + extraLength
        guard start >= 0, start + e.compressedSize <= data.count else {
            throw ZipError.corrupt("資料超出檔案範圍：\(e.path)")
        }
        let lower = data.startIndex + start
        let raw = data.subdata(in: lower ..< lower + e.compressedSize)
        switch e.method {
        case 0:
            return raw
        case 8:
            return try Inflate.decompress(raw, expectedSize: e.uncompressedSize)
        default:
            throw ZipError.unsupportedMethod(e.method)
        }
    }

    /// 解開全部檔案到資料夾。拒絕會跑出資料夾外的檔名。
    public func extractAll(to directory: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        for e in entries {
            let safe = try ZipArchive.safeRelativePath(e.path)
            if safe.isEmpty { continue }
            let target = directory.appendingPathComponent(safe, isDirectory: e.isDirectory)
            if e.isDirectory {
                try fm.createDirectory(at: target, withIntermediateDirectories: true)
                continue
            }
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try contents(of: e).write(to: target, options: .atomic)
        }
    }

    /// 把 ZIP 裡的路徑整理成安全的相對路徑；有 `..` 或絕對路徑就拒絕。
    public static func safeRelativePath(_ path: String) throws -> String {
        let unified = path.replacingOccurrences(of: "\\", with: "/")
        if unified.hasPrefix("/") { throw ZipError.unsafePath(path) }
        var parts: [String] = []
        for part in unified.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." { continue }
            if part == ".." { throw ZipError.unsafePath(path) }
            parts.append(String(part))
        }
        return parts.joined(separator: "/")
    }

    // MARK: - 中央目錄

    private static func readCentralDirectory(_ r: ByteReader) throws -> [ZipEntry] {
        let n = r.count
        guard n >= 22 else { throw ZipError.notZip }
        // 從檔尾往前找「中央目錄結尾」，最多往前 65535＋22 位元組（註解的長度上限）
        var eocd = -1
        var i = n - 22
        let lowest = max(0, n - 22 - 65535)
        while i >= lowest {
            if r.u32(i) == 0x06054b50 { eocd = i; break }
            i -= 1
        }
        guard eocd >= 0 else { throw ZipError.notZip }

        var total = Int(r.u16(eocd + 10))
        var cdSize = Int(r.u32(eocd + 12))
        var cdOffset = Int(r.u32(eocd + 16))

        // ZIP64
        if total == 0xFFFF || cdSize == 0xFFFF_FFFF || cdOffset == 0xFFFF_FFFF {
            let locator = eocd - 20
            if locator >= 0, r.u32(locator) == 0x07064b50 {
                let rec = Int(r.u64(locator + 8))
                guard rec >= 0, rec + 56 <= n, r.u32(rec) == 0x06064b50 else {
                    throw ZipError.corrupt("ZIP64 結尾記錄錯誤")
                }
                total = Int(r.u64(rec + 32))
                cdSize = Int(r.u64(rec + 40))
                cdOffset = Int(r.u64(rec + 48))
            }
        }
        guard cdOffset >= 0, cdSize >= 0, cdOffset + cdSize <= n else {
            throw ZipError.corrupt("中央目錄超出檔案範圍")
        }

        var entries: [ZipEntry] = []
        entries.reserveCapacity(total)
        var p = cdOffset
        let end = cdOffset + cdSize
        while p + 46 <= end, r.u32(p) == 0x02014b50 {
            let flags = r.u16(p + 8)
            let method = r.u16(p + 10)
            let crc = r.u32(p + 16)
            var compressed = Int(r.u32(p + 20))
            var uncompressed = Int(r.u32(p + 24))
            let nameLength = Int(r.u16(p + 28))
            let extraLength = Int(r.u16(p + 30))
            let commentLength = Int(r.u16(p + 32))
            var localOffset = Int(r.u32(p + 42))
            let nameStart = p + 46
            guard nameStart + nameLength + extraLength <= n else { throw ZipError.corrupt("檔名超出範圍") }
            let nameBytes = r.bytes(nameStart, nameLength)
            let name = decodeName(nameBytes, utf8Flag: flags & 0x0800 != 0)

            // ZIP64 額外欄位：只有原本填 0xFFFFFFFF 的值才會出現在裡面，依序是原大小、壓縮後大小、位置
            var q = nameStart + nameLength
            let extraEnd = q + extraLength
            while q + 4 <= extraEnd {
                let tag = r.u16(q)
                let size = Int(r.u16(q + 2))
                if tag == 0x0001 {
                    var f = q + 4
                    if uncompressed == 0xFFFF_FFFF, f + 8 <= q + 4 + size { uncompressed = Int(r.u64(f)); f += 8 }
                    if compressed == 0xFFFF_FFFF, f + 8 <= q + 4 + size { compressed = Int(r.u64(f)); f += 8 }
                    if localOffset == 0xFFFF_FFFF, f + 8 <= q + 4 + size { localOffset = Int(r.u64(f)) }
                }
                q += 4 + size
            }

            entries.append(ZipEntry(path: name, method: method, flags: flags, crc32: crc,
                                    compressedSize: compressed, uncompressedSize: uncompressed,
                                    localHeaderOffset: localOffset))
            p = nameStart + nameLength + extraLength + commentLength
        }
        return entries
    }

    private static func decodeName(_ bytes: [UInt8], utf8Flag: Bool) -> String {
        if let s = String(bytes: bytes, encoding: .utf8) { return s }
        #if canImport(Darwin)
        // 沒標 UTF-8 的中文檔名，常見是 Big5 或 GB18030
        for cf in [CFStringEncodings.big5, CFStringEncodings.GB_18030_2000] {
            let enc = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(cf.rawValue)))
            if let s = String(bytes: bytes, encoding: enc) { return s }
        }
        #endif
        return String(bytes: bytes, encoding: .isoLatin1) ?? ""
    }
}

/// 寫 ZIP：只寫「不壓縮」（EPUB 規定 mimetype 一定要不壓縮，其他檔案不壓縮也合法）。
public struct ZipWriter {
    private var body = Data()
    private var central = Data()
    private var count = 0
    private var paths = Set<String>()

    public init() {}

    public mutating func add(path: String, data: Data) {
        precondition(!paths.contains(path), "ZIP 裡已經有 \(path)")
        paths.insert(path)
        let name = Data(path.utf8)
        let crc = CRC32.checksum(data)
        let offset = body.count
        let flags: UInt16 = 0x0800      // 檔名是 UTF-8
        let dosTime: UInt16 = 0         // 00:00:00
        let dosDate: UInt16 = 0x0021    // 1980-01-01，固定值，同樣內容產生同樣的檔案

        body.appendLE(UInt32(0x04034b50))
        body.appendLE(UInt16(20))
        body.appendLE(flags)
        body.appendLE(UInt16(0))
        body.appendLE(dosTime)
        body.appendLE(dosDate)
        body.appendLE(crc)
        body.appendLE(UInt32(data.count))
        body.appendLE(UInt32(data.count))
        body.appendLE(UInt16(name.count))
        body.appendLE(UInt16(0))
        body.append(name)
        body.append(data)

        central.appendLE(UInt32(0x02014b50))
        central.appendLE(UInt16(0x0314))   // 由 Unix 產生，ZIP 2.0
        central.appendLE(UInt16(20))
        central.appendLE(flags)
        central.appendLE(UInt16(0))
        central.appendLE(dosTime)
        central.appendLE(dosDate)
        central.appendLE(crc)
        central.appendLE(UInt32(data.count))
        central.appendLE(UInt32(data.count))
        central.appendLE(UInt16(name.count))
        central.appendLE(UInt16(0))
        central.appendLE(UInt16(0))
        central.appendLE(UInt16(0))
        central.appendLE(UInt16(0))
        central.appendLE(UInt32(0o100644) << 16)
        central.appendLE(UInt32(offset))
        central.append(name)
        count += 1
    }

    public mutating func add(path: String, string: String) {
        add(path: path, data: Data(string.utf8))
    }

    public func finish() -> Data {
        var out = body
        let cdOffset = out.count
        out.append(central)
        out.appendLE(UInt32(0x06054b50))
        out.appendLE(UInt16(0))
        out.appendLE(UInt16(0))
        out.appendLE(UInt16(count))
        out.appendLE(UInt16(count))
        out.appendLE(UInt32(central.count))
        out.appendLE(UInt32(cdOffset))
        out.appendLE(UInt16(0))
        return out
    }
}

public enum CRC32 {
    private static let table: [UInt32] = (0 ..< 256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0 ..< 8 { c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1) }
        return c
    }

    public static func checksum(_ data: Data) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        data.withUnsafeBytes { (buf: UnsafeRawBufferPointer) in
            for b in buf { c = table[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        }
        return c ^ 0xFFFF_FFFF
    }
}

enum Inflate {
    static func decompress(_ raw: Data, expectedSize: Int) throws -> Data {
        if expectedSize == 0 { return Data() }
        #if canImport(Compression)
        // Compression 的 ZLIB 就是 ZIP 用的原始 Deflate（沒有 zlib 標頭）
        var out = Data(count: expectedSize)
        let written = out.withUnsafeMutableBytes { (dst: UnsafeMutableRawBufferPointer) -> Int in
            raw.withUnsafeBytes { (src: UnsafeRawBufferPointer) -> Int in
                guard let d = dst.bindMemory(to: UInt8.self).baseAddress,
                      let s = src.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(d, expectedSize, s, raw.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written == expectedSize else {
            throw ZipError.corrupt("解壓後大小不符（\(written)／\(expectedSize)）")
        }
        return out
        #else
        throw ZipError.inflateUnavailable
        #endif
    }
}

struct ByteReader {
    let data: Data
    init(_ data: Data) { self.data = data }
    var count: Int { data.count }

    func u8(_ o: Int) -> UInt8 {
        guard o >= 0, o < data.count else { return 0 }
        return data[data.startIndex + o]
    }
    func u16(_ o: Int) -> UInt16 { UInt16(u8(o)) | UInt16(u8(o + 1)) << 8 }
    func u32(_ o: Int) -> UInt32 { UInt32(u16(o)) | UInt32(u16(o + 2)) << 16 }
    func u64(_ o: Int) -> UInt64 { UInt64(u32(o)) | UInt64(u32(o + 4)) << 32 }
    func bytes(_ o: Int, _ n: Int) -> [UInt8] {
        guard o >= 0, n >= 0, o + n <= data.count else { return [] }
        let s = data.startIndex + o
        return [UInt8](data[s ..< s + n])
    }
}

extension Data {
    mutating func appendLE(_ v: UInt16) {
        append(UInt8(v & 0xFF)); append(UInt8(v >> 8))
    }
    mutating func appendLE(_ v: UInt32) {
        appendLE(UInt16(v & 0xFFFF)); appendLE(UInt16(v >> 16))
    }
}
