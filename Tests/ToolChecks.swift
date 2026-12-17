import SwiftUI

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
    for mask in 0..<8 {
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
        // Compare the actual vertical positions of all three sidebar icons.
        let factor = CGFloat(rep.pixelsWide) / view.bounds.width
        var rows = [Int]()
        for y in 0..<rep.pixelsHigh {
            for x in Int(18*factor)..<Int(42*factor) {
                guard let color = rep.colorAt(x:x,y:y)?.usingColorSpace(.sRGB) else { continue }
                if max(color.blueComponent, color.greenComponent, color.redComponent) > 0.7 { rows.append(y); break }
            }
        }
        let bands = zip(rows, rows.dropFirst()).filter { $1 - $0 > Int(8*factor) }.count
        try check(rows.count > 15 && bands == 2, "三个工具的侧栏图标可见")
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
    // A valid plist and a mismatched resource must not be enough to execute a helper.
    try Data("tampered".utf8).write(to:packages.app(.snip).appendingPathComponent("Contents/Resources/AppIcon.icns"))
    var failed = false
    do { try packages.verify(.snip,at:packages.app(.snip),expected:store[.snip].installed!) } catch { failed = true }
    try check(failed,"拒绝被篡改的工具")
    print("工具检查通过，覆盖三个私有安装包、签名、拒绝覆盖、正式版解析和八种开关组合")
}

private final class OfflineToolCheck: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { client?.urlProtocol(self,didFailWithError:URLError(.notConnectedToInternet)) }
    override func stopLoading() {}
}
