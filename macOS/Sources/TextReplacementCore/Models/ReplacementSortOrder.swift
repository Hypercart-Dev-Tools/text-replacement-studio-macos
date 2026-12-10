import Foundation

public enum ReplacementSortOrder: String, CaseIterable, Hashable, Sendable {
    /// The order replacements were imported/added in — no sort applied (except in
    /// `.recentlyChanged`, where default order shows newest-modified first).
    case manual
    case dateModified
    case dateCreated
    case alphabetical

    public var label: String {
        switch self {
        case .manual: return "Default Order"
        case .dateModified: return "Date Modified"
        case .dateCreated: return "Date Created"
        case .alphabetical: return "Alphabetical"
        }
    }

    /// Resolve the effective list sort for a given sidebar filter.
    ///
    /// "Recently Changed" is a recency view, so when the user hasn't picked an explicit
    /// sort (`.manual` / Default Order) it defaults to newest-modified first. Explicit
    /// overrides (`.dateCreated`, `.alphabetical`, `.dateModified`) are always respected.
    public func effective(for filter: ReplacementFilter) -> ReplacementSortOrder {
        if filter == .recentlyChanged && self == .manual {
            return .dateModified
        }
        return self
    }
}

public extension Array where Element == Replacement {
    func sorted(order: ReplacementSortOrder) -> [Replacement] {
        switch order {
        case .manual:
            return self
        case .dateModified:
            return sorted { lhs, rhs in
                if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
                if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
                return Self.shortcutPrecedes(lhs, rhs)
            }
        case .dateCreated:
            return sorted { lhs, rhs in
                if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
                if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
                return Self.shortcutPrecedes(lhs, rhs)
            }
        case .alphabetical:
            return sorted(by: Self.shortcutPrecedes)
        }
    }

    private static func shortcutPrecedes(_ lhs: Replacement, _ rhs: Replacement) -> Bool {
        let cmp = lhs.normalizedShortcut.localizedCaseInsensitiveCompare(rhs.normalizedShortcut)
        if cmp != .orderedSame { return cmp == .orderedAscending }
        if lhs.shortcut != rhs.shortcut { return lhs.shortcut < rhs.shortcut }
        return lhs.id.uuidString < rhs.id.uuidString
    }
}
