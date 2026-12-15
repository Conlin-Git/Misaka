import SceneKit
import simd

/// Pose-space thigh clearance and seated drape for the pleated skirt.
/// Runs only when the Blender-authored pleated skirt is worn (e.g. cropped tee + skirt),
/// keeping the waistband locked to the hips while pushing pleats smoothly outside both
/// thighs and onto the chair seat across squats, sitting, running and dances.
final class SkirtPose {
    typealias Point = SIMD3<Float>
    let draw = SCNNode()
    private let original: SCNNode
    private let character: Character
    private let fit: GarmentFit
    private let uv: SCNGeometrySource
    private let geometry: SCNGeometry
    private let palette: [Int]
    private let inverse: [simd_float4x4]
    private let weld: [Int]
    private let pleatTriangles: [UInt32]
    private let allTriangles: [UInt32]
    private let freedom: [Float]      // 0 at waistband, 1 along lower pleats
    private let isLiner: [Bool]
    private let frontBlend: [Float]   // smooth 0 (back) -> 1 (front) so side pleats never split
    private let hips: Int
    private let leftThigh, leftKnee, rightThigh, rightKnee: Int
    private var positions, normals, sums: [Point]
    private var previous = [simd_float4x4]()
    private var lastSeated: Float = -1

    init?(_ node: SCNNode, fit: GarmentFit, character: Character) {
        guard let mesh = node.geometry, let tex = mesh.sources(for: .texcoord).first,
              let pleatPart = fit.parts.first(where: { $0.material.name == "skirt" }) else { return nil }
        let bones = character.skinBones
        let map = Dictionary(uniqueKeysWithValues: bones.enumerated().map { ($0.element.name ?? "", $0.offset) })
        guard let hips = map["mixamorig:Hips"],
              let lt = map["mixamorig:LeftUpLeg"], let lk = map["mixamorig:LeftLeg"],
              let rt = map["mixamorig:RightUpLeg"], let rk = map["mixamorig:RightLeg"] else { return nil }
        self.hips = hips
        self.leftThigh = lt; self.leftKnee = lk
        self.rightThigh = rt; self.rightKnee = rk
        self.original = node
        self.character = character
        self.fit = fit
        self.uv = tex
        self.geometry = mesh
        self.inverse = (character.bodySkin?.boneInverseBindTransforms ?? []).map { simd_float4x4($0.scnMatrix4Value) }
        guard inverse.count == bones.count else { return nil }

        var used = Set<Int>()
        for j in fit.joints { for k in 0..<4 { used.insert(Int(j[k])) } }
        guard used.allSatisfy({ bones.indices.contains($0) }) else { return nil }
        self.palette = used.sorted()

        let count = fit.positions.count
        self.positions = fit.positions
        self.normals = fit.normals
        self.sums = Array(repeating: .zero, count: count)

        var welded = Array(0..<count)
        var seen = [SIMD3<Int32>: Int]()
        for i in 0..<count {
            let key = SIMD3<Int32>((fit.positions[i] * 1e5).rounded(.toNearestOrAwayFromZero))
            welded[i] = seen[key, default: i]
            seen[key] = welded[i]
        }
        self.weld = welded
        self.pleatTriangles = pleatPart.triangles
        self.allTriangles = fit.parts.flatMap(\.triangles)

        var free = [Float](repeating: 0, count: count)
        for id in Set(pleatPart.triangles) {
            let i = Int(id)
            let v = fit.uvs[i].y
            let s = min(1, max(0, (v - 0.015) / 0.12))
            free[i] = s * s * (3 - 2 * s)
        }
        var liner = [Bool](repeating: false, count: count)
        if let linerPart = fit.parts.first(where: { $0.material.name == "skirtLiner" }) {
            for id in Set(linerPart.triangles) {
                let i = Int(id)
                liner[i] = true
                let v = fit.uvs[i].y
                let s = min(1, max(0, (v - 0.06) / 0.24))
                free[i] = s * s * (3 - 2 * s)
            }
        }
        self.freedom = free
        self.isLiner = liner
        self.frontBlend = fit.positions.map { p in
            let s = min(1, max(0, (p.z + 0.065) / 0.090))
            return s * s * (3 - 2 * s)
        }

        draw.name = "skirt-fitted"
        draw.isHidden = false
        original.isHidden = true
    }

    private func ease(_ lo: Float, _ hi: Float, _ t: Float) -> Float {
        let s = min(1, max(0, (t - lo) / (hi - lo)))
        return s * s * (3 - 2 * s)
    }

    private func pushOutsideCapsule(_ p: Point, a: Point, b: Point, rA: Float, rB: Float,
                                    preferDir: Point, weight: Float) -> Point {
        let ab = b - a
        let len2 = max(1e-8, simd_length_squared(ab))
        let rawT = simd_dot(p - a, ab) / len2
        // Softly fade out well past the hip or knee endpoints.
        guard rawT > -0.22 && rawT < 1.15 else { return p }
        let t = min(1, max(0, rawT))
        let endFade = ease(-0.22, 0.02, rawT) * (1 - ease(0.95, 1.15, rawT))
        let closest = a + ab * t
        let radius = rA + (rB - rA) * t
        let diff = p - closest
        let dist = simd_length(diff)
        guard dist < radius else { return p }
        var dir = dist > 1e-5 ? diff / dist : preferDir
        // If a vertex slipped to the far side of the thigh, bias toward preferDir.
        if simd_dot(dir, preferDir) < -0.35 && dist < radius * 0.55 {
            dir = simd_normalize(dir * 0.4 + preferDir * 0.6)
        }
        let push = (radius - dist) * weight * endFade
        return p + dir * push
    }

    func update(seated: Float) {
        let bones = character.skinBones
        var matrices = [simd_float4x4](repeating: matrix_identity_float4x4, count: bones.count)
        for i in palette {
            matrices[i] = bones[i].simdConvertTransform(matrix_identity_float4x4, to: character.root) * inverse[i]
        }
        var same = previous.count == palette.count && abs(seated - lastSeated) < 0.0005
        if same {
            for (k, i) in palette.enumerated() {
                let a = matrices[i], b = previous[k]
                let d = simd_length_squared(a.columns.0 - b.columns.0) +
                        simd_length_squared(a.columns.1 - b.columns.1) +
                        simd_length_squared(a.columns.2 - b.columns.2) +
                        simd_length_squared(a.columns.3 - b.columns.3)
                if d > 1e-10 { same = false; break }
            }
        }
        if same { return }
        previous = palette.map { matrices[$0] }
        lastSeated = seated

        // 1. Dual-Quaternion Skinning (DQS) in character root space: preserves full pleat
        // length and volume across 90-120 deg hip bends (Air_Squat, SideSit, kicks) without
        // the midpoint collapse of linear blend skinning.
        struct DualQuat {
            var real: SIMD4<Float>
            var dual: SIMD4<Float>
            init(_ m: simd_float4x4) {
                let r = simd_float3x3(
                    Point(m.columns.0.x, m.columns.0.y, m.columns.0.z),
                    Point(m.columns.1.x, m.columns.1.y, m.columns.1.z),
                    Point(m.columns.2.x, m.columns.2.y, m.columns.2.z)
                )
                let q = simd_normalize(simd_quatf(r))
                let t = Point(m.columns.3.x, m.columns.3.y, m.columns.3.z)
                let qr = q.vector // (x, y, z, w)
                // dual = 0.5 * (t_quat * q)
                let d = SIMD4<Float>(
                     0.5 * ( t.x * qr.w + t.y * qr.z - t.z * qr.y),
                     0.5 * (-t.x * qr.z + t.y * qr.w + t.z * qr.x),
                     0.5 * ( t.x * qr.y - t.y * qr.x + t.z * qr.w),
                     0.5 * (-t.x * qr.x - t.y * qr.y - t.z * qr.z)
                )
                real = qr
                dual = d
            }
        }
        var dqs = [DualQuat](repeating: DualQuat(matrix_identity_float4x4), count: bones.count)
        for i in palette { dqs[i] = DualQuat(matrices[i]) }

        let count = fit.positions.count
        for i in 0..<count {
            let p = fit.positions[i]
            let j = fit.joints[i], w = fit.weights[i]
            var br = SIMD4<Float>.zero
            var bd = SIMD4<Float>.zero
            var ref = SIMD4<Float>.zero
            var hasRef = false
            for k in 0..<4 where w[k] > 0 {
                let dq = dqs[Int(j[k])]
                var s = w[k]
                if !hasRef {
                    ref = dq.real; hasRef = true
                } else if simd_dot(dq.real, ref) < 0 {
                    s = -s
                }
                br += dq.real * s
                bd += dq.dual * s
            }
            let invLen = 1.0 / max(1e-8, simd_length(br))
            br *= invLen; bd *= invLen
            let qv = Point(br.x, br.y, br.z), qw = br.w
            let dv = Point(bd.x, bd.y, bd.z), dw = bd.w
            // Rotate p by br
            let t1 = 2.0 * simd_cross(qv, p)
            let rotated = p + qw * t1 + simd_cross(qv, t1)
            // Extract translation: 2 * (bd * conj(br))
            let trans = 2.0 * (qw * dv - dw * qv + simd_cross(qv, dv))
            positions[i] = rotated + trans
        }

        // 2. Thigh capsules & pelvis frame in character root space.
        // LeftUpLeg / RightUpLeg sit at y=700 mm (near the waistband), while the actual
        // thigh skin begins ~15% down the femur (y=652 mm). Starting the capsule at t=0.15
        // preserves the crisp standing A-line silhouette with zero upper-hip bulge.
        func jointPos(_ idx: Int) -> Point {
            bones[idx].simdConvertPosition(.zero, to: character.root)
        }
        func boneDir(_ idx: Int, _ v: Point) -> Point {
            let m = matrices[idx]
            let r = m * SIMD4<Float>(v, 0)
            return simd_normalize(Point(r.x, r.y, r.z))
        }
        let pelvis = jointPos(hips)
        let hipL = jointPos(leftThigh), kneeL = jointPos(leftKnee)
        let hipR = jointPos(rightThigh), kneeR = jointPos(rightKnee)
        let up = simd_normalize(bones[hips].simdConvertVector(Point(0, 1, 0), to: character.root))
        let fwd = simd_normalize(bones[hips].simdConvertVector(Point(0, 0, 1), to: character.root))
        let frontL = boneDir(leftThigh, Point(0, 0, 1))
        let frontR = boneDir(rightThigh, Point(0, 0, 1))
        let seatFloor = seated > 0.01 ? (character.seatHeight ?? (pelvis.y - 0.085)) + 0.006 : -Float.greatestFiniteMagnitude

        // Measure how much each thigh is raised forward/outward from standing (-up).
        let dirL = simd_normalize(kneeL - hipL)
        let dirR = simd_normalize(kneeR - hipR)
        let flexL = ease(0.02, 0.42, max(0, 1 + simd_dot(dirL, up)))
        let flexR = ease(0.02, 0.42, max(0, 1 + simd_dot(dirR, up)))
        // Compute each thigh's upward/top normal perpendicular to the femur axis,
        // independent of thigh roll (crucial when legs cross in SideSit).
        let axisL = simd_normalize(kneeL - hipL)
        let axisR = simd_normalize(kneeR - hipR)
        let rawTopL = up - axisL * simd_dot(up, axisL)
        let rawTopR = up - axisR * simd_dot(up, axisR)
        let topL = simd_length_squared(rawTopL) > 1e-4 ? simd_normalize(rawTopL) : frontL
        let topR = simd_length_squared(rawTopR) > 1e-4 ? simd_normalize(rawTopR) : frontR
        // Standing (flex=0) starts the capsule at t=0.15 for a crisp A-line silhouette;
        // deep flexion / sitting slides it all the way to the hip joint so the outer thigh never pokes through.
        let startL = hipL + (kneeL - hipL) * (0.15 - 0.15 * max(flexL, seated))
        let startR = hipR + (kneeR - hipR) * (0.15 - 0.15 * max(flexR, seated))

        func drapeOverThigh(_ p: Point, hip: Point, knee: Point, thighTop: Point,
                            flex: Float, front: Float, liner: Bool, w: Float) -> Point {
            var q = p
            let ab = knee - hip
            let len2 = max(1e-8, simd_length_squared(ab))
            let rawT = simd_dot(q - hip, ab) / len2
            // When thigh flexes forward (squat/sit/run/kick), smoothly drape front & side pleats
            // OVER the top (+thighTop) surface of the thigh without any sharp side split.
            if !liner && front > 0.01 && flex > 0.01 && rawT > -0.05 && rawT < 1.08 {
                let t = min(1, max(0, rawT))
                let closest = hip + ab * t
                let rel = q - closest
                let axis = ab / sqrt(len2)
                let sideAxis = simd_normalize(simd_cross(thighTop, axis))
                let lat = abs(simd_dot(rel, sideAxis))
                let hTop = simd_dot(rel, thighTop)
                let latFade = 1 - ease(0.055, 0.105, lat)
                let endFade = ease(-0.05, 0.06, rawT) * (1 - ease(0.90, 1.08, rawT))
                let minTop: Float = (0.060 + 0.012 * seated) - 0.004 * t
                if latFade > 0 && endFade > 0 && hTop < minTop {
                    q += thighTop * ((minTop - hTop) * latFade * endFade * flex * front * w)
                }
            }
            return q
        }

        // 3. Push pleat & liner vertices cleanly outside both thigh capsules, then smoothly
        // drape front/side pleats over flexed thighs, and support rear pleats on the chair seat.
        for i in 0..<count {
            let w = freedom[i]
            guard w > 0 else { continue }
            var p = positions[i]
            let liner = isLiner[i]
            let front = frontBlend[i]
            let outFromPelvis = simd_normalize(p - pelvis + fwd * 0.015)
            let preferL = simd_normalize(outFromPelvis * (0.78 - 0.36 * front) + topL * (0.22 + 0.36 * front))
            let preferR = simd_normalize(outFromPelvis * (0.78 - 0.36 * front) + topR * (0.22 + 0.36 * front))
            let rHipL: Float = liner ? 0.043 : (0.055 + 0.014 * flexL + 0.015 * seated)
            let rKneeL: Float = liner ? 0.037 : (0.046 + 0.012 * flexL + 0.012 * seated)
            let rHipR: Float = liner ? 0.043 : (0.055 + 0.014 * flexR + 0.015 * seated)
            let rKneeR: Float = liner ? 0.037 : (0.046 + 0.012 * flexR + 0.012 * seated)
            // Two-pass capsule push guarantees deep pleat valleys stay 100% outside both crossed thighs.
            for _ in 0..<2 {
                p = pushOutsideCapsule(p, a: startL, b: kneeL, rA: rHipL, rB: rKneeL, preferDir: preferL, weight: w)
                p = pushOutsideCapsule(p, a: startR, b: kneeR, rA: rHipR, rB: rKneeR, preferDir: preferR, weight: w)
            }
            p = drapeOverThigh(p, hip: hipL, knee: kneeL, thighTop: topL, flex: flexL, front: front, liner: liner, w: w)
            p = drapeOverThigh(p, hip: hipR, knee: kneeR, thighTop: topR, flex: flexR, front: front, liner: liner, w: w)
            // Final safety push after top-draping so side pleats never dip back into the outer thigh.
            if seated > 0.01 && !liner {
                p = pushOutsideCapsule(p, a: startL, b: kneeL, rA: rHipL, rB: rKneeL, preferDir: preferL, weight: w)
                p = pushOutsideCapsule(p, a: startR, b: kneeR, rA: rHipR, rB: rKneeR, preferDir: preferR, weight: w)
            }
            // Keep seated rear pleats resting cleanly on the chair seat.
            if seated > 0.01 && p.y < seatFloor {
                p.y += (seatFloor - p.y) * seated * w
            }
            positions[i] = p
        }

        // 4. Recompute welded area-weighted vertex normals for crisp pleat shading.
        for i in 0..<count { sums[i] = .zero }
        for t in stride(from: 0, to: allTriangles.count - 2, by: 3) {
            let ia = Int(allTriangles[t]), ib = Int(allTriangles[t + 1]), ic = Int(allTriangles[t + 2])
            let a = positions[ia], b = positions[ib], c = positions[ic]
            let n = simd_cross(b - a, c - a)
            sums[weld[ia]] += n
            sums[weld[ib]] += n
            sums[weld[ic]] += n
        }
        for i in 0..<count {
            let n = sums[weld[i]]
            let len = simd_length(n)
            normals[i] = len > 1e-8 ? n / len : fit.normals[i]
        }

        // 5. Commit updated vertex & normal buffers.
        let vData = positions.withUnsafeBytes { Data($0) }
        let nData = normals.withUnsafeBytes { Data($0) }
        let vSrc = SCNGeometrySource(data: vData, semantic: .vertex, vectorCount: count,
                                     usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: 4,
                                     dataOffset: 0, dataStride: MemoryLayout<Point>.stride)
        let nSrc = SCNGeometrySource(data: nData, semantic: .normal, vectorCount: count,
                                     usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: 4,
                                     dataOffset: 0, dataStride: MemoryLayout<Point>.stride)
        let updated = SCNGeometry(sources: [vSrc, nSrc, uv], elements: geometry.elements)
        updated.materials = geometry.materials
        draw.geometry = updated
    }
}
