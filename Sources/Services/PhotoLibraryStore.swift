import Foundation
import Observation
import Photos
import UIKit

/// Result of attempting a single native PhotoKit batch deletion from the Trash Queue.
enum BatchDeletionOutcome: Sendable {
    case deleted(count: Int)
    case cancelled
    case nothingToDelete
    case failed(String)
}

/// Bridge object conforming to `PHPhotoLibraryChangeObserver` without requiring
/// `PhotoLibraryStore` itself to inherit from `NSObject`.
private final class LibraryChangeObserverBridge: NSObject, PHPhotoLibraryChangeObserver {
    private let onLibraryChange: @Sendable () -> Void

    init(onLibraryChange: @escaping @Sendable () -> Void) {
        self.onLibraryChange = onLibraryChange
        super.init()
    }

    func photoLibraryDidChange(_ changeInstance: PHChange) {
        onLibraryChange()
    }

    deinit {
        PHPhotoLibrary.shared().unregisterChangeObserver(self)
    }
}

/// Central `@MainActor` store coordinating PhotoKit authorization, lazy section queries,
/// reviewed progress, persistent Trash Queue, and native batch deletion.
@MainActor
@Observable
final class PhotoLibraryStore {
    // MARK: - Observed UI State

    private(set) var authorizationStatus: PHAuthorizationStatus
    private(set) var sectionCounts: [MediaSection: Int] = [:]
    private(set) var reviewedIDsBySection: [MediaSection: Set<String>] = [:]
    private(set) var trashQueueOrder: [String] = []
    private(set) var trashQueueSet: Set<String> = []
    private(set) var sortOrderBySection: [MediaSection: SortOrder] = [:]
    private(set) var libraryChangeRevision: Int = 0
    private(set) var isInitialized: Bool = false
    private(set) var isPerformingDeletion: Bool = false

    /// Brief post-deletion confirmation banner shown across the app.
    var deletionBannerMessage: String?

    // MARK: - Private Dependencies

    private let persistenceStore: PersistenceStore
    private var changeObserver: LibraryChangeObserverBridge?
    private var bannerDismissTask: Task<Void, Never>?
    private var isRegisteredObserver = false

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

    init(persistenceStore: PersistenceStore = PersistenceStore()) {
        self.persistenceStore = persistenceStore
        self.authorizationStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)

        for section in MediaSection.allCases {
            sectionCounts[section] = 0
            reviewedIDsBySection[section] = []
            sortOrderBySection[section] = .newestFirst
        }
    }

    /// Loads persisted JSON state and initializes PhotoKit observation & counts.
    func bootstrap() async {
        guard !isInitialized else { return }

        let saved = await persistenceStore.load()
        applyLoadedState(saved)
        isInitialized = true

        refreshAuthorizationStatus()
        if hasPhotoAccess {
            registerChangeObserverIfNeeded()
            refreshSectionCounts()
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
        let observer = LibraryChangeObserverBridge { [weak self] in
            Task { @MainActor [weak self] in
                self?.handleExternalLibraryChange()
            }
        }
        PHPhotoLibrary.shared().register(observer)
        self.changeObserver = observer
        self.isRegisteredObserver = true
    }

    private func handleExternalLibraryChange() {
        refreshAuthorizationStatus()
        guard hasPhotoAccess else { return }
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
            NSSortDescriptor(key: "creationDate", ascending: sortOrder.isAscending)
        ]
        options.includeHiddenAssets = false
        options.includeAllBurstAssets = false
        return options
    }

    /// Returns a lazy `PHFetchResult<PHAsset>` tailored to the requested section and sort order.
    func fetchAssets(for section: MediaSection, sortOrder: SortOrder) -> PHFetchResult<PHAsset> {
        let options = makeBaseFetchOptions(sortOrder: sortOrder)

        switch section {
        case .allMedia:
            options.predicate = NSPredicate(
                format: "mediaType == %d OR mediaType == %d",
                PHAssetMediaType.image.rawValue,
                PHAssetMediaType.video.rawValue
            )
            return PHAsset.fetchAssets(with: options)

        case .videos:
            return PHAsset.fetchAssets(with: .video, options: options)

        case .photos:
            // Exclude screenshots so Photos and Screenshots never overlap.
            // PhotoKit predicates expect singular "mediaSubtype" for PHAssetMediaSubtype bitmask queries.
            options.predicate = NSPredicate(
                format: "(mediaSubtype & %d) == 0",
                PHAssetMediaSubtype.photoScreenshot.rawValue
            )
            return PHAsset.fetchAssets(with: .image, options: options)

        case .screenshots:
            let collections = PHAssetCollection.fetchAssetCollections(
                with: .smartAlbum,
                subtype: .smartAlbumScreenshots,
                options: nil
            )
            if let screenshotsAlbum = collections.firstObject {
                let smartAlbumResult = PHAsset.fetchAssets(in: screenshotsAlbum, options: options)
                if smartAlbumResult.count > 0 {
                    return smartAlbumResult
                }
            }

            // Fallback to .photoScreenshot subtype filtering when the smart album is missing
            // or empty (for example under Limited Photo Library access).
            let fallbackOptions = makeBaseFetchOptions(sortOrder: sortOrder)
            fallbackOptions.predicate = NSPredicate(
                format: "(mediaSubtype & %d) != 0",
                PHAssetMediaSubtype.photoScreenshot.rawValue
            )
            return PHAsset.fetchAssets(with: .image, options: fallbackOptions)
        }
    }

    /// Updates live counts for all four sections using lazy `PHFetchResult.count` queries.
    func refreshSectionCounts() {
        guard hasPhotoAccess else { return }
        for section in MediaSection.allCases {
            let result = fetchAssets(for: section, sortOrder: sortOrder(for: section))
            sectionCounts[section] = result.count
        }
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

    func recordSwipe(assetID: String, decision: SwipeDecision, in section: MediaSection) {
        var set = reviewedIDsBySection[section] ?? []
        set.insert(assetID)
        reviewedIDsBySection[section] = set

        if decision == .trash && !trashQueueSet.contains(assetID) {
            trashQueueSet.insert(assetID)
            trashQueueOrder.append(assetID)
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

    func removeFromTrashQueue(assetID: String, persist: Bool = true) {
        guard trashQueueSet.remove(assetID) != nil else { return }
        trashQueueOrder.removeAll { $0 == assetID }
        if persist {
            schedulePersistence()
        }
    }

    func clearTrashQueue() {
        guard !trashQueueOrder.isEmpty else { return }
        trashQueueOrder.removeAll()
        trashQueueSet.removeAll()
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
        guard !isPerformingDeletion else { return .cancelled }

        let queuedIDs = trashQueueOrder
        guard !queuedIDs.isEmpty else { return .nothingToDelete }

        let assetsToDelete = PHAsset.fetchAssets(withLocalIdentifiers: queuedIDs, options: nil)
        let deletableCount = assetsToDelete.count

        // If every queued asset was already removed outside SwipeClean, clean up state silently.
        guard deletableCount > 0 else {
            purgeIDsFromAllState(Set(queuedIDs))
            await flushPersistenceImmediately()
            refreshSectionCounts()
            libraryChangeRevision += 1
            return .nothingToDelete
        }

        isPerformingDeletion = true
        defer { isPerformingDeletion = false }

        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.deleteAssets(assetsToDelete)
            }

            purgeIDsFromAllState(Set(queuedIDs))
            await flushPersistenceImmediately()
            refreshSectionCounts()
            libraryChangeRevision += 1

            let noun = deletableCount == 1 ? "item" : "items"
            showDeletionBanner(
                "Deleted \(deletableCount) \(noun) — Moved to Recently Deleted. Empty Recently Deleted in Apple Photos to reclaim storage immediately."
            )
            HapticsManager.shared.deletionSucceeded()
            return .deleted(count: deletableCount)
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
            reviewedBySection: reviewedDict,
            trashQueue: trashQueueOrder,
            sortOrderBySection: sortDict
        )
    }

    private func applyLoadedState(_ state: PersistedState) {
        for section in MediaSection.allCases {
            let ids = state.reviewedBySection[section.rawValue] ?? []
            reviewedIDsBySection[section] = Set(ids)
            sortOrderBySection[section] = state.sortOrderBySection[section.rawValue] ?? .newestFirst
        }

        // Deduplicate while preserving insertion order.
        var seen = Set<String>()
        var ordered: [String] = []
        for id in state.trashQueue where seen.insert(id).inserted {
            ordered.append(id)
        }
        trashQueueOrder = ordered
        trashQueueSet = seen
    }

    private func purgeIDsFromAllState(_ removedIDs: Set<String>) {
        guard !removedIDs.isEmpty else { return }

        trashQueueSet.subtract(removedIDs)
        trashQueueOrder.removeAll { removedIDs.contains($0) }

        for section in MediaSection.allCases {
            if var sectionSet = reviewedIDsBySection[section], !sectionSet.isEmpty {
                sectionSet.subtract(removedIDs)
                reviewedIDsBySection[section] = sectionSet
            }
        }
    }

    /// Removes identifiers that no longer exist in the library (e.g. deleted in Apple Photos)
    /// without ever iterating the full Photo Library. Only runs under full `.authorized` access
    /// so toggling Limited Access never discards previously tracked progress.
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
