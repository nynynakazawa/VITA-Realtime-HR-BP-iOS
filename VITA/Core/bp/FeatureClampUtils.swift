import Foundation

/// Faithful port of `bp/FeatureClampUtils.java`.
/// Clamps regression input features to their support range and records a reason string.
public enum FeatureClampUtils {

    @discardableResult
    public static func clampFeature(_ label: String, _ value: Double, _ lower: Double, _ upper: Double,
                                    _ reason: inout String) -> Double {
        let clamped = SignalProcessingUtils.clamp(value, lower, upper)
        if abs(clamped - value) > 1e-9 {
            appendReason(&reason, label, value, clamped)
        }
        return clamped
    }

    @discardableResult
    public static func clampUpperFeature(_ label: String, _ value: Double, _ upper: Double,
                                         _ reason: inout String) -> Double {
        let clamped = min(value, upper)
        if abs(clamped - value) > 1e-9 {
            appendReason(&reason, label, value, clamped)
        }
        return clamped
    }

    public static func countFeatureClampSegments(_ reason: String) -> Int {
        if reason.isEmpty {
            return 0
        }
        var count = 1
        for ch in reason where ch == "|" {
            count += 1
        }
        return count
    }

    private static func appendReason(_ reason: inout String, _ label: String, _ before: Double, _ after: Double) {
        if !reason.isEmpty {
            reason.append("|")
        }
        reason.append(label)
        reason.append(":")
        reason.append(String(format: "%.4f->%.4f", locale: Locale(identifier: "en_US_POSIX"), before, after))
    }
}
