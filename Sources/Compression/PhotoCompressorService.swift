import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import ImageIO
import Photos
import UniformTypeIdentifiers
import os

struct PhotoSourceSpecs: Sendable {
    let pixelWidth: Int
    let pixelHeight: Int
    let fileSizeBytes: Int64
    let stillResourceBytes: Int64
    let pairedVideoBytes: Int64
    let formatLabel: String
    let isRAW: Bool
    let isPNG: Bool
    let isLivePhoto: Bool
    let isAlreadyHEIC: Bool
    let isScreenshot: Bool

    var longEdge: Int { max(pixelWidth, pixelHeight) }

    var summaryLine: String {
        var parts: [String] = []
        if pixelWidth > 0 && pixelHeight > 0 { parts.append("\(pixelWidth)×\(pixelHeight)") }
        parts.append(formatLabel)
        parts.append(fileSizeBytes > 0 ? ByteSizeFormatter.format(fileSizeBytes) : "iCloud")
        return parts.joined(separator: " • ")
    }
}

enum PhotoCompressionProgress: Sendable {
    case downloadingFromCloud(Double)
    case encoding
    case savingToLibrary
}

enum PhotoCompressionResult: Sendable {
    case saved(
        originalBytes: Int64,
        compressedBytes: Int64,
        outputWidth: Int,
        outputHeight: Int,
        createdAssetID: String?
    )
    case skipped(
        reason: String,
        originalBytes: Int64,
        attemptedBytes: Int64?
    )
}

enum PhotoCompressionError: LocalizedError, Sendable {
    case unavailableImageData
    case iCloudDownloadTimedOut
    case encodingFailed(String)

    var errorDescription: String? {
        switch self {
        case .unavailableImageData:
            return L10n.pick("Unable to load full-resolution photo data from Photos or iCloud.", ar: "تعذر تحميل بيانات الصورة كاملة الدقة من الصور أو iCloud.")
        case .iCloudDownloadTimedOut:
            return L10n.pick("iCloud photo download timed out — skipped so the batch keeps moving.", ar: "انتهت مهلة تنزيل الصورة من iCloud — تم تخطيها لاستمرار الدفعة.")
        case .encodingFailed(let detail):
            return L10n.pick("Photo HEIC compression failed: \(detail)", ar: "فشل ضغط الصورة إلى HEIC: \(detail)")
        }
    }
}

private struct SendablePhotoBox: @unchecked Sendable {
    let asset: PHAsset
}

private final class SendableFileHandleBox: @unchecked Sendable {
    let handle: FileHandle
    init(_ handle: FileHandle) {
        self.handle = handle
    }
}

private final class SendableCIContextHolder: @unchecked Sendable {
    let context: CIContext

    init() {
        let p3 = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        self.context = CIContext(options: [
            .useSoftwareRenderer: false,
            .workingColorSpace: p3,
            .cacheIntermediates: false
        ])
    }
}

/// High-speed native `ImageIO` + `CIRAWFilter` Display-P3 HEIC compressor supporting:
/// - Apple ProRAW (`.dng`), third-party RAW, PNG, JPEG, Screenshots, and bloated HEIC
/// - Fast in-memory **adaptive quality step-down** for bloated native-resolution photos (`> 160 KB/MP`)
/// - Full 3-mode **Live Photo Handling** (`Skip`, `Shrink Live Video (Keep Motion)`, and `Convert to Still HEIC`)
/// - Strict Display-P3, EXIF, GPS, orientation, HDR gain map, and user-album preservation.
enum PhotoCompressorService {
    private static let ciContextHolder = SendableCIContextHolder()

    /// Clears internal Metal / CoreImage intermediate caches during memory warnings or batch sweeps.
    static func clearGPUCaches() {
        ciContextHolder.context.clearCaches()
    }

    static func isRAWAsset(_ asset: PHAsset) -> Bool {
        guard asset.mediaType == .image else { return false }
        let resources = PHAssetResource.assetResources(for: asset)
        for resource in resources {
            if UTType(resource.uniformTypeIdentifier)?.conforms(to: .rawImage) == true { return true }
            let ext = (resource.originalFilename as NSString).pathExtension.lowercased()
            if ext == "dng" || ext == "raw" || ext == "cr2" || ext == "cr3" || ext == "nef" || ext == "arw" || ext == "raf" {
                return true
            }
        }
        return false
    }

    static func inspectSpecs(for asset: PHAsset, knownByteSize: Int64?) async -> PhotoSourceSpecs {
        let box = SendablePhotoBox(asset: asset)
        return await Task.detached(priority: .userInitiated) {
            let phAsset = box.asset
            let resources = PHAssetResource.assetResources(for: phAsset)

            var isRAW = false
            var isHEIC = false
            var isPNG = false
            var formatLabel = "Photo"
            var totalResourceBytes: Int64 = 0
            var fullSizeStillBytes: Int64 = 0
            var baseStillBytes: Int64 = 0
            var fullSizePairedBytes: Int64 = 0
            var basePairedBytes: Int64 = 0

            for resource in resources {
                let rawValue = resource.value(forKey: "fileSize")
                let size: Int64 = (rawValue as? Int64) ?? (rawValue as? NSNumber)?.int64Value ?? 0
                if size > 0 { totalResourceBytes += size }

                switch resource.type {
                case .fullSizePhoto:
                    if size > 0 { fullSizeStillBytes = size }
                case .photo:
                    if size > 0 { baseStillBytes = size }
                case .fullSizePairedVideo:
                    if size > 0 { fullSizePairedBytes = size }
                case .pairedVideo:
                    if size > 0 { basePairedBytes = size }
                default:
                    break
                }

                let uti = resource.uniformTypeIdentifier
                let ext = (resource.originalFilename as NSString).pathExtension.lowercased()
                let conformsToRAW = UTType(uti)?.conforms(to: .rawImage) == true
                if conformsToRAW || ext == "dng" || ext == "raw" || ext == "cr2" || ext == "cr3" || ext == "nef" || ext == "arw" || ext == "raf" {
                    isRAW = true
                    formatLabel = (ext == "dng") ? "ProRAW / DNG" : "RAW"
                }
            }

            if !isRAW {
                let primary = resources.first(where: { $0.type == .fullSizePhoto })
                    ?? resources.first(where: { $0.type == .photo })
                    ?? resources.first
                if let primary, let utType = UTType(primary.uniformTypeIdentifier) {
                    if utType.conforms(to: .heic) || utType.conforms(to: .heif) {
                        isHEIC = true; formatLabel = "HEIC"
                    } else if utType.conforms(to: .jpeg) {
                        formatLabel = "JPEG"
                    } else if utType.conforms(to: .png) {
                        isPNG = true; formatLabel = "PNG"
                    } else if utType.conforms(to: .tiff) {
                        formatLabel = "TIFF"
                    } else if utType.conforms(to: .webP) {
                        formatLabel = "WebP"
                    } else {
                        let ext = (primary.originalFilename as NSString).pathExtension.uppercased()
                        if !ext.isEmpty { formatLabel = ext }
                    }
                }
            }

            let totalBytes = totalResourceBytes > 0 ? totalResourceBytes : max(0, knownByteSize ?? 0)
            let stillBytes = fullSizeStillBytes > 0 ? fullSizeStillBytes : (baseStillBytes > 0 ? baseStillBytes : totalBytes)
            let pairedBytes = fullSizePairedBytes > 0 ? fullSizePairedBytes : basePairedBytes

            return PhotoSourceSpecs(
                pixelWidth: phAsset.pixelWidth,
                pixelHeight: phAsset.pixelHeight,
                fileSizeBytes: totalBytes,
                stillResourceBytes: stillBytes,
                pairedVideoBytes: pairedBytes,
                formatLabel: formatLabel,
                isRAW: isRAW,
                isPNG: isPNG,
                isLivePhoto: phAsset.mediaSubtypes.contains(.photoLive),
                isAlreadyHEIC: isHEIC,
                isScreenshot: phAsset.mediaSubtypes.contains(.photoScreenshot)
            )
        }.value
    }

    /// Compresses and saves a photo using `CompressionSettings` (presets OR custom quality & long-edge cap),
    /// adaptive OLED step-down for bloated native-resolution photos, and full 3-mode Live Photo handling.
    static func compressAndSave(
        phAsset: PHAsset,
        settings: CompressionSettings,
        overridePreset: PhotoShrinkPreset? = nil,
        overrideLivePhotoMode: LivePhotoHandlingMode? = nil,
        overrideIncludeLivePhotos: Bool? = nil,
        targetAlbumID: String? = nil,
        knownOriginalBytes: Int64,
        encodePriority: TaskPriority = .utility,
        cancellation: CompressionCancellationHandle,
        onProgress: @escaping @Sendable (PhotoCompressionProgress) -> Void
    ) async throws -> PhotoCompressionResult {
        defer {
            cancellation.releaseResources()
        }
        if cancellation.isCancelled { throw CancellationError() }

        let effectiveLiveMode: LivePhotoHandlingMode = {
            if let overrideLivePhotoMode { return overrideLivePhotoMode }
            if let overrideIncludeLivePhotos {
                return overrideIncludeLivePhotos ? .convertToStill : .skip
            }
            return settings.livePhotoMode
        }()

        let isLivePhoto = phAsset.mediaSubtypes.contains(.photoLive)
        if isLivePhoto && effectiveLiveMode == .skip {
            let reason = CompressionSkipReason.livePhotoProtected.runnerLabel
            let origSnap = knownOriginalBytes
            Task.detached(priority: .utility) {
                await BatchDiagnosticsLogger.shared.log(
                    category: "PhotoSkip",
                    "Pre-download skip: orig=\(ByteSizeFormatter.format(origSnap)) reason=\(reason)"
                )
            }
            return .skipped(reason: reason, originalBytes: knownOriginalBytes, attemptedBytes: nil)
        }

        let quality = overridePreset?.quality ?? settings.effectivePhotoQuality
        let maxLongEdge: Int? = (overridePreset != nil) ? overridePreset?.maxLongEdge : settings.effectivePhotoMaxLongEdge
        let leanThreshold = overridePreset?.leanHEICThresholdBytes ?? settings.effectivePhotoLeanThresholdBytes

        let specs = await inspectSpecs(for: phAsset, knownByteSize: knownOriginalBytes)
        if cancellation.isCancelled { throw CancellationError() }

        // Branch: Live Photo -> Keep Motion (shrinks both still HEIC + paired `.mov` with verified matching Content IDs)
        if isLivePhoto && effectiveLiveMode == .shrinkKeepMotion {
            return try await compressAndSaveLivePhotoKeepingMotion(
                phAsset: phAsset,
                specs: specs,
                settings: settings,
                quality: quality,
                maxLongEdge: maxLongEdge,
                targetAlbumID: targetAlbumID,
                encodePriority: encodePriority,
                cancellation: cancellation,
                onProgress: onProgress
            )
        }

        let estimatedLongEdge = max(specs.pixelWidth, specs.pixelHeight)
        let willDownscaleEstimated: Bool = {
            guard let cap = maxLongEdge, estimatedLongEdge > 0 else { return false }
            return estimatedLongEdge > cap
        }()

        // Single ground-truth pre-download reclaimable bytes (total across all PHAssetResource entries).
        let preReclaimableBytes = max(specs.fileSizeBytes, specs.stillResourceBytes + specs.pairedVideoBytes)

        // 0-second pre-download skip ONLY when total reclaimable bytes are already lean (never skip
        // edited multi-resource bundles whose total size exceeds leanThreshold!).
        if !isLivePhoto
            && !specs.isRAW
            && !specs.isPNG
            && specs.isAlreadyHEIC
            && !willDownscaleEstimated
            && preReclaimableBytes > 0
            && preReclaimableBytes <= leanThreshold
        {
            let reason = CompressionSkipReason.alreadyLean(detail: "Compact HEIC").runnerLabel
            Task.detached(priority: .utility) {
                await BatchDiagnosticsLogger.shared.log(
                    category: "PhotoSkip",
                    "Pre-download skip: \(specs.pixelWidth)x\(specs.pixelHeight) HEIC reclaimable=\(ByteSizeFormatter.format(preReclaimableBytes)) reason=\(reason)"
                )
            }
            return .skipped(reason: reason, originalBytes: preReclaimableBytes, attemptedBytes: nil)
        }

        let fetched = try await requestFullImageData(
            for: phAsset,
            inactivityTimeoutSeconds: 60,
            maxWallTimeoutSeconds: 120,
            cancellation: cancellation,
            onCloudProgress: { onProgress(.downloadingFromCloud($0)) }
        )
        cancellation.clearPhotoRequestID()
        if cancellation.isCancelled { throw CancellationError() }

        let imageData = fetched.data
        let dataUTI = fetched.dataUTI
        let actualStillBytes = Int64(imageData.count)

        // SINGLE GROUND-TRUTH DENOMINATOR (`reclaimableOriginalBytes`):
        // Exact bytes freed when the original PHAsset (all resources: .photo, .fullSizePhoto,
        // .adjustmentData, .pairedVideo, etc.) is deleted from Apple Photos.
        let reclaimableOriginalBytes: Int64 = {
            if isLivePhoto {
                return max(specs.fileSizeBytes, actualStillBytes + specs.pairedVideoBytes)
            }
            return max(specs.fileSizeBytes, actualStillBytes)
        }()

        let fetchedIsRAW = specs.isRAW || (dataUTI.flatMap { UTType($0)?.conforms(to: .rawImage) } == true)
        let fetchedIsPNG = specs.isPNG || (dataUTI.flatMap { UTType($0)?.conforms(to: .png) } == true)
        let fetchedIsHEIC: Bool = {
            if let dataUTI, let ut = UTType(dataUTI) { return ut.conforms(to: .heic) || ut.conforms(to: .heif) }
            return specs.isAlreadyHEIC
        }()

        if !isLivePhoto
            && !fetchedIsRAW
            && !fetchedIsPNG
            && fetchedIsHEIC
            && !willDownscaleEstimated
            && reclaimableOriginalBytes > 0
            && reclaimableOriginalBytes <= leanThreshold
        {
            let reason = CompressionSkipReason.alreadyLean(detail: "Compact HEIC").runnerLabel
            Task.detached(priority: .utility) {
                await BatchDiagnosticsLogger.shared.log(
                    category: "PhotoSkip",
                    "Post-fetch skip: HEIC reclaimable=\(ByteSizeFormatter.format(reclaimableOriginalBytes)) <= leanThreshold reason=\(reason)"
                )
            }
            return .skipped(reason: reason, originalBytes: reclaimableOriginalBytes, attemptedBytes: nil)
        }

        onProgress(.encoding)

        let tempOutputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("swipeclean_heic_\(UUID().uuidString).heic")
        defer { try? FileManager.default.removeItem(at: tempOutputURL) }

        let encodeOutput = try await Task.detached(priority: encodePriority) { () throws -> AdaptivePhotoEncodeOutput in
            try encodeDataToHEICAdaptive(
                imageData: imageData,
                dataUTI: dataUTI,
                isRAW: fetchedIsRAW,
                reclaimableOriginalBytes: reclaimableOriginalBytes,
                quality: quality,
                maxLongEdge: maxLongEdge,
                livePhotoContentIdentifier: nil,
                outputURL: tempOutputURL
            )
        }.value

        if cancellation.isCancelled { throw CancellationError() }

        let compressedBytes = encodeOutput.bytes
        guard compressedBytes > 0 else {
            throw PhotoCompressionError.encodingFailed("Output HEIC file was empty.")
        }

        // HARD MATHEMATICAL INVARIANT:
        // Compare output strictly against the EXACT same `reclaimableOriginalBytes` denominator
        // used for adaptive step-down, netSavedBytes, diagnostics, and UI error strings.
        if reclaimableOriginalBytes > 0
            && !CompressionPlanner.meetsMinimumSavings(
                reclaimableOriginalBytes: reclaimableOriginalBytes,
                outputBytes: compressedBytes,
                minFraction: CompressionPlanner.photoMinimumSavingsFraction
            )
        {
            let reason = CompressionSkipReason.outputWithinThreshold(thresholdPercent: 8).runnerLabel
            let usedQ = Int((encodeOutput.usedQuality * 100.0).rounded())
            let passes = encodeOutput.passCount
            let origStr = ByteSizeFormatter.format(reclaimableOriginalBytes)
            let outStr = ByteSizeFormatter.format(compressedBytes)
            let bpm = encodeOutput.sourceBytesPerMP
            Task.detached(priority: .utility) {
                await BatchDiagnosticsLogger.shared.log(
                    category: "PhotoSkip",
                    "Post-encode skip: \(specs.formatLabel) \(encodeOutput.width)x\(encodeOutput.height) (\(Int(bpm / 1000))KB/MP) passes=\(passes) finalQ=\(usedQ)% (\(origStr) -> \(outStr)) reason=\(reason)"
                )
            }
            return .skipped(
                reason: reason,
                originalBytes: reclaimableOriginalBytes,
                attemptedBytes: compressedBytes
            )
        }

        onProgress(.savingToLibrary)

        var modifiableAlbumIDs = PhotoAlbumPreserver.modifiableAlbumIdentifiers(
            containing: phAsset,
            includeExistingUserAlbums: settings.preserveExistingUserAlbums,
            extraAlbumID: targetAlbumID
        )

        if specs.isScreenshot && settings.autoAlbumShrunkScreenshots {
            if let autoAlbumID = await PhotoAlbumPreserver.findOrCreateUserAlbum(named: "Shrunk Screenshots"),
               !modifiableAlbumIDs.contains(autoAlbumID)
            {
                modifiableAlbumIDs.append(autoAlbumID)
            }
        }

        let createdAssetID = try await PhotoAlbumPreserver.saveMediaToLibrary(
            fileURL: tempOutputURL,
            resourceType: .photo,
            originalCreationDate: phAsset.creationDate,
            originalLocation: phAsset.location,
            originalIsFavorite: phAsset.isFavorite,
            modifiableAlbumIDs: modifiableAlbumIDs
        )

        return .saved(
            originalBytes: max(reclaimableOriginalBytes, compressedBytes),
            compressedBytes: compressedBytes,
            outputWidth: encodeOutput.width,
            outputHeight: encodeOutput.height,
            createdAssetID: createdAssetID
        )
    }

    // MARK: - Live Photo Compression Keeping Motion (HEIC Still + HEVC Paired Video)

    private static func compressAndSaveLivePhotoKeepingMotion(
        phAsset: PHAsset,
        specs: PhotoSourceSpecs,
        settings: CompressionSettings,
        quality: Double,
        maxLongEdge: Int?,
        targetAlbumID: String?,
        encodePriority: TaskPriority,
        cancellation: CompressionCancellationHandle,
        onProgress: @escaping @Sendable (PhotoCompressionProgress) -> Void
    ) async throws -> PhotoCompressionResult {
        let resources = PHAssetResource.assetResources(for: phAsset)
        guard let pairedVideoResource = resources.first(where: { $0.type == .fullSizePairedVideo })
            ?? resources.first(where: { $0.type == .pairedVideo })
        else {
            let reason = "Live Photo (No Paired Video)"
            Task.detached(priority: .utility) {
                await BatchDiagnosticsLogger.shared.log(category: "PhotoSkip", "Live Photo missing pairedVideo resource; skipped safely.")
            }
            return .skipped(reason: reason, originalBytes: specs.fileSizeBytes, attemptedBytes: nil)
        }

        let estimatedLongEdge = max(specs.pixelWidth, specs.pixelHeight)
        let willDownscale = (maxLongEdge != nil && estimatedLongEdge > maxLongEdge!)
        if !specs.isRAW && !willDownscale && specs.fileSizeBytes > 0 && specs.fileSizeBytes <= 1_800_000 {
            let reason = CompressionSkipReason.alreadyLean(detail: "Compact Live Photo").runnerLabel
            return .skipped(reason: reason, originalBytes: specs.fileSizeBytes, attemptedBytes: nil)
        }

        let srcPairedVideoURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("swipeclean_live_src_\(UUID().uuidString).mov")
        let outPhotoURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("swipeclean_live_photo_\(UUID().uuidString).heic")
        let outPairedVideoURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("swipeclean_live_vid_\(UUID().uuidString).mov")
        defer {
            try? FileManager.default.removeItem(at: srcPairedVideoURL)
            try? FileManager.default.removeItem(at: outPhotoURL)
            try? FileManager.default.removeItem(at: outPairedVideoURL)
        }

        // 1. Fetch still photo data (0..50% cloud progress)
        let fetchedStill = try await requestFullImageData(
            for: phAsset,
            inactivityTimeoutSeconds: 60,
            maxWallTimeoutSeconds: 120,
            cancellation: cancellation,
            onCloudProgress: { p in onProgress(.downloadingFromCloud(p * 0.5)) }
        )
        cancellation.clearPhotoRequestID()
        if cancellation.isCancelled { throw CancellationError() }

        // 2. Export paired video `.mov` resource (50..100% cloud progress)
        try await exportAssetResourceToFile(
            resource: pairedVideoResource,
            destinationURL: srcPairedVideoURL,
            cancellation: cancellation,
            onProgress: { p in onProgress(.downloadingFromCloud(0.5 + p * 0.5)) }
        )
        cancellation.clearResourceRequestID()
        if cancellation.isCancelled { throw CancellationError() }

        let srcStillBytes = Int64(fetchedStill.data.count)
        let srcVideoBytes = Int64((try? srcPairedVideoURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        let reclaimableOriginalBytes = max(specs.fileSizeBytes, srcStillBytes + srcVideoBytes)

        onProgress(.encoding)

        let contentIdentifier = UUID().uuidString
        let fetchedIsRAW = specs.isRAW || (fetchedStill.dataUTI.flatMap { UTType($0)?.conforms(to: .rawImage) } == true)

        // 3. Compress still HEIC preserving MakerApple["17"] == contentIdentifier
        // Compare still pass-1 against `srcStillBytes` (the still portion being replaced inside the Live bundle)
        let stillOutput = try await Task.detached(priority: encodePriority) { () throws -> AdaptivePhotoEncodeOutput in
            try encodeDataToHEICAdaptive(
                imageData: fetchedStill.data,
                dataUTI: fetchedStill.dataUTI,
                isRAW: fetchedIsRAW,
                reclaimableOriginalBytes: max(srcStillBytes, specs.stillResourceBytes),
                quality: quality,
                maxLongEdge: maxLongEdge,
                livePhotoContentIdentifier: contentIdentifier,
                outputURL: outPhotoURL
            )
        }.value

        if cancellation.isCancelled { throw CancellationError() }

        // 4. Re-encode paired `.mov` with HEVC + matching QuickTime content identifier + still-image-time
        let videoQoS: DispatchQoS = (encodePriority == .userInitiated) ? .userInitiated : .utility
        let targetLiveVideoBps: Int = {
            switch settings.videoProfile {
            case .ultraSharp: return 3_400_000
            case .balancedOLED, .custom: return 2_800_000
            case .maxSavings: return 2_200_000
            }
        }()
        let compressedVideoBytes = try await VideoCompressorService.transcodeLivePhotoPairedVideo(
            sourceVideoURL: srcPairedVideoURL,
            outputURL: outPairedVideoURL,
            contentIdentifier: contentIdentifier,
            targetBitrateBps: targetLiveVideoBps,
            audioBitrateBps: settings.effectiveAudioBitrateBps,
            transcodeQoS: videoQoS,
            cancellation: cancellation
        )

        if cancellation.isCancelled { throw CancellationError() }

        // 5. MANDATORY SAFETY GATE: verify BOTH still `"17"` and paired `.mov` Content ID + still-image-time match!
        let stillVerified = verifyLivePhotoStillMetadata(photoURL: outPhotoURL, expectedContentIdentifier: contentIdentifier)
        let videoVerified = await VideoCompressorService.verifyLivePhotoVideoMetadata(
            videoURL: outPairedVideoURL,
            expectedContentIdentifier: contentIdentifier
        )
        guard stillVerified && videoVerified else {
            let reason = "Live Photo (Protected — metadata check)"
            Task.detached(priority: .utility) {
                await BatchDiagnosticsLogger.shared.log(
                    category: "PhotoSkip",
                    "Live Photo metadata verification failed (stillOK=\(stillVerified), videoOK=\(videoVerified)); skipped safely without stripping motion."
                )
            }
            return .skipped(reason: reason, originalBytes: reclaimableOriginalBytes, attemptedBytes: nil)
        }

        let totalCompressedBytes = stillOutput.bytes + compressedVideoBytes
        if reclaimableOriginalBytes > 0
            && !CompressionPlanner.meetsMinimumSavings(
                reclaimableOriginalBytes: reclaimableOriginalBytes,
                outputBytes: totalCompressedBytes,
                minFraction: CompressionPlanner.photoMinimumSavingsFraction
            )
        {
            let reason = CompressionSkipReason.outputWithinThreshold(thresholdPercent: 8).runnerLabel
            let origStr = ByteSizeFormatter.format(reclaimableOriginalBytes)
            let outStr = ByteSizeFormatter.format(totalCompressedBytes)
            Task.detached(priority: .utility) {
                await BatchDiagnosticsLogger.shared.log(
                    category: "PhotoSkip",
                    "Live Photo post-encode skip: (\(origStr) -> \(outStr), still=\(ByteSizeFormatter.format(stillOutput.bytes)) vid=\(ByteSizeFormatter.format(compressedVideoBytes))) reason=\(reason)"
                )
            }
            return .skipped(
                reason: reason,
                originalBytes: reclaimableOriginalBytes,
                attemptedBytes: totalCompressedBytes
            )
        }

        onProgress(.savingToLibrary)

        let modifiableAlbumIDs = PhotoAlbumPreserver.modifiableAlbumIdentifiers(
            containing: phAsset,
            includeExistingUserAlbums: settings.preserveExistingUserAlbums,
            extraAlbumID: targetAlbumID
        )

        let createdAssetID = try await PhotoAlbumPreserver.saveLivePhotoToLibrary(
            photoURL: outPhotoURL,
            pairedVideoURL: outPairedVideoURL,
            originalCreationDate: phAsset.creationDate,
            originalLocation: phAsset.location,
            originalIsFavorite: phAsset.isFavorite,
            modifiableAlbumIDs: modifiableAlbumIDs
        )

        return .saved(
            originalBytes: max(reclaimableOriginalBytes, totalCompressedBytes),
            compressedBytes: totalCompressedBytes,
            outputWidth: stillOutput.width,
            outputHeight: stillOutput.height,
            createdAssetID: createdAssetID
        )
    }

    private static func verifyLivePhotoStillMetadata(
        photoURL: URL,
        expectedContentIdentifier: String
    ) -> Bool {
        guard let source = CGImageSourceCreateWithURL(photoURL as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
              let makerApple = props[kCGImagePropertyMakerAppleDictionary as String] as? [String: Any],
              let storedID = makerApple["17"] as? String
        else {
            return false
        }
        return storedID == expectedContentIdentifier
    }

    private static func exportAssetResourceToFile(
        resource: PHAssetResource,
        destinationURL: URL,
        inactivityTimeoutSeconds: TimeInterval = 60,
        maxWallTimeoutSeconds: TimeInterval = 150,
        cancellation: CompressionCancellationHandle,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws {
        try? FileManager.default.removeItem(at: destinationURL)
        guard FileManager.default.createFile(atPath: destinationURL.path, contents: nil) else {
            throw PhotoCompressionError.encodingFailed("Could not create temporary Live Photo video file.")
        }
        let fileHandle = try FileHandle(forWritingTo: destinationURL)
        let handleBox = SendableFileHandleBox(fileHandle)

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            struct ResourceFetchState: Sendable {
                var resumed = false
                var requestID: PHAssetResourceDataRequestID = PHInvalidAssetResourceDataRequestID
                var lastActivityDate = Date()
                var writeError: Error?
                var fileBox: SendableFileHandleBox?
            }

            let stateLock = OSAllocatedUnfairLock(initialState: ResourceFetchState(fileBox: handleBox))
            let startDate = Date()

            let finishOnce: @Sendable (Result<Void, Error>, Bool) -> Void = { result, cancelReq in
                let reqToCancel: PHAssetResourceDataRequestID? = stateLock.withLock { st in
                    if st.resumed { return nil }
                    st.resumed = true
                    if let box = st.fileBox {
                        try? box.handle.close()
                        st.fileBox = nil
                    }
                    return cancelReq ? st.requestID : PHInvalidAssetResourceDataRequestID
                }
                guard let reqToCancel else { return }
                if reqToCancel != PHInvalidAssetResourceDataRequestID {
                    PHAssetResourceManager.default().cancelDataRequest(reqToCancel)
                }
                cancellation.clearResourceRequestID()
                switch result {
                case .success: continuation.resume(returning: ())
                case .failure(let err): continuation.resume(throwing: err)
                }
            }

            let options = PHAssetResourceRequestOptions()
            options.isNetworkAccessAllowed = true
            options.progressHandler = { progress in
                stateLock.withLock { $0.lastActivityDate = Date() }
                onProgress(progress)
            }

            let watchdogTask = Task.detached(priority: .utility) {
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 5_000_000_000)
                    if Task.isCancelled { return }
                    if cancellation.isCancelled {
                        finishOnce(.failure(CancellationError()), true)
                        return
                    }
                    let snap = stateLock.withLock { ($0.resumed, $0.lastActivityDate) }
                    if snap.0 { return }
                    let now = Date()
                    if now.timeIntervalSince(snap.1) >= inactivityTimeoutSeconds
                        || now.timeIntervalSince(startDate) >= maxWallTimeoutSeconds
                    {
                        finishOnce(.failure(PhotoCompressionError.iCloudDownloadTimedOut), true)
                        return
                    }
                }
            }

            let reqID = PHAssetResourceManager.default().requestData(
                for: resource,
                options: options,
                dataReceivedHandler: { chunk in
                    let immediateWriteError: Error? = stateLock.withLock { st in
                        st.lastActivityDate = Date()
                        guard !st.resumed, st.writeError == nil, let box = st.fileBox else { return nil }
                        do {
                            try box.handle.write(contentsOf: chunk)
                            return nil
                        } catch {
                            st.writeError = error
                            return error
                        }
                    }
                    if let immediateWriteError {
                        watchdogTask.cancel()
                        finishOnce(.failure(immediateWriteError), true)
                    }
                },
                completionHandler: { error in
                    watchdogTask.cancel()
                    if cancellation.isCancelled {
                        finishOnce(.failure(CancellationError()), false)
                        return
                    }
                    let recordedWriteErr = stateLock.withLock { $0.writeError }
                    if let recordedWriteErr {
                        finishOnce(.failure(recordedWriteErr), false)
                        return
                    }
                    if let error {
                        finishOnce(.failure(error), false)
                        return
                    }
                    finishOnce(.success(()), false)
                }
            )

            stateLock.withLock { $0.requestID = reqID }
            cancellation.setResourceRequestID(reqID)
        }
    }

    // MARK: - Private Adaptive ImageIO + CIRAWFilter Pipeline

    private struct AdaptivePhotoEncodeOutput: Sendable {
        let bytes: Int64
        let width: Int
        let height: Int
        let usedQuality: Double
        let passCount: Int
        let sourceBytesPerMP: Double
    }

    /// Encodes an image to Display-P3 HEIC with up to 2 fast in-memory adaptive quality step-downs
    /// whenever a bloated native-resolution photo (`> 160 KB/MP`) saves `< 12%` of `reclaimableOriginalBytes`
    /// on Pass 1. If Pass 1 already saves `>= 12%` of `reclaimableOriginalBytes`, accepts Pass 1 immediately
    /// without degrading quality further!
    /// Preserves Display P3 color profile, EXIF, GPS, orientation, HDR gain map, and optional Live Photo `"17"` ID.
    private static func encodeDataToHEICAdaptive(
        imageData: Data,
        dataUTI: String?,
        isRAW: Bool,
        reclaimableOriginalBytes: Int64,
        quality: Double,
        maxLongEdge: Int?,
        livePhotoContentIdentifier: String?,
        outputURL: URL
    ) throws -> AdaptivePhotoEncodeOutput {
        let sourceStillBytes = Int64(imageData.count)
        let denominatorBytes = max(reclaimableOriginalBytes, sourceStillBytes)

        var srcWidth = 0
        var srcHeight = 0
        if let source = CGImageSourceCreateWithData(imageData as CFData, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]
        {
            srcWidth = (props[kCGImagePropertyPixelWidth as String] as? NSNumber)?.intValue ?? 0
            srcHeight = (props[kCGImagePropertyPixelHeight as String] as? NSNumber)?.intValue ?? 0
        }

        let megapixels = (srcWidth > 0 && srcHeight > 0)
            ? max(0.3, Double(srcWidth * srcHeight) / 1_000_000.0)
            : 0
        let sourceBytesPerMP = (megapixels > 0 && denominatorBytes > 0)
            ? (Double(denominatorBytes) / megapixels)
            : 0

        // Pass 1: Requested preset/custom quality
        var best = try encodeSinglePassHEICToMemory(
            imageData: imageData,
            dataUTI: dataUTI,
            isRAW: isRAW,
            quality: quality,
            maxLongEdge: maxLongEdge,
            livePhotoContentIdentifier: livePhotoContentIdentifier
        )
        var bestQuality = quality
        var passCount = 1

        // Adaptive step-down ONLY when Pass 1 did NOT already save >= 12% of `reclaimableOriginalBytes`!
        if !isRAW
            && denominatorBytes > 0
            && sourceBytesPerMP > CompressionPlanner.photoAdaptiveBloatBytesPerMP
        {
            var currentSavings = 1.0 - (Double(best.data.count) / Double(denominatorBytes))

            if currentSavings < 0.12 {
                let step1Quality = max(0.68, quality - 0.10)
                if step1Quality < quality - 0.015 {
                    if let candidate = try? encodeSinglePassHEICToMemory(
                        imageData: imageData,
                        dataUTI: dataUTI,
                        isRAW: isRAW,
                        quality: step1Quality,
                        maxLongEdge: maxLongEdge,
                        livePhotoContentIdentifier: livePhotoContentIdentifier
                    ) {
                        passCount += 1
                        if candidate.data.count < best.data.count {
                            best = candidate
                            bestQuality = step1Quality
                            currentSavings = 1.0 - (Double(best.data.count) / Double(denominatorBytes))
                        }
                    }
                }
            }

            let bestOutputBPM = megapixels > 0 ? (Double(best.data.count) / megapixels) : 0
            if currentSavings < 0.12 && bestOutputBPM > 150_000.0 {
                let step2Quality = max(0.60, quality - 0.18)
                if step2Quality < bestQuality - 0.015 {
                    if let candidate = try? encodeSinglePassHEICToMemory(
                        imageData: imageData,
                        dataUTI: dataUTI,
                        isRAW: isRAW,
                        quality: step2Quality,
                        maxLongEdge: maxLongEdge,
                        livePhotoContentIdentifier: livePhotoContentIdentifier
                    ) {
                        passCount += 1
                        if candidate.data.count < best.data.count {
                            best = candidate
                            bestQuality = step2Quality
                        }
                    }
                }
            }
        }

        try best.data.write(to: outputURL, options: [.atomic])
        return AdaptivePhotoEncodeOutput(
            bytes: Int64(best.data.count),
            width: best.width,
            height: best.height,
            usedQuality: bestQuality,
            passCount: passCount,
            sourceBytesPerMP: sourceBytesPerMP
        )
    }

    private static func encodeSinglePassHEICToMemory(
        imageData: Data,
        dataUTI: String?,
        isRAW: Bool,
        quality: Double,
        maxLongEdge: Int?,
        livePhotoContentIdentifier: String?
    ) throws -> (data: Data, width: Int, height: Int) {
        // For Apple ProRAW / DNG, render via CIRAWFilter in Display P3 first so tone-mapping and full
        // sensor resolution are preserved (avoiding low-res embedded DNG preview extraction in ImageIO).
        if isRAW {
            if let rawResult = try? encodeWithCoreImage(
                imageData: imageData,
                dataUTI: dataUTI,
                isRAW: true,
                quality: quality,
                maxLongEdge: maxLongEdge,
                livePhotoContentIdentifier: livePhotoContentIdentifier
            ) {
                return rawResult
            }
        }

        if let primaryResult = encodeWithImageIO(
            imageData: imageData,
            quality: quality,
            maxLongEdge: maxLongEdge,
            livePhotoContentIdentifier: livePhotoContentIdentifier
        ) {
            return primaryResult
        }

        return try encodeWithCoreImage(
            imageData: imageData,
            dataUTI: dataUTI,
            isRAW: isRAW,
            quality: quality,
            maxLongEdge: maxLongEdge,
            livePhotoContentIdentifier: livePhotoContentIdentifier
        )
    }

    private static func encodeWithImageIO(
        imageData: Data,
        quality: Double,
        maxLongEdge: Int?,
        livePhotoContentIdentifier: String?
    ) -> (data: Data, width: Int, height: Int)? {
        var primaryData: Data?
        var outputWidth = 0
        var outputHeight = 0

        autoreleasepool {
            guard let source = CGImageSourceCreateWithData(imageData as CFData, nil) else { return }

            let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]
            let srcWidth = (props?[kCGImagePropertyPixelWidth as String] as? NSNumber)?.intValue ?? 0
            let srcHeight = (props?[kCGImagePropertyPixelHeight as String] as? NSNumber)?.intValue ?? 0
            let sourceLongEdge = max(srcWidth, srcHeight)

            // Strict NO-UPSCALE math
            let targetLongEdge: Int
            let shouldDownscale: Bool
            if let cap = maxLongEdge, sourceLongEdge > cap {
                targetLongEdge = cap
                shouldDownscale = true
            } else {
                targetLongEdge = sourceLongEdge
                shouldDownscale = false
            }

            let mutableData = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(
                mutableData as CFMutableData,
                UTType.heic.identifier as CFString,
                1,
                nil
            ) else { return }

            var options: [String: Any] = [
                kCGImageDestinationLossyCompressionQuality as String: quality,
                kCGImageDestinationOptimizeColorForSharing as String: false,
                kCGImageDestinationPreserveGainMap as String: true
            ]
            if shouldDownscale && targetLongEdge > 0 {
                options[kCGImageDestinationImageMaxPixelSize as String] = targetLongEdge
            }
            if let liveID = livePhotoContentIdentifier {
                var makerApple = (props?[kCGImagePropertyMakerAppleDictionary as String] as? [String: Any]) ?? [:]
                makerApple["17"] = liveID
                options[kCGImagePropertyMakerAppleDictionary as String] = makerApple
            }

            CGImageDestinationAddImageFromSource(destination, source, 0, options as CFDictionary)

            if CGImageDestinationFinalize(destination), mutableData.length > 0 {
                let encoded = mutableData as Data
                primaryData = encoded
                if let outSource = CGImageSourceCreateWithData(encoded as CFData, nil),
                   let outProps = CGImageSourceCopyPropertiesAtIndex(outSource, 0, nil) as? [String: Any]
                {
                    outputWidth = (outProps[kCGImagePropertyPixelWidth as String] as? NSNumber)?.intValue ?? srcWidth
                    outputHeight = (outProps[kCGImagePropertyPixelHeight as String] as? NSNumber)?.intValue ?? srcHeight
                } else {
                    outputWidth = srcWidth
                    outputHeight = srcHeight
                }
            }
        }

        if let primaryData, !primaryData.isEmpty {
            return (primaryData, outputWidth, outputHeight)
        }
        return nil
    }

    private static func encodeWithCoreImage(
        imageData: Data,
        dataUTI: String?,
        isRAW: Bool,
        quality: Double,
        maxLongEdge: Int?,
        livePhotoContentIdentifier: String?
    ) throws -> (data: Data, width: Int, height: Int) {
        var fallbackData: Data?
        var fallbackError: Error?
        var outputWidth = 0
        var outputHeight = 0

        autoreleasepool {
            let p3 = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()

            var baseImage: CIImage?
            if isRAW, let rawFilter = CIRAWFilter(imageData: imageData, identifierHint: dataUTI) {
                baseImage = rawFilter.outputImage
            }
            if baseImage == nil {
                baseImage = CIImage(data: imageData, options: [.applyOrientationProperty: true])
            }

            guard var ciImage = baseImage else {
                fallbackError = PhotoCompressionError.encodingFailed("Could not decode image stream.")
                return
            }

            if let source = CGImageSourceCreateWithData(imageData as CFData, nil),
               var sourceProps = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]
            {
                sourceProps.removeValue(forKey: kCGImagePropertyOrientation as String)
                if var tiff = sourceProps[kCGImagePropertyTIFFDictionary as String] as? [String: Any] {
                    tiff.removeValue(forKey: kCGImagePropertyTIFFOrientation as String)
                    sourceProps[kCGImagePropertyTIFFDictionary as String] = tiff
                }
                if let liveID = livePhotoContentIdentifier {
                    var makerApple = (sourceProps[kCGImagePropertyMakerAppleDictionary as String] as? [String: Any]) ?? [:]
                    makerApple["17"] = liveID
                    sourceProps[kCGImagePropertyMakerAppleDictionary as String] = makerApple
                }
                ciImage = ciImage.settingProperties(sourceProps)
            } else if let liveID = livePhotoContentIdentifier {
                ciImage = ciImage.settingProperties([
                    kCGImagePropertyMakerAppleDictionary as String: ["17": liveID]
                ])
            }

            let extent = ciImage.extent
            let srcLongEdge = max(extent.width, extent.height)
            if let cap = maxLongEdge, srcLongEdge > CGFloat(cap), srcLongEdge > 0 {
                let scale = CGFloat(cap) / srcLongEdge
                let lanczos = CIFilter.lanczosScaleTransform()
                lanczos.inputImage = ciImage
                lanczos.scale = Float(scale)
                lanczos.aspectRatio = 1.0
                ciImage = lanczos.outputImage ?? ciImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            }

            let qualityOptionKey = CIImageRepresentationOption(
                rawValue: kCGImageDestinationLossyCompressionQuality as String
            )
            guard let encoded = ciContextHolder.context.heifRepresentation(
                of: ciImage,
                format: .RGBA8,
                colorSpace: p3,
                options: [qualityOptionKey: quality]
            ), !encoded.isEmpty else {
                fallbackError = PhotoCompressionError.encodingFailed("HEIC encoder produced an empty output.")
                return
            }

            fallbackData = encoded
            outputWidth = max(1, Int(ciImage.extent.width.rounded()))
            outputHeight = max(1, Int(ciImage.extent.height.rounded()))
        }

        if let fallbackError { throw fallbackError }
        guard let fallbackData, !fallbackData.isEmpty else {
            throw PhotoCompressionError.encodingFailed("HEIC encoder produced an empty output.")
        }
        return (fallbackData, outputWidth, outputHeight)
    }

    private static func requestFullImageData(
        for phAsset: PHAsset,
        inactivityTimeoutSeconds: TimeInterval = 60,
        maxWallTimeoutSeconds: TimeInterval = 120,
        cancellation: CompressionCancellationHandle,
        onCloudProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> (data: Data, dataUTI: String?) {
        try await withCheckedThrowingContinuation { continuation in
            struct ImageFetchState {
                var resumed = false
                var requestID: PHImageRequestID = PHInvalidImageRequestID
                var lastActivityDate = Date()
            }

            let stateLock = OSAllocatedUnfairLock(initialState: ImageFetchState())
            let startDate = Date()

            let finishOnce: @Sendable (Result<(data: Data, dataUTI: String?), Error>, Bool) -> Void = { result, cancelRequest in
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
                case .success(let payload):
                    continuation.resume(returning: payload)
                case .failure(let err):
                    continuation.resume(throwing: err)
                }
            }

            let options = PHImageRequestOptions()
            options.isNetworkAccessAllowed = true
            options.deliveryMode = .highQualityFormat
            options.version = .current
            options.isSynchronous = false
            options.progressHandler = { progress, error, _, _ in
                guard error == nil else { return }
                stateLock.withLock { $0.lastActivityDate = Date() }
                onCloudProgress(progress)
            }

            let watchdogTask = Task.detached(priority: .utility) {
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
                    if now.timeIntervalSince(snapshot.1) >= inactivityTimeoutSeconds
                        || now.timeIntervalSince(startDate) >= maxWallTimeoutSeconds
                    {
                        finishOnce(.failure(PhotoCompressionError.iCloudDownloadTimedOut), true)
                        return
                    }
                }
            }

            let requestID = PHImageManager.default().requestImageDataAndOrientation(
                for: phAsset,
                options: options
            ) { data, dataUTI, _, info in
                watchdogTask.cancel()
                let isCancelled = (info?[PHImageCancelledKey] as? Bool) ?? false
                if isCancelled || cancellation.isCancelled {
                    finishOnce(.failure(CancellationError()), false)
                    return
                }
                if let error = info?[PHImageErrorKey] as? Error {
                    finishOnce(.failure(error), false)
                    return
                }
                guard let data, !data.isEmpty else {
                    finishOnce(.failure(PhotoCompressionError.unavailableImageData), false)
                    return
                }
                finishOnce(.success((data, dataUTI)), false)
            }

            stateLock.withLock { $0.requestID = requestID }
            cancellation.setPhotoRequestID(requestID)
        }
    }
}
