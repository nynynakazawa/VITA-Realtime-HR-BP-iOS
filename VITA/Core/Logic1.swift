import Foundation

/// Faithful port of `Logic1.java`.
/// smoothingWindowSize1 = 6, corrected green ×3, range-normalised to 0–10.
public final class Logic1: BaseLogic {
    @discardableResult
    public override func processGreenValueData(_ avgG: Double) -> LogicResult? {
        greenValues.append(avgG)
        if recentGreenValues.count >= BaseLogic.GREEN_VALUE_WINDOW_SIZE {
            recentGreenValues.removeFirst()
        }
        recentGreenValues.append(avgG)

        let latestGreenValue = greenValues[greenValues.count - 1].truncatingRemainder(dividingBy: 30)
        let hundGreenValue = (latestGreenValue / 30.0) * 100.0
        var correctedGreenValue = hundGreenValue * 3

        if recentCorrectedGreenValues.count >= BaseLogic.CORRECTED_GREEN_VALUE_WINDOW_SIZE {
            recentCorrectedGreenValues.removeFirst()
        }
        recentCorrectedGreenValues.append(correctedGreenValue)

        if recentCorrectedGreenValues.count >= BaseLogic.CORRECTED_GREEN_VALUE_WINDOW_SIZE {
            var smoothedCorrectedGreenValue = 0.0
            let smoothingWindowSize1 = 6
            for i in 0..<smoothingWindowSize1 {
                let index = recentCorrectedGreenValues.count - 1 - i
                if index >= 0 {
                    smoothedCorrectedGreenValue += recentCorrectedGreenValues[index]
                }
            }
            smoothedCorrectedGreenValue /= Double(min(smoothingWindowSize1, recentCorrectedGreenValues.count))
            if smoothedCorrectedGreenValues.count >= BaseLogic.CORRECTED_GREEN_VALUE_WINDOW_SIZE {
                smoothedCorrectedGreenValues.removeFirst()
            }
            smoothedCorrectedGreenValues.append(smoothedCorrectedGreenValue)

            var twiceSmoothedValue = 0.0
            let smoothingWindowSize2 = 4
            for i in 0..<smoothingWindowSize2 {
                let index = smoothedCorrectedGreenValues.count - 1 - i
                if index >= 0 {
                    twiceSmoothedValue += smoothedCorrectedGreenValues[index]
                }
            }
            twiceSmoothedValue /= Double(min(smoothingWindowSize2, smoothedCorrectedGreenValues.count))

            // range normalisation (0–10)
            let longWindowSize = 40
            let startIdx = max(0, smoothedCorrectedGreenValues.count - longWindowSize)
            var localMin = Double.infinity
            var localMax = -Double.infinity
            for i in startIdx..<smoothedCorrectedGreenValues.count {
                let v = smoothedCorrectedGreenValues[i]
                if v < localMin { localMin = v }
                if v > localMax { localMax = v }
            }
            var range = localMax - localMin
            if range < 1.0 { range = 1.0 }
            correctedGreenValue = ((twiceSmoothedValue - localMin) / range) * 10.0
            correctedGreenValue = max(0, min(10, correctedGreenValue))
            window[windowIndex] = correctedGreenValue
            windowIndex = (windowIndex + 1) % BaseLogic.WINDOW_SIZE
        }
        updateValueText(correctedGreenValue)
        updateChart(correctedGreenValue)

        let frameTimestampMs = getCurrentFrameTimestampMs()
        if let cb = sinBPCallback, isDetectionValid() {
            cb(correctedGreenValue, frameTimestampMs)
        }
        if let cb = sinBPModelCallback, isDetectionValid() {
            cb(correctedGreenValue, frameTimestampMs)
        }

        if !isDetectionValid() {
            return LogicResult(correctedGreenValue: correctedGreenValue, ibi: IBI, heartRate: lastValidBpm, bpmSd: lastValidSd)
        }

        if let heartRateResult = detectHeartRateAndUpdate() {
            return heartRateResult
        }

        detectPeakAndValleyAsync(IBI)

        return LogicResult(correctedGreenValue: correctedGreenValue, ibi: IBI, heartRate: bpmValue, bpmSd: getStdDev(bpmHistory))
    }
}
