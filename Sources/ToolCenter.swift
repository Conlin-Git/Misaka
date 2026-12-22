import SwiftUI

final class ToolCenter: ObservableObject {
    struct State {
        var enabled = false
        var installed: String?
        var remote: ToolRelease?
        var busy: String?
        var checking = false
        var checkError: String?
        var error: String?
        var running = false
        var autoStart = false
    }

    let packages: ToolPackages
    private let defaults: UserDefaults
    private let session: URLSession
    @Published private(set) var states: [OtohaTool:State] = [:]
    private var observers = [NSObjectProtocol]()
    private let seeds: [OtohaTool:ToolRelease]
    private var shuttingDown = false
    private var started = false
    private var wake: Task<Void,Never>?
    @Published var automatic: Bool {
        didSet {
            defaults.set(automatic,forKey:"tools.automatic")
            schedule()
        }
    }
    @Published private(set) var updatingAll = false

    init(directory: URL, defaults: UserDefaults, resources: URL = Bundle.main.resourceURL!, session: URLSession = .shared) {
        automatic = defaults.object(forKey:"tools.automatic") as? Bool ?? true
        self.session = session
        self.defaults = defaults
        let packages = ToolPackages(root:directory.appendingPathComponent("Tools.noindex"),
                                archives:resources.appendingPathComponent("ToolArchives"))
        self.packages = packages
        seeds = Dictionary(uniqueKeysWithValues: OtohaTool.allCases.compactMap { tool in
            packages.builtIn(tool).map { (tool,$0) }
        })
        for tool in OtohaTool.allCases {
            states[tool] = State(enabled:defaults.bool(forKey:"tools.enabled."+tool.id),
                                 installed:packages.version(tool),running:packages.isRunning(tool),
                                 autoStart:defaults.bool(forKey:"tools.start."+tool.id))
        }
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification,NSWorkspace.didTerminateApplicationNotification] {
            observers.append(center.addObserver(forName:name,object:nil,queue:.main) { [weak self] note in
                guard let self, let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                      let tool = OtohaTool.allCases.first(where:{ app.bundleURL?.path == packages.app($0).path })
                else { return }
                self.states[tool]?.running = packages.isRunning(tool)
            })
        }
    }
    deinit { wake?.cancel(); observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) } }

    func bundled(_ tool: OtohaTool) -> ToolRelease? { seeds[tool] }

    subscript(tool: OtohaTool) -> State { states[tool] ?? State() }

    func pending(_ tool: OtohaTool) -> ToolRelease? {
        let state = self[tool]
        let candidate = [seeds[tool],state.remote].compactMap { $0 }
            .max { ToolRelease.newer($1.version,than:$0.version) }
        guard let candidate, let installed = state.installed,
              ToolRelease.newer(candidate.version,than:installed) else { return nil }
        return candidate
    }
    func setAutoStart(_ tool: OtohaTool, _ value: Bool) {
        defaults.set(value,forKey:"tools.start."+tool.id)
        states[tool]?.autoStart = value
    }
    func setEnabled(_ tool: OtohaTool, _ value: Bool) {
        guard self[tool].busy == nil, !value || tool.supported else { return }
        if !value { quit(tool) }
        defaults.set(value,forKey:"tools.enabled."+tool.id)
        states[tool]?.enabled = value
        states[tool]?.error = nil
        if value && self[tool].installed == nil { install(tool) }
        schedule()
    }

    func start() {
        for tool in OtohaTool.allCases where self[tool].enabled && tool.supported {
            if self[tool].autoStart && tool != .mark && self[tool].installed != nil {
                open(tool,destination:.background)
            }
        }
        started = true
        schedule()
    }

    private var eligible: [OtohaTool] {
        OtohaTool.allCases.filter { $0.supported && self[$0].enabled && self[$0].installed != nil }
    }
    var updates: [ToolRelease] {
        eligible.compactMap { self[$0].busy == nil ? pending($0) : nil }
    }
    func delay(_ tool: OtohaTool, now: Date = Date()) -> TimeInterval {
        let retry = defaults.double(forKey:"tools.retry."+tool.id)
        if retry > 0 { return min(3600,max(0,retry-now.timeIntervalSince1970)) }
        return min(86400,max(0,defaults.double(forKey:"tools.checked."+tool.id)+86400-now.timeIntervalSince1970))
    }
    func shouldNotify(_ release: ToolRelease, now: Date = Date()) -> Bool {
        let id = release.tool.id
        return automatic && defaults.string(forKey:"tools.skip."+id) != release.version &&
            (defaults.string(forKey:"tools.reminded."+id) != release.version ||
             now.timeIntervalSince1970 - defaults.double(forKey:"tools.reminderDate."+id) >= 86400)
    }
    private func schedule(minimum: TimeInterval = 5) {
        wake?.cancel()
        guard started, !shuttingDown, automatic, !eligible.isEmpty else { return }
        let seconds = updates.contains(where:{ shouldNotify($0) }) ? minimum :
            max(minimum,eligible.map { delay($0) }.min() ?? 86400)
        wake = Task { @MainActor [weak self] in
            do { try await Task.sleep(for:.seconds(seconds)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            for tool in self.eligible where self.delay(tool) == 0 {
                guard !Task.isCancelled else { return }
                await self.refresh(tool,manual:false)
            }
            guard !Task.isCancelled, self.automatic, !self.shuttingDown else { return }
            let offers = self.updates.filter { self.shouldNotify($0) }
            if !offers.isEmpty && NSApp.modalWindow == nil && !self.updatingAll {
                // A modal alert opened from this task would hold the main queue, which also draws the pet
                // and delivers shortcuts, until it closes. Opened from the run loop, both keep going.
                RunLoop.main.perform { [weak self] in self?.offer(offers,automatic:true) }
            }
            self.schedule(minimum:60)
        }
    }

    func offer(_ releases: [ToolRelease], automatic: Bool) {
        guard !releases.isEmpty, !updatingAll else { return }
        let alert = NSAlert()
        alert.messageText = "音羽有 \(releases.count) 个工具可更新"
        alert.informativeText = releases.map { release in
            let remote = self[release.tool].remote
            let text = remote?.version == release.version ? remote?.notes ?? "" : release.notes
            let notes = text.split(separator:"\n").filter { $0.hasPrefix("- ") }.prefix(2).joined(separator:"\n")
            return "\(release.tool.id)  \(self[release.tool].installed ?? "") → \(release.version)" +
                (notes.isEmpty ? "" : "\n"+String(notes.prefix(180)))
        }.joined(separator:"\n\n") + "\n\n请先保存文稿并结束录制。正在运行的工具会正常退出，更新后重新打开。"
        alert.addButton(withTitle:"立即更新")
        alert.addButton(withTitle:automatic ? "稍后提醒" : "取消").keyEquivalent = "\u{1b}"
        if automatic { alert.addButton(withTitle:"跳过这些版本") }
        let choice = alert.runModal()
        for release in releases where automatic {
            let id = release.tool.id
            defaults.set(release.version,forKey:"tools.reminded."+id)
            defaults.set(Date().timeIntervalSince1970,forKey:"tools.reminderDate."+id)
            if choice == .alertThirdButtonReturn { defaults.set(release.version,forKey:"tools.skip."+id) }
        }
        if choice == .alertFirstButtonReturn { installAll(releases) }
    }

    func installAll(_ releases: [ToolRelease]) {
        guard !updatingAll else { return }
        updatingAll = true
        Task { @MainActor in
            defer { updatingAll = false }
            for release in releases {
                guard !shuttingDown else { break }
                guard pending(release.tool)?.version == release.version else { continue }
                await apply(release.tool,candidate:release,quitFirst:true)
            }
        }
    }

    private func perform(_ tool: OtohaTool, _ status: String,
                         action: @escaping @MainActor () async throws -> Void) {
        guard self[tool].busy == nil else { return }
        states[tool]?.busy = status
        states[tool]?.error = nil
        Task { @MainActor in
            defer { states[tool]?.busy = nil }
            do { try await action() }
            catch { states[tool]?.error = error.localizedDescription }
        }
    }

    func check(_ tool: OtohaTool) {
        guard !self[tool].checking else { return }
        states[tool]?.checking = true
        Task { @MainActor in
            await refresh(tool,manual:true)
            schedule()
        }
    }
    @MainActor private func refresh(_ tool: OtohaTool, manual: Bool) async {
        if !manual && self[tool].checking { return }
        states[tool]?.checking = true
        states[tool]?.checkError = nil
        defer { states[tool]?.checking = false }
        do {
            let latest = try await ToolRelease.latest(tool,session:session)
            states[tool]?.remote = latest
            defaults.set(Date().timeIntervalSince1970,forKey:"tools.checked."+tool.id)
            defaults.removeObject(forKey:"tools.retry."+tool.id)
            if manual, let release = pending(tool) {
                defaults.set(release.version,forKey:"tools.reminded."+tool.id)
                defaults.set(Date().timeIntervalSince1970,forKey:"tools.reminderDate."+tool.id)
            }
        } catch {
            guard !Task.isCancelled else { return }
            defaults.set(Date().timeIntervalSince1970+3600,forKey:"tools.retry."+tool.id)
            if manual { states[tool]?.checkError = error.localizedDescription }
        }
    }
    func checkAll() { OtohaTool.allCases.forEach { check($0) } }

    func install(_ tool: OtohaTool, quitFirst: Bool = false) {
        guard self[tool].enabled, tool.supported, self[tool].busy == nil else { return }
        let candidate = self[tool].installed == nil ? seeds[tool] : pending(tool)
        states[tool]?.busy = "正在准备安装…"
        Task { @MainActor in
            states[tool]?.busy = nil
            await apply(tool,candidate:candidate,quitFirst:quitFirst)
        }
    }

    @MainActor private func apply(_ tool: OtohaTool, candidate: ToolRelease?, quitFirst: Bool) async {
        guard self[tool].enabled, tool.supported, self[tool].busy == nil, !shuttingDown else { return }
        states[tool]?.busy = "正在安装并校验签名…"
        states[tool]?.error = nil
        var reopen = false
        do {
            let release: ToolRelease
            if let candidate { release = candidate } else { release = try await ToolRelease.latest(tool,session:session) }
            try await packages.install(release) { [self] in
                guard !shuttingDown else { throw CancellationError() }
                if quitFirst, let app = packages.running(tool) {
                    guard app.terminate() else { throw PetError("工具未退出，请保存工作后再试。") }
                    for _ in 0..<300 {
                        if app.isTerminated { break }
                        try await Task.sleep(nanoseconds:100_000_000)
                    }
                    guard app.isTerminated else { throw PetError("工具仍在运行，已取消本次更新。") }
                    reopen = true
                }
                guard !shuttingDown else { throw CancellationError() }
            }
            states[tool]?.installed = packages.version(tool)
        } catch { states[tool]?.error = error.localizedDescription }
        states[tool]?.busy = nil
        if reopen && !shuttingDown { open(tool,destination:.background) }
        schedule()
    }

    enum Destination {
        case actions, settings, background
        var arguments: [String] {
            switch self {
            case .settings: return ["--otoha-host","--otoha-settings"]
            case .background: return ["--otoha-host","--otoha-background"]
            case .actions: return ["--otoha-host"]
            }
        }
    }

    func needsSettingsRestart(_ tool: OtohaTool) -> Bool {
        packages.metadata(tool)?.needsAdapterUpdate(for:tool) == true && packages.isRunning(tool)
    }

    func open(_ tool: OtohaTool, destination: Destination = .actions, restart: Bool = false) {
        guard self[tool].enabled, tool.supported, let installed = self[tool].installed else { return }
        let packages = self.packages
        perform(tool,destination == .settings ? "正在打开设置…" : "正在打开…") {
            let app = packages.app(tool)
            var version = installed
            if packages.metadata(tool)?.needsAdapterUpdate(for:tool) == true {
                if destination == .settings, let old = packages.running(tool) {
                    guard restart, old.terminate() else { throw PetError("请先退出旧版工具，再打开设置。") }
                    for _ in 0..<100 {
                        if old.isTerminated { break }
                        try await Task.sleep(nanoseconds:100_000_000)
                    }
                    guard old.isTerminated else { throw PetError("旧版仍在运行，请保存工作后再试。") }
                }
                if !packages.isRunning(tool), let seed = self.seeds[tool] {
                    try await packages.install(seed)
                    version = seed.version
                    self.states[tool]?.installed = version
                }
                if destination == .settings && packages.metadata(tool)?.needsAdapterUpdate(for:tool) != false {
                    throw PetError("此工具需要更新后才能直接打开设置。")
                }
            }
            let expected = version
            try await Task.detached { try packages.verify(tool,at:app,expected:expected) }.value
            guard !self.shuttingDown else { return }
            let existing = packages.running(tool)
            if destination == .settings, let process = existing {
                // Launch arguments are only delivered once. Address the running private copy by PID.
                if #available(macOS 14.0, *) { NSApp.yieldActivation(to:process) }
                DistributedNotificationCenter.default().postNotificationName(
                    .init("local.misaka.tools.preferences.\(process.processIdentifier)"),
                    object:nil,userInfo:nil,deliverImmediately:true)
                self.states[tool]?.running = true
                return
            }
            let config = NSWorkspace.OpenConfiguration()
            config.activates = destination != .background
            if existing == nil {
                config.createsNewApplicationInstance = true
                config.arguments = destination.arguments
            }
            let process = try await NSWorkspace.shared.openApplication(at:app,configuration:config)
            guard process.bundleURL?.path == app.path else { throw PetError("未打开音羽管理的副本。") }
            if self.shuttingDown && tool != .mark { process.terminate(); return }
            self.states[tool]?.running = true
        }
    }

    func quit(_ tool: OtohaTool) {
        // Normal termination lets the editor prompt for unsaved changes and SnipGo finish saving.
        if let process = packages.running(tool) { process.terminate() }
        else { states[tool]?.running = false }
    }
    func stop() {
        shuttingDown = true
        wake?.cancel()
        for tool in OtohaTool.allCases where tool != .mark { quit(tool) }
    }
}

struct ToolSettings: View {
    @ObservedObject var center: ToolCenter
    @Binding var selection: OtohaTool
    @State private var restart: OtohaTool?

    var body: some View {
        SettingsSplit(selection: $selection, title: selection.id + " · " + selection.label) {
            Section("音羽工具") {
                ForEach(OtohaTool.allCases) { tool in
                    Label {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(tool.id)
                            Text(summary(tool)).font(.caption).foregroundStyle(statusColor(tool))
                        }.padding(.vertical, 4)
                    } icon: {
                        Image(systemName: tool.icon)
                    }.tag(tool)
                }
            }
        } detail: {
            toolDetails(selection).id(selection)
        } actions: {
            Button("全部检查") { center.checkAll() }
                .disabled(center.states.values.contains { $0.checking })
            Button("全部更新") { center.offer(center.updates,automatic:false) }
                .disabled(center.updates.isEmpty || center.updatingAll || center.states.values.contains { $0.checking })
        }
        .alert(item:$restart) { tool in
            Alert(title:Text("重新打开 \(tool.id)？"),
                  message:Text(tool == .bar
                      ? "更新音羽内置的 BarFold 后，将恢复原有的菜单栏图标和折叠边界。现有分组和设置会保留。"
                      : "首次使用新设置窗口需要更新音羽内置的副本。请先保存文稿、结束录制。独立应用不受影响。"),
                  primaryButton:.default(Text("重新打开设置")) { center.open(tool,destination:.settings,restart:true) },
                  secondaryButton:.cancel(Text("取消")))
        }
    }

    private func hint(_ tool: OtohaTool) -> String {
        switch tool {
        case .snip: return "截图和录屏需允许屏幕录制，麦克风按需授权。"
        case .bar: return "保留 BarFold 菜单栏图标。图标管理需要辅助功能，快照需屏幕录制权限。"
        case .mark: return "可在设置中调整外观和新文稿缩放。"
        }
    }

    private func statusColor(_ tool: OtohaTool) -> Color {
        let state = center[tool]
        if state.error != nil || state.checkError != nil { return .red }
        if center.pending(tool) != nil { return .orange }
        return state.running ? .green : .secondary
    }

    private func summary(_ tool: OtohaTool) -> String {
        let state = center[tool]
        if !tool.supported { return "系统版本过低" }
        if state.busy != nil { return "处理中…" }
        if state.checking { return "检查更新中…" }
        if state.error != nil || state.checkError != nil { return "需要处理" }
        if center.pending(tool) != nil { return "有更新" }
        if state.running { return "运行中" }
        return state.enabled ? "已启用" : "未启用"
    }

    private func toolDetails(_ tool: OtohaTool) -> some View {
        let state = center[tool]
        let update = center.pending(tool)
        let seed = center.bundled(tool)
        let available = tool.supported && state.enabled && state.installed != nil
        return Form {
            Section("使用与启动") {
                Toggle("启用 " + tool.id, isOn: Binding(get: { center[tool].enabled }, set: { center.setEnabled(tool, $0) }))
                    .disabled(state.busy != nil || !tool.supported)
                if tool != .mark {
                    Toggle("随音羽启动", isOn: Binding(get: { center[tool].autoStart }, set: { center.setAutoStart(tool, $0) }))
                        .disabled(!state.enabled || !tool.supported)
                }
                if state.enabled || state.running {
                    HStack {
                        Button("操作…") { center.open(tool) }.disabled(!available)
                        Button("设置…") {
                            if center.needsSettingsRestart(tool) { restart = tool }
                            else { center.open(tool, destination: .settings) }
                        }.disabled(!available)
                        Spacer()
                        Button("退出") { center.quit(tool) }.disabled(!state.running)
                    }.disabled(state.busy != nil)
                }
                if !tool.supported {
                    Text("需要 macOS \(tool.minimum) 或更高版本").foregroundStyle(.orange)
                } else if let busy = state.busy {
                    HStack { ProgressView().controlSize(.small); Text(busy).foregroundStyle(.secondary) }
                } else if let error = state.error {
                    Text(error).foregroundStyle(.red)
                }
                Text(hint(tool)).font(.caption).foregroundStyle(.secondary)
            }
            Section("版本与更新") {
                LabeledContent("当前版本") {
                    Text(state.installed.map { "已安装 " + $0 } ?? seed.map { "内置 " + $0.version } ?? "按需下载")
                }
                if let remote = state.remote {
                    LabeledContent("最新正式版", value: remote.version)
                }
                HStack {
                    Button(state.checking ? "检查中…" : "检查更新") { center.check(tool) }.disabled(state.checking)
                    if state.installed == nil && state.enabled {
                        Button("安装") { center.install(tool) }.disabled(state.busy != nil || !tool.supported)
                    } else if let update, state.enabled {
                        Button(state.running ? "退出并更新" : "更新至 " + update.version) {
                            center.install(tool,quitFirst:state.running)
                        }.disabled(state.busy != nil || !tool.supported)
                    }
                }
                if let error = state.checkError, !state.checking {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
                Toggle("每天自动检查已启用的工具",isOn:$center.automatic)
                Text("有新版时合并提醒。手动检查仍会显示跳过的版本。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.formStyle(.grouped)
    }
}
