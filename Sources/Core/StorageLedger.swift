import Foundation

/// Savings category tracked cleanly across the Verified Exact v5+ Storage Ledger.
enum StorageCategory: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case videos
    case screenRecordings
    case photosAndRAW
    case screenshots
    case files

    var id: String { rawValue }

    var title: String {
        switch self {
        case .videos: return L10n.t("Videos")
        case .screenRecordings: return L10n.t("Screen Recordings")
        case .photosAndRAW: return L10n.pick("Photos & RAW", ar: "الصور و RAW")
        case .screenshots: return L10n.t("Screenshots")
        case .files: return L10n.pick("Files & Downloads", ar: "الملفات والتنزيلات")
        }
    }

    var systemImage: String {
        switch self {
        case .videos: return "video.fill"
        case .screenRecordings: return "record.circle.fill"
        case .photosAndRAW: return "camera.aperture"
        case .screenshots: return "camera.viewfinder"
        case .files: return "folder.fill"
        }
    }

    var accentHex: String {
        switch self {
        case .videos: return "#57DCFF"
        case .screenRecordings: return "#FF576B"
        case .photosAndRAW: return "#FFB83D"
        case .screenshots: return "#38E0B4"
        case .files: return "#A870FF"
        }
    }
}

/// Archived pre-v5 storage numbers preserved transparently on first v5 launch so users
/// can compare Legacy Estimates (before strict zero-double-counting) against Verified Exact v5+ savings.
struct LegacyStorageArchive: Codable, Hashable, Sendable {
    var recordedLegacyDeletedBytes: Int64
    var recordedLegacyShrunkBytes: Int64
    var recordedLegacyItemsCleaned: Int
    /// Conservative one-time estimate removing typical overlap when pre-v4 double-counting occurred.
    var estimatedLegacyNetFreedBytes: Int64
    var migrationDate: Date

    init(
        recordedLegacyDeletedBytes: Int64,
        recordedLegacyShrunkBytes: Int64,
        recordedLegacyItemsCleaned: Int,
        estimatedLegacyNetFreedBytes: Int64? = nil,
        migrationDate: Date = Date()
    ) {
        self.recordedLegacyDeletedBytes = max(0, recordedLegacyDeletedBytes)
        self.recordedLegacyShrunkBytes = max(0, recordedLegacyShrunkBytes)
        self.recordedLegacyItemsCleaned = max(0, recordedLegacyItemsCleaned)
        if let explicit = estimatedLegacyNetFreedBytes {
            self.estimatedLegacyNetFreedBytes = max(0, explicit)
        } else {
            // Formula: shrunk + max(0, deleted - Int64(Double(shrunk) * 1.15))
            let estimatedOverlap = Int64((Double(max(0, recordedLegacyShrunkBytes)) * 1.15).rounded())
            let adjustedDeleted = max(0, max(0, recordedLegacyDeletedBytes) - estimatedOverlap)
            self.estimatedLegacyNetFreedBytes = max(0, recordedLegacyShrunkBytes) + adjustedDeleted
        }
        self.migrationDate = migrationDate
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let del = max(0, try c.decodeIfPresent(Int64.self, forKey: .recordedLegacyDeletedBytes) ?? 0)
        let shrunk = max(0, try c.decodeIfPresent(Int64.self, forKey: .recordedLegacyShrunkBytes) ?? 0)
        let items = max(0, try c.decodeIfPresent(Int.self, forKey: .recordedLegacyItemsCleaned) ?? 0)
        let est = try c.decodeIfPresent(Int64.self, forKey: .estimatedLegacyNetFreedBytes)
        let date = try c.decodeIfPresent(Date.self, forKey: .migrationDate) ?? Date()
        self.init(
            recordedLegacyDeletedBytes: del,
            recordedLegacyShrunkBytes: shrunk,
            recordedLegacyItemsCleaned: items,
            estimatedLegacyNetFreedBytes: est,
            migrationDate: date
        )
    }
}

/// Action type stored in the chronological Cleanup History Ledger.
enum CleanupLedgerKind: String, Codable, Hashable, Sendable {
    case shrink
    case delete
}

/// Single historical record of a completed Wave, Batch Shrink, Single Shrink, or Trash Flush.
struct CleanupLedgerEntry: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    let date: Date
    let title: String
    let category: StorageCategory
    let itemCount: Int
    let beforeBytes: Int64
    let afterBytes: Int64
    let netSavedBytes: Int64
    let kind: CleanupLedgerKind

    init(
        id: UUID = UUID(),
        date: Date = Date(),
        title: String,
        category: StorageCategory,
        itemCount: Int,
        beforeBytes: Int64,
        afterBytes: Int64,
        netSavedBytes: Int64,
        kind: CleanupLedgerKind
    ) {
        self.id = id
        self.date = date
        self.title = title
        self.category = category
        self.itemCount = max(0, itemCount)
        self.beforeBytes = max(0, beforeBytes)
        self.afterBytes = max(0, afterBytes)
        self.netSavedBytes = max(0, netSavedBytes)
        self.kind = kind
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.date = try c.decodeIfPresent(Date.self, forKey: .date) ?? Date()
        self.title = try c.decodeIfPresent(String.self, forKey: .title) ?? "Cleanup"
        self.category = try c.decodeIfPresent(StorageCategory.self, forKey: .category) ?? .videos
        self.itemCount = max(0, try c.decodeIfPresent(Int.self, forKey: .itemCount) ?? 0)
        self.beforeBytes = max(0, try c.decodeIfPresent(Int64.self, forKey: .beforeBytes) ?? 0)
        self.afterBytes = max(0, try c.decodeIfPresent(Int64.self, forKey: .afterBytes) ?? 0)
        self.netSavedBytes = max(0, try c.decodeIfPresent(Int64.self, forKey: .netSavedBytes) ?? 0)
        self.kind = try c.decodeIfPresent(CleanupLedgerKind.self, forKey: .kind) ?? .shrink
    }
}

/// Daily ground-truth snapshot of the real Photo Library footprint captured by `LibraryIndexEngine`.
struct LibraryFootprintSnapshot: Identifiable, Codable, Hashable, Sendable {
    let id: String // YYYY-MM-DD local calendar key
    var date: Date
    var totalItems: Int
    var totalIndexedBytes: Int64
    var videosBytes: Int64
    var photosBytes: Int64
    var screenshotsBytes: Int64
    var screenRecordingsBytes: Int64

    init(
        date: Date = Date(),
        totalItems: Int,
        totalIndexedBytes: Int64,
        videosBytes: Int64,
        photosBytes: Int64,
        screenshotsBytes: Int64,
        screenRecordingsBytes: Int64
    ) {
        self.id = Self.dayKey(for: date)
        self.date = date
        self.totalItems = max(0, totalItems)
        self.totalIndexedBytes = max(0, totalIndexedBytes)
        self.videosBytes = max(0, videosBytes)
        self.photosBytes = max(0, photosBytes)
        self.screenshotsBytes = max(0, screenshotsBytes)
        self.screenRecordingsBytes = max(0, screenRecordingsBytes)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = try c.decodeIfPresent(Date.self, forKey: .date) ?? Date()
        self.id = try c.decodeIfPresent(String.self, forKey: .id) ?? Self.dayKey(for: d)
        self.date = d
        self.totalItems = max(0, try c.decodeIfPresent(Int.self, forKey: .totalItems) ?? 0)
        self.totalIndexedBytes = max(0, try c.decodeIfPresent(Int64.self, forKey: .totalIndexedBytes) ?? 0)
        self.videosBytes = max(0, try c.decodeIfPresent(Int64.self, forKey: .videosBytes) ?? 0)
        self.photosBytes = max(0, try c.decodeIfPresent(Int64.self, forKey: .photosBytes) ?? 0)
        self.screenshotsBytes = max(0, try c.decodeIfPresent(Int64.self, forKey: .screenshotsBytes) ?? 0)
        self.screenRecordingsBytes = max(0, try c.decodeIfPresent(Int64.self, forKey: .screenRecordingsBytes) ?? 0)
    }

    static func dayKey(for date: Date) -> String {
        let comps = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", comps.year ?? 2026, comps.month ?? 1, comps.day ?? 1)
    }
}

/// Controls whether the Home Hero Card displays strictly Verified v5+ savings or Combined (Verified + Legacy Est.).
enum HomeHeroDisplayMode: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case verifiedOnly
    case combinedWithLegacyEstimate

    var id: String { rawValue }

    var title: String {
        switch self {
        case .verifiedOnly: return L10n.pick("Verified v5+ (Default)", ar: "الموثّق v5+ (الافتراضي)")
        case .combinedWithLegacyEstimate: return L10n.pick("Combined Total (Est.)", ar: "الإجمالي الكلي (تقديري)")
        }
    }

    var shortTitle: String {
        switch self {
        case .verifiedOnly: return L10n.pick("Verified v5+", ar: "موثّق v5+")
        case .combinedWithLegacyEstimate: return L10n.pick("Combined", ar: "الإجمالي")
        }
    }
}
