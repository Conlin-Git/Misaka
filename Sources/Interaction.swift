import Foundation
import CoreGraphics

/// Where a tap landed on the character. Points are view coordinates with y pointing up.
enum BodyPart: String {
    case head, hand, feet, body

    static func classify(_ p: CGPoint, head: CGPoint, neck: CGPoint, hands: [CGPoint], knees: [CGPoint], height: CGFloat) -> BodyPart {
        func distance(_ a: CGPoint) -> CGFloat { hypot(a.x-p.x,a.y-p.y) }
        if hands.contains(where: { distance($0) < height*0.06 }) { return .hand }
        if p.y > neck.y || distance(head) < height*0.07 { return .head }
        if let knee = knees.map(\.y).max(), p.y < knee { return .feet }
        return .body
    }
}

/// Frame rate for the pet window. Adaptive mode spends the top rate only while the body
/// moves; a fixed rate holds whenever the pet is on screen. Hidden pets always idle at 5 fps.
/// While the system saves energy (Low Power Mode, or a serious or critical thermal state)
/// the top rate is held to 30 fps.
struct FrameRatePolicy: Equatable {
    static let choices = [30,60,120]
    static let savingTop = 30
    var fixed = false
    var top = 60

    /// While the screen is locked, the displays sleep or the session is switched away, only reminders and timers need the clock.
    static let awayRate: Float = 1
    func rate(visible: Bool, moving: Bool, following: Bool, saving: Bool = false, away: Bool = false) -> Float {
        if away { return Self.awayRate }
        guard visible else { return 5 }
        let top = saving ? min(Self.savingTop,self.top) : self.top
        if fixed { return Float(top) }
        return Float(moving ? top : (following ? min(30,top) : 15))
    }

    /// Low Power Mode is on, or the Mac runs hot enough that the system asks apps to do less.
    static var systemSaving: Bool {
        let info = ProcessInfo.processInfo
        return info.isLowPowerModeEnabled || info.thermalState == .serious || info.thermalState == .critical
    }
}

/// Counts quick reversals while the pet is carried; enough of them make her dizzy.
struct ShakeMeter {
    private var last: (time: Double, point: CGPoint)?
    private var direction = (x: 0, y: 0)
    private var reversals = [Double]()

    mutating func reset() { last = nil; direction = (0,0); reversals.removeAll() }
    mutating func add(_ point: CGPoint, at time: Double) {
        defer { last = (time,point) }
        guard let last, time > last.time else { return }
        let dt = CGFloat(time-last.time)
        func turn(_ delta: CGFloat, _ previous: inout Int) {
            guard abs(delta) > 2, abs(delta)/dt > 450 else { return }
            let sign = delta > 0 ? 1 : -1
            if previous != 0 && sign != previous { reversals.append(time) }
            previous = sign
        }
        turn(point.x-last.point.x,&direction.x)
        turn(point.y-last.point.y,&direction.y)
        reversals.removeAll { time-$0 > 1.5 }
    }
    var dizzy: Bool { reversals.count >= 4 }
}

/// Input idleness from the window server. Long activity asks for a break, and a
/// return after five quiet minutes gets a greeting.
struct ActivityMonitor {
    static let awayThreshold = 300.0
    enum Event: Equatable { case returned(away: Double), sedentary }
    private(set) var activeSince: Double?
    private var awaySince: Double?

    mutating func reset(now: Double) { activeSince = now; awaySince = nil }
    /// `idle` is the time since the last keyboard or mouse input, `interval` the sitting limit.
    mutating func update(now: Double, idle: Double, interval: Double?) -> Event? {
        let lastInput = now-idle
        if idle >= Self.awayThreshold {
            if awaySince == nil { awaySince = lastInput }
            activeSince = nil
            return nil
        }
        if let awaySince {
            self.awaySince = nil
            activeSince = lastInput
            return .returned(away: max(0,lastInput-awaySince))
        }
        if activeSince == nil { activeSince = lastInput }
        if let interval, let start = activeSince, now-start >= interval {
            activeSince = now
            return .sedentary
        }
        return nil
    }
}

/// `otoha://` commands from scripts and other apps.
enum PetCommand: Equatable {
    case action(PetAction), auto, say(String, PetAction?)
    case codex(CodexCommand)
    case outfit(String), hide, show, togglePose, addTask(String), nextDance
    static let sayLimit = 120
    static let scheme = "otoha"
    /// Links written for the app's earlier name keep working.
    static let legacySchemes: Set<String> = ["misakapet"]
    static func accepts(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return scheme == Self.scheme || legacySchemes.contains(scheme)
    }

    static func parse(_ url: URL) -> PetCommand? {
        guard accepts(url), url.user == nil, url.port == nil else { return nil }
        switch url.host?.lowercased() {
        case "codex": return CodexCommand(url).map(PetCommand.codex)
        case "agent":
            guard case let .update(event,_,title)? = CodexCommand(url) else { return nil }
            return .codex(.update(event,nil,title ?? "外部任务"))
        case "hide" where url.path.isEmpty || url.path == "/": return .hide
        case "show" where url.path.isEmpty || url.path == "/": return .show
        case "pose" where url.path == "/toggle": return .togglePose
        case "dance" where url.path == "/next": return .nextDance
        case "outfit" where url.pathComponents.count == 2: return .outfit(url.lastPathComponent)
        case "task" where url.path == "/add":
            let query = URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems
            guard let title = query?.first(where:{ $0.name == "title" })?.value?.trimmingCharacters(in:.whitespacesAndNewlines),
                  !title.isEmpty else { return nil }
            return .addTask(String(title.prefix(240)))
        case "action":
            if url.pathComponents.count == 2, url.lastPathComponent.lowercased() == "auto" { return .auto }
            return PetAction.command(url).map(PetCommand.action)
        case "say":
            let query = URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems ?? []
            let path = url.pathComponents.dropFirst().joined(separator:"/")
            let raw = query.first { $0.name == "text" }?.value ?? path
            let text = String(raw.trimmingCharacters(in:.whitespacesAndNewlines).prefix(sayLimit))
            guard !text.isEmpty else { return nil }
            let action = query.first { $0.name == "action" }?.value.flatMap { name in
                PetAction.allCases.first { $0.rawValue.caseInsensitiveCompare(name) == .orderedSame || $0.title == name }
            }
            return .say(text,action)
        default: return nil
        }
    }
}

/// A trip of the pet window: a hop along an arc.
struct PetTrip {
    let from: CGPoint, to: CGPoint, start: Double, duration: Double, arc: CGFloat
    var direction: CGFloat { to.x >= from.x ? 1 : -1 }

    static func hop(from: CGPoint, to: CGPoint, start: Double, height: CGFloat) -> PetTrip {
        let span = hypot(to.x-from.x,to.y-from.y)
        return PetTrip(from:from,to:to,start:start,duration:min(1.1,max(0.55,Double(span)/900)),
                       arc:max(height,abs(to.y-from.y)*0.35+height*0.5))
    }
    func progress(at now: Double) -> Double { duration <= 0 ? 1 : min(1,max(0,(now-start)/duration)) }
    func point(at now: Double) -> CGPoint {
        let t = CGFloat(progress(at:now))
        return CGPoint(x:from.x+(to.x-from.x)*t, y:from.y+(to.y-from.y)*t+arc*4*t*(1-t))
    }
    func done(at now: Double) -> Bool { progress(at:now) >= 1 }
}

enum PetPerch {
    /// The window origin that stands the pet on the top edge of `window`, or nil when she would leave the screen.
    static func origin(on window: CGRect, pet: CGSize, feet: CGFloat, currentX: CGFloat, screen: CGRect) -> CGPoint? {
        guard window.width >= pet.width*0.8 else { return nil }
        let y = window.maxY-feet
        guard y+pet.height <= screen.maxY, y >= screen.minY else { return nil }
        let low = max(screen.minX,window.minX-pet.width*0.25), high = min(screen.maxX-pet.width,window.maxX-pet.width*0.75)
        guard high >= low else { return nil }
        return CGPoint(x:min(high,max(low,currentX)),y:y)
    }
}

/// Tracks whether a call or meeting is active. Enters immediately once a camera or microphone
/// starts, and waits a brief moment after it stops so switching audio devices does not break stillness.
struct CallQuietState {
    static let releaseDelay = 3.0
    private(set) var active = false
    private var quietSince: Double?

    mutating func update(detected: Bool, enabled: Bool, now: Double) -> Bool {
        guard enabled else {
            active = false
            quietSince = nil
            return false
        }
        if detected {
            active = true
            quietSince = nil
            return true
        }
        guard active else { return false }
        if let since = quietSince {
            if now - since >= Self.releaseDelay {
                active = false
                quietSince = nil
            }
        } else {
            quietSince = now
        }
        return active
    }
}

/// How the pet reacts when a chosen application is in the foreground.
enum AppRuleMode: String, Codable, CaseIterable, Equatable {
    case hide
    case quiet

    var title: String {
        switch self {
        case .hide: return "隐藏"
        case .quiet: return "安静"
        }
    }
}

/// A per-application distraction rule keyed by bundle identifier.
struct AppRule: Codable, Equatable, Identifiable {
    var id: String { bundleID }
    let bundleID: String
    var name: String
    var mode: AppRuleMode
}

/// Resolves whether the pet should be hidden or quiet based on display type, full-screen state,
/// active calls/meetings, and per-application rules.
struct DistractionPolicy: Equatable {
    struct Input: Equatable {
        var userHidden = false
        var isExternalDisplay = false
        var keepVisibleOnExternalDisplay = true
        var hideInFullScreen = true
        var fullScreenDetected = false
        var quietInCalls = true
        var inCall = false
        var frontAppRule: AppRuleMode? = nil
    }

    struct Result: Equatable {
        var hidden: Bool
        var quiet: Bool
        var hiddenByAutoRule: Bool
    }

    static func evaluate(_ input: Input) -> Result {
        let canAutoHide = !(input.isExternalDisplay && input.keepVisibleOnExternalDisplay)
        let hideForFullScreen = canAutoHide && input.hideInFullScreen && input.fullScreenDetected
        let hideForCall = canAutoHide && input.quietInCalls && input.inCall
        let hideForApp = canAutoHide && input.frontAppRule == .hide
        let autoHidden = hideForFullScreen || hideForCall || hideForApp
        let quiet = (input.quietInCalls && input.inCall) || input.frontAppRule == .quiet
        return Result(hidden: input.userHidden || autoHidden, quiet: quiet, hiddenByAutoRule: autoHidden)
    }
}

/// Shuffled non-repeating cycle over a pool of actions. Once every action in the pool
/// has been played, the bag refills and reshuffles without immediately repeating the last action.
struct ActionShuffleBag {
    private(set) var remaining: [PetAction] = []
    private(set) var last: PetAction?

    mutating func next(from pool: [PetAction]) -> PetAction? {
        guard !pool.isEmpty else {
            remaining.removeAll()
            return nil
        }
        let valid = Set(pool)
        remaining.removeAll { !valid.contains($0) }
        if remaining.isEmpty {
            remaining = pool.shuffled()
            if remaining.count > 1, remaining.last == last {
                remaining.swapAt(0, remaining.count - 1)
            }
        }
        guard let picked = remaining.popLast() else { return nil }
        last = picked
        return picked
    }

    mutating func reset() {
        remaining.removeAll()
        last = nil
    }
}
