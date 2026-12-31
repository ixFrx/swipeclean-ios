import AVFoundation
import CoreMedia
import Foundation
import Photos
import UIKit
import os

/// Resolution presets for the single-video 60fps-preserving Trim & Shrink sheet.
enum VideoCompressionPreset: String, CaseIterable, Identifiable, Sendable {
    case qhd1440p
    case fullHD1080p
    case hd720p

    var id: String { rawValue }

    var title: String {
        switch self {
        case .qhd1440p: return "2K (1440p)"
        case .fullHD1080p: return "1080p"
        case .hd720p: return "720p"
        }
    }

    var targetShortEdge: CGFloat {
        switch self {
        case .qhd1440p: return 1440
        case .fullHD1080p: return 1080
        case .hd720p: return 720
        }
    }

    /// Exact camera-video HEVC bitrate ceiling & quality floor (bits/sec) based on ACTUAL output short edge & FPS.
    static func cameraBitrateBounds(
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

    /// Tailored Screen Recording HEVC bitrate ceiling & floor — keeps crisp UI text while crushing file size.
    static func screenRecordingBitrateBounds(fps: Double) -> (ceilingBps: Double, floorBps: Double) {
        let isHighFPS = fps >= 45.0
        return isHighFPS ? (3_800_000, 1_400_000) : (2_200_000, 800_000)
    }

    /// Computes final smart relative HEVC target bitrate honoring camera vs. screen recording rules & Custom Studio tuning.
    static func smartTargetBitrate(
        outputShortEdge: CGFloat,
        outputFPS: Double,
        sourceBitrateBps: Double,
        isSourceHEVC: Bool,
        isScreenRecording: Bool,
        settings: CompressionSettings = .default
    ) -> (targetBps: Int, ceilingBps: Double, floorBps: Double) {
        let baseBounds = isScreenRecording
            ? screenRecordingBitrateBounds(fps: outputFPS)
            : cameraBitrateBounds(forOutputShortEdge: outputShortEdge, fps: outputFPS)

        let profileScale = settings.videoProfile.bitrateScale
        let ceilingBps = baseBounds.ceilingBps * profileScale
        let floorBps = baseBounds.floorBps * min(profileScale, 1.0)

        let relativeMultiplier: Double
        if settings.videoProfile == .custom {
            relativeMultiplier = settings.customVideoRelativeMultiplier
        } else if isScreenRecording {
            relativeMultiplier = isSourceHEVC ? 0.60 : 0.50
        } else {
            relativeMultiplier = isSourceHEVC ? 0.65 : 0.55
        }

        let relativeTarget = sourceBitrateBps > 0 ? (sourceBitrateBps * relativeMultiplier) : ceilingBps
        let finalTargetBps = max(floorBps, min(ceilingBps, relativeTarget))
        return (Int(finalTargetBps.rounded()), ceilingBps, floorBps)
    }

    func bitrateLabel(for specs: VideoSourceSpecs, settings: CompressionSettings = .default) -> String {
        let outputShortEdge = min(specs.shortEdge, targetShortEdge)
        let targetFPS = (specs.isScreenRecording && settings.capScreenRecordingsAt30FPS) || settings.capVideoAt30FPS
            ? min(specs.nominalFPS, 30.0)
            : specs.nominalFPS
        let plan = Self.smartTargetBitrate(
            outputShortEdge: outputShortEdge,
            outputFPS: targetFPS,
            sourceBitrateBps: specs.estimatedBitrate,
            isSourceHEVC: specs.isSourceHEVC,
            isScreenRecording: specs.isScreenRecording,
            settings: settings
        )
        let mbps = Double(plan.targetBps) / 1_000_000.0
        return String(format: "~%.1f Mbps HEVC", mbps)
    }

    func isEnabled(for specs: VideoSourceSpecs, isTrimmed: Bool = false, settings: CompressionSettings = .default) -> Bool {
        let shortEdge = specs.shortEdge
        let bounds = specs.isScreenRecording
            ? Self.screenRecordingBitrateBounds(fps: specs.nominalFPS)
            : Self.cameraBitrateBounds(forOutputShortEdge: shortEdge, fps: specs.nominalFPS)
        switch self {
        case .qhd1440p:
            if shortEdge > 1440 { return true }
            if shortEdge >= 1400 {
                if isTrimmed { return true }
                return !specs.isSourceHEVC || specs.estimatedBitrate > bounds.floorBps * 1.12
            }
            return false
        case .fullHD1080p:
            if shortEdge > 1080 { return true }
            if shortEdge >= 1000 {
                if isTrimmed || specs.isScreenRecording { return true }
                return !specs.isSourceHEVC || specs.estimatedBitrate > bounds.floorBps * 1.12
            }
            return false
        case .hd720p:
            return true
        }
    }
}

/// Source video specifications displayed in Trim & Shrink and X-Ray Inspector.
struct VideoSourceSpecs: Sendable {
    let displayWidth: Int
    let displayHeight: Int
    let naturalSize: CGSize
    let nominalFPS: Double
    let duration: TimeInterval
    let fileSizeBytes: Int64
    let estimatedBitrate: Double
    let isSourceHEVC: Bool
    let isScreenRecording: Bool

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

enum VideoCompressionProgress: Sendable {
    case downloadingFromCloud(Double)
    case transcoding(Double)
    case savingToLibrary
}

enum VideoCompressionResult: Sendable {
    case saved(
        originalBytes: Int64,
        compressedBytes: Int64,
        preservedFPS: Double,
        originalDuration: TimeInterval,
        outputDuration: TimeInterval,
        createdAssetID: String?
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
    case iCloudDownloadTimedOut
    case failedToStartPipeline(String)
    case transcodingFailed(String)

    var errorDescription: String? {
        switch self {
        case .missingVideoTrack:
            return "Could not read a valid video track from this asset."
        case .unavailableAVAsset:
            return "Unable to load this video from Photos or iCloud."
        case .iCloudDownloadTimedOut:
            return "iCloud video download timed out — skipped so the batch keeps moving."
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
/// and `AVAssetReader`/`AVAssetWriter` serial queues (100% Swift 6 Sendable via `NSLock`).
///
/// Guarantees zero cross-thread `AVAssetWriter` races (never calls `cancelWriting()` from
/// an arbitrary thread while a reader/writer queue is mid-`append`) and explicit resource release
/// after every single file via `releaseResources()`.
final class CompressionCancellationHandle: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelledFlag = false
    private var photoRequestID: PHImageRequestID = PHInvalidImageRequestID
    private var onCancelAction: (@Sendable () -> Void)?

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelledFlag
    }

    func setPhotoRequestID(_ id: PHImageRequestID) {
        lock.lock()
        let previous = photoRequestID
        photoRequestID = id
        let shouldCancel = cancelledFlag
        lock.unlock()
        if previous != PHInvalidImageRequestID && previous != id {
            PHImageManager.default().cancelImageRequest(previous)
        }
        if shouldCancel && id != PHInvalidImageRequestID {
            PHImageManager.default().cancelImageRequest(id)
        }
    }

    func clearPhotoRequestID() {
        lock.lock()
        photoRequestID = PHInvalidImageRequestID
        lock.unlock()
    }

    func setPipelineCancelAction(_ action: (@Sendable () -> Void)?) {
        lock.lock()
        onCancelAction = action
        let shouldCancel = cancelledFlag
        lock.unlock()
        if shouldCancel {
            action?()
        }
    }

    /// Explicitly drops any held PhotoKit request ID and transcode cancel closure immediately
    /// after an item finishes, skips, or fails so zero objects linger across 11,000-item runs.
    func releaseResources() {
        lock.lock()
        let reqID = photoRequestID
        photoRequestID = PHInvalidImageRequestID
        onCancelAction = nil
        lock.unlock()

        if reqID != PHInvalidImageRequestID {
            PHImageManager.default().cancelImageRequest(reqID)
        }
    }

    func cancel() {
        lock.lock()
        cancelledFlag = true
        let reqID = photoRequestID
        photoRequestID = PHInvalidImageRequestID
        let action = onCancelAction
        onCancelAction = nil
        lock.unlock()

        if reqID != PHInvalidImageRequestID {
            PHImageManager.default().cancelImageRequest(reqID)
        }
        action?()
    }
}

/// Hardware-accelerated HEVC video transcoder built directly on `AVAssetReader` + `AVAssetWriter`
/// with dedicated Screen Recording optimization, strict native FPS preservation (60fps stays 60fps),
/// optional 30fps cap, single-pass Trim+Shrink, Custom Compression Studio support, and auto-album organization.
enum VideoCompressorService {
    static func inspectSpecs(
        for phAsset: PHAsset,
        knownByteSize: Int64?,
        isKnownScreenRecording: Bool? = nil,
        cancellation: CompressionCancellationHandle
    ) async throws -> VideoSourceSpecs {
        let box = SendablePHAssetBox(asset: phAsset)
        let inspectedMeta: (bytes: Int64, isScreenRec: Bool) = await Task.detached(priority: .userInitiated) {
            let bytes = (knownByteSize ?? 0) > 0 ? (knownByteSize ?? 0) : LibraryIndexEngine.computeAssetByteSize(box.asset)
            let isRec = isKnownScreenRecording ?? LibraryIndexEngine.isScreenRecordingAsset(box.asset)
            return (bytes, isRec)
        }.value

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
                ? max(0, (Double(inspectedMeta.bytes) * 8.0 / phAsset.duration) - 128_000.0)
                : 0

            return VideoSourceSpecs(
                displayWidth: displayW,
                displayHeight: displayH,
                naturalSize: naturalSize,
                nominalFPS: nominalFPS > 0 ? nominalFPS : 30.0,
                duration: phAsset.duration,
                fileSizeBytes: inspectedMeta.bytes,
                estimatedBitrate: dataRate > 0 ? dataRate : fallbackBitrate,
                isSourceHEVC: isHEVC,
                isScreenRecording: inspectedMeta.isScreenRec
            )
        }

        let fallbackBitrate = (phAsset.duration > 0 && inspectedMeta.bytes > 0)
            ? max(0, (Double(inspectedMeta.bytes) * 8.0 / phAsset.duration) - 128_000.0)
            : 20_000_000.0
        return VideoSourceSpecs(
            displayWidth: phAsset.pixelWidth,
            displayHeight: phAsset.pixelHeight,
            naturalSize: CGSize(width: phAsset.pixelWidth, height: phAsset.pixelHeight),
            nominalFPS: 30.0,
            duration: phAsset.duration,
            fileSizeBytes: inspectedMeta.bytes,
            estimatedBitrate: fallbackBitrate,
            isSourceHEVC: false,
            isScreenRecording: inspectedMeta.isScreenRec
        )
    }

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

    /// Single-video Trim + Resize + HEVC transcode in one pass.
    static func compressAndSave(
        phAsset: PHAsset,
        preset: VideoCompressionPreset,
        settings: CompressionSettings = .default,
        isKnownScreenRecording: Bool? = nil,
        trimRange: CMTimeRange? = nil,
        targetAlbumID: String? = nil,
        knownOriginalBytes: Int64,
        cancellation: CompressionCancellationHandle,
        onProgress: @escaping @Sendable (VideoCompressionProgress) -> Void
    ) async throws -> VideoCompressionResult {
        try await executeCompression(
            phAsset: phAsset,
            capShortEdge: preset.targetShortEdge,
            settings: settings,
            isKnownScreenRecording: isKnownScreenRecording,
            trimRange: trimRange,
            targetAlbumID: targetAlbumID,
            knownOriginalBytes: knownOriginalBytes,
            minimumSavingsFraction: trimRange == nil ? 0.05 : 0.0,
            allowSaveEvenIfNotSmaller: trimRange != nil,
            cancellation: cancellation,
            onProgress: onProgress
        )
    }

    /// Wave / Batch Smart-Cap HEVC transcode honoring `CompressionSettings`, Screen Recording optimization,
    /// strict no-upscale sizing, configurable QoS (`.utility` in Steady Pace), and 5% minimum savings guard.
    static func compressWithSettings(
        phAsset: PHAsset,
        settings: CompressionSettings,
        isKnownScreenRecording: Bool? = nil,
        targetAlbumID: String? = nil,
        knownOriginalBytes: Int64,
        transcodeQoS: DispatchQoS = .utility,
        cancellation: CompressionCancellationHandle,
        onProgress: @escaping @Sendable (VideoCompressionProgress) -> Void
    ) async throws -> VideoCompressionResult {
        try await executeCompression(
            phAsset: phAsset,
            capShortEdge: settings.effectiveVideoCapShortEdge,
            settings: settings,
            isKnownScreenRecording: isKnownScreenRecording,
            trimRange: nil,
            targetAlbumID: targetAlbumID,
            knownOriginalBytes: knownOriginalBytes,
            minimumSavingsFraction: 0.05,
            allowSaveEvenIfNotSmaller: false,
            transcodeQoS: transcodeQoS,
            cancellation: cancellation,
            onProgress: onProgress
        )
    }

    // MARK: - Unified Hardware Transcode Core

    private static func executeCompression(
        phAsset: PHAsset,
        capShortEdge: CGFloat,
        settings: CompressionSettings,
        isKnownScreenRecording: Bool?,
        trimRange: CMTimeRange?,
        targetAlbumID: String?,
        knownOriginalBytes: Int64,
        minimumSavingsFraction: Double,
        allowSaveEvenIfNotSmaller: Bool,
        transcodeQoS: DispatchQoS = .userInitiated,
        cancellation: CompressionCancellationHandle,
        onProgress: @escaping @Sendable (VideoCompressionProgress) -> Void
    ) async throws -> VideoCompressionResult {
        defer {
            cancellation.releaseResources()
        }
        if cancellation.isCancelled { throw CancellationError() }

        let isScreenRec: Bool = {
            if let isKnownScreenRecording { return isKnownScreenRecording }
            return LibraryIndexEngine.isScreenRecordingAsset(phAsset)
        }()

        let avAssetBox = try await requestAVAsset(
            for: phAsset,
            allowNetwork: true,
            inactivityTimeoutSeconds: 90,
            maxWallTimeoutSeconds: 300,
            cancellation: cancellation,
            onCloudProgress: { progress in
                onProgress(.downloadingFromCloud(progress))
            }
        )
        cancellation.clearPhotoRequestID()
        if cancellation.isCancelled { throw CancellationError() }

        let avAsset = avAssetBox.avAsset
        let videoTracks = try await avAsset.loadTracks(withMediaType: .video)
        guard let videoTrack = videoTracks.first else {
            throw VideoCompressionError.missingVideoTrack
        }

        let naturalSize = try await videoTrack.load(.naturalSize)
        let preferredTransform = try await videoTrack.load(.preferredTransform)
        let nominalFPS = Double(try await videoTrack.load(.nominalFrameRate))
        let sourceFPS = nominalFPS > 0 ? nominalFPS : 30.0
        let durationTime = try await avAsset.load(.duration)
        let originalDuration = max(durationTime.seconds.isFinite ? durationTime.seconds : phAsset.duration, 0.1)

        // Optional 30fps cap for Screen Recordings (when toggled) or Custom Studio cap
        let shouldCap30FPS = (isScreenRec && settings.capScreenRecordingsAt30FPS) || settings.capVideoAt30FPS
        let targetMaxFPS: Double? = (shouldCap30FPS && sourceFPS > 34.0) ? 30.0 : nil
        let effectiveOutputFPS = targetMaxFPS ?? sourceFPS

        // Clamp optional trim range cleanly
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
                originalBytes = LibraryIndexEngine.computeAssetByteSize(phAsset)
            }
        }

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

        // Screen Recordings keep crisp text at up to 1080p short-edge unless user explicitly capped lower
        let effectiveCapShortEdge: CGFloat = isScreenRec ? min(capShortEdge, 1080) : capShortEdge

        // Strict NO-UPSCALE math: targetShortEdge = min(sourceShortEdge, effectiveCapShortEdge), even pixels (& ~1)
        let sourceShortEdge = min(max(2, abs(naturalSize.width)), max(2, abs(naturalSize.height)))
        let outputDimensions = computeNoUpscaleDimensions(
            naturalSize: naturalSize,
            capShortEdge: effectiveCapShortEdge
        )
        let actualOutputShortEdge = CGFloat(min(outputDimensions.width, outputDimensions.height))
        let isSameResolution = abs(actualOutputShortEdge - sourceShortEdge) <= 1.0

        let bitratePlan = VideoCompressionPreset.smartTargetBitrate(
            outputShortEdge: actualOutputShortEdge,
            outputFPS: effectiveOutputFPS,
            sourceBitrateBps: sourceBitrateBps,
            isSourceHEVC: isSourceHEVC,
            isScreenRecording: isScreenRec,
            settings: settings
        )

        // Fast pre-encode skip when not trimming, not downscaling, not lowering FPS, and already lean HEVC
        if validatedTrimRange == nil
            && isSameResolution
            && targetMaxFPS == nil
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
            effectiveOutputFPS: effectiveOutputFPS,
            targetMaxFPS: targetMaxFPS,
            targetBitrate: bitratePlan.targetBps,
            audioBitrateBps: settings.effectiveAudioBitrateBps,
            trimRange: validatedTrimRange,
            expectedDurationSeconds: expectedOutputDuration,
            transcodeQoS: transcodeQoS,
            cancellation: cancellation,
            onProgress: { progress in
                onProgress(.transcoding(progress))
            }
        )

        if cancellation.isCancelled { throw CancellationError() }

        let outputValues = try tempOutputURL.resourceValues(forKeys: [.fileSizeKey])
        let compressedBytes = Int64(outputValues.fileSize ?? 0)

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

        var modifiableAlbumIDs = PhotoAlbumPreserver.modifiableAlbumIdentifiers(
            containing: phAsset,
            includeExistingUserAlbums: settings.preserveExistingUserAlbums,
            extraAlbumID: targetAlbumID
        )

        if isScreenRec && settings.autoAlbumShrunkRecordings {
            if let autoAlbumID = await PhotoAlbumPreserver.findOrCreateUserAlbum(named: "Shrunk Recordings"),
               !modifiableAlbumIDs.contains(autoAlbumID)
            {
                modifiableAlbumIDs.append(autoAlbumID)
            }
        }

        let createdAssetID = try await PhotoAlbumPreserver.saveMediaToLibrary(
            fileURL: tempOutputURL,
            resourceType: .video,
            originalCreationDate: phAsset.creationDate,
            originalLocation: phAsset.location,
            originalIsFavorite: phAsset.isFavorite,
            modifiableAlbumIDs: modifiableAlbumIDs
        )

        return .saved(
            originalBytes: max(originalBytes, compressedBytes),
            compressedBytes: compressedBytes,
            preservedFPS: effectiveOutputFPS,
            originalDuration: originalDuration,
            outputDuration: expectedOutputDuration,
            createdAssetID: createdAssetID
        )
    }

    // MARK: - Private Pipeline Helpers

    private static func isHEVCVideoTrack(_ videoTrack: AVAssetTrack) async -> Bool {
        guard let descriptions = try? await videoTrack.load(.formatDescriptions),
              let firstDesc = descriptions.first
        else { return false }
        return CMFormatDescriptionGetMediaSubType(firstDesc) == kCMVideoCodecType_HEVC
    }

    private static func requestAVAsset(
        for phAsset: PHAsset,
        allowNetwork: Bool,
        inactivityTimeoutSeconds: TimeInterval = 75,
        maxWallTimeoutSeconds: TimeInterval = 240,
        cancellation: CompressionCancellationHandle,
        onCloudProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> SendableAVAssetBox {
        try await withCheckedThrowingContinuation { continuation in
            struct FetchState {
                var resumed = false
                var requestID: PHImageRequestID = PHInvalidImageRequestID
                var lastActivityDate = Date()
            }

            let stateLock = OSAllocatedUnfairLock(initialState: FetchState())
            let startDate = Date()
            let watchdogTask: Task<Void, Never>?

            let finishOnce: @Sendable (Result<SendableAVAssetBox, Error>, Bool) -> Void = { result, cancelRequest in
                let reqToCancel: PHImageRequestID? = stateLock.withLock { st in
                    if st.resumed { return nil }
                    st.resumed = true
                    return cancelRequest ? st.requestID : PHInvalidImageRequestID
                }
                guard let reqToCancel else { return }
                if reqToCancel != PHInvalidImageRequestID {
                    PHImageManager.default().cancelImageRequest(reqToCancel)
                }
                cancellation.clearPhotoRequestID()
                switch result {
                case .success(let box):
                    continuation.resume(returning: box)
                case .failure(let err):
                    continuation.resume(throwing: err)
                }
            }

            let options = PHVideoRequestOptions()
            options.isNetworkAccessAllowed = allowNetwork
            options.deliveryMode = .highQualityFormat
            options.version = .current
            options.progressHandler = { progress, error, _, _ in
                guard error == nil else { return }
                stateLock.withLock { $0.lastActivityDate = Date() }
                onCloudProgress(progress)
            }

            if allowNetwork {
                watchdogTask = Task.detached(priority: .utility) {
                    while !Task.isCancelled {
                        try? await Task.sleep(nanoseconds: 5_000_000_000)
                        if Task.isCancelled { return }
                        if cancellation.isCancelled {
                            finishOnce(.failure(CancellationError()), cancelRequest: true)
                            return
                        }
                        let snapshot = stateLock.withLock { ($0.resumed, $0.lastActivityDate) }
                        if snapshot.0 { return }
                        let now = Date()
                        let idleElapsed = now.timeIntervalSince(snapshot.1)
                        let wallElapsed = now.timeIntervalSince(startDate)
                        if idleElapsed >= inactivityTimeoutSeconds || wallElapsed >= maxWallTimeoutSeconds {
                            finishOnce(.failure(VideoCompressionError.iCloudDownloadTimedOut), cancelRequest: true)
                            return
                        }
                    }
                }
            } else {
                watchdogTask = nil
            }

            let requestID = PHImageManager.default().requestAVAsset(
                forVideo: phAsset,
                options: options
            ) { avAsset, _, info in
                watchdogTask?.cancel()
                let isCancelled = (info?[PHImageCancelledKey] as? Bool) ?? false
                if isCancelled || cancellation.isCancelled {
                    finishOnce(.failure(CancellationError()), cancelRequest: false)
                    return
                }
                if let error = info?[PHImageErrorKey] as? Error {
                    finishOnce(.failure(error), cancelRequest: false)
                    return
                }
                guard let avAsset else {
                    finishOnce(.failure(VideoCompressionError.unavailableAVAsset), cancelRequest: false)
                    return
                }
                finishOnce(.success(SendableAVAssetBox(avAsset: avAsset)), cancelRequest: false)
            }

            stateLock.withLock { $0.requestID = requestID }
            cancellation.setPhotoRequestID(requestID)
        }
    }

    static func computeNoUpscaleDimensions(
        naturalSize: CGSize,
        capShortEdge: CGFloat
    ) -> (width: Int, height: Int) {
        let rawWidth = max(2, abs(naturalSize.width))
        let rawHeight = max(2, abs(naturalSize.height))
        let sourceShortEdge = min(rawWidth, rawHeight)
        let targetShortEdge = min(sourceShortEdge, capShortEdge)
        let scale = sourceShortEdge > 0 ? (targetShortEdge / sourceShortEdge) : 1.0
        return (makeEven(rawWidth * scale), makeEven(rawHeight * scale))
    }

    private static func makeEven(_ value: CGFloat) -> Int {
        let rounded = max(2, Int(value.rounded()))
        return max(2, rounded & ~1)
    }

    private static func normalizedTransform(_ transform: CGAffineTransform) -> CGAffineTransform {
        CGAffineTransform(a: transform.a, b: transform.b, c: transform.c, d: transform.d, tx: 0, ty: 0)
    }

    private static func runReaderWriterTranscode(
        avAsset: AVAsset,
        videoTrack: AVAssetTrack,
        audioTrack: AVAssetTrack?,
        outputURL: URL,
        outputDimensions: (width: Int, height: Int),
        preferredTransform: CGAffineTransform,
        effectiveOutputFPS: Double,
        targetMaxFPS: Double?,
        targetBitrate: Int,
        audioBitrateBps: Int,
        trimRange: CMTimeRange?,
        expectedDurationSeconds: Double,
        transcodeQoS: DispatchQoS,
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
                if asbd.mSampleRate > 0 { audioSampleRate = asbd.mSampleRate }
                if asbd.mChannelsPerFrame > 0 { audioChannels = min(max(Int(asbd.mChannelsPerFrame), 1), 2) }
            }
        }

        let reader = try AVAssetReader(asset: avAsset)
        if let trimRange { reader.timeRange = trimRange }

        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mov)
        writer.shouldOptimizeForNetworkUse = true

        let videoReaderSettings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        ]
        let videoReaderOutput = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: videoReaderSettings)
        videoReaderOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(videoReaderOutput) else {
            throw VideoCompressionError.failedToStartPipeline("Cannot attach video reader output.")
        }
        reader.add(videoReaderOutput)

        let safeHintFPS = min(max(1, Int(effectiveOutputFPS.rounded())), 60)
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
                AVEncoderBitRateKey: audioBitrateBps,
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

        guard reader.startReading() else {
            throw VideoCompressionError.failedToStartPipeline(reader.error?.localizedDescription ?? "Reader failed to start.")
        }
        guard writer.startWriting() else {
            reader.cancelReading()
            throw VideoCompressionError.failedToStartPipeline(writer.error?.localizedDescription ?? "Writer failed to start.")
        }

        let session = TranscodeExecutionSession(
            reader: reader,
            writer: writer,
            videoOutput: videoReaderOutput,
            videoInput: videoWriterInput,
            audioOutput: audioReaderOutput,
            audioInput: audioWriterInput,
            targetMaxFPS: targetMaxFPS,
            expectedDurationSeconds: expectedDurationSeconds,
            qos: transcodeQoS,
            cancellation: cancellation,
            onProgress: onProgress
        )

        defer {
            cancellation.setPipelineCancelAction(nil)
            session.forceTeardownIfIncomplete()
        }

        try await session.execute()
    }
}

/// Swift-6-safe `@unchecked Sendable` transcode session synchronizing `AVAssetReader` and `AVAssetWriter`
/// with:
/// - **Per-buffer `autoreleasepool`** on EVERY `copyNextSampleBuffer()` + `append(...)` (zero CVPixelBuffer bloat!)
/// - **Session priming** (reads & starts session on first video frame BEFORE attaching audio queue — zero semaphore deadlocks and zero pre-session `markAsFinished()` crashes!)
/// - **Thread-safe cancellation** (never races `cancelWriting()` against `append()` across threads!)
/// - **Explicit teardown** releasing `AVAssetReader` & `AVAssetWriter` immediately upon finish, skip, or error.
private final class TranscodeExecutionSession: @unchecked Sendable {
    private let reader: AVAssetReader
    private let writer: AVAssetWriter
    private let videoOutput: AVAssetReaderTrackOutput
    private let videoInput: AVAssetWriterInput
    private let audioOutput: AVAssetReaderTrackOutput?
    private let audioInput: AVAssetWriterInput?
    private let targetMaxFPS: Double?
    private let expectedDurationSeconds: Double
    private let cancellation: CompressionCancellationHandle
    private let onProgress: @Sendable (Double) -> Void

    private let videoQueue: DispatchQueue
    private let audioQueue: DispatchQueue
    private let stateLock = NSLock()

    private var sessionStartTime: CMTime = .zero
    private var lastAppendedVideoPTS: CMTime?
    private var videoFinished = false
    private var audioFinished = false
    private var writerFinalized = false
    private var failureError: Error?
    private var lastReportedProgress: Double = -1

    init(
        reader: AVAssetReader,
        writer: AVAssetWriter,
        videoOutput: AVAssetReaderTrackOutput,
        videoInput: AVAssetWriterInput,
        audioOutput: AVAssetReaderTrackOutput?,
        audioInput: AVAssetWriterInput?,
        targetMaxFPS: Double?,
        expectedDurationSeconds: Double,
        qos: DispatchQoS,
        cancellation: CompressionCancellationHandle,
        onProgress: @escaping @Sendable (Double) -> Void
    ) {
        self.reader = reader
        self.writer = writer
        self.videoOutput = videoOutput
        self.videoInput = videoInput
        self.audioOutput = audioOutput
        self.audioInput = audioInput
        self.targetMaxFPS = targetMaxFPS
        self.expectedDurationSeconds = expectedDurationSeconds
        self.videoQueue = DispatchQueue(label: "com.fahad.swipeclean.compress.video", qos: qos)
        self.audioQueue = DispatchQueue(label: "com.fahad.swipeclean.compress.audio", qos: qos)
        self.cancellation = cancellation
        self.onProgress = onProgress
    }

    func execute() async throws {
        // Step 1: Prime the first video sample buffer off-main inside autoreleasepool BEFORE
        // registering dual-queue callbacks. This guarantees `writer.startSession(atSourceTime:)`
        // has ALWAYS run before `audioInput` reads or calls `markAsFinished()`.
        let primedFirstPTS: CMTime? = try await withCheckedThrowingContinuation { cont in
            videoQueue.async { [self] in
                autoreleasepool {
                    if self.cancellation.isCancelled {
                        self.cancelReaderWriterSafely()
                        cont.resume(throwing: CancellationError())
                        return
                    }
                    guard self.reader.status == .reading,
                          let firstBuffer = self.videoOutput.copyNextSampleBuffer()
                    else {
                        let err: Error = (self.reader.status == .failed)
                            ? (self.reader.error ?? VideoCompressionError.transcodingFailed("Video reader failed on first frame."))
                            : VideoCompressionError.transcodingFailed("No video frames found in selected range.")
                        self.cancelReaderWriterSafely()
                        cont.resume(throwing: err)
                        return
                    }

                    let firstPTS = CMSampleBufferGetPresentationTimeStamp(firstBuffer)
                    self.sessionStartTime = firstPTS
                    self.writer.startSession(atSourceTime: firstPTS)

                    // Wait briefly if hardware encoder isn't ready for the very first frame yet
                    var spinCount = 0
                    while !self.videoInput.isReadyForMoreMediaData && spinCount < 50 && !self.cancellation.isCancelled {
                        Thread.sleep(forTimeInterval: 0.005)
                        spinCount += 1
                    }
                    if self.cancellation.isCancelled {
                        self.cancelReaderWriterSafely()
                        cont.resume(throwing: CancellationError())
                        return
                    }

                    guard self.videoInput.isReadyForMoreMediaData, self.videoInput.append(firstBuffer) else {
                        let err = self.writer.error ?? VideoCompressionError.transcodingFailed("Video encoder rejected initial frame.")
                        self.cancelReaderWriterSafely()
                        cont.resume(throwing: err)
                        return
                    }

                    self.stateLock.lock()
                    self.lastAppendedVideoPTS = firstPTS
                    self.stateLock.unlock()
                    cont.resume(returning: firstPTS)
                }
            }
        }

        guard let sessionStart = primedFirstPTS else {
            throw VideoCompressionError.transcodingFailed("Unable to prime video stream.")
        }

        let group = DispatchGroup()
        let minFrameInterval: Double? = targetMaxFPS.map { (1.0 / $0) * 0.86 }
        let hasAudio = (audioInput != nil && audioOutput != nil)

        // Enter group for all active tracks BEFORE registering callbacks or cancel hook
        // so `group.leave()` can NEVER outrun `group.enter()`.
        group.enter()
        if hasAudio {
            group.enter()
        }

        // Safe cancellation hook: never calls `writer.cancelWriting()` from the caller's thread while
        // `videoQueue`/`audioQueue` are inside `append()`. Marks tracks finished safely on their own queues.
        cancellation.setPipelineCancelAction { [weak self] in
            guard let self else { return }
            self.videoQueue.async { [weak self] in
                self?.finishVideoTrack(group: group, error: CancellationError())
            }
            if hasAudio {
                self.audioQueue.async { [weak self] in
                    self?.finishAudioTrack(group: group, error: CancellationError())
                }
            }
        }

        videoInput.requestMediaDataWhenReady(on: videoQueue) { [weak self] in
            guard let self else { return }
            while self.videoInput.isReadyForMoreMediaData {
                if self.isVideoMarkedFinished() { return }
                if self.cancellation.isCancelled {
                    self.finishVideoTrack(group: group, error: CancellationError())
                    return
                }

                let continueLoop: Bool = autoreleasepool {
                    if self.reader.status == .reading, let sampleBuffer = self.videoOutput.copyNextSampleBuffer() {
                        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)

                        // Optional 30fps cap frame decimation (preserves exact PTS & A/V sync)
                        if let minInterval = minFrameInterval {
                            self.stateLock.lock()
                            let prevPTS = self.lastAppendedVideoPTS
                            self.stateLock.unlock()
                            if let prevPTS {
                                let delta = (pts - prevPTS).seconds
                                if delta.isFinite && delta >= 0 && delta < minInterval {
                                    return true
                                }
                            }
                        }

                        let elapsed = (pts - sessionStart).seconds
                        if elapsed.isFinite && elapsed >= 0 {
                            let progress = min(max(elapsed / max(self.expectedDurationSeconds, 0.1), 0), 0.99)
                            var shouldEmit = false
                            self.stateLock.lock()
                            if progress - self.lastReportedProgress >= 0.02 {
                                self.lastReportedProgress = progress
                                shouldEmit = true
                            }
                            self.stateLock.unlock()
                            if shouldEmit {
                                self.onProgress(progress)
                            }
                        }

                        if self.writer.status != .writing || !self.videoInput.append(sampleBuffer) {
                            let err = self.writer.error ?? VideoCompressionError.transcodingFailed("Video encoder rejected frame.")
                            self.finishVideoTrack(group: group, error: err)
                            return false
                        }

                        self.stateLock.lock()
                        self.lastAppendedVideoPTS = pts
                        self.stateLock.unlock()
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

        if let aInput = audioInput, let aOutput = audioOutput {
            aInput.requestMediaDataWhenReady(on: audioQueue) { [weak self] in
                guard let self else { return }
                while aInput.isReadyForMoreMediaData {
                    if self.isAudioMarkedFinished() { return }
                    if self.cancellation.isCancelled {
                        self.finishAudioTrack(group: group, error: CancellationError())
                        return
                    }

                    let continueLoop: Bool = autoreleasepool {
                        if self.reader.status == .reading, let sampleBuffer = aOutput.copyNextSampleBuffer() {
                            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
                            if pts < sessionStart { return true }
                            if self.writer.status != .writing || !aInput.append(sampleBuffer) {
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
                autoreleasepool {
                    self.stateLock.lock()
                    let recordedError = self.failureError
                    self.writerFinalized = true
                    self.stateLock.unlock()

                    if self.cancellation.isCancelled || recordedError is CancellationError {
                        self.cancelReaderWriterSafely()
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    if let recordedError {
                        self.cancelReaderWriterSafely()
                        continuation.resume(throwing: recordedError)
                        return
                    }
                    if self.reader.status == .failed {
                        self.cancelReaderWriterSafely()
                        continuation.resume(throwing: self.reader.error ?? VideoCompressionError.transcodingFailed("Reader failed."))
                        return
                    }
                    if self.writer.status != .writing {
                        self.cancelReaderWriterSafely()
                        let msg = self.writer.error?.localizedDescription ?? "Writer entered unexpected state."
                        continuation.resume(throwing: VideoCompressionError.transcodingFailed(msg))
                        return
                    }

                    self.writer.finishWriting { [self] in
                        autoreleasepool {
                            if self.reader.status == .reading {
                                self.reader.cancelReading()
                            }
                            if self.cancellation.isCancelled {
                                continuation.resume(throwing: CancellationError())
                            } else if self.writer.status == .completed {
                                self.onProgress(1.0)
                                continuation.resume(returning: ())
                            } else {
                                let msg = self.writer.error?.localizedDescription ?? "Writer did not finish cleanly."
                                continuation.resume(throwing: VideoCompressionError.transcodingFailed(msg))
                            }
                        }
                    }
                }
            }
        }
    }

    func forceTeardownIfIncomplete() {
        stateLock.lock()
        let alreadyFinalized = writerFinalized
        writerFinalized = true
        stateLock.unlock()
        guard !alreadyFinalized else { return }
        cancelReaderWriterSafely()
    }

    private func cancelReaderWriterSafely() {
        if reader.status == .reading {
            reader.cancelReading()
        }
        if writer.status == .writing {
            writer.cancelWriting()
        }
    }

    private func isVideoMarkedFinished() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return videoFinished
    }

    private func isAudioMarkedFinished() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return audioFinished
    }

    private func finishVideoTrack(group: DispatchGroup, error: Error?) {
        stateLock.lock()
        let shouldLeave = !videoFinished
        videoFinished = true
        if let error, failureError == nil { failureError = error }
        let siblingStillOpen = (audioInput != nil && !audioFinished)
        stateLock.unlock()

        guard shouldLeave else { return }
        if writer.status == .writing {
            videoInput.markAsFinished()
        }
        group.leave()

        if let error, siblingStillOpen {
            audioQueue.async { [weak self] in
                self?.finishAudioTrack(group: group, error: error)
            }
        }
    }

    private func finishAudioTrack(group: DispatchGroup, error: Error?) {
        stateLock.lock()
        let shouldLeave = !audioFinished
        audioFinished = true
        if let error, failureError == nil { failureError = error }
        let siblingStillOpen = !videoFinished
        stateLock.unlock()

        guard shouldLeave else { return }
        if writer.status == .writing {
            audioInput?.markAsFinished()
        }
        group.leave()

        if let error, siblingStillOpen {
            videoQueue.async { [weak self] in
                self?.finishVideoTrack(group: group, error: error)
            }
        }
    }
}
