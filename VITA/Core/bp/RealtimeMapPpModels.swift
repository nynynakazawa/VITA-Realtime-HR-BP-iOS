import Foundation

/// Faithful port of `bp/RealtimeMapPpModels.java`.
/// Live app runtime coefficients (RTBP / SinBP_D / SinBP_M) — the numeric source of truth.
public enum RealtimeMapPpModels {
    private static let RTBP_LABELS = ["intercept", "A", "HR", "V2P_relTTP", "P2V_relTTP"]
    private static let SINBPD_LABELS = ["intercept", "A", "HR", "V2P_relTTP", "P2V_relTTP", "E"]
    private static let SINBPM_LABELS = ["intercept", "A", "HR", "Mean", "sinPhi", "cosPhi"]

    private static let RTBP_MAP: [Double] = [
        98.17933671736458,
        0.00517585270648243,
        -0.0011788672226907752,
        0.04921591953183601,
        -0.12096408757505715
    ]
    private static let RTBP_PP: [Double] = [
        36.93711538452443,
        1.7028474361413386,
        -0.37065794721668943,
        8.653490892925587,
        -33.7685987171883
    ]

    private static let SINBPD_RESIDUAL_MAP: [Double] = [
        -0.0019547906819300243,
        0.006434048607158859
    ]
    private static let SINBPD_RESIDUAL_PP: [Double] = [
        0.43101704424653153,
        1.8230015472167056
    ]

    private static let SINBPM_MAP: [Double] = [
        98.11484641408586,
        0.019010642113272858,
        -0.0011211410980227579,
        0.014776920392505458,
        -0.025498238054972498,
        -0.05445725490886895
    ]
    private static let SINBPM_PP: [Double] = [
        21.41909245667339,
        5.991918366443132,
        -0.2912741893542163,
        3.3541096069693386,
        -9.002646049541775,
        -11.165543654161441
    ]

    // MARK: - Public prediction entry points

    public static func predictRtbp(_ amplitude: Double, _ hr: Double, _ v2pRelTtp: Double, _ p2vRelTtp: Double) -> MapPpPrediction {
        let features = [amplitude, hr, v2pRelTtp, p2vRelTtp]
        return buildPrediction(RTBP_LABELS, RTBP_MAP, RTBP_PP, features, false)
    }

    public static func predictSinBpD(_ amplitude: Double,
                                     _ hr: Double,
                                     _ v2pRelTtp: Double,
                                     _ p2vRelTtp: Double,
                                     _ e: Double) -> MapPpPrediction {
        let baseFeatures = [amplitude, hr, v2pRelTtp, p2vRelTtp]
        let residualFeatures = [e]

        var mapCoefficients = [Double](repeating: 0.0, count: SINBPD_LABELS.count)
        var ppCoefficients = [Double](repeating: 0.0, count: SINBPD_LABELS.count)
        mapCoefficients[0] = RTBP_MAP[0] + SINBPD_RESIDUAL_MAP[0]
        ppCoefficients[0] = RTBP_PP[0] + SINBPD_RESIDUAL_PP[0]
        for i in 1..<RTBP_MAP.count {
            mapCoefficients[i] = RTBP_MAP[i]
            ppCoefficients[i] = RTBP_PP[i]
        }
        mapCoefficients[5] = SINBPD_RESIDUAL_MAP[1]
        ppCoefficients[5] = SINBPD_RESIDUAL_PP[1]

        var mapTerms = [Double](repeating: 0.0, count: SINBPD_LABELS.count)
        var ppTerms = [Double](repeating: 0.0, count: SINBPD_LABELS.count)
        mapTerms[0] = mapCoefficients[0]
        ppTerms[0] = ppCoefficients[0]
        for i in 0..<baseFeatures.count {
            mapTerms[i + 1] = mapCoefficients[i + 1] * baseFeatures[i]
            ppTerms[i + 1] = ppCoefficients[i + 1] * baseFeatures[i]
        }
        mapTerms[5] = mapCoefficients[5] * residualFeatures[0]
        ppTerms[5] = ppCoefficients[5] * residualFeatures[0]
        return buildPrediction(SINBPD_LABELS, mapCoefficients, ppCoefficients, mapTerms, ppTerms, true)
    }

    public static func predictSinBpM(_ amplitude: Double,
                                     _ hr: Double,
                                     _ mean: Double,
                                     _ sinPhi: Double,
                                     _ cosPhi: Double) -> MapPpPrediction {
        let features = [amplitude, hr, mean, sinPhi, cosPhi]
        return buildPrediction(SINBPM_LABELS, SINBPM_MAP, SINBPM_PP, features, true)
    }

    // MARK: - Coefficient accessors

    public static func getRtbpMapCoefficients() -> [Double] { RTBP_MAP }
    public static func getRtbpPpCoefficients() -> [Double] { RTBP_PP }
    public static func getRtbpSbpCoefficients() -> [Double] { mapPpToSbp(RTBP_MAP, RTBP_PP) }
    public static func getRtbpDbpCoefficients() -> [Double] { mapPpToDbp(RTBP_MAP, RTBP_PP) }

    public static func getSinBpDCombinedMapCoefficients() -> [Double] {
        var coefficients = [Double](repeating: 0.0, count: SINBPD_LABELS.count)
        coefficients[0] = RTBP_MAP[0] + SINBPD_RESIDUAL_MAP[0]
        for i in 1..<RTBP_MAP.count { coefficients[i] = RTBP_MAP[i] }
        coefficients[5] = SINBPD_RESIDUAL_MAP[1]
        return coefficients
    }

    public static func getSinBpDCombinedPpCoefficients() -> [Double] {
        var coefficients = [Double](repeating: 0.0, count: SINBPD_LABELS.count)
        coefficients[0] = RTBP_PP[0] + SINBPD_RESIDUAL_PP[0]
        for i in 1..<RTBP_PP.count { coefficients[i] = RTBP_PP[i] }
        coefficients[5] = SINBPD_RESIDUAL_PP[1]
        return coefficients
    }

    public static func getSinBpDCombinedSbpCoefficients() -> [Double] {
        mapPpToSbp(getSinBpDCombinedMapCoefficients(), getSinBpDCombinedPpCoefficients())
    }
    public static func getSinBpDCombinedDbpCoefficients() -> [Double] {
        mapPpToDbp(getSinBpDCombinedMapCoefficients(), getSinBpDCombinedPpCoefficients())
    }
    public static func getSinBpDResidualMapCoefficients() -> [Double] { SINBPD_RESIDUAL_MAP }
    public static func getSinBpDResidualPpCoefficients() -> [Double] { SINBPD_RESIDUAL_PP }

    public static func getSinBpMMapCoefficients() -> [Double] { SINBPM_MAP }
    public static func getSinBpMPpCoefficients() -> [Double] { SINBPM_PP }
    public static func getSinBpMSbpCoefficients() -> [Double] { mapPpToSbp(SINBPM_MAP, SINBPM_PP) }
    public static func getSinBpMDbpCoefficients() -> [Double] { mapPpToDbp(SINBPM_MAP, SINBPM_PP) }

    // MARK: - Internal builders

    private static func buildPrediction(_ labels: [String],
                                        _ mapCoefficients: [Double],
                                        _ ppCoefficients: [Double],
                                        _ features: [Double],
                                        _ applyMinimumPulsePressure: Bool) -> MapPpPrediction {
        let mapTerms = linearTerms(labels.count, mapCoefficients, features)
        let ppTerms = linearTerms(labels.count, ppCoefficients, features)
        return buildPrediction(labels, mapCoefficients, ppCoefficients, mapTerms, ppTerms, applyMinimumPulsePressure)
    }

    private static func buildPrediction(_ labels: [String],
                                        _ mapCoefficients: [Double],
                                        _ ppCoefficients: [Double],
                                        _ mapTerms: [Double],
                                        _ ppTerms: [Double],
                                        _ applyMinimumPulsePressure: Bool) -> MapPpPrediction {
        let mapModelRaw = sum(mapTerms)
        let ppModelRaw = sum(ppTerms)
        let dbpModelRaw = mapModelRaw - ppModelRaw / 3.0
        let sbpModelRaw = dbpModelRaw + ppModelRaw
        var sbpFinal = sbpModelRaw
        var dbpFinal = dbpModelRaw
        if applyMinimumPulsePressure && sbpFinal < dbpFinal + 20.0 {
            sbpFinal = dbpFinal + 20.0
        }
        sbpFinal = clamp(sbpFinal, 60.0, 200.0)
        dbpFinal = clamp(dbpFinal, 40.0, 150.0)
        let sbpCoefficients = mapPpToSbp(mapCoefficients, ppCoefficients)
        let dbpCoefficients = mapPpToDbp(mapCoefficients, ppCoefficients)
        let sbpTerms = mapPpToSbp(mapTerms, ppTerms)
        let dbpTerms = mapPpToDbp(mapTerms, ppTerms)
        return MapPpPrediction(
            labels: labels,
            mapCoefficients: mapCoefficients,
            ppCoefficients: ppCoefficients,
            sbpCoefficients: sbpCoefficients,
            dbpCoefficients: dbpCoefficients,
            mapTerms: mapTerms,
            ppTerms: ppTerms,
            sbpTerms: sbpTerms,
            dbpTerms: dbpTerms,
            mapModelRaw: mapModelRaw,
            ppModelRaw: ppModelRaw,
            sbpModelRaw: sbpModelRaw,
            dbpModelRaw: dbpModelRaw,
            sbpFinal: sbpFinal,
            dbpFinal: dbpFinal)
    }

    private static func linearTerms(_ length: Int, _ coefficients: [Double], _ features: [Double]) -> [Double] {
        var terms = [Double](repeating: 0.0, count: length)
        if coefficients.isEmpty {
            return terms
        }
        terms[0] = coefficients[0]
        let usable = min(length - 1, min(features.count, coefficients.count - 1))
        if usable > 0 {
            for i in 0..<usable {
                terms[i + 1] = coefficients[i + 1] * features[i]
            }
        }
        return terms
    }

    private static func mapPpToSbp(_ mapValues: [Double], _ ppValues: [Double]) -> [Double] {
        let n = min(mapValues.count, ppValues.count)
        var converted = [Double](repeating: 0.0, count: n)
        for i in 0..<n {
            converted[i] = mapValues[i] + (2.0 / 3.0) * ppValues[i]
        }
        return converted
    }

    private static func mapPpToDbp(_ mapValues: [Double], _ ppValues: [Double]) -> [Double] {
        let n = min(mapValues.count, ppValues.count)
        var converted = [Double](repeating: 0.0, count: n)
        for i in 0..<n {
            converted[i] = mapValues[i] - (1.0 / 3.0) * ppValues[i]
        }
        return converted
    }

    private static func sum(_ values: [Double]) -> Double {
        var total = 0.0
        for value in values { total += value }
        return total
    }

    private static func clamp(_ value: Double, _ lower: Double, _ upper: Double) -> Double {
        if value < lower { return lower }
        if value > upper { return upper }
        return value
    }
}
