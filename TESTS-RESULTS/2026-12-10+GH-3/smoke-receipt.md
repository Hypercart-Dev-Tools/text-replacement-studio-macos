# GH-3 Verification & Smoke Receipt (2026-12-10)

## Red Control (before `scripts/native_to_json.py` fix)

- Command: `python3 scripts/target_save_check.py`
- Result: `9/11 passed` (exit 1) — both new CloudKit timestamp assertions failed with `KeyError: 'created_at'` on unchanged `native_to_json.py`.

## Automated Suites (after Phase 1 + Fable 5.2 QA refinements)

- `python3 scripts/target_save_check.py`: **11/11 passed** (CloudKit extraction, flattened-`ZTIMESTAMP` immunity, NULL/corrupt blob fallback, identical-phrase duplicate merge with CloudKit priority, divergent-phrase first-row preservation + no-op Apply `ZTIMESTAMP` preservation).
- `python3 scripts/replacements_common.py`: `replacements_common selftest: ok`.
- `python3 scripts/roundtrip_check.py <exported temp json>`: `ok: 245 replacements round-tripped successfully`.
- `cd macOS && swift test`: **89/89 passed, 0 failures**
  - XCTest: 24/24 (`ReplacementApplyPreflightTests`: 13, `ReplacementFailureExplainerTests`: 11)
  - Swift Testing: 65/65 across 8 suites (`CanonicalReplacementCodecTests`: 8, `ReplacementTimestampStoreTests`: 16, `ReplacementSortOrderTests`: 4, `AppleDatabaseBridgeE2ETests`: 7, `DeleteTransportTests`, `ReplacementLinterTests`, `ReplacementMergeEngineTests`, `ReplacementSearchRankingTests`) plus the top-level `applePlistCodecRoundTripsItems` test in `ApplePlistCodecTests.swift`.
- `cd macOS && swift build -c release --product TextReplacementStudio`: clean release build, 0 warnings.

## Disposable-Copy Live DB Smoke Test (main + adjacent paths)

Executed strictly against a disposable temp copy of `~/Library/KeyboardServices/TextReplacements.db` (plus `-wal`/`-shm`); live DB untouched.

- **Main path (export + provenance + duplicate merge):**
  - Exported 245 unique shortcuts from 248 active rows: `cloudkit=244`, `local=1` (NULL `ZREMOTERECORDINFO`), `none=0`.
  - All 3 identical-phrase duplicate shortcut pairs merged cleanly to `min(RecordCtime)` and `max(RecordMtime)` (`timestamp_source="cloudkit"`).
  - Top Date Modified items surface real cross-device CloudKit edits rather than flattened bulk `ZTIMESTAMP`s. Note: CloudKit `RecordMtime` records the last CloudKit upload time (so historical bulk CloudKit uploads remain reflected in historical dates; once a row's CloudKit watermark is recorded, unchanged rows keep their observed `updatedAt` so future bulk re-uploads cannot flatten Date Modified).
- **Adjacent path 1 (unchanged no-op Apply):**
  - `json_to_apple_sqlite.py --strategy merge --apply` against the exported JSON reported `plan: add=0, update=0, delete=0, skip=245` and preserved every `ZTIMESTAMP` across all 248 active rows (`0/248` touched).
- **Adjacent path 2 (corrupt `ZREMOTERECORDINFO` fallback):**
  - Corrupting `ZREMOTERECORDINFO` on one active row in the disposable copy degraded cleanly to `timestamp_source="local"`, `created_at=null`, valid `updated_at` from `ZTIMESTAMP` with exit 0.

## Verification Boundary Note

- `StudioModel` lives in the `TextReplacementStudio` executable target (not importable by `TextReplacementCoreTests`) and targets the live DB/sidecar. Its `timestampSaveTask?.cancel()`, return adoption (`replacements = stamped; importedBaseline = stamped`), `touch` clearing of `sourceTimestamps`, and `sortOrder.effective(for: filter)` wiring are verified by release compilation and code inspection, while the core store and sort-resolution contracts are proven by `ReplacementTimestampStoreTests` and `ReplacementSortOrderTests`.
