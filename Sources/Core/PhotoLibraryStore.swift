import AVFoundation
import Foundation
import Observation
import Photos
import UIKit
import os

/// Result of attempting a single native PhotoKit batch deletion.
enum BatchDeletionOutcome: Sendable {
    case deleted(count: Int, bytesFreed: Int64, netAddedBytes: Int64, shrunkOriginalsCleared: Int)
    case cancelled
    case nothingToDelete
    case failed(String)
}

/// Single actionable row in the Storage Command Center's Reclaimable Bloat Radar.
struct BloatRadarTarget: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let subtitle: String
    let icon: String
    let accentHex: String
    let itemCount: Int
    let totalBytes: Int64
    let estimatedReclaimableBytes: Int64
    let assetIDs: [String]
    let mediaScope: CompressionMediaScope

    static func == (lhs: BloatRadarTarget, rhs: BloatRadarTarget) -> Bool {
        lhs.id == rhs.id && lhs.itemCount == rhs.itemCount && lhs.totalBytes == rhs.totalBytes
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

private struct SendableStoreFetchBox: @unchecked Sendable {
    let fetchResult: PHFetchResult<PHAsset>
}

private struct SendableStoreAssetBox: @unchecked Sendable {
    let asset: PHAsset
}

private struct SendableStoreAVBox: @unchecked Sendable {
    let avAsset: AVAsset
}

private struct SendableStoreChangeBox: @unchecked Sendable {
    let change: PHChange
}

private final class LibraryChangeObserverBridge: NSObject, PHPhotoLibraryChangeObserver {
    private let onLibraryChange: @Sendable (SendableStoreChangeBox) -> Void

    init(onLibraryChange: @escaping @Sendable (SendableStoreChangeBox) -> Void) {
        self.onLibraryChange = onLibraryChange
        super.init()
    }

    func photoLibraryDidChange(_ changeInstance: PHChange) {
        onLibraryChange(SendableStoreChangeBox(change: changeInstance))
    }

    deinit {
        PHPhotoLibrary.shared().unregisterChangeObserver(self)
    }
}

/// Central `@MainActor` Command Center store for SwipeClean v5.
/// Coordinates PhotoKit auth, 300ms-debounced change observation, off-main `LibraryIndexEngine`,
/// Verified Exact v5+ Storage Ledger vs. Legacy Archive, Compression Studio preferences,
/// `compressedOutputAssetIDs` tracking, Trash Queue, and native batch/micro-flush deletions.
@MainActor
@Observable
final class PhotoLibraryStore {
    private static let videoMutedDefaultsKey = "swipeclean_isVideoMuted"

    // MARK: - Observed UI State

    private(set) var authorizationStatus: PHAuthorizationStatus
    private(set) var bucketCounts: [MediaBucketKind: Int] = [:]
    private(set) var bucketIndexedBytes: [MediaBucketKind: Int64] = [:]
    private(set) var bucketReclaimableBytes: [MediaBucketKind: Int64] = [:]
    private(set) var yearSummaries: [YearBucketSummary] = []
    private(set) var unfinishedBatchQueue: PersistedBatchQueueState?

    private(set) var reviewedIDsByKey: [String: Set<String>] = [:]
    private(set) var trashQueueOrder: [String] = []
    private(set) var trashQueueSet: Set<String> = []
    private(set) var trashQueueTotalBytes: Int64 = 0
    private(set) var trashManualTotalBytes: Int64 = 0
    private(set) var trashShrunkTotalBytes: Int64 = 0
    private(set) var shrunkOriginalsRevision: Int = 0
    private(set) var sortOrderByKey: [String: SortOrder] = [:]

    private(set) var libraryChangeRevision: Int = 0
    private(set) var indexRevision: Int = 0
    private(set) var reviewedRevision: Int = 0
    private(set) var isInitialized: Bool = false
    private(set) var isPerformingDeletion: Bool = false
    private(set) var isBatchRunning: Bool = false

    // Background LibraryIndexEngine progress (non-blocking — Home renders immediately in <0.5s!)
    private(set) var isIndexingLibrary: Bool = false
    private(set) var indexCompleted: Int = 0
    private(set) var indexTotal: Int = 0

    // Sticky Video Audio & Compression Studio Preferences
    private(set) var isVideoMuted: Bool = false
    private(set) var compressionSettings: CompressionSettings = .default

    // Verified Exact v5+ Storage Ledger vs. Legacy Archive
    private(set) var legacyArchive: LegacyStorageArchive?
    private(set) var verifiedDeletedBytes: Int64 = 0
    private(set) var verifiedShrunkNetBytes: Int64 = 0
    private(set) var verifiedItemsCleaned: Int = 0
    private(set) var verifiedSavingsByCategory: [StorageCategory: Int64] = [:]
    private(set) var cleanupLedger: [CleanupLedgerEntry] = []
    private(set) var footprintSnapshots: [LibraryFootprintSnapshot] = []

    // Files Cleaner Bookmarks
    private(set) var savedFolderBookmarks: [SavedFolderBookmark] = []

    // Global "Keep Safe" Protected Whitelist (always excluded from Smart Clutter Radars)
    private(set) var protectedAssetIDs: Set<String> = []

    // Floating Confirmation Banner
    var deletionBannerMessage: String?

    // MARK: - Non-Observed Caches (Zero 120Hz View Re-Evaluation Churn)

    @ObservationIgnored private var metadataByID: [String: AssetMetadataRecord] = [:]
    @ObservationIgnored private var registeredBucketAssetIDs: [String: [String]] = [:]
    @ObservationIgnored private var bucketDetailCache: [String: BucketDetailSnapshot] = [:]
    @ObservationIgnored private var screenRecordingIDs: Set<String> = []
    @ObservationIgnored private var rawAssetIDs: Set<String> = []
    @ObservationIgnored private var shrunkOriginalAssetIDs: Set<String> = []
    @ObservationIgnored private var compressedOutputAssetIDs: Set<String> = []
    @ObservationIgnored private var videoFPSMemoryCache: [String: Double] = [:]
    @ObservationIgnored private var baselineAllMediaFetch: PHFetchResult<PHAsset>?
    @ObservationIgnored private(set) var recentlyDeletedAssetIDs: Set<String> = []

    @ObservationIgnored private let persistenceStore: PersistenceStore
    @ObservationIgnored let indexEngine: LibraryIndexEngine
    @ObservationIgnored let placesCacheStore: PlacesCacheStore
    @ObservationIgnored let wavePlanStore: WavePlanStore
    @ObservationIgnored let batchQueueStore: BatchQueuePersistenceStore

    @ObservationIgnored private var changeObserver: LibraryChangeObserverBridge?
    @ObservationIgnored private var debouncedChangeTask: Task<Void, Never>?
    @ObservationIgnored private var indexingTask: Task<Void, Never>?
    @ObservationIgnored private var bannerDismissTask: Task<Void, Never>?
    @ObservationIgnored private var isRegisteredObserver = false
    @ObservationIgnored private var needsPostBatchRefresh = false
    @ObservationIgnored private var hasUnindexedLibraryChanges = false
    @ObservationIgnored private var batchDirtyPersistenceCounter = 0
    @ObservationIgnored private var persistenceGeneration: UInt64 = 0

    // MARK: - Computed Properties

    var hasPhotoAccess: Bool {
        authorizationStatus == .authorized || authorizationStatus == .limited
    }

    var isLimitedAccess: Bool {
        authorizationStatus == .limited
    }

    var trashCount: Int {
        trashQueueOrder.count
    }

    var totalLibraryCount: Int {
        bucketCounts[.allMedia] ?? 0
    }

    /// 100% Verified Exact v5+ Net Freed Bytes (`verifiedDeletedBytes + verifiedShrunkNetBytes`).
    var verifiedTotalBytesFreed: Int64 {
        verifiedDeletedBytes + verifiedShrunkNetBytes
    }

    /// Combined estimate when user selects Combined mode in Settings.
    var combinedEstimatedBytesFreed: Int64 {
        verifiedTotalBytesFreed + (legacyArchive?.estimatedLegacyNetFreedBytes ?? 0)
    }

    /// Primary headline byte count displayed on the Home Hero Card.
    /// Strictly equals `verifiedDeletedBytes + verifiedShrunkNetBytes` so the hero total
    /// always matches the exact breakdown directly underneath it.
    var heroDisplayedBytesFreed: Int64 {
        verifiedTotalBytesFreed
    }

    /// Compatibility aliases used across Views.
    var totalBytesFreed: Int64 { verifiedTotalBytesFreed }
    var deletedBytes: Int64 { verifiedDeletedBytes }
    var totalCompressionBytesSaved: Int64 { verifiedShrunkNetBytes }
    var totalItemsCleaned: Int { verifiedItemsCleaned }

    var latestFootprintSnapshot: LibraryFootprintSnapshot? {
        footprintSnapshots.last
    }

    var totalIndexedLibraryBytes: Int64 {
        latestFootprintSnapshot?.totalIndexedBytes ?? (bucketIndexedBytes[.allMedia] ?? 0)
    }

    // MARK: - Init & Bootstrap (<0.5s Cold Start)

    init(
        persistenceStore: PersistenceStore = PersistenceStore(),
        indexEngine: LibraryIndexEngine = LibraryIndexEngine(),
        placesCacheStore: PlacesCacheStore = PlacesCacheStore(),
        wavePlanStore: WavePlanStore = WavePlanStore(),
        batchQueueStore: BatchQueuePersistenceStore = BatchQueuePersistenceStore()
    ) {
        self.persistenceStore = persistenceStore
        self.indexEngine = indexEngine
        self.placesCacheStore = placesCacheStore
        self.wavePlanStore = wavePlanStore
        self.batchQueueStore = batchQueueStore
        self.authorizationStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)

        if UserDefaults.standard.object(forKey: Self.videoMutedDefaultsKey) != nil {
            self.isVideoMuted = UserDefaults.standard.bool(forKey: Self.videoMutedDefaultsKey)
        } else {
            self.isVideoMuted = false
        }
    }

    func bootstrap() async {
        guard !isInitialized else { return }

        async let savedStateTask = persistenceStore.load()
        async let savedMetaTask = indexEngine.loadAll()
        async let savedQueueTask = batchQueueStore.load()

        let savedState = await savedStateTask
        let savedMeta = await savedMetaTask
        let savedQueue = await savedQueueTask

        metadataByID = savedMeta
        unfinishedBatchQueue = savedQueue
        applyLoadedState(savedState)
        recomputeQuickStatsFromCachedMetadata()
        recomputeTrashQueueBytes()
        isInitialized = true

        // Flush immediately if v1–v4 -> v5 migration occurred so Legacy Archive is safely persisted.
        if savedState.schemaVersion < PersistedState.currentSchemaVersion {
            schedulePersistence()
        }

        refreshAuthorizationStatus()
        Task.detached(priority: .utility) {
            await BatchTempFileCleaner.sweepStaleTempFiles()
        }
        if hasPhotoAccess {
            registerChangeObserverIfNeeded()
            refreshQuickBucketCounts()
            startBackgroundLibraryIndex()
            Task {
                await hydrateMissingTrashQueueSizes()
                await pruneExternallyDeletedIDsIfAuthorized()
            }
        }
    }

    /// Pauses `PHPhotoLibraryChangeObserver` structural refreshes and `LibraryIndexEngine` full re-scans
    /// while a Wave / Batch Shrink job is actively running, preventing 190+ PhotoKit IPC & SwiftUI diff
    /// storms during massive video runs. Runs ONE single clean debounced refresh once the batch stops.
    func setBatchRunning(_ running: Bool) {
        guard isBatchRunning != running else { return }
        isBatchRunning = running

        if running {
            // Pause any active heavy library indexing pass so VideoToolbox gets uninterrupted RAM & CPU
            if isIndexingLibrary {
                indexingTask?.cancel()
                indexingTask = nil
                isIndexingLibrary = false
            }
            debouncedChangeTask?.cancel()
            debouncedChangeTask = nil
            batchDirtyPersistenceCounter = 0
        } else {
            // Flush any pending coalesced state immediately on batch pause/stop/complete
            if batchDirtyPersistenceCounter > 0 {
                batchDirtyPersistenceCounter = 0
                schedulePersistence()
            }
            if needsPostBatchRefresh {
                needsPostBatchRefresh = false
                scheduleDebouncedStructuralRefresh(delayNanoseconds: 600_000_000)
            }
        }
    }

    func refreshUnfinishedBatchQueue() async {
        unfinishedBatchQueue = await batchQueueStore.load()
    }

    func clearUnfinishedBatchQueue() async {
        unfinishedBatchQueue = nil
        await batchQueueStore.clear()
    }

    // MARK: - Preferences & Settings Mutations

    func setVideoMuted(_ muted: Bool) {
        guard isVideoMuted != muted else { return }
        isVideoMuted = muted
        UserDefaults.standard.set(muted, forKey: Self.videoMutedDefaultsKey)
        schedulePersistence()
    }

    func toggleVideoMuted() {
        setVideoMuted(!isVideoMuted)
    }

    func updateCompressionSettings(_ settings: CompressionSettings) {
        guard compressionSettings != settings else { return }
        compressionSettings = settings
        settings.paceMode.persistToUserDefaults()
        bucketDetailCache.removeAll()
        recomputeQuickStatsFromCachedMetadata()
        schedulePersistence()
    }

    func setManualBaselineBytes(_ bytes: Int64?) {
        var updated = compressionSettings
        updated.manualBaselineBytes = bytes.flatMap { $0 > 0 ? $0 : nil }
        updateCompressionSettings(updated)
    }

    // MARK: - Authorization & 300ms Debounced Change Observer

    func refreshAuthorizationStatus() {
        let updated = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        let accessChanged = updated != authorizationStatus
        authorizationStatus = updated

        if hasPhotoAccess {
            registerChangeObserverIfNeeded()
            if accessChanged || (bucketCounts[.allMedia] ?? 0) == 0 {
                refreshQuickBucketCounts()
                libraryChangeRevision += 1
            }
        }
    }

    func requestAuthorization() async {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        authorizationStatus = status
        if hasPhotoAccess {
            registerChangeObserverIfNeeded()
            refreshQuickBucketCounts()
            startBackgroundLibraryIndex()
            await hydrateMissingTrashQueueSizes()
            await pruneExternallyDeletedIDsIfAuthorized()
            libraryChangeRevision += 1
        }
    }

    func openAppSettings() {
        guard let settingsURL = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(settingsURL)
    }

    private func registerChangeObserverIfNeeded() {
        guard !isRegisteredObserver else { return }
        if baselineAllMediaFetch == nil && hasPhotoAccess {
            baselineAllMediaFetch = fetchAllMediaBaseline()
        }
        let observer = LibraryChangeObserverBridge { [weak self] changeBox in
            Task { @MainActor [weak self] in
                self?.handleExternalLibraryChange(changeBox.change)
            }
        }
        PHPhotoLibrary.shared().register(observer)
        self.changeObserver = observer
        self.isRegisteredObserver = true
    }

    /// 300ms-debounced handler ignoring iCloud download metadata updates (`changedIndexes` only)
    /// AND pausing ALL heavy re-scans/UI diffs while `isBatchRunning` is true so 190+ compressed
    /// video saves never trigger 190+ PhotoKit IPC & SwiftUI refresh storms.
    private func handleExternalLibraryChange(_ change: PHChange) {
        if isBatchRunning {
            needsPostBatchRefresh = true
            return
        }

        let previousStatus = authorizationStatus
        refreshAuthorizationStatus()
        guard hasPhotoAccess else { return }

        if previousStatus != authorizationStatus {
            baselineAllMediaFetch = fetchAllMediaBaseline()
            hasUnindexedLibraryChanges = true
            scheduleDebouncedStructuralRefresh()
            return
        }

        if let baseline = baselineAllMediaFetch {
            guard let details = change.changeDetails(for: baseline) else { return }
            baselineAllMediaFetch = details.fetchResultAfterChanges

            let hasInsertions = (details.insertedIndexes?.isEmpty == false)
            let hasRemovals = (details.removedIndexes?.isEmpty == false)
            let isNonIncrementalReset = !details.hasIncrementalChanges
            guard hasInsertions || hasRemovals || isNonIncrementalReset else { return }

            if hasInsertions || isNonIncrementalReset {
                hasUnindexedLibraryChanges = true
            }

            if !details.removedObjects.isEmpty {
                recentlyDeletedAssetIDs.formUnion(details.removedObjects.map(\.localIdentifier))
            }
        } else {
            baselineAllMediaFetch = fetchAllMediaBaseline()
            hasUnindexedLibraryChanges = true
        }

        scheduleDebouncedStructuralRefresh()
    }

    private func scheduleDebouncedStructuralRefresh(delayNanoseconds: UInt64 = 300_000_000) {
        debouncedChangeTask?.cancel()
        debouncedChangeTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: delayNanoseconds)
            } catch {
                return
            }
            guard let self, !Task.isCancelled, !self.isBatchRunning else { return }
            self.bucketDetailCache.removeAll()
            self.refreshQuickBucketCounts()
            self.libraryChangeRevision += 1
            await self.pruneExternallyDeletedIDsIfAuthorized()
            if self.hasUnindexedLibraryChanges && !self.isIndexingLibrary {
                self.startBackgroundLibraryIndex()
            }
        }
    }

    // MARK: - Background Library Indexing & Instant Counts

    func startBackgroundLibraryIndex(force: Bool = false) {
        guard hasPhotoAccess, !isBatchRunning else { return }
        if isIndexingLibrary && !force { return }
        indexingTask?.cancel()
        isIndexingLibrary = true
        indexCompleted = 0
        indexTotal = max(1, bucketCounts[.allMedia] ?? 1)
        let compressedSnapshot = compressedOutputAssetIDs
        let activeSettings = compressionSettings

        indexingTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await self.indexEngine.runFullIndexPass(
                compressedOutputIDs: compressedSnapshot,
                compressionSettings: activeSettings
            ) { completed, total in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.indexCompleted = completed
                    self.indexTotal = max(1, total)
                }
            }
            guard !Task.isCancelled else { return }

            self.metadataByID = result.records
            self.screenRecordingIDs = result.summary.screenRecordingIDs
            self.rawAssetIDs = result.summary.rawIDs
            self.yearSummaries = result.summary.yearSummaries
            self.bucketIndexedBytes[.allMedia] = result.summary.totalIndexedBytes
            self.bucketIndexedBytes[.videos] = result.summary.videosBytes
            self.bucketIndexedBytes[.photos] = result.summary.photosBytes
            self.bucketIndexedBytes[.screenshots] = result.summary.screenshotsBytes
            self.bucketIndexedBytes[.screenRecordings] = result.summary.screenRecordingsBytes
            self.bucketIndexedBytes[.rawPhotos] = result.summary.rawBytes
            self.bucketReclaimableBytes[.videos] = result.summary.videosReclaimableBytes
            self.bucketReclaimableBytes[.photos] = result.summary.photosReclaimableBytes
            self.bucketReclaimableBytes[.screenshots] = result.summary.screenshotsReclaimableBytes
            self.bucketReclaimableBytes[.screenRecordings] = result.summary.screenRecordingsReclaimableBytes
            self.bucketReclaimableBytes[.rawPhotos] = result.summary.rawReclaimableBytes
            self.bucketCounts[.screenRecordings] = result.summary.screenRecordingIDs.count
            self.bucketCounts[.rawPhotos] = max(self.bucketCounts[.rawPhotos] ?? 0, result.summary.rawIDs.count)

            self.bucketDetailCache.removeAll()
            self.recordDailyFootprintSnapshot(from: result.summary)
            self.recomputeTrashQueueBytes()
            self.hasUnindexedLibraryChanges = false
            self.isIndexingLibrary = false
            self.indexRevision += 1
        }
    }

    private func recordDailyFootprintSnapshot(from summary: LibraryIndexSummary) {
        guard summary.totalItems > 0, summary.totalIndexedBytes > 0 else { return }
        let snapshot = LibraryFootprintSnapshot(
            date: Date(),
            totalItems: summary.totalItems,
            totalIndexedBytes: summary.totalIndexedBytes,
            videosBytes: summary.videosBytes,
            photosBytes: summary.photosBytes,
            screenshotsBytes: summary.screenshotsBytes,
            screenRecordingsBytes: summary.screenRecordingsBytes
        )
        if let idx = footprintSnapshots.firstIndex(where: { $0.id == snapshot.id }) {
            footprintSnapshots[idx] = snapshot
        } else {
            footprintSnapshots.append(snapshot)
            if footprintSnapshots.count > 120 {
                footprintSnapshots.removeFirst(footprintSnapshots.count - 120)
            }
        }
        schedulePersistence()
    }

    private func recomputeQuickStatsFromCachedMetadata() {
        guard !metadataByID.isEmpty else { return }
        var totalBytes: Int64 = 0
        var videosBytes: Int64 = 0
        var photosBytes: Int64 = 0
        var screenshotsBytes: Int64 = 0
        var screenRecBytes: Int64 = 0
        var rawBytes: Int64 = 0
        var videosReclaim: Int64 = 0
        var photosReclaim: Int64 = 0
        var screenshotsReclaim: Int64 = 0
        var screenRecReclaim: Int64 = 0
        var rawReclaim: Int64 = 0
        var yearMap: [Int: (count: Int, bytes: Int64)] = [:]
        var recIDs = Set<String>()
        var rIDs = Set<String>()

        let settingsSnapshot = compressionSettings
        for (id, rec) in metadataByID {
            let bytes = rec.fileSizeBytes
            let isShrunk = compressedOutputAssetIDs.contains(id)
            let reclaim = rec.estimatedReclaimableBytes(isAlreadyShrunk: isShrunk, settings: settingsSnapshot)
            totalBytes += bytes

            if rec.isVideo {
                videosBytes += bytes
                videosReclaim += reclaim
                if rec.isScreenRecording {
                    recIDs.insert(id)
                    screenRecBytes += bytes
                    screenRecReclaim += reclaim
                }
            } else if rec.isScreenshot {
                screenshotsBytes += bytes
                screenshotsReclaim += reclaim
            } else if rec.isPhoto {
                photosBytes += bytes
                photosReclaim += reclaim
                if rec.isRAW {
                    rIDs.insert(id)
                    rawBytes += bytes
                    rawReclaim += reclaim
                }
            }
            if let year = rec.creationYear {
                var entry = yearMap[year] ?? (0, 0)
                entry.count += 1
                entry.bytes += bytes
                yearMap[year] = entry
            }
        }

        screenRecordingIDs = recIDs
        rawAssetIDs = rIDs
        bucketIndexedBytes[.allMedia] = totalBytes
        bucketIndexedBytes[.videos] = videosBytes
        bucketIndexedBytes[.photos] = photosBytes
        bucketIndexedBytes[.screenshots] = screenshotsBytes
        bucketIndexedBytes[.screenRecordings] = screenRecBytes
        bucketIndexedBytes[.rawPhotos] = rawBytes
        bucketReclaimableBytes[.videos] = videosReclaim
        bucketReclaimableBytes[.photos] = photosReclaim
        bucketReclaimableBytes[.screenshots] = screenshotsReclaim
        bucketReclaimableBytes[.screenRecordings] = screenRecReclaim
        bucketReclaimableBytes[.rawPhotos] = rawReclaim
        yearSummaries = yearMap.keys.sorted(by: >).map { y in
            let entry = yearMap[y] ?? (0, 0)
            return YearBucketSummary(year: y, itemCount: entry.count, totalBytes: entry.bytes)
        }
    }

    /// Fast lazy `PHFetchResult.count` refresh for all 6 Core Bento + 8 More Media Types buckets.
    func refreshQuickBucketCounts() {
        guard hasPhotoAccess else { return }
        let allBuckets = MediaBucket.coreBentoBuckets + MediaBucket.moreMediaTypeBuckets
        for bucket in allBuckets {
            let result = fetchAssets(for: bucket, sortOrder: .newestFirst, timeFilter: .allTime)
            if bucket.bucketKind == .screenRecordings {
                bucketCounts[.screenRecordings] = max(result.count, screenRecordingIDs.count)
            } else {
                bucketCounts[bucket.bucketKind] = result.count
            }
            if bucket.bucketKind == .allMedia {
                baselineAllMediaFetch = result
            }
        }
    }

    private func fetchAllMediaBaseline() -> PHFetchResult<PHAsset> {
        let options = makeBaseFetchOptions(sortOrder: .newestFirst)
        options.predicate = NSPredicate(
            format: "mediaType == %d OR mediaType == %d",
            PHAssetMediaType.image.rawValue,
            PHAssetMediaType.video.rawValue
        )
        return PHAsset.fetchAssets(with: options)
    }

    // MARK: - Unified Lazy `PHFetchResult<PHAsset>` Resolution for Any `MediaBucket`

    private func makeBaseFetchOptions(sortOrder: SortOrder) -> PHFetchOptions {
        let options = PHFetchOptions()
        options.sortDescriptors = [
            NSSortDescriptor(key: "creationDate", ascending: sortOrder.isAscendingDate)
        ]
        options.includeHiddenAssets = false
        options.includeAllBurstAssets = false
        return options
    }

    private func combinePredicates(_ predicates: [NSPredicate?]) -> NSPredicate? {
        let active = predicates.compactMap { $0 }
        guard !active.isEmpty else { return nil }
        if active.count == 1 { return active[0] }
        return NSCompoundPredicate(andPredicateWithSubpredicates: active)
    }

    // MARK: - Lightweight Bucket Asset Registry & Instant Cache

    func registerAssetIDs(_ ids: [String], forBucketID bucketID: String) {
        registeredBucketAssetIDs[bucketID] = ids
        bucketDetailCache.removeValue(forKey: bucketID)
    }

    func registeredAssetIDs(forBucketID bucketID: String) -> [String]? {
        registeredBucketAssetIDs[bucketID]
    }

    func invalidateBucketDetailCache(for bucketID: String? = nil) {
        if let bucketID {
            bucketDetailCache.removeValue(forKey: bucketID)
        } else {
            bucketDetailCache.removeAll()
        }
    }

    /// Resolves ANY `MediaBucket` lazily into a `PHFetchResult<PHAsset>`.
    func fetchAssets(
        for bucket: MediaBucket,
        sortOrder: SortOrder = .newestFirst,
        timeFilter: TimeFilter = .allTime
    ) -> PHFetchResult<PHAsset> {
        let options = makeBaseFetchOptions(sortOrder: sortOrder)
        let datePredicate = timeFilter.makeDatePredicate()

        // Explicit registered asset-ID buckets (sub-folders, Places, Bloat Radar, Saved Junk snapshots)
        if let explicitIDs = registeredBucketAssetIDs[bucket.id] {
            guard !explicitIDs.isEmpty else {
                return PHAsset.fetchAssets(withLocalIdentifiers: [], options: options)
            }
            options.predicate = datePredicate
            return PHAsset.fetchAssets(withLocalIdentifiers: explicitIDs, options: options)
        }

        switch bucket.bucketKind {
        case .allMedia:
            let mediaPred = NSPredicate(
                format: "mediaType == %d OR mediaType == %d",
                PHAssetMediaType.image.rawValue,
                PHAssetMediaType.video.rawValue
            )
            options.predicate = combinePredicates([mediaPred, datePredicate])
            return PHAsset.fetchAssets(with: options)

        case .videos:
            options.predicate = datePredicate
            return PHAsset.fetchAssets(with: .video, options: options)

        case .photos:
            // Strictly non-screenshot still images so Videos, Photos, Screenshots, and Screen Recordings have zero overlap.
            let nonScreenshotPred = NSPredicate(
                format: "(mediaSubtype & %d) == 0",
                PHAssetMediaSubtype.photoScreenshot.rawValue
            )
            options.predicate = combinePredicates([nonScreenshotPred, datePredicate])
            return PHAsset.fetchAssets(with: .image, options: options)

        case .screenshots:
            let collections = PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: .smartAlbumScreenshots, options: nil)
            if let album = collections.firstObject {
                let smartOpts = makeBaseFetchOptions(sortOrder: sortOrder)
                smartOpts.predicate = datePredicate
                let res = PHAsset.fetchAssets(in: album, options: smartOpts)
                if res.count > 0 || PHAsset.fetchAssets(in: album, options: nil).count > 0 {
                    return res
                }
            }
            let fallbackPred = NSPredicate(format: "(mediaSubtype & %d) != 0", PHAssetMediaSubtype.photoScreenshot.rawValue)
            options.predicate = combinePredicates([fallbackPred, datePredicate])
            return PHAsset.fetchAssets(with: .image, options: options)

        case .screenRecordings:
            // Combine native smartAlbumScreenRecordings + RPReplay filename-indexed IDs so ZERO recordings are missed!
            var combinedIDs = screenRecordingIDs
            let smartCollections = PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: .smartAlbumScreenRecordings, options: nil)
            if let smartAlbum = smartCollections.firstObject {
                if combinedIDs.isEmpty {
                    options.predicate = datePredicate
                    return PHAsset.fetchAssets(in: smartAlbum, options: options)
                }
                let smartAssets = PHAsset.fetchAssets(in: smartAlbum, options: nil)
                smartAssets.enumerateObjects { asset, _, _ in
                    combinedIDs.insert(asset.localIdentifier)
                }
            }
            guard !combinedIDs.isEmpty else {
                return PHAsset.fetchAssets(withLocalIdentifiers: [], options: options)
            }
            options.predicate = datePredicate
            return PHAsset.fetchAssets(withLocalIdentifiers: Array(combinedIDs), options: options)

        case .rawPhotos, .livePhotos, .slomoVideos, .timelapses, .cinematic, .portraits, .panoramas, .bursts, .favorites:
            if let subtype = bucket.bucketKind.smartAlbumSubtype {
                let collections = PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: subtype, options: nil)
                if let smartAlbum = collections.firstObject {
                    options.predicate = datePredicate
                    return PHAsset.fetchAssets(in: smartAlbum, options: options)
                }
            }
            return PHAsset.fetchAssets(withLocalIdentifiers: [], options: options)

        case .year:
            guard let year = bucket.filterYear else {
                return PHAsset.fetchAssets(withLocalIdentifiers: [], options: options)
            }
            let yearPred = TimeFilter.year(year).makeDatePredicate()
            let mediaPred = NSPredicate(
                format: "mediaType == %d OR mediaType == %d",
                PHAssetMediaType.image.rawValue,
                PHAssetMediaType.video.rawValue
            )
            options.predicate = combinePredicates([mediaPred, yearPred, datePredicate])
            return PHAsset.fetchAssets(with: options)

        case .yearMonth:
            guard let year = bucket.filterYear, let month = bucket.filterMonth else {
                return PHAsset.fetchAssets(withLocalIdentifiers: [], options: options)
            }
            let ymPred = TimeFilter.yearMonth(year: year, month: month).makeDatePredicate()
            let mediaPred = NSPredicate(
                format: "mediaType == %d OR mediaType == %d",
                PHAssetMediaType.image.rawValue,
                PHAssetMediaType.video.rawValue
            )
            options.predicate = combinePredicates([mediaPred, ymPred, datePredicate])
            return PHAsset.fetchAssets(with: options)

        case .userAlbum:
            guard let albumID = bucket.albumIdentifier,
                  let album = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [albumID], options: nil).firstObject
            else {
                return PHAsset.fetchAssets(withLocalIdentifiers: [], options: options)
            }
            options.predicate = datePredicate
            return PHAsset.fetchAssets(in: album, options: options)

        case .heavyDay:
            guard let ts = bucket.heavyDayTimestamp else {
                return PHAsset.fetchAssets(withLocalIdentifiers: [], options: options)
            }
            let calendar = Calendar.current
            let dayStart = calendar.startOfDay(for: Date(timeIntervalSince1970: ts))
            let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart.addingTimeInterval(86_400)
            options.predicate = NSPredicate(
                format: "(mediaType == %d OR mediaType == %d) AND creationDate >= %@ AND creationDate < %@",
                PHAssetMediaType.image.rawValue,
                PHAssetMediaType.video.rawValue,
                dayStart as NSDate,
                dayEnd as NSDate
            )
            return PHAsset.fetchAssets(with: options)

        case .noGPSJunk, .place, .subFolder, .bloatRadar, .onThisDay:
            return PHAsset.fetchAssets(withLocalIdentifiers: [], options: options)
        }
    }

    // MARK: - Instant (<50 ms) Telemetry + Single-Pass Segregation Loader

    /// Computes telemetry AND all remaining loop-free breakdown dimensions in ONE single O(N) detached pass
    /// strictly over cached in-memory `AssetMetadataRecord`s (ZERO `PHAssetResource` disk calls!).
    /// Caches the snapshot by `bucket.id` so revisiting or switching filter pills is 0 ms instantaneous.
    func loadBucketDetailSnapshot(
        for bucket: MediaBucket,
        forceRefresh: Bool = false
    ) async -> BucketDetailSnapshot {
        if !forceRefresh, let cached = bucketDetailCache[bucket.id] {
            return cached
        }

        let metaSnapshot = metadataByID
        let reviewed = reviewedIDs(for: bucket)
        let compressedIDs = compressedOutputAssetIDs
        let deletedIDs = recentlyDeletedAssetIDs
        let screenRecSet = screenRecordingIDs
        let rawSet = rawAssetIDs
        let activeSettings = compressionSettings

        // Fast Path A: Already registered explicit IDs (sub-folders, Places, Bloat Radar, Saved Junk) -> ZERO PhotoKit calls!
        let registeredIDs = registeredBucketAssetIDs[bucket.id]

        // Fast Path B: Core & Year buckets when enriched metadata cache is 100% up-to-date -> ZERO PhotoKit calls!
        let canResolvePurelyFromRAM: Bool = {
            guard registeredIDs == nil, !metaSnapshot.isEmpty, !hasUnindexedLibraryChanges else { return false }
            let expectedTotal = bucketCounts[.allMedia] ?? 0
            // Require metadata cache to match at least 95% of library AND have zero unindexed insertions.
            guard expectedTotal > 0, metaSnapshot.count >= Int(Double(expectedTotal) * 0.95) else { return false }
            switch bucket.bucketKind {
            case .allMedia, .videos, .photos, .screenshots, .screenRecordings, .rawPhotos, .year, .yearMonth:
                return true
            default:
                return false
            }
        }()

        let fetchBox: SendableStoreFetchBox? = (registeredIDs == nil && !canResolvePurelyFromRAM)
            ? SendableStoreFetchBox(fetchResult: fetchAssets(for: bucket, sortOrder: .newestFirst, timeFilter: .allTime))
            : nil

        let snapshot: BucketDetailSnapshot = await Task.detached(priority: .userInitiated) {
            var ids: [String] = []
            var workingMeta = metaSnapshot

            if let registeredIDs {
                ids = registeredIDs.filter { !deletedIDs.contains($0) }
            } else if canResolvePurelyFromRAM {
                ids.reserveCapacity(min(metaSnapshot.count, 16_384))
                for (id, rec) in metaSnapshot {
                    if deletedIDs.contains(id) { continue }
                    let matches: Bool
                    switch bucket.bucketKind {
                    case .allMedia:
                        matches = rec.isVideo || rec.isPhoto
                    case .videos:
                        matches = rec.isVideo
                    case .photos:
                        matches = rec.isPhoto && !rec.isScreenshot
                    case .screenshots:
                        matches = rec.isPhoto && rec.isScreenshot
                    case .screenRecordings:
                        matches = rec.isScreenRecording || screenRecSet.contains(id)
                    case .rawPhotos:
                        matches = rec.isRAW || rawSet.contains(id)
                    case .year:
                        matches = (bucket.filterYear != nil) && (rec.creationYear == bucket.filterYear)
                    case .yearMonth:
                        matches = (bucket.filterYear != nil)
                            && (rec.creationYear == bucket.filterYear)
                            && (rec.creationMonth == bucket.filterMonth)
                    default:
                        matches = false
                    }
                    if matches {
                        ids.append(id)
                    }
                }
                // Keep newest-first order deterministically in RAM
                ids.sort { (metaSnapshot[$0]?.creationTimestamp ?? 0) > (metaSnapshot[$1]?.creationTimestamp ?? 0) }
            } else if let fetchBox {
                let total = fetchBox.fetchResult.count
                ids.reserveCapacity(total)
                let calendar = Calendar.current
                var idx = 0
                while idx < total {
                    let end = min(idx + 500, total)
                    autoreleasepool {
                        for i in idx..<end {
                            let asset = fetchBox.fetchResult.object(at: i)
                            let id = asset.localIdentifier
                            if deletedIDs.contains(id) { continue }
                            ids.append(id)
                            if workingMeta[id] == nil {
                                let created = asset.creationDate
                                let comps = created.map { calendar.dateComponents([.year, .month], from: $0) }
                                workingMeta[id] = AssetMetadataRecord(
                                    fileSizeBytes: 0,
                                    pixelWidth: asset.pixelWidth,
                                    pixelHeight: asset.pixelHeight,
                                    duration: asset.mediaType == .video ? asset.duration : 0,
                                    mediaTypeRaw: asset.mediaType.rawValue,
                                    mediaSubtypesRaw: asset.mediaSubtypes.rawValue,
                                    isScreenRecording: screenRecSet.contains(id),
                                    isRAW: rawSet.contains(id),
                                    isLivePhoto: asset.mediaSubtypes.contains(.photoLive),
                                    creationTimestamp: created?.timeIntervalSince1970,
                                    creationYear: comps?.year,
                                    creationMonth: comps?.month,
                                    hasLocation: asset.location != nil,
                                    nominalFPS: asset.mediaType == .video ? 30 : 0,
                                    isEnriched: false
                                )
                            }
                        }
                    }
                    idx = end
                }
            }

            var totalBytes: Int64 = 0
            var reclaimable: Int64 = 0
            var reviewedCount = 0
            var shrunkCount = 0
            var videoCount = 0
            var photoCount = 0
            var screenRecCount = 0

            for id in ids {
                if reviewed.contains(id) { reviewedCount += 1 }
                let isShrunk = compressedIDs.contains(id)
                if isShrunk { shrunkCount += 1 }
                if let rec = workingMeta[id] {
                    totalBytes += rec.fileSizeBytes
                    reclaimable += rec.estimatedReclaimableBytes(isAlreadyShrunk: isShrunk, settings: activeSettings)
                    if rec.isVideo {
                        videoCount += 1
                        if rec.isScreenRecording || screenRecSet.contains(id) {
                            screenRecCount += 1
                        }
                    } else {
                        photoCount += 1
                    }
                }
            }

            let telemetry = BucketTelemetry(
                totalItems: ids.count,
                totalBytes: totalBytes,
                estimatedReclaimableBytes: reclaimable,
                reviewedCount: reviewedCount,
                shrunkCount: shrunkCount,
                videoCount: videoCount,
                photoCount: photoCount,
                screenRecordingCount: screenRecCount
            )

            let segregation = BucketSegregator.computeAllDimensions(
                parentBucket: bucket,
                assetIDs: ids,
                metadataByID: workingMeta,
                reviewedIDs: reviewed,
                compressedOutputIDs: compressedIDs,
                hasVideos: videoCount > 0,
                hasPhotos: photoCount > 0,
                compressionSettings: activeSettings
            )

            return BucketDetailSnapshot(
                telemetry: telemetry,
                assetIDs: ids,
                segregation: segregation
            )
        }.value

        // Register all emitted sub-folders' asset IDs so opening ANY sub-folder takes ~2 ms!
        for folders in snapshot.segregation.foldersByDimension.values {
            for folder in folders {
                registeredBucketAssetIDs[folder.bucket.id] = folder.assetIDs
            }
        }
        bucketDetailCache[bucket.id] = snapshot
        return snapshot
    }

    func buildBucketTelemetry(for bucket: MediaBucket) async -> (telemetry: BucketTelemetry, assetIDs: [String]) {
        let snapshot = await loadBucketDetailSnapshot(for: bucket)
        return (snapshot.telemetry, snapshot.assetIDs)
    }

    /// Computes live Reclaimable Bloat Radar buckets for the Storage Command Center.
    func computeBloatRadarTargets() async -> [BloatRadarTarget] {
        let snapshot = metadataByID
        let compressedIDs = compressedOutputAssetIDs
        let trashedIDs = trashQueueSet
        let activeSettings = compressionSettings

        let computedTargets: [BloatRadarTarget] = await Task.detached(priority: .userInitiated) {
            var fourK60IDs: [String] = []; var fourK60Bytes: Int64 = 0; var fourK60Reclaim: Int64 = 0
            var screenRecIDs: [String] = []; var screenRecBytes: Int64 = 0; var screenRecReclaim: Int64 = 0
            var rawIDs: [String] = []; var rawBytes: Int64 = 0; var rawReclaim: Int64 = 0
            var pngShotIDs: [String] = []; var pngShotBytes: Int64 = 0; var pngShotReclaim: Int64 = 0

            for (id, rec) in snapshot {
                if compressedIDs.contains(id) || trashedIDs.contains(id) { continue }
                let reclaim = rec.estimatedReclaimableBytes(isAlreadyShrunk: false, settings: activeSettings)
                guard reclaim > 0 else { continue }

                if rec.isRAW {
                    rawIDs.append(id); rawBytes += rec.fileSizeBytes; rawReclaim += reclaim
                } else if rec.isScreenRecording {
                    screenRecIDs.append(id); screenRecBytes += rec.fileSizeBytes; screenRecReclaim += reclaim
                } else if rec.isVideo && rec.is4K {
                    fourK60IDs.append(id); fourK60Bytes += rec.fileSizeBytes; fourK60Reclaim += reclaim
                } else if rec.isPNG || rec.isScreenshot {
                    pngShotIDs.append(id); pngShotBytes += rec.fileSizeBytes; pngShotReclaim += reclaim
                }
            }

            var targets: [BloatRadarTarget] = []
            if !fourK60IDs.isEmpty {
                targets.append(BloatRadarTarget(
                    id: "bloat:4k",
                    title: L10n.pick("Heavy 4K Videos", ar: "فيديوهات 4K الضخمة"),
                    subtitle: L10n.pick(
                        "Shrink to 2K or 1080p while keeping smooth native FPS",
                        ar: "اضغطها إلى 2K أو 1080p مع الحفاظ على سلاسة الإطارات الأصلية"
                    ),
                    icon: "video.badge.waveform.fill",
                    accentHex: "#57DCFF",
                    itemCount: fourK60IDs.count,
                    totalBytes: fourK60Bytes,
                    estimatedReclaimableBytes: fourK60Reclaim,
                    assetIDs: fourK60IDs,
                    mediaScope: .videosOnly
                ))
            }
            if !screenRecIDs.isEmpty {
                targets.append(BloatRadarTarget(
                    id: "bloat:screenRecordings",
                    title: L10n.pick("Large Screen Recordings", ar: "تسجيلات الشاشة الضخمة"),
                    subtitle: L10n.pick(
                        "Smart HEVC cuts recording size sharply with crisp text",
                        ar: "ضغط HEVC الذكي يقلّل حجم التسجيل بشكل كبير مع وضوح النص"
                    ),
                    icon: "record.circle.fill",
                    accentHex: "#FF576B",
                    itemCount: screenRecIDs.count,
                    totalBytes: screenRecBytes,
                    estimatedReclaimableBytes: screenRecReclaim,
                    assetIDs: screenRecIDs,
                    mediaScope: .screenRecordingsOnly
                ))
            }
            if !rawIDs.isEmpty {
                targets.append(BloatRadarTarget(
                    id: "bloat:raw",
                    title: L10n.pick("Full-Size RAW / ProRAW", ar: "صور RAW / ProRAW بالحجم الكامل"),
                    subtitle: L10n.pick(
                        "Convert 65 MB RAW photos to sharp ~5 MB HEIC",
                        ar: "تحويل صور RAW من \(L10n.ltr("65 MB → ~5 MB")) بجودة HEIC عالية"
                    ),
                    icon: "camera.aperture",
                    accentHex: "#FFB83D",
                    itemCount: rawIDs.count,
                    totalBytes: rawBytes,
                    estimatedReclaimableBytes: rawReclaim,
                    assetIDs: rawIDs,
                    mediaScope: .photosOnly
                ))
            }
            if !pngShotIDs.isEmpty {
                targets.append(BloatRadarTarget(
                    id: "bloat:screenshots",
                    title: L10n.pick("Large PNGs & Screenshots", ar: "صور PNG ولقطات الشاشة الثقيلة"),
                    subtitle: L10n.pick(
                        "Convert heavy PNG captures to compact HEIC",
                        ar: "تحويل صور PNG الثقيلة إلى صيغة HEIC خفيفة وواضحة"
                    ),
                    icon: "camera.viewfinder",
                    accentHex: "#38E0B4",
                    itemCount: pngShotIDs.count,
                    totalBytes: pngShotBytes,
                    estimatedReclaimableBytes: pngShotReclaim,
                    assetIDs: pngShotIDs,
                    mediaScope: .photosOnly
                ))
            }
            return targets.sorted { $0.estimatedReclaimableBytes > $1.estimatedReclaimableBytes }
        }.value

        for target in computedTargets {
            registeredBucketAssetIDs[target.id] = target.assetIDs
        }
        return computedTargets
    }

    // MARK: - Time-Machine Index Builder (Works on Any Bucket)

    func buildTimeMachineIndex(for bucket: MediaBucket) async -> TimeMachineIndex {
        let allResult = fetchAssets(for: bucket, sortOrder: .newestFirst, timeFilter: .allTime)
        let reviewedSet = reviewedIDs(for: bucket)
        let box = SendableStoreFetchBox(fetchResult: allResult)

        let computed = await Task.detached(priority: .userInitiated) {
            let calendar = Calendar.current
            let now = Date()
            let nowComps = calendar.dateComponents([.year, .month, .day], from: now)
            let currentYear = nowComps.year ?? 0
            let currentMonth = nowComps.month ?? 0
            let currentDay = nowComps.day ?? 0
            let throwbackCutoff = calendar.date(byAdding: .year, value: -3, to: now) ?? now

            var monthBuckets: [Int: [Int: (total: Int, reviewed: Int)]] = [:]
            var allTime = 0
            var thisMonth = 0
            var onThisDay = 0
            var throwback = 0

            let total = box.fetchResult.count
            var idx = 0
            while idx < total {
                if Task.isCancelled { break }
                let end = min(idx + 500, total)
                autoreleasepool {
                    for i in idx..<end {
                        let asset = box.fetchResult.object(at: i)
                        allTime += 1
                        guard let date = asset.creationDate else { continue }
                        let comps = calendar.dateComponents([.year, .month, .day], from: date)
                        guard let year = comps.year, let month = comps.month else { continue }

                        if year == currentYear && month == currentMonth { thisMonth += 1 }
                        if year < currentYear && month == currentMonth && comps.day == currentDay { onThisDay += 1 }
                        if date < throwbackCutoff { throwback += 1 }

                        var yearMap = monthBuckets[year] ?? [:]
                        var entry = yearMap[month] ?? (0, 0)
                        entry.total += 1
                        if reviewedSet.contains(asset.localIdentifier) { entry.reviewed += 1 }
                        yearMap[month] = entry
                        monthBuckets[year] = yearMap
                    }
                }
                idx = end
            }

            let years = monthBuckets.keys.sorted(by: >).map { year -> TimeMachineYearStats in
                let monthsMap = monthBuckets[year] ?? [:]
                let monthStats = monthsMap.keys.sorted(by: >).map { month in
                    let counts = monthsMap[month] ?? (0, 0)
                    return TimeMachineMonthStats(year: year, month: month, totalCount: counts.total, reviewedCount: counts.reviewed)
                }
                return TimeMachineYearStats(
                    year: year,
                    totalCount: monthStats.reduce(0) { $0 + $1.totalCount },
                    reviewedCount: monthStats.reduce(0) { $0 + $1.reviewedCount },
                    months: monthStats
                )
            }
            return TimeMachineIndex(
                allTimeCount: allTime,
                thisMonthCount: thisMonth,
                onThisDayCount: onThisDay,
                throwbackCount: throwback,
                years: years
            )
        }.value

        return computed
    }

    // MARK: - Metadata & Size Cache Accessors

    func cachedMetadata(for assetID: String) -> AssetMetadataRecord? {
        metadataByID[assetID]
    }

    func allMetadataSnapshot() -> [String: AssetMetadataRecord] {
        metadataByID
    }

    func allCachedFileSizesSnapshot() -> [String: Int64] {
        var map: [String: Int64] = [:]
        map.reserveCapacity(metadataByID.count)
        for (id, rec) in metadataByID where rec.fileSizeBytes > 0 {
            map[id] = rec.fileSizeBytes
        }
        return map
    }

    func cachedFileSize(for assetID: String) -> Int64? {
        guard let bytes = metadataByID[assetID]?.fileSizeBytes, bytes > 0 else { return nil }
        return bytes
    }

    func isCompressedOutput(_ assetID: String) -> Bool {
        compressedOutputAssetIDs.contains(assetID)
    }

    func compressedOutputIDsSnapshot() -> Set<String> {
        compressedOutputAssetIDs
    }

    /// O(1) copy-on-write snapshot of known Screen Recording smart-album IDs (lets the batch engine
    /// decide on `@MainActor` whether a `PHAssetResource` filename probe is needed at all).
    func screenRecordingIDsSnapshot() -> Set<String> {
        screenRecordingIDs
    }

    func isScreenRecording(_ asset: PHAsset) -> Bool {
        if let rec = metadataByID[asset.localIdentifier], rec.isEnriched {
            return rec.isScreenRecording
        }
        return LibraryIndexEngine.isScreenRecordingAsset(asset, knownSmartAlbumIDs: screenRecordingIDs)
    }

    /// O(1) strictly cache/RAM-only Screen Recording lookup safe to call inside SwiftUI `body`
    /// and `@MainActor` swipe paths without ever touching `PHAssetResource.assetResources`.
    func isScreenRecordingCached(_ asset: PHAsset) -> Bool {
        let id = asset.localIdentifier
        if let rec = metadataByID[id], rec.isEnriched {
            return rec.isScreenRecording
        }
        return screenRecordingIDs.contains(id)
    }

    func resolveFileSize(for asset: PHAsset) async -> Int64 {
        let assetID = asset.localIdentifier
        if let cached = metadataByID[assetID]?.fileSizeBytes, cached > 0 {
            return cached
        }
        let box = SendableStoreAssetBox(asset: asset)
        let screenRecs = screenRecordingIDs
        let raws = rawAssetIDs
        let record = await Task.detached(priority: .utility) {
            LibraryIndexEngine.inspectAssetMetadata(
                box.asset,
                knownScreenRecordingIDs: screenRecs,
                knownRAWIDs: raws
            )
        }.value

        metadataByID[assetID] = record
        if record.isScreenRecording { screenRecordingIDs.insert(assetID) }
        if record.isRAW { rawAssetIDs.insert(assetID) }
        if record.fileSizeBytes > 0 && trashQueueSet.contains(assetID) {
            recomputeTrashQueueBytes()
        }
        Task {
            await indexEngine.mergeRecords([assetID: record])
        }
        return record.fileSizeBytes
    }

    func mergeComputedFileSizes(_ entries: [String: Int64]) {
        guard !entries.isEmpty else { return }
        var trashTouched = false
        for (id, bytes) in entries where bytes > 0 {
            if var existing = metadataByID[id] {
                existing.fileSizeBytes = bytes
                metadataByID[id] = existing
            } else {
                metadataByID[id] = AssetMetadataRecord(fileSizeBytes: bytes, isEnriched: false)
            }
            if trashQueueSet.contains(id) { trashTouched = true }
        }
        if trashTouched { recomputeTrashQueueBytes() }
        Task {
            await indexEngine.mergeSizes(entries)
        }
    }

    func cachedFileSizeEntryCount() async -> Int {
        await indexEngine.cachedCount()
    }

    func clearFileSizeCache() async {
        metadataByID.removeAll()
        await indexEngine.clearAll()
        recomputeTrashQueueBytes()
        await hydrateMissingTrashQueueSizes()
        startBackgroundLibraryIndex(force: true)
    }

    func cachedPlacesEntryCount() async -> Int {
        await placesCacheStore.count()
    }

    func clearPlacesCache() async {
        await placesCacheStore.clearAll()
    }

    func cachedVideoFPS(for assetID: String) -> Double? {
        if let cached = videoFPSMemoryCache[assetID], cached > 0 { return cached }
        if let metaFPS = metadataByID[assetID]?.nominalFPS, metaFPS > 0 { return metaFPS }
        return nil
    }

    func resolveVideoFPS(for asset: PHAsset) async -> Double? {
        guard asset.mediaType == .video else { return nil }
        let assetID = asset.localIdentifier
        if let cached = videoFPSMemoryCache[assetID] { return cached }

        let box = SendableStoreAssetBox(asset: asset)
        let fps: Double? = await withCheckedContinuation { continuation in
            let resumedLock = OSAllocatedUnfairLock(initialState: false)
            let resumeOnce: @Sendable (Double?) -> Void = { value in
                let shouldResume = resumedLock.withLock { alreadyResumed -> Bool in
                    if alreadyResumed { return false }
                    alreadyResumed = true
                    return true
                }
                guard shouldResume else { return }
                continuation.resume(returning: value)
            }

            let options = PHVideoRequestOptions()
            options.isNetworkAccessAllowed = false
            options.deliveryMode = .highQualityFormat
            options.version = .current

            PHImageManager.default().requestAVAsset(forVideo: box.asset, options: options) { avAsset, _, _ in
                guard let avAsset else {
                    resumeOnce(nil)
                    return
                }
                let avBox = SendableStoreAVBox(avAsset: avAsset)
                Task {
                    do {
                        let tracks = try await avBox.avAsset.loadTracks(withMediaType: .video)
                        if let track = tracks.first {
                            let nominal = Double(try await track.load(.nominalFrameRate))
                            resumeOnce((nominal.isFinite && nominal > 0) ? nominal : nil)
                            return
                        }
                    } catch {}
                    resumeOnce(nil)
                }
            }
        }

        if let fps, fps > 0 {
            videoFPSMemoryCache[assetID] = fps
            if var rec = metadataByID[assetID] {
                rec.nominalFPS = fps
                metadataByID[assetID] = rec
            }
            Task { await indexEngine.updateVideoFPS(fps, for: assetID) }
        }
        return fps
    }

    func cacheVideoTelemetry(for assetID: String, fps: Double?, isHEVC: Bool?, bitrateBps: Double?) {
        if let fps, fps > 0 {
            videoFPSMemoryCache[assetID] = fps
        }
        if var rec = metadataByID[assetID] {
            if let fps, fps > 0 { rec.nominalFPS = fps }
            if let isHEVC { rec.isVideoHEVC = isHEVC }
            if let bitrateBps, bitrateBps > 0 { rec.estimatedVideoBitrateBps = bitrateBps }
            metadataByID[assetID] = rec
        }
        Task {
            await indexEngine.updateVideoTelemetry(
                for: assetID,
                fps: fps,
                isHEVC: isHEVC,
                bitrateBps: bitrateBps
            )
        }
    }

    // MARK: - Bucket Progress, Sort & Swipe Mutations

    func count(for kind: MediaBucketKind) -> Int {
        bucketCounts[kind] ?? 0
    }

    func indexedBytes(for kind: MediaBucketKind) -> Int64 {
        bucketIndexedBytes[kind] ?? 0
    }

    func reclaimableBytes(for kind: MediaBucketKind) -> Int64 {
        bucketReclaimableBytes[kind] ?? 0
    }

    func reviewedCount(for bucket: MediaBucket, total: Int) -> Int {
        let raw = reviewedIDsByKey[bucket.progressKey]?.count ?? 0
        return min(raw, total)
    }

    func reviewedIDs(for bucket: MediaBucket) -> Set<String> {
        if bucket.bucketKind == .onThisDay {
            return bucket.isOnThisDayAllMode ? [] : allReviewedAssetIDsSnapshot()
        }
        return reviewedIDsByKey[bucket.progressKey] ?? []
    }

    /// Unified union of every persisted reviewed asset ID across all sections (zero duplicate storage).
    func allReviewedAssetIDsSnapshot() -> Set<String> {
        var combined = Set<String>()
        for set in reviewedIDsByKey.values {
            combined.formUnion(set)
        }
        return combined
    }

    /// Returns `true` if the asset has been marked reviewed in any persisted section.
    func isAssetReviewedAnywhere(_ assetID: String) -> Bool {
        for set in reviewedIDsByKey.values {
            if set.contains(assetID) { return true }
        }
        return false
    }

    func sortOrder(for bucket: MediaBucket) -> SortOrder {
        sortOrderByKey[bucket.progressKey] ?? bucket.bucketKind.defaultSortOrder
    }

    func setSortOrder(_ order: SortOrder, for bucket: MediaBucket) {
        let key = bucket.progressKey
        guard sortOrderByKey[key] != order else { return }
        sortOrderByKey[key] = order
        schedulePersistence()
    }

    func isExcludedFromDeck(assetID: String, bucket: MediaBucket) -> Bool {
        if trashQueueSet.contains(assetID) { return true }
        if bucket.bucketKind == .onThisDay {
            return bucket.isOnThisDayAllMode ? false : isAssetReviewedAnywhere(assetID)
        }
        if reviewedIDsByKey[bucket.progressKey]?.contains(assetID) == true { return true }
        return false
    }

    func recordSwipe(assetID: String, decision: SwipeDecision, in bucket: MediaBucket, asset: PHAsset? = nil) {
        if bucket.bucketKind == .onThisDay {
            // Reuse existing persisted reviewed sets cleanly so On This Day updates progress everywhere.
            for targetKey in sharedReviewedKeys(for: assetID, asset: asset) {
                var set = reviewedIDsByKey[targetKey] ?? []
                set.insert(assetID)
                reviewedIDsByKey[targetKey] = set
            }
        } else {
            let key = bucket.progressKey
            var set = reviewedIDsByKey[key] ?? []
            set.insert(assetID)
            reviewedIDsByKey[key] = set
        }
        reviewedRevision += 1

        if decision == .trash && !trashQueueSet.contains(assetID) {
            trashQueueSet.insert(assetID)
            trashQueueOrder.append(assetID)
            if let known = metadataByID[assetID]?.fileSizeBytes, known > 0 {
                if shrunkOriginalAssetIDs.contains(assetID) {
                    trashShrunkTotalBytes += known
                } else {
                    trashManualTotalBytes += known
                }
                trashQueueTotalBytes = trashManualTotalBytes + trashShrunkTotalBytes
            } else if let asset {
                Task { _ = await resolveFileSize(for: asset) }
            } else {
                Task { await hydrateMissingTrashQueueSizes() }
            }
        }
        schedulePersistence()
    }

    func revertSwipe(assetID: String, decision: SwipeDecision, in bucket: MediaBucket) {
        if bucket.bucketKind == .onThisDay {
            for key in Array(reviewedIDsByKey.keys) {
                if var set = reviewedIDsByKey[key], set.remove(assetID) != nil {
                    reviewedIDsByKey[key] = set
                }
            }
        } else {
            let key = bucket.progressKey
            var set = reviewedIDsByKey[key] ?? []
            set.remove(assetID)
            reviewedIDsByKey[key] = set
        }
        reviewedRevision += 1
        if decision == .trash {
            removeFromTrashQueue(assetID: assetID, persist: false)
        }
        schedulePersistence()
    }

    func resetProgress(for bucket: MediaBucket) {
        if bucket.bucketKind == .onThisDay {
            // Never wipe the user's global library progress — only unmark items scoped to this On This Day bucket.
            if let scopedIDs = registeredBucketAssetIDs[bucket.id], !scopedIDs.isEmpty {
                let targetSet = Set(scopedIDs)
                for key in Array(reviewedIDsByKey.keys) {
                    if var set = reviewedIDsByKey[key], !set.isEmpty {
                        set.subtract(targetSet)
                        reviewedIDsByKey[key] = set
                    }
                }
            }
        } else {
            reviewedIDsByKey[bucket.progressKey] = []
        }
        reviewedRevision += 1
        schedulePersistence()
    }

    private func sharedReviewedKeys(for assetID: String, asset: PHAsset?) -> [String] {
        var keys: [String] = [MediaBucket.allMediaBucket.progressKey]
        if let meta = metadataByID[assetID], meta.isEnriched {
            if meta.isScreenRecording {
                keys.append(MediaBucket.screenRecordingsBucket.progressKey)
                keys.append(MediaBucket.videosBucket.progressKey)
            } else if meta.isVideo {
                keys.append(MediaBucket.videosBucket.progressKey)
            } else if meta.isScreenshot {
                keys.append(MediaBucket.screenshotsBucket.progressKey)
            } else if meta.isPhoto {
                keys.append(MediaBucket.photosBucket.progressKey)
            }
            if let year = meta.creationYear {
                keys.append("year:\(String(year))")
            }
        } else if let asset {
            if asset.mediaType == .video {
                keys.append(MediaBucket.videosBucket.progressKey)
                if isScreenRecordingCached(asset) {
                    keys.append(MediaBucket.screenRecordingsBucket.progressKey)
                }
            } else if asset.mediaType == .image {
                if asset.mediaSubtypes.contains(.photoScreenshot) {
                    keys.append(MediaBucket.screenshotsBucket.progressKey)
                } else {
                    keys.append(MediaBucket.photosBucket.progressKey)
                }
            }
            if let date = asset.creationDate {
                let year = Calendar.current.component(.year, from: date)
                keys.append("year:\(String(year))")
            }
        }
        return keys
    }

    // MARK: - Trash Queue & Native Batch Deletion (Zero Double-Counting!)

    func isShrunkOriginal(_ assetID: String) -> Bool {
        shrunkOriginalAssetIDs.contains(assetID)
    }

    func queuedTrashAssetIDs(for tab: TrashFilterTab) -> [String] {
        switch tab {
        case .all:
            return trashQueueOrder
        case .manual:
            return trashQueueOrder.filter { !shrunkOriginalAssetIDs.contains($0) }
        case .shrunk:
            return trashQueueOrder.filter { shrunkOriginalAssetIDs.contains($0) }
        }
    }

    func trashQueueBytes(for tab: TrashFilterTab) -> Int64 {
        switch tab {
        case .all: return trashQueueTotalBytes
        case .manual: return trashManualTotalBytes
        case .shrunk: return trashShrunkTotalBytes
        }
    }

    func cachedTotalBytes(for assets: [PHAsset]) -> Int64 {
        var total: Int64 = 0
        for asset in assets {
            if let size = metadataByID[asset.localIdentifier]?.fileSizeBytes, size > 0 {
                total += size
            }
        }
        return total
    }

    func queueAssetsForTrash(_ assetIDs: [String], deferPersistenceIfBatchRunning: Bool = false) {
        var addedAny = false
        var addedManualBytes: Int64 = 0
        var addedShrunkBytes: Int64 = 0
        var hasUnknownSize = false

        for id in assetIDs where !trashQueueSet.contains(id) {
            trashQueueSet.insert(id)
            trashQueueOrder.append(id)
            addedAny = true
            if let size = metadataByID[id]?.fileSizeBytes, size > 0 {
                if shrunkOriginalAssetIDs.contains(id) {
                    addedShrunkBytes += size
                } else {
                    addedManualBytes += size
                }
            } else {
                hasUnknownSize = true
            }
        }
        guard addedAny else { return }
        trashManualTotalBytes += addedManualBytes
        trashShrunkTotalBytes += addedShrunkBytes
        trashQueueTotalBytes = trashManualTotalBytes + trashShrunkTotalBytes

        if deferPersistenceIfBatchRunning && isBatchRunning {
            batchDirtyPersistenceCounter += 1
            if batchDirtyPersistenceCounter >= 10 {
                batchDirtyPersistenceCounter = 0
                schedulePersistence()
            }
        } else {
            flushPersistenceSoon()
            if hasUnknownSize {
                Task { await hydrateMissingTrashQueueSizes() }
            }
        }
    }

    func removeFromTrashQueue(assetID: String, persist: Bool = true) {
        guard trashQueueSet.remove(assetID) != nil else { return }
        trashQueueOrder.removeAll { $0 == assetID }
        recomputeTrashQueueBytes()
        if persist { flushPersistenceSoon() }
    }

    func removeFromTrashQueue(assetIDs: [String], persist: Bool = true) {
        let removalSet = Set(assetIDs)
        guard !removalSet.isEmpty else { return }
        let beforeCount = trashQueueSet.count
        trashQueueSet.subtract(removalSet)
        guard trashQueueSet.count != beforeCount else { return }
        trashQueueOrder.removeAll { removalSet.contains($0) }
        recomputeTrashQueueBytes()
        if persist { flushPersistenceSoon() }
    }

    func clearTrashQueue() {
        guard !trashQueueOrder.isEmpty else { return }
        trashQueueOrder.removeAll()
        trashQueueSet.removeAll()
        trashManualTotalBytes = 0
        trashShrunkTotalBytes = 0
        trashQueueTotalBytes = 0
        flushPersistenceSoon()
    }

    func fetchQueuedTrashAssets() -> [PHAsset] {
        guard !trashQueueOrder.isEmpty else { return [] }
        let fetchResult = PHAsset.fetchAssets(withLocalIdentifiers: trashQueueOrder, options: nil)
        var byID: [String: PHAsset] = [:]
        byID.reserveCapacity(fetchResult.count)
        fetchResult.enumerateObjects { asset, _, _ in
            byID[asset.localIdentifier] = asset
        }
        return trashQueueOrder.compactMap { byID[$0] }
    }

    func deleteQueuedTrashAssets() async -> BatchDeletionOutcome {
        await deleteQueuedTrashAssets(for: .all)
    }

    func deleteQueuedTrashAssets(for tab: TrashFilterTab) async -> BatchDeletionOutcome {
        let targetIDs = queuedTrashAssetIDs(for: tab)
        let title: String
        switch tab {
        case .all:
            title = "Trash Queue Flush"
        case .manual:
            title = "Manual Trash Delete"
        case .shrunk:
            title = "Flush Shrunk Originals"
        }
        return await deleteAssetsByIdentifiers(
            targetIDs,
            removeAllRequestedFromQueue: true,
            ledgerTitle: title
        )
    }

    func deleteSpecificAssets(
        _ assetIDs: [String],
        ledgerTitle: String = "Batch Delete"
    ) async -> BatchDeletionOutcome {
        await deleteAssetsByIdentifiers(
            assetIDs,
            removeAllRequestedFromQueue: false,
            ledgerTitle: ledgerTitle
        )
    }

    private func deleteAssetsByIdentifiers(
        _ targetIDs: [String],
        removeAllRequestedFromQueue: Bool,
        ledgerTitle: String
    ) async -> BatchDeletionOutcome {
        guard !isPerformingDeletion else { return .cancelled }
        guard !targetIDs.isEmpty else { return .nothingToDelete }

        let assetsToDelete = PHAsset.fetchAssets(withLocalIdentifiers: targetIDs, options: nil)
        let deletableCount = assetsToDelete.count

        guard deletableCount > 0 else {
            if removeAllRequestedFromQueue {
                purgeIDsFromAllState(Set(targetIDs))
                await flushPersistenceImmediately()
                refreshQuickBucketCounts()
                libraryChangeRevision += 1
            }
            return .nothingToDelete
        }

        isPerformingDeletion = true
        defer { isPerformingDeletion = false }

        let metaSnapshot = metadataByID
        let shrunkSnapshot = shrunkOriginalAssetIDs
        let screenRecSet = screenRecordingIDs
        let box = SendableStoreFetchBox(fetchResult: assetsToDelete)

        let breakdown: (
            totalDiskBytes: Int64,
            nonShrunkBytes: Int64,
            shrunkCount: Int,
            categoryBytes: [StorageCategory: Int64]
        ) = await Task.detached(priority: .userInitiated) {
            var totalDisk: Int64 = 0
            var nonShrunk: Int64 = 0
            var shrunkOriginals = 0
            var byCategory: [StorageCategory: Int64] = [:]

            box.fetchResult.enumerateObjects { asset, _, _ in
                let id = asset.localIdentifier
                let cached = metaSnapshot[id]
                let itemBytes: Int64
                if let b = cached?.fileSizeBytes, b > 0 {
                    itemBytes = b
                } else {
                    itemBytes = LibraryIndexEngine.computeAssetByteSize(asset)
                }
                totalDisk += max(0, itemBytes)

                if shrunkSnapshot.contains(id) {
                    shrunkOriginals += 1
                } else {
                    nonShrunk += max(0, itemBytes)
                    let cat: StorageCategory
                    if let cached, cached.isEnriched {
                        cat = cached.storageCategory
                    } else if LibraryIndexEngine.isScreenRecordingAsset(asset, knownSmartAlbumIDs: screenRecSet) {
                        cat = .screenRecordings
                    } else if asset.mediaType == .video {
                        cat = .videos
                    } else if asset.mediaSubtypes.contains(.photoScreenshot) {
                        cat = .screenshots
                    } else {
                        cat = .photosAndRAW
                    }
                    byCategory[cat, default: 0] += max(0, itemBytes)
                }
            }
            return (totalDisk, nonShrunk, shrunkOriginals, byCategory)
        }.value

        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.deleteAssets(assetsToDelete)
            }

            let deletedSet = Set(targetIDs)
            recentlyDeletedAssetIDs.formUnion(deletedSet)
            purgeIDsFromAllState(deletedSet)
            for id in deletedSet {
                metadataByID.removeValue(forKey: id)
            }
            Task { await indexEngine.removeRecords(for: deletedSet) }

            // STRICT ZERO DOUBLE-COUNTING: add ONLY non-shrunk items to Verified Exact counters!
            let nonShrunkCount = max(0, deletableCount - breakdown.shrunkCount)
            verifiedDeletedBytes += max(0, breakdown.nonShrunkBytes)
            verifiedItemsCleaned += nonShrunkCount
            for (cat, bytes) in breakdown.categoryBytes where bytes > 0 {
                verifiedSavingsByCategory[cat, default: 0] += bytes
            }

            if breakdown.nonShrunkBytes > 0 && nonShrunkCount > 0 {
                let dominantCategory = breakdown.categoryBytes.max(by: { $0.value < $1.value })?.key ?? .photosAndRAW
                appendLedgerEntry(
                    CleanupLedgerEntry(
                        title: ledgerTitle,
                        category: dominantCategory,
                        itemCount: nonShrunkCount,
                        beforeBytes: breakdown.nonShrunkBytes,
                        afterBytes: 0,
                        netSavedBytes: breakdown.nonShrunkBytes,
                        kind: .delete
                    )
                )
            }

            await flushPersistenceImmediately()
            refreshQuickBucketCounts()
            libraryChangeRevision += 1

            let sizeDetail = breakdown.totalDiskBytes > 0 ? " (\(ByteSizeFormatter.format(breakdown.totalDiskBytes)))" : ""
            showDeletionBanner(
                L10n.pick(
                    "Deleted \(L10n.countItems(deletableCount))\(sizeDetail) — Moved to Recently Deleted. Empty Recently Deleted in Apple Photos to reclaim space immediately.",
                    ar: "تم حذف \(L10n.countItems(deletableCount))\(sizeDetail) ونقلها إلى «المحذوفة مؤخراً». أفرغ «المحذوفة مؤخراً» في تطبيق الصور لاستعادة المساحة فوراً."
                )
            )
            HapticsManager.shared.deletionSucceeded()
            return .deleted(
                count: deletableCount,
                bytesFreed: breakdown.totalDiskBytes,
                netAddedBytes: breakdown.nonShrunkBytes,
                shrunkOriginalsCleared: breakdown.shrunkCount
            )
        } catch {
            if isUserCancelledError(error) { return .cancelled }
            HapticsManager.shared.deletionFailed()
            return .failed(error.localizedDescription)
        }
    }

    private func isUserCancelledError(_ error: Error) -> Bool {
        if let phError = error as? PHPhotosError, phError.code == .userCancelled { return true }
        let nsError = error as NSError
        return nsError.domain == PHPhotosError.errorDomain
            && nsError.code == PHPhotosError.Code.userCancelled.rawValue
    }

    // MARK: - Verified Exact Storage Ledger Mutations

    /// Records net savings for a single compressed photo/video, marks `originalAssetID` in
    /// `shrunkOriginalAssetIDs` (preventing double-counting on Trash delete), and records
    /// `createdAssetID` in `compressedOutputAssetIDs` (so future waves skip it automatically).
    func recordCompressionSaved(
        originalAssetID: String,
        createdAssetID: String? = nil,
        category: StorageCategory,
        originalBytes: Int64,
        compressedBytes: Int64,
        recordLedgerNow: Bool = true,
        ledgerTitle: String? = nil,
        deferPersistenceIfBatchRunning: Bool = false
    ) {
        let netSaved = max(0, originalBytes - compressedBytes)
        var recordedNewOutputID = false
        if let createdAssetID, !createdAssetID.isEmpty {
            hasUnindexedLibraryChanges = true
            if compressionSettings.recordCompressedIDs {
                compressedOutputAssetIDs.insert(createdAssetID)
                recordedNewOutputID = true
            }
        }

        if netSaved > 0 {
            verifiedShrunkNetBytes += netSaved
            verifiedItemsCleaned += 1
            verifiedSavingsByCategory[category, default: 0] += netSaved
            let insertedShrunk = shrunkOriginalAssetIDs.insert(originalAssetID).inserted
            if insertedShrunk {
                shrunkOriginalsRevision += 1
                if trashQueueSet.contains(originalAssetID) {
                    recomputeTrashQueueBytes()
                }
            }

            if recordLedgerNow {
                appendLedgerEntry(
                    CleanupLedgerEntry(
                        title: ledgerTitle ?? "Shrink \(category.title)",
                        category: category,
                        itemCount: 1,
                        beforeBytes: originalBytes,
                        afterBytes: compressedBytes,
                        netSavedBytes: netSaved,
                        kind: .shrink
                    )
                )
            }
        }

        guard netSaved > 0 || recordedNewOutputID else { return }

        if deferPersistenceIfBatchRunning && isBatchRunning {
            batchDirtyPersistenceCounter += 1
            if batchDirtyPersistenceCounter >= 10 {
                batchDirtyPersistenceCounter = 0
                schedulePersistence()
            }
        } else {
            schedulePersistence()
        }
    }

    /// Appends a single consolidated Cleanup History Ledger row when a Wave or Batch Shrink finishes.
    func recordBatchWaveLedgerEntry(
        title: String,
        category: StorageCategory,
        itemCount: Int,
        beforeBytes: Int64,
        afterBytes: Int64
    ) {
        let netSaved = max(0, beforeBytes - afterBytes)
        guard itemCount > 0 && netSaved > 0 else { return }
        appendLedgerEntry(
            CleanupLedgerEntry(
                title: title,
                category: category,
                itemCount: itemCount,
                beforeBytes: beforeBytes,
                afterBytes: afterBytes,
                netSavedBytes: netSaved,
                kind: .shrink
            )
        )
        schedulePersistence()
    }

    func recordFilesCleanerDeletion(count: Int, bytesFreed: Int64) {
        guard count > 0 else { return }
        let safeBytes = max(0, bytesFreed)
        verifiedDeletedBytes += safeBytes
        verifiedItemsCleaned += count
        verifiedSavingsByCategory[.files, default: 0] += safeBytes
        appendLedgerEntry(
            CleanupLedgerEntry(
                title: "Files Cleaner",
                category: .files,
                itemCount: count,
                beforeBytes: safeBytes,
                afterBytes: 0,
                netSavedBytes: safeBytes,
                kind: .delete
            )
        )
        schedulePersistence()
    }

    func resetVerifiedStorageStats() {
        verifiedDeletedBytes = 0
        verifiedShrunkNetBytes = 0
        verifiedItemsCleaned = 0
        verifiedSavingsByCategory.removeAll()
        cleanupLedger.removeAll()
        Task { await flushPersistenceImmediately() }
    }

    private func appendLedgerEntry(_ entry: CleanupLedgerEntry) {
        cleanupLedger.insert(entry, at: 0)
        if cleanupLedger.count > 250 {
            cleanupLedger.removeLast(cleanupLedger.count - 250)
        }
    }

    // MARK: - Saved Folder Bookmarks (Files Cleaner)

    func addFolderBookmark(_ bookmark: SavedFolderBookmark) {
        savedFolderBookmarks.removeAll { $0.name == bookmark.name && $0.bookmarkData == bookmark.bookmarkData }
        savedFolderBookmarks.insert(bookmark, at: 0)
        schedulePersistence()
    }

    func updateFolderBookmark(_ bookmark: SavedFolderBookmark) {
        if let idx = savedFolderBookmarks.firstIndex(where: { $0.id == bookmark.id }) {
            savedFolderBookmarks[idx] = bookmark
            schedulePersistence()
        }
    }

    func removeFolderBookmark(id: UUID) {
        savedFolderBookmarks.removeAll { $0.id == id }
        schedulePersistence()
    }

    // MARK: - Global "Keep Safe" Protected Whitelist

    /// Marks assets as globally protected so Smart Clutter Radars never suggest them for deletion.
    /// Also removes any protected ID from `trashQueue` if present to uphold the safety lock.
    func markAssetsProtected<S: Sequence>(_ ids: S) where S.Element == String {
        var addedAny = false
        var toUnqueue: [String] = []
        for id in ids where !id.isEmpty {
            if protectedAssetIDs.insert(id).inserted {
                addedAny = true
            }
            if trashQueueSet.contains(id) {
                toUnqueue.append(id)
            }
        }
        if !toUnqueue.isEmpty {
            removeFromTrashQueue(assetIDs: toUnqueue, persist: false)
            addedAny = true
        }
        guard addedAny else { return }
        flushPersistenceSoon()
    }

    /// Removes assets from the global Keep Safe whitelist so Radars can inspect them again.
    func unprotectAssets<S: Sequence>(_ ids: S) where S.Element == String {
        let beforeCount = protectedAssetIDs.count
        for id in ids {
            protectedAssetIDs.remove(id)
        }
        guard protectedAssetIDs.count != beforeCount else { return }
        flushPersistenceSoon()
    }

    /// Returns `true` if the asset is locked via Apple Photos Favorite OR the global Keep Safe whitelist.
    func isProtectedOrFavorite(_ asset: PHAsset) -> Bool {
        asset.isFavorite || protectedAssetIDs.contains(asset.localIdentifier)
    }

    /// Returns `true` if the asset ID is explicitly stored in `protectedAssetIDs`.
    func isProtectedAssetID(_ assetID: String) -> Bool {
        protectedAssetIDs.contains(assetID)
    }

    /// Immutable snapshot of every asset ID that MUST be excluded from every Radar scan
    /// (`protectedAssetIDs ∪ trashQueueSet ∪ recentlyDeletedAssetIDs`).
    func radarExcludedAssetIDsSnapshot() -> Set<String> {
        protectedAssetIDs.union(trashQueueSet).union(recentlyDeletedAssetIDs)
    }

    /// Fetches `PHAsset` objects for all currently protected IDs (sorted newest first).
    func fetchProtectedAssets() -> [PHAsset] {
        guard !protectedAssetIDs.isEmpty else { return [] }
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        let result = PHAsset.fetchAssets(withLocalIdentifiers: Array(protectedAssetIDs), options: options)
        var assets: [PHAsset] = []
        assets.reserveCapacity(result.count)
        result.enumerateObjects { asset, _, _ in
            assets.append(asset)
        }
        return assets
    }

    // MARK: - Banners

    func showDeletionBanner(_ message: String) {
        deletionBannerMessage = message
        bannerDismissTask?.cancel()
        bannerDismissTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: 6_000_000_000)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self?.deletionBannerMessage = nil
        }
    }

    func dismissDeletionBanner() {
        bannerDismissTask?.cancel()
        bannerDismissTask = nil
        deletionBannerMessage = nil
    }

    // MARK: - Persistence & Pruning

    func flushPersistenceImmediately() async {
        persistenceGeneration &+= 1
        let gen = persistenceGeneration
        let state = snapshotState()
        await persistenceStore.saveImmediately(state, generation: gen)
        await indexEngine.saveImmediately()
    }

    /// Guaranteed background-task-protected flush invoked on `scenePhase == .inactive` / `.background`
    /// so iOS cannot suspend the app mid-write and drop user progress, Trash edits, or Keep Safe items.
    func flushPersistenceForBackgroundTransition() {
        persistenceGeneration &+= 1
        let gen = persistenceGeneration
        let state = snapshotState()
        let taskLock = OSAllocatedUnfairLock<UIBackgroundTaskIdentifier>(initialState: .invalid)
        let endOnce: @Sendable () -> Void = {
            let idToEnd = taskLock.withLock { current -> UIBackgroundTaskIdentifier in
                let id = current
                current = .invalid
                return id
            }
            guard idToEnd != .invalid else { return }
            Task { @MainActor in
                UIApplication.shared.endBackgroundTask(idToEnd)
            }
        }
        let startedID = UIApplication.shared.beginBackgroundTask(withName: "SwipeCleanPersistenceFlush") {
            endOnce()
        }
        taskLock.withLock { $0 = startedID }
        Task {
            defer { endOnce() }
            await persistenceStore.saveImmediately(state, generation: gen)
            await indexEngine.saveImmediately()
        }
    }

    /// Immediate off-main-actor atomic write for critical user edits (Trash Queue edits, Protect toggles)
    /// without waiting for the 300ms swipe debounce timer.
    private func flushPersistenceSoon() {
        persistenceGeneration &+= 1
        let gen = persistenceGeneration
        let state = snapshotState()
        Task { await persistenceStore.saveImmediately(state, generation: gen) }
    }

    private func schedulePersistence() {
        persistenceGeneration &+= 1
        let gen = persistenceGeneration
        let state = snapshotState()
        Task { await persistenceStore.scheduleSave(state, generation: gen) }
    }

    private func snapshotState() -> PersistedState {
        var reviewedDict: [String: [String]] = [:]
        for (key, ids) in reviewedIDsByKey where !ids.isEmpty {
            reviewedDict[key] = Array(ids)
        }
        var catDict: [String: Int64] = [:]
        for (cat, bytes) in verifiedSavingsByCategory where bytes > 0 {
            catDict[cat.rawValue] = bytes
        }
        return PersistedState(
            schemaVersion: PersistedState.currentSchemaVersion,
            reviewedBySection: reviewedDict,
            trashQueue: trashQueueOrder,
            sortOrderBySection: sortOrderByKey,
            shrunkOriginalAssetIDs: Array(shrunkOriginalAssetIDs),
            compressedOutputAssetIDs: Array(compressedOutputAssetIDs),
            savedFolderBookmarks: savedFolderBookmarks,
            isVideoMuted: isVideoMuted,
            legacyArchive: legacyArchive,
            verifiedDeletedBytes: verifiedDeletedBytes,
            verifiedShrunkNetBytes: verifiedShrunkNetBytes,
            verifiedItemsCleaned: verifiedItemsCleaned,
            verifiedSavingsByCategory: catDict,
            cleanupLedger: cleanupLedger,
            footprintSnapshots: footprintSnapshots,
            compressionSettings: compressionSettings,
            protectedAssetIDs: Array(protectedAssetIDs).sorted()
        )
    }

    private func applyLoadedState(_ state: PersistedState) {
        var mergedReviewed: [String: Set<String>] = [:]
        for (key, ids) in state.reviewedBySection {
            mergedReviewed[key] = Set(ids)
        }
        reviewedIDsByKey = mergedReviewed
        reviewedRevision += 1
        sortOrderByKey = state.sortOrderBySection

        var seen = Set<String>()
        var ordered: [String] = []
        for id in state.trashQueue where seen.insert(id).inserted {
            ordered.append(id)
        }
        trashQueueOrder = ordered
        trashQueueSet = seen

        legacyArchive = state.legacyArchive
        verifiedDeletedBytes = state.verifiedDeletedBytes
        verifiedShrunkNetBytes = state.verifiedShrunkNetBytes
        verifiedItemsCleaned = state.verifiedItemsCleaned

        var parsedCats: [StorageCategory: Int64] = [:]
        for (raw, bytes) in state.verifiedSavingsByCategory {
            if let cat = StorageCategory(rawValue: raw), bytes > 0 {
                parsedCats[cat] = bytes
            }
        }
        verifiedSavingsByCategory = parsedCats

        shrunkOriginalAssetIDs = Set(state.shrunkOriginalAssetIDs)
        shrunkOriginalsRevision += 1
        compressedOutputAssetIDs = Set(state.compressedOutputAssetIDs)
        cleanupLedger = state.cleanupLedger
        footprintSnapshots = state.footprintSnapshots
        compressionSettings = state.compressionSettings
        savedFolderBookmarks = state.savedFolderBookmarks
        protectedAssetIDs = Set(state.protectedAssetIDs)

        isVideoMuted = state.isVideoMuted
        UserDefaults.standard.set(state.isVideoMuted, forKey: Self.videoMutedDefaultsKey)
    }

    private func recomputeTrashQueueBytes() {
        var manualTotal: Int64 = 0
        var shrunkTotal: Int64 = 0
        for id in trashQueueOrder {
            if let size = metadataByID[id]?.fileSizeBytes, size > 0 {
                if shrunkOriginalAssetIDs.contains(id) {
                    shrunkTotal += size
                } else {
                    manualTotal += size
                }
            }
        }
        trashManualTotalBytes = manualTotal
        trashShrunkTotalBytes = shrunkTotal
        trashQueueTotalBytes = manualTotal + shrunkTotal
    }

    private func hydrateMissingTrashQueueSizes() async {
        let missingIDs = trashQueueOrder.filter { (metadataByID[$0]?.fileSizeBytes ?? 0) <= 0 }
        guard !missingIDs.isEmpty else {
            recomputeTrashQueueBytes()
            return
        }
        let computed: [String: Int64] = await Task.detached(priority: .utility) {
            var results: [String: Int64] = [:]
            let fetched = PHAsset.fetchAssets(withLocalIdentifiers: missingIDs, options: nil)
            fetched.enumerateObjects { asset, _, _ in
                let bytes = LibraryIndexEngine.computeAssetByteSize(asset)
                if bytes > 0 { results[asset.localIdentifier] = bytes }
            }
            return results
        }.value

        if !computed.isEmpty { mergeComputedFileSizes(computed) }
        recomputeTrashQueueBytes()
    }

    private func purgeIDsFromAllState(_ removedIDs: Set<String>) {
        guard !removedIDs.isEmpty else { return }
        trashQueueSet.subtract(removedIDs)
        trashQueueOrder.removeAll { removedIDs.contains($0) }
        let beforeShrunkCount = shrunkOriginalAssetIDs.count
        shrunkOriginalAssetIDs.subtract(removedIDs)
        if shrunkOriginalAssetIDs.count != beforeShrunkCount {
            shrunkOriginalsRevision += 1
        }
        compressedOutputAssetIDs.subtract(removedIDs)
        protectedAssetIDs.subtract(removedIDs)
        recomputeTrashQueueBytes()

        for key in Array(reviewedIDsByKey.keys) {
            if var set = reviewedIDsByKey[key], !set.isEmpty {
                set.subtract(removedIDs)
                reviewedIDsByKey[key] = set
            }
        }
        reviewedRevision += 1
    }

    private func pruneExternallyDeletedIDsIfAuthorized() async {
        guard authorizationStatus == .authorized else { return }
        var allTrackedIDs = trashQueueSet
        allTrackedIDs.formUnion(shrunkOriginalAssetIDs)
        allTrackedIDs.formUnion(compressedOutputAssetIDs)
        allTrackedIDs.formUnion(protectedAssetIDs)
        for set in reviewedIDsByKey.values { allTrackedIDs.formUnion(set) }
        guard !allTrackedIDs.isEmpty else { return }

        let idsToCheck = Array(allTrackedIDs)
        let survivingIDs: Set<String> = await Task.detached(priority: .utility) {
            var existing = Set<String>()
            let chunkSize = 2_000
            var start = 0
            while start < idsToCheck.count {
                let end = min(start + chunkSize, idsToCheck.count)
                let slice = Array(idsToCheck[start..<end])
                let result = PHAsset.fetchAssets(withLocalIdentifiers: slice, options: nil)
                result.enumerateObjects { asset, _, _ in
                    existing.insert(asset.localIdentifier)
                }
                start = end
            }
            return existing
        }.value

        let staleIDs = allTrackedIDs.subtracting(survivingIDs)
        guard !staleIDs.isEmpty else { return }
        purgeIDsFromAllState(staleIDs)
        schedulePersistence()
    }
}
