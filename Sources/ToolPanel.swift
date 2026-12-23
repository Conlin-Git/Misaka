import Carbon.HIToolbox
import SwiftUI

/// A stored value or an option of a tool setting, as JSON and the preferences system both know it.
enum ToolValue: Decodable, Hashable {
    case flag(Bool), number(Double), text(String)

    init(from decoder: Decoder) throws {
        let box = try decoder.singleValueContainer()
        if let value = try? box.decode(Bool.self) { self = .flag(value) }
        else if let value = try? box.decode(Double.self) { self = .number(value) }
        else { self = .text(try box.decode(String.self)) }
    }
    init?(_ any: Any?) {
        if let value = any as? String { self = .text(value) }
        else if let value = any as? NSNumber {
            self = CFGetTypeID(value) == CFBooleanGetTypeID() ? .flag(value.boolValue) : .number(value.doubleValue)
        } else { return nil }
    }
    var object: CFPropertyList {
        switch self {
        case .flag(let value): return value as CFBoolean
        case .number(let value): return (value == value.rounded() && abs(value) < 1e9 ? NSNumber(value:Int(value)) : NSNumber(value:value))
        case .text(let value): return value as CFString
        }
    }
    var isOn: Bool {
        switch self {
        case .flag(let value): return value
        case .number(let value): return value != 0
        case .text(let value): return (value as NSString).boolValue
        }
    }
    var number: Double? {
        switch self {
        case .flag(let value): return value ? 1 : 0
        case .number(let value): return value
        case .text(let value): return Double(value)
        }
    }
    var text: String {
        switch self {
        case .flag(let value): return value ? "true" : "false"
        case .number(let value): return value.formatted(.number.grouping(.never))
        case .text(let value): return value
        }
    }
    func matches(_ other: ToolValue) -> Bool {
        if case .text(let a) = self, case .text(let b) = other { return a == b }
        if case .text = self { return false }
        if case .text = other { return false }
        return number == other.number
    }
}

/// The settings a tool describes itself. The file travels inside the signed tool package, so a new
/// version of a tool brings its new settings along without a new version of the pet.
struct ToolManifest: Decodable, Equatable {
    static let schema = 1
    static let path = "Contents/Resources/OtohaSettings.json"
    let schema: Int
    let pages: [Page]

    struct Page: Decodable, Equatable {
        let title: String
        let sections: [Section]
    }
    struct Section: Decodable, Equatable {
        let title: String?, note: String?
        let rows: [Row]
        /// Shortcuts and permissions belong to the running tool; the preferences file cannot tell them.
        var needsTool: Bool { rows.contains { ["shortcut","permission"].contains($0.type) } }

        private enum Keys: String, CodingKey { case title, note, rows }
        init(from decoder: Decoder) throws {
            let box = try decoder.container(keyedBy:Keys.self)
            title = try? box.decode(String.self,forKey:.title)
            note = try? box.decode(String.self,forKey:.note)
            rows = try box.decode([Row].self,forKey:.rows)
        }
    }
    struct Option: Decodable, Equatable {
        let value: ToolValue, title: String
        var light: [String]?, dark: [String]?
    }
    struct Condition: Decodable, Equatable {
        let key: String?, equals: ToolValue?, not: ToolValue?
        let any: [Condition]?
    }
    struct Row: Decodable, Equatable {
        let type: String, label: String
        let key: String?, id: String?, note: String?, button: String?, unit: String?, source: String?
        let value: ToolValue?
        let options: [Option]?, suggested: [String]?, keys: [String]?, enabledWhen: [Condition]?
        let min: Double?, max: Double?, step: Double?, scale: Double?

        private enum Keys: String, CodingKey {
            case type, label, key, id, note, button, unit, source, value = "default"
            case options, suggested, keys, enabledWhen, min, max, step, scale
        }
        /// Only the kind and the label are required. Anything else that is missing or of an unexpected
        /// kind makes the row fall back to the tool's own window instead of dropping the whole page.
        init(from decoder: Decoder) throws {
            let box = try decoder.container(keyedBy:Keys.self)
            func read<T: Decodable>(_ key: Keys) -> T? { try? box.decode(T.self,forKey:key) }
            type = try box.decode(String.self,forKey:.type)
            label = try box.decode(String.self,forKey:.label)
            key = read(.key); id = read(.id); note = read(.note); button = read(.button)
            unit = read(.unit); source = read(.source); value = read(.value)
            options = read(.options); suggested = read(.suggested); keys = read(.keys); enabledWhen = read(.enabledWhen)
            min = read(.min); max = read(.max); step = read(.step); scale = read(.scale)
        }
        var isKnown: Bool {
            switch type {
            case "toggle", "text", "folder": return key != nil
            case "choice", "segment": return key != nil && (options != nil || source != nil)
            case "swatch": return key != nil && options?.isEmpty == false
            case "slider", "stepper": return key != nil && (min ?? 0) < (max ?? 0)
            case "shortcut", "permission", "status": return id != nil
            case "action": return id != nil && button != nil
            case "reset": return keys?.isEmpty == false && button != nil
            default: return false
            }
        }
    }

    static func load(_ app: URL) -> ToolManifest? {
        let file = app.appendingPathComponent(path)
        guard let size = try? file.resourceValues(forKeys:[.fileSizeKey]).fileSize, size <= 512*1024,
              let data = try? Data(contentsOf:file) else { return nil }
        return parse(data)
    }
    static func parse(_ data: Data) -> ToolManifest? {
        guard let manifest = try? JSONDecoder().decode(Self.self,from:data),
              manifest.schema == schema, !manifest.pages.isEmpty,
              Set(manifest.pages.map(\.title)).count == manifest.pages.count else { return nil }
        return manifest
    }
    /// What applies until the user changes a setting.
    func fallback(_ key: String) -> ToolValue? {
        for page in pages { for section in page.sections { for row in section.rows where row.key == key { return row.value } } }
        return nil
    }
}

/// What a running tool reports: access it was granted, its shortcuts and the devices it can choose from.
struct ToolReport: Equatable {
    let pid: pid_t
    var permissions = [String:String](), shortcuts = [String:String](), notices = [String:String]()
    var options = [String:[ToolManifest.Option]]()

    init?(_ text: String) {
        guard let state = try? JSONSerialization.jsonObject(with:Data(text.utf8)) as? [String:Any],
              let pid = state["pid"] as? Int32 else { return nil }
        self.pid = pid
        permissions = state["permissions"] as? [String:String] ?? [:]
        shortcuts = state["shortcuts"] as? [String:String] ?? [:]
        notices = state["notices"] as? [String:String] ?? [:]
        options = (state["options"] as? [String:[[String:Any]]] ?? [:]).mapValues { list in
            list.compactMap { entry in
                guard let value = ToolValue(entry["value"]), let title = entry["title"] as? String else { return nil }
                return .init(value:value,title:title)
            }
        }
    }
}

/// Reads and writes the tool's own preferences. The tool need not be running.
final class ToolPreferences: ObservableObject {
    private let domain: CFString
    /// Called after a value reached the preferences system.
    var onChange: ((String) -> Void)?

    init(domain: String) { self.domain = domain as CFString }

    /// Only the tool's own domain. UserDefaults(suiteName:) would also find this app's defaults and global ones.
    func stored(_ key: String) -> ToolValue? {
        ToolValue(CFPreferencesCopyValue(key as CFString,domain,kCFPreferencesCurrentUser,kCFPreferencesAnyHost))
    }
    func set(_ value: ToolValue?, for key: String) {
        guard stored(key) != value else { return }
        objectWillChange.send()
        CFPreferencesSetValue(key as CFString,value?.object,domain,kCFPreferencesCurrentUser,kCFPreferencesAnyHost)
        CFPreferencesSynchronize(domain,kCFPreferencesCurrentUser,kCFPreferencesAnyHost)
        onChange?(key)
    }
    func refresh() {
        CFPreferencesSynchronize(domain,kCFPreferencesCurrentUser,kCFPreferencesAnyHost)
        objectWillChange.send()
    }
}

/// Installed font families. Naming them all takes a moment, so it happens once, off the main thread.
@MainActor final class ToolFonts: ObservableObject {
    static let shared = ToolFonts()
    @Published private(set) var all = [ToolManifest.Option]()
    @Published private(set) var monospaced = [ToolManifest.Option]()
    private var loading = false

    func load() {
        guard !loading else { return }
        loading = true
        Task {
            let (all,fixed) = await Task.detached(priority:.userInitiated) { () -> ([ToolManifest.Option],[ToolManifest.Option]) in
                var all = [ToolManifest.Option](), fixed = [ToolManifest.Option]()
                for family in CTFontManagerCopyAvailableFontFamilyNames() as? [String] ?? [] where !family.hasPrefix(".") {
                    let font = CTFontCreateWithFontDescriptor(
                        CTFontDescriptorCreateWithAttributes([kCTFontFamilyNameAttribute:family] as CFDictionary),12,nil)
                    let title = CTFontCopyLocalizedName(font,kCTFontFamilyNameKey,nil) as String? ?? family
                    let option = ToolManifest.Option(value:.text(family),title:title)
                    all.append(option)
                    if CTFontGetSymbolicTraits(font).contains(.traitMonoSpace) { fixed.append(option) }
                }
                return (all,fixed)
            }.value
            self.all = all
            self.monospaced = fixed
        }
    }
}

/// One page of a tool's settings, drawn with the same controls as the rest of this window.
struct ToolPage: View {
    @ObservedObject var center: ToolCenter
    @ObservedObject var preferences: ToolPreferences
    let tool: OtohaTool
    let manifest: ToolManifest
    let page: ToolManifest.Page

    var body: some View {
        Form {
            ForEach(Array(page.sections.enumerated()),id:\.offset) { _,section in
                Section {
                    if section.needsTool && !center[tool].running {
                        LabeledContent {
                            Button("启动") { center.open(tool,destination:.background) }.disabled(center[tool].status != nil)
                        } label: {
                            ToolLabel(title:tool.name+" 没有运行",note:"启动后可以在这里查看和修改")
                        }
                    } else {
                        ForEach(Array(section.rows.enumerated()),id:\.offset) { _,row in
                            ToolRow(center:center,preferences:preferences,tool:tool,manifest:manifest,row:row)
                                .disabled(!isEnabled(row))
                        }
                    }
                } header: {
                    if let title = section.title { Text(title) }
                } footer: {
                    if let note = section.note {
                        Text(note).font(.caption).foregroundStyle(.secondary).frame(maxWidth:.infinity,alignment:.leading)
                    }
                }
            }
        }.formStyle(.grouped)
    }

    private func isEnabled(_ row: ToolManifest.Row) -> Bool { (row.enabledWhen ?? []).allSatisfy(holds) }
    private func holds(_ condition: ToolManifest.Condition) -> Bool {
        if let any = condition.any { return any.contains(where:holds) }
        guard let key = condition.key else { return true }
        let current = preferences.stored(key) ?? manifest.fallback(key) ?? .flag(false)
        if let value = condition.equals { return current.matches(value) }
        if let value = condition.not { return !current.matches(value) }
        return current.isOn
    }
}

private struct ToolLabel: View {
    let title: String, note: String?
    var body: some View {
        VStack(alignment:.leading,spacing:2) {
            Text(title)
            if let note { Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true) }
        }
    }
}

private struct ToolRow: View {
    @ObservedObject var center: ToolCenter
    @ObservedObject var preferences: ToolPreferences
    let tool: OtohaTool
    let manifest: ToolManifest
    let row: ToolManifest.Row

    private var label: ToolLabel { ToolLabel(title:row.label,note:row.note) }
    private var key: String { row.key ?? "" }
    private var current: ToolValue? { preferences.stored(key) ?? row.value }
    private var report: ToolReport? { center.reports[tool] }

    @ViewBuilder var body: some View {
        if row.isKnown {
            switch row.type {
            case "toggle":
                Toggle(isOn:Binding(get:{ current?.isOn ?? false },set:{ preferences.set(.flag($0),for:key) })) { label }
            case "choice": ToolChoice(row:row,label:label,current:current,options:options) { preferences.set($0,for:key) }
            case "segment":
                Picker(selection:choice) { ForEach(options,id:\.value) { Text($0.title).tag(ToolValue?.some($0.value)) } } label: { label }
                    .pickerStyle(.segmented)
            case "swatch": swatches
            case "slider":
                LabeledContent {
                    HStack(spacing:10) {
                        Slider(value:number,in:range).frame(width:200).accessibilityLabel(row.label)
                        Text(amount).monospacedDigit().foregroundStyle(.secondary).frame(width:58,alignment:.trailing)
                    }
                } label: { label }
            case "stepper":
                LabeledContent {
                    HStack(spacing:8) {
                        Text(amount).monospacedDigit().foregroundStyle(.secondary)
                        Stepper(row.label,value:number,in:range,step:row.step ?? 1).labelsHidden()
                    }
                } label: { label }
            case "text":
                LabeledContent {
                    TextField(row.label,text:Binding(get:{ current?.text ?? "" },set:{ preferences.set(.text($0),for:key) }))
                        .labelsHidden().textFieldStyle(.roundedBorder).frame(width:220)
                } label: { label }
            case "folder": folder
            case "shortcut": shortcut
            case "permission": permission
            case "status":
                let notice = report?.notices[row.id ?? ""] ?? ""
                Text(notice.isEmpty ? row.label : notice).font(.caption)
                    .foregroundStyle(notice.isEmpty ? Color.secondary : .orange)
                    .lineLimit(2,reservesSpace:true).help(notice)
            case "reset":
                LabeledContent {
                    Button(row.button ?? "") { row.keys?.forEach { preferences.set(nil,for:$0) } }
                        .disabled(row.keys?.allSatisfy { preferences.stored($0) == nil } != false)
                } label: { label }
            default:
                LabeledContent { Button(row.button ?? "") { center.act(tool,row.id ?? "") }.disabled(center[tool].status != nil) } label: { label }
            }
        } else {
            // A newer tool may describe a control this version does not know yet.
            LabeledContent {
                Button("在 \(tool.name) 中打开…") { center.open(tool,destination:.settings) }.disabled(center[tool].status != nil)
            } label: { label }
        }
    }

    // MARK: Choices

    /// The running tool knows which choices exist; the titles in the file are the ones written for this window.
    private var options: [ToolManifest.Option] {
        let known = row.options ?? []
        return report?.options[key]?.map { option in known.first { $0.value.matches(option.value) } ?? option } ?? known
    }
    private var choice: Binding<ToolValue?> {
        Binding(get:{ current.flatMap { now in options.first { $0.value.matches(now) }?.value } ?? current },
                set:{ if let value = $0 { preferences.set(value,for:key) } })
    }
    private var swatches: some View {
        VStack(alignment:.leading,spacing:8) {
            label
            LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:10),count:3),spacing:10) {
                ForEach(options,id:\.value) { option in
                    ToolSwatch(option:option,selected:current.map(option.value.matches) ?? false) { preferences.set(option.value,for:key) }
                }
            }
        }.padding(.vertical,4)
    }

    // MARK: Numbers

    private var range: ClosedRange<Double> { (row.min ?? 0)...(row.max ?? 1) }
    private var number: Binding<Double> {
        Binding(get:{ Swift.min(range.upperBound,Swift.max(range.lowerBound,current?.number ?? range.lowerBound)) },set:{ value in
            let step = row.step ?? (range.upperBound-range.lowerBound)/100
            // Rounded again, or 1.3 + 9 * 0.05 would be stored as 1.7500000000000002.
            preferences.set(.number(((value/step).rounded()*step*1e6).rounded()/1e6),for:key)
        })
    }
    private var amount: String {
        let value = number.wrappedValue*(row.scale ?? 1), step = (row.step ?? 1)*(row.scale ?? 1)
        let text = value.formatted(.number.grouping(.never).precision(.fractionLength(step < 1 ? 2 : 0)))
        return text + (row.unit.map { $0 == "%" ? $0 : " "+$0 } ?? "")
    }

    // MARK: Files, shortcuts and access

    private var folder: some View {
        let path = ((current?.text ?? "") as NSString).expandingTildeInPath
        return LabeledContent {
            HStack(spacing:8) {
                Text((path as NSString).abbreviatingWithTildeInPath).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).frame(maxWidth:230,alignment:.trailing).help(path)
                Button("更改…") {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true
                    panel.canChooseFiles = false
                    panel.canCreateDirectories = true
                    panel.prompt = "选择"
                    panel.directoryURL = URL(fileURLWithPath:path,isDirectory:true)
                    panel.begin { if $0 == .OK, let url = panel.url { preferences.set(.text(url.path),for:key) } }
                }
                Button { NSWorkspace.shared.open(URL(fileURLWithPath:path,isDirectory:true)) } label: { Image(systemName:"arrow.right.circle") }
                    .buttonStyle(.borderless).help("在访达中显示").accessibilityLabel("在访达中显示\(row.label)")
            }
        } label: { label }
    }
    private var shortcut: some View {
        let id = row.id ?? "", title = report?.shortcuts[id] ?? ""
        return LabeledContent {
            ToolShortcutField(center:center,tool:tool,id:id,label:row.label,title:title).disabled(report == nil)
        } label: { label }
    }
    private var permission: some View {
        let id = row.id ?? "", granted = report?.permissions[id] == "granted"
        return LabeledContent {
            Button(granted ? "已允许" : "前往授权…") { center.act(tool,"permission:"+id) }
                .disabled(report == nil || granted || center[tool].status != nil)
        } label: { label }
    }
}

/// A menu choice. Its own view so that a long font list is only followed where it is shown.
private struct ToolChoice: View {
    let row: ToolManifest.Row
    let label: ToolLabel
    let current: ToolValue?
    let options: [ToolManifest.Option]
    let set: (ToolValue) -> Void
    @ObservedObject private var fonts = ToolFonts.shared

    var body: some View {
        let installed = row.source == "fonts" ? fonts.all : row.source == "monospacedFonts" ? fonts.monospaced : []
        let first = installed.filter { row.suggested?.contains($0.value.text) == true }
        let rest = installed.filter { row.suggested?.contains($0.value.text) != true }
        let match = current.flatMap { now in (options+installed).first { $0.value.matches(now) } }
        Picker(selection:Binding<ToolValue?>(get:{ match?.value ?? current },set:{ if let value = $0 { set(value) } })) {
            ForEach(options,id:\.value) { Text($0.title).tag(ToolValue?.some($0.value)) }
            if !first.isEmpty { Divider(); ForEach(first,id:\.value) { Text($0.title).tag(ToolValue?.some($0.value)) } }
            if !rest.isEmpty { Divider(); ForEach(rest,id:\.value) { Text($0.title).tag(ToolValue?.some($0.value)) } }
            // A disconnected device or a removed font stays selected instead of leaving the menu blank.
            if match == nil, let current { Divider(); Text(row.source == nil ? current.text : current.text+"（不可用）").tag(ToolValue?.some(current)) }
        } label: { label }
        .onAppear { if row.source?.lowercased().hasSuffix("fonts") == true { fonts.load() } }
    }
}

private struct ToolSwatch: View {
    let option: ToolManifest.Option
    let selected: Bool
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme

    private func color(_ index: Int, _ fallback: Color) -> Color {
        guard let list = scheme == .dark ? option.dark ?? option.light : option.light, list.indices.contains(index),
              let value = UInt32(list[index].drop { $0 == "#" },radix:16) else { return fallback }
        return Color(.sRGB,red:Double(value >> 16 & 255)/255,green:Double(value >> 8 & 255)/255,blue:Double(value & 255)/255)
    }
    var body: some View {
        Button(action:action) {
            VStack(spacing:5) {
                VStack(alignment:.leading,spacing:3) {
                    Text("标题").font(.system(size:12,weight:.bold))
                    HStack(spacing:4) { Text("正文"); Text("链接").foregroundStyle(color(2,.accentColor)) }.font(.system(size:10))
                }.foregroundStyle(color(1,.primary)).padding(8).frame(maxWidth:.infinity,alignment:.leading)
                    .background(color(0,Color(nsColor:.textBackgroundColor)),in:RoundedRectangle(cornerRadius:7))
                    .overlay(RoundedRectangle(cornerRadius:7).strokeBorder(selected ? Color.accentColor : .primary.opacity(0.15),lineWidth:selected ? 2 : 1))
                Text(option.title).font(.system(size:11))
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(option.title).accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Click, then press the new keys. Esc cancels and Delete clears. The tool itself decides whether it can use them.
private struct ToolShortcutField: View {
    @ObservedObject var center: ToolCenter
    let tool: OtohaTool
    let id: String, label: String, title: String
    @State private var monitor: Any?

    private var target: ToolCenter.ShortcutTarget { .init(tool:tool,id:id) }
    private var recording: Bool { center.recordingShortcut == target }
    var body: some View {
        HStack(spacing:6) {
            Button { recording ? stop() : start() } label: {
                Text(recording ? "按下新的组合键…" : title.isEmpty ? "未设置" : title).monospacedDigit().frame(minWidth:112)
                    .foregroundStyle(recording || title.isEmpty ? Color.secondary : .primary)
            }.overlay {
                if recording { RoundedRectangle(cornerRadius:6).stroke(Color.accentColor,lineWidth:2).allowsHitTesting(false) }
            }.help(recording ? "按 Esc 取消，按 Delete 清除" : "点按后按下新的组合键")
                .accessibilityLabel("\(label)的快捷键").accessibilityValue(title.isEmpty ? "未设置" : title)
            Button { stop(); center.setShortcut(target,nil) } label: { Image(systemName:"xmark.circle.fill") }
                .buttonStyle(.borderless).foregroundStyle(.secondary).disabled(title.isEmpty)
                .help("清除快捷键").accessibilityLabel("清除\(label)的快捷键")
        }
        .onChange(of:center.recordingShortcut) { current in if current != target { removeMonitor() } }
        .onReceive(NotificationCenter.default.publisher(for:NSWindow.didResignKeyNotification)) { _ in if recording { stop() } }
        .onDisappear { stop() }
    }

    private func start() {
        center.recordingShortcut = target
        removeMonitor()
        monitor = NSEvent.addLocalMonitorForEvents(matching:[.keyDown,.leftMouseDown,.rightMouseDown]) { event in
            guard center.recordingShortcut == target else { return event }
            guard event.type == .keyDown else { stop(); return event }
            let plain = event.modifierFlags.intersection([.command,.option,.control,.shift]).isEmpty
            if plain && Int(event.keyCode) == kVK_Escape { stop(); return nil }
            let clears = plain && [kVK_Delete,kVK_ForwardDelete].contains(Int(event.keyCode))
            stop()
            center.setShortcut(target,clears ? nil : event)
            return nil
        }
    }
    private func stop() {
        removeMonitor()
        if recording { center.recordingShortcut = nil }
    }
    private func removeMonitor() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}
