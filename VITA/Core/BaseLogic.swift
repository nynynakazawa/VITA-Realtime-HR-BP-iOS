import Foundation

/// UI update sink (mirrors Java `BaseLogic.UIUpdateCallback`).
public protocol BaseLogicUICallback: AnyObject {
    func updateValueText(_ text: String)
    func updateChartValue(_ value: Float)
    func updateSmoothedValuesText(_ smoothedIbi: String, _ smoothedBpm: String)
}

/// Faithful port of `BaseLogic.java`.
/// Abstract base: IBI/BPM computation, adaptive-refractory peak detection, sub-frame peak-time
/// interpolation, and asynchronous valley→peak / peak→valley morphology feature extraction.
public class BaseLogic: LogicProcessor {
    // MARK: Constants
    static let GREEN_VALUE_WINDOW_SIZE = 20
    static let CORRECTED_GREEN_VALUE_WINDOW_SIZE = 20
    static let WINDOW_SIZE = 240
    static let BPM_HISTORY_SIZE = 20
    static let REFRACTORY_FRAMES = 8
    static let MAX_REFRACTORY_FRAMES = 24
    static let DETECTION_FRAME_RATE = 30.0
    static let ADAPTIVE_REFRACTORY_RATIO = 0.58
    static let PEAK_PROMINENCE_LOOKBACK = 12
    static let MIN_PEAK_PROMINENCE = 0.12
    static let MIN_PEAK_PROMINENCE_RATIO = 0.35
    static let MIN_HEART_INTERVAL_S = 0.30
    static let MAX_HEART_INTERVAL_S = 1.50

    // MARK: Members
    var greenValues: [Double] = []
    var filteredValues: [Double] = []
    var recentGreenValues: [Double] = []
    var recentCorrectedGreenValues: [Double] = []
    var smoothedCorrectedGreenValues: [Double] = []
    public internal(set) var smoothedIbi: [Double] = []
    var smoothedBpmSd: [Double] = []
    var window = [Double](repeating: 0.0, count: BaseLogic.WINDOW_SIZE)
    var windowIndex = 0
    var bpmHistory: [Double] = []
    var lastPeakTime: Int64 = 0
    var updateCount = 0
    var lastIbiValue: Double = -1
    var framesSinceLastPeak = BaseLogic.REFRACTORY_FRAMES
    var bpmValue = 0.0
    var IBI = 0.0
    var currentFrameTimestampMs: Int64 = 0

    // MARK: Callbacks
    public weak var uiCallback: BaseLogicUICallback?
    public func setUIUpdateCallback(_ callback: BaseLogicUICallback?) { self.uiCallback = callback }

    /// BP frame callback: (correctedGreenValue, smoothedIbiMs)
    public var bpCallback: ((Double, Double) -> Void)?
    public func setBPFrameCallback(_ cb: ((Double, Double) -> Void)?) { self.bpCallback = cb }

    /// SinBP(D) callback: (correctedGreenValue, timestampMs)
    public var sinBPCallback: ((Double, Int64) -> Void)?
    public func setSinBPCallback(_ cb: ((Double, Int64) -> Void)?) { self.sinBPCallback = cb }

    /// SinBP(M) callback: (correctedGreenValue, timestampMs)
    public var sinBPModelCallback: ((Double, Int64) -> Void)?
    public func setSinBPModelCallback(_ cb: ((Double, Int64) -> Void)?) { self.sinBPModelCallback = cb }

    public init() {}

    public func setCurrentFrameTimestampMs(_ timestampMs: Int64) {
        self.currentFrameTimestampMs = timestampMs
    }

    func getCurrentFrameTimestampMs() -> Int64 {
        return currentFrameTimestampMs > 0 ? currentFrameTimestampMs : SystemClockMs.now()
    }

    // MARK: Real-time smoothing
    public func calculateSmoothedValueRealTime(_ newIbi: Double, _ newBpmSd: Double) {
        if !isDetectionValid() {
            return
        }
        if newIbi != lastIbiValue {
            let smoothedIbiValue: Double
            if !smoothedIbi.isEmpty {
                let lastSmoothedIbi = smoothedIbi[smoothedIbi.count - 1]
                smoothedIbiValue = (lastSmoothedIbi + newIbi) / 2.0
            } else {
                smoothedIbiValue = newIbi
            }
            let smoothedBpmValue = (60.0 * 1000.0) / smoothedIbiValue
            smoothedIbi.append(smoothedIbiValue)
            smoothedBpmSd.append(newBpmSd)
            updateSmoothedValues(smoothedIbiValue, smoothedBpmValue)
            lastIbiValue = newIbi
        }
    }

    // MARK: Mean / stddev
    func getMean(_ values: [Double]) -> Double {
        var sum = 0.0
        for value in values { sum += value }
        return sum / Double(values.count)
    }

    func getStdDev(_ values: [Double]) -> Double {
        let mean = getMean(values)
        var squareSum = 0.0
        for value in values {
            squareSum += pow(value - mean, 2)
        }
        return (squareSum / Double(values.count)).squareRoot()
    }

    // MARK: UI helpers
    func updateValueText(_ value: Double) {
        if !isDetectionValid() { return }
        uiCallback?.updateValueText("Value : " + String(format: "%.2f", value))
    }

    func updateChart(_ value: Double) {
        if !isDetectionValid() { return }
        uiCallback?.updateChartValue(Float(value))
    }

    func updateSmoothedValues(_ smoothedIbi: Double, _ smoothedBpm: Double) {
        if !isDetectionValid() { return }
        uiCallback?.updateSmoothedValuesText(
            "IBI(Smooth) : " + String(format: "%.2f", smoothedIbi),
            "HR(Smooth) : " + String(format: "%.2f", smoothedBpm))
    }

    // MARK: Heart-rate detection
    func detectHeartRateAndUpdate() -> LogicResult? {
        if !isDetectionValid() { return nil }

        let W = BaseLogic.WINDOW_SIZE
        let currentVal = window[(windowIndex + W - 1) % W]
        let previous1  = window[(windowIndex + W - 2) % W]
        let previous2  = window[(windowIndex + W - 3) % W]
        let previous3  = window[(windowIndex + W - 4) % W]
        let previous4  = window[(windowIndex + W - 5) % W]

        let adaptiveRefractoryFrames = getAdaptiveRefractoryFrames()
        if framesSinceLastPeak >= adaptiveRefractoryFrames
            && previous1 > previous2
            && previous2 > previous3
            && previous3 > previous4
            && previous1 > currentVal
            && isPrimaryPeakCandidate(previous1) {
            framesSinceLastPeak = 0
            let currentTime = SystemClockMs.now()
            let candidatePeakTime = interpolatePeakTimeMs(previous2, previous1, currentVal, currentTime)
            if lastPeakTime != 0 {
                let interval = Double(candidatePeakTime - lastPeakTime) / 1000.0
                if interval >= BaseLogic.MIN_HEART_INTERVAL_S && interval <= BaseLogic.MAX_HEART_INTERVAL_S {
                    let bpm = 60.0 / interval
                    let candidateIbi = interval * 1000.0
                    if bpmHistory.count >= BaseLogic.BPM_HISTORY_SIZE {
                        bpmHistory.removeFirst()
                    }
                    bpmHistory.append(bpm)
                    let meanBpm = getMean(bpmHistory)
                    let bpmSD = getStdDev(bpmHistory)
                    if let cb = bpCallback {
                        cb(currentVal, candidateIbi)
                    }
                    if bpm >= meanBpm - meanBpm * 0.1 && bpm <= meanBpm + meanBpm * 0.1 {
                        bpmValue = bpm
                        IBI = 60.0 / bpmValue * 1000.0
                    } else {
                        IBI = candidateIbi
                    }
                    lastPeakTime = candidatePeakTime
                    updateCount += 1
                    if bpmValue > 0 {
                        smoothedBpm = bpmValue
                        smoothedBpmSd.append(bpmSD)
                        if smoothedBpmSd.count > 5 {
                            smoothedBpmSd.removeFirst()
                        }
                        lastValidBpm = bpmValue
                        lastValidSd = bpmSD
                    }
                    return LogicResult(correctedGreenValue: currentVal, ibi: IBI, heartRate: bpmValue, bpmSd: bpmSD)
                }
            }
            lastPeakTime = candidatePeakTime
        }
        framesSinceLastPeak += 1
        return nil
    }

    func interpolatePeakTimeMs(_ left: Double, _ center: Double, _ right: Double, _ currentFrameTimeMs: Int64) -> Int64 {
        let frameDurationMs = 1000.0 / BaseLogic.DETECTION_FRAME_RATE
        let candidateBaseTimeMs = Int64((Double(currentFrameTimeMs) - frameDurationMs).rounded())
        return PeakInterpolationUtils.interpolatePeakTimeMs(left, center, right, candidateBaseTimeMs, BaseLogic.DETECTION_FRAME_RATE)
    }

    private func getAdaptiveRefractoryFrames() -> Int {
        var referenceIbiMs = 0.0
        if !smoothedIbi.isEmpty {
            referenceIbiMs = smoothedIbi[smoothedIbi.count - 1]
        } else if IBI > 0 {
            referenceIbiMs = IBI
        }
        if referenceIbiMs <= 0 {
            return BaseLogic.REFRACTORY_FRAMES
        }
        let adaptiveFrames = Int(((referenceIbiMs * BaseLogic.ADAPTIVE_REFRACTORY_RATIO) / (1000.0 / BaseLogic.DETECTION_FRAME_RATE)).rounded())
        return max(BaseLogic.REFRACTORY_FRAMES, min(BaseLogic.MAX_REFRACTORY_FRAMES, adaptiveFrames))
    }

    private func isPrimaryPeakCandidate(_ candidateValue: Double) -> Bool {
        let W = BaseLogic.WINDOW_SIZE
        var localMin = Double.infinity
        var localMax = -Double.infinity
        for offset in 1...BaseLogic.PEAK_PROMINENCE_LOOKBACK {
            let index = (windowIndex + W - 1 - offset) % W
            let value = window[index]
            localMin = Swift.min(localMin, value)
            localMax = Swift.max(localMax, value)
        }
        if !localMin.isFinite || !localMax.isFinite {
            return false
        }
        let prominence = candidateValue - localMin
        let localRange = localMax - localMin
        let requiredProminence = Swift.max(BaseLogic.MIN_PEAK_PROMINENCE, localRange * BaseLogic.MIN_PEAK_PROMINENCE_RATIO)
        return prominence >= requiredProminence
    }

    public func getLastSmoothedIbi() -> Double {
        if smoothedIbi.isEmpty { return 0.0 }
        return smoothedIbi[smoothedIbi.count - 1]
    }

    // MARK: Feature getters
    public func getAverageAI() -> Double { averageAI }
    public func getAverageValleyToPeakRelTTP() -> Double { averageValleyToPeakRelTTP }
    public func getAveragePeakToValleyRelTTP() -> Double { averagePeakToValleyRelTTP }
    public func getAverageValleyToPeakAmplitude() -> Double { averageValleyToPeakAmplitude }
    public func getAveragePeakToValleyAmplitude() -> Double { averagePeakToValleyAmplitude }
    public func getSmoothedBpm() -> Double { smoothedBpm }
    public func getIBI() -> Double { IBI }

    public func reset() {
        greenValues.removeAll()
        filteredValues.removeAll()
        recentGreenValues.removeAll()
        recentCorrectedGreenValues.removeAll()
        smoothedCorrectedGreenValues.removeAll()
        smoothedIbi.removeAll()
        smoothedBpmSd.removeAll()
        smoothedBpm = 0.0
        lastValidBpm = 0.0
        lastValidSd = 0.0
        window = [Double](repeating: 0.0, count: BaseLogic.WINDOW_SIZE)
        windowIndex = 0
        bpmValue = 0.0
        IBI = 0.0
        lastPeakTime = 0
        updateCount = 0
        bpmHistory.removeAll()
    }

    // MARK: Peak/valley events
    struct PeakValleyEvent {
        let timestamp: Int64
        let value: Double
        let index: Int
    }

    var valleyToPeakHistory: [PeakValleyEvent] = []
    var peakToValleyHistory: [PeakValleyEvent] = []

    public internal(set) var averageValleyToPeakRelTTP: Double = 0.0
    public internal(set) var averagePeakToValleyRelTTP: Double = 0.0
    public internal(set) var averageValleyToPeakAmplitude: Double = 0.0
    public internal(set) var averagePeakToValleyAmplitude: Double = 0.0
    var averageAI: Double = 0.0
    var lastUpdateTime: Int64 = 0

    var lastV2PDetectionTime: Int64 = 0
    var lastP2VDetectionTime: Int64 = 0
    var lastV2PDetectionId: Int64 = 0
    var lastP2VDetectionId: Int64 = 0
    var needsAverageUpdate = false

    // MARK: ISO management
    var currentISO = 600
    var isDetectionEnabled = true
    var lastValidBpm = 0.0
    var lastValidSd = 0.0
    var smoothedBpm = 0.0

    public func updateISO(_ iso: Int) {
        self.currentISO = iso
        let shouldEnable = iso >= 300
        if isDetectionEnabled != shouldEnable {
            isDetectionEnabled = shouldEnable
        }
    }

    func isDetectionValid() -> Bool {
        return isDetectionEnabled && currentISO >= 300
    }

    // MARK: Async valley/peak detection
    func detectPeakAndValleyAsync(_ ibiMs: Double) {
        if !isDetectionValid() { return }

        let currentTime = SystemClockMs.now()
        var hasNewDetection = false

        // Valley→Peak independent detection
        let valleyForV2P = detectValleyForValleyToPeak(ibiMs)
        let peakForV2P = detectPeakForValleyToPeak(ibiMs)

        if let valleyForV2P = valleyForV2P, let peakForV2P = peakForV2P {
            let timeDiff = abs(peakForV2P.timestamp - valleyForV2P.timestamp)
            let minDt = ibiMs * 0.125

            let isValidAmplitude = abs(peakForV2P.value - valleyForV2P.value) > 0.1
            let isValidTiming = timeDiff >= 10 && Double(timeDiff) <= ibiMs * 5
            let indexDiff = abs(valleyForV2P.index - peakForV2P.index)
            let isValidIndexDiff = indexDiff <= 150
            let isValidPattern = peakForV2P.value > valleyForV2P.value - 1.0
            let isValidHrTiming = Double(timeDiff) >= minDt
            let isIndependent = valleyForV2P.index != peakForV2P.index
            let positionDiff = abs(valleyForV2P.index - peakForV2P.index)
            let hasSufficientPositionDiff = positionDiff >= 3

            let isValid = isValidAmplitude && isValidTiming && isValidIndexDiff && isValidPattern && isValidHrTiming && isIndependent && hasSufficientPositionDiff
            let isNewDetection = (currentTime - lastV2PDetectionTime) > 100

            if isValid && isNewDetection {
                var isDuplicate = false
                if valleyToPeakHistory.count >= 2 {
                    let lastValley = valleyToPeakHistory[valleyToPeakHistory.count - 2]
                    let lastPeak = valleyToPeakHistory[valleyToPeakHistory.count - 1]
                    let lastAmplitude = abs(lastPeak.value - lastValley.value)
                    let lastIndexDiff = abs(lastValley.index - lastPeak.index)
                    let currentAmplitude = abs(peakForV2P.value - valleyForV2P.value)
                    let currentIndexDiff = abs(valleyForV2P.index - peakForV2P.index)
                    if abs(lastAmplitude - currentAmplitude) < 0.01 && lastIndexDiff == currentIndexDiff {
                        isDuplicate = true
                    }
                }
                if !isDuplicate {
                    valleyToPeakHistory.append(valleyForV2P)
                    valleyToPeakHistory.append(peakForV2P)
                    if valleyToPeakHistory.count > 10 {
                        valleyToPeakHistory.removeFirst()
                        valleyToPeakHistory.removeFirst()
                    }
                    lastV2PDetectionTime = currentTime
                    lastV2PDetectionId += 1
                    hasNewDetection = true
                    needsAverageUpdate = true
                }
            }
        }

        // Peak→Valley independent detection
        let peakForP2V = detectPeakForPeakToValley(ibiMs)
        let valleyForP2V = detectValleyForPeakToValley(ibiMs)

        if let peakForP2V = peakForP2V, let valleyForP2V = valleyForP2V {
            let timeDiff = abs(valleyForP2V.timestamp - peakForP2V.timestamp)
            let maxDt = ibiMs * 0.875

            let isValidAmplitude = abs(peakForP2V.value - valleyForP2V.value) > 0.1
            let isValidTiming = timeDiff >= 10 && Double(timeDiff) <= ibiMs * 4
            let indexDiff = abs(peakForP2V.index - valleyForP2V.index)
            let isValidIndexDiff = indexDiff <= 120
            let isValidPattern = peakForP2V.value > valleyForP2V.value - 0.5
            let isValidHrTiming = Double(timeDiff) <= maxDt
            let isIndependent = peakForP2V.index != valleyForP2V.index
            let positionDiff = abs(peakForP2V.index - valleyForP2V.index)
            let hasSufficientPositionDiff = positionDiff >= 3

            let isValid = isValidAmplitude && isValidTiming && isValidIndexDiff && isValidPattern && isValidHrTiming && isIndependent && hasSufficientPositionDiff
            let isNewDetection = (currentTime - lastP2VDetectionTime) > 100

            if isValid && isNewDetection {
                var isDuplicate = false
                if peakToValleyHistory.count >= 2 {
                    let lastPeak = peakToValleyHistory[peakToValleyHistory.count - 2]
                    let lastValley = peakToValleyHistory[peakToValleyHistory.count - 1]
                    let lastAmplitude = abs(lastPeak.value - lastValley.value)
                    let lastIndexDiff = abs(lastPeak.index - lastValley.index)
                    let currentAmplitude = abs(peakForP2V.value - valleyForP2V.value)
                    let currentIndexDiff = abs(peakForP2V.index - valleyForP2V.index)
                    if abs(lastAmplitude - currentAmplitude) < 0.01 && lastIndexDiff == currentIndexDiff {
                        isDuplicate = true
                    }
                }
                if !isDuplicate {
                    peakToValleyHistory.append(peakForP2V)
                    peakToValleyHistory.append(valleyForP2V)
                    if peakToValleyHistory.count > 10 {
                        peakToValleyHistory.removeFirst()
                        peakToValleyHistory.removeFirst()
                    }
                    lastP2VDetectionTime = currentTime
                    lastP2VDetectionId += 1
                    hasNewDetection = true
                    needsAverageUpdate = true
                }
            }
        }

        if hasNewDetection && needsAverageUpdate {
            updateAverageValuesAsync(ibiMs)
            needsAverageUpdate = false
        }
    }

    private func beatWindowN(_ ibiMs: Double) -> Int {
        let frameRate = 30
        return min(Int((ibiMs / (1000.0 / Double(frameRate))).rounded()) + 10, BaseLogic.WINDOW_SIZE - 5)
    }

    private func detectValleyForValleyToPeak(_ ibiMs: Double) -> PeakValleyEvent? {
        let frameRate = 30
        let W = BaseLogic.WINDOW_SIZE
        let N = beatWindowN(ibiMs)
        let searchStart = 2
        let searchEnd = N / 2

        var bestValleyIdx = -1
        var minValue = Double.infinity
        var bestValleyPosition = -1

        var i = searchStart
        while i < searchEnd {
            let idx = (windowIndex + W - 1 - i) % W
            let vPrev1 = window[(idx - 1 + W) % W]
            let vCurr = window[idx]
            let vNext1 = window[(idx + 1) % W]
            if vCurr < vPrev1 && vCurr < vNext1 && vCurr < minValue {
                minValue = vCurr
                bestValleyIdx = idx
                bestValleyPosition = i
            }
            i += 1
        }

        if bestValleyIdx != -1 {
            let currentTime = SystemClockMs.now()
            let dataTimestamp = currentTime - Int64(bestValleyPosition * (1000 / frameRate))
            return PeakValleyEvent(timestamp: dataTimestamp, value: minValue, index: bestValleyIdx)
        }
        return nil
    }

    private func detectPeakForValleyToPeak(_ ibiMs: Double) -> PeakValleyEvent? {
        let frameRate = 30
        let W = BaseLogic.WINDOW_SIZE
        let N = beatWindowN(ibiMs)
        let searchStart = N / 2
        let searchEnd = N - 2

        var bestPeakIdx = -1
        var maxValue = -Double.infinity
        var bestPeakPosition = -1

        var i = searchStart
        while i < searchEnd {
            let idx = (windowIndex + W - 1 - i) % W
            let vPrev1 = window[(idx - 1 + W) % W]
            let vCurr = window[idx]
            let vNext1 = window[(idx + 1) % W]
            if vCurr > vPrev1 && vCurr > vNext1 && vCurr > maxValue {
                maxValue = vCurr
                bestPeakIdx = idx
                bestPeakPosition = i
            }
            i += 1
        }

        if bestPeakIdx != -1 {
            let currentTime = SystemClockMs.now()
            let dataTimestamp = currentTime - Int64(bestPeakPosition * (1000 / frameRate))
            return PeakValleyEvent(timestamp: dataTimestamp, value: maxValue, index: bestPeakIdx)
        }
        return nil
    }

    private func detectPeakForPeakToValley(_ ibiMs: Double) -> PeakValleyEvent? {
        let frameRate = 30
        let W = BaseLogic.WINDOW_SIZE
        let N = beatWindowN(ibiMs)
        let searchStart = 2
        let searchEnd = (N / 2) - 2

        var bestPeakIdx = -1
        var maxValue = -Double.infinity
        var bestPeakPosition = -1

        var i = searchStart
        while i < searchEnd {
            let idx = (windowIndex + W - 1 - i) % W
            let vPrev1 = window[(idx - 1 + W) % W]
            let vCurr = window[idx]
            let vNext1 = window[(idx + 1) % W]
            if vCurr > vPrev1 && vCurr > vNext1 && vCurr > maxValue {
                maxValue = vCurr
                bestPeakIdx = idx
                bestPeakPosition = i
            }
            i += 1
        }

        if bestPeakIdx != -1 {
            let currentTime = SystemClockMs.now()
            let dataTimestamp = currentTime - Int64(bestPeakPosition * (1000 / frameRate))
            return PeakValleyEvent(timestamp: dataTimestamp, value: maxValue, index: bestPeakIdx)
        }
        return nil
    }

    private func detectValleyForPeakToValley(_ ibiMs: Double) -> PeakValleyEvent? {
        let frameRate = 30
        let W = BaseLogic.WINDOW_SIZE
        let N = beatWindowN(ibiMs)
        let searchStart = (N / 2) + 2
        let searchEnd = N - 2

        var bestValleyIdx = -1
        var minValue = Double.infinity
        var bestValleyPosition = -1

        var i = searchStart
        while i < searchEnd {
            let idx = (windowIndex + W - 1 - i) % W
            let vPrev1 = window[(idx - 1 + W) % W]
            let vCurr = window[idx]
            let vNext1 = window[(idx + 1) % W]
            if vCurr < vPrev1 && vCurr < vNext1 && vCurr < minValue {
                minValue = vCurr
                bestValleyIdx = idx
                bestValleyPosition = i
            }
            i += 1
        }

        if bestValleyIdx != -1 {
            let currentTime = SystemClockMs.now()
            let dataTimestamp = currentTime - Int64(bestValleyPosition * (1000 / frameRate))
            return PeakValleyEvent(timestamp: dataTimestamp, value: minValue, index: bestValleyIdx)
        }
        return nil
    }

    private func updateAverageValuesAsync(_ ibiMs: Double) {
        if valleyToPeakHistory.count >= 2 {
            let latestValley = valleyToPeakHistory[valleyToPeakHistory.count - 2]
            let latestPeak = valleyToPeakHistory[valleyToPeakHistory.count - 1]
            let amplitude = abs(latestPeak.value - latestValley.value)
            let timeDiff = abs(latestPeak.timestamp - latestValley.timestamp)
            // Backward-looking convention: relTTP stored as a negative fraction of the IBI.
            let relTTP = -Swift.min(0.95, Double(timeDiff) / ibiMs)
            averageValleyToPeakRelTTP = relTTP
            averageValleyToPeakAmplitude = amplitude
        }

        if peakToValleyHistory.count >= 2 {
            let latestPeak = peakToValleyHistory[peakToValleyHistory.count - 2]
            let latestValley = peakToValleyHistory[peakToValleyHistory.count - 1]
            let amplitude = abs(latestPeak.value - latestValley.value)
            let timeDiff = abs(latestValley.timestamp - latestPeak.timestamp)
            let relTTP = -Swift.min(0.95, Double(timeDiff) / ibiMs)
            averagePeakToValleyRelTTP = relTTP
            averagePeakToValleyAmplitude = amplitude
        }

        let totalAmplitude = averageValleyToPeakAmplitude + averagePeakToValleyAmplitude
        if totalAmplitude > 0 {
            averageAI = (averageValleyToPeakAmplitude / totalAmplitude) * 100.0
        } else if averageValleyToPeakAmplitude > 0 {
            averageAI = 100.0
        } else if averagePeakToValleyAmplitude > 0 {
            averageAI = 0.0
        }

        lastUpdateTime = SystemClockMs.now()
    }

    // MARK: Abstract
    @discardableResult
    public func processGreenValueData(_ avgG: Double) -> LogicResult? {
        fatalError("processGreenValueData must be overridden")
    }
}
