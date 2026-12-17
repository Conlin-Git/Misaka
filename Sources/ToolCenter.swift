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

    init(directory: URL, defaults: UserDefaults, resources: URL = Bundle.main.resourceURL!, session: URLSession = .shared) {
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
    deinit { observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) } }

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
    }

    func start() {
        for tool in OtohaTool.allCases where self[tool].enabled && tool.supported {
            if self[tool].autoStart && tool != .mark && self[tool].installed != nil {
                open(tool,destination:.background)
            } else if due(tool) {
                check(tool)
            }
        }
    }
    private func due(_ tool: OtohaTool) -> Bool {
        Date().timeIntervalSince1970 - defaults.double(forKey:"tools.checked."+tool.id) >= 86400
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
        states[tool]?.checkError = nil
        Task { @MainActor in
            defer { states[tool]?.checking = false }
            do {
                let latest = try await ToolRelease.latest(tool,session:session)
                states[tool]?.remote = latest
                defaults.set(Date().timeIntervalSince1970,forKey:"tools.checked."+tool.id)
            } catch { states[tool]?.checkError = error.localizedDescription }
        }
    }
    func checkAll() { OtohaTool.allCases.forEach { check($0) } }

    func install(_ tool: OtohaTool, quitFirst: Bool = false) {
        guard self[tool].enabled, tool.supported else { return }
        let packages = self.packages
        // Always bootstrap from the signed copy that ships with this build, even after a network check.
        let candidate = self[tool].installed == nil ? seeds[tool] : pending(tool)
        perform(tool,"正在安装并校验签名…") {
            if quitFirst, let app = packages.running(tool) {
                guard app.terminate() else { throw PetError("工具未退出，请保存工作后再试。") }
                for _ in 0..<100 {
                    if app.isTerminated { break }
                    try await Task.sleep(nanoseconds:100_000_000)
                }
            }
            guard !packages.isRunning(tool) else { throw PetError("请先退出这个工具，再更新。") }
            let release: ToolRelease
            if let candidate { release = candidate } else { release = try await ToolRelease.latest(tool) }
            try await packages.install(release)
            self.states[tool]?.installed = packages.version(tool)
        }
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
            if destination == .background && self.due(tool) { self.check(tool) }
        }
    }

    func quit(_ tool: OtohaTool) {
        // Normal termination lets the editor prompt for unsaved changes and SnipGo finish saving.
        if let process = packages.running(tool) { process.terminate() }
        else { states[tool]?.running = false }
    }
    func stop() {
        shuttingDown = true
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
            Button("全部检查更新") { center.checkAll() }
                .disabled(center.states.values.contains { $0.checking })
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
                Text("启用后可从「音羽工具」菜单打开。音羽启动时每天检查一次更新。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.formStyle(.grouped)
    }
}
