import AppKit
import SwiftUI
import UserNotifications

final class Reminders:NSObject,UNUserNotificationCenterDelegate {
    let library:Library
    var onFire:(([PetTask],String)->Void)?
    private var timer:Timer?, observers:[NSObjectProtocol]=[]
    private var nextHour:Date?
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
        refreshPermission()
    }
    deinit {timer?.invalidate();for o in observers{NotificationCenter.default.removeObserver(o);NSWorkspace.shared.notificationCenter.removeObserver(o)}}
    func requestNotifications(_ reply:@escaping (String)->Void) {
        center.requestAuthorization(options:[.alert]) {allowed,error in DispatchQueue.main.async {
            self.refreshPermission();reply(error?.localizedDescription ?? (allowed ? "系统通知已开启":"请在系统设置的「通知」中允许汐见音羽发送通知。"))
        }}
    }
    private func refreshPermission(){
        center.getNotificationSettings { settings in DispatchQueue.main.async {
            self.notificationsEnabled=[UNAuthorizationStatus.authorized,.provisional].contains(settings.authorizationStatus)
            for t in self.library.tasks {self.sync(t,deleted:false)}
        }}
    }
    private func sync(_ t:PetTask,deleted:Bool) {
        let ids=[t.id]+(1...7).map {"\(t.id)-\($0)"}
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
        } else {
            let trigger=UNTimeIntervalNotificationTrigger(timeInterval:max(1,due.timeIntervalSinceNow),repeats:false)
            add(UNNotificationRequest(identifier:t.id,content:content,trigger:trigger))
        }
    }
    private func add(_ request:UNNotificationRequest) {
        center.add(request){error in
            if let error {DispatchQueue.main.async {self.library.error=error.localizedDescription}}
        }
    }
    func userNotificationCenter(_ center:UNUserNotificationCenter,willPresent notification:UNNotification,withCompletionHandler completionHandler:@escaping (UNNotificationPresentationOptions)->Void){completionHandler([])}
    static func upcomingHour(_ date:Date)->Date? {Calendar.current.nextDate(after:date,matching:DateComponents(minute:0,second:0),matchingPolicy:.nextTime)}
    private func realignWallClock() {
        let now=Date()
        for var task in library.tasks where task.reminderPending {
            guard let previous=task.due,previous>now,let next=task.reminder?.nextDate(after:now),next != previous else {continue}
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
            if let plan=t.reminder,plan.repeats {t.due=plan.nextDate(after:now)}
            if library.set(t){delivered.append(t)}
        }
        let message=hour && library.hourly ? library.hourlyText.trimmingCharacters(in:.whitespacesAndNewlines) : ""
        if !delivered.isEmpty || !message.isEmpty {onFire?(delivered,message)}
        schedule()
    }
}
