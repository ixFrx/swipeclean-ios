import AVFoundation
import CoreMedia
import Foundation
import Photos
import UIKit
import os

/// Resolution presets for the single-video 60fps-preserving HEVC compressor.
enum VideoCompressionPreset: String, CaseIterable, Identifiable, Sendable {
    case qhd1440p
    case fullHD1080p
    case hd720p

    var id: String { rawValue }

    var title: String {
        switch self {
        case .qhd1440p:
            return "2K (1440p)"
        case .fullHD1080p:
            return "1080p"
        case .hd720p:
            return "720p"
        }
    }

    var targetShortEdge: CGFloat {
        switch self {
        case .qhd1440p:
            return 1440
        case .fullHD1080p:
            return 1080
        case .hd720p:
            return 720
        }
    }

    /// Exact HEVC bitrate ceiling & quality floor (bits/sec) based strictly on ACTUAL output short edge and native FPS.
    static func bitrateBounds(
        forOutputShortEdge targetShortEdge: CGFloat,
        fps: Double
    ) -> (ceilingBps: Double, floorBps: Double) {
        let isHighFPS = fps >= 45.0
        if targetShortEdge >= 1400 {
            return isHighFPS ? (10_000_000, 5_000_000) : (6_500_000, 3_500_000)
        } else if targetShortEdge >= 1000 {
            return isHighFPS ? (6_500_000, 3_500_000) : (4_000_000, 2_200_000)
        } else if targetShortEdge >= 700 {
            return isHighFPS ? (3_200_000, 1_800_000) : (2_000_000, 1_100_000)
        } else {
            let pixelRatio = max(0.4, Double(targetShortEdge * targetShortEdge) / Double(720 * 720))
            let base720Ceiling: Double = isHighFPS ? 3_200_000 : 2_000_000
            let base720Floor: Double = isHighFPS ? 1_800_000 : 1_100_000
            let minFloor: Double = isHighFPS ? 1_200_000 : 800_000
            let scaledFloor = max(minFloor, base720Floor * pixelRatio)
            let scaledCeiling = max(scaledFloor, base720Ceiling * pixelRatio)
            return (scaledCeiling, scaledFloor)
        }
    }

    /// Computes final relative HEVC target bitrate clamped cleanly between quality floor and ceiling.
    static func smartTargetBitrate(
        outputShortEdge: CGFloat,
        fps: Double,
        sourceBitrateBps: Double,
        isSourceHEVC: Bool
    ) -> (targetBps: Int, ceilingBps: Double, floorBps: Double) {
        let bounds = bitrateBounds(forOutputShortEdge: outputShortEdge, fps: fps)
        let relativeMultiplier: Double = isSourceHEVC ? 0.65 : 0.55
        let relativeTarget = sourceBitrateBps > 0 ? (sourceBitrateBps * relativeMultiplier) : bounds.ceilingBps
        let finalTargetBps = max(bounds.floorBps, min(bounds.ceilingBps, relativeTarget))
        return (Int(finalTargetBps.rounded()), bounds.ceilingBps, bounds.floorBps)
    }

    func bitrateLabel(for specs: VideoSourceSpecs) -> String {
        let outputShortEdge = min(specs.shortEdge, targetShortEdge)
        let plan = Self.smartTargetBitrate(
            outputShortEdge: outputShortEdge,
            fps: specs.nominalFPS,
            sourceBitrateBps: specs.estimatedBitrate,
            isSourceHEVC: specs.isSourceHEVC
        )
        let mbps = Double(plan.targetBps) / 1_000_000.0
        return String(format: "~%.1f Mbps HEVC", mbps)
    }

    func isEnabled(for specs: VideoSourceSpecs, isTrimmed: Bool = false) -> Bool {
        let shortEdge = specs.shortEdge
        switch self {
        case .qhd1440p:
            if shortEdge > 1440 { return true }
            if shortEdge >= 1400 {
                if isTrimmed { return true }
                let floor = Self.bitrateBounds(forOutputShortEdge: shortEdge, fps: specs.nominalFPS).floorBps
                return !specs.isSourceHEVC || specs.estimatedBitrate > floor * 1.12
            }
            return false
        case .fullHD1080p:
            if shortEdge > 1080 { return true }
            if shortEdge >= 1000 {
                if isTrimmed { return true }
                let floor = Self.bitrateBounds(forOutputShortEdge: shortEdge, fps: specs.nominalFPS).floorBps
                return !specs.isSourceHEVC || specs.estimatedBitrate > floor * 1.12
            }
            return false
        case .hd720p:
            return true
        }
    }
}

/// Smart Cap presets for Batch 60fps Video Shrink — strictly NEVER upscales any video.
enum SmartCapPreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case cap2K1440p
    case cap1080p
    case cap720p

    var id: String { rawValue }

    var title: String {
        switch self {
        case .cap2K1440p:
            return "Smart Cap: 2K (Max 1440p)"
        case .cap1080p:
            return "Smart Cap: 1080p (Max 1080p)"
        case .cap720p:
            return "Smart Cap: 720p (Max 720p)"
        }
    }

    var shortTitle: String {
        switch self {
        case .cap2K1440p:
            return "Max 2K"
        case .cap1080p:
            return "Max 1080p"
        case .cap720p:
            return "Max 720p"
        }
    }

    var subtitle: String {
        switch self {
        case .cap2K1440p:
            return "4K → 2K • 1080p & 720p stay native • Never upscales"
        case .cap1080p:
            return "4K & 2K → 1080p • 720p & lower stay native • Never upscales"
        case .cap720p:
            return "Above 720p → 720p • ≤720p stays native • Never upscales"
        }
    }

    var capShortEdge: CGFloat {
        switch self {
        case .cap2K1440p:
            return 1440
        case .cap1080p:
            return 1080
        case .cap720p:
            return 720
        }
    }
}

/// Source video specifications displayed in the Shrink sheet prior to transcoding.
struct VideoSourceSpecs: Sendable {
    let displayWidth: Int
    let displayHeight: Int
    let naturalSize: CGSize
    let nominalFPS: Double
    let duration: TimeInterval
    let fileSizeBytes: Int64
    let estimatedBitrate: Double
    let isSourceHEVC: Bool

    var shortEdge: CGFloat {
        min(CGFloat(displayWidth), CGFloat(displayHeight))
    }

    var formattedFPS: String {
        let rounded = nominalFPS.rounded()
        if abs(nominalFPS - rounded) < 0.2 {
            return "\(Int(rounded)) fps"
        }
        return String(format: "%.1f fps", nominalFPS)
    }

    var summaryLine: String {
        var parts: [String] = []
        if displayWidth > 0 && displayHeight > 0 {
            parts.append("\(displayWidth)×\(displayHeight)")
        }
        if nominalFPS > 0 {
            parts.append(formattedFPS)
        }
        if fileSizeBytes > 0 {
            parts.append(ByteSizeFormatter.format(fileSizeBytes))
        } else {
            parts.append("iCloud")
        }
        return parts.joined(separator: " • ")
    }
}

/// Progress phase emitted while fetching from iCloud and transcoding via `AVAssetReader`/`AVAssetWriter`.
enum VideoCompressionProgress: Sendable {
    case downloadingFromCloud(Double)
    case transcoding(Double)
    case savingToLibrary
}

/// Final outcome after pre-encode screening or hardware transcoding + size verification.
enum VideoCompressionResult: Sendable {
    case saved(
        originalBytes: Int64,
        compressedBytes: Int64,
        preservedFPS: Double,
        originalDuration: TimeInterval,
        outputDuration: TimeInterval
    )
    case skipped(
        reason: String,
        originalBytes: Int64,
        attemptedBytes: Int64?
    )
}

enum VideoCompressionError: LocalizedError, Sendable {
    case missingVideoTrack
    case unavailableAVAsset
    case failedToStartPipeline(String)
    case transcodingFailed(String)

    var errorDescription: String? {
        switch self {
        case .missingVideoTrack:
            return "Could not read a valid video track from this asset."
        case .unavailableAVAsset:
            return "Unable to load this video from Photos or iCloud."
        case .failedToStartPipeline(let detail):
            return "Could not initialize hardware encoder: \(detail)"
        case .transcodingFailed(let detail):
            return "Video compression failed: \(detail)"
        }
    }
}

private struct SendableAVAssetBox: @unchecked Sendable {
    let avAsset: AVAsset
}

private struct SendablePHAssetBox: @unchecked Sendable {
    let asset: PHAsset
}

/// Thread-safe cancellation token shared between SwiftUI UI controls, PhotoKit iCloud fetches,
/// and `AVAssetReader`/`AVAssetWriter` serial processing queues.
final class CompressionCancellationHandle: @unchecked Sendable {
    private struct State {
        var isCancelled = false
        var photoRequestID: PHImageRequestID = PHInvalidImageRequestID
        var reader: AVAssetReader?
        var writer: AVAssetWriter?
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    var isCancelled: Bool {
        lock.withLock { $0.isCancelled }
    }

    func setPhotoRequestID(_ id: PHImageRequestID) {
        let shouldCancelNow: Bool = lock.withLock { state in
            state.photoRequestID = id
            return state.isCancelled
        }
        if shouldCancelNow && id != PHInvalidImageRequestID {
            PHImageManager.default().cancelImageRequest(id)
        }
    }

    func attachPipeline(reader: AVAssetReader, writer: AVAssetWriter) {
        let shouldCancelNow: Bool = lock.withLock { state in
            state.reader = reader
            state.writer = writer
            return state.isCancelled
        }
        if shouldCancelNow {
            reader.cancelReading()
            writer.cancelWriting()
        }
    }

    func cancel() {
        let targets: (PHImageRequestID, AVAssetReader?, AVAssetWriter?) = lock.withLock { state in
            state.isCancelled = true
            let requestID = state.photoRequestID
            state.photoRequestID = PHInvalidImageRequestID
            let reader = state.reader
            let writer = state.writer
            return (requestID, reader, writer)
        }

        if targets.0 != PHInvalidImageRequestID {
            PHImageManager.default().cancelImageRequest(targets.0)
        }
        targets.1?.cancelReading()
        targets.2?.cancelWriting()
    }
}

/// Hardware-accelerated HEVC video transcoder built directly on `AVAssetReader` + `AVAssetWriter`
/// so native source frame rates (60fps stays 60fps, 30fps stays 30fps), exact presentation timestamps,
/// optional single-pass trimming, and strict no-upscale Smart Cap sizing are preserved.
enum VideoCompressorService {
    /// Inspects source dimensions, frame rate, duration, and byte size asynchronously.
    static func inspectSpecs(
        for phAsset: PHAsset,
        knownByteSize: Int64?,
        cancellation: CompressionCancellationHandle
    ) async throws -> VideoSourceSpecs {
        let byteSize: Int64
        if let knownByteSize, knownByteSize > 0 {
            byteSize = knownByteSize
        } else {
            let box = SendablePHAssetBox(asset: phAsset)
            byteSize = await Task.detached(priority: .userInitiated) {
                FileSizeCacheStore.computeAssetByteSize(box.asset)
            }.value
        }

        let localAVAsset = try? await requestAVAsset(
            for: phAsset,
            allowNetwork: false,
            cancellation: cancellation,
            onCloudProgress: { _ in }
        )

        if let avAsset = localAVAsset?.avAsset,
           let videoTrack = try? await avAsset.loadTracks(withMediaType: .video).first
        {
            let naturalSize = (try? await videoTrack.load(.naturalSize)) ?? CGSize(width: phAsset.pixelWidth, height: phAsset.pixelHeight)
            let preferredTransform = (try? await videoTrack.load(.preferredTransform)) ?? .identity
            let nominalFPS = Double((try? await videoTrack.load(.nominalFrameRate)) ?? 30)
            let dataRate = Double((try? await videoTrack.load(.estimatedDataRate)) ?? 0)
            let isHEVC = await isHEVCVideoTrack(videoTrack)
            let transformed = naturalSize.applying(preferredTransform)
            let displayW = max(1, Int(abs(transformed.width).rounded()))
            let displayH = max(1, Int(abs(transformed.height).rounded()))
            let fallbackBitrate = phAsset.duration > 0
                ? max(0, (Double(byteSize) * 8.0 / phAsset.duration) - 128_000.0)
                : 0

            return VideoSourceSpecs(
                displayWidth: displayW,
                displayHeight: displayH,
                naturalSize: naturalSize,
                nominalFPS: nominalFPS > 0 ? nominalFPS : 30.0,
                duration: phAsset.duration,
                fileSizeBytes: byteSize,
                estimatedBitrate: dataRate > 0 ? dataRate : fallbackBitrate,
                isSourceHEVC: isHEVC
            )
        }

        let fallbackBitrate = (phAsset.duration > 0 && byteSize > 0)
            ? max(0, (Double(byteSize) * 8.0 / phAsset.duration) - 128_000.0)
            : 25_000_000.0
        return VideoSourceSpecs(
            displayWidth: phAsset.pixelWidth,
            displayHeight: phAsset.pixelHeight,
            naturalSize: CGSize(width: phAsset.pixelWidth, height: phAsset.pixelHeight),
            nominalFPS: 30.0,
            duration: phAsset.duration,
            fileSizeBytes: byteSize,
            estimatedBitrate: fallbackBitrate,
            isSourceHEVC: false
        )
    }

    /// Loads an `AVPlayerItem` and generates a lightweight 9-frame upright filmstrip for the Trim bar.
    @MainActor
    static func loadTrimPreviewAndFilmstrip(
        for phAsset: PHAsset,
        frameCount: Int = 9,
        cancellation: CompressionCancellationHandle
    ) async -> (playerItem: AVPlayerItem?, thumbnails: [UIImage]) {
        guard let box = try? await requestAVAsset(
            for: phAsset,
            allowNetwork: true,
            cancellation: cancellation,
            onCloudProgress: { _ in }
        ) else {
            return (nil, [])
        }

        let playerItem = AVPlayerItem(asset: box.avAsset)
        let fallbackDuration = phAsset.duration

        let thumbs: [UIImage] = await Task.detached(priority: .userInitiated) {
            let avAsset = box.avAsset
            let durationSeconds = (try? await avAsset.load(.duration).seconds) ?? fallbackDuration
            guard durationSeconds.isFinite && durationSeconds > 0 else { return [] }

            let generator = AVAssetImageGenerator(asset: avAsset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 140, height: 140)
            generator.requestedTimeToleranceBefore = CMTime(seconds: 0.35, preferredTimescale: 600)
            generator.requestedTimeToleranceAfter = CMTime(seconds: 0.35, preferredTimescale: 600)

            let count = max(3, frameCount)
            var images: [UIImage] = []
            images.reserveCapacity(count)

            for i in 0..<count {
                if cancellation.isCancelled || Task.isCancelled { break }
                let fraction = count == 1 ? 0.0 : Double(i) / Double(count - 1)
                let seconds = min(max(0, durationSeconds * fraction), max(0, durationSeconds - 0.05))
                let cmTime = CMTime(seconds: seconds, preferredTimescale: 600)
                if let result = try? await generator.image(at: cmTime) {
                    images.append(UIImage(cgImage: result.image))
                }
            }
            return images
        }.value

        return (playerItem, thumbs)
    }

    /// Single-video Trim + Resize + 60fps HEVC transcode in one pass.
    static func compressAndSave(
        phAsset: PHAsset,
        preset: VideoCompressionPreset,
        trimRange: CMTimeRange? = nil,
        targetAlbumID: String? = nil,
        knownOriginalBytes: Int64,
        cancellation: CompressionCancellationHandle,
        onProgress: @escaping @Sendable (VideoCompressionProgress) -> Void
    ) async throws -> VideoCompressionResult {
        try await executeCompression(
            phAsset: phAsset,
            capShortEdge: preset.targetShortEdge,
            trimRange: trimRange,
            targetAlbumID: targetAlbumID,
            knownOriginalBytes: knownOriginalBytes,
            minimumSavingsFraction: trimRange == nil ? 0.05 : 0.0,
            allowSaveEvenIfNotSmaller: trimRange != nil,
            cancellation: cancellation,
            onProgress: onProgress
        )
    }

    /// Batch Smart-Cap 60fps HEVC transcode — strictly never upscales and skips items
    /// that do not save at least 5% compared to the original file size.
    static func compressWithSmartCap(
        phAsset: PHAsset,
        preset: SmartCapPreset,
        targetAlbumID: String? = nil,
        knownOriginalBytes: Int64,
        cancellation: CompressionCancellationHandle,
        onProgress: @escaping @Sendable (VideoCompressionProgress) -> Void
    ) async throws -> VideoCompressionResult {
        try await executeCompression(
            phAsset: phAsset,
            capShortEdge: preset.capShortEdge,
            trimRange: nil,
            targetAlbumID: targetAlbumID,
            knownOriginalBytes: knownOriginalBytes,
            minimumSavingsFraction: 0.05,
            allowSaveEvenIfNotSmaller: false,
            cancellation: cancellation,
            onProgress: onProgress
        )
    }

    // MARK: - Unified Hardware Transcode Core

    private static func executeCompression(
        phAsset: PHAsset,
        capShortEdge: CGFloat,
        trimRange: CMTimeRange?,
        targetAlbumID: String?,
        knownOriginalBytes: Int64,
        minimumSavingsFraction: Double,
        allowSaveEvenIfNotSmaller: Bool,
        cancellation: CompressionCancellationHandle,
        onProgress: @escaping @Sendable (VideoCompressionProgress) -> Void
    ) async throws -> VideoCompressionResult {
        if cancellation.isCancelled { throw CancellationError() }

        let avAssetBox = try await requestAVAsset(
            for: phAsset,
            allowNetwork: true,
            cancellation: cancellation,
            onCloudProgress: { progress in
                onProgress(.downloadingFromCloud(progress))
            }
        )
        if cancellation.isCancelled { throw CancellationError() }

        let avAsset = avAssetBox.avAsset
        let videoTracks = try await avAsset.loadTracks(withMediaType: .video)
        guard let videoTrack = videoTracks.first else {
            throw VideoCompressionError.missingVideoTrack
        }

        let naturalSize = try await videoTrack.load(.naturalSize)
        let preferredTransform = try await videoTrack.load(.preferredTransform)
        let nominalFPS = Double(try await videoTrack.load(.nominalFrameRate))
        let effectiveFPS = nominalFPS > 0 ? nominalFPS : 30.0
        let durationTime = try await avAsset.load(.duration)
        let originalDuration = max(durationTime.seconds.isFinite ? durationTime.seconds : phAsset.duration, 0.1)

        // Clamp trim range safely inside the video duration.
        let validatedTrimRange: CMTimeRange?
        let expectedOutputDuration: TimeInterval
        if let trimRange, trimRange.duration.seconds > 0.25 {
            let clampedStart = max(0, min(trimRange.start.seconds, originalDuration - 0.25))
            let clampedDuration = min(trimRange.duration.seconds, originalDuration - clampedStart)
            if clampedStart > 0.04 || clampedDuration < originalDuration - 0.04 {
                validatedTrimRange = CMTimeRange(
                    start: CMTime(seconds: clampedStart, preferredTimescale: 600),
                    duration: CMTime(seconds: clampedDuration, preferredTimescale: 600)
                )
                expectedOutputDuration = max(0.1, clampedDuration)
            } else {
                validatedTrimRange = nil
                expectedOutputDuration = originalDuration
            }
        } else {
            validatedTrimRange = nil
            expectedOutputDuration = originalDuration
        }

        var originalBytes = knownOriginalBytes
        if originalBytes <= 0 {
            if let urlAsset = avAsset as? AVURLAsset,
               let values = try? urlAsset.url.resourceValues(forKeys: [.fileSizeKey]),
               let fileSize = values.fileSize
            {
                originalBytes = Int64(fileSize)
            } else {
                originalBytes = FileSizeCacheStore.computeAssetByteSize(phAsset)
            }
        }

        // Measure actual source bitrate and detect source codec (HEVC vs H.264/non-HEVC).
        let rawEstimatedDataRate = Double((try? await videoTrack.load(.estimatedDataRate)) ?? 0)
        let sourceBitrateBps: Double
        if rawEstimatedDataRate > 0 {
            sourceBitrateBps = rawEstimatedDataRate
        } else if originalBytes > 0 && originalDuration > 0 {
            sourceBitrateBps = max(0, (Double(originalBytes) * 8.0 / originalDuration) - 128_000.0)
        } else {
            sourceBitrateBps = 0
        }
        let isSourceHEVC = await isHEVCVideoTrack(videoTrack)

        // Strict NO-UPSCALE math: targetShortEdge = min(sourceShortEdge, capShortEdge), even pixels (& ~1).
        let sourceShortEdge = min(max(2, abs(naturalSize.width)), max(2, abs(naturalSize.height)))
        let outputDimensions = computeNoUpscaleDimensions(
            naturalSize: naturalSize,
            capShortEdge: capShortEdge
        )
        let actualOutputShortEdge = CGFloat(min(outputDimensions.width, outputDimensions.height))
        let isSameResolution = abs(actualOutputShortEdge - sourceShortEdge) <= 1.0

        let bitratePlan = VideoCompressionPreset.smartTargetBitrate(
            outputShortEdge: actualOutputShortEdge,
            fps: effectiveFPS,
            sourceBitrateBps: sourceBitrateBps,
            isSourceHEVC: isSourceHEVC
        )

        // Fast pre-encode skip: when not trimming and not downscaling resolution, skip already-lean HEVC clips
        // before spinning up AVAssetReader / AVAssetWriter to save time and battery.
        if validatedTrimRange == nil
            && isSameResolution
            && isSourceHEVC
            && sourceBitrateBps > 0
            && sourceBitrateBps <= bitratePlan.floorBps * 1.12
        {
            let mbpsString = String(format: "%.1f", sourceBitrateBps / 1_000_000.0)
            return .skipped(
                reason: "Already Lean (\(mbpsString) Mbps HEVC)",
                originalBytes: originalBytes,
                attemptedBytes: nil
            )
        }

        let audioTracks = (try? await avAsset.loadTracks(withMediaType: .audio)) ?? []
        let audioTrack = audioTracks.first

        let tempOutputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("swipeclean_hevc_\(UUID().uuidString).mov")
        defer {
            try? FileManager.default.removeItem(at: tempOutputURL)
        }

        try await runReaderWriterTranscode(
            avAsset: avAsset,
            videoTrack: videoTrack,
            audioTrack: audioTrack,
            outputURL: tempOutputURL,
            outputDimensions: outputDimensions,
            preferredTransform: preferredTransform,
            effectiveFPS: effectiveFPS,
            targetBitrate: bitratePlan.targetBps,
            trimRange: validatedTrimRange,
            expectedDurationSeconds: expectedOutputDuration,
            cancellation: cancellation,
            onProgress: { progress in
                onProgress(.transcoding(progress))
            }
        )

        if cancellation.isCancelled { throw CancellationError() }

        let outputValues = try tempOutputURL.resourceValues(forKeys: [.fileSizeKey])
        let compressedBytes = Int64(outputValues.fileSize ?? 0)

        // Post-encode 5% safety guard fallback: never save a duplicate or trash original unless genuinely smaller.
        if !allowSaveEvenIfNotSmaller && originalBytes > 0 {
            let maxAcceptableBytes = Double(originalBytes) * (1.0 - minimumSavingsFraction)
            if Double(compressedBytes) >= maxAcceptableBytes {
                return .skipped(
                    reason: "Already Optimal",
                    originalBytes: originalBytes,
                    attemptedBytes: compressedBytes
                )
            }
        }

        onProgress(.savingToLibrary)

        let originalCreationDate = phAsset.creationDate
        let originalLocation = phAsset.location
        let originalIsFavorite = phAsset.isFavorite
        let modifiableAlbumIDs = PhotoAlbumPreserver.modifiableAlbumIdentifiers(
            containing: phAsset,
            extraAlbumID: targetAlbumID
        )

        try await PhotoAlbumPreserver.saveMediaToLibrary(
            fileURL: tempOutputURL,
            resourceType: .video,
            originalCreationDate: originalCreationDate,
            originalLocation: originalLocation,
            originalIsFavorite: originalIsFavorite,
            modifiableAlbumIDs: modifiableAlbumIDs
        )

        return .saved(
            originalBytes: max(originalBytes, compressedBytes),
            compressedBytes: compressedBytes,
            preservedFPS: effectiveFPS,
            originalDuration: originalDuration,
            outputDuration: expectedOutputDuration
        )
    }

    // MARK: - Private Pipeline Helpers

    /// Detects whether the source video track is already encoded in HEVC (`kCMVideoCodecType_HEVC`).
    private static func isHEVCVideoTrack(_ videoTrack: AVAssetTrack) async -> Bool {
        guard let descriptions = try? await videoTrack.load(.formatDescriptions),
              let firstDesc = descriptions.first
        else {
            return false
        }
        return CMFormatDescriptionGetMediaSubType(firstDesc) == kCMVideoCodecType_HEVC
    }

    private static func requestAVAsset(
        for phAsset: PHAsset,
        allowNetwork: Bool,
        cancellation: CompressionCancellationHandle,
        onCloudProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> SendableAVAssetBox {
        try await withCheckedThrowingContinuation { continuation in
            let resumeGuard = OSAllocatedUnfairLock(initialState: false)
            let options = PHVideoRequestOptions()
            options.isNetworkAccessAllowed = allowNetwork
            options.deliveryMode = .highQualityFormat
            options.version = .current
            options.progressHandler = { progress, error, _, _ in
                guard error == nil else { return }
                onCloudProgress(progress)
            }

            let requestID = PHImageManager.default().requestAVAsset(
                forVideo: phAsset,
                options: options
            ) { avAsset, _, info in
                let alreadyResumed = resumeGuard.withLock { flag -> Bool in
                    if flag { return true }
                    flag = true
                    return false
                }
                guard !alreadyResumed else { return }

                let isCancelled = (info?[PHImageCancelledKey] as? Bool) ?? false
                if isCancelled || cancellation.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                if let error = info?[PHImageErrorKey] as? Error {
                    continuation.resume(throwing: error)
                    return
                }
                guard let avAsset else {
                    continuation.resume(throwing: VideoCompressionError.unavailableAVAsset)
                    return
                }
                continuation.resume(returning: SendableAVAssetBox(avAsset: avAsset))
            }

            cancellation.setPhotoRequestID(requestID)
        }
    }

    /// Computes even pixel output dimensions (`& ~1`) strictly never exceeding `sourceShortEdge`.
    static func computeNoUpscaleDimensions(
        naturalSize: CGSize,
        capShortEdge: CGFloat
    ) -> (width: Int, height: Int) {
        let rawWidth = max(2, abs(naturalSize.width))
        let rawHeight = max(2, abs(naturalSize.height))
        let sourceShortEdge = min(rawWidth, rawHeight)
        let targetShortEdge = min(sourceShortEdge, capShortEdge)

        let scale = sourceShortEdge > 0 ? (targetShortEdge / sourceShortEdge) : 1.0
        let scaledW = makeEven(rawWidth * scale)
        let scaledH = makeEven(rawHeight * scale)
        return (scaledW, scaledH)
    }

    private static func makeEven(_ value: CGFloat) -> Int {
        let rounded = max(2, Int(value.rounded()))
        return max(2, rounded & ~1)
    }

    private static func normalizedTransform(_ transform: CGAffineTransform) -> CGAffineTransform {
        CGAffineTransform(
            a: transform.a,
            b: transform.b,
            c: transform.c,
            d: transform.d,
            tx: 0,
            ty: 0
        )
    }

    private static func runReaderWriterTranscode(
        avAsset: AVAsset,
        videoTrack: AVAssetTrack,
        audioTrack: AVAssetTrack?,
        outputURL: URL,
        outputDimensions: (width: Int, height: Int),
        preferredTransform: CGAffineTransform,
        effectiveFPS: Double,
        targetBitrate: Int,
        trimRange: CMTimeRange?,
        expectedDurationSeconds: Double,
        cancellation: CompressionCancellationHandle,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws {
        var audioSampleRate: Double = 44_100
        var audioChannels: Int = 2
        if let audioTrack {
            if let descriptions = try? await audioTrack.load(.formatDescriptions),
               let firstDesc = descriptions.first,
               let asbd = firstDesc.audioStreamBasicDescription
            {
                if asbd.mSampleRate > 0 {
                    audioSampleRate = asbd.mSampleRate
                }
                if asbd.mChannelsPerFrame > 0 {
                    audioChannels = min(max(Int(asbd.mChannelsPerFrame), 1), 2)
                }
            }
        }

        let reader = try AVAssetReader(asset: avAsset)
        if let trimRange {
            reader.timeRange = trimRange
        }

        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mov)
        writer.shouldOptimizeForNetworkUse = true

        let videoReaderSettings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        ]
        let videoReaderOutput = AVAssetReaderTrackOutput(
            track: videoTrack,
            outputSettings: videoReaderSettings
        )
        videoReaderOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(videoReaderOutput) else {
            throw VideoCompressionError.failedToStartPipeline("Cannot attach video reader output.")
        }
        reader.add(videoReaderOutput)

        // Preserve exact 60fps / 30fps timestamps; safely cap VideoToolbox encoder hint at 60 for >60fps Slo-Mo.
        let safeHintFPS = min(max(1, Int(effectiveFPS.rounded())), 60)
        let compressionProperties: [String: Any] = [
            AVVideoAverageBitRateKey: targetBitrate,
            AVVideoExpectedSourceFrameRateKey: safeHintFPS,
            AVVideoMaxKeyFrameIntervalKey: safeHintFPS,
            AVVideoAllowFrameReorderingKey: true
        ]
        let videoWriterSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: outputDimensions.width,
            AVVideoHeightKey: outputDimensions.height,
            AVVideoScalingModeKey: AVVideoScalingModeResizeAspect,
            AVVideoCompressionPropertiesKey: compressionProperties
        ]
        let videoWriterInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoWriterSettings)
        videoWriterInput.expectsMediaDataInRealTime = false
        videoWriterInput.transform = normalizedTransform(preferredTransform)
        guard writer.canAdd(videoWriterInput) else {
            throw VideoCompressionError.failedToStartPipeline("Cannot attach HEVC video writer input.")
        }
        writer.add(videoWriterInput)

        var audioReaderOutput: AVAssetReaderTrackOutput?
        var audioWriterInput: AVAssetWriterInput?

        if let audioTrack {
            let pcmSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: audioSampleRate,
                AVNumberOfChannelsKey: audioChannels,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsNonInterleaved: false
            ]
            let aOutput = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: pcmSettings)
            aOutput.alwaysCopiesSampleData = false

            let aacSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVEncoderBitRateKey: 128_000,
                AVSampleRateKey: audioSampleRate,
                AVNumberOfChannelsKey: audioChannels
            ]
            let aInput = AVAssetWriterInput(mediaType: .audio, outputSettings: aacSettings)
            aInput.expectsMediaDataInRealTime = false

            if reader.canAdd(aOutput) && writer.canAdd(aInput) {
                reader.add(aOutput)
                writer.add(aInput)
                audioReaderOutput = aOutput
                audioWriterInput = aInput
            }
        }

        cancellation.attachPipeline(reader: reader, writer: writer)

        guard reader.startReading() else {
            let msg = reader.error?.localizedDescription ?? "Reader failed to start."
            throw VideoCompressionError.failedToStartPipeline(msg)
        }
        guard writer.startWriting() else {
            reader.cancelReading()
            let msg = writer.error?.localizedDescription ?? "Writer failed to start."
            throw VideoCompressionError.failedToStartPipeline(msg)
        }

        // Start session cleanly on the first actual video sample PTS (eliminates black lead-in & A/V drift when trimmed).
        let session = TranscodeExecutionSession(
            reader: reader,
            writer: writer,
            videoOutput: videoReaderOutput,
            videoInput: videoWriterInput,
            audioOutput: audioReaderOutput,
            audioInput: audioWriterInput,
            expectedDurationSeconds: expectedDurationSeconds,
            cancellation: cancellation,
            onProgress: onProgress
        )

        try await session.execute()
    }
}

/// Coordinates single-pass video & audio pumps while synchronizing `writer.startSession(atSourceTime:)`
/// on the first actual video sample PTS so trimmed and untrimmed exports start cleanly at `0.0s`.
private final class TranscodeExecutionSession: @unchecked Sendable {
    private let reader: AVAssetReader
    private let writer: AVAssetWriter
    private let videoOutput: AVAssetReaderTrackOutput
    private let videoInput: AVAssetWriterInput
    private let audioOutput: AVAssetReaderTrackOutput?
    private let audioInput: AVAssetWriterInput?
    private let expectedDurationSeconds: Double
    private let cancellation: CompressionCancellationHandle
    private let onProgress: @Sendable (Double) -> Void

    private let videoQueue = DispatchQueue(label: "com.fahad.swipeclean.compress.video", qos: .userInitiated)
    private let audioQueue = DispatchQueue(label: "com.fahad.swipeclean.compress.audio", qos: .userInitiated)
    private let sessionStartSemaphore = DispatchSemaphore(value: 0)
    private let stateLock = OSAllocatedUnfairLock(initialState: PumpState())

    private struct PumpState {
        var sessionStartTime: CMTime?
        var signaledAudioStart = false
        var videoFinished = false
        var audioFinished = false
        var failureError: Error?
        var lastReportedProgress: Double = -1
    }

    init(
        reader: AVAssetReader,
        writer: AVAssetWriter,
        videoOutput: AVAssetReaderTrackOutput,
        videoInput: AVAssetWriterInput,
        audioOutput: AVAssetReaderTrackOutput?,
        audioInput: AVAssetWriterInput?,
        expectedDurationSeconds: Double,
        cancellation: CompressionCancellationHandle,
        onProgress: @escaping @Sendable (Double) -> Void
    ) {
        self.reader = reader
        self.writer = writer
        self.videoOutput = videoOutput
        self.videoInput = videoInput
        self.audioOutput = audioOutput
        self.audioInput = audioInput
        self.expectedDurationSeconds = expectedDurationSeconds
        self.cancellation = cancellation
        self.onProgress = onProgress
    }

    func execute() async throws {
        let group = DispatchGroup()

        group.enter()
        videoInput.requestMediaDataWhenReady(on: videoQueue) { [self] in
            while self.videoInput.isReadyForMoreMediaData {
                if self.cancellation.isCancelled {
                    self.finishVideoTrack(group: group, error: CancellationError())
                    return
                }

                let continueLoop: Bool = autoreleasepool {
                    if self.reader.status == .reading, let sampleBuffer = self.videoOutput.copyNextSampleBuffer() {
                        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
                        let sessionStart = self.ensureSessionStarted(at: pts)

                        let elapsed = (pts - sessionStart).seconds
                        if elapsed.isFinite && elapsed >= 0 {
                            let progress = min(max(elapsed / max(self.expectedDurationSeconds, 0.1), 0), 0.99)
                            let shouldEmit = self.stateLock.withLock { state -> Bool in
                                if progress - state.lastReportedProgress >= 0.015 {
                                    state.lastReportedProgress = progress
                                    return true
                                }
                                return false
                            }
                            if shouldEmit {
                                self.onProgress(progress)
                            }
                        }

                        if !self.videoInput.append(sampleBuffer) {
                            let err = self.writer.error ?? VideoCompressionError.transcodingFailed("Video encoder rejected frame.")
                            self.finishVideoTrack(group: group, error: err)
                            return false
                        }
                        return true
                    } else {
                        let err: Error? = (self.reader.status == .failed)
                            ? (self.reader.error ?? VideoCompressionError.transcodingFailed("Video reader failed."))
                            : nil
                        self.finishVideoTrack(group: group, error: err)
                        return false
                    }
                }
                if !continueLoop { return }
            }
        }

        if audioInput != nil && audioOutput != nil {
            group.enter()
            audioInput?.requestMediaDataWhenReady(on: audioQueue) { [self] in
                guard let aInput = self.audioInput, let aOutput = self.audioOutput else {
                    self.finishAudioTrack(group: group, error: nil)
                    return
                }

                // Wait until the first video sample establishes `startSession(atSourceTime:)`.
                if self.stateLock.withLock({ $0.sessionStartTime == nil && !$0.videoFinished }) {
                    _ = self.sessionStartSemaphore.wait(timeout: .now() + 3.0)
                }

                let startTime = self.stateLock.withLock { $0.sessionStartTime }
                guard let startTime else {
                    self.finishAudioTrack(group: group, error: nil)
                    return
                }

                while aInput.isReadyForMoreMediaData {
                    if self.cancellation.isCancelled {
                        self.finishAudioTrack(group: group, error: CancellationError())
                        return
                    }

                    let continueLoop: Bool = autoreleasepool {
                        if self.reader.status == .reading, let sampleBuffer = aOutput.copyNextSampleBuffer() {
                            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
                            // Skip pre-roll audio buffers prior to the first video frame PTS.
                            if pts < startTime {
                                return true
                            }
                            if !aInput.append(sampleBuffer) {
                                let err = self.writer.error ?? VideoCompressionError.transcodingFailed("Audio encoder rejected buffer.")
                                self.finishAudioTrack(group: group, error: err)
                                return false
                            }
                            return true
                        } else {
                            let err: Error? = (self.reader.status == .failed)
                                ? (self.reader.error ?? VideoCompressionError.transcodingFailed("Audio reader failed."))
                                : nil
                            self.finishAudioTrack(group: group, error: err)
                            return false
                        }
                    }
                    if !continueLoop { return }
                }
            }
        }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            group.notify(queue: videoQueue) { [self] in
                let snapshot = stateLock.withLock { ($0.failureError, $0.sessionStartTime != nil) }
                let recordedError = snapshot.0
                let hadFrames = snapshot.1

                if cancellation.isCancelled || recordedError is CancellationError {
                    reader.cancelReading()
                    writer.cancelWriting()
                    continuation.resume(throwing: CancellationError())
                    return
                }

                if let recordedError {
                    reader.cancelReading()
                    writer.cancelWriting()
                    continuation.resume(throwing: recordedError)
                    return
                }

                if !hadFrames {
                    reader.cancelReading()
                    writer.cancelWriting()
                    continuation.resume(throwing: VideoCompressionError.transcodingFailed("No video frames found in selected range."))
                    return
                }

                if reader.status == .failed {
                    writer.cancelWriting()
                    continuation.resume(
                        throwing: reader.error ?? VideoCompressionError.transcodingFailed("Reader failed.")
                    )
                    return
                }

                writer.finishWriting { [self] in
                    if cancellation.isCancelled {
                        continuation.resume(throwing: CancellationError())
                    } else if writer.status == .completed {
                        onProgress(1.0)
                        continuation.resume(returning: ())
                    } else {
                        let msg = writer.error?.localizedDescription ?? "Writer did not finish cleanly."
                        continuation.resume(throwing: VideoCompressionError.transcodingFailed(msg))
                    }
                }
            }
        }
    }

    private func ensureSessionStarted(at firstPTS: CMTime) -> CMTime {
        var didStartNow = false
        let resolved: CMTime = stateLock.withLock { state in
            if let existing = state.sessionStartTime {
                return existing
            }
            state.sessionStartTime = firstPTS
            didStartNow = true
            return firstPTS
        }
        if didStartNow {
            writer.startSession(atSourceTime: resolved)
            signalAudioIfNeeded()
        }
        return resolved
    }

    private func signalAudioIfNeeded() {
        let shouldSignal = stateLock.withLock { state -> Bool in
            if state.signaledAudioStart { return false }
            state.signaledAudioStart = true
            return true
        }
        if shouldSignal {
            sessionStartSemaphore.signal()
        }
    }

    private func finishVideoTrack(group: DispatchGroup, error: Error?) {
        let shouldLeave = stateLock.withLock { state -> Bool in
            if state.videoFinished { return false }
            state.videoFinished = true
            if let error, state.failureError == nil {
                state.failureError = error
            }
            return true
        }
        signalAudioIfNeeded()
        guard shouldLeave else { return }
        videoInput.markAsFinished()
        if error != nil {
            reader.cancelReading()
        }
        group.leave()
    }

    private func finishAudioTrack(group: DispatchGroup, error: Error?) {
        let shouldLeave = stateLock.withLock { state -> Bool in
            if state.audioFinished { return false }
            state.audioFinished = true
            if let error, state.failureError == nil {
                state.failureError = error
            }
            return true
        }
        guard shouldLeave else { return }
        audioInput?.markAsFinished()
        if error != nil {
            reader.cancelReading()
        }
        group.leave()
    }
}
