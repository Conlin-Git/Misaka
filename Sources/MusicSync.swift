import AppKit
import AudioToolbox
import CoreAudio
import Foundation
import os

/// Snapshot of NetEase Cloud Music playback and live rhythm tracking.
struct MusicState: Equatable {
    var isPlaying = false
    var rhythmActive = false
    var bpm: Double = 0
    var tempoScale: Double = 1.0
    var beatPulse: Double = 0.0
}

/// Real-time low-frequency onset and tempo estimator.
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
    private var avgBassEnergy: Double = 0
    private var avgFullEnergy: Double = 0
    private var lastBeatTime: Double = -10
    private var lastActiveTime: Double = -10
    private var intervals: [Double] = []
    private(set) var bpm: Double = 0
    private(set) var tempoScale: Double = 1.0
    private(set) var beatPulse: Double = 0

    mutating func reset() {
        lowPass1 = 0
        lowPass2 = 0
        avgBassEnergy = 0
        avgFullEnergy = 0
        lastBeatTime = -10
        lastActiveTime = -10
        intervals.removeAll(keepingCapacity: true)
        bpm = 0
        tempoScale = 1.0
        beatPulse = 0
    }

    /// Processes a block of interleaved or mono Float32 PCM samples.
    mutating func process(samples: UnsafePointer<Float>, frames: Int, channels: Int, sampleRate: Double, at now: Double) {
        guard frames > 0, channels > 0, sampleRate > 0 else { return }
        // Two-pole ~160 Hz low-pass filter to isolate kick drum and bass transients.
        let rc = 1.0 / (2.0 * Double.pi * 160.0)
        let dt = 1.0 / sampleRate
        let alpha = dt / (rc + dt)

        var bassSum = 0.0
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
            lowPass1 += alpha * (mono - lowPass1)
            lowPass2 += alpha * (lowPass1 - lowPass2)
            bassSum += lowPass2 * lowPass2
        }

        let bassRMS = sqrt(bassSum / Double(frames))
        let fullRMS = sqrt(fullSum / Double(frames))
        feedEnergy(bass: bassRMS, full: fullRMS, at: now)
    }

    /// Feeds one energy window (also used directly in unit tests).
    mutating func feedEnergy(bass: Double, full: Double, at now: Double) {
        if full > 0.0025 {
            lastActiveTime = now
        }
        // Exponential moving averages for adaptive onset threshold.
        if avgBassEnergy == 0 {
            avgBassEnergy = bass
            avgFullEnergy = full
        } else {
            avgBassEnergy = avgBassEnergy * 0.92 + bass * 0.08
            avgFullEnergy = avgFullEnergy * 0.94 + full * 0.06
        }

        // Decay beat pulse over ~180 ms.
        let sinceBeat = max(0, now - lastBeatTime)
        beatPulse = sinceBeat < 0.18 ? (1.0 - sinceBeat / 0.18) : 0

        // Reset BPM gently after > 3 seconds of silence.
        if now - lastActiveTime > 3.0 {
            intervals.removeAll(keepingCapacity: true)
            bpm = 0
            tempoScale = tempoScale * 0.9 + 1.0 * 0.1
            return
        }

        let minInterval = 60.0 / 200.0
        let threshold = max(0.008, avgBassEnergy * 1.42)
        if bass > threshold && sinceBeat >= minInterval {
            let interval = now - lastBeatTime
            lastBeatTime = now
            beatPulse = 1.0
            if interval >= 0.28 && interval <= 1.6 {
                intervals.append(interval)
                if intervals.count > 12 { intervals.removeFirst() }
                updateTempo()
            }
        }
    }

    /// Reads the current beat pulse decayed to `now`.
    func pulse(at now: Double) -> Double {
        let sinceBeat = max(0, now - lastBeatTime)
        return sinceBeat < 0.18 ? (1.0 - sinceBeat / 0.18) : 0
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
            let tracker = trackerLock.withLock { (bpm: $0.bpm, scale: $0.tempoScale, pulse: $0.pulse(at: now)) }
            snapshot.bpm = tracker.bpm
            snapshot.tempoScale = tracker.scale
            snapshot.beatPulse = tracker.pulse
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
            s.isPlaying = isPlaying
            s.rhythmActive = rhythmActive
            if !rhythmActive {
                s.bpm = 0
                s.tempoScale = 1.0
                s.beatPulse = 0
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
