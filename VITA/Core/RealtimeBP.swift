import Foundation

/// Faithful port of `RealtimeBP.java`.
/// PPG-morphology real-time BP estimator (RTBP): MAP/PP linear regression → SBP/DBP.
public final class RealtimeBP {

    private static let AVG_BEATS = 10
    private static let DISPLAY_AVG_BEATS = 5

    private var sbpHist: [Double] = []
    private var dbpHist: [Double] = []
    private var displayedSbpHist: [Double] = []
    private var displayedDbpHist: [Double] = []
    private let postProcessor = BPPostProcessor(.rtbp)

    private var currentISO = 600
    private var isDetectionEnabled = true
    private var lastValidHr = 0.0

    private var frameRate = 30

    private var lastUpdateTime: Int64 = 0

    public func setFrameRate(_ fps: Int) { self.frameRate = fps }

    /// Listener: (sbp, dbp, sbpAvg, dbpAvg)
    public var listener: ((Double, Double, Double, Double) -> Void)?
    public func setListener(_ l: ((Double, Double, Double, Double) -> Void)?) { self.listener = l }

    public func updateISO(_ iso: Int) { self.currentISO = iso }

    private var lastSbp = 0.0, lastDbp = 0.0, lastSbpAvg = 0.0, lastDbpAvg = 0.0
    private var lastDisplayedSbp = 0.0, lastDisplayedDbp = 0.0, lastDisplayedSbpAvg = 0.0, lastDisplayedDbpAvg = 0.0
    private var lastMapRaw = 0.0, lastPpRaw = 0.0, lastMapSmoothed = 0.0, lastPpSmoothed = 0.0, lastMapCalibrated = 0.0, lastPpCalibrated = 0.0
    private var lastPostprocessApplied = 0
    private var lastValleyToPeakRelTTP = 0.0
    private var lastPeakToValleyRelTTP = 0.0
    private var lastAmplitude = 0.0
    private var lastInputIbiMs = 0.0
    private var lastSmoothedIbiMs = 0.0
    private var lastUsedSmoothedIbi = 0
    private var lastUsedAmplitude = 0.0
    private var lastUsedHr = 0.0
    private var lastUsedValleyToPeakRelTTP = 0.0
    private var lastUsedPeakToValleyRelTTP = 0.0
    private var lastRawSbp = 0.0
    private var lastRawDbp = 0.0
    private var lastClampApplied = 0
    private var lastOutputValid = 0
    private var lastFeatureClampApplied = 0
    private var lastFeatureClampReason = "init"
    private var lastRejectReason = "init"

    // prepared_training_data.csv 1-99 percentile support.
    private static let A_SUPPORT_MIN = 0.838976
    private static let A_SUPPORT_MAX = 9.636604
    private static let HR_SUPPORT_MIN = 59.436808
    private static let HR_SUPPORT_MAX = 108.624444
    private static let V2P_SUPPORT_MIN = -0.928772
    private static let V2P_SUPPORT_MAX = -0.355472
    private static let P2V_SUPPORT_MIN = -0.859316
    private static let P2V_SUPPORT_MAX = -0.272260

    public static func getSbpCoefficients() -> [Double] { RealtimeMapPpModels.getRtbpSbpCoefficients() }
    public static func getDbpCoefficients() -> [Double] { RealtimeMapPpModels.getRtbpDbpCoefficients() }

    public init() {}

    /// Callback from BaseLogic: (correctedGreenValue 0–100%, smoothedIbiMs).
    public func update(_ correctedGreenValue: Double, _ smoothedIbiMs: Double) {
        if currentISO < 300 {
            lastOutputValid = 0
            lastRejectReason = "low_iso"
            return
        }
        estimateAndNotify(smoothedIbiMs)
    }

    private func estimateAndNotify(_ ibiMs: Double) {
        if currentISO < 300 { return }
        lastInputIbiMs = ibiMs

        let valleyToPeakRelTTP = logicRef?.averageValleyToPeakRelTTP ?? 0.0
        let peakToValleyRelTTP = logicRef?.averagePeakToValleyRelTTP ?? 0.0
        let amplitude = logicRef?.averageValleyToPeakAmplitude ?? 0.0

        lastValleyToPeakRelTTP = valleyToPeakRelTTP
        lastPeakToValleyRelTTP = peakToValleyRelTTP
        lastAmplitude = amplitude

        let relTtpReason = SignalProcessingUtils.getRelTtpConsistencyReason(valleyToPeakRelTTP, peakToValleyRelTTP)
        if relTtpReason != "ok" {
            lastOutputValid = 0
            lastRejectReason = relTtpReason
            return
        }

        var hr = 0.0
        if let logicRef = logicRef, !logicRef.smoothedIbi.isEmpty {
            let lastSmoothedIbi = logicRef.getLastSmoothedIbi()
            if lastSmoothedIbi > 0 {
                hr = 60000.0 / lastSmoothedIbi
                lastSmoothedIbiMs = lastSmoothedIbi
                lastUsedSmoothedIbi = 1
            } else {
                hr = 60000.0 / ibiMs
                lastSmoothedIbiMs = 0.0
                lastUsedSmoothedIbi = 0
            }
        } else {
            hr = 60000.0 / ibiMs
            lastSmoothedIbiMs = 0.0
            lastUsedSmoothedIbi = 0
        }

        if hr > 0 {
            lastValidHr = hr
        }

        var featureClampReason = ""
        let usedAmplitude = FeatureClampUtils.clampFeature("A", amplitude, RealtimeBP.A_SUPPORT_MIN, RealtimeBP.A_SUPPORT_MAX, &featureClampReason)
        let usedHr = FeatureClampUtils.clampFeature("HR", hr, RealtimeBP.HR_SUPPORT_MIN, RealtimeBP.HR_SUPPORT_MAX, &featureClampReason)
        let usedValleyToPeakRelTTP = FeatureClampUtils.clampFeature("V2P_relTTP", valleyToPeakRelTTP, RealtimeBP.V2P_SUPPORT_MIN, RealtimeBP.V2P_SUPPORT_MAX, &featureClampReason)
        let usedPeakToValleyRelTTP = FeatureClampUtils.clampFeature("P2V_relTTP", peakToValleyRelTTP, RealtimeBP.P2V_SUPPORT_MIN, RealtimeBP.P2V_SUPPORT_MAX, &featureClampReason)
        lastUsedAmplitude = usedAmplitude
        lastUsedHr = usedHr
        lastUsedValleyToPeakRelTTP = usedValleyToPeakRelTTP
        lastUsedPeakToValleyRelTTP = usedPeakToValleyRelTTP
        lastFeatureClampApplied = !featureClampReason.isEmpty ? 1 : 0
        lastFeatureClampReason = !featureClampReason.isEmpty ? featureClampReason : "ok"

        let prediction = RealtimeMapPpModels.predictRtbp(usedAmplitude, usedHr, usedValleyToPeakRelTTP, usedPeakToValleyRelTTP)
        let sbp = prediction.sbpFinal
        let dbp = prediction.dbpFinal
        lastRawSbp = prediction.sbpModelRaw
        lastRawDbp = prediction.dbpModelRaw

        lastClampApplied = (abs(prediction.sbpFinal - prediction.sbpModelRaw) > 1e-9
            || abs(prediction.dbpFinal - prediction.dbpModelRaw) > 1e-9) ? 1 : 0
        lastOutputValid = 1
        lastRejectReason = "ok"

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
        lastDisplayedSbp = displayedSbp
        lastDisplayedDbp = displayedDbp

        lastSbp = sbp
        lastDbp = dbp
        sbpHist.append(sbp)
        if sbpHist.count > RealtimeBP.AVG_BEATS { sbpHist.removeFirst() }
        dbpHist.append(dbp)
        if dbpHist.count > RealtimeBP.AVG_BEATS { dbpHist.removeFirst() }
        displayedSbpHist.append(displayedSbp)
        if displayedSbpHist.count > RealtimeBP.DISPLAY_AVG_BEATS { displayedSbpHist.removeFirst() }
        displayedDbpHist.append(displayedDbp)
        if displayedDbpHist.count > RealtimeBP.DISPLAY_AVG_BEATS { displayedDbpHist.removeFirst() }

        let sbpAvg = SignalProcessingUtils.robustAverage(sbpHist)
        let dbpAvg = SignalProcessingUtils.robustAverage(dbpHist)
        let displayedSbpAvg = SignalProcessingUtils.robustAverage(displayedSbpHist)
        let displayedDbpAvg = SignalProcessingUtils.robustAverage(displayedDbpHist)
        lastSbpAvg = sbpAvg
        lastDbpAvg = dbpAvg
        lastDisplayedSbpAvg = displayedSbpAvg
        lastDisplayedDbpAvg = displayedDbpAvg

        listener?(displayedSbp, displayedDbp, displayedSbpAvg, displayedDbpAvg)
    }

    private weak var logicRef: BaseLogic?

    public func setLogicRef(_ logic: BaseLogic?) {
        self.logicRef = logic
        if let logic = logic {
            logic.setBPFrameCallback { [weak self] cg, ibi in self?.update(cg, ibi) }
        }
    }

    public func reset() {
        sbpHist.removeAll()
        dbpHist.removeAll()
        displayedSbpHist.removeAll()
        displayedDbpHist.removeAll()
        postProcessor.reset()

        lastSbp = 0.0; lastDbp = 0.0; lastSbpAvg = 0.0; lastDbpAvg = 0.0
        lastDisplayedSbp = 0.0; lastDisplayedDbp = 0.0; lastDisplayedSbpAvg = 0.0; lastDisplayedDbpAvg = 0.0
        lastMapRaw = 0.0; lastPpRaw = 0.0; lastMapSmoothed = 0.0; lastPpSmoothed = 0.0; lastMapCalibrated = 0.0; lastPpCalibrated = 0.0
        lastPostprocessApplied = 0
        lastValleyToPeakRelTTP = 0.0; lastPeakToValleyRelTTP = 0.0; lastAmplitude = 0.0
        lastInputIbiMs = 0.0; lastSmoothedIbiMs = 0.0; lastUsedSmoothedIbi = 0
        lastUsedAmplitude = 0.0; lastUsedHr = 0.0; lastUsedValleyToPeakRelTTP = 0.0; lastUsedPeakToValleyRelTTP = 0.0
        lastRawSbp = 0.0; lastRawDbp = 0.0; lastClampApplied = 0; lastOutputValid = 0
        lastFeatureClampApplied = 0; lastFeatureClampReason = "reset"; lastRejectReason = "reset"
        lastUpdateTime = 0
    }

    // MARK: Getters (CSV export)
    public func getLastSbp() -> Double { lastSbp }
    public func getLastDbp() -> Double { lastDbp }
    public func getLastSbpAvg() -> Double { lastSbpAvg }
    public func getLastDbpAvg() -> Double { lastDbpAvg }
    public func getLastDisplayedSbp() -> Double { lastDisplayedSbp }
    public func getLastDisplayedDbp() -> Double { lastDisplayedDbp }
    public func getLastDisplayedSbpAvg() -> Double { lastDisplayedSbpAvg }
    public func getLastDisplayedDbpAvg() -> Double { lastDisplayedDbpAvg }
    public func getLastAmplitude() -> Double { lastAmplitude }
    public func getLastValidHr() -> Double { lastValidHr }
    public func getLastValleyToPeakRelTTP() -> Double { lastValleyToPeakRelTTP }
    public func getLastPeakToValleyRelTTP() -> Double { lastPeakToValleyRelTTP }
    public func getLastInputIbiMs() -> Double { lastInputIbiMs }
    public func getLastSmoothedIbiMs() -> Double { lastSmoothedIbiMs }
    public func getLastUsedSmoothedIbi() -> Int { lastUsedSmoothedIbi }
    public func getLastUsedAmplitude() -> Double { lastUsedAmplitude }
    public func getLastUsedHr() -> Double { lastUsedHr }
    public func getLastUsedValleyToPeakRelTTP() -> Double { lastUsedValleyToPeakRelTTP }
    public func getLastUsedPeakToValleyRelTTP() -> Double { lastUsedPeakToValleyRelTTP }
    /// "raw" export unified to clamped final BP for cross-pipeline consistency.
    public func getLastRawSbp() -> Double { lastSbp }
    public func getLastRawDbp() -> Double { lastDbp }
    public func getLastClampApplied() -> Int { lastClampApplied }
    public func getLastOutputValid() -> Int { lastOutputValid }
    public func getLastFeatureClampApplied() -> Int { lastFeatureClampApplied }
    public func getLastFeatureClampReason() -> String { lastFeatureClampReason }
    public func getLastRejectReason() -> String { lastRejectReason }
    public func getLastMapRaw() -> Double { lastMapRaw }
    public func getLastPpRaw() -> Double { lastPpRaw }
    public func getLastMapSmoothed() -> Double { lastMapSmoothed }
    public func getLastPpSmoothed() -> Double { lastPpSmoothed }
    public func getLastMapCalibrated() -> Double { lastMapCalibrated }
    public func getLastPpCalibrated() -> Double { lastPpCalibrated }
    public func getLastPostprocessApplied() -> Int { lastPostprocessApplied }
}
