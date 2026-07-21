import Foundation
import CoreHaptics

/// Faithful port of `RandomStimuliGeneration.java`.
///
/// Draws a uniform 8-bit value, converts it LSB-first into a bit pattern, schedules the
/// corresponding vibration train (5 repetitions), and returns the digit string.
public final class RandomStimuliGeneration {

    // MARK: Constants

    private static let BIT = 8
    private static let STIMULI_TIME_1: Int64 = 50
    private static let STIMULI_TIME_2: Int64 = 50
    private static let MAX_RANDOM_VALUE = 256
    private static let REPETITIONS = 5

    // MARK: Result

    public struct RandomResult {
        public let stimuli: String
        public let done: Bool
    }

    // MARK: State

    private var count = 0
    private var done = false
    private var scheduleGeneration = 0

    private var engine: CHHapticEngine?

    // MARK: Init

    public init() {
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

    deinit {
        engine?.stop(completionHandler: nil)
    }

    // MARK: API

    /// - Returns: the 8-digit pattern in index order, and whether 50 iterations are complete.
    @discardableResult
    public func randomDec2Bin(nowIBI: Double) -> RandomResult {
        var action = Int.random(in: 0..<RandomStimuliGeneration.MAX_RANDOM_VALUE)
        var stimuli = [Int](repeating: 0, count: RandomStimuliGeneration.BIT)

        var i = 0
        while action != 0 {
            stimuli[i] = action % 2
            action /= 2
            i += 1
        }

        handleVibrationAsync(stimuli: stimuli, nowIBI: nowIBI)

        if count == 50 {
            done = true
        } else {
            done = false
            count += 1
        }
        return RandomResult(stimuli: buildInfoArray(stimuli), done: done)
    }

    /// Cancels any in-flight vibration train and resets the iteration counter.
    public func reset() {
        scheduleGeneration &+= 1
        count = 0
        done = false
    }

    private func buildInfoArray(_ stimuli: [Int]) -> String {
        stimuli.map(String.init).joined()
    }

    // MARK: Vibration scheduling

    private func handleVibrationAsync(stimuli: [Int], nowIBI: Double) {
        let interval = nowIBI / 4
        let interval1 = nowIBI / 4 - Double(RandomStimuliGeneration.STIMULI_TIME_1)
        let interval2 = nowIBI / 4 - Double(RandomStimuliGeneration.STIMULI_TIME_2)

        scheduleGeneration &+= 1
        runVibrationStep(stimuli: stimuli, j: 0, i: 0,
                         interval: interval, interval1: interval1, interval2: interval2,
                         generation: scheduleGeneration)
    }

    private func runVibrationStep(stimuli: [Int],
                                  j: Int,
                                  i: Int,
                                  interval: Double,
                                  interval1: Double,
                                  interval2: Double,
                                  generation: Int) {
        guard generation == scheduleGeneration else { return }
        if j >= RandomStimuliGeneration.REPETITIONS { return }
        if i >= stimuli.count {
            DispatchQueue.main.async { [weak self] in
                self?.runVibrationStep(stimuli: stimuli, j: j + 1, i: 0,
                                       interval: interval, interval1: interval1, interval2: interval2,
                                       generation: generation)
            }
            return
        }

        let stimuliTime = (i == 1 || i == 4)
            ? RandomStimuliGeneration.STIMULI_TIME_1
            : RandomStimuliGeneration.STIMULI_TIME_2
        let sleepInterval = (i == 1 || i == 4) ? interval1 : interval2

        let delayMs: Int64
        if stimuli[i] == 1 {
            vibrateDevice(durationMs: stimuliTime)
            delayMs = Int64(sleepInterval)   // Java truncates the double to long
        } else {
            delayMs = Int64(interval)
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(Int(Swift.max(0, delayMs)))) { [weak self] in
            self?.runVibrationStep(stimuli: stimuli, j: j, i: i + 1,
                                   interval: interval, interval1: interval1, interval2: interval2,
                                   generation: generation)
        }
    }

    /// Equivalent of `createOneShot(duration, DEFAULT_AMPLITUDE)`.
    private func vibrateDevice(durationMs: Int64) {
        guard let engine else { return }
        do {
            let event = CHHapticEvent(
                eventType: .hapticContinuous,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: 1.0),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: 1.0)
                ],
                relativeTime: 0,
                duration: Double(durationMs) / 1000.0)
            let pattern = try CHHapticPattern(events: [event], parameters: [])
            let player = try engine.makePlayer(with: pattern)
            try player.start(atTime: CHHapticTimeImmediate)
        } catch {
            // A dropped pulse must not abort the stimulus train.
        }
    }
}
