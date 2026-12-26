import SceneKit
import ImageIO
import UniformTypeIdentifiers
@MainActor func checkLife(_ out: URL) throws {
    try checkLifeRules()
    try checkWeatherRequests()
    let character = try Character(resources: Bundle.main.resourceURL!)
    let view = PetView(character: character)
    try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    view.show(nil,profile:.original)
    let scene = view.lifeScene
    var now = ProcessInfo.processInfo.systemUptime
    func advance(_ frames: Int) {
        for _ in 0..<frames { now += 1/30; view.tick(now) }
    }
    func checkCloud() throws {
        guard let bank = view.cameraNode.childNode(withName:"weather-cloud",recursively:true),
              let umbrella = character.root.childNode(withName:"life-rain",recursively:true) else {
            throw PetError("缺少雨云或伞")
        }
        let bottom = bank.simdConvertPosition(SIMD3(0,-0.072,0),to:view.cameraNode).y
        let apex = umbrella.simdConvertPosition(SIMD3(0,0.124,0),to:view.cameraNode).y
        let top = bank.simdConvertPosition(SIMD3(0,0.096,0),to:view.cameraNode).y
        try check(bottom > apex && top < 0.795,"乌云完整位于伞上方 \(bottom) / \(apex) / \(top)")
    }
    func movie(_ name:String, count:Int, center:SIMD3<Float>? = nil, scale:Double = 0.795) throws {
        let url = out.appendingPathComponent(name+".gif")
        guard let gpu = MTLCreateSystemDefaultDevice(),
              let gif = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString,count,nil)
        else { throw PetError("动画预览创建失败") }
        let renderer = SCNRenderer(device:gpu,options:nil)
        renderer.scene = view.scene
        renderer.pointOfView = view.cameraNode
        if let center {
            view.cameraNode.camera?.orthographicScale = scale
            view.cameraNode.simdPosition = center+SIMD3(0,0,3)
        }
        defer { view.updateCamera() }
        CGImageDestinationSetProperties(gif,[kCGImagePropertyGIFDictionary:[kCGImagePropertyGIFLoopCount:0]] as CFDictionary)
        for _ in 0..<count {
            try autoreleasepool {
                advance(2)
                if name == "雷雨撑伞" { try checkCloud() }
                let image = renderer.snapshot(atTime:now,with:CGSize(width:420,height:460),antialiasingMode:.multisampling2X)
                guard let frame = image.cgImage(forProposedRect:nil,context:nil,hints:nil) else { throw PetError("动作帧缺失") }
                CGImageDestinationAddImage(gif,frame,[kCGImagePropertyGIFDictionary:[kCGImagePropertyGIFDelayTime:1.0/15]] as CFDictionary)
            }
        }
        try check(CGImageDestinationFinalize(gif),"输出动画预览")
    }
    func detail(_ name:String, center:SIMD3<Float>, scale:Double, angle:Float=0) throws {
        let camera = view.cameraNode
        defer { view.updateCamera() }
        camera.camera?.orthographicScale = scale
        camera.simdPosition = center + SIMD3(sin(angle),0,cos(angle))*3
        camera.simdOrientation = simd_quatf(angle:angle,axis:SIMD3(0,1,0))
        try capture(view,out.appendingPathComponent(name+".png"))
    }
    var failedGrips = [String]()
    func checkGrip(_ side:String, prop:String, at point:SIMD3<Float>) throws {
        let root = character.root
        let hand = root.childNode(withName:"mixamorig:"+side+"Hand",recursively:true)!
        let object = root.childNode(withName:"life-"+prop,recursively:true)!
        let target = object.simdConvertPosition(point,to:root)
        let palm = root.simdConvertPosition(.zero,from:hand) + hand.simdWorldOrientation.act(SIMD3(0,0.044,0.014))
        try check(simd_distance(target,palm) < 0.001,"握持点贴合 "+prop)
        for finger in ["Index","Middle","Ring","Pinky","Thumb"] {
            let tip = hand.childNode(withName:"mixamorig:"+side+"Hand"+finger+"4",recursively:true)!
            let end = tip.simdConvertPosition(.zero,to:root)
            if !(simd_distance(end,target) < 0.034) { failedGrips.append(prop+finger) }
        }
    }
    func sample(_ name:String) throws {
        advance(48)
        guard let obj = character.root.childNode(withName:"life-"+name,recursively:true) else {
            throw PetError("缺少道具 "+name)
        }
        try check(!obj.isHidden && !obj.childNodes.isEmpty, name+" 已加载")
        try capture(view,out.appendingPathComponent(name+".png"))
    }
    view.player.resetToIdle(at:now)
    for (weather,name) in [(Sky.rain,"rain"),(.clear,"clear"),(.snow,"snow")] {
        scene.sky = weather
        try sample(name)
        if weather == .clear {
            guard let glasses = character.head.childNode(withName:"life-clear",recursively:false),
                  glasses.childNode(withName:BuiltinAccessory.roundGlasses.rawValue,recursively:false) != nil else {
                throw PetError("晴天应佩戴文艺圆框眼镜")
            }
            try detail("晴天眼镜",center:character.head.simdWorldPosition+SIMD3(0,0.06,0),scale:0.15)
            for manual in [BuiltinAccessory.coolSunglasses, .roundGlasses] {
                view.dress(Outfit(accessories:[manual.rawValue]),items:[manual.makeWardrobeItem()])
                advance(1)
                try check(glasses.isHidden,"晴天不叠戴手动眼镜 "+manual.title)
                if manual == .coolSunglasses {
                    guard let worn = character.head.childNode(withName:"builtin-sunglasses",recursively:true) else {
                        throw PetError("旧版墨镜搭配应自动换为学院风圆框眼镜")
                    }
                    try checkAcademyGlasses(worn)
                    let center = character.head.simdWorldPosition + SIMD3<Float>(0,0.06,0)
                    character.face?.apply(.neutral, blink:0, opening:0)
                    try detail("学院风圆框眼镜",center:center,scale:0.13)
                    try detail("学院风圆框眼镜-侧面",center:center,scale:0.13,angle:1.15)
                    character.face?.apply(.smile, blink:1, opening:0)
                    try detail("学院风圆框眼镜-眨眼",center:center,scale:0.13)
                }
            }
            view.dress(nil,items:[])
            advance(1)
            try check(!glasses.isHidden,"摘下手动眼镜后恢复晴天圆框眼镜")
        }
        if weather == .rain {
            try checkCloud()
            try detail("handle",center:SIMD3(-0.144,0.91,0.12),scale:0.107)
            try detail("handle-in",center:SIMD3(-0.144,0.91,0.12),scale:0.107,angle:1.2)
            try detail("handle-side",center:SIMD3(-0.144,0.91,0.12),scale:0.107,angle:-1.4)
            try checkGrip("Right",prop:"rain",at:SIMD3(-0.1465,-0.365,0))
        }
    }
    scene.sky = .cloudy
    advance(15)
    try check(character.head.childNode(withName:"life-clear",recursively:false)?.isHidden != false,"转阴后收起晴天眼镜")
    try capture(view,out.appendingPathComponent("cloud.png"))
    scene.sky = .thunder
    scene.wind = .demo
    advance(27)
    try capture(view,out.appendingPathComponent("thunder.png"))
    try check(view.cameraNode.childNode(withName:"weather-lightning",recursively:true)?.opacity ?? 0 > 0.8,"局部闪电")
    try checkGrip("Right",prop:"rain",at:SIMD3(-0.1465,-0.365,0))
    try movie("雷雨撑伞",count:90)
    scene.wind = .calm
    scene.sky = nil
    advance(50)
    guard let rig = view.springs else { throw PetError("缺少风力弹簧") }
    let headX = character.head.simdWorldPosition.x
    let support = character.bones.first { $0.name == "mixamorig:RightFoot" }!
    let foot = support.simdWorldPosition
    scene.sky = .gale
    scene.wind = .demo
    var hair:Float = 0, clothes:Float = 0, lean:Float = 0
    for i in 0..<180 {
        advance(1)
        if i == 29 || i == 57 { try capture(view,out.appendingPathComponent("gale-\(i).png")) }
        lean = max(lean,abs(headX-character.head.simdWorldPosition.x))
        try check(simd_distance(foot,support.simdWorldPosition) < 0.003,"强风支撑脚保持着地")
        try check(rig.extraDepth <= 0.0031 && rig.lastSwing.isFinite, "强风碰撞限幅")
        for (key,angle) in rig.swings {
            if key.contains("Hair") { hair = max(hair, angle) }
            if key.contains("Skirt") || key.contains("Hem") { clothes = max(clothes,angle) }
        }
    }
    print("强风响应，头发与衣摆最大弧度、头部侧移米数",hair,clothes,lean)
    try check(hair > 0.06 && clothes > 0.04 && lean > 0.04,"头发、衣摆和身体重心随风变化")
    try movie("强风",count:87)
    view.poseMode = true
    advance(3)
    try check(scene.air == .zero && view.cameraNode.childNode(withName:"weather-streak",recursively:true) == nil,"摆拍停风")
    view.poseMode = false
    scene.sky = nil
    scene.wind = .calm
    advance(30)
    view.player.play(.sit,at:now,repeating:true)
    for (routine,name) in [(Routine.read,"read"),(.coffee,"coffee"),(.lunch,"lunch")] {
        scene.routine = routine
        try sample(name)
        if routine == .coffee { try checkGrip("Right",prop:"coffee",at:SIMD3(-0.058,0,0)) }
        if routine == .lunch {
            try detail("cut",center:SIMD3(0,0.61,0.14),scale:0.19)
            try detail("cut-side",center:SIMD3(0,0.61,0.14),scale:0.2,angle:1.32)
            try checkGrip("Right",prop:"knife",at:.zero)
            try checkGrip("Left",prop:"fork",at:.zero)
        }
        if routine != .read {
            advance(routine == .lunch ? 74 : 42)
            try capture(view,out.appendingPathComponent(name+"-lift.png"))
            if routine == .lunch {
                try check(scene.biteOpening > 0.2,"开口与餐叉同步")
                try detail("eat",center:SIMD3(0,0.63,0.14),scale:0.20)
                try detail("eat-side",center:SIMD3(0,0.63,0.14),scale:0.2,angle:1.1)
                try checkGrip("Left",prop:"fork",at:.zero)
                try movie("午餐",count:90,center:SIMD3(0,0.62,0),scale:0.27)
                for _ in 0..<180 {
                    advance(1)
                    try checkGrip("Right",prop:"knife",at:.zero)
                    try checkGrip("Left",prop:"fork",at:.zero)
                }
            }
        }
    }
    var finished = false
    view.onDressed = { finished = true }
    view.dress(Nightwear.outfit(nil),items:BuiltinClothing.items,pajamas:true)
    let until = Date().addingTimeInterval(15)
    while !finished && Date() < until { RunLoop.main.run(until:Date().addingTimeInterval(0.02)) }
    try check(finished && view.nightwear && Set(view.garmentStatus.keys)==[BuiltinClothing.loungeTee,BuiltinClothing.joggers],
              "自动换上米白刺绣 T 恤和浅蓝卫裤")
    let day = Outfit(worn:["top":BuiltinClothing.tee],accessories:["charm"])
    try check(Nightwear.outfit(day).accessories == day.accessories &&
              OutfitPreset.originalDefaults.contains { $0.isBuiltin && $0.outfit == Nightwear.outfit(nil) },
              "自动换装保留饰品，服装预设与夜间套装一致")
    scene.routine = .sleep
    try sample("sleep")
    try check(scene.eyelids > 0.95,"闭眼")
    scene.routine = nil
    view.player.returnToIdle(at:now)
    advance(45)
    try capture(view,out.appendingPathComponent("night.png"))
    try check(scene.eyelids < 0.02,"睁眼")
    for routine in Routine.allCases.filter(\.seated) {
        for destination in [CodexEvent.working, .waiting, .done, .failed] {
            view.player.play(.sit,at:now,repeating:true)
            scene.routine = routine
            advance(41)
            scene.routine = nil
            view.player.returnToIdle(at:now)
            view.player.play(destination.action,at:now)
            advance(12)
            for name in ["read","coffee","lunch","knife","fork","bite","sleep"] {
                let prop = character.root.childNode(withName:"life-"+name,recursively:true)
                try check(prop == nil || prop!.isHidden,"转入 Codex 后收起 "+name)
            }
            try check(character.bones.allSatisfy { $0.simdWorldPosition.x.isFinite },"骨骼有效")
        }
        view.player.play(.sit,at:now,repeating:true)
        scene.routine = routine
        advance(42)
        scene.routine = nil
        view.player.returnToIdle(at:now)
        advance(18)
        view.startDancing(at:now,loop:true)
        advance(15)
        try check(view.player.isDancing && scene.eyelids < 0.02,"作息切换到舞蹈")
        view.player.returnToIdle(at:now)
    }
    func headphoneCount() -> Int {
        character.head.childNodes.filter { $0.name == "temp-headphones" }.count
    }
    for (music,connected) in [(false,true),(true,true),(true,false),(false,false)] {
        view.temporaryHeadphones = music
        view.connectedHeadphones = connected
        try check(headphoneCount() == (music || connected ? 1 : 0),"头戴耳机去重与断连")
    }
    view.connectedHeadphones = true
    let headphones = BuiltinAccessory.musicHeadphones
    view.dress(Outfit(accessories:[headphones.rawValue]),items:[headphones.makeWardrobeItem()])
    try check(headphoneCount() == 0,"不覆盖手动耳机")
    view.connectedHeadphones = false
    try check(character.head.childNodes.contains { $0.name == "accessory" },"手动耳机仍存在")
    try check(failedGrips.isEmpty,failedGrips.joined()+"未完全包覆")
    print("本机电池可读", MacBattery.read() != nil, "检测到 AirPods", Earwear.connected() != nil)
}

private func checkAcademyGlasses(_ glasses: SCNNode) throws {
    SCNTransaction.flush()
    // A dark frame behind a tinted pane used to block the iris completely.
    for x: CGFloat in [-0.029, 0.029] {
        let hits = glasses.hitTestWithSegment(from: SCNVector3(x, 0.055, 0.11),
                                               to: SCNVector3(x, 0.055, 0.05),
                                               options: [SCNHitTestOption.searchMode.rawValue: SCNHitTestSearchMode.all.rawValue])
        guard let pane = hits.first?.node, hits.allSatisfy({ $0.node === pane }),
              let lens = pane.geometry as? SCNPlane, let tint = lens.firstMaterial,
              let color = (tint.diffuse.contents as? NSColor)?.usingColorSpace(.sRGB) else {
            throw PetError("学院风眼镜应只有一层镜片覆盖瞳孔")
        }
        try check(lens.width == lens.height && lens.cornerRadius >= lens.width * 0.49, "圆形镜片")
        try check(color.redComponent > color.greenComponent && color.greenComponent > color.blueComponent &&
                  (0.12...0.4).contains(tint.transparency), "浅棕镜片应清晰透出眼睛")
        try check(pane.renderingOrder > 1 && !tint.writesToDepthBuffer && tint.readsFromDepthBuffer, "镜片与表情、刘海的绘制顺序")
    }
}

func checkLifeRules() throws {
    let domain = "life.validation."+UUID().uuidString
    let defaults = UserDefaults(suiteName:domain)!
    defer { defaults.removePersistentDomain(forName:domain) }
    let prefs = LifePreferences(defaults:defaults)
    try check(!prefs.enabled && prefs.city == nil && prefs.airPods && prefs.battery && prefs.routine,"默认设置")
    prefs.airPods = false
    prefs.choose(WeatherCity(id:1,name:"测试",admin1:nil,country:nil,latitude:1,longitude:2))
    let reloaded = LifePreferences(defaults:defaults)
    try check(reloaded.city?.id == 1 && !reloaded.airPods && reloaded.battery && reloaded.routine,"开关独立保存")
    prefs.choose(nil)
    try check(defaults.data(forKey:"life.city") == nil,"移除城市")
    let sample = #"{"current":{"temperature_2m":12.6,"weather_code":95,"is_day":0}}"#
    let forecast = try JSONDecoder().decode(LocalWeather.self,from:Data(sample.utf8))
    try check(forecast.sky == .thunder,"天气解析")
    for (code,sky) in [(0,Sky.clear),(1,.clear),(3,.cloudy),(45,.other),(51,.rain),(65,.rain),
                       (73,.snow),(80,.rain),(86,.snow),(99,.thunder),(999,.other)] {
        try check(Sky.resolve(code:code,daylight:true) == sky,"天气码 \(code)")
    }
    try check(Sky.resolve(code:0,daylight:false) == .other,"夜晚不自动戴晴天眼镜")
    prefs.simulate(.gale)
    try check(prefs.conditions().1.strong && prefs.conditions(at:Date().addingTimeInterval(21)).0 == nil,"离线天气到期")
    let west = Breeze(speed:40,gust:40,from:270), east = Breeze(speed:20,gust:55,from:90)
    try check(west.strong && east.strong && west.direction.x > 0.99 && east.direction.x < -0.99,"风向与阵风阈值")
    let low = MacBattery(percent:20,plugged:false), ac = MacBattery(percent:18,plugged:true)
    try check(low.change(from:nil) == .low && low.change(from:low) == nil,"电池阈值和去重")
    try check(ac.change(from:low) == .restored && !ac.tired && ac.change(from:nil) == nil,"接电恢复")
    try check(Earwear.detect("音羽的 AirPods Pro 2") == .pro && Earwear.detect("AIRPODS MAX") == .max
              && Earwear.detect("AirPods") == .buds && Earwear.detect("MacBook Pro") == nil,"耳机识别")
    let calendar = Calendar.current
    let night = calendar.date(from:DateComponents(year:2026,month:12,day:16,hour:21))!
    try check(Routine.nightStart(night) == Routine.nightStart(night.addingTimeInterval(5*3600)) &&
              Routine.nightStart(night.addingTimeInterval(10*3600)) == nil &&
              Routine.nightStart(night) != Routine.nightStart(night.addingTimeInterval(24*3600)),"手动换装跨午夜，仅本晚有效")
    let periods:[Routine] = [.sleep,.sleep,.sleep,.sleep,.sleep,.sleep,.wake,.wake,.wake,.read,.read,.read,
                             .lunch,.lunch,.coffee,.coffee,.coffee,.coffee,.play,.play,.pajamas,.pajamas,.pajamas,.sleep]
    for hour in 0..<24 {
        var schedule = DailySchedule()
        try check(schedule.pick(hour:hour,idle:300,now:0) == periods[hour],"分段作息 \(hour)")
        try check(schedule.pick(hour:hour,idle:0,now:1) == nil,"防重入 \(hour)")
    }
    var afternoon = DailySchedule()
    _ = afternoon.pick(hour:14,idle:0,now:0)
    try check(afternoon.pick(hour:15,idle:0,now:2700) == .nap,"午后小憩")
    try check(afternoon.pick(hour:15,idle:300,now:3000) == .play,"闲置活动")
    let pause = InterruptedRitual(task:.read,remaining:35,hour:10,expires:900)
    try check(pause.valid(now:99,hour:11) && !pause.valid(now:99,hour:12) && !pause.valid(now:901,hour:11),"过时作息不重播")
    for i in 0..<64 {
        let flags = (0...5).map { i & (1 << $0) != 0 }
        let context = LifeContext(unavailable:flags[0],manual:flags[1],reminder:flags[2],
                                  attention:flags[3],music:flags[4],work:flags[5])
        let priority:[LifeContext.Owner] = [.unavailable,.manual,.reminder,.attention,.music,.work,.routine]
        try check(context.owner == priority[flags.firstIndex(of:true) ?? 6],"组合 \(i)")
    }
    for event in CodexEvent.allCases {
        let urgent:[CodexEvent] = [.waiting,.question,.review,.failed]
        try check(LifeContext.interruptsMusic(event) == urgent.contains(event),"Codex 打断规则 \(event)")
    }
    print("日常规则通过，覆盖 24 个小时、64 种优先级组合、8 类 Codex 事件")
}

/// All test traffic is intercepted before the network, including failure cases.
private final class WeatherFixture: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        let fields = URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems ?? []
        let data: String
        let status: Int
        if url.host == "geocoding-api.open-meteo.com", url.path == "/v1/search",
           fields.contains(URLQueryItem(name:"name",value:"测试 城市")) {
            status = 200
            data = #"{"results":[{"id":1,"name":"示例","latitude":1.25,"longitude":2.75}]}"#
        } else if url.host == "api.open-meteo.com", url.path == "/v1/forecast",
                  fields.contains(URLQueryItem(name:"latitude",value:"1.25")),
                  fields.contains(URLQueryItem(name:"current",value:LocalWeather.fields)) {
            status = 200
            data = #"{"current":{"temperature_2m":6,"weather_code":73,"is_day":1,"wind_speed_10m":22,"wind_gusts_10m":57,"wind_direction_10m":270}}"#
        } else { status = 503; data = "{}" }
        client?.urlProtocol(self,didReceive:HTTPURLResponse(url:url,statusCode:status,httpVersion:nil,headerFields:nil)!,
                            cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:Data(data.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

private func checkWeatherRequests() throws {
    let domain = "life.weather.qa."+UUID().uuidString
    let defaults = UserDefaults(suiteName:domain)!
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [WeatherFixture.self]
    let session = URLSession(configuration:config)
    defer { session.invalidateAndCancel(); defaults.removePersistentDomain(forName:domain) }
    let life = LifePreferences(defaults:defaults,session:session)
    func expect(_ label:String, _ predicate:()->Bool) throws {
        let deadline = Date().addingTimeInterval(3)
        while !predicate() && Date() < deadline { RunLoop.main.run(until:Date().addingTimeInterval(0.01)) }
        try check(predicate(),label)
    }
    life.enabled = true
    life.search("测试 城市")
    try expect("城市查询") { !life.results.isEmpty }
    life.choose(life.results[0])
    try expect("选定城市获取天气") { life.sky == .snow && life.wind.strong }
    life.refresh(now:Date().addingTimeInterval(8000))
    try check(life.sky == nil,"两小时后不再使用旧天气")
    life.choose(WeatherCity(id:2,name:"故障城市",admin1:nil,country:nil,latitude:10,longitude:10))
    try expect("切换城市与旧请求取消") { life.status.contains("失败") && life.sky == nil }
    life.refresh()
    try check(life.status.contains("失败"),"错误退避")
    life.enabled = false
    try check(life.status.isEmpty && life.sky == nil,"停用天气")
}
