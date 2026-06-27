import Foundation
import os

@MainActor
@Observable
final class StabilizationManager {
    private unowned let editor: EditorViewModel
    private static let gate = AsyncSemaphore(value: 1)
    private(set) var isAnalyzing = false
    private(set) var completed = 0
    private(set) var total = 0
    /// assetId → analyzing progress (0…1) for HUD/inspector.
    private(set) var progressByAsset: [String: Double] = [:]
    private var job: Task<Void, Never>?
    private var pending: [(assetId: String, url: URL)] = []
    private var running: String?
    /// In-memory cache of correction results keyed by clip + params.
    @ObservationIgnored private var correctionCache: [String: PathSmoother.Result] = [:]

    // MARK: - Extraction queue (vid.stab engine)

    /// assetId → extraction progress (0…1) for HUD/inspector.
    private(set) var bakeProgress: [String: Double] = [:]
    private var pendingExtracts: [(assetId: String, url: URL)] = []
    private var runningExtract: String?
    private var extractJob: Task<Void, Never>?

    init(editor: EditorViewModel) { self.editor = editor }

    private var baseDir: URL? { editor.projectURL }

    // MARK: - Extraction helpers

    private func capabilityString(_ cap: VidStab.Capability) -> String {
        switch cap {
        case .vidstab: return "vidstab"
        case .deshake: return "deshake"
        case .none: return "none"
        }
    }

    func hasVidStabTransforms(assetId: String) -> Bool {
        guard let base = baseDir,
              let sourceURL = editor.mediaAssetsById[assetId]?.url,
              let sourceSig = ProxySignature.of(sourceURL) else { return false }
        let cap = capabilityString(VidStab.capability)
        return VidStabSidecarStore.read(
            assetId: assetId, baseDir: base,
            sourceSig: sourceSig, capability: cap) != nil
    }

    /// Enqueue a transform extraction if not already current, running, or pending for this asset.
    func enqueueExtract(assetId: String, url: URL) {
        guard baseDir != nil else { return }
        guard VidStab.capability == .vidstab else { return }  // Approach A only for libvidstab
        if hasVidStabTransforms(assetId: assetId) { return }
        if runningExtract == assetId || pendingExtracts.contains(where: { $0.assetId == assetId }) { return }
        pendingExtracts.append((assetId, url))
        if extractJob == nil { startExtractDraining() }
    }

    private func startExtractDraining() {
        extractJob = Task { [weak self] in
            while let next = self?.dequeueExtract() {
                self?.runningExtract = next.assetId
                await self?.runExtract(assetId: next.assetId, url: next.url)
                self?.runningExtract = nil
            }
            self?.extractJob = nil
        }
    }

    private func dequeueExtract() -> (assetId: String, url: URL)? {
        guard !pendingExtracts.isEmpty else { return nil }
        return pendingExtracts.removeFirst()
    }

    private func runExtract(assetId: String, url: URL) async {
        guard let base = baseDir,
              let ffmpeg = VidStab.ffmpegPath() else { return }
        let cap = VidStab.capability
        guard cap == .vidstab else {
            Log.proxy.info("vidstab extract skipped: no libvidstab (capability=\(self.capabilityString(cap)))")
            return
        }
        bakeProgress[assetId] = 0
        // Prefer proxy for speed; transforms are normalized so resolution doesn't matter.
        let proxy = editor.mediaManifest.useProxies ? editor.mediaResolver.proxyURL(for: assetId) : nil
        let input = proxy ?? url
        let capStr = capabilityString(cap)
        guard let sourceSig = ProxySignature.of(url) else { return }
        do {
            let (fps, frames) = try await VidStabExtractor.extract(
                input: input, capability: cap, ffmpeg: ffmpeg) { p in
                    Task { @MainActor [weak self] in self?.bakeProgress[assetId] = p }
                }
            let sidecar = VidStabSidecar(
                sourceSig: sourceSig, capability: capStr,
                detectVersion: VidStabSidecarStore.currentDetectVersion,
                fps: fps, frames: frames)
            try VidStabSidecarStore.write(sidecar, assetId: assetId, baseDir: base)
            correctionCache.removeAll()
            bakeProgress[assetId] = 1
            editor.onPersistentStateChanged?()
            editor.videoEngine?.refreshVisuals()
        } catch is CancellationError {
            bakeProgress[assetId] = nil
        } catch {
            Log.proxy.error("vidstab extract failed id=\(assetId.prefix(8)): \(Log.detail(error))")
            bakeProgress[assetId] = nil
        }
    }

    /// Re-queue extraction for any enabled vid.stab clip whose transforms are missing or stale.
    func reconcileVidstabClips() {
        guard baseDir != nil else { return }
        var seen = Set<String>()
        for track in editor.timeline.tracks {
            for clip in track.clips where clip.mediaType == .video {
                guard clip.stabilization?.enabled == true,
                      clip.stabilization?.engine == .vidstab,
                      seen.insert(clip.mediaRef).inserted,
                      let url = editor.mediaResolver.resolveURL(for: clip.mediaRef) else { continue }
                enqueueExtract(assetId: clip.mediaRef, url: url)
            }
        }
    }

    func hasAnalysis(assetId: String) -> Bool {
        guard let base = baseDir, let url = editor.mediaAssetsById[assetId]?.url else { return false }
        return StabilizationSidecar.read(
            assetId: assetId, baseDir: base, requiringSig: ProxySignature.of(url)) != nil
    }

    /// Re-queue analysis for any stabilization-enabled clip whose sidecar is missing or stale —
    /// e.g. after reopening a project, importing a bundle, or bumping the analyzer version.
    /// Idempotent: `analyze` de-dupes clips that already have a current sidecar.
    func reconcileEnabledClips() {
        guard baseDir != nil else { return }
        var seen = Set<String>()
        for track in editor.timeline.tracks {
            for clip in track.clips where clip.mediaType == .video {
                // vidstab clips use the extraction queue, not Vision analysis.
                guard clip.stabilization?.enabled == true,
                      clip.stabilization?.engine.isNative == true,
                      seen.insert(clip.mediaRef).inserted,
                      !hasAnalysis(assetId: clip.mediaRef),
                      let url = editor.mediaResolver.resolveURL(for: clip.mediaRef) else { continue }
                analyze(assetId: clip.mediaRef, url: url)
            }
        }
    }

    /// Queue an asset for analysis (serial). De-dupes already-analyzed, in-flight, or queued assets.
    func analyze(assetId: String, url: URL) {
        guard baseDir != nil else { return }
        if hasAnalysis(assetId: assetId) { return }
        if running == assetId || pending.contains(where: { $0.assetId == assetId }) { return }
        pending.append((assetId, url))
        total += 1
        isAnalyzing = true
        if job == nil { startDraining() }
    }

    func cancel() {
        job?.cancel(); job = nil
        pending.removeAll()
        running = nil
        isAnalyzing = false
        completed = 0; total = 0
    }

    private func startDraining() {
        job = Task { [weak self] in
            while let next = self?.dequeue() {
                self?.running = next.assetId
                await self?.run(assetId: next.assetId, url: next.url)
                self?.running = nil
                self?.completed += 1
            }
            self?.finishDraining()
        }
    }

    private func dequeue() -> (assetId: String, url: URL)? {
        guard !pending.isEmpty else { return nil }
        return pending.removeFirst()
    }

    private func finishDraining() {
        job = nil
        isAnalyzing = false
        completed = 0; total = 0
    }

    private func run(assetId: String, url: URL) async {
        guard let base = baseDir, (try? await Self.gate.wait()) != nil else { return }
        defer { Task { await Self.gate.signal() } }
        progressByAsset[assetId] = 0
        do {
            // Analyze the SOURCE (downscaled internally): low-res proxy registration is too noisy
            // and the noise, applied as a correction, makes footage shakier instead of steadier.
            let (fps, frames) = try await StabilizationAnalyzer.analyze(url: url) { p in
                Task { @MainActor [weak self] in self?.progressByAsset[assetId] = p }
            }
            let payload = StabSidecar(sourceSig: ProxySignature.of(url) ?? "", fps: fps, frames: frames)
            try StabilizationSidecar.write(payload, assetId: assetId, baseDir: base)
            correctionCache.removeAll()
            progressByAsset[assetId] = 1
            editor.onPersistentStateChanged?()
            editor.videoEngine?.refreshVisuals()
        } catch is CancellationError {
            progressByAsset[assetId] = nil
        } catch {
            Log.proxy.error("stabilization analyze failed id=\(assetId.prefix(8)): \(Log.detail(error))")
            progressByAsset[assetId] = nil
        }
    }

    /// Per-frame corrections for a clip, from the cached sidecar + clip params.
    /// Returns nil when no analysis/extraction exists or stabilization is disabled.
    func corrections(for clip: Clip, assetURL: URL) -> PathSmoother.Result? {
        guard let stab = clip.stabilization, stab.enabled, let base = baseDir else { return nil }
        let key = "\(clip.mediaRef)|\(stab.method.rawValue)|\(stab.engine.rawValue)|\(stab.smoothness)|\(stab.cropToFit)|\(clip.trimStartFrame)|\(clip.trimEndFrame)|\(clip.durationFrames)"
        if let hit = correctionCache[key] { return hit }

        if stab.engine == .vidstab {
            guard let sourceSig = ProxySignature.of(assetURL) else { return nil }
            let cap = capabilityString(VidStab.capability)
            guard let sidecar = VidStabSidecarStore.read(
                assetId: clip.mediaRef, baseDir: base,
                sourceSig: sourceSig, capability: cap) else { return nil }
            let start = clip.trimStartFrame
            let end = min(sidecar.frames.count, start + clip.sourceFramesConsumed)
            guard end > start else { return nil }
            // Translation-only (.position) + Gaussian low-pass (.smooth): vid.stab's per-field
            // rotation estimate drifts badly (≈70° over a clip), and L1 flattens the whole
            // trajectory at high smoothness — fighting the real pan + amplifying that drift → "goes
            // crazy". Gaussian preserves the low-frequency trajectory (pan/drift cancel in
            // smoothed−raw) and removes only the high-frequency shake; dropping rotation avoids the
            // unreliable angle estimate. Smoothness re-smooths instantly (no re-detect).
            let result = PathSmoother.corrections(
                raw: sidecar.frames, window: start..<end,
                method: .position, engine: .smooth, smoothness: stab.smoothness, cropToFit: stab.cropToFit)
            correctionCache[key] = result
            return result
        }

        // Native engine path.
        guard let sidecar = StabilizationSidecar.read(
            assetId: clip.mediaRef, baseDir: base,
            requiringSig: ProxySignature.of(assetURL)) else { return nil }
        let start = clip.trimStartFrame
        let end = min(sidecar.frames.count, start + clip.sourceFramesConsumed)
        let result = PathSmoother.corrections(
            raw: sidecar.frames, window: start..<max(start, end),
            method: stab.method, engine: stab.engine, smoothness: stab.smoothness, cropToFit: stab.cropToFit)
        correctionCache[key] = result
        return result
    }

    func invalidateCache() { correctionCache.removeAll() }

    /// Resolve per-clip stabilization corrections for the compositor, given the sizes/transforms
    /// produced by a composition build. Shared by preview (VideoEngine) and export (ExportService).
    func resolveStabByClip(
        clipNaturalSizes: [String: CGSize],
        clipTransforms: [String: CGAffineTransform]
    ) -> [String: StabResolved] {
        var stabByClip: [String: StabResolved] = [:]
        for track in editor.timeline.tracks {
            for clip in track.clips where clip.mediaType == .video {
                guard let stab = clip.stabilization, stab.enabled, clip.speed == 1.0,
                      let srcURL = editor.mediaResolver.resolveURL(for: clip.mediaRef),
                      let result = corrections(for: clip, assetURL: srcURL)
                else { continue }
                let zoom = CGFloat(result.cropZoom)
                // vid.stab always uses the affine path (transforms are similarities).
                // Perspective method only applies to native engines.
                if stab.method == .perspective && stab.engine.isNative {
                    stabByClip[clip.id] = StabResolved(affines: [], perspective: result.corrections, zoom: zoom)
                } else {
                    let displaySize = clipNaturalSizes[clip.id] ?? .zero
                    guard displaySize.width > 0, displaySize.height > 0 else { continue }
                    let pt = clipTransforms[clip.id] ?? .identity
                    let rawSize = abs(pt.a) < abs(pt.b)
                        ? CGSize(width: displaySize.height, height: displaySize.width)
                        : displaySize
                    let affines = result.corrections.map {
                        CompositionBuilder.normalizedHomographyToAffine($0, natSize: rawSize, zoom: zoom)
                    }
                    stabByClip[clip.id] = StabResolved(affines: affines, perspective: nil, zoom: 1)
                }
            }
        }
        return stabByClip
    }
}
