import AVFoundation
import UIKit

/// Port of `MainActivity` + `activity_main.xml`.
///
/// Layout is reproduced top-to-bottom inside a vertical scroll view on the `#1e3333`
/// background, with the landing-zone guidance overlay pinned above the scroll view near
/// the front-camera cut-out (Android put it in a `FrameLayout` with `translationZ`).
///
/// Real-time surfaces (waveform chart, the 30 fps value table) are updated imperatively
/// from the analyzer callbacks; everything static is built once in `viewDidLoad`.
final class MainViewController: UIViewController {

    // MARK: Colors (verbatim from activity_main.xml / MainActivity.java)

    private enum Palette {
        static let background = UIColor(hexRGB: 0x1E3333)
        static let accent = UIColor(hexRGB: 0x78CCCC)
        static let panelFill = UIColor(hexRGB: 0x163C3C)          // bg_phase_panel solid
        static let panelStroke = UIColor(hexRGB: 0x2B6A66)        // bg_phase_panel stroke
        static let phaseText = UIColor(hexRGB: 0xD8FFF2)
        static let qualityText = UIColor(hexRGB: 0xBDE6D8)
        static let qualityGood = UIColor(hexRGB: 0x2EE6A6)
        static let qualityBad = UIColor(hexRGB: 0xFF7A7A)
        static let sinDistortion = UIColor(hexRGB: 0xFF9966)
        static let sinModel = UIColor(hexRGB: 0x99FF99)
        static let sensorTableFill = UIColor(hexARGB: 0x1A78CCCC)
        static let testOnText = UIColor(hexRGB: 0x101F1C)
    }

    private enum Strings {
        static let title = "VITA (Realtime-HR/BP)"
        static let selectProcessingMode = "Select Processing Mode："
        static let fileNamePlaceholder = "Enter FileName"
        static let defaultPhaseStatus = "指でカメラを軽く覆ってください（押さない）"
        static let defaultQualityStatus = "品質ゲート待機中"
        static let calibrating = "キャリブレーション中"
        static let recordingTitle = "記録中…"
        static let recordingFinished = "記録を終了しました"
        static let missing = "--"
    }

    /// MainActivity: `MODE_1 = 1`; `mode` stays `-1` until the user picks one.
    private static let mode1 = 1

    /// GreenValueAnalyzer `DEFAULT_SIN_PHASE_OFFSET`: peak confirmation needs a few
    /// look-ahead frames (see `SinBPDistortion.detectPeak`), so the ideal curve is sampled
    /// this many relative-position units ahead to keep it visually aligned with the
    /// measured waveform instead of trailing behind it.
    private static let sinPhaseOffset = 0.25

    // MARK: Public hooks for the integrator

    /// Fired on the main thread after a timed recording completes (CSV export hook).
    var onRecordingFinished: (() -> Void)?
    /// Fired on the main thread when the user picks a mode (biofeedback hook).
    var onModeSelected: ((Int) -> Void)?

    // MARK: Pipeline

    private let analyzer = GreenValueAnalyzer()
    private let cameraController = CameraController()
    private let bpEstimator = RealtimeBP()
    private let sinBPDistortion = SinBPDistortion()
    private let sinBPModel = SinBPModel()

    // MARK: State

    private var mode = -1
    private var isRecording = false
    private var testModeActive = false
    private var countdownTimer: Timer?
    private var recordingAlert: UIAlertController?
    private var remainingSeconds = 0
    private var lastIdealCurveEndTime: Int64 = 0
    private var currentOutputBaseName = "session"

    // MARK: Views

    private let scrollView = UIScrollView()
    private let contentStack = UIStackView()

    private let logicSelector = UISegmentedControl(items: ["Logic1", "Logic2"])
    private let fileNameField = UITextField()
    private let modeLabel = UILabel()

    private let phaseStatusLabel = UILabel()
    private let signalQualityIndicator = UIView()
    private let testButton = UIButton(type: .system)
    private let qualityStatusLabel = UILabel()

    private let chartView = WaveformChartView(frame: .zero)
    private let calibrationLabel = UILabel()

    // Value table (9 rows × 2 columns)
    private let greenValueLabel = UILabel()
    private let bpmSdLabel = UILabel()
    private let ibiLabel = UILabel()
    private let heartRateLabel = UILabel()
    private let smoothedIbiLabel = UILabel()
    private let smoothedHrLabel = UILabel()
    private let sbpLabel = UILabel()
    private let dbpLabel = UILabel()
    private let sbpAvgLabel = UILabel()
    private let dbpAvgLabel = UILabel()
    private let sinSbpLabel = UILabel()
    private let sinDbpLabel = UILabel()
    private let sinSbpAvgLabel = UILabel()
    private let sinDbpAvgLabel = UILabel()
    private let sinSbpModelLabel = UILabel()
    private let sinDbpModelLabel = UILabel()
    private let sinSbpAvgModelLabel = UILabel()
    private let sinDbpAvgModelLabel = UILabel()

    // Sensor info table
    private let fNumberLabel = UILabel()
    private let isoLabel = UILabel()
    private let exposureLabel = UILabel()
    private let awbGainLabel = UILabel()
    private let whiteBalanceLabel = UILabel()
    private let focusLabel = UILabel()
    private let apertureLabel = UILabel()
    private let sensorSensitivityLabel = UILabel()
    private let fpsLabel = UILabel()
    private let yMeanLabel = UILabel()
    private let uMeanLabel = UILabel()
    private let vMeanLabel = UILabel()
    private let contactAreaLabel = UILabel()
    private let touchPressureLabel = UILabel()
    private let touchCenterLabel = UILabel()
    private let touchAxisLabel = UILabel()
    private let touchValidLabel = UILabel()
    private let phaseInfoLabel = UILabel()
    private let imuHzLabel = UILabel()
    private let greenInfoLabel = UILabel()
    private let imuVibLabel = UILabel()

    private let landingZoneOverlay = LandingZoneOverlayView()

    // Anchors used for the Android `layout_marginTop` values between top-level blocks.
    private var headerRow: UIView?
    private var logicRow: UIView?
    private var fileNameRow: UIView?
    private var guideCard: UIView?
    private var calibrationRow: UIView?
    private var valueTable: UIView?
    private var buttonRow: UIView?

    // MARK: Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Palette.background

        buildUI()
        // MainActivity.setMaxBrightness(): layoutParams.screenBrightness = 1.0f
        UIScreen.main.brightness = 1.0
        UIApplication.shared.isIdleTimerDisabled = true

        wireAnalyzer()
        wireEstimators()
        requestCameraPermission()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // MainActivity.onResume(): setMaxBrightness()
        UIScreen.main.brightness = 1.0
    }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .portrait }
    override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation { .portrait }

    deinit {
        countdownTimer?.invalidate()
    }

    // MARK: UI construction

    private func buildUI() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.alwaysBounceVertical = true
        scrollView.keyboardDismissMode = .onDrag
        view.addSubview(scrollView)

        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.axis = .vertical
        contentStack.alignment = .fill
        contentStack.spacing = 0
        scrollView.addSubview(contentStack)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),

            // ConstraintLayout padding: start/end 16dp, top 56dp (reduced from 96dp; just
            // enough to clear the landing-zone overlay's illumination strip), bottom 28dp
            contentStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 56),
            contentStack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 16),
            contentStack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -16),
            contentStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -28),
            contentStack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -32)
        ])

        addHeader()
        addLogicRow()
        addFileNameRow()
        addOscillometricGuideCard()
        addChart()
        addCalibrationLabel()
        addValueTable()
        addActionButtons()
        addSensorInfoTable()
        addLandingZoneOverlay()
    }

    private func addHeader() {
        // App icon: `@mipmap/ic_launcher_foreground` at 70x70dp, using the app's own
        // AppIcon asset. This project builds Info.plist manually (GENERATE_INFOPLIST_FILE
        // = NO), so Xcode only merges the legacy `CFBundleIcons.CFBundlePrimaryIcon.
        // CFBundleIconFiles` entry, not the top-level `CFBundleIconName` convenience key.
        let icon = UIImageView()
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.contentMode = .scaleAspectFit
        icon.layer.cornerRadius = 12
        icon.layer.masksToBounds = true
        if let icons = Bundle.main.infoDictionary?["CFBundleIcons"] as? [String: Any],
           let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
           let files = primary["CFBundleIconFiles"] as? [String],
           let iconFile = files.last {
            icon.image = UIImage(named: iconFile)
        }
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 70),
            icon.heightAnchor.constraint(equalToConstant: 70)
        ])

        let title = UILabel()
        title.text = Strings.title
        title.textColor = Palette.accent
        title.font = .systemFont(ofSize: 30)

        let row = UIStackView(arrangedSubviews: [icon, title])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 8 // appTitle layout_marginStart="8dp"
        row.translatesAutoresizingMaskIntoConstraints = false

        // Wrap in a full-width container so `row` can hug its content and sit centred,
        // instead of stretching edge-to-edge like a directly arranged stack subview would.
        let container = UIView()
        container.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: container.topAnchor),
            row.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            row.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            row.leadingAnchor.constraint(greaterThanOrEqualTo: container.leadingAnchor),
            row.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor)
        ])

        contentStack.addArrangedSubview(container)
        headerRow = container
    }

    private func addLogicRow() {
        let label = UILabel()
        label.text = Strings.selectProcessingMode
        label.textColor = Palette.accent
        label.font = .systemFont(ofSize: 20)
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.7
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)

        logicSelector.selectedSegmentIndex = 0
        logicSelector.selectedSegmentTintColor = Palette.accent
        logicSelector.setTitleTextAttributes([.foregroundColor: Palette.accent], for: .normal)
        logicSelector.setTitleTextAttributes([.foregroundColor: Palette.background], for: .selected)
        logicSelector.addTarget(self, action: #selector(logicSelectionChanged), for: .valueChanged)
        logicSelector.setContentHuggingPriority(.required, for: .horizontal)
        logicSelector.setContentCompressionResistancePriority(.required, for: .horizontal)

        let row = UIStackView(arrangedSubviews: [label, logicSelector])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 8

        contentStack.addArrangedSubview(row)
        logicRow = row
        if let header = headerRow {
            contentStack.setCustomSpacing(18, after: header) // labelMode layout_marginTop="18dp"
        }
    }

    private func addFileNameRow() {
        fileNameField.textColor = Palette.accent
        fileNameField.font = .systemFont(ofSize: 20)
        fileNameField.borderStyle = .roundedRect
        fileNameField.backgroundColor = Palette.panelFill
        fileNameField.autocorrectionType = .no
        fileNameField.autocapitalizationType = .none
        fileNameField.attributedPlaceholder = NSAttributedString(
            string: Strings.fileNamePlaceholder,
            attributes: [.foregroundColor: Palette.accent.withAlphaComponent(0.5)])

        modeLabel.text = "mode : \(mode)"
        modeLabel.textColor = Palette.accent
        modeLabel.font = .systemFont(ofSize: 20)
        modeLabel.setContentHuggingPriority(.required, for: .horizontal)
        modeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let row = UIStackView(arrangedSubviews: [fileNameField, modeLabel])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 8

        contentStack.addArrangedSubview(row)
        fileNameRow = row
    }

    private func addOscillometricGuideCard() {
        let card = UIView()
        card.backgroundColor = Palette.panelFill
        card.layer.cornerRadius = 8
        card.layer.borderWidth = 1
        card.layer.borderColor = Palette.panelStroke.cgColor

        phaseStatusLabel.text = Strings.defaultPhaseStatus
        phaseStatusLabel.textColor = Palette.phaseText
        phaseStatusLabel.font = .boldSystemFont(ofSize: 21)
        phaseStatusLabel.numberOfLines = 0

        signalQualityIndicator.translatesAutoresizingMaskIntoConstraints = false
        // bg_signal_quality_indicator: 12x12 oval, solid #FF7A7A until quality passes.
        signalQualityIndicator.backgroundColor = Palette.qualityBad
        signalQualityIndicator.layer.cornerRadius = 6
        NSLayoutConstraint.activate([
            signalQualityIndicator.widthAnchor.constraint(equalToConstant: 12),
            signalQualityIndicator.heightAnchor.constraint(equalToConstant: 12)
        ])

        testButton.translatesAutoresizingMaskIntoConstraints = false
        styleOutlinedButton(testButton, title: "TEST", fontSize: 11)
        testButton.addTarget(self, action: #selector(toggleTestMode), for: .touchUpInside)
        NSLayoutConstraint.activate([
            testButton.heightAnchor.constraint(equalToConstant: 36),
            testButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 52)
        ])
        testButton.setContentHuggingPriority(.required, for: .horizontal)
        testButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        let topRow = UIStackView(arrangedSubviews: [phaseStatusLabel, signalQualityIndicator, testButton])
        topRow.axis = .horizontal
        topRow.alignment = .center
        topRow.spacing = 8 // test button layout_marginStart="8dp"
        topRow.setCustomSpacing(12, after: phaseStatusLabel) // indicator layout_marginStart="12dp"

        qualityStatusLabel.text = Strings.defaultQualityStatus
        qualityStatusLabel.textColor = Palette.qualityText
        qualityStatusLabel.font = .systemFont(ofSize: 14)
        qualityStatusLabel.numberOfLines = 3 // android:maxLines="3"

        let cardStack = UIStackView(arrangedSubviews: [topRow, qualityStatusLabel])
        cardStack.axis = .vertical
        cardStack.spacing = 8 // tvQualityStatus layout_marginTop="8dp"
        cardStack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(cardStack)
        NSLayoutConstraint.activate([
            cardStack.topAnchor.constraint(equalTo: card.topAnchor, constant: 12),
            cardStack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
            cardStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14),
            cardStack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -14)
        ])

        contentStack.addArrangedSubview(card)
        guideCard = card
        if let fileRow = fileNameRow {
            contentStack.setCustomSpacing(16, after: fileRow) // card layout_marginTop="16dp"
        }
    }

    private func addChart() {
        chartView.translatesAutoresizingMaskIntoConstraints = false
        chartView.heightAnchor.constraint(equalToConstant: 350).isActive = true // layout_height="350dp"
        contentStack.addArrangedSubview(chartView)
        if let card = guideCard {
            contentStack.setCustomSpacing(16, after: card) // lineChart layout_marginTop="16dp"
        }
    }

    private func addCalibrationLabel() {
        calibrationLabel.text = Strings.calibrating
        calibrationLabel.textColor = Palette.accent
        calibrationLabel.font = .systemFont(ofSize: 20)

        let row = UIStackView(arrangedSubviews: [calibrationLabel, UIView()])
        row.axis = .horizontal

        contentStack.addArrangedSubview(row)
        calibrationRow = row
        contentStack.setCustomSpacing(30, after: chartView) // NowTextMessage layout_marginTop="30dp"
    }

    private func addValueTable() {
        let rows: [(UILabel, String, UILabel, String, UIColor)] = [
            (greenValueLabel, "Green : ", bpmSdLabel, "BPM SD : ", Palette.accent),
            (ibiLabel, "IBI : ", heartRateLabel, "HeartRate : ", Palette.accent),
            (smoothedIbiLabel, "IBI(Smooth) : ", smoothedHrLabel, "HR(Smooth) : ", Palette.accent),
            (sbpLabel, "SBP : --", dbpLabel, "DBP : --", Palette.accent),
            (sbpAvgLabel, "SBP(Average) : --", dbpAvgLabel, "DBP(Average) : --", Palette.accent),
            (sinSbpLabel, "SinSBP(D) : --", sinDbpLabel, "SinDBP(D) : --", Palette.sinDistortion),
            (sinSbpAvgLabel, "SinSBP(D)(Avg) : --", sinDbpAvgLabel, "SinDBP(D)(Avg) : --", Palette.sinDistortion),
            (sinSbpModelLabel, "SinSBP(M) : --", sinDbpModelLabel, "SinDBP(M) : --", Palette.sinModel),
            (sinSbpAvgModelLabel, "SinSBP(M)(Avg) : --", sinDbpAvgModelLabel, "SinDBP(M)(Avg) : --", Palette.sinModel)
        ]

        let table = UIStackView()
        table.axis = .vertical
        table.spacing = 0

        for (index, row) in rows.enumerated() {
            let (left, leftText, right, rightText, color) = row
            configureTableLabel(left, text: leftText, color: color, fontSize: 20)
            configureTableLabel(right, text: rightText, color: color, fontSize: 20)

            let rowStack = UIStackView(arrangedSubviews: [left, right])
            rowStack.axis = .horizontal
            rowStack.distribution = .fillEqually
            rowStack.alignment = .center // TableRow android:gravity="center"
            rowStack.isLayoutMarginsRelativeArrangement = true
            rowStack.layoutMargins = UIEdgeInsets(top: 2, left: 0, bottom: 2, right: 0)
            table.addArrangedSubview(rowStack)

            // TableLayout android:divider="#78CCCC" android:showDividers="middle"
            if index < rows.count - 1 {
                table.addArrangedSubview(makeDivider(color: Palette.accent))
            }
        }

        contentStack.addArrangedSubview(table)
        valueTable = table
    }

    private func addActionButtons() {
        let modeButton = UIButton(type: .system)
        styleOutlinedButton(modeButton, title: "Mode", fontSize: 20)
        modeButton.addTarget(self, action: #selector(showModeSelection), for: .touchUpInside)

        let startButton = UIButton(type: .system)
        styleOutlinedButton(startButton, title: "Start", fontSize: 20)
        startButton.addTarget(self, action: #selector(startRecordingTapped), for: .touchUpInside)

        let resetButton = UIButton(type: .system)
        styleOutlinedButton(resetButton, title: "Reset", fontSize: 20)
        resetButton.addTarget(self, action: #selector(resetTapped), for: .touchUpInside)

        let row = UIStackView(arrangedSubviews: [modeButton, startButton, resetButton])
        row.axis = .horizontal
        row.distribution = .fillEqually
        row.spacing = 8 // layout_marginStart="8dp"
        row.translatesAutoresizingMaskIntoConstraints = false
        row.heightAnchor.constraint(equalToConstant: 48).isActive = true

        contentStack.addArrangedSubview(row)
        buttonRow = row
        if let table = valueTable {
            contentStack.setCustomSpacing(16, after: table) // buttons layout_marginTop="16dp"
        }
    }

    private func addSensorInfoTable() {
        let header = UILabel()
        header.text = "Sensor Info"
        header.textColor = Palette.accent
        header.font = .boldSystemFont(ofSize: 18)
        header.textAlignment = .center

        let pairs: [(UILabel, String, UILabel, String)] = [
            (fNumberLabel, "F-Number: --", isoLabel, "ISO: --"),
            (exposureLabel, "Exposure(ns): --", awbGainLabel, "AWB R/B gain: --"),
            (whiteBalanceLabel, "WB Mode: --", focusLabel, "Focus: --"),
            (apertureLabel, "Aperture: --", sensorSensitivityLabel, "Sensor sensitivity: --"),
            (fpsLabel, "FPS: --", yMeanLabel, "Y_mean: --"),
            (uMeanLabel, "U_mean: --", vMeanLabel, "V_mean: --"),
            (contactAreaLabel, "contact_area(P8 px^2): --", touchPressureLabel, "touch_pressure: --"),
            (touchCenterLabel, "touch_cx/cy: --", touchAxisLabel, "touch_major/minor: --"),
            (touchValidLabel, "touch_valid: --", phaseInfoLabel, "phase: --")
        ]

        let table = UIStackView()
        table.axis = .vertical
        table.spacing = 4
        table.isLayoutMarginsRelativeArrangement = true
        table.layoutMargins = UIEdgeInsets(top: 8, left: 8, bottom: 8, right: 8) // android:padding="8dp"
        table.backgroundColor = Palette.sensorTableFill // android:background="#1A78CCCC"
        table.layer.cornerRadius = 4
        table.addArrangedSubview(header)

        for (left, leftText, right, rightText) in pairs {
            table.addArrangedSubview(makeSensorRow(left, leftText, right, rightText))
        }

        // Android keeps `tvPressTarget` in this row but hides it (visibility="gone"),
        // so the left cell stays empty.
        configureTableLabel(imuHzLabel, text: "IMU: -- Hz", color: Palette.accent, fontSize: 16)
        let imuRow = UIStackView(arrangedSubviews: [UIView(), imuHzLabel])
        imuRow.axis = .horizontal
        imuRow.distribution = .fillEqually
        imuRow.alignment = .center
        table.addArrangedSubview(imuRow)

        table.addArrangedSubview(makeSensorRow(greenInfoLabel, "green/dcGreen: --",
                                               imuVibLabel, "IMU振動: --"))

        contentStack.addArrangedSubview(table)
        if let buttons = buttonRow {
            contentStack.setCustomSpacing(16, after: buttons) // cameraInfoTable layout_marginTop="16dp"
        }
    }

    private func makeSensorRow(_ left: UILabel, _ leftText: String,
                               _ right: UILabel, _ rightText: String) -> UIStackView {
        configureTableLabel(left, text: leftText, color: Palette.accent, fontSize: 16)
        configureTableLabel(right, text: rightText, color: Palette.accent, fontSize: 16)
        let row = UIStackView(arrangedSubviews: [left, right])
        row.axis = .horizontal
        row.distribution = .fillEqually
        row.alignment = .center
        return row
    }

    private func addLandingZoneOverlay() {
        landingZoneOverlay.translatesAutoresizingMaskIntoConstraints = false
        landingZoneOverlay.isUserInteractionEnabled = true
        landingZoneOverlay.onTouchMeasurement = { [weak self] cx, cy, major, minor, size, pressure, valid in
            self?.analyzer.updateTouchMeasurements(cx: cx, cy: cy, major: major, minor: minor,
                                                   size: size, pressure: pressure, valid: valid)
        }
        view.addSubview(landingZoneOverlay)
        NSLayoutConstraint.activate([
            landingZoneOverlay.topAnchor.constraint(equalTo: view.topAnchor),
            landingZoneOverlay.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            landingZoneOverlay.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            landingZoneOverlay.heightAnchor.constraint(equalToConstant: 180)
        ])
    }

    // MARK: Styling helpers

    private func configureTableLabel(_ label: UILabel, text: String, color: UIColor, fontSize: CGFloat) {
        label.text = text
        label.textColor = color
        label.font = .systemFont(ofSize: fontSize)
        label.numberOfLines = 0
        label.textAlignment = .center // TableRow android:gravity="center"
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.6
    }

    /// Approximates `Widget.MaterialComponents.Button.OutlinedButton` with the
    /// `#78CCCC` text color used throughout `activity_main.xml`.
    private func styleOutlinedButton(_ button: UIButton, title: String, fontSize: CGFloat) {
        button.setTitle(title, for: .normal)
        button.setTitleColor(Palette.accent, for: .normal)
        button.titleLabel?.font = .systemFont(ofSize: fontSize)
        button.backgroundColor = .clear
        button.layer.borderWidth = 1
        button.layer.borderColor = Palette.accent.withAlphaComponent(0.5).cgColor
        button.layer.cornerRadius = 4
    }

    private func makeDivider(color: UIColor) -> UIView {
        let divider = UIView()
        divider.translatesAutoresizingMaskIntoConstraints = false
        divider.backgroundColor = color
        divider.heightAnchor.constraint(equalToConstant: 1).isActive = true
        return divider
    }

    // MARK: Camera permission (MainActivity.requestCameraPermission)

    private func requestCameraPermission() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            wireCamera()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self else { return }
                    if granted {
                        self.wireCamera()
                    } else {
                        self.showPermissionSettingsDialog()
                    }
                }
            }
        default:
            showPermissionSettingsDialog()
        }
    }

    private var cameraHasStarted = false

    private func wireCamera() {
        guard !cameraHasStarted else { return }
        cameraHasStarted = true
        cameraController.onFrame = { [weak self] pixelBuffer, timestampNs, metadata in
            self?.analyzer.process(pixelBuffer: pixelBuffer,
                                   sensorTimestampNs: timestampNs,
                                   metadata: metadata)
        }
        cameraController.configure()
        if cameraController.isConfigured {
            cameraController.start()
        } else {
            cameraHasStarted = false
        }
    }

    /// MainActivity.showPermissionSettingsDialog()
    private func showPermissionSettingsDialog() {
        let alert = UIAlertController(title: "カメラの許可が要求されています",
                                      message: "カメラの許可が要求されています",
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Open Settings", style: .default) { _ in
            if let url = URL(string: UIApplication.openSettingsURLString) {
                UIApplication.shared.open(url)
            }
        })
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        present(alert, animated: true)
    }

    // MARK: Analyzer / estimator wiring

    private func wireAnalyzer() {
        analyzer.setBpEstimator(bpEstimator)
        analyzer.setSinBPDistortion(sinBPDistortion)
        analyzer.setSinBPModel(sinBPModel)
        analyzer.setActiveLogic("Logic1")

        // GreenValueAnalyzer.updateUi(...) — formats quoted verbatim from the Java.
        analyzer.onValues = { [weak self] value, ibi, hr, sd, smoothedIbi, smoothedBpm in
            guard let self = self else { return }
            self.greenValueLabel.text = String(format: "Value : %.2f", value)
            self.ibiLabel.text = String(format: "IBI : %.2f", ibi)
            self.heartRateLabel.text = String(format: "HeartRate : %.2f", hr)
            self.bpmSdLabel.text = String(format: "BPMSD : %.2f", sd)
            self.smoothedIbiLabel.text = String(format: "IBI(Smooth) : %.2f", smoothedIbi)
            self.smoothedHrLabel.text = String(format: "HR(Smooth) : %.2f", smoothedBpm)
        }

        analyzer.onChartValue = { [weak self] value in
            guard let self = self else { return }
            self.chartView.append(measured: value)
            self.refreshIdealCurveIfNewBeat()
        }

        analyzer.onCameraInfo = { [weak self] metadata in
            self?.updateSensorInfo(metadata)
        }

        // MainActivity.renderOscillometricUiState(state) — phase, quality gate and the
        // touch/IMU rows of the sensor-info table (throttled to >= 100 ms by the analyzer).
        analyzer.onOscillometricUiState = { [weak self] state in
            self?.renderOscillometricUiState(state)
        }

        // MainActivity.onCreate(): analyzer.startRecording(); analyzer.stopRecording();
        analyzer.startRecording()
        analyzer.stopRecording()
    }

    /// Mirrors `MainActivity.renderOscillometricUiState`.
    private func renderOscillometricUiState(_ state: OscillometricUiState) {
        phaseStatusLabel.text = state.phaseInstruction
        qualityStatusLabel.text = state.qualityText
        signalQualityIndicator.backgroundColor = state.qualityPassed ? Palette.qualityGood : Palette.qualityBad

        yMeanLabel.text = String(format: "Y_mean: %.2f", state.yMean)
        uMeanLabel.text = String(format: "U_mean: %.2f", state.uMean)
        vMeanLabel.text = String(format: "V_mean: %.2f", state.vMean)
        contactAreaLabel.text = String(format: "contact_area(P8 px^2): %.2f", state.contactArea)
        touchPressureLabel.text = String(format: "touch_pressure: %.3f", state.touchPressure)
        touchCenterLabel.text = String(format: "touch_cx/cy: %.1f, %.1f", state.touchCx, state.touchCy)
        touchAxisLabel.text = String(format: "touch_major/minor: %.1f, %.1f", state.touchMajor, state.touchMinor)
        touchValidLabel.text = "touch_valid: \(state.touchValid ? 1 : 0)"
        phaseInfoLabel.text = "phase: \(state.phaseName) (\(state.phase))"
        imuHzLabel.text = String(format: "IMU: %.0f Hz", state.imuHz)
        greenInfoLabel.text = String(format: "green/dcGreen: %.2f / %.2f", state.greenValue, state.dcGreenValue)
        imuVibLabel.text = String(format: "IMU振動: %.3f", state.imuVibRms)
    }

    private func wireEstimators() {
        bpEstimator.setListener { [weak self] sbp, dbp, sbpAvg, dbpAvg in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.sbpLabel.text = String(format: "SBP : %.1f", sbp)
                self.dbpLabel.text = String(format: "DBP : %.1f", dbp)
                self.sbpAvgLabel.text = String(format: "SBP(Average) : %.1f", sbpAvg)
                self.dbpAvgLabel.text = String(format: "DBP(Average) : %.1f", dbpAvg)
            }
        }

        sinBPDistortion.setListener { [weak self] sbp, dbp, sbpAvg, dbpAvg in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.sinSbpLabel.text = String(format: "SinSBP(D) : %.1f", sbp)
                self.sinDbpLabel.text = String(format: "SinDBP(D) : %.1f", dbp)
                self.sinSbpAvgLabel.text = String(format: "SinSBP(D)(Avg) : %.1f", sbpAvg)
                self.sinDbpAvgLabel.text = String(format: "SinDBP(D)(Avg) : %.1f", dbpAvg)
            }
        }

        sinBPModel.setListener { [weak self] sbp, dbp, sbpAvg, dbpAvg in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.sinSbpModelLabel.text = String(format: "SinSBP(M) : %.1f", sbp)
                self.sinDbpModelLabel.text = String(format: "SinDBP(M) : %.1f", dbp)
                self.sinSbpAvgModelLabel.text = String(format: "SinSBP(M)(Avg) : %.1f", sbpAvg)
                self.sinDbpAvgModelLabel.text = String(format: "SinDBP(M)(Avg) : %.1f", dbpAvg)
            }
        }
    }

    /// Mirrors `GreenValueAnalyzer.updateIdealCurve()`: rebuild the one-beat ideal
    /// waveform only when `SinBPDistortion` reports a newly completed beat, and scale it
    /// into the currently visible measured range.
    private func refreshIdealCurveIfNewBeat() {
        guard sinBPDistortion.hasIdealCurve() else { return }
        let endTime = sinBPDistortion.getIdealCurveEndTime()
        guard endTime != lastIdealCurveEndTime else { return }
        let sampleCount = sinBPDistortion.getCurrentBeatSampleCountForIdeal()
        guard sampleCount > 1 else { return }
        lastIdealCurveEndTime = endTime

        var idealMin = Double.greatestFiniteMagnitude
        var idealMax = -Double.greatestFiniteMagnitude
        for index in 0..<sampleCount {
            let relative = Double(index) / Double(sampleCount - 1)
            let value = sinBPDistortion.getIdealCurveValueByRelativePosition(relative)
            guard value.isFinite else { continue }
            idealMin = Swift.min(idealMin, value)
            idealMax = Swift.max(idealMax, value)
        }
        guard idealMin < idealMax else { return }

        sinBPDistortion.updateScaledCurveRange(chartView.visibleMeasuredMin,
                                               chartView.visibleMeasuredMax,
                                               idealMin,
                                               idealMax)

        var scaled = [Double]()
        scaled.reserveCapacity(sampleCount)
        for index in 0..<sampleCount {
            let relative = Double(index) / Double(sampleCount - 1)
            // GreenValueAnalyzer.updateIdealCurve(): adjustedRelativePos = relativePos + sinPhaseOffset.
            var adjustedRelative = relative + Self.sinPhaseOffset
            if adjustedRelative < 0.0 {
                adjustedRelative += 1.0
            } else if adjustedRelative > 1.0 {
                adjustedRelative -= 1.0
            }
            scaled.append(sinBPDistortion.getScaledIdealCurveValueByRelativePosition(adjustedRelative))
        }
        chartView.setIdealCurve(scaled)
    }

    // MARK: Sensor info (MainActivity camera-info callback)

    private func updateSensorInfo(_ metadata: CameraMetadata) {
        // Android read F-Number and Aperture from the same LENS_APERTURE key.
        fNumberLabel.text = "F-Number: " + Self.formatFloatOrMissing(metadata.aperture, "%.1f")
        isoLabel.text = "ISO: " + Self.formatIntOrMissing(metadata.iso < 0 ? -1 : Int(metadata.iso))
        exposureLabel.text = "Exposure(ns): " + Self.formatLongOrMissing(metadata.exposureTimeNs)

        if metadata.whiteBalanceRedGain.isNaN || metadata.whiteBalanceBlueGain.isNaN {
            awbGainLabel.text = "AWB R/B gain: " + Strings.missing
        } else {
            awbGainLabel.text = String(format: "AWB R/B gain: R %.2f / B %.2f",
                                       metadata.whiteBalanceRedGain,
                                       metadata.whiteBalanceBlueGain)
        }

        focusLabel.text = "Focus: " + Self.formatFloatOrMissing(metadata.lensPosition, "%.2f")
        apertureLabel.text = "Aperture: " + Self.formatFloatOrMissing(metadata.aperture, "%.1f")
        sensorSensitivityLabel.text = "Sensor sensitivity: " + Self.formatFloatOrMissing(metadata.iso, "%.0f")
        fpsLabel.text = (metadata.fps.isFinite && metadata.fps >= 0)
            ? String(format: "FPS: %.1f", metadata.fps)
            : "FPS: " + Strings.missing
    }

    /// MainActivity.formatFloatOrMissing / formatIntOrMissing / formatLongOrMissing
    private static func formatFloatOrMissing(_ value: Float, _ pattern: String) -> String {
        if value < 0 || value.isNaN { return Strings.missing }
        return String(format: pattern, value)
    }

    private static func formatIntOrMissing(_ value: Int) -> String {
        value < 0 ? Strings.missing : "\(value)"
    }

    private static func formatLongOrMissing(_ value: Int64) -> String {
        value < 0 ? Strings.missing : "\(value)"
    }

    // MARK: Actions

    @objc private func logicSelectionChanged() {
        let name = logicSelector.selectedSegmentIndex == 1 ? "Logic2" : "Logic1"
        analyzer.setActiveLogic(name)
    }

    /// MainActivity.toggleTestMode(). The analyzer also receives the state so TEST
    /// drives the corresponding phase and IMU behavior.
    @objc private func toggleTestMode() {
        testModeActive.toggle()
        analyzer.setTestModeActive(testModeActive)
        testButton.setTitle(testModeActive ? "TEST ON" : "TEST", for: .normal)
        testButton.setTitleColor(testModeActive ? Palette.testOnText : Palette.accent, for: .normal)
        testButton.backgroundColor = testModeActive ? Palette.qualityGood : .clear
    }

    @objc private func showModeSelection() {
        let controller = ModeSelectionHostingController { [weak self] selected in
            guard let self = self else { return }
            self.mode = selected
            self.modeLabel.text = "mode : \(selected)"
            self.onModeSelected?(selected)
        }
        controller.modalPresentationStyle = .fullScreen
        present(controller, animated: true)
    }

    /// MainActivity.startRecording()
    @objc private func startRecordingTapped() {
        guard !isRecording else { return }
        if testModeActive { toggleTestMode() }

        currentOutputBaseName = buildManualBaseName(fileNameField.text)
        analyzer.configureSession(currentOutputBaseName,
                                  subjectId: fileNameField.text ?? "",
                                  sessionNumber: 0,
                                  mode: mode)
        analyzer.setPassiveMapPpMode(mode == GreenValueAnalyzer.MODE_PASSIVE_MAP_PP)
        isRecording = true
        analyzer.startRecording()

        // mode-1 or the initial state (mode = -1) records for 1 minute, otherwise 5.
        let recordingMinutes = (mode == Self.mode1 || mode == -1) ? 1 : 5
        remainingSeconds = recordingMinutes * 60

        // AlertDialog with setCancelable(false): no actions, not dismissable.
        let alert = UIAlertController(title: Strings.recordingTitle,
                                      message: "残り \(remainingSeconds) 秒",
                                      preferredStyle: .alert)
        recordingAlert = alert
        present(alert, animated: true)

        countdownTimer?.invalidate()
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.tickRecording()
        }
        RunLoop.main.add(timer, forMode: .common)
        countdownTimer = timer
    }

    private func tickRecording() {
        remainingSeconds -= 1
        if remainingSeconds > 0 {
            recordingAlert?.message = "残り \(remainingSeconds) 秒"
            return
        }
        finishRecording()
    }

    private func finishRecording() {
        countdownTimer?.invalidate()
        countdownTimer = nil
        isRecording = false
        analyzer.stopRecording()

        let showCompletion = { [weak self] (exportError: Error?) in
            guard let self = self else { return }
            let message = exportError == nil
                ? Strings.recordingFinished
                : "\(Strings.recordingFinished)\nCSV保存に失敗しました: \(exportError!.localizedDescription)"
            let done = UIAlertController(title: nil,
                                         message: message,
                                         preferredStyle: .alert)
            done.addAction(UIAlertAction(title: "OK", style: .default))
            self.present(done, animated: true)
            if exportError == nil { self.onRecordingFinished?() }
        }

        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            var exportError: Error?
            do {
                _ = try self.analyzer.exportSession(baseName: self.currentOutputBaseName)
            } catch {
                exportError = error
            }
            DispatchQueue.main.async {
                let presentCompletion = { showCompletion(exportError) }
                if let alert = self.recordingAlert {
                    self.recordingAlert = nil
                    alert.dismiss(animated: true, completion: presentCompletion)
                } else {
                    presentCompletion()
                }
            }
        }
    }

    private func buildManualBaseName(_ subject: String?) -> String {
        let rawSubject = subject?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let subject = rawSubject.isEmpty ? "session" : rawSubject
        let safeSubject = subject.replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "\\", with: "_")
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        return "\(safeSubject)_m\(mode)_\(formatter.string(from: Date()))"
    }

    /// MainActivity reset button handler.
    @objc private func resetTapped() {
        analyzer.reset()
        sbpLabel.text = "SBP : 0.0"
        dbpLabel.text = "DBP : 0.0"
        sbpAvgLabel.text = "SBP(Average) : 0.0"
        dbpAvgLabel.text = "DBP(Average) : 0.0"
        phaseStatusLabel.text = Strings.defaultPhaseStatus
        qualityStatusLabel.text = Strings.defaultQualityStatus
        signalQualityIndicator.backgroundColor = Palette.qualityBad
        lastIdealCurveEndTime = 0
        chartView.clear()
    }
}

// MARK: - Landing-zone overlay

/// Port of the `touchCaptureOverlay` guidance shapes: `statusBarTouchBlocker`
/// (full-width `#00FF00` illumination strip), `bg_touch_ring` (96x61dp),
/// `bg_landing_zone` (84x54dp), `bg_camera_hole_marker` (18x18dp) and the `指の腹`
/// label, tinted `#2EE6A6` and pinned under the front-camera cut-out.
private final class LandingZoneOverlayView: UIView {

    private static let tint = UIColor(hexRGB: 0x2EE6A6)
    private static let holeStroke = UIColor(hexRGB: 0x54F28A)   // bg_camera_hole_marker stroke
    private static let labelColor = UIColor(hexRGB: 0xE9FFF4)
    private static let illuminationColor = UIColor(hexRGB: 0x00FF00) // Android green_color

    /// iPhone's front camera sits right of the Dynamic Island / notch's own centre, unlike
    /// the punch-hole cameras Android's `getFrontCameraCutoutRect` can locate exactly. No
    /// public iOS API exposes the camera's precise position, so this is a fixed estimate —
    /// nudge it if it doesn't line up with the camera on-device.
    private static let frontCameraOffsetX: CGFloat = 40

    private let illuminationLayer = CALayer() // statusBarTouchBlocker port
    private let ringLayer = CAShapeLayer()
    private let zoneLayer = CAShapeLayer()
    private let holeLayer = CAShapeLayer()
    private let label = UILabel()
    private var touchZoneRect = CGRect.zero

    var onTouchMeasurement: ((Double, Double, Double, Double, Double, Double, Bool) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false

        // statusBarTouchBlocker: full-width strip over the status-bar/cut-out inset,
        // solid #00FF00 — the screen itself is the illumination source for the PPG read.
        illuminationLayer.backgroundColor = Self.illuminationColor.cgColor
        layer.addSublayer(illuminationLayer)

        // bg_touch_ring: fillAlpha 0.04, strokeWidth 2, #2EE6A6
        ringLayer.fillColor = Self.tint.withAlphaComponent(0.04).cgColor
        ringLayer.strokeColor = Self.tint.cgColor
        ringLayer.lineWidth = 2
        layer.addSublayer(ringLayer)

        // bg_landing_zone: fillAlpha 0.20, strokeWidth 2, #2EE6A6
        zoneLayer.fillColor = Self.tint.withAlphaComponent(0.20).cgColor
        zoneLayer.strokeColor = Self.tint.cgColor
        zoneLayer.lineWidth = 2
        layer.addSublayer(zoneLayer)

        // bg_camera_hole_marker: oval, transparent fill (#001E3333), 1.5dp #54F28A stroke
        holeLayer.fillColor = UIColor.clear.cgColor
        holeLayer.strokeColor = Self.holeStroke.cgColor
        holeLayer.lineWidth = 1.5
        layer.addSublayer(holeLayer)

        label.text = "指の腹"
        label.textColor = Self.labelColor
        label.font = .boldSystemFont(ofSize: 12)
        label.textAlignment = .center
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()

        // MainActivity.positionLandingZoneFromCutout(): the hole marker follows the
        // cut-out centre and the landing zone sits just below the status bar
        // (STATUS_BAR_LANDING_MARGIN_DP = 2f). iOS exposes no cut-out rectangle, so the
        // safe-area inset is the closest available proxy.
        let safeTop = safeAreaInsets.top
        let holeCenterX = bounds.midX + Self.frontCameraOffsetX
        let holeCenterY = Swift.max(14, safeTop / 2) // CUTOUT_FALLBACK_TOP_DP = 14f
        let zoneTop = safeTop + 2

        // statusBarTouchBlocker: full width, height = status-bar/cut-out inset.
        illuminationLayer.frame = CGRect(x: 0, y: 0, width: bounds.width, height: safeTop)

        holeLayer.frame = CGRect(x: holeCenterX - 9, y: holeCenterY - 9, width: 18, height: 18)
        holeLayer.path = UIBezierPath(ovalIn: CGRect(x: 0, y: 0, width: 18, height: 18)).cgPath

        let ringRect = CGRect(x: holeCenterX - 48, y: zoneTop, width: 96, height: 61)
        ringLayer.frame = ringRect
        ringLayer.path = Self.bottomHalfEllipsePath(in: CGRect(origin: .zero, size: ringRect.size))

        let zoneRect = CGRect(x: holeCenterX - 42, y: zoneTop, width: 84, height: 54)
        touchZoneRect = zoneRect
        zoneLayer.frame = zoneRect
        zoneLayer.path = Self.bottomHalfEllipsePath(in: CGRect(origin: .zero, size: zoneRect.size))

        label.sizeToFit()
        label.frame = CGRect(x: zoneRect.midX - label.bounds.width / 2,
                             y: zoneRect.midY - label.bounds.height / 2,
                             width: label.bounds.width,
                             height: label.bounds.height)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesBegan(touches, with: event)
        updateTouch(touches.first, validOnEnd: false)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesMoved(touches, with: event)
        updateTouch(touches.first, validOnEnd: false)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesEnded(touches, with: event)
        updateTouch(touches.first, validOnEnd: true)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesCancelled(touches, with: event)
        updateTouch(touches.first, validOnEnd: true)
    }

    private func updateTouch(_ touch: UITouch?, validOnEnd: Bool) {
        guard let touch else { return }
        let point = touch.location(in: self)
        let scale = window?.screen.nativeScale ?? UIScreen.main.nativeScale
        let radius = max(touch.majorRadius, 1.0)
        let major = Double(radius * 2.0 * scale)
        let minor = major
        let size = major
        let pressure: Double
        if touch.maximumPossibleForce > 0 {
            pressure = Double(min(1.0, max(0.0, touch.force / touch.maximumPossibleForce)))
        } else {
            pressure = 1.0
        }
        let valid = !validOnEnd && touchZoneRect.contains(point)
        onTouchMeasurement?(Double(point.x * scale), Double(point.y * scale),
                            major, minor, size, pressure, valid)
    }

    /// `M0,0 L<w>,0 A<w/2>,<h> 0,0,1 0,0 Z` — a straight top edge closed by an
    /// elliptical arc bulging to the bottom of the bounds.
    private static func bottomHalfEllipsePath(in rect: CGRect) -> CGPath {
        let path = UIBezierPath()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        // Two cubic segments approximating the lower half of the ellipse inscribed in
        // `rect` (kappa ≈ 0.5523 of the half-width / height).
        path.addCurve(to: CGPoint(x: rect.midX, y: rect.maxY),
                      controlPoint1: CGPoint(x: rect.maxX, y: rect.minY + rect.height * 0.5523),
                      controlPoint2: CGPoint(x: rect.midX + rect.width * 0.2761, y: rect.maxY))
        path.addCurve(to: CGPoint(x: rect.minX, y: rect.minY),
                      controlPoint1: CGPoint(x: rect.midX - rect.width * 0.2761, y: rect.maxY),
                      controlPoint2: CGPoint(x: rect.minX, y: rect.minY + rect.height * 0.5523))
        path.close()
        return path.cgPath
    }
}
