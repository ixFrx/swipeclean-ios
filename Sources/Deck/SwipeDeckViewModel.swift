import CoreGraphics
import Foundation
import Observation
import Photos

private struct SendableDeckFetchSnapshot: @unchecked Sendable {
    let fetchResult: PHFetchResult<PHAsset>
}

/// Manages a lazy `PHFetchResult<PHAsset>` window for ANY `MediaBucket`:
/// - 5 sort modes (Newest, Oldest, Largest, Smallest, Randomize/Shuffle + Re-Shuffle)
/// - Dedicated stored `shuffledIndexOrder` generated strictly ONCE (never re-shuffled on library/cache updates)
/// - Time-Machine date filtering, sliding 8-asset `PHCachingImageManager` preheat window, and Undo.
@MainActor
@Observable
final class SwipeDeckViewModel {
    private let visibleCardCount = 3
    private let preheatWindowSize = 8
    private let indexBufferCapacity = 12
    private let syncScanBudget = 256

    let bucket: MediaBucket
    private let libraryStore: PhotoLibraryStore
    private let mediaCache: MediaCacheManager

    private(set) var visibleAssets: [PHAsset] = []
    private(set) var totalCount: Int = 0
    private(set) var sortOrder: SortOrder
    private(set) var timeFilter: TimeFilter = .allTime
    private(set) var undoStack: [UndoEntry] = []
    private(set) var isLoadingDeck: Bool = false

    private(set) var isRunningBackgroundIndexScan: Bool = false
    private(set) var scanBannerTitle: String = ""
    private(set) var scanBannerSubtitle: String = ""
    private(set) var scanCompleted: Int = 0
    private(set) var scanTotal: Int = 0

    private var scopedReviewedCount: Int?

    private var fetchResult: PHFetchResult<PHAsset>?
    private var shuffledIndexOrder: [Int] = []
    private var sizeSortedIndexOrder: [Int] = []
    private var scanCursor: Int = 0
    private var upcomingIndices: [Int] = []
    private var targetPixelSize: CGSize = .zero
    private var loadGeneration: Int = 0
    private var backgroundScanTask: Task<Void, Never>?
    private var indexBuildTask: Task<Void, Never>?
    private var scopedCountTask: Task<Void, Never>?
    private var lastSyncedRevision: Int = -1

    var canUndo: Bool { !undoStack.isEmpty }
    var activeAsset: PHAsset? { visibleAssets.first }

    var reviewedCount: Int {
        if let scopedReviewedCount { return min(scopedReviewedCount, totalCount) }
        return libraryStore.reviewedCount(for: bucket, total: totalCount)
    }

    var scanProgress: Double {
        guard scanTotal > 0 else { return 0 }
        return min(1.0, Double(scanCompleted) / Double(scanTotal))
    }

    var isSectionCompleted: Bool {
        totalCount > 0 && visibleAssets.isEmpty && !isLoadingDeck && !isRunningBackgroundIndexScan
    }

    var isSectionEmpty: Bool {
        totalCount == 0 && !isLoadingDeck && !isRunningBackgroundIndexScan
    }

    var currentDisplayPosition: Int {
        guard totalCount > 0 else { return 0 }
        if isSectionCompleted { return totalCount }
        return min(reviewedCount + 1, totalCount)
    }

    var progressFraction: Double {
        guard totalCount > 0 else { return 0 }
        if isSectionCompleted { return 1.0 }
        return min(1.0, Double(reviewedCount) / Double(totalCount))
    }

    init(
        bucket: MediaBucket,
        libraryStore: PhotoLibraryStore,
        mediaCache: MediaCacheManager? = nil
    ) {
        self.bucket = bucket
        self.libraryStore = libraryStore
        self.mediaCache = mediaCache ?? .shared
        self.sortOrder = libraryStore.sortOrder(for: bucket)
    }

    func loadIfNeeded() {
        if fetchResult == nil {
            reloadDeck(clearUndo: true)
        } else {
            syncWithLibraryRevisionIfNeeded()
        }
    }

    /// Reconciles structural library changes WITHOUT regenerating `shuffledIndexOrder`
    /// or replacing the active locked card unless that exact card was deleted.
    func syncWithLibraryRevisionIfNeeded() {
        let currentRevision = libraryStore.libraryChangeRevision
        guard currentRevision != lastSyncedRevision else { return }
        lastSyncedRevision = currentRevision

        guard let existingFetch = fetchResult else {
            reloadDeck(clearUndo: true)
            return
        }

        let latestCount = libraryStore.fetchAssets(
            for: bucket,
            sortOrder: sortOrder,
            timeFilter: timeFilter
        ).count
        totalCount = latestCount

        if visibleAssets.isEmpty && latestCount > 0 && !isLoadingDeck && !isRunningBackgroundIndexScan {
            reloadDeck(clearUndo: true)
            return
        }

        let deletedIDs = libraryStore.recentlyDeletedAssetIDs
        let trashedIDs = libraryStore.trashQueueSet
        var removedAnyUpcoming = false

        upcomingIndices.removeAll { idx in
            guard idx < existingFetch.count else {
                removedAnyUpcoming = true
                return true
            }
            let id = existingFetch.object(at: idx).localIdentifier
            if deletedIDs.contains(id) || trashedIDs.contains(id) {
                removedAnyUpcoming = true
                return true
            }
            return false
        }

        undoStack.removeAll { deletedIDs.contains($0.assetID) }

        if removedAnyUpcoming {
            updateVisibleAssets()
            refillBuffer()
        }
    }

    func reloadDeck(clearUndo: Bool) {
        cancelBackgroundTasks()
        loadGeneration += 1

        if clearUndo { undoStack.removeAll() }
        mediaCache.stopAllCaching()

        let result = libraryStore.fetchAssets(for: bucket, sortOrder: sortOrder, timeFilter: timeFilter)
        fetchResult = result
        shuffledIndexOrder = []
        sizeSortedIndexOrder = []
        scanCursor = 0
        upcomingIndices.removeAll()
        visibleAssets = []
        lastSyncedRevision = libraryStore.libraryChangeRevision
        totalCount = result.count

        if timeFilter.isActive || bucket.usesRegisteredAssetIDs {
            scopedReviewedCount = 0
            computeScopedReviewedCount(for: result, generation: loadGeneration)
        } else {
            scopedReviewedCount = nil
        }

        guard result.count > 0 else {
            isLoadingDeck = false
            isRunningBackgroundIndexScan = false
            return
        }

        switch sortOrder {
        case .newestFirst, .oldestFirst:
            refillBuffer()

        case .randomized:
            // Generate shuffled integer indices STRICTLY ONCE — never re-shuffled on cache/iCloud updates!
            var indices = Array(0 ..< result.count)
            indices.shuffle()
            shuffledIndexOrder = indices
            refillBuffer()

        case .largestFirst, .smallestFirst:
            startAsyncFileSizeSort(
                for: result,
                ascending: sortOrder == .smallestFirst,
                generation: loadGeneration
            )
        }
    }

    // MARK: - Controls

    func setSortOrder(_ order: SortOrder) {
        if sortOrder == order {
            if order == .randomized { reshuffle() }
            return
        }
        HapticsManager.shared.buttonTap()
        sortOrder = order
        libraryStore.setSortOrder(order, for: bucket)
        reloadDeck(clearUndo: true)
    }

    func reshuffle() {
        HapticsManager.shared.buttonTap()
        if sortOrder != .randomized {
            sortOrder = .randomized
            libraryStore.setSortOrder(.randomized, for: bucket)
        }
        reloadDeck(clearUndo: true)
    }

    func setTimeFilter(_ filter: TimeFilter) {
        guard timeFilter != filter else { return }
        HapticsManager.shared.buttonTap()
        timeFilter = filter
        reloadDeck(clearUndo: true)
    }

    func clearTimeFilter() { setTimeFilter(.allTime) }

    func cancelSizeScan() {
        HapticsManager.shared.buttonTap()
        indexBuildTask?.cancel()
        indexBuildTask = nil
        isRunningBackgroundIndexScan = false
        sortOrder = .newestFirst
        libraryStore.setSortOrder(.newestFirst, for: bucket)
        reloadDeck(clearUndo: true)
    }

    func resetSectionProgress() {
        HapticsManager.shared.buttonTap()
        libraryStore.resetProgress(for: bucket)
        reloadDeck(clearUndo: true)
    }

    func updateCardPointSize(_ pointSize: CGSize, displayScale: CGFloat) {
        guard pointSize.width > 1, pointSize.height > 1 else { return }
        let pixelSize = MediaCacheManager.pixelSize(for: pointSize, displayScale: displayScale)
        if abs(pixelSize.width - targetPixelSize.width) > 2 || abs(pixelSize.height - targetPixelSize.height) > 2 {
            targetPixelSize = pixelSize
            refreshPreheatWindow()
        }
    }

    func cleanupCaching() {
        cancelBackgroundTasks()
        mediaCache.stopAllCaching()
    }

    private func cancelBackgroundTasks() {
        backgroundScanTask?.cancel(); backgroundScanTask = nil
        indexBuildTask?.cancel(); indexBuildTask = nil
        scopedCountTask?.cancel(); scopedCountTask = nil
        isRunningBackgroundIndexScan = false
    }

    // MARK: - Swipe & Undo

    func commitSwipe(_ decision: SwipeDecision) {
        guard let result = fetchResult,
              let currentIndex = upcomingIndices.first,
              currentIndex < result.count
        else { return }

        let asset = result.object(at: currentIndex)
        let assetID = asset.localIdentifier

        upcomingIndices.removeFirst()
        undoStack.append(UndoEntry(assetIndex: currentIndex, assetID: assetID, decision: decision))
        libraryStore.recordSwipe(assetID: assetID, decision: decision, in: bucket, asset: asset)

        if let currentScoped = scopedReviewedCount {
            scopedReviewedCount = min(totalCount, currentScoped + 1)
        }
        updateVisibleAssets()
        refillBuffer()
    }

    func undoLastSwipe() {
        guard let result = fetchResult else { return }
        while let last = undoStack.popLast() {
            guard last.assetIndex >= 0,
                  last.assetIndex < result.count,
                  result.object(at: last.assetIndex).localIdentifier == last.assetID
            else { continue }

            libraryStore.revertSwipe(assetID: last.assetID, decision: last.decision, in: bucket)
            if let currentScoped = scopedReviewedCount {
                scopedReviewedCount = max(0, currentScoped - 1)
            }
            upcomingIndices.removeAll { $0 == last.assetIndex }
            upcomingIndices.insert(last.assetIndex, at: 0)
            HapticsManager.shared.undo()
            updateVisibleAssets()
            refreshPreheatWindow()
            return
        }
    }

    // MARK: - Async File Size Sort & Rolling Index Buffer

    private func startAsyncFileSizeSort(
        for result: PHFetchResult<PHAsset>,
        ascending: Bool,
        generation: Int
    ) {
        let total = result.count
        isRunningBackgroundIndexScan = true
        scanBannerTitle = L10n.pick("Sorting by \(sortOrder.shortTitle)…", ar: "جارٍ الترتيب حسب \(sortOrder.shortTitle)…")
        scanBannerSubtitle = L10n.pick("Sizes are cached locally so future sorts resolve instantly.", ar: "تُحفظ الأحجام محلياً لتسريع الترتيب مستقبلاً.")
        isLoadingDeck = false
        scanCompleted = 0
        scanTotal = total

        let snapshot = SendableDeckFetchSnapshot(fetchResult: result)
        let cachedSizes = libraryStore.allCachedFileSizesSnapshot()

        indexBuildTask?.cancel()
        indexBuildTask = Task.detached(priority: .userInitiated) {
            var pairs: [(index: Int, bytes: Int64)] = []
            pairs.reserveCapacity(total)
            var newlyComputed: [String: Int64] = [:]

            let batchSize = 200
            var pos = 0
            while pos < total {
                if Task.isCancelled { return }
                let end = min(pos + batchSize, total)
                autoreleasepool {
                    for idx in pos..<end {
                        let asset = snapshot.fetchResult.object(at: idx)
                        let id = asset.localIdentifier
                        if let cached = cachedSizes[id], cached > 0 {
                            pairs.append((idx, cached))
                        } else {
                            let computed = LibraryIndexEngine.computeAssetByteSize(asset)
                            pairs.append((idx, computed))
                            if computed > 0 { newlyComputed[id] = computed }
                        }
                    }
                }
                pos = end
                let done = pos
                await MainActor.run { [weak self] in
                    guard let self, self.loadGeneration == generation else { return }
                    self.scanCompleted = done
                }
            }

            if Task.isCancelled { return }

            pairs.sort { lhs, rhs in
                let lk = lhs.bytes > 0; let rk = rhs.bytes > 0
                if lk != rk { return lk }
                if !lk || lhs.bytes == rhs.bytes { return lhs.index < rhs.index }
                return ascending ? (lhs.bytes < rhs.bytes) : (lhs.bytes > rhs.bytes)
            }

            let sortedIndices = pairs.map(\.index)
            let discovered = newlyComputed
            await MainActor.run { [weak self] in
                guard let self, self.loadGeneration == generation else { return }
                if !discovered.isEmpty { self.libraryStore.mergeComputedFileSizes(discovered) }
                self.sizeSortedIndexOrder = sortedIndices
                self.scanCursor = 0
                self.isRunningBackgroundIndexScan = false
                self.refillBuffer()
            }
        }
    }

    private func computeScopedReviewedCount(for result: PHFetchResult<PHAsset>, generation: Int) {
        let reviewedSet = libraryStore.reviewedIDs(for: bucket)
        guard !reviewedSet.isEmpty else { scopedReviewedCount = 0; return }

        let snapshot = SendableDeckFetchSnapshot(fetchResult: result)
        scopedCountTask?.cancel()
        scopedCountTask = Task.detached(priority: .utility) {
            var count = 0
            let total = snapshot.fetchResult.count
            var pos = 0
            while pos < total {
                if Task.isCancelled { return }
                let end = min(pos + 500, total)
                autoreleasepool {
                    for i in pos..<end {
                        if reviewedSet.contains(snapshot.fetchResult.object(at: i).localIdentifier) {
                            count += 1
                        }
                    }
                }
                pos = end
            }
            let finalCount = count
            await MainActor.run { [weak self] in
                guard let self, self.loadGeneration == generation else { return }
                self.scopedReviewedCount = finalCount
            }
        }
    }

    private var activeCustomIndexOrder: [Int]? {
        switch sortOrder {
        case .randomized: return shuffledIndexOrder.isEmpty ? nil : shuffledIndexOrder
        case .largestFirst, .smallestFirst: return sizeSortedIndexOrder.isEmpty ? nil : sizeSortedIndexOrder
        case .newestFirst, .oldestFirst: return nil
        }
    }

    private func effectiveCursorLimit(for result: PHFetchResult<PHAsset>) -> Int {
        activeCustomIndexOrder?.count ?? result.count
    }

    private func resolveFetchIndex(at cursor: Int) -> Int {
        if let indexOrder = activeCustomIndexOrder, cursor < indexOrder.count {
            return indexOrder[cursor]
        }
        return cursor
    }

    private func refillBuffer() {
        guard let result = fetchResult else { isLoadingDeck = false; return }
        let cursorLimit = effectiveCursorLimit(for: result)
        let deletedIDs = libraryStore.recentlyDeletedAssetIDs

        var scannedSteps = 0
        while upcomingIndices.count < indexBufferCapacity && scanCursor < cursorLimit && scannedSteps < syncScanBudget {
            let fetchIdx = resolveFetchIndex(at: scanCursor)
            if fetchIdx < result.count {
                let id = result.object(at: fetchIdx).localIdentifier
                if !deletedIDs.contains(id) && !libraryStore.isExcludedFromDeck(assetID: id, bucket: bucket) {
                    upcomingIndices.append(fetchIdx)
                }
            }
            scanCursor += 1
            scannedSteps += 1
        }

        updateVisibleAssets()
        refreshPreheatWindow()

        guard upcomingIndices.count < indexBufferCapacity, scanCursor < cursorLimit else {
            isLoadingDeck = false
            return
        }

        if visibleAssets.isEmpty { isLoadingDeck = true }

        let neededCount = indexBufferCapacity - upcomingIndices.count
        let startCursor = scanCursor
        let generation = loadGeneration
        let snapshot = SendableDeckFetchSnapshot(fetchResult: result)
        let indexOrderSnapshot = activeCustomIndexOrder
        let excludedIDs = libraryStore.reviewedIDs(for: bucket)
            .union(libraryStore.trashQueueSet)
            .union(deletedIDs)

        backgroundScanTask?.cancel()
        backgroundScanTask = Task.detached(priority: .userInitiated) {
            var found: [Int] = []
            found.reserveCapacity(neededCount)
            var cursor = startCursor
            let total = indexOrderSnapshot?.count ?? snapshot.fetchResult.count

            while found.count < neededCount && cursor < total {
                if Task.isCancelled { return }
                let fetchIdx = indexOrderSnapshot?[cursor] ?? cursor
                if fetchIdx < snapshot.fetchResult.count {
                    let id = snapshot.fetchResult.object(at: fetchIdx).localIdentifier
                    if !excludedIDs.contains(id) { found.append(fetchIdx) }
                }
                cursor += 1
            }

            let foundIndices = found
            let nextCursor = cursor
            await MainActor.run { [weak self] in
                guard let self, self.loadGeneration == generation else { return }
                self.scanCursor = nextCursor
                let existing = Set(self.upcomingIndices)
                for idx in foundIndices where !existing.contains(idx) {
                    self.upcomingIndices.append(idx)
                }
                self.isLoadingDeck = false
                self.updateVisibleAssets()
                self.refreshPreheatWindow()
            }
        }
    }

    private func updateVisibleAssets() {
        guard let result = fetchResult else { visibleAssets = []; return }
        var cards: [PHAsset] = []
        cards.reserveCapacity(visibleCardCount)
        for idx in upcomingIndices.prefix(visibleCardCount) where idx < result.count {
            cards.append(result.object(at: idx))
        }
        visibleAssets = cards
    }

    private func refreshPreheatWindow() {
        guard let result = fetchResult, targetPixelSize.width > 1, targetPixelSize.height > 1 else { return }
        var assetsToPreheat: [PHAsset] = []
        assetsToPreheat.reserveCapacity(preheatWindowSize)
        for idx in upcomingIndices.prefix(preheatWindowSize) where idx < result.count {
            assetsToPreheat.append(result.object(at: idx))
        }
        mediaCache.updatePreheatWindow(assets: assetsToPreheat, targetPixelSize: targetPixelSize)
    }
}
