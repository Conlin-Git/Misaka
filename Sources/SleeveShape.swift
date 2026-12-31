import SceneKit
import simd

/// Sleeves of the short tee for any arm pose. Tools/bake_sleeves.py drapes each sleeve between its
/// armhole and the arm for poses taken from the whole action library. The rest shape is the standing
/// pose. The change towards the current pose is a short sum of shapes, applied by the GPU before
/// skinning, so the sleeve lies against a hanging arm and opens as the arm goes up.
final class SleeveShape {
    private struct Side {
        let points: [Int]
        let weights, rest: [Float]
        let moves, turns: [[SIMD3<Float>]]
    }
    private let count, parts: Int
    private let sigma, still: Float
    private let stand: [Float], poses: [SIMD8<Float>], pivots: [SIMD3<Float>]
    private let sides: [Side]

    static let bundled: SleeveShape? = {
        guard let data = try? Data(contentsOf: BuiltinClothing.folder.appendingPathComponent("tee-sleeves.bin")) else { return nil }
        return SleeveShape(data)
    }()

    private init?(_ data: Data) {
        var at = 0
        func read<T>(_ n: Int, _: T.Type) -> [T]? {
            let size = n*MemoryLayout<T>.size
            guard n >= 0, at+size <= data.count else { return nil }
            defer { at += size }
            return data.withUnsafeBytes { raw in (0..<n).map { raw.loadUnaligned(fromByteOffset: at+$0*MemoryLayout<T>.size, as: T.self) } }
        }
        guard let head = read(2, Int32.self), head[0] == 0x31564C53, (1...4096).contains(head[1]),
              let widths = read(2, Float.self), widths.allSatisfy({ $0 > 0 }),
              let x0 = read(6, Float.self), let xs = read(Int(head[1])*6, Float.self), let pivot = read(6, Float.self) else { return nil }
        count = Int(head[1]); sigma = widths[0]; still = widths[1]; stand = x0
        poses = (0..<Int(head[1])).map { i in SIMD8(xs[i*6], xs[i*6+1], xs[i*6+2], xs[i*6+3], xs[i*6+4], xs[i*6+5], 0, 0) }
        pivots = [SIMD3(pivot[0], pivot[1], pivot[2]), SIMD3(pivot[3], pivot[4], pivot[5])]
        var built = [Side](), shapes = 0
        for _ in 0..<2 {
            guard let h = read(3, Int32.self), (1...60000).contains(h[0]), h[1] == head[1], (1...64).contains(h[2]) else { return nil }
            let n = Int(h[0]), k = Int(h[2]); shapes = k
            guard let ids = read(n, UInt32.self), let w = read(count*k, Float.self), let zero = read(k, Float.self),
                  let scale = read(k*2, Float.self), let q = read(k*n*6, Int16.self),
                  (w+zero+scale).allSatisfy(\.isFinite) else { return nil }
            func field(_ part: Int, _ first: Int) -> [SIMD3<Float>] {
                (0..<n).map { i in
                    let p = (part*n+i)*6+first
                    return SIMD3(Float(q[p]), Float(q[p+1]), Float(q[p+2]))*scale[part*2+first/3]
                }
            }
            built.append(Side(points: ids.map(Int.init), weights: w, rest: zero,
                              moves: (0..<k).map { field($0, 0) }, turns: (0..<k).map { field($0, 3) }))
        }
        parts = shapes; sides = built
    }

    /// One additive target per shape. `original` gives the index in tee.mesh of each vertex of the node.
    func morpher(original: [Int], elements: [SCNGeometryElement]) -> SCNMorpher? {
        var slot = [Int: Int]()
        for (i, v) in original.enumerated() { slot[v] = i }
        let key = SCNMorpher()
        key.calculationMode = .additive
        var targets = [SCNGeometry]()
        for side in sides {
            let places = side.points.map { slot[$0] }
            guard places.contains(where: { $0 != nil }) else { return nil }
            for k in 0..<parts {
                var move = [SIMD3<Float>](repeating: .zero, count: original.count), turn = move
                for (i, place) in places.enumerated() { if let place { move[place] = side.moves[k][i]; turn[place] = side.turns[k][i] } }
                func source(_ v: [SIMD3<Float>], _ type: SCNGeometrySource.Semantic) -> SCNGeometrySource {
                    SCNGeometrySource(data: v.withUnsafeBytes { Data($0) }, semantic: type, vectorCount: v.count, usesFloatComponents: true,
                                      componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: MemoryLayout<SIMD3<Float>>.stride)
                }
                targets.append(SCNGeometry(sources: [source(move, .vertex), source(turn, .normal)], elements: elements))
            }
        }
        key.targets = targets
        return key
    }

    /// Weights of all targets. Matrices take bind space to the current pose.
    func amounts(chest: simd_float4x4, shoulders: [simd_float4x4], arms: [simd_float4x4]) -> [Float] {
        let base = chest.inverse
        var out = [Float](repeating: 0, count: parts*2)
        for s in 0..<2 {
            let arm = base*arms[s], collar = base*shoulders[s], flip: Float = s == 0 ? 1 : -1
            func axis(_ c: SIMD4<Float>) -> SIMD3<Float> { simd_normalize(SIMD3(c.x, c.y, c.z)) }
            var q = simd_quatf(simd_float3x3(axis(arm.columns.0), axis(arm.columns.1), axis(arm.columns.2)))
            if q.real < 0 { q = simd_quatf(vector: -q.vector) }
            let l = simd_length(q.imag), r = l < 1e-6 ? q.imag*2 : q.imag*(2*atan2(l, q.real)/l)
            let to = collar*SIMD4(pivots[s], 1), c = (SIMD3(to.x, to.y, to.z)-pivots[s])*25
            let x = SIMD8<Float>(r.x, r.y*flip, r.z*flip, c.x*flip, c.y, c.z, 0, 0)
            let falloff = -0.5/(sigma*sigma), side = sides[s]
            side.weights.withUnsafeBufferPointer { w in
                for i in 0..<count {
                    let d = x-poses[i], v = exp(falloff*(d*d).sum())
                    guard v > 1e-6 else { continue }
                    for k in 0..<parts { out[s*parts+k] += w[i*parts+k]*v }
                }
            }
            let d = x-SIMD8(stand[0], stand[1], stand[2], stand[3], stand[4], stand[5], 0, 0)
            let hold = exp(-0.5*(d*d).sum()/(still*still))
            for k in 0..<parts { out[s*parts+k] -= side.rest[k]*hold }
        }
        return out
    }
}

/// Drives the shape of one tee from the bones of its own character.
final class SleeveDriver {
    private let shape: SleeveShape, key: SCNMorpher
    private let bones: [SCNNode], inverse: [simd_float4x4]
    private var last = [simd_float4x4]()

    init?(node: SCNNode, original: [Int], bones all: [SCNNode], inverses: [simd_float4x4]) {
        let names = ["Spine2", "LeftShoulder", "RightShoulder", "LeftArm", "RightArm"]
        let ids = names.compactMap { n in all.firstIndex { $0.name == "mixamorig:"+n } }
        guard ids.count == names.count, inverses.count == all.count, let shape = SleeveShape.bundled,
              let key = shape.morpher(original: original, elements: node.geometry?.elements ?? []) else { return nil }
        self.shape = shape; self.key = key
        bones = ids.map { all[$0] }; inverse = ids.map { inverses[$0] }
        node.morpher = key
    }

    func update(_ root: SCNNode) {
        let now = zip(bones, inverse).map { $0.simdConvertTransform(matrix_identity_float4x4, to: root)*$1 }
        guard now != last else { return }
        last = now
        for (i, w) in shape.amounts(chest: now[0], shoulders: [now[1], now[2]], arms: [now[3], now[4]]).enumerated() {
            key.setWeight(CGFloat(w), forTargetAt: i)
        }
    }
}
