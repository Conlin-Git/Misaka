import SwiftUI

final class ToolCenter: ObservableObject {
    struct State {
        var enabled = false
        var installed: String?
        var remote: ToolRelease?
        var busy: String?
        var error: String?
        var running = false
        var autoStart = false
    }

    let packages: ToolPackages
    private let defaults: UserDefaults
    @Published private(set) var states: [OtohaTool:State] = [:]
    private var observer: NSObjectProtocol?
    private var shuttingDown = false

    init(directory: URL, defaults: UserDefaults, resources: URL = Bundle.main.resourceURL!) {
        self.defaults = defaults
        packages = ToolPackages(root:directory.appendingPathComponent("Tools.noindex"),
                                archives:resources.appendingPathComponent("ToolArchives"))
        for tool in OtohaTool.allCases {
            states[tool] = State(enabled:defaults.bool(forKey:"tools.enabled."+tool.id),
                                 installed:packages.version(tool),running:packages.isRunning(tool),
                                 autoStart:defaults.bool(forKey:"tools.start."+tool.id))
        }
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName:NSWorkspace.didTerminateApplicationNotification,object:nil,queue:.main
        ) { [weak self] note in
            guard let self, let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  let tool = OtohaTool.allCases.first(where:{ app.bundleURL?.path == self.packages.app($0).path })
            else { return }
            self.states[tool]?.running = self.packages.isRunning(tool)
        }
    }
    deinit { if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) } }

    subscript(tool: OtohaTool) -> State { states[tool] ?? State() }

    func pending(_ tool: OtohaTool) -> ToolRelease? {
        let state = self[tool]
        let candidate = [packages.builtIn(tool),state.remote].compactMap { $0 }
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
                open(tool,background:true)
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
        perform(tool,"正在查询正式版…") {
            let latest = try await ToolRelease.latest(tool)
            self.states[tool]?.remote = latest
            self.defaults.set(Date().timeIntervalSince1970,forKey:"tools.checked."+tool.id)
        }
    }
    func checkAll() { OtohaTool.allCases.forEach { check($0) } }

    func install(_ tool: OtohaTool) {
        guard self[tool].enabled, tool.supported else { return }
        let packages = self.packages
        let seed = packages.builtIn(tool)
        let candidate = pending(tool) ?? [seed,self[tool].remote].compactMap { $0 }
            .max { ToolRelease.newer($1.version,than:$0.version) }
        perform(tool,"正在安装并校验签名…") {
            guard !packages.isRunning(tool) else { throw PetError("请先退出这个工具，再更新。") }
            let release: ToolRelease
            if let candidate { release = candidate } else { release = try await ToolRelease.latest(tool) }
            try await packages.install(release)
            self.states[tool]?.installed = packages.version(tool)
        }
    }

    func open(_ tool: OtohaTool, background: Bool = false) {
        guard self[tool].enabled, tool.supported, let version = self[tool].installed else { return }
        let packages = self.packages
        perform(tool,"正在打开…") {
            let app = packages.app(tool)
            try await Task.detached { try packages.verify(tool,at:app,expected:version) }.value
            guard !self.shuttingDown else { return }
            let config = NSWorkspace.OpenConfiguration()
            config.activates = !background
            // Force a separate instance only on first launch, even if a standalone copy is running.
            let existing = packages.running(tool)
            if existing == nil {
                config.createsNewApplicationInstance = true
                config.arguments = ["--otoha-host"] + (background ? ["--otoha-background"] : [])
            }
            let process = try await NSWorkspace.shared.openApplication(at:app,configuration:config)
            guard process.bundleURL?.path == app.path else { throw PetError("未打开音羽管理的副本。") }
            if self.shuttingDown && tool != .mark { process.terminate(); return }
            self.states[tool]?.running = true
            if background && self.due(tool) {
                Task { @MainActor in self.check(tool) }
            }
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

    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Text("音羽工具").font(.title2.bold())
                Spacer()
                Button("全部检查更新") { center.checkAll() }
                    .disabled(center.states.values.contains { $0.busy != nil })
            }
            Text("启用后从音羽菜单打开，各自保留设置和版本。无需另装应用。").foregroundStyle(.secondary)
            ForEach(OtohaTool.allCases) { tool in
                row(tool)
            }
            Text("已启用的工具在音羽启动时每天检查一次。更新前请保存工作并退出对应工具。")
                .font(.caption).foregroundStyle(.secondary)
            Spacer(minLength:0)
        }.padding(22)
    }

    private func row(_ tool: OtohaTool) -> some View {
        let state = center[tool]
        let update = center.pending(tool)
        let seed = center.packages.builtIn(tool)
        return GroupBox {
            VStack(alignment:.leading,spacing:8) {
                HStack {
                    Image(systemName:tool.icon).foregroundStyle(Color.accentColor).frame(width:22)
                    Text(tool.id).font(.headline)
                    Text(tool.label).foregroundStyle(.secondary)
                    Spacer()
                    if state.enabled && tool != .mark {
                        Toggle("随音羽启动",isOn:Binding(get:{state.autoStart},set:{center.setAutoStart(tool,$0)}))
                    }
                    Toggle("启用 "+tool.id,isOn:Binding(get:{state.enabled},set:{center.setEnabled(tool,$0)}))
                        .labelsHidden().toggleStyle(.switch).disabled(state.busy != nil || !tool.supported)
                }
                HStack {
                    Text(state.installed.map { "已安装 "+$0 } ?? seed.map { "内置 "+$0.version } ?? "按需下载")
                    if let remote = state.remote {
                        Text("正式版 "+remote.version).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("检查更新") { center.check(tool) }
                    if state.enabled {
                        if state.running { Button("退出") { center.quit(tool) } }
                        if let update {
                            Button("更新至 "+update.version) { center.install(tool) }.disabled(state.running)
                        }
                        if state.installed == nil { Button("安装") { center.install(tool) } }
                        else { Button("操作与设置…") { center.open(tool) } }
                    }
                }.controlSize(.small).disabled(state.busy != nil)
                if !tool.supported { Text("需要 macOS \(tool.minimum) 或更高版本").font(.caption) }
                else if let busy = state.busy { Text(busy).font(.caption).foregroundStyle(.secondary) }
                else if let error = state.error { Text(error).font(.caption).foregroundStyle(.red).lineLimit(2).help(error) }
            }.padding(6)
        }
    }
}
