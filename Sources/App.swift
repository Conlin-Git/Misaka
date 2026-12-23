import AppKit
import SceneKit
import Combine
import OSLog
import SwiftUI
import Sparkle

final class PetPanel:NSPanel {
    override var canBecomeKey:Bool { false }
    override var canBecomeMain:Bool { false }
}

final class App: NSObject, NSWindowDelegate, NSApplicationDelegate, NSMenuDelegate, SPUUpdaterDelegate, SPUStandardUserDriverDelegate,
                 NSMenuItemValidation {
    private var panel:PetPanel!, view:PetView!, item:NSStatusItem!
    private var queuedCommands:[PetCommand]=[]
    private var stopClock: (() -> Void)?
    private var setClockRate: ((Float) -> Void)?
    private var clock: DisplayClock?
    private var clockRate = Float(PetView.motionRate)
    /// Low Power Mode or a hot Mac: motion is held to a lower frame rate.
    private var powerSaving = FrameRatePolicy.systemSaving
    private let hotKeys = HotKeys()
    private let calendarWatch = CalendarWatch()
    private var activity = ActivityMonitor()
    private enum TripKind { case hopUp(window:Int, offset:CGFloat), hopDown }
    private var trip: (path:PetTrip, kind:TripKind)?
    private var perch: (window:Int, offset:CGFloat, until:Double, lostAt:Double?)?
    private var groundOrigin: NSPoint?
    private var userHidden = false, fullScreenDetected = false, inCall = false, quietActive = false, autoHidden = false
    private var frontAppBundleID: String? = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
    private var callQuiet = CallQuietState()
    private var autoPlayBag = ActionShuffleBag()
    private let musicWatcher = NetEaseMusicWatcher()
    private var musicDancing = false
    private var musicSuppressedUntilPause = false
    private var lastMusicPlaying = false
    private var preMusicOutfit: Outfit?
    private var lastAnnouncedTrack = ""
    private var lastMusicStatTick = 0.0
    private var lateNight = LateNightCoach()
    private var poseMode = false
    private var photoWindow: NSWindow?
    private var quickWindow: NSWindow?
    private var focusEnd: Date?
    private var completedTaskIDs = Set<String>()
    private var shownOnDesktop = true
    private var nextProbe = 0.0, nextPerchProbe = 0.0, nextFrontCheck = 0.0
    private var hoverSince: Double?
    private var carried = false
    private var lastMouse = NSPoint.zero
    private var mouseMovedAt = 0.0
    /// When the automatic schedule last restarted; the next automatic action follows after the chosen interval.
    private var autoSince = 0.0
    private var lastAction: PetAction?
    private var resizeAfterDrag = false
    private let defaults=UserDefaults.standard
    private let log=Logger(subsystem:"local.shiomi-otoha",category:"playback")
    private var library:Library!, reminders:Reminders!, studio:Studio?
    private var settings:NSWindow?, bubble:PetPanel?, bubbleTimer:Timer?
    private var bubbleAnchor = BubbleAnchor()
    private var bubbleTail: BubbleTail?
    private var bubbleSize: CGSize?
    private var taskSubscription:AnyCancellable?
    private var hourlyMessage=""
    private let session = DesktopSession()
    private var companion: CompanionSchedule!
    private let speech = PetSpeech()
    private var occasion: CompanionOccasion?
    private var book: DialogueBook!
    private let words = BubbleWords()
    private var clickRhythm = ClickRhythm()
    private var pendingLine: (line:DialogueLine, source:PetSpeech.Source, readyAt:Double)?
    private var speakingMood: FaceMood?
    private var leftDesktop: Date?, awayDuration: Double?
    private var lastChatSetting = true
    private var shownTasks:[PetTask]=[]
    private var reminderEnds:[String:Double]=[:]
    private var updater:SPUStandardUpdaterController?
    /// The version a scheduled check found; the status menu offers it instead of a window popping up.
    private var waitingUpdate:String?
    private var activeProfile:Profile {saveYaw();return library.profile(library.active)}
    /// The camera turn waiting to be saved. Scrolling sends dozens of events a second, and every save
    /// republishes the profiles, which re-renders the open settings window; so the turn is saved once it rests.
    private var pendingYaw:Float?, yawTimer:Timer?
    private func scheduleYawSave(_ yaw:Float) {
        pendingYaw=yaw
        yawTimer?.invalidate()
        let timer=Timer(timeInterval:0.4,repeats:false) { [weak self] _ in self?.saveYaw() }
        RunLoop.main.add(timer,forMode:.common)
        yawTimer=timer
    }
    private func saveYaw() {
        yawTimer?.invalidate();yawTimer=nil
        guard let yaw=pendingYaw else {return}
        pendingYaw=nil
        var p = activeProfile
        if studio?.draft.id == p.id && studio?.draft.yaw == p.yaw {
            studio?.syncDesktopYaw(yaw)
        }
        p.yaw = yaw
        library.save(p)
    }
    func applicationDidFinishLaunching(_ notification:Notification) {
        do {
            guard let resources=Bundle.main.resourceURL else {throw PetError("无法定位桌宠资源")}
            let support=try FileManager.default.url(for:.applicationSupportDirectory,in:.userDomainMask,appropriateFor:nil,create:true)
            library=try Library(directory:Library.supportFolder(in:support))
            if let backup = library.database.backup {
                let alert = NSAlert()
                alert.messageText = "待办数据库损坏，已重建空库"
                alert.informativeText = "原始数据已备份至 " + backup.path
                alert.runModal()
            }
            book = try DialogueBook(resources:resources)
            view=try PetView(character:Character(resources:resources))
            let panel=PetPanel(contentRect:NSRect(x:0,y:0,width:153,height:167),
                styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
            self.panel=panel
            panel.title="汐见音羽";panel.isFloatingPanel=true;panel.level = .floating
            panel.isOpaque=false;panel.backgroundColor = .clear;panel.hasShadow=false
            panel.isReleasedWhenClosed=false;panel.hidesOnDeactivate=false
            panel.collectionBehavior=[.canJoinAllSpaces,.fullScreenAuxiliary,.ignoresCycle]
            panel.contentView=view;view.autoresizingMask=[.width,.height]
            do {try apply(activeProfile)} catch {
                let problem=error.localizedDescription
                try apply(library.profile("original"));library.error="上次的角色载入失败，已恢复汐见音羽。"+problem
            }
            view.onCamera={ [weak self] yaw in
                self?.scheduleYawSave(yaw)
            }
            library.onDesktopSizeChange={ [weak self] in
                self?.resizePet()
                self?.savePosition()
            }
            reminders=Reminders(library)
            reminders.shouldPresentBanner = { [weak self] in self?.suppressReminders == true }
            reminders.onFire={ [weak self] tasks,message in self?.showBubble(tasks,message) }
            placeWindow(restore:true)
            fitPet(keepOrigin:true)
            panel.delegate=self
            NotificationCenter.default.addObserver(self,selector:#selector(screenLayoutChanged(_:)),name:NSApplication.didChangeScreenParametersNotification,object:nil)
            view.onAction = { [weak self] a in self?.play(a,recent:true) }
            view.onTap = { [weak self] part in self?.desktopTap(part) }
            view.onLift = { [weak self] in
                guard let self else { return }
                if self.library.codex.dock == .feet { self.overlayFollower.cancelPending() }
                self.lifted()
            }
            view.onHorizontalDrag = { [weak self] dx in
                guard let self, self.carried, self.view.player.action == .run else { return }
                self.view.dragYaw = dx > 0 ? -1.15 : 1.15
            }
            view.onMoved = { [weak self] shaken in
                guard let self else { return }
                if self.resizeAfterDrag {
                    self.resizeAfterDrag=false
                    self.resizePet()
                }
                self.fitPet(keepOrigin:true)
                // Cross-screen drags may resize the pet on release. Use the final frame.
                if self.library.codex.dock == .feet {
                    self.updateCodexOverlay(at:ProcessInfo.processInfo.systemUptime)
                }
                self.groundOrigin=self.panel.frame.origin
                self.savePosition()
                self.landed(shaken:shaken)
            }
            view.onDropText = { [weak self] text in self?.addDroppedTasks(text) }
            view.onDropOutfitPackage = { [weak self] url in self?.importAndWearOutfitPackage(url) }
            view.horizontalOnly = { [weak self] in self?.library.horizontalRotation ?? true }
            pointerMonitor = NSEvent.addGlobalMonitorForEvents(matching:.mouseMoved) { [weak self] _ in
                guard let self, self.shownOnDesktop, self.panel.frame.insetBy(dx:-8,dy:-8).contains(NSEvent.mouseLocation) else { return }
                self.updatePointer(ProcessInfo.processInfo.systemUptime)
            }
            view.onMenu = { [weak self] e in
                guard let self else{return}
                NSMenu.popUpContextMenu(self.makePetMenu(),with:e,for:self.view)
            }
            item=NSStatusBar.system.statusItem(withLength:NSStatusItem.squareLength)
            guard let glyphURL=Bundle.main.url(forResource:"StatusTemplate",withExtension:"pdf"),
                  let image=NSImage(contentsOf:glyphURL) else {throw PetError("缺少汐见音羽菜单栏图标")}
            image.size=NSSize(width:18,height:18)
            image.isTemplate=true
            image.accessibilityDescription="汐见音羽"
            item.button?.image=image;item.button?.toolTip="汐见音羽";item.menu=makeStatusMenu()
            library.tools.start()
            panel.orderFrontRegardless()
            autoSince=ProcessInfo.processInfo.systemUptime
            let clock=DisplayClock(display:petDisplay) { [weak self] in self?.displayFrame() }
            clock.onStall={ [weak self] silence in
                if let silence { self?.log.notice("Display link silent for \(silence, format:.fixed(precision:2), privacy:.public) s, ticking from a timer") }
                else { self?.log.notice("Display link resumed") }
            }
            self.clock=clock
            stopClock={clock.stop()}
            setClockRate={ fps in clock.setRate(fps) }
            setClockRate?(Float(PetView.motionRate))
            for name in [Notification.Name.NSProcessInfoPowerStateDidChange,ProcessInfo.thermalStateDidChangeNotification] {
                NotificationCenter.default.addObserver(self,selector:#selector(powerStateChanged(_:)),name:name,object:nil)
            }
            completedTaskIDs = Set(library.tasks.filter(\.done).map(\.id))
            taskSubscription=library.$tasks.sink { [weak self] tasks in
                guard let self else {return}
                for t in tasks where t.done && !self.completedTaskIDs.contains(t.id) {
                    self.completedTaskIDs.insert(t.id)
                    self.library.recordTaskCompletedMilestone()
                }
                guard !self.shownTasks.isEmpty else {return}
                self.updateReminders(self.shownTasks.compactMap { shown in
                    tasks.first { $0.id==shown.id && !$0.done && $0.delivered && $0.due==shown.due }
                })
            }
            let boot = DesktopSession.bootID
            companion = CompanionSchedule(now:ProcessInfo.processInfo.systemUptime, available:session.available,
                                          firstBoot:boot != nil && defaults.string(forKey:"welcomedBoot") != boot)
            lastChatSetting = library.chatter
            library.onCompanionChange = { [weak self] in self?.companionSettingsChanged() }
            speech.progressed = { [weak self] source,text in self?.words.update(source,text:text) }
            speech.completed = { [weak self] source in
                guard let self else { return }
                switch source {
                case .task(let id): self.words.tasks.removeValue(forKey:id)
                case .hourly: break
                default: self.armBubbleTimer(seconds:2)
                }
            }
            session.changed = { [weak self] _,greet in self?.refreshVisibility(greet:greet) }
            shownOnDesktop = session.available
            library.life.preview = { [weak self] task in self?.previewRoutine(task) }
            library.codex.onEvent = { [weak self] card,preview in
                self?.reactToCodex(card,preview:preview)
            }
            library.codex.onDisconnect = { [weak self] in
                guard let self else { return }
                self.overlayFollower.cancelPending()
                if self.codexBubble != nil { self.clearTransient() }
            }
            library.codex.refresh()
            groundOrigin = panel.frame.origin
            activity.reset(now:ProcessInfo.processInfo.systemUptime)
            library.onActivityChange = { [weak self] in self?.activity.reset(now:ProcessInfo.processInfo.systemUptime) }
            library.onHotKeysChange = { [weak self] in self?.applyHotKeys() }
            library.tools.onRecording = { [weak self] in self?.applyHotKeys() }
            library.onCalendarChange = { [weak self] in self?.applyCalendar() }
            library.onDistractionChange = { [weak self] in self?.probeSoon(); self?.refreshDistractionState() }
            library.onMusicDanceChange = { [weak self] in self?.musicSettingsChanged() }
            library.onAtmosphereChange = { [weak self] in self?.applyAtmosphere() }
            library.onMilestoneUnlocked = { [weak self] m in
                guard let self, !self.poseMode, !self.quietActive else { return }
                let text = "🎉 解锁「\(m.title)」· \(m.rewardTitle)" + (m.bonusLine.map { "\n" + $0 } ?? "")
                self.announce(text, action: PetAction(rawValue: "Cheering") ?? .jump, seconds: 8)
                self.studio?.reloadWardrobe()
            }
            applyAtmosphere()
            view.player.danceStyleFilter = library.danceStyleFilter
            NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(frontAppChanged(_:)),name:NSWorkspace.didActivateApplicationNotification,object:nil)
            NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(spaceChanged(_:)),name:NSWorkspace.activeSpaceDidChangeNotification,object:nil)
            calendarWatch.onEvent = { [weak self] title,minutes in
                guard let self else { return }
                if self.suppressReminders {
                    self.deferredReminders.enqueue([],calendar:title)
                    self.reminders.notifyCalendar("「\(title)」\(minutes) 分钟后开始")
                    return
                }
                self.yieldToNotice()
                self.announce(DialogueText.reminderPrefix+"「\(title)」\(minutes) 分钟后开始",
                              action:self.library.defaultReminderAction,seconds:15)
            }
            applyHotKeys()
            applyCalendar()
            refreshDistractionState()
            musicSettingsChanged()
            reminders.wake()
            // Created at launch so Sparkle's scheduled checks run; without a feed there is nothing to check.
            if configuredFeed != nil {makeUpdater()}
            let queued=queuedCommands;queuedCommands=[]
            queued.forEach(handle)
        } catch {
            let alert=NSAlert();alert.messageText="桌宠未能启动";alert.informativeText=error.localizedDescription
            alert.runModal();NSApp.terminate(nil)
        }
    }
    func application(_ application:NSApplication,open urls:[URL]) {
        for url in urls {
            if url.isFileURL && url.pathExtension.lowercased() == "otoha-outfit" {
                importAndWearOutfitPackage(url)
            } else if let cmd = PetCommand.parse(url) {
                perform(cmd)
            }
        }
    }
    /// `otoha://` links; commands that arrive during launch wait for the pet.
    func perform(_ command:PetCommand) {
        if view == nil {queuedCommands.append(command)} else {handle(command)}
    }
    private func handle(_ command:PetCommand) {
        switch command {
        case .codex(let command): library.codex.perform(command)
        case .hide: if !userHidden { toggleHidden() }
        case .show: if userHidden { toggleHidden() }
        case .togglePose: togglePoseMode()
        case .nextDance: nextDance()
        case .addTask(let title): library.set(PetTask(title:title,due:nil))
        case .outfit(let name):
            if let preset = library.outfitPresets(for:activeProfile.id).first(where:{ $0.name == name }) {
                applyOutfit(preset)
            }
        case .action(let action): pin(action)
        case .auto: resumeAutomatic()
        case .say(let text,let action): announce(text,action:action,seconds:min(20,max(5,Double(text.count)*0.35+3)))
        }
    }
    func applicationShouldHandleReopen(_ sender:NSApplication,hasVisibleWindows flag:Bool)->Bool {
        // Bring a hidden pet back through the usual path, so drawing and clicks resume with the window.
        if userHidden { toggleHidden() } else if shownOnDesktop { panel?.orderFrontRegardless() }
        openStudio();return true
    }
    @objc private func displayFrame() {
        let now=ProcessInfo.processInfo.systemUptime
        let previous=view.player.action
        let wasDancing=view.player.isDancing
        if let active = codexBubble, !library.codex.activities.contains(where:{
            $0.id == active.id && $0.turn == active.turn && $0.event == active.event
        }) { clearTransient() }
        expireReminders(at:now)
        if companion != nil {
            checkCompanion(at:now)
            speech.tick(at:now)
            view.mouthOpening = speech.opening
            view.conversationMood = speakingMood
        }
        probeSurroundings(now)
        advanceTrip(now)
        if let gesture = deferredGesture, trip == nil, perch == nil {
            deferredGesture = nil
            if now <= gesture.expires, shownOnDesktop, !quiet, !poseMode, !carried, !view.isTracking,
               !view.player.repeating, !view.player.isDancing, !hourlyMessage.isEmpty || !shownTasks.isEmpty {
                play(gesture.action)
            }
        }
        view.musicEffectsEnabled = library.musicEffects
        if musicDancing {
            let music = musicWatcher.state
            let useRhythm = library.musicBeatSync && music.rhythmActive
            view.player.musicState = useRhythm ? music : MusicState(isPlaying: music.isPlaying, rhythmActive: false)
            view.player.danceTempoScale = useRhythm ? music.tempoScale : 1.0
            view.player.danceBeatPulse = useRhythm ? music.beatPulse : 0.0
        } else if view.player.musicState.isPlaying || view.player.musicState.rhythmActive {
            view.player.musicState = MusicState()
        }
        // Nothing on screen to draw: keep the schedule running, skip the rig and the renderer.
        let petVisible = shownOnDesktop && panel.occlusionState.contains(.visible)
        if petVisible { view.tick(now); updatePointer(now) }
        if wasDancing && !view.player.isDancing {
            if musicDancing {
                musicDancing = false
                endMusicOutfitAndHeadphones()
            }
            autoSince=now
        }
        let previewing = settings?.occlusionState.contains(.visible) == true && studio?.tab == 0 && studio?.presentedPreview != nil
        if previewing { studio?.tickPreview(now) }
        if bubbleSize != nil {placeBubble()}
        updateCodexOverlay(at:now)
        adaptFrameRate(now:now,petVisible:petVisible,previewing:previewing)
        if previous != view.player.action {
            updateToolTip()
        }
        if focusEnd == nil, shownOnDesktop, !quietActive, !poseMode, !musicDancing, currentRoutine == nil, library.life.simulation == nil,
           shownTasks.isEmpty, hourlyMessage.isEmpty, now >= settleUntil, now >= autoSince+Double(library.autoPlaySeconds),
           view.player.action == nil, view.animated, trip == nil, !view.isTracking {
            autoSince=now
            if let task = library.codex.activities.first(where:{ $0.event.needsAttention })
                ?? library.codex.activities.first(where:{ !$0.event.finished }), shownTasks.isEmpty,
               shownOnDesktop, occasion == nil, perch == nil {
                play(task.event == .start ? CodexEvent.working.action : task.event.action)
            } else if !wander(now) {
                let all = PetAction.allCases.filter { $0.rawValue != "Breathing_Idle" }
                let pool = all.isEmpty ? PetAction.allCases : all
                if let action = autoPlayBag.next(from: pool) { play(action) }
            }
        }

    }
    private func updateToolTip() {
        item?.button?.alphaValue = (!shownOnDesktop || quietActive || poseMode) ? 0.52 : 1
        if quietActive {
            item?.button?.toolTip = inCall ? "汐见音羽 · 通话勿扰" : "汐见音羽 · 勿扰安静"
        } else if musicDancing, let action = view.player.action {
            item?.button?.toolTip = "汐见音羽 · 音乐伴舞 · " + action.title
        } else {
            item?.button?.toolTip = view.player.action.map { "汐见音羽 · "+$0.title } ?? "汐见音羽"
        }
    }
    /// The top rate while the body moves (at most 30 fps in Low Power Mode or when the Mac runs hot),
    /// 30 fps while only the gaze follows the pointer, 15 fps for the idle breath and a still bubble,
    /// 5 fps when nothing is visible.
    private func adaptFrameRate(now:Double,petVisible:Bool,previewing:Bool) {
        let mouse=NSEvent.mouseLocation
        if mouse != lastMouse { lastMouse=mouse; mouseMovedAt=now }
        let previewMoving = previewing && studio?.previewPaused == false &&
            (studio?.presentedPreview?.player.action != nil || studio?.presentedPreview?.isTracking == true)
        let moving = previewMoving || (petVisible && (view.player.action != nil || view.isTracking || speech.speaking || pendingLine != nil
            || trip != nil || perch != nil || (view.lifeScene.wind.strong && !quietActive && !poseMode)))
        let rate = library.frameRate.rate(visible:petVisible || previewing,moving:moving,following:!quietActive && now-mouseMovedAt < 0.6,
                                          saving:powerSaving,away:!session.available)
        guard rate != clockRate else { return }
        clockRate=rate
        setClockRate?(rate)
    }
    /// Posted on any thread; the next frame picks up the new rate.
    @objc private func powerStateChanged(_ notification:Notification) {
        DispatchQueue.main.async { [weak self] in self?.powerSaving = FrameRatePolicy.systemSaving }
    }
    /// `recent`: chosen from a menu or by a click, so it joins the recent list of the action library.
    private func play(_ action:PetAction, repeating:Bool=false, recent:Bool=false) {
        guard !quietActive, view.animated, repeating || (!view.player.repeating && !view.player.isDancing) else{return}
        if !repeating, trip != nil && (!hourlyMessage.isEmpty || !shownTasks.isEmpty) {
            deferredGesture = (action, ProcessInfo.processInfo.systemUptime + 2)
            return
        }
        if recent {library.noteRecent(action.rawValue)}
        if occasion == .click { clearTransient() }
        let now=ProcessInfo.processInfo.systemUptime
        autoSince=now;lastAction=action
        view.play(action,at:now,repeating:repeating)
        log.notice("Playing \(action.rawValue, privacy: .public)")
        updateToolTip()
    }
    private func addMenuItem(_ title:String,action:Selector,to menu:NSMenu) {
        menu.addItem(withTitle:title,action:action,keyEquivalent:"").target=self
    }
    private func addDanceMenuItem(to menu:NSMenu) {
        guard !PetAction.danceShow.isEmpty else {return}
        addMenuItem("随机跳舞",action:#selector(toggleDancing),to:menu)
        let next = menu.addItem(withTitle:"下一支舞",action:#selector(nextDance),keyEquivalent:"")
        next.target=self; next.tag=84
        let styleMenu = NSMenu(title:"舞风锁定"); styleMenu.delegate=self
        for style in DanceStyleFilter.allCases {
            let row = styleMenu.addItem(withTitle:style.title,action:#selector(chooseDanceStyle(_:)),keyEquivalent:"")
            row.target=self; row.representedObject="style:"+style.rawValue
            row.state = library.danceStyleFilter == style ? .on : .off
        }
        menu.addItem(withTitle:"舞风锁定",action:nil,keyEquivalent:"").submenu = styleMenu
    }
    private func addOutfitPresetMenu(to menu: NSMenu) {
        let sub = NSMenu(title:"一键换装"); sub.delegate = self
        menu.addItem(withTitle:"一键换装",action:nil,keyEquivalent:"").submenu = sub
    }
    private func makePetMenu()->NSMenu {
        let menu=NSMenu()
        menu.delegate=self
        addPlaybackItems(to:menu)
        addOutfitPresetMenu(to:menu)
        addCodexMenu(to:menu)
        addToolsMenu(to:menu)
        menu.addItem(.separator())
        let poseItem = menu.addItem(withTitle:"摆拍 / 录屏模式",action:#selector(togglePoseMode),keyEquivalent:"")
        poseItem.target=self; poseItem.tag=85; poseItem.state = poseMode ? .on : .off
        addMenuItem("4K 明信片工坊…",action:#selector(openPhotoStudio),to:menu)
        menu.addItem(.separator())
        addMenuItem("恢复正面视角",action:#selector(resetCamera),to:menu)
        addMenuItem("隐藏桌宠",action:#selector(toggleHidden),to:menu)
        addMenuItem("设置…",action:#selector(openStudio),to:menu)
        return menu
    }
    private func addPlaybackItems(to menu:NSMenu) {
        let auto=menu.addItem(withTitle:"自动播放",action:#selector(resumeAutomatic),keyEquivalent:"")
        auto.target=self;auto.tag=78
        addDanceMenuItem(to:menu)
        // The rotation can hold thirty actions; keep them in one submenu.
        let pinned=NSMenu(title:"固定播放");pinned.delegate=self
        var seen=Set<PetAction>()
        for a in view.slots where seen.insert(a).inserted {
            let row=pinned.addItem(withTitle:a.title,action:#selector(choose(_:)),keyEquivalent:"")
            row.target=self;row.representedObject=a.rawValue
        }
        if pinned.items.isEmpty {pinned.addItem(withTitle:"桌面轮播为空",action:nil,keyEquivalent:"").isEnabled=false}
        menu.addItem(withTitle:"固定播放",action:nil,keyEquivalent:"").submenu=pinned
    }
    private func makeStatusMenu()->NSMenu {
        let menu=NSMenu();menu.delegate=self
        let title=menu.addItem(withTitle:"汐见音羽",action:nil,keyEquivalent:"");title.tag=77
        let update=menu.addItem(withTitle:"",action:#selector(showWaitingUpdate),keyEquivalent:"")
        update.target=self;update.tag=83;update.isHidden=true
        menu.addItem(.separator())
        addPlaybackItems(to:menu)
        addOutfitPresetMenu(to:menu)
        addCodexMenu(to:menu)
        addToolsMenu(to:menu)
        menu.addItem(.separator())
        let poseItem = menu.addItem(withTitle:"摆拍 / 录屏模式",action:#selector(togglePoseMode),keyEquivalent:"")
        poseItem.target=self; poseItem.tag=85
        addMenuItem("4K 明信片工坊…",action:#selector(openPhotoStudio),to:menu)
        menu.addItem(.separator())
        addMenuItem("恢复正面视角",action:#selector(resetCamera),to:menu)
        let quick = menu.addItem(withTitle:"快速记待办…",action:#selector(quickTask),keyEquivalent:"")
        quick.target = self; quick.tag = 87
        let focus = menu.addItem(withTitle:"开始专注 25 分钟",action:#selector(toggleFocus),keyEquivalent:"")
        focus.target = self; focus.tag = 88
        let temporary = menu.addItem(withTitle:"临时勿扰 1 小时",action:#selector(toggleQuietHour),keyEquivalent:"")
        temporary.target = self
        temporary.tag = 86
        let settings=menu.addItem(withTitle:"设置…",action:#selector(openStudio),keyEquivalent:",");settings.target=self
        let hide=menu.addItem(withTitle:"隐藏桌宠",action:#selector(toggleHidden),keyEquivalent:"")
        hide.target=self;hide.tag=81
        let home=menu.addItem(withTitle:"移回屏幕右下角",action:#selector(moveHome),keyEquivalent:"")
        home.target=self;home.tag=82
        showShortcuts(in:menu)
        menu.addItem(.separator())
        let quit=menu.addItem(withTitle:"退出汐见音羽",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q");quit.target=NSApp
        return menu
    }
    func menuNeedsUpdate(_ menu:NSMenu) {
        if menu.title == "音羽工具" { populateTools(menu); return }
        if menu.title == "Codex 智能伙伴" { populateCodexMenu(menu); return }
        let active=view?.player.action
        let mode = poseMode ? "摆拍模式" : (musicDancing ? "音乐伴舞" : (view.player.isDancing ? "随机跳舞" : (view.player.repeating ? "固定播放" : "正在播放")))
        menu.item(withTag:78)?.state=(!poseMode && !view.player.repeating && !view.player.isDancing) ? .on:.off
        let quietTitle = quietUntil != nil ? "临时勿扰" : (inCall ? "通话中 · 保持待机" : "勿扰应用 · 保持安静")
        menu.item(withTag:88)?.title = focusEnd == nil ? "开始专注 25 分钟" : "提前结束专注"
        menu.item(withTag:86)?.state = quietUntil == nil ? .off : .on
        menu.item(withTag:86)?.title = quietUntil == nil ? "临时勿扰 1 小时" : "结束临时勿扰"
        menu.item(withTag:77)?.title=quietActive ? quietTitle : (active.map{mode+" · "+$0.title} ?? (activeProfile.name+" · 待机"))
        menu.item(withTag:81)?.title=userHidden ? "显示桌宠" : "隐藏桌宠"
        menu.item(withTag:85)?.state=poseMode ? .on : .off
        showShortcuts(in:menu)
        if let row=menu.item(withTag:83) {
            row.isHidden=waitingUpdate==nil
            row.title="有新版本 \(waitingUpdate ?? "")…"
        }
        // Refresh dynamic preset submenu items if this menu is the preset submenu.
        if menu.title == "一键换装" {
            menu.removeAllItems()
            let presets = library.outfitPresets(for:activeProfile.id)
            if presets.isEmpty { menu.addItem(withTitle:"暂无套装",action:nil,keyEquivalent:"") }
            for p in presets {
                let row = menu.addItem(withTitle:p.name,action:#selector(applyOutfitPresetMenu(_:)),keyEquivalent:"")
                row.target = self
                row.representedObject = "preset:" + p.id
                row.state = (activeProfile.outfit == p.outfit) ? .on : .off
            }
            return
        }
        for row in menu.items where row.representedObject != nil {
            if let raw = row.representedObject as? String, raw.hasPrefix("style:") {
                let id = String(raw.dropFirst("style:".count))
                row.state = (library.danceStyleFilter.rawValue == id) ? .on : .off
                row.isEnabled = true
            } else if let raw = row.representedObject as? String, raw.hasPrefix("preset:") {
                row.isEnabled = true
            } else {
                row.isEnabled=view.animated && !quietActive
                row.state=(view.player.repeating && active?.rawValue == row.representedObject as? String) ? .on:.off
            }
        }
    }
    @objc private func choose(_ sender:NSMenuItem) {
        if let raw=sender.representedObject as? String,let a=PetAction(rawValue:raw){pin(a,recent:true)}
    }
    private func pin(_ action:PetAction, recent:Bool=false) {
        guard !quietActive, view.animated else{return}
        endRoutine(resume:false)
        if musicDancing { musicDancing = false; musicSuppressedUntilPause = true; endMusicOutfitAndHeadphones() }
        play(action,repeating:true,recent:recent)
        savePin(action.rawValue)
    }
    private func savePin(_ key:String?) {
        var profile = activeProfile
        if studio?.draft.id == profile.id && studio?.draft.pinnedAction == profile.pinnedAction {
            studio?.draft.pinnedAction = key
        }
        profile.pinnedAction = key
        library.save(profile)
    }
    @objc private func resumeAutomatic(){
        endRoutine(resume:false)
        if occasion == .click { clearTransient() }
        if musicDancing { musicDancing = false; musicSuppressedUntilPause = true; endMusicOutfitAndHeadphones() }
        savePin(nil)
        let now=ProcessInfo.processInfo.systemUptime
        view.player.returnToIdle(at:now);autoSince=now
        updateToolTip()
    }
    @objc private func toggleDancing() {
        guard focusEnd == nil, !quietActive, view.animated else {return}
        endRoutine(resume:false)
        if poseMode { setPoseMode(false) }
        if view.player.isDancing {
            resumeAutomatic()
            return
        }
        if occasion == .click {clearTransient()}
        musicDancing = false
        view.player.danceStyleFilter = library.danceStyleFilter
        view.startDancing(at:ProcessInfo.processInfo.systemUptime)
        if view.player.isDancing {
            if activeProfile.pinnedAction != nil {savePin(nil)}
            updateToolTip()
        }
    }
    @objc private func nextDance() {
        guard focusEnd == nil, !quietActive, view.animated else { return }
        if poseMode { setPoseMode(false) }
        if occasion == .click { clearTransient() }
        view.player.danceStyleFilter = library.danceStyleFilter
        view.player.nextDance(at: ProcessInfo.processInfo.systemUptime)
        if view.player.isDancing {
            if activeProfile.pinnedAction != nil { savePin(nil) }
            updateToolTip()
        }
    }
    @objc private func chooseDanceStyle(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, raw.hasPrefix("style:"),
              let style = DanceStyleFilter(rawValue: String(raw.dropFirst("style:".count))) else { return }
        library.danceStyleFilter = style
        view.player.danceStyleFilter = style
        if view.player.isDancing {
            view.player.nextDance(at: ProcessInfo.processInfo.systemUptime)
        }
    }
    @objc private func applyOutfitPresetMenu(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, raw.hasPrefix("preset:") else { return }
        let id = String(raw.dropFirst("preset:".count))
        guard let preset = library.outfitPresets(for: activeProfile.id).first(where: { $0.id == id }) else { return }
        applyOutfit(preset)
    }
    private func applyOutfit(_ preset: OutfitPreset) {
        var p = activeProfile
        let syncDraft = studio?.draft.id == p.id && studio?.draft.outfit == p.outfit
        manualOutfitNight = Routine.nightStart(routineDate)
        p.outfit = preset.outfit
        library.save(p)
        preMusicOutfit = nil
        view.dress(p.outfit, items: library.wardrobe(p.id))
        if syncDraft { studio?.applyPreset(preset) }
    }
    @objc private func togglePoseMode() {
        setPoseMode(!poseMode)
    }
    private func setPoseMode(_ on: Bool) {
        guard on != poseMode else { return }
        if on { endRoutine(resume:false) }
        poseMode = on
        view.poseMode = on
        updateNightwear()
        if on {
            deferredReminders.enqueue(shownTasks)
            closeBubble()
            view.mouthOpening = 0
            view.conversationMood = nil
            endMusicOutfitAndHeadphones()
            musicDancing = false
        } else {
            view.poseFrozen = false
            view.overrideMood = nil
            applyAtmosphere()
            let now = ProcessInfo.processInfo.systemUptime
            view.player.returnToIdle(at: now)
            autoSince = now
            resumeReminders()
        }
        updateToolTip()
    }
    private var photoStageView: PetView?
    @objc private func openPhotoStudio() {
        if let w = photoWindow {
            w.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let p = activeProfile
        let originals = OriginalMaps()
        let stage = PetView(character: Character(sharing:view.player.character,originals:originals),originals:originals)
        stage.preview = true
        photoStageView = stage
        let model = p.id == "original" ? nil : (try? ImportedModel(directory: library.folder(p.id)))
        stage.show(model, profile: p)
        stage.dress(p.outfit, items: library.wardrobe(p.id))

        let host = NSHostingController(rootView: PostcardStudioView(
            library: library,
            stageView: stage,
            isPoseMode: { [weak self] in self?.poseMode ?? false },
            onTogglePoseMode: { [weak self] on in self?.setPoseMode(on) },
            onExported: { url in
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        ))
        let w = NSWindow(contentViewController: host)
        w.title = "4K 明信片与摆拍工坊"
        w.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        w.setContentSize(NSSize(width: 900, height: 610))
        w.center()
        w.isReleasedWhenClosed = false
        w.delegate = self
        photoWindow = w
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
    private func applyAtmosphere() {
        view.lightingMode = library.lightingMode
        view.footShadowEnabled = library.footShadow
        view.refreshLighting(force: true)
    }
    private func importAndWearOutfitPackage(_ url: URL) {
        do {
            let pid = activeProfile.id
            let item = try library.importOutfitPackage(from: url, profile: pid)
            var p = activeProfile
            var outfit = p.outfit ?? Outfit()
            if item.isAccessory {
                if !outfit.accessories.contains(item.id) { outfit.accessories.append(item.id) }
            } else {
                outfit.worn[item.spec.slot.rawValue] = item.id
            }
            if studio?.draft.id == pid && studio?.draft.outfit == p.outfit { studio?.draft.outfit = outfit }
            p.outfit = outfit
            preMusicOutfit = nil
            manualOutfitNight = Routine.nightStart(routineDate)
            library.save(p)
            view.dress(p.outfit, items: library.wardrobe(pid))
            studio?.reloadWardrobe()
            if !poseMode && !quietActive {
                announce("已穿上「\(item.spec.name)」！", action: PetAction(rawValue: "Happy_Idle") ?? .jump, seconds: 5)
            }
        } catch {
            library.error = error.localizedDescription
            if !poseMode && !quietActive {
                announce("导入服饰包失败：\(error.localizedDescription)", action: nil, seconds: 6)
            }
        }
    }
    func validateMenuItem(_ item:NSMenuItem)->Bool {
        if item.action == #selector(toggleDancing) {
            item.title=view.player.isDancing ? "停止跳舞" : "随机跳舞"
            return view.animated && !quietActive && focusEnd == nil
        }
        if item.action == #selector(nextDance) { return view.animated && !quietActive && focusEnd == nil }
        if item.action == #selector(choose(_:)) {return view.animated && !quietActive}
        return true
    }
    private func apply(_ p:Profile)throws {
        let model=p.id=="original" ? nil:try ImportedModel(directory:library.folder(p.id))
        apply(p,model:model)
    }
    private func apply(_ p:Profile,model:ImportedModel?) {
        if occasion == .click { clearTransient() }
        if item != nil && p.outfit != activeProfile.outfit { manualOutfitNight = Routine.nightStart(routineDate) }
        musicDancing = false
        view.temporaryHeadphones = false
        preMusicOutfit = nil
        endRoutine(resume:false)
        view.show(model,profile:p);view.dress(p.outfit,items:library.wardrobe(p.id))
        library.save(p);library.select(p.id)
        if !quietActive, let key=p.pinnedAction,let action=PetAction(rawValue:key),view.animated {
            play(action,repeating:true)
        } else {
            let now=ProcessInfo.processInfo.systemUptime
            view.player.returnToIdle(at:now);autoSince=now
        }
        if item != nil {resizePet();item.menu=makeStatusMenu()}
    }
    private func openSettings(_ tab:Int) {
        let clickScreen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }
            ?? petScreen ?? NSScreen.main ?? NSScreen.screens.first
        if studio==nil || settings==nil {
            let editor=Studio(library:library,character:view.player.character,tab:tab)
            editor.onApply={ [weak self] p,_ in
                // Imported SceneKit nodes can have only one parent. Keep the preview independent.
                do { try self?.apply(p) } catch { self?.library.error = error.localizedDescription }
            }
            editor.onActiveProfileRemoved={ [weak self] p in self?.apply(p,model:nil) }
            let content=SettingsView(studio:editor,library:library,notify:{[weak self] in
                self?.reminders.requestNotifications{[weak self] message in if !message.isEmpty { self?.library.error=message }}
            },update:{[weak self] in self?.checkUpdates()},automaticUpdates:Binding(
                get:{[weak self] in self?.updater?.updater.automaticallyChecksForUpdates ?? false},
                set:{[weak self] value in self?.updater?.updater.automaticallyChecksForUpdates = value}))
            let w=NSWindow(contentRect:NSRect(x:0,y:0,width:820,height:580),styleMask:[.titled,.closable,.resizable,.miniaturizable],backing:.buffered,defer:false)
            w.title="汐见音羽";w.isReleasedWhenClosed=false;w.contentView=NSHostingView(rootView:content)
            w.setFrameAutosaveName("OtohaSettingsWindow")
            studio=editor;settings=w;w.delegate=self
        }
        if let w=settings, let screen=clickScreen, (w.screen != screen || (!w.isVisible && defaults.string(forKey:"NSWindow Frame OtohaSettingsWindow") == nil)) {
            let visible = screen.visibleFrame
            let size = w.frame.size
            let origin = NSPoint(
                x: max(visible.minX, min(visible.maxX - size.width, (visible.midX - size.width / 2).rounded())),
                y: max(visible.minY, min(visible.maxY - size.height, (visible.midY - size.height / 2).rounded()))
            )
            w.setFrameOrigin(origin)
        }
        studio?.tab=tab
        NSApp.activate(ignoringOtherApps:true);settings?.makeKeyAndOrderFront(nil)
    }
    func applicationShouldTerminate(_ sender:NSApplication) -> NSApplication.TerminateReply {
        if let settings, !windowShouldClose(settings) { return .terminateCancel }
        return .terminateNow
    }
    func windowShouldClose(_ sender:NSWindow) -> Bool {
        guard sender === settings, let studio, studio.hasUnsavedChanges else { return true }
        let alert = NSAlert()
        alert.messageText = "要将更改应用到桌面吗？"
        alert.informativeText = "当前角色的穿搭、视角或轮播设置尚未应用。"
        alert.addButton(withTitle:"应用并关闭").isEnabled = !studio.loading
        alert.addButton(withTitle:"放弃更改")
        alert.addButton(withTitle:"取消").keyEquivalent = "\u{1b}"
        switch alert.runModal() {
        case .alertFirstButtonReturn: studio.apply(); return !studio.hasUnsavedChanges
        case .alertSecondButtonReturn: return true
        default: return false
        }
    }
    func windowWillClose(_ notification:Notification) {
        guard let window=notification.object as? NSWindow else {return}
        if window === quickWindow { quickWindow = nil; return }
        if window === photoWindow {
            photoStageView?.onDressed = nil
            window.contentViewController = nil
            photoStageView = nil
            photoWindow = nil
            return
        }
        guard window === settings else {return}
        settings=nil;studio=nil;window.contentView=nil
    }
    @objc private func openStudio(){openSettings(0)}
    @objc private func showAbout(){openSettings(3)}
    func feedURLString(for updater:SPUUpdater)->String? {configuredFeed}
    private var configuredFeed:String? {
        let bundled=Bundle.main.object(forInfoDictionaryKey:"SUFeedURL") as? String
        for candidate in [defaults.string(forKey:"updateFeed"),bundled].compactMap({$0}) {
            if let url=URL(string:candidate),url.scheme?.lowercased()=="https",url.host != nil {return candidate}
        }
        return nil
    }
    private func makeUpdater() {
        updater=SPUStandardUpdaterController(startingUpdater:true,updaterDelegate:self,userDriverDelegate:self)
    }
    @objc private func checkUpdates(){
        guard configuredFeed != nil else {
            showAbout();library.error="当前版本未配置更新服务。可前往项目页面查看最新版本。";return
        }
        if updater==nil {makeUpdater()}
        updater?.checkForUpdates(nil)
    }
    /// The menu entry of an update found in the background: now Sparkle shows its window.
    @objc private func showWaitingUpdate() {
        NSApp.activate(ignoringOtherApps:true)
        updater?.checkForUpdates(nil)
    }
    // Sparkle presents the update. Retain the menu entry until the user sees it.
    var supportsGentleScheduledUpdateReminders:Bool {true}
    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update:SUAppcastItem,andInImmediateFocus immediateFocus:Bool)->Bool {true}
    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate:Bool,forUpdate update:SUAppcastItem,state:SPUUserUpdateState) {
        waitingUpdate=update.displayVersionString
        item?.button?.toolTip="汐见音羽 · 有新版本 "+update.displayVersionString
    }
    func standardUserDriverDidReceiveUserAttention(forUpdate update:SUAppcastItem) {clearWaitingUpdate()}
    func standardUserDriverWillFinishUpdateSession() {clearWaitingUpdate()}
    private func clearWaitingUpdate() {
        guard waitingUpdate != nil else {return}
        waitingUpdate=nil
        item?.button?.toolTip=view?.player.action.map { "汐见音羽 · "+$0.title } ?? "汐见音羽"
    }
    private func sessionChanged(_ available: Bool, greetOnReturn: Bool) {
        companion.session(available,now:ProcessInfo.processInfo.systemUptime,greetOnReturn:greetOnReturn)
        if available {
            activity.reset(now:ProcessInfo.processInfo.systemUptime)
            awayDuration = leftDesktop.map { max(0,Date().timeIntervalSince($0)) }; leftDesktop = nil
            if !shownTasks.isEmpty && !quietActive {
                presentReminders(shownTasks)
                renderBubble()
            }
        } else {
            leftDesktop = Date()
            reminderEnds.removeAll()
            words.tasks.removeAll()
            speech.cancel { _ in true }
            if !hourlyMessage.isEmpty { clearTransient() }
            bubble?.orderOut(nil)
        }
    }
    private func companionSettingsChanged() {
        let now = ProcessInfo.processInfo.systemUptime
        if library.chatter != lastChatSetting {
            lastChatSetting = library.chatter
            companion.resetChat(now:now)
        }
        if let occasion {
            switch occasion {
            case .click where !library.clickReplies, .chat where !library.chatter,
                 .boot where !library.greetings, .unlock where !library.greetings: clearTransient()
            default: break
            }
        }
        checkCompanion(at:now)
    }
    private func checkCompanion(at now: Double) {
        if companion.welcome == .boot, !library.greetings, let boot = DesktopSession.bootID {
            defaults.set(boot,forKey:"welcomedBoot")
        }
        let busy = focusEnd != nil || !shownTasks.isEmpty || !hourlyMessage.isEmpty || currentRoutine?.seated == true || poseMode
        guard let kind = companion.take(now:now,greetings:library.greetings,chat:library.chatter,busy:busy) else { return }
        if kind == .boot, let boot = DesktopSession.bootID { defaults.set(boot,forKey:"welcomedBoot") }
        if quiet { return }
        if let line = selectLine(kind) { showLine(line,occasion:kind) }
    }
    private func selectLine(_ kind: CompanionOccasion, action: PetAction? = nil, pinned: Bool = false, rapid: Bool = false) -> DialogueLine? {
        book.pick(kind,action:action,pinned:pinned,rapid:rapid,hour:Calendar.current.component(.hour,from:Date()),away:awayDuration)
    }
    private func desktopTap(_ part: BodyPart = .body) {
        guard shownOnDesktop else {return}
        if quietActive {
            if !shownTasks.isEmpty || !hourlyMessage.isEmpty { closeBubble() }
            return
        }
        endRoutine(resume:false)
        let acknowledging = !shownTasks.isEmpty || (occasion == nil && !hourlyMessage.isEmpty)
        if acknowledging {
            closeBubble()
            clickRhythm=ClickRhythm()
        } else if part != .body, touch(part) {
            return
        } else if !library.clickReplies {
            view.randomAction()
            return
        }
        let response = clickRhythm.tap(at:ProcessInfo.processInfo.systemUptime)
        guard response != .quiet else { view.randomAction(); return }
        let rapid = response == .rapid, pinned = view.player.repeating, dancing = view.player.isDancing
        if occasion != nil { clearTransient() }
        let hasSlot = view.animated && !view.slots.isEmpty
        if !rapid && !pinned && !dancing {
            if acknowledging {
                let choices=view.slots.filter {$0 != view.player.action && $0.rawValue != "Breathing_Idle"}
                play(choices.randomElement() ?? (view.player.action == .clap ? .jump:.clap),recent:true)
            } else if hasSlot {view.randomAction()}
        }
        let action = (pinned || dancing || hasSlot || acknowledging) ? view.player.action : nil
        if let line = selectLine(.click,action:action,pinned:pinned,rapid:rapid) {
            let cue = line.group.clipCues?[line.text].map { view.player.entryDuration + $0 } ?? line.group.delay ?? 0
            showLine(line,occasion:.click,delay:acknowledging || pinned || rapid ? 0 : cue)
        }
    }
    private func showLine(_ line: DialogueLine, occasion kind: CompanionOccasion, delay: Double = 0) {
        guard !quietActive else { return }
        occasion = kind
        let source: PetSpeech.Source = kind == .click ? .click : (kind == .chat ? .chat : .welcome)
        pendingLine = (line,source,ProcessInfo.processInfo.systemUptime+delay)
        words.message = ""
        setTransient(line.text)
        renderBubble()
    }
    private func presentReminders(_ tasks:[PetTask]) {
        guard shownOnDesktop,let first=tasks.first else {return}
        speech.cancel {source in
            if case .task = source {return true}
            return source == .hourly
        }
        words.tasks.removeAll()
        words.message=nil
        let now=ProcessInfo.processInfo.systemUptime
        for task in tasks {
            reminderEnds[task.id]=now+Double(task.reminderDuration)
        }
        let preferred=tasks.lazy.compactMap { $0.reminder?.action.flatMap(PetAction.init(rawValue:)) }.first
        if let action=preferred ?? library.defaultReminderAction {play(action)}
        words.tasks[first.id]=""
        speech.enqueue(PetSpeech.taskIntro+first.title,from:.task(first.id),within:Double(first.reminderDuration)-0.4)
    }
    private func expireReminders(at now:Double) {
        guard let next=reminderEnds.values.min(),next<=now else {return}
        let idle=secondsSinceLastInput()
        for task in shownTasks where (reminderEnds[task.id] ?? .infinity)<=now {unseenReminders.expired(task,idle:idle)}
        updateReminders(shownTasks.filter { (reminderEnds[$0.id] ?? .infinity)>now })
    }
    private func updateReminders(_ live:[PetTask]) {
        guard live != shownTasks else {return}
        let ids=Set(live.map(\.id))
        speech.cancel {if case .task(let id)=$0 {return !ids.contains(id)};return false}
        words.tasks=words.tasks.filter {ids.contains($0.key)}
        reminderEnds=reminderEnds.filter {ids.contains($0.key)}
        shownTasks=live
        renderBubble()
    }
    private func clearTransient() {
        speech.cancel { if case .task = $0 { return false }; return true }
        pendingLine = nil; speakingMood = nil; words.message = nil
        occasion = nil
        codexBubble = nil
        bubbleTimer?.invalidate()
        bubbleTimer = nil
        hourlyMessage = ""
        renderBubble()
    }
    private func armBubbleTimer(seconds: Double) {
        bubbleTimer?.invalidate()
        let timer = Timer(timeInterval:seconds,repeats:false) { [weak self] _ in self?.clearTransient() }
        RunLoop.main.add(timer,forMode:.common)
        bubbleTimer = timer
    }
    private func setTransient(_ text: String) {
        hourlyMessage = text
        armBubbleTimer(seconds:8)
    }
    private var deferredReminders = DeferredReminders()
    private var unseenReminders = UnseenReminders()
    private var suppressReminders: Bool { quietActive || poseMode || !shownOnDesktop }
    private func resumeReminders() {
        guard !suppressReminders, let (tasks, message) = deferredReminders.take(current:library.tasks) else { return }
        showBubble(tasks,message)
    }
    private func showBubble(_ tasks:[PetTask],_ message:String){
        guard !suppressReminders else {
            deferredReminders.enqueue(tasks)
            return
        }
        yieldToNotice()
        if occasion != nil { clearTransient() }
        let fresh = tasks.filter { t in !shownTasks.contains(where:{$0.id == t.id}) }
        shownTasks.append(contentsOf:fresh)
        if !message.isEmpty {
            speech.cancel {$0 == .hourly}
            words.message=nil
            hourlyMessage=message
            armBubbleTimer(seconds:Double(ReminderPlan.defaultDuration))
            if shownTasks.isEmpty && shownOnDesktop {
                words.message = ""
                speech.enqueue(message,from:.hourly)
                if let action=library.defaultReminderAction {play(action)}
            }
        }
        presentReminders(fresh)
        renderBubble()
    }
    private func renderBubble(){
        guard !quietActive, !shownTasks.isEmpty || !hourlyMessage.isEmpty else {closeBubble();return}
        if bubble==nil {
            let b=PetPanel(contentRect:.zero,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
            b.backgroundColor = .clear;b.isOpaque=false;b.hasShadow=false;b.hidesOnDeactivate=false
            b.collectionBehavior=[.canJoinAllSpaces,.fullScreenAuxiliary,.ignoresCycle];b.level = .floating
            panel.addChildWindow(b,ordered:.above);bubble=b
        }
        bubbleSize = BubbleContent.size(tasks:shownTasks,message:hourlyMessage,compact:occasion != nil)
        bubbleTail = nil
        placeBubble()
    }
    private func closeBubble(){
        speech.cancel { _ in true }
        reminderEnds.removeAll()
        pendingLine = nil; speakingMood = nil; words.message = nil; words.tasks.removeAll()
        bubbleAnchor = BubbleAnchor()
        bubbleSize = nil
        bubbleTail = nil
        occasion = nil
        codexBubble = nil
        bubbleTimer?.invalidate();bubbleTimer=nil;hourlyMessage="";shownTasks=[]
        guard let bubble else { return }
        bubble.ignoresMouseEvents = true
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            bubble.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            guard self?.bubbleSize == nil else { return }
            bubble.orderOut(nil)
            bubble.contentView = nil
        }
    }
    private func placeBubble(){
        guard shownOnDesktop,let b = bubble, let size = bubbleSize, let screen = panel.screen?.visibleFrame else { return }
        if let pendingLine, ProcessInfo.processInfo.systemUptime < pendingLine.readyAt {
            if b.isVisible { b.orderOut(nil) }
            return
        }
        let petFrame = panel.frame
        let compact = occasion != nil
        let placement = bubbleAnchor.resolve(pet:petFrame,screen:screen,size:size) {
            let head = panel.convertPoint(toScreen:view.convert(view.headPoint,to:nil))
            let character = view.player.character
            // Prefer space outside the interactive window. Compact clouds can sit closer to the face.
            let obstacles: [CGRect]? = compact && view.imported == nil ? character.silhouette.projected(
                joints:character.skinBones,camera:view.cameraNode,bounds:view.bounds,flipped:view.isFlipped
            ).map { panel.convertToScreen(view.convert($0,to:nil)) } : nil
            func fit(_ size: CGSize) -> BubblePlacement? {
                BubblePlacement.fit(size:size,pet:petFrame,head:head,screen:screen,obstacles:obstacles)
            }
            let smaller = CGSize(width:min(size.width,218),height:min(size.height,164))
            return fit(size) ?? (compact ? nil : fit(smaller))
        }
        guard let placement else {
            if b.isVisible { b.orderOut(nil) }
            return
        }
        if b.frame != placement.frame { b.setFrame(placement.frame,display:false) }
        if bubbleTail != placement.tail {
            let content = BubbleContent(tasks:shownTasks,message:hourlyMessage,tail:placement.tail,compact:compact,words:words,
                complete:{ [weak self] task in self?.library.completeReminder(task) },
                snooze:{ [weak self] task in self?.library.snooze(task,minutes:10) },
                close:{ [weak self] in
                    guard let self else { return }
                    let card = self.codexBubble
                    self.closeBubble()
                    if let card, card.thread != nil { self.openCodex(card) }
                }, opensCodex:codexBubble?.thread != nil)
            let host = NSHostingView(rootView:content)
            host.sizingOptions = []
            host.frame = CGRect(origin:.zero,size:placement.frame.size)
            b.contentView = host
            bubbleTail = placement.tail
        }
        if !b.isVisible || b.ignoresMouseEvents {
            b.ignoresMouseEvents = false
            b.alphaValue = 0
            b.order(.above,relativeTo:panel.windowNumber)
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.15
                b.animator().alphaValue = 1
            }
        }
        if let pending = pendingLine {
            pendingLine = nil
            bubbleTimer?.invalidate(); bubbleTimer = nil
            speakingMood = FaceMood(rawValue:pending.line.group.mood)
            book.displayed(pending.line)
            speech.enqueue(pending.line.spoken,from:pending.source,key:pending.line.id)
        }
    }
    @objc private func resetCamera(){view.resetView()}
    @objc private func moveHome(){
        endTrip()
        if perch != nil { leavePerch() }
        placeWindow(restore:false);groundOrigin=panel.frame.origin;savePosition()
    }
    /// The display that shows the pet, for the frame clock.
    private var petDisplay: CGDirectDisplayID? {
        (panel?.screen ?? NSScreen.main)?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }
    func windowDidChangeScreen(_ notification:Notification) {
        guard (notification.object as? NSWindow) === panel else { return }
        if let id = petDisplay { clock?.setDisplay(id) }
        if view.movedWindow { resizeAfterDrag=true }
        else { resizePet() }
        refreshDistractionState()
    }
    @objc private func screenLayoutChanged(_ notification:Notification) {
        if perch != nil || trip != nil {
            let origin = groundOrigin
            perch = nil
            endTrip()
            view.player.character.chairHidden = false
            if let origin { panel.setFrameOrigin(origin) }
            restorePlayback(ProcessInfo.processInfo.systemUptime)
        }
        library.codex.realign = true
        if let id = petDisplay { clock?.setDisplay(id) }
        resizePet()
        refreshDistractionState()
    }
    private func resizePet() {fitPet(keepOrigin:false)}
    private func fitPet(keepOrigin:Bool) {
        guard let panel,let view,let screen=panel.screen ?? NSScreen.main else{return}
        let bounds=screen.visibleFrame, old=panel.frame
        let aspect=153.0/167.0
        let targetHeight=DesktopSize.windowHeight(fraction:library.desktopSize,screenHeight:screen.frame.height,
                                                   characterHeight:view.standingHeight)
        let height=floor(min(bounds.height,bounds.width/aspect,targetHeight))
        let width=round(height*aspect)
        let x=min(bounds.maxX-width,max(bounds.minX,keepOrigin ? old.minX:old.midX-width/2))
        let y=min(bounds.maxY-height,max(bounds.minY,old.minY))
        let frame=NSRect(x:round(x),y:round(y),width:width,height:height)
        if panel.frame != frame {panel.setFrame(frame,display:true)}
        if bubbleSize != nil {placeBubble()}
    }
    private func placeWindow(restore:Bool) {
        let size=panel.frame.size
        if restore,let saved=defaults.string(forKey:"petOrigin") {
            let o=NSPointFromString(saved)
            let rect=NSRect(origin:o,size:size)
            if NSScreen.screens.contains(where:{s in let r=s.visibleFrame.intersection(rect);return r.width>size.width*0.65 && r.height>size.height*0.65}) {
                panel.setFrameOrigin(o);return
            }
        }
        let screen=(NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? NSRect(x:0,y:0,width:1280,height:800)
        panel.setFrameOrigin(NSPoint(x:screen.maxX-size.width-12,y:screen.minY+6))
    }
    /// A window perch or a hop in progress is temporary; restarts begin on the ground.
    private func savePosition(){
        let origin = perch == nil && trip == nil ? panel.frame.origin : (groundOrigin ?? panel.frame.origin)
        defaults.set(NSStringFromPoint(origin),forKey:"petOrigin")
    }
    func applicationWillTerminate(_ notification:Notification){
        if let pointerMonitor { NSEvent.removeMonitor(pointerMonitor) }
        library?.tools.stop()
        speech.cancel { _ in true };stopClock?();hotKeys.unregister();calendarWatch.stop();musicWatcher.stop()
        if panel != nil {savePosition()}
        saveYaw()
    }


    // MARK: Visibility and quiet time

    /// In a call, meeting, or quiet-ruled application: companion lines, messages and actions pause.
    private var quiet: Bool { quietActive }
    private var petScreen: NSScreen? {
        NSScreen.screens.max { a,b in a.frame.intersection(panel.frame).width*a.frame.intersection(panel.frame).height
            < b.frame.intersection(panel.frame).width*b.frame.intersection(panel.frame).height } ?? NSScreen.main
    }
    @objc private func frontAppChanged(_ notification: Notification) {
        let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        frontAppBundleID = app?.bundleIdentifier ?? NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        probeSoon(for:3)
        refreshDistractionState()
    }
    @objc private func quickTask() {
        if quickWindow == nil {
            let form = QuickTaskView(library:library) { [weak self] in self?.quickWindow?.close() }
            let window = NSPanel(contentViewController:NSHostingController(rootView:form))
            window.title = "快速记待办"
            window.styleMask = [.titled,.closable]
            window.isReleasedWhenClosed = false
            window.level = .floating
            window.delegate = self
            window.center()
            quickWindow = window
        }
        NSApp.activate(ignoringOtherApps:true)
        quickWindow?.makeKeyAndOrderFront(nil)
    }

    @objc private func toggleFocus() {
        if focusEnd != nil { finishFocus(completed:false); return }
        focusEnd = Date().addingTimeInterval(25*60)
        item.length = NSStatusItem.variableLength
        item.button?.imagePosition = .imageLeading
        if occasion == .chat { clearTransient() }
        yieldToNotice()
        if view.player.isDancing { view.player.returnToIdle(at:ProcessInfo.processInfo.systemUptime) }
        updateFocus(ProcessInfo.processInfo.systemUptime)
    }
    private func updateFocus(_ now: Double) {
        guard let focusEnd else { return }
        let seconds = Int(ceil(focusEnd.timeIntervalSinceNow))
        guard seconds > 0 else { finishFocus(completed:true); return }
        item.button?.title = String(format:" %02d:%02d",seconds/60,seconds%60)
        guard !suppressReminders, !carried, !view.isTracking, view.animated, view.imported == nil,
              currentRoutine == nil, trip == nil, perch == nil, !view.player.repeating, !view.player.isDancing,
              shownTasks.isEmpty, hourlyMessage.isEmpty, now >= settleUntil else { return }
        routinePreview = false
        view.lifeScene.routine = .read
        library.life.currentActivity = "专注读书"
        play(.sit,repeating:true)
    }
    private func finishFocus(completed: Bool) {
        focusEnd = nil
        item.button?.title = ""
        item.button?.imagePosition = .imageOnly
        item.length = NSStatusItem.squareLength
        if currentRoutine == .read { endRoutine(resume:false) }
        guard completed else { return }
        activity.reset(now:ProcessInfo.processInfo.systemUptime)
        let message = "专注 25 分钟完成，起来伸个懒腰吧！"
        if suppressReminders { deferredReminders.enqueue([],calendar:message) }
        else { announce(message,action:PetAction(rawValue:"Arm_Stretching") ?? .clap,seconds:12) }
    }

    /// A wall-clock time, checked every second: a timer stands still while the Mac sleeps.
    private var quietUntil: Date?
    @objc private func toggleQuietHour() {
        quietUntil = quietUntil == nil ? Date().addingTimeInterval(3600) : nil
        refreshDistractionState()
    }
    private func refreshDistractionState() {
        let isExternal = DisplayProbe.isExternal(petDisplay)
        let rule = library.appRule(for: frontAppBundleID)
        let result = DistractionPolicy.evaluate(.init(
            userHidden: userHidden,
            isExternalDisplay: isExternal,
            keepVisibleOnExternalDisplay: library.keepVisibleOnExternalDisplay,
            hideInFullScreen: library.hideInFullScreen,
            fullScreenDetected: fullScreenDetected,
            quietInCalls: library.quietInCalls,
            inCall: inCall,
            frontAppRule: rule
        ))
        if result.hiddenByAutoRule != autoHidden {
            autoHidden = result.hiddenByAutoRule
            refreshVisibility()
        }
        setQuiet(result.quiet || quietUntil != nil)
    }
    private func refreshVisibility(greet: Bool = false) {
        let hidden = userHidden || autoHidden
        if hidden { if panel.isVisible { panel.orderOut(nil) } }
        else if !panel.isVisible { panel.orderFrontRegardless() }
        let visible = session.available && !hidden
        guard visible != shownOnDesktop else { return }
        shownOnDesktop = visible
        if !visible {
            deferredGesture = nil; endRoutine(resume:true); endTrip(); hoverSince = nil; view.hovering = false
            suspendMusic()
        }
        sessionChanged(visible,greetOnReturn:greet && session.available)
        probeSoon()
        // The clock may be at the away rate; draw now and pick the rate for the desktop at once.
        updateToolTip()
        if visible { resumeReminders(); displayFrame() }
    }
    @objc private func toggleHidden() { userHidden.toggle(); refreshVisibility() }
    /// Registers the shortcuts saved in settings; while one is being recorded, none are active.
    private func applyHotKeys() {
        if let menu = item?.menu { showShortcuts(in:menu) }
        let recording = library.recordingHotKey != nil || library.tools.recordingShortcut != nil
        guard library.hotKeys, !recording else {
            hotKeys.unregister()
            if !recording, !library.hotKeyProblems.isEmpty { library.hotKeyProblems = [:] }
            return
        }
        let set = HotKeyAction.allCases.compactMap { action in library.shortcut(action).map { (action,$0) } }
        let statuses = hotKeys.register(set.map { action,shortcut in
            HotKeys.Binding(key:shortcut.key,modifiers:shortcut.modifiers) { [weak self] in self?.run(action) }
        })
        var problems = [HotKeyAction:String]()
        for ((action,shortcut),status) in zip(set,statuses) {
            if status == HotKeys.taken { problems[action] = "\(shortcut.title) 已被其他应用占用，请换一个组合键。" }
            else if status != noErr { problems[action] = "\(shortcut.title) 无法注册（错误 \(status)），请换一个组合键。" }
            else if shortcut.conflictsWithSystem { problems[action] = "\(shortcut.title) 与系统快捷键相同，可能不起作用。" }
        }
        if problems != library.hotKeyProblems { library.hotKeyProblems = problems }
    }
    private func run(_ action: HotKeyAction) {
        switch action {
        case .toggle: toggleHidden()
        case .quickTask: quickTask()
        case .quietHour: toggleQuietHour()
        case .home: if userHidden { toggleHidden() }; moveHome()
        case .nextDance: nextDance()
        }
    }
    /// Menu items show the shortcuts that are actually on.
    private func showShortcuts(in menu: NSMenu) {
        for (tag,action) in [(81,HotKeyAction.toggle),(82,.home),(84,.nextDance),(86,.quietHour),(87,.quickTask)] {
            menu.item(withTag:tag)?.show(library.hotKeys ? library.shortcut(action) : nil)
        }
    }
    private func applyCalendar() {
        calendarWatch.lead = library.calendarLead
        guard library.calendarAlerts else { calendarWatch.stop(); return }
        if CalendarWatch.authorized { calendarWatch.start(); return }
        calendarWatch.requestAccess { [weak self] granted in
            guard let self else { return }
            if granted { self.calendarWatch.start() }
            else {
                self.library.calendarAlerts = false
                self.library.error = "需要在系统设置的「隐私与安全性 → 日历」中允许汐见音羽访问日历。"
            }
        }
    }
    /// Full-screen apps, calls, input idleness and the window perch.
    private func probeSurroundings(_ now: Double) {
        if perch != nil, now >= nextPerchProbe { nextPerchProbe = now+1.0/30; followPerch(now) }
        guard now >= nextProbe else { return }
        nextProbe = now+1
        updateFocus(now)
        if let quietUntil, quietUntil <= Date() { self.quietUntil = nil; refreshDistractionState() }
        library.codex.expire()
        library.recordCompanionToday()
        // Nobody sees the desktop: no full-screen app or call to react to.
        if session.available && now >= nextDevices { probeDevices() }
        checkLife(now)
        let missed = unseenReminders.update(idle:secondsSinceLastInput())
        if !missed.isEmpty { deferredReminders.enqueue(missed); resumeReminders() }
        guard shownOnDesktop, !poseMode else { return }
        let limit = library.sedentary ? Double(library.sedentaryMinutes*60) : nil
        switch activity.update(now:now,idle:secondsSinceLastInput(),interval:limit) {
        case .returned(let away)?:
            guard library.greetings, !quiet, occasion == nil, shownTasks.isEmpty, hourlyMessage.isEmpty else { break }
            awayDuration = away
            if currentRoutine == .sleep || currentRoutine == .nap { endRoutine(resume:true) }
            if let line = selectLine(.unlock) { showLine(line,occasion:.unlock) }
        case .sedentary?:
            guard !quiet, occasion == nil, shownTasks.isEmpty, hourlyMessage.isEmpty, perch == nil, trip == nil,
                  let line = book.pick(scene:"sedentary") else { break }
            endRoutine(resume:true)
            if view.animated, !view.player.repeating, !view.player.isDancing, let stretch = PetAction(rawValue:"Arm_Stretching") { play(stretch) }
            showLine(line,occasion:.chat,delay:0.4)
        case nil:
            if !quiet, !musicDancing, currentRoutine == nil || currentRoutine == .sleep,
               occasion == nil, shownTasks.isEmpty, hourlyMessage.isEmpty, perch == nil, trip == nil,
               let sleepLine = lateNight.check(now: now, enabled: library.lateNightReminder) {
                endRoutine(resume:true)
                let yawn = (!view.player.repeating && !view.player.isDancing) ? PetAction(rawValue: "Yawn") : nil
                announce(sleepLine, action: yawn, seconds: 7)
            }
        }
    }

    /// The window list and the camera and microphone queries can block for a long time on some Macs,
    /// for example while virtual camera plug-ins load, so they run off the main thread and the next frame uses the answer.
    private static let probes = DispatchQueue(label:"otoha.probes",qos:.utility)
    private var probing = false
    /// Devices, apps and Spaces report their changes, and the next second looks at them. The slow round in between
    /// covers what nothing reports, such as a window that grows over the whole screen by itself.
    private static let idleRound = DeviceEvents.available ? 5.0 : 1.0
    private var nextDevices = 0.0, settling = 0.0
    private lazy var deviceEvents = DeviceEvents(queue:Self.probes) { [weak self] in
        DispatchQueue.main.async { self?.probeSoon() }
    }
    /// `seconds`: keep looking every second for this long, while a full-screen transition settles.
    private func probeSoon(for seconds: Double = 0) {
        nextDevices = 0
        settling = max(settling,ProcessInfo.processInfo.systemUptime+seconds)
    }
    @objc private func spaceChanged(_ notification: Notification) { probeSoon(for:3) }
    private func probeDevices() {
        guard !probing else { return }
        probing = true
        _ = deviceEvents
        nextDevices = ProcessInfo.processInfo.systemUptime+Self.idleRound
        let frame = library.hideInFullScreen ? petScreen?.frame : nil
        let top = NSScreen.screens.first?.frame.maxY ?? frame?.maxY ?? 0
        let calls = library.quietInCalls
        let musicOn = library.musicDance && shownOnDesktop
        let beatSync = library.musicBeatSync
        let sourceMode = library.musicSourceMode
        let now = ProcessInfo.processInfo.systemUptime
        let checkDevices = now >= nextDeviceCheck
        if checkDevices { nextDeviceCheck = now + 4 }
        let readBattery = checkDevices && library.life.battery
        let readAudio = checkDevices && library.life.airPods
        Self.probes.async { [weak self] in
            let power = readBattery ? MacBattery.read() : nil
            let connected = readAudio && Earwear.connected() != nil
            let full = frame.map { WindowProbe.fullScreen(covering:$0,primaryTop:top) } == true
            let processes = (calls || musicOn) ? CallProbe.audioProcesses() : nil
            let call = calls && CallProbe.active(processes:processes)
            let sounding = self?.musicWatcher.poll(enabled: musicOn, beatSync: beatSync, sourceMode: sourceMode, processes:processes) == true
            let musicState = self?.musicWatcher.state ?? MusicState()
            DispatchQueue.main.async {
                guard let self else { return }
                self.probing = false
                if readAudio { self.view.connectedHeadphones = connected && self.library.life.airPods }
                if readBattery && self.library.life.battery {
                    if let change = power?.change(from:self.battery) { self.pendingPower = change }
                    if self.pendingPower == .restored && power?.plugged != true { self.pendingPower = nil }
                    if self.pendingPower == .low && power?.tired != true { self.pendingPower = nil }
                    self.battery = power
                }
                self.fullScreenDetected = full && self.library.hideInFullScreen
                let active = self.callQuiet.update(detected:call,enabled:self.library.quietInCalls,now:ProcessInfo.processInfo.systemUptime)
                self.inCall = active
                // A player being followed, a call and a transition all need the next look in a second.
                if sounding || active || ProcessInfo.processInfo.systemUptime < self.settling { self.nextDevices = 0 }
                self.refreshDistractionState()
                // While she is hidden the player is not watched, which says nothing about whether music plays.
                if musicOn || !self.library.musicDance { self.syncMusicDance(musicState) }
            }
        }
    }
    private func beginMusicOutfitAndHeadphones() {
        if library.musicAutoHeadphones {
            view.temporaryHeadphones = true
        }
        let presetID = library.musicOutfitPresetID
        if !presetID.isEmpty, preMusicOutfit == nil,
           let preset = library.outfitPresets(for: activeProfile.id).first(where: { $0.id == presetID }) {
            preMusicOutfit = activeProfile.outfit ?? Outfit()
            view.dress(preset.outfit, items: library.wardrobe(activeProfile.id))
        }
    }
    private func endMusicOutfitAndHeadphones() {
        view.temporaryHeadphones = false
        if let prev = preMusicOutfit {
            preMusicOutfit = nil
            view.dress(prev, items: library.wardrobe(activeProfile.id))
        }
        lastAnnouncedTrack = ""
    }
    /// Nobody sees her dance: stop listening to the player and stop counting the time together.
    /// The next probe after she is back picks the music up again.
    private func suspendMusic() {
        Self.probes.async { [weak self] in self?.musicWatcher.stop() }
        guard musicDancing else { return }
        musicDancing = false
        endMusicOutfitAndHeadphones()
        let now = ProcessInfo.processInfo.systemUptime
        view.player.returnToIdle(at:now)
        autoSince = now
    }
    private func musicSettingsChanged() {
        view.player.danceStyleFilter = library.danceStyleFilter
        if !library.musicDance {
            musicSuppressedUntilPause = false
            lastMusicPlaying = false
            Self.probes.async { [weak self] in self?.musicWatcher.stop() }
            if musicDancing {
                musicDancing = false
                endMusicOutfitAndHeadphones()
                let now = ProcessInfo.processInfo.systemUptime
                view.player.returnToIdle(at: now)
                autoSince = now
                updateToolTip()
            }
            library.musicStatusText = ""
            return
        }
        if musicDancing {
            view.temporaryHeadphones = library.musicAutoHeadphones
        }
        library.musicStatusText = "等待\(library.musicSourceMode.title)播放…"
        probeDevices()
    }
    private func syncMusicDance(_ music: MusicState) {
        guard library.musicDance else {
            if !library.musicStatusText.isEmpty { library.musicStatusText = "" }
            return
        }
        if focusEnd != nil {
            if library.musicStatusText != "专注期间暂停伴舞" { library.musicStatusText = "专注期间暂停伴舞" }
            return
        }
        let src = music.sourceName.isEmpty ? "音乐" : music.sourceName
        if !music.isPlaying {
            musicSuppressedUntilPause = false
            if musicDancing {
                musicDancing = false
                endMusicOutfitAndHeadphones()
                let now = ProcessInfo.processInfo.systemUptime
                view.player.returnToIdle(at: now)
                autoSince = now
                updateToolTip()
            }
            let nextText = "等待\(library.musicSourceMode.title)播放…"
            if library.musicStatusText != nextText { library.musicStatusText = nextText }
            lastMusicPlaying = false
            return
        }
        lastMusicPlaying = true
        if poseMode {
            let nextText = "检测到 \(src) 播放 · 摆拍模式暂停伴舞"
            if library.musicStatusText != nextText { library.musicStatusText = nextText }
            return
        }
        if quietActive {
            let nextText = "检测到 \(src) 播放 · 勿扰模式暂停伴舞"
            if library.musicStatusText != nextText { library.musicStatusText = nextText }
            return
        }
        if !musicDancing && !musicSuppressedUntilPause {
            let owner = lifeContext.owner
            if owner == .attention || owner == .reminder || owner == .unavailable {
                let status = "检测到 \(src) 播放 · 等待当前互动结束"
                if library.musicStatusText != status { library.musicStatusText = status }
                return
            }
            if currentRoutine != nil || perch != nil {
                let waking = currentRoutine == .sleep || currentRoutine == .nap
                endRoutine(resume:true)
                if perch != nil { leavePerch() }
                if waking && trip == nil, let stretch = PetAction(rawValue:"Arm_Stretching") {
                    play(stretch)
                    settleUntil = ProcessInfo.processInfo.systemUptime + 1.8
                }
                return
            }
            if ProcessInfo.processInfo.systemUptime < settleUntil { return }
        }
        if view.player.repeating {
            let nextText = "检测到 \(src) 播放 · 固定动作中"
            if library.musicStatusText != nextText { library.musicStatusText = nextText }
            return
        }
        let trackPart = music.trackTitle.isEmpty ? "" : " · \(music.trackTitle)"
        if music.rhythmActive && library.musicBeatSync {
            let bpmText = music.bpm > 0 ? "约 \(Int(music.bpm.rounded())) BPM" : "正在捕捉节拍…"
            let moodText: String
            switch music.energy {
            case .calm: moodText = "舒缓"
            case .groove: moodText = "律动"
            case .hype: moodText = "高燃"
            }
            let nextText = "正在随 \(src) 卡点伴舞 · \(bpmText) · \(moodText)\(trackPart)"
            if library.musicStatusText != nextText { library.musicStatusText = nextText }
        } else {
            let nextText = "检测到 \(src) 正在播放 · 伴舞中\(trackPart)"
            if library.musicStatusText != nextText { library.musicStatusText = nextText }
        }
        guard shownOnDesktop, view.animated, !musicSuppressedUntilPause,
              trip == nil, perch == nil else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if !musicDancing && !view.player.isDancing {
            if occasion == .click { clearTransient() }
            view.player.danceStyleFilter = library.danceStyleFilter
            if view.nightwear {
                let p = activeProfile
                view.dress(p.outfit,items:library.wardrobe(p.id))
            }
            view.startDancing(at: now, loop: true)
            if view.player.isDancing {
                musicDancing = true
                lastMusicStatTick = now
                beginMusicOutfitAndHeadphones()
                updateToolTip()
            }
        }
        if musicDancing {
            if now - lastMusicStatTick >= 15 {
                library.addMusicCompanionSeconds(now - lastMusicStatTick)
                lastMusicStatTick = now
            }
            if library.musicTrackBubble, !music.trackTitle.isEmpty, music.trackTitle != lastAnnouncedTrack,
               occasion == nil, shownTasks.isEmpty, hourlyMessage.isEmpty {
                lastAnnouncedTrack = music.trackTitle
                announce("♪ \(music.trackTitle)", action: nil, seconds: 4)
            }
        }
    }
    /// In a call, meeting, or quiet-ruled app, Misaka holds her calm standing idle pose without messages or actions.
    private func setQuiet(_ active: Bool) {
        guard active != quietActive else { return }
        quietActive = active
        view.quietInCall = active
        let now = ProcessInfo.processInfo.systemUptime
        if active {
            deferredGesture = nil
            endRoutine(resume:true, descend:false)
            if musicDancing {
                musicDancing = false
                endMusicOutfitAndHeadphones()
            }
            endTrip()
            if perch != nil {
                perch = nil
                view.player.character.chairHidden = false
                if let screen = petScreen?.visibleFrame {
                    let f = panel.frame
                    var ground = groundOrigin ?? NSPoint(x:f.minX,y:screen.minY+6)
                    if !screen.contains(NSPoint(x:ground.x+f.width/2,y:ground.y+1)) { ground = NSPoint(x:f.minX,y:screen.minY+6) }
                    ground.x = min(screen.maxX-f.width,max(screen.minX,ground.x))
                    panel.setFrameOrigin(ground)
                    groundOrigin = ground
                }
            }
            carried = false
            hoverSince = nil
            view.hovering = false
            deferredReminders.enqueue(shownTasks)
            closeBubble()
            view.mouthOpening = 0
            view.conversationMood = nil
            view.player.returnToIdle(at:now)
            updateToolTip()
        } else {
            autoSince = now
            restorePlayback(now)
            updateToolTip()
            resumeReminders()
        }
    }

    // MARK: Pointer: click-through, hover and touch

    /// Clicks on the transparent margin reach the windows behind the pet.
    private var pointerMonitor: Any?
    private func updatePointer(_ now: Double) {
        if view.isTracking { panel.ignoresMouseEvents = false; return }
        let mouse = NSEvent.mouseLocation
        let over = panel.frame.contains(mouse) && view.hitsCharacter(screenPoint:mouse)
        if panel.ignoresMouseEvents == over { panel.ignoresMouseEvents = !over }
        if !quietActive && over && NSEvent.pressedMouseButtons == 0 && view.player.action == nil {
            if hoverSince == nil { hoverSince = now }
        } else { hoverSince = nil }
        let hovering = hoverSince.map { now-$0 > 0.6 } ?? false
        if view.hovering != hovering { view.hovering = hovering }
    }
    private static let touchActions: [BodyPart:String] = [.head:"Bashful",.hand:"Waving",.feet:"Pouting"]
    /// A tap on the head, a hand or the feet gets its own action and line.
    private func touch(_ part: BodyPart) -> Bool {
        guard !quietActive, library.touchReactions, view.animated, !view.player.repeating, !view.player.isDancing, perch == nil else { return false }
        let response = clickRhythm.tap(at:ProcessInfo.processInfo.systemUptime)
        guard response != .quiet else { return true }
        if occasion != nil { clearTransient() }
        if response == .rapid {
            if library.clickReplies, let line = selectLine(.click,rapid:true) { showLine(line,occasion:.click) }
            return true
        }
        if let action = Self.touchActions[part].flatMap(PetAction.init(rawValue:)) { play(action,recent:true) } else { view.randomAction() }
        if library.clickReplies, let line = book.pick(scene:"touch",part:part.rawValue) { showLine(line,occasion:.click,delay:0.25) }
        return true
    }
    private func lifted() {
        endRoutine(resume:false,descend:false)
        endTrip()
        if perch != nil {
            // Stand up from the window edge before being carried; the chair stays hidden until she lands.
            perch = nil
            view.player.returnToIdle(at:ProcessInfo.processInfo.systemUptime)
        }
        hoverSince = nil
        guard !quietActive, shownOnDesktop, library.touchReactions, view.animated, !view.player.repeating, !view.player.isDancing,
              let cheer = PetAction(rawValue:"Cheering") else { return }
        carried = true
        if library.codex.enabled && !library.codex.paused {
            play(.run,repeating:true)
            return
        }
        play(cheer,repeating:true)
        if library.clickReplies, let line = book.pick(scene:"carry") { showLine(line,occasion:.click) }
    }
    private func landed(shaken: Bool) {
        view.player.character.chairHidden = false
        guard carried else { return }
        carried = false
        guard !quietActive else { return }
        view.player.returnToIdle(at:ProcessInfo.processInfo.systemUptime)
        if shaken {
            play(.annoyed)
            if library.clickReplies, let line = book.pick(scene:"dizzy") { showLine(line,occasion:.click) }
        } else { play(.jump) }
    }

    // MARK: Wandering and window perches

    private func wander(_ now: Double) -> Bool {
        guard library.perch, shownOnDesktop, !quiet, perch == nil, !userHidden,
              shownTasks.isEmpty, hourlyMessage.isEmpty, pendingLine == nil else { return false }
        return Double.random(in:0..<1) < 0.06 && startPerch(now)
    }
    private func startPerch(_ now: Double) -> Bool {
        guard view.imported == nil, let seat = view.player.character.seatHeight, let window = WindowProbe.frontWindow(),
              let screen = NSScreen.screens.first(where:{ $0.frame.intersects(window.frame) })?.visibleFrame else { return false }
        let f = panel.frame
        let x = CGFloat.random(in:window.frame.minX...max(window.frame.minX,window.frame.maxX-f.width))
        guard let origin = PetPerch.origin(on:window.frame,pet:f.size,feet:view.height(ofLevel:seat),currentX:x,screen:screen),
              hypot(origin.x-f.minX,origin.y-f.minY) > 40 else { return false }
        groundOrigin = f.origin
        view.player.character.chairHidden = true
        play(.sit,repeating:true)
        trip = (PetTrip.hop(from:f.origin,to:origin,start:now,height:f.height*0.3),.hopUp(window:window.id,offset:origin.x-window.frame.minX))
        return true
    }
    /// Keeps the pet seated on her window as it moves; she hops down once it closes, moves away or loses focus.
    private func followPerch(_ now: Double) {
        guard let current = perch, trip == nil, !view.isTracking else { return }
        guard library.perch, now < current.until, let frame = WindowProbe.frame(of:current.window),
              let seat = view.player.character.seatHeight else { leavePerch(); return }
        if now >= nextFrontCheck {
            nextFrontCheck = now+1
            if WindowProbe.frontWindow()?.id == current.window { perch?.lostAt = nil }
            else if current.lostAt == nil { perch?.lostAt = now }
        }
        if let lost = perch?.lostAt, now-lost > 8 { leavePerch(); return }
        let size = panel.frame.size
        let target = NSPoint(x:frame.minX+current.offset,y:frame.maxY-view.height(ofLevel:seat))
        guard let screen = NSScreen.screens.first(where:{ $0.frame.contains(NSPoint(x:target.x+size.width/2,y:target.y+1)) })?.visibleFrame,
              target.y+size.height <= screen.maxY, target.y >= screen.minY else { leavePerch(); return }
        if hypot(target.x-panel.frame.minX,target.y-panel.frame.minY) > 0.5 { panel.setFrameOrigin(target) }
    }
    private func leavePerch() {
        guard perch != nil else { return }
        perch = nil
        if currentRoutine == .read { endRoutine(resume:true,descend:false) }
        let now = ProcessInfo.processInfo.systemUptime
        let f = panel.frame
        guard let screen = petScreen?.visibleFrame else { view.player.character.chairHidden = false; return }
        var ground = groundOrigin ?? NSPoint(x:f.minX,y:screen.minY+6)
        if !screen.contains(NSPoint(x:ground.x+f.width/2,y:ground.y+1)) { ground = NSPoint(x:f.minX,y:screen.minY+6) }
        ground.x = min(screen.maxX-f.width,max(screen.minX,ground.x))
        view.player.returnToIdle(at:now)
        trip = (PetTrip.hop(from:f.origin,to:ground,start:now,height:36),.hopDown)
    }
    private func advanceTrip(_ now: Double) {
        guard let current = trip, !view.isTracking else { return }
        let p = current.path.point(at:now)
        panel.setFrameOrigin(NSPoint(x:p.x,y:p.y))
        guard current.path.done(at:now) else { return }
        trip = nil
        switch current.kind {
        case .hopUp(let window,let offset):
            perch = (window,offset,now+Double.random(in:90...240),nil)
            if currentRoutine == nil, library.clickReplies, !quiet, occasion == nil, let line = book.pick(scene:"perch") { showLine(line,occasion:.click) }
        case .hopDown:
            view.player.character.chairHidden = false
            autoSince=now
            groundOrigin = panel.frame.origin
            savePosition()
        }
    }
    private func endTrip() {
        guard let current = trip else { return }
        trip = nil
        let now = ProcessInfo.processInfo.systemUptime
        switch current.kind {
        case .hopUp:
            view.player.character.chairHidden = false
            view.player.returnToIdle(at:now)
        case .hopDown:
            view.player.character.chairHidden = false
        }
        groundOrigin = panel.frame.origin
    }

    /// Back to the pinned action of the profile, or to automatic play.
    private func restorePlayback(_ now: Double) {
        guard !quietActive, perch == nil else { return }
        if let key = activeProfile.pinnedAction, let action = PetAction(rawValue:key), view.animated {
            view.player.returnToIdle(at:now)
            play(action,repeating:true)
        } else if view.player.repeating {
            view.player.returnToIdle(at:now)
            autoSince=now
        }
    }

    // MARK: Daily rhythm and hand-offs to manual, work, reminder and music playback
    private var daily = DailySchedule()
    private var manualOutfitNight: Date?
    private var routineEnd = 0.0, settleUntil = 0.0, nextDeviceCheck = 0.0
    private var suspendedRoutine: InterruptedRitual?
    private var routinePreview = false
    private var battery: MacBattery?
    private var pendingPower: MacBattery.Change?
    private var nextPowerMessage = 0.0
    private var deferredGesture: (action:PetAction, expires:Double)?
    private var routineDate: Date { library.life.routineDate(Date()) }
    private var localHour: Int { Calendar.current.component(.hour,from:routineDate) }
    private var currentRoutine: Routine? { view.lifeScene.routine }
    private var lifeContext: LifeContext {
        let tasks = library.codex.activities
        return LifeContext(
            unavailable: !shownOnDesktop || quietActive || poseMode || carried || view.isTracking,
            manual: (view.player.repeating && currentRoutine == nil && perch == nil && trip == nil)
                || (view.player.isDancing && !musicDancing),
            reminder: !shownTasks.isEmpty || (!hourlyMessage.isEmpty && codexBubble == nil && occasion != .chat),
            attention: tasks.contains { $0.event.needsAttention } || codexBubble?.event == .failed,
            music: musicDancing || (library.musicDance && lastMusicPlaying && !musicSuppressedUntilPause),
            work: tasks.contains { !$0.event.finished } || codexBubble != nil)
    }

    private func previewRoutine(_ task: Routine) {
        guard library.life.routine, view.imported == nil, trip == nil, lifeContext.owner == .routine else {
            library.life.currentActivity = "请先切回内置音羽，待自动播放空闲时再体验"
            return
        }
        endRoutine(resume:false)
        guard trip == nil else { return }
        startRoutine(task,now:ProcessInfo.processInfo.systemUptime,preview:true)
    }

    private func startRoutine(_ task: Routine, now: Double, remaining: Double? = nil, preview: Bool = false) {
        routinePreview = preview
        routineEnd = now + (preview ? min(15,task.duration) : remaining ?? task.duration)
        view.lifeScene.routine = task
        library.life.currentActivity = "音羽正在" + task.rawValue
        autoSince = now
        switch task {
        case .read where library.perch && startPerch(now): break
        case .read, .lunch, .coffee, .nap, .sleep: play(.sit,repeating:true)
        case .wake:
            if library.greetings { announce("早安！一起伸个懒腰吧。",action:nil,seconds:5) }
            if let action = PetAction(rawValue:"Arm_Stretching") { play(action) }
        case .pajamas: play(.hair)
        case .play:
            let options = ["Throwing_Dice","Guitar_Playing","CoinToss","Crouch_Idle_02_Looking_Around","Texting"]
            if let action = options.compactMap(PetAction.init(rawValue:)).randomElement() { play(action) }
        }
        updateNightwear()
    }

    private func updateNightwear() {
        guard view.imported == nil, !musicDancing, preMusicOutfit == nil else { return }
        let night = Routine.nightStart(routineDate)
        let enabled = library.life.routine && !poseMode &&
            (routinePreview ? currentRoutine == .sleep || currentRoutine == .pajamas :
                 night != nil && night != manualOutfitNight && lifeContext.owner != .manual)
        guard view.nightwear != enabled else { return }
        let p = activeProfile
        view.dress(enabled ? Nightwear.outfit(p.outfit) : p.outfit,items:library.wardrobe(p.id),pajamas:enabled)
    }

    private func endRoutine(resume: Bool, descend: Bool = true) {
        if !resume { suspendedRoutine = nil }
        guard let task = currentRoutine else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if resume && !routinePreview {
            suspendedRoutine = InterruptedRitual(task:task,remaining:routineEnd-now,hour:localHour,expires:now+900)
        }
        view.lifeScene.routine = nil
        routinePreview = false
        library.life.currentActivity = ""
        if descend, let current = trip, case .hopUp(let window,let offset) = current.kind {
            trip = nil
            perch = (window,offset,now,nil)
        }
        if descend && perch != nil { leavePerch() }
        else if task.seated && view.player.action == .sit && trip == nil { view.player.returnToIdle(at:now) }
        autoSince = now
        settleUntil = now + (task == .sleep || task == .nap ? 1.2 : 0.55)
    }

    private func yieldToNotice() {
        endRoutine(resume:true)
        if perch != nil { leavePerch() }
        if musicDancing {
            musicDancing = false
            endMusicOutfitAndHeadphones()
            view.player.returnToIdle(at:ProcessInfo.processInfo.systemUptime)
        }
    }

    private func checkLife(_ now: Double) {
        let prefs = library.life
        if session.available { prefs.refresh() }
        if !prefs.airPods { view.connectedHeadphones = false }
        if !prefs.battery { battery = nil; pendingPower = nil }
        view.lifeScene.tired = battery?.tired == true
        let (sky,wind) = prefs.conditions()
        view.lifeScene.sky = sky
        view.lifeScene.wind = wind
        if focusEnd != nil { return }
        let owner = lifeContext.owner
        if owner == .routine && currentRoutine == nil && !prefs.currentActivity.isEmpty {
            prefs.currentActivity = ""
        }
        if prefs.simulation != nil && currentRoutine != nil { endRoutine(resume:true) }
        if prefs.simulation != nil && perch != nil { leavePerch() }
        if !prefs.routine || view.imported != nil {
            daily = DailySchedule()
            endRoutine(resume:false)
        } else if let task = currentRoutine {
            if owner == .work || owner == .attention || owner == .music {
                endRoutine(resume:true)
            } else if now >= routineEnd {
                if task == .sleep && !routinePreview && DailySchedule.period(localHour) == .sleep {
                    routineEnd = now + task.duration
                } else { endRoutine(resume:false) }
            } else if !routinePreview && task == .sleep && DailySchedule.period(localHour) != .sleep {
                endRoutine(resume:false)
            }
        }
        updateNightwear()
        guard owner == .routine, trip == nil, perch == nil, currentRoutine == nil,
              occasion == nil, now >= settleUntil, view.animated, view.player.action == nil else { return }
        if let change = pendingPower, now >= nextPowerMessage {
            pendingPower = nil
            nextPowerMessage = now + 30
            switch change {
            case .low: announce("电量有点低，我也犯困啦。",action:PetAction(rawValue:"Yawn"),seconds:5)
            case .restored: announce("接上电源啦，精神回来啦！",action:.jump,seconds:4)
            }
            return
        }
        guard prefs.routine, prefs.simulation == nil, view.imported == nil else { return }
        let hour = localHour
        if let paused = suspendedRoutine {
            suspendedRoutine = nil
            if paused.valid(now:now,hour:hour) {
                startRoutine(paused.task,now:now,remaining:paused.remaining)
                return
            }
        }
        if let task = daily.pick(hour:hour,idle:secondsSinceLastInput(),now:now) {
            if task == .pajamas && manualOutfitNight == Routine.nightStart(routineDate) { return }
            startRoutine(task,now:now)
        }
    }

    // MARK: Optional independent Codex companion

    private var codexBubble: CodexActivity?
    private func reactToCodex(_ card: CodexActivity, preview: String?) {
        guard shownOnDesktop, !quietActive, !poseMode, !carried, !view.isTracking, shownTasks.isEmpty else { return }
        let event = card.event
        if LifeContext.interruptsMusic(event) {
            yieldToNotice()
            if occasion == .chat || occasion == .click { clearTransient() }
        } else if !musicDancing && !event.finished {
            endRoutine(resume:true)
            if perch != nil { leavePerch() }
        }
        guard hourlyMessage.isEmpty || codexBubble != nil else { return }
        // Keep a request for attention visible while other sessions are making ordinary progress.
        if let active = codexBubble, active.id != card.id,
           active.event.needsAttention && !event.needsAttention && event != .failed { return }
        let canAnimate = view.animated && !view.player.repeating && !view.player.isDancing && trip == nil && perch == nil
        let sameReaction = codexBubble.map {
            $0.id == card.id && $0.turn == card.turn && $0.event == event
        } ?? false
        if !sameReaction {
            if canAnimate { play(event.action) }
            else if trip != nil { deferredGesture = (event.action, ProcessInfo.processInfo.systemUptime+2) }
        }
        if codexBubble != nil { clearTransient() }
        let line = card.thread == nil && card.title != "Codex" ? card.summary : (preview.map { "Codex · "+$0 } ?? event.line)
        codexBubble = card
        occasion = .notice
        hourlyMessage = line
        if canAnimate { speakingMood = event.mood }
        words.message = ""
        speech.enqueue(line,from:.hourly,within:preview == nil ? 2 : 3)
        armBubbleTimer(seconds:event.needsAttention ? 12 : (preview == nil ? 4 : 8))
        renderBubble()
    }
    private lazy var overlayFollower = CodexOverlayFollower(home:library.codex.config.file.deletingLastPathComponent())
    private func updateCodexOverlay(at now: Double) {
        guard library.codex.dock.canFollow(dragging:view.movedWindow), shownOnDesktop, !quietActive, !poseMode,
              let visible = panel.screen?.visibleFrame, let top = NSScreen.screens.first?.frame.maxY else { return }
        overlayFollower.tick(library.codex,pet:panel.frame,visible:visible,primaryTop:top,now:now)
    }

    private func openCodex(_ card: CodexActivity) {
        if let link = card.link {
            if !NSWorkspace.shared.open(link) { library.error = "无法打开 Codex 会话。" }
        } else if let url = NSWorkspace.shared.urlForApplication(toOpen:URL(string:"codex://threads/new")!) {
            NSWorkspace.shared.openApplication(at:url,configuration:.init())
        } else { library.error = "未找到 Codex 客户端。" }
    }
    private func addToolsMenu(to menu: NSMenu) {
        let sub = NSMenu(title:"音羽工具")
        sub.delegate = self
        menu.addItem(withTitle:sub.title,action:nil,keyEquivalent:"").submenu = sub
        populateTools(sub)
    }
    private func populateTools(_ menu: NSMenu) {
        menu.removeAllItems()
        let center = library.tools
        for tool in OtohaTool.allCases where center[tool].enabled {
            let row = menu.addItem(withTitle:tool.name+" · "+tool.label+"…",action:#selector(launchTool(_:)),keyEquivalent:"")
            row.representedObject = tool.id
            row.image = NSImage(systemSymbolName:tool.icon,accessibilityDescription:nil)
            row.target = self
        }
        if menu.numberOfItems > 0 { menu.addItem(.separator()) }
        let count = OtohaTool.allCases.filter { center[$0].enabled && center.pending($0) != nil }.count
        addMenuItem(count > 0 ? "工具设置 · \(count) 个更新…" : "工具设置…",action:#selector(toolSettings),to:menu)
        addMenuItem("检查工具更新…",action:#selector(checkToolUpdates),to:menu)
    }
    @objc private func launchTool(_ sender:NSMenuItem) {
        guard let id = sender.representedObject as? String, let tool = OtohaTool(rawValue:id) else { return }
        if library.tools[tool].installed == nil {
            openSettings(4)
            studio?.selectedTool = tool
        }
        else { library.tools.open(tool) }
    }
    @objc private func toolSettings() { openSettings(4) }
    @objc private func checkToolUpdates() { openSettings(4); library.tools.checkAll() }

    private func addCodexMenu(to menu: NSMenu) {
        let sub = NSMenu(title:"Codex 智能伙伴")
        sub.delegate = self
        let row = menu.addItem(withTitle:sub.title,action:nil,keyEquivalent:"")
        row.submenu = sub
        sub.addItem(withTitle:"设置…",action:#selector(codexSettings),keyEquivalent:"").target = self
    }
    private func populateCodexMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        let codex = library.codex
        let toggle = menu.addItem(withTitle:"接入 Codex",action:#selector(toggleCodex),keyEquivalent:"")
        toggle.target = self
        toggle.toolTip = "同步任务并预览回复，跟随浮栏，在本机安装 Codex 通知命令。"
        toggle.state = codex.enabled ? .on : .off
        if codex.enabled {
            addMenuItem(codex.overlayStatus == .permission ? "需要辅助功能权限…" : "重新对齐原生浮栏",
                        action:#selector(alignCodex),to:menu)
            addMenuItem(codex.paused ? "恢复接收" : "暂停接收",action:#selector(pauseCodex),to:menu)
            addMenuItem("新建 Codex 对话",action:#selector(newCodexThread),to:menu)
            if !codex.activities.isEmpty {
                menu.addItem(.separator())
                for card in codex.activities {
                    let item = menu.addItem(withTitle:card.summary,action:#selector(openActivity(_:)),keyEquivalent:"")
                    item.target = self; item.representedObject = card.id
                }
                addMenuItem("清空任务列表",action:#selector(clearCodex),to:menu)
            }
            menu.addItem(.separator())
        }
        addMenuItem("接入设置…",action:#selector(codexSettings),to:menu)
    }
    @objc private func toggleCodex() {
        let codex = library.codex
        codex.setEnabled(!codex.enabled)
        if codex.issue != nil { codexSettings() }
    }
    @objc private func alignCodex() {
        if library.codex.overlayStatus == .permission { codexSettings() }
        library.codex.realign = true
    }
    @objc private func codexSettings() {
        openSettings(2)
        studio?.generalPage = .codex
    }
    @objc private func newCodexThread() {
        guard !NSWorkspace.shared.open(URL(string:"codex://threads/new")!) else { return }
        let alert = NSAlert()
        alert.messageText = "无法新建会话，请检查是否已安装 Codex。"
        alert.runModal()
    }
    @objc private func clearCodex() { library.codex.perform(.clear) }
    @objc private func pauseCodex() { library.codex.perform(library.codex.paused ? .resume : .pause) }
    @objc private func openActivity(_ item: NSMenuItem) {
        if let card = library.codex.activities.first(where:{ $0.id == item.representedObject as? String }) { openCodex(card) }
    }

    // MARK: Messages from other sources

    /// A one-off bubble: dropped to-dos, calendar events and `otoha://say`. It uses the
    /// speech cloud of companion lines; pending to-dos keep the reminder card and add the text to it.
    private func announce(_ text: String, action: PetAction?, seconds: Double) {
        guard shownOnDesktop, !quietActive else { return }
        if occasion != nil { clearTransient() }
        speech.cancel { $0 == .hourly }
        hourlyMessage = text
        armBubbleTimer(seconds:seconds)
        words.message = nil
        if shownTasks.isEmpty {
            occasion = .notice
            words.message = ""
            speech.enqueue(DialogueText.body(text),from:.hourly)
        }
        if let action, view.animated, !view.player.repeating, !view.player.isDancing { play(action) }
        renderBubble()
    }
    private func addDroppedTasks(_ text: String) {
        let marker = try? NSRegularExpression(pattern:"^\\s*(?:[-*•·]|\\d+(?:[)、]|\\.(?!\\d)))?\\s*(?:\\[[ xX]\\]\\s*)?")
        let titles = text.split(whereSeparator:\.isNewline).compactMap { raw -> String? in
            let line = String(raw)
            let range = NSRange(line.startIndex...,in:line)
            let stripped = marker?.stringByReplacingMatches(in:line,range:range,withTemplate:"") ?? line
            let title = stripped.trimmingCharacters(in:.whitespacesAndNewlines)
            return title.isEmpty ? nil : String(title.prefix(80))
        }.prefix(10)
        let added = titles.filter { library.set(PetTask(title:$0,due:nil)) }
        guard let first = added.first else { return }
        announce(added.count == 1 ? "记下啦：\(first)" : "记下 \(added.count) 条待办啦！",
                 action:PetAction(rawValue:"Agreeing"),seconds:6)
    }
}
