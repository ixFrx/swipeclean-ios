import Foundation

/// Persisted security-scoped bookmark for a folder added to the Files Cleaner tool.
struct SavedFolderBookmark: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    var name: String
    var bookmarkData: Data
    let dateAdded: Date

    init(id: UUID = UUID(), name: String, bookmarkData: Data, dateAdded: Date = Date()) {
        self.id = id
        self.name = name
        self.bookmarkData = bookmarkData
        self.dateAdded = dateAdded
    }
}

/// On-disk JSON representation of reviewed assets, queued trash items, sort preferences,
/// lifetime storage reclaimed stats (separated cleanly into `deletedBytes` and `totalCompressionBytesSaved`
/// with `shrunkOriginalAssetIDs` so shrinking + deleting originals is never double-counted),
/// video audio preference, and Files Cleaner bookmarks.
///
/// Uses `decodeIfPresent` with safe defaults for every field so upgrading over v1, v2, or v3
/// preserves 100% of existing `Documents/swipeclean_state.json` reviewed IDs, Trash Queue,
/// and Lifetime Storage Freed totals.
struct PersistedState: Codable, Sendable {
    static let currentSchemaVersion = 4

    var schemaVersion: Int
    /// Stores reviewed asset IDs keyed by `SwipeDeckSource.progressKey`
    /// (v1/v2 keys `"allMedia"`, `"videos"`, `"photos"`, `"screenshots"` remain identical).
    var reviewedBySection: [String: [String]]
    var trashQueue: [String]
    var sortOrderBySection: [String: SortOrder]

    // v2/v4 storage accounting: totalFreed = deletedBytes + totalCompressionBytesSaved
    var totalBytesFreed: Int64
    var deletedBytes: Int64
    var totalItemsCleaned: Int
    var totalCompressionBytesSaved: Int64
    var shrunkOriginalAssetIDs: [String]
    var savedFolderBookmarks: [SavedFolderBookmark]

    // v3 additions (backward-compatible; defaults to false = Unmuted by default)
    var isVideoMuted: Bool

    enum CodingKeys: String, CodingKey {
        case schemaVersion
        case reviewedBySection
        case trashQueue
        case sortOrderBySection
        case totalBytesFreed
        case deletedBytes
        case totalItemsCleaned
        case totalCompressionBytesSaved
        case shrunkOriginalAssetIDs
        case savedFolderBookmarks
        case isVideoMuted
    }

    init(
        schemaVersion: Int = PersistedState.currentSchemaVersion,
        reviewedBySection: [String: [String]] = [:],
        trashQueue: [String] = [],
        sortOrderBySection: [String: SortOrder] = [:],
        deletedBytes: Int64 = 0,
        totalItemsCleaned: Int = 0,
        totalCompressionBytesSaved: Int64 = 0,
        shrunkOriginalAssetIDs: [String] = [],
        savedFolderBookmarks: [SavedFolderBookmark] = [],
        isVideoMuted: Bool = false
    ) {
        self.schemaVersion = schemaVersion
        self.reviewedBySection = reviewedBySection
        self.trashQueue = trashQueue
        self.sortOrderBySection = sortOrderBySection
        self.deletedBytes = max(0, deletedBytes)
        self.totalCompressionBytesSaved = max(0, totalCompressionBytesSaved)
        self.totalBytesFreed = self.deletedBytes + self.totalCompressionBytesSaved
        self.totalItemsCleaned = max(0, totalItemsCleaned)
        self.shrunkOriginalAssetIDs = shrunkOriginalAssetIDs
        self.savedFolderBookmarks = savedFolderBookmarks
        self.isVideoMuted = isVideoMuted
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        self.schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        self.reviewedBySection = try container.decodeIfPresent([String: [String]].self, forKey: .reviewedBySection) ?? [:]
        self.trashQueue = try container.decodeIfPresent([String].self, forKey: .trashQueue) ?? []

        if let rawSortMap = try? container.decodeIfPresent([String: String].self, forKey: .sortOrderBySection) {
            var parsed: [String: SortOrder] = [:]
            for (key, rawValue) in rawSortMap {
                parsed[key] = SortOrder(rawValue: rawValue) ?? .newestFirst
            }
            self.sortOrderBySection = parsed
        } else {
            self.sortOrderBySection = [:]
        }

        let compressionSaved = max(0, try container.decodeIfPresent(Int64.self, forKey: .totalCompressionBytesSaved) ?? 0)
        self.totalCompressionBytesSaved = compressionSaved

        if let explicitDeleted = try container.decodeIfPresent(Int64.self, forKey: .deletedBytes) {
            self.deletedBytes = max(0, explicitDeleted)
        } else {
            // Seamless migration from v1/v2/v3 files that stored only combined `totalBytesFreed`.
            let legacyTotal = max(0, try container.decodeIfPresent(Int64.self, forKey: .totalBytesFreed) ?? 0)
            self.deletedBytes = max(0, legacyTotal - compressionSaved)
        }
        self.totalBytesFreed = self.deletedBytes + self.totalCompressionBytesSaved

        self.totalItemsCleaned = max(0, try container.decodeIfPresent(Int.self, forKey: .totalItemsCleaned) ?? 0)
        self.shrunkOriginalAssetIDs = try container.decodeIfPresent([String].self, forKey: .shrunkOriginalAssetIDs) ?? []
        self.savedFolderBookmarks = try container.decodeIfPresent([SavedFolderBookmark].self, forKey: .savedFolderBookmarks) ?? []
        self.isVideoMuted = try container.decodeIfPresent(Bool.self, forKey: .isVideoMuted) ?? false
    }

    static let empty = PersistedState()
}
