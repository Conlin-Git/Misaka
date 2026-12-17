import SwiftUI

// The tail points back towards the pet. Frames use AppKit screen coordinates.
enum BubbleTail { case left, right, top, bottom }

struct BubblePlacement {
    let frame: CGRect
    let tail: BubbleTail

    static func fit(size: CGSize, pet: CGRect, head: CGPoint, screen: CGRect, obstacles: [CGRect]? = nil) -> Self? {
        let safe = screen.insetBy(dx:6,dy:6)
        guard size.width > 0, size.height > 0, safe.width >= size.width, safe.height >= size.height else { return nil }
        let keepOut = (obstacles ?? [pet]).map { $0.insetBy(dx:-3,dy:-3) }
        let sides: [BubbleTail] = head.x >= safe.midX ? [.right,.left] : [.left,.right]
        for tail in sides + [.bottom,.top] {
            var x = min(safe.maxX-size.width,max(safe.minX,round(head.x-size.width/2)))
            var y = min(safe.maxY-size.height,max(safe.minY,round(head.y-size.height/2)))
            if tail == .left || tail == .right {
                let band = keepOut.filter { $0.maxY > y && $0.minY < y+size.height }
                if tail == .right {
                    x = min(safe.maxX-size.width,floor(min(head.x,band.map(\.minX).min() ?? head.x)-size.width))
                } else {
                    x = max(safe.minX,ceil(max(head.x,band.map(\.maxX).max() ?? head.x)))
                }
            } else {
                let band = keepOut.filter { $0.maxX > x && $0.minX < x+size.width }
                if tail == .bottom {
                    y = max(safe.minY,ceil(max(head.y,band.map(\.maxY).max() ?? head.y)))
                } else {
                    y = min(safe.maxY-size.height,floor(min(head.y,band.map(\.minY).min() ?? head.y)-size.height))
                }
            }
            let frame = CGRect(origin:CGPoint(x:x,y:y),size:size)
            if safe.contains(frame) { return Self(frame:frame,tail:tail) }
        }
        // No unobstructed side fits. Keep the reminder actionable inside the safe area.
        let left = head.x >= safe.midX
        let x = left ? safe.minX : safe.maxX-size.width
        let y = min(safe.maxY-size.height,max(safe.minY,head.y-size.height/2))
        return Self(frame:CGRect(origin:CGPoint(x:x,y:y),size:size),tail:left ? .right : .left)
    }
}

// Pin a successful placement to the pet window, independently of animation frames.
struct BubbleAnchor {
    private var saved: (placement: BubblePlacement, pet: CGRect, screen: CGRect, size: CGSize)?

    mutating func resolve(pet: CGRect, screen: CGRect, size: CGSize,
                          fit: () -> BubblePlacement?) -> BubblePlacement? {
        if let saved, saved.size == size, saved.screen == screen, saved.pet.size == pet.size {
            let frame = saved.placement.frame.offsetBy(dx:pet.minX-saved.pet.minX,dy:pet.minY-saved.pet.minY)
            if screen.insetBy(dx:6,dy:6).contains(frame) {
                return BubblePlacement(frame:frame,tail:saved.placement.tail)
            }
        }
        let placement = fit()
        saved = placement.map { ($0,pet,screen,size) }
        return placement
    }
}

private struct CloudOutline: Shape {
    let tail: BubbleTail
    func path(in rect: CGRect) -> Path {
        let r = rect.insetBy(dx: 8, dy: 7)
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x:r.minX+x*r.width,y:r.minY+y*r.height)
        }
        var path = Path()
        path.move(to:p(0.02,0.53))
        func arc(_ x: CGFloat,_ y: CGFloat,_ a: CGFloat,_ b: CGFloat,_ c: CGFloat,_ d: CGFloat) {
            path.addCurve(to:p(x,y),control1:p(a,b),control2:p(c,d))
        }
        arc(0.12,0.22,-0.005,0.38,0.04,0.21)
        arc(0.38,0.10,0.16,0.018,0.29,-0.01)
        if tail == .top {
            path.addQuadCurve(to:CGPoint(x:r.midX+5,y:rect.minY+1),control:p(0.49,0.08))
            path.addQuadCurve(to:p(0.57,0.06),control:p(0.54,0.04))
            arc(0.63,0.075,0.59,0.05,0.61,0.06)
        } else { arc(0.63,0.075,0.46,-0.012,0.56,-0.008) }
        arc(0.89,0.22,0.74,-0.01,0.86,0.025)
        arc(0.976,0.48,0.97,0.22,0.998,0.36)
        if tail == .right {
            path.addQuadCurve(to:CGPoint(x:rect.maxX-1,y:r.midY+4),control:p(0.99,0.54))
            path.addQuadCurve(to:p(0.974,0.65),control:p(1.035,0.64))
        }
        arc(0.89,0.81,1.006,0.69,0.966,0.80)
        arc(0.66,0.91,0.86,0.966,0.745,1.01)
        if tail == .bottom {
            path.addQuadCurve(to:CGPoint(x:r.midX-5,y:rect.maxY-1),control:p(0.54,0.99))
            path.addQuadCurve(to:p(0.44,0.94),control:p(0.49,0.98))
            arc(0.37,0.93,0.42,0.95,0.39,0.95)
        } else { arc(0.37,0.93,0.57,1.015,0.46,1.01) }
        arc(0.115,0.82,0.27,1.008,0.15,0.98)
        arc(0.026,0.66,0.068,0.82,0.035,0.76)
        if tail == .left {
            path.addQuadCurve(to:CGPoint(x:rect.minX+1,y:r.midY+4),control:p(-0.028,0.64))
            path.addQuadCurve(to:p(0.02,0.53),control:p(0.01,0.56))
        }
        path.closeSubpath()
        return path
    }
}

final class BubbleWords: ObservableObject {
    @Published var message: String?
    @Published var tasks = [String:String]()
    func update(_ source: PetSpeech.Source, text: String) {
        switch source {
        case .task(let id):
            let title = String(text.dropFirst(PetSpeech.taskIntro.count))
            if tasks[id] != title { tasks[id] = title }
        default: if message != text { message = text }
        }
    }
}

private struct RevealedText: View {
    let full: String, visible: String?
    var body: some View {
        Text(full).hidden().overlay(alignment:.topLeading) {
            Text(visible ?? full).accessibilityHidden(true)
        }.accessibilityElement(children:.ignore).accessibilityLabel(Text(full))
    }
}

struct BubbleContent: View {
    let tasks: [PetTask], message: String, tail: BubbleTail
    let compact: Bool
    @ObservedObject var words: BubbleWords
    let complete:(PetTask)->Void, snooze:(PetTask)->Void, close:()->Void
    @Environment(\.colorScheme) private var scheme
    private var dark: Bool { scheme == .dark }

    var opensCodex = false

    private static func companionText(_ message: String) -> (title: String?, line: String) {
        let prefix = DialogueText.reminderPrefix
        if message.hasPrefix(prefix) { return (prefix,String(message.dropFirst(prefix.count))) }
        return (nil,message)
    }

    /// Speech clouds wrap longer messages, such as script notices, at this width.
    static let lineWidth: CGFloat = 240
    private static let lineFont = NSFont.systemFont(ofSize:14,weight:.semibold)
    private static func wraps(_ line: String) -> Bool {
        (line as NSString).size(withAttributes:[.font:lineFont]).width > lineWidth
    }

    static func size(tasks: [PetTask], message: String, compact: Bool) -> CGSize {
        if compact {
            let font = lineFont
            let text = companionText(message)
            let line = (text.line as NSString).size(withAttributes:[.font:font])
            let headerWidth = ((text.title ?? "") as NSString).size(withAttributes:[.font:NSFont.systemFont(ofSize:11,weight:.medium)]).width
            let header: CGFloat = text.title == nil ? 0 : 17
            guard line.width > lineWidth else {
                return CGSize(width:ceil(max(headerWidth,line.width))+48,height:63+header)
            }
            // Several lines need extra room: the cloud's corners curve in more than its edges.
            let wrapped = (text.line as NSString).boundingRect(with:NSSize(width:lineWidth,height:.greatestFiniteMagnitude),
                                                               options:[.usesLineFragmentOrigin],attributes:[.font:font])
            return CGSize(width:lineWidth+64,height:ceil(wrapped.height)+63+header+18-ceil(line.height))
        }
        let extra = message.isEmpty ? 0 : 56
        return CGSize(width:264,height:tasks.isEmpty ? (message.count > 14 ? 186 : 126) : min(320,136+extra+tasks.count*50))
    }

    var body: some View {
        let cloud = CloudOutline(tail:tail)
        Group {
            if compact {
                Button(action:close) {
                    let text = Self.companionText(message)
                    VStack(alignment:.leading,spacing:2) {
                        if let title = text.title {
                            Text(title).font(.system(size:11,weight:.medium))
                                .foregroundStyle(dark ? Color.orange : Color(red:0.42,green:0.31,blue:0.25))
                        }
                        if Self.wraps(text.line) {
                            RevealedText(full:text.line,visible:words.message).font(.system(size:14,weight:.semibold))
                                .fixedSize(horizontal:false,vertical:true)
                                .frame(width:Self.lineWidth,alignment:.leading)
                        } else {
                            RevealedText(full:text.line,visible:words.message).font(.system(size:14,weight:.semibold))
                        }
                    }.fixedSize()
                        .overlay(alignment:.trailing) {
                            if opensCodex { Image(systemName:"arrow.up.forward").font(.caption).offset(x:16) }
                        }
                        .frame(maxWidth:.infinity,maxHeight:.infinity)
                        .contentShape(cloud)
                }.buttonStyle(.plain).accessibilityHint(opensCodex ? "返回 Codex 会话" : "关闭气泡")
            } else {
                // The cloud's corners curve in further as it grows, so the margins follow its size.
                GeometryReader { box in
                VStack(alignment:.leading,spacing:6) {
                    HStack(alignment:.firstTextBaseline) {
                        Text("音羽提醒您").font(.caption.bold())
                            .foregroundStyle(dark ? Color.orange : Color(red:0.42,green:0.31,blue:0.25))
                        Spacer()
                        Button(action:close){
                            Image(systemName:"xmark").font(.system(size:9,weight:.bold))
                                .foregroundStyle(Color(red:0.55,green:0.44,blue:0.37))
                                .frame(width:18,height:18).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityLabel("关闭提醒")
                    }
                    ScrollView {
                        VStack(alignment:.leading,spacing:7) {
                            if !message.isEmpty {
                                RevealedText(full:message,visible:words.message).fixedSize(horizontal:false,vertical:true)
                            }
                            ForEach(tasks) { task in
                                RevealedText(full:task.title,visible:words.tasks[task.id]).fixedSize(horizontal:false,vertical:true)
                                HStack {
                                    if !task.isAlarm { Button("完成"){complete(task)} }
                                    Button("+10 分"){snooze(task)}
                                }.controlSize(.small)
                            }
                        }.frame(maxWidth:.infinity,alignment:.leading)
                    }
                    Text("点击音羽收起").font(.caption2).foregroundStyle(.secondary)
                }.padding(.leading,box.size.width*0.15).padding(.trailing,box.size.width*0.13)
                    .padding(.top,box.size.height*0.22+3).padding(.bottom,box.size.height*0.14+6)
                    .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
                }
            }
        }
        .foregroundStyle(dark ? Color(red:1,green:0.94,blue:0.86) : Color(red:0.23,green:0.17,blue:0.14))
        .background(cloud.fill(dark ? Color(red:0.21,green:0.17,blue:0.15) : Color(red:1,green:0.985,blue:0.955)))
        .overlay(cloud.stroke(Color(red:0.55,green:0.44,blue:0.37),lineWidth:1.15).allowsHitTesting(false))
        .padding(2)
    }
}
