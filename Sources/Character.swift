import AppKit
import SceneKit
import simd

struct PetAction: RawRepresentable, Hashable {
    let rawValue: String
    init?(rawValue: String) {
        guard Self.titles[rawValue] != nil else { return nil }
        self.rawValue = rawValue
    }
    private init(_ key: String) { rawValue = key }
    static let coinToss = Self("CoinToss"), coinFlick = Self("CoinFlick"), run = Self("Run"), sit = Self("SideSit")
    static let peace = Self("CrossPeace"), jump = Self("Jump"), clap = Self("Clap"), hair = Self("HairBrush")
    static let annoyed = Self("Annoyed"), kick = Self("VendingKick")
    static let danceTitles: [String:String] = {
        guard let url = Bundle.main.url(forResource:"dance-catalog",withExtension:"json",subdirectory:"Dances"),
              let data = try? Data(contentsOf:url) else { return [:] }
        return (try? JSONDecoder().decode([String:String].self,from:data)) ?? [:]
    }()
    struct Category: Identifiable, Hashable { let id: String; let title: String }
    private struct Catalog: Decodable {
        struct Entry: Decodable { let title: String; let category: String }
        let categories: [[String:String]]
        let actions: [String:Entry]
    }
    // Chinese titles and categories for every bundled action.
    private static let catalog: Catalog? = {
        guard let url = Bundle.main.url(forResource:"action-catalog",withExtension:"json"),
              let data = try? Data(contentsOf:url) else { return nil }
        return try? JSONDecoder().decode(Catalog.self,from:data)
    }()
    static let otherDances = Category(id:"otherDance",title:"其他舞蹈")
    static let others = Category(id:"other",title:"其他")
    static let categories: [Category] = {
        let listed = (catalog?.categories ?? []).compactMap { c in c["id"].flatMap { id in c["title"].map { Category(id:id,title:$0) } } }
        return listed + [otherDances,others]
    }()
    static let titles: [String:String] = {
        var titles = ["CoinToss":"抛硬币","CoinFlick":"发射硬币","Run":"跑步","SideSit":"侧坐",
                      "CrossPeace":"交叉步比耶","Jump":"开心跳","Clap":"鼓掌","HairBrush":"撩头发",
                      "Annoyed":"摇头","VendingKick":"短踢"]
        if let url = Bundle.main.url(forResource:"catalog", withExtension:"json"),
           let data = try? Data(contentsOf:url), let extra = try? JSONDecoder().decode([String:String].self, from:data) {
            titles.merge(extra) { current,_ in current }
        }
        titles.merge(danceTitles) { current,_ in current }
        // Localized names replace the English Mixamo labels of installed actions only.
        for (key,entry) in catalog?.actions ?? [:] where titles[key] != nil { titles[key] = entry.title }
        return titles
    }()
    private static let categoryOf: [String:Category] = {
        let byID = Dictionary(uniqueKeysWithValues:categories.map { ($0.id,$0) })
        return titles.keys.reduce(into:[:]) { result,key in
            result[key] = catalog?.actions[key].flatMap { byID[$0.category] }
                ?? (danceTitles[key] != nil ? otherDances : others)
        }
    }()
    static let allCases = titles.keys.sorted().map { Self($0) }
    /// Actions grouped in catalog order, sorted by title within each group.
    static let grouped: [(category:Category, actions:[Self])] = {
        let groups = Dictionary(grouping:allCases) { $0.category.id }
        return categories.compactMap { c in
            groups[c.id].map { (c,$0.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }) }
        }
    }()
    var category: Category { Self.categoryOf[rawValue] ?? Self.others }
    var isDance: Bool { Self.danceTitles[rawValue] != nil }
    struct DanceRhythm: Decodable {
        let bpm: Double
        let offset: Double
        let energy: Int
        static let fallback = DanceRhythm(bpm: MusicBeatTracker.referenceBPM, offset: 0, energy: 2)
    }
    static let danceShow: [Self] = {
        guard let url = Bundle.main.url(forResource:"dance-show",withExtension:"json"),
              let data = try? Data(contentsOf:url),
              let order = try? JSONDecoder().decode([String].self,from:data) else { return [] }
        return order.compactMap { Self(rawValue:$0) }
    }()
    static let danceRhythm: [String: DanceRhythm] = {
        guard let url = Bundle.main.url(forResource:"dance-rhythm",withExtension:"json"),
              let data = try? Data(contentsOf:url),
              let map = try? JSONDecoder().decode([String: DanceRhythm].self,from:data) else { return [:] }
        return map
    }()
    var danceRhythm: DanceRhythm { Self.danceRhythm[rawValue] ?? .fallback }
    var title: String { Self.titles[rawValue] ?? rawValue }
    static func command(_ url: URL) -> Self? {
        guard PetCommand.accepts(url), url.host?.lowercased() == "action",
              url.pathComponents.count == 2 else { return nil }
        let value = url.lastPathComponent
        if value == "坐地侧坐" { return .sit }
        return allCases.first { $0.rawValue.caseInsensitiveCompare(value) == .orderedSame || $0.title == value }
    }
}

struct BoneInfo: Decodable { let name: String; let parent: Int; let rest, inverse: [Float] }
struct ClipInfo: Decodable {
    let name: String
    let offset, frames: Int
    let lift: [Float]?
    let releaseFrame: Int?
    let launch: [Float]?
}
struct MeshInfo: Decodable { let name: String; let vertices, triangles: Int; let liningTriangles: Int? }
struct RigInfo: Decodable { let bones: [BoneInfo]; let clips: [ClipInfo]; let meshes: [MeshInfo] }
struct PetError: LocalizedError { let errorDescription: String?; init(_ s: String) { errorDescription = s } }

struct Transform {
    var position, scale: SIMD3<Float>
    var rotation: simd_quatf
    init<C:RandomAccessCollection>(_ a:C, _ i:Int = 0) where C.Element == Float, C.Index == Int {
        position = SIMD3(a[i],a[i+1],a[i+2])
        rotation = simd_normalize(simd_quatf(ix:a[i+3],iy:a[i+4],iz:a[i+5],r:a[i+6]))
        scale = SIMD3(a[i+7],a[i+8],a[i+9])
    }
    func matchesLoopEndpoint(_ other:Self) -> Bool {
        simd_distance_squared(position,other.position) < 0.000001 &&
        simd_distance_squared(scale,other.scale) < 0.000001 &&
        abs(simd_dot(rotation.vector,other.rotation.vector)) > 0.99999
    }
    func blended(_ end: Self, _ t: Float) -> Self {
        var result = self
        result.position += (end.position-position)*t
        result.scale += (end.scale-scale)*t
        result.rotation = simd_slerp(rotation,end.rotation,t)
        return result
    }
}

// Unit-quaternion Hermite curves. Tangents lie in the tangent plane of each
// key. Loop endpoints share neighbours so both orientation and velocity match.
private struct PoseTangent {
    var translation = SIMD3<Float>.zero
    var rotation = SIMD4<Float>.zero
    var scale = SIMD3<Float>.zero

    init() {}
    init(_ before: Transform, _ key: Transform, _ after: Transform) {
        func slope(_ u: SIMD3<Float>, _ v: SIMD3<Float>) -> SIMD3<Float> {
            var out = SIMD3<Float>.zero
            for i in 0..<3 where u[i]*v[i] > 0 { out[i] = 2*u[i]*v[i]/(u[i]+v[i]) }
            return out
        }
        translation = slope(key.position-before.position, after.position-key.position)
        scale = slope(key.scale-before.scale, after.scale-key.scale)
        let q = key.rotation.vector
        let a = before.rotation.vector, b = after.rotation.vector
        let tangent = ((simd_dot(b,q)<0 ? -b:b) - (simd_dot(a,q)<0 ? -a:a))*0.5
        rotation = tangent - q*simd_dot(tangent,q)
    }
}

private func hermite(_ a: Transform, _ end: Transform, _ u: PoseTangent, _ v: PoseTangent, _ t: Float) -> Transform {
    let t2=t*t, h=t2*(3-2*t), left=t*(1-t)*(1-t), right=t2*(t-1)
    var out=a
    let q=a.rotation.vector, r=end.rotation.vector
    let sign:Float=simd_dot(q,r)<0 ? -1:1
    out.position=a.position+(end.position-a.position)*h+u.translation*left+v.translation*right
    out.scale=a.scale+(end.scale-a.scale)*h+u.scale*left+v.scale*right
    let v0=q*(1-h)+u.rotation*left, v1=r*h+v.rotation*right
    out.rotation=simd_quatf(vector:simd_normalize(v0+v1*sign))
    return out
}

// Calibrate a clip in model space, using the bind pose to identify the face's
// optical axis. Bone-local +Z is not necessarily the character's forward.
private struct ActionGaze {
    let chain:[Int]
    let localForward:SIMD3<Float>
    init(bones:[BoneInfo], head:Int) {
        var indices=[head]
        while let joint=indices.last, bones[joint].parent >= 0 {indices.append(bones[joint].parent)}
        chain=indices.reversed()
        let bind=chain.reduce(simd_quatf(real:1,imag:.zero)) {$0 * Transform(bones[$1].rest).rotation}
        localForward=bind.inverse.act(SIMD3(0,0,1))
    }
    /// Non-dance actions bundled in `Dances/` that still need Y-Bot head-pitch calibration.
    private static let calibratedExtras: Set<String> = [
        "Quick_Formal_Bow", "Blow_A_Kiss", "Salute", "Happy_Idle", "Weight_Shift",
        "Catwalk_Idle_01", "Waving_2", "Hand_Raising", "Victory", "Victory_Idle",
        "Excited", "Happy", "Happy_Hand_Gesture", "Shrugging", "Thinking",
        "Thankful", "Laughing", "Yawn", "Dismissing_Gesture", "Guitar_Playing",
        "Singing", "Rapping", "Playing_Drums", "Casting_Spell", "Texting",
        "Neck_Stretching", "Warming_Up", "Jumping_Jacks", "Roundhouse_Kick"
    ]
    func fit(_ action:PetAction, pose:inout [Transform], lift:Float) {
        if PetAction.danceTitles[action.rawValue] != nil && !Self.calibratedExtras.contains(action.rawValue) { return }
        guard chain.count>=3 else{return}
        let head=chain[chain.count-1], neck=chain[chain.count-2], hips=chain[0]
        let parent=chain.dropLast(2).reduce(simd_quatf(real:1,imag:.zero)) {$0 * pose[$1].rotation}
        let neckWorld=parent * pose[neck].rotation
        let headWorld=neckWorld * pose[head].rotation
        let face=simd_normalize(headWorld.act(localForward))
        let deg=Float.pi/180
        let pitch=asin(min(1,max(-1,face.y)))/deg
        let yaw=atan2(face.x,face.z)
        var aimYaw=yaw, aimPitch:Float
        switch action.rawValue {
        case "Run","Clap","Standing_Clap","Catwalk_Idle","Jump","Catwalk_Walk":
            // Follow the runway turn; the other clips face the character's front.
            let body=pose[hips].rotation.act(SIMD3(0,0,1))
            let heading:Float=action.rawValue=="Catwalk_Walk" ? atan2(body.x,body.z):0
            let delta=atan2(sin(yaw-heading),cos(yaw-heading))
            aimYaw=heading+3*deg*tanh(delta/(16*deg))
            aimPitch=1.4+1.4*tanh((pitch+8)/14)
            if action == .jump {
                aimPitch=2+5*lift
            }
        case "Annoyed":
            aimPitch=0.8+0.8*tanh((pitch+20)/8)
        case "Agreeing","Bashful","Throwing_Dice","Crouch_Idle_02_Looking_Around","Cocky_Head_Turn","Cheering","VendingKick",
             "Quick_Formal_Bow","Texting","Neck_Stretching","Thinking","Yawn","Laughing","Blow_A_Kiss","Guitar_Playing","Playing_Drums":
            // Keep the nod, bow, glance or look-down while lifting the retargeted Y-Bot baseline.
            aimPitch=pitch+min(18,max(0,-pitch*0.75))
        case "CoinToss","CoinFlick","CrossPeace","HairBrush","SideSit":
            return // These hand-authored poses already use the level bind gaze.
        default:
            aimPitch=4*tanh((pitch+20)/15)
        }
        let angle=aimPitch*deg
        let target=SIMD3(sin(aimYaw)*cos(angle),sin(angle),cos(aimYaw)*cos(angle))
        let correction=simd_quatf(from:face,to:target)
        let neckTarget=simd_slerp(simd_quatf(real:1,imag:.zero),correction,0.30)*neckWorld
        pose[neck].rotation=parent.inverse*neckTarget
        pose[head].rotation=neckTarget.inverse*correction*headWorld
    }
}

final class Character {
    let root = SCNNode()
    let info: RigInfo
    let bones: [SCNNode]
    let clips: [PetAction:ClipInfo]
    private let frames: [Transform]
    private let tangents: [PoseTangent]
    private let skirtSitFrames: [Transform]?
    private let skirtSitTangents: [PoseTangent]?
    /// Original school-uniform skirt uses the pre-denim SideSit pose (commit c800b87) where
    /// the skirt drapes naturally over the crossed lap; jeans uses the baked SideSit.zlib pose.
    var usesSkirtSit = true
    let rest: [Transform]
    private(set) var face: PaintedFace?
    private var uniformSilhouette = PetSilhouette()
    private var dressedSilhouette: PetSilhouette?
    var silhouette: PetSilhouette { dressedSilhouette ?? uniformSilhouette }
    private(set) var bodySkin: SCNSkinner?
    let eyes = SCNNode()
    private(set) var secondary: [SCNNode] = []
    var skinBones: [SCNNode] { bones+[eyes]+secondary }
    private let actionGaze:ActionGaze
    let head: SCNNode
    private var eyeBindInverse = matrix_identity_float4x4
    let spineIndex: Int
    private var lastPose: [Transform] = []
    private var seatVertices: Data?
    /// The body texture and its untouched material; outfits paint over copies of both.
    private(set) var textureURL: URL?
    // Immutable school geometry and weights from before the separates were
    // fitted. The denim fitter still reads the smoothed, hem-weighted bodySkin.
    private(set) var schoolSkin: SCNSkinner?
    /// The unfiltered body geometry; outfits hide covered triangles on copies of it.
    private(set) var bodySource: SCNGeometry?
    private lazy var skirtArms: [(side: Float, arm: Int, elbow: Int, wrist: Int, handPoints: [Int], thigh: Int, knee: Int)] = {
        let indices = Dictionary(uniqueKeysWithValues: info.bones.enumerated().map { ($0.element.name,$0.offset) })
        return [("Left",Float(1)),("Right",Float(-1))].compactMap { side, sign in
            let prefix = "mixamorig:"+side
            guard let arm = indices[prefix+"Arm"], let elbow = indices[prefix+"ForeArm"],
                  let wrist = indices[prefix+"Hand"], let thigh = indices[prefix+"UpLeg"],
                  let knee = indices[prefix+"Leg"] else { return nil }
            let fingers = ["Thumb3","Index2","Middle2","Ring2","Pinky2"].compactMap { indices[prefix+"Hand"+$0] }
            return (sign,arm,elbow,wrist,[wrist]+fingers,thigh,knee)
        }
    }()
    init(resources: URL) throws {
        func bytes(_ name: String) throws -> Data {
            try Data(contentsOf:resources.appendingPathComponent(name),options:.mappedIfSafe)
        }
        info = try JSONDecoder().decode(RigInfo.self,from:bytes("pet.json"))
        let count = info.bones.count
        let data = try bytes("motion.bin")
        guard count > 0, data.count % (count*40) == 0 else { throw PetError("动作数据不完整") }
        let values: [Float] = data.withUnsafeBytes { Array($0.bindMemory(to:Float.self)) }
        frames = stride(from:0,to:values.count,by:10).map { Transform(values,$0) }
        var dictionary = [PetAction:ClipInfo]()
        for clip in info.clips {
            guard let action = PetAction(rawValue:clip.name), clip.offset >= 0, clip.frames > 1,
                  clip.offset % 10 == 0, clip.offset + clip.frames*count*10 <= values.count else {
                throw PetError("无法读取动作片段")
            }
            dictionary[action] = clip
        }
        guard dictionary.count >= 10 else { throw PetError("缺少角色动作") }
        var slopes = Array(repeating: PoseTangent(), count: frames.count)
        for (action,clip) in dictionary {
            let loop = action == .run
            let last = clip.frames-1, base = clip.offset/10
            for f in 0...last {
                let prev = f>0 ? f-1 : (loop ? last-1 : 0)
                let next = f<last ? f+1 : (loop ? 1 : last)
                for b in 0..<count {
                    slopes[base+f*count+b] = PoseTangent(frames[base+prev*count+b],
                        frames[base+f*count+b],frames[base+next*count+b])
                }
            }
        }
        tangents=slopes
        if let sitClip = dictionary[.sit],
           let skirtData = try? bytes("SideSit-skirt.bin"),
           skirtData.count == sitClip.frames * count * 40 {
            let sv: [Float] = skirtData.withUnsafeBytes { Array($0.bindMemory(to:Float.self)) }
            let sf = stride(from:0, to:sv.count, by:10).map { Transform(sv, $0) }
            var st = Array(repeating: PoseTangent(), count: sf.count)
            let last = sitClip.frames - 1
            for f in 0...last {
                let prev = max(0, f - 1), next = min(last, f + 1)
                for b in 0..<count {
                    st[f*count+b] = PoseTangent(sf[prev*count+b], sf[f*count+b], sf[next*count+b])
                }
            }
            skirtSitFrames = sf
            skirtSitTangents = st
        } else {
            skirtSitFrames = nil
            skirtSitTangents = nil
        }
        clips = dictionary
        bones = info.bones.map { b in let n=SCNNode(); n.name=b.name; return n }
        rest = info.bones.map { Transform($0.rest) }
        spineIndex = info.bones.firstIndex { $0.name.hasSuffix(":Spine2") } ?? 0
        for (i,b) in info.bones.enumerated() {
            (b.parent < 0 ? root : bones[b.parent]).addChildNode(bones[i])
        }
        guard let headIndex = info.bones.firstIndex(where: { $0.name.hasSuffix(":Head") }) else {
            throw PetError("角色缺少头部骨骼")
        }
        actionGaze=ActionGaze(bones:info.bones,head:headIndex)
        head = bones[headIndex]
        head.addChildNode(eyes)
        apply(rest)
        eyeBindInverse = head.simdWorldTransform.inverse
        let inverse = info.bones.map { b -> NSValue in
            func col(_ i: Int) -> SIMD4<Float> { SIMD4(b.inverse[i],b.inverse[i+1],b.inverse[i+2],b.inverse[i+3]) }
            return NSValue(scnMatrix4:SCNMatrix4(simd_float4x4(columns:(col(0),col(4),col(8),col(12)))))
        }
        var skinInverses = inverse+[inverse[headIndex]]
        for guide in SecondaryBinding.guides {
            guard let i = info.bones.firstIndex(where:{ $0.name == "mixamorig:"+guide.parent }) else {
                throw PetError("缺少服饰骨骼 "+guide.parent)
            }
            let parentInverse = simd_float4x4(inverse[i].scnMatrix4Value)
            let p = parentInverse*SIMD4(guide.pivot,1)
            let node = SCNNode(); node.name = guide.name; node.simdPosition = SIMD3(p.x,p.y,p.z)
            bones[i].addChildNode(node)
            secondary.append(node)
            skinInverses.append(NSValue(scnMatrix4:SCNMatrix4(node.simdTransform.inverse*parentInverse)))
        }
        for mesh in info.meshes {
            let n = mesh.vertices
            let vertices = try bytes(mesh.name+".vertex"), triangles = try bytes(mesh.name+".tri")
            var weights = try bytes(mesh.name+".weight"), ids = try bytes(mesh.name+".bone")
            guard vertices.count==n*32, triangles.count==mesh.triangles*12,
                  weights.count==16*n, ids.count==8*n else { throw PetError("角色网格不完整") }
            func source(_ data:Data,_ kind:SCNGeometrySource.Semantic,_ number:Int,_ byteSize:Int,_ offset:Int,_ stride:Int,_ floating:Bool=true)->SCNGeometrySource {
                SCNGeometrySource(data:data,semantic:kind,vectorCount:n,usesFloatComponents:floating,
                                  componentsPerVector:number,bytesPerComponent:byteSize,dataOffset:offset,dataStride:stride)
            }
            var shaped = mesh.name=="character" ? try bytes("character.figure") : vertices
            guard shaped.count==vertices.count else {throw PetError("角色比例网格不完整")}
            var schoolSources: [SCNGeometrySource] = []
            var schoolWeights = Data(), schoolIndices = Data()
            if mesh.name == "character" {
                // .mappedIfSafe can be backed by a read-only file. Copy before painting.
                weights = weights.withUnsafeBytes { Data(bytes: $0.baseAddress!, count: $0.count) }
                ids = ids.withUnsafeBytes { Data(bytes: $0.baseAddress!, count: $0.count) }
                bindEyes(vertices:vertices,weights:&weights,indices:&ids,head:headIndex,driver:count)
                let mask = try bytes("Clothing/secondary.weights")
                let fringe = info.bones.firstIndex { $0.name == "Fringe_R" }
                try SecondaryBinding.paint(mask,vertices:shaped,weights:&weights,indices:&ids,
                                           first:count+1,fringe:fringe,hair:true)
                schoolSources = [source(shaped,.vertex,3,4,0,32),source(shaped,.normal,3,4,12,32),
                                 source(vertices,.texcoord,2,4,24,32)]
                schoolWeights = weights
                schoolIndices = ids
                try BuiltinClothing.bindSchoolLegs(&schoolIndices,boneCount:count)
                BuiltinClothing.smoothArms(&shaped,indices:&ids,weights:&weights,names:info.bones.map(\.name))
                try SecondaryBinding.paint(mask,vertices:shaped,weights:&weights,indices:&ids,
                                           first:count+1,fringe:fringe,hair:false)
            }
            if mesh.name == "chair" { seatVertices = vertices }
            let sources = [source(shaped,.vertex,3,4,0,32),source(shaped,.normal,3,4,12,32),
                                                source(vertices,.texcoord,2,4,24,32)]
            if mesh.name == "character" {
                let decals = try PaintedFace(raw:vertices, shaped:shaped, triangles:triangles, weights:weights, boneIDs:ids,
                                             bones:skinBones, inverses:skinInverses, resources:resources)
                root.addChildNode(decals.root)
                face = decals
            }
            var elements = [SCNGeometryElement(data:triangles,primitiveType:.triangles,primitiveCount:mesh.triangles,bytesPerIndex:4)]
            var silhouetteTriangles = triangles
            var schoolMaterial: SCNMaterial?
            let mat = SCNMaterial()
            mat.lightingModel = .blinn
            mat.specular.contents = NSColor(calibratedWhite:0.055,alpha:1)
            mat.isDoubleSided = true
            if mesh.name=="character" {
                guard let tex=OutfitPainter.bundledImage(resources.appendingPathComponent("uniform.jpg")) else { throw PetError("角色贴图缺失") }
                mat.diffuse.contents = tex
                mat.diffuse.contentsTransform=SCNMatrix4MakeScale(1,-1,1)
                mat.diffuse.wrapS = .repeat; mat.diffuse.wrapT = .repeat
                mat.diffuse.mipFilter = .linear
                guard let school = mat.copy() as? SCNMaterial,
                      let atlas = OutfitPainter.bundledImage(resources.appendingPathComponent("Clothing/school.jpg")) else {
                    throw PetError("原版校服贴图缺失")
                }
                school.diffuse.contents = atlas
                schoolMaterial = school
                mat.diffuse.maxAnisotropy = 16
                let grain = resources.appendingPathComponent("Clothing/uniform-weave.png")
                mat.multiply.contents = OutfitPainter.bundledImage(grain)
                mat.multiply.contentsTransform = mat.diffuse.contentsTransform
                mat.multiply.wrapS = .repeat; mat.multiply.wrapT = .repeat
                mat.multiply.mipFilter = .linear
                mat.multiply.maxAnisotropy = 16
                // Enhance only the original dark olive-charcoal skirt with crisp wool-serge
                // diagonal twill, subtle cross-weave grain, and soft grazing-angle wool sheen.
                mat.shaderModifiers = [.surface: """
                    #pragma body
                    float3 c = _surface.diffuse.rgb;
                    float maxC = max(c.r, max(c.g, c.b));
                    float minC = min(c.r, min(c.g, c.b));
                    // Select the original skirt's muted dark olive-charcoal cloth (leaves skin, hair, vest, socks, loafers untouched).
                    float isSkirt = (1.0 - smoothstep(0.11, 0.19, maxC))
                                  * smoothstep(0.012, 0.030, minC)
                                  * (1.0 - smoothstep(0.045, 0.090, c.r - c.b));
                    if (isSkirt > 0.001) {
                        float2 uv = _surface.diffuseTexcoord;
                        float2 yarn = uv * float2(1150.0, 1150.0);
                        float diag = yarn.x + yarn.y * 0.92;
                        float aa = 1.0 - smoothstep(0.22, 0.62, fwidth(diag));
                        float twill = sin(diag * 6.283185);
                        float crossGrain = cos(yarn.x * 6.283185) * cos(yarn.y * 6.283185);
                        float weave = aa * (0.085 * twill + 0.032 * crossGrain);
                        float facing = abs(dot(normalize(_surface.view), normalize(_surface.normal)));
                        float nap = (1.0 - facing) * (1.0 - facing);
                        _surface.diffuse.rgb *= 1.0 + weave * isSkirt;
                        _surface.diffuse.rgb += float3(0.022, 0.019, 0.017) * nap * isSkirt;
                    }
                    """]
                textureURL = resources.appendingPathComponent("uniform.jpg")
            } else if mesh.name == "chair" {
                mat.diffuse.contents = NSColor(srgbRed:0.51,green:0.33,blue:0.22,alpha:1)
            } else { mat.diffuse.contents = NSColor(calibratedRed:0.84,green:0.57,blue:0.19,alpha:1) }
            var materials = [mat]
            if let count = mesh.liningTriangles {
                let triangles = try bytes("character-lining.tri")
                guard count > 0, triangles.count == count*12 else { throw PetError("裙内网格不完整") }
                silhouetteTriangles.append(triangles)
                elements.append(SCNGeometryElement(data:triangles,primitiveType:.triangles,primitiveCount:count,bytesPerIndex:4))
                let lining = SCNMaterial()
                lining.name = "schoolLining"
                lining.lightingModel = .blinn
                lining.isDoubleSided = true
                // Matte cotton: retain detail as the skirt turns into the key light.
                lining.diffuse.contents = NSColor(srgbRed:0.925,green:0.922,blue:0.918,alpha:1)
                lining.specular.contents = NSColor.black
                materials.append(lining)
            }
            let geometry = SCNGeometry(sources:sources,elements:elements)
            geometry.materials = materials
            if mesh.name == "character" { bodySource = geometry }
            uniformSilhouette.addMesh(vertices:shaped,triangles:silhouetteTriangles,weights:weights,indices:ids,
                               inverses:skinInverses.map { simd_float4x4($0.scnMatrix4Value) })
            let node = SCNNode(geometry:geometry)
            node.name = mesh.name
            node.skinner = SCNSkinner(baseGeometry:geometry,bones:skinBones,boneInverseBindTransforms:skinInverses,
                boneWeights:source(weights,.boneWeights,4,4,0,16),boneIndices:source(ids,.boneIndices,4,2,0,8,false))
            if let schoolMaterial {
                bodySkin = node.skinner
                node.skinner = nil
                let school = SCNGeometry(sources:schoolSources,elements:elements)
                school.materials = [schoolMaterial] + materials.dropFirst()
                schoolSkin = SCNSkinner(baseGeometry:school,bones:skinBones,boneInverseBindTransforms:skinInverses,
                    boneWeights:source(schoolWeights,.boneWeights,4,4,0,16),boneIndices:source(schoolIndices,.boneIndices,4,2,0,8,false))
                node.geometry = school
                node.skinner = schoolSkin
            }
            root.addChildNode(node)
        }
    }
    // Geometry and motion arrays are immutable. Each view owns its pose and skin bindings.
    /// `originals` gives this copy its own materials with the full-size maps.
    init(sharing source:Character, originals:OriginalMaps? = nil) {
        uniformSilhouette=source.uniformSilhouette
        info=source.info; clips=source.clips; frames=source.frames; tangents=source.tangents
        skirtSitFrames=source.skirtSitFrames; skirtSitTangents=source.skirtSitTangents
        rest=source.rest; spineIndex=source.spineIndex; actionGaze=source.actionGaze
        seatVertices=source.seatVertices
        textureURL=source.textureURL
        bodySource=source.bodySource.map { originals?.geometry($0) ?? $0 }
        bones=info.bones.map { joint in let node=SCNNode();node.name=joint.name;return node }
        head=bones[actionGaze.chain.last!]
        for (index,joint) in info.bones.enumerated() {
            (joint.parent < 0 ? root : bones[joint.parent]).addChildNode(bones[index])
        }
        head.addChildNode(eyes)
        for (guide,original) in zip(SecondaryBinding.guides,source.secondary) {
            let node = SCNNode(); node.name = guide.name; node.simdPosition = original.simdPosition
            bones.first { $0.name == "mixamorig:"+guide.parent }?.addChildNode(node)
            secondary.append(node)
        }
        eyeBindInverse=source.eyeBindInverse
        if let original = source.face {
            let decals = PaintedFace(sharing:original,bones:skinBones)
            root.addChildNode(decals.root)
            face = decals
        }
        apply(rest)
        for mesh in source.root.childNodes where mesh.name != "garment" {
            guard let skin=mesh.name=="character" ? source.bodySkin : mesh.skinner, let geometry=mesh.name=="character" ? bodySource ?? skin.baseGeometry : skin.baseGeometry else {continue}
            let node=SCNNode(geometry:geometry)
            node.name=mesh.name
            node.skinner=SCNSkinner(baseGeometry:geometry,bones:skinBones,
                boneInverseBindTransforms:skin.boneInverseBindTransforms,
                boneWeights:skin.boneWeights,boneIndices:skin.boneIndices)
            if mesh.name == "character", let school = source.schoolSkin {
                bodySkin = node.skinner
                node.skinner = nil
                let uniform = school.baseGeometry.map { originals?.geometry($0) ?? $0 }
                schoolSkin = SCNSkinner(baseGeometry:uniform,bones:skinBones,
                    boneInverseBindTransforms:school.boneInverseBindTransforms,
                    boneWeights:school.boneWeights,boneIndices:school.boneIndices)
                node.geometry = uniform
                node.skinner = schoolSkin
            }
            root.addChildNode(node)
        }
    }
    var bodyNode: SCNNode? { root.childNode(withName:"character",recursively:false) }
    var bodyGeometry: SCNGeometry? { bodySource }

    private lazy var schoolSeat = schoolSkin?.baseGeometry.flatMap(BuiltinClothing.schoolSeat)
    private var seatActive = false
    private lazy var schoolRunSkin = schoolSkin.flatMap(BuiltinClothing.schoolRun)
    private(set) var schoolRunActive = false

    /// Each preview owns its skinner. Always restore the original before
    /// switching clothes or applying the seated correction.
    private func fitSchoolRun(_ enabled: Bool) {
        guard enabled != schoolRunActive, let node = bodyNode, let schoolSkin,
              let run = schoolRunSkin else { return }
        if enabled {
            guard !seatActive, node.skinner === schoolSkin else { return }
            node.skinner = run
        } else if node.skinner === run {
            node.skinner = schoolSkin
        }
        schoolRunActive = enabled
    }

    /// Follow the chair track through entry and interruption. The squat key
    /// belongs to the current outfit and can change during the transition.
    func fitSchoolPose(seat amount: Float, running: Bool, restoring bend: SCNMorpher? = nil) {
        let weight = CGFloat(simd_smoothstep(Float(0.32), 1, amount))
        let run = running && weight == 0
        if !run { fitSchoolRun(false) }
        defer { if run { fitSchoolRun(true) } }
        guard weight > 0 || seatActive, let node = bodyNode, node.skinner === schoolSkin,
              let seat = schoolSeat else { return }
        let hips = bones[actionGaze.chain[0]].simdPosition.y
        let inhale = weight * CGFloat(min(1,max(0,(hips-seat.low)/(seat.high-seat.low))))
        if seatActive && node.morpher === seat.morph && weight > 0 &&
            seat.morph.weight(forTargetAt:0) == weight-inhale && seat.morph.weight(forTargetAt:1) == inhale { return }
        SCNTransaction.begin()
        SCNTransaction.disableActions = true
        seatActive = weight > 0
        if seatActive {
            if node.morpher !== seat.morph { node.morpher = seat.morph }
            seat.morph.setWeight(weight-inhale,forTargetAt:0)
            seat.morph.setWeight(inhale,forTargetAt:1)
        } else {
            node.morpher = bend
        }
        SCNTransaction.commit()
    }

    /// A modular outfit only replaces draw buffers. Keep all animation bones parented.
    func prepareModular(_ silhouette: PetSilhouette?) {
        fitSchoolPose(seat:0,running:false)
        for i in skirtLeaves where bones[i].parent == nil {
            let parent = info.bones[i].parent
            (parent < 0 ? root : bones[parent]).addChildNode(bones[i])
        }
        dressedSilhouette = silhouette
    }

    // Motion clips keep their original joint indices. Only the uniform needs the
    // skirt leaves in the live scene graph, parented to the hips, spine and legs.
    private lazy var skirtLeaves = bones.indices.filter {
        GarmentFitter.isSkirtBone(bones[$0].name) && bones[$0].childNodes.isEmpty
    }
    /// Keep the source mesh unmodified for switching outfits and creating previews.
    func dress(_ texture: OutfitTexture?, hidden: IndexSet = [], hidesLining: Bool = false,
               separated: GarmentFit? = nil, silhouette: PetSilhouette? = nil) {
        guard let node = bodyNode, let skin = schoolSkin, let original = skin.baseGeometry, let body = original.firstMaterial,
              !original.elements.isEmpty else { return }
        fitSchoolPose(seat:0,running:false)
        for i in skirtLeaves {
            if separated != nil {
                bones[i].removeFromParentNode()
            } else if bones[i].parent == nil {
                let parent = info.bones[i].parent
                (parent < 0 ? root : bones[parent]).addChildNode(bones[i])
            }
        }
        dressedSilhouette = silhouette
        // Setting geometry on a skinned node also replaces its skinner's baseGeometry.
        // Detach first so cached school geometry survives masks, custom painting and jeans.
        node.skinner = nil
        if let separated {
            let fitted = separated.makeNode(bones:skin.bones,inverses:skin.boneInverseBindTransforms ?? [],compact:true) {
                // Painted layers use the original body atlas. The turned
                // knit rib has its own UVs, independent of that atlas.
                $0.material.name == "vestRib" ? $0.material : OutfitPainter.dress($0.material,with:texture)
            }
            node.geometry = fitted.geometry
            node.skinner = fitted.skinner
            return
        }
        if texture == nil && hidden.isEmpty && !hidesLining {
            node.geometry = original
            node.skinner = skin
            return
        }
        var elements = original.elements, materials = original.materials
        materials[0] = OutfitPainter.dress(body,with:texture)
        if !hidden.isEmpty { elements[0] = MeshReader.element(elements[0],removing:hidden) }
        if hidesLining && elements.count > 1 { elements = [elements[0]]; materials = [materials[0]] }
        let geometry = SCNGeometry(sources:original.sources,elements:elements)
        geometry.materials = materials
        node.geometry = geometry
        node.skinner = SCNSkinner(baseGeometry:geometry,bones:skin.bones,boneInverseBindTransforms:skin.boneInverseBindTransforms,
                                  boneWeights:skin.boneWeights,boneIndices:skin.boneIndices)
    }
    // Extra clips decode on demand. A small cache keeps the playing clip and the
    // next dance, which loads in the background before the current one ends.
    private var clipCache: [PetAction:(values:[Float], frames:Int)] = [:]
    private var cacheOrder: [PetAction] = []
    private var fetching = Set<PetAction>()
    private func clipURL(_ action:PetAction) -> URL? {
        let directory = PetAction.danceTitles[action.rawValue] == nil ? "Motions" : "Dances"
        return Bundle.main.url(forResource:action.rawValue,withExtension:ClipCodec.packedExtension,subdirectory:directory)
            ?? Bundle.main.url(forResource:action.rawValue,withExtension:"clip",subdirectory:directory)
    }
    private func store(_ action:PetAction, _ values:[Float]) {
        clipCache[action] = (values,values.count/(bones.count*10))
        cacheOrder.removeAll { $0 == action }
        cacheOrder.append(action)
        while cacheOrder.count > 3 { clipCache[cacheOrder.removeFirst()] = nil }
    }
    func prepare(_ action:PetAction) throws {
        if clips[action] != nil { return }
        if clipCache[action] != nil {
            cacheOrder.removeAll { $0 == action }; cacheOrder.append(action)
            return
        }
        guard let url = clipURL(action) else { throw PetError("缺少动作 "+action.title) }
        let values: [Float]
        do { values = try ClipCodec.load(url,bones:bones.count) } catch { throw PetError("动作文件损坏") }
        store(action,values)
    }
    /// Decodes a clip off the main thread, so the next dance starts without a hitch.
    func prefetch(_ action:PetAction) {
        guard clips[action] == nil, clipCache[action] == nil, !fetching.contains(action), let url = clipURL(action) else { return }
        fetching.insert(action)
        let count = bones.count
        DispatchQueue.global(qos:.utility).async { [weak self] in
            let values = try? ClipCodec.load(url,bones:count)
            DispatchQueue.main.async {
                guard let self else { return }
                self.fetching.remove(action)
                if let values, self.clipCache[action] == nil { self.store(action,values) }
            }
        }
    }
    func duration(_ a:PetAction) -> Double {
        if let clip=clips[a] {return Double(clip.frames-1)/30}
        guard let cached=clipCache[a] else {return 0}
        return Double(cached.frames-1)/30
    }
    func sample(_ a:PetAction,_ time:Double)->[Transform] {
        var result=rest
        sample(a,time,into:&result)
        return result
    }
    func sample(_ a:PetAction,_ time:Double,into out:inout [Transform]) {
        var lift:Float=0
        defer {actionGaze.fit(a,pose:&out,lift:lift)}
        guard let clip=clips[a] else {
            guard let cached=clipCache[a] else {out=rest;return}
            let last=cached.frames-1
            let f=min(Double(last),max(0,time*30))
            let k=Int(f), t=Float(f-Double(k)), stride=bones.count*10
            let before=max(0,k-1), j=min(k+1,last), after=min(k+2,last)
            // The same Hermite curve as the built-in clips, with tangents from the
            // neighbouring frames, keeps velocity continuous above 30 fps.
            cached.values.withUnsafeBufferPointer { values in
                for b in out.indices {
                    let p=Transform(values,before*stride+b*10), a=Transform(values,k*stride+b*10)
                    let e=Transform(values,j*stride+b*10), n=Transform(values,after*stride+b*10)
                    out[b]=hermite(a,e,PoseTangent(p,a,e),PoseTangent(a,e,n),t)
                }
            }
            return
        }
        let f=min(Double(clip.frames-1),max(0,time*30))
        let k=Int(f), t=Float(f-Double(k)), count=bones.count
        if let heights=clip.lift, heights.count==clip.frames {
            lift=heights[k]+(heights[min(k+1,clip.frames-1)]-heights[k])*t
        }
        if a == .sit && usesSkirtSit, let sf = skirtSitFrames, let st = skirtSitTangents {
            let i=k*count, j=min(k+1,clip.frames-1)*count
            for b in 0..<count {
                out[b]=hermite(sf[i+b],sf[j+b],st[i+b],st[j+b],t)
            }
            return
        }
        let i=clip.offset/10+k*count, j=clip.offset/10+min(k+1,clip.frames-1)*count
        for b in 0..<count {
            out[b]=hermite(frames[i+b],frames[j+b],tangents[i+b],tangents[j+b],t)
        }
    }
    func apply(_ pose:[Transform]) {
        if lastPose.isEmpty {
            for (i,n) in bones.enumerated() {
                n.simdPosition=pose[i].position; n.simdOrientation=pose[i].rotation; n.simdScale=pose[i].scale
            }
            lastPose=pose
            placeHead()
            return
        }
        for (i,n) in bones.enumerated() {
            let t=pose[i], old=lastPose[i]
            if old.position != t.position { n.simdPosition=t.position }
            // The head is written once, with the gaze already on it, below.
            if n !== head, old.rotation.vector != t.rotation.vector { n.simdOrientation=t.rotation }
            if old.scale != t.scale { n.simdScale=t.scale }
            lastPose[i]=t
        }
        placeHead()
    }

    /// The prop chair, hidden while the pet sits on the edge of a window instead.
    var chairHidden: Bool {
        get { root.childNode(withName:"chair",recursively:false)?.isHidden ?? false }
        set { root.childNode(withName:"chair",recursively:false)?.isHidden = newValue }
    }
    /// Height of the chair's seat surface in the seated pose, measured on the skinned prop.
    private(set) lazy var seatHeight: Float? = {
        guard let data = seatVertices, clips[.sit] != nil,
              let seat = info.bones.firstIndex(where:{ $0.name == "Seat_Prop" && $0.parent < 0 }) else { return nil }
        let pose = sample(.sit,duration(.sit)*0.6)
        let t = pose[seat]
        var placed = simd_float4x4(t.rotation)
        placed.columns.0 *= t.scale.x; placed.columns.1 *= t.scale.y; placed.columns.2 *= t.scale.z
        placed.columns.3 = SIMD4(t.position,1)
        let b = info.bones[seat].inverse
        func col(_ i: Int) -> SIMD4<Float> { SIMD4(b[i],b[i+1],b[i+2],b[i+3]) }
        let m = placed*simd_float4x4(columns:(col(0),col(4),col(8),col(12)))
        let hips = pose[actionGaze.chain[0]].position.y
        return data.withUnsafeBytes { raw -> Float? in
            let v = raw.bindMemory(to:Float.self)
            var top: Float?
            for i in 0..<v.count/8 {
                let p = m*SIMD4(v[i*8],v[i*8+1],v[i*8+2],1)
                let n = m*SIMD4(v[i*8+3],v[i*8+4],v[i*8+5],0)
                if n.y > 0.9*simd_length(SIMD3(n.x,n.y,n.z)), p.y < hips { top = max(top ?? p.y,p.y) }
            }
            return top
        }
    }()

    func clearHangingHands(seat: Float, strength: Float = 1) {
        let hips = actionGaze.chain[0]
        let pelvis = bones[hips]
        let heading = pelvis.simdWorldOrientation * rest[hips].rotation.inverse
        guard heading.act(SIMD3<Float>(0,1,0)).y > 0.62 else { return }
        let inverse = heading.inverse
        let origin = pelvis.simdWorldPosition
        func position(_ i: Int) -> SIMD3<Float> {
            inverse.act(bones[i].simdWorldPosition-origin)
        }
        func fade(_ x: Float) -> Float {
            let t = min(1,max(0,x))
            return t*t*(3-2*t)
        }
        for (side, arm, elbow, wrist, handPoints, thigh, knee) in skirtArms {
            // The left hand lands on top of the other hand. Lift the
            // forearm over the approaching knee in both directions,
            // using the seat track so interruptions reverse the same arc.
            if side > 0, seat > 0.0001, seat < 1 {
                let forearm = bones[elbow]
                let reach = bones[wrist].simdWorldPosition - forearm.simdWorldPosition
                let axis = simd_cross(reach,root.simdWorldOrientation.act(SIMD3<Float>(0,1,0)))
                let length = simd_length(axis)
                if length > 1e-6 {
                    let arc = 0.62 * (4*seat*(1-seat)) * min(1,length/0.065)
                    let turn = simd_quatf(angle:arc,axis:axis/length)
                    forearm.simdWorldOrientation = turn * forearm.simdWorldOrientation
                    lastPose[elbow].rotation = forearm.simdOrientation
                }
            }
            guard strength > 0 else { continue }
            let hand = position(wrist)
            let drop = position(elbow).y-hand.y
            // Fade out as the hand lifts toward the waist or reaches across the body.
            let hanging = fade((drop-0.035)/0.045) * fade((side*hand.x-0.035)/0.035)
                        * fade((0.005-hand.y)/0.044) * fade((0.098-abs(hand.z+0.016))/0.026)
            guard hanging > 0 else { continue }
            let spread = fade((side*(position(knee).x-position(thigh).x)-0.020)/0.043)
            var shift: Float = 0
            for i in handPoints {
                let p = position(i)
                let besideHem = fade((p.y+0.166)/0.034) * fade((-0.021-p.y)/0.024)
                // Model-space envelope of the fitted skirt, widening toward the hem.
                let hem = dressedSilhouette == nil ? 0.114 + (0.035+0.115*spread)*min(0.14,max(0,-p.y)) : 0.094 + 0.014*spread
                shift = max(shift,(hem+0.013-side*p.x)*besideHem)
            }
            guard shift > 0 else { continue }
            let turn = simd_quatf(angle:side*min(0.24,shift/max(0.16,position(arm).y-hand.y))*hanging*strength,
                                  axis:heading.act(SIMD3(0,0,1)))
            let upper = bones[arm]
            upper.simdWorldOrientation = turn * upper.simdWorldOrientation
            // Keep the pose cache consistent with the rotation applied to the node.
            lastPose[arm].rotation = upper.simdOrientation
        }
    }

    var gazeOrigin: SIMD3<Float> {
        let point = eyeBindInverse * SIMD4<Float>(0, 1.055, 0.037, 1)
        return SIMD3(point.x, point.y, point.z)
    }

    /// The pointer gaze, kept so every pose written to the head already carries it. A head first written
    /// without the gaze can reach the renderer when a transaction is committed partway through a frame,
    /// and then shows as a one-frame twitch toward the front.
    private(set) var gaze = SIMD2<Float>.zero

    func look(_ direction: SIMD2<Float>) {
        gaze = direction
        placeHead()
        let local = eyeBindInverse * SIMD4(direction.x * 0.0043, direction.y * 0.0028, 0, 0)
        eyes.simdPosition = SIMD3(local.x, local.y, local.z)
    }

    /// The animated head rotation with the gaze turn applied in world space, computed from the pose
    /// rather than the node, so writing it again never adds the turn twice.
    private func placeHead() {
        guard let i = actionGaze.chain.last, lastPose.indices.contains(i) else { return }
        let local = lastPose[i].rotation
        guard gaze != .zero, let parent = head.parent else {
            head.simdOrientation = local
            return
        }
        let turn = simd_quatf(angle: gaze.x * 0.55, axis: SIMD3(0,1,0))
        let tilt = simd_quatf(angle: -gaze.y * 0.28, axis: SIMD3(1,0,0))
        let parentWorld = parent.simdWorldOrientation
        head.simdOrientation = parentWorld.inverse * turn * tilt * parentWorld * local
    }

    func standingPose() -> [Transform] {
        var pose = sample(.hair, 0)
        let indices = Dictionary(uniqueKeysWithValues: bones.indices.map { (info.bones[$0].name, $0) })
        if let coin = indices["Coin_Prop"] { pose[coin] = sample(.clap, 0)[coin] }
        for (i, bone) in info.bones.enumerated() {
            if bone.name.hasPrefix("mixamorig:LeftHand") || bone.name.hasPrefix("mixamorig:RightHand") {
                pose[i] = rest[i]
            }
        }
        apply(pose)

        func align(_ joint: Int, toward child: Int, direction: SIMD3<Float>) {
            let axis = simd_normalize(bones[child].simdWorldPosition - bones[joint].simdWorldPosition)
            let turn = simd_quatf(from: axis, to: simd_normalize(direction))
            bones[joint].simdWorldOrientation = turn * bones[joint].simdWorldOrientation
            pose[joint].rotation = bones[joint].simdOrientation
        }
        for (side, sign) in [("Left", Float(1)), ("Right", Float(-1))] {
            let prefix = "mixamorig:" + side
            guard let arm = indices[prefix + "Arm"], let elbow = indices[prefix + "ForeArm"],
                  let wrist = indices[prefix + "Hand"], let knuckle = indices[prefix + "HandMiddle1"] else { continue }
            // A little space at the elbow keeps the open hand beside the skirt.
            for joint in [arm, elbow] {
                bones[joint].simdOrientation = rest[joint].rotation
                pose[joint].rotation = rest[joint].rotation
            }
            let forearm = SIMD3<Float>(sign * 0.055, -1, 0.13)
            align(arm, toward: elbow, direction: SIMD3(sign * 0.20, -1, -0.035))
            align(elbow, toward: wrist, direction: forearm)
            align(wrist, toward: knuckle, direction: forearm)
        }
        return pose
    }
}

final class Player {
    let character: Character
    var wardrobePose: WardrobePose? {
        didSet {
            // The studio can switch outfits without restarting the clip.
            guard let action, length>0 else { return }
            let duration = character.duration(action)
            sample(action,0,into:&first)
            sample(action,duration,into:&last)
            let aligned = action == .run || zip(first,last).allSatisfy { $0.matchesLoopEndpoint($1) }
            loopBlendDuration = aligned ? 0 : min(0.3, duration*0.2)
        }
    }
    private(set) var action: PetAction?
    private(set) var repeating=false
    private(set) var isDancing = false
    private var loopDance = false
    private var nextDanceIndex = 0
    private var recentDances: [PetAction] = []
    private var lastDropSwitchTime: Double = -10
    /// Live tempo multiplier while dancing (e.g. from NetEase Cloud Music beat sync).
    var danceTempoScale: Double = 1.0
    /// Decaying 0...1 pulse triggered on strong beats while dancing.
    var danceBeatPulse: Double = 0.0
    /// Full live rhythm state from NetEase Cloud Music when beat sync is active.
    var musicState: MusicState = MusicState()
    private var smoothTempoScale: Double = 1.0
    private var danceElapsed: Double = 0.0
    private var lastTickTime: Double?
    private let hipsIndex: Int
    private let neckIndex: Int?
    private let headIndex: Int?
    private var from: [Transform]
    private var first: [Transform], last: [Transform], breathPose: [Transform]
    private let standing: [Transform]
    var keepsHandsClear = true
    // Dressed clip samples already contain the hanging-hand clearance.
    // Ease the procedural pass out of an incoming clip and back into idle.
    private var idleClearance: Float = 1
    private var initialClearance: Float = 1
    private let leftArmChain: [Int]
    private let supportChain: [Int]
    let seatIndex: Int?
    private var releasingWaist = false
    private var loopBlendDuration=0.0
    var entryDuration: Double { enter }
    private(set) var clipTime: Double?
    private var start = 0.0, enter = 0.0, length = 0.0, leave = 0.0
    private(set) var pose: [Transform]
    init(_ character: Character) {
        self.character = character
        let neutral=character.standingPose()
        standing=neutral; from=neutral; pose=neutral
        first=neutral; last=neutral; breathPose=neutral
        var chain = [Int]()
        var joint = character.info.bones.firstIndex { $0.name == "mixamorig:LeftArm" } ?? -1
        while joint >= 0 {
            chain.append(joint)
            joint = character.info.bones[joint].parent
        }
        leftArmChain = chain.reversed()
        seatIndex = character.info.bones.firstIndex { $0.name == "Seat_Prop" }
        chain.removeAll()
        joint = character.info.bones.firstIndex { $0.name == "mixamorig:RightFoot" } ?? -1
        while joint >= 0 {
            chain.append(joint)
            joint = character.info.bones[joint].parent
        }
        supportChain = chain
        hipsIndex = character.info.bones.firstIndex { $0.name.hasSuffix(":Hips") } ?? 0
        neckIndex = character.info.bones.firstIndex { $0.name.hasSuffix(":Neck") }
        headIndex = character.info.bones.firstIndex { $0.name.hasSuffix(":Head") }
        applyPose()
    }
    func idle(_ time:Double)->[Transform] {
        var p=standing
        breathe(time,into:&p)
        return p
    }
    private func breathe(_ time:Double,into p:inout [Transform]) {
        let breath=Float(0.5-0.5*cos(time*2*Double.pi/3.8))
        let i=character.spineIndex
        p[i]=standing[i]
        p[i].position += simd_normalize(standing[i].position)*(0.58*breath)
        p[i].scale *= SIMD3(1+0.018*breath,1+0.011*breath,1+0.032*breath)
        p[i].rotation=p[i].rotation*simd_quatf(angle:breath*0.014,axis:SIMD3(1,0,0))
    }
    private func blend(_ a:[Transform],_ b:[Transform],_ amount:Double) {
        let t=Float(min(1,max(0,amount)))
        let v=t*t*(3-2*t)
        for i in pose.indices { pose[i]=a[i].blended(b[i],v) }
        // A straight pelvis interpolation sinks the planted foot through
        // the floor as the knee folds. Only correct blends involving the chair.
        guard let seatIndex, let root = supportChain.last,
              abs(a[seatIndex].scale.x-b[seatIndex].scale.x)>0.001 else { return }
        func ankle(_ frame:[Transform]) -> Float {
            var p = SIMD3<Float>.zero
            for i in supportChain {
                let joint = frame[i]
                p = joint.position + joint.rotation.act(joint.scale*p)
            }
            return p.y
        }
        let expected = min(0.0653,ankle(a)*(1-v)+ankle(b)*v)
        let lift = max(0,expected-ankle(pose))
        pose[root].position.y += lift
    }
    private func applyPose() {
        // Show the chair at full size before the body reaches it. Keep the
        // original blend in pose for clothing and interrupted transitions.
        if let i = seatIndex, pose[i].scale.x > 0.0001, pose[i].scale.x < 1 {
            let track = pose[i]
            let t = track.scale.x
            let size = 1-(1-t)*(1-t)*(1-t)*(1-t)
            pose[i].scale *= size/t
            pose[i].position.z -= 0.024*(size-t)
            character.apply(pose)
            pose[i] = track
        } else {
            character.apply(pose)
        }
        if keepsHandsClear {
            let seat = seatIndex.map { pose[$0].scale.x } ?? 0
            let strength = wardrobePose == nil ? 1 : idleClearance
            if strength > 0 || (seat > 0.0001 && seat < 1) {
                character.clearHangingHands(seat:seat,strength:strength)
            }
        }
    }
    func resetToIdle(at time:Double) {
        action=nil
        idleClearance=1
        clipTime=nil
        repeating=false
        isDancing=false
        loopDance=false
        danceElapsed=0
        lastTickTime=time
        smoothTempoScale=1.0
        danceTempoScale=1.0
        danceBeatPulse=0
        musicState=MusicState()
        pose=idle(time)
        applyPose()
    }
    func returnToIdle(at time:Double) {
        isDancing=false
        loopDance=false
        danceTempoScale=1.0
        danceBeatPulse=0
        musicState=MusicState()
        tick(time)
        repeating=false
        guard action != nil else{return}
        // Blend directly from the visible pose, even in the middle of a loop.
        initialClearance=idleClearance
        last=pose;start=time;enter=0;length=0;leave=0.32
    }
    func play(_ next: PetAction, at time:Double, repeating:Bool=false) {
        isDancing=false
        loopDance=false
        danceTempoScale=1.0
        danceBeatPulse=0
        musicState=MusicState()
        tick(time)
        _ = begin(next,at:time,repeating:repeating)
    }
    /// Optional genre lock applied to random dancing and music dancing.
    var danceStyleFilter: DanceStyleFilter = .all
    private var activeDanceShow: [PetAction] {
        let filtered = PetAction.danceShow.filter { danceStyleFilter.matches($0) }
        return filtered.isEmpty ? PetAction.danceShow : filtered
    }
    /// Immediately switches to another dance in the active style filter.
    func nextDance(at time: Double) {
        guard isDancing else { startDancing(at: time); return }
        tick(time)
        let show = activeDanceShow
        guard !show.isEmpty else { return }
        if !musicState.rhythmActive {
            let candidates = show.filter { $0 != action }
            if let picked = candidates.randomElement() ?? show.first,
               begin(picked, at: time, repeating: false, dance: true) {
                isDancing = true
                return
            }
        }
        advanceDance(at: time)
    }
    /// Samples and holds an exact frame (`0...1`) of `action` (used by Pose Mode and 4K Postcard Studio).
    func freezePose(_ next: PetAction, fraction: Double) {
        do { try character.prepare(next) } catch { return }
        isDancing = false
        loopDance = false
        repeating = true
        action = next
        let dur = max(0.001, character.duration(next))
        let clamped = min(1.0, max(0.0, fraction))
        let t = dur * clamped
        sample(next, t, into: &pose)
        character.apply(pose)
        clipTime = t
        start = ProcessInfo.processInfo.systemUptime - t
        enter = 0
        length = dur
    }
    func startDancing(at time:Double, loop:Bool=false) {
        if isDancing {
            if loop { loopDance = true }
            return
        }
        tick(time)
        loopDance = loop
        nextDanceIndex=0
        advanceDance(at:time)
    }
    private func pickEnergyMatchedDance(forceHype: Bool = false) -> PetAction? {
        let show = activeDanceShow
        guard !show.isEmpty else { return nil }
        let targetEnergy: ClosedRange<Int>
        if forceHype {
            targetEnergy = 3...3
        } else {
            switch musicState.energy {
            case .calm: targetEnergy = 1...1
            case .groove: targetEnergy = 1...2
            case .hype: targetEnergy = 2...3
            }
        }
        let recentSet = Set(recentDances.suffix(min(18, max(1, show.count / 3))))
        let tier = show.filter { targetEnergy.contains($0.danceRhythm.energy) }
        let freshTier = tier.filter { !recentSet.contains($0) && $0 != action }
        if let picked = freshTier.randomElement() { return picked }
        if let picked = tier.filter({ $0 != action }).randomElement() { return picked }
        let freshAll = show.filter { !recentSet.contains($0) && $0 != action }
        return freshAll.randomElement() ?? show.randomElement()
    }

    private func advanceDance(at time:Double, forceHype: Bool = false) {
        let show = activeDanceShow
        guard !show.isEmpty else { isDancing = false; loopDance = false; return }
        if musicState.rhythmActive {
            for _ in 0..<8 {
                guard let next = pickEnergyMatchedDance(forceHype: forceHype) else { break }
                if begin(next, at: time, repeating: false, dance: true) {
                    isDancing = true
                    recentDances.append(next)
                    if recentDances.count > 40 { recentDances.removeFirst() }
                    if let upcoming = pickEnergyMatchedDance() {
                        character.prefetch(upcoming)
                    }
                    return
                }
            }
        }
        if nextDanceIndex >= show.count, loopDance {
            nextDanceIndex = 0
        }
        while nextDanceIndex < show.count {
            let next = show[nextDanceIndex]
            nextDanceIndex+=1
            if begin(next,at:time,repeating:false,dance:true) {
                isDancing=true
                let prefetchIndex = nextDanceIndex < show.count ? nextDanceIndex : (loopDance ? 0 : -1)
                if prefetchIndex >= 0 {
                    character.prefetch(show[prefetchIndex])
                }
                return
            }
        }
        isDancing=false
        loopDance=false
    }
    // Fit the sampled endpoints too, so interrupted clips and loops blend
    // out of the same leg positions that were shown on screen.
    private func sample(_ action: PetAction, _ time: Double, into frame: inout [Transform]) {
        character.sample(action,time,into:&frame)
        wardrobePose?.fit(&frame,action:action,time:time)
    }
    private func begin(_ next: PetAction, at time:Double, repeating:Bool, dance:Bool=false) -> Bool {
        do {try character.prepare(next)} catch {NSLog("%@",error.localizedDescription);return false}
        self.repeating=repeating
        initialClearance=idleClearance
        from=pose
        sample(next,0,into:&first)
        sample(next,character.duration(next),into:&last)
        let riseFirst = action == .sit && next != .sit && time-start < enter+length+leave*0.6
        let reseat=action == .sit && next == .sit
        releasingWaist = (action == .coinToss || action == .peace) && next.rawValue == "Waving"
        action=next; start=time; danceElapsed=0; lastTickTime=time
        enter = next == .sit && !reseat ? 1.12 : (riseFirst ? 1.08 : (next == .peace ? 0.65 : 0.34))
        length=character.duration(next)
        if dance {
            // Linked captures can preserve their momentum through a shorter blend.
            if isDancing, zip(from,first).allSatisfy({ start,end in
                simd_distance_squared(start.position,end.position)<0.0025 &&
                abs(simd_dot(start.rotation.vector,end.rotation.vector))>0.98
            }) {enter=0.10}
            length=max(length,0.42)
        }
        clipTime=nil
        let aligned = next == .run || zip(first,last).allSatisfy { $0.matchesLoopEndpoint($1) }
        loopBlendDuration = aligned ? 0 : min(0.3, length*0.2)
        if next == .run { length *= 3 }
        leave = next == .sit ? 1.08 : 0.42
        return true
    }
    func tick(_ time:Double) {
        let dt = lastTickTime.map { max(0, min(0.1, time - $0)) } ?? 0
        lastTickTime = time
        clipTime=nil
        guard let a=action else { idleClearance=1; breathe(time,into:&pose); applyPose(); return }
        idleClearance=0
        breathe(time,into:&breathPose)
        let t: Double
        if isDancing {
            let targetScale: Double
            if musicState.rhythmActive && musicState.bpm > 0 {
                let rhythm = a.danceRhythm
                var baseRate = min(1.40, max(0.74, musicState.bpm / max(60.0, rhythm.bpm)))
                // Gentle sway during quiet/drumless intros instead of frantic dancing.
                if musicState.energy == .calm && musicState.bassLevel < 0.08 {
                    baseRate = min(baseRate, 0.82)
                }
                // Phase-Locked Time Warping: nudge clip phase smoothly onto the musical beat phase.
                var phaseAdj = 0.0
                if danceElapsed >= enter {
                    let clipBeats = (danceElapsed - enter - rhythm.offset) * rhythm.bpm / 60.0
                    let rawClip = clipBeats.truncatingRemainder(dividingBy: 1.0)
                    let clipPhase = rawClip < 0 ? rawClip + 1.0 : rawClip
                    var err = musicState.beatPhase - clipPhase
                    if err > 0.5 { err -= 1.0 }
                    if err < -0.5 { err += 1.0 }
                    phaseAdj = min(0.14, max(-0.14, err * 0.35))
                }
                targetScale = min(MusicBeatTracker.maxScale, max(MusicBeatTracker.minScale, baseRate * (1.0 + phaseAdj)))
            } else {
                targetScale = min(MusicBeatTracker.maxScale, max(MusicBeatTracker.minScale, danceTempoScale))
            }
            smoothTempoScale += (targetScale - smoothTempoScale) * min(1, dt * 6.5)
            let rate = danceElapsed >= enter ? smoothTempoScale : 1.0
            danceElapsed += dt * rate
            t = danceElapsed
        } else {
            smoothTempoScale = 1.0
            t = max(0,time-start)
        }
        if t < enter {
            let k=t/enter
            idleClearance=initialClearance*(1-simd_smoothstep(Float(0),1,Float(k)))
            blend(from,first,k)
            if a.rawValue == "Female_Dance_Pose_2" { wardrobePose?.crossStep(&pose,progress:Float(k)) }
            if releasingWaist, let arm = leftArmChain.last {
                // The left hand takes an outward arc as it leaves the waist.
                let parent = leftArmChain.dropLast().reduce(simd_quatf(real:1,imag:.zero)) { $0 * pose[$1].rotation }
                let arc = sin(Float(k)*Float.pi)
                let outward = simd_quatf(angle:0.18*arc*arc,axis:parent.inverse.act(SIMD3(0,0,1)))
                pose[arm].rotation = outward * pose[arm].rotation
            }
        } else if repeating {
            let duration=character.duration(a)
            let seam=loopBlendDuration
            let phase=(t-enter).truncatingRemainder(dividingBy:duration+seam)
            if phase<duration || seam==0 {clipTime=phase;sample(a,phase,into:&pose)}
            else {blend(last,first,(phase-duration)/seam)}
        } else if t<enter+length {
            let motion=t-enter
            let remaining = (enter + length) - t
            // Bar-aligned transition near the end of a clip, or high-energy drop switch on chorus impact.
            if isDancing && musicState.rhythmActive {
                let onBarDownbeat = musicState.beatCount > 0 && (musicState.beatCount % 4 == 0) && musicState.beatPhase < 0.16
                if remaining < 0.45 && motion > 1.2 && onBarDownbeat {
                    sample(a, motion, into: &pose)
                    advanceDance(at: time)
                    if !isDancing { start = time; enter = 0; length = 0 }
                    applyPose()
                    return
                }
                if musicState.dropPulse > 0.72 && motion > 2.2 && a.danceRhythm.energy < 3 && (time - lastDropSwitchTime > 6.0) {
                    lastDropSwitchTime = time
                    sample(a, motion, into: &pose)
                    advanceDance(at: time, forceHype: true)
                    if !isDancing { start = time; enter = 0; length = 0 }
                    applyPose()
                    return
                }
            }
            let local=a == .run ? motion.truncatingRemainder(dividingBy:character.duration(a)) : motion
            clipTime=local
            sample(a,local,into:&pose)
            if isDancing {
                let pulse = Float(min(1, max(0, musicState.rhythmActive ? musicState.beatPulse : danceBeatPulse)))
                if musicState.rhythmActive {
                    let energyAmp: Float = musicState.energy == .hype ? 1.0 : (musicState.energy == .groove ? 0.72 : 0.45)
                    let phaseRad = Float(musicState.beatPhase * 2.0 * Double.pi)
                    let drop = Float(min(1, max(0, musicState.dropPulse)))
                    // 1. Rhythmic head nod synchronized to the continuous beat phase + kick accent.
                    let nod = (sin(phaseRad) * 0.032 + pulse * 0.038) * energyAmp
                    if let neck = neckIndex {
                        pose[neck].rotation = pose[neck].rotation * simd_quatf(angle: nod * 0.45, axis: SIMD3(1, 0, 0))
                    }
                    if let head = headIndex {
                        pose[head].rotation = pose[head].rotation * simd_quatf(angle: nod * 0.55, axis: SIMD3(1, 0, 0))
                    }
                    // 2. Elastic chest/spine groove on kick and chorus drop.
                    let spineAngle = (pulse * 0.058 + drop * 0.035) * energyAmp
                    if spineAngle > 0.002 {
                        let i = character.spineIndex
                        pose[i].rotation = pose[i].rotation * simd_quatf(angle: spineAngle, axis: SIMD3(1, 0, 0))
                    }
                    // 3. Subtle grounded hip bounce on strong beats.
                    if pulse > 0.01 {
                        pose[hipsIndex].position.y -= pulse * 0.011 * energyAmp
                    }
                } else if pulse > 0.01 {
                    let i = character.spineIndex
                    pose[i].rotation = pose[i].rotation * simd_quatf(angle: pulse * 0.032, axis: SIMD3(1, 0, 0))
                }
            }
        } else if isDancing {
            // Start the next clip from the final dance pose without an idle transition.
            pose=last
            advanceDance(at:time)
            if !isDancing {start=time;enter=0;length=0}
        } else if t<enter+length+leave {
            let k=(t-enter-length)/leave
            let start:Float = length == 0 ? initialClearance : 0
            idleClearance=start+(1-start)*simd_smoothstep(Float(0),1,Float(k))
            blend(last,breathPose,k)
            if a.rawValue == "Female_Dance_Pose_2" { wardrobePose?.crossStep(&pose,progress:1-Float(k)) }
        } else { action=nil;idleClearance=1;pose=breathPose }
        applyPose()
    }
}
