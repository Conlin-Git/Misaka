import Foundation
import simd

/// Shared by the school uniform and the separate tops, bottoms and shoes.
/// One skeleton drives every layer. Only cloth-specific offsets depend on
/// the worn pieces. Imported actors keep their own retargeted animation.
final class WardrobePose {
    typealias Point = SIMD3<Float>
    private let character: Character
    private let hips: Int
    private let chains: [[Int]]
    private let backPleats: [Int]
    private let arms: DenimArms
    private let hands: [ArmChain]
    private let rightWrist: Int?
    private let waist: WaistFit
    private let knees, feet: DenimFeet
    private let denim, tee: Bool
    var yoga = false

    init?(_ character:Character, denim:Bool = false, tee:Bool = false) {
        self.character=character
        self.denim=denim
        self.tee=tee
        let bones=character.info.bones
        guard let hips=bones.firstIndex(where:{$0.name=="mixamorig:Hips"}) else {return nil}
        self.hips=hips
        chains=["Left","Right"].map { side in
            ["UpLeg","Leg","Foot"].compactMap { part in bones.firstIndex(where:{$0.name=="mixamorig:"+side+part}) }
        }
        guard chains.allSatisfy({$0.count==3}) else {return nil}
        let indices=Dictionary(uniqueKeysWithValues:bones.enumerated().map { ($0.element.name,$0.offset) })
        backPleats=["Left","Right"].compactMap { indices["SkirtBack_"+$0+"UpLeg"] }
        rightWrist=indices["mixamorig:RightHand"]
        hands=["Left","Right"].compactMap { ArmChain($0,indices:indices,rest:character.rest) }
        arms=DenimArms(character)
        waist=WaistFit(character)
        knees=DenimFeet(character,knees:true)
        feet=DenimFeet(character)
    }

    private func ease(_ lo:Float,_ hi:Float,_ t:Float)->Float {
        let s=min(1,max(0,(t-lo)/(hi-lo)))
        return s*s*(3-2*s)
    }
    private func unit(_ a:Point)->Point { a/max(1e-7,simd_length(a)) }

    func fit(_ pose:inout [Transform], action:PetAction, time:Double) {
        if action.rawValue == "Air_Squat" { fitSquat(&pose) }
        if action.rawValue == "Crouch_Idle_02_Looking_Around" { fitCrouch(&pose) }
        knees.fit(&pose,action:action,time:time)
        if action != .sit && action.rawValue != "Air_Squat" && action.rawValue != "Crouch_Idle_02_Looking_Around" {
            for chain in chains { fitAnkle(&pose,chain:chain) }
        }
        feet.fit(&pose,action:action,time:time)
        waist.fit(&pose,action:action,time:time,denim:denim,tee:tee)
        if !denim && (action.rawValue == "Air_Squat" || action.rawValue == "Crouch_Idle_02_Looking_Around") {
            drapeSquat(&pose)
        }
        if action == .sit && !denim { fitSkirtSitHands(&pose) }
        // The source salsa capture flips palm roll across the ±180°
        // branch in a single frame. Follow the shorter arc between the
        // neighbouring stable keys before distributing that roll.
        if action.rawValue == "Salsa_Dancing_9", let i=rightWrist, time*30>138, time*30<145 {
            let a=character.sample(action,138.0/30)[i].rotation
            let b=character.sample(action,145.0/30)[i].rotation
            pose[i].rotation=simd_slerp(a,b,ease(138,145,Float(time*30)))
        }
        for hand in hands { hand.fit(&pose,rest:character.rest,action:action) }
        arms.fit(&pose,action:action,time:time,denim:denim,tee:tee)
    }

    // The lifted leg crosses the support shin during the blend into this
    // pose. Give the swing foot a shallow forward arc while preserving the
    // ankle orientation, bone lengths and both authored endpoints.
    func crossStep(_ pose: inout [Transform], progress: Float) {
        guard yoga else { return }
        let chain = chains[0], knee = chain[1], foot = chain[2]
        let phase = ease(0,0.32,progress)*ease(0.87,0.32,progress)
        guard phase > 0 else { return }
        let parent = pose[chain[0]].rotation
        let axis = parent.inverse.act(Point(1,0,0))
        let old = pose[knee].rotation
        pose[knee].rotation = simd_quatf(angle:-0.31*phase,axis:axis)*old
        pose[foot].rotation = pose[knee].rotation.inverse*old*pose[foot].rotation
    }

    // The hem's vertical stretch is already interpolated by the player,
    // including on interruptions. Drive both halves of the waist with it.
    private let hemStretch: Float = 0.19
    func schoolBend(_ pose: [Transform]) -> CGFloat {
        guard !denim, backPleats.count == 2 else { return 0 }
        let lift=(pose[backPleats[0]].scale.y+pose[backPleats[1]].scale.y)*0.5-1
        return CGFloat(ease(0.001,hemStretch,lift))
    }

    // The rear guides are children of the thighs. At full flexion that
    // swings the entire back hem toward the knees. Let it hang from the
    // pelvis while the front pleats continue to ride over the thighs.
    private func drapeSquat(_ pose:inout [Transform]) {
        guard backPleats.count == chains.count else { return }
        for (chain,back) in zip(chains,backPleats) {
            let thigh=pose[chain[0]]
            let axis=unit(thigh.rotation.act(pose[chain[1]].position))
            let t=ease(-0.77,0.14,axis.y)*ease(0.26,0.69,axis.z)
            guard t>0 else { continue }
            let spread=ease(0.12,0.55,abs(axis.x))
            // Preserve the height driver used by the waist keys. Raise the
            // back drape slightly and leave room behind the folded thighs.
            let clearance = (BodyMaster.bundled?.hipDepth ?? 0)*0.12*t
            let pitch=simd_quatf(angle:-0.70-0.39*spread+clearance*7,axis:Point(1,0,0))
            let pivot=Point(0,-0.026+0.030*spread+clearance,-0.006-clearance*0.65)/pose[hips].scale
            let local=thigh.rotation.inverse.act(pivot-thigh.position)/thigh.scale
            let bind=character.rest[chain[0]].rotation*character.rest[back].rotation
            pose[back].position+=(local-pose[back].position)*t
            pose[back].rotation=simd_slerp(pose[back].rotation,thigh.rotation.inverse*pitch*bind,t)
            pose[back].scale+=(Point(1.055,1+hemStretch,1)-pose[back].scale)*t
        }
    }

    // Measure the shin in the shoe's frame so a high kick or a floor
    // spin does not trigger the limit just because the body is rotated.
    private func fitAnkle(_ pose:inout [Transform], chain:[Int]) {
        let foot=chain[2], rest=character.rest
        let shin=rest[hips].rotation*rest[chain[0]].rotation*rest[chain[1]].rotation
        let bind=shin*rest[foot].rotation
        let rel=bind*pose[foot].rotation.inverse*shin.inverse
        let v=rel.act(Point(0,1,0)), degree=Float.pi/180
        let pitch=atan2(v.z,v.y)/degree
        let roll=asin(min(1,max(-1,v.x)))/degree
        guard pitch>30 || pitch < -43 || abs(roll)>21 else {return}
        func soften(_ x:Float,_ start:Float,_ width:Float)->Float {
            x<start ? x : start+width*tanh((x-start)/width)
        }
        let a=(pitch<0 ? -soften(-pitch,43,8):soften(pitch,30,6))*degree
        let b=roll<0 ? -soften(-roll,21,7)*degree:soften(roll,21,7)*degree
        let target=Point(sin(b),cos(b)*cos(a),cos(b)*sin(a))
        let turn=simd_quatf(from:target,to:unit(v))
        pose[foot].rotation=simd_normalize(pose[foot].rotation*bind.inverse*turn*bind)
    }

    /// The original wide squat pulls the inseams into a horizontal sheet.
    /// Keep the timing of the hip track and solve both knees over planted
    /// feet. Rotating each segment from its bind frame preserves its length.
    private func fitSquat(_ pose: inout [Transform]) {
        let depth = 1-ease(0.35,0.715,pose[hips].position.y)
        // Sit back over the heels before reaching the bottom. This caps
        // forward shin lean without tilting the platform off the floor.
        pose[hips].position += Point(0,0.006+0.042*depth,-0.134*depth)
        let pelvis = pose[hips]
        for (side,chain) in chains.enumerated() {
            let thigh=chain[0], shin=chain[1], foot=chain[2]
            let sign:Float = side == 0 ? 1 : -1
            let hip = pelvis.position + pelvis.rotation.act(pose[thigh].position*pelvis.scale)
            let ankle = Point(sign*0.051,0.065,-0.030)
            let axis = unit(ankle-hip)
            let distance = simd_distance(hip,ankle)
            let a = simd_length(pose[shin].position*pelvis.scale)
            let b = simd_length(pose[foot].position*pelvis.scale)
            let along = (a*a-b*b+distance*distance)/(2*distance)
            let pole = Point(sign*0.014,0,1)
            let forward = unit(pole-axis*simd_dot(pole,axis))
            let knee = hip + axis*along + forward*sqrt(max(0,a*a-along*along))
            // Match the twist of thigh and shin in the same bend plane.
            let across = unit(simd_cross(forward,axis))
            let rest=character.rest
            func rotation(_ bind:simd_quatf,_ end:Int,_ direction:Point) -> simd_quatf {
                let down = unit(bind.act(rest[end].position))
                func basis(_ down:Point,_ right:Point) -> simd_quatf {
                    let front=unit(simd_cross(down,right))
                    return simd_quatf(simd_float3x3(simd_cross(front,down),-down,front))
                }
                return basis(unit(direction),across)*basis(down,Point(1,0,0)).inverse*bind
            }
            let upperBind=rest[hips].rotation*rest[thigh].rotation
            let lowerBind=upperBind*rest[shin].rotation
            let upper=rotation(upperBind,shin,knee-hip)
            let lower=rotation(lowerBind,foot,ankle-knee)
            let flat=simd_quatf(angle:sign*0.045,axis:Point(0,1,0))
            let shoe=flat*lowerBind*rest[foot].rotation
            pose[thigh].rotation=pelvis.rotation.inverse*upper
            pose[shin].rotation=upper.inverse*lower
            pose[foot].rotation=lower.inverse*shoe
        }
    }

    /// Refines `Crouch_Idle_02_Looking_Around` strictly on top of its original wide staggered stance:
    /// preserves each frame's original foot positions and open knee directions while gently easing
    /// the hip pinch and backward pelvis drop for smoother glute, thigh and calf lines.
    private func fitCrouch(_ pose: inout [Transform]) {
        let rest = character.rest
        let bones = character.info.bones
        // 1. Snapshot each leg's original world ankle and knee positions from the source pose.
        let origPelvis = pose[hips]
        var origAnkles = [Point]()
        var origKnees = [Point]()
        var origFeet = [simd_quatf]()
        for chain in chains {
            let thigh = chain[0], shin = chain[1], foot = chain[2]
            let hip = origPelvis.position + origPelvis.rotation.act(pose[thigh].position * origPelvis.scale)
            let upperW = simd_normalize(origPelvis.rotation * pose[thigh].rotation)
            let knee = hip + upperW.act(pose[shin].position * origPelvis.scale)
            let lowerW = simd_normalize(upperW * pose[shin].rotation)
            let ankle = knee + lowerW.act(pose[foot].position * origPelvis.scale)
            let footW = simd_normalize(lowerW * pose[foot].rotation)
            origKnees.append(knee)
            origAnkles.append(ankle)
            origFeet.append(footW)
        }

        // 2. Subtle pelvis lift & pitch relaxation (~7 deg) to smooth the hip-to-glute curve
        // without changing the character's crouch height or upper-body posture.
        pose[hips].position += Point(0, 0.018, 0.018)
        let softenPitch = simd_quatf(angle: -0.12, axis: Point(1, 0, 0))
        pose[hips].rotation = simd_normalize(softenPitch * pose[hips].rotation)
        if let spine = bones.firstIndex(where: { $0.name == "mixamorig:Spine" }) {
            pose[spine].rotation = simd_normalize(pose[spine].rotation * simd_quatf(angle: 0.10, axis: Point(1, 0, 0)))
        }

        // 3. Re-solve each leg to its EXACT original ankle position and original knee bend plane,
        // keeping the wide staggered stance 100% intact with cleaner thigh/calf alignment.
        let pelvis = pose[hips]
        for (side, chain) in chains.enumerated() {
            let thigh = chain[0], shin = chain[1], foot = chain[2]
            let hip = pelvis.position + pelvis.rotation.act(pose[thigh].position * pelvis.scale)
            let ankle = origAnkles[side]
            let axis = unit(ankle - hip)
            let a = simd_length(pose[shin].position * pelvis.scale)
            let b = simd_length(pose[foot].position * pelvis.scale)
            let distance = min(a + b - 0.004, max(abs(a - b) + 0.004, simd_distance(hip, ankle)))
            let along = (a * a - b * b + distance * distance) / (2 * distance)
            // Keep the original knee plane, nudging just 10% forward/up so the knee line stays poised.
            let rawPole = origKnees[side] - hip
            let pole = unit(rawPole) + Point(0, 0.06, 0.10)
            let forward = unit(pole - axis * simd_dot(pole, axis))
            let knee = hip + axis * along + forward * sqrt(max(0, a * a - along * along))
            let across = unit(simd_cross(forward, axis))

            func rotation(_ bind: simd_quatf, _ end: Int, _ direction: Point) -> simd_quatf {
                let down = unit(bind.act(rest[end].position))
                func basis(_ down: Point, _ right: Point) -> simd_quatf {
                    let front = unit(simd_cross(down, right))
                    return simd_quatf(simd_float3x3(simd_cross(front, down), -down, front))
                }
                return basis(unit(direction), across) * basis(down, Point(1, 0, 0)).inverse * bind
            }

            let upperBind = rest[hips].rotation * rest[thigh].rotation
            let lowerBind = upperBind * rest[shin].rotation
            let upper = rotation(upperBind, shin, knee - hip)
            let lower = rotation(lowerBind, foot, ankle - knee)
            pose[thigh].rotation = simd_normalize(pelvis.rotation.inverse * upper)
            pose[shin].rotation = simd_normalize(upper.inverse * lower)
            pose[foot].rotation = simd_normalize(lower.inverse * origFeet[side])
        }
    }

    /// In skirt SideSit, the raw hands drop underneath the pleated skirt. Place both
    /// hands lightly on top of the skirt over her crossed lap so they press the skirt
    /// onto her thighs without penetrating the pleats.
    private func fitSkirtSitHands(_ pose: inout [Transform]) {
        let bones = character.info.bones
        let count = bones.count
        guard pose.count == count else { return }
        var wPos = [Point](repeating: .zero, count: count)
        var wRot = [simd_quatf](repeating: simd_quatf(real: 1, imag: .zero), count: count)
        var wScale = [Point](repeating: Point(repeating: 1), count: count)
        for i in 0..<count {
            let p = bones[i].parent
            if p < 0 {
                wPos[i] = pose[i].position
                wRot[i] = pose[i].rotation
                wScale[i] = pose[i].scale
            } else {
                wPos[i] = wPos[p] + wRot[p].act(pose[i].position * wScale[p])
                wRot[i] = simd_normalize(wRot[p] * pose[i].rotation)
                wScale[i] = wScale[p] * pose[i].scale
            }
        }
        let map = Dictionary(uniqueKeysWithValues: bones.enumerated().map { ($0.element.name, $0.offset) })

        // Rest both hands gently ON TOP of the thigh-draped pleated skirt.
        let targets: [(side: String, sign: Float, wrist: Point)] = [
            ("Left",  1, Point( 0.046, 0.484, 0.148)),
            ("Right", -1, Point(-0.038, 0.482, 0.156))
        ]
        for t in targets {
            guard let arm = map["mixamorig:" + t.side + "Arm"],
                  let fore = map["mixamorig:" + t.side + "ForeArm"],
                  let hand = map["mixamorig:" + t.side + "Hand"],
                  let mid = map["mixamorig:" + t.side + "HandMiddle2"] else { continue }
            let shoulder = wPos[arm], elbow = wPos[fore], wrist = wPos[hand]
            let la = simd_distance(shoulder, elbow), lb = simd_distance(elbow, wrist)
            guard la > 1e-4, lb > 1e-4 else { continue }
            let delta = t.wrist - shoulder
            let dist = min(la + lb - 1e-4, max(abs(la - lb) + 1e-4, simd_length(delta)))
            let axis = unit(delta)
            let pole = Point(t.sign * 0.72, -0.32, -0.62)
            let bendDir = unit(pole - axis * simd_dot(pole, axis))
            let along = (la * la - lb * lb + dist * dist) / (2 * dist)
            let newElbow = shoulder + axis * along + bendDir * sqrt(max(0, la * la - along * along))
            let newWrist = shoulder + axis * dist

            let upperDelta = simd_quatf(from: unit(elbow - shoulder), to: unit(newElbow - shoulder))
            let newUpper = simd_normalize(upperDelta * wRot[arm])
            let movedWristDir = unit(upperDelta.act(wrist - elbow))
            let lowerDelta = simd_quatf(from: movedWristDir, to: unit(newWrist - newElbow))
            let newLower = simd_normalize(lowerDelta * upperDelta * wRot[fore])

            // Aim the palm forward and gently along the thigh slope so fingers rest cleanly on top of the skirt.
            let oldHandRot = simd_normalize(lowerDelta * upperDelta * wRot[hand])
            let curFingerDir = unit(oldHandRot.act(pose[mid].position))
            let wantFingerDir = unit(Point(-t.sign * 0.22, 0.08, 0.97))
            let handDelta = simd_quatf(from: curFingerDir, to: wantFingerDir)
            let newHand = simd_normalize(handDelta * oldHandRot)

            let armParent = bones[arm].parent
            let pRot = armParent >= 0 ? wRot[armParent] : simd_quatf(real: 1, imag: .zero)
            pose[arm].rotation = simd_normalize(pRot.inverse * newUpper)
            pose[fore].rotation = simd_normalize(newUpper.inverse * newLower)
            pose[hand].rotation = simd_normalize(newLower.inverse * newHand)

            // Relax finger curl slightly so fingertips rest on the skirt surface instead of poking downward.
            for finger in ["Index", "Middle", "Ring", "Pinky"] {
                for seg in 1...3 {
                    if let fIdx = map["mixamorig:" + t.side + "Hand" + finger + "\(seg)"] {
                        pose[fIdx].rotation = simd_slerp(character.rest[fIdx].rotation, pose[fIdx].rotation, 0.45)
                    }
                }
            }
        }
    }
}

/// The source fingers are retargeted from several different hands. Work in
/// bind-relative space, keeping all translations and lengths from the rig.
/// Both hands use local +Y along the limb and +X to curl the long fingers.
private struct ArmChain {
    let upper, elbow, wrist: Int
    let digits: [[Int]]
    let forearmAxis, upperAxis: SIMD3<Float>
    let radial: Float

    init?(_ side: String, indices: [String:Int], rest: [Transform]) {
        let name = "mixamorig:" + side
        guard let u = indices[name+"Arm"], let e = indices[name+"ForeArm"],
              let w = indices[name+"Hand"] else { return nil }
        upper=u; elbow=e; wrist=w
        radial = side == "Left" ? -1 : 1
        upperAxis=simd_normalize(rest[e].position)
        forearmAxis=simd_normalize(rest[w].position)
        digits=["Thumb","Index","Middle","Ring","Pinky"].map { finger in
            (1...4).compactMap { indices[name+"Hand"+finger+String($0)] }
        }
    }

    private static let degree = Float.pi / 180
    /// Continuous at the boundary with unit slope, even during a slow hold.
    private func soften(_ a:Float, _ start:Float, _ stop:Float) -> Float {
        let width = stop-start
        return a <= start ? a : start + width*tanh((a-start)/width)
    }

    private func limit(_ a:Float, _ start:Float, _ stop:Float) -> Float {
        a < 0 ? -soften(-a,start,stop) : soften(a,start,stop)
    }

    private func roll(_ q:simd_quatf, around axis:SIMD3<Float>) -> Float {
        let sign:Float = q.real < 0 ? -1 : 1
        return 2 * atan2(sign*simd_dot(q.imag,axis),abs(q.real)) / Self.degree
    }

    // Decompose twist first. Clamping a quaternion's total angle would
    // also change the direction of a supported hand as the palm turns.
    private func bend(_ q:simd_quatf, around axis:SIMD3<Float>, from start:Float, to stop:Float) -> simd_quatf {
        let direction=q.act(axis)
        let cosine=simd_dot(direction,axis)
        guard cosine < cos(start * Self.degree) else { return q }
        let angle=acos(max(-1,cosine)) / Self.degree
        let normal=simd_cross(axis,direction)
        guard simd_length_squared(normal)>1e-10 else { return q }
        let change=(soften(angle,start,stop)-angle)*Self.degree
        return simd_normalize(simd_quatf(angle:change,axis:simd_normalize(normal))*q)
    }

    func fit(_ pose:inout [Transform], rest:[Transform],action:PetAction) {
        // Pass excessive wrist roll to the forearm, then excessive forearm
        // roll to the humerus. Equal and opposite turns about each segment
        // leave joint positions and the world-space palm orientation intact.
        let handBind=rest[wrist].rotation
        let hand=pose[wrist].rotation * handBind.inverse
        let r=roll(hand,around:forearmAxis)
        if abs(r)>25 {
            let turn=simd_quatf(angle:(r-limit(r,25,53))*Self.degree,axis:forearmAxis)
            pose[elbow].rotation=simd_normalize(pose[elbow].rotation*turn)
            pose[wrist].rotation=simd_normalize(turn.inverse*pose[wrist].rotation)
        }
        let spread=pose[wrist].rotation*handBind.inverse
        if simd_dot(forearmAxis,spread.act(forearmAxis)) < cos(66*Self.degree) {
            pose[wrist].rotation=bend(spread,around:forearmAxis,from:66,to:84)*handBind
        }

        let foreBind=rest[elbow].rotation
        let fore=pose[elbow].rotation*foreBind.inverse
        let twist=roll(fore,around:upperAxis)
        if abs(twist)>44 {
            let turn=simd_quatf(angle:(twist-limit(twist,44,74))*Self.degree,axis:upperAxis)
            pose[upper].rotation=simd_normalize(pose[upper].rotation*turn)
            pose[elbow].rotation=simd_normalize(turn.inverse*pose[elbow].rotation)
        }
        let flex=pose[elbow].rotation*foreBind.inverse
        if simd_dot(upperAxis,flex.act(upperAxis)) < cos(135*Self.degree) {
            pose[elbow].rotation=bend(flex,around:upperAxis,from:135,to:146)*foreBind
        }

        guard digits.allSatisfy({$0.count == 4}) else { return }
        // The coin contacts the right thumb, and the index finger aims the shot.
        // Ease only the middle knuckle away as the grip closes. Keep the authored V.
        if radial>0 && (action == .coinToss || action == .coinFlick || action == .peace) {
            if action == .coinFlick {
                let middle=digits[2]
                let curl=abs(pose[middle[1]].rotation.imag.x)
                let angle = -0.14*simd_smoothstep(Float(0.30),0.55,curl)
                pose[middle[0]].rotation *= simd_quatf(angle:angle,axis:SIMD3(1,0,0))
            }
            return
        }
        if action == .sit {
            // The seated hand is fitted to the lap. Separate only the two
            // converging left fingertips, without lifting the palm.
            if radial<0 { pose[digits[4][0]].rotation *= simd_quatf(angle:-0.06,axis:SIMD3(0,0,1)) }
            return
        }
        for (finger,joints) in digits.enumerated() {
            for (k,j) in joints.prefix(3).enumerated() {
                let q=rest[j].rotation.inverse*pose[j].rotation
                let sign:Float = q.real < 0 ? -1 : 1
                let length=simd_length(q.imag)
                // Evaluate near-zero rotations too. A dead band here introduces
                // a discrete jump when a nearly straight finger begins to flex.
                var v=q.imag * (sign*2*atan2(length,abs(q.real))/(max(length,1e-7)*Self.degree))
                let old=v
                if finger == 0 {
                    // Thumb opposition combines flexion, abduction and roll.
                    v.y = k == 0 ? limit(v.y,30,46) : limit(v.y,8,16)
                    if k==0 {
                        v.x = v.x < 0 ? -soften(-v.x,10,24) : soften(v.x,33,53)
                        let opposed = simd_smoothstep(Float(-9),23,v.x)
                        let inward = radial*v.z
                        v.z = radial*(inward < 0 ? -soften(-inward,18,30) : soften(inward,5+opposed*18,13+opposed*22))
                    } else {
                        v.x = v.x < 0 ? -soften(-v.x,8,21) : soften(v.x,34,52)
                        let inward=radial*v.z
                        v.z = radial*(inward < 0 ? -soften(-inward,6,15) : soften(inward,12,25))
                    }
                    let angle=simd_length(v)
                    if angle>65 { v *= soften(angle,65,82)/angle }
                } else {
                    if k == 0 {
                        // Leave the shorter index a little more room over
                        // the thumb webbing when closing a tight fist.
                        v.x = v.x < 0 ? -soften(-v.x,20,32) : soften(v.x,48,finger==1 ? 55:59)
                        // Splay belongs at the knuckles and recedes in a fist.
                        // Keep the outer range for the index and little finger.
                        let fold=simd_smoothstep(Float(8),57,v.x)
                        let lateral = -radial*v.z
                        let sway: Float
                        switch finger {
                        case 1: sway=lateral < 0 ? -soften(-lateral,0,1.3) : soften(lateral,20,28)
                        case 2: sway=limit(lateral,0,2.5)
                        case 3: sway=limit(lateral,0,2.2)
                        default: sway=lateral < 0 ? -soften(-lateral,12,20) : soften(lateral,0,0.8)
                        }
                        v.z = -radial*sway*(1-0.88*fold)
                        // The left little finger converges on the ring finger
                        // even at bind. Just over 2 mm at the fingertip clears it.
                        if finger==4 && radial<0 { v.z -= 4.2*(1-0.12*fold) }
                        v.y = limit(v.y,1,4)*(1-0.65*fold)
                    } else {
                        // Both interphalangeal joints act as hinges. The source
                        // rig leaks as much as 21 degrees of flex into side bend.
                        v.x = v.x < 0 ? -soften(-v.x,8,16) :
                            (k == 1 ? soften(v.x,67,finger==1 ? 77:81) : soften(v.x,38,48))
                        v.y = limit(v.y,0.3,1.6)
                        v.z = limit(v.z,0.5,1.65)
                    }
                }
                guard old != v else { continue }
                let angle=simd_length(v)
                guard angle>1e-6 else { pose[j].rotation=rest[j].rotation; continue }
                pose[j].rotation=simd_normalize(rest[j].rotation*simd_quatf(angle:angle*Self.degree,axis:v/angle))
            }
        }
        clearThumb(&pose)
    }

    // Compare each phalanx midpoint and endpoint in cylindrical coordinates
    // about the thumb base. Only samples on the same swept arc can touch.
    // Rotate the whole thumb once, keeping its curl and all bone lengths.
    // Distances are in the rig's wrist-local centimetres. The padded contact
    // radius includes the skin and the space between adjacent samples.
    private func clearThumb(_ pose: inout [Transform]) {
        typealias V=SIMD3<Float>
        let root=digits[0][0]
        let pivot=pose[root].position
        let out=V(radial*0.8,0,0.6), forward=V(0,1,0)
        let axis=simd_cross(forward,out)
        func polar(_ p:V)->V {
            let x=simd_dot(p,out), y=p.y
            return V(hypot(x,y),simd_dot(p,axis),atan2(x,y))
        }
        func samples(_ ids:[Int], _ body:(V)->Void) {
            var q=simd_quatf(real:1,imag:.zero)
            var p=pose[ids[0]].position-pivot
            for k in 0..<3 {
                q=q*pose[ids[k]].rotation
                let bone=q.act(pose[ids[k+1]].position)
                body(p+bone*0.5)
                p+=bone
                body(p)
            }
        }
        var thumb=[V]()
        thumb.reserveCapacity(6)
        samples(digits[0]) { p in thumb.append(polar(p)) }
        var push:Float=0
        for chain in digits[1...3] {
            samples(chain) { p in
                let a=polar(p)
                // The first midpoint is still inside the palm.
                for b in thumb.dropFirst() {
                    let d2=(b.x-a.x)*(b.x-a.x)+(b.y-a.y)*(b.y-a.y)
                    guard d2<3.24 else {continue}
                    let angle=a.z-b.z+1.19/max(1.4,b.x)
                    push=max(push,angle*(1-simd_smoothstep(Float(0.5),3.24,d2)))
                }
            }
        }
        if push>0 {
            let q=simd_quatf(angle:soften(push,0.62,0.96),axis:axis)
            pose[root].rotation=simd_normalize(q*pose[root].rotation)
        }
    }
}
