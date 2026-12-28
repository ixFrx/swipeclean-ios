import Foundation

/// On-disk JSON representation of reviewed assets, queued trash items, and sort preferences.
struct PersistedState: Codable, Sendable {
    static let currentSchemaVersion = 1

    var schemaVersion: Int
    var reviewedBySection: [String: [String]]
    var trashQueue: [String]
    var sortOrderBySection: [String: SortOrder]

    init(
        schemaVersion: Int = PersistedState.currentSchemaVersion,
        reviewedBySection: [String: [String]] = [:],
        trashQueue: [String] = [],
        sortOrderBySection: [String: SortOrder] = [:]
    ) {
        self.schemaVersion = schemaVersion
        self.reviewedBySection = reviewedBySection
        self.trashQueue = trashQueue
        self.sortOrderBySection = sortOrderBySection
    }

    static let empty = PersistedState()
}
