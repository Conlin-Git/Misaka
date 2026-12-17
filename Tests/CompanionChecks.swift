import AppKit
import SceneKit

func checkReminderPlans(in directory:URL)throws {
    let legacy=try JSONDecoder().decode(PetTask.self,from:Data("{\"id\":\"legacy\",\"title\":\"喝水\",\"due\":0,\"done\":false,\"delivered\":false}".utf8))
    try check(!legacy.isAlarm && legacy.reminder==nil && legacy.reminderDuration==15 && legacy.reminderPending,"旧提醒无需迁移即可读取")
    try check(ReminderPlan.durations==[5,15,25,35,45,55,60],"提醒时长档位")
    let prefs=UserDefaults(suiteName:"local.shiomi-otoha.tests.reminders.\(UUID())")!
    let location=directory.appendingPathComponent("reminders-\(UUID())")
    let library=try Library(directory:location,defaults:prefs)
    let reminder=Reminders(library)
    let now=Date()
    let calendar=Calendar.current
    let parts=calendar.dateComponents([.hour,.minute,.weekday],from:now.addingTimeInterval(3600))
    let one=ReminderPlan(hour:parts.hour!,minute:parts.minute!,duration:5,action:"Clap")
    let weekly=ReminderPlan(hour:one.hour,minute:one.minute,weekdays:[parts.weekday!],duration:60,action:"Jump")
    try check(one.nextDate(after:now)==weekly.nextDate(after:now),"同一时刻可指定单次或每周提醒")
    try check(library.addAlarm(one,now:now),"保存独立单次提醒")
    let task=PetTask(title:"起身走走",due:nil)
    library.set(task)
    try check(library.saveReminder(weekly,for:task,now:now),"保存待办的按星期提醒")
    let restored=try Library(directory:location,defaults:prefs)
    try check(restored.tasks.first(where:\.isAlarm)?.reminder==one && restored.tasks.last?.reminder==weekly,
              "重复、动作和持续时长均可从数据库恢复")
    var events=[[PetTask]]()
    reminder.onFire={items,_ in events.append(items)}
    let due=one.nextDate(after:now)!
    reminder.fire(now:due.addingTimeInterval(0.2))
    reminder.fire(now:due.addingTimeInterval(0.2))
    try check(events.count==1 && events[0].count==2,"同分钟提醒合并，重复唤醒不会再次触发")
    let scheduled=library.tasks.last!
    try check(scheduled.delivered && scheduled.reminderPending && scheduled.due==weekly.nextDate(after:due),"每周提醒触发后安排下一周")
    try check(!library.tasks[0].reminderPending,"独立单次提醒只触发一次")
    var adjusted=weekly;adjusted.duration=25;adjusted.action="Waving"
    try check(library.saveReminder(adjusted,for:scheduled,now:due),"可单独调整提示动作和持续时间")
    try check(library.tasks.last?.due==scheduled.due && library.tasks.last?.reminder==adjusted,"更新显示选项时保留下一次安排")
    reminder.fire(now:scheduled.due!)
    try check(events.count==2 && events[1].count==1 && events[1][0].reminderDuration==25,"下一周采用修改后的提醒设置")
    try check(library.saveReminder(nil,for:task,now:now) && library.tasks.last?.due==nil,"移除提醒保留待办")
}

func checkCompanion(_ library: Library, defaults: UserDefaults) throws {
    try check(DesktopSession.bootID != nil && DesktopSession.bootID == DesktopSession.bootID,"可读取稳定的本次开机标识")
    var schedule = CompanionSchedule(now:0,available:true,firstBoot:true)
    func take(_ t: Double, busy: Bool = false) -> CompanionOccasion? {
        schedule.take(now:t,greetings:true,chat:true,busy:busy)
    }
    try check(take(0,busy:true) == nil && take(2) == .boot && take(3) == nil,"开机待办优先，欢迎只出现一次")
    try check(take(899) == nil && take(900) == .chat && take(900) == nil,"15 分钟闲聊一次")
    schedule.session(false,now:910)
    try check(take(4500) == nil,"锁屏期间不补发闲聊")
    schedule.session(true,now:4510)
    schedule.session(true,now:4511)
    try check(take(4511) == .unlock && take(4512) == nil && take(5409) == nil,"解锁去重并重新计时")
    try check(take(5410,busy:true) == nil && take(5411) == nil && take(6310) == .chat,"待办占用时跳过本轮唠嗑")
    schedule.session(false,now:6315)
    schedule.session(true,now:6320,greetOnReturn:false)
    try check(take(6320) == nil,"无锁唤醒不重复欢迎")
    schedule.session(false,now:6321)
    schedule.session(true,now:6322)
    try check(schedule.take(now:6322,greetings:false,chat:false,busy:false) == nil && take(6323) == nil,"关闭后丢弃欢迎")
    try check(schedule.take(now:7300,greetings:false,chat:false,busy:false) == nil,"关闭后不闲聊")
    let restart = CompanionSchedule(now:20,available:true,firstBoot:false)
    try check(restart.welcome == nil,"同一次开机内重启应用不重复欢迎")
    try check(library.greetings && library.chatter && library.clickReplies,"旧配置的陪伴默认值")
    library.greetings = false; library.chatter = false; library.clickReplies = false
    let saved = try Library(directory:library.directory,defaults:defaults)
    try check(!saved.greetings && !saved.chatter && !saved.clickReplies,"三个设置独立持久化")
    try check(FaceMood(action:.annoyed) == .angry && FaceMood(action:.jump) == .smile,"动作与表情对应")
    try check(FaceMood(action:PetAction(rawValue:"Bashful")) == .shy &&
              FaceMood(action:PetAction(rawValue:"Pouting")) == .pout &&
              FaceMood(action:PetAction(rawValue:"Cheering")) == .delighted,
              "害羞、嘟嘴与欢呼分别驱动不同的眉眼和口型")
    var face = FaceMotion()
    func moment(_ time:Double, _ opening:Double=0, _ blink:Double=0, speaking:Bool=false) -> Expression {
        face.sample(.smile,action:.jump,clipTime:time,at:time,blink:blink,opening:opening,speaking:speaking)
    }
    _ = moment(0)
    let lead=moment(0.025), peak=moment(0.83)
    try check(lead.lips.x>6 && lead.lips.x<11 && peak.lips.z>0.65,
              "开心跳从待机自然过渡到笑容，腾空时张嘴")
    let consonant=moment(0.84,0,1,speaking:true), vowel=moment(0.85,0.72,speaking:true)
    try check(abs(consonant.eyes.x+consonant.eyes.y-1)<0.001 &&
              consonant.lips.z==0 && abs(vowel.lips.z-0.72)<0.001,
              "说话时保留逐字开合和闭合辅音，眨眼不改变口型")
    for action in PetAction.allCases {
        let mood=FaceMood(action:action)
        for i in 0...60 {
            let t=Double(i)/30
            let frame=face.sample(mood,action:action,clipTime:t,at:t,blink:Double(i%7)/6,opening:0,speaking:false)
            try check(simd_length_squared(frame.eyes).isFinite && simd_length_squared(frame.lips).isFinite &&
                      (0...1).contains(frame.lips.z) && frame.lips.y>0,
                      "表情参数在动作与眨眼叠加时始终有效")
        }
    }
}

func checkBubblePlacement() throws {
    let plain = BubbleContent.size(tasks:[],message:"陪我起来走两步？",compact:true)
    let signed = BubbleContent.size(tasks:[],message:DialogueText.reminderPrefix+"水杯等你好久啦！",compact:true)
    try check(plain.height < signed.height,"普通问候只占一行")
    for screen in [CGRect(x:0,y:55,width:1280,height:720),CGRect(x:-1024,y:-175,width:1024,height:740)] {
        for fx in [0.0,0.5,1.0] {
            for fy in [0.0,0.5,1.0] {
                let pet = CGRect(x:screen.minX+(screen.width-211)*fx,y:screen.minY+(screen.height-231)*fy,
                                 width:211,height:231)
                let head = CGPoint(x:pet.midX,y:pet.maxY-40)
                for size in [BubbleContent.size(tasks:[],message:"起来走走吧！",compact:true),CGSize(width:264,height:320)] {
                    guard let bubble = BubblePlacement.fit(size:size,pet:pet,head:head,screen:screen) else {
                        throw PetError("缺少可用的气泡位置")
                    }
                    try check(screen.insetBy(dx:6,dy:6).contains(bubble.frame) && !pet.intersects(bubble.frame),"边角及多显示器避让")
                    if fx == 0 { try check(bubble.tail == .left,"左边缘向右展示") }
                    if fx == 1 { try check(bubble.tail == .right,"右边缘向左展示") }
                }
            }
        }
    }
    let wide = CGRect(x:0,y:0,width:800,height:600)
    let pet = CGRect(x:460,y:70,width:320,height:360)
    let face = CGRect(x:596,y:305,width:48,height:56)
    let lowHand = CGRect(x:485,y:198,width:38,height:30)
    let raisedHand = lowHand.offsetBy(dx:20,dy:110)
    for hand in [lowHand,raisedHand] {
        let solid = [face,hand]
        let bubble = BubblePlacement.fit(size:CGSize(width:148,height:80),pet:pet,
            head:CGPoint(x:face.midX,y:face.midY),screen:wide,obstacles:solid)
        let nearest = hand == lowHand ? face : hand
        try check(bubble?.tail == .right && bubble?.frame.maxX == nearest.minX-3,
                  "贴近头部，仅在同高度有手或道具时让开")
    }
    var anchor = BubbleAnchor(), fits = 0
    let bubbleSize = CGSize(width:148,height:80)
    func pinned(_ window: CGRect, _ hand: CGRect) -> BubblePlacement? {
        anchor.resolve(pet:window,screen:wide,size:bubbleSize) {
            fits += 1
            let offset = window.minX-pet.minX
            return BubblePlacement.fit(size:bubbleSize,pet:window,head:CGPoint(x:face.midX+offset,y:face.midY),
                screen:wide,obstacles:[face,hand].map { $0.offsetBy(dx:offset,dy:0) })
        }
    }
    let initial = pinned(pet,lowHand)!
    for i in 0..<120 {
        let still = pinned(pet,i.isMultiple(of:2) ? raisedHand : lowHand)
        try check(still?.frame == initial.frame && still?.tail == initial.tail && fits == 1,"同一气泡在动作与逐字期间始终固定")
    }
    let drag = pinned(pet.offsetBy(dx:-20,dy:0),raisedHand)
    try check(drag?.frame == initial.frame.offsetBy(dx:-20,dy:0) && fits == 1,"拖动桌宠保留气泡相对位置")
    let edge = pinned(pet.offsetBy(dx:-460,dy:0),lowHand)
    try check(edge?.tail == .left && wide.contains(edge!.frame) && fits == 2,"移到对侧边界时换边")
    let screen = CGRect(x:0,y:0,width:340,height:400), size = CGSize(width:145,height:68)
    for (y,tail) in [(0.0,BubbleTail.bottom),(200.0,.top)] {
        let pet = CGRect(x:25.5,y:y,width:290,height:200)
        let bubble = BubblePlacement.fit(size:size,pet:pet,head:CGPoint(x:170,y:y+155),screen:screen)
        try check(bubble?.tail == tail,"左右空间不足时上下避让")
    }
    try check(BubblePlacement.fit(size:size,pet:screen,head:.zero,screen:screen).map { screen.insetBy(dx:6,dy:6).contains($0.frame) } == true,"空间耗尽时贴边显示提醒")
}

func checkDialogue(resources: URL, defaults: UserDefaults) throws {
    let groups = try JSONDecoder().decode([DialogueGroup].self,from:Data(contentsOf:resources.appendingPathComponent("companion-lines.json")))
    let all = groups.flatMap(\.lines)
    try check(all.count >= 96 && Set(all).count == all.count,"内置话术数量和唯一性")
    let scores = try JSONDecoder().decode([String:TextScore].self,from:Data(contentsOf:resources.appendingPathComponent("Dialogue/scores.json")))
    try check(all.allSatisfy { scores[DialogueText.key($0)]?.beats.count == DialogueText.body($0).count },"每条内置话术都有对应的逐字时间表")
    var book = try DialogueBook(resources:resources,defaults:defaults)
    for action in PetAction.allCases {
        let reply=book.pick(.click,action:action,hour:14,away:nil)?.group
        if PetAction.danceTitles[action.rawValue] == nil {
            try check(reply?.action == action.rawValue,action.title+" 的专属回应")
        } else {
            try check(reply?.id == "click.any",action.title+" 的通用回应")
        }
    }
    try check(book.pick(.click,action:.peace,pinned:true,hour:14,away:nil)?.group.pinned == true,"比耶固定姿势的续句")
    try check(book.pick(.click,hour:14,away:nil)?.group.id == "click.any","静态角色或空动作槽的回应")
    var used = Set<String>()
    for _ in 0..<28 {
        let line = book.pick(.chat,hour:14,away:nil)!
        try check(used.insert(line.text).inserted,"同轮闲聊不重复")
        book.displayed(line)
        book = try DialogueBook(resources:resources,defaults:defaults)
    }
    let short = (0..<12).map { _ -> DialogueLine in
        let line = book.pick(.unlock,hour:14,away:20)!
        book.displayed(line); return line
    }
    try check(short.contains{$0.group.away == "short"} && !short.contains{$0.group.away == "long" || $0.group.period != nil},"解锁时长与时段过滤")
    var taps = ClickRhythm()
    try check(taps.tap(at:0) == .first && taps.tap(at:0.3) == .quiet && taps.tap(at:0.6) == .rapid &&
              taps.tap(at:6) == .quiet && taps.tap(at:9) == .first,"三连点、冷却及恢复")
    let score = TextScore("啊，咪！"), beats = score.beats
    try check(beats.count == 4 && beats[0].opening > beats[2].opening && beats[2].closedLead > beats[0].closedLead,"字音决定开口幅度与闭唇起音")
    try check(score.frame(at:-0.1).count == 0 && score.frame(at:0).count == 1 &&
              score.frame(at:beats[0].end+0.03).opening == 0 && score.frame(at:score.duration).opening == 0,"标点和句末合嘴")
    let voice = PetSpeech(resources:resources)
    var observed = [String](), ended = [PetSpeech.Source]()
    voice.progressed = { _,text in observed.append(text) }
    voice.completed = { ended.append($0) }
    voice.enqueue("啊，咪！",from:.click)
    let start = ProcessInfo.processInfo.systemUptime+0.01
    for i in 0...120 { voice.tick(at:start+Double(i)/120) }
    try check(observed == ["啊","啊，","啊，咪","啊，咪！"] && ended == [.click] && voice.opening == 0,"静音下完整逐字与收口")
    observed.removeAll()
    voice.enqueue("不该读完",from:.chat)
    voice.cancel { $0 == .chat }
    voice.enqueue("喝水",from:.task("t"))
    for i in 0...120 { voice.tick(at:start+2+Double(i)/120) }
    try check(observed == ["喝","喝水"] && ended.last == .task("t"),"打断旧台词后只呈现待办")
}

func checkTapEntry(_ view: PetView) throws {
    let panel = NSPanel(contentRect:NSRect(x:5,y:5,width:160,height:180),styleMask:.borderless,backing:.buffered,defer:false)
    panel.contentView = view
    var taps = 0, actions = 0, menus = 0
    view.slots = [.clap]
    view.onTap = { _ in taps += 1 }; view.onAction = { _ in actions += 1 }; view.onMenu = { _ in menus += 1 }
    func event(_ type: NSEvent.EventType, _ x: CGFloat = 15, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.mouseEvent(with:type,location:NSPoint(x:x,y:16),modifierFlags:flags,timestamp:10,windowNumber:panel.windowNumber,
                           context:nil,eventNumber:1,clickCount:1,pressure:1)!
    }
    view.mouseDown(with:event(.leftMouseDown)); view.mouseUp(with:event(.leftMouseUp))
    view.rightMouseDown(with:event(.rightMouseDown)); view.rightMouseUp(with:event(.rightMouseUp))
    view.mouseDown(with:event(.leftMouseDown,15,.control)); view.mouseUp(with:event(.leftMouseUp,15,.control))
    view.mouseDown(with:event(.leftMouseDown))
    let press = NSEvent.mouseLocation
    view.drag(to:NSPoint(x:press.x+30,y:press.y))
    view.mouseUp(with:event(.leftMouseUp,45))
    try check(taps == 1 && menus == 2 && actions == 0,"仅普通轻点触发桌面台词，拖动和右键各自独立")
    _ = view.accessibilityPerformPress()
    view.randomAction()
    try check(taps == 2 && actions == 1,"辅助功能轻点可回应，菜单随机动作不触发台词")
    view.onTap = nil
    view.mouseDown(with:event(.leftMouseDown)); view.mouseUp(with:event(.leftMouseUp))
    try check(actions == 2,"未接桌面互动的预览窗口仍能播放动作")
    panel.contentView = nil
}

func checkMotionCodec(_ c: Character, resources: URL) throws {
    let bones = c.bones.count
    let motions = try FileManager.default.contentsOfDirectory(at:resources.appendingPathComponent("Motions"),includingPropertiesForKeys:nil)
    try check(motions.contains { $0.pathExtension == ClipCodec.packedExtension } && !motions.contains { $0.pathExtension == "clip" },
              "安装包内的动作已压缩")
    // A synthetic clip covers constant, animated and sign-flipping channels.
    var raw = [Float]()
    for frame in 0..<40 {
        for bone in 0..<bones {
            let angle = Float(frame)*0.11+Float(bone)
            let half = bone == 1 && frame > 20 ? -1 as Float : 1
            raw += [bone == 0 ? Float(frame)*0.01 : 0.1, 0.2, 0.3,
                    sin(angle/2)*half*0.6, 0, sin(angle/2)*half*0.8, cos(angle/2)*half,
                    1, 1, bone == 2 ? 1+Float(frame)*0.001 : 1]
        }
    }
    let packed = try ClipCodec.encode(raw,bones:bones)
    let decoded = try ClipCodec.decode(packed,bones:bones)
    try check(decoded.count == raw.count && packed.count*3 < raw.count*4,"压缩后体积明显变小")
    for i in raw.indices {
        let limit: Float = (3..<7).contains(i % 10) ? 2e-5 : 1e-6
        try check(abs(decoded[i]-raw[i]) <= limit,"压缩往返精度")
    }
    try check((try? ClipCodec.decode(packed.dropLast(3),bones:bones)) == nil && (try? ClipCodec.decode(packed,bones:bones+1)) == nil,
              "损坏或骨骼数不符的动作被拒绝")
    // Extra clips follow Hermite curves: keys are exact and velocity has no kink at each key.
    let wave = PetAction(rawValue:"Waving")!
    try c.prepare(wave)
    let wrist = c.info.bones.firstIndex { $0.name == "mixamorig:RightForeArm" }!
    let url = resources.appendingPathComponent("Motions/Waving."+ClipCodec.packedExtension)
    let keys = try ClipCodec.load(url,bones:bones)
    func key(_ frame: Int) -> simd_quatf { Transform(keys,frame*bones*10+wrist*10).rotation }
    func angle(_ a: simd_quatf, _ b: simd_quatf) -> Float { 2*acos(min(1,abs(simd_dot(a.vector,b.vector)))) }
    var worstKey: Float = 0, hermiteKink: Float = 0, linearKink: Float = 0
    let h = 1.0/120
    for frame in 10..<70 {
        let t = Double(frame)/30
        let at = c.sample(wave,t)[wrist].rotation
        worstKey = max(worstKey,angle(at,key(frame)))
        let before = c.sample(wave,t-h)[wrist].rotation, after = c.sample(wave,t+h)[wrist].rotation
        hermiteKink += abs(angle(before,at)-angle(at,after))
        let linearBefore = simd_slerp(key(frame-1),key(frame),Float(1-h*30)), linearAfter = simd_slerp(key(frame),key(frame+1),Float(h*30))
        linearKink += abs(angle(linearBefore,at)-angle(at,linearAfter))
    }
    try check(worstKey < 0.002,"插值曲线经过每个关键帧")
    try check(hermiteKink < linearKink*0.8,"120 帧采样时关键帧处速度连续")
    // The next dance decodes in the background.
    if let dance = PetAction.danceShow.first(where:{ $0.isDance }) {
        c.prefetch(dance)
        let deadline = Date().addingTimeInterval(5)
        while c.duration(dance) == 0 && Date() < deadline { RunLoop.main.run(until:Date().addingTimeInterval(0.02)) }
        try check(c.duration(dance) > 0,"舞蹈在后台预读")
    }
    guard let seat = c.seatHeight else { throw PetError("验证失败 · 找不到椅子坐面") }
    let hips = c.sample(.sit,c.duration(.sit)*0.6)[0].position.y
    try check(seat > 0.25 && seat < hips && hips-seat < 0.2,"椅子坐面位于坐姿臀部下方")
    // Check contacts in character space, independent of desktop yaw and camera.
    let seated = Character(sharing:c)
    func joint(_ name:String) throws -> SIMD3<Float> {
        guard let node = seated.bones.first(where: { $0.name == "mixamorig:"+name }) else {
            throw PetError("坐姿缺少关节 "+name)
        }
        return node.simdConvertPosition(.zero,to:seated.root)
    }
    seated.usesSkirtSit = false
    guard let seatedSeat = seated.seatHeight else { throw PetError("验证失败 · 找不到坐姿椅面") }
    let duration = seated.duration(.sit)
    for i in 0...24 {
        seated.apply(seated.sample(.sit,duration*Double(i)/24))
        let pelvis = try joint("Hips"), neck = try joint("Neck"), head = try joint("Head")
        let knee = try joint("RightLeg"), raised = try joint("LeftLeg")
        let foot = try joint("RightFoot"), toe = try joint("RightToeBase")
        let leftWrist = try joint("LeftHand"), rightWrist = try joint("RightHand")
        let elbow = try joint("LeftForeArm"), finger = try joint("LeftHandMiddle4")
        try check(simd_distance(leftWrist,SIMD3(0.0175,0.4641,0.0936))<0.001 &&
                  simd_distance(rightWrist,SIMD3(-0.06345,0.44365,0.09867))<0.001 &&
                  abs(leftWrist.y-elbow.y)<0.015 && finger.x < 0 && finger.z < 0.14,
                  "呼吸时双手留在腰前，前臂平放，手指朝内")
        try check(abs(foot.y-0.0653)<0.001 && abs(toe.y-0.0027)<0.001,"坐姿支撑脚前后都踩实")
        try check(abs(knee.y-pelvis.y)<0.025 && (0.11...0.155).contains(raised.y-knee.y),
                  "支撑腿近水平，交叠腿保持抬膝")
        try check((0.075...0.09).contains(pelvis.y-seatedSeat) && abs(neck.x-pelvis.x)<0.005 &&
                  (0.02...0.055).contains(pelvis.z-neck.z) && abs(head.z-neck.z)<0.008,
                  "坐姿骨盆贴近椅面，脊柱轻靠后且颈部直立")
    }
    let player = Player(seated)
    player.play(.sit,at:0)
    for t in stride(from:0.0,through:player.entryDuration+duration+1.1,by:1.0/60) {
        player.tick(t)
        let ankle = try joint("RightFoot")
        try check(abs(ankle.y-0.0653)<0.002,"落座和起身全程支撑脚不陷入地面")
    }
    c.chairHidden = true
    try check(c.root.childNode(withName:"chair",recursively:false)?.isHidden == true,"坐窗口时隐藏椅子")
    c.chairHidden = false
}

func checkInteraction(_ c: Character, resources: URL, defaults: UserDefaults) throws {
    let head = CGPoint(x:100,y:180), neck = CGPoint(x:100,y:160)
    let hands = [CGPoint(x:60,y:100),CGPoint(x:140,y:100)], knees = [CGPoint(x:90,y:50),CGPoint(x:110,y:50)]
    func part(_ x: CGFloat, _ y: CGFloat) -> BodyPart { .classify(CGPoint(x:x,y:y),head:head,neck:neck,hands:hands,knees:knees,height:200) }
    try check(part(100,185) == .head && part(62,98) == .hand && part(100,20) == .feet && part(100,110) == .body,"头、手、脚和身体分区")

    var meter = ShakeMeter()
    for step in 0..<12 { meter.add(CGPoint(x:step % 2 == 0 ? 0 : 60,y:0),at:Double(step)*0.05) }
    try check(meter.dizzy,"快速来回甩动会头晕")
    meter.reset()
    for step in 0..<40 { meter.add(CGPoint(x:CGFloat(step)*3,y:0),at:Double(step)*0.05) }
    try check(!meter.dizzy,"平稳拖动不会头晕")

    var activity = ActivityMonitor()
    activity.reset(now:0)
    try check(activity.update(now:100,idle:1,interval:3600) == nil,"刚开始使用不提醒")
    try check(activity.update(now:3601,idle:1,interval:3600) == .sedentary,"连续使用一小时提醒起身")
    try check(activity.update(now:3700,idle:1,interval:3600) == nil,"提醒后重新计时")
    try check(activity.update(now:4400,idle:400,interval:3600) == nil,"离开五分钟以上视为不在")
    try check(activity.update(now:4500,idle:2,interval:3600) == .returned(away:498),"回来时按离开时长打招呼")
    try check(activity.update(now:4500+3500,idle:1,interval:3600) == nil && activity.update(now:4500+3600,idle:1,interval:nil) == nil,
              "关闭久坐提醒后不再提醒")

    var callQuiet = CallQuietState()
    try check(!callQuiet.active && !callQuiet.update(detected:false,enabled:true,now:0),"无通话时不进入勿扰")
    try check(callQuiet.update(detected:true,enabled:true,now:1) && callQuiet.active,"检测到会议或语音立即进入勿扰")
    try check(callQuiet.update(detected:false,enabled:true,now:2) && callQuiet.update(detected:false,enabled:true,now:4.5),"音频设备短暂切换时保持勿扰")
    try check(callQuiet.update(detected:true,enabled:true,now:4.8) && callQuiet.update(detected:false,enabled:true,now:5.0)
              && !callQuiet.update(detected:false,enabled:true,now:8.1) && !callQuiet.active,"通话结束宽限期后退出勿扰")
    try check(callQuiet.update(detected:true,enabled:true,now:10) && !callQuiet.update(detected:true,enabled:false,now:10.5)
              && !callQuiet.active,"关闭勿扰开关立即退出通话勿扰")

    func command(_ text: String) -> PetCommand? { URL(string:text).flatMap(PetCommand.parse) }
    try check(command("otoha://hide") == .hide && command("otoha://show") == .show &&
              command("otoha://pose/toggle") == .togglePose && command("otoha://dance/next") == .nextDance,"显示与播放指令")
    try check(command("otoha://outfit/Look%201") == .outfit("Look 1") &&
              command("otoha://task/add?title=Build%20Check") == .addTask("Build Check") &&
              command("otoha://task/add?title=%20") == nil,"套装名称与待办标题校验")
    try check(command("otoha://agent/done?title=Xcode") == .codex(.update(.done,nil,"Xcode")) &&
              command("otoha://agent/align") == nil,"通用事件不允许控制配置")
    try check(command("otoha://action/Run") == .action(.run) && command("otoha://action/auto") == .auto,"动作指令")
    try check(command("misakapet://action/Run") == .action(.run),"改名前的链接继续可用")
    try check(command("otoha://say?text=%E6%9E%84%E5%BB%BA%E5%AE%8C%E6%88%90&action=Clap") == .say("构建完成",.clap),"说话指令带动作")
    try check(command("otoha://say/hello") == .say("hello",nil) && command("otoha://say?text=%20") == nil,"说话指令的路径写法与空文本")
    if case .say(let long,_)? = command("otoha://say?text="+String(repeating:"a",count:500)) {
        try check(long.count == PetCommand.sayLimit,"说话指令限制长度")
    } else { try check(false,"长文本说话指令") }
    try check(command("https://example.com/say?text=x") == nil,"只接受本应用的链接")

    let hop = PetTrip.hop(from:.zero,to:CGPoint(x:300,y:400),start:0,height:60)
    try check(hop.point(at:hop.duration/2).y > 200 && hop.point(at:hop.duration) == CGPoint(x:300,y:400),"跳跃弧线落到目标")
    let screen = CGRect(x:0,y:0,width:1440,height:875)
    let window = CGRect(x:200,y:100,width:800,height:600)
    let seat = PetPerch.origin(on:window,pet:CGSize(width:150,height:160),feet:40,currentX:5000,screen:screen)
    try check(seat == CGPoint(x:1000-150*0.75,y:660),"落座位置贴住窗口顶边并留在窗口宽度内")
    try check(PetPerch.origin(on:CGRect(x:0,y:300,width:800,height:560),pet:CGSize(width:150,height:160),feet:40,currentX:0,screen:screen) == nil,
              "窗口顶边太高时不跳上去")

    let book = try DialogueBook(resources:resources,defaults:defaults)
    for name in ["head","hand","feet"] {
        try check(book.pick(scene:"touch",part:name)?.group.part == name,name+" 的触摸台词")
    }
    for scene in ["carry","dizzy","perch","sedentary"] {
        try check(book.pick(scene:scene) != nil,scene+" 台词")
    }
    for action in ["Bashful","Waving","Pouting","Cheering","Arm_Stretching","Agreeing"] {
        try check(PetAction(rawValue:action) != nil,"互动动作 "+action)
    }

    var adaptive = FrameRatePolicy()
    try check(adaptive.rate(visible:true,moving:true,following:false) == 60 && adaptive.rate(visible:true,moving:false,following:true) == 30 &&
              adaptive.rate(visible:true,moving:false,following:false) == 15 && adaptive.rate(visible:false,moving:true,following:true) == 5,
              "自适应帧率分档，默认最高 60 帧")
    adaptive.top = 120
    try check(adaptive.rate(visible:true,moving:true,following:false) == 120,"自适应的最高帧率可调")
    try check(adaptive.rate(visible:true,moving:true,following:false,saving:true) == 30 &&
              adaptive.rate(visible:true,moving:false,following:false,saving:true) == 15 &&
              adaptive.rate(visible:false,moving:true,following:false,saving:true) == 5,"低电量或过热时动作最高 30 帧，隐藏仍为 5 帧")
    let fixed = FrameRatePolicy(fixed:true,top:60)
    try check(fixed.rate(visible:true,moving:false,following:false) == 60 && fixed.rate(visible:false,moving:true,following:false) == 5,
              "固定帧率在显示时恒定，隐藏时仍降到最低")
    try check(fixed.rate(visible:true,moving:false,following:false,saving:true) == 30,"低电量或过热时固定帧率也降到 30 帧")
    try check(adaptive.rate(visible:true,moving:true,following:true,away:true) == 1 &&
              fixed.rate(visible:false,moving:true,following:false,away:true) == 1,"锁屏、显示器休眠或切走用户时时钟降到每秒 1 次")
    let desk = DesktopSession()
    let present = desk.available
    var seen: [Bool] = []
    desk.changed = { available,_ in seen.append(available) }
    NSWorkspace.shared.notificationCenter.post(name:NSWorkspace.screensDidSleepNotification,object:NSWorkspace.shared)
    try check(!desk.available,"显示器休眠时桌宠视为不在桌面")
    NSWorkspace.shared.notificationCenter.post(name:NSWorkspace.screensDidWakeNotification,object:NSWorkspace.shared)
    try check(desk.available == present && seen == (present ? [false,true] : []),"显示器唤醒后恢复，并各通知一次")
    let clock = DisplayClock(display:CGMainDisplayID()) {}
    clock.setRate(15)
    try check(!clock.usesDisplayLink,"待机 15 帧关闭显示链接")
    clock.setRate(5)
    let idle = !clock.usesDisplayLink
    clock.setRate(60)
    let resumed = clock.usesDisplayLink
    clock.stop()
    try check(idle && resumed,"人物隐藏的 5 帧不再由显示器刷新驱动，恢复后重新跟随显示器")
    let prefs = UserDefaults(suiteName:"local.shiomi-otoha.tests.interaction.\(UUID())")!
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("interaction-\(UUID())")
    let fresh = try Library(directory:folder,defaults:prefs)
    try check(fresh.touchReactions && fresh.perch && fresh.sedentary && fresh.sedentaryMinutes == 60 &&
              fresh.hideInFullScreen && fresh.quietInCalls &&
              !fresh.calendarAlerts && fresh.calendarLead == 10 && fresh.hotKeys && fresh.frameRate == FrameRatePolicy(),"新设置的默认值")
    fresh.perch = false; fresh.sedentaryMinutes = 45; fresh.calendarLead = 15
    fresh.frameRate = FrameRatePolicy(fixed:true,top:60)
    let reopened = try Library(directory:folder,defaults:prefs)
    try check(!reopened.perch && reopened.sedentaryMinutes == 45 && reopened.calendarLead == 15 &&
              reopened.frameRate == FrameRatePolicy(fixed:true,top:60),"新设置可持久保存")
    try? FileManager.default.removeItem(at:folder)
}
