import Foundation

/// Holds every `rec*` buffer the Android `GreenValueAnalyzer` accumulates during
/// a session. Field names mirror the Java one-for-one so the CSV mapping stays
/// auditable against `GreenValueAnalyzer.java`.
///
/// Two append paths, matching the Java:
///   - `recordWaveFrame(...)` — once per camera frame
///   - `recordBeat(...)`      — once per detected beat (the "new beat" block)
public final class SessionRecorder {

    // MARK: - Session configuration

    public var sessionId: String = ""
    public var subjectId: String = ""
    public var sessionNumber: Int = 0
    public var mode: Int = -1
    public var appVersion: String = ""
    public var coefficientVersion: String = ""
    /// Wall-clock milliseconds at recording start; 0 means "not started".
    public var recordingStartTime: Int64 = 0

    public static let DEFAULT_FPS = 30
    public static let PHASE_PLACEMENT = 0
    public static let PHASE_REST = 1
    public static let PHASE_COLD = 2
    public static let PHASE_RECOVERY = 3
    public static let VIB_STATE_OFF = 0
    public static let VIB_STATE_ON = 1
    public static let VIB_STATE_GUARD = 2

    // MARK: - Per-frame buffers

    public private(set) var recValue: [Double] = []
    public private(set) var recGreenRaw: [Double] = []
    public private(set) var recValTs: [Int64] = []
    public private(set) var recYMean: [Double] = []
    public private(set) var recUMean: [Double] = []
    public private(set) var recVMean: [Double] = []
    public private(set) var recRMean: [Double] = []
    public private(set) var recGMean: [Double] = []
    public private(set) var recBMean: [Double] = []
    public private(set) var recContactArea: [Double] = []
    public private(set) var recTouchPressure: [Double] = []
    public private(set) var recTouchCx: [Double] = []
    public private(set) var recTouchCy: [Double] = []
    public private(set) var recTouchMajor: [Double] = []
    public private(set) var recTouchMinor: [Double] = []
    public private(set) var recTouchValid: [Int] = []
    public private(set) var recPhase: [Int] = []
    public private(set) var recPressTarget: [Double] = []
    public private(set) var recElapsedNs: [Int64] = []
    public private(set) var recCallbackElapsedNs: [Int64] = []
    public private(set) var recVibState: [Int] = []
    public private(set) var recBurstId: [Int] = []

    // Sin-wave frame buffers
    public private(set) var recSinWave: [Double] = []
    public private(set) var recSinAmplitude: [Double] = []
    public private(set) var recSinMean: [Double] = []
    public private(set) var recSinIBI: [Double] = []
    public private(set) var recSinTs: [Int64] = []

    // IBI buffers (one entry per IBI update)
    public private(set) var recIbi: [Double] = []
    public private(set) var recSd: [Double] = []
    public private(set) var recSmIbi: [Double] = []
    public private(set) var recSmBpm: [Double] = []
    public private(set) var recIbiTs: [Int64] = []

    // MARK: - Per-beat buffers

    public private(set) var recTrainingTs: [Int64] = []
    public private(set) var recBeatIndex: [Int] = []
    public private(set) var recModeIndex: [Int] = []

    // Camera metadata snapshot per beat
    public private(set) var recIso: [Int] = []
    public private(set) var recExposureTime: [Int64] = []
    public private(set) var recWhiteBalanceMode: [Int] = []
    public private(set) var recFocusDistance: [Double] = []
    public private(set) var recFNumber: [Double] = []
    public private(set) var recAperture: [Double] = []
    public private(set) var recSensorSensitivity: [Double] = []
    public private(set) var recColorTemperature: [Double] = []
    public private(set) var recFps: [Int] = []

    public private(set) var recIsValidBeat: [Int] = []
    public private(set) var recArtifactFlag: [Int] = []

    // Method1 (RealtimeBP / RTBP)
    public private(set) var recM1_A: [Double] = []
    public private(set) var recM1_HR: [Double] = []
    public private(set) var recM1_V2P_relTTP: [Double] = []
    public private(set) var recM1_P2V_relTTP: [Double] = []
    public private(set) var recM1_SBP: [Double] = []
    public private(set) var recM1_DBP: [Double] = []
    public private(set) var recM1_IbiInput: [Double] = []
    public private(set) var recM1_SmoothedIbi: [Double] = []
    public private(set) var recM1_UsedSmoothedIbi: [Int] = []
    public private(set) var recM1_A_Used: [Double] = []
    public private(set) var recM1_HR_Used: [Double] = []
    public private(set) var recM1_V2P_relTTP_Used: [Double] = []
    public private(set) var recM1_P2V_relTTP_Used: [Double] = []
    public private(set) var recM1_SBP_Raw: [Double] = []
    public private(set) var recM1_DBP_Raw: [Double] = []
    public private(set) var recM1_ClampApplied: [Int] = []
    public private(set) var recM1_FeatureClampApplied: [Int] = []
    public private(set) var recM1_OutputValid: [Int] = []
    public private(set) var recM1_FeatureClampReason: [String] = []
    public private(set) var recM1_RejectReason: [String] = []

    // Method2 (SinBP_D)
    public private(set) var recM2_A: [Double] = []
    public private(set) var recM2_HR: [Double] = []
    public private(set) var recM2_V2P_relTTP: [Double] = []
    public private(set) var recM2_P2V_relTTP: [Double] = []
    public private(set) var recM2_E: [Double] = []
    public private(set) var recM2_Stiffness: [Double] = []
    public private(set) var recM2_SBP: [Double] = []
    public private(set) var recM2_DBP: [Double] = []
    public private(set) var recM2_Mean: [Double] = []
    public private(set) var recM2_Phi: [Double] = []
    public private(set) var recM2_SinPhi: [Double] = []
    public private(set) var recM2_CosPhi: [Double] = []
    public private(set) var recM2_FitA: [Double] = []
    public private(set) var recM2_FitB: [Double] = []
    public private(set) var recM2_IbiCurrent: [Double] = []
    public private(set) var recM2_SmoothedIbi: [Double] = []
    public private(set) var recM2_UsedSmoothedIbi: [Int] = []
    public private(set) var recM2_A_Used: [Double] = []
    public private(set) var recM2_HR_Used: [Double] = []
    public private(set) var recM2_V2P_relTTP_Used: [Double] = []
    public private(set) var recM2_P2V_relTTP_Used: [Double] = []
    public private(set) var recM2_E_Used: [Double] = []
    public private(set) var recM2_Stiffness_Used: [Double] = []
    public private(set) var recM2_BeatSampleCount: [Int] = []
    public private(set) var recM2_BeatMin: [Double] = []
    public private(set) var recM2_BeatMax: [Double] = []
    public private(set) var recM2_BeatRange: [Double] = []
    public private(set) var recM2_BeatStd: [Double] = []
    public private(set) var recM2_SystoleRatio: [Double] = []
    public private(set) var recM2_DiastoleRatio: [Double] = []
    public private(set) var recM2_SBP_Raw: [Double] = []
    public private(set) var recM2_DBP_Raw: [Double] = []
    public private(set) var recM2_SBP_Base: [Double] = []
    public private(set) var recM2_DBP_Base: [Double] = []
    public private(set) var recM2_SBP_Correction: [Double] = []
    public private(set) var recM2_DBP_Correction: [Double] = []
    public private(set) var recM2_SBP_AttemptFinal: [Double] = []
    public private(set) var recM2_DBP_AttemptFinal: [Double] = []
    public private(set) var recM2_ConstraintApplied: [Int] = []
    public private(set) var recM2_ClampApplied: [Int] = []
    public private(set) var recM2_FeatureClampApplied: [Int] = []
    public private(set) var recM2_OutputValid: [Int] = []
    public private(set) var recM2_FeatureClampReason: [String] = []
    public private(set) var recM2_RejectReason: [String] = []

    // Method3 (SinBP_M)
    public private(set) var recM3_A: [Double] = []
    public private(set) var recM3_HR: [Double] = []
    public private(set) var recM3_Mean: [Double] = []
    public private(set) var recM3_Phi: [Double] = []
    public private(set) var recM3_SBP: [Double] = []
    public private(set) var recM3_DBP: [Double] = []
    public private(set) var recM3_SinPhi: [Double] = []
    public private(set) var recM3_CosPhi: [Double] = []
    public private(set) var recM3_FitA: [Double] = []
    public private(set) var recM3_FitB: [Double] = []
    public private(set) var recM3_FitRMSE: [Double] = []
    public private(set) var recM3_IbiCurrent: [Double] = []
    public private(set) var recM3_SmoothedIbi: [Double] = []
    public private(set) var recM3_UsedSmoothedIbi: [Int] = []
    public private(set) var recM3_A_Used: [Double] = []
    public private(set) var recM3_HR_Used: [Double] = []
    public private(set) var recM3_Mean_Used: [Double] = []
    public private(set) var recM3_SinPhi_Used: [Double] = []
    public private(set) var recM3_CosPhi_Used: [Double] = []
    public private(set) var recM3_BeatSampleCount: [Int] = []
    public private(set) var recM3_BeatMin: [Double] = []
    public private(set) var recM3_BeatMax: [Double] = []
    public private(set) var recM3_BeatRange: [Double] = []
    public private(set) var recM3_BeatStd: [Double] = []
    public private(set) var recM3_SystoleRatio: [Double] = []
    public private(set) var recM3_DiastoleRatio: [Double] = []
    public private(set) var recM3_SBP_Raw: [Double] = []
    public private(set) var recM3_DBP_Raw: [Double] = []
    public private(set) var recM3_SBP_AttemptFinal: [Double] = []
    public private(set) var recM3_DBP_AttemptFinal: [Double] = []
    public private(set) var recM3_ConstraintApplied: [Int] = []
    public private(set) var recM3_ClampApplied: [Int] = []
    public private(set) var recM3_FeatureClampApplied: [Int] = []
    public private(set) var recM3_OutputValid: [Int] = []
    public private(set) var recM3_FeatureClampReason: [String] = []
    public private(set) var recM3_RejectReason: [String] = []

    // Per-beat context medians
    public private(set) var recBeatMedianContactArea: [Double] = []
    public private(set) var recBeatMedianTouchPressure: [Double] = []
    public private(set) var recBeatMedianYMean: [Double] = []
    public private(set) var recBeatMedianUMean: [Double] = []
    public private(set) var recBeatMedianVMean: [Double] = []
    public private(set) var recBeatPhase: [Int] = []
    /// `imu_vib_rms_on_median` — the IMU recorder supplies this per beat.
    public private(set) var recBeatImuVibRmsOnMedian: [Double] = []
    /// `vib_duty_in_beat`.
    public private(set) var recBeatVibDuty: [Double] = []

    /// Frame index where the current beat window starts (Java `lastBeatFrameIndex`).
    private var lastBeatFrameIndex = 0

    public init() {}

    // MARK: - Input payloads

    public struct YuvMeans {
        public var yMean: Double
        public var uMean: Double
        public var vMean: Double
        public var rMean: Double
        public var gMean: Double
        public var bMean: Double

        public init(yMean: Double = 0, uMean: Double = 0, vMean: Double = 0,
                    rMean: Double = 0, gMean: Double = 0, bMean: Double = 0) {
            self.yMean = yMean; self.uMean = uMean; self.vMean = vMean
            self.rMean = rMean; self.gMean = gMean; self.bMean = bMean
        }
    }

    public struct TouchFrameSnapshot {
        public var contactArea: Double
        public var pressure: Double
        public var cx: Double
        public var cy: Double
        public var major: Double
        public var minor: Double
        public var valid: Bool

        public init(contactArea: Double = 0, pressure: Double = 0, cx: Double = 0, cy: Double = 0,
                    major: Double = 0, minor: Double = 0, valid: Bool = false) {
            self.contactArea = contactArea; self.pressure = pressure
            self.cx = cx; self.cy = cy; self.major = major; self.minor = minor; self.valid = valid
        }
    }

    /// Per-beat camera metadata, named after the Android CaptureResult keys the
    /// Training CSV columns come from. On iOS several of these have no direct
    /// AVFoundation equivalent — see `CameraMetadataSnapshot.init(from:)`.
    public struct CameraMetadataSnapshot {
        public var iso: Int = -1
        public var exposureTimeNs: Int64 = -1
        public var whiteBalanceMode: Int = -1
        public var focusDistance: Double = -1
        public var fNumber: Double = -1
        public var aperture: Double = -1
        public var sensorSensitivity: Double = -1
        public var colorTemperature: Double = -1
        public var fps: Int = SessionRecorder.DEFAULT_FPS

        public init() {}

        public init(iso: Int, exposureTimeNs: Int64, whiteBalanceMode: Int, focusDistance: Double,
                    fNumber: Double, aperture: Double, sensorSensitivity: Double,
                    colorTemperature: Double, fps: Int) {
            self.iso = iso
            self.exposureTimeNs = exposureTimeNs
            self.whiteBalanceMode = whiteBalanceMode
            self.focusDistance = focusDistance
            self.fNumber = fNumber
            self.aperture = aperture
            self.sensorSensitivity = sensorSensitivity
            self.colorTemperature = colorTemperature
            self.fps = fps
        }

        /// Best-effort bridge from the AVFoundation-backed `CameraMetadata`.
        ///
        /// Parity gaps (documented, values are placeholders, not measurements):
        ///   - `whiteBalanceMode`: Camera2's AWB *mode enum* has no AVFoundation
        ///     analogue; -1 is emitted.
        ///   - `focusDistance`: Android reports dioptres; iOS exposes only a
        ///     unitless `lensPosition` (0..1). Passed through as-is.
        ///   - `colorTemperature`: not exposed by `CameraMetadata`; -1 emitted.
        ///   - `fNumber` and `aperture` both take the single AVFoundation
        ///     aperture value, as Android also reported the same lens f-number
        ///     in both columns.
        public init(from metadata: CameraMetadata) {
            self.iso = metadata.iso.isFinite ? Int(metadata.iso) : -1
            self.exposureTimeNs = metadata.exposureTimeNs
            self.whiteBalanceMode = -1
            self.focusDistance = metadata.lensPosition.isFinite ? Double(metadata.lensPosition) : -1
            self.fNumber = metadata.aperture.isFinite ? Double(metadata.aperture) : -1
            self.aperture = metadata.aperture.isFinite ? Double(metadata.aperture) : -1
            self.sensorSensitivity = metadata.iso.isFinite ? Double(metadata.iso) : -1
            self.colorTemperature = -1
            self.fps = metadata.fps > 0 ? Int(metadata.fps.rounded()) : SessionRecorder.DEFAULT_FPS
        }
    }

    /// Per-beat feature block for RTBP.
    public struct M1Block {
        public var a = 0.0, hr = 0.0, v2pRelTTP = 0.0, p2vRelTTP = 0.0
        public var sbp = 0.0, dbp = 0.0
        public var ibiInput = 0.0, smoothedIbi = 0.0
        public var usedSmoothedIbi = 0
        public var aUsed = 0.0, hrUsed = 0.0, v2pRelTTPUsed = 0.0, p2vRelTTPUsed = 0.0
        public var sbpRaw = 0.0, dbpRaw = 0.0
        public var clampApplied = 0, featureClampApplied = 0, outputValid = 0
        public var featureClampReason = "missing"
        public var rejectReason = "missing"
    }

    /// Per-beat feature block for SinBP_D.
    public struct M2Block {
        public var a = 0.0, hr = 0.0, v2pRelTTP = 0.0, p2vRelTTP = 0.0, e = 0.0, stiffness = 0.0
        public var sbp = 0.0, dbp = 0.0
        public var mean = 0.0, phi = 0.0, sinPhi = 0.0, cosPhi = 1.0, fitA = 0.0, fitB = 0.0
        public var ibiCurrent = 0.0, smoothedIbi = 0.0
        public var usedSmoothedIbi = 0
        public var aUsed = 0.0, hrUsed = 0.0, v2pRelTTPUsed = 0.0, p2vRelTTPUsed = 0.0
        public var eUsed = 0.0, stiffnessUsed = 0.0
        public var beatSampleCount = 0
        public var beatMin = 0.0, beatMax = 0.0, beatRange = 0.0, beatStd = 0.0
        public var systoleRatio = 0.0, diastoleRatio = 0.0
        public var sbpRaw = 0.0, dbpRaw = 0.0
        public var sbpBase = 0.0, dbpBase = 0.0
        public var sbpCorrection = 0.0, dbpCorrection = 0.0
        public var sbpAttemptFinal = 0.0, dbpAttemptFinal = 0.0
        public var constraintApplied = 0, clampApplied = 0, featureClampApplied = 0, outputValid = 0
        public var featureClampReason = "missing"
        public var rejectReason = "missing"
    }

    /// Per-beat feature block for SinBP_M.
    public struct M3Block {
        public var a = 0.0, hr = 0.0, mean = 0.0, phi = 0.0
        public var sbp = 0.0, dbp = 0.0
        public var sinPhi = 0.0, cosPhi = 1.0
        public var fitA = 0.0, fitB = 0.0, fitRMSE = 0.0
        public var ibiCurrent = 0.0, smoothedIbi = 0.0
        public var usedSmoothedIbi = 0
        public var aUsed = 0.0, hrUsed = 0.0, meanUsed = 0.0, sinPhiUsed = 0.0, cosPhiUsed = 1.0
        public var beatSampleCount = 0
        public var beatMin = 0.0, beatMax = 0.0, beatRange = 0.0, beatStd = 0.0
        public var systoleRatio = 0.0, diastoleRatio = 0.0
        public var sbpRaw = 0.0, dbpRaw = 0.0
        public var sbpAttemptFinal = 0.0, dbpAttemptFinal = 0.0
        public var constraintApplied = 0, clampApplied = 0, featureClampApplied = 0, outputValid = 0
        public var featureClampReason = "missing"
        public var rejectReason = "missing"
    }

    // MARK: - Append APIs

    /// Equivalent of `GreenValueAnalyzer.recordWaveFrame`.
    /// Sin-wave columns are appended separately by `recordSinWaveFrame` because
    /// the Java backfills them once the beat window closes.
    public func recordWaveFrame(
        frameTimestampMs: Int64,
        greenValue: Double,
        rawGreen: Double,
        sinWave: Double,
        yuvMeans: YuvMeans,
        touch: TouchFrameSnapshot,
        phase: Int,
        pressTarget: Double,
        elapsedNs: Int64,
        callbackElapsedNs: Int64,
        vibState: Int,
        burstId: Int
    ) {
        recValue.append(greenValue)
        // WHY: the pulse-phase analysis needs the reconstructed raw G_mean clock,
        // not the Logic-normalised/smoothed value.
        recGreenRaw.append(rawGreen)
        recValTs.append(frameTimestampMs)
        recYMean.append(yuvMeans.yMean)
        recUMean.append(yuvMeans.uMean)
        recVMean.append(yuvMeans.vMean)
        recRMean.append(yuvMeans.rMean)
        recGMean.append(yuvMeans.gMean)
        recBMean.append(yuvMeans.bMean)
        recContactArea.append(touch.contactArea)
        recTouchPressure.append(touch.pressure)
        recTouchCx.append(touch.cx)
        recTouchCy.append(touch.cy)
        recTouchMajor.append(touch.major)
        recTouchMinor.append(touch.minor)
        recTouchValid.append(touch.valid ? 1 : 0)
        recPhase.append(phase)
        recPressTarget.append(pressTarget)
        recElapsedNs.append(elapsedNs)
        recCallbackElapsedNs.append(callbackElapsedNs)
        recVibState.append(vibState)
        recBurstId.append(burstId)
        recSinWave.append(sinWave)
    }

    /// Appends the auxiliary sin-wave series (amplitude / mean / IBI / timestamp).
    public func recordSinWaveFrame(amplitude: Double, mean: Double, ibi: Double, timestampMs: Int64) {
        recSinAmplitude.append(amplitude)
        recSinMean.append(mean)
        recSinIBI.append(ibi)
        recSinTs.append(timestampMs)
    }

    /// Overwrites a previously appended placeholder sin-wave sample, mirroring
    /// the Java backfill once the beat window is known.
    public func backfillSinWave(at index: Int, value: Double,
                                amplitude: Double? = nil,
                                mean: Double? = nil,
                                ibi: Double? = nil,
                                timestampMs: Int64? = nil) {
        guard index >= 0, index < recSinWave.count else { return }
        recSinWave[index] = value
        if let amplitude, index < recSinAmplitude.count { recSinAmplitude[index] = amplitude }
        if let mean, index < recSinMean.count { recSinMean[index] = mean }
        if let ibi, index < recSinIBI.count { recSinIBI[index] = ibi }
        if let timestampMs, index < recSinTs.count { recSinTs[index] = timestampMs }
    }

    /// One entry per IBI update (drives `_IBI_data.csv` and `_元データ.csv`).
    public func recordIbi(ibi: Double, bpmSD: Double, smoothedIbi: Double, smoothedBpm: Double, timestampMs: Int64) {
        recIbi.append(ibi)
        recSd.append(bpmSD)
        recSmIbi.append(smoothedIbi)
        recSmBpm.append(smoothedBpm)
        recIbiTs.append(timestampMs)
    }

    /// Equivalent of the Java "new beat" block: appends the full per-beat row.
    /// `imuVibRmsOnMedian` and `vibDuty` are computed by the caller from the IMU
    /// recorder and the frame-level vib state, as the Java does at save time.
    public func recordBeat(
        timestampMs: Int64,
        beatIndex: Int,
        modeIndex: Int,
        camera: CameraMetadataSnapshot,
        isValidBeat: Int,
        artifactFlag: Int,
        m1: M1Block,
        m2: M2Block,
        m3: M3Block,
        imuVibRmsOnMedian: Double,
        vibDuty: Double,
        currentPhase: Int
    ) {
        recTrainingTs.append(timestampMs)
        recBeatIndex.append(beatIndex)
        recModeIndex.append(modeIndex)

        recIso.append(camera.iso)
        recExposureTime.append(camera.exposureTimeNs)
        recWhiteBalanceMode.append(camera.whiteBalanceMode)
        recFocusDistance.append(camera.focusDistance)
        recFNumber.append(camera.fNumber)
        recAperture.append(camera.aperture)
        recSensorSensitivity.append(camera.sensorSensitivity)
        recColorTemperature.append(camera.colorTemperature)
        recFps.append(camera.fps)

        recIsValidBeat.append(isValidBeat)
        recArtifactFlag.append(artifactFlag)

        appendM1(m1)
        appendM2(m2)
        appendM3(m3)

        appendBeatContextMetrics(currentPhase: currentPhase)
        recBeatImuVibRmsOnMedian.append(imuVibRmsOnMedian)
        recBeatVibDuty.append(vibDuty)
    }

    private func appendM1(_ m: M1Block) {
        recM1_A.append(m.a)
        recM1_HR.append(m.hr)
        recM1_V2P_relTTP.append(m.v2pRelTTP)
        recM1_P2V_relTTP.append(m.p2vRelTTP)
        recM1_SBP.append(m.sbp)
        recM1_DBP.append(m.dbp)
        recM1_IbiInput.append(m.ibiInput)
        recM1_SmoothedIbi.append(m.smoothedIbi)
        recM1_UsedSmoothedIbi.append(m.usedSmoothedIbi)
        recM1_A_Used.append(m.aUsed)
        recM1_HR_Used.append(m.hrUsed)
        recM1_V2P_relTTP_Used.append(m.v2pRelTTPUsed)
        recM1_P2V_relTTP_Used.append(m.p2vRelTTPUsed)
        recM1_SBP_Raw.append(m.sbpRaw)
        recM1_DBP_Raw.append(m.dbpRaw)
        recM1_ClampApplied.append(m.clampApplied)
        recM1_FeatureClampApplied.append(m.featureClampApplied)
        recM1_OutputValid.append(m.outputValid)
        recM1_FeatureClampReason.append(m.featureClampReason)
        recM1_RejectReason.append(m.rejectReason)
    }

    private func appendM2(_ m: M2Block) {
        recM2_A.append(m.a)
        recM2_HR.append(m.hr)
        recM2_V2P_relTTP.append(m.v2pRelTTP)
        recM2_P2V_relTTP.append(m.p2vRelTTP)
        recM2_E.append(m.e)
        recM2_Stiffness.append(m.stiffness)
        recM2_SBP.append(m.sbp)
        recM2_DBP.append(m.dbp)
        recM2_Mean.append(m.mean)
        recM2_Phi.append(m.phi)
        recM2_SinPhi.append(m.sinPhi)
        recM2_CosPhi.append(m.cosPhi)
        recM2_FitA.append(m.fitA)
        recM2_FitB.append(m.fitB)
        recM2_IbiCurrent.append(m.ibiCurrent)
        recM2_SmoothedIbi.append(m.smoothedIbi)
        recM2_UsedSmoothedIbi.append(m.usedSmoothedIbi)
        recM2_A_Used.append(m.aUsed)
        recM2_HR_Used.append(m.hrUsed)
        recM2_V2P_relTTP_Used.append(m.v2pRelTTPUsed)
        recM2_P2V_relTTP_Used.append(m.p2vRelTTPUsed)
        recM2_E_Used.append(m.eUsed)
        recM2_Stiffness_Used.append(m.stiffnessUsed)
        recM2_BeatSampleCount.append(m.beatSampleCount)
        recM2_BeatMin.append(m.beatMin)
        recM2_BeatMax.append(m.beatMax)
        recM2_BeatRange.append(m.beatRange)
        recM2_BeatStd.append(m.beatStd)
        recM2_SystoleRatio.append(m.systoleRatio)
        recM2_DiastoleRatio.append(m.diastoleRatio)
        recM2_SBP_Raw.append(m.sbpRaw)
        recM2_DBP_Raw.append(m.dbpRaw)
        recM2_SBP_Base.append(m.sbpBase)
        recM2_DBP_Base.append(m.dbpBase)
        recM2_SBP_Correction.append(m.sbpCorrection)
        recM2_DBP_Correction.append(m.dbpCorrection)
        recM2_SBP_AttemptFinal.append(m.sbpAttemptFinal)
        recM2_DBP_AttemptFinal.append(m.dbpAttemptFinal)
        recM2_ConstraintApplied.append(m.constraintApplied)
        recM2_ClampApplied.append(m.clampApplied)
        recM2_FeatureClampApplied.append(m.featureClampApplied)
        recM2_OutputValid.append(m.outputValid)
        recM2_FeatureClampReason.append(m.featureClampReason)
        recM2_RejectReason.append(m.rejectReason)
    }

    private func appendM3(_ m: M3Block) {
        recM3_A.append(m.a)
        recM3_HR.append(m.hr)
        recM3_Mean.append(m.mean)
        recM3_Phi.append(m.phi)
        recM3_SBP.append(m.sbp)
        recM3_DBP.append(m.dbp)
        recM3_SinPhi.append(m.sinPhi)
        recM3_CosPhi.append(m.cosPhi)
        recM3_FitA.append(m.fitA)
        recM3_FitB.append(m.fitB)
        recM3_FitRMSE.append(m.fitRMSE)
        recM3_IbiCurrent.append(m.ibiCurrent)
        recM3_SmoothedIbi.append(m.smoothedIbi)
        recM3_UsedSmoothedIbi.append(m.usedSmoothedIbi)
        recM3_A_Used.append(m.aUsed)
        recM3_HR_Used.append(m.hrUsed)
        recM3_Mean_Used.append(m.meanUsed)
        recM3_SinPhi_Used.append(m.sinPhiUsed)
        recM3_CosPhi_Used.append(m.cosPhiUsed)
        recM3_BeatSampleCount.append(m.beatSampleCount)
        recM3_BeatMin.append(m.beatMin)
        recM3_BeatMax.append(m.beatMax)
        recM3_BeatRange.append(m.beatRange)
        recM3_BeatStd.append(m.beatStd)
        recM3_SystoleRatio.append(m.systoleRatio)
        recM3_DiastoleRatio.append(m.diastoleRatio)
        recM3_SBP_Raw.append(m.sbpRaw)
        recM3_DBP_Raw.append(m.dbpRaw)
        recM3_SBP_AttemptFinal.append(m.sbpAttemptFinal)
        recM3_DBP_AttemptFinal.append(m.dbpAttemptFinal)
        recM3_ConstraintApplied.append(m.constraintApplied)
        recM3_ClampApplied.append(m.clampApplied)
        recM3_FeatureClampApplied.append(m.featureClampApplied)
        recM3_OutputValid.append(m.outputValid)
        recM3_FeatureClampReason.append(m.featureClampReason)
        recM3_RejectReason.append(m.rejectReason)
    }

    /// Port of `appendBeatContextMetrics`: medians over the frames belonging to
    /// the beat that just closed.
    private func appendBeatContextMetrics(currentPhase: Int) {
        let rangeEnd = recValue.count
        recBeatMedianContactArea.append(Self.median(recContactArea, lastBeatFrameIndex, rangeEnd))
        recBeatMedianTouchPressure.append(Self.median(recTouchPressure, lastBeatFrameIndex, rangeEnd))
        recBeatMedianYMean.append(Self.median(recYMean, lastBeatFrameIndex, rangeEnd))
        recBeatMedianUMean.append(Self.median(recUMean, lastBeatFrameIndex, rangeEnd))
        recBeatMedianVMean.append(Self.median(recVMean, lastBeatFrameIndex, rangeEnd))
        recBeatPhase.append(latestPhase(rangeEnd, currentPhase))
        lastBeatFrameIndex = rangeEnd
    }

    /// Port of `computeMedian(List, start, end)`.
    private static func median(_ values: [Double], _ startInclusive: Int, _ endExclusive: Int) -> Double {
        if values.isEmpty || startInclusive >= endExclusive { return 0.0 }
        let safeStart = max(0, startInclusive)
        let safeEnd = min(values.count, endExclusive)
        if safeStart >= safeEnd { return 0.0 }
        var window: [Double] = []
        window.reserveCapacity(safeEnd - safeStart)
        for i in safeStart..<safeEnd where values[i].isFinite {
            window.append(values[i])
        }
        if window.isEmpty { return 0.0 }
        window.sort()
        let middle = window.count / 2
        if window.count % 2 == 1 { return window[middle] }
        return (window[middle - 1] + window[middle]) / 2.0
    }

    /// Port of `computeLatestPhase`.
    private func latestPhase(_ endExclusive: Int, _ currentPhase: Int) -> Int {
        if recPhase.isEmpty { return currentPhase }
        let safeEnd = min(recPhase.count, endExclusive)
        if safeEnd <= 0 { return currentPhase }
        return recPhase[max(0, safeEnd - 1)]
    }

    // MARK: - Derived per-beat helpers (ported from GreenValueAnalyzer)

    /// Port of `computeVibDutyForBeat`: fraction of frames in the beat window
    /// whose vib state was ON.
    public func computeVibDutyForBeat(_ beatIndex: Int) -> Double {
        guard beatIndex >= 0, beatIndex < recTrainingTs.count,
              !recValTs.isEmpty, !recVibState.isEmpty else { return 0.0 }
        let beatEndMs = recTrainingTs[beatIndex]
        let beatStartMs = beatIndex > 0 ? recTrainingTs[beatIndex - 1] : Int64.min
        var total = 0
        var on = 0
        let maxSize = min(recValTs.count, recVibState.count)
        for i in 0..<maxSize {
            let tMs = recValTs[i]
            if tMs > beatStartMs && tMs <= beatEndMs {
                total += 1
                if recVibState[i] == Self.VIB_STATE_ON { on += 1 }
            }
        }
        return total > 0 ? Double(on) / Double(total) : 0.0
    }

    /// Fills the duty value after `recordBeat` has appended the new beat row.
    /// The Java exporter computes this at save time; keeping the backfill explicit
    /// preserves the same ordering without exposing mutable arrays to callers.
    public func backfillBeatVibDuty(at beatIndex: Int, value: Double) {
        guard beatIndex >= 0, beatIndex < recBeatVibDuty.count else { return }
        recBeatVibDuty[beatIndex] = value
    }

    // MARK: - Lifecycle

    public func clear() {
        recValue.removeAll(); recGreenRaw.removeAll(); recValTs.removeAll()
        recYMean.removeAll(); recUMean.removeAll(); recVMean.removeAll()
        recRMean.removeAll(); recGMean.removeAll(); recBMean.removeAll()
        recContactArea.removeAll(); recTouchPressure.removeAll()
        recTouchCx.removeAll(); recTouchCy.removeAll()
        recTouchMajor.removeAll(); recTouchMinor.removeAll(); recTouchValid.removeAll()
        recPhase.removeAll(); recPressTarget.removeAll()
        recElapsedNs.removeAll(); recCallbackElapsedNs.removeAll()
        recVibState.removeAll(); recBurstId.removeAll()

        recSinWave.removeAll(); recSinAmplitude.removeAll()
        recSinMean.removeAll(); recSinIBI.removeAll(); recSinTs.removeAll()

        recIbi.removeAll(); recSd.removeAll(); recSmIbi.removeAll()
        recSmBpm.removeAll(); recIbiTs.removeAll()

        recTrainingTs.removeAll(); recBeatIndex.removeAll(); recModeIndex.removeAll()
        recIso.removeAll(); recExposureTime.removeAll(); recWhiteBalanceMode.removeAll()
        recFocusDistance.removeAll(); recFNumber.removeAll(); recAperture.removeAll()
        recSensorSensitivity.removeAll(); recColorTemperature.removeAll(); recFps.removeAll()
        recIsValidBeat.removeAll(); recArtifactFlag.removeAll()

        recM1_A.removeAll(); recM1_HR.removeAll()
        recM1_V2P_relTTP.removeAll(); recM1_P2V_relTTP.removeAll()
        recM1_SBP.removeAll(); recM1_DBP.removeAll()
        recM1_IbiInput.removeAll(); recM1_SmoothedIbi.removeAll(); recM1_UsedSmoothedIbi.removeAll()
        recM1_A_Used.removeAll(); recM1_HR_Used.removeAll()
        recM1_V2P_relTTP_Used.removeAll(); recM1_P2V_relTTP_Used.removeAll()
        recM1_SBP_Raw.removeAll(); recM1_DBP_Raw.removeAll()
        recM1_ClampApplied.removeAll(); recM1_FeatureClampApplied.removeAll()
        recM1_OutputValid.removeAll()
        recM1_FeatureClampReason.removeAll(); recM1_RejectReason.removeAll()

        recM2_A.removeAll(); recM2_HR.removeAll()
        recM2_V2P_relTTP.removeAll(); recM2_P2V_relTTP.removeAll()
        recM2_E.removeAll(); recM2_Stiffness.removeAll()
        recM2_SBP.removeAll(); recM2_DBP.removeAll()
        recM2_Mean.removeAll(); recM2_Phi.removeAll()
        recM2_SinPhi.removeAll(); recM2_CosPhi.removeAll()
        recM2_FitA.removeAll(); recM2_FitB.removeAll()
        recM2_IbiCurrent.removeAll(); recM2_SmoothedIbi.removeAll(); recM2_UsedSmoothedIbi.removeAll()
        recM2_A_Used.removeAll(); recM2_HR_Used.removeAll()
        recM2_V2P_relTTP_Used.removeAll(); recM2_P2V_relTTP_Used.removeAll()
        recM2_E_Used.removeAll(); recM2_Stiffness_Used.removeAll()
        recM2_BeatSampleCount.removeAll()
        recM2_BeatMin.removeAll(); recM2_BeatMax.removeAll()
        recM2_BeatRange.removeAll(); recM2_BeatStd.removeAll()
        recM2_SystoleRatio.removeAll(); recM2_DiastoleRatio.removeAll()
        recM2_SBP_Raw.removeAll(); recM2_DBP_Raw.removeAll()
        recM2_SBP_Base.removeAll(); recM2_DBP_Base.removeAll()
        recM2_SBP_Correction.removeAll(); recM2_DBP_Correction.removeAll()
        recM2_SBP_AttemptFinal.removeAll(); recM2_DBP_AttemptFinal.removeAll()
        recM2_ConstraintApplied.removeAll(); recM2_ClampApplied.removeAll()
        recM2_FeatureClampApplied.removeAll(); recM2_OutputValid.removeAll()
        recM2_FeatureClampReason.removeAll(); recM2_RejectReason.removeAll()

        recM3_A.removeAll(); recM3_HR.removeAll()
        recM3_Mean.removeAll(); recM3_Phi.removeAll()
        recM3_SBP.removeAll(); recM3_DBP.removeAll()
        recM3_SinPhi.removeAll(); recM3_CosPhi.removeAll()
        recM3_FitA.removeAll(); recM3_FitB.removeAll(); recM3_FitRMSE.removeAll()
        recM3_IbiCurrent.removeAll(); recM3_SmoothedIbi.removeAll(); recM3_UsedSmoothedIbi.removeAll()
        recM3_A_Used.removeAll(); recM3_HR_Used.removeAll(); recM3_Mean_Used.removeAll()
        recM3_SinPhi_Used.removeAll(); recM3_CosPhi_Used.removeAll()
        recM3_BeatSampleCount.removeAll()
        recM3_BeatMin.removeAll(); recM3_BeatMax.removeAll()
        recM3_BeatRange.removeAll(); recM3_BeatStd.removeAll()
        recM3_SystoleRatio.removeAll(); recM3_DiastoleRatio.removeAll()
        recM3_SBP_Raw.removeAll(); recM3_DBP_Raw.removeAll()
        recM3_SBP_AttemptFinal.removeAll(); recM3_DBP_AttemptFinal.removeAll()
        recM3_ConstraintApplied.removeAll(); recM3_ClampApplied.removeAll()
        recM3_FeatureClampApplied.removeAll(); recM3_OutputValid.removeAll()
        recM3_FeatureClampReason.removeAll(); recM3_RejectReason.removeAll()

        recBeatMedianContactArea.removeAll(); recBeatMedianTouchPressure.removeAll()
        recBeatMedianYMean.removeAll(); recBeatMedianUMean.removeAll(); recBeatMedianVMean.removeAll()
        recBeatPhase.removeAll()
        recBeatImuVibRmsOnMedian.removeAll(); recBeatVibDuty.removeAll()

        lastBeatFrameIndex = 0
        recordingStartTime = 0
    }
}
