import SwiftUI
import ApplicationServices

struct CodexSettings: View {
    @ObservedObject var codex: CodexCompanion
    @State private var example = "waiting"
    @State private var copied = false
    private var link: String { "otoha://codex/"+example }
    var body: some View {
        Section("Codex 智能伙伴") {
            Picker("原生浮栏跟随",selection:$codex.dock) {
                ForEach(CodexDock.allCases,id:\.self) { Text($0.title).tag($0) }
            }.pickerStyle(.segmented)
            if codex.dock != .off {
                HStack {
                    Text(codex.overlayStatus.message)
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if codex.overlayStatus == .permission {
                        Button("打开辅助功能") {
                            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt":true] as CFDictionary)
                            if let url = URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    } else {
                        Button("重新对齐") { codex.perform(.align) }
                    }
                }
                Text(codex.dock == .feet
                     ? "在 Codex「设置 → 迷你界面和智能伙伴」中选「无」。拖动人物时原生工具栏留在原处，松手后移到脚下。点箭头可展开或收起活动。"
                     : "只移动 Codex 自带的悬浮控件，无需开启任务同步。保留内置伙伴时建议放在人物侧边。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Toggle("接入独立桌宠的任务提醒",isOn:Binding(get:{ codex.enabled },set:codex.setEnabled))
            if codex.enabled {
                Toggle("在人物旁显示任务卡片",isOn:$codex.showCards)
                HStack {
                    Picker("快捷指令",selection:$example) {
                        ForEach(CodexEvent.allCases,id:\.self) { Text($0.label).tag($0.rawValue) }
                        Divider()
                        Text("暂停接收").tag("pause")
                        Text("恢复接收").tag("resume")
                        Text("清空卡片").tag("clear")
                    }.onChange(of:example) { _ in copied = false }
                    Button(copied ? "已复制" : "复制链接") {
                        NSPasteboard.general.clearContents()
                        copied = NSPasteboard.general.setString(link,forType:.string)
                    }
                    Button("试一下") {
                        if let url = URL(string:link), let command = CodexCommand(url) { codex.perform(command) }
                    }.disabled(codex.paused && example != "resume")
                }
                Text("在「快捷指令」中添加「打开 URL」并粘贴 \(link)。仅使用快捷指令无需修改 Codex 配置。")
                    .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                if codex.paused { Button("已暂停，恢复接收") { codex.perform(.resume) } }
                Toggle("自动同步本机 Codex 任务",isOn:Binding(
                    get:{ codex.automatic },set:{ _ = codex.configure($0) }))
                Text("自动同步会在 \(codex.config.file.path) 追加 5 条后台命令，关闭时移除。只转发事件和会话、回合编号，卡片仅保留在内存中。")
                    .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                if codex.automatic {
                    Text("请在 Codex 的 Hooks 设置中审核 otoha-codex 命令，再开始新对话。点击任务卡片可返回会话。")
                        .font(.caption).foregroundStyle(.secondary)
                    if codex.installed.count != CodexHook.allCases.count {
                        Button("补齐缺少的通知") { codex.configure(true) }
                    }
                }
            }
            if let issue = codex.issue {
                Text(issue).font(.caption).foregroundStyle(.red)
                if codex.enabled { Button("重新检查") { codex.refresh() } }
                else { Text("接收已关闭。请检查 hooks.json 中是否仍有 otoha-codex 命令。").font(.caption) }
            }
        }
        .onAppear { codex.refresh() }
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in codex.refresh() }
    }
}

struct CodexCards: View {
    let cards: [CodexActivity]
    let open: (CodexActivity)->Void
    let dismiss: (String)->Void
    private func color(_ event: CodexEvent) -> Color {
        switch event {
        case .start,.working: return .blue
        case .waiting,.review: return .orange
        case .done: return .green
        case .failed: return .red
        case .interrupted: return .secondary
        }
    }
    var body: some View {
        VStack(spacing:4) {
            ForEach(cards) { card in
                HStack(spacing:4) {
                    Button { open(card) } label: {
                        HStack(spacing:7) {
                            Image(systemName:card.event.symbol).foregroundStyle(color(card.event)).frame(width:16)
                            Text(card.title).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength:0)
                            Text(card.event.label).fontWeight(.semibold).fixedSize()
                        }.contentShape(Rectangle())
                    }.help(card.thread == nil ? "打开 Codex" : "返回此会话")
                    Button { dismiss(card.id) } label: {
                        Image(systemName:"xmark").font(.system(size:10,weight:.medium))
                            .frame(width:20,height:24).contentShape(Rectangle())
                    }.foregroundStyle(.secondary).help("收起此任务").accessibilityLabel("收起此任务")
                }
                .padding(.leading,11).padding(.trailing,5).frame(width:218,height:34)
                .background(.regularMaterial,in:Capsule())
                .overlay(Capsule().stroke(.primary.opacity(0.12)))
            }
        }.font(.system(size:12)).buttonStyle(.plain)
    }
}
