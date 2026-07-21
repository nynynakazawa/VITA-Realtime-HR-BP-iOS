import Foundation

/// Faithful port of `bp/PeakInterpolationUtils.java`.
/// Parabolic (quadratic) sub-frame peak-time interpolation.
public enum PeakInterpolationUtils {

    public static func interpolatePeakTimeMs(_ left: Double,
                                             _ center: Double,
                                             _ right: Double,
                                             _ baseTimeMs: Int64,
                                             _ frameRate: Double) -> Int64 {
        let denominator = left - 2.0 * center + right
        var deltaFrames = 0.0
        if abs(denominator) > 1e-9 {
            deltaFrames = 0.5 * (left - right) / denominator
            if !deltaFrames.isFinite {
                deltaFrames = 0.0
            }
        }
        deltaFrames = max(-0.5, min(0.5, deltaFrames))
        let frameDurationMs = 1000.0 / max(frameRate, 1.0)
        return Int64((Double(baseTimeMs) + deltaFrames * frameDurationMs).rounded())
    }
}
