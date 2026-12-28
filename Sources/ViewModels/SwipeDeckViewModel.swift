import CoreGraphics
import Foundation
import Observation
import Photos

/// Immutable read-only wrapper for scanning a `PHFetchResult` snapshot off the main actor
/// when resuming deep into a large reviewed library.
private struct SendableFetchSnapshot: @unchecked Sendable {
    let fetchResult: PHFetchResult<PHAsset>
}

/// Manages a lazy `PHFetchResult<PHAsset>` window for a single swipe section:
/// maintains only a tiny rolling buffer of indices, drives `MediaCacheManager`'s
/// 6-8 asset sliding preheat window, and supports multi-step session Undo.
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
    private(set) var undoStack: [UndoEntry] = []
    private(set) var isLoadingDeck: Bool = false

    // MARK: - Lazy Cursor State

    private var fetchResult: PHFetchResult<PHAsset>?
    private var scanCursor: Int = 0
    private var upcomingIndices: [Int] = []
    private var targetPixelSize: CGSize = .zero
    private var loadGeneration: Int = 0
    private var backgroundScanTask: Task<Void, Never>?
    private var lastSyncedRevision: Int = -1

    // MARK: - Computed Progress

    var canUndo: Bool {
        !undoStack.isEmpty
    }

    var activeAsset: PHAsset? {
        visibleAssets.first
    }

    var reviewedCount: Int {
        libraryStore.reviewedCount(for: section)
    }

    var isSectionCompleted: Bool {
        totalCount > 0 && visibleAssets.isEmpty && !isLoadingDeck
    }

    var isSectionEmpty: Bool {
        totalCount == 0 && !isLoadingDeck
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
        backgroundScanTask?.cancel()
        backgroundScanTask = nil
        loadGeneration += 1

        if clearUndo {
            undoStack.removeAll()
        }

        mediaCache.stopAllCaching()

        let result = libraryStore.fetchAssets(for: section, sortOrder: sortOrder)
        fetchResult = result
        totalCount = result.count
        scanCursor = 0
        upcomingIndices.removeAll()
        visibleAssets = []
        lastSyncedRevision = libraryStore.libraryChangeRevision

        refillBuffer()
    }

    func toggleSortOrder() {
        let nextOrder = sortOrder.toggled
        setSortOrder(nextOrder)
    }

    func setSortOrder(_ order: SortOrder) {
        guard sortOrder != order else { return }
        HapticsManager.shared.buttonTap()
        sortOrder = order
        libraryStore.setSortOrder(order, for: section)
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
        backgroundScanTask?.cancel()
        backgroundScanTask = nil
        mediaCache.stopAllCaching()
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
        libraryStore.recordSwipe(assetID: assetID, decision: decision, in: section)

        updateVisibleAssets()
        refillBuffer()
    }

    func undoLastSwipe() {
        guard let result = fetchResult else { return }

        while let last = undoStack.popLast() {
            // Re-verify the index still points to the same asset in our current fetchResult.
            guard last.assetIndex >= 0,
                  last.assetIndex < result.count,
                  result.object(at: last.assetIndex).localIdentifier == last.assetID
            else {
                continue
            }

            libraryStore.revertSwipe(assetID: last.assetID, decision: last.decision, in: section)
            upcomingIndices.removeAll { $0 == last.assetIndex }
            upcomingIndices.insert(last.assetIndex, at: 0)

            HapticsManager.shared.undo()
            updateVisibleAssets()
            refreshPreheatWindow()
            return
        }
    }

    // MARK: - Lazy Rolling Index Buffer

    private func refillBuffer() {
        guard let result = fetchResult else {
            isLoadingDeck = false
            return
        }

        // Fast synchronous pass for up to `syncScanBudget` steps so common cases render in 0ms.
        var scannedSteps = 0
        while upcomingIndices.count < indexBufferCapacity
            && scanCursor < result.count
            && scannedSteps < syncScanBudget
        {
            let asset = result.object(at: scanCursor)
            if !libraryStore.isExcludedFromDeck(assetID: asset.localIdentifier, section: section) {
                upcomingIndices.append(scanCursor)
            }
            scanCursor += 1
            scannedSteps += 1
        }

        updateVisibleAssets()
        refreshPreheatWindow()

        // If we still need more indices (e.g., resuming past thousands of already-reviewed photos),
        // continue scanning off the main actor so UI stays locked at 120Hz.
        guard upcomingIndices.count < indexBufferCapacity, scanCursor < result.count else {
            isLoadingDeck = false
            return
        }

        // Only display a loading indicator when we don't yet have even 1 card ready to display.
        if visibleAssets.isEmpty {
            isLoadingDeck = true
        }

        let neededCount = indexBufferCapacity - upcomingIndices.count
        let startCursor = scanCursor
        let generation = loadGeneration
        let snapshot = SendableFetchSnapshot(fetchResult: result)
        let excludedIDs = libraryStore.reviewedIDs(for: section).union(libraryStore.trashQueueSet)

        backgroundScanTask?.cancel()
        backgroundScanTask = Task.detached(priority: .userInitiated) {
            var found: [Int] = []
            found.reserveCapacity(neededCount)
            var cursor = startCursor
            let total = snapshot.fetchResult.count

            while found.count < neededCount && cursor < total {
                if Task.isCancelled { return }
                let id = snapshot.fetchResult.object(at: cursor).localIdentifier
                if !excludedIDs.contains(id) {
                    found.append(cursor)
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
