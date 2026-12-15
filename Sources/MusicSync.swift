import AppKit
import AudioToolbox
import CoreAudio
import Foundation
import os

/// Perceived energy tier of the currently playing song.
enum MusicEnergy: Int, Equatable {
    case calm = 0
    case groove = 1
    case hype = 2
}

/// Snapshot of NetEase Cloud Music playback and live rhythm tracking.
struct MusicState: Equatable {
    var isPlaying = false
    var rhythmActive = false
    var bpm: Double = 0
    var tempoScale: Double = 1.0
    var beatPulse: Double = 0.0
    /// Continuous 0...1 beat phase where 0.0 is the downbeat/kick impact.
    var beatPhase: Double = 0.0
    /// Monotonic beat counter (used for 4-beat bar-aligned transitions).
    var beatCount: Int = 0
    /// Normalized 0...1 band energies (low kick/bass, mid vocal/melody, high hi-hat/sparkle).
    var bassLevel: Double = 0.0
    var midLevel: Double = 0.0
    var highLevel: Double = 0.0
    var energy: MusicEnergy = .groove
    /// Decaying 0...1 surge triggered on chorus/drop impacts.
    var dropPulse: Double = 0.0
}

/// Real-time multi-band onset, PLL beat phase, and tempo estimator.
/// Designed to run lock-free / allocation-free inside an audio IO callback.
struct MusicBeatTracker {
    /// Reference BPM of the bundled dance animations.
    static let referenceBPM = 115.0
    static let minBPM = 75.0
    static let maxBPM = 165.0
    static let minScale = 0.72
    static let maxScale = 1.45

    private var lowPass1: Double = 0
    private var lowPass2: Double = 0
    private var midLowPass: Double = 0
    private var midHighPass: Double = 0
    private var avgBassEnergy: Double = 0
    private var avgMidEnergy: Double = 0
    private var avgHighEnergy: Double = 0
    private var avgFullEnergy: Double = 0
    private var slowFullEnergy: Double = 0
    private var lastBeatTime: Double = -10
    private var lastDropTime: Double = -10
    private var lastActiveTime: Double = -10
    private var phaseAnchorTime: Double = 0
    private var hasPhaseAnchor = false
    private var intervals: [Double] = []
    private(set) var bpm: Double = 0
    private(set) var tempoScale: Double = 1.0
    private(set) var beatPulse: Double = 0
    private(set) var beatCount: Int = 0
    private(set) var bassLevel: Double = 0
    private(set) var midLevel: Double = 0
    private(set) var highLevel: Double = 0
    private(set) var energy: MusicEnergy = .groove

    mutating func reset() {
        lowPass1 = 0
        lowPass2 = 0
        midLowPass = 0
        midHighPass = 0
        avgBassEnergy = 0
        avgMidEnergy = 0
        avgHighEnergy = 0
        avgFullEnergy = 0
        slowFullEnergy = 0
        lastBeatTime = -10
        lastDropTime = -10
        lastActiveTime = -10
        phaseAnchorTime = 0
        hasPhaseAnchor = false
        intervals.removeAll(keepingCapacity: true)
        bpm = 0
        tempoScale = 1.0
        beatPulse = 0
        beatCount = 0
        bassLevel = 0
        midLevel = 0
        highLevel = 0
        energy = .groove
    }

    /// Processes a block of interleaved or mono Float32 PCM samples.
    mutating func process(samples: UnsafePointer<Float>, frames: Int, channels: Int, sampleRate: Double, at now: Double) {
        guard frames > 0, channels > 0, sampleRate > 0 else { return }
        let dt = 1.0 / sampleRate
        // Two-pole ~160 Hz low-pass filter to isolate kick drum and bass transients.
        let rcBass = 1.0 / (2.0 * Double.pi * 160.0)
        let alphaBass = dt / (rcBass + dt)
        // One-pole ~300 Hz and ~3200 Hz filters for mid (vocals/melody) and high (hi-hats/air).
        let rcMidLo = 1.0 / (2.0 * Double.pi * 300.0)
        let alphaMidLo = dt / (rcMidLo + dt)
        let rcMidHi = 1.0 / (2.0 * Double.pi * 3200.0)
        let alphaMidHi = dt / (rcMidHi + dt)

        var bassSum = 0.0
        var midSum = 0.0
        var highSum = 0.0
        var fullSum = 0.0
        let stride = max(1, channels)
        for i in 0..<frames {
            var mono = 0.0
            let base = i * stride
            for c in 0..<stride {
                mono += Double(samples[base + c])
            }
            mono /= Double(stride)
            fullSum += mono * mono
            lowPass1 += alphaBass * (mono - lowPass1)
            lowPass2 += alphaBass * (lowPass1 - lowPass2)
            bassSum += lowPass2 * lowPass2

            midLowPass += alphaMidLo * (mono - midLowPass)
            midHighPass += alphaMidHi * (mono - midHighPass)
            let mid = midHighPass - midLowPass
            let high = mono - midHighPass
            midSum += mid * mid
            highSum += high * high
        }

        let inv = 1.0 / Double(frames)
        feedBands(
            bass: sqrt(bassSum * inv),
            mid: sqrt(midSum * inv),
            high: sqrt(highSum * inv),
            full: sqrt(fullSum * inv),
            at: now
        )
    }

    /// Feeds one energy window (also used directly in unit tests).
    mutating func feedEnergy(bass: Double, full: Double, at now: Double) {
        let mid = max(0, full - bass) * 0.65
        let high = max(0, full - bass) * 0.35
        feedBands(bass: bass, mid: mid, high: high, full: full, at: now)
    }

    /// Feeds one multi-band RMS energy window.
    mutating func feedBands(bass: Double, mid: Double, high: Double, full: Double, at now: Double) {
        if full > 0.0025 {
            lastActiveTime = now
        }
        // Exponential moving averages for adaptive onset threshold and band normalization.
        if avgFullEnergy == 0 {
            avgBassEnergy = bass
            avgMidEnergy = mid
            avgHighEnergy = high
            avgFullEnergy = full
            slowFullEnergy = full
        } else {
            avgBassEnergy = avgBassEnergy * 0.92 + bass * 0.08
            avgMidEnergy = avgMidEnergy * 0.93 + mid * 0.07
            avgHighEnergy = avgHighEnergy * 0.93 + high * 0.07
            avgFullEnergy = avgFullEnergy * 0.94 + full * 0.06
            slowFullEnergy = slowFullEnergy * 0.985 + full * 0.015
        }

        // Normalize all three bands against a shared loudness reference so relative band balance is preserved.
        let sharedRef = max(0.035, avgFullEnergy * 1.45)
        let rawBass = min(1.0, max(0.0, bass / sharedRef))
        let rawMid = min(1.0, max(0.0, mid / (sharedRef * 0.92)))
        let rawHigh = min(1.0, max(0.0, high / (sharedRef * 0.72)))
        bassLevel = rawBass > bassLevel ? (bassLevel * 0.35 + rawBass * 0.65) : (bassLevel * 0.78 + rawBass * 0.22)
        midLevel = rawMid > midLevel ? (midLevel * 0.40 + rawMid * 0.60) : (midLevel * 0.80 + rawMid * 0.20)
        highLevel = rawHigh > highLevel ? (highLevel * 0.40 + rawHigh * 0.60) : (highLevel * 0.78 + rawHigh * 0.22)

        // Decay beat pulse over ~190 ms.
        let sinceBeat = max(0, now - lastBeatTime)
        beatPulse = sinceBeat < 0.19 ? (1.0 - sinceBeat / 0.19) : 0

        // Reset BPM gently after > 3 seconds of silence.
        if now - lastActiveTime > 3.0 {
            intervals.removeAll(keepingCapacity: true)
            bpm = 0
            tempoScale = tempoScale * 0.9 + 1.0 * 0.1
            hasPhaseAnchor = false
            bassLevel *= 0.8
            midLevel *= 0.8
            highLevel *= 0.8
            energy = .calm
            return
        }

        // Drop / chorus surge detection.
        if now - lastDropTime > 4.0,
           full > max(0.035, slowFullEnergy * 1.72),
           bass > max(0.022, avgBassEnergy * 1.60) {
            lastDropTime = now
        }

        // Classify perceived energy tier with hysteresis.
        let intensity = slowFullEnergy * 8.5 + (bpm > 0 ? max(0, (bpm - 90.0) / 80.0) * 0.45 : 0)
        switch energy {
        case .calm:
            if intensity > 0.58 { energy = .groove }
        case .groove:
            if intensity < 0.36 { energy = .calm }
            else if intensity > 1.15 || (bpm >= 126 && slowFullEnergy > 0.065) { energy = .hype }
        case .hype:
            if intensity < 0.88 { energy = .groove }
        }

        let minInterval = 60.0 / 200.0
        let threshold = max(0.008, avgBassEnergy * 1.42)
        if bass > threshold && sinceBeat >= minInterval {
            let interval = now - lastBeatTime
            lastBeatTime = now
            beatPulse = 1.0
            beatCount &+= 1
            if interval >= 0.28 && interval <= 1.6 {
                intervals.append(interval)
                if intervals.count > 12 { intervals.removeFirst() }
                updateTempo()
            }
            // Phase-Locked Loop (PLL) alignment: nudge anchor gently toward observed kick impact.
            if bpm > 0, hasPhaseAnchor {
                let period = 60.0 / bpm
                let rawPhase = ((now - phaseAnchorTime) / period).truncatingRemainder(dividingBy: 1.0)
                let norm = rawPhase < 0 ? rawPhase + 1.0 : rawPhase
                let err = norm > 0.5 ? norm - 1.0 : norm
                phaseAnchorTime += err * period * 0.38
            } else {
                phaseAnchorTime = now
                hasPhaseAnchor = true
            }
        }
    }

    /// Reads the current beat pulse decayed to `now`.
    func pulse(at now: Double) -> Double {
        let sinceBeat = max(0, now - lastBeatTime)
        return sinceBeat < 0.19 ? (1.0 - sinceBeat / 0.19) : 0
    }

    /// Reads the current continuous 0...1 beat phase extrapolated to `now`.
    func phase(at now: Double) -> Double {
        guard hasPhaseAnchor else { return 0 }
        let effectiveBPM = bpm > 0 ? bpm : Self.referenceBPM
        let period = 60.0 / effectiveBPM
        let raw = ((now - phaseAnchorTime) / period).truncatingRemainder(dividingBy: 1.0)
        return raw < 0 ? raw + 1.0 : raw
    }

    /// Reads the decaying chorus/drop surge at `now`.
    func drop(at now: Double) -> Double {
        let sinceDrop = max(0, now - lastDropTime)
        return sinceDrop < 0.9 ? (1.0 - sinceDrop / 0.9) : 0
    }

    /// Reads a full extrapolated rhythm snapshot at `now`.
    func snapshot(at now: Double) -> (bpm: Double, scale: Double, pulse: Double, phase: Double, beatCount: Int, bass: Double, mid: Double, high: Double, energy: MusicEnergy, drop: Double) {
        (bpm, tempoScale, pulse(at: now), phase(at: now), beatCount, bassLevel, midLevel, highLevel, energy, drop(at: now))
    }

    private mutating func updateTempo() {
        guard intervals.count >= 3 else { return }
        let sorted = intervals.sorted()
        let median = sorted[sorted.count / 2]
        guard median > 0 else { return }
        var rawBPM = 60.0 / median
        while rawBPM < Self.minBPM { rawBPM *= 2.0 }
        while rawBPM > Self.maxBPM { rawBPM *= 0.5 }
        bpm = bpm == 0 ? rawBPM : (bpm * 0.75 + rawBPM * 0.25)
        let targetScale = min(Self.maxScale, max(Self.minScale, bpm / Self.referenceBPM))
        tempoScale = tempoScale * 0.7 + targetScale * 0.3
    }
}

/// Watches NetEase Cloud Music (`com.netease.163music`) audio playback and optionally
/// taps its audio stream on macOS 14.2+ to track live rhythm and BPM.
final class NetEaseMusicWatcher {
    static let bundleID = "com.netease.163music"

    private let stateLock = OSAllocatedUnfairLock(initialState: MusicState())
    private let trackerLock = OSAllocatedUnfairLock(initialState: MusicBeatTracker())
    private let tapCallbackLock = OSAllocatedUnfairLock(initialState: 0.0)
    private var tapID: AudioObjectID = kAudioObjectUnknown
    private var aggregateDeviceID: AudioObjectID = kAudioObjectUnknown
    private var ioProcID: AudioDeviceIOProcID?
    private var tappedProcessID: AudioObjectID = kAudioObjectUnknown
    private var tappedOutputDevice: AudioDeviceID = 0
    private var tapStartedAt: Double = 0
    private var tapFailed = false
    private var tapFailedAt: Double = -100
    private var lastPlayingSeen: Double = -10
    private var beatSyncWanted = false
    private var tapSampleRate: Double = 48000
    private var tapChannels: Int = 2

    /// Debounce window so switching songs doesn't interrupt dancing.
    private static let pauseGraceSeconds = 1.8
    private static let tapRetryCooldown = 15.0
    private static let tapStallSeconds = 2.5

    static func matchesNetEaseBundleID(_ bundleID: String) -> Bool {
        let lower = bundleID.lowercased()
        return lower == Self.bundleID || lower.hasPrefix(Self.bundleID + ".")
    }

    var state: MusicState {
        let now = ProcessInfo.processInfo.systemUptime
        var snapshot = stateLock.withLock { $0 }
        if snapshot.rhythmActive {
            let t = trackerLock.withLock { $0.snapshot(at: now) }
            snapshot.bpm = t.bpm
            snapshot.tempoScale = t.scale
            snapshot.beatPulse = t.pulse
            snapshot.beatPhase = t.phase
            snapshot.beatCount = t.beatCount
            snapshot.bassLevel = t.bass
            snapshot.midLevel = t.mid
            snapshot.highLevel = t.high
            snapshot.energy = t.energy
            snapshot.dropPulse = t.drop
        }
        return snapshot
    }

    func setBeatSync(_ enabled: Bool) {
        if enabled != beatSyncWanted {
            beatSyncWanted = enabled
            if enabled {
                tapFailed = false
            } else {
                stopTap()
            }
        }
    }

    /// Runs off the main thread (called by the periodic surroundings probe).
    func poll(enabled: Bool, beatSync: Bool) {
        guard enabled else {
            stopTap()
            stateLock.withLock { $0 = MusicState() }
            return
        }
        setBeatSync(beatSync)
        let now = ProcessInfo.processInfo.systemUptime
        let detected = detectNetEaseAudio()
        if detected.playing {
            lastPlayingSeen = now
        }
        let isPlaying = detected.playing || (now - lastPlayingSeen < Self.pauseGraceSeconds)

        if isPlaying, beatSync, let procID = detected.processObject {
            if #available(macOS 14.2, *) {
                ensureTap(for: procID)
            }
        } else {
            stopTap()
        }

        let rhythmActive = (ioProcID != nil)
        stateLock.withLock { s in
            if !rhythmActive {
                s = MusicState(isPlaying: isPlaying, rhythmActive: false)
            } else {
                s.isPlaying = isPlaying
                s.rhythmActive = true
            }
        }
    }

    func stop() {
        stopTap()
        stateLock.withLock { $0 = MusicState() }
    }

    deinit { stopTap() }

    // MARK: - Playback Detection

    private func detectNetEaseAudio() -> (playing: Bool, processObject: AudioObjectID?) {
        if #available(macOS 14.2, *) {
            return detectViaAudioProcesses()
        }
        // macOS 13 fallback: check if NetEase Cloud Music is running and default output is active.
        let running = !NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).isEmpty
        guard running else { return (false, nil) }
        return (defaultOutputRunning(), nil)
    }

    @available(macOS 14.2, *)
    private func detectViaAudioProcesses() -> (playing: Bool, processObject: AudioObjectID?) {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size = UInt32(0)
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr,
              size > 0 else { return (false, nil) }
        var processes = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &processes) == noErr else {
            return (false, nil)
        }

        let targetPIDs = Set(NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).map(\.processIdentifier))

        var pidAddr = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyPID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var bundleAddr = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyBundleID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var outAddr = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyIsRunningOutput,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        for process in processes {
            var pid = pid_t(0)
            var pidSize = UInt32(MemoryLayout<pid_t>.size)
            let pidMatches = AudioObjectGetPropertyData(process, &pidAddr, 0, nil, &pidSize, &pid) == noErr
                && targetPIDs.contains(pid)

            var bundleMatches = false
            if !pidMatches {
                var cfStr: Unmanaged<CFString>?
                var bundleSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
                if AudioObjectGetPropertyData(process, &bundleAddr, 0, nil, &bundleSize, &cfStr) == noErr,
                   let bid = cfStr?.takeRetainedValue() as String? {
                    bundleMatches = Self.matchesNetEaseBundleID(bid)
                }
            }
            guard pidMatches || bundleMatches else { continue }

            var running = UInt32(0)
            var outSize = UInt32(MemoryLayout<UInt32>.size)
            if AudioObjectGetPropertyData(process, &outAddr, 0, nil, &outSize, &running) == noErr, running != 0 {
                return (true, process)
            }
        }
        return (false, nil)
    }

    private func currentDefaultOutputDevice() -> AudioDeviceID {
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr else {
            return 0
        }
        return device
    }

    private func defaultOutputRunning() -> Bool {
        let device = currentDefaultOutputDevice()
        guard device != 0 else { return false }
        var running = UInt32(0)
        var runSize = UInt32(MemoryLayout<UInt32>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        return AudioObjectGetPropertyData(device, &address, 0, nil, &runSize, &running) == noErr && running != 0
    }

    // MARK: - CoreAudio Process Tap (macOS 14.2+)

    @available(macOS 14.2, *)
    private func ensureTap(for processObject: AudioObjectID) {
        let now = ProcessInfo.processInfo.systemUptime
        let outputDevice = currentDefaultOutputDevice()
        let outputChanged = outputDevice != 0 && tappedOutputDevice != 0 && outputDevice != tappedOutputDevice

        if ioProcID != nil && tappedProcessID == processObject {
            let lastCallback = tapCallbackLock.withLock { $0 }
            let silentFor = now - max(tapStartedAt, lastCallback)
            if !outputChanged && silentFor < Self.tapStallSeconds {
                return
            }
        }
        if tapFailed && tappedProcessID == processObject && !outputChanged && (now - tapFailedAt < Self.tapRetryCooldown) {
            return
        }
        stopTap()
        tappedProcessID = processObject
        tappedOutputDevice = outputDevice
        tapStartedAt = now
        tapFailed = false
        tapCallbackLock.withLock { $0 = 0 }
        trackerLock.withLock { $0.reset() }

        let desc = CATapDescription(stereoMixdownOfProcesses: [processObject])
        desc.name = "ShiomiOtoha-MusicBeat"
        desc.isPrivate = true
        desc.muteBehavior = .unmuted

        var newTap: AudioObjectID = kAudioObjectUnknown
        guard AudioHardwareCreateProcessTap(desc, &newTap) == noErr, newTap != kAudioObjectUnknown else {
            tapFailed = true
            tapFailedAt = now
            return
        }
        tapID = newTap

        // Query tap stream format for sample rate & channels.
        var format = AudioStreamBasicDescription()
        var fmtSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var fmtAddr = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectGetPropertyData(newTap, &fmtAddr, 0, nil, &fmtSize, &format) == noErr {
            tapSampleRate = format.mSampleRate > 0 ? format.mSampleRate : 48000
            tapChannels = format.mChannelsPerFrame > 0 ? Int(format.mChannelsPerFrame) : 2
        } else {
            tapSampleRate = 48000
            tapChannels = 2
        }

        // Create a private aggregate device that reads from the tap.
        let aggUID = "local.shiomi-otoha.music-tap.\(UUID().uuidString)"
        let tapUID = desc.uuid.uuidString
        let aggDesc: [String: Any] = [
            kAudioAggregateDeviceNameKey: "ShiomiOtoha Music Tap",
            kAudioAggregateDeviceUIDKey: aggUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapDriftCompensationKey: true,
                    kAudioSubTapUIDKey: tapUID
                ]
            ]
        ]

        var aggID: AudioObjectID = kAudioObjectUnknown
        guard AudioHardwareCreateAggregateDevice(aggDesc as CFDictionary, &aggID) == noErr,
              aggID != kAudioObjectUnknown else {
            stopTap()
            tapFailed = true
            tapFailedAt = now
            return
        }
        aggregateDeviceID = aggID

        let sampleRate = tapSampleRate
        let channels = tapChannels
        var procID: AudioDeviceIOProcID?
        let status = AudioDeviceCreateIOProcIDWithBlock(&procID, aggID, nil) { [weak self] _, inInputData, _, _, _ in
            guard let self else { return }
            let now = ProcessInfo.processInfo.systemUptime
            self.tapCallbackLock.withLock { $0 = now }
            let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inInputData))
            guard let first = list.first, let data = first.mData else { return }
            let ch = max(1, Int(first.mNumberChannels) > 0 ? Int(first.mNumberChannels) : channels)
            let sampleCount = Int(first.mDataByteSize) / MemoryLayout<Float>.size
            let frameCount = sampleCount / ch
            guard frameCount > 0 else { return }
            let ptr = data.assumingMemoryBound(to: Float.self)
            self.trackerLock.withLock { tracker in
                tracker.process(samples: ptr, frames: frameCount, channels: ch, sampleRate: sampleRate, at: now)
            }
        }
        guard status == noErr, let procID else {
            stopTap()
            tapFailed = true
            tapFailedAt = now
            return
        }
        ioProcID = procID
        if AudioDeviceStart(aggID, procID) != noErr {
            stopTap()
            tapFailed = true
            tapFailedAt = now
        }
    }

    private func stopTap() {
        if let proc = ioProcID, aggregateDeviceID != kAudioObjectUnknown {
            AudioDeviceStop(aggregateDeviceID, proc)
            AudioDeviceDestroyIOProcID(aggregateDeviceID, proc)
        }
        ioProcID = nil
        if aggregateDeviceID != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(aggregateDeviceID)
            aggregateDeviceID = kAudioObjectUnknown
        }
        if #available(macOS 14.2, *) {
            if tapID != kAudioObjectUnknown {
                AudioHardwareDestroyProcessTap(tapID)
                tapID = kAudioObjectUnknown
            }
        }
        tappedProcessID = kAudioObjectUnknown
        tappedOutputDevice = 0
        tapStartedAt = 0
        tapCallbackLock.withLock { $0 = 0 }
    }
}
