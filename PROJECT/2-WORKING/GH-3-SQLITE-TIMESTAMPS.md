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
  - Modifying json_to_apple_sqlite.py write semantics or ZREMOTERECORDINFO blobs
  - Persisting the user's chosen sortOrder across app restarts
---

# GH-3 — Read synced CloudKit timestamps from macOS TextReplacements.db for Recently Changed and date sorts

## Status

| What was just completed | What's next |
|---|---|
| Filed GH-3, provisioned isolated task clone off `origin/main` (`4a7a79e`), completed live DB + codebase recon and Triangulate analysis, and drafted this surgical implementation plan. | Run Step 6 Codex plan QA via `relay-xyz`, resolve any findings, then execute Phase 1, verify with Swift + Python tests and smoke runs, run final Codex QA, open PR, run Fable 5.2 3rd QA pass, merge, and recompile. |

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
  - 3 active shortcuts have CloudKit sync-conflict duplicates (`~checklist`, `~next`, `~workhorse`); in all 3 cases the newer iPhone row has the higher `Z_PK`, which `native_to_json.py`'s current `ORDER BY ZSHORTCUT COLLATE NOCASE` drops in favor of the older row.
- **Live sidecar probe (`~/Library/Application Support/TextReplacementStudio/timestamps.json`):**
  - 245 entries; 244 have `createdAt = updatedAt = -63114076800` (`Date.distantPast`), 1 (`~add`) has a local edit timestamp (`2026-12-09 21:01:40 PST`, while its `ZREMOTERECORDINFO.RecordMtime` is still `2026-10-15` awaiting CloudKit upload).
- **Code seams traced:**
  - `scripts/native_to_json.py:38-69` — exports `ZSHORTCUT, ZPHRASE` only, dedupes first-seen in `ORDER BY ZSHORTCUT COLLATE NOCASE`.
  - `macOS/Sources/TextReplacementCore/Models/Replacement.swift:4-43,103-114` — `createdAt`/`updatedAt` default to `Date()`; `isRecentlyChanged` checks `updatedAt > now - 7d`.
  - `macOS/Sources/TextReplacementCore/Codecs/CanonicalReplacementCodec.swift:35-56` — decodes `keyboard-replacements.v1` without timestamp fields.
  - `macOS/Sources/TextReplacementCore/Storage/ReplacementTimestampStore.swift:56-127` — `reconcile(_:)` ignores imported `createdAt`/`updatedAt` and seeds first-run rows as `.distantPast`.
  - `macOS/Sources/TextReplacementCore/Models/ReplacementSortOrder.swift:20-35` — `.dateModified` and `.dateCreated` sort descending with no deterministic tie-breaker.
  - `macOS/Apps/TextReplacementStudio/StudioModel.swift:41-59,91-103,179-183,297-318` — `filtered(_:search:)` leaves `.recentlyChanged` in `.manual` (alphabetical) order; `touch(_:)` bumps `updatedAt`; `pushToMacOS` calls `timestamps.reconcile(survivors)`.
  - Verified all other consumers of canonical JSON (`scripts/replacements_common.py`, `scripts/json_to_apple_sqlite.py`, `scripts/json_to_native.py`, `scripts/json_to_md.py`, `scripts/roundtrip_check.py`, `scripts/lint_replacements.py`, `web/serve.py`) tolerate optional `created_at`/`updated_at` item fields unchanged.

## Triangulate Card

- **Authority question:** Shifting primary timestamp authority from the per-Mac `timestamps.json` sidecar to Apple's synced `TextReplacements.db` (`ZREMOTERECORDINFO` CloudKit `RecordCtime`/`RecordMtime`, falling back to `ZTIMESTAMP` only when `ZREMOTERECORDINFO` is absent/unparseable), reconciled with `timestamps.json` for local edits awaiting CloudKit sync.
- **SUBJECT:** Read synced CloudKit timestamps from `TextReplacements.db` and reconcile with `ReplacementTimestampStore`, plus fix Recently Changed default sort & tie-breaking.
- **CELL:** `irreversible` (canonical JSON gains optional `created_at`/`updated_at`; existing `.distantPast` sidecars upgrade on next import) × `crossing` (Python exporter → Swift codec → timestamp store → sort order → StudioModel) → **floor: full**.
- **GROUND:** All 6 code seams and all 7 canonical JSON consumers read and verified (`file:line` above).
- **FALSIFY:**
  1. Belief *"take `max(RecordMtime, ZTIMESTAMP)`"* — **DISPROVED** by live DB: 247/248 rows have flattened `ZTIMESTAMP` (`20:26:44`) from an earlier bulk write, so `max` would falsely flag the whole library as changed today. Fix: prefer `ZREMOTERECORDINFO`; use `ZTIMESTAMP` **only** when `ZREMOTERECORDINFO` is absent/unparseable; rely on `ReplacementTimestampStore` for unsynced local edits.
  2. Belief *"current dedup order keeps the right duplicate row"* — **DISPROVED** by live DB: all 3 duplicates (`~checklist`, `~next`, `~workhorse`) have newer iPhone rows at higher `Z_PK` that were being dropped. Fix: prefer the row with the newest resolved `updated_at` (tie-break `ZTIMESTAMP` desc, `Z_PK` desc).
- **SMALLEST:** Extend existing `native_to_json.py`, `CanonicalReplacementCodec`, `ReplacementTimestampStore`, `ReplacementSortOrder`, and `StudioModel` — zero new services, daemons, or UI chrome. Skipped: showing `ModifiedByDevice` in UI (add if operator later asks for provenance display).
- **UNKNOWNS:** Whether future macOS versions change `NSKeyedArchiver` top-level keys (`RecordCtime`/`RecordMtime`). Mitigated by defensive dict/UID parsing that gracefully falls back to `ZTIMESTAMP` and never fails export.

## Preflight Bet Check

- **Outcome sought:** Opening Text Replacement Studio on any Mac immediately shows accurate cross-device **Recently Changed** (newest first), **Date Modified**, and **Date Created** ordering — while still capturing local Studio and System Settings edits before CloudKit syncs.
- **Smallest viable bet:** Optional `created_at`/`updated_at` in `native_to_json.py` (stdlib `plistlib`) → optional `ReplacementSourceTimestamps` parsed in `CanonicalReplacementCodec` → upgraded reconciliation rules in `ReplacementTimestampStore` → deterministic date-sort tie-breakers + `.recentlyChanged` newest-first default in `StudioModel`. Explicitly **not** building UI badges, new storage tables, or writer changes.
- **Alternatives rejected:**
  - *Reading SQLite directly in Swift (GRDB):* Duplicates `native_to_json.py`'s hardened read-only/tombstone/dedup seam and breaks the documented `PythonBridge` architecture (`AppleDatabaseImporter.swift:3-4`).
  - *Using `ZTIMESTAMP` alone:* Per-device and vulnerable to bulk rewrites (falsified on live DB).
- **Rollback / containment:** Purely additive optional JSON keys (`created_at`/`updated_at`) and optional Swift property (`sourceTimestamps: ReplacementSourceTimestamps? = nil`). Reverting the commit restores prior behavior with zero DB or schema migration impact (`timestamps.json` remains valid `keyboard-replacement-timestamps.v1`).

## Smallest Affected Surface (Canonical Writers Extended)

1. `scripts/native_to_json.py` (canonical DB reader):
   - Dynamically inspect `PRAGMA table_info(ZTEXTREPLACEMENTENTRY)` for `Z_PK`, `ZTIMESTAMP`, `ZREMOTERECORDINFO` (so minimal schemas continue working).
   - Parse `ZREMOTERECORDINFO` via stdlib `plistlib.loads`: extract `RecordCtime` and `RecordMtime` (`$top` UID → `$objects[uid]["NS.time"]`, Core Data epoch `2001-01-01T00:00:00Z`, finite float check).
   - Timestamp resolution per row:
     - If `ZREMOTERECORDINFO` yields valid `RecordCtime` and/or `RecordMtime`: `created_at = RecordCtime` (if present), `updated_at = RecordMtime` (if present; else `RecordCtime`).
     - Else if `ZTIMESTAMP` is present and finite: `created_at = None`, `updated_at = ZTIMESTAMP` (does not fabricate creation date when only local modification stamp exists; Swift uses `updated_at` as initial creation fallback for unseen rows while preserving any earlier sidecar `createdAt`).
     - Else: `created_at = None`, `updated_at = None`.
   - Format timestamps as ISO-8601 UTC with millisecond precision (e.g. `2026-12-09T18:35:24.975Z`, trimming `.000` to `Z` or keeping standard `isoformat(timespec="milliseconds")`).
   - Duplicate active shortcuts: group/select the row with the highest `(updated_epoch or -inf, ztimestamp or -inf, pk)` and warn to stderr on dropped duplicates, then sort final emitted items by `shortcut.lower()` (matching prior alphabetical order).
   - Emit `"created_at"` and `"updated_at"` keys (ISO-8601 string or `None`) on each exported item.
2. `macOS/Sources/TextReplacementCore/Models/Replacement.swift`:
   - Add `public struct ReplacementSourceTimestamps: Codable, Hashable, Sendable { public var createdAt: Date?; public var updatedAt: Date? }`.
   - Add optional `public var sourceTimestamps: ReplacementSourceTimestamps?` (default `nil`, excluded from `contentFingerprint`, never encoded to canonical JSON so writer payloads are unchanged).
3. `macOS/Sources/TextReplacementCore/Codecs/CanonicalReplacementCodec.swift`:
   - Add optional `created_at: String?`, `updated_at: String?` on `Item` for decoding (and leave `encode` omitting them so `json_to_apple_sqlite.py` payloads remain minimal and untouched).
   - Parse ISO-8601 with fractional seconds (`withInternetDateTime` + `withFractionalSeconds`) with fallback to standard `withInternetDateTime`.
   - When at least one parsed date exists, populate `sourceTimestamps` and set `createdAt = parsedCreated ?? parsedUpdated ?? now`, `updatedAt = parsedUpdated ?? parsedCreated ?? now`. When neither exists, leave `sourceTimestamps = nil` (exact existing behavior).
4. `macOS/Sources/TextReplacementCore/Storage/ReplacementTimestampStore.swift`:
   - Reconcile `sourceTimestamps` with persisted `Entry`:
     - **Known shortcut (`entry` exists):**
       - `createdAt`: if `dbCreated` exists → `entry.createdAt == .distantPast ? dbCreated : min(entry.createdAt, dbCreated)`; else if `entry.createdAt == .distantPast`, upgrade to `dbUpdated ?? entry.createdAt`; else keep `entry.createdAt`.
       - `updatedAt` when `entry.fingerprint == fingerprint`: if `dbUpdated` exists → `max(entry.updatedAt, dbUpdated)` (upgrades `.distantPast`, preserves unsynced local Studio edits, advances when CloudKit syncs); else keep `entry.updatedAt`.
       - `updatedAt` when `entry.fingerprint != fingerprint`: if `dbUpdated` exists and `dbUpdated > entry.updatedAt` → use `dbUpdated` (accurate remote edit time, even if > 7 days ago); else use `now` (catches local System Settings edits or immediate Apply before CloudKit updates `RecordMtime`).
     - **Unknown shortcut (`entry` absent):**
       - If `dbCreated != nil || dbUpdated != nil`: `createdAt = dbCreated ?? dbUpdated!`, `updatedAt = dbUpdated ?? dbCreated!`.
       - Else (no DB timestamps): keep exact legacy behavior (`firstRun ? .distantPast : now`).
   - Also allow `reconcile` on `pushToMacOS(survivors)` to work cleanly: in `StudioModel.touch(_:)`, clear `replacements[i].sourceTimestamps = nil` so an in-app edited row's stale import `sourceTimestamps` cannot mask the fresh edit on Apply, and flush/cancel pending debounce before reconciling on Apply.
5. `macOS/Sources/TextReplacementCore/Models/ReplacementSortOrder.swift` & `macOS/Apps/TextReplacementStudio/StudioModel.swift`:
   - In `ReplacementSortOrder.sorted(order:)`: add deterministic tie-breakers (`.dateModified`: `updatedAt >`, then `createdAt >`, then shortcut case-insensitive ascending; `.dateCreated`: `createdAt >`, then `updatedAt >`, then shortcut case-insensitive ascending; `.alphabetical`: case-insensitive ascending, then raw shortcut `<`).
   - In `StudioModel.filtered(_:search:)`: when `filter == .recentlyChanged && sortOrder == .manual`, sort by `.dateModified` so Recently Changed always defaults to newest-first while still honoring explicit user sort choices.

## Bounded Test Scope & Explicit Non-Scope

- **In scope (commensurate with change):**
  - `scripts/target_save_check.py`: add tests for `native_to_json.py` extracting CloudKit `RecordCtime`/`RecordMtime` from a real `NSKeyedArchiver` binary plist in `ZREMOTERECORDINFO`, ignoring a newer flattened `ZTIMESTAMP` when `ZREMOTERECORDINFO` is present, falling back to `ZTIMESTAMP` when `ZREMOTERECORDINFO` is NULL, handling corrupt `ZREMOTERECORDINFO` gracefully, and choosing the newest row on duplicate active shortcuts.
  - `macOS/Tests/TextReplacementCoreTests/CanonicalReplacementCodecTests.swift`: decode ISO-8601 timestamps (with and without fractional seconds), verify `sourceTimestamps` populated vs `nil` when absent, verify `encode` omits them cleanly.
  - `macOS/Tests/TextReplacementCoreTests/ReplacementTimestampStoreTests.swift`: keep all 8 existing legacy tests green; add tests for (a) first-run with DB timestamps surfacing recent remote edits and keeping old ones quiet, (b) upgrading legacy `.distantPast` sidecar entries to DB timestamps, (c) preserving newer local Studio edits over stale CloudKit `RecordMtime`, (d) remote fingerprint change with older (>7d) `dbUpdated` not falsely flagged as changed today, (e) local System Settings change with stale `dbUpdated <= entry.updatedAt` stamped `now`, and (f) unsynced row (`dbCreated == nil, dbUpdated != nil`) preserving earlier `createdAt` across subsequent edits.
  - `macOS/Tests/TextReplacementCoreTests/ReplacementSortOrderTests.swift` (or alongside existing sort/search tests): test deterministic tie-breaking for `.dateModified` and `.dateCreated` and `.recentlyChanged` effective sort order.
- **Explicit non-scope:** No UI automation harnesses, no synthetic fuzzers, no new test runners, no mutations against the live `~/Library/KeyboardServices/TextReplacements.db`.

## Phase 1 — Ordered Implementation & Inline Verification

1. Update `scripts/native_to_json.py` to decode `ZREMOTERECORDINFO` (`RecordCtime`/`RecordMtime`) with `ZTIMESTAMP` fallback and recency-aware deduplication.
   - *Verify:* `python3 scripts/target_save_check.py` (including red control: before the change, mock DB with CloudKit `ZREMOTERECORDINFO` emits no `created_at`/`updated_at` and keeps older duplicate).
2. Update `Replacement.swift` and `CanonicalReplacementCodec.swift` to carry and decode optional `created_at`/`updated_at` into `sourceTimestamps`.
   - *Verify:* `cd macOS && swift test --filter CanonicalReplacementCodecTests`.
3. Update `ReplacementTimestampStore.swift` reconciliation logic for DB timestamps + legacy `.distantPast` upgrade + local-edit preservation.
   - *Verify:* `cd macOS && swift test --filter ReplacementTimestampStoreTests`.
4. Update `ReplacementSortOrder.swift` (deterministic tie-breakers) and `StudioModel.swift` (`touch` clears `sourceTimestamps`, Apply cancels debounce, `.recentlyChanged` defaults to `.dateModified` when `sortOrder == .manual`).
   - *Verify:* `cd macOS && swift test` (full Swift suite, including `AppleDatabaseBridgeE2ETests`) + `python3 scripts/target_save_check.py` + `python3 scripts/replacements_common.py` + `python3 scripts/roundtrip_check.py` on an exported temp JSON.
5. Smoke test on disposable copy of live DB (main path: export + import + reconcile with empty sidecar & legacy `.distantPast` sidecar; adjacent path: local edit + re-import before CloudKit sync + DB with NULL/corrupt `ZREMOTERECORDINFO`), record receipt under `TESTS-RESULTS/2026-12-10+GH-3/`.
6. Update `CHANGELOG.md` and PDDA docs; run `bash utils/pdda/pdda.sh run` (deterministic checks).

## Acceptance Checks (Falsifiable)

1. **Unchanged code fails:** Running `native_to_json.py` on a DB containing `ZREMOTERECORDINFO` produces items with no `created_at`/`updated_at`; after fix, every synced row emits exact ISO-8601 `created_at`/`updated_at` matching `RecordCtime`/`RecordMtime`.
2. **Bulk `ZTIMESTAMP` immunity:** On a DB where all rows have `ZTIMESTAMP = now` but `RecordMtime = 60 days ago`, `native_to_json.py` emits `60 days ago` and `isRecentlyChanged()` is `false`.
3. **Legacy sidecar upgrade:** Reconciling DB-timestamped rows against a sidecar whose entries are `.distantPast` upgrades every entry to its real DB timestamps (`createdAt`/`updatedAt`).
4. **Local unsynced edit preservation:** Editing a row locally (in Studio or System Settings) while `RecordMtime` stays stale preserves the local `updatedAt` across relaunch/reimport.
5. **Recently Changed default ordering:** Filtering `.recentlyChanged` with `sortOrder == .manual` returns newest-modified rows first, with deterministic shortcut tie-breaking.
6. **Duplicate shortcut resolution:** When two active DB rows share a shortcut, `native_to_json.py` emits the one with the newer modification timestamp.

## Lessons Learned

*(To be populated after implementation and QA.)*
