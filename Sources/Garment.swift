import AppKit
import SceneKit
import CryptoKit
import simd

/// How a garment model inherits motion from the body.
enum GarmentFollow: String, Codable, CaseIterable, Identifiable {
    case auto, limbs, skirt
    var id: String { rawValue }
    var title: String {
        switch self {
        case .auto: return "自动"
        case .limbs: return "贴身（跟随四肢）"
        case .skirt: return "裙摆（跟随裙摆）"
        }
    }
}

/// Where a garment's bone weights come from.
enum GarmentWeights: String, Codable, CaseIterable, Identifiable {
    case auto, own, transfer
    var id: String { rawValue }
    var title: String {
        switch self {
        case .auto: return "自动（优先用服装自带）"
        case .own: return "用服装自带"
        case .transfer: return "从身体继承"
        }
    }
}

/// A skinned body part in bind space, read from its geometry and skinner.
struct SkinnedSurface {
    var positions: [SIMD3<Float>] = []
    var normals: [SIMD3<Float>] = []
    var triangles: [UInt32] = []
    var joints: [SIMD4<UInt16>] = []
    var weights: [SIMD4<Float>] = []

    init() {}
    init?(geometry: SCNGeometry, skin: SCNSkinner) {
        guard let p = geometry.sources(for:.vertex).first, let element = geometry.elements.first,
              element.primitiveType == .triangles, let w = skin.boneWeights as SCNGeometrySource?,
              let j = skin.boneIndices as SCNGeometrySource? else { return nil }
        positions = MeshReader.vectors(p).map { SIMD3($0.x,$0.y,$0.z) }
        let n = geometry.sources(for:.normal).first.map(MeshReader.vectors) ?? []
        normals = n.count == positions.count ? n.map { simd_normalize(SIMD3($0.x,$0.y,$0.z) + SIMD3(0,0,1e-9)) }
                                             : Array(repeating:SIMD3(0,1,0),count:positions.count)
        triangles = MeshReader.indices(element)
        weights = MeshReader.vectors(w)
        joints = MeshReader.integers(j)
        guard weights.count == positions.count, joints.count == positions.count else { return nil }
    }
    func dominant(_ vertex: Int) -> Int {
        let w = weights[vertex]
        var best = 0
        for k in 1..<4 where w[k] > w[best] { best = k }
        return Int(joints[vertex][best])
    }
}

enum MeshReader {
    static func vectors(_ s: SCNGeometrySource) -> [SIMD4<Float>] {
        guard s.usesFloatComponents, s.bytesPerComponent == 4 else { return [] }
        let count = min(4,s.componentsPerVector)
        return s.data.withUnsafeBytes { raw in
            (0..<s.vectorCount).map { i in
                var v = SIMD4<Float>(0,0,0,0)
                for k in 0..<count { v[k] = raw.loadUnaligned(fromByteOffset:s.dataOffset+i*s.dataStride+k*4,as:Float.self) }
                return v
            }
        }
    }
    static func integers(_ s: SCNGeometrySource) -> [SIMD4<UInt16>] {
        let count = min(4,s.componentsPerVector), size = s.bytesPerComponent
        return s.data.withUnsafeBytes { raw in
            (0..<s.vectorCount).map { i in
                var v = SIMD4<UInt16>(0,0,0,0)
                for k in 0..<count {
                    let at = s.dataOffset+i*s.dataStride+k*size
                    switch size {
                    case 1: v[k] = UInt16(raw.load(fromByteOffset:at,as:UInt8.self))
                    case 2: v[k] = raw.loadUnaligned(fromByteOffset:at,as:UInt16.self)
                    default: v[k] = UInt16(truncatingIfNeeded:raw.loadUnaligned(fromByteOffset:at,as:UInt32.self))
                    }
                }
                return v
            }
        }
    }
    /// The same triangles minus the removed ones, as 32-bit indices.
    static func element(_ e: SCNGeometryElement, removing hidden: IndexSet) -> SCNGeometryElement {
        let all = indices(e)
        var kept = [UInt32](); kept.reserveCapacity(all.count)
        for t in 0..<all.count/3 where !hidden.contains(t) { kept += [all[t*3],all[t*3+1],all[t*3+2]] }
        return SCNGeometryElement(data:kept.withUnsafeBytes { Data($0) },primitiveType:.triangles,primitiveCount:kept.count/3,bytesPerIndex:4)
    }
    static func indices(_ e: SCNGeometryElement) -> [UInt32] {
        e.data.withUnsafeBytes { raw in
            let total = e.primitiveCount*3
            switch e.bytesPerIndex {
            case 1: return (0..<total).map { UInt32(raw.load(fromByteOffset:$0,as:UInt8.self)) }
            case 2: return (0..<total).map { UInt32(raw.loadUnaligned(fromByteOffset:$0*2,as:UInt16.self)) }
            default: return (0..<total).map { raw.loadUnaligned(fromByteOffset:$0*4,as:UInt32.self) }
            }
        }
    }
}

/// A garment model as loaded from disk, in the character's bind space before fitting.
struct GarmentMesh {
    struct Part { var triangles: [UInt32]; var material: SCNMaterial }
    var positions: [SIMD3<Float>] = []
    var normals: [SIMD3<Float>] = []
    var uvs: [SIMD2<Float>] = []
    var parts: [Part] = []
    var triangleCount: Int { parts.reduce(0) { $0+$1.triangles.count/3 } }
    /// The garment's own rig, when it was skinned before export.
    struct Skin {
        var names: [String] = []
        var parents: [Int] = []
        var bindWorld: [simd_float4x4] = []
        /// Per vertex; vertices of unskinned parts have no weights.
        var joints: [SIMD4<UInt16>] = []
        var weights: [SIMD4<Float>] = []
        var skinned: [Bool] = []
    }
    var skin: Skin?

    static let fbxCache = "fbx-cache"
    static let fileTypes = ["fbx","usdz","usda","usdc","usd","scn","dae","obj"]

    static func load(_ item: WardrobeItem) throws -> GarmentMesh {
        guard let url = item.file(item.spec.mesh) else { throw PetError("服装缺少模型文件") }
        let mesh = url.pathExtension.lowercased() == "fbx"
            ? try loadConverted(item.folder.appendingPathComponent(fbxCache))
            : try loadScene(url)
        guard mesh.triangleCount > 0 else { throw PetError("服装模型里没有三角面") }
        return mesh
    }
    /// FBX files are converted once at import by the bundled importer, in metres with Y up.
    static func convertFBX(_ source: URL, into folder: URL) throws {
        guard let exe = Bundle.main.url(forAuxiliaryExecutable:"import-fbx") else { throw PetError("缺少 FBX 导入器") }
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        let process = Process(), pipe = Pipe()
        process.executableURL = exe; process.arguments = [source.path,folder.path]; process.standardError = pipe
        try process.run()
        let diagnostic = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let message = String(data:diagnostic,encoding:.utf8)?.trimmingCharacters(in:.whitespacesAndNewlines) ?? ""
            throw PetError(message.isEmpty ? "FBX 转换失败" : message)
        }
    }
    private static func loadConverted(_ folder: URL) throws -> GarmentMesh {
        let cache = try JSONDecoder().decode(ModelCache.self,from:Data(contentsOf:folder.appendingPathComponent("model.json")))
        var mesh = GarmentMesh()
        var skin = Skin()
        skin.names = cache.nodes.map(\.name)
        skin.parents = cache.nodes.map(\.parent)
        skin.bindWorld = cache.nodes.map { n in
            func col(_ i: Int) -> SIMD4<Float> { SIMD4(n.inverse[i],n.inverse[i+1],n.inverse[i+2],n.inverse[i+3]) }
            return simd_float4x4(columns:(col(0),col(4),col(8),col(12))).inverse
        }
        for part in cache.parts {
            let vertices = try Data(contentsOf:folder.appendingPathComponent(part.name+".vertex"))
            let triangles = try Data(contentsOf:folder.appendingPathComponent(part.name+".tri"))
            guard vertices.count == part.vertices*32, triangles.count == part.triangles*12 else { throw PetError("服装网格不完整") }
            let base = UInt32(mesh.positions.count)
            vertices.withUnsafeBytes { raw in
                let f = raw.bindMemory(to:Float.self)
                for i in 0..<part.vertices {
                    mesh.positions.append(SIMD3(f[i*8],f[i*8+1],f[i*8+2]))
                    mesh.normals.append(SIMD3(f[i*8+3],f[i*8+4],f[i*8+5]))
                    // The importer stores UVs with V up; flip to the top-left convention used below.
                    mesh.uvs.append(SIMD2(f[i*8+6],1-f[i*8+7]))
                }
            }
            let indices = triangles.withUnsafeBytes { Array($0.bindMemory(to:UInt32.self)).map { $0+base } }
            if part.skin,
               let w = try? Data(contentsOf:folder.appendingPathComponent(part.name+".weight")), w.count == part.vertices*16,
               let j = try? Data(contentsOf:folder.appendingPathComponent(part.name+".bone")), j.count == part.vertices*8 {
                skin.weights += w.withUnsafeBytes { Array($0.bindMemory(to:SIMD4<Float>.self)) }
                skin.joints += j.withUnsafeBytes { Array($0.bindMemory(to:SIMD4<UInt16>.self)) }
                skin.skinned += Array(repeating:true,count:part.vertices)
            } else {
                skin.weights += Array(repeating:.zero,count:part.vertices)
                skin.joints += Array(repeating:.zero,count:part.vertices)
                skin.skinned += Array(repeating:false,count:part.vertices)
            }
            let material = SCNMaterial()
            if !part.texture.isEmpty, let image = OutfitPainter.image(folder.appendingPathComponent(part.texture)) {
                material.diffuse.contents = image
            } else if part.color.count == 3 {
                material.diffuse.contents = NSColor(srgbRed:part.color[0],green:part.color[1],blue:part.color[2],alpha:1)
            }
            mesh.parts.append(Part(triangles:indices,material:material))
        }
        if skin.skinned.contains(true) && !skin.names.isEmpty { mesh.skin = skin }
        return mesh
    }
    private static func loadScene(_ url: URL) throws -> GarmentMesh {
        guard let scene = try? SCNScene(url:url,options:[.checkConsistency:true]) else { throw PetError("无法读取服装模型 \(url.lastPathComponent)") }
        var mesh = GarmentMesh()
        scene.rootNode.enumerateHierarchy { node,_ in
            guard let geometry = node.geometry, let p = geometry.sources(for:.vertex).first else { return }
            let world = node.simdWorldTransform
            var normalMatrix = simd_float3x3(SIMD3(world.columns.0.x,world.columns.0.y,world.columns.0.z),
                                             SIMD3(world.columns.1.x,world.columns.1.y,world.columns.1.z),
                                             SIMD3(world.columns.2.x,world.columns.2.y,world.columns.2.z))
            normalMatrix = normalMatrix.inverse.transpose
            let points = MeshReader.vectors(p)
            let normals = geometry.sources(for:.normal).first.map(MeshReader.vectors) ?? []
            let uvs = geometry.sources(for:.texcoord).first.map(MeshReader.vectors) ?? []
            let base = UInt32(mesh.positions.count)
            for (i,v) in points.enumerated() {
                let q = world*SIMD4(v.x,v.y,v.z,1)
                mesh.positions.append(SIMD3(q.x,q.y,q.z))
                let n = normals.count == points.count ? normalMatrix*SIMD3(normals[i].x,normals[i].y,normals[i].z) : SIMD3(0,1,0)
                mesh.normals.append(simd_length(n) > 0 ? simd_normalize(n) : SIMD3(0,1,0))
                mesh.uvs.append(uvs.count == points.count ? SIMD2(uvs[i].x,uvs[i].y) : .zero)
            }
            for (k,element) in geometry.elements.enumerated() {
                var triangles = [UInt32]()
                switch element.primitiveType {
                case .triangles:
                    triangles = MeshReader.indices(element)
                case .polygon:
                    // Polygon data lists the corner count of every polygon, then the corners; fan-triangulate each.
                    let size = element.bytesPerIndex
                    element.data.withUnsafeBytes { raw in
                        func at(_ i: Int) -> UInt32 {
                            size == 4 ? raw.loadUnaligned(fromByteOffset:i*4,as:UInt32.self)
                                      : (size == 2 ? UInt32(raw.loadUnaligned(fromByteOffset:i*2,as:UInt16.self)) : UInt32(raw.load(fromByteOffset:i,as:UInt8.self)))
                        }
                        var cursor = element.primitiveCount
                        for polygon in 0..<element.primitiveCount {
                            let corners = Int(at(polygon))
                            for c in stride(from:1,to:corners-1,by:1) { triangles += [at(cursor),at(cursor+c),at(cursor+c+1)] }
                            cursor += corners
                        }
                    }
                default: continue
                }
                let material = geometry.materials.isEmpty ? SCNMaterial()
                    : (geometry.materials[k % geometry.materials.count].copy() as! SCNMaterial)
                mesh.parts.append(Part(triangles:triangles.map { $0+base },material:material))
            }
        }
        return mesh
    }
}

/// Spatial hash of triangles for nearest-surface queries.
private struct TriangleGrid {
    let positions: [SIMD3<Float>]
    let triangles: [UInt32]
    let cell: Float
    private var cells: [SIMD3<Int32>:[Int32]] = [:]
    private var lowBound = SIMD3<Float>(repeating:.infinity)
    private var highBound = SIMD3<Float>(repeating:-.infinity)

    init(positions: [SIMD3<Float>], triangles: [UInt32], include: (Int) -> Bool, cell: Float) {
        self.positions = positions; self.triangles = triangles; self.cell = cell
        for t in 0..<triangles.count/3 where include(t) {
            let a = positions[Int(triangles[t*3])], b = positions[Int(triangles[t*3+1])], c = positions[Int(triangles[t*3+2])]
            let lo = simd_min(a,simd_min(b,c)), hi = simd_max(a,simd_max(b,c))
            lowBound = simd_min(lowBound,lo)
            highBound = simd_max(highBound,hi)
            let low = key(lo), high = key(hi)
            for x in low.x...high.x { for y in low.y...high.y { for z in low.z...high.z {
                cells[SIMD3(x,y,z),default:[]].append(Int32(t))
            } } }
        }
    }
    var isEmpty: Bool { cells.isEmpty }
    func distanceSquared(to p: SIMD3<Float>) -> Float {
        if isEmpty { return .infinity }
        return simd_distance_squared(p,simd_clamp(p,lowBound,highBound))
    }
    private func key(_ p: SIMD3<Float>) -> SIMD3<Int32> { SIMD3(Int32(floor(p.x/cell)),Int32(floor(p.y/cell)),Int32(floor(p.z/cell))) }

    /// Closest point within the radius: triangle, barycentric weights, the point and its distance.
    func nearest(_ p: SIMD3<Float>, within radius: Float) -> (triangle: Int, bary: SIMD3<Float>, point: SIMD3<Float>, distance: Float)? {
        let center = key(p)
        var best: (Int,SIMD3<Float>,SIMD3<Float>,Float)?
        let rings = Int32(ceil(radius/cell))
        var seen = Set<Int32>()
        for ring in 0...rings {
            // Every point in a farther ring is at least (ring-1) cells away.
            if let b = best, b.3 < Float(ring-1)*cell { break }
            for x in -ring...ring { for y in -ring...ring { for z in -ring...ring
                where max(abs(x),abs(y),abs(z)) == ring {
                guard let list = cells[center &+ SIMD3(x,y,z)] else { continue }
                for t in list where seen.insert(t).inserted {
                    let i = Int(t)
                    let a = positions[Int(triangles[i*3])], b = positions[Int(triangles[i*3+1])], c = positions[Int(triangles[i*3+2])]
                    let (q,bary) = Self.closest(p,a,b,c)
                    let d = simd_distance(p,q)
                    if d <= radius && d < (best?.3 ?? .infinity) { best = (i,bary,q,d) }
                }
            } } }
        }
        return best.map { ($0.0,$0.1,$0.2,$0.3) }
    }
    /// The first triangle a ray from `origin` along the unit `direction` meets within `length`, with barycentric weights.
    func hit(_ origin: SIMD3<Float>, _ direction: SIMD3<Float>, within length: Float) -> (triangle: Int, bary: SIMD3<Float>)? {
        guard distanceSquared(to:origin) <= length*length + 1e-8 else { return nil }
        var seen = Set<Int32>()
        var best: (Int,SIMD3<Float>,Float)?
        let steps = Int(ceil(length/(cell*0.5)))
        for s in 0...steps {
            guard let list = cells[key(origin+direction*(Float(s)*cell*0.5))] else { continue }
            for t in list where seen.insert(t).inserted {
                let i = Int(t)
                let a = positions[Int(triangles[i*3])], b = positions[Int(triangles[i*3+1])], c = positions[Int(triangles[i*3+2])]
                // Möller–Trumbore, both faces.
                let e1 = b-a, e2 = c-a, p = simd_cross(direction,e2), det = simd_dot(e1,p)
                guard abs(det) > 1e-10 else { continue }
                let inv = 1/det, o = origin-a
                let u = simd_dot(o,p)*inv
                guard u >= 0, u <= 1 else { continue }
                let q = simd_cross(o,e1), v = simd_dot(direction,q)*inv
                guard v >= 0, u+v <= 1 else { continue }
                let d = simd_dot(e2,q)*inv
                if d >= 0 && d <= length && d < (best?.2 ?? .infinity) { best = (i,SIMD3(1-u-v,u,v),d) }
            }
            if let b = best, b.2 < Float(s)*cell*0.5-cell { break }
        }
        return best.map { ($0.0,$0.1) }
    }
    /// Closest point on a triangle (Ericson, Real-Time Collision Detection 5.1.5).
    static func closest(_ p: SIMD3<Float>, _ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>) -> (SIMD3<Float>,SIMD3<Float>) {
        let ab = b-a, ac = c-a, ap = p-a
        let d1 = simd_dot(ab,ap), d2 = simd_dot(ac,ap)
        if d1 <= 0 && d2 <= 0 { return (a,SIMD3(1,0,0)) }
        let bp = p-b, d3 = simd_dot(ab,bp), d4 = simd_dot(ac,bp)
        if d3 >= 0 && d4 <= d3 { return (b,SIMD3(0,1,0)) }
        let vc = d1*d4-d3*d2
        if vc <= 0 && d1 >= 0 && d3 <= 0 { let v = d1/(d1-d3); return (a+v*ab,SIMD3(1-v,v,0)) }
        let cp = p-c, d5 = simd_dot(ab,cp), d6 = simd_dot(ac,cp)
        if d6 >= 0 && d5 <= d6 { return (c,SIMD3(0,0,1)) }
        let vb = d5*d2-d1*d6
        if vb <= 0 && d2 >= 0 && d6 <= 0 { let w = d2/(d2-d6); return (a+w*ac,SIMD3(1-w,0,w)) }
        let va = d3*d6-d5*d4
        if va <= 0 && (d4-d3) >= 0 && (d5-d6) >= 0 {
            let w = (d4-d3)/((d4-d3)+(d5-d6)); return (b+w*(c-b),SIMD3(0,1-w,w))
        }
        let denom = 1/(va+vb+vc), v = vb*denom, w = vc*denom
        return (a+ab*v+ac*w,SIMD3(1-v-w,v,w))
    }
}

/// A garment fitted to one body: skinned to the body's bones, plus the body triangles it hides.
struct GarmentFit {
    struct Anchor { let surface: Int; let triangle: Int; let bary: SIMD3<Float> }
    var positions: [SIMD3<Float>]
    var normals: [SIMD3<Float>]
    var uvs: [SIMD2<Float>]
    var parts: [GarmentMesh.Part]
    var joints: [SIMD4<UInt16>]
    var weights: [SIMD4<Float>]
    /// The body point each vertex inherits its motion from.
    var anchors: [Anchor]
    /// Hidden triangles of the first element, per body surface.
    var hidden: [Int:IndexSet]
    /// For each hidden body vertex, the garment point covering it, per body surface.
    var covers: [Int:[Int:(triangle: Int, bary: SIMD3<Float>)]]
    /// The original skirt was replaced, so its separate lining goes too.
    var hidesLining: Bool
    var follow: GarmentFollow
    enum Source: String { case own, transferred, mixed }
    var weightSource: Source = .transferred
    /// Why the garment's own weights were not used, when it has them.
    var note: String?
    var status: String {
        switch weightSource {
        case .own: return "使用服装自带的骨骼权重"
        case .mixed: return "已绑骨部分用服装自带权重，其余从身体继承"
        case .transferred: return "从身体继承骨骼权重" + (note.map { "（\($0)）" } ?? "")
        }
    }
}

enum GarmentFitter {
    /// Minimum clearance between garment and skin in the bind pose.
    static let clearance: Float = 0.004
    /// Body vertices closer than this to the inside of a garment count as covered.
    static let coverDepth: Float = 0.06
    /// Covered skin this close to uncovered skin stays drawn, so a hem or cuff that shifts never opens onto a hollow.
    static let coverMargin: Float = 0.03

    static func isSkirtBone(_ name: String?) -> Bool { name?.lowercased().contains("skirt") ?? false }

    /// Fits the mesh to the bodies, which share one bone list (`boneNames`) and its bind transforms.
    private static let humanoid = Set((ImportedModel.roles+["HeadTop_End","LeftToe_End","RightToe_End"]+ImportedModel.hingeRoles.map { "Volume_"+$0 }).map { ImportedModel.canonical($0) })
    /// Skeleton bones a garment may follow: the humanoid body, fingers included.
    static func isBodyBone(_ name: String) -> Bool {
        let n = ImportedModel.canonical(name)
        return humanoid.contains(n) || n.hasPrefix("lefthand") || n.hasPrefix("righthand")
    }
    /// The bone each bone hands its influence to. Hair, eye drivers, props and other extras pass theirs to the nearest
    /// body ancestor, so a collar never flaps with a strand of hair. Skirt bones keep theirs only for skirt-like garments,
    /// so trousers follow the legs rather than the swing of the skirt they replace. A rig with no recognisable body bones is left as it is.
    static func followTargets(boneNames: [String], parents: [Int], skirt: Bool) -> [Int] {
        guard boneNames.contains(where: isBodyBone) else { return Array(boneNames.indices) }
        return boneNames.indices.map { i in
            var j = i
            while j >= 0, j < boneNames.count, !isBodyBone(boneNames[j]) && !(skirt && isSkirtBone(boneNames[j])) {
                j = j < parents.count ? parents[j] : -1
            }
            return j >= 0 ? j : i
        }
    }
    static func fit(_ source: GarmentMesh, spec: WardrobeItem.Spec, bodies: [SkinnedSurface], boneNames: [String],
                    bindWorld: [simd_float4x4], boneParents: [Int] = [], form: SkinnedSurface? = nil) -> GarmentFit? {
        guard !bodies.isEmpty, !boneNames.isEmpty else { return nil }
        // Fit transform: uniform scale about the origin (the feet), then the offset.
        let scale = spec.scale.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 1
        let offset: SIMD3<Float> = {
            let p = spec.position ?? []
            func axis(_ i: Int) -> Float { p.indices.contains(i) && p[i].isFinite ? p[i] : 0 }
            return SIMD3(axis(0),axis(1),axis(2))
        }()
        var positions = source.positions.map { $0*scale+offset }
        var normals = source.normals
        let triangles = source.parts.flatMap(\.triangles)

        // Body triangles that belong to the original skirt.
        let skirtTriangles: [IndexSet] = bodies.map { body in
            var set = IndexSet()
            for t in 0..<body.triangles.count/3 {
                let owners = (0..<3).map { body.dominant(Int(body.triangles[t*3+$0])) }
                let skirt = owners.filter { $0 < boneNames.count && isSkirtBone(boneNames[$0]) }.count
                if skirt >= 2 { set.insert(t) }
            }
            return set
        }
        let hasSkirt = skirtTriangles.contains { !$0.isEmpty }
        // Hanging hair: surfaces that follow the head yet hang below the neck joint. Faces and chins sit above it.
        // Hair lies over clothing, so it neither drives, pushes nor hides under a garment.
        let bodyTarget = followTargets(boneNames:boneNames,parents:boneParents,skirt:false)
        let head = boneNames.firstIndex { ImportedModel.canonical($0) == "head" }
        let neckY = joint("Neck",boneNames:boneNames,bindWorld:bindWorld)?.y
        let hair: [IndexSet] = bodies.map { body in
            guard let head, let neckY else { return [] }
            var set = IndexSet()
            for t in 0..<body.triangles.count/3 {
                let corners = (0..<3).map { Int(body.triangles[t*3+$0]) }
                let owners = corners.map { v -> Int in let d = body.dominant(v); return d < bodyTarget.count ? bodyTarget[d] : d }
                if owners.filter({ $0 == head }).count >= 2 && corners.allSatisfy({ body.positions[$0].y < neckY }) { set.insert(t) }
            }
            return set
        }
        let replaces = hasSkirt && (spec.hideOriginal ?? (spec.slot == .bottom))

        // Skirt-like garments cross the gap between the thighs; trousers and tops do not.
        var follow = spec.slot == .bottom ? (spec.follow ?? .auto) : .limbs
        if follow == .auto {
            follow = crossesLegGap(positions,triangles,boneNames:boneNames,bindWorld:bindWorld) ? .skirt : .limbs
        }
        let cell: Float = 0.02
        func grid(_ body: Int, include: @escaping (Int) -> Bool) -> TriangleGrid {
            TriangleGrid(positions:bodies[body].positions,triangles:bodies[body].triangles,include:include,cell:cell)
        }
        // Limbs follow the skeleton, so the old skirt never drives them. Skirts take it over when there is one.
        let weightGrids = bodies.indices.map { b in grid(b) { (follow == .skirt || !skirtTriangles[b].contains($0)) && !hair[b].contains($0) } }
        // A replaced skirt disappears, so it neither pushes the garment out nor counts as body.
        let solidGrids = bodies.indices.map { b in grid(b) { !(replaces && skirtTriangles[b].contains($0)) && !hair[b].contains($0) } }

        func nearest(_ grids: [TriangleGrid], _ p: SIMD3<Float>, _ radius: Float) -> (Int,Int,SIMD3<Float>,SIMD3<Float>,Float)? {
            var best: (Int,Int,SIMD3<Float>,SIMD3<Float>,Float)?
            // Start from the closest material region. A shoe or a hair section can otherwise
            // exhaust the search radius for every vertex of a separate waistband.
            let nearby = grids.indices.compactMap { i -> (Int,Float)? in
                let d = grids[i].distanceSquared(to:p)
                return d <= radius*radius + 1e-8 ? (i,d) : nil
            }.sorted { $0.1 < $1.1 }
            for (b,d) in nearby {
                let limit = best?.4 ?? radius
                if d > limit*limit + 1e-8 { break }
                if let hit = grids[b].nearest(p,within:limit),
                   hit.distance < (best?.4 ?? .infinity) || (hit.distance == best?.4 && b < (best?.0 ?? Int.max)) {
                    best = (b,hit.triangle,hit.bary,hit.point,hit.distance)
                }
            }
            return best
        }
        func interpolatedNormal(_ b: Int, _ t: Int, _ bary: SIMD3<Float>) -> SIMD3<Float> {
            let body = bodies[b]
            var n = SIMD3<Float>.zero
            for k in 0..<3 { n += body.normals[Int(body.triangles[t*3+k])]*bary[k] }
            return simd_length(n) > 0 ? simd_normalize(n) : SIMD3(0,1,0)
        }

        // Fit unrigged layers to the body under the clothing. Keep the visible
        // surface anchors and occlusion indices in the original topology.
        let guide = follow == .limbs && spec.slot != .accessory ? form : nil
        // A nearby visible panel is the best guide at a cuff or the belt.
        // Build the second grid only for gaps in the original skin.
        var guideGrid: TriangleGrid?
        // 1. Inherit weights from the nearest body surface.
        var sparse = [[Int:Float]](repeating:[:],count:positions.count)
        var anchors = [GarmentFit.Anchor](repeating:.init(surface:0,triangle:0,bary:SIMD3(1,0,0)),count:positions.count)
        for (i,p) in positions.enumerated() {
            guard let hit = nearest(weightGrids,p,0.25) ?? nearest(weightGrids,p,1.5) else { continue }
            let (b,t,bary,_,_) = hit
            anchors[i] = .init(surface:b,triangle:t,bary:bary)
            func transfer(_ body: SkinnedSurface, _ face: Int, _ uv: SIMD3<Float>, _ fraction: Float) {
                for k in 0..<3 {
                    let v = Int(body.triangles[face*3+k])
                    for slot in 0..<4 where body.weights[v][slot] > 0 {
                        sparse[i][Int(body.joints[v][slot]),default:0] += body.weights[v][slot]*uv[k]*fraction
                    }
                }
            }
            var blend: Float = 0
            if hit.4 > 0.035, let guide {
                if guideGrid == nil {
                    guideGrid = TriangleGrid(positions:guide.positions,triangles:guide.triangles,include:{ _ in true },cell:cell)
                }
                if let snap = guideGrid?.nearest(p,within:0.012) {
                    blend = simd_smoothstep(0.035,0.050,hit.4)*(1-simd_smoothstep(0.005,0.012,snap.distance))
                    if blend > 0 { transfer(guide,snap.triangle,snap.bary,blend) }
                }
            }
            if blend < 1 { transfer(bodies[b],t,bary,1-blend) }
        }
        do {
            let target = followTargets(boneNames:boneNames,parents:boneParents,skirt:follow == .skirt)
            sparse = sparse.map { weights in
                var out = [Int:Float]()
                for (bone,w) in weights { out[bone < target.count ? target[bone] : bone,default:0] += w }
                return out
            }
        }
        // 2. Smooth across the garment surface (welded at UV seams) so neighbouring vertices move together.
        let neighbours = adjacency(positions,triangles)
        let passes = follow == .skirt && !hasSkirt ? 16 : 3
        for _ in 0..<passes {
            var next = sparse
            for i in sparse.indices where !neighbours[i].isEmpty {
                var mix = sparse[i].mapValues { $0*0.5 }
                let share = 0.5/Float(neighbours[i].count)
                for j in neighbours[i] { for (bone,w) in sparse[j] { mix[bone,default:0] += w*share } }
                next[i] = mix
            }
            sparse = next
        }
        var joints = [SIMD4<UInt16>](repeating:.zero,count:positions.count)
        var weights = [SIMD4<Float>](repeating:SIMD4(1,0,0,0),count:positions.count)
        for i in sparse.indices {
            let top = sparse[i].sorted { $0.value > $1.value }.prefix(4)
            let total = top.reduce(0) { $0+$1.value }
            guard total > 0 else { continue }
            for (k,entry) in top.enumerated() { joints[i][k] = UInt16(entry.key); weights[i][k] = entry.value/total }
        }

        // 2b. A garment rigged on the same skeleton keeps the weights its author painted.
        var weightSource = GarmentFit.Source.transferred, note: String?
        let mode = spec.weights ?? .auto
        if mode != .transfer, let rig = source.skin {
            switch adopt(rig,scale:scale,offset:offset,boneNames:boneNames,bindWorld:bindWorld) {
            case .success(let map):
                let target = followTargets(boneNames:boneNames,parents:boneParents,skirt:follow == .skirt)
                var any = false, all = true
                for i in positions.indices {
                    guard rig.skinned[i] else { all = false; continue }
                    var merged = [Int:Float]()
                    for k in 0..<4 where rig.weights[i][k] > 0 {
                        guard let joint = map[Int(rig.joints[i][k])], target.indices.contains(joint) else { continue }
                        let owner = target[joint]
                        if follow != .skirt && isSkirtBone(boneNames[owner]) { continue }
                        merged[owner,default:0] += rig.weights[i][k]
                    }
                    let top = merged.sorted { $0.value > $1.value }.prefix(4)
                    let total = top.reduce(0) { $0+$1.value }
                    guard total > 0 else { all = false; continue }
                    joints[i] = .zero; weights[i] = .zero
                    for (k,entry) in top.enumerated() { joints[i][k] = UInt16(entry.key); weights[i][k] = entry.value/total }
                    any = true
                }
                weightSource = any ? (all ? .own : .mixed) : .transferred
            case .failure(let reason):
                note = reason.errorDescription
            }
        } else if mode == .own {
            note = "这个模型没有绑骨"
        }

        // 3. Keep a little clearance above the skin so bends do not poke the body through.
        for i in positions.indices {
            guard let hit = nearest(solidGrids,positions[i],0.05) else { continue }
            let n = interpolatedNormal(hit.0,hit.1,hit.2)
            let depth = simd_dot(positions[i]-hit.3,n)
            if depth < clearance { positions[i] += n*(clearance-depth) }
        }
        normals = normals.map { simd_length($0) > 0 ? simd_normalize($0) : SIMD3(0,1,0) }

        // 4. Hide body triangles the garment covers, and the replaced skirt.
        let garmentGrid = TriangleGrid(positions:positions,triangles:triangles,include:{ _ in true },cell:cell)
        var hidden = [Int:IndexSet](), covers = [Int:[Int:(triangle: Int, bary: SIMD3<Float>)]]()
        let target = followTargets(boneNames:boneNames,parents:boneParents,skirt:follow == .skirt)
        for (b,body) in bodies.enumerated() {
            var covered = [Bool](repeating:false,count:body.positions.count)
            // Covered means the garment lies over the skin along its normal, not merely nearby, so skin just past
            // a hem or cuff stays visible. The covering cloth must also follow the same bones as the skin,
            // or the skin would slide out from under it in another pose and leave a hole.
            for (v,p) in body.positions.enumerated() {
                guard let hit = garmentGrid.hit(p-body.normals[v]*0.001,body.normals[v],within:coverDepth) else { continue }
                var difference = [Int:Float]()
                for k in 0..<4 where body.weights[v][k] > 0 {
                    let bone = Int(body.joints[v][k])
                    difference[bone < target.count ? target[bone] : bone,default:0] += body.weights[v][k]
                }
                for c in 0..<3 {
                    let g = Int(triangles[hit.triangle*3+c])
                    for k in 0..<4 where weights[g][k] > 0 { difference[Int(joints[g][k]),default:0] -= weights[g][k]*hit.bary[c] }
                }
                if difference.values.reduce(0,{ $0+abs($1) }) < 0.6 {
                    covered[v] = true
                    covers[b,default:[:]][v] = hit
                }
            }
            // Keep a band of covered skin inside every opening: hide only what lies a margin away from uncovered skin.
            var reach = [Float](repeating:.infinity,count:body.positions.count)
            var links = [[Int]](repeating:[],count:body.positions.count)
            for t in 0..<body.triangles.count/3 {
                for k in 0..<3 {
                    let a = Int(body.triangles[t*3+k]), c = Int(body.triangles[t*3+(k+1)%3])
                    links[a].append(c); links[c].append(a)
                }
            }
            var frontier = [Int]()
            for v in body.positions.indices where !covered[v] { reach[v] = 0; frontier.append(v) }
            while !frontier.isEmpty {
                var next = [Int]()
                for v in frontier { for u in links[v] where covered[u] {
                    let d = reach[v]+simd_distance(body.positions[v],body.positions[u])
                    if d < reach[u] && d < coverMargin { reach[u] = d; next.append(u) }
                } }
                frontier = next
            }
            for v in body.positions.indices where covered[v] && reach[v] < coverMargin {
                covered[v] = false; covers[b]?[v] = nil
            }
            var set = replaces ? skirtTriangles[b] : IndexSet()
            for t in 0..<body.triangles.count/3
            where !hair[b].contains(t) && covered[Int(body.triangles[t*3])] && covered[Int(body.triangles[t*3+1])] && covered[Int(body.triangles[t*3+2])] {
                set.insert(t)
            }
            if !set.isEmpty { hidden[b] = set }
        }
        return GarmentFit(positions:positions,normals:normals,uvs:source.uvs,parts:source.parts,joints:joints,weights:weights,
                          anchors:anchors,hidden:hidden,covers:covers,hidesLining:replaces,follow:follow,
                          weightSource:weightSource,note:note)
    }

    /// Bind poses may differ by this much and still share weights: a few millimetres of export rounding, not another body.
    static let bindTolerance: Float = 0.02
    /// Maps every weighted bone of the garment's rig onto the body's bones by name; a bone with no match passes its
    /// influence to its nearest matching ancestor. Fails when a weighted bone has no match at all, or when the
    /// garment was rigged in a different bind pose, because its weights would then pull the cloth off the body.
    static func adopt(_ rig: GarmentMesh.Skin, scale: Float, offset: SIMD3<Float>, boneNames: [String],
                      bindWorld: [simd_float4x4]) -> Result<[Int:Int],PetError> {
        var exact = [String:Int](), canonical = [String:Int]()
        for (i,name) in boneNames.enumerated() where !name.isEmpty {
            if exact[name] == nil { exact[name] = i }
            let c = ImportedModel.canonical(name)
            if canonical[c] == nil { canonical[c] = i }
        }
        func direct(_ g: Int) -> Int? { exact[rig.names[g]] ?? canonical[ImportedModel.canonical(rig.names[g])] }
        var used = Set<Int>()
        for i in rig.skinned.indices where rig.skinned[i] {
            for k in 0..<4 where rig.weights[i][k] > 0 { used.insert(Int(rig.joints[i][k])) }
        }
        var map = [Int:Int]()
        for g in used {
            guard g < rig.names.count else { return .failure(PetError("服装骨骼索引超出范围")) }
            var j = g
            while j >= 0, direct(j) == nil { j = j < rig.parents.count ? rig.parents[j] : -1 }
            guard j >= 0, let body = direct(j) else { return .failure(PetError("骨骼「\(rig.names[g])」在角色身上找不到")) }
            map[g] = body
        }
        var worst: (String,Float) = ("",0)
        for (g,b) in map where direct(g) != nil && g < rig.bindWorld.count && b < bindWorld.count {
            let p = rig.bindWorld[g].columns.3, q = bindWorld[b].columns.3
            let d = simd_distance(SIMD3(p.x,p.y,p.z)*scale+offset,SIMD3(q.x,q.y,q.z))
            if d > worst.1 { worst = (rig.names[g],d) }
        }
        if worst.1 > bindTolerance {
            return .failure(PetError(String(format:"服装骨架与角色不一致，「%@」相差 %.1f 厘米",worst.0,worst.1*100)))
        }
        return .success(map)
    }

    private static func joint(_ role: String, boneNames: [String], bindWorld: [simd_float4x4]) -> SIMD3<Float>? {
        guard let i = boneNames.firstIndex(where: { ImportedModel.canonical($0) == role.lowercased() }), i < bindWorld.count else { return nil }
        let c = bindWorld[i].columns.3
        return SIMD3(c.x,c.y,c.z)
    }
    private static func crossesLegGap(_ positions: [SIMD3<Float>], _ triangles: [UInt32], boneNames: [String],
                                      bindWorld: [simd_float4x4]) -> Bool {
        func joint(_ role: String) -> SIMD3<Float>? { Self.joint(role,boneNames:boneNames,bindWorld:bindWorld) }
        guard let lh = joint("LeftUpLeg"), let rh = joint("RightUpLeg"), let lk = joint("LeftLeg"), let rk = joint("RightLeg") else { return false }
        let mid = (lh.x+rh.x)/2, crotch = min(lh.y,rh.y), knee = max(lk.y,rk.y)
        let top = crotch-0.35*(crotch-knee)
        guard top > knee else { return false }
        for t in 0..<triangles.count/3 {
            let a = positions[Int(triangles[t*3])], b = positions[Int(triangles[t*3+1])], c = positions[Int(triangles[t*3+2])]
            let low = min(a.y,b.y,c.y), high = max(a.y,b.y,c.y)
            guard low >= knee, high <= top else { continue }
            if min(a.x,b.x,c.x) < mid && max(a.x,b.x,c.x) > mid { return true }
        }
        return false
    }
    private static func adjacency(_ positions: [SIMD3<Float>], _ triangles: [UInt32]) -> [[Int]] {
        // Vertices split at UV seams share a position; weld them so smoothing crosses the seam.
        var weld = [SIMD3<Int32>:Int](), id = [Int](repeating:0,count:positions.count)
        for (i,p) in positions.enumerated() {
            let key = SIMD3(Int32((p.x*20000).rounded()),Int32((p.y*20000).rounded()),Int32((p.z*20000).rounded()))
            if let w = weld[key] { id[i] = w } else { weld[key] = i; id[i] = i }
        }
        var welded = [Int:Set<Int>]()
        for t in 0..<triangles.count/3 {
            let c = (0..<3).map { id[Int(triangles[t*3+$0])] }
            for a in c { for b in c where a != b { welded[a,default:[]].insert(b) } }
        }
        var members = [Int:[Int]]()
        for i in positions.indices { members[id[i],default:[]].append(i) }
        return positions.indices.map { i in
            (welded[id[i]] ?? []).flatMap { members[$0] ?? [] }
        }
    }
}

extension GarmentFit {
    /// A skinned node driven by the body's own bones.
    func makeNode(bones: [SCNNode], inverses: [NSValue], compact: Bool = false, material: (GarmentMesh.Part) -> SCNMaterial) -> SCNNode {
        var vertex = [Float](); vertex.reserveCapacity(positions.count*8)
        for i in positions.indices {
            vertex += [positions[i].x,positions[i].y,positions[i].z,normals[i].x,normals[i].y,normals[i].z,uvs[i].x,uvs[i].y]
        }
        let n = positions.count
        let data = vertex.withUnsafeBytes { Data($0) }
        func source(_ d: Data, _ s: SCNGeometrySource.Semantic, _ count: Int, _ size: Int, _ offset: Int, _ stride: Int, _ float: Bool = true) -> SCNGeometrySource {
            SCNGeometrySource(data:d,semantic:s,vectorCount:n,usesFloatComponents:float,componentsPerVector:count,
                              bytesPerComponent:size,dataOffset:offset,dataStride:stride)
        }
        let elements = parts.map { part in
            SCNGeometryElement(data:part.triangles.withUnsafeBytes { Data($0) },primitiveType:.triangles,
                               primitiveCount:part.triangles.count/3,bytesPerIndex:4)
        }
        let geometry = SCNGeometry(sources:[source(data,.vertex,3,4,0,32),source(data,.normal,3,4,12,32),source(data,.texcoord,2,4,24,32)],
                                   elements:elements)
        geometry.materials = parts.map(material)
        let node = SCNNode(geometry:geometry)
        node.name = "garment"
        var palette = Array(bones.indices), indices = joints
        if compact {
            palette = []
            var local = [UInt16](repeating:.max,count:bones.count)
            for v in indices.indices {
                for k in 0..<4 {
                    guard weights[v][k] > 0 else { indices[v][k] = 0; continue }
                    let joint = Int(joints[v][k])
                    if local[joint] == .max {
                        local[joint] = UInt16(palette.count)
                        palette.append(joint)
                    }
                    indices[v][k] = local[joint]
                }
            }
        }
        let binds = inverses.count == bones.count ? palette.map { inverses[$0] } : nil
        node.skinner = SCNSkinner(baseGeometry:geometry,bones:palette.map { bones[$0] },
                                  boneInverseBindTransforms:binds,
                                  boneWeights:source(weights.withUnsafeBytes { Data($0) },.boneWeights,4,4,0,16),
                                  boneIndices:source(indices.withUnsafeBytes { Data($0) },.boneIndices,4,2,0,8,false))
        return node
    }
}

/// The body a garment is fitted to, captured on the main thread.
struct GarmentBody {
    let key: String
    let parts: [(geometry: SCNGeometry, skin: SCNSkinner)]
    let boneNames: [String]
    let bindWorld: [simd_float4x4]
    /// Index of each bone's parent within the same list, or -1.
    let boneParents: [Int]
    init(key: String, parts: [(geometry: SCNGeometry, skin: SCNSkinner)]) {
        self.key = key; self.parts = parts
        let skin = parts.first?.skin
        let bones = skin?.bones ?? []
        boneNames = bones.map { $0.name ?? "" }
        bindWorld = (skin?.boneInverseBindTransforms ?? []).map { simd_float4x4($0.scnMatrix4Value).inverse }
        let index = Dictionary(bones.enumerated().map { (ObjectIdentifier($1),$0) }, uniquingKeysWith: { a,_ in a })
        boneParents = bones.map { bone in
            var node = bone.parent
            while let n = node { if let i = index[ObjectIdentifier(n)] { return i }; node = n.parent }
            return -1
        }
    }
}

/// Loads, fits and surfaces garments once per body and setting, for every view that wears them.
final class GarmentLibrary {
    static let shared = GarmentLibrary()
    struct Dressed { let item: String; let fit: GarmentFit; let materials: [ObjectIdentifier:SCNMaterial] }
    private let lock = NSLock()
    private var meshes: [String:GarmentMesh] = [:]
    private var surfaces: [String:[SkinnedSurface]] = [:]
    private var fits: [String:GarmentFit] = [:]
    private var looks: [String:[ObjectIdentifier:SCNMaterial]] = [:]
    private var prints: [String:String] = [:]
    /// Bump when fitting changes, so fits cached on disk by an older version are recomputed.
    static let fitVersion = 4
    static let cacheFolder = "fit-cache"
    /// Fits kept per garment: one per body and setting most recently used.
    static let cachedFits = 4

    private func cached<T>(_ table: ReferenceWritableKeyPath<GarmentLibrary,[String:T]>, _ key: String, _ make: () -> T?) -> T? {
        lock.lock(); let hit = self[keyPath:table][key]; lock.unlock()
        if let hit { return hit }
        guard let value = make() else { return nil }
        lock.lock(); self[keyPath:table][key] = value; lock.unlock()
        return value
    }
    func bodySurfaces(_ body: GarmentBody) -> [SkinnedSurface]? {
        cached(\.surfaces,body.key) {
            let parts = body.parts.compactMap { SkinnedSurface(geometry:$0.geometry,skin:$0.skin) }
            return parts.count == body.parts.count && !parts.isEmpty ? parts : nil
        }
    }
    /// Identifies the body by its mesh, weights and skeleton, so a changed model never reuses an old fit.
    func fingerprint(_ body: GarmentBody) -> String? {
        guard let bodies = bodySurfaces(body) else { return nil }
        return cached(\.prints,body.key) {
            var hash = SHA256()
            hash.update(data:Data(body.boneNames.joined(separator:"\u{1}").utf8))
            if body.key == "builtin", let master = BodyMaster.bundled, master.names == body.boneNames {
                hash.update(data:master.fingerprint)
            }
            for m in body.bindWorld { withUnsafeBytes(of:m) { hash.update(bufferPointer:$0) } }
            for s in bodies {
                s.positions.withUnsafeBytes { hash.update(bufferPointer:$0) }
                s.triangles.withUnsafeBytes { hash.update(bufferPointer:$0) }
                s.weights.withUnsafeBytes { hash.update(bufferPointer:$0) }
                s.joints.withUnsafeBytes { hash.update(bufferPointer:$0) }
            }
            return hash.finalize().map { String(format:"%02x",$0) }.joined()
        }
    }
    func cacheURL(_ item: WardrobeItem, on body: GarmentBody) -> URL? {
        guard let print = fingerprint(body) else { return nil }
        let key = "\(Self.fitVersion)|\(print)|\(item.fitKey)"
        let name = SHA256.hash(data:Data(key.utf8)).prefix(16).map { String(format:"%02x",$0) }.joined()
        return item.folder.appendingPathComponent(Self.cacheFolder).appendingPathComponent(name+".fit")
    }
    /// Fitting the first time takes a moment; afterwards the result loads from the garment's folder.
    func fit(_ item: WardrobeItem, on body: GarmentBody) -> GarmentFit? {
        if item.isBuiltin {
            return cached(\.fits,body.key+"|"+item.fitKey) {
                BuiltinClothing.fit(item,on:body)
            }
        }
        guard let mesh = cached(\.meshes,item.id+"|"+(item.spec.mesh ?? ""), { try? GarmentMesh.load(item) }),
              let bodies = bodySurfaces(body) else { return nil }
        return cached(\.fits,body.key+"|"+item.fitKey) {
            let url = cacheURL(item,on:body)
            if let url, let data = try? Data(contentsOf:url), let fit = GarmentFitStore.decode(data,mesh:mesh) { return fit }
            let master = body.key == "builtin" ? BodyMaster.bundled : nil
            let reference = master?.names == body.boneNames ? master?.form : nil
            guard let fit = GarmentFitter.fit(mesh,spec:item.spec,bodies:bodies,boneNames:body.boneNames,
                                              bindWorld:body.bindWorld,boneParents:body.boneParents,
                                              form:reference) else { return nil }
            if let url { GarmentFitStore.save(fit,to:url,keep:Self.cachedFits) }
            return fit
        }
    }
    /// Forgets fits held in memory; the copies on disk stay.
    func purgeMemory() {
        lock.lock(); meshes = [:]; fits = [:]; looks = [:]; lock.unlock()
    }
    /// The fitted garment with its surface materials: shaded like the body, tinted and textured as set.
    func dressed(_ item: WardrobeItem, on body: GarmentBody) -> Dressed? {
        guard let fit = fit(item,on:body) else { NSLog("无法套上服装 %@",item.spec.name); return nil }
        if item.isBuiltin { return Dressed(item:item.id,fit:fit,materials:[:]) }
        let materials = cached(\.looks,body.key+"|"+item.fitKey+"|"+item.lookKey) {
            var out = [ObjectIdentifier:SCNMaterial]()
            for part in fit.parts {
                let base = part.material.copy() as! SCNMaterial
                base.lightingModel = .blinn
                base.isDoubleSided = true
                base.specular.contents = NSColor(calibratedWhite:0.055,alpha:1)
                out[ObjectIdentifier(part.material)] = OutfitPainter.dress(base,with:OutfitPainter.paintGarment(base,spec:item.spec))
            }
            return out
        } ?? [:]
        return Dressed(item:item.id,fit:fit,materials:materials)
    }
}

/// Fitted garments on disk: the computed parts only. Normals, UVs and materials come from the model itself.
enum GarmentFitStore {
    private static let magic: UInt32 = 0x4D_46_49_54 // "MFIT"

    static func save(_ fit: GarmentFit, to url: URL, keep: Int) {
        var out = Data()
        func put<T>(_ value: T) { withUnsafeBytes(of:value) { out.append(contentsOf:$0) } }
        func put<T>(_ array: [T]) { put(UInt32(array.count)); array.withUnsafeBytes { out.append(contentsOf:$0) } }
        put(magic)
        put(fit.positions); put(fit.joints); put(fit.weights)
        put(fit.anchors.map { SIMD4<Float>(Float(bitPattern:UInt32($0.surface)),Float(bitPattern:UInt32($0.triangle)),$0.bary.x,$0.bary.y) })
        put(fit.anchors.map { $0.bary.z })
        let hidden = fit.hidden.sorted { $0.key < $1.key }
        put(UInt32(hidden.count))
        for (surface,set) in hidden { put(UInt32(surface)); put(set.map { UInt32($0) }) }
        let covers = fit.covers.sorted { $0.key < $1.key }
        put(UInt32(covers.count))
        for (surface,map) in covers {
            put(UInt32(surface))
            let entries = map.sorted { $0.key < $1.key }
            put(entries.map { SIMD2<UInt32>(UInt32($0.key),UInt32($0.value.triangle)) })
            put(entries.map { $0.value.bary })
        }
        put(UInt8(fit.hidesLining ? 1 : 0))
        put(Array(fit.follow.rawValue.utf8)); put(Array(fit.weightSource.rawValue.utf8)); put(Array((fit.note ?? "").utf8))
        let folder = url.deletingLastPathComponent()
        let files = FileManager.default
        try? files.createDirectory(at:folder,withIntermediateDirectories:true)
        guard (try? out.write(to:url,options:.atomic)) != nil else { return }
        // Keep the most recent few; older bodies and settings are refitted if they come back.
        let old = ((try? files.contentsOfDirectory(at:folder,includingPropertiesForKeys:[.contentModificationDateKey])) ?? [])
            .filter { $0.pathExtension == "fit" }
            .sorted { a,b in
                let x = (try? a.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let y = (try? b.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return x > y
            }
        for file in old.dropFirst(keep) { try? files.removeItem(at:file) }
    }

    static func decode(_ data: Data, mesh: GarmentMesh) -> GarmentFit? {
        var cursor = 0
        func take<T>(_: T.Type) -> T? {
            guard cursor+MemoryLayout<T>.size <= data.count else { return nil }
            defer { cursor += MemoryLayout<T>.size }
            return data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset:cursor,as:T.self) }
        }
        func list<T>(_: T.Type) -> [T]? {
            guard let n = take(UInt32.self) else { return nil }
            let size = Int(n)*MemoryLayout<T>.stride
            guard cursor+size <= data.count else { return nil }
            defer { cursor += size }
            return (0..<Int(n)).map { i in data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset:cursor+i*MemoryLayout<T>.stride,as:T.self) } }
        }
        func text() -> String? { list(UInt8.self).flatMap { String(bytes:$0,encoding:.utf8) } }
        guard take(UInt32.self) == magic,
              let positions = list(SIMD3<Float>.self), positions.count == mesh.positions.count,
              let joints = list(SIMD4<UInt16>.self), joints.count == positions.count,
              let weights = list(SIMD4<Float>.self), weights.count == positions.count,
              let packed = list(SIMD4<Float>.self), let lastBary = list(Float.self),
              packed.count == positions.count, lastBary.count == positions.count,
              let hiddenCount = take(UInt32.self) else { return nil }
        let anchors = packed.indices.map { i in
            GarmentFit.Anchor(surface:Int(packed[i].x.bitPattern),triangle:Int(packed[i].y.bitPattern),
                              bary:SIMD3(packed[i].z,packed[i].w,lastBary[i]))
        }
        var hidden = [Int:IndexSet]()
        for _ in 0..<hiddenCount {
            guard let surface = take(UInt32.self), let set = list(UInt32.self) else { return nil }
            hidden[Int(surface)] = IndexSet(set.map { Int($0) })
        }
        guard let coverCount = take(UInt32.self) else { return nil }
        var covers = [Int:[Int:(triangle: Int, bary: SIMD3<Float>)]]()
        for _ in 0..<coverCount {
            guard let surface = take(UInt32.self), let keys = list(SIMD2<UInt32>.self), let bary = list(SIMD3<Float>.self),
                  keys.count == bary.count else { return nil }
            var map = [Int:(triangle: Int, bary: SIMD3<Float>)]()
            for (k,b) in zip(keys,bary) { map[Int(k.x)] = (Int(k.y),b) }
            covers[Int(surface)] = map
        }
        guard let lining = take(UInt8.self), let follow = text().flatMap(GarmentFollow.init(rawValue:)),
              let source = text().flatMap(GarmentFit.Source.init(rawValue:)), let note = text(), cursor == data.count else { return nil }
        return GarmentFit(positions:positions,normals:mesh.normals.map { simd_length($0) > 0 ? simd_normalize($0) : SIMD3(0,1,0) },
                          uvs:mesh.uvs,parts:mesh.parts,joints:joints,weights:weights,anchors:anchors,hidden:hidden,covers:covers,
                          hidesLining:lining == 1,follow:follow,weightSource:source,note:note.isEmpty ? nil : note)
    }
}
