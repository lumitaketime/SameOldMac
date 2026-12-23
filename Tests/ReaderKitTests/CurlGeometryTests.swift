import XCTest
@testable import ReaderKit

final class CurlGeometryTests: XCTestCase {
    let w = 590.0, h = 820.0
    let settings = PageTurnSettings()

    private func distance(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double { CurlGeometry.length(a - b) }

    func testFlatWhenFingerAtGrabPoint() {
        let c = SIMD2(w, 700.0)
        let s = CurlGeometry.solve(grab: c, finger: c, width: w, height: h, settings: settings)
        XCTAssertFalse(s.active)
        XCTAssertEqual(CurlGeometry.map(SIMD2(300, 400), s).position, SIMD2(300, 400))
    }

    func testGrabPointFollowsFinger() {
        for (cy, fx, fy) in [(820.0, 420.0, 700.0), (410, 100, 410), (0, -200, 60), (738, -500, 700), (600, 560, 640)] {
            let c = SIMD2(w, cy), f = SIMD2(fx, fy)
            let limited = CurlGeometry.limitToSpine(f, grab: c, height: h)
            let s = CurlGeometry.solve(grab: c, finger: f, width: w, height: h, settings: settings)
            XCTAssertLessThan(distance(CurlGeometry.map(c, s).position, limited), 0.5, "C=\(c) F=\(f)")
        }
    }

    func testFullyTurnedIsFlatMirror() {
        let c = SIMD2(w, 738.0)
        let s = CurlGeometry.solve(grab: c, finger: SIMD2(-w, 738), width: w, height: h, settings: settings)
        XCTAssertEqual(s.r, 0, accuracy: 0.001)
        for p in [SIMD2(w, 0), SIMD2(200, 300), SIMD2(1, h)] {
            let q = CurlGeometry.map(p, s)
            XCTAssertLessThan(distance(q.position, SIMD2(-p.x, p.y)), 0.5)
            XCTAssertEqual(q.z, 0, accuracy: 0.001)
        }
    }

    func testSpineNeverMoves() {
        var seed: UInt64 = 42
        func random(_ lo: Double, _ hi: Double) -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return lo + (hi - lo) * Double(seed >> 33) / Double(1 << 31)
        }
        for _ in 0 ..< 2000 {
            let c = SIMD2(w, random(0, h)), f = SIMD2(random(-900, 900), random(-300, 1100))
            let s = CurlGeometry.solve(grab: c, finger: f, width: w, height: h, settings: settings)
            for y in stride(from: 0.0, through: h, by: h / 8) {
                let q = CurlGeometry.map(SIMD2(0, y), s)
                XCTAssertLessThan(distance(q.position, SIMD2(0, y)), 0.6, "C=\(c) F=\(f) y=\(y)")
            }
        }
    }

    func testAutoTurnReachesGoalBothWays() {
        for forward in [true, false] {
            var t = CurlTurn(width: w, height: h, grabY: h * 0.9, forward: forward)
            XCTAssertEqual(t.progress, 0, accuracy: 1e-9)
            t.autoStep(0.5, lift: 0.1)
            XCTAssertEqual(t.progress, 0.5, accuracy: 1e-6)
            t.autoStep(1, lift: 0.1)
            XCTAssertLessThan(distance(t.finger, t.goal), 0.001)
        }
    }

    func testSpringSettles() {
        var t = CurlTurn(width: w, height: h, grabY: 400, forward: true)
        t.drag(by: SIMD2(-700, 30), limit: 1)
        t.velocity = SIMD2(-900, 0)
        var time = 0.0, done = false
        while !done, time < 2 { done = t.springStep(toGoal: true, response: 0.35, dt: 1 / 60); time += 1 / 60 }
        XCTAssertTrue(done)
        XCTAssertLessThan(time, 0.9)
        XCTAssertEqual(t.progress, 1, accuracy: 0.002)
    }

    func testBoundaryLimitsDrag() {
        var next = CurlTurn(width: w, height: h, grabY: 400, forward: true)
        next.drag(by: SIMD2(-800, 0), limit: 0.15)
        XCTAssertEqual(next.progress, 0.15, accuracy: 1e-6)
        var prev = CurlTurn(width: w, height: h, grabY: 400, forward: false)
        prev.drag(by: SIMD2(800, 0), limit: 0.15)
        XCTAssertEqual(prev.progress, 0.15, accuracy: 1e-6)
    }
}

final class ReaderGeometryTests: XCTestCase {
    func testAutoSpread() {
        XCTAssertTrue(ReaderGeometry.wantsSpread(size: CGSize(width: 1180, height: 820), layout: .auto))
        XCTAssertFalse(ReaderGeometry.wantsSpread(size: CGSize(width: 760, height: 980), layout: .auto))
    }

    func testPagesMeetAtSpine() {
        for width in [1180.0, 1181, 1440, 901] {
            let g = ReaderGeometry.make(size: CGSize(width: width, height: 820), appearance: ReaderAppearance(), vertical: false)
            guard g.pagesPerUnit == 2 else { continue }
            XCTAssertEqual(g.pageRects[0].maxX, g.pageRects[1].minX)
            XCTAssertEqual(g.pageRects[0].size, g.pageRects[1].size)
        }
    }
}
