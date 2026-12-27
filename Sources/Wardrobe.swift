import AppKit
import SceneKit
import ImageIO
import UniformTypeIdentifiers
import os
import simd

/// Garment slots accept fitted meshes, pattern variations or UV layers.
/// Accessories are separate models that follow one bone.
enum WardrobeSlot: String, Codable, CaseIterable, Identifiable {
    case top, bottom, legwear, shoes, accessory
    var id: String { rawValue }
    var title: String {
        switch self {
        case .top: return "上衣"
        case .bottom: return "下装"
        case .legwear: return "袜子"
        case .shoes: return "鞋子"
        case .accessory: return "饰品"
        }
    }
    /// Shown in this order in the wardrobe.
    static let garments: [Self] = [.top, .bottom, .legwear, .shoes]
    /// Painted in this order, so a top covers a tucked-in hem and shoes cover socks.
    static let paintOrder: [Self] = [.legwear, .shoes, .bottom, .top]
}

/// Procedural surface detail for a garment region: a tiling height field turned into a
/// tangent-space normal map, plus the region's specular level.
enum Fabric: String, Codable, CaseIterable, Identifiable {
    case none, cotton, knit, denim, leather, silk
    var id: String { rawValue }
    var title: String {
        switch self {
        case .none: return "无"
        case .cotton: return "棉布"
        case .knit: return "针织"
        case .denim: return "牛仔"
        case .leather: return "皮革"
        case .silk: return "丝绸"
        }
    }
    /// Converts the height gradient (per pattern period) into a surface tilt.
    var amplitude: Float {
        switch self {
        case .none: return 0
        case .cotton: return 0.07
        case .knit: return 0.11
        case .denim: return 0.09
        case .leather: return 0.08
        case .silk: return 0.03
        }
    }
    var specular: Float {
        switch self {
        case .none: return 14
        case .cotton: return 10
        case .knit: return 6
        case .denim: return 12
        case .leather: return 90
        case .silk: return 120
        }
    }
    /// Height in -1...1 at pattern coordinates, one unit per repeat.
    func height(_ u: Float, _ v: Float) -> Float {
        let tau = 2*Float.pi
        switch self {
        case .none: return 0
        case .cotton: // Plain weave: alternating warp and weft bumps.
            return sin(tau*u)*sin(tau*v)
        case .knit: // Ribbed columns of V-shaped loops.
            let c = u-floor(u)-0.5
            return 0.6*cos(tau*(v+1.2*abs(c)))+0.4*cos(tau*u)
        case .denim: // Twill diagonals with a faint cross thread.
            return 0.8*sin(tau*(u+v))+0.2*sin(3*tau*(u-v))
        case .leather: // Pebbled grain from two octaves of value noise.
            return (0.7*Self.noise(u*0.8,v*0.8)+0.3*Self.noise(u*2.1+7,v*2.1+3))*2-1
        case .silk: // Fine horizontal sheen lines.
            return sin(2*tau*v)
        }
    }
    private static func noise(_ u: Float, _ v: Float) -> Float {
        func hash(_ x: Int32, _ y: Int32) -> Float {
            var h = UInt32(bitPattern: x &* 374_761_393 &+ y &* 668_265_263)
            h = (h ^ (h >> 13)) &* 1_274_126_177
            return Float((h ^ (h >> 16)) & 0xffff)/65535
        }
        let x = floor(u), y = floor(v)
        let fx = u-x, fy = v-y
        let sx = fx*fx*(3-2*fx), sy = fy*fy*(3-2*fy)
        let i = Int32(x), j = Int32(y)
        let top = hash(i,j)+(hash(i+1,j)-hash(i,j))*sx
        let bottom = hash(i,j+1)+(hash(i+1,j+1)-hash(i,j+1))*sx
        return top+(bottom-top)*sy
    }
}

/// One imported wardrobe item: a folder with item.json and the files it names.
struct WardrobeItem: Identifiable, Equatable {
    struct Spec: Codable, Equatable {
        var name: String
        var slot: WardrobeSlot
        /// UV-space colour layer; its alpha is the region it covers.
        var overlay: String?
        /// UV-space region (alpha, or brightness when opaque) for fabric or tint without new colour.
        var mask: String?
        /// UV-space tangent normal map used inside the region instead of the fabric pattern.
        var normal: String?
        /// "#RRGGBB"; recolours the region and keeps its shading.
        var tint: String?
        var fabric: Fabric?
        var fabricScale: Double?
        /// Imported characters with several textured parts: which part to paint.
        var part: String?
        /// Garment model (FBX, USDZ, SCN, DAE or OBJ) modelled around the exported body, skinned like the body.
        var mesh: String?
        /// Reuse a built-in cut and all of its animation corrections.
        var pattern: String?
        var follow: GarmentFollow?
        /// Hide the clothing this garment replaces, such as the original skirt. Defaults to on for bottoms.
        var hideOriginal: Bool?
        /// Use the garment's own rig weights, or transfer them from the body.
        var weights: GarmentWeights?
        /// Accessory model (USDZ, SCN, DAE or OBJ).
        var model: String?
        /// Bone role such as Head, LeftHand or RightFoot.
        var bone: String?
        /// Accessories: offset from the bone in metres, rotation in degrees, uniform scale.
        /// Garments: offset in metres and uniform scale about the feet.
        var position: [Float]?
        var rotation: [Float]?
        var scale: Float?
    }
    let id: String
    let folder: URL
    var spec: Spec

    func file(_ name: String?) -> URL? {
        guard let name, Self.isPlainName(name) else { return nil }
        return folder.appendingPathComponent(name)
    }
    static func isPlainName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains(":")
    }
    var isAccessory: Bool { spec.slot == .accessory }
    var isBuiltin: Bool { BuiltinClothing.items.contains { $0.id == id } || BuiltinAccessory(rawValue: id) != nil }
    var patternTemplate: WardrobeItem? {
        guard let pattern = spec.pattern, pattern != BuiltinClothing.bareLegs else { return nil }
        return BuiltinClothing.items.first { $0.id == pattern && $0.spec.slot == spec.slot }
    }
    var isGarment: Bool { !isAccessory && (spec.mesh != nil || patternTemplate != nil) }
    var paints: Bool { !isAccessory && !isGarment && (spec.overlay != nil || spec.mask != nil) }
    /// Everything that changes how the garment is fitted to the body.
    var fitKey: String {
        [id, spec.pattern ?? spec.mesh ?? "", (spec.position ?? []).map { String($0) }.joined(separator:","), String(spec.scale ?? 1),
         (spec.follow ?? .auto).rawValue, spec.hideOriginal.map { String($0) } ?? "-", (spec.weights ?? .auto).rawValue].joined(separator:"|")
    }
    /// Everything that changes the garment's own surface.
    var lookKey: String { [spec.tint ?? "", (spec.fabric ?? .none).rawValue, String(spec.fabricScale ?? 1)].joined(separator:"|") }
    /// Everything that changes the painted textures.
    var textureKey: String {
        [id, spec.overlay ?? "", spec.mask ?? "", spec.normal ?? "", spec.tint ?? "",
         (spec.fabric ?? .none).rawValue, String(spec.fabricScale ?? 1), spec.part ?? ""].joined(separator:"|")
    }
    var summary: String {
        if isBuiltin { return "内置" }
        if isAccessory { return "挂在" + WardrobeBones.title(spec.bone ?? "Head") }
        var parts = [patternTemplate?.spec.name ?? (isGarment ? "服装模型" : (spec.overlay != nil ? "贴图" : "遮罩"))]
        if isGarment, let follow = spec.follow, follow != .auto { parts.append(follow == .skirt ? "裙摆" : "贴身") }
        if let fabric = spec.fabric, fabric != .none { parts.append(fabric.title) }
        if spec.tint != nil { parts.append("改色") }
        if spec.normal != nil { parts.append("法线") }
        return parts.joined(separator:" · ")
    }
}

/// The items one character wears. Stored with the profile and applied with it.
struct Outfit: Codable, Equatable {
    /// Slot raw value to item id, for the four garment slots.
    var worn: [String:String] = [:]
    var accessories: [String] = []

    /// Legacy built-in IDs kept only to read saved outfits.
    static let retiredShoe = "misaka-black-loafers"
    static let retiredBottom = "otoha-yoga-leggings"
    static let renamed = ["misaka-cotton-tee":BuiltinClothing.tee,"misaka-straight-jeans":BuiltinClothing.jeans,
                          "misaka-patent-mary-janes":BuiltinClothing.maryJanes]
    init(worn: [String:String] = [:], accessories: [String] = []) {
        self.worn = worn
        self.accessories = accessories
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        worn = try fields.decodeIfPresent([String:String].self, forKey: .worn) ?? [:]
        accessories = try fields.decodeIfPresent([String].self, forKey: .accessories) ?? []
        // Restore the original garment only in the slot of a retired piece.
        if worn[WardrobeSlot.shoes.rawValue] == Self.retiredShoe { worn[WardrobeSlot.shoes.rawValue] = nil }
        if worn[WardrobeSlot.bottom.rawValue] == Self.retiredBottom { worn[WardrobeSlot.bottom.rawValue] = nil }
        // Built-in pieces saved under the app's earlier name.
        for (key,value) in worn { if let renamed = Self.renamed[value] { worn[key] = renamed } }
    }

    func resolve(_ items: [WardrobeItem]) -> (layers: [WardrobeItem], garments: [WardrobeItem], accessories: [WardrobeItem]) {
        let byID = Dictionary(items.map { ($0.id,$0) }, uniquingKeysWith: { a,_ in a })
        let chosen = WardrobeSlot.paintOrder.compactMap { slot in
            worn[slot.rawValue].flatMap { byID[$0] }.flatMap { $0.spec.slot == slot ? $0 : nil }
        }
        let extras = accessories.compactMap { byID[$0] }.filter { $0.isAccessory && $0.spec.model != nil }
        return (chosen.filter(\.paints), chosen.filter(\.isGarment), extras)
    }
}

enum WardrobeBones {
    static let roles = ["Head","Neck","Spine2","Spine1","Spine","Hips"] + ["Left","Right"].flatMap { side in
        ["Shoulder","Arm","ForeArm","Hand","UpLeg","Leg","Foot","ToeBase"].map { side+$0 }
    }
    static func title(_ role: String) -> String {
        let names = ["Head":"头","Neck":"脖子","Spine2":"上胸","Spine1":"胸口","Spine":"腰","Hips":"臀部",
                     "Shoulder":"肩","Arm":"上臂","ForeArm":"前臂","Hand":"手","UpLeg":"大腿","Leg":"小腿",
                     "Foot":"脚","ToeBase":"脚尖"]
        if let name = names[role] { return name }
        for (prefix,side) in [("Left","左"),("Right","右")] where role.hasPrefix(prefix) {
            return side + (names[String(role.dropFirst(prefix.count))] ?? role)
        }
        return role
    }
}

/// A named outfit combination that can be switched in one click or auto-applied during music dancing.
struct OutfitPreset: Codable, Equatable, Identifiable {
    var id: String
    var name: String
    var outfit: Outfit
    var isBuiltin: Bool = false

    static let originalDefaults: [OutfitPreset] = {
        var casual = Outfit()
        for item in BuiltinClothing.denimSet { casual.worn[item.spec.slot.rawValue] = item.id }
        return [
            OutfitPreset(id: "preset-school", name: "校服原版", outfit: Outfit(), isBuiltin: true),
            OutfitPreset(id: "preset-casual", name: "休闲牛仔", outfit: casual, isBuiltin: true),
            OutfitPreset(id: "preset-lounge", name: "居家睡衣", outfit: Nightwear.outfit(nil), isBuiltin: true)
        ]
    }()
}

enum WardrobeImport {
    case folder, package, overlay(WardrobeSlot), mask(WardrobeSlot), garment(WardrobeSlot), model
}

extension Library {
    func wardrobeFolder(_ profile: String) -> URL {
        profile == "original"
            ? directory.appendingPathComponent("Wardrobe").appendingPathComponent("original")
            : folder(profile).appendingPathComponent("Wardrobe")
    }
    func wardrobe(_ profile: String) -> [WardrobeItem] {
        let root = wardrobeFolder(profile)
        let folders = (try? FileManager.default.contentsOfDirectory(at:root,includingPropertiesForKeys:[.creationDateKey],
                                                                    options:[.skipsHiddenFiles])) ?? []
        let items: [(Date,WardrobeItem)] = folders.compactMap { folder in
            guard folder.pathExtension != "partial",
                  let data = try? Data(contentsOf:folder.appendingPathComponent("item.json")),
                  let spec = try? JSONDecoder().decode(WardrobeItem.Spec.self,from:data) else { return nil }
            // Keep custom colours on disk, but don't offer a cut we can no longer render.
            guard spec.pattern != Outfit.retiredBottom else { return nil }
            let created = (try? folder.resourceValues(forKeys:[.creationDateKey]).creationDate) ?? .distantPast
            return (created,WardrobeItem(id:folder.lastPathComponent,folder:folder,spec:spec))
        }
        let builtins: [WardrobeItem] = profile == "original"
            ? BuiltinClothing.items + CompanionMilestone.unlockedAccessories(for: companionStats, unlockAll: unlockAllAccessories).map { $0.makeWardrobeItem() }
            : []
        return builtins + items.sorted { $0.0 < $1.0 }.map(\.1)
    }

    /// Exports one custom wardrobe item folder as a single `.otoha-outfit` archive.
    func exportOutfitPackage(_ item: WardrobeItem, to destination: URL) throws {
        guard !item.isBuiltin else { throw PetError("内置服饰随应用提供，无需导出分享包。") }
        let files = FileManager.default
        let temp = files.temporaryDirectory.appendingPathComponent("otoha-pkg-\(UUID().uuidString)")
        try files.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: temp) }
        let staging = temp.appendingPathComponent("outfit")
        try files.copyItem(at: item.folder, to: staging)
        // Exclude local fit caches from shared packages.
        try? files.removeItem(at: staging.appendingPathComponent("fit-cache"))
        // Edits that are not applied to the desktop yet are part of the shared look.
        try save(WardrobeItem(id:item.id,folder:staging,spec:item.spec))
        if files.fileExists(atPath: destination.path) { try files.removeItem(at: destination) }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        proc.arguments = ["-c", "-k", "--sequesterRsrc", "--keepParent", staging.path, destination.path]
        try proc.run()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else { throw PetError("打包 .otoha-outfit 失败") }
    }

    /// Imports a `.otoha-outfit` archive into `profile`'s wardrobe.
    func importOutfitPackage(from source: URL, profile: String) throws -> WardrobeItem {
        let files = FileManager.default
        let temp = files.temporaryDirectory.appendingPathComponent("otoha-unpack-\(UUID().uuidString)")
        try files.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: temp) }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        proc.arguments = ["-x", "-k", source.path, temp.path]
        try proc.run()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else { throw PetError("无法解压 \(source.lastPathComponent)") }
        // Locate item.json either at root or one folder deep.
        let direct = temp.appendingPathComponent("item.json")
        let itemFolder: URL
        if files.fileExists(atPath: direct.path) {
            itemFolder = temp
        } else if let sub = (try? files.contentsOfDirectory(at: temp, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]))?
            .first(where: { files.fileExists(atPath: $0.appendingPathComponent("item.json").path) }) {
            itemFolder = sub
        } else {
            throw PetError("分享包里找不到 item.json")
        }
        return try importWardrobe(itemFolder, as: .folder, profile: profile)
    }
    /// Copies the source into the character's wardrobe and checks that every named file loads.
    func importWardrobe(_ source: URL, as kind: WardrobeImport, profile: String) throws -> WardrobeItem {
        let files = FileManager.default
        let root = wardrobeFolder(profile)
        try files.createDirectory(at:root,withIntermediateDirectories:true)
        let id = UUID().uuidString
        let destination = root.appendingPathComponent(id)
        let staging = destination.appendingPathExtension("partial")
        defer { try? files.removeItem(at:staging) }
        let name = source.deletingPathExtension().lastPathComponent
        var spec: WardrobeItem.Spec
        switch kind {
        case .package:
            return try importOutfitPackage(from: source, profile: profile)
        case .folder:
            let data = try Data(contentsOf:source.appendingPathComponent("item.json"))
            do { spec = try JSONDecoder().decode(WardrobeItem.Spec.self,from:data) }
            catch { throw PetError("item.json 格式不对：" + error.localizedDescription) }
            try files.copyItem(at:source,to:staging)
        case .overlay(let slot), .mask(let slot):
            try files.createDirectory(at:staging,withIntermediateDirectories:true)
            let file = (kind.isOverlay ? "overlay." : "mask.") + source.pathExtension.lowercased()
            try files.copyItem(at:source,to:staging.appendingPathComponent(file))
            spec = WardrobeItem.Spec(name:name,slot:slot)
            if kind.isOverlay { spec.overlay = file } else { spec.mask = file; spec.fabric = .cotton }
        case .garment(let slot):
            try files.createDirectory(at:staging,withIntermediateDirectories:true)
            let file = source.lastPathComponent
            try files.copyItem(at:source,to:staging.appendingPathComponent(file))
            Self.copySidecars(of:source,into:staging)
            spec = WardrobeItem.Spec(name:name,slot:slot,mesh:file,position:[0,0,0],scale:1)
        case .model:
            try files.createDirectory(at:staging,withIntermediateDirectories:true)
            let file = source.lastPathComponent
            try files.copyItem(at:source,to:staging.appendingPathComponent(file))
            // An OBJ keeps its materials in a sidecar file of the same name.
            let sidecar = source.deletingPathExtension().appendingPathExtension("mtl")
            if source.pathExtension.lowercased() == "obj", files.fileExists(atPath:sidecar.path) {
                try files.copyItem(at:sidecar,to:staging.appendingPathComponent(sidecar.lastPathComponent))
            }
            spec = WardrobeItem.Spec(name:name,slot:.accessory,model:file,bone:"Head",position:[0,0,0],rotation:[0,0,0],scale:1)
        }
        if spec.pattern != nil && profile != "original" { throw PetError("内置版型只适用于音羽") }
        if let mesh = spec.mesh, mesh.lowercased().hasSuffix(".fbx"), let url = WardrobeItem(id:id,folder:staging,spec:spec).file(mesh) {
            try GarmentMesh.convertFBX(url,into:staging.appendingPathComponent(GarmentMesh.fbxCache))
        }
        let item = WardrobeItem(id:id,folder:staging,spec:spec)
        try Self.validate(item)
        try files.moveItem(at:staging,to:destination)
        let saved = WardrobeItem(id:id,folder:destination,spec:spec)
        try save(saved)
        return saved
    }
    /// An OBJ keeps materials in a sidecar file and both may name textures beside them.
    private static func copySidecars(of source: URL, into folder: URL) {
        guard source.pathExtension.lowercased() == "obj" else { return }
        let files = FileManager.default
        let mtl = source.deletingPathExtension().appendingPathExtension("mtl")
        guard let text = try? String(contentsOf:mtl,encoding:.utf8) else { return }
        try? files.copyItem(at:mtl,to:folder.appendingPathComponent(mtl.lastPathComponent))
        for line in text.split(whereSeparator:\.isNewline) where line.trimmingCharacters(in:.whitespaces).lowercased().hasPrefix("map_") {
            guard let name = line.split(separator:" ").last.map(String.init), WardrobeItem.isPlainName(name) else { continue }
            let texture = source.deletingLastPathComponent().appendingPathComponent(name)
            try? files.copyItem(at:texture,to:folder.appendingPathComponent(name))
        }
    }
    private static func validate(_ item: WardrobeItem) throws {
        let spec = item.spec
        for name in [spec.overlay,spec.mask,spec.normal,spec.model,spec.mesh].compactMap({ $0 }) {
            guard let url = item.file(name), FileManager.default.fileExists(atPath:url.path) else {
                throw PetError("找不到服饰文件 \(name)")
            }
        }
        if spec.pattern != nil {
            guard item.patternTemplate != nil else { throw PetError("版型不存在或与衣物槽位不符") }
            guard spec.mesh == nil, spec.overlay == nil, spec.mask == nil, spec.normal == nil,
                  spec.model == nil, spec.part == nil, spec.position == nil, spec.rotation == nil,
                  spec.scale == nil, spec.bone == nil, spec.weights == nil, spec.follow == nil,
                  spec.hideOriginal == nil, (0.5...4).contains(spec.fabricScale ?? 1) else {
                throw PetError("复用版型只接受名称、槽位、版型、颜色和面料设置，纹理大小应在 0.5 到 4 之间")
            }
        } else if spec.slot == .accessory {
            guard let url = item.file(spec.model) else { throw PetError("饰品缺少模型文件") }
            guard WardrobeModels.load(url) != nil else { throw PetError("无法读取饰品模型 \(url.lastPathComponent)") }
        } else if spec.mesh != nil {
            _ = try GarmentMesh.load(item)
        } else {
            guard spec.overlay != nil || spec.mask != nil else { throw PetError("服饰需要贴图（overlay）或遮罩（mask）") }
            for name in [spec.overlay,spec.mask,spec.normal].compactMap({ $0 }) {
                guard let url = item.file(name), OutfitPainter.image(url) != nil else { throw PetError("无法读取图片 \(name)") }
            }
        }
        if let tint = spec.tint, OutfitPainter.color(tint) == nil { throw PetError("颜色 \(tint) 应为 #RRGGBB") }
    }
    func save(_ item: WardrobeItem) throws {
        guard !item.isBuiltin else { throw PetError("内置服饰随应用提供") }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]
        try encoder.encode(item.spec).write(to:item.folder.appendingPathComponent("item.json"),options:.atomic)
    }
    func trashWardrobe(_ item: WardrobeItem) throws {
        guard !item.isBuiltin else { throw PetError("内置服饰随应用提供") }
        try FileManager.default.trashItem(at:item.folder,resultingItemURL:nil)
    }
}

private extension WardrobeImport {
    var isOverlay: Bool { if case .overlay = self { return true } else { return false } }
}

/// Accessory models load once and are cloned for every view that wears them.
enum WardrobeModels {
    private static var cache: [URL:SCNNode] = [:]
    static func load(_ url: URL) -> SCNNode? {
        if let node = cache[url] { return node }
        guard let scene = try? SCNScene(url:url,options:[.checkConsistency:true]) else { return nil }
        let node = SCNNode()
        for child in scene.rootNode.childNodes { node.addChildNode(child) }
        var hasGeometry = false
        node.enumerateHierarchy { n,stop in if n.geometry != nil { hasGeometry = true; stop.pointee = true } }
        guard hasGeometry else { return nil }
        cache[url] = node
        return node
    }
}

struct OutfitTexture {
    let diffuse: CGImage
    let normal: CGImage?
    let specular: CGImage?
}

/// The shipped maps at their original 4K size, for the postcard studio. The desktop and the settings preview
/// share half-size maps; a studio stage swaps them on its own material copies and lets go of them when it closes.
final class OriginalMaps {
    private let lock = NSLock()
    private var images = [URL:CGImage]()
    private var materials = [ObjectIdentifier:(shared:SCNMaterial, original:SCNMaterial)]()

    func image(_ url: URL) -> CGImage? {
        lock.lock(); defer { lock.unlock() }
        if let hit = images[url] { return hit }
        let image = OutfitPainter.image(url)
        images[url] = image
        return image
    }
    /// The material with every shipped map at its original size; a material without one comes back unchanged.
    func material(_ shared: SCNMaterial) -> SCNMaterial {
        let id = ObjectIdentifier(shared)
        lock.lock(); let hit = materials[id]?.original; lock.unlock()
        if let hit { return hit }
        let maps: [KeyPath<SCNMaterial,SCNMaterialProperty>] = [\.diffuse,\.multiply,\.normal,\.specular,\.emission]
        let found = maps.compactMap { map -> (KeyPath<SCNMaterial,SCNMaterialProperty>,CGImage)? in
            guard let contents = shared[keyPath:map].contents, CFGetTypeID(contents as CFTypeRef) == CGImage.typeID else { return nil }
            let shown = contents as! CGImage
            guard let url = OutfitPainter.bundledFile(shown), let full = image(url), full.width > shown.width else { return nil }
            return (map,full)
        }
        guard !found.isEmpty, let copy = shared.copy() as? SCNMaterial else { return shared }
        for (map,image) in found { copy[keyPath:map].contents = image }
        lock.lock(); materials[id] = (shared,copy); lock.unlock()
        return copy
    }
    func geometry(_ shared: SCNGeometry) -> SCNGeometry {
        guard let copy = shared.copy() as? SCNGeometry else { return shared }
        copy.materials = shared.materials.map(material)
        return copy
    }
    func dressed(_ garment: GarmentLibrary.Dressed) -> GarmentLibrary.Dressed {
        var looks = garment.materials
        for part in garment.fit.parts {
            let key = ObjectIdentifier(part.material)
            looks[key] = material(looks[key] ?? part.material)
        }
        return .init(item:garment.item,fit:garment.fit,materials:looks)
    }
}

enum OutfitPainter {
    /// Normal and specular maps preserve full 4K detail.
    static let detailWidth = 4096

    static func image(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL,nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source,0,[kCGImageSourceShouldCache:true] as CFDictionary)
    }
    /// The images shipped with the app, one shared instance per file, so every material that uses a map
    /// also shares its GPU texture. At desktop size the pet samples 4K maps from their smaller mip levels;
    /// loading them at half size looks the same and takes a quarter of the memory.
    private static let bundled = OSAllocatedUnfairLock(initialState:[URL:CGImage]())
    static func bundledImage(_ url: URL) -> CGImage? {
        if let hit = bundled.withLock({ $0[url] }) { return hit }
        guard let image = desktopImage(url) else { return nil }
        return bundled.withLock { images in
            if let hit = images[url] { return hit }
            images[url] = image
            return image
        }
    }
    static let desktopWidth = 2048
    static func desktopImage(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL,nil) else { return nil }
        let info = CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any]
        var options: [CFString:Any] = [kCGImageSourceShouldCache:true]
        if let width = info?[kCGImagePropertyPixelWidth] as? Int, width > desktopWidth {
            options[kCGImageSourceSubsampleFactor] = width/desktopWidth
        }
        return CGImageSourceCreateImageAtIndex(source,0,options as CFDictionary)
    }
    /// The file behind an image that `bundledImage` handed out.
    static func bundledFile(_ image: CGImage) -> URL? {
        bundled.withLock { $0.first { $0.value === image }?.key }
    }
    static func color(_ hex: String) -> CGColor? {
        var text = hex.trimmingCharacters(in:.whitespaces)
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6, let value = UInt32(text,radix:16) else { return nil }
        return CGColor(srgbRed:CGFloat((value>>16)&255)/255,green:CGFloat((value>>8)&255)/255,blue:CGFloat(value&255)/255,alpha:1)
    }
    static func hex(_ color: CGColor) -> String? {
        guard let srgb = color.converted(to:CGColorSpace(name:CGColorSpace.sRGB)!,intent:.defaultIntent,options:nil),
              let c = srgb.components, c.count >= 3 else { return nil }
        func byte(_ x: CGFloat) -> Int { Int((min(1,max(0,x))*255).rounded()) }
        return String(format:"#%02X%02X%02X",byte(c[0]),byte(c[1]),byte(c[2]))
    }
    /// RGBA, premultiplied, row 0 at the top, scaled to the given size.
    private static func pixels(_ image: CGImage, _ width: Int, _ height: Int) -> [UInt8] {
        var out = [UInt8](repeating:0,count:width*height*4)
        out.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data:raw.baseAddress,width:width,height:height,bitsPerComponent:8,bytesPerRow:width*4,
                                      space:CGColorSpace(name:CGColorSpace.sRGB)!,
                                      bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            ctx.interpolationQuality = .high
            ctx.draw(image,in:CGRect(x:0,y:0,width:width,height:height))
        }
        return out
    }
    private static func hasAlpha(_ image: CGImage) -> Bool {
        ![.none,.noneSkipFirst,.noneSkipLast].contains(image.alphaInfo)
    }
    /// 0...255 per pixel: the image's alpha, or its brightness when it is opaque.
    private static func coverage(_ image: CGImage, _ width: Int, _ height: Int) -> [UInt8] {
        let rgba = pixels(image,width,height)
        let alpha = hasAlpha(image)
        var out = [UInt8](repeating:0,count:width*height)
        for i in 0..<width*height {
            if alpha { out[i] = rgba[i*4+3] }
            else {
                let y = 0.299*Float(rgba[i*4])+0.587*Float(rgba[i*4+1])+0.114*Float(rgba[i*4+2])
                out[i] = UInt8(min(255,y.rounded()))
            }
        }
        return out
    }
    private static func makeImage(_ bytes: [UInt8], _ width: Int, _ height: Int, channels: Int, space: CGColorSpace) -> CGImage? {
        guard let provider = CGDataProvider(data:Data(bytes) as CFData) else { return nil }
        let info: CGBitmapInfo = channels == 4 ? CGBitmapInfo(rawValue:CGImageAlphaInfo.noneSkipLast.rawValue) : []
        return CGImage(width:width,height:height,bitsPerComponent:8,bitsPerPixel:8*channels,bytesPerRow:width*channels,
                       space:space,bitmapInfo:info,provider:provider,decode:nil,shouldInterpolate:true,intent:.defaultIntent)
    }

    /// Layers the worn garments over the base texture and builds the fabric detail maps.
    static func paint(base url: URL, layers: [WardrobeItem], desktop: Bool = false) -> OutfitTexture? {
        guard let base = desktop ? bundledImage(url) : image(url) else { return nil }
        return paint(base:base,layers:layers)
    }
    /// A garment's own surface: tint and fabric over its whole texture.
    static func paintGarment(_ material: SCNMaterial, spec: WardrobeItem.Spec) -> OutfitTexture? {
        guard spec.tint != nil || (spec.fabric ?? .none) != .none else { return nil }
        let base: CGImage
        if let image = cgImage(material.diffuse.contents) { base = image }
        else {
            // A plain colour becomes a small texture so tint and fabric work the same way.
            let color = (material.diffuse.contents as? NSColor)?.cgColor ?? CGColor(gray:0.8,alpha:1)
            guard let ctx = CGContext(data:nil,width:512,height:512,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpace(name:CGColorSpace.sRGB)!,
                                      bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            ctx.setFillColor(color); ctx.fill(CGRect(x:0,y:0,width:512,height:512))
            guard let image = ctx.makeImage() else { return nil }
            base = image
        }
        var whole = spec
        whole.overlay = nil; whole.mask = nil; whole.normal = nil
        return paint(base:base,layers:[],whole:whole)
    }
    static func cgImage(_ contents: Any?) -> CGImage? {
        switch contents {
        case let image as NSImage: return image.cgImage(forProposedRect:nil,context:nil,hints:nil)
        case let url as URL: return image(url)
        case let path as String: return image(URL(fileURLWithPath:path))
        case let value?: return CFGetTypeID(value as CFTypeRef) == CGImage.typeID ? (value as! CGImage) : nil
        default: return nil
        }
    }
    static func paint(base: CGImage, layers: [WardrobeItem], whole: WardrobeItem.Spec? = nil) -> OutfitTexture? {
        let width = base.width, height = base.height
        let detailW = min(width,detailWidth), detailH = max(1,height*detailW/max(1,width))
        guard let ctx = CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:0,
                                  space:CGColorSpace(name:CGColorSpace.sRGB)!,
                                  bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        let rect = CGRect(x:0,y:0,width:width,height:height)
        ctx.draw(base,in:rect)
        var regions: [(spec:WardrobeItem.Spec, coverage:[UInt8], normal:CGImage?)] = []
        if let whole {
            regions.append((whole,[UInt8](repeating:255,count:detailW*detailH),nil))
            if let tint = whole.tint.flatMap(color) {
                ctx.saveGState(); ctx.setBlendMode(.color); ctx.setFillColor(tint); ctx.fill(rect); ctx.restoreGState()
            }
        }
        for item in layers {
            let region: [UInt8]
            if let overlay = item.file(item.spec.overlay).flatMap(image) {
                ctx.draw(overlay,in:rect)
                region = coverage(overlay,detailW,detailH)
            } else if let mask = item.file(item.spec.mask).flatMap(image) {
                region = coverage(mask,detailW,detailH)
            } else { continue }
            regions.append((item.spec,region,item.file(item.spec.normal).flatMap(image)))
            if let tint = item.spec.tint.flatMap(color),
               let clip = makeImage(region,detailW,detailH,channels:1,space:CGColorSpaceCreateDeviceGray()) {
                // The colour blend keeps the luminance of the garment, so folds and prints stay visible.
                ctx.saveGState()
                ctx.clip(to:rect,mask:clip)
                ctx.setBlendMode(.color)
                ctx.setFillColor(tint)
                ctx.fill(rect)
                ctx.restoreGState()
            }
        }
        guard let diffuse = ctx.makeImage() else { return nil }
        let detailed = regions.filter { ($0.spec.fabric ?? .none) != .none || $0.normal != nil }
        guard !detailed.isEmpty else { return OutfitTexture(diffuse:diffuse,normal:nil,specular:nil) }

        let count = detailW*detailH
        var normal = [UInt8](repeating:255,count:count*4)
        var specular = [UInt8](repeating:UInt8(Fabric.none.specular),count:count)
        for i in 0..<count { normal[i*4] = 128; normal[i*4+1] = 128 }
        for (spec,region,map) in detailed {
            let fabric = spec.fabric ?? .none
            let custom = map.map { pixels($0,detailW,detailH) }
            let period = max(2,Float(detailW)/256*Float(spec.fabricScale ?? 1))
            let tilt = fabric.amplitude, step: Float = 0.25
            normal.withUnsafeMutableBufferPointer { n in specular.withUnsafeMutableBufferPointer { s in
                for y in 0..<detailH {
                    let v = Float(y)/period
                    for x in 0..<detailW {
                        let i = y*detailW+x
                        let weight = Float(region[i])/255
                        guard weight > 0 else { continue }
                        var target: SIMD3<Float>
                        if let custom {
                            target = SIMD3(Float(custom[i*4])/127.5-1,Float(custom[i*4+1])/127.5-1,Float(custom[i*4+2])/127.5-1)
                        } else {
                            let u = Float(x)/period
                            let gx = (fabric.height(u+step,v)-fabric.height(u-step,v))/(2*step)
                            let gy = (fabric.height(u,v+step)-fabric.height(u,v-step))/(2*step)
                            target = SIMD3(-gx*tilt,-gy*tilt,1)
                        }
                        let current = SIMD3(Float(n[i*4])/127.5-1,Float(n[i*4+1])/127.5-1,Float(n[i*4+2])/127.5-1)
                        var mixed = current*(1-weight)+simd_normalize(target)*weight
                        mixed = simd_length(mixed) > 0.0001 ? simd_normalize(mixed) : SIMD3(0,0,1)
                        n[i*4] = UInt8(min(255,max(0,(mixed.x+1)*127.5)))
                        n[i*4+1] = UInt8(min(255,max(0,(mixed.y+1)*127.5)))
                        n[i*4+2] = UInt8(min(255,max(0,(mixed.z+1)*127.5)))
                        if fabric != .none {
                            s[i] = UInt8(min(255,Float(s[i])*(1-weight)+fabric.specular*weight))
                        }
                    }
                }
            } }
        }
        let linear = CGColorSpace(name:CGColorSpace.linearSRGB) ?? CGColorSpaceCreateDeviceRGB()
        let gray = CGColorSpace(name:CGColorSpace.linearGray) ?? CGColorSpaceCreateDeviceGray()
        return OutfitTexture(diffuse:diffuse,
                             normal:makeImage(normal,detailW,detailH,channels:4,space:linear),
                             specular:makeImage(specular,detailW,detailH,channels:1,space:gray))
    }

    /// The base texture, dimmed, with the mesh's UV wireframe on top. Garment layers are painted on this layout.
    static func template(geometry: SCNGeometry, base url: URL) -> CGImage? {
        guard let base = image(url), let uv = geometry.sources(for:.texcoord).first,
              uv.usesFloatComponents, uv.bytesPerComponent == 4, uv.componentsPerVector >= 2,
              let element = geometry.elements.first, element.primitiveType == .triangles,
              element.bytesPerIndex == 4 || element.bytesPerIndex == 2 else { return nil }
        let width = base.width, height = base.height
        guard let ctx = CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:0,
                                  space:CGColorSpace(name:CGColorSpace.sRGB)!,
                                  bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let rect = CGRect(x:0,y:0,width:width,height:height)
        ctx.draw(base,in:rect)
        ctx.setFillColor(CGColor(gray:0,alpha:0.55))
        ctx.fill(rect)
        let points: [CGPoint] = uv.data.withUnsafeBytes { raw in
            (0..<uv.vectorCount).map { i in
                let offset = uv.dataOffset+i*uv.dataStride
                let u = raw.loadUnaligned(fromByteOffset:offset,as:Float.self)
                let v = raw.loadUnaligned(fromByteOffset:offset+4,as:Float.self)
                // Both character paths sample the texture at (u, 1-v) from its top edge.
                return CGPoint(x:CGFloat(u)*CGFloat(width),y:CGFloat(v)*CGFloat(height))
            }
        }
        let path = CGMutablePath()
        element.data.withUnsafeBytes { raw in
            func index(_ k: Int) -> Int {
                element.bytesPerIndex == 4 ? Int(raw.loadUnaligned(fromByteOffset:k*4,as:UInt32.self))
                                           : Int(raw.loadUnaligned(fromByteOffset:k*2,as:UInt16.self))
            }
            for t in 0..<element.primitiveCount {
                let a = index(t*3), b = index(t*3+1), c = index(t*3+2)
                guard a < points.count, b < points.count, c < points.count else { continue }
                path.addLines(between:[points[a],points[b],points[c],points[a]])
            }
        }
        ctx.addPath(path)
        ctx.setStrokeColor(CGColor(srgbRed:0.45,green:0.85,blue:1,alpha:0.85))
        ctx.setLineWidth(max(1,CGFloat(width)/2048))
        ctx.strokePath()
        return ctx.makeImage()
    }

    static func writePNG(_ image: CGImage, to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL,UTType.png.identifier as CFString,1,nil) else {
            throw PetError("无法写入 \(url.lastPathComponent)")
        }
        CGImageDestinationAddImage(destination,image,nil)
        guard CGImageDestinationFinalize(destination) else { throw PetError("无法写入 \(url.lastPathComponent)") }
    }

    /// Applies a painted texture to a copy of the material, keeping its UV transform for every map.
    static func dress(_ original: SCNMaterial, with texture: OutfitTexture?) -> SCNMaterial {
        let material = original.copy() as! SCNMaterial
        guard let texture else { return material }
        material.diffuse.contents = texture.diffuse
        for property in [material.normal,material.specular] {
            property.contentsTransform = original.diffuse.contentsTransform
            property.wrapS = .repeat; property.wrapT = .repeat
            property.mipFilter = .linear
        }
        if let normal = texture.normal { material.normal.contents = normal; material.normal.intensity = 1 }
        if let specular = texture.specular { material.specular.contents = specular }
        return material
    }
}
