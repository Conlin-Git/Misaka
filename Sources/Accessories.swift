import AppKit
import SceneKit
import simd

/// Mutually exclusive attachment zones to prevent overlapping accessories from clipping into each other.
enum AccessoryZone: Equatable {
    case eyes
    case headTop
    case free
}

/// Built-in procedural 3D accessories that mount onto the character's Head bone.
enum BuiltinAccessory: String, CaseIterable, Identifiable {
    case musicHeadphones = "builtin-headphones"
    case starHairclip = "builtin-star-hairclip"
    case coolSunglasses = "builtin-sunglasses"
    case miniCrown = "builtin-mini-crown"
    case catEars = "builtin-cat-ears"
    case beretHat = "builtin-beret"
    case roundGlasses = "builtin-round-glasses"
    case bowRibbon = "builtin-bow-ribbon"
    case haloRing = "builtin-halo"
    case miniWitchHat = "builtin-witch-hat"

    var id: String { rawValue }
    var modelKey: String { "builtin:" + rawValue }

    var zone: AccessoryZone {
        switch self {
        case .coolSunglasses, .roundGlasses:
            return .eyes
        case .musicHeadphones, .catEars, .beretHat, .miniCrown, .miniWitchHat:
            return .headTop
        case .starHairclip, .bowRibbon, .haloRing:
            return .free
        }
    }

    /// True when two built-in accessory IDs occupy the same mutually exclusive zone and cannot be stacked.
    static func conflicts(_ a: String, _ b: String) -> Bool {
        guard a != b, let lhs = BuiltinAccessory(rawValue: a), let rhs = BuiltinAccessory(rawValue: b) else {
            return false
        }
        return lhs.zone != .free && lhs.zone == rhs.zone
    }

    var title: String {
        switch self {
        case .musicHeadphones: return "律动头戴耳机"
        case .starHairclip: return "星光小发卡"
        case .coolSunglasses: return "学院风圆框眼镜"
        case .miniCrown: return "音羽小皇冠"
        case .catEars: return "猫耳发箍"
        case .beretHat: return "画家贝雷帽"
        case .roundGlasses: return "文艺圆框眼镜"
        case .bowRibbon: return "学院蝴蝶结"
        case .haloRing: return "天使光环"
        case .miniWitchHat: return "迷你魔女帽"
        }
    }

    var summary: String {
        switch self {
        case .musicHeadphones: return "内置饰品 · 头部 · 听歌可自动佩戴"
        case .starHairclip: return "内置饰品 · 头部"
        case .coolSunglasses: return "内置饰品 · 栗色圆框 · 浅棕透光镜片"
        case .miniCrown: return "内置饰品 · 头部"
        case .catEars: return "内置饰品 · 头部"
        case .beretHat: return "内置饰品 · 头部"
        case .roundGlasses: return "内置饰品 · 头部 · 晴天可自动佩戴"
        case .bowRibbon: return "内置饰品 · 头部"
        case .haloRing: return "内置饰品 · 头顶悬浮"
        case .miniWitchHat: return "内置饰品 · 头部"
        }
    }

    static func from(modelKey: String?) -> BuiltinAccessory? {
        guard let modelKey, modelKey.hasPrefix("builtin:") else { return nil }
        return BuiltinAccessory(rawValue: String(modelKey.dropFirst("builtin:".count)))
    }

    func makeWardrobeItem() -> WardrobeItem {
        let spec = WardrobeItem.Spec(
            name: title,
            slot: .accessory,
            model: modelKey,
            bone: "Head",
            position: [0, 0, 0],
            rotation: [0, 0, 0],
            scale: 1.0
        )
        return WardrobeItem(id: rawValue, folder: URL(fileURLWithPath: "/builtin/" + rawValue), spec: spec)
    }

    /// Builds a fresh SCNNode in character-metre coordinates relative to `mixamorig:Head`.
    func makeNode() -> SCNNode {
        switch self {
        case .musicHeadphones: return Self.buildHeadphones()
        case .starHairclip: return Self.buildStarHairclip()
        case .coolSunglasses: return Self.buildAcademyGlasses()
        case .miniCrown: return Self.buildMiniCrown()
        case .catEars: return Self.buildCatEars()
        case .beretHat: return Self.buildBeretHat()
        case .roundGlasses: return Self.buildRoundGlasses()
        case .bowRibbon: return Self.buildBowRibbon()
        case .haloRing: return Self.buildHaloRing()
        case .miniWitchHat: return Self.buildMiniWitchHat()
        }
    }

    // MARK: - Procedural Geometry Builders

    private static func metalMaterial(_ color: NSColor, metalness: CGFloat = 0.72, roughness: CGFloat = 0.25, emission: NSColor? = nil) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = color
        m.metalness.contents = metalness
        m.roughness.contents = roughness
        if let emission { m.emission.contents = emission }
        return m
    }

    private static func buildHeadphones() -> SCNNode {
        let root = SCNNode()
        root.name = "builtin-headphones"

        let shellMat = metalMaterial(NSColor(srgbRed: 0.96, green: 0.97, blue: 0.99, alpha: 1), metalness: 0.28, roughness: 0.22)
        let padMat = metalMaterial(NSColor(srgbRed: 0.16, green: 0.18, blue: 0.23, alpha: 1), metalness: 0.05, roughness: 0.78)
        let accentMat = metalMaterial(
            NSColor(srgbRed: 0.35, green: 0.85, blue: 1.0, alpha: 1),
            metalness: 0.4, roughness: 0.2,
            emission: NSColor(srgbRed: 0.20, green: 0.72, blue: 1.0, alpha: 0.85)
        )
        let metalBand = metalMaterial(NSColor(srgbRed: 0.80, green: 0.84, blue: 0.90, alpha: 1), metalness: 0.85, roughness: 0.20)

        // Elliptical headband arch fitted around the measured outer hair envelope
        // (hair crown Y = 0.182m, side hair X = [-0.091, +0.081]m in Head space).
        let centerX: Float = -0.004
        let centerY: Float = 0.072
        let archZ: Float = 0.006
        let rx: Float = 0.104
        let ry: Float = 0.123 // Crown center at Y = 0.195m (inner pad ~0.188m, cleanly above 0.182m hair top)
        let segments = 28

        func archPoint(_ angle: Float) -> SIMD3<Float> {
            SIMD3(centerX + cos(angle) * rx, centerY + sin(angle) * ry, archZ)
        }

        for i in 0..<segments {
            let t0 = Float(i) / Float(segments)
            let t1 = Float(i + 1) / Float(segments)
            let a0 = Float.pi * (0.02 + 0.96 * t0)
            let a1 = Float.pi * (0.02 + 0.96 * t1)
            let p0 = archPoint(a0)
            let p1 = archPoint(a1)
            let mid = (p0 + p1) * 0.5
            let tangent = p1 - p0
            let segLen = CGFloat(simd_length(tangent) * 1.15)
            let slopeAngle = atan2(tangent.y, tangent.x)

            let isPaddedTop = (i >= 5 && i < segments - 5)
            let box = SCNBox(width: segLen, height: isPaddedTop ? 0.011 : 0.007, length: isPaddedTop ? 0.024 : 0.016, chamferRadius: 0.003)
            box.materials = [isPaddedTop ? shellMat : metalBand]
            let n = SCNNode(geometry: box)
            n.simdPosition = mid
            n.simdEulerAngles = SIMD3(0, 0, slopeAngle)
            root.addChildNode(n)

            // Soft inner cushion along the top arc
            if i >= 7 && i < segments - 7 {
                let inward = simd_normalize(SIMD3<Float>(centerX - mid.x, centerY - mid.y, 0))
                let cushion = SCNBox(width: segLen, height: 0.005, length: 0.018, chamferRadius: 0.002)
                cushion.materials = [padMat]
                let cn = SCNNode(geometry: cushion)
                cn.simdPosition = mid + inward * 0.0055
                cn.simdEulerAngles = SIMD3(0, 0, slopeAngle)
                root.addChildNode(cn)
            }
        }

        // Left & right ear cups connected to the ends of the headband.
        for side: Float in [-1, 1] {
            let cupGroup = SCNNode()
            cupGroup.simdPosition = SIMD3(centerX + side * 0.100, centerY - 0.004, archZ + 0.002)
            cupGroup.simdEulerAngles = SIMD3(0, 0, side * 0.06)

            // Outer housing
            let cup = SCNCylinder(radius: 0.032, height: 0.018)
            cup.materials = [shellMat]
            let cupNode = SCNNode(geometry: cup)
            cupNode.simdEulerAngles = SIMD3(0, 0, Float.pi / 2)
            cupGroup.addChildNode(cupNode)

            // Soft ear cushion facing inward toward the ear
            let pad = SCNTorus(ringRadius: 0.026, pipeRadius: 0.009)
            pad.materials = [padMat]
            let padNode = SCNNode(geometry: pad)
            padNode.simdEulerAngles = SIMD3(0, 0, Float.pi / 2)
            padNode.simdPosition = SIMD3(-side * 0.009, 0, 0)
            cupGroup.addChildNode(padNode)

            // Glowing cyan accent ring on outer shell
            let ring = SCNTorus(ringRadius: 0.021, pipeRadius: 0.0022)
            ring.materials = [accentMat]
            let ringNode = SCNNode(geometry: ring)
            ringNode.simdEulerAngles = SIMD3(0, 0, Float.pi / 2)
            ringNode.simdPosition = SIMD3(side * 0.0095, 0, 0)
            cupGroup.addChildNode(ringNode)

            root.addChildNode(cupGroup)
        }
        return root
    }

    private static func buildStarHairclip() -> SCNNode {
        let root = SCNNode()
        root.name = "builtin-star-hairclip"

        let goldMat = metalMaterial(
            NSColor(srgbRed: 1.0, green: 0.84, blue: 0.30, alpha: 1),
            metalness: 0.78, roughness: 0.20,
            emission: NSColor(srgbRed: 0.25, green: 0.18, blue: 0.02, alpha: 0.35)
        )
        let pearlMat = metalMaterial(NSColor(srgbRed: 1.0, green: 0.98, blue: 0.95, alpha: 1), metalness: 0.15, roughness: 0.15)

        let clip = SCNNode()
        clip.simdPosition = SIMD3(0.068, 0.112, 0.062)
        clip.simdEulerAngles = SIMD3(-0.22, 0.58, -0.32)

        // Base hairpin bar
        let bar = SCNBox(width: 0.036, height: 0.0045, length: 0.004, chamferRadius: 0.0015)
        bar.materials = [goldMat]
        clip.addChildNode(SCNNode(geometry: bar))

        // Five-pointed star built from 5 tapered rays
        let star = SCNNode()
        star.simdPosition = SIMD3(0.008, 0.002, 0.003)
        for i in 0..<5 {
            let angle = Float(i) * (2 * Float.pi / 5) + Float.pi / 2
            let ray = SCNPyramid(width: 0.0085, height: 0.015, length: 0.005)
            ray.materials = [goldMat]
            let n = SCNNode(geometry: ray)
            n.simdEulerAngles = SIMD3(0, 0, angle - Float.pi / 2)
            n.simdPosition = SIMD3(cos(angle) * 0.003, sin(angle) * 0.003, 0)
            star.addChildNode(n)
        }
        let centerGem = SCNSphere(radius: 0.0042)
        centerGem.materials = [pearlMat]
        let gemNode = SCNNode(geometry: centerGem)
        gemNode.simdPosition = SIMD3(0, 0, 0.0025)
        star.addChildNode(gemNode)

        clip.addChildNode(star)
        root.addChildNode(clip)
        return root
    }

    // Keep the original wardrobe key and milestone for existing outfits.
    private static func buildAcademyGlasses() -> SCNNode {
        let root = SCNNode()
        root.name = Self.coolSunglasses.rawValue
        let chestnut = metalMaterial(NSColor(srgbRed: 0.34, green: 0.16, blue: 0.10, alpha: 1),
                                     metalness: 0.12, roughness: 0.31)
        let brass = metalMaterial(NSColor(srgbRed: 0.92, green: 0.69, blue: 0.36, alpha: 1),
                                  metalness: 0.62, roughness: 0.28)

        // A single circular sheet avoids stacking the two faces of a closed lens.
        // Keep the tint above PaintedFace's eyelids (order 1) and behind opaque hair.
        let tea = SCNMaterial()
        tea.lightingModel = .constant
        tea.diffuse.contents = NSColor(srgbRed: 0.49, green: 0.24, blue: 0.09, alpha: 1)
        tea.transparency = 0.28
        tea.shaderModifiers = [.surface: """
            #pragma body
            float2 uv = _surface.diffuseTexcoord;
            // Soft reflection near the upper edge, leaving the pupil unobstructed.
            float glint = 1.0 - smoothstep(0.0, 0.05, abs(length(uv - 0.5) - 0.415));
            glint *= 1.0 - smoothstep(0.06, 0.24, length(uv - float2(0.24, 0.18)));
            float shade = 1.0 - 0.4 * smoothstep(0.15, 0.94, uv.y);
            _surface.diffuse.rgb = mix(_surface.diffuse.rgb, float3(1.0, 0.9, 0.75), glint * 0.55);
            _surface.diffuse *= shade;
            """]
        tea.isDoubleSided = true
        tea.writesToDepthBuffer = false

        // Head-space iris centres are about 57 mm apart and 55 mm above the joint.
        for side: Float in [-1, 1] {
            let frame = SCNNode()
            frame.simdPosition = SIMD3(side * 0.029, 0.0565, 0.078)
            frame.simdEulerAngles = SIMD3(0.17, side * 0.16, 0)
            root.addChildNode(frame)

            let rim = SCNTorus(ringRadius: 0.023, pipeRadius: 0.0015)
            rim.ringSegmentCount = 64
            rim.pipeSegmentCount = 10
            rim.materials = [chestnut]
            let edge = SCNNode(geometry: rim)
            edge.simdEulerAngles.x = .pi / 2
            frame.addChildNode(edge)

            let lens = SCNPlane(width: 0.044, height: 0.044)
            lens.cornerRadius = 0.022
            lens.cornerSegmentCount = 16
            lens.materials = [tea]
            let pane = SCNNode(geometry: lens)
            pane.name = "tea-lens"
            pane.renderingOrder = 2
            frame.addChildNode(pane)

            let hinge = SCNBox(width: 0.007, height: 0.0037, length: 0.0032, chamferRadius: 0.0013)
            hinge.chamferSegmentCount = 2
            hinge.materials = [brass]
            let fitting = SCNNode(geometry: hinge)
            fitting.simdPosition = SIMD3(side * 0.0255, 0.005, 0)
            frame.addChildNode(fitting)

            // Splay towards the ears instead of converging behind the eyes.
            let arm = SCNBox(width: 0.0026, height: 0.0034, length: 0.093, chamferRadius: 0.0012)
            arm.chamferSegmentCount = 2
            arm.materials = [chestnut]
            let temple = SCNNode(geometry: arm)
            temple.simdPosition = SIMD3(side * 0.063, 0.0645, 0.028)
            temple.simdEulerAngles = SIMD3(0.07, -side * 0.14, 0)
            root.addChildNode(temple)
        }

        // Draw the saddle in mm to keep the Bezier contour above SceneKit's
        // tessellation tolerance, then convert it to the rest of the frame's units.
        let path = NSBezierPath()
        path.move(to: NSPoint(x: -7, y: 3))
        path.curve(to: NSPoint(x: 7, y: 3), controlPoint1: NSPoint(x: -4, y: 7), controlPoint2: NSPoint(x: 4, y: 7))
        path.line(to: NSPoint(x: 7, y: 5.5))
        path.curve(to: NSPoint(x: -7, y: 5.5), controlPoint1: NSPoint(x: 4, y: 9.5), controlPoint2: NSPoint(x: -4, y: 9.5))
        path.close()
        path.flatness = 0.04
        let bridge = SCNShape(path: path, extrusionDepth: 2)
        bridge.chamferRadius = 0.45
        let bevel = NSBezierPath()
        bevel.move(to: NSPoint(x: 0, y: 1))
        bevel.line(to: NSPoint(x: 1, y: 0))
        bridge.chamferProfile = bevel
        bridge.materials = [brass]
        let saddle = SCNNode(geometry: bridge)
        saddle.simdScale = SIMD3(repeating: 0.001)
        saddle.simdPosition = SIMD3(0, 0.0565, 0.0823)
        root.addChildNode(saddle)
        return root
    }

    private static func buildMiniCrown() -> SCNNode {
        let root = SCNNode()
        root.name = "builtin-mini-crown"

        let goldMat = metalMaterial(NSColor(srgbRed: 1.0, green: 0.83, blue: 0.34, alpha: 1), metalness: 0.88, roughness: 0.18)
        let gemMat = metalMaterial(
            NSColor(srgbRed: 0.45, green: 0.84, blue: 1.0, alpha: 1),
            metalness: 0.2, roughness: 0.08,
            emission: NSColor(srgbRed: 0.25, green: 0.65, blue: 1.0, alpha: 0.5)
        )

        let crown = SCNNode()
        crown.simdPosition = SIMD3(-0.022, 0.184, 0.015)
        crown.simdEulerAngles = SIMD3(0.08, 0, 0.18)

        let band = SCNTorus(ringRadius: 0.026, pipeRadius: 0.004)
        band.materials = [goldMat]
        crown.addChildNode(SCNNode(geometry: band))

        let spikes = 6
        for i in 0..<spikes {
            let angle = Float(i) * (2 * Float.pi / Float(spikes))
            let spike = SCNCone(topRadius: 0.0015, bottomRadius: 0.0065, height: 0.022)
            spike.materials = [goldMat]
            let n = SCNNode(geometry: spike)
            n.simdPosition = SIMD3(cos(angle) * 0.024, 0.012, sin(angle) * 0.024)
            crown.addChildNode(n)

            let orb = SCNSphere(radius: 0.0032)
            orb.materials = [i % 2 == 0 ? gemMat : goldMat]
            let o = SCNNode(geometry: orb)
            o.simdPosition = SIMD3(cos(angle) * 0.024, 0.024, sin(angle) * 0.024)
            crown.addChildNode(o)
        }

        root.addChildNode(crown)
        return root
    }

    private static func buildCatEars() -> SCNNode {
        let root = SCNNode()
        root.name = "builtin-cat-ears"

        let bandMat = metalMaterial(NSColor(srgbRed: 0.14, green: 0.14, blue: 0.17, alpha: 1), metalness: 0.15, roughness: 0.55)
        let furMat = metalMaterial(NSColor(srgbRed: 0.20, green: 0.17, blue: 0.19, alpha: 1), metalness: 0.04, roughness: 0.85)
        let innerMat = metalMaterial(NSColor(srgbRed: 0.98, green: 0.72, blue: 0.78, alpha: 1), metalness: 0.02, roughness: 0.72)

        // Slim headband arch hugging the outer hair envelope
        let centerX: Float = -0.004, centerY: Float = 0.072, archZ: Float = 0.012
        let rx: Float = 0.098, ry: Float = 0.118
        let segments = 22
        for i in 0..<segments {
            let a0 = Float.pi * (0.12 + 0.76 * Float(i) / Float(segments))
            let a1 = Float.pi * (0.12 + 0.76 * Float(i + 1) / Float(segments))
            let p0 = SIMD3<Float>(centerX + cos(a0) * rx, centerY + sin(a0) * ry, archZ)
            let p1 = SIMD3<Float>(centerX + cos(a1) * rx, centerY + sin(a1) * ry, archZ)
            let t = p1 - p0
            let box = SCNBox(width: CGFloat(simd_length(t) * 1.15), height: 0.006, length: 0.011, chamferRadius: 0.002)
            box.materials = [bandMat]
            let n = SCNNode(geometry: box)
            n.simdPosition = (p0 + p1) * 0.5
            n.simdEulerAngles = SIMD3(0, 0, atan2(t.y, t.x))
            root.addChildNode(n)
        }

        // Twin cat ears perched on the upper left/right of the headband
        for side: Float in [-1, 1] {
            let ear = SCNNode()
            ear.simdPosition = SIMD3(centerX + side * 0.056, 0.178, archZ + 0.004)
            ear.simdEulerAngles = SIMD3(0.08, side * 0.15, -side * 0.34)

            let outer = SCNPyramid(width: 0.042, height: 0.054, length: 0.022)
            outer.materials = [furMat]
            let outerNode = SCNNode(geometry: outer)
            ear.addChildNode(outerNode)

            let inner = SCNPyramid(width: 0.026, height: 0.036, length: 0.008)
            inner.materials = [innerMat]
            let innerNode = SCNNode(geometry: inner)
            innerNode.simdPosition = SIMD3(0, 0.004, 0.009)
            ear.addChildNode(innerNode)

            root.addChildNode(ear)
        }
        return root
    }

    private static func buildBeretHat() -> SCNNode {
        let root = SCNNode()
        root.name = "builtin-beret"

        let woolMat = metalMaterial(NSColor(srgbRed: 0.58, green: 0.16, blue: 0.22, alpha: 1), metalness: 0.02, roughness: 0.88)
        let trimMat = metalMaterial(NSColor(srgbRed: 0.36, green: 0.10, blue: 0.14, alpha: 1), metalness: 0.04, roughness: 0.82)

        let hat = SCNNode()
        hat.simdPosition = SIMD3(-0.020, 0.186, -0.004)
        hat.simdEulerAngles = SIMD3(-0.14, 0, 0.26)

        // Soft flattened dome
        let dome = SCNSphere(radius: 0.088)
        dome.materials = [woolMat]
        let domeNode = SCNNode(geometry: dome)
        domeNode.simdScale = SIMD3(1.18, 0.42, 1.12)
        hat.addChildNode(domeNode)

        // Snug rim band underneath
        let band = SCNTorus(ringRadius: 0.072, pipeRadius: 0.009)
        band.materials = [trimMat]
        let bandNode = SCNNode(geometry: band)
        bandNode.simdPosition = SIMD3(0, -0.020, 0)
        hat.addChildNode(bandNode)

        // Iconic little beret stem on top
        let stem = SCNCylinder(radius: 0.004, height: 0.018)
        stem.materials = [trimMat]
        let stemNode = SCNNode(geometry: stem)
        stemNode.simdPosition = SIMD3(0, 0.040, 0)
        stemNode.simdEulerAngles = SIMD3(0.15, 0, -0.18)
        hat.addChildNode(stemNode)

        root.addChildNode(hat)
        return root
    }

    private static func buildRoundGlasses() -> SCNNode {
        let root = SCNNode()
        root.name = "builtin-round-glasses"

        let goldMat = metalMaterial(NSColor(srgbRed: 0.90, green: 0.76, blue: 0.42, alpha: 1), metalness: 0.88, roughness: 0.18)
        let glassMat = SCNMaterial()
        glassMat.lightingModel = .physicallyBased
        glassMat.diffuse.contents = NSColor(srgbRed: 0.86, green: 0.94, blue: 1.0, alpha: 0.18)
        glassMat.metalness.contents = 0.2
        glassMat.roughness.contents = 0.04
        glassMat.transparency = 0.22

        let glasses = SCNNode()
        glasses.simdPosition = SIMD3(0, 0.062, 0.084)

        for side: Float in [-1, 1] {
            let rim = SCNTorus(ringRadius: 0.021, pipeRadius: 0.0018)
            rim.materials = [goldMat]
            let rimNode = SCNNode(geometry: rim)
            rimNode.simdEulerAngles = SIMD3(Float.pi / 2, 0, 0)
            rimNode.simdPosition = SIMD3(side * 0.029, 0, 0)
            glasses.addChildNode(rimNode)

            let lens = SCNCylinder(radius: 0.020, height: 0.001)
            lens.materials = [glassMat]
            let lensNode = SCNNode(geometry: lens)
            lensNode.simdEulerAngles = SIMD3(Float.pi / 2, 0, 0)
            lensNode.simdPosition = SIMD3(side * 0.029, 0, 0)
            glasses.addChildNode(lensNode)

            let arm = SCNBox(width: 0.0022, height: 0.0028, length: 0.072, chamferRadius: 0.0008)
            arm.materials = [goldMat]
            let armNode = SCNNode(geometry: arm)
            armNode.simdPosition = SIMD3(side * 0.052, 0.003, -0.036)
            armNode.simdEulerAngles = SIMD3(0, side * 0.14, 0)
            glasses.addChildNode(armNode)
        }

        let bridge = SCNCylinder(radius: 0.0016, height: 0.018)
        bridge.materials = [goldMat]
        let bridgeNode = SCNNode(geometry: bridge)
        bridgeNode.simdEulerAngles = SIMD3(0, 0, Float.pi / 2)
        bridgeNode.simdPosition = SIMD3(0, 0.004, 0)
        glasses.addChildNode(bridgeNode)

        root.addChildNode(glasses)
        return root
    }

    private static func buildBowRibbon() -> SCNNode {
        let root = SCNNode()
        root.name = "builtin-bow-ribbon"

        let ribbonMat = metalMaterial(NSColor(srgbRed: 0.86, green: 0.22, blue: 0.30, alpha: 1), metalness: 0.08, roughness: 0.42)
        let goldMat = metalMaterial(NSColor(srgbRed: 0.96, green: 0.82, blue: 0.38, alpha: 1), metalness: 0.85, roughness: 0.20)

        let bow = SCNNode()
        bow.simdPosition = SIMD3(-0.072, 0.150, 0.036)
        bow.simdEulerAngles = SIMD3(-0.10, -0.65, 0.42)

        for side: Float in [-1, 1] {
            let loop = SCNTorus(ringRadius: 0.017, pipeRadius: 0.006)
            loop.materials = [ribbonMat]
            let loopNode = SCNNode(geometry: loop)
            loopNode.simdScale = SIMD3(1.15, 0.82, 0.45)
            loopNode.simdPosition = SIMD3(side * 0.020, 0, 0)
            loopNode.simdEulerAngles = SIMD3(Float.pi / 2, 0, side * 0.18)
            bow.addChildNode(loopNode)

            let tail = SCNBox(width: 0.013, height: 0.038, length: 0.003, chamferRadius: 0.001)
            tail.materials = [ribbonMat]
            let tailNode = SCNNode(geometry: tail)
            tailNode.simdPosition = SIMD3(side * 0.011, -0.024, -0.002)
            tailNode.simdEulerAngles = SIMD3(0, 0, side * 0.26)
            bow.addChildNode(tailNode)
        }

        let knot = SCNSphere(radius: 0.0085)
        knot.materials = [goldMat]
        let knotNode = SCNNode(geometry: knot)
        knotNode.simdScale = SIMD3(1.1, 0.9, 0.7)
        bow.addChildNode(knotNode)

        root.addChildNode(bow)
        return root
    }

    private static func buildHaloRing() -> SCNNode {
        let root = SCNNode()
        root.name = "builtin-halo"

        let glowMat = metalMaterial(
            NSColor(srgbRed: 1.0, green: 0.94, blue: 0.65, alpha: 1),
            metalness: 0.3, roughness: 0.15,
            emission: NSColor(srgbRed: 1.0, green: 0.88, blue: 0.45, alpha: 1.0)
        )
        let ring = SCNTorus(ringRadius: 0.068, pipeRadius: 0.0055)
        ring.materials = [glowMat]
        let node = SCNNode(geometry: ring)
        node.simdPosition = SIMD3(0, 0.232, 0.004)
        node.simdEulerAngles = SIMD3(-0.08, 0, 0.05)
        root.addChildNode(node)
        return root
    }

    private static func buildMiniWitchHat() -> SCNNode {
        let root = SCNNode()
        root.name = "builtin-witch-hat"

        let hatMat = metalMaterial(NSColor(srgbRed: 0.15, green: 0.13, blue: 0.26, alpha: 1), metalness: 0.08, roughness: 0.72)
        let ribbonMat = metalMaterial(NSColor(srgbRed: 0.56, green: 0.24, blue: 0.78, alpha: 1), metalness: 0.15, roughness: 0.45)
        let goldMat = metalMaterial(NSColor(srgbRed: 1.0, green: 0.83, blue: 0.32, alpha: 1), metalness: 0.86, roughness: 0.18)

        let hat = SCNNode()
        hat.simdPosition = SIMD3(0.028, 0.174, 0.008)
        hat.simdEulerAngles = SIMD3(-0.08, 0, -0.26)

        // Wide circular brim
        let brim = SCNCylinder(radius: 0.072, height: 0.005)
        brim.materials = [hatMat]
        hat.addChildNode(SCNNode(geometry: brim))

        // Tall pointed cone
        let cone = SCNCone(topRadius: 0.002, bottomRadius: 0.038, height: 0.092)
        cone.materials = [hatMat]
        let coneNode = SCNNode(geometry: cone)
        coneNode.simdPosition = SIMD3(0, 0.048, 0)
        coneNode.simdEulerAngles = SIMD3(-0.06, 0, 0.12)
        hat.addChildNode(coneNode)

        // Purple ribbon band + gold buckle
        let band = SCNCylinder(radius: 0.0385, height: 0.012)
        band.materials = [ribbonMat]
        let bandNode = SCNNode(geometry: band)
        bandNode.simdPosition = SIMD3(0, 0.009, 0)
        hat.addChildNode(bandNode)

        let buckle = SCNBox(width: 0.015, height: 0.013, length: 0.005, chamferRadius: 0.0015)
        buckle.materials = [goldMat]
        let buckleNode = SCNNode(geometry: buckle)
        buckleNode.simdPosition = SIMD3(0, 0.009, 0.038)
        hat.addChildNode(buckleNode)

        root.addChildNode(hat)
        return root
    }
}

/// Persisted lightweight companionship statistics used to unlock milestones, accessories, and bonus lines.
struct CompanionStats: Codable, Equatable {
    var activeDays: [String] = []
    var totalMusicSeconds: Double = 0
    var completedTasks: Int = 0
    var totalPhotosTaken: Int = 0

    var dayCount: Int { Set(activeDays).count }
    var musicMinutes: Int { Int(totalMusicSeconds / 60) }

    mutating func recordToday(date: Date = Date()) -> Bool {
        let key = Self.dayFormatter.string(from: date)
        if activeDays.contains(key) { return false }
        activeDays.append(key)
        if activeDays.count > 4000 { activeDays.removeFirst(activeDays.count - 4000) }
        return true
    }

    mutating func addMusic(seconds: Double) {
        guard seconds > 0 else { return }
        totalMusicSeconds += seconds
    }

    mutating func recordTaskCompleted() {
        completedTasks += 1
    }

    mutating func recordPhotoTaken() {
        totalPhotosTaken += 1
    }

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
}

/// A single companionship milestone and its unlockable reward.
struct CompanionMilestone: Identifiable, Equatable {
    let id: String
    let title: String
    let detail: String
    let rewardTitle: String
    let progress: Double
    let currentText: String
    let unlocked: Bool
    let accessory: BuiltinAccessory?
    let bonusLine: String?

    static func evaluate(_ stats: CompanionStats) -> [CompanionMilestone] {
        let days = stats.dayCount
        let mins = stats.musicMinutes
        let tasks = stats.completedTasks
        let photos = stats.totalPhotosTaken
        return [
            CompanionMilestone(
                id: "first_day",
                title: "初次相遇",
                detail: "启动并陪伴第 1 天",
                rewardTitle: "解锁饰品：律动头戴耳机",
                progress: min(1, Double(max(1, days)) / 1.0),
                currentText: "\(max(1, days))/1 天",
                unlocked: true,
                accessory: .musicHeadphones,
                bonusLine: "戴上耳机，随时准备跟你一起听歌！"
            ),
            CompanionMilestone(
                id: "three_days_or_tasks",
                title: "默契搭档",
                detail: "累计陪伴 3 天，或完成 3 条待办",
                rewardTitle: "解锁饰品：星光小发卡",
                progress: min(1, max(Double(days) / 3.0, Double(tasks) / 3.0)),
                currentText: "\(days)/3 天 · \(tasks)/3 待办",
                unlocked: days >= 3 || tasks >= 3,
                accessory: .starHairclip,
                bonusLine: "这枚星光小发卡送给最棒的搭档！"
            ),
            CompanionMilestone(
                id: "music_lover",
                title: "节拍共振",
                detail: "累计音乐伴舞 30 分钟，或陪伴 7 天",
                rewardTitle: "解锁饰品：" + BuiltinAccessory.coolSunglasses.title,
                progress: min(1, max(Double(mins) / 30.0, Double(days) / 7.0)),
                currentText: "\(mins)/30 分钟 · \(days)/7 天",
                unlocked: mins >= 30 || days >= 7,
                accessory: .coolSunglasses,
                bonusLine: "戴上圆框眼镜，一起去图书馆吧。"
            ),
            CompanionMilestone(
                id: "veteran_partner",
                title: "常伴左右",
                detail: "累计陪伴 14 天，或完成 10 条待办",
                rewardTitle: "解锁饰品：音羽小皇冠",
                progress: min(1, max(Double(days) / 14.0, Double(tasks) / 10.0)),
                currentText: "\(days)/14 天 · \(tasks)/10 待办",
                unlocked: days >= 14 || tasks >= 10,
                accessory: .miniCrown,
                bonusLine: "谢谢你一直陪着我，这顶小皇冠属于我们。"
            ),
            CompanionMilestone(
                id: "postcard_keeper",
                title: "定格瞬间",
                detail: "生成第 1 张 4K 明信片",
                rewardTitle: "解锁隐藏彩蛋台词",
                progress: min(1, Double(photos) / 1.0),
                currentText: "\(photos)/1 张",
                unlocked: photos >= 1,
                accessory: nil,
                bonusLine: "刚刚那张 4K 明信片拍得真好看，以后也要常合影哦！"
            )
        ]
    }

    static func unlockedAccessories(for stats: CompanionStats, unlockAll: Bool = false) -> [BuiltinAccessory] {
        if unlockAll { return BuiltinAccessory.allCases }
        let milestoneUnlocked = evaluate(stats).compactMap { $0.unlocked ? $0.accessory : nil }
        let alwaysAvailable: [BuiltinAccessory] = [.catEars, .beretHat, .roundGlasses, .bowRibbon, .haloRing, .miniWitchHat]
        var result = milestoneUnlocked
        for a in alwaysAvailable where !result.contains(a) { result.append(a) }
        return result
    }
}
