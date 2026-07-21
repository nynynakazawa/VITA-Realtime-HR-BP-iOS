import Foundation

/// Faithful port of `bp/MapPpPrediction.java`.
/// Immutable container of a MAP/PP linear-model prediction and its derived SBP/DBP.
public struct MapPpPrediction {
    public let labels: [String]
    public let mapCoefficients: [Double]
    public let ppCoefficients: [Double]
    public let sbpCoefficients: [Double]
    public let dbpCoefficients: [Double]
    public let mapTerms: [Double]
    public let ppTerms: [Double]
    public let sbpTerms: [Double]
    public let dbpTerms: [Double]
    public let mapModelRaw: Double
    public let ppModelRaw: Double
    public let sbpModelRaw: Double
    public let dbpModelRaw: Double
    public let sbpFinal: Double
    public let dbpFinal: Double

    public init(labels: [String],
                mapCoefficients: [Double],
                ppCoefficients: [Double],
                sbpCoefficients: [Double],
                dbpCoefficients: [Double],
                mapTerms: [Double],
                ppTerms: [Double],
                sbpTerms: [Double],
                dbpTerms: [Double],
                mapModelRaw: Double,
                ppModelRaw: Double,
                sbpModelRaw: Double,
                dbpModelRaw: Double,
                sbpFinal: Double,
                dbpFinal: Double) {
        self.labels = labels
        self.mapCoefficients = mapCoefficients
        self.ppCoefficients = ppCoefficients
        self.sbpCoefficients = sbpCoefficients
        self.dbpCoefficients = dbpCoefficients
        self.mapTerms = mapTerms
        self.ppTerms = ppTerms
        self.sbpTerms = sbpTerms
        self.dbpTerms = dbpTerms
        self.mapModelRaw = mapModelRaw
        self.ppModelRaw = ppModelRaw
        self.sbpModelRaw = sbpModelRaw
        self.dbpModelRaw = dbpModelRaw
        self.sbpFinal = sbpFinal
        self.dbpFinal = dbpFinal
    }
}
