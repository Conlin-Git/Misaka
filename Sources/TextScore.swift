import Foundation
import CryptoKit

enum DialogueText {
    static let reminderPrefix = "音羽提醒您："
    static func body(_ text: String) -> String {
        text.hasPrefix(reminderPrefix) ? String(text.dropFirst(reminderPrefix.count)) : text
    }
    static func key(_ text: String) -> String {
        SHA256.hash(data:Data(text.utf8)).prefix(12).map { String(format:"%02x",$0) }.joined()
    }
}

// A score contains articulation and reveal times only. No audio samples are read.
struct TextScore: Codable {
    struct Beat: Codable {
        let end: Double, opening: Double, closedLead: Double
    }
    let beats: [Beat]
    var duration: Double { beats.last?.end ?? 0 }
    init(_ text: String) {
        var time = 0.0, result = [Beat]()
        for letter in text {
            let token = String(letter)
            var width = 0.17, opening = 0.0, lead = 0.08
            if letter.isLetter || letter.isNumber {
                let sound = (token.applyingTransform(.toLatin,reverse:false) ?? token)
                    .folding(options:[.diacriticInsensitive,.caseInsensitive],locale:Locale(identifier:"zh_CN"))
                if sound.contains("a") { opening = 1 }
                else if sound.contains("o") || sound.contains("e") { opening = 0.76 }
                else { opening = 0.51 }
                if let first = sound.first, "bmp".contains(first) { lead = 0.26 }
                if letter.isASCII { width = 0.10 }
            } else if "。！？!?…～".contains(letter) { width = 0.29 }
            else if "，、；：,;:".contains(letter) { width = 0.16 }
            else { width = 0.08 }
            time += width
            result.append(Beat(end:time,opening:opening,closedLead:lead))
        }
        beats = result
    }
    func frame(at t: Double) -> (count: Int, opening: Double) {
        guard t >= 0 else { return (0,0) }
        var lo=0, hi=beats.count
        while lo<hi {
            let mid=(lo+hi)/2
            if beats[mid].end <= t { lo=mid+1 } else { hi=mid }
        }
        guard lo<beats.count else { return (beats.count,0) }
        let beat=beats[lo], start=lo==0 ? 0 : beats[lo-1].end
        let phase=(t-start)/(beat.end-start)
        let rise=max(0,min(1,(phase-beat.closedLead)/0.25))
        let fall=max(0,min(1,(1-phase)/0.35))
        return (lo+1,beat.opening*min(rise,fall))
    }
}
