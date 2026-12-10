import Foundation
import Testing
@testable import TextReplacementCore

struct ReplacementSortOrderTests {
    private func date(_ seconds: TimeInterval) -> Date {
        Date(timeIntervalSince1970: 1_767_225_600 + seconds)
    }

    @Test func recentlyChangedDefaultsManualOrderToDateModifiedAndRespectsExplicitOverrides() {
        #expect(ReplacementSortOrder.manual.effective(for: .recentlyChanged) == .dateModified)
        #expect(ReplacementSortOrder.dateModified.effective(for: .recentlyChanged) == .dateModified)
        #expect(ReplacementSortOrder.dateCreated.effective(for: .recentlyChanged) == .dateCreated)
        #expect(ReplacementSortOrder.alphabetical.effective(for: .recentlyChanged) == .alphabetical)

        // Other filters preserve `.manual` (import/insertion order).
        #expect(ReplacementSortOrder.manual.effective(for: .all) == .manual)
        #expect(ReplacementSortOrder.manual.effective(for: .disabled) == .manual)
        #expect(ReplacementSortOrder.manual.effective(for: .duplicates) == .manual)
        #expect(ReplacementSortOrder.manual.effective(for: .ungrouped) == .manual)
        #expect(ReplacementSortOrder.manual.effective(for: .group("Work")) == .manual)
    }

    @Test func dateModifiedSortsNewestFirstWithDeterministicTieBreakers() {
        let newest = Replacement(shortcut: "z", phrase: "p", createdAt: date(10), updatedAt: date(300))
        let tieNewerCreated = Replacement(shortcut: "b", phrase: "p", createdAt: date(200), updatedAt: date(200))
        let tieOlderCreatedA = Replacement(shortcut: "a", phrase: "p", createdAt: date(100), updatedAt: date(200))
        let tieOlderCreatedC = Replacement(shortcut: "c", phrase: "p", createdAt: date(100), updatedAt: date(200))
        let oldest = Replacement(shortcut: "a0", phrase: "p", createdAt: date(10), updatedAt: date(50))

        let input = [oldest, tieOlderCreatedC, tieOlderCreatedA, tieNewerCreated, newest]
        let sorted = input.sorted(order: .dateModified)
        #expect(sorted.map(\.shortcut) == ["z", "b", "a", "c", "a0"])
    }

    @Test func dateCreatedSortsNewestFirstWithDeterministicTieBreakers() {
        let newest = Replacement(shortcut: "z", phrase: "p", createdAt: date(300), updatedAt: date(300))
        let tieNewerUpdated = Replacement(shortcut: "b", phrase: "p", createdAt: date(200), updatedAt: date(250))
        let tieOlderUpdatedA = Replacement(shortcut: "a", phrase: "p", createdAt: date(200), updatedAt: date(210))
        let tieOlderUpdatedC = Replacement(shortcut: "c", phrase: "p", createdAt: date(200), updatedAt: date(210))

        let input = [tieOlderUpdatedC, tieOlderUpdatedA, tieNewerUpdated, newest]
        let sorted = input.sorted(order: .dateCreated)
        #expect(sorted.map(\.shortcut) == ["z", "b", "a", "c"])
    }

    @Test func alphabeticalTieBreaksCaseVariantsDeterministically() {
        let lower = Replacement(shortcut: "omw", phrase: "p")
        let upper = Replacement(shortcut: "OMW", phrase: "p")
        let other = Replacement(shortcut: "brb", phrase: "p")

        let sorted1 = [lower, upper, other].sorted(order: .alphabetical)
        let sorted2 = [upper, lower, other].sorted(order: .alphabetical)
        #expect(sorted1.map(\.shortcut) == ["brb", "OMW", "omw"])
        #expect(sorted2.map(\.shortcut) == ["brb", "OMW", "omw"])
    }
}
