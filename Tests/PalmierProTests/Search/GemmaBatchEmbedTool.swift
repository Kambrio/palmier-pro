import AVFoundation
import Foundation
import Testing
import Vision
@testable import PalmierPro
#if BUNDLED_SPEECH
import MLX
#endif

/// Offline batch tool (PALMIER_GEMMA_BATCH=1): embeds one sampled frame per clip listed in
/// /tmp/batch-spec.json and writes vectors + composition stats to /tmp/clip-vectors.json.
@Suite("Gemma batch embed (opt-in tool)")
struct GemmaBatchEmbedTool {
    @Test func runBatch() async throws {
        guard ProcessInfo.processInfo.environment["PALMIER_GEMMA_BATCH"] == "1" else { return }
#if BUNDLED_SPEECH
        try Self.pointMetallib()
        let embedder = try await LiveGemmaEmbedderFactory.load { _ in }
        let specURL = URL(fileURLWithPath: "/tmp/batch-spec.json")
        let spec = try JSONDecoder().decode([BatchItem].self, from: Data(contentsOf: specURL))
        var out: [String: BatchResult] = [:]
        let pkg = "/Users/iliabgv/Documents/Palmier Pro/hk-visa-run-final.palmier/"
        for (i, item) in spec.enumerated() {
            if i % 25 == 0 { FileHandle.standardError.write(Data("[batch \(i)/\(spec.count)]\n".utf8)) }
            let url = item.path.hasPrefix("/") ? URL(fileURLWithPath: item.path)
                : URL(fileURLWithPath: pkg + item.path)
            guard let frame = Self.sampleFrame(url: url, duration: item.duration) else { continue }
            let vec = (try? await embedder.embedImages([frame]))?.first
            let comp = Self.composition(frame: frame)
            if let vec {
                out[item.id] = BatchResult(vec: vec, faces: comp.faces, thirds: comp.thirds,
                                           luma: comp.luma, motion: comp.motionHint)
            }
        }
        let data = try JSONEncoder().encode(out)
        try data.write(to: URL(fileURLWithPath: "/tmp/clip-vectors.json"))
        FileHandle.standardError.write(Data("[done \(out.count)]\n".utf8))
#else
        #expect(Bool(true))
#endif
    }

    struct BatchItem: Codable { let id: String; let path: String; let duration: Double }

    /// SwiftPM never compiles MLX's Metal kernels; point the device at the prebuilt metallib.
    private static func pointMetallib() throws {
        guard GPU.metallib == nil else { return }
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // Search
            .deletingLastPathComponent() // PalmierProTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
        for config in ["debug", "release"] {
            let url = repoRoot.appendingPathComponent(".build/\(config)/mlx.metallib")
            if FileManager.default.fileExists(atPath: url.path) {
                GPU.metallib = url
                return
            }
        }
        throw ToolError("batch tool needs a prebuilt mlx.metallib — run scripts/bundle.sh debug --speech once")
    }
    struct BatchResult: Codable {
        let vec: [Float]
        let faces: [[Double]]
        let thirds: Double
        let luma: [Double]
        let motion: Double
    }

    private static func sampleFrame(url: URL, duration: Double) -> CGImage? {
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 512, height: 512)
        let t = CMTime(seconds: duration * 0.3, preferredTimescale: 600)
        return (try? gen.copyCGImage(at: t, actualTime: nil))
    }

    /// Composition: face rects (normalized), thirds balance (subject distance from frame center
    /// vs third intersections), 3x3 luma, and a motion hint (frame-edge energy proxy).
    private static func composition(frame: CGImage) -> (faces: [[Double]], thirds: Double, luma: [Double], motionHint: Double) {
        var faces: [[Double]] = []
        let request = VNDetectFaceRectanglesRequest()
        let handler = VNImageRequestHandler(cgImage: frame, options: [:])
        try? handler.perform([request])
        for f in (request.results ?? []).prefix(4) {
            let b = f.boundingBox
            faces.append([Double(b.origin.x), Double(b.origin.y), Double(b.width), Double(b.height)])
        }
        // 3x3 luma
        var luma: [Double] = []
        var px = [UInt8](repeating: 0, count: 9 * 9 * 4)
        let ctx = CGContext(data: &px, width: 9, height: 9, bitsPerComponent: 8, bytesPerRow: 36,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        ctx?.interpolationQuality = .low
        ctx?.draw(frame, in: CGRect(x: 0, y: 0, width: 9, height: 9))
        for cell in 0..<9 {
            let cx = (cell % 3) * 3, cy = (cell / 3) * 3
            var sum = 0.0
            for dy in 0..<3 { for dx in 0..<3 {
                let o = ((cy + dy) * 9 + cx + dx) * 4
                sum += Double(px[o]) * 0.299 + Double(px[o + 1]) * 0.587 + Double(px[o + 2]) * 0.114
            } }
            luma.append(sum / 9 / 255)
        }
        // thirds score: how close the dominant subject center (face centroid, else brightest-cell)
        // sits to a third intersection (0 = dead center/worst, 1 = on a third)
        var sx = 0.5, sy = 0.5
        if let first = faces.first {
            sx = first[0] + first[2] / 2
            sy = first[1] + first[3] / 2
        } else {
            var best = -1.0, bi = 4
            for (i, v) in luma.enumerated() where v > best { best = v; bi = i }
            sx = Double((bi % 3) + 1) / 3 * 0.66 + 0.17
            sy = Double(bi / 3) + 1 / 3 * 0.66 + 0.17
        }
        let dx = min(sx, 1 - sx), dy = min(sy, 1 - sy)
        let thirds = 1 - min(1, sqrt(pow(dx - 1.0 / 3, 2) + pow(dy - 1.0 / 3, 2)) * 2.2)
        let motionHint = abs(luma[0] + luma[2] + luma[6] + luma[8] - luma[1] + luma[3] + luma[5] + luma[7]) / 4
        return (faces, min(max(thirds, 0), 1), luma, motionHint)
    }
}
