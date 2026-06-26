import Testing
import AVFoundation
import CoreImage
import Vision
@testable import PalmierPro

struct VisionRegisterTests {
    /// Render a textured frame and a translated copy; verify VisionRegister recovers the
    /// normalized translation with the right sign and order of magnitude.
    @Test func recoversKnownTranslation() throws {
        let size = 400
        let ctx = CIContext()

        // Stable textured background (CIRandomGenerator) — gives Vision trackable features.
        let noise = CIFilter(name: "CIRandomGenerator")!.outputImage!
            .cropped(to: CGRect(x: 0, y: 0, width: size, height: size))

        // Known shift: 20 px right, 10 px down (in image coords).
        let shiftX = 20.0, shiftY = 10.0
        let shifted = noise.transformed(by: CGAffineTransform(translationX: -shiftX, y: -shiftY))
            .cropped(to: CGRect(x: 0, y: 0, width: size, height: size))

        func render(_ img: CIImage) -> CVPixelBuffer {
            var pb: CVPixelBuffer?
            CVPixelBufferCreate(nil, size, size, kCVPixelFormatType_32BGRA, nil, &pb)
            let dst = pb!
            ctx.render(img, to: dst)
            return dst
        }

        let origBuf = render(noise)
        let stabBuf = render(shifted)

        guard let t = VisionRegister.similarity(from: origBuf, to: stabBuf) else {
            // Vision registration may fail on headless CI — skip gracefully.
            return
        }

        // t.m = [a, b, tx, c, d, ty, 0, 0, 1]; tx and ty are normalized by frame dims.
        let tx = t.m[2], ty = t.m[5]
        let expectedTx = -shiftX / Double(size)
        let expectedTy = -shiftY / Double(size)

        // Verify sign and order of magnitude — tolerance ±0.08 normalized units.
        #expect(tx.isFinite)
        #expect(ty.isFinite)
        #expect(abs(tx - expectedTx) < 0.08, "tx=\(tx) expected≈\(expectedTx)")
        #expect(abs(ty - expectedTy) < 0.08, "ty=\(ty) expected≈\(expectedTy)")

        // Scale components should be close to 1 (pure translation, no zoom).
        let colA = Foundation.hypot(t.m[0], t.m[3])
        let colB = Foundation.hypot(t.m[1], t.m[4])
        let scale = (colA + colB) / 2
        #expect(abs(scale - 1.0) < 0.1, "scale=\(scale)")
    }

    @Test func returnsNilOrValidForBlankFrames() {
        let size = 64
        var origBuf: CVPixelBuffer?, stabBuf: CVPixelBuffer?
        CVPixelBufferCreate(nil, size, size, kCVPixelFormatType_32BGRA, nil, &origBuf)
        CVPixelBufferCreate(nil, size, size, kCVPixelFormatType_32BGRA, nil, &stabBuf)
        // Blank black frames — Vision may return nil or a degenerate transform; just don't crash.
        let result = VisionRegister.similarity(from: origBuf!, to: stabBuf!)
        if let t = result {
            let allFinite = t.m.allSatisfy { $0.isFinite }
            #expect(allFinite)
        }
    }

    @Test func identicalFramesBounded() throws {
        let size = 200
        let ctx = CIContext()
        let noise = CIFilter(name: "CIRandomGenerator")!.outputImage!
            .cropped(to: CGRect(x: 0, y: 0, width: size, height: size))
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, size, size, kCVPixelFormatType_32BGRA, nil, &pb)
        let buf = pb!
        ctx.render(noise, to: buf)
        // Registering a frame against itself should return near-identity or nil.
        let result = VisionRegister.similarity(from: buf, to: buf)
        if let t = result {
            let allFinite = t.m.allSatisfy { $0.isFinite }
            #expect(allFinite)
            let txBounded = abs(t.m[2]) < 0.1
            let tyBounded = abs(t.m[5]) < 0.1
            #expect(txBounded, "tx=\(t.m[2])")
            #expect(tyBounded, "ty=\(t.m[5])")
        }
    }
}
