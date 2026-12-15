import Foundation

struct PetMeta: Decodable {
    struct Bone: Decodable { let name: String }
    let bones: [Bone]
}

struct DanceRhythmEntry: Codable {
    let bpm: Double
    let offset: Double
    let energy: Int
}

@main
struct AnalyzeDances {
    static func defaultBPM(for name: String) -> Double {
        let low = name.lowercased()
        if low.contains("shuffle") || low.contains("house") || low.contains("running_man") { return 126 }
        if low.contains("breakdance") || low.contains("bboy") || low.contains("flair") || low.contains("headspin") || low.contains("head_spinning") { return 122 }
        if low.contains("salsa") || low.contains("samba") || low.contains("rumba") || low.contains("belly") || low.contains("twerk") { return 114 }
        if low.contains("jazz") || low.contains("swing") || low.contains("northern_soul") { return 112 }
        if low.contains("hip_hop") || low.contains("locking") || low.contains("tut") || low.contains("wave") || low.contains("robot") || low.contains("moonwalk") { return 105 }
        if low.contains("pose") || low.contains("thriller") { return 96 }
        return 112
    }

    static func categoryEnergyBias(for name: String) -> Double {
        let low = name.lowercased()
        if low.contains("pose") || low.contains("idle") || low.contains("ready") || low.contains("ending") { return -0.35 }
        if low.contains("breakdance") || low.contains("bboy") || low.contains("flair") || low.contains("headspin") || low.contains("shuffle") || low.contains("house") || low.contains("running_man") { return 0.35 }
        if low.contains("silly") || low.contains("chicken") || low.contains("ymca") || low.contains("gangnam") { return 0.25 }
        if low.contains("rumba") || low.contains("belly") || low.contains("jazz") || low.contains("wave") { return -0.15 }
        return 0
    }

    static func main() throws {
        let args = CommandLine.arguments
        guard args.count >= 4 else {
            fputs("Usage: analyze_dances <resources_dir> <dance-show.json> <output.json>\n", stderr)
            exit(1)
        }
        let resDir = URL(fileURLWithPath: args[1])
        let showURL = URL(fileURLWithPath: args[2])
        let outURL = URL(fileURLWithPath: args[3])

        let petData = try Data(contentsOf: resDir.appendingPathComponent("pet.json"))
        let pet = try JSONDecoder().decode(PetMeta.self, from: petData)
        let boneCount = pet.bones.count
        let hipsIndex = pet.bones.firstIndex { $0.name == "mixamorig:Hips" } ?? 0
        let majorBones = Set(["mixamorig:Hips", "mixamorig:Spine", "mixamorig:Spine2",
                              "mixamorig:LeftArm", "mixamorig:RightArm", "mixamorig:LeftForeArm", "mixamorig:RightForeArm",
                              "mixamorig:LeftUpLeg", "mixamorig:RightUpLeg", "mixamorig:LeftLeg", "mixamorig:RightLeg"])
        let majorIndices = pet.bones.enumerated().compactMap { majorBones.contains($0.element.name) ? $0.offset : nil }

        let showNames = try JSONDecoder().decode([String].self, from: Data(contentsOf: showURL))
        let dancesDir = resDir.appendingPathComponent("Dances")
        let fps = 30.0

        struct RawStats {
            let name: String
            let bpm: Double
            let offset: Double
            let motionScore: Double
        }

        var rawList: [RawStats] = []
        for name in showNames {
            let mclip = dancesDir.appendingPathComponent(name + ".mclip")
            let rawClip = dancesDir.appendingPathComponent(name + ".clip")
            let url = FileManager.default.fileExists(atPath: mclip.path) ? mclip : rawClip
            guard FileManager.default.fileExists(atPath: url.path) else {
                rawList.append(RawStats(name: name, bpm: defaultBPM(for: name), offset: 0, motionScore: 0.5))
                continue
            }
            let values = try ClipCodec.load(url, bones: boneCount)
            let stride = boneCount * 10
            let frames = values.count / stride

            // Extract Hips vertical trajectory y(t) and major-joint kinetic energy per frame.
            var hipY = [Double](repeating: 0, count: frames)
            var energyCurve = [Double](repeating: 0, count: frames)
            for f in 0..<frames {
                hipY[f] = Double(values[f * stride + hipsIndex * 10 + 1])
                if f > 0 {
                    var sum = 0.0
                    for b in majorIndices {
                        let c0 = f * stride + b * 10
                        let p0 = (f - 1) * stride + b * 10
                        // Quaternion delta magnitude + hips translation delta
                        let dx = Double(values[c0 + 3] - values[p0 + 3])
                        let dy = Double(values[c0 + 4] - values[p0 + 4])
                        let dz = Double(values[c0 + 5] - values[p0 + 5])
                        let dw = Double(values[c0 + 6] - values[p0 + 6])
                        sum += sqrt(dx * dx + dy * dy + dz * dz + dw * dw)
                    }
                    let hy = hipY[f] - hipY[f - 1]
                    energyCurve[f] = sum + abs(hy) * 8.0
                }
            }

            let meanEnergy = energyCurve.reduce(0, +) / Double(max(1, frames - 1))

            // Detrend hipY with a short moving average so slow crouches don't mask beat bounces.
            var signal = [Double](repeating: 0, count: frames)
            let win = 15
            for f in 0..<frames {
                let lo = max(0, f - win), hi = min(frames - 1, f + win)
                var m = 0.0
                for k in lo...hi { m += hipY[k] }
                m /= Double(hi - lo + 1)
                // Invert so downward bounce (beat hit) is positive.
                signal[f] = -(hipY[f] - m)
            }

            // Autocorrelation over lag range corresponding to 78...155 BPM (11...23 frames at 30 fps).
            let minLag = 11
            let maxLag = min(23, frames / 2)
            var bestLag = -1
            var bestScore = -Double.infinity
            let zeroEnergy = signal.reduce(0) { $0 + $1 * $1 }
            if frames >= 36 && zeroEnergy > 1e-6 && maxLag >= minLag {
                for lag in minLag...maxLag {
                    var corr = 0.0
                    var count = 0
                    for f in 0..<(frames - lag) {
                        corr += signal[f] * signal[f + lag]
                        count += 1
                    }
                    let norm = corr / Double(max(1, count))
                    // Slight preference toward category prior BPM to avoid octave ambiguity.
                    let candBPM = 60.0 * fps / Double(lag)
                    let prior = defaultBPM(for: name)
                    let priorWeight = exp(-pow((candBPM - prior) / 36.0, 2))
                    let score = norm * (0.75 + 0.25 * priorWeight)
                    if score > bestScore {
                        bestScore = score
                        bestLag = lag
                    }
                }
            }

            let bpm: Double
            if bestLag > 0 && bestScore > zeroEnergy / Double(frames) * 0.12 {
                let rawBPM = 60.0 * fps / Double(bestLag)
                bpm = min(155, max(78, (rawBPM * 10).rounded() / 10))
            } else {
                bpm = defaultBPM(for: name)
            }

            // Find first strong downward bounce peak within the first beat period.
            let periodFrames = max(8, Int((60.0 * fps / bpm).rounded()))
            let searchEnd = min(frames - 1, periodFrames)
            var peakFrame = 0
            var peakVal = -Double.infinity
            for f in 0...searchEnd {
                if signal[f] > peakVal {
                    peakVal = signal[f]
                    peakFrame = f
                }
            }
            let beatPeriod = 60.0 / bpm
            let offset = ((Double(peakFrame) / fps).truncatingRemainder(dividingBy: beatPeriod) * 1000).rounded() / 1000

            rawList.append(RawStats(name: name, bpm: bpm, offset: offset, motionScore: meanEnergy))
        }

        // Normalize motion scores into 3 energy tiers (1 = calm, 2 = groove, 3 = hype).
        let sortedScores = rawList.map(\.motionScore).sorted()
        let p33 = sortedScores[sortedScores.count / 3]
        let p67 = sortedScores[(sortedScores.count * 2) / 3]
        let span = max(1e-4, p67 - p33)

        var output: [String: DanceRhythmEntry] = [:]
        var counts = [1: 0, 2: 0, 3: 0]
        for item in rawList {
            let norm = (item.motionScore - p33) / span + categoryEnergyBias(for: item.name)
            let energy: Int
            if norm < 0.25 { energy = 1 }
            else if norm > 0.90 { energy = 3 }
            else { energy = 2 }
            counts[energy, default: 0] += 1
            output[item.name] = DanceRhythmEntry(bpm: item.bpm, offset: item.offset, energy: energy)
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(output)
        try data.write(to: outURL)
        print("Analyzed \(output.count) dances -> \(outURL.path) | tiers: calm=\(counts[1]!), groove=\(counts[2]!), hype=\(counts[3]!)")
    }
}
