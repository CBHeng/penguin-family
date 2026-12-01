import MetalKit
import os

/// 用 Metal 照繪製清單（`DrawList`）把每一樣東西畫出來（ADR 0006、0007、0008、0012）。
///
/// 只畫：不算姿勢、不排序、不讀模擬。姿勢、前後順序、鏡頭都由畫面準備（`FrameBuilder`）算好放在清單裡。
/// - 箱庭（牆、地板、家具）是多邊形：載入時切成三角形放進一個緩衝區，之後每一格只指定畫哪一段。
/// - 角色：每個造型（方向或姿勢）的每個部件畫成兩張貼圖（外框、顏色，見 `VectorRasterizer`），每一格照清單裡每個部件的矩陣
///   把貼圖的四個角放到畫面上；先畫整隻的外框，再畫顏色。外框與影子是單色貼圖，畫的時候乘上那隻的外框色、影子色（ADR 0012）。
///   右前、右後翻轉左邊的貼圖，不另外準備（矩陣裡已經翻好）。外形是空的部件（例如眼睛）沒有外框那一張。
/// - 方向（正面、斜向）與共用特效在載入時畫好，一直留著；姿勢（例如躺著）用到才畫（ADR 0012）：
///   繪製清單的 `wantedLooks` 列出這一格要用與快要用的造型，缺的姿勢交給背景佇列畫，沒有任何一隻要用的姿勢釋放；
///   真的要畫卻還沒畫好時在這裡當場畫（會卡一下，記一個量測點 `lateLook`）。
/// - 共用特效（ADR 0010，例如 Z、泡泡）：載入時把每個形狀畫成一張貼圖，照清單的矩陣放、乘上透明度。
/// - 邊緣用 4 倍多重取樣抗鋸齒；多重取樣的畫布只在 GPU 晶片上（memoryless），不佔記憶體。
/// - 顏色不經過轉換：貼圖與頂點顏色都是 sRGB 的數值，畫面標成 sRGB。
final class SpriteRenderer: NSObject, MTKViewDelegate {
    /// 貼圖照最細的螢幕準備（ADR 0012）：1pt 是 3 個實體像素。
    static let sharpestScreenScale = 3.0

    /// 向量部件的貼圖每單位幾個實體像素（ADR 0012，作者 2026-11-27 決定）：箱庭最大的縮放（每單位 3pt）× 最細的螢幕（3 倍），
    /// 每支手機一樣，不跟螢幕倍率走（`displayScale` 保留給之後要分開時用）。
    /// 抱抱近景（每單位 8pt）會糊，做抱抱（A1 第 16 項）時再用「用到才畫」另外準備高解析度的（假設，到時候再決定）。
    static func vectorPixelsPerUnit(displayScale: Double) -> Double {
        RoomZoom.maxPointsPerUnit * sharpestScreenScale
    }

    static let sampleCount = 4

    /// 和 shader 的 `QuadUniforms` 對應：四個角（左上、右上、左下、右下）與畫面大小，單位是螢幕實體像素。
    private struct QuadUniforms {
        var c0: SIMD2<Float>, c1: SIMD2<Float>, c2: SIMD2<Float>, c3: SIMD2<Float>
        var viewport: SIMD2<Float>
    }

    /// 和 shader 的 `PolygonVertex` 對應。
    private struct PolygonVertex {
        var position: SIMD2<Float>
        var color: SIMD4<Float>
    }

    /// 和 shader 的 `PolygonUniforms` 對應。
    private struct PolygonUniforms {
        var topLeft: SIMD2<Float>
        var viewport: SIMD2<Float>
        var devicePerUnit: Float
    }

    /// 一個部件的貼圖。
    private struct VectorPart {
        let bounds: CGRect
        /// 外框蓋住多少（單色）；外形是空的部件沒有（ADR 0010）。
        let outline: MTLTexture?
        let fill: MTLTexture
    }

    /// 一個造型（方向或姿勢）的貼圖：每個部件，與影子（ADR 0011，單色）。
    private struct LookTextures: @unchecked Sendable {
        var parts: [String: VectorPart]
        var shadow: (bounds: CGRect, coverage: MTLTexture, color: SIMD4<Float>)?
        var bytes: Int
    }

    /// 繪製清單裡的造型：哪一隻的哪個方向或姿勢。
    private typealias LookKey = DrawList.LookKey

    /// 跨到背景佇列用的 Metal 物件（`MTLDevice`、`MTLCommandQueue` 可以在別的執行緒用）。
    private struct Metal: @unchecked Sendable {
        let device: MTLDevice
        let queue: MTLCommandQueue
    }

    private static let log = Logger(subsystem: "PenguinFamily", category: "Render")

    /// 這一格要畫的東西；遊戲迴圈換新的清單後呼叫 `MTKView.draw()`。
    var drawList: DrawList?
    private let metal: Metal
    private let pixelFormat: MTLPixelFormat
    private let quadPipeline: MTLRenderPipelineState
    private let tintPipeline: MTLRenderPipelineState
    private let polygonPipeline: MTLRenderPipelineState
    private let smooth: MTLSamplerState
    private let polygonBuffer: MTLBuffer?
    /// 每一組多邊形在緩衝區裡是第幾個頂點到第幾個。
    private let polygonRanges: [DrawKey: Range<Int>]
    /// 後台名單每一隻的造型：姿勢用到時才照它畫。
    private let rigs: [CharacterID: VectorRig]
    /// 每一隻的外框色（已經乘過透明度的 RGBA）。
    private let outlineColors: [CharacterID: SIMD4<Float>]
    private let pixelsPerUnit: Double
    /// 畫好的造型：方向在載入時都畫好；姿勢用到才畫，用不到就釋放（ADR 0012）。
    private var looks: [CharacterID: [String: LookTextures]] = [:]
    /// 正在背景佇列畫的姿勢。
    private var loading: Set<LookKey> = []
    private let loader = DispatchQueue(label: "PenguinFamily.lookTextures", qos: .userInitiated)
    /// 共用特效的貼圖，依名稱。
    private let effectParts: [String: VectorPart]
    private let effectBytes: Int
    private var multisample: MTLTexture?

    /// 現在留著的貼圖佔多少記憶體（位元組，含 mipmap）：方向、共用特效，加上這時候畫好的姿勢。
    var textureBytes: Int {
        effectBytes + looks.values.reduce(0) { total, perLook in perLook.values.reduce(total) { $0 + $1.bytes } }
    }

    /// - Parameters:
    ///   - polygons: 箱庭的多邊形（背景與每件家具）。
    ///   - rigs: 後台名單每一隻的造型，包含還沒上台的。
    ///   - effects: 共用特效的形狀。
    ///   - displayScale: 1pt 幾個實體像素（ADR 0012 起貼圖不跟螢幕倍率走，見 `vectorPixelsPerUnit`）。
    init?(device: MTLDevice, pixelFormat: MTLPixelFormat, polygons: [DrawKey: [ColoredPolygon]],
          rigs: [CharacterID: VectorRig], effects: EffectLibrary = .empty, displayScale: Double) {
        guard let queue = device.makeCommandQueue(),
              let library = device.makeDefaultLibrary(),
              let quadPipeline = Self.pipeline(device, library, pixelFormat, "quadVertex", "quadFragment"),
              let tintPipeline = Self.pipeline(device, library, pixelFormat, "quadVertex", "tintFragment"),
              let polygonPipeline = Self.pipeline(device, library, pixelFormat, "polygonVertex", "polygonFragment"),
              let smooth = Self.sampler(device)
        else { return nil }
        let metal = Metal(device: device, queue: queue)

        // 箱庭：每塊凸多邊形用扇形切成三角形
        var vertices: [PolygonVertex] = []
        var ranges: [DrawKey: Range<Int>] = [:]
        for (key, polygons) in polygons {
            let start = vertices.count
            for polygon in polygons where polygon.points.count >= 3 {
                let c = polygon.color
                let color = SIMD4<Float>(Float(c.red) / 255, Float(c.green) / 255, Float(c.blue) / 255, 1)
                let p = polygon.points.map { SIMD2<Float>(Float($0.x), Float($0.y)) }
                for i in 1..<(p.count - 1) {
                    vertices += [PolygonVertex(position: p[0], color: color), PolygonVertex(position: p[i], color: color),
                                 PolygonVertex(position: p[i + 1], color: color)]
                }
            }
            ranges[key] = start..<vertices.count
        }
        let polygonBuffer = vertices.isEmpty ? nil : device.makeBuffer(
            bytes: vertices, length: vertices.count * MemoryLayout<PolygonVertex>.stride, options: .storageModeShared)

        // 角色的方向與共用特效：載入時畫好，產生 mipmap；姿勢等用到才畫
        let pixelsPerUnit = Self.vectorPixelsPerUnit(displayScale: displayScale)
        let rasterize = PerfSignposts.signposter.beginInterval("rasterize")
        var looks: [CharacterID: [String: LookTextures]] = [:]
        for (id, rig) in rigs {
            for facing in rig.facings.keys {
                looks[id, default: [:]][facing] = Self.buildLook(rig, facing, pixelsPerUnit: pixelsPerUnit, metal: metal)
            }
        }
        var effectParts: [String: VectorPart] = [:]
        var effectBytes = 0
        if !effects.effects.isEmpty, let mipmaps = queue.makeCommandBuffer(), let blit = mipmaps.makeBlitCommandEncoder() {
            for (name, effect) in effects.effects {
                guard let images = VectorRasterizer.rasterizeEffect(effect, name: name, pixelsPerUnit: pixelsPerUnit),
                      let fill = Self.makeTexture(images.fill, device: device) else { continue }
                blit.generateMipmaps(for: fill)
                effectParts[name] = VectorPart(bounds: images.bounds, outline: nil, fill: fill)
                effectBytes += images.byteCount * 4 / 3
            }
            blit.endEncoding()
            mipmaps.commit()
            mipmaps.waitUntilCompleted()
        }
        PerfSignposts.signposter.endInterval("rasterize", rasterize)

        self.metal = metal
        self.pixelFormat = pixelFormat
        self.quadPipeline = quadPipeline
        self.tintPipeline = tintPipeline
        self.polygonPipeline = polygonPipeline
        self.smooth = smooth
        self.polygonBuffer = polygonBuffer
        self.polygonRanges = ranges
        self.rigs = rigs
        self.outlineColors = rigs.mapValues { Self.color($0.outline.color) }
        self.pixelsPerUnit = pixelsPerUnit
        self.looks = looks
        self.effectParts = effectParts
        self.effectBytes = effectBytes
        super.init()
        Self.log.info("textures \(self.textureBytes / 1024) KB, polygon vertices \(vertices.count)")
    }

    // MARK: - 造型的貼圖（ADR 0012）

    /// 畫一個造型的每個部件與影子，上傳成貼圖並產生 mipmap（等 GPU 做完才回傳）。可以在背景佇列呼叫。
    private nonisolated static func buildLook(_ rig: VectorRig, _ look: String, pixelsPerUnit: Double, metal: Metal) -> LookTextures? {
        guard rig.drawn(look) != nil, let mipmaps = metal.queue.makeCommandBuffer(), let blit = mipmaps.makeBlitCommandEncoder() else { return nil }
        var parts: [String: VectorPart] = [:]
        var bytes = 0
        for images in VectorRasterizer.rasterize(rig, facing: look, pixelsPerUnit: pixelsPerUnit) {
            guard let fill = makeTexture(images.fill, device: metal.device) else { continue }
            blit.generateMipmaps(for: fill)
            var outline: MTLTexture?
            if let coverage = images.outline, let texture = makeTexture(coverage, device: metal.device) {
                blit.generateMipmaps(for: texture)
                outline = texture
            }
            parts[images.name] = VectorPart(bounds: images.bounds, outline: outline, fill: fill)
            bytes += images.byteCount * 4 / 3
        }
        var shadow: (bounds: CGRect, coverage: MTLTexture, color: SIMD4<Float>)?
        if let image = VectorRasterizer.rasterizeShadow(rig, facing: look, pixelsPerUnit: pixelsPerUnit),
           let texture = makeTexture(image.coverage, device: metal.device), let color = rig.drawn(look)?.shadow?.color {
            blit.generateMipmaps(for: texture)
            shadow = (image.bounds, texture, Self.color(color))
            bytes += image.byteCount * 4 / 3
        }
        blit.endEncoding()
        mipmaps.commit()
        mipmaps.waitUntilCompleted()
        return LookTextures(parts: parts, shadow: shadow, bytes: bytes)
    }

    /// 照繪製清單決定哪些姿勢要留著：要用（含快要用）的缺了就交給背景佇列畫，沒有任何一隻要用的釋放。方向一直留著。
    private func updateResidency(_ list: DrawList) {
        var wanted = list.wantedLooks
        for item in list.items {
            switch item {
            case .character(let id, let look, _), .shadow(let id, let look, _, _): wanted.insert(LookKey(id: id, look: look))
            case .polygons, .effect: break
            }
        }
        // 用不到的姿勢釋放
        for (id, perLook) in looks {
            for look in perLook.keys where rigs[id]?.postures[look] != nil && !wanted.contains(LookKey(id: id, look: look)) {
                looks[id]?[look] = nil
            }
        }
        // 缺的姿勢交給背景佇列
        for key in wanted where looks[key.id]?[key.look] == nil && !loading.contains(key) {
            guard let rig = rigs[key.id], rig.postures[key.look] != nil else { continue }
            loading.insert(key)
            let metal = self.metal, ppu = pixelsPerUnit
            loader.async { [weak self] in
                let built = Self.buildLook(rig, key.look, pixelsPerUnit: ppu, metal: metal)
                Task { @MainActor in self?.finishLoading(key, built) }
            }
        }
    }

    private func finishLoading(_ key: LookKey, _ built: LookTextures?) {
        loading.remove(key)
        // 等的時候已經當場畫好（或已經不要了）就不放
        guard let built, looks[key.id]?[key.look] == nil, drawList?.wants(key) ?? false else { return }
        looks[key.id, default: [:]][key.look] = built
    }

    /// 這一格要畫的造型；還沒畫好的姿勢當場畫（會卡一下，記量測點）。
    private func textures(_ id: CharacterID, _ look: String) -> LookTextures? {
        if let ready = looks[id]?[look] { return ready }
        guard let rig = rigs[id], rig.postures[look] != nil else { return nil }
        PerfSignposts.signposter.emitEvent("lateLook", "\(look)")
        Self.log.info("late look \(look, privacy: .public)")
        let built = Self.buildLook(rig, look, pixelsPerUnit: pixelsPerUnit, metal: metal)
        looks[id, default: [:]][look] = built
        return built
    }

    // MARK: - Metal 物件

    private static func pipeline(_ device: MTLDevice, _ library: MTLLibrary, _ pixelFormat: MTLPixelFormat,
                                 _ vertex: String, _ fragment: String) -> MTLRenderPipelineState? {
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: vertex)
        descriptor.fragmentFunction = library.makeFunction(name: fragment)
        descriptor.rasterSampleCount = sampleCount
        let color = descriptor.colorAttachments[0]!
        color.pixelFormat = pixelFormat
        // 顏色已經乘過透明度，疊圖用「來源 + 底下 × (1 - 來源透明度)」
        color.isBlendingEnabled = true
        color.sourceRGBBlendFactor = .one
        color.sourceAlphaBlendFactor = .one
        color.destinationRGBBlendFactor = .oneMinusSourceAlpha
        color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        return try? device.makeRenderPipelineState(descriptor: descriptor)
    }

    /// 線性取樣加 mipmap：部件轉動、縮放時邊緣平滑。
    private static func sampler(_ device: MTLDevice) -> MTLSamplerState? {
        let d = MTLSamplerDescriptor()
        d.minFilter = .linear
        d.magFilter = .linear
        d.mipFilter = .linear
        d.sAddressMode = .clampToEdge
        d.tAddressMode = .clampToEdge
        return device.makeSamplerState(descriptor: d)
    }

    private nonisolated static func makeTexture(_ bitmap: RGBABitmap, device: MTLDevice) -> MTLTexture? {
        upload(bitmap.rgba, width: bitmap.width, height: bitmap.height, bytesPerPixel: 4, format: .rgba8Unorm, device: device)
    }

    /// 單色貼圖（ADR 0012）：每個像素 1 個位元組。
    private nonisolated static func makeTexture(_ bitmap: AlphaBitmap, device: MTLDevice) -> MTLTexture? {
        upload(bitmap.alpha, width: bitmap.width, height: bitmap.height, bytesPerPixel: 1, format: .r8Unorm, device: device)
    }

    private nonisolated static func upload(_ bytes: [UInt8], width: Int, height: Int, bytesPerPixel: Int, format: MTLPixelFormat,
                                           device: MTLDevice) -> MTLTexture? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: true)
        descriptor.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        bytes.withUnsafeBytes { raw in
            texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                            withBytes: raw.baseAddress!, bytesPerRow: width * bytesPerPixel)
        }
        return texture
    }

    /// `#rrggbb` → 不透明的 RGBA（0～1）；壞掉的顏色用黑色。
    private nonisolated static func color(_ hex: String) -> SIMD4<Float> {
        guard let c = RGBColor(hex: hex) else { return SIMD4(0, 0, 0, 1) }
        return SIMD4(Float(c.red) / 255, Float(c.green) / 255, Float(c.blue) / 255, 1)
    }

    /// 多重取樣的畫布，大小跟著畫面；實機上只在 GPU 晶片上（memoryless），模擬器不支援時改放顯示記憶體。
    private func multisampleTexture(width: Int, height: Int) -> MTLTexture? {
        if let multisample, multisample.width == width, multisample.height == height { return multisample }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: pixelFormat, width: width, height: height, mipmapped: false)
        d.textureType = .type2DMultisample
        d.sampleCount = Self.sampleCount
        d.usage = .renderTarget
        #if targetEnvironment(simulator)
        d.storageMode = .private
        #else
        d.storageMode = .memoryless
        #endif
        multisample = metal.device.makeTexture(descriptor: d)
        return multisample
    }

    // MARK: - 畫

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard let list = drawList, list.viewportWidth > 0 else { return }
        updateResidency(list)
        let size = view.drawableSize
        // 要畫布：沒有空的畫布時會在這裡等（量這一步，追偶發的變慢）
        let drawable = PerfSignposts.measure("acquireDrawable") { view.currentDrawable }
        guard let drawable, let target = multisampleTexture(width: Int(size.width), height: Int(size.height)),
              let buffer = metal.queue.makeCommandBuffer() else { return }
        let pass = MTLRenderPassDescriptor()
        let attachment = pass.colorAttachments[0]!
        attachment.texture = target
        attachment.resolveTexture = drawable.texture
        attachment.loadAction = .clear
        attachment.clearColor = view.clearColor
        attachment.storeAction = .multisampleResolve
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }

        // 清單用畫面上的 pt；1pt 等於幾個螢幕實體像素
        let pixelsPerPoint = size.width / list.viewportWidth
        let viewport = SIMD2<Float>(Float(size.width), Float(size.height))
        var polygonUniforms = PolygonUniforms(topLeft: SIMD2(Float(list.topLeftX), Float(list.topLeftY)), viewport: viewport,
                                              devicePerUnit: Float(list.pointsPerUnit * pixelsPerPoint))

        let encode = PerfSignposts.signposter.beginInterval("encode")
        defer { PerfSignposts.signposter.endInterval("encode", encode) }
        for item in list.items {
            switch item {
            case .polygons(let key):
                guard let polygonBuffer, let range = polygonRanges[key], !range.isEmpty else { continue }
                encoder.setRenderPipelineState(polygonPipeline)
                encoder.setVertexBuffer(polygonBuffer, offset: 0, index: 0)
                encoder.setVertexBytes(&polygonUniforms, length: MemoryLayout<PolygonUniforms>.stride, index: 1)
                encoder.drawPrimitives(type: .triangle, vertexStart: range.lowerBound, vertexCount: range.count)
            case .shadow(let id, let look, let transform, let alpha):
                guard let shadow = textures(id, look)?.shadow else { continue }
                encoder.setRenderPipelineState(tintPipeline)
                encoder.setFragmentSamplerState(smooth, index: 0)
                drawQuad(encoder, corners(shadow.bounds, transform, pixelsPerPoint), viewport, shadow.coverage,
                         color: shadow.color * Float(alpha))
            case .character(let id, let look, let parts):
                guard let textures = textures(id, look) else { continue }
                encoder.setFragmentSamplerState(smooth, index: 0)
                // 先畫整隻的外框（單色，乘上外框色），再畫顏色：部件重疊處才不會多出內線
                encoder.setRenderPipelineState(tintPipeline)
                let outlineColor = outlineColors[id] ?? SIMD4(0, 0, 0, 1)
                for part in parts {
                    guard let texture = textures.parts[part.name], let outline = texture.outline else { continue }
                    drawQuad(encoder, corners(texture.bounds, part.transform, pixelsPerPoint), viewport, outline, color: outlineColor)
                }
                encoder.setRenderPipelineState(quadPipeline)
                for part in parts {
                    guard let texture = textures.parts[part.name] else { continue }
                    drawQuad(encoder, corners(texture.bounds, part.transform, pixelsPerPoint), viewport, texture.fill, alpha: 1)
                }
            case .effect(let name, let transform, let alpha):
                guard let texture = effectParts[name], alpha > 0 else { continue }
                encoder.setRenderPipelineState(quadPipeline)
                encoder.setFragmentSamplerState(smooth, index: 0)
                drawQuad(encoder, corners(texture.bounds, transform, pixelsPerPoint), viewport, texture.fill, alpha: Float(alpha))
            }
        }
        encoder.endEncoding()
        buffer.present(drawable)
        buffer.commit()
    }

    /// 貼圖的四個角（左上、右上、左下、右下）照矩陣放到畫面上，單位是螢幕實體像素。
    private func corners(_ b: CGRect, _ transform: Affine2D, _ pixelsPerPoint: Double) -> [SIMD2<Float>] {
        [(b.minX, b.minY), (b.maxX, b.minY), (b.minX, b.maxY), (b.maxX, b.maxY)].map { corner in
            let p = transform.apply(corner.0, corner.1)
            return SIMD2<Float>(Float(p.x * pixelsPerPoint), Float(p.y * pixelsPerPoint))
        }
    }

    private func setQuad(_ encoder: MTLRenderCommandEncoder, _ corners: [SIMD2<Float>], _ viewport: SIMD2<Float>, _ texture: MTLTexture) {
        var quad = QuadUniforms(c0: corners[0], c1: corners[1], c2: corners[2], c3: corners[3], viewport: viewport)
        encoder.setVertexBytes(&quad, length: MemoryLayout<QuadUniforms>.stride, index: 0)
        encoder.setFragmentTexture(texture, index: 0)
    }

    /// 顏色的貼圖。`alpha` 是整張圖再乘上的透明度（特效淡入淡出用；角色是 1）。
    private func drawQuad(_ encoder: MTLRenderCommandEncoder, _ corners: [SIMD2<Float>], _ viewport: SIMD2<Float>,
                          _ texture: MTLTexture, alpha: Float) {
        setQuad(encoder, corners, viewport, texture)
        var alpha = alpha
        encoder.setFragmentBytes(&alpha, length: MemoryLayout<Float>.stride, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    }

    /// 單色的貼圖（ADR 0012）：蓋住多少乘上 `color`（已經乘過透明度）。
    private func drawQuad(_ encoder: MTLRenderCommandEncoder, _ corners: [SIMD2<Float>], _ viewport: SIMD2<Float>,
                          _ texture: MTLTexture, color: SIMD4<Float>) {
        setQuad(encoder, corners, viewport, texture)
        var color = color
        encoder.setFragmentBytes(&color, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    }
}
