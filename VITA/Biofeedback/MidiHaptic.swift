import Foundation
import AVFoundation
import CoreHaptics

/// Faithful port of `MidiHaptic.java`.
///
/// - Parses a Standard MIDI File and extracts NoteOn events.
/// - Plays the file back looping, warping the rate to follow the live BPM.
/// - Fires a haptic per NoteOn, 70 ms ahead of the playback position.
/// - Tempo target = mean of the 3 most recent BPM readings × (1 + tempoOffsetRatio).
public final class MidiHaptic {

    // MARK: Constants

    private static let BPM_HISTORY = 3
    private static let HAPTIC_ADVANCE_MS: Int64 = 70
    private static let HAPTIC_TICK_MS = 20
    private static let BPM_POLL_MS = 1000
    private static let MIN_SPEED: Double = 0.5
    private static let MAX_SPEED: Double = 4.0
    private static let DRUM_CHANNEL = 9

    // MARK: Event data

    struct MidiEventData {
        let timestampMs: Int64
        let noteNumber: Int
        let velocity: Int
        let channel: Int
    }

    // MARK: Injected collaborators

    private let midiURL: URL
    private let tempoOffsetRatio: Double
    private let bpmProvider: () -> Double
    private let ibiProvider: () -> Double

    // MARK: Playback

    private var audioPlayer: AVAudioPlayer?
    private var midiPlayer: AVMIDIPlayer?
    private var engine: CHHapticEngine?

    // MARK: State (main queue only)

    private var midiEvents: [MidiEventData] = []
    private var nextEventIndex = 0
    private var lastPositionMs: Int64 = 0
    private var isPlaying = false
    private var midiFileBaseTempo: Double = 120.0
    private var recentBpm: [Double] = []
    private var pollGeneration = 0

    // MARK: Init

    public init(midiURL: URL,
                tempoOffsetRatio: Double,
                bpmProvider: @escaping () -> Double,
                ibiProvider: @escaping () -> Double) {
        self.midiURL = midiURL
        self.tempoOffsetRatio = tempoOffsetRatio
        self.bpmProvider = bpmProvider
        self.ibiProvider = ibiProvider
        prepareHapticEngine()
        preparePlayer()
    }

    deinit {
        engine?.stop(completionHandler: nil)
    }

    private func prepareHapticEngine() {
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else { return }
        do {
            let created = try CHHapticEngine()
            created.playsHapticsOnly = true
            created.isAutoShutdownEnabled = false
            created.resetHandler = { [weak self] in try? self?.engine?.start() }
            try created.start()
            engine = created
        } catch {
            engine = nil
        }
    }

    /// `AVAudioPlayer` handles rendered audio (wav/m4a/mp3); a raw `.mid` needs `AVMIDIPlayer`,
    /// which is used as the fallback. Both expose a rate/position pair sufficient for warping.
    private func preparePlayer() {
        if let player = try? AVAudioPlayer(contentsOf: midiURL) {
            player.enableRate = true
            player.numberOfLoops = -1
            player.prepareToPlay()
            audioPlayer = player
            return
        }
        if let player = try? AVMIDIPlayer(contentsOf: midiURL, soundBankURL: nil) {
            player.prepareToPlay()
            midiPlayer = player
        }
    }

    // MARK: Lifecycle

    public func start() {
        if isPlaying { return }

        // Parsing is deferred to start() to keep the initialiser side-effect free.
        if let data = try? Data(contentsOf: midiURL) {
            parseMidiFile(data)
        }

        isPlaying = true
        nextEventIndex = 0
        lastPositionMs = 0
        recentBpm.removeAll()
        pollGeneration &+= 1
        let generation = pollGeneration

        audioPlayer?.currentTime = 0
        audioPlayer?.play()
        midiPlayer?.currentPosition = 0
        midiPlayer?.play(nil)

        scheduleHapticTick(generation: generation)
        scheduleBpmPoll(generation: generation)
    }

    public func stop() {
        if !isPlaying { return }
        isPlaying = false
        pollGeneration &+= 1
        audioPlayer?.stop()
        midiPlayer?.stop()
    }

    // MARK: MIDI parsing

    /// Minimal Standard MIDI File reader: header division + NoteOn events with their absolute
    /// ticks, plus the tempo used as the timestamp reference. Handles running status.
    private func parseMidiFile(_ data: Data) {
        let bytes = [UInt8](data)
        var cursor = 0

        func u8() -> UInt8? {
            guard cursor < bytes.count else { return nil }
            defer { cursor += 1 }
            return bytes[cursor]
        }
        func u16() -> Int? {
            guard let a = u8(), let b = u8() else { return nil }
            return Int(a) << 8 | Int(b)
        }
        func u32() -> Int? {
            guard let a = u16(), let b = u16() else { return nil }
            return a << 16 | b
        }
        func varLen() -> Int? {
            var value = 0
            for _ in 0..<4 {
                guard let byte = u8() else { return nil }
                value = (value << 7) | Int(byte & 0x7F)
                if byte & 0x80 == 0 { return value }
            }
            return value
        }

        guard bytes.count > 14,
              bytes[0] == 0x4D, bytes[1] == 0x54, bytes[2] == 0x68, bytes[3] == 0x64 else {
            midiEvents = []
            return
        }
        cursor = 4
        guard let headerLength = u32() else { midiEvents = []; return }
        guard u16() != nil, let trackCount = u16(), let division = u16() else {
            midiEvents = []
            return
        }
        cursor += Swift.max(0, headerLength - 6)

        // SMPTE division (negative top byte) has no ticks-per-quarter; guard against /0.
        let resolution = (division & 0x8000) != 0 ? 0 : division

        var events: [MidiEventData] = []
        var parsedTracks = 0

        while parsedTracks < trackCount, cursor + 8 <= bytes.count {
            guard bytes[cursor] == 0x4D, bytes[cursor + 1] == 0x54,
                  bytes[cursor + 2] == 0x72, bytes[cursor + 3] == 0x6B else {
                break
            }
            cursor += 4
            guard let trackLength = u32() else { break }
            let trackEnd = Swift.min(bytes.count, cursor + trackLength)

            var tick = 0
            var runningStatus: UInt8 = 0
            var trackTempoFound = false

            while cursor < trackEnd {
                guard let delta = varLen() else { break }
                tick += delta
                guard var status = u8() else { break }
                if status < 0x80 {
                    // Running status: the byte just read is the first data byte.
                    cursor -= 1
                    status = runningStatus
                    if status == 0 { break }
                } else if status < 0xF0 {
                    runningStatus = status
                }

                switch status {
                case 0xFF:
                    guard let metaType = u8(), let length = varLen() else { cursor = trackEnd; break }
                    if metaType == 0x51, length == 3, cursor + 3 <= trackEnd {
                        let mspq = Int(bytes[cursor]) << 16 | Int(bytes[cursor + 1]) << 8 | Int(bytes[cursor + 2])
                        // WHY: the Java original re-reads the first Tempo of every track that
                        //      contains one, so the last such track wins. Reproduced verbatim.
                        if !trackTempoFound && mspq > 0 {
                            midiFileBaseTempo = 60_000_000.0 / Double(mspq)
                            trackTempoFound = true
                        }
                    }
                    cursor += length
                case 0xF0, 0xF7:
                    guard let length = varLen() else { cursor = trackEnd; break }
                    cursor += length
                default:
                    let kind = status & 0xF0
                    let channel = Int(status & 0x0F)
                    if kind == 0xC0 || kind == 0xD0 {
                        cursor += 1
                    } else {
                        guard let d1 = u8(), let d2 = u8() else { cursor = trackEnd; break }
                        if kind == 0x90 && d2 > 0 {
                            events.append(MidiEventData(
                                timestampMs: 0,  // filled in below, once the base tempo is known
                                noteNumber: Int(d1),
                                velocity: Int(d2),
                                channel: channel))
                            pendingTicks.append(tick)
                        }
                    }
                }
            }
            cursor = trackEnd
            parsedTracks += 1
        }

        // timestampMs = tick * 60000 / (resolution * baseTempo)
        let denominator = Double(resolution) * midiFileBaseTempo
        var resolved: [MidiEventData] = []
        resolved.reserveCapacity(events.count)
        for (index, event) in events.enumerated() {
            let tickValue = index < pendingTicks.count ? pendingTicks[index] : 0
            let ms: Int64 = denominator > 0
                ? Int64(Double(tickValue) * 60000.0 / denominator)
                : 0
            resolved.append(MidiEventData(
                timestampMs: ms,
                noteNumber: event.noteNumber,
                velocity: event.velocity,
                channel: event.channel))
        }
        pendingTicks.removeAll()

        // Stable ascending sort by timestamp, matching Java's `Collections.sort`.
        midiEvents = resolved.enumerated()
            .sorted { lhs, rhs in
                lhs.element.timestampMs != rhs.element.timestampMs
                    ? lhs.element.timestampMs < rhs.element.timestampMs
                    : lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    private var pendingTicks: [Int] = []

    // MARK: BPM polling (every 1000 ms)

    private func scheduleBpmPoll(generation: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(MidiHaptic.BPM_POLL_MS)) { [weak self] in
            self?.bpmPollTick(generation: generation)
        }
    }

    private func bpmPollTick(generation: Int) {
        guard isPlaying, generation == pollGeneration else { return }

        var bpm = bpmProvider()
        if bpm <= 0 {
            let ibi = ibiProvider()
            if ibi > 0 { bpm = 60_000.0 / ibi }   // ms → bpm
        }

        if bpm > 0 {
            if recentBpm.count >= MidiHaptic.BPM_HISTORY {
                recentBpm.removeFirst()
            }
            recentBpm.append(bpm)
            let sum = recentBpm.reduce(0, +)
            let avg = sum / Double(recentBpm.count)
            let targetTempo = avg * (1.0 + tempoOffsetRatio)
            updateTempo(targetTempo)
        }
        scheduleBpmPoll(generation: generation)
    }

    private func updateTempo(_ targetTempo: Double) {
        guard isPlaying else { return }
        let baseTempo = midiFileBaseTempo > 0.0 ? midiFileBaseTempo : 120.0
        var speed = targetTempo / baseTempo
        speed = Swift.max(MidiHaptic.MIN_SPEED, Swift.min(MidiHaptic.MAX_SPEED, speed))
        audioPlayer?.rate = Float(speed)
        midiPlayer?.rate = Float(speed)
    }

    // MARK: Haptic loop (every 20 ms)

    private func scheduleHapticTick(generation: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(MidiHaptic.HAPTIC_TICK_MS)) { [weak self] in
            self?.hapticTick(generation: generation)
        }
    }

    private func hapticTick(generation: Int) {
        guard isPlaying, generation == pollGeneration else { return }

        let currentPos = currentPositionMs()
        if currentPos < lastPositionMs {
            // Wrapped back to 0 → the loop restarted; replay events from the top.
            nextEventIndex = 0
        }
        lastPositionMs = currentPos

        // AVMIDIPlayer does not loop natively; restart it manually to mirror setLooping(true).
        if let midiPlayer, !midiPlayer.isPlaying {
            midiPlayer.currentPosition = 0
            midiPlayer.play(nil)
            nextEventIndex = 0
        }

        let hapticCheckPos = currentPos + MidiHaptic.HAPTIC_ADVANCE_MS
        while nextEventIndex < midiEvents.count,
              midiEvents[nextEventIndex].timestampMs <= hapticCheckPos {
            triggerHaptic(midiEvents[nextEventIndex])
            nextEventIndex += 1
        }

        scheduleHapticTick(generation: generation)
    }

    private func currentPositionMs() -> Int64 {
        if let audioPlayer {
            return Int64(audioPlayer.currentTime * 1000.0)
        }
        if let midiPlayer {
            return Int64(midiPlayer.currentPosition * 1000.0)
        }
        return 0
    }

    // MARK: Haptic firing

    /// Drums (channel 9) map onto Android's `PRIMITIVE_CLICK` → a sharp transient;
    /// everything else maps onto `PRIMITIVE_SPIN` → a softer, slightly longer continuous event.
    private func triggerHaptic(_ event: MidiEventData) {
        guard let engine else { return }
        let isDrum = event.channel == MidiHaptic.DRUM_CHANNEL
        let scale = Float(event.velocity) / 127.0
        let intensity = Swift.max(0.0, Swift.min(1.0, scale))

        do {
            let hapticEvent: CHHapticEvent
            if isDrum {
                hapticEvent = CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: intensity),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 1.0)
                    ],
                    relativeTime: 0)
            } else {
                hapticEvent = CHHapticEvent(
                    eventType: .hapticContinuous,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: intensity),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.3)
                    ],
                    relativeTime: 0,
                    duration: 0.050)
            }
            let pattern = try CHHapticPattern(events: [hapticEvent], parameters: [])
            let player = try engine.makePlayer(with: pattern)
            try player.start(atTime: CHHapticTimeImmediate)
        } catch {
            // A dropped haptic must not break playback.
        }
    }
}
