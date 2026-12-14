import AppKit

enum CompanionOccasion: String {
    case boot, unlock, chat, click
    /// A one-off message from a script, a dropped to-do or the calendar, shown like a line of speech.
    case notice
}

// One deadline per active session. Repeated notifications and missed intervals
// never queue extra greetings or catch-up chatter.
struct CompanionSchedule {
    private(set) var available: Bool
    private(set) var nextChat: Double?
    private(set) var welcome: CompanionOccasion?
    private var firstBoot: Bool
    init(now: Double, available: Bool, firstBoot: Bool) {
        self.available = available
        self.firstBoot = firstBoot
        if available {
            nextChat = now + 900
            welcome = firstBoot ? .boot : nil
        }
    }
    mutating func session(_ active: Bool, now: Double, greetOnReturn: Bool = true) {
        guard active != available else { return }
        available = active
        nextChat = active ? now + 900 : nil
        welcome = active ? (firstBoot ? .boot : (greetOnReturn ? .unlock : nil)) : nil
    }
    mutating func take(now: Double, greetings: Bool, chat: Bool, busy: Bool) -> CompanionOccasion? {
        guard available else { return nil }
        if !greetings { welcome = nil; firstBoot = false }
        if let welcome, !busy {
            self.welcome = nil
            firstBoot = false
            return welcome
        }
        if let nextChat, now >= nextChat {
            self.nextChat = now + 900
            return chat && !busy ? .chat : nil
        }
        return nil
    }
    mutating func resetChat(now: Double) { nextChat = available ? now + 900 : nil }
}

final class DesktopSession {
    private var observers: [(NotificationCenter,NSObjectProtocol)] = []
    /// The displays can sleep on their own, without locking the screen; nothing of the pet shows then.
    private var locked: Bool, inactive: Bool, sleeping = false, displaysAsleep = false
    var available: Bool { !locked && !inactive && !sleeping && !displaysAsleep }
    private var returnsFromLock = false
    var changed: ((Bool, Bool) -> Void)?
    private static var session: [String:Any] { CGSessionCopyCurrentDictionary() as? [String:Any] ?? [:] }
    private static var screenLocked: Bool { session["CGSSessionScreenIsLocked"] as? Bool ?? false }
    static var bootID: String? {
        var uuid = [CChar](repeating:0,count:64)
        var count = uuid.count
        if sysctlbyname("kern.bootsessionuuid",&uuid,&count,nil,0) == 0 { return String(cString:uuid) }
        var boot = timeval()
        count = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime",&boot,&count,nil,0) == 0 else { return nil }
        return String(boot.tv_sec)
    }
    init() {
        locked = Self.screenLocked
        inactive = Self.session[kCGSessionOnConsoleKey as String] as? Bool == false
        returnsFromLock = locked || inactive
        let distributed = DistributedNotificationCenter.default()
        let workspace = NSWorkspace.shared.notificationCenter
        func observe(_ center: NotificationCenter, _ name: Notification.Name, _ update: @escaping (DesktopSession)->Void) {
            let token = center.addObserver(forName:name,object:nil,queue:.main) { [weak self] _ in
                guard let self else { return }
                let previous = self.available
                update(self)
                if self.locked || self.inactive { self.returnsFromLock = true }
                if previous != self.available {
                    self.changed?(self.available,self.returnsFromLock)
                    if self.available { self.returnsFromLock = false }
                }
            }
            observers.append((center,token))
        }
        observe(distributed,.init("com.apple.screenIsLocked")) { $0.locked = true }
        observe(distributed,.init("com.apple.screenIsUnlocked")) { $0.locked = false }
        observe(workspace,NSWorkspace.sessionDidResignActiveNotification) { $0.inactive = true }
        observe(workspace,NSWorkspace.sessionDidBecomeActiveNotification) { $0.inactive = false; $0.locked = Self.screenLocked }
        observe(workspace,NSWorkspace.willSleepNotification) { $0.sleeping = true }
        observe(workspace,NSWorkspace.didWakeNotification) { $0.sleeping = false; $0.locked = Self.screenLocked }
        observe(workspace,NSWorkspace.screensDidSleepNotification) { $0.displaysAsleep = true }
        observe(workspace,NSWorkspace.screensDidWakeNotification) { $0.displaysAsleep = false; $0.locked = Self.screenLocked }
    }
    deinit { for (center,token) in observers { center.removeObserver(token) } }
}
