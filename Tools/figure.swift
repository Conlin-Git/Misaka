// Bake the built-in figure only. Input is the pristine rig copied by build.sh.
import Foundation
import simd

struct Joint: Codable {
    let name:String, parent:Int
    var rest:[Float], inverse:[Float]
}
struct Clip: Codable { let name:String; var offset:Int, frames:Int; var lift:[Float]?; var releaseFrame: Int?; var launch: [Float]? }
struct Mesh: Codable { let name:String, vertices:Int, triangles:Int; var liningTriangles: Int? }
struct Rig: Codable { var bones:[Joint]; var clips:[Clip]; var meshes:[Mesh] }
struct FlickSecondary: Decodable { let releaseFrame: Int; let frames: [[[Float]]] }
let folder=URL(fileURLWithPath:CommandLine.arguments[1])
func file(_ name:String)->URL {folder.appendingPathComponent(name)}
func floats(_ name:String)throws->[Float] {
    try Data(contentsOf:file(name)).withUnsafeBytes {Array($0.bindMemory(to:Float.self))}
}
func write(_ values:[Float],_ name:String)throws {
    try values.withUnsafeBytes {try Data($0).write(to:file(name),options:.atomic)}
}
func meshValues<T>(_ name: String, as type: T.Type) throws -> [T] {
    try Data(contentsOf:file(name)).withUnsafeBytes { Array($0.bindMemory(to:type)) }
}
func vec(_ a:[Float],_ i:Int)->SIMD3<Float> {SIMD3(a[i],a[i+1],a[i+2])}
func put(_ v:SIMD3<Float>,_ a:inout [Float],_ i:Int){a[i]=v.x;a[i+1]=v.y;a[i+2]=v.z}
func matrix(_ a:[Float])->simd_float4x4 {a.withUnsafeBytes{$0.loadUnaligned(as:simd_float4x4.self)}}
func trs(_ a:[Float],_ i:Int)->simd_float4x4 {
    let q=simd_quatf(ix:a[i+3],iy:a[i+4],iz:a[i+5],r:a[i+6])
    var m=simd_float4x4(simd_normalize(q))
    for k in 0..<3 {m[k] *= a[i+7+k]}
    m[3]=SIMD4(vec(a,i),1);return m
}
var rig=try JSONDecoder().decode(Rig.self,from:Data(contentsOf:file("pet.json")))
let joints=rig.bones, count=joints.count
let indices=Dictionary(uniqueKeysWithValues:joints.indices.map{(joints[$0].name,$0)})
func joint(_ role:String)->Int {indices["mixamorig:"+role]!}
let hips=joint("Hips"), coin=indices["Coin_Prop"]!, seat=indices["Seat_Prop"]!
let bind=joints.map {matrix($0.inverse).inverse}
struct Registration: Decodable {
    let vertices: Int
    let triangles: Int
    let positions: [[Float]]
}
// Joint positions come from the Mixamo skin fitted to the regenerated model.
// The existing clips keep their canonical joint axes and prop channels.
let registration = try JSONDecoder().decode(Registration.self, from: Data(contentsOf: file("registration.json")))
precondition(registration.positions.count == joints.count && registration.positions.allSatisfy { $0.count == 3 })
guard let body = rig.meshes.firstIndex(where: { $0.name == "character" }) else { fatalError("缺少美琴网格") }
rig.meshes[body] = Mesh(name:"character", vertices:registration.vertices, triangles:registration.triangles)
let fitted = registration.positions.map { vec($0, 0) }
var raw=try floats("character.vertex")
precondition(raw.count == registration.vertices * 8)
let ys=stride(from:1,to:raw.count,by:8).map{raw[$0]}
let sole=ys.min()!, crown=ys.max()!, height=crown-sole
let hipY=fitted[hips].y, ankle=fitted[joint("LeftFoot")].y, thigh=fitted[joint("LeftUpLeg")].y
let knees = [fitted[joint("RightLeg")],fitted[joint("LeftLeg")]]
let targetHip=sole+height*(sqrt(Float(5))-1)/2
let scale=(crown-targetHip)/(crown-hipY), extra=height*(1-scale)
func shape(_ point:SIMD3<Float>)->SIMD3<Float> {
    var p=point*scale
    p.y += sole*(1-scale)+extra*max(0,min(1,(point.y-ankle)/(thigh-ankle)))
    return p
}
var verts=raw
for i in stride(from:0,to:verts.count,by:8) {
    let p=vec(raw,i)
    var shaped=shape(p)
    // Give the leather vamp and toe a readable silhouette below the sock cuff.
    let cuff=max(0,min(1,(ankle-p.y)/0.025))
    let foot=fitted[joint(p.x>0 ? "LeftFoot":"RightFoot")]
    shaped.x += (p.x-foot.x)*0.12*cuff
    shaped.z += (p.z-foot.z)*0.18*cuff
    shaped.y += 0.16*min(max(0,p.y-sole),0.045)*cuff
    let knee = knees[p.x < 0 ? 0 : 1]
    let kneeDistance = max(0,1-abs(p.y-knee.y)/0.088)
    let kneeVolume = kneeDistance*kneeDistance*(3-2*kneeDistance)
    // Keep some volume around the kneecap when the two bone transforms blend.
    shaped.x += (p.x-knee.x)*0.19*scale*kneeVolume
    shaped.z += (p.z-knee.z)*0.17*scale*kneeVolume
    put(shaped,&verts,i)
    let stretch=(p.y>ankle && p.y<thigh) ? scale+extra/(thigh-ankle):scale
    let n=vec(raw,i+3)
    put(simd_normalize(SIMD3(n.x/(scale*(1+0.19*kneeVolume)),n.y/stretch,n.z/(scale*(1+0.17*kneeVolume)))),&verts,i+3)
}
func smoothPelvisSeams(_ weights: inout [Float], _ boneIDs: inout [UInt16]) {
    // The original mesh joins the skirt and skin at several points. Average
    // coincident and nearby vertices in bind space, including across UV seams.
    typealias Influences = [UInt16:Float]
    var field = [SIMD3<Int32>:Influences]()
    func corners(near position: SIMD3<Float>) -> [(SIMD3<Int32>,Float)] {
        let cell = position/0.013
        let low = SIMD3<Int32>(cell.rounded(.down))
        let fraction = cell-SIMD3<Float>(low)
        var result = [(SIMD3<Int32>,Float)]()
        for x in 0...1 {
            for y in 0...1 {
                for z in 0...1 {
                    let weight = (x == 0 ? 1-fraction.x : fraction.x) *
                                 (y == 0 ? 1-fraction.y : fraction.y) *
                                 (z == 0 ? 1-fraction.z : fraction.z)
                    result.append((low &+ SIMD3(Int32(x),Int32(y),Int32(z)),weight))
                }
            }
        }
        return result
    }
    let region = (0..<registration.vertices).filter {
        let p = vec(verts,$0*8)
        return p.y > 0.568 && p.y < 0.731 && abs(p.x) < 0.135
    }
    for index in region {
        let points = corners(near:vec(verts,index*8))
        for (cell, fraction) in points where fraction > 0 {
            for i in index*4..<index*4+4 where weights[i] > 0 {
                field[cell,default:[:]][boneIDs[i],default:0] += weights[i]*fraction
            }
        }
    }
    for (cell, influences) in field {
        // Sum in bone order: dictionary order changes every run and would change the rounding.
        let total = influences.keys.sorted().reduce(Float(0)) { $0+influences[$1]! }
        field[cell] = influences.mapValues { $0/total }
    }
    for index in region {
        let p = vec(verts,index*8)
        let t = min(1,(p.y-0.568)/0.027,(0.731-p.y)/0.029,(0.135-abs(p.x))/0.018)
        let amount = t*t*(3-2*t)
        var blended = Influences()
        for (cell, fraction) in corners(near:p) where fraction > 0 {
            for (bone, weight) in field[cell] ?? [:] { blended[bone,default:0] += weight*fraction*amount }
        }
        for i in index*4..<index*4+4 where weights[i] > 0 {
            blended[boneIDs[i],default:0] += weights[i]*(1-amount)
        }
        let ranked = blended.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }.prefix(4)
        let total = ranked.reduce(Float(0)) { $0+$1.value }
        for (slot, entry) in ranked.enumerated() {
            boneIDs[index*4+slot] = entry.key
            weights[index*4+slot] = entry.value/total
        }
        for slot in ranked.count..<4 { weights[index*4+slot] = 0; boneIDs[index*4+slot] = 0 }
    }
}

// Partition the original surface into the uniform and white lining. Both
// materials share the same skinned vertices along the leg openings.
func bakeSkirtLining() throws {
    let faces = try meshValues("character.tri", as: UInt32.self)
    var weights = try floats("character.weight")
    var boneIDs = try meshValues("character.bone", as: UInt16.self)
    let bodyJoints = Set(["Spine", "Hips", "LeftUpLeg", "RightUpLeg"].map(joint))
    let skirtJoints = Set(joints.indices.filter { joints[$0].name.hasPrefix("Skirt") })
    var uniform = [UInt32](), lining = [UInt32]()
    var cutEdges = [SIMD2<UInt32>: UInt32]()
    let limits: [Float] = (0..<registration.vertices).map { i in
        let p = vec(verts,i*8), slots = i*4..<i*4+4
        guard p.y > 0.59, p.y < 0.72, abs(p.x) < 0.115 else { return -0.03 }
        let skirt = slots.filter { skirtJoints.contains(Int(boneIDs[$0])) }.reduce(Float(0)) { $0+weights[$1] }
        let body = slots.filter { bodyJoints.contains(Int(boneIDs[$0])) }.reduce(Float(0)) { $0+weights[$1] }
        let back = min(1,max(0,(0.006-p.z)/0.049))
        let legOpening = 0.614 - back*0.008 + abs(p.x)*(0.67-back*0.19)
        return min(p.y-legOpening,0.684-p.y,0.102-abs(p.x),0.27-skirt,body-0.59)
    }
    smoothPelvisSeams(&weights,&boneIDs)
    func cut(_ first: UInt32, _ second: UInt32) -> UInt32 {
        let edge = SIMD2(min(first,second),max(first,second))
        if let index = cutEdges[edge] { return index }
        let a = Int(edge.x), b = Int(edge.y)
        let t = limits[a]/(limits[a]-limits[b])
        let index = UInt32(verts.count/8)
        cutEdges[edge] = index
        for c in 0..<8 {
            verts.append(verts[a*8+c]+(verts[b*8+c]-verts[a*8+c])*t)
            raw.append(raw[a*8+c]+(raw[b*8+c]-raw[a*8+c])*t)
        }
        var influences = [UInt16:Float]()
        for (vertex, factor) in [(a,1-t),(b,t)] {
            for slot in vertex*4..<vertex*4+4 where weights[slot] > 0 {
                influences[boneIDs[slot],default:0] += weights[slot]*factor
            }
        }
        let ranked = influences.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }.prefix(4)
        let total = ranked.reduce(Float(0)) { $0+$1.value }
        for (id, weight) in ranked {
            boneIDs.append(id)
            weights.append(weight/total)
        }
        boneIDs += Array(repeating:0,count:4-ranked.count)
        weights += Array(repeating:0,count:4-ranked.count)
        return index
    }
    func triangulate(_ polygon: [UInt32], into faces: inout [UInt32]) {
        guard polygon.count >= 3 else { return }
        for k in 1..<(polygon.count-1) { faces += [polygon[0],polygon[k],polygon[k+1]] }
    }
    for start in stride(from:0,to:faces.count,by:3) {
        let corners = faces[start..<start+3]
        let covered = corners.filter { limits[Int($0)] > 0 }.count
        if covered == 0 { uniform += corners; continue }
        if covered == 3 { lining += corners; continue }
        var inside = [UInt32](), outside = [UInt32]()
        for i in 0..<3 {
            let a = faces[start+i], b = faces[start+(i+1)%3]
            let covered = limits[Int(a)] > 0
            if covered { inside.append(a) } else { outside.append(a) }
            if covered != (limits[Int(b)] > 0) {
                let boundary = cut(a,b)
                inside.append(boundary)
                outside.append(boundary)
            }
        }
        triangulate(inside,into:&lining)
        triangulate(outside,into:&uniform)
    }
    precondition(!lining.isEmpty)
    try write(raw,"character.vertex")
    try write(verts,"character.figure")
    try write(weights,"character.weight")
    try boneIDs.withUnsafeBytes { try Data($0).write(to:file("character.bone"),options:.atomic) }
    try uniform.withUnsafeBytes { try Data($0).write(to:file("character.tri"),options:.atomic) }
    try lining.withUnsafeBytes { try Data($0).write(to:file("character-lining.tri"),options:.atomic) }
    rig.meshes[body] = Mesh(name:"character",vertices:verts.count/8,triangles:uniform.count/3,liningTriangles:lining.count/3)
}
try bakeSkirtLining()

var token=try floats("coin.vertex")
var coinCenter = SIMD3<Float>.zero
for i in stride(from:0,to:token.count,by:8) {
    let point = shape(vec(token,i))
    put(point,&token,i)
    coinCenter += point
}
coinCenter /= Float(token.count/8)
try write(token,"coin.vertex")
let newBind = bind.indices.map { index -> simd_float4x4 in
    var result = bind[index]
    // Centre the coin's pivot so interpolating its spin cannot bend the trajectory.
    result[3] = SIMD4(index == coin ? coinCenter : shape(fitted[index]), 1)
    return result
}
var shifts=[SIMD3<Float>]()
for i in joints.indices {
    let parent=joints[i].parent
    let local=parent<0 ? newBind[i]:newBind[parent].inverse*newBind[i]
    let t=SIMD3(local[3].x,local[3].y,local[3].z)
    shifts.append(t-vec(joints[i].rest,0)*scale)
    put(t,&rig.bones[i].rest,0)
    var inv=newBind[i].inverse
    rig.bones[i].inverse=withUnsafeBytes(of:&inv){Array($0.bindMemory(to:Float.self))}
}
var chair=try floats("chair.vertex")
for i in stride(from:0,to:chair.count,by:8) {put(vec(chair,i)*scale,&chair,i)}
// Lift the seat rails toward the fitted pelvis, leaving the feet and backrest in place.
for i in stride(from:0,to:chair.count,by:8) {
    let height = chair[i+1]/scale
    let rise = min(1,max(0,height/0.266),max(0,(0.44-height)/0.14))
    chair[i+1] += 0.024*rise
}
try write(chair,"chair.vertex")

let supports=["LeftFoot","RightFoot","LeftToeBase","RightToeBase","LeftToe_End","RightToe_End"].map(joint)
var chain=Set(supports)
for i in supports {var p=joints[i].parent;while p>=0 {chain.insert(p);p=joints[p].parent}}
let legs=chain.sorted()
func rotation(of m: simd_float4x4) -> simd_quatf {
    func axis(_ v: SIMD4<Float>) -> SIMD3<Float> { simd_normalize(SIMD3(v.x,v.y,v.z)) }
    return simd_quatf(simd_float3x3(columns:(axis(m[0]),axis(m[1]),axis(m[2]))))
}
func turnJoint(_ index: Int, by turn: simd_quatf, world: [simd_float4x4], values: inout [Float], base: Int) {
    let parent = joints[index].parent
    let p = parent < 0 ? simd_quatf(real:1,imag:.zero) : rotation(of:world[parent])
    let q = simd_normalize(p.inverse * turn * rotation(of:world[index])).vector
    for c in 0..<4 { values[base+index*10+3+c] = q[c] }
}
// Author the held pose on the fitted skeleton. Directions are in character
// space (+X is her left, +Z is forward), measured from the crossed-stance FBX.
func bakePeace(_ values: inout [Float], _ clip: Clip) {
    let stride = count * 10
    let middle = clip.offset + (clip.frames / 2) * stride
    var pose = Array(values[middle..<middle+stride])
    var world = Array(repeating: matrix_identity_float4x4, count: count)
    func worldPoint(_ role: String) -> SIMD3<Float> {
        let p = world[joint(role)][3]
        return SIMD3(p.x, p.y, p.z)
    }
    func updateWorld() {
        for i in joints.indices {
            let local = trs(pose, i * 10), parent = joints[i].parent
            world[i] = parent < 0 ? local : world[parent] * local
        }
    }
    func orientation(_ m: simd_float4x4) -> simd_quatf {
        // The Mixamo root carries a centimetre-to-metre scale.
        func axis(_ column: SIMD4<Float>) -> SIMD3<Float> {
            simd_normalize(SIMD3(column.x, column.y, column.z))
        }
        return simd_quatf(simd_float3x3(columns: (axis(m[0]), axis(m[1]), axis(m[2]))))
    }
    func turn(_ i: Int, _ rotation: simd_quatf) {
        let parent = joints[i].parent
        let parentRotation = parent < 0 ? simd_quatf(real: 1, imag: .zero) : orientation(world[parent])
        let local = simd_normalize(parentRotation.inverse * rotation * orientation(world[i])).vector
        for c in 0..<4 { pose[i*10+3+c] = local[c] }
        updateWorld()
    }
    func aim(_ role: String, _ child: String, _ direction: SIMD3<Float>) {
        let from = simd_normalize(worldPoint(child) - worldPoint(role))
        turn(joint(role), simd_quatf(from: from, to: simd_normalize(direction)))
    }
    func palm(_ side: String, along: SIMD3<Float>, across: SIMD3<Float>) {
        let hand = side + "Hand", axis = simd_normalize(along)
        aim(hand, hand + "Middle1", axis)
        let width = worldPoint(hand + "Index1") - worldPoint(hand + "Pinky1")
        let a = simd_normalize(width - axis * simd_dot(width, axis))
        let b = simd_normalize(across - axis * simd_dot(across, axis))
        turn(joint(hand), simd_quatf(angle: atan2(simd_dot(axis, simd_cross(a,b)), simd_dot(a,b)), axis: axis))
    }

    updateWorld()
    aim("RightArm", "RightForeArm", [-0.052,-0.141,0.012])
    aim("RightForeArm", "RightHand", [-0.074,0.088,0.012])
    palm("Right", along: [-0.70,0.68,0.18], across: [0.70,0.70,0.08])
    aim("RightHandIndex1", "RightHandIndex2", [-0.41,0.90,0.12])
    aim("RightHandMiddle1", "RightHandMiddle2", [-0.73,0.67,0.09])
    aim("LeftArm", "LeftForeArm", [0.100,-0.100,-0.024])
    aim("LeftForeArm", "LeftHand", [-0.073,-0.076,0.052])
    palm("Left", along: [-0.05,-0.97,-0.24], across: [-0.32,-0.30,0.88])
    for finger in ["Index", "Middle", "Ring", "Pinky"] {
        let name = "LeftHand" + finger
        aim(name+"1", name+"2", [-0.16,-0.90,-0.41])
        aim(name+"2", name+"3", [-0.27,-0.63,-0.71])
        aim(name+"3", name+"4", [-0.31,-0.36,-0.88])
    }

    // The supporting knee stays under the hip. The rear knee is beside it
    // in front view, with the bent calf and raised heel visible in profile.
    aim("RightUpLeg", "RightLeg", [0.028,-0.30,0.025])
    aim("RightLeg", "RightFoot", [0.035,-0.32,0.037])
    aim("LeftUpLeg", "LeftLeg", [-0.013,-0.30,0.008])
    aim("LeftLeg", "LeftFoot", [-0.037,-0.29,-0.14])
    for side in ["Right", "Left"] {
        let foot = joint(side+"Foot")
        let pitch: Float = side == "Left" ? 0.58 : 0
        let footRotation = simd_quatf(angle: pitch, axis: SIMD3(1,0,0)) * orientation(newBind[foot])
        turn(foot, footRotation * orientation(world[foot]).inverse)
        let toe = joint(side+"ToeBase")
        let toeRotation = orientation(newBind[toe])
        turn(toe, toeRotation * orientation(world[toe]).inverse)
    }
    let restToe = newBind[joint("RightToeBase")][3].y
    pose[hips*10+1] += restToe - worldPoint("RightToeBase").y

    // Player handles entering and leaving. Pinning loops breathing only,
    // so neither hand drops and neither foot takes the step a second time.
    let chest = joint("Spine2") * 10 + 3
    let resting = simd_quatf(vector: SIMD4(pose[chest],pose[chest+1],pose[chest+2],pose[chest+3]))
    for frame in 0..<clip.frames {
        let offset = clip.offset + frame * stride
        values.replaceSubrange(offset..<offset+stride, with: pose)
        let phase = 2 * Float.pi * Float(frame) / Float(clip.frames-1)
        let breath = simd_quatf(angle: 0.008 * sin(phase), axis: SIMD3(1,0,0))
        let rotation = (resting * breath).vector
        for c in 0..<4 { values[offset+chest+c] = rotation[c] }
    }
}
func fitMovingSkirt(_ guides: [Int], running: Bool, wideStance: Bool = false, world: [simd_float4x4], values: inout [Float], base: Int) {
    let pelvis = rotation(of:world[hips]) * rotation(of:newBind[hips]).inverse
    func thigh(_ side: String) -> SIMD3<Float> {
        let line = world[joint(side+"Leg")][3] - world[joint(side+"UpLeg")][3]
        return pelvis.inverse.act(simd_normalize(SIMD3(line.x,line.y,line.z)))
    }
    let left = thigh("Left"), right = thigh("Right")
    for i in guides {
        let name = joints[i].name
        let front = name.hasPrefix("SkirtFollow_")
        let leg = name.contains("Left") ? left : (name.contains("Right") ? right : (left+right)*0.5)
        // Let the pleats follow the thigh without twisting the skirt with its entire rotation.
        let forward = front ? max(0,leg.z) : min(0,leg.z)
        let strideLift = running && front ? max(0,forward-0.54) : 0
        let bend = simd_quatf(angle:-0.72*forward-0.64*strideLift,axis:SIMD3(1,0,0))
        // A wide squat spreads the thighs further than this flare follows; open the skirt the rest of the way.
        let spread = wideStance ? (leg.x < 0 ? -1 : 1)*1.6*max(0,abs(leg.x)-0.4) : 0
        let flare = simd_quatf(angle:0.42*leg.x+spread,axis:SIMD3(0,0,1))
        let desired = pelvis * flare * bend * rotation(of:newBind[i])
        let parent = joints[i].parent
        let local = simd_normalize(rotation(of:world[parent]).inverse * desired).vector
        for c in 0..<4 { values[base+i*10+3+c] = local[c] }
        let lift = pelvis.act(SIMD3<Float>(0,0.015*abs(forward),0.031*forward+0.045*strideLift))
        let point = world[hips][3] + SIMD4(lift,0)
        let position = world[parent].inverse * point
        put(SIMD3(position.x,position.y,position.z),&values,base+i*10)
    }
}
func clearMotionContacts(_ clip: Clip, frame: Int, world: [simd_float4x4], values: inout [Float], base: Int) -> Bool {
    func envelope(_ center: Int, radius: Int) -> Float {
        let t = max(0,1-Float(abs(frame-center))/Float(radius))
        return t*t*(3-2*t)
    }
    func point(_ i: Int) -> SIMD3<Float> {
        let p = world[i][3]
        return SIMD3(p.x,p.y,p.z)
    }
    func adjustLimb(_ jointIndex: Int, tip: Int, turn: simd_quatf) {
        turnJoint(jointIndex,by:turn,world:world,values:&values,base:base)
        let parent = rotation(of:world[joints[tip].parent])
        let local = simd_normalize(parent.inverse*turn.inverse*rotation(of:world[tip])).vector
        for c in 0..<4 { values[base+tip*10+3+c] = local[c] }
    }
    func redirect(_ jointIndex: Int, tip: Int, offset: SIMD3<Float>) {
        let direction = point(tip)-point(jointIndex)
        let turn = simd_quatf(from:simd_normalize(direction),to:simd_normalize(direction+offset))
        adjustLimb(jointIndex,tip:tip,turn:turn)
    }
    let pelvis = rotation(of:world[hips]) * rotation(of:newBind[hips]).inverse
    func lowerHighSteps(angle: Float = 0.15, running: Bool = false) -> Bool {
        var adjusted = false
        for side in ["Left","Right"] {
            let thigh=joint(side+"UpLeg"), knee=joint(side+"Leg"), foot=joint(side+"Foot")
            let support=joint((side == "Left" ? "Right" : "Left")+"ToeBase")
            let footHeight=point(joint(side+"ToeBase")).y
            let lift=running ? footHeight : footHeight-point(support).y
            let forward=pelvis.inverse.act(simd_normalize(point(knee)-point(thigh))).z
            let t=min(1,max(0,(forward-0.64)/0.22),max(0,(lift-0.04)/0.075))
            guard t > 0 else { continue }
            let turn=simd_quatf(angle:angle*t*t*(3-2*t),axis:pelvis.act(SIMD3(1,0,0)))
            adjustLimb(thigh,tip:foot,turn:turn)
            adjusted=true
        }
        return adjusted
    }
    switch clip.name {
    case "Run":
        return lowerHighSteps(angle:0.25,running:true)
    case "Belly_Dance":
        // Clear the hair during the overhead sweep and the support foot on the turn.
        let sweep = envelope(427,radius:10)
        if sweep > 0 {
            let head = rotation(of:world[joint("Head")]) * rotation(of:newBind[joint("Head")]).inverse
            redirect(joint("RightForeArm"),tip:joint("RightHand"),offset:head.act(SIMD3(-0.045,0.012,0.012))*sweep)
        }
        let rightStep = max(0.043*envelope(409,radius:8),0.066*envelope(506,radius:9))
        let leftStep = max(0.043*envelope(11,radius:8),0.023*envelope(43,radius:7),
                           0.021*envelope(430,radius:6),0.046*envelope(543,radius:8))
        if rightStep > 0 {
            redirect(joint("RightUpLeg"),tip:joint("RightFoot"),offset:pelvis.act(SIMD3(-rightStep,0,0)))
        }
        if leftStep > 0 {
            redirect(joint("LeftUpLeg"),tip:joint("LeftFoot"),offset:pelvis.act(SIMD3(leftStep,0,0)))
        }
        if rightStep > 0 || leftStep > 0 { return true }
        return lowerHighSteps()
    case "Bboy_Hip_Hop_Move":
        return lowerHighSteps()
    case "Arms_Hip_Hop_Dance":
        let crossStep = envelope(449,radius:10)
        if crossStep > 0 {
            redirect(joint("LeftUpLeg"),tip:joint("LeftFoot"),offset:pelvis.act(SIMD3(0.074,0,0))*crossStep)
        }
        return crossStep > 0
    default:
        return false
    }
}
func relaxCrossedKnee(world: [simd_float4x4], values: inout [Float], base: Int) {
    let thigh = joint("LeftUpLeg"), knee = joint("LeftLeg"), foot = joint("LeftFoot")
    func point(_ i: Int) -> SIMD3<Float> {
        let v = world[i][3]
        return SIMD3(v.x,v.y,v.z)
    }
    let upper = point(knee)-point(thigh), lower = point(foot)-point(knee)
    let axis = simd_normalize(simd_cross(lower,upper))
    // Straighten the suspended leg slightly while keeping the shoe orientation.
    let correction = simd_quatf(angle:0.13,axis:axis)
    turnJoint(knee,by:correction,world:world,values:&values,base:base)
    let parent = rotation(of:world[knee])
    let original = rotation(of:world[foot])
    let local = simd_normalize(parent.inverse*correction.inverse*original).vector
    for c in 0..<4 { values[base+foot*10+3+c] = local[c] }
}
func bake(_ values:inout [Float],_ clip:Clip, supplementalDance: Bool = false) {
    var oldWorld=Array(repeating:matrix_identity_float4x4,count:count),newWorld=oldWorld
    var clearance=[Float]()
    let cloth = joints.indices.filter { joints[$0].name.hasPrefix("SkirtFollow_") || joints[$0].name.hasPrefix("SkirtBack_") }
    let seated = clip.name == "SideSit"
    let dancing = ["Chicken_Dance","Belly_Dance","Bboy_Hip_Hop_Move","Arms_Hip_Hop_Dance"].contains(clip.name)
    let running = clip.name == "Run"
    let movingSkirt = dancing || running || supplementalDance
    let floorSupports = supplementalDance ? supports + ["LeftHand","RightHand","LeftHandMiddle4","RightHandMiddle4",
        "LeftForeArm","RightForeArm","LeftLeg","RightLeg","HeadTop_End"].map(joint) : supports
    let adjustsHair = clip.name == "HairBrush"
    let evaluated = !seated && !adjustsHair && !movingSkirt ? legs : Array(joints.indices)
    var runLifts=[Float]()
    for frame in 0..<clip.frames {
        let base=clip.offset+frame*count*10
        for i in evaluated {
            let p=joints[i].parent, local=trs(values,base+i*10)
            oldWorld[i]=p<0 ? local:oldWorld[p]*local
        }
        for i in joints.indices {
            let k=base+i*10
            put(vec(values,k)*scale+shifts[i],&values,k)
        }
        for i in evaluated {
            let p=joints[i].parent,local=trs(values,base+i*10)
            newWorld[i]=p<0 ? local:newWorld[p]*local
        }
        // The run lowers its high steps below. Grounding on that lowered foot would hoist the whole body
        // for a frame or two each stride, so the run keeps the floor contact of the fitted source pose.
        let fittedLow=floorSupports.map{newWorld[$0][3].y}.min()!
        if seated {
            for i in cloth {
                let offset = oldWorld[i][3] - oldWorld[hips][3]
                var point = newWorld[hips][3] + offset * scale
                let front = joints[i].name.hasPrefix("SkirtFollow_")
                point += front ? SIMD4<Float>(0,0.030,0.040,0) : SIMD4<Float>(0,0.009,0.010,0)
                // The fitted skirt needs room across both thighs in the crossed pose.
                let current = rotation(of:newWorld[i])
                let bindRotation = rotation(of:newBind[i])
                let across = current.inverse.act(SIMD3<Float>(1,0,0))
                let axis = bindRotation.inverse.act(SIMD3<Float>(1,0,0))
                let slot = base+i*10+7
                for c in 0..<3 { values[slot+c] *= 1 + 0.1*abs(axis[c]*across[c]) }
                let tilt = simd_quatf(angle:front ? -0.15 : -0.07,axis:SIMD3(1,0,0))
                turnJoint(i,by:tilt,world:newWorld,values:&values,base:base)
                let local = newWorld[joints[i].parent].inverse * point
                put(SIMD3(local.x,local.y,local.z),&values,base+i*10)
            }
        }
        if movingSkirt {
            if clearMotionContacts(clip,frame:frame,world:newWorld,values:&values,base:base) {
                for i in evaluated {
                    let p=joints[i].parent, local=trs(values,base+i*10)
                    newWorld[i]=p<0 ? local:newWorld[p]*local
                }
            }
            fitMovingSkirt(cloth,running:running,wideStance:clip.name == "Dancing_Twerk",world:newWorld,values:&values,base:base)
        }
        if seated { relaxCrossedKnee(world:newWorld,values:&values,base:base) }
        if adjustsHair {
            let phase = Float(frame)/Float(clip.frames-1)
            let approach = max(0,min(1,(phase-0.19)/0.20,(0.79-phase)/0.18))
            let amount = approach*approach*(3-2*approach)
            let turn = simd_quatf(angle:0.22*amount,axis:SIMD3(0,0,1))
            turnJoint(joint("RightForeArm"),by:turn,world:newWorld,values:&values,base:base)
        }
        // Retain the source clip's foot contact and jump height, even with bent knees.
        let low=floorSupports.map{oldWorld[$0][3].y}.min()!
        let lift=low*scale-(running ? fittedLow : floorSupports.map{newWorld[$0][3].y}.min()!)
        if clip.name=="Jump" {clearance.append(low)}
        if running {runLifts.append(lift)}
        values[base+hips*10+1]+=lift
        values[base+coin*10+1]+=lift
        if seated {
            // Feet of the chair stay grounded; its seat follows the seated pelvis.
            values[base+seat*10+8] *= 1+(extra+lift)/(0.28*scale)
        }
    }
    if running && runLifts.count > 2 {
        // Both feet leave the floor mid-stride, so the per-frame contact jitters. Smooth it around the loop;
        // the hips then keep the even bob of the source run. The last frame repeats the first.
        let cycle=runLifts.count-1
        let weights:[Float]=[1,4,6,4,1]
        for frame in 0..<runLifts.count {
            var sum:Float=0
            for (k,w) in weights.enumerated() { sum+=w*runLifts[((frame%cycle)+k-2+cycle)%cycle] }
            let delta=sum/16-runLifts[frame]
            let base=clip.offset+frame*count*10
            values[base+hips*10+1]+=delta
            values[base+coin*10+1]+=delta
        }
    }
    if clip.name == "CrossPeace" { bakePeace(&values, clip) }
    if let low=clearance.min(),let high=clearance.max(),high>low,
       let index=rig.clips.firstIndex(where:{$0.name==clip.name}) {
        rig.clips[index].lift=clearance.map{($0-low)/(high-low)}
    }
}
// Compose the toss after both source clips have been fitted. Keep its entire
// throwing arm, including the thumb flick and the closing fingers on the catch.
func bakeToss(_ values: inout [Float], stance: Clip, toss: Clip) {
    let stride = count * 10
    let shoulder = joint("RightShoulder"), arm = joint("RightArm"), thumb = joint("RightHandThumb4")
    var throwing = Set([shoulder])
    for i in joints.indices where throwing.contains(joints[i].parent) { throwing.insert(i) }
    let body = joints.indices.filter { !throwing.contains($0) && $0 != coin }
    let release = Int((Float(toss.frames-1) * 0.30).rounded())
    let caught = Int((Float(toss.frames-1) * 0.77).rounded())
    let openArm = simd_quatf(angle: 0.20, axis: SIMD3(0,0,1)) *
                  simd_quatf(angle: -0.48, axis: SIMD3(0,1,0))
    let presentForearm = simd_quatf(angle: -0.6, axis: SIMD3(0,0,1)) *
                         simd_quatf(angle: -0.90, axis: SIMD3(0,1,0))
    let adjustments = [arm: openArm, joint("RightForeArm"): presentForearm]
    var handContacts: [SIMD3<Float>] = []
    var world = Array(repeating: matrix_identity_float4x4, count: count)
    var orientations = Array(repeating: simd_quatf(real: 1, imag: .zero), count: count)
    for frame in 0..<toss.frames {
        let base = toss.offset + frame * stride
        let stanceFrame = frame * (stance.frames-1) / (toss.frames-1)
        for i in body {
            let source = stance.offset + stanceFrame * stride + i*10
            let target = base + i*10
            for k in 0..<10 { values[target+k] = values[source+k] }
        }
        for i in joints.indices {
            let k = base+i*10, parent = joints[i].parent
            let rotation = simd_quatf(ix: values[k+3], iy: values[k+4], iz: values[k+5], r: values[k+6])
            let parentRotation = parent < 0 ? simd_quatf(real: 1, imag: .zero) : orientations[parent]
            var localRotation = rotation
            if let adjustment = adjustments[i] {
                localRotation = simd_normalize(parentRotation.inverse * adjustment * parentRotation * rotation)
                for c in 0..<4 { values[k+3+c] = localRotation.vector[c] }
            }
            orientations[i] = parentRotation * localRotation
            let local = trs(values,k)
            world[i] = parent < 0 ? local : world[parent] * local
        }
        let tip = world[thumb][3]
        handContacts.append(SIMD3(tip.x, tip.y+0.004, tip.z))
    }

    precondition(joints[coin].parent < 0)
    for frame in 0..<toss.frames {
        let k = toss.offset + frame*stride + coin*10
        let t = max(0, min(1, Float(frame-release)/Float(caught-release)))
        var position = handContacts[frame]
        if frame > release && frame < caught {
            position = handContacts[release]*(1-t) + handContacts[caught]*t
            position.y += 4*t*(1-t)*0.30
        }
        let spin = simd_quatf(angle: 0.55 + 4 * Float.pi * t, axis: SIMD3(1,0,0))
        put(position,&values,k)
        for c in 0..<4 { values[k+3+c] = spin.vector[c] }
    }
}
let secondary = try JSONDecoder().decode(FlickSecondary.self,from:Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[2])))
func retimeFlick(_ values: inout [Float], clipIndex: Int) {
    let clip = rig.clips[clipIndex], stride = count*10
    // Hold the cocked thumb, then move through the extension and settle in one beat.
    let beats = [(0,0),(18,12),(28,14),(secondary.releaseFrame,25),(55,34),(65,42),(77,clip.frames-1)]
    let frames = beats.last!.0+1
    precondition(secondary.frames.count == frames)
    var result = [Float]()
    result.reserveCapacity(frames*stride)
    for frame in 0..<frames {
        let upper = beats.firstIndex { $0.0 >= frame && $0.0 > 0 }!
        let (begin,sourceBegin) = beats[upper-1], (end,sourceEnd) = beats[upper]
        let t = Float(frame-begin)/Float(end-begin)
        let source = Float(sourceBegin)+Float(sourceEnd-sourceBegin)*t
        let first = Int(source), second = min(clip.frames-1,first+1), blend = source-Float(first)
        for bone in joints.indices {
            let a=clip.offset+first*stride+bone*10, b=clip.offset+second*stride+bone*10
            func mix(_ c: Int) -> Float { values[a+c]+(values[b+c]-values[a+c])*blend }
            func quaternion(_ k: Int) -> simd_quatf {
                simd_normalize(simd_quatf(vector:SIMD4(values[k+3],values[k+4],values[k+5],values[k+6])))
            }
            let q = simd_slerp(quaternion(a),quaternion(b),blend).vector
            result += [mix(0),mix(1),mix(2),q.x,q.y,q.z,q.w,mix(7),mix(8),mix(9)]
        }
    }
    let limit = clip.offset+clip.frames*stride
    values.replaceSubrange(clip.offset..<limit,with:result)
    for i in rig.clips.indices where rig.clips[i].offset >= limit {
        rig.clips[i].offset += (frames-clip.frames)*stride
    }
    rig.clips[clipIndex].frames = frames
    rig.clips[clipIndex].releaseFrame = secondary.releaseFrame
}
func bakeFlick(_ values: inout [Float], _ clip: Clip) {
    guard let release = clip.releaseFrame else { return }
    let arm = joint("RightArm"), forearm = joint("RightForeArm"), wrist = joint("RightHand"), head = joint("Head")
    let skirt = joints.indices.filter { joints[$0].name.hasPrefix("Skirt") }
    let stanceOffset = clip.offset+release*count*10
    let stance = Array(values[stanceOffset..<stanceOffset+count*10])
    let shotDirection = simd_normalize(SIMD3<Float>(-0.98,0.025,0.20))
    func finger(_ name: String) -> Int { joint("RightHand"+name) }
    func point(_ m: simd_float4x4) -> SIMD3<Float> { SIMD3(m[3].x,m[3].y,m[3].z) }
    func ease(_ value: Float) -> Float {
        let t = min(1,max(0,value))
        return t*t*(3-2*t)
    }
    var world = Array(repeating:matrix_identity_float4x4,count:count)
    func evaluate(_ base: Int) {
        for i in joints.indices {
            let parent = joints[i].parent, local = trs(values,base+i*10)
            world[i] = parent < 0 ? local : world[parent]*local
        }
    }
    func aim(_ index: Int, child: Int, direction: SIMD3<Float>, amount: Float, base: Int) {
        let current = simd_normalize(point(world[child])-point(world[index]))
        let target = simd_normalize(current*(1-amount)+direction*amount)
        turnJoint(index,by:simd_quatf(from:current,to:target),world:world,values:&values,base:base)
        evaluate(base)
    }
    func sway(_ angles: [Float], basis: simd_quatf) -> simd_quatf {
        let x = simd_quatf(angle:angles[0],axis:SIMD3(1,0,0))
        let y = simd_quatf(angle:angles[1],axis:SIMD3(0,1,0))
        let z = simd_quatf(angle:angles[2],axis:SIMD3(0,0,1))
        return basis*z*y*x*basis.inverse
    }
    let along = simd_normalize(point(newBind[finger("Middle1")])-point(newBind[wrist]))
    let across = simd_normalize(point(newBind[finger("Index1")])-point(newBind[finger("Pinky1")]))
    var palm = simd_normalize(simd_cross(along,across))
    if palm.y > 0 { palm = -palm }
    let folded = ["Middle","Ring","Pinky"].flatMap { name in
        (1...3).map { segment -> (Int,SIMD3<Float>,Float) in
            let current = finger(name+String(segment)), child = finger(name+String(segment+1))
            let direction = point(newBind[child])-point(newBind[current])
            let flexionAxis = rotation(of:newBind[current]).inverse.act(simd_normalize(simd_cross(direction,palm)))
            return (current,flexionAxis,[Float(0.52),0.73,0.49][segment-1])
        }
    }
    var launch = SIMD3<Float>.zero, direction = shotDirection
    for frame in 0..<clip.frames {
        let base = clip.offset+frame*count*10
        let t = Float(frame)
        let shot = t-Float(release)
        for i in legs {
            values.replaceSubrange(base+i*10..<base+i*10+10,with:stance[i*10..<i*10+10])
        }
        evaluate(base)
        let coil = ease((t-5)/17)*ease((3-shot)/16)
        let recoil = ease(shot/3)*ease((15-shot)/10)
        let forwardLean = simd_quatf(angle:0.16*coil-0.065*recoil,axis:SIMD3(1,0,0))
        turnJoint(joint("Spine1"),by:forwardLean,world:world,values:&values,base:base)
        evaluate(base)
        let glance = ease((t-19)/21)*ease((Float(clip.frames-1)-t)/17)
        let look = simd_quatf(angle:-0.63*glance,axis:SIMD3(0,1,0)) * forwardLean.inverse
        turnJoint(head,by:look,world:world,values:&values,base:base)
        if coil > 0 {
            let leftArm = joint("LeftArm"), elbow = joint("LeftForeArm")
            let current = simd_normalize(point(world[elbow])-point(world[leftArm]))
            let bracing = simd_normalize(SIMD3<Float>(0.22,-0.90,-0.38))
            let aim = simd_normalize(current*(1-0.78*coil)+bracing*(0.78*coil))
            turnJoint(leftArm,by:simd_quatf(from:current,to:aim),world:world,values:&values,base:base)
        }

        let grip = ease((t-8)/15)*ease((22-shot)/11)
        for (index,axis,angle) in folded {
            let k = base+index*10+3
            let original = simd_quatf(vector:SIMD4(values[k],values[k+1],values[k+2],values[k+3]))
            let q = (original*simd_quatf(angle:angle*grip,axis:axis)).vector
            for c in 0..<4 { values[k+c] = q[c] }
        }
        evaluate(base)
        let reach = ease((shot+15)/15)*ease((Float(clip.frames-1)-t)/19)
        if reach > 0 {
            aim(arm,child:forearm,direction:shotDirection,amount:reach,base:base)
            aim(forearm,child:wrist,direction:shotDirection,amount:reach,base:base)
            aim(wrist,child:finger("Middle1"),direction:shotDirection,amount:reach,base:base)
        }
        let line = simd_normalize(point(world[wrist])-point(world[arm]))
        let aimLine = frame <= release ? line : direction
        let pointFinger = ease((shot+2)/2)*ease((20-shot)/9)
        if pointFinger > 0 {
            for segment in 1...3 {
                let index = finger("Index"+String(segment)), child = finger("Index"+String(segment+1))
                let current = simd_normalize(point(world[child])-point(world[index]))
                let aim = simd_normalize(current*(1-pointFinger)+aimLine*pointFinger)
                turnJoint(index,by:simd_quatf(from:current,to:aim),world:world,values:&values,base:base)
                evaluate(base)
            }
        }

        let accents = secondary.frames[frame]
        let headBasis = rotation(of:world[head])*rotation(of:newBind[head]).inverse
        turnJoint(indices["Fringe_R"]!,by:sway(accents[0],basis:headBasis),world:world,values:&values,base:base)
        let hipBasis = rotation(of:world[hips])*rotation(of:newBind[hips]).inverse
        let front = sway(accents[1],basis:hipBasis), back = sway(accents[2],basis:hipBasis)
        for i in skirt {
            turnJoint(i,by:joints[i].name.hasPrefix("SkirtFollow_") ? front : back,world:world,values:&values,base:base)
        }

        let handCoin = 0.80*point(world[finger("Thumb4")])+0.20*point(world[finger("Index2")]) + SIMD3<Float>(0.001,0.007,0.002)
        if frame == release { launch = handCoin; direction = line }
        let flight = max(0,t-Float(release))
        let position = frame < release ? handCoin : launch+direction*(0.15*flight)
        let spin = simd_quatf(angle:0.42,axis:SIMD3(0,1,0))*simd_quatf(angle:1.14+0.3*coil+1.8*flight,axis:SIMD3(1,0,0))
        let size: Float = 0.0135*(1-ease((flight-9)/4))+0.00001
        let k = base+coin*10
        put(position,&values,k)
        for c in 0..<4 { values[k+3+c] = spin.vector[c] }
        put(SIMD3(repeating:size),&values,k+7)
    }
    if let index = rig.clips.firstIndex(where: { $0.name == clip.name }) {
        rig.clips[index].releaseFrame = release
        rig.clips[index].launch = [launch.x,launch.y,launch.z,direction.x,direction.y,direction.z]
    }
}
var motion=try floats("motion.bin")
if let index = rig.clips.firstIndex(where: { $0.name == "CoinFlick" }) { retimeFlick(&motion,clipIndex:index) }
for clip in rig.clips {bake(&motion,clip)}
guard let stance = rig.clips.first(where: { $0.name == "CrossPeace" }),
      let toss = rig.clips.first(where: { $0.name == "CoinToss" }) else { fatalError("缺少交叉步或抛硬币动作") }
bakeToss(&motion, stance: stance, toss: toss)
if let flick = rig.clips.first(where: { $0.name == "CoinFlick" }) { bakeFlick(&motion,flick) }
try write(motion,"motion.bin")
for directory in ["Motions","Dances"] where FileManager.default.fileExists(atPath:file(directory).path) {
    for url in try FileManager.default.contentsOfDirectory(at:file(directory),includingPropertiesForKeys:nil) where url.pathExtension=="clip" {
        let name=directory+"/"+url.lastPathComponent
        var data=try floats(name)
        bake(&data,Clip(name:url.deletingPathExtension().lastPathComponent,offset:0,frames:data.count/(count*10)),
             supplementalDance:directory=="Dances")
        try write(data,name)
    }
}
// Sorted keys make the file identical for identical input, so the arm-declipping cache keyed on it stays valid.
let encoder=JSONEncoder();encoder.outputFormatting = .sortedKeys
try encoder.encode(rig).write(to:file("pet.json"),options:.atomic)
