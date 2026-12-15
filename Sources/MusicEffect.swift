import AppKit
import SceneKit
import simd

/// Subtle, audio-reactive stage halo, ground ripples, and floating musical notes
/// rendered in model space around the character while dancing to music.
final class MusicEffect {
    let node = SCNNode()

    private let baseRing: SCNNode
    private let baseRingMat: SCNMaterial
    private let bars: [(node: SCNNode, mat: SCNMaterial, band: Int, angle: Float)]
    private var ripples: [Ripple] = []
    private var notes: [FloatingNote] = []
    private let noteTextures: [NSImage]

    private var lastTime: Double?
    private var lastBeatCount: Int = -1
    private var lastNoteSpawnTime: Double = -10
    private var visibility: Float = 0
    private var currentTint = SIMD3<Float>(0.52, 0.74, 1.0)
    private var nextRippleIndex = 0
    private var nextNoteIndex = 0

    private struct Ripple {
        let node: SCNNode
        let mat: SCNMaterial
        var age: Float = 10
        let duration: Float = 0.48
        var tint = SIMD3<Float>(0.6, 0.7, 1.0)
    }

    private struct FloatingNote {
        let node: SCNNode
        let mat: SCNMaterial
        var age: Float = 10
        let duration: Float = 1.45
        var origin = SIMD3<Float>.zero
        var driftX: Float = 0
        var swayPhase: Float = 0
        var baseScale: Float = 0.055
        var tint = SIMD3<Float>(0.8, 0.75, 1.0)
    }

    init() {
        node.isHidden = true
        node.renderingOrder = 2

        // 1. Ground halo ring.
        let torus = SCNTorus(ringRadius: 0.255, pipeRadius: 0.0038)
        torus.ringSegmentCount = 56
        torus.pipeSegmentCount = 8
        let ringMat = Self.additiveMaterial()
        torus.materials = [ringMat]
        baseRingMat = ringMat
        baseRing = SCNNode(geometry: torus)
        baseRing.simdPosition = SIMD3(0, 0.005, 0)
        node.addChildNode(baseRing)

        // 2. 12 minimalist radial spectrum ticks around the halo.
        let barCount = 12
        var builtBars: [(SCNNode, SCNMaterial, Int, Float)] = []
        for i in 0..<barCount {
            let angle = Float(i) * (2.0 * Float.pi / Float(barCount))
            let box = SCNBox(width: 0.011, height: 0.004, length: 0.032, chamferRadius: 0.002)
            let mat = Self.additiveMaterial()
            box.materials = [mat]
            let barNode = SCNNode(geometry: box)
            let r: Float = 0.295
            barNode.simdPosition = SIMD3(sin(angle) * r, 0.006, cos(angle) * r)
            barNode.simdOrientation = simd_quatf(angle: angle, axis: SIMD3(0, 1, 0))
            node.addChildNode(barNode)
            // Distribute bands symmetrically around the ring (0=bass, 1=mid, 2=high).
            let band = i % 3
            builtBars.append((barNode, mat, band, angle))
        }
        bars = builtBars

        // 3. Pooled ground beat ripples.
        for _ in 0..<3 {
            let rTorus = SCNTorus(ringRadius: 0.26, pipeRadius: 0.0026)
            rTorus.ringSegmentCount = 48
            rTorus.pipeSegmentCount = 6
            let mat = Self.additiveMaterial()
            rTorus.materials = [mat]
            let rNode = SCNNode(geometry: rTorus)
            rNode.simdPosition = SIMD3(0, 0.004, 0)
            rNode.isHidden = true
            node.addChildNode(rNode)
            ripples.append(Ripple(node: rNode, mat: mat))
        }

        // 4. Pooled floating musical notes (billboarded).
        noteTextures = [Self.renderNoteTexture("♪"), Self.renderNoteTexture("♫")]
        for i in 0..<6 {
            let plane = SCNPlane(width: 1, height: 1)
            let mat = Self.additiveMaterial()
            mat.diffuse.contents = noteTextures[i % noteTextures.count]
            mat.multiply.contents = NSColor.white
            plane.materials = [mat]
            let nNode = SCNNode(geometry: plane)
            let billboard = SCNBillboardConstraint()
            billboard.freeAxes = .all
            nNode.constraints = [billboard]
            nNode.isHidden = true
            nNode.renderingOrder = 6
            node.addChildNode(nNode)
            notes.append(FloatingNote(node: nNode, mat: mat))
        }
    }

    func hide() {
        visibility = 0
        lastTime = nil
        lastBeatCount = -1
        node.isHidden = true
        for i in ripples.indices {
            ripples[i].age = 10
            ripples[i].node.isHidden = true
        }
        for i in notes.indices {
            notes[i].age = 10
            notes[i].node.isHidden = true
        }
    }

    func update(at time: Double, active: Bool, music: MusicState) {
        let dt = Float(lastTime.map { max(0, min(0.1, time - $0)) } ?? (1.0 / 60.0))
        lastTime = time

        let targetVis: Float = active ? 1.0 : 0.0
        visibility += (targetVis - visibility) * min(1, dt * (active ? 7.0 : 5.0))
        if visibility < 0.005 {
            if !node.isHidden { hide() }
            return
        }
        node.isHidden = false

        // Smooth color mood by musical energy (ice-blue -> soft-violet -> cherry-pink).
        let targetTint: SIMD3<Float>
        if music.dropPulse > 0.25 {
            targetTint = SIMD3(1.0, 0.56, 0.84)
        } else {
            switch music.energy {
            case .calm: targetTint = SIMD3(0.42, 0.78, 1.0)
            case .groove: targetTint = SIMD3(0.66, 0.58, 1.0)
            case .hype: targetTint = SIMD3(1.0, 0.48, 0.76)
            }
        }
        currentTint += (targetTint - currentTint) * min(1, dt * 3.5)

        let bass = Float(min(1, max(0, music.rhythmActive ? music.bassLevel : 0.28)))
        let mid = Float(min(1, max(0, music.rhythmActive ? music.midLevel : 0.22)))
        let high = Float(min(1, max(0, music.rhythmActive ? music.highLevel : 0.18)))
        let pulse = Float(min(1, max(0, music.rhythmActive ? music.beatPulse : (0.5 - 0.5 * cos(time * 2.0 * Double.pi * 1.6)))))
        let drop = Float(min(1, max(0, music.dropPulse)))

        // 1. Update main ground halo.
        let haloScale = 0.96 + bass * 0.08 + pulse * 0.06 + drop * 0.06
        baseRing.simdScale = SIMD3(haloScale, 1, haloScale)
        let haloAlpha = CGFloat((0.26 + pulse * 0.28 + bass * 0.14) * visibility)
        baseRingMat.diffuse.contents = Self.color(currentTint, alpha: haloAlpha)

        // 2. Update 12 radial spectrum bars.
        let phase = Float(music.rhythmActive ? music.beatPhase * 2.0 * Double.pi : time * 3.5)
        for bar in bars {
            let bandVal: Float
            switch bar.band {
            case 0: bandVal = bass * 0.85 + pulse * 0.35
            case 1: bandVal = mid * 0.90 + 0.12 * (0.5 + 0.5 * sin(phase + bar.angle))
            default: bandVal = high * 0.95 + 0.10 * (0.5 + 0.5 * cos(phase * 1.5 - bar.angle))
            }
            let clamped = min(1.3, max(0.08, bandVal))
            let lenScale = 0.55 + clamped * 1.95
            let hScale = 0.8 + clamped * 1.6
            bar.node.simdScale = SIMD3(1, hScale, lenScale)
            let r: Float = 0.292 + clamped * 0.032
            bar.node.simdPosition = SIMD3(sin(bar.angle) * r, 0.006, cos(bar.angle) * r)
            let barAlpha = CGFloat(min(0.85, (0.20 + clamped * 0.45) * visibility))
            bar.mat.diffuse.contents = Self.color(currentTint, alpha: barAlpha)
        }

        // 3. Detect new strong beat to spawn ripple & occasional floating note.
        if active && music.rhythmActive {
            if lastBeatCount >= 0 && music.beatCount != lastBeatCount {
                spawnRipple(tint: currentTint)
                let minNoteGap: Double = music.energy == .hype ? 0.55 : (music.energy == .groove ? 0.95 : 1.5)
                if time - lastNoteSpawnTime >= minNoteGap && (music.energy != .calm || music.beatCount % 2 == 0) {
                    spawnNote(tint: currentTint, hype: music.energy == .hype || drop > 0.25)
                    lastNoteSpawnTime = time
                }
            }
            lastBeatCount = music.beatCount
        }

        // 4. Advance active ripples.
        for i in ripples.indices {
            guard ripples[i].age < ripples[i].duration else { continue }
            ripples[i].age += dt
            let k = ripples[i].age / ripples[i].duration
            if k >= 1 {
                ripples[i].node.isHidden = true
                continue
            }
            let easeOut = 1 - (1 - k) * (1 - k)
            let s = 1.0 + easeOut * 0.82
            ripples[i].node.simdScale = SIMD3(s, 1, s)
            let alpha = CGFloat((1 - k) * (1 - k) * 0.52 * visibility)
            ripples[i].mat.diffuse.contents = Self.color(ripples[i].tint, alpha: alpha)
        }

        // 5. Advance active floating notes.
        for i in notes.indices {
            guard notes[i].age < notes[i].duration else { continue }
            notes[i].age += dt
            let k = notes[i].age / notes[i].duration
            if k >= 1 {
                notes[i].node.isHidden = true
                continue
            }
            let rise = k * 0.34
            let sway = sin(k * Float.pi * 2.2 + notes[i].swayPhase) * 0.032
            let pos = notes[i].origin + SIMD3(notes[i].driftX * k + sway, rise, 0)
            notes[i].node.simdPosition = pos
            let popIn = min(1, k / 0.16)
            let s = notes[i].baseScale * (0.65 + 0.45 * popIn) * (1.0 - 0.18 * k)
            notes[i].node.simdScale = SIMD3(s, s, s)
            let fade = popIn * (1 - k) * (1 - k)
            let alpha = CGFloat(fade * 0.78 * visibility)
            notes[i].mat.multiply.contents = Self.color(notes[i].tint, alpha: alpha)
        }
    }

    /// Suggested rim-light tint and intensity boost synchronized to the music.
    func rimLightState(active: Bool, music: MusicState) -> (intensity: CGFloat, color: NSColor) {
        guard active && visibility > 0.01 else {
            return (410, .white)
        }
        let pulse = Float(min(1, max(0, music.rhythmActive ? music.beatPulse : 0)))
        let drop = Float(min(1, max(0, music.dropPulse)))
        let boost = (pulse * 125 + drop * 95) * visibility
        let mix = min(0.32, (0.10 + pulse * 0.14 + drop * 0.12) * visibility)
        let rgb = SIMD3<Float>(repeating: 1) * (1 - mix) + currentTint * mix
        return (CGFloat(410 + boost), Self.color(rgb, alpha: 1))
    }

    private func spawnRipple(tint: SIMD3<Float>) {
        let i = nextRippleIndex % ripples.count
        nextRippleIndex += 1
        ripples[i].age = 0
        ripples[i].tint = tint
        ripples[i].node.simdScale = SIMD3(1, 1, 1)
        ripples[i].node.isHidden = false
    }

    private func spawnNote(tint: SIMD3<Float>, hype: Bool) {
        let i = nextNoteIndex % notes.count
        nextNoteIndex += 1
        let side: Float = (nextNoteIndex % 2 == 0) ? 1 : -1
        notes[i].age = 0
        notes[i].tint = tint
        notes[i].origin = SIMD3(side * Float.random(in: 0.17...0.26), Float.random(in: 0.76...0.98), Float.random(in: 0.02...0.08))
        notes[i].driftX = side * Float.random(in: 0.03...0.08)
        notes[i].swayPhase = Float.random(in: 0...(Float.pi * 2))
        notes[i].baseScale = hype ? Float.random(in: 0.056...0.072) : Float.random(in: 0.046...0.058)
        notes[i].node.simdPosition = notes[i].origin
        notes[i].node.isHidden = false
    }

    private static func additiveMaterial() -> SCNMaterial {
        let mat = SCNMaterial()
        mat.lightingModel = .constant
        mat.isDoubleSided = true
        mat.writesToDepthBuffer = false
        mat.blendMode = .add
        return mat
    }

    private static func color(_ rgb: SIMD3<Float>, alpha: CGFloat) -> NSColor {
        NSColor(srgbRed: CGFloat(rgb.x), green: CGFloat(rgb.y), blue: CGFloat(rgb.z), alpha: max(0, min(1, alpha)))
    }

    private static func renderNoteTexture(_ symbol: String) -> NSImage {
        let size = NSSize(width: 96, height: 96)
        let image = NSImage(size: size)
        image.lockFocus()
        defer { image.unlockFocus() }
        NSColor.clear.setFill()
        NSRect(origin: .zero, size: size).fill()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.white.withAlphaComponent(0.75)
        shadow.shadowBlurRadius = 10
        shadow.shadowOffset = .zero
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 64, weight: .semibold),
            .foregroundColor: NSColor.white,
            .shadow: shadow
        ]
        let str = NSAttributedString(string: symbol, attributes: attrs)
        let bounds = str.size()
        let point = NSPoint(x: (size.width - bounds.width) * 0.5, y: (size.height - bounds.height) * 0.5)
        str.draw(at: point)
        return image
    }
}
