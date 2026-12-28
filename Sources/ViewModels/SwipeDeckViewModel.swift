import CoreGraphics
import Foundation
import Observation
import Photos

/// Immutable read-only wrapper for scanning a `PHFetchResult` snapshot off the main actor.
private struct SendableFetchSnapshot: @unchecked Sendable {
    let fetchResult: PHFetchResult<PHAsset>
}

/// Manages a lazy `PHFetchResult<PHAsset>` window for a single swipe section with full v2 support:
/// - 5 sort modes (Newest, Oldest, Largest, Smallest, Randomize/Shuffle + Re-Shuffle)
/// - Time-Machine date filtering (`All Time`, `This Month`, `On This Day`, `Throwback`, Year, Month)
/// - Zero `[PHAsset]` full-library materialization (only integer index ordering + tiny 12-item rolling window)
/// - Sliding 8-asset `PHCachingImageManager` preheat window & multi-step session Undo.
@MainActor
@Observable
final class SwipeDeckViewModel {
    // MARK: - Constants

    private let visibleCardCount = 3
    private let preheatWindowSize = 8
    private let indexBufferCapacity = 12
    private let syncScanBudget = 256

    // MARK: - Dependencies

    let section: MediaSection
    private let libraryStore: PhotoLibraryStore
    private let mediaCache: MediaCacheManager

    // MARK: - Observed State

    private(set) var visibleAssets: [PHAsset] = []
    private(set) var totalCount: Int = 0
    private(set) var sortOrder: SortOrder
    private(set) var timeFilter: TimeFilter = .allTime
    private(set) var undoStack: [UndoEntry] = []
    private(set) var isLoadingDeck: Bool = false

    // Async size-sorting progress (Largest First / Smallest First)
    private(set) var isScanningFileSizes: Bool = false
    private(set) var sizeScanCompleted: Int = 0
    private(set) var sizeScanTotal: Int = 0

    // Scoped reviewed counter when a Time-Machine filter is active
    private var filteredReviewedCount: Int?

    // MARK: - Lazy Cursor State

    private var fetchResult: PHFetchResult<PHAsset>?
    private var customIndexOrder: [Int]?
    private var scanCursor: Int = 0
    private var upcomingIndices: [Int] = []
    private var targetPixelSize: CGSize = .zero
    private var loadGeneration: Int = 0
    private var backgroundScanTask: Task<Void, Never>?
    private var sizeSortTask: Task<Void, Never>?
    private var scopedCountTask: Task<Void, Never>?
    private var lastSyncedRevision: Int = -1

    // MARK: - Computed Progress

    var canUndo: Bool {
        !undoStack.isEmpty
    }

    var activeAsset: PHAsset? {
        visibleAssets.first
    }

    var reviewedCount: Int {
        if timeFilter.isActive {
            return min(filteredReviewedCount ?? 0, totalCount)
        }
        return libraryStore.reviewedCount(for: section)
    }

    var sizeScanProgress: Double {
        guard sizeScanTotal > 0 else { return 0 }
        return min(1.0, Double(sizeScanCompleted) / Double(sizeScanTotal))
    }

    var isSectionCompleted: Bool {
        totalCount > 0 && visibleAssets.isEmpty && !isLoadingDeck && !isScanningFileSizes
    }

    var isSectionEmpty: Bool {
        totalCount == 0 && !isLoadingDeck && !isScanningFileSizes
    }

    /// 1-based current index displayed in the header (`current / total`).
    var currentDisplayPosition: Int {
        guard totalCount > 0 else { return 0 }
        if isSectionCompleted {
            return totalCount
        }
        return min(reviewedCount + 1, totalCount)
    }

    var progressFraction: Double {
        guard totalCount > 0 else { return 0 }
        if isSectionCompleted { return 1.0 }
        return min(1.0, Double(reviewedCount) / Double(totalCount))
    }

    // MARK: - Init

    init(
        section: MediaSection,
        libraryStore: PhotoLibraryStore,
        mediaCache: MediaCacheManager = .shared
    ) {
        self.section = section
        self.libraryStore = libraryStore
        self.mediaCache = mediaCache
        self.sortOrder = libraryStore.sortOrder(for: section)
    }

    // MARK: - Lifecycle & Reloading

    func loadIfNeeded() {
        if fetchResult == nil {
            reloadDeck(clearUndo: true)
        } else {
            syncWithLibraryRevisionIfNeeded()
        }
    }

    func syncWithLibraryRevisionIfNeeded() {
        let currentRevision = libraryStore.libraryChangeRevision
        guard currentRevision != lastSyncedRevision else { return }
        reloadDeck(clearUndo: true)
    }

    func reloadDeck(clearUndo: Bool) {
        cancelBackgroundTasks()
        loadGeneration += 1

        if clearUndo {
            undoStack.removeAll()
        }

        mediaCache.stopAllCaching()

        let result = libraryStore.fetchAssets(for: section, sortOrder: sortOrder, timeFilter: timeFilter)
        fetchResult = result
        totalCount = result.count
        scanCursor = 0
        customIndexOrder = nil
        upcomingIndices.removeAll()
        visibleAssets = []
        lastSyncedRevision = libraryStore.libraryChangeRevision

        if timeFilter.isActive {
            filteredReviewedCount = 0
            computeScopedReviewedCount(for: result, generation: loadGeneration)
        } else {
            filteredReviewedCount = nil
        }

        guard result.count > 0 else {
            isLoadingDeck = false
            isScanningFileSizes = false
            return
        }

        switch sortOrder {
        case .newestFirst, .oldestFirst:
            refillBuffer()

        case .randomized:
            // Shuffle integer indices only (~400 KB for 50k items; zero PHAsset array allocation).
            var shuffled = Array(0 ..< result.count)
            shuffled.shuffle()
            customIndexOrder = shuffled
            refillBuffer()

        case .largestFirst, .smallestFirst:
            startAsyncFileSizeSort(for: result, ascending: sortOrder == .smallestFirst, generation: loadGeneration)
        }
    }

    func setSortOrder(_ order: SortOrder) {
        if sortOrder == order {
            if order == .randomized {
                reshuffle()
            }
            return
        }
        HapticsManager.shared.buttonTap()
        sortOrder = order
        libraryStore.setSortOrder(order, for: section)
        reloadDeck(clearUndo: true)
    }

    func reshuffle() {
        HapticsManager.shared.buttonTap()
        if sortOrder != .randomized {
            sortOrder = .randomized
            libraryStore.setSortOrder(.randomized, for: section)
        }
        reloadDeck(clearUndo: true)
    }

    func setTimeFilter(_ filter: TimeFilter) {
        guard timeFilter != filter else { return }
        HapticsManager.shared.buttonTap()
        timeFilter = filter
        reloadDeck(clearUndo: true)
    }

    func clearTimeFilter() {
        setTimeFilter(.allTime)
    }

    func cancelSizeScan() {
        HapticsManager.shared.buttonTap()
        sizeSortTask?.cancel()
        sizeSortTask = nil
        isScanningFileSizes = false
        sortOrder = .newestFirst
        libraryStore.setSortOrder(.newestFirst, for: section)
        reloadDeck(clearUndo: true)
    }

    func resetSectionProgress() {
        HapticsManager.shared.buttonTap()
        libraryStore.resetProgress(for: section)
        reloadDeck(clearUndo: true)
    }

    func updateCardPointSize(_ pointSize: CGSize, displayScale: CGFloat) {
        guard pointSize.width > 1, pointSize.height > 1 else { return }
        let pixelSize = MediaCacheManager.pixelSize(for: pointSize, displayScale: displayScale)
        if abs(pixelSize.width - targetPixelSize.width) > 2
            || abs(pixelSize.height - targetPixelSize.height) > 2
        {
            targetPixelSize = pixelSize
            refreshPreheatWindow()
        }
    }

    func cleanupCaching() {
        cancelBackgroundTasks()
        mediaCache.stopAllCaching()
    }

    private func cancelBackgroundTasks() {
        backgroundScanTask?.cancel()
        backgroundScanTask = nil
        sizeSortTask?.cancel()
        sizeSortTask = nil
        scopedCountTask?.cancel()
        scopedCountTask = nil
        isScanningFileSizes = false
    }

    // MARK: - Swipe & Undo Actions

    func commitSwipe(_ decision: SwipeDecision) {
        guard let result = fetchResult,
              let currentIndex = upcomingIndices.first,
              currentIndex < result.count
        else {
            return
        }

        let asset = result.object(at: currentIndex)
        let assetID = asset.localIdentifier

        upcomingIndices.removeFirst()
        undoStack.append(UndoEntry(assetIndex: currentIndex, assetID: assetID, decision: decision))
        libraryStore.recordSwipe(assetID: assetID, decision: decision, in: section, asset: asset)

        if let currentScoped = filteredReviewedCount {
            filteredReviewedCount = min(totalCount, currentScoped + 1)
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
            else {
                continue
            }

            libraryStore.revertSwipe(assetID: last.assetID, decision: last.decision, in: section)
            if let currentScoped = filteredReviewedCount {
                filteredReviewedCount = max(0, currentScoped - 1)
            }

            upcomingIndices.removeAll { $0 == last.assetIndex }
            upcomingIndices.insert(last.assetIndex, at: 0)

            HapticsManager.shared.undo()
            updateVisibleAssets()
            refreshPreheatWindow()
            return
        }
    }

    // MARK: - Async File Size Scan & Index Sort (Largest / Smallest First)

    private func startAsyncFileSizeSort(
        for result: PHFetchResult<PHAsset>,
        ascending: Bool,
        generation: Int
    ) {
        let total = result.count
        isScanningFileSizes = true
        isLoadingDeck = false
        sizeScanCompleted = 0
        sizeScanTotal = total

        let snapshot = SendableFetchSnapshot(fetchResult: result)
        let cachedSizes = libraryStore.allCachedFileSizesSnapshot()

        sizeSortTask?.cancel()
        sizeSortTask = Task.detached(priority: .userInitiated) {
            var pairs: [(index: Int, bytes: Int64)] = []
            pairs.reserveCapacity(total)
            var newlyComputed: [String: Int64] = [:]

            let batchSize = 160
            var idx = 0
            while idx < total {
                if Task.isCancelled { return }
                let end = min(idx + batchSize, total)

                autoreleasepool {
                    for i in idx..<end {
                        let asset = snapshot.fetchResult.object(at: i)
                        let id = asset.localIdentifier
                        if let cached = cachedSizes[id], cached > 0 {
                            pairs.append((i, cached))
                        } else {
                            let computed = FileSizeCacheStore.computeAssetByteSize(asset)
                            pairs.append((i, computed))
                            if computed > 0 {
                                newlyComputed[id] = computed
                            }
                        }
                    }
                }

                idx = end
                let progressDone = idx
                await MainActor.run { [weak self] in
                    guard let self, self.loadGeneration == generation else { return }
                    self.sizeScanCompleted = progressDone
                }
            }

            if Task.isCancelled { return }

            // Sort known sizes (> 0) first; push unknown 0-byte iCloud stubs to the end.
            pairs.sort { lhs, rhs in
                let lhsKnown = lhs.bytes > 0
                let rhsKnown = rhs.bytes > 0
                if lhsKnown != rhsKnown {
                    return lhsKnown
                }
                if !lhsKnown {
                    return lhs.index < rhs.index
                }
                if lhs.bytes == rhs.bytes {
                    return lhs.index < rhs.index
                }
                return ascending ? (lhs.bytes < rhs.bytes) : (lhs.bytes > rhs.bytes)
            }

            let sortedIndices = pairs.map(\.index)
            let discoveredMap = newlyComputed

            await MainActor.run { [weak self] in
                guard let self, self.loadGeneration == generation else { return }
                if !discoveredMap.isEmpty {
                    self.libraryStore.mergeComputedFileSizes(discoveredMap)
                }
                self.customIndexOrder = sortedIndices
                self.scanCursor = 0
                self.isScanningFileSizes = false
                self.refillBuffer()
            }
        }
    }

    // MARK: - Scoped Reviewed Counter (Active Time Filter)

    private func computeScopedReviewedCount(for result: PHFetchResult<PHAsset>, generation: Int) {
        let reviewedSet = libraryStore.reviewedIDs(for: section)
        guard !reviewedSet.isEmpty else {
            filteredReviewedCount = 0
            return
        }

        let snapshot = SendableFetchSnapshot(fetchResult: result)
        scopedCountTask?.cancel()
        scopedCountTask = Task.detached(priority: .utility) {
            var count = 0
            let total = snapshot.fetchResult.count
            var idx = 0
            while idx < total {
                if Task.isCancelled { return }
                let end = min(idx + 500, total)
                autoreleasepool {
                    for i in idx..<end {
                        if reviewedSet.contains(snapshot.fetchResult.object(at: i).localIdentifier) {
                            count += 1
                        }
                    }
                }
                idx = end
            }

            let finalCount = count
            await MainActor.run { [weak self] in
                guard let self, self.loadGeneration == generation else { return }
                self.filteredReviewedCount = finalCount
            }
        }
    }

    // MARK: - Lazy Rolling Index Buffer

    private func effectiveCursorLimit(for result: PHFetchResult<PHAsset>) -> Int {
        customIndexOrder?.count ?? result.count
    }

    private func resolveFetchIndex(at cursor: Int) -> Int {
        if let customIndexOrder, cursor < customIndexOrder.count {
            return customIndexOrder[cursor]
        }
        return cursor
    }

    private func refillBuffer() {
        guard let result = fetchResult else {
            isLoadingDeck = false
            return
        }

        let cursorLimit = effectiveCursorLimit(for: result)

        var scannedSteps = 0
        while upcomingIndices.count < indexBufferCapacity
            && scanCursor < cursorLimit
            && scannedSteps < syncScanBudget
        {
            let fetchIdx = resolveFetchIndex(at: scanCursor)
            if fetchIdx < result.count {
                let asset = result.object(at: fetchIdx)
                if !libraryStore.isExcludedFromDeck(assetID: asset.localIdentifier, section: section) {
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

        if visibleAssets.isEmpty {
            isLoadingDeck = true
        }

        let neededCount = indexBufferCapacity - upcomingIndices.count
        let startCursor = scanCursor
        let generation = loadGeneration
        let snapshot = SendableFetchSnapshot(fetchResult: result)
        let indexOrderSnapshot = customIndexOrder
        let excludedIDs = libraryStore.reviewedIDs(for: section).union(libraryStore.trashQueueSet)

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
                    if !excludedIDs.contains(id) {
                        found.append(fetchIdx)
                    }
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
        guard let result = fetchResult else {
            visibleAssets = []
            return
        }

        var cards: [PHAsset] = []
        cards.reserveCapacity(visibleCardCount)
        for index in upcomingIndices.prefix(visibleCardCount) where index < result.count {
            cards.append(result.object(at: index))
        }
        visibleAssets = cards
    }

    private func refreshPreheatWindow() {
        guard let result = fetchResult,
              targetPixelSize.width > 1,
              targetPixelSize.height > 1
        else {
            return
        }

        var assetsToPreheat: [PHAsset] = []
        assetsToPreheat.reserveCapacity(preheatWindowSize)
        for index in upcomingIndices.prefix(preheatWindowSize) where index < result.count {
            assetsToPreheat.append(result.object(at: index))
        }
        mediaCache.updatePreheatWindow(assets: assetsToPreheat, targetPixelSize: targetPixelSize)
    }
}
