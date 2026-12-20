import Foundation
import CryptoKit
import simd

/// The fitting form is never attached to the scene. The small proxy supplies
/// contact measurements, while only exposed, textured panels are rendered.
struct BodyMaster {
    private struct Mesh: Decodable {
        let positions, normals, triangles, joints, weights: Data
        func unpack(_ names: [String]) -> SkinnedSurface? {
            let count = positions.count / 12
            guard count > 0, count <= 250_000, positions.count == count*12,
                  normals.count == positions.count, triangles.count == (count-2)*24,
                  weights.count == count*16, joints.count == count*8 else { return nil }
            func vectors(_ data: Data) -> [SIMD3<Float>] {
                data.withUnsafeBytes {
                    let a = $0.bindMemory(to:Float.self)
                    return stride(from:0,to:a.count,by:3).map { SIMD3(a[$0],a[$0+1],a[$0+2]) }
                }
            }
            var mesh = SkinnedSurface()
            mesh.positions = vectors(positions)
            mesh.normals = vectors(normals)
            mesh.triangles = triangles.withUnsafeBytes { Array($0.bindMemory(to:UInt32.self)) }
            mesh.joints = joints.withUnsafeBytes { Array($0.bindMemory(to:SIMD4<UInt16>.self)) }
            mesh.weights = weights.withUnsafeBytes { Array($0.bindMemory(to:SIMD4<Float>.self)) }
            let allowed = names.map(GarmentFitter.isBodyBone)
            guard mesh.triangles.allSatisfy({ $0 < count }) else { return nil }
            for i in mesh.positions.indices {
                let w = mesh.weights[i], j = mesh.joints[i]
                guard simd_length_squared(mesh.positions[i]) < 4,
                      abs(simd_length_squared(mesh.normals[i])-1) < .ulpOfOne*100,
                      j.max() < names.count, w.min() >= 0, abs(w.sum()-1) < 1e-5 else { return nil }
                for k in 0..<4 where w[k] > 0 && !allowed[Int(j[k])] { return nil }
            }
            return mesh
        }
    }
    private struct Correction: Decodable {
        let source: String
        let joint, parent: Int
        let edits: Data
    }
    private struct Package: Decodable {
        let version: Int
        let names: [String]
        let rig, patterns: Data
        let master, collision: Mesh
        let corrections: [Correction]
    }
    private struct Edit {
        let joint, parent: Int
        let amount: Float
    }
    private let edits: [String:[SIMD3<Float>:Edit]]
    let names: [String]
    let form, collision: SkinnedSurface
    let fingerprint: Data
    /// Rear depth relative to the bind hip line, measured on the uncut form.
    let hipDepth: Float

    static let bundled: BodyMaster? = {
        guard let root = Bundle.main.resourceURL,
              let bytes = try? Data(contentsOf:root.appendingPathComponent("Clothing/body-master.bin"),options:.mappedIfSafe)
        else { return nil }
        return BodyMaster(bytes, root:root)
    }()

    init?(_ data: Data, root: URL) {
        guard data.count > 32, data.count < 32_000_000 else { return nil }
        let payload = data.dropFirst(32)
        fingerprint = Data(data.prefix(32))
        guard Data(SHA256.hash(data:payload)) == fingerprint,
              let p = try? PropertyListDecoder().decode(Package.self,from:payload), p.version == 1,
              let rig = try? Data(contentsOf:root.appendingPathComponent("pet.json")),
              Data(SHA256.hash(data:rig)) == p.rig else { return nil }
        var hash = SHA256()
        for path in ["school-panels.bin","tee.mesh","lounge-tee.mesh","jeans.mesh","joggers.mesh",
                     "bare-legs.mesh","socks.mesh","mary-janes.mesh","school-waist.mesh"] {
            guard let block = try? Data(contentsOf:root.appendingPathComponent("Clothing/"+path),options:.mappedIfSafe)
            else { return nil }
            hash.update(data:block)
        }
        guard Data(hash.finalize()) == p.patterns,
              let body = p.master.unpack(p.names), let proxy = p.collision.unpack(p.names) else { return nil }
        names = p.names
        let hip = body.positions.filter { (0.665...0.698).contains($0.y) && (0.033...0.056).contains(abs($0.x)) }
        guard let rear = hip.map(\.z).min(), (-0.086 ... -0.050).contains(rear) else { return nil }
        hipDepth = -rear-0.01075
        form = body
        collision = proxy
        var table = [String:[SIMD3<Float>:Edit]]()
        for row in p.corrections {
            guard row.edits.count % 16 == 0, row.joint != row.parent,
                  [row.joint,row.parent].allSatisfy({ p.names.indices.contains($0) && GarmentFitter.isBodyBone(p.names[$0]) })
            else { return nil }
            let valid = row.edits.withUnsafeBytes { raw -> Bool in
                for v in raw.bindMemory(to:SIMD4<Float>.self) {
                    let key = SIMD3(v.x,v.y,v.z)
                    guard simd_length_squared(key) < 4, abs(v.w) <= 0.033 else { return false }
                    table[row.source,default:[:]][key] = Edit(joint:row.joint,parent:row.parent,amount:v.w)
                }
                return true
            }
            guard valid else { return nil }
        }
        edits = table
    }

    /// Preserve all previous ownership, including shared UV seams. Only transfer
    /// between joints already present on this exact vertex in this particular fit.
    func refine(_ piece: inout OutfitPiece) -> Int {
        guard piece.layer == .body, let changes = edits[piece.source] else { return 0 }
        var count = 0
        for i in piece.fit.positions.indices {
            let p = piece.fit.positions[i]
            guard abs(p.y-0.396) < 0.065 || (abs(p.x) > 0.14 && abs(p.y-0.834) < 0.06),
                  let edit = changes[p] else { continue }
            let j = piece.fit.joints[i]
            var w = piece.fit.weights[i]
            guard let a = (0..<4).first(where:{ j[$0] == edit.joint && w[$0] > 0 }),
                  let b = (0..<4).first(where:{ j[$0] == edit.parent && w[$0] > 0 }),
                  w[a]+w[b] >= 0.999999 else { continue }
            let delta = min(w[b],max(-w[a],edit.amount))
            w[a] += delta
            w[b] -= delta
            piece.fit.weights[i] = w
            count += 1
        }
        return count
    }

    func obj() -> String {
        var text = "# Misaka fitting form in metres, Y up, facing +Z\no BodyMaster\n"
        for v in form.positions { text += "v \(v.x) \(v.y) \(v.z)\n" }
        for n in form.normals { text += "vn \(n.x) \(n.y) \(n.z)\n" }
        for t in stride(from:0,to:form.triangles.count,by:3) {
            let f = form.triangles[t..<t+3].map { "\($0+1)//\($0+1)" }
            text += "f "+f.joined(separator:" ")+"\n"
        }
        return text
    }
}
