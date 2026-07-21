import XCTest
@testable import VITA

final class SessionRecorderTests: XCTestCase {

    func testFrameAndSinWaveBackfillStayAligned() {
        let recorder = SessionRecorder()
        let yuv = SessionRecorder.YuvMeans(yMean: 100, uMean: 110, vMean: 120,
                                            rMean: 130, gMean: 140, bMean: 150)
        let touch = SessionRecorder.TouchFrameSnapshot(contactArea: 12, pressure: 0.5,
                                                        cx: 10, cy: 20, major: 30,
                                                        minor: 25, valid: true)

        recorder.recordWaveFrame(frameTimestampMs: 1_000,
                                 greenValue: 140,
                                 rawGreen: 141,
                                 sinWave: 0,
                                 yuvMeans: yuv,
                                 touch: touch,
                                 phase: SessionRecorder.PHASE_REST,
                                 pressTarget: 0.75,
                                 elapsedNs: 10_000,
                                 callbackElapsedNs: 11_000,
                                 vibState: SessionRecorder.VIB_STATE_ON,
                                 burstId: 4)
        recorder.recordSinWaveFrame(amplitude: 2, mean: 3, ibi: 1_000, timestampMs: 1_000)

        recorder.backfillSinWave(at: 0,
                                 value: 145,
                                 amplitude: 8,
                                 mean: 9,
                                 ibi: 950,
                                 timestampMs: 1_001)

        XCTAssertEqual(recorder.recValue.count, 1)
        XCTAssertEqual(recorder.recSinWave.count, recorder.recValue.count)
        XCTAssertEqual(recorder.recSinAmplitude, [8])
        XCTAssertEqual(recorder.recSinMean, [9])
        XCTAssertEqual(recorder.recSinIBI, [950])
        XCTAssertEqual(recorder.recSinTs, [1_001])
        XCTAssertTrue(CsvWriters.buildGreenWithSinWaveCsv(recorder).contains("145.00, 145.00, 8.00, 9.00, 950.00"))
    }

    func testBeatContextMedianAndVibrationDutyUseClosedFrameWindow() {
        let recorder = SessionRecorder()
        let frameData: [(Int64, Double, Int)] = [(100, 1, SessionRecorder.VIB_STATE_ON),
                                                   (200, 5, SessionRecorder.VIB_STATE_OFF),
                                                   (300, 3, SessionRecorder.VIB_STATE_ON)]

        for (timestamp, contactArea, vibState) in frameData {
            recorder.recordWaveFrame(frameTimestampMs: timestamp,
                                     greenValue: contactArea,
                                     rawGreen: contactArea,
                                     sinWave: 0,
                                     yuvMeans: SessionRecorder.YuvMeans(yMean: contactArea),
                                     touch: SessionRecorder.TouchFrameSnapshot(contactArea: contactArea),
                                     phase: SessionRecorder.PHASE_COLD,
                                     pressTarget: 0.5,
                                     elapsedNs: timestamp * 1_000,
                                     callbackElapsedNs: timestamp * 1_000,
                                     vibState: vibState,
                                     burstId: 1)
        }

        recorder.recordBeat(timestampMs: 300,
                            beatIndex: 1,
                            modeIndex: 2,
                            camera: SessionRecorder.CameraMetadataSnapshot(),
                            isValidBeat: 1,
                            artifactFlag: 0,
                            m1: SessionRecorder.M1Block(),
                            m2: SessionRecorder.M2Block(),
                            m3: SessionRecorder.M3Block(),
                            imuVibRmsOnMedian: 0.25,
                            vibDuty: 0,
                            currentPhase: SessionRecorder.PHASE_COLD)

        XCTAssertEqual(recorder.recBeatMedianContactArea.count, 1)
        XCTAssertEqual(recorder.recBeatMedianContactArea[0], 3, accuracy: 1e-12)
        XCTAssertEqual(recorder.recBeatMedianYMean.count, 1)
        XCTAssertEqual(recorder.recBeatMedianYMean[0], 3, accuracy: 1e-12)
        XCTAssertEqual(recorder.recBeatPhase, [SessionRecorder.PHASE_COLD])
        XCTAssertEqual(recorder.computeVibDutyForBeat(0), 2.0 / 3.0, accuracy: 1e-12)

        recorder.backfillBeatVibDuty(at: 0, value: recorder.computeVibDutyForBeat(0))
        XCTAssertEqual(recorder.recBeatVibDuty.count, 1)
        XCTAssertEqual(recorder.recBeatVibDuty[0], 2.0 / 3.0, accuracy: 1e-12)
    }
}
