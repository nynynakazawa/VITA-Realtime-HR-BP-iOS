import Foundation

/// Faithful port of `SinBPModel.java` — SinBP(M), Model-based.
/// Fits an asymmetric single-harmonic sine to each beat and regresses MAP/PP from
/// amplitude A, mean, HR and the sin/cos of the phase.
public final class SinBPModel {

    private static let BUFFER_SIZE = 90
    private static let AVG_BEATS = 10
    private static let DISPLAY_AVG_BEATS = 5

    private static let REFRACTORY_PERIOD_MS: Int64 = 500
    private static let MAX_REFRACTORY_PERIOD_MS: Int64 = 900
    private static let ADAPTIVE_REFRACTORY_RATIO = 0.58
    private static let MIN_PEAK_PROMINENCE = 0.12
    private static let MIN_PEAK_PROMINENCE_RATIO = 0.35

    private var ppgBuffer: [Double] = []
    private var timeBuffer: [Int64] = []

    private var lastPeakValue = 0.0
    private var lastPeakTime: Int64 = 0
    private var lastValidIBI = 0.0

    private var previousPeakTime: Int64 = 0
    private var previousPeakValue = 0.0

    private var currentSystoleRatio = 1.0 / 3.0
    private var currentDiastoleRatio = 2.0 / 3.0

    private var currentA = 0.0
    private var currentIBI = 0.0
    private var currentPhi = 0.0
    private var currentMean = 0.0
    private var currentFitAComponent = 0.0
    private var currentFitBComponent = 0.0
    private var currentSinPhi = 0.0
    private var currentCosPhi = 1.0
    private var currentFitRMSE = 0.0
    private var currentBeatSampleCount = 0
    private var currentBeatMin = 0.0
    private var currentBeatMax = 0.0
    private var currentBeatRange = 0.0
    private var currentBeatStd = 0.0
    private var currentRawSbp = 0.0
    private var currentRawDbp = 0.0
    private var currentConstrainedSbp = 0.0
    private var currentConstrainedDbp = 0.0
    private var currentConstraintApplied = 0
    private var currentClampApplied = 0
    private var currentOutputValid = 0
    private var currentUsedSmoothedIbi = 0
    private var currentSmoothedIbiMs = 0.0
    private var currentUsedA = 0.0
    private var currentUsedHR = 0.0
    private var currentUsedMean = 0.0
    private var currentUsedSinPhi = 0.0
    private var currentUsedCosPhi = 1.0
    private var currentFeatureClampApplied = 0
    private var currentFeatureClampReason = "init"
    private var currentRejectReason = "init"

    private var lastSinSBP = 0.0
    private var lastSinDBP = 0.0
    private var lastSinSBPAvg = 0.0
    private var lastSinDBPAvg = 0.0
    private var lastDisplayedSinSBP = 0.0
    private var lastDisplayedSinDBP = 0.0
    private var lastDisplayedSinSBPAvg = 0.0
    private var lastDisplayedSinDBPAvg = 0.0
    private var lastMapRaw = 0.0
    private var lastPpRaw = 0.0
    private var lastMapSmoothed = 0.0
    private var lastPpSmoothed = 0.0
    private var lastMapCalibrated = 0.0
    private var lastPpCalibrated = 0.0
    private var lastPostprocessApplied = 0

    private var sinSbpHist: [Double] = []
    private var sinDbpHist: [Double] = []
    private var displayedSbpHist: [Double] = []
    private var displayedDbpHist: [Double] = []
    private let postProcessor = BPPostProcessor(.sinBpM)

    private var currentISO = 600
    private weak var logicRef: BaseLogic?
    private var frameRate = 30

    // prepared_training_data.csv 1-99 percentile support.
    private static let A_SUPPORT_MIN = 1.407856
    private static let A_SUPPORT_MAX = 5.120968
    private static let HR_SUPPORT_MIN = 49.652532
    private static let HR_SUPPORT_MAX = 104.529600
    private static let MEAN_SUPPORT_MIN = 2.545452
    private static let MEAN_SUPPORT_MAX = 7.678100
    private static let SIN_PHI_SUPPORT_MIN = -0.409478
    private static let SIN_PHI_SUPPORT_MAX = 0.999557
    private static let COS_PHI_SUPPORT_MIN = -0.975257
    private static let COS_PHI_SUPPORT_MAX = 0.899444
    private static let MAX_FIT_RMSE = 1.0
    private static let MAX_ALLOWED_FEATURE_CLAMPS = 1

    public static func getSbpCoefficients() -> [Double] { RealtimeMapPpModels.getSinBpMSbpCoefficients() }
    public static func getDbpCoefficients() -> [Double] { RealtimeMapPpModels.getSinBpMDbpCoefficients() }

    /// Listener: (sinSbp, sinDbp, sinSbpAvg, sinDbpAvg)
    public var listener: ((Double, Double, Double, Double) -> Void)?
    public func setListener(_ l: ((Double, Double, Double, Double) -> Void)?) { self.listener = l }

    public func updateISO(_ iso: Int) { self.currentISO = iso }
    private func isDetectionValid() -> Bool { currentISO >= 300 }

    public func setLogicRef(_ logic: BaseLogic?) {
        self.logicRef = logic
        if let logic = logic {
            logic.setSinBPModelCallback { [weak self] cg, ts in self?.update(cg, ts) }
        }
    }

    public func setFrameRate(_ fps: Int) { self.frameRate = fps }

    public init() {}

    public func update(_ correctedGreenValue: Double, _ timestampMs: Int64) {
        if !isDetectionValid() { return }
        ppgBuffer.append(correctedGreenValue)
        timeBuffer.append(timestampMs)
        if ppgBuffer.count > SinBPModel.BUFFER_SIZE {
            ppgBuffer.removeFirst()
            timeBuffer.removeFirst()
        }
        detectPeak(correctedGreenValue, timestampMs)
    }

    private func detectPeak(_ currentValue: Double, _ currentTime: Int64) {
        if currentTime - lastPeakTime < getAdaptiveRefractoryPeriodMs() {
            return
        }
        if ppgBuffer.count < 7 {
            return
        }
        let recent = ppgBuffer
        let recentTimes = timeBuffer
        let idx = recent.count - 4
        if idx < 3 || idx >= recent.count - 3 {
            return
        }
        var isPeak = true
        for i in (idx - 3)...(idx + 3) {
            if i != idx && recent[i] >= recent[idx] {
                isPeak = false
                break
            }
        }
        if isPeak && isProminentPeak(recent, idx) {
            let interpolatedPeakTime = interpolatePeakTimeMs(recent, recentTimes, idx, currentTime)
            processPeak(recent[idx], interpolatedPeakTime)
        }
    }

    private func interpolatePeakTimeMs(_ recent: [Double], _ recentTimes: [Int64], _ peakIndex: Int, _ currentTimeMs: Int64) -> Int64 {
        let left = recent[peakIndex - 1]
        let center = recent[peakIndex]
        let right = recent[peakIndex + 1]
        let frameDurationMs = 1000.0 / Double(max(frameRate, 1))
        var baseTime = Int64((Double(currentTimeMs) - 3.0 * frameDurationMs).rounded())
        if peakIndex >= 0 && peakIndex < recentTimes.count {
            let candidate = recentTimes[peakIndex]
            if abs(Double(candidate - currentTimeMs)) <= frameDurationMs * 4.0 {
                baseTime = candidate
            }
        }
        return PeakInterpolationUtils.interpolatePeakTimeMs(left, center, right, baseTime, Double(frameRate))
    }

    private func getAdaptiveRefractoryPeriodMs() -> Int64 {
        let referenceIbiMs = getStableIbiReferenceMs()
        if referenceIbiMs <= 0 {
            return SinBPModel.REFRACTORY_PERIOD_MS
        }
        let adaptiveMs = Int64((referenceIbiMs * SinBPModel.ADAPTIVE_REFRACTORY_RATIO).rounded())
        return max(SinBPModel.REFRACTORY_PERIOD_MS, min(SinBPModel.MAX_REFRACTORY_PERIOD_MS, adaptiveMs))
    }

    private func getStableIbiReferenceMs() -> Double {
        if let logicRef = logicRef, !logicRef.smoothedIbi.isEmpty {
            let lastSmoothedIbi = logicRef.getLastSmoothedIbi()
            if lastSmoothedIbi > 0 {
                return lastSmoothedIbi
            }
        }
        if lastValidIBI > 0 { return lastValidIBI }
        if currentIBI > 0 { return currentIBI }
        return 0.0
    }

    private func isProminentPeak(_ recent: [Double], _ peakIndex: Int) -> Bool {
        var localMin = Double.infinity
        var localMax = -Double.infinity
        for i in max(0, peakIndex - 6)...min(recent.count - 1, peakIndex + 3) {
            localMin = min(localMin, recent[i])
            localMax = max(localMax, recent[i])
        }
        let prominence = recent[peakIndex] - localMin
        let localRange = localMax - localMin
        let requiredProminence = max(SinBPModel.MIN_PEAK_PROMINENCE, localRange * SinBPModel.MIN_PEAK_PROMINENCE_RATIO)
        return prominence >= requiredProminence
    }

    private func processPeak(_ peakValue: Double, _ peakTime: Int64) {
        currentRejectReason = "ok"
        currentOutputValid = 0
        currentConstraintApplied = 0
        currentClampApplied = 0
        currentSmoothedIbiMs = 0
        currentUsedSmoothedIbi = 0
        currentUsedA = 0
        currentUsedHR = 0
        currentUsedMean = 0
        currentUsedSinPhi = 0
        currentUsedCosPhi = 1
        currentFeatureClampApplied = 0
        currentFeatureClampReason = "ok"
        currentRawSbp = 0
        currentRawDbp = 0
        currentConstrainedSbp = 0
        currentConstrainedDbp = 0

        if lastPeakTime == 0 {
            lastPeakValue = peakValue
            lastPeakTime = peakTime
            previousPeakTime = peakTime
            previousPeakValue = peakValue
            currentRejectReason = "initial_peak"
            return
        }

        let ibi = Double(lastPeakTime - previousPeakTime)

        var beatSamples: [Double] = []
        var beatTimes: [Int64] = []
        extractBeatSamplesWithTime(previousPeakTime, lastPeakTime, &beatSamples, &beatTimes)

        if beatSamples.isEmpty {
            currentRejectReason = "empty_beat_samples"
            advanceBeatState(peakValue, peakTime)
            return
        }

        updateBeatWindowMetrics(beatSamples)

        let beatWindowReason = SignalProcessingUtils.getBeatWindowStabilityReason(beatSamples, ibi, frameRate)
        if beatWindowReason != "ok" {
            currentRejectReason = beatWindowReason
            advanceBeatState(peakValue, peakTime)
            return
        }

        let ratios = SignalProcessingUtils.calculateSystoleDiastoleRatio(beatSamples, beatTimes, ibi)
        currentSystoleRatio = ratios[0]
        currentDiastoleRatio = ratios[1]

        extractSinParameters(beatSamples, ibi)

        let stableReferenceIbi = getStableIbiReferenceMs()
        let invalidBeatReason = SignalProcessingUtils.getInvalidBeatReason(ibi, currentA, stableReferenceIbi)
        if invalidBeatReason != "ok" {
            currentRejectReason = invalidBeatReason
            advanceBeatState(peakValue, peakTime)
            return
        }

        if currentFitRMSE > SinBPModel.MAX_FIT_RMSE {
            currentRejectReason = "poor_sine_fit"
            advanceBeatState(peakValue, peakTime)
            return
        }

        estimateBPFromModel()

        previousPeakTime = lastPeakTime
        previousPeakValue = lastPeakValue
        lastPeakValue = peakValue
        lastPeakTime = peakTime
        lastValidIBI = ibi
    }

    private func advanceBeatState(_ peakValue: Double, _ peakTime: Int64) {
        previousPeakTime = lastPeakTime
        previousPeakValue = lastPeakValue
        lastPeakValue = peakValue
        lastPeakTime = peakTime
    }

    private func extractBeatSamplesWithTime(_ startTime: Int64, _ endTime: Int64,
                                            _ samples: inout [Double], _ times: inout [Int64]) {
        samples.removeAll()
        times.removeAll()
        for i in 0..<timeBuffer.count {
            if timeBuffer[i] >= startTime && timeBuffer[i] <= endTime {
                samples.append(ppgBuffer[i])
                times.append(timeBuffer[i])
            }
        }
    }

    private func extractSinParameters(_ beatSamples: [Double], _ ibi: Double) {
        if beatSamples.isEmpty {
            currentRejectReason = "empty_beat_samples"
            return
        }
        let N = beatSamples.count

        var mean = 0.0
        for sample in beatSamples { mean += sample }
        mean /= Double(N)
        currentMean = mean

        var a = 0.0, b = 0.0
        for n in 0..<N {
            let angle = 2 * Double.pi * Double(n) / Double(N)
            let normalizedSample = beatSamples[n] - mean
            a += normalizedSample * sin(angle)
            b += normalizedSample * cos(angle)
        }
        a = a * 2.0 / Double(N)
        b = b * 2.0 / Double(N)
        currentFitAComponent = a
        currentFitBComponent = b

        currentA = (a * a + b * b).squareRoot()

        if currentA < 1e-6 {
            currentA = 0
            currentPhi = 0
            currentSinPhi = 0
            currentCosPhi = 1
            currentFitRMSE = 0
            currentRejectReason = "zero_amplitude"
            return
        }

        currentPhi = atan2(b, a)
        if currentPhi < 0 {
            currentPhi += 2 * Double.pi
        }
        currentSinPhi = sin(currentPhi)
        currentCosPhi = cos(currentPhi)

        currentIBI = ibi
        currentFitRMSE = computeFitRMSE(beatSamples, currentMean, a, b)
    }

    private func estimateBPFromModel() {
        var hr = 0.0
        if let logicRef = logicRef, !logicRef.smoothedIbi.isEmpty {
            let lastSmoothedIbi = logicRef.getLastSmoothedIbi()
            if lastSmoothedIbi > 0 {
                hr = 60000.0 / lastSmoothedIbi
                currentSmoothedIbiMs = lastSmoothedIbi
                currentUsedSmoothedIbi = 1
            } else {
                hr = 60000.0 / currentIBI
            }
        } else {
            hr = 60000.0 / currentIBI
        }

        var featureClampReason = ""
        let usedA = FeatureClampUtils.clampFeature("A", currentA, SinBPModel.A_SUPPORT_MIN, SinBPModel.A_SUPPORT_MAX, &featureClampReason)
        let usedHr = FeatureClampUtils.clampFeature("HR", hr, SinBPModel.HR_SUPPORT_MIN, SinBPModel.HR_SUPPORT_MAX, &featureClampReason)
        let usedMean = FeatureClampUtils.clampFeature("Mean", currentMean, SinBPModel.MEAN_SUPPORT_MIN, SinBPModel.MEAN_SUPPORT_MAX, &featureClampReason)
        let usedSinPhi = FeatureClampUtils.clampFeature("sinPhi", currentSinPhi, SinBPModel.SIN_PHI_SUPPORT_MIN, SinBPModel.SIN_PHI_SUPPORT_MAX, &featureClampReason)
        let usedCosPhi = FeatureClampUtils.clampFeature("cosPhi", currentCosPhi, SinBPModel.COS_PHI_SUPPORT_MIN, SinBPModel.COS_PHI_SUPPORT_MAX, &featureClampReason)
        currentUsedA = usedA
        currentUsedHR = usedHr
        currentUsedMean = usedMean
        currentUsedSinPhi = usedSinPhi
        currentUsedCosPhi = usedCosPhi
        currentFeatureClampApplied = !featureClampReason.isEmpty ? 1 : 0
        currentFeatureClampReason = !featureClampReason.isEmpty ? featureClampReason : "ok"
        if FeatureClampUtils.countFeatureClampSegments(featureClampReason) > SinBPModel.MAX_ALLOWED_FEATURE_CLAMPS {
            currentRejectReason = "feature_support_violation"
            return
        }

        let prediction = RealtimeMapPpModels.predictSinBpM(usedA, usedHr, usedMean, usedSinPhi, usedCosPhi)
        let sbp = prediction.sbpFinal
        let dbp = prediction.dbpFinal
        currentRawSbp = prediction.sbpModelRaw
        currentRawDbp = prediction.dbpModelRaw
        currentConstraintApplied = prediction.sbpModelRaw < prediction.dbpModelRaw + 20.0 ? 1 : 0
        currentClampApplied = (abs(prediction.sbpFinal - prediction.sbpModelRaw) > 1e-9
            || abs(prediction.dbpFinal - prediction.dbpModelRaw) > 1e-9) ? 1 : 0
        currentConstrainedSbp = sbp
        currentConstrainedDbp = dbp

        let invalidBpReason = SignalProcessingUtils.getInvalidBPReason(sbp, dbp)
        if invalidBpReason != "ok" {
            currentRejectReason = invalidBpReason
            return
        }
        currentConstrainedSbp = sbp
        currentConstrainedDbp = dbp
        currentOutputValid = 1
        currentRejectReason = "ok"

        updateHistory(sbp, dbp)
    }

    private func updateHistory(_ sbp: Double, _ dbp: Double) {
        lastSinSBP = sbp
        lastSinDBP = dbp

        let postprocess = postProcessor.apply(sbp, dbp)
        lastMapRaw = postprocess.mapRaw
        lastPpRaw = postprocess.ppRaw
        lastMapSmoothed = postprocess.mapSmoothed
        lastPpSmoothed = postprocess.ppSmoothed
        lastMapCalibrated = postprocess.mapCalibrated
        lastPpCalibrated = postprocess.ppCalibrated
        lastPostprocessApplied = postprocess.postprocessApplied
        let displayedSbp = postprocess.postprocessApplied == 1 ? postprocess.sbpSmoothed : sbp
        let displayedDbp = postprocess.postprocessApplied == 1 ? postprocess.dbpSmoothed : dbp
        lastDisplayedSinSBP = displayedSbp
        lastDisplayedSinDBP = displayedDbp

        sinSbpHist.append(sbp)
        if sinSbpHist.count > SinBPModel.AVG_BEATS { sinSbpHist.removeFirst() }
        sinDbpHist.append(dbp)
        if sinDbpHist.count > SinBPModel.AVG_BEATS { sinDbpHist.removeFirst() }
        displayedSbpHist.append(displayedSbp)
        if displayedSbpHist.count > SinBPModel.DISPLAY_AVG_BEATS { displayedSbpHist.removeFirst() }
        displayedDbpHist.append(displayedDbp)
        if displayedDbpHist.count > SinBPModel.DISPLAY_AVG_BEATS { displayedDbpHist.removeFirst() }

        let sbpAvg = SignalProcessingUtils.robustAverage(sinSbpHist)
        let dbpAvg = SignalProcessingUtils.robustAverage(sinDbpHist)
        let displayedSbpAvg = SignalProcessingUtils.robustAverage(displayedSbpHist)
        let displayedDbpAvg = SignalProcessingUtils.robustAverage(displayedDbpHist)

        lastSinSBPAvg = sbpAvg
        lastSinDBPAvg = dbpAvg
        lastDisplayedSinSBPAvg = displayedSbpAvg
        lastDisplayedSinDBPAvg = displayedDbpAvg

        listener?(displayedSbp, displayedDbp, displayedSbpAvg, displayedDbpAvg)
    }

    public func reset() {
        ppgBuffer.removeAll()
        timeBuffer.removeAll()
        sinSbpHist.removeAll()
        sinDbpHist.removeAll()
        displayedSbpHist.removeAll()
        displayedDbpHist.removeAll()
        postProcessor.reset()

        lastPeakValue = 0; lastPeakTime = 0; previousPeakTime = 0; previousPeakValue = 0
        currentSystoleRatio = 1.0 / 3.0; currentDiastoleRatio = 2.0 / 3.0
        currentA = 0; currentIBI = 0; currentPhi = 0; currentMean = 0
        lastSinSBP = 0; lastSinDBP = 0; lastSinSBPAvg = 0; lastSinDBPAvg = 0
        lastDisplayedSinSBP = 0; lastDisplayedSinDBP = 0; lastDisplayedSinSBPAvg = 0; lastDisplayedSinDBPAvg = 0
        lastMapRaw = 0; lastPpRaw = 0; lastMapSmoothed = 0; lastPpSmoothed = 0; lastMapCalibrated = 0; lastPpCalibrated = 0
        lastPostprocessApplied = 0; lastValidIBI = 0
        currentFitAComponent = 0; currentFitBComponent = 0; currentSinPhi = 0; currentCosPhi = 1; currentFitRMSE = 0
        currentBeatSampleCount = 0; currentBeatMin = 0; currentBeatMax = 0; currentBeatRange = 0; currentBeatStd = 0
        currentRawSbp = 0; currentRawDbp = 0; currentConstrainedSbp = 0; currentConstrainedDbp = 0
        currentConstraintApplied = 0; currentClampApplied = 0; currentOutputValid = 0
        currentUsedSmoothedIbi = 0; currentSmoothedIbiMs = 0
        currentUsedA = 0; currentUsedHR = 0; currentUsedMean = 0; currentUsedSinPhi = 0; currentUsedCosPhi = 1
        currentFeatureClampApplied = 0; currentFeatureClampReason = "reset"; currentRejectReason = "reset"
    }

    private func updateBeatWindowMetrics(_ beatSamples: [Double]) {
        currentBeatSampleCount = beatSamples.count
        if beatSamples.isEmpty {
            currentBeatMin = 0; currentBeatMax = 0; currentBeatRange = 0; currentBeatStd = 0
            return
        }
        currentBeatMin = beatSamples.min() ?? 0.0
        currentBeatMax = beatSamples.max() ?? 0.0
        currentBeatRange = currentBeatMax - currentBeatMin
        let mean = beatSamples.reduce(0.0, +) / Double(beatSamples.count)
        var variance = 0.0
        for sample in beatSamples {
            let delta = sample - mean
            variance += delta * delta
        }
        currentBeatStd = (variance / Double(beatSamples.count)).squareRoot()
    }

    private func computeFitRMSE(_ beatSamples: [Double], _ mean: Double, _ a: Double, _ b: Double) -> Double {
        if beatSamples.isEmpty { return 0.0 }
        var sumSquaredError = 0.0
        let N = beatSamples.count
        for n in 0..<N {
            let angle = 2 * Double.pi * Double(n) / Double(N)
            let fitted = mean + a * sin(angle) + b * cos(angle)
            let error = beatSamples[n] - fitted
            sumSquaredError += error * error
        }
        return (sumSquaredError / Double(N)).squareRoot()
    }

    // MARK: Getters (CSV export)
    public func getLastSinSBP() -> Double { lastSinSBP }
    public func getLastSinDBP() -> Double { lastSinDBP }
    public func getLastSinSBPAvg() -> Double { lastSinSBPAvg }
    public func getLastSinDBPAvg() -> Double { lastSinDBPAvg }
    public func getLastDisplayedSinSBP() -> Double { lastDisplayedSinSBP }
    public func getLastDisplayedSinDBP() -> Double { lastDisplayedSinDBP }
    public func getLastDisplayedSinSBPAvg() -> Double { lastDisplayedSinSBPAvg }
    public func getLastDisplayedSinDBPAvg() -> Double { lastDisplayedSinDBPAvg }
    public func getCurrentAmplitude() -> Double { currentA }
    public func getCurrentIBI() -> Double { currentIBI }
    public func getCurrentMean() -> Double { currentMean }
    public func getCurrentPhase() -> Double { currentPhi }
    public func getCurrentHR() -> Double { currentUsedHR }
    public func getCurrentUsedAmplitude() -> Double { currentUsedA }
    public func getCurrentUsedMean() -> Double { currentUsedMean }
    public func getCurrentFitAComponent() -> Double { currentFitAComponent }
    public func getCurrentFitBComponent() -> Double { currentFitBComponent }
    public func getCurrentSinPhi() -> Double { currentSinPhi }
    public func getCurrentCosPhi() -> Double { currentCosPhi }
    public func getCurrentUsedSinPhi() -> Double { currentUsedSinPhi }
    public func getCurrentUsedCosPhi() -> Double { currentUsedCosPhi }
    public func getCurrentFitRMSE() -> Double { currentFitRMSE }
    public func getCurrentBeatSampleCount() -> Int { currentBeatSampleCount }
    public func getCurrentBeatMin() -> Double { currentBeatMin }
    public func getCurrentBeatMax() -> Double { currentBeatMax }
    public func getCurrentBeatRange() -> Double { currentBeatRange }
    public func getCurrentBeatStd() -> Double { currentBeatStd }
    public func getCurrentSystoleRatio() -> Double { currentSystoleRatio }
    public func getCurrentDiastoleRatio() -> Double { currentDiastoleRatio }
    public func getCurrentRawSbp() -> Double { SignalProcessingUtils.clamp(currentConstrainedSbp, 60.0, 200.0) }
    public func getCurrentRawDbp() -> Double { SignalProcessingUtils.clamp(currentConstrainedDbp, 40.0, 150.0) }
    public func getCurrentConstrainedSbp() -> Double { currentConstrainedSbp }
    public func getCurrentConstrainedDbp() -> Double { currentConstrainedDbp }
    public func getCurrentConstraintApplied() -> Int { currentConstraintApplied }
    public func getCurrentClampApplied() -> Int { currentClampApplied }
    public func getCurrentOutputValid() -> Int { currentOutputValid }
    public func getCurrentFeatureClampApplied() -> Int { currentFeatureClampApplied }
    public func getCurrentUsedSmoothedIbi() -> Int { currentUsedSmoothedIbi }
    public func getCurrentSmoothedIbiMs() -> Double { currentSmoothedIbiMs }
    public func getCurrentRejectReason() -> String { currentRejectReason }
    public func getCurrentFeatureClampReason() -> String { currentFeatureClampReason }
    public func getLastMapRaw() -> Double { lastMapRaw }
    public func getLastPpRaw() -> Double { lastPpRaw }
    public func getLastMapSmoothed() -> Double { lastMapSmoothed }
    public func getLastPpSmoothed() -> Double { lastPpSmoothed }
    public func getLastMapCalibrated() -> Double { lastMapCalibrated }
    public func getLastPpCalibrated() -> Double { lastPpCalibrated }
    public func getLastPostprocessApplied() -> Int { lastPostprocessApplied }
}
