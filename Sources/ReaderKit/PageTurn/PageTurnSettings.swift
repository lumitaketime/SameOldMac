import Foundation

/// 翻頁手感參數。名稱和瀏覽器試作「複製參數」產生的 JSON 一樣，可以整段貼上。
/// 比例類的數值以頁寬或頁高為單位（見 docs/page-turn.md 第 8 節）。
public struct PageTurnSettings: Codable, Equatable, Sendable {
    public var autoTurnDuration: Double = 0.5
    public var rapidTurnDuration: Double = 0.25
    public var springResponse: Double = 0.35
    public var commitProgress: Double = 0.5
    public var flickVelocity: Double = 600
    public var edgeHotZone: Double = 0.2
    public var clickSlop: Double = 4
    public var maxCurlRadius: Double = 0.12
    public var radiusRamp: Double = 0.25
    public var minShade: Double = 0.65
    public var backsideShowThrough: Double = 0.15
    public var shadowOpacity: Double = 0.35
    public var autoTurnLift: Double = 0.1
    public var boundaryLift: Double = 0.15

    public init() {}

    enum CodingKeys: String, CodingKey, CaseIterable {
        case autoTurnDuration, rapidTurnDuration, springResponse, commitProgress, flickVelocity, edgeHotZone,
             clickSlop, maxCurlRadius, radiusRamp, minShade, backsideShowThrough, shadowOpacity, autoTurnLift,
             boundaryLift
    }

    /// 少了的欄位用預設值；數值超出合理範圍就夾回來
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = PageTurnSettings()
        func v(_ k: CodingKeys, _ def: Double, _ lo: Double, _ hi: Double) -> Double {
            let x = (try? c.decodeIfPresent(Double.self, forKey: k)) ?? def
            return x.isFinite ? min(max(x, lo), hi) : def
        }
        autoTurnDuration = v(.autoTurnDuration, d.autoTurnDuration, 0.05, 3)
        rapidTurnDuration = v(.rapidTurnDuration, d.rapidTurnDuration, 0.05, 2)
        springResponse = v(.springResponse, d.springResponse, 0.05, 2)
        commitProgress = v(.commitProgress, d.commitProgress, 0.05, 0.95)
        flickVelocity = v(.flickVelocity, d.flickVelocity, 50, 5000)
        edgeHotZone = v(.edgeHotZone, d.edgeHotZone, 0.05, 0.45)
        clickSlop = v(.clickSlop, d.clickSlop, 1, 20)
        maxCurlRadius = v(.maxCurlRadius, d.maxCurlRadius, 0.01, 0.5)
        radiusRamp = v(.radiusRamp, d.radiusRamp, 0.01, 1)
        minShade = v(.minShade, d.minShade, 0, 1)
        backsideShowThrough = v(.backsideShowThrough, d.backsideShowThrough, 0, 1)
        shadowOpacity = v(.shadowOpacity, d.shadowOpacity, 0, 1)
        autoTurnLift = v(.autoTurnLift, d.autoTurnLift, 0, 0.5)
        boundaryLift = v(.boundaryLift, d.boundaryLift, 0, 0.5)
    }

    /// 從貼上的 JSON 讀：可以是參數本身，也可以是包著 {"reader":{"pageTurn":{…}}} 或 {"pageTurn":{…}} 的整段設定
    public static func parse(_ text: String) throws -> PageTurnSettings {
        let data = Data(text.utf8)
        let any = try JSONSerialization.jsonObject(with: data)
        var obj = any as? [String: Any] ?? [:]
        if let reader = obj["reader"] as? [String: Any], let pt = reader["pageTurn"] as? [String: Any] { obj = pt }
        else if let pt = obj["pageTurn"] as? [String: Any] { obj = pt }
        let known = Set(CodingKeys.allCases.map(\.rawValue))
        guard !obj.keys.filter({ known.contains($0) }).isEmpty else {
            throw NSError(domain: "Inkback", code: 1, userInfo: [NSLocalizedDescriptionKey: "找不到任何翻頁參數"])
        }
        return try JSONDecoder().decode(PageTurnSettings.self, from: JSONSerialization.data(withJSONObject: obj))
    }

    public func json() -> String {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? enc.encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
}

/// 放開後的臨界阻尼彈簧，與 ease-in-out 自動翻頁
public enum TurnMotion {
    /// 往 target 前進 dt 秒；回傳是否已經停下
    public static func springStep(position: inout Double, velocity: inout Double, target: Double,
                                  response: Double, dt: Double, restDistance: Double, restSpeed: Double) -> Bool {
        let k = pow(2 * Double.pi / max(response, 0.01), 2)
        let c = 2 * k.squareRoot()
        let steps = max(1, Int(ceil(dt / (1.0 / 240.0))))
        let h = dt / Double(steps)
        for _ in 0 ..< steps {
            let a = -k * (position - target) - c * velocity
            velocity += a * h
            position += velocity * h
        }
        if abs(position - target) < restDistance && abs(velocity) < restSpeed {
            position = target
            velocity = 0
            return true
        }
        return false
    }

    public static func easeInOut(_ t: Double) -> Double {
        let x = min(max(t, 0), 1)
        return x < 0.5 ? 4 * x * x * x : 1 - pow(-2 * x + 2, 3) / 2
    }
}
