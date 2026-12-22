import Foundation
import Combine

/// The shortcut vocabulary is intentionally wider than Codex's public hook events.
enum CodexEvent: String, CaseIterable {
    case start, working, waiting, question, review, done, failed, interrupted
    var label: String {
        switch self {
        case .start: return "开始处理"
        case .working: return "处理中"
        case .waiting: return "等待确认"
        case .question: return "等你回复"
        case .review: return "等待检查"
        case .done: return "本轮结束"
        case .failed: return "任务失败"
        case .interrupted: return "已中断"
        }
    }
    var action: PetAction {
        switch self {
        case .start: return PetAction(rawValue:"Agreeing") ?? .peace
        case .working: return PetAction(rawValue:"Texting") ?? .hair
        case .waiting: return PetAction(rawValue:"Waving") ?? .peace
        case .question: return PetAction(rawValue:"Hand_Raising") ?? .peace
        case .review: return PetAction(rawValue:"Thinking") ?? .hair
        case .done: return .clap
        case .failed: return .annoyed
        case .interrupted: return PetAction(rawValue:"Shrugging") ?? .annoyed
        }
    }
    var mood: FaceMood {
        switch self {
        case .start: return .confident
        case .working, .review: return .focused
        case .waiting, .question: return .smile
        case .done: return .delighted
        case .failed: return .angry
        case .interrupted: return .pout
        }
    }
    var line: String {
        switch self {
        case .start: return "Codex 收到啦，开工！"
        case .working: return "Codex 正在忙，我帮你盯着。"
        case .waiting: return "Codex 在等你确认权限。"
        case .question: return "Codex 有个问题想问你。"
        case .review: return "Codex 有消息，来看看吧。"
        case .done: return "Codex 这一轮结束啦，来看看吧！"
        case .failed: return "这次没跑完，去 Codex 看看原因吧。"
        case .interrupted: return "Codex 已经停下来了。"
        }
    }
    var needsAttention: Bool { self == .waiting || self == .question || self == .review }
    var finished: Bool { self == .done || self == .failed || self == .interrupted }
}

enum CodexCommand: Equatable {
    case pause, resume, clear, align
    case update(CodexEvent, UUID?, String?)
    init?(_ url: URL) {
        guard url.pathComponents.count == 2, url.user == nil, url.port == nil else { return nil }
        let name = url.lastPathComponent.lowercased()
        switch name {
        case "pause": self = .pause
        case "resume": self = .resume
        case "clear": self = .clear
        case "align": self = .align
        default:
            guard let event = CodexEvent(rawValue:name) else { return nil }
            let query = URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems ?? []
            let raw = query.first { $0.name == "thread" }?.value
            let thread = raw.flatMap(UUID.init(uuidString:))
            guard raw == nil || thread != nil else { return nil }
            let text = query.first { $0.name == "title" }?.value ?? ""
            let title = String(text.components(separatedBy:.controlCharacters).joined(separator:" ")
                .trimmingCharacters(in:.whitespacesAndNewlines).prefix(40))
            self = .update(event,thread,title.isEmpty ? nil : title)
        }
    }
}

enum CodexHook: String, CaseIterable {
    case start = "UserPromptSubmit", waiting = "PermissionRequest", resumed = "PostToolUse"
    case stop = "Stop", interrupted = "Interrupt"
    var event: CodexEvent {
        switch self {
        case .start: return .start
        case .waiting: return .waiting
        case .resumed: return .working
        case .stop: return .done
        case .interrupted: return .interrupted
        }
    }
}

struct CodexHooks {
    typealias Object = [String:Any]
    let file: URL
    let relay: URL

    init(home: URL, relay: URL) {
        file = home.appendingPathComponent("hooks.json")
        self.relay = relay
    }
    static var current: Self {
        let path = ProcessInfo.processInfo.environment["CODEX_HOME"] ?? ""
        let home = path.hasPrefix("/") ? URL(fileURLWithPath:path) :
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
        return Self(home:home,relay:Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/otoha-codex"))
    }

    private func group() -> Object {
        let command = "'" + relay.path.replacingOccurrences(of:"'",with:"'\\''") + "'"
        return ["hooks":[["type":"command", "command":command, "async":true, "timeout":2] as Object]]
    }

    private var settings: HookSettings {
        HookSettings(file:file,groups:Dictionary(uniqueKeysWithValues:CodexHook.allCases.map { ($0.rawValue,group()) }))
    }

    func installed() throws -> Set<CodexHook> {
        Set(try settings.installed().compactMap(CodexHook.init(rawValue:)))
    }
    func setEnabled(_ enabled: Bool) throws { try settings.setEnabled(enabled) }
}

/// Both integrations preserve unrelated groups and remove only exact matches.
struct HookSettings {
    typealias Object = [String:Any]
    let file: URL
    let groups: [String:Object]

    static func claude(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Self {
        let events = ["UserPromptSubmit":"start", "Notification":"waiting", "Stop":"done"]
        let groups: [String:Object] = events.mapValues { event in
            let command = "/usr/bin/open -g 'otoha://agent/\(event)?title=Claude%20Code'"
            return ["hooks":[["type":"command","command":command,"timeout":5] as Object]]
        }
        return Self(file:home.appendingPathComponent(".claude/settings.json"),groups:groups)
    }

    private func read() throws -> (data:Data?, root:Object, hooks:Object) {
        let data: Data
        do { data = try Data(contentsOf:file) }
        catch CocoaError.fileReadNoSuchFile { return (nil,[:],[:]) }
        guard let root = try JSONSerialization.jsonObject(with:data) as? Object,
              let hooks = (root["hooks"] ?? Object()) as? Object,
              groups.keys.allSatisfy({ hooks[$0] == nil || hooks[$0] is [Object] })
        else { throw PetError("无法识别通知配置，已保留原文件。") }
        return (data,root,hooks)
    }

    func installed() throws -> Set<String> {
        let hooks = try read().hooks
        return Set(groups.compactMap { event, ours in
            let existing = hooks[event] as? [Object] ?? []
            return existing.contains { NSDictionary(dictionary:$0).isEqual(to:ours) } ? event : nil
        })
    }

    /// Append after existing groups to preserve their order and trust indices.
    func setEnabled(_ enabled: Bool) throws {
        var (original,root,hooks) = try read()
        var changed = false
        for (event,ours) in groups {
            var groups = hooks[event] as? [Object] ?? []
            let matches: (Object) -> Bool = { NSDictionary(dictionary:$0).isEqual(to:ours) }
            guard groups.contains(where:matches) != enabled else { continue }
            if enabled { groups.append(ours) } else { groups.removeAll(where:matches) }
            if groups.isEmpty { hooks.removeValue(forKey:event) }
            else { hooks[event] = groups }
            changed = true
        }
        guard changed else { return }
        root["hooks"] = hooks.isEmpty ? nil : hooks
        var output = try JSONSerialization.data(withJSONObject:root,options:[.prettyPrinted,.sortedKeys,.withoutEscapingSlashes])
        output.append(10)
        let fm = FileManager.default, folder = file.deletingLastPathComponent()
        try fm.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let temp = folder.appendingPathComponent(".otoha-\(UUID()).tmp")
        guard fm.createFile(atPath:temp.path,contents:output,attributes:[.posixPermissions:0o600])
        else { throw PetError("无法写入通知配置目录。") }
        defer { try? fm.removeItem(at:temp) }
        if let original {
            guard try file.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile == true,
                  try Data(contentsOf:file) == original else {
                throw PetError("通知配置为链接或已发生变化，未覆盖。请检查后再试。")
            }
            guard rename(temp.path,file.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue:errno) ?? .EIO) }
        } else {
            try fm.moveItem(at:temp,to:file)
        }
    }
}

struct CodexActivity: Identifiable, Equatable {
    let thread: UUID?
    let turn: UUID?
    let title: String
    let event: CodexEvent
    let date: Date
    var id: String { thread?.uuidString.lowercased() ?? "shortcut" }
    var link: URL? { thread.flatMap { URL(string:"codex://threads/"+$0.uuidString.lowercased()) } }
    var summary: String { title+" · "+event.label }
}

/// Main-thread state. Cards expire in memory. Nothing about tasks goes into preferences.
final class CodexCompanion: ObservableObject {
    let config: CodexHooks
    private let defaults: UserDefaults
    @Published private(set) var installed = Set<CodexHook>()
    @Published private(set) var issue: String?
    @Published private(set) var activities: [CodexActivity] = []
    @Published private(set) var enabled: Bool
    @Published var dockPreference: CodexDock {
        didSet {
            defaults.set(dockPreference.rawValue,forKey:"codex.overlayDock")
            overlayStatus = .off
            realign = true
        }
    }
    var dock: CodexDock { enabled ? dockPreference : .off }
    @Published var overlayStatus = CodexOverlayWorker.Status.off
    var realign = true
    var onDisconnect: (() -> Void)?
    @Published private(set) var paused = false
    @Published private(set) var feedReady = false
    @Published private(set) var feedUnavailable = false
    var onEvent: ((CodexActivity, String?)->Void)?
    private let feedQueue = DispatchQueue(label:"otoha.codex.feed",qos:.utility)
    private var feedTimer: DispatchSourceTimer?
    private var generation = 0
    private var observer: NSObjectProtocol?
    private var expiry: Timer?
    private static let channel = Notification.Name("local.misaka.desktop-pet.codex")

    init(defaults: UserDefaults, config: CodexHooks = .current) {
        self.defaults = defaults
        self.config = config
        // Older, partial opt-ins did not authorize both message previews and hook installation.
        dockPreference = defaults.string(forKey:"codex.overlayDock").flatMap(CodexDock.init(rawValue:)) ?? .feet
        enabled = defaults.bool(forKey:"codex.connected")
        if !enabled && (defaults.bool(forKey:"codex.automatic") || defaults.bool(forKey:"codex.cleanupPending")) {
            issue = "之前的 Codex 通知命令可能仍在配置中。"
        }
    }
    deinit { stop() }
    private func stopFeed() {
        generation += 1
        feedTimer?.cancel()
        feedTimer = nil
        feedUnavailable = false
        feedReady = false
    }
    private func startFeed() {
        guard enabled, !paused, feedTimer == nil else { return }
        let token = generation
        var feed = CodexFeed(home:config.file.deletingLastPathComponent(),previews:true)
        let timer = DispatchSource.makeTimerSource(queue:feedQueue)
        timer.schedule(deadline:.now(),repeating:1.5,leeway:.milliseconds(250))
        var unavailable: Bool?
        timer.setEventHandler { [weak self] in
            let changes = feed.poll()
            guard changes?.isEmpty == false || unavailable != (changes == nil) else { return }
            unavailable = changes == nil
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == token else { return }
                if self.feedUnavailable != (changes == nil) { self.feedUnavailable = changes == nil }
                if self.feedReady != (changes != nil) { self.feedReady = changes != nil }
                changes?.forEach { self.receive($0) }
            }
        }
        feedTimer = timer
        timer.resume()
    }
    private func stop() {
        stopFeed()
        if let observer { DistributedNotificationCenter.default().removeObserver(observer) }
        observer = nil
        expiry?.invalidate()
        expiry = nil
    }
    /// Checking status never writes to Codex. Only the master switch or an explicit retry can do so.
    func refresh() {
        guard enabled else { return }
        startFeed()
        do {
            installed = try config.installed()
            if !FileManager.default.isExecutableFile(atPath:config.relay.path) {
                issue = "应用内缺少 otoha-codex，请重新安装完整应用。"
            } else {
                issue = installed.count == CodexHook.allCases.count ? nil : "Codex 的通知命令不完整。"
            }
        } catch {
            installed = []
            issue = error.localizedDescription
        }
        if installed.isEmpty || paused {
            if let observer { DistributedNotificationCenter.default().removeObserver(observer) }
            observer = nil
        } else if observer == nil {
            observer = DistributedNotificationCenter.default().addObserver(forName:Self.channel,object:nil,queue:.main) { [weak self] note in
                guard let self, let info = note.userInfo,
                      let raw = info["event"] as? String, let hook = CodexHook(rawValue:raw), self.installed.contains(hook),
                      let id = info["thread"] as? String, let thread = UUID(uuidString:id) else { return }
                let turn = (info["turn"] as? String).flatMap(UUID.init(uuidString:))
                self.receive(hook,thread:thread,turn:turn)
            }
        }
    }
    func setEnabled(_ value: Bool) {
        guard enabled != value || issue != nil else { return }
        enabled = value
        defaults.set(value,forKey:"codex.connected")
        overlayStatus = .off
        realign = true
        paused = false
        if !value {
            // Stop immediately even when hooks.json has been edited or become unreadable.
            stop()
            activities = []
            installed = []
            onDisconnect?()
        }
        do {
            if value && !FileManager.default.isExecutableFile(atPath:config.relay.path) {
                throw PetError("应用内缺少 otoha-codex，请重新安装完整应用。")
            }
            try config.setEnabled(value)
            defaults.removeObject(forKey:"codex.automatic")
            defaults.removeObject(forKey:"codex.cleanupPending")
            issue = nil
            refresh()
        } catch {
            // The local feed and overlay can still run without the command relay.
            if value { startFeed() }
            else { defaults.set(true,forKey:"codex.cleanupPending") }
            issue = error.localizedDescription
        }
    }
    func perform(_ command: CodexCommand) {
        switch command {
        case let .update(event,thread,title): update(event,thread:thread,turn:nil,title:title,external:true)
        case .clear: activities = []; scheduleExpiry()
        case .align: if dock != .off { realign = true }
        case .pause: if enabled { paused = true; stop(); activities = [] }
        case .resume: if enabled { paused = false; refresh() }
        }
    }
    func receive(_ hook: CodexHook, thread: UUID, turn: UUID?) {
        let prior = activities.first { $0.thread == thread }
        // First tool completion signals work. Later completions must not resurrect a
        // dismissed card, interrupt another thread, or report success for the turn.
        if hook == .start, let turn, prior?.turn == turn, prior?.event.finished == false { return }
        if hook == .resumed && prior?.event != .waiting && prior?.event != .start { return }
        if hook != .start, let current = prior?.turn, let turn, turn != current { return }
        if prior?.event.finished == true && hook != .start { return }
        update(hook.event,thread:thread,turn:turn,title:nil)
    }
    func receive(_ change: CodexFeed.Update) {
        let prior = activities.first { $0.thread == change.thread }
        if let prior, prior.turn == change.turn {
            // A pending permission belongs to Hooks. An ordinary activity tick, or a reply written before the
            // question and read after it, cannot resolve it; a reply written since then means it was answered.
            if prior.event == .waiting && !change.event.finished && (change.replied ?? .distantPast) <= prior.date { return }
            if prior.event.finished && !change.event.finished { return }
            if prior.event == change.event && !change.newMessage { return }
            if prior.event == .working && change.event == .start { return }
        }
        update(change.event,thread:change.thread,turn:change.turn,title:nil,
               preview:change.preview,newMessage:change.newMessage)
    }
    private func update(_ event: CodexEvent, thread: UUID?, turn: UUID?, title: String?,
                        preview: String? = nil, newMessage: Bool = false, external: Bool = false) {
        guard enabled || external, !paused else { return }
        let previous = activities.first { $0.thread == thread }
        let fallback = thread.map { "Codex · "+$0.uuidString.suffix(4).lowercased() } ?? "Codex"
        let card = CodexActivity(thread:thread,turn:turn ?? (event == .start ? nil : previous?.turn),
                                 title:title ?? previous?.title ?? fallback,event:event,date:Date())
        var list = activities.filter { $0.thread != thread }
        list.insert(card,at:0)
        activities = Array(list.prefix(12))
        scheduleExpiry()
        // A new progress line may warrant another reaction. Never repeat an end
        // notice when the same turn also arrives through the asynchronous relay.
        let elapsed = card.date.timeIntervalSince(previous?.date ?? .distantPast)
        let repeatNotice = newMessage ? (event.needsAttention || (event == .working && elapsed > 30)) : elapsed > 5
        if previous?.event != event || previous?.turn != card.turn || preview != nil || repeatNotice {
            onEvent?(card,preview)
        }
    }
    private func scheduleExpiry() {
        expiry?.invalidate()
        guard let date = activities.map(Self.end).min() else { expiry = nil; return }
        let timer = Timer(fire:date,interval:0,repeats:false) { [weak self] _ in
            self?.expire()
            self?.scheduleExpiry()
        }
        expiry = timer
        RunLoop.main.add(timer,forMode:.common)
    }
    /// Timers stand still while the Mac sleeps; called after wake as well, so old cards do not outlive the night.
    func expire(now: Date = Date()) {
        guard activities.contains(where:{ Self.end($0) <= now }) else { return }
        activities.removeAll { Self.end($0) <= now }
    }
    private static func end(_ card: CodexActivity) -> Date {
        card.date.addingTimeInterval(card.event.finished ? 45 : 7200)
    }
}
