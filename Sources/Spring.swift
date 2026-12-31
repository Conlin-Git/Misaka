import SceneKit
import simd

/// Spring bones for secondary motion: skirts, hair, tails and other bones outside the humanoid body.
/// Each bone swings its tail, the centre of the mesh it carries, with inertia, a pull back to the animated pose and
/// damping, in the spirit of VRM SpringBone. Legs, hands, head and chest are capsules the tails are pushed out of, and a
/// spring never sinks the mesh it carries deeper into those capsules than the animation itself does.
final class SpringRig {
    struct Settings {
        var stiffness: Float, drag: Float, gravity: Float, maxAngle: Float
        // No gravity: the animation already lets skirts and hair hang, so extra weight would only sag them for good.
        static let skirt = Settings(stiffness:6,drag:0.4,gravity:0,maxAngle:25*Float.pi/180)
        static let hair = Settings(stiffness:4,drag:0.5,gravity:0,maxAngle:30*Float.pi/180)
        static let other = Settings(stiffness:5,drag:0.45,gravity:0,maxAngle:28*Float.pi/180)
        static func of(_ name: String) -> Settings {
            let n = name.lowercased()
            if n == "shirthem" { return Settings(stiffness:9,drag:0.55,gravity:0,maxAngle:7 * .pi/180) }
            if n.hasPrefix("teehem_") { return Settings(stiffness:5.2,drag:0.40,gravity:0,maxAngle:14 * .pi/180) }
            if n.hasPrefix("teesleeve_") { return Settings(stiffness:5.8,drag:0.40,gravity:0,maxAngle:15 * .pi/180) }
            if n == "hairback" || n.hasPrefix("hairside_") {
                return Settings(stiffness:6,drag:0.52,gravity:0,maxAngle:16 * .pi/180)
            }
            // Each link inherits the rotation above it. Use a tighter limit near the waistband.
            let components = n.split(separator:"_")
            if components.count == 3, components[0] == "skirt",
               let panel = Int(components[1]), (1...8).contains(panel),
               let link = Int(components[2]), (1...3).contains(link) {
                return Settings(stiffness:9-Float(link),drag:0.60,gravity:0,
                                maxAngle:Float(link*3) * .pi/180)
            }
            if n.contains("skirt") { return .skirt }
            if ["hair","fringe","bang","ponytail","tail","braid"].contains(where: n.contains) { return .hair }
            return .other
        }
    }
    struct Capsule { let a: SCNNode; let b: SCNNode; let radius: Float; let bindLength: Float }
    private struct Joint {
        let node: SCNNode
        let index: Int
        let name: String
        /// Tail and carried points in the bone's own space.
        let tailLocal: SIMD4<Float>
        let samples: [SIMD4<Float>]
        let settings: Settings
        var tail = SIMD3<Float>.zero, previous = SIMD3<Float>.zero
        var ready = false
    }
    private var joints: [Joint]
    let capsules: [Capsule]
    private let animated: (Int) -> simd_quatf?
    private var lastTime: Double?
    private var leftover = 0.0
    static let step = 1.0/120
    var names: [String] { joints.map(\.name) }

    /// `animated` gives a bone's local rotation as the animation sets it this frame.
    init?(bones: [SCNNode], inverseBinds: [simd_float4x4], surfaces: [SkinnedSurface], garments: [GarmentFit] = [], includeSkirt: Bool = true, collision: SkinnedSurface? = nil, animated: @escaping (Int) -> simd_quatf?) {
        self.animated = animated
        let names = bones.map { $0.name ?? "" }
        // Weighted centre and the farthest carried points (the hem, the hair ends) of every secondary bone.
        var sums = [Int:(SIMD3<Float>,Float)](), points = [Int:[(SIMD3<Float>,Float)]]()
        func collect(_ positions: [SIMD3<Float>], _ joints: [SIMD4<UInt16>], _ weights: [SIMD4<Float>]) {
            guard positions.count == joints.count, positions.count == weights.count else { return }
            for v in positions.indices { for k in 0..<4 where weights[v][k] > 0 {
                let b = Int(joints[v][k])
                guard b < names.count, includeSkirt || !GarmentFitter.isSkirtBone(names[b]), !names[b].isEmpty, !GarmentFitter.isBodyBone(names[b]),
                      !names[b].lowercased().contains("prop") else { continue }
                let w = weights[v][k]
                let old = sums[b] ?? (.zero,0)
                sums[b] = (old.0+positions[v]*w,old.1+w)
                if w >= 0.5 { points[b,default:[]].append((positions[v],w)) }
            } }
        }
        for s in surfaces { collect(s.positions,s.joints,s.weights) }
        // Removable clothing may be the only mesh weighted to a chain.
        // Only the base surfaces define the collision radii below.
        for g in garments where g.weightSource != .transferred { collect(g.positions,g.joints,g.weights) }
        var built = [Joint]()
        for (b,(sum,total)) in sums where total > 1 && b < inverseBinds.count {
            let m = inverseBinds[b], centre = sum/total
            let head = m.inverse.columns.3
            let carried = (points[b] ?? []).sorted { simd_distance($0.0,SIMD3(head.x,head.y,head.z)) > simd_distance($1.0,SIMD3(head.x,head.y,head.z)) }
            let picked = stride(from:0,to:min(carried.count,96),by:4).map { m*SIMD4(carried[$0].0,1) }
            built.append(Joint(node:bones[b],index:b,name:names[b],tailLocal:m*SIMD4(centre,1),samples:picked,settings:.of(names[b])))
        }
        // Parents before children, so a chain swings from its root.
        func depth(_ n: SCNNode) -> Int { var d = 0, p = n.parent; while let q = p { d += 1; p = q.parent }; return d }
        joints = built.sorted { depth($0.node) < depth($1.node) }
        guard !joints.isEmpty else { return nil }

        func bone(_ role: String) -> Int? { names.firstIndex { ImportedModel.canonical($0) == role } }
        var capsules = [Capsule]()
        for (from,to) in [("leftupleg","leftleg"),("leftleg","leftfoot"),("rightupleg","rightleg"),("rightleg","rightfoot"),
                          ("lefthand","lefthandmiddle1"),("righthand","righthandmiddle1"),("head","headtopend"),("spine2","neck")] {
            guard let a = bone(from), let b = bone(to), a < inverseBinds.count, b < inverseBinds.count else { continue }
            let p = inverseBinds[a].inverse.columns.3, q = inverseBinds[b].inverse.columns.3
            let start = SIMD3(p.x,p.y,p.z), end = SIMD3(q.x,q.y,q.z)
            // A slim radius: the 60th percentile of the skin around the segment, so loose cloth is not pushed off.
            var distances = [Float]()
            for s in surfaces { for v in s.positions.indices where s.dominant(v) == a {
                distances.append(Self.distance(s.positions[v],start,end))
            } }
            distances.sort()
            guard !distances.isEmpty else { continue }
            var radius = distances[Int(Float(distances.count-1)*0.6)]
            // Exposed skin stops above the sock and under the pleats. Sample the
            // uninterrupted form for missing sections, keeping the old lower bound.
            if from.hasSuffix("leg"), let proxy = collision {
                let samples = proxy.positions.indices.compactMap { i in
                    proxy.dominant(i) == a ? Self.distance(proxy.positions[i],start,end) : nil
                }.sorted()
                if !samples.isEmpty {
                    radius = max(radius,min(radius+0.002,samples[Int(Float(samples.count-1)*0.6)]))
                }
            }
            capsules.append(Capsule(a:bones[a],b:bones[b],radius:radius,
                                    bindLength:max(0.0001,simd_distance(start,end))))
        }
        self.capsules = capsules
        shapes = capsules.map { _ in Shape(a:.zero,b:.zero,radius:0) }
        swingByJoint = Array(repeating:nil,count:joints.count)
    }

    static func distance(_ p: SIMD3<Float>, _ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float {
        let ab = b-a, t = simd_length_squared(ab) > 0 ? min(1,max(0,simd_dot(p-a,ab)/simd_length_squared(ab))) : 0
        return simd_distance(p,a+ab*t)
    }
    private struct Shape { var a: SIMD3<Float>; var b: SIMD3<Float>; var radius: Float }
    /// The capsules where they are this frame, refilled in place every update.
    private var shapes: [Shape]
    private func placeShapes() {
        for i in capsules.indices {
            let c = capsules[i], a = c.a.simdWorldPosition, b = c.b.simdWorldPosition
            shapes[i] = Shape(a:a,b:b,radius:c.radius*simd_distance(a,b)/c.bindLength)
        }
    }
    /// How far the carried points, placed by `m`, sink into the capsules, at most.
    private func depth(_ samples: [SIMD4<Float>], _ m: simd_float4x4) -> Float {
        var deepest: Float = 0
        for sample in samples {
            let p = point(m,sample)
            for s in shapes { deepest = max(deepest,s.radius-Self.distance(p,s.a,s.b)) }
        }
        return deepest
    }
    private static let fallbacks: [Float] = [1,0.66,0.33,0]
    private func world(_ j: Joint, _ local: simd_quatf, parent: simd_float4x4) -> simd_float4x4 {
        var m = simd_float4x4(local)
        let s = j.node.simdScale
        m.columns.0 *= s.x; m.columns.1 *= s.y; m.columns.2 *= s.z
        m.columns.3 = SIMD4(j.node.simdPosition,1)
        return parent*m
    }
    private func point(_ m: simd_float4x4, _ p: SIMD4<Float>) -> SIMD3<Float> { let q = m*p; return SIMD3(q.x,q.y,q.z) }

    /// The largest angle any spring has swung away from the animated pose in the last frame, for diagnostics.
    private(set) var lastSwing: Float = 0
    private var swingByJoint: [Float?]
    var swings: [String:Float] {
        var all = [String:Float]()
        for (j,swing) in zip(joints,swingByJoint) { if let swing { all[j.name] = swing } }
        return all
    }
    /// How much deeper than the animation the carried points sat in a capsule, at most, in the last frame.
    private(set) var extraDepth: Float = 0

    func reset() { lastTime = nil; for i in joints.indices { joints[i].ready = false } }

    func restorePose() {
        for j in joints {
            if let rotation = animated(j.index) { j.node.simdOrientation = rotation }
        }
    }

    func update(_ time: Double, beatImpulse: Float = 0, wind: SIMD3<Float> = .zero) {
        let elapsed = lastTime.map { time-$0 } ?? 0
        lastTime = time
        if elapsed < 0 || elapsed > 0.25 { for i in joints.indices { joints[i].ready = false } }
        leftover = min(leftover+max(0,min(elapsed,0.25)),0.25)
        var steps = 0
        while leftover >= Self.step { leftover -= Self.step; steps += 1 }
        placeShapes()
        lastSwing = 0; extraDepth = 0
        let impulse = min(1, max(0, beatImpulse))
        for i in joints.indices {
            var j = joints[i]
            guard let parentNode = j.node.parent, let local = animated(j.index) else { continue }
            let parent = parentNode.simdWorldTransform, parentRotation = parentNode.simdWorldOrientation
            let pose = world(j,local,parent:parent)
            let head = SIMD3(pose.columns.3.x,pose.columns.3.y,pose.columns.3.z)
            let target = point(pose,j.tailLocal)
            let length = simd_distance(head,target)
            guard length > 0.0001 else { continue }
            let aim = (target-head)/length
            if !j.ready { j.tail = target; j.previous = target; j.ready = true }
            if impulse > 0.01 && steps > 0 {
                // Subtle outward + upward micro-flutter on strong bass hits (clamped below by maxAngle & capsules).
                let radial = SIMD3<Float>(aim.x, 0, aim.z)
                let radialDir = simd_length(radial) > 0.001 ? simd_normalize(radial) : SIMD3<Float>(0, 0, 1)
                let kick = (radialDir * 0.0032 + SIMD3<Float>(0, 0.0022, 0)) * impulse * length
                j.previous -= kick
            }
            let s = j.settings
            let keep = pow(1-s.drag,Float(Self.step*60))
            // Apply the same gust as the body animation, with a different lag for
            // each lock of hair and cloth panel. Keep the normal collision solver.
            var air = SIMD3<Float>.zero
            if wind != .zero {
                let hair = j.name.hasPrefix("Hair") || j.name.hasPrefix("Fringe")
                let flutter = 1 + 0.20*sin(Float(time.truncatingRemainder(dividingBy:60))*13+Float(j.index))
                let force = s.stiffness * (hair ? 0.41 : 0.25) * flutter
                air = wind * (force * Float(Self.step) * length)
            }
            for _ in 0..<steps {
                var next = j.tail+(j.tail-j.previous)*keep
                    + aim*(s.stiffness*Float(Self.step)*length)
                    + SIMD3(0,-1,0)*(s.gravity*Float(Self.step)*length) + air
                next = head+simd_normalize(next-head)*length
                // The tail stays out of the capsules, but never further out than the animation puts it: a tail that
                // the animation itself places inside a thigh or the head must still be able to rest there.
                for c in shapes {
                    let d = Self.distance(next,c.a,c.b)
                    let radius = min(c.radius,Self.distance(target,c.a,c.b))
                    if d < radius && d > 0.00001 {
                        let ab = c.b-c.a, t = simd_length_squared(ab) > 0 ? min(1,max(0,simd_dot(next-c.a,ab)/simd_length_squared(ab))) : 0
                        let axis = c.a+ab*t
                        next = axis+(next-axis)/d*radius
                        next = head+simd_normalize(next-head)*length
                    }
                }
                j.previous = j.tail; j.tail = next
            }
            // Limit the swing, then turn the bone so its tail points at the simulated tail.
            var direction = simd_normalize(j.tail-head)
            let angle = acos(min(1,max(-1,simd_dot(aim,direction))))
            if angle > s.maxAngle {
                direction = simd_slerp(simd_quatf(angle:0,axis:SIMD3(0,1,0)),simd_quatf(from:aim,to:direction),s.maxAngle/angle).act(aim)
                j.tail = head+direction*length
            }
            let animatedWorld = parentRotation*local
            var chosen = parentRotation.inverse*(simd_quatf(from:aim,to:direction)*animatedWorld)
            // Never carry the cloth deeper into a leg, hand or the head than the animation does.
            if !j.samples.isEmpty && !shapes.isEmpty {
                let base = depth(j.samples,pose)
                let swung = chosen
                for t in Self.fallbacks {
                    let candidate = simd_slerp(local,swung,t)
                    let sunk = t == 0 ? base : depth(j.samples,world(j,candidate,parent:parent))
                    if t == 0 || sunk <= base+0.003 {
                        chosen = candidate
                        extraDepth = max(extraDepth,sunk-base)
                        if t < 1 {
                            let settled = point(world(j,candidate,parent:parent),j.tailLocal)
                            j.tail = settled; j.previous = settled
                        }
                        break
                    }
                }
            }
            j.node.simdOrientation = chosen
            let swing = acos(min(1,abs((chosen*local.inverse).real)))*2
            lastSwing = max(lastSwing,swing)
            swingByJoint[i] = swing
            joints[i] = j
        }
    }
}
