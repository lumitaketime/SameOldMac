import XCTest
import InkbackCore
@testable import ReaderKit

final class PagesTests: XCTestCase {
    /// 0.3.0 存的三段行距、邊界，換成滑桿的數值
    func testOldAppearance() throws {
        func load(_ s: String) throws -> ReaderAppearance { try JSONDecoder().decode(ReaderAppearance.self, from: Data(s.utf8)) }
        let old = try load(#"{"lineSpacing":2,"margin":0,"theme":"sepia"}"#)
        XCTAssertEqual(old.lineHeight, 2.1)
        XCTAssertEqual(old.margin, 0.055)
        XCTAssertEqual(old.theme, .sepia)
        XCTAssertEqual(try load("{}"), ReaderAppearance())
        XCTAssertEqual(try load(#"{"lineHeight":9,"marginRatio":0}"#).lineHeight, ReaderAppearance.lineHeightRange.upperBound)

        var a = ReaderAppearance()
        (a.lineHeight, a.margin, a.invertsPages) = (1.937, 0.1234, false)
        XCTAssertEqual(try JSONDecoder().decode(ReaderAppearance.self, from: JSONEncoder().encode(a)), a)
    }

    /// PDF 的書頁照原來的比例、放得進視窗，雙頁在書脊相接
    func testPageGeometry() {
        for size in [CGSize(width: 1400, height: 860), CGSize(width: 700, height: 900), CGSize(width: 420, height: 360)] {
            for aspect in [0.5, 0.707, 1, 1.6] {
                for margin in [0.02, 0.085, 0.22] {
                    var a = ReaderAppearance()
                    a.margin = margin
                    let g = ReaderGeometry.make(size: size, appearance: a, pageAspect: aspect)
                    for r in g.pageRects {
                        XCTAssertEqual(Double(r.width / r.height), aspect, accuracy: 0.02)
                        XCTAssertGreaterThanOrEqual(r.minX, 0)
                        XCTAssertGreaterThanOrEqual(r.minY, 0)
                        XCTAssertLessThanOrEqual(r.maxX, size.width)
                        XCTAssertLessThanOrEqual(r.maxY, size.height)
                    }
                    if g.pagesPerUnit == 2 { XCTAssertEqual(g.pageRects[0].maxX, g.pageRects[1].minX) }
                }
            }
        }
        // 橫式的投影片自動時一次一頁
        XCTAssertEqual(ReaderGeometry.make(size: CGSize(width: 1400, height: 860), appearance: ReaderAppearance(), pageAspect: 1.6).pagesPerUnit, 1)
        XCTAssertEqual(ReaderGeometry.make(size: CGSize(width: 1400, height: 860), appearance: ReaderAppearance(), pageAspect: 0.7).pagesPerUnit, 2)
    }

    func testTurnSettingsRoundTrip() throws {
        var s = PageTurnSettings()
        (s.maxCurlRadius, s.autoTurnDuration, s.edgeHotZone) = (0.2, 1.1, 0.3)
        XCTAssertEqual(try PageTurnSettings.parse(s.json()), s)
        XCTAssertThrowsError(try PageTurnSettings.parse("{\"a\":1}"))
    }

    #if canImport(AppKit)
    func testDemoBook() {
        XCTAssertGreaterThan(DemoBook().pageCount, 8)
    }
    #endif
}
