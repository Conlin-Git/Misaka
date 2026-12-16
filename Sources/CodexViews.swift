import SwiftUI
import ApplicationServices

struct CodexSettings: View {
    @ObservedObject var codex: CodexCompanion
    var body: some View {
        Section("Codex") {
            Toggle("接入 Codex",isOn:Binding(get:{ codex.enabled },set:codex.setEnabled))
            Text("开启后，浮栏跟随音羽，任务进度会触发气泡、动作和表情。气泡可显示最多 56 字的回复原文，点击气泡或菜单中的任务可返回会话。")
                .font(.caption).foregroundStyle(.secondary)
            if codex.enabled {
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
                         ? "请在 Codex 中显示迷你界面，智能伙伴选「无」，浮栏会跟随到音羽脚下。"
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
    }
}
