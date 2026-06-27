import Testing
import Foundation
import AVFoundation
@testable import PalmierPro

@Suite(.serialized)
struct VidStabExtractorTests {
    @Test func extractYieldsFiniteBoundedTransforms() async throws {
        guard let ffmpeg = await MainActor.run(body: { VidStab.ffmpegPath() }) else { return }
        let cap = await MainActor.run { () -> VidStab.Capability in
            VidStab.detectIfNeeded()
            return VidStab.capability
        }
        guard cap == .vidstab else { return }  // Approach A requires libvidstab

        let src = try await TestClip.makeGlobalPanClip(frames: 16, pxPerFrame: 3, size: 320)
        defer { try? FileManager.default.removeItem(at: src) }

        let (fps, frames) = try await VidStabExtractor.extract(
            input: src, capability: .vidstab, ffmpeg: ffmpeg, progress: { _ in })

        #expect(!frames.isEmpty, "expected non-empty frames array")
        #expect(fps > 0, "fps=\(fps)")

        for (i, t) in frames.enumerated() {
            #expect(t.m.count == 9, "frame \(i): m.count=\(t.m.count)")
            for v in t.m {
                #expect(v.isFinite, "frame \(i) non-finite value: \(v)")
            }
            // Normalized translation must be bounded within ±1.
            #expect(abs(t.m[2]) < 1, "frame \(i) tx=\(t.m[2]) out of bounds")
            #expect(abs(t.m[5]) < 1, "frame \(i) ty=\(t.m[5]) out of bounds")
        }

        // frames[0] must be identity.
        #expect(frames[0] == .identity, "frames[0] must be identity")
    }

    @Test func noTempFilesLeak() async throws {
        guard let ffmpeg = await MainActor.run(body: { VidStab.ffmpegPath() }) else { return }
        let cap = await MainActor.run { () -> VidStab.Capability in
            VidStab.detectIfNeeded()
            return VidStab.capability
        }
        guard cap == .vidstab else { return }  // Approach A requires libvidstab

        let src = try await TestClip.makeGlobalPanClip(frames: 16, pxPerFrame: 3, size: 320)
        defer { try? FileManager.default.removeItem(at: src) }

        let tmpDir = FileManager.default.temporaryDirectory
        let before = Set((try? FileManager.default.contentsOfDirectory(atPath: tmpDir.path)) ?? [])

        _ = try? await VidStabExtractor.extract(
            input: src, capability: .vidstab, ffmpeg: ffmpeg, progress: { _ in })

        let after = Set((try? FileManager.default.contentsOfDirectory(atPath: tmpDir.path)) ?? [])
        let leaked = after.subtracting(before).filter { $0.hasPrefix(".vstab-") }
        #expect(leaked.isEmpty, "Leaked temp files: \(leaked)")
    }
}
