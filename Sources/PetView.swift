import AppKit
import SceneKit
import Metal
import QuartzCore
import os

/// Draws the scene only when the view is marked for display, so the frame count follows the app's own clock.
/// SCNView keeps redrawing on its own display link for a while after any change to the scene, at a rate
/// it picks from `preferredFramesPerSecond`, which does not match the clock.
final class PetView: NSView {
    let player: Player
    let lifeScene = LifeScene()
    private let weatherEffects = WeatherEffects()
    private(set) var nightwear = false
    var connectedHeadphones = false {
        didSet { if oldValue != connectedHeadphones { syncTemporaryHeadphones() } }
    }
    private(set) var imported:ImportedModel?
    private var blink = Blink()
    private var flickEffect: FlickEffect?
    private let musicEffect = MusicEffect()
    private let footShadow = FootShadow()
    private var ambientLight: SCNLight?
    private var keyLight: SCNLight?
    private var keyLightNode: SCNNode?
    private var musicRimActive = false
    private var rimLight: SCNLight?
    private var currentLighting = SceneLighting.resolve(mode: .auto)
    private var lastLightingCheck: Double = -100
    var lightingMode: LightingMode = .auto { didSet { refreshLighting(force: true) } }
    var footShadowEnabled = true { didSet { updateFootShadow(); needsDisplay = true } }
    var poseMode = false
    var poseFrozen = false
    var overrideMood: FaceMood?
    private var lastSpringBeatCount: Int = -1
    var musicEffectsEnabled = true
    var mouthOpening = 0.0
    var conversationMood: FaceMood?
    /// The cursor has rested on the character for a moment.
    var hovering = false
    /// In a call or meeting: hold a calm standing pose facing straight ahead.
    var quietInCall = false
    /// Body turn around the vertical axis, eased toward this target every frame.
    var heading: Float = 0
    private var shownHeading: Float = 0
    private var lastHeadingTime = ProcessInfo.processInfo.systemUptime
    private var hitCache: (time: Double, rects: [CGRect])?
    var preview=false
    var slots:[PetAction]=[]
    var onCamera:((Float)->Void)?
    static let desktopProjectionHeight=1.59
    /// Motion clips are baked at 30 fps and sampled on Hermite curves, so every display refresh shows a new pose.
    static let motionRate=120
    var standingHeight:Double {imported == nil ? 1.17435:1.25}
    var animated:Bool {imported?.canAnimate ?? true}
    func show(_ model:ImportedModel?, profile:Profile) {
        let now=ProcessInfo.processInfo.systemUptime
        lifeScene.reset()
        let sameBuiltin = (model == nil && imported == nil)
        if !sameBuiltin { drawer.expectNewContent() }
        flickEffect?.hide()
        player.keepsHandsClear=model == nil
        player.resetToIdle(at:now)
        heading=0;shownHeading=0;hovering=false
        player.character.root.simdOrientation=simd_quatf(angle:0,axis:SIMD3(0,1,0))
        player.character.chairHidden=false
        gaze = .zero
        gazeVelocity = .zero
        lastGazeTime=now
        player.character.look(.zero)
        if !sameBuiltin {
            if imported != nil { springs?.restorePose() }
            imported?.root.removeFromParentNode()
            undress()
            imported=model
            player.wardrobePose=model == nil ? WardrobePose(player.character) : nil
            player.character.usesSkirtSit = true
            player.character.root.isHidden=model != nil
            if let model {
                scene?.rootNode.addChildNode(model.root)
                model.bind(to:player.character,overrides:profile.mapping)
                model.apply(source:player.character)
            }
            buildSprings()
        } else {
            if player.wardrobePose == nil { player.wardrobePose = WardrobePose(player.character) }
            if springs == nil { buildSprings() }
        }
        slots=profile.slots.compactMap{PetAction(rawValue:$0)}
        yaw=profile.yaw;updateCamera()
        setAccessibilityLabel(profile.name+"，点击播放动作")
    }
    // MARK: Outfit
    private var outfitKey:String?
    private var dressedKey:String?
    /// The last requested outfit is fully on: painted, fitted and attached.
    var outfitSettled:Bool {outfitKey != nil && dressedKey==outfitKey}
    private var outfitJob=0
    private var accessoryNodes:[SCNNode]=[]
    private var tempHeadphonesNode: SCNNode?
    private var wornAccessoryIDs = Set<String>()
    /// Temporarily equips built-in headphones (e.g. while dancing to music) without modifying saved outfit.
    var temporaryHeadphones = false {
        didSet {
            guard temporaryHeadphones != oldValue else { return }
            syncTemporaryHeadphones()
        }
    }
    private func syncTemporaryHeadphones() {
        tempHeadphonesNode?.removeFromParentNode()
        tempHeadphonesNode = nil
        let hpID = BuiltinAccessory.musicHeadphones.rawValue
        let conflicts = wornAccessoryIDs.contains { $0 == hpID || BuiltinAccessory.conflicts(hpID, $0) }
        guard temporaryHeadphones || connectedHeadphones, !conflicts,
              let joint = bone("Head") else {
            needsDisplay = true
            return
        }
        let m = joint.simdWorldTransform
        let s = max(0.000001, simd_length(SIMD3(m.columns.0.x, m.columns.0.y, m.columns.0.z)))
        let holder = SCNNode()
        holder.name = "temp-headphones"
        holder.simdScale = SIMD3(repeating: 1.0 / s)
        holder.addChildNode(BuiltinAccessory.musicHeadphones.makeNode())
        joint.addChildNode(holder)
        tempHeadphonesNode = holder
        needsDisplay = true
    }
    /// Painting runs one job at a time; a job that is no longer the latest is skipped.
    private static let painter=DispatchQueue(label:"otoha.outfit",qos:.userInitiated)
    private let latestPaint=OSAllocatedUnfairLock(initialState:0)
    private func undress() {
        // Painted layers can change the base mesh without adding a garment node.
        if imported == nil { player.character.dress(nil); originalUniform = true }
        outfitKey=nil;dressedKey=nil;outfitJob+=1
        let job=outfitJob;latestPaint.withLock {$0=job}
        accessoryNodes.forEach {$0.removeFromParentNode()};accessoryNodes=[]
        tempHeadphonesNode?.removeFromParentNode();tempHeadphonesNode=nil
        wornAccessoryIDs.removeAll()
        removeClothingEffects()
        garmentNodes.forEach {$0.removeFromParentNode()};garmentNodes=[]
    }
    /// Bone roles that accessories can follow on the character shown now.
    var accessoryBones:[String] {WardrobeBones.roles.filter {bone($0) != nil}}
    private func bone(_ role:String)->SCNNode? {
        if let imported {return imported.mapping[role].map {imported.nodes[$0]}}
        return player.character.bones.first {$0.name=="mixamorig:"+role}
    }
    /// The textured surfaces of the character shown now: part name, texture and unfiltered geometry.
    private var paintableSurfaces:[(part:String,texture:URL,geometry:SCNGeometry?)] {
        if let imported {return imported.parts.compactMap {p in p.texture.map {(p.name,$0,p.geometry)}}}
        guard let url=player.character.textureURL else {return []}
        return [("character",url,player.character.bodySource)]
    }
    var paintableParts:[String] {paintableSurfaces.map(\.part)}
    /// Skinned body parts of the character shown now, unfiltered, all driven by one bone list.
    var bodyParts:[(name:String,node:SCNNode,geometry:SCNGeometry,skin:SCNSkinner)] {
        if let imported {return imported.skinnedParts.compactMap {p in p.node.skinner.map {(p.name,p.node,p.geometry,$0)}}}
        guard let node=player.character.bodyNode,let skin=player.character.bodySkin,let geometry=player.character.bodySource else {return []}
        return [("character",node,geometry,skin)]
    }
    // Capture the full bind hierarchy once, before jeans detach the skirt joints.
    private lazy var builtinBody = GarmentBody(key:"builtin",parts:bodyParts.map {($0.geometry,$0.skin)})
    private var garmentBody:GarmentBody {
        guard let imported else { return builtinBody }
        return GarmentBody(key:"\(ObjectIdentifier(imported))",parts:bodyParts.map {($0.geometry,$0.skin)})
    }
    /// The original clothing has skirt bones that a garment can replace.
    var hasSkirt:Bool {bodyParts.first?.skin.bones.contains {GarmentFitter.isSkirtBone($0.name)} ?? false}
    private var garmentNodes:[SCNNode]=[]
    private weak var schoolTop: SCNNode?
    private var schoolMorphs: [SCNMorpher] = []
    private var schoolBend: CGFloat = 0
    private var originalUniform = true
    private(set) var modular: ModularWardrobe?
    private func fitSchoolWaist() {
        guard let pose=player.wardrobePose else { return }
        let bend = pose.schoolBend(player.pose)
        if let modular, let seat = player.seatIndex {
            modular.update(bend:bend,seat:player.pose[seat].scale.x,
                hips:player.character.bones[0].simdPosition.y,run:player.action == .run)
            return
        }
        if bend != schoolBend, let body = player.character.bodyNode {
            SCNTransaction.begin()
            SCNTransaction.disableActions = true
            if schoolMorphs.isEmpty {
                if let key = BuiltinClothing.schoolBend(on:body,tee:false) { schoolMorphs.append(key) }
                if let schoolTop, let key = BuiltinClothing.schoolBend(on:schoolTop,tee:true) { schoolMorphs.append(key) }
            }
            for key in schoolMorphs { key.setWeight(bend,forTargetAt:0) }
            schoolBend = bend
            SCNTransaction.commit()
        }
        if originalUniform, let seat = player.seatIndex {
            player.character.fitSchoolPose(seat:player.pose[seat].scale.x, running:player.action == .run && bend == 0,
                                           restoring:schoolMorphs.first)
        }
    }
    private var denimPose: DenimPose?
    private var yogaPose: YogaPose?
    var yogaPositions: [SIMD3<Float>]? { yogaPose?.visiblePositions }
    private weak var seatedDenim: SCNMorpher?
    private weak var seatedRib: SCNMorpher?
    private weak var denimMaterial: SCNMaterial?
    private func removeClothingEffects() {
        if modular != nil {
            player.character.bodyNode?.morpher = nil
            modular = nil
        }
        if !schoolMorphs.isEmpty { player.character.bodyNode?.morpher=nil }
        schoolMorphs=[]
        schoolTop=nil
        schoolBend=0
        if let seatedRib, player.character.bodyNode?.morpher === seatedRib {
            player.character.bodyNode?.morpher=nil
        }
        seatedRib=nil
        denimPose?.draw.removeFromParentNode()
        denimPose=nil
        yogaPose?.draw.removeFromParentNode()
        yogaPose=nil
        seatedDenim=nil
        denimMaterial=nil
    }
    private func fitDenim() {
        guard let seatIndex = player.seatIndex else { return }
        // The seat track also blends on interruption and when the chair is
        // hidden for window perching. Use only the final part of the bend.
        let t = CGFloat(min(1,max(0,(player.pose[seatIndex].scale.x-0.5)*2)))
        let weight = t*t*(3-2*t)
        if let yogaPose {
            yogaPose.update(player.character,seat:Float(weight))
            if let seatedRib {
                seatedRib.setWeight(CGFloat(yogaPose.hemLift)*(1-weight),forTargetAt:0)
                seatedRib.setWeight(weight,forTargetAt:1)
            }
            return
        }
        guard let seatedDenim else { return }
        denimPose?.update(seat:Float(weight),action:player.action,time:player.clipTime)
        let lift=CGFloat(denimPose?.hemLift ?? 0)*(1-weight)
        guard seatedDenim.weight(forTargetAt:0) != weight ||
              (seatedRib?.weight(forTargetAt:0) ?? lift) != lift else { return }
        SCNTransaction.begin()
        SCNTransaction.disableActions = true
        seatedDenim.setWeight(weight,forTargetAt:0)
        seatedRib?.setWeight(lift,forTargetAt:0)
        seatedRib?.setWeight(weight,forTargetAt:1)
        denimMaterial?.setValue(Float(weight),forKey:"seatFold")
        SCNTransaction.commit()
    }

    /// How each worn garment was fitted, by item id.
    private(set) var garmentStatus:[String:String]=[:]
    private struct PreparedOutfit {
        let painted: [String: OutfitTexture]
        let dressed: [GarmentLibrary.Dressed]
        let status: [String:String]
        let hidden: [Int: IndexSet]
        let lining: Bool
        let originalUniform: Bool
        let trousers: Bool
        let vestWaist: BuiltinClothing.VestWaist?
        let separated: GarmentFit?
        let assembled: ModularOutfit?
        let silhouette: PetSilhouette?
    }
    private final class CachedOutfit {
        let value: PreparedOutfit
        init(_ value: PreparedOutfit) { self.value = value }
        var cost: Int {
            var bytes = 0
            for texture in value.painted.values {
                for case let image? in [texture.diffuse, texture.normal, texture.specular] {
                    bytes += image.bytesPerRow * image.height
                }
            }
            // Estimate geometry as well, including entries with no painted maps.
            let vertices = value.dressed.reduce(value.separated?.positions.count ?? 0) { $0 + $1.fit.positions.count }
            return bytes + vertices * 96 + (value.assembled?.vertexCount ?? 0) * 160 + 1024
        }
    }
    private static let preparedCache: NSCache<NSString,CachedOutfit> = {
        let cache = NSCache<NSString,CachedOutfit>()
        cache.totalCostLimit = 192 * 1024 * 1024
        cache.countLimit = 12
        return cache
    }()

    private func applyPrepared(_ prep: PreparedOutfit, key: String, model: ImportedModel?) {
        self.drawer.expectNewContent(for: 0.25)
        SCNTransaction.lock()
        self.removeClothingEffects()
        self.garmentNodes.forEach {$0.removeFromParentNode()};self.garmentNodes=[]
        if let model {
            let names=model.skinnedParts.map(\.name)
            model.dress(prep.painted,hidden:Dictionary(uniqueKeysWithValues:prep.hidden.compactMap {k,v in names.indices.contains(k) ? (names[k],v):nil}))
            self.springs?.restorePose()
            self.buildSprings(garments:prep.dressed.map(\.fit))
        } else {
            if let assembled = prep.assembled {
                let character = player.character
                character.prepareModular(prep.silhouette)
                var materials = [ObjectIdentifier:SCNMaterial]()
                for garment in prep.dressed { materials.merge(garment.materials) { _,last in last } }
                let instance = ModularWardrobe(assembled,character:character,materials:materials)
                modular = instance
                if let clearance = instance.clearance { garmentNodes.append(clearance.draw) }
                for part in instance.parts where part.node !== character.bodyNode {
                    garmentNodes.append(part.node)
                    if part.piece.layer == .top && prep.trousers {
                        if let waist = prep.vestWaist {
                            seatedRib = BuiltinClothing.seatedRib(part.piece.fit,on:part.node,waist:waist)
                        } else if part.piece.source == BuiltinClothing.loungeTee {
                            seatedRib = BuiltinClothing.seatedRib(part.piece.fit,on:part.node)
                        }
                    }
                }
            } else {
                self.player.character.dress(prep.painted["character"],hidden:prep.hidden[0] ?? [],hidesLining:prep.lining,
                                            separated:prep.separated,silhouette:prep.silhouette)
            }
            self.originalUniform = prep.originalUniform
            self.player.character.usesSkirtSit = !prep.trousers
            if prep.assembled == nil, let separated = prep.separated, let waist = prep.vestWaist, let node=self.player.character.bodyNode {
                self.seatedRib=BuiltinClothing.seatedRib(separated,on:node,waist:waist)
            }
            self.player.wardrobePose=WardrobePose(self.player.character,denim:prep.trousers,
                tee:prep.dressed.contains { BuiltinClothing.isTee($0.item) })
            self.springs?.restorePose()
            self.buildSprings(includeSkirt:!prep.trousers,garments:prep.dressed.map(\.fit))
        }
        self.dressedKey=key
        self.hitCache=nil
        self.garmentStatus = prep.status
        if let first=self.bodyParts.first,let parent=first.node.parent {
            for garment in prep.dressed where !garment.fit.parts.isEmpty {
                if modular != nil && !BuiltinClothing.isTrousers(garment.item) { continue }
                let cloth = modular?.parts.first { $0.piece.source == garment.item && $0.piece.layer == .bottom }
                let ankle = modular?.parts.first { $0.piece.source == garment.item && $0.piece.layer == .body }
                let node=cloth?.node ?? garment.fit.makeNode(bones:first.skin.bones,inverses:first.skin.boneInverseBindTransforms ?? [],compact:prep.trousers) {part in
                    garment.materials[ObjectIdentifier(part.material)] ?? part.material
                }
                if BuiltinClothing.isTee(garment.item) && !prep.lining {
                    self.schoolTop=node
                } else if garment.item == BuiltinClothing.loungeTee {
                    self.seatedRib=BuiltinClothing.seatedRib(garment.fit,on:node)
                } else if garment.item == BuiltinClothing.yoga {
                    if let cloth, let pose = YogaPose(cloth,character:player.character) {
                        self.yogaPose = pose
                        self.player.wardrobePose?.yoga = true
                        parent.addChildNode(pose.draw)
                    }
                } else if BuiltinClothing.isTrousers(garment.item) {
                    self.seatedDenim = BuiltinClothing.seatCorrection(for:node,tuckedVest:prep.vestWaist != nil,
                        joggers:garment.item == BuiltinClothing.joggers,total:garment.fit.positions.count,
                        vertices:cloth?.piece.original,originals:originals)
                    if let ankle {
                        _ = BuiltinClothing.seatCorrection(for:ankle.node,tuckedVest:false,
                            joggers:garment.item == BuiltinClothing.joggers,total:garment.fit.positions.count,
                            vertices:ankle.piece.original,originals:originals)
                    }
                    self.denimMaterial = node.geometry?.materials.first { $0.name == "denim" && $0.shaderModifiers != nil }
                    let cover = prep.dressed.first { $0.item == BuiltinClothing.loungeTee }?.fit
                    if let drape=DenimPose(node,fit:garment.fit,character:self.player.character,tee:cover,
                                           cloth:cloth?.piece.original,ankle:ankle) {
                        self.denimPose=drape
                        parent.addChildNode(drape.draw)
                    }
                }
                if cloth == nil { parent.addChildNode(node);self.garmentNodes.append(node) }
            }
            if seatedDenim != nil || yogaPose != nil { fitDenim() }
        }
        if model == nil && !prep.lining {
            fitSchoolWaist()
            modular?.finishPose(player.character)
        }
        SCNTransaction.unlock()
        self.needsDisplay=true
        self.onDressed?()
    }

    var onDressed:(()->Void)?
    /// Puts on the outfit: accessories at once; cached garment combinations apply synchronously with zero delay.
    func dress(_ outfit:Outfit?,items:[WardrobeItem], pajamas:Bool = false) {
        nightwear = pajamas
        let worn=(outfit ?? Outfit()).resolve(items)
        accessoryNodes.forEach {$0.removeFromParentNode()};accessoryNodes=[]
        tempHeadphonesNode?.removeFromParentNode();tempHeadphonesNode=nil
        wornAccessoryIDs.removeAll()
        for item in worn.accessories {
            // Skip conflicting built-in accessories in the same mutually exclusive zone.
            if wornAccessoryIDs.contains(where: { BuiltinAccessory.conflicts(item.id, $0) }) { continue }
            guard let joint=bone(item.spec.bone ?? "Head") else {continue}
            let child: SCNNode
            if let builtin = BuiltinAccessory.from(modelKey: item.spec.model) {
                child = builtin.makeNode()
            } else if let url = item.file(item.spec.model), let prototype = WardrobeModels.load(url) {
                child = prototype.clone()
            } else {
                continue
            }
            wornAccessoryIDs.insert(item.id)
            // Cancel the bone's own scale so offsets and size read in character metres.
            let m=joint.simdWorldTransform
            let s=max(0.000001,simd_length(SIMD3(m.columns.0.x,m.columns.0.y,m.columns.0.z)))
            let p=item.spec.position ?? [],r=item.spec.rotation ?? []
            func axis(_ a:[Float],_ i:Int)->Float {a.indices.contains(i) && a[i].isFinite ? a[i]:0}
            let holder=SCNNode();holder.name="accessory"
            holder.simdPosition=SIMD3(axis(p,0),axis(p,1),axis(p,2))/s
            holder.simdEulerAngles=SIMD3(axis(r,0),axis(r,1),axis(r,2))*(.pi/180)
            let scale=item.spec.scale.flatMap {$0.isFinite && $0>0 ? $0:nil} ?? 1
            holder.simdScale=SIMD3(repeating:scale/s)
            holder.addChildNode(child)
            joint.addChildNode(holder);accessoryNodes.append(holder)
        }
        syncTemporaryHeadphones()
        let surfaces=paintableSurfaces
        var groups:[String:[WardrobeItem]]=[:]
        if let first=surfaces.first {
            for item in worn.layers {
                let part=item.spec.part.flatMap {p in surfaces.contains {$0.part==p} ? p:nil} ?? first.part
                groups[part,default:[]].append(item)
            }
        }
        let target=imported.map {"\(ObjectIdentifier($0))"} ?? "builtin"
        let layerKey=groups.keys.sorted().map {$0+":"+groups[$0]!.map(\.textureKey).joined(separator:",")}.joined(separator:";")
        let garmentKey=worn.garments.map {$0.fitKey+"/"+$0.lookKey}.joined(separator:";")
        let key=target+"#"+layerKey+"#"+garmentKey
        needsDisplay=true
        guard key != outfitKey else {return}
        outfitKey=key;dressedKey=nil;outfitJob+=1
        let job=outfitJob,model=imported,latest=latestPaint
        latest.withLock {$0=job}
        let originals=originals
        // The cache is shared with the desktop, so it only holds outfits with half-size maps.
        if originals == nil, let cached = Self.preparedCache.object(forKey:key as NSString)?.value {
            applyPrepared(cached, key: key, model: model)
            return
        }
        let work=surfaces.compactMap {s in groups[s.part].map {(s.part,s.texture,$0)}}
        let body=garmentBody
        // The original skirt and vest share one surface. An empty bottom slot
        // keeps that surface, its lining and its keyed skirt bones intact.
        let patterns = Dictionary(uniqueKeysWithValues:worn.garments.compactMap { item in
            item.patternTemplate.map { ($0.id,item) }
        })
        let garments = worn.garments.map { $0.patternTemplate ?? $0 }
        let panelSource = model == nil && work.isEmpty && garments.allSatisfy({ $0.isBuiltin })
            && ProcessInfo.processInfo.environment["OTOHA_LEGACY_OUTFIT"] != "1" ? schoolBody : nil
        Self.painter.async { [weak self] in
            guard self != nil,latest.withLock({$0})==job else {return}
            var painted:[String:OutfitTexture]=[:]
            let desktop = model == nil && originals == nil
            for (part,url,layers) in work {painted[part]=OutfitPainter.paint(base:url,layers:layers,desktop:desktop)}
            let fitted=garments.compactMap { GarmentLibrary.shared.dressed($0,on:body) }
            let uniformTop = !garments.contains { item in
                item.spec.slot == .top && fitted.contains { $0.item == item.id }
            }
            let layered = BuiltinClothing.layer(fitted,on:body,uniformTop:uniformTop)
            let dressed = BuiltinClothing.style(originals.map { layered.map($0.dressed) } ?? layered,with:patterns)
            let status = Dictionary(dressed.map { (patterns[$0.item]?.id ?? $0.item,$0.fit.status) },
                                    uniquingKeysWith:{a,_ in a})
            var hidden=[Int:IndexSet]()
            for garment in dressed { for (part,set) in garment.fit.hidden {hidden[part,default:[]].formUnion(set)} }
            let lining=dressed.contains {$0.fit.hidesLining}
            let bottoms = dressed.first { BuiltinClothing.isTrousers($0.item) }
            let trousers = bottoms != nil
            // The leggings share the jeans' turned lip. Their own scan UVs
            // have no numbered columns for the tucked vest to follow.
            let waist = uniformTop ? bottoms.flatMap { pants -> BuiltinClothing.VestWaist? in
                if pants.item == BuiltinClothing.yoga,
                   let jeans = BuiltinClothing.denimSet.first(where:{ $0.id == BuiltinClothing.jeans }) {
                    return GarmentLibrary.shared.dressed(jeans,on:body).flatMap(BuiltinClothing.VestWaist.init)
                }
                return BuiltinClothing.VestWaist(pants)
            } : nil
            var sourceFaces = [Int]()
            let separated = trousers ? BuiltinClothing.separateBody(body,hidden:hidden[0] ?? [],waist:waist,
                retainedFace:{ sourceFaces.append($0) }) : nil
            let assembled = panelSource.flatMap { school in
                ModularOutfit(school:school,hidden:hidden[0] ?? [],separated:separated,faces:sourceFaces,
                              clothes:dressed,sockStyle:patterns[BuiltinClothing.socks])
            }
            var silhouette: PetSilhouette?
            if let separated {
                let inverses = body.bindWorld.map(\.inverse)
                var bounds = PetSilhouette()
                bounds.addMesh(separated,inverses:inverses)
                for garment in dressed { bounds.addMesh(garment.fit,inverses:inverses) }
                silhouette = bounds
            }
            let prep = PreparedOutfit(
                painted: painted, dressed: dressed, status: status, hidden: hidden, lining: lining,
                originalUniform: garments.isEmpty && work.isEmpty, trousers: trousers, vestWaist: waist, separated: separated,
                assembled: assembled, silhouette: silhouette
            )
            let cached = CachedOutfit(prep)
            let cost = cached.cost
            if originals == nil && cost <= Self.preparedCache.totalCostLimit {
                Self.preparedCache.setObject(cached,forKey:key as NSString,cost:cost)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self,self.outfitJob==job,self.imported===model else {return}
                self.applyPrepared(prep, key: key, model: model)
            }
        }
    }
    func uvTemplate(part:String?)->CGImage? {
        let surfaces=paintableSurfaces
        guard let surface=surfaces.first(where:{$0.part==part}) ?? surfaces.first,let geometry=surface.geometry else {return nil}
        return OutfitPainter.template(geometry:geometry,base:surface.texture)
    }
    func refreshLighting(force: Bool = false) {
        let now = ProcessInfo.processInfo.systemUptime
        if !force && now - lastLightingCheck < 30 { return }
        lastLightingCheck = now
        let resolved = SceneLighting.resolve(mode: lightingMode, isDarkAppearance: SceneLighting.currentAppearanceIsDark)
        guard force || resolved != currentLighting else { return }
        currentLighting = resolved
        ambientLight?.color = resolved.ambientColor
        ambientLight?.intensity = resolved.ambientIntensity
        keyLight?.color = resolved.keyColor
        keyLight?.intensity = resolved.keyIntensity
        keyLightNode?.position = resolved.keyPosition
        keyLightNode?.look(at: SCNVector3(0, 0.55, 0))
        rimLight?.color = resolved.rimColor
        rimLight?.intensity = resolved.rimIntensity
        needsDisplay = true
    }

    private func updateFootShadow() {
        let leftFoot = bone("LeftFoot")?.simdWorldPosition
        let rightFoot = bone("RightFoot")?.simdWorldPosition
        let seated = player.action?.rawValue == "SideSit"
        footShadow.update(visible: footShadowEnabled, leftFoot: leftFoot, rightFoot: rightFoot, seated: seated)
    }

    func tick(_ time:Double) {
        guard animated else{return}
        // Garments commit their own transactions partway through the frame. Holding the scene lock keeps
        // the renderer, which runs on its own queue, from drawing a body that is only half posed.
        SCNTransaction.lock()
        defer { SCNTransaction.unlock() }
        refreshLighting()
        let step = Float(min(0.1,max(0,time-lastHeadingTime)))
        lastHeadingTime = time
        if shownHeading != heading {
            let gap = atan2(sin(heading-shownHeading),cos(heading-shownHeading))
            shownHeading = abs(gap) < 0.002 ? heading : shownHeading+gap*(1-exp(-9*step))
            player.character.root.simdOrientation = simd_quatf(angle:shownHeading,axis:SIMD3(0,1,0))
        }
        lifeScene.restore()
        if !poseFrozen {
            player.tick(time)
        }
        if seatedDenim != nil || yogaPose != nil { fitDenim() }
        else if imported == nil && player.character.usesSkirtSit { fitSchoolWaist() }
        updateFootShadow()
        hitCache = nil
        if !preview && !poseMode {followMouse(time:time)}
        let hideWeather = imported != nil || quietInCall || poseMode || preview || poseFrozen
        weatherEffects.update(sky:hideWeather ? nil : lifeScene.sky,wind:hideWeather ? .calm : lifeScene.wind,
                              camera:cameraNode,time:time)
        if imported == nil {
            let glasses = wornAccessoryIDs.contains { BuiltinAccessory(rawValue:$0)?.zone == .eyes }
            lifeScene.update(player,time:time,eyesOccupied:glasses,blocked:hideWeather)
            var mood = overrideMood ?? conversationMood ?? (hovering && player.action == nil ? .smile : FaceMood(action:player.action))
            if overrideMood == nil, player.action == .coinFlick, let clipTime = player.clipTime,
               let release = player.character.clips[.coinFlick]?.releaseFrame,
               abs(clipTime-Double(release)/30+0.09) < 0.27 {
                mood = .angry
            }
            player.character.face?.animate(mood,action:player.action,clipTime:player.clipTime,at:time,
                                           blink:poseFrozen ? 0 : max(lifeScene.eyelids,blink.amount(at:time)),opening:max(mouthOpening,lifeScene.biteOpening),
                                           speaking:conversationMood != nil,
                                           music:player.isDancing ? player.musicState : nil,
                                           snap:poseFrozen)
        }
        if imported == nil, player.action == .coinFlick, let time = player.clipTime {
            if flickEffect == nil { flickEffect=FlickEffect(character:player.character) }
            flickEffect?.update(clipTime:time,camera:cameraNode)
        } else { flickEffect?.hide() }
        let showMusicFX = !preview && !poseMode && musicEffectsEnabled && player.isDancing && player.musicState.isPlaying
        musicEffect.update(at: time, active: showMusicFX, music: player.musicState)
        if let rimLight, showMusicFX || musicRimActive {
            musicRimActive = showMusicFX
            if showMusicFX {
                let rim = musicEffect.rimLightState(active: true, music: player.musicState)
                rimLight.intensity = rim.intensity
                rimLight.color = rim.color
            } else {
                rimLight.intensity = currentLighting.rimIntensity
                rimLight.color = currentLighting.rimColor
            }
        }
        imported?.apply(source:player.character)
        if !poseFrozen {
            var beatImpulse: Float = 0
            if player.isDancing && player.musicState.rhythmActive {
                let bc = player.musicState.beatCount
                if lastSpringBeatCount >= 0 && bc != lastSpringBeatCount {
                    let amp: Float = player.musicState.energy == .hype ? 1.0 : (player.musicState.energy == .groove ? 0.68 : 0.42)
                    beatImpulse = amp
                }
                lastSpringBeatCount = bc
            } else {
                lastSpringBeatCount = -1
            }
            springs?.update(time, beatImpulse: beatImpulse, wind: hideWeather ? .zero : lifeScene.air)
        }
        modular?.finishPose(player.character)
        needsDisplay=true
    }
    /// Secondary motion of the character shown now.
    private(set) var springs:SpringRig?
    private lazy var schoolBody: GarmentBody? = {
        guard let skin=player.character.schoolSkin, let mesh=skin.baseGeometry else { return nil }
        return GarmentBody(key:"builtin-school",parts:[(mesh,skin)])
    }()
    private func buildSprings(includeSkirt:Bool = true, garments:[GarmentFit] = []) {
        let body = imported == nil && includeSkirt ? (schoolBody ?? garmentBody) : garmentBody
        guard let skin=body.parts.first?.skin,
              let surfaces=GarmentLibrary.shared.bodySurfaces(body) else {springs=nil;return}
        let inverses=(skin.boneInverseBindTransforms ?? []).map {simd_float4x4($0.scnMatrix4Value)}
        if imported != nil {
            // Bones outside the mapped body keep the rotation they were imported with.
            let rest=skin.bones.map(\.simdOrientation)
            springs=SpringRig(bones:skin.bones,inverseBinds:inverses,surfaces:surfaces,garments:garments) {i in rest.indices.contains(i) ? rest[i]:nil}
        } else {
            let secondaryStart = player.character.bones.count+1
            let master = BodyMaster.bundled
            let proxy = master?.names == body.boneNames ? master?.collision : nil
            springs=SpringRig(bones:skin.bones,inverseBinds:inverses,surfaces:surfaces,garments:garments,
                              includeSkirt:includeSkirt,collision:proxy) {[weak self] i in
                if i >= secondaryStart { return simd_quatf(real:1,imag:.zero) }
                guard let pose=self?.player.pose,pose.indices.contains(i) else {return nil}
                return pose[i].rotation
            }
        }
    }
    var headPoint:NSPoint {
        let character = player.character
        let eyeLine = imported?.head.simdWorldPosition ?? character.head.simdConvertPosition(character.gazeOrigin,to:nil)
        let position = projectPoint(SCNVector3(eyeLine))
        return NSPoint(x:CGFloat(position.x),y:isFlipped ? bounds.height-CGFloat(position.y) : CGFloat(position.y))
    }
    var horizontalOnly: () -> Bool = { true }
    override func scrollWheel(with event:NSEvent) {
        if horizontalOnly(), !event.modifierFlags.contains(.option),
           abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) { return }
        rotateByScroll(horizontal:event.scrollingDeltaX,vertical:event.scrollingDeltaY,
                       precise:event.hasPreciseScrollingDeltas)
    }
    func rotateByScroll(horizontal: CGFloat, vertical: CGFloat, precise: Bool) {
        let delta = abs(horizontal) >= abs(vertical) ? horizontal : vertical
        guard delta != 0 else { return }
        orbit(dx:precise ? delta : delta*8)
        onCamera?(yaw)
    }
    let cameraNode=SCNNode()
    private(set) var yaw: Float = 0
    // Temporary camera angle while running with the pointer. Never save over the user's orbit.
    var dragYaw: Float? { didSet { if dragYaw != oldValue { updateCamera() } } }
    private var gaze = SIMD2<Float>.zero
    private var gazeVelocity = SIMD2<Float>.zero
    private var lastGazeTime = ProcessInfo.processInfo.systemUptime
    var onMenu: ((NSEvent) -> Void)?
    var onTap: ((BodyPart) -> Void)?
    var onAction: ((PetAction) -> Void)?
    /// The window started to move with the pointer.
    var onLift: (() -> Void)?
    var onHorizontalDrag: ((CGFloat)->Void)?
    private var dragAnchorX: CGFloat = 0
    /// The window was released after a move; true when it was shaken hard.
    var onMoved: ((Bool) -> Void)?
    var onDropText: ((String) -> Void)?
    var onDropOutfitPackage: ((URL) -> Void)?
    private var shake = ShakeMeter()
    private(set) var isTracking = false
    private var firstPoint=NSPoint.zero
    private var windowOriginAtPress=NSPoint.zero
    private(set) var movedWindow = false
    private var dragging=false, secondary=false
    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    /// Set for the postcard studio: outfits use the shipped maps at their original size.
    private let originals: OriginalMaps?
    init(character:Character, originals:OriginalMaps? = nil) {
        self.originals=originals
        player=Player(character)
        player.wardrobePose=WardrobePose(character)
        drawer=SceneDrawer()
        super.init(frame:.zero)
        let world=SCNScene();scene=world
        world.background.contents=NSColor.clear
        wantsLayer=true;layer?.isOpaque=false
        world.rootNode.addChildNode(character.root)
        world.rootNode.addChildNode(footShadow.node)
        world.rootNode.addChildNode(musicEffect.node)
        cameraNode.camera=SCNCamera();cameraNode.camera?.usesOrthographicProjection=true
        cameraNode.camera?.zNear=0.01;cameraNode.camera?.zFar=20
        world.rootNode.addChildNode(cameraNode);pointOfView=cameraNode
        @discardableResult
        func light(_ type:SCNLight.LightType,_ intensity:CGFloat,_ position:SCNVector3) -> (SCNLight, SCNNode) {
            let node=SCNNode();let source=SCNLight();source.type=type;source.intensity=intensity
            node.light=source;node.position=position
            if type != .ambient {node.look(at:SCNVector3(0,0.55,0))}
            world.rootNode.addChildNode(node)
            return (source, node)
        }
        ambientLight = light(.ambient,620,SCNVector3Zero).0
        let keyPair = light(.directional,670,SCNVector3(-1.5,2.5,2.5))
        keyLight = keyPair.0
        keyLightNode = keyPair.1
        rimLight = light(.directional,410,SCNVector3(1.4,2.0,-2.0)).0
        refreshLighting(force: true)
        resetView()
        registerForDraggedTypes([.string, .fileURL])
        setAccessibilityElement(true);setAccessibilityRole(.button)
        setAccessibilityLabel("汐见音羽，点击随机播放动作")
    }
    required init?(coder:NSCoder) { fatalError() }
    func setCameraYaw(_ value: Float) { yaw = value; updateCamera() }
    func resetView(){ setCameraYaw(0);onCamera?(yaw) }
    func orbit(dx:CGFloat) {
        yaw=(yaw-Float(dx)*0.013).truncatingRemainder(dividingBy:2 * .pi)
        updateCamera()
    }
    func updateCamera() {
        let yaw = dragYaw ?? self.yaw
        let halfHeight=Self.desktopProjectionHeight/2
        let target=SIMD3<Float>(0,Float(min(0.66,halfHeight-0.035)),0)
        cameraNode.simdPosition=target+SIMD3(sin(yaw),0,cos(yaw))*3
        cameraNode.simdOrientation=simd_quatf(angle:yaw,axis:SIMD3(0,1,0))
        cameraNode.camera?.orthographicScale=halfHeight
        needsDisplay=true
    }
    override func accessibilityPerformPress()->Bool { tap(.body);return true }
    private func tap(_ part:BodyPart) {
        if let onTap { onTap(part) } else { randomAction() }
    }
    func randomAction(){ if animated,let a=slots.randomElement(){onAction?(a)} }
    func beginDrag(at point: NSPoint, time: TimeInterval, secondary: Bool) {
        self.secondary=secondary; dragging=false; movedWindow=false
        isTracking=true
        shake.reset()
        firstPoint=point
        dragAnchorX=point.x
        windowOriginAtPress=window?.frame.origin ?? .zero
    }
    func drag(to point:NSPoint) {
        let dx=point.x-firstPoint.x, dy=point.y-firstPoint.y
        guard dragging || hypot(dx,dy)>5 else {return}
        dragging=true
        if !secondary, !preview, let window {
            if !movedWindow { movedWindow=true; onLift?() }
            if abs(point.x-dragAnchorX) > 3 {
                onHorizontalDrag?(point.x-dragAnchorX)
                dragAnchorX = point.x
            }
            shake.add(point,at:ProcessInfo.processInfo.systemUptime)
            window.setFrameOrigin(NSPoint(x:windowOriginAtPress.x+dx,y:windowOriginAtPress.y+dy))
        }
    }
    private func endDrag(_ event:NSEvent) {
        isTracking=false
        if movedWindow { dragYaw=nil; movedWindow=false;onMoved?(shake.dizzy) }
        else if !dragging {
            if secondary {
                onMenu?(event)
            } else { tap(bodyPart(atScreen:firstPoint)) }
        }
        dragging=false
    }
    override func mouseDown(with event:NSEvent) {
        beginDrag(at:NSEvent.mouseLocation,time:event.timestamp,secondary:event.modifierFlags.contains(.control))
    }
    override func mouseDragged(with event:NSEvent) {drag(to:NSEvent.mouseLocation)}
    override func mouseUp(with event:NSEvent) {endDrag(event)}
    override func rightMouseDown(with event:NSEvent) { onMenu?(event) }
    func play(_ action:PetAction,at time:Double,repeating:Bool=false) {
        player.play(action,at:time,repeating:repeating)
    }
    func startDancing(at time:Double, loop:Bool=false) {
        player.startDancing(at:time,loop:loop)
    }
    func followMouse(at screenPoint: NSPoint = NSEvent.mouseLocation, time: Double = ProcessInfo.processInfo.systemUptime) {
        let character = player.character
        let step = Float(min(0.1, max(0, time - lastGazeTime)))
        var target = SIMD2<Float>.zero
        // An action brings the head back to the clip's own gaze; idle follows the pointer.
        var smoothing: Float = 0.09
        if player.action == nil && !quietInCall {
            guard let window else { return }
            let eye = cameraNode.simdConvertPosition(character.gazeOrigin, from: character.head)
            let pointsPerUnit = Float(bounds.height) / (2 * Float(cameraNode.camera!.orthographicScale))
            let cursor = convert(window.convertPoint(fromScreen: screenPoint), from: nil)
            let dx = Float(cursor.x - bounds.midX) - eye.x * pointsPerUnit
            let dy = Float(cursor.y - bounds.midY) * (isFlipped ? -1 : 1) - eye.y * pointsPerUnit
            // A screen-space target, expressed in the character's axes as the camera orbits.
            let horizontal = atan2(sin(yaw) + cos(yaw) * dx / 65,
                                   cos(yaw) - sin(yaw) * dx / 65)
            // Behind her the angle wraps at ±π; fade the turn out there instead of flipping sides.
            let behind = min(1, max(0, (Float.pi - abs(horizontal)) / (Float.pi / 2)))
            target = SIMD2<Float>(min(1,max(-1,horizontal / 1.15)) * behind, tanh(dy / 85))
            smoothing = 0.13
        }
        lastGazeTime = time
        // A critically damped spring: the head speeds up and slows down smoothly, rather than starting each
        // new target at full speed, which jerked the head at the end of every action.
        let omega = 2 / smoothing, x = omega * step
        let decay = 1 / (1 + x + 0.48*x*x + 0.235*x*x*x)
        let change = gaze - target
        let carry = (gazeVelocity + omega * change) * step
        gazeVelocity = (gazeVelocity - omega * carry) * decay
        gaze = target + (change + carry) * decay
        character.look(gaze)
    }

    // MARK: Pointer geometry

    private func viewPoint(_ screen: NSPoint) -> NSPoint? {
        guard let window else { return nil }
        return convert(window.convertPoint(fromScreen:screen),from:nil)
    }
    /// A projected world point in view coordinates with y pointing up.
    private func project(_ p: SIMD3<Float>) -> CGPoint {
        let v = projectPoint(SCNVector3(p))
        return CGPoint(x:CGFloat(v.x),y:isFlipped ? bounds.height-CGFloat(v.y) : CGFloat(v.y))
    }
    private func joint(_ name: String) -> SCNNode? {
        player.character.bones.first { $0.name == "mixamorig:"+name }
    }
    /// True when the point is over the figure rather than the transparent margin.
    func hitsCharacter(screenPoint: NSPoint) -> Bool {
        guard let point = viewPoint(screenPoint), bounds.contains(point) else { return false }
        guard imported == nil else { return true }
        let time = ProcessInfo.processInfo.systemUptime
        if hitCache == nil {
            let character = player.character
            let rects = character.silhouette.projected(joints:character.skinBones,camera:cameraNode,
                                                       bounds:bounds,flipped:isFlipped)
            hitCache = (time,rects.map { $0.insetBy(dx:-4,dy:-4) })
        }
        return hitCache?.rects.contains { $0.contains(point) } ?? true
    }
    func bodyPart(atScreen screen: NSPoint) -> BodyPart {
        guard imported == nil, let point = viewPoint(screen), let head = joint("Head"), let neck = joint("Neck") else { return .body }
        let p = isFlipped ? CGPoint(x:point.x,y:bounds.height-point.y) : point
        let hands = ["LeftHandMiddle1","RightHandMiddle1"].compactMap(joint).map { project($0.simdWorldPosition) }
        let knees = ["LeftLeg","RightLeg"].compactMap(joint).map { project($0.simdWorldPosition) }
        return BodyPart.classify(p,head:project(head.simdWorldPosition),neck:project(neck.simdWorldPosition),
                                 hands:hands,knees:knees,height:bounds.height)
    }
    /// View points per world unit.
    var pointsPerUnit: CGFloat { bounds.height/(2*CGFloat(cameraNode.camera?.orthographicScale ?? 1)) }
    /// Height above the window's bottom edge of a world-space level, such as the floor or a seat.
    func height(ofLevel y: Float) -> CGFloat { project(SIMD3(0,y,0)).y }

    // MARK: Drawing

    private let drawer: SceneDrawer
    var scene: SCNScene? {
        get { drawer.renderer.scene }
        set { drawer.renderer.scene=newValue }
    }
    var pointOfView: SCNNode? {
        get { drawer.renderer.pointOfView }
        set { drawer.renderer.pointOfView=newValue }
    }
    override func makeBackingLayer() -> CALayer { drawer.makeLayer() }
    /// A Metal layer is not redrawn by AppKit, so marking the view draws one frame once the current pass of the run loop ends.
    override var needsDisplay: Bool {
        get { super.needsDisplay }
        set {
            super.needsDisplay=newValue
            if newValue && !frameScheduled {
                frameScheduled=true
                DispatchQueue.main.async { [weak self] in self?.drawFrame() }
            }
        }
    }
    private var frameScheduled=false
    private func drawFrame() {
        frameScheduled=false
        guard window != nil, let metal=layer as? CAMetalLayer else { return }
        let scale = window?.backingScaleFactor ?? 2.0
        if metal.contentsScale != scale { metal.contentsScale = scale }
        let size = CGSize(width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
        if metal.drawableSize != size { metal.drawableSize=size }
        drawer.draw(metal)
    }
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsDisplay=true
    }
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        layer?.contentsScale = window?.backingScaleFactor ?? 2.0
        needsDisplay=true
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        needsDisplay=true
    }
    /// A world point in view coordinates with y pointing up and depth from 0 to 1, as SCNView reports it.
    func projectPoint(_ point: SCNVector3) -> SCNVector3 {
        guard let eye = pointOfView, let camera = eye.camera, bounds.width > 0, bounds.height > 0 else { return SCNVector3Zero }
        let projection = simd_double4x4(camera.projectionTransform(withViewportSize:bounds.size))
        let world = simd_double4x4(eye.worldTransform)
        let clip = projection * world.inverse * SIMD4<Double>(Double(point.x),Double(point.y),Double(point.z),1)
        let ndc = SIMD3(clip.x,clip.y,clip.z)/clip.w
        return SCNVector3(CGFloat((ndc.x+1)/2)*bounds.width,CGFloat((ndc.y+1)/2)*bounds.height,CGFloat((ndc.z+1)/2))
    }

    // MARK: Dropped text & outfit packages

    private func droppedOutfitPackageURL(_ pasteboard: NSPasteboard) -> URL? {
        guard let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] else {
            return nil
        }
        return urls.first { $0.pathExtension.lowercased() == "otoha-outfit" }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if onDropOutfitPackage != nil, droppedOutfitPackageURL(sender.draggingPasteboard) != nil {
            return .copy
        }
        return onDropText != nil && sender.draggingPasteboard.canReadObject(forClasses:[NSString.self],options:nil) ? .copy : []
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if let onDropOutfitPackage, let pkg = droppedOutfitPackageURL(sender.draggingPasteboard) {
            onDropOutfitPackage(pkg)
            return true
        }
        guard let text = sender.draggingPasteboard.readObjects(forClasses:[NSString.self],options:nil)?.first as? String,
              !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { return false }
        onDropText?(text)
        return true
    }
}

/// Renders a scene into a Metal layer off the main thread, one frame per request.
/// A request that arrives while a frame is in progress is drawn right after it, so the last state always shows.
/// Once requests stop, one more frame follows a moment later, as SCNView does, so resources that SceneKit
/// finished preparing after the last frame (such as right after the view appears) still show.
private final class SceneDrawer {
    let renderer: SCNRenderer
    private let device: MTLDevice?
    private let commands: MTLCommandQueue?
    private let queue = DispatchQueue(label:"otoha.render",qos:.userInteractive)
    private struct State { var busy = false, again = false, requests = 0, trailing = false }
    private let state = OSAllocatedUnfairLock(initialState:State())
    static let trailingDelay = 0.25
    /// Used only on the render queue.
    private var targets: (color: MTLTexture, depth: MTLTexture)?
    /// SceneKit encodes nothing while it is still preparing a scene, so its pass never clears the drawable,
    /// and a recycled drawable can show whatever the GPU last stored there, often a texture it just uploaded.
    /// Until this media time, each frame clears the drawable itself before SceneKit draws.
    private let clearUntil = OSAllocatedUnfairLock(initialState:CACurrentMediaTime()+3)
    /// New geometry or materials are about to show: clear each frame for a moment while SceneKit prepares them.
    func expectNewContent(for seconds: Double = 1.5) {
        let until = CACurrentMediaTime()+seconds
        clearUntil.withLock { $0 = max($0,until) }
    }
    static let sampleCount = 4
    init() {
        device = MTLCreateSystemDefaultDevice()
        commands = device?.makeCommandQueue()
        renderer = SCNRenderer(device:device,options:nil)
    }
    func makeLayer() -> CAMetalLayer {
        let layer = CAMetalLayer()
        layer.device = device
        layer.pixelFormat = .bgra8Unorm_srgb
        layer.colorspace = CGColorSpace(name:CGColorSpace.sRGB)
        layer.framebufferOnly = true
        layer.isOpaque = false
        return layer
    }
    /// Called on the main thread after the scene changed.
    func draw(_ layer: CAMetalLayer) {
        guard layer.drawableSize.width >= 1, layer.drawableSize.height >= 1 else { return }
        // Hand the main thread's pending scene changes to the renderer as one step.
        SCNTransaction.flush()
        let start = state.withLock { s -> Bool in
            s.requests += 1
            if s.busy { s.again = true; return false }
            s.busy = true; return true
        }
        if start { queue.async { [self] in render(layer) } }
    }
    private func render(_ layer: CAMetalLayer) {
        while true {
            autoreleasepool { frame(layer) }
            let next = state.withLock { s -> Int? in
                if s.again { s.again = false; return -1 }
                s.busy = false
                if s.trailing { return nil }
                s.trailing = true; return s.requests
            }
            guard let next else { return }
            if next >= 0 { trail(layer,after:next); return }
        }
    }
    /// Draws once more when no request came in for a moment after request number `seen`.
    private func trail(_ layer: CAMetalLayer, after seen: Int) {
        queue.asyncAfter(deadline:.now()+Self.trailingDelay) { [self] in
            let next = state.withLock { s -> Int? in
                // A running burst schedules its own trailing frame when it ends.
                if s.busy { s.trailing = false; return nil }
                if s.requests == seen { s.trailing = false; return -1 }
                return s.requests
            }
            guard let next else { return }
            if next < 0 { autoreleasepool { frame(layer) } } else { trail(layer,after:next) }
        }
    }
    private func frame(_ layer: CAMetalLayer) {
        guard let device, let commands, let drawable = layer.nextDrawable(),
              let buffer = commands.makeCommandBuffer() else { return }
        let output = drawable.texture
        if targets.map({ $0.color.width != output.width || $0.color.height != output.height }) ?? true {
            func target(_ format: MTLPixelFormat) -> MTLTexture? {
                let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:format,width:output.width,height:output.height,mipmapped:false)
                d.textureType = .type2DMultisample; d.sampleCount = Self.sampleCount
                d.usage = .renderTarget; d.storageMode = .private
                return device.makeTexture(descriptor:d)
            }
            guard let color = target(output.pixelFormat), let depth = target(.depth32Float) else { return }
            targets = (color,depth)
        }
        guard let targets else { return }
        if CACurrentMediaTime() < clearUntil.withLock({ $0 }) {
            let clear = MTLRenderPassDescriptor()
            clear.colorAttachments[0].texture = output
            clear.colorAttachments[0].loadAction = .clear
            clear.colorAttachments[0].clearColor = MTLClearColor(red:0,green:0,blue:0,alpha:0)
            clear.colorAttachments[0].storeAction = .store
            buffer.makeRenderCommandEncoder(descriptor:clear)?.endEncoding()
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = targets.color
        pass.colorAttachments[0].resolveTexture = output
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red:0,green:0,blue:0,alpha:0)
        pass.colorAttachments[0].storeAction = .multisampleResolve
        pass.depthAttachment.texture = targets.depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.storeAction = .dontCare
        renderer.render(atTime:CACurrentMediaTime(),viewport:CGRect(x:0,y:0,width:output.width,height:output.height),
                        commandBuffer:buffer,passDescriptor:pass)
        buffer.present(drawable)
        buffer.commit()
    }
}
