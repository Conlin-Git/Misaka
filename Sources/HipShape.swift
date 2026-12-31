import Foundation
import simd

/// Seat and thigh shape of a trouser cut as a function of both hip rotations.
/// Tools/bake_hips.py solves the soft tissue under the cloth for poses taken from the
/// whole action library and stores the difference to linear skinning in the pelvis frame.
/// The two hips are evaluated together, so a squat, a kick and a wide crouch each get
/// their own shape and everything in between follows smoothly.
final class HipShape {
    typealias Point = SIMD3<Float>
    /// Chart position of each corrected vertex: leg (0 left), height in mm, column 0..<64.
    let chart: [(side: Int, height: Int, column: Int)]
    private let samples, components: Int
    private let sigma, restSigma: Float
    private let centres: [SIMD8<Float>]
    private let weights, rest: [Float]
    private let basis: [Point]

    private static let lock = NSLock()
    private static var cache = [String: HipShape]()
    static func load(_ pattern: String) -> HipShape? {
        lock.lock(); defer { lock.unlock() }
        if let known = cache[pattern] { return known }
        let file = BuiltinClothing.folder.appendingPathComponent(pattern + "-hips.bin")
        guard let data = try? Data(contentsOf: file), let shape = HipShape(data) else { return nil }
        cache[pattern] = shape
        return shape
    }

    private init?(_ data: Data) {
        // Header: tag, samples, components, points. Then the two kernel widths.
        guard data.count > 24 else { return nil }
        let head = data.withUnsafeBytes { raw in (0..<4).map { Int(raw.loadUnaligned(fromByteOffset: $0*4, as: Int32.self)) } }
        let n = head[1], k = head[2], v = head[3]
        guard head[0] == 0x31504948, (1...4096).contains(n), (1...128).contains(k), (1...20000).contains(v),
              data.count == 24 + v*4 + n*24 + n*k*4 + k*4 + k*4 + k*v*6 else { return nil }
        var offset = 16
        func floats(_ count: Int) -> [Float] {
            defer { offset += count*4 }
            return data.withUnsafeBytes { raw in (0..<count).map { raw.loadUnaligned(fromByteOffset: offset+$0*4, as: Float.self) } }
        }
        let widths = floats(2)
        chart = data.withUnsafeBytes { raw in (0..<v).map { i in
            let p = offset+i*4
            return (Int(raw[p]), Int(raw[p+1]) | Int(raw[p+2]) << 8, Int(raw[p+3]))
        } }
        offset += v*4
        let x = floats(n*6)
        weights = floats(n*k)
        rest = floats(k)
        let scale = floats(k)
        samples = n; components = k; sigma = widths[0]; restSigma = widths[1]
        centres = (0..<n).map { i in SIMD8(x[i*6], x[i*6+1], x[i*6+2], x[i*6+3], x[i*6+4], x[i*6+5], 0, 0) }
        // Stored per component, read per vertex.
        var table = [Point](repeating: .zero, count: k*v)
        data.withUnsafeBytes { raw in
            for c in 0..<k { for i in 0..<v { for axis in 0..<3 {
                let q = raw.loadUnaligned(fromByteOffset: offset+((c*v+i)*3+axis)*2, as: Int16.self)
                table[i*k+c][axis] = Float(q)*scale[c]
            } } }
        }
        basis = table
        guard sigma > 0, restSigma > 0, (x + weights + rest + scale).allSatisfy(\.isFinite) else { return nil }
    }

    /// Rotation vectors of both thighs relative to the pelvis. The right one is mirrored,
    /// which gives a symmetric pose two equal halves.
    static func pose(pelvis: simd_float4x4, left: simd_float4x4, right: simd_float4x4) -> SIMD8<Float> {
        func rotation(_ m: simd_float4x4) -> simd_float3x3 {
            simd_float3x3(simd_normalize(SIMD3(m.columns.0.x, m.columns.0.y, m.columns.0.z)),
                          simd_normalize(SIMD3(m.columns.1.x, m.columns.1.y, m.columns.1.z)),
                          simd_normalize(SIMD3(m.columns.2.x, m.columns.2.y, m.columns.2.z)))
        }
        let base = rotation(pelvis).transpose
        func vector(_ m: simd_float4x4) -> Point {
            var q = simd_quatf(base*rotation(m))
            if q.real < 0 { q = simd_quatf(vector: -q.vector) }
            let s = simd_length(q.imag)
            return s < 1e-6 ? q.imag*2 : q.imag*(2*atan2(s, q.real)/s)
        }
        let l = vector(left), r = vector(right)
        return SIMD8(l.x, l.y, l.z, r.x, -r.y, -r.z, 0, 0)
    }

    /// Offsets in the pelvis frame, in metres, in the order of `chart`. Zero in the bind pose.
    func offsets(_ pose: SIMD8<Float>, into result: inout [Point]) {
        var amount = [Float](repeating: 0, count: components)
        let k = components, falloff = -0.5/(sigma*sigma)
        weights.withUnsafeBufferPointer { w in
            amount.withUnsafeMutableBufferPointer { out in
                for i in 0..<samples {
                    let d = pose-centres[i]
                    let value = exp(falloff*(d*d).sum())
                    guard value > 1e-7 else { continue }
                    for c in 0..<k { out[c] += w[i*k+c]*value }
                }
            }
        }
        let still = exp(-0.5*(pose*pose).sum()/(restSigma*restSigma))
        for c in 0..<k { amount[c] -= rest[c]*still }
        if result.count != chart.count { result = Array(repeating: .zero, count: chart.count) }
        basis.withUnsafeBufferPointer { b in
            for i in result.indices {
                var sum = Point.zero
                for c in 0..<k { sum += b[i*k+c]*amount[c] }
                result[i] = sum
            }
        }
    }
}
