import Foundation
import CoreMotion

/// Faithful port of `ImuRecorder.java` onto CoreMotion.
///
/// Records raw accelerometer (gravity included, matching Android `TYPE_ACCELEROMETER`)
/// and gyroscope samples, each tagged with the current vibration state, burst id and
/// experiment phase. All numeric behaviour — AC-RMS windows, rate hints, the per-burst
/// RMS median and the CSV layout — is a direct transcription of the Java original.
public final class ImuRecorder {

    // MARK: Constants

    private static let CSV_HEADER =
        "t_elapsed_ns, accel_x, accel_y, accel_z, gyro_x, gyro_y, gyro_z, vib_state, burst_id, phase\n"

    /// Android registered with `SENSOR_DELAY_FASTEST` (0 µs). CoreMotion needs an explicit
    /// interval, so we ask for 1 kHz and let the framework clamp to the hardware maximum.
    private static let REQUESTED_INTERVAL_S: TimeInterval = 1.0 / 1000.0

    private static let ONE_SECOND_NS: Int64 = 1_000_000_000

    // MARK: Sample

    /// 10 fields, in CSV column order.
    public struct Sample {
        public let tElapsedNs: Int64
        public let accelX: Float
        public let accelY: Float
        public let accelZ: Float
        public let gyroX: Float
        public let gyroY: Float
        public let gyroZ: Float
        public let vibState: Int
        public let burstId: Int
        public let phase: Int
    }

    // MARK: Collaborators

    private let motionManager = CMMotionManager()
    private let sensorQueue: OperationQueue
    private weak var vibrationBurstController: VibrationBurstController?

    /// Mirrors `ImuRecorder.PhaseProvider`.
    public var phaseProvider: (() -> Int)?

    // MARK: State (guarded by `lock`)

    private let lock = NSLock()
    private var samples: [Sample] = []
    private var accelerometerTimestampsNs: [Int64] = []
    private var gyroscopeTimestampsNs: [Int64] = []

    private var recording = false
    private var firstSampleNs: Int64 = 0
    private var lastSampleNs: Int64 = 0
    private var accelX: Float = 0
    private var accelY: Float = 0
    private var accelZ: Float = 0
    private var gyroX: Float = 0
    private var gyroY: Float = 0
    private var gyroZ: Float = 0
    private var accelRmsWindowOn = false
    private var accelMagSumOn: Double = 0
    private var accelMagSumSqOn: Double = 0
    private var accelMagCountOn: Int = 0
    private var lastBurstAccelAcRms: Double = 0

    // MARK: Init

    public init(vibrationBurstController: VibrationBurstController?,
                phaseProvider: (() -> Int)? = nil) {
        self.vibrationBurstController = vibrationBurstController
        self.phaseProvider = phaseProvider
        let queue = OperationQueue()
        queue.name = "RTBP-IMU"
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInteractive
        self.sensorQueue = queue
    }

    deinit {
        motionManager.stopAccelerometerUpdates()
        motionManager.stopGyroUpdates()
    }

    // MARK: Sensor metadata
    //
    // iOS exposes no vendor/name/resolution/range introspection for the IMU, so these
    // getters report the same "unavailable" sentinels the Java version uses when a sensor
    // is missing. Availability itself is reported faithfully.

    public func getAccelerometerName() -> String {
        motionManager.isAccelerometerAvailable ? "CoreMotion Accelerometer" : "unavailable"
    }

    public func getAccelerometerVendor() -> String {
        motionManager.isAccelerometerAvailable ? "Apple" : "unavailable"
    }

    public func getAccelerometerResolution() -> Float { Float.nan }

    public func getAccelerometerMaximumRange() -> Float { Float.nan }

    public func getAccelerometerMinDelayUs() -> Int { -1 }

    public func getGyroscopeName() -> String {
        motionManager.isGyroAvailable ? "CoreMotion Gyroscope" : "unavailable"
    }

    public func getGyroscopeVendor() -> String {
        motionManager.isGyroAvailable ? "Apple" : "unavailable"
    }

    public func getGyroscopeResolution() -> Float { Float.nan }

    public func getGyroscopeMaximumRange() -> Float { Float.nan }

    public func getGyroscopeMinDelayUs() -> Int { -1 }

    // MARK: Lifecycle

    public func start() {
        stop()
        lock.lock()
        samples.removeAll()
        accelerometerTimestampsNs.removeAll()
        gyroscopeTimestampsNs.removeAll()
        firstSampleNs = 0
        lastSampleNs = 0
        accelX = 0; accelY = 0; accelZ = 0
        gyroX = 0; gyroY = 0; gyroZ = 0
        resetAccelRmsWindowLocked()
        accelRmsWindowOn = false
        lastBurstAccelAcRms = 0
        recording = true
        lock.unlock()

        if motionManager.isAccelerometerAvailable {
            motionManager.accelerometerUpdateInterval = ImuRecorder.REQUESTED_INTERVAL_S
            motionManager.startAccelerometerUpdates(to: sensorQueue) { [weak self] data, _ in
                guard let self, let data else { return }
                // WHY: raw accelerometer including gravity, in g. Android reports m/s²,
                //      so scale here to keep the recorded units identical.
                self.onAccelerometer(
                    x: Float(data.acceleration.x * ImuRecorder.STANDARD_GRAVITY),
                    y: Float(data.acceleration.y * ImuRecorder.STANDARD_GRAVITY),
                    z: Float(data.acceleration.z * ImuRecorder.STANDARD_GRAVITY),
                    timestamp: data.timestamp)
            }
        }

        if motionManager.isGyroAvailable {
            motionManager.gyroUpdateInterval = ImuRecorder.REQUESTED_INTERVAL_S
            motionManager.startGyroUpdates(to: sensorQueue) { [weak self] data, _ in
                guard let self, let data else { return }
                self.onGyroscope(
                    x: Float(data.rotationRate.x),
                    y: Float(data.rotationRate.y),
                    z: Float(data.rotationRate.z),
                    timestamp: data.timestamp)
            }
        }
    }

    public func stop() {
        motionManager.stopAccelerometerUpdates()
        motionManager.stopGyroUpdates()
        lock.lock()
        recording = false
        lock.unlock()
        sensorQueue.cancelAllOperations()
    }

    public func clear() {
        lock.lock()
        samples.removeAll()
        accelerometerTimestampsNs.removeAll()
        gyroscopeTimestampsNs.removeAll()
        firstSampleNs = 0
        lastSampleNs = 0
        resetAccelRmsWindowLocked()
        accelRmsWindowOn = false
        lastBurstAccelAcRms = 0
        lock.unlock()
    }

    // MARK: Sample intake

    /// Android's accelerometer reports m/s²; CoreMotion reports g.
    private static let STANDARD_GRAVITY = 9.80665

    private func onAccelerometer(x: Float, y: Float, z: Float, timestamp: TimeInterval) {
        let tNs = ImuRecorder.nanoseconds(from: timestamp)
        lock.lock()
        defer { lock.unlock() }
        guard recording else { return }
        accelX = x
        accelY = y
        accelZ = z
        if tNs > 0 { accelerometerTimestampsNs.append(tNs) }
        appendSampleLocked(tElapsedNs: tNs, isAccelEvent: true)
    }

    private func onGyroscope(x: Float, y: Float, z: Float, timestamp: TimeInterval) {
        let tNs = ImuRecorder.nanoseconds(from: timestamp)
        lock.lock()
        defer { lock.unlock() }
        guard recording else { return }
        gyroX = x
        gyroY = y
        gyroZ = z
        if tNs > 0 { gyroscopeTimestampsNs.append(tNs) }
        appendSampleLocked(tElapsedNs: tNs, isAccelEvent: false)
    }

    private func appendSampleLocked(tElapsedNs: Int64, isAccelEvent: Bool) {
        // CoreMotion `timestamp` is seconds since boot on the same monotonic base as
        // `mach_absolute_time`. Callback arrival time is never used for alignment.
        let t = tElapsedNs > 0 ? tElapsedNs : ImuRecorder.uptimeNanos()
        if firstSampleNs == 0 { firstSampleNs = t }
        lastSampleNs = t
        let phase = phaseProvider?() ?? 0
        let vibState = vibrationBurstController?.getVibState() ?? VibrationBurstController.STATE_OFF
        updateLastBurstAccelAcRmsLocked(vibState: vibState, isAccelEvent: isAccelEvent)
        let burstId = vibrationBurstController?.getBurstId() ?? 0
        samples.append(Sample(
            tElapsedNs: t,
            accelX: accelX, accelY: accelY, accelZ: accelZ,
            gyroX: gyroX, gyroY: gyroY, gyroZ: gyroZ,
            vibState: vibState, burstId: burstId, phase: phase))
    }

    // MARK: AC-RMS window

    private func updateLastBurstAccelAcRmsLocked(vibState: Int, isAccelEvent: Bool) {
        let isOn = (vibState == VibrationBurstController.STATE_ON)
        if isOn && !accelRmsWindowOn {
            resetAccelRmsWindowLocked()
            accelRmsWindowOn = true
        } else if !isOn && accelRmsWindowOn {
            finalizeAccelRmsWindowLocked()
            resetAccelRmsWindowLocked()
            accelRmsWindowOn = false
            return
        }

        if isOn && isAccelEvent {
            // WHY: the gravity/DC component is removed later as the in-window mean, so only
            //      the accelerometer magnitude is accumulated incrementally here.
            // NOTE: Java evaluates this sum in `float` (all operands are float fields) and only
            //       widens for `Math.sqrt`. The Float arithmetic below preserves that rounding.
            let magSq: Float = accelX * accelX + accelY * accelY + accelZ * accelZ
            let mag = Double(magSq).squareRoot()
            accelMagSumOn += mag
            accelMagSumSqOn += mag * mag
            accelMagCountOn += 1
        }
    }

    private func finalizeAccelRmsWindowLocked() {
        guard accelMagCountOn > 0 else {
            lastBurstAccelAcRms = 0
            return
        }
        let mean = accelMagSumOn / Double(accelMagCountOn)
        let variance = accelMagSumSqOn / Double(accelMagCountOn) - mean * mean
        lastBurstAccelAcRms = Swift.max(0.0, variance).squareRoot()
    }

    private func resetAccelRmsWindowLocked() {
        accelMagSumOn = 0
        accelMagSumSqOn = 0
        accelMagCountOn = 0
    }

    // MARK: Rate hints

    public func getSampleRateHintHz() -> Double {
        let nowElapsedNs = ImuRecorder.uptimeNanos()
        lock.lock()
        defer { lock.unlock() }
        if samples.count < 2 || lastSampleNs <= 0 { return 0.0 }
        // WHY: a cumulative average hides changes during recording/TEST and lingers after
        //      stopping. The UI hint is estimated live from roughly the last second only.
        let windowStartNs = Swift.max(lastSampleNs - ImuRecorder.ONE_SECOND_NS,
                                      nowElapsedNs - ImuRecorder.ONE_SECOND_NS)
        var count = 0
        var oldestNs: Int64 = 0
        var newestNs: Int64 = 0
        var i = samples.count - 1
        while i >= 0 {
            let sample = samples[i]
            if sample.tElapsedNs < windowStartNs { break }
            if count == 0 { newestNs = sample.tElapsedNs }
            oldestNs = sample.tElapsedNs
            count += 1
            i -= 1
        }
        if count < 2 || newestNs <= oldestNs { return 0.0 }
        let durationSeconds = Double(newestNs - oldestNs) / 1_000_000_000.0
        return durationSeconds > 0.0 ? Double(count - 1) / durationSeconds : 0.0
    }

    public func getAccelerometerSampleRateHintHz() -> Double {
        lock.lock()
        defer { lock.unlock() }
        return getRecentRateHzLocked(accelerometerTimestampsNs)
    }

    public func getGyroscopeSampleRateHintHz() -> Double {
        lock.lock()
        defer { lock.unlock() }
        return getRecentRateHzLocked(gyroscopeTimestampsNs)
    }

    private func getRecentRateHzLocked(_ timestampsNs: [Int64]) -> Double {
        if timestampsNs.count < 2 { return 0.0 }
        let newestNs = timestampsNs[timestampsNs.count - 1]
        let windowStartNs = newestNs - ImuRecorder.ONE_SECOND_NS
        var first = timestampsNs.count - 1
        while first > 0 && timestampsNs[first - 1] >= windowStartNs {
            first -= 1
        }
        let count = timestampsNs.count - first
        if count < 2 { return 0.0 }
        let oldestNs = timestampsNs[first]
        let durationNs = newestNs - oldestNs
        return durationNs > 0 ? Double(count - 1) * 1_000_000_000.0 / Double(durationNs) : 0.0
    }

    public func getLastBurstAccelAcRms() -> Double {
        lock.lock()
        defer { lock.unlock() }
        return lastBurstAccelAcRms
    }

    // MARK: Per-burst RMS median

    /// Segments the window into contiguous `STATE_ON` runs (split whenever `burstId` changes),
    /// takes the RMS of the **full** accelerometer magnitude (gravity included) per burst, and
    /// returns the median across bursts.
    public func computeAccelRmsOnMedian(startNs startElapsedNs: Int64, endNs endElapsedNs: Int64) -> Double {
        if startElapsedNs <= 0 || endElapsedNs <= startElapsedNs { return 0.0 }
        lock.lock()
        let snapshot = samples
        lock.unlock()

        var burstRmsValues: [Double] = []
        var currentBurstId = Int.min
        var sumSquares: Double = 0
        var count = 0

        for sample in snapshot {
            if sample.tElapsedNs < startElapsedNs || sample.tElapsedNs > endElapsedNs {
                continue
            }
            if sample.vibState != VibrationBurstController.STATE_ON {
                if count > 0 {
                    burstRmsValues.append((sumSquares / Double(count)).squareRoot())
                    sumSquares = 0
                    count = 0
                    currentBurstId = Int.min
                }
                continue
            }
            if currentBurstId != Int.min && sample.burstId != currentBurstId && count > 0 {
                burstRmsValues.append((sumSquares / Double(count)).squareRoot())
                sumSquares = 0
                count = 0
            }
            currentBurstId = sample.burstId
            // Java evaluates this in `float` and widens on assignment to double; mirrored here.
            let magnitudeSquared: Float =
                sample.accelX * sample.accelX
                + sample.accelY * sample.accelY
                + sample.accelZ * sample.accelZ
            sumSquares += Double(magnitudeSquared)
            count += 1
        }
        if count > 0 {
            burstRmsValues.append((sumSquares / Double(count)).squareRoot())
        }
        if burstRmsValues.isEmpty { return 0.0 }

        burstRmsValues.sort()
        let middle = burstRmsValues.count / 2
        if burstRmsValues.count % 2 == 1 {
            return burstRmsValues[middle]
        }
        return (burstRmsValues[middle - 1] + burstRmsValues[middle]) / 2.0
    }

    // MARK: CSV

    /// Locale-independent `%.6f`, matching Java's `String.format(Locale.US, ...)`.
    private static let posixLocale = Locale(identifier: "en_US_POSIX")

    /// Java's `%.6f` rounds HALF_UP; C's `printf` (which `String(format:)` uses) rounds
    /// half-to-even. They diverge only on exact ties.
    ///
    /// A tie at the 6th decimal requires the value to be an *odd multiple of 1/128* — precisely
    /// the shape quantized IMU readings take — so those are detected exactly and rounded away
    /// from zero using integer arithmetic. Everything else defers to `printf`, which is
    /// correctly rounded and therefore already agrees with Java.
    private static func f6(_ value: Float) -> String {
        let d = Double(value)
        if d.isNaN { return "NaN" }
        if d.isInfinite { return d > 0 ? "Infinity" : "-Infinity" }

        let scaled = d * 128.0
        let isTie = scaled == scaled.rounded()
            && abs(scaled).truncatingRemainder(dividingBy: 2.0) == 1.0
        guard isTie else {
            return String(format: "%.6f", locale: posixLocale, d)
        }

        // |d| = k/128 with k odd ⇒ |d| × 1e6 = (k × 15625) / 2, exactly one half above an
        // integer. HALF_UP magnitude in millionths is therefore (k × 15625 + 1) / 2.
        let k = abs(scaled)
        let millionths = Int64((k * 15625.0 + 1.0) / 2.0)
        let integerPart = millionths / 1_000_000
        let fractionPart = millionths % 1_000_000
        let sign = d < 0 ? "-" : ""
        return sign + String(integerPart) + "." + String(format: "%06lld", fractionPart)
    }

    public func buildCsv() -> String {
        lock.lock()
        let snapshot = samples
        lock.unlock()

        var csv = ImuRecorder.CSV_HEADER
        csv.reserveCapacity(ImuRecorder.CSV_HEADER.count + snapshot.count * 96)
        for s in snapshot {
            let fields: [String] = [
                String(s.tElapsedNs),
                ImuRecorder.f6(s.accelX),
                ImuRecorder.f6(s.accelY),
                ImuRecorder.f6(s.accelZ),
                ImuRecorder.f6(s.gyroX),
                ImuRecorder.f6(s.gyroY),
                ImuRecorder.f6(s.gyroZ),
                String(s.vibState),
                String(s.burstId),
                String(s.phase)
            ]
            csv += fields.joined(separator: ", ")
            csv += "\n"
        }
        return csv
    }

    public func getSampleCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return samples.count
    }

    // MARK: Clock helpers

    /// CoreMotion `timestamp` is seconds since boot; ×1e9 for nanosecond parity with
    /// Android's `SensorEvent.timestamp`.
    private static func nanoseconds(from timestamp: TimeInterval) -> Int64 {
        timestamp > 0 ? Int64(timestamp * 1_000_000_000.0) : 0
    }

    /// Same monotonic base as CoreMotion timestamps (mirrors `SystemClock.elapsedRealtimeNanos`,
    /// except that iOS uptime excludes time spent in deep sleep).
    private static func uptimeNanos() -> Int64 {
        Int64(ProcessInfo.processInfo.systemUptime * 1_000_000_000.0)
    }
}
