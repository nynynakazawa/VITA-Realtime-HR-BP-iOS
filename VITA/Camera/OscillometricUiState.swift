import Foundation

/// Latest touch geometry for one frame (mirrors Java `TouchFrameSnapshot`).
///
/// iOS note: UIKit exposes far less contact information than Android's `MotionEvent`
/// (no true touch major/minor axes, no contact area, force only on supported hardware),
/// so these values are approximated from `UITouch` where possible. They are recorded and
/// displayed but — exactly as on Android — they are NOT part of the quality gate.
public struct TouchFrameSnapshot {
    public var cx: Double = 0
    public var cy: Double = 0
    public var major: Double = 0
    public var minor: Double = 0
    public var size: Double = 0
    public var pressure: Double = 0
    public var valid: Bool = false
    public var contactArea: Double = 0
    public var rawContactArea: Double = 0
    public var inZoneContactArea: Double = 0

    public init() {}
}

/// Faithful port of Java `GreenValueAnalyzer.OscillometricUiState`.
/// Field order matches the Java constructor so the mapping stays auditable.
public struct OscillometricUiState {
    public let phase: Int
    public let pressTarget: Double
    public let currentPressProgress: Double
    public let contactArea: Double
    public let rawContactArea: Double
    public let inZoneContactArea: Double
    public let yMean: Double
    public let uMean: Double
    public let vMean: Double
    public let touchPressure: Double
    public let touchCx: Double
    public let touchCy: Double
    public let touchMajor: Double
    public let touchMinor: Double
    public let greenValue: Double
    public let dcGreenValue: Double
    public let qualityPassed: Bool
    public let amplitudePassed: Bool
    public let exposurePassed: Bool
    public let exposureStatus: String
    public let positionPassed: Bool
    public let areaPassed: Bool
    public let areaStatus: String
    public let touchValid: Bool
    public let phaseRemainingMs: Int64
    public let imuHz: Double
    public let imuVibRms: Double

    /// Phase name used by the sensor-info row (`phase: <name> (<n>)`).
    public var phaseName: String {
        switch phase {
        case GreenValueAnalyzer.PHASE_PLACEMENT: return "placement"
        case GreenValueAnalyzer.PHASE_REST: return "rest"
        case GreenValueAnalyzer.PHASE_COLD: return "cold"
        case GreenValueAnalyzer.PHASE_RECOVERY: return "recovery"
        default: return "unknown"
        }
    }

    /// Cold-pressor protocol instruction text (mirrors `MainActivity.formatPhaseInstruction`).
    public var phaseInstruction: String {
        let seconds = Int((Double(phaseRemainingMs) / 1000.0).rounded(.up))
        switch phase {
        case GreenValueAnalyzer.PHASE_PLACEMENT:
            return "指でカメラを軽く覆ってください（押さない）\n品質OKを保ってください（あと\(seconds)秒キープ）"
        case GreenValueAnalyzer.PHASE_REST:
            return "安静にしてください（あと\(seconds)秒）"
        case GreenValueAnalyzer.PHASE_COLD:
            return "氷水に手を入れてください（測定する指はそのまま）\nあと\(seconds)秒"
        case GreenValueAnalyzer.PHASE_RECOVERY:
            return "手を出して安静に（あと\(seconds)秒）"
        default:
            return "指でカメラを軽く覆ってください（押さない）"
        }
    }

    /// Quality line: `A:%s Exp:%s Pos:%s Touch:%s 面積:%s` + NG reasons.
    public var qualityText: String {
        let a = amplitudePassed ? "OK" : "弱い"
        let pos = positionPassed ? "OK" : "ずれ"
        let touch = touchValid ? "ON" : "OFF"
        var line = "A:\(a) Exp:\(exposureStatus) Pos:\(pos) Touch:\(touch) 面積:\(areaStatus)"
        var reasons: [String] = []
        if !amplitudePassed { reasons.append("脈波が弱い") }
        if !exposurePassed { reasons.append(exposureStatus) }
        if !positionPassed { reasons.append("位置ずれ") }
        if !touchValid { reasons.append("Touch OFF") }
        if !areaPassed { reasons.append("面積\(areaStatus)") }
        if !reasons.isEmpty {
            line += "\nNG理由: " + reasons.joined(separator: "・")
        }
        return line
    }
}
