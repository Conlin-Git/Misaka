import Foundation

// A hook must never approve, veto or prolong a turn. Only forward typed metadata.
// Ignore prompt, tool input/output, transcript paths and assistant text.
struct Hook: Decodable {
    let hook_event_name: String
    let session_id: UUID
    let turn_id: UUID?
    let agent_id: String?
}

let input = FileHandle.standardInput.readDataToEndOfFile()
if let hook = try? JSONDecoder().decode(Hook.self,from:input), hook.agent_id == nil {
    var info = ["event":hook.hook_event_name, "thread":hook.session_id.uuidString.lowercased()]
    info["turn"] = hook.turn_id?.uuidString.lowercased()
    DistributedNotificationCenter.default().postNotificationName(
        .init("local.misaka.desktop-pet.codex"),object:nil,userInfo:info,deliverImmediately:true)
}
