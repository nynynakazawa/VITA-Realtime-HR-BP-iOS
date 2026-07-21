import UIKit

/// Real-time waveform chart, ported from the MPAndroidChart `LineChart` configured in
/// `GreenValueAnalyzer` (Android):
///   - measured series  : label "実測波形",              color #78CCCC, line width 2
///   - ideal curve      : label "理想曲線(非対称sin)",   color #FF6B6B, line width 2
///   - rolling window of the newest points, x re-indexed on drop (scrolling)
///   - Y axis auto-ranged from the visible measured data with a ±10 margin
///     (initial range 0...255), white tick labels, white legend text.
///
/// Deliberately imperative: `append(measured:)` is called at ~30 fps from the camera
/// pipeline, so the hot path only mutates preallocated storage and calls
/// `setNeedsDisplay()`. `draw(_:)` strokes straight into the CGContext without building
/// intermediate `CGPath`/array objects.
final class WaveformChartView: UIView {

    // MARK: Constants (verbatim from the Android chart setup)

    /// Android: `if (entries.size() > 100) entries.remove(0)`.
    private static let maxVisiblePoints = 100
    /// Android: `float margin = 10f;`
    private static let yMargin: CGFloat = 10
    private static let initialYMin: CGFloat = 0
    private static let initialYMax: CGFloat = 255
    /// Android: `x.setTextSize(14f)` / `y.setTextSize(14f)`
    private static let axisTextSize: CGFloat = 14

    private static let measuredColor = UIColor(hexRGB: 0x78CCCC)
    private static let idealColor = UIColor(hexRGB: 0xFF6B6B)
    private static let measuredLabel = "実測波形"
    private static let idealLabel = "理想曲線(非対称sin)"

    private static let plotInsets = UIEdgeInsets(top: 28, left: 52, bottom: 26, right: 10)
    private static let yTickCount = 5
    private static let xTickCount = 5

    // MARK: Storage (preallocated; no per-frame allocation)

    private var measured = [Double]()
    /// Ideal-curve sample per measured index. `NaN` = no ideal value at that index.
    private var ideal = [Double]()
    /// Newest one-beat ideal waveform. Android keeps `lastIdealWaveform` and cycles a
    /// cursor over it so the ideal series keeps flowing with the chart between beats.
    private var idealTemplate = [Double]()
    private var idealTemplateCursor = 0

    /// Visible measured range, exposed so the owner can feed
    /// `SinBPDistortion.updateScaledCurveRange(...)` with the on-screen scale.
    private(set) var visibleMeasuredMin: Double = 0
    private(set) var visibleMeasuredMax: Double = 255

    private var yMin: CGFloat = WaveformChartView.initialYMin
    private var yMax: CGFloat = WaveformChartView.initialYMax

    // Cached drawing attributes (avoid rebuilding dictionaries every frame).
    private let axisTextAttributes: [NSAttributedString.Key: Any]
    private let measuredLegendAttributes: [NSAttributedString.Key: Any]
    private let idealLegendAttributes: [NSAttributedString.Key: Any]

    // MARK: Init

    override init(frame: CGRect) {
        let axisFont = UIFont.systemFont(ofSize: WaveformChartView.axisTextSize)
        let legendFont = UIFont.systemFont(ofSize: 12)
        axisTextAttributes = [.font: axisFont, .foregroundColor: UIColor.white]
        // Android: `chart.getLegend().setTextColor(Color.WHITE)`
        measuredLegendAttributes = [.font: legendFont, .foregroundColor: UIColor.white]
        idealLegendAttributes = [.font: legendFont, .foregroundColor: UIColor.white]
        super.init(frame: frame)
        measured.reserveCapacity(WaveformChartView.maxVisiblePoints + 1)
        ideal.reserveCapacity(WaveformChartView.maxVisiblePoints + 1)
        backgroundColor = .clear
        isOpaque = false
        contentMode = .redraw
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: Public API

    /// Appends one measured sample, dropping the oldest when the window is full.
    func append(measured value: Double) {
        if measured.count >= WaveformChartView.maxVisiblePoints {
            measured.removeFirst()
            if !ideal.isEmpty { ideal.removeFirst() }
        }
        measured.append(value)

        // Keep the ideal series index-aligned with the measured series, cycling the
        // newest one-beat template (Android `lastIdealWaveform` + cursor).
        while ideal.count < measured.count {
            if idealTemplate.isEmpty {
                ideal.append(Double.nan)
            } else {
                ideal.append(idealTemplate[idealTemplateCursor])
                idealTemplateCursor = (idealTemplateCursor + 1) % idealTemplate.count
            }
        }

        recomputeYRange()
        setNeedsDisplay()
    }

    /// Installs the newest one-beat ideal waveform. Values are consumed cyclically as
    /// new measured samples arrive, so the curve scrolls together with the waveform.
    func setIdealCurve(_ values: [Double]) {
        idealTemplate = values
        idealTemplateCursor = 0
        guard !values.isEmpty else { return }
        // Backfill the tail of the visible window with the fresh beat so the new curve
        // becomes visible immediately instead of only from the next sample onwards.
        let overlap = Swift.min(values.count, ideal.count)
        if overlap > 0 {
            for offset in 0..<overlap {
                ideal[ideal.count - overlap + offset] = values[offset]
            }
            idealTemplateCursor = overlap % values.count
        }
        setNeedsDisplay()
    }

    func clear() {
        measured.removeAll(keepingCapacity: true)
        ideal.removeAll(keepingCapacity: true)
        idealTemplate.removeAll(keepingCapacity: true)
        idealTemplateCursor = 0
        yMin = WaveformChartView.initialYMin
        yMax = WaveformChartView.initialYMax
        visibleMeasuredMin = 0
        visibleMeasuredMax = 255
        setNeedsDisplay()
    }

    // MARK: Range

    private func recomputeYRange() {
        guard !measured.isEmpty else {
            yMin = WaveformChartView.initialYMin
            yMax = WaveformChartView.initialYMax
            return
        }
        var minValue = Double.greatestFiniteMagnitude
        var maxValue = -Double.greatestFiniteMagnitude
        for value in measured where value.isFinite {
            if value < minValue { minValue = value }
            if value > maxValue { maxValue = value }
        }
        guard minValue <= maxValue else { return }
        visibleMeasuredMin = minValue
        visibleMeasuredMax = maxValue
        // Android: yAxis.setAxisMinimum(minY - margin); setAxisMaximum(maxY + margin)
        yMin = CGFloat(minValue) - WaveformChartView.yMargin
        yMax = CGFloat(maxValue) + WaveformChartView.yMargin
        if yMax - yMin < 1 { yMax = yMin + 1 }
    }

    // MARK: Drawing

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let insets = WaveformChartView.plotInsets
        let plot = CGRect(x: insets.left,
                          y: insets.top,
                          width: Swift.max(1, bounds.width - insets.left - insets.right),
                          height: Swift.max(1, bounds.height - insets.top - insets.bottom))

        drawAxes(in: ctx, plot: plot)
        drawLegend(in: plot)

        guard measured.count >= 2 else { return }

        let stepX = plot.width / CGFloat(WaveformChartView.maxVisiblePoints - 1)
        let span = yMax - yMin

        stroke(series: measured, in: ctx, plot: plot, stepX: stepX, span: span,
               color: WaveformChartView.measuredColor)
        if !ideal.isEmpty {
            stroke(series: ideal, in: ctx, plot: plot, stepX: stepX, span: span,
                   color: WaveformChartView.idealColor)
        }
    }

    /// Strokes a series, breaking the line wherever a sample is non-finite (NaN gaps in
    /// the ideal curve must not be connected across).
    private func stroke(series: [Double],
                        in ctx: CGContext,
                        plot: CGRect,
                        stepX: CGFloat,
                        span: CGFloat,
                        color: UIColor) {
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(2) // Android: setLineWidth(2)
        ctx.setLineJoin(.round)
        ctx.beginPath()

        var penDown = false
        for index in 0..<series.count {
            let value = series[index]
            guard value.isFinite else {
                penDown = false
                continue
            }
            let x = plot.minX + CGFloat(index) * stepX
            let normalized = (CGFloat(value) - yMin) / span
            let y = plot.maxY - normalized * plot.height
            let point = CGPoint(x: x, y: y)
            if penDown {
                ctx.addLine(to: point)
            } else {
                ctx.move(to: point)
                penDown = true
            }
        }
        ctx.strokePath()
    }

    private func drawAxes(in ctx: CGContext, plot: CGRect) {
        // Axis lines (Android: setDrawAxisLine(true), grid lines disabled).
        ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.6).cgColor)
        ctx.setLineWidth(1)
        ctx.beginPath()
        ctx.move(to: CGPoint(x: plot.minX, y: plot.minY))
        ctx.addLine(to: CGPoint(x: plot.minX, y: plot.maxY))
        ctx.addLine(to: CGPoint(x: plot.maxX, y: plot.maxY))
        ctx.strokePath()

        // Y tick labels, white.
        let tickCount = WaveformChartView.yTickCount
        for tick in 0..<tickCount {
            let ratio = CGFloat(tick) / CGFloat(tickCount - 1)
            let value = yMin + (yMax - yMin) * ratio
            let y = plot.maxY - ratio * plot.height
            let text = String(format: "%.0f", value) as NSString
            let size = text.size(withAttributes: axisTextAttributes)
            text.draw(at: CGPoint(x: Swift.max(0, plot.minX - size.width - 4),
                                  y: y - size.height / 2),
                      withAttributes: axisTextAttributes)
        }

        // X tick labels: sample index within the rolling window.
        for tick in 0..<WaveformChartView.xTickCount {
            let ratio = CGFloat(tick) / CGFloat(WaveformChartView.xTickCount - 1)
            let index = Int(ratio * CGFloat(WaveformChartView.maxVisiblePoints - 1))
            let x = plot.minX + ratio * plot.width
            let text = "\(index)" as NSString
            let size = text.size(withAttributes: axisTextAttributes)
            text.draw(at: CGPoint(x: x - size.width / 2, y: plot.maxY + 4),
                      withAttributes: axisTextAttributes)
        }
    }

    private func drawLegend(in plot: CGRect) {
        let measuredText = WaveformChartView.measuredLabel as NSString
        let idealText = WaveformChartView.idealLabel as NSString
        let measuredSize = measuredText.size(withAttributes: measuredLegendAttributes)
        let idealSize = idealText.size(withAttributes: idealLegendAttributes)

        let swatch: CGFloat = 12
        let gap: CGFloat = 6
        let spacing: CGFloat = 16
        let totalWidth = swatch + gap + measuredSize.width + spacing + swatch + gap + idealSize.width
        var x = plot.midX - totalWidth / 2
        let y = Swift.max(0, plot.minY - Swift.max(measuredSize.height, idealSize.height) - 6)

        guard let ctx = UIGraphicsGetCurrentContext() else { return }

        ctx.setFillColor(WaveformChartView.measuredColor.cgColor)
        ctx.fill(CGRect(x: x, y: y + measuredSize.height / 2 - 1, width: swatch, height: 2))
        x += swatch + gap
        measuredText.draw(at: CGPoint(x: x, y: y), withAttributes: measuredLegendAttributes)
        x += measuredSize.width + spacing

        ctx.setFillColor(WaveformChartView.idealColor.cgColor)
        ctx.fill(CGRect(x: x, y: y + idealSize.height / 2 - 1, width: swatch, height: 2))
        x += swatch + gap
        idealText.draw(at: CGPoint(x: x, y: y), withAttributes: idealLegendAttributes)
    }
}
