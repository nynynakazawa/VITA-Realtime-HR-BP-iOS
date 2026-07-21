import Foundation

/// Faithful port of `session/CsvFormatUtils.java`.
///
/// LOCALE HARDENING (intentional deviation from the Java):
/// the Java mixes `Locale.US` (inside CsvFormatUtils) with `Locale.getDefault()`
/// (at the row-assembly sites in GreenValueAnalyzer). On a device set to a
/// comma-decimal locale (de_DE, fr_FR, ...) `String.format("%.2f", 1.5)` yields
/// `"1,5"`, which silently corrupts a comma-separated CSV. Every numeric format
/// here and in `CsvWriters` pins `en_US_POSIX`, so the decimal separator is
/// always `.` regardless of device settings.
public enum CsvFormatUtils {

    /// The single fixed locale used for every numeric conversion in the IO layer.
    public static let posix = Locale(identifier: "en_US_POSIX")

    @inline(__always)
    public static func fmt(_ spec: String, _ value: Double) -> String {
        String(format: spec, locale: posix, value)
    }

    public static func formatCoefficients(_ coefficients: [Double]) -> String {
        coefficients.map { fmt("%.10f", $0) }.joined(separator: ", ")
    }

    public static func formatValues(_ values: [Double]) -> String {
        values.map { fmt("%.10f", $0) }.joined(separator: ", ")
    }

    public static func formatValuesSemicolon(_ values: [Double]) -> String {
        values.map { fmt("%.10f", $0) }.joined(separator: ";")
    }

    // MARK: - Variant blocks (SinBP_D comparison branches)

    /// Column suffixes emitted for every variant block, in order, before the
    /// per-label coefficient/term columns.
    private static let variantScalarSuffixes = [
        "_SBP", "_DBP", "_SBP_raw", "_DBP_raw", "_SBP_base", "_DBP_base",
        "_SBP_correction", "_DBP_correction", "_A_used", "_E_used", "_Stiffness_used",
        "_constraint_applied", "_clamp_applied", "_feature_clamp_applied", "_output_valid",
        "_feature_clamp_reason", "_reject_reason",
        "_MAP_raw", "_PP_raw", "_MAP_smoothed", "_PP_smoothed", "_MAP_calibrated", "_PP_calibrated",
        "_SBP_smoothed", "_DBP_smoothed", "_SBP_calibrated", "_DBP_calibrated",
        "_postprocess_applied",
        "_POST_map_a", "_POST_map_b", "_POST_pp_a", "_POST_pp_b",
        "_POST_alpha_map", "_POST_alpha_pp",
    ]

    public static func appendVariantHeader(_ csv: inout String, prefix: String, labels: [String]) {
        var columns: [String] = variantScalarSuffixes.map { prefix + $0 }
        columns.append(contentsOf: labels.map { "\(prefix)_SBP_coef_\($0)" })
        columns.append(contentsOf: labels.map { "\(prefix)_DBP_coef_\($0)" })
        columns.append(contentsOf: labels.map { "\(prefix)_SBP_term_\($0)" })
        columns.append(contentsOf: labels.map { "\(prefix)_DBP_term_\($0)" })
        csv += columns.joined(separator: ", ")
    }

    public static func appendVariantValues(
        _ csv: inout String,
        variant: SinBPDistortionComparison.VariantResult,
        postResult: BPPostProcessor.Result,
        postCoefficients: [Double]
    ) {
        var values: [String] = []
        values.reserveCapacity(variantScalarSuffixes.count + variant.sbpCoefficients.count * 4)

        values.append(fmt("%.2f", variant.sbp))
        values.append(fmt("%.2f", variant.dbp))
        values.append(fmt("%.2f", variant.rawSbp))
        values.append(fmt("%.2f", variant.rawDbp))
        values.append(fmt("%.2f", variant.baseSbp))
        values.append(fmt("%.2f", variant.baseDbp))
        values.append(fmt("%.2f", variant.sbpCorrection))
        values.append(fmt("%.2f", variant.dbpCorrection))
        values.append(fmt("%.4f", variant.amplitudeUsed))
        values.append(fmt("%.4f", variant.distortionUsed))
        values.append(fmt("%.4f", variant.stiffnessUsed))
        values.append(String(variant.constraintApplied))
        values.append(String(variant.clampApplied))
        values.append(String(variant.featureClampApplied))
        values.append(String(variant.outputValid))
        values.append(sanitizeCsvText(normalizeRejectReason(variant.featureClampReason)))
        values.append(sanitizeCsvText(normalizeRejectReason(variant.rejectReason)))
        values.append(fmt("%.4f", postResult.mapRaw))
        values.append(fmt("%.4f", postResult.ppRaw))
        values.append(fmt("%.4f", postResult.mapSmoothed))
        values.append(fmt("%.4f", postResult.ppSmoothed))
        values.append(fmt("%.4f", postResult.mapCalibrated))
        values.append(fmt("%.4f", postResult.ppCalibrated))
        values.append(fmt("%.2f", postResult.sbpSmoothed))
        values.append(fmt("%.2f", postResult.dbpSmoothed))
        values.append(fmt("%.2f", postResult.sbpCalibrated))
        values.append(fmt("%.2f", postResult.dbpCalibrated))
        values.append(String(postResult.postprocessApplied))
        values.append(fmt("%.6f", postCoefficients.at(0)))
        values.append(fmt("%.6f", postCoefficients.at(1)))
        values.append(fmt("%.6f", postCoefficients.at(2)))
        values.append(fmt("%.6f", postCoefficients.at(3)))
        values.append(fmt("%.6f", BPPostProcessor.getAlphaMap()))
        values.append(fmt("%.6f", BPPostProcessor.getAlphaPp()))
        values.append(formatCoefficients(variant.sbpCoefficients))
        values.append(formatCoefficients(variant.dbpCoefficients))
        values.append(formatValues(variant.sbpTerms))
        values.append(formatValues(variant.dbpTerms))

        csv += values.joined(separator: ", ")
    }

    public static func buildVariantPostprocessResult(
        _ processor: BPPostProcessor?,
        _ variant: SinBPDistortionComparison.VariantResult?
    ) -> BPPostProcessor.Result {
        guard let processor, let variant else { return .empty() }
        let rejectReason = normalizeRejectReason(variant.rejectReason)
        guard variant.outputValid == 1, rejectReason == "ok" else { return .empty() }
        guard variant.sbp.isFinite, variant.dbp.isFinite, variant.sbp > 0.0, variant.dbp > 0.0 else {
            return .empty()
        }
        return processor.apply(variant.sbp, variant.dbp)
    }

    /// terms[0] = intercept, terms[i+1] = coefficients[i] * features[i].
    public static func computeLinearTerms(intercept: Double, coefficients: [Double], features: [Double]) -> [Double] {
        var terms = [Double](repeating: 0.0, count: coefficients.count + 1)
        terms[0] = intercept
        var i = 0
        while i < coefficients.count && i < features.count {
            terms[i + 1] = coefficients[i] * features[i]
            i += 1
        }
        return terms
    }

    /// Convenience matching the Java call shape `computeLinearTerms(c[0], copyOfRange(c, 1, n), features)`.
    public static func computeLinearTerms(coefficientsWithIntercept c: [Double], features: [Double]) -> [Double] {
        guard !c.isEmpty else { return [] }
        return computeLinearTerms(intercept: c[0], coefficients: Array(c.dropFirst()), features: features)
    }

    public static func normalizeRejectReason(_ reason: String?) -> String {
        guard let reason else { return "missing" }
        let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "ok" : trimmed
    }

    public static func sanitizeCsvText(_ value: String?) -> String {
        guard let value else { return "" }
        return value
            .replacingOccurrences(of: ",", with: "_")
            .replacingOccurrences(of: "\n", with: "_")
            .replacingOccurrences(of: "\r", with: "_")
    }
}

// MARK: - Bounds-safe accessors mirroring the Java `i < list.size() ? list.get(i) : fallback`

extension Array {
    @inline(__always)
    func at(_ index: Int, _ fallback: Element) -> Element {
        (index >= 0 && index < count) ? self[index] : fallback
    }
}

extension Array where Element == Double {
    @inline(__always)
    func at(_ index: Int) -> Double {
        (index >= 0 && index < count) ? self[index] : 0.0
    }

    /// Mirrors `GreenValueAnalyzer.doubleAt`: out-of-range or non-finite -> fallback.
    @inline(__always)
    func finiteAt(_ index: Int, _ fallback: Double) -> Double {
        guard index >= 0, index < count else { return fallback }
        let value = self[index]
        return value.isFinite ? value : fallback
    }
}

extension Array where Element == String {
    @inline(__always)
    func at(_ index: Int, _ fallback: String) -> String {
        (index >= 0 && index < count) ? self[index] : fallback
    }
}
