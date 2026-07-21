import XCTest
@testable import VITA

final class YuvGreenExtractorTests: XCTestCase {

    /// Builds separate-plane 420 buffers (Android YUV_420_888 style) filled with
    /// constant Y/U/V, runs the extractor, and returns the means.
    private func extractConstant(width: Int, height: Int, yVal: UInt8, uVal: UInt8, vVal: UInt8) -> YuvMeans {
        var yBuf = [UInt8](repeating: yVal, count: width * height)
        var uBuf = [UInt8](repeating: uVal, count: (width / 2) * (height / 2))
        var vBuf = [UInt8](repeating: vVal, count: (width / 2) * (height / 2))
        return yBuf.withUnsafeBufferPointer { yp in
            uBuf.withUnsafeBufferPointer { up in
                vBuf.withUnsafeBufferPointer { vp in
                    let y = PlaneDescriptor(base: yp.baseAddress!, limit: yp.count, rowStride: width, pixelStride: 1)
                    let u = PlaneDescriptor(base: up.baseAddress!, limit: up.count, rowStride: width / 2, pixelStride: 1)
                    let v = PlaneDescriptor(base: vp.baseAddress!, limit: vp.count, rowStride: width / 2, pixelStride: 1)
                    return YuvGreenExtractor.extract(width: width, height: height, yPlane: y, uPlane: u, vPlane: v)
                }
            }
        }
    }

    func testGreyConstantReconstruction() {
        // Y=200,U=V=128 → c=184,d=e=0 → R=G=B=298*184/256 = 214.1875
        let m = extractConstant(width: 240, height: 180, yVal: 200, uVal: 128, vVal: 128)
        XCTAssertEqual(m.yMean, 200, accuracy: 1e-9)
        XCTAssertEqual(m.uMean, 128, accuracy: 1e-9)
        XCTAssertEqual(m.vMean, 128, accuracy: 1e-9)
        XCTAssertEqual(m.rMean, 214.1875, accuracy: 1e-9)
        XCTAssertEqual(m.gMean, 214.1875, accuracy: 1e-9)
        XCTAssertEqual(m.bMean, 214.1875, accuracy: 1e-9)
    }

    func testColorReconstructionBT601() {
        // Y=150,U=100,V=120 → c=134,d=-28,e=-8
        // R=(298*134+409*-8)/256=143.203125, G=(298*134+2800+1664)/256=173.421875, B=(298*134-14448)/256=99.546875
        let m = extractConstant(width: 240, height: 180, yVal: 150, uVal: 100, vVal: 120)
        XCTAssertEqual(m.rMean, 143.203125, accuracy: 1e-9)
        XCTAssertEqual(m.gMean, 173.421875, accuracy: 1e-9)
        XCTAssertEqual(m.bMean, 99.546875, accuracy: 1e-9)
    }

    func testEmptyReturnsZero() {
        var y = [UInt8](repeating: 0, count: 4)
        let m = y.withUnsafeBufferPointer { yp -> YuvMeans in
            let p = PlaneDescriptor(base: yp.baseAddress!, limit: 0, rowStride: 0, pixelStride: 1)
            return YuvGreenExtractor.extract(width: 0, height: 0, yPlane: p, uPlane: p, vPlane: p)
        }
        XCTAssertEqual(m.gMean, 0, accuracy: 1e-9)
    }
}
