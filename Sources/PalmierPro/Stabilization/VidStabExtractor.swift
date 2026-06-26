import AVFoundation
import CoreImage
import simd

enum VidStabExtractor {
    struct Failure: LocalizedError { let reason: String; var errorDescription: String? { reason } }

    /// Run vid.stab on `input` to a temp file, then recover its per-frame stabilization as
    /// normalized transforms by registering each stabilized frame against its original.
    /// Returns one StabFrameTransform per source frame (frames[0] = identity). progress 0…1.
    static func extract(
        input: URL, smoothness: Double, capability: VidStab.Capability, ffmpeg: String,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> (fps: Double, frames: [StabFrameTransform]) {
        let tmpDir = FileManager.default.temporaryDirectory
        let stab = tmpDir.appendingPathComponent(".vstab-\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: stab) }

        // Run vid.stab to a temp file; transforms are normalized so resolution doesn't matter.
        try await FFmpegStabService.stabilize(
            source: input, to: stab, smoothness: smoothness, maxLongEdge: 0,
            capability: capability, ffmpeg: ffmpeg, progress: { progress($0 * 0.6) })
        try Task.checkCancellation()

        let origAsset = AVURLAsset(url: input)
        let stabAsset = AVURLAsset(url: stab)

        guard let origTrack = try await origAsset.loadTracks(withMediaType: .video).first,
              let stabTrack = try await stabAsset.loadTracks(withMediaType: .video).first else {
            throw Failure(reason: "no video track")
        }

        let fps: Double
        let rawFPS = try await origTrack.load(.nominalFrameRate)
        fps = rawFPS > 0 ? Double(rawFPS) : 30

        let origReader = try AVAssetReader(asset: origAsset)
        let stabReader = try AVAssetReader(asset: stabAsset)

        let settings: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        let origOutput = AVAssetReaderTrackOutput(track: origTrack, outputSettings: settings)
        let stabOutput = AVAssetReaderTrackOutput(track: stabTrack, outputSettings: settings)
        origOutput.alwaysCopiesSampleData = false
        stabOutput.alwaysCopiesSampleData = false
        origReader.add(origOutput)
        stabReader.add(stabOutput)

        guard origReader.startReading(), stabReader.startReading() else {
            throw Failure(reason: "reader failed to start")
        }

        var frames: [StabFrameTransform] = []
        var count = 0

        while true {
            try Task.checkCancellation()
            let done = autoreleasepool { () -> Bool in
                guard let os = origOutput.copyNextSampleBuffer(),
                      let ss = stabOutput.copyNextSampleBuffer(),
                      let ob = CMSampleBufferGetImageBuffer(os),
                      let sb = CMSampleBufferGetImageBuffer(ss) else { return true }
                // T maps original → stabilized = the per-frame stabilization correction.
                frames.append(VisionRegister.similarity(from: ob, to: sb) ?? .identity)
                count += 1
                if count % 10 == 0 { progress(0.6 + 0.4 * min(1, Double(count) / 600.0)) }
                return false
            }
            if done { break }
            if count % 30 == 0 { await Task.yield() }
        }

        origReader.cancelReading()
        stabReader.cancelReading()

        guard !frames.isEmpty else { throw Failure(reason: "no frames extracted") }
        // Force identity on frame 0 — registration against the (near-identical) stabilized frame 0
        // may pick up tiny numerical noise; start the path clean.
        frames[0] = .identity
        progress(1)
        return (fps, frames)
    }
}
