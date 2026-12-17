import AppKit
import Carbon.HIToolbox
import SwiftUI

/// The actions that can have a system-wide shortcut.
enum HotKeyAction: String, CaseIterable, Identifiable {
    case toggle, home, nextDance, quietHour, quickTask
    var id: String { rawValue }
    var title: String {
        switch self {
        case .toggle: return "显示或隐藏桌宠"
        case .home: return "移回屏幕右下角"
        case .quickTask: return "快速记待办"
        case .quietHour: return "临时勿扰 1 小时"
        case .nextDance: return "换下一支舞"
        }
    }
    /// ⌃⌥M shows or hides the pet, ⌃⌥⇧M brings her back to the bottom-right corner, ⌃⌥N switches to the next dance.
    var defaultShortcut: HotKeyShortcut {
        switch self {
        case .toggle: return HotKeyShortcut(key:kVK_ANSI_M,modifiers:controlKey|optionKey)
        case .home: return HotKeyShortcut(key:kVK_ANSI_M,modifiers:controlKey|optionKey|shiftKey)
        case .quickTask: return HotKeyShortcut(key:kVK_ANSI_T,modifiers:controlKey|optionKey)
        case .quietHour: return HotKeyShortcut(key:kVK_ANSI_Q,modifiers:controlKey|optionKey)
        case .nextDance: return HotKeyShortcut(key:kVK_ANSI_N,modifiers:controlKey|optionKey)
        }
    }
}

/// A key and its modifiers, as Carbon registers them: a virtual key code and a Carbon modifier mask.
struct HotKeyShortcut: Hashable {
    static let modifierMask = cmdKey|optionKey|controlKey|shiftKey
    let key: Int
    let modifiers: Int
    init(key: Int, modifiers: Int) {
        self.key = key
        self.modifiers = modifiers & Self.modifierMask
    }
    init(event: NSEvent) {
        let flags = event.modifierFlags
        var mask = 0
        if flags.contains(.command) { mask |= cmdKey }
        if flags.contains(.option) { mask |= optionKey }
        if flags.contains(.control) { mask |= controlKey }
        if flags.contains(.shift) { mask |= shiftKey }
        self.init(key:Int(event.keyCode),modifiers:mask)
    }
    /// Shift alone is not enough: the shortcut would swallow ordinary typing.
    var hasCommandModifier: Bool { modifiers & (cmdKey|optionKey|controlKey) != 0 }
    /// Modifiers in the order menus show them.
    var modifierSymbols: String {
        [(controlKey,"⌃"),(optionKey,"⌥"),(shiftKey,"⇧"),(cmdKey,"⌘")].filter { modifiers & $0.0 != 0 }.map(\.1).joined()
    }
    var title: String { modifierSymbols+keyTitle }
    var keyTitle: String {
        if let named = Self.named[key] { return named.title }
        return Self.character(for:key)?.uppercased() ?? "键 \(key)"
    }
    /// What `NSMenuItem.keyEquivalent` needs to show this shortcut.
    var menuKeyEquivalent: String {
        if let named = Self.named[key] { return named.menu }
        return Self.character(for:key)?.lowercased() ?? ""
    }
    var menuModifiers: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if modifiers & cmdKey != 0 { flags.insert(.command) }
        if modifiers & optionKey != 0 { flags.insert(.option) }
        if modifiers & controlKey != 0 { flags.insert(.control) }
        if modifiers & shiftKey != 0 { flags.insert(.shift) }
        return flags
    }

    private static func function(_ key: Int) -> String { UnicodeScalar(UInt32(key)).map { String(Swift.Character($0)) } ?? "" }
    /// Keys whose layout character is not what people read on the keycap.
    private static let named: [Int:(title: String, menu: String)] = {
        var table: [Int:(title: String, menu: String)] = [
            kVK_Return:("↩","\r"), kVK_ANSI_KeypadEnter:("⌤","\u{3}"), kVK_Tab:("⇥","\t"), kVK_Space:("空格"," "),
            kVK_Delete:("⌫","\u{8}"), kVK_Escape:("⎋","\u{1b}"), kVK_ForwardDelete:("⌦",function(NSDeleteFunctionKey)),
            kVK_LeftArrow:("←",function(NSLeftArrowFunctionKey)), kVK_RightArrow:("→",function(NSRightArrowFunctionKey)),
            kVK_UpArrow:("↑",function(NSUpArrowFunctionKey)), kVK_DownArrow:("↓",function(NSDownArrowFunctionKey)),
            kVK_Home:("↖",function(NSHomeFunctionKey)), kVK_End:("↘",function(NSEndFunctionKey)),
            kVK_PageUp:("⇞",function(NSPageUpFunctionKey)), kVK_PageDown:("⇟",function(NSPageDownFunctionKey))
        ]
        let functionKeys = [kVK_F1,kVK_F2,kVK_F3,kVK_F4,kVK_F5,kVK_F6,kVK_F7,kVK_F8,kVK_F9,kVK_F10,
                            kVK_F11,kVK_F12,kVK_F13,kVK_F14,kVK_F15,kVK_F16,kVK_F17,kVK_F18,kVK_F19,kVK_F20]
        for (index,key) in functionKeys.enumerated() { table[key] = ("F\(index+1)",function(NSF1FunctionKey+index)) }
        return table
    }()
    /// The character the key types on the current keyboard layout, without modifiers.
    static func character(for key: Int) -> String? {
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source,kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let layout = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
        var dead: UInt32 = 0, length = 0
        var characters = [UniChar](repeating:0,count:4)
        let status = layout.withUnsafeBytes { raw -> OSStatus in
            guard let base = raw.bindMemory(to:UCKeyboardLayout.self).baseAddress else { return OSStatus(paramErr) }
            return UCKeyTranslate(base,UInt16(key),UInt16(kUCKeyActionDisplay),0,UInt32(LMGetKbdType()),
                                  OptionBits(kUCKeyTranslateNoDeadKeysBit),&dead,characters.count,&length,&characters)
        }
        guard status == noErr, length > 0 else { return nil }
        let text = String(utf16CodeUnits:characters,count:length).trimmingCharacters(in:.controlCharacters)
        return text.isEmpty ? nil : text
    }

    // MARK: Preferences

    /// Saved as "hotKey.<action>": a key and modifiers, or an empty dictionary once cleared.
    /// Nothing saved means the shortcut of earlier versions.
    static func stored(for action: HotKeyAction, in defaults: UserDefaults) -> HotKeyShortcut? {
        guard let saved = defaults.dictionary(forKey:"hotKey."+action.rawValue) else { return action.defaultShortcut }
        guard let key = saved["key"] as? Int, let modifiers = saved["modifiers"] as? Int else { return nil }
        let shortcut = HotKeyShortcut(key:key,modifiers:modifiers)
        return shortcut.hasCommandModifier ? shortcut : action.defaultShortcut
    }
    static func store(_ shortcut: HotKeyShortcut?, for action: HotKeyAction, in defaults: UserDefaults) {
        defaults.set(shortcut.map { ["key":$0.key,"modifiers":$0.modifiers] } ?? [:],forKey:"hotKey."+action.rawValue)
    }

    /// True when a system shortcut in System Settings → Keyboard uses the same keys.
    var conflictsWithSystem: Bool {
        var unmanaged: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&unmanaged) == noErr, let list = unmanaged?.takeRetainedValue() as? [[String:Any]] else { return false }
        return list.contains { entry in
            (entry[kHISymbolicHotKeyEnabled as String] as? Bool) == true
                && (entry[kHISymbolicHotKeyCode as String] as? Int) == key
                && ((entry[kHISymbolicHotKeyModifiers as String] as? Int) ?? -1) & Self.modifierMask == modifiers
        }
    }
}

extension NSMenuItem {
    /// Shows the shortcut next to the item, or none.
    func show(_ shortcut: HotKeyShortcut?) {
        keyEquivalent = shortcut?.menuKeyEquivalent ?? ""
        keyEquivalentModifierMask = shortcut?.menuModifiers ?? []
    }
}

/// Click, then press the new keys. Esc cancels; the buttons clear the shortcut or restore the default.
struct ShortcutRecorder: View {
    @ObservedObject var library: Library
    let action: HotKeyAction
    @State private var monitor: Any?
    @State private var hint: String?

    private var recording: Bool { library.recordingHotKey == action }
    var body: some View {
        let shortcut = library.shortcut(action)
        VStack(alignment:.trailing,spacing:3) {
            HStack(spacing:6) {
                Button {
                    recording ? stop() : start()
                } label: {
                    Text(recording ? "按下新的组合键…" : (shortcut?.title ?? "未设置"))
                        .monospacedDigit().frame(minWidth:112)
                        .foregroundStyle(recording || shortcut == nil ? Color.secondary : Color.primary)
                }.overlay {
                    if recording { RoundedRectangle(cornerRadius:6).stroke(Color.accentColor,lineWidth:2).allowsHitTesting(false) }
                }.help(recording ? "按 Esc 取消" : "点按后按下新的组合键")
                    .accessibilityLabel("\(action.title)的快捷键")
                    .accessibilityValue(shortcut?.title ?? "未设置")
                Button {
                    stop(); library.setShortcut(nil,for:action)
                } label: { Image(systemName:"xmark.circle.fill") }
                    .buttonStyle(.borderless).foregroundStyle(.secondary)
                    .disabled(shortcut == nil).help("清除快捷键").accessibilityLabel("清除\(action.title)的快捷键")
                Button {
                    stop(); hint = library.resetShortcut(action)
                } label: { Image(systemName:"arrow.counterclockwise") }
                    .buttonStyle(.borderless).foregroundStyle(.secondary)
                    .disabled(shortcut == action.defaultShortcut)
                    .help("恢复默认（\(action.defaultShortcut.title)）").accessibilityLabel("恢复\(action.title)的默认快捷键")
            }
            if let hint { Text(hint).font(.caption).foregroundStyle(.orange) }
        }
        .onChange(of:library.recordingHotKey) { current in if current != action { removeMonitor() } }
        .onReceive(NotificationCenter.default.publisher(for:NSWindow.didResignKeyNotification)) { _ in
            if recording { stop() }
        }
        .onDisappear { stop() }
    }

    private func start() {
        hint = nil
        library.recordingHotKey = action
        removeMonitor()
        monitor = NSEvent.addLocalMonitorForEvents(matching:[.keyDown,.leftMouseDown,.rightMouseDown]) { event in
            guard library.recordingHotKey == action else { return event }
            guard event.type == .keyDown else { stop(); return event }
            let shortcut = HotKeyShortcut(event:event)
            if shortcut.key == kVK_Escape && shortcut.modifiers == 0 { stop(); return nil }
            guard shortcut.hasCommandModifier else {
                hint = "需要包含 ⌘、⌃ 或 ⌥ 中的至少一个。"
                return nil
            }
            hint = library.setShortcut(shortcut,for:action)
            stop()
            return nil
        }
    }
    private func stop() {
        removeMonitor()
        if library.recordingHotKey == action { library.recordingHotKey = nil }
    }
    private func removeMonitor() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}
