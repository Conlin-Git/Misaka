import Foundation
import simd

/// Small joint-local rotation offsets measured against the dressed character.
/// Four rotation vectors per frame, in the order left arm, left forearm,
/// right arm, right forearm. Positions, scales and finger poses are unchanged.
final class DenimArms {
    private let joints: [Int]
    private static let tracks: [String: [Int16]] = {
        let url = BuiltinClothing.folder.appendingPathComponent("arms.bin")
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              let clips = try? PropertyListDecoder().decode([String: Data].self, from: data) else { return [:] }
        return clips.compactMapValues { bytes in
            guard !bytes.isEmpty, bytes.count % 24 == 0 else { return nil }
            return bytes.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
        }
    }()

    init(_ character: Character) {
        let names = ["LeftArm", "LeftForeArm", "RightArm", "RightForeArm"]
        joints = names.compactMap { name in
            character.info.bones.firstIndex { $0.name == "mixamorig:" + name }
        }
    }

    func fit(_ pose: inout [Transform], action: PetAction, time: Double, denim: Bool = true, tee: Bool = true) {
        if action == .sit && !denim { return }
        let key = (denim ? "jeans/" : "skirt/") + (tee ? "tee/" : "uniform/") + action.rawValue
        guard joints.count == 4, let offsets = Self.tracks[key] else { return }
        let last = offsets.count / 12 - 1
        let phase = min(Double(last), max(0, time * 30))
        let frame = Int(phase), t = Float(phase - Double(frame))
        for (slot, joint) in joints.enumerated() {
            let i = frame * 12 + slot * 3
            let j = min(frame + 1, last) * 12 + slot * 3
            func delta(_ k: Int) -> SIMD3<Float> {
                SIMD3(Float(offsets[k]), Float(offsets[k+1]), Float(offsets[k+2])) * 0.0001
            }
            let v = delta(i) * (1 - t) + delta(j) * t
            let angle = simd_length(v)
            if angle > 0.000001 {
                pose[joint].rotation *= simd_quatf(angle: angle, axis: v / angle)
            }
        }
    }
}
