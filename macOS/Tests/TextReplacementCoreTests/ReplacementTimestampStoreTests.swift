import Foundation
import Testing
@testable import TextReplacementCore

/// The timestamp sidecar bridges Apple's synced CloudKit timestamps (`ZREMOTERECORDINFO`)
/// and local edits awaiting upload, as well as legacy imports without timestamps.
struct ReplacementTimestampStoreTests {
    /// A fresh store over a throwaway file, plus the file url so a test can simulate a
    /// relaunch by building a second store over the same path.
    private func makeStore() -> (ReplacementTimestampStore, URL) {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("fkr-timestamps-\(UUID().uuidString)")
            .appendingPathComponent("timestamps.json")
        return (ReplacementTimestampStore(fileURL: url), url)
    }

    /// Simulates a legacy importer (no source timestamps): same content in, fresh ids and `Date()`.
    private func reimport(_ replacements: [Replacement]) -> [Replacement] {
        replacements.map {
            Replacement(
                shortcut: $0.shortcut,
                phrase: $0.phrase,
                enabled: $0.enabled,
                groupName: $0.groupName,
                notes: $0.notes
            )
        }
    }

    /// Deterministic day helper relative to a fixed UTC base date.
    private func day(_ offset: Int) -> Date {
        Date(timeIntervalSince1970: 1_767_225_600 + Double(offset) * 86_400) // 2026-01-01T00:00:00Z + offset days
    }

    // MARK: - Legacy behavior (no source timestamps)

    @Test func firstRunSeedsExistingLibraryAsHistoryNotAsChangedToday() async {
        let (store, _) = makeStore()
        let stamped = await store.reconcile([
            Replacement(shortcut: "omw", phrase: "On my way!"),
            Replacement(shortcut: "/sig", phrase: "Sam Rivera"),
        ])

        // An inherited macOS library without source timestamps is pre-existing history.
        #expect(stamped.allSatisfy { !$0.isRecentlyChanged() })
    }

    @Test func editSurvivesRelaunchAndReimport() async {
        let (store, url) = makeStore()
        let seeded = await store.reconcile([
            Replacement(shortcut: "omw", phrase: "On my way!"),
            Replacement(shortcut: "/sig", phrase: "Sam Rivera"),
        ])

        // Edit one row in-app and let the debounced save land.
        var edited = seeded
        edited[0].phrase = "On my way now!"
        edited[0].updatedAt = Date()
        await store.record(edited)

        // Relaunch: a new store over the same file, re-importing the applied content.
        let reopened = ReplacementTimestampStore(fileURL: url)
        let afterRelaunch = await reopened.reconcile(reimport(edited))

        let omw = try! #require(afterRelaunch.first { $0.shortcut == "omw" })
        let sig = try! #require(afterRelaunch.first { $0.shortcut == "/sig" })
        #expect(omw.isRecentlyChanged())        // the edit is remembered across launches
        #expect(!sig.isRecentlyChanged())       // the untouched row stays quiet
    }

    @Test func untouchedRowsStayQuietAcrossRepeatedImports() async {
        let (store, url) = makeStore()
        let library = [Replacement(shortcut: "omw", phrase: "On my way!")]
        _ = await store.reconcile(library)

        // Re-importing the same content must not look like a change, even though the
        // importer hands us fresh ids and fresh `Date()` stamps every time.
        let reopened = ReplacementTimestampStore(fileURL: url)
        let again = await reopened.reconcile(reimport(library))
        #expect(again.allSatisfy { !$0.isRecentlyChanged() })
    }

    @Test func contentChangedOutsideTheAppCountsAsRecentlyChanged() async {
        let (store, url) = makeStore()
        _ = await store.reconcile([Replacement(shortcut: "omw", phrase: "On my way!")])

        // Someone edited the phrase in System Settings between launches.
        let reopened = ReplacementTimestampStore(fileURL: url)
        let afterRelaunch = await reopened.reconcile([
            Replacement(shortcut: "omw", phrase: "Heading over now"),
        ])
        #expect(afterRelaunch[0].isRecentlyChanged())
    }

    @Test func newShortcutAfterFirstRunReadsAsAddedNow() async {
        let (store, url) = makeStore()
        _ = await store.reconcile([Replacement(shortcut: "omw", phrase: "On my way!")])

        let reopened = ReplacementTimestampStore(fileURL: url)
        let afterRelaunch = await reopened.reconcile([
            Replacement(shortcut: "omw", phrase: "On my way!"),
            Replacement(shortcut: "/new", phrase: "Freshly added"),
        ])
        let added = try! #require(afterRelaunch.first { $0.shortcut == "/new" })
        #expect(added.isRecentlyChanged())
    }

    @Test func emptyImportDoesNotEraseHistory() async {
        let (store, url) = makeStore()
        let seeded = await store.reconcile([Replacement(shortcut: "omw", phrase: "On my way!")])
        var edited = seeded
        edited[0].updatedAt = Date()
        await store.record(edited)

        // A failed import surfaces as zero rows — it must not be read as "user deleted everything".
        _ = await store.reconcile([])

        let reopened = ReplacementTimestampStore(fileURL: url)
        let afterRelaunch = await reopened.reconcile(reimport(edited))
        #expect(afterRelaunch[0].isRecentlyChanged())
    }

    @Test func recencyWindowExcludesOlderEdits() async {
        let (store, url) = makeStore()
        let seeded = await store.reconcile([Replacement(shortcut: "omw", phrase: "On my way!")])

        var stale = seeded
        stale[0].updatedAt = Date().addingTimeInterval(-Replacement.recencyWindow - 60)
        await store.record(stale)

        let reopened = ReplacementTimestampStore(fileURL: url)
        let afterRelaunch = await reopened.reconcile(reimport(stale))
        #expect(!afterRelaunch[0].isRecentlyChanged())
    }

    @Test func blankRowsAreNotPersisted() async {
        let (store, url) = makeStore()
        _ = await store.reconcile([Replacement(shortcut: "omw", phrase: "On my way!")])
        // A just-added, still-blank row has no shortcut to key on.
        await store.record([Replacement(shortcut: "  ", phrase: "")])

        let data = try! Data(contentsOf: url)
        #expect(!String(decoding: data, as: UTF8.self).contains("\"shortcut\" : \"\""))
    }

    // MARK: - Synced CloudKit & provenance-separated watermark reconciliation (GH-3)

    @Test func firstRunWithCloudKitTimestampsSurfacesRecentRemoteEditsAndKeepsOldQuiet() async {
        let (store, _) = makeStore()
        let now = day(100)
        let stamped = await store.reconcile([
            Replacement(
                shortcut: "recent",
                phrase: "Edited on iPhone 2 days ago",
                sourceTimestamps: .init(createdAt: day(10), updatedAt: day(98), source: .cloudKit)
            ),
            Replacement(
                shortcut: "old",
                phrase: "Edited 60 days ago",
                sourceTimestamps: .init(createdAt: day(5), updatedAt: day(40), source: .cloudKit)
            ),
        ], now: now)

        let recent = try! #require(stamped.first { $0.shortcut == "recent" })
        let old = try! #require(stamped.first { $0.shortcut == "old" })
        #expect(recent.createdAt == day(10))
        #expect(recent.updatedAt == day(98))
        #expect(recent.isRecentlyChanged(now: now))
        #expect(old.createdAt == day(5))
        #expect(old.updatedAt == day(40))
        #expect(!old.isRecentlyChanged(now: now))
        #expect(stamped.allSatisfy { $0.sourceTimestamps == nil })
    }

    @Test func upgradesLegacyDistantPastSidecarAndCatchesUnsyncedSystemSettingsEdit() async {
        let (legacyStore, url) = makeStore()
        // Seed legacy sidecar (no sourceTimestamps -> .distantPast, watermarks nil).
        _ = await legacyStore.reconcile([
            Replacement(shortcut: "unchanged", phrase: "Same phrase"),
            Replacement(shortcut: "edited", phrase: "Before System Settings edit"),
        ], now: day(50))

        // Next launch imports real CloudKit dates. "edited" was changed locally in System Settings
        // before CloudKit updated RecordMtime (still day 1).
        let upgraded = ReplacementTimestampStore(fileURL: url)
        let stamped = await upgraded.reconcile([
            Replacement(
                shortcut: "unchanged",
                phrase: "Same phrase",
                sourceTimestamps: .init(createdAt: day(1), updatedAt: day(45), source: .cloudKit)
            ),
            Replacement(
                shortcut: "edited",
                phrase: "After System Settings edit",
                sourceTimestamps: .init(createdAt: day(1), updatedAt: day(1), source: .cloudKit)
            ),
        ], now: day(100))

        let unchanged = try! #require(stamped.first { $0.shortcut == "unchanged" })
        let edited = try! #require(stamped.first { $0.shortcut == "edited" })
        #expect(unchanged.createdAt == day(1))
        #expect(unchanged.updatedAt == day(45))
        #expect(!unchanged.isRecentlyChanged(now: day(100)))

        // Conservatively stamped `now` (day 100) because legacy sidecar had no prior CloudKit watermark.
        #expect(edited.createdAt == day(1))
        #expect(edited.updatedAt == day(100))
        #expect(edited.isRecentlyChanged(now: day(100)))
    }

    @Test func localEditDoesNotMaskOlderRemoteEditArrivingLater() async {
        let (store, url) = makeStore()
        // Day 1: initial CloudKit import establishes lastCloudKitUpdatedAt = day 1.
        let initial = await store.reconcile([
            Replacement(
                shortcut: "omw",
                phrase: "v1",
                sourceTimestamps: .init(createdAt: day(1), updatedAt: day(1), source: .cloudKit)
            ),
        ], now: day(1))

        // Day 20: local Studio edit + Apply (no sourceTimestamps; preserves lastCloudKitUpdatedAt = day 1).
        var localEdit = initial
        localEdit[0].phrase = "v2-local"
        localEdit[0].updatedAt = day(20)
        await store.record(localEdit)
        let applied = await store.reconcile(localEdit, now: day(20))
        #expect(applied[0].updatedAt == day(20))

        // Day 30: remote CloudKit edit from day 10 arrives (day 10 > prior CloudKit watermark day 1).
        let reopened = ReplacementTimestampStore(fileURL: url)
        let remoteArrived = await reopened.reconcile([
            Replacement(
                shortcut: "omw",
                phrase: "v3-remote",
                sourceTimestamps: .init(createdAt: day(1), updatedAt: day(10), source: .cloudKit)
            ),
        ], now: day(30))

        // Must adopt day 10 (NOT day 30) and therefore NOT falsely appear Recently Changed on day 30.
        #expect(remoteArrived[0].updatedAt == day(10))
        #expect(!remoteArrived[0].isRecentlyChanged(now: day(30)))
    }

    @Test func nullBlobFallbackZTimestampDoesNotPoisonLaterCloudKitWatermark() async {
        let (store, url) = makeStore()
        // Step 1 (day 20): observe NULL-blob row with local fallback ZTIMESTAMP = day 20.
        let step1 = await store.reconcile([
            Replacement(
                shortcut: "sync",
                phrase: "initial",
                sourceTimestamps: .init(createdAt: nil, updatedAt: day(20), source: .local)
            ),
        ], now: day(20))
        #expect(step1[0].updatedAt == day(20))

        // Step 2 (day 21): same content arrives with CloudKit RecordMtime = day 1.
        // Unchanged branch preserves day-20 local edit time AND establishes lastCloudKitUpdatedAt = day 1.
        let store2 = ReplacementTimestampStore(fileURL: url)
        let step2 = await store2.reconcile([
            Replacement(
                shortcut: "sync",
                phrase: "initial",
                sourceTimestamps: .init(createdAt: day(1), updatedAt: day(1), source: .cloudKit)
            ),
        ], now: day(21))
        #expect(step2[0].createdAt == day(1))
        #expect(step2[0].updatedAt == day(20))

        // Step 3 (day 30): different content remotely modified on day 10 arrives via CloudKit.
        // CloudKit watermark is day 1 (not poisoned by day 20), so day 10 > day 1 succeeds!
        let store3 = ReplacementTimestampStore(fileURL: url)
        let step3 = await store3.reconcile([
            Replacement(
                shortcut: "sync",
                phrase: "remote-v2",
                sourceTimestamps: .init(createdAt: day(1), updatedAt: day(10), source: .cloudKit)
            ),
        ], now: day(30))
        #expect(step3[0].updatedAt == day(10))
        #expect(!step3[0].isRecentlyChanged(now: day(30)))
    }

    @Test func localUnsyncedEditSurvivesRelaunchAndBulkCloudKitReuploadDoesNotFlattenUnchangedRows() async {
        let (store, url) = makeStore()
        let initial = await store.reconcile([
            Replacement(
                shortcut: "omw",
                phrase: "v1",
                sourceTimestamps: .init(createdAt: day(1), updatedAt: day(1), source: .cloudKit)
            ),
            Replacement(
                shortcut: "old",
                phrase: "untouched",
                sourceTimestamps: .init(createdAt: day(1), updatedAt: day(5), source: .cloudKit)
            ),
        ], now: day(10))

        var edited = initial
        edited[0].phrase = "v2"
        edited[0].updatedAt = day(20)
        await store.record(edited)
        _ = await store.reconcile(edited, now: day(20))

        // Relaunch before CloudKit updates RecordMtime (still day 1, fingerprint matches "v2").
        let beforeSync = await ReplacementTimestampStore(fileURL: url).reconcile([
            Replacement(
                shortcut: "omw",
                phrase: "v2",
                sourceTimestamps: .init(createdAt: day(1), updatedAt: day(1), source: .cloudKit)
            ),
            Replacement(
                shortcut: "old",
                phrase: "untouched",
                sourceTimestamps: .init(createdAt: day(1), updatedAt: day(5), source: .cloudKit)
            ),
        ], now: day(20))
        #expect(beforeSync[0].updatedAt == day(20))
        #expect(beforeSync[1].updatedAt == day(5))

        // Bulk CloudKit re-upload flushes both unchanged rows with RecordMtime = day 30.
        // Because both rows already have CloudKit watermarks and unchanged content, neither
        // loses its real edit date or falsely floods Recently Changed.
        let afterBulkFlush = await ReplacementTimestampStore(fileURL: url).reconcile([
            Replacement(
                shortcut: "omw",
                phrase: "v2",
                sourceTimestamps: .init(createdAt: day(1), updatedAt: day(30), source: .cloudKit)
            ),
            Replacement(
                shortcut: "old",
                phrase: "untouched",
                sourceTimestamps: .init(createdAt: day(1), updatedAt: day(30), source: .cloudKit)
            ),
        ], now: day(30))
        #expect(afterBulkFlush[0].updatedAt == day(20))
        #expect(afterBulkFlush[1].updatedAt == day(5))
        #expect(!afterBulkFlush[1].isRecentlyChanged(now: day(30)))
    }

    @Test func changedContentWithUnadvancedWatermarkStampsNowForBothCloudKitAndLocal() async {
        let (store, url) = makeStore()
        // Seed non-legacy rows with existing CloudKit and local watermarks at day 10.
        _ = await store.reconcile([
            Replacement(
                shortcut: "ck-row",
                phrase: "v1",
                sourceTimestamps: .init(createdAt: day(1), updatedAt: day(10), source: .cloudKit)
            ),
            Replacement(
                shortcut: "local-row",
                phrase: "v1",
                sourceTimestamps: .init(createdAt: nil, updatedAt: day(10), source: .local)
            ),
        ], now: day(10))

        // On day 50, both phrases changed locally (e.g. System Settings) while neither watermark
        // advanced past day 10 (equal watermark must NOT satisfy `dbUpdated > priorWatermark`).
        let afterEdit = await ReplacementTimestampStore(fileURL: url).reconcile([
            Replacement(
                shortcut: "ck-row",
                phrase: "v2-system-settings",
                sourceTimestamps: .init(createdAt: day(1), updatedAt: day(10), source: .cloudKit)
            ),
            Replacement(
                shortcut: "local-row",
                phrase: "v2-local",
                sourceTimestamps: .init(createdAt: nil, updatedAt: day(10), source: .local)
            ),
        ], now: day(50))

        #expect(afterEdit[0].updatedAt == day(50))
        #expect(afterEdit[0].isRecentlyChanged(now: day(50)))
        #expect(afterEdit[1].updatedAt == day(50))
        #expect(afterEdit[1].isRecentlyChanged(now: day(50)))
    }

    @Test func applyBeforeDebounceReturnsApplyTimestampAndPreservesWatermark() async {
        let (store, url) = makeStore()
        let initial = await store.reconcile([
            Replacement(
                shortcut: "omw",
                phrase: "v1",
                sourceTimestamps: .init(createdAt: day(1), updatedAt: day(1), source: .cloudKit)
            ),
        ], now: day(1))

        // Simulate clicking Apply before the 1s debounce calls record(): content changed,
        // sourceTimestamps cleared (nil), reconcile called directly at day 20.
        var edited = initial
        edited[0].phrase = "v2-fast-apply"
        let applied = await store.reconcile(edited, now: day(20))
        #expect(applied[0].updatedAt == day(20))
        #expect(applied[0].createdAt == day(1))

        // Relaunch before CloudKit syncs: fingerprint matches "v2-fast-apply", day 20 preserved.
        let relaunched = await ReplacementTimestampStore(fileURL: url).reconcile([
            Replacement(
                shortcut: "omw",
                phrase: "v2-fast-apply",
                sourceTimestamps: .init(createdAt: day(1), updatedAt: day(1), source: .cloudKit)
            ),
        ], now: day(21))
        #expect(relaunched[0].updatedAt == day(20))

        // Subsequent remote CloudKit edit at day 10 arriving on day 30 still sees preserved
        // CloudKit watermark (day 1) -> stamps day 10!
        let remote = await ReplacementTimestampStore(fileURL: url).reconcile([
            Replacement(
                shortcut: "omw",
                phrase: "v3-remote",
                sourceTimestamps: .init(createdAt: day(1), updatedAt: day(10), source: .cloudKit)
            ),
        ], now: day(30))
        #expect(remote[0].updatedAt == day(10))
    }

    @Test func unsyncedNullBlobEditedTwicePreservesInitialCreatedAtAndAdvancesUpdatedAt() async {
        let (store, url) = makeStore()
        let first = await store.reconcile([
            Replacement(
                shortcut: "unsynced-row",
                phrase: "v1",
                sourceTimestamps: .init(createdAt: nil, updatedAt: day(10), source: .local)
            ),
        ], now: day(10))
        #expect(first[0].createdAt == day(10))
        #expect(first[0].updatedAt == day(10))

        let second = await ReplacementTimestampStore(fileURL: url).reconcile([
            Replacement(
                shortcut: "unsynced-row",
                phrase: "v2",
                sourceTimestamps: .init(createdAt: nil, updatedAt: day(15), source: .local)
            ),
        ], now: day(25))
        #expect(second[0].createdAt == day(10))
        #expect(second[0].updatedAt == day(15))
    }
}
