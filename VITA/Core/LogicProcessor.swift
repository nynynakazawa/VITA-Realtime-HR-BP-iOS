import Foundation

/// Faithful port of `LogicProcessor.java`.
public protocol LogicProcessor: AnyObject {
    @discardableResult
    func processGreenValueData(_ avgG: Double) -> LogicResult?
    func calculateSmoothedValueRealTime(_ ibi: Double, _ bpmSd: Double)
    func getLastSmoothedIbi() -> Double
}

/// Monotonic-agnostic wall-clock helper mirroring Java `System.currentTimeMillis()`.
/// Centralised so it can be overridden in unit tests for deterministic timing.
public enum SystemClockMs {
    /// When non-nil, all `now()` calls return this value (used by tests / deterministic replay).
    public nonisolated(unsafe) static var override: Int64?
    public static func now() -> Int64 {
        if let o = override { return o }
        return Int64((Date().timeIntervalSince1970 * 1000.0).rounded())
    }
}
