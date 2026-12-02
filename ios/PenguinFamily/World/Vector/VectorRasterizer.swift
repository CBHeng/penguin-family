import CoreGraphics

/// 畫好的圖：每個像素 4 個位元組（R、G、B、A，顏色已經乘過透明度），由上而下、由左而右。直接送進 GPU 當貼圖。
nonisolated struct RGBABitmap: Equatable, Sendable {
    let width: Int
    let height: Int
    let rgba: [UInt8]

    init(width: Int, height: Int, rgba: [UInt8]) {
        precondition(rgba.count == width * height * 4, "位元組數和寬高不合")
        self.width = width
        self.height = height
        self.rgba = rgba
    }

    /// 佔多少記憶體（位元組）。
    var byteCount: Int { rgba.count }
}

/// 只有一個值的圖（ADR 0012）：每個像素 1 個位元組，是形狀蓋住多少（0～255），由上而下、由左而右。
/// 外框與影子都只有一種顏色，所以只存蓋住多少，畫的時候 shader 再乘上顏色。
nonisolated struct AlphaBitmap: Equatable, Sendable {
    let width: Int
    let height: Int
    let alpha: [UInt8]

    init(width: Int, height: Int, alpha: [UInt8]) {
        precondition(alpha.count == width * height, "位元組數和寬高不合")
        self.width = width
        self.height = height
        self.alpha = alpha
    }

    /// 佔多少記憶體（位元組）。
    var byteCount: Int { alpha.count }
}

/// 把向量角色的部件畫成貼圖（ADR 0007）：載入時用 Core Graphics 畫一次，之後每一格在 Metal 轉動、縮放這些貼圖。
///
/// 每個部件畫兩張：
/// - 外框：外形填滿、再加粗描一圈，只存蓋住多少（`AlphaBitmap`，ADR 0012），畫的時候乘上那隻的外框色。
///   繪圖時先把整隻的外框都畫完，再畫顏色，部件重疊處才不會多出內線。外形是空的部件（ADR 0010，例如眼睛）沒有這一張。
/// - 顏色：照順序畫每一層（RGBA）。
/// 共用特效（`EffectLibrary`）的形狀也用這裡畫，只有顏色一張；姿勢的影子只存蓋住多少，畫的時候乘上影子色與不透明度。
///
/// 解析度照箱庭最大的縮放準備（`pixelsPerUnit`，見 `SpriteRenderer.vectorPixelsPerUnit`，ADR 0012），縮小時交給 mipmap。
/// 每張圖是形狀的外接矩形（含外框、描線寬度）再往外 `edgePixels` 個像素，對齊像素格子。
/// 形狀一個一個分開畫，重疊的地方是聯集（和私有素材 repo 的 SVG 預覽一樣）；`clip` 每一組的形狀取聯集，組與組取交集。
/// 只畫畫好的方向；翻轉的方向（右前、右後）共用來源的貼圖，繪圖時才翻轉。
nonisolated enum VectorRasterizer {
    /// 每張圖在形狀四周多留幾個像素（ADR 0012）：抗鋸齒，與縮到最小時用的那一層 mipmap 還剩 1 個像素。
    static let edgePixels = 4.0

    /// 一個部件的兩張圖。
    struct PartImages: Sendable {
        let name: String
        /// 圖蓋住的範圍（角色畫布的單位，對齊像素格子）。
        let bounds: CGRect
        /// 外框蓋住多少；外形是空的部件沒有這一張（ADR 0010）。
        let outline: AlphaBitmap?
        let fill: RGBABitmap

        var byteCount: Int { (outline?.byteCount ?? 0) + fill.byteCount }
    }

    /// 姿勢的影子（ADR 0011）：只存蓋住多少，畫的時候乘上影子色與不透明度（ADR 0012）。
    struct ShadowImage: Sendable {
        let bounds: CGRect
        let coverage: AlphaBitmap

        var byteCount: Int { coverage.byteCount }
    }

    /// 某個方向或姿勢的每個部件，依 `drawOrder`。什麼形狀都沒有的部件（例如替身裡塗灰後的眼睛）不畫。
    static func rasterize(_ rig: VectorRig, facing name: String, pixelsPerUnit: Double) -> [PartImages] {
        guard let facing = rig.drawn(name) else { return [] }
        return facing.drawOrder.compactMap { partName in
            guard let part = facing.parts[partName] else { return nil }
            return images(of: part, name: partName, outlineWidth: rig.outline.width, pixelsPerUnit: pixelsPerUnit)
        }
    }

    /// 共用特效的形狀（ADR 0010）：只有顏色一張，不描外框。什麼形狀都沒有時是 nil。
    static func rasterizeEffect(_ effect: VectorRig.Part, name: String, pixelsPerUnit: Double) -> PartImages? {
        images(of: effect, name: name, outlineWidth: nil, pixelsPerUnit: pixelsPerUnit)
    }

    /// 某個方向或姿勢的影子（ADR 0011）：只存蓋住多少，畫的時候才乘影子色與不透明度。沒有影子是 nil。
    static func rasterizeShadow(_ rig: VectorRig, facing name: String, pixelsPerUnit: Double) -> ShadowImage? {
        guard let shadow = rig.drawn(name)?.shadow, shadow.part.hasShapes else { return nil }
        let bounds = Self.bounds(of: shadow.part, outlineWidth: 0, pixelsPerUnit: pixelsPerUnit)
        let coverage = drawCoverage(bounds, pixelsPerUnit) { ctx in
            for layer in shadow.part.layers {
                for shape in layer.shapes {
                    ctx.addPath(path(shape))
                    ctx.fillPath()
                }
            }
        }
        return ShadowImage(bounds: bounds, coverage: coverage)
    }

    /// `outlineWidth` 是 nil 時不畫外框（共用特效）。
    private static func images(of part: VectorRig.Part, name: String, outlineWidth: Double?, pixelsPerUnit: Double) -> PartImages? {
        guard part.hasShapes else { return nil }
        let bounds = Self.bounds(of: part, outlineWidth: outlineWidth ?? 0, pixelsPerUnit: pixelsPerUnit)
        var outlineImage: AlphaBitmap?
        if let outlineWidth, !part.silhouette.isEmpty {
            outlineImage = drawCoverage(bounds, pixelsPerUnit) { ctx in
                ctx.setLineWidth(outlineWidth * 2)
                ctx.setLineJoin(.round)
                for shape in part.silhouette {
                    ctx.addPath(path(shape))
                    ctx.drawPath(using: .fillStroke)
                }
            }
        }
        let fill = draw(bounds, pixelsPerUnit) { ctx in
            for layer in part.layers { drawLayer(layer, in: ctx, bounds: bounds, pixelsPerUnit: pixelsPerUnit) }
        }
        return PartImages(name: name, bounds: bounds, outline: outlineImage, fill: fill)
    }

    /// 某個角色所有畫好的方向與姿勢的部件貼圖共佔多少位元組（見 `textureBytes(_:look:pixelsPerUnit:)`）。
    static func textureBytes(_ rig: VectorRig, pixelsPerUnit: Double) -> Int {
        (Array(rig.facings.keys) + Array(rig.postures.keys)).reduce(0) { $0 + textureBytes(rig, look: $1, pixelsPerUnit: pixelsPerUnit) }
    }

    /// 一個畫好的方向或姿勢的貼圖共佔多少位元組：每個部件顏色 4 個位元組一個像素、外框 1 個（外形是空的沒有外框），
    /// 影子 1 個，加上 mipmap 約多 1/3。只用範圍算，不用真的畫；和畫出來的圖一樣大，繪圖層也照同樣的算法記錄用量。
    static func textureBytes(_ rig: VectorRig, look name: String, pixelsPerUnit: Double) -> Int {
        guard let facing = rig.drawn(name) else { return 0 }
        func pixels(_ part: VectorRig.Part, outlineWidth: Double) -> Int {
            let size = pixelSize(bounds(of: part, outlineWidth: outlineWidth, pixelsPerUnit: pixelsPerUnit), pixelsPerUnit)
            return size.width * size.height
        }
        // 每張圖各自加上 mipmap 再加總，和畫出來時一張一張記的用量一致
        let parts = facing.parts.values.filter(\.hasShapes).reduce(0) { total, part in
            total + pixels(part, outlineWidth: rig.outline.width) * (part.silhouette.isEmpty ? 4 : 5) * 4 / 3
        }
        let shadow = facing.shadow.map { $0.part.hasShapes ? pixels($0.part, outlineWidth: 0) * 4 / 3 : 0 } ?? 0
        return parts + shadow
    }

    /// 部件所有形狀的外接矩形，加上外框、描線寬度，再往外 `edgePixels` 個像素，對齊像素格子（ADR 0012）。
    static func bounds(of part: VectorRig.Part, outlineWidth: Double, pixelsPerUnit: Double) -> CGRect {
        var minX = Double.infinity, minY = Double.infinity, maxX = -Double.infinity, maxY = -Double.infinity
        func include(_ shapes: [VectorRig.Shape], pad: Double) {
            for shape in shapes {
                let b = shape.bounds
                minX = min(minX, b.minX - pad); minY = min(minY, b.minY - pad)
                maxX = max(maxX, b.maxX + pad); maxY = max(maxY, b.maxY + pad)
            }
        }
        include(part.silhouette, pad: outlineWidth)
        for layer in part.layers { include(layer.shapes, pad: (layer.width ?? 0) / 2) }
        let x0 = (minX * pixelsPerUnit).rounded(.down) - edgePixels, y0 = (minY * pixelsPerUnit).rounded(.down) - edgePixels
        let x1 = (maxX * pixelsPerUnit).rounded(.up) + edgePixels, y1 = (maxY * pixelsPerUnit).rounded(.up) + edgePixels
        return CGRect(x: x0 / pixelsPerUnit, y: y0 / pixelsPerUnit, width: (x1 - x0) / pixelsPerUnit, height: (y1 - y0) / pixelsPerUnit)
    }

    // MARK: - 畫圖

    private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    /// 一個部件的圖有幾個像素寬、高（範圍已經對齊像素格子，四捨五入只是去掉浮點誤差）。
    private static func pixelSize(_ bounds: CGRect, _ pixelsPerUnit: Double) -> (width: Int, height: Int) {
        (Int((bounds.width * pixelsPerUnit).rounded()), Int((bounds.height * pixelsPerUnit).rounded()))
    }

    /// 開一張全黑的單色圖，座標換成「角色畫布的單位、y 往下」，用白色畫；回傳每個像素蓋住多少，由上而下。
    private static func drawCoverage(_ bounds: CGRect, _ pixelsPerUnit: Double, _ body: (CGContext) -> Void) -> AlphaBitmap {
        let (width, height) = pixelSize(bounds, pixelsPerUnit)
        var bytes = [UInt8](repeating: 0, count: width * height)
        bytes.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            ctx.translateBy(x: 0, y: CGFloat(height))
            ctx.scaleBy(x: pixelsPerUnit, y: -pixelsPerUnit)
            ctx.translateBy(x: -bounds.minX, y: -bounds.minY)
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.setStrokeColor(gray: 1, alpha: 1)
            body(ctx)
        }
        return AlphaBitmap(width: width, height: height, alpha: bytes)
    }

    /// 開一張透明的圖，座標換成「角色畫布的單位、y 往下」再畫；回傳預乘透明度的 RGBA，由上而下。
    private static func draw(_ bounds: CGRect, _ pixelsPerUnit: Double, _ body: (CGContext) -> Void) -> RGBABitmap {
        let (width, height) = pixelSize(bounds, pixelsPerUnit)
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        bytes.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            ctx.translateBy(x: 0, y: CGFloat(height))
            ctx.scaleBy(x: pixelsPerUnit, y: -pixelsPerUnit)
            ctx.translateBy(x: -bounds.minX, y: -bounds.minY)
            body(ctx)
        }
        return RGBABitmap(width: width, height: height, rgba: bytes)
    }

    private static func drawLayer(_ layer: VectorRig.Layer, in ctx: CGContext, bounds: CGRect, pixelsPerUnit: Double) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        // 每一組裁切各做一張遮罩，依序套上去（裁切範圍取交集）。遮罩是由上而下的點陣圖：回到裝置座標套上去，再換回單位座標
        for group in layer.clip ?? [] {
            guard let mask = mask(group, bounds: bounds, pixelsPerUnit: pixelsPerUnit) else { continue }
            let units = ctx.ctm
            ctx.concatenate(units.inverted())
            ctx.clip(to: CGRect(x: 0, y: 0, width: mask.width, height: mask.height), mask: mask)
            ctx.concatenate(units)
        }
        if let fill = layer.fill, let color = cgColor(fill) {
            ctx.setFillColor(color)
            for shape in layer.shapes {
                ctx.addPath(path(shape))
                ctx.fillPath()
            }
        } else if let stroke = layer.stroke, let width = layer.width, let color = cgColor(stroke) {
            ctx.setStrokeColor(color)
            ctx.setLineWidth(width)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            for shape in layer.shapes {
                ctx.addPath(path(shape))
                ctx.strokePath()
            }
        }
    }

    /// 裁切範圍：每個形狀分開填白，取聯集。
    private static func mask(_ shapes: [VectorRig.Shape], bounds: CGRect, pixelsPerUnit: Double) -> CGImage? {
        let (width, height) = pixelSize(bounds, pixelsPerUnit)
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: pixelsPerUnit, y: -pixelsPerUnit)
        ctx.translateBy(x: -bounds.minX, y: -bounds.minY)
        ctx.setFillColor(gray: 1, alpha: 1)
        for shape in shapes {
            ctx.addPath(path(shape))
            ctx.fillPath()
        }
        return ctx.makeImage()
    }

    static func path(_ shape: VectorRig.Shape) -> CGPath {
        switch shape {
        case let .ellipse(cx, cy, rx, ry):
            return CGPath(ellipseIn: CGRect(x: cx - rx, y: cy - ry, width: rx * 2, height: ry * 2), transform: nil)
        case .path(let commands):
            let p = CGMutablePath()
            for command in commands {
                switch command {
                case let .move(x, y): p.move(to: CGPoint(x: x, y: y))
                case let .line(x, y): p.addLine(to: CGPoint(x: x, y: y))
                case let .curve(x1, y1, x2, y2, x, y):
                    p.addCurve(to: CGPoint(x: x, y: y), control1: CGPoint(x: x1, y: y1), control2: CGPoint(x: x2, y: y2))
                case .close: p.closeSubpath()
                }
            }
            return p
        }
    }

    private static func cgColor(_ hex: String) -> CGColor? {
        guard let c = RGBColor(hex: hex) else { return nil }
        return CGColor(colorSpace: colorSpace, components: [CGFloat(c.red) / 255, CGFloat(c.green) / 255, CGFloat(c.blue) / 255, 1])
    }
}
