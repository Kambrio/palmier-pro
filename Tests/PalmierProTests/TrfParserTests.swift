import Testing
import Foundation
@testable import PalmierPro

struct TrfParserTests {
    /// Build a minimal synthetic .trf blob and verify exact parsed values.
    /// Layout: "TRF" + ver(1) + 3×int32(config) + double(config) + frameRecord×N.
    /// frameRecord: int32 frameNum, int32 count, count × { int16×5, double×2 }.
    @Test func parseSyntheticBlob() throws {
        var bytes = [UInt8]()

        // Header: "TRF1"
        bytes += [0x54, 0x52, 0x46, 0x31]  // T R F 1

        // Config: accuracy=15 (int32 LE), shakiness=6 (int32 LE), stepSize=6 (int32 LE)
        func appendI32(_ v: Int32) { withUnsafeBytes(of: v.littleEndian) { bytes += $0 } }
        func appendF64(_ v: Double) { withUnsafeBytes(of: v) { bytes += $0 } }
        func appendI16(_ v: Int16) { withUnsafeBytes(of: v.littleEndian) { bytes += $0 } }

        appendI32(15)   // accuracy
        appendI32(6)    // shakiness
        appendI32(6)    // stepSize
        appendF64(0.25) // contrastThreshold

        // Frame 1: frameNum=1, count=0 (first frame has no motions)
        appendI32(1)
        appendI32(0)

        // Frame 2: frameNum=2, count=2, two known motions.
        appendI32(2)
        appendI32(2)

        // Motion 1: vx=10, vy=5, fx=100, fy=200, fsize=8, contrast=0.8, match=0.9
        appendI16(10); appendI16(5); appendI16(100); appendI16(200); appendI16(8)
        appendF64(0.8); appendF64(0.9)

        // Motion 2: vx=-3, vy=7, fx=150, fy=80, fsize=4, contrast=0.6, match=0.7
        appendI16(-3); appendI16(7); appendI16(150); appendI16(80); appendI16(4)
        appendF64(0.6); appendF64(0.7)

        let data = Data(bytes)
        guard let frames = TrfParser.parse(data) else {
            Issue.record("parse returned nil")
            return
        }

        #expect(frames.count == 2, "expected 2 frames, got \(frames.count)")

        // Frame 1: 0 motions.
        #expect(frames[0].frameNum == 1)
        #expect(frames[0].motions.isEmpty)

        // Frame 2: 2 motions with exact values.
        #expect(frames[1].frameNum == 2)
        #expect(frames[1].motions.count == 2)

        let m1 = frames[1].motions[0]
        #expect(m1.vx == 10)
        #expect(m1.vy == 5)
        #expect(m1.fx == 100)
        #expect(m1.fy == 200)
        #expect(abs(m1.contrast - 0.8) < 1e-9)
        #expect(abs(m1.match - 0.9) < 1e-9)

        let m2 = frames[1].motions[1]
        #expect(m2.vx == -3)
        #expect(m2.vy == 7)
        #expect(m2.fx == 150)
        #expect(m2.fy == 80)
        #expect(abs(m2.contrast - 0.6) < 1e-9)
        #expect(abs(m2.match - 0.7) < 1e-9)
    }

    @Test func returnsNilForInvalidMagic() {
        let bad = Data([0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07,
                        0x08, 0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x0E, 0x0F,
                        0x10, 0x11, 0x12, 0x13, 0x14, 0x15, 0x16, 0x17])
        #expect(TrfParser.parse(bad) == nil)
    }

    @Test func returnsNilForTooShort() {
        // Valid magic but truncated.
        let short = Data([0x54, 0x52, 0x46, 0x31, 0x01, 0x02])
        #expect(TrfParser.parse(short) == nil)
    }
}
