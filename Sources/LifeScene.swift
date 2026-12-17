import SceneKit
import simd

/// Temporary props are kept outside the wardrobe and never enter a shared outfit.
final class LifeScene {
    private typealias V = SIMD3<Float>
    private static let meshes: [String:[String:Data]] = {
        guard let url = Bundle.main.url(forResource: "life-props", withExtension: "plist"),
              let data = try? Data(contentsOf: url) else { return [:] }
        return (try? PropertyListDecoder().decode([String:[String:Data]].self, from: data)) ?? [:]
    }()
    private var props = [String:SCNNode]()
    private var bones = [String:SCNNode]()
    private var rotations = [(SCNNode,simd_quatf)]()
    var sky: Sky?
    var wind = Breeze.calm
    private(set) var air = SIMD3<Float>.zero
    private var brace: Float = 0
    private var breezeStart: Double?
    private var windSide:Float = 1
    var routine: Routine?
    var tired = false
    private(set) var eyelids: Double = 0
    private(set) var biteOpening: Double = 0
    private var previousTime = 0.0
    private var started = 0.0
    private var held: String?
    private var blend: Float = 0

    private func prop(_ name: String, on parent: SCNNode) -> SCNNode {
        if let node = props[name] { return node }
        let root = SCNNode()
        if name == "clear" { root.addChildNode(BuiltinAccessory.roundGlasses.makeNode()) }
        for (hex,data) in Self.meshes[name] ?? [:] {
            guard let rgb = Int(hex, radix: 16), data.count % 72 == 0 else { continue }
            func source(_ semantic: SCNGeometrySource.Semantic, _ offset: Int) -> SCNGeometrySource {
                SCNGeometrySource(data: data, semantic: semantic, vectorCount: data.count/24,
                    usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: 4,
                    dataOffset: offset, dataStride: 24)
            }
            let element = SCNGeometryElement(data: nil, primitiveType: .triangles, primitiveCount: data.count/72, bytesPerIndex: 4)
            let geo = SCNGeometry(sources: [source(.vertex,0), source(.normal,12)], elements: [element])
            let mat = SCNMaterial()
            mat.diffuse.contents = NSColor(srgbRed:CGFloat(rgb >> 16)/255, green:CGFloat((rgb >> 8)&255)/255,
                                           blue:CGFloat(rgb&255)/255, alpha:1)
            mat.isDoubleSided = true
            geo.materials = [mat]
            root.addChildNode(SCNNode(geometry: geo))
        }
        root.name = "life-" + name
        props[name] = root
        parent.addChildNode(root)
        return root
    }

    /// Restore the unmodified pose *before* the player's differential bone update.
    func restore() {
        for (joint,q) in rotations.reversed() { joint.simdOrientation = q }
        rotations.removeAll(keepingCapacity: true)
    }
    func reset() {
        restore()
        props.values.forEach { $0.removeFromParentNode() }
        props.removeAll()
        air = .zero; brace = 0; breezeStart = nil
        held = nil; routine = nil; blend = 0; eyelids = 0; previousTime = 0
    }
    private func turn(_ bone: SCNNode, _ rotation: simd_quatf) {
        rotations.append((bone,bone.simdOrientation))
        bone.simdWorldOrientation = rotation * bone.simdWorldOrientation
    }

    /// Two-link IK with an outward/downward elbow pole. Only rotations change, never bone lengths.
    private func reach(_ side: String, _ target: V, toward tip: V, in root: SCNNode, amount: Float, grasp: Bool = false) {
        guard let a = bones[side+"Arm"], let b = bones[side+"ForeArm"], let c = bones[side+"Hand"],
              let d = bones[side+"HandMiddle1"] else { return }
        let goal = root.simdConvertPosition(target, to:nil)
        let origin = a.simdWorldPosition
        let l = simd_distance(origin,b.simdWorldPosition), r = simd_distance(b.simdWorldPosition,c.simdWorldPosition)
        guard simd_distance_squared(origin,goal) > 1e-9 else { return }
        let dir = simd_normalize(goal-origin)
        let distance = min(l+r-0.0001, max(abs(l-r)+0.0001,simd_distance(origin,goal)))
        let along = (l*l-r*r+distance*distance)/(2*distance)
        let pole = root.simdConvertVector(V(side == "Left" ? 0.65 : -0.65,-1,grasp ? -0.68 : 0),to:nil)
        let normal = pole-dir*simd_dot(pole,dir)
        guard simd_length_squared(normal) > 1e-9 else { return }
        let perpendicular = simd_normalize(normal)
        let elbow = origin + dir*along + perpendicular*sqrt(max(0,l*l-along*along))
        func point(_ joint: SCNNode, _ child: SCNNode, _ dest: V) {
            guard simd_distance_squared(dest,joint.simdWorldPosition) > 1e-9 else { return }
            let delta = simd_quatf(from: simd_normalize(child.simdWorldPosition-joint.simdWorldPosition),
                                    to: simd_normalize(dest-joint.simdWorldPosition))
            turn(joint,simd_slerp(simd_quatf(real:1,imag:.zero),delta,amount))
        }
        point(a,b,elbow)
        point(b,c,goal)
        point(c,d,root.simdConvertPosition(tip, to:nil))
    }

    /// Hand-local X runs across the knuckles. A shaft lies on that axis between
    /// the folded fingers and the thumb. Avoid using the clip's pre-curled hand as a base.
    private func curl(_ side: String, amount: Float, strength: Float) {
        func pose(_ name: String, _ target: simd_quatf) {
            guard let joint = bones[side+"Hand"+name] else { return }
            let q = joint.simdOrientation
            rotations.append((joint,q))
            joint.simdOrientation = simd_slerp(q,target,amount)
        }
        for (name,base) in [("Index",Float(1.06)),("Middle",0.98),("Ring",1.02),("Pinky",1.19)] {
            for (i,angle) in [base,Float(1.39),0.94].enumerated() {
                pose(name+String(i+1),simd_quatf(angle:angle*strength,axis:V(1,0,0)))
            }
        }
        let sign:Float = side == "Right" ? 1 : -1
        var parent = simd_quatf(real:1,imag:.zero)
        for (i,direction) in [V(sign*0.54,0.56,0.63),V(sign*0.02,0.89,0.46),V(-sign*0.85,0.51,-0.12)].enumerated() {
            let goal = simd_quatf(from:V(0,1,0),to:simd_normalize(direction))
            pose("Thumb"+String(i+1),simd_slerp(simd_quatf(real:1,imag:.zero),parent.inverse*goal,strength))
            parent = goal
        }
    }

    /// Seat the handle in the real palm after solving the shoulder and elbow.
    /// The shaft tracks the hand even during the approach and release.
    @discardableResult private func grip(_ side:String, center:V, axis:V, in root:SCNNode, weight:Float) -> V {
        guard let wrist = bones[side+"Hand"] else { return center }
        let x = simd_normalize(axis) * (side == "Right" ? 1 : -1)
        let z = simd_normalize(simd_cross(x,held == "rain" ? V(-0.52,0.4,1) : V(0,0.8,1)))
        let y = simd_cross(z,x)
        let rotation = simd_quatf(simd_float3x3(columns:(x,y,z)))
        let contact = V(0,0.044,0.014)
        let target = center - rotation.act(contact)
        reach(side,target,toward:target+y*0.05,in:root,amount:weight,grasp:true)
        let desired = root.simdWorldOrientation * rotation
        // Pronation belongs to the forearm. Apply the twist around its own axis,
        // leaving only the remaining flexion at the wrist.
        if let forearm = bones[side+"ForeArm"] {
            let axis = simd_normalize(wrist.simdWorldPosition-forearm.simdWorldPosition)
            let difference = desired * wrist.simdWorldOrientation.inverse
            let angle = 2*atan2(simd_dot(axis,difference.imag),difference.real)
            let twist = atan2(sin(angle),cos(angle))
            turn(forearm,simd_quatf(angle:twist*weight*0.82,axis:axis))
        }
        let delta = desired * wrist.simdWorldOrientation.inverse
        turn(wrist,simd_slerp(simd_quatf(real:1,imag:.zero),delta,weight))
        curl(side,amount:weight,strength:1)
        return root.simdConvertPosition(.zero,from:wrist) +
            (root.simdWorldOrientation.inverse * wrist.simdWorldOrientation).act(contact)
    }

    /// A gust catches the shoulders before she leans into it, takes a short
    /// corrective step and regains balance. Keep the support foot on the floor.
    private func balance(_ root: SCNNode, time: Double, step: Float, free: Bool) {
        let bracing = wind.strong && free
        if bracing && breezeStart == nil { breezeStart = time }
        if !bracing { breezeStart = nil }
        brace += ((bracing ? 1 : 0)-brace)*min(1,step*6)
        guard brace > 0.002 else { brace = 0; return }
        let t = Float((time-(breezeStart ?? time)).truncatingRemainder(dividingBy:5.8))
        let gust = simd_smoothstep(Float(0.14),0.8,t)*(1-simd_smoothstep(Float(1.05),2.1,t))
        let catchStep = simd_smoothstep(Float(0.52),0.91,t)*(1-simd_smoothstep(Float(1.08),1.58,t))
        let recover = simd_smoothstep(Float(1.05),1.66,t)*(1-simd_smoothstep(Float(2.0),3.7,t))
        if bracing { windSide = wind.direction.x < 0 ? -1 : 1 }
        let side = windSide
        let lean = brace*side*(0.10-0.41*gust+0.21*recover+0.035*sin(t*5.6))
        let forward = V(0,0,1), lateral = V(1,0,0)
        func bend(_ name: String, _ angle: Float, _ axis: V) {
            if let bone = bones[name] {
                turn(bone,simd_quatf(angle:angle,axis:root.simdWorldOrientation.act(axis)))
            }
        }
        bend("Spine",lean*0.65,forward)
        bend("Spine1",lean*0.35,forward)
        bend("Neck",-lean*0.42,forward)
        bend("Spine2",brace*(0.10+0.12*recover),lateral)
        let foot = side > 0 ? "Left" : "Right"
        let stepSize = brace*catchStep
        bend(foot+"UpLeg",side*stepSize*0.14,forward)
        bend(foot+"UpLeg",-stepSize*0.36,lateral)
        bend(foot+"Leg",stepSize*0.60,lateral)
        bend(foot+"Foot",-stepSize*0.24,lateral)
        for sign:Float in [-1,1] {
            if sign < 0 && sky?.raining == true { continue }
            let arm = sign > 0 ? "Left" : "Right"
            let counter = sign == side ? recover : gust
            bend(arm+"Arm",sign*brace*(0.24+0.94*counter+0.27*gust),forward)
            bend(arm+"ForeArm",-brace*(0.31+0.38*recover),lateral)
        }
    }

    func update(_ player: Player, time: Double, eyesOccupied: Bool, blocked: Bool) {
        let character = player.character, root = character.root, head = character.head
        let step = Float(min(0.1, max(0,time-previousTime)))
        previousTime = time
        if bones.isEmpty {
            for bone in character.bones {
                if let key = bone.name?.split(separator:":").last { bones[String(key)] = bone }
            }
        }
        biteOpening = 0
        let scene = blocked ? nil : routine
        let seated = player.action == .sit && scene?.seated == true && (player.seatIndex.map { player.pose[$0].scale.x > 0.82 } ?? true)
        let resting = seated && (scene == .nap || scene == .sleep)
        let tiredIdle = tired && !blocked && player.action == nil
        if blocked { brace = 0 }
        balance(root,time:time,step:step,free:!blocked && player.action == nil && scene == nil)
        let pressure = wind.pressure(at:time-(breezeStart ?? 0))
        air = blocked ? .zero : root.simdWorldOrientation.act(wind.direction)*pressure
        let lidTarget = resting ? 1.0 : tiredIdle ? 0.45 : Double(brace)*0.32
        eyelids += (lidTarget-eyelids)*min(1,Double(step)*6)
        let tilt: Float = resting ? 0.36 + 0.055*sin(Float(time)*1.6) :
            seated && scene == .read ? 0.27 : tiredIdle ? 0.18 : 0
        if tilt != 0 { turn(head,simd_quatf(angle:tilt,axis:root.simdWorldOrientation.act(V(1,0,0)))) }

        func wear(_ name: String, _ visible: Bool, _ joint: SCNNode) {
            if !visible { props[name]?.isHidden = true; return }
            let node = prop(name,on:joint)
            node.isHidden = false
            let scale = simd_length(joint.simdConvertVector(V(1,0,0),to:root))
            node.simdScale = V(repeating:1/max(0.00001,scale))
        }
        wear("clear", !blocked && sky == .clear && !eyesOccupied && !resting, head)
        if let neck = bones["Neck"] { wear("snow", !blocked && sky == .snow, neck) }

        var desired: String?
        if !blocked && player.action == nil && sky?.raining == true && scene == nil { desired = "rain" }
        if seated {
            switch scene {
            case .read: desired = "read"
            case .lunch: desired = "lunch"
            case .coffee: desired = "coffee"
            case .sleep: desired = "sleep"
            default: break
            }
        }
        if blocked { blend = 0 }
        if held != desired {
            blend = max(0,blend-step*5)
            if blend == 0 {
                if let held { props[held]?.isHidden = true }
                for key in ["knife","fork","bite"] { props[key]?.isHidden = true }
                held = desired
                started = time
            }
        } else if held != nil { blend = min(1,blend+step*3) }
        guard let held else { return }
        let t = Float(time-started), weight = blend*blend*(3-2*blend)
        let object = prop(held,on:root)
        object.isHidden = false
        object.opacity = CGFloat(weight)
        let origin = root.simdConvertPosition(.zero,from:head)
        let lift = simd_smoothstep(Float(0.12),0.93,-cos(t*1.12))
        let anchor = origin + V(0,-0.105,0.195)
        func hold(_ side: String, _ wrist: V, _ tip: V) {
            reach(side, wrist, toward: tip, in:root, amount:weight)
            curl(side,amount:weight,strength:held == "sleep" ? 0.18 : 0.34)
        }
        switch held {
        case "read":
            object.simdPosition = anchor
            object.simdEulerAngles.x = -0.46 + 0.025*sin(t*1.7)
            for side: Float in [-1,1] {
                hold(side == 1 ? "Left" : "Right",anchor+V(side*0.104,-0.04,-0.015),anchor+V(side*0.082,-0.026,0.037))
            }
        case "lunch":
            // The bento rests on her lap. Anchor it to the pelvis so it doesn't follow a nod.
            let hips = bones["Hips"].map { root.simdConvertPosition(.zero,from:$0) } ?? anchor
            let tray = hips + V(0,0.095,0.17)
            object.simdPosition = tray
            let phase = t.truncatingRemainder(dividingBy:6)
            let cut = simd_smoothstep(Float(0),0.45,phase)*(1-simd_smoothstep(Float(1.8),2.2,phase))
            let eat = simd_smoothstep(Float(2.1),3.68,phase)*(1-simd_smoothstep(Float(4.24),5.8,phase))
            func utensil(_ name:String, _ side:String, _ tip:V, _ direction:V) -> V {
                let node = prop(name,on:root)
                let axis = simd_normalize(direction)
                node.simdPosition = grip(side,center:tip-axis*0.101,axis:axis,in:root,weight:weight)
                node.simdOrientation = simd_quatf(from:V(1,0,0),to:axis)
                node.opacity = object.opacity
                node.isHidden = false
                return node.simdPosition+axis*0.095
            }
            let knifeTip = tray + V(-0.055+cut*(0.05+0.011*sin(phase*9)),0.062-0.022*cut,0.002)
            _ = utensil("knife","Right",knifeTip,V(0.78,-0.56,0.14))
            let forkTip = simd_mix(tray+V(0.018,0.038,0.008),origin+V(-0.004,-0.002,0.078),V(repeating:eat))
            let open = simd_smoothstep(Float(3.1),3.65,phase)*(1-simd_smoothstep(Float(3.85),4.16,phase))
            let chew: Float = phase > 4.16 ? 0.12 * pow(sin((phase-4.16)*7),2) : 0
            biteOpening = Double(weight * (open*0.7+chew))
            let point = utensil("fork","Left",forkTip,V(-0.83,-0.65+eat*0.85,0.04-eat*0.54))
            let bite = prop("bite",on:root)
            bite.simdPosition = point
            bite.isHidden = phase < 1.9 || phase > 4.12
            bite.opacity = CGFloat(weight*(1-simd_smoothstep(Float(3.84),4.12,phase)))
        case "coffee":
            let p = simd_mix(anchor+V(-0.063,-0.012,-0.008),origin+V(-0.014,-0.026,0.123),V(repeating:lift))
            object.simdEulerAngles.x = -lift*0.42
            let handle = V(-0.058,0,0)
            let contact = grip("Right",center:p+handle,axis:object.simdOrientation.act(V(0,1,0)),in:root,weight:weight)
            object.simdPosition = contact-handle
            let cup = object.simdPosition
            hold("Left",cup+V(0.063,-0.034,-0.004),cup+V(0.018,-0.029,0.013))
        case "sleep":
            object.simdPosition = anchor+V(0,0,-0.043)
            for side: Float in [-1,1] {
                hold(side == 1 ? "Left" : "Right", object.simdPosition+V(side*0.083,-0.025,0.036),
                     object.simdPosition+V(side*0.036,-0.01,0.054))
            }
        default:
            let center = V(-0.1465,-0.365,0)
            let axis = V(0.023,0.074,0)
            let p = origin + V(0,0.224,0.132)
            let scale = V(1,0.85,1)
            object.simdScale = scale
            let tilt = simd_quatf(angle:-brace*windSide*0.10,axis:V(0,0,1))
            object.simdOrientation = tilt
            object.simdPosition = grip("Right",center:p+center*scale,axis:tilt.act(axis*scale),in:root,weight:weight)-tilt.act(center*scale)
        }
    }
}

enum Nightwear {
    static func outfit(_ base: Outfit?) -> Outfit {
        Outfit(worn: ["top":BuiltinClothing.tee,"bottom":BuiltinClothing.jeans],
               accessories: base?.accessories ?? [])
    }
    /// Soft polka-dot knit using existing fitted meshes. Never mutate a shared garment material.
    static func fabric(_ original: SCNMaterial) -> SCNMaterial {
        guard ["cotton","binding","armhole","thread","loops","denim","button","buttonEdge"].contains(original.name ?? "") else { return original }
        let m = SCNMaterial()
        m.name = "night-" + (original.name ?? "")
        m.isDoubleSided = true
        m.lightingModel = .blinn
        m.diffuse.contents = NSColor(srgbRed:0.66,green:0.58,blue:0.9,alpha:1)
        m.shaderModifiers = [.surface: """
        #pragma body
        float2 uv = fract(_surface.diffuseTexcoord * 14.0) - 0.5;
        float dotAmount = 1.0 - smoothstep(0.10,0.15,length(uv));
        _surface.diffuse.rgb = mix(_surface.diffuse.rgb,float3(1.0,0.87,0.83),dotAmount);
        """]
        return m
    }
}
