import SceneKit

/// Last stage of the school skirt. Work in character space, after the shape keys,
/// alternate running weights and secondary bones. The body is read-only.
final class SkirtClearance {
    typealias V = SIMD3<Float>
    typealias M = simd_float4x4
    private typealias Q = SIMD4<Float>
    private typealias J = SIMD4<UInt16>

    private final class Leg {
        var planes = [Float](repeating:0,count:16)
        var slope = [Float](repeating:0,count:16)
        var top: Float = 0
        var matrix = matrix_identity_float4x4
        var local = matrix_identity_float4x4
        init(index: Int, origin: V, vertices: [Int]) {
            self.index = index
            self.origin = origin
            self.vertices = vertices
        }
        let index: Int
        let origin: V
        let vertices: [Int]
    }
    private let legs: [Leg]
    private let body, skirt: OutfitPiece
    private let node: SCNNode
    private let inverse: [M]
    let draw = SCNNode()
    private(set) var positions: [V]
    private var normals: [V]

    // Parameterise the flared panel by height and angle, independent of UV
    // charts. Pleats and both sides of a fold share the same displacement.
    private static let width = 64, rows = 13
    private struct Sample {
        let cell: Int
        let u, v, freedom: Float
    }
    private let samples: [Sample]
    private let probes: [Int]
    private let faces: [SIMD3<Int>]
    private var points: [V]
    private let duplicates: [Int]
    private let elements: [SCNGeometryElement]
    private let texture: SCNGeometrySource
    private var liningPositions, liningNormals: [V]
    private var field, smooth: [Q]
    private static let directions: [V] = (0..<16).map {
        let angle = Float($0) * .pi / 8
        return V(sin(angle),0,cos(angle))
    }
    private var moved: [Bool]
    private let hipsIndex: Int

    init?(body: OutfitPiece, skirt: OutfitPiece, node: SCNNode, names: [String], inverse: [M]) {
        guard names.count == inverse.count,
              let hips = names.firstIndex(of:"mixamorig:Hips"),
              let left = names.firstIndex(of:"mixamorig:LeftUpLeg"),
              let right = names.firstIndex(of:"mixamorig:RightUpLeg"),
              let surface = skirt.fit.parts.first else { return nil }
        hipsIndex = hips
        let leg = body.fit.positions.indices.filter {
            let y = body.fit.positions[$0].y
            return y > 0.46 && y < 0.645
        }
        legs = [Leg(index:left,origin:V(0.051,0,-0.012),vertices:leg.filter { body.fit.positions[$0].x > 0 }),
                Leg(index:right,origin:V(-0.051,0,-0.012),vertices:leg.filter { body.fit.positions[$0].x < 0 })]
        guard legs.allSatisfy({ !$0.vertices.isEmpty }) else { return nil }
        self.body = body
        self.skirt = skirt
        self.node = node
        self.inverse = inverse
        positions = skirt.fit.positions
        normals = skirt.fit.normals
        let fabric = names.map { $0.hasPrefix("Skirt") }
        let outer = Set(surface.triangles)

        // White inner layer and the outer fabric share part of their source
        // indices. Split only the shared indices on the fitted draw node so
        // that a lifted pleat cannot pull the lining through the waistband.
        var remap = [UInt32:UInt32](), extra = [Int]()
        let count = skirt.fit.positions.count
        elements = skirt.fit.parts.enumerated().map { layer, part in
            let ids = part.triangles.map { i -> UInt32 in
                guard layer != 0, outer.contains(i) else { return i }
                if let j = remap[i] { return j }
                let j = UInt32(count+extra.count)
                remap[i] = j
                extra.append(Int(i))
                return j
            }
            return SCNGeometryElement(data:ids.withUnsafeBytes { Data($0) },primitiveType:.triangles,
                primitiveCount:ids.count/3,bytesPerIndex:4)
        }
        duplicates = extra
        liningPositions = Array(repeating:.zero,count:extra.count)
        liningNormals = liningPositions
        let uv = skirt.fit.uvs + extra.map { skirt.fit.uvs[$0] }
        texture = SCNGeometrySource(data:uv.withUnsafeBytes { Data($0) },semantic:.texcoord,vectorCount:uv.count,
            usesFloatComponents:true,componentsPerVector:2,bytesPerComponent:4,dataOffset:0,dataStride:8)
        var map = [Sample](), test = [Int]()
        for (i,p) in skirt.fit.positions.enumerated() {
            let angle = atan2(p.x,(p.z+0.018)*1.35)
            let x = (0.5+angle/(2 * .pi))*Float(Self.width)
            let y = min(Float(Self.rows-1)-0.001,max(0,(p.y-0.575)/0.011))
            let cell = Int(y)*Self.width+Int(x)%Self.width
            let movable = p.y > 0.612 || (0..<4).contains {
                fabric[Int(skirt.fit.joints[i][$0])] && skirt.fit.weights[i][$0] > 0
            }
            let freedom: Float = movable && outer.contains(UInt32(i)) ? 1-simd_smoothstep(0.634,0.683,p.y) : 0
            map.append(Sample(cell:cell,u:x-floor(x),v:y-floor(y),freedom:freedom))
            if outer.contains(UInt32(i)) { test.append(i) }
        }
        var triangles = [SIMD3<Int>]()
        for i in stride(from:0,to:surface.triangles.count,by:3) {
            let f = SIMD3(Int(surface.triangles[i]),Int(surface.triangles[i+1]),Int(surface.triangles[i+2]))
            if map[f.x].freedom > 0 && map[f.y].freedom > 0 && map[f.z].freedom > 0 {
                triangles.append(f)
            }
        }
        faces = triangles
        points = positions
        moved = Array(repeating:true,count:map.count)
        samples = map
        probes = test
        field = Array(repeating:.zero,count:Self.rows*Self.width)
        smooth = field
        draw.name = "skirt-fitted"
        draw.isHidden = true
        node.parent?.addChildNode(draw)
    }

    @inline(__always) private func blend(_ bones: [M], _ j: J, _ w: Q) -> M {
        var m = bones[Int(j.x)] * w.x
        if w.y > 0 { m += bones[Int(j.y)] * w.y }
        if w.z > 0 { m += bones[Int(j.z)] * w.z }
        if w.w > 0 { m += bones[Int(j.w)] * w.w }
        return m
    }

    private func skin(_ bones: [M], _ state: Q) {
        let fit = skirt.fit
        let run = state.w > 0 ? skirt.run : nil
        let joints = run?.joints ?? fit.joints, weights = run?.weights ?? fit.weights
        for i in positions.indices {
            let m = blend(bones,joints[i],weights[i])
            var p = fit.positions[i], n = fit.normals[i]
            if state.y > 0, let seat = skirt.seat, let shading = skirt.seatNormals {
                p += (seat[i]-p)*(state.y-state.z)+(seat[i+positions.count]-p)*state.z
                n += (shading[i]-n)*state.y
            } else if state.x > 0, let bend = skirt.bend {
                p += (bend[i]-p)*state.x
            }
            // The four unweighted (for skirt bones) vertices on the rear
            // return ride the thigh. Inset this sewn edge by 0.4 mm in bind
            // space instead of including it in the moving pleat field.
            if fit.positions[i].y < 0.612 && samples[i].freedom == 0 {
                p.z += 0.0004*(1-state.y)
            }
            positions[i] = (m*Q(p,1)).xyz
            normals[i] = (m*Q(n,0)).xyz
        }
    }

    // Fit a convex support envelope to each real, skinned thigh. The oblique
    // planes at its upper end keep a bent hip from inflating the entire hem.
    private func fitThigh(_ leg: Leg, _ bones: [M], _ state: Q) {
        let transform = bones[leg.index], local = transform.inverse
        let fit = body.fit
        var top: Float = 0
        var planes = [Float](repeating:0,count:Self.directions.count)
        var slope = planes
        for i in leg.vertices {
            let m = blend(bones,fit.joints[i],fit.weights[i])
            var point = fit.positions[i]
            if state.y > 0, let seat = body.seat {
                point += (seat[i]-point)*(state.y-state.z)+(seat[i+fit.positions.count]-point)*state.z
            } else if state.x > 0, let bend = body.bend {
                point += (bend[i]-point)*state.x
            }
            let p = (local * (m*Q(point,1))).xyz-leg.origin
            top = max(top,p.y)
            for k in planes.indices {
                let r = simd_dot(p,Self.directions[k])
                planes[k] = max(planes[k],r)
                slope[k] = max(slope[k],r+p.y)
            }
        }
        leg.top = top
        leg.planes = planes
        leg.slope = slope
        leg.matrix = transform
        leg.local = local
    }

    // Require a separating plane for all three corners, even on long pleats
    // whose endpoints are already clear. Only retest triangles that moved.
    private func project(_ leg: Leg, _ pass: Int) -> Bool {
        let transform = leg.matrix, local = leg.local, top = leg.top
        let planes = leg.planes, slope = leg.slope
        let pad: Float = pass == 0 ? 0.0018 : 0.0009
        for i in probes {
            points[i] = (local * Q(positions[i],1)).xyz-leg.origin
        }
        var hit = false
        for f in faces {
            if pass > 0 && !moved[f.x] && !moved[f.y] && !moved[f.z] { continue }
            let a = points[f.x], b = points[f.y], c = points[f.z]
            let low = simd_min(a,simd_min(b,c))
            if low.y >= top+pad || low.x > 0.065 || low.z > 0.065 { continue }
            let high = simd_max(a,simd_max(b,c))
            if high.y < 0.45 || high.x < -0.065 || high.z < -0.065 { continue }
            let rest = skirt.fit.positions[f.x]+skirt.fit.positions[f.y]+skirt.fit.positions[f.z]-leg.origin*3
            let outward = V(rest.x*0.65,0,rest.z)
            let out = outward / max(1e-8,simd_length(outward))
            var best = Float.infinity
            var depth: Float = 0
            var direction = V.zero
            for k in planes.indices {
                let n = Self.directions[k]
                let u = simd_dot(n,a), v = simd_dot(n,b), w = simd_dot(n,c)
                let radius = planes[k]-min(u,min(v,w))
                let cap = slope[k]-min(u+a.y,min(v+b.y,w+c.y))
                if min(radius,cap)+pad <= 0 { depth = 0; break }
                let along = simd_dot(n,out)
                let gap = min(radius,cap)+pad
                let score = gap / max(0.08,0.5+0.5*along)
                if score < best {
                    best = score
                    depth = gap
                    direction = n
                }
            }
            if depth <= 0.0001 { continue }
            hit = true
            depth = min(depth,pass == 0 ? 0.028 : 0.009)
            depth *= simd_smoothstep(0,0.006,top+pad-low.y)
            let delta = (transform * Q(direction*depth,0)).xyz
            let weight = depth*depth
            for j in 0..<3 {
                let index = samples[f[j]].cell
                field[index] += Q(delta*weight,weight)
            }
        }
        return hit
    }

    private func offset(_ cell: Int, _ x: Int, _ y: Int) -> Int {
        let width = Self.width
        return min(Self.rows-1,max(0,cell/width+y))*width + (cell+x+width)%width
    }

    // Bias the front pleats toward the raised or splayed thigh before it
    // crosses their far side. The back and the sewn waist retain their keys.
    private func follow(_ up: V) -> Float {
        max(1-simd_smoothstep(Float(0.25),0.66,up.y),simd_smoothstep(0.34,0.72,abs(up.x)))
    }

    private func solve(_ bones: [M], _ state: Q) {
        skin(bones,state)
        for (j,i) in duplicates.enumerated() {
            liningPositions[j] = positions[i]
            liningNormals[j] = normals[i]
        }
        let hips = bones[hipsIndex].inverse
        let l = bones[legs[0].index], r = bones[legs[1].index]
        let left = follow((hips*l).columns.1.xyz)
        let tuck = 1-simd_smoothstep(Float(-0.35),0,min((hips*l).columns.1.y,(hips*r).columns.1.y))
        let right = follow((hips*r).columns.1.xyz)
        if max(left,right) > 0 {
            for i in positions.indices {
                let p = skirt.fit.positions[i], s = samples[i]
                let front = simd_smoothstep(Float(-0.065),-0.006,p.z)
                let lift = s.freedom+tuck*(sqrt(s.freedom)-s.freedom)
                let factor = front*lift*(1-state.y)
                if factor == 0 { continue }
                let side = simd_smoothstep(Float(-0.058),0.058,p.x)
                let a = (l*Q(p,1)).xyz-positions[i]
                let b = (r*Q(p,1)).xyz-positions[i]
                let influence = SIMD2(side*left,(1-side)*right)*factor
                positions[i] += a*influence.x+b*influence.y
                let normal = Q(skirt.fit.normals[i],0)
                let current = normals[i]
                normals[i] += ((l*normal).xyz-current)*influence.x+((r*normal).xyz-current)*influence.y
            }
        }
        for leg in legs { fitThigh(leg,bones,state) }
        // Usually only the initial projection and one cleanup are needed.
        // Tight hip folds may need more passes. Do not accumulate across ticks.
        for pass in 0..<16 {
            for k in field.indices { field[k] = .zero }
            var hit = false
            for leg in legs { if project(leg,pass) { hit = true } }
            if !hit { break }
            for i in field.indices {
                var sum = Q.zero
                for y in -1...0 {
                    for x in -1...0 { sum += field[offset(i,x,y)] }
                }
                let value = sum.xyz / max(sum.w,1e-7)
                let magnitude = simd_length(value)
                smooth[i] = Q(value*(1+min(0.55,0.002/max(magnitude,1e-6))),0)
            }
            for i in smooth.indices {
                let a = smooth[offset(i,1,0)] + smooth[offset(i,-1,0)]
                let b = smooth[offset(i,0,1)] + smooth[offset(i,0,-1)]
                field[i] = smooth[i]*0.5+(a+b)*0.125
            }
            for i in positions.indices {
                let s = samples[i]
                moved[i] = false
                if s.freedom == 0 { continue }
                let a = s.cell, b = offset(a,1,0)
                let lower = field[a]*(1-s.u)+field[b]*s.u
                let upper = field[a+Self.width]*(1-s.u)+field[b+Self.width]*s.u
                let delta = lower*(1-s.v)+upper*s.v
                moved[i] = simd_length_squared(delta.xyz) > 1e-12
                positions[i] += delta.xyz * (sqrt(sqrt(s.freedom))*(1-state.y))
            }
        }
        // A horizontal thigh rotates the free edge upward. Settle the
        // outer front panel onto a continuous lap surface after projection,
        // leaving both the original lining and the sewn waistband in place.
        let bend = state.x*(1-state.y)
        if bend > 0 {
            let spread = simd_smoothstep(Float(0.08),0.72,simd_length(l.columns.1.xyz-r.columns.1.xyz))
            for i in probes {
                let p=skirt.fit.positions[i]
                let t = bend * simd_smoothstep(Float(-0.015),0.026,p.z) *
                    (1-simd_smoothstep(Float(0.660),0.682,p.y))
                guard t>0 else {continue}
                let hem = 1-simd_smoothstep(Float(0.590),0.655,p.y)
                let drape = 1-simd_smoothstep(Float(0.002),0.045+0.031*spread,abs(p.x))
                // In thigh coordinates -Y leads toward the knee and +Z
                // runs above the leg. Preserve a fifth of each fold's relief.
                let fall = (0.018+0.025*spread)*hem*drape
                let root = 0.018*simd_smoothstep(Float(0.636),0.671,p.y)
                let lap = V(p.x,0.617-0.038*hem,0.045+0.20*(p.z-0.041)-fall-root)
                let side = simd_smoothstep(Float(-0.058),0.058,p.x)
                let target = (l*Q(lap,1)).xyz*side+(r*Q(lap,1)).xyz*(1-side)
                positions[i] += t*(target-positions[i])
            }
        }
    }

    func update(_ character: Character, state: SIMD4<Float>) {
        var active = false
        defer {
            if active != node.isHidden { node.isHidden = active }
            if active == draw.isHidden { draw.isHidden = !active }
        }
        guard state.y < 1, let base = node.geometry else { return }
        let root = character.root.simdWorldTransform.inverse
        let bones = zip(character.skinBones,inverse).map { root * $0.simdWorldTransform * $1 }
        guard bones.count == inverse.count else { return }
        solve(bones,state)
        func source(_ v:[V], _ semantic:SCNGeometrySource.Semantic) -> SCNGeometrySource {
            SCNGeometrySource(data:v.withUnsafeBytes { Data($0) },semantic:semantic,vectorCount:v.count,
                usesFloatComponents:true,componentsPerVector:3,bytesPerComponent:4,dataOffset:0,dataStride:MemoryLayout<V>.stride)
        }
        let mesh = SCNGeometry(sources:[source(positions+liningPositions,.vertex),
            source(normals+liningNormals,.normal),texture],elements:elements)
        mesh.materials = base.materials
        draw.geometry = mesh
        active = true
    }
}

private extension SIMD4 where Scalar == Float {
    var xyz: SIMD3<Float> { SIMD3(x,y,z) }
}
