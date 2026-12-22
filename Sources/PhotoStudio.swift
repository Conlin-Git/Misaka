import AppKit
import ImageIO
import Metal
import SceneKit
import SwiftUI
import UniformTypeIdentifiers
import simd

/// Built-in and extensible backgrounds for 4K postcard generation.
enum PostcardBackground: String, Codable, CaseIterable, Identifiable {
    case skyRooftop
    case sakuraSunset
    case nightCity
    case minimalPaper
    case transparent
    case custom

    var id: String { rawValue }
    var title: String {
        switch self {
        case .skyRooftop: return "晴空天台（内置）"
        case .sakuraSunset: return "樱花夕阳（内置）"
        case .nightCity: return "星夜微光（内置）"
        case .minimalPaper: return "极简纸纹（内置）"
        case .transparent: return "透明背景 PNG"
        case .custom: return "自定义图片…"
        }
    }
}

/// Output orientation at full 4K resolution.
enum PostcardAspect: String, Codable, CaseIterable, Identifiable {
    case landscape4K
    case portrait4K

    var id: String { rawValue }
    var title: String {
        switch self {
        case .landscape4K: return "横版 4K（3840×2160）"
        case .portrait4K: return "竖版 4K（2160×3840）"
        }
    }
    var pixelSize: CGSize {
        switch self {
        case .landscape4K: return CGSize(width: 3840, height: 2160)
        case .portrait4K: return CGSize(width: 2160, height: 3840)
        }
    }
    var previewSize: CGSize {
        switch self {
        case .landscape4K: return CGSize(width: 800, height: 450)
        case .portrait4K: return CGSize(width: 450, height: 800)
        }
    }
}

/// Quick character framing presets inside the postcard.
enum PostcardPlacement: String, CaseIterable, Identifiable {
    case center, left, right, closeup
    var id: String { rawValue }
    var title: String {
        switch self {
        case .center: return "居中全身"
        case .left: return "靠左留白"
        case .right: return "靠右留白"
        case .closeup: return "半身特写"
        }
    }
    var defaults: (x: Double, y: Double, scale: Double) {
        switch self {
        case .center: return (0.0, 0.0, 1.0)
        case .left: return (-0.23, 0.0, 1.02)
        case .right: return (0.23, 0.0, 1.02)
        case .closeup: return (0.0, -0.22, 1.58)
        }
    }
}

/// Full configuration for rendering a postcard or preview.
struct PostcardConfig: Equatable {
    var action: PetAction = PetAction(rawValue: "CrossPeace") ?? .peace
    var frameProgress: Double = 0.25
    var yawDegrees: Double = 0
    var moodOverride: FaceMood? = nil
    var lighting: LightingMode = .day
    var showFootShadow: Bool = true

    var aspect: PostcardAspect = .landscape4K
    var background: PostcardBackground = .skyRooftop
    var customBackgroundURL: URL? = nil

    /// Normalized character position offsets (-0.45...0.45) and scale (0.55...2.2).
    var offsetX: Double = 0.0
    var offsetY: Double = 0.0
    var characterScale: Double = 1.0

    var showPostcardFrame: Bool = true
    var showPostmark: Bool = true
    var showSignature: Bool = true
    var caption: String = "Wish you a bright day."
    var dateStamp: String = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy.MM.dd"
        return f.string(from: Date())
    }()
}

/// Offscreen Metal + CoreGraphics renderer for 4K postcards.
enum PostcardRenderer {
    /// Renders the character from `petView`'s scene at `size` into a transparent CGImage using Metal 4x MSAA.
    static func renderCharacter(from petView: PetView, size: CGSize, config: PostcardConfig) -> CGImage? {
        submit(from:petView,size:size,config:config)?.image()
    }

    /// Snapshot scene state on the main thread. The returned job owns only GPU resources.
    static func submit(from petView: PetView, size: CGSize, config: PostcardConfig) -> RenderJob? {
        guard let scene = petView.scene,
              let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else { return nil }

        let width = max(64, Int(size.width.rounded()))
        let height = max(64, Int(size.height.rounded()))

        // Apply pose, yaw, lighting, mood, and shadow on a clean snapshot of the live scene,
        // restoring any overridden visual state right after encoding.
        let prevPoseMode = petView.poseMode
        let prevFrozen = petView.poseFrozen
        let prevMood = petView.overrideMood
        let prevShadow = petView.footShadowEnabled
        let prevLighting = petView.lightingMode
        let prevScale = petView.cameraNode.camera?.orthographicScale ?? 0.795
        let prevCamPos = petView.cameraNode.simdPosition
        let prevCamOri = petView.cameraNode.simdOrientation

        defer {
            petView.poseMode = prevPoseMode
            petView.poseFrozen = prevFrozen
            petView.overrideMood = prevMood
            petView.footShadowEnabled = prevShadow
            petView.lightingMode = prevLighting
            petView.cameraNode.camera?.orthographicScale = prevScale
            petView.cameraNode.simdPosition = prevCamPos
            petView.cameraNode.simdOrientation = prevCamOri
            petView.orbit(dx: 0)
            petView.needsDisplay = true
        }

        SCNTransaction.begin()
        SCNTransaction.disableActions = true
        petView.poseMode = true
        petView.poseFrozen = true
        petView.overrideMood = config.moodOverride
        petView.footShadowEnabled = config.showFootShadow
        petView.lightingMode = config.lighting
        petView.refreshLighting(force: true)
        petView.player.freezePose(config.action, fraction: config.frameProgress)
        petView.player.character.look(.zero)
        petView.springs?.restorePose()
        petView.tick(ProcessInfo.processInfo.systemUptime)

        // Position camera for framing at the requested yaw, scale, and X/Y offsets.
        let yaw = Float(config.yawDegrees * .pi / 180.0)
        let baseHalfHeight = PetView.desktopProjectionHeight / 2.0
        let orthoHalfHeight = baseHalfHeight / max(0.45, config.characterScale)
        let aspectRatio = Double(width) / Double(height)
        let orthoHalfWidth = orthoHalfHeight * aspectRatio

        // Shifting the camera opposite to offsetX/offsetY moves the character toward offsetX/offsetY in frame.
        let shiftRight = -Float(config.offsetX * 2.0 * orthoHalfWidth)
        let shiftUp = -Float(config.offsetY * 2.0 * orthoHalfHeight)
        let baseTargetY = Float(min(0.66, baseHalfHeight - 0.035))
        let rightVec = SIMD3<Float>(cos(yaw), 0, -sin(yaw))
        let target = SIMD3<Float>(0, baseTargetY + shiftUp, 0) + rightVec * shiftRight
        let forward = SIMD3<Float>(sin(yaw), 0, cos(yaw))

        petView.cameraNode.simdPosition = target + forward * 3.0
        petView.cameraNode.simdOrientation = simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0))
        petView.cameraNode.camera?.orthographicScale = orthoHalfHeight
        SCNTransaction.commit()
        SCNTransaction.flush()

        let renderer = SCNRenderer(device: device, options: nil)
        renderer.scene = scene
        renderer.pointOfView = petView.cameraNode

        let sampleCount = device.supportsTextureSampleCount(4) ? 4 : 1
        let resolveDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb, width: width, height: height, mipmapped: false)
        resolveDesc.usage = [.renderTarget, .shaderRead]
        resolveDesc.storageMode = .managed
        guard let resolveTex = device.makeTexture(descriptor: resolveDesc) else { return nil }

        let depthDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float, width: width, height: height, mipmapped: false)
        depthDesc.textureType = sampleCount > 1 ? .type2DMultisample : .type2D
        depthDesc.sampleCount = sampleCount
        depthDesc.usage = .renderTarget
        depthDesc.storageMode = .private
        guard let depthTex = device.makeTexture(descriptor: depthDesc) else { return nil }

        let pass = MTLRenderPassDescriptor()
        if sampleCount > 1 {
            let msaaDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb, width: width, height: height, mipmapped: false)
            msaaDesc.textureType = .type2DMultisample
            msaaDesc.sampleCount = sampleCount
            msaaDesc.usage = .renderTarget
            msaaDesc.storageMode = .private
            guard let msaaTex = device.makeTexture(descriptor: msaaDesc) else { return nil }
            pass.colorAttachments[0].texture = msaaTex
            pass.colorAttachments[0].resolveTexture = resolveTex
            pass.colorAttachments[0].storeAction = .multisampleResolve
        } else {
            pass.colorAttachments[0].texture = resolveTex
            pass.colorAttachments[0].storeAction = .store
        }
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.depthAttachment.texture = depthTex
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.storeAction = .dontCare

        guard let cmd = queue.makeCommandBuffer() else { return nil }
        renderer.render(
            atTime: CACurrentMediaTime(),
            viewport: CGRect(x: 0, y: 0, width: width, height: height),
            commandBuffer: cmd,
            passDescriptor: pass
        )
        if let blit = cmd.makeBlitCommandEncoder() {
            blit.synchronize(resource: resolveTex)
            blit.endEncoding()
        }
        cmd.commit()
        return RenderJob(command:cmd,texture:resolveTex)
    }

    struct RenderJob {
        let command: MTLCommandBuffer
        let texture: MTLTexture

        func image() -> CGImage? {
            command.waitUntilCompleted()
            guard command.status == .completed else { return nil }
            let width = texture.width, height = texture.height, bytesPerRow = width * 4
            var raw = Data(count:bytesPerRow * height)
            raw.withUnsafeMutableBytes { bytes in
                texture.getBytes(bytes.baseAddress!,bytesPerRow:bytesPerRow,from:MTLRegionMake2D(0,0,width,height),mipmapLevel:0)
            }
            let colorSpace = CGColorSpace(name:CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            let bitmapInfo = CGBitmapInfo(rawValue:CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            guard let provider = CGDataProvider(data:raw as CFData) else { return nil }
            return CGImage(width:width,height:height,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:bytesPerRow,
                           space:colorSpace,bitmapInfo:bitmapInfo,provider:provider,decode:nil,
                           shouldInterpolate:true,intent:.defaultIntent)
        }

        func finish(config: PostcardConfig, to url: URL? = nil) throws -> CGImage {
            guard let image = image() else { throw PetError("无法读取 Metal 渲染结果") }
            let size = CGSize(width:image.width,height:image.height)
            guard let final = PostcardRenderer.composePostcard(characterImage:image,size:size,config:config) else {
                throw PetError(config.background == .custom ? "无法读取背景，请重新选择图片" : "无法合成明信片")
            }
            if let url { try OutfitPainter.writePNG(final,to:url) }
            return final
        }
    }

    /// Composes background + 3D character + optional postcard typography into a final CGImage.
    static func composePostcard(characterImage: CGImage, size: CGSize, config: PostcardConfig) -> CGImage? {
        let width = Int(size.width.rounded())
        let height = Int(size.height.rounded())
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        let fullRect = CGRect(x: 0, y: 0, width: width, height: height)
        let border = config.showPostcardFrame ? round(min(CGFloat(width), CGFloat(height)) * 0.038) : 0
        let contentRect = fullRect.insetBy(dx: border, dy: border)

        if config.showPostcardFrame {
            // Only the border: with a transparent background the picture inside it stays transparent.
            ctx.setFillColor(CGColor(srgbRed: 0.985, green: 0.980, blue: 0.968, alpha: 1))
            ctx.addRects([fullRect,contentRect])
            ctx.fillPath(using:.evenOdd)
        }

        ctx.saveGState()
        if config.showPostcardFrame {
            ctx.clip(to: contentRect)
        }

        // 1. Background layer
        if config.background == .custom {
            guard let url = config.customBackgroundURL, let img = OutfitPainter.image(url) else { return nil }
            drawAspectFill(img,in:ctx,rect:contentRect)
        } else { drawBackground(in: ctx, rect: contentRect, config: config) }

        // 2. Character layer
        ctx.interpolationQuality = .high
        ctx.draw(characterImage, in: contentRect)

        // 3. Subtle postcard typography & postmark overlays
        drawPostcardOverlays(in: ctx, rect: contentRect, config: config)

        ctx.restoreGState()

        if config.showPostcardFrame {
            ctx.setStrokeColor(CGColor(srgbRed: 0.85, green: 0.83, blue: 0.79, alpha: 0.8))
            ctx.setLineWidth(max(1, border * 0.03))
            ctx.stroke(contentRect)
        }

        return ctx.makeImage()
    }

    /// Renders and saves a full 4K PNG postcard to `destination`.
    static func export4K(from petView: PetView, config: PostcardConfig, to destination: URL) throws {
        let size = config.aspect.pixelSize
        guard let job = submit(from:petView,size:size,config:config) else { throw PetError("无法渲染 4K 明信片") }
        _ = try job.finish(config:config,to:destination)
    }

    // MARK: - Built-in Procedural Backgrounds

    private static func drawBackground(in ctx: CGContext, rect: CGRect, config: PostcardConfig) {
        switch config.background {
        case .transparent:
            return
        case .custom: return // loaded by composePostcard so errors propagate
        case .skyRooftop:
            drawSkyRooftop(in: ctx, rect: rect)
        case .sakuraSunset:
            drawSakuraSunset(in: ctx, rect: rect)
        case .nightCity:
            drawNightCity(in: ctx, rect: rect)
        case .minimalPaper:
            drawMinimalPaper(in: ctx, rect: rect)
        }
    }

    private static func drawAspectFill(_ image: CGImage, in ctx: CGContext, rect: CGRect) {
        let imgAspect = CGFloat(image.width) / CGFloat(max(1, image.height))
        let dstAspect = rect.width / max(1, rect.height)
        var drawRect = rect
        if imgAspect > dstAspect {
            let newW = rect.height * imgAspect
            drawRect = CGRect(x: rect.midX - newW / 2, y: rect.minY, width: newW, height: rect.height)
        } else {
            let newH = rect.width / imgAspect
            drawRect = CGRect(x: rect.minX, y: rect.midY - newH / 2, width: rect.width, height: newH)
        }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: drawRect)
    }

    private static func drawGradient(_ ctx: CGContext, rect: CGRect, colors: [CGColor], locations: [CGFloat]) {
        guard let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: locations) else { return }
        ctx.drawLinearGradient(grad, start: CGPoint(x: rect.midX, y: rect.maxY), end: CGPoint(x: rect.midX, y: rect.minY), options: [])
    }

    private static func drawSkyRooftop(in ctx: CGContext, rect: CGRect) {
        drawGradient(ctx, rect: rect, colors: [
            CGColor(srgbRed: 0.24, green: 0.56, blue: 0.92, alpha: 1),
            CGColor(srgbRed: 0.53, green: 0.78, blue: 0.97, alpha: 1),
            CGColor(srgbRed: 0.87, green: 0.94, blue: 0.99, alpha: 1),
            CGColor(srgbRed: 0.98, green: 0.96, blue: 0.92, alpha: 1)
        ], locations: [0.0, 0.42, 0.78, 1.0])

        // Soft warm sun glow in top-left
        let sunCenter = CGPoint(x: rect.minX + rect.width * 0.18, y: rect.minY + rect.height * 0.82)
        if let sunGrad = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: [
                CGColor(srgbRed: 1.0, green: 0.98, blue: 0.88, alpha: 0.75),
                CGColor(srgbRed: 1.0, green: 0.96, blue: 0.82, alpha: 0.18),
                CGColor(srgbRed: 1.0, green: 0.96, blue: 0.82, alpha: 0.0)
            ] as CFArray,
            locations: [0.0, 0.35, 1.0]
        ) {
            ctx.drawRadialGradient(sunGrad, startCenter: sunCenter, startRadius: 0, endCenter: sunCenter, endRadius: rect.width * 0.36, options: [])
        }

        // Layered soft anime-style cumulus clouds
        func cloud(cx: CGFloat, cy: CGFloat, w: CGFloat, h: CGFloat, alpha: CGFloat) {
            ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: alpha))
            let puffs: [(CGFloat, CGFloat, CGFloat)] = [
                (-0.34, -0.06, 0.28), (-0.12, 0.12, 0.36), (0.14, 0.08, 0.32), (0.34, -0.08, 0.24), (0.0, -0.10, 0.34)
            ]
            for (px, py, pr) in puffs {
                let r = w * pr
                ctx.fillEllipse(in: CGRect(x: cx + w * px - r, y: cy + h * py - r * 0.65, width: r * 2, height: r * 1.3))
            }
        }
        cloud(cx: rect.minX + rect.width * 0.26, cy: rect.minY + rect.height * 0.64, w: rect.width * 0.28, h: rect.height * 0.16, alpha: 0.82)
        cloud(cx: rect.minX + rect.width * 0.76, cy: rect.minY + rect.height * 0.72, w: rect.width * 0.32, h: rect.height * 0.18, alpha: 0.76)
        cloud(cx: rect.minX + rect.width * 0.56, cy: rect.minY + rect.height * 0.46, w: rect.width * 0.22, h: rect.height * 0.12, alpha: 0.55)

        // Distant soft city horizon silhouette
        let horizonY = rect.minY + rect.height * 0.21
        ctx.setFillColor(CGColor(srgbRed: 0.68, green: 0.78, blue: 0.89, alpha: 0.55))
        let buildings: [(CGFloat, CGFloat, CGFloat)] = [
            (0.02, 0.05, 0.09), (0.08, 0.04, 0.13), (0.13, 0.06, 0.07), (0.20, 0.05, 0.11),
            (0.27, 0.07, 0.08), (0.36, 0.04, 0.14), (0.64, 0.05, 0.12), (0.71, 0.06, 0.09),
            (0.79, 0.05, 0.15), (0.86, 0.06, 0.10), (0.93, 0.06, 0.08)
        ]
        for (bx, bw, bh) in buildings {
            ctx.fill(CGRect(x: rect.minX + rect.width * bx, y: horizonY, width: rect.width * bw, height: rect.height * bh))
        }

        // Rooftop deck floor
        drawGradient(ctx, rect: CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height * 0.21), colors: [
            CGColor(srgbRed: 0.84, green: 0.86, blue: 0.89, alpha: 1),
            CGColor(srgbRed: 0.93, green: 0.93, blue: 0.94, alpha: 1)
        ], locations: [0.0, 1.0])

        // Clean rooftop handrail line
        ctx.setStrokeColor(CGColor(srgbRed: 0.52, green: 0.60, blue: 0.70, alpha: 0.42))
        ctx.setLineWidth(max(2, rect.height * 0.003))
        let railY = rect.minY + rect.height * 0.27
        ctx.move(to: CGPoint(x: rect.minX, y: railY))
        ctx.addLine(to: CGPoint(x: rect.maxX, y: railY))
        ctx.strokePath()
    }

    private static func drawSakuraSunset(in ctx: CGContext, rect: CGRect) {
        drawGradient(ctx, rect: rect, colors: [
            CGColor(srgbRed: 0.34, green: 0.32, blue: 0.58, alpha: 1),
            CGColor(srgbRed: 0.78, green: 0.47, blue: 0.59, alpha: 1),
            CGColor(srgbRed: 0.98, green: 0.72, blue: 0.58, alpha: 1),
            CGColor(srgbRed: 1.0, green: 0.91, blue: 0.78, alpha: 1)
        ], locations: [0.0, 0.38, 0.76, 1.0])

        // Setting sun glow
        let sun = CGPoint(x: rect.minX + rect.width * 0.72, y: rect.minY + rect.height * 0.32)
        if let g = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: [
                CGColor(srgbRed: 1.0, green: 0.96, blue: 0.85, alpha: 0.9),
                CGColor(srgbRed: 1.0, green: 0.78, blue: 0.58, alpha: 0.35),
                CGColor(srgbRed: 1.0, green: 0.65, blue: 0.55, alpha: 0.0)
            ] as CFArray,
            locations: [0, 0.35, 1]
        ) {
            ctx.drawRadialGradient(g, startCenter: sun, startRadius: 0, endCenter: sun, endRadius: rect.width * 0.35, options: [])
        }

        // Deterministic floating sakura petals
        let petals: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [
            (0.08, 0.85, 0.012, 0.4), (0.16, 0.68, 0.015, -0.3), (0.24, 0.79, 0.010, 0.8),
            (0.32, 0.55, 0.013, 0.2), (0.12, 0.38, 0.011, -0.6), (0.78, 0.84, 0.014, 0.5),
            (0.86, 0.66, 0.016, -0.4), (0.91, 0.48, 0.011, 0.9), (0.72, 0.62, 0.012, -0.2),
            (0.64, 0.88, 0.010, 0.6), (0.83, 0.28, 0.013, -0.5), (0.21, 0.24, 0.012, 0.3)
        ]
        for (px, py, ps, rot) in petals {
            let x = rect.minX + rect.width * px
            let y = rect.minY + rect.height * py
            let s = min(rect.width, rect.height) * ps
            ctx.saveGState()
            ctx.translateBy(x: x, y: y)
            ctx.rotate(by: rot)
            ctx.setFillColor(CGColor(srgbRed: 1.0, green: 0.88, blue: 0.92, alpha: 0.82))
            ctx.fillEllipse(in: CGRect(x: -s, y: -s * 0.55, width: s * 2, height: s * 1.1))
            ctx.restoreGState()
        }
    }

    private static func drawNightCity(in ctx: CGContext, rect: CGRect) {
        drawGradient(ctx, rect: rect, colors: [
            CGColor(srgbRed: 0.06, green: 0.09, blue: 0.19, alpha: 1),
            CGColor(srgbRed: 0.11, green: 0.16, blue: 0.32, alpha: 1),
            CGColor(srgbRed: 0.18, green: 0.22, blue: 0.38, alpha: 1)
        ], locations: [0.0, 0.58, 1.0])

        // Stars
        for i in 0..<48 {
            let fx = CGFloat((i * 73 + 19) % 97) / 97.0
            let fy = 0.45 + CGFloat((i * 41 + 11) % 53) / 100.0
            let r = max(1.0, min(rect.width, rect.height) * (i % 5 == 0 ? 0.0024 : 0.0014))
            ctx.setFillColor(CGColor(srgbRed: 0.95, green: 0.97, blue: 1.0, alpha: i % 3 == 0 ? 0.85 : 0.48))
            ctx.fillEllipse(in: CGRect(x: rect.minX + rect.width * fx, y: rect.minY + rect.height * fy, width: r * 2, height: r * 2))
        }

        // Warm bokeh city lights near the lower third
        let bokeh: [(CGFloat, CGFloat, CGFloat, CGColor)] = [
            (0.14, 0.22, 0.05, CGColor(srgbRed: 1.0, green: 0.82, blue: 0.48, alpha: 0.20)),
            (0.26, 0.16, 0.035, CGColor(srgbRed: 0.45, green: 0.82, blue: 1.0, alpha: 0.18)),
            (0.74, 0.20, 0.06, CGColor(srgbRed: 1.0, green: 0.62, blue: 0.78, alpha: 0.18)),
            (0.85, 0.28, 0.045, CGColor(srgbRed: 1.0, green: 0.88, blue: 0.55, alpha: 0.22)),
            (0.62, 0.14, 0.04, CGColor(srgbRed: 0.50, green: 0.85, blue: 1.0, alpha: 0.16))
        ]
        for (bx, by, br, color) in bokeh {
            let r = min(rect.width, rect.height) * br
            ctx.setFillColor(color)
            ctx.fillEllipse(in: CGRect(x: rect.minX + rect.width * bx - r, y: rect.minY + rect.height * by - r, width: r * 2, height: r * 2))
        }
    }

    private static func drawMinimalPaper(in ctx: CGContext, rect: CGRect) {
        drawGradient(ctx, rect: rect, colors: [
            CGColor(srgbRed: 0.97, green: 0.955, blue: 0.93, alpha: 1),
            CGColor(srgbRed: 0.945, green: 0.925, blue: 0.895, alpha: 1)
        ], locations: [0.0, 1.0])
    }

    // MARK: - Postcard Typography & Postmark

    private static func drawPostcardOverlays(in ctx: CGContext, rect: CGRect, config: PostcardConfig) {
        let unit = min(rect.width, rect.height)
        let darkBg = (config.background == .nightCity || config.background == .sakuraSunset)
        let inkColor = darkBg
            ? NSColor(srgbRed: 1.0, green: 0.99, blue: 0.97, alpha: 0.92)
            : NSColor(srgbRed: 0.16, green: 0.19, blue: 0.25, alpha: 0.86)
        let subtleInk = inkColor.withAlphaComponent(0.68)

        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx

        let pad = unit * 0.042

        // Top-right postmark stamp
        if config.showPostmark {
            let stampR = unit * 0.068
            let cx = rect.maxX - pad - stampR
            let cy = rect.maxY - pad - stampR
            ctx.saveGState()
            ctx.setStrokeColor(subtleInk.cgColor)
            ctx.setLineWidth(max(1.5, unit * 0.0022))
            ctx.strokeEllipse(in: CGRect(x: cx - stampR, y: cy - stampR, width: stampR * 2, height: stampR * 2))
            ctx.strokeEllipse(in: CGRect(x: cx - stampR * 0.82, y: cy - stampR * 0.82, width: stampR * 1.64, height: stampR * 1.64))

            let stampFont = NSFont.monospacedSystemFont(ofSize: max(10, unit * 0.017), weight: .semibold)
            let labelFont = NSFont.systemFont(ofSize: max(8, unit * 0.013), weight: .medium)
            let pStyle = NSMutableParagraphStyle()
            pStyle.alignment = .center
            let dateAttr: [NSAttributedString.Key: Any] = [.font: stampFont, .foregroundColor: inkColor, .paragraphStyle: pStyle]
            let subAttr: [NSAttributedString.Key: Any] = [.font: labelFont, .foregroundColor: subtleInk, .paragraphStyle: pStyle]
            NSString(string: "OTOHA POST").draw(
                in: CGRect(x: cx - stampR, y: cy + stampR * 0.12, width: stampR * 2, height: stampR * 0.4),
                withAttributes: subAttr
            )
            NSString(string: config.dateStamp).draw(
                in: CGRect(x: cx - stampR, y: cy - stampR * 0.28, width: stampR * 2, height: stampR * 0.45),
                withAttributes: dateAttr
            )
            ctx.restoreGState()
        }

        // Bottom-left caption
        let trimmedCaption = config.caption.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedCaption.isEmpty {
            let shadow = NSShadow()
            shadow.shadowColor = darkBg ? NSColor(white: 0, alpha: 0.45) : NSColor(white: 1, alpha: 0.55)
            shadow.shadowBlurRadius = unit * 0.008
            shadow.shadowOffset = NSSize(width: 0, height: -unit * 0.001)
            let font = NSFont(name: "PingFangSC-Medium", size: max(14, unit * 0.032))
                ?? NSFont.systemFont(ofSize: max(14, unit * 0.032), weight: .medium)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: inkColor,
                .shadow: shadow
            ]
            NSString(string: trimmedCaption).draw(
                in: CGRect(x: rect.minX + pad, y: rect.minY + pad, width: rect.width * 0.62, height: unit * 0.11),
                withAttributes: attrs
            )
        }

        // Bottom-right signature
        if config.showSignature {
            let sigFont = NSFont.systemFont(ofSize: max(11, unit * 0.020), weight: .semibold)
            let pStyle = NSMutableParagraphStyle()
            pStyle.alignment = .right
            let attrs: [NSAttributedString.Key: Any] = [
                .font: sigFont,
                .foregroundColor: subtleInk,
                .kern: max(1.2, unit * 0.003),
                .paragraphStyle: pStyle
            ]
            NSString(string: "SHIOMI OTOHA · 汐见音羽").draw(
                in: CGRect(x: rect.maxX - pad - rect.width * 0.45, y: rect.minY + pad, width: rect.width * 0.45, height: unit * 0.05),
                withAttributes: attrs
            )
        }

        NSGraphicsContext.restoreGraphicsState()
    }
}

/// Interactive SwiftUI Postcard & Pose Studio window.
/// Uses its own isolated `stageView` so previewing and exporting never disturb the desktop pet.
struct PostcardStudioView: View {
    @ObservedObject var library: Library
    let stageView: PetView
    let isPoseMode: () -> Bool
    let onTogglePoseMode: (Bool) -> Void
    let onExported: (URL) -> Void

    @State private var config = PostcardConfig()
    @State private var previewImage: NSImage?
    @State private var previewTask: Task<Void,Never>?
    @State private var exporting = false
    @State private var statusMessage = ""
    @State private var poseModeOn = false

    private var actionKeyBinding: Binding<String> {
        Binding(
            get: { config.action.rawValue },
            set: { raw in
                if let picked = PetAction(rawValue: raw) {
                    config.action = picked
                }
            }
        )
    }

    var body: some View {
        HStack(spacing: 0) {
            // Left: live postcard preview
            VStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12)
                        .fill(Color(nsColor: .underPageBackgroundColor))
                    if let previewImage {
                        Image(nsImage: previewImage)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
                            .padding(14)
                    } else if !statusMessage.isEmpty {
                        Text(statusMessage).foregroundStyle(.secondary)
                    } else {
                        ProgressView("生成预览…")
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                HStack {
                    Toggle("桌面摆拍 / 录屏模式（隐藏气泡、暂停轮播）", isOn: $poseModeOn)
                        .onChange(of: poseModeOn) { on in
                            onTogglePoseMode(on)
                        }
                    Spacer()
                }
                HStack {
                    if exporting { ProgressView().controlSize(.small) }
                    Text(statusMessage).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("复制到剪贴板") { producePostcard(to:nil) }.disabled(exporting)
                    Button("导出 4K 明信片…") { export4KPostcard() }
                        .buttonStyle(.borderedProminent)
                        .disabled(exporting)
                }
            }
            .padding(16)
            .frame(minWidth: 500)

            Divider()

            // Right: controls
            Form {
                Section("姿势与表情") {
                    LabeledContent("动作姿势") {
                        ActionPicker(selection: actionKeyBinding, label: "动作姿势")
                            .frame(width: 190)
                    }
                    HStack {
                        Text("定格进度")
                        Slider(value: $config.frameProgress, in: 0...1)
                        Text("\(Int(config.frameProgress * 100))%").monospacedDigit().frame(width: 38, alignment: .trailing)
                    }
                    HStack {
                        Text("镜头角度")
                        Slider(value: $config.yawDegrees, in: -180...180)
                        Text("\(Int(config.yawDegrees))°").monospacedDigit().frame(width: 40, alignment: .trailing)
                    }
                    Picker("表情", selection: $config.moodOverride) {
                        Text("跟随动作").tag(FaceMood?.none)
                        ForEach(FaceMood.allCases, id: \.self) { m in
                            Text(moodTitle(m)).tag(FaceMood?.some(m))
                        }
                    }
                    Picker("布光风格", selection: $config.lighting) {
                        ForEach(LightingMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    Toggle("脚底柔和阴影", isOn: $config.showFootShadow)
                }

                Section("位置与构图") {
                    Picker("画幅", selection: $config.aspect) {
                        ForEach(PostcardAspect.allCases) { a in Text(a.title).tag(a) }
                    }
                    HStack(spacing: 6) {
                        ForEach(PostcardPlacement.allCases) { p in
                            Button(p.title) {
                                let d = p.defaults
                                config.offsetX = d.x
                                config.offsetY = d.y
                                config.characterScale = d.scale
                            }.controlSize(.small)
                        }
                    }
                    HStack {
                        Text("左右位置")
                        Slider(value: $config.offsetX, in: -0.42...0.42)
                    }
                    HStack {
                        Text("上下位置")
                        Slider(value: $config.offsetY, in: -0.35...0.35)
                    }
                    HStack {
                        Text("人物缩放")
                        Slider(value: $config.characterScale, in: 0.6...2.1)
                        Text(String(format: "%.2fx", config.characterScale)).monospacedDigit().frame(width: 44, alignment: .trailing)
                    }
                }

                Section("背景与明信片排版") {
                    Picker("背景", selection: $config.background) {
                        ForEach(PostcardBackground.allCases) { bg in
                            Text(bg.title).tag(bg)
                        }
                    }
                    if config.background == .custom {
                        HStack {
                            Text(config.customBackgroundURL?.lastPathComponent ?? "未选择图片")
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            Spacer()
                            Button("选择图片…") { chooseCustomBackground() }
                        }
                    }
                    Toggle("明信片白边相框", isOn: $config.showPostcardFrame)
                    Toggle("右上角日期邮戳", isOn: $config.showPostmark)
                    if config.showPostmark {
                        TextField("邮戳日期", text: $config.dateStamp)
                    }
                    TextField("明信片寄语（留空隐藏）", text: $config.caption)
                    Button("生成本月陪伴纪念卡") {
                        config.caption = library.companionStats.monthlyCaption()
                        config.showPostmark = true
                    }
                    Toggle("右下角角色署名", isOn: $config.showSignature)
                }
            }
            .formStyle(.grouped)
            .frame(width: 340)
        }
        .frame(minWidth: 860, minHeight: 580)
        .onAppear {
            poseModeOn = isPoseMode()
            stageView.onDressed = { refreshPreview() }
            refreshPreview()
        }
        .onDisappear { previewTask?.cancel(); stageView.onDressed = nil }
        .onChange(of: config) { _ in
            statusMessage = ""
            refreshPreview()
        }
    }

    private func moodTitle(_ m: FaceMood) -> String {
        switch m {
        case .neutral: return "自然"
        case .smile: return "微笑"
        case .angry: return "生气"
        case .shy: return "害羞"
        case .pout: return "嘟嘴"
        case .confident: return "自信"
        case .focused: return "专注"
        case .delighted: return "欢呼"
        }
    }

    private func refreshPreview() {
        previewTask?.cancel()
        previewTask = Task { @MainActor in
            do { try await Task.sleep(nanoseconds:40_000_000) } catch { return }
            let snap = config, size = config.aspect.previewSize
            guard let job = PostcardRenderer.submit(from:stageView,size:size,config:snap) else {
                statusMessage = "无法生成预览"
                return
            }
            do {
                let image = try await Task.detached(priority:.userInitiated) { try job.finish(config:snap) }.value
                guard !Task.isCancelled else { return }
                previewImage = NSImage(cgImage:image,size:size)
            } catch {
                guard !Task.isCancelled else { return }
                statusMessage = error.localizedDescription
                previewImage = nil
            }
        }
    }

    private func chooseCustomBackground() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            config.customBackgroundURL = url
            config.background = .custom
            refreshPreview()
        }
    }

    private func export4KPostcard() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "汐见音羽-明信片-4K-\(config.dateStamp).png"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        producePostcard(to:url)
    }

    private func producePostcard(to url: URL?) {
        exporting = true
        statusMessage = "正在生成 4K…"
        let snap = config
        Task { @MainActor in
            defer { exporting = false }
            let size = snap.aspect.pixelSize
            // Only touch the live SceneKit stage on the main actor.
            guard let job = PostcardRenderer.submit(from:stageView,size:size,config:snap) else {
                statusMessage = "无法渲染 4K，请检查 Metal 设备"
                return
            }
            do {
                let result = try await Task.detached(priority:.userInitiated) {
                    try job.finish(config:snap,to:url)
                }.value
                if let url {
                    library.recordPhotoTakenMilestone()
                    onExported(url)
                } else {
                    NSPasteboard.general.clearContents()
                    guard NSPasteboard.general.writeObjects([NSImage(cgImage:result,size:size)]) else {
                        throw PetError("无法复制到剪贴板")
                    }
                }
                if config == snap { statusMessage = url == nil ? "已复制到剪贴板" : "已保存 4K 明信片" }
            } catch { if config == snap { statusMessage = error.localizedDescription } }
        }
    }
}
