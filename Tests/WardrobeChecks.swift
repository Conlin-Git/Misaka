import AppKit
import SceneKit
import ImageIO
import UniformTypeIdentifiers

/// Imports abstract test items (flat colour patches and a sphere), wears them and takes them off again.
func checkWardrobe(_ view: PetView, library: Library, scratch: URL) throws {
    let files = FileManager.default
    let source = scratch.appendingPathComponent("wardrobe-source")
    try? files.removeItem(at:source)
    try files.createDirectory(at:source,withIntermediateDirectories:true)
    func png(_ name: String, opaque: Bool, draw: (CGContext) -> Void) throws -> URL {
        let ctx = CGContext(data:nil,width:256,height:256,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpace(name:CGColorSpace.sRGB)!,
                            bitmapInfo:(opaque ? CGImageAlphaInfo.noneSkipLast : CGImageAlphaInfo.premultipliedLast).rawValue)!
        draw(ctx)
        let url = source.appendingPathComponent(name)
        try OutfitPainter.writePNG(ctx.makeImage()!,to:url)
        return url
    }
    func cgImage(_ value: Any?) -> CGImage? {
        guard let value, CFGetTypeID(value as CFTypeRef) == CGImage.typeID else { return nil }
        return (value as! CGImage)
    }
    func rgba(_ image: CGImage) -> [UInt8] {
        var out = [UInt8](repeating:0,count:image.width*image.height*4)
        out.withUnsafeMutableBytes { raw in
            let ctx = CGContext(data:raw.baseAddress,width:image.width,height:image.height,bitsPerComponent:8,bytesPerRow:image.width*4,
                                space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(image,in:CGRect(x:0,y:0,width:image.width,height:image.height))
        }
        return out
    }
    // Opaque mask: the lower half of the UV square (brightness is the region).
    let mask = try png("mask.png",opaque:true) { ctx in
        ctx.setFillColor(CGColor(gray:0,alpha:1)); ctx.fill(CGRect(x:0,y:0,width:256,height:256))
        ctx.setFillColor(CGColor(gray:1,alpha:1)); ctx.fill(CGRect(x:0,y:0,width:256,height:128))
    }
    // Transparent overlay: one flat red square in the upper half.
    let overlay = try png("overlay.png",opaque:false) { ctx in
        ctx.setFillColor(CGColor(srgbRed:1,green:0,blue:0,alpha:1)); ctx.fill(CGRect(x:32,y:160,width:64,height:64))
    }
    let sphere = source.appendingPathComponent("sphere.scn")
    let scene = SCNScene(); scene.rootNode.addChildNode(SCNNode(geometry:SCNSphere(radius:0.03)))
    try check(scene.write(to:sphere,options:nil,delegate:nil,progressHandler:nil),"写出测试饰品")

    let profile = "original"
    try? files.removeItem(at:library.wardrobeFolder(profile))
    var top = try library.importWardrobe(mask,as:.mask(.top),profile:profile)
    try check(top.spec.fabric == .cotton && top.spec.mask == "mask.png","区域遮罩默认带棉布纹理")
    top.spec.tint = "#3366CC"; top.spec.fabric = .denim
    try library.save(top)
    let shoes = try library.importWardrobe(overlay,as:.overlay(.shoes),profile:profile)
    let charm = try library.importWardrobe(sphere,as:.model,profile:profile)
    try check(charm.isAccessory && charm.spec.bone == "Head","饰品默认挂在头部")
    let empty = source.appendingPathComponent("empty"); try files.createDirectory(at:empty,withIntermediateDirectories:true)
    try check((try? library.importWardrobe(empty,as:.folder,profile:profile)) == nil,"缺少 item.json 的文件夹不能导入")
    var escape = WardrobeItem.Spec(name:"越界",slot:.top); escape.overlay = "../mask.png"
    let escapeFolder = source.appendingPathComponent("escape"); try files.createDirectory(at:escapeFolder,withIntermediateDirectories:true)
    try JSONEncoder().encode(escape).write(to:escapeFolder.appendingPathComponent("item.json"))
    try check((try? library.importWardrobe(escapeFolder,as:.folder,profile:profile)) == nil,"服饰文件名不能指向文件夹外")
    let items = library.wardrobe(profile)
    let clothing = [BuiltinClothing.tee,BuiltinClothing.jeans,BuiltinClothing.maryJanes,BuiltinClothing.socks,BuiltinClothing.bareLegs,
                    BuiltinClothing.loungeTee,BuiltinClothing.joggers,BuiltinClothing.sneakers,BuiltinClothing.courtShoes]
    let accessories = CompanionMilestone.unlockedAccessories(for:library.companionStats,unlockAll:library.unlockAllAccessories)
    try check(items.filter(\.isBuiltin).map(\.id) == clothing + accessories.map(\.rawValue)
              && library.wardrobe("custom").allSatisfy { !$0.isBuiltin },"内置套装、袜子和已解锁的饰品只列在音羽的衣橱")
    try check(items.filter { !$0.isBuiltin }.map(\.id) == [top.id,shoes.id,charm.id],"服饰按导入顺序列出")
    try check(items.first { $0.id == top.id }?.spec == top.spec,"服饰调整写回 item.json")

    var outfit = Outfit()
    outfit.worn[WardrobeSlot.top.rawValue] = top.id
    outfit.worn[WardrobeSlot.shoes.rawValue] = shoes.id
    outfit.accessories = [charm.id]
    var dressedProfile = Profile.original; dressedProfile.outfit = outfit
    let decoded = try JSONDecoder().decode(Profile.self,from:JSONEncoder().encode(dressedProfile))
    try check(decoded.outfit == outfit,"搭配随角色设置保存")
    var retired = outfit
    retired.worn["shoes"] = Outfit.retiredShoe
    var fallback = outfit
    fallback.worn["shoes"] = nil
    let migrated = try JSONDecoder().decode(Outfit.self,from:JSONEncoder().encode(retired))
    try check(migrated == fallback,"移除旧款黑鞋只还原鞋位，保留其余衣物和饰品")
    try check(!FileManager.default.fileExists(atPath:BuiltinClothing.folder.appendingPathComponent("loafers.mesh").path),
              "不再打包下架的黑鞋")
    let legacy = try JSONEncoder().encode(Profile.original)
    try check((try JSONDecoder().decode(Profile.self,from:legacy)).outfit == nil,"旧设置没有搭配也能读取")

    view.show(nil,profile:.original)
    let character = view.player.character
    let other = PetView(character:Character(sharing:character))
    other.show(nil,profile:.original)
    func body(_ v: PetView) -> SCNMaterial? {
        v.player.character.root.childNode(withName:"character",recursively:false)?.geometry?.materials.first
    }
    func usesOriginal(_ v: PetView) -> Bool {
        cgImage(body(v)?.diffuse.contents).flatMap(OutfitPainter.bundledFile)?.lastPathComponent == "school.jpg"
    }
    try check(usesOriginal(view),"默认服装使用原贴图")
    try check(Set(["Head","LeftHand","RightFoot"]).isSubset(of:view.accessoryBones),"内置角色可挂头、手、脚")

    view.dress(outfit,items:items)
    let head = character.bones.first { $0.name == "mixamorig:Head" }!
    let holders = head.childNodes.filter { $0.name == "accessory" }
    try check(holders.count == 1,"饰品挂到头部骨骼")
    let m = holders[0].simdWorldTransform
    try check(abs(simd_length(SIMD3(m.columns.0.x,m.columns.0.y,m.columns.0.z))-1) < 0.01,"饰品大小按角色米制换算")
    let deadline = Date().addingTimeInterval(30)
    while cgImage(body(view)?.normal.contents) == nil && Date() < deadline { RunLoop.main.run(until:Date().addingTimeInterval(0.05)) }
    guard let material = body(view), let diffuse = cgImage(material.diffuse.contents),
          let normal = cgImage(material.normal.contents), let shine = cgImage(material.specular.contents) else {
        throw PetError("验证失败 · 后台绘制完成后换上服装贴图")
    }
    let W = OutfitPainter.bundledImage(character.textureURL!)!.width
    func px(_ n: Int) -> Int { n*W/4096 }
    try check(W == OutfitPainter.desktopWidth && diffuse.width == W && normal.width == W && shine.width == W,"桌面换装贴图按 2K 绘制")
    try check(usesOriginal(other),"预览换装不影响另一个视图")
    let base = rgba(OutfitPainter.bundledImage(character.textureURL!)!), painted = rgba(diffuse)
    // The red square sits at rows 32...96 from the top; the mask covers the lower half.
    let square = (64*W/256*W+64*W/256)*4
    try check(painted[square] > 240 && painted[square+1] < 15 && painted[square+2] < 15,"贴图层画到 UV 对应位置")
    var recoloured = 0, outside = 0
    for row in stride(from:px(2100),to:W,by:97) { for col in stride(from:0,to:W,by:89) {
        let i = (row*W+col)*4
        let r = Int(base[i]), g = Int(base[i+1]), b = Int(base[i+2])
        guard max(r,g,b)-min(r,g,b) > 40 || r+g+b > 300 else { continue }
        if painted[i+2] > painted[i] { recoloured += 1 }
    } }
    for row in stride(from:px(200),to:px(1900),by:97) { for col in stride(from:px(300),to:W,by:89) {
        // Skip the overlay square at rows and columns 512...1536.
        if (px(480)...px(1570)).contains(row) && (px(480)...px(1570)).contains(col) { continue }
        let i = (row*W+col)*4
        if painted[i] != base[i] || painted[i+2] != base[i+2] { outside += 1 }
    } }
    try check(recoloured > 20,"遮罩区域改成蓝色")
    try check(outside == 0,"遮罩外的贴图不变")
    // Raw bytes: the normal map is linear data and must not go through a colour conversion.
    try check(normal.colorSpace?.name == CGColorSpace.linearSRGB && normal.bytesPerRow == normal.width*4,"法线贴图按线性数据保存")
    let n = [UInt8](normal.dataProvider!.data! as Data)
    func tilted(_ rows: StrideTo<Int>) -> Int {
        var count = 0
        for row in rows { for col in stride(from:0,to:normal.width,by:37) {
            let i = (row*normal.width+col)*4
            if abs(Int(n[i])-128) > 6 || abs(Int(n[i+1])-128) > 6 { count += 1 }
        } }
        return count
    }
    let halfH = normal.height / 2
    try check(tilted(stride(from:halfH+76,to:normal.height,by:41)) > 100 && tilted(stride(from:0,to:halfH-48,by:41)) == 0,"面料法线只出现在遮罩区域")

    let template = view.uvTemplate(part:nil)
    let atlas = OutfitPainter.image(character.textureURL!)
    try check(atlas?.width == 4096 && template?.width == atlas?.width && template?.height == atlas?.height,"导出与原贴图同尺寸的 UV 模板")

    view.dress(Outfit(),items:items)
    try check(head.childNodes.allSatisfy { $0.name != "accessory" },"取消饰品后从骨骼移除")
    let restoreDeadline = Date().addingTimeInterval(30)
    while !usesOriginal(view) && Date() < restoreDeadline { RunLoop.main.run(until:Date().addingTimeInterval(0.05)) }
    try check(usesOriginal(view) && cgImage(body(view)?.normal.contents) == nil &&
              cgImage(body(view)?.specular.contents) == nil,"脱下后恢复原贴图")
    var casual = Outfit()
    for item in BuiltinClothing.denimSet { casual.worn[item.spec.slot.rawValue] = item.id }
    try check(casual.worn["shoes"] == BuiltinClothing.maryJanes,"一键套装默认搭配厚底玛丽珍鞋")
    view.preview = true
    view.dress(casual,items:items)
    let fitted = Date().addingTimeInterval(45)
    while !view.outfitSettled && Date()<fitted { RunLoop.main.run(until:Date().addingTimeInterval(0.02)) }
    let outfitNodes = character.root.childNodes.filter { $0.name == "garment" }
    guard let activeBody = character.bodyNode, let rig = view.springs else { throw PetError("缺少换装后的人物") }
    try check(view.outfitSettled && (view.modular != nil || outfitNodes.count == 4) && activeBody.geometry?.elements.count == 1,
              "独立圆领 T 恤、九分牛仔裤和玛丽珍鞋全部穿上，裙衬分离")
    let finishes = Set(outfitNodes.flatMap { $0.geometry?.materials.compactMap(\.name) ?? [] })
    try check(["patent","rubber","silver","stitch","thread","midriff","ankle","button","loops","armhole"].allSatisfy(finishes.contains),
              "短 T、腰部和厚底鞋的细节材质齐全")
    try checkSleeves(view, at: 1100)
    guard let shirt = outfitNodes.compactMap(\.geometry).first(where:{ $0.material(named:"cotton") != nil }),
          let shirtChart = shirt.sources(for:.texcoord).first,
          let seams = shirt.materials.firstIndex(where:{ $0.name == "armhole" }) else {
        throw PetError("白 T 缺少面料或袖窿")
    }
    let uv = MeshReader.vectors(shirtChart)
    let sleeves = MeshReader.indices(shirt.elements[seams]).map { uv[Int($0)] }
    try check(sleeves.allSatisfy { $0.y > 0.70 } && sleeves.contains { $0.x < 0.5 } && sleeves.contains { $0.x > 0.5 },
              "两只袖窿均使用独立于衣身的纹理区域")
    for finish in ["cotton","binding","thread","armhole"] {
        let image = cgImage(shirt.material(named:finish)?.diffuse.contents)
        try check((image?.width ?? 0) >= 2048 && image?.width == (image?.height ?? 0) * 2,"白 T 各裁片均加载配套的棉布纹理")
    }
    func hasWaistExtension() -> Bool {
        character.root.childNodes.contains { node in
            node.name == "garment" && node.geometry?.materials.contains { $0.name == "waistExtension" } == true
        }
    }
    try check(!hasWaistExtension(),"穿高腰裤时移除校裙专用的腰部衔接面")
    for node in outfitNodes+[activeBody] {
        guard let skin = node.skinner, let geometry = node.geometry, let points = geometry.sources(for:.vertex).first else {
            throw PetError("套装缺少蒙皮")
        }
        try check(!skin.bones.contains { GarmentFitter.isSkirtBone($0.name) },"裤装从网格和骨骼表彻底移除裙摆")
        let ids = MeshReader.integers(skin.boneIndices)
        try check(ids.count == points.vectorCount && ids.allSatisfy { Int($0.max()) < skin.bones.count },"重排蒙皮索引有效")
        if node === activeBody {
            let retained = Set(MeshReader.indices(geometry.elements[0]))
            try check(retained.count == points.vectorCount && points.vectorCount < character.bodySource!.sources(for:.vertex)[0].vectorCount,
                      "裙摆和腿部顶点已从身体网格剥离")
        }
    }
    try check(!rig.names.contains { GarmentFitter.isSkirtBone($0) } && rig.names.contains("ShirtHem"),
              "裤装停用裙摆物理并保留上衣摆动")
    let skirt = character.bones.indices.filter { GarmentFitter.isSkirtBone(character.bones[$0].name) }
    try check(!skirt.isEmpty && skirt.allSatisfy { i in
        view.modular == nil ? character.bones[i].parent == nil :
            character.bones[i].parent === character.bones[character.info.bones[i].parent]
    }, "分件换装保持动作骨层级，裤装不使用裙骨")
    let clone = Character(sharing:character)
    try check(clone.bodyNode?.skinner?.bones.count == character.skinBones.count &&
              clone.bodyNode?.geometry?.elements.count == 2,"从穿着裤装的角色打开工作室仍用完整底模")
    let now = 1200.0
    view.player.resetToIdle(at:now)
    view.tick(now); view.resetView()
    func detail(_ title: String, height: Double = 0.64, centre: Float = 0.59, size: CGSize = CGSize(width:590,height:1360)) throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw PetError("缺少 Metal") }
        let renderer = SCNRenderer(device:device,options:nil)
        renderer.scene = view.scene; renderer.pointOfView = view.pointOfView
        view.cameraNode.camera?.orthographicScale = height
        view.cameraNode.simdPosition.y = centre
        let image = renderer.snapshot(atTime:0,with:size,antialiasingMode:.multisampling4X)
        guard let frame = image.cgImage(forProposedRect:nil,context:nil,hints:nil) else { throw PetError("套装样张失败") }
        try OutfitPainter.writePNG(frame,to:scratch.appendingPathComponent("牛仔套装-"+title+".png"))
    }
    view.scene?.background.contents = NSColor(srgbRed:0.85,green:0.84,blue:0.84,alpha:1)
    try detail("正面")
    try detail("腰头",height:0.092,centre:0.741,size:CGSize(width:980,height:650))
    try detail("上衣",height:0.14,centre:0.857,size:CGSize(width:820,height:690))
    view.orbit(dx:48)
    try detail("侧前")
    try detail("肩袖",height:0.165,centre:0.834,size:CGSize(width:880,height:820))
    view.orbit(dx:21)
    view.cameraNode.simdEulerAngles.x = -0.19
    try detail("鞋子",height:0.096,centre:0.634,size:CGSize(width:920,height:560))
    view.resetView()
    view.orbit(dx:CGFloat.pi/0.013)
    try detail("背面")
    try detail("后腰",height:0.11,centre:0.745,size:CGSize(width:840,height:700))
    view.resetView()
    view.orbit(dx:CGFloat.pi/0.026)
    try detail("侧面")
    try detail("鞋子侧面",height:0.078,centre:0.064,size:CGSize(width:800,height:500))
    view.scene?.background.contents = NSColor.clear
    view.resetView()
    view.player.play(.run,at:now,repeating:true)
    for n in 1...48 { view.tick(now+Double(n)/60) }
    view.orbit(dx:-48)
    try capture(view,scratch.appendingPathComponent("牛仔套装-跑步.png"))
    // Capture one complete stride from the same spring-updated scene as the desktop.
    let strideDuration = character.duration(.run), frameCount = 21
    let gifURL = scratch.appendingPathComponent("牛仔套装-跑步.gif")
    guard let gpu = MTLCreateSystemDefaultDevice(),
          let gif = CGImageDestinationCreateWithURL(gifURL as CFURL,UTType.gif.identifier as CFString,frameCount,nil) else {
        throw PetError("无法导出套装动作预览")
    }
    let renderer = SCNRenderer(device:gpu,options:nil)
    renderer.scene = view.scene; renderer.pointOfView = view.pointOfView
    CGImageDestinationSetProperties(gif,[kCGImagePropertyGIFDictionary:[kCGImagePropertyGIFLoopCount:0]] as CFDictionary)
    for frame in 0..<frameCount {
        let t = now+0.8+Double(frame)*strideDuration/Double(frameCount)
        view.tick(t)
        let still = renderer.snapshot(atTime:t,with:CGSize(width:300,height:420),antialiasingMode:.multisampling4X)
        guard let image = still.cgImage(forProposedRect:nil,context:nil,hints:nil) else { throw PetError("动作帧缺失") }
        CGImageDestinationAddImage(gif,image,[kCGImagePropertyGIFDictionary:[
            kCGImagePropertyGIFDelayTime:strideDuration/Double(frameCount)]] as CFDictionary)
    }
    try check(CGImageDestinationFinalize(gif),"导出完整跑步周期")
    view.resetView()
    func seatedDetails(_ prefix:String) throws {
        view.player.resetToIdle(at:now+4)
        view.player.play(.sit,at:now+4,repeating:true)
        let start = now+4+view.player.entryDuration
        view.scene?.background.contents = NSColor(srgbRed:0.85,green:0.84,blue:0.84,alpha:1)
        view.resetView()
        view.orbit(dx:-CGFloat.pi/0.026)
        view.cameraNode.simdPosition.z += 0.12
        view.tick(now+4+view.player.entryDuration*0.56)
        try detail(prefix+"过渡",height:0.66,centre:0.58,size:CGSize(width:650,height:920))
        view.tick(start+character.duration(.sit)*0.60)
        view.resetView()
        try detail(prefix+"正面",height:0.52,centre:0.473,size:CGSize(width:650,height:1000))
        view.orbit(dx:-CGFloat.pi/0.026)
        view.cameraNode.simdPosition.z += 0.185
        try detail(prefix+"侧面",height:0.52,centre:0.473,size:CGSize(width:920,height:1000))
        view.cameraNode.simdPosition.z = 0.173
        try detail(prefix+"大腿",height:0.135,centre:0.446,size:CGSize(width:1160,height:750))
        view.cameraNode.simdPosition.z = 0.086
        try detail(prefix+"腰腿",height:0.128,centre:0.435,size:CGSize(width:960,height:720))
        view.resetView()
        view.orbit(dx:CGFloat.pi/0.026)
        view.cameraNode.simdPosition.z += 0.086
        try detail(prefix+"另一侧",height:0.158,centre:0.451,size:CGSize(width:900,height:700))
        view.resetView()
        view.orbit(dx:-56)
        view.cameraNode.simdPosition.z += 0.16
        try detail(prefix+"侧前",height:0.52,centre:0.473,size:CGSize(width:820,height:1000))
        view.resetView()
        view.scene?.background.contents = NSColor.clear
    }
    guard let denim = character.root.childNodes.first(where:{ $0.geometry?.material(named:"denim") != nil })?.morpher else {
        throw PetError("缺少坐姿裤型")
    }
    guard let fabric = outfitNodes.flatMap({$0.geometry?.materials ?? []}).first(where: { $0.name == "denim" }),
          fabric.emission.contents != nil else { throw PetError("缺少侧坐牛仔布贴图") }
    func seatFold() -> Float { (fabric.value(forKey:"seatFold") as? NSNumber)?.floatValue ?? -1 }
    try check(denim.weight(forTargetAt:0)==0 && seatFold()==0,"站姿保留原牛仔裁片")
    func fittedPants() -> SCNNode? { character.root.childNodes.first { $0.name == "denim-fitted" } }
    guard let pants = fittedPants(), let original = outfitNodes.first(where: { $0.morpher === denim })?.geometry,
          let atlas = original.sources(for:.texcoord).first,
          let panel = original.materials.firstIndex(where: { $0.name == "denim" }) else { throw PetError("牛仔裤缺少裁片") }
    let chart = MeshReader.vectors(atlas)
    let triangles = MeshReader.indices(original.elements[panel]).map(Int.init)
    try checkLapTransition(view,pants:pants,chart:chart,vertices:Set(triangles),at:now+2)
    try seatedDetails("坐姿")
    // A sightline through the old opening in the high thigh, just under
    // the wrist. A transparent backdrop makes a missing panel measurable.
    for degrees:Float in [104,109,114] {
        let angle = degrees * .pi/180
        view.resetView()
        view.orbit(dx:-CGFloat(angle)/0.013)
        view.cameraNode.simdPosition.y = 0.415
        view.cameraNode.simdPosition.z += 0.095/sin(angle)
        view.cameraNode.camera?.orthographicScale = 0.004
        let patch = renderer.snapshot(atTime:0,with:CGSize(width:48,height:48),antialiasingMode:.none)
        guard let image = patch.cgImage(forProposedRect:nil,context:nil,hints:nil) else { throw PetError("坐姿局部渲染失败") }
        let pixels = rgba(image)
        try check(stride(from:3,to:pixels.count,by:4).allSatisfy { pixels[$0] == 255 },"侧坐时大腿与腰头之间没有透出背景")
    }
    view.resetView()
    try check(fittedPants()?.isHidden == true && outfitNodes.first(where: { $0.morpher === denim })?.isHidden == false,
              "侧坐只显示坐姿网格")
    try check(denim.weight(forTargetAt:0)>0.999 && seatFold()>0.999,"落座时同步切换裤型和侧面车线")
    try capture(view,scratch.appendingPathComponent("牛仔套装-坐姿.png"))
    view.player.resetToIdle(at:now+15)
    view.tick(now+15)
    try check(denim.weight(forTargetAt:0)==0 && seatFold()==0,"起身后恢复原裤型与贴图")
    var actionClock = now+15
    func halfway(_ action:PetAction) throws {
        try character.prepare(action)
        actionClock += 20
        view.player.resetToIdle(at:actionClock)
        view.player.play(action,at:actionClock,repeating:true)
        view.tick(actionClock+view.player.entryDuration+character.duration(action)*0.5)
        guard let dynamic = fittedPants(), let source = outfitNodes.first(where: { $0.morpher === denim }) else {
            throw PetError("牛仔裤缺少动作网格")
        }
        try check(source.isHidden != dynamic.isHidden,"只显示一个裤装网格")
        if !dynamic.isHidden {
            guard let points = dynamic.geometry?.sources(for:.vertex).first else {throw PetError("动作裤型没有顶点")}
            let v = MeshReader.vectors(points)
            try check(v.count == source.geometry?.sources(for:.vertex).first?.vectorCount &&
                      v.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite },
                      "动作裤型顶点有效且与原网格一一对应")
        }
    }
    for action: PetAction in [.jump,.kick,.peace] {
        try halfway(action)
        try capture(view,scratch.appendingPathComponent("牛仔套装-"+action.rawValue+".png"))
    }
    if let squat = PetAction(rawValue:"Air_Squat") {
        try halfway(squat)
        try check(fittedPants()?.isHidden == false,"深蹲时启用屈膝和髋部修正")
        guard let mesh = pants.geometry else { throw PetError("深蹲裤型缺失") }
        guard let hips = character.skinBones.firstIndex(where:{ $0.name == "mixamorig:Hips" }),
              let inverse = character.schoolSkin?.boneInverseBindTransforms?[hips] else { throw PetError("骨盆缺失") }
        let pelvis = character.root.simdWorldTransform.inverse*character.skinBones[hips].simdWorldTransform
            * simd_float4x4(inverse.scnMatrix4Value)
        try checkSquat(mesh,standing:original,chart:chart,triangles:triangles,pelvis:pelvis)
        for side in ["Left","Right"] {
            func joint(_ part:String) throws -> SIMD3<Float> {
                let name="mixamorig:"+side+part
                guard let bone=character.bones.first(where:{$0.name==name}) else { throw PetError(name) }
                return bone.simdConvertPosition(.zero,to:character.root)
            }
            let knee=try joint("Leg"), foot=try joint("Foot"), toe=try joint("ToeBase")
            try check(abs(knee.x-foot.x)<0.025 && abs(foot.x)<0.080 && abs(toe.y)<0.009,
                      "深蹲时膝盖对齐脚掌，鞋尖不翘起")
        }
        view.orbit(dx:68)
        try capture(view,scratch.appendingPathComponent("牛仔套装-深蹲.png"))
        view.resetView()
        view.orbit(dx:-CGFloat.pi/0.026)
        view.cameraNode.simdPosition.z += 0.118
        try detail("深蹲侧面",height:0.18,centre:character.bones[0].simdPosition.y+0.032,size:CGSize(width:920,height:600))
        view.resetView()
        view.orbit(dx:-CGFloat.pi/0.013)
        try detail("深蹲背面",height:0.19,centre:character.bones[0].simdPosition.y,size:CGSize(width:920,height:640))
        view.resetView()
    }
    actionClock += 20
    try checkRiseFollow(view,pants:pants,chart:chart,vertices:Set(triangles),at:actionClock)
    view.player.resetToIdle(at:actionClock+20)
    view.tick(actionClock+20)
    for item in BuiltinClothing.items {
        var single = Outfit()
        single.worn[item.spec.slot.rawValue] = item.id
        view.dress(single,items:items)
        let until = Date().addingTimeInterval(10)
        while !view.outfitSettled && Date()<until { RunLoop.main.run(until:Date().addingTimeInterval(0.02)) }
        let pants = BuiltinClothing.isTrousers(item.id)
        try check(view.outfitSettled && Set(view.garmentStatus.keys) == [item.id] &&
                  view.springs?.names.contains("SkirtFollow_Hips") == !pants &&
                  (view.modular.map { $0.parts.contains { $0.piece.layer == .bottom && $0.piece.source == "school" } == !pants }
                   ?? (character.bodyNode?.geometry?.elements.count == (pants ? 1 : 2))),
                  "单穿时保留原裙、内衬和弹簧，裤装移除裙摆 "+item.id)
        try check(hasWaistExtension() == BuiltinClothing.isTee(item.id),"白 T 搭原版短裙时保留腰部衔接面")
        try check((fittedPants() != nil) == pants,"仅牛仔裤和卫裤启用动态裤型")
        if item.id == BuiltinClothing.jeans {
            try detail("校服混搭腰头",height:0.113,centre:0.738,size:CGSize(width:940,height:640))
            view.resetView()
        }
        let title = item.spec.slot.rawValue
        try capture(view,scratch.appendingPathComponent("牛仔套装-"+title+"-"+item.id+".png"))
    }
    try checkBuiltinCombinations(view,items:items,at:actionClock+45)
    view.dress(nil,items:items)
    let restored = Date().addingTimeInterval(15)
    while !view.outfitSettled && Date()<restored { RunLoop.main.run(until:Date().addingTimeInterval(0.02)) }
    try check(skirt.allSatisfy { character.bones[$0].parent === character.bones[character.info.bones[$0].parent] },
              "换回校服后恢复每支裙骨的父节点")
    try check(view.outfitSettled && fittedPants() == nil && view.garmentStatus.isEmpty &&
              (view.modular.map { $0.parts.contains { $0.piece.layer == .bottom && $0.node.geometry?.elements.count == 2 } }
               ?? (character.bodyNode?.skinner === character.schoolSkin && character.bodyNode?.geometry?.elements.count == 2)),
              "脱下牛仔套装还原校服和内衬")
    try seatedDetails("校服坐姿")
    try checkSchoolSeat(view,at:now+4+view.player.entryDuration)
    var uniformMix = Outfit()
    uniformMix.worn["top"] = BuiltinClothing.tee
    for outfit in [uniformMix, Outfit()] {
        view.dress(outfit,items:items)
        let deadline = Date().addingTimeInterval(12)
        while !view.outfitSettled && Date()<deadline { RunLoop.main.run(until:Date().addingTimeInterval(0.01)) }
        let seated = character.bodyNode?.morpher?.targets.first?.name == "SchoolSideSit"
        try check(view.outfitSettled && seated == (view.modular != nil || outfit.worn.isEmpty), "坐着换上衣保持校裙承重修形")
    }
    guard let squat = PetAction(rawValue:"Air_Squat") else { throw PetError("深蹲动作缺失") }
    try character.prepare(squat)
    let transition = now+5+view.player.entryDuration+2*character.duration(.sit)
    view.player.play(squat,at:transition,repeating:true)
    view.tick(transition+view.player.entryDuration+character.duration(squat)*0.43)
    try checkSquatWaist(character,tee:false)
    try check(character.bodyNode?.morpher?.targets.first?.name != "SchoolSideSit","打断侧坐后恢复深蹲修形")
    try checkSchoolRun(view,at:transition+60)
    try checkInitialStudioOutfit(character,library:library)
    try files.removeItem(at:library.wardrobeFolder(profile))
    try? files.removeItem(at:source)
}

/// Check the same clip and frame after changing one garment at a time.
/// Shared joint corrections must survive changing tops, skirt or shoes.
func checkBuiltinCombinations(_ view:PetView,items:[WardrobeItem],at start:Double,snapshots:URL?=nil,framePair:Int?=nil,skirtOnly:Bool=false) throws {
    let character=view.player.character
    let names=["LeftLeg","LeftFoot","LeftToeBase","RightLeg","RightFoot","RightToeBase"]
    let joints=names.compactMap { name in character.bones.first(where:{$0.name=="mixamorig:"+name}) }
    try check(joints.count==6,"两侧膝、踝、前掌骨骼齐全")
    var reference=[String:[SIMD3<Float>]]()
    var now=start, samples=0, outfits=0
    let shoes:[String?]=[nil,BuiltinClothing.maryJanes]
    let legwearChoices:[String?]=[nil,BuiltinClothing.socks,BuiltinClothing.bareLegs]
    let tops: [(String?,String)] = [(BuiltinClothing.loungeTee,"Ivory"),(nil,"Vest"),(BuiltinClothing.tee,"T")]
    let bottoms: [(String?,String)] = [(BuiltinClothing.joggers,"Joggers"),(nil,"Skirt"),(BuiltinClothing.jeans,"Jeans")]
    for (bottom,bottomName) in bottoms where !skirtOnly || bottom == nil {
        for (top,topName) in tops {
            let pants = bottom != nil, tee = top != nil
            for (li,legwear) in legwearChoices.enumerated() {
                for (si,shoe) in shoes.enumerated() {
                    if let framePair, li*shoes.count+si != framePair { continue }
                    outfits+=1
                    var worn=Outfit()
                    worn.worn["top"]=top
                    worn.worn["bottom"]=bottom
                    worn.worn["legwear"]=legwear
                    worn.worn["shoes"]=shoe
                    view.dress(worn,items:items)
                    let timeout=Date().addingTimeInterval(12)
                    while !view.outfitSettled && Date()<timeout { RunLoop.main.run(until:Date().addingTimeInterval(0.01)) }
                    let expectedItems = Set(worn.worn.values)
                    try check(view.outfitSettled && expectedItems == Set(view.garmentStatus.keys),
                              "内置服装自由搭配全部生效")
                    if ProcessInfo.processInfo.environment["OTOHA_LEGACY_OUTFIT"] == "1" {
                        let liveSkirt=character.bodyNode?.skinner?.bones.contains { GarmentFitter.isSkirtBone($0.name) } ?? false
                        try check(liveSkirt != pants,"裙摆只跟随当前下装")
                    } else {
                        try checkPanels(view,pants:pants,tee:tee,wearingSocks:legwear == BuiltinClothing.socks || (!pants && legwear == nil))
                        try checkBuiltinFabrics(view)
                    }
                    let body=character.bodyNode
                    try check(body?.geometry?.materials.contains { $0.name=="vestRib" } != true,
                              "校服混搭保留原针织裁片，不附加额外罗纹筒")
                    let wearingSocks = (legwear == BuiltinClothing.socks) || (!pants && legwear != BuiltinClothing.bareLegs)
                    if shoe != nil {
                        let socks = character.root.childNodes.filter { $0.name == "garment" }.compactMap { node -> [SIMD4<Float>]? in
                            guard let g=node.geometry, let i=g.materials.firstIndex(where:{ $0.name=="sock" || $0.name=="sockRib" }),
                                  let vertices=g.sources(for:.vertex).first else { return nil }
                            let v=MeshReader.vectors(vertices)
                            return MeshReader.indices(g.elements[i]).map { v[Int($0)] }
                        }
                        try check(socks.count == (wearingSocks ? 1:0),"按袜子与下装选项切换脚背的白袜和裸踝")
                        if let sock=socks.first {
                            // The shoe mask cuts the original leg at 76 mm.
                            // Each cuff must start inside the shoe and end inside the sock.
                            for left in [true,false] {
                                let heights=sock.filter { ($0.x>0)==left }.map(\.y)
                                try check((heights.min() ?? 1)<0.050 && (heights.max() ?? 0)>0.095,
                                          "两侧脚背均连接鞋内与袜口")
                            }
                        }
                    }
                    let nodes = character.root.childNodes.filter { $0.name == "garment" }
                    let finishes = Set(nodes.flatMap { $0.geometry?.materials.compactMap(\.name) ?? [] })
                    try check(finishes.contains("ivory") == (top == BuiltinClothing.loungeTee) &&
                              finishes.contains("fleece") == (bottom == BuiltinClothing.joggers) &&
                              finishes.contains("drawcord") == (bottom == BuiltinClothing.joggers),
                              "睡衣上下装独立切换，卫裤抽绳露在腰头外")
                    if top == BuiltinClothing.loungeTee && shoe == nil && legwear == nil {
                        try checkLoungeHem(nodes, bottom:bottom)
                    }
                    if !tee, let bottom, legwear == nil && shoe == nil {
                        try checkVestWaist(view.modular?.parts.first { $0.piece.layer == .top }?.node ?? body, nodes, joggers:bottom == BuiltinClothing.joggers)
                    }
                    if pants {
                        try check(character.root.childNodes.contains { $0.name=="denim-fitted" } &&
                                  nodes.contains { $0.morpher?.targets.count == 1 },"裤装具有坐姿和运动修形")
                    }
                    if !pants && view.modular == nil {
                        try checkSchoolSurface(character,tee:tee)
                    }
                    if let framePair {
                        let label = "袜鞋组 \(framePair) " + topName+bottomName
                        let frames=try playOutfitFrames(view,label:label,pants:pants,now:&now)
                        samples+=frames
                        print("\(label) 通过 \(PetAction.allCases.count) 个动作，\(frames) 帧")
                        fflush(stdout)
                        continue
                    }
                    if let snapshots, legwear == nil, shoe == nil {
                        let label = topName+bottomName
                        try checkOutfitViews(view,label:label,folder:snapshots,now:&now)
                    }
                    for action in PetAction.allCases {
                        try autoreleasepool {
                            try character.prepare(action)
                            now+=60
                            view.player.resetToIdle(at:now)
                            view.player.play(action,at:now,repeating:true)
                            let phase=action.rawValue=="Air_Squat" ? 0.43:0.5
                            view.tick(now+view.player.entryDuration+character.duration(action)*phase)
                            let seated = body?.morpher?.targets.first?.name == "SchoolSideSit"
                            let skirtMotion = view.modular != nil ? !pants : expectedItems.isEmpty
                            try check(seated == (action == .sit && skirtMotion),"校裙坐姿修形 "+action.rawValue)
                            try check((view.modular?.running ?? character.schoolRunActive) == (action == .run && skirtMotion),
                                      "跑步裙褶支撑 "+action.rawValue)
                            let p=joints.map { $0.simdConvertPosition(.zero,to:character.root) }
                            try check(p.allSatisfy {simd_length_squared($0).isFinite},"混搭关节数据有效")
                            // The short tee ends above the waistband. Its morpher shapes the sleeves instead.
                            if pants, top != BuiltinClothing.tee, let rib=view.modular?.parts.first(where: { $0.piece.layer == .top })?.node.morpher ?? body?.morpher {
                                try check(rib.targets.count==2 && rib.weight(forTargetAt:0)+rib.weight(forTargetAt:1)<=1.0001,
                                          "抬腿与坐姿的下摆收拢不会叠加过量")
                                if action == .sit {
                                    try check(rib.weight(forTargetAt:1)>0.999,"交腿时衣摆随抬起的膝盖收起")
                                }
                            }
                            let refKey = action == .sit ? (pants ? "sit-jeans" : "sit-skirt") : action.rawValue
                            if let expected=reference[refKey] {
                                try check(zip(p,expected).allSatisfy {simd_distance($0,$1)<0.0001},
                                          "切换衣物后下肢姿态保持一致 "+action.rawValue)
                            } else {reference[refKey]=p}
                            if action.rawValue=="Air_Squat" {
                                if !pants { try checkSquatWaist(character,tee:tee) }
                                for i in [0,3] {
                                    let shin=p[i]-p[i+1]
                                    try check(shin.y>0 && abs(atan2(shin.z,shin.y))<0.65 && abs(p[i+2].y)<0.009,
                                              "每种搭配的最大屈膝时刻都保持前掌着地，脚踝不过度前折")
                                }
                            }
                            samples+=1
                        }
                    }
                }
            }
        }
    }
    view.player.resetToIdle(at:now+60)
    try check(outfits == (skirtOnly ? 3 : 9) * (framePair == nil ? 6 : 1) && samples >= outfits*PetAction.allCases.count,"未覆盖全部组合")
    print("混搭回归通过，\(outfits) 种上衣、下装、袜子和鞋的组合，合计 \(samples) 个动作姿势")
}

/// The sleeve of the short tee hangs against the arm at rest, opens as the arm goes up
/// and returns to the same shape. Both cuffs must keep clear of the arm inside them.
private func checkSleeves(_ view: PetView, at start: Double) throws {
    guard let wardrobe = view.modular,
          let tee = wardrobe.parts.first(where: { $0.piece.layer == .top && $0.piece.source == BuiltinClothing.tee }),
          let key = tee.node.morpher, !key.targets.isEmpty else { throw PetError("白 T 袖子未接入手臂姿态") }
    let c = view.player.character, m = tee.piece.fit
    guard let inverse = c.schoolSkin?.boneInverseBindTransforms?.map({ simd_float4x4($0.scnMatrix4Value) }) else { throw PetError("缺少绑定骨架") }
    let moves = key.targets.map { MeshReader.vectors($0.sources(for:.vertex)[0]) }
    let cuffs = m.positions.indices.filter { m.uvs[$0].y > 0.985 && m.uvs[$0].y < 0.9975 }
    try check(cuffs.count > 60,"白 T 缺少袖口采样点")
    func gaps() throws -> [Float] {
        let root = c.root.simdWorldTransform.inverse
        let palette = zip(c.skinBones,inverse).map { root*$0.simdWorldTransform*$1 }
        let w = moves.indices.map { Float(key.weight(forTargetAt:$0)) }
        func joint(_ n: String) throws -> SIMD3<Float> {
            guard let b = c.skinBones.first(where: { $0.name == "mixamorig:"+n }) else { throw PetError(n) }
            return b.simdConvertPosition(.zero,to:c.root)
        }
        let arms = [(try joint("LeftArm"),try joint("LeftForeArm")),(try joint("RightArm"),try joint("RightForeArm"))]
        return cuffs.map { i in
            var p = SIMD4(m.positions[i],1)
            for k in moves.indices where w[k] != 0 { p += SIMD4(moves[k][i].x,moves[k][i].y,moves[k][i].z,0)*w[k] }
            var q = SIMD4<Float>.zero
            for k in 0..<4 { q += palette[Int(m.joints[i][k])]*p*m.weights[i][k] }
            let (a,b) = arms[m.positions[i].x > 0 ? 0:1], v = b-a, x = SIMD3(q.x,q.y,q.z)-a
            return simd_length(x-v*(simd_dot(x,v)/simd_length_squared(v)))
        }
    }
    view.player.resetToIdle(at:start); view.tick(start)
    let hanging = try gaps()
    try check(hanging.min()! > 0.0165 && hanging.max()! < 0.043,"垂手时袖口贴着手臂 \(hanging.min()!) \(hanging.max()!)")
    var widest: Float = 0
    for (name, phase) in [("Waving",0.5),("Air_Squat",0.43),("Jazz_Dancing",0.26),("Run",0.22)] {
        guard let action = PetAction(rawValue:name) else { continue }
        try c.prepare(action)
        view.player.resetToIdle(at:start+10); view.player.play(action,at:start+10,repeating:true)
        view.tick(start+10+view.player.entryDuration+c.duration(action)*phase)
        let raised = try gaps()
        widest = max(widest,raised.max()!)
        try check(raised.min()! > 0.012 && raised.max()! < 0.060,"\(name) 袖口陷入手臂或撑得过开 \(raised.min()!) \(raised.max()!)")
    }
    try check(widest > hanging.max()!-0.004,"抬手时袖口没有打开")
    view.player.resetToIdle(at:start+40); view.tick(start+40)
    let again = try gaps()
    try check(zip(hanging,again).allSatisfy { abs($0-$1) < 0.004 },"放下手臂后袖子没有回到原来的形状")
}

/// Check the facing panels while the shin is still crossing the other knee.
/// At rest the baked fold takes over and no longer follows the bisector.
private func checkLapTransition(_ view: PetView, pants: SCNNode, chart: [SIMD4<Float>],
                                vertices: Set<Int>, at time: Double) throws {
    let character = view.player.character
    let shin = vertices.filter { chart[$0].x > 0.5 && (254...490).contains(750-635*chart[$0].y) }
    func joint(_ name: String) throws -> SIMD3<Float> {
        guard let bone = character.bones.first(where: { $0.name == "mixamorig:"+name }) else { throw PetError(name) }
        return bone.simdConvertPosition(.zero,to:character.root)
    }
    func distance(_ p: SIMD3<Float>, _ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float {
        let d = b-a
        return simd_distance(p,a+d*min(1,max(0,simd_dot(p-a,d)/simd_length_squared(d))))
    }
    view.player.resetToIdle(at:time)
    view.player.play(.sit,at:time,repeating:true)
    for step in 10...14 {
        view.tick(time+view.player.entryDuration*Double(step)/18)
        guard let source = pants.geometry?.sources(for:.vertex).first, !pants.isHidden, !shin.isEmpty else {
            throw PetError("落座过程中缺少裤腿网格")
        }
        let points = MeshReader.vectors(source)
        let a = try joint("LeftUpLeg"), b = try joint("LeftLeg"), c = try joint("LeftFoot")
        let d = try joint("RightUpLeg"), e = try joint("RightLeg"), f = try joint("RightFoot")
        try check(shin.allSatisfy { i in
            let p = SIMD3(points[i].x,points[i].y,points[i].z)
            return min(distance(p,a,b),distance(p,b,c)) < min(distance(p,d,e),distance(p,e,f))
        },"交叠时左裤腿留在接触面的本侧")
        let tip = try joint("LeftHandMiddle4"), wrist = try joint("RightHand")
        try check(tip.y > wrist.y+0.025,"左手先越过膝盖和右手再放下")
    }
}

// Track both halves of the sewn rise against the back panels throughout a
// wide-stance dance. Averaging the two panels cancels most of the yaw.
private func checkRiseFollow(_ view: PetView, pants: SCNNode, chart: [SIMD4<Float>],
                             vertices: Set<Int>, at time: Double) throws {
    guard let action = PetAction(rawValue:"Dancing_Twerk") else { return }
    func pair(row: Float, column: Float) throws -> (Int,Int) {
        let ids = vertices.filter { i in
            let x = (chart[i].x*1024).truncatingRemainder(dividingBy:512)
            return abs(750-635*chart[i].y-row)<0.01 && abs((x-0.5)*64/511-column)<0.01
        }
        guard ids.count == 2, let a = ids.min(), let b = ids.max() else { throw PetError("裤装裁片采样点缺失") }
        return (a,b)
    }
    let seam = try pair(row:615,column:48), back = try pair(row:655,column:27)
    try view.player.character.prepare(action)
    view.player.resetToIdle(at:time)
    view.player.play(action,at:time,repeating:true)
    let duration = view.player.character.duration(action)
    let character = view.player.character
    guard let hips = character.skinBones.firstIndex(where:{ $0.name == "mixamorig:Hips" }),
          let inverse = character.schoolSkin?.boneInverseBindTransforms?[hips] else { throw PetError("骨盆缺失") }
    var depth = [Float](), gap = [Float]()
    for step in 1..<64 {
        view.tick(time+view.player.entryDuration+duration*Double(step)/64)
        guard !pants.isHidden, let source = pants.geometry?.sources(for:.vertex).first else {
            throw PetError("舞蹈中缺少动作裤型")
        }
        let p = MeshReader.vectors(source)
        try check(p[seam.0] == p[seam.1],"裤装中缝在摆动时保持闭合")
        let z = (p[back.0].z+p[back.1].z)*0.5
        depth.append(z)
        // The two points lie at different heights. Compare them in the frame of the pelvis,
        // or its pitch alone counts as a gap.
        let upright = (character.root.simdWorldTransform.inverse*character.skinBones[hips].simdWorldTransform
            * simd_float4x4(inverse.scnMatrix4Value)).inverse
        func inside(_ i: Int) -> Float { (upright*SIMD4(p[i].x,p[i].y,p[i].z,1)).z }
        gap.append(inside(seam.0)-(inside(back.0)+inside(back.1))*0.5)
    }
    let travel = depth.max()! - depth.min()!
    try check(travel > 0.05 && gap.max()! - gap.min()! < 0.4*travel,"裤装中缝随后片前后移动")
}

private func checkSquat(_ mesh: SCNGeometry, standing: SCNGeometry, chart: [SIMD4<Float>], triangles: [Int],
                        pelvis: simd_float4x4) throws {
    let p = MeshReader.vectors(mesh.sources(for:.vertex)[0])
    let rest = MeshReader.vectors(standing.sources(for:.vertex)[0])
    let upright = pelvis.inverse
    let uv = MeshReader.vectors(mesh.sources(for:.texcoord)[0])
    // The rise changes chart direction twice. Even welded vertices can
    // pull the topstitching apart if either panel slides past this edge.
    let rise = Set(triangles).filter { i in
        let col = ((chart[i].x*1024).truncatingRemainder(dividingBy:512)-0.5)*64/511
        let h = 750-635*chart[i].y
        return (abs(h-615)<0.01 && col>=31.99) || (h>=614.99 && (abs(col)<0.01 || abs(col-32)<0.01))
    }
    try check(rise.count>64 && rise.allSatisfy { abs(uv[$0].y-chart[$0].y)<1e-6 },
              "深蹲时牛仔裤前后中缝和裆底的走线保持相接")
    let rear = Set(triangles).filter { i in
        let col = (chart[i].x*1024).truncatingRemainder(dividingBy:512)
        return (175...257).contains(col) && (600...720).contains(750-635*chart[i].y)
    }
    for left in [false,true] {
        // Measure the turning angle along each rear strip. A sharp turn
        // below the pockets was visible even when thickness tests passed.
        for column in 22...30 {
            let strip = Set(triangles).filter { i in
                let x = chart[i].x*1024-(left ? 512:0)-0.5
                return abs(x*64/511-Float(column)) < 0.01 && (591...707).contains(750-635*chart[i].y)
            }.sorted { chart[$0].y < chart[$1].y }
            try check(strip.count >= 12,"后片缺少连续布纹")
            let tangents = zip(strip,strip.dropFirst()).map { simd_normalize(p[$1]-p[$0]) }
            try check(zip(tangents,tangents.dropFirst()).allSatisfy { simd_dot($0,$1) > cos(Float.pi/6) },
                      "深蹲后片在后袋下方出现折角")
        }
        let panel = rear.filter { (chart[$0].x>0.5) == left }
        // Compare with the standing cut in the frame of the pelvis. A collapsed seat loses
        // depth and one propped up from inside gains it.
        let level = panel.filter { (634...713).contains(750-635*chart[$0].y) }
        let depth = level.map { -(upright*SIMD4(p[$0].x,p[$0].y,p[$0].z,1)).z }.max() ?? 0
        let before = level.map { -rest[$0].z }.max() ?? 0
        try check(abs(depth-before) < 0.004,"深蹲时后片厚度与站姿一致，后袋下方没有塌陷，也不额外鼓出")
        // The pocket is sewn on. Its length along the cloth stays, however far the seat turns.
        for column in [22,25,28] {
            let strip = Set(triangles).filter { i in
                let x = chart[i].x*1024-(left ? 512:0)-0.5
                return abs(x*64/511-Float(column)) < 0.01 && (474...722).contains(750-635*chart[i].y)
            }.sorted { chart[$0].y < chart[$1].y }
            func length(_ points: [SIMD4<Float>], _ map: [SIMD4<Float>]) -> Float {
                var total: Float = 0
                for (a,b) in zip(strip,strip.dropFirst()) {
                    let top = 750-635*map[a].y, low = 750-635*map[b].y
                    let share = max(0,min(top,682)-max(low,620))/max(top-low,0.001)
                    total += simd_distance(points[a],points[b])*share
                }
                return total
            }
            let ratio = length(p,uv)/length(rest,chart)
            try check(ratio > 0.8 && ratio < 1.25,"深蹲时后袋保持原来的长度")
        }
        // Follow a warp over the kneecap and a second one down the side
        // seam. The old knee pulled a single 9 mm interval out to 22 mm.
        for column in [0,16] {
            let strip=Set(triangles).filter { i in
                let x=chart[i].x*1024-(left ? 512:0)-0.5
                let y=750-635*chart[i].y
                return abs(x*64/511-Float(column))<0.01 && (294...494).contains(y)
            }.sorted { chart[$0].y<chart[$1].y }
            try check(strip.count>=20,"膝盖前片和侧缝保留足够的采样点")
            for (a,b) in zip(strip,strip.dropFirst()) {
                let spacing=(chart[b].y-chart[a].y)*0.635
                let run=simd_distance(p[b],p[a])
                try check(run>0.30*spacing && run<1.90*spacing,"膝前水洗纹与侧面车线不会挤在一起或突然拉长")
            }
        }
    }
    func area(_ points: [SIMD4<Float>], _ i: Int) -> Float {
        let a = points[triangles[i]], b = points[triangles[i+1]]-a, c = points[triangles[i+2]]-a
        return b.x*c.y-b.y*c.x
    }
    try check(stride(from:0,to:triangles.count,by:3).allSatisfy { area(uv,$0)*area(chart,$0)>0 },
              "深蹲时车线与布纹不翻转")
}

/// The source uniform must never be the first frame of a saved custom look.
func checkInitialStudioOutfit(_ character:Character,library:Library) throws {
    let original=library.profile("original"), active=library.active
    defer {library.save(original);library.select(active)}
    var saved=original, outfit=Outfit()
    for item in BuiltinClothing.denimSet {outfit.worn[item.spec.slot.rawValue]=item.id}
    saved.outfit=outfit
    library.save(saved)
    library.select(saved.id)
    let studio=Studio(library:library,character:character,tab:0)
    func awaitOutfit(_ ids:Set<String>) throws {
        let deadline=Date().addingTimeInterval(15)
        while studio.presentedPreview?.outfitSettled != true && Date()<deadline {
            RunLoop.main.run(until:Date().addingTimeInterval(0.01))
        }
        guard let visible=studio.presentedPreview else {throw PetError("首次展示角色超时")}
        let nodes=visible.player.character.root.childNodes.filter { $0.name=="garment" }
        let ready = visible.modular.map { instance in
            let parts = instance.parts.filter { $0.node !== visible.player.character.bodyNode }
            return Set(parts.map { $0.piece.source }).isSuperset(of:ids) && parts.count == nodes.count &&
                   parts.allSatisfy { $0.node.parent === visible.player.character.root }
        } ?? (nodes.count == ids.count)
        try check(visible === studio.preview && visible.outfitSettled &&
                  Set(visible.garmentStatus.keys)==ids && ready,
                  "角色首次出现时已穿好当前搭配")
    }
    try check(studio.presentedPreview == nil || studio.presentedPreview?.outfitSettled == true,"初次打开只展示已就绪的搭配")
    try awaitOutfit(Set(outfit.worn.values))
    studio.wear(nil,in:.bottom)
    try check(studio.presentedPreview != nil,"切换一件衣物时保留上一套完整画面")
    studio.choose(.original)
    studio.choose(saved)
    studio.wear(nil,in:.shoes)
    // A cached outfit can appear immediately. While the shoe edit is pending
    // the preview must still show the complete saved look, never the uniform.
    if let visible = studio.presentedPreview {
        let expected = visible.outfitSettled ? [BuiltinClothing.tee,BuiltinClothing.jeans] : Array(outfit.worn.values)
        try check(Set(visible.garmentStatus.keys) == Set(expected),"快速切换角色时不展示过期的换装结果")
    }
    try awaitOutfit([BuiltinClothing.tee,BuiltinClothing.jeans])
    studio.choose(.original)
    try awaitOutfit([])
}

/// The vest goes behind the fastening only. Check the side and back
/// overlap independently at rest, in a squat and when sitting down.
private func checkVestWaist(_ body: SCNNode?, _ garments: [SCNNode], joggers: Bool) throws {
    let fabric = joggers ? "fleece" : "denim"
    guard let node = garments.first(where: { $0.geometry?.material(named:fabric) != nil }),
          let pants = node.geometry, let panel = pants.materials.firstIndex(where: { $0.name == fabric }),
          let pantsSource = pants.sources(for:.vertex).first,
          let seatSource = node.morpher?.targets.first?.sources(for:.vertex).first,
          let knit = body?.geometry?.sources(for:.vertex).first,
          let shapes = body?.morpher?.targets, shapes.count == 2,
          let bent = shapes[0].sources(for:.vertex).first,
          let seated = shapes[1].sources(for:.vertex).first else { throw PetError("校服混搭缺少腰部裁片或姿势") }
    let details = joggers ? ["cordEye","drawcord","tip"] : ["button","buttonEdge","loops"]
    try check(details.allSatisfy { pants.material(named:$0) != nil },"校服塞腰后露出扣件或抽绳")
    let cloth = Set(MeshReader.indices(pants.elements[panel])).map(Int.init)
    for (top, bottom) in [(knit,pantsSource),(bent,pantsSource),(seated,seatSource)] {
        let v = MeshReader.vectors(bottom)
        let belt = cloth.map { v[$0] }.filter { $0.y > 0.730 }
        let hem = MeshReader.vectors(top).filter { $0.y > 0.640 && $0.y < 0.820 && abs($0.x) < 0.120 }
        try check(hem.allSatisfy { $0.z >= -0.024 || $0.y > 0.680 }, "校服后摆下方无校裙残片 " + fabric)
        for axis in [0,2] {
            for sign: Float in [-1,1] {
                func near(_ p: SIMD4<Float>) -> Bool {
                    p[axis]*sign > 0.024 && abs(p[2-axis]) < 0.015
                }
                guard let edge = belt.filter(near).max(by: { $0.y < $1.y }) else { throw PetError("缺少裤腰边缘") }
                let section = hem.filter(near)
                if axis == 2 && sign > 0 {
                    let inside = section.filter { $0.y < edge.y - 0.005 }
                    try check(!inside.isEmpty && inside.allSatisfy { $0.z < edge.z - 0.001 } &&
                              section.contains { $0.y > edge.y && $0.y < edge.y+0.018 && abs($0.z-edge.z) < 0.009 },
                              "校服前摆塞入正面裤腰 " + fabric)
                } else {
                    try check(section.contains { $0.y < edge.y - 0.032 && ($0[axis]-edge[axis])*sign > 0.012 },
                              "校服两侧和后摆垂在裤腰外 " + fabric)
                }
            }
        }
    }
}

private func checkLoungeHem(_ nodes:[SCNNode], bottom:String?) throws {
    func panel(_ finish:String) throws -> [SIMD4<Float>] {
        guard let g = nodes.compactMap(\.geometry).first(where: { $0.material(named:finish) != nil }),
              let i = g.materials.firstIndex(where: { $0.name==finish }),
              let source = g.sources(for:.vertex).first else { throw PetError("缺少裁片 "+finish) }
        let vertices = MeshReader.vectors(source)
        return Set(MeshReader.indices(g.elements[i])).map { vertices[Int($0)] }
    }
    let cloth = try panel("ivory")
    let front = cloth.filter { abs($0.x)<0.010 && $0.z>0.025 }
    guard let edge = front.min(by: { $0.y<$1.y }) else { throw PetError("米白 T 前摆缺失") }
    guard let bottom else {
        try check(edge.y < 0.708,"校裙腰头较低，放下前摆")
        return
    }
    let trousers = try panel(bottom == BuiltinClothing.joggers ? "fleece" : "denim")
    let waist = trousers.filter { abs($0.x)<0.010 && $0.z>0 && $0.y>0.733 }
    guard let height = waist.map(\.y).max(), let depth = waist.map(\.z).max() else { throw PetError("裤腰缺失") }
    try check(edge.y < height-0.016 && edge.z < depth-0.004 &&
              front.contains { $0.y>height && $0.z>depth } &&
              cloth.contains { $0.y<0.69 && $0.z < -0.075 } &&
              cloth.contains { $0.y<0.695 && abs($0.x)>0.10 },
              "前摆藏在裤腰内，腰头上方回折，侧后摆盖住裤腰")
    if bottom == BuiltinClothing.joggers {
        let tie = try panel("drawcord")
        try check(tie.contains { $0.z>depth+0.005 && $0.y<0.686 },"抽绳垂在裤腰外")
        for side: Float in [-1,1] {
            let leg = trousers.filter { $0.x*side>0 }
            let cuff = leg.filter { $0.y<0.118 }.map { abs($0.x) }.max() ?? 0
            let fold = leg.filter { $0.y>0.13 && $0.y<0.17 }.map { abs($0.x) }.max() ?? 0
            try check(cuff>0.08 && fold-cuff>0.012,"双侧罗纹束脚和堆褶")
        }
    }
}

private func checkSneakers(_ view:PetView, outfit:Outfit, at now:Double) throws {
    let character = view.player.character
    // Finishes in each pair. The court shoes also carry a relief map and a metal lace tag.
    let pairs = [BuiltinClothing.sneakers:["sneakers"],BuiltinClothing.courtShoes:["court","laceTag"]]
    let worn = outfit.worn["shoes"]
    for (id,finishes) in pairs where id != worn {
        try check(character.root.childNodes.allSatisfy { $0.geometry?.material(named:finishes[0]) == nil },"换鞋后清除运动鞋网格")
    }
    guard let worn, let finishes = pairs[worn] else { return }
    let sneakers = character.root.childNodes.filter { $0.geometry?.material(named:finishes[0]) != nil }
    guard let wardrobe = view.modular, sneakers.count == 1, let node = sneakers.first, !node.isHidden,
          let geometry = node.geometry, geometry.materials.compactMap(\.name) == finishes,
          geometry.materials.allSatisfy({ OutfitPainter.cgImage($0.diffuse.contents) != nil }),
          worn == BuiltinClothing.sneakers || geometry.materials.allSatisfy({ OutfitPainter.cgImage($0.normal.contents) != nil }),
          wardrobe.parts.contains(where:{ $0.node === node && $0.piece.layer == .shoes &&
              $0.piece.source == worn }) else { throw PetError("白色运动鞋网格或贴图缺失 \(worn)") }
    try check(wardrobe.parts.contains { $0.piece.layer == .bottom && $0.piece.source == (outfit.worn["bottom"] ?? "school") },
              "白色运动鞋保留原下装")
    // The slouched school sock is gathered into the padded collar, for these shoes only.
    if let sock = wardrobe.parts.first(where:{ $0.piece.layer == .legwear && $0.piece.source == "school" }) {
        // Just inside the opening at the sides of the ankle, where the collar is lowest.
        let reach = sock.piece.fit.positions.filter { $0.y > 0.056 && $0.y < 0.062 }.map { SIMD2(abs($0.x)-0.061,$0.z+0.029) }
            .filter { abs($0.y) < 0.35*simd_length($0) }.map { simd_length($0) }.max() ?? 0
        try check(worn == BuiltinClothing.courtShoes ? reach > 0.015 && reach < 0.0215 : reach > 0.024,
                  "校服堆堆袜按鞋领收口 \(reach)")
    }
    view.player.resetToIdle(at:now)
    view.tick(now)
    guard let skin = node.skinner, let inverse = skin.boneInverseBindTransforms,
          let surface = SkinnedSurface(geometry:geometry,skin:skin) else { throw PetError("运动鞋缺少蒙皮") }
    let root = character.root.simdWorldTransform.inverse
    let palette = zip(skin.bones,inverse).map { root * $0.0.simdWorldTransform * simd_float4x4($0.1.scnMatrix4Value) }
    var floor = SIMD2<Float>(repeating:.infinity)
    for i in surface.positions.indices {
        let p = SIMD4(surface.positions[i],1)
        let side = p.x > 0 ? 1 : 0
        var vertex = SIMD4<Float>.zero
        for k in 0..<4 where surface.weights[i][k] > 0 {
            let joint = Int(surface.joints[i][k])
            let prefix = side == 1 ? "mixamorig:Left" : "mixamorig:Right"
            try check(skin.bones[joint].name?.hasPrefix(prefix) == true,"运动鞋不能绑定到对侧骨骼")
            vertex += (palette[joint] * p) * surface.weights[i][k]
        }
        floor[side] = min(floor[side],vertex.y)
    }
    try check(simd_abs(floor).max() < 0.001,"站姿左右运动鞋底贴地 \(floor)")
}

/// Every low shoe comes with a foot fitted to its opening. The skin has to meet the rim
/// all the way round, standing and at both ends of the ankle's range in the action library.
private func checkFeet(_ view: PetView, outfit: Outfit, at now: Double) throws {
    let pants = outfit.worn["bottom"] != nil, bare = outfit.worn["legwear"] == BuiltinClothing.bareLegs
    guard let wardrobe = view.modular else { throw PetError("分件装配失败") }
    let feet = wardrobe.parts.filter { $0.piece.source == BuiltinClothing.feet && $0.piece.layer != .shoes }
    guard pants || bare else {
        try check(feet.isEmpty,"校服堆堆袜直接伸进鞋里，不叠加脚部件")
        return
    }
    let socks = outfit.worn["legwear"] == BuiltinClothing.socks
    guard feet.count == 1, let foot = feet.first,
          foot.piece.layer == (socks ? .legwear : .body) else { throw PetError("低帮鞋缺少公共脚部件 \(outfit.worn)") }
    // The trousers and the open shoes used to bring their own pieces of leg.
    let old = wardrobe.parts.filter { BuiltinClothing.isTrousers($0.piece.source) || $0.piece.source == BuiltinClothing.maryJanes }
        .flatMap { $0.node.geometry?.materials.compactMap(\.name) ?? [] }
    try check(foot.node.geometry?.materials.map(\.name) == [socks ? "sockRib" : "ankle"] && !old.contains("skin") && !old.contains("instep"),
              "脚踝与脚背是一整块，不再残留直筒和断开的脚背")
    let source = outfit.worn["shoes"] ?? "school"
    guard let shoe = wardrobe.parts.first(where:{ $0.piece.layer == .shoes && $0.piece.source == source }) else {
        throw PetError("缺少鞋 \(source)")
    }
    let character = view.player.character
    func posed(_ part: ModularWardrobe.Part) throws -> (rest:[SIMD3<Float>],now:() -> [SIMD3<Float>]) {
        guard let geometry = part.node.geometry, let skin = part.node.skinner, let inverse = skin.boneInverseBindTransforms,
              let surface = SkinnedSurface(geometry:geometry,skin:skin) else { throw PetError("缺少蒙皮") }
        return (surface.positions,{
            let root = character.root.simdWorldTransform.inverse
            let palette = zip(skin.bones,inverse).map { root * $0.0.simdWorldTransform * simd_float4x4($0.1.scnMatrix4Value) }
            return surface.positions.indices.map { i in
                var p = SIMD4<Float>.zero
                for k in 0..<4 where surface.weights[i][k] > 0 {
                    p += palette[Int(surface.joints[i][k])]*SIMD4(surface.positions[i],1)*surface.weights[i][k]
                }
                return SIMD3(p.x,p.y,p.z)
            }
        })
    }
    let skin = try posed(foot), leather = try posed(shoe)
    // Pair the top edge of the shoe with the skin beside it in 24 directions on each side.
    func polar(_ p: SIMD3<Float>) -> (sector:Int,radius:Float) {
        let x = abs(p.x)-0.061, z = p.z+0.029
        let turn = (atan2(x,z)/(2 * .pi)+1).truncatingRemainder(dividingBy:1)
        return (Int(turn*24)%24+(p.x < 0 ? 24:0),simd_length(SIMD2(x,z)))
    }
    var edge = [[Int]](repeating:[],count:48), flesh = edge
    for (i,p) in leather.rest.enumerated() where p.y > 0.050 {
        let at = polar(p); if at.radius < 0.042 { edge[at.sector].append(i) }
    }
    for (i,p) in skin.rest.enumerated() where p.y > 0.046 && p.y < 0.112 { flesh[polar(p).sector].append(i) }
    var pairs = [(Int,Int)]()
    for s in edge.indices {
        guard let top = edge[s].map({ leather.rest[$0].y }).max() else { continue }
        let near = flesh[s]+flesh[s/24*24+(s+1)%24]+flesh[s/24*24+(s+23)%24]
        var best: (Int,Int)?, distance = Float.infinity
        for a in edge[s] where leather.rest[a].y > top-0.006 {
            for b in near {
                let d = simd_distance_squared(leather.rest[a],skin.rest[b])
                if d < distance { distance = d; best = (a,b) }
            }
        }
        if let best { pairs.append(best) }
    }
    try check(pairs.count >= 40,"鞋口环绕脚踝 \(pairs.count)")
    func loose(_ limit: Float) -> Int {
        let a = leather.now(), b = skin.now()
        return pairs.filter { simd_distance(a[$0.0],b[$0.1]) > limit }.count
    }
    view.player.resetToIdle(at:now)
    view.tick(now)
    let standing = loose(0.005)
    try check(standing <= 6,"站姿时鞋口贴合皮肤，松开 \(standing)/\(pairs.count) \(source)")
    for (name,phase) in [("Jazz_Dancing_4",0.458),("Dancing_Running_Man",0.667)] {
        guard let action = PetAction(rawValue:name) else { throw PetError(name) }
        try character.prepare(action)
        character.apply(character.sample(action,character.duration(action)*phase))
        let moving = loose(0.009)
        try check(moving <= 6,"绷脚和勾脚到底时鞋口不脱开，松开 \(moving)/\(pairs.count) \(source) \(name)")
    }
    view.player.resetToIdle(at:now)
    view.tick(now)
}

private func checkOutfitViews(_ view: PetView, label: String, folder: URL, now: inout Double) throws {
    guard let gpu=MTLCreateSystemDefaultDevice() else { throw PetError("需要 Metal 渲染混搭样张") }
    let renderer=SCNRenderer(device:gpu,options:nil)
    renderer.scene=view.scene
    renderer.pointOfView=view.pointOfView
    view.scene?.background.contents=NSColor(white:0.85,alpha:1)
    defer { view.resetView(); view.scene?.background.contents=NSColor.clear }
    let character=view.player.character
    for (name,phase) in [("Idle",0.0),("SideSit",0.60),("Air_Squat",0.43),("Run",0.22),
                         ("VendingKick",0.49),("Dancing_Twerk",0.48),("Crouch_Idle_02_Looking_Around",0.5)] {
        now+=60
        view.player.resetToIdle(at:now)
        if name != "Idle", let action=PetAction(rawValue:name) {
            try character.prepare(action)
            view.player.play(action,at:now,repeating:true)
            let duration = view.player.entryDuration+phase*character.duration(action)
            for frame in 0...Int(duration*60) { view.tick(now+Double(frame)/60) }
            now+=duration
        }
        view.tick(now)
        if name=="Idle", label.contains("Ivory") || label.contains("Joggers") || label == "VestJeans" {
            view.scene?.background.contents=NSColor(srgbRed:0.13,green:0.125,blue:0.14,alpha:1)
            for (side,yaw) in [("front",Float.zero),("left",Float.pi/2),("back",Float.pi),("right",-Float.pi/2)] {
                view.setCameraYaw(yaw)
                view.cameraNode.camera?.orthographicScale=0.657
                view.cameraNode.simdPosition.y=0.61
                let still=renderer.snapshot(atTime:now,with:CGSize(width:760,height:1860),antialiasingMode:.multisampling4X)
                guard let image=still.cgImage(forProposedRect:nil,context:nil,hints:nil) else { throw PetError("四视图渲染失败") }
                try OutfitPainter.writePNG(image,to:folder.appendingPathComponent("\(label)-full-\(side).png"))
            }
            view.scene?.background.contents=NSColor(white:0.85,alpha:1)
        }
        let pelvis=character.bones[0].simdConvertPosition(.zero,to:character.root)
        var views = [("front",0.0),("side",-Double.pi/0.026),("back",Double.pi/0.013)]
        if name=="Air_Squat" || name=="Crouch_Idle_02_Looking_Around" {
            views += [("other-side",Double.pi/0.026),("three-quarter",-Double.pi/0.019)]
        }
        for (angle,dx) in views {
            view.resetView()
            view.orbit(dx:dx)
            view.cameraNode.camera?.orthographicScale=0.22
            view.cameraNode.simdPosition=pelvis + SIMD3(0,0.008,0) + view.cameraNode.simdOrientation.act(SIMD3(0,0,2))
            let closeup = (name=="Air_Squat" && angle=="side") ||
                          (name=="Crouch_Idle_02_Looking_Around" && angle=="three-quarter")
            let size = closeup ? CGSize(width:1280,height:1200) : CGSize(width:640,height:600)
            let still=renderer.snapshot(atTime:now,with:size,antialiasingMode:.multisampling4X)
            guard let image=still.cgImage(forProposedRect:nil,context:nil,hints:nil) else { throw PetError("混搭样张失败") }
            try OutfitPainter.writePNG(image,to:folder.appendingPathComponent("\(label)-\(name)-\(angle).png"))
        }
    }
}

/// Reproduce the spike at the front of either thigh, including the
/// transition from the seated pose used in the action preview.
private func checkSchoolRun(_ view: PetView, at start: Double) throws {
    if let instance = view.modular { return try checkPanelRun(view,instance,start) }
    let c = view.player.character
    view.player.resetToIdle(at:start)
    view.player.play(.sit,at:start,repeating:true)
    view.tick(start+2)
    view.player.play(.run,at:start+2,repeating:true)
    let first = start+2+view.player.entryDuration
    view.tick(first)
    guard let node = c.bodyNode, let original = c.schoolSkin, let run = node.skinner,
          run !== original, let geometry = run.baseGeometry, geometry === original.baseGeometry,
          let body = SkinnedSurface(geometry:geometry,skin:run),
          let inverse = run.boneInverseBindTransforms, let left = run.bones.firstIndex(where:{$0.name == "mixamorig:LeftUpLeg"}),
          let right = run.bones.firstIndex(where:{$0.name == "mixamorig:RightUpLeg"}) else {
        throw PetError("校服跑步未复用原网格和独立权重")
    }
    let ids = MeshReader.integers(original.boneIndices), weights = MeshReader.vectors(original.boneWeights)
    for i in ids.indices where ids[i] != body.joints[i] || weights[i] != body.weights[i] {
        let p = body.positions[i]
        try check(p.y > 0.552 && p.y < 0.682 && abs(p.x) < 0.125, "跑步仅修正大腿上部和裙摆")
    }
    for frame in 0..<42 {
        view.tick(first+Double(frame)/42*c.duration(.run))
        try check(node.skinner === run && node.morpher?.targets.first?.name != "SchoolSideSit",
                  "侧坐转跑步后使用跑步蒙皮")
        let root = c.root.simdWorldTransform.inverse
        let matrices = zip(run.bones,inverse).map { root * $0.0.simdWorldTransform * simd_float4x4($0.1.scnMatrix4Value) }
        // Outer thigh vertices directly under the moving pleats in the original mesh.
        for i in [51269,51255,51912,51307,11251,11232,11256,11260] {
            let p = SIMD4<Float>(body.positions[i],1)
            var point = SIMD4<Float>.zero
            for k in 0..<4 {
                point += (matrices[Int(body.joints[i][k])]*p)*body.weights[i][k]
            }
            let thigh = matrices[p.x > 0 ? left : right]*p
            try check(simd_distance(point,thigh) < 0.001, "跑步时大腿外缘不被裙摆牵动")
        }
    }
    view.player.play(.sit,at:first+1,repeating:true)
    view.tick(first+3)
    try check(node.skinner === original && node.morpher?.targets.first?.name == "SchoolSideSit",
              "跑步转侧坐后还原校服蒙皮与坐姿")
}

/// Check the actual skinned contact on both sides throughout the breath.
/// A lowered rear hem alone would still leave the seated body floating.
private func checkSchoolSeat(_ view: PetView, at start: Double) throws {
    if let instance = view.modular { return try checkPanelSeat(view,instance,start) }
    let character = view.player.character
    guard let node = character.bodyNode, let geometry = node.geometry, let skin = node.skinner,
          let morph = node.morpher, morph.targets.count == 2, morph.targets.first?.name == "SchoolSideSit",
          let body = SkinnedSurface(geometry:geometry,skin:skin), let inverse = skin.boneInverseBindTransforms,
          let level = character.seatHeight else { throw PetError("校服侧坐修形缺失") }
    try check(skin === character.schoolSkin && geometry === character.schoolSkin?.baseGeometry &&
              geometry.materials.count == 2 && geometry.elements.count == 2 &&
              morph.targets.allSatisfy { $0.sources.count == 2 && $0.sources(for:.texcoord).isEmpty },
              "侧坐复用校服蒙皮、原贴图和内衬")
    var positions = [[SIMD4<Float>]]()
    for channel in [SCNGeometrySource.Semantic.vertex, .normal] {
        guard let source = geometry.sources(for:channel).first else { throw PetError("校服网格数据缺失") }
        let base = MeshReader.vectors(source)
        for key in morph.targets {
            guard let target = key.sources(for:channel).first else { throw PetError("侧坐缺少顶点或法线") }
            let posed = MeshReader.vectors(target)
            try check(base.count == body.positions.count && posed.count == base.count,"侧坐保留原网格顶点数")
            let changed = base.indices.filter { base[$0] != posed[$0] }
            try check(!changed.isEmpty && changed.allSatisfy {
                let p = body.positions[$0]
                let support = p.x < 0 && p.z < -0.012 && p.y > 0.505
                let lower = (p.y > 0.54 || support) && p.y < 0.684 && abs(p.x) < 0.125
                let bone = skin.bones[Int(body.joints[$0].x)].name ?? ""
                let arm = (bone.hasSuffix("Arm") || bone.contains("Hand")) && abs(p.x) > 0.125 &&
                          p.y > 0.70 && (abs(p.x)-0.064)*0.83-(p.y-0.925)*0.56 > 0.094
                return (lower || arm) && simd_length_squared(posed[$0]).isFinite
            },"侧坐仅修正裙摆、承重区和手臂，保留膝盖和小腿的原顶点与法线")
            if channel == .vertex { positions.append(posed) }
        }
    }
    let lining = Set(MeshReader.indices(geometry.elements[1]).map(Int.init))
    let seat = body.positions.indices.filter { (0.58...0.684).contains(body.positions[$0].y) && abs(body.positions[$0].x)<0.125 }
    for frame in 0..<12 {
        view.tick(start+character.duration(.sit)*(0.60+Double(frame)/12))
        let t = Float(morph.weight(forTargetAt:1))
        try check(abs(Float(morph.weight(forTargetAt:0))+t-1)<0.0001,"呼吸过程中校服保持坐姿")
        let root = character.root.simdWorldTransform.inverse
        let matrices = zip(skin.bones,inverse).map { root * $0.0.simdWorldTransform * simd_float4x4($0.1.scnMatrix4Value) }
        func skinned(_ i: Int) -> SIMD4<Float> {
            var v = positions[0][i]*(1-t)+positions[1][i]*t
            v.w = 1
            var point = SIMD4<Float>.zero
            for k in 0..<4 { point += (matrices[Int(body.joints[i][k])]*v) * body.weights[i][k] }
            return point
        }
        // Opposite sides of split UV seams on each wrist of the original uniform.
        for (i,j) in [(1114,3121), (369,679), (86983,86998), (86947,92809)] {
            try check(simd_distance(skinned(i),skinned(j)) < 0.0001,"侧坐时两侧腕部接缝保持闭合")
        }
        var contacts = [0,0,0]
        for i in seat {
            let height = skinned(i).y
            try check(height >= level-0.0015,"裙摆与承重区不能穿入椅面")
            if height <= level+0.002 { contacts[lining.contains(i) ? (body.positions[i].x < 0 ? 0:1) : 2] += 1 }
        }
        try check(contacts.allSatisfy { $0 > 5 },"校服坐姿左右承重区和裙摆都贴住椅面")
    }
}

// A seam that shares positions, influences and bone nodes cannot open under
// linear skinning, even between sampled frames or during an interrupted clip.
private func checkSchoolSurface(_ character: Character, tee: Bool) throws {
    guard let skin=character.bodyNode?.skinner, let geometry=character.bodyNode?.geometry,
          let original=character.schoolSkin?.baseGeometry, geometry.elements.count==2,
          let body=SkinnedSurface(geometry:geometry,skin:skin) else { throw PetError("校服缺少蒙皮或内衬") }
    try check(geometry.elements[1].data==original.elements[1].data,"完整保留校服原内衬")
    let all=MeshReader.indices(original.elements[0])
    let visible=Set(body.triangles)
    let waist=Set(all.filter { id in
        let p=body.positions[Int(id)]
        return (0.66...0.74).contains(p.y) && abs(p.x)<0.125
    })
    if !tee {
        try check(!waist.isEmpty && waist.isSubset(of:visible),"上衣和校裙保留一体腰线")
        return
    }
    guard let node=character.root.childNodes.first(where: { $0.geometry?.material(named:"waistband") != nil }),
          let g=node.geometry, let s=node.skinner, let panel=SkinnedSurface(geometry:g,skin:s),
          let band=g.materials.firstIndex(where: { $0.name=="waistband" }) else { throw PetError("缺少原裙腰头") }
    let attached=Set(MeshReader.indices(g.elements[band]))
    let lookup=Dictionary(grouping:attached,by:{panel.positions[Int($0)]})
    var seam=Set<UInt32>()
    for t in stride(from:0,to:all.count,by:3) {
        let tri=all[t..<t+3]
        if tri.contains(where:{ !visible.contains($0) }) {
            seam.formUnion(tri.filter { visible.contains($0) && waist.contains($0) })
        }
    }
    try check(seam.count>100 && seam.allSatisfy { id in
        let i=Int(id)
        return lookup[body.positions[i]]?.contains { v in
            let k=Int(v)
            return panel.weights[k]==body.weights[i] && (0..<4).allSatisfy { slot in
                s.bones[Int(panel.joints[k][slot])] === skin.bones[Int(body.joints[i][slot])]
            }
        } == true
    },"短 T 混搭腰头和原裙接缝共用位置、骨骼和权重")
}

private func checkSquatWaist(_ character:Character,tee:Bool) throws {
    guard let morph=character.bodyNode?.morpher, morph.targets.count==1,
          morph.weight(forTargetAt:0)>0.98 else { throw PetError("深蹲时未抬起校裙腰线") }
    guard tee else { return }
    guard let node=character.root.childNodes.first(where: { $0.geometry?.material(named:"waistband") != nil }),
          let g=node.geometry, let skin=node.skinner, let panel=SkinnedSurface(geometry:g,skin:skin),
          let key=node.morpher, key.weight(forTargetAt:0)==morph.weight(forTargetAt:0),
          let target=key.targets.first?.sources(for:.vertex).first,
          let band=g.materials.firstIndex(where:{ $0.name=="waistband" }),
          let inverse=skin.boneInverseBindTransforms else { throw PetError("短 T 与原裙蹲姿未同步") }
    let raised=MeshReader.vectors(target)
    let root=character.root.simdWorldTransform.inverse
    let matrices=zip(skin.bones,inverse).map { root * $0.0.simdWorldTransform * simd_float4x4($0.1.scnMatrix4Value) }
    let hips=skin.bones.filter { ["mixamorig:LeftUpLeg","mixamorig:RightUpLeg"].contains($0.name) }
    let heights=hips.map { $0.simdConvertPosition(.zero,to:character.root).y }
    var rim=[Float]()
    for id in Set(MeshReader.indices(g.elements[band])) {
        let i=Int(id)
        guard abs(panel.positions[i].y-0.714)<0.00001 else { continue }
        let v=SIMD4<Float>(raised[i].x,raised[i].y,raised[i].z,1)
        var y:Float=0
        for k in 0..<4 { y += (matrices[Int(panel.joints[i][k])]*v).y*panel.weights[i][k] }
        rim.append(y)
    }
    guard let low=rim.min(), let high=rim.max(), let thigh=heights.max() else { throw PetError("缺少蹲姿腰头或大腿骨") }
    try check(heights.count==2 && rim.count>=128 && low>thigh+0.018 && high-low<0.025,
              "深蹲时腰头应在两侧腿根上方且不过度倾斜")
}

private func playOutfitFrames(_ view:PetView,label:String,pants:Bool,now:inout Double) throws -> Int {
    let character=view.player.character
    let dynamic=character.root.childNodes.first { $0.name=="denim-fitted" }
    let jeans=character.root.childNodes.first { ($0.geometry?.material(named:"denim") != nil || $0.geometry?.material(named:"fleece") != nil) && $0.name=="garment" }
    guard let rig=view.springs, (dynamic != nil)==pants, (jeans != nil)==pants,
          rig.names.contains("SkirtFollow_Hips") != pants else { throw PetError(label+" 骨骼或下装错误") }
    let fittedSkirt = view.modular?.clearance?.draw
    let schoolSkirt = view.modular?.parts.first { $0.piece.layer == .bottom && $0.piece.source == "school" }
    if view.modular != nil {
        try check((fittedSkirt == nil) == pants && (schoolSkirt == nil) == pants &&
                  character.root.childNodes.filter { $0.name == "skirt-fitted" }.count == (pants ? 0:1),
                  "裙装切换后节点重复或缺失")
    }
    let joints=character.skinBones.filter { $0.parent != nil }
    var frames=0
    for action in PetAction.allCases {
        try character.prepare(action)
        view.player.play(action,at:now,repeating:true)
        let length=character.duration(action)
        let last=Int((length*30).rounded())
        let start=now+view.player.entryDuration
        let squat=action.rawValue=="Air_Squat" || action.rawValue=="Crouch_Idle_02_Looking_Around"
        var previousBend:CGFloat?
        try check(last>0 && view.player.action==action,"动作未加载 "+action.rawValue)
        for frame in -Int(view.player.entryDuration*30)...last {
            try autoreleasepool {
                let phase=min(length-0.000001,max(0.000001,Double(frame)/30))
                view.tick(start+(frame<0 ? Double(frame)/30 : phase))
                if !pants && squat {
                    let bend=character.bodyNode?.morpher?.weight(forTargetAt:0) ?? 0
                    try check((0...1).contains(bend) && abs(bend-(previousBend ?? bend))<0.25,
                              "蹲下或起身时腰头跳变 " + label + action.rawValue)
                    previousBend=bend
                }
                guard rig.lastSwing.isFinite && rig.extraDepth.isFinite,
                      joints.allSatisfy({ simd_length_squared($0.simdWorldPosition).isFinite &&
                                          simd_length_squared($0.simdOrientation.vector).isFinite }) else {
                    throw PetError("\(label) \(action.rawValue) 第 \(frame) 帧骨骼或弹簧无效")
                }
                if let fittedSkirt, let schoolSkirt {
                    try check(fittedSkirt.isHidden != schoolSkirt.node.isHidden,"裙装重复或丢失")
                    if !fittedSkirt.isHidden {
                        guard let v = fittedSkirt.geometry?.sources(for:.vertex).first,
                              v.vectorCount >= schoolSkirt.piece.fit.positions.count,
                              v.data.withUnsafeBytes({ $0.bindMemory(to:SIMD3<Float>.self).allSatisfy {
                                  simd_length_squared($0) < 100
                              } }) else { throw PetError("\(label) \(action.rawValue) 第 \(frame) 帧裙装坐标异常") }
                    }
                }
                if let dynamic, let jeans {
                    guard dynamic.isHidden != jeans.isHidden else { throw PetError(label+" 裤型切换重叠或缺失") }
                    if !dynamic.isHidden {
                        guard let v=dynamic.geometry?.sources(for:.vertex).first, v.vectorCount>0,
                              v.dataStride==MemoryLayout<SIMD3<Float>>.stride,
                              v.data.withUnsafeBytes({ $0.bindMemory(to:SIMD3<Float>.self).allSatisfy {
                                  simd_length_squared($0).isFinite && simd_length_squared($0)<100
                              } }) else { throw PetError("\(label) \(action.rawValue) 第 \(frame) 帧裤型坐标异常") }
                    }
                }
            }
            if frame>=0 { frames+=1 }
        }
        now=start+length
        SCNTransaction.flush()
    }
    return frames
}

private func checkBuiltinFabrics(_ view: PetView) throws {
    guard let wardrobe = view.modular else { throw PetError("缺少分件材质") }
    for part in wardrobe.parts {
        guard let geometry = part.node.geometry else { throw PetError("缺少衣片") }
        if part.piece.source == "school", let surface = geometry.firstMaterial {
            let layer = part.piece.layer
            let cloth = layer == .top || layer == .bottom || layer == .legwear
            let grain = OutfitPainter.cgImage(surface.multiply.contents)
            try check((grain != nil) == cloth, "织纹只覆盖校服与袜子，当前分件 \(layer)")
            // Bare feet show the rim of the loafers, where the atlas has traces of the sock.
            let cleaned = layer == .shoes && wardrobe.parts.contains { $0.piece.source == BuiltinClothing.feet }
            try check((surface.shaderModifiers?[.surface] != nil) == (layer == .bottom || cleaned), "斜纹仅用于校裙")
        }
        for material in geometry.materials {
            guard let name = material.name,
                  ["cotton","binding","thread","armhole","ivory","fleece","denim","loops"].contains(name) else { continue }
            guard let normal = OutfitPainter.cgImage(material.normal.contents),
                  let atlas = OutfitPainter.cgImage(material.diffuse.contents) else {
                throw PetError("\(name) 缺少面料法线或底色")
            }
            try check(normal.colorSpace?.name == CGColorSpace.linearSRGB &&
                      normal.width*atlas.height == normal.height*atlas.width &&
                      material.normal.mipFilter == .linear, "\(name) 法线使用线性数据，UV 比例与底图一致")
            if name == "denim" || name == "fleece" {
                let source = part.piece.fit.parts.first { $0.material.name == name }?.material
                try check(source !== material && material.value(forKey:"kneeLeft") != nil &&
                          material.value(forKey:"hipRight") != nil, "\(name) 褶皱随动作更新，独立于缓存材质")
            }
        }
    }
}

private func checkPanels(_ view: PetView, pants: Bool, tee: Bool, wearingSocks: Bool) throws {
    let c = view.player.character
    guard let assembled = view.modular else { throw PetError("分件装配失败，意外回退到旧网格") }
    let bones = c.skinBones
    try check(BodyMaster.bundled?.names == bones.map { $0.name ?? "" },"身体母版骨架校验")
    try check(assembled.parts.contains { $0.piece.correctedVertices > 0 },"没有应用膝肘修正")
    let active = Set(assembled.parts.map { $0.piece.layer })
    try check(active.contains(.body) && active.contains(.top) && active.contains(.shoes) &&
              active.contains(.legwear) == wearingSocks && active.contains(.bottom) && assembled.parts.contains { $0.piece.layer == .bottom && BuiltinClothing.isTrousers($0.piece.source) } == pants,
              "实际渲染衣片按槽位分离")
    var surfaces = Set<ObjectIdentifier>()
    for part in assembled.parts {
        guard let node = part.node.skinner, let g = part.node.geometry,
              let points = g.sources(for:.vertex).first else { throw PetError("缺少衣片蒙皮") }
        let panel = part.piece
        try check(surfaces.insert(ObjectIdentifier(g)).inserted && node.baseGeometry === g,
                  "每个衣片有独立绘制网格")
        let used = Set(g.elements.flatMap(MeshReader.indices))
        try check(used.count == points.vectorCount && points.vectorCount == panel.original.count,
                  "分件不能保留其他部位的孤立顶点")
        try check(node.bones.allSatisfy { joint in bones.contains { $0 === joint } },"每件使用当前实例骨架")
        let names = node.bones.compactMap(\.name)
        let skirt = names.contains { GarmentFitter.isSkirtBone($0) }
        let hem = names.contains { $0 == "ShirtHem" || $0.hasPrefix("Tee") }
        try check(!skirt || panel.layer == .bottom,"裙骨影响了非裙装部件 \(panel.layer) \(panel.source)")
        try check(!hem || panel.layer == .top,"衣摆骨影响了非上衣部件 \(panel.layer) \(panel.source)")
        try check(panel.fit.weights.allSatisfy { abs($0.sum()-1) < 0.0001 && $0.min() >= 0 },
                  "每个顶点权重归一化")
        if panel.layer == .bottom && panel.source == "school" {
            try check(skirt && g.elements.count == 2 && g.elements[1].primitiveCount == c.schoolSkin?.baseGeometry?.elements[1].primitiveCount,
                      "内衬跟随独立裙片")
        }
    }
    if !pants {
        var seen = [Int:(ModularWardrobe.Part,Int)]()
        for part in assembled.parts where part.piece.source == "school" {
            let panel = part.piece
            for (i,v) in panel.original.enumerated() {
                guard let (other,j) = seen[v] else { seen[v] = (part,i); continue }
                let old = other.piece
                func matched(_ a:OutfitPiece, _ u:Int, _ b:OutfitPiece, _ w:Int) -> Bool {
                    let aw = a.run?.weights[u] ?? a.fit.weights[u]
                    let bw = b.run?.weights[w] ?? b.fit.weights[w]
                    let aj = a.run?.joints[u] ?? a.fit.joints[u]
                    let bj = b.run?.joints[w] ?? b.fit.joints[w]
                    return aw == bw && (0..<4).allSatisfy { aw[$0] == 0 || aj[$0] == bj[$0] }
                }
                try check(matched(panel,i,old,j) && panel.fit.weights[i] == old.fit.weights[j] &&
                          panel.fit.joints[i] == old.fit.joints[j],"跑步分件接缝 \(v)")
                let p = panel.fit.positions[i]
                try check(p == old.fit.positions[j] && (panel.bend?[i] ?? p) == (old.bend?[j] ?? p),
                          "深蹲分件接缝 \(v)")
                for target in 0...1 {
                    let a = panel.seat?[target*panel.original.count+i] ?? p
                    let b = old.seat?[target*old.original.count+j] ?? p
                    try check(simd_distance(a,b) < 0.00001,"侧坐分件接缝 \(v)")
                }
            }
        }
    }
    if tee && !pants {
        guard let band = assembled.parts.first(where: { $0.piece.layer == .bottom && $0.piece.source != "school" }),
              let skirt = assembled.parts.first(where: { $0.piece.layer == .bottom && $0.piece.source == "school" })
        else { throw PetError("缺少独立校裙腰头") }
        let cloth = skirt.piece.fit, rim = band.piece.fit
        let lookup = Dictionary(grouping:cloth.positions.indices,by:{cloth.positions[$0]})
        var joined = 0
        for i in rim.positions.indices {
            guard let copies = lookup[rim.positions[i]] else { continue }
            try check(copies.contains { v in
                cloth.weights[v] == rim.weights[i] && (0..<4).allSatisfy {
                    cloth.weights[v][$0] == 0 || cloth.joints[v][$0] == rim.joints[i][$0]
                }
            },"裙腰接缝权重不一致 \(i)")
            joined += 1
        }
        try check(joined > 100,"独立裙腰与裙褶衔接")
    }
}

private func checkPanelRun(_ view:PetView, _ instance:ModularWardrobe, _ start:Double) throws {
    let c = view.player.character
    guard let body = instance.parts.first(where: { $0.node === c.bodyNode }),
          let rest = body.node.skinner, let binds = c.schoolSkin?.boneInverseBindTransforms,
          let left = c.skinBones.firstIndex(where: { $0.name == "mixamorig:LeftUpLeg" }),
          let right = c.skinBones.firstIndex(where: { $0.name == "mixamorig:RightUpLeg" }) else {
        throw PetError("缺少分件大腿蒙皮")
    }
    let ids = [51269,51255,51912,51307,11251,11232,11256,11260].compactMap { body.piece.original.firstIndex(of:$0) }
    try check(ids.count == 8,"保留双腿跑步参考点")
    view.player.resetToIdle(at:start)
    view.player.play(.sit,at:start,repeating:true)
    view.tick(start+2)
    view.player.play(.run,at:start+2,repeating:true)
    let first = start+2+view.player.entryDuration
    let fit = body.piece.fit
    for frame in 0..<64 {
        view.tick(first+Double(frame)/64*c.duration(.run))
        let root = c.root.simdWorldTransform.inverse
        let matrices = zip(c.skinBones,binds).map { root * $0.0.simdWorldTransform * simd_float4x4($0.1.scnMatrix4Value) }
        try check(instance.running && body.node.skinner === rest && body.node.morpher?.targets.first?.name != "SchoolSideSit",
                  "侧坐转跑步不切换身体蒙皮")
        for i in ids {
            let p = SIMD4<Float>(fit.positions[i],1)
            var point = SIMD4<Float>.zero
            for k in 0..<4 { point += (matrices[Int(fit.joints[i][k])]*p)*fit.weights[i][k] }
            try check(simd_distance(point,matrices[p.x > 0 ? left : right]*p) < 0.001,"大腿不能被裙褶拉动")
        }
    }
    view.player.play(.sit,at:first+1,repeating:true)
    view.tick(first+3)
    try check(!instance.running && body.node.skinner === rest && body.node.morpher?.targets.first?.name == "SchoolSideSit",
              "跑步转侧坐使用同一份身体网格")
}

private func checkPanelSeat(_ view:PetView, _ instance:ModularWardrobe, _ start:Double) throws {
    let c = view.player.character
    guard let level = c.seatHeight, let binds = c.schoolSkin?.boneInverseBindTransforms else { throw PetError("缺少椅面") }
    // T-shirt variants replace the forearm surface that contains vertex 3121.
    var wrists = [(369,679),(86983,86998),(86947,92809)]
    if !instance.parts.contains(where: { BuiltinClothing.isTee($0.piece.source) }) {
        wrists.append((1114,3121))
    }
    let wristIDs = Set(wrists.flatMap { [$0.0,$0.1] })
    let folds = [50372,50364,19380,19386]
    let side = [54615,54700,54663,51402,51259]
    let markers = Set(folds + side)
    for frame in 0..<12 {
        view.tick(start+c.duration(.sit)*(0.60+Double(frame)/12))
        let root = c.root.simdWorldTransform.inverse
        let matrices = zip(c.skinBones,binds).map { root * $0.0.simdWorldTransform * simd_float4x4($0.1.scnMatrix4Value) }
        var contacts = [0,0,0], marks = [Int:SIMD4<Float>]()
        for part in instance.parts where part.piece.source == "school" {
            let fit = part.piece.fit
            let lining = Set(fit.parts.dropFirst().flatMap(\.triangles))
            guard let key = part.node.morpher, key.targets.first?.name == "SchoolSideSit" else { continue }
            let t = Float(key.weight(forTargetAt:1))
            try check(abs(t+Float(key.weight(forTargetAt:0))-1)<0.0001,"侧坐呼吸持续承重")
            let positions = key.targets.map { MeshReader.vectors($0.sources(for:.vertex)[0]) }
            for (i,v) in part.piece.original.enumerated() {
                let p = fit.positions[i]
                guard wristIDs.contains(v) || ((0.58...0.684).contains(p.y) && abs(p.x)<0.125) else { continue }
                var q = positions[0][i]*(1-t)+positions[1][i]*t
                q.w = 1
                var point = SIMD4<Float>.zero
                for k in 0..<4 { point += (matrices[Int(fit.joints[i][k])]*q)*fit.weights[i][k] }
                if wristIDs.contains(v) { marks[v] = point; continue }
                if markers.contains(v) { marks[v] = point }
                try check(point.y >= level-0.0015,"分件坐姿穿过椅面 \(v) \((point.y-level)*1000) mm")
                if point.y <= level+0.002 { contacts[lining.contains(UInt32(i)) ? (p.x < 0 ? 0:1) : 2] += 1 }
            }
        }
        try check(markers.isSubset(of:Set(marks.keys)),"侧坐缺少裙褶与大腿定位点")
        for id in folds {
            let p = marks[id]!
            try check(p.y-0.77*p.z < 0.385,"侧坐前褶向腰腹反折")
        }
        // Interpolate the outer face at the depth of each thigh marker.
        // Both sloping edges must lie outside the leg on the camera side.
        for id in [51259,51402] {
            let leg = marks[id]!, b = marks[54700]!
            for edge in [54615,54663] {
                let a = marks[edge]!
                let t = (leg.z-a.z)/(b.z-a.z)
                try check((0...1).contains(t) && a.x+(b.x-a.x)*t > leg.x+0.0005,"侧坐时大腿穿过侧褶")
            }
        }
        for (a,b) in wrists {
            guard let x = marks[a], let y = marks[b] else { throw PetError("分件丢失腕部接缝") }
            try check(simd_distance(x,y) < 0.0001,"坐姿腕部接缝")
        }
        try check(contacts.allSatisfy { $0 > 5 },"坐姿承重接触不足 \(contacts)")
    }
}

/// Check the standing cut before a sleeve or a squat morph takes over.
private func checkCasualCut(_ view: PetView) throws {
    guard let parts = view.modular?.parts,
          let shirt = parts.first(where: { $0.piece.source == BuiltinClothing.tee && $0.piece.layer == .top })?.piece.fit,
          let pants = parts.first(where: { $0.piece.source == BuiltinClothing.jeans && $0.piece.layer == .bottom })?.piece.fit,
          let waist = view.player.character.skinBones.firstIndex(where: { $0.name == "mixamorig:Spine" }) else {
        throw PetError("缺少休闲牛仔套装的衣片或腰部骨骼")
    }
    let hem = shirt.positions.indices.filter { shirt.positions[$0].y < 0.792 }
    // The waist ring at 792 mm has radii 62 and 43 mm, centred at z = -2 mm.
    try check(hem.count > 100 && hem.allSatisfy { i in
        let p = shirt.positions[i]
        let radius = simd_length(SIMD2(p.x/0.062,(p.z+0.002)/0.043))
        return (1.02...1.28).contains(radius) && (0..<4).contains {
            shirt.joints[i][$0] == waist && shirt.weights[i][$0] > 0.7
        }
    }, "白 T 折边贴合腰围，前后中缝与两侧一起随腰部活动")
    let frontHem = hem.filter { shirt.positions[$0].z > 0.045 }.map { shirt.positions[$0].y }.min()
    let rearHem = hem.filter { shirt.positions[$0].z < -0.045 }.map { shirt.positions[$0].y }.min()
    guard let frontHem, let rearHem else { throw PetError("白 T 前后折边不完整") }
    try check((0.004...0.011).contains(frontHem - rearHem),"白 T 后摆略长于前摆")
    for sign: Float in [-1,1] {
        let side = pants.positions.filter { (0.55...0.72).contains($0.y) }
        guard let widest = side.max(by: { sign*$0.x < sign*$1.x }) else { throw PetError("缺少牛仔裤侧缝") }
        try check((0.585...0.625).contains(widest.y),"牛仔裤的横向最宽处在后袋下方")
        let panel = pants.positions.filter { sign*$0.x > 0.015 && sign*$0.x < 0.060 && $0.z < 0 }
        guard let peak = panel.min(by: { $0.z < $1.z }) else { throw PetError("缺少牛仔裤后片") }
        let seam = pants.positions.filter { abs($0.x) < 0.001 && abs($0.y-peak.y) < 0.006 }
        try check((0.640...0.662).contains(peak.y) && !seam.isEmpty &&
                  seam.allSatisfy { $0.z > peak.z + 0.002 }, "牛仔裤后片弧顶在后袋下半部，中缝自然内收")
        // Measure the upper arc relative to the fullest point on each side.
        // A correct peak alone can still leave the waistband projecting backwards.
        let arc = try [730,707,680].map { row -> Float in
            let ring = pants.positions.filter { sign*$0.x >= 0 && abs($0.y*1000-Float(row)) < 4 }
            guard let back = ring.map({ $0.z }).min() else { throw PetError("缺少牛仔裤后腰截面") }
            return back - peak.z
        }
        try check((0.024...0.031).contains(arc[0]) && (0.016...0.022).contains(arc[1]) &&
                  (0.003...0.008).contains(arc[2]),"牛仔裤后腰贴身，侧面从腰头向臀峰逐渐展开")
        // Follow the rear silhouette across the thigh, independent of which
        // column is furthest back as the two panels turn into separate legs.
        let profile = try [565,520,475,439].map { row -> Float in
            let ring = pants.positions.indices.filter { i in
                sign*pants.positions[i].x > 0 && abs(750-635*pants.uvs[i].y-Float(row)) < 0.01
            }
            guard let rear = ring.map({ pants.positions[$0].z }).min() else { throw PetError("缺少牛仔裤大腿截面") }
            return rear
        }
        try check((0.016...0.024).contains(profile[0]-peak.z) && profile.max()!-profile.min()! < 0.005,
                  "臀部弧线在大腿根收住，大腿后缘到膝盖上方接近直线")
    }
}

func checkModularOutfits(_ view:PetView, photos:URL?) throws {
    try checkPatternVariations(view)
    var now = 1000.0
    for bottom:String? in [nil,BuiltinClothing.jeans,BuiltinClothing.joggers] {
        for top:String? in [nil,BuiltinClothing.tee,BuiltinClothing.loungeTee] {
            for sock:String? in [nil,BuiltinClothing.socks,BuiltinClothing.bareLegs] {
                for shoe:String? in [nil,BuiltinClothing.maryJanes,BuiltinClothing.sneakers,BuiltinClothing.courtShoes] {
                    var outfit = Outfit()
                    outfit.worn["top"] = top; outfit.worn["bottom"] = bottom
                    outfit.worn["legwear"] = sock; outfit.worn["shoes"] = shoe
                    view.dress(outfit,items:BuiltinClothing.items)
                    let limit = Date().addingTimeInterval(10)
                    while !view.outfitSettled && Date()<limit { RunLoop.main.run(until:Date().addingTimeInterval(0.01)) }
                    do {
                        try check(view.outfitSettled && Set(view.garmentStatus.keys) == Set(outfit.worn.values),"衣片未全部装配")
                        try checkSneakers(view,outfit:outfit,at:now)
                        try checkFeet(view,outfit:outfit,at:now)
                        try checkPanels(view,pants:bottom != nil,tee:top != nil,
                                        wearingSocks:sock == BuiltinClothing.socks || (bottom == nil && sock == nil))
                        if top == BuiltinClothing.tee, bottom == BuiltinClothing.jeans, sock == nil, shoe == nil {
                            try checkCasualCut(view)
                        }
                        if let photos, bottom == nil && sock == nil && shoe == nil {
                            let label = top == nil ? "Vest" : top == BuiltinClothing.tee ? "T" : "Ivory"
                            try checkOutfitViews(view,label:label+"Skirt",folder:photos,now:&now)
                        }
                        if bottom == nil {
                            try checkSchoolRun(view,at:now)
                            now += 10
                            view.player.play(.sit,at:now,repeating:true)
                            let seat = now + view.player.entryDuration
                            try checkSchoolSeat(view,at:seat)
                            now += 10
                            let squat = PetAction(rawValue:"Air_Squat")!
                            try view.player.character.prepare(squat)
                            view.player.play(squat,at:now,repeating:true)
                            view.tick(now+view.player.entryDuration+view.player.character.duration(squat)*0.43)
                            try checkSquatWaist(view.player.character,tee:top != nil)
                            now += 10
                        }
                    } catch { print("搭配",outfit.worn); throw error }
                }
            }
            print("分件验证通过",bottom ?? "校裙",top ?? "背心"); fflush(stdout)
        }
    }
}

private func checkPatternVariations(_ view:PetView) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let source = root.appendingPathComponent("variant")
    try FileManager.default.createDirectory(at:source,withIntermediateDirectories:true)
    defer { try? FileManager.default.removeItem(at:root) }
    let suite = UUID().uuidString
    let defaults = UserDefaults(suiteName:suite)!
    defer { defaults.removePersistentDomain(forName:suite) }
    let library = try Library(directory:root,defaults:defaults)
    func load(_ spec:WardrobeItem.Spec) throws -> WardrobeItem {
        try JSONEncoder().encode(spec).write(to:source.appendingPathComponent("item.json"))
        return try library.importWardrobe(source,as:.folder,profile:"original")
    }
    for bad in [WardrobeItem.Spec(name:"错槽",slot:.shoes,pattern:BuiltinClothing.tee),
                .init(name:"错版",slot:.top,pattern:"missing"),
                .init(name:"缩放",slot:.top,pattern:BuiltinClothing.tee,scale:2)] {
        try check((try? load(bad)) == nil,"拒绝无效版型")
    }
    var styles = [String:WardrobeItem]()
    for base in BuiltinClothing.items where base.id != BuiltinClothing.bareLegs {
        styles[base.id] = try load(.init(name:"蓝色"+base.spec.name,slot:base.spec.slot,tint:"#5588CC",pattern:base.id))
    }
    let items = library.wardrobe("original")
    for shoe in [BuiltinClothing.maryJanes,BuiltinClothing.sneakers,BuiltinClothing.courtShoes] {
        for bottom:String? in [nil,BuiltinClothing.jeans,BuiltinClothing.joggers] {
            for top in [BuiltinClothing.tee,BuiltinClothing.loungeTee] {
                let ids = [top,bottom,BuiltinClothing.socks,shoe].compactMap { $0 }
                var outfit = Outfit()
                for id in ids {
                    guard let variant = styles[id] else { throw PetError("版型丢失") }
                    outfit.worn[variant.spec.slot.rawValue] = variant.id
                }
                view.dress(outfit,items:items)
                let deadline = Date().addingTimeInterval(15)
                while !view.outfitSettled && Date()<deadline { RunLoop.main.run(until:Date().addingTimeInterval(0.01)) }
                guard view.outfitSettled, let panels = view.modular else { throw PetError("同版新款未按分件装配 \(ids)") }
                try check(Set(view.garmentStatus.keys) == Set(outfit.worn.values),"保留自定义新款身份")
                try checkPanels(view,pants:bottom != nil,tee:true,wearingSocks:true)
                var dyed = Set<OutfitPiece.Layer>()
                for part in panels.parts {
                    for material in part.node.geometry?.materials ?? [] {
                        guard let color = material.multiply.contents as? NSColor,
                              OutfitPainter.hex(color.cgColor) == "#5588CC" else { continue }
                        dyed.insert(part.piece.layer)
                        try check(!["button","metal","silver","laceTag","waistband","skin","bareLeg"].contains(material.name ?? ""),
                                  "版型改色不能污染皮肤、裙腰和五金")
                    }
                }
                let expected:Set<OutfitPiece.Layer> = bottom == nil ? [.top,.legwear,.shoes] : [.top,.bottom,.legwear,.shoes]
                try check(dyed == expected,"按独立衣片改色 \(dyed)")
            }
        }
    }
    guard let shirt = styles[BuiltinClothing.tee] else { throw PetError("新上衣缺失") }
    for bottom:String? in [nil,BuiltinClothing.jeans,BuiltinClothing.joggers] {
        for sock:String? in [nil,BuiltinClothing.socks,BuiltinClothing.bareLegs] {
            for shoe:String? in [nil,BuiltinClothing.maryJanes] {
                var outfit = Outfit()
                outfit.worn["top"] = shirt.id
                outfit.worn["bottom"] = bottom
                outfit.worn["legwear"] = sock
                outfit.worn["shoes"] = shoe
                view.dress(outfit,items:items)
                let deadline = Date().addingTimeInterval(12)
                while !view.outfitSettled && Date()<deadline { RunLoop.main.run(until:Date().addingTimeInterval(0.01)) }
                try check(view.outfitSettled && view.garmentStatus[shirt.id] != nil,"新上衣混搭")
                try checkPanels(view,pants:bottom != nil,tee:true,
                               wearingSocks:sock == BuiltinClothing.socks || (bottom == nil && sock == nil))
                for panel in view.modular!.parts where panel.piece.layer != .top {
                    for m in panel.node.geometry?.materials ?? [] {
                        if let c = m.multiply.contents as? NSColor {
                            try check(OutfitPainter.hex(c.cgColor) != "#5588CC","换装后清除上一套的染色")
                        }
                    }
                }
            }
        }
    }
    print("新款验证通过，\(styles.count) 种版型、三种错误输入、新上衣 18 组混搭")
}
