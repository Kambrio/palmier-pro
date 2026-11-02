# Unified understanding records — Whisper transcripts fused into EmbeddingGemma 2 records

Branch `feat/embeddinggemma2`, commit `b55cb73418156941341e59cb5b565800ec5b47ba`
(`feat(search): fuse whisper transcripts into gemma understanding records`). Not pushed (controller pushes).

## What was built

Per-asset `ClipEmbedStore.Record` is now the single understanding record: model identity,
whole-clip visual vector, audio-chunk vectors, and the Whisper transcript plus its document
embedding. Search, scene tags, and agent tools all read the same sidecar as before — no
loader changes were needed (`GemmaIndexer.stores`, `GemmaToolCore.gemmaStores`, and the
coordinator's query path already load whole records).

## Files changed

Sources:

- `Sources/PalmierPro/Search/Indexing/ClipEmbedStore.swift` — `Record` gains
  `transcriptText: String?` and `transcriptVector: [Float]?`. Synthesized Codable uses
  `decodeIfPresent` for optionals, so old sidecars decode unchanged; optional `var`s get
  `nil` defaults in the memberwise init, so every existing construction site compiles as is.
- `Sources/PalmierPro/Search/Indexing/GemmaIndexer.swift` —
  - `static let transcriptCharCap = 4000`
  - `static func worthEmbedding(_ text: String) -> Bool` — true at ≥ 3 whitespace-separated
    words (unit-testable; the coordinator calls it).
  - `static func embedTranscript(key:text:embedder:) async throws -> Bool` — loads the
    record under `key` (false when none exists), caps the text at 4000 chars, embeds it with
    `task: .document`, checks cancellation before committing, and saves once preserving all
    other fields.
  - `indexAudio` merge path now carries over `existing?.transcriptText/transcriptVector`.
    Without this, an audio re-pass (cancelled-audio window) would rebuild the record and
    silently destroy a fused transcript, violating the preserve-other-fields invariant.
    `indexVideo` deliberately does NOT preserve them: it only runs when the model version or
    the source file changed, both of which invalidate the old transcript anyway.
- `Sources/PalmierPro/Search/SearchIndexCoordinator.swift` — `runGemmaPass` captures
  `TranscriptCache.currentEngineTag()` on the main actor before detaching, then inside the
  detached task runs the transcript step after the successful index calls for BOTH `.video`
  and `.audio`. New `private nonisolated static func embedTranscript(...)` fetches via
  `TranscriptCache.shared.transcript(for:isVideo:range:engineTag:)` (cache hit in the common
  case — `indexOne`'s parallel `transcriptDone` fetch usually populated it), applies the
  `worthEmbedding` guard, embeds, and logs at `Log.search.debug` on any failure or miss so a
  transcript problem can never fail the visual pass.
- `Sources/PalmierPro/Search/Query/GemmaSearch.swift` — `HitKind` gains
  `case transcriptText(snippet: String)` (no time; carries the first 120 characters of the
  transcript, `GemmaSearch.snippetLength`). `search` scores `query` vs `transcriptVector`
  with the same cosine + `minScore` gate and appends transcript hits to the ranked list.
  `fuse` is untouched and keeps dropping non-frame hits via its existing `guard case`.
- `Sources/PalmierPro/Agent/Tools/ToolExecutor+Gemma.swift` —
  - `momentEntry`: `.transcriptText` renders `kind: "transcript"` plus `snippet` (omitted
    when empty), so `find_moments` receipts gain transcript context automatically.
  - `clusterFootage`: single pass now loads each record once and counts
    `transcriptCovered` (assets whose record carries `transcriptVector`), added to the
    `coverage` dict of both the normal receipt and the empty-early-return receipt.

Tests (`Tests/PalmierProTests/Search/`):

- `ClipEmbedStoreTests` — round-trip extended with both new fields;
  `legacyJSONWithoutTranscriptFieldsDecodesNil` decodes a hand-written pre-fusion sidecar and
  asserts nil defaults.
- `GemmaIndexerTests` — `embedTranscriptFusesIntoExistingRecord` (text + exact stub vector,
  clip/audio preserved), `embedTranscriptCapsLongText` (5000 chars → 4000, vector is of the
  capped prefix), `embedTranscriptWithoutRecordReturnsFalse`, `indexAudioMergePreservesTranscript`
  (video → transcript → audio merge keeps all three), `worthEmbeddingNeedsThreeWords`
  (empty/whitespace/1–2 words rejected, 3 words and newline/tab separated accepted).
- `GemmaSearchTests` — `transcriptHitOutranksWeakerClipHitAndCarriesSnippet` (cosine-1.0
  transcript beats a 0.707 clip hit, snippet is exactly 120 chars, dimension-mismatched
  transcript ignored), `fuseDropsTranscriptHits` (fusion unaffected, no crash).

## Decisions

1. **Snippet rides on the hit kind, not the Hit struct.** `case transcriptText(snippet: String)`
   mirrors how `.audio` carries start/end; `Hit` stays a 3-field value and all existing hit
   constructions (tests, fuse) compile unchanged. The 120-char truncation happens once in
   `GemmaSearch.search` so a ranked hit never carries up to 4000 chars of text; `momentEntry`
   copies it through.
2. **`embedTranscript` returns `Bool` (record-missing → false)** instead of throwing, so the
   coordinator can log "not embedded yet" distinctly from a hard failure; both are
   `Log.search.debug`, swallowed by design.
3. **`worthEmbedding` lives on `GemmaIndexer`**, called by the coordinator, exactly as
   specified — `embedTranscript` itself stays a pure load-transform-save (no word-count
   guard), matching the test plan.
4. **Engine tag captured pre-detach.** `TranscriptCache.currentEngineTag()` is `@MainActor`;
   `runGemmaPass` reads it in its main-actor body and passes the `String` into the detached
   task.
5. **Receipt kind string is `"transcript"`** (not `transcriptText`) for readability in agent
   receipts, consistent with the existing `"frame"/"clip"/"audio"` values.

## Deviations

- **`indexAudio` merge preservation** (not in the task list): required for correctness —
  without it the audio re-pass erases transcript fields from an otherwise current record.
- **Backfill gap (inherent to the specified flow):** assets already fully indexed when this
  ships are "current", so `runGemmaPass`'s staleness guards early-return and they only gain
  transcript vectors on their next reindex (file change or model bump). Followed the task's
  explicit "after successful index calls" placement; bumping `modelVersion` to force a
  backfill was rejected because it would re-embed all visuals.
- **Test-side compile fixes** (hoisted `try await` out of `==` operands) — Swift syntax, not
  a behavior deviation.

## Gates

- `swift build` — Build complete, no source warnings (module-cache PCM notes only).
- `swift test --filter ClipEmbedStoreTests` — 4/4 passed.
- `swift test --filter GemmaIndexerTests` — 11/11 passed (incl. AudioPCMExtractorTests).
- `swift test --filter GemmaSearchTests` — 6/6 passed.
- `swift test --filter SceneTaggerTests` — 5/5 passed (clustering inputs untouched).
- Extra regression: `GemmaEndToEndTests` 1/1, `SearchIndexCoordinatorTests` 5/5,
  `FootageGroupsTests` 6/6 — all green.

Untouched as required: `recomputeSceneTags`/SceneTagger clustering (visual-only),
`shotSummaryJSON`, `PreviewContainerView.swift`, `.zcodeignore`, `Package.resolved` (left
dirty, unstaged — the build re-resolved it; not committed).
