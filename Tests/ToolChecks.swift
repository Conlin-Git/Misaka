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
    for tool in OtohaTool.allCases {
        try check(!center[tool].enabled && center[tool].installed == nil,"不连接已安装的独立版")
        guard let seed = packages.builtIn(tool) else { throw PetError("缺少 \(tool.id) 内置包") }
        try await packages.install(seed)
        let url = packages.app(tool)
        try check(url.path.hasPrefix(scratch.path+"/") && packages.version(tool) == seed.version,"仅写入音羽私有目录")
        try packages.verify(tool,at:url,expected:seed.version)
        var rejected = false
        do { try await packages.install(seed) } catch { rejected = true }
        try check(rejected && packages.version(tool) == seed.version,"拒绝覆盖同版本")
        let base = "https://github.com/Conlin-Git/\(tool.id)/releases/download/v2.12.3/"
        let name = tool.id+"-2.12.3."+(tool == .snip ? "dmg" : "zip")
        let feed = """
        {"draft":false,"prerelease":false,"tag_name":"v2.12.3","assets":[
        {"name":"\(name)","size":100,"browser_download_url":"\(base+name)"},
        {"name":"\(name).sig","size":89,"browser_download_url":"\(base+name).sig"}]}
        """
        try check(try ToolRelease.parse(Data(feed.utf8),for:tool).version == "2.12.3","识别正式版")
        for bad in [feed.replacingOccurrences(of:"false",with:"true"),
                    feed.replacingOccurrences(of:"github.com",with:"example.com"),
                    feed.replacingOccurrences(of:".sig",with:".fake")] {
            try check((try? ToolRelease.parse(Data(bad.utf8),for:tool)) == nil,"拒绝无效更新信息")
        }
        if online {
            let latest = try await ToolRelease.latest(tool)
            let archive = try await latest.download(in:scratch)
            try check(fm.fileExists(atPath:archive.path),"校验上游 Ed25519 签名")
            print(tool.id,"内置",seed.version,"在线",latest.version,"下载签名通过")
        }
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
    let store = ToolCenter(directory:scratch,defaults:defaults)
    let view = NSHostingView(rootView:ToolSettings(center:store).frame(width:680,height:470).background(Color(nsColor:.windowBackgroundColor)))
    view.appearance = NSAppearance(named:.aqua)
    view.frame = NSRect(x:0,y:0,width:680,height:470)
    view.layoutSubtreeIfNeeded()
    if let rep = view.bitmapImageRepForCachingDisplay(in:view.bounds) {
        view.cacheDisplay(in:view.bounds,to:rep)
        try rep.representation(using:.png,properties:[:])?.write(to:output.appendingPathComponent("tools.png"))
    }
    // A valid plist and a mismatched resource must not be enough to execute a helper.
    try Data("tampered".utf8).write(to:packages.app(.snip).appendingPathComponent("Contents/Resources/AppIcon.icns"))
    var failed = false
    do { try packages.verify(.snip,at:packages.app(.snip),expected:store[.snip].installed!) } catch { failed = true }
    try check(failed,"拒绝被篡改的工具")
    print("工具检查通过，覆盖三个私有安装包、签名、拒绝覆盖、正式版解析和八种开关组合")
}
