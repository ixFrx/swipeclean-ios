import AVFoundation
import Foundation
import Observation
import Photos
import UIKit

/// Result of attempting a single native PhotoKit batch deletion.
enum BatchDeletionOutcome: Sendable {
    case deleted(count: Int, bytesFreed: Int64, netAddedBytes: Int64, shrunkOriginalsCleared: Int)
    case cancelled
    case nothingToDelete
    case failed(String)
}

private struct SendableAVAssetFPSBox: @unchecked Sendable {
    let avAsset: AVAsset
}

private struct SendableFetchBox: @unchecked Sendable {
    let fetchResult: PHFetchResult<PHAsset>
}

private struct SendableAssetBox: @unchecked Sendable {
    let asset: PHAsset
}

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

/// Central `@MainActor` store coordinating PhotoKit authorization, lazy section & sniper queries,
/// local file-size & places caches, sticky video audio preference, reviewed progress,
/// persistent Trash Queue, lifetime storage stats, saved folder bookmarks, and native batch deletion.
@MainActor
@Observable
final class PhotoLibraryStore {
    private static let videoMutedDefaultsKey = "swipeclean_isVideoMuted"

    // MARK: - Observed UI State

    private(set) var authorizationStatus: PHAuthorizationStatus
    private(set) var sectionCounts: [MediaSection: Int] = [:]
    private(set) var reviewedIDsByKey: [String: Set<String>] = [:]
    private(set) var trashQueueOrder: [String] = []
    private(set) var trashQueueSet: Set<String> = []
    private(set) var trashQueueTotalBytes: Int64 = 0
    private(set) var sortOrderByKey: [String: SortOrder] = [:]
    private(set) var libraryChangeRevision: Int = 0
    private(set) var isInitialized: Bool = false
    private(set) var isPerformingDeletion: Bool = false

    // Persistent sticky video audio preference (false = Unmuted by default)
    private(set) var isVideoMuted: Bool = false

    // Lifetime Storage Reclaimed Stats (net accurate — zero double-counting between Shrink and Trash)
    private(set) var deletedBytes: Int64 = 0
    private(set) var totalCompressionBytesSaved: Int64 = 0
    private(set) var totalItemsCleaned: Int = 0

    /// Total net storage reclaimed (`deletedBytes + totalCompressionBytesSaved`).
    var totalBytesFreed: Int64 {
        deletedBytes + totalCompressionBytesSaved
    }

    // Files Cleaner Saved Folder Bookmarks
    private(set) var savedFolderBookmarks: [SavedFolderBookmark] = []

    /// Brief post-deletion / post-action confirmation banner shown across the app.
    var deletionBannerMessage: String?

    // MARK: - Non-Observed Caches (Prevent 120Hz View Re-Evaluation Churn)

    @ObservationIgnored private var shrunkOriginalAssetIDs: Set<String> = []
    @ObservationIgnored private var fileSizeMemoryCache: [String: Int64] = [:]
    @ObservationIgnored private var videoFPSMemoryCache: [String: Double] = [:]
    @ObservationIgnored private var placeAssetIDsByCity: [String: [String]] = [:]
    @ObservationIgnored private var baselineAllMediaFetch: PHFetchResult<PHAsset>?
    @ObservationIgnored private(set) var recentlyDeletedAssetIDs: Set<String> = []
    @ObservationIgnored private let persistenceStore: PersistenceStore
    @ObservationIgnored private let fileSizeCacheStore: FileSizeCacheStore
    @ObservationIgnored let placesCacheStore: PlacesCacheStore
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
        fileSizeCacheStore: FileSizeCacheStore = FileSizeCacheStore(),
        placesCacheStore: PlacesCacheStore = PlacesCacheStore()
    ) {
        self.persistenceStore = persistenceStore
        self.fileSizeCacheStore = fileSizeCacheStore
        self.placesCacheStore = placesCacheStore
        self.authorizationStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)

        if UserDefaults.standard.object(forKey: Self.videoMutedDefaultsKey) != nil {
            self.isVideoMuted = UserDefaults.standard.bool(forKey: Self.videoMutedDefaultsKey)
        } else {
            self.isVideoMuted = false
        }

        for section in MediaSection.allCases {
            sectionCounts[section] = 0
            reviewedIDsByKey[section.rawValue] = []
            sortOrderByKey[section.rawValue] = .newestFirst
        }
    }

    /// Loads persisted v1/v2/v3 JSON state and local file size cache, then initializes PhotoKit counts.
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

    // MARK: - Sticky Video Audio Preference

    func setVideoMuted(_ muted: Bool) {
        guard isVideoMuted != muted else { return }
        isVideoMuted = muted
        UserDefaults.standard.set(muted, forKey: Self.videoMutedDefaultsKey)
        schedulePersistence()
    }

    func toggleVideoMuted() {
        setVideoMuted(!isVideoMuted)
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
                return
            }
            baselineAllMediaFetch = details.fetchResultAfterChanges

            let hasInsertions = (details.insertedIndexes?.isEmpty == false)
            let hasRemovals = (details.removedIndexes?.isEmpty == false)
            let isNonIncrementalReset = !details.hasIncrementalChanges

            guard hasInsertions || hasRemovals || isNonIncrementalReset else {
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

    // MARK: - Lazy PhotoKit Queries (Core Sections & All v3 Smart Snipers)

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

    /// Convenience fetch for any of the 4 core Home sections.
    func fetchAssets(
        for section: MediaSection,
        sortOrder: SortOrder,
        timeFilter: TimeFilter = .allTime
    ) -> PHFetchResult<PHAsset> {
        fetchAssets(
            for: .section(section),
            sortOrder: sortOrder,
            timeFilter: timeFilter,
            noGPSFilter: .allNoGPS
        )
    }

    /// Unified lazy `PHFetchResult<PHAsset>` builder for core sections and all Smart Snipers.
    func fetchAssets(
        for source: SwipeDeckSource,
        sortOrder: SortOrder,
        timeFilter: TimeFilter = .allTime,
        noGPSFilter: NoGPSFilterMode = .allNoGPS
    ) -> PHFetchResult<PHAsset> {
        let options = makeBaseFetchOptions(sortOrder: sortOrder)
        let datePredicate = timeFilter.makeDatePredicate()

        switch source {
        case .section(.allMedia):
            let mediaPredicate = NSPredicate(
                format: "mediaType == %d OR mediaType == %d",
                PHAssetMediaType.image.rawValue,
                PHAssetMediaType.video.rawValue
            )
            options.predicate = combinePredicates([mediaPredicate, datePredicate])
            return PHAsset.fetchAssets(with: options)

        case .section(.videos):
            options.predicate = datePredicate
            return PHAsset.fetchAssets(with: .video, options: options)

        case .section(.photos):
            let nonScreenshotPredicate = NSPredicate(
                format: "(mediaSubtype & %d) == 0",
                PHAssetMediaSubtype.photoScreenshot.rawValue
            )
            options.predicate = combinePredicates([nonScreenshotPredicate, datePredicate])
            return PHAsset.fetchAssets(with: .image, options: options)

        case .section(.screenshots):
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

        case .album(let localIdentifier, _):
            let collections = PHAssetCollection.fetchAssetCollections(
                withLocalIdentifiers: [localIdentifier],
                options: nil
            )
            guard let album = collections.firstObject else {
                return PHAsset.fetchAssets(withLocalIdentifiers: [], options: options)
            }
            options.predicate = datePredicate
            return PHAsset.fetchAssets(in: album, options: options)

        case .noGPSJunk:
            // PhotoKit does not support `location == nil` in SQLite NSPredicate;
            // we fetch the scoped media pool lazily and filter `location == nil` off the main thread.
            switch noGPSFilter {
            case .allNoGPS:
                let mediaPredicate = NSPredicate(
                    format: "mediaType == %d OR mediaType == %d",
                    PHAssetMediaType.image.rawValue,
                    PHAssetMediaType.video.rawValue
                )
                options.predicate = combinePredicates([mediaPredicate, datePredicate])
                return PHAsset.fetchAssets(with: options)

            case .excludeScreenshots:
                let mediaPredicate = NSPredicate(
                    format: "(mediaType == %d OR mediaType == %d) AND (mediaSubtype & %d) == 0",
                    PHAssetMediaType.image.rawValue,
                    PHAssetMediaType.video.rawValue,
                    PHAssetMediaSubtype.photoScreenshot.rawValue
                )
                options.predicate = combinePredicates([mediaPredicate, datePredicate])
                return PHAsset.fetchAssets(with: options)

            case .videosOnly:
                options.predicate = datePredicate
                return PHAsset.fetchAssets(with: .video, options: options)
            }

        case .heavyDay(let startOfDay, _):
            let calendar = Calendar.current
            let dayStart = calendar.startOfDay(for: startOfDay)
            let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart.addingTimeInterval(86_400)
            let mediaPredicate = NSPredicate(
                format: "(mediaType == %d OR mediaType == %d) AND creationDate >= %@ AND creationDate < %@",
                PHAssetMediaType.image.rawValue,
                PHAssetMediaType.video.rawValue,
                dayStart as NSDate,
                dayEnd as NSDate
            )
            options.predicate = mediaPredicate
            return PHAsset.fetchAssets(with: options)

        case .place(let cityName):
            let ids = placeAssetIDsByCity[cityName] ?? []
            guard !ids.isEmpty else {
                return PHAsset.fetchAssets(withLocalIdentifiers: [], options: options)
            }
            options.predicate = datePredicate
            return PHAsset.fetchAssets(withLocalIdentifiers: ids, options: options)

        case .spaceHog(let kind):
            let collections = PHAssetCollection.fetchAssetCollections(
                with: .smartAlbum,
                subtype: kind.smartAlbumSubtype,
                options: nil
            )
            if let smartAlbum = collections.firstObject {
                options.predicate = datePredicate
                return PHAsset.fetchAssets(in: smartAlbum, options: options)
            }
            return PHAsset.fetchAssets(withLocalIdentifiers: [], options: options)
        }
    }

    func registerPlaceAssetIDs(_ mapping: [String: [String]]) {
        for (city, ids) in mapping {
            placeAssetIDsByCity[city] = ids
        }
    }

    /// Updates live counts for all four core sections using lazy `PHFetchResult.count` queries.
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
    func buildTimeMachineIndex(
        for source: SwipeDeckSource,
        noGPSFilter: NoGPSFilterMode = .allNoGPS
    ) async -> TimeMachineIndex {
        let allResult = fetchAssets(for: source, sortOrder: .newestFirst, timeFilter: .allTime, noGPSFilter: noGPSFilter)
        let isNoGPS = (source == .noGPSJunk)
        let reviewedSet = reviewedIDs(for: source)

        if !isNoGPS {
            let thisMonthCount = fetchAssets(for: source, sortOrder: .newestFirst, timeFilter: .thisMonth, noGPSFilter: noGPSFilter).count
            let onThisDayCount = fetchAssets(for: source, sortOrder: .newestFirst, timeFilter: .onThisDay, noGPSFilter: noGPSFilter).count
            let throwbackCount = fetchAssets(for: source, sortOrder: .newestFirst, timeFilter: .throwback, noGPSFilter: noGPSFilter).count

            let box = SendableFetchBox(fetchResult: allResult)
            let years: [TimeMachineYearStats] = await Task.detached(priority: .userInitiated) {
                Self.computeYearMonthBuckets(
                    fetchResult: box.fetchResult,
                    reviewedSet: reviewedSet,
                    requireNoGPS: false
                ).years
            }.value

            return TimeMachineIndex(
                allTimeCount: allResult.count,
                thisMonthCount: thisMonthCount,
                onThisDayCount: onThisDayCount,
                throwbackCount: throwbackCount,
                years: years
            )
        }

        // For No-GPS Junk, compute all smart chips + year/month buckets in a single off-main pass.
        let box = SendableFetchBox(fetchResult: allResult)
        let computed = await Task.detached(priority: .userInitiated) {
            Self.computeYearMonthBuckets(
                fetchResult: box.fetchResult,
                reviewedSet: reviewedSet,
                requireNoGPS: true
            )
        }.value

        return TimeMachineIndex(
            allTimeCount: computed.allTime,
            thisMonthCount: computed.thisMonth,
            onThisDayCount: computed.onThisDay,
            throwbackCount: computed.throwback,
            years: computed.years
        )
    }

    private nonisolated static func computeYearMonthBuckets(
        fetchResult: PHFetchResult<PHAsset>,
        reviewedSet: Set<String>,
        requireNoGPS: Bool
    ) -> (allTime: Int, thisMonth: Int, onThisDay: Int, throwback: Int, years: [TimeMachineYearStats]) {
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

        let total = fetchResult.count
        var idx = 0
        while idx < total {
            if Task.isCancelled { break }
            let end = min(idx + 500, total)
            autoreleasepool {
                for i in idx..<end {
                    let asset = fetchResult.object(at: i)
                    if requireNoGPS && asset.location != nil { continue }
                    allTime += 1

                    guard let date = asset.creationDate else { continue }
                    let comps = calendar.dateComponents([.year, .month, .day], from: date)
                    guard let year = comps.year, let month = comps.month else { continue }

                    if year == currentYear && month == currentMonth {
                        thisMonth += 1
                    }
                    if year < currentYear && month == currentMonth && comps.day == currentDay {
                        onThisDay += 1
                    }
                    if date < throwbackCutoff {
                        throwback += 1
                    }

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

        let years = monthBuckets.keys.sorted(by: >).map { year -> TimeMachineYearStats in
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

        return (allTime, thisMonth, onThisDay, throwback, years)
    }

    // MARK: - File Size Cache, Places Cache & Video FPS Helpers

    func cachedFileSize(for assetID: String) -> Int64? {
        fileSizeMemoryCache[assetID]
    }

    func allCachedFileSizesSnapshot() -> [String: Int64] {
        fileSizeMemoryCache
    }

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

    func cachedFileSizeEntryCount() async -> Int {
        await fileSizeCacheStore.cachedCount()
    }

    func clearFileSizeCache() async {
        fileSizeMemoryCache.removeAll()
        await fileSizeCacheStore.clearAll()
        recomputeTrashQueueBytes()
        await hydrateMissingTrashQueueSizes()
    }

    func cachedPlacesEntryCount() async -> Int {
        await placesCacheStore.count()
    }

    func clearPlacesCache() async {
        await placesCacheStore.clearAll()
    }

    func cachedVideoFPS(for assetID: String) -> Double? {
        videoFPSMemoryCache[assetID]
    }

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
                let avBox = SendableAVAssetFPSBox(avAsset: avAsset)
                Task {
                    do {
                        let tracks = try await avBox.avAsset.loadTracks(withMediaType: .video)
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

    // MARK: - Section & Source Progress / Sort Helpers

    func totalCount(for section: MediaSection) -> Int {
        sectionCounts[section] ?? 0
    }

    func reviewedCount(for section: MediaSection) -> Int {
        let rawCount = reviewedIDsByKey[section.rawValue]?.count ?? 0
        return min(rawCount, totalCount(for: section))
    }

    func reviewedCount(for source: SwipeDeckSource, total: Int) -> Int {
        let rawCount = reviewedIDsByKey[source.progressKey]?.count ?? 0
        return min(rawCount, total)
    }

    func reviewedIDs(for section: MediaSection) -> Set<String> {
        reviewedIDsByKey[section.rawValue] ?? []
    }

    func reviewedIDs(for source: SwipeDeckSource) -> Set<String> {
        reviewedIDsByKey[source.progressKey] ?? []
    }

    func sortOrder(for section: MediaSection) -> SortOrder {
        sortOrderByKey[section.rawValue] ?? .newestFirst
    }

    func sortOrder(for source: SwipeDeckSource) -> SortOrder {
        sortOrderByKey[source.progressKey] ?? source.defaultSortOrder
    }

    func setSortOrder(_ order: SortOrder, for source: SwipeDeckSource) {
        let key = source.progressKey
        guard sortOrderByKey[key] != order else { return }
        sortOrderByKey[key] = order
        schedulePersistence()
    }

    func isExcludedFromDeck(assetID: String, source: SwipeDeckSource) -> Bool {
        if trashQueueSet.contains(assetID) { return true }
        if reviewedIDsByKey[source.progressKey]?.contains(assetID) == true { return true }
        return false
    }

    // MARK: - Swipe Mutations & Undo

    func recordSwipe(assetID: String, decision: SwipeDecision, in source: SwipeDeckSource, asset: PHAsset? = nil) {
        let key = source.progressKey
        var set = reviewedIDsByKey[key] ?? []
        set.insert(assetID)
        reviewedIDsByKey[key] = set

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

    func revertSwipe(assetID: String, decision: SwipeDecision, in source: SwipeDeckSource) {
        let key = source.progressKey
        var set = reviewedIDsByKey[key] ?? []
        set.remove(assetID)
        reviewedIDsByKey[key] = set

        if decision == .trash {
            removeFromTrashQueue(assetID: assetID, persist: false)
        }

        schedulePersistence()
    }

    func resetProgress(for section: MediaSection) {
        resetProgress(for: .section(section))
    }

    func resetProgress(for source: SwipeDeckSource) {
        reviewedIDsByKey[source.progressKey] = []
        schedulePersistence()
    }

    // MARK: - Trash Queue Management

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

    func deleteQueuedTrashAssets() async -> BatchDeletionOutcome {
        await deleteAssetsByIdentifiers(trashQueueOrder, removeAllRequestedFromQueue: true)
    }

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

        let knownCache = fileSizeMemoryCache
        let shrunkIDsSnapshot = shrunkOriginalAssetIDs
        let box = SendableFetchBox(fetchResult: assetsToDelete)
        let sizeBreakdown: (totalDiskBytes: Int64, nonShrunkBytes: Int64, shrunkCount: Int) = await Task.detached(priority: .userInitiated) {
            var totalDisk: Int64 = 0
            var nonShrunk: Int64 = 0
            var shrunkOriginals = 0
            box.fetchResult.enumerateObjects { asset, _, _ in
                let id = asset.localIdentifier
                let itemBytes: Int64
                if let cached = knownCache[id], cached > 0 {
                    itemBytes = cached
                } else {
                    itemBytes = FileSizeCacheStore.computeAssetByteSize(asset)
                }
                totalDisk += max(0, itemBytes)
                if shrunkIDsSnapshot.contains(id) {
                    shrunkOriginals += 1
                } else {
                    nonShrunk += max(0, itemBytes)
                }
            }
            return (totalDisk, nonShrunk, shrunkOriginals)
        }.value

        isPerformingDeletion = true
        defer { isPerformingDeletion = false }

        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.deleteAssets(assetsToDelete)
            }

            let deletedSet = Set(targetIDs)
            recentlyDeletedAssetIDs.formUnion(deletedSet)
            shrunkOriginalAssetIDs.subtract(deletedSet)
            purgeIDsFromAllState(deletedSet)
            for id in deletedSet {
                fileSizeMemoryCache.removeValue(forKey: id)
            }
            Task {
                await fileSizeCacheStore.removeSizes(for: deletedSet)
            }

            // Add ONLY non-shrunk items to `deletedBytes` & `totalItemsCleaned` so shrinking + deleting
            // the original NEVER double-counts storage freed.
            deletedBytes += max(0, sizeBreakdown.nonShrunkBytes)
            totalItemsCleaned += max(0, deletableCount - sizeBreakdown.shrunkCount)

            await flushPersistenceImmediately()
            refreshSectionCounts()
            libraryChangeRevision += 1

            let noun = deletableCount == 1 ? "item" : "items"
            let sizeDetail = sizeBreakdown.totalDiskBytes > 0 ? " (\(ByteSizeFormatter.format(sizeBreakdown.totalDiskBytes)))" : ""
            showDeletionBanner(
                "Deleted \(deletableCount) \(noun)\(sizeDetail) — Moved to Recently Deleted. Empty Recently Deleted in Apple Photos to reclaim storage immediately."
            )
            HapticsManager.shared.deletionSucceeded()
            return .deleted(
                count: deletableCount,
                bytesFreed: sizeBreakdown.totalDiskBytes,
                netAddedBytes: sizeBreakdown.nonShrunkBytes,
                shrunkOriginalsCleared: sizeBreakdown.shrunkCount
            )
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

    // MARK: - Lifetime Storage Reclaimed Mutations

    /// Records net bytes saved from shrinking a photo or video and tracks `originalAssetID`
    /// so later deleting that original in Trash Queue adds `0` to `deletedBytes` (zero double-counting).
    func recordCompressionSaved(originalAssetID: String, bytesSaved: Int64) {
        guard bytesSaved > 0 else { return }
        totalCompressionBytesSaved += bytesSaved
        totalItemsCleaned += 1
        shrunkOriginalAssetIDs.insert(originalAssetID)
        schedulePersistence()
    }

    func recordVideoCompressionSaved(bytesSaved: Int64) {
        guard bytesSaved > 0 else { return }
        totalCompressionBytesSaved += bytesSaved
        totalItemsCleaned += 1
        schedulePersistence()
    }

    func recordFilesCleanerDeletion(count: Int, bytesFreed: Int64) {
        guard count > 0 else { return }
        deletedBytes += max(0, bytesFreed)
        totalItemsCleaned += count
        schedulePersistence()
    }

    /// Resets ONLY the lifetime storage statistics counters (`deletedBytes`, `totalCompressionBytesSaved`,
    /// `totalItemsCleaned`) without touching reviewed history, Trash Queue, or metadata caches.
    func resetStorageStats() {
        deletedBytes = 0
        totalCompressionBytesSaved = 0
        totalItemsCleaned = 0
        Task {
            await flushPersistenceImmediately()
        }
    }

    func isTrackedShrunkOriginal(_ assetID: String) -> Bool {
        shrunkOriginalAssetIDs.contains(assetID)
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
        for (key, ids) in reviewedIDsByKey where !ids.isEmpty {
            reviewedDict[key] = Array(ids)
        }

        return PersistedState(
            schemaVersion: PersistedState.currentSchemaVersion,
            reviewedBySection: reviewedDict,
            trashQueue: trashQueueOrder,
            sortOrderBySection: sortOrderByKey,
            deletedBytes: deletedBytes,
            totalItemsCleaned: totalItemsCleaned,
            totalCompressionBytesSaved: totalCompressionBytesSaved,
            shrunkOriginalAssetIDs: Array(shrunkOriginalAssetIDs),
            savedFolderBookmarks: savedFolderBookmarks,
            isVideoMuted: isVideoMuted
        )
    }

    private func applyLoadedState(_ state: PersistedState) {
        var mergedReviewed: [String: Set<String>] = [:]
        for (key, ids) in state.reviewedBySection {
            mergedReviewed[key] = Set(ids)
        }
        for section in MediaSection.allCases where mergedReviewed[section.rawValue] == nil {
            mergedReviewed[section.rawValue] = []
        }
        reviewedIDsByKey = mergedReviewed

        var mergedSort = state.sortOrderBySection
        for section in MediaSection.allCases where mergedSort[section.rawValue] == nil {
            mergedSort[section.rawValue] = .newestFirst
        }
        sortOrderByKey = mergedSort

        var seen = Set<String>()
        var ordered: [String] = []
        for id in state.trashQueue where seen.insert(id).inserted {
            ordered.append(id)
        }
        trashQueueOrder = ordered
        trashQueueSet = seen

        deletedBytes = state.deletedBytes
        totalItemsCleaned = state.totalItemsCleaned
        totalCompressionBytesSaved = state.totalCompressionBytesSaved
        shrunkOriginalAssetIDs = Set(state.shrunkOriginalAssetIDs)
        savedFolderBookmarks = state.savedFolderBookmarks

        isVideoMuted = state.isVideoMuted
        UserDefaults.standard.set(state.isVideoMuted, forKey: Self.videoMutedDefaultsKey)
    }

    private func purgeIDsFromAllState(_ removedIDs: Set<String>) {
        guard !removedIDs.isEmpty else { return }

        trashQueueSet.subtract(removedIDs)
        trashQueueOrder.removeAll { removedIDs.contains($0) }
        shrunkOriginalAssetIDs.subtract(removedIDs)
        recomputeTrashQueueBytes()

        for key in Array(reviewedIDsByKey.keys) {
            if var set = reviewedIDsByKey[key], !set.isEmpty {
                set.subtract(removedIDs)
                reviewedIDsByKey[key] = set
            }
        }
    }

    private func pruneExternallyDeletedIDsIfAuthorized() async {
        guard authorizationStatus == .authorized else { return }

        var allTrackedIDs = trashQueueSet
        for set in reviewedIDsByKey.values {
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
