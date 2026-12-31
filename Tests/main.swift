// Runs inside a disposable validation app, uses an isolated database and preferences.
import SceneKit
import Metal
import SwiftUI
import Combine

func check(_ ok:Bool,_ text:String)throws {if !ok {throw PetError("验证失败 · "+text)}}
func capture(_ view:PetView,_ file:URL)throws {
    guard let gpu=MTLCreateSystemDefaultDevice() else {throw PetError("需要 Metal 设备渲染样张")}
    let renderer=SCNRenderer(device:gpu,options:nil);renderer.scene=view.scene;renderer.pointOfView=view.pointOfView
    let img=renderer.snapshot(atTime:0,with:CGSize(width:420,height:460),antialiasingMode:.multisampling2X)
    guard let t=img.tiffRepresentation,let rep=NSBitmapImageRep(data:t),let data=rep.representation(using:.png,properties:[:]) else {throw PetError("渲染失败")}
    try data.write(to:file)
}
do {
    let args=CommandLine.arguments
    if args.count == 3 && ["--tools","--tools-live"].contains(args[1]) {
        _ = NSApplication.shared
        Task { @MainActor in
            do {
                try await checkTools(URL(fileURLWithPath:args[2]),online:args[1] == "--tools-live")
                print("PASS")
                exit(0)
            } catch { print(error.localizedDescription); exit(1) }
        }
        RunLoop.main.run()
    }
    // The skirt IK solver places the wrists after sampling the source clip.
    // Supply Blender with the same final bone palette used by the renderer.
    if args.count == 3 && args[1] == "--school-seat-pose" {
        _ = NSApplication.shared
        let character = try Character(resources:Bundle.main.resourceURL!)
        guard let solver = WardrobePose(character), let skin = character.schoolSkin,
              let inverse = skin.boneInverseBindTransforms else { throw PetError("校服骨骼缺失") }
        let time = character.duration(.sit)*0.60
        var pose = character.sample(.sit,time)
        solver.fit(&pose,action:.sit,time:time)
        character.apply(pose)
        let root = character.root.simdWorldTransform.inverse
        let matrices = character.info.bones.indices.map { i in
            root * skin.bones[i].simdWorldTransform * simd_float4x4(inverse[i].scnMatrix4Value)
        }
        try matrices.withUnsafeBytes { try Data($0).write(to:URL(fileURLWithPath:args[2])) }
        exit(0)
    }
    if args.count == 3 && ["--outfit-frames","--skirt-frames"].contains(args[1]), let pair=Int(args[2]), (0..<6).contains(pair) {
        _ = NSApplication.shared
        let view=PetView(character:try Character(resources:Bundle.main.resourceURL!))
        view.preview=true
        view.show(nil,profile:.original)
        try checkBuiltinCombinations(view,items:BuiltinClothing.items,at:1000,framePair:pair,skirtOnly:args[1] == "--skirt-frames")
        print("PASS")
        exit(0)
    }
    if args.count == 3 && args[1] == "--check-master" {
        _ = NSApplication.shared
        try checkMasterAsset(Bundle.main.resourceURL!,output:URL(fileURLWithPath:args[2]))
        exit(0)
    }
    if args.count == 3 && ["--squat-scan","--skirt-scan"].contains(args[1]) {
        _ = NSApplication.shared
        let view = PetView(character:try Character(resources:Bundle.main.resourceURL!))
        view.preview = true
        view.show(nil,profile:.original)
        view.lightingMode = .day
        let scan = args[1] == "--skirt-scan" ? captureSkirt : captureSquats
        try scan(view,URL(fileURLWithPath:args[2]))
        exit(0)
    }
    if args.count == 3 && ["--hip-poses","--arm-poses"].contains(args[1]) {
        _ = NSApplication.shared
        let view = PetView(character:try Character(resources:Bundle.main.resourceURL!))
        view.preview = true
        view.show(nil,profile:.original)
        let capture = args[1] == "--arm-poses" ? captureArmPoses : captureHipPoses
        try capture(view,URL(fileURLWithPath:args[2]))
        exit(0)
    }
    if args.count == 3 && ["--master-source","--master-poses","--skirt-contacts"].contains(args[1]) {
        _ = NSApplication.shared
        let view = PetView(character:try Character(resources:Bundle.main.resourceURL!))
        view.preview = true
        view.show(nil,profile:.original)
        let folder = URL(fileURLWithPath:args[2])
        let contacts = args[1] == "--skirt-contacts"
        try captureMasterSource(view,to:folder,contacts:contacts)
        if contacts {
            for top in [BuiltinClothing.tee,BuiltinClothing.loungeTee] {
                try captureMasterSource(view,to:folder.appendingPathComponent(top),contacts:true,top:top)
            }
        }
        exit(0)
    }
    if (2...3).contains(args.count) && args[1] == "--panels" {
        _ = NSApplication.shared
        let view = PetView(character:try Character(resources:Bundle.main.resourceURL!))
        view.preview = true
        view.show(nil,profile:.original)
        view.lightingMode = .day
        let directory = args.count == 3 ? URL(fileURLWithPath:args[2]) : nil
        if let directory { try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true) }
        try checkModularOutfits(view,photos:directory)
        print("PASS")
        exit(0)
    }
    if args.count == 3 && args[1] == "--outfits" {
        _ = NSApplication.shared
        let out=URL(fileURLWithPath:args[2])
        try FileManager.default.createDirectory(at:out,withIntermediateDirectories:true)
        let view=PetView(character:try Character(resources:Bundle.main.resourceURL!))
        view.preview=true
        view.show(nil,profile:.original)
        view.lightingMode = .day
        try checkBuiltinCombinations(view,items:BuiltinClothing.items,at:1000,snapshots:out)
        print("PASS")
        exit(0)
    }
    if args.count == 3 && args[1] == "--settings" {
        _ = NSApplication.shared
        try MainActor.assumeIsolated { try checkSettings(URL(fileURLWithPath: args[2])) }
        print("PASS")
        exit(0)
    }
    if args.count == 3 && args[1] == "--life" {
        _ = NSApplication.shared
        try MainActor.assumeIsolated { try checkLife(URL(fileURLWithPath:args[2])) }
        print("PASS")
        exit(0)
    }
    if args.count == 2 && args[1] == "--optimizations" {
        _ = NSApplication.shared
        try checkOptimizations(Character(resources:Bundle.main.resourceURL!),scratch:FileManager.default.temporaryDirectory)
        print("PASS")
        exit(0)
    }
    if args.count == 2 && args[1] == "--codex" {
        _=NSApplication.shared
        try checkCodexCompanion(Character(resources:Bundle.main.resourceURL!),scratch:FileManager.default.temporaryDirectory)
        print("PASS")
        exit(0)
    }
    guard args.count==5 else {throw PetError("参数：标准角色缓存、异名缓存、静态缓存、验证输出目录")}
    let dirs=args.dropFirst().map{URL(fileURLWithPath:$0)}
    let out=dirs[3]
    try FileManager.default.createDirectory(at:out,withIntermediateDirectories:true)
    _=NSApplication.shared
    let c=try Character(resources:Bundle.main.resourceURL!)
    try checkLifeRules()
    try checkCodexCompanion(c,scratch:out)
    let view=PetView(character:c)
    let pelvis=c.bones.first{$0.name=="mixamorig:Hips"}!
    let crown=c.bones.first{$0.name=="mixamorig:HeadTop_End"}!
    let fraction=pelvis.simdWorldPosition.y/crown.simdWorldPosition.y
    try check(abs(fraction-0.618)<0.001,"站姿髋线位于全身高度的黄金分割点")
    func joint(_ name:String)->SIMD3<Float> {c.bones.first{$0.name=="mixamorig:"+name}!.simdWorldPosition}
    func handsClearSkirt() -> Bool {
        let hip = joint("Hips")
        return joint("LeftHandThumb3").x-hip.x > 0.125 && hip.x-joint("RightHandThumb3").x > 0.125
    }
    view.player.resetToIdle(at:0)
    for time in stride(from:0.0,through:3.8,by:0.1) {
        view.player.tick(time)
        try check(handsClearSkirt(),"待机呼吸时拇指留在裙摆外侧")
    }
    let waving = PetAction(rawValue:"Waving")!
    view.player.play(waving,at:5)
    let waveEnd = 5+view.player.entryDuration+c.duration(waving)
    for time in stride(from:waveEnd,through:waveEnd+0.42,by:0.02) {
        view.player.tick(time)
        try check(handsClearSkirt(),"挥手收手过程中避开裙摆")
    }
    // A fixed peace pose holds through the clip boundary. Both camera axes
    // matter: the back ankle sits behind the support leg, rather than beside it.
    for phase in [0.0, 0.25, 0.5, 0.75, 1.0] {
        c.apply(c.sample(.peace,c.duration(.peace)*phase))
        let right=joint("RightFoot"), left=joint("LeftFoot")
        try check(abs(right.x-left.x)<0.06 && right.z-left.z>0.12 && left.y>right.y,"比耶时右脚承重、左脚在后")
        let wrist=joint("LeftHand"), elbow=joint("LeftForeArm")
        try check(wrist.x>joint("Spine1").x+0.06 && wrist.x<elbow.x && wrist.y<elbow.y,"左腕贴腰侧、肘部朝外")
        let fingers=joint("LeftHandMiddle4")
        try check(fingers.y<wrist.y && fingers.z<wrist.z,"叉腰手指自然向下向后")
        let v=joint("RightHand")
        try check(v.x<joint("RightForeArm").x && v.y>joint("RightForeArm").y,"全程抬右手比耶")
        let index=joint("RightHandIndex4"), middle=joint("RightHandMiddle4")
        try check(simd_distance(index,middle)>0.02 && min(index.y,middle.y)>joint("RightHandRing4").y,"比耶两指分开，其余手指收拢")
    }
    // Measure the skinned coin's centre, not its rotating off-centre pivot.
    let tokenNode = c.root.childNode(withName:"coin", recursively:false)!
    let tokenIndex = c.info.bones.firstIndex { $0.name=="Coin_Prop" }!
    let bounds = tokenNode.geometry!.boundingBox
    let center = (SIMD3<Float>(bounds.min) + SIMD3<Float>(bounds.max)) * 0.5
    let inverse = c.info.bones[tokenIndex].inverse
    let bindInverse = inverse.withUnsafeBytes { $0.loadUnaligned(as:simd_float4x4.self) }
    let localCenter = bindInverse * SIMD4(center,1)
    let support = joint("RightFoot"), rear = joint("LeftFoot"), waistHand = joint("LeftHand")
    var heights: [Float] = []
    for frame in 0...57 {
        c.apply(c.sample(.coinToss, Double(frame)/30))
        try check(simd_distance(joint("RightFoot"),support)<0.001 && simd_distance(joint("LeftFoot"),rear)<0.001 &&
                  simd_distance(joint("LeftHand"),waistHand)<0.004,"抛币全程保持交叉步和叉腰")
        let token = c.bones[tokenIndex].simdWorldTransform * localCenter
        heights.append(token.y)
        if frame <= 17 || frame >= 44 {
            try check(simd_distance(SIMD3(token.x,token.y,token.z),joint("RightHandThumb4"))<0.008,"持币和接回时硬币与拇指接触")
        }
    }
    let flight = Array(heights[17...44]), peak = flight.firstIndex(of:flight.max()!)!
    try check(flight[peak]-max(flight.first!,flight.last!)>0.25 &&
              flight[..<peak].enumerated().allSatisfy { $0.element < flight[$0.offset+1] } &&
              zip(flight.dropFirst(peak),flight.dropFirst(peak+1)).allSatisfy { $0 > $1 },"硬币上抛后一次回落")
    let flick = c.clips[.coinFlick]!
    let release = Double(flick.releaseFrame!)/30
    let launch = flick.launch!
    let direction = SIMD3(launch[3],launch[4],launch[5])
    try check(direction.x < -0.93 && abs(direction.y) < 0.10,"正面站姿向画面左侧水平发射")
    c.apply(c.sample(.coinFlick,release-2.0/30))
    let leftSupport = joint("LeftFoot"), rightSupport = joint("RightFoot")
    let heldCoin = c.bones[tokenIndex].simdWorldTransform * localCenter
    try check(simd_distance(SIMD3(heldCoin.x,heldCoin.y,heldCoin.z),joint("RightHandThumb4")) < 0.018,
              "蓄力时硬币贴在拇指")
    c.apply(c.sample(.coinFlick,release))
    let shoulders = simd_normalize(joint("LeftArm")-joint("RightArm"))
    try check(shoulders.x > 0.90 && simd_distance(joint("LeftFoot"),leftSupport) < 0.001 &&
              simd_distance(joint("RightFoot"),rightSupport) < 0.001,"发射时正面站定，双脚保持支撑")
    let indexFinger = simd_normalize(joint("RightHandIndex4")-joint("RightHandIndex1"))
    try check(simd_dot(indexFinger,direction) > 0.96 &&
              simd_dot(joint("RightHandIndex4")-joint("RightHandMiddle4"),direction) > 0.01,
              "弹币后食指指向出射方向，其余手指收拢")
    let hairJoint = c.info.bones.firstIndex { $0.name == "Fringe_R" }!
    let hemJoint = c.info.bones.firstIndex { $0.name == "SkirtFollow_Hips" }!
    let fired = c.sample(.coinFlick,release), swing = c.sample(.coinFlick,release+5.0/30)
    try check(abs(simd_dot(fired[hairJoint].rotation.vector,swing[hairJoint].rotation.vector)) < 0.99 &&
              abs(simd_dot(fired[hemJoint].rotation.vector,swing[hemJoint].rotation.vector)) < 0.999,
              "出手后的发梢和裙摆分别跟随关键帧摆动")
    for step in [0.5,1.0,2.5,3.0] {
        c.apply(c.sample(.coinFlick,release+step/30))
        let coin = c.bones[tokenIndex].simdWorldTransform * localCenter
        let travel = SIMD3(coin.x-launch[0],coin.y-launch[1],coin.z-launch[2])
        try check(simd_dot(travel,direction) > 0.05 && simd_length(simd_cross(travel,direction)) < 0.009,
                  "旋转的硬币沿指尖出射线前进")
    }
    view.preview=true
    view.player.resetToIdle(at:9)
    view.play(.coinFlick,at:9)
    view.tick(9+view.player.entryDuration+release+0.02)
    let lightning = c.root.childNode(withName:"coin-lightning",recursively:false)
    try check(lightning?.isHidden == false && lightning?.geometry?.elements.count == 6,"硬币离手时绘制闪电和亮线")
    view.play(waving,at:12)
    view.tick(12)
    try check(lightning?.isHidden == true,"切换动作时清理电弧")
    view.preview=false
    let projection=view.cameraNode.camera!.orthographicScale
    view.rotateByScroll(horizontal:0,vertical:2,precise:false)
    let mouseYaw=view.yaw
    try check(mouseYaw != 0 && view.cameraNode.camera!.orthographicScale == projection,"鼠标滚轮旋转并保持人物大小")
    view.preview=true;view.updateCamera()
    view.rotateByScroll(horizontal:-16,vertical:2,precise:true)
    try check(abs(view.yaw) < 0.00001 && view.cameraNode.camera!.orthographicScale == projection,"触控板横滑旋转，忽略较小的纵向分量")
    view.beginDrag(at:NSPoint(x:20,y:20),time:0,secondary:true)
    view.drag(to:NSPoint(x:100,y:20))
    try check(abs(view.yaw) < 0.00001,"按住右键拖动时视角保持固定")
    view.preview=false
    let dragWindow = NSPanel(contentRect:NSRect(x:100,y:100,width:153,height:167),styleMask:.borderless,backing:.buffered,defer:false)
    dragWindow.contentView = view
    let press = NSPoint(x:140,y:164), origin = dragWindow.frame.origin
    view.beginDrag(at:press,time:0,secondary:false)
    view.drag(to:NSPoint(x:press.x+1,y:press.y+1))
    try check(dragWindow.frame.origin == origin,"轻点保持桌宠窗口位置")
    view.drag(to:NSPoint(x:press.x+4,y:press.y+2))
    try check(dragWindow.frame.origin == origin,"不足五点不触发拖拽")
    for i in 2...60 {
        let dx = CGFloat(i)*4, dy = CGFloat(i)*2
        view.drag(to:NSPoint(x:press.x+dx,y:press.y+dy))
        try check(dragWindow.frame.origin == NSPoint(x:origin.x+dx,y:origin.y+dy),"连续拖动保持鼠标抓取点")
    }
    dragWindow.setFrameOrigin(origin)
    view.drag(to:NSPoint(x:press.x+80,y:press.y+48))
    try check(dragWindow.frame.origin == NSPoint(x:origin.x+80,y:origin.y+48),"窗口重定位后拖动可恢复原抓取点")
    dragWindow.contentView = nil
    let uniform = c.root.childNode(withName:"character",recursively:false)?.skinner?.baseGeometry
    let schoolLining = uniform?.materials.last
    try check(uniform?.elements.count == 2 && schoolLining?.name == "schoolLining",
              "白色打底与腿部共用同一套蒙皮")
    try check(schoolLining?.isDoubleSided == true &&
              schoolLining?.diffuse.contents as? NSColor == NSColor(srgbRed:0.925,green:0.922,blue:0.918,alpha:1) &&
              schoolLining?.specular.contents as? NSColor == .black, "内衬保持双面哑光暖白")
    let resources = Bundle.main.resourceURL!
    let skinFaces = try Data(contentsOf:resources.appendingPathComponent("character.tri"))
    let liningFaces = try Data(contentsOf:resources.appendingPathComponent("character-lining.tri"))
    let skinVertices = skinFaces.withUnsafeBytes { Set($0.bindMemory(to:UInt32.self)) }
    let liningVertices = liningFaces.withUnsafeBytes { Set($0.bindMemory(to:UInt32.self)) }
    try check(!skinVertices.isDisjoint(with:liningVertices),"白色打底的边缘与皮肤共享顶点")
    let model=try ImportedModel(directory:dirs[0])
    view.show(model,profile:.original)
    try check(model.canAnimate,"标准骨架自动映射")
    try check(PetAction.allCases.count==32+PetAction.danceTitles.count,"内置动作和舞蹈目录各占一个入口")
    if !PetAction.danceTitles.isEmpty {
        let directory = Bundle.main.resourceURL!.appendingPathComponent("Dances")
        let tracks = try FileManager.default.contentsOfDirectory(at:directory,includingPropertiesForKeys:nil)
            .filter { ["clip",ClipCodec.packedExtension].contains($0.pathExtension) }.map { $0.deletingPathExtension().lastPathComponent }
        try check(Set(tracks) == Set(PetAction.danceTitles.keys),"舞蹈目录与安装包内曲目一一对应")
    }
    for a in PetAction.allCases {
        try c.prepare(a)
        try check(c.duration(a)>0,a.title)
        let pose=c.sample(a,c.duration(a)*0.5)
        try check(pose.allSatisfy{$0.position.x.isFinite && $0.rotation.real.isFinite},a.title+" 姿态")
    }
    // Check the steps that used to bring the shoes or the crossed knees together.
    let bellyDance=PetAction(rawValue:"Belly_Dance")!
    try c.prepare(bellyDance)
    for frame in [11.0,409.0,506.0,543.0] {
        c.apply(c.sample(bellyDance,frame/30))
        try check(simd_distance(joint("LeftFoot"),joint("RightFoot")) > 0.069,"肚皮舞换步保留双脚间距")
    }
    let armDance=PetAction(rawValue:"Arms_Hip_Hop_Dance")!
    try c.prepare(armDance)
    c.apply(c.sample(armDance,449.0/30))
    try check(simd_distance(joint("LeftLeg"),joint("RightLeg")) > 0.063,"摆臂舞交叉步保留双膝间距")
    // Measure the rendered head in model space, including all animated parents.
    c.apply(c.rest)
    let bindForward=c.head.simdWorldOrientation.inverse.act(SIMD3<Float>(0,0,1))
    for key in ["Run","Clap","Standing_Clap","Catwalk_Idle","Catwalk_Walk","Jump","Annoyed"] {
        let action=PetAction(rawValue:key)!
        try c.prepare(action)
        var turns:[Float]=[], elevations:[Float]=[]
        for frame in 0...60 {
            c.apply(c.sample(action,c.duration(action)*Double(frame)/60))
            let forward=c.head.simdWorldOrientation.act(bindForward)
            let elevation=asin(min(1,max(-1,forward.y)))*180 / .pi
            elevations.append(elevation);turns.append(atan2(forward.x,forward.z)*180 / .pi)
            try check(elevation >= -0.1 && elevation < (key=="Jump" ? 7.2:3.1),key+" 动作视线")
        }
        if key=="Annoyed" {try check(turns.max()! - turns.min()! > 40,"摇头保留左右幅度")}
        if key=="Jump" {try check(elevations.max()! > 6 && elevations.min()! < 3,"跳跃随腾空轻抬头")}
        if key=="Catwalk_Walk" {try check(turns.contains(where:{abs($0)>150}),"模特转身时仍朝行进方向")}
    }
    let cycle=Player(c)
    cycle.play(.run,at:0,repeating:true)
    for t in [1.0,15.0,32.5,90.0] {cycle.tick(t);try check(cycle.action == .run && cycle.repeating,"固定跑步跨过自动间隔")}
    let clap=PetAction(rawValue:"Standing_Clap")!
    cycle.play(clap,at:91,repeating:true);cycle.tick(130)
    try check(cycle.action==clap,"切换到其他固定动作")
    cycle.returnToIdle(at:131);cycle.tick(132)
    try check(cycle.action==nil && !cycle.repeating,"恢复待机")
    cycle.play(.jump,at:147);cycle.tick(160)
    try check(cycle.action==nil && !cycle.repeating,"自动与预览仍单次播放")
    let dancePlayer=Player(c)
    let danceShow=PetAction.danceShow
    let originals=["Arms_Hip_Hop_Dance","Bboy_Hip_Hop_Move","Belly_Dance","Chicken_Dance"]
    let danceKeys=danceShow.map(\.rawValue)
    // The expansion also includes everyday actions. Only dances in the
    // rhythm manifest belong in the choreographed sequence.
    let expectedDances=Set(PetAction.danceRhythm.keys).intersection(PetAction.titles.keys)
    try check(Set(originals).isSubset(of:expectedDances),"基础舞蹈均有节拍配置")
    try check(danceKeys.count==expectedDances.count && Set(danceKeys)==expectedDances,"固定舞序覆盖内置舞蹈，每个只出现一次")
    if !PetAction.danceTitles.isEmpty {
        for sequence in [["Flair_2","Flair","Flair_3"], ["Headspin_Start","Head_Spinning","Headspin_End"],
                         ["Breakdance_1990_2","Breakdance_1990_3","Breakdance_1990"],
                         ["Thriller_Idle","Thriller_Part_1","Thriller_Part_2","Thriller_Part_3","Thriller_Part_4"]] {
            guard let start=danceKeys.firstIndex(of:sequence[0]) else {throw PetError("缺少舞段 "+sequence[0])}
            try check(Array(danceKeys.dropFirst(start).prefix(sequence.count))==sequence,"动作系列按起势到收势连播")
        }
    }
    dancePlayer.play(.run,at:0,repeating:true)
    var danceTime=1.0
    dancePlayer.startDancing(at:danceTime)
    try check(dancePlayer.action==danceShow.first && dancePlayer.isDancing,"跳舞可接管固定动作")
    // The rhythm clock caps each frame at 100 ms. Drive it in small steps
    // and stop at the first transition so a short clip cannot be skipped.
    func finishDance(_ action: PetAction) throws {
        let deadline = danceTime + dancePlayer.entryDuration + max(0.42,c.duration(action)) + 0.5
        while dancePlayer.isDancing && dancePlayer.action == action && danceTime < deadline {
            danceTime += 1.0/30
            dancePlayer.tick(danceTime)
        }
        try check(!dancePlayer.isDancing || dancePlayer.action != action,"舞段按时结束 "+action.title)
    }
    try finishDance(danceShow[0])
    dancePlayer.returnToIdle(at:danceTime+0.01)
    danceTime+=1
    dancePlayer.tick(danceTime)
    try check(!dancePlayer.isDancing && dancePlayer.action==nil,"停止跳舞后恢复待机")
    dancePlayer.startDancing(at:danceTime)
    for action in danceShow {
        try check(dancePlayer.isDancing && !dancePlayer.repeating && dancePlayer.action==action,"按固定舞序播放 "+action.title)
        try finishDance(action)
    }
    danceTime+=1
    dancePlayer.tick(danceTime)
    try check(!dancePlayer.isDancing && dancePlayer.action==nil,"整套舞播完后收尾回到待机")
    dancePlayer.startDancing(at:danceTime)
    try check(dancePlayer.isDancing && dancePlayer.action==danceShow.first,"重播从同一个开场动作开始")
    dancePlayer.play(.run,at:danceTime,repeating:true)
    try check(!dancePlayer.isDancing && dancePlayer.action == .run && dancePlayer.repeating,"固定动作可以接管随机跳舞")
    let t=ProcessInfo.processInfo.systemUptime
    let arm=model.nodes[model.mapping["RightForeArm"]!]
    let neutral=arm.simdWorldOrientation
    try capture(view,out.appendingPathComponent("导入待机.png"))
    for (i,key) in ["Waving","Air_Squat","Catwalk_Walk"].enumerated() {
        let a=PetAction(rawValue:key)!,start=t+Double(i)*30
        view.play(a,at:start);view.tick(start+0.34+c.duration(a)*0.42)
        try check(abs(simd_dot(neutral,arm.simdWorldOrientation))<0.99999,key+" 骨骼实际运动")
        try capture(view,out.appendingPathComponent(key+".png"))
    }
    let alt=try ImportedModel(directory:dirs[1]);alt.bind(to:c,overrides:[:])
    try check(!alt.canAnimate,"异名提示")
    var custom:[String:Int]=[:]
    for (role,name) in [("Hips","studioRig:Root"),("Head","studioRig:Face"),("LeftArm","studioRig:Link001")] {custom[role]=alt.info.nodes.firstIndex(where:{$0.name==name})}
    alt.bind(to:c,overrides:custom);try check(alt.canAnimate,"手动修复骨骼映射")
    alt.apply(source:c)
    let fixed=try ImportedModel(directory:dirs[2]);view.show(fixed,profile:.original)
    try check(!view.animated,"无骨骼静态展示")
    try capture(view,out.appendingPathComponent("静态模型.png"))
    print("第一阶段通过：真实 FBX、异名映射和静态模型；动作渲染已保存。")
    let prefs=UserDefaults(suiteName:UUID().uuidString)!
    let db=out.appendingPathComponent(UUID().uuidString)
    let lib=try Library(directory:db,defaults:prefs)
    try check(lib.desktopSize == 0.25,"首次使用时人物高度为四分之一屏高")
    lib.setDesktopSize(0.6)
    try check(lib.desktopSize == DesktopSize.maximum,"设置将人物高度限制为三分之一屏高")
    let height = DesktopSize.windowHeight(fraction:lib.desktopSize,screenHeight:901,characterHeight:view.standingHeight)
    try check(height*view.standingHeight/PetView.desktopProjectionHeight <= 901.0/3,"换算为窗口高度后保留原上限")
    try check(try Library(directory:db,defaults:prefs).desktopSize == DesktopSize.maximum,"滑块大小跨重启保存")
    var legacy=Profile.original
    legacy.slots=["SideSit","Run","Bboy_Hip_Hop_Move","Cocky_Head_Turn","Clap","Catwalk_Idle","Jump","Standing_Thumbs_Up"]
    legacy.reminder=4
    prefs.set(try JSONEncoder().encode([legacy]),forKey:"profiles")
    let migrated=try Library(directory:db,defaults:prefs).profile(legacy.id)
    try check(migrated.slots == legacy.slots+Array(repeating:"",count:Profile.slotCount-legacy.slots.count) && migrated.reminderAction == .clap,"旧八槽按原顺序升级、保留提醒")
    var sparse=migrated
    sparse.slots[4]=""; sparse.slots[Profile.slotCount-1]="CrossPeace"; sparse.reminder=Profile.slotCount-1
    view.show(nil,profile:sparse)
    try check(sparse.reminderAction == .peace && view.slots.last == .peace,"中间留空时最后一槽仍能播放和提醒")
    lib.save(sparse)
    try check(try Library(directory:db,defaults:prefs).profile(sparse.id).reminderAction == .peace,"最后一槽及提醒重启后保留")
    sparse.slots[Profile.slotCount-1]=""; view.show(nil,profile:sparse)
    try check(sparse.reminderAction == nil && !view.slots.contains(.peace),"清空动作后从桌面动作中移除")
    lib.save(sparse)
    try check(try Library(directory:db,defaults:prefs).profile(sparse.id).slots == sparse.slots,"空槽和最后一槽的位置持久化")
    var p=Profile(id:"qa",name:"样本");p.yaw=1.27;p.zoom=0.9;p.reminder=4;p.pinnedAction="Run";p.slots[1]="Air_Squat"
    lib.save(p);lib.select(p.id)
    let again=try Library(directory:db,defaults:prefs)
    try check(again.profile(again.active).slots.count==Profile.slotCount && again.profile(again.active).yaw==p.yaw && again.profile(again.active).reminder==4 && again.profile(again.active).pinnedAction=="Run","角色设置持久化")
    try check(PetAction.command(URL(string:"misakapet://action/HairBrush")!) == .hair,"改名前的旧版指令")
    lib.select("original")
    let native=Studio(library:lib,character:c,tab:1)
    try check(native.preview==nil,"待办不创建预览")
    native.tab=2
    try check(native.preview==nil,"通用不创建预览")
    native.tab=3
    try check(native.preview==nil,"关于不创建预览")
    native.tab=0
    let previewCharacter=native.preview!.player.character
    try check(previewCharacter.head !== c.head,"桌面与预览的骨骼独立")
    try check(previewCharacter.root.childNode(withName:"character",recursively:false)?.skinner?.baseGeometry === c.root.childNode(withName:"character",recursively:false)?.skinner?.baseGeometry,"桌面与预览共享网格")
    native.preview!.play(.run,at:0,repeating:true)
    native.choose(.original)
    try check(native.preview!.player.action==nil && !native.preview!.player.repeating,"切换角色立即恢复待机")
    native.preview!.show(model,profile:.original)
    var rotationUpdates=0
    let rotationObserver=native.objectWillChange.sink {rotationUpdates+=1}
    native.preview!.rotateByScroll(horizontal:0,vertical:2,precise:false)
    rotationObserver.cancel()
    try check(rotationUpdates==0,"预览旋转无需刷新设置列表")
    let previewYaw = native.draft.yaw
    native.draft.pinnedAction="Jump"
    native.applyMapping(["Head":model.mapping["Head"]!])
    try check(lib.profile("original").yaw==0 && lib.profile("original").pinnedAction==nil,"映射和旋转只修改草稿")
    var applied=false
    native.onApply={profile,prepared in applied=profile.yaw==previewYaw && previewYaw != 0 && prepared===model}
    native.apply()
    try check(applied,"应用时传递预览中的模型和草稿")
    let removalDirectory=out.appendingPathComponent("role-removal-\(UUID())")
    let removalPrefs=UserDefaults(suiteName:"local.shiomi-otoha.tests.roles.\(UUID())")!
    let modelLibrary=try Library(directory:removalDirectory,defaults:removalPrefs)
    var original=Profile.original
    original.yaw=0.42
    modelLibrary.save(original)
    let activeImport=Profile(id:UUID().uuidString,name:"当前导入角色")
    let missingImport=Profile(id:UUID().uuidString,name:"缓存已缺失的角色")
    let importedFolder=modelLibrary.folder(activeImport.id)
    try FileManager.default.createDirectory(at:importedFolder.deletingLastPathComponent(),withIntermediateDirectories:true)
    try FileManager.default.copyItem(at:dirs[2],to:importedFolder)
    modelLibrary.save(activeImport)
    modelLibrary.save(missingImport)
    modelLibrary.select(activeImport.id)
    let removalStudio=Studio(library:modelLibrary,character:c,tab:0)
    let deadline=Date().addingTimeInterval(3)
    while removalStudio.loading && Date()<deadline {RunLoop.current.run(until:Date().addingTimeInterval(0.01))}
    try check(removalStudio.preview?.imported != nil,"导入角色可在移除前预览")
    var restoredDesktop:[String]=[]
    removalStudio.onActiveProfileRemoved={ profile in restoredDesktop.append(profile.id) }
    try check(!modelLibrary.removeImportedProfile("original"),"内置角色受保护")
    removalStudio.removeImportedProfile(missingImport)
    try check(modelLibrary.active==activeImport.id && removalStudio.draft.id==activeImport.id && restoredDesktop.isEmpty,
              "缓存缺失的导入角色可移除，其他选择保留")
    removalStudio.removeImportedProfile(activeImport)
    removalStudio.removeImportedProfile(activeImport)
    try check(modelLibrary.active==original.id && removalStudio.draft.id==original.id && removalStudio.draft.yaw==original.yaw &&
              removalStudio.preview?.imported==nil && restoredDesktop==[original.id],"移除当前导入角色后恢复内置角色与已保存视角")
    try check(!FileManager.default.fileExists(atPath:importedFolder.path) && FileManager.default.fileExists(atPath:dirs[2].path),
              "只移除应用内的导入副本")
    let reopenedLibrary=try Library(directory:removalDirectory,defaults:removalPrefs)
    try check(reopenedLibrary.active==original.id && reopenedLibrary.profiles.map(\.id)==[original.id],"重启后保留移除结果")
    cycle.play(.clap,at:200,repeating:true)
    let duration=c.duration(.clap), dt=0.12
    cycle.tick(200+0.34+duration+dt)
    let expected=c.sample(.clap,dt)
    try check(zip(cycle.pose,expected).allSatisfy{$0.matchesLoopEndpoint($1)},"鼓掌过循环点后继续播放")
    let settings=SettingsView(studio:native,library:lib,notify:{},update:{})
    let w=NSWindow(contentRect:NSRect(x:0,y:0,width:700,height:540),styleMask:[.titled],backing:.buffered,defer:false)
    w.contentView=NSHostingView(rootView:settings)
    w.contentView?.layoutSubtreeIfNeeded()
    try check(w.contentView!.fittingSize.width>=650,"设置窗口布局")
    print("第二阶段通过：\(PetAction.allCases.count) 个可采样动作、\(Profile.slotCount) 个槽位、视角和旧版指令。")
    print("编排播放通过：\(danceShow.count) 个动作按固定顺序各播一次，验证系列衔接、停止、重新开场和收尾。")
    let reminder=Reminders(lib)
    var events:[[PetTask]]=[];reminder.onFire={tasks,_ in events.append(tasks)}
    let now=Date()
    var task=PetTask(title:"审核设计",due:now.addingTimeInterval(-2))
    let second=PetTask(title:"喝水",due:now.addingTimeInterval(-1))
    lib.set(task);lib.set(second);reminder.fire(now:now);reminder.fire(now:now)
    try check(events.count==1 && events[0].count==2,"合并到期，重复唤醒去重")
    task.due=now.addingTimeInterval(600);task.delivered=false;lib.set(task);reminder.fire(now:now.addingTimeInterval(601))
    try check(events.count==2,"修改提醒时间后按新时间触发")
    task.done=true;lib.set(task);lib.set(second,delete:true)
    let reload=try Library(directory:db,defaults:prefs)
    try check(reload.tasks.count==1 && reload.tasks[0].done,"完成删除与重启")
    lib.hourly=true;lib.hourlyText="抬头休息";reminder.fire(now:Reminders.upcomingHour(now)!)
    try check(events.count==3 && events.last?.count==0,"整点文案")
    lib.hourly=false;lib.hourly=true
    let hour=Reminders.upcomingHour(Date())!
    let simultaneous=PetTask(title:"同时到点",due:hour)
    var firedMessage=""
    reminder.onFire={ tasks,message in events.append(tasks);firedMessage=message }
    lib.set(simultaneous);reminder.fire(now:hour)
    let delivered=lib.tasks.first(where:{$0.id==simultaneous.id})!
    try check(events.last==[delivered] && firedMessage==lib.hourlyText,"整点与待办合并展示")
    var edit=simultaneous;edit.title="修改标题"
    try check(lib.saveEdit(edit,original:simultaneous),"保存编辑")
    try check(lib.tasks.first(where:{$0.id==edit.id})!.delivered,"标题编辑保留已提醒状态")
    lib.completeReminder(delivered);lib.completeReminder(delivered)
    try check(lib.tasks.first(where:{$0.id==edit.id})!.done,"过期按钮不能重新打开已完成待办")
    lib.set(edit,delete:true)
    try check(!lib.saveEdit(edit,original:simultaneous),"已删除待办不会被旧编辑器恢复")
    try checkReminderPlans(in:out)
    print("第三阶段通过：旧待办兼容、单次与按星期提醒、持续时间和动作持久化、到期去重与整点。")
    try checkBubblePlacement()
    try checkCompanion(lib,defaults:prefs)
    print("第四阶段通过：开机、解锁、睡眠、闲聊计时、待办优先和开关持久化。")
    view.show(nil,profile:.original)
    try checkTapEntry(view)
    try checkDialogue(resources:Bundle.main.resourceURL!,defaults:prefs)
    print("第五阶段通过：动作匹配、话术去重、连点、文字口型、静音逐字与提醒打断。")
    try checkMotionCodec(c,resources:Bundle.main.resourceURL!)
    print("第六阶段通过：动作压缩往返、附加动作的平滑插值、预读与坐面高度。")
    try checkInteraction(c,resources:Bundle.main.resourceURL!,defaults:prefs)
    print("第七阶段通过：部位判断、甩动、久坐与离开、URL 指令、走动轨迹、窗口落座与新设置。")
    try checkArmPoses(c)
    try checkWardrobe(view,library:lib,scratch:out)
    print("第八阶段通过：服饰导入与校验、贴图层、遮罩改色、面料法线、饰品挂骨、UV 模板与脱下还原。")
    try checkGarments(view,library:lib,scratch:out)
    print("第九阶段通过：直筒裤与上衣的导入、权重继承、裙子替换、身体遮挡、全部动作跟随、自带权重、贴合缓存、FBX 服装、导入角色与脱下还原。")
    try checkSprings(view)
    print("第十阶段通过：裙摆与头发弹簧骨骼在全部动作中稳定、会摆动、能回正，且不比动画更穿模。")
    try checkFeatures(c,scratch:out)
    // Dress jobs populate the global outfit cache. Preserve the cold-start preview check above.
    try checkOptimizations(c,scratch:out)
    print("第十一阶段通过：自定义全局快捷键的保存、清除、恢复默认与占用提示，收藏与最近播放，动作缩略图的后台生成与缓存，诊断包内容。")
    print("PASS")
} catch {fputs(error.localizedDescription+"\n",stderr);exit(1)}
