import AVFoundation
import Foundation
import Observation
import Photos
import UIKit

/// Result of attempting a single native PhotoKit batch deletion.
enum BatchDeletionOutcome: Sendable {
    case deleted(count: Int, bytesFreed: Int64)
    case cancelled
    case nothingToDelete
    case failed(String)
}

/// Read-only Sendable handoff wrapper for `PHFetchResult` background scans.
private struct SendableFetchBox: @unchecked Sendable {
    let fetchResult: PHFetchResult<PHAsset>
}

/// Read-only Sendable handoff wrapper for a single `PHAsset` metadata lookup.
private struct SendableAssetBox: @unchecked Sendable {
    let asset: PHAsset
}

/// One-way Sendable handoff wrapper for `PHChange` notifications delivered on PhotoKit's callback queue.
private struct SendableChangeBox: @unchecked Sendable {
    let change: PHChange
}

/// Bridge object conforming to `PHPhotoLibraryChangeObserver` without requiring
/// `PhotoLibraryStore` itself to inherit from `NSObject`.
private final class LibraryChangeObserverBridge: NSObject, PHPhotoLibraryChangeObserver {
    private let onLibraryChange: @Sendable (SendableChangeBox) -> Void

    init(onLibraryChange: @escaping @Sendable (SendableChangeBox) -> Void) {
        self.onLibraryChange = onLibraryChange
        super.init()
    }

    func photoLibraryDidChange(_ changeInstance: PHChange) {
        onLibraryChange(SendableChangeBox(change: changeInstance))
    }

    deinit {
        PHPhotoLibrary.shared().unregisterChangeObserver(self)
    }
}

/// Central `@MainActor` store coordinating PhotoKit authorization, lazy section & date queries,
/// local file-size caching, reviewed progress, persistent Trash Queue, lifetime storage stats,
/// saved folder bookmarks, and native batch deletion.
@MainActor
@Observable
final class PhotoLibraryStore {
    // MARK: - Observed UI State

    private(set) var authorizationStatus: PHAuthorizationStatus
    private(set) var sectionCounts: [MediaSection: Int] = [:]
    private(set) var reviewedIDsBySection: [MediaSection: Set<String>] = [:]
    private(set) var trashQueueOrder: [String] = []
    private(set) var trashQueueSet: Set<String> = []
    private(set) var trashQueueTotalBytes: Int64 = 0
    private(set) var sortOrderBySection: [MediaSection: SortOrder] = [:]
    private(set) var libraryChangeRevision: Int = 0
    private(set) var isInitialized: Bool = false
    private(set) var isPerformingDeletion: Bool = false

    // Lifetime Storage Reclaimed Stats (v2)
    private(set) var totalBytesFreed: Int64 = 0
    private(set) var totalItemsCleaned: Int = 0
    private(set) var totalCompressionBytesSaved: Int64 = 0

    // Files Cleaner Saved Folder Bookmarks (v2)
    private(set) var savedFolderBookmarks: [SavedFolderBookmark] = []

    /// Brief post-deletion / post-action confirmation banner shown across the app.
    var deletionBannerMessage: String?

    // MARK: - Non-Observed Caches (Prevent 120Hz View Re-Evaluation Churn)

    @ObservationIgnored private var fileSizeMemoryCache: [String: Int64] = [:]
    @ObservationIgnored private var videoFPSMemoryCache: [String: Double] = [:]
    @ObservationIgnored private var baselineAllMediaFetch: PHFetchResult<PHAsset>?
    @ObservationIgnored private(set) var recentlyDeletedAssetIDs: Set<String> = []
    @ObservationIgnored private let persistenceStore: PersistenceStore
    @ObservationIgnored private let fileSizeCacheStore: FileSizeCacheStore
    @ObservationIgnored private var changeObserver: LibraryChangeObserverBridge?
    @ObservationIgnored private var bannerDismissTask: Task<Void, Never>?
    @ObservationIgnored private var isRegisteredObserver = false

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
        sectionCounts[.allMedia] ?? 0
    }

    // MARK: - Lifecycle

    init(
        persistenceStore: PersistenceStore = PersistenceStore(),
        fileSizeCacheStore: FileSizeCacheStore = FileSizeCacheStore()
    ) {
        self.persistenceStore = persistenceStore
        self.fileSizeCacheStore = fileSizeCacheStore
        self.authorizationStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)

        for section in MediaSection.allCases {
            sectionCounts[section] = 0
            reviewedIDsBySection[section] = []
            sortOrderBySection[section] = .newestFirst
        }
    }

    /// Loads persisted v1/v2 JSON state and local file size cache, then initializes PhotoKit counts.
    func bootstrap() async {
        guard !isInitialized else { return }

        async let savedStateTask = persistenceStore.load()
        async let savedSizesTask = fileSizeCacheStore.loadAll()

        let savedState = await savedStateTask
        let savedSizes = await savedSizesTask

        fileSizeMemoryCache = savedSizes
        applyLoadedState(savedState)
        recomputeTrashQueueBytes()
        isInitialized = true

        refreshAuthorizationStatus()
        if hasPhotoAccess {
            registerChangeObserverIfNeeded()
            refreshSectionCounts()
            await hydrateMissingTrashQueueSizes()
            await pruneExternallyDeletedIDsIfAuthorized()
        }
    }

    // MARK: - Authorization

    func refreshAuthorizationStatus() {
        let updated = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        let accessChanged = updated != authorizationStatus
        authorizationStatus = updated

        if hasPhotoAccess {
            registerChangeObserverIfNeeded()
            if accessChanged || sectionCounts.values.allSatisfy({ $0 == 0 }) {
                refreshSectionCounts()
                libraryChangeRevision += 1
            }
        }
    }

    func requestAuthorization() async {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        authorizationStatus = status
        if hasPhotoAccess {
            registerChangeObserverIfNeeded()
            refreshSectionCounts()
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
            baselineAllMediaFetch = fetchAssets(for: .allMedia, sortOrder: .newestFirst, timeFilter: .allTime)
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

    /// Filters `PHChange` notifications so routine iCloud download/caching completions
    /// (`changedIndexes` only, zero insertions or removals) NEVER trigger a deck reload or re-shuffle.
    private func handleExternalLibraryChange(_ change: PHChange) {
        let previousStatus = authorizationStatus
        refreshAuthorizationStatus()
        guard hasPhotoAccess else { return }

        if previousStatus != authorizationStatus {
            baselineAllMediaFetch = fetchAssets(for: .allMedia, sortOrder: .newestFirst, timeFilter: .allTime)
            refreshSectionCounts()
            libraryChangeRevision += 1
            return
        }

        if let baseline = baselineAllMediaFetch {
            guard let details = change.changeDetails(for: baseline) else {
                // Unrelated album/metadata update (e.g. iCloud local cache download).
                return
            }
            baselineAllMediaFetch = details.fetchResultAfterChanges

            let hasInsertions = (details.insertedIndexes?.isEmpty == false)
            let hasRemovals = (details.removedIndexes?.isEmpty == false)
            let isNonIncrementalReset = !details.hasIncrementalChanges

            guard hasInsertions || hasRemovals || isNonIncrementalReset else {
                // Pure metadata / iCloud asset availability updates must not disrupt active swipe decks.
                return
            }

            if !details.removedObjects.isEmpty {
                recentlyDeletedAssetIDs.formUnion(details.removedObjects.map(\.localIdentifier))
            }
        } else {
            baselineAllMediaFetch = fetchAssets(for: .allMedia, sortOrder: .newestFirst, timeFilter: .allTime)
        }

        refreshSectionCounts()
        libraryChangeRevision += 1
        Task {
            await pruneExternallyDeletedIDsIfAuthorized()
        }
    }

    // MARK: - Lazy PhotoKit Queries (Never Loads All PHAssets Into an Array)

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

    /// Returns a lazy `PHFetchResult<PHAsset>` tailored to the section, sort order, and optional Time-Machine date filter.
    func fetchAssets(
        for section: MediaSection,
        sortOrder: SortOrder,
        timeFilter: TimeFilter = .allTime
    ) -> PHFetchResult<PHAsset> {
        let options = makeBaseFetchOptions(sortOrder: sortOrder)
        let datePredicate = timeFilter.makeDatePredicate()

        switch section {
        case .allMedia:
            let mediaPredicate = NSPredicate(
                format: "mediaType == %d OR mediaType == %d",
                PHAssetMediaType.image.rawValue,
                PHAssetMediaType.video.rawValue
            )
            options.predicate = combinePredicates([mediaPredicate, datePredicate])
            return PHAsset.fetchAssets(with: options)

        case .videos:
            options.predicate = datePredicate
            return PHAsset.fetchAssets(with: .video, options: options)

        case .photos:
            // Exclude screenshots so Photos and Screenshots never overlap.
            // PhotoKit predicates expect singular "mediaSubtype" for PHAssetMediaSubtype bitmask queries.
            let nonScreenshotPredicate = NSPredicate(
                format: "(mediaSubtype & %d) == 0",
                PHAssetMediaSubtype.photoScreenshot.rawValue
            )
            options.predicate = combinePredicates([nonScreenshotPredicate, datePredicate])
            return PHAsset.fetchAssets(with: .image, options: options)

        case .screenshots:
            let collections = PHAssetCollection.fetchAssetCollections(
                with: .smartAlbum,
                subtype: .smartAlbumScreenshots,
                options: nil
            )
            if let screenshotsAlbum = collections.firstObject {
                let smartOptions = makeBaseFetchOptions(sortOrder: sortOrder)
                smartOptions.predicate = datePredicate
                let smartAlbumResult = PHAsset.fetchAssets(in: screenshotsAlbum, options: smartOptions)
                if smartAlbumResult.count > 0 {
                    return smartAlbumResult
                }
                // Check if smart album itself is completely empty (e.g. Limited Library mode);
                // only fall back to subtype predicate if unfiltered smart album is also empty.
                let unfilteredCount = PHAsset.fetchAssets(in: screenshotsAlbum, options: nil).count
                if unfilteredCount > 0 {
                    return smartAlbumResult
                }
            }

            let fallbackOptions = makeBaseFetchOptions(sortOrder: sortOrder)
            let screenshotPredicate = NSPredicate(
                format: "(mediaSubtype & %d) != 0",
                PHAssetMediaSubtype.photoScreenshot.rawValue
            )
            fallbackOptions.predicate = combinePredicates([screenshotPredicate, datePredicate])
            return PHAsset.fetchAssets(with: .image, options: fallbackOptions)
        }
    }

    /// Updates live counts for all four sections using lazy `PHFetchResult.count` queries.
    func refreshSectionCounts() {
        guard hasPhotoAccess else { return }
        for section in MediaSection.allCases {
            let result = fetchAssets(for: section, sortOrder: .newestFirst, timeFilter: .allTime)
            sectionCounts[section] = result.count
            if section == .allMedia {
                baselineAllMediaFetch = result
            }
        }
    }

    /// Builds smart-chip counts and an expandable Year → Month progress index off the main actor
    /// using `autoreleasepool` chunks so even 47,000+ iCloud libraries stay low-RAM and responsive.
    func buildTimeMachineIndex(for section: MediaSection) async -> TimeMachineIndex {
        let allResult = fetchAssets(for: section, sortOrder: .newestFirst, timeFilter: .allTime)
        let thisMonthCount = fetchAssets(for: section, sortOrder: .newestFirst, timeFilter: .thisMonth).count
        let onThisDayCount = fetchAssets(for: section, sortOrder: .newestFirst, timeFilter: .onThisDay).count
        let throwbackCount = fetchAssets(for: section, sortOrder: .newestFirst, timeFilter: .throwback).count

        let reviewedSet = reviewedIDs(for: section)
        let box = SendableFetchBox(fetchResult: allResult)

        let years: [TimeMachineYearStats] = await Task.detached(priority: .userInitiated) {
            let calendar = Calendar.current
            var monthBuckets: [Int: [Int: (total: Int, reviewed: Int)]] = [:]
            let total = box.fetchResult.count

            var idx = 0
            while idx < total {
                if Task.isCancelled { break }
                let end = min(idx + 500, total)
                autoreleasepool {
                    for i in idx..<end {
                        let asset = box.fetchResult.object(at: i)
                        guard let date = asset.creationDate else { continue }
                        let comps = calendar.dateComponents([.year, .month], from: date)
                        guard let year = comps.year, let month = comps.month else { continue }

                        var yearMap = monthBuckets[year] ?? [:]
                        var entry = yearMap[month] ?? (0, 0)
                        entry.total += 1
                        if reviewedSet.contains(asset.localIdentifier) {
                            entry.reviewed += 1
                        }
                        yearMap[month] = entry
                        monthBuckets[year] = yearMap
                    }
                }
                idx = end
            }

            let sortedYears = monthBuckets.keys.sorted(by: >)
            return sortedYears.map { year in
                let monthsMap = monthBuckets[year] ?? [:]
                let monthStats = monthsMap.keys.sorted(by: >).map { month -> TimeMachineMonthStats in
                    let counts = monthsMap[month] ?? (0, 0)
                    return TimeMachineMonthStats(
                        year: year,
                        month: month,
                        totalCount: counts.total,
                        reviewedCount: counts.reviewed
                    )
                }
                let totalInYear = monthStats.reduce(0) { $0 + $1.totalCount }
                let reviewedInYear = monthStats.reduce(0) { $0 + $1.reviewedCount }
                return TimeMachineYearStats(
                    year: year,
                    totalCount: totalInYear,
                    reviewedCount: reviewedInYear,
                    months: monthStats
                )
            }
        }.value

        return TimeMachineIndex(
            allTimeCount: allResult.count,
            thisMonthCount: thisMonthCount,
            onThisDayCount: onThisDayCount,
            throwbackCount: throwbackCount,
            years: years
        )
    }

    // MARK: - File Size Cache & Video FPS Helpers

    func cachedFileSize(for assetID: String) -> Int64? {
        fileSizeMemoryCache[assetID]
    }

    func allCachedFileSizesSnapshot() -> [String: Int64] {
        fileSizeMemoryCache
    }

    /// Resolves and caches an asset's exact byte size off the main actor.
    /// Returns `0` for un-downloaded iCloud-only stubs (not cached so future downloads refresh cleanly).
    func resolveFileSize(for asset: PHAsset) async -> Int64 {
        let assetID = asset.localIdentifier
        if let cached = fileSizeMemoryCache[assetID], cached > 0 {
            return cached
        }

        let box = SendableAssetBox(asset: asset)
        let bytes = await Task.detached(priority: .utility) {
            FileSizeCacheStore.computeAssetByteSize(box.asset)
        }.value

        if bytes > 0 {
            fileSizeMemoryCache[assetID] = bytes
            if trashQueueSet.contains(assetID) {
                recomputeTrashQueueBytes()
            }
            Task {
                await fileSizeCacheStore.setSize(bytes, for: assetID)
            }
        }
        return bytes
    }

    func mergeComputedFileSizes(_ entries: [String: Int64]) {
        guard !entries.isEmpty else { return }
        var trashTouched = false
        for (id, bytes) in entries where bytes > 0 {
            fileSizeMemoryCache[id] = bytes
            if trashQueueSet.contains(id) {
                trashTouched = true
            }
        }
        if trashTouched {
            recomputeTrashQueueBytes()
        }
        Task {
            await fileSizeCacheStore.mergeSizes(entries)
        }
    }

    func cachedVideoFPS(for assetID: String) -> Double? {
        videoFPSMemoryCache[assetID]
    }

    /// Reads the local video track's `nominalFrameRate` asynchronously without triggering an iCloud download.
    func resolveVideoFPS(for asset: PHAsset) async -> Double? {
        guard asset.mediaType == .video else { return nil }
        let assetID = asset.localIdentifier
        if let cached = videoFPSMemoryCache[assetID] {
            return cached
        }

        let box = SendableAssetBox(asset: asset)
        let fps: Double? = await withCheckedContinuation { continuation in
            let options = PHVideoRequestOptions()
            options.isNetworkAccessAllowed = false
            options.deliveryMode = .fastFormat
            options.version = .current

            PHImageManager.default().requestAVAsset(forVideo: box.asset, options: options) { avAsset, _, _ in
                guard let avAsset else {
                    continuation.resume(returning: nil)
                    return
                }
                Task {
                    do {
                        let tracks = try await avAsset.loadTracks(withMediaType: .video)
                        if let track = tracks.first {
                            let nominal = try await track.load(.nominalFrameRate)
                            continuation.resume(returning: nominal > 0 ? Double(nominal) : nil)
                            return
                        }
                    } catch {}
                    continuation.resume(returning: nil)
                }
            }
        }

        if let fps, fps > 0 {
            videoFPSMemoryCache[assetID] = fps
        }
        return fps
    }

    private func recomputeTrashQueueBytes() {
        var total: Int64 = 0
        for id in trashQueueOrder {
            if let size = fileSizeMemoryCache[id], size > 0 {
                total += size
            }
        }
        trashQueueTotalBytes = total
    }

    private func hydrateMissingTrashQueueSizes() async {
        let missingIDs = trashQueueOrder.filter { (fileSizeMemoryCache[$0] ?? 0) <= 0 }
        guard !missingIDs.isEmpty else {
            recomputeTrashQueueBytes()
            return
        }

        let computed: [String: Int64] = await Task.detached(priority: .utility) {
            var results: [String: Int64] = [:]
            let fetched = PHAsset.fetchAssets(withLocalIdentifiers: missingIDs, options: nil)
            fetched.enumerateObjects { asset, _, _ in
                let bytes = FileSizeCacheStore.computeAssetByteSize(asset)
                if bytes > 0 {
                    results[asset.localIdentifier] = bytes
                }
            }
            return results
        }.value

        if !computed.isEmpty {
            mergeComputedFileSizes(computed)
        }
        recomputeTrashQueueBytes()
    }

    // MARK: - Section Progress & Sort Helpers

    func totalCount(for section: MediaSection) -> Int {
        sectionCounts[section] ?? 0
    }

    func reviewedCount(for section: MediaSection) -> Int {
        let rawCount = reviewedIDsBySection[section]?.count ?? 0
        return min(rawCount, totalCount(for: section))
    }

    func reviewedIDs(for section: MediaSection) -> Set<String> {
        reviewedIDsBySection[section] ?? []
    }

    func sortOrder(for section: MediaSection) -> SortOrder {
        sortOrderBySection[section] ?? .newestFirst
    }

    func setSortOrder(_ order: SortOrder, for section: MediaSection) {
        guard sortOrderBySection[section] != order else { return }
        sortOrderBySection[section] = order
        schedulePersistence()
    }

    func isExcludedFromDeck(assetID: String, section: MediaSection) -> Bool {
        if trashQueueSet.contains(assetID) { return true }
        if reviewedIDsBySection[section]?.contains(assetID) == true { return true }
        return false
    }

    // MARK: - Swipe Mutations & Undo

    func recordSwipe(assetID: String, decision: SwipeDecision, in section: MediaSection, asset: PHAsset? = nil) {
        var set = reviewedIDsBySection[section] ?? []
        set.insert(assetID)
        reviewedIDsBySection[section] = set

        if decision == .trash && !trashQueueSet.contains(assetID) {
            trashQueueSet.insert(assetID)
            trashQueueOrder.append(assetID)
            if let knownBytes = fileSizeMemoryCache[assetID], knownBytes > 0 {
                trashQueueTotalBytes += knownBytes
            } else if let asset {
                Task {
                    _ = await resolveFileSize(for: asset)
                }
            } else {
                Task {
                    await hydrateMissingTrashQueueSizes()
                }
            }
        }

        schedulePersistence()
    }

    func revertSwipe(assetID: String, decision: SwipeDecision, in section: MediaSection) {
        var set = reviewedIDsBySection[section] ?? []
        set.remove(assetID)
        reviewedIDsBySection[section] = set

        if decision == .trash {
            removeFromTrashQueue(assetID: assetID, persist: false)
        }

        schedulePersistence()
    }

    func resetProgress(for section: MediaSection) {
        reviewedIDsBySection[section] = []
        schedulePersistence()
    }

    // MARK: - Trash Queue Management

    /// Adds one or more asset identifiers directly into the persistent Trash Queue
    /// (used by the Video Compressor and Vision Near-Duplicate Finder).
    func queueAssetsForTrash(_ assetIDs: [String]) {
        var addedAny = false
        for id in assetIDs where !trashQueueSet.contains(id) {
            trashQueueSet.insert(id)
            trashQueueOrder.append(id)
            addedAny = true
        }
        guard addedAny else { return }
        recomputeTrashQueueBytes()
        schedulePersistence()
        Task {
            await hydrateMissingTrashQueueSizes()
        }
    }

    func removeFromTrashQueue(assetID: String, persist: Bool = true) {
        guard trashQueueSet.remove(assetID) != nil else { return }
        trashQueueOrder.removeAll { $0 == assetID }
        recomputeTrashQueueBytes()
        if persist {
            schedulePersistence()
        }
    }

    func clearTrashQueue() {
        guard !trashQueueOrder.isEmpty else { return }
        trashQueueOrder.removeAll()
        trashQueueSet.removeAll()
        trashQueueTotalBytes = 0
        schedulePersistence()
    }

    /// Fetches `PHAsset` objects for the currently queued trash identifiers (bounded to queued items only),
    /// preserving the order in which the user swiped them into Trash.
    func fetchQueuedTrashAssets() -> [PHAsset] {
        guard !trashQueueOrder.isEmpty else { return [] }
        let fetchResult = PHAsset.fetchAssets(withLocalIdentifiers: trashQueueOrder, options: nil)

        var assetsByID: [String: PHAsset] = [:]
        assetsByID.reserveCapacity(fetchResult.count)
        fetchResult.enumerateObjects { asset, _, _ in
            assetsByID[asset.localIdentifier] = asset
        }

        return trashQueueOrder.compactMap { assetsByID[$0] }
    }

    /// Executes a single native PhotoKit batch deletion for all items currently in the Trash Queue.
    func deleteQueuedTrashAssets() async -> BatchDeletionOutcome {
        let queuedIDs = trashQueueOrder
        return await deleteAssetsByIdentifiers(queuedIDs, removeAllRequestedFromQueue: true)
    }

    /// Executes a single native PhotoKit batch deletion for an explicit set of asset IDs
    /// (used by the Vision Near-Duplicate Finder).
    func deleteSpecificAssets(_ assetIDs: [String]) async -> BatchDeletionOutcome {
        await deleteAssetsByIdentifiers(assetIDs, removeAllRequestedFromQueue: false)
    }

    private func deleteAssetsByIdentifiers(
        _ targetIDs: [String],
        removeAllRequestedFromQueue: Bool
    ) async -> BatchDeletionOutcome {
        guard !isPerformingDeletion else { return .cancelled }
        guard !targetIDs.isEmpty else { return .nothingToDelete }

        let assetsToDelete = PHAsset.fetchAssets(withLocalIdentifiers: targetIDs, options: nil)
        let deletableCount = assetsToDelete.count

        guard deletableCount > 0 else {
            if removeAllRequestedFromQueue {
                purgeIDsFromAllState(Set(targetIDs))
                await flushPersistenceImmediately()
                refreshSectionCounts()
                libraryChangeRevision += 1
            }
            return .nothingToDelete
        }

        // Measure exact bytes being reclaimed before deletion removes the PHAssets.
        let knownCache = fileSizeMemoryCache
        let box = SendableFetchBox(fetchResult: assetsToDelete)
        let bytesToFree: Int64 = await Task.detached(priority: .userInitiated) {
            var sum: Int64 = 0
            box.fetchResult.enumerateObjects { asset, _, _ in
                if let cached = knownCache[asset.localIdentifier], cached > 0 {
                    sum += cached
                } else {
                    sum += FileSizeCacheStore.computeAssetByteSize(asset)
                }
            }
            return sum
        }.value

        isPerformingDeletion = true
        defer { isPerformingDeletion = false }

        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.deleteAssets(assetsToDelete)
            }

            let deletedSet = Set(targetIDs)
            recentlyDeletedAssetIDs.formUnion(deletedSet)
            purgeIDsFromAllState(deletedSet)
            for id in deletedSet {
                fileSizeMemoryCache.removeValue(forKey: id)
            }
            Task {
                await fileSizeCacheStore.removeSizes(for: deletedSet)
            }

            totalBytesFreed += max(0, bytesToFree)
            totalItemsCleaned += deletableCount

            await flushPersistenceImmediately()
            refreshSectionCounts()
            libraryChangeRevision += 1

            let noun = deletableCount == 1 ? "item" : "items"
            let sizeDetail = bytesToFree > 0 ? " (\(ByteSizeFormatter.format(bytesToFree)))" : ""
            showDeletionBanner(
                "Deleted \(deletableCount) \(noun)\(sizeDetail) — Moved to Recently Deleted. Empty Recently Deleted in Apple Photos to reclaim storage immediately."
            )
            HapticsManager.shared.deletionSucceeded()
            return .deleted(count: deletableCount, bytesFreed: bytesToFree)
        } catch {
            if isUserCancelledError(error) {
                return .cancelled
            }
            HapticsManager.shared.deletionFailed()
            return .failed(error.localizedDescription)
        }
    }

    private func isUserCancelledError(_ error: Error) -> Bool {
        if let phError = error as? PHPhotosError, phError.code == .userCancelled {
            return true
        }
        let nsError = error as NSError
        return nsError.domain == PHPhotosError.errorDomain
            && nsError.code == PHPhotosError.Code.userCancelled.rawValue
    }

    // MARK: - Lifetime Storage Reclaimed Mutations (Compression & Files Cleaner)

    func recordVideoCompressionSaved(bytesSaved: Int64) {
        guard bytesSaved > 0 else { return }
        totalBytesFreed += bytesSaved
        totalCompressionBytesSaved += bytesSaved
        totalItemsCleaned += 1
        schedulePersistence()
    }

    func recordFilesCleanerDeletion(count: Int, bytesFreed: Int64) {
        guard count > 0 else { return }
        totalBytesFreed += max(0, bytesFreed)
        totalItemsCleaned += count
        schedulePersistence()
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

    // MARK: - Confirmation Banner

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
        await persistenceStore.saveImmediately(snapshotState())
        await fileSizeCacheStore.saveImmediately()
    }

    private func schedulePersistence() {
        let state = snapshotState()
        Task {
            await persistenceStore.scheduleSave(state)
        }
    }

    private func snapshotState() -> PersistedState {
        var reviewedDict: [String: [String]] = [:]
        for section in MediaSection.allCases {
            if let ids = reviewedIDsBySection[section], !ids.isEmpty {
                reviewedDict[section.rawValue] = Array(ids)
            }
        }

        var sortDict: [String: SortOrder] = [:]
        for (section, order) in sortOrderBySection {
            sortDict[section.rawValue] = order
        }

        return PersistedState(
            schemaVersion: PersistedState.currentSchemaVersion,
            reviewedBySection: reviewedDict,
            trashQueue: trashQueueOrder,
            sortOrderBySection: sortDict,
            totalBytesFreed: totalBytesFreed,
            totalItemsCleaned: totalItemsCleaned,
            totalCompressionBytesSaved: totalCompressionBytesSaved,
            savedFolderBookmarks: savedFolderBookmarks
        )
    }

    private func applyLoadedState(_ state: PersistedState) {
        for section in MediaSection.allCases {
            let ids = state.reviewedBySection[section.rawValue] ?? []
            reviewedIDsBySection[section] = Set(ids)
            sortOrderBySection[section] = state.sortOrderBySection[section.rawValue] ?? .newestFirst
        }

        var seen = Set<String>()
        var ordered: [String] = []
        for id in state.trashQueue where seen.insert(id).inserted {
            ordered.append(id)
        }
        trashQueueOrder = ordered
        trashQueueSet = seen

        totalBytesFreed = state.totalBytesFreed
        totalItemsCleaned = state.totalItemsCleaned
        totalCompressionBytesSaved = state.totalCompressionBytesSaved
        savedFolderBookmarks = state.savedFolderBookmarks
    }

    private func purgeIDsFromAllState(_ removedIDs: Set<String>) {
        guard !removedIDs.isEmpty else { return }

        trashQueueSet.subtract(removedIDs)
        trashQueueOrder.removeAll { removedIDs.contains($0) }
        recomputeTrashQueueBytes()

        for section in MediaSection.allCases {
            if var sectionSet = reviewedIDsBySection[section], !sectionSet.isEmpty {
                sectionSet.subtract(removedIDs)
                reviewedIDsBySection[section] = sectionSet
            }
        }
    }

    /// Removes identifiers that no longer exist in the library without iterating the full Photo Library.
    /// Only runs under full `.authorized` access so toggling Limited Access never discards tracked progress.
    private func pruneExternallyDeletedIDsIfAuthorized() async {
        guard authorizationStatus == .authorized else { return }

        var allTrackedIDs = trashQueueSet
        for set in reviewedIDsBySection.values {
            allTrackedIDs.formUnion(set)
        }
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
