# Scene Tagger — EmbeddingGemma 2 clip clusters in the Shot Library

Branch `feat/embeddinggemma2`, commit `feat(shots): scene tags from gemma clip clusters in shot library`. Not pushed.

## What was built

Every analyzed video shot in the Shot Library now carries a stable `sceneTag` (e.g. `"Scene 3"`) computed from whole-clip EmbeddingGemma 2 embeddings: all video assets are clustered with `FootageGroups.groups` (k-means over 256-dim Matryoshka-truncated clip vectors, size-desc groups so index 0 = biggest scene) and each entry in a cluster gets that cluster's label.

## Files

| File | Change |
|---|---|
| `Sources/PalmierPro/ShotLibrary/SceneTagger.swift` (new) | `enum SceneTagger`: `sceneAssignments(items:k: = 12) -> [String: Int]` (id → group index; ids without a usable vector absent), `sceneLabel(seed:)`, `label(for:)` (`"Scene \(index+1)"`) |
| `Sources/PalmierPro/Models/ShotLibrary.swift` | `ShotEntry.sceneTag: String?` + tolerant `decodeIfPresent` (old shot-library.json loads unchanged) |
| `Sources/PalmierPro/ShotLibrary/ShotLibraryManager.swift` | `recomputeSceneTags() async` — snapshot (entry, video asset url) + `searchIndex.gemmaSourceMap()` on MainActor, `Task.detached(priority: .utility)` does `GemmaIndexer.key` + `ClipEmbedStore.load` (file I/O off-main) + `SceneTagger.sceneAssignments`, applies back on main only when `generation` is still current and the task isn't cancelled. Called once per analysis batch in `startDraining`'s completion, right after `recomputeIdentityGroups()` and before `onPersistentStateChanged` (so tags land in the same save) |
| `Sources/PalmierPro/Agent/Tools/ToolExecutor+Shots.swift` | `sceneTag` included in both get_shot_library serializers (`shotSummaryJSON` compact + `shotJSON` detailed) when non-nil |
| `Sources/PalmierPro/Agent/Tools/ToolDefinitions.swift` | get_shot_library description mentions sceneTag (same-scene semantics + compact-view field list) |
| `Sources/PalmierPro/Agent/Tools/AgentInstructions.swift` | One added sentence: same sceneTag = same scene; prefer one good shot per scene |
| `Tests/PalmierProTests/Search/SceneTaggerTests.swift` (new) | 5 tests (below) |

## Decisions

- **Hook point: batch end, mirroring `personGroup`.** `recomputeIdentityGroups()` runs once per analysis batch, not per asset; scene tags follow the same discipline. This is the "pass that has access to assets" the batch drain already is.
- **Re-analysis semantics.** `sceneTag` is computed, not user-edited, so it is NOT added to the `prior.edited` preserve block (same as `personGroup`). Re-analysis re-stamps it at batch end; entries whose id isn't in the assignment map (no clip embedding) keep whatever they had — existing tags survive partial re-analysis unless recomputed.
- **I/O isolation.** Follows the exact `FootageGroupsView.recompute()` pattern: MainActor snapshot + `gemmaSourceMap()`, detached utility task for `ClipEmbedStore.load` reads and clustering, value applied on main after a generation + cancellation revalidation (a `cancelAll` mid-await applies nothing and cannot clobber a newer drain's state).
- **Determinism.** `FootageGroups.groups` already sorts size-desc and its k-means is seeded; `sceneAssignments` adds no ordering of its own, so "Scene 1" is deterministic for a given asset set.
- **Tool description updated** because the schema says the compact view's field list; per AGENTS.md tool-contract discipline the JSON key `sceneTag` is stable and machine-facing.

## Test output

- `swift test --filter SceneTaggerTests` — 5/5 passed: `partitionsIdsAcrossGroups` (9 ids, 3 clusters, distinct sizes, biggest = index 0), `idsWithoutUsableVectorAreAbsent` (short/empty vectors dropped), `fewerThanTwoUsableItemsYieldEmptyDict` (empty / singleton / one-usable), `deterministicAcrossCalls`, `labelsAreStableAndIndexedFromOne`.
- Neighbors after integration: `FootageGroupsTests` 6/6, `ShotLibraryTests` (4 suites) 11/11, `ToolExecutor*` 152/152.
- `swift build` clean (only pre-existing stale-ModuleCache PCM warnings; no errors).

## Not committed (pre-existing dirty state, untouched)

`Package.resolved`, `Sources/PalmierPro/Preview/PreviewContainerView.swift`, `.zcodeignore`, `.superpowers/`.
