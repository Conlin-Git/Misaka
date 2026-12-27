import AppKit
import Carbon.HIToolbox
import OSLog
import SwiftUI
import SQLite3

/// Waits on the main run loop until `done` or the deadline.
private func wait(_ seconds: Double, until done: () -> Bool) {
    let deadline = Date().addingTimeInterval(seconds)
    while !done() && Date() < deadline { RunLoop.current.run(until:Date().addingTimeInterval(0.01)) }
}

/// Global shortcuts, favourites and recent plays, action stills and the diagnostics zip.
func checkOptimizations(_ character: Character, scratch: URL) throws {
    let folder = scratch.appendingPathComponent(UUID().uuidString)
    let suite = "local.otoha.optimizations." + UUID().uuidString
    let defaults = UserDefaults(suiteName:suite)!
    defer { defaults.removePersistentDomain(forName:suite); try? FileManager.default.removeItem(at:folder) }
    try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
    let url = folder.appendingPathComponent("tasks.sqlite")
    let hooks = HookSettings.claude(home:folder)
    try FileManager.default.createDirectory(at:hooks.file.deletingLastPathComponent(),withIntermediateDirectories:true)
    let original = #"{"theme":"dark","hooks":{"Stop":[{"hooks":[{"type":"command","command":"echo preserved"}]}]}}"#
    try Data(original.utf8).write(to:hooks.file)
    try hooks.setEnabled(true)
    let installed = try Data(contentsOf:hooks.file)
    try hooks.setEnabled(true)
    try check(try hooks.installed().count == 3 && Data(contentsOf:hooks.file) == installed,"Claude 通知幂等安装")
    try hooks.setEnabled(false)
    let restored = try JSONSerialization.jsonObject(with:Data(contentsOf:hooks.file)) as! NSDictionary
    try check(restored.isEqual(try JSONSerialization.jsonObject(with:Data(original.utf8))),"移除时保留其他 Claude 设置")
    try Data("{".utf8).write(to:hooks.file)
    var rejected = false
    do { try hooks.setEnabled(true) } catch { rejected = true }
    try check(try rejected && Data(contentsOf:hooks.file) == Data("{".utf8),"保留损坏配置")
    let broken = Data("bad data, preserve for recovery".utf8)
    try broken.write(to:url)
    let library = try Library(directory:folder,defaults:defaults)
    guard let backup = library.database.backup else { throw PetError("未备份损坏的数据库") }
    try check(try Data(contentsOf:backup) == broken && library.tasks.isEmpty,"坏库原样备份")
    let now = Date()
    let quick = PetTask.quickEntry("15分钟后开会",now:now)
    try check(quick?.title == "开会" && quick?.due == now.addingTimeInterval(900),"相对时间待办")
    let timed = PetTask.quickEntry("18:30 取快递",now:now)
    try check(timed?.title == "取快递" && timed?.due == ReminderPlan(hour:18,minute:30).nextDate(after:now) &&
              PetTask.quickEntry("24:01 越界") == nil && PetTask.quickEntry("购物")?.due == nil,"时分待办及非法时间")
    var calendar = Calendar(identifier:.gregorian); calendar.timeZone = TimeZone(identifier:"Asia/Shanghai")!
    let noon = calendar.date(from:DateComponents(year:2026,month:12,day:22,hour:14,minute:30))!
    func due(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date { calendar.date(from:DateComponents(year:2026,month:12,day:day,hour:hour,minute:minute))! }
    for (text,title,time) in [("15 分钟后 开会","开会",due(22,14,45)),("1小时后开会","开会",due(22,15,30)),("半小时后开会","开会",due(22,15)),
                              ("1个半小时后开会","开会",due(22,16)),("明天9:00开会","开会",due(23,9)),("下午3点开会","开会",due(22,15)),
                              ("下午3点半开会","开会",due(22,15,30)),("明天晚上8点看电影","看电影",due(23,20)),("晚上12点睡觉","睡觉",due(23,0)),
                              ("上午9点开会","开会",due(23,9))] {
        let entry = PetTask.quickEntry(text,now:noon,calendar:calendar)
        try check(entry?.title == title && entry?.due == time,"快速待办时间 "+text)
    }
    for text in ["3点开会","下午3点前交报告","下午3点到5点值班","明天开会"] {
        let entry = PetTask.quickEntry(text,now:noon,calendar:calendar)
        try check(entry?.title == text && entry?.due == nil,"没有明确时刻时保留原文 "+text)
    }
    try check(PetTask.quickEntry("今天9:00开会",now:noon,calendar:calendar) == nil,"已过去的时间需要重填")
    try check(library.companionStats.monthlyCaption().contains("本月相伴 1 天"),"本月陪伴天数")
    library.life.routineOffset = 2
    try check(library.life.routineDate(now) == now.addingTimeInterval(7200),"早起作息")
    var task = PetTask(title:"检查项目",due:now)
    task.delivered = true
    try check(library.set(task),"重建后可写入")
    var db: OpaquePointer?
    try check(sqlite3_open(url.path,&db) == SQLITE_OK,"打开模拟库")
    try check(sqlite3_exec(db,"INSERT INTO tasks VALUES('bad',X'FFFF')",nil,nil,nil) == SQLITE_OK,"插入坏记录")
    sqlite3_close(db)
    try check(try library.database.load() == [task],"坏记录不影响其他待办")
    var deferred = DeferredReminders()
    deferred.enqueue([task,task],calendar:"周会")
    let notice = deferred.take(current:library.tasks)
    try check(notice?.0 == [task] && notice?.1.contains("周会") == true && deferred.take(current:library.tasks) == nil,"汇总只补发一次")
    deferred.enqueue([task])
    try check(library.snooze(task,minutes:10,now:now) && !library.snooze(task,minutes:10,now:now),"稍后提醒防重复")
    try check(deferred.take(current:library.tasks) == nil && library.tasks.first?.due == now.addingTimeInterval(600),"已改期不补发")
    var unseen = UnseenReminders()
    unseen.expired(task,idle:3)
    try check(unseen.update(idle:0).isEmpty,"气泡显示期间有操作，视为已看到")
    unseen.expired(task,idle:20)
    try check(unseen.update(idle:21).isEmpty && unseen.update(idle:0).isEmpty,"只是短暂停手，不重复提醒")
    unseen.expired(task,idle:20)
    try check(unseen.update(idle:300).isEmpty && unseen.update(idle:0) == [task] && unseen.update(idle:0).isEmpty,"离开期间的提醒回来后补发一次")
    let renamed = scratch.appendingPathComponent("renamed-\(UUID())")
    let renameSuite = "local.shiomi-otoha.tests.rename.\(UUID())"
    let names = UserDefaults(suiteName:renameSuite)!
    defer { names.removePersistentDomain(forName:renameSuite) }
    var old = Profile(id:"original",name:"御坂美琴"); old.yaw = 0.5
    names.set(try JSONEncoder().encode([old,Profile(id:"imported",name:"御坂美琴")]),forKey:"profiles")
    let after = try Library(directory:renamed,defaults:names)
    try check(after.profile("original").name == "汐见音羽" && after.profile("original").yaw == 0.5 &&
              after.profile("imported").name == "御坂美琴","内置角色旧名迁移，导入角色不变")
    try check(library.profile("original").outfit == nil && after.profile("original").outfit == nil &&
              after.profile("imported").outfit == nil,"未选择服装时保留默认穿搭")
    let presets = after.outfitPresets(for:"original")
    guard let casual = presets.first(where:{ $0.id == "preset-casual" }) else { throw PetError("缺少牛仔套装") }
    try check(casual.outfit == Outfit(worn:["top":BuiltinClothing.tee,"bottom":BuiltinClothing.jeans,
                                           "shoes":BuiltinClothing.maryJanes]),"休闲牛仔保留原白 T、牛仔裤和玛丽珍鞋")
    var dressed = after.profile("original")
    dressed.outfit = casual.outfit
    after.save(dressed)
    try check(try Library(directory:renamed,defaults:names).profile("original").outfit == casual.outfit,"原有牛仔套装重启后保留")
    let fallback = Outfit(worn:["top":BuiltinClothing.tee,"legwear":BuiltinClothing.socks,
                                "shoes":BuiltinClothing.sneakers],accessories:["hairclip"])
    var retired = fallback
    retired.worn["bottom"] = "otoha-yoga-leggings"
    dressed.outfit = retired
    after.save(dressed)
    let saved = after.saveOutfitPreset(name:"我的搭配",outfit:retired,profile:"original")
    after.musicOutfitPresetID = "preset-yoga"
    let migrated = try Library(directory:renamed,defaults:names)
    try check(migrated.profile("original").outfit == fallback &&
              migrated.outfitPresets(for:"original").first(where:{ $0.id == saved.id })?.outfit == fallback,
              "旧穿搭和自定义套装仅还原下装，保留白 T、袜子、运动鞋和饰品")
    try check(!presets.contains { $0.id == "preset-yoga" } &&
              migrated.musicOutfitPresetID.isEmpty && names.string(forKey:"musicOutfitPresetID") == nil,
              "下架的伴舞套装回退到保持当前穿搭")
    migrated.musicOutfitPresetID = saved.id
    try check(try Library(directory:renamed,defaults:names).musicOutfitPresetID == saved.id,"自定义伴舞套装不受影响")
    try check(!migrated.wardrobe("original").contains { $0.id == Outfit.retiredBottom } &&
              ["yoga.mesh","yoga.jpg"].allSatisfy { !FileManager.default.fileExists(atPath:BuiltinClothing.folder.appendingPathComponent($0).path) },
              "已移除的裤装不在衣橱和资源包中")
    let reminder = Reminders(library)
    var count = 0
    reminder.onFire = { tasks,_ in count += tasks.count }
    reminder.fire(now:now.addingTimeInterval(599))
    try check(count == 0,"稍后提醒不会提前")
    reminder.fire(now:now.addingTimeInterval(600))
    reminder.fire(now:now.addingTimeInterval(601))
    try check(count == 1,"稍后提醒准时且去重")
    let plan = ReminderPlan(hour:9,minute:0,weekdays:[2])
    var weekly = PetTask(title:"周例会",due:now)
    weekly.reminder = plan
    reminder.shouldPresentBanner = { true }
    try check(library.set(weekly),"设定周提醒")
    reminder.fire(now:now)
    guard let fired = library.tasks.first(where:{ $0.id == weekly.id }) else { throw PetError("周提醒丢失") }
    try check(count == 2 && fired.due == plan.nextDate(after:now) && library.snooze(fired,minutes:10,now:now),"周提醒稍后再响")
    let later = now.addingTimeInterval(600)
    reminder.fire(now:later)
    reminder.fire(now:later)
    let next = library.tasks.first(where:{ $0.id == weekly.id })
    try check(count == 3 && next?.snoozed == nil && next?.due == plan.nextDate(after:later) && next?.reminderPending == true,"稍后提醒结束恢复周计划")
    let editor = Studio(library:library,character:character,tab:0)
    try check(!editor.hasUnsavedChanges,"打开草稿已同步")
    let variant = library.wardrobeFolder("original").appendingPathComponent("old-variant")
    try FileManager.default.createDirectory(at:variant,withIntermediateDirectories:true)
    let spec = WardrobeItem.Spec(name:"旧版改色",slot:.bottom,tint:"#5588CC",pattern:Outfit.retiredBottom)
    let file = variant.appendingPathComponent("item.json")
    try JSONEncoder().encode(spec).write(to:file)
    editor.reloadWardrobe()
    editor.draft.outfit = Outfit(worn:["bottom":variant.lastPathComponent,"shoes":BuiltinClothing.sneakers])
    try check(!editor.wardrobe.contains { $0.id == variant.lastPathComponent } &&
              editor.worn(.bottom) == nil && editor.worn(.shoes) == BuiltinClothing.sneakers &&
              FileManager.default.fileExists(atPath:file.path),"失效的改色版型显示为原样，保留文件及其他衣物")
    editor.revert()
    editor.draft.slots = Profile.paddedSlots([])
    try check(editor.hasUnsavedChanges,"清空轮播标记草稿")
    editor.revert()
    try check(!editor.hasUnsavedChanges,"草稿还原")
    editor.onApply = { p,_ in library.save(p) }
    editor.draft.yaw = 0.35
    editor.apply()
    try check(!editor.hasUnsavedChanges && editor.preview != nil,"应用后预览保留")
    let swatch = folder.appendingPathComponent("swatch.png")
    let square = CGContext(data:nil,width:64,height:64,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpace(name:CGColorSpace.sRGB)!,
                           bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
    square.setFillColor(CGColor(srgbRed:1,green:1,blue:1,alpha:1)); square.fill(CGRect(x:0,y:0,width:64,height:64))
    try OutfitPainter.writePNG(square.makeImage()!,to:swatch)
    let garment = try library.importWardrobe(swatch,as:.mask(.top),profile:"original")
    func tint() -> String? { library.wardrobe("original").first { $0.id == garment.id }?.spec.tint }
    editor.reloadWardrobe()
    var edited = garment; edited.spec.tint = "#336699"
    editor.update(edited)
    try check(editor.hasUnsavedChanges && tint() == nil,"服饰微调先留在草稿")
    editor.reloadWardrobe()
    try check(editor.wardrobe.first { $0.id == garment.id }?.spec.tint == "#336699","刷新列表保留未应用的微调")
    editor.update(garment)
    try check(!editor.hasUnsavedChanges,"手动改回原值后没有未应用的更改")
    editor.update(edited); editor.revert()
    try check(!editor.hasUnsavedChanges && tint() == nil && editor.wardrobe.first { $0.id == garment.id }?.spec.tint == nil,"还原撤回服饰微调")
    editor.update(edited); editor.apply()
    try check(!editor.hasUnsavedChanges && tint() == "#336699","应用后保存服饰微调")
    try check(Earwear.detect("Sony WH-1000XM5") != nil && Earwear.detect("Bose Speaker",bluetoothOutput:true) == nil &&
              Earwear.detect("BT-01",bluetoothOutput:true) != nil,"蓝牙输出与音箱过滤")
    let stage = PetView(character:Character(sharing:character))
    try check(stage.player.character.bodyGeometry === character.bodyGeometry && stage.player.character.head !== character.head,"工坊共享原始网格，骨骼独立")
    stage.preview = true
    try checkTextures(character)
    var config = PostcardConfig()
    let png = folder.appendingPathComponent("preview.png")
    try PostcardRenderer.export4K(from:stage,config:config,to:png)
    let image = OutfitPainter.image(png)
    try check(image?.width == Int(config.aspect.pixelSize.width) && image?.height == Int(config.aspect.pixelSize.height),"明信片原尺寸导出")
    config.background = .transparent
    config.showPostmark = false; config.showSignature = false; config.caption = ""; config.dateStamp = ""
    let clear = CGContext(data:nil,width:64,height:64,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpace(name:CGColorSpace.sRGB)!,
                          bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
    guard let framed = PostcardRenderer.composePostcard(characterImage:clear,size:CGSize(width:400,height:400),config:config),
          let probe = CGContext(data:nil,width:400,height:400,bitsPerComponent:8,bytesPerRow:1600,space:CGColorSpace(name:CGColorSpace.sRGB)!,
                                bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else { throw PetError("透明明信片合成失败") }
    probe.draw(framed,in:CGRect(x:0,y:0,width:400,height:400))
    let shades = probe.data!.assumingMemoryBound(to:UInt8.self)
    func alpha(_ x: Int, _ y: Int) -> UInt8 { shades[y*1600+x*4+3] }
    try check(alpha(3,200) == 255 && alpha(200,60) == 0 && alpha(60,340) == 0,"透明背景只保留相框边缘")
    config.background = .custom
    try check(PostcardRenderer.composePostcard(characterImage:image!,size:config.aspect.previewSize,config:config) == nil,"无效背景不会静默替换")
    print("优化回归通过，覆盖坏库、单条坏记录、补发、稍后提醒、草稿、蓝牙识别与 4K 导出。")
}

/// The desktop shares half-size maps, one per file; only the postcard stage uses the 4K originals.
private func checkTextures(_ character: Character) throws {
    func maps(_ view: PetView) -> [ObjectIdentifier:CGImage] {
        var found = [ObjectIdentifier:CGImage]()
        view.scene?.rootNode.enumerateHierarchy { node,_ in
            for material in node.geometry?.materials ?? [] {
                for property in [material.diffuse,material.multiply,material.normal,material.specular,material.emission] {
                    guard let contents = property.contents, CFGetTypeID(contents as CFTypeRef) == CGImage.typeID else { continue }
                    let image = contents as! CGImage
                    found[ObjectIdentifier(image)] = image
                }
            }
        }
        return found
    }
    func dressed(_ originals: OriginalMaps?, bottom: String?) throws -> [CGImage] {
        let view = PetView(character:Character(sharing:character,originals:originals),originals:originals)
        view.preview = true
        view.show(nil,profile:.original)
        var outfit = Outfit()
        if let bottom { outfit.worn[WardrobeSlot.bottom.rawValue] = bottom }
        view.dress(outfit,items:BuiltinClothing.items)
        wait(10) { view.outfitSettled }
        try check(view.outfitSettled,"贴图检查穿搭完成")
        return Array(maps(view).values)
    }
    let jeans = BuiltinClothing.denimSet.first { $0.spec.slot == .bottom }?.id
    for bottom in [nil,jeans] {
        let desktop = try dressed(nil,bottom:bottom), stage = try dressed(OriginalMaps(),bottom:bottom), again = try dressed(nil,bottom:bottom)
        try check(!desktop.isEmpty && desktop.allSatisfy { $0.width <= OutfitPainter.desktopWidth },"桌面贴图不超过 2K")
        try check(Set(desktop.map(ObjectIdentifier.init)) == Set(again.map(ObjectIdentifier.init)),"多个视图共用同一份贴图")
        let files = desktop.compactMap(OutfitPainter.bundledFile)
        try check(Set(files).count == files.count,"同一贴图文件只加载一份")
        try check(stage.filter { $0.width == 4096 }.count == (bottom == nil ? 0 : 4) && stage.count == desktop.count,"明信片工坊保留 4K 贴图")
    }
}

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
    for browser in ["com.google.Chrome.helper", "com.apple.Safari", "org.mozilla.firefox", "com.microsoft.edgemac", "company.thebrowser.browser"] {
        try check(NetEaseMusicWatcher.requiresRhythm(bundleID:browser, mode:.auto),"浏览器自动伴舞需确认节拍：" + browser)
        try check(!NetEaseMusicWatcher.requiresRhythm(bundleID:browser, mode:.anyAudio),"任意出声应用不筛选浏览器节拍")
    }
    try check(!NetEaseMusicWatcher.requiresRhythm(bundleID:"com.netease.163music.helper", mode:.auto),"专用播放器直接跟随")
    try check(SceneLighting.resolve(mode:.morning) != SceneLighting.resolve(mode:.nightLamp),"清晨暖光与深夜台灯光参数区分明显")
    var stats = CompanionStats()
    _ = stats.recordToday()
    stats.addMusic(seconds: 35 * 60)
    stats.recordTaskCompleted(); stats.recordTaskCompleted(); stats.recordTaskCompleted()
    stats.recordPhotoTaken()
    let unlocked = CompanionMilestone.unlockedAccessories(for: stats)
    try check(unlocked.contains(.musicHeadphones) && unlocked.contains(.starHairclip) && unlocked.contains(.coolSunglasses),"里程碑解锁对应内置饰品")
    let presetsBefore = library.outfitPresets(for: "original")
    try check(presetsBefore.filter(\.isBuiltin).map(\.id) == ["preset-school","preset-casual","preset-lounge"] &&
              !library.outfitPresets(for:"custom").contains(where:\.isBuiltin),
              "音羽提供校服、休闲牛仔和居家睡衣，导入角色保留自己的衣橱")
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
    var browser = MusicBeatTracker()
    for step in 0..<300 {
        let level = (100..<115).contains(step) ? 0.2 : 0.0
        let time = Double(step) * 0.02
        browser.feedEnergy(bass:level, full:level, at:time)
        try check(!browser.hasSustainedRhythm(at:time),"静音和短提示音不触发伴舞")
    }
    browser.reset()
    for step in 0..<300 {
        let hit = [20, 37, 83, 108, 146, 198, 215, 257, 288].contains(step)
        let time = Double(step) * 0.02
        browser.feedEnergy(bass:hit ? 0.25 : 0.02, full:hit ? 0.3 : 0.05, at:time)
        try check(!browser.hasSustainedRhythm(at:time),"不规则脉冲不能仅凭 BPM 触发伴舞")
    }
    try check(browser.bpm > 0,"不规则脉冲样本已产生 BPM 估计")

    // Feed synthetic 120 BPM impulses (every 0.50 s) at 50 Hz energy windows.
    var tracker = MusicBeatTracker()
    for step in 0..<400 {
        let t = Double(step) * 0.02
        let isBeat = (step % 25 == 0)
        tracker.feedEnergy(bass: isBeat ? 0.25 : 0.02, full: isBeat ? 0.30 : 0.05, at: t)
        if t < 1.8 { try check(!tracker.hasSustainedRhythm(at:t),"短暂节拍先等待确认") }
    }
    try check(abs(tracker.bpm - 120.0) < 6.0,"120 BPM 合成节拍识别准确（实测 \(tracker.bpm)）")
    try check(tracker.tempoScale > 1.0 && tracker.tempoScale <= MusicBeatTracker.maxScale,"120 BPM 对应舞速略快于基准")
    try check(tracker.hasSustainedRhythm(at:8),"网页持续播放 120 BPM 可伴舞")
    tracker.feedEnergy(bass:0, full:0, at:9)
    try check(!tracker.hasSustainedRhythm(at:9),"静音后不沿用旧节拍")
    tracker.feedEnergy(bass:0.25, full:0.3, at:9.1)
    try check(!tracker.hasSustainedRhythm(at:9.1),"短暂停顿后单次提示音不能重启伴舞")

    // Feed synthetic 90 BPM impulses (every 0.667 s).
    tracker.reset()
    try check(!tracker.hasSustainedRhythm(at:9.1),"切换音频源清空节拍")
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
    try check(tracker.hasSustainedRhythm(at:t),"网页持续播放 90 BPM 可伴舞")
}

func checkCodexCompanion(_ character: Character, scratch: URL) throws {
    let folder = scratch.appendingPathComponent("codex-\(UUID())")
    let config = CodexHooks(home:folder,relay:CodexHooks.current.relay)
    let suite = "local.shiomi-otoha.codex-tests."+UUID().uuidString
    let prefs = UserDefaults(suiteName:suite)!
    defer { prefs.removePersistentDomain(forName:suite); try? FileManager.default.removeItem(at:folder) }
    prefs.set("feet",forKey:"codex.overlayDock")
    prefs.set(false,forKey:"codex.cards")
    prefs.set(false,forKey:"codex.bubbles")
    prefs.set(false,forKey:"codex.previews")
    let companion = CodexCompanion(defaults:prefs,config:config)
    companion.refresh()
    try check(companion.dock == .off && !companion.enabled && !FileManager.default.fileExists(atPath:folder.path),
              "旧版单独跟随不会自动开启消息预览或写入 Hooks")
    try checkLocalFeed(scratch)
    try checkCodexGeometry(scratch)
    try checkCodexDrop(character)
    let thread = UUID(), turn = UUID()
    func shortcut(_ raw:String) throws {
        guard let url = URL(string:"otoha://codex/"+raw), case let .codex(command) = PetCommand.parse(url)
        else { throw PetError("快捷指令未识别 "+raw) }
        companion.perform(command)
    }
    companion.realign = false
    try shortcut("align")
    try check(!companion.realign && companion.dock == .off,"快捷指令不能开启已关闭的跟随")
    try shortcut("start")
    try check(!companion.enabled && companion.activities.first?.event == .start &&
              !FileManager.default.fileExists(atPath:folder.path),"链接事件无需接入，且不会安装 Hooks")
    companion.setEnabled(true)
    let restoredSwitch = CodexCompanion(defaults:prefs,config:config)
    try check(companion.dock == .feet && restoredSwitch.enabled && restoredSwitch.dock == .feet &&
              companion.installed == Set(CodexHook.allCases),"单次接入启用浮栏与全部通知，重启后保持")
    companion.dockPreference = .side
    try check(CodexCompanion(defaults:prefs,config:config).dock == .side,"侧边浮栏持久化")
    companion.dockPreference = .off
    try check(companion.enabled && companion.dock == .off,"停止跟随仍可接收消息")
    companion.dockPreference = .feet
    try checkCodexSettling(companion)
    companion.realign = false
    try shortcut("align")
    try check(companion.realign,"接入后快捷指令可重新对齐")
    try shortcut("start?thread=\(thread.uuidString)&title=Build%201")
    try shortcut("review")
    try check(companion.activities.map(\.summary) == ["Codex · 等待检查", "Build 1 · 开始处理"],"菜单保留双会话任务摘要")
    let panel = NSHostingView(rootView:CodexSettings(codex:companion).frame(width:540))
    panel.layoutSubtreeIfNeeded()
    try check(panel.fittingSize.height>0,"独立接入设置能够渲染")
    try check(companion.activities.count == 2 && companion.activities[1].title == "Build 1" &&
              companion.activities[1].link?.absoluteString == "codex://threads/"+thread.uuidString.lowercased(),"独立会话与回跳链接")
    try check(PetCommand.parse(URL(string:"otoha://codex/start?thread=bad")!) == nil &&
              PetCommand.parse(URL(string:"otoha://codex/install")!) == nil,"链接不能修改接入配置或嵌入任意跳转")
    try shortcut("pause")
    try shortcut("done")
    try check(companion.paused && companion.activities.isEmpty,"暂停清空且忽略消息")
    try shortcut("resume")
    for event in CodexEvent.allCases {
        try shortcut(event.rawValue)
        try character.prepare(event.action)
        try check(companion.activities.first?.event == event && character.duration(event.action)>0,"可用动作 "+event.rawValue)
    }
    try check(CodexEvent.question.action.rawValue == "Hand_Raising" && CodexEvent.question.needsAttention &&
              CodexEvent.working.mood == .focused && CodexEvent.done.mood == .delighted &&
              CodexEvent.failed.mood == .angry && Set(CodexEvent.allCases.map(\.line)).count == CodexEvent.allCases.count,
              "各状态使用对应气泡、动作与表情")
    let newTurn = UUID()
    companion.receive(.start,thread:thread,turn:newTurn)
    companion.receive(.resumed,thread:thread,turn:newTurn)
    companion.receive(.stop,thread:thread,turn:turn)
    try check(companion.activities.first?.event == .working,"首次工具调用后显示处理中，旧回合不能结束新回合")
    try shortcut("clear")
    try check(companion.issue == nil && companion.activities.isEmpty,"清空后保持接入")
    let initial = try Data(contentsOf:config.file)
    companion.setEnabled(true)
    try check(try Data(contentsOf:config.file) == initial,"重复接入不追加相同命令")
    let existing = #"{"hooks":{"SessionStart":[],"Stop":[{"hooks":[{"type":"command","command":"echo preserved"}]}]},"custom":true}"#
    try Data(existing.utf8).write(to:config.file)
    companion.refresh()
    try check(companion.issue != nil && companion.installed.isEmpty,"外部删除命令后显示修复提示")
    companion.setEnabled(true)
    try check(companion.issue == nil && companion.installed == Set(CodexHook.allCases),"接入全部 Codex 事件")
    let parsed = try JSONSerialization.jsonObject(with:Data(contentsOf:config.file)) as! [String:Any]
    let hooks = parsed["hooks"] as! [String:[[String:Any]]]
    var events: [CodexEvent] = []
    companion.onEvent = { card,_ in events.append(card.event) }
    for hook in [CodexHook.start,.waiting,.resumed,.stop,.start,.interrupted] {
        let handlers = hooks[hook.rawValue]?.last?["hooks"] as? [[String:Any]]
        let handler = handlers?.first
        let command = handler?["command"] as? String
        try check(handler?["async"] as? Bool == true && command?.hasSuffix("otoha-codex'") == true,"后台通知")
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath:"/bin/sh")
        process.arguments = ["-c",command!]
        process.standardInput = pipe
        let payload = ["session_id":thread.uuidString,"turn_id":turn.uuidString,
                       "hook_event_name":hook.rawValue,"prompt":"private","last_assistant_message":"private"]
        try process.run()
        pipe.fileHandleForWriting.write(try JSONSerialization.data(withJSONObject:payload))
        pipe.fileHandleForWriting.closeFile()
        process.waitUntilExit()
        wait(2) { events.last == hook.event }
        try check(process.terminationStatus == 0 && events.last == hook.event && companion.activities.first?.thread == thread &&
                  !companion.activities[0].summary.contains("private"),"Codex 事件送达 "+hook.rawValue)
    }
    companion.receive(.resumed,thread:thread,turn:turn)
    companion.receive(.stop,thread:thread,turn:UUID())
    try check(events == [.start,.waiting,.working,.done,.start,.interrupted],"迟到的事件不会覆盖结束状态")
    var disconnected = false
    companion.onDisconnect = { disconnected = true }
    companion.setEnabled(false)
    try check(disconnected && companion.dock == .off && !CodexCompanion(defaults:prefs,config:config).enabled,
              "关闭时取消跟随、撤回气泡，重启后维持关闭")
    let restored = try JSONSerialization.jsonObject(with:Data(contentsOf:config.file)) as! NSDictionary
    try check(restored.isEqual(try JSONSerialization.jsonObject(with:Data(existing.utf8))) && companion.installed.isEmpty &&
              !companion.enabled && companion.activities.isEmpty,"停用仅删除本应用的条目")
    for invalid in ["{",#"{"hooks":{"Stop":42}}"#] {
        try Data(invalid.utf8).write(to:config.file)
        companion.setEnabled(true)
        let untouched = try Data(contentsOf:config.file)
        try check(companion.issue != nil && untouched == Data(invalid.utf8),"异常配置原样保留")
    }
    try initial.write(to:config.file)
    companion.refresh()
    try check(companion.installed == Set(CodexHook.allCases) && companion.issue == nil,"配置恢复后重新接收")
    try Data("{".utf8).write(to:config.file)
    companion.setEnabled(false)
    try check(!companion.enabled && companion.issue != nil,"配置被外部改坏也能立即关闭接收")
    let relaunched = CodexCompanion(defaults:prefs,config:config)
    try check(!relaunched.enabled && relaunched.issue != nil,"未清理的命令在重启后仍有提示")
    try initial.write(to:config.file)
    relaunched.setEnabled(false)
    try check(relaunched.issue == nil && (try config.installed()).isEmpty,"修复后可重试清理")
    print("Codex 通过：一键接入与断开、快捷指令、5 种自动通知、挂起与恢复、独立会话、配置保护。")
}

/// Use PetView's actual press/drag/release state without moving a running Codex window.
private func checkCodexDrop(_ character: Character) throws {
    let view = PetView(character:Character(sharing:character))
    let panel = NSPanel(contentRect:CGRect(x:200,y:140,width:220,height:240),
                        styleMask:.borderless,backing:.buffered,defer:false)
    panel.contentView = view
    defer { panel.contentView = nil }
    let screen = CGRect(x:0,y:0,width:1920,height:1080)
    var targets: [CGPoint] = []
    func update() {
        if CodexDock.feet.canFollow(dragging:view.movedWindow),
           let point = CodexDock.feet.target(pet:panel.frame,visible:screen,primaryTop:1080) {
            targets.append(point)
        }
    }
    view.onMoved = { _ in
        // Simulate the resize performed on release after a display change.
        panel.setFrame(CGRect(x:470,y:320,width:256,height:279),display:false)
        update()
    }
    view.beginDrag(at:NSPoint(x:250,y:240),time:0,secondary:false)
    for i in 1...120 {
        view.drag(to:NSPoint(x:250+i*6,y:240+i))
        update()
    }
    for _ in 0..<60 { update() } // Held still, button still down.
    try check(targets.isEmpty && CodexDock.side.canFollow(dragging:view.movedWindow),
              "连续拖动及按住停顿都不移动脚下原生条，侧边仍可跟随")
    view.mouseUp(with:NSEvent.mouseEvent(with:.leftMouseUp,location:.zero,modifierFlags:[],timestamp:3,
                 windowNumber:panel.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:0)!)
    try check(targets == [CGPoint(x:542,y:748)] && !CodexDock.off.canFollow(dragging:false),
              "仅松手后按最终尺寸和落点定位脚下原生条")
    print("原生脚下条通过：120 次拖动和按住停顿期间无移动目标，松手后只产生最终落点。")
}

private func checkCodexSettling(_ codex: CodexCompanion) throws {
    var requests: [CGPoint] = []
    let follower = CodexOverlayFollower { target,verify,_ in
        DispatchQueue.main.async { requests.append(target) }
        // Previously a transient mismatch on verification could cause a second AX write.
        return verify ? .rejected : .attached
    }
    let screen = CGRect(x:0,y:0,width:1920,height:1080)
    let start = ProcessInfo.processInfo.systemUptime
    func sample(_ seconds: Double,_ x: CGFloat) {
        follower.tick(codex,pet:CGRect(x:x,y:320,width:256,height:279),
                      visible:screen,primaryTop:1080,now:start+seconds)
    }
    sample(0,100)
    sample(0.08,240)
    sample(0.16,380)
    sample(0.24,470)
    sample(0.34,470)
    wait(0.03) { !requests.isEmpty }
    try check(requests.isEmpty,"落点未稳定时不发送中间坐标")
    sample(0.38,470)
    wait(1) { codex.overlayStatus == .attached }
    try check(requests == [CGPoint(x:542,y:748)],"只移动到最后稳定的脚下坐标")
    for t in [1.0,1.5,2.0,2.5,6.0] {
        sample(t,t < 2 ? 470 : 471)
        wait(0.02) { requests.count > 1 }
    }
    try check(requests.count == 1,"不因延迟复查或一点取整差重复移动")
    follower.cancelPending()
    sample(7,700)
    follower.cancelPending()
    sample(7.1,900)
    sample(7.23,900)
    wait(1) { requests.count >= 2 }
    try check(requests == [CGPoint(x:542,y:748),CGPoint(x:972,y:748)],"快速连拖取消尚未提交的旧落点")
    print("松手稳定性通过：合并跨屏尺寸变化、单次移动、取消补移、快速连拖。")
}

private func checkLocalFeed(_ scratch: URL) throws {
    let home = scratch.appendingPathComponent("codex feed #\(UUID())")
    defer { try? FileManager.default.removeItem(at:home) }
    let now = Date()
    let start = Int64(now.timeIntervalSince1970)
    var feed = CodexFeed(home:home,previews:true,now:now)
    var redacted = CodexFeed(home:home,previews:false,now:now)
    try check(feed.poll() == nil && !FileManager.default.fileExists(atPath:home.path),"缺库时不创建本机数据")
    try FileManager.default.createDirectory(at:home,withIntermediateDirectories:true)
    let thread = UUID(), turn = UUID(), child = UUID()
    let key = "'\(thread)','\(turn)'"
    var db: OpaquePointer?
    defer { sqlite3_close(db) }
    func run(_ sql: String) throws {
        try check(sqlite3_exec(db,sql,nil,nil,nil) == SQLITE_OK,"写入模拟任务记录")
    }
    try check(sqlite3_open(home.appendingPathComponent("state_5.sqlite").path,&db) == SQLITE_OK,"模拟会话目录")
    try run("""
        CREATE TABLE threads(id TEXT,archived INTEGER,source TEXT,updated_at_ms INTEGER);
        INSERT INTO threads VALUES('\(thread)',0,'vscode',2),('\(child)',0,'subagent',3);
        """)
    sqlite3_close(db)
    db = nil
    try check(sqlite3_open(home.appendingPathComponent("thread_history_1.sqlite").path,&db) == SQLITE_OK,"模拟回合")
    try run("""
        CREATE TABLE thread_turns(thread_id TEXT,turn_id TEXT,rollout_ordinal INTEGER,status TEXT,
            started_at INTEGER,completed_at INTEGER,first_user_item_id TEXT);
        CREATE TABLE thread_items(thread_id TEXT,turn_id TEXT,rollout_ordinal INTEGER,
            item_type TEXT,completed_at_ms INTEGER,item_json TEXT);
        INSERT INTO thread_turns VALUES('\(thread)','\(UUID())',1,'completed',10,12,'u'),
            ('\(child)','\(UUID())',1,'inProgress',\(start),NULL,'u');
        """)
    try check(feed.poll()?.isEmpty == true,"不回放历史，不接收子代理")
    try run("PRAGMA journal_mode=WAL")
    try run("INSERT INTO thread_turns VALUES(\(key),2,'inProgress',\(start),NULL,'u')")
    try check(feed.poll(now:now)?.first?.event == .start && feed.poll(now:now)?.isEmpty == true,"新回合只触发一次")
    try check(feed.poll(now:now.addingTimeInterval(6))?.first?.event == .working,"长任务专注处理")
    let ms = (start+2)*1000
    try run("""
        INSERT INTO thread_items VALUES(\(key),3,'agentMessage',\(ms),'{"text":"正在检查 [文件](file:///a)","phase":"commentary"}'),
            (\(key),4,'reasoning',\(ms),'private'),(\(key),5,'commandExecution',\(ms),'private'),
            (\(key),6,'agentMessage',NULL,'{"text":"未完成"}');
        """)
    let progress = feed.poll()?.first
    try check(progress?.thread == thread && progress?.turn == turn && progress?.event == .working &&
              progress?.preview == "正在检查 文件" && feed.poll()?.isEmpty == true,"只取已生成的助手进度，去除链接")
    let safe = redacted.poll()?.first
    try check(safe?.newMessage == true && safe?.preview == nil,"关闭原文时仅返回事件")
    try run("""
        INSERT INTO thread_items VALUES(\(key),7,'agentMessage',\(ms),
            '{"delivery":"async","phase":"final_answer","questions":[{"title":"要继续吗？"}],"text":"详情"}')
        """)
    let question = feed.poll()?.first
    try check(question?.event == .question && question?.preview == "要继续吗？","提问优先显示问题标题")
    try run("INSERT INTO thread_items VALUES(\(key),8,'userMessage',\(ms),'private')")
    try check(feed.poll()?.first?.event == .working,"回复后不再等待，不显示用户输入")
    try run("""
        INSERT INTO thread_items VALUES(\(key),9,'agentMessage',\(ms),'{"delivery":"async","text":"请检查"}');
        """)
    try check(feed.poll()?.first?.event == .review,"异步消息提示检查")
    let reply = String(repeating:"好",count:90)
    try run("""
        INSERT INTO thread_items VALUES(\(key),10,'agentMessage',\(ms),'{"phase":"final_answer","text":"\(reply)"}');
        UPDATE thread_turns SET status='completed',completed_at=\(start+3) WHERE turn_id='\(turn)';
        """)
    let done = feed.poll()?.first
    try check(done?.event == .done && done?.preview?.count == 56 && done?.preview?.last == "…" &&
              feed.poll()?.isEmpty == true,"结束只提示一次，限制消息长度")
    for (state,event) in [("failed",CodexEvent.failed),("interrupted",.interrupted)] {
        try run("UPDATE thread_turns SET status='\(state)' WHERE turn_id='\(turn)'")
        let change = feed.poll()?.first
        try check(change?.event == event && change?.preview == nil,"失败与中断不会沿用之前的回复")
    }
    let suite = "local.shiomi-otoha.feed-tests."+UUID().uuidString
    let prefs = UserDefaults(suiteName:suite)!
    defer { prefs.removePersistentDomain(forName:suite) }
    let config = CodexHooks(home:home,relay:CodexHooks.current.relay)
    let pet = CodexCompanion(defaults:prefs,config:config)
    try check(!pet.enabled && pet.dock == .off,"默认不接入")
    try run("INSERT INTO thread_turns VALUES('\(thread)','\(UUID())',11,'inProgress',\(start),NULL,'u')")
    pet.setEnabled(true)
    wait(3) { !pet.activities.isEmpty }
    try check(pet.activities.first?.thread == thread && pet.installed == Set(CodexHook.allCases) &&
              pet.dock == .feet,"单次接入同时启用本机消息、浮栏和 Hooks")
    pet.perform(.pause)
    try check(pet.activities.isEmpty && pet.paused,"暂停清除任务")
    pet.perform(.resume)
    wait(3) { !pet.activities.isEmpty }
    try check(pet.activities.first?.thread == thread,"恢复接收当前任务")
    var reactions = [CodexEvent](), excerpts = [String]()
    pet.onEvent = { card,text in
        reactions.append(card.event)
        if let text { excerpts.append(text) }
    }
    let active = pet.activities.first!.turn!
    pet.receive(.waiting,thread:thread,turn:active)
    pet.receive(.init(thread:thread,turn:active,event:.working,preview:nil,newMessage:false))
    pet.receive(.init(thread:thread,turn:active,event:.working,preview:nil,newMessage:true,replied:Date().addingTimeInterval(-5)))
    try check(pet.activities.first?.event == .waiting,"提问前写好的回复不解除等待")
    let alone = CodexCompanion(defaults:prefs,config:config)
    alone.receive(.waiting,thread:thread,turn:active)
    alone.receive(.init(thread:thread,turn:active,event:.working,preview:nil,newMessage:true,replied:Date().addingTimeInterval(1)))
    try check(alone.activities.first?.event == .working,"等待后的新回复解除等待")
    alone.expire(now:Date().addingTimeInterval(7000))
    try check(alone.activities.count == 1,"未到期的任务保留")
    alone.expire(now:Date().addingTimeInterval(7300))
    try check(alone.activities.isEmpty,"睡眠跨过到期时间后清理任务")
    pet.receive(.resumed,thread:thread,turn:active)
    pet.receive(.start,thread:thread,turn:active)
    try run("""
        INSERT INTO thread_items VALUES('\(thread)','\(active)',12,'agentMessage',\(ms),
            '{"delivery":"async","questions":[{"title":"问题原文"}]}')
        """)
    wait(4) { !excerpts.isEmpty }
    try check(reactions == [.waiting,.working,.question] && excerpts == ["问题原文"] &&
              !pet.activities[0].summary.contains("问题原文"),"权限提示与本机消息去重，气泡原文不进入菜单摘要")
    pet.setEnabled(false)
    wait(1.8) { !pet.activities.isEmpty }
    try check(pet.activities.isEmpty && !pet.enabled && pet.installed.isEmpty,"断开后不再接收本机消息")
    let newer = home.appendingPathComponent("state_12.sqlite")
    try Data("incompatible".utf8).write(to:newer)
    try check(feed.poll() == nil,"自动选择数字版本最大的库，不兼容时停止读取")
    try FileManager.default.removeItem(at:newer)
    try check(feed.poll() != nil,"移除不兼容库后恢复")
    print("本机消息通过：进度、提问、异步提醒、结束、失败、中断、预览与去重。")
}

private func checkCodexGeometry(_ scratch: URL) throws {
    let file = scratch.appendingPathComponent("mock-overlay-\(UUID()).sqlite")
    var db: OpaquePointer?
    defer { sqlite3_close(db); try? FileManager.default.removeItem(at:file) }
    try check(CodexAnchor.read(file) == nil && !FileManager.default.fileExists(atPath:file.path),"缺少状态库时只读退出")
    let seed = """
    CREATE TABLE settings(scope TEXT,key TEXT,value TEXT);
    INSERT INTO settings VALUES('global','electron-avatar-overlay-open','false');
    INSERT INTO settings VALUES('global','electron-avatar-overlay-bounds',
      '{"x":-380,"y":934,"displayBounds":{"x":-1728,"y":126,"width":1728,"height":1117}}');
    """
    try check(sqlite3_open(file.path,&db) == SQLITE_OK && sqlite3_exec(db,seed,nil,nil,nil) == SQLITE_OK,"模拟本机浮栏状态")
    try check(CodexAnchor.read(file) == nil,"不移动关闭的浮层")
    try check(sqlite3_exec(db,"UPDATE settings SET value='true' WHERE key='electron-avatar-overlay-open'",nil,nil,nil) == SQLITE_OK,"打开模拟浮栏")
    guard let anchor = CodexAnchor.read(file) else { throw PetError("读取浮栏位置") }
    let surface = CGRect(x:-1728,y:126,width:1728,height:1117)
    let visible = CGRect(x:-1728,y:-163,width:1728,height:1085)
    let pet = CGRect(x:-805,y:154,width:256,height:279)
    try check(anchor.accepts(surface) && !anchor.accepts(CGRect(x:278,y:153,width:1392,height:820)) &&
              !anchor.accepts(CGRect(x:0,y:0,width:1920,height:1080)),"排除主窗口及另一屏上的窗口")
    func target(_ mode: CodexDock, _ frame: CGRect) -> CGPoint? {
        mode.target(pet:frame,visible:visible,primaryTop:1080)
    }
    try check(target(.off,pet) == nil && target(.side,pet) == CGPoint(x:-493,y:702),
              "副屏负坐标与原生浮栏的坐标系一致")
    let next = target(.side,pet.offsetBy(dx:31,dy:47))!
    try check(next == CGPoint(x:-462,y:655) && anchor.origin(of:surface,for:next) == CGPoint(x:-1810,y:-153),
              "连续拖动只应用一次相对位移")
    try check(target(.feet,pet)?.x == pet.midX-56 && target(.side,pet.offsetBy(dx:500,dy:0))!.x < pet.midX+500,
              "脚下居中，靠右时换边")
    let desktop = CGRect(x:-718,y:24,width:256,height:279)
    try check(target(.feet,desktop) == CGPoint(x:-646,y:1044) &&
              target(.feet,desktop.offsetBy(dx:-64,dy:36)) == CGPoint(x:-710,y:1008),
              "仅工具栏时不为已隐藏的角色预留 127 点，移动后仍在脚下")
    let main = CodexDock.feet.target(pet:CGRect(x:1700,y:90,width:220,height:240),
                                     visible:CGRect(x:0,y:90,width:1920,height:960),primaryTop:1080)!
    try check(main.x+56 == 1810 && main.y+40 <= 990,"跨屏时仅工具栏居中并避开 Dock")
    print("原生浮栏通过：只读状态、关停、窗口排除、连续位移、负坐标、跨屏和边界。")
}

/// Exercise every module in one offscreen window with isolated preferences and reminders.
@MainActor
func checkSettings(_ output: URL) throws {
    let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let domain = "local.otoha.tests.settings." + UUID().uuidString
    let defaults = UserDefaults(suiteName: domain)!
    defer {
        defaults.removePersistentDomain(forName: domain)
        try? FileManager.default.removeItem(at: scratch)
    }
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    let library = try Library(directory: scratch, defaults: defaults)
    let character = try Character(resources: Bundle.main.resourceURL!)
    let studio = Studio(library: library, character: character, tab: 1)
    let view = NSHostingView(rootView: SettingsView(studio: studio, library: library, notify: {}, update: {}).background(Color(nsColor: .windowBackgroundColor)))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 540),
                          styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    window.contentView = view
    window.appearance = NSAppearance(named: .darkAqua)
    func capturePage(_ name: String) throws {
        RunLoop.current.run(until: Date().addingTimeInterval(0.12))
        view.layoutSubtreeIfNeeded()
        try check(window.contentMinSize.width <= 720 && window.contentMinSize.height <= 540,
                  "模块应适配最小窗口 " + name)
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw PetError("设置渲染失败") }
        view.cacheDisplay(in: view.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])?.write(to: output.appendingPathComponent(name + ".png"))
    }
    try capturePage("空清单")
    var done = PetTask(title: "整理笔记", due: nil)
    done.done = true
    library.set(done)
    library.set(PetTask(title: "准备周会材料", due: Date().addingTimeInterval(3600)))
    library.set(PetTask(title: "归档照片", due: nil))
    try check(library.addAlarm(ReminderPlan(hour: 15, minute: 30, weekdays: [2,3,4,5,6]), title: "起来走走"), "添加测试提醒")
    let tasks = library.tasks
    for page in TaskPage.allCases {
        studio.taskPage = page
        try capturePage(page.rawValue)
    }
    studio.tab = 2
    for page in GeneralPage.allCases {
        studio.generalPage = page
        try capturePage(page.rawValue)
    }
    studio.tab = 4
    for tool in OtohaTool.allCases {
        studio.selectedTool = tool
        try capturePage(tool.id)
    }
    window.appearance = NSAppearance(named: .aqua)
    studio.tab = 2
    try capturePage("浅色")
    try check(studio.generalPage == .codex && studio.taskPage == .wellness && studio.selectedTool == .bar,
              "在标签页间切换保留模块选择")
    try check(library.tasks == tasks && studio.preview == nil, "浏览设置不改变待办或加载角色预览")
    studio.tab = 0
    wait(5) { studio.presentedPreview != nil }
    try check(studio.presentedPreview != nil,"首次换装后预览就绪")
    studio.revert()
    try check(studio.presentedPreview != nil,"同一套装还原后仍有预览")
    studio.draft.pinnedAction = "Jump"
    try capturePage("动作草稿")
    studio.pane = 1
    try capturePage("服装草稿")
    studio.tab = 3
    try capturePage("关于")
}
