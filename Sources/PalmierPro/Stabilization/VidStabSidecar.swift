import Foundation

struct VidStabSidecar: Codable, Sendable, Equatable {
    var version: Int = VidStabSidecarStore.currentVersion
    var sourceSig: String
    var capability: String          // "vidstab" or "deshake"
    var detectVersion: Int          // bump when detection params change (format/filter args)
    var fps: Double
    var frames: [StabFrameTransform]
}

enum VidStabSidecarStore {
    static let currentVersion = 2
    static let currentDetectVersion = 2  // bump if detection/aggregation math changes (v2: rotation-sign fix)

    static func fileURL(assetId: String, baseDir: URL) -> URL {
        StabilizationSidecar.dir(baseDir: baseDir).appendingPathComponent("\(assetId).vstab.json")
    }

    static func read(
        assetId: String, baseDir: URL,
        sourceSig: String, capability: String
    ) -> VidStabSidecar? {
        guard let data = try? Data(contentsOf: fileURL(assetId: assetId, baseDir: baseDir)),
              let s = try? JSONDecoder().decode(VidStabSidecar.self, from: data),
              s.version == currentVersion,
              s.sourceSig == sourceSig,
              s.capability == capability,
              s.detectVersion == currentDetectVersion else { return nil }
        return s
    }

    static func write(_ s: VidStabSidecar, assetId: String, baseDir: URL) throws {
        let url = fileURL(assetId: assetId, baseDir: baseDir)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(s).write(to: url, options: .atomic)
    }
}
