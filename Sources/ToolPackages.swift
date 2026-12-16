import AppKit
import CryptoKit
import Darwin

enum OtohaTool: String, CaseIterable, Identifiable {
    case snip = "SnipGo", bar = "BarFold", mark = "MarkPeak"
    var id: String { rawValue }
    var label: String {
        switch self {
        case .snip: return "截图与录屏"
        case .bar: return "菜单栏管理"
        case .mark: return "Markdown 编辑器"
        }
    }
    var icon: String {
        switch self {
        case .snip: return "scissors"
        case .bar: return "menubar.rectangle"
        case .mark: return "doc.richtext"
        }
    }
    var identifier: String { self == .snip ? "local.snipgo.app" : "com.conlin." + id }
    var minimum: Int { self == .snip ? 15 : (self == .bar ? 13 : 14) }
    var supported: Bool { ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= minimum }
    var fingerprint: String {
        switch self {
        case .snip: return "B291F2C16ED2715FC7FEA91E056D6A1C147F6E2C"
        case .bar: return "FC871BC7D0841EC9E6CFAAC0222C91339E18288D"
        case .mark: return "20D8CBE83A71204EFEEC8D1BD1687EFA23B424BE"
        }
    }
    var key: String {
        self == .bar ? "sc7J1n9ICSpt0fqG19iN2iRedKPwNVs/cDtq7B1jYSI=" : "5Z0Rlpaauw6OpEE3aRBM8fYilyAznqOa2kVOOoFatxI="
    }
}

struct ToolRelease: Equatable {
    let tool: OtohaTool
    let version: String
    let archive: URL
    let size: Int

    static func valid(_ version: String) -> Bool {
        let parts = version.split(separator:".",omittingEmptySubsequences:false)
        return parts.count == 3 && parts.allSatisfy {
            guard let n = UInt32($0) else { return false }
            return String(n) == $0
        }
    }
    static func newer(_ a: String, than b: String) -> Bool {
        a.compare(b,options:.numeric) == .orderedDescending
    }
    static func parse(_ data: Data, for tool: OtohaTool) throws -> Self {
        struct Feed: Decodable {
            struct Asset: Decodable { let name: String, size: Int, browser_download_url: URL }
            let tag_name: String, draft: Bool, prerelease: Bool, assets: [Asset]
        }
        let feed = try JSONDecoder().decode(Feed.self,from:data)
        let v = String(feed.tag_name.dropFirst())
        let name = "\(tool.id)-\(v)." + (tool == .snip ? "dmg" : "zip")
        let base = "https://github.com/Conlin-Git/\(tool.id)/releases/download/v\(v)/"
        func asset(_ filename: String) -> Feed.Asset? {
            feed.assets.first { $0.name == filename && $0.browser_download_url.absoluteString == base + filename }
        }
        guard !feed.draft, !feed.prerelease, valid(v), feed.tag_name == "v"+v,
              let file = asset(name), (1...128*1024*1024).contains(file.size),
              let sig = asset(name+".sig"), (1...128).contains(sig.size)
        else { throw PetError("未找到有签名的正式版安装包。") }
        return Self(tool:tool,version:v,archive:file.browser_download_url,size:file.size)
    }

    static func latest(_ tool: OtohaTool, session: URLSession = .shared) async throws -> Self {
        let url = URL(string:"https://api.github.com/repos/Conlin-Git/\(tool.id)/releases/latest")!
        var request = URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:18)
        request.setValue("Misaka-Tools",forHTTPHeaderField:"User-Agent")
        let (data,response) = try await session.data(for:request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw PetError("无法检查更新，请稍后重试（HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)）。")
        }
        return try parse(data,for:tool)
    }

    func download(in work: URL) async throws -> URL {
        let target = work.appendingPathComponent(archive.lastPathComponent)
        let (file,response) = try await URLSession.shared.download(from:archive)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              try file.resourceValues(forKeys:[.fileSizeKey]).fileSize == size
        else { throw PetError("下载不完整，请稍后重试。") }
        try FileManager.default.moveItem(at:file,to:target)
        let (data,http) = try await URLSession.shared.data(from:archive.appendingPathExtension("sig"))
        guard (http as? HTTPURLResponse)?.statusCode == 200, data.count <= 128,
              let value = String(data:data,encoding:.utf8),
              let sig = Data(base64Encoded:value.trimmingCharacters(in:.whitespacesAndNewlines)),
              let raw = Data(base64Encoded:tool.key),
              try Curve25519.Signing.PublicKey(rawRepresentation:raw).isValidSignature(sig,for:Data(contentsOf:target,options:.mappedIfSafe))
        else { throw PetError("安装包签名校验失败，已停止安装。") }
        return target
    }
}

/// Only manage copies in the pet's own data directory. Never look up an app by bundle ID to launch it.
struct ToolPackages {
    let root: URL
    let archives: URL

    func app(_ tool: OtohaTool) -> URL { root.appendingPathComponent(tool.id+".app",isDirectory:true) }
    func builtIn(_ tool: OtohaTool) -> ToolRelease? {
        let items = (try? FileManager.default.contentsOfDirectory(at:archives,includingPropertiesForKeys:nil)) ?? []
        return items.compactMap { url -> ToolRelease? in
            let prefix = tool.id+"-"
            guard url.pathExtension == "zip", url.lastPathComponent.hasPrefix(prefix) else { return nil }
            let version = String(url.deletingPathExtension().lastPathComponent.dropFirst(prefix.count))
            guard ToolRelease.valid(version) else { return nil }
            return ToolRelease(tool:tool,version:version,archive:url,size:0)
        }.max { ToolRelease.newer($1.version,than:$0.version) }
    }
    struct Metadata {
        let version: String
        let revision: Int
        let nativeStatusItem: Bool

        func needsAdapterUpdate(for tool: OtohaTool) -> Bool {
            revision < 2 || (tool == .bar && !nativeStatusItem)
        }
    }

    func version(_ tool: OtohaTool, at url: URL? = nil) -> String? {
        metadata(tool,at:url)?.version
    }

    func metadata(_ tool: OtohaTool, at url: URL? = nil) -> Metadata? {
        let path = url ?? app(tool)
        guard let data = try? Data(contentsOf:path.appendingPathComponent("Contents/Info.plist")),
              let info = try? PropertyListSerialization.propertyList(from:data,format:nil) as? [String:Any],
              info["CFBundleIdentifier"] as? String == tool.identifier,
              let revision = info["OtohaHostProtocol"] as? Int, (1...2).contains(revision),
              let value = info["CFBundleShortVersionString"] as? String, ToolRelease.valid(value)
        else { return nil }
        return Metadata(version:value,revision:revision,
                        nativeStatusItem:info["OtohaNativeStatusItem"] as? Bool == true)
    }

    private func run(_ path: String, _ args: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath:path)
        process.arguments = args
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw PetError("工具解包或签名验证失败，已保留原版本。") }
    }

    func verify(_ tool: OtohaTool, at url: URL, expected: String) throws {
        guard try url.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey]).isDirectory == true,
              try url.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink == false,
              version(tool,at:url) == expected else {
            throw PetError("版本不符或暂不支持音羽集成，已停止安装和启动。")
        }
        try run("/usr/bin/codesign",["--verify","--deep","--strict",
            "-R=identifier \"\(tool.identifier)\" and certificate leaf = H\"\(tool.fingerprint)\"",url.path])
    }

    func install(_ release: ToolRelease) async throws {
        let tool = release.tool, fm = FileManager.default
        try fm.createDirectory(at:root,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let work = root.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try fm.createDirectory(at:work,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer { try? fm.removeItem(at:work) }
        let archive: URL
        if release.archive.isFileURL {
            guard builtIn(tool) == release else { throw PetError("找不到内置工具包。") }
            archive = release.archive
        } else {
            archive = try await release.download(in:work)
        }
        let staged = work.appendingPathComponent(tool.id+".app",isDirectory:true)
        if archive.pathExtension == "dmg" {
            let mount = work.appendingPathComponent("mount")
            try fm.createDirectory(at:mount,withIntermediateDirectories:false)
            try run("/usr/bin/hdiutil",["attach",archive.path,"-nobrowse","-noautoopen","-readonly","-mountpoint",mount.path])
            defer { try? run("/usr/bin/hdiutil",["detach",mount.path]) }
            try run("/usr/bin/ditto",[mount.appendingPathComponent(tool.id+".app").path,staged.path])
        } else {
            try run("/usr/bin/ditto",["-x","-k",archive.path,work.path])
        }
        try verify(tool,at:staged,expected:release.version)
        guard metadata(tool,at:staged)?.needsAdapterUpdate(for:tool) == false else {
            throw PetError("安装包缺少当前工具所需的音羽适配，已保留原有工具。")
        }
        try Task.checkCancellation()
        let destination = app(tool)
        let replacing = fm.fileExists(atPath:destination.path)
        if replacing {
            // Same upstream version may receive a newer, signed built-in adapter.
            guard let old = metadata(tool),
                  ToolRelease.newer(release.version,than:old.version) ||
                  (release.archive.isFileURL && release.version == old.version && old.needsAdapterUpdate(for:tool)) else {
                throw PetError("原有目录冲突或版本没有提高，已保留原文件。")
            }
            try verify(tool,at:destination,expected:old.version)
        }
        guard !isRunning(tool) else { throw PetError("请先保存工作并退出音羽中的 \(tool.id)，再更新。") }
        // Same-volume atomic swap. The previous verified copy moves to our private staging directory.
        guard renamex_np(staged.path,destination.path,UInt32(replacing ? RENAME_SWAP : RENAME_EXCL)) == 0
        else { throw PetError("安装失败，已保留原文件。") }
    }

    func running(_ tool: OtohaTool) -> NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier:tool.identifier).first {
            !$0.isTerminated && $0.bundleURL?.standardizedFileURL.path == app(tool).standardizedFileURL.path
        }
    }
    func isRunning(_ tool: OtohaTool) -> Bool { running(tool) != nil }
}
