import AVFoundation
import Foundation
import UIKit

/// Media kind persisted for each completed item in `Documents/batch_shrink_queue.json`.
enum BatchMediaKind: String, Codable, Hashable, Sendable {
    case video
    case photo
}

/// Codable outcome record persisted per item inside `Documents/batch_shrink_queue.json`.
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

    enum CodingKeys: String, CodingKey {
        case id
        case resolutionTag
        case duration
        case mediaKind
        case outcome
    }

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

/// On-disk state for an active or interrupted Batch Media Shrink queue (Videos, Photos/RAW, or Per-Album Mixed Media).
/// 100% backward-compatible with v3 `Documents/batch_shrink_queue.json` via `decodeIfPresent`.
struct PersistedBatchQueueState: Codable, Sendable {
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

    enum CodingKeys: String, CodingKey {
        case orderedAssetIDs
        case pendingAssetIDs
        case preset
        case photoPreset
        case includeLivePhotos
        case targetAlbumID
        case scopeTitle
        case completedRecords
        case totalSavedBytes
        case createdAt
    }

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
        createdAt: Date = Date()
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
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.orderedAssetIDs = try c.decodeIfPresent([String].self, forKey: .orderedAssetIDs) ?? []
        self.pendingAssetIDs = try c.decodeIfPresent([String].self, forKey: .pendingAssetIDs) ?? []
        self.preset = try c.decodeIfPresent(SmartCapPreset.self, forKey: .preset) ?? .cap1080p
        self.photoPreset = try c.decodeIfPresent(PhotoShrinkPreset.self, forKey: .photoPreset) ?? .visualMatch
        self.includeLivePhotos = try c.decodeIfPresent(Bool.self, forKey: .includeLivePhotos) ?? false
        self.targetAlbumID = try c.decodeIfPresent(String.self, forKey: .targetAlbumID)
        self.scopeTitle = try c.decodeIfPresent(String.self, forKey: .scopeTitle)
        self.completedRecords = try c.decodeIfPresent([PersistedBatchRecord].self, forKey: .completedRecords) ?? []
        self.totalSavedBytes = try c.decodeIfPresent(Int64.self, forKey: .totalSavedBytes) ?? 0
        self.createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
    }
}

/// Actor persisting `Documents/batch_shrink_queue.json` atomically after every single item
/// so interrupted or terminated batches resume cleanly with zero lost progress.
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
            // Non-fatal: in-memory queue continues; next item updates disk.
        }
    }

    func clear() {
        try? FileManager.default.removeItem(at: fileURL)
    }

    /// Detects whether an encode failure was caused by iOS interrupting the hardware video encoder
    /// (`AVAssetWriter` / VideoToolbox session invalidation, e.g., `-11847`, `-12903`, `-11819`)
    /// or occurred while the app was backgrounded, so the item is safely paused and retried on resume.
    nonisolated static func isRecoverableBackgroundInterruption(
        _ error: Error,
        appWasBackgrounded: Bool
    ) -> Bool {
        if error is CancellationError { return false }
        if appWasBackgrounded { return true }

        let recoverableCodes: Set<Int> = [
            -11847, // AVError.operationInterrupted
            -11819, // AVError.mediaServicesWereReset
            -11857, // AVError.sessionWasInterrupted
            -12903, // kVTInvalidSessionErr
            -12911, // kVTVideoEncoderMalfunctionErr
            -12912  // kVTVideoDecoderMalfunctionErr
        ]

        var current: NSError? = error as NSError
        var depth = 0
        while let nsError = current, depth < 6 {
            if recoverableCodes.contains(nsError.code) {
                return true
            }
            let message = nsError.localizedDescription.lowercased()
            if message.contains("interrupted") || message.contains("media services were reset") {
                return true
            }
            current = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
            depth += 1
        }
        return false
    }
}
