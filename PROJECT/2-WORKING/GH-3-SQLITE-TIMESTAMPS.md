---
title: Read synced CloudKit timestamps from macOS TextReplacements.db for Recently Changed and date sorts
status: In Progress (2-WORKING)
goal: Read synced CloudKit timestamps from TextReplacements.db and reconcile with the local sidecar so Recently Changed and date sorts work across devices
created: 2026-12-10
updated: 2026-12-10
owner: noelsaw1
gh_issue: 3
source: https://github.com/Hypercart-Dev-Tools/text-replacement-studio-macos/issues/3
doc_type: bugfix
complexity: 2
risk: 1
effort: 2
phases: 1
ratings_provisional: false
non_goals:
  - Showing ModifiedByDevice or per-row timestamp badges in the Studio UI
  - Modifying json_to_apple_sqlite.py write semantics, ZREMOTERECORDINFO blobs, or divergent duplicate-shortcut conflict resolution
  - Persisting the user's chosen sortOrder across app restarts
---

# GH-3 — Read synced CloudKit timestamps from macOS TextReplacements.db for Recently Changed and date sorts

## Status

| What was just completed | What's next |
|---|---|
| Codex Plan QA Round 3 Approved (`fa2b3da`). Implemented Phase 1 end-to-end (`native_to_json.py`, `Replacement.swift`, `CanonicalReplacementCodec.swift`, `ReplacementTimestampStore.swift`, `ReplacementSortOrder.swift`, `StudioModel.swift`), confirmed red control, verified 87/87 Swift tests + 11/11 Python tests + clean release build + disposable-copy live DB smoke receipt (`TESTS-RESULTS/2026-12-10+GH-3/smoke-receipt.md`). | Run Final Codex Relay QA (Pass 2), open PR, run Fable 5.2 3rd QA pass, merge into `main`, retire task clone, and recompile `/Applications/Text Replacement Studio.app`. |

## Task Rating (PRS — 2026-12-10)

- **Rated:** `72/48/50/78` (`pri/sev/appeal/effort`) — repo has no `releases.db`; recorded here and on GH-3 per start-task rating policy.
- **Consequence / Impact:** "Recently Changed", "Date Modified", and "Date Created" are misleading or empty for cross-device synced shortcuts (on the operator's live Mac, 244/245 rows in `timestamps.json` are stuck at `.distantPast`). No data loss or crash (`sev=48`), high operator priority (`pri=72`), neutral appeal (`appeal=50`), surgical multi-file fix (`effort=78`).
- **Recurrence:** 0 issues in the last 14 days vs 0 in the prior 14 days (total repo history has 2 prior issues; GH-1 ~4 months ago misdiagnosed Apple's DB as having no per-item creation-date field because it only inspected `scripts/native_to_json.py`).

## Grounded Recon (`4a7a79e`)

- **Live DB probe (`~/Library/KeyboardServices/TextReplacements.db`, read-only):**
  - 248 active rows (`COALESCE(ZWASDELETED, 0) = 0`), 0 tombstones.
  - 247/248 rows have a non-null `ZREMOTERECORDINFO` (`NSKeyedArchiver` binary plist wrapping a CloudKit `CKRecord`). Every one of the 247 parses cleanly via Python stdlib `plistlib.loads` with millisecond-precision `RecordCtime` (creation date) and `RecordMtime` (last synced modification date) as Core Data epoch (`2001-01-01T00:00:00Z`) floats (`NS.time`), plus `ModifiedByDevice` spanning 4 devices.
  - 1/248 row (`~look`) has `ZREMOTERECORDINFO IS NULL` (newly created locally, not yet CloudKit-synced) and carries a valid `ZTIMESTAMP`.
  - 247/248 rows share an identical `ZTIMESTAMP` (`2026-12-09 20:26:44 PST`) from a prior bulk write by an older app build, proving `ZTIMESTAMP` cannot blindly override `RecordMtime`.
  - 3 active shortcuts have CloudKit duplicate records (`~checklist`, `~next`, `~workhorse`), all 3 with **identical phrases** across both rows, where the higher-`Z_PK` row carries the newer iPhone CloudKit timestamp.
- **Live sidecar probe (`~/Library/Application Support/TextReplacementStudio/timestamps.json`):**
  - 245 entries; 244 have `createdAt = updatedAt = -63114076800` (`Date.distantPast`), 1 (`~add`) has a local edit timestamp (`2026-12-09 21:01:40 PST`, while its `ZREMOTERECORDINFO.RecordMtime` is still `2026-10-15` awaiting CloudKit upload).
- **Code seams traced:**
  - `scripts/native_to_json.py:38-69` — exports `ZSHORTCUT, ZPHRASE` only, dedupes first-seen in `ORDER BY ZSHORTCUT COLLATE NOCASE`.
  - `scripts/json_to_apple_sqlite.py:246-252,405-422` — `current_by_shortcut` selects the first active row for a shortcut and `needs_update` compares against that row; exporter content selection must stay aligned with this so no-op Apply never triggers spurious updates.
  - `macOS/Sources/TextReplacementCore/Models/Replacement.swift:4-43,103-114` — `createdAt`/`updatedAt` default to `Date()`; `isRecentlyChanged` checks `updatedAt > now - 7d`.
  - `macOS/Sources/TextReplacementCore/Codecs/CanonicalReplacementCodec.swift:35-56` — decodes `keyboard-replacements.v1` without timestamp fields.
  - `macOS/Sources/TextReplacementCore/Storage/ReplacementTimestampStore.swift:18-24,56-127` — `Entry` stores `shortcut`, `fingerprint`, `createdAt`, `updatedAt` (no source watermarks); `reconcile(_:)` ignores imported dates and seeds first-run rows as `.distantPast`.
  - `macOS/Sources/TextReplacementCore/Models/ReplacementSortOrder.swift:20-35` — `.dateModified` and `.dateCreated` sort descending with no deterministic tie-breaker; `TextReplacementCoreTests` tests `TextReplacementCore` only (`macOS/Package.swift`).
  - `macOS/Apps/TextReplacementStudio/StudioModel.swift:41-59,91-103,179-183,248-255,297-318` — `filtered(_:search:)` leaves `.recentlyChanged` in `.manual` (alphabetical) order; `touch(_:)` bumps `updatedAt` and schedules debounced `record`; `pushToMacOS` calls `timestamps.reconcile(survivors)` without cancelling pending debounce or assigning the returned stamped rows.
  - Verified all other consumers of canonical JSON (`scripts/replacements_common.py`, `scripts/json_to_apple_sqlite.py`, `scripts/json_to_native.py`, `scripts/json_to_md.py`, `scripts/roundtrip_check.py`, `scripts/lint_replacements.py`, `web/serve.py`) tolerate optional item fields unchanged.

## Triangulate Card

- **Authority question:** Shifting primary timestamp authority from the per-Mac `timestamps.json` sidecar to Apple's synced `TextReplacements.db` (`ZREMOTERECORDINFO` CloudKit `RecordCtime`/`RecordMtime`, falling back to `ZTIMESTAMP` only when `ZREMOTERECORDINFO` is absent/unparseable), reconciled with `timestamps.json` (extended with separate optional CloudKit and local-fallback watermarks) for local edits awaiting CloudKit sync.
- **SUBJECT:** Read synced CloudKit timestamps from `TextReplacements.db` and reconcile with `ReplacementTimestampStore`, plus fix Recently Changed default sort & tie-breaking.
- **CELL:** `irreversible` (canonical JSON gains optional `created_at`/`updated_at`/`timestamp_source`; sidecar gains optional `lastCloudKitUpdatedAt`/`lastLocalUpdatedAt` and upgrades legacy `.distantPast` entries on next import) × `crossing` (Python exporter → Swift codec → timestamp store → sort order → StudioModel) → **floor: full**.
- **GROUND:** All 7 code seams and all 7 canonical JSON consumers read and verified (`file:line` above).
- **FALSIFY:**
  1. Belief *"take `max(RecordMtime, ZTIMESTAMP)`"* — **DISPROVED** by live DB: 247/248 rows have flattened `ZTIMESTAMP` (`20:26:44`) from an earlier bulk write, so `max` would falsely flag the whole library as changed today. Fix: prefer `ZREMOTERECORDINFO`; use `ZTIMESTAMP` **only** when `ZREMOTERECORDINFO` is absent/unparseable.
  2. Belief *"compare `dbUpdated` against `entry.updatedAt` on fingerprint change"* — **DISPROVED** by Codex Plan QA Round 1: a local edit at day 20 followed by a day-10 remote edit arriving on day 30 yields `day 10 <= day 20` and would stamp `day 30`; conversely a legacy `.distantPast` entry edited in System Settings before sync yields `day 1 > .distantPast` and would hide the fresh edit. Fix: track observed source watermarks separately from local `updatedAt`.
  3. Belief *"a single `lastSourceUpdatedAt` suffices for both CloudKit and fallback `ZTIMESTAMP`"* — **DISPROVED** by Codex Plan QA Round 2: observing a NULL-blob row with local `ZTIMESTAMP` day 20, then receiving the same content with CloudKit `RecordMtime` day 1, would leave a single watermark stuck at day 20 so a later day-10 CloudKit edit arriving on day 30 would fail `day 10 > day 20` and falsely stamp day 30. Fix: carry `"timestamp_source": "cloudkit" | "local"` from exporter → codec → store and track `lastCloudKitUpdatedAt` and `lastLocalUpdatedAt` independently on `Entry`.
  4. Belief *"switch `native_to_json.py` dedup to pick newest duplicate row unconditionally"* — **DISPROVED** by Codex Plan QA Round 1: `json_to_apple_sqlite.py:246-252` selects the first active row; picking a different phrase in `native_to_json.py` breaks no-op Apply timestamp preservation (`AppleDatabaseBridgeE2ETests`). Fix: keep first-row content selection aligned with `json_to_apple_sqlite.py`; only merge timestamps from duplicate rows that have the **identical phrase** (which covers 3/3 live DB duplicates with zero writer divergence).
- **SMALLEST:** Extend existing `native_to_json.py`, `CanonicalReplacementCodec`, `ReplacementTimestampStore`, `ReplacementSortOrder`, and `StudioModel` — zero new services, daemons, or UI chrome. Skipped: showing `ModifiedByDevice` in UI, resolving divergent duplicate-shortcut phrases in `json_to_apple_sqlite.py`, adding a UI automation harness.
- **UNKNOWNS:** Whether future macOS versions change `NSKeyedArchiver` top-level keys (`RecordCtime`/`RecordMtime`). Mitigated by defensive dict/UID parsing that gracefully falls back to `ZTIMESTAMP` and never fails export.

## Preflight Bet Check

- **Outcome sought:** Opening Text Replacement Studio on any Mac immediately shows accurate cross-device **Recently Changed** (newest first), **Date Modified**, and **Date Created** ordering — while still capturing local Studio and System Settings edits before CloudKit syncs, keeping local fallback `ZTIMESTAMP` watermarks isolated from CloudKit watermarks, and preserving `json_to_apple_sqlite.py` no-op semantics.
- **Smallest viable bet:** Optional `created_at`/`updated_at`/`timestamp_source` in `native_to_json.py` (stdlib `plistlib`) → optional `ReplacementSourceTimestamps` parsed in `CanonicalReplacementCodec` → provenance-separated watermarks (`lastCloudKitUpdatedAt`, `lastLocalUpdatedAt`) in `ReplacementTimestampStore` → `ReplacementSortOrder.effective(for:)` + deterministic tie-breakers in `TextReplacementCore` wired into `StudioModel`. Explicitly **not** building UI badges, new storage tables, or writer changes.
- **Alternatives rejected:**
  - *Reading SQLite directly in Swift (GRDB):* Duplicates `native_to_json.py`'s hardened read-only/tombstone/dedup seam and breaks `PythonBridge` (`AppleDatabaseImporter.swift:3-4`).
  - *Using `ZTIMESTAMP` alone:* Per-device and vulnerable to bulk rewrites (falsified on live DB).
  - *Single conflated watermark across CloudKit and local `ZTIMESTAMP`:* Falsified by Codex Round 2 on the NULL-blob → CloudKit transition.
- **Rollback / containment:** Purely additive optional JSON keys (`created_at`/`updated_at`/`timestamp_source`), optional sidecar keys (`lastCloudKitUpdatedAt`/`lastLocalUpdatedAt`), and optional Swift property (`sourceTimestamps: ReplacementSourceTimestamps? = nil`). Reverting the commit restores prior behavior with zero DB or schema migration impact (`timestamps.json` remains valid `keyboard-replacement-timestamps.v1`).

## Smallest Affected Surface (Canonical Writers Extended)

1. `scripts/native_to_json.py` (canonical DB reader):
   - Dynamically inspect `PRAGMA table_info(ZTEXTREPLACEMENTENTRY)` for `ZTIMESTAMP`, `ZREMOTERECORDINFO` (so minimal schemas continue working).
   - Parse `ZREMOTERECORDINFO` via stdlib `plistlib.loads`: extract `RecordCtime` and `RecordMtime` (`$top` UID → `$objects[uid]["NS.time"]`, Core Data epoch `2001-01-01T00:00:00Z`, finite float check).
   - Timestamp resolution per row:
     - If `ZREMOTERECORDINFO` yields valid `RecordCtime` and/or `RecordMtime`: `created_at = RecordCtime` (if present), `updated_at = RecordMtime` (if present; else `RecordCtime`), `timestamp_source = "cloudkit"`.
     - Else if `ZTIMESTAMP` is present and finite: `created_at = None`, `updated_at = ZTIMESTAMP`, `timestamp_source = "local"` (does not fabricate creation date when only local modification stamp exists).
     - Else: `created_at = None`, `updated_at = None`, `timestamp_source = None`.
   - Format timestamps as ISO-8601 UTC with millisecond precision when sub-second digits are non-zero (else whole seconds `Z`).
   - Duplicate active shortcuts: preserve **first-row content selection** (`ORDER BY ZSHORTCUT COLLATE NOCASE`, matching `json_to_apple_sqlite.py:246-252` so no-op Apply never triggers spurious updates) and emit the existing stderr duplicate warning. When a skipped duplicate has the **exact same phrase** as the kept row, merge its timestamps onto the kept row respecting provenance priority: if either row is `"cloudkit"`, merge CloudKit timestamps (`updated_at = max`, `created_at = min` across CloudKit rows) and emit `"cloudkit"`; only if both are `"local"` merge local `updated_at = max` and emit `"local"`. Divergent-phrase duplicate resolution stays out of scope (non-goal).
   - Emit `"created_at"`, `"updated_at"`, and `"timestamp_source"` keys on each exported item.
2. `macOS/Sources/TextReplacementCore/Models/Replacement.swift`:
   - Add `public enum ReplacementTimestampSource: String, Codable, Hashable, Sendable { case cloudKit = "cloudkit", local = "local" }`.
   - Add `public struct ReplacementSourceTimestamps: Codable, Hashable, Sendable { public var createdAt: Date?; public var updatedAt: Date?; public var source: ReplacementTimestampSource }`.
   - Add optional `public var sourceTimestamps: ReplacementSourceTimestamps?` (default `nil`, excluded from `contentFingerprint`, never encoded to canonical JSON so writer payloads are unchanged).
3. `macOS/Sources/TextReplacementCore/Codecs/CanonicalReplacementCodec.swift`:
   - Add optional `created_at: String?`, `updated_at: String?`, `timestamp_source: String?` on `Item` for decoding (leave `encode` omitting them so `json_to_apple_sqlite.py` payloads remain minimal and untouched).
   - Parse ISO-8601 with `.withInternetDateTime` + `.withFractionalSeconds`, falling back to `.withInternetDateTime`.
   - Resolve `source`: `item.timestamp_source.flatMap(ReplacementTimestampSource.init(rawValue:)) ?? (parsedCreated != nil ? .cloudKit : .local)` when at least one date parses.
   - When at least one parsed date exists, populate `sourceTimestamps` and set `createdAt = parsedCreated ?? parsedUpdated ?? now`, `updatedAt = parsedUpdated ?? parsedCreated ?? now`. When neither exists, leave `sourceTimestamps = nil`.
4. `macOS/Sources/TextReplacementCore/Storage/ReplacementTimestampStore.swift`:
   - Add two optional provenance-separated watermarks to `Entry`: `var lastCloudKitUpdatedAt: Date?` and `var lastLocalUpdatedAt: Date?` (backwards-compatible with existing `keyboard-replacement-timestamps.v1` JSON; legacy files decode both as `nil`).
   - Reconcile with explicit clock injection (`now: Date = Date()`) for deterministic exact-date testing:
     - For incoming `src = replacement.sourceTimestamps`: `dbCreated = src?.createdAt`, `dbUpdated = src?.updatedAt ?? src?.createdAt`, `source = src?.source`.
     - **Known shortcut (`entry` exists):**
       - `createdAt`: if `let dbCreated` → `entry.createdAt == .distantPast ? dbCreated : min(entry.createdAt, dbCreated)`; else if `entry.createdAt == .distantPast`, upgrade to `dbUpdated ?? entry.createdAt`; else keep `entry.createdAt`.
       - `updatedAt` when `entry.fingerprint == fingerprint` (unchanged content):
         - If `let dbUpdated`: `max(entry.updatedAt, dbUpdated)`. (Upgrades legacy `.distantPast`, preserves unsynced local Studio edits, preserves day-20 local edit when day-1 CloudKit metadata first arrives, advances when CloudKit syncs newer time.)
         - Else: keep `entry.updatedAt`.
       - `updatedAt` when `entry.fingerprint != fingerprint` (content changed):
         - Select the matching prior watermark for `source`: `priorWatermark = (source == .cloudKit) ? entry.lastCloudKitUpdatedAt : (source == .local ? entry.lastLocalUpdatedAt : nil)`.
         - If `let dbUpdated`, `let priorWatermark`, `dbUpdated > priorWatermark`: use `dbUpdated`! (Proves the same provenance clock actually advanced — accurately stamps remote CloudKit edits whether 2 hours or 20 days old, even after an unrelated local edit or a NULL-blob → CloudKit transition.)
         - Else: use `now`! (Conservative policy when the matching watermark did NOT advance or had no prior observation: catches fresh unsynced System Settings edits on both current and legacy `.distantPast` sidecars, and stamps Apply time on local Studio Apply.)
       - Watermarks on `next`:
         - If `source == .cloudKit`, `let dbUpdated`: `next.lastCloudKitUpdatedAt = entry.lastCloudKitUpdatedAt.map { max($0, dbUpdated) } ?? dbUpdated`; preserve `entry.lastLocalUpdatedAt`.
         - Else if `source == .local`, `let dbUpdated`: `next.lastLocalUpdatedAt = entry.lastLocalUpdatedAt.map { max($0, dbUpdated) } ?? dbUpdated`; preserve `entry.lastCloudKitUpdatedAt`.
         - Else (`src == nil`, e.g., Apply or legacy JSON): preserve BOTH `entry.lastCloudKitUpdatedAt` and `entry.lastLocalUpdatedAt`!
     - **Unknown shortcut (`entry` absent):**
       - If `let src`, `dbCreated != nil || dbUpdated != nil`: `createdAt = dbCreated ?? dbUpdated!`, `updatedAt = dbUpdated ?? dbCreated!`; set `lastCloudKitUpdatedAt = (src.source == .cloudKit ? dbUpdated : nil)` and `lastLocalUpdatedAt = (src.source == .local ? dbUpdated : nil)`.
       - Else (no DB timestamps): keep exact legacy behavior (`firstRun ? .distantPast : now`, both watermarks `nil`).
   - **Documented limitations (explicit):**
     - *External unsynced edits before first observation of that provenance:* When a legacy sidecar (`lastCloudKitUpdatedAt == nil`) or first-ever CloudKit observation sees a changed fingerprint, we conservatively stamp `now` (observation time) so a fresh local edit is never hidden behind a stale CloudKit date.
     - *NULL-blob row later gaining CloudKit `RecordCtime`:* `min(entry.createdAt, dbCreated)` retains the earlier timestamp (e.g., an earlier CloudKit `RecordCtime` wins over a later local fallback, while a later upload time does not overwrite an earlier local creation time).
     - *Shortcut-keyed identity:* Unobserved delete + re-add of the exact same shortcut between two launches, or deleting the final row (where the empty-import guard preserves prior sidecar state), may retain earlier `createdAt` via `min`.
5. `macOS/Sources/TextReplacementCore/Models/ReplacementSortOrder.swift` & `macOS/Apps/TextReplacementStudio/StudioModel.swift`:
   - Add `ReplacementSortOrder.effective(for filter: ReplacementFilter) -> ReplacementSortOrder` in `TextReplacementCore` (returns `.dateModified` when `filter == .recentlyChanged && self == .manual`, else `self`).
   - In `ReplacementSortOrder.sorted(order:)`: add deterministic tie-breakers (`.dateModified`: `updatedAt >`, then `createdAt >`, then `normalizedShortcut` case-insensitive ascending, then raw `shortcut <`; `.dateCreated`: `createdAt >`, then `updatedAt >`, then shortcut tie-breakers; `.alphabetical`: case-insensitive ascending, then raw `shortcut <`).
   - In `StudioModel`:
     - `filtered(_:search:)` uses `sortOrder.effective(for: filter)`.
     - `touch(_:)` clears `replacements[i].sourceTimestamps = nil` so an in-app edit never carries stale import source timestamps into Apply.
     - `pushToMacOS` cancels pending `timestampSaveTask` before calling `let stamped = await timestamps.reconcile(survivors)` and assigns `replacements = stamped; importedBaseline = stamped` so UI and persisted sidecar clocks stay identical and a pending debounce task cannot fire mid- or post-Apply.

## Bounded Test Scope & Explicit Non-Scope

- **In scope (commensurate with change):**
  - `scripts/target_save_check.py`: add tests for `native_to_json.py` extracting CloudKit `RecordCtime`/`RecordMtime` (`timestamp_source == "cloudkit"`) from an `NSKeyedArchiver` binary plist in `ZREMOTERECORDINFO`, ignoring a newer flattened `ZTIMESTAMP` when `ZREMOTERECORDINFO` is present, falling back to `ZTIMESTAMP` (`timestamp_source == "local"`, `created_at == None`) when `ZREMOTERECORDINFO` is NULL, handling corrupt `ZREMOTERECORDINFO` gracefully, merging timestamps for identical-phrase duplicates (preferring CloudKit over local) while keeping first-row content for divergent duplicates (plus verifying read → unchanged Apply stays a true no-op on divergent duplicates).
  - `macOS/Tests/TextReplacementCoreTests/CanonicalReplacementCodecTests.swift`: decode ISO-8601 timestamps (with and without fractional seconds) plus `timestamp_source` (`"cloudkit"` / `"local"`), verify `sourceTimestamps` populated vs `nil` when absent, verify `encode` omits all three timestamp fields cleanly.
  - `macOS/Tests/TextReplacementCoreTests/ReplacementTimestampStoreTests.swift`: keep all 8 existing legacy tests green; add exact-date sequential tests for:
    1. First-run with DB timestamps surfacing `<7d` remote edits and keeping `>7d` quiet.
    2. Upgrading legacy `.distantPast` sidecar (`lastCloudKitUpdatedAt == nil`) — unchanged rows upgrade to exact `dbUpdated`/`dbCreated`; changed row with stale `dbUpdated` (System Settings edit before sync) stamps `now` and surfaces as Recently Changed.
    3. Local edit at day 20 (`record` + Apply `reconcile` with `sourceTimestamps = nil`, preserving `lastCloudKitUpdatedAt = day 1`), followed by remote content change at day 10 arriving on day 30 → stamps **day 10** (`isRecentlyChanged(now: day 30) == false`).
    4. **NULL-blob → CloudKit transition (Codex R2 falsifier):** Observe NULL-blob row with local `ZTIMESTAMP = day 20` (`source: .local`); later receive same content with CloudKit `RecordMtime = day 1` (`source: .cloudKit`) → unchanged branch preserves `updatedAt = day 20` AND establishes `lastCloudKitUpdatedAt = day 1`; then on day 30 receive different content remotely modified on day 10 (`source: .cloudKit`) → stamps **day 10** with `isRecentlyChanged(now: day 30) == false`!
    5. Local edit at day 20 followed by relaunch before CloudKit sync (`fingerprint` matches, stale `dbUpdated = day 1`) → preserves **day 20**; later CloudKit sync (`dbUpdated = day 21`) advances to **day 21**.
    6. Apply-before-debounce core contract: `reconcile` called directly with `sourceTimestamps = nil` and changed content (no preceding `record`) returns exact Apply `now` timestamp, updates fingerprint, preserves prior CloudKit watermark, and survives subsequent re-import before CloudKit sync.
    7. Unsynced NULL-blob row (`dbCreated == nil, dbUpdated != nil, source: .local`) edited twice preserves initial `createdAt` and advances `updatedAt` via `lastLocalUpdatedAt`.
  - `macOS/Tests/TextReplacementCoreTests/ReplacementSortOrderTests.swift`: test `ReplacementSortOrder.effective(for:)` across `.recentlyChanged` + `.manual` vs explicit overrides vs other filters, plus deterministic tie-breaking for `.dateModified`, `.dateCreated`, and `.alphabetical`.
- **Explicit non-scope & verification boundary:**
  - `StudioModel` lives inside the `TextReplacementStudio` executable target (not importable by `TextReplacementCoreTests`) and hardcodes the live DB/sidecar paths. We do NOT mutate the live DB or invent a GUI automation harness or add test-only DB overrides to `StudioModel`. Accordingly, `StudioModel`'s debounce cancellation, `reconcile` return adoption, and `touch` clearing of `sourceTimestamps` are verified by release compilation (`swift build -c release`) and code review, while the core store contract and the disposable-copy Python/Swift round-trip are verified by executable tests and the smoke receipt (no false red-coverage claim on the GUI 1-second debounce timer).

## Phase 1 — Ordered Implementation & Inline Verification

1. Update `scripts/native_to_json.py` to decode `ZREMOTERECORDINFO` (`RecordCtime`/`RecordMtime`, `"cloudkit"`) with `ZTIMESTAMP` (`"local"`) fallback and identical-phrase duplicate timestamp merging.
   - *Red control:* On unchanged `native_to_json.py`, the new CloudKit timestamp test in `target_save_check.py` fails (no `created_at`/`updated_at`/`timestamp_source` emitted).
   - *Verify:* `python3 scripts/target_save_check.py`.
2. Update `Replacement.swift` and `CanonicalReplacementCodec.swift` to carry and decode optional `created_at`/`updated_at`/`timestamp_source` into `sourceTimestamps` (omitted on `encode`).
   - *Verify:* `cd macOS && swift test --filter CanonicalReplacementCodecTests`.
3. Update `ReplacementTimestampStore.swift` with separate `lastCloudKitUpdatedAt` / `lastLocalUpdatedAt` watermarks and exact reconciliation rules.
   - *Verify:* `cd macOS && swift test --filter ReplacementTimestampStoreTests`.
4. Update `ReplacementSortOrder.swift` (`effective(for:)` + tie-breakers) and `StudioModel.swift` (`effective(for:)`, `touch` clears `sourceTimestamps`, `pushToMacOS` cancels `timestampSaveTask` and adopts reconciled rows).
   - *Verify:* `cd macOS && swift test` (full Swift suite, including `AppleDatabaseBridgeE2ETests`) + `cd macOS && swift build -c release --product TextReplacementStudio` + `python3 scripts/target_save_check.py` + `python3 scripts/replacements_common.py` + `python3 scripts/roundtrip_check.py` on an exported temp JSON.
5. Smoke test on a disposable copy of the live DB (never mutating the live DB):
   - Main path: export disposable copy of live DB → verify 247 CloudKit rows + 1 local fallback row (`~look`) + identical-phrase duplicate `~checklist` gets newest iPhone timestamp + `CanonicalReplacementCodec` decode + `ReplacementTimestampStore` reconcile.
   - Adjacent path: unchanged no-op Apply preserves all `ZTIMESTAMP`s; local edit Apply + re-import before CloudKit sync preserves Apply time; corrupt/NULL `ZREMOTERECORDINFO` DB degrades cleanly.
   - Commit receipt under `TESTS-RESULTS/2026-12-10+GH-3/`.
6. Update `CHANGELOG.md` and PDDA docs; run `bash utils/pdda/pdda.sh run`.

## Acceptance Checks (Falsifiable)

1. **Red control & CloudKit extraction:** Unchanged `native_to_json.py` fails the new `target_save_check.py` assertion (emits no `created_at`/`updated_at`/`timestamp_source`); fixed exporter emits exact ISO-8601 `created_at`/`updated_at` matching `RecordCtime`/`RecordMtime` with `timestamp_source == "cloudkit"`.
2. **Bulk `ZTIMESTAMP` immunity:** On a DB where all rows have `ZTIMESTAMP = now` but `RecordMtime = 60 days ago`, `native_to_json.py` emits `60 days ago` (`"cloudkit"`) and `isRecentlyChanged()` is `false`.
3. **Provenance-separated watermarks:** Sequential exact-date tests in `ReplacementTimestampStoreTests` prove:
   - (a) Local edit day 20 + remote CloudKit edit day 10 arriving day 30 stamps day 10 (`isRecentlyChanged(now: day 30) == false`).
   - (b) NULL-blob local `ZTIMESTAMP` day 20 → same content CloudKit `RecordMtime` day 1 (preserves `updatedAt = day 20`, sets `lastCloudKitUpdatedAt = day 1`) → remote CloudKit edit day 10 arriving day 30 stamps **day 10** (`isRecentlyChanged(now: day 30) == false`).
   - (c) Legacy `.distantPast` sidecar + System Settings edit with stale `RecordMtime` stamps `now` (detected as recently changed) while unchanged legacy rows upgrade to real DB timestamps.
4. **Core Apply-before-debounce & StudioModel wiring (scoped honestly):** `ReplacementTimestampStoreTests` proves `reconcile` without a prior `record` returns exact Apply `now`, preserves `lastCloudKitUpdatedAt`, and survives relaunch before CloudKit sync; `StudioModel`'s `timestampSaveTask?.cancel()`, return-value adoption (`replacements = stamped; importedBaseline = stamped`), and `touch` clearing of `sourceTimestamps` are verified by release compilation and code inspection (not claimed as GUI-timer red coverage because `StudioModel` lives in the executable target against the live DB).
5. **Recently Changed default ordering (in `TextReplacementCore`):** `ReplacementSortOrder.manual.effective(for: .recentlyChanged) == .dateModified`, explicit sorts stay respected, and equal timestamps tie-break deterministically by secondary date then shortcut.
6. **Duplicate shortcut safety:** Identical-phrase duplicates merge to the newest synced timestamp (CloudKit preferred over local) while divergent-phrase duplicates keep first-row content so `json_to_apple_sqlite.py` no-op Apply preserves all `ZTIMESTAMP`s.

## Lessons Learned

- **Provenance separation matters more than single high-water marks:** Treating CloudKit `RecordMtime` and fallback local `ZTIMESTAMP` as a single watermark lets a local fallback date poison later CloudKit change detection on the NULL-blob → CloudKit transition. Tracking `lastCloudKitUpdatedAt` and `lastLocalUpdatedAt` independently eliminated the entire class of clock-contamination bugs with minimal extra code.
- **Keep exporter and writer duplicate-row selection aligned:** Changing `native_to_json.py` to pick the newest row for divergent-phrase duplicates would silently break `json_to_apple_sqlite.py`'s no-op Apply preservation. Keeping first-row content selection with deterministic `Z_PK` tie-breaking and merging timestamps only across identical-phrase duplicates solved 3/3 live DB duplicates with zero writer divergence.
- **Clear transient import provenance after consumption:** Clearing `sourceTimestamps = nil` inside `ReplacementTimestampStore.reconcile` (in addition to `StudioModel.touch`) guarantees stale import metadata can never leak back into a subsequent Apply reconcile.
- **Verify against a real DB before trusting assumptions:** Inspecting `ZREMOTERECORDINFO` directly disproved both GH-1's assumption ("Apple's DB has no creation date") and the tempting `max(RecordMtime, ZTIMESTAMP)` heuristic (which would have falsely flagged 247/248 rows as modified today).
