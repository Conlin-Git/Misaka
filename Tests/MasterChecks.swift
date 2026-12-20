import SceneKit

/// Export the same remapped palette, masks and shape keys that the app uses.
/// Never infer a garment's joints from its local file indices.
func captureMasterSource(_ view: PetView, to dir: URL) throws {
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
        [nil,nil,nil,nil],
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
    for action in PetAction.allCases {
        try c.prepare(action)
        view.player.play(action,at:now,repeating:true)
        let duration = c.duration(action), last = Int((duration*30).rounded())
        let first = now+view.player.entryDuration
        var data = Data(), controls = [SIMD4<Float>]()
        for frame in -Int(view.player.entryDuration*30)...last {
            autoreleasepool {
                let phase = min(duration-1e-6,max(1e-6,Double(frame)/30))
                view.tick(first+(frame < 0 ? Double(frame)/30 : phase))
                guard frame >= 0, let wardrobe = view.modular else { return }
                let root = c.root.simdWorldTransform.inverse
                data.append(pack(zip(bones,inverse).map { root * $0.simdWorldTransform * $1 }))
                let node = wardrobe.parts.first { $0.piece.layer == .bottom }?.node
                let morph = node?.morpher
                let a = Float(morph?.weight(forTargetAt:0) ?? 0)
                let seated = morph?.targets.count == 2
                controls.append(SIMD4(seated ? 0:a,seated ? a:0,seated ? Float(morph!.weight(forTargetAt:1)):0,wardrobe.running ? 1:0))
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
        let hips = c.bones[0]
        for (name,phase) in [("Air_Squat",0.43),("Crouch_Idle_02_Looking_Around",0.5)] {
            guard let action = PetAction(rawValue:name) else { throw PetError(name) }
            now += 60
            view.player.resetToIdle(at:now)
            try c.prepare(action)
            view.player.play(action,at:now,repeating:true)
            let duration = c.duration(action)
            let start = now+view.player.entryDuration
            var data = Data()
            let key = bottom+"-"+name
            for t in -Int(view.player.entryDuration*30)...Int((duration*30).rounded()) {
                try autoreleasepool {
                    view.tick(start+min(duration-1e-6,Double(t)/30))
                    guard t >= 0 else { return }
                    let root = c.root.simdWorldTransform.inverse
                    let frame = root*hips.simdWorldTransform
                    var positions = [SIMD3<Float>]()
                    if let draw = c.root.childNodes.first(where:{ $0.name == "denim-fitted" }),
                       !draw.isHidden, let source = draw.geometry?.sources(for:.vertex).first {
                        let v = MeshReader.vectors(source)
                        positions = rear.map { SIMD3(v[$0].x,v[$0].y,v[$0].z) }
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
                    guard t == Int(phase*duration*30) else { return }
                    for (angle,yaw) in [("side",Float.pi/2), ("rear",Float.pi), ("oblique",Float.pi*0.72)] {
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
