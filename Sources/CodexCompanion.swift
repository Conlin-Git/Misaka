import Foundation
import Combine

/// The shortcut vocabulary is intentionally wider than Codex's public hook events.
enum CodexEvent: String, CaseIterable {
    case start, working, waiting, review, done, failed, interrupted
    var label: String {
        switch self {
        case .start: return "开始处理"
        case .working: return "处理中"
        case .waiting: return "等待确认"
        case .review: return "等待检查"
        case .done: return "本轮结束"
        case .failed: return "任务失败"
        case .interrupted: return "已中断"
        }
    }
    var symbol: String {
        switch self {
        case .start,.working: return "gearshape.2"
        case .waiting: return "hand.raised.fill"
        case .review: return "doc.text.magnifyingglass"
        case .done: return "checkmark.circle"
        case .failed: return "exclamationmark.triangle.fill"
        case .interrupted: return "pause.circle"
        }
    }
    var action: PetAction {
        switch self {
        case .start: return PetAction(rawValue:"Agreeing") ?? .peace
        case .working: return PetAction(rawValue:"Texting") ?? .hair
        case .waiting: return PetAction(rawValue:"Waving") ?? .peace
        case .review: return PetAction(rawValue:"Thinking") ?? .hair
        case .done: return .clap
        case .failed: return .annoyed
        case .interrupted: return PetAction(rawValue:"Shrugging") ?? .annoyed
        }
    }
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

    private func read() throws -> (data:Data?, root:Object, hooks:Object) {
        let data: Data
        do { data = try Data(contentsOf:file) }
        catch CocoaError.fileReadNoSuchFile { return (nil,[:],[:]) }
        guard let root = try JSONSerialization.jsonObject(with:data) as? Object,
              let hooks = (root["hooks"] ?? Object()) as? Object,
              CodexHook.allCases.allSatisfy({ hooks[$0.rawValue] == nil || hooks[$0.rawValue] is [Object] })
        else { throw PetError("无法识别 Codex 的 hooks.json，已保留原文件。") }
        return (data,root,hooks)
    }

    func installed() throws -> Set<CodexHook> {
        let hooks = try read().hooks
        return Set(CodexHook.allCases.filter { event in
            let groups = hooks[event.rawValue] as? [Object] ?? []
            return groups.contains { NSDictionary(dictionary:$0).isEqual(to:group()) }
        })
    }

    /// Append after existing groups to preserve their order and Codex trust indices.
    /// On disconnect only remove exact matches, never user-edited hooks.
    func setEnabled(_ enabled: Bool) throws {
        var (original,root,hooks) = try read()
        var changed = false
        for event in CodexHook.allCases {
            var groups = hooks[event.rawValue] as? [Object] ?? []
            let ours = group()
            let matches: (Object) -> Bool = { NSDictionary(dictionary:$0).isEqual(to:ours) }
            guard groups.contains(where:matches) != enabled else { continue }
            if enabled { groups.append(ours) } else { groups.removeAll(where:matches) }
            if groups.isEmpty { hooks.removeValue(forKey:event.rawValue) }
            else { hooks[event.rawValue] = groups }
            changed = true
        }
        guard changed else { return }
        root["hooks"] = hooks
        var output = try JSONSerialization.data(withJSONObject:root,options:[.prettyPrinted,.sortedKeys,.withoutEscapingSlashes])
        output.append(10)
        let fm = FileManager.default, folder = file.deletingLastPathComponent()
        try fm.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let temp = folder.appendingPathComponent(".otoha-\(UUID()).tmp")
        guard fm.createFile(atPath:temp.path,contents:output,attributes:[.posixPermissions:0o600])
        else { throw PetError("无法写入 Codex 配置目录。") }
        defer { try? fm.removeItem(at:temp) }
        if let original {
            guard try file.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile == true,
                  try Data(contentsOf:file) == original else {
                throw PetError("hooks.json 为链接或已发生变化，未覆盖。请检查后再试。")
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
    @Published private(set) var automatic: Bool
    @Published var dock: CodexDock {
        didSet {
            defaults.set(dock.rawValue,forKey:"codex.overlayDock")
            overlayStatus = .off
            realign = true
        }
    }
    @Published var overlayStatus = CodexOverlayWorker.Status.off
    var realign = true
    @Published private(set) var paused = false
    @Published var showCards: Bool { didSet { defaults.set(showCards,forKey:"codex.cards") } }
    var onEvent: ((CodexEvent)->Void)?
    private var observer: NSObjectProtocol?
    private var expiry: Timer?
    private static let channel = Notification.Name("local.misaka.desktop-pet.codex")

    init(defaults: UserDefaults, config: CodexHooks = .current) {
        self.defaults = defaults
        self.config = config
        dock = defaults.string(forKey:"codex.overlayDock").flatMap(CodexDock.init(rawValue:)) ?? .off
        enabled = defaults.bool(forKey:"codex.enabled")
        automatic = defaults.bool(forKey:"codex.automatic")
        showCards = defaults.object(forKey:"codex.cards") as? Bool ?? true
    }
    deinit { stop() }
    private func stop() {
        if let observer { DistributedNotificationCenter.default().removeObserver(observer) }
        observer = nil
        expiry?.invalidate()
        expiry = nil
    }
    func refresh() {
        guard enabled else { return }
        do {
            // Shortcut-only mode never even opens the user's hooks file.
            installed = automatic ? try config.installed() : []
            issue = nil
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
        if !value {
            // Always stop listening even if an external editor damaged hooks.json.
            let cleaned = !automatic || configure(false)
            stop()
            activities = []
            paused = false
            if cleaned { issue = nil }
        }
        enabled = value
        defaults.set(value,forKey:"codex.enabled")
        refresh()
    }
    @discardableResult func configure(_ automatic: Bool) -> Bool {
        guard enabled else { return false }
        do {
            if automatic && !FileManager.default.isExecutableFile(atPath:config.relay.path) {
                throw PetError("应用内缺少 otoha-codex，请重新安装完整应用。")
            }
            try config.setEnabled(automatic)
            self.automatic = automatic
            defaults.set(automatic,forKey:"codex.automatic")
            refresh()
            if !automatic { activities = []; scheduleExpiry() }
            return true
        } catch { issue = error.localizedDescription; return false }
    }
    func perform(_ command: CodexCommand) {
        guard enabled || command == .align else { return }
        switch command {
        case .align: if dock != .off { realign = true }
        case .pause: paused = true; stop(); activities = []
        case .resume: paused = false; refresh()
        case .clear: activities = []; scheduleExpiry()
        case let .update(event,thread,title): update(event,thread:thread,turn:nil,title:title)
        }
    }
    func receive(_ hook: CodexHook, thread: UUID, turn: UUID?) {
        let prior = activities.first { $0.thread == thread }
        // First tool completion signals work. Later completions must not resurrect a
        // dismissed card, interrupt another thread, or report success for the turn.
        if hook == .resumed && prior?.event != .waiting && prior?.event != .start { return }
        if hook != .start, let current = prior?.turn, let turn, turn != current { return }
        if prior?.event.finished == true && hook != .start { return }
        update(hook.event,thread:thread,turn:turn,title:nil)
    }
    private func update(_ event: CodexEvent, thread: UUID?, turn: UUID?, title: String?) {
        guard enabled, !paused else { return }
        let previous = activities.first { $0.thread == thread }
        let fallback = thread.map { "Codex · "+$0.uuidString.suffix(4).lowercased() } ?? "Codex"
        let card = CodexActivity(thread:thread,turn:turn ?? (event == .start ? nil : previous?.turn),
                                 title:title ?? previous?.title ?? fallback,event:event,date:Date())
        var list = activities.filter { $0.thread != thread }
        list.insert(card,at:0)
        activities = Array(list.prefix(12))
        scheduleExpiry()
        if previous?.event != event || card.date.timeIntervalSince(previous?.date ?? .distantPast) > 5 {
            onEvent?(event)
        }
    }
    func dismiss(_ id: String) {
        activities.removeAll { $0.id == id }
        scheduleExpiry()
    }
    private func scheduleExpiry() {
        expiry?.invalidate()
        func end(_ card: CodexActivity) -> Date {
            card.date.addingTimeInterval(card.event.finished ? 45 : 7200)
        }
        guard let date = activities.map(end).min() else { expiry = nil; return }
        let timer = Timer(fire:date,interval:0,repeats:false) { [weak self] _ in
            self?.activities.removeAll { end($0) <= Date() }
            self?.scheduleExpiry()
        }
        expiry = timer
        RunLoop.main.add(timer,forMode:.common)
    }
}
