import AVFoundation
import CoreVideo

/// Faithful port of the orchestration core of `GreenValueAnalyzer.java`.
///
/// Owns the logic map (Logic1/Logic2) and the three BP estimators, wires their callbacks
/// exactly as the Android build does, and drives the per-frame pipeline:
/// pixel buffer → ROI green (BT.601) → logic → smoothed IBI/HR → BP estimators → UI callbacks.
///
/// Recording / CSV / phase-state-machine are layered on in the logging phase; this class
/// exposes the same public surface the UI drives.
public final class GreenValueAnalyzer {

    // MARK: Phase / quality-gate constants (verbatim from GreenValueAnalyzer.java)
    public static let PHASE_PLACEMENT = 0
    public static let PHASE_REST = 1
    public static let PHASE_COLD = 2
    public static let PHASE_RECOVERY = 3
    public static let MODE_PASSIVE_MAP_PP = 11

    static let QUALITY_GATE_STABLE_DURATION_MS: Int64 = 10_000
    static let REST_PHASE_DURATION_MS: Int64 = 120_000
    static let COLD_PHASE_DURATION_MS: Int64 = 60_000
    static let RECOVERY_PHASE_DURATION_MS: Int64 = 120_000
    static let UI_STATE_UPDATE_INTERVAL_MS: Int64 = 100
    static let QUALITY_GATE_PPG_AMPLITUDE_THRESHOLD = 1.5
    static let QUALITY_GATE_MIN_Y_THRESHOLD = 35.0
    static let QUALITY_GATE_MAX_Y_THRESHOLD = 200.0
    static let CONTACT_AREA_BASELINE = 16_000.0
    static let CONTACT_AREA_FULL = 18_000.0
    static let CONTACT_AREA_MAX = 18_000.0
    static let GREEN_BASELINE_ALPHA = 0.02

    // MARK: Phase state
    private var currentPhase = GreenValueAnalyzer.PHASE_PLACEMENT
    private var currentPhaseStartMs: Int64 = 0
    private var qualityGateStableStartMs: Int64 = 0
    private var phaseStartTimesMs: [Int64] = [-1, -1, -1, -1]
    private var phaseEndTimesMs: [Int64] = [-1, -1, -1, -1]
    private var greenBaseline = 0.0
    private var greenBaselineInitialized = false
    private var lastUiStateDispatchMs: Int64 = 0
    private var latestTouchSnapshot = TouchFrameSnapshot()
    private var testModeActive = false

    private var lastAmplitudeGatePassed = false
    private var lastExposureGatePassed = false
    private var lastPositionGatePassed = false
    private var lastAreaGatePassed = false
    private var lastQualityGatePassed = false

    // Forced (PC-driven self-test) timeline
    private var forcedPhaseTimelineEnabled = false
    private var forcedPhaseAutoStop = false
    private var forcedPlacementDurationMs: Int64 = 1
    private var forcedRestDurationMs: Int64 = 1
    private var forcedColdDurationMs: Int64 = 1
    private var forcedRecoveryDurationMs: Int64 = 1
    private var forcedPhaseCompletionNotified = false
    private var measurementLockRequested = false

    // MARK: Hooks supplied by the integrator
    /// Throttled (>= 100 ms) oscillometric/quality/phase state for the UI.
    public var onOscillometricUiState: ((OscillometricUiState) -> Void)?
    /// Continuous vibration control during REST/COLD/RECOVERY (wired to the biofeedback controller).
    public var onVibrationContinuousRequested: (() -> Void)?
    public var onVibrationStopRequested: (() -> Void)?
    /// Screen-lock requests around the measurement phases.
    public var onMeasurementLockRequested: (() -> Void)?
    public var onMeasurementLockReleased: (() -> Void)?
    /// Fired once the recovery phase completes.
    public var onForcedPhaseTimelineCompleted: (() -> Void)?
    /// Live IMU readings for the UI state (supplied by the IMU recorder).
    public var imuSampleRateProvider: (() -> Double)?
    public var imuVibRmsProvider: (() -> Double)?
    /// Vibration state tags written into every recorded wave frame.
    public var vibStateProvider: (() -> Int)?
    public var burstIdProvider: (() -> Int)?

    /// Accumulates every logged frame/beat; consumed by `CsvWriters.exportAll`.
    public let recorder = SessionRecorder()
    private let vibrationBurstController: VibrationBurstController
    private let imuRecorder: ImuRecorder
    private var beatCounter = 0
    private var lastRecordedIbi: Double = -1
    private var currentModeIndex = -1
    private var latestCameraMetadata = CameraMetadata()
    private var latestOscillometricState: OscillometricUiState?
    private var sinPhaseOffset = 0.25
    private var lastRecordedSinCurveEndTime: Int64 = 0
    private var passiveMapPpMode = false

    public func setModeIndex(_ mode: Int) { currentModeIndex = mode }

    // MARK: Logic map
    private var logicMap: [String: BaseLogic] = [:]
    private var activeLogic = "Logic1"

    // MARK: Estimators (injected by the view controller, mirroring MainActivity)
    private var bpEstimator: RealtimeBP?
    private var sinBPDistortion: SinBPDistortion?
    private var sinBPModel: SinBPModel?

    // MARK: ISO gating
    private var currentISO = 600
    private var isDetectionEnabled = true

    // MARK: Live values
    private var IBI = 0.0
    private var lastValidBpm = 0.0
    private var lastValidSd = 0.0

    private var isRecordingActive = false

    // MARK: UI callbacks (invoked on the main queue)
    /// (value, ibi, hr, bpmSd, smoothedIbi, smoothedBpm)
    public var onValues: ((Double, Double, Double, Double, Double, Double) -> Void)?
    /// Newest corrected green sample for the waveform chart.
    public var onChartValue: ((Double) -> Void)?
    /// Camera metadata for the sensor-info panel.
    public var onCameraInfo: ((CameraMetadata) -> Void)?

    public init() {
        let vibration = VibrationBurstController()
        vibrationBurstController = vibration
        imuRecorder = ImuRecorder(vibrationBurstController: vibration)
        _ = logic(named: "Logic1") // ensure Logic1 exists for callback wiring
        imuRecorder.phaseProvider = { [weak self] in
            self?.currentPhase ?? GreenValueAnalyzer.PHASE_PLACEMENT
        }
        onVibrationContinuousRequested = { [weak vibration] in vibration?.startContinuous() }
        onVibrationStopRequested = { [weak vibration] in vibration?.stop() }
        imuSampleRateProvider = { [weak imuRecorder] in imuRecorder?.getAccelerometerSampleRateHintHz() ?? 0.0 }
        imuVibRmsProvider = { [weak imuRecorder] in imuRecorder?.getLastBurstAccelAcRms() ?? 0.0 }
        vibStateProvider = { [weak vibration] in vibration?.getVibState() ?? VibrationBurstController.STATE_OFF }
        burstIdProvider = { [weak vibration] in vibration?.getBurstId() ?? 0 }
    }

    // MARK: Logic management

    private func logic(named name: String) -> BaseLogic {
        if let existing = logicMap[name] { return existing }
        let created: BaseLogic = (name == "Logic2") ? Logic2() : Logic1()
        created.updateISO(currentISO)
        logicMap[name] = created
        return created
    }

    public func setActiveLogic(_ name: String) {
        activeLogic = name
        let logic = self.logic(named: name)
        bpEstimator?.setLogicRef(logic)
        sinBPDistortion?.setLogicRef(logic)
        sinBPModel?.setLogicRef(logic)
    }

    public func getLogicProcessor(_ name: String) -> BaseLogic { logic(named: name) }

    // MARK: Estimator wiring (mirrors GreenValueAnalyzer.setBpEstimator/… on Android)

    public func setBpEstimator(_ estimator: RealtimeBP?) {
        bpEstimator = estimator
        guard let estimator = estimator else { return }
        let l1 = logic(named: "Logic1")
        let l2 = logic(named: "Logic2")
        l1.setBPFrameCallback { [weak estimator] cg, ibi in estimator?.update(cg, ibi) }
        l2.setBPFrameCallback { [weak estimator] cg, ibi in estimator?.update(cg, ibi) }
        estimator.setLogicRef(l1)
    }

    public func setSinBPDistortion(_ estimator: SinBPDistortion?) {
        sinBPDistortion = estimator
        guard let estimator = estimator else { return }
        let l1 = logic(named: "Logic1")
        let l2 = logic(named: "Logic2")
        l1.setSinBPCallback { [weak estimator] cg, ts in estimator?.update(cg, ts) }
        l2.setSinBPCallback { [weak estimator] cg, ts in estimator?.update(cg, ts) }
        estimator.setLogicRef(l1)
    }

    public func setSinBPModel(_ estimator: SinBPModel?) {
        sinBPModel = estimator
        guard let estimator = estimator else { return }
        let l1 = logic(named: "Logic1")
        let l2 = logic(named: "Logic2")
        l1.setSinBPModelCallback { [weak estimator] cg, ts in estimator?.update(cg, ts) }
        l2.setSinBPModelCallback { [weak estimator] cg, ts in estimator?.update(cg, ts) }
        estimator.setLogicRef(l1)
    }

    // MARK: ISO

    public func updateISO(_ iso: Int) {
        currentISO = iso
        isDetectionEnabled = iso >= 300
        for logic in logicMap.values { logic.updateISO(iso) }
        bpEstimator?.updateISO(iso)
        sinBPDistortion?.updateISO(iso)
        sinBPModel?.updateISO(iso)
    }

    // MARK: Session configuration and persistence

    public func configureSession(_ sessionId: String, subjectId: String, sessionNumber: Int,
                                 mode: Int, appVersion: String = "1.0",
                                 coefficientVersion: String = "") {
        recorder.sessionId = sessionId
        recorder.subjectId = subjectId
        recorder.sessionNumber = sessionNumber
        recorder.mode = mode
        recorder.appVersion = appVersion
        recorder.coefficientVersion = coefficientVersion
        currentModeIndex = mode
    }

    public func setPassiveMapPpMode(_ enabled: Bool) {
        passiveMapPpMode = enabled
    }

    public func setSinPhaseOffset(_ offset: Double) {
        sinPhaseOffset = max(-1.0, min(1.0, offset))
    }

    public func getSinPhaseOffset() -> Double { sinPhaseOffset }

    public func buildImuCsv() -> String { imuRecorder.buildCsv() }

    public func liveBpSnapshot() -> CsvWriters.LiveBpSnapshot {
        var snapshot = CsvWriters.LiveBpSnapshot()
        snapshot.sbp = bpEstimator?.getLastDisplayedSbp() ?? 0.0
        snapshot.dbp = bpEstimator?.getLastDisplayedDbp() ?? 0.0
        snapshot.sbpAvg = bpEstimator?.getLastDisplayedSbpAvg() ?? 0.0
        snapshot.dbpAvg = bpEstimator?.getLastDisplayedDbpAvg() ?? 0.0
        snapshot.sinSbp = sinBPDistortion?.getLastDisplayedSinSBP() ?? 0.0
        snapshot.sinDbp = sinBPDistortion?.getLastDisplayedSinDBP() ?? 0.0
        snapshot.sinSbpAvg = sinBPDistortion?.getLastDisplayedSinSBPAvg() ?? 0.0
        snapshot.sinDbpAvg = sinBPDistortion?.getLastDisplayedSinDBPAvg() ?? 0.0
        return snapshot
    }

    public func makeSessionMeta(cameraTimestampSource: String = "unavailable") -> CsvWriters.SessionMeta {
        var meta = CsvWriters.SessionMeta()
        meta.passiveMapPpMode = passiveMapPpMode
        meta.cameraTimestampSource = cameraTimestampSource
        meta.qualityGatePassed = lastQualityGatePassed
        meta.amplitudeGatePassed = lastAmplitudeGatePassed
        meta.exposureGatePassed = lastExposureGatePassed
        meta.positionGatePassed = lastPositionGatePassed
        meta.areaGatePassed = lastAreaGatePassed
        meta.phaseStartTimesMs = phaseStartTimesMs
        meta.phaseEndTimesMs = phaseEndTimesMs
        meta.vibrationMode = passiveMapPpMode ? VibrationBurstController.MODE_CONTINUOUS : VibrationBurstController.MODE
        meta.vibrationEffect = vibrationBurstController.getEffectName()
        meta.vibrationActuatorTypeHint = vibrationBurstController.getActuatorTypeHint()
        meta.imuAccelSampleRateHintHz = imuRecorder.getAccelerometerSampleRateHintHz()
        meta.imuGyroSampleRateHintHz = imuRecorder.getGyroscopeSampleRateHintHz()
        meta.imuAccelName = imuRecorder.getAccelerometerName()
        meta.imuAccelVendor = imuRecorder.getAccelerometerVendor()
        meta.imuAccelResolution = Double(imuRecorder.getAccelerometerResolution())
        meta.imuAccelMaximumRange = Double(imuRecorder.getAccelerometerMaximumRange())
        meta.imuAccelMinDelayUs = imuRecorder.getAccelerometerMinDelayUs()
        meta.imuGyroName = imuRecorder.getGyroscopeName()
        meta.imuGyroVendor = imuRecorder.getGyroscopeVendor()
        meta.imuGyroResolution = Double(imuRecorder.getGyroscopeResolution())
        meta.imuGyroMaximumRange = Double(imuRecorder.getGyroscopeMaximumRange())
        meta.imuGyroMinDelayUs = imuRecorder.getGyroscopeMinDelayUs()
        return meta
    }

    public func exportSession(baseName: String, cameraTimestampSource: String = "unavailable") throws -> [URL] {
        try CsvWriters.exportAll(recorder: recorder,
                                 baseName: baseName,
                                 imuCsv: imuRecorder.buildCsv(),
                                 liveBp: liveBpSnapshot(),
                                 meta: makeSessionMeta(cameraTimestampSource: cameraTimestampSource))
    }

    // MARK: Recording control

    public func startRecording() {
        recorder.clear()
        recorder.recordingStartTime = SystemClockMs.now()
        recorder.mode = currentModeIndex
        beatCounter = 0
        lastRecordedIbi = -1
        lastRecordedSinCurveEndTime = 0
        isRecordingActive = true
        resetOscillometricState()
        imuRecorder.start()
        setCurrentPhase(Self.PHASE_PLACEMENT, SystemClockMs.now())
    }

    public func stopRecording() {
        isRecordingActive = false
        finalizeCurrentPhase(SystemClockMs.now())
        imuRecorder.stop()
    }

    public func reset() {
        imuRecorder.stop()
        imuRecorder.clear()
        recorder.clear()
        for logic in logicMap.values { logic.reset() }
        bpEstimator?.reset()
        sinBPDistortion?.reset()
        sinBPModel?.reset()
        IBI = 0.0
        lastValidBpm = 0.0
        lastValidSd = 0.0
        beatCounter = 0
        lastRecordedIbi = -1
        lastRecordedSinCurveEndTime = 0
        onVibrationStopRequested?()
        notifyMeasurementLockReleasedIfNeeded()
        resetOscillometricState()
        DispatchQueue.main.async { [weak self] in
            self?.onValues?(0, 0, 0, 0, 0, 0)
        }
    }

    // MARK: Queries

    public func getCurrentIBI() -> Double { IBI }
    public func getLatestIbi() -> Double { IBI }
    public func getLatestSmoothedBpm() -> Double {
        let logic = self.logic(named: activeLogic)
        return logic.getSmoothedBpm()
    }

    // MARK: Touch input (approximated on iOS — see TouchFrameSnapshot)

    public func updateTouchMeasurements(cx: Double, cy: Double, major: Double, minor: Double,
                                        size: Double, pressure: Double, valid: Bool) {
        var snapshot = TouchFrameSnapshot()
        snapshot.cx = cx
        snapshot.cy = cy
        snapshot.major = major
        snapshot.minor = minor
        snapshot.size = size
        snapshot.pressure = pressure
        snapshot.valid = valid
        // Ellipse area from the reported axes; Android sampled a real contact mask.
        let area = valid ? Double.pi * (major / 2.0) * (minor / 2.0) : 0.0
        snapshot.rawContactArea = area
        snapshot.inZoneContactArea = area
        snapshot.contactArea = area
        latestTouchSnapshot = snapshot
    }

    public func setTestModeActive(_ active: Bool) {
        testModeActive = active
        if active && !isRecordingActive {
            resetOscillometricState()
            imuRecorder.start()
            setCurrentPhase(Self.PHASE_PLACEMENT, SystemClockMs.now())
        } else if !active && !isRecordingActive {
            setCurrentPhase(Self.PHASE_PLACEMENT, SystemClockMs.now())
            vibrationBurstController.stop()
            imuRecorder.stop()
        }
    }

    public func configureForcedPhaseTimeline(enabled: Bool, autoStop: Bool,
                                             placementMs: Int64, restMs: Int64,
                                             coldMs: Int64, recoveryMs: Int64) {
        forcedPhaseTimelineEnabled = enabled
        forcedPhaseAutoStop = autoStop
        forcedPlacementDurationMs = max(1, placementMs)
        forcedRestDurationMs = max(1, restMs)
        forcedColdDurationMs = max(1, coldMs)
        forcedRecoveryDurationMs = max(1, recoveryMs)
    }

    // MARK: Phase durations

    private func getActivePlacementDurationMs() -> Int64 {
        forcedPhaseTimelineEnabled ? forcedPlacementDurationMs : Self.QUALITY_GATE_STABLE_DURATION_MS
    }
    private func getActiveRestDurationMs() -> Int64 {
        forcedPhaseTimelineEnabled ? forcedRestDurationMs : Self.REST_PHASE_DURATION_MS
    }
    private func getActiveColdDurationMs() -> Int64 {
        forcedPhaseTimelineEnabled ? forcedColdDurationMs : Self.COLD_PHASE_DURATION_MS
    }
    private func getActiveRecoveryDurationMs() -> Int64 {
        forcedPhaseTimelineEnabled ? forcedRecoveryDurationMs : Self.RECOVERY_PHASE_DURATION_MS
    }

    // MARK: Quality gate

    private func updateGreenBaseline(_ greenValue: Double) -> Double {
        if !greenBaselineInitialized {
            greenBaseline = greenValue
            greenBaselineInitialized = true
        } else {
            greenBaseline += Self.GREEN_BASELINE_ALPHA * (greenValue - greenBaseline)
        }
        return greenBaseline
    }

    private func getContactAreaStatus(_ contactArea: Double, _ touchValid: Bool) -> String {
        if !touchValid || contactArea <= 0.0 { return "基準以下" }
        if contactArea < Self.CONTACT_AREA_BASELINE { return "基準以下" }
        if contactArea > Self.CONTACT_AREA_MAX { return "大きすぎ" }
        return "OK"
    }

    private func getExposureStatus(_ yMean: Double) -> String {
        if yMean < Self.QUALITY_GATE_MIN_Y_THRESHOLD { return "暗すぎ" }
        if yMean > Self.QUALITY_GATE_MAX_Y_THRESHOLD { return "明るすぎ(指浮き)" }
        return "OK"
    }

    private static func clamp01(_ v: Double) -> Double { v < 0 ? 0 : (v > 1 ? 1 : v) }

    private func getCurrentPressTarget(_ frameTimestampMs: Int64) -> Double {
        let phaseElapsedMs = max(0, frameTimestampMs - currentPhaseStartMs)
        if currentPhase == Self.PHASE_COLD {
            return Self.clamp01(Double(phaseElapsedMs) / Double(getActiveColdDurationMs()))
        }
        if currentPhase == Self.PHASE_RECOVERY {
            return Self.clamp01(1.0 - Double(phaseElapsedMs) / Double(getActiveRecoveryDurationMs()))
        }
        return 0.0
    }

    private func getPhaseRemainingMs(_ frameTimestampMs: Int64, _ qualityPassed: Bool) -> Int64 {
        let phaseElapsedMs = max(0, frameTimestampMs - currentPhaseStartMs)
        switch currentPhase {
        case Self.PHASE_PLACEMENT:
            if forcedPhaseTimelineEnabled {
                return max(0, getActivePlacementDurationMs() - phaseElapsedMs)
            }
            if !qualityPassed || qualityGateStableStartMs <= 0 {
                return getActivePlacementDurationMs()
            }
            return max(0, getActivePlacementDurationMs() - (frameTimestampMs - qualityGateStableStartMs))
        case Self.PHASE_REST:
            return max(0, getActiveRestDurationMs() - phaseElapsedMs)
        case Self.PHASE_COLD:
            return max(0, getActiveColdDurationMs() - phaseElapsedMs)
        case Self.PHASE_RECOVERY:
            return max(0, getActiveRecoveryDurationMs() - phaseElapsedMs)
        default:
            return 0
        }
    }

    private func computeCurrentPressProgress(_ contactArea: Double) -> Double {
        let denominator = Self.CONTACT_AREA_FULL - Self.CONTACT_AREA_BASELINE
        if denominator <= 0.0 { return 0.0 }
        return Self.clamp01((contactArea - Self.CONTACT_AREA_BASELINE) / denominator)
    }

    // MARK: Phase state machine

    private func advancePhaseState(_ frameTimestampMs: Int64, _ qualityPassed: Bool) {
        if currentPhase == Self.PHASE_PLACEMENT {
            if forcedPhaseTimelineEnabled {
                if currentPhaseStartMs > 0
                    && frameTimestampMs - currentPhaseStartMs >= getActivePlacementDurationMs() {
                    setCurrentPhase(Self.PHASE_REST, frameTimestampMs)
                }
            } else if qualityPassed {
                if qualityGateStableStartMs <= 0 {
                    qualityGateStableStartMs = frameTimestampMs
                } else if frameTimestampMs - qualityGateStableStartMs >= getActivePlacementDurationMs() {
                    setCurrentPhase(Self.PHASE_REST, frameTimestampMs)
                }
            } else {
                qualityGateStableStartMs = 0
            }
            return
        }

        let phaseElapsedMs = frameTimestampMs - currentPhaseStartMs
        if currentPhase == Self.PHASE_REST && phaseElapsedMs >= getActiveRestDurationMs() {
            setCurrentPhase(Self.PHASE_COLD, frameTimestampMs)
        } else if currentPhase == Self.PHASE_COLD && phaseElapsedMs >= getActiveColdDurationMs() {
            setCurrentPhase(Self.PHASE_RECOVERY, frameTimestampMs)
        } else if currentPhase == Self.PHASE_RECOVERY && phaseElapsedMs >= getActiveRecoveryDurationMs() {
            phaseEndTimesMs[Self.PHASE_RECOVERY] = frameTimestampMs
            notifyMeasurementLockReleasedIfNeeded()
            notifyForcedPhaseTimelineCompletedIfNeeded()
        }
    }

    private func setCurrentPhase(_ newPhase: Int, _ timestampMs: Int64) {
        let previousPhase = currentPhase
        if currentPhase >= 0 && currentPhase < phaseEndTimesMs.count && phaseStartTimesMs[currentPhase] >= 0 {
            phaseEndTimesMs[currentPhase] = timestampMs
        }
        currentPhase = newPhase
        currentPhaseStartMs = timestampMs
        if newPhase >= 0 && newPhase < phaseStartTimesMs.count && phaseStartTimesMs[newPhase] < 0 {
            phaseStartTimesMs[newPhase] = timestampMs
        }
        // The motor stays continuously on through rest→cold→recovery (mode 11 excitation input).
        if newPhase == Self.PHASE_REST || newPhase == Self.PHASE_COLD || newPhase == Self.PHASE_RECOVERY {
            onVibrationContinuousRequested?()
        } else {
            onVibrationStopRequested?()
        }
        if previousPhase == Self.PHASE_PLACEMENT && newPhase == Self.PHASE_REST {
            notifyMeasurementLockRequestedIfNeeded()
        } else if newPhase == Self.PHASE_PLACEMENT {
            notifyMeasurementLockReleasedIfNeeded()
        }
    }

    private func finalizeCurrentPhase(_ timestampMs: Int64) {
        if currentPhase >= 0 && currentPhase < phaseEndTimesMs.count {
            phaseEndTimesMs[currentPhase] = timestampMs
        }
        onVibrationStopRequested?()
        notifyMeasurementLockReleasedIfNeeded()
    }

    private func notifyForcedPhaseTimelineCompletedIfNeeded() {
        if (forcedPhaseTimelineEnabled && !forcedPhaseAutoStop) || forcedPhaseCompletionNotified {
            return
        }
        forcedPhaseCompletionNotified = true
        onForcedPhaseTimelineCompleted?()
    }

    private func notifyMeasurementLockRequestedIfNeeded() {
        if measurementLockRequested { return }
        measurementLockRequested = true
        onMeasurementLockRequested?()
    }

    private func notifyMeasurementLockReleasedIfNeeded() {
        if !measurementLockRequested { return }
        measurementLockRequested = false
        onMeasurementLockReleased?()
    }

    private func resetOscillometricState() {
        currentPhase = Self.PHASE_PLACEMENT
        currentPhaseStartMs = SystemClockMs.now()
        qualityGateStableStartMs = 0
        phaseStartTimesMs = [-1, -1, -1, -1]
        phaseEndTimesMs = [-1, -1, -1, -1]
        phaseStartTimesMs[Self.PHASE_PLACEMENT] = currentPhaseStartMs
        greenBaseline = 0
        greenBaselineInitialized = false
        forcedPhaseCompletionNotified = false
        lastUiStateDispatchMs = 0
    }

    /// Builds the UI/quality state, optionally advancing the phase machine.
    private func buildOscillometricUiState(_ frameTimestampMs: Int64,
                                           _ greenValue: Double,
                                           _ dcGreen: Double,
                                           _ yuv: YuvMeans,
                                           _ touch: TouchFrameSnapshot,
                                           _ advancePhase: Bool) -> OscillometricUiState {
        var amplitude = 0.0
        if let bpEstimator = bpEstimator {
            amplitude = max(amplitude, bpEstimator.getLastAmplitude())
        }
        if let sinBPDistortion = sinBPDistortion {
            amplitude = max(amplitude, sinBPDistortion.getCurrentRegressionAmplitude())
        }
        amplitude = max(amplitude, abs(greenValue - dcGreen))

        let amplitudePassed = amplitude >= Self.QUALITY_GATE_PPG_AMPLITUDE_THRESHOLD
        let exposureStatus = getExposureStatus(yuv.yMean)
        let exposurePassed = exposureStatus == "OK"
        let positionPassed = touch.valid
        let areaStatus = getContactAreaStatus(touch.contactArea, touch.valid)
        let areaPassed = areaStatus == "OK"
        // Quality gating is deliberately amplitude + exposure only; position/area/touch are
        // computed for logging and display but excluded from the pass condition.
        let qualityPassed = amplitudePassed && exposurePassed

        if advancePhase {
            advancePhaseState(frameTimestampMs, qualityPassed)
        }

        lastAmplitudeGatePassed = amplitudePassed
        lastExposureGatePassed = exposurePassed
        lastPositionGatePassed = positionPassed
        lastAreaGatePassed = areaPassed
        lastQualityGatePassed = qualityPassed

        return OscillometricUiState(
            phase: currentPhase,
            pressTarget: getCurrentPressTarget(frameTimestampMs),
            currentPressProgress: computeCurrentPressProgress(touch.contactArea),
            contactArea: touch.contactArea,
            rawContactArea: touch.rawContactArea,
            inZoneContactArea: touch.inZoneContactArea,
            yMean: yuv.yMean,
            uMean: yuv.uMean,
            vMean: yuv.vMean,
            touchPressure: touch.pressure,
            touchCx: touch.cx,
            touchCy: touch.cy,
            touchMajor: touch.major,
            touchMinor: touch.minor,
            greenValue: greenValue,
            dcGreenValue: dcGreen,
            qualityPassed: qualityPassed,
            amplitudePassed: amplitudePassed,
            exposurePassed: exposurePassed,
            exposureStatus: exposureStatus,
            positionPassed: positionPassed,
            areaPassed: areaPassed,
            areaStatus: areaStatus,
            touchValid: touch.valid,
            phaseRemainingMs: getPhaseRemainingMs(frameTimestampMs, qualityPassed),
            imuHz: imuSampleRateProvider?() ?? 0.0,
            imuVibRms: imuVibRmsProvider?() ?? 0.0)
    }

    /// Throttled to >= UI_STATE_UPDATE_INTERVAL_MS, delivered on the main queue.
    private func dispatchOscillometricUiState(_ state: OscillometricUiState, _ nowMs: Int64) {
        if nowMs - lastUiStateDispatchMs < Self.UI_STATE_UPDATE_INTERVAL_MS { return }
        lastUiStateDispatchMs = nowMs
        DispatchQueue.main.async { [weak self] in self?.onOscillometricUiState?(state) }
    }

    // MARK: Frame pipeline

    /// Called from the camera analysis queue for every frame.
    public func process(pixelBuffer: CVPixelBuffer, sensorTimestampNs: Int64, metadata: CameraMetadata) {
        latestCameraMetadata = metadata
        if metadata.iso >= 0 {
            updateISO(Int(metadata.iso))
        }
        DispatchQueue.main.async { [weak self] in self?.onCameraInfo?(metadata) }

        guard let yuv = Self.roiYuvMeans(from: pixelBuffer) else { return }
        let g = yuv.gMean
        let frameTimestampMs = SystemClockMs.now()

        let callbackElapsedNs = Int64(DispatchTime.now().uptimeNanoseconds)

        // Android order: run the logic first, then build the quality/phase state from the
        // *corrected* green value, then record the frame.
        let lp = logic(named: activeLogic)
        lp.setCurrentFrameTimestampMs(frameTimestampMs)
        let r = lp.processGreenValueData(g)
        let frameGreen = r?.getCorrectedGreenValue() ?? g

        // Quality gate + cold-pressor phase machine. The phase only advances while a
        // session is recording (or in TEST mode), matching the Android behaviour.
        let dcGreen = updateGreenBaseline(frameGreen)
        let advancePhase = isRecordingActive || testModeActive
        let state = buildOscillometricUiState(frameTimestampMs, frameGreen, dcGreen, yuv,
                                              latestTouchSnapshot, advancePhase)
        latestOscillometricState = state

        if isRecordingActive {
            let touch = latestTouchSnapshot
            recorder.recordWaveFrame(
                frameTimestampMs: frameTimestampMs,
                greenValue: frameGreen,
                rawGreen: g,
                sinWave: 0.0,
                yuvMeans: SessionRecorder.YuvMeans(yMean: yuv.yMean, uMean: yuv.uMean, vMean: yuv.vMean,
                                                   rMean: yuv.rMean, gMean: yuv.gMean, bMean: yuv.bMean),
                touch: SessionRecorder.TouchFrameSnapshot(contactArea: touch.contactArea,
                                                          pressure: touch.pressure,
                                                          cx: touch.cx, cy: touch.cy,
                                                          major: touch.major, minor: touch.minor,
                                                          valid: touch.valid),
                phase: state.phase,
                pressTarget: state.pressTarget,
                elapsedNs: sensorTimestampNs > 0 ? sensorTimestampNs : callbackElapsedNs,
                callbackElapsedNs: callbackElapsedNs,
                vibState: vibStateProvider?() ?? 0,
                burstId: burstIdProvider?() ?? 0)
            recorder.recordSinWaveFrame(amplitude: sinBPDistortion?.getCurrentAmplitude() ?? 0.0,
                                        mean: sinBPDistortion?.getCurrentMean() ?? 0.0,
                                        ibi: sinBPDistortion?.getCurrentIBI() ?? 0.0,
                                        timestampMs: frameTimestampMs)
            backfillCompletedSinWaveRecords()
        }

        dispatchOscillometricUiState(state, frameTimestampMs)

        if let r = r {
            lp.calculateSmoothedValueRealTime(r.getIbi(), r.getBpmSd())
            if isRecordingActive && isDetectionValidForRecording() {
                recordIbiAndBeatIfNeeded(result: r, logic: lp, timestampMs: frameTimestampMs)
            }
            if r.getHeartRate() > 0 {
                lastValidBpm = r.getHeartRate()
                lastValidSd = r.getBpmSd()
            }
            IBI = r.getIbi()
            let smI = lp.getLastSmoothedIbi()
            let smB = smI > 0 ? 60000.0 / smI : 0.0
            let value = r.getCorrectedGreenValue()
            DispatchQueue.main.async { [weak self] in
                self?.onValues?(value, r.getIbi(), r.getHeartRate(), r.getBpmSd(), smI, smB)
                self?.onChartValue?(value)
            }
        } else {
            let smI = lp.getLastSmoothedIbi()
            let smB = smI > 0 ? 60000.0 / smI : 0.0
            DispatchQueue.main.async { [weak self] in
                self?.onValues?(g, self?.IBI ?? 0, self?.lastValidBpm ?? 0, self?.lastValidSd ?? 0, smI, smB)
            }
        }
    }

    private func isDetectionValidForRecording() -> Bool {
        if passiveMapPpMode {
            return lastAmplitudeGatePassed && lastExposureGatePassed
        }
        return isDetectionEnabled && currentISO >= 300
    }

    private func recordIbiAndBeatIfNeeded(result: LogicResult, logic: BaseLogic, timestampMs: Int64) {
        let smoothedIbi = logic.getLastSmoothedIbi()
        let smoothedBpm = smoothedIbi > 0 ? 60_000.0 / smoothedIbi : 0.0
        recorder.recordIbi(ibi: result.getIbi(),
                           bpmSD: result.getBpmSd(),
                           smoothedIbi: smoothedIbi,
                           smoothedBpm: smoothedBpm,
                           timestampMs: timestampMs)

        let isNewBeat = lastRecordedIbi < 0 || result.getIbi() != lastRecordedIbi
        guard isNewBeat else { return }
        lastRecordedIbi = result.getIbi()

        let beatIndex = recorder.recTrainingTs.count
        let beatStartMs = beatIndex > 0
            ? recorder.recTrainingTs[beatIndex - 1]
            : timestampMs - 1_500
        let imuRms = imuRecorder.computeAccelRmsOnMedian(
            startNs: closestElapsedNs(forWallTimeMs: beatStartMs),
            endNs: closestElapsedNs(forWallTimeMs: timestampMs))

        let beat = SessionRecorder.M1Block(
            a: bpEstimator?.getLastAmplitude() ?? 0.0,
            hr: bpEstimator?.getLastValidHr() ?? 0.0,
            v2pRelTTP: bpEstimator?.getLastValleyToPeakRelTTP() ?? 0.0,
            p2vRelTTP: bpEstimator?.getLastPeakToValleyRelTTP() ?? 0.0,
            sbp: bpEstimator?.getLastSbp() ?? 0.0,
            dbp: bpEstimator?.getLastDbp() ?? 0.0,
            ibiInput: bpEstimator?.getLastInputIbiMs() ?? 0.0,
            smoothedIbi: bpEstimator?.getLastSmoothedIbiMs() ?? 0.0,
            usedSmoothedIbi: bpEstimator?.getLastUsedSmoothedIbi() ?? 0,
            aUsed: bpEstimator?.getLastUsedAmplitude() ?? 0.0,
            hrUsed: bpEstimator?.getLastUsedHr() ?? 0.0,
            v2pRelTTPUsed: bpEstimator?.getLastUsedValleyToPeakRelTTP() ?? 0.0,
            p2vRelTTPUsed: bpEstimator?.getLastUsedPeakToValleyRelTTP() ?? 0.0,
            sbpRaw: bpEstimator?.getLastRawSbp() ?? 0.0,
            dbpRaw: bpEstimator?.getLastRawDbp() ?? 0.0,
            clampApplied: bpEstimator?.getLastClampApplied() ?? 0,
            featureClampApplied: bpEstimator?.getLastFeatureClampApplied() ?? 0,
            outputValid: bpEstimator?.getLastOutputValid() ?? 0,
            featureClampReason: bpEstimator?.getLastFeatureClampReason() ?? "estimator_missing",
            rejectReason: bpEstimator?.getLastRejectReason() ?? "estimator_missing")

        let distortion = SessionRecorder.M2Block(
            a: sinBPDistortion?.getCurrentRegressionAmplitude() ?? 0.0,
            hr: sinBPDistortion?.getCurrentHR() ?? 0.0,
            v2pRelTTP: sinBPDistortion?.getCurrentValleyToPeakRelTTP() ?? 0.0,
            p2vRelTTP: sinBPDistortion?.getCurrentPeakToValleyRelTTP() ?? 0.0,
            e: sinBPDistortion?.getCurrentDistortion() ?? 0.0,
            stiffness: sinBPDistortion?.getCurrentStiffnessSin() ?? 0.0,
            sbp: sinBPDistortion?.getLastSinSBP() ?? 0.0,
            dbp: sinBPDistortion?.getLastSinDBP() ?? 0.0,
            mean: sinBPDistortion?.getCurrentMean() ?? 0.0,
            phi: sinBPDistortion?.getCurrentPhi() ?? 0.0,
            sinPhi: sinBPDistortion?.getCurrentSinPhi() ?? 0.0,
            cosPhi: sinBPDistortion?.getCurrentCosPhi() ?? 1.0,
            fitA: sinBPDistortion?.getCurrentFitAComponent() ?? 0.0,
            fitB: sinBPDistortion?.getCurrentFitBComponent() ?? 0.0,
            ibiCurrent: sinBPDistortion?.getCurrentIBI() ?? 0.0,
            smoothedIbi: sinBPDistortion?.getCurrentSmoothedIbiMs() ?? 0.0,
            usedSmoothedIbi: sinBPDistortion?.getCurrentUsedSmoothedIbi() ?? 0,
            aUsed: sinBPDistortion?.getCurrentUsedRegressionAmplitude() ?? 0.0,
            hrUsed: sinBPDistortion?.getCurrentHR() ?? 0.0,
            v2pRelTTPUsed: sinBPDistortion?.getCurrentUsedValleyToPeakRelTTP() ?? 0.0,
            p2vRelTTPUsed: sinBPDistortion?.getCurrentUsedPeakToValleyRelTTP() ?? 0.0,
            eUsed: sinBPDistortion?.getCurrentUsedDistortion() ?? 0.0,
            stiffnessUsed: sinBPDistortion?.getCurrentUsedStiffnessSin() ?? 0.0,
            beatSampleCount: sinBPDistortion?.getCurrentBeatWindowSampleCount() ?? 0,
            beatMin: sinBPDistortion?.getCurrentBeatMin() ?? 0.0,
            beatMax: sinBPDistortion?.getCurrentBeatMax() ?? 0.0,
            beatRange: sinBPDistortion?.getCurrentBeatRange() ?? 0.0,
            beatStd: sinBPDistortion?.getCurrentBeatStd() ?? 0.0,
            systoleRatio: sinBPDistortion?.getCurrentSystoleRatio() ?? 0.0,
            diastoleRatio: sinBPDistortion?.getCurrentDiastoleRatio() ?? 0.0,
            sbpRaw: sinBPDistortion?.getCurrentRawSbp() ?? 0.0,
            dbpRaw: sinBPDistortion?.getCurrentRawDbp() ?? 0.0,
            sbpBase: sinBPDistortion?.getCurrentBaseSbp() ?? 0.0,
            dbpBase: sinBPDistortion?.getCurrentBaseDbp() ?? 0.0,
            sbpCorrection: sinBPDistortion?.getCurrentSbpCorrection() ?? 0.0,
            dbpCorrection: sinBPDistortion?.getCurrentDbpCorrection() ?? 0.0,
            sbpAttemptFinal: sinBPDistortion?.getCurrentConstrainedSbp() ?? 0.0,
            dbpAttemptFinal: sinBPDistortion?.getCurrentConstrainedDbp() ?? 0.0,
            constraintApplied: sinBPDistortion?.getCurrentConstraintApplied() ?? 0,
            clampApplied: sinBPDistortion?.getCurrentClampApplied() ?? 0,
            featureClampApplied: sinBPDistortion?.getCurrentFeatureClampApplied() ?? 0,
            outputValid: sinBPDistortion?.getCurrentOutputValid() ?? 0,
            featureClampReason: sinBPDistortion?.getCurrentFeatureClampReason() ?? "estimator_missing",
            rejectReason: sinBPDistortion?.getCurrentRejectReason() ?? "estimator_missing")

        let model = SessionRecorder.M3Block(
            a: sinBPModel?.getCurrentAmplitude() ?? 0.0,
            hr: sinBPModel?.getCurrentHR() ?? 0.0,
            mean: sinBPModel?.getCurrentMean() ?? 0.0,
            phi: sinBPModel?.getCurrentPhase() ?? 0.0,
            sbp: sinBPModel?.getLastSinSBP() ?? 0.0,
            dbp: sinBPModel?.getLastSinDBP() ?? 0.0,
            sinPhi: sinBPModel?.getCurrentSinPhi() ?? 0.0,
            cosPhi: sinBPModel?.getCurrentCosPhi() ?? 1.0,
            fitA: sinBPModel?.getCurrentFitAComponent() ?? 0.0,
            fitB: sinBPModel?.getCurrentFitBComponent() ?? 0.0,
            fitRMSE: sinBPModel?.getCurrentFitRMSE() ?? 0.0,
            ibiCurrent: sinBPModel?.getCurrentIBI() ?? 0.0,
            smoothedIbi: sinBPModel?.getCurrentSmoothedIbiMs() ?? 0.0,
            usedSmoothedIbi: sinBPModel?.getCurrentUsedSmoothedIbi() ?? 0,
            aUsed: sinBPModel?.getCurrentUsedAmplitude() ?? 0.0,
            hrUsed: sinBPModel?.getCurrentHR() ?? 0.0,
            meanUsed: sinBPModel?.getCurrentUsedMean() ?? 0.0,
            sinPhiUsed: sinBPModel?.getCurrentUsedSinPhi() ?? 0.0,
            cosPhiUsed: sinBPModel?.getCurrentUsedCosPhi() ?? 1.0,
            beatSampleCount: sinBPModel?.getCurrentBeatSampleCount() ?? 0,
            beatMin: sinBPModel?.getCurrentBeatMin() ?? 0.0,
            beatMax: sinBPModel?.getCurrentBeatMax() ?? 0.0,
            beatRange: sinBPModel?.getCurrentBeatRange() ?? 0.0,
            beatStd: sinBPModel?.getCurrentBeatStd() ?? 0.0,
            systoleRatio: sinBPModel?.getCurrentSystoleRatio() ?? 0.0,
            diastoleRatio: sinBPModel?.getCurrentDiastoleRatio() ?? 0.0,
            sbpRaw: sinBPModel?.getCurrentRawSbp() ?? 0.0,
            dbpRaw: sinBPModel?.getCurrentRawDbp() ?? 0.0,
            sbpAttemptFinal: sinBPModel?.getCurrentConstrainedSbp() ?? 0.0,
            dbpAttemptFinal: sinBPModel?.getCurrentConstrainedDbp() ?? 0.0,
            constraintApplied: sinBPModel?.getCurrentConstraintApplied() ?? 0,
            clampApplied: sinBPModel?.getCurrentClampApplied() ?? 0,
            featureClampApplied: sinBPModel?.getCurrentFeatureClampApplied() ?? 0,
            outputValid: sinBPModel?.getCurrentOutputValid() ?? 0,
            featureClampReason: sinBPModel?.getCurrentFeatureClampReason() ?? "estimator_missing",
            rejectReason: sinBPModel?.getCurrentRejectReason() ?? "estimator_missing")

        recorder.recordBeat(timestampMs: timestampMs,
                            beatIndex: beatCounter + 1,
                            modeIndex: currentModeIndex,
                            camera: SessionRecorder.CameraMetadataSnapshot(from: latestCameraMetadata),
                            isValidBeat: 1,
                            artifactFlag: 0,
                            m1: beat,
                            m2: distortion,
                            m3: model,
                            imuVibRmsOnMedian: imuRms,
                            vibDuty: 0.0,
                            currentPhase: latestOscillometricState?.phase ?? currentPhase)
        let recorderBeatIndex = recorder.recTrainingTs.count - 1
        if recorderBeatIndex >= 0 {
            recorder.backfillBeatVibDuty(at: recorderBeatIndex,
                                         value: recorder.computeVibDutyForBeat(recorderBeatIndex))
        }
        beatCounter += 1
    }

    private func closestElapsedNs(forWallTimeMs wallTimeMs: Int64) -> Int64 {
        let count = min(recorder.recValTs.count, recorder.recElapsedNs.count)
        guard count > 0 else { return 0 }
        var bestIndex = 0
        var bestDifference = Int64.max
        for index in 0..<count {
            let difference = abs(recorder.recValTs[index] - wallTimeMs)
            if difference < bestDifference {
                bestDifference = difference
                bestIndex = index
            }
        }
        return recorder.recElapsedNs[bestIndex]
    }

    private func backfillCompletedSinWaveRecords() {
        guard let distortion = sinBPDistortion, distortion.hasIdealCurve() else { return }
        let startTime = distortion.getIdealCurveStartTime()
        let endTime = distortion.getIdealCurveEndTime()
        guard startTime > 0, endTime > startTime, endTime != lastRecordedSinCurveEndTime else { return }

        let size = min(min(recorder.recValTs.count, recorder.recValue.count), recorder.recSinWave.count)
        var minGreen = Double.greatestFiniteMagnitude
        var maxGreen = -Double.greatestFiniteMagnitude
        var minIdeal = Double.greatestFiniteMagnitude
        var maxIdeal = -Double.greatestFiniteMagnitude
        var validCount = 0

        for index in 0..<size {
            let timestamp = recorder.recValTs[index]
            guard timestamp >= startTime, timestamp <= endTime else { continue }
            guard let ideal = idealValue(distortion: distortion, timestamp: timestamp,
                                         startTime: startTime, endTime: endTime) else { continue }
            minGreen = min(minGreen, recorder.recValue[index])
            maxGreen = max(maxGreen, recorder.recValue[index])
            minIdeal = min(minIdeal, ideal)
            maxIdeal = max(maxIdeal, ideal)
            validCount += 1
        }

        guard validCount > 0 else {
            lastRecordedSinCurveEndTime = endTime
            return
        }
        let canScale = maxGreen > minGreen && maxIdeal > minIdeal
        let amplitude = distortion.getCurrentAmplitude()
        let mean = distortion.getCurrentMean()
        let ibi = distortion.getCurrentIBI()
        for index in 0..<size {
            let timestamp = recorder.recValTs[index]
            guard timestamp >= startTime, timestamp <= endTime else { continue }
            guard let ideal = idealValue(distortion: distortion, timestamp: timestamp,
                                         startTime: startTime, endTime: endTime) else { continue }
            let aligned = canScale
                ? minGreen + (ideal - minIdeal) * (maxGreen - minGreen) / (maxIdeal - minIdeal)
                : ideal
            recorder.backfillSinWave(at: index, value: aligned,
                                     amplitude: amplitude, mean: mean, ibi: ibi,
                                     timestampMs: timestamp)
        }
        lastRecordedSinCurveEndTime = endTime
    }

    private func idealValue(distortion: SinBPDistortion, timestamp: Int64,
                            startTime: Int64, endTime: Int64) -> Double? {
        let duration = endTime - startTime
        guard duration > 0 else { return nil }
        let relative = Double(timestamp - startTime) / Double(duration) + sinPhaseOffset
        let wrapped = relative - floor(relative)
        let value = distortion.getIdealCurveValueByRelativePosition(wrapped)
        return value.isFinite ? value : nil
    }

    /// Builds plane descriptors from a biplanar 420 buffer and extracts the ROI means.
    private static func roiYuvMeans(from pixelBuffer: CVPixelBuffer) -> YuvMeans? {
        guard CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
                || CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange else {
            return nil
        }
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)

        guard let yRaw = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0),
              let cRaw = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 1) else {
            return nil
        }
        let yRow = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
        let yH = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
        let cRow = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 1)
        let cH = CVPixelBufferGetHeightOfPlane(pixelBuffer, 1)

        let yBase = yRaw.assumingMemoryBound(to: UInt8.self)
        let cBase = cRaw.assumingMemoryBound(to: UInt8.self)

        let yPlane = PlaneDescriptor(base: UnsafePointer(yBase), limit: yRow * yH, rowStride: yRow, pixelStride: 1)
        // Interleaved CbCr: Cb at even bytes, Cr at odd bytes (pixelStride 2).
        let uPlane = PlaneDescriptor(base: UnsafePointer(cBase), limit: cRow * cH, rowStride: cRow, pixelStride: 2)
        let vPlane = PlaneDescriptor(base: UnsafePointer(cBase + 1), limit: cRow * cH - 1, rowStride: cRow, pixelStride: 2)

        return YuvGreenExtractor.extract(width: width, height: height, yPlane: yPlane, uPlane: uPlane, vPlane: vPlane)
    }
}
