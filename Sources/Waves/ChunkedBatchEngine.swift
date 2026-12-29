import AVFoundation
import Foundation
import UIKit

/// Media kind persisted per completed item inside `Documents/batch_shrink_queue.json`.
enum BatchMediaKind: String, Codable, Hashable, Sendable {
    case video
    case photo
}

enum PersistedBatchOutcome: Codable, Hashable, Sendable {
    case saved(originalBytes: Int64, compressedBytes: Int64, fps: Double)
    case skipped(reason: String)
    case failed(message: String)
}

struct PersistedBatchRecord: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let resolutionTag: String
    let duration: TimeInterval
    let mediaKind: BatchMediaKind
    let outcome: PersistedBatchOutcome

    init(
        id: String,
        resolutionTag: String,
        duration: TimeInterval,
        mediaKind: BatchMediaKind = .video,
        outcome: PersistedBatchOutcome
    ) {
        self.id = id
        self.resolutionTag = resolutionTag
        self.duration = duration
        self.mediaKind = mediaKind
        self.outcome = outcome
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.resolutionTag = try c.decodeIfPresent(String.self, forKey: .resolutionTag) ?? ""
        self.duration = try c.decodeIfPresent(TimeInterval.self, forKey: .duration) ?? 0
        self.mediaKind = try c.decodeIfPresent(BatchMediaKind.self, forKey: .mediaKind) ?? .video
        self.outcome = try c.decode(PersistedBatchOutcome.self, forKey: .outcome)
    }
}

/// On-disk state for an active or interrupted Wave / Batch Shrink job (`Documents/batch_shrink_queue.json`).
/// 100% backward-compatible with v3 and v4 queue files via `decodeIfPresent`.
struct PersistedBatchQueueState: Codable, Hashable, Sendable {
    var orderedAssetIDs: [String]
    var pendingAssetIDs: [String]
    var preset: SmartCapPreset
    var photoPreset: PhotoShrinkPreset
    var includeLivePhotos: Bool
    var targetAlbumID: String?
    var scopeTitle: String?
    var completedRecords: [PersistedBatchRecord]
    var totalSavedBytes: Int64
    var createdAt: Date

    // v5 wave extensions (backward-compatible via decodeIfPresent)
    var planID: UUID?
    var chunkID: UUID?
    var category: StorageCategory
    var waveOriginalAssetIDs: [String]
    var totalBeforeBytes: Int64
    var totalAfterBytes: Int64
    var settings: CompressionSettings

    init(
        orderedAssetIDs: [String],
        pendingAssetIDs: [String],
        preset: SmartCapPreset = .cap1080p,
        photoPreset: PhotoShrinkPreset = .visualMatch,
        includeLivePhotos: Bool = false,
        targetAlbumID: String? = nil,
        scopeTitle: String? = nil,
        completedRecords: [PersistedBatchRecord] = [],
        totalSavedBytes: Int64 = 0,
        createdAt: Date = Date(),
        planID: UUID? = nil,
        chunkID: UUID? = nil,
        category: StorageCategory = .videos,
        waveOriginalAssetIDs: [String] = [],
        totalBeforeBytes: Int64 = 0,
        totalAfterBytes: Int64 = 0,
        settings: CompressionSettings = .default
    ) {
        self.orderedAssetIDs = orderedAssetIDs
        self.pendingAssetIDs = pendingAssetIDs
        self.preset = preset
        self.photoPreset = photoPreset
        self.includeLivePhotos = includeLivePhotos
        self.targetAlbumID = targetAlbumID
        self.scopeTitle = scopeTitle
        self.completedRecords = completedRecords
        self.totalSavedBytes = totalSavedBytes
        self.createdAt = createdAt
        self.planID = planID
        self.chunkID = chunkID
        self.category = category
        self.waveOriginalAssetIDs = waveOriginalAssetIDs
        self.totalBeforeBytes = totalBeforeBytes
        self.totalAfterBytes = totalAfterBytes
        self.settings = settings
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.orderedAssetIDs = try c.decodeIfPresent([String].self, forKey: .orderedAssetIDs) ?? []
        self.pendingAssetIDs = try c.decodeIfPresent([String].self, forKey: .pendingAssetIDs) ?? []
        let decodedPreset = try c.decodeIfPresent(SmartCapPreset.self, forKey: .preset) ?? .cap1080p
        let decodedPhotoPreset = try c.decodeIfPresent(PhotoShrinkPreset.self, forKey: .photoPreset) ?? .visualMatch
        let decodedLive = try c.decodeIfPresent(Bool.self, forKey: .includeLivePhotos) ?? false
        self.preset = decodedPreset
        self.photoPreset = decodedPhotoPreset
        self.includeLivePhotos = decodedLive
        self.targetAlbumID = try c.decodeIfPresent(String.self, forKey: .targetAlbumID)
        self.scopeTitle = try c.decodeIfPresent(String.self, forKey: .scopeTitle)
        self.completedRecords = try c.decodeIfPresent([PersistedBatchRecord].self, forKey: .completedRecords) ?? []
        self.totalSavedBytes = try c.decodeIfPresent(Int64.self, forKey: .totalSavedBytes) ?? 0
        self.createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        self.planID = try c.decodeIfPresent(UUID.self, forKey: .planID)
        self.chunkID = try c.decodeIfPresent(UUID.self, forKey: .chunkID)
        self.category = try c.decodeIfPresent(StorageCategory.self, forKey: .category) ?? .videos
        self.waveOriginalAssetIDs = try c.decodeIfPresent([String].self, forKey: .waveOriginalAssetIDs) ?? []
        self.totalBeforeBytes = try c.decodeIfPresent(Int64.self, forKey: .totalBeforeBytes) ?? 0
        self.totalAfterBytes = try c.decodeIfPresent(Int64.self, forKey: .totalAfterBytes) ?? 0

        if let decodedSettings = try c.decodeIfPresent(CompressionSettings.self, forKey: .settings) {
            self.settings = decodedSettings
        } else {
            var fallback = CompressionSettings.default
            fallback.videoPreset = decodedPreset
            fallback.photoPreset = decodedPhotoPreset
            fallback.includeLivePhotos = decodedLive
            self.settings = fallback
        }
    }
}

/// Actor persisting `Documents/batch_shrink_queue.json` atomically after every item
/// so interrupted or terminated waves resume cleanly with zero lost progress.
actor BatchQueuePersistenceStore {
    private let fileURL: URL

    init(filename: String = "batch_shrink_queue.json") {
        let documentsURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.fileURL = documentsURL.appendingPathComponent(filename)
    }

    func load() -> PersistedBatchQueueState? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        do {
            let data = try Data(contentsOf: fileURL)
            let state = try JSONDecoder().decode(PersistedBatchQueueState.self, from: data)
            return state.pendingAssetIDs.isEmpty ? nil : state
        } catch {
            return nil
        }
    }

    func save(_ state: PersistedBatchQueueState) {
        do {
            let data = try JSONEncoder().encode(state)
            try data.write(to: fileURL, options: [.atomic])
        } catch {
            // Non-fatal.
        }
    }

    func clear() {
        try? FileManager.default.removeItem(at: fileURL)
    }

    nonisolated static func isRecoverableBackgroundInterruption(
        _ error: Error,
        appWasBackgrounded: Bool
    ) -> Bool {
        if error is CancellationError { return false }
        if appWasBackgrounded { return true }

        let recoverableCodes: Set<Int> = [
            -11847, -11819, -11857, -12903, -12911, -12912
        ]
        var current: NSError? = error as NSError
        var depth = 0
        while let nsError = current, depth < 6 {
            if recoverableCodes.contains(nsError.code) { return true }
            let msg = nsError.localizedDescription.lowercased()
            if msg.contains("interrupted") || msg.contains("media services were reset") { return true }
            current = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
            depth += 1
        }
        return false
    }
}
