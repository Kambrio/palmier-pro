# Stabilization: vid.stab Transform Extraction (no baked media)

**Date:** 2026-06-27
**Goal:** Replace the baked-media vid.stab path with **transform extraction** — capture vid.stab's
per-frame stabilization as normalized transforms and apply them through the existing
non-destructive compositor layer. Eliminates baked `.mov` files (disk) and the export re-encode
(render speed); resolution-independent (preview + export apply transforms at their own res).

## Approach A (CHOSEN, after B failed) — parse vid.stab `.trf`, reuse native pipeline

B (registration recovery) reintroduced Vision noise → wobble. A uses vid.stab's robust DETECTION
directly: run `vidstabdetect` only (no encode), parse the `.trf`, aggregate local motions to a
per-frame camera motion, then feed the **existing native pipeline** (accumulate → L1 smooth →
compositor). No encode, no baked media, no registration. Changing smoothness re-smooths instantly
(detection is cached; smoothing is render-time).

### .trf binary format (verified empirically, little-endian)
- 4 bytes: `"TRF"` + version char (`'1'`).
- Config: `int32 accuracy, int32 shakiness, int32 stepSize, double contrastThreshold` (20 bytes).
- Per frame, repeated to EOF: `int32 frameNum, int32 count`, then `count ×` LocalMotion:
  `int16 v.x, v.y, f.x, f.y, f.size` (10 bytes) + `double contrast, match` (16 bytes) = **26 bytes**.
  (frame 1 typically has 0 motions.)

### Aggregation (per frame, from vid.stab `vsSimpleMotionsToTransform`)
- `center = mean(f.x), mean(f.y)` over the frame's motions.
- per motion: `a1 = atan2(f.y−cy, f.x−cx)`, `a2 = atan2(f.y−cy+v.y, f.x−cx+v.x)`, `diff = a2−a1`.
- `alpha = −cleanmean(diffs)` (rotation).
- `mean = cleanmean(v.x), cleanmean(v.y)`; off-center correction with `p = center − frameCenter`:
  `tx = mean.x + (cos α −1)·p_x − sin α·p_y`, `ty = mean.y + sin α·p_x + (cos α −1)·p_y`.
- `cleanmean` = trimmed mean (sort, drop ~20% each end, average the middle).
- Normalize: `tx/W, ty/H` (W,H = analysis frame dims), `alpha` (radians), scale = 1.
- Accumulate inter-frame → absolute path (bounded similarity, like StabilizationAnalyzer) → sidecar.
- `corrections(for:)` runs PathSmoother (L1) on this path with the clip's smoothness — identical to
  the native render path; only the DETECTION source differs (vid.stab vs Vision).

### Sidecar
Keyed by `sourceSig + detectionParams` (NOT smoothness — smoothing is render-time).

---

## Approach (B — recovery by registration) [FAILED — kept for record]

vid.stab's per-frame global transform isn't exported (the `.trf` is raw local motions). So we
recover it by registering vid.stab's output against its input — same-content alignment, the
accurate/robust case.

### Extraction (analysis, per asset)
1. Pick input = proxy if available else source (transforms are normalized → resolution-agnostic).
2. Run vid.stab two-pass (or deshake) on the input → a **temp** stabilized file (not published).
3. Read original input + stabilized temp **in lockstep** (two `AVAssetReader`s, `autoreleasepool`
   per frame — OOM lesson). For frame i: Vision homographic registration, target =
   stabilized_i, performed on original_i → `warpTransform`. The translation is in PIXELS → divide
   by frame dims; the 2×2 (rotation+scale, incl. vid.stab's optzoom) is kept as-is. Store the
   normalized similarity as a `StabFrameTransform` = the per-frame correction T_i (maps
   original → stabilized). Identity on registration failure (finite-guarded).
4. Persist `[T_i]` to a per-asset sidecar keyed by `sourceSig|smoothness|capability`. Delete temp.

These transforms are **final** (vid.stab already smoothed) — no PathSmoother pass.

### Render (preview + export)
- vid.stab clips now flow through the SAME transform layer as native: `resolveStabByClip` includes
  them (drop the `engine.isNative` guard); `corrections(for:)` for a vid.stab clip reads the
  extracted sidecar, windows it to the clip's trim, and returns `Result(corrections: T_window,
  cropZoom: 1)` (vid.stab's zoom is already in each T_i's scale).
- FrameRenderer applies the per-frame affine exactly as for native (resolution-independent).
- **Remove** the baked-media `stabilized[id]` resolveURL swap in `VideoEngine.rebuild` and
  `ExportService.makeExportSession`. Export now applies transforms via `buildVisuals(stabByClip:)`
  at export resolution — no source re-encode.

## Files
- New: `Stabilization/VidStabExtractor.swift` (orchestrates stabilize-to-temp → register pairs → [T_i]).
- New: `Stabilization/VisionRegister.swift` (homographic same-content registration → normalized StabFrameTransform; factor from StabilizationAnalyzer).
- New: `Stabilization/VidStabSidecar.swift` (or extend StabilizationSidecar) — `{version, sourceSig, smoothness, capability, fps, frames}`, read requires all match.
- Modify: `Stabilization/StabilizationManager.swift` — extraction queue replaces the media-bake queue; `corrections(for:)` serves vid.stab from the extracted sidecar; `resolveStabByClip` includes vid.stab; remove `stabilizedURL`/`ensureExportBake`/media `runBake`.
- Modify: `Preview/VideoEngine.swift` — remove the `stabilized[id]` swap; keep reconcile (now triggers extraction).
- Modify: `Export/ExportService.swift` — remove the stabilized-media swap + `ensureExportBake`; vid.stab applies via the existing `stabByClip` path.
- Modify/retire: `Stabilization/FFmpegStabService.swift` — keep the two-pass ffmpeg run but target a temp for extraction (no atomic-publish to `media/stabilized`).
- Cleanup: drop `media/stabilized` usage; `Project.stabilizedDirname` can be removed if unused.

## Risks / verify
- **Black borders** in vid.stab output (optzoom reduces, not eliminates) could bias registration.
  optzoom=1 + feature-based homography should be robust; verify on real footage; fall back to
  translational if homography is degenerate.
- **Frame-count parity** between original and stabilized (vidstabtransform is 1:1; guard at min count).
- Extraction cost ≈ one proxy encode + a registration pass (one-time, cached). Output is a tiny
  sidecar — the disk/export win.

## Tests
- `VisionRegister`: a synthetic frame + a known affine-warped copy → recovered transform ≈ the
  known warp.
- `VidStabExtractor`: short synthetic clip → extraction yields finite, bounded transforms; temp
  cleaned up.
- Full suite stays green; manual app verification (preview steadies; toggling proxies/preview res
  no longer pinned; export applies stabilization with no `.mov` bake).
