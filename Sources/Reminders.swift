import AppKit
import SwiftUI
import UserNotifications

extension PetTask {
    static func quickEntry(_ input: String, now: Date = Date(), calendar: Calendar = .current) -> PetTask? {
        let text = input.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        guard let (due,rest) = leadingTime(text,now:now,calendar:calendar) else { return PetTask(title:text,due:nil) }
        let title = rest.trimmingCharacters(in:.whitespacesAndNewlines)
        return due == nil || title.isEmpty ? nil : PetTask(title:title,due:due)
    }

    /// The time a quick entry starts with and the text after it; `due` is nil when the time is not valid.
    /// Nil when the entry does not start with a time.
    private static func leadingTime(_ text: String, now: Date, calendar: Calendar) -> (due: Date?, rest: Substring)? {
        if let match = text.prefixMatch(of:#/([0-9]+)\s*分钟[以之]?后/#) {
            return (later(Double(match.1),now),text[match.range.upperBound...])
        }
        if let match = text.prefixMatch(of:#/([0-9]+(?:\.[0-9]+)?|半)\s*个?(半)?小时[以之]?后/#) {
            let hours = match.1 == "半" ? 0.5 : Double(match.1).map { $0 + (match.2 == nil ? 0 : 0.5) }
            return (later(hours.map { $0*60 },now),text[match.range.upperBound...])
        }
        // "下午3点前" names a deadline and "3点到5点" a span: keep those as plain text.
        guard let match = text.prefixMatch(of:#/(今天|明天|后天)?\s*(凌晨|早上|上午|中午|下午|傍晚|晚上)?\s*([0-9]{1,2})(?:[:：]([0-9]{2})(?![0-9])|点(?:(半)|([0-9]{1,2})分?|钟)?(?![0-9]|之?前|以前|左右|\s*[-~～—到至]))/#),
              var hour = Int(match.3) else { return nil }
        let clock = match.4 != nil
        // A bare "3点" may be day or night; only a day, a part of the day or a 24-hour number settles it.
        guard clock || match.1 != nil || match.2 != nil || hour > 12 else { return nil }
        let rest = text[match.range.upperBound...]
        let minute = match.5 != nil ? 30 : (match.4 ?? match.6).flatMap { Int($0) } ?? 0
        var days = ["今天":0,"明天":1,"后天":2][match.1 ?? "今天"] ?? 0
        switch match.2 {
        case "下午", "傍晚": if hour < 12 { hour += 12 }
        case "晚上":
            if hour == 12 { hour = 0; days += 1 } else if hour < 12 { hour += 12 }
        case "中午": if hour < 11 { hour += 12 }
        case "凌晨": if hour == 12 { hour = 0 }
        default: break
        }
        guard hour < 24, minute < 60 else { return (nil,rest) }
        guard match.1 != nil else { return (ReminderPlan(hour:hour,minute:minute).nextDate(after:now,calendar:calendar),rest) }
        let due = calendar.date(byAdding:.day,value:days,to:now)
            .flatMap { calendar.date(bySettingHour:hour,minute:minute,second:0,of:$0) }
        return (due.flatMap { $0 > now ? $0 : nil },rest)
    }
    private static func later(_ minutes: Double?, _ now: Date) -> Date? {
        guard let minutes, (1...525600).contains(minutes) else { return nil }
        return now.addingTimeInterval((minutes*60).rounded())
    }
}

struct QuickTaskView: View {
    @ObservedObject var library: Library
    let close: () -> Void
    @State private var input = ""
    @FocusState private var focused: Bool
    var body: some View {
        let task = PetTask.quickEntry(input)
        VStack(alignment:.leading,spacing:12) {
            TextField("15分钟后开会、18:30 取快递，或直接输入待办",text:$input)
                .textFieldStyle(.roundedBorder).controlSize(.large).focused($focused)
            HStack {
                Text(task?.due?.formatted(date:.abbreviated,time:.shortened) ??
                     (task == nil && !input.isEmpty ? "请检查时间和待办内容" : "不设提醒"))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("取消",action:close).keyboardShortcut(.cancelAction)
                Button("添加") {
                    if let entry = PetTask.quickEntry(input), library.set(entry) { close() }
                }.keyboardShortcut(.defaultAction).disabled(task == nil)
            }
        }.padding(16).frame(width:445).onAppear { focused = true }
    }
}

struct DeferredReminders {
    private var tasks = [PetTask]()
    private var events = [String]()

    mutating func enqueue(_ due: [PetTask], calendar: String? = nil) {
        for task in due {
            tasks.removeAll { $0.id == task.id }
            tasks.append(task)
        }
        if let calendar { events.append(calendar) }
    }

    mutating func take(current: [PetTask]) -> ([PetTask], String)? {
        defer { tasks.removeAll(); events.removeAll() }
        let pending = tasks.compactMap { item in
            current.first { $0.id == item.id && $0.delivered && !$0.done && $0.due == item.due }
        }
        let count = pending.count + events.count
        guard count > 0 else { return nil }
        return (pending, (["刚才有 \(count) 条提醒到达"] + events).joined(separator:" · "))
    }
}

/// Reminders whose bubble closed by itself while nobody touched the Mac. They come back with the user;
/// someone who only sat still for a moment has seen them and is not asked twice.
struct UnseenReminders {
    static let away = 60.0
    private var tasks = [PetTask]()
    private var idle = 0.0

    /// `idle`: seconds since the last input when the bubble of `task` closed.
    mutating func expired(_ task: PetTask, idle: Double) {
        guard idle >= Double(task.reminderDuration) else { return }
        tasks.removeAll { $0.id == task.id }
        tasks.append(task)
        self.idle = max(self.idle,idle)
    }
    /// The reminders to repeat now, empty until there is input again.
    mutating func update(idle: Double) -> [PetTask] {
        guard !tasks.isEmpty else { return [] }
        if idle >= self.idle { self.idle = idle; return [] }
        defer { tasks.removeAll(); self.idle = 0 }
        return self.idle >= Self.away ? tasks : []
    }
}

final class Reminders:NSObject,UNUserNotificationCenterDelegate {
    let library:Library
    var onFire:(([PetTask],String)->Void)?
    private var timer:Timer?, observers:[NSObjectProtocol]=[]
    private var nextHour:Date?
    private var deliveringID:String?
    var shouldPresentBanner: () -> Bool = { false }
    private var notificationsEnabled=false
    private let center=UNUserNotificationCenter.current()
    init(_ library:Library) {
        self.library=library
        super.init()
        center.delegate=self
        library.onSchedule={ [weak self] in self?.schedule() }
        library.onChangeTask={ [weak self] t,deleted in self?.sync(t,deleted:deleted) }
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName:NSWorkspace.didWakeNotification,object:nil,queue:.main){[weak self] _ in self?.wake()})
        observers.append(NotificationCenter.default.addObserver(forName:.NSSystemClockDidChange,object:nil,queue:.main){[weak self] _ in self?.wake()})
        observers.append(NotificationCenter.default.addObserver(forName:.NSSystemTimeZoneDidChange,object:nil,queue:.main){[weak self] _ in self?.realignWallClock()})
        observers.append(NotificationCenter.default.addObserver(forName:NSApplication.didBecomeActiveNotification,object:nil,queue:.main){[weak self] _ in self?.refreshPermission()})
        refreshPermission()
    }
    deinit {timer?.invalidate();for o in observers{NotificationCenter.default.removeObserver(o);NSWorkspace.shared.notificationCenter.removeObserver(o)}}
    func requestNotifications(_ reply:@escaping (String)->Void) {
        center.requestAuthorization(options:[.alert]) {allowed,error in DispatchQueue.main.async {
            self.refreshPermission();reply(error?.localizedDescription ?? (allowed ? "":"请在系统设置的「通知」中允许汐见音羽发送通知。"))
        }}
    }
    private func refreshPermission(){
        center.getNotificationSettings { settings in DispatchQueue.main.async {
            let allowed = [UNAuthorizationStatus.authorized,.provisional].contains(settings.authorizationStatus)
            self.library.notificationStatus = allowed ? "已允许" : (settings.authorizationStatus == .denied ? "已拒绝" : "未授权")
            guard self.notificationsEnabled != allowed else { return }
            self.notificationsEnabled = allowed
            for t in self.library.tasks {self.sync(t,deleted:false)}
        }}
    }
    private func sync(_ t:PetTask,deleted:Bool) {
        let ids=[t.id]+(1...7).map {"\(t.id)-\($0)"}
        // A just-fired request may still be en route to the notification center.
        if deliveringID == t.id && shouldPresentBanner() { return }
        center.removePendingNotificationRequests(withIdentifiers:ids)
        if deleted || t.done || t.delivered {center.removeDeliveredNotifications(withIdentifiers:ids)}
        guard notificationsEnabled,!deleted,t.reminderPending,let due=t.due,due>Date() else{return}
        let content=UNMutableNotificationContent()
        content.title=t.isAlarm ? "汐见音羽 · 定时提醒" : "汐见音羽 · 待办提醒"
        content.body=t.title
        if let plan=t.reminder,plan.repeats {
            for day in plan.weekdays {
                let parts=DateComponents(hour:plan.hour,minute:plan.minute,second:0,weekday:day)
                let trigger=UNCalendarNotificationTrigger(dateMatching:parts,repeats:true)
                add(UNNotificationRequest(identifier:"\(t.id)-\(day)",content:content,trigger:trigger))
            }
        }
        if t.reminder?.repeats != true || t.snoozed == true {
            let trigger=UNTimeIntervalNotificationTrigger(timeInterval:max(1,due.timeIntervalSinceNow),repeats:false)
            add(UNNotificationRequest(identifier:t.id,content:content,trigger:trigger))
        }
    }
    private func add(_ request:UNNotificationRequest) {
        center.add(request){error in
            if let error {DispatchQueue.main.async {self.library.error=error.localizedDescription}}
        }
    }
    func userNotificationCenter(_ center:UNUserNotificationCenter,willPresent notification:UNNotification,withCompletionHandler completionHandler:@escaping (UNNotificationPresentationOptions)->Void){
        DispatchQueue.main.async { completionHandler(self.shouldPresentBanner() ? [.banner] : []) }
    }
    func notifyCalendar(_ message: String) {
        guard notificationsEnabled else { return }
        let content = UNMutableNotificationContent()
        content.title = "汐见音羽 · 日历提醒"
        content.body = message
        add(UNNotificationRequest(identifier:UUID().uuidString,content:content,trigger:nil))
    }
    static func upcomingHour(_ date:Date)->Date? {Calendar.current.nextDate(after:date,matching:DateComponents(minute:0,second:0),matchingPolicy:.nextTime)}
    private func realignWallClock() {
        let now=Date()
        for var task in library.tasks where task.reminderPending {
            guard task.snoozed != true,let previous=task.due,previous>now,let next=task.reminder?.nextDate(after:now),next != previous else {continue}
            task.due=next
            library.set(task)
        }
        wake()
    }
    func wake(){nextHour=nil;fire()}
    func schedule() {
        timer?.invalidate();timer=nil
        let now=Date()
        if !library.hourly {nextHour=nil} else if nextHour==nil {nextHour=Self.upcomingHour(now)}
        let next=(library.tasks.filter(\.reminderPending).compactMap(\.due)+[nextHour].compactMap{$0}).min()
        guard let next else{return}
        let clock=Timer(timeInterval:max(0.1,next.timeIntervalSince(now)),repeats:false){[weak self] _ in self?.fire()}
        RunLoop.main.add(clock,forMode:.common);timer=clock
    }
    func fire(now:Date=Date()) {
        let due=library.tasks.filter{$0.reminderPending && ($0.due.map{$0<=now} ?? false)}.sorted{($0.due ?? now)<($1.due ?? now)}
        let hour=nextHour.map{$0<=now && now.timeIntervalSince($0)<60} ?? false
        if (nextHour ?? .distantFuture)<=now {nextHour=Self.upcomingHour(now)}
        var delivered:[PetTask]=[]
        for var t in due {
            t.delivered=true
            t.snoozed=nil
            if let plan=t.reminder,plan.repeats {t.due=plan.nextDate(after:now)}
            deliveringID=t.id
            if library.set(t){delivered.append(t)}
            deliveringID=nil
        }
        let message=hour && library.hourly ? library.hourlyText.trimmingCharacters(in:.whitespacesAndNewlines) : ""
        if !delivered.isEmpty || !message.isEmpty {onFire?(delivered,message)}
        schedule()
    }
}
