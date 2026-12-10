import Foundation

/// Remembers per-replacement `createdAt` / `updatedAt` across launches and reconciles them
/// with synced CloudKit timestamps imported from Apple's `TextReplacements.db`.
///
/// Primary timestamp authority comes from Apple's synced CloudKit `CKRecord` metadata
/// (`ZREMOTERECORDINFO` `RecordCtime` / `RecordMtime`, falling back to local `ZTIMESTAMP`
/// only when `ZREMOTERECORDINFO` is absent or unparseable). This sidecar bridges the gap
/// for local edits awaiting CloudKit upload, legacy imports that carry no timestamps, and
/// unsynced edits made outside the app (e.g. System Settings).
///
/// Entries are keyed by normalized shortcut, not `Replacement.id`: the importer derives ids
/// with `uuid5(shortcut, phrase)`, so a row's id changes the moment its phrase is edited —
/// id is not a durable identity here. A stored content fingerprint separates "same row,
/// untouched" from "same shortcut, edited behind our back", while provenance-separated
/// watermarks (`lastCloudKitUpdatedAt`, `lastLocalUpdatedAt`) keep local edit clocks and
/// fallback `ZTIMESTAMP`s from poisoning remote CloudKit change detection.
public actor ReplacementTimestampStore {
    public static let schema = "keyboard-replacement-timestamps.v1"

    private struct Entry: Codable {
        var shortcut: String
        /// Content hash as of the last time we saw the on-disk truth (import or apply).
        var fingerprint: String
        var createdAt: Date
        var updatedAt: Date
        /// Highest CloudKit `RecordMtime`/`RecordCtime` observed for this shortcut.
        var lastCloudKitUpdatedAt: Date?
        /// Highest fallback local `ZTIMESTAMP` observed when `ZREMOTERECORDINFO` was absent.
        var lastLocalUpdatedAt: Date?
    }

    private struct Payload: Codable {
        var schema: String
        var entries: [Entry]
    }

    private let fileURL: URL
    private var cache: [String: Entry]?

    /// - Parameter fileURL: override the sidecar location (tests pass a temp path).
    public init(fileURL: URL? = nil) {
        self.fileURL = fileURL ?? Self.defaultFileURL()
    }

    private static func defaultFileURL() -> URL {
        let base = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base
            .appendingPathComponent("TextReplacementStudio", isDirectory: true)
            .appendingPathComponent("timestamps.json")
    }

    // MARK: - Reading the on-disk truth

    /// Reconcile freshly imported (or freshly applied) rows against the sidecar, and
    /// re-baseline stored fingerprints and provenance watermarks against this known-good truth.
    ///
    /// - When a row carries `sourceTimestamps` from Apple's DB:
    ///   - Unknown shortcuts adopt the DB's real creation/modification dates immediately (even on
    ///     first run, so recent cross-device edits surface right away while older ones stay quiet).
    ///   - Known unchanged rows upgrade legacy `.distantPast` entries or first-time observations
    ///     of a provenance (`priorWatermark == nil`) via `max(local, db)`; once a provenance
    ///     watermark is already recorded, an unchanged row keeps its `entry.updatedAt` (while
    ///     advancing its watermark) so bulk CloudKit re-uploads cannot flatten Date Modified or
    ///     falsely flood Recently Changed.
    ///   - Known changed rows adopt `dbUpdated` only when the matching provenance watermark itself
    ///     advanced (`dbUpdated > priorWatermark`); otherwise they conservatively stamp `now` so
    ///     unsynced local / System Settings edits are not hidden behind an unchanged CloudKit date.
    /// - When a row carries no `sourceTimestamps` (legacy JSON or local Apply), existing sidecar
    ///   behavior is preserved and stored provenance watermarks are retained untouched.
    /// Rebuilds the sidecar from scratch, which prunes shortcuts that no longer exist.
    @discardableResult
    public func reconcile(_ imported: [Replacement], now: Date = Date()) -> [Replacement] {
        // An empty read is far more likely a failed import than a truly empty library —
        // never let it erase the history we have.
        guard !imported.isEmpty else { return imported }

        let known = load()
        let firstRun = known.isEmpty

        var next: [String: Entry] = [:]
        var stamped: [Replacement] = []
        stamped.reserveCapacity(imported.count)

        for var replacement in imported {
            let key = Self.key(for: replacement.shortcut)
            let fingerprint = Self.fingerprint(replacement)
            let src = replacement.sourceTimestamps
            let dbCreated = src?.createdAt
            let dbUpdated = src?.updatedAt ?? src?.createdAt
            let sourceKind = src?.source

            let nextCloudKitWatermark: Date?
            let nextLocalWatermark: Date?

            if let entry = known[key] {
                if let dbCreated {
                    replacement.createdAt = entry.createdAt == .distantPast
                        ? dbCreated
                        : min(entry.createdAt, dbCreated)
                } else if entry.createdAt == .distantPast, let dbUpdated {
                    replacement.createdAt = dbUpdated
                } else {
                    replacement.createdAt = entry.createdAt
                }

                let priorWatermark: Date?
                switch sourceKind {
                case .cloudKit:
                    priorWatermark = entry.lastCloudKitUpdatedAt
                case .local:
                    priorWatermark = entry.lastLocalUpdatedAt
                case nil:
                    priorWatermark = nil
                }

                if entry.fingerprint == fingerprint {
                    if let dbUpdated, (entry.updatedAt == .distantPast || priorWatermark == nil) {
                        replacement.updatedAt = max(entry.updatedAt, dbUpdated)
                    } else {
                        replacement.updatedAt = entry.updatedAt
                    }
                } else {
                    if let dbUpdated, let priorWatermark, dbUpdated > priorWatermark {
                        replacement.updatedAt = dbUpdated
                    } else {
                        replacement.updatedAt = now
                    }
                }

                var ckWatermark = entry.lastCloudKitUpdatedAt
                var localWatermark = entry.lastLocalUpdatedAt
                if let dbUpdated {
                    switch sourceKind {
                    case .cloudKit:
                        ckWatermark = ckWatermark.map { max($0, dbUpdated) } ?? dbUpdated
                    case .local:
                        localWatermark = localWatermark.map { max($0, dbUpdated) } ?? dbUpdated
                    case nil:
                        break
                    }
                }
                nextCloudKitWatermark = ckWatermark
                nextLocalWatermark = localWatermark
            } else if let dbUpdated, let sourceKind {
                replacement.createdAt = dbCreated ?? dbUpdated
                replacement.updatedAt = dbUpdated
                nextCloudKitWatermark = sourceKind == .cloudKit ? dbUpdated : nil
                nextLocalWatermark = sourceKind == .local ? dbUpdated : nil
            } else {
                replacement.createdAt = firstRun ? .distantPast : now
                replacement.updatedAt = replacement.createdAt
                nextCloudKitWatermark = nil
                nextLocalWatermark = nil
            }

            // Consumed — clear transient import provenance so in-memory rows never leak
            // stale source timestamps back into a later Apply reconcile.
            replacement.sourceTimestamps = nil
            stamped.append(replacement)

            guard !key.isEmpty else { continue }
            next[key] = Entry(
                shortcut: replacement.normalizedShortcut,
                fingerprint: fingerprint,
                createdAt: replacement.createdAt,
                updatedAt: replacement.updatedAt,
                lastCloudKitUpdatedAt: nextCloudKitWatermark,
                lastLocalUpdatedAt: nextLocalWatermark
            )
        }

        write(next)
        return stamped
    }

    // MARK: - Recording in-app edits

    /// Persist the edit clock for the current in-memory library. Leaves each entry's
    /// fingerprint and source watermarks alone — those track the on-disk truth and only
    /// `reconcile` may move them, so an edit the user never applies can't masquerade as
    /// an external change later.
    /// Does not prune: an in-flight edit is no reason to forget a row's history.
    public func record(_ replacements: [Replacement]) {
        var entries = load()
        var touched = false

        for replacement in replacements {
            let key = Self.key(for: replacement.shortcut)
            guard !key.isEmpty else { continue }   // a blank new row isn't a replacement yet
            touched = true

            if var entry = entries[key] {
                entry.createdAt = replacement.createdAt
                entry.updatedAt = replacement.updatedAt
                entries[key] = entry
            } else {
                entries[key] = Entry(
                    shortcut: replacement.normalizedShortcut,
                    fingerprint: Self.fingerprint(replacement),
                    createdAt: replacement.createdAt,
                    updatedAt: replacement.updatedAt,
                    lastCloudKitUpdatedAt: nil,
                    lastLocalUpdatedAt: nil
                )
            }
        }

        guard touched else { return }
        write(entries)
    }

    // MARK: - Persistence

    private func load() -> [String: Entry] {
        if let cache { return cache }
        guard
            let data = try? Data(contentsOf: fileURL),
            let payload = try? JSONDecoder().decode(Payload.self, from: data),
            payload.schema == Self.schema
        else {
            cache = [:]
            return [:]
        }
        let entries = Dictionary(
            payload.entries.map { (Self.key(for: $0.shortcut), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        cache = entries
        return entries
    }

    private func write(_ entries: [String: Entry]) {
        cache = entries
        // Default (`.deferredToDate`) date coding on purpose: this is a private sidecar, and
        // ISO-8601 round-tripping of `.distantPast` seed stamps is not worth the risk.
        let payload = Payload(
            schema: Self.schema,
            entries: entries.values.sorted { $0.shortcut < $1.shortcut }
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try encoder.encode(payload).write(to: fileURL, options: .atomic)
        } catch {
            // A sidecar we can't write costs change history, not user data. Never block the app.
        }
    }

    // MARK: - Keys

    private static func key(for shortcut: String) -> String {
        shortcut.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Delegates to `Replacement.contentFingerprint`, which is the same canonical string and hash
    /// this file used to compute inline — kept byte-identical so sidecars written by earlier builds
    /// still match and do not read as a library-wide "changed".
    private static func fingerprint(_ replacement: Replacement) -> String {
        replacement.contentFingerprint
    }
}
