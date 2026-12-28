import CoreGraphics
import Foundation
import Observation
import Photos

/// Immutable read-only wrapper for scanning a `PHFetchResult` snapshot off the main actor.
private struct SendableFetchSnapshot: @unchecked Sendable {
    let fetchResult: PHFetchResult<PHAsset>
}

/// Manages a lazy `PHFetchResult<PHAsset>` window for any `SwipeDeckSource` (Core Sections + all v3 Smart Snipers):
/// - 5 sort modes (Newest, Oldest, Largest, Smallest, Randomize/Shuffle + Re-Shuffle)
/// - Dedicated stored `shuffledIndexOrder` generated strictly ONCE (never re-shuffled on background/cache updates)
/// - Off-main-thread No-GPS filtering (`location == nil`) using integer indices only
/// - Time-Machine date filtering, sliding 8-asset `PHCachingImageManager` preheat window, and Undo.
@MainActor
@Observable
final class SwipeDeckViewModel {
    // MARK: - Constants

    private let visibleCardCount = 3
    private let preheatWindowSize = 8
    private let indexBufferCapacity = 12
    private let syncScanBudget = 256

    // MARK: - Dependencies

    let source: SwipeDeckSource
    private let libraryStore: PhotoLibraryStore
    private let mediaCache: MediaCacheManager

    // MARK: - Observed State

    private(set) var visibleAssets: [PHAsset] = []
    private(set) var totalCount: Int = 0
    private(set) var sortOrder: SortOrder
    private(set) var timeFilter: TimeFilter = .allTime
    private(set) var noGPSFilter: NoGPSFilterMode = .allNoGPS
    private(set) var undoStack: [UndoEntry] = []
    private(set) var isLoadingDeck: Bool = false

    // Async scanning progress (Largest/Smallest size sort OR No-GPS location scan)
    private(set) var isRunningBackgroundIndexScan: Bool = false
    private(set) var scanBannerTitle: String = ""
    private(set) var scanBannerSubtitle: String = ""
    private(set) var scanCompleted: Int = 0
    private(set) var scanTotal: Int = 0
    private(set) var canCancelScanToNewest: Bool = false

    // Scoped reviewed counter when a Time-Machine or non-core sniper filter is active
    private var scopedReviewedCount: Int?

    // MARK: - Lazy Cursor State

    private var fetchResult: PHFetchResult<PHAsset>?
    /// Dedicated stored index orders generated ONLY on explicit mode/filter change or Re-Shuffle.
    private var baseFilteredIndices: [Int]?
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

    // MARK: - Computed Progress

    var canUndo: Bool {
        !undoStack.isEmpty
    }

    var activeAsset: PHAsset? {
        visibleAssets.first
    }

    var reviewedCount: Int {
        if let scopedReviewedCount {
            return min(scopedReviewedCount, totalCount)
        }
        return libraryStore.reviewedCount(for: source, total: totalCount)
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

    // MARK: - Init

    init(
        source: SwipeDeckSource,
        libraryStore: PhotoLibraryStore,
        mediaCache: MediaCacheManager? = nil
    ) {
        self.source = source
        self.libraryStore = libraryStore
        self.mediaCache = mediaCache ?? .shared
        self.sortOrder = libraryStore.sortOrder(for: source)
    }

    // MARK: - Lifecycle & Structural Reconciliation

    func loadIfNeeded() {
        if fetchResult == nil {
            reloadDeck(clearUndo: true)
        } else {
            syncWithLibraryRevisionIfNeeded()
        }
    }

    /// Reconciles structural Photo Library changes (e.g., Trash Review batch deletion) WITHOUT
    /// regenerating `shuffledIndexOrder`, resetting `scanCursor`, or replacing the active locked card
    /// unless that exact active card itself was deleted.
    func syncWithLibraryRevisionIfNeeded() {
        let currentRevision = libraryStore.libraryChangeRevision
        guard currentRevision != lastSyncedRevision else { return }
        lastSyncedRevision = currentRevision

        guard let existingFetch = fetchResult else {
            reloadDeck(clearUndo: true)
            return
        }

        if source != .noGPSJunk {
            let latestCount = libraryStore.fetchAssets(
                for: source,
                sortOrder: sortOrder,
                timeFilter: timeFilter,
                noGPSFilter: noGPSFilter
            ).count
            totalCount = latestCount

            if visibleAssets.isEmpty && latestCount > 0 && !isLoadingDeck && !isRunningBackgroundIndexScan {
                reloadDeck(clearUndo: true)
                return
            }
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

        if clearUndo {
            undoStack.removeAll()
        }

        mediaCache.stopAllCaching()

        let result = libraryStore.fetchAssets(
            for: source,
            sortOrder: sortOrder,
            timeFilter: timeFilter,
            noGPSFilter: noGPSFilter
        )
        fetchResult = result
        baseFilteredIndices = nil
        shuffledIndexOrder = []
        sizeSortedIndexOrder = []
        scanCursor = 0
        upcomingIndices.removeAll()
        visibleAssets = []
        lastSyncedRevision = libraryStore.libraryChangeRevision

        if source == .noGPSJunk {
            totalCount = 0
            scopedReviewedCount = 0
            startNoGPSPipeline(for: result, generation: loadGeneration)
            return
        }

        totalCount = result.count
        if timeFilter.isActive || source.coreSection == nil {
            scopedReviewedCount = 0
            computeScopedReviewedCount(for: result, restrictedIndices: nil, generation: loadGeneration)
        } else {
            scopedReviewedCount = nil
        }

        guard result.count > 0 else {
            isLoadingDeck = false
            isRunningBackgroundIndexScan = false
            return
        }

        applySortModeAndBegin(for: result, restrictedIndices: nil, generation: loadGeneration)
    }

    private func applySortModeAndBegin(
        for result: PHFetchResult<PHAsset>,
        restrictedIndices: [Int]?,
        generation: Int
    ) {
        let count = restrictedIndices?.count ?? result.count
        guard count > 0 else {
            isLoadingDeck = false
            isRunningBackgroundIndexScan = false
            return
        }

        switch sortOrder {
        case .newestFirst, .oldestFirst:
            baseFilteredIndices = restrictedIndices
            refillBuffer()

        case .randomized:
            // Generate shuffled integer indices STRICTLY ONCE here (~400 KB for 50k items).
            var indices = restrictedIndices ?? Array(0 ..< result.count)
            indices.shuffle()
            shuffledIndexOrder = indices
            refillBuffer()

        case .largestFirst, .smallestFirst:
            startAsyncFileSizeSort(
                for: result,
                restrictedIndices: restrictedIndices,
                ascending: sortOrder == .smallestFirst,
                generation: generation
            )
        }
    }

    // MARK: - User Controls

    func setSortOrder(_ order: SortOrder) {
        if sortOrder == order {
            if order == .randomized {
                reshuffle()
            }
            return
        }
        HapticsManager.shared.buttonTap()
        sortOrder = order
        libraryStore.setSortOrder(order, for: source)
        reloadDeck(clearUndo: true)
    }

    func reshuffle() {
        HapticsManager.shared.buttonTap()
        if sortOrder != .randomized {
            sortOrder = .randomized
            libraryStore.setSortOrder(.randomized, for: source)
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

    func setNoGPSFilter(_ filter: NoGPSFilterMode) {
        guard noGPSFilter != filter else { return }
        HapticsManager.shared.buttonTap()
        noGPSFilter = filter
        reloadDeck(clearUndo: true)
    }

    func cancelSizeScan() {
        HapticsManager.shared.buttonTap()
        indexBuildTask?.cancel()
        indexBuildTask = nil
        isRunningBackgroundIndexScan = false
        sortOrder = .newestFirst
        libraryStore.setSortOrder(.newestFirst, for: source)
        reloadDeck(clearUndo: true)
    }

    func resetSectionProgress() {
        HapticsManager.shared.buttonTap()
        libraryStore.resetProgress(for: source)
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
        indexBuildTask?.cancel()
        indexBuildTask = nil
        scopedCountTask?.cancel()
        scopedCountTask = nil
        isRunningBackgroundIndexScan = false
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
        libraryStore.recordSwipe(assetID: assetID, decision: decision, in: source, asset: asset)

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
            else {
                continue
            }

            libraryStore.revertSwipe(assetID: last.assetID, decision: last.decision, in: source)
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

    // MARK: - Off-Main No-GPS Pipeline (`location == nil`)

    private func startNoGPSPipeline(for result: PHFetchResult<PHAsset>, generation: Int) {
        let total = result.count
        guard total > 0 else {
            totalCount = 0
            isRunningBackgroundIndexScan = false
            return
        }

        isRunningBackgroundIndexScan = true
        canCancelScanToNewest = false
        scanBannerTitle = "Finding Saved / No-GPS media…"
        scanBannerSubtitle = "Scanning for downloads, memes & saves without camera GPS metadata."
        scanCompleted = 0
        scanTotal = total

        let snapshot = SendableFetchSnapshot(fetchResult: result)
        let reviewedSet = libraryStore.reviewedIDs(for: source)

        indexBuildTask?.cancel()
        indexBuildTask = Task.detached(priority: .userInitiated) {
            var matchingIndices: [Int] = []
            var reviewedMatches = 0
            let batchSize = 500
            var idx = 0

            while idx < total {
                if Task.isCancelled { return }
                let end = min(idx + batchSize, total)
                autoreleasepool {
                    for i in idx..<end {
                        let asset = snapshot.fetchResult.object(at: i)
                        if asset.location == nil {
                            matchingIndices.append(i)
                            if reviewedSet.contains(asset.localIdentifier) {
                                reviewedMatches += 1
                            }
                        }
                    }
                }
                idx = end
                let done = idx
                await MainActor.run { [weak self] in
                    guard let self, self.loadGeneration == generation else { return }
                    self.scanCompleted = done
                }
            }

            if Task.isCancelled { return }
            let finalIndices = matchingIndices
            let finalReviewed = reviewedMatches

            await MainActor.run { [weak self] in
                guard let self, self.loadGeneration == generation else { return }
                self.totalCount = finalIndices.count
                self.scopedReviewedCount = finalReviewed
                self.isRunningBackgroundIndexScan = false
                self.applySortModeAndBegin(
                    for: result,
                    restrictedIndices: finalIndices,
                    generation: generation
                )
            }
        }
    }

    // MARK: - Async File Size Scan & Index Sort (Largest / Smallest First)

    private func startAsyncFileSizeSort(
        for result: PHFetchResult<PHAsset>,
        restrictedIndices: [Int]?,
        ascending: Bool,
        generation: Int
    ) {
        let candidateIndices = restrictedIndices ?? Array(0 ..< result.count)
        let total = candidateIndices.count
        isRunningBackgroundIndexScan = true
        canCancelScanToNewest = true
        scanBannerTitle = "Sorting by \(sortOrder.shortTitle)…"
        scanBannerSubtitle = "Sizes are cached locally so future sorts are near-instant."
        isLoadingDeck = false
        scanCompleted = 0
        scanTotal = total

        let snapshot = SendableFetchSnapshot(fetchResult: result)
        let cachedSizes = libraryStore.allCachedFileSizesSnapshot()

        indexBuildTask?.cancel()
        indexBuildTask = Task.detached(priority: .userInitiated) {
            var pairs: [(index: Int, bytes: Int64)] = []
            pairs.reserveCapacity(total)
            var newlyComputed: [String: Int64] = [:]

            let batchSize = 160
            var pos = 0
            while pos < total {
                if Task.isCancelled { return }
                let end = min(pos + batchSize, total)

                autoreleasepool {
                    for p in pos..<end {
                        let fetchIdx = candidateIndices[p]
                        let asset = snapshot.fetchResult.object(at: fetchIdx)
                        let id = asset.localIdentifier
                        if let cached = cachedSizes[id], cached > 0 {
                            pairs.append((fetchIdx, cached))
                        } else {
                            let computed = FileSizeCacheStore.computeAssetByteSize(asset)
                            pairs.append((fetchIdx, computed))
                            if computed > 0 {
                                newlyComputed[id] = computed
                            }
                        }
                    }
                }

                pos = end
                let progressDone = pos
                await MainActor.run { [weak self] in
                    guard let self, self.loadGeneration == generation else { return }
                    self.scanCompleted = progressDone
                }
            }

            if Task.isCancelled { return }

            pairs.sort { lhs, rhs in
                let lhsKnown = lhs.bytes > 0
                let rhsKnown = rhs.bytes > 0
                if lhsKnown != rhsKnown { return lhsKnown }
                if !lhsKnown { return lhs.index < rhs.index }
                if lhs.bytes == rhs.bytes { return lhs.index < rhs.index }
                return ascending ? (lhs.bytes < rhs.bytes) : (lhs.bytes > rhs.bytes)
            }

            let sortedIndices = pairs.map(\.index)
            let discoveredMap = newlyComputed

            await MainActor.run { [weak self] in
                guard let self, self.loadGeneration == generation else { return }
                if !discoveredMap.isEmpty {
                    self.libraryStore.mergeComputedFileSizes(discoveredMap)
                }
                self.sizeSortedIndexOrder = sortedIndices
                self.scanCursor = 0
                self.isRunningBackgroundIndexScan = false
                self.refillBuffer()
            }
        }
    }

    // MARK: - Scoped Reviewed Counter

    private func computeScopedReviewedCount(
        for result: PHFetchResult<PHAsset>,
        restrictedIndices: [Int]?,
        generation: Int
    ) {
        let reviewedSet = libraryStore.reviewedIDs(for: source)
        guard !reviewedSet.isEmpty else {
            scopedReviewedCount = 0
            return
        }

        let snapshot = SendableFetchSnapshot(fetchResult: result)
        scopedCountTask?.cancel()
        scopedCountTask = Task.detached(priority: .utility) {
            var count = 0
            let total = restrictedIndices?.count ?? snapshot.fetchResult.count
            var pos = 0
            while pos < total {
                if Task.isCancelled { return }
                let end = min(pos + 500, total)
                autoreleasepool {
                    for p in pos..<end {
                        let fetchIdx = restrictedIndices?[p] ?? p
                        if reviewedSet.contains(snapshot.fetchResult.object(at: fetchIdx).localIdentifier) {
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

    // MARK: - Lazy Rolling Index Buffer

    private var activeCustomIndexOrder: [Int]? {
        switch sortOrder {
        case .randomized:
            return shuffledIndexOrder.isEmpty ? nil : shuffledIndexOrder
        case .largestFirst, .smallestFirst:
            return sizeSortedIndexOrder.isEmpty ? nil : sizeSortedIndexOrder
        case .newestFirst, .oldestFirst:
            return baseFilteredIndices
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
        guard let result = fetchResult else {
            isLoadingDeck = false
            return
        }

        let cursorLimit = effectiveCursorLimit(for: result)
        let deletedIDs = libraryStore.recentlyDeletedAssetIDs

        var scannedSteps = 0
        while upcomingIndices.count < indexBufferCapacity
            && scanCursor < cursorLimit
            && scannedSteps < syncScanBudget
        {
            let fetchIdx = resolveFetchIndex(at: scanCursor)
            if fetchIdx < result.count {
                let asset = result.object(at: fetchIdx)
                let id = asset.localIdentifier
                if !deletedIDs.contains(id) && !libraryStore.isExcludedFromDeck(assetID: id, source: source) {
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
        let indexOrderSnapshot = activeCustomIndexOrder
        let excludedIDs = libraryStore.reviewedIDs(for: source)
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
