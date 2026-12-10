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
| Addressed all 3 Codex Plan QA Round 1 findings: added `lastSourceUpdatedAt` watermark to `ReplacementTimestampStore.Entry`, aligned `native_to_json.py` duplicate-shortcut content selection with `json_to_apple_sqlite.py`, and moved the Recently Changed effective-sort seam into `TextReplacementCore` (`ReplacementSortOrder.effective(for:)`). | Complete Codex Plan QA Round 2 approval, implement Phase 1, run full Swift + Python test suites and smoke checks, run final Codex QA, open PR, run Fable 5.2 3rd QA pass, merge, and recompile. |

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
  - `macOS/Sources/TextReplacementCore/Storage/ReplacementTimestampStore.swift:18-24,56-127` — `Entry` stores `shortcut`, `fingerprint`, `createdAt`, `updatedAt` (no separate source watermark); `reconcile(_:)` ignores imported dates and seeds first-run rows as `.distantPast`.
  - `macOS/Sources/TextReplacementCore/Models/ReplacementSortOrder.swift:20-35` — `.dateModified` and `.dateCreated` sort descending with no deterministic tie-breaker; `TextReplacementCoreTests` tests `TextReplacementCore` only (`macOS/Package.swift`).
  - `macOS/Apps/TextReplacementStudio/StudioModel.swift:41-59,91-103,179-183,248-255,297-318` — `filtered(_:search:)` leaves `.recentlyChanged` in `.manual` (alphabetical) order; `touch(_:)` bumps `updatedAt` and schedules debounced `record`; `pushToMacOS` calls `timestamps.reconcile(survivors)` without cancelling pending debounce or assigning the returned stamped rows.
  - Verified all other consumers of canonical JSON (`scripts/replacements_common.py`, `scripts/json_to_apple_sqlite.py`, `scripts/json_to_native.py`, `scripts/json_to_md.py`, `scripts/roundtrip_check.py`, `scripts/lint_replacements.py`, `web/serve.py`) tolerate optional `created_at`/`updated_at` item fields unchanged.

## Triangulate Card

- **Authority question:** Shifting primary timestamp authority from the per-Mac `timestamps.json` sidecar to Apple's synced `TextReplacements.db` (`ZREMOTERECORDINFO` CloudKit `RecordCtime`/`RecordMtime`, falling back to `ZTIMESTAMP` only when `ZREMOTERECORDINFO` is absent/unparseable), reconciled with `timestamps.json` (extended with optional `lastSourceUpdatedAt` watermark) for local edits awaiting CloudKit sync.
- **SUBJECT:** Read synced CloudKit timestamps from `TextReplacements.db` and reconcile with `ReplacementTimestampStore`, plus fix Recently Changed default sort & tie-breaking.
- **CELL:** `irreversible` (canonical JSON gains optional `created_at`/`updated_at`; sidecar gains optional `lastSourceUpdatedAt` and upgrades legacy `.distantPast` entries on next import) × `crossing` (Python exporter → Swift codec → timestamp store → sort order → StudioModel) → **floor: full**.
- **GROUND:** All 7 code seams and all 7 canonical JSON consumers read and verified (`file:line` above).
- **FALSIFY:**
  1. Belief *"take `max(RecordMtime, ZTIMESTAMP)`"* — **DISPROVED** by live DB: 247/248 rows have flattened `ZTIMESTAMP` (`20:26:44`) from an earlier bulk write, so `max` would falsely flag the whole library as changed today. Fix: prefer `ZREMOTERECORDINFO`; use `ZTIMESTAMP` **only** when `ZREMOTERECORDINFO` is absent/unparseable.
  2. Belief *"compare `dbUpdated` against `entry.updatedAt` on fingerprint change"* — **DISPROVED** by Codex Plan QA Round 1: a local edit at day 20 followed by a day-10 remote edit arriving on day 30 yields `day 10 <= day 20` and would stamp `day 30`; conversely a legacy `.distantPast` entry edited in System Settings before sync yields `day 1 > .distantPast` and would hide the fresh edit. Fix: track optional `lastSourceUpdatedAt: Date?` on `Entry` separately from local `updatedAt`, and compare `dbUpdated` against `entry.lastSourceUpdatedAt` on fingerprint change!
  3. Belief *"switch `native_to_json.py` dedup to pick newest duplicate row unconditionally"* — **DISPROVED** by Codex Plan QA Round 1: `json_to_apple_sqlite.py:246-252` selects the first active row; picking a different phrase in `native_to_json.py` breaks no-op Apply timestamp preservation (`AppleDatabaseBridgeE2ETests`). Fix: keep first-row content selection aligned with `json_to_apple_sqlite.py`; only merge `max(updated_at)` / `min(created_at)` from duplicate rows that have the **identical phrase** (which covers 3/3 live DB duplicates with zero writer divergence).
- **SMALLEST:** Extend existing `native_to_json.py`, `CanonicalReplacementCodec`, `ReplacementTimestampStore`, `ReplacementSortOrder`, and `StudioModel` — zero new services, daemons, or UI chrome. Skipped: showing `ModifiedByDevice` in UI, resolving divergent duplicate-shortcut phrases in `json_to_apple_sqlite.py`.
- **UNKNOWNS:** Whether future macOS versions change `NSKeyedArchiver` top-level keys (`RecordCtime`/`RecordMtime`). Mitigated by defensive dict/UID parsing that gracefully falls back to `ZTIMESTAMP` and never fails export.

## Preflight Bet Check

- **Outcome sought:** Opening Text Replacement Studio on any Mac immediately shows accurate cross-device **Recently Changed** (newest first), **Date Modified**, and **Date Created** ordering — while still capturing local Studio and System Settings edits before CloudKit syncs, without breaking `json_to_apple_sqlite.py` no-op semantics.
- **Smallest viable bet:** Optional `created_at`/`updated_at` in `native_to_json.py` (stdlib `plistlib`) → optional `ReplacementSourceTimestamps` parsed in `CanonicalReplacementCodec` → watermark-separated reconciliation (`lastSourceUpdatedAt`) in `ReplacementTimestampStore` → `ReplacementSortOrder.effective(for:)` + deterministic tie-breakers in `TextReplacementCore` wired into `StudioModel`. Explicitly **not** building UI badges, new storage tables, or writer changes.
- **Alternatives rejected:**
  - *Reading SQLite directly in Swift (GRDB):* Duplicates `native_to_json.py`'s hardened read-only/tombstone/dedup seam and breaks `PythonBridge` (`AppleDatabaseImporter.swift:3-4`).
  - *Using `ZTIMESTAMP` alone:* Per-device and vulnerable to bulk rewrites (falsified on live DB).
  - *Overloading `entry.updatedAt` as both local clock and source watermark:* Falsified by Codex Round 1 (conflates local edit time with observed remote history).
- **Rollback / containment:** Purely additive optional JSON keys (`created_at`/`updated_at`), optional sidecar key (`lastSourceUpdatedAt`), and optional Swift property (`sourceTimestamps: ReplacementSourceTimestamps? = nil`). Reverting the commit restores prior behavior with zero DB or schema migration impact (`timestamps.json` remains valid `keyboard-replacement-timestamps.v1`).

## Smallest Affected Surface (Canonical Writers Extended)

1. `scripts/native_to_json.py` (canonical DB reader):
   - Dynamically inspect `PRAGMA table_info(ZTEXTREPLACEMENTENTRY)` for `ZTIMESTAMP`, `ZREMOTERECORDINFO` (so minimal schemas continue working).
   - Parse `ZREMOTERECORDINFO` via stdlib `plistlib.loads`: extract `RecordCtime` and `RecordMtime` (`$top` UID → `$objects[uid]["NS.time"]`, Core Data epoch `2001-01-01T00:00:00Z`, finite float check).
   - Timestamp resolution per row:
     - If `ZREMOTERECORDINFO` yields valid `RecordCtime` and/or `RecordMtime`: `created_at = RecordCtime` (if present), `updated_at = RecordMtime` (if present; else `RecordCtime`).
     - Else if `ZTIMESTAMP` is present and finite: `created_at = None`, `updated_at = ZTIMESTAMP` (does not fabricate creation date when only local modification stamp exists).
     - Else: `created_at = None`, `updated_at = None`.
   - Format timestamps as ISO-8601 UTC with millisecond precision when sub-second digits are non-zero (else whole seconds `Z`).
   - Duplicate active shortcuts: preserve **first-row content selection** (`ORDER BY ZSHORTCUT COLLATE NOCASE`, matching `json_to_apple_sqlite.py:246-252` so no-op Apply never triggers spurious updates) and emit the existing stderr duplicate warning. When a skipped duplicate has the **exact same phrase** as the kept row, merge its timestamps onto the kept row (`updated_at = max`, `created_at = min` when both present) so identical-phrase CloudKit duplicates (all 3 live DB cases) surface the newest synced timestamp with zero writer divergence. Divergent-phrase duplicate resolution stays out of scope (non-goal).
   - Emit `"created_at"` and `"updated_at"` keys (ISO-8601 string or `None`) on each exported item.
2. `macOS/Sources/TextReplacementCore/Models/Replacement.swift`:
   - Add `public struct ReplacementSourceTimestamps: Codable, Hashable, Sendable { public var createdAt: Date?; public var updatedAt: Date? }`.
   - Add optional `public var sourceTimestamps: ReplacementSourceTimestamps?` (default `nil`, excluded from `contentFingerprint`, never encoded to canonical JSON so writer payloads are unchanged).
3. `macOS/Sources/TextReplacementCore/Codecs/CanonicalReplacementCodec.swift`:
   - Add optional `created_at: String?`, `updated_at: String?` on `Item` for decoding (leave `encode` omitting them so `json_to_apple_sqlite.py` payloads remain minimal and untouched).
   - Parse ISO-8601 with `.withInternetDateTime` + `.withFractionalSeconds`, falling back to `.withInternetDateTime`.
   - When at least one parsed date exists, populate `sourceTimestamps` and set `createdAt = parsedCreated ?? parsedUpdated ?? now`, `updatedAt = parsedUpdated ?? parsedCreated ?? now`. When neither exists, leave `sourceTimestamps = nil`.
4. `macOS/Sources/TextReplacementCore/Storage/ReplacementTimestampStore.swift`:
   - Add optional `var lastSourceUpdatedAt: Date?` to `Entry` (backwards-compatible with existing `keyboard-replacement-timestamps.v1` JSON; legacy files decode `nil`).
   - Reconcile with explicit clock injection (`now: Date = Date()`) for deterministic exact-date testing:
     - **Known shortcut (`entry` exists):**
       - `createdAt`: if `let dbCreated` → `entry.createdAt == .distantPast ? dbCreated : min(entry.createdAt, dbCreated)`; else if `entry.createdAt == .distantPast`, upgrade to `dbUpdated ?? entry.createdAt`; else keep `entry.createdAt`.
       - `updatedAt` when `entry.fingerprint == fingerprint` (unchanged content):
         - If `let dbUpdated`: `max(entry.updatedAt, dbUpdated)`. (Upgrades legacy `.distantPast`, preserves unsynced local Studio edits, advances when CloudKit syncs.)
         - Else: keep `entry.updatedAt`.
       - `updatedAt` when `entry.fingerprint != fingerprint` (content changed):
         - If `let dbUpdated`, `let priorSource = entry.lastSourceUpdatedAt`, `dbUpdated > priorSource`: use `dbUpdated`! (Proves the synced source watermark itself advanced — accurately stamps remote edits whether 2 hours old or 20 days old, even after an unrelated local edit.)
         - Else: use `now`! (Conservative policy when source watermark did NOT advance or had no prior observation: catches fresh unsynced System Settings edits on both current and legacy `.distantPast` sidecars, and stamps Apply time on local Studio Apply.)
       - `next.lastSourceUpdatedAt`: if `let dbUpdated` → `entry.lastSourceUpdatedAt.map { max($0, dbUpdated) } ?? dbUpdated`; else preserve `entry.lastSourceUpdatedAt` (so Apply/legacy reconcile never forgets the last observed CloudKit watermark!).
     - **Unknown shortcut (`entry` absent):**
       - If `dbCreated != nil || dbUpdated != nil`: `createdAt = dbCreated ?? dbUpdated!`, `updatedAt = dbUpdated ?? dbCreated!`, `lastSourceUpdatedAt = dbUpdated`.
       - Else (no DB timestamps): keep exact legacy behavior (`firstRun ? .distantPast : now`, `lastSourceUpdatedAt = nil`).
   - **Documented limitations (explicit):**
     - *External unsynced edits before first observation:* When a legacy sidecar (`lastSourceUpdatedAt == nil`) sees a changed fingerprint, we conservatively stamp `now` (observation time, not the unrecorded external edit time) so a fresh local edit is never hidden behind a stale CloudKit date.
     - *NULL-blob row later gaining CloudKit `RecordCtime`:* `min(entry.createdAt, dbCreated)` retains the earlier local fallback rather than replacing it with a later CloudKit upload timestamp.
     - *Shortcut-keyed identity:* Unobserved delete + re-add of the exact same shortcut between two launches, or deleting the final row (where the empty-import guard preserves prior sidecar state), may retain earlier `createdAt` via `min`.
5. `macOS/Sources/TextReplacementCore/Models/ReplacementSortOrder.swift` & `macOS/Apps/TextReplacementStudio/StudioModel.swift`:
   - Add `ReplacementSortOrder.effective(for filter: ReplacementFilter) -> ReplacementSortOrder` in `TextReplacementCore` (returns `.dateModified` when `filter == .recentlyChanged && self == .manual`, else `self`).
   - In `ReplacementSortOrder.sorted(order:)`: add deterministic tie-breakers (`.dateModified`: `updatedAt >`, then `createdAt >`, then `normalizedShortcut` case-insensitive ascending, then raw `shortcut <`; `.dateCreated`: `createdAt >`, then `updatedAt >`, then shortcut tie-breakers; `.alphabetical`: case-insensitive ascending, then raw `shortcut <`).
   - In `StudioModel`:
     - `filtered(_:search:)` uses `sortOrder.effective(for: filter)`.
     - `touch(_:)` clears `replacements[i].sourceTimestamps = nil` so an in-app edit never carries stale import source timestamps into Apply.
     - `pushToMacOS` cancels pending `timestampSaveTask` before calling `let stamped = await timestamps.reconcile(survivors)` and assigns `replacements = stamped; importedBaseline = stamped` so UI and persisted sidecar clocks stay identical.

## Bounded Test Scope & Explicit Non-Scope

- **In scope (commensurate with change):**
  - `scripts/target_save_check.py`: add tests for `native_to_json.py` extracting CloudKit `RecordCtime`/`RecordMtime` from an `NSKeyedArchiver` binary plist in `ZREMOTERECORDINFO`, ignoring a newer flattened `ZTIMESTAMP` when `ZREMOTERECORDINFO` is present, falling back to `ZTIMESTAMP` when `ZREMOTERECORDINFO` is NULL, handling corrupt `ZREMOTERECORDINFO` gracefully, merging timestamps for identical-phrase duplicates while keeping first-row content for divergent duplicates (plus verifying read → unchanged Apply stays a true no-op on divergent duplicates!).
  - `macOS/Tests/TextReplacementCoreTests/CanonicalReplacementCodecTests.swift`: decode ISO-8601 timestamps (with and without fractional seconds), verify `sourceTimestamps` populated vs `nil` when absent, verify `encode` omits them cleanly.
  - `macOS/Tests/TextReplacementCoreTests/ReplacementTimestampStoreTests.swift`: keep all 8 existing legacy tests green; add exact-date sequential tests for:
    1. First-run with DB timestamps surfacing `<7d` remote edits and keeping `>7d` quiet.
    2. Upgrading legacy `.distantPast` sidecar (`lastSourceUpdatedAt == nil`) — unchanged rows upgrade to exact `dbUpdated`/`dbCreated`; changed row with stale `dbUpdated` (System Settings edit before sync) stamps `now` and surfaces as Recently Changed.
    3. Local edit at day 20 (`record` + Apply `reconcile` with `sourceTimestamps = nil`, preserving `lastSourceUpdatedAt = day 1`), followed by remote content change at day 10 arriving on day 30 → stamps **day 10** (NOT day 30, NOT falsely Recently Changed!).
    4. Local edit at day 20 followed by relaunch before CloudKit sync (`fingerprint` matches, stale `dbUpdated = day 1`) → preserves **day 20**; later CloudKit sync (`dbUpdated = day 21`) advances to **day 21**.
    5. Apply-before-debounce (content changed without prior `record()`) returns exact Apply `now` timestamp and updates fingerprint so subsequent relaunch stays quiet.
    6. Unsynced NULL-blob row (`dbCreated == nil, dbUpdated != nil`) edited twice preserves initial `createdAt` and advances `updatedAt`.
  - `macOS/Tests/TextReplacementCoreTests/ReplacementSortOrderTests.swift`: test `ReplacementSortOrder.effective(for:)` across `.recentlyChanged` + `.manual` vs explicit overrides vs other filters, plus deterministic tie-breaking for `.dateModified`, `.dateCreated`, and `.alphabetical`.
- **Explicit non-scope:** No UI automation harnesses, no synthetic fuzzers, no new test runners, no mutations against the live `~/Library/KeyboardServices/TextReplacements.db`.

## Phase 1 — Ordered Implementation & Inline Verification

1. Update `scripts/native_to_json.py` to decode `ZREMOTERECORDINFO` (`RecordCtime`/`RecordMtime`) with `ZTIMESTAMP` fallback and identical-phrase duplicate timestamp merging.
   - *Red control:* On unchanged `native_to_json.py`, the new CloudKit timestamp test in `target_save_check.py` fails (no `created_at`/`updated_at` emitted).
   - *Verify:* `python3 scripts/target_save_check.py`.
2. Update `Replacement.swift` and `CanonicalReplacementCodec.swift` to carry and decode optional `created_at`/`updated_at` into `sourceTimestamps`.
   - *Verify:* `cd macOS && swift test --filter CanonicalReplacementCodecTests`.
3. Update `ReplacementTimestampStore.swift` with `lastSourceUpdatedAt` watermark and exact reconciliation rules.
   - *Verify:* `cd macOS && swift test --filter ReplacementTimestampStoreTests`.
4. Update `ReplacementSortOrder.swift` (`effective(for:)` + tie-breakers) and `StudioModel.swift` (`effective(for:)`, `touch` clears `sourceTimestamps`, Apply cancels debounce and adopts reconciled rows).
   - *Verify:* `cd macOS && swift test` (full Swift suite, including `AppleDatabaseBridgeE2ETests`) + `python3 scripts/target_save_check.py` + `python3 scripts/replacements_common.py` + `python3 scripts/roundtrip_check.py` on an exported temp JSON.
5. Smoke test on a disposable copy of the live DB (main path: export + verify CloudKit timestamps & identical-phrase duplicate `~checklist` date; adjacent path: unchanged no-op Apply + local edit + re-import before CloudKit sync + corrupt/NULL `ZREMOTERECORDINFO` DB), record receipt under `TESTS-RESULTS/2026-12-10+GH-3/`.
6. Update `CHANGELOG.md` and PDDA docs; run `bash utils/pdda/pdda.sh run`.

## Acceptance Checks (Falsifiable)

1. **Red control & CloudKit extraction:** Unchanged `native_to_json.py` fails the new `target_save_check.py` assertion (emits no `created_at`/`updated_at`); fixed exporter emits exact ISO-8601 `created_at`/`updated_at` matching `RecordCtime`/`RecordMtime`.
2. **Bulk `ZTIMESTAMP` immunity:** On a DB where all rows have `ZTIMESTAMP = now` but `RecordMtime = 60 days ago`, `native_to_json.py` emits `60 days ago` and `isRecentlyChanged()` is `false`.
3. **Watermark separation:** Sequential exact-date test proves (a) local edit day 20 + remote edit day 10 arriving day 30 stamps day 10 (not recently changed), and (b) legacy `.distantPast` sidecar + System Settings edit with stale `RecordMtime` stamps `now` (detected as recently changed) while unchanged legacy rows upgrade to real DB timestamps.
4. **Local unsynced edit preservation & Apply-before-debounce:** Editing locally and applying (even without a preceding `record`) preserves the local `updatedAt` across relaunch before CloudKit updates `RecordMtime`, and adopts `reconcile`'s returned timestamps in `StudioModel`.
5. **Recently Changed default ordering (in `TextReplacementCore`):** `ReplacementSortOrder.manual.effective(for: .recentlyChanged) == .dateModified`, explicit sorts stay respected, and equal timestamps tie-break deterministically by secondary date then shortcut.
6. **Duplicate shortcut safety:** Identical-phrase duplicates merge to the newest synced timestamp while divergent-phrase duplicates keep first-row content so `json_to_apple_sqlite.py` no-op Apply preserves all `ZTIMESTAMP`s.

## Lessons Learned

*(To be populated after implementation and QA.)*
