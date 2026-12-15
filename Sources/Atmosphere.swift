import AppKit
import SceneKit
import simd

/// Scene lighting mood for the desktop pet and photo studio.
enum LightingMode: String, Codable, CaseIterable, Identifiable {
    case auto
    case day
    case morning
    case sunset
    case nightLamp
    case studio

    var id: String { rawValue }
    var title: String {
        switch self {
        case .auto: return "跟随昼夜与外观"
        case .day: return "明亮自然光"
        case .morning: return "清晨暖光"
        case .sunset: return "黄昏暖橙"
        case .nightLamp: return "深夜柔和台灯"
        case .studio: return "摄影棚高亮"
        }
    }
}

/// Resolved three-point light parameters for SceneKit.
struct SceneLighting: Equatable {
    let ambientColor: NSColor
    let ambientIntensity: CGFloat
    let keyColor: NSColor
    let keyIntensity: CGFloat
    let keyPosition: SCNVector3
    let rimColor: NSColor
    let rimIntensity: CGFloat

    static func == (lhs: SceneLighting, rhs: SceneLighting) -> Bool {
        lhs.ambientIntensity == rhs.ambientIntensity
            && lhs.keyIntensity == rhs.keyIntensity
            && lhs.rimIntensity == rhs.rimIntensity
            && lhs.keyPosition.x == rhs.keyPosition.x
            && lhs.keyPosition.y == rhs.keyPosition.y
            && lhs.keyPosition.z == rhs.keyPosition.z
            && lhs.ambientColor == rhs.ambientColor
            && lhs.keyColor == rhs.keyColor
            && lhs.rimColor == rhs.rimColor
    }

    static func resolve(mode: LightingMode, date: Date = Date(), isDarkAppearance: Bool = false) -> SceneLighting {
        let effectiveMode: LightingMode
        if mode == .auto {
            let hour = Calendar.current.component(.hour, from: date)
            switch hour {
            case 5..<9: effectiveMode = .morning
            case 9..<17: effectiveMode = .day
            case 17..<20: effectiveMode = .sunset
            default: effectiveMode = .nightLamp
            }
        } else {
            effectiveMode = mode
        }

        let darkAmbientMul: CGFloat = isDarkAppearance ? 0.90 : 1.0
        let darkKeyMul: CGFloat = isDarkAppearance ? 0.95 : 1.0

        switch effectiveMode {
        case .auto, .day:
            return SceneLighting(
                ambientColor: NSColor(srgbRed: 0.98, green: 0.99, blue: 1.0, alpha: 1),
                ambientIntensity: 620 * darkAmbientMul,
                keyColor: NSColor(srgbRed: 1.0, green: 0.99, blue: 0.97, alpha: 1),
                keyIntensity: 670 * darkKeyMul,
                keyPosition: SCNVector3(-1.5, 2.5, 2.5),
                rimColor: NSColor(srgbRed: 0.95, green: 0.97, blue: 1.0, alpha: 1),
                rimIntensity: 410
            )
        case .morning:
            return SceneLighting(
                ambientColor: NSColor(srgbRed: 1.0, green: 0.95, blue: 0.89, alpha: 1),
                ambientIntensity: 590 * darkAmbientMul,
                keyColor: NSColor(srgbRed: 1.0, green: 0.91, blue: 0.78, alpha: 1),
                keyIntensity: 710 * darkKeyMul,
                keyPosition: SCNVector3(-2.2, 2.0, 2.2),
                rimColor: NSColor(srgbRed: 0.88, green: 0.94, blue: 1.0, alpha: 1),
                rimIntensity: 390
            )
        case .sunset:
            return SceneLighting(
                ambientColor: NSColor(srgbRed: 0.98, green: 0.89, blue: 0.84, alpha: 1),
                ambientIntensity: 540 * darkAmbientMul,
                keyColor: NSColor(srgbRed: 1.0, green: 0.78, blue: 0.60, alpha: 1),
                keyIntensity: 730 * darkKeyMul,
                keyPosition: SCNVector3(2.1, 1.8, 2.2),
                rimColor: NSColor(srgbRed: 0.80, green: 0.76, blue: 1.0, alpha: 1),
                rimIntensity: 460
            )
        case .nightLamp:
            return SceneLighting(
                ambientColor: NSColor(srgbRed: 0.78, green: 0.83, blue: 0.95, alpha: 1),
                ambientIntensity: 470 * darkAmbientMul,
                keyColor: NSColor(srgbRed: 1.0, green: 0.86, blue: 0.68, alpha: 1),
                keyIntensity: 680 * darkKeyMul,
                keyPosition: SCNVector3(-1.2, 2.1, 2.4),
                rimColor: NSColor(srgbRed: 0.64, green: 0.78, blue: 1.0, alpha: 1),
                rimIntensity: 480
            )
        case .studio:
            return SceneLighting(
                ambientColor: NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 1),
                ambientIntensity: 700,
                keyColor: NSColor(srgbRed: 1.0, green: 0.99, blue: 0.98, alpha: 1),
                keyIntensity: 760,
                keyPosition: SCNVector3(-1.3, 2.6, 2.8),
                rimColor: NSColor(srgbRed: 0.96, green: 0.98, blue: 1.0, alpha: 1),
                rimIntensity: 520
            )
        }
    }

    static var currentAppearanceIsDark: Bool {
        NSApp?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }
}

/// Soft procedural contact shadow under the character's feet that tracks ground height and foot midpoint.
final class FootShadow {
    let node: SCNNode
    private let plane: SCNPlane
    private static let texture: CGImage? = makeShadowTexture(size: 256)

    init() {
        plane = SCNPlane(width: 0.54, height: 0.42)
        let mat = SCNMaterial()
        mat.lightingModel = .constant
        mat.diffuse.contents = Self.texture ?? NSColor(white: 0, alpha: 0.25)
        mat.isDoubleSided = false
        mat.writesToDepthBuffer = false
        mat.readsFromDepthBuffer = true
        plane.materials = [mat]

        node = SCNNode(geometry: plane)
        node.name = "footShadow"
        node.eulerAngles = SCNVector3(-Float.pi / 2, 0, 0)
        node.position = SCNVector3(0, 0.002, 0)
        node.renderingOrder = -10
    }

    func update(visible: Bool, leftFoot: SIMD3<Float>?, rightFoot: SIMD3<Float>?, seated: Bool = false) {
        guard visible else {
            node.isHidden = true
            return
        }
        node.isHidden = false
        var cx: Float = 0
        var cz: Float = 0
        var footLift: Float = 0
        var spread: Float = 0.22

        if let l = leftFoot, let r = rightFoot {
            cx = (l.x + r.x) * 0.5
            cz = (l.z + r.z) * 0.5
            let lowestY = min(l.y, r.y)
            // Standing ankle/foot bone is around ~0.07m above y=0.
            footLift = max(0, lowestY - 0.09)
            spread = simd_length(SIMD2(l.x - r.x, l.z - r.z))
        }

        let liftFade = footLift >= 0.45 ? 0 : max(0, 1.0 - footLift * 2.2)
        if liftFade <= 0.01 {
            node.isHidden = true
            return
        }
        let seatScale: Float = seated ? 1.18 : 1.0
        let widthScale = max(0.82, min(1.45, (0.9 + spread * 0.85) * seatScale)) * (1.0 - footLift * 0.35)
        let depthScale = max(0.75, min(1.35, 0.95 * seatScale)) * (1.0 - footLift * 0.35)

        node.simdPosition = SIMD3(cx, 0.002, cz)
        node.simdScale = SIMD3(max(0.4, widthScale), max(0.4, depthScale), 1)
        node.opacity = CGFloat(0.72 * liftFade)
    }

    private static func makeShadowTexture(size: Int) -> CGImage? {
        guard let ctx = CGContext(
            data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        let center = CGPoint(x: CGFloat(size) * 0.5, y: CGFloat(size) * 0.5)
        let radius = CGFloat(size) * 0.48
        let colors: [CGColor] = [
            CGColor(srgbRed: 0.04, green: 0.05, blue: 0.09, alpha: 0.46),
            CGColor(srgbRed: 0.04, green: 0.05, blue: 0.09, alpha: 0.24),
            CGColor(srgbRed: 0.04, green: 0.05, blue: 0.09, alpha: 0.06),
            CGColor(srgbRed: 0.04, green: 0.05, blue: 0.09, alpha: 0.0)
        ]
        let locations: [CGFloat] = [0.0, 0.42, 0.76, 1.0]
        guard let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: locations) else {
            return nil
        }
        ctx.drawRadialGradient(grad, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
        return ctx.makeImage()
    }
}

/// Periodically reminds the user to rest during late-night hours (23:00–04:00) with a yawn.
struct LateNightCoach {
    static let interval: Double = 35 * 60
    static let initialDelay: Double = 120
    private var lastTriggered: Double?
    private var firstLateSeen: Double?

    static let lines = [
        "唔……好晚啦，早点去休息吧。",
        "已经深夜了哦，明天再接着做也不迟。",
        "打了个大哈欠……你也该去睡觉啦。",
        "夜深啦，别太勉强自己，记得早点睡。"
    ]

    static func isLateNight(_ date: Date = Date()) -> Bool {
        let hour = Calendar.current.component(.hour, from: date)
        return hour >= 23 || hour < 4
    }

    mutating func check(now: Double, date: Date = Date(), enabled: Bool) -> String? {
        guard enabled, Self.isLateNight(date) else {
            firstLateSeen = nil
            return nil
        }
        if let last = lastTriggered {
            guard now - last >= Self.interval else { return nil }
            lastTriggered = now
            return Self.lines.randomElement()
        }
        if let first = firstLateSeen {
            guard now - first >= Self.initialDelay else { return nil }
            lastTriggered = now
            return Self.lines.randomElement()
        }
        firstLateSeen = now
        return nil
    }
}
