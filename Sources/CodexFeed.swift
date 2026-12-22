import Foundation
import SQLite3

/// Local desktop turns only. Never open a rollout or select user input, reasoning or tool results.
/// These are private Codex schemas. Fail closed on incompatible versions, leaving Hooks usable.
struct CodexFeed {
    struct Update {
        let thread, turn: UUID
        let event: CodexEvent
        let preview: String?
        let newMessage: Bool
        /// When the latest reply of the turn was completed.
        var replied: Date?
    }
    private struct Cursor: Equatable {
        let turn: UUID
        let event: CodexEvent
        let ordinal: Int64
    }
    private struct Stamp: Equatable {
        let inode: ino_t, size: off_t
        let seconds: Int, nanos: Int
        init?(_ path: String) {
            var info = stat()
            guard stat(path,&info) == 0 else { return nil }
            inode = info.st_ino
            size = info.st_size
            seconds = info.st_mtimespec.tv_sec
            nanos = info.st_mtimespec.tv_nsec
        }
    }
    private var directoryStamp: Stamp?
    private var databases: (URL,URL)?
    private var snapshot: [Stamp?]?
    private var nextTransition = Date.distantFuture

    private mutating func locateDatabases() -> (URL,URL)? {
        let stamp = Stamp(home.path)
        if stamp == directoryStamp { return databases }
        guard let files = try? FileManager.default.contentsOfDirectory(atPath:home.path) else { return nil }
        func latest(_ prefix: String) -> URL? {
            let versions = files.compactMap { name -> Int? in
                guard name.hasPrefix(prefix), name.hasSuffix(".sqlite") else { return nil }
                let number = name.dropFirst(prefix.count).dropLast(7)
                guard let value = Int(number), value >= 0, String(value) == number else { return nil }
                return value
            }
            return versions.max().map { home.appendingPathComponent(prefix + String($0) + ".sqlite") }
        }
        directoryStamp = stamp
        guard let history = latest("thread_history_"), let state = latest("state_") else {
            databases = nil
            return nil
        }
        if history != databases?.0 || state != databases?.1 { snapshot = nil }
        databases = (history,state)
        return databases
    }

    private var seen = [UUID:Cursor]()
    private let sinceMS: Int64
    private var since: Int64 { sinceMS/1000 }
    private let home: URL
    private let previews: Bool

    init(home: URL, previews: Bool, now: Date = Date()) {
        self.home = home
        self.previews = previews
        sinceMS = Int64(now.timeIntervalSince1970*1000)
    }

    static func excerpt(_ raw: String) -> String? {
        let text = raw.components(separatedBy:.controlCharacters)
            .joined(separator:" ").split(whereSeparator:{ $0.isWhitespace }).joined(separator:" ")
            .replacingOccurrences(of:#"\[([^\]]+)\]\([^)]+\)"#,with:"$1",options:.regularExpression)
            .trimmingCharacters(in:CharacterSet(charactersIn:" #*-`"))
        guard !text.isEmpty else { return nil }
        return text.count > 56 ? String(text.prefix(55))+"…" : text
    }

    /// Read the latest turn of each recently active desktop thread using Codex's page indexes.
    /// A new reader can join ongoing work, but never replays earlier replies or completed turns.
    mutating func poll(now: Date = Date()) -> [Update]? {
        var db: OpaquePointer?, attach: OpaquePointer?, query: OpaquePointer?
        defer { sqlite3_finalize(query); sqlite3_finalize(attach); sqlite3_close(db) }
        guard let (history,state) = locateDatabases() else { return nil }
        let files = [Stamp(history.path),Stamp(history.path+"-wal"),Stamp(state.path),Stamp(state.path+"-wal")]
        guard files[0] != nil, files[2] != nil else { snapshot = nil; return nil }
        // The start → working transition can happen without a database write.
        if snapshot == files && now < nextTransition { return [] }
        snapshot = nil
        var transition = Date.distantFuture
        guard sqlite3_open_v2(history.path,&db,SQLITE_OPEN_READONLY | SQLITE_OPEN_URI,nil) == SQLITE_OK,
              sqlite3_prepare_v2(db,"ATTACH DATABASE ? AS catalog",-1,&attach,nil) == SQLITE_OK,
              sqlite3_bind_text(attach,1,state.absoluteString+"?mode=ro",-1,unsafeBitCast(-1,to:sqlite3_destructor_type.self)) == SQLITE_OK,
              sqlite3_step(attach) == SQLITE_DONE else { return nil }
        let sql = """
        WITH recent AS MATERIALIZED (
            SELECT id FROM catalog.threads WHERE archived=0 AND source='vscode'
            ORDER BY updated_at_ms DESC LIMIT 24
        )
        SELECT t.thread_id,t.turn_id,t.status,t.started_at,t.completed_at,
               m.rollout_ordinal,m.completed_at_ms,
               json_array_length(m.item_json,'$.questions'), json_extract(m.item_json,'$.delivery'),
               json_extract(m.item_json,'$.phase'),
               CASE WHEN ?1 AND m.completed_at_ms >= ?2 THEN
                 substr(coalesce(json_extract(m.item_json,'$.questions[0].title'),json_extract(m.item_json,'$.text')),1,320)
               END
        FROM recent CROSS JOIN thread_turns t ON t.rowid=(
            SELECT rowid FROM thread_turns WHERE thread_id=recent.id ORDER BY rollout_ordinal DESC LIMIT 1
        )
        LEFT JOIN thread_items m ON m.rowid=(
            SELECT rowid FROM thread_items WHERE thread_id=t.thread_id AND turn_id=t.turn_id
            AND item_type IN ('agentMessage','userMessage') AND completed_at_ms IS NOT NULL
            ORDER BY rollout_ordinal DESC LIMIT 1
        ) AND m.item_type='agentMessage'
        WHERE t.first_user_item_id IS NOT NULL AND
              ((t.status='inProgress' AND t.started_at>=?3) OR t.completed_at>=?4)
        ORDER BY t.started_at
        """
        guard sqlite3_prepare_v2(db,sql,-1,&query,nil) == SQLITE_OK else { return nil }
        sqlite3_bind_int(query,1,previews ? 1 : 0)
        sqlite3_bind_int64(query,2,sinceMS)
        sqlite3_bind_int64(query,3,since-7200)
        sqlite3_bind_int64(query,4,max(since,Int64(now.timeIntervalSince1970)-120))
        func string(_ index: Int32) -> String? {
            sqlite3_column_text(query,index).map { String(cString:$0) }
        }
        var changes = [Update](), next = [UUID:Cursor]()
        var result = sqlite3_step(query)
        while result == SQLITE_ROW {
            defer { result = sqlite3_step(query) }
            guard let thread = string(0).flatMap(UUID.init(uuidString:)),
                  let turn = string(1).flatMap(UUID.init(uuidString:)) else { continue }
            let previous = seen[thread]
            let fresh = sqlite3_column_int64(query,6) >= sinceMS
            let ordinal = sqlite3_column_int64(query,5)
            let event: CodexEvent
            switch string(2) {
            case "inProgress":
                if fresh && sqlite3_column_int(query,7)>0 { event = .question }
                else if fresh && string(8) == "async" { event = .review }
                else if ordinal == 0 && sqlite3_column_int64(query,3) >= since &&
                    now.timeIntervalSince1970 - Double(sqlite3_column_int64(query,3)) < 5 &&
                    (previous?.turn != turn || previous?.event == .start) { event = .start }
                else { event = .working }
            case "completed": event = .done
            case "failed": event = .failed
            case "interrupted": event = .interrupted
            default: continue
            }
            if event == .start {
                transition = min(transition,Date(timeIntervalSince1970:Double(sqlite3_column_int64(query,3))+5))
            }
            let cursor = Cursor(turn:turn,event:event,ordinal:ordinal)
            next[thread] = cursor
            guard cursor != previous else { continue }
            if event.finished && previous?.turn != turn && sqlite3_column_int64(query,4) <= since && !fresh { continue }
            let message = fresh && (event == .done ? string(9) == "final_answer" :
                !event.finished && (string(9) == "commentary" || string(8) == "async"))
            if !message && previous?.turn == turn && previous?.event == event { continue }
            changes.append(Update(thread:thread,turn:turn,event:event,
                                  preview:message ? string(10).flatMap(Self.excerpt) : nil,newMessage:message,
                                  replied:message ? Date(timeIntervalSince1970:Double(sqlite3_column_int64(query,6))/1000) : nil))
        }
        guard result == SQLITE_DONE else { return nil }
        snapshot = files
        nextTransition = transition
        seen = next
        return changes
    }
}
