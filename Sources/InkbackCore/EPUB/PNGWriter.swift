import Foundation

/// 最簡單的 PNG 編碼（RGB，不壓縮）。給範例書與測試產生圖片用，不需要任何影像框架。
public enum PNGWriter {
    public static func rgb(width: Int, height: Int, pixel: (Int, Int) -> (UInt8, UInt8, UInt8)) -> Data {
        var raw = Data(capacity: (width * 3 + 1) * height)
        for y in 0 ..< height {
            raw.append(0)   // 每一列的濾波方式：無
            for x in 0 ..< width {
                let (r, g, b) = pixel(x, y)
                raw.append(r); raw.append(g); raw.append(b)
            }
        }

        var png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        var ihdr = Data()
        ihdr.appendBE(UInt32(width))
        ihdr.appendBE(UInt32(height))
        ihdr.append(contentsOf: [8, 2, 0, 0, 0])   // 8 位元、RGB、Deflate、標準濾波、不交錯
        chunk(&png, "IHDR", ihdr)
        chunk(&png, "IDAT", zlibStored(raw))
        chunk(&png, "IEND", Data())
        return png
    }

    private static func chunk(_ png: inout Data, _ type: String, _ body: Data) {
        png.appendBE(UInt32(body.count))
        var typed = Data(type.utf8)
        typed.append(body)
        png.append(typed)
        png.appendBE(CRC32.checksum(typed))
    }

    /// zlib 格式，但每一塊都「不壓縮」
    private static func zlibStored(_ data: Data) -> Data {
        var out = Data([0x78, 0x01])
        var offset = 0
        let bytes = [UInt8](data)
        repeat {
            let n = min(65535, bytes.count - offset)
            let last = offset + n >= bytes.count
            out.append(last ? 1 : 0)
            out.appendLE(UInt16(n))
            out.appendLE(UInt16(~UInt16(n)))
            out.append(contentsOf: bytes[offset ..< offset + n])
            offset += n
        } while offset < bytes.count
        var a: UInt32 = 1, b: UInt32 = 0
        for byte in bytes {
            a = (a + UInt32(byte)) % 65521
            b = (b + a) % 65521
        }
        out.appendBE((b << 16) | a)
        return out
    }
}

extension Data {
    mutating func appendBE(_ v: UInt32) {
        append(UInt8(v >> 24)); append(UInt8((v >> 16) & 0xFF))
        append(UInt8((v >> 8) & 0xFF)); append(UInt8(v & 0xFF))
    }
}
