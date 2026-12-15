import AppKit
import Carbon.HIToolbox
import OSLog

/// Waits on the main run loop until `done` or the deadline.
private func wait(_ seconds: Double, until done: () -> Bool) {
    let deadline = Date().addingTimeInterval(seconds)
    while !done() && Date() < deadline { RunLoop.current.run(until:Date().addingTimeInterval(0.01)) }
}

/// Global shortcuts, favourites and recent plays, action stills and the diagnostics zip.
func checkFeatures(_ c: Character, scratch: URL) throws {
    try checkShortcuts(scratch:scratch)
    try checkActionLists(scratch:scratch)
    try checkDistractionAndShuffle(scratch:scratch)
    try checkMusicBeatTracker()
    try checkThumbnails(c,scratch:scratch)
    try checkDiagnostics(scratch:scratch)
}

private func checkShortcuts(scratch: URL) throws {
    let suite = "local.shiomi-otoha.tests.hotkeys.\(UUID())"
    let prefs = UserDefaults(suiteName:suite)!
    let folder = scratch.appendingPathComponent("hotkeys-\(UUID())")
    var library = try Library(directory:folder,defaults:prefs)
    let toggle = HotKeyShortcut(key:kVK_ANSI_M,modifiers:controlKey|optionKey)
    try check(library.shortcut(.toggle) == toggle && library.shortcut(.home) == HotKeyShortcut(key:kVK_ANSI_M,modifiers:controlKey|optionKey|shiftKey),
              "老用户沿用 ⌃⌥M 和 ⌃⌥⇧M")
    try check(toggle.modifierSymbols == "⌃⌥" && library.shortcut(.home)!.modifierSymbols == "⌃⌥⇧" && toggle.title.hasSuffix("M"),
              "快捷键按 ⌃⌥⇧⌘ 顺序显示")
    try check(toggle.menuModifiers == [.control,.option] && toggle.menuKeyEquivalent == toggle.menuKeyEquivalent.lowercased()
              && !toggle.menuKeyEquivalent.isEmpty,"菜单项显示同一组合键")
    let item = NSMenuItem(title:"隐藏桌宠",action:nil,keyEquivalent:"")
    item.show(library.shortcut(.home))
    try check(item.keyEquivalentModifierMask == [.control,.option,.shift],"菜单项带上 ⇧")
    item.show(nil)
    try check(item.keyEquivalent.isEmpty && item.keyEquivalentModifierMask.isEmpty,"清除后菜单项不显示快捷键")

    let custom = HotKeyShortcut(key:kVK_ANSI_K,modifiers:cmdKey|optionKey)
    var changes = 0
    library.onHotKeysChange = { changes += 1 }
    try check(library.setShortcut(custom,for:.toggle) == nil && changes == 1,"保存自定义快捷键并重新注册")
    try check(library.setShortcut(HotKeyShortcut(key:kVK_ANSI_K,modifiers:shiftKey),for:.home) != nil
              && library.setShortcut(HotKeyShortcut(key:kVK_ANSI_K,modifiers:0),for:.home) != nil,"必须含 ⌘、⌃ 或 ⌥")
    try check(library.setShortcut(custom,for:.home) != nil,"同一组合键不能给两个功能")
    try check(library.setShortcut(nil,for:.home) == nil && library.shortcut(.home) == nil,"可以清除快捷键")
    library = try Library(directory:folder,defaults:prefs)
    try check(library.shortcut(.toggle) == custom && library.shortcut(.home) == nil,"自定义和清除重启后保留")
    try check(library.resetShortcut(.home) == nil && library.shortcut(.home) == HotKeyAction.home.defaultShortcut,"恢复默认")
    try check(library.resetShortcut(.toggle) == nil,"恢复默认")
    try check(try Library(directory:folder,defaults:prefs).shortcut(.toggle) == toggle,"恢复默认后重启仍是默认")
    prefs.set(["key":kVK_ANSI_K,"modifiers":shiftKey],forKey:"hotKey.toggle")
    try check(HotKeyShortcut.stored(for:.toggle,in:prefs) == toggle,"无效的保存值回到默认")
    let event = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[.command,.control,.capsLock],timestamp:0,
                                 windowNumber:0,context:nil,characters:"j",charactersIgnoringModifiers:"j",isARepeat:false,keyCode:UInt16(kVK_ANSI_J))!
    try check(HotKeyShortcut(event:event) == HotKeyShortcut(key:kVK_ANSI_J,modifiers:cmdKey|controlKey),"录制时只取修饰键和键位")
    try check(HotKeyShortcut(key:kVK_F5,modifiers:cmdKey).title == "⌘F5" && HotKeyShortcut(key:kVK_Space,modifiers:optionKey).title == "⌥空格",
              "功能键和空格的名称")

    // Registration reports a combination that is already taken.
    let keys = HotKeys()
    let rare = HotKeyShortcut(key:kVK_F19,modifiers:cmdKey|optionKey|controlKey|shiftKey)
    let statuses = keys.register([HotKeys.Binding(key:rare.key,modifiers:rare.modifiers) {},HotKeys.Binding(key:rare.key,modifiers:rare.modifiers) {}])
    keys.unregister()
    try check(statuses.first == noErr && statuses.last == HotKeys.taken,"组合键被占用时注册失败并给出原因")
    prefs.removePersistentDomain(forName:suite)
}

private func checkActionLists(scratch: URL) throws {
    let suite = "local.shiomi-otoha.tests.lists.\(UUID())"
    let prefs = UserDefaults(suiteName:suite)!
    let folder = scratch.appendingPathComponent("lists-\(UUID())")
    var library = try Library(directory:folder,defaults:prefs)
    let keys = PetAction.allCases.prefix(12).map(\.rawValue)
    for key in keys { library.noteRecent(key) }
    try check(library.recentActions == Array(keys.reversed().prefix(10)),"最近播放保留最新的 10 个")
    library.noteRecent(keys[5])
    try check(library.recentActions.first == keys[5] && library.recentActions.count == 10
              && library.recentActions.filter { $0 == keys[5] }.count == 1,"再次播放移到最前且不重复")
    library.setFavorite("Clap",profile:"original",on:true)
    library.setFavorite("Jump",profile:"original",on:true)
    library.setFavorite("Run",profile:"imported",on:true)
    library.setFavorite("Jump",profile:"original",on:false)
    library = try Library(directory:folder,defaults:prefs)
    try check(library.recentActions.first == keys[5] && library.recentActions.count == 10,"最近播放重启后保留")
    try check(library.favorites["original"] == ["Clap"] && library.isFavorite("Run",profile:"imported")
              && !library.isFavorite("Run",profile:"original"),"收藏按角色分开保存")
    let groups = PetAction.groups(matching:"鼓掌",category:nil).flatMap(\.actions)
    try check(groups.contains(.clap) && PetAction.clap.matches("鼓掌",normalized:"鼓掌"),"收藏和最近列表沿用动作搜索")
    prefs.removePersistentDomain(forName:suite)
}

private func checkThumbnails(_ c: Character, scratch: URL) throws {
    let prefs = UserDefaults(suiteName:"local.shiomi-otoha.tests.thumbs.\(UUID())")!
    let folder = scratch.appendingPathComponent("thumbs-\(UUID())")
    let library = try Library(directory:folder,defaults:prefs)
    let subject = ActionThumbnails.Subject(.original,library:library)
    let thumbnails = ActionThumbnails(directory:folder,character:c)
    let actions: [PetAction] = [.clap,.jump,.coinToss,.sit,.run]+PetAction.allCases.filter(\.isDance).prefix(2)
    var images = [PetAction:NSImage]()
    var answered = 0
    let start = Date()
    for action in actions {
        thumbnails.request(action,subject) { image in answered += 1; images[action] = image }
    }
    try check(answered == 0 && Date().timeIntervalSince(start) < 0.05,"缩略图在后台生成，不占用主线程")
    wait(30) { answered == actions.count }
    try check(answered == actions.count && images.count == actions.count,"每个动作都生成缩略图")
    let cache = ActionThumbnails.folder(in:folder,profile:"original")
    let files = (try? FileManager.default.contentsOfDirectory(atPath:cache.path)) ?? []
    try check(files.count == actions.count && files.allSatisfy { $0.hasSuffix("-"+subject.version+".png") }
              && files.contains { $0.hasPrefix("Clap-") },"缩略图按角色、动作和资源版本缓存")
    for (action,image) in images {
        guard let cg = image.cgImage(forProposedRect:nil,context:nil,hints:nil) else { throw PetError("缩略图无法读取") }
        try check(cg.width >= 60 && cg.height >= 60,"缩略图尺寸")
        // Some pixels are drawn, and the corners stay transparent.
        let bitmap = NSBitmapImageRep(cgImage:cg)
        var drawn = 0
        for x in stride(from:0,to:bitmap.pixelsWide,by:3) { for y in stride(from:0,to:bitmap.pixelsHigh,by:3) where (bitmap.colorAt(x:x,y:y)?.alphaComponent ?? 0) > 0.5 { drawn += 1 } }
        try check(drawn > 20 && (bitmap.colorAt(x:0,y:0)?.alphaComponent ?? 1) < 0.1,action.title+" 缩略图画出人物")
        try? bitmap.representation(using:.png,properties:[:])?.write(to:scratch.appendingPathComponent("thumbnail-\(action.rawValue).png"))
    }
    var immediate: NSImage?
    thumbnails.request(.clap,subject) { immediate = $0 }
    try check(immediate != nil,"已生成的缩略图直接返回")
    // A new list (the settings window reopened) reads the stills from disk instead of rendering again.
    let reopened = ActionThumbnails(directory:folder,character:c)
    var reread: NSImage?
    let before = Date()
    reopened.request(.jump,subject) { reread = $0 }
    wait(5) { reread != nil }
    try check(reread != nil && Date().timeIntervalSince(before) < 2,"重新打开设置时从磁盘读取缩略图")
    // Rows that scroll away give up their place.
    var cancelled: NSImage?? = .none
    let token = reopened.request(PetAction.allCases.last!,subject) { cancelled = .some($0) }
    reopened.cancel(token)
    try check(cancelled != nil,"滚出视野的行取消请求")
    var imported = Profile(id:"static-\(UUID())",name:"静态")
    imported.mapping = [:]
    var none: NSImage?? = .none
    thumbnails.request(.clap,ActionThumbnails.Subject(imported,library:library)) { none = .some($0) }
    wait(10) { none != nil }
    try check(none == .some(nil),"导入角色的模型不可用时不生成缩略图")
}

private func checkDiagnostics(scratch: URL) throws {
    Logger(subsystem:"local.shiomi-otoha.validation",category:"diagnostics").notice("diagnostics marker 7341")
    let prefs = UserDefaults(suiteName:"local.shiomi-otoha.tests.diagnostics.\(UUID())")!
    let folder = scratch.appendingPathComponent("diagnostics-\(UUID())")
    let library = try Library(directory:folder,defaults:prefs)
    var imported = Profile(id:UUID().uuidString,name:"导入的测试角色")
    imported.pinnedAction = "Clap"
    library.save(imported)
    try FileManager.default.createDirectory(at:library.folder(imported.id),withIntermediateDirectories:true)
    try Data(repeating:7,count:4096).write(to:library.folder(imported.id).appendingPathComponent("model.json"))
    let item = library.wardrobeFolder("original").appendingPathComponent("item-1")
    try FileManager.default.createDirectory(at:item,withIntermediateDirectories:true)
    try Data(#"{"name":"测试外套","slot":"top","overlay":"overlay.png"}"#.utf8).write(to:item.appendingPathComponent("item.json"))
    try Data(repeating:1,count:2048).write(to:item.appendingPathComponent("overlay.png"))
    let preferences: [String:Any] = ["dialogueHistory":Data(repeating:0,count:5000),"greetings":true,"sedentaryMinutes":60,
                                     "hourlyText":"起来走走","recentActions":["Clap","Jump"]]
    let zip = scratch.appendingPathComponent("诊断-\(UUID()).zip")
    var finished = false, failure: Error?
    Diagnostics.export(library:library,preferences:preferences,to:zip) { error in failure = error; finished = true }
    wait(30) { finished }
    try check(finished && failure == nil && FileManager.default.fileExists(atPath:zip.path),"导出诊断包")
    let unpacked = scratch.appendingPathComponent("诊断解压-\(UUID())")
    let unzip = Process()
    unzip.executableURL = URL(fileURLWithPath:"/usr/bin/ditto")
    unzip.arguments = ["-x","-k",zip.path,unpacked.path]
    try unzip.run(); unzip.waitUntilExit()
    let root = unpacked.appendingPathComponent(zip.deletingPathExtension().lastPathComponent)
    func text(_ name: String) throws -> String { try String(contentsOf:root.appendingPathComponent(name),encoding:.utf8) }
    let names = Set((try? FileManager.default.contentsOfDirectory(atPath:root.path)) ?? [])
    try check(names == ["系统信息.txt","日志.txt","偏好设置.txt","角色与服装.txt"],"诊断包包含四个文件")
    let system = try text("系统信息.txt")
    let version = Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "?"
    try check(system.contains("汐见音羽 \(version)（build ") && system.contains("macOS：") && system.contains("机型：Mac")
              && system.contains("屏幕：") && system.contains("最高 "),"系统信息含版本、系统、机型和屏幕刷新率")
    let settings = try text("偏好设置.txt")
    try check(settings.contains("dialogueHistory = <二进制数据，5000 字节>") && settings.contains("greetings = true")
              && settings.contains("sedentaryMinutes = 60") && settings.contains("hourlyText = \"起来走走\"")
              && settings.contains("recentActions = [\"Clap\", \"Jump\"]") && !settings.contains("AAAA"),
              "偏好设置列出键和值，二进制只记大小")
    let imports = try text("角色与服装.txt")
    try check(imports.contains("导入的测试角色（导入角色，") && imports.contains("服装：测试外套（top，")
              && imports.contains("汐见音羽（内置角色）"),"角色与服装只列名字和大小")
    let logs = try text("日志.txt")
    try check(logs.contains("diagnostics marker 7341") && logs.hasPrefix("本进程"),"日志来自本进程")
    try check(Diagnostics.defaultFileName().hasSuffix(".zip") && Diagnostics.sysctl("hw.model")?.isEmpty == false,"默认文件名和机型")
}

private func checkDistractionAndShuffle(scratch: URL) throws {
    // 1. DistractionPolicy: built-in display hides for full-screen, call, or hide-ruled app.
    let builtInFull = DistractionPolicy.evaluate(.init(fullScreenDetected:true))
    try check(builtInFull.hidden && builtInFull.hiddenByAutoRule && !builtInFull.quiet,"内置屏全屏应用时自动隐藏")

    let builtInCall = DistractionPolicy.evaluate(.init(inCall:true))
    try check(builtInCall.hidden && builtInCall.quiet,"内置屏会议/通话时自动隐藏并保持安静")

    let builtInAppHide = DistractionPolicy.evaluate(.init(frontAppRule:.hide))
    try check(builtInAppHide.hidden && !builtInAppHide.quiet,"内置屏命中隐藏规则的应用时自动隐藏")

    let builtInAppQuiet = DistractionPolicy.evaluate(.init(frontAppRule:.quiet))
    try check(!builtInAppQuiet.hidden && builtInAppQuiet.quiet,"命中安静规则的应用时不隐藏但保持安静")

    // 2. External display: never auto-hidden when keepVisibleOnExternalDisplay is enabled.
    let extFull = DistractionPolicy.evaluate(.init(isExternalDisplay:true, fullScreenDetected:true))
    try check(!extFull.hidden && !extFull.hiddenByAutoRule,"外接显示器上全屏不自动隐藏")

    let extCall = DistractionPolicy.evaluate(.init(isExternalDisplay:true, inCall:true))
    try check(!extCall.hidden && extCall.quiet,"外接显示器上开会不隐藏但保持安静")

    let extAppHide = DistractionPolicy.evaluate(.init(isExternalDisplay:true, frontAppRule:.hide))
    try check(!extAppHide.hidden,"外接显示器上指定避让应用不隐藏")

    let extUserHidden = DistractionPolicy.evaluate(.init(userHidden:true, isExternalDisplay:true))
    try check(extUserHidden.hidden && !extUserHidden.hiddenByAutoRule,"手动隐藏在外接显示器上依然生效")

    // 2b. Screen-recording tools (SnipGo, replayd, screencaptureui, etc.) must not trigger call/fullscreen hiding.
    try check(CallProbe.isIgnoredAudioInput(bundleID:"local.snipgo.app", processName:"SnipGo"),"SnipGo 录屏音频采集不触发通话勿扰")
    try check(CallProbe.isIgnoredAudioInput(bundleID:"com.apple.replayd", processName:"replayd"),"ScreenCaptureKit replayd 不触发通话勿扰")
    try check(CallProbe.isIgnoredAudioInput(bundleID:nil, processName:"SnipGo"),"按进程名也能排除 SnipGo 录屏")
    try check(!CallProbe.isIgnoredAudioInput(bundleID:"us.zoom.xos", processName:"zoom.us"),"真实会议应用仍会触发通话勿扰")
    try check(!CallProbe.isIgnoredAudioInput(bundleID:"com.tencent.xinWeChat", processName:"WeChat"),"微信语音通话仍会触发通话勿扰")
    try check(WindowProbe.isIgnoredFullScreenOwner("SnipGo"),"SnipGo 录屏选区/叠加层不触发全屏自动隐藏")
    try check(WindowProbe.isIgnoredFullScreenOwner("screencaptureui"),"系统截屏录屏层不触发全屏自动隐藏")
    try check(!WindowProbe.isIgnoredFullScreenOwner("Keynote"),"正常全屏应用仍会触发自动隐藏")

    // 3. ActionShuffleBag: plays all 170+ actions without repeat, then starts a fresh non-repeating cycle.
    let pool = PetAction.allCases.filter { $0.rawValue != "Breathing_Idle" }
    try check(pool.count >= 170,"动作库包含 170 个以上可自动轮播的动作")
    var bag = ActionShuffleBag()
    var firstCycle = [PetAction]()
    for _ in 0..<pool.count {
        guard let next = bag.next(from:pool) else { throw PetError("随机袋提前为空") }
        firstCycle.append(next)
    }
    try check(Set(firstCycle).count == pool.count,"第一轮随机播放覆盖全部动作且无重复")
    guard let secondStart = bag.next(from:pool) else { throw PetError("第二轮未能开始") }
    try check(secondStart != firstCycle.last,"新一轮首位不与上一轮末尾连续重复")
    var secondCycle = [secondStart]
    for _ in 1..<pool.count {
        guard let next = bag.next(from:pool) else { throw PetError("第二轮随机袋提前为空") }
        secondCycle.append(next)
    }
    try check(Set(secondCycle).count == pool.count,"第二轮随机播放同样覆盖全部动作且无重复")

    // 4. Library persistence for new settings.
    let suite = "local.shiomi-otoha.tests.distraction.\(UUID())"
    let prefs = UserDefaults(suiteName:suite)!
    let folder = scratch.appendingPathComponent("distraction-\(UUID())")
    var library = try Library(directory:folder, defaults:prefs)
    try check(library.keepVisibleOnExternalDisplay && library.musicDance && library.musicBeatSync && library.musicEffects,"新开关默认值正确")
    library.keepVisibleOnExternalDisplay = false
    library.musicDance = false
    library.musicBeatSync = false
    library.musicEffects = false
    library.setAppRule(AppRule(bundleID:"com.cclian.Evoto", name:"Evoto", mode:.hide))
    library.setAppRule(AppRule(bundleID:"com.youku.mac", name:"优酷", mode:.quiet))
    library = try Library(directory:folder, defaults:prefs)
    try check(!library.keepVisibleOnExternalDisplay && !library.musicDance && !library.musicBeatSync && !library.musicEffects,"新开关重启后保留")
    try check(NetEaseMusicWatcher.matchesNetEaseBundleID("com.netease.163music"),"网易云主进程 BundleID 匹配")
    try check(NetEaseMusicWatcher.matchesNetEaseBundleID("com.netease.163music.helper"),"网易云 Helper 子进程 BundleID 匹配")
    try check(!NetEaseMusicWatcher.matchesNetEaseBundleID("com.apple.Music"),"其他音乐软件 BundleID 不误匹配")
    try check(NetEaseMusicWatcher.matchAudioSource(bundleID:"com.apple.Music", processName:"Music", mode:.auto)?.name == "Apple Music","自动模式支持 Apple Music")
    try check(NetEaseMusicWatcher.matchAudioSource(bundleID:"com.spotify.client", processName:"Spotify", mode:.auto)?.name == "Spotify","自动模式支持 Spotify")
    try check(NetEaseMusicWatcher.matchAudioSource(bundleID:"com.tencent.QQMusicMac", processName:"QQMusic", mode:.qqMusic)?.name == "QQ音乐","QQ 音乐模式匹配")
    try check(NetEaseMusicWatcher.matchAudioSource(bundleID:"com.google.Chrome", processName:"Google Chrome", mode:.auto)?.name == "Chrome","自动模式支持浏览器音频")
    try check(SceneLighting.resolve(mode:.morning) != SceneLighting.resolve(mode:.nightLamp),"清晨暖光与深夜台灯光参数区分明显")
    var stats = CompanionStats()
    _ = stats.recordToday()
    stats.addMusic(seconds: 35 * 60)
    stats.recordTaskCompleted(); stats.recordTaskCompleted(); stats.recordTaskCompleted()
    stats.recordPhotoTaken()
    let unlocked = CompanionMilestone.unlockedAccessories(for: stats)
    try check(unlocked.contains(.musicHeadphones) && unlocked.contains(.starHairclip) && unlocked.contains(.coolSunglasses),"里程碑解锁对应内置饰品")
    let presetsBefore = library.outfitPresets(for: "original")
    try check(presetsBefore.count >= 2,"默认包含校服与休闲牛仔套装预设")
    let savedPreset = library.saveOutfitPreset(name: "舞台装", outfit: Outfit(accessories: [BuiltinAccessory.musicHeadphones.rawValue]), profile: "original")
    try check(library.outfitPresets(for: "original").contains(where: { $0.id == savedPreset.id }),"自定义套装预设可保存")
    library.deleteOutfitPreset(id: savedPreset.id, profile: "original")
    try check(!library.outfitPresets(for: "original").contains(where: { $0.id == savedPreset.id }),"自定义套装预设可删除")
    try check(library.appRule(for:"com.cclian.Evoto") == .hide && library.appRule(for:"com.youku.mac") == .quiet,"应用规则重启后保留")
    library.removeAppRule(bundleID:"com.cclian.Evoto")
    try check(library.appRule(for:"com.cclian.Evoto") == nil && library.appRules.count == 1,"可以移除应用规则")
    prefs.removePersistentDomain(forName:suite)
}

private func checkMusicBeatTracker() throws {
    // Feed synthetic 120 BPM impulses (every 0.50 s) at 50 Hz energy windows.
    var tracker = MusicBeatTracker()
    for step in 0..<400 {
        let t = Double(step) * 0.02
        let isBeat = (step % 25 == 0)
        tracker.feedEnergy(bass: isBeat ? 0.25 : 0.02, full: isBeat ? 0.30 : 0.05, at: t)
    }
    try check(abs(tracker.bpm - 120.0) < 6.0,"120 BPM 合成节拍识别准确（实测 \(tracker.bpm)）")
    try check(tracker.tempoScale > 1.0 && tracker.tempoScale <= MusicBeatTracker.maxScale,"120 BPM 对应舞速略快于基准")

    // Feed synthetic 90 BPM impulses (every 0.667 s).
    tracker.reset()
    var t = 0.0
    var nextBeat = 0.0
    for _ in 0..<450 {
        let hit = t >= nextBeat - 0.005
        if hit { nextBeat += 60.0 / 90.0 }
        tracker.feedEnergy(bass: hit ? 0.25 : 0.02, full: hit ? 0.30 : 0.05, at: t)
        t += 0.02
    }
    try check(abs(tracker.bpm - 90.0) < 6.0,"90 BPM 合成节拍识别准确（实测 \(tracker.bpm)）")
    try check(tracker.tempoScale < 0.92 && tracker.tempoScale >= MusicBeatTracker.minScale,"90 BPM 对应舞速放慢")
}
