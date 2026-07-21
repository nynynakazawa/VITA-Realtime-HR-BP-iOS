import Foundation
import CoreHaptics

/// Faithful port of `IBIControlEnv.java`.
///
/// RL environment for IBI control by vibrotactile stimulation. The agent picks four sub-actions
/// which are decoded into an 8-bit stimulus pattern; patterns that duplicate an earlier one
/// (including any circular rotation of it) are rejected and penalised instead of presented.
public final class IBIControlEnv {

    // MARK: Constants

    private static let maxNumberOfSteps = 10
    private static let bit = 8

    // MARK: Configuration

    /// Input mode 5 or 8 maps onto mode 5; anything else onto mode 6.
    private let mode: Int

    // MARK: State

    private var start = true
    private var data: [[Int]] = []
    private var dataNumber: [Int] = []
    private var actionsData: [[Int]] = []

    /// `{a, b, checkFlag}`
    private var state: [Int] = [0, 0, 0]
    private var steps = 0
    private var done = false

    private var beforeIbi: Double = 0
    private var counter = 0

    private var engine: CHHapticEngine?

    // MARK: Result types

    public struct Result {
        public let data: [Int]
        public let checkFlag: Int
        public let place: Int
    }

    public struct StepInfo {
        public let stimuli: String
        public let place: Int
        public let checkFlag: Int
        public let counter: Int
    }

    public struct StepResult {
        public let state: [Int]
        public let reward: Int
        public let done: Bool
        public let info: [String]
    }

    // MARK: Init

    public init(mode: Int) {
        self.mode = (mode == 5 || mode == 8) ? 5 : 6
        data.append([Int](repeating: 0, count: IBIControlEnv.bit))
        dataNumber.append(0)
        actionsData.append([Int](repeating: 0, count: 4))
        prepareHapticEngine()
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

    // MARK: Episode control

    public func reset() {
        state = [0, 0, 0]
        steps = 0
        done = false

        if start {
            beforeIbi = 800
            start = false
        }
    }

    public func getState() -> [Int] { state }

    public func getMode() -> Int { mode }

    public func getBeforeIbi() -> Double { beforeIbi }

    // MARK: Step

    public func step(action1: Int, action2: Int, action3: Int, action4: Int) -> StepInfo {
        let parameta = dec2bin(action1: action1, action2: action2, action3: action3, action4: action4)
        let actions = [action1, action2, action3, action4]
        let checkResults = checker(stimuli: parameta, actions: actions)
        let stimuli = checkResults.data
        let checkFlag = checkResults.checkFlag
        let place = checkResults.place

        // Present the stimulus only when it is not a duplicate.
        if checkFlag == 0 {
            handleStimuliAsync(stimuli)
            counter += 1
        }
        return StepInfo(stimuli: buildInfoArray(stimuli),
                        place: place,
                        checkFlag: checkFlag,
                        counter: counter)
    }

    public func stepGetResult(nowIbi: Double, checkFlag: Int, stimuli: String, place: Int) -> StepResult {
        let reward = getReward(nowIbi: nowIbi, checkFlag: checkFlag)
        if checkFlag == 0 {
            beforeIbi = nowIbi
            if steps == IBIControlEnv.maxNumberOfSteps {
                done = true
            } else {
                steps += 1
            }
        }
        let info = [String(nowIbi), stimuli, String(place), String(checkFlag)]
        return StepResult(state: state, reward: reward, done: done, info: info)
    }

    // MARK: Reward

    @discardableResult
    public func getReward(nowIbi: Double, checkFlag: Int) -> Int {
        if checkFlag == 1 {
            state = [0, 0, checkFlag]
            return -2
        } else if nowIbi > beforeIbi {
            state = [1, 0, checkFlag]
            return mode == 5 ? 2 : 0
        } else {
            state = [0, 1, checkFlag]
            return mode == 5 ? 0 : 2
        }
    }

    // MARK: Action decoding

    /// `action3` contributes 2 bits and `action4` 4 bits, both extracted LSB-first, then
    /// interleaved into the fixed slot layout below.
    private func dec2bin(action1: Int, action2: Int, action3: Int, action4: Int) -> [Int] {
        var stimuli = [Int](repeating: 0, count: IBIControlEnv.bit)

        var temp3 = [Int](repeating: 0, count: 2)
        var temp4 = [Int](repeating: 0, count: 4)

        var a3 = action3
        var i = 0
        while a3 != 0 && i < temp3.count {
            temp3[i] = a3 % 2
            a3 /= 2
            i += 1
        }

        var a4 = action4
        i = 0
        while a4 != 0 && i < temp4.count {
            temp4[i] = a4 % 2
            a4 /= 2
            i += 1
        }

        stimuli[0] = action1
        stimuli[1] = temp4[0]
        stimuli[2] = temp3[0]
        stimuli[3] = temp4[1]
        stimuli[4] = action2
        stimuli[5] = temp4[2]
        stimuli[6] = temp3[1]
        stimuli[7] = temp4[3]

        return stimuli
    }

    // MARK: Duplicate detection

    /// A stored pattern is concatenated with itself (length 16) and an 8-wide window is slid
    /// over it, so every circular rotation of a stored pattern counts as a duplicate.
    public func checker(stimuli: [Int], actions: [Int]) -> Result {
        var place = 0
        var checkFlag1 = 0
        var checkFlag2 = 0
        let checkFlag: Int

        for actionData in actionsData where actionData == actions {
            checkFlag1 = 1
            break
        }

        for i in 0..<data.count {
            let source = data[i]
            let checkData = source + source
            for j in 0..<(IBIControlEnv.bit * 2) {
                // Java's copyOfRange zero-pads past the end; the doubled buffer is exactly
                // 2*bit long, so windows starting past index bit are zero-padded tails.
                var window = [Int](repeating: 0, count: IBIControlEnv.bit)
                for k in 0..<IBIControlEnv.bit where j + k < checkData.count {
                    window[k] = checkData[j + k]
                }
                if window == stimuli {
                    checkFlag2 = 1
                    place = i
                    break
                }
            }
            if checkFlag2 == 1 {
                break
            }
        }

        if checkFlag1 == 0 && checkFlag2 == 0 {
            actionsData.append(actions)
            data.append(stimuli)
            place = data.count - 1
            checkFlag = 0
        } else if checkFlag1 == 0 && checkFlag2 == 1 {
            checkFlag = 1
        } else {
            checkFlag = 0
        }

        dataNumber.append(place)

        return Result(data: data[place], checkFlag: checkFlag, place: place)
    }

    private func buildInfoArray(_ stimuli: [Int]) -> String {
        stimuli.map(String.init).joined()
    }

    // MARK: Vibration delivery

    /// `unit = beforeIbi / 4` off-time before each slot; a 1-bit yields a 50 ms pulse.
    /// Equivalent of `createWaveform(pattern, -1)` expressed as relative Core Haptics times.
    private func handleStimuliAsync(_ stimuli: [Int]) {
        guard let engine else { return }
        let unitMs = Double(Int64(beforeIbi / 4))   // Java casts to long before use

        var events: [CHHapticEvent] = []
        var timeS: Double = 0
        for value in stimuli {
            timeS += unitMs / 1000.0                 // off time
            let onMs: Double = (value == 1) ? 50 : 0 // on time
            if onMs > 0 {
                events.append(CHHapticEvent(
                    eventType: .hapticContinuous,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 1.0),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 1.0)
                    ],
                    relativeTime: timeS,
                    duration: onMs / 1000.0))
            }
            timeS += onMs / 1000.0
        }

        guard !events.isEmpty else { return }
        do {
            let pattern = try CHHapticPattern(events: events, parameters: [])
            let player = try engine.makePlayer(with: pattern)
            try player.start(atTime: CHHapticTimeImmediate)
        } catch {
            // A dropped stimulus must not abort the episode.
        }
    }
}
