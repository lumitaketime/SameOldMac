import Foundation

/// 歪斜校正（M1）：掃描時紙放歪了，行與行之間的白縫會消失，切不出行。
enum Deskew {
    /// 估計歪斜角度（度，順時針為正）。看不出來或很小時回傳 0。
    static func angle(_ image: GrayImage, limit: Double = 3) -> Double {
        // 縮小取樣：每格 3×3 像素裡有墨就算一點
        let step = max(1, max(image.width, image.height) / 700)
        let threshold = GrayImage.threshold(image.histogram)
        let w = image.width / step, h = image.height / step
        guard w > 40, h > 40 else { return 0 }
        let mx = w / 20, my = h / 20       // 不看最外圈，避開掃描黑邊
        var xs: [Double] = [], ys: [Double] = []
        for y in my ..< h - my {
            for x in mx ..< w - mx where image.pixels[(y * step + step / 2) * image.width + x * step + step / 2] < threshold {
                xs.append(Double(x) - Double(w) / 2)
                ys.append(Double(y) - Double(h) / 2)
            }
        }
        guard xs.count > 400, xs.count < w * h / 3 else { return 0 }
        let size = w + h
        // 投影的起伏越大，表示行對得越齊；橫排看列、直排看欄，取比較明顯的那個方向
        func score(_ degrees: Double, columns: Bool) -> Double {
            let t = tan(degrees * .pi / 180)
            var bins = [Double](repeating: 0, count: size)
            for i in xs.indices {
                let v = columns ? xs[i] + ys[i] * t : ys[i] - xs[i] * t
                let k = Int(v + Double(size) / 2)
                if k >= 0, k < size { bins[k] += 1 }
            }
            var s = 0.0
            for i in 1 ..< size { let d = bins[i] - bins[i - 1]; s += d * d }
            return s
        }
        func best(columns: Bool) -> (angle: Double, score: Double, gain: Double) {
            let zero = max(1, score(0, columns: columns))
            var top = (0.0, zero)
            for a in stride(from: -limit, through: limit, by: 0.25) {
                let s = score(a, columns: columns)
                if s > top.1 { top = (a, s) }
            }
            let coarse = top.0
            for a in stride(from: coarse - 0.2, through: coarse + 0.2, by: 0.05) {
                let s = score(a, columns: columns)
                if s > top.1 { top = (a, s) }
            }
            return (top.0, top.1, top.1 / zero)
        }
        let rows = best(columns: false), cols = best(columns: true)
        let pick = rows.score > cols.score ? rows : cols
        // 只有幾行字或整頁是圖的時候，投影的差別很小，不要亂轉
        guard abs(pick.angle) >= 0.12, pick.gain > (abs(pick.angle) < 0.5 ? 1.05 : 1.2) else { return 0 }
        return (pick.angle * 100).rounded() / 100
    }

    /// 把歪了 degrees 度（順時針）的圖轉正，大小不變
    static func straighten(_ image: GrayImage, degrees: Double) -> GrayImage {
        guard degrees != 0 else { return image }
        let a = degrees * .pi / 180, c = cos(a), s = sin(a)
        let cx = Double(image.width) / 2, cy = Double(image.height) / 2
        var out = GrayImage(width: image.width, height: image.height)
        let w = image.width, h = image.height
        image.pixels.withUnsafeBufferPointer { src in
            out.pixels.withUnsafeMutableBufferPointer { dst in
                for y in 0 ..< h {
                    let dy = Double(y) - cy
                    for x in 0 ..< w {
                        let dx = Double(x) - cx
                        let sx = cx + dx * c - dy * s, sy = cy + dx * s + dy * c
                        let x0 = Int(sx.rounded(.down)), y0 = Int(sy.rounded(.down))
                        guard x0 >= 0, y0 >= 0, x0 + 1 < w, y0 + 1 < h else { continue }
                        let fx = sx - Double(x0), fy = sy - Double(y0), i = y0 * w + x0
                        let top = Double(src[i]) * (1 - fx) + Double(src[i + 1]) * fx
                        let bottom = Double(src[i + w]) * (1 - fx) + Double(src[i + w + 1]) * fx
                        dst[y * w + x] = UInt8(max(0, min(255, top * (1 - fy) + bottom * fy)))
                    }
                }
            }
        }
        return out
    }
}
