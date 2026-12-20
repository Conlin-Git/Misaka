import AppKit
import Metal
import SceneKit
import SwiftUI

/// Small stills for the action library: each action at its most expressive moment. Rows ask as they scroll
/// into view; one still renders at a time off the main thread, the newest request first, and every still is
/// kept in Application Support/ShiomiOtoha/Thumbnails under the character, the action and the resource version.
final class ActionThumbnails {
    /// Rendered size in pixels; rows show it at 30 × 33 points.
    static let pixels = CGSize(width:72,height:80)
    static func folder(in directory: URL, profile: String) -> URL {
        directory.appendingPathComponent("Thumbnails").appendingPathComponent(fileName(profile))
    }
    /// The character a still shows: the profile, and for an imported model its files and bone mapping.
    struct Subject: Equatable {
        let profile: String
        let model: URL?
        let mapping: [String:Int]
        /// Changes whenever the bundled motions or the imported model change, so old stills are not reused.
        let version: String
        init(_ profile: Profile, library: Library) {
            self.profile = profile.id
            let info = Bundle.main.infoDictionary ?? [:]
            var version = "\(info["CFBundleShortVersionString"] ?? "")-\(info["CFBundleVersion"] ?? "")"
            if profile.id == "original" {
                model = nil; mapping = [:]
            } else {
                let folder = library.folder(profile.id)
                model = folder; mapping = profile.mapping
                let modified = (try? folder.appendingPathComponent("model.json").resourceValues(forKeys:[.contentModificationDateKey]))?
                    .contentModificationDate?.timeIntervalSince1970 ?? 0
                let bones = profile.mapping.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator:",")
                version += "-\(Int(modified))-\(bones)"
            }
            self.version = ActionThumbnails.digest(version+"-panels2")
        }
    }
    private struct Request {
        let key: String
        let action: PetAction
        let subject: Subject
        var waiting: [UUID:(NSImage?)->Void]
    }

    private let directory: URL
    private let source: Character
    private let queue = DispatchQueue(label:"otoha.thumbnails",qos:.utility)
    private let memory = NSCache<NSString,NSImage>()
    private var failed = Set<String>()
    private var requests: [Request] = []
    private var rendering: Request?
    /// Made on the main thread from the shared character, then used only on `queue`.
    private var stage: Stage?

    /// `directory` is the library folder; `character` the loaded built-in character, whose meshes and motions are shared.
    init(directory: URL, character: Character) {
        self.directory = directory
        memory.countLimit = 250
        source = character
    }
    /// The settings window closed: rows still waiting get nil, so their tasks finish.
    deinit {
        let waiting = requests.flatMap(\.waiting.values)+(rendering?.waiting.values.map { $0 } ?? [])
        waiting.forEach { $0(nil) }
    }
    func key(_ action: PetAction, _ subject: Subject) -> String { subject.profile+"/"+action.rawValue+"-"+subject.version }
    func cached(_ action: PetAction, _ subject: Subject) -> NSImage? { memory.object(forKey:key(action,subject) as NSString) }

    /// Calls back on the main thread with the still, or nil when the action has none (static characters, missing clips).
    @discardableResult func request(_ action: PetAction, _ subject: Subject, token: UUID = UUID(),
                                    done: @escaping (NSImage?) -> Void) -> UUID {
        let key = key(action,subject)
        if let image = memory.object(forKey:key as NSString) { done(image); return token }
        if failed.contains(key) { done(nil); return token }
        if rendering?.key == key { rendering?.waiting[token] = done; return token }
        if let index = requests.firstIndex(where:{ $0.key == key }) {
            var request = requests.remove(at:index)
            request.waiting[token] = done
            requests.append(request)
        } else {
            requests.append(Request(key:key,action:action,subject:subject,waiting:[token:done]))
        }
        pump()
        return token
    }
    /// The row scrolled away: its still is no longer urgent, and its callback gets nil.
    func cancel(_ token: UUID) {
        if let done = rendering?.waiting.removeValue(forKey:token) { done(nil); return }
        guard let index = requests.firstIndex(where:{ $0.waiting[token] != nil }) else { return }
        requests[index].waiting.removeValue(forKey:token)?(nil)
        if requests[index].waiting.isEmpty { requests.remove(at:index) }
    }
    @MainActor func image(_ action: PetAction, _ subject: Subject) async -> NSImage? {
        let token = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(returning:nil); return }
                request(action,subject,token:token) { continuation.resume(returning:$0) }
            }
        } onCancel: { [weak self] in
            DispatchQueue.main.async { self?.cancel(token) }
        }
    }

    private func pump() {
        guard rendering == nil, let next = requests.popLast() else { return }
        rendering = next
        if stage == nil { stage = Stage(character:Character(sharing:source)) }
        var still = next.action.rawValue
        if next.action == .sit { still = next.subject.model == nil ? "SideSit-v3" : "SideSit-v2" }
        if next.action == .run && next.subject.model == nil { still = "Run-v2" }
        let stage = stage!, file = Self.folder(in:directory,profile:next.subject.profile)
            .appendingPathComponent(Self.fileName(still)+"-"+next.subject.version+".png")
        queue.async { [weak self] in
            let image = NSImage(contentsOf:file) ?? stage.render(next.action,next.subject).map { image -> NSImage in
                self?.write(image,to:file,version:next.subject.version)
                return image
            }
            DispatchQueue.main.async {
                guard let self else { return }
                let finished = self.rendering
                self.rendering = nil
                if let image { self.memory.setObject(image,forKey:next.key as NSString) } else { self.failed.insert(next.key) }
                finished?.waiting.values.forEach { $0(image) }
                self.pump()
            }
        }
    }
    /// Saves the still and removes the character's stills of other resource versions.
    private var cleaned = Set<URL>() // accessed only on queue
    private func write(_ image: NSImage, to file: URL, version: String) {
        let folder = file.deletingLastPathComponent()
        let files = FileManager.default
        try? files.createDirectory(at:folder,withIntermediateDirectories:true)
        if cleaned.insert(folder.appendingPathComponent(version)).inserted {
            for old in (try? files.contentsOfDirectory(atPath:folder.path)) ?? [] where old.hasSuffix(".png") && !old.hasSuffix("-"+version+".png") {
                try? files.removeItem(at:folder.appendingPathComponent(old))
            }
        }
        guard let bitmap = image.cgImage(forProposedRect:nil,context:nil,hints:nil) else { return }
        try? OutfitPainter.writePNG(bitmap,to:file)
    }
    private static func fileName(_ text: String) -> String {
        String(text.map { $0 == "/" || $0 == ":" ? "_" : $0 })
    }
    /// A short stable hash (FNV-1a) for file names.
    static func digest(_ text: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in text.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
        return String(hash,radix:16)
    }

    /// A scene of its own with the desktop's camera and lights. Used only on the render queue.
    private final class Stage {
        let character: Character
        let scene = SCNScene()
        let camera = SCNNode()
        var model: (subject: Subject, model: ImportedModel)?
        private lazy var panels: ModularWardrobe? = {
            guard ProcessInfo.processInfo.environment["OTOHA_LEGACY_OUTFIT"] != "1",
                  let skin = character.schoolSkin, let mesh = skin.baseGeometry else { return nil }
            let body = GarmentBody(key:"builtin-school",parts:[(mesh,skin)])
            guard let uniform = ModularOutfit(school:body,hidden:[],separated:nil,faces:[],clothes:[]) else { return nil }
            return ModularWardrobe(uniform,character:character,materials:[:])
        }()
        lazy var renderer: SCNRenderer? = {
            guard let device = MTLCreateSystemDefaultDevice() else { return nil }
            let renderer = SCNRenderer(device:device,options:nil)
            renderer.scene = scene
            renderer.pointOfView = camera
            return renderer
        }()
        init(character: Character) {
            self.character = character
            scene.background.contents = NSColor.clear
            scene.rootNode.addChildNode(character.root)
            camera.camera = SCNCamera()
            camera.camera?.usesOrthographicProjection = true
            camera.camera?.zNear = 0.01; camera.camera?.zFar = 20
            // Closer than the desktop window: 1.36 m from just below the feet to above a jump.
            camera.camera?.orthographicScale = 0.68
            camera.simdPosition = SIMD3(0,0.6,3)
            scene.rootNode.addChildNode(camera)
            for (type,intensity,position) in [(SCNLight.LightType.ambient,650.0,SCNVector3Zero),
                                              (.directional,670,SCNVector3(-1.5,2.5,2.5)),(.directional,280,SCNVector3(1.5,1,-1.5))] {
                let node = SCNNode(), light = SCNLight()
                light.type = type; light.intensity = intensity
                node.light = light; node.position = position
                if type != .ambient { node.look(at:SCNVector3(0,0.55,0)) }
                scene.rootNode.addChildNode(node)
            }
        }
        func render(_ action: PetAction, _ subject: Subject) -> NSImage? {
            guard let renderer, (try? character.prepare(action)) != nil else { return nil }
            let duration = character.duration(action)
            guard duration > 0 else { return nil }
            var imported: ImportedModel?
            if let folder = subject.model {
                if model?.subject != subject {
                    model?.model.root.removeFromParentNode()
                    model = nil
                    guard let loaded = try? ImportedModel(directory:folder) else { return nil }
                    loaded.bind(to:character,overrides:subject.mapping)
                    guard loaded.canAnimate else { return nil }
                    scene.rootNode.addChildNode(loaded.root)
                    model = (subject,loaded)
                }
                imported = model?.model
            } else if let current = model {
                current.model.root.removeFromParentNode()
                model = nil
            }
            SCNTransaction.begin()
            SCNTransaction.disableActions = true
            character.root.isHidden = imported != nil
            let schoolSeat = action == .sit && imported == nil
            if schoolSeat {
                // The wrist correction is fitted after placing the hands on the lap.
                let time = duration*0.60
                var pose = character.sample(.sit,time)
                WardrobePose(character)?.fit(&pose,action:.sit,time:time)
                character.apply(pose)
            } else {
                character.apply(keyPose(action,duration:duration))
            }
            if imported == nil {
                if let panels {
                    panels.update(bend:0,seat:schoolSeat ? 1 : 0,hips:character.bones[0].simdPosition.y,run:action == .run)
                    panels.finishPose(character)
                } else {
                    character.fitSchoolPose(seat:schoolSeat ? 1 : 0,running:action == .run)
                }
            }
            character.face?.apply(FaceMood(action:action),blink:0,opening:0)
            imported?.apply(source:character)
            SCNTransaction.commit()
            SCNTransaction.flush()
            return renderer.snapshot(atTime:0,with:ActionThumbnails.pixels,antialiasingMode:.multisampling4X)
        }
        /// The sampled moment furthest from the opening pose, away from the very ends of the clip.
        private func keyPose(_ action: PetAction, duration: Double) -> [Transform] {
            let opening = character.sample(action,0)
            var best = opening, bestScore = -Float.infinity
            for step in 1...11 {
                let pose = character.sample(action,duration*Double(step)/12)
                let score = zip(pose,opening).reduce(Float(0)) { sum,pair in
                    sum + 2*acos(min(1,abs(simd_dot(pair.0.rotation.vector,pair.1.rotation.vector))))
                }
                if score > bestScore { best = pose; bestScore = score }
            }
            return best
        }
    }
}

// Used only on the main thread; the cancellation handler hops there before touching it.
extension ActionThumbnails: @unchecked Sendable {}

/// The still beside an action in the library; asks for it once the row is on screen.
struct ActionThumbnail: View {
    let action: PetAction
    let subject: ActionThumbnails.Subject
    let thumbnails: ActionThumbnails
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius:4).fill(Color.secondary.opacity(0.08))
            if let image { Image(nsImage:image).resizable().interpolation(.high).aspectRatio(contentMode:.fit) }
        }
        .frame(width:30,height:33)
        .accessibilityHidden(true)
        .task(id:thumbnails.key(action,subject)) {
            image = thumbnails.cached(action,subject)
            if image == nil { image = await thumbnails.image(action,subject) }
        }
    }
}
