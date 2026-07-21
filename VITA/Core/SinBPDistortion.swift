import Foundation

/// Faithful port of `SinBPDistortion.java` — SinBP(D), Distortion-based.
/// Stage 1: RTBP morphology MAP/PP base. Stage 2: residual correction from the asymmetric
/// sine-fit distortion index E. Also produces the ideal-curve series consumed by the UI.
public final class SinBPDistortion {

    private static let BUFFER_SIZE = 90
    private static let AVG_BEATS = 10
    private static let DISPLAY_AVG_BEATS = 5
    private static let FIT_SAMPLES = 64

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
    private var currentE = 0.0
    private var currentRegressionAmplitude = 0.0
    private var currentFitAComponent = 0.0
    private var currentFitBComponent = 0.0
    private var currentSinPhi = 0.0
    private var currentCosPhi = 1.0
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
    private var currentUsedRegressionAmplitude = 0.0
    private var currentUsedHR = 0.0
    private var currentUsedValleyToPeakRelTTP = 0.0
    private var currentUsedPeakToValleyRelTTP = 0.0
    private var currentUsedDistortion = 0.0
    private var currentStiffnessSin = 0.0
    private var currentUsedStiffnessSin = 0.0
    private var currentBaseSbp = 0.0
    private var currentBaseDbp = 0.0
    private var currentSbpCorrection = 0.0
    private var currentDbpCorrection = 0.0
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
    private let postProcessor = BPPostProcessor(.sinBpD)

    private var currentISO = 600
    private weak var logicRef: BaseLogic?
    private var frameRate = 30

    // prepared_training_data.csv support ranges.
    private static let A_SUPPORT_MIN = 1.396092
    private static let A_SUPPORT_MAX = 5.098340
    private static let HR_SUPPORT_MIN = 49.652532
    private static let HR_SUPPORT_MAX = 105.523184
    private static let V2P_SUPPORT_MIN = -0.928772
    private static let V2P_SUPPORT_MAX = -0.270672
    private static let P2V_SUPPORT_MIN = -0.859316
    private static let P2V_SUPPORT_MAX = -0.272260
    private static let E_SUPPORT_MAX = 4.810248
    private static let MAX_ALLOWED_FEATURE_CLAMPS = 1

    public static func getSbpCoefficients() -> [Double] { RealtimeMapPpModels.getSinBpDCombinedSbpCoefficients() }
    public static func getDbpCoefficients() -> [Double] { RealtimeMapPpModels.getSinBpDCombinedDbpCoefficients() }
    public static func getSbpBaseCoefficients() -> [Double] { RealtimeMapPpModels.getRtbpSbpCoefficients() }
    public static func getDbpBaseCoefficients() -> [Double] { RealtimeMapPpModels.getRtbpDbpCoefficients() }
    public static func getSbpCorrectionCoefficients() -> [Double] {
        let combined = RealtimeMapPpModels.getSinBpDCombinedSbpCoefficients()
        let base = RealtimeMapPpModels.getRtbpSbpCoefficients()
        return [combined[0] - base[0], combined[5]]
    }
    public static func getDbpCorrectionCoefficients() -> [Double] {
        let combined = RealtimeMapPpModels.getSinBpDCombinedDbpCoefficients()
        let base = RealtimeMapPpModels.getRtbpDbpCoefficients()
        return [combined[0] - base[0], combined[5]]
    }

    // Ideal-curve state (UI display).
    private var currentMean = 0.0
    private var currentAmplitude = 0.0
    private var currentIBIms = 0.0
    private var idealCurveStartTime: Int64 = 0
    private var idealCurveEndTime: Int64 = 0
    private var hasIdealCurveFlag = false
    private var currentScaledMin = Double.nan
    private var currentScaledMax = Double.nan
    private var currentIdealMin = Double.nan
    private var currentIdealMax = Double.nan
    private var hasScaledCurve = false

    // Phase filtering.
    private var phaseHistory: [Double] = []
    private var lastPhaseShift = 0.0
    private static let MAX_PHASE_CHANGE = Double.pi / 4
    private var consecutiveFailedSyncs = 0
    private static let MAX_FAILED_SYNCS = 3

    private static let PROCESSING_DELAY_MS: Int64 = 100
    private static let PHASE_SHIFT = -Double.pi / 4.0

    /// Listener: (sinSbp, sinDbp, sinSbpAvg, sinDbpAvg)
    public var listener: ((Double, Double, Double, Double) -> Void)?
    public func setListener(_ l: ((Double, Double, Double, Double) -> Void)?) { self.listener = l }

    public func hasIdealCurve() -> Bool { hasIdealCurveFlag }

    public func getIdealCurveValueByRelativePosition(_ relativePosition: Double) -> Double {
        if !hasIdealCurveFlag || currentIBIms <= 0 {
            return Double.nan
        }
        let tNorm = relativePosition * currentIBIms
        let sNorm = asymmetricSineBasis(tNorm, currentIBIms)
        return currentMean + currentAmplitude * sNorm
    }

    public func updateScaledCurveRange(_ observedMin: Double, _ observedMax: Double,
                                       _ idealMin: Double, _ idealMax: Double) {
        if observedMin.isNaN || observedMax.isNaN || observedMax <= observedMin ||
            idealMin.isNaN || idealMax.isNaN || idealMax <= idealMin {
            hasScaledCurve = false
            return
        }
        currentScaledMin = observedMin
        currentScaledMax = observedMax
        currentIdealMin = idealMin
        currentIdealMax = idealMax
        hasScaledCurve = true
    }

    public func getScaledIdealCurveValueByRelativePosition(_ relativePosition: Double) -> Double {
        let baseValue = getIdealCurveValueByRelativePosition(relativePosition)
        if baseValue.isNaN { return Double.nan }
        if !hasScaledCurve { return baseValue }
        let scale = (currentScaledMax - currentScaledMin) / (currentIdealMax - currentIdealMin)
        return currentScaledMin + (baseValue - currentIdealMin) * scale
    }

    public func getCurrentBeatSampleCountForIdeal() -> Int {
        if !hasIdealCurveFlag || idealCurveStartTime == 0 || idealCurveEndTime == 0 {
            return 0
        }
        let frameInterval = 1000.0 / 30.0
        let duration = Double(idealCurveEndTime - idealCurveStartTime)
        return Int((duration / frameInterval).rounded(.up))
    }

    public func getIdealCurveStartTime() -> Int64 { idealCurveStartTime }
    public func getIdealCurveEndTime() -> Int64 { idealCurveEndTime }
    public func getCurrentMean() -> Double { currentMean }

    public func updateISO(_ iso: Int) { self.currentISO = iso }
    private func isDetectionValid() -> Bool { currentISO >= 300 }

    public func setLogicRef(_ logic: BaseLogic?) {
        self.logicRef = logic
        if let logic = logic {
            logic.setSinBPCallback { [weak self] cg, ts in self?.update(cg, ts) }
        }
    }

    public func setFrameRate(_ fps: Int) { self.frameRate = fps }

    public init() {}

    public func update(_ correctedGreenValue: Double, _ timestampMs: Int64) {
        if !isDetectionValid() { return }
        ppgBuffer.append(correctedGreenValue)
        timeBuffer.append(timestampMs)
        if ppgBuffer.count > SinBPDistortion.BUFFER_SIZE {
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
            return SinBPDistortion.REFRACTORY_PERIOD_MS
        }
        let adaptiveMs = Int64((referenceIbiMs * SinBPDistortion.ADAPTIVE_REFRACTORY_RATIO).rounded())
        return max(SinBPDistortion.REFRACTORY_PERIOD_MS, min(SinBPDistortion.MAX_REFRACTORY_PERIOD_MS, adaptiveMs))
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
        let requiredProminence = max(SinBPDistortion.MIN_PEAK_PROMINENCE, localRange * SinBPDistortion.MIN_PEAK_PROMINENCE_RATIO)
        return prominence >= requiredProminence
    }

    private func processPeak(_ peakValue: Double, _ peakTime: Int64) {
        currentRejectReason = "ok"
        currentOutputValid = 0
        currentConstraintApplied = 0
        currentClampApplied = 0
        currentSmoothedIbiMs = 0
        currentUsedSmoothedIbi = 0
        currentUsedRegressionAmplitude = 0
        currentUsedHR = 0
        currentUsedValleyToPeakRelTTP = 0
        currentUsedPeakToValleyRelTTP = 0
        currentUsedDistortion = 0
        currentStiffnessSin = 0
        currentUsedStiffnessSin = 0
        currentBaseSbp = 0
        currentBaseDbp = 0
        currentSbpCorrection = 0
        currentDbpCorrection = 0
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
        let systoleRatio = ratios[0]
        let diastoleRatio = ratios[1]
        currentSystoleRatio = systoleRatio
        currentDiastoleRatio = diastoleRatio

        fitSineWave(beatSamples, ibi)

        let stableReferenceIbi = getStableIbiReferenceMs()
        let invalidBeatReason = SignalProcessingUtils.getInvalidBeatReason(ibi, currentA, stableReferenceIbi)
        if invalidBeatReason != "ok" {
            currentRejectReason = invalidBeatReason
            advanceBeatState(peakValue, peakTime)
            return
        }

        calculateDistortion(beatSamples, beatTimes, currentA, currentPhi, ibi, systoleRatio, diastoleRatio)

        estimateBP(ibi, currentE)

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

    private func fitSineWave(_ beatSamples: [Double], _ ibi: Double) {
        let resampled = SignalProcessingUtils.resampleBeat(beatSamples, SinBPDistortion.FIT_SAMPLES)
        let N = resampled.count
        var a = 0.0, b = 0.0
        for n in 0..<N {
            let angle = 2 * Double.pi * Double(n) / Double(N)
            a += resampled[n] * sin(angle)
            b += resampled[n] * cos(angle)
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
    }

    /// Asymmetric sine basis with explicit systole/diastole ratios; returns [0,1], peak at t=0.
    private func asymmetricSineBasis(_ t: Double, _ T: Double, _ systoleRatio: Double, _ diastoleRatio: Double) -> Double {
        let phase = t.truncatingRemainder(dividingBy: T) / T
        var value: Double
        if phase <= diastoleRatio {
            let angle = phase * (1.0 / diastoleRatio) * Double.pi
            value = cos(angle + SinBPDistortion.PHASE_SHIFT)
        } else {
            let angle = Double.pi + (phase - diastoleRatio) * (1.0 / systoleRatio) * Double.pi
            value = cos(angle + SinBPDistortion.PHASE_SHIFT)
        }
        return (value + 1.0) / 2.0
    }

    private func asymmetricSineBasis(_ t: Double, _ T: Double) -> Double {
        return asymmetricSineBasis(t, T, currentSystoleRatio, currentDiastoleRatio)
    }

    private func calculateDistortion(_ beatSamples: [Double], _ beatTimes: [Int64], _ A: Double, _ phi: Double, _ ibi: Double,
                                     _ systoleRatio: Double, _ diastoleRatio: Double) {
        if A < 1e-6 {
            currentE = 0
            return
        }
        var mean = 0.0
        for sample in beatSamples { mean += sample }
        mean /= Double(beatSamples.count)

        var sumSquaredError = 0.0
        let N = beatSamples.count
        let T = ibi
        for i in 0..<N {
            let t = Double(i) * T / Double(N)
            let sNorm = asymmetricSineBasis(t, T, systoleRatio, diastoleRatio)
            let idealValue = mean + A * sNorm
            let error = beatSamples[i] - idealValue
            sumSquaredError += error * error
        }
        currentE = (sumSquaredError / Double(N)).squareRoot()

        currentMean = mean
        currentAmplitude = A
        currentIBIms = T

        let peakPhaseTime = findPeakPhaseInBeat(beatSamples, beatTimes, T, systoleRatio, diastoleRatio)
        let phaseOffset = calculatePhaseOffset(peakPhaseTime, T)
        _ = applyPhaseFiltering(phaseOffset, T)

        idealCurveStartTime = previousPeakTime
        idealCurveEndTime = lastPeakTime
        hasIdealCurveFlag = true
    }

    private func estimateBP(_ ibi: Double, _ E: Double) {
        var hr = 0.0
        if let logicRef = logicRef, !logicRef.smoothedIbi.isEmpty {
            let lastSmoothedIbi = logicRef.getLastSmoothedIbi()
            if lastSmoothedIbi > 0 {
                hr = 60000.0 / lastSmoothedIbi
                currentSmoothedIbiMs = lastSmoothedIbi
                currentUsedSmoothedIbi = 1
            } else {
                hr = 60000.0 / ibi
            }
        } else {
            hr = 60000.0 / ibi
        }

        let valleyToPeakRelTTP = logicRef?.averageValleyToPeakRelTTP ?? 0.0
        let peakToValleyRelTTP = logicRef?.averagePeakToValleyRelTTP ?? 0.0
        let regressionAmplitude = logicRef?.averageValleyToPeakAmplitude ?? 0.0
        currentRegressionAmplitude = regressionAmplitude

        let relTtpReason = SignalProcessingUtils.getRelTtpConsistencyReason(valleyToPeakRelTTP, peakToValleyRelTTP)
        if relTtpReason != "ok" {
            currentRejectReason = relTtpReason
            return
        }

        var featureClampReason = ""
        let usedRegressionAmplitude = FeatureClampUtils.clampFeature("A", regressionAmplitude, SinBPDistortion.A_SUPPORT_MIN, SinBPDistortion.A_SUPPORT_MAX, &featureClampReason)
        let usedHr = FeatureClampUtils.clampFeature("HR", hr, SinBPDistortion.HR_SUPPORT_MIN, SinBPDistortion.HR_SUPPORT_MAX, &featureClampReason)
        let usedValleyToPeakRelTTP = FeatureClampUtils.clampFeature("V2P_relTTP", valleyToPeakRelTTP, SinBPDistortion.V2P_SUPPORT_MIN, SinBPDistortion.V2P_SUPPORT_MAX, &featureClampReason)
        let usedPeakToValleyRelTTP = FeatureClampUtils.clampFeature("P2V_relTTP", peakToValleyRelTTP, SinBPDistortion.P2V_SUPPORT_MIN, SinBPDistortion.P2V_SUPPORT_MAX, &featureClampReason)
        let usedE = FeatureClampUtils.clampUpperFeature("E", E, SinBPDistortion.E_SUPPORT_MAX, &featureClampReason)
        currentUsedRegressionAmplitude = usedRegressionAmplitude
        currentUsedHR = usedHr
        currentUsedValleyToPeakRelTTP = usedValleyToPeakRelTTP
        currentUsedPeakToValleyRelTTP = usedPeakToValleyRelTTP
        currentUsedDistortion = usedE
        currentStiffnessSin = 0.0
        currentUsedStiffnessSin = 0.0
        currentFeatureClampApplied = !featureClampReason.isEmpty ? 1 : 0
        currentFeatureClampReason = !featureClampReason.isEmpty ? featureClampReason : "ok"
        if FeatureClampUtils.countFeatureClampSegments(featureClampReason) > SinBPDistortion.MAX_ALLOWED_FEATURE_CLAMPS {
            currentRejectReason = "feature_support_violation"
            return
        }

        let basePrediction = RealtimeMapPpModels.predictRtbp(usedRegressionAmplitude, usedHr, usedValleyToPeakRelTTP, usedPeakToValleyRelTTP)
        let prediction = RealtimeMapPpModels.predictSinBpD(usedRegressionAmplitude, usedHr, usedValleyToPeakRelTTP, usedPeakToValleyRelTTP, usedE)
        let sbpBase = basePrediction.sbpModelRaw
        let dbpBase = basePrediction.dbpModelRaw
        let sbpCorrection = prediction.sbpModelRaw - sbpBase
        let dbpCorrection = prediction.dbpModelRaw - dbpBase
        currentBaseSbp = sbpBase
        currentBaseDbp = dbpBase
        currentSbpCorrection = sbpCorrection
        currentDbpCorrection = dbpCorrection

        let sbpRefined = prediction.sbpFinal
        let dbpRefined = prediction.dbpFinal
        currentRawSbp = prediction.sbpModelRaw
        currentRawDbp = prediction.dbpModelRaw
        currentConstraintApplied = prediction.sbpModelRaw < prediction.dbpModelRaw + 20.0 ? 1 : 0
        currentClampApplied = (abs(prediction.sbpFinal - prediction.sbpModelRaw) > 1e-9
            || abs(prediction.dbpFinal - prediction.dbpModelRaw) > 1e-9) ? 1 : 0
        currentConstrainedSbp = sbpRefined
        currentConstrainedDbp = dbpRefined

        let invalidBpReason = SignalProcessingUtils.getInvalidBPReason(sbpRefined, dbpRefined)
        if invalidBpReason != "ok" {
            currentRejectReason = invalidBpReason
            return
        }
        currentOutputValid = 1
        currentRejectReason = "ok"

        updateHistory(sbpRefined, dbpRefined)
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
        if sinSbpHist.count > SinBPDistortion.AVG_BEATS { sinSbpHist.removeFirst() }
        sinDbpHist.append(dbp)
        if sinDbpHist.count > SinBPDistortion.AVG_BEATS { sinDbpHist.removeFirst() }
        displayedSbpHist.append(displayedSbp)
        if displayedSbpHist.count > SinBPDistortion.DISPLAY_AVG_BEATS { displayedSbpHist.removeFirst() }
        displayedDbpHist.append(displayedDbp)
        if displayedDbpHist.count > SinBPDistortion.DISPLAY_AVG_BEATS { displayedDbpHist.removeFirst() }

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

    private func calculatePhaseOffset(_ peakPhaseTime: Double, _ T: Double) -> Double {
        var phaseOffset = -peakPhaseTime
        while phaseOffset < 0 { phaseOffset += T }
        while phaseOffset >= T { phaseOffset -= T }
        return phaseOffset
    }

    private func applyPhaseFiltering(_ rawPhaseTime: Double, _ ibi: Double) -> Double {
        let hr = 60000.0 / ibi

        let filterWeight: Double
        if hr < 70 {
            filterWeight = 0.5
        } else if hr < 90 {
            filterWeight = 0.6
        } else {
            filterWeight = 0.7
        }

        var phaseDifference = rawPhaseTime - lastPhaseShift

        var maxChange = SinBPDistortion.MAX_PHASE_CHANGE
        if hr < 70 {
            maxChange = SinBPDistortion.MAX_PHASE_CHANGE * 1.5
        }

        if abs(phaseDifference) > maxChange {
            let sign = (phaseDifference > 0) ? 1.0 : (phaseDifference < 0 ? -1.0 : 0.0)
            phaseDifference = sign * maxChange
            consecutiveFailedSyncs += 1
        } else {
            consecutiveFailedSyncs = 0
        }

        if consecutiveFailedSyncs >= SinBPDistortion.MAX_FAILED_SYNCS {
            lastPhaseShift = rawPhaseTime
            phaseHistory.removeAll()
            phaseHistory.append(rawPhaseTime)
            consecutiveFailedSyncs = 0
            return rawPhaseTime
        }

        let adjustedPhaseTime = lastPhaseShift + phaseDifference * filterWeight

        phaseHistory.append(adjustedPhaseTime)
        if phaseHistory.count > 3 {
            phaseHistory.removeFirst()
        }

        var sum = 0.0
        for phase in phaseHistory { sum += phase }
        let filteredPhaseTime = sum / Double(phaseHistory.count)

        lastPhaseShift = filteredPhaseTime
        return filteredPhaseTime
    }

    private func findPeakPhaseInBeat(_ beatSamples: [Double], _ beatTimes: [Int64],
                                     _ T: Double, _ systoleRatio: Double, _ diastoleRatio: Double) -> Double {
        let N = beatSamples.count
        if N < 3 { return 0.0 }
        let searchRange = max(3, Int(Double(N) * 0.2))
        var peakIndex = 0
        var maxValue = -Double.infinity
        var i = 0
        while i < searchRange && i < N {
            if beatSamples[i] > maxValue {
                maxValue = beatSamples[i]
                peakIndex = i
            }
            i += 1
        }
        let peakTime = beatTimes[peakIndex]
        let startTime = beatTimes[0]
        var peakPhaseTime = Double(peakTime - startTime)
        while peakPhaseTime < 0 { peakPhaseTime += T }
        while peakPhaseTime >= T { peakPhaseTime -= T }
        return peakPhaseTime
    }

    public func reset() {
        ppgBuffer.removeAll()
        timeBuffer.removeAll()
        sinSbpHist.removeAll()
        sinDbpHist.removeAll()
        displayedSbpHist.removeAll()
        displayedDbpHist.removeAll()
        postProcessor.reset()

        phaseHistory.removeAll()
        lastPhaseShift = 0.0
        consecutiveFailedSyncs = 0

        lastPeakValue = 0; lastPeakTime = 0; previousPeakTime = 0; previousPeakValue = 0
        currentSystoleRatio = 1.0 / 3.0; currentDiastoleRatio = 2.0 / 3.0
        currentA = 0; currentIBI = 0; currentPhi = 0; currentE = 0
        currentRegressionAmplitude = 0; currentFitAComponent = 0; currentFitBComponent = 0
        currentSinPhi = 0; currentCosPhi = 1
        currentBeatSampleCount = 0; currentBeatMin = 0; currentBeatMax = 0; currentBeatRange = 0; currentBeatStd = 0
        currentRawSbp = 0; currentRawDbp = 0; currentConstrainedSbp = 0; currentConstrainedDbp = 0
        currentConstraintApplied = 0; currentClampApplied = 0; currentOutputValid = 0
        currentUsedSmoothedIbi = 0; currentSmoothedIbiMs = 0
        currentUsedRegressionAmplitude = 0; currentUsedHR = 0
        currentUsedValleyToPeakRelTTP = 0; currentUsedPeakToValleyRelTTP = 0
        currentUsedDistortion = 0; currentStiffnessSin = 0; currentUsedStiffnessSin = 0
        currentBaseSbp = 0; currentBaseDbp = 0; currentSbpCorrection = 0; currentDbpCorrection = 0
        currentFeatureClampApplied = 0; currentFeatureClampReason = "reset"; currentRejectReason = "reset"
        lastSinSBP = 0; lastSinDBP = 0; lastSinSBPAvg = 0; lastSinDBPAvg = 0
        lastDisplayedSinSBP = 0; lastDisplayedSinDBP = 0; lastDisplayedSinSBPAvg = 0; lastDisplayedSinDBPAvg = 0
        lastMapRaw = 0; lastPpRaw = 0; lastMapSmoothed = 0; lastPpSmoothed = 0; lastMapCalibrated = 0; lastPpCalibrated = 0
        lastPostprocessApplied = 0; lastValidIBI = 0
        hasIdealCurveFlag = false; idealCurveStartTime = 0; idealCurveEndTime = 0
        hasScaledCurve = false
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
    public func getCurrentRegressionAmplitude() -> Double { currentRegressionAmplitude }
    public func getCurrentIBI() -> Double { currentIBI }
    public func getCurrentDistortion() -> Double { currentE }
    public func getCurrentHR() -> Double { currentUsedHR }
    public func getCurrentValleyToPeakRelTTP() -> Double { logicRef?.averageValleyToPeakRelTTP ?? 0.0 }
    public func getCurrentPeakToValleyRelTTP() -> Double { logicRef?.averagePeakToValleyRelTTP ?? 0.0 }
    public func getCurrentUsedRegressionAmplitude() -> Double { currentUsedRegressionAmplitude }
    public func getCurrentUsedValleyToPeakRelTTP() -> Double { currentUsedValleyToPeakRelTTP }
    public func getCurrentUsedPeakToValleyRelTTP() -> Double { currentUsedPeakToValleyRelTTP }
    public func getCurrentUsedDistortion() -> Double { currentUsedDistortion }
    public func getCurrentStiffnessSin() -> Double { currentStiffnessSin }
    public func getCurrentUsedStiffnessSin() -> Double { currentUsedStiffnessSin }
    public func getCurrentBaseSbp() -> Double { currentBaseSbp }
    public func getCurrentBaseDbp() -> Double { currentBaseDbp }
    public func getCurrentSbpCorrection() -> Double { currentSbpCorrection }
    public func getCurrentDbpCorrection() -> Double { currentDbpCorrection }
    public func getLastMapRaw() -> Double { lastMapRaw }
    public func getLastPpRaw() -> Double { lastPpRaw }
    public func getLastMapSmoothed() -> Double { lastMapSmoothed }
    public func getLastPpSmoothed() -> Double { lastPpSmoothed }
    public func getLastMapCalibrated() -> Double { lastMapCalibrated }
    public func getLastPpCalibrated() -> Double { lastPpCalibrated }
    public func getLastPostprocessApplied() -> Int { lastPostprocessApplied }
    public func getCurrentPhi() -> Double { currentPhi }
    public func getCurrentSinPhi() -> Double { currentSinPhi }
    public func getCurrentCosPhi() -> Double { currentCosPhi }
    public func getCurrentFitAComponent() -> Double { currentFitAComponent }
    public func getCurrentFitBComponent() -> Double { currentFitBComponent }
    public func getCurrentBeatWindowSampleCount() -> Int { currentBeatSampleCount }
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
}
