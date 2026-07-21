import Foundation

/// Faithful port of `SignalProcessingUtils.java`.
/// Common signal-processing utilities shared across the BP estimators.
public enum SignalProcessingUtils {

    /// Systole/diastole ratio from a previous beat's rPPG data.
    /// Returns `[systoleRatio, diastoleRatio]`. Default is `[1/3, 2/3]`.
    public static func calculateSystoleDiastoleRatio(_ beatSamples: [Double],
                                                     _ beatTimes: [Int64],
                                                     _ ibi: Double) -> [Double] {
        if beatSamples.isEmpty || beatTimes.count != beatSamples.count {
            return [1.0 / 3.0, 2.0 / 3.0]
        }
        let N = beatSamples.count
        if N < 3 {
            return [1.0 / 3.0, 2.0 / 3.0]
        }

        // Smooth then locate peak/valley.
        let windowSize = max(3, min(7, N / 10))
        let smoothedSamples = smoothSamples(beatSamples, windowSize)

        var peakIndex = 0
        var maxValue = -Double.infinity
        let searchRange = max(3, Int(Double(N) * 0.2))
        var i = 0
        while i < searchRange && i < smoothedSamples.count {
            if smoothedSamples[i] > maxValue {
                maxValue = smoothedSamples[i]
                peakIndex = i
            }
            i += 1
        }

        let valleySearchStart = peakIndex
        let valleySearchEnd = min(N - 1, Int(Double(N) * 0.8))
        var valleyIndex = valleySearchStart
        var minValue = Double.greatestFiniteMagnitude

        var j = valleySearchStart
        while j <= valleySearchEnd {
            if smoothedSamples[j] < minValue {
                minValue = smoothedSamples[j]
                valleyIndex = j
            }
            j += 1
        }

        let peakTime = beatTimes[peakIndex]
        let valleyTime = beatTimes[valleyIndex]

        let diastoleTime = Double(valleyTime - peakTime)

        if diastoleTime < 0 || diastoleTime > ibi * 0.9 {
            return [1.0 / 3.0, 2.0 / 3.0]
        }

        let systoleTime = ibi - diastoleTime
        let diastoleRatio = diastoleTime / ibi
        let systoleRatio = systoleTime / ibi

        if diastoleRatio < 0.1 || diastoleRatio > 0.9 ||
            systoleRatio < 0.1 || systoleRatio > 0.9 {
            return [1.0 / 3.0, 2.0 / 3.0]
        }

        return [systoleRatio, diastoleRatio]
    }

    /// Moving-average smoothing (centered window).
    public static func smoothSamples(_ samples: [Double], _ windowSize: Int) -> [Double] {
        var smoothed: [Double] = []
        let N = samples.count
        let halfWindow = windowSize / 2

        for i in 0..<N {
            var sum = 0.0
            var count = 0
            var j = max(0, i - halfWindow)
            let end = min(N - 1, i + halfWindow)
            while j <= end {
                sum += samples[j]
                count += 1
                j += 1
            }
            smoothed.append(sum / Double(count))
        }
        return smoothed
    }

    /// Resample one beat to `targetSize` points via linear interpolation.
    public static func resampleBeat(_ beatSamples: [Double], _ targetSize: Int) -> [Double] {
        var resampled = [Double](repeating: 0.0, count: targetSize)
        let srcSize = beatSamples.count
        if srcSize == 0 {
            return resampled
        }
        for i in 0..<targetSize {
            let srcIdx = Double(i) * Double(srcSize - 1) / Double(targetSize - 1)
            let idx0 = Int(floor(srcIdx))
            let idx1 = min(idx0 + 1, srcSize - 1)
            let t = srcIdx - Double(idx0)
            resampled[i] = beatSamples[idx0] * (1 - t) + beatSamples[idx1] * t
        }
        return resampled
    }

    public static func isValidBeat(_ ibi: Double, _ amplitude: Double, _ lastValidIBI: Double) -> Bool {
        return getInvalidBeatReason(ibi, amplitude, lastValidIBI) == "ok"
    }

    public static func getInvalidBeatReason(_ ibi: Double, _ amplitude: Double, _ lastValidIBI: Double) -> String {
        if ibi < 300 || ibi > 1500 {
            return "invalid_ibi"
        }
        if amplitude < 0.5 || amplitude > 50 {
            return "invalid_amplitude"
        }
        if lastValidIBI > 0 {
            let ibiChange = abs(ibi - lastValidIBI) / lastValidIBI
            if ibiChange > 0.3 {
                return "rapid_ibi_change"
            }
        }
        return "ok"
    }

    public static func isBeatWindowStable(_ beatSamples: [Double], _ ibi: Double, _ frameRate: Int) -> Bool {
        return getBeatWindowStabilityReason(beatSamples, ibi, frameRate) == "ok"
    }

    public static func getBeatWindowStabilityReason(_ beatSamples: [Double], _ ibi: Double, _ frameRate: Int) -> String {
        if beatSamples.count < 8 || ibi <= 0 || frameRate <= 0 {
            return "insufficient_window"
        }
        let expectedSamples = ibi * Double(frameRate) / 1000.0
        if Double(beatSamples.count) < max(6.0, expectedSamples * 0.30) ||
            Double(beatSamples.count) > max(16.0, expectedSamples * 2.5) {
            return "sample_count_out_of_range"
        }
        let minV = beatSamples.min() ?? 0.0
        let maxV = beatSamples.max() ?? 0.0
        let range = maxV - minV
        if range < 0.35 {
            return "range_too_small"
        }
        let mean = beatSamples.reduce(0.0, +) / Double(beatSamples.count)
        var variance = 0.0
        for sample in beatSamples {
            let delta = sample - mean
            variance += delta * delta
        }
        let std = (variance / Double(beatSamples.count)).squareRoot()
        if std < 0.08 {
            return "std_too_small"
        }
        return "ok"
    }

    public static func isValidBP(_ sbp: Double, _ dbp: Double) -> Bool {
        return getInvalidBPReason(sbp, dbp) == "ok"
    }

    /// Consistency of the two backward-looking relTTP terms (both negative; |sum| ~ 1.0).
    public static func getRelTtpConsistencyReason(_ valleyToPeakRelTTP: Double, _ peakToValleyRelTTP: Double) -> String {
        if !valleyToPeakRelTTP.isFinite || !peakToValleyRelTTP.isFinite {
            return "invalid_rel_ttp"
        }
        let sum = abs(valleyToPeakRelTTP) + abs(peakToValleyRelTTP)
        if sum < 0.80 || sum > 1.30 {
            return "rel_ttp_sum_out_of_range"
        }
        return "ok"
    }

    public static func getInvalidBPReason(_ sbp: Double, _ dbp: Double) -> String {
        if sbp < 60 || sbp > 200 { return "sbp_out_of_range" }
        if dbp < 40 || dbp > 150 { return "dbp_out_of_range" }
        if sbp <= dbp { return "sbp_not_above_dbp" }
        let pp = sbp - dbp
        if pp < 20 || pp > 100 { return "pulse_pressure_out_of_range" }
        return "ok"
    }

    public static func clamp(_ v: Double, _ lo: Double, _ hi: Double) -> Double {
        return v < lo ? lo : (v > hi ? hi : v)
    }

    /// Robust average (Hampel-filter style): median ± 3·MAD trimming.
    /// Mirrors Java `robustAverage(Deque<Double>)`; index math kept identical.
    public static func robustAverage(_ hist: [Double]) -> Double {
        let list0 = hist
        if list0.isEmpty {
            return 0.0
        }
        let list = list0.sorted()
        let median = list[list.count / 2]

        let deviations = list.map { abs($0 - median) }.sorted()
        let mad = deviations[deviations.count / 2]

        let threshold = 3 * mad

        let filtered = list.filter { abs($0 - median) <= threshold }
        if filtered.isEmpty {
            return median
        }
        return filtered.reduce(0.0, +) / Double(filtered.count)
    }
}
