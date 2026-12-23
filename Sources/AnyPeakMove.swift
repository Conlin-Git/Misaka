import SwiftUI
import UniformTypeIdentifiers

/// AnyPeak used to be one of the pet's tools and is its own application now. The copy in the pet's folder may be
/// the only one the user has, and files may still open with it, so it is removed only after the application is in place.
final class AnyPeakMove: ObservableObject {
    /// What touches the rest of the system. Tests replace all of it.
    struct System {
        var isRunning: (URL) -> Bool
        var handler: (UTType) -> URL?
        var setHandler: (URL,UTType) async throws -> Void
        var register: (URL,Bool) -> Void

        static let live = System(isRunning: { app in
            NSRunningApplication.runningApplications(withBundleIdentifier:identifier).contains {
                !$0.isTerminated && $0.bundleURL?.standardizedFileURL.path == app.standardizedFileURL.path
            }
        }, handler: { NSWorkspace.shared.urlForApplication(toOpen:$0) },
        setHandler: { try await NSWorkspace.shared.setDefaultApplication(at:$0,toOpen:$1) },
        register: { app,add in
            let tool = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
            try? run(tool,[add ? "-f" : "-u",app.path])
        })
    }

    static let identifier = "com.conlin.MarkPeak"
    static let page = URL(string:"https://github.com/Conlin-Git/MarkPeak/releases/latest")!
    private static let fingerprint = "20D8CBE83A71204EFEEC8D1BD1687EFA23B424BE"
    private static let key = "5Z0Rlpaauw6OpEE3aRBM8fYilyAznqOa2kVOOoFatxI="
    /// Everything AnyPeak offers to open by default.
    private static let types: [UTType] = ["md","txt","json","yaml","xml","log","toml","ini","pdf","png","jpg","heic","webp","gif","tiff","bmp","avif","svg",
        "psd","dng","livp","xlsx","xls","csv","tsv","docx","doc","rtf","mp4","mov","m4v","mp3","m4a","wav","flac","zip","tar","gz","tgz","7z",
        "epub","webarchive","mhtml","plist","sqlite","jsonl"].compactMap { UTType(filenameExtension:$0) }

    static var supported: Bool { if #available(macOS 14.0, *) { return true } else { return false } }

    let app: URL
    private let old: URL
    private let defaults: UserDefaults
    private let system: System
    private let session: URLSession
    private var settling = false
    private var ready = false
    /// The pet's own copy is still there.
    @Published private(set) var leftover: Bool
    @Published private(set) var installed = false
    @Published private(set) var busy = false
    @Published private(set) var error: String?
    /// Asks whether to install the application. Returns true for yes.
    var ask: @MainActor () -> Bool = AnyPeakMove.askUser

    init(root: URL, defaults: UserDefaults, session: URLSession = .shared,
         app: URL = URL(fileURLWithPath:"/Applications/MarkPeak.app",isDirectory:true), system: System = .live) {
        old = root.appendingPathComponent("MarkPeak.app",isDirectory:true)
        (self.app,self.defaults,self.session,self.system) = (app,defaults,session,system)
        leftover = FileManager.default.fileExists(atPath:old.path)
        if !leftover { forget() }
    }

    func start() {
        ready = true
        settle()
    }

    /// Called at launch, when an application starts or quits, and after an installation.
    func settle() {
        guard ready, leftover, !settling, !busy else { return }
        settling = true
        Task { @MainActor in
            await tidy()
            settling = false
        }
    }

    @MainActor func tidy() async {
        let app = self.app
        installed = await Task.detached { Self.isApplication(app) }.value
        guard FileManager.default.fileExists(atPath:old.path) else { leftover = false; forget(); return }
        let opened = Self.types.filter { opensOld($0) }
        // Nothing depends on a copy that is switched off and opens no files.
        guard installed || !(defaults.bool(forKey:"tools.enabled.MarkPeak") || !opened.isEmpty) else { offerOnce(); return }
        // Its documents may be open. It leaves by itself a few minutes after the last window closed, and we come back then.
        guard !system.isRunning(old) else { return }
        do {
            // Out of the way in one step, so nothing can start it halfway through.
            let gone = old.deletingLastPathComponent().appendingPathComponent(UUID().uuidString,isDirectory:true)
            system.register(old,false)
            try FileManager.default.moveItem(at:old,to:gone)
            try? FileManager.default.removeItem(at:gone)
            leftover = false
            forget()
            guard installed else { return }
            // Only now: both copies share an identifier, and the system ignores the choice while the old one still opens the files.
            system.register(app,true)
            var missed = [String]()
            for type in opened where await !handOver(type) { missed.append(type.preferredFilenameExtension ?? type.identifier) }
            if !missed.isEmpty { error = "没能接管 " + missed.joined(separator:"、") + "，可在 AnyPeak 的设置里设为默认" }
        } catch { self.error = "旧副本没有移除：" + error.localizedDescription }
    }

    /// The answer takes a moment to change.
    @MainActor private func handOver(_ type: UTType) async -> Bool {
        for _ in 0..<3 {
            try? await system.setHandler(app,type)
            for _ in 0..<10 {
                if system.handler(type)?.standardizedFileURL.path == app.standardizedFileURL.path { return true }
                try? await Task.sleep(nanoseconds:150_000_000)
            }
        }
        return false
    }

    private func opensOld(_ type: UTType) -> Bool { system.handler(type)?.standardizedFileURL.path == old.standardizedFileURL.path }

    /// Only what the pet stored about the tool. AnyPeak's own preferences stay for the application.
    private func forget() {
        for name in ["enabled","start","remote","checked","retry","reminded","reminderDate","skip"] { defaults.removeObject(forKey:"tools."+name+".MarkPeak") }
    }

    @MainActor private func offerOnce() {
        guard Self.supported, !defaults.bool(forKey:"tools.anypeak.offered") else { return }
        // A modal alert opened from this task would hold the main queue, which also draws the pet.
        RunLoop.main.perform { [weak self] in
            MainActor.assumeIsolated {
                guard let self, NSApp.modalWindow == nil, !self.busy else { return }
                self.defaults.set(true,forKey:"tools.anypeak.offered")
                if self.ask() { self.install() }
            }
        }
    }
    @MainActor private static func askUser() -> Bool {
        let alert = NSAlert()
        alert.messageText = "AnyPeak 现在是独立应用"
        alert.informativeText = "音羽不再内置它。点「安装」会下载正式版、校验签名并放进「应用程序」，原来的设置和默认打开方式都保留，音羽里的旧副本随后移除。\n\n暂时不装也可以继续用旧副本，只是不再更新。之后可以在「设置 → 工具」里安装。"
        alert.addButton(withTitle:"安装")
        alert.addButton(withTitle:"以后再说").keyEquivalent = "\u{1b}"
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// Opens the application, or installs it after asking.
    func open() {
        guard !busy, Self.supported else { return }
        Task { @MainActor in
            let app = self.app
            installed = await Task.detached { Self.isApplication(app) }.value
            if installed {
                do { _ = try await NSWorkspace.shared.openApplication(at:app,configuration:.init()) } catch { self.error = error.localizedDescription }
            } else {
                RunLoop.main.perform { [weak self] in
                    MainActor.assumeIsolated { if let self, NSApp.modalWindow == nil, self.ask() { self.install() } }
                }
            }
        }
    }

    func install() {
        guard !busy else { return }
        Task { @MainActor in await installNow() }
    }
    @MainActor func installNow() async {
        busy = true
        error = nil
        do {
            let app = self.app, session = self.session
            if !(await Task.detached { Self.isApplication(app) }.value) {
                guard !FileManager.default.fileExists(atPath:app.path) else { throw PetError("「应用程序」里已有同名的其他应用，没有替换它。") }
                try await Self.fetch(to:app,session:session)
                system.register(app,true)
            }
            installed = true
        } catch { self.error = error.localizedDescription }
        busy = false
        settle()
    }

    /// The independent application, signed by the same identity. A copy made for the pet does not count.
    static func isApplication(_ url: URL, version: String? = nil) -> Bool {
        guard let data = try? Data(contentsOf:url.appendingPathComponent("Contents/Info.plist")),
              let info = try? PropertyListSerialization.propertyList(from:data,format:nil) as? [String:Any],
              info["CFBundleIdentifier"] as? String == identifier, info["OtohaHostProtocol"] == nil,
              version == nil || info["CFBundleShortVersionString"] as? String == version else { return false }
        return (try? run("/usr/bin/codesign",["--verify","--deep","--strict",
            "-R=identifier \"\(identifier)\" and certificate leaf = H\"\(fingerprint)\"",url.path])) != nil
    }

    private static func run(_ path: String, _ args: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath:path)
        process.arguments = args
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw PetError("安装包解包或签名校验失败，已停止安装。") }
    }

    /// The version and files of the latest release. Anything unexpected is refused.
    static func parse(_ data: Data) throws -> (version: String, archive: URL, size: Int) {
        struct Feed: Decodable {
            struct Asset: Decodable { let name: String, size: Int, browser_download_url: URL }
            let tag_name: String, draft: Bool, prerelease: Bool, assets: [Asset]
        }
        let feed = try JSONDecoder().decode(Feed.self,from:data)
        let version = String(feed.tag_name.dropFirst()), name = "MarkPeak-\(version).zip"
        func asset(_ file: String) -> Feed.Asset? {
            feed.assets.first { $0.name == file && $0.browser_download_url.absoluteString == "https://github.com/Conlin-Git/MarkPeak/releases/download/v\(version)/"+file }
        }
        guard !feed.draft, !feed.prerelease, ToolRelease.valid(version), feed.tag_name == "v"+version,
              let file = asset(name), (1...128*1024*1024).contains(file.size), let sig = asset(name+".sig"), (1...128).contains(sig.size)
        else { throw PetError("未找到有签名的正式版安装包。") }
        return (version,file.browser_download_url,file.size)
    }

    private static func fetch(to app: URL, session: URLSession) async throws {
        var request = URLRequest(url:URL(string:"https://api.github.com/repos/Conlin-Git/MarkPeak/releases/latest")!,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:18)
        request.setValue("Misaka-Tools",forHTTPHeaderField:"User-Agent")
        let (data,response) = try await session.data(for:request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw PetError("无法获取 AnyPeak，请稍后重试。") }
        let release = try parse(data)
        // On the same volume, so the last step is a rename.
        let work = try FileManager.default.url(for:.itemReplacementDirectory,in:.userDomainMask,appropriateFor:app,create:true)
        defer { try? FileManager.default.removeItem(at:work) }
        let archive = try await ToolRelease.fetch(release.archive,size:release.size,key:key,in:work,session:session)
        try run("/usr/bin/ditto",["-x","-k",archive.path,work.path])
        let staged = work.appendingPathComponent("MarkPeak.app",isDirectory:true)
        guard isApplication(staged,version:release.version) else { throw PetError("安装包签名校验失败，已停止安装。") }
        try FileManager.default.moveItem(at:staged,to:app)
    }
}

/// One quiet line below the tools.
struct AnyPeakRow: View {
    @ObservedObject var move: AnyPeakMove

    var body: some View {
        Button { move.open() } label: {
            Label {
                VStack(alignment:.leading,spacing:3) {
                    Text("AnyPeak")
                    Text(status).font(.caption).foregroundStyle(move.error == nil ? Color.secondary : .red).lineLimit(2)
                }.padding(.vertical,4)
            } icon: {
                Image(systemName:"doc.richtext")
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(move.busy || !AnyPeakMove.supported)
        .help(move.error ?? "文件预览与编辑，现在是独立应用")
        .contextMenu { Button("打开下载页") { NSWorkspace.shared.open(AnyPeakMove.page) } }
        .task {
            let app = move.app
            move.found(await Task.detached { AnyPeakMove.isApplication(app) }.value)
        }
    }
    private var status: String {
        if !AnyPeakMove.supported { return "需要 macOS 14" }
        if move.busy { return "正在下载并校验签名…" }
        if let error = move.error { return error }
        return move.installed ? "打开" : "安装…"
    }
}

extension AnyPeakMove {
    func found(_ value: Bool) { if !busy, installed != value { installed = value } }
}
