import AVFoundation
import Foundation
import Observation
import os
import Photos
import UIKit

/// Media kind persisted per completed item inside batch checkpoints.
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

/// Plain-English reason why an active batch paused cleanly.
enum BatchPauseReason: String, Codable, Hashable, Sendable {
    case pausedByUser
    case pausedBySystem
    case pausedForOriginalsFlush
    case interruptedCrashRecovery
}

/// High-level lifecycle state of `ChunkedBatchEngine`.
enum BatchEnginePhase: Equatable, Sendable {
    case idle
    case running
    case paused(BatchPauseReason)
    case completed
}

/// On-disk manifest & hydrated recovery state for a Wave / Batch Shrink job (`Documents/batch_shrink_queue.json`).
/// 100% backward-compatible with v3, v4, and v5 queue files via `decodeIfPresent`.
///
/// During an active batch, the immutable `orderedAssetIDs` manifest is written ONCE, while per-item
/// progress checkpoints only write a tiny `< 4 KB` `BatchProgressCursor` (`Documents/batch_shrink_cursor.json`)
/// plus O(1) original-ID appends (`Documents/batch_shrink_originals.log`) off the main thread.
struct PersistedBatchQueueState: Codable, Hashable, Sendable {
    var batchID: UUID
    var orderedAssetIDs: [String]
    var pendingAssetIDs: [String]
    var preset: SmartCapPreset
    var photoPreset: PhotoShrinkPreset
    var includeLivePhotos: Bool
    var targetAlbumID: String?
    var scopeTitle: String?
    /// Capped to the most recent 50 items so huge 11,000-item runs never bloat RAM or JSON.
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

    // v5.2 crash-resilient lightweight cursor aggregates (backward-compatible via decodeIfPresent)
    var currentIndex: Int
    var completedCount: Int
    var shrunkCount: Int
    var skippedCount: Int
    var failedCount: Int
    var paceMode: CompressionPaceMode
    var autoPauseFlushInterval: AutoPauseFlushInterval
    var pauseReason: BatchPauseReason?
    var lastSavedTimestamp: Date
    var respectSkipAlreadyShrunk: Bool

    var totalCount: Int {
        max(orderedAssetIDs.count, completedCount + pendingAssetIDs.count)
    }

    var remainingCount: Int {
        max(0, totalCount - completedCount)
    }

    var nextResumeItemNumber: Int {
        min(totalCount, completedCount + 1)
    }

    init(
        batchID: UUID = UUID(),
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
        settings: CompressionSettings = .default,
        currentIndex: Int = 0,
        completedCount: Int? = nil,
        shrunkCount: Int? = nil,
        skippedCount: Int? = nil,
        failedCount: Int? = nil,
        paceMode: CompressionPaceMode? = nil,
        autoPauseFlushInterval: AutoPauseFlushInterval? = nil,
        pauseReason: BatchPauseReason? = nil,
        lastSavedTimestamp: Date = Date(),
        respectSkipAlreadyShrunk: Bool? = nil
    ) {
        self.batchID = batchID
        self.orderedAssetIDs = orderedAssetIDs
        self.pendingAssetIDs = pendingAssetIDs
        self.preset = preset
        self.photoPreset = photoPreset
        self.includeLivePhotos = includeLivePhotos
        self.targetAlbumID = targetAlbumID
        self.scopeTitle = scopeTitle
        self.completedRecords = Array(completedRecords.suffix(50))
        self.totalSavedBytes = max(0, totalSavedBytes)
        self.createdAt = createdAt
        self.planID = planID
        self.chunkID = chunkID
        self.category = category
        self.waveOriginalAssetIDs = waveOriginalAssetIDs
        self.totalBeforeBytes = max(0, totalBeforeBytes)
        self.totalAfterBytes = max(0, totalAfterBytes)
        self.settings = settings
        self.currentIndex = max(0, currentIndex)
        self.completedCount = completedCount ?? completedRecords.count
        self.shrunkCount = shrunkCount ?? completedRecords.filter {
            if case .saved = $0.outcome { return true }
            return false
        }.count
        self.skippedCount = skippedCount ?? completedRecords.filter {
            if case .skipped = $0.outcome { return true }
            return false
        }.count
        self.failedCount = failedCount ?? completedRecords.filter {
            if case .failed = $0.outcome { return true }
            return false
        }.count
        self.paceMode = paceMode ?? settings.paceMode
        self.autoPauseFlushInterval = autoPauseFlushInterval ?? settings.autoPauseFlushInterval
        self.pauseReason = pauseReason
        self.lastSavedTimestamp = lastSavedTimestamp
        self.respectSkipAlreadyShrunk = respectSkipAlreadyShrunk ?? settings.excludeAlreadyShrunkByDefault
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.batchID = try c.decodeIfPresent(UUID.self, forKey: .batchID) ?? UUID()
        let ordered = try c.decodeIfPresent([String].self, forKey: .orderedAssetIDs) ?? []
        let pending = try c.decodeIfPresent([String].self, forKey: .pendingAssetIDs) ?? []
        self.orderedAssetIDs = ordered
        self.pendingAssetIDs = pending

        let decodedPreset = try c.decodeIfPresent(SmartCapPreset.self, forKey: .preset) ?? .cap1080p
        let decodedPhotoPreset = try c.decodeIfPresent(PhotoShrinkPreset.self, forKey: .photoPreset) ?? .visualMatch
        let decodedLive = try c.decodeIfPresent(Bool.self, forKey: .includeLivePhotos) ?? false
        self.preset = decodedPreset
        self.photoPreset = decodedPhotoPreset
        self.includeLivePhotos = decodedLive
        self.targetAlbumID = try c.decodeIfPresent(String.self, forKey: .targetAlbumID)
        self.scopeTitle = try c.decodeIfPresent(String.self, forKey: .scopeTitle)
        let records = try c.decodeIfPresent([PersistedBatchRecord].self, forKey: .completedRecords) ?? []
        self.completedRecords = Array(records.suffix(50))
        self.totalSavedBytes = max(0, try c.decodeIfPresent(Int64.self, forKey: .totalSavedBytes) ?? 0)
        self.createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        self.planID = try c.decodeIfPresent(UUID.self, forKey: .planID)
        self.chunkID = try c.decodeIfPresent(UUID.self, forKey: .chunkID)
        self.category = try c.decodeIfPresent(StorageCategory.self, forKey: .category) ?? .videos
        self.waveOriginalAssetIDs = try c.decodeIfPresent([String].self, forKey: .waveOriginalAssetIDs) ?? []
        self.totalBeforeBytes = max(0, try c.decodeIfPresent(Int64.self, forKey: .totalBeforeBytes) ?? 0)
        self.totalAfterBytes = max(0, try c.decodeIfPresent(Int64.self, forKey: .totalAfterBytes) ?? 0)

        let resolvedSettings: CompressionSettings
        if let decodedSettings = try c.decodeIfPresent(CompressionSettings.self, forKey: .settings) {
            resolvedSettings = decodedSettings
        } else {
            var fallback = CompressionSettings.default
            fallback.videoPreset = decodedPreset
            fallback.photoPreset = decodedPhotoPreset
            fallback.includeLivePhotos = decodedLive
            resolvedSettings = fallback
        }
        self.settings = resolvedSettings

        // Infer cursor position safely when upgrading from a legacy v3/v4/v5 queue file
        let inferredCompleted = max(records.count, max(0, ordered.count - pending.count))
        self.currentIndex = max(0, try c.decodeIfPresent(Int.self, forKey: .currentIndex) ?? inferredCompleted)
        self.completedCount = max(0, try c.decodeIfPresent(Int.self, forKey: .completedCount) ?? inferredCompleted)
        self.shrunkCount = max(0, try c.decodeIfPresent(Int.self, forKey: .shrunkCount) ?? records.filter {
            if case .saved = $0.outcome { return true }
            return false
        }.count)
        self.skippedCount = max(0, try c.decodeIfPresent(Int.self, forKey: .skippedCount) ?? records.filter {
            if case .skipped = $0.outcome { return true }
            return false
        }.count)
        self.failedCount = max(0, try c.decodeIfPresent(Int.self, forKey: .failedCount) ?? records.filter {
            if case .failed = $0.outcome { return true }
            return false
        }.count)
        self.paceMode = try c.decodeIfPresent(CompressionPaceMode.self, forKey: .paceMode) ?? resolvedSettings.paceMode
        self.autoPauseFlushInterval = try c.decodeIfPresent(AutoPauseFlushInterval.self, forKey: .autoPauseFlushInterval) ?? resolvedSettings.autoPauseFlushInterval
        self.pauseReason = try c.decodeIfPresent(BatchPauseReason.self, forKey: .pauseReason)
        self.lastSavedTimestamp = try c.decodeIfPresent(Date.self, forKey: .lastSavedTimestamp) ?? self.createdAt
        self.respectSkipAlreadyShrunk = try c.decodeIfPresent(Bool.self, forKey: .respectSkipAlreadyShrunk) ?? resolvedSettings.excludeAlreadyShrunkByDefault
    }
}

/// Tiny `< 4 KB` progress cursor written atomically after every single item on a serial background actor
/// so 11,000-item runs NEVER re-serialize 11,000 asset IDs or block `@MainActor`!
struct BatchProgressCursor: Codable, Hashable, Sendable {
    var batchID: UUID
    var currentIndex: Int
    var completedCount: Int
    var shrunkCount: Int
    var skippedCount: Int
    var failedCount: Int
    var totalSavedBytes: Int64
    var totalBeforeBytes: Int64
    var totalAfterBytes: Int64
    var recentRecords: [PersistedBatchRecord]
    var paceMode: CompressionPaceMode
    var autoPauseFlushInterval: AutoPauseFlushInterval
    var pauseReason: BatchPauseReason?
    var lastSavedTimestamp: Date
    var respectSkipAlreadyShrunk: Bool

    init(
        batchID: UUID,
        currentIndex: Int,
        completedCount: Int,
        shrunkCount: Int,
        skippedCount: Int,
        failedCount: Int,
        totalSavedBytes: Int64,
        totalBeforeBytes: Int64,
        totalAfterBytes: Int64,
        recentRecords: [PersistedBatchRecord],
        paceMode: CompressionPaceMode,
        autoPauseFlushInterval: AutoPauseFlushInterval,
        pauseReason: BatchPauseReason?,
        lastSavedTimestamp: Date = Date(),
        respectSkipAlreadyShrunk: Bool = true
    ) {
        self.batchID = batchID
        self.currentIndex = max(0, currentIndex)
        self.completedCount = max(0, completedCount)
        self.shrunkCount = max(0, shrunkCount)
        self.skippedCount = max(0, skippedCount)
        self.failedCount = max(0, failedCount)
        self.totalSavedBytes = max(0, totalSavedBytes)
        self.totalBeforeBytes = max(0, totalBeforeBytes)
        self.totalAfterBytes = max(0, totalAfterBytes)
        self.recentRecords = Array(recentRecords.suffix(50))
        self.paceMode = paceMode
        self.autoPauseFlushInterval = autoPauseFlushInterval
        self.pauseReason = pauseReason
        self.lastSavedTimestamp = lastSavedTimestamp
        self.respectSkipAlreadyShrunk = respectSkipAlreadyShrunk
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.batchID = try c.decodeIfPresent(UUID.self, forKey: .batchID) ?? UUID()
        self.currentIndex = max(0, try c.decodeIfPresent(Int.self, forKey: .currentIndex) ?? 0)
        self.completedCount = max(0, try c.decodeIfPresent(Int.self, forKey: .completedCount) ?? 0)
        self.shrunkCount = max(0, try c.decodeIfPresent(Int.self, forKey: .shrunkCount) ?? 0)
        self.skippedCount = max(0, try c.decodeIfPresent(Int.self, forKey: .skippedCount) ?? 0)
        self.failedCount = max(0, try c.decodeIfPresent(Int.self, forKey: .failedCount) ?? 0)
        self.totalSavedBytes = max(0, try c.decodeIfPresent(Int64.self, forKey: .totalSavedBytes) ?? 0)
        self.totalBeforeBytes = max(0, try c.decodeIfPresent(Int64.self, forKey: .totalBeforeBytes) ?? 0)
        self.totalAfterBytes = max(0, try c.decodeIfPresent(Int64.self, forKey: .totalAfterBytes) ?? 0)
        let recs = try c.decodeIfPresent([PersistedBatchRecord].self, forKey: .recentRecords) ?? []
        self.recentRecords = Array(recs.suffix(50))
        self.paceMode = try c.decodeIfPresent(CompressionPaceMode.self, forKey: .paceMode) ?? .steady
        self.autoPauseFlushInterval = try c.decodeIfPresent(AutoPauseFlushInterval.self, forKey: .autoPauseFlushInterval) ?? .off
        self.pauseReason = try c.decodeIfPresent(BatchPauseReason.self, forKey: .pauseReason)
        self.lastSavedTimestamp = try c.decodeIfPresent(Date.self, forKey: .lastSavedTimestamp) ?? Date()
        self.respectSkipAlreadyShrunk = try c.decodeIfPresent(Bool.self, forKey: .respectSkipAlreadyShrunk) ?? true
    }
}

/// Serial background actor persisting:
/// 1. `Documents/batch_shrink_queue.json` ONCE at batch start (immutable `orderedAssetIDs` manifest — 100% backward-compatible!)
/// 2. `Documents/batch_shrink_cursor.json` after every item (`< 4 KB`, `< 1 ms`, atomic!)
/// 3. `Documents/batch_shrink_originals.log` O(1) append-only shrunk-original IDs for crash-safe Flush Wave Originals.
actor BatchQueuePersistenceStore {
    private let manifestURL: URL
    private let cursorURL: URL
    private let originalsLogURL: URL
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init(filename: String = "batch_shrink_queue.json") {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.manifestURL = docs.appendingPathComponent(filename)
        self.cursorURL = docs.appendingPathComponent("batch_shrink_cursor.json")
        self.originalsLogURL = docs.appendingPathComponent("batch_shrink_originals.log")
    }

    /// Writes the immutable manifest ONCE at batch start (avoiding duplicating `pendingAssetIDs` in JSON)
    /// and writes the initial cursor + resets originals log if starting fresh.
    func saveManifest(_ state: PersistedBatchQueueState, resetOriginalsLog: Bool) {
        do {
            var manifest = state
            // Store immutable orderedAssetIDs ONCE without writing a duplicate 11,000-element pendingAssetIDs array!
            manifest.pendingAssetIDs = []
            manifest.completedRecords = []
            manifest.waveOriginalAssetIDs = []
            let data = try encoder.encode(manifest)
            try data.write(to: manifestURL, options: [.atomic])

            if resetOriginalsLog {
                try? FileManager.default.removeItem(at: originalsLogURL)
                if !state.waveOriginalAssetIDs.isEmpty {
                    let payload = state.waveOriginalAssetIDs.joined(separator: "\n") + "\n"
                    try? payload.data(using: .utf8)?.write(to: originalsLogURL, options: [.atomic])
                }
            }

            let initialCursor = BatchProgressCursor(
                batchID: state.batchID,
                currentIndex: state.currentIndex,
                completedCount: state.completedCount,
                shrunkCount: state.shrunkCount,
                skippedCount: state.skippedCount,
                failedCount: state.failedCount,
                totalSavedBytes: state.totalSavedBytes,
                totalBeforeBytes: state.totalBeforeBytes,
                totalAfterBytes: state.totalAfterBytes,
                recentRecords: state.completedRecords,
                paceMode: state.paceMode,
                autoPauseFlushInterval: state.autoPauseFlushInterval,
                pauseReason: state.pauseReason,
                lastSavedTimestamp: Date(),
                respectSkipAlreadyShrunk: state.respectSkipAlreadyShrunk
            )
            let cursorData = try encoder.encode(initialCursor)
            try cursorData.write(to: cursorURL, options: [.atomic])
        } catch {
            // Non-fatal.
        }
    }

    /// Fast `< 1 ms` atomic checkpoint of ONLY the tiny progress cursor (+ O(1) append for shrunk original ID).
    func saveCursor(_ cursor: BatchProgressCursor, appendedOriginalID: String? = nil) {
        if let originalID = appendedOriginalID, !originalID.isEmpty {
            appendOriginalID(originalID)
        }
        do {
            let data = try encoder.encode(cursor)
            try data.write(to: cursorURL, options: [.atomic])
        } catch {
            // Non-fatal.
        }
    }

    /// Rewrites the originals log after an in-run micro-flush clears already-deleted original IDs.
    func replaceOriginalsLog(with remainingIDs: [String]) {
        if remainingIDs.isEmpty {
            try? FileManager.default.removeItem(at: originalsLogURL)
        } else {
            let payload = remainingIDs.joined(separator: "\n") + "\n"
            try? payload.data(using: .utf8)?.write(to: originalsLogURL, options: [.atomic])
        }
    }

    /// Backward-compatible load merging `batch_shrink_queue.json` + `batch_shrink_cursor.json` + `batch_shrink_originals.log`,
    /// OR transparently hydrating a legacy v3/v4/v5 `batch_shrink_queue.json` that has no separate cursor file.
    func load() -> PersistedBatchQueueState? {
        guard FileManager.default.fileExists(atPath: manifestURL.path) else { return nil }
        do {
            let manifestData = try Data(contentsOf: manifestURL)
            var state = try decoder.decode(PersistedBatchQueueState.self, from: manifestData)

            if FileManager.default.fileExists(atPath: cursorURL.path),
               let cursorData = try? Data(contentsOf: cursorURL),
               let cursor = try? decoder.decode(BatchProgressCursor.self, from: cursorData),
               cursor.batchID == state.batchID
            {
                let safeIndex = min(max(0, cursor.currentIndex), state.orderedAssetIDs.count)
                guard safeIndex < state.orderedAssetIDs.count else {
                    clear()
                    return nil
                }
                state.currentIndex = safeIndex
                state.completedCount = cursor.completedCount
                state.shrunkCount = cursor.shrunkCount
                state.skippedCount = cursor.skippedCount
                state.failedCount = cursor.failedCount
                state.totalSavedBytes = cursor.totalSavedBytes
                state.totalBeforeBytes = cursor.totalBeforeBytes
                state.totalAfterBytes = cursor.totalAfterBytes
                state.completedRecords = Array(cursor.recentRecords.suffix(50))
                state.paceMode = cursor.paceMode
                state.autoPauseFlushInterval = cursor.autoPauseFlushInterval
                state.pauseReason = cursor.pauseReason ?? .interruptedCrashRecovery
                state.lastSavedTimestamp = cursor.lastSavedTimestamp
                state.respectSkipAlreadyShrunk = cursor.respectSkipAlreadyShrunk
                state.pendingAssetIDs = Array(state.orderedAssetIDs.dropFirst(safeIndex))
                state.waveOriginalAssetIDs = loadOriginalsLog()
                return state
            }

            // Legacy v3/v4/v5 fallback (no separate cursor file)
            if state.pendingAssetIDs.isEmpty {
                let safeIndex = min(max(0, state.currentIndex), state.orderedAssetIDs.count)
                if safeIndex < state.orderedAssetIDs.count {
                    state.pendingAssetIDs = Array(state.orderedAssetIDs.dropFirst(safeIndex))
                } else {
                    clear()
                    return nil
                }
            }
            return state.pendingAssetIDs.isEmpty ? nil : state
        } catch {
            return nil
        }
    }

    /// Legacy compatibility shim.
    func save(_ state: PersistedBatchQueueState) {
        saveManifest(state, resetOriginalsLog: true)
    }

    func clear() {
        try? FileManager.default.removeItem(at: manifestURL)
        try? FileManager.default.removeItem(at: cursorURL)
        try? FileManager.default.removeItem(at: originalsLogURL)
    }

    private func appendOriginalID(_ id: String) {
        let lineData = Data((id + "\n").utf8)
        if FileManager.default.fileExists(atPath: originalsLogURL.path),
           let handle = try? FileHandle(forWritingTo: originalsLogURL)
        {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: lineData)
        } else {
            try? lineData.write(to: originalsLogURL, options: [.atomic])
        }
    }

    private func loadOriginalsLog() -> [String] {
        guard FileManager.default.fileExists(atPath: originalsLogURL.path),
              let content = try? String(contentsOf: originalsLogURL, encoding: .utf8)
        else { return [] }
        return content.split(whereSeparator: \.isNewline).map(String.init)
    }

    nonisolated static func isRecoverableBackgroundInterruption(
        _ error: Error,
        appWasBackgrounded: Bool
    ) -> Bool {
        if error is CancellationError { return false }
        if case VideoCompressionError.iCloudDownloadTimedOut = error { return false }
        if case VideoCompressionError.missingVideoTrack = error { return false }
        if case PhotoCompressionError.iCloudDownloadTimedOut = error { return false }
        if case PhotoCompressionError.unavailableImageData = error { return false }

        let recoverableCodes: Set<Int> = [
            -11847, // AVErrorOperationInterrupted
            -11819, // AVErrorMediaServicesWereReset
            -11857, // AVErrorApplicationIsNotAuthorized / session interrupted
            -12903, // kVTInvalidSessionErr (VideoToolbox session invalidated in background)
            -12911, // kVTVideoDecoderMalfunctionErr / background revoke
            -12912  // kVTVideoEncoderMalfunctionErr / background revoke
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
        return appWasBackgrounded
    }
}

// MARK: - Throttled Item Progress (≈20 Hz Main-Actor Coalescing)

/// Fine-grained sub-stage of the item currently being processed. Carried from background compressor
/// callbacks to `@MainActor` as a tiny `Sendable` value; the localized label is resolved on the main actor.
enum BatchItemProgressStage: UInt8, Sendable {
    case videoDownloading
    case videoTranscoding
    case screenRecordingTranscoding
    case videoSaving
    case photoDownloading
    case photoEncoding
    case photoSaving
}

/// Lock-protected, `Sendable` coalescing gate evaluated directly on the compressor's background callback
/// thread, so dropped ticks never even hop onto `@MainActor`.
///
/// Emits when at least `minInterval` (50 ms → max ~20 Hz) has elapsed OR progress jumped by ≥ 1%,
/// and ALWAYS emits stage transitions plus the `0.0` / `1.0` boundaries. Sub-0.1% wiggles are dropped.
final class BatchProgressThrottle: Sendable {
    private struct GateState: Sendable {
        var lastEmitUptime: TimeInterval = -.infinity
        var lastValue: Double = -1
        var lastStage: UInt8 = .max
    }

    private let gate = OSAllocatedUnfairLock(initialState: GateState())
    private let minInterval: TimeInterval

    init(minInterval: TimeInterval = 0.05) {
        self.minInterval = minInterval
    }

    func shouldEmit(_ value: Double, stage: BatchItemProgressStage) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        let clamped = min(max(value, 0), 1)
        let stageRaw = stage.rawValue
        let interval = minInterval
        return gate.withLock { state in
            let delta = abs(clamped - state.lastValue)
            let stageChanged = stageRaw != state.lastStage
            let isBoundary = (clamped <= 0 || clamped >= 1) && delta > 0
            let isVisibleStep = delta >= 0.001
                && ((now - state.lastEmitUptime) >= interval || delta >= 0.01)
            guard stageChanged || isBoundary || isVisibleStep else { return false }
            state.lastEmitUptime = now
            state.lastValue = clamped
            state.lastStage = stageRaw
            return true
        }
    }
}

/// Hands a `PHAsset` (immutable, thread-safe model object) to a detached utility task for
/// `PHAssetResource` queries so they never block `@MainActor` between batch items.
private struct BatchAssetBox: @unchecked Sendable {
    let asset: PHAsset
}

// MARK: - Shared Crash-Proof Batch Execution Engine

/// Single-source-of-truth `@MainActor @Observable` batch & wave execution engine.
///
/// Decoupled from view lifecycle so:
/// - Interactive Lock Screen notifications (`Pause Batch`, `Resume Batch`, `Switch to Steady Pace`, `Stop & Keep Progress`)
///   control the live batch directly.
/// - iOS 26 `BGContinuedProcessingTask.expirationHandler` pauses cleanly without crashing.
/// - `UIApplication.didReceiveMemoryWarningNotification` purges caches and inserts a 3-second recovery breather.
/// - `PhotoLibraryStore.isBatchRunning` suppresses 190+ PhotoKit observer storms until the batch pauses/stops/completes.
/// - Zero unbounded arrays in RAM: holds only lightweight ID strings + compact running counters + last 50 UI records.
@MainActor
@Observable
final class ChunkedBatchEngine {
    static let shared = ChunkedBatchEngine()

    let thermalGuard = ThermalGuard()
    let backgroundManager = BatchBackgroundManager.shared
    let queuePersistence = BatchQueuePersistenceStore()

    // Observed UI State
    private(set) var phase: BatchEnginePhase = .idle
    private(set) var activeBatchID: UUID?
    private(set) var batchTitle: String = ""
    private(set) var category: StorageCategory = .videos
    private(set) var paceMode: CompressionPaceMode = .steady
    private(set) var autoPauseFlushInterval: AutoPauseFlushInterval = .off

    private(set) var totalCount: Int = 0
    private(set) var currentIndex: Int = 0
    private(set) var completedCount: Int = 0
    private(set) var shrunkCount: Int = 0
    private(set) var skippedCount: Int = 0
    private(set) var failedCount: Int = 0
    private(set) var totalSavedBytes: Int64 = 0
    private(set) var totalBeforeBytes: Int64 = 0
    private(set) var totalAfterBytes: Int64 = 0

    private(set) var currentItemProgress: Double = 0
    private(set) var currentPhaseLabel: String = L10n.pick("Preparing…", ar: "جارٍ التحضير…")
    private(set) var currentItemMetaTag: String = ""
    private(set) var isTakingBreather: Bool = false
    private(set) var isFlushingOriginals: Bool = false
    private(set) var hasFlushedCurrentOriginals: Bool = false
    private(set) var flushStatusMessage: String?

    /// Strictly capped to the last 50 items so 11,000-item runs never bloat SwiftUI memory or diffing!
    private(set) var recentRecords: [PersistedBatchRecord] = []
    private(set) var estimatedRemainingSeconds: TimeInterval?
    private(set) var flushableOriginalsCount: Int = 0
    private(set) var flushableOriginalsBytes: Int64 = 0

    /// Set when the user completes a batch so `View Summary` notification deep-link can display it immediately.
    private(set) var hasSummaryAvailable: Bool = false

    // Non-Observed Internal Execution State
    @ObservationIgnored private weak var libraryStore: PhotoLibraryStore?
    @ObservationIgnored private var orderedAssetIDs: [String] = []
    @ObservationIgnored private var waveOriginalAssetIDs: [String] = []
    @ObservationIgnored private var activeSettings: CompressionSettings = .default
    @ObservationIgnored private var respectSkipAlreadyShrunk: Bool = true
    @ObservationIgnored private var targetAlbumID: String?
    @ObservationIgnored private var planID: UUID?
    @ObservationIgnored private var chunkID: UUID?

    @ObservationIgnored private var queueTask: Task<Void, Never>?
    @ObservationIgnored private var activeRunToken: UUID = UUID()
    @ObservationIgnored private var hasRecordedLedgerForActiveBatch: Bool = false
    @ObservationIgnored var isRunnerVisible: Bool = false
    @ObservationIgnored private var activeHandle = CompressionCancellationHandle()
    @ObservationIgnored private var memoryWarningObserver: NSObjectProtocol?
    @ObservationIgnored private var pendingMemoryWarningRecovery = false
    @ObservationIgnored private var videosProcessedSinceSweep = 0
    @ObservationIgnored private var photosProcessedSinceSweep = 0
    @ObservationIgnored private var shrunkSinceFlushPrompt = 0
    @ObservationIgnored private var ewmaSecondsPerItem: Double?
    @ObservationIgnored private var stopMode: StopRequestMode = .none

    private enum StopRequestMode {
        case none
        case pauseByUser
        case pauseBySystemExpiration
        case stopAndKeepProgress
        case cancelAndClear
    }

    var isRunning: Bool {
        phase == .running
    }

    var isPaused: Bool {
        if case .paused = phase { return true }
        return false
    }

    var pauseReason: BatchPauseReason? {
        if case .paused(let reason) = phase { return reason }
        return nil
    }

    var isCompleted: Bool {
        phase == .completed
    }

    var remainingCount: Int {
        max(0, totalCount - currentIndex)
    }

    var mediaScope: CompressionMediaScope {
        switch category {
        case .screenRecordings: return .screenRecordingsOnly
        case .videos: return .videosOnly
        case .photosAndRAW, .screenshots: return .photosOnly
        case .files: return .mixed
        }
    }

    var mediaNounPlural: String {
        switch category {
        case .screenRecordings: return L10n.pick("Recordings", ar: "تسجيلات الشاشة")
        case .videos: return L10n.pick("Videos", ar: "الفيديوهات")
        case .screenshots: return L10n.pick("Screenshots", ar: "لقطات الشاشة")
        case .photosAndRAW: return L10n.pick("Photos", ar: "الصور")
        case .files: return L10n.pick("Items", ar: "العناصر")
        }
    }

    var overallFraction: Double {
        guard totalCount > 0 else { return 0 }
        return min(1.0, (Double(completedCount) + currentItemProgress) / Double(totalCount))
    }

    var formattedETA: String? {
        guard let seconds = estimatedRemainingSeconds, seconds.isFinite, seconds > 0, remainingCount > 0 else {
            return nil
        }
        let totalMinutes = Int((seconds / 60.0).rounded())
        if totalMinutes < 1 {
            return L10n.pick("<1m left", ar: "أقل من دقيقة")
        } else if totalMinutes < 60 {
            return L10n.pick("~\(totalMinutes)m left", ar: "متبقي ~\(totalMinutes) د")
        } else {
            let h = totalMinutes / 60
            let m = totalMinutes % 60
            return m == 0
                ? L10n.pick("~\(h)h left", ar: "متبقي ~\(h) س")
                : L10n.pick("~\(h)h \(m)m left", ar: "متبقي ~\(h) س \(m) د")
        }
    }

    var liveStatusPillText: String {
        thermalGuard.telemetryPillTitle(paceMode: paceMode)
    }

    private init() {
        registerMemoryWarningObserver()
    }

    deinit {
        if let observer = memoryWarningObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    func attachLibraryStore(_ store: PhotoLibraryStore) {
        self.libraryStore = store
    }

    // MARK: - Memory Warning Self-Preservation

    private func registerMemoryWarningObserver() {
        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleMemoryWarning()
            }
        }
    }

    private func handleMemoryWarning() {
        MediaCacheManager.shared.purgeAllCaches()
        PhotoCompressorService.clearGPUCaches()
        pendingMemoryWarningRecovery = true

        Task.detached(priority: .utility) {
            await BatchDiagnosticsLogger.shared.log(
                category: "Memory",
                "iOS memory warning received — purged image/GPU/URL caches and queued 3s recovery breather."
            )
        }
    }

    // MARK: - Public Lifecycle Controls

    func start(launch: ActiveWaveLaunch, store: PhotoLibraryStore) {
        self.libraryStore = store

        // If the exact same batch is already running, simply keep displaying it!
        if let resumed = launch.resumedQueueState,
           activeBatchID == resumed.batchID,
           isRunning
        {
            return
        }

        if let resumed = launch.resumedQueueState {
            var state = resumed
            if let paceOverride = launch.paceModeOverride {
                state.paceMode = paceOverride
            }
            beginExecution(from: state, isFreshStart: false)
        } else {
            let settings = store.compressionSettings
            let chosenPace = launch.paceModeOverride ?? settings.paceMode
            let initial = PersistedBatchQueueState(
                batchID: UUID(),
                orderedAssetIDs: launch.assetIDs,
                pendingAssetIDs: [],
                preset: settings.videoPreset,
                photoPreset: settings.photoPreset,
                includeLivePhotos: settings.includeLivePhotos,
                targetAlbumID: launch.targetAlbumID,
                scopeTitle: launch.title,
                completedRecords: [],
                totalSavedBytes: 0,
                planID: launch.planID,
                chunkID: launch.chunkID,
                category: launch.category,
                waveOriginalAssetIDs: [],
                totalBeforeBytes: 0,
                totalAfterBytes: 0,
                settings: settings,
                currentIndex: 0,
                completedCount: 0,
                shrunkCount: 0,
                skippedCount: 0,
                failedCount: 0,
                paceMode: chosenPace,
                autoPauseFlushInterval: settings.autoPauseFlushInterval,
                pauseReason: nil,
                respectSkipAlreadyShrunk: launch.respectSkipAlreadyShrunk
            )
            beginExecution(from: initial, isFreshStart: true)
        }
    }

    func resumeCurrentBatchIfPaused() {
        guard isPaused, let batchID = activeBatchID, currentIndex < orderedAssetIDs.count else {
            // Try loading persisted interrupted queue from disk if engine is idle
            if phase == .idle, libraryStore != nil {
                Task { @MainActor in
                    if let saved = await queuePersistence.load() {
                        beginExecution(from: saved, isFreshStart: false)
                    }
                }
            }
            return
        }

        shrunkSinceFlushPrompt = 0
        let state = buildSnapshotState(batchID: batchID, pauseReason: nil)
        beginExecution(from: state, isFreshStart: false)
    }

    func pauseByUser() {
        guard isRunning else { return }
        stopMode = .pauseByUser
        activeHandle.cancel()
        queueTask?.cancel()
        Task.detached(priority: .utility) {
            await BatchDiagnosticsLogger.shared.log(category: "Batch", "User paused batch cleanly.")
        }
    }

    func switchToSteadyPace() {
        guard paceMode != .steady else { return }
        paceMode = .steady
        activeSettings.paceMode = .steady
        CompressionPaceMode.steady.persistToUserDefaults()
        if let store = libraryStore {
            var copy = store.compressionSettings
            copy.paceMode = .steady
            store.updateCompressionSettings(copy)
        }
        updateBackgroundLiveActivity(forceTitleUpdate: true)
        Task.detached(priority: .utility) {
            await BatchDiagnosticsLogger.shared.log(category: "Pace", "Switched live batch to Steady Pace.")
        }
    }

    func setPaceMode(_ mode: CompressionPaceMode) {
        guard paceMode != mode else { return }
        paceMode = mode
        activeSettings.paceMode = mode
        mode.persistToUserDefaults()
        if let store = libraryStore {
            var copy = store.compressionSettings
            copy.paceMode = mode
            store.updateCompressionSettings(copy)
        }
        updateBackgroundLiveActivity(forceTitleUpdate: true)
        Task.detached(priority: .utility) {
            await BatchDiagnosticsLogger.shared.log(category: "Pace", "Pace changed to \(mode.title) during batch.")
        }
    }

    /// Stops the queue while keeping 100% of already-shrunk progress and moving to summary if any work was done.
    func stopAndKeepProgress() {
        if isRunning {
            stopMode = .stopAndKeepProgress
            activeHandle.cancel()
            queueTask?.cancel()
            Task.detached(priority: .utility) {
                await BatchDiagnosticsLogger.shared.log(category: "Batch", "User stopped batch and kept completed progress.")
            }
        } else if isPaused {
            finalizeStopAndKeepProgressFromPaused()
        }
    }

    func cancelAndClearQueue() {
        if isRunning {
            stopMode = .cancelAndClear
            activeHandle.cancel()
            queueTask?.cancel()
        } else {
            finishCancelAndClearImmediately()
        }
    }

    func handleSystemBackgroundExpiration() {
        guard isRunning else { return }
        stopMode = .pauseBySystemExpiration
        activeHandle.cancel()
        queueTask?.cancel()
        Task.detached(priority: .utility) {
            await BatchDiagnosticsLogger.shared.log(
                category: "Background",
                "iOS 26 BGContinuedProcessingTask expired or was cancelled from Live Activity — saving cursor cleanly."
            )
        }
    }

    func flushWaveOriginalsNow() async {
        guard let store = libraryStore, !waveOriginalAssetIDs.isEmpty, !isFlushingOriginals else { return }
        isFlushingOriginals = true
        defer { isFlushingOriginals = false }

        let idsToDelete = waveOriginalAssetIDs
        let outcome = await store.deleteSpecificAssets(
            idsToDelete,
            ledgerTitle: "Wave Originals Flush"
        )
        switch outcome {
        case .deleted(let count, let diskBytes, _, _):
            waveOriginalAssetIDs.removeAll()
            flushableOriginalsCount = 0
            flushableOriginalsBytes = 0
            hasFlushedCurrentOriginals = true
            shrunkSinceFlushPrompt = 0
            let sizeStr = diskBytes > 0 ? " (\(ByteSizeFormatter.format(diskBytes)))" : ""
            flushStatusMessage = L10n.pick(
                "Flushed \(L10n.num(count)) originals\(sizeStr) to Recently Deleted! Net savings counted once.",
                ar: "تم نقل \(L10n.countOriginals(count))\(sizeStr) إلى المحذوفة مؤخراً! تم احتساب التوفير مرة واحدة فقط."
            )
            await queuePersistence.replaceOriginalsLog(with: [])
            HapticsManager.shared.celebrationSequence()

        case .nothingToDelete:
            waveOriginalAssetIDs.removeAll()
            flushableOriginalsCount = 0
            flushableOriginalsBytes = 0
            hasFlushedCurrentOriginals = true
            shrunkSinceFlushPrompt = 0
            flushStatusMessage = L10n.pick("Originals already cleared.", ar: "تم حذف الأصول المضغوطة مسبقاً.")
            await queuePersistence.replaceOriginalsLog(with: [])

        case .cancelled:
            break

        case .failed(let err):
            flushStatusMessage = L10n.pick("Could not flush originals: \(err)", ar: "تعذر حذف الأصول: \(err)")
        }
    }

    func resetIdleIfDismissedAfterCompletion() {
        if phase == .completed {
            hasSummaryAvailable = false
        }
    }

    // MARK: - Core Execution Loop (Strictly 1 Asset At A Time, Zero Leaks, Off-Main Cursor Saves)

    private func beginExecution(from initialState: PersistedBatchQueueState, isFreshStart: Bool) {
        queueTask?.cancel()
        activeHandle.cancel()

        let runToken = UUID()
        activeRunToken = runToken
        hasRecordedLedgerForActiveBatch = false

        let batchID = initialState.batchID
        activeBatchID = batchID
        orderedAssetIDs = initialState.orderedAssetIDs
        waveOriginalAssetIDs = initialState.waveOriginalAssetIDs
        activeSettings = initialState.settings
        respectSkipAlreadyShrunk = initialState.respectSkipAlreadyShrunk
        targetAlbumID = initialState.targetAlbumID
        planID = initialState.planID
        chunkID = initialState.chunkID

        batchTitle = initialState.scopeTitle ?? "Shrink Batch"
        category = initialState.category
        paceMode = initialState.paceMode
        autoPauseFlushInterval = initialState.autoPauseFlushInterval

        totalCount = initialState.orderedAssetIDs.count
        currentIndex = min(max(0, initialState.currentIndex), totalCount)
        completedCount = initialState.completedCount
        shrunkCount = initialState.shrunkCount
        skippedCount = initialState.skippedCount
        failedCount = initialState.failedCount
        totalSavedBytes = initialState.totalSavedBytes
        totalBeforeBytes = initialState.totalBeforeBytes
        totalAfterBytes = initialState.totalAfterBytes
        recentRecords = Array(initialState.completedRecords.suffix(50))

        recomputeFlushableStats()
        hasFlushedCurrentOriginals = waveOriginalAssetIDs.isEmpty && shrunkCount > 0
        flushStatusMessage = nil
        hasSummaryAvailable = false

        currentItemProgress = 0
        currentPhaseLabel = isFreshStart
            ? L10n.pick("Preparing batch…", ar: "جارٍ تجهيز الدفعة…")
            : L10n.pick(
                "Resuming from #\(L10n.num(min(totalCount, currentIndex + 1)))…",
                ar: "جارٍ الاستئناف من #\(L10n.num(min(totalCount, currentIndex + 1)))…"
            )
        currentItemMetaTag = ""
        isTakingBreather = false
        stopMode = .none
        pendingMemoryWarningRecovery = false
        videosProcessedSinceSweep = 0
        photosProcessedSinceSweep = 0
        shrunkSinceFlushPrompt = 0
        ewmaSecondsPerItem = nil
        estimatedRemainingSeconds = nil

        phase = .running
        UIApplication.shared.isIdleTimerDisabled = true
        libraryStore?.setBatchRunning(true)

        BatchNotificationManager.shared.clearLiveNotifications()
        BatchNotificationManager.shared.resetPauseGateForActiveRun(batchID: batchID)

        backgroundManager.startBatchSession(
            totalCount: max(1, totalCount),
            completedCount: completedCount,
            savedBytes: totalSavedBytes,
            paceMode: paceMode,
            mediaLabel: mediaNounPlural,
            onExpiration: { [weak self] in
                self?.handleSystemBackgroundExpiration()
            }
        )

        let startCount = totalCount
        let startIdx = currentIndex
        let chosenPace = paceMode
        let logTitle = initialState.scopeTitle ?? "Batch"
        Task.detached(priority: .utility) {
            await BatchDiagnosticsLogger.shared.log(
                category: "Batch",
                "\(isFreshStart ? "Started" : "Resumed") \"\(logTitle)\" at #\(startIdx + 1)/\(startCount) (\(chosenPace.title) Pace)."
            )
        }

        queueTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.runLoop(initialState: initialState, writeManifest: isFreshStart, runToken: runToken)
        }
    }

    private func runLoop(initialState: PersistedBatchQueueState, writeManifest: Bool, runToken: UUID) async {
        // Unified safety teardown: guarantees isIdleTimerDisabled, isBatchRunning, and breather flags
        // NEVER get stuck on ANY exit path, while preventing an exiting superseded run from clobbering a newer run!
        defer {
            if self.activeRunToken == runToken {
                self.stopMode = .none
                self.isTakingBreather = false
                UIApplication.shared.isIdleTimerDisabled = false
                self.libraryStore?.setBatchRunning(false)
            }
        }

        let batchID = initialState.batchID

        if writeManifest {
            await queuePersistence.saveManifest(initialState, resetOriginalsLog: true)
        } else {
            // Ensure manifest exists even if resuming a legacy v4/v5 queue
            await queuePersistence.saveManifest(initialState, resetOriginalsLog: false)
        }

        var pauseReasonToApply: BatchPauseReason?
        var completedNaturally = false
        var stoppedKeepingProgress = false
        var cancelledCompletely = false

        while currentIndex < orderedAssetIDs.count {
            if Task.isCancelled || stopMode != .none || activeRunToken != runToken {
                break
            }

            // 1. Memory-warning recovery breather (3s) + cache purge if iOS warned during previous item
            if pendingMemoryWarningRecovery {
                pendingMemoryWarningRecovery = false
                isTakingBreather = true
                currentPhaseLabel = L10n.pick("Freeing memory (3s breather)…", ar: "تفريغ الذاكرة (استراحة 3 ثوانٍ)…")
                MediaCacheManager.shared.purgeAllCaches()
                PhotoCompressorService.clearGPUCaches()
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                isTakingBreather = false
                if Task.isCancelled || stopMode != .none { break }
            }

            // 2. Smart Thermal Cooldown Guard cleanly between items (polls every 5s, ZERO notification spam!)
            await thermalGuard.waitForSafeTemperatureIfNeeded(
                paceMode: paceMode,
                guardEnabled: activeSettings.thermalCooldownGuard,
                onCooldownTick: { [weak self] in
                    self?.currentPhaseLabel = L10n.pick("Cooling down to stay smooth…", ar: "جارٍ التبريد للحفاظ على السلاسة…")
                    self?.updateBackgroundLiveActivity(forceTitleUpdate: true)
                }
            )
            if Task.isCancelled || stopMode != .none { break }

            let nextID = orderedAssetIDs[currentIndex]
            let itemStartTime = Date()

            // Fetch strictly ONE PHAsset at a time inside autoreleasepool — never hold 11,000 PHAssets in RAM!
            let asset: PHAsset? = autoreleasepool {
                PHAsset.fetchAssets(withLocalIdentifiers: [nextID], options: nil).firstObject
            }

            guard let asset else {
                currentIndex += 1
                completedCount += 1
                await saveLightweightCursor(batchID: batchID, pauseReason: nil, appendedOriginalID: nil)
                continue
            }

            let isVideo = (asset.mediaType == .video)
            let cachedMeta = libraryStore?.cachedMetadata(for: nextID)
            // Cache-first; any `PHAssetResource` size / filename probe runs off `@MainActor`.
            let itemFacts = await resolveItemFacts(for: asset, isVideo: isVideo, cachedMeta: cachedMeta)
            let knownBytes = itemFacts.bytes
            let isScreenRec = itemFacts.isScreenRecording
            if Task.isCancelled || stopMode != .none || activeRunToken != runToken { break }
            let resTag = cachedMeta?.resolutionTag ?? (isVideo ? L10n.pick("Video", ar: "فيديو") : L10n.pick("Photo", ar: "صورة"))
            let itemCategory: StorageCategory = {
                if isScreenRec { return .screenRecordings }
                if isVideo { return .videos }
                if asset.mediaSubtypes.contains(.photoScreenshot) { return .screenshots }
                return .photosAndRAW
            }()

            currentItemProgress = 0
            currentItemMetaTag = "\(resTag) • \(knownBytes > 0 ? ByteSizeFormatter.format(knownBytes) : "iCloud")"
            currentPhaseLabel = isVideo
                ? L10n.pick("Checking video…", ar: "جارٍ فحص الفيديو…")
                : L10n.pick("Checking photo…", ar: "جارٍ فحص الصورة…")
            updateBackgroundLiveActivity(forceTitleUpdate: false)

            // ZERO-DOWNLOAD PRE-SKIP GATE:
            // Check Trash Queue membership, Already-Shrunk IDs, Live Photo policy, and enriched CompressionPlanner
            // BEFORE ever asking PhotoKit to download an asset over Wi-Fi / cellular from iCloud!
            if libraryStore?.trashQueueSet.contains(nextID) == true {
                let reasonLabel = L10n.pick("Already in Trash Queue", ar: "موجود في سلة المحذوفات")
                skippedCount += 1
                currentIndex += 1
                completedCount += 1
                currentItemProgress = 1.0
                appendRecentRecord(
                    PersistedBatchRecord(
                        id: nextID,
                        resolutionTag: resTag,
                        duration: isVideo ? asset.duration : 0,
                        mediaKind: isVideo ? .video : .photo,
                        outcome: .skipped(reason: reasonLabel)
                    )
                )
                await saveLightweightCursor(batchID: batchID, pauseReason: nil, appendedOriginalID: nil)
                updateBackgroundLiveActivity(forceTitleUpdate: true)
                continue
            }

            let isAlreadyShrunkAsset = libraryStore?.isCompressedOutput(nextID) ?? false
            let preDownloadSkipReason: CompressionSkipReason? = {
                if respectSkipAlreadyShrunk && isAlreadyShrunkAsset {
                    return .alreadyShrunkBySwipeClean
                }
                if !isVideo && asset.mediaSubtypes.contains(.photoLive) && activeSettings.livePhotoMode == .skip {
                    return .livePhotoProtected
                }
                if let cachedMeta, cachedMeta.isEnriched && cachedMeta.isVideo == isVideo {
                    let plan = CompressionPlanner.plan(
                        record: cachedMeta,
                        isAlreadyShrunk: isAlreadyShrunkAsset,
                        settings: activeSettings,
                        respectSkipAlreadyShrunk: respectSkipAlreadyShrunk
                    )
                    if case .willSkip(let reason) = plan {
                        return reason
                    }
                }
                return nil
            }()

            if let preSkip = preDownloadSkipReason {
                let reasonLabel = preSkip.runnerLabel
                skippedCount += 1
                currentIndex += 1
                completedCount += 1
                currentItemProgress = 1.0
                appendRecentRecord(
                    PersistedBatchRecord(
                        id: nextID,
                        resolutionTag: resTag,
                        duration: isVideo ? asset.duration : 0,
                        mediaKind: isVideo ? .video : .photo,
                        outcome: .skipped(reason: reasonLabel)
                    )
                )
                await saveLightweightCursor(batchID: batchID, pauseReason: nil, appendedOriginalID: nil)
                let logResTag = resTag
                Task.detached(priority: .utility) {
                    await BatchDiagnosticsLogger.shared.log(
                        category: "PreSkip",
                        "Skipped before iCloud fetch: \(logResTag) reason=\(reasonLabel)"
                    )
                }
                updateBackgroundLiveActivity(forceTitleUpdate: true)
                try? await Task.sleep(nanoseconds: 25_000_000)
                continue
            }

            currentPhaseLabel = isVideo
                ? L10n.pick("Loading video…", ar: "جارٍ تحميل الفيديو…")
                : L10n.pick("Loading photo…", ar: "جارٍ تحميل الصورة…")

            let handle = CompressionCancellationHandle()
            activeHandle = handle
            let startedInBackground = (UIApplication.shared.applicationState != .active)
            let activePace = paceMode
            let videoQoS: DispatchQoS = (activePace == .steady) ? .utility : .userInitiated
            let photoPriority: TaskPriority = (activePace == .steady) ? .utility : .userInitiated

            var itemWasActuallyEncoded = false
            var itemOriginalIDAppended: String? = nil
            let progressGate = BatchProgressThrottle()
            let itemIndex = currentIndex

            do {
                let record: PersistedBatchRecord

                if isVideo {
                    let result = try await VideoCompressorService.compressWithSettings(
                        phAsset: asset,
                        settings: activeSettings,
                        isKnownScreenRecording: isScreenRec,
                        targetAlbumID: targetAlbumID,
                        knownOriginalBytes: knownBytes,
                        transcodeQoS: videoQoS,
                        cancellation: handle
                    ) { [weak self] progress in
                        let value: Double
                        let stage: BatchItemProgressStage
                        switch progress {
                        case .downloadingFromCloud(let p):
                            value = p * 0.40
                            stage = .videoDownloading
                        case .transcoding(let p):
                            value = 0.40 + p * 0.56
                            stage = isScreenRec ? .screenRecordingTranscoding : .videoTranscoding
                        case .savingToLibrary:
                            value = 0.98
                            stage = .videoSaving
                        }
                        // Coalesce on the callback thread: dropped ticks never hop onto @MainActor.
                        guard progressGate.shouldEmit(value, stage: stage) else { return }
                        Task { @MainActor [weak self] in
                            self?.applyThrottledItemProgress(value, stage: stage, itemIndex: itemIndex, runToken: runToken)
                        }
                    }

                    switch result {
                    case .saved(let orig, let comp, let fps, _, _, let createdID):
                        itemWasActuallyEncoded = true
                        itemOriginalIDAppended = nextID
                        let saved = max(0, orig - comp)
                        shrunkCount += 1
                        shrunkSinceFlushPrompt += 1
                        totalSavedBytes += saved
                        totalBeforeBytes += orig
                        totalAfterBytes += comp
                        waveOriginalAssetIDs.append(nextID)
                        flushableOriginalsCount += 1
                        flushableOriginalsBytes += max(0, orig)
                        hasFlushedCurrentOriginals = false

                        libraryStore?.recordCompressionSaved(
                            originalAssetID: nextID,
                            createdAssetID: createdID,
                            category: itemCategory,
                            originalBytes: orig,
                            compressedBytes: comp,
                            recordLedgerNow: false,
                            deferPersistenceIfBatchRunning: true
                        )
                        libraryStore?.queueAssetsForTrash([nextID], deferPersistenceIfBatchRunning: true)

                        record = PersistedBatchRecord(
                            id: nextID,
                            resolutionTag: resTag,
                            duration: asset.duration,
                            mediaKind: .video,
                            outcome: .saved(originalBytes: orig, compressedBytes: comp, fps: fps)
                        )

                    case .skipped(let reason, _, let attempted):
                        itemWasActuallyEncoded = (attempted != nil)
                        skippedCount += 1
                        record = PersistedBatchRecord(
                            id: nextID,
                            resolutionTag: resTag,
                            duration: asset.duration,
                            mediaKind: .video,
                            outcome: .skipped(reason: reason)
                        )
                    }
                } else {
                    let result = try await PhotoCompressorService.compressAndSave(
                        phAsset: asset,
                        settings: activeSettings,
                        targetAlbumID: targetAlbumID,
                        knownOriginalBytes: knownBytes,
                        encodePriority: photoPriority,
                        cancellation: handle
                    ) { [weak self] progress in
                        let value: Double
                        let stage: BatchItemProgressStage
                        switch progress {
                        case .downloadingFromCloud(let p):
                            value = p * 0.50
                            stage = .photoDownloading
                        case .encoding:
                            value = 0.74
                            stage = .photoEncoding
                        case .savingToLibrary:
                            value = 0.96
                            stage = .photoSaving
                        }
                        guard progressGate.shouldEmit(value, stage: stage) else { return }
                        Task { @MainActor [weak self] in
                            self?.applyThrottledItemProgress(value, stage: stage, itemIndex: itemIndex, runToken: runToken)
                        }
                    }

                    switch result {
                    case .saved(let orig, let comp, _, _, let createdID):
                        itemWasActuallyEncoded = true
                        itemOriginalIDAppended = nextID
                        let saved = max(0, orig - comp)
                        shrunkCount += 1
                        shrunkSinceFlushPrompt += 1
                        totalSavedBytes += saved
                        totalBeforeBytes += orig
                        totalAfterBytes += comp
                        waveOriginalAssetIDs.append(nextID)
                        flushableOriginalsCount += 1
                        flushableOriginalsBytes += max(0, orig)
                        hasFlushedCurrentOriginals = false

                        libraryStore?.recordCompressionSaved(
                            originalAssetID: nextID,
                            createdAssetID: createdID,
                            category: itemCategory,
                            originalBytes: orig,
                            compressedBytes: comp,
                            recordLedgerNow: false,
                            deferPersistenceIfBatchRunning: true
                        )
                        libraryStore?.queueAssetsForTrash([nextID], deferPersistenceIfBatchRunning: true)

                        record = PersistedBatchRecord(
                            id: nextID,
                            resolutionTag: resTag,
                            duration: 0,
                            mediaKind: .photo,
                            outcome: .saved(originalBytes: orig, compressedBytes: comp, fps: 0)
                        )

                    case .skipped(let reason, _, let attempted):
                        itemWasActuallyEncoded = (attempted != nil)
                        skippedCount += 1
                        record = PersistedBatchRecord(
                            id: nextID,
                            resolutionTag: resTag,
                            duration: 0,
                            mediaKind: .photo,
                            outcome: .skipped(reason: reason)
                        )
                    }
                }

                // Explicit teardown of cancellation handle immediately after every file
                handle.releaseResources()

                // Advance cursor & cap UI recent activity feed strictly to last 50 items
                currentIndex += 1
                completedCount += 1
                currentItemProgress = 1.0
                appendRecentRecord(record)

                // Lightweight < 1 ms atomic cursor save off main thread
                await saveLightweightCursor(
                    batchID: batchID,
                    pauseReason: nil,
                    appendedOriginalID: itemOriginalIDAppended
                )

                // Debounced wave-plan progress update every 25 items (never rewrite 11,000-ID wave_plans.json every item!)
                if let pid = planID, let cid = chunkID, completedCount % 25 == 0, currentIndex < totalCount {
                    await libraryStore?.wavePlanStore.updateChunkStatus(
                        planID: pid,
                        chunkID: cid,
                        status: .paused(completedCount: completedCount)
                    )
                }

                // Update Live Activity + Optional Silent Milestone Notification
                let elapsedItemSeconds = max(0.15, Date().timeIntervalSince(itemStartTime))
                updateRollingETA(sampleSeconds: elapsedItemSeconds)
                updateBackgroundLiveActivity(forceTitleUpdate: true)

                BatchNotificationManager.shared.notifySilentMilestoneIfEnabled(
                    batchID: batchID,
                    completedCount: completedCount,
                    totalCount: totalCount,
                    savedBytes: totalSavedBytes,
                    paceMode: paceMode,
                    mediaNounPlural: mediaNounPlural
                )

                // Optional Auto-Pause to Flush Originals every N shrunk items
                if autoPauseFlushInterval != .off,
                   shrunkSinceFlushPrompt >= autoPauseFlushInterval.rawValue,
                   currentIndex < orderedAssetIDs.count
                {
                    pauseReasonToApply = .pausedForOriginalsFlush
                    await saveLightweightCursor(batchID: batchID, pauseReason: .pausedForOriginalsFlush, appendedOriginalID: nil)
                    let flushedMilestoneCount = shrunkSinceFlushPrompt
                    Task.detached(priority: .utility) {
                        await BatchDiagnosticsLogger.shared.log(
                            category: "Batch",
                            "Auto-paused after \(flushedMilestoneCount) shrunk items to let user flush originals."
                        )
                    }
                    break
                }

                // Memory Hygiene Sweep & Adaptive Pace Breather between items (only when more items remain)
                if currentIndex < orderedAssetIDs.count && !Task.isCancelled && stopMode == .none {
                    await performPostItemPacingAndHygiene(
                        isVideo: isVideo,
                        fileSizeBytes: knownBytes,
                        didEncode: itemWasActuallyEncoded
                    )
                }
            } catch is CancellationError {
                handle.releaseResources()
                break
            } catch {
                handle.releaseResources()

                let appNotActive = startedInBackground || (UIApplication.shared.applicationState != .active)
                if BatchQueuePersistenceStore.isRecoverableBackgroundInterruption(
                    error,
                    appWasBackgrounded: appNotActive
                ) {
                    pauseReasonToApply = .pausedBySystem
                    await saveLightweightCursor(batchID: batchID, pauseReason: .pausedBySystem, appendedOriginalID: nil)
                    let errMsg = error.localizedDescription
                    let pausedAtItem = currentIndex + 1
                    let totalItemsSnapshot = totalCount
                    Task.detached(priority: .utility) {
                        await BatchDiagnosticsLogger.shared.log(
                            category: "Background",
                            "Paused cleanly at #\(pausedAtItem)/\(totalItemsSnapshot) due to iOS background interruption: \(errMsg)"
                        )
                    }
                    break
                }

                // Non-fatal item failure (e.g. corrupt track or iCloud timeout): record cleanly and keep moving!
                let errMsg = error.localizedDescription
                failedCount += 1
                currentIndex += 1
                completedCount += 1
                appendRecentRecord(
                    PersistedBatchRecord(
                        id: nextID,
                        resolutionTag: resTag,
                        duration: isVideo ? asset.duration : 0,
                        mediaKind: isVideo ? .video : .photo,
                        outcome: .failed(message: errMsg)
                    )
                )
                await saveLightweightCursor(batchID: batchID, pauseReason: nil, appendedOriginalID: nil)
                let failedItemNumber = currentIndex
                Task.detached(priority: .utility) {
                    await BatchDiagnosticsLogger.shared.log(
                        category: "ItemError",
                        "Item #\(failedItemNumber) (\(resTag)) failed: \(errMsg)"
                    )
                }
            }
        }

        // If superseded by a newly launched batch, exit immediately without touching new run state!
        guard activeRunToken == runToken else { return }

        // Determine final exit path cleanly
        if stopMode == .cancelAndClear {
            cancelledCompletely = true
        } else if stopMode == .stopAndKeepProgress {
            stoppedKeepingProgress = true
        } else if stopMode == .pauseByUser {
            pauseReasonToApply = .pausedByUser
        } else if stopMode == .pauseBySystemExpiration {
            pauseReasonToApply = .pausedBySystem
        } else if pauseReasonToApply == nil && currentIndex >= orderedAssetIDs.count {
            completedNaturally = true
        } else if pauseReasonToApply == nil && Task.isCancelled {
            pauseReasonToApply = .pausedByUser
        }

        stopMode = .none
        isTakingBreather = false
        UIApplication.shared.isIdleTimerDisabled = false
        libraryStore?.setBatchRunning(false)

        if let reason = pauseReasonToApply {
            phase = .paused(reason)
            backgroundManager.stopBatchSession(succeeded: false)
            await saveLightweightCursor(batchID: batchID, pauseReason: reason, appendedOriginalID: nil)
            if let pid = planID, let cid = chunkID {
                await libraryStore?.wavePlanStore.updateChunkStatus(
                    planID: pid,
                    chunkID: cid,
                    status: .paused(completedCount: completedCount)
                )
            }
            await libraryStore?.flushPersistenceImmediately()
            await libraryStore?.refreshUnfinishedBatchQueue()

            // Fire AT MOST ONE notification if paused by iOS / flush limit while backgrounded
            switch reason {
            case .pausedBySystem:
                BatchNotificationManager.shared.notifyBatchPausedBySystem(
                    batchID: batchID,
                    completedCount: completedCount,
                    totalCount: totalCount,
                    savedBytes: totalSavedBytes
                )
            case .pausedForOriginalsFlush:
                BatchNotificationManager.shared.notifyPausedForOriginalsFlush(
                    batchID: batchID,
                    completedCount: completedCount,
                    totalCount: totalCount,
                    flushableBytes: flushableOriginalsBytes
                )
            case .pausedByUser, .interruptedCrashRecovery:
                BatchNotificationManager.shared.clearLiveNotifications()
            }
        } else if cancelledCompletely {
            await finalizeClearAndCleanup(batchID: batchID, showSummaryIfWorkDone: completedCount > 0)
        } else if stoppedKeepingProgress {
            await finalizeBatchCompletion(batchID: batchID, wasPartialStop: true)
        } else if completedNaturally {
            await finalizeBatchCompletion(batchID: batchID, wasPartialStop: false)
        }
    }

    // MARK: - Adaptive Pacing & Memory Hygiene Sweep

    private func performPostItemPacingAndHygiene(
        isVideo: Bool,
        fileSizeBytes: Int64,
        didEncode: Bool
    ) async {
        // Count items toward periodic memory hygiene sweep
        if isVideo {
            videosProcessedSinceSweep += 1
        } else {
            photosProcessedSinceSweep += 1
        }

        let needsSteadyMemorySweep: Bool = {
            if isVideo && videosProcessedSinceSweep >= 20 { return true }
            if !isVideo && photosProcessedSinceSweep >= (paceMode == .steady ? 50 : 100) { return true }
            return false
        }()

        if needsSteadyMemorySweep {
            if isVideo { videosProcessedSinceSweep = 0 } else { photosProcessedSinceSweep = 0 }
            MediaCacheManager.shared.purgeAllCaches()
            PhotoCompressorService.clearGPUCaches()

            if paceMode == .steady {
                isTakingBreather = true
                currentPhaseLabel = L10n.pick("Memory & thermal settle (2s)…", ar: "استراحة ذاكرة وحرارة (2 ث)…")
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                isTakingBreather = false
                return
            }
        }

        // Fast-skipped items don't heat up VideoToolbox; keep breathers snappy on 0-second skips
        guard didEncode else {
            try? await Task.sleep(nanoseconds: 30_000_000)
            return
        }

        let breatherSec = thermalGuard.recommendedAdaptiveBreatherSeconds(
            paceMode: paceMode,
            fileSizeBytes: fileSizeBytes,
            isVideo: isVideo
        )
        guard breatherSec > 0.05 else { return }

        if breatherSec >= 1.0 {
            isTakingBreather = true
            let labelSec = "\(L10n.decimal(breatherSec, places: 1))s"
            let labelSecAr = "\(L10n.decimal(breatherSec, places: 1)) ث"
            currentPhaseLabel = thermalGuard.isWarm
                ? L10n.pick("Warm — cooling breather (\(labelSec))…", ar: "دافئ — استراحة تبريد (\(labelSecAr))…")
                : L10n.pick("Steady breather (\(labelSec))…", ar: "استراحة هادئة (\(labelSecAr))…")
        }

        // Sleep in 250ms slices so Pause / Cancel responds immediately
        let totalSlices = max(1, Int((breatherSec / 0.25).rounded()))
        for _ in 0..<totalSlices {
            if Task.isCancelled || stopMode != .none { break }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        isTakingBreather = false
    }

    // MARK: - Completion & Cleanup Helpers

    private func finalizeBatchCompletion(batchID: UUID, wasPartialStop: Bool) async {
        await queuePersistence.clear()
        phase = .completed
        hasSummaryAvailable = true
        currentItemProgress = 1.0
        estimatedRemainingSeconds = nil
        backgroundManager.stopBatchSession(succeeded: !wasPartialStop)

        if let pid = planID, let cid = chunkID {
            let status: WaveChunkStatus = wasPartialStop && currentIndex < totalCount
                ? .paused(completedCount: completedCount)
                : .completed(shrunkCount: shrunkCount, skippedCount: skippedCount, savedBytes: totalSavedBytes)
            await libraryStore?.wavePlanStore.updateChunkStatus(planID: pid, chunkID: cid, status: status)
        }

        if shrunkCount > 0 && totalSavedBytes > 0 && !hasRecordedLedgerForActiveBatch {
            hasRecordedLedgerForActiveBatch = true
            libraryStore?.recordBatchWaveLedgerEntry(
                title: batchTitle.isEmpty ? "Wave Shrink" : batchTitle,
                category: category,
                itemCount: shrunkCount,
                beforeBytes: totalBeforeBytes,
                afterBytes: totalAfterBytes
            )
            if UIApplication.shared.applicationState == .active {
                HapticsManager.shared.celebrationSequence()
            }
        }

        await libraryStore?.flushPersistenceImmediately()
        await libraryStore?.refreshUnfinishedBatchQueue()

        let summaryTitle = batchTitle
        let summaryShrunk = shrunkCount
        let summarySkipped = skippedCount
        let summaryFailed = failedCount
        let summarySaved = totalSavedBytes
        Task.detached(priority: .utility) {
            await BatchDiagnosticsLogger.shared.log(
                category: "Batch",
                "\(wasPartialStop ? "Stopped (progress kept)" : "Completed") \"\(summaryTitle)\": \(summaryShrunk) shrunk, \(summarySkipped) skipped, \(summaryFailed) failed, \(ByteSizeFormatter.format(summarySaved)) saved."
            )
            await BatchTempFileCleaner.sweepStaleTempFiles(minimumAgeSeconds: 5)
        }

        if !wasPartialStop {
            BatchNotificationManager.shared.notifyBatchCompleted(
                batchID: batchID,
                shrunkCount: shrunkCount,
                skippedCount: skippedCount,
                savedBytes: totalSavedBytes,
                flushableOriginalsBytes: flushableOriginalsBytes,
                mediaNounPlural: mediaNounPlural
            )
        } else {
            BatchNotificationManager.shared.clearBatchState(batchID: batchID)
        }
    }

    private func finalizeStopAndKeepProgressFromPaused() {
        let batchID = activeBatchID ?? UUID()
        Task { @MainActor in
            await finalizeBatchCompletion(batchID: batchID, wasPartialStop: true)
        }
    }

    private func finishCancelAndClearImmediately() {
        let batchID = activeBatchID ?? UUID()
        let hadWork = completedCount > 0
        Task { @MainActor in
            await finalizeClearAndCleanup(batchID: batchID, showSummaryIfWorkDone: hadWork)
        }
    }

    private func finalizeClearAndCleanup(batchID: UUID, showSummaryIfWorkDone: Bool) async {
        await queuePersistence.clear()
        BatchNotificationManager.shared.clearBatchState(batchID: batchID)
        backgroundManager.stopBatchSession(succeeded: false)
        UIApplication.shared.isIdleTimerDisabled = false
        libraryStore?.setBatchRunning(false)

        if shrunkCount > 0 && totalSavedBytes > 0 && !hasRecordedLedgerForActiveBatch {
            hasRecordedLedgerForActiveBatch = true
            libraryStore?.recordBatchWaveLedgerEntry(
                title: batchTitle.isEmpty ? "Wave Shrink" : batchTitle,
                category: category,
                itemCount: shrunkCount,
                beforeBytes: totalBeforeBytes,
                afterBytes: totalAfterBytes
            )
            if let pid = planID, let cid = chunkID {
                await libraryStore?.wavePlanStore.updateChunkStatus(
                    planID: pid,
                    chunkID: cid,
                    status: .paused(completedCount: completedCount)
                )
            }
        }

        await libraryStore?.flushPersistenceImmediately()
        await libraryStore?.refreshUnfinishedBatchQueue()

        if showSummaryIfWorkDone {
            phase = .completed
            hasSummaryAvailable = true
        } else {
            phase = .idle
            hasSummaryAvailable = false
        }
    }

    // MARK: - Helpers

    /// Applies a pre-throttled (≤ ~20 Hz) compressor progress tick on `@MainActor`.
    /// Stale hops from a previous item / superseded run are dropped, progress only moves forward within
    /// an item, and the phase label is written only when it actually changes (avoids redundant
    /// `@Observable` invalidations of the runner labels).
    private func applyThrottledItemProgress(
        _ value: Double,
        stage: BatchItemProgressStage,
        itemIndex: Int,
        runToken: UUID
    ) {
        guard isRunning, activeRunToken == runToken, currentIndex == itemIndex else { return }
        let label = phaseLabel(for: stage)
        if currentPhaseLabel != label {
            currentPhaseLabel = label
        }
        let clamped = min(max(value, 0), 1)
        if clamped > currentItemProgress {
            currentItemProgress = clamped
        }
        updateBackgroundLiveActivity(forceTitleUpdate: false)
    }

    private func phaseLabel(for stage: BatchItemProgressStage) -> String {
        switch stage {
        case .videoDownloading:
            return L10n.pick("Downloading video from iCloud…", ar: "جارٍ تنزيل الفيديو من iCloud…")
        case .videoTranscoding:
            return L10n.pick("Shrinking Video (HEVC)…", ar: "جارٍ ضغط الفيديو (HEVC)…")
        case .screenRecordingTranscoding:
            return L10n.pick("Shrinking Screen Recording…", ar: "جارٍ ضغط تسجيل الشاشة…")
        case .videoSaving:
            return L10n.pick("Saving copy & preserving albums…", ar: "جارٍ حفظ النسخة والألبومات…")
        case .photoDownloading:
            return L10n.pick("Downloading photo from iCloud…", ar: "جارٍ تنزيل الصورة من iCloud…")
        case .photoEncoding:
            return L10n.pick("Encoding Display-P3 HEIC…", ar: "جارٍ ضغط الصورة بصيغة HEIC…")
        case .photoSaving:
            return L10n.pick("Saving HEIC & organizing albums…", ar: "جارٍ حفظ الصورة والألبومات…")
        }
    }

    /// Resolves the item's byte size and Screen Recording flag cache-first. Only on a cache miss does it
    /// query `PHAssetResource` — and then strictly on a detached utility task, never on `@MainActor`.
    private func resolveItemFacts(
        for asset: PHAsset,
        isVideo: Bool,
        cachedMeta: AssetMetadataRecord?
    ) async -> (bytes: Int64, isScreenRecording: Bool) {
        let cachedBytes: Int64? = cachedMeta.map { $0.fileSizeBytes }
        let cachedScreenRec: Bool? = {
            if let cachedMeta, cachedMeta.isEnriched { return cachedMeta.isScreenRecording }
            if !isVideo { return false }
            if libraryStore?.screenRecordingIDsSnapshot().contains(asset.localIdentifier) == true { return true }
            return nil
        }()

        if let cachedBytes, let cachedScreenRec {
            return (cachedBytes, cachedScreenRec)
        }

        let box = BatchAssetBox(asset: asset)
        let needsBytes = (cachedBytes == nil)
        let needsScreenRecProbe = (cachedScreenRec == nil)
        let probed = await Task.detached(priority: .utility) { () -> (bytes: Int64, isScreenRecording: Bool) in
            let bytes = needsBytes ? LibraryIndexEngine.computeAssetByteSize(box.asset) : 0
            let screenRec = needsScreenRecProbe ? LibraryIndexEngine.isScreenRecordingAsset(box.asset) : false
            return (bytes, screenRec)
        }.value

        return (cachedBytes ?? probed.bytes, cachedScreenRec ?? probed.isScreenRecording)
    }

    private func appendRecentRecord(_ record: PersistedBatchRecord) {
        recentRecords.append(record)
        if recentRecords.count > 50 {
            recentRecords.removeFirst(recentRecords.count - 50)
        }
    }

    private func saveLightweightCursor(
        batchID: UUID,
        pauseReason: BatchPauseReason?,
        appendedOriginalID: String?
    ) async {
        let cursor = BatchProgressCursor(
            batchID: batchID,
            currentIndex: currentIndex,
            completedCount: completedCount,
            shrunkCount: shrunkCount,
            skippedCount: skippedCount,
            failedCount: failedCount,
            totalSavedBytes: totalSavedBytes,
            totalBeforeBytes: totalBeforeBytes,
            totalAfterBytes: totalAfterBytes,
            recentRecords: recentRecords,
            paceMode: paceMode,
            autoPauseFlushInterval: autoPauseFlushInterval,
            pauseReason: pauseReason,
            lastSavedTimestamp: Date(),
            respectSkipAlreadyShrunk: respectSkipAlreadyShrunk
        )
        await queuePersistence.saveCursor(cursor, appendedOriginalID: appendedOriginalID)
    }

    private func buildSnapshotState(batchID: UUID, pauseReason: BatchPauseReason?) -> PersistedBatchQueueState {
        PersistedBatchQueueState(
            batchID: batchID,
            orderedAssetIDs: orderedAssetIDs,
            pendingAssetIDs: [],
            preset: activeSettings.videoPreset,
            photoPreset: activeSettings.photoPreset,
            includeLivePhotos: activeSettings.includeLivePhotos,
            targetAlbumID: targetAlbumID,
            scopeTitle: batchTitle,
            completedRecords: recentRecords,
            totalSavedBytes: totalSavedBytes,
            planID: planID,
            chunkID: chunkID,
            category: category,
            waveOriginalAssetIDs: waveOriginalAssetIDs,
            totalBeforeBytes: totalBeforeBytes,
            totalAfterBytes: totalAfterBytes,
            settings: activeSettings,
            currentIndex: currentIndex,
            completedCount: completedCount,
            shrunkCount: shrunkCount,
            skippedCount: skippedCount,
            failedCount: failedCount,
            paceMode: paceMode,
            autoPauseFlushInterval: autoPauseFlushInterval,
            pauseReason: pauseReason,
            respectSkipAlreadyShrunk: respectSkipAlreadyShrunk
        )
    }

    private func updateRollingETA(sampleSeconds: Double) {
        let clamped = min(max(sampleSeconds, 0.2), 180.0)
        if let prev = ewmaSecondsPerItem {
            ewmaSecondsPerItem = prev * 0.78 + clamped * 0.22
        } else {
            ewmaSecondsPerItem = clamped
        }
        if let rate = ewmaSecondsPerItem, remainingCount > 0 {
            estimatedRemainingSeconds = rate * Double(remainingCount)
        } else {
            estimatedRemainingSeconds = nil
        }
    }

    private func updateBackgroundLiveActivity(forceTitleUpdate: Bool) {
        backgroundManager.updateProgress(
            completedCount: completedCount,
            totalCount: max(1, totalCount),
            currentItemProgress: currentItemProgress,
            savedBytes: totalSavedBytes,
            paceMode: paceMode,
            isCoolingDown: thermalGuard.isCoolingDown,
            etaText: formattedETA,
            mediaLabel: mediaNounPlural,
            forceTitleUpdate: forceTitleUpdate
        )
    }

    private func recomputeFlushableStats() {
        flushableOriginalsCount = waveOriginalAssetIDs.count
        guard let store = libraryStore, !waveOriginalAssetIDs.isEmpty else {
            flushableOriginalsBytes = 0
            return
        }
        let meta = store.allMetadataSnapshot()
        var sum: Int64 = 0
        for id in waveOriginalAssetIDs {
            sum += meta[id]?.fileSizeBytes ?? 0
        }
        flushableOriginalsBytes = sum
    }
}
