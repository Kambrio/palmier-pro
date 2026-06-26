import AVFoundation
import Vision
import simd

enum VisionRegister {
    /// Homography mapping `from` onto `to` as a NORMALIZED StabFrameTransform (translation ÷ frame
    /// dims; 2×2 rotation/scale kept). nil if registration fails or is non-finite/degenerate.
    static func similarity(from: CVPixelBuffer, to: CVPixelBuffer) -> StabFrameTransform? {
        let w = Double(CVPixelBufferGetWidth(to)), h = Double(CVPixelBufferGetHeight(to))
        let handler = VNSequenceRequestHandler()
        let req = VNHomographicImageRegistrationRequest(targetedCVPixelBuffer: to)
        guard (try? handler.perform([req], on: from)) != nil,
              let obs = req.results?.first as? VNImageHomographicAlignmentObservation else { return nil }
        let m = obs.warpTransform
        // simd_float3x3 is column-major: columns.0 = first column, columns.1 = second, columns.2 = third.
        // Row-major layout for StabFrameTransform: [a b tx; c d ty; 0 0 1]
        // where (a,c) = first column of rotation/scale, (b,d) = second column, (tx,ty) = translation.
        let a = Double(m.columns.0.x), c = Double(m.columns.0.y)
        let b = Double(m.columns.1.x), d = Double(m.columns.1.y)
        let tx = Double(m.columns.2.x) / max(1, w)
        let ty = Double(m.columns.2.y) / max(1, h)
        let t = StabFrameTransform(m: [a, b, tx, c, d, ty, 0, 0, 1])
        let scale = (hypot(a, c) + hypot(b, d)) / 2
        guard t.m.allSatisfy(\.isFinite), scale > 0.2, scale < 5, abs(tx) < 1, abs(ty) < 1 else { return nil }
        return t
    }
}
