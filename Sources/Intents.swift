import AppIntents
import Foundation

// Actions for the Shortcuts app. Each one runs the same command as the matching `otoha://` link.
// Tools/build.sh extracts their metadata (Metadata.appintents) so Shortcuts can list them.

/// One action of the library, chosen from a list in Shortcuts.
struct OtohaActionEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "音羽动作"
    static var defaultQuery = OtohaActionQuery()
    let id: String
    var displayRepresentation: DisplayRepresentation {
        let action = PetAction(rawValue:id)
        return DisplayRepresentation(title:"\(action?.title ?? id)",subtitle:"\(action?.category.title ?? "")")
    }
    init(_ action: PetAction) { id = action.rawValue }
}

struct OtohaActionQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [OtohaActionEntity] {
        identifiers.compactMap(PetAction.init(rawValue:)).map(OtohaActionEntity.init)
    }
    func entities(matching string: String) async throws -> [OtohaActionEntity] {
        PetAction.groups(matching:string,category:nil).flatMap(\.actions).map(OtohaActionEntity.init)
    }
    func suggestedEntities() async throws -> [OtohaActionEntity] {
        PetAction.grouped.flatMap(\.actions).map(OtohaActionEntity.init)
    }
}

/// Hands commands from Shortcuts to the app, which sets `handler` as it launches; earlier commands wait for it.
@MainActor enum IntentCommands {
    private static var waiting: [PetCommand] = []
    static var handler: ((PetCommand) -> Void)? {
        didSet {
            guard let handler else { return }
            let queued = waiting
            waiting = []
            queued.forEach(handler)
        }
    }
    static func send(_ command: PetCommand) {
        if let handler { handler(command) } else { waiting.append(command) }
    }
}
@MainActor private func deliver(_ command: PetCommand) throws { IntentCommands.send(command) }

struct PlayOtohaActionIntent: AppIntent {
    static var title: LocalizedStringResource = "让音羽播放动作"
    static var description = IntentDescription("让桌面上的音羽固定播放一个动作，直到恢复自动播放。")
    @Parameter(title:"动作") var action: OtohaActionEntity
    static var parameterSummary: some ParameterSummary { Summary("让音羽播放\(\.$action)") }

    @MainActor func perform() async throws -> some IntentResult {
        guard let chosen = PetAction(rawValue:action.id) else { throw PetError("找不到这个动作：\(action.id)") }
        try deliver(.action(chosen))
        return .result()
    }
}

struct ResumeOtohaIntent: AppIntent {
    static var title: LocalizedStringResource = "恢复音羽自动播放"
    static var description = IntentDescription("取消固定播放，音羽回到每 15 秒从桌面轮播里挑一个动作。")

    @MainActor func perform() async throws -> some IntentResult {
        try deliver(.auto)
        return .result()
    }
}

struct SayOtohaIntent: AppIntent {
    static var title: LocalizedStringResource = "让音羽说一句话"
    static var description = IntentDescription("在音羽旁边的气泡里说一句话，最多 120 个字，可同时做一个动作。")
    @Parameter(title:"内容") var text: String
    @Parameter(title:"动作") var action: OtohaActionEntity?
    static var parameterSummary: some ParameterSummary { Summary("让音羽说\(\.$text)") { \.$action } }

    @MainActor func perform() async throws -> some IntentResult {
        let line = String(text.trimmingCharacters(in:.whitespacesAndNewlines).prefix(PetCommand.sayLimit))
        guard !line.isEmpty else { throw PetError("要说的话是空的。") }
        try deliver(.say(line,action.flatMap { PetAction(rawValue:$0.id) }))
        return .result()
    }
}

enum OtohaVisibility: String, AppEnum {
    case show, hide, toggle
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "显示方式"
    static var caseDisplayRepresentations: [OtohaVisibility:DisplayRepresentation] = [
        .show:"显示", .hide:"隐藏", .toggle:"切换显示或隐藏"
    ]
}

struct ShowOtohaIntent: AppIntent {
    static var title: LocalizedStringResource = "显示或隐藏音羽"
    static var description = IntentDescription("显示或隐藏桌面上的音羽，和菜单栏里的「隐藏桌宠」相同。")
    @Parameter(title:"操作",default:.toggle) var mode: OtohaVisibility
    static var parameterSummary: some ParameterSummary { Summary("\(\.$mode)音羽") }

    @MainActor func perform() async throws -> some IntentResult {
        switch mode {
        case .show: try deliver(.visibility(true))
        case .hide: try deliver(.visibility(false))
        case .toggle: try deliver(.visibility(nil))
        }
        return .result()
    }
}
