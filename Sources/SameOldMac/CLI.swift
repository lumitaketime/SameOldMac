import Foundation
import ImageIO

/// 命令列工具：
///   SameOldMac --render <輸入圖> <輸出檔名(不含副檔名)> [--size 3024x1964] [--scale 2] [--band 38]
///             [--mode classicNotch|classicNotchFrosted|fullBar]
///             [--gap 1338,1686] [--notch-width 185] [--notch-height 32] [--dark]
///   SameOldMac --inspect <圖檔>      印出張數與是否含動態桌布中繼資料
enum CLI {
    static func runIfRequested(_ args: [String]) -> Int32? {
        if let i = args.firstIndex(of: "--inspect") {
            guard i + 1 < args.count else { return usage() }
            return inspect(URL(fileURLWithPath: args[i + 1]))
        }
        guard let i = args.firstIndex(of: "--render") else { return nil }
        guard i + 2 < args.count else { return usage() }

        func value(_ name: String) -> String? {
            guard let j = args.firstIndex(of: name), j + 1 < args.count else { return nil }
            return args[j + 1]
        }

        let size = (value("--size") ?? "3024x1964").split(separator: "x").compactMap { Int($0) }
        guard size.count == 2 else { return usage() }

        var gap: ClosedRange<CGFloat>?
        if let g = value("--gap")?.split(separator: ",").compactMap({ Double($0) }), g.count == 2, g[0] < g[1] {
            gap = CGFloat(g[0])...CGFloat(g[1])
        }

        let spec = RenderSpec(
            pixelWidth: size[0],
            pixelHeight: size[1],
            scale: CGFloat(value("--scale").flatMap(Double.init) ?? 2),
            bandHeight: CGFloat(value("--band").flatMap(Double.init) ?? 38),
            gap: gap,
            mode: value("--mode").flatMap(HideMode.init(rawValue:)) ?? .fullBar,
            notch: NotchShape(
                width: CGFloat(value("--notch-width").flatMap(Double.init) ?? 185),
                height: CGFloat(value("--notch-height").flatMap(Double.init) ?? 32),
                bottomRadius: 11.2,
                shoulderRadius: 5.4
            ),
            scaling: .fill,
            fill: [0, 0, 0],
            darkMenuBar: args.contains("--dark")
        )

        let input = URL(fileURLWithPath: args[i + 1])
        let output = URL(fileURLWithPath: args[i + 2]).deletingPathExtension()
        do {
            let url = try Renderer.renderFile(source: input, outputBase: output, spec: spec)
            print(url.path)
            return 0
        } catch {
            FileHandle.standardError.write(Data("error: \(error.localizedDescription)\n".utf8))
            return 1
        }
    }

    private static func inspect(_ url: URL) -> Int32 {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            FileHandle.standardError.write(Data("error: cannot open \(url.path)\n".utf8))
            return 1
        }
        let count = CGImageSourceGetCount(src)
        let dynamic = Renderer.hasDesktopMetadata(CGImageSourceCopyMetadataAtIndex(src, 0, nil))
        print("frames=\(count) desktopMetadata=\(dynamic)")
        return 0
    }

    private static func usage() -> Int32 {
        let text = """
        usage:
          SameOldMac --render <input> <output-base> [--size WxH] [--scale 2] [--band 38]
                    [--mode classicNotch|classicNotchFrosted|fullBar]
                    [--gap minX,maxX] [--notch-width pt] [--notch-height pt] [--dark]
          SameOldMac --inspect <image>
        """
        FileHandle.standardError.write(Data((text + "\n").utf8))
        return 2
    }
}
