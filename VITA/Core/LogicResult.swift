import Foundation

/// Faithful port of `LogicResult.java`.
/// Immutable per-frame result of the signal-processing logic.
public struct LogicResult {
    public let correctedGreenValue: Double
    public let ibi: Double
    public let heartRate: Double
    public let bpmSd: Double

    public init(correctedGreenValue: Double, ibi: Double, heartRate: Double, bpmSd: Double) {
        self.correctedGreenValue = correctedGreenValue
        self.ibi = ibi
        self.heartRate = heartRate
        self.bpmSd = bpmSd
    }

    public func getCorrectedGreenValue() -> Double { correctedGreenValue }
    public func getIbi() -> Double { ibi }
    public func getHeartRate() -> Double { heartRate }
    public func getBpmSd() -> Double { bpmSd }
}
