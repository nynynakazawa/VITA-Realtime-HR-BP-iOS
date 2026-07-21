import Foundation

/// Faithful port of `session/BPPostprocessReplay.java`.
///
/// Re-runs the MAP/PP post-processor over a recorded beat series at save time.
/// The smoothing inside `BPPostProcessor` is stateful, so the series must be
/// replayed in order and invalid beats must be skipped without touching state —
/// exactly as the Java does.
public enum BPPostprocessReplay {

    public static func buildSeries(
        method: BPPostProcessor.Method,
        size: Int,
        sbpSeries: [Double],
        dbpSeries: [Double],
        outputValidSeries: [Int],
        rejectReasonSeries: [String]
    ) -> [BPPostProcessor.Result] {
        var results: [BPPostProcessor.Result] = []
        results.reserveCapacity(size)
        let processor = BPPostProcessor(method)

        for i in 0..<max(0, size) {
            let outputValid = outputValidSeries.at(i, 0)
            let rejectReason = rejectReasonSeries.at(i, "missing")
            if outputValid != 1 || rejectReason != "ok" {
                results.append(.empty())
                continue
            }
            let sbp = sbpSeries.at(i)
            let dbp = dbpSeries.at(i)
            if !sbp.isFinite || !dbp.isFinite || sbp <= 0.0 || dbp <= 0.0 {
                results.append(.empty())
                continue
            }
            results.append(processor.apply(sbp, dbp))
        }
        return results
    }

    public static func getResult(_ results: [BPPostProcessor.Result], _ index: Int) -> BPPostProcessor.Result {
        guard index >= 0, index < results.count else { return .empty() }
        return results[index]
    }
}
