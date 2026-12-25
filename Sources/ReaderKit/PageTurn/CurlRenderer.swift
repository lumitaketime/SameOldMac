import AppKit
import Metal
import MetalKit

/// 一格畫面要畫的東西（docs/page-turn.md 第 5 節「每種情況要畫什麼」）
struct CurlScene {
    /// 畫面大小（點）
    var stage: CGSize
    var paper: SIMD4<Float>
    /// 書頁以外的地方（EPUB 的紙鋪滿畫面，和紙同色）
    var desk: SIMD4<Float>
    /// 書頁四周看得到桌面（PDF）
    var showsDesk: Bool
    /// 紙翻過書脊之後淡掉多少（PDF 單頁）
    var fade: Float
    var spread: Bool
    /// 書脊的 x（點）
    var spineX: CGFloat
    /// 書脊在左：1；在右：-1
    var dir: Double
    var pageSize: CGSize
    /// 捲起的紙下面那頁的位置
    var forwardRect: CGRect
    /// 雙頁模式另一邊的位置
    var backRect: CGRect?
    var sheetFront: MTLTexture
    var sheetBack: MTLTexture
    var underForward: MTLTexture
    var underBack: MTLTexture?
    var shape: CurlShape
    var settings: PageTurnSettings
}

/// 用 Metal 畫捲頁。沒有可用的顯示卡時 init 回傳 nil，閱讀器改用滑動。
@MainActor
final class CurlRenderer {
    /// 著色器只編譯一次，所有閱讀視窗共用
    static let shared = CurlRenderer()

    static let sampleCount = 4
    static let colorFormat = MTLPixelFormat.bgra8Unorm
    static let depthFormat = MTLPixelFormat.depth32Float

    private struct SheetUniforms {
        var size: SIMD2<Float>, axis: SIMD2<Float>, n: SIMD2<Float>, origin: SIMD2<Float>, stage: SIMD2<Float>
        var r: Float, active: Float, dir: Float, spread: Float, show: Float, minShade: Float, edge: Float, fade: Float
        var paper: SIMD4<Float>, desk: SIMD4<Float>
    }

    private struct QuadUniforms {
        var rect: SIMD4<Float>
        var stage: SIMD2<Float>, axis: SIMD2<Float>, n: SIMD2<Float>, origin: SIMD2<Float>
        var shadow: Float, r: Float, shadowWidth: Float, dir: Float
        var size: SIMD2<Float>, edge: Float, desk: Float
    }

    let device: MTLDevice
    let queue: MTLCommandQueue
    private let sheetPipeline: MTLRenderPipelineState
    private let quadPipeline: MTLRenderPipelineState
    private let depthState: MTLDepthStencilState
    private let mesh: MTLBuffer
    private let indices: MTLBuffer
    private let indexCount: Int

    init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              device.supportsTextureSampleCount(Self.sampleCount) else { return nil }
        self.device = device
        self.queue = queue
        do {
            let library = try device.makeLibrary(source: CurlShaders.source, options: nil)
            func pipeline(_ vertex: String, _ fragment: String) throws -> MTLRenderPipelineState {
                let d = MTLRenderPipelineDescriptor()
                d.vertexFunction = library.makeFunction(name: vertex)
                d.fragmentFunction = library.makeFunction(name: fragment)
                d.colorAttachments[0].pixelFormat = Self.colorFormat
                d.depthAttachmentPixelFormat = Self.depthFormat
                d.rasterSampleCount = Self.sampleCount
                return try device.makeRenderPipelineState(descriptor: d)
            }
            sheetPipeline = try pipeline("sheetVertex", "sheetFragment")
            quadPipeline = try pipeline("quadVertex", "quadFragment")
        } catch {
            NSLog("Inkback：翻頁著色器無法使用，改用滑動：%@", String(describing: error))
            return nil
        }

        let depth = MTLDepthStencilDescriptor()
        depth.depthCompareFunction = .lessEqual
        depth.isDepthWriteEnabled = true

        let cols = 64, rows = 96
        var points: [SIMD2<Float>] = []
        for j in 0 ... rows {
            for i in 0 ... cols { points.append(SIMD2(Float(i) / Float(cols), Float(j) / Float(rows))) }
        }
        var tri: [UInt16] = []
        func id(_ i: Int, _ j: Int) -> UInt16 { UInt16(j * (cols + 1) + i) }
        for j in 0 ..< rows {
            for i in 0 ..< cols {
                tri += [id(i, j), id(i + 1, j), id(i, j + 1), id(i + 1, j), id(i + 1, j + 1), id(i, j + 1)]
            }
        }
        guard let ds = device.makeDepthStencilState(descriptor: depth),
              let mb = device.makeBuffer(bytes: points, length: MemoryLayout<SIMD2<Float>>.stride * points.count),
              let ib = device.makeBuffer(bytes: tri, length: MemoryLayout<UInt16>.stride * tri.count) else { return nil }
        depthState = ds
        mesh = mb
        indices = ib
        indexCount = tri.count
    }

    // MARK: - 紋理

    func makeTexture(_ image: CGImage) -> MTLTexture? {
        let w = image.width, h = image.height
        guard w > 0, h > 0, w <= 16384, h <= 16384,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                      | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Self.colorFormat, width: w, height: h, mipmapped: false)
        d.usage = .shaderRead
        guard let data = ctx.data, let t = device.makeTexture(descriptor: d) else { return nil }
        t.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: data, bytesPerRow: ctx.bytesPerRow)
        return t
    }

    /// 單色紋理（空白頁）
    func solidTexture(_ c: SIMD4<Float>) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Self.colorFormat, width: 1, height: 1, mipmapped: false)
        d.usage = .shaderRead
        guard let t = device.makeTexture(descriptor: d) else { return nil }
        func byte(_ v: Float) -> UInt8 { UInt8(min(max(v * 255, 0), 255).rounded()) }
        let px: [UInt8] = [byte(c.z), byte(c.y), byte(c.x), 255]
        t.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: px, bytesPerRow: 4)
        return t
    }

    // MARK: - 繪製

    func encode(_ s: CurlScene, pass: MTLRenderPassDescriptor, into buffer: MTLCommandBuffer) {
        guard let e = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        e.setDepthStencilState(depthState)
        e.setCullMode(.none)
        let stage = SIMD2<Float>(Float(s.stage.width), Float(s.stage.height))
        let origin = SIMD2<Float>(Float(s.spineX), Float(s.forwardRect.minY))
        let axis = SIMD2<Float>(Float(s.shape.a.x), Float(s.shape.a.y))
        let n = SIMD2<Float>(Float(s.shape.n.x), Float(s.shape.n.y))
        let r = Float(s.shape.r)

        let size = SIMD2<Float>(Float(s.pageSize.width), Float(s.pageSize.height))
        let edge = s.shape.active ? 0.6 * Float(s.settings.shadowOpacity) : 0   // 紙邊陰影

        // 下面的頁；影子落在紙正要離開的那一邊
        e.setRenderPipelineState(quadPipeline)
        func quad(_ rect: CGRect, _ texture: MTLTexture, shadow: Bool, edge: Float, desk: Bool = false) {
            var u = QuadUniforms(
                rect: SIMD4(Float(rect.minX), Float(rect.minY), Float(rect.width), Float(rect.height)),
                stage: stage, axis: axis, n: n, origin: origin,
                shadow: shadow && s.shape.active ? Float(s.settings.shadowOpacity) : 0,
                r: r, shadowWidth: max(1.5 * r, 12), dir: Float(s.dir), size: size, edge: edge, desk: desk ? 1 : 0)
            e.setVertexBytes(&u, length: MemoryLayout<QuadUniforms>.stride, index: 1)
            e.setFragmentBytes(&u, length: MemoryLayout<QuadUniforms>.stride, index: 1)
            e.setFragmentTexture(texture, index: 0)
            e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        if s.showsDesk, let t = solidTexture(s.desk) {
            quad(CGRect(origin: .zero, size: s.stage), t, shadow: false, edge: edge * (1 - s.fade), desk: true)
        }
        if let rect = s.backRect, let t = s.underBack { quad(rect, t, shadow: false, edge: edge) }
        quad(s.forwardRect, s.underForward, shadow: true, edge: edge)

        // 捲起的紙
        var u = SheetUniforms(
            size: size, axis: axis, n: n, origin: origin, stage: stage,
            r: r, active: s.shape.active ? 1 : 0, dir: Float(s.dir), spread: s.spread ? 1 : 0,
            show: Float(s.settings.backsideShowThrough), minShade: Float(s.settings.minShade), edge: edge, fade: s.fade,
            paper: s.paper, desk: s.desk)
        e.setRenderPipelineState(sheetPipeline)
        e.setVertexBuffer(mesh, offset: 0, index: 0)
        e.setVertexBytes(&u, length: MemoryLayout<SheetUniforms>.stride, index: 1)
        e.setFragmentBytes(&u, length: MemoryLayout<SheetUniforms>.stride, index: 1)
        e.setFragmentTexture(s.sheetFront, index: 0)
        e.setFragmentTexture(s.sheetBack, index: 1)
        e.drawIndexedPrimitives(type: .triangle, indexCount: indexCount, indexType: .uint16,
                                indexBuffer: indices, indexBufferOffset: 0)
        e.endEncoding()
    }

    /// 畫成圖（自動測試檢查捲頁畫面用）
    func image(_ s: CurlScene, scale: CGFloat) -> CGImage? {
        let w = Int(s.stage.width * scale), h = Int(s.stage.height * scale)
        func texture(_ format: MTLPixelFormat, samples: Int, usage: MTLTextureUsage) -> MTLTexture? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: w, height: h, mipmapped: false)
            d.textureType = samples > 1 ? .type2DMultisample : .type2D
            d.sampleCount = samples
            d.usage = usage
            d.storageMode = .private
            return device.makeTexture(descriptor: d)
        }
        let rowBytes = (w * 4 + 255) / 256 * 256
        guard w > 0, h > 0,
              let color = texture(Self.colorFormat, samples: Self.sampleCount, usage: .renderTarget),
              let depth = texture(Self.depthFormat, samples: Self.sampleCount, usage: .renderTarget),
              let resolved = texture(Self.colorFormat, samples: 1, usage: [.renderTarget, .shaderRead]),
              let out = device.makeBuffer(length: rowBytes * h, options: .storageModeShared),
              let buffer = queue.makeCommandBuffer() else { return nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = color
        pass.colorAttachments[0].resolveTexture = resolved
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .multisampleResolve
        pass.colorAttachments[0].clearColor = s.clearColor
        pass.depthAttachment.texture = depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.storeAction = .dontCare
        pass.depthAttachment.clearDepth = 1
        encode(s, pass: pass, into: buffer)
        guard let blit = buffer.makeBlitCommandEncoder() else { return nil }
        blit.copy(from: resolved, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: w, height: h, depth: 1),
                  to: out, destinationOffset: 0, destinationBytesPerRow: rowBytes, destinationBytesPerImage: rowBytes * h)
        blit.endEncoding()
        buffer.commit()
        buffer.waitUntilCompleted()
        let data = Data(bytes: out.contents(), count: rowBytes * h)
        guard buffer.status == .completed, let provider = CGDataProvider(data: data as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: rowBytes, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue
                           | CGBitmapInfo.byteOrder32Little.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

extension CurlScene {
    var clearColor: MTLClearColor {
        MTLClearColor(red: Double(desk.x), green: Double(desk.y), blue: Double(desk.z), alpha: 1)
    }
}

/// 蓋在書頁上的翻頁畫布：只在捲頁時出現，平常隱藏、不耗電
@MainActor
final class CurlOverlayView: MTKView {
    let renderer: CurlRenderer
    private var scene: CurlScene?
    /// 平常用透明度隱藏，不用 isHidden：隱藏的 view 可能拿不到畫布，第一格會畫不出來
    private(set) var isShowing = false

    init?(renderer: CurlRenderer?) {
        guard let renderer else { return nil }
        self.renderer = renderer
        super.init(frame: .zero, device: renderer.device)
        colorPixelFormat = CurlRenderer.colorFormat
        depthStencilPixelFormat = CurlRenderer.depthFormat
        sampleCount = CurlRenderer.sampleCount
        colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        isPaused = true
        enableSetNeedsDisplay = false
        autoResizeDrawable = true
        layer?.isOpaque = true
        alphaValue = 0
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// 畫一格。第一格和「顯示畫布」同時生效，才不會閃出上一次翻頁的殘影。
    func show(_ s: CurlScene) {
        scene = s
        clearColor = s.clearColor
        let first = !isShowing
        (layer as? CAMetalLayer)?.presentsWithTransaction = first
        draw()
        if first {
            isShowing = true
            alphaValue = 1
        }
    }

    func hide() {
        scene = nil
        isShowing = false
        alphaValue = 0
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let scene, let pass = currentRenderPassDescriptor, let drawable = currentDrawable,
              let buffer = renderer.queue.makeCommandBuffer() else { return }
        renderer.encode(scene, pass: pass, into: buffer)
        if (layer as? CAMetalLayer)?.presentsWithTransaction == true {
            buffer.commit()
            buffer.waitUntilScheduled()
            drawable.present()
        } else {
            buffer.present(drawable)
            buffer.commit()
        }
    }
}
