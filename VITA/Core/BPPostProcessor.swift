import Foundation

/// Faithful port of `BPPostProcessor.java`.
/// Shared post-processing: decompose SBP/DBP into MAP/PP, causal-smooth each, recombine.
/// Calibration is identity for all methods (as in the Android build of 2026-04-09).
public final class BPPostProcessor {
    public enum Method {
        case rtbp
        case sinBpD
        case sinBpM
    }

    private static let ALPHA_MAP = 0.30
    private static let ALPHA_PP = 0.50
    private static let MIN_PULSE_PRESSURE = 20.0
    private static let MAX_PULSE_PRESSURE = 100.0

    private let method: Method
    private let calibration: Calibration
    private var initialized = false
    private var lastMapSmoothed = 0.0
    private var lastPpSmoothed = 0.0

    private struct Calibration {
        let mapIntercept: Double
        let mapSlope: Double
        let ppIntercept: Double
        let ppSlope: Double
    }

    public struct Result {
        public let mapRaw: Double
        public let ppRaw: Double
        public let mapSmoothed: Double
        public let ppSmoothed: Double
        public let mapCalibrated: Double
        public let ppCalibrated: Double
        public let sbpSmoothed: Double
        public let dbpSmoothed: Double
        public let sbpCalibrated: Double
        public let dbpCalibrated: Double
        public let postprocessApplied: Int

        public static func empty() -> Result {
            return Result(mapRaw: 0.0, ppRaw: 0.0, mapSmoothed: 0.0, ppSmoothed: 0.0,
                          mapCalibrated: 0.0, ppCalibrated: 0.0, sbpSmoothed: 0.0, dbpSmoothed: 0.0,
                          sbpCalibrated: 0.0, dbpCalibrated: 0.0, postprocessApplied: 0)
        }
    }

    public init(_ method: Method) {
        self.method = method
        self.calibration = BPPostProcessor.calibrationFor(method)
    }

    public func apply(_ sbpRaw: Double, _ dbpRaw: Double) -> Result {
        if !sbpRaw.isFinite || !dbpRaw.isFinite {
            return Result.empty()
        }

        let mapRaw = (sbpRaw + 2.0 * dbpRaw) / 3.0
        let ppRaw = sbpRaw - dbpRaw

        let mapSmoothed: Double
        let ppSmoothed: Double
        if !initialized {
            mapSmoothed = mapRaw
            ppSmoothed = ppRaw
            initialized = true
        } else {
            mapSmoothed = BPPostProcessor.ALPHA_MAP * mapRaw + (1.0 - BPPostProcessor.ALPHA_MAP) * lastMapSmoothed
            ppSmoothed = BPPostProcessor.ALPHA_PP * ppRaw + (1.0 - BPPostProcessor.ALPHA_PP) * lastPpSmoothed
        }
        lastMapSmoothed = mapSmoothed
        lastPpSmoothed = ppSmoothed

        let mapCalibrated = calibration.mapIntercept + calibration.mapSlope * mapSmoothed
        let ppCalibrated = calibration.ppIntercept + calibration.ppSlope * ppSmoothed

        let dbpSmoothed = mapSmoothed - ppSmoothed / 3.0
        let sbpSmoothed = dbpSmoothed + ppSmoothed

        let dbpCalibrated = mapCalibrated - ppCalibrated / 3.0
        let sbpCalibrated = dbpCalibrated + ppCalibrated

        return Result(
            mapRaw: mapRaw,
            ppRaw: ppRaw,
            mapSmoothed: mapSmoothed,
            ppSmoothed: ppSmoothed,
            mapCalibrated: mapCalibrated,
            ppCalibrated: ppCalibrated,
            sbpSmoothed: sbpSmoothed,
            dbpSmoothed: dbpSmoothed,
            sbpCalibrated: sbpCalibrated,
            dbpCalibrated: dbpCalibrated,
            postprocessApplied: 1)
    }

    public func reset() {
        initialized = false
        lastMapSmoothed = 0.0
        lastPpSmoothed = 0.0
    }

    public static func getAlphaMap() -> Double { ALPHA_MAP }
    public static func getAlphaPp() -> Double { ALPHA_PP }

    public static func getCalibrationCoefficients(_ method: Method) -> [Double] {
        let calibration = calibrationFor(method)
        return [calibration.mapIntercept, calibration.mapSlope, calibration.ppIntercept, calibration.ppSlope]
    }

    private static func calibrationFor(_ method: Method) -> Calibration {
        switch method {
        case .rtbp:
            return Calibration(mapIntercept: 0.0, mapSlope: 1.0, ppIntercept: 0.0, ppSlope: 1.0)
        case .sinBpD:
            return Calibration(mapIntercept: 0.0, mapSlope: 1.0, ppIntercept: 0.0, ppSlope: 1.0)
        case .sinBpM:
            return Calibration(mapIntercept: 0.0, mapSlope: 1.0, ppIntercept: 0.0, ppSlope: 1.0)
        }
    }
}
