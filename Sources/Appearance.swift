import SceneKit
import simd

// The face has baked irises. Blend each eye's central surface into a head-relative
// driver, feathering to zero at the eyelids so the original eye artwork follows the gaze.
func bindEyes(vertices: Data, weights: inout Data, indices: inout Data, head: Int, driver: Int) {
    vertices.withUnsafeBytes { vRaw in weights.withUnsafeMutableBytes { wRaw in indices.withUnsafeMutableBytes { iRaw in
        let v = vRaw.bindMemory(to: Float.self), w = wRaw.bindMemory(to: Float.self)
        let ids = iRaw.bindMemory(to: UInt16.self)
        for i in 0 ..< v.count / 8 {
            let x=v[8*i], y=v[8*i+1], z=v[8*i+2]
            guard z > 0.029, z < 0.052, y > 1.033, y < 1.063 else { continue }
            let center: SIMD2<Float> = x < 0 ? SIMD2(-0.034,1.0473) : SIMD2(0.0332,1.0493)
            let radius = simd_length((SIMD2(x,y)-center) / SIMD2<Float>(0.015,0.0118))
            guard radius < 1 else { continue }
            let t = min(1,(1-radius)/0.38), influence=t*t*(3-2*t)
            let slots = 4*i ..< 4*i+4
            guard let h = slots.first(where: { Int(ids[$0]) == head && w[$0] > 0 }),
                  let free = slots.first(where: { w[$0] == 0 }) else { continue }
            let part = w[h]*influence
            w[h] -= part; w[free]=part; ids[free]=UInt16(driver)
        }
    } } }
}

/// Extra skin joints are attached below the clip skeleton. The packed animation stride
/// and the original keyed fringe remain the same for every motion library.
enum SecondaryBinding {
    static let guides: [(name:String,parent:String,pivot:SIMD3<Float>)] = [
        ("HairSide_L","Head",SIMD3(0.059,1.096,-0.022)),
        ("HairSide_R","Head",SIMD3(-0.059,1.096,-0.022)),
        ("HairBack","Head",SIMD3(0,1.096,-0.072)),
        ("ShirtHem","Spine",SIMD3(0,0.799,-0.011)),
        ("TeeHem_F","Spine1",SIMD3(0,0.862,0.056)),
        ("TeeHem_B","Spine1",SIMD3(0,0.865,-0.056)),
        ("TeeHem_L","Spine1",SIMD3(0.076,0.862,-0.002)),
        ("TeeHem_R","Spine1",SIMD3(-0.076,0.862,-0.002)),
        ("TeeSleeve_L","LeftArm",SIMD3(0.101,0.900,-0.018)),
        ("TeeSleeve_R","RightArm",SIMD3(-0.101,0.900,-0.018))
    ]

    static func paint(_ mask: Data, vertices: Data, weights: inout Data, indices: inout Data,
                      first: Int, fringe: Int?, hair: Bool) throws {
        guard mask.count == vertices.count/32 else { throw PetError("内置服饰权重与角色网格不匹配") }
        mask.withUnsafeBytes { maskRaw in vertices.withUnsafeBytes { raw in
            weights.withUnsafeMutableBytes { wRaw in indices.withUnsafeMutableBytes { idRaw in
                let amounts = maskRaw.bindMemory(to:UInt8.self), v = raw.bindMemory(to:Float.self)
                let w = wRaw.bindMemory(to:Float.self), ids = idRaw.bindMemory(to:UInt16.self)
                for i in amounts.indices where amounts[i] > 0 {
                    let x = v[8*i], z = v[8*i+2], isHair = v[8*i+1] > 0.90
                    guard isHair == hair else { continue }
                    let amount = Float(amounts[i])/255
                    var added: Float = 0
                    var influences = [(UInt16,Float)]()
                    for k in 4*i..<4*i+4 where w[k]>0 {
                        let transfer = Int(ids[k]) == fringe ? 0 : w[k]*amount
                        influences.append((ids[k],w[k]-transfer))
                        added += transfer
                    }
                    if isHair {
                        let blend = min(1,max(0,(abs(x)+(z+0.025)*0.85-0.001)/0.040))
                        influences.append((UInt16(first+(x>0 ? 0 : 1)),added*blend))
                        influences.append((UInt16(first+2),added*(1-blend)))
                    } else {
                        influences.append((UInt16(first+3),added))
                    }
                    influences.sort { $0.1 > $1.1 }
                    let total = influences.prefix(4).reduce(Float(0)) { $0+$1.1 }
                    for k in 0..<4 {
                        let entry = k < influences.count ? influences[k] : (0,Float(0))
                        ids[4*i+k] = entry.0; w[4*i+k] = entry.1/total
                    }
                }
            } }
        } }
    }
}

// Group whole triangles by joint. Under linear skinning, every transformed
// vertex stays inside the envelope of its contributing bone transforms.
struct PetSilhouette {
    private struct Box {
        var low = SIMD3<Float>(repeating:.infinity)
        var high = SIMD3<Float>(repeating:-.infinity)
        mutating func add(_ point: SIMD3<Float>) {
            low = simd_min(low,point)
            high = simd_max(high,point)
        }
    }
    private struct JointBox {
        let joint: Int, center: SIMD4<Float>, extent: SIMD3<Float>
    }
    private var groups: [[JointBox]] = []

    mutating func addMesh(vertices: Data, triangles: Data, weights: Data, indices: Data, inverses: [simd_float4x4]) {
        let points = vertices.withUnsafeBytes { Array($0.bindMemory(to:Float.self)) }
        let faces = triangles.withUnsafeBytes { Array($0.bindMemory(to:UInt32.self)) }
        let ids = indices.withUnsafeBytes { Array($0.bindMemory(to:UInt16.self)) }
        let w = weights.withUnsafeBytes { Array($0.bindMemory(to:Float.self)) }
        var boxes = [Int:[Int:Box]]()
        for t in stride(from:0,to:faces.count,by:3) {
            let start = Int(faces[t])*4
            let dominant = (start..<start+4).max(by:{ w[$0] < w[$1] })!
            let group = Int(ids[dominant])
            for k in t..<t+3 {
                let i = Int(faces[k])
                let p = SIMD4(points[i*8],points[i*8+1],points[i*8+2],1)
                for slot in i*4..<i*4+4 where w[slot] > 0 {
                    let joint = Int(ids[slot])
                    let v = inverses[joint] * p
                    boxes[group,default:[:]][joint,default:Box()].add(SIMD3(v.x,v.y,v.z))
                }
            }
        }
        groups += boxes.values.map { influences in
            influences.map { joint, box in
                JointBox(joint:joint, center:SIMD4((box.low+box.high)*0.5,1), extent:(box.high-box.low)*0.5)
            }
        }
    }

    mutating func addMesh(_ fit: GarmentFit, inverses: [simd_float4x4]) {
        var vertices = [Float]()
        vertices.reserveCapacity(fit.positions.count*8)
        for p in fit.positions { vertices += [p.x,p.y,p.z,0,0,0,0,0] }
        let faces = fit.parts.flatMap(\.triangles)
        addMesh(vertices:vertices.withUnsafeBytes { Data($0) },triangles:faces.withUnsafeBytes { Data($0) },
                weights:fit.weights.withUnsafeBytes { Data($0) },indices:fit.joints.withUnsafeBytes { Data($0) },
                inverses:inverses)
    }

    func projected(joints: [SCNNode], camera: SCNNode, bounds: CGRect, flipped: Bool) -> [CGRect] {
        guard let lens = camera.camera else { return [bounds] }
        let inverse = camera.simdWorldTransform.inverse
        let transforms = joints.map { inverse * $0.simdWorldTransform }
        let scale = bounds.height / (2*lens.orthographicScale)
        return groups.compactMap { group in
            var envelope = Box()
            for box in group {
                let m = transforms[box.joint], center = m * box.center
                let span = abs(m.columns.0)*box.extent.x + abs(m.columns.1)*box.extent.y + abs(m.columns.2)*box.extent.z
                let l = center-span, h = center+span
                envelope.add(SIMD3(l.x,l.y,l.z))
                envelope.add(SIMD3(h.x,h.y,h.z))
            }
            let l = envelope.low, h = envelope.high
            guard -Double(l.z) >= lens.zNear && -Double(h.z) <= lens.zFar else { return nil }
            let frame = CGRect(x:bounds.midX+CGFloat(l.x)*scale, y:bounds.midY+CGFloat(flipped ? -h.y : l.y)*scale,
                               width:CGFloat(h.x-l.x)*scale,height:CGFloat(h.y-l.y)*scale)
                .insetBy(dx:-1,dy:-1).intersection(bounds)
            return frame.isNull ? nil : frame
        }
    }
}
