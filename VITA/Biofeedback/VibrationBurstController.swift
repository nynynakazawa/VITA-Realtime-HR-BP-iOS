import Foundation
import CoreHaptics

/// Faithful port of `VibrationBurstController.java` onto Core Haptics.
///
/// Burst or continuous vibration control. The same `vib_state` is recorded into both the PPG
/// and IMU streams so that, in continuous mode, the response of the device/finger-contact
/// system to sustained excitation can be analysed as a VSE feature.
public final class VibrationBurstController {

    // MARK: Constants

    public static let STATE_OFF = 0
    public static let STATE_ON = 1
    public static let STATE_GUARD = 2

    public static let OFF_MS: Int64 = 1500
    public static let ON_MS: Int64 = 500
    public static let GUARD_MS: Int64 = 50
    public static let DEVICE_MAX_AMPLITUDE = 255
    public static let MODE = "burst"
    public static let MODE_CONTINUOUS = "continuous"
    public static let AMPLITUDE_META = "device_max"

    private static let OFF_S = Double(OFF_MS) / 1000.0
    private static let ON_S = Double(ON_MS) / 1000.0
    private static let GUARD_S = Double(GUARD_MS) / 1000.0

    // MARK: Haptics

    private var engine: CHHapticEngine?
    private var continuousPlayer: CHHapticAdvancedPatternPlayer?
    private var burstPlayer: CHHapticPatternPlayer?
    private let hapticsAvailable: Bool

    // MARK: State

    private let stateLock = NSLock()
    private var vibState = VibrationBurstController.STATE_OFF
    private var burstId = 0
    private var running = false
    private var continuousRunning = false
    private var effectName = "createOneShot"

    /// Incremented on every `stop()` / restart so that already-scheduled steps become no-ops.
    private var scheduleGeneration = 0
    private var stepIndex = 0

    // MARK: Init

    public init() {
        hapticsAvailable = CHHapticEngine.capabilitiesForHardware().supportsHaptics
        guard hapticsAvailable else {
            engine = nil
            return
        }
        do {
            let created = try CHHapticEngine()
            created.playsHapticsOnly = true
            created.isAutoShutdownEnabled = false
            created.resetHandler = { [weak self] in
                try? self?.engine?.start()
            }
            created.stoppedHandler = { _ in }
            try created.start()
            engine = created
        } catch {
            engine = nil
        }
    }

    deinit {
        continuousPlayer = nil
        burstPlayer = nil
        engine?.stop(completionHandler: nil)
    }

    private var hasVibrator: Bool { engine != nil }

    // MARK: Public API

    public func startPhase2Burst() {
        guard hasVibrator else {
            // No haptic hardware; state is still recorded as OFF.
            stateLock.lock()
            running = false
            continuousRunning = false
            vibState = VibrationBurstController.STATE_OFF
            stateLock.unlock()
            return
        }
        stop()
        stateLock.lock()
        running = true
        burstId = 0
        stepIndex = 0
        effectName = "createOneShot"
        let generation = scheduleGeneration
        stateLock.unlock()
        setOffWindow(generation: generation)
    }

    public func startContinuous() {
        guard hasVibrator else {
            stateLock.lock()
            running = false
            continuousRunning = false
            vibState = VibrationBurstController.STATE_OFF
            stateLock.unlock()
            return
        }
        stateLock.lock()
        if continuousRunning && running {
            stateLock.unlock()
            return
        }
        scheduleGeneration &+= 1  // cancels any pending burst step
        running = true
        continuousRunning = true
        burstId = 0
        vibState = VibrationBurstController.STATE_ON
        effectName = "createWaveformContinuous"
        stateLock.unlock()
        vibrateContinuous()
    }

    public func stop() {
        stateLock.lock()
        running = false
        continuousRunning = false
        scheduleGeneration &+= 1
        vibState = VibrationBurstController.STATE_OFF
        stateLock.unlock()
        cancelVibration()
    }

    public func getVibState() -> Int {
        stateLock.lock(); defer { stateLock.unlock() }
        return vibState
    }

    public func getBurstId() -> Int {
        stateLock.lock(); defer { stateLock.unlock() }
        return burstId
    }

    public func isRunning() -> Bool {
        stateLock.lock(); defer { stateLock.unlock() }
        return running
    }

    public func getEffectName() -> String {
        stateLock.lock(); defer { stateLock.unlock() }
        return effectName
    }

    public func getActuatorTypeHint() -> String { "unknown" }

    // MARK: Burst cycle — steps 0→1→2→3→0, full cycle 2100 ms

    private func advanceStep(generation: Int) {
        stateLock.lock()
        guard running, generation == scheduleGeneration else {
            vibState = VibrationBurstController.STATE_OFF
            stateLock.unlock()
            return
        }
        stepIndex = (stepIndex + 1) % 4
        let step = stepIndex
        stateLock.unlock()

        switch step {
        case 0:
            stateLock.lock()
            burstId += 1
            stateLock.unlock()
            setOffWindow(generation: generation)
        case 1:
            setGuardWindow(generation: generation)
        case 2:
            setOnWindow(generation: generation)
        case 3:
            setGuardWindow(generation: generation)
        default:
            setOffWindow(generation: generation)
        }
    }

    private func setOffWindow(generation: Int) {
        cancelVibration()
        setState(VibrationBurstController.STATE_OFF)
        schedule(afterSeconds: VibrationBurstController.OFF_S, generation: generation)
    }

    private func setGuardWindow(generation: Int) {
        cancelVibration()
        setState(VibrationBurstController.STATE_GUARD)
        schedule(afterSeconds: VibrationBurstController.GUARD_S, generation: generation)
    }

    private func setOnWindow(generation: Int) {
        setState(VibrationBurstController.STATE_ON)
        vibrateOnWindow()
        schedule(afterSeconds: VibrationBurstController.ON_S, generation: generation)
    }

    private func setState(_ newState: Int) {
        stateLock.lock()
        vibState = newState
        stateLock.unlock()
    }

    private func schedule(afterSeconds seconds: Double, generation: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            self?.advanceStep(generation: generation)
        }
    }

    // MARK: Haptic playback

    /// A single 500 ms continuous event at full intensity/sharpness (Core Haptics has no
    /// direct equivalent of Android's 0–255 amplitude scale; 1.0 is the device maximum).
    private func vibrateOnWindow() {
        guard let engine else { return }
        do {
            let event = CHHapticEvent(
                eventType: .hapticContinuous,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: 1.0),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: 1.0)
                ],
                relativeTime: 0,
                duration: VibrationBurstController.ON_S)
            let pattern = try CHHapticPattern(events: [event], parameters: [])
            let player = try engine.makePlayer(with: pattern)
            burstPlayer = player
            try player.start(atTime: CHHapticTimeImmediate)
        } catch {
            // Playback failure must never take down the session; state stays as recorded.
        }
    }

    /// Repeating equivalent of `createWaveform([0, ON_MS], [0, MAX], repeat: 0)`.
    private func vibrateContinuous() {
        guard let engine else { return }
        do {
            let event = CHHapticEvent(
                eventType: .hapticContinuous,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: 1.0),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: 1.0)
                ],
                relativeTime: 0,
                duration: VibrationBurstController.ON_S)
            let pattern = try CHHapticPattern(events: [event], parameters: [])
            let player = try engine.makeAdvancedPlayer(with: pattern)
            player.loopEnabled = true
            player.loopEnd = VibrationBurstController.ON_S
            continuousPlayer = player
            try player.start(atTime: CHHapticTimeImmediate)
        } catch {
            // Ignored: see `vibrateOnWindow`.
        }
    }

    private func cancelVibration() {
        try? continuousPlayer?.stop(atTime: CHHapticTimeImmediate)
        continuousPlayer = nil
        try? burstPlayer?.stop(atTime: CHHapticTimeImmediate)
        burstPlayer = nil
    }
}
