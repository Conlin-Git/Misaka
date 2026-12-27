import SceneKit
import simd

/// Correct the scanned leggings in character space. Work on welded positions
/// so the separate UV islands at the knees and waistband stay sewn together.
final class YogaPose {
    typealias V = SIMD3<Float>
    typealias M = simd_float4x4
    private let node: SCNNode
    private let mesh: SCNGeometry
    private let uv: SCNGeometrySource
    private let joints: [SCNNode]
    private let inverse: [M]
    private let pelvis: Int
    private let chains: [[Int]]
    private let fit: GarmentFit
    private let weld, vertices: [Int]
    private let triangles: [SIMD3<Int>]
    private struct Panel {
        let vertex: Int
        let start, end: Int
        let amount: Float
    }
    private var patches = [Panel]()
    private var adjacent = [(Int,Float)]()
    private struct Edge {
        let a, b: Int32
        let limit: Float
    }
    private var edges = [Edge]()
    private var positions, normals, work: [V]
    private var last: [M] = []
    private var lastSeat: Float = -1
    private(set) var hemLift: Float = 0
    let draw = SCNNode()
    var visiblePositions: [V]? { draw.isHidden ? nil : positions }

    init?(_ cloth: ModularWardrobe.Part, character: Character) {
        guard let mesh = cloth.node.geometry, let uv = mesh.sources(for:.texcoord).first,
              let panel = cloth.piece.fit.parts.first, let matrices = character.schoolSkin?.boneInverseBindTransforms
        else { return nil }
        let bones = character.skinBones
        func index(_ part: String) -> Int? { bones.firstIndex { $0.name == "mixamorig:"+part } }
        guard let hips = index("Hips"), matrices.count == bones.count else { return nil }
        let legs = ["Left","Right"].map { side in ["UpLeg","Leg","Foot"].compactMap { index(side+$0) } }
        guard legs.allSatisfy({ $0.count == 3 }) else { return nil }
        self.pelvis = hips
        self.chains = legs
        self.node = cloth.node
        self.mesh = mesh
        self.uv = uv
        self.joints = bones
        self.inverse = matrices.map { M($0.scnMatrix4Value) }
        let base = cloth.piece.fit
        self.fit = base
        positions = base.positions
        normals = base.normals
        work = Array(repeating:.zero,count:base.positions.count)
        var seen = [V:Int](), unique = [Int]()
        var map = Array(base.positions.indices)
        for (i,p) in base.positions.enumerated() {
            if let id = seen[p] { map[i] = id }
            else { seen[p] = i; unique.append(i) }
        }
        vertices = unique
        weld = map
        let ids = panel.triangles.map { map[Int($0)] }
        triangles = stride(from:0,to:ids.count,by:3).map { SIMD3(ids[$0],ids[$0+1],ids[$0+2]) }
        // Keep the turned waistband and cuffs rigid. Build one shared
        // neighbourhood even when a triangle straddles two UV islands.
        var links = Array(repeating: [Int](),count:map.count)
        for tri in triangles {
            for k in 0..<3 {
                let a = tri[k], b = tri[(k+1)%3]
                if !links[a].contains(b) { links[a].append(b) }
                if !links[b].contains(a) { links[b].append(a) }
            }
        }
        for i in vertices {
            let p = base.positions[i]
            for j in links[i] where j > i && p.y > 0.147 && p.y < 0.708 {
                let limit = max(0.002,1.95*simd_distance(p,base.positions[j]))
                edges.append(Edge(a:Int32(i),b:Int32(j),limit:limit))
            }
            let rise = ease(0.45,0.565,p.y)*ease(0.716,0.679,p.y)
            let knee = ease(0.123,0.043,abs(p.y-0.396))
            let amount = max(rise,knee)
            guard amount > 0, !links[i].isEmpty else { continue }
            let start = adjacent.count
            let w = links[i].map { 1/max(0.0005,simd_distance(base.positions[$0],p)) }
            let total = w.reduce(0,+)
            for (j,d) in zip(links[i],w) { adjacent.append((j,d/total)) }
            patches.append(Panel(vertex:i,start:start,end:adjacent.count,amount:amount))
        }
        draw.name = "yoga-fitted"
        draw.isHidden = true
    }

    private struct Leg {
        var hip, knee, foot, inside, axis: V
        var bend, lift: Float
        var thigh, shin: M
        func closest(_ p: V) -> V {
            func on(_ end: V) -> V {
                let v = end-knee
                return knee + v*min(1,max(0,simd_dot(p-knee,v)/max(1e-8,simd_length_squared(v))))
            }
            let a = on(hip), b = on(foot)
            return simd_distance_squared(p,a) < simd_distance_squared(p,b) ? a : b
        }
    }

    private func unit(_ v: V) -> V { v/max(1e-7,simd_length(v)) }
    private func point(_ m: M, _ p: V) -> V {
        let v = m*SIMD4(p,1)
        return V(v.x,v.y,v.z)
    }
    private func ease(_ a: Float, _ b: Float, _ v: Float) -> Float {
        let t = min(1,max(0,(v-a)/(b-a)))
        return t*t*(3-2*t)
    }

    // Span the inside of a bending knee between the two tangencies and
    // keep an arc around the patella. No row or column UV layout is assumed.
    private func knee(_ p: V, _ raw: V, _ leg: Leg) -> V {
        let h = p.y-0.396
        let flex = ease(0.40,1.18,leg.bend)
        guard flex > 0, abs(h) < 0.19 else { return raw }
        let inner = ease(0.003,-0.040,p.z)
        let span = min(0.182,0.059+inner*0.042*tan(min(1.41,leg.bend*0.5)))
        guard abs(h) < span else { return raw }
        let center = V(p.x,0.396,p.z)
        let delta = V(0,span,0)
        let hi = point(leg.thigh,center+delta), lo = point(leg.shin,center-delta)
        let t = h/span
        let mid = (hi+lo)*0.5
        let crease = (point(leg.thigh,center)+point(leg.shin,center))*0.5
        let cap = ease(-0.018,0.014,p.z)
        let depth = (0.013*inner-0.026*cap)*ease(0.45,2.42,leg.bend)
        let target = mid+(hi-lo)*(0.5*t)+(crease+leg.inside*depth-mid)*((0.52+0.33*cap)*(1-t*t))
        return raw+(target-raw)*(flex*ease(1,0.52,abs(t)))
    }

    private func relax(_ strength: Float) {
        guard strength > 0 else { return }
        for _ in 0..<5 {
            for v in patches {
                var mean = V.zero
                for k in v.start..<v.end {
                    let (j,w) = adjacent[k]
                    mean += positions[j]*w
                }
                work[v.vertex] = (mean-positions[v.vertex])*(v.amount*strength)
            }
            for v in patches { positions[v.vertex] += work[v.vertex] }
        }
    }

    // Limit isolated spikes where the nearest bone changes. Only edges
    // under high tension are touched. The waist and cuffs stay pinned.
    private func limitStretch() {
        for _ in 0..<2 {
            for edge in edges {
                let a = Int(edge.a), b = Int(edge.b)
                let d = positions[b]-positions[a]
                let l2 = simd_length_squared(d)
                guard l2 > edge.limit*edge.limit else { continue }
                let correction = d*(0.42*(1-edge.limit/sqrt(l2)))
                positions[a] += correction
                positions[b] -= correction
            }
        }
    }

    // The divider follows the nearest segment of the other leg, including
    // when a shin crosses the supporting thigh. Preserve the sewn junction.
    private func contact(_ p: V, _ height: Float, _ leg: Leg, _ other: Leg) -> V {
        let a = leg.closest(p), b = other.closest(p)
        let d = a-b
        let length = simd_length(d)
        guard length > 0.001, length < 0.165 else { return p }
        let normal = d/length
        let gap = simd_dot(p-(a+b)*0.5,normal)
        let pressure = ease(0.588,0.575,height)*ease(0.133,0.151,height)
        return p+normal*(min(0.052,max(0,0.0035-gap))*pressure*ease(0.165,0.123,length))
    }

    func update(_ character: Character, seat: Float) {
        let root = character.root
        var palette = Array(repeating:matrix_identity_float4x4,count:joints.count)
        for id in [pelvis,chains[0][0],chains[0][1],chains[1][0],chains[1][1]] {
            palette[id] = joints[id].simdConvertTransform(matrix_identity_float4x4,to:root)*inverse[id]
        }
        if seat == lastSeat && zip(last,palette).allSatisfy({ simd_equal($0,$1) }) { return }
        last = palette
        lastSeat = seat
        let hips = palette[pelvis]
        let up = unit(point(hips,V(0,1,0))-point(hips,.zero))
        let front = unit(point(hips,V(0,0,1))-point(hips,.zero))
        let legs: [Leg] = chains.map { chain in
            let hip = joints[chain[0]].simdConvertPosition(.zero,to:root)
            let knee = joints[chain[1]].simdConvertPosition(.zero,to:root)
            let foot = joints[chain[2]].simdConvertPosition(.zero,to:root)
            let a = unit(hip-knee), b = unit(foot-knee)
            let bend = acos(min(1,max(-1,-simd_dot(a,b))))
            let lift = acos(min(1,max(-1,simd_dot(a,up))))*ease(-0.05,0.30,-simd_dot(a,front))
            return Leg(hip:hip,knee:knee,foot:foot,inside:unit(a+b),axis:unit(a-b),
                       bend:bend,lift:lift,thigh:palette[chain[0]],shin:palette[chain[1]])
        }
        let lift = max(legs[0].lift,legs[1].lift)
        let bend = max(legs[0].bend,legs[1].bend)
        hemLift = ease(1.28,1.73,lift)
        var near = Float.infinity
        for k in 0...8 {
            let f = Float(k)*0.125
            let p = legs[0].knee+(legs[0].foot-legs[0].knee)*f
            near = min(near,simd_distance(p,legs[1].closest(p)))
        }
        let split = simd_distance(legs[0].knee-legs[0].hip,legs[1].knee-legs[1].hip)
        let wide = ease(0.11,0.46,split)
        let blend = max(seat,wide,ease(0.20,0.56,bend),ease(0.17,0.54,lift),ease(0.101,0.082,near))
        SCNTransaction.begin()
        SCNTransaction.disableActions = true
        defer { SCNTransaction.commit() }
        draw.isHidden = blend == 0
        node.isHidden = blend > 0
        guard blend > 0 else { return }
        let chair = seat > 0 ? character.seatHeight : nil
        let squat = ease(1.00,1.65,min(legs[0].lift,legs[1].lift)) *
                    ease(1.20,2.05,min(legs[0].bend,legs[1].bend))*(1-seat)
        for i in vertices {
            let p = fit.positions[i], w = fit.weights[i], j = fit.joints[i]
            var base = point(palette[Int(j.x)],p)*w.x
            for k in 1..<4 where w[k] > 0 { base += point(palette[Int(j[k])],p)*w[k] }
            let side = p.x > 0 ? 0 : 1
            let leg = legs[side]
            var q = knee(p,base,leg)
            if p.y < 0.597 {
                // Avoid reversing the inside fold at full flexion.
                let dy = p.y-0.396
                let fold = ease(1.82,2.45,leg.bend)*ease(0,0.015,abs(dy))*ease(0.20,0.15,abs(dy))
                if fold > 0 {
                    let sign: Float = dy > 0 ? 1 : -1
                    let penetration = 0.085*abs(dy)-simd_dot(q-leg.knee,leg.axis)*sign
                    q += leg.axis*(max(0,penetration)*sign*fold)
                }
            }
            if p.y > 0.488 {
                let width = 0.042 + 0.030*wide
                let left = ease(-width,width,p.x)
                let flex = left*ease(0.46,1.82,legs[0].lift)+(1-left)*ease(0.46,1.82,legs[1].lift)
                let rear = ease(-0.010,-0.067,p.z)
                let lap = ease(-0.014,0.036,p.z)
                let panel = ease(0.49,0.606,p.y)*ease(0.714,0.642,p.y)
                // Carry the back around the pelvis as the upper leg rotates,
                // leaving the front free to fold between the lap and the belt.
                // As the knees spread the centre strip needs to draw cloth
                // from both thighs. Soften the skinning gradient there.
                let strain = max(wide,flex)
                let belt = point(hips,p)
                let joint = point(legs[0].thigh,p)*left + point(legs[1].thigh,p)*(1-left)
                let share = ease(0.718,0.562,p.y)*(1-0.24*wide*ease(0.095,0.018,abs(p.x)))
                let smooth = belt+(joint-belt)*share
                q += (smooth-q)*(strain*ease(0.511,0.584,p.y)*ease(0.724,0.708,p.y))
                let support = rear*panel*(0.13*flex+0.045*squat)
                q += (belt-q)*support
                if lap > 0 && flex > 0 {
                    let t = min(1,max(0,(p.y-0.49)/0.238))
                    let seam = V(p.x,0.49,p.z)
                    let a = point(legs[0].thigh,seam)*left + point(legs[1].thigh,seam)*(1-left)
                    let b = point(hips,V(p.x,0.728,p.z))
                    let line = a+(b-a)*t
                    q += (line-q)*(lap*flex*panel*0.89)
                }
                if let level = chair {
                    let band = ease(0.662,0.730,p.y)
                    q += up*(seat*band*(0.007+0.009*lap))
                    let contact = ease(0.497,0.55,p.y)*ease(0.713,0.682,p.y)
                    let gap = q.y-level
                    q.y += seat*contact*0.5*(sqrt(gap*gap+0.000004)-gap)
                }
            }
            positions[i] = base+(q-base)*blend
        }
        relax(0.66*max(wide,ease(0.56,1.44,bend),ease(0.46,1.27,lift)))
        for i in vertices {
            let p = fit.positions[i]
            if p.y < 0.588 {
                let side = p.x > 0 ? 0 : 1
                let q = positions[i]
                let leg = legs[side], other = legs[1-side]
                let moved = contact(q,p.y,leg,other)
                if moved != q {
                    let projected = contact(moved,p.y,leg,other)
                    positions[i] = q+(projected-q)*ease(0,0.66,blend)
                }
            }
            work[i] = .zero
        }
        limitStretch()
        for tri in triangles {
            let a = tri.x, b = tri.y, c = tri.z
            let n = simd_cross(positions[b]-positions[a],positions[c]-positions[a])
            work[a] += n; work[b] += n; work[c] += n
        }
        for i in weld.indices {
            let j = weld[i]
            positions[i] = positions[j]
            normals[i] = unit(work[j])
        }
        func source(_ points: [V], _ kind: SCNGeometrySource.Semantic) -> SCNGeometrySource {
            SCNGeometrySource(data:points.withUnsafeBytes { Data($0) },semantic:kind,vectorCount:points.count,
                usesFloatComponents:true,componentsPerVector:3,bytesPerComponent:4,dataOffset:0,dataStride:MemoryLayout<V>.stride)
        }
        let posed = SCNGeometry(sources:[source(positions,.vertex),source(normals,.normal),uv],elements:mesh.elements)
        posed.materials = mesh.materials
        draw.geometry = posed
    }
}
