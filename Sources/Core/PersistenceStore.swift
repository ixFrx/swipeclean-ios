import Dispatch
import Foundation

/// On-disk JSON representation (`Documents/swipeclean_state.json`) upgraded to Schema v5.
///
/// 100% backward-compatible with v1, v2, v3, and v4 JSON files via `decodeIfPresent`:
/// - On first launch over v1–v4, automatically archives prior `deletedBytes` / `totalCompressionBytesSaved`
///   into `legacyArchive` (with a transparent net estimate) and initializes v5+ Verified Exact counters to 0.
/// - Preserves 100% of reviewed asset IDs, Trash Queue, sort preferences, saved folder bookmarks,
///   sticky mute state, `shrunkOriginalAssetIDs`, and new `compressedOutputAssetIDs`.
struct PersistedState: Codable, Sendable {
    static let currentSchemaVersion = 5

    var schemaVersion: Int
    var reviewedBySection: [String: [String]]
    var trashQueue: [String]
    var sortOrderBySection: [String: SortOrder]

    // Legacy v1–v4 compatibility fields (kept encoded for downgrade resilience)
    var totalBytesFreed: Int64
    var deletedBytes: Int64
    var totalItemsCleaned: Int
    var totalCompressionBytesSaved: Int64
    var shrunkOriginalAssetIDs: [String]
    var savedFolderBookmarks: [SavedFolderBookmark]
    var isVideoMuted: Bool

    // v5 Verified Exact Ledger & Command Center additions
    var legacyArchive: LegacyStorageArchive?
    var verifiedDeletedBytes: Int64
    var verifiedShrunkNetBytes: Int64
    var verifiedItemsCleaned: Int
    var verifiedSavingsByCategory: [String: Int64]
    var compressedOutputAssetIDs: [String]
    var cleanupLedger: [CleanupLedgerEntry]
    var footprintSnapshots: [LibraryFootprintSnapshot]
    var compressionSettings: CompressionSettings
    // v6 Smart Clutter Radars global Keep-Safe whitelist (backward-compatible via decodeIfPresent)
    var protectedAssetIDs: [String]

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
        case legacyArchive
        case verifiedDeletedBytes
        case verifiedShrunkNetBytes
        case verifiedItemsCleaned
        case verifiedSavingsByCategory
        case compressedOutputAssetIDs
        case cleanupLedger
        case footprintSnapshots
        case compressionSettings
        case protectedAssetIDs
    }

    init(
        schemaVersion: Int = PersistedState.currentSchemaVersion,
        reviewedBySection: [String: [String]] = [:],
        trashQueue: [String] = [],
        sortOrderBySection: [String: SortOrder] = [:],
        shrunkOriginalAssetIDs: [String] = [],
        compressedOutputAssetIDs: [String] = [],
        savedFolderBookmarks: [SavedFolderBookmark] = [],
        isVideoMuted: Bool = false,
        legacyArchive: LegacyStorageArchive? = nil,
        verifiedDeletedBytes: Int64 = 0,
        verifiedShrunkNetBytes: Int64 = 0,
        verifiedItemsCleaned: Int = 0,
        verifiedSavingsByCategory: [String: Int64] = [:],
        cleanupLedger: [CleanupLedgerEntry] = [],
        footprintSnapshots: [LibraryFootprintSnapshot] = [],
        compressionSettings: CompressionSettings = .default,
        protectedAssetIDs: [String] = []
    ) {
        self.schemaVersion = schemaVersion
        self.reviewedBySection = reviewedBySection
        self.trashQueue = trashQueue
        self.sortOrderBySection = sortOrderBySection
        self.verifiedDeletedBytes = max(0, verifiedDeletedBytes)
        self.verifiedShrunkNetBytes = max(0, verifiedShrunkNetBytes)
        self.verifiedItemsCleaned = max(0, verifiedItemsCleaned)
        self.verifiedSavingsByCategory = verifiedSavingsByCategory
        self.deletedBytes = self.verifiedDeletedBytes
        self.totalCompressionBytesSaved = self.verifiedShrunkNetBytes
        self.totalBytesFreed = self.verifiedDeletedBytes + self.verifiedShrunkNetBytes
        self.totalItemsCleaned = self.verifiedItemsCleaned
        self.shrunkOriginalAssetIDs = shrunkOriginalAssetIDs
        self.compressedOutputAssetIDs = compressedOutputAssetIDs
        self.savedFolderBookmarks = savedFolderBookmarks
        self.isVideoMuted = isVideoMuted
        self.legacyArchive = legacyArchive
        self.cleanupLedger = cleanupLedger
        self.footprintSnapshots = footprintSnapshots
        self.compressionSettings = compressionSettings
        self.protectedAssetIDs = protectedAssetIDs
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)

        let decodedSchema = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        self.schemaVersion = decodedSchema
        self.reviewedBySection = try c.decodeIfPresent([String: [String]].self, forKey: .reviewedBySection) ?? [:]
        self.trashQueue = try c.decodeIfPresent([String].self, forKey: .trashQueue) ?? []

        if let rawSortMap = try? c.decodeIfPresent([String: String].self, forKey: .sortOrderBySection) {
            var parsed: [String: SortOrder] = [:]
            for (key, rawValue) in rawSortMap {
                parsed[key] = SortOrder(rawValue: rawValue) ?? .newestFirst
            }
            self.sortOrderBySection = parsed
        } else {
            self.sortOrderBySection = [:]
        }

        self.shrunkOriginalAssetIDs = try c.decodeIfPresent([String].self, forKey: .shrunkOriginalAssetIDs) ?? []
        self.compressedOutputAssetIDs = try c.decodeIfPresent([String].self, forKey: .compressedOutputAssetIDs) ?? []
        self.savedFolderBookmarks = try c.decodeIfPresent([SavedFolderBookmark].self, forKey: .savedFolderBookmarks) ?? []
        self.isVideoMuted = try c.decodeIfPresent(Bool.self, forKey: .isVideoMuted) ?? false
        self.cleanupLedger = try c.decodeIfPresent([CleanupLedgerEntry].self, forKey: .cleanupLedger) ?? []
        self.footprintSnapshots = try c.decodeIfPresent([LibraryFootprintSnapshot].self, forKey: .footprintSnapshots) ?? []
        self.compressionSettings = try c.decodeIfPresent(CompressionSettings.self, forKey: .compressionSettings) ?? .default
        self.protectedAssetIDs = try c.decodeIfPresent([String].self, forKey: .protectedAssetIDs) ?? []

        let existingArchive = try c.decodeIfPresent(LegacyStorageArchive.self, forKey: .legacyArchive)
        let oldCompressionSaved = max(0, try c.decodeIfPresent(Int64.self, forKey: .totalCompressionBytesSaved) ?? 0)
        let oldDeleted: Int64
        if let explicitDeleted = try c.decodeIfPresent(Int64.self, forKey: .deletedBytes) {
            oldDeleted = max(0, explicitDeleted)
        } else {
            let legacyTotal = max(0, try c.decodeIfPresent(Int64.self, forKey: .totalBytesFreed) ?? 0)
            oldDeleted = max(0, legacyTotal - oldCompressionSaved)
        }
        let oldItems = max(0, try c.decodeIfPresent(Int.self, forKey: .totalItemsCleaned) ?? 0)

        if decodedSchema < 5 {
            // Automatic first-launch v1–v4 -> v5 migration:
            // Preserve pre-update totals cleanly in LegacyStorageArchive and start v5+ Verified Exact at 0.
            if existingArchive == nil && (oldDeleted > 0 || oldCompressionSaved > 0 || oldItems > 0) {
                self.legacyArchive = LegacyStorageArchive(
                    recordedLegacyDeletedBytes: oldDeleted,
                    recordedLegacyShrunkBytes: oldCompressionSaved,
                    recordedLegacyItemsCleaned: oldItems
                )
            } else {
                self.legacyArchive = existingArchive
            }
            self.verifiedDeletedBytes = 0
            self.verifiedShrunkNetBytes = 0
            self.verifiedItemsCleaned = 0
            self.verifiedSavingsByCategory = [:]
        } else {
            self.legacyArchive = existingArchive
            self.verifiedDeletedBytes = max(0, try c.decodeIfPresent(Int64.self, forKey: .verifiedDeletedBytes) ?? oldDeleted)
            self.verifiedShrunkNetBytes = max(0, try c.decodeIfPresent(Int64.self, forKey: .verifiedShrunkNetBytes) ?? oldCompressionSaved)
            self.verifiedItemsCleaned = max(0, try c.decodeIfPresent(Int.self, forKey: .verifiedItemsCleaned) ?? oldItems)
            self.verifiedSavingsByCategory = try c.decodeIfPresent([String: Int64].self, forKey: .verifiedSavingsByCategory) ?? [:]
        }

        self.deletedBytes = self.verifiedDeletedBytes
        self.totalCompressionBytesSaved = self.verifiedShrunkNetBytes
        self.totalBytesFreed = self.verifiedDeletedBytes + self.verifiedShrunkNetBytes
        self.totalItemsCleaned = self.verifiedItemsCleaned
    }

    static let empty = PersistedState()
}

/// Actor responsible for lightweight, atomic JSON persistence in the app's Documents directory.
///
/// - Runs on its own **dedicated background serial `DispatchSerialQueue` executor**, so JSON encoding and
///   the blocking atomic file write never touch `@MainActor` (nor occupy a Swift cooperative-pool thread).
/// - **Coalesced trailing-edge writes:** rapid batch ticks / 120Hz swipes only replace the pending snapshot;
///   at most one write fires per `delayNanoseconds` window, and continuous ticks can never starve it.
/// - `saveImmediately()` flushes synchronously on pause / stop / complete / app backgrounding.
actor PersistenceStore {
    private let fileURL: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private var pendingSaveTask: Task<Void, Never>?
    private var pendingTaskToken: UUID?
    private var latestPendingState: PersistedState?
    private var latestAcceptedGeneration: UInt64 = 0

    private let ioQueue = DispatchSerialQueue(label: "com.fahad.swipeclean.persistence", qos: .utility)

    nonisolated var unownedExecutor: UnownedSerialExecutor {
        ioQueue.asUnownedSerialExecutor()
    }

    init(filename: String = "swipeclean_state.json") {
        let documentsURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.fileURL = documentsURL.appendingPathComponent(filename)

        let jsonEncoder = JSONEncoder()
        jsonEncoder.outputFormatting = [.sortedKeys]
        self.encoder = jsonEncoder
        self.decoder = JSONDecoder()
    }

    func load() -> PersistedState {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return .empty
        }
        do {
            let data = try Data(contentsOf: fileURL)
            return try decoder.decode(PersistedState.self, from: data)
        } catch {
            return .empty
        }
    }

    func scheduleSave(
        _ state: PersistedState,
        generation: UInt64 = .max,
        delayNanoseconds: UInt64 = 300_000_000
    ) {
        // Monotonic generation guard: a delayed unstructured task can NEVER overwrite a newer flushed snapshot!
        if generation != .max {
            guard generation >= latestAcceptedGeneration else { return }
            latestAcceptedGeneration = generation
        }
        latestPendingState = state
        // Trailing-edge coalescing: a write is already armed and will pick up this newest snapshot.
        guard pendingSaveTask == nil else { return }
        let token = UUID()
        pendingTaskToken = token
        pendingSaveTask = Task {
            do {
                try await Task.sleep(nanoseconds: delayNanoseconds)
            } catch {
                return
            }
            guard !Task.isCancelled, self.pendingTaskToken == token else { return }
            self.pendingSaveTask = nil
            self.pendingTaskToken = nil
            self.writePendingIfNeeded()
        }
    }

    func saveImmediately(_ state: PersistedState? = nil, generation: UInt64 = .max) {
        if let state {
            if generation == .max || generation >= latestAcceptedGeneration {
                if generation != .max {
                    latestAcceptedGeneration = generation
                }
                latestPendingState = state
            }
        }
        pendingSaveTask?.cancel()
        pendingSaveTask = nil
        pendingTaskToken = nil
        writePendingIfNeeded()
    }

    private func writePendingIfNeeded() {
        guard let state = latestPendingState else { return }
        do {
            let data = try encoder.encode(state)
            try data.write(to: fileURL, options: [.atomic])
            latestPendingState = nil
        } catch {
            // Keep `latestPendingState` intact so the next flush or mutation retries automatically.
        }
    }
}

/// Actor persisting `Documents/places_cache.json` (`[String: String]` mapping coarse spatial grid key
/// to resolved city/area name) so Apple's reverse-geocoder rate limits are never hit across sessions.
actor PlacesCacheStore {
    private let fileURL: URL
    private var cache: [String: String] = [:]
    private var isLoaded = false

    init(filename: String = "places_cache.json") {
        let documentsURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.fileURL = documentsURL.appendingPathComponent(filename)
    }

    func loadAll() -> [String: String] {
        if isLoaded { return cache }
        isLoaded = true
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            cache = [:]
            return cache
        }
        do {
            let data = try Data(contentsOf: fileURL)
            cache = try JSONDecoder().decode([String: String].self, from: data)
        } catch {
            cache = [:]
        }
        return cache
    }

    func cachedName(for bucketKey: String) -> String? {
        if !isLoaded { _ = loadAll() }
        return cache[bucketKey]
    }

    func setName(_ cityName: String, for bucketKey: String) {
        if !isLoaded { _ = loadAll() }
        let trimmed = cityName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if cache[bucketKey] == trimmed { return }
        cache[bucketKey] = trimmed
        writeToDisk()
    }

    func count() -> Int {
        if !isLoaded { _ = loadAll() }
        return cache.count
    }

    func clearAll() {
        isLoaded = true
        cache.removeAll()
        try? FileManager.default.removeItem(at: fileURL)
    }

    private func writeToDisk() {
        do {
            let data = try JSONEncoder().encode(cache)
            try data.write(to: fileURL, options: [.atomic])
        } catch {
            // Non-fatal.
        }
    }
}
