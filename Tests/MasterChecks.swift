import SceneKit

/// Export the same remapped palette, masks and shape keys that the app uses.
/// Never infer a garment's joints from its local file indices.
func captureMasterSource(_ view: PetView, to dir: URL, contacts: Bool = false, top: String? = nil) throws {
    let c = view.player.character
    try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
    func pack<T>(_ a: [T]) -> Data { a.withUnsafeBytes { Data($0) } }
    func save(_ value: Any, _ name: String) throws {
        try PropertyListSerialization.data(fromPropertyList:value,format:.binary,options:0)
            .write(to:dir.appendingPathComponent(name),options:.atomic)
    }
    let bones = c.skinBones
    guard let matrices = c.schoolSkin?.boneInverseBindTransforms, matrices.count == bones.count else {
        throw PetError("缺少绑定矩阵")
    }
    let inverse = matrices.map { simd_float4x4($0.scnMatrix4Value) }
    let parents = bones.map { b in bones.firstIndex { $0 === b.parent } ?? -1 }
    try save(["names":bones.map { $0.name ?? "" },"parent":parents,"inverse":pack(inverse)],"rig.bin")
    let outfits: [[String?]] = [
        [top,nil,nil,nil],
        [BuiltinClothing.tee,BuiltinClothing.jeans,BuiltinClothing.bareLegs,BuiltinClothing.maryJanes],
        [BuiltinClothing.loungeTee,BuiltinClothing.joggers,BuiltinClothing.socks,nil],
        [BuiltinClothing.tee,nil,BuiltinClothing.bareLegs,BuiltinClothing.maryJanes],
        [BuiltinClothing.loungeTee,nil,BuiltinClothing.socks,nil],
        [nil,BuiltinClothing.jeans,nil,nil]
    ]
    for (i,items) in outfits.enumerated().reversed() {
        var outfit = Outfit()
        for (slot,item) in zip(["top","bottom","legwear","shoes"],items) { outfit.worn[slot] = item }
        view.dress(outfit,items:BuiltinClothing.items)
        let end = Date().addingTimeInterval(15)
        while !view.outfitSettled && Date() < end { RunLoop.main.run(until:Date().addingTimeInterval(0.01)) }
        guard view.outfitSettled, let wardrobe = view.modular else { throw PetError("母版装配失败") }
        var layers = [[String:Any]]()
        for part in wardrobe.parts {
            let p = part.piece, m = p.fit
            var entry: [String:Any] = [
                "layer":Int(p.layer.rawValue),"source":p.source,"ids":pack(p.original.map(UInt32.init)),
                "positions":pack(m.positions),"normals":pack(m.normals),"uv":pack(m.uvs),
                "joints":pack(m.joints),"weights":pack(m.weights),
                "parts":m.parts.map { ["name":$0.material.name ?? "school","faces":pack($0.triangles)] as [String:Any] }
            ]
            if let seat = p.seat { entry["seat"] = pack(seat) }
            if let bend = p.bend { entry["bend"] = pack(bend) }
            if let run = p.run { entry["runJoints"] = pack(run.joints); entry["runWeights"] = pack(run.weights) }
            layers.append(entry)
        }
        try save(layers,"look\(i).bin")
    }
    var now = 1000.0, start = 0, clips = [[String:Any]]()
    let file = dir.appendingPathComponent("poses.bin")
    try Data().write(to:file)
    let out = try FileHandle(forWritingTo:file)
    defer { try? out.close() }
    let drawFile = dir.appendingPathComponent("skirt.bin")
    if contacts { try Data().write(to:drawFile) }
    let drawOut = contacts ? try FileHandle(forWritingTo:drawFile) : nil
    defer { try? drawOut?.close() }
    for action in PetAction.allCases where top == nil || ["Chicken_Dance","Air_Squat","Crouch_Idle_02_Looking_Around"].contains(action.rawValue) {
        try c.prepare(action)
        view.player.play(action,at:now,repeating:true)
        let duration = c.duration(action), last = Int((duration*30).rounded())
        let first = now+view.player.entryDuration
        var data = Data(), controls = [SIMD4<Float>]()
        for frame in -Int(view.player.entryDuration*30)...last {
            try autoreleasepool {
                let phase = min(duration-1e-6,max(1e-6,Double(frame)/30))
                view.tick(first+(frame < 0 ? Double(frame)/30 : phase))
                guard frame >= 0, let wardrobe = view.modular else { return }
                let root = c.root.simdWorldTransform.inverse
                data.append(pack(zip(bones,inverse).map { root * $0.simdWorldTransform * $1 }))
                let node = wardrobe.parts.first { $0.piece.layer == .bottom && $0.piece.source == "school" }?.node
                let morph = node?.morpher
                let a = Float(morph?.weight(forTargetAt:0) ?? 0)
                let seated = morph?.targets.count == 2
                let high = seated ? Float(morph!.weight(forTargetAt:1)) : 0
                controls.append(SIMD4(seated ? 0:a,seated ? a:0,high,wardrobe.running ? 1:0))
                if let drawOut {
                    guard let cloth = wardrobe.clearance, let node,
                          node.isHidden != cloth.draw.isHidden else { throw PetError("没有唯一的可见裙装") }
                    let bytes = cloth.positions.count*MemoryLayout<SIMD3<Float>>.stride
                    if seated && a+high >= 1 {
                        try check(!node.isHidden,"侧坐必须使用原修形")
                        try drawOut.write(contentsOf:Data(count:bytes))
                    } else {
                        guard !cloth.draw.isHidden, let source = cloth.draw.geometry?.sources(for:.vertex).first,
                              source.dataOffset == 0, source.dataStride == 16, source.data.count >= bytes else {
                            throw PetError("未取得动态裙片 "+action.rawValue+" "+String(frame))
                        }
                        try drawOut.write(contentsOf:source.data.prefix(bytes))
                    }
                }
            }
        }
        try check(data.count == (last+1)*64*bones.count,"母版动作帧缺失")
        try out.write(contentsOf:data)
        clips.append(["name":action.rawValue,"start":start,"frames":last+1,"controls":pack(controls)])
        start += last+1
        now = first+duration
        SCNTransaction.flush()
    }
    try save(clips,"clips.bin")
    print("已导出 \(bones.count) 根骨骼，\(clips.count) 个动作，\(start) 帧")
}

/// Hip rotations of every action for Tools/bake_hips.py, 15 frames a second with the entry
/// from standing. Both matrices are the skinning of a thigh relative to the pelvis, so they
/// carry a bind space point. `seated` holds the whole palette of the settled side sit.
/// Shoulders and arms of every action in the frame of the chest, for Tools/bake_sleeves.py.
/// The first pose is the standing one, which becomes the rest shape of the short tee.
func captureArmPoses(_ view: PetView, to dir: URL) throws {
    let c = view.player.character
    try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
    var outfit = Outfit()
    outfit.worn["top"] = BuiltinClothing.tee
    outfit.worn["bottom"] = BuiltinClothing.jeans
    view.dress(outfit,items:BuiltinClothing.items)
    let end = Date().addingTimeInterval(12)
    while !view.outfitSettled && Date() < end { RunLoop.main.run(until:Date().addingTimeInterval(0.01)) }
    guard view.outfitSettled, let inverse = c.schoolSkin?.boneInverseBindTransforms?.map({ simd_float4x4($0.scnMatrix4Value) }),
          inverse.count == c.skinBones.count else { throw PetError("白 T 未装配") }
    let joints = try ["Spine2","Spine1","Spine","LeftShoulder","RightShoulder","LeftArm","RightArm","LeftForeArm","RightForeArm"].map { part -> Int in
        guard let i = c.skinBones.firstIndex(where:{ $0.name == "mixamorig:"+part }) else { throw PetError(part) }
        return i
    }
    var poses = Data(), actions = [[String:Any]](), total = 0, now = 5000.0
    for action in PetAction.allCases {
        try autoreleasepool {
            try c.prepare(action)
            now += 60
            view.player.resetToIdle(at:now)
            view.player.play(action,at:now,repeating:true)
            let length = view.player.entryDuration+c.duration(action)
            var count = 0
            for t in stride(from:0,to:length,by:1.0/15) {
                view.tick(now+t)
                let m = joints.map { c.skinBones[$0].simdWorldTransform*inverse[$0] }, chest = m[0].inverse
                for k in 1..<m.count { withUnsafeBytes(of:chest*m[k]) { poses.append(contentsOf:$0) } }
                count += 1
            }
            actions.append(["action":action.rawValue,"start":total,"count":count])
            total += count
            now += length
        }
    }
    try poses.write(to:dir.appendingPathComponent("arms.bin"))
    try inverse.withUnsafeBytes { try Data($0).write(to:dir.appendingPathComponent("inverse")) }
    try JSONSerialization.data(withJSONObject:c.skinBones.map { $0.name ?? "" }).write(to:dir.appendingPathComponent("bones.json"))
    try JSONSerialization.data(withJSONObject:actions).write(to:dir.appendingPathComponent("arms.json"))
    print("手臂姿态 \(total) 帧")
}

func captureHipPoses(_ view: PetView, to dir: URL) throws {
    let c = view.player.character
    try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
    var outfit = Outfit()
    outfit.worn["top"] = BuiltinClothing.tee
    outfit.worn["bottom"] = BuiltinClothing.jeans
    view.dress(outfit,items:BuiltinClothing.items)
    let end = Date().addingTimeInterval(12)
    while !view.outfitSettled && Date() < end { RunLoop.main.run(until:Date().addingTimeInterval(0.01)) }
    guard view.outfitSettled, let inverse = c.schoolSkin?.boneInverseBindTransforms?.map({ simd_float4x4($0.scnMatrix4Value) }),
          inverse.count == c.skinBones.count else { throw PetError("牛仔裤未装配") }
    let joints = try ["Hips","LeftUpLeg","RightUpLeg"].map { part -> Int in
        guard let i = c.skinBones.firstIndex(where:{ $0.name == "mixamorig:"+part }) else { throw PetError(part) }
        return i
    }
    var poses = Data(), actions = [[String:Any]](), total = 0, now = 5000.0
    for action in PetAction.allCases {
        try autoreleasepool {
            try c.prepare(action)
            now += 60
            view.player.resetToIdle(at:now)
            view.player.play(action,at:now,repeating:true)
            let length = view.player.entryDuration+c.duration(action)
            var count = 0
            for t in stride(from:0,to:length,by:1.0/15) {
                view.tick(now+t)
                let m = joints.map { c.skinBones[$0].simdWorldTransform*inverse[$0] }
                let pelvis = m[0].inverse
                for k in 1...2 { withUnsafeBytes(of:pelvis*m[k]) { poses.append(contentsOf:$0) } }
                count += 1
            }
            actions.append(["name":action.rawValue,"start":total,"count":count])
            total += count
            now += length
        }
    }
    now += 60
    view.player.resetToIdle(at:now)
    view.player.play(.sit,at:now,repeating:true)
    for t in stride(from:0,through:view.player.entryDuration+c.duration(.sit)*0.60,by:1.0/30) { view.tick(now+t) }
    let root = c.root.simdWorldTransform.inverse
    let seated = zip(c.skinBones,inverse).map { root*$0.simdWorldTransform*$1 }
    try poses.write(to:dir.appendingPathComponent("hips.f4"))
    try seated.withUnsafeBytes { try Data($0).write(to:dir.appendingPathComponent("seated.f4")) }
    try inverse.withUnsafeBytes { try Data($0).write(to:dir.appendingPathComponent("inverse.f4")) }
    let info: [String:Any] = ["bones":c.skinBones.map { $0.name ?? "" },"actions":actions,"frames":total]
    try JSONSerialization.data(withJSONObject:info,options:[.prettyPrinted,.sortedKeys])
        .write(to:dir.appendingPathComponent("hips.json"))
    print("髋部姿态采样 \(total) 帧，\(actions.count) 个动作")
}

/// Measure the actual CPU-fitted panels, including interpolation on entry,
/// descent, the hold and the ascent. Also retain side and rear reference images.
func captureSquats(_ view: PetView, to dir: URL) throws {
    let c = view.player.character
    try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
    guard let gpu = MTLCreateSystemDefaultDevice() else { throw PetError("缺少 Metal") }
    let renderer = SCNRenderer(device:gpu,options:nil)
    renderer.scene = view.scene
    renderer.pointOfView = view.pointOfView
    view.scene?.background.contents = NSColor(white:0.85,alpha:1)
    var now = 3000.0
    for bottom in [BuiltinClothing.jeans,BuiltinClothing.joggers,"school"] {
        var outfit = Outfit()
        outfit.worn["top"] = BuiltinClothing.tee
        if bottom != "school" { outfit.worn["bottom"] = bottom }
        view.dress(outfit,items:BuiltinClothing.items)
        let end = Date().addingTimeInterval(12)
        while !view.outfitSettled && Date() < end { RunLoop.main.run(until:Date().addingTimeInterval(0.01)) }
        guard let wardrobe = view.modular, let cloth = wardrobe.parts.first(where:{
            $0.piece.layer == .bottom && $0.piece.source == bottom
        }) else { throw PetError("无法提取下装") }
        let m = cloth.piece.fit
        let rear = m.positions.indices.filter { i in
            let y = 750-635*m.uvs[i].y
            return bottom == "school" || (y > 460 && y <= 724)
        }
        let chart = rear.map { m.uvs[$0] }
        let file = dir.appendingPathComponent(bottom)
        try chart.withUnsafeBytes { try Data($0).write(to:file.appendingPathExtension("uv")) }
        let bind = rear.map { m.positions[$0] }
        try bind.withUnsafeBytes { try Data($0).write(to:file.appendingPathExtension("bind")) }
        // Export the actual panel topology and animated texture coordinates.
        // Belt loops and pocket stitches can share chart coordinates.
        if let fabric = m.parts.first(where:{ ["denim","fleece"].contains($0.material.name ?? "") }) {
            let index = Dictionary(uniqueKeysWithValues:rear.enumerated().map { (UInt32($0.element),UInt32($0.offset)) })
            var triangles = [UInt32]()
            for i in stride(from:0,to:fabric.triangles.count,by:3) {
                let face = fabric.triangles[i..<i+3].compactMap { index[$0] }
                if face.count == 3 { triangles.append(contentsOf:face) }
            }
            try triangles.withUnsafeBytes { try Data($0).write(to:file.appendingPathExtension("tri")) }
        }
        let hips = c.bones[0]
        for (name,phase) in [("Air_Squat",0.43),("Crouch_Idle_02_Looking_Around",0.5)] {
            guard let action = PetAction(rawValue:name) else { throw PetError(name) }
            now += 60
            view.player.resetToIdle(at:now)
            try c.prepare(action)
            view.player.play(action,at:now,repeating:true)
            let duration = c.duration(action)
            let start = now+view.player.entryDuration
            var data = Data(), mapped = Data()
            let key = bottom+"-"+name
            for t in -Int(view.player.entryDuration*30)...Int((duration*30).rounded()) {
                try autoreleasepool {
                    view.tick(start+min(duration-1e-6,Double(t)/30))
                    guard t >= 0 else { return }
                    let root = c.root.simdWorldTransform.inverse
                    let frame = root*hips.simdWorldTransform
                    var positions = [SIMD3<Float>]()
                    var tex = chart
                    if let draw = c.root.childNodes.first(where:{ $0.name == "denim-fitted" }),
                       !draw.isHidden, let source = draw.geometry?.sources(for:.vertex).first {
                        let v = MeshReader.vectors(source)
                        positions = rear.map { SIMD3(v[$0].x,v[$0].y,v[$0].z) }
                        guard let uv = draw.geometry?.sources(for:.texcoord).first, uv.vectorCount == v.count else {
                            throw PetError("缺少裤装动态纹理坐标")
                        }
                        let st = MeshReader.vectors(uv)
                        tex = rear.map { SIMD2(st[$0].x,st[$0].y) }
                    } else {
                        let weight = Float(cloth.node.morpher?.weight(forTargetAt:0) ?? 0)
                        let inv = c.schoolSkin!.boneInverseBindTransforms!
                        let palette = zip(c.skinBones,inv).map { root*$0.simdWorldTransform*simd_float4x4($1.scnMatrix4Value) }
                        positions = rear.map { i in
                            let base = m.positions[i]
                            let v = base+((cloth.piece.bend?[i] ?? base)-base)*weight
                            var out = SIMD4<Float>.zero
                            for k in 0..<4 { out += (palette[Int(m.joints[i][k])]*SIMD4(v,1))*m.weights[i][k] }
                            return SIMD3(out.x,out.y,out.z)
                        }
                    }
                    try check(positions.count == chart.count && positions.allSatisfy { simd_length_squared($0) < 4 },
                              "下蹲衣片坐标异常")
                    withUnsafeBytes(of:frame) { data.append(contentsOf:$0) }
                    positions.withUnsafeBytes { data.append(contentsOf:$0) }
                    if bottom != "school" { tex.withUnsafeBytes { mapped.append(contentsOf:$0) } }
                    guard t == Int(phase*duration*30) else { return }
                    for (angle,yaw) in [("front",Float.zero), ("side",Float.pi/2), ("rear",Float.pi), ("oblique",Float.pi*0.72)] {
                        view.resetView()
                        view.setCameraYaw(yaw)
                        view.cameraNode.camera?.orthographicScale = 0.258
                        let origin = hips.simdConvertPosition(.zero,to:c.root)
                        view.cameraNode.simdPosition = origin+view.cameraNode.simdOrientation.act(SIMD3(0,0,2))
                        let shot = renderer.snapshot(atTime:start+Double(t)/30,with:CGSize(width:620,height:580),antialiasingMode:.multisampling4X)
                        guard let image = shot.cgImage(forProposedRect:nil,context:nil,hints:nil) else { throw PetError(key) }
                        try OutfitPainter.writePNG(image,to:dir.appendingPathComponent(key+"-"+angle+".png"))
                    }
                    view.resetView()
                }
            }
            try data.write(to:dir.appendingPathComponent(key+".bin"))
            if !mapped.isEmpty { try mapped.write(to:dir.appendingPathComponent(key+".uv")) }
            now = start+duration
        }
    }
}

func checkMasterAsset(_ root: URL, output: URL) throws {
    guard let body = BodyMaster.bundled else { throw PetError("无法解码白模") }
    var broken = try Data(contentsOf:root.appendingPathComponent("Clothing/body-master.bin"))
    broken[broken.count-1] ^= 1
    try check(BodyMaster(broken,root:root) == nil && BodyMaster(Data(),root:root) == nil,
              "损坏的白模必须回退")
    for mesh in [body.form,body.collision] {
        var edges = [SIMD2<UInt32>:Int]()
        for t in stride(from:0,to:mesh.triangles.count,by:3) {
            for k in 0..<3 {
                let a = mesh.triangles[t+k], b = mesh.triangles[t+(k+1)%3]
                try check(a != b,"白模有退化边")
                edges[SIMD2(min(a,b),max(a,b)),default:0] += 1
            }
        }
        try check(edges.values.allSatisfy { $0 == 2 },"白模有开放边或非流形边")
        try check(mesh.positions.count-edges.count+mesh.triangles.count/3 == 2,"白模拓扑异常")
        print("闭合网格",mesh.positions.count,"个点",mesh.triangles.count/3,"个三角形")
    }
    // A missing calf panel should inherit from the calf, never from an
    // unrelated distant surface. A close, visible cuff must retain its own fit.
    guard let shin = body.names.firstIndex(of:"mixamorig:LeftLeg"),
          let hip = body.names.firstIndex(of:"mixamorig:Hips") else { throw PetError("身体骨缺失") }
    let guide = body.form
    guard let v = guide.positions.indices.first(where:{ i in
        let p = guide.positions[i]
        return p.x > 0 && abs(p.y-0.2) < 0.01 && p.z > -0.01 && guide.dominant(i) == shin
    }) else { throw PetError("小腿采样缺失") }
    let center = guide.positions[v]
    var cloth = GarmentMesh()
    cloth.positions = [center,center+SIMD3(0.001,0,0),center+SIMD3(0,0.001,0)]
    cloth.normals = Array(repeating:SIMD3(0,0,1),count:3)
    cloth.uvs = [.zero, SIMD2(1,0), SIMD2(0,1)]
    cloth.parts = [.init(triangles:[0,1,2],material:SCNMaterial())]
    let spec = WardrobeItem.Spec(name:"测试袜口",slot:.legwear)
    for dz: Float in [0.002,0.070] {
        var visible = SkinnedSurface()
        visible.positions = cloth.positions.map { $0-SIMD3(0,0,dz) }
        visible.triangles = [0,1,2]
        visible.normals = cloth.normals
        visible.weights = Array(repeating:SIMD4(1,0,0,0),count:3)
        visible.joints = Array(repeating:SIMD4(UInt16(hip),0,0,0),count:3)
        let fit = GarmentFitter.fit(cloth,spec:spec,bodies:[visible],boneNames:body.names,
                                    bindWorld:Array(repeating:matrix_identity_float4x4,count:body.names.count),form:guide)
        try check(fit?.joints.allSatisfy { Int($0.x) == (dz > 0.05 ? shin : hip) } == true,"白模补权重范围错误")
    }
    try body.obj().write(to:output,atomically:true,encoding:.utf8)
    print("PASS")
}

/// Save paired pictures from the same final pose, toggling
/// only the draw node. The spring simulation advances once per time sample.
func captureSkirt(_ view: PetView, to dir: URL) throws {
    let c = view.player.character
    try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
    guard let gpu = MTLCreateSystemDefaultDevice() else { throw PetError("缺少 Metal") }
    let renderer = SCNRenderer(device:gpu,options:nil)
    renderer.scene = view.scene
    renderer.pointOfView = view.pointOfView
    view.scene?.background.contents = NSColor(white:0.85,alpha:1)
    let shots = ["Chicken_Dance":[0,36,87,91,95], "Air_Squat":[36],
                 "Run":[6], "Crouch_Idle_02_Looking_Around":[80],
                 "Twist_Dance":[38], "Roundhouse_Kick":[33], "Backflip":[67], "Breakdance_1990":[2,20], "VendingKick":[19]]
    var now = 1000.0
    for (index,top) in [nil,BuiltinClothing.tee,BuiltinClothing.loungeTee].enumerated() {
        var outfit = Outfit()
        outfit.worn["top"] = top
        view.dress(outfit,items:BuiltinClothing.items)
        let end = Date().addingTimeInterval(15)
        while !view.outfitSettled && Date() < end { RunLoop.main.run(until:Date().addingTimeInterval(0.01)) }
        guard let wardrobe = view.modular, let fitted = wardrobe.clearance,
              let skirt = wardrobe.parts.first(where: { $0.piece.layer == .bottom && $0.piece.source == "school" }),
              skirt.node.parent === fitted.draw.parent else { throw PetError("缺少动态裙摆") }
        for action in PetAction.allCases {
            let name = action.rawValue
            guard let frames = shots[name], index == 0 || name == "Chicken_Dance" else { continue }
            try c.prepare(action)
            view.player.play(action,at:now,repeating:true)
            let duration = c.duration(action), last = Int((duration*30).rounded())
            let first = now+view.player.entryDuration
            for frame in -Int(view.player.entryDuration*30)...last {
                try autoreleasepool {
                    let phase = min(duration-1e-6,max(1e-6,Double(frame)/30))
                    let time = first+(frame < 0 ? Double(frame)/30 : phase)
                    view.tick(time)
                    try check(fitted.draw.isHidden != skirt.node.isHidden,"裙摆重复或丢失")
                    guard frame >= 0 else { return }
                    try check(fitted.positions.allSatisfy { simd_length_squared($0).isFinite },"动态裙摆异常")
                    guard frames.contains(frame), index == 0 || frame == 91 else { return }
                    let pelvis = c.bones[0].simdConvertPosition(.zero,to:c.root)
                    let corrected = !fitted.draw.isHidden
                    for (side,yaw) in [("front",Float.zero),("side",-Float.pi/3),("back",Float.pi)] {
                        view.setCameraYaw(yaw)
                        view.cameraNode.camera?.orthographicScale = 0.222
                        view.cameraNode.simdPosition = pelvis + view.cameraNode.simdOrientation.act(SIMD3(0,0,2))
                        for version in ["before","after"] {
                            let show = corrected && version == "after"
                            SCNTransaction.begin()
                            SCNTransaction.disableActions = true
                            skirt.node.isHidden = show
                            fitted.draw.isHidden = !show
                            SCNTransaction.commit()
                            SCNTransaction.flush()
                            let still = renderer.snapshot(atTime:time,with:CGSize(width:640,height:600),antialiasingMode:.multisampling4X)
                            guard let image = still.cgImage(forProposedRect:nil,context:nil,hints:nil) else {
                                throw PetError("裙摆渲染失败")
                            }
                            let file = "\(index)-\(name)-\(frame)-\(side)-\(version).png"
                            try OutfitPainter.writePNG(image,to:dir.appendingPathComponent(file))
                        }
                    }
                }
            }
            now = first+duration
        }
    }
}
