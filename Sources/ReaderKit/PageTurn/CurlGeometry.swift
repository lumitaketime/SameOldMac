import Foundation

/// 捲頁的形狀：紙在捲軸（通過 a、方向垂直於 n）處繞著半徑 r 的圓柱捲起
public struct CurlShape: Equatable, Sendable {
    /// false：手指幾乎沒動，紙還平放
    public var active: Bool
    public var n: SIMD2<Double>
    public var a: SIMD2<Double>
    public var r: Double

    public static let flat = CurlShape(active: false, n: SIMD2(1, 0), a: .zero, r: 0)
}

/// 捲頁幾何（docs/page-turn.md 第 5 節）。著色器用同一套公式，這份給測試和參數計算用。
/// 座標：x＝離書脊的距離，y＝離上緣的距離。
public enum CurlGeometry {
    static func length(_ v: SIMD2<Double>) -> Double { (v.x * v.x + v.y * v.y).squareRoot() }
    static func dot(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double { a.x * b.x + a.y * b.y }

    /// 紙不能被扯離書脊：手指離書脊兩端都不能比抓取點遠
    public static func limitToSpine(_ finger: SIMD2<Double>, grab c: SIMD2<Double>, height: Double) -> SIMD2<Double> {
        var f = finger
        for _ in 0 ..< 3 {
            for s in [SIMD2<Double>(0, 0), SIMD2<Double>(0, height)] {
                let limit = length(c - s), d = f - s, now = length(d)
                if now > limit, now > 0 { f = s + d * (limit / now) }
            }
        }
        return f
    }

    public static func solve(grab c: SIMD2<Double>, finger: SIMD2<Double>, width: Double, height: Double,
                             settings: PageTurnSettings) -> CurlShape {
        let f = limitToSpine(finger, grab: c, height: height)
        let d = c - f
        let len = length(d)
        guard len >= 0.5 else { return .flat }
        let n = d / len
        let end = SIMD2<Double>(-c.x, c.y)
        let ramp = max(1, settings.radiusRamp * width)
        // 起點與終點附近把半徑縮小，翻完剛好平貼
        var r = settings.maxCurlRadius * width * min(1, len / ramp, length(f - end) / ramp)
        r = min(r, len / .pi)
        // 捲軸不越過書脊
        for s in [SIMD2<Double>(0, 0), SIMD2<Double>(0, height)] {
            r = min(r, (2 * dot(c - s, n) - len) / .pi)
        }
        r = max(0, r)
        let toAxis = (len + .pi * r) / 2
        return CurlShape(active: true, n: n, a: c - n * toAxis, r: r)
    }

    /// 紙上一點 p 捲起後的位置、離桌面的高度
    public static func map(_ p: SIMD2<Double>, _ s: CurlShape) -> (position: SIMD2<Double>, z: Double) {
        guard s.active else { return (p, 0) }
        let d = dot(p - s.a, s.n)
        if d <= 0 { return (p, 0) }
        if d < .pi * s.r {
            let phi = d / s.r
            return (p - s.n * d + s.n * (s.r * sin(phi)), s.r * (1 - cos(phi)))
        }
        return (p - s.n * d - s.n * (d - .pi * s.r), 2 * s.r)
    }
}

/// 一次仿真翻頁的狀態：抓取點、手指位置、速度
public struct CurlTurn: Sendable {
    public let width: Double
    public let height: Double
    /// 抓取點 C，在紙的外緣
    public let grab: SIMD2<Double>
    /// 往下一頁：從 C 翻到對面；往上一頁：倒過來
    public let start: SIMD2<Double>
    public let goal: SIMD2<Double>
    public var finger: SIMD2<Double>
    public var velocity = SIMD2<Double>(0, 0)

    public init(width: Double, height: Double, grabY: Double, forward: Bool) {
        self.width = width
        self.height = height
        grab = SIMD2(width, min(max(grabY, 0), height))
        let end = SIMD2<Double>(-width, grab.y)
        start = forward ? grab : end
        goal = forward ? end : grab
        finger = start
    }

    /// 0：還沒翻；1：翻完
    public var progress: Double {
        let path = goal - start
        return CurlGeometry.dot(finger - start, path) / CurlGeometry.dot(path, path)
    }

    /// 沿著翻頁方向的速度（點／秒）
    public func speed(_ v: SIMD2<Double>) -> Double {
        let path = goal - start
        return CurlGeometry.dot(v, path) / CurlGeometry.length(path)
    }

    /// 手指從按下的地方移動了多少（x 已換算成「離書脊」的方向）；limit 是最多能翻到的進度
    public mutating func drag(by d: SIMD2<Double>, limit: Double) {
        var f = start + d
        let bound = start.x + (goal.x - start.x) * limit
        f.x = goal.x < start.x ? max(f.x, bound) : min(f.x, bound)
        finger = f
    }

    /// 自動翻頁：e 是 0～1 的進度（已套用緩入緩出），途中紙角稍微抬起
    public mutating func autoStep(_ e: Double, lift: Double) {
        finger.x = start.x + (goal.x - start.x) * e
        finger.y = grab.y - lift * height * sin(.pi * e)
    }

    /// 臨界阻尼彈簧往終點或起點移動；回傳是否已經停下
    public mutating func springStep(toGoal: Bool, response: Double, dt: Double) -> Bool {
        let t = toGoal ? goal : start
        let k = pow(2 * .pi / max(response, 0.05), 2), c = 2 * k.squareRoot()
        let steps = max(1, Int((dt / 0.004).rounded(.up)))
        let h = dt / Double(steps)
        for _ in 0 ..< steps {
            let accel = (finger - t) * -k - velocity * c
            velocity += accel * h
            finger += velocity * h
        }
        return CurlGeometry.length(finger - t) < 0.5 && CurlGeometry.length(velocity) < 5
    }
}
