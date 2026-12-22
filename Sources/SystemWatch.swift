import AppKit
import Carbon.HIToolbox
import CoreAudio
import CoreMediaIO
import CoreVideo
import Darwin
import EventKit

/// Seconds since the last keyboard, mouse or trackpad input. Needs no permission.
func secondsSinceLastInput() -> Double {
    guard let any = CGEventType(rawValue:~0) else { return 0 }
    return CGEventSource.secondsSinceLastEventType(.combinedSessionState,eventType:any)
}

/// Window geometry from the window server. Bounds are readable without screen-recording access.
enum WindowProbe {
    private static func windows() -> [[String:Any]] {
        (CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],kCGNullWindowID) as? [[String:Any]]) ?? []
    }
    private static func frame(_ info: [String:Any]) -> CGRect? {
        guard let primary = NSScreen.screens.first?.frame else { return nil }
        return frame(info,primaryTop:primary.maxY)
    }
    private static func frame(_ info: [String:Any], primaryTop: CGFloat) -> CGRect? {
        guard let dictionary = info[kCGWindowBounds as String] as? NSDictionary,
              let bounds = CGRect(dictionaryRepresentation:dictionary as CFDictionary) else { return nil }
        return CGRect(x:bounds.minX,y:primaryTop-bounds.maxY,width:bounds.width,height:bounds.height)
    }
    /// Front-most normal windows of the active application, in AppKit screen coordinates.
    static func frontWindow() -> (id: Int, frame: CGRect)? {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        for info in windows() where (info[kCGWindowOwnerPID as String] as? Int32) == app.processIdentifier
            && (info[kCGWindowLayer as String] as? Int) == 0 && (info[kCGWindowAlpha as String] as? Double ?? 1) > 0.1 {
            guard let frame = frame(info), frame.width >= 240, frame.height >= 160,
                  let id = info[kCGWindowNumber as String] as? Int else { continue }
            return (id,frame)
        }
        return nil
    }
    /// The current frame of a window, or nil once it is closed, minimised or on another Space.
    static func frame(of id: Int) -> CGRect? {
        guard let list = CGWindowListCopyWindowInfo(.optionIncludingWindow,CGWindowID(id)) as? [[String:Any]],
              let info = list.first, info[kCGWindowIsOnscreen as String] as? Bool == true else { return nil }
        return frame(info)
    }
    /// True when any application covers the whole of `screen`, menu bar included.
    static func fullScreen(on screen: NSScreen) -> Bool {
        fullScreen(covering:screen.frame,primaryTop:NSScreen.screens.first?.frame.maxY ?? screen.frame.maxY)
    }
    /// Window owners that draw system chrome or screen-recording overlays and should not hide the pet.
    private static let exact: Set<String> = [
        "dock", "window server", "systemuiserver", "control center", "wallpaper",
        "snipgo", "screencaptureui", "screenshot", "cleanshot x", "shottr"
    ]

    static func isIgnoredFullScreenOwner(_ owner: String?) -> Bool {
        guard let owner else { return false }
        let lower = owner.lowercased()
        return exact.contains(lower) || lower.contains("snipgo")
    }
    /// Safe to call off the main thread: takes the screen's frame and the primary screen's top edge rather than screens.
    /// Checks all on-screen normal windows (excluding our own process, system shell chrome, and screen recorders) so any full-screen app triggers hiding.
    static func fullScreen(covering screen: CGRect, primaryTop: CGFloat) -> Bool {
        let selfPID = ProcessInfo.processInfo.processIdentifier
        return windows().contains { info in
            guard let pid = info[kCGWindowOwnerPID as String] as? Int32, pid != selfPID,
                  (info[kCGWindowLayer as String] as? Int) == 0,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0.1 else { return false }
            if isIgnoredFullScreenOwner(info[kCGWindowOwnerName as String] as? String) { return false }
            return frame(info,primaryTop:primaryTop).map { abs($0.width-screen.width) < 1 && abs($0.height-screen.height) < 1
                && $0.intersects(screen) } == true
        }
    }
}

/// Identifies whether a display is an external monitor rather than the Mac's built-in screen.
enum DisplayProbe {
    static func isExternal(_ displayID: CGDirectDisplayID?) -> Bool {
        guard let displayID else { return false }
        return CGDisplayIsBuiltin(displayID) == 0
    }
}

/// A camera or microphone in use anywhere usually means a call or a meeting.
enum CallProbe {
    static func audioProcesses() -> [AudioObjectID]? {
        guard #available(macOS 14.2, *) else { return nil }
        var address = AudioObjectPropertyAddress(mSelector:kAudioHardwarePropertyProcessObjectList,
                                                 mScope:kAudioObjectPropertyScopeGlobal,mElement:kAudioObjectPropertyElementMain)
        var size = UInt32(0)
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject),&address,0,nil,&size) == noErr,
              size > 0 else { return nil }
        var processes = [AudioObjectID](repeating:0,count:Int(size)/MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject),&address,0,nil,&size,&processes) == noErr else { return nil }
        return processes
    }

    static func active(processes: [AudioObjectID]? = audioProcesses()) -> Bool { cameraRunning() || microphoneRunning(processes) }

    private static func microphoneRunning(_ processes: [AudioObjectID]?) -> Bool {
        if #available(macOS 14.2, *), let running = processInputRunning(processes) { return running }
        return inputDeviceRunning()
    }

    /// Screen-recording and audio-capture utilities should not be mistaken for a voice/video call or meeting,
    /// so recording the desktop does not auto-hide the pet or disable dancing/actions.
    private static let ignoredBundleIDs = [
        "local.snipgo.app",
        "com.apple.replayd",
        "com.apple.screencaptureui",
        "com.apple.screencapture",
        "com.apple.quicktimeplayerx",
        "com.obsproject.obs-studio",
        "pl.maketheweb.cleanshotx",
        "cc.maketheweb.cleanshotx",
        "com.timpler.screenstudio",
        "cc.ffitch.shottr",
        "com.wulkano.kap",
        "com.loom.desktop"
    ]

    private static let ignoredProcessNames: Set<String> = [
        "snipgo", "replayd", "screencaptureui", "screencapture"
    ]

    static func isIgnoredAudioInput(bundleID: String?, processName: String?) -> Bool {
        let bid = bundleID?.lowercased() ?? ""
        let name = processName?.lowercased() ?? ""
        if bid.contains("snipgo") || name.contains("snipgo") { return true }
        if !bid.isEmpty, ignoredBundleIDs.contains(where: { bid == $0 || bid.hasPrefix($0 + ".") }) {
            return true
        }
        return !name.isEmpty && ignoredProcessNames.contains(name)
    }

    private static func processName(for pid: pid_t) -> String? {
        if let appName = NSRunningApplication(processIdentifier: pid)?.localizedName, !appName.isEmpty {
            return appName
        }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        let len = proc_name(pid, &buffer, UInt32(buffer.count))
        guard len > 0 else { return nil }
        return String(cString: buffer)
    }

    /// True when any process on the system is actively capturing audio input (the same signal as the
    /// macOS orange microphone indicator), independent of which input device it chose.
    @available(macOS 14.2, *)
    private static func processInputRunning(_ processes: [AudioObjectID]?) -> Bool? {
        guard let processes else { return nil }
        var address = AudioObjectPropertyAddress(mSelector:kAudioProcessPropertyIsRunningInput,
                                                 mScope:kAudioObjectPropertyScopeGlobal,mElement:kAudioObjectPropertyElementMain)
        let selfPID = ProcessInfo.processInfo.processIdentifier
        var pidAddr = AudioObjectPropertyAddress(mSelector:kAudioProcessPropertyPID,
                                                 mScope:kAudioObjectPropertyScopeGlobal,mElement:kAudioObjectPropertyElementMain)
        var bundleAddr = AudioObjectPropertyAddress(mSelector:kAudioProcessPropertyBundleID,
                                                    mScope:kAudioObjectPropertyScopeGlobal,mElement:kAudioObjectPropertyElementMain)
        return processes.contains { process in
            var running = UInt32(0)
            var got = UInt32(MemoryLayout<UInt32>.size)
            guard AudioObjectGetPropertyData(process,&address,0,nil,&got,&running) == noErr, running != 0 else {
                return false
            }
            var pid = pid_t(0)
            var pidSize = UInt32(MemoryLayout<pid_t>.size)
            let hasPID = AudioObjectGetPropertyData(process,&pidAddr,0,nil,&pidSize,&pid) == noErr
            if hasPID, pid == selfPID {
                return false
            }
            var bundleID: String?
            var cfStr: Unmanaged<CFString>?
            var bundleSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            if AudioObjectGetPropertyData(process,&bundleAddr,0,nil,&bundleSize,&cfStr) == noErr,
               let bid = cfStr?.takeRetainedValue() as String?, !bid.isEmpty {
                bundleID = bid
            } else if hasPID {
                bundleID = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
            }
            let procName = hasPID ? processName(for: pid) : nil
            if isIgnoredAudioInput(bundleID: bundleID, processName: procName) {
                return false
            }
            return true
        }
    }

    /// Fallback for macOS 13: checks all dedicated input devices (plus the default input device).
    private static func inputDeviceRunning() -> Bool {
        var defaultDevice = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(mSelector:kAudioHardwarePropertyDefaultInputDevice,
                                                 mScope:kAudioObjectPropertyScopeGlobal,mElement:kAudioObjectPropertyElementMain)
        _ = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject),&address,0,nil,&size,&defaultDevice)

        address.mSelector = kAudioHardwarePropertyDevices
        size = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject),&address,0,nil,&size) == noErr,
              size > 0 else {
            return defaultDevice != 0 && deviceRunning(defaultDevice)
        }
        var devices = [AudioDeviceID](repeating:0,count:Int(size)/MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject),&address,0,nil,&size,&devices) == noErr else {
            return defaultDevice != 0 && deviceRunning(defaultDevice)
        }
        return devices.contains { device in
            guard hasStreams(device,scope:kAudioDevicePropertyScopeInput) else { return false }
            // Combined input+output devices report running during playback; only check non-default
            // devices when they are input-only so music on a USB headset does not look like a call.
            guard device == defaultDevice || !hasStreams(device,scope:kAudioDevicePropertyScopeOutput) else { return false }
            return deviceRunning(device)
        }
    }

    private static func hasStreams(_ device: AudioDeviceID, scope: AudioObjectPropertyScope) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector:kAudioDevicePropertyStreams,
                                                 mScope:scope,mElement:kAudioObjectPropertyElementMain)
        var size = UInt32(0)
        return AudioObjectGetPropertyDataSize(device,&address,0,nil,&size) == noErr && size > 0
    }

    private static func deviceRunning(_ device: AudioDeviceID) -> Bool {
        var running = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        var address = AudioObjectPropertyAddress(mSelector:kAudioDevicePropertyDeviceIsRunningSomewhere,
                                                 mScope:kAudioObjectPropertyScopeGlobal,mElement:kAudioObjectPropertyElementMain)
        return AudioObjectGetPropertyData(device,&address,0,nil,&size,&running) == noErr && running != 0
    }

    static func cameras() -> [CMIOObjectID] {
        var address = CMIOObjectPropertyAddress(mSelector:CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
                                                mScope:CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                                mElement:CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
        var size = UInt32(0)
        guard CMIOObjectGetPropertyDataSize(CMIOObjectID(kCMIOObjectSystemObject),&address,0,nil,&size) == noErr, size > 0 else { return [] }
        var devices = [CMIOObjectID](repeating:0,count:Int(size)/MemoryLayout<CMIOObjectID>.size)
        var used = UInt32(0)
        guard CMIOObjectGetPropertyData(CMIOObjectID(kCMIOObjectSystemObject),&address,0,nil,size,&used,&devices) == noErr else { return [] }
        return devices
    }
    private static func cameraRunning() -> Bool {
        var address = CMIOObjectPropertyAddress(mSelector:CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere),
                                                mScope:CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                                mElement:CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
        return cameras().contains { device in
            var running = UInt32(0)
            var got = UInt32(0)
            return CMIOObjectGetPropertyData(device,&address,0,nil,UInt32(MemoryLayout<UInt32>.size),&got,&running) == noErr && running != 0
        }
    }
}

/// Reports that a camera, microphone or player may have started or stopped, so the probes above only have to
/// run then instead of every second. It never says what changed: the probes stay the one place that decides.
final class DeviceEvents {
    private let queue: DispatchQueue
    private let changed: () -> Void
    // Confined to `queue`. The blocks are stored because removing a listener takes the same block.
    private var processes = Set<AudioObjectID>(), cameras = Set<CMIOObjectID>()
    private var audioListener: AudioObjectPropertyListenerBlock!, listListener: AudioObjectPropertyListenerBlock!
    private var cameraListener: CMIOObjectPropertyListenerBlock!, camerasListener: CMIOObjectPropertyListenerBlock!
    /// Before macOS 14.2 there is no list of audio processes to listen to.
    static var available: Bool { if #available(macOS 14.2, *) { return true } else { return false } }

    /// `changed` is called on `queue`.
    init(queue: DispatchQueue, changed: @escaping () -> Void) {
        self.queue = queue
        self.changed = changed
        guard #available(macOS 14.2, *) else { return }
        audioListener = { [weak self] _,_ in self?.changed() }
        listListener = { [weak self] _,_ in self?.watchProcesses(); self?.changed() }
        cameraListener = { [weak self] _,_ in self?.changed() }
        camerasListener = { [weak self] _,_ in self?.watchCameras(); self?.changed() }
        queue.async { [weak self] in
            guard let self else { return }
            var list = Self.audio(kAudioHardwarePropertyProcessObjectList)
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject),&list,queue,self.listListener)
            var devices = Self.camera(kCMIOHardwarePropertyDevices)
            CMIOObjectAddPropertyListenerBlock(CMIOObjectID(kCMIOObjectSystemObject),&devices,queue,self.camerasListener)
            self.watchProcesses()
            self.watchCameras()
        }
    }
    @available(macOS 14.2, *)
    private static let running = [kAudioProcessPropertyIsRunningInput,kAudioProcessPropertyIsRunningOutput]
    private static func audio(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        .init(mSelector:selector,mScope:kAudioObjectPropertyScopeGlobal,mElement:kAudioObjectPropertyElementMain)
    }
    private static func camera(_ selector: Int) -> CMIOObjectPropertyAddress {
        .init(mSelector:CMIOObjectPropertySelector(selector),mScope:CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
              mElement:CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
    }
    /// Listeners of a process that quit go away with its audio object.
    private func watchProcesses() {
        guard #available(macOS 14.2, *) else { return }
        let now = Set(CallProbe.audioProcesses() ?? [])
        for process in now.subtracting(processes) {
            for selector in Self.running {
                var address = Self.audio(selector)
                AudioObjectAddPropertyListenerBlock(process,&address,queue,audioListener)
            }
        }
        processes = now
    }
    private func watchCameras() {
        let now = Set(CallProbe.cameras())
        for device in now.subtracting(cameras) {
            var address = Self.camera(kCMIODevicePropertyDeviceIsRunningSomewhere)
            CMIOObjectAddPropertyListenerBlock(device,&address,queue,cameraListener)
        }
        cameras = now
    }
}

/// System-wide shortcuts through Carbon, which works without accessibility access.
final class HotKeys {
    struct Binding { let key: Int, modifiers: Int, action: () -> Void }
    private static var actions = [UInt32:() -> Void]()
    private static var handler: EventHandlerRef?
    private var refs = [EventHotKeyRef]()

    /// Another application registered the same keys.
    static let taken = OSStatus(eventHotKeyExistsErr)
    /// Registers each binding exclusively and returns its status: noErr, or eventHotKeyExistsErr when
    /// another application holds the same keys.
    @discardableResult func register(_ list: [Binding]) -> [OSStatus] {
        unregister()
        if Self.handler == nil {
            var type = EventTypeSpec(eventClass:OSType(kEventClassKeyboard),eventKind:UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(),{ _,event,_ in
                var id = EventHotKeyID()
                GetEventParameter(event,EventParamName(kEventParamDirectObject),EventParamType(typeEventHotKeyID),nil,
                                  MemoryLayout<EventHotKeyID>.size,nil,&id)
                if let action = HotKeys.actions[id.id] { DispatchQueue.main.async(execute:action) }
                return noErr
            },1,&type,nil,&Self.handler)
        }
        return list.enumerated().map { index,binding in
            let id = UInt32(index+1)
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(UInt32(binding.key),UInt32(binding.modifiers),
                                             EventHotKeyID(signature:OSType(0x4D53_4B41),id:id),GetApplicationEventTarget(),
                                             OptionBits(kEventHotKeyExclusive),&ref)
            if status == noErr, let ref { refs.append(ref); Self.actions[id] = binding.action }
            return status
        }
    }
    func unregister() {
        refs.forEach { UnregisterEventHotKey($0) }
        refs.removeAll()
        Self.actions.removeAll()
    }
    deinit { unregister() }
}

/// Announces calendar events shortly before they start.
final class CalendarWatch {
    private let store = EKEventStore()
    private var timer: Timer?
    private var announced = [String:Date]()
    /// The calendar database can take a while to answer, so it is read off the main thread, one query at a time.
    private let queue = DispatchQueue(label:"otoha.calendar",qos:.utility)
    private var checking = false
    private struct Upcoming { let key: String, title: String, start: Date, end: Date }
    var lead = 10
    var onEvent: ((String, Int) -> Void)?

    static var authorized: Bool {
        let status = EKEventStore.authorizationStatus(for:.event)
        if #available(macOS 14.0, *) { return status == .fullAccess || status == .authorized }
        return status == .authorized
    }
    func requestAccess(_ reply: @escaping (Bool) -> Void) {
        let done: (Bool, Error?) -> Void = { granted,_ in DispatchQueue.main.async { reply(granted) } }
        if #available(macOS 14.0, *) { store.requestFullAccessToEvents(completion:done) }
        else { store.requestAccess(to:.event,completion:done) }
    }
    func start() {
        guard timer == nil else { return }
        let clock = Timer(timeInterval:30,repeats:true) { [weak self] _ in self?.check() }
        RunLoop.main.add(clock,forMode:.common)
        timer = clock
        check()
    }
    func stop() { timer?.invalidate(); timer = nil }
    private func check() {
        guard Self.authorized, !checking else { return }
        checking = true
        let now = Date(), horizon = now.addingTimeInterval(Double(lead)*60)
        queue.async { [weak self, store] in
            let predicate = store.predicateForEvents(withStart:now,end:horizon.addingTimeInterval(60),calendars:nil)
            let found = store.events(matching:predicate)
                .filter { !$0.isAllDay && $0.startDate > now && $0.startDate <= horizon }
                .map { Upcoming(key:($0.eventIdentifier ?? $0.title ?? "")+"@\($0.startDate.timeIntervalSince1970)",
                                title:$0.title?.isEmpty == false ? $0.title! : "日程",start:$0.startDate,end:$0.endDate ?? $0.startDate) }
            DispatchQueue.main.async {
                guard let self else { return }
                self.checking = false
                // Turned off while the query ran.
                if self.timer != nil { self.announce(found) }
            }
        }
    }
    private func announce(_ found: [Upcoming], now: Date = Date()) {
        announced = announced.filter { $0.value > now }
        for event in found where announced[event.key] == nil {
            announced[event.key] = event.end
            onEvent?(event.title,max(1,Int((event.start.timeIntervalSince(now)/60).rounded())))
        }
    }
}

/// Frame clock on the refresh of one display. A window display link follows the slowest
/// screen when refresh rates differ (a 30 Hz monitor held a 120 Hz built-in panel to 30),
/// so the clock binds to the display that shows the pet and follows it between screens.
/// Below `timerBelow` fps (idle or hidden) a plain timer ticks instead, so the display link
/// does not wake at the full refresh rate only to skip almost every frame.
/// A display link stops calling back while its display sleeps, is mirrored or is being
/// reconfigured, which froze the pet mid-action on some Macs until the link came back.
/// A watchdog notices the silence and ticks from a timer until the link resumes.
final class DisplayClock {
    static let timerBelow: Float = 20
    /// Silence of the display link, in seconds, before the fallback timer takes over.
    static let stallLimit = 0.3
    private var link: CVDisplayLink?
    private let lock = NSLock()
    private var interval = 1.0/30, last = 0.0, pending = false
    private let tick: () -> Void
    private var timer: Timer?
    private var stopped = false
    /// Main thread only.
    private var watchdog: Timer?, fallback: Timer?
    /// Guarded by `lock`: the last callback of the link, due or not, and whether the fallback timer runs.
    private var linkHeard = ProcessInfo.processInfo.systemUptime, fallingBack = false
    /// Called on the main thread when the fallback starts (with the silence in seconds) and when the link resumes (nil).
    var onStall: ((Double?) -> Void)?

    init(display: CGDirectDisplayID?, _ tick: @escaping () -> Void) {
        self.tick = tick
        // A display that went away between reading its id and binding to it fails to bind; follow the active displays instead.
        if let display, CVDisplayLinkCreateWithCGDisplay(display,&link) == kCVReturnSuccess, link != nil {} else {
            link = nil
            CVDisplayLinkCreateWithActiveCGDisplays(&link)
        }
        guard let link else { setRate(30); return }
        CVDisplayLinkSetOutputHandler(link) { [weak self] _,_,_,_,_ in
            guard let self else { return kCVReturnSuccess }
            let now = ProcessInfo.processInfo.systemUptime
            self.lock.lock()
            self.linkHeard = now
            let resumed = self.fallingBack
            self.fallingBack = false
            let due = !self.pending && now-self.last >= self.interval*0.9
            if due { self.pending = true; self.last = now }
            self.lock.unlock()
            if resumed { DispatchQueue.main.async { self.endFallback() } }
            if due {
                DispatchQueue.main.async {
                    tick()
                    self.lock.lock(); self.pending = false; self.lock.unlock()
                }
            }
            return kCVReturnSuccess
        }
        setRate(30)
    }
    private func startWatchdog() {
        let watchdog = Timer(timeInterval:0.25,repeats:true) { [weak self] _ in self?.checkLink() }
        watchdog.tolerance = 0.05
        RunLoop.main.add(watchdog,forMode:.common)
        self.watchdog = watchdog
    }
    /// The link should be ticking but has not been heard from for a while: tick from a timer instead.
    private func checkLink() {
        // Without a link at all, the timer is the clock.
        guard !stopped, timer == nil, fallback == nil, link.map(CVDisplayLinkIsRunning) ?? true else { return }
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        let silence = now-linkHeard, every = interval
        if silence > Self.stallLimit { fallingBack = true }
        lock.unlock()
        guard silence > Self.stallLimit else { return }
        let fallback = Timer(timeInterval:every,repeats:true) { [weak self] _ in
            guard let self else { return }
            self.lock.lock(); self.last = ProcessInfo.processInfo.systemUptime; self.lock.unlock()
            self.tick()
        }
        fallback.tolerance = every*0.1
        RunLoop.main.add(fallback,forMode:.common)
        self.fallback = fallback
        onStall?(silence)
        tick()
    }
    private func endFallback() {
        guard let fallback else { return }
        fallback.invalidate(); self.fallback = nil
        lock.lock(); fallingBack = false; lock.unlock()
        onStall?(nil)
    }
    /// True while the display link drives the clock rather than the low-rate timer.
    var usesDisplayLink: Bool { link.map(CVDisplayLinkIsRunning) ?? false }
    func setDisplay(_ id: CGDirectDisplayID) { if let link { CVDisplayLinkSetCurrentCGDisplay(link,id) } }
    /// Called on the main thread.
    func setRate(_ fps: Float) {
        lock.lock(); interval = 1/Double(max(1,fps)); lock.unlock()
        guard !stopped else { return }
        // A running fallback keeps its old interval; the watchdog restarts it at the new rate if the link is still silent.
        endFallback()
        lock.lock(); linkHeard = ProcessInfo.processInfo.systemUptime; lock.unlock()
        if let link, fps >= Self.timerBelow {
            if !CVDisplayLinkIsRunning(link) { CVDisplayLinkStart(link) }
            if CVDisplayLinkIsRunning(link) {
                timer?.invalidate(); timer = nil
                if watchdog == nil { startWatchdog() }
                return
            }
        }
        watchdog?.invalidate(); watchdog = nil
        if let link, CVDisplayLinkIsRunning(link) { CVDisplayLinkStop(link) }
        startTimer(fps)
    }
    private func startTimer(_ fps: Float) {
        timer?.invalidate()
        let every = 1/Double(max(1,fps))
        let timer = Timer(timeInterval:every,repeats:true) { [weak self] _ in
            guard let self else { return }
            self.lock.lock(); self.last = ProcessInfo.processInfo.systemUptime; self.lock.unlock()
            self.tick()
        }
        timer.tolerance = every*0.1
        RunLoop.main.add(timer,forMode:.common)
        self.timer = timer
    }
    func stop() {
        stopped = true
        timer?.invalidate(); timer = nil
        watchdog?.invalidate(); watchdog = nil
        fallback?.invalidate(); fallback = nil
        if let link { CVDisplayLinkStop(link) }
    }
}
