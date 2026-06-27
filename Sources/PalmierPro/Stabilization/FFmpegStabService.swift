import Foundation
import os

/// Runs ffmpeg stabilization detection. Uses vid.stab's `vidstabdetect` filter to produce a
/// per-frame local-motion .trf file; the caller aggregates motions and feeds the L1 pipeline.
enum FFmpegStabService {
    struct Failure: LocalizedError { let reason: String; var errorDescription: String? { reason } }

    /// Run `vidstabdetect` only (no encode). Writes local motions to `resultTRF`. Throws on error or cancel.
    static func detect(
        input: URL, ffmpeg: String, resultTRF: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        try await run(ffmpeg, ["-y", "-i", input.path,
            "-vf", "vidstabdetect=shakiness=6:accuracy=15:result=\(resultTRF.path)",
            "-f", "null", "-"], progress: progress)
    }

    /// Run ffmpeg, draining stderr (kept for diagnostics). Throws on nonzero exit or cancel.
    private static func run(_ ffmpeg: String, _ args: [String],
                            progress: @escaping @Sendable (Double) -> Void) async throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: ffmpeg)
        proc.arguments = args
        let err = Pipe(); proc.standardError = err
        proc.standardOutput = FileHandle.nullDevice   // never fills (we don't read stdout)
        try proc.run()
        let handle = err.fileHandleForReading
        let tail = OSAllocatedUnfairLock(initialState: "")
        await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                DispatchQueue.global(qos: .utility).async {
                    while true {
                        let d = handle.availableData
                        if d.isEmpty { break }
                        if let s = String(data: d, encoding: .utf8) {
                            tail.withLock { $0 = String(($0 + s).suffix(2000)) }   // keep last ~2KB
                        }
                    }
                    proc.waitUntilExit()
                    cont.resume()
                }
            }
        } onCancel: { proc.terminate() }
        if proc.terminationStatus != 0 {
            let detail = tail.withLock { $0 }.split(separator: "\n").suffix(4).joined(separator: " | ")
            Log.proxy.error("ffmpeg stab exit=\(proc.terminationStatus): \(detail)")
            throw Failure(reason: "ffmpeg exited \(proc.terminationStatus): \(detail)")
        }
        progress(1)
    }
}
