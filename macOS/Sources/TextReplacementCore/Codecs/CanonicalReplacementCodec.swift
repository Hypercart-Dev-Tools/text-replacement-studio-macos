import Foundation

/// Reads/writes the canonical `keyboard-replacements.v1` JSON that the Python scripts produce and
/// consume (native_to_json.py, json_to_apple_sqlite.py, md_to_json.py, the web editor). Maps the
/// Python field names (`group`, string `id`, optional source timestamps) onto the Swift
/// `Replacement` model.
public protocol CanonicalReplacementCoding: Sendable {
    func decode(_ data: Data) throws -> [Replacement]
    func encode(_ replacements: [Replacement]) throws -> Data
    /// Encode with an explicit removal list. See `CanonicalReplacementCodec.encode(_:deletes:)`.
    func encode(_ replacements: [Replacement], deletes: [ReplacementDeleteTarget]) throws -> Data
}

public extension CanonicalReplacementCoding {
    /// Conformers that predate targeted deletes keep working — they simply cannot express one.
    func encode(_ replacements: [Replacement], deletes: [ReplacementDeleteTarget]) throws -> Data {
        try encode(replacements)
    }
}

public struct CanonicalReplacementCodec: CanonicalReplacementCoding {
    public static let schema = "keyboard-replacements.v1"

    public init() {}

    private struct Payload: Codable {
        var schema: String?
        var source: String?
        var generated_at: String?
        var items: [Item]
        /// Shortcuts to remove, each with the on-disk state we expect. Absent for readers/writers
        /// that predate targeted deletes, which is why it is optional.
        var deletes: [ReplacementDeleteTarget]?
    }

    private struct Item: Codable {
        var id: String?
        var shortcut: String
        var phrase: String
        var enabled: Bool?
        var group: String?
        var notes: String?
        var created_at: String?
        var updated_at: String?
        var timestamp_source: String?
    }

    public func decode(_ data: Data) throws -> [Replacement] {
        let payload = try JSONDecoder().decode(Payload.self, from: data)
        let fractionalFormatter = ISO8601DateFormatter()
        fractionalFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let wholeSecondFormatter = ISO8601DateFormatter()
        wholeSecondFormatter.formatOptions = [.withInternetDateTime]

        func parseDate(_ raw: String?) -> Date? {
            guard let raw, !raw.isEmpty else { return nil }
            return fractionalFormatter.date(from: raw) ?? wholeSecondFormatter.date(from: raw)
        }

        let now = Date()
        return payload.items.map { item in
            let parsedCreated = parseDate(item.created_at)
            let parsedUpdated = parseDate(item.updated_at)
            let sourceTimestamps: ReplacementSourceTimestamps?
            let createdAt: Date
            let updatedAt: Date

            if parsedCreated != nil || parsedUpdated != nil {
                let source: ReplacementTimestampSource
                if let rawSource = item.timestamp_source {
                    source = ReplacementTimestampSource(rawValue: rawSource) ?? .local
                } else {
                    source = parsedCreated != nil ? .cloudKit : .local
                }
                sourceTimestamps = ReplacementSourceTimestamps(
                    createdAt: parsedCreated,
                    updatedAt: parsedUpdated,
                    source: source
                )
                createdAt = parsedCreated ?? parsedUpdated ?? now
                updatedAt = parsedUpdated ?? parsedCreated ?? now
            } else {
                sourceTimestamps = nil
                createdAt = now
                updatedAt = now
            }

            return Replacement(
                id: item.id.flatMap(UUID.init(uuidString:)) ?? UUID(),
                shortcut: item.shortcut,
                phrase: item.phrase,
                enabled: item.enabled ?? true,
                groupName: item.group,
                notes: item.notes,
                createdAt: createdAt,
                updatedAt: updatedAt,
                sourceTimestamps: sourceTimestamps
            )
        }
    }

    /// Writes every item (incl. disabled) with its `enabled` flag — the Python writer's preflight
    /// decides whether to drop disabled entries (via --include-disabled), so we keep them here.
    public func encode(_ replacements: [Replacement]) throws -> Data {
        try encode(replacements, deletes: [])
    }

    /// Encode the library plus an explicit removal list.
    ///
    /// Rows flagged `isPendingDeletion` are stripped from `items` — leaving them in would tell the
    /// writer to keep the very rows we are removing. Source timestamps are intentionally omitted
    /// so the writer payload remains minimal and unchanged.
    ///
    /// The caller supplies `deletes`; `StudioModel.deleteTargets(against:)` is what builds it, and
    /// it must draw from **two** sources: staged rows, and the *before* shortcut of any row that
    /// was renamed. The writer keys everything by shortcut and discards our ids, so a rename it
    /// isn't told about looks like an unrelated add and silently leaves the old row behind
    /// (GH-2 gotchas 10 and 15).
    public func encode(_ replacements: [Replacement], deletes: [ReplacementDeleteTarget]) throws -> Data {
        let items = replacements
            .filter { !$0.isPendingDeletion }
            .map { replacement in
                Item(
                    id: replacement.id.uuidString,
                    shortcut: replacement.shortcut,
                    phrase: replacement.phrase,
                    enabled: replacement.enabled,
                    group: replacement.groupName,
                    notes: replacement.notes
                )
            }
        let payload = Payload(
            schema: Self.schema,
            source: "TextReplacementStudio",
            generated_at: ISO8601DateFormatter().string(from: Date()),
            items: items,
            deletes: deletes.isEmpty ? nil : deletes
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted]
        return try encoder.encode(payload)
    }
}
