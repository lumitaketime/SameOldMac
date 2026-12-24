import XCTest
@testable import InkbackCore

final class ZipTests: XCTestCase {
    func testRoundTripStored() throws {
        var w = ZipWriter()
        w.add(path: "mimetype", string: "application/epub+zip")
        w.add(path: "a/中文檔名.txt", string: "學而時習之")
        w.add(path: "b/empty.txt", data: Data())
        let zip = try ZipArchive(data: w.finish())
        XCTAssertEqual(zip.entries.map(\.path), ["mimetype", "a/中文檔名.txt", "b/empty.txt"])
        XCTAssertEqual(String(data: try zip.contents(of: "a/中文檔名.txt"), encoding: .utf8), "學而時習之")
        XCTAssertEqual(try zip.contents(of: "b/empty.txt").count, 0)
        XCTAssertEqual(zip.entries[0].method, 0)
        XCTAssertThrowsError(try zip.contents(of: "nope"))
    }

    func testMimetypeIsFirstAndUncompressed() throws {
        let data = SampleBooks.horizontal().data
        // EPUB 規定：第一個檔案是 mimetype，不壓縮，位置 38 開始就是內容
        XCTAssertEqual(String(data: data.subdata(in: 30 ..< 38), encoding: .ascii), "mimetype")
        XCTAssertEqual(String(data: data.subdata(in: 38 ..< 58), encoding: .ascii), "application/epub+zip")
    }

    #if canImport(Compression)
    /// 真正的 EPUB 幾乎都有壓縮；解壓縮用系統的 Compression，只有在 Mac 上能測
    func testInflateDeflatedEntry() throws {
        let zip = try XCTUnwrap(Data(base64Encoded: """
            UEsDBBQAAAAAAAAAIQBvYassFAAAABQAAAAIAAAAbWltZXR5cGVhcHBsaWNhdGlvbi9lcHViK3ppcFBLAwQUAAAACAAAACEAnrHZ
            lzcAAACkBgAACwAAAE9FQlBTL2EudHh0e7p2x4uGnmczm57vn/RkZ/f7PT1PdvQ+2bXsxapVT3b2vd8zn+vpqIpRFaMqRlWMqhhV
            MSAqAFBLAQIUAxQAAAAAAAAAIQBvYassFAAAABQAAAAIAAAAAAAAAAAAAACAAQAAAABtaW1ldHlwZVBLAQIUAxQAAAAIAAAAIQCe
            sdmXNwAAAKQGAAALAAAAAAAAAAAAAACAAToAAABPRUJQUy9hLnR4dFBLBQYAAAAAAgACAG8AAACaAAAAAAA=
            """, options: .ignoreUnknownCharacters))
        let archive = try ZipArchive(data: zip)
        XCTAssertEqual(String(decoding: try archive.contents(of: "mimetype"), as: UTF8.self), "application/epub+zip")
        let text = String(decoding: try archive.contents(of: "OEBPS/a.txt"), as: UTF8.self)
        XCTAssertEqual(text, String(repeating: "學而時習之，不亦說乎？\n", count: 50))
    }
    #endif

    func testCRC32() {
        XCTAssertEqual(CRC32.checksum(Data("123456789".utf8)), 0xCBF4_3926)
    }

    func testRejectsUnsafePaths() {
        XCTAssertThrowsError(try ZipArchive.safeRelativePath("../etc/passwd"))
        XCTAssertThrowsError(try ZipArchive.safeRelativePath("/abs"))
        XCTAssertEqual(try ZipArchive.safeRelativePath("./a//b/c.xhtml"), "a/b/c.xhtml")
    }

    func testNotZip() {
        XCTAssertThrowsError(try ZipArchive(data: Data("hello".utf8)))
    }

    func testExtractAll() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("inkback-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try ZipArchive(data: SampleBooks.vertical().data).extractAll(to: dir)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("OEBPS/content.opf").path))
        let book = try EPUBParser.parse(DirectorySource(root: dir))
        XCTAssertEqual(book.title, "論語選讀（直排）")
    }
}

final class EPUBParserTests: XCTestCase {
    func testHorizontalSample() throws {
        let book = try EPUBParser.parse(ZipArchive(data: SampleBooks.horizontal().data))
        XCTAssertEqual(book.title, "論語選讀（橫排）")
        XCTAssertEqual(book.author, "孔子弟子及再傳弟子")
        XCTAssertEqual(book.language, "zh-Hant-TW")
        XCTAssertEqual(book.opfPath, "OEBPS/content.opf")
        XCTAssertEqual(book.spine.count, 6)
        XCTAssertEqual(book.spine[1].path, "OEBPS/text/ch01.xhtml")
        XCTAssertEqual(book.pageProgression, .unspecified)
        XCTAssertFalse(book.hasVerticalWriting)
        XCTAssertNil(book.coverPath)
        // 目錄：說明、學而（含一個小節）……
        XCTAssertEqual(book.toc.first?.title, "說明")
        let xueer = try XCTUnwrap(book.toc.first { $0.title == "學而第一" })
        XCTAssertEqual(xueer.spineIndex, 1)
        XCTAssertEqual(xueer.level, 0)
        let section = try XCTUnwrap(book.toc.first { $0.fragment == "s1p4" })
        XCTAssertEqual(section.level, 1)
        XCTAssertEqual(section.path, "OEBPS/text/ch01.xhtml")
        XCTAssertTrue(section.title.hasPrefix("曾子曰"))
        XCTAssertEqual(book.spineSizes.count, book.spine.count)
        XCTAssertTrue(book.spineSizes.allSatisfy { $0 > 0 })
    }

    func testVerticalSample() throws {
        let book = try EPUBParser.parse(ZipArchive(data: SampleBooks.vertical().data))
        XCTAssertEqual(book.pageProgression, .rtl)
        XCTAssertTrue(book.isRightToLeft)
        XCTAssertTrue(book.hasVerticalWriting)
        XCTAssertEqual(book.toc.map(\.title).prefix(2), ["說明", "標點測試"])
    }

    func testIllustratedSample() throws {
        let zip = try ZipArchive(data: SampleBooks.illustrated().data)
        let book = try EPUBParser.parse(zip)
        XCTAssertEqual(book.coverPath, "OEBPS/images/cover.png")
        XCTAssertEqual(book.spine.count, 20)
        // 分組沒有自己的頁面，指到底下第一章
        XCTAssertEqual(book.toc[0].title, "上論（第一至第十篇）")
        XCTAssertEqual(book.toc[0].level, 0)
        XCTAssertEqual(book.toc[0].spineIndex, 0)
        XCTAssertEqual(book.toc[1].title, "學而第一")
        XCTAssertEqual(book.toc[1].level, 1)
        XCTAssertEqual(book.toc.count, 22)
        XCTAssertEqual(book.toc.first { $0.title == "下論（第十一至第二十篇）" }?.spineIndex, 10)
        let png = try zip.contents(of: "OEBPS/images/gradient.png")
        XCTAssertEqual([UInt8](png.prefix(8)), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    }

    func testNCXFallback() throws {
        // 拿掉 nav，只剩 NCX
        let src = try ZipArchive(data: SampleBooks.illustrated().data)
        var w = ZipWriter()
        for e in src.entries {
            var d = try src.contents(of: e)
            if e.path == "OEBPS/content.opf" {
                let s = String(decoding: d, as: UTF8.self).replacingOccurrences(of: " properties=\"nav\"", with: "")
                d = Data(s.utf8)
            }
            w.add(path: e.path, data: d)
        }
        let book = try EPUBParser.parse(ZipArchive(data: w.finish()))
        XCTAssertEqual(book.toc.count, 22)
        XCTAssertEqual(book.toc[0].title, "上論（第一至第十篇）")
        XCTAssertEqual(book.toc[1].level, 1)
        XCTAssertEqual(book.toc[1].spineIndex, 0)
    }

    func testDRMDetection() throws {
        var w = ZipWriter()
        w.add(path: "mimetype", string: "application/epub+zip")
        w.add(path: "META-INF/container.xml", string: "<container><rootfiles><rootfile full-path=\"a.opf\"/></rootfiles></container>")
        w.add(path: "META-INF/encryption.xml", string: """
        <encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container" xmlns:enc="http://www.w3.org/2001/04/xmlenc#">
          <enc:EncryptedData><enc:EncryptionMethod Algorithm="http://www.w3.org/2001/04/xmlenc#aes128-cbc"/></enc:EncryptedData>
        </encryption>
        """)
        XCTAssertThrowsError(try EPUBParser.parse(ZipArchive(data: w.finish()))) { e in
            XCTAssertEqual(e as? EPUBError, .drmProtected)
        }
    }

    func testFontObfuscationIsNotDRM() throws {
        let src = try ZipArchive(data: SampleBooks.horizontal().data)
        var w = ZipWriter()
        for e in src.entries { w.add(path: e.path, data: try src.contents(of: e)) }
        w.add(path: "META-INF/encryption.xml", string: """
        <encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container" xmlns:enc="http://www.w3.org/2001/04/xmlenc#">
          <enc:EncryptedData><enc:EncryptionMethod Algorithm="http://www.idpf.org/2008/embedding"/></enc:EncryptedData>
        </encryption>
        """)
        XCTAssertNoThrow(try EPUBParser.parse(ZipArchive(data: w.finish())))
    }

    func testResolve() {
        XCTAssertEqual(EPUBParser.resolve("text/ch01.xhtml#p1", relativeTo: "OEBPS/content.opf").path, "OEBPS/text/ch01.xhtml")
        XCTAssertEqual(EPUBParser.resolve("text/ch01.xhtml#p1", relativeTo: "OEBPS/content.opf").fragment, "p1")
        XCTAssertEqual(EPUBParser.resolve("../images/a%20b.png", relativeTo: "OEBPS/text/ch01.xhtml").path, "OEBPS/images/a b.png")
        XCTAssertEqual(EPUBParser.resolve("#note", relativeTo: "OEBPS/text/ch01.xhtml").path, "OEBPS/text/ch01.xhtml")
        XCTAssertEqual(EPUBParser.resolve("ch.xhtml", relativeTo: "content.opf").path, "ch.xhtml")
    }

    func testProgress() throws {
        let book = try EPUBParser.parse(ZipArchive(data: SampleBooks.horizontal().data))
        XCTAssertEqual(book.progress(spine: 0, fraction: 0), 0, accuracy: 0.0001)
        XCTAssertEqual(book.progress(spine: book.spine.count - 1, fraction: 1), 1, accuracy: 0.0001)
        XCTAssertLessThan(book.progress(spine: 2, fraction: 0), book.progress(spine: 2, fraction: 0.5))
    }

    func testEntityFallbackInNav() throws {
        let nav = Data("""
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><body>
        <nav epub:type="toc"><ol><li><a href="a.xhtml">第一章&nbsp;<span>開始</span></a></li></ol></nav></body></html>
        """.utf8)
        let toc = try EPUBParser.parseNav(nav, navPath: "OEBPS/nav.xhtml",
                                          spine: [SpineItem(idref: "a", path: "OEBPS/a.xhtml", mediaType: "", linear: true)])
        XCTAssertEqual(toc.count, 1)
        XCTAssertEqual(toc[0].spineIndex, 0)
        XCTAssertTrue(toc[0].title.hasPrefix("第一章"))
        XCTAssertTrue(toc[0].title.hasSuffix("開始"))
    }
}

final class BookFilesTests: XCTestCase {
    func testPackDirectoryAndFingerprint() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("inkback-pack-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: dir) }
        let original = SampleBooks.illustrated().data
        try ZipArchive(data: original).extractAll(to: dir.appendingPathComponent("book.epub"))
        let packed = try BookFiles.pack(directory: dir.appendingPathComponent("book.epub"))
        let zip = try ZipArchive(data: packed)
        XCTAssertEqual(zip.entries.first?.path, "mimetype")
        XCTAssertEqual(try EPUBParser.parse(zip).spine.count, 20)
        XCTAssertEqual(BookFiles.fingerprint(original), BookFiles.fingerprint(original))
        XCTAssertNotEqual(BookFiles.fingerprint(original), BookFiles.fingerprint(packed))
        XCTAssertEqual(BookFiles.fingerprint(Data()).count, 16)
    }

    /// 書庫和閱讀視窗同時解開同一本書，不能撞在一起
    func testExtractTwiceAtTheSameTime() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("inkback-together-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: base) }
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        let epub = base.appendingPathComponent("a.epub"), out = base.appendingPathComponent("books/a")
        try SampleBooks.vertical().data.write(to: epub)
        let lock = NSLock()
        var errors: [String] = []
        DispatchQueue.concurrentPerform(iterations: 8) { _ in
            do { try BookFiles.extract(epub: epub, to: out) } catch {
                lock.lock(); errors.append("\(error)"); lock.unlock()
            }
        }
        XCTAssertEqual(errors, [])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: base.appendingPathComponent("books").path), ["a"])
    }

    func testExtractSkipsWhenUnchanged() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("inkback-extract-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: base) }
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        let epub = base.appendingPathComponent("a.epub")
        try SampleBooks.horizontal().data.write(to: epub)
        let out = base.appendingPathComponent("cache/a")
        try BookFiles.extract(epub: epub, to: out)
        let marker = out.appendingPathComponent("OEBPS/marker")
        try Data().write(to: marker)
        try BookFiles.extract(epub: epub, to: out)
        XCTAssertTrue(fm.fileExists(atPath: marker.path), "來源沒變，不應該重新解開")
    }
}
