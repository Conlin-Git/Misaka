import SwiftUI
import ApplicationServices

private struct ClaudeHookControls: View {
    @State private var result = ""
    private func configure(_ enabled: Bool) {
        do {
            try HookSettings.claude().setEnabled(enabled)
            result = enabled ? "已配置，请在 Claude Code 中确认并开启新会话。" : "已移除音羽的通知命令。"
        } catch { result = error.localizedDescription }
    }
    var body: some View {
        Section("Claude Code") {
            Text("启用后会在 ~/.claude/settings.json 添加开始、通知和结束三条命令。它们会在后台打开音羽，只传递状态，不传递对话。")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("启用 Claude Code 通知") { configure(true) }
                Button("移除通知命令") { configure(false) }
            }
            if !result.isEmpty { Text(result).font(.caption) }
        }
    }
}

struct CodexSettings: View {
    @ObservedObject var codex: CodexCompanion
    private func status(_ name:String, _ ready:Bool, _ detail:String) -> some View {
        HStack {
            Circle().fill(ready ? Color.green : .secondary).frame(width:7,height:7)
            Text(name)
            Spacer()
            Text(detail).foregroundStyle(.secondary)
        }.font(.caption)
    }
    var body: some View {
        Section("Codex") {
            Toggle("接入 Codex",isOn:Binding(get:{ codex.enabled },set:codex.setEnabled))
            Text("开启后，浮栏可跟随音羽，任务进度会触发气泡、动作和表情。气泡可显示最多 56 字的回复原文，点击气泡或菜单中的任务可返回会话。")
                .font(.caption).foregroundStyle(.secondary)
            let hooks = codex.enabled && codex.issue == nil && codex.installed.count == CodexHook.allCases.count
            let reading = codex.feedReady
            status("Hooks 命令",hooks,hooks ? "已安装" : "未就绪")
            status("任务流读取",reading,reading ? "可用" : (codex.paused ? "已暂停" : "未连接"))
            status("原生浮栏",codex.overlayStatus == .attached,codex.dock == .off ? "不跟随" : (codex.overlayStatus == .attached ? "已跟随" : "等待连接"))
            if codex.enabled {
                Picker("浮栏位置",selection:$codex.dockPreference) {
                    Text("人物脚下").tag(CodexDock.feet)
                    Text("人物侧边").tag(CodexDock.side)
                    Text("不跟随").tag(CodexDock.off)
                }
                if codex.paused { Button("已暂停，恢复接收") { codex.perform(.resume) } }
                if codex.overlayStatus == .permission {
                    Button("允许辅助功能以跟随浮栏…") {
                        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt":true] as CFDictionary)
                        if let url = URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                } else if codex.overlayStatus != .off && codex.overlayStatus != .attached {
                    Text(codex.overlayStatus == .missing
                         ? "请在 Codex 中显示迷你界面，智能伙伴选「无」，浮栏会跟随音羽。"
                         : codex.overlayStatus.message)
                        .font(.caption).foregroundStyle(.secondary)
                }
                if codex.feedUnavailable {
                    Text("暂时读不到本机 Codex 任务记录，部分消息可能无法显示。")
                        .font(.caption).foregroundStyle(.orange)
                }
                if codex.issue == nil {
                    Text("首次接入请在 Codex 的 Hooks 设置中审核 otoha-codex 命令，以接收权限确认提醒。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Text("接入会在本机 Codex 的 hooks.json 中添加 5 条通知命令，断开时自动移除。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let issue = codex.issue {
                HStack {
                    Text(issue).font(.caption).foregroundStyle(.red)
                    Button(codex.enabled ? "重试接入" : "清理通知命令") {
                        codex.setEnabled(codex.enabled)
                    }
                }
            }
        }
        .onAppear { codex.refresh() }
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in codex.refresh() }
        ClaudeHookControls()
    }
}
