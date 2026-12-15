import Foundation

struct DialogueGroup: Decodable {
    let id: String, scene: String, mood: String, lines: [String]
    let clipCues: [String:Double]?
    let period: String?, away: String?, action: String?, topic: String?, pinned: Bool?, delay: Double?
    let part: String?
}
struct DialogueLine {
    let group: DialogueGroup, text: String
    var id: String { DialogueText.key(text) }
    var spoken: String { DialogueText.body(text) }
}

final class DialogueBook {
    private let lines: [DialogueLine]
    private let defaults: UserDefaults
    private struct History: Codable {
        var used = [String:Set<String>]()
        var recent = [String]()
        var lastTopic: String?
    }
    private var rollover: (id:String, eligible:Set<String>)?
    private var history: History
    init(resources: URL, defaults: UserDefaults = .standard) throws {
        self.defaults = defaults
        let groups = try JSONDecoder().decode([DialogueGroup].self,from:Data(contentsOf:resources.appendingPathComponent("companion-lines.json")))
        lines = groups.flatMap { group in group.lines.map { DialogueLine(group:group,text:$0) } }
        history = defaults.data(forKey:"dialogueHistory").flatMap {try? JSONDecoder().decode(History.self,from:$0)} ?? History()
    }
    func pick(_ occasion: CompanionOccasion, action: PetAction? = nil, pinned: Bool = false,
              rapid: Bool = false, hour: Int, away: Double?) -> DialogueLine? {
        let scene = occasion.rawValue
        var pool = lines.filter { $0.group.scene == scene }
        if occasion == .click {
            let matched = pool.filter { $0.group.action != nil && $0.group.action == action?.rawValue }
            let held = pinned ? matched.filter { $0.group.pinned == true } : []
            if rapid { pool = pool.filter { $0.group.id == "click.repeat" } }
            else if !held.isEmpty { pool = held }
            else if !matched.isEmpty { pool = matched.filter { $0.group.pinned != true } }
            else { pool = pool.filter { $0.group.id == "click.any" } }
        } else {
            let period = (5..<11).contains(hour) ? "morning" : (hour>=18 || hour<5 ? "evening":"day")
            let length = away.map { $0 < 120 ? "short" : ($0 >= 1800 ? "long":"normal") }
            pool = pool.filter { ($0.group.period == nil || $0.group.period == period) && ($0.group.away == nil || $0.group.away == length) }
        }
        return choose(scene,pool,avoidTopic:occasion == .chat)
    }
    /// Lines of a reaction scene such as "touch", "carry" or "sedentary", optionally for one body part.
    func pick(scene: String, part: String? = nil) -> DialogueLine? {
        choose(scene,lines.filter { $0.group.scene == scene && (part == nil || $0.group.part == part) },avoidTopic:false)
    }
    private func choose(_ scene: String, _ pool: [DialogueLine], avoidTopic: Bool) -> DialogueLine? {
        guard !pool.isEmpty else { return nil }
        let used = history.used[scene] ?? []
        let fresh = pool.filter { !used.contains($0.id) }
        var choices = fresh.isEmpty ? pool : fresh
        if avoidTopic {
            let other = choices.filter { $0.group.topic != history.lastTopic }
            if !other.isEmpty { choices = other }
        }
        let varied = choices.filter { !history.recent.contains($0.id) }
        if !varied.isEmpty { choices = varied }
        else if let last = history.recent.last, choices.contains(where:{$0.id != last}) { choices.removeAll { $0.id == last } }
        let selected = choices.randomElement()
        if fresh.isEmpty, let selected { rollover = (selected.id,Set(pool.map(\.id))) }
        else { rollover = nil }
        return selected
    }
    // An unseen/obstructed bubble does not spend a line from the shuffle bag.
    func displayed(_ line: DialogueLine) {
        let group = line.group
        var used = history.used[group.scene] ?? []
        if let rollover, rollover.id == line.id { used.subtract(rollover.eligible) }
        rollover = nil
        used.insert(line.id)
        history.used[group.scene] = used
        history.recent = Array((history.recent+[line.id]).suffix(5))
        if let topic = group.topic { history.lastTopic = topic }
        if let data = try? JSONEncoder().encode(history) { defaults.set(data,forKey:"dialogueHistory") }
    }
}

struct ClickRhythm {
    private var taps = [Double]()
    private var cooldownUntil = 0.0
    enum Response { case first, rapid, quiet }
    mutating func tap(at now: Double) -> Response {
        guard now >= cooldownUntil else { return .quiet }
        taps.removeAll { now-$0 > 2 }
        taps.append(now)
        if taps.count >= 3 { taps.removeAll(); cooldownUntil = now+8; return .rapid }
        return taps.count == 1 ? .first : .quiet
    }
}
