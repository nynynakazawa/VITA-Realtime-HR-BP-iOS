import Foundation

/// Faithful port of `session/RealtimeBaselineReplay.java`.
///
/// Replays smartphone-only MAP/PP baseline candidates into the training CSV.
/// The coefficients were fitted offline against CNAP labels, but every runtime
/// input here is a smartphone feature, so the live RTBP / SinBP(D) / SinBP(M)
/// display paths are unaffected.
///
/// Resource: `realtime_bp_coefficients.json` (the iOS equivalent of Android's
/// `R.raw.realtime_bp_coefficients`). If it cannot be loaded or parsed, every
/// series degrades to empty rows — same as the Java catch-all.
public enum RealtimeBaselineReplay {

    private static let METHODS = ["RTBP", "SinBP_D", "SinBP_M"]
    private static let METHOD_PREFIXES = ["M1", "M2", "M3"]
    private static let SERIES = [
        "INITIAL_BASELINE",
        "RICH_BASELINE",
        "SHARED_D_BASELINE",
        "RICH_DYNAMIC",
    ]
    private static let SERIES_JSON_KEYS = [
        "experimental_smartphone_initial_baseline",
        "experimental_smartphone_rich_baseline",
        "experimental_smartphone_shared_sinbpd_baseline",
        "experimental_smartphone_rich_dynamic_blend",
    ]

    // 0.5 followed motion more strongly offline, but 0.25 was the safer first app default.
    private static let DEFAULT_DYNAMIC_GAIN_MAP = 0.25
    private static let DEFAULT_DYNAMIC_GAIN_PP = 0.25
    private static let ALPHA_MAP = 0.30
    private static let ALPHA_PP = 0.50
    private static let EMPTY = 0.0

    /// Per-series column suffixes, in emission order.
    private static let seriesColumnSuffixes = [
        "_SBP", "_DBP", "_MAP", "_PP", "_MAP_raw", "_PP_raw",
        "_baseline_MAP_raw", "_baseline_PP_raw", "_baseline_MAP", "_baseline_PP",
        "_delta_MAP", "_delta_PP", "_rich_MAP", "_rich_PP",
        "_dynamic_MAP", "_dynamic_PP", "_dynamic_delta_MAP", "_dynamic_delta_PP",
        "_dynamic_gain_MAP", "_dynamic_gain_PP",
        "_initial_baseline_beats", "_baseline_shrinkage", "_output_valid", "_reject_reason",
        "_feature_names", "_summary_source_columns",
        "_baseline_MAP_coefficients", "_baseline_PP_coefficients",
        "_delta_MAP_coefficients", "_delta_PP_coefficients",
        "_baseline_MAP_terms", "_baseline_PP_terms",
        "_delta_MAP_terms", "_delta_PP_terms",
        "_dynamic_MAP_terms", "_dynamic_PP_terms",
    ]

    // MARK: - Row

    public final class Row {
        private var values: [String: Double] = [:]
        private var outputValid: [String: Int] = [:]
        private var rejectReasons: [String: String] = [:]

        public init() {}

        @discardableResult
        public func put(_ column: String, _ value: Double) -> Row {
            values[column] = value.isFinite ? value : 0.0
            return self
        }

        public func get(_ column: String) -> Double {
            guard let value = values[column], value.isFinite else { return 0.0 }
            return value
        }

        @discardableResult
        public func setStatus(_ method: String, _ valid: Int, _ rejectReason: String?) -> Row {
            outputValid[method] = valid
            rejectReasons[method] = CsvFormatUtils.normalizeRejectReason(rejectReason)
            return self
        }

        public func isValid(_ method: String) -> Bool {
            outputValid[method] == 1 && rejectReasons[method] == "ok"
        }

        public func rejectReason(_ method: String) -> String {
            rejectReasons[method] ?? "missing"
        }
    }

    // MARK: - Result / ResultSet

    public struct Result {
        let sbp: Double
        let dbp: Double
        let map: Double
        let pp: Double
        let mapRaw: Double
        let ppRaw: Double
        let baselineMapRaw: Double
        let baselinePpRaw: Double
        let baselineMap: Double
        let baselinePp: Double
        let deltaMap: Double
        let deltaPp: Double
        let richMap: Double
        let richPp: Double
        let dynamicMap: Double
        let dynamicPp: Double
        let dynamicDeltaMap: Double
        let dynamicDeltaPp: Double
        let dynamicGainMap: Double
        let dynamicGainPp: Double
        let initialBaselineBeats: Int
        let baselineShrinkage: Double
        let outputValid: Int
        let rejectReason: String
        let model: AdaptiveModel?
        let baselineMapTerms: [Double]
        let baselinePpTerms: [Double]
        let deltaMapTerms: [Double]
        let deltaPpTerms: [Double]
        let dynamicMapTerms: [Double]
        let dynamicPpTerms: [Double]

        init(
            mapRaw: Double, ppRaw: Double, map: Double, pp: Double,
            baselineMapRaw: Double, baselinePpRaw: Double,
            baselineMap: Double, baselinePp: Double,
            deltaMap: Double, deltaPp: Double,
            richMap: Double, richPp: Double,
            dynamicMap: Double, dynamicPp: Double,
            dynamicDeltaMap: Double, dynamicDeltaPp: Double,
            dynamicGainMap: Double, dynamicGainPp: Double,
            initialBaselineBeats: Int, baselineShrinkage: Double,
            outputValid: Int, rejectReason: String,
            model: AdaptiveModel?,
            baselineMapTerms: [Double], baselinePpTerms: [Double],
            deltaMapTerms: [Double], deltaPpTerms: [Double],
            dynamicMapTerms: [Double], dynamicPpTerms: [Double]
        ) {
            self.mapRaw = mapRaw
            self.ppRaw = ppRaw
            self.map = map
            self.pp = pp
            // Derived exactly as in the Java constructor.
            self.dbp = map - pp / 3.0
            self.sbp = (map - pp / 3.0) + pp
            self.baselineMapRaw = baselineMapRaw
            self.baselinePpRaw = baselinePpRaw
            self.baselineMap = baselineMap
            self.baselinePp = baselinePp
            self.deltaMap = deltaMap
            self.deltaPp = deltaPp
            self.richMap = richMap
            self.richPp = richPp
            self.dynamicMap = dynamicMap
            self.dynamicPp = dynamicPp
            self.dynamicDeltaMap = dynamicDeltaMap
            self.dynamicDeltaPp = dynamicDeltaPp
            self.dynamicGainMap = dynamicGainMap
            self.dynamicGainPp = dynamicGainPp
            self.initialBaselineBeats = initialBaselineBeats
            self.baselineShrinkage = baselineShrinkage
            self.outputValid = outputValid
            self.rejectReason = rejectReason
            self.model = model
            self.baselineMapTerms = baselineMapTerms
            self.baselinePpTerms = baselinePpTerms
            self.deltaMapTerms = deltaMapTerms
            self.deltaPpTerms = deltaPpTerms
            self.dynamicMapTerms = dynamicMapTerms
            self.dynamicPpTerms = dynamicPpTerms
        }

        static func empty() -> Result {
            Result(
                mapRaw: EMPTY, ppRaw: EMPTY, map: EMPTY, pp: EMPTY,
                baselineMapRaw: EMPTY, baselinePpRaw: EMPTY,
                baselineMap: EMPTY, baselinePp: EMPTY,
                deltaMap: EMPTY, deltaPp: EMPTY,
                richMap: EMPTY, richPp: EMPTY,
                dynamicMap: EMPTY, dynamicPp: EMPTY,
                dynamicDeltaMap: EMPTY, dynamicDeltaPp: EMPTY,
                dynamicGainMap: EMPTY, dynamicGainPp: EMPTY,
                initialBaselineBeats: 0, baselineShrinkage: EMPTY,
                outputValid: 0, rejectReason: "missing",
                model: nil,
                baselineMapTerms: [], baselinePpTerms: [],
                deltaMapTerms: [], deltaPpTerms: [],
                dynamicMapTerms: [], dynamicPpTerms: [])
        }
    }

    public final class ResultSet {
        private var results: [String: [Result]] = [:]

        init() {}

        func put(_ series: String, _ method: String, _ seriesResults: [Result]) {
            results[Self.key(series, method)] = seriesResults
        }

        func get(_ series: String, _ method: String, _ index: Int) -> Result {
            guard let seriesResults = results[Self.key(series, method)],
                  index >= 0, index < seriesResults.count else {
                return .empty()
            }
            return seriesResults[index]
        }

        private static func key(_ series: String, _ method: String) -> String { "\(series):\(method)" }
    }

    // MARK: - Models

    public final class AdaptiveModel {
        let method: String
        let featureNames: [String]
        let summarySourceColumns: [String]
        let initialBaselineBeats: Int
        let baselineShrinkage: Double
        let populationMapAnchor: Double
        let populationPpAnchor: Double
        let baselineMap: [Double]
        let baselinePp: [Double]
        let deltaMap: [Double]
        let deltaPp: [Double]
        let columnMajorSummary: Bool

        init?(json: [String: Any], method: String) {
            guard let featureNames = json["feature_names"] as? [String],
                  let summarySourceColumns = json["summary_source_columns"] as? [String],
                  let baselineMap = Self.doubles(json["baseline_MAP"]),
                  let baselinePp = Self.doubles(json["baseline_PP"]),
                  let deltaMap = Self.doubles(json["delta_MAP"]),
                  let deltaPp = Self.doubles(json["delta_PP"]) else {
                return nil
            }
            self.method = method
            self.featureNames = featureNames
            self.summarySourceColumns = summarySourceColumns
            self.initialBaselineBeats = (json["initial_baseline_beats"] as? NSNumber)?.intValue ?? 30
            self.baselineShrinkage = (json["baseline_shrinkage"] as? NSNumber)?.doubleValue ?? 1.0
            self.populationMapAnchor = (json["population_MAP_anchor"] as? NSNumber)?.doubleValue ?? 0.0
            self.populationPpAnchor = (json["population_PP_anchor"] as? NSNumber)?.doubleValue ?? 0.0
            self.baselineMap = baselineMap
            self.baselinePp = baselinePp
            self.deltaMap = deltaMap
            self.deltaPp = deltaPp
            self.columnMajorSummary = baselineMap.count == summarySourceColumns.count * 5 + 1
        }

        static func doubles(_ any: Any?) -> [Double]? {
            guard let array = any as? [Any] else { return nil }
            return array.map { ($0 as? NSNumber)?.doubleValue ?? 0.0 }
        }
    }

    private struct DynamicModel {
        let features: [String]
        let map: [Double]
        let pp: [Double]
        let residualFeatures: [String]
        let residualMap: [Double]
        let residualPp: [Double]

        init(features: [String], map: [Double], pp: [Double],
             residualFeatures: [String] = [], residualMap: [Double] = [], residualPp: [Double] = []) {
            self.features = features
            self.map = map
            self.pp = pp
            self.residualFeatures = residualFeatures
            self.residualMap = residualMap
            self.residualPp = residualPp
        }
    }

    private final class Config {
        var adaptiveModels: [String: AdaptiveModel] = [:]
        var dynamicModels: [String: DynamicModel] = [:]
        var dynamicAnchorBeats = 30
        var dynamicGainMapDefault = DEFAULT_DYNAMIC_GAIN_MAP
        var dynamicGainPpDefault = DEFAULT_DYNAMIC_GAIN_PP
        var dynamicGainMapByMethod: [String: Double] = [:]
        var dynamicGainPpByMethod: [String: Double] = [:]

        func gainMap(_ method: String) -> Double {
            if let g = dynamicGainMapByMethod[method], g.isFinite { return g }
            return dynamicGainMapDefault
        }

        func gainPp(_ method: String) -> Double {
            if let g = dynamicGainPpByMethod[method], g.isFinite { return g }
            return dynamicGainPpDefault
        }
    }

    private struct Summary {
        let summaryFeatures: [Double]
        let anchorFeatures: [Double]
        let n: Int
    }

    private struct RawDynamic {
        let map: Double
        let pp: Double
        let mapTerms: [Double]
        let ppTerms: [Double]
    }

    // MARK: - Compute

    public static func compute(rows: [Row]) -> ResultSet {
        let resultSet = ResultSet()
        guard let config = loadConfig() else {
            for method in METHODS {
                for series in SERIES {
                    resultSet.put(series, method, emptySeries(rows.count))
                }
            }
            return resultSet
        }

        for i in 0..<(SERIES.count - 1) {
            let series = SERIES[i]
            let jsonKey = SERIES_JSON_KEYS[i]
            for method in METHODS {
                let model = config.adaptiveModels["\(jsonKey):\(method)"]
                resultSet.put(series, method, computeAdaptiveSeries(rows, model, method))
            }
        }

        for method in METHODS {
            resultSet.put("RICH_DYNAMIC", method, computeRichDynamicSeries(rows, config, resultSet, method))
        }
        return resultSet
    }

    // MARK: - CSV emission

    public static func appendHeader(_ csv: inout String) {
        var columns: [String] = []
        for prefix in METHOD_PREFIXES {
            for series in SERIES {
                let base = "\(prefix)_\(series)"
                columns.append(contentsOf: seriesColumnSuffixes.map { base + $0 })
            }
        }
        csv += columns.joined(separator: ", ")
    }

    public static func appendValues(_ csv: inout String, _ resultSet: ResultSet, _ rowIndex: Int) {
        var values: [String] = []
        for method in METHODS {
            for series in SERIES {
                let r = resultSet.get(series, method, rowIndex)
                values.append(CsvFormatUtils.fmt("%.2f", r.sbp))
                values.append(CsvFormatUtils.fmt("%.2f", r.dbp))
                values.append(CsvFormatUtils.fmt("%.4f", r.map))
                values.append(CsvFormatUtils.fmt("%.4f", r.pp))
                values.append(CsvFormatUtils.fmt("%.4f", r.mapRaw))
                values.append(CsvFormatUtils.fmt("%.4f", r.ppRaw))
                values.append(CsvFormatUtils.fmt("%.4f", r.baselineMapRaw))
                values.append(CsvFormatUtils.fmt("%.4f", r.baselinePpRaw))
                values.append(CsvFormatUtils.fmt("%.4f", r.baselineMap))
                values.append(CsvFormatUtils.fmt("%.4f", r.baselinePp))
                values.append(CsvFormatUtils.fmt("%.4f", r.deltaMap))
                values.append(CsvFormatUtils.fmt("%.4f", r.deltaPp))
                values.append(CsvFormatUtils.fmt("%.4f", r.richMap))
                values.append(CsvFormatUtils.fmt("%.4f", r.richPp))
                values.append(CsvFormatUtils.fmt("%.4f", r.dynamicMap))
                values.append(CsvFormatUtils.fmt("%.4f", r.dynamicPp))
                values.append(CsvFormatUtils.fmt("%.4f", r.dynamicDeltaMap))
                values.append(CsvFormatUtils.fmt("%.4f", r.dynamicDeltaPp))
                values.append(CsvFormatUtils.fmt("%.4f", r.dynamicGainMap))
                values.append(CsvFormatUtils.fmt("%.4f", r.dynamicGainPp))
                values.append(String(r.initialBaselineBeats))
                values.append(CsvFormatUtils.fmt("%.4f", r.baselineShrinkage))
                values.append(String(r.outputValid))
                values.append(CsvFormatUtils.sanitizeCsvText(r.rejectReason))
                values.append(r.model == nil ? "" : joinNames(r.model!.featureNames))
                values.append(r.model == nil ? "" : joinNames(r.model!.summarySourceColumns))
                values.append(r.model == nil ? "" : CsvFormatUtils.formatValuesSemicolon(r.model!.baselineMap))
                values.append(r.model == nil ? "" : CsvFormatUtils.formatValuesSemicolon(r.model!.baselinePp))
                values.append(r.model == nil ? "" : CsvFormatUtils.formatValuesSemicolon(r.model!.deltaMap))
                values.append(r.model == nil ? "" : CsvFormatUtils.formatValuesSemicolon(r.model!.deltaPp))
                values.append(CsvFormatUtils.formatValuesSemicolon(r.baselineMapTerms))
                values.append(CsvFormatUtils.formatValuesSemicolon(r.baselinePpTerms))
                values.append(CsvFormatUtils.formatValuesSemicolon(r.deltaMapTerms))
                values.append(CsvFormatUtils.formatValuesSemicolon(r.deltaPpTerms))
                values.append(CsvFormatUtils.formatValuesSemicolon(r.dynamicMapTerms))
                values.append(CsvFormatUtils.formatValuesSemicolon(r.dynamicPpTerms))
            }
        }
        csv += values.joined(separator: ", ")
    }

    // MARK: - Series computation

    private static func computeAdaptiveSeries(_ rows: [Row], _ model: AdaptiveModel?, _ method: String) -> [Result] {
        guard let model else { return emptySeries(rows.count) }
        guard let summary = buildSummary(rows, model, method) else { return emptySeries(rows.count) }

        let baselineMapRaw = predict(model.baselineMap, summary.summaryFeatures)
        let baselinePpRaw = predict(model.baselinePp, summary.summaryFeatures)
        let baselineMap = model.populationMapAnchor + model.baselineShrinkage * (baselineMapRaw - model.populationMapAnchor)
        let baselinePp = model.populationPpAnchor + model.baselineShrinkage * (baselinePpRaw - model.populationPpAnchor)
        let baselineMapTerms = linearTerms(model.baselineMap, summary.summaryFeatures)
        let baselinePpTerms = linearTerms(model.baselinePp, summary.summaryFeatures)

        var results: [Result] = []
        results.reserveCapacity(rows.count)
        var lastMap = Double.nan
        var lastPp = Double.nan

        for row in rows {
            if !row.isValid(method) {
                results.append(emptyFor(model, row.rejectReason(method)))
                continue
            }
            let features = featureValues(row, model.featureNames)
            let centered = subtract(features, summary.anchorFeatures)
            let deltaMap = predict(model.deltaMap, centered)
            let deltaPp = predict(model.deltaPp, centered)
            let mapRaw = baselineMap + deltaMap
            let ppRaw = baselinePp + deltaPp
            let map = lastMap.isNaN ? mapRaw : ALPHA_MAP * mapRaw + (1.0 - ALPHA_MAP) * lastMap
            let pp = lastPp.isNaN ? ppRaw : ALPHA_PP * ppRaw + (1.0 - ALPHA_PP) * lastPp
            lastMap = map
            lastPp = pp
            results.append(Result(
                mapRaw: mapRaw, ppRaw: ppRaw, map: map, pp: pp,
                baselineMapRaw: baselineMapRaw, baselinePpRaw: baselinePpRaw,
                baselineMap: baselineMap, baselinePp: baselinePp,
                deltaMap: deltaMap, deltaPp: deltaPp,
                richMap: EMPTY, richPp: EMPTY,
                dynamicMap: EMPTY, dynamicPp: EMPTY,
                dynamicDeltaMap: EMPTY, dynamicDeltaPp: EMPTY,
                dynamicGainMap: EMPTY, dynamicGainPp: EMPTY,
                initialBaselineBeats: summary.n, baselineShrinkage: model.baselineShrinkage,
                outputValid: 1, rejectReason: "ok",
                model: model,
                baselineMapTerms: baselineMapTerms, baselinePpTerms: baselinePpTerms,
                deltaMapTerms: linearTerms(model.deltaMap, centered),
                deltaPpTerms: linearTerms(model.deltaPp, centered),
                dynamicMapTerms: [], dynamicPpTerms: []))
        }
        return results
    }

    private static func computeRichDynamicSeries(
        _ rows: [Row], _ config: Config, _ resultSet: ResultSet, _ method: String
    ) -> [Result] {
        guard let model = config.adaptiveModels["experimental_smartphone_rich_baseline:\(method)"] else {
            return emptySeries(rows.count)
        }

        var richSeries: [Result] = []
        var rawDynamic: [RawDynamic?] = []
        var rawValidMaps: [Double] = []
        var rawValidPps: [Double] = []
        var smoothedValidMaps: [Double] = []
        var smoothedValidPps: [Double] = []

        var lastMap = Double.nan
        var lastPp = Double.nan
        for i in 0..<rows.count {
            let row = rows[i]
            let rich = resultSet.get("RICH_BASELINE", method, i)
            richSeries.append(rich)
            if !row.isValid(method) || rich.outputValid != 1 {
                rawDynamic.append(nil)
                continue
            }
            guard let dynamic = predictDynamic(config, method, row) else {
                rawDynamic.append(nil)
                continue
            }
            rawDynamic.append(dynamic)
            let map = lastMap.isNaN ? dynamic.map : ALPHA_MAP * dynamic.map + (1.0 - ALPHA_MAP) * lastMap
            let pp = lastPp.isNaN ? dynamic.pp : ALPHA_PP * dynamic.pp + (1.0 - ALPHA_PP) * lastPp
            lastMap = map
            lastPp = pp
            rawValidMaps.append(dynamic.map)
            rawValidPps.append(dynamic.pp)
            smoothedValidMaps.append(map)
            smoothedValidPps.append(pp)
        }

        if smoothedValidMaps.isEmpty { return emptySeries(rows.count) }

        let anchorCount = min(max(1, config.dynamicAnchorBeats), smoothedValidMaps.count)
        let dynamicGainMap = config.gainMap(method)
        let dynamicGainPp = config.gainPp(method)
        let rawAnchorMap = median(Array(rawValidMaps.prefix(anchorCount)))
        let rawAnchorPp = median(Array(rawValidPps.prefix(anchorCount)))
        let anchorMap = median(Array(smoothedValidMaps.prefix(anchorCount)))
        let anchorPp = median(Array(smoothedValidPps.prefix(anchorCount)))

        var results: [Result] = []
        results.reserveCapacity(rows.count)
        lastMap = Double.nan
        lastPp = Double.nan
        for i in 0..<rows.count {
            let row = rows[i]
            let rich = richSeries[i]
            let dynamic = rawDynamic[i]
            guard row.isValid(method), rich.outputValid == 1, let dynamic else {
                results.append(emptyFor(model, row.rejectReason(method)))
                continue
            }
            let dynamicMap = lastMap.isNaN ? dynamic.map : ALPHA_MAP * dynamic.map + (1.0 - ALPHA_MAP) * lastMap
            let dynamicPp = lastPp.isNaN ? dynamic.pp : ALPHA_PP * dynamic.pp + (1.0 - ALPHA_PP) * lastPp
            lastMap = dynamicMap
            lastPp = dynamicPp

            let mapRaw = rich.mapRaw + dynamicGainMap * (dynamic.map - rawAnchorMap)
            let ppRaw = rich.ppRaw + dynamicGainPp * (dynamic.pp - rawAnchorPp)
            let map = rich.map + dynamicGainMap * (dynamicMap - anchorMap)
            let pp = rich.pp + dynamicGainPp * (dynamicPp - anchorPp)
            results.append(Result(
                mapRaw: mapRaw, ppRaw: ppRaw, map: map, pp: pp,
                baselineMapRaw: rich.baselineMapRaw, baselinePpRaw: rich.baselinePpRaw,
                baselineMap: rich.baselineMap, baselinePp: rich.baselinePp,
                deltaMap: rich.deltaMap, deltaPp: rich.deltaPp,
                richMap: rich.map, richPp: rich.pp,
                dynamicMap: dynamicMap, dynamicPp: dynamicPp,
                dynamicDeltaMap: dynamicMap - anchorMap, dynamicDeltaPp: dynamicPp - anchorPp,
                dynamicGainMap: dynamicGainMap, dynamicGainPp: dynamicGainPp,
                initialBaselineBeats: rich.initialBaselineBeats, baselineShrinkage: rich.baselineShrinkage,
                outputValid: 1, rejectReason: "ok",
                model: model,
                baselineMapTerms: rich.baselineMapTerms, baselinePpTerms: rich.baselinePpTerms,
                deltaMapTerms: rich.deltaMapTerms, deltaPpTerms: rich.deltaPpTerms,
                dynamicMapTerms: dynamic.mapTerms, dynamicPpTerms: dynamic.ppTerms))
        }
        return results
    }

    private static func predictDynamic(_ config: Config, _ method: String, _ row: Row) -> RawDynamic? {
        if method == "SinBP_D" {
            guard let base = config.dynamicModels["RTBP"],
                  let residual = config.dynamicModels["SinBP_D"] else { return nil }
            let baseFeatures = [
                row.get("M2_A_used"),
                row.get("M2_HR_used"),
                row.get("M2_V2P_relTTP_used"),
                row.get("M2_P2V_relTTP_used"),
            ]
            let residualFeatures = featureValues(row, residual.residualFeatures)
            let mapBaseTerms = linearTerms(base.map, baseFeatures)
            let ppBaseTerms = linearTerms(base.pp, baseFeatures)
            let mapResidualTerms = linearTerms(residual.residualMap, residualFeatures)
            let ppResidualTerms = linearTerms(residual.residualPp, residualFeatures)
            return RawDynamic(
                map: sum(mapBaseTerms) + sum(mapResidualTerms),
                pp: sum(ppBaseTerms) + sum(ppResidualTerms),
                mapTerms: mapBaseTerms + mapResidualTerms,
                ppTerms: ppBaseTerms + ppResidualTerms)
        }

        guard let dynamic = config.dynamicModels[method] else { return nil }
        let features = featureValues(row, dynamic.features)
        let mapTerms = linearTerms(dynamic.map, features)
        let ppTerms = linearTerms(dynamic.pp, features)
        return RawDynamic(map: sum(mapTerms), pp: sum(ppTerms), mapTerms: mapTerms, ppTerms: ppTerms)
    }

    private static func buildSummary(_ rows: [Row], _ model: AdaptiveModel, _ method: String) -> Summary? {
        var initialRows: [Row] = []
        for row in rows where row.isValid(method) {
            initialRows.append(row)
            if initialRows.count >= model.initialBaselineBeats { break }
        }
        if initialRows.isEmpty { return nil }

        let summaryFeatures = model.columnMajorSummary
            ? columnMajorSummary(initialRows, model.summarySourceColumns)
            : statMajorSummary(initialRows, model.summarySourceColumns)
        var anchor = [Double](repeating: 0.0, count: model.featureNames.count)
        for i in 0..<model.featureNames.count {
            anchor[i] = median(valuesFor(initialRows, model.featureNames[i]))
        }
        return Summary(summaryFeatures: summaryFeatures, anchorFeatures: anchor, n: initialRows.count)
    }

    private static func columnMajorSummary(_ rows: [Row], _ columns: [String]) -> [Double] {
        var features = [Double](repeating: 0.0, count: columns.count * 5)
        var cursor = 0
        for column in columns {
            let values = valuesFor(rows, column)
            features[cursor] = median(values); cursor += 1
            features[cursor] = std(values); cursor += 1
            features[cursor] = percentile(values, 10.0); cursor += 1
            features[cursor] = percentile(values, 90.0); cursor += 1
            features[cursor] = values.count >= 2 ? values[values.count - 1] - values[0] : 0.0; cursor += 1
        }
        return features
    }

    private static func statMajorSummary(_ rows: [Row], _ columns: [String]) -> [Double] {
        var features = [Double](repeating: 0.0, count: columns.count * 4)
        var cursor = 0
        for column in columns { features[cursor] = median(valuesFor(rows, column)); cursor += 1 }
        for column in columns { features[cursor] = std(valuesFor(rows, column)); cursor += 1 }
        for column in columns { features[cursor] = percentile(valuesFor(rows, column), 10.0); cursor += 1 }
        for column in columns { features[cursor] = percentile(valuesFor(rows, column), 90.0); cursor += 1 }
        return features
    }

    // MARK: - Config loading

    private static func loadConfig() -> Config? {
        guard let data = loadCoefficientResource(),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return nil
        }
        let config = Config()

        for i in 0..<(SERIES.count - 1) {
            guard let group = root[SERIES_JSON_KEYS[i]] as? [String: Any] else { return nil }
            for method in METHODS {
                guard let methodJson = group[method] as? [String: Any],
                      let model = AdaptiveModel(json: methodJson, method: method) else { return nil }
                config.adaptiveModels["\(SERIES_JSON_KEYS[i]):\(method)"] = model
            }
        }

        guard let models = root["models"] as? [String: Any] else { return nil }

        guard let rtbp = models["RTBP"] as? [String: Any],
              let rtbpFeatures = rtbp["features"] as? [String],
              let rtbpMap = AdaptiveModel.doubles(rtbp["MAP"]),
              let rtbpPp = AdaptiveModel.doubles(rtbp["PP"]) else { return nil }
        config.dynamicModels["RTBP"] = DynamicModel(features: rtbpFeatures, map: rtbpMap, pp: rtbpPp)

        guard let sinD = models["SinBP_D"] as? [String: Any],
              let sinDResidualFeatures = sinD["residual_features"] as? [String],
              let sinDResidualMap = AdaptiveModel.doubles(sinD["residual_MAP"]),
              let sinDResidualPp = AdaptiveModel.doubles(sinD["residual_PP"]) else { return nil }
        config.dynamicModels["SinBP_D"] = DynamicModel(
            features: [], map: [], pp: [],
            residualFeatures: sinDResidualFeatures, residualMap: sinDResidualMap, residualPp: sinDResidualPp)

        guard let sinM = models["SinBP_M"] as? [String: Any],
              let sinMFeatures = sinM["features"] as? [String],
              let sinMMap = AdaptiveModel.doubles(sinM["MAP"]),
              let sinMPp = AdaptiveModel.doubles(sinM["PP"]) else { return nil }
        config.dynamicModels["SinBP_M"] = DynamicModel(features: sinMFeatures, map: sinMMap, pp: sinMPp)

        if let blend = root["experimental_smartphone_rich_dynamic_blend"] as? [String: Any] {
            if let anchor = (blend["dynamic_anchor_beats"] as? NSNumber)?.intValue {
                config.dynamicAnchorBeats = max(1, anchor)
            }
            if let gain = (blend["dynamic_gain_MAP"] as? NSNumber)?.doubleValue, gain.isFinite {
                config.dynamicGainMapDefault = gain
            }
            if let gain = (blend["dynamic_gain_PP"] as? NSNumber)?.doubleValue, gain.isFinite {
                config.dynamicGainPpDefault = gain
            }
            readMethodGainOverrides(blend["dynamic_gain_MAP_by_method"] as? [String: Any],
                                    &config.dynamicGainMapByMethod, config.dynamicGainMapDefault)
            readMethodGainOverrides(blend["dynamic_gain_PP_by_method"] as? [String: Any],
                                    &config.dynamicGainPpByMethod, config.dynamicGainPpDefault)
        }
        return config
    }

    private static func readMethodGainOverrides(
        _ json: [String: Any]?, _ out: inout [String: Double], _ fallback: Double
    ) {
        guard let json else { return }
        for method in METHODS {
            guard json[method] != nil else { continue }
            let value = (json[method] as? NSNumber)?.doubleValue ?? fallback
            out[method] = value.isFinite ? value : fallback
        }
    }

    /// iOS equivalent of `context.getResources().openRawResource(R.raw.realtime_bp_coefficients)`.
    private static func loadCoefficientResource() -> Data? {
        let candidates: [Bundle] = [Bundle.main, Bundle(for: BundleToken.self)]
        for bundle in candidates {
            if let url = bundle.url(forResource: "realtime_bp_coefficients", withExtension: "json"),
               let data = try? Data(contentsOf: url) {
                return data
            }
        }
        return nil
    }

    private final class BundleToken {}

    // MARK: - Helpers

    private static func emptySeries(_ size: Int) -> [Result] {
        [Result](repeating: .empty(), count: max(0, size))
    }

    private static func emptyFor(_ model: AdaptiveModel?, _ reason: String) -> Result {
        Result(
            mapRaw: EMPTY, ppRaw: EMPTY, map: EMPTY, pp: EMPTY,
            baselineMapRaw: EMPTY, baselinePpRaw: EMPTY,
            baselineMap: EMPTY, baselinePp: EMPTY,
            deltaMap: EMPTY, deltaPp: EMPTY,
            richMap: EMPTY, richPp: EMPTY,
            dynamicMap: EMPTY, dynamicPp: EMPTY,
            dynamicDeltaMap: EMPTY, dynamicDeltaPp: EMPTY,
            dynamicGainMap: EMPTY, dynamicGainPp: EMPTY,
            initialBaselineBeats: 0,
            baselineShrinkage: model == nil ? EMPTY : model!.baselineShrinkage,
            outputValid: 0,
            rejectReason: CsvFormatUtils.normalizeRejectReason(reason),
            model: model,
            baselineMapTerms: [], baselinePpTerms: [],
            deltaMapTerms: [], deltaPpTerms: [],
            dynamicMapTerms: [], dynamicPpTerms: [])
    }

    private static func featureValues(_ row: Row, _ names: [String]) -> [Double] {
        names.map { row.get($0) }
    }

    private static func valuesFor(_ rows: [Row], _ column: String) -> [Double] {
        rows.map { $0.get(column) }.filter { $0.isFinite }
    }

    private static func predict(_ coefficients: [Double], _ features: [Double]) -> Double {
        var value = coefficients.isEmpty ? 0.0 : coefficients[0]
        var i = 1
        while i < coefficients.count && i - 1 < features.count {
            value += coefficients[i] * features[i - 1]
            i += 1
        }
        return value
    }

    private static func linearTerms(_ coefficients: [Double], _ features: [Double]) -> [Double] {
        var terms = [Double](repeating: 0.0, count: coefficients.count)
        guard !coefficients.isEmpty else { return terms }
        terms[0] = coefficients[0]
        var i = 1
        while i < coefficients.count && i - 1 < features.count {
            terms[i] = coefficients[i] * features[i - 1]
            i += 1
        }
        return terms
    }

    private static func subtract(_ values: [Double], _ anchor: [Double]) -> [Double] {
        var centered = [Double](repeating: 0.0, count: values.count)
        for i in 0..<values.count {
            centered[i] = values[i] - (i < anchor.count ? anchor[i] : 0.0)
        }
        return centered
    }

    private static func sum(_ values: [Double]) -> Double {
        values.reduce(0.0, +)
    }

    private static func median(_ values: [Double]) -> Double {
        percentile(values, 50.0)
    }

    private static func std(_ values: [Double]) -> Double {
        if values.isEmpty { return 0.0 }
        let mean = values.reduce(0.0, +) / Double(values.count)
        var sumSquares = 0.0
        for value in values {
            let diff = value - mean
            sumSquares += diff * diff
        }
        return sqrt(sumSquares / Double(values.count))
    }

    /// Linear-interpolated percentile, matching the Java implementation exactly.
    private static func percentile(_ values: [Double], _ percentile: Double) -> Double {
        if values.isEmpty { return 0.0 }
        let sorted = values.sorted()
        if sorted.count == 1 { return sorted[0] }
        let position = (percentile / 100.0) * Double(sorted.count - 1)
        let lower = Int(floor(position))
        let upper = Int(ceil(position))
        if lower == upper { return sorted[lower] }
        let weight = position - Double(lower)
        return sorted[lower] * (1.0 - weight) + sorted[upper] * weight
    }

    private static func joinNames(_ names: [String]) -> String {
        CsvFormatUtils.sanitizeCsvText(names.joined(separator: ";"))
    }
}
