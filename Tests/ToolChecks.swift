import SwiftUI
import UniformTypeIdentifiers

@MainActor
func checkTools(_ output: URL, online: Bool) async throws {
    let fm = FileManager.default
    let scratch = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let domain = "local.otoha.tests.tools."+UUID().uuidString
    let defaults = UserDefaults(suiteName:domain)!
    defer {
        defaults.removePersistentDomain(forName:domain)
        try? fm.removeItem(at:scratch)
    }
    try fm.createDirectory(at:output,withIntermediateDirectories:true)
    let center = ToolCenter(directory:scratch,defaults:defaults)
    let packages = center.packages
    try check(ToolRelease.newer("1.10.0",than:"1.9.12"),"数字版本排序")
    try check(OtohaTool.allCases.map(\.id) == ["SnipGo","BarFold"],"AnyPeak 不再由音羽托管")
    try check(!ToolRelease.valid("1.2.3-beta") && !ToolRelease.valid("../2"),"无效版本")
    try check(ToolCenter.Destination.settings.arguments == ["--otoha-host","--otoha-settings"],"首次打开设置")
    try check(!ToolCenter.Destination.actions.arguments.contains("--otoha-settings"),"菜单与设置分开")
    try check(!ToolCenter.Destination.background.arguments.contains("--otoha-settings"),"后台启动不请求设置")
    try check(center.automatic && center.delay(.bar) == 0,"默认开启，首次检查到期")
    center.automatic = false
    try check(!ToolCenter(directory:scratch,defaults:defaults).automatic,"记住关闭自动更新")
    center.automatic = true
    let now = Date(timeIntervalSince1970:1_800_000_000)
    defaults.set(now.timeIntervalSince1970,forKey:"tools.checked.BarFold")
    try check(center.delay(.bar,now:now) == 86400,"成功检查后每天一次")
    defaults.removeObject(forKey:"tools.checked.BarFold")
    for tool in OtohaTool.allCases {
        try check(!center[tool].enabled && center[tool].installed == nil,"不连接已安装的独立版")
        guard let seed = packages.builtIn(tool) else { throw PetError("缺少 \(tool.id) 内置包") }
        let url = packages.app(tool)
        // Optionally exercise a full upgrade from the previous signed bundle, entirely offline.
        let previousPackages = ToolPackages(root:packages.root,archives:output.appendingPathComponent("Previous"))
        if let previous = previousPackages.builtIn(tool), ToolRelease.newer(seed.version,than:previous.version) {
            try await previousPackages.install(previous)
            let upgrading = ToolCenter(directory:scratch,defaults:defaults)
            try check(upgrading[tool].installed == previous.version && upgrading.pending(tool) == seed,
                      tool.id+" 识别内置新版")
            upgrading.setEnabled(tool,true)
            if tool.supported {
                try check(upgrading.updates == [seed] && upgrading.shouldNotify(seed),"批量更新包含已启用的旧版本")
                defaults.set(seed.version,forKey:"tools.skip."+tool.id)
                try check(!upgrading.shouldNotify(seed) && upgrading.pending(tool) == seed,"自动跳过，仍可手动更新")
                defaults.removeObject(forKey:"tools.skip."+tool.id)
                upgrading.installAll(upgrading.updates)
            } else { upgrading.install(tool) }
            for _ in 0..<300 {
                if !upgrading.updatingAll && upgrading[tool].busy == nil { break }
                try await Task.sleep(nanoseconds:50_000_000)
            }
            try check(upgrading[tool].installed == seed.version && upgrading.pending(tool) == nil,
                      tool.id+" 升级后不重复提示")
            try packages.verify(tool,at:url,expected:seed.version)
            upgrading.setEnabled(tool,false)
            try fm.removeItem(at:url)
            print(tool.id,previous.version,"→",seed.version,"离线升级和验签通过")
        }
        // Exercise both legacy settings and the 2.0.39 BarFold copy with hidden boundaries.
        let legacy = output.appendingPathComponent("Legacy/ToolArchives/").appendingPathComponent(seed.archive.lastPathComponent)
        if fm.fileExists(atPath:legacy.path) {
            try fm.createDirectory(at:packages.root,withIntermediateDirectories:true)
            let unzip = Process()
            unzip.executableURL = URL(fileURLWithPath:"/usr/bin/ditto")
            unzip.arguments = ["-x","-k",legacy.path,packages.root.path]
            try unzip.run()
            unzip.waitUntilExit()
            try check(unzip.terminationStatus == 0 && packages.metadata(tool)?.needsAdapterUpdate(for:tool) == true,
                      "识别旧版适配包")
            let previous = packages.metadata(tool)?.revision
            if tool == .bar && previous == 2 {
                try check(packages.metadata(tool)?.nativeStatusItem == false,"识别隐藏图标的 BarFold")
            }
            try await packages.install(seed)
            try check(packages.metadata(tool)?.revision == 2,"保留原版本号升级适配包")
            try check(packages.metadata(tool)?.needsAdapterUpdate(for:tool) == false,"升级后不再重复替换")
            print(tool.id,"从旧适配包升级通过",previous ?? 0)
            try fm.removeItem(at:url)
        }
        let fresh = ToolCenter(directory:scratch,defaults:defaults)
        fresh.setEnabled(tool,true)
        for _ in 0..<300 {
            if fresh[tool].busy == nil { break }
            try await Task.sleep(nanoseconds:50_000_000)
        }
        try check(fresh[tool].installed == seed.version && !fresh[tool].running,"首次启用仅安装，不自动申请权限")
        fresh.setEnabled(tool,false)
        try check(packages.metadata(tool)?.revision == 2,"已安装可直达设置的内置副本")
        try check(packages.metadata(tool)?.nativeStatusItem == (tool == .bar),"仅 BarFold 保留原生菜单栏图标")
        let plist = try Data(contentsOf:url.appendingPathComponent("Contents/Info.plist"))
        let info = try PropertyListSerialization.propertyList(from:plist,format:nil) as! [String:Any]
        let keys = tool == .snip ? ["NSScreenCaptureUsageDescription","NSMicrophoneUsageDescription","NSAudioCaptureUsageDescription"] :
            tool == .bar ? ["NSAccessibilityUsageDescription","NSScreenCaptureUsageDescription"] : []
        for key in keys { try check((info[key] as? String)?.isEmpty == false,tool.id+" 权限说明 "+key) }
        try check(url.path.hasPrefix(scratch.path+"/") && packages.version(tool) == seed.version,"仅写入音羽私有目录")
        try packages.verify(tool,at:url,expected:seed.version)
        var rejected = false
        do { try await packages.install(seed) } catch { rejected = true }
        try check(rejected && packages.version(tool) == seed.version,"拒绝覆盖同版本")
        let base = "https://github.com/Conlin-Git/\(tool.id)/releases/download/v2.12.3/"
        let name = "Otoha-"+tool.id+"-2.12.3.zip"
        let feed = """
        {"draft":false,"prerelease":false,"tag_name":"v2.12.3","assets":[
        {"name":"\(name)","size":100,"browser_download_url":"\(base+name)"},
        {"name":"\(name).sig","size":89,"browser_download_url":"\(base+name).sig"}]}
        """
        try check(try ToolRelease.parse(Data(feed.utf8),for:tool).version == "2.12.3","识别正式版")
        for bad in [feed.replacingOccurrences(of:"Otoha-",with:""),
                    feed.replacingOccurrences(of:"false",with:"true"),
                    feed.replacingOccurrences(of:"github.com",with:"example.com"),
                    feed.replacingOccurrences(of:".sig",with:".fake")] {
            try check((try? ToolRelease.parse(Data(bad.utf8),for:tool)) == nil,"拒绝无效更新信息")
        }
        if online {
            let latest = try await ToolRelease.latest(tool)
            let live = ToolPackages(root:scratch.appendingPathComponent("Live"),archives:packages.archives)
            try await live.install(latest)
            try live.verify(tool,at:live.app(tool),expected:latest.version)
            let archive = live.app(tool)
            try check(fm.fileExists(atPath:archive.path),"校验上游 Ed25519 签名")
            print(tool.id,"内置",seed.version,"在线",latest.version,"下载签名通过")
        }
    }
    let batchPrevious = ToolPackages(root:scratch.appendingPathComponent("Batch/Tools.noindex"),
                                    archives:output.appendingPathComponent("Previous"))
    for tool in OtohaTool.allCases where tool.supported {
        if let previous = batchPrevious.builtIn(tool), let seed = packages.builtIn(tool),
           ToolRelease.newer(seed.version,than:previous.version) {
            try await batchPrevious.install(previous)
        }
    }
    let batch = ToolCenter(directory:scratch.appendingPathComponent("Batch"),defaults:defaults)
    for tool in OtohaTool.allCases where batch[tool].installed != nil { batch.setEnabled(tool,true) }
    let offers = batch.updates
    if !offers.isEmpty {
        batch.installAll(offers)
        for _ in 0..<600 {
            if !batch.updatingAll { break }
            try await Task.sleep(nanoseconds:50_000_000)
        }
        try check(batch.updates.isEmpty && !batch.updatingAll,"全部更新完成")
        for release in offers {
            try batch.packages.verify(release.tool,at:batch.packages.app(release.tool),expected:release.version)
            batch.setEnabled(release.tool,false)
        }
        print("批量升级通过",offers.count)
    }
    for mask in 0..<4 {
        let store = ToolCenter(directory:scratch,defaults:defaults)
        for (index,tool) in OtohaTool.allCases.enumerated() {
            store.setEnabled(tool,mask & (1 << index) != 0)
        }
        let restored = ToolCenter(directory:scratch,defaults:defaults)
        for (index,tool) in OtohaTool.allCases.enumerated() {
            try check(restored[tool].enabled == (mask & (1 << index) != 0),"独立开关持久化 \(mask)")
        }
    }
    let offline = URLSessionConfiguration.ephemeral
    offline.protocolClasses = [OfflineToolCheck.self]
    let store = ToolCenter(directory:scratch,defaults:defaults,session:URLSession(configuration:offline))
    let view = NSHostingView(rootView:ToolSettings(center:store,selection:.constant(.snip)).frame(width:680).background(Color(nsColor:.windowBackgroundColor)))
    // The native sidebar creates its rows only once the hosting view has a window.
    let window = NSWindow(contentRect: NSRect(x:0,y:0,width:680,height:470),
                          styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = view
    window.appearance = NSAppearance(named:.aqua)
    try await Task.sleep(nanoseconds:100_000_000)
    view.layoutSubtreeIfNeeded()
    if let rep = view.bitmapImageRepForCachingDisplay(in:view.bounds) {
        view.cacheDisplay(in:view.bounds,to:rep)
        try rep.representation(using:.png,properties:[:])?.write(to:output.appendingPathComponent("tools.png"))
    }
    window.appearance = NSAppearance(named:.darkAqua)
    func captureTools(_ name: String) throws -> [Int] {
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in:view.bounds) else { throw PetError("设置渲染失败") }
        view.cacheDisplay(in:view.bounds,to:rep)
        try rep.representation(using:.png,properties:[:])?.write(to:output.appendingPathComponent(name+".png"))
        // Compare the actual vertical positions of all sidebar icons.
        let factor = CGFloat(rep.pixelsWide) / view.bounds.width
        var rows = [Int]()
        for y in 0..<rep.pixelsHigh {
            for x in Int(18*factor)..<Int(42*factor) {
                guard let color = rep.colorAt(x:x,y:y)?.usingColorSpace(.sRGB) else { continue }
                if max(color.blueComponent, color.greenComponent, color.redComponent) > 0.7 { rows.append(y); break }
            }
        }
        let bands = zip(rows, rows.dropFirst()).filter { $1 - $0 > Int(8*factor) }.count
        try check(rows.count > 15 && bands == 2, "两个工具和独立应用的侧栏图标可见")
        return rows
    }
    try await Task.sleep(nanoseconds:100_000_000)
    let original = view.frame.size
    let icons = try captureTools("tools-dark")
    store.checkAll()
    try check(try captureTools("tools-checking") == icons,"检查时侧栏图标位置固定")
    for _ in 0..<100 {
        if !store.states.values.contains(where:{ $0.checking }) { break }
        try await Task.sleep(nanoseconds:20_000_000)
    }
    try check(store.delay(.bar) > 3500 && store.delay(.bar) <= 3600,"离线一小时后重试")
    try check(store.states.values.allSatisfy { $0.checkError != nil },"离线状态提示")
    try check(try captureTools("tools-offline") == icons && view.frame.size == original,"检查失败不改变侧栏位置")
    for tool in OtohaTool.allCases {
        store.setEnabled(tool,false)
        try await Task.sleep(nanoseconds:30_000_000)
        try check(try captureTools("tools-off-"+tool.id) == icons && view.frame.size == original,"开关不改变侧栏位置")
    }
    print("深色模式工具页检查中、离线失败及各开关切换后，所有图标像素行一致")
    try await checkToolPages(output,scratch:scratch,defaults:defaults)
    try await checkAnyPeakMove(output,scratch:scratch,online:online)
    // A valid plist and a mismatched resource must not be enough to execute a helper.
    try Data("tampered".utf8).write(to:packages.app(.snip).appendingPathComponent("Contents/Resources/AppIcon.icns"))
    var failed = false
    do { try packages.verify(.snip,at:packages.app(.snip),expected:store[.snip].installed!) } catch { failed = true }
    try check(failed,"拒绝被篡改的工具")
    print("工具检查通过，覆盖两个私有安装包、签名、拒绝覆盖、正式版解析和四种开关组合")
}

/// The settings that installed tools describe: reading them, writing the tools' preferences and drawing the pages.
@MainActor
private func checkToolPages(_ output: URL, scratch: URL, defaults: UserDefaults) async throws {
    let sample = """
    {"schema":1,"future":true,"pages":[{"title":"通用","sections":[{"title":"示例","rows":[
    {"type":"toggle","key":"a","label":"开关","default":true},
    {"type":"slider","key":"b","label":"滑块","default":1.75,"min":1.3,"max":2.4,"step":0.05},
    {"type":"choice","key":"c","label":"选项","default":4,"options":[{"value":0,"title":"零"},{"value":4,"title":"四"}],"enabledWhen":[{"key":"a"},{"key":"d","not":true}]},
    {"type":"toggle","key":"d","label":"模式","default":false,"enabledWhen":[{"any":[{"key":"a","equals":false},{"key":"c","equals":4}]}]},
    {"type":"hologram","label":"以后才有的控件","default":{"x":1}},
    {"type":"slider","label":"缺少键"}]}]}]}
    """
    guard let manifest = ToolManifest.parse(Data(sample.utf8)) else { throw PetError("清单解析失败") }
    let rows = manifest.pages[0].sections[0].rows
    try check(rows.map(\.isKnown) == [true,true,true,true,false,false],"不认识或不完整的行单独退回，不影响整页")
    try check(ToolManifest.parse(Data(sample.replacingOccurrences(of:"\"schema\":1",with:"\"schema\":2").utf8)) == nil,"不兼容的清单不显示")
    try check(ToolManifest.parse(Data("[]".utf8)) == nil && ToolManifest.parse(Data()) == nil,"损坏的清单不显示")
    try check(manifest.fallback("c") == .number(4) && manifest.fallback("x") == nil,"默认值")

    // Values must arrive in the tool's own preferences in the types it reads.
    let domain = "local.otoha.tests.pages."+UUID().uuidString
    let tool = UserDefaults(suiteName:domain)!
    defer { tool.removePersistentDomain(forName:domain) }
    let store = ToolPreferences(domain:domain)
    var changed = [String]()
    store.onChange = { changed.append($0) }
    store.set(.flag(false),for:"a"); store.set(.number(18),for:"b"); store.set(.number(1.45),for:"c"); store.set(.text("图"),for:"d")
    store.set(.flag(false),for:"a")
    try check(changed == ["a","b","c","d"],"只通知真正的改动")
    try check(tool.object(forKey:"a") as? Bool == false && tool.integer(forKey:"b") == 18 && tool.double(forKey:"c") == 1.45 && tool.string(forKey:"d") == "图","工具读到相同的值")
    store.set(nil,for:"b")
    try check(tool.object(forKey:"b") == nil && store.stored("b") == nil,"恢复默认会删掉键")
    tool.set(1,forKey:"a")
    store.refresh()
    try check(store.stored("a")?.isOn == true && store.stored("a")?.matches(.flag(true)) == true,"整数也能当开关")
    defaults.register(defaults:["onlyInPet":true])
    try check(store.stored("onlyInPet") == nil && store.stored("AppleLanguages") == nil,"不混入音羽自己和全局的偏好")

    // An update that was found stays known after a restart, but only for a sound version.
    let found = ToolRelease(tool:.snip,version:"9.8.7",archive:URL(string:"https://github.com/Conlin-Git/SnipGo/releases/download/v9.8.7/Otoha-SnipGo-9.8.7.zip")!,size:100,notes:"- 说明")
    found.remember(in:defaults)
    try check(ToolRelease.remembered(.snip,in:defaults,installed:"1.0.0") == found,"重启后保留待更新的版本")
    try check(ToolRelease.remembered(.snip,in:defaults,installed:"9.9.0") == nil && ToolRelease.remembered(.snip,in:defaults,installed:nil) == nil,"已更新或未安装时不再提示")
    defaults.set(["version":"../9","size":100],forKey:"tools.remote.SnipGo")
    try check(ToolRelease.remembered(.snip,in:defaults,installed:"1.0.0") == nil,"拒绝无效的记录")
    defaults.removeObject(forKey:"tools.remote.SnipGo")

    // Pages of the packages built next to this checkout or already part of it.
    var sent = [String]()
    let center = ToolCenter(directory:scratch,defaults:defaults,domain:{ domain+"."+$0.id })
    center.deliver = { sent.append($0.id+" "+$1) }
    var described = 0
    for tool in OtohaTool.allCases {
        guard tool.supported, let manifest = center.manifests[tool] else { continue }
        described += 1
        let toolRows = manifest.pages.flatMap(\.sections).flatMap(\.rows)
        for row in toolRows { try check(row.isKnown,"\(tool.id)「\(row.label)」能直接显示") }
        let keys = Set(toolRows.compactMap(\.key))
        func referenced(_ conditions: [ToolManifest.Condition]) -> [String] { conditions.flatMap { [$0.key].compactMap { $0 } + referenced($0.any ?? []) } }
        for row in toolRows {
            try check(Set(referenced(row.enabledWhen ?? []) + (row.keys ?? [])).isSubset(of:keys),"\(tool.id)「\(row.label)」引用的键存在")
            if let options = row.options, row.source == nil, let value = row.value {
                try check(options.contains { $0.value.matches(value) },"\(tool.id)「\(row.label)」的默认值在选项里")
            }
        }
        center.setEnabled(tool,true)
        try await drawPages(tool,manifest,center,output)
        center.setEnabled(tool,false)
    }
    if described > 0 {
        center.setShortcut(.init(tool:.snip,id:"capture"),nil)
        center.recordingShortcut = .init(tool:.snip,id:"capture")
        center.recordingShortcut = .init(tool:.bar,id:"global")
        center.recordingShortcut = nil
        let kinds = try sent.suffix(5).map { text -> String in
            let parts = text.split(separator:" ",maxSplits:1)
            let message = try JSONSerialization.jsonObject(with:Data(parts[1].utf8)) as! [String:Any]
            return "\(parts[0]) \(message["kind"]!) \(message["on"] ?? "")"
        }
        try check(kinds == ["SnipGo shortcut ","SnipGo recording 1","SnipGo recording 0","BarFold recording 1","BarFold recording 0"],"录制快捷键时停用并恢复工具的快捷键")
    }
    print("内嵌设置检查通过，",described,"个工具带设置清单")
}

/// Draws every page and checks that nothing below the controls moves while a tool is opened.
@MainActor
private func drawPages(_ tool: OtohaTool, _ manifest: ToolManifest, _ center: ToolCenter, _ output: URL) async throws {
    let folder = output.appendingPathComponent("Pages")
    try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
    for (index,page) in manifest.pages.enumerated() {
        for dark in [false,true] {
            let view = NSHostingView(rootView:ToolPage(center:center,preferences:center.settings(tool),tool:tool,manifest:manifest,page:page)
                .frame(width:636,height:900).background(Color(nsColor:.windowBackgroundColor)))
            let window = NSWindow(contentRect:NSRect(x:0,y:0,width:636,height:900),styleMask:[.borderless],backing:.buffered,defer:false)
            window.isReleasedWhenClosed = false
            window.contentView = view
            window.appearance = NSAppearance(named:dark ? .darkAqua : .aqua)
            try await Task.sleep(nanoseconds:80_000_000)
            view.layoutSubtreeIfNeeded()
            guard let rep = view.bitmapImageRepForCachingDisplay(in:view.bounds) else { throw PetError("设置渲染失败") }
            view.cacheDisplay(in:view.bounds,to:rep)
            try rep.representation(using:.png,properties:[:])?.write(to:folder.appendingPathComponent("\(tool.id)-\(index+1)\(dark ? "-dark" : "").png"))
        }
    }
}

/// AnyPeak leaves the pet. `Retired` in the output folder holds the last package made for the pet and an independent one.
@MainActor
private func checkAnyPeakMove(_ output: URL, scratch: URL, online: Bool) async throws {
    let fm = FileManager.default, domain = "local.otoha.tests.move."+UUID().uuidString
    let defaults = UserDefaults(suiteName:domain)!
    defer { defaults.removePersistentDomain(forName:domain) }
    let base = scratch.appendingPathComponent("Move"), root = base.appendingPathComponent("Tools.noindex"), apps = base.appendingPathComponent("Applications")
    let old = root.appendingPathComponent("MarkPeak.app"), app = apps.appendingPathComponent("MarkPeak.app")
    let hosted = output.appendingPathComponent("Retired/Otoha-MarkPeak-1.9.0.zip"), independent = output.appendingPathComponent("Retired/MarkPeak-1.9.0.zip")
    guard fm.fileExists(atPath:hosted.path), fm.fileExists(atPath:independent.path) else { print("跳过 AnyPeak 退场检查：缺少 Retired 里的两个安装包"); return }
    func unpack(_ archive: URL, _ folder: URL) throws {
        try fm.createDirectory(at:folder,withIntermediateDirectories:true)
        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath:"/usr/bin/ditto")
        unzip.arguments = ["-x","-k",archive.path,folder.path]
        try unzip.run(); unzip.waitUntilExit()
        try check(unzip.terminationStatus == 0,"解包")
    }
    func exists(_ url: URL) -> Bool { fm.fileExists(atPath:url.path) }
    let markdown = UTType(filenameExtension:"md")!, pdf = UTType(filenameExtension:"pdf")!
    var running = false, handlers = [UTType:URL](), log = [String](), asked = 0
    // Like the real system: both copies share an identifier, so choosing the application while the old copy still
    // opens the files changes nothing, and once the old copy is gone some other application takes over.
    let other = URL(fileURLWithPath:"/Applications/Xcode.app")
    var stubborn = false
    let system = AnyPeakMove.System(isRunning:{ _ in running },handler:{ handlers[$0] },
        setHandler:{
            log.append("默认 "+($1.preferredFilenameExtension ?? ""))
            if handlers[$1] != old && !stubborn { handlers[$1] = $0 }
        },
        register:{ url,add in
            log.append((add ? "登记 " : "注销 ")+url.deletingLastPathComponent().lastPathComponent)
            if !add { for (type,app) in handlers where app.path == url.path { handlers[type] = other } }
        })
    func prepare(enabled: Bool, opens: [UTType]) throws -> AnyPeakMove {
        try? fm.removeItem(at:base)
        try fm.createDirectory(at:apps,withIntermediateDirectories:true)
        try unpack(hosted,root)
        (running,log,asked) = (false,[],0)
        handlers = [pdf:URL(fileURLWithPath:"/System/Applications/Preview.app")]
        for type in opens { handlers[type] = old }
        defaults.removePersistentDomain(forName:domain)
        defaults.set(enabled,forKey:"tools.enabled.MarkPeak")
        defaults.set(["version":"1.9.0"],forKey:"tools.remote.MarkPeak")
        defaults.set(true,forKey:"tools.enabled.BarFold")
        let move = AnyPeakMove(root:root,defaults:defaults,app:app,system:system)
        move.ask = { asked += 1; return false }
        return move
    }
    func settle(_ move: AnyPeakMove) async throws { await move.tidy(); try await Task.sleep(nanoseconds:150_000_000) }

    // In use and no application yet: the only copy stays, and the question comes once.
    var move = try prepare(enabled:true,opens:[markdown])
    try await settle(move); try await settle(move)
    try check(exists(old) && move.leftover && !move.installed && log.isEmpty && handlers[markdown] == old,"没装独立版时保留旧副本和默认打开方式")
    try check(asked == 1,"只询问一次")
    try check(defaults.bool(forKey:"tools.enabled.MarkPeak"),"迁移完成前保留记录")
    // Switched off, but files still open with it: still kept.
    move = try prepare(enabled:false,opens:[markdown])
    try await settle(move)
    try check(exists(old) && asked == 1,"停用但仍是默认打开方式时不删除")
    // Switched off and unused.
    move = try prepare(enabled:false,opens:[])
    try await settle(move)
    try check(!exists(old) && !move.leftover && asked == 0 && log == ["注销 Tools.noindex"],"停用且没有关联时直接清理")
    try check(try fm.contentsOfDirectory(atPath:root.path).isEmpty,"不留下临时目录")
    // The application is there: wait for the old copy to quit, then hand over the files it opened.
    move = try prepare(enabled:true,opens:[markdown])
    try unpack(independent,apps)
    running = true
    try await settle(move)
    try check(exists(old) && log.isEmpty && move.installed && asked == 0,"旧副本正在运行时不动它")
    running = false
    try await settle(move)
    try check(!exists(old) && exists(app) && handlers[markdown] == app && handlers[pdf]?.lastPathComponent == "Preview.app","只交接由旧副本打开的类型")
    try check(log == ["注销 Tools.noindex","登记 Applications","默认 md"],"旧副本移走后再交接")
    try check(defaults.object(forKey:"tools.enabled.MarkPeak") == nil && defaults.object(forKey:"tools.remote.MarkPeak") == nil && defaults.bool(forKey:"tools.enabled.BarFold"),"只清理 AnyPeak 的记录")
    // The system refuses: say so instead of leaving the files with another application silently.
    move = try prepare(enabled:true,opens:[markdown])
    try unpack(independent,apps)
    stubborn = true
    try await settle(move)
    try check(!exists(old) && handlers[markdown] == other && move.error != nil && log.filter { $0 == "默认 md" }.count == 3,"交接不成时重试并提示")
    stubborn = false
    // Something else under the same name is neither trusted nor replaced.
    move = try prepare(enabled:true,opens:[markdown])
    try unpack(hosted,apps)
    try check(!AnyPeakMove.isApplication(app),"音羽托管包不算独立版")
    await move.installNow(); try await settle(move)
    try check(exists(old) && move.error != nil && log.isEmpty,"同名应用不覆盖，旧副本保留")
    try fm.removeItem(at:app); try unpack(independent,apps)
    try Data("tampered".utf8).write(to:app.appendingPathComponent("Contents/Resources/AppIcon.icns"))
    try check(!AnyPeakMove.isApplication(app),"被改动的应用不算独立版")
    // No network: nothing changes.
    let offline = URLSessionConfiguration.ephemeral
    offline.protocolClasses = [OfflineToolCheck.self]
    _ = try prepare(enabled:true,opens:[markdown])
    move = AnyPeakMove(root:root,defaults:defaults,session:URLSession(configuration:offline),app:app,system:system)
    await move.installNow()
    try check(exists(old) && !exists(app) && move.error != nil && !move.busy,"断网时保持原样")
    // Nothing left behind from earlier: only the records go.
    try fm.removeItem(at:old)
    move = AnyPeakMove(root:root,defaults:defaults,app:app,system:system)
    try check(!move.leftover && defaults.object(forKey:"tools.enabled.MarkPeak") == nil,"没有旧副本时清理记录")
    let feed = """
    {"draft":false,"prerelease":false,"tag_name":"v2.0.1","assets":[
    {"name":"MarkPeak-2.0.1.zip","size":100,"browser_download_url":"https://github.com/Conlin-Git/MarkPeak/releases/download/v2.0.1/MarkPeak-2.0.1.zip"},
    {"name":"MarkPeak-2.0.1.zip.sig","size":89,"browser_download_url":"https://github.com/Conlin-Git/MarkPeak/releases/download/v2.0.1/MarkPeak-2.0.1.zip.sig"}]}
    """
    try check(try AnyPeakMove.parse(Data(feed.utf8)).version == "2.0.1","识别独立版")
    for bad in [feed.replacingOccurrences(of:"false",with:"true"),feed.replacingOccurrences(of:"github.com",with:"example.com"),
                feed.replacingOccurrences(of:".sig",with:".fake"),feed.replacingOccurrences(of:"2.0.1",with:"../1")] {
        try check((try? AnyPeakMove.parse(Data(bad.utf8))) == nil,"拒绝无效的发布信息")
    }
    if online {
        move = try prepare(enabled:true,opens:[markdown])
        move.start()
        await move.installNow()
        for _ in 0..<100 where move.leftover { try await Task.sleep(nanoseconds:50_000_000) }
        try check(AnyPeakMove.isApplication(app) && !exists(old) && handlers[markdown] == app && move.error == nil,"在线安装独立版并完成交接 "+(move.error ?? ""))
        try check(try fm.contentsOfDirectory(atPath:apps.path) == ["MarkPeak.app"],"安装后不留下临时文件")
        print("AnyPeak 在线安装、验签和交接通过")
    }
    print("AnyPeak 退场检查通过，覆盖保留、交接、运行中、同名、篡改和断网")
}

private final class OfflineToolCheck: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { client?.urlProtocol(self,didFailWithError:URLError(.notConnectedToInternet)) }
    override func stopLoading() {}
}
