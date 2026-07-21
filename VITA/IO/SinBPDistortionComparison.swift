import Foundation

/// Faithful port of `SinBPDistortionComparison.java`.
///
/// The live SinBP(D) path is untouched; these three branches exist only so the
/// SinBP_D and Training CSVs can carry explainable comparison columns:
///   1. residual E only
///   2. residual E + E^2
///   3. amplitude source replaced by the beat-local range (LocalA)
public enum SinBPDistortionComparison {

    public static let METHOD_E_ONLY = "SinBP_D_EOnly"
    public static let METHOD_E2 = "SinBP_D_E2"
    public static let METHOD_LOCAL_A = "SinBP_D_LocalA"

    public static let E_ONLY_LABELS = ["intercept", "A", "HR", "V2P_relTTP", "P2V_relTTP", "E"]
    public static let E2_LABELS = ["intercept", "A", "HR", "V2P_relTTP", "P2V_relTTP", "E", "E2"]
    public static let LOCAL_A_LABELS = ["intercept", "A_local", "HR", "V2P_relTTP", "P2V_relTTP", "Stiffness", "E"]

    private static let RTBP_SBP_BASE = RealtimeBP.getSbpCoefficients()
    private static let RTBP_DBP_BASE = RealtimeBP.getDbpCoefficients()

    private static let EONLY_G0 = -2.970573070691868
    private static let EONLY_G1 = 5.014036508465492
    private static let EONLY_H0 = 6.5424392803210765
    private static let EONLY_H1 = 2.9509714180132147

    private static let E2_G0 = 12.337313912062301
    private static let E2_G1 = -5.598260424987691
    private static let E2_G2 = 1.698612080360009
    private static let E2_H0 = 15.665638744041587
    private static let E2_H1 = -3.3737487606239798
    private static let E2_H2 = 1.012339380220683

    private static let LOCAL_A_G0 = 2.690652753209871
    private static let LOCAL_A_G1 = 2.537295192342401
    private static let LOCAL_A_G2 = -1.807192089982415
    private static let LOCAL_A_H0 = 13.061043372954417
    private static let LOCAL_A_H1 = 2.632014752144330
    private static let LOCAL_A_H2 = -4.290118500197587

    private static let A_SUPPORT_MIN = 1.396092
    private static let A_SUPPORT_MAX = 5.098340
    private static let HR_SUPPORT_MIN = 49.652532
    private static let HR_SUPPORT_MAX = 105.523184
    private static let V2P_SUPPORT_MIN = -0.928772
    private static let V2P_SUPPORT_MAX = -0.270672
    private static let P2V_SUPPORT_MIN = -0.859316
    private static let P2V_SUPPORT_MAX = -0.272260
    private static let E_SUPPORT_MAX = 4.810248
    private static let STIFFNESS_SUPPORT_MAX = 10.860692
    private static let MAX_ALLOWED_FEATURE_CLAMPS = 1

    // MARK: - Public entry points

    public static func estimateEOnly(
        _ regressionAmplitude: Double, _ hr: Double,
        _ valleyToPeakRelTTP: Double, _ peakToValleyRelTTP: Double, _ distortion: Double
    ) -> VariantResult {
        estimate(METHOD_E_ONLY, E_ONLY_LABELS, regressionAmplitude, hr,
                 valleyToPeakRelTTP, peakToValleyRelTTP, distortion, useStiffness: false)
    }

    public static func estimateE2(
        _ regressionAmplitude: Double, _ hr: Double,
        _ valleyToPeakRelTTP: Double, _ peakToValleyRelTTP: Double, _ distortion: Double
    ) -> VariantResult {
        estimate(METHOD_E2, E2_LABELS, regressionAmplitude, hr,
                 valleyToPeakRelTTP, peakToValleyRelTTP, distortion, useStiffness: false)
    }

    public static func estimateLocalA(
        _ beatLocalAmplitude: Double, _ hr: Double,
        _ valleyToPeakRelTTP: Double, _ peakToValleyRelTTP: Double, _ distortion: Double
    ) -> VariantResult {
        estimate(METHOD_LOCAL_A, LOCAL_A_LABELS, beatLocalAmplitude, hr,
                 valleyToPeakRelTTP, peakToValleyRelTTP, distortion, useStiffness: true)
    }

    // MARK: - Core

    private static func estimate(
        _ methodName: String,
        _ labels: [String],
        _ amplitude: Double,
        _ hr: Double,
        _ valleyToPeakRelTTP: Double,
        _ peakToValleyRelTTP: Double,
        _ distortion: Double,
        useStiffness: Bool
    ) -> VariantResult {
        let relTtpReason = SignalProcessingUtils.getRelTtpConsistencyReason(valleyToPeakRelTTP, peakToValleyRelTTP)
        if relTtpReason != "ok" {
            return rejected(methodName, labels, relTtpReason)
        }

        var featureClampReason = ""
        let usedAmplitude = FeatureClampUtils.clampFeature("A", amplitude, A_SUPPORT_MIN, A_SUPPORT_MAX, &featureClampReason)
        let usedHr = FeatureClampUtils.clampFeature("HR", hr, HR_SUPPORT_MIN, HR_SUPPORT_MAX, &featureClampReason)
        let usedV2p = FeatureClampUtils.clampFeature("V2P_relTTP", valleyToPeakRelTTP, V2P_SUPPORT_MIN, V2P_SUPPORT_MAX, &featureClampReason)
        let usedP2v = FeatureClampUtils.clampFeature("P2V_relTTP", peakToValleyRelTTP, P2V_SUPPORT_MIN, P2V_SUPPORT_MAX, &featureClampReason)
        let usedE = FeatureClampUtils.clampUpperFeature("E", distortion, E_SUPPORT_MAX, &featureClampReason)
        var usedStiffness = 0.0
        if useStiffness {
            usedStiffness = FeatureClampUtils.clampUpperFeature(
                "Stiffness", usedE * sqrt(max(usedAmplitude, 0.0)), STIFFNESS_SUPPORT_MAX, &featureClampReason)
        }
        let featureClampApplied = featureClampReason.isEmpty ? 0 : 1
        let featureClampText = featureClampReason.isEmpty ? "ok" : featureClampReason
        if FeatureClampUtils.countFeatureClampSegments(featureClampReason) > MAX_ALLOWED_FEATURE_CLAMPS {
            return rejected(methodName, labels, "feature_support_violation",
                            featureClampApplied: featureClampApplied, featureClampReason: featureClampText)
        }

        let sbpBase = RTBP_SBP_BASE.at(0)
            + RTBP_SBP_BASE.at(1) * usedAmplitude
            + RTBP_SBP_BASE.at(2) * usedHr
            + RTBP_SBP_BASE.at(3) * usedV2p
            + RTBP_SBP_BASE.at(4) * usedP2v
        let dbpBase = RTBP_DBP_BASE.at(0)
            + RTBP_DBP_BASE.at(1) * usedAmplitude
            + RTBP_DBP_BASE.at(2) * usedHr
            + RTBP_DBP_BASE.at(3) * usedV2p
            + RTBP_DBP_BASE.at(4) * usedP2v

        let sbpCorrection: Double
        let dbpCorrection: Double
        let sbpCoefficients: [Double]
        let dbpCoefficients: [Double]
        let sbpTerms: [Double]
        let dbpTerms: [Double]

        switch methodName {
        case METHOD_E_ONLY:
            sbpCorrection = EONLY_G0 + EONLY_G1 * usedE
            dbpCorrection = EONLY_H0 + EONLY_H1 * usedE
            sbpCoefficients = [RTBP_SBP_BASE.at(0) + EONLY_G0, RTBP_SBP_BASE.at(1), RTBP_SBP_BASE.at(2),
                               RTBP_SBP_BASE.at(3), RTBP_SBP_BASE.at(4), EONLY_G1]
            dbpCoefficients = [RTBP_DBP_BASE.at(0) + EONLY_H0, RTBP_DBP_BASE.at(1), RTBP_DBP_BASE.at(2),
                               RTBP_DBP_BASE.at(3), RTBP_DBP_BASE.at(4), EONLY_H1]
            let features = [usedAmplitude, usedHr, usedV2p, usedP2v, usedE]
            sbpTerms = computeLinearTerms(sbpCoefficients, features)
            dbpTerms = computeLinearTerms(dbpCoefficients, features)

        case METHOD_E2:
            let e2 = usedE * usedE
            sbpCorrection = E2_G0 + E2_G1 * usedE + E2_G2 * e2
            dbpCorrection = E2_H0 + E2_H1 * usedE + E2_H2 * e2
            sbpCoefficients = [RTBP_SBP_BASE.at(0) + E2_G0, RTBP_SBP_BASE.at(1), RTBP_SBP_BASE.at(2),
                               RTBP_SBP_BASE.at(3), RTBP_SBP_BASE.at(4), E2_G1, E2_G2]
            dbpCoefficients = [RTBP_DBP_BASE.at(0) + E2_H0, RTBP_DBP_BASE.at(1), RTBP_DBP_BASE.at(2),
                               RTBP_DBP_BASE.at(3), RTBP_DBP_BASE.at(4), E2_H1, E2_H2]
            let features = [usedAmplitude, usedHr, usedV2p, usedP2v, usedE, e2]
            sbpTerms = computeLinearTerms(sbpCoefficients, features)
            dbpTerms = computeLinearTerms(dbpCoefficients, features)

        case METHOD_LOCAL_A:
            sbpCorrection = LOCAL_A_G0 + LOCAL_A_G1 * usedStiffness + LOCAL_A_G2 * usedE
            dbpCorrection = LOCAL_A_H0 + LOCAL_A_H1 * usedStiffness + LOCAL_A_H2 * usedE
            sbpCoefficients = [RTBP_SBP_BASE.at(0) + LOCAL_A_G0, RTBP_SBP_BASE.at(1), RTBP_SBP_BASE.at(2),
                               RTBP_SBP_BASE.at(3), RTBP_SBP_BASE.at(4), LOCAL_A_G1, LOCAL_A_G2]
            dbpCoefficients = [RTBP_DBP_BASE.at(0) + LOCAL_A_H0, RTBP_DBP_BASE.at(1), RTBP_DBP_BASE.at(2),
                               RTBP_DBP_BASE.at(3), RTBP_DBP_BASE.at(4), LOCAL_A_H1, LOCAL_A_H2]
            let features = [usedAmplitude, usedHr, usedV2p, usedP2v, usedStiffness, usedE]
            sbpTerms = computeLinearTerms(sbpCoefficients, features)
            dbpTerms = computeLinearTerms(dbpCoefficients, features)

        default:
            // The Java throws IllegalArgumentException here; all call sites are internal
            // and pass one of the three constants, so an all-zero rejected row is the
            // safe non-crashing equivalent for a data-logging path.
            return rejected(methodName, labels, "unknown_method")
        }

        var sbp = sbpBase + sbpCorrection
        let dbp = dbpBase + dbpCorrection
        var constraintApplied = 0
        if sbp < dbp + 20.0 {
            sbp = dbp + 20.0
            constraintApplied = 1
        }
        let constrainedSbp = sbp
        let constrainedDbp = dbp
        let clampedSbp = SignalProcessingUtils.clamp(sbp, 60.0, 200.0)
        let clampedDbp = SignalProcessingUtils.clamp(dbp, 40.0, 150.0)
        // Keep "raw" columns aligned with clamp-applied runtime outputs.
        let rawSbp = clampedSbp
        let rawDbp = clampedDbp
        let clampApplied = (abs(clampedSbp - sbp) > 1e-9 || abs(clampedDbp - dbp) > 1e-9) ? 1 : 0

        let invalidBpReason = SignalProcessingUtils.getInvalidBPReason(clampedSbp, clampedDbp)
        if invalidBpReason != "ok" {
            return VariantResult(
                methodName: methodName, featureLabels: labels,
                sbp: 0.0, dbp: 0.0, rawSbp: rawSbp, rawDbp: rawDbp,
                baseSbp: sbpBase, baseDbp: dbpBase,
                sbpCorrection: sbpCorrection, dbpCorrection: dbpCorrection,
                constrainedSbp: constrainedSbp, constrainedDbp: constrainedDbp,
                amplitudeUsed: usedAmplitude, distortionUsed: usedE, stiffnessUsed: usedStiffness,
                constraintApplied: constraintApplied, clampApplied: clampApplied,
                featureClampApplied: featureClampApplied, outputValid: 0,
                featureClampReason: featureClampText, rejectReason: invalidBpReason,
                sbpCoefficients: sbpCoefficients, dbpCoefficients: dbpCoefficients,
                sbpTerms: sbpTerms, dbpTerms: dbpTerms)
        }

        return VariantResult(
            methodName: methodName, featureLabels: labels,
            sbp: clampedSbp, dbp: clampedDbp, rawSbp: rawSbp, rawDbp: rawDbp,
            baseSbp: sbpBase, baseDbp: dbpBase,
            sbpCorrection: sbpCorrection, dbpCorrection: dbpCorrection,
            constrainedSbp: constrainedSbp, constrainedDbp: constrainedDbp,
            amplitudeUsed: usedAmplitude, distortionUsed: usedE, stiffnessUsed: usedStiffness,
            constraintApplied: constraintApplied, clampApplied: clampApplied,
            featureClampApplied: featureClampApplied, outputValid: 1,
            featureClampReason: featureClampText, rejectReason: "ok",
            sbpCoefficients: sbpCoefficients, dbpCoefficients: dbpCoefficients,
            sbpTerms: sbpTerms, dbpTerms: dbpTerms)
    }

    private static func rejected(
        _ methodName: String,
        _ labels: [String],
        _ reason: String,
        featureClampApplied: Int = 0,
        featureClampReason: String = "ok"
    ) -> VariantResult {
        let zeros = [Double](repeating: 0.0, count: labels.count)
        return VariantResult(
            methodName: methodName, featureLabels: labels,
            sbp: 0.0, dbp: 0.0, rawSbp: 0.0, rawDbp: 0.0,
            baseSbp: 0.0, baseDbp: 0.0, sbpCorrection: 0.0, dbpCorrection: 0.0,
            constrainedSbp: 0.0, constrainedDbp: 0.0,
            amplitudeUsed: 0.0, distortionUsed: 0.0, stiffnessUsed: 0.0,
            constraintApplied: 0, clampApplied: 0,
            featureClampApplied: featureClampApplied, outputValid: 0,
            featureClampReason: featureClampReason, rejectReason: reason,
            sbpCoefficients: zeros, dbpCoefficients: zeros,
            sbpTerms: zeros, dbpTerms: zeros)
    }

    /// Note the offset: terms[0] is the intercept coefficient itself,
    /// terms[i] = coefficients[i] * features[i-1].
    private static func computeLinearTerms(_ coefficients: [Double], _ features: [Double]) -> [Double] {
        var terms = [Double](repeating: 0.0, count: coefficients.count)
        guard !coefficients.isEmpty else { return terms }
        terms[0] = coefficients[0]
        var i = 1
        while i < coefficients.count && i - 1 < features.count {
            terms[i] = coefficients[i] * features[i - 1]
            i += 1
        }
        return terms
    }

    // MARK: - Result

    public struct VariantResult {
        public let methodName: String
        public let featureLabels: [String]
        public let sbp: Double
        public let dbp: Double
        public let rawSbp: Double
        public let rawDbp: Double
        public let baseSbp: Double
        public let baseDbp: Double
        public let sbpCorrection: Double
        public let dbpCorrection: Double
        public let constrainedSbp: Double
        public let constrainedDbp: Double
        public let amplitudeUsed: Double
        public let distortionUsed: Double
        public let stiffnessUsed: Double
        public let constraintApplied: Int
        public let clampApplied: Int
        public let featureClampApplied: Int
        public let outputValid: Int
        public let featureClampReason: String
        public let rejectReason: String
        public let sbpCoefficients: [Double]
        public let dbpCoefficients: [Double]
        public let sbpTerms: [Double]
        public let dbpTerms: [Double]
    }
}
