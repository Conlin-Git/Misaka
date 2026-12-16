import AppKit
import ApplicationServices
import SQLite3

/// Codex draws its task tray and Quick Chat controls in a transparent dialog.
/// Its saved point is the top left of the avatar slot, even in bar-only mode.
enum CodexDock: String, CaseIterable {
    case off, side, feet
    var title: String {
        switch self {
        case .off: return "关闭"
        case .side: return "人物侧边"
        case .feet: return "人物脚下"
        }
    }

    /// A pause with the mouse still down is not a drop.
    func canFollow(dragging: Bool) -> Bool {
        self == .side || (self == .feet && !dragging)
    }

    /// Convert AppKit (bottom left) to Accessibility (top left) in screen points.
    /// Side mode reserves the avatar and its controls. In bar-only mode the
    /// 40 pt row starts at the anchor, with no 121 pt sprite or 6 pt gap.
    func target(pet: CGRect, visible: CGRect, primaryTop: CGFloat) -> CGPoint? {
        guard self != .off, visible.width > 380, visible.height > 200 else { return nil }
        let side = pet.midX + 240 < visible.maxX - 180 ? 240.0 : -240.0
        let x = pet.midX + (self == .side ? side : 0)
        let margin: CGFloat = self == .side ? 180 : 66
        let height: CGFloat = self == .side ? 167 : 40
        let center = max(visible.minX+margin,min(visible.maxX-margin,x))
        let bottom = self == .side ? pet.midY - 82 : pet.minY + pet.height*0.085 - 12 - height
        let y = max(visible.minY+6,min(visible.maxY-height-6,bottom))
        return CGPoint(x:round(center-56),y:round(primaryTop-y-height))
    }
}

struct CodexAnchor: Decodable {
    struct Display: Decodable {
        let x,y,width,height: CGFloat
        var frame: CGRect { CGRect(x:x,y:y,width:width,height:height) }
    }
    let x,y: CGFloat
    let displayBounds: Display
    var point: CGPoint { CGPoint(x:x,y:y) }

    /// Only read the global open flag and geometry. Never modify Codex storage.
    static func read(_ file: URL) -> Self? {
        var db: OpaquePointer?, statement: OpaquePointer?
        defer { sqlite3_finalize(statement); sqlite3_close(db) }
        let sql = """
        SELECT value FROM settings WHERE scope='global' AND key='electron-avatar-overlay-bounds'
        AND EXISTS (SELECT 1 FROM settings WHERE scope='global'
        AND key='electron-avatar-overlay-open' AND value='true')
        """
        guard sqlite3_open_v2(file.path,&db,SQLITE_OPEN_READONLY,nil) == SQLITE_OK,
              sqlite3_prepare_v2(db,sql,-1,&statement,nil) == SQLITE_OK,
              sqlite3_step(statement) == SQLITE_ROW, let bytes = sqlite3_column_blob(statement,0),
              let value = try? JSONDecoder().decode(Self.self,from:Data(bytes:bytes,count:Int(sqlite3_column_bytes(statement,0)))),
              value.displayBounds.frame.contains(value.point) else { return nil }
        return value
    }

    /// Multi-display builds use a display-sized surface. With one display, the
    /// draw surface can extend well beyond both vertical edges of the display.
    func accepts(_ frame: CGRect) -> Bool {
        let display = displayBounds.frame
        return frame == display || (frame.height > display.height*1.5 &&
            frame.height < display.height*2.5 && frame.width >= 356 && frame.contains(point))
    }
    func origin(of frame: CGRect, for target: CGPoint) -> CGPoint {
        CGPoint(x:frame.minX+target.x-x,y:frame.minY+target.y-y)
    }
}

/// The worker owns all AX references. No synchronous IPC on the animation thread.
final class CodexOverlayWorker {
    enum Status: Equatable {
        case off, permission, missing, unmatched, attached, rejected
        var message: String {
            switch self {
            case .off: return ""
            case .permission: return "请在系统设置的「隐私与安全性 → 辅助功能」中允许汐见音羽。"
            case .missing: return "等待 Codex 打开桌面智能伙伴。"
            case .unmatched: return "未能唯一识别原生浮栏，已跳过移动。"
            case .attached: return "原生任务条和工具栏已跟随人物。"
            case .rejected: return "Codex 未接受移动，请重新对齐。"
            }
        }
    }
    private struct Link {
        let window: AXUIElement
        let anchor: CodexAnchor
        let frame: CGRect
        var lastOrigin: CGPoint
        var lastMove: TimeInterval
    }
    private var link: Link?
    private let file: URL
    init(home: URL) { file = home.appendingPathComponent(".codex-global-state.sqlite") }

    private func attribute(_ window: AXUIElement, _ key: String) -> CFTypeRef? {
        var result: CFTypeRef?
        AXUIElementCopyAttributeValue(window,key as CFString,&result)
        return result
    }
    private func frame(_ window: AXUIElement) -> CGRect? {
        var p = CGPoint.zero, size = CGSize.zero
        guard let position = attribute(window,kAXPositionAttribute), CFGetTypeID(position) == AXValueGetTypeID(),
              let dimensions = attribute(window,kAXSizeAttribute), CFGetTypeID(dimensions) == AXValueGetTypeID(),
              AXValueGetValue(position as! AXValue,.cgPoint,&p),
              AXValueGetValue(dimensions as! AXValue,.cgSize,&size) else { return nil }
        return CGRect(origin:p,size:size)
    }
    private func find(_ anchor: CodexAnchor) -> Link? {
        let clients = NSRunningApplication.runningApplications(withBundleIdentifier:"com.openai.codex")
        guard clients.count == 1, let client = clients.first,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],kCGNullWindowID) as? [[String:Any]] else { return nil }
        let surfaces = list.compactMap { item -> CGRect? in
            guard item[kCGWindowOwnerPID as String] as? Int32 == client.processIdentifier,
                  item[kCGWindowLayer as String] as? Int == Int(NSWindow.Level.floating.rawValue),
                  let bounds = item[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation:bounds), anchor.accepts(rect) else { return nil }
            return rect
        }
        guard surfaces.count == 1, let surface = surfaces.first else { return nil }
        let app = AXUIElementCreateApplication(client.processIdentifier)
        AXUIElementSetMessagingTimeout(app,0.15)
        guard let windows = attribute(app,kAXWindowsAttribute) as? [AXUIElement] else { return nil }
        let matches = windows.filter { w in
            attribute(w,kAXSubroleAttribute) as? String == kAXDialogSubrole && frame(w) == surface
        }
        guard matches.count == 1, let window = matches.first else { return nil }
        AXUIElementSetMessagingTimeout(window,0.12)
        return Link(window:window,anchor:anchor,frame:surface,lastOrigin:surface.origin,lastMove:0)
    }

    func move(to target: CGPoint, verify: Bool, request: Progress) -> Status {
        guard AXIsProcessTrusted() else { link = nil; return .permission }
        let now = ProcessInfo.processInfo.systemUptime
        // While being moved Codex offsets the entire window. After ~100ms of
        // rest it consumes that delta and resets the surface around its new anchor.
        if let last = link, verify || now-last.lastMove > 0.1 || frame(last.window)?.origin != last.lastOrigin { link = nil }
        if link == nil {
            guard let anchor = CodexAnchor.read(file) else { return .missing }
            guard let found = find(anchor) else { return .unmatched }
            link = found
        }
        guard var live = link else { return .unmatched }
        var origin = live.anchor.origin(of:live.frame,for:target)
        if origin == live.lastOrigin { return .attached }
        if verify { return .rejected }
        // Looking up the dialog can take several AX round trips. A new drag
        // may already have started while this worker was resolving the window.
        guard !request.isCancelled else { return .off }
        guard let value = AXValueCreate(.cgPoint,&origin),
              AXUIElementSetAttributeValue(live.window,kAXPositionAttribute as CFString,value) == .success else {
            link = nil
            return .rejected
        }
        live.lastOrigin = origin
        live.lastMove = now
        link = live
        return .attached
    }
}

/// Side mode tracks continuously. The feet tray gets a single settled target:
/// moving its transparent surface again during Codex's relayout causes a bounce.
final class CodexOverlayFollower {
    private let queue = DispatchQueue(label:"otoha.codex.overlay",qos:.userInitiated)
    typealias Move = (CGPoint, Bool, Progress) -> CodexOverlayWorker.Status
    private let move: Move
    private var candidate: CGPoint?
    private var stableAfter = 0.0
    private var last: CGPoint?
    private var pending: Progress?
    private var nextMove = 0.0
    private var nextCheck = 0.0
    private var sentAt = 0.0
    private var verify = false
    private var corrected = false
    init(home: URL) { move = CodexOverlayWorker(home:home).move }
    init(move: @escaping Move) { self.move = move }

    /// Discard the previous drop's lookup or delayed verification. The next
    /// eligible tick always aligns, even when dropped back on the same point.
    func cancelPending() {
        pending?.cancel()
        pending = nil
        candidate = nil
        last = nil
        verify = false
        nextMove = 0
        nextCheck = 0
    }

    func tick(_ codex: CodexCompanion, pet: CGRect, visible: CGRect, primaryTop: CGFloat, now: Double) {
        if codex.realign {
            cancelPending()
            codex.realign = false
        }
        guard pending == nil else { return }
        guard let target = codex.dock.target(pet:pet,visible:visible,primaryTop:primaryTop) else {
            cancelPending()
            return
        }
        let dock = codex.dock
        if dock == .feet {
            // mouseUp, screen change and the final resize can span several frames.
            // Never write intermediate points or chase a one-point rounding change.
            if let last, abs(last.x-target.x) <= 1, abs(last.y-target.y) <= 1,
               codex.overlayStatus == .attached {
                candidate = nil
                return
            }
            if candidate != target {
                candidate = target
                stableAfter = now + 0.12
                return
            }
            guard now >= stableAfter else { return }
        }
        let changed = target != last
        let checking = !changed && verify
        if changed {
            guard now >= nextMove else { return }
            corrected = false
        } else if checking {
            guard now-sentAt > 0.35 else { return }
        } else {
            guard codex.overlayStatus != .attached, now >= nextCheck else { return }
        }
        last = target
        nextMove = now + 1.0/30
        nextCheck = now + 3
        let request = Progress(totalUnitCount:1)
        pending = request
        queue.async { [self] in
            guard !request.isCancelled else { return }
            let result = move(target,checking,request)
            DispatchQueue.main.async { [self] in
                guard pending === request else { return }
                pending = nil
                guard codex.dock == dock else { last = nil; return }
                sentAt = ProcessInfo.processInfo.systemUptime
                verify = dock == .side && !checking && result == .attached
                if checking && !corrected && (result == .rejected || result == .unmatched) {
                    corrected = true
                    verify = false
                    nextCheck = 0
                } else if result == .rejected {
                    // Avoid repeatedly nudging an edge-clamped window. A new
                    // target or an explicit alignment will retry immediately.
                    nextCheck = .infinity
                }
                if codex.overlayStatus != result { codex.overlayStatus = result }
            }
        }
    }
}
