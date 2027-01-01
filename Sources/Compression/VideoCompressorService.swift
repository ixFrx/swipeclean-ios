import AVFoundation
import CoreMedia
import Foundation
import Photos
import UIKit
import VideoToolbox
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
    /// Calibrated for iPhone OLED sharpness so Balanced OLED reliably delivers 30–50% savings without looking mushy.
    static func cameraBitrateBounds(
        forOutputShortEdge targetShortEdge: CGFloat,
        fps: Double
    ) -> (ceilingBps: Double, floorBps: Double) {
        let isHighFPS = fps >= 45.0
        if targetShortEdge >= 2000 {
            return isHighFPS ? (14_000_000, 6_500_000) : (9_500_000, 4_500_000)
        } else if targetShortEdge >= 1400 {
            return isHighFPS ? (9_000_000, 4_200_000) : (5_800_000, 2_800_000)
        } else if targetShortEdge >= 1000 {
            return isHighFPS ? (5_800_000, 2_800_000) : (3_600_000, 1_800_000)
        } else if targetShortEdge >= 700 {
            return isHighFPS ? (2_800_000, 1_400_000) : (1_800_000, 900_000)
        } else {
            let pixelRatio = max(0.35, Double(targetShortEdge * targetShortEdge) / Double(720 * 720))
            let base720Ceiling: Double = isHighFPS ? 2_800_000 : 1_800_000
            let base720Floor: Double = isHighFPS ? 1_400_000 : 900_000
            let minFloor: Double = isHighFPS ? 950_000 : 600_000
            let scaledFloor = max(minFloor, base720Floor * pixelRatio)
            let scaledCeiling = max(scaledFloor, base720Ceiling * pixelRatio)
            return (scaledCeiling, scaledFloor)
        }
    }

    /// Tailored Screen Recording HEVC bitrate ceiling & floor — keeps crisp UI text while crushing file size.
    static func screenRecordingBitrateBounds(fps: Double) -> (ceilingBps: Double, floorBps: Double) {
        let isHighFPS = fps >= 45.0
        return isHighFPS ? (3_200_000, 1_200_000) : (2_000_000, 700_000)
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
        let baseFloorBps = baseBounds.floorBps * min(profileScale, 1.0)
        // H.264/AVC -> HEVC preserves equal detail at ~15% lower bitrate floor than HEVC -> HEVC
        let floorBps = isSourceHEVC ? baseFloorBps : (baseFloorBps * 0.85)

        let relativeMultiplier: Double
        if settings.videoProfile == .custom {
            relativeMultiplier = settings.customVideoRelativeMultiplier
        } else if settings.videoProfile == .ultraSharp {
            if isScreenRecording {
                relativeMultiplier = isSourceHEVC ? 0.64 : 0.56
            } else {
                relativeMultiplier = isSourceHEVC ? 0.72 : 0.62
            }
        } else if isScreenRecording {
            relativeMultiplier = isSourceHEVC ? 0.56 : 0.48
        } else {
            relativeMultiplier = isSourceHEVC ? 0.62 : 0.52
        }

        let safeSourceBps = (sourceBitrateBps.isFinite && sourceBitrateBps > 0) ? sourceBitrateBps : 0
        let relativeTarget = safeSourceBps > 0 ? (safeSourceBps * relativeMultiplier) : ceilingBps
        let finalTargetBps = max(floorBps, min(ceilingBps, relativeTarget))
        let safeTarget = finalTargetBps.isFinite ? finalTargetBps : ceilingBps
        return (Int(safeTarget.rounded()), ceilingBps, floorBps)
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
        return L10n.ltr("~\(L10n.decimal(mbps, places: 1)) Mbps HEVC")
    }

    func isEnabled(for specs: VideoSourceSpecs, isTrimmed: Bool = false, settings: CompressionSettings = .default) -> Bool {
        let shortEdge = specs.shortEdge
        let targetFPS = (specs.isScreenRecording && settings.capScreenRecordingsAt30FPS) || settings.capVideoAt30FPS
            ? min(specs.nominalFPS, 30.0)
            : specs.nominalFPS
        let plan = Self.smartTargetBitrate(
            outputShortEdge: min(shortEdge, targetShortEdge),
            outputFPS: targetFPS,
            sourceBitrateBps: specs.estimatedBitrate,
            isSourceHEVC: specs.isSourceHEVC,
            isScreenRecording: specs.isScreenRecording,
            settings: settings
        )
        let isFPSLowering = targetFPS < specs.nominalFPS - 4.0
        switch self {
        case .qhd1440p:
            if shortEdge > 1440 { return true }
            if shortEdge >= 1400 {
                if isTrimmed || isFPSLowering { return true }
                return !specs.isSourceHEVC || specs.estimatedBitrate > plan.floorBps * CompressionPlanner.videoLeanFloorMargin
            }
            return false
        case .fullHD1080p:
            if shortEdge > 1080 { return true }
            if shortEdge >= 1000 {
                if isTrimmed || isFPSLowering || specs.isScreenRecording { return true }
                return !specs.isSourceHEVC || specs.estimatedBitrate > plan.floorBps * CompressionPlanner.videoLeanFloorMargin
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
        return L10n.ltr("\(L10n.decimal(nominalFPS, places: 1)) fps")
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
            return L10n.pick("Could not read a valid video track from this asset.", ar: "تعذر قراءة مسار فيديو صالح من هذا الملف.")
        case .unavailableAVAsset:
            return L10n.pick("Unable to load this video from Photos or iCloud.", ar: "تعذر تحميل هذا الفيديو من الصور أو iCloud.")
        case .iCloudDownloadTimedOut:
            return L10n.pick("iCloud video download timed out — skipped so the batch keeps moving.", ar: "انتهت مهلة تنزيل الفيديو من iCloud — تم تخطيه لاستمرار الدفعة.")
        case .failedToStartPipeline(let detail):
            return L10n.pick("Could not initialize hardware encoder: \(detail)", ar: "تعذر تشغيل محرك الضغط العتادي: \(detail)")
        case .transcodingFailed(let detail):
            return L10n.pick("Video compression failed: \(detail)", ar: "فشل ضغط الفيديو: \(detail)")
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
    private var resourceRequestID: PHAssetResourceDataRequestID = PHInvalidAssetResourceDataRequestID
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

    func setResourceRequestID(_ id: PHAssetResourceDataRequestID) {
        lock.lock()
        let previous = resourceRequestID
        resourceRequestID = id
        let shouldCancel = cancelledFlag
        lock.unlock()
        if previous != PHInvalidAssetResourceDataRequestID && previous != id {
            PHAssetResourceManager.default().cancelDataRequest(previous)
        }
        if shouldCancel && id != PHInvalidAssetResourceDataRequestID {
            PHAssetResourceManager.default().cancelDataRequest(id)
        }
    }

    func clearResourceRequestID() {
        lock.lock()
        resourceRequestID = PHInvalidAssetResourceDataRequestID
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
        let resID = resourceRequestID
        resourceRequestID = PHInvalidAssetResourceDataRequestID
        onCancelAction = nil
        lock.unlock()

        if reqID != PHInvalidImageRequestID {
            PHImageManager.default().cancelImageRequest(reqID)
        }
        if resID != PHInvalidAssetResourceDataRequestID {
            PHAssetResourceManager.default().cancelDataRequest(resID)
        }
    }

    func cancel() {
        lock.lock()
        cancelledFlag = true
        let reqID = photoRequestID
        photoRequestID = PHInvalidImageRequestID
        let resID = resourceRequestID
        resourceRequestID = PHInvalidAssetResourceDataRequestID
        let action = onCancelAction
        onCancelAction = nil
        lock.unlock()

        if reqID != PHInvalidImageRequestID {
            PHImageManager.default().cancelImageRequest(reqID)
        }
        if resID != PHInvalidAssetResourceDataRequestID {
            PHAssetResourceManager.default().cancelDataRequest(resID)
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
            let resourceBytes = LibraryIndexEngine.computeAssetByteSize(box.asset)
            let bytes = max(resourceBytes, knownByteSize ?? 0)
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
            let rawNatural = (try? await videoTrack.load(.naturalSize)) ?? CGSize(width: phAsset.pixelWidth, height: phAsset.pixelHeight)
            let naturalSize: CGSize = (rawNatural.width.isFinite && rawNatural.height.isFinite && abs(rawNatural.width) >= 2 && abs(rawNatural.height) >= 2)
                ? rawNatural
                : CGSize(width: max(2, phAsset.pixelWidth), height: max(2, phAsset.pixelHeight))
            let preferredTransform = (try? await videoTrack.load(.preferredTransform)) ?? .identity
            let rawNominalFPS = Double((try? await videoTrack.load(.nominalFrameRate)) ?? 30)
            let nominalFPS = finitePositive(rawNominalFPS)
            let rawDataRate = Double((try? await videoTrack.load(.estimatedDataRate)) ?? 0)
            let dataRate = finitePositive(rawDataRate)
            let isHEVC = await isHEVCVideoTrack(videoTrack)
            let transformed = naturalSize.applying(preferredTransform)
            let displayW = max(2, Int(abs(transformed.width).rounded()))
            let displayH = max(2, Int(abs(transformed.height).rounded()))
            let safeDuration = finitePositive(phAsset.duration)
            let fallbackBitrate = safeDuration > 0
                ? max(0, (Double(inspectedMeta.bytes) * 8.0 / safeDuration) - 128_000.0)
                : 0

            return VideoSourceSpecs(
                displayWidth: displayW,
                displayHeight: displayH,
                naturalSize: naturalSize,
                nominalFPS: nominalFPS > 0 ? nominalFPS : 30.0,
                duration: safeDuration,
                fileSizeBytes: inspectedMeta.bytes,
                estimatedBitrate: dataRate > 0 ? dataRate : fallbackBitrate,
                isSourceHEVC: isHEVC,
                isScreenRecording: inspectedMeta.isScreenRec
            )
        }

        let safeDuration = finitePositive(phAsset.duration)
        let fallbackBitrate = (safeDuration > 0 && inspectedMeta.bytes > 0)
            ? max(0, (Double(inspectedMeta.bytes) * 8.0 / safeDuration) - 128_000.0)
            : 20_000_000.0
        return VideoSourceSpecs(
            displayWidth: phAsset.pixelWidth,
            displayHeight: phAsset.pixelHeight,
            naturalSize: CGSize(width: phAsset.pixelWidth, height: phAsset.pixelHeight),
            nominalFPS: 30.0,
            duration: safeDuration,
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

        // Step 1: Try instant 0-network local fetch FIRST so we can check codec/bitrate without
        // ever triggering unnecessary iCloud downloads.
        let localAVBox = try? await requestAVAsset(
            for: phAsset,
            allowNetwork: false,
            cancellation: cancellation,
            onCloudProgress: { _ in }
        )
        cancellation.clearPhotoRequestID()
        if cancellation.isCancelled { throw CancellationError() }

        let avAssetBox: SendableAVAssetBox
        if let localAVBox {
            avAssetBox = localAVBox
        } else {
            // Asset is iCloud-only. Before burning Wi-Fi/cellular to download it, run metadata-only
            // lean check when not trimming so clearly lean videos skip with ZERO iCloud download!
            if trimRange == nil && knownOriginalBytes > 0 && phAsset.duration > 0.5 {
                let prePlan = CompressionPlanner.planVideo(
                    displayWidth: phAsset.pixelWidth,
                    displayHeight: phAsset.pixelHeight,
                    duration: phAsset.duration,
                    fileSizeBytes: knownOriginalBytes,
                    nominalFPS: phAsset.mediaSubtypes.contains(.videoHighFrameRate) ? 120.0 : 30.0,
                    bitrateBps: 0,
                    isSourceHEVC: nil,
                    isScreenRecording: isScreenRec,
                    isAlreadyShrunk: false,
                    settings: settings,
                    respectSkipAlreadyShrunk: false,
                    capShortEdgeOverride: capShortEdge
                )
                if case .willSkip(let reason) = prePlan {
                    let skipText = reason.runnerLabel
                    let origBytesSnapshot = knownOriginalBytes
                    Task.detached(priority: .utility) {
                        await BatchDiagnosticsLogger.shared.log(
                            category: "VideoSkip",
                            "Pre-download skip (0 bytes fetched from iCloud): orig=\(ByteSizeFormatter.format(origBytesSnapshot)) reason=\(skipText)"
                        )
                    }
                    return .skipped(reason: skipText, originalBytes: knownOriginalBytes, attemptedBytes: nil)
                }
            }

            avAssetBox = try await requestAVAsset(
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
        }

        let avAsset = avAssetBox.avAsset
        let videoTracks = try await avAsset.loadTracks(withMediaType: .video)
        guard let videoTrack = videoTracks.first else {
            throw VideoCompressionError.missingVideoTrack
        }

        let rawNaturalSize = try await videoTrack.load(.naturalSize)
        let naturalSize: CGSize
        if rawNaturalSize.width.isFinite && rawNaturalSize.height.isFinite
            && abs(rawNaturalSize.width) >= 2 && abs(rawNaturalSize.height) >= 2
        {
            naturalSize = rawNaturalSize
        } else if phAsset.pixelWidth >= 2 && phAsset.pixelHeight >= 2 {
            naturalSize = CGSize(width: phAsset.pixelWidth, height: phAsset.pixelHeight)
        } else {
            throw VideoCompressionError.missingVideoTrack
        }

        let preferredTransform = try await videoTrack.load(.preferredTransform)
        let rawNominalFPS = Double(try await videoTrack.load(.nominalFrameRate))
        let nominalFPS = finitePositive(rawNominalFPS)
        let sourceFPS = nominalFPS > 0 ? nominalFPS : 30.0
        let durationTime = try await avAsset.load(.duration)
        let loadedDuration = finitePositive(durationTime.seconds)
        let assetFallbackDuration = finitePositive(phAsset.duration)
        let originalDuration = max(loadedDuration > 0 ? loadedDuration : assetFallbackDuration, 0.1)

        // Optional 30fps cap for Screen Recordings (when toggled) or Custom Studio cap
        let shouldCap30FPS = (isScreenRec && settings.capScreenRecordingsAt30FPS) || settings.capVideoAt30FPS
        let targetMaxFPS: Double? = (shouldCap30FPS && sourceFPS > 34.0) ? 30.0 : nil
        let effectiveOutputFPS = targetMaxFPS ?? sourceFPS

        // Clamp optional trim range cleanly
        let validatedTrimRange: CMTimeRange?
        let expectedOutputDuration: TimeInterval
        if let trimRange, trimRange.duration.seconds.isFinite, trimRange.start.seconds.isFinite, trimRange.duration.seconds > 0.25 {
            let clampedStart = max(0, min(trimRange.start.seconds, max(0, originalDuration - 0.25)))
            let clampedDuration = min(trimRange.duration.seconds, max(0.1, originalDuration - clampedStart))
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

        let actualAVFileBytes: Int64 = {
            if let urlAsset = avAsset as? AVURLAsset,
               let values = try? urlAsset.url.resourceValues(forKeys: [.fileSizeKey]),
               let fileSize = values.fileSize, fileSize > 0
            {
                return Int64(fileSize)
            }
            return 0
        }()

        // SINGLE GROUND-TRUTH DENOMINATOR (`reclaimableOriginalBytes`):
        // Total bytes across ALL PHAssetResource entries (.video, .fullSizeVideo, .adjustmentData, etc.),
        // floored by `actualAVFileBytes` and `knownOriginalBytes`.
        let phAssetBoxForSize = SendablePHAssetBox(asset: phAsset)
        let totalAssetResourceBytes = await Task.detached(priority: .utility) {
            LibraryIndexEngine.computeAssetByteSize(phAssetBoxForSize.asset)
        }.value
        let reclaimableOriginalBytes = max(totalAssetResourceBytes, actualAVFileBytes, knownOriginalBytes)

        let audioTracks = (try? await avAsset.loadTracks(withMediaType: .audio)) ?? []
        let audioTrack = audioTracks.first
        let sourceAudioBps: Double = (audioTrack != nil) ? 128_000.0 : 0
        let measuredAudioDataRate: Double
        if let audioTrack {
            measuredAudioDataRate = finitePositive(Double((try? await audioTrack.load(.estimatedDataRate)) ?? 0))
        } else {
            measuredAudioDataRate = 0
        }
        let effectiveSourceAudioBps = measuredAudioDataRate > 0 ? measuredAudioDataRate : sourceAudioBps
        let hasBloatedAudio = measuredAudioDataRate > Double(settings.effectiveAudioBitrateBps) * 2.5

        // Measure the actual rendered stream's video bitrate strictly from `actualAVFileBytes` (when available)
        // so an edited clip with a large unedited backup never computes an artificially inflated target bitrate.
        let streamBitrateBasisBytes = actualAVFileBytes > 0 ? actualAVFileBytes : reclaimableOriginalBytes
        let rawEstimatedDataRate = finitePositive(Double((try? await videoTrack.load(.estimatedDataRate)) ?? 0))
        let fileDerivedVideoBps: Double = (streamBitrateBasisBytes > 0 && originalDuration > 0.2)
            ? max(0, (Double(streamBitrateBasisBytes) * 8.0 / originalDuration) - effectiveSourceAudioBps)
            : 0

        // Guard against bogus/under-reported track `estimatedDataRate` on VFR/fragmented clips
        let sourceBitrateBps: Double = {
            if rawEstimatedDataRate > 0 && fileDerivedVideoBps > 0 {
                return max(rawEstimatedDataRate, fileDerivedVideoBps * 0.94)
            }
            return rawEstimatedDataRate > 0 ? rawEstimatedDataRate : fileDerivedVideoBps
        }()

        let isSourceHEVC = await isHEVCVideoTrack(videoTrack)
        let sourceCodecLabel = await codecLabel(for: videoTrack)
        let sourceColorSpec = await inspectColorSpec(for: videoTrack)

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

        // If an edited multi-resource video carries >12% reclaimable resource bloat beyond the rendered stream,
        // flattening the `.current` version reclaims massive space even if the rendered stream is already lean.
        let hasMultiResourceBloat = actualAVFileBytes > 0
            && Double(reclaimableOriginalBytes) > Double(actualAVFileBytes) * 1.12

        // Fast pre-encode skip when not trimming, not downscaling, not lowering FPS, not bloated audio,
        // not multi-resource bloated, and either already lean HEVC OR target bitrate >= 95% of source.
        if validatedTrimRange == nil
            && isSameResolution
            && targetMaxFPS == nil
            && !hasBloatedAudio
            && !hasMultiResourceBloat
            && sourceBitrateBps > 0
            && (
                (isSourceHEVC && sourceBitrateBps <= bitratePlan.floorBps * CompressionPlanner.videoLeanFloorMargin)
                || Double(bitratePlan.targetBps) >= sourceBitrateBps * 0.95
            )
        {
            let mbpsString = L10n.decimal(sourceBitrateBps / 1_000_000.0, places: 1)
            let floorMbps = L10n.decimal(bitratePlan.floorBps / 1_000_000.0, places: 1)
            let detail = L10n.ltr(isSourceHEVC ? "\(mbpsString) Mbps HEVC" : "\(mbpsString) Mbps")
            let reasonText = CompressionSkipReason.alreadyLean(detail: detail).runnerLabel
            let origSnapshot = reclaimableOriginalBytes
            Task.detached(priority: .utility) {
                await BatchDiagnosticsLogger.shared.log(
                    category: "VideoSkip",
                    "Pre-encode skip: codec=\(sourceCodecLabel) src=\(mbpsString)Mbps floor=\(floorMbps)Mbps orig=\(ByteSizeFormatter.format(origSnapshot)) reason=\(reasonText)"
                )
            }
            return .skipped(
                reason: reasonText,
                originalBytes: reclaimableOriginalBytes,
                attemptedBytes: nil
            )
        }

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
            sourceColorSpec: sourceColorSpec,
            effectiveOutputFPS: effectiveOutputFPS,
            targetMaxFPS: targetMaxFPS,
            targetBitrate: bitratePlan.targetBps,
            dataRateLimitMultiplier: 1.15,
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

        var outputValues = try tempOutputURL.resourceValues(forKeys: [.fileSizeKey])
        var compressedBytes = Int64(outputValues.fileSize ?? 0)
        var effectiveTargetUsed = bitratePlan.targetBps

        // Smart Single Retry Guard & Hard Mathematical Invariant:
        // Strictly compare output against `reclaimableOriginalBytes` everywhere!
        if !allowSaveEvenIfNotSmaller && reclaimableOriginalBytes > 0 {
            let actualOutVideoBps = expectedOutputDuration > 0.2
                ? max(0, (Double(compressedBytes) * 8.0 / expectedOutputDuration) - Double(audioTrack != nil ? settings.effectiveAudioBitrateBps : 0))
                : 0
            let didOvershootTarget = actualOutVideoBps > Double(bitratePlan.targetBps) * 1.15

            if !CompressionPlanner.meetsMinimumSavings(
                reclaimableOriginalBytes: reclaimableOriginalBytes,
                outputBytes: compressedBytes,
                minFraction: minimumSavingsFraction
            )
                && didOvershootTarget
                && expectedOutputDuration <= 180
                && !cancellation.isCancelled
            {
                let retryTarget = max(
                    Int((bitratePlan.floorBps * 0.85).rounded()),
                    Int((Double(bitratePlan.targetBps) * 0.78).rounded())
                )
                if retryTarget < Int(Double(bitratePlan.targetBps) * 0.94) {
                    let firstOutStr = ByteSizeFormatter.format(compressedBytes)
                    let retryMbps = String(format: "%.1f", Double(retryTarget) / 1_000_000.0)
                    let origTargetMbps = String(format: "%.1f", Double(bitratePlan.targetBps) / 1_000_000.0)
                    Task.detached(priority: .utility) {
                        await BatchDiagnosticsLogger.shared.log(
                            category: "VideoRetry",
                            "VideoToolbox overshot \(origTargetMbps)Mbps (\(firstOutStr)); retrying tighter at \(retryMbps)Mbps with 1.05× DataRateLimits."
                        )
                    }
                    try? FileManager.default.removeItem(at: tempOutputURL)
                    effectiveTargetUsed = retryTarget
                    try await runReaderWriterTranscode(
                        avAsset: avAsset,
                        videoTrack: videoTrack,
                        audioTrack: audioTrack,
                        outputURL: tempOutputURL,
                        outputDimensions: outputDimensions,
                        preferredTransform: preferredTransform,
                        sourceColorSpec: sourceColorSpec,
                        effectiveOutputFPS: effectiveOutputFPS,
                        targetMaxFPS: targetMaxFPS,
                        targetBitrate: retryTarget,
                        dataRateLimitMultiplier: 1.05,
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
                    outputValues = try tempOutputURL.resourceValues(forKeys: [.fileSizeKey])
                    compressedBytes = Int64(outputValues.fileSize ?? 0)
                }
            }

            if !CompressionPlanner.meetsMinimumSavings(
                reclaimableOriginalBytes: reclaimableOriginalBytes,
                outputBytes: compressedBytes,
                minFraction: minimumSavingsFraction
            ) {
                let thresholdPct = Int((minimumSavingsFraction * 100.0).rounded())
                let reasonText = CompressionSkipReason.outputWithinThreshold(thresholdPercent: thresholdPct).runnerLabel
                let srcMbps = String(format: "%.2f", sourceBitrateBps / 1_000_000.0)
                let tgtMbps = String(format: "%.2f", Double(effectiveTargetUsed) / 1_000_000.0)
                let outBps = expectedOutputDuration > 0.2 ? (Double(compressedBytes) * 8.0 / expectedOutputDuration) : 0
                let outMbps = String(format: "%.2f", outBps / 1_000_000.0)
                let origStr = ByteSizeFormatter.format(reclaimableOriginalBytes)
                let outStr = ByteSizeFormatter.format(compressedBytes)
                Task.detached(priority: .utility) {
                    await BatchDiagnosticsLogger.shared.log(
                        category: "VideoSkip",
                        "Post-encode skip: codec=\(sourceCodecLabel) src=\(srcMbps)Mbps target=\(tgtMbps)Mbps out=\(outMbps)Mbps (\(origStr) -> \(outStr)) reason=\(reasonText)"
                    )
                }
                return .skipped(
                    reason: reasonText,
                    originalBytes: reclaimableOriginalBytes,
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
            originalBytes: max(reclaimableOriginalBytes, compressedBytes),
            compressedBytes: compressedBytes,
            preservedFPS: effectiveOutputFPS,
            originalDuration: originalDuration,
            outputDuration: expectedOutputDuration,
            createdAssetID: createdAssetID
        )
    }

    // MARK: - Live Photo Paired-Video HEVC Transcoder (Preserves Content ID & still-image-time)

    /// Re-encodes a Live Photo's `.pairedVideo` `.mov` resource using HEVC + hard VideoToolbox rate limits
    /// while preserving BOTH `com.apple.quicktime.content.identifier` AND the `still-image-time` metadata track.
    static func transcodeLivePhotoPairedVideo(
        sourceVideoURL: URL,
        outputURL: URL,
        contentIdentifier: String,
        targetBitrateBps: Int = 2_800_000,
        audioBitrateBps: Int = 128_000,
        transcodeQoS: DispatchQoS = .utility,
        cancellation: CompressionCancellationHandle
    ) async throws -> Int64 {
        if cancellation.isCancelled { throw CancellationError() }

        let avAsset = AVURLAsset(url: sourceVideoURL)
        let videoTracks = try await avAsset.loadTracks(withMediaType: .video)
        guard let videoTrack = videoTracks.first else {
            throw VideoCompressionError.missingVideoTrack
        }

        let rawNatural = try await videoTrack.load(.naturalSize)
        guard rawNatural.width.isFinite && rawNatural.height.isFinite
            && abs(rawNatural.width) >= 2 && abs(rawNatural.height) >= 2
        else {
            throw VideoCompressionError.missingVideoTrack
        }
        let naturalSize = rawNatural
        let preferredTransform = try await videoTrack.load(.preferredTransform)
        let nominalFPS = finitePositive(Double(try await videoTrack.load(.nominalFrameRate)))
        let effectiveFPS = nominalFPS > 0 ? nominalFPS : 30.0
        let durationTime = try await avAsset.load(.duration)
        let loadedDuration = finitePositive(durationTime.seconds)
        let durationSeconds = max(loadedDuration > 0 ? loadedDuration : 2.5, 0.2)
        let sourceColorSpec = await inspectColorSpec(for: videoTrack)

        // Cap paired Live Photo clip at 1080p short edge, never upscaling
        let outputDimensions = computeNoUpscaleDimensions(naturalSize: naturalSize, capShortEdge: 1080)
        let audioTrack = (try? await avAsset.loadTracks(withMediaType: .audio))?.first

        // Read original still-image-time timestamp from source timed metadata track (fallback: midpoint)
        let stillImageTime = await readStillImageTime(from: avAsset, fallbackDuration: durationSeconds)

        // Calibrate paired video bitrate to ~2.5–3.2 Mbps (or 55% of source; never inflate lean clips)
        let srcFileBytes = Int64((try? sourceVideoURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        let srcVideoBps: Double = (srcFileBytes > 0 && durationSeconds > 0.2)
            ? max(0, (Double(srcFileBytes) * 8.0 / durationSeconds) - Double(audioTrack != nil ? audioBitrateBps : 0))
            : Double(targetBitrateBps) * 2.0
        let rawPairedTarget = Int((srcVideoBps * 0.55).rounded())
        let upperCap = srcVideoBps > 0 ? min(targetBitrateBps, max(750_000, Int((srcVideoBps * 0.90).rounded()))) : targetBitrateBps
        let clampedTargetBps = max(750_000, min(upperCap, max(1_400_000, rawPairedTarget)))

        var audioSampleRate: Double = 44_100
        var audioChannels: Int = 1
        if let audioTrack {
            if let descriptions = try? await audioTrack.load(.formatDescriptions),
               let firstDesc = descriptions.first,
               let asbd = firstDesc.audioStreamBasicDescription
            {
                let sr = finitePositive(asbd.mSampleRate)
                if sr > 0 { audioSampleRate = min(max(sr, 8_000), 48_000) }
                if asbd.mChannelsPerFrame > 0 { audioChannels = min(max(Int(asbd.mChannelsPerFrame), 1), 2) }
            }
        }

        let reader = try AVAssetReader(asset: avAsset)
        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mov)
        writer.shouldOptimizeForNetworkUse = true

        // Top-level QuickTime Content Identifier linking `.mov` to HEIC `MakerApple["17"]`
        let contentIdItem = AVMutableMetadataItem()
        contentIdItem.identifier = .quickTimeMetadataContentIdentifier
        contentIdItem.value = contentIdentifier as NSString
        contentIdItem.dataType = kCMMetadataBaseDataType_UTF8 as String
        writer.metadata = [contentIdItem]

        let resolvedWriter = buildHEVCVideoWriterSettings(
            writer: writer,
            outputDimensions: outputDimensions,
            sourceColorSpec: sourceColorSpec,
            effectiveOutputFPS: effectiveFPS,
            targetBitrate: clampedTargetBps,
            dataRateLimitMultiplier: 1.15
        )
        let videoReaderSettings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(resolvedWriter.readerPixelFormat)
        ]
        let videoReaderOutput = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: videoReaderSettings)
        videoReaderOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(videoReaderOutput) else {
            throw VideoCompressionError.failedToStartPipeline("Cannot attach Live Photo video reader.")
        }
        reader.add(videoReaderOutput)

        let videoWriterInput = AVAssetWriterInput(mediaType: .video, outputSettings: resolvedWriter.settings)
        videoWriterInput.expectsMediaDataInRealTime = false
        videoWriterInput.transform = normalizedTransform(preferredTransform)
        guard writer.canAdd(videoWriterInput) else {
            throw VideoCompressionError.failedToStartPipeline("Cannot attach Live Photo HEVC writer.")
        }
        writer.add(videoWriterInput)

        // Timed metadata track for `com.apple.quicktime.still-image-time`
        let metadataAdaptor = makeStillImageTimeMetadataAdaptor()
        if let metadataAdaptor, writer.canAdd(metadataAdaptor.assetWriterInput) {
            writer.add(metadataAdaptor.assetWriterInput)
        } else {
            throw VideoCompressionError.failedToStartPipeline("Cannot attach Live Photo still-image-time metadata track.")
        }

        var audioReaderOutput: AVAssetReaderTrackOutput?
        var audioWriterInput: AVAssetWriterInput?
        if let audioTrack {
            let channelLayoutData = makeChannelLayoutData(channels: audioChannels)
            let pcmSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: audioSampleRate,
                AVNumberOfChannelsKey: audioChannels,
                AVChannelLayoutKey: channelLayoutData,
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
                AVNumberOfChannelsKey: audioChannels,
                AVChannelLayoutKey: channelLayoutData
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
            throw VideoCompressionError.failedToStartPipeline(reader.error?.localizedDescription ?? "Live Photo reader failed.")
        }
        guard writer.startWriting() else {
            reader.cancelReading()
            throw VideoCompressionError.failedToStartPipeline(writer.error?.localizedDescription ?? "Live Photo writer failed.")
        }

        let session = TranscodeExecutionSession(
            reader: reader,
            writer: writer,
            videoOutput: videoReaderOutput,
            videoInput: videoWriterInput,
            audioOutput: audioReaderOutput,
            audioInput: audioWriterInput,
            livePhotoMetadataAdaptor: metadataAdaptor,
            livePhotoStillTime: stillImageTime,
            targetMaxFPS: nil,
            expectedDurationSeconds: durationSeconds,
            qos: transcodeQoS,
            cancellation: cancellation,
            onProgress: { _ in }
        )

        defer {
            cancellation.setPipelineCancelAction(nil)
            session.forceTeardownIfIncomplete()
        }

        try await session.execute()

        let outValues = try outputURL.resourceValues(forKeys: [.fileSizeKey])
        return Int64(outValues.fileSize ?? 0)
    }

    /// Verifies that a freshly encoded Live Photo `.mov` contains BOTH the matching
    /// `com.apple.quicktime.content.identifier` AND an actual `still-image-time` timed metadata sample!
    static func verifyLivePhotoVideoMetadata(
        videoURL: URL,
        expectedContentIdentifier: String
    ) async -> Bool {
        let asset = AVURLAsset(url: videoURL)
        guard let videoTracks = try? await asset.loadTracks(withMediaType: .video), !videoTracks.isEmpty else {
            return false
        }
        guard let metaTracks = try? await asset.loadTracks(withMediaType: .metadata), !metaTracks.isEmpty else {
            return false
        }

        // Verify top-level QuickTime Content Identifier matches the still HEIC MakerApple["17"]
        let items = (try? await asset.load(.metadata)) ?? []
        var contentIDMatched = false
        let matched = AVMetadataItem.metadataItems(
            from: items,
            filteredByIdentifier: .quickTimeMetadataContentIdentifier
        )
        for item in matched {
            if let str = try? await item.load(.stringValue), str == expectedContentIdentifier {
                contentIDMatched = true
                break
            }
        }
        if !contentIDMatched {
            for item in items {
                if (item.key as? String) == AVMetadataKey.quickTimeMetadataKeyContentIdentifier.rawValue {
                    if let str = try? await item.load(.stringValue), str == expectedContentIdentifier {
                        contentIDMatched = true
                        break
                    }
                }
            }
        }
        guard contentIDMatched else { return false }

        // Verify an actual `still-image-time` timed metadata sample was written (not just an empty track!)
        for track in metaTracks {
            guard let reader = try? AVAssetReader(asset: asset) else { continue }
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            guard reader.canAdd(output) else { continue }
            reader.add(output)
            let adaptor = AVAssetReaderOutputMetadataAdaptor(assetReaderTrackOutput: output)
            guard reader.startReading() else { continue }
            defer { reader.cancelReading() }
            while let group = adaptor.nextTimedMetadataGroup() {
                for item in group.items {
                    if (item.key as? String) == "com.apple.quicktime.still-image-time"
                        || item.identifier?.rawValue.contains("still-image-time") == true
                    {
                        return true
                    }
                }
            }
        }
        return false
    }

    private static func readStillImageTime(from avAsset: AVAsset, fallbackDuration: Double) async -> CMTime {
        let fallback = CMTime(seconds: max(0.0, fallbackDuration * 0.5), preferredTimescale: 600)
        guard let metaTracks = try? await avAsset.loadTracks(withMediaType: .metadata), !metaTracks.isEmpty else {
            return fallback
        }
        for track in metaTracks {
            guard let reader = try? AVAssetReader(asset: avAsset) else { continue }
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            guard reader.canAdd(output) else { continue }
            reader.add(output)
            let adaptor = AVAssetReaderOutputMetadataAdaptor(assetReaderTrackOutput: output)
            guard reader.startReading() else { continue }
            defer { reader.cancelReading() }
            while let group = adaptor.nextTimedMetadataGroup() {
                for item in group.items {
                    if (item.key as? String) == "com.apple.quicktime.still-image-time"
                        || item.identifier?.rawValue.contains("still-image-time") == true
                    {
                        let start = group.timeRange.start
                        if start.isValid && !start.isIndefinite && start.seconds >= 0 {
                            return start
                        }
                    }
                }
            }
        }
        return fallback
    }

    private static func makeStillImageTimeMetadataAdaptor() -> AVAssetWriterInputMetadataAdaptor? {
        let spec: [String: Any] = [
            kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier as String: "mdta/com.apple.quicktime.still-image-time",
            kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType as String: kCMMetadataBaseDataType_SInt8 as String
        ]
        var formatDesc: CMFormatDescription?
        let status = CMMetadataFormatDescriptionCreateWithMetadataSpecifications(
            allocator: kCFAllocatorDefault,
            metadataType: kCMMetadataFormatType_Boxed,
            metadataSpecifications: [spec] as CFArray,
            formatDescriptionOut: &formatDesc
        )
        guard status == noErr, let formatDesc else { return nil }
        let input = AVAssetWriterInput(mediaType: .metadata, outputSettings: nil, sourceFormatHint: formatDesc)
        input.expectsMediaDataInRealTime = false
        return AVAssetWriterInputMetadataAdaptor(assetWriterInput: input)
    }

    // MARK: - Private Pipeline Helpers

    private static func isHEVCVideoTrack(_ videoTrack: AVAssetTrack) async -> Bool {
        guard let descriptions = try? await videoTrack.load(.formatDescriptions),
              let firstDesc = descriptions.first
        else { return false }
        return CMFormatDescriptionGetMediaSubType(firstDesc) == kCMVideoCodecType_HEVC
    }

    private static func codecLabel(for videoTrack: AVAssetTrack) async -> String {
        guard let descriptions = try? await videoTrack.load(.formatDescriptions),
              let firstDesc = descriptions.first
        else { return "Unknown" }
        switch CMFormatDescriptionGetMediaSubType(firstDesc) {
        case kCMVideoCodecType_HEVC: return "HEVC"
        case kCMVideoCodecType_H264: return "H.264"
        case kCMVideoCodecType_AppleProRes422, kCMVideoCodecType_AppleProRes4444: return "ProRes"
        default: return "Other"
        }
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
                            finishOnce(.failure(CancellationError()), true)
                            return
                        }
                        let snapshot = stateLock.withLock { ($0.resumed, $0.lastActivityDate) }
                        if snapshot.0 { return }
                        let now = Date()
                        let idleElapsed = now.timeIntervalSince(snapshot.1)
                        let wallElapsed = now.timeIntervalSince(startDate)
                        if idleElapsed >= inactivityTimeoutSeconds || wallElapsed >= maxWallTimeoutSeconds {
                            finishOnce(.failure(VideoCompressionError.iCloudDownloadTimedOut), true)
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
                    finishOnce(.failure(CancellationError()), false)
                    return
                }
                if let error = info?[PHImageErrorKey] as? Error {
                    finishOnce(.failure(error), false)
                    return
                }
                guard let avAsset else {
                    finishOnce(.failure(VideoCompressionError.unavailableAVAsset), false)
                    return
                }
                finishOnce(.success(SendableAVAssetBox(avAsset: avAsset)), false)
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

    private enum VideoColorSpec: Sendable {
        case sdrRec709
        case sdrDisplayP3
        case hdr10BitHLG
        case hdr10BitPQ
    }

    private static func finitePositive(_ value: Double) -> Double {
        (value.isFinite && value > 0) ? value : 0
    }

    private static func inspectColorSpec(for videoTrack: AVAssetTrack) async -> VideoColorSpec {
        guard let descriptions = try? await videoTrack.load(.formatDescriptions),
              let firstDesc = descriptions.first,
              let ext = CMFormatDescriptionGetExtensions(firstDesc) as? [String: Any]
        else {
            return .sdrRec709
        }
        let transfer = ext[kCVImageBufferTransferFunctionKey as String] as? String
        let primaries = ext[kCVImageBufferColorPrimariesKey as String] as? String

        if transfer == (kCVImageBufferTransferFunction_ITU_R_2100_HLG as String) {
            return .hdr10BitHLG
        }
        if transfer == (kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String) {
            return .hdr10BitPQ
        }
        if primaries == (kCVImageBufferColorPrimaries_P3_D65 as String) {
            return .sdrDisplayP3
        }
        return .sdrRec709
    }

    private static func makeChannelLayoutData(channels: Int) -> Data {
        var layout = AudioChannelLayout()
        layout.mChannelLayoutTag = (channels <= 1) ? kAudioChannelLayoutTag_Mono : kAudioChannelLayoutTag_Stereo
        return Data(bytes: &layout, count: MemoryLayout<AudioChannelLayout>.size)
    }

    private static func buildHEVCVideoWriterSettings(
        writer: AVAssetWriter,
        outputDimensions: (width: Int, height: Int),
        sourceColorSpec: VideoColorSpec,
        effectiveOutputFPS: Double,
        targetBitrate: Int,
        dataRateLimitMultiplier: Double
    ) -> (settings: [String: Any], readerPixelFormat: OSType) {
        // Support 30, 60, 120, and 240fps accurately (never cap 120fps Slo-Mo at 60!)
        let safeHintFPS = min(max(1, Int(effectiveOutputFPS.rounded())), 240)
        // 2-second keyframe interval (60 for 30fps, 120 for 60fps) boosts HEVC efficiency 10-20%
        let keyFrameInterval = min(240, max(30, safeHintFPS * 2))
        let maxBytesPerSec = max(64_000, Int((Double(targetBitrate) * dataRateLimitMultiplier / 8.0).rounded()))
        let dataRateLimits: [NSNumber] = [NSNumber(value: maxBytesPerSec), NSNumber(value: 1.0)]

        func assembleSettings(
            includeDataRateLimits: Bool,
            hdrProfile: Bool,
            colorProperties: [String: Any]?
        ) -> [String: Any] {
            var compProps: [String: Any] = [
                AVVideoAverageBitRateKey: targetBitrate,
                AVVideoExpectedSourceFrameRateKey: safeHintFPS,
                AVVideoMaxKeyFrameIntervalKey: keyFrameInterval,
                AVVideoAllowFrameReorderingKey: true
            ]
            if includeDataRateLimits {
                compProps[kVTCompressionPropertyKey_DataRateLimits as String] = dataRateLimits
            }
            if hdrProfile {
                compProps[AVVideoProfileLevelKey] = kVTProfileLevel_HEVC_Main10_AutoLevel as String
            }

            var root: [String: Any] = [
                AVVideoCodecKey: AVVideoCodecType.hevc,
                AVVideoWidthKey: outputDimensions.width,
                AVVideoHeightKey: outputDimensions.height,
                AVVideoScalingModeKey: AVVideoScalingModeResizeAspectFill,
                AVVideoCompressionPropertiesKey: compProps
            ]
            if let colorProperties {
                root[AVVideoColorPropertiesKey] = colorProperties
            }
            return root
        }

        // Preserve 10-bit HDR (HLG / PQ Dolby Vision / HDR10) cleanly without washing out colors!
        switch sourceColorSpec {
        case .hdr10BitHLG, .hdr10BitPQ:
            let transferKey = (sourceColorSpec == .hdr10BitHLG)
                ? AVVideoTransferFunction_ITU_R_2100_HLG
                : AVVideoTransferFunction_SMPTE_ST_2084_PQ
            let hdrColorProps: [String: Any] = [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
                AVVideoTransferFunctionKey: transferKey,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020
            ]
            let strictHDR = assembleSettings(includeDataRateLimits: true, hdrProfile: true, colorProperties: hdrColorProps)
            if writer.canApply(outputSettings: strictHDR, forMediaType: .video) {
                return (strictHDR, kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)
            }
            let fallbackHDR = assembleSettings(includeDataRateLimits: false, hdrProfile: true, colorProperties: hdrColorProps)
            if writer.canApply(outputSettings: fallbackHDR, forMediaType: .video) {
                return (fallbackHDR, kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)
            }

        case .sdrDisplayP3:
            let p3ColorProps: [String: Any] = [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_P3_D65,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
            ]
            let strictP3 = assembleSettings(includeDataRateLimits: true, hdrProfile: false, colorProperties: p3ColorProps)
            if writer.canApply(outputSettings: strictP3, forMediaType: .video) {
                return (strictP3, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
            }

        case .sdrRec709:
            break
        }

        // Standard 8-bit HEVC with hard DataRateLimits (validated via canApply before writer init)
        let strictSDR = assembleSettings(includeDataRateLimits: true, hdrProfile: false, colorProperties: nil)
        if writer.canApply(outputSettings: strictSDR, forMediaType: .video) {
            return (strictSDR, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        }

        let fallbackSDR = assembleSettings(includeDataRateLimits: false, hdrProfile: false, colorProperties: nil)
        return (fallbackSDR, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
    }

    private static func runReaderWriterTranscode(
        avAsset: AVAsset,
        videoTrack: AVAssetTrack,
        audioTrack: AVAssetTrack?,
        outputURL: URL,
        outputDimensions: (width: Int, height: Int),
        preferredTransform: CGAffineTransform,
        sourceColorSpec: VideoColorSpec,
        effectiveOutputFPS: Double,
        targetMaxFPS: Double?,
        targetBitrate: Int,
        dataRateLimitMultiplier: Double = 1.15,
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
                let sr = finitePositive(asbd.mSampleRate)
                if sr > 0 { audioSampleRate = min(max(sr, 8_000), 48_000) }
                if asbd.mChannelsPerFrame > 0 { audioChannels = min(max(Int(asbd.mChannelsPerFrame), 1), 2) }
            }
        }

        let reader = try AVAssetReader(asset: avAsset)
        if let trimRange { reader.timeRange = trimRange }

        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mov)
        writer.shouldOptimizeForNetworkUse = true

        let resolvedWriter = buildHEVCVideoWriterSettings(
            writer: writer,
            outputDimensions: outputDimensions,
            sourceColorSpec: sourceColorSpec,
            effectiveOutputFPS: effectiveOutputFPS,
            targetBitrate: targetBitrate,
            dataRateLimitMultiplier: dataRateLimitMultiplier
        )
        let videoReaderSettings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(resolvedWriter.readerPixelFormat)
        ]
        let videoReaderOutput = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: videoReaderSettings)
        videoReaderOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(videoReaderOutput) else {
            throw VideoCompressionError.failedToStartPipeline("Cannot attach video reader output.")
        }
        reader.add(videoReaderOutput)

        let videoWriterInput = AVAssetWriterInput(mediaType: .video, outputSettings: resolvedWriter.settings)
        videoWriterInput.expectsMediaDataInRealTime = false
        videoWriterInput.transform = normalizedTransform(preferredTransform)
        guard writer.canAdd(videoWriterInput) else {
            throw VideoCompressionError.failedToStartPipeline("Cannot attach HEVC video writer input.")
        }
        writer.add(videoWriterInput)

        var audioReaderOutput: AVAssetReaderTrackOutput?
        var audioWriterInput: AVAssetWriterInput?

        if let audioTrack {
            let channelLayoutData = makeChannelLayoutData(channels: audioChannels)
            let pcmSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: audioSampleRate,
                AVNumberOfChannelsKey: audioChannels,
                AVChannelLayoutKey: channelLayoutData,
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
                AVNumberOfChannelsKey: audioChannels,
                AVChannelLayoutKey: channelLayoutData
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
            livePhotoMetadataAdaptor: nil,
            livePhotoStillTime: nil,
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
    private let livePhotoMetadataAdaptor: AVAssetWriterInputMetadataAdaptor?
    private let livePhotoStillTime: CMTime?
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
        livePhotoMetadataAdaptor: AVAssetWriterInputMetadataAdaptor?,
        livePhotoStillTime: CMTime?,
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
        self.livePhotoMetadataAdaptor = livePhotoMetadataAdaptor
        self.livePhotoStillTime = livePhotoStillTime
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
                            ? (self.reader.error ?? VideoCompressionError.transcodingFailed(L10n.pick("Video reader failed on first frame.", ar: "فشل قراءة الإطار الأول من الفيديو.")))
                            : VideoCompressionError.transcodingFailed(L10n.pick("No video frames found in selected range.", ar: "لم يُعثر على إطارات فيديو في المقطع المحدد."))
                        self.cancelReaderWriterSafely()
                        cont.resume(throwing: err)
                        return
                    }

                    let firstPTS = CMSampleBufferGetPresentationTimeStamp(firstBuffer)
                    self.sessionStartTime = firstPTS
                    self.writer.startSession(atSourceTime: firstPTS)

                    // If encoding a Live Photo paired `.mov`, wait until metadata input is ready and append `still-image-time`!
                    if let metaAdaptor = self.livePhotoMetadataAdaptor {
                        let rawStill = self.livePhotoStillTime ?? firstPTS
                        let maxStill = firstPTS + CMTime(seconds: max(0.05, self.expectedDurationSeconds - 0.05), preferredTimescale: 600)
                        let clampedStart: CMTime
                        if rawStill < firstPTS {
                            clampedStart = firstPTS
                        } else if rawStill > maxStill {
                            clampedStart = maxStill
                        } else {
                            clampedStart = rawStill
                        }
                        let stillItem = AVMutableMetadataItem()
                        stillItem.key = "com.apple.quicktime.still-image-time" as NSString
                        stillItem.keySpace = .quickTimeMetadata
                        stillItem.value = NSNumber(value: 0)
                        stillItem.dataType = kCMMetadataBaseDataType_SInt8 as String
                        let group = AVTimedMetadataGroup(
                            items: [stillItem],
                            timeRange: CMTimeRange(start: clampedStart, duration: CMTime(value: 1, timescale: 30))
                        )
                        var metaSpin = 0
                        while !metaAdaptor.assetWriterInput.isReadyForMoreMediaData && metaSpin < 50 && !self.cancellation.isCancelled {
                            Thread.sleep(forTimeInterval: 0.005)
                            metaSpin += 1
                        }
                        if self.cancellation.isCancelled {
                            self.cancelReaderWriterSafely()
                            cont.resume(throwing: CancellationError())
                            return
                        }
                        guard metaAdaptor.assetWriterInput.isReadyForMoreMediaData, metaAdaptor.append(group) else {
                            let err = self.writer.error ?? VideoCompressionError.transcodingFailed(L10n.pick("Failed to write Live Photo still-image-time metadata.", ar: "تعذر كتابة بيانات توقيت الصورة الحية."))
                            self.cancelReaderWriterSafely()
                            cont.resume(throwing: err)
                            return
                        }
                        metaAdaptor.assetWriterInput.markAsFinished()
                    }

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
                        let err = self.writer.error ?? VideoCompressionError.transcodingFailed(L10n.pick("Video encoder rejected initial frame.", ar: "رفض مرمّز الفيديو الإطار الأول."))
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
            throw VideoCompressionError.transcodingFailed(L10n.pick("Unable to prime video stream.", ar: "تعذر تهيئة مسار الفيديو."))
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
                            let err = self.writer.error ?? VideoCompressionError.transcodingFailed(L10n.pick("Video encoder rejected frame.", ar: "رفض مرمّز الفيديو أحد الإطارات."))
                            self.finishVideoTrack(group: group, error: err)
                            return false
                        }

                        self.stateLock.lock()
                        self.lastAppendedVideoPTS = pts
                        self.stateLock.unlock()
                        return true
                    } else {
                        let err: Error? = (self.reader.status == .failed)
                            ? (self.reader.error ?? VideoCompressionError.transcodingFailed(L10n.pick("Video reader failed.", ar: "فشل قراءة مسار الفيديو.")))
                            : nil
                        self.finishVideoTrack(group: group, error: err)
                        return false
                    }
                }
                if !continueLoop { return }
            }
        }

        if let initialAudioInput = audioInput, audioOutput != nil {
            initialAudioInput.requestMediaDataWhenReady(on: audioQueue) { [weak self] in
                guard let self, let aInput = self.audioInput, let aOutput = self.audioOutput else { return }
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
                                let err = self.writer.error ?? VideoCompressionError.transcodingFailed(L10n.pick("Audio encoder rejected buffer.", ar: "رفض مرمّز الصوت أحد المقاطع."))
                                self.finishAudioTrack(group: group, error: err)
                                return false
                            }
                            return true
                        } else {
                            let err: Error? = (self.reader.status == .failed)
                                ? (self.reader.error ?? VideoCompressionError.transcodingFailed(L10n.pick("Audio reader failed.", ar: "فشل قراءة مسار الصوت.")))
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
                        continuation.resume(throwing: self.reader.error ?? VideoCompressionError.transcodingFailed(L10n.pick("Reader failed.", ar: "فشل قراءة ملف الفيديو.")))
                        return
                    }
                    if self.writer.status != .writing {
                        self.cancelReaderWriterSafely()
                        let msg = self.writer.error?.localizedDescription ?? L10n.pick("Writer entered unexpected state.", ar: "حدث خطأ غير متوقع أثناء حفظ الفيديو.")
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
                                let msg = self.writer.error?.localizedDescription ?? L10n.pick("Writer did not finish cleanly.", ar: "لم يكتمل حفظ الفيديو بشكل سليم.")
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
