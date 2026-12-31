import SceneKit
import CryptoKit
import simd

/// Source indices exist only during migration of the baked school/denim patterns.
/// Each piece owns a compact vertex buffer. Joint indices here refer to Character.skinBones.
struct OutfitPiece {
    enum Layer: UInt8, CaseIterable { case body, top, bottom, legwear, shoes }
    let layer: Layer
    let source: String
    let original: [Int]
    var fit: GarmentFit
    var bend: [SIMD3<Float>]?
    var seat: [SIMD3<Float>]?
    var seatNormals: [SIMD3<Float>]?
    var correctedVertices = 0
    var run: (joints: [SIMD4<UInt16>], weights: [SIMD4<Float>])?

    init(layer: Layer, source: String, mesh: GarmentFit, parts: [GarmentMesh.Part]) {
        self.layer = layer
        self.source = source
        var map = [Int](repeating:-1,count:mesh.positions.count)
        var ids = [Int]()
        let panels = parts.map { part in
            let triangles = part.triangles.map { index -> UInt32 in
                let i = Int(index)
                if map[i] < 0 { map[i] = ids.count; ids.append(i) }
                return UInt32(map[i])
            }
            return GarmentMesh.Part(triangles:triangles,material:part.material)
        }
        self.original = ids
        self.fit = GarmentFit(positions:ids.map { mesh.positions[$0] }, normals:ids.map { mesh.normals[$0] },
            uvs:ids.map { mesh.uvs[$0] }, parts:panels, joints:ids.map { mesh.joints[$0] },
            weights:ids.map { mesh.weights[$0] }, anchors:[],hidden:[:],covers:[:],hidesLining:false,
            follow:mesh.follow,weightSource:.own)
    }

    mutating func addBend(_ rows: Data, count: Int) -> Bool {
        guard rows.count % 16 == 0 else { return false }
        var local = [Int](repeating:-1,count:count)
        for (i,v) in original.enumerated() { local[v] = i }
        var points = fit.positions
        var changed = false
        let valid = rows.withUnsafeBytes { bytes -> Bool in
            for row in bytes.bindMemory(to:SIMD4<Float>.self) {
                guard let i = Int(exactly:row.x), local.indices.contains(i),
                      row.y.isFinite, row.z.isFinite, row.w.isFinite else { return false }
                if local[i] >= 0 {
                    points[local[i]] = SIMD3(row.y,row.z,row.w)
                    changed = true
                }
            }
            return true
        }
        if changed { bend = points }
        return valid
    }
}

/// Stable ownership of the original triangles, including the elementary changes
/// of basis needed when the thigh no longer has a single skirt influence.
private struct SchoolPanels: Decodable {
    let version, count: Int
    let topology, checksum, owners, vertices, joints, weights, seat, foldIDs, foldKeys: Data
    static let bundled: Self? = {
        guard let data = try? Data(contentsOf:BuiltinClothing.folder.appendingPathComponent("school-panels.bin"))
            else { return nil }
        guard let plan = try? PropertyListDecoder().decode(Self.self,from:data),
              let root = Bundle.main.resourceURL else { return nil }
        var hash = SHA256()
        for file in ["character.bone","character.weight","pet.json",
                     "Clothing/school-bend.bin","Clothing/school-seat.bin","Clothing/school-run.bin",
                     "Clothing/tee.mesh","Clothing/jeans.mesh","Clothing/mary-janes.mesh",
                     "Clothing/bare-legs.mesh","Clothing/school.jpg"] {
            guard let bytes = try? Data(contentsOf:root.appendingPathComponent(file),options:.mappedIfSafe) else { return nil }
            hash.update(data:bytes)
        }
        for block in [plan.owners,plan.vertices,plan.joints,plan.weights,plan.seat,plan.foldIDs,plan.foldKeys] { hash.update(data:block) }
        return Data(hash.finalize()) == plan.checksum ? plan : nil
    }()
    func matches(_ geometry: SCNGeometry) -> Bool {
        guard version == 3, weights.count == vertices.count*4, geometry.elements.count == 2,
              let source = geometry.sources(for:.vertex).first, count == source.vectorCount,
              owners.count == geometry.elements[0].primitiveCount, vertices.count % 4 == 0,
              joints.count == vertices.count*2, seat.count == vertices.count*6,
              foldIDs.count % 4 == 0, foldKeys.count == foldIDs.count*6 else { return false }
        var hash = SHA256()
        for element in geometry.elements { hash.update(data:element.data) }
        hash.update(data:source.data)
        return Data(hash.finalize()) == topology
    }

    func apply(to mesh: inout GarmentFit, low: inout [SIMD3<Float>], high: inout [SIMD3<Float>],
               boneCount: Int) -> Bool {
        guard low.count == count, high.count == count else { return false }
        let fold = foldKeys.withUnsafeBytes { Array($0.bindMemory(to:Float.self)) }
        let indices = foldIDs.withUnsafeBytes { Array($0.bindMemory(to:UInt32.self)) }
        for (k,index) in indices.enumerated() {
            let i = Int(index), t = k*6
            guard i < count, (t..<t+6).allSatisfy({ fold[$0].isFinite }) else { return false }
            low[i] = SIMD3(fold[t],fold[t+1],fold[t+2])
            high[i] = SIMD3(fold[t+3],fold[t+4],fold[t+5])
        }
        let w = weights.withUnsafeBytes { Array($0.bindMemory(to:SIMD4<Float>.self)) }
        return vertices.withUnsafeBytes { ids in joints.withUnsafeBytes { bindings in seat.withUnsafeBytes { keys in
            let j = bindings.bindMemory(to:SIMD4<UInt16>.self), s = keys.bindMemory(to:Float.self)
            for (k,v) in ids.bindMemory(to:UInt32.self).enumerated() {
                let i = Int(v), t = k*6
                guard i < count, j[k].max() < boneCount else { return false }
                guard w[k].min() >= 0, abs(w[k].sum()-1) < 1e-5 else { return false }
                guard (t..<t+6).allSatisfy({ s[$0].isFinite }) else { return false }
                mesh.weights[i] = w[k]
                mesh.joints[i] = j[k]
                low[i] = SIMD3(s[t],s[t+1],s[t+2])
                high[i] = SIMD3(s[t+3],s[t+4],s[t+5])
            }
            return true
        } } }
    }
}

struct ModularOutfit {
    typealias Layer = OutfitPiece.Layer
    var pieces: [OutfitPiece] = []
    var low: Float = 0, high: Float = 1
    var vertexCount: Int { pieces.reduce(0) { $0 + $1.fit.positions.count } }

    /// Cut before drawing, never by material colour at runtime. All old panel
    /// groups (even the instep in the shoe file) are reassigned explicitly.
    init?(school: GarmentBody, hidden: IndexSet, separated: GarmentFit?, faces: [Int],
          clothes: [GarmentLibrary.Dressed], sockStyle: WardrobeItem? = nil) {
        guard let plan = SchoolPanels.bundled, let original = school.parts.first,
              plan.matches(original.geometry), let bend = SchoolBend.shared,
              bend.bodyCount == plan.count else { return nil }
        let pants = separated != nil
        let tee = clothes.contains { BuiltinClothing.isTee($0.item) }
        let sneakers = clothes.contains { BuiltinClothing.isSneaker($0.item) }
        let bare = clothes.contains { $0.item == BuiltinClothing.bareLegs }
        let socks = clothes.contains { $0.item == BuiltinClothing.socks } || (!pants && !bare)
        let source: GarmentFit
        var lining: GarmentMesh.Part?
        var seatLow = [SIMD3<Float>](), seatHigh = seatLow, normals = seatLow
        var running: SCNSkinner?
        if let separated {
            guard faces.count*3 == separated.parts.first?.triangles.count else { return nil }
            source = separated
        } else {
            guard let surface = GarmentLibrary.shared.bodySurfaces(school)?.first,
                  let uv = original.geometry.sources(for:.texcoord).first,
                  let seat = BuiltinClothing.schoolSeat(original.geometry),
                  let run = BuiltinClothing.schoolRun(original.skin) else { return nil }
            running = run
            func points(_ target: Int, _ type: SCNGeometrySource.Semantic) -> [SIMD3<Float>] {
                guard let channel = seat.morph.targets[target].sources(for:type).first else { return [] }
                return MeshReader.vectors(channel).map { SIMD3($0.x,$0.y,$0.z) }
            }
            low = seat.low; high = seat.high
            seatLow = points(0,.vertex); seatHigh = points(1,.vertex); normals = points(0,.normal)
            let mats = original.geometry.materials
            guard normals.count == plan.count, mats.count == 2 else { return nil }
            var raw = GarmentFit(positions:surface.positions,normals:surface.normals,
                uvs:MeshReader.vectors(uv).map { SIMD2($0.x,$0.y) },
                parts:[.init(triangles:surface.triangles,material:mats[0])],joints:surface.joints,
                weights:surface.weights,anchors:[],hidden:[:],covers:[:],hidesLining:false,follow:.limbs)
            guard plan.apply(to:&raw,low:&seatLow,high:&seatHigh,boneCount:school.boneNames.count) else { return nil }
            source = raw
            lining = .init(triangles:MeshReader.indices(original.geometry.elements[1]),material:mats[1])
        }
        let runIDs = running.map { MeshReader.integers($0.boneIndices) } ?? []
        let runWeights = running.map { MeshReader.vectors($0.boneWeights) } ?? []
        let surface = source.parts[0]
        var streams = [[UInt32]](repeating:[],count:Layer.allCases.count)
        for t in 0..<surface.triangles.count/3 {
            let face = pants ? faces[t] : t
            if !pants && hidden.contains(face) { continue }
            guard face < plan.owners.count, let owner = Layer(rawValue:plan.owners[face]) else { return nil }
            // The original sock mask overlaps the shoe rim by a few triangles.
            // Keep those triangles with the loafer when trousers replace the calf.
            if pants && sneakers && owner == .legwear { continue }
            let layer: Layer = pants && owner == .legwear ? .shoes : owner
            streams[Int(layer.rawValue)].append(contentsOf:surface.triangles[t*3..<t*3+3])
        }
        for layer in Layer.allCases {
            let triangles = streams[Int(layer.rawValue)]
            if triangles.isEmpty { continue }
            let material = BuiltinClothing.schoolPanel(surface.material, layer:layer,
                barefoot:clothes.contains { $0.item == BuiltinClothing.feet })
            var parts = [GarmentMesh.Part(triangles:triangles,material:material)]
            if layer == .legwear, let sockStyle {
                parts[0].material = BuiltinClothing.variation(material,sockStyle)
            }
            if layer == .bottom, let lining { parts.append(lining) }
            var piece = OutfitPiece(layer:layer,source:"school",mesh:source,parts:parts)
            if layer == .legwear, clothes.contains(where: { $0.item == BuiltinClothing.courtShoes }) {
                BuiltinClothing.gatherAnkles(&piece.fit.positions)
            }
            if pants && layer == .body, let hem = school.boneNames.firstIndex(of:"ShirtHem"),
               let hips = school.boneNames.firstIndex(of:"mixamorig:Hips") {
                for i in piece.fit.joints.indices {
                    for k in 0..<4 where piece.fit.joints[i][k] == hem {
                        piece.fit.joints[i][k] = UInt16(hips)
                    }
                }
            }
            if !pants && layer != .shoes && layer != .legwear {
                guard piece.addBend(bend.body,count:plan.count) else { return nil }
                if piece.original.contains(where: { seatLow[$0] != source.positions[$0] || seatHigh[$0] != source.positions[$0] }) {
                    piece.seat = piece.original.map { seatLow[$0] } + piece.original.map { seatHigh[$0] }
                    piece.seatNormals = piece.original.map { normals[$0] }
                }
                if layer == .bottom {
                    // Never undo a shared boundary's new binding on the skirt side.
                    var j = piece.fit.joints, w = piece.fit.weights
                    let patched = Set(plan.vertices.withUnsafeBytes { $0.bindMemory(to:UInt32.self).map(Int.init) })
                    for (i,v) in piece.original.enumerated() where !patched.contains(v) {
                        j[i] = runIDs[v]; w[i] = runWeights[v]
                    }
                    piece.run = (j,w)
                }
            }
            pieces.append(piece)
        }
        for garment in clothes {
            let id = garment.item, mesh = garment.fit
            if mesh.parts.isEmpty { continue }
            var groups = [Layer:[GarmentMesh.Part]]()
            for part in mesh.parts {
                let owner: Layer
                switch part.material.name {
                case "midriff", "waistExtension", "skin", "bareLeg": owner = .body
                case "waistband": owner = .bottom
                case "instep", "ankle": owner = socks ? .legwear : .body
                case "topline": owner = .shoes
                default:
                    if BuiltinClothing.isTee(id) { owner = .top }
                    else if BuiltinClothing.isTrousers(id) { owner = .bottom }
                    else if id == BuiltinClothing.socks || id == BuiltinClothing.feet { owner = .legwear }
                    else if id == BuiltinClothing.maryJanes || BuiltinClothing.isSneaker(id) { owner = .shoes }
                    else { return nil }
                }
                groups[owner,default:[]].append(part)
            }
            for layer in Layer.allCases {
                guard let parts = groups[layer] else { continue }
                var piece = OutfitPiece(layer:layer,source:id,mesh:mesh,parts:parts)
                if layer == .bottom && !pants {
                    // Both sides of the old waist cut include duplicated UV vertices.
                    // Copy the rebinding, including weights, to the facing's lower edge.
                    var edge = [SIMD3<Float>:Int]()
                    for i in source.positions.indices where source.positions[i].y >= 0.65 && source.positions[i].y < 0.74 {
                        edge[source.positions[i]] = i
                    }
                    for i in piece.fit.positions.indices {
                        guard let v = edge[piece.fit.positions[i]] else { continue }
                        piece.fit.joints[i] = source.joints[v]
                        piece.fit.weights[i] = source.weights[v]
                    }
                }
                if !pants && BuiltinClothing.isTee(id) {
                    let rows = id == BuiltinClothing.loungeTee
                        ? try? Data(contentsOf:BuiltinClothing.folder.appendingPathComponent("lounge-bend.bin"))
                        : bend.tee
                    guard let rows, piece.addBend(rows,count:mesh.positions.count) else { return nil }
                }
                pieces.append(piece)
            }
        }
        guard pieces.contains(where: { $0.layer == .body && $0.source == "school" }),
              pieces.contains(where: { $0.layer == .top && ($0.source == "school") != tee }),
              pieces.contains(where: { $0.layer == .bottom && ($0.source == "school") != pants }),
              pieces.contains(where: { $0.layer == .shoes }),
              pieces.contains(where: { $0.layer == .legwear }) == socks else { return nil }
        if let master = BodyMaster.bundled, master.names == school.boneNames {
            for i in pieces.indices where pieces[i].layer == .body {
                let corrected = master.refine(&pieces[i])
                pieces[i].correctedVertices = corrected
            }
        }
        let skirt = school.boneNames.map(GarmentFitter.isSkirtBone)
        let hem = school.boneNames.map { $0 == "ShirtHem" || $0.hasPrefix("Tee") }
        for piece in pieces {
            let allowsSkirt = !pants && piece.layer == .bottom
            let allowsHem = piece.layer == .top
            for (v, w) in piece.fit.weights.enumerated() {
                guard abs(w.sum()-1) < 0.0001, w.min() >= 0 else { return nil }
                for k in 0..<4 where w[k] > 0 {
                    let i = Int(piece.fit.joints[v][k])
                    guard skirt.indices.contains(i), allowsSkirt || !skirt[i], allowsHem || !hem[i] else { return nil }
                }
            }
        }
    }
}

/// Per-view SceneKit objects. No hidden copy of the combined skinner is drawn.
final class ModularWardrobe {
    final class Part {
        let piece: OutfitPiece
        let node: SCNNode
        let rest: SCNSkinner?
        let running: SCNSkinner?
        private let bend, seated: SCNMorpher?
        init(_ piece: OutfitPiece, node: SCNNode, run: SCNSkinner?) {
            self.piece = piece; self.node = node
            self.rest = node.skinner; self.running = run
            let count = piece.original.count
            func source(_ points:[SIMD3<Float>], _ type:SCNGeometrySource.Semantic, _ start:Int=0) -> SCNGeometrySource {
                let stride = MemoryLayout<SIMD3<Float>>.stride
                return SCNGeometrySource(data:points.withUnsafeBytes { Data($0) },semantic:type,
                    vectorCount:count,usesFloatComponents:true,componentsPerVector:3,bytesPerComponent:4,
                    dataOffset:start*stride,dataStride:stride)
            }
            if let points = piece.bend {
                let key = SCNMorpher()
                key.calculationMode = .normalized
                key.targets = [SCNGeometry(sources:[source(points,.vertex)],elements:node.geometry?.elements)]
                bend = key
            } else { bend = nil }
            if let points = piece.seat, let normals = piece.seatNormals {
                let key = SCNMorpher()
                key.calculationMode = .normalized
                let normal = source(normals,.normal)
                key.targets = [0,1].map { i in
                    let g = SCNGeometry(sources:[source(points,.vertex,i*count),normal],elements:node.geometry?.elements)
                    g.name = i == 0 ? "SchoolSideSit" : "SchoolSideSitInhale"
                    return g
                }
                seated = key
            } else { seated = nil }
        }

        func pose(_ amount: CGFloat, _ seat: CGFloat, _ inhale: CGFloat, _ run: Bool) {
            if let running {
                let target = run ? running : rest
                if node.skinner !== target { node.skinner = target }
            }
            if seat > 0, let seated {
                if node.morpher !== seated { node.morpher = seated }
                seated.setWeight(seat-inhale,forTargetAt:0)
                seated.setWeight(inhale,forTargetAt:1)
            } else {
                if let seated, node.morpher === seated { node.morpher = nil }
                if let bend {
                    if amount > 0 && node.morpher !== bend { node.morpher = bend }
                    if node.morpher === bend { bend.setWeight(amount,forTargetAt:0) }
                }
            }
        }
    }
    let parts: [Part]
    let clearance: SkirtClearance?
    private let sleeves: SleeveDriver?
    let low, high: Float
    private var last: SIMD4<Float>?
    private(set) var running = false

    init(_ outfit: ModularOutfit, character: Character, materials: [ObjectIdentifier:SCNMaterial]) {
        low = outfit.low; high = outfit.high
        let bones = character.skinBones, inverses = character.schoolSkin?.boneInverseBindTransforms ?? []
        var built = [Part]()
        for piece in outfit.pieces {
            func make(_ fit:GarmentFit) -> SCNNode {
                fit.makeNode(bones:bones,inverses:inverses,compact:true) {
                    materials[ObjectIdentifier($0.material)] ?? $0.material
                }
            }
            let ready = make(piece.fit)
            let node: SCNNode
            if piece.source == "school", piece.layer == .body, let body = character.bodyNode {
                node = body
                node.morpher = nil
                node.skinner = nil
                node.geometry = ready.geometry
                node.skinner = ready.skinner
            } else {
                node = ready
                character.root.addChildNode(node)
            }
            var running: SCNSkinner?
            if let (ids,weights) = piece.run {
                var moving = piece.fit
                moving.joints = ids; moving.weights = weights
                if let skin = make(moving).skinner {
                    running = SCNSkinner(baseGeometry:node.geometry,bones:skin.bones,
                        boneInverseBindTransforms:skin.boneInverseBindTransforms,boneWeights:skin.boneWeights,
                        boneIndices:skin.boneIndices)
                }
            }
            built.append(Part(piece,node:node,run:running))
        }
        parts = built
        sleeves = built.first { $0.piece.layer == .top && $0.piece.source == BuiltinClothing.tee }.flatMap {
            SleeveDriver(node:$0.node,original:$0.piece.original,bones:bones,inverses:inverses.map { simd_float4x4($0.scnMatrix4Value) })
        }
        if let body = built.first(where: { $0.piece.layer == .body && $0.piece.source == "school" }),
           let skirt = built.first(where: { $0.piece.layer == .bottom && $0.piece.source == "school" }) {
            clearance = SkirtClearance(body:body.piece,skirt:skirt.piece,node:skirt.node,
                names:bones.map { $0.name ?? "" },inverse:inverses.map { simd_float4x4($0.scnMatrix4Value) })
        } else { clearance = nil }
    }

    func finishPose(_ character: Character) {
        guard clearance != nil || sleeves != nil else { return }
        SCNTransaction.begin()
        SCNTransaction.disableActions = true
        clearance?.update(character,state:last ?? .zero)
        sleeves?.update(character.root)
        SCNTransaction.commit()
    }

    func update(bend: CGFloat, seat: Float, hips: Float, run: Bool) {
        let s = simd_smoothstep(Float(0.32),1,seat)
        let inhale = s*min(1,max(0,(hips-low)/max(1e-7,high-low)))
        let active = run && s == 0 && bend == 0
        let state = SIMD4(Float(bend),s,inhale,active ? 1:0)
        if last == state { return }
        last = state
        running = active
        SCNTransaction.begin()
        SCNTransaction.disableActions = true
        for part in parts { part.pose(bend,CGFloat(s),CGFloat(inhale),active) }
        SCNTransaction.commit()
    }
}

/// A variation keeps the entire fit (including seat keys and coverage), but
/// owns its material copies. Never colour skin, a facing or metal hardware.
extension BuiltinClothing {
    // Skirts and trousers start from two different school atlases. Keep the
    // corresponding UV transform, and use triangle ownership to isolate wool
    // and knit from skin, hair and shoes, regardless of their painted colour.
    static func schoolPanel(_ source: SCNMaterial, layer: OutfitPiece.Layer, barefoot: Bool = false) -> SCNMaterial {
        let panel = source.copy() as! SCNMaterial
        panel.diffuse.maxAnisotropy = 16
        panel.shaderModifiers = layer == .bottom ? [.surface:woolFinish(waist:false)] : nil
        if layer == .shoes && barefoot {
            // The atlas paints a little of the white sock over the rim of the loafers.
            panel.shaderModifiers = [.surface:"""
                #pragma body
                float knit = smoothstep(0.10,0.24,_surface.diffuse.b);
                _surface.diffuse.rgb = mix(_surface.diffuse.rgb,float3(0.105,0.022,0.010),knit);
                """]
        }
        if layer == .body || layer == .shoes {
            panel.multiply.contents = nil
        } else if OutfitPainter.cgImage(panel.multiply.contents) == nil {
            // SceneKit initializes this property with a solid white color.
            panel.multiply.contents = OutfitPainter.bundledImage(folder.appendingPathComponent("uniform-weave.png"))
            panel.multiply.contentsTransform = panel.diffuse.contentsTransform
            panel.multiply.wrapS = panel.diffuse.wrapS
            panel.multiply.wrapT = panel.diffuse.wrapT
            panel.multiply.mipFilter = .linear
            panel.multiply.maxAnisotropy = 16
        }
        return panel
    }

    static func variation(_ material: SCNMaterial, _ item: WardrobeItem) -> SCNMaterial {
        var spec = item.spec
        spec.tint = nil
        let map = OutfitPainter.paintGarment(material,spec:spec)
        let copy = OutfitPainter.dress(material,with:map)
        if let color = item.spec.tint.flatMap(OutfitPainter.color) {
            copy.multiply.contents = NSColor(cgColor:color)
        }
        return copy
    }

    static func style(_ garments: [GarmentLibrary.Dressed], with patterns: [String:WardrobeItem]) -> [GarmentLibrary.Dressed] {
        guard !patterns.isEmpty else { return garments }
        return garments.map { garment in
            var materials = garment.materials
            for panel in garment.fit.parts {
                let key = ObjectIdentifier(panel.material)
                let original = materials[key] ?? panel.material
                let template: String
                switch original.name {
                case "sock", "sockRib": template = socks
                case "cotton", "binding", "thread", "armhole", "fray", "ivory", "fleece",
                     "denim", "loops", "patent", "piping", "sneakers", "court": template = garment.item
                default: continue
                }
                if let variant = patterns[template] { materials[key] = variation(original,variant) }
            }
            return .init(item:garment.item,fit:garment.fit,materials:materials)
        }
    }
}
