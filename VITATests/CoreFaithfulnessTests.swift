import XCTest
@testable import VITA

/// Faithfulness tests for the pure numeric core ported from the Android app.
/// Golden values are computed independently from the published coefficients.
final class CoreFaithfulnessTests: XCTestCase {

    private let tol = 1e-9

    // MARK: RealtimeMapPpModels — RTBP

    func testPredictRtbpGoldenValues() {
        // Features: A=5, HR=75, V2P_relTTP=-0.5, P2V_relTTP=-0.5
        let p = RealtimeMapPpModels.predictRtbp(5, 75, -0.5, -0.5)
        XCTAssertEqual(p.mapModelRaw, 98.15267502321678, accuracy: 1e-6)
        XCTAssertEqual(p.ppModelRaw, 30.20956043610077, accuracy: 1e-6)
        XCTAssertEqual(p.dbpModelRaw, 88.08282154451653, accuracy: 1e-6)
        XCTAssertEqual(p.sbpModelRaw, 118.2923819806173, accuracy: 1e-6)
        // Within physiological clamps and RTBP does not apply minimum PP.
        XCTAssertEqual(p.sbpFinal, 118.2923819806173, accuracy: 1e-6)
        XCTAssertEqual(p.dbpFinal, 88.08282154451653, accuracy: 1e-6)
    }

    func testMapPpToSbpDbpReconstructionIdentity() {
        let p = RealtimeMapPpModels.predictRtbp(3.2, 68, -0.42, -0.55)
        // DBP = MAP - PP/3, SBP = DBP + PP
        XCTAssertEqual(p.dbpModelRaw, p.mapModelRaw - p.ppModelRaw / 3.0, accuracy: tol)
        XCTAssertEqual(p.sbpModelRaw, p.dbpModelRaw + p.ppModelRaw, accuracy: tol)
    }

    func testSinBpDResidualAugmentsRtbpIntercept() {
        // At E=0 the SinBP(D) MAP/PP intercepts equal RTBP intercept + residual intercept.
        let combinedMap = RealtimeMapPpModels.getSinBpDCombinedMapCoefficients()
        let combinedPp = RealtimeMapPpModels.getSinBpDCombinedPpCoefficients()
        let rtbpMap = RealtimeMapPpModels.getRtbpMapCoefficients()
        let rtbpPp = RealtimeMapPpModels.getRtbpPpCoefficients()
        let resMap = RealtimeMapPpModels.getSinBpDResidualMapCoefficients()
        let resPp = RealtimeMapPpModels.getSinBpDResidualPpCoefficients()
        XCTAssertEqual(combinedMap[0], rtbpMap[0] + resMap[0], accuracy: tol)
        XCTAssertEqual(combinedPp[0], rtbpPp[0] + resPp[0], accuracy: tol)
        XCTAssertEqual(combinedMap[5], resMap[1], accuracy: tol)
        XCTAssertEqual(combinedPp[5], resPp[1], accuracy: tol)
    }

    func testSinBpMMinimumPulsePressureAndClamp() {
        // Force a degenerate feature set; SinBP(M) enforces min PP 20 and clamps SBP/DBP.
        let p = RealtimeMapPpModels.predictSinBpM(0, 0, 0, 0, 0)
        XCTAssertGreaterThanOrEqual(p.sbpFinal - p.dbpFinal, 20.0 - 1e-9)
        XCTAssertGreaterThanOrEqual(p.sbpFinal, 60.0)
        XCTAssertLessThanOrEqual(p.sbpFinal, 200.0)
        XCTAssertGreaterThanOrEqual(p.dbpFinal, 40.0)
        XCTAssertLessThanOrEqual(p.dbpFinal, 150.0)
    }

    // MARK: BPPostProcessor

    func testPostProcessorFirstSampleSeedsThenSmooths() {
        let pp = BPPostProcessor(.rtbp)
        // First apply: smoothed == raw.
        let r1 = pp.apply(120, 80)
        XCTAssertEqual(r1.mapSmoothed, (120 + 2 * 80) / 3.0, accuracy: tol)   // MAP raw
        XCTAssertEqual(r1.ppSmoothed, 120 - 80, accuracy: tol)                 // PP raw
        XCTAssertEqual(r1.postprocessApplied, 1)

        // Second apply: EMA with alpha_map=0.30, alpha_pp=0.50.
        let map1 = (120 + 2 * 80) / 3.0
        let pp1 = 40.0
        let r2 = pp.apply(130, 90)
        let map2raw = (130 + 2 * 90) / 3.0
        let pp2raw = 40.0
        XCTAssertEqual(r2.mapSmoothed, 0.30 * map2raw + 0.70 * map1, accuracy: tol)
        XCTAssertEqual(r2.ppSmoothed, 0.50 * pp2raw + 0.50 * pp1, accuracy: tol)
        // Recombination
        XCTAssertEqual(r2.dbpSmoothed, r2.mapSmoothed - r2.ppSmoothed / 3.0, accuracy: tol)
        XCTAssertEqual(r2.sbpSmoothed, r2.dbpSmoothed + r2.ppSmoothed, accuracy: tol)
    }

    func testPostProcessorAlphas() {
        XCTAssertEqual(BPPostProcessor.getAlphaMap(), 0.30, accuracy: tol)
        XCTAssertEqual(BPPostProcessor.getAlphaPp(), 0.50, accuracy: tol)
    }

    // MARK: SignalProcessingUtils

    func testRobustAverageTrimsOutlier() {
        // median = 100; MAD small; 1000 is trimmed.
        let avg = SignalProcessingUtils.robustAverage([100, 101, 99, 100, 1000])
        XCTAssertEqual(avg, (100.0 + 101.0 + 99.0 + 100.0) / 4.0, accuracy: tol)
    }

    func testRelTtpConsistency() {
        XCTAssertEqual(SignalProcessingUtils.getRelTtpConsistencyReason(-0.5, -0.5), "ok")
        XCTAssertEqual(SignalProcessingUtils.getRelTtpConsistencyReason(-0.2, -0.2), "rel_ttp_sum_out_of_range")
        XCTAssertEqual(SignalProcessingUtils.getRelTtpConsistencyReason(.nan, -0.5), "invalid_rel_ttp")
    }

    func testInvalidBpReason() {
        XCTAssertEqual(SignalProcessingUtils.getInvalidBPReason(120, 80), "ok")
        XCTAssertEqual(SignalProcessingUtils.getInvalidBPReason(50, 40), "sbp_out_of_range")
        XCTAssertEqual(SignalProcessingUtils.getInvalidBPReason(120, 105), "pulse_pressure_out_of_range")
    }

    func testResampleBeatLinear() {
        let r = SignalProcessingUtils.resampleBeat([0, 10], 3)
        XCTAssertEqual(r[0], 0, accuracy: tol)
        XCTAssertEqual(r[1], 5, accuracy: tol)
        XCTAssertEqual(r[2], 10, accuracy: tol)
    }

    // MARK: PeakInterpolationUtils

    func testPeakInterpolationSymmetricHasZeroDelta() {
        // Symmetric neighbours → delta 0 → base time returned.
        let t = PeakInterpolationUtils.interpolatePeakTimeMs(1.0, 2.0, 1.0, 1000, 30.0)
        XCTAssertEqual(t, 1000)
    }

    func testPeakInterpolationSkewShiftsTowardHigherNeighbour() {
        // right > left → peak later → positive delta.
        let t = PeakInterpolationUtils.interpolatePeakTimeMs(1.0, 3.0, 2.0, 1000, 30.0)
        XCTAssertGreaterThanOrEqual(t, 1000)
    }

    // MARK: FeatureClampUtils

    func testFeatureClampRecordsReason() {
        var reason = ""
        let v = FeatureClampUtils.clampFeature("A", 100.0, 1.0, 9.0, &reason)
        XCTAssertEqual(v, 9.0, accuracy: tol)
        XCTAssertEqual(reason, "A:100.0000->9.0000")
        XCTAssertEqual(FeatureClampUtils.countFeatureClampSegments(reason), 1)
    }

    // MARK: End-to-end synthetic beat pipeline (Logic1 + RealtimeBP)

    func testSyntheticSineProducesPlausibleHeartRate() {
        // Deterministic clock so peak timing is reproducible.
        SystemClockMs.override = 0
        defer { SystemClockMs.override = nil }

        let logic = Logic1()
        logic.updateISO(600)

        // 60 BPM => 1000 ms IBI => 30 samples per beat at 30 fps.
        let fps = 30.0
        let periodSamples = 30
        var t: Int64 = 0
        var lastHr = 0.0
        var nonNil = 0
        var ibiChanges = 0
        var minC = Double.infinity
        var maxC = -Double.infinity
        var lastIbi = -1.0
        for i in 0..<(periodSamples * 40) {
            let phase = 2.0 * Double.pi * Double(i % periodSamples) / Double(periodSamples)
            // PPG-like asymmetric beat (sharp systolic upstroke) so peaks are unique — a
            // pure symmetric sine produces tied flat tops that defeat the strict peak rule.
            let green = 15.0 + 8.0 * sin(phase) + 3.0 * sin(2.0 * phase + 0.3)
            SystemClockMs.override = t
            logic.setCurrentFrameTimestampMs(t)
            if let r = logic.processGreenValueData(green) {
                nonNil += 1
                minC = min(minC, r.getCorrectedGreenValue())
                maxC = max(maxC, r.getCorrectedGreenValue())
                if r.getIbi() != lastIbi { ibiChanges += 1; lastIbi = r.getIbi() }
                if r.getHeartRate() > 0 { lastHr = r.getHeartRate() }
            }
            t += Int64(1000.0 / fps)
        }
        // A 60 BPM synthetic wave should detect a heart rate in a physiological band.
        XCTAssertGreaterThan(lastHr, 40.0,
            "diag: nonNil=\(nonNil) ibiChanges=\(ibiChanges) corrRange=[\(minC),\(maxC)] lastIbi=\(lastIbi) HR=\(lastHr)")
        XCTAssertLessThan(lastHr, 120.0)
    }
}
