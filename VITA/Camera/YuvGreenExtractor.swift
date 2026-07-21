import Foundation

/// Immutable ROI YUV/RGB means (mirrors Java `GreenValueAnalyzer.YuvMeans`).
public struct YuvMeans {
    public let yMean: Double
    public let uMean: Double
    public let vMean: Double
    public let rMean: Double
    public let gMean: Double
    public let bMean: Double

    public init(yMean: Double, uMean: Double, vMean: Double, rMean: Double, gMean: Double, bMean: Double) {
        self.yMean = yMean
        self.uMean = uMean
        self.vMean = vMean
        self.rMean = rMean
        self.gMean = gMean
        self.bMean = bMean
    }

    public static let zero = YuvMeans(yMean: 0, uMean: 0, vMean: 0, rMean: 0, gMean: 0, bMean: 0)
}

/// Describes one image plane's memory layout for direct byte sampling.
/// For an iOS biplanar 420 buffer, Cb is (base, rowStride, pixelStride=2) and
/// Cr is (base+1, rowStride, pixelStride=2) into the same chroma plane.
public struct PlaneDescriptor {
    public let base: UnsafePointer<UInt8>
    public let limit: Int          // number of valid bytes addressable from `base`
    public let rowStride: Int
    public let pixelStride: Int

    public init(base: UnsafePointer<UInt8>, limit: Int, rowStride: Int, pixelStride: Int) {
        self.base = base
        self.limit = limit
        self.rowStride = rowStride
        self.pixelStride = pixelStride
    }
}

/// Faithful port of `GreenValueAnalyzer.getRoiYuvMeans` (the PPG signal extractor).
///
/// Averages Y, Cb, Cr over the centre ROI (30% inset each side → central 40%×40%),
/// sampling every 4th pixel/row, then reconstructs R/G/B with the exact Android
/// integer BT.601 limited-range matrix. The green channel `gMean` is the PPG signal.
public enum YuvGreenExtractor {

    public static let ROI_CENTER_INSET_RATIO = 0.30
    public static let ROI_SAMPLE_STRIDE = 4

    public static func extract(width: Int,
                               height: Int,
                               yPlane: PlaneDescriptor,
                               uPlane: PlaneDescriptor,
                               vPlane: PlaneDescriptor) -> YuvMeans {
        let xStart = Int(Double(width) * ROI_CENTER_INSET_RATIO)
        let xEnd = width - xStart
        let yStart = Int(Double(height) * ROI_CENTER_INSET_RATIO)
        let yEnd = height - yStart

        var ySum = 0
        var uSum = 0
        var vSum = 0
        var count = 0

        var y = yStart
        while y < yEnd {
            var x = xStart
            while x < xEnd {
                let yIndex = y * yPlane.rowStride + x * yPlane.pixelStride
                let uIndex = (y / 2) * uPlane.rowStride + (x / 2) * uPlane.pixelStride
                let vIndex = (y / 2) * vPlane.rowStride + (x / 2) * vPlane.pixelStride
                if yIndex >= yPlane.limit || uIndex >= uPlane.limit || vIndex >= vPlane.limit {
                    x += ROI_SAMPLE_STRIDE
                    continue
                }
                ySum += Int(yPlane.base[yIndex])
                uSum += Int(uPlane.base[uIndex])
                vSum += Int(vPlane.base[vIndex])
                count += 1
                x += ROI_SAMPLE_STRIDE
            }
            y += ROI_SAMPLE_STRIDE
        }

        if count == 0 {
            return YuvMeans.zero
        }

        let yMean = Double(ySum) / Double(count)
        let uMean = Double(uSum) / Double(count)
        let vMean = Double(vSum) / Double(count)

        // Android integer BT.601 limited-range YUV→RGB.
        let c = yMean - 16.0
        let d = uMean - 128.0
        let e = vMean - 128.0
        let rMean = clampColor((298.0 * c + 409.0 * e) / 256.0)
        let gMean = clampColor((298.0 * c - 100.0 * d - 208.0 * e) / 256.0)
        let bMean = clampColor((298.0 * c + 516.0 * d) / 256.0)

        return YuvMeans(yMean: yMean, uMean: uMean, vMean: vMean, rMean: rMean, gMean: gMean, bMean: bMean)
    }

    static func clampColor(_ value: Double) -> Double {
        if value < 0.0 { return 0.0 }
        if value > 255.0 { return 255.0 }
        return value
    }
}
