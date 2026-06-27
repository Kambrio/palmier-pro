import AVFoundation
import Foundation

enum VidStabExtractor {
    struct Failure: LocalizedError { let reason: String; var errorDescription: String? { reason } }

    /// Run vidstabdetect on `input` to a temp .trf, parse and aggregate local motions to a
    /// per-frame absolute camera path, then return it as `[StabFrameTransform]`.
    /// frames[0] = identity. progress 0…1.
    static func extract(
        input: URL, capability: VidStab.Capability, ffmpeg: String,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> (fps: Double, frames: [StabFrameTransform]) {
        guard capability == .vidstab else {
            throw Failure(reason: "vidstab detection requires libvidstab capability")
        }

        let tmpDir = FileManager.default.temporaryDirectory
        let trf = tmpDir.appendingPathComponent(".vstab-\(UUID().uuidString).trf")
        defer { try? FileManager.default.removeItem(at: trf) }

        // Run vidstabdetect only — no encode.
        try await FFmpegStabService.detect(input: input, ffmpeg: ffmpeg, resultTRF: trf) { p in
            progress(p * 0.85)
        }
        try Task.checkCancellation()

        // Parse the .trf binary.
        guard let data = try? Data(contentsOf: trf),
              let trfFrames = TrfParser.parse(data), !trfFrames.isEmpty else {
            throw Failure(reason: "failed to parse .trf file")
        }

        // Probe analysis frame dimensions from the first video frame.
        let asset = AVURLAsset(url: input)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw Failure(reason: "no video track")
        }
        let fps: Double
        let rawFPS = try await track.load(.nominalFrameRate)
        fps = rawFPS > 0 ? Double(rawFPS) : 30
        let naturalSize = try await track.load(.naturalSize)
        let preferredTransform = try await track.load(.preferredTransform)
        let displaySize = naturalSize.applying(preferredTransform)
        let frameW = abs(displaySize.width) > 0 ? Double(abs(displaySize.width)) : Double(naturalSize.width)
        let frameH = abs(displaySize.height) > 0 ? Double(abs(displaySize.height)) : Double(naturalSize.height)

        // Aggregate each frame's local motions → inter-frame (dtx, dty, drot, scale=1).
        // Accumulate to an absolute camera path, mirroring StabilizationAnalyzer.analyze's
        // accumulation exactly (same clamps, same similarityTransform helper, scale fixed to 1).
        // One transform per source frame, aligned 1:1. .trf frame 1 has 0 motions → yields the
        // identity for source frame 0; do NOT prepend an extra identity (that shifted the whole
        // path one frame, putting corrections anti-phase → amplifying high-frequency shake).
        var frames: [StabFrameTransform] = []
        var accTx = 0.0, accTy = 0.0, accRot = 0.0

        for (i, frame) in trfFrames.enumerated() {
            try Task.checkCancellation()
            let (dtx, dty, drot) = VidStabAggregator.transform(frame.motions, frameW: frameW, frameH: frameH)

            // Clamp per-frame deltas to the same sane bounds as the native analyzer.
            let cdtx = dtx.clamped(to: -0.08...0.08)
            let cdty = dty.clamped(to: -0.08...0.08)
            let cdrot = drot.clamped(to: -0.087...0.087)  // ±5°

            accTx = (accTx + cdtx).clamped(to: -50...50)
            accTy = (accTy + cdty).clamped(to: -50...50)
            accRot = (accRot + cdrot).clamped(to: -50...50)

            frames.append(similarityTransform(tx: accTx, ty: accTy, rot: accRot))

            if i % 10 == 0 { progress(0.85 + 0.15 * min(1, Double(i) / Double(max(1, trfFrames.count)))) }
            if i % 30 == 0 { await Task.yield() }
        }

        progress(1)
        return (fps, frames)
    }

    /// Builds a similarity StabFrameTransform about the normalized frame center (0.5, 0.5).
    /// scale=1 — vid.stab detection gives no scale information.
    private static func similarityTransform(tx: Double, ty: Double, rot: Double) -> StabFrameTransform {
        let cs = cos(rot), sn = sin(rot)
        let cx = 0.5, cy = 0.5
        let ex = tx + cx - (cs * cx - sn * cy)
        let ey = ty + cy - (sn * cx + cs * cy)
        return StabFrameTransform(m: [cs, -sn, ex, sn, cs, ey, 0, 0, 1])
    }
}

private extension Double {
    func clamped(to r: ClosedRange<Double>) -> Double { min(max(self, r.lowerBound), r.upperBound) }
}
