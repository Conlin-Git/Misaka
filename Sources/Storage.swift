import AppKit
import SQLite3

struct Profile: Codable, Equatable, Identifiable {
    let id:String
    var name:String
    var pinnedAction:String?
    static let slotCount = 30
    static func paddedSlots(_ configured: [String]) -> [String] {
        Array(configured.prefix(slotCount)) + Array(repeating:"", count:max(0,slotCount-configured.count))
    }
    var slots = paddedSlots(["Breathing_Idle","Waving","Agreeing","Clap","Arm_Stretching","Catwalk_Walk","Jump","Pointing_Forward"])
    var reminderAction: PetAction? {
        guard slots.indices.contains(reminder) else { return nil }
        return PetAction(rawValue:slots[reminder])
    }
    var reminder=7, yaw:Float=0, zoom:Double=1, mapping:[String:Int]=[:]
    var outfit:Outfit?
    static let original=Profile(id:"original",name:"汐见音羽")
}
enum DesktopSize {
    static let minimum = 0.10
    static let standard = 0.25
    static let maximum = 1.0/3.0

    static func clamp(_ fraction: Double) -> Double {
        fraction.isFinite ? min(maximum,max(minimum,fraction)) : standard
    }

    static func windowHeight(fraction: Double, screenHeight: Double, characterHeight: Double) -> Double {
        floor(screenHeight*clamp(fraction)*PetView.desktopProjectionHeight/characterHeight)
    }
}
struct PetTask:Identifiable,Codable,Equatable {
    var id=UUID().uuidString
    var title:String
    var due:Date?
    var done=false
    var delivered=false
    var snoozed: Bool?
    var alarm:Bool?
    var reminder:ReminderPlan?
    var isAlarm:Bool {alarm == true}
    var reminderDuration:Int {
        let seconds=reminder?.duration ?? ReminderPlan.defaultDuration
        return ReminderPlan.durations.contains(seconds) ? seconds:ReminderPlan.defaultDuration
    }
    var reminderPending:Bool {!done && (!delivered || reminder?.repeats == true)}
    init(title:String,due:Date?) {self.title=title;self.due=due}
}

struct ReminderPlan:Codable,Equatable {
    static let durations=[5,15,25,35,45,55,60]
    static let defaultDuration=15
    var hour:Int
    var minute:Int
    var weekdays:Set<Int> = []
    var duration=Self.defaultDuration
    var action:String?
    var repeats:Bool {!weekdays.isEmpty}
    var timeLabel:String {String(format:"%02d:%02d",hour,minute)}

    func nextDate(after date:Date, calendar:Calendar = .current)->Date? {
        let days:[Int?] = weekdays.isEmpty ? [nil] : weekdays.map(Optional.some)
        return days.compactMap { day in
            calendar.nextDate(after:date,matching:DateComponents(hour:hour,minute:minute,second:0,weekday:day),
                              matchingPolicy:.nextTimePreservingSmallerComponents,repeatedTimePolicy:.first)
        }.min()
    }

    func usesSameTime(as other:Self)->Bool {
        hour==other.hour && minute==other.minute && weekdays==other.weekdays
    }
}
final class TaskDatabase {
    private var db:OpaquePointer?
    private let url: URL
    private(set) var backup: URL?

    init(_ url:URL)throws {
        self.url = url
        do { try open() } catch { try recover(error) }
    }

    private func open() throws {
        guard sqlite3_open(url.path,&db)==SQLITE_OK else {throw PetError("无法打开待办数据库")}
        sqlite3_busy_timeout(db,3000)
        try execute("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL;")
        try execute("CREATE TABLE IF NOT EXISTS tasks(id TEXT PRIMARY KEY, body BLOB NOT NULL)")
    }

    private func recover(_ error: Error) throws {
        // Locks, missing permissions and disk errors must never trigger a reset.
        guard let handle = db, backup == nil,
              [SQLITE_CORRUPT, SQLITE_NOTADB].contains(sqlite3_errcode(handle)) else { throw error }
        sqlite3_close(handle)
        db = nil
        let destination = url.appendingPathExtension("corrupt.\(Int(Date().timeIntervalSince1970))")
        let files = FileManager.default
        var moved = [(URL, URL)]()
        do {
            for suffix in ["", "-wal", "-shm", "-journal"] {
                let from = URL(fileURLWithPath:url.path + suffix)
                guard suffix.isEmpty || files.fileExists(atPath:from.path) else { continue }
                let to = URL(fileURLWithPath:destination.path + suffix)
                try files.moveItem(at:from,to:to)
                moved.append((from,to))
            }
        } catch {
            for (from,to) in moved.reversed() { try? files.moveItem(at:to,to:from) }
            throw error
        }
        backup = destination
        try open()
    }
    deinit {sqlite3_close(db)}
    private func execute(_ sql:String)throws {
        guard sqlite3_exec(db,sql,nil,nil,nil)==SQLITE_OK else {throw PetError(String(cString:sqlite3_errmsg(db)))}
    }
    func load()throws->[PetTask] {
        do { return try rows() } catch {
            try recover(error)
            return try rows()
        }
    }
    private func rows()throws->[PetTask] {
        var statement:OpaquePointer?
        guard sqlite3_prepare_v2(db,"SELECT body, rowid FROM tasks ORDER BY rowid",-1,&statement,nil)==SQLITE_OK else {throw PetError("无法读取待办")}
        defer {sqlite3_finalize(statement)}
        var rows:[PetTask]=[]
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW:
                guard let p=sqlite3_column_blob(statement,0),
                      let task = try? JSONDecoder().decode(PetTask.self,from:Data(bytes:p,count:Int(sqlite3_column_bytes(statement,0)))) else {
                    NSLog("跳过无法解码的待办记录，行号 %lld",sqlite3_column_int64(statement,1))
                    continue
                }
                rows.append(task)
            case SQLITE_DONE:return rows
            default:throw PetError("读取待办失败")
            }
        }
    }
    func set(_ task:PetTask,delete:Bool=false)throws {
        let sql=delete ? "DELETE FROM tasks WHERE id=?":"INSERT INTO tasks(id,body) VALUES(?,?) ON CONFLICT(id) DO UPDATE SET body=excluded.body"
        var st:OpaquePointer?
        guard sqlite3_prepare_v2(db,sql,-1,&st,nil)==SQLITE_OK else {throw PetError("无法准备写入")}
        defer {sqlite3_finalize(st)}
        let copy=unsafeBitCast(-1,to:sqlite3_destructor_type.self)
        sqlite3_bind_text(st,1,task.id,-1,copy)
        if !delete {let data=try JSONEncoder().encode(task);_ = data.withUnsafeBytes {sqlite3_bind_blob(st,2,$0.baseAddress,Int32($0.count),copy)}}
        guard sqlite3_step(st)==SQLITE_DONE else {throw PetError(String(cString:sqlite3_errmsg(db)))}
    }
}

extension CompanionStats {
    var longTermMilestones: [CompanionMilestone] {
        let days = dayCount
        return [30,100,365].map { target in
            CompanionMilestone(id:"days-\(target)",title:"相伴 \(target) 天",detail:"累计陪伴 \(target) 天",
                rewardTitle:"陪伴纪念",progress:min(1,Double(days)/Double(target)),
                currentText:"\(days)/\(target) 天",unlocked:days >= target,accessory:nil,
                bonusLine:"今天是我们相伴的第 \(target) 天，拍张明信片吧！")
        }
    }

    func monthlyCaption(at date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier:"en_US_POSIX")
        formatter.dateFormat = "yyyy-MM"
        let month = formatter.string(from:date)
        let days = Set(activeDays.filter { $0.hasPrefix(month+"-") }).count
        return "\(month) · 本月相伴 \(days) 天 · 累计 \(dayCount) 天"
    }
}

final class Library:ObservableObject {
    lazy var tools = ToolCenter(directory:directory,defaults:defaults)
    lazy var life = LifePreferences(defaults: defaults)
    let codex: CodexCompanion
    /// The app's data folder. Data saved under the app's earlier name moves here on first launch;
    /// stored paths are relative to the folder, so imported characters and outfits keep working.
    static func supportFolder(in support: URL, files: FileManager = .default) -> URL {
        let folder = support.appendingPathComponent("ShiomiOtoha")
        let earlier = support.appendingPathComponent("Misaka")
        if !files.fileExists(atPath:folder.path), files.fileExists(atPath:earlier.path) {
            try? files.moveItem(at:earlier,to:folder)
        }
        return folder
    }
    let directory:URL, database:TaskDatabase
    private let defaults:UserDefaults
    @Published private(set) var profiles:[Profile]
    @Published private(set) var active:String
    @Published private(set) var tasks:[PetTask]
    @Published var error=""
    @Published var notificationStatus = "检查中"
    @Published var horizontalRotation: Bool { didSet { defaults.set(horizontalRotation,forKey:"horizontalRotation") } }
    @Published var importing=false
    @Published var hourly:Bool {didSet{defaults.set(hourly,forKey:"hourly");onSchedule?()}}
    @Published var hourlyText:String {didSet{defaults.set(hourlyText,forKey:"hourlyText")}}
    /// Played by reminders that do not choose their own action; empty means none.
    @Published var reminderAction:String {didSet{defaults.set(reminderAction,forKey:"reminderAction")}}
    var defaultReminderAction:PetAction? {PetAction(rawValue:reminderAction)}
    @Published var greetings: Bool { didSet { defaults.set(greetings,forKey:"greetings"); onCompanionChange?() } }
    @Published var chatter: Bool { didSet { defaults.set(chatter,forKey:"chatter"); onCompanionChange?() } }
    @Published var clickReplies: Bool { didSet { defaults.set(clickReplies,forKey:"clickReplies"); onCompanionChange?() } }
    // Interaction, health and quiet-time preferences.
    @Published var touchReactions: Bool { didSet { defaults.set(touchReactions,forKey:"touchReactions") } }
    @Published var perch: Bool { didSet { defaults.set(perch,forKey:"perch") } }
    @Published var sedentary: Bool { didSet { defaults.set(sedentary,forKey:"sedentary"); onActivityChange?() } }
    @Published var sedentaryMinutes: Int { didSet { defaults.set(sedentaryMinutes,forKey:"sedentaryMinutes"); onActivityChange?() } }
    @Published var hideInFullScreen: Bool { didSet { defaults.set(hideInFullScreen,forKey:"hideInFullScreen"); onDistractionChange?() } }
    @Published var quietInCalls: Bool { didSet { defaults.set(quietInCalls,forKey:"quietInCalls"); onDistractionChange?() } }
    /// When the pet is on an external monitor, auto-hide rules (full-screen, meetings, app rules) keep her visible.
    @Published var keepVisibleOnExternalDisplay: Bool { didSet { defaults.set(keepVisibleOnExternalDisplay,forKey:"keepVisibleOnExternalDisplay"); onDistractionChange?() } }
    /// Per-application auto-hide or quiet rules keyed by bundle identifier.
    @Published private(set) var appRules: [AppRule]
    /// Automatically dance when music is playing.
    @Published var musicDance: Bool { didSet { defaults.set(musicDance,forKey:"musicDance"); onMusicDanceChange?() } }
    /// Follow the live tempo and beat of music via local CoreAudio analysis.
    @Published var musicBeatSync: Bool { didSet { defaults.set(musicBeatSync,forKey:"musicBeatSync"); onMusicDanceChange?() } }
    /// Show audio-reactive ground halo, floating notes, and rim lighting while dancing to music.
    @Published var musicEffects: Bool { didSet { defaults.set(musicEffects,forKey:"musicEffects"); onMusicDanceChange?() } }
    /// Which music player(s) trigger automatic dancing.
    @Published var musicSourceMode: MusicSourceMode { didSet { defaults.set(musicSourceMode.rawValue,forKey:"musicSourceMode"); onMusicDanceChange?() } }
    /// Optional genre lock for random & music dancing.
    @Published var danceStyleFilter: DanceStyleFilter { didSet { defaults.set(danceStyleFilter.rawValue,forKey:"danceStyleFilter"); onMusicDanceChange?() } }
    /// Automatically equip the built-in headphones accessory while dancing to music.
    @Published var musicAutoHeadphones: Bool { didSet { defaults.set(musicAutoHeadphones,forKey:"musicAutoHeadphones"); onMusicDanceChange?() } }
    /// Optional outfit preset id to auto-wear while dancing to music (empty = keep current outfit).
    @Published var musicOutfitPresetID: String { didSet { defaults.set(musicOutfitPresetID,forKey:"musicOutfitPresetID"); onMusicDanceChange?() } }
    /// Show a gentle bubble with the song title when tracks change during music dancing.
    @Published var musicTrackBubble: Bool { didSet { defaults.set(musicTrackBubble,forKey:"musicTrackBubble") } }
    /// Live status string shown in Settings for music dance linkage.
    @Published var musicStatusText: String = ""
    /// Day/night and appearance-aware lighting mode.
    @Published var lightingMode: LightingMode { didSet { defaults.set(lightingMode.rawValue,forKey:"lightingMode"); onAtmosphereChange?() } }
    /// Soft contact shadow beneath the character's feet.
    @Published var footShadow: Bool { didSet { defaults.set(footShadow,forKey:"footShadow"); onAtmosphereChange?() } }
    /// Gentle yawn & sleep reminder during late-night hours (23:00–04:00).
    @Published var lateNightReminder: Bool { didSet { defaults.set(lateNightReminder,forKey:"lateNightReminder") } }
    /// Saved outfit presets per character profile.
    @Published private(set) var customOutfitPresets: [String:[OutfitPreset]]
    /// Local override (set via UserDefaults `unlockAllAccessories`) to unlock all built-in accessories.
    var unlockAllAccessories: Bool { defaults.bool(forKey: "unlockAllAccessories") }
    @Published private(set) var companionStats: CompanionStats
    @Published var calendarAlerts: Bool { didSet { defaults.set(calendarAlerts,forKey:"calendarAlerts"); onCalendarChange?() } }
    @Published var calendarLead: Int { didSet { defaults.set(calendarLead,forKey:"calendarLead"); onCalendarChange?() } }
    /// Seconds between automatic actions from the desktop rotation.
    @Published var autoPlaySeconds: Int { didSet { defaults.set(autoPlaySeconds,forKey:"autoPlaySeconds") } }
    @Published var hotKeys: Bool { didSet { defaults.set(hotKeys,forKey:"hotKeys"); onHotKeysChange?() } }
    /// The shortcut of each global action; a missing entry means the user cleared it.
    @Published private(set) var shortcuts: [HotKeyAction:HotKeyShortcut]
    /// Why a shortcut could not be registered, by action. Filled in by the app after each registration.
    @Published var hotKeyProblems: [HotKeyAction:String] = [:]
    /// The action whose shortcut is being recorded; global shortcuts are off meanwhile so the keys reach the recorder.
    @Published var recordingHotKey: HotKeyAction? = nil { didSet { if oldValue != recordingHotKey { onHotKeysChange?() } } }
    /// Favourite actions of each character, by profile id.
    @Published private(set) var favorites: [String:[String]]
    /// Actions played lately from the menus, a click or the preview, newest first.
    @Published private(set) var recentActions: [String]
    static let recentLimit = 10
    @Published var frameRate: FrameRatePolicy {
        didSet { defaults.set(frameRate.fixed,forKey:"frameRateFixed"); defaults.set(frameRate.top,forKey:"frameRateTop") }
    }
    static let sedentaryChoices = [30,45,60,90]
    static let calendarLeadChoices = [5,10,15,30]
    static let autoPlayChoices = [15,30,60,300]
    var onActivityChange: (() -> Void)?
    var onCalendarChange: (() -> Void)?
    var onHotKeysChange: (() -> Void)?
    var onDistractionChange: (() -> Void)?
    var onMusicDanceChange: (() -> Void)?
    var onAtmosphereChange: (() -> Void)?
    var onMilestoneUnlocked: ((CompanionMilestone) -> Void)?
    @Published private(set) var desktopSize: Double
    var onDesktopSizeChange: (() -> Void)?
    var onCompanionChange: (() -> Void)?
    var onSchedule:(()->Void)?, onChangeTask:((PetTask,Bool)->Void)?
    init(directory:URL,defaults:UserDefaults = .standard)throws {
        self.directory=directory;self.defaults=defaults
        codex = CodexCompanion(defaults:defaults)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        database=try TaskDatabase(directory.appendingPathComponent("tasks.sqlite"))
        tasks=try database.load()
        let all=defaults.data(forKey:"profiles").flatMap{try? JSONDecoder().decode([Profile].self,from:$0)} ?? [.original]
        profiles=all.map { saved in
            var profile=saved
            // Saved before the built-in character was renamed.
            if profile.id=="original" && profile.name=="御坂美琴" {profile.name=Profile.original.name}
            profile.slots=Profile.paddedSlots(saved.slots)
            return profile
        }
        let selected = defaults.string(forKey:"activeProfile") ?? "original"
        active=selected
        let previous = all.first { $0.id == selected } ?? .original
        let legacySize: Double
        switch defaults.object(forKey:"desktopSizeDivisor") as? Int {
        case 0:
            let characterHeight = selected == "original" ? 1.17435 : 1.25
            let screenHeight = NSScreen.main?.frame.height ?? 900
            legacySize = 167*characterHeight/(PetView.desktopProjectionHeight*screenHeight)
        case 3: legacySize = DesktopSize.maximum
        default: legacySize = DesktopSize.standard
        }
        let initialSize = DesktopSize.clamp(defaults.object(forKey:"desktopSize") as? Double ?? legacySize*previous.zoom)
        desktopSize = initialSize
        defaults.set(initialSize,forKey:"desktopSize")
        greetings = defaults.object(forKey:"greetings") as? Bool ?? true
        chatter = defaults.object(forKey:"chatter") as? Bool ?? true
        clickReplies = defaults.object(forKey:"clickReplies") as? Bool ?? true
        func flag(_ key: String, _ fallback: Bool) -> Bool { defaults.object(forKey:key) as? Bool ?? fallback }
        horizontalRotation = flag("horizontalRotation",true)
        touchReactions = flag("touchReactions",true)
        perch = flag("perch",true)
        sedentary = flag("sedentary",true)
        sedentaryMinutes = Self.sedentaryChoices.contains(defaults.integer(forKey:"sedentaryMinutes")) ? defaults.integer(forKey:"sedentaryMinutes") : 60
        hideInFullScreen = flag("hideInFullScreen",true)
        quietInCalls = flag("quietInCalls",true)
        keepVisibleOnExternalDisplay = flag("keepVisibleOnExternalDisplay",true)
        appRules = defaults.data(forKey:"appRules").flatMap { try? JSONDecoder().decode([AppRule].self,from:$0) } ?? []
        musicDance = flag("musicDance",true)
        musicBeatSync = flag("musicBeatSync",true)
        musicEffects = flag("musicEffects",true)
        musicSourceMode = defaults.string(forKey:"musicSourceMode").flatMap(MusicSourceMode.init(rawValue:)) ?? .auto
        danceStyleFilter = defaults.string(forKey:"danceStyleFilter").flatMap(DanceStyleFilter.init(rawValue:)) ?? .all
        musicAutoHeadphones = flag("musicAutoHeadphones",true)
        if defaults.string(forKey:"musicOutfitPresetID") == "preset-yoga" {
            defaults.removeObject(forKey:"musicOutfitPresetID")
        }
        musicOutfitPresetID = defaults.string(forKey:"musicOutfitPresetID") ?? ""
        musicTrackBubble = flag("musicTrackBubble",true)
        lightingMode = defaults.string(forKey:"lightingMode").flatMap(LightingMode.init(rawValue:)) ?? .auto
        footShadow = flag("footShadow",true)
        lateNightReminder = flag("lateNightReminder",true)
        customOutfitPresets = defaults.data(forKey:"customOutfitPresets")
            .flatMap { try? JSONDecoder().decode([String:[OutfitPreset]].self, from:$0) } ?? [:]
        var loadedStats = defaults.data(forKey:"companionStats")
            .flatMap { try? JSONDecoder().decode(CompanionStats.self, from:$0) } ?? CompanionStats()
        _ = loadedStats.recordToday()
        companionStats = loadedStats
        defaults.set(try? JSONEncoder().encode(loadedStats), forKey:"companionStats")
        calendarAlerts = flag("calendarAlerts",false)
        calendarLead = Self.calendarLeadChoices.contains(defaults.integer(forKey:"calendarLead")) ? defaults.integer(forKey:"calendarLead") : 10
        autoPlaySeconds = Self.autoPlayChoices.contains(defaults.integer(forKey:"autoPlaySeconds")) ? defaults.integer(forKey:"autoPlaySeconds") : 15
        hotKeys = flag("hotKeys",true)
        shortcuts = Dictionary(uniqueKeysWithValues:HotKeyAction.allCases.compactMap { action in
            HotKeyShortcut.stored(for:action,in:defaults).map { (action,$0) }
        })
        favorites = (defaults.dictionary(forKey:"favoriteActions") as? [String:[String]]) ?? [:]
        recentActions = Array(((defaults.array(forKey:"recentActions") as? [String]) ?? []).prefix(Self.recentLimit))
        let top = defaults.integer(forKey:"frameRateTop")
        frameRate = FrameRatePolicy(fixed:flag("frameRateFixed",false),top:FrameRatePolicy.choices.contains(top) ? top : FrameRatePolicy().top)
        hourly=defaults.bool(forKey:"hourly");hourlyText=defaults.string(forKey:"hourlyText") ?? "起来走走，看看远处。"
        // The reminder action used to be a rotation slot of the active character; keep that choice once.
        reminderAction=defaults.string(forKey:"reminderAction") ?? previous.reminderAction?.rawValue ?? ""
        defaults.set(reminderAction,forKey:"reminderAction")
    }
    func shortcut(_ action: HotKeyAction) -> HotKeyShortcut? { shortcuts[action] }
    /// Saves a shortcut, or clears it with nil. Returns why it was refused.
    @discardableResult func setShortcut(_ shortcut: HotKeyShortcut?, for action: HotKeyAction) -> String? {
        if let shortcut {
            guard shortcut.hasCommandModifier else { return "快捷键需要包含 ⌘、⌃ 或 ⌥ 中的至少一个。" }
            if let other = shortcuts.first(where:{ $0.key != action && $0.value == shortcut })?.key {
                return "\(shortcut.title) 已用于「\(other.title)」。"
            }
        }
        shortcuts[action] = shortcut
        HotKeyShortcut.store(shortcut,for:action,in:defaults)
        onHotKeysChange?()
        return nil
    }
    /// Back to the shortcut the app shipped with, unless the other action now uses it.
    @discardableResult func resetShortcut(_ action: HotKeyAction) -> String? { setShortcut(action.defaultShortcut,for:action) }
    func appRule(for bundleID: String?) -> AppRuleMode? {
        guard let bundleID, !bundleID.isEmpty else { return nil }
        return appRules.first { $0.bundleID == bundleID }?.mode
    }
    func setAppRule(_ rule: AppRule) {
        if let i = appRules.firstIndex(where: { $0.bundleID == rule.bundleID }) {
            appRules[i] = rule
        } else {
            appRules.append(rule)
            appRules.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
        saveAppRules()
    }
    func removeAppRule(bundleID: String) {
        appRules.removeAll { $0.bundleID == bundleID }
        saveAppRules()
    }
    private func saveAppRules() {
        defaults.set(try? JSONEncoder().encode(appRules), forKey: "appRules")
        onDistractionChange?()
    }

    // MARK: Outfit Presets

    func outfitPresets(for profile: String) -> [OutfitPreset] {
        let builtins = profile == "original" ? OutfitPreset.originalDefaults : []
        return builtins + (customOutfitPresets[profile] ?? [])
    }

    @discardableResult
    func saveOutfitPreset(name: String, outfit: Outfit, profile: String) -> OutfitPreset {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let preset = OutfitPreset(id: "preset-" + UUID().uuidString, name: trimmed.isEmpty ? "我的搭配" : trimmed, outfit: outfit, isBuiltin: false)
        var list = customOutfitPresets[profile] ?? []
        list.append(preset)
        customOutfitPresets[profile] = list
        defaults.set(try? JSONEncoder().encode(customOutfitPresets), forKey: "customOutfitPresets")
        return preset
    }

    func updateOutfitPreset(_ preset: OutfitPreset, profile: String) {
        guard !preset.isBuiltin, let i = customOutfitPresets[profile]?.firstIndex(where:{ $0.id == preset.id }) else { return }
        customOutfitPresets[profile]?[i] = preset
        defaults.set(try? JSONEncoder().encode(customOutfitPresets), forKey:"customOutfitPresets")
    }

    func deleteOutfitPreset(id: String, profile: String) {
        var list = customOutfitPresets[profile] ?? []
        list.removeAll { $0.id == id }
        customOutfitPresets[profile] = list.isEmpty ? nil : list
        defaults.set(try? JSONEncoder().encode(customOutfitPresets), forKey: "customOutfitPresets")
        if musicOutfitPresetID == id { musicOutfitPresetID = "" }
    }

    // MARK: Companion Stats & Milestones

    func updateCompanionStats(_ mutate: (inout CompanionStats) -> Void) {
        let before = Set((CompanionMilestone.evaluate(companionStats) + companionStats.longTermMilestones).filter(\.unlocked).map(\.id))
        var next = companionStats
        mutate(&next)
        guard next != companionStats else { return }
        companionStats = next
        defaults.set(try? JSONEncoder().encode(next), forKey: "companionStats")
        let after = CompanionMilestone.evaluate(next) + next.longTermMilestones
        for m in after where m.unlocked && !before.contains(m.id) {
            onMilestoneUnlocked?(m)
        }
    }

    private var recordedDay: DateInterval?
    private var recordedZone: TimeZone?
    func recordCompanionToday() {
        let now = Date(), zone = TimeZone.current
        if recordedZone == zone, let day = recordedDay, now >= day.start, now < day.end { return }
        recordedZone = zone
        recordedDay = Calendar.current.dateInterval(of:.day,for:now)
        updateCompanionStats { _ = $0.recordToday() }
    }
    func addMusicCompanionSeconds(_ seconds: Double) { updateCompanionStats { $0.addMusic(seconds: seconds) } }
    func recordTaskCompletedMilestone() { updateCompanionStats { $0.recordTaskCompleted() } }
    func recordPhotoTakenMilestone() { updateCompanionStats { $0.recordPhotoTaken() } }
    func isFavorite(_ action: String, profile: String) -> Bool { favorites[profile]?.contains(action) ?? false }
    func setFavorite(_ action: String, profile: String, on: Bool) {
        var list = favorites[profile] ?? []
        list.removeAll { $0 == action }
        if on { list.append(action) }
        favorites[profile] = list.isEmpty ? nil : list
        defaults.set(favorites,forKey:"favoriteActions")
    }
    /// Remembers an action played from a menu, a click or the preview.
    func noteRecent(_ action: String) {
        var list = recentActions
        list.removeAll { $0 == action }
        list.insert(action,at:0)
        recentActions = Array(list.prefix(Self.recentLimit))
        defaults.set(recentActions,forKey:"recentActions")
    }
    func setDesktopSize(_ fraction: Double) {
        let size = DesktopSize.clamp(fraction)
        guard size != desktopSize else { return }
        desktopSize = size
        defaults.set(size,forKey:"desktopSize")
        onDesktopSizeChange?()
    }
    func profile(_ id:String)->Profile {profiles.first(where:{$0.id==id}) ?? .original}
    func save(_ p:Profile) {
        if let i=profiles.firstIndex(where:{$0.id==p.id}) {profiles[i]=p} else {profiles.append(p)}
        saveProfiles()
    }
    private func saveProfiles() {
        defaults.set(try? JSONEncoder().encode(profiles),forKey:"profiles")
    }
    func select(_ id:String){active=id;defaults.set(id,forKey:"activeProfile")}
    func folder(_ id:String)->URL {directory.appendingPathComponent("Models").appendingPathComponent(id)}
    func removeImportedProfile(_ id:String)->Bool {
        guard !id.isEmpty, id != "original", id != ".", id != "..", !id.contains("/"),
              profiles.contains(where:{$0.id==id}) else {return false}
        let model=folder(id)
        let files=FileManager.default
        do {
            if files.fileExists(atPath:model.path) {try files.trashItem(at:model,resultingItemURL:nil)}
        } catch {
            self.error="无法移除导入角色。"+error.localizedDescription
            return false
        }
        if active==id {select("original")}
        profiles.removeAll {$0.id==id}
        saveProfiles()
        if let presets = customOutfitPresets.removeValue(forKey:id) {
            if presets.contains(where:{ $0.id == musicOutfitPresetID }) { musicOutfitPresetID = "" }
            defaults.set(try? JSONEncoder().encode(customOutfitPresets), forKey:"customOutfitPresets")
        }
        if favorites[id] != nil {favorites[id]=nil;defaults.set(favorites,forKey:"favoriteActions")}
        try? files.removeItem(at:ActionThumbnails.folder(in:directory,profile:id))
        return true
    }
    func importFile(_ url:URL,completion:@escaping (Profile,ImportedModel)->Void) {
        guard !importing else{return}
        importing=true
        let profile=Profile(id:UUID().uuidString,name:url.deletingPathExtension().lastPathComponent)
        let destination=folder(profile.id)
        let staging=destination.appendingPathExtension("partial")
        DispatchQueue.global(qos:.userInitiated).async {
            do {
                let fm=FileManager.default
                try fm.createDirectory(at:staging,withIntermediateDirectories:true)
                guard let exe=Bundle.main.url(forAuxiliaryExecutable:"import-fbx") else {throw PetError("缺少 FBX 导入器")}
                let p=Process(), pipe=Pipe();p.executableURL=exe;p.arguments=[url.path,staging.path];p.standardError=pipe
                try p.run()
                let diagnostic=pipe.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                guard p.terminationStatus==0 else {throw PetError(String(data:diagnostic,encoding:.utf8) ?? "导入失败")}
                try fm.moveItem(at:staging,to:destination)
                let model:ImportedModel
                do {model=try ImportedModel(directory:destination)}
                catch {try? fm.removeItem(at:destination);throw error}
                DispatchQueue.main.async{self.save(profile);self.importing=false;completion(profile,model)}
            } catch {
                try? FileManager.default.removeItem(at:staging)
                DispatchQueue.main.async{self.error=error.localizedDescription;self.importing=false}
            }
        }
    }
    func saveEdit(_ edit:PetTask, original:PetTask?) -> Bool {
        guard let original else {return set(edit)}
        guard var current=tasks.first(where:{$0.id == original.id}) else {
            error="这条待办已被删除";return false
        }
        current.title=edit.title
        if edit.due != original.due && edit.due != current.due {
            current.due=edit.due
            current.delivered=false
            current.snoozed=nil
        }
        return set(current)
    }
    /// `title`: the reminder text; nil or blank keeps the current one.
    func saveReminder(_ plan:ReminderPlan?, for target:PetTask, title:String?=nil, now:Date=Date())->Bool {
        guard var current=tasks.first(where:{$0.id==target.id}), !current.done else {
            error="这条待办或提醒已不可编辑"
            return false
        }
        if let text=title?.trimmingCharacters(in:.whitespacesAndNewlines), !text.isEmpty {current.title=text}
        if let plan {
            let sameTime=current.reminder.map { $0.usesSameTime(as:plan) } ?? (
                !plan.repeats && current.due.map { due in
                    let time=Calendar.current.dateComponents([.hour,.minute],from:due)
                    return time.hour==plan.hour && time.minute==plan.minute
                } == true
            )
            if !sameTime || !current.reminderPending || current.due==nil {
                guard let due=plan.nextDate(after:now) else {return false}
                current.due=due
                current.delivered=false
            }
        } else {
            current.due=nil
            current.delivered=false
        }
        if current.due != target.due { current.snoozed=nil }
        current.reminder=plan
        return set(current)
    }
    static let defaultAlarmText="到时间啦！"
    /// `title`: the reminder text; nil or blank uses the default.
    func addAlarm(_ plan:ReminderPlan, title:String?=nil, now:Date=Date())->Bool {
        guard let due=plan.nextDate(after:now) else {return false}
        let text=title?.trimmingCharacters(in:.whitespacesAndNewlines) ?? ""
        var alarm=PetTask(title:text.isEmpty ? Self.defaultAlarmText:text,due:due)
        alarm.alarm=true
        alarm.reminder=plan
        return set(alarm)
    }
    @discardableResult func snooze(_ task: PetTask, minutes: Int, now: Date = Date()) -> Bool {
        guard minutes > 0, var current = tasks.first(where:{ $0.id == task.id }),
              !current.done, current.delivered, current.due == task.due else { return false }
        current.delivered = false
        current.due = now.addingTimeInterval(Double(minutes)*60)
        current.snoozed = true
        return set(current)
    }

    func completeReminder(_ reminder:PetTask) {
        guard var current=tasks.first(where:{$0.id==reminder.id}), !current.isAlarm,
              current.delivered, !current.done, current.due==reminder.due else {return}
        current.done=true
        current.delivered=false
        set(current)
    }
    @discardableResult func set(_ task:PetTask,delete:Bool=false)->Bool {
        do {
            try database.set(task,delete:delete)
            if delete {tasks.removeAll{$0.id==task.id}}
            else if let i=tasks.firstIndex(where:{$0.id==task.id}) {tasks[i]=task}
            else {tasks.append(task)}
            onChangeTask?(task,delete);onSchedule?();return true
        } catch {self.error=error.localizedDescription;return false}
    }
}
