import AVFoundation
import CoreMedia

/// Per-frame camera metadata (mirrors the Camera2 `CaptureResult` fields captured on Android).
public struct CameraMetadata {
    public var iso: Float = -1            // SENSOR_SENSITIVITY
    public var exposureTimeNs: Int64 = -1 // SENSOR_EXPOSURE_TIME (ns)
    public var aperture: Float = -1       // LENS_APERTURE (f-number)
    public var whiteBalanceRedGain: Float = .nan   // AWB R gain
    public var whiteBalanceBlueGain: Float = .nan  // AWB B gain
    public var lensPosition: Float = -1   // iOS focus proxy (0..1); Android used diopters
    public var fps: Double = 0
}

/// Faithful AVFoundation port of the CameraX/Camera2 configuration in `GreenValueAnalyzer`:
/// front camera, 420 (video-range / limited-range BT.601) frames, locked 30 fps, torch off,
/// KEEP_ONLY_LATEST backpressure, single serial analysis queue.
public final class CameraController: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {

    public static let TARGET_FPS: Int32 = 30

    /// Called on the analysis queue for every delivered frame.
    /// `sensorTimestampNs` is the sample presentation time (monotonic), `metadata` reflects
    /// the device's current auto-exposure/white-balance state.
    public var onFrame: ((_ pixelBuffer: CVPixelBuffer, _ sensorTimestampNs: Int64, _ metadata: CameraMetadata) -> Void)?

    private let session = AVCaptureSession()
    private let output = AVCaptureVideoDataOutput()
    private let analysisQueue = DispatchQueue(label: "com.nakazawa.vita.camera.analysis")
    private var device: AVCaptureDevice?
    private var lastCaptureWallMs: Double = 0
    private var currentFps: Double = 0

    public private(set) var isConfigured = false

    public func configure() {
        session.beginConfiguration()
        session.sessionPreset = .vga640x480

        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else {
            session.commitConfiguration()
            return
        }
        self.device = device
        session.addInput(input)

        // 420 video-range = limited-range BT.601, matching the Android YUV_420_888 path.
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String:
                                    kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
        output.alwaysDiscardsLateVideoFrames = true   // STRATEGY_KEEP_ONLY_LATEST
        output.setSampleBufferDelegate(self, queue: analysisQueue)
        guard session.canAddOutput(output) else {
            session.commitConfiguration()
            return
        }
        session.addOutput(output)

        session.commitConfiguration()

        lockFrameRateAndTorch(device)
        isConfigured = true
    }

    /// Locks the sensor to 30 fps and ensures the torch is off (screen is the light source).
    private func lockFrameRateAndTorch(_ device: AVCaptureDevice) {
        do {
            try device.lockForConfiguration()
            let duration = CMTime(value: 1, timescale: CameraController.TARGET_FPS)
            if device.activeFormat.videoSupportedFrameRateRanges.contains(where: {
                $0.minFrameRate <= 30 && $0.maxFrameRate >= 30
            }) {
                device.activeVideoMinFrameDuration = duration
                device.activeVideoMaxFrameDuration = duration
            }
            if device.hasTorch, device.isTorchAvailable {
                device.torchMode = .off
            }
            device.unlockForConfiguration()
        } catch {
            // Non-fatal; the session still runs at the default frame rate.
        }
    }

    public func start() {
        guard isConfigured, !session.isRunning else { return }
        analysisQueue.async { [weak self] in self?.session.startRunning() }
    }

    public func stop() {
        guard session.isRunning else { return }
        analysisQueue.async { [weak self] in self?.session.stopRunning() }
    }

    // MARK: AVCaptureVideoDataOutputSampleBufferDelegate

    public func captureOutput(_ output: AVCaptureOutput,
                              didOutput sampleBuffer: CMSampleBuffer,
                              from connection: AVCaptureConnection) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let sensorTimestampNs = Int64((CMTimeGetSeconds(pts) * 1_000_000_000.0).rounded())

        // FPS from wall-clock delta between callbacks (mirrors Android currentFps computation).
        let nowMs = Date().timeIntervalSince1970 * 1000.0
        if lastCaptureWallMs > 0 {
            let dt = nowMs - lastCaptureWallMs
            if dt > 0 { currentFps = 1000.0 / dt }
        }
        lastCaptureWallMs = nowMs

        var meta = CameraMetadata()
        if let device = device {
            meta.iso = device.iso
            meta.exposureTimeNs = Int64((CMTimeGetSeconds(device.exposureDuration) * 1_000_000_000.0).rounded())
            meta.aperture = device.lensAperture
            let gains = device.deviceWhiteBalanceGains
            meta.whiteBalanceRedGain = gains.redGain
            meta.whiteBalanceBlueGain = gains.blueGain
            meta.lensPosition = device.lensPosition
        }
        meta.fps = currentFps

        onFrame?(pixelBuffer, sensorTimestampNs, meta)
    }
}
