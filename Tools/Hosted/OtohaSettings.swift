import AppKit

/// Installed only in the signed copies built for Misaka. The message can only show a
/// preferences window. A permission request always requires a separate user action.
@MainActor
enum OtohaSettings {
    static var requested: Bool { CommandLine.arguments.contains("--otoha-settings") }

    static func listen(_ target: NSObject, action: Selector) {
        let pid = ProcessInfo.processInfo.processIdentifier
        DistributedNotificationCenter.default().addObserver(
            target, selector: action, name: .init("local.misaka.tools.preferences.\(pid)"),
            object: nil, suspensionBehavior: .deliverImmediately)
    }
}
