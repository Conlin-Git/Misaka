import Foundation

final class PetSpeech {
    enum Source: Equatable { case task(String), welcome, chat, click, hourly }
    static let taskIntro = "叮，音羽提醒您！"
    private struct Line {
        let text: String, source: Source, key: String?
        let limit: Double?
    }
    private let scores: [String:TextScore]
    private var queue = [Line]()
    private var current: Line?
    private var score = TextScore(""), start = 0.0
    private var rate = 1.0
    private var didStart = false, previousCount = -1
    private(set) var opening = 0.0
    var speaking: Bool { current != nil }
    var progressed: ((Source,String)->Void)?
    var completed: ((Source)->Void)?

    init(resources: URL = Bundle.main.resourceURL ?? Bundle.main.bundleURL) {
        let directory = resources.appendingPathComponent("Dialogue")
        scores = (try? JSONDecoder().decode([String:TextScore].self,from:Data(contentsOf:directory.appendingPathComponent("scores.json")))) ?? [:]
    }
    func enqueue(_ text: String, from source: Source, key: String? = nil, within limit:Double? = nil) {
        queue.append(Line(text:text,source:source,key:key,limit:limit))
        startNext()
    }
    func cancel(where matches: (Source) -> Bool) {
        queue.removeAll { matches($0.source) }
        if let current, matches(current.source) { reset(); startNext() }
    }
    private func reset() {
        current = nil; didStart = false; opening = 0; previousCount = -1
    }
    private func startNext() {
        guard current == nil, !queue.isEmpty else { return }
        let line = queue.removeFirst()
        current = line
        let now = ProcessInfo.processInfo.systemUptime
        start = now
        score = line.key.flatMap { scores[$0] } ?? TextScore(line.text)
        rate = line.limit.map { max(1,score.duration/max(0.1,$0)) } ?? 1
    }
    func tick(at now: Double) {
        guard let line = current else { return }
        guard now >= start else { return }
        if !didStart { didStart = true; start = now }
        let elapsed = (now-start)*rate
        let frame = score.frame(at:elapsed)
        opening = frame.opening
        if frame.count != previousCount {
            previousCount = frame.count
            progressed?(line.source,String(line.text.prefix(frame.count)))
        }
        if elapsed >= score.duration {
            reset()
            completed?(line.source)
            startNext()
        }
    }
}
