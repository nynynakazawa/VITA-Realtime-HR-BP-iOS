import Foundation
import UIKit

/// Emits every CSV/JSON artefact the Android `GreenValueAnalyzer` produced.
///
/// STORAGE DIFFERENCE FROM ANDROID: the Java wrote into the shared
/// `Environment.DIRECTORY_DOWNLOADS` folder. iOS apps are sandboxed and have no
/// equivalent shared location, so every file goes into a per-session subfolder
/// of the app's Documents directory. `exportAll` returns the written URLs so a
/// `UIActivityViewController` share sheet can hand them to the analysis machine.
/// File *names* and contents are unchanged.
public enum CsvWriters {

    // MARK: - Session metadata inputs (meta.json fields not held by SessionRecorder)

    public struct SessionMeta {
        public var completed = true
        public var passiveMapPpMode = true
        public var cameraTimestampSource = "unavailable"

        // selftest / phase durations (ms)
        public var forcedPhaseTimelineEnabled = false
        public var forcedPhaseAutoStop = false
        public var placementDurationMs: Int64 = 0
        public var restDurationMs: Int64 = 0
        public var coldDurationMs: Int64 = 0
        public var recoveryDurationMs: Int64 = 0

        // vibration
        public var vibrationEnabled = true
        public var vibrationMode = "continuous"
        public var vibrationOffMs: Int64 = 0
        public var vibrationOnMs: Int64 = 500
        public var vibrationGuardMs: Int64 = 50
        public var vibrationAmplitude = "device_max"
        public var vibrationEffect = ""
        public var vibrationActuatorTypeHint = ""

        // imu
        public var imuAccelSampleRateHintHz: Double = 0
        public var imuGyroSampleRateHintHz: Double = 0
        public var imuAccelName = ""
        public var imuAccelVendor = ""
        public var imuAccelResolution: Double = 0
        public var imuAccelMaximumRange: Double = 0
        public var imuAccelMinDelayUs: Int = 0
        public var imuGyroName = ""
        public var imuGyroVendor = ""
        public var imuGyroResolution: Double = 0
        public var imuGyroMaximumRange: Double = 0
        public var imuGyroMinDelayUs: Int = 0

        // quality gate
        public var qualityGatePassed = false
        public var amplitudeGatePassed = false
        public var exposureGatePassed = false
        public var positionGatePassed = false
        public var areaGatePassed = false
        public var qualityGateStableDurationMs: Int64 = 10_000
        public var qualityGatePpgAmplitudeThreshold = 1.5
        public var qualityGateMinYThreshold = 35.0
        public var qualityGateMaxYThreshold = 200.0
        public var contactAreaBaseline = 16_000.0
        public var contactAreaMax = 18_000.0
        public var contactAreaFull = 18_000.0
        public var referenceDensity = 2.625
        public var deviceDensity: Double = 0
        public var inZoneSampleCount = 64
        public var touchTargetTolerancePx: Double = 0

        // phase timeline (index 0..3)
        public var phaseStartTimesMs: [Int64] = [0, 0, 0, 0]
        public var phaseEndTimesMs: [Int64] = [0, 0, 0, 0]

        // geometry
        public var screenWidthPx: Int = 0
        public var screenHeightPx: Int = 0
        public var overlayWidthPx: Int = 0
        public var overlayHeightPx: Int = 0
        public var cameraHoleCenterX: Double = 0
        public var cameraHoleCenterY: Double = 0
        public var touchTargetCenterX: Double = 0
        public var touchTargetCenterY: Double = 0
        public var touchTargetTopYPx: Double = 0
        public var touchTargetHalfWidthPx: Double = 0
        public var touchTargetHalfHeightPx: Double = 0
        public var cameraToTouchOffsetPx: Double = 0

        public init() {}
    }

    /// The four "current" BP readings the Java IBI CSV samples from the live
    /// estimators at save time (the same value repeats on every row).
    public struct LiveBpSnapshot {
        public var sbp = 0.0, dbp = 0.0, sbpAvg = 0.0, dbpAvg = 0.0
        public var sinSbp = 0.0, sinDbp = 0.0, sinSbpAvg = 0.0, sinDbpAvg = 0.0
        public init() {}
    }

    private static let ROI_CENTER_INSET_RATIO = 0.30
    private static let ROI_SAMPLE_STRIDE = 4

    // MARK: - Entry point

    /// Writes every artefact, mirroring the Java save order:
    /// raw, RTBP, SinBP_M, SinBP_D, wave, IMU, training, meta.
    /// (The IBI and Green+SinWave files are written first, as the Java stop path does.)
    @discardableResult
    public static func exportAll(
        recorder: SessionRecorder,
        baseName: String,
        imuCsv: String?,
        liveBp: LiveBpSnapshot = LiveBpSnapshot(),
        meta: SessionMeta = SessionMeta()
    ) throws -> [URL] {
        let directory = try sessionDirectory(baseName: baseName)
        var written: [URL] = []

        func write(_ suffix: String, _ contents: String) throws {
            let url = directory.appendingPathComponent(baseName + suffix)
            try contents.write(to: url, atomically: true, encoding: .utf8)
            written.append(url)
        }

        if !recorder.recIbi.isEmpty {
            try write("_IBI_data.csv", buildIbiCsv(recorder, liveBp))
        }
        if !recorder.recValue.isEmpty {
            try write("_Green_with_SinWave.csv", buildGreenWithSinWaveCsv(recorder))
        }
        if !(recorder.recValue.isEmpty && recorder.recIbi.isEmpty) {
            try write("_元データ.csv", buildRawDataCsv(recorder))
        }
        if !recorder.recTrainingTs.isEmpty && !recorder.recM1_A.isEmpty {
            try write("_RTBP.csv", buildRtbpCsv(recorder))
        }
        if !recorder.recTrainingTs.isEmpty && !recorder.recM3_A.isEmpty {
            try write("_SinBP_M.csv", buildSinBpMCsv(recorder))
        }
        if !recorder.recTrainingTs.isEmpty && !recorder.recM2_A.isEmpty {
            try write("_SinBP_D.csv", buildSinBpDCsv(recorder))
        }
        try write("_Wave_Data.csv", buildWaveDataCsv(recorder))
        if let imuCsv {
            try write("_IMU_Data.csv", imuCsv)
        }
        // Always written, even with zero beats, so the analysis pipeline can tell
        // an empty session from a missing file.
        try write("_Training_Data.csv", buildTrainingDataCsv(recorder))
        try write("_meta.json", buildSessionMetaJson(recorder, baseName: baseName, meta: meta))

        return written
    }

    public static func sessionDirectory(baseName: String) throws -> URL {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let directory = documents.appendingPathComponent(baseName, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    // MARK: - Formatting helpers

    private static let posix = CsvFormatUtils.posix

    @inline(__always)
    private static func f(_ spec: String, _ value: Double) -> String {
        CsvFormatUtils.fmt(spec, value)
    }

    private static func timeFormatter(_ pattern: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = posix
        formatter.dateFormat = pattern
        return formatter
    }

    private static func date(_ millis: Int64) -> Date {
        Date(timeIntervalSince1970: Double(millis) / 1000.0)
    }

    private static func elapsedSeconds(_ recorder: SessionRecorder, _ timestampMs: Int64) -> Double {
        recorder.recordingStartTime > 0
            ? Double(timestampMs - recorder.recordingStartTime) / 1000.0
            : 0.0
    }

    // MARK: - <name>_IBI_data.csv

    static func buildIbiCsv(_ r: SessionRecorder, _ bp: LiveBpSnapshot) -> String {
        let sdf = timeFormatter("HH:mm:ss.SSS")
        var csv = "IBI, bpmSD, Smoothed IBI, Smoothed BPM, SBP, DBP, SBP_Avg, DBP_Avg, SinSBP, SinDBP, SinSBP_Avg, SinDBP_Avg, Timestamp\n"

        var prevIbi = Double.nan
        for i in 0..<r.recIbi.count {
            let ibi = r.recIbi[i]
            // Rows are emitted only when the IBI value actually changed.
            if !prevIbi.isNaN && ibi == prevIbi { continue }
            prevIbi = ibi

            let ts = sdf.string(from: date(r.recIbiTs.at(i, 0)))
            csv += f("%.2f", ibi) + ", "
            csv += f("%.2f", r.recSd.at(i)) + ", "
            csv += f("%.2f", r.recSmIbi.at(i)) + ", "
            csv += f("%.2f", r.recSmBpm.at(i)) + ", "
            csv += f("%.2f", bp.sbp) + ", "
            csv += f("%.2f", bp.dbp) + ", "
            csv += f("%.2f", bp.sbpAvg) + ", "
            csv += f("%.2f", bp.dbpAvg) + ", "
            csv += f("%.2f", bp.sinSbp) + ", "
            csv += f("%.2f", bp.sinDbp) + ", "
            csv += f("%.2f", bp.sinSbpAvg) + ", "
            csv += f("%.2f", bp.sinDbpAvg) + ", "
            csv += ts + "\n"
        }
        return csv
    }

    // MARK: - <name>_Green_with_SinWave.csv

    static func buildGreenWithSinWaveCsv(_ r: SessionRecorder) -> String {
        let sdf = timeFormatter("HH:mm:ss.SSS")
        var csv = "Green, SinWave, SinAmplitude, SinMean, SinIBI, Timestamp\n"

        for i in 0..<r.recValue.count {
            let ts = sdf.string(from: date(r.recValTs.at(i, 0)))
            csv += f("%.2f", r.recValue[i]) + ", "
            csv += f("%.2f", r.recSinWave.at(i)) + ", "
            csv += f("%.2f", r.recSinAmplitude.at(i)) + ", "
            csv += f("%.2f", r.recSinMean.at(i)) + ", "
            csv += f("%.2f", r.recSinIBI.at(i)) + ", "
            csv += ts + "\n"
        }
        return csv
    }

    // MARK: - <name>_元データ.csv

    static func buildRawDataCsv(_ r: SessionRecorder) -> String {
        var csv = "経過時間_秒, Green, IBI, Smoothed_IBI, bpmSD, Smoothed_BPM\n"

        for i in 0..<r.recIbi.count {
            let ibiTime = r.recIbiTs.at(i, 0)
            let elapsed = elapsedSeconds(r, ibiTime)

            // Match the Green sample whose timestamp is nearest this IBI, within 1000 ms.
            var greenValue = 0.0
            if !r.recValue.isEmpty && !r.recValTs.isEmpty {
                var minDiff = Int64.max
                var closestIdx = 0
                for j in 0..<r.recValTs.count {
                    let diff = abs(r.recValTs[j] - ibiTime)
                    if diff < minDiff {
                        minDiff = diff
                        closestIdx = j
                    }
                }
                if minDiff < 1000 {
                    greenValue = r.recValue.at(closestIdx)
                }
            }

            csv += f("%.3f", elapsed) + ", "
            csv += f("%.2f", greenValue) + ", "
            csv += f("%.2f", r.recIbi[i]) + ", "
            csv += f("%.2f", r.recSmIbi.at(i)) + ", "
            csv += f("%.2f", r.recSd.at(i)) + ", "
            csv += f("%.2f", r.recSmBpm.at(i)) + "\n"
        }
        return csv
    }

    // MARK: - <name>_Wave_Data.csv  (23 columns)

    static func buildWaveDataCsv(_ r: SessionRecorder) -> String {
        var csv = "経過時間_秒, Green, SinWave, Y_mean, U_mean, V_mean, R_mean, G_mean, B_mean, contact_area, touch_pressure, touch_cx, touch_cy, touch_major, touch_minor, touch_valid, phase, press_target, t_elapsed_ns, t_callback_elapsed_ns, vib_state, burst_id, green_raw\n"

        for i in 0..<r.recValue.count {
            let elapsed = elapsedSeconds(r, r.recValTs.at(i, 0))

            // NaN sin-wave placeholders are written as 0.00, as in the Java.
            var sinWaveValue = 0.0
            if i < r.recSinWave.count && !r.recSinWave[i].isNaN {
                sinWaveValue = r.recSinWave[i]
            }

            csv += f("%.3f", elapsed) + ", "
            csv += f("%.2f", r.recValue[i]) + ", "
            csv += f("%.2f", sinWaveValue) + ", "
            csv += f("%.2f", r.recYMean.at(i)) + ", "
            csv += f("%.2f", r.recUMean.at(i)) + ", "
            csv += f("%.2f", r.recVMean.at(i)) + ", "
            csv += f("%.2f", r.recRMean.at(i)) + ", "
            csv += f("%.2f", r.recGMean.at(i)) + ", "
            csv += f("%.2f", r.recBMean.at(i)) + ", "
            csv += f("%.2f", r.recContactArea.at(i)) + ", "
            csv += f("%.4f", r.recTouchPressure.at(i)) + ", "
            csv += f("%.2f", r.recTouchCx.at(i)) + ", "
            csv += f("%.2f", r.recTouchCy.at(i)) + ", "
            csv += f("%.2f", r.recTouchMajor.at(i)) + ", "
            csv += f("%.2f", r.recTouchMinor.at(i)) + ", "
            csv += String(r.recTouchValid.at(i, 0)) + ", "
            csv += String(r.recPhase.at(i, SessionRecorder.PHASE_PLACEMENT)) + ", "
            csv += f("%.4f", r.recPressTarget.at(i)) + ", "
            csv += String(r.recElapsedNs.at(i, 0)) + ", "
            csv += String(r.recCallbackElapsedNs.at(i, 0)) + ", "
            csv += String(r.recVibState.at(i, SessionRecorder.VIB_STATE_OFF)) + ", "
            csv += String(r.recBurstId.at(i, 0)) + ", "
            csv += f("%.4f", r.recGreenRaw.at(i)) + "\n"
        }
        return csv
    }

    // MARK: - <name>_RTBP.csv

    static func buildRtbpCsv(_ r: SessionRecorder) -> String {
        let postResults = BPPostprocessReplay.buildSeries(
            method: .rtbp,
            size: r.recTrainingTs.count,
            sbpSeries: r.recM1_SBP,
            dbpSeries: r.recM1_DBP,
            outputValidSeries: r.recM1_OutputValid,
            rejectReasonSeries: r.recM1_RejectReason)
        let postCoefficients = BPPostProcessor.getCalibrationCoefficients(.rtbp)

        var csv = "経過時間_秒, A, HR, V2P_relTTP, P2V_relTTP, A_used, HR_used, V2P_relTTP_used, P2V_relTTP_used, SBP, DBP, SBP_process, DBP_process, IBI_input_ms, IBI_smoothed_ms, used_smoothed_ibi, SBP_raw, DBP_raw, clamp_applied, feature_clamp_applied, output_valid, feature_clamp_reason, reject_reason, MAP_raw, PP_raw, MAP_smoothed, PP_smoothed, MAP_calibrated, PP_calibrated, SBP_smoothed, DBP_smoothed, SBP_calibrated, DBP_calibrated, postprocess_applied, POST_map_a, POST_map_b, POST_pp_a, POST_pp_b, POST_alpha_map, POST_alpha_pp\n"

        for i in 0..<r.recTrainingTs.count {
            let p = BPPostprocessReplay.getResult(postResults, i)
            let sbp = r.recM1_SBP.at(i)
            let dbp = r.recM1_DBP.at(i)

            csv += f("%.3f", elapsedSeconds(r, r.recTrainingTs[i])) + ", "
            csv += f("%.4f", r.recM1_A.at(i)) + ", "
            csv += f("%.4f", r.recM1_HR.at(i)) + ", "
            csv += f("%.4f", r.recM1_V2P_relTTP.at(i)) + ", "
            csv += f("%.4f", r.recM1_P2V_relTTP.at(i)) + ", "
            csv += f("%.4f", r.recM1_A_Used.at(i)) + ", "
            csv += f("%.4f", r.recM1_HR_Used.at(i)) + ", "
            csv += f("%.4f", r.recM1_V2P_relTTP_Used.at(i)) + ", "
            csv += f("%.4f", r.recM1_P2V_relTTP_Used.at(i)) + ", "
            csv += f("%.2f", sbp) + ", "
            csv += f("%.2f", dbp) + ", "
            // SBP_process / DBP_process intentionally repeat SBP / DBP, as in the Java.
            csv += f("%.2f", sbp) + ", "
            csv += f("%.2f", dbp) + ", "
            csv += f("%.4f", r.recM1_IbiInput.at(i)) + ", "
            csv += f("%.4f", r.recM1_SmoothedIbi.at(i)) + ", "
            csv += String(r.recM1_UsedSmoothedIbi.at(i, 0)) + ", "
            csv += f("%.2f", r.recM1_SBP_Raw.at(i)) + ", "
            csv += f("%.2f", r.recM1_DBP_Raw.at(i)) + ", "
            csv += String(r.recM1_ClampApplied.at(i, 0)) + ", "
            csv += String(r.recM1_FeatureClampApplied.at(i, 0)) + ", "
            csv += String(r.recM1_OutputValid.at(i, 0)) + ", "
            csv += CsvFormatUtils.sanitizeCsvText(r.recM1_FeatureClampReason.at(i, "missing")) + ", "
            csv += CsvFormatUtils.sanitizeCsvText(r.recM1_RejectReason.at(i, "missing")) + ", "
            csv += postprocessColumns(p, postCoefficients) + "\n"
        }
        return csv
    }

    /// The shared MAP/PP postprocess tail: MAP_raw .. POST_alpha_pp (no trailing separator).
    private static func postprocessColumns(_ p: BPPostProcessor.Result, _ c: [Double]) -> String {
        var out = ""
        out += f("%.4f", p.mapRaw) + ", "
        out += f("%.4f", p.ppRaw) + ", "
        out += f("%.4f", p.mapSmoothed) + ", "
        out += f("%.4f", p.ppSmoothed) + ", "
        out += f("%.4f", p.mapCalibrated) + ", "
        out += f("%.4f", p.ppCalibrated) + ", "
        out += f("%.2f", p.sbpSmoothed) + ", "
        out += f("%.2f", p.dbpSmoothed) + ", "
        out += f("%.2f", p.sbpCalibrated) + ", "
        out += f("%.2f", p.dbpCalibrated) + ", "
        out += String(p.postprocessApplied) + ", "
        out += f("%.6f", c.at(0)) + ", "
        out += f("%.6f", c.at(1)) + ", "
        out += f("%.6f", c.at(2)) + ", "
        out += f("%.6f", c.at(3)) + ", "
        out += f("%.6f", BPPostProcessor.getAlphaMap()) + ", "
        out += f("%.6f", BPPostProcessor.getAlphaPp())
        return out
    }

    // MARK: - <name>_SinBP_M.csv

    static func buildSinBpMCsv(_ r: SessionRecorder) -> String {
        let postResults = BPPostprocessReplay.buildSeries(
            method: .sinBpM,
            size: r.recTrainingTs.count,
            sbpSeries: r.recM3_SBP,
            dbpSeries: r.recM3_DBP,
            outputValidSeries: r.recM3_OutputValid,
            rejectReasonSeries: r.recM3_RejectReason)
        let postCoefficients = BPPostProcessor.getCalibrationCoefficients(.sinBpM)

        var csv = "経過時間_秒, A, HR, Mean, Phi, A_used, HR_used, Mean_used, sinPhi_used, cosPhi_used, SBP, DBP, SBP_process, DBP_process, sinPhi, cosPhi, fit_a, fit_b, fit_rmse, IBI_current_ms, IBI_smoothed_ms, used_smoothed_ibi, beat_sample_count, beat_min, beat_max, beat_range, beat_std, systole_ratio, diastole_ratio, SBP_raw, DBP_raw, SBP_attempt_final, DBP_attempt_final, constraint_applied, clamp_applied, feature_clamp_applied, output_valid, feature_clamp_reason, reject_reason, MAP_raw, PP_raw, MAP_smoothed, PP_smoothed, MAP_calibrated, PP_calibrated, SBP_smoothed, DBP_smoothed, SBP_calibrated, DBP_calibrated, postprocess_applied, POST_map_a, POST_map_b, POST_pp_a, POST_pp_b, POST_alpha_map, POST_alpha_pp\n"

        for i in 0..<r.recTrainingTs.count {
            let p = BPPostprocessReplay.getResult(postResults, i)
            let sbp = r.recM3_SBP.at(i)
            let dbp = r.recM3_DBP.at(i)

            csv += f("%.3f", elapsedSeconds(r, r.recTrainingTs[i])) + ", "
            csv += f("%.4f", r.recM3_A.at(i)) + ", "
            csv += f("%.4f", r.recM3_HR.at(i)) + ", "
            csv += f("%.4f", r.recM3_Mean.at(i)) + ", "
            csv += f("%.4f", r.recM3_Phi.at(i)) + ", "
            csv += f("%.4f", r.recM3_A_Used.at(i)) + ", "
            csv += f("%.4f", r.recM3_HR_Used.at(i)) + ", "
            csv += f("%.4f", r.recM3_Mean_Used.at(i)) + ", "
            csv += f("%.4f", r.recM3_SinPhi_Used.at(i)) + ", "
            csv += f("%.4f", r.recM3_CosPhi_Used.finiteAt(i, 1.0)) + ", "
            csv += f("%.2f", sbp) + ", "
            csv += f("%.2f", dbp) + ", "
            csv += f("%.2f", sbp) + ", "
            csv += f("%.2f", dbp) + ", "
            csv += f("%.4f", r.recM3_SinPhi.at(i)) + ", "
            csv += f("%.4f", r.recM3_CosPhi.finiteAt(i, 1.0)) + ", "
            csv += f("%.4f", r.recM3_FitA.at(i)) + ", "
            csv += f("%.4f", r.recM3_FitB.at(i)) + ", "
            csv += f("%.4f", r.recM3_FitRMSE.at(i)) + ", "
            csv += f("%.4f", r.recM3_IbiCurrent.at(i)) + ", "
            csv += f("%.4f", r.recM3_SmoothedIbi.at(i)) + ", "
            csv += String(r.recM3_UsedSmoothedIbi.at(i, 0)) + ", "
            csv += String(r.recM3_BeatSampleCount.at(i, 0)) + ", "
            csv += f("%.4f", r.recM3_BeatMin.at(i)) + ", "
            csv += f("%.4f", r.recM3_BeatMax.at(i)) + ", "
            csv += f("%.4f", r.recM3_BeatRange.at(i)) + ", "
            csv += f("%.4f", r.recM3_BeatStd.at(i)) + ", "
            csv += f("%.4f", r.recM3_SystoleRatio.at(i)) + ", "
            csv += f("%.4f", r.recM3_DiastoleRatio.at(i)) + ", "
            csv += f("%.2f", r.recM3_SBP_Raw.at(i)) + ", "
            csv += f("%.2f", r.recM3_DBP_Raw.at(i)) + ", "
            csv += f("%.2f", r.recM3_SBP_AttemptFinal.at(i)) + ", "
            csv += f("%.2f", r.recM3_DBP_AttemptFinal.at(i)) + ", "
            csv += String(r.recM3_ConstraintApplied.at(i, 0)) + ", "
            csv += String(r.recM3_ClampApplied.at(i, 0)) + ", "
            csv += String(r.recM3_FeatureClampApplied.at(i, 0)) + ", "
            csv += String(r.recM3_OutputValid.at(i, 0)) + ", "
            csv += CsvFormatUtils.sanitizeCsvText(r.recM3_FeatureClampReason.at(i, "missing")) + ", "
            csv += CsvFormatUtils.sanitizeCsvText(r.recM3_RejectReason.at(i, "missing")) + ", "
            csv += postprocessColumns(p, postCoefficients) + "\n"
        }
        return csv
    }

    // MARK: - <name>_SinBP_D.csv

    static func buildSinBpDCsv(_ r: SessionRecorder) -> String {
        let postResults = BPPostprocessReplay.buildSeries(
            method: .sinBpD,
            size: r.recTrainingTs.count,
            sbpSeries: r.recM2_SBP,
            dbpSeries: r.recM2_DBP,
            outputValidSeries: r.recM2_OutputValid,
            rejectReasonSeries: r.recM2_RejectReason)
        let postCoefficients = BPPostProcessor.getCalibrationCoefficients(.sinBpD)
        // Each variant keeps its own smoothing state across the replay.
        let eOnlyPostProcessor = BPPostProcessor(.sinBpD)
        let e2PostProcessor = BPPostProcessor(.sinBpD)
        let localAPostProcessor = BPPostProcessor(.sinBpD)

        let m2SbpCoefficients = SinBPDistortion.getSbpCoefficients()
        let m2DbpCoefficients = SinBPDistortion.getDbpCoefficients()
        let m2SbpBaseCoefficients = SinBPDistortion.getSbpBaseCoefficients()
        let m2DbpBaseCoefficients = SinBPDistortion.getDbpBaseCoefficients()
        let m2SbpCorrectionCoefficients = SinBPDistortion.getSbpCorrectionCoefficients()
        let m2DbpCorrectionCoefficients = SinBPDistortion.getDbpCorrectionCoefficients()

        var csv = "経過時間_秒, A, HR, V2P_relTTP, P2V_relTTP, E, Stiffness, A_used, HR_used, V2P_relTTP_used, P2V_relTTP_used, E_used, Stiffness_used, "
        csv += "SBP, DBP, SBP_process, DBP_process, Mean, Phi, sinPhi, cosPhi, fit_a, fit_b, IBI_current_ms, IBI_smoothed_ms, used_smoothed_ibi, "
        csv += "beat_sample_count, beat_min, beat_max, beat_range, beat_std, systole_ratio, diastole_ratio, "
        csv += "SBP_raw, DBP_raw, SBP_base, DBP_base, SBP_correction, DBP_correction, SBP_attempt_final, DBP_attempt_final, "
        csv += "constraint_applied, clamp_applied, feature_clamp_applied, output_valid, feature_clamp_reason, reject_reason, "
        csv += "M2_SBP_ALPHA0, M2_SBP_ALPHA1, M2_SBP_ALPHA2, M2_SBP_ALPHA3, M2_SBP_ALPHA4, M2_SBP_ALPHA5, "
        csv += "M2_DBP_BETA0, M2_DBP_BETA1, M2_DBP_BETA2, M2_DBP_BETA3, M2_DBP_BETA4, M2_DBP_BETA5, "
        csv += "M2_SBP_BASE_C0, M2_SBP_BASE_C1, M2_SBP_BASE_C2, M2_SBP_BASE_C3, M2_SBP_BASE_C4, "
        csv += "M2_DBP_BASE_D0, M2_DBP_BASE_D1, M2_DBP_BASE_D2, M2_DBP_BASE_D3, M2_DBP_BASE_D4, "
        csv += "M2_SBP_CORR_G0, M2_SBP_CORR_G1, "
        csv += "M2_DBP_CORR_H0, M2_DBP_CORR_H1, "
        csv += "M2_SBP_term_intercept, M2_SBP_term_A, M2_SBP_term_HR, M2_SBP_term_V2P_relTTP, M2_SBP_term_P2V_relTTP, M2_SBP_term_E, "
        csv += "M2_DBP_term_intercept, M2_DBP_term_A, M2_DBP_term_HR, M2_DBP_term_V2P_relTTP, M2_DBP_term_P2V_relTTP, M2_DBP_term_E, "
        csv += "MAP_raw, PP_raw, MAP_smoothed, PP_smoothed, MAP_calibrated, PP_calibrated, SBP_smoothed, DBP_smoothed, SBP_calibrated, DBP_calibrated, postprocess_applied, POST_map_a, POST_map_b, POST_pp_a, POST_pp_b, POST_alpha_map, POST_alpha_pp, "
        CsvFormatUtils.appendVariantHeader(&csv, prefix: SinBPDistortionComparison.METHOD_E_ONLY,
                                           labels: SinBPDistortionComparison.E_ONLY_LABELS)
        csv += ", "
        CsvFormatUtils.appendVariantHeader(&csv, prefix: SinBPDistortionComparison.METHOD_E2,
                                           labels: SinBPDistortionComparison.E2_LABELS)
        csv += ", "
        CsvFormatUtils.appendVariantHeader(&csv, prefix: SinBPDistortionComparison.METHOD_LOCAL_A,
                                           labels: SinBPDistortionComparison.LOCAL_A_LABELS)
        csv += "\n"

        for i in 0..<r.recTrainingTs.count {
            let p = BPPostprocessReplay.getResult(postResults, i)

            let m2A = r.recM2_A.at(i)
            let m2Hr = r.recM2_HR.at(i)
            let m2V2p = r.recM2_V2P_relTTP.at(i)
            let m2P2v = r.recM2_P2V_relTTP.at(i)
            let m2E = r.recM2_E.at(i)
            let m2Stiffness = r.recM2_Stiffness.at(i)
            let m2Sbp = r.recM2_SBP.at(i)
            let m2Dbp = r.recM2_DBP.at(i)
            let m2AUsed = r.recM2_A_Used.finiteAt(i, m2A)
            let m2HrUsed = r.recM2_HR_Used.finiteAt(i, m2Hr)
            let m2V2pUsed = r.recM2_V2P_relTTP_Used.finiteAt(i, m2V2p)
            let m2P2vUsed = r.recM2_P2V_relTTP_Used.finiteAt(i, m2P2v)
            let m2EUsed = r.recM2_E_Used.finiteAt(i, m2E)
            let m2StiffnessUsed = r.recM2_Stiffness_Used.finiteAt(i, m2Stiffness)
            let m2BeatRange = r.recM2_BeatRange.at(i)

            let m2Features = [m2AUsed, m2HrUsed, m2V2pUsed, m2P2vUsed, m2EUsed]
            let m2SbpTerms = CsvFormatUtils.computeLinearTerms(coefficientsWithIntercept: m2SbpCoefficients, features: m2Features)
            let m2DbpTerms = CsvFormatUtils.computeLinearTerms(coefficientsWithIntercept: m2DbpCoefficients, features: m2Features)

            let eOnly = SinBPDistortionComparison.estimateEOnly(m2A, m2Hr, m2V2p, m2P2v, m2E)
            let e2 = SinBPDistortionComparison.estimateE2(m2A, m2Hr, m2V2p, m2P2v, m2E)
            let localA = SinBPDistortionComparison.estimateLocalA(m2BeatRange, m2Hr, m2V2p, m2P2v, m2E)
            let eOnlyPost = CsvFormatUtils.buildVariantPostprocessResult(eOnlyPostProcessor, eOnly)
            let e2Post = CsvFormatUtils.buildVariantPostprocessResult(e2PostProcessor, e2)
            let localAPost = CsvFormatUtils.buildVariantPostprocessResult(localAPostProcessor, localA)

            csv += f("%.3f", elapsedSeconds(r, r.recTrainingTs[i])) + ", "
            csv += f("%.4f", m2A) + ", "
            csv += f("%.4f", m2Hr) + ", "
            csv += f("%.4f", m2V2p) + ", "
            csv += f("%.4f", m2P2v) + ", "
            csv += f("%.4f", m2E) + ", "
            csv += f("%.4f", m2Stiffness) + ", "
            csv += f("%.4f", m2AUsed) + ", "
            csv += f("%.4f", m2HrUsed) + ", "
            csv += f("%.4f", m2V2pUsed) + ", "
            csv += f("%.4f", m2P2vUsed) + ", "
            csv += f("%.4f", m2EUsed) + ", "
            csv += f("%.4f", m2StiffnessUsed) + ", "
            csv += f("%.2f", m2Sbp) + ", "
            csv += f("%.2f", m2Dbp) + ", "
            csv += f("%.2f", m2Sbp) + ", "
            csv += f("%.2f", m2Dbp) + ", "
            csv += f("%.4f", r.recM2_Mean.at(i)) + ", "
            csv += f("%.4f", r.recM2_Phi.at(i)) + ", "
            csv += f("%.4f", r.recM2_SinPhi.at(i)) + ", "
            csv += f("%.4f", r.recM2_CosPhi.finiteAt(i, 1.0)) + ", "
            csv += f("%.4f", r.recM2_FitA.at(i)) + ", "
            csv += f("%.4f", r.recM2_FitB.at(i)) + ", "
            csv += f("%.4f", r.recM2_IbiCurrent.at(i)) + ", "
            csv += f("%.4f", r.recM2_SmoothedIbi.at(i)) + ", "
            csv += String(r.recM2_UsedSmoothedIbi.at(i, 0)) + ", "
            csv += String(r.recM2_BeatSampleCount.at(i, 0)) + ", "
            csv += f("%.4f", r.recM2_BeatMin.at(i)) + ", "
            csv += f("%.4f", r.recM2_BeatMax.at(i)) + ", "
            csv += f("%.4f", m2BeatRange) + ", "
            csv += f("%.4f", r.recM2_BeatStd.at(i)) + ", "
            csv += f("%.4f", r.recM2_SystoleRatio.at(i)) + ", "
            csv += f("%.4f", r.recM2_DiastoleRatio.at(i)) + ", "
            csv += f("%.2f", r.recM2_SBP_Raw.at(i)) + ", "
            csv += f("%.2f", r.recM2_DBP_Raw.at(i)) + ", "
            csv += f("%.2f", r.recM2_SBP_Base.at(i)) + ", "
            csv += f("%.2f", r.recM2_DBP_Base.at(i)) + ", "
            csv += f("%.2f", r.recM2_SBP_Correction.at(i)) + ", "
            csv += f("%.2f", r.recM2_DBP_Correction.at(i)) + ", "
            csv += f("%.2f", r.recM2_SBP_AttemptFinal.at(i)) + ", "
            csv += f("%.2f", r.recM2_DBP_AttemptFinal.at(i)) + ", "
            csv += String(r.recM2_ConstraintApplied.at(i, 0)) + ", "
            csv += String(r.recM2_ClampApplied.at(i, 0)) + ", "
            csv += String(r.recM2_FeatureClampApplied.at(i, 0)) + ", "
            csv += String(r.recM2_OutputValid.at(i, 0)) + ", "
            csv += CsvFormatUtils.sanitizeCsvText(r.recM2_FeatureClampReason.at(i, "missing")) + ", "
            csv += CsvFormatUtils.sanitizeCsvText(r.recM2_RejectReason.at(i, "missing")) + ", "
            csv += CsvFormatUtils.formatCoefficients(m2SbpCoefficients) + ", "
            csv += CsvFormatUtils.formatCoefficients(m2DbpCoefficients) + ", "
            csv += CsvFormatUtils.formatCoefficients(m2SbpBaseCoefficients) + ", "
            csv += CsvFormatUtils.formatCoefficients(m2DbpBaseCoefficients) + ", "
            csv += CsvFormatUtils.formatCoefficients(m2SbpCorrectionCoefficients) + ", "
            csv += CsvFormatUtils.formatCoefficients(m2DbpCorrectionCoefficients) + ", "
            csv += CsvFormatUtils.formatValues(m2SbpTerms) + ", "
            csv += CsvFormatUtils.formatValues(m2DbpTerms) + ", "
            csv += postprocessColumns(p, postCoefficients) + ", "
            CsvFormatUtils.appendVariantValues(&csv, variant: eOnly, postResult: eOnlyPost, postCoefficients: postCoefficients)
            csv += ", "
            CsvFormatUtils.appendVariantValues(&csv, variant: e2, postResult: e2Post, postCoefficients: postCoefficients)
            csv += ", "
            CsvFormatUtils.appendVariantValues(&csv, variant: localA, postResult: localAPost, postCoefficients: postCoefficients)
            csv += "\n"
        }
        return csv
    }

    // MARK: - <name>_Training_Data.csv

    static func buildTrainingDataCsv(_ r: SessionRecorder) -> String {
        let m1MapCoefficients = RealtimeMapPpModels.getRtbpMapCoefficients()
        let m1PpCoefficients = RealtimeMapPpModels.getRtbpPpCoefficients()
        let m1SbpCoefficients = RealtimeBP.getSbpCoefficients()
        let m1DbpCoefficients = RealtimeBP.getDbpCoefficients()
        let m2MapCoefficients = RealtimeMapPpModels.getSinBpDCombinedMapCoefficients()
        let m2PpCoefficients = RealtimeMapPpModels.getSinBpDCombinedPpCoefficients()
        let m2SbpCoefficients = SinBPDistortion.getSbpCoefficients()
        let m2DbpCoefficients = SinBPDistortion.getDbpCoefficients()
        let m2SbpBaseCoefficients = SinBPDistortion.getSbpBaseCoefficients()
        let m2DbpBaseCoefficients = SinBPDistortion.getDbpBaseCoefficients()
        let m2SbpCorrectionCoefficients = SinBPDistortion.getSbpCorrectionCoefficients()
        let m2DbpCorrectionCoefficients = SinBPDistortion.getDbpCorrectionCoefficients()
        let m3MapCoefficients = RealtimeMapPpModels.getSinBpMMapCoefficients()
        let m3PpCoefficients = RealtimeMapPpModels.getSinBpMPpCoefficients()
        let m3SbpCoefficients = SinBPModel.getSbpCoefficients()
        let m3DbpCoefficients = SinBPModel.getDbpCoefficients()

        let size = r.recTrainingTs.count
        let m1PostResults = BPPostprocessReplay.buildSeries(
            method: .rtbp, size: size,
            sbpSeries: r.recM1_SBP, dbpSeries: r.recM1_DBP,
            outputValidSeries: r.recM1_OutputValid, rejectReasonSeries: r.recM1_RejectReason)
        let m2PostResults = BPPostprocessReplay.buildSeries(
            method: .sinBpD, size: size,
            sbpSeries: r.recM2_SBP, dbpSeries: r.recM2_DBP,
            outputValidSeries: r.recM2_OutputValid, rejectReasonSeries: r.recM2_RejectReason)
        let m3PostResults = BPPostprocessReplay.buildSeries(
            method: .sinBpM, size: size,
            sbpSeries: r.recM3_SBP, dbpSeries: r.recM3_DBP,
            outputValidSeries: r.recM3_OutputValid, rejectReasonSeries: r.recM3_RejectReason)
        let m1PostCoefficients = BPPostProcessor.getCalibrationCoefficients(.rtbp)
        let m2PostCoefficients = BPPostProcessor.getCalibrationCoefficients(.sinBpD)
        let m3PostCoefficients = BPPostProcessor.getCalibrationCoefficients(.sinBpM)
        let eOnlyPostProcessor = BPPostProcessor(.sinBpD)
        let e2PostProcessor = BPPostProcessor(.sinBpD)
        let localAPostProcessor = BPPostProcessor(.sinBpD)

        let baselineResults = buildRealtimeBaselineResults(
            r,
            m1PostResults: m1PostResults, m2PostResults: m2PostResults, m3PostResults: m3PostResults,
            m1SbpCoefficients: m1SbpCoefficients, m1DbpCoefficients: m1DbpCoefficients,
            m2SbpCoefficients: m2SbpCoefficients, m2DbpCoefficients: m2DbpCoefficients,
            m3SbpCoefficients: m3SbpCoefficients, m3DbpCoefficients: m3DbpCoefficients)

        // ---- header ----
        var csv = "session_id, subject_id, session_number, mode, beat_index, timestamp, timestamp_ms, wall_time_iso, 経過時間_秒, app_version, coefficient_version, ISO, exposure_time_ns, white_balance_mode, focus_distance, f_number, aperture, sensor_sensitivity, color_temperature, fps, is_valid_beat, artifact_flag, ref_SBP, ref_DBP, "
        csv += "M1_A, M1_HR, M1_V2P_relTTP, M1_P2V_relTTP, M1_SBP, M1_DBP, M1_SBP_process, M1_DBP_process, "
        csv += "M1_IBI_input_ms, M1_IBI_smoothed_ms, M1_used_smoothed_ibi, M1_A_used, M1_HR_used, M1_V2P_relTTP_used, M1_P2V_relTTP_used, M1_SBP_raw, M1_DBP_raw, M1_clamp_applied, M1_feature_clamp_applied, M1_output_valid, M1_feature_clamp_reason, M1_reject_reason, M1_MAP_raw, M1_PP_raw, M1_MAP_smoothed, M1_PP_smoothed, M1_MAP_calibrated, M1_PP_calibrated, M1_SBP_smoothed, M1_DBP_smoothed, M1_SBP_calibrated, M1_DBP_calibrated, M1_postprocess_applied, M1_POST_map_a, M1_POST_map_b, M1_POST_pp_a, M1_POST_pp_b, M1_POST_alpha_map, M1_POST_alpha_pp, "
        csv += "M1_SBP_C0, M1_SBP_C1, M1_SBP_C2, M1_SBP_C3, M1_SBP_C4, M1_DBP_D0, M1_DBP_D1, M1_DBP_D2, M1_DBP_D3, M1_DBP_D4, "
        csv += "M1_SBP_term_intercept, M1_SBP_term_A, M1_SBP_term_HR, M1_SBP_term_V2P_relTTP, M1_SBP_term_P2V_relTTP, "
        csv += "M1_DBP_term_intercept, M1_DBP_term_A, M1_DBP_term_HR, M1_DBP_term_V2P_relTTP, M1_DBP_term_P2V_relTTP, "
        csv += "M1_MAP_coef_intercept, M1_MAP_coef_A, M1_MAP_coef_HR, M1_MAP_coef_V2P_relTTP, M1_MAP_coef_P2V_relTTP, "
        csv += "M1_PP_coef_intercept, M1_PP_coef_A, M1_PP_coef_HR, M1_PP_coef_V2P_relTTP, M1_PP_coef_P2V_relTTP, "
        csv += "M1_MAP_term_intercept, M1_MAP_term_A, M1_MAP_term_HR, M1_MAP_term_V2P_relTTP, M1_MAP_term_P2V_relTTP, "
        csv += "M1_PP_term_intercept, M1_PP_term_A, M1_PP_term_HR, M1_PP_term_V2P_relTTP, M1_PP_term_P2V_relTTP, "
        csv += "M2_A, M2_HR, M2_V2P_relTTP, M2_P2V_relTTP, M2_E, M2_Stiffness, M2_SBP, M2_DBP, M2_SBP_process, M2_DBP_process, "
        csv += "M2_Mean, M2_Phi, M2_sinPhi, M2_cosPhi, M2_fit_a, M2_fit_b, M2_IBI_current_ms, M2_IBI_smoothed_ms, M2_used_smoothed_ibi, "
        csv += "M2_A_used, M2_HR_used, M2_V2P_relTTP_used, M2_P2V_relTTP_used, M2_E_used, M2_Stiffness_used, "
        csv += "M2_beat_sample_count, M2_beat_min, M2_beat_max, M2_beat_range, M2_beat_std, M2_systole_ratio, M2_diastole_ratio, "
        csv += "M2_SBP_raw, M2_DBP_raw, M2_SBP_base, M2_DBP_base, M2_SBP_correction, M2_DBP_correction, M2_SBP_attempt_final, M2_DBP_attempt_final, M2_constraint_applied, M2_clamp_applied, M2_feature_clamp_applied, M2_output_valid, M2_feature_clamp_reason, M2_reject_reason, M2_MAP_raw, M2_PP_raw, M2_MAP_smoothed, M2_PP_smoothed, M2_MAP_calibrated, M2_PP_calibrated, M2_SBP_smoothed, M2_DBP_smoothed, M2_SBP_calibrated, M2_DBP_calibrated, M2_postprocess_applied, M2_POST_map_a, M2_POST_map_b, M2_POST_pp_a, M2_POST_pp_b, M2_POST_alpha_map, M2_POST_alpha_pp, "
        csv += "M2_SBP_ALPHA0, M2_SBP_ALPHA1, M2_SBP_ALPHA2, M2_SBP_ALPHA3, M2_SBP_ALPHA4, M2_SBP_ALPHA5, "
        csv += "M2_DBP_BETA0, M2_DBP_BETA1, M2_DBP_BETA2, M2_DBP_BETA3, M2_DBP_BETA4, M2_DBP_BETA5, "
        csv += "M2_SBP_BASE_C0, M2_SBP_BASE_C1, M2_SBP_BASE_C2, M2_SBP_BASE_C3, M2_SBP_BASE_C4, "
        csv += "M2_DBP_BASE_D0, M2_DBP_BASE_D1, M2_DBP_BASE_D2, M2_DBP_BASE_D3, M2_DBP_BASE_D4, "
        csv += "M2_SBP_CORR_G0, M2_SBP_CORR_G1, "
        csv += "M2_DBP_CORR_H0, M2_DBP_CORR_H1, "
        csv += "M2_SBP_term_intercept, M2_SBP_term_A, M2_SBP_term_HR, M2_SBP_term_V2P_relTTP, M2_SBP_term_P2V_relTTP, M2_SBP_term_E, "
        csv += "M2_DBP_term_intercept, M2_DBP_term_A, M2_DBP_term_HR, M2_DBP_term_V2P_relTTP, M2_DBP_term_P2V_relTTP, M2_DBP_term_E, "
        csv += "M2_MAP_coef_intercept, M2_MAP_coef_A, M2_MAP_coef_HR, M2_MAP_coef_V2P_relTTP, M2_MAP_coef_P2V_relTTP, M2_MAP_coef_E, "
        csv += "M2_PP_coef_intercept, M2_PP_coef_A, M2_PP_coef_HR, M2_PP_coef_V2P_relTTP, M2_PP_coef_P2V_relTTP, M2_PP_coef_E, "
        csv += "M2_MAP_term_intercept, M2_MAP_term_A, M2_MAP_term_HR, M2_MAP_term_V2P_relTTP, M2_MAP_term_P2V_relTTP, M2_MAP_term_E, "
        csv += "M2_PP_term_intercept, M2_PP_term_A, M2_PP_term_HR, M2_PP_term_V2P_relTTP, M2_PP_term_P2V_relTTP, M2_PP_term_E, "
        CsvFormatUtils.appendVariantHeader(&csv, prefix: SinBPDistortionComparison.METHOD_E_ONLY,
                                           labels: SinBPDistortionComparison.E_ONLY_LABELS)
        csv += ", "
        CsvFormatUtils.appendVariantHeader(&csv, prefix: SinBPDistortionComparison.METHOD_E2,
                                           labels: SinBPDistortionComparison.E2_LABELS)
        csv += ", "
        CsvFormatUtils.appendVariantHeader(&csv, prefix: SinBPDistortionComparison.METHOD_LOCAL_A,
                                           labels: SinBPDistortionComparison.LOCAL_A_LABELS)
        csv += ", "
        csv += "M3_A, M3_HR, M3_Mean, M3_Phi, M3_SBP, M3_DBP, M3_SBP_process, M3_DBP_process, "
        csv += "M3_sinPhi, M3_cosPhi, M3_fit_a, M3_fit_b, M3_fit_rmse, M3_IBI_current_ms, M3_IBI_smoothed_ms, M3_used_smoothed_ibi, "
        csv += "M3_A_used, M3_HR_used, M3_Mean_used, M3_sinPhi_used, M3_cosPhi_used, "
        csv += "M3_beat_sample_count, M3_beat_min, M3_beat_max, M3_beat_range, M3_beat_std, M3_systole_ratio, M3_diastole_ratio, "
        csv += "M3_SBP_raw, M3_DBP_raw, M3_SBP_attempt_final, M3_DBP_attempt_final, M3_constraint_applied, M3_clamp_applied, M3_feature_clamp_applied, M3_output_valid, M3_feature_clamp_reason, M3_reject_reason, M3_MAP_raw, M3_PP_raw, M3_MAP_smoothed, M3_PP_smoothed, M3_MAP_calibrated, M3_PP_calibrated, M3_SBP_smoothed, M3_DBP_smoothed, M3_SBP_calibrated, M3_DBP_calibrated, M3_postprocess_applied, M3_POST_map_a, M3_POST_map_b, M3_POST_pp_a, M3_POST_pp_b, M3_POST_alpha_map, M3_POST_alpha_pp, "
        csv += "M3_SBP_ALPHA0, M3_SBP_ALPHA1, M3_SBP_ALPHA2, M3_SBP_ALPHA3, M3_SBP_ALPHA4, M3_SBP_ALPHA5, "
        csv += "M3_DBP_BETA0, M3_DBP_BETA1, M3_DBP_BETA2, M3_DBP_BETA3, M3_DBP_BETA4, M3_DBP_BETA5, "
        csv += "M3_SBP_term_intercept, M3_SBP_term_A, M3_SBP_term_HR, M3_SBP_term_Mean, M3_SBP_term_sinPhi, M3_SBP_term_cosPhi, "
        csv += "M3_DBP_term_intercept, M3_DBP_term_A, M3_DBP_term_HR, M3_DBP_term_Mean, M3_DBP_term_sinPhi, M3_DBP_term_cosPhi, "
        csv += "M3_MAP_coef_intercept, M3_MAP_coef_A, M3_MAP_coef_HR, M3_MAP_coef_Mean, M3_MAP_coef_sinPhi, M3_MAP_coef_cosPhi, "
        csv += "M3_PP_coef_intercept, M3_PP_coef_A, M3_PP_coef_HR, M3_PP_coef_Mean, M3_PP_coef_sinPhi, M3_PP_coef_cosPhi, "
        csv += "M3_MAP_term_intercept, M3_MAP_term_A, M3_MAP_term_HR, M3_MAP_term_Mean, M3_MAP_term_sinPhi, M3_MAP_term_cosPhi, "
        csv += "M3_PP_term_intercept, M3_PP_term_A, M3_PP_term_HR, M3_PP_term_Mean, M3_PP_term_sinPhi, M3_PP_term_cosPhi, "
        RealtimeBaselineReplay.appendHeader(&csv)
        csv += ", contact_area_median, touch_pressure_median, Y_mean_median, U_mean_median, V_mean_median, phase, imu_vib_rms_on_median, imu_resonance_hz_on_median, vib_duty_in_beat\n"

        // ---- rows ----
        let isoFormatter = timeFormatter("yyyy-MM-dd'T'HH:mm:ss.SSSZ")

        for i in 0..<size {
            let timestampMs = r.recTrainingTs[i]
            let elapsed = elapsedSeconds(r, timestampMs)
            let wallTimeIso = isoFormatter.string(from: date(timestampMs))

            // M1
            let m1A = r.recM1_A.at(i)
            let m1Hr = r.recM1_HR.at(i)
            let m1V2p = r.recM1_V2P_relTTP.at(i)
            let m1P2v = r.recM1_P2V_relTTP.at(i)
            let m1Sbp = r.recM1_SBP.at(i)
            let m1Dbp = r.recM1_DBP.at(i)
            let m1AUsed = r.recM1_A_Used.finiteAt(i, m1A)
            let m1HrUsed = r.recM1_HR_Used.finiteAt(i, m1Hr)
            let m1V2pUsed = r.recM1_V2P_relTTP_Used.finiteAt(i, m1V2p)
            let m1P2vUsed = r.recM1_P2V_relTTP_Used.finiteAt(i, m1P2v)
            let m1Features = [m1AUsed, m1HrUsed, m1V2pUsed, m1P2vUsed]
            let m1MapTerms = CsvFormatUtils.computeLinearTerms(coefficientsWithIntercept: m1MapCoefficients, features: m1Features)
            let m1PpTerms = CsvFormatUtils.computeLinearTerms(coefficientsWithIntercept: m1PpCoefficients, features: m1Features)
            let m1SbpTerms = CsvFormatUtils.computeLinearTerms(coefficientsWithIntercept: m1SbpCoefficients, features: m1Features)
            let m1DbpTerms = CsvFormatUtils.computeLinearTerms(coefficientsWithIntercept: m1DbpCoefficients, features: m1Features)
            let m1Post = BPPostprocessReplay.getResult(m1PostResults, i)

            // M2
            let m2A = r.recM2_A.at(i)
            let m2Hr = r.recM2_HR.at(i)
            let m2V2p = r.recM2_V2P_relTTP.at(i)
            let m2P2v = r.recM2_P2V_relTTP.at(i)
            let m2E = r.recM2_E.at(i)
            let m2Stiffness = r.recM2_Stiffness.at(i)
            let m2Sbp = r.recM2_SBP.at(i)
            let m2Dbp = r.recM2_DBP.at(i)
            let m2AUsed = r.recM2_A_Used.finiteAt(i, m2A)
            let m2HrUsed = r.recM2_HR_Used.finiteAt(i, m2Hr)
            let m2V2pUsed = r.recM2_V2P_relTTP_Used.finiteAt(i, m2V2p)
            let m2P2vUsed = r.recM2_P2V_relTTP_Used.finiteAt(i, m2P2v)
            let m2EUsed = r.recM2_E_Used.finiteAt(i, m2E)
            let m2StiffnessUsed = r.recM2_Stiffness_Used.finiteAt(i, m2Stiffness)
            let m2BeatRange = r.recM2_BeatRange.at(i)
            let m2Features = [m2AUsed, m2HrUsed, m2V2pUsed, m2P2vUsed, m2EUsed]
            let m2MapTerms = CsvFormatUtils.computeLinearTerms(coefficientsWithIntercept: m2MapCoefficients, features: m2Features)
            let m2PpTerms = CsvFormatUtils.computeLinearTerms(coefficientsWithIntercept: m2PpCoefficients, features: m2Features)
            let m2SbpTerms = CsvFormatUtils.computeLinearTerms(coefficientsWithIntercept: m2SbpCoefficients, features: m2Features)
            let m2DbpTerms = CsvFormatUtils.computeLinearTerms(coefficientsWithIntercept: m2DbpCoefficients, features: m2Features)
            let m2Post = BPPostprocessReplay.getResult(m2PostResults, i)
            let eOnly = SinBPDistortionComparison.estimateEOnly(m2A, m2Hr, m2V2p, m2P2v, m2E)
            let e2 = SinBPDistortionComparison.estimateE2(m2A, m2Hr, m2V2p, m2P2v, m2E)
            let localA = SinBPDistortionComparison.estimateLocalA(m2BeatRange, m2Hr, m2V2p, m2P2v, m2E)
            let eOnlyPost = CsvFormatUtils.buildVariantPostprocessResult(eOnlyPostProcessor, eOnly)
            let e2Post = CsvFormatUtils.buildVariantPostprocessResult(e2PostProcessor, e2)
            let localAPost = CsvFormatUtils.buildVariantPostprocessResult(localAPostProcessor, localA)

            // M3
            let m3A = r.recM3_A.at(i)
            let m3Hr = r.recM3_HR.at(i)
            let m3Mean = r.recM3_Mean.at(i)
            let m3Sbp = r.recM3_SBP.at(i)
            let m3Dbp = r.recM3_DBP.at(i)
            let m3SinPhi = r.recM3_SinPhi.at(i)
            let m3CosPhi = r.recM3_CosPhi.finiteAt(i, 1.0)
            let m3AUsed = r.recM3_A_Used.finiteAt(i, m3A)
            let m3HrUsed = r.recM3_HR_Used.finiteAt(i, m3Hr)
            let m3MeanUsed = r.recM3_Mean_Used.finiteAt(i, m3Mean)
            let m3SinPhiUsed = r.recM3_SinPhi_Used.finiteAt(i, m3SinPhi)
            let m3CosPhiUsed = r.recM3_CosPhi_Used.finiteAt(i, m3CosPhi)
            let m3Features = [m3AUsed, m3HrUsed, m3MeanUsed, m3SinPhiUsed, m3CosPhiUsed]
            let m3MapTerms = CsvFormatUtils.computeLinearTerms(coefficientsWithIntercept: m3MapCoefficients, features: m3Features)
            let m3PpTerms = CsvFormatUtils.computeLinearTerms(coefficientsWithIntercept: m3PpCoefficients, features: m3Features)
            let m3SbpTerms = CsvFormatUtils.computeLinearTerms(coefficientsWithIntercept: m3SbpCoefficients, features: m3Features)
            let m3DbpTerms = CsvFormatUtils.computeLinearTerms(coefficientsWithIntercept: m3DbpCoefficients, features: m3Features)
            let m3Post = BPPostprocessReplay.getResult(m3PostResults, i)

            // ---- leading identity / camera columns ----
            csv += r.sessionId + ", "
            csv += r.subjectId + ", "
            csv += String(r.sessionNumber) + ", "
            csv += String(r.recModeIndex.at(i, r.mode)) + ", "
            csv += String(r.recBeatIndex.at(i, i + 1)) + ", "
            // `timestamp` and `timestamp_ms` are deliberately the same value.
            csv += String(timestampMs) + ", "
            csv += String(timestampMs) + ", "
            csv += wallTimeIso + ", "
            csv += f("%.3f", elapsed) + ", "
            csv += r.appVersion + ", "
            csv += r.coefficientVersion + ", "
            csv += String(r.recIso.at(i, -1)) + ", "
            csv += String(r.recExposureTime.at(i, -1)) + ", "
            csv += String(r.recWhiteBalanceMode.at(i, -1)) + ", "
            csv += f("%.4f", r.recFocusDistance.at(i)) + ", "
            csv += f("%.4f", r.recFNumber.at(i)) + ", "
            csv += f("%.4f", r.recAperture.at(i)) + ", "
            csv += f("%.4f", r.recSensorSensitivity.at(i)) + ", "
            csv += f("%.4f", r.recColorTemperature.at(i)) + ", "
            csv += String(r.recFps.at(i, SessionRecorder.DEFAULT_FPS)) + ", "
            csv += String(r.recIsValidBeat.at(i, 1)) + ", "
            csv += String(r.recArtifactFlag.at(i, 0)) + ", "
            // ref_SBP / ref_DBP are reserved for the reference BP monitor and are
            // written as empty fields.
            csv += ", "
            csv += ", "

            // ---- M1 block ----
            csv += f("%.4f", m1A) + ", "
            csv += f("%.4f", m1Hr) + ", "
            csv += f("%.4f", m1V2p) + ", "
            csv += f("%.4f", m1P2v) + ", "
            csv += f("%.2f", m1Sbp) + ", "
            csv += f("%.2f", m1Dbp) + ", "
            csv += f("%.2f", m1Sbp) + ", "
            csv += f("%.2f", m1Dbp) + ", "
            csv += f("%.4f", r.recM1_IbiInput.at(i)) + ", "
            csv += f("%.4f", r.recM1_SmoothedIbi.at(i)) + ", "
            csv += String(r.recM1_UsedSmoothedIbi.at(i, 0)) + ", "
            csv += f("%.4f", m1AUsed) + ", "
            csv += f("%.4f", m1HrUsed) + ", "
            csv += f("%.4f", m1V2pUsed) + ", "
            csv += f("%.4f", m1P2vUsed) + ", "
            csv += f("%.2f", r.recM1_SBP_Raw.at(i)) + ", "
            csv += f("%.2f", r.recM1_DBP_Raw.at(i)) + ", "
            csv += String(r.recM1_ClampApplied.at(i, 0)) + ", "
            csv += String(r.recM1_FeatureClampApplied.at(i, 0)) + ", "
            csv += String(r.recM1_OutputValid.at(i, 0)) + ", "
            csv += CsvFormatUtils.sanitizeCsvText(r.recM1_FeatureClampReason.at(i, "missing")) + ", "
            csv += CsvFormatUtils.sanitizeCsvText(r.recM1_RejectReason.at(i, "missing")) + ", "
            csv += postprocessColumns(m1Post, m1PostCoefficients) + ", "
            csv += CsvFormatUtils.formatCoefficients(m1SbpCoefficients) + ", "
            csv += CsvFormatUtils.formatCoefficients(m1DbpCoefficients) + ", "
            csv += CsvFormatUtils.formatValues(m1SbpTerms) + ", "
            csv += CsvFormatUtils.formatValues(m1DbpTerms) + ", "
            csv += CsvFormatUtils.formatCoefficients(m1MapCoefficients) + ", "
            csv += CsvFormatUtils.formatCoefficients(m1PpCoefficients) + ", "
            csv += CsvFormatUtils.formatValues(m1MapTerms) + ", "
            csv += CsvFormatUtils.formatValues(m1PpTerms) + ", "

            // ---- M2 block ----
            csv += f("%.4f", m2A) + ", "
            csv += f("%.4f", m2Hr) + ", "
            csv += f("%.4f", m2V2p) + ", "
            csv += f("%.4f", m2P2v) + ", "
            csv += f("%.4f", m2E) + ", "
            csv += f("%.4f", m2Stiffness) + ", "
            csv += f("%.2f", m2Sbp) + ", "
            csv += f("%.2f", m2Dbp) + ", "
            csv += f("%.2f", m2Sbp) + ", "
            csv += f("%.2f", m2Dbp) + ", "
            csv += f("%.4f", r.recM2_Mean.at(i)) + ", "
            csv += f("%.4f", r.recM2_Phi.at(i)) + ", "
            csv += f("%.4f", r.recM2_SinPhi.at(i)) + ", "
            csv += f("%.4f", r.recM2_CosPhi.finiteAt(i, 1.0)) + ", "
            csv += f("%.4f", r.recM2_FitA.at(i)) + ", "
            csv += f("%.4f", r.recM2_FitB.at(i)) + ", "
            csv += f("%.4f", r.recM2_IbiCurrent.at(i)) + ", "
            csv += f("%.4f", r.recM2_SmoothedIbi.at(i)) + ", "
            csv += String(r.recM2_UsedSmoothedIbi.at(i, 0)) + ", "
            csv += f("%.4f", m2AUsed) + ", "
            csv += f("%.4f", m2HrUsed) + ", "
            csv += f("%.4f", m2V2pUsed) + ", "
            csv += f("%.4f", m2P2vUsed) + ", "
            csv += f("%.4f", m2EUsed) + ", "
            csv += f("%.4f", m2StiffnessUsed) + ", "
            csv += String(r.recM2_BeatSampleCount.at(i, 0)) + ", "
            csv += f("%.4f", r.recM2_BeatMin.at(i)) + ", "
            csv += f("%.4f", r.recM2_BeatMax.at(i)) + ", "
            csv += f("%.4f", m2BeatRange) + ", "
            csv += f("%.4f", r.recM2_BeatStd.at(i)) + ", "
            csv += f("%.4f", r.recM2_SystoleRatio.at(i)) + ", "
            csv += f("%.4f", r.recM2_DiastoleRatio.at(i)) + ", "
            csv += f("%.2f", r.recM2_SBP_Raw.at(i)) + ", "
            csv += f("%.2f", r.recM2_DBP_Raw.at(i)) + ", "
            csv += f("%.2f", r.recM2_SBP_Base.at(i)) + ", "
            csv += f("%.2f", r.recM2_DBP_Base.at(i)) + ", "
            csv += f("%.2f", r.recM2_SBP_Correction.at(i)) + ", "
            csv += f("%.2f", r.recM2_DBP_Correction.at(i)) + ", "
            csv += f("%.2f", r.recM2_SBP_AttemptFinal.at(i)) + ", "
            csv += f("%.2f", r.recM2_DBP_AttemptFinal.at(i)) + ", "
            csv += String(r.recM2_ConstraintApplied.at(i, 0)) + ", "
            csv += String(r.recM2_ClampApplied.at(i, 0)) + ", "
            csv += String(r.recM2_FeatureClampApplied.at(i, 0)) + ", "
            csv += String(r.recM2_OutputValid.at(i, 0)) + ", "
            csv += CsvFormatUtils.sanitizeCsvText(r.recM2_FeatureClampReason.at(i, "missing")) + ", "
            csv += CsvFormatUtils.sanitizeCsvText(r.recM2_RejectReason.at(i, "missing")) + ", "
            csv += postprocessColumns(m2Post, m2PostCoefficients) + ", "
            csv += CsvFormatUtils.formatCoefficients(m2SbpCoefficients) + ", "
            csv += CsvFormatUtils.formatCoefficients(m2DbpCoefficients) + ", "
            csv += CsvFormatUtils.formatCoefficients(m2SbpBaseCoefficients) + ", "
            csv += CsvFormatUtils.formatCoefficients(m2DbpBaseCoefficients) + ", "
            csv += CsvFormatUtils.formatCoefficients(m2SbpCorrectionCoefficients) + ", "
            csv += CsvFormatUtils.formatCoefficients(m2DbpCorrectionCoefficients) + ", "
            csv += CsvFormatUtils.formatValues(m2SbpTerms) + ", "
            csv += CsvFormatUtils.formatValues(m2DbpTerms) + ", "
            csv += CsvFormatUtils.formatCoefficients(m2MapCoefficients) + ", "
            csv += CsvFormatUtils.formatCoefficients(m2PpCoefficients) + ", "
            csv += CsvFormatUtils.formatValues(m2MapTerms) + ", "
            csv += CsvFormatUtils.formatValues(m2PpTerms) + ", "

            // ---- variant blocks ----
            CsvFormatUtils.appendVariantValues(&csv, variant: eOnly, postResult: eOnlyPost, postCoefficients: m2PostCoefficients)
            csv += ", "
            CsvFormatUtils.appendVariantValues(&csv, variant: e2, postResult: e2Post, postCoefficients: m2PostCoefficients)
            csv += ", "
            CsvFormatUtils.appendVariantValues(&csv, variant: localA, postResult: localAPost, postCoefficients: m2PostCoefficients)
            csv += ", "

            // ---- M3 block ----
            csv += f("%.4f", m3A) + ", "
            csv += f("%.4f", m3Hr) + ", "
            csv += f("%.4f", m3Mean) + ", "
            csv += f("%.4f", r.recM3_Phi.at(i)) + ", "
            csv += f("%.2f", m3Sbp) + ", "
            csv += f("%.2f", m3Dbp) + ", "
            csv += f("%.2f", m3Sbp) + ", "
            csv += f("%.2f", m3Dbp) + ", "
            csv += f("%.4f", m3SinPhi) + ", "
            csv += f("%.4f", m3CosPhi) + ", "
            csv += f("%.4f", r.recM3_FitA.at(i)) + ", "
            csv += f("%.4f", r.recM3_FitB.at(i)) + ", "
            csv += f("%.4f", r.recM3_FitRMSE.at(i)) + ", "
            csv += f("%.4f", r.recM3_IbiCurrent.at(i)) + ", "
            csv += f("%.4f", r.recM3_SmoothedIbi.at(i)) + ", "
            csv += String(r.recM3_UsedSmoothedIbi.at(i, 0)) + ", "
            csv += f("%.4f", m3AUsed) + ", "
            csv += f("%.4f", m3HrUsed) + ", "
            csv += f("%.4f", m3MeanUsed) + ", "
            csv += f("%.4f", m3SinPhiUsed) + ", "
            csv += f("%.4f", m3CosPhiUsed) + ", "
            csv += String(r.recM3_BeatSampleCount.at(i, 0)) + ", "
            csv += f("%.4f", r.recM3_BeatMin.at(i)) + ", "
            csv += f("%.4f", r.recM3_BeatMax.at(i)) + ", "
            csv += f("%.4f", r.recM3_BeatRange.at(i)) + ", "
            csv += f("%.4f", r.recM3_BeatStd.at(i)) + ", "
            csv += f("%.4f", r.recM3_SystoleRatio.at(i)) + ", "
            csv += f("%.4f", r.recM3_DiastoleRatio.at(i)) + ", "
            csv += f("%.2f", r.recM3_SBP_Raw.at(i)) + ", "
            csv += f("%.2f", r.recM3_DBP_Raw.at(i)) + ", "
            csv += f("%.2f", r.recM3_SBP_AttemptFinal.at(i)) + ", "
            csv += f("%.2f", r.recM3_DBP_AttemptFinal.at(i)) + ", "
            csv += String(r.recM3_ConstraintApplied.at(i, 0)) + ", "
            csv += String(r.recM3_ClampApplied.at(i, 0)) + ", "
            csv += String(r.recM3_FeatureClampApplied.at(i, 0)) + ", "
            csv += String(r.recM3_OutputValid.at(i, 0)) + ", "
            csv += CsvFormatUtils.sanitizeCsvText(r.recM3_FeatureClampReason.at(i, "missing")) + ", "
            csv += CsvFormatUtils.sanitizeCsvText(r.recM3_RejectReason.at(i, "missing")) + ", "
            csv += postprocessColumns(m3Post, m3PostCoefficients) + ", "
            csv += CsvFormatUtils.formatCoefficients(m3SbpCoefficients) + ", "
            csv += CsvFormatUtils.formatCoefficients(m3DbpCoefficients) + ", "
            csv += CsvFormatUtils.formatValues(m3SbpTerms) + ", "
            csv += CsvFormatUtils.formatValues(m3DbpTerms) + ", "
            csv += CsvFormatUtils.formatCoefficients(m3MapCoefficients) + ", "
            csv += CsvFormatUtils.formatCoefficients(m3PpCoefficients) + ", "
            csv += CsvFormatUtils.formatValues(m3MapTerms) + ", "
            csv += CsvFormatUtils.formatValues(m3PpTerms) + ", "

            // ---- baseline replay + tail ----
            RealtimeBaselineReplay.appendValues(&csv, baselineResults, i)
            csv += ", "
            csv += f("%.2f", r.recBeatMedianContactArea.at(i)) + ", "
            csv += f("%.4f", r.recBeatMedianTouchPressure.at(i)) + ", "
            csv += f("%.2f", r.recBeatMedianYMean.at(i)) + ", "
            csv += f("%.2f", r.recBeatMedianUMean.at(i)) + ", "
            csv += f("%.2f", r.recBeatMedianVMean.at(i)) + ", "
            csv += String(r.recBeatPhase.at(i, SessionRecorder.PHASE_PLACEMENT)) + ", "
            csv += f("%.4f", r.recBeatImuVibRmsOnMedian.at(i)) + ", "
            // WHY: the PSD peak estimate is not run on-device; it is recomputed
            // from IMU_Data on the analysis machine. Hard-coded 0.0, as in the Java.
            csv += f("%.4f", 0.0) + ", "
            csv += f("%.4f", r.recBeatVibDuty.at(i)) + "\n"
        }
        return csv
    }

    /// Port of `GreenValueAnalyzer.buildRealtimeBaselineResults`.
    private static func buildRealtimeBaselineResults(
        _ r: SessionRecorder,
        m1PostResults: [BPPostProcessor.Result],
        m2PostResults: [BPPostProcessor.Result],
        m3PostResults: [BPPostProcessor.Result],
        m1SbpCoefficients: [Double],
        m1DbpCoefficients: [Double],
        m2SbpCoefficients: [Double],
        m2DbpCoefficients: [Double],
        m3SbpCoefficients: [Double],
        m3DbpCoefficients: [Double]
    ) -> RealtimeBaselineReplay.ResultSet {
        let size = r.recTrainingTs.count

        var eOnlyVariants: [SinBPDistortionComparison.VariantResult] = []
        var e2Variants: [SinBPDistortionComparison.VariantResult] = []
        var localAVariants: [SinBPDistortionComparison.VariantResult] = []
        for i in 0..<size {
            let m2A = r.recM2_A.finiteAt(i, 0.0)
            let m2Hr = r.recM2_HR.finiteAt(i, 0.0)
            let m2V2p = r.recM2_V2P_relTTP.finiteAt(i, 0.0)
            let m2P2v = r.recM2_P2V_relTTP.finiteAt(i, 0.0)
            let m2E = r.recM2_E.finiteAt(i, 0.0)
            let m2BeatRange = r.recM2_BeatRange.finiteAt(i, 0.0)
            eOnlyVariants.append(SinBPDistortionComparison.estimateEOnly(m2A, m2Hr, m2V2p, m2P2v, m2E))
            e2Variants.append(SinBPDistortionComparison.estimateE2(m2A, m2Hr, m2V2p, m2P2v, m2E))
            localAVariants.append(SinBPDistortionComparison.estimateLocalA(m2BeatRange, m2Hr, m2V2p, m2P2v, m2E))
        }

        let eOnlyPostResults = buildVariantPostResults(eOnlyVariants)
        let e2PostResults = buildVariantPostResults(e2Variants)
        let localAPostResults = buildVariantPostResults(localAVariants)

        var rows: [RealtimeBaselineReplay.Row] = []
        rows.reserveCapacity(size)

        for i in 0..<size {
            let row = RealtimeBaselineReplay.Row()
            row.setStatus("RTBP", r.recM1_OutputValid.at(i, 0), r.recM1_RejectReason.at(i, "missing"))
            row.setStatus("SinBP_D", r.recM2_OutputValid.at(i, 0), r.recM2_RejectReason.at(i, "missing"))
            row.setStatus("SinBP_M", r.recM3_OutputValid.at(i, 0), r.recM3_RejectReason.at(i, "missing"))

            // M1
            let m1A = r.recM1_A.finiteAt(i, 0.0)
            let m1Hr = r.recM1_HR.finiteAt(i, 0.0)
            let m1V2p = r.recM1_V2P_relTTP.finiteAt(i, 0.0)
            let m1P2v = r.recM1_P2V_relTTP.finiteAt(i, 0.0)
            let m1AUsed = r.recM1_A_Used.finiteAt(i, m1A)
            let m1HrUsed = r.recM1_HR_Used.finiteAt(i, m1Hr)
            let m1V2pUsed = r.recM1_V2P_relTTP_Used.finiteAt(i, m1V2p)
            let m1P2vUsed = r.recM1_P2V_relTTP_Used.finiteAt(i, m1P2v)
            let m1Features = [m1AUsed, m1HrUsed, m1V2pUsed, m1P2vUsed]
            putCoreBp(row, "M1",
                      r.recM1_SBP.finiteAt(i, 0.0), r.recM1_DBP.finiteAt(i, 0.0),
                      r.recM1_SBP_Raw.finiteAt(i, 0.0), r.recM1_DBP_Raw.finiteAt(i, 0.0),
                      BPPostprocessReplay.getResult(m1PostResults, i))
            row.put("M1_A", m1A)
                .put("M1_A_used", m1AUsed)
                .put("M1_HR", m1Hr)
                .put("M1_HR_used", m1HrUsed)
                .put("M1_V2P_relTTP", m1V2p)
                .put("M1_V2P_relTTP_used", m1V2pUsed)
                .put("M1_P2V_relTTP", m1P2v)
                .put("M1_P2V_relTTP_used", m1P2vUsed)
            let m1Labels = ["intercept", "A", "HR", "V2P_relTTP", "P2V_relTTP"]
            putTerms(row, "M1_SBP_term_", m1Labels,
                     CsvFormatUtils.computeLinearTerms(coefficientsWithIntercept: m1SbpCoefficients, features: m1Features))
            putTerms(row, "M1_DBP_term_", m1Labels,
                     CsvFormatUtils.computeLinearTerms(coefficientsWithIntercept: m1DbpCoefficients, features: m1Features))

            // M2
            let m2A = r.recM2_A.finiteAt(i, 0.0)
            let m2Hr = r.recM2_HR.finiteAt(i, 0.0)
            let m2V2p = r.recM2_V2P_relTTP.finiteAt(i, 0.0)
            let m2P2v = r.recM2_P2V_relTTP.finiteAt(i, 0.0)
            let m2E = r.recM2_E.finiteAt(i, 0.0)
            let m2Stiffness = r.recM2_Stiffness.finiteAt(i, 0.0)
            let m2AUsed = r.recM2_A_Used.finiteAt(i, m2A)
            let m2HrUsed = r.recM2_HR_Used.finiteAt(i, m2Hr)
            let m2V2pUsed = r.recM2_V2P_relTTP_Used.finiteAt(i, m2V2p)
            let m2P2vUsed = r.recM2_P2V_relTTP_Used.finiteAt(i, m2P2v)
            let m2EUsed = r.recM2_E_Used.finiteAt(i, m2E)
            let m2StiffnessUsed = r.recM2_Stiffness_Used.finiteAt(i, m2Stiffness)
            let m2Features = [m2AUsed, m2HrUsed, m2V2pUsed, m2P2vUsed, m2EUsed]
            putCoreBp(row, "M2",
                      r.recM2_SBP.finiteAt(i, 0.0), r.recM2_DBP.finiteAt(i, 0.0),
                      r.recM2_SBP_Raw.finiteAt(i, 0.0), r.recM2_DBP_Raw.finiteAt(i, 0.0),
                      BPPostprocessReplay.getResult(m2PostResults, i))
            row.put("M2_A", m2A)
                .put("M2_A_used", m2AUsed)
                .put("M2_HR", m2Hr)
                .put("M2_HR_used", m2HrUsed)
                .put("M2_V2P_relTTP", m2V2p)
                .put("M2_V2P_relTTP_used", m2V2pUsed)
                .put("M2_P2V_relTTP", m2P2v)
                .put("M2_P2V_relTTP_used", m2P2vUsed)
                .put("M2_E", m2E)
                .put("M2_E_used", m2EUsed)
                .put("M2_Stiffness", m2Stiffness)
                .put("M2_Stiffness_used", m2StiffnessUsed)
                .put("M2_Mean", r.recM2_Mean.finiteAt(i, 0.0))
                .put("M2_Phi", r.recM2_Phi.finiteAt(i, 0.0))
                .put("M2_sinPhi", r.recM2_SinPhi.finiteAt(i, 0.0))
                .put("M2_cosPhi", r.recM2_CosPhi.finiteAt(i, 1.0))
                .put("M2_beat_range", r.recM2_BeatRange.finiteAt(i, 0.0))
                .put("M2_beat_std", r.recM2_BeatStd.finiteAt(i, 0.0))
                .put("M2_systole_ratio", r.recM2_SystoleRatio.finiteAt(i, 0.0))
                .put("M2_diastole_ratio", r.recM2_DiastoleRatio.finiteAt(i, 0.0))
            let m2Labels = ["intercept", "A", "HR", "V2P_relTTP", "P2V_relTTP", "E"]
            putTerms(row, "M2_SBP_term_", m2Labels,
                     CsvFormatUtils.computeLinearTerms(coefficientsWithIntercept: m2SbpCoefficients, features: m2Features))
            putTerms(row, "M2_DBP_term_", m2Labels,
                     CsvFormatUtils.computeLinearTerms(coefficientsWithIntercept: m2DbpCoefficients, features: m2Features))

            putVariant(row, SinBPDistortionComparison.METHOD_E_ONLY, eOnlyVariants[i],
                       BPPostprocessReplay.getResult(eOnlyPostResults, i))
            putVariant(row, SinBPDistortionComparison.METHOD_E2, e2Variants[i],
                       BPPostprocessReplay.getResult(e2PostResults, i))
            putVariant(row, SinBPDistortionComparison.METHOD_LOCAL_A, localAVariants[i],
                       BPPostprocessReplay.getResult(localAPostResults, i))

            // M3
            let m3A = r.recM3_A.finiteAt(i, 0.0)
            let m3Hr = r.recM3_HR.finiteAt(i, 0.0)
            let m3Mean = r.recM3_Mean.finiteAt(i, 0.0)
            let m3AUsed = r.recM3_A_Used.finiteAt(i, m3A)
            let m3HrUsed = r.recM3_HR_Used.finiteAt(i, m3Hr)
            let m3MeanUsed = r.recM3_Mean_Used.finiteAt(i, m3Mean)
            let m3SinPhi = r.recM3_SinPhi.finiteAt(i, 0.0)
            let m3CosPhi = r.recM3_CosPhi.finiteAt(i, 1.0)
            let m3SinPhiUsed = r.recM3_SinPhi_Used.finiteAt(i, m3SinPhi)
            let m3CosPhiUsed = r.recM3_CosPhi_Used.finiteAt(i, m3CosPhi)
            let m3Features = [m3AUsed, m3HrUsed, m3MeanUsed, m3SinPhiUsed, m3CosPhiUsed]
            putCoreBp(row, "M3",
                      r.recM3_SBP.finiteAt(i, 0.0), r.recM3_DBP.finiteAt(i, 0.0),
                      r.recM3_SBP_Raw.finiteAt(i, 0.0), r.recM3_DBP_Raw.finiteAt(i, 0.0),
                      BPPostprocessReplay.getResult(m3PostResults, i))
            row.put("M3_A", m3A)
                .put("M3_A_used", m3AUsed)
                .put("M3_HR", m3Hr)
                .put("M3_HR_used", m3HrUsed)
                .put("M3_Mean", m3Mean)
                .put("M3_Mean_used", m3MeanUsed)
                .put("M3_Phi", r.recM3_Phi.finiteAt(i, 0.0))
                .put("M3_sinPhi", m3SinPhi)
                .put("M3_sinPhi_used", m3SinPhiUsed)
                .put("M3_cosPhi", m3CosPhi)
                .put("M3_cosPhi_used", m3CosPhiUsed)
                .put("M3_beat_range", r.recM3_BeatRange.finiteAt(i, 0.0))
                .put("M3_beat_std", r.recM3_BeatStd.finiteAt(i, 0.0))
                .put("M3_fit_rmse", r.recM3_FitRMSE.finiteAt(i, 0.0))
                .put("M3_systole_ratio", r.recM3_SystoleRatio.finiteAt(i, 0.0))
                .put("M3_diastole_ratio", r.recM3_DiastoleRatio.finiteAt(i, 0.0))
            let m3Labels = ["intercept", "A", "HR", "Mean", "sinPhi", "cosPhi"]
            putTerms(row, "M3_SBP_term_", m3Labels,
                     CsvFormatUtils.computeLinearTerms(coefficientsWithIntercept: m3SbpCoefficients, features: m3Features))
            putTerms(row, "M3_DBP_term_", m3Labels,
                     CsvFormatUtils.computeLinearTerms(coefficientsWithIntercept: m3DbpCoefficients, features: m3Features))

            rows.append(row)
        }

        return RealtimeBaselineReplay.compute(rows: rows)
    }

    private static func buildVariantPostResults(
        _ variants: [SinBPDistortionComparison.VariantResult]
    ) -> [BPPostProcessor.Result] {
        BPPostprocessReplay.buildSeries(
            method: .sinBpD,
            size: variants.count,
            sbpSeries: variants.map { $0.sbp },
            dbpSeries: variants.map { $0.dbp },
            outputValidSeries: variants.map { $0.outputValid },
            rejectReasonSeries: variants.map { $0.rejectReason })
    }

    private static func putCoreBp(
        _ row: RealtimeBaselineReplay.Row,
        _ prefix: String,
        _ sbp: Double, _ dbp: Double,
        _ sbpRaw: Double, _ dbpRaw: Double,
        _ p: BPPostProcessor.Result
    ) {
        row.put("\(prefix)_SBP", sbp)
            .put("\(prefix)_DBP", dbp)
            .put("\(prefix)_SBP_process", sbp)
            .put("\(prefix)_DBP_process", dbp)
            .put("\(prefix)_SBP_raw", sbpRaw)
            .put("\(prefix)_DBP_raw", dbpRaw)
            .put("\(prefix)_MAP_raw", p.mapRaw)
            .put("\(prefix)_PP_raw", p.ppRaw)
            .put("\(prefix)_MAP_smoothed", p.mapSmoothed)
            .put("\(prefix)_PP_smoothed", p.ppSmoothed)
            .put("\(prefix)_MAP_calibrated", p.mapCalibrated)
            .put("\(prefix)_PP_calibrated", p.ppCalibrated)
            .put("\(prefix)_SBP_smoothed", p.sbpSmoothed)
            .put("\(prefix)_DBP_smoothed", p.dbpSmoothed)
            .put("\(prefix)_SBP_calibrated", p.sbpCalibrated)
            .put("\(prefix)_DBP_calibrated", p.dbpCalibrated)
    }

    private static func putVariant(
        _ row: RealtimeBaselineReplay.Row,
        _ prefix: String,
        _ variant: SinBPDistortionComparison.VariantResult,
        _ p: BPPostProcessor.Result
    ) {
        putCoreBp(row, prefix, variant.sbp, variant.dbp, variant.rawSbp, variant.rawDbp, p)
        row.put("\(prefix)_SBP_base", variant.baseSbp)
            .put("\(prefix)_DBP_base", variant.baseDbp)
            .put("\(prefix)_SBP_correction", variant.sbpCorrection)
            .put("\(prefix)_DBP_correction", variant.dbpCorrection)
            .put("\(prefix)_A_used", variant.amplitudeUsed)
            .put("\(prefix)_E_used", variant.distortionUsed)
            .put("\(prefix)_Stiffness_used", variant.stiffnessUsed)
        putTerms(row, "\(prefix)_SBP_term_", variant.featureLabels, variant.sbpTerms)
        putTerms(row, "\(prefix)_DBP_term_", variant.featureLabels, variant.dbpTerms)
    }

    private static func putTerms(
        _ row: RealtimeBaselineReplay.Row,
        _ prefix: String,
        _ labels: [String],
        _ terms: [Double]
    ) {
        var i = 0
        while i < labels.count && i < terms.count {
            row.put(prefix + labels[i], terms[i])
            i += 1
        }
    }

    // MARK: - <name>_meta.json

    static func buildSessionMetaJson(_ r: SessionRecorder, baseName: String, meta: SessionMeta) -> String {
        var root: [String: Any] = [:]
        root["session_id"] = r.sessionId
        root["subject_id"] = r.subjectId
        root["session_number"] = r.sessionNumber
        root["mode"] = r.mode
        root["recording_start_time_ms"] = r.recordingStartTime
        root["recording_end_time_ms"] = Int64(Date().timeIntervalSince1970 * 1000.0)
        root["completed"] = meta.completed
        root["app_version"] = r.appVersion
        root["coefficient_version"] = r.coefficientVersion
        root["clock"] = meta.passiveMapPpMode
            ? "camera_imageinfo_monotonic_ns"
            : "legacy_elapsed_realtime_compatible_monotonic_ns"

        // Device block: iOS analogue of Build.MANUFACTURER / MODEL / DEVICE / SDK_INT.
        var systemInfo = utsname()
        uname(&systemInfo)
        let machine = withUnsafePointer(to: &systemInfo.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) { String(validatingUTF8: $0) ?? "" }
        }
        let device = UIDevice.current
        root["device"] = [
            "manufacturer": "Apple",
            "model": machine,
            "device": device.model,
            "os": device.systemName,
            "os_version": device.systemVersion,
        ]

        root["selftest"] = [
            "forced": meta.forcedPhaseTimelineEnabled,
            "auto_stop": meta.forcedPhaseAutoStop,
            "placement_ms": meta.placementDurationMs,
            "rest_ms": meta.restDurationMs,
            "cold_ms": meta.coldDurationMs,
            "recovery_ms": meta.recoveryDurationMs,
            "press_ms": meta.coldDurationMs,
            "release_ms": meta.recoveryDurationMs,
        ]

        root["vibration"] = [
            "enabled": meta.vibrationEnabled,
            "mode": meta.vibrationMode,
            "off_ms": meta.vibrationOffMs,
            "on_ms": meta.vibrationOnMs,
            "guard_ms": meta.vibrationGuardMs,
            "amplitude": meta.vibrationAmplitude,
            "effect": meta.vibrationEffect,
            "actuator_type_hint": meta.vibrationActuatorTypeHint,
            "active_phases": "rest,cold,recovery",
            "commanded_frequency_hz": NSNull(),
            "frequency_note": "API 34 createWaveform controls timing/amplitude, not actuator carrier frequency; estimate the observed carrier from IMU.",
            "force_input_measured": false,
        ]

        root["finger_ppg"] = [
            "enabled": meta.passiveMapPpMode,
            "protocol": meta.passiveMapPpMode
                ? "front_camera_fingertip_ppg_continuous_vibration"
                : "legacy_front_camera_finger_contact",
            "raw_signal": "fingertip_camera_ppg_only",
            "camera_lens": "front",
            "illumination": "screen",
            "chest_scg": "not_available_from_fingertip_only_capture",
            "clock": "camera_imageinfo_timestamp_ns",
            "camera_timestamp_source": meta.cameraTimestampSource,
            "camera_timestamp_available": meta.cameraTimestampSource != "unavailable",
            "camera_sensor_clock_comparable_to_imu": meta.cameraTimestampSource == "realtime",
        ]

        root["imu"] = [
            "file": baseName + "_IMU_Data.csv",
            "role": meta.passiveMapPpMode
                ? "active_phone_vibration_response_vse_plus_motion_quality_not_chest_scg"
                : "continuous_vibration_response_and_motion",
            "sample_rate_hint_hz": meta.imuAccelSampleRateHintHz,
            "accelerometer_observed_sample_rate_hint_hz": meta.imuAccelSampleRateHintHz,
            "gyroscope_observed_sample_rate_hint_hz": meta.imuGyroSampleRateHintHz,
            "sensors": "accel(m/s^2),gyro(rad/s)",
            "clock": "sensor_event_timestamp_ns",
            "cross_sensor_clock_note": "Use camera/IMU timing and PPG/VSE cross-features only when finger_ppg.camera_sensor_clock_comparable_to_imu is true.",
            "accelerometer_name": meta.imuAccelName,
            "accelerometer_vendor": meta.imuAccelVendor,
            "accelerometer_resolution_m_s2": meta.imuAccelResolution,
            "accelerometer_max_range_m_s2": meta.imuAccelMaximumRange,
            "accelerometer_min_delay_us": meta.imuAccelMinDelayUs,
            "gyroscope_name": meta.imuGyroName,
            "gyroscope_vendor": meta.imuGyroVendor,
            "gyroscope_resolution_rad_s": meta.imuGyroResolution,
            "gyroscope_max_range_rad_s": meta.imuGyroMaximumRange,
            "gyroscope_min_delay_us": meta.imuGyroMinDelayUs,
        ]

        root["quality_gate"] = [
            "passed": meta.qualityGatePassed,
            "amplitude_passed": meta.amplitudeGatePassed,
            "exposure_passed": meta.exposureGatePassed,
            "position_passed": meta.positionGatePassed,
            "area_passed": meta.areaGatePassed,
            "stable_duration_ms": meta.qualityGateStableDurationMs,
            "ppg_amplitude_threshold": meta.qualityGatePpgAmplitudeThreshold,
            "min_y_threshold": meta.qualityGateMinYThreshold,
            "max_y_threshold": meta.qualityGateMaxYThreshold,
            "contact_area_baseline_px2": meta.contactAreaBaseline,
            "contact_area_max_px2": meta.contactAreaMax,
            "contact_area_full_px2": meta.contactAreaFull,
            "contact_area_reference_density": meta.referenceDensity,
            "contact_area_device_density": meta.deviceDensity,
            "contact_area_percent_basis": "(normalized_in_zone_contact_area - baseline) / (full - baseline)",
            "contact_area_basis": "in_zone_contact_area_normalized_to_pixel8_density",
            "in_zone_sample_count": meta.inZoneSampleCount,
            "touch_target_tolerance_px": meta.touchTargetTolerancePx,
        ]

        root["color_recording"] = [
            "format": "YUV_420_888_roi_means",
            "note": "中心ROIのYUV平均を保存し、端末ではBT.601 limited-rangeでR/G/B平均へ復元する。解析ではR/G/BとY/Cb/Crを候補として品質選択する。",
            "pc_yuv_to_rgb_formula": "C=Y-16; D=U-128; E=V-128; R=clip((298*C+409*E+128)>>8); G=clip((298*C-100*D-208*E+128)>>8); B=clip((298*C+516*D+128)>>8)",
            "roi_center_x_ratio": 0.5,
            "roi_center_y_ratio": 0.5,
            "roi_center_inset_ratio": ROI_CENTER_INSET_RATIO,
            "roi_sample_stride": ROI_SAMPLE_STRIDE,
            "columns": "Y_mean,U_mean,V_mean,R_mean,G_mean,B_mean",
        ]
        root["green_raw"] = "raw BT.601 limited-range reconstructed G_mean from the center ROI, pre-Logic, no smoothing/normalization"

        func phaseObject(_ phase: Int, _ durationMs: Int64) -> [String: Any] {
            ["phase": phase, "duration_ms": durationMs, "duration_s": Double(durationMs) / 1000.0]
        }
        root["phases"] = [
            "placement": phaseObject(SessionRecorder.PHASE_PLACEMENT, meta.placementDurationMs),
            "rest": phaseObject(SessionRecorder.PHASE_REST, meta.restDurationMs),
            "cold": phaseObject(SessionRecorder.PHASE_COLD, meta.coldDurationMs),
            "recovery": phaseObject(SessionRecorder.PHASE_RECOVERY, meta.recoveryDurationMs),
        ]

        var phaseTimeline: [[String: Any]] = []
        for phase in SessionRecorder.PHASE_PLACEMENT...SessionRecorder.PHASE_RECOVERY {
            phaseTimeline.append([
                "phase": phase,
                "name": phaseName(phase),
                "start_time_ms": meta.phaseStartTimesMs.at(phase, 0),
                "end_time_ms": meta.phaseEndTimesMs.at(phase, 0),
            ])
        }
        // WHY: `phases` records the protocol layout; the legacy start/end arrays are
        // kept under a separate key for analysis compatibility.
        root["phase_timeline"] = phaseTimeline

        root["geometry"] = [
            "screen_width_px": meta.screenWidthPx,
            "screen_height_px": meta.screenHeightPx,
            "overlay_width_px": meta.overlayWidthPx,
            "overlay_height_px": meta.overlayHeightPx,
            "camera_hole_center_x_px": meta.cameraHoleCenterX,
            "camera_hole_center_y_px": meta.cameraHoleCenterY,
            "touch_target_center_x_px": meta.touchTargetCenterX,
            "touch_target_center_y_px": meta.touchTargetCenterY,
            "touch_target_top_y_px": meta.touchTargetTopYPx,
            "touch_target_half_width_px": meta.touchTargetHalfWidthPx,
            "touch_target_full_height_px": meta.touchTargetHalfHeightPx,
            "touch_target_shape": "bottom_half_ellipse",
            "camera_to_touch_offset_px": meta.cameraToTouchOffsetPx,
        ]

        guard let data = try? JSONSerialization.data(
            withJSONObject: root,
            options: [.prettyPrinted, .withoutEscapingSlashes]),
              let json = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return json
    }

    private static func phaseName(_ phase: Int) -> String {
        switch phase {
        case SessionRecorder.PHASE_PLACEMENT: return "placement"
        case SessionRecorder.PHASE_REST: return "rest"
        case SessionRecorder.PHASE_COLD: return "cold"
        case SessionRecorder.PHASE_RECOVERY: return "recovery"
        default: return "unknown"
        }
    }
}
