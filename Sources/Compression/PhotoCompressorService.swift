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
    let formatLabel: String
    let isRAW: Bool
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
            return "Unable to load full-resolution photo data from Photos or iCloud."
        case .iCloudDownloadTimedOut:
            return "iCloud photo download timed out — skipped so the batch keeps moving."
        case .encodingFailed(let detail):
            return "Photo HEIC compression failed: \(detail)"
        }
    }
}

private struct SendablePhotoBox: @unchecked Sendable {
    let asset: PHAsset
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

/// High-speed native `ImageIO` + `CIRAWFilter` Display-P3 HEIC compressor supporting
/// Apple ProRAW (`.dng`), third-party RAW, PNG, JPEG, Screenshots, and oversized HEIC.
/// Runs strictly inside `autoreleasepool` and honors `CompressionSettings` + Auto-Album organization.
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
            var formatLabel = "Photo"

            for resource in resources {
                let uti = resource.uniformTypeIdentifier
                let ext = (resource.originalFilename as NSString).pathExtension.lowercased()
                let conformsToRAW = UTType(uti)?.conforms(to: .rawImage) == true
                if conformsToRAW || ext == "dng" || ext == "raw" || ext == "cr2" || ext == "cr3" || ext == "nef" || ext == "arw" || ext == "raf" {
                    isRAW = true
                    formatLabel = (ext == "dng") ? "ProRAW / DNG" : "RAW"
                    break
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
                        formatLabel = "PNG"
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

            let bytes = (knownByteSize ?? 0) > 0 ? (knownByteSize ?? 0) : LibraryIndexEngine.computeAssetByteSize(phAsset)

            return PhotoSourceSpecs(
                pixelWidth: phAsset.pixelWidth,
                pixelHeight: phAsset.pixelHeight,
                fileSizeBytes: bytes,
                formatLabel: formatLabel,
                isRAW: isRAW,
                isLivePhoto: phAsset.mediaSubtypes.contains(.photoLive),
                isAlreadyHEIC: isHEIC,
                isScreenshot: phAsset.mediaSubtypes.contains(.photoScreenshot)
            )
        }.value
    }

    /// Compresses and saves a photo using `CompressionSettings` (presets OR custom quality & long-edge cap).
    static func compressAndSave(
        phAsset: PHAsset,
        settings: CompressionSettings,
        overridePreset: PhotoShrinkPreset? = nil,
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

        let allowLive = overrideIncludeLivePhotos ?? settings.includeLivePhotos
        if phAsset.mediaSubtypes.contains(.photoLive) && !allowLive {
            return .skipped(reason: "Live Photo", originalBytes: knownOriginalBytes, attemptedBytes: nil)
        }

        let quality = overridePreset?.quality ?? settings.effectivePhotoQuality
        let maxLongEdge = overridePreset != nil ? overridePreset?.maxLongEdge : settings.effectivePhotoMaxLongEdge
        let leanThreshold = overridePreset?.leanHEICThresholdBytes ?? settings.effectivePhotoLeanThresholdBytes

        let specs = await inspectSpecs(for: phAsset, knownByteSize: knownOriginalBytes)
        if cancellation.isCancelled { throw CancellationError() }

        let estimatedLongEdge = max(specs.pixelWidth, specs.pixelHeight)
        let willDownscaleEstimated: Bool = {
            guard let cap = maxLongEdge, estimatedLongEdge > 0 else { return false }
            return estimatedLongEdge > cap
        }()

        // 0-second fast pre-encode skip for already-lean non-RAW HEIC
        if !specs.isRAW
            && specs.isAlreadyHEIC
            && !willDownscaleEstimated
            && specs.fileSizeBytes > 0
            && specs.fileSizeBytes <= leanThreshold
        {
            return .skipped(reason: "Already Lean (HEIC)", originalBytes: specs.fileSizeBytes, attemptedBytes: nil)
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
        let rawOriginalBytes = specs.fileSizeBytes > 0 ? specs.fileSizeBytes : Int64(imageData.count)
        let effectiveOriginalBytes = max(rawOriginalBytes, Int64(imageData.count))

        let fetchedIsRAW = specs.isRAW || (dataUTI.flatMap { UTType($0)?.conforms(to: .rawImage) } == true)
        let fetchedIsHEIC: Bool = {
            if let dataUTI, let ut = UTType(dataUTI) { return ut.conforms(to: .heic) || ut.conforms(to: .heif) }
            return specs.isAlreadyHEIC
        }()

        if !fetchedIsRAW
            && fetchedIsHEIC
            && !willDownscaleEstimated
            && effectiveOriginalBytes > 0
            && effectiveOriginalBytes <= leanThreshold
        {
            return .skipped(reason: "Already Lean (HEIC)", originalBytes: effectiveOriginalBytes, attemptedBytes: nil)
        }

        onProgress(.encoding)

        let tempOutputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("swipeclean_heic_\(UUID().uuidString).heic")
        defer { try? FileManager.default.removeItem(at: tempOutputURL) }

        let encodeOutput = try await Task.detached(priority: encodePriority) { () throws -> (bytes: Int64, width: Int, height: Int) in
            try encodeDataToHEIC(
                imageData: imageData,
                dataUTI: dataUTI,
                isRAW: fetchedIsRAW,
                quality: quality,
                maxLongEdge: maxLongEdge,
                outputURL: tempOutputURL
            )
        }.value

        if cancellation.isCancelled { throw CancellationError() }

        let compressedBytes = encodeOutput.bytes
        guard compressedBytes > 0 else {
            throw PhotoCompressionError.encodingFailed("Output HEIC file was empty.")
        }

        // Minimum 10% savings guard
        if effectiveOriginalBytes > 0 {
            let maxAcceptableBytes = Double(effectiveOriginalBytes) * 0.90
            if Double(compressedBytes) >= maxAcceptableBytes {
                return .skipped(
                    reason: "Already Optimal",
                    originalBytes: effectiveOriginalBytes,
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
            originalBytes: effectiveOriginalBytes,
            compressedBytes: compressedBytes,
            outputWidth: encodeOutput.width,
            outputHeight: encodeOutput.height,
            createdAssetID: createdAssetID
        )
    }

    // MARK: - Private ImageIO + CIRAWFilter Pipeline

    private static func encodeDataToHEIC(
        imageData: Data,
        dataUTI: String?,
        isRAW: Bool,
        quality: Double,
        maxLongEdge: Int?,
        outputURL: URL
    ) throws -> (bytes: Int64, width: Int, height: Int) {
        var primarySucceeded = false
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

            guard let destination = CGImageDestinationCreateWithURL(
                outputURL as CFURL,
                UTType.heic.identifier as CFString,
                1,
                nil
            ) else { return }

            var options: [String: Any] = [
                kCGImageDestinationLossyCompressionQuality as String: quality,
                kCGImageDestinationOptimizeColorForSharing as String: false
            ]
            if shouldDownscale && targetLongEdge > 0 {
                options[kCGImageDestinationImageMaxPixelSize as String] = targetLongEdge
            }

            CGImageDestinationAddImageFromSource(destination, source, 0, options as CFDictionary)

            if CGImageDestinationFinalize(destination),
               let fileSize = (try? outputURL.resourceValues(forKeys: [.fileSizeKey]).fileSize),
               fileSize > 0
            {
                primarySucceeded = true
                if let outSource = CGImageSourceCreateWithURL(outputURL as CFURL, nil),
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

        if primarySucceeded {
            let values = try outputURL.resourceValues(forKeys: [.fileSizeKey])
            return (Int64(values.fileSize ?? 0), outputWidth, outputHeight)
        }

        try? FileManager.default.removeItem(at: outputURL)

        var fallbackError: Error?
        autoreleasepool {
            do {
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
                    ciImage = ciImage.settingProperties(sourceProps)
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
                try ciContextHolder.context.writeHEIFRepresentation(
                    of: ciImage,
                    to: outputURL,
                    format: .RGBA8,
                    colorSpace: p3,
                    options: [qualityOptionKey: quality]
                )

                outputWidth = max(1, Int(ciImage.extent.width.rounded()))
                outputHeight = max(1, Int(ciImage.extent.height.rounded()))
            } catch {
                fallbackError = error
            }
        }

        if let fallbackError { throw fallbackError }

        let values = try outputURL.resourceValues(forKeys: [.fileSizeKey])
        let size = Int64(values.fileSize ?? 0)
        guard size > 0 else {
            throw PhotoCompressionError.encodingFailed("HEIC encoder produced an empty output.")
        }
        return (size, outputWidth, outputHeight)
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
                        finishOnce(.failure(CancellationError()), cancelRequest: true)
                        return
                    }
                    let snapshot = stateLock.withLock { ($0.resumed, $0.lastActivityDate) }
                    if snapshot.0 { return }
                    let now = Date()
                    if now.timeIntervalSince(snapshot.1) >= inactivityTimeoutSeconds
                        || now.timeIntervalSince(startDate) >= maxWallTimeoutSeconds
                    {
                        finishOnce(.failure(PhotoCompressionError.iCloudDownloadTimedOut), cancelRequest: true)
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
                    finishOnce(.failure(CancellationError()), cancelRequest: false)
                    return
                }
                if let error = info?[PHImageErrorKey] as? Error {
                    finishOnce(.failure(error), cancelRequest: false)
                    return
                }
                guard let data, !data.isEmpty else {
                    finishOnce(.failure(PhotoCompressionError.unavailableImageData), cancelRequest: false)
                    return
                }
                finishOnce(.success((data, dataUTI)), cancelRequest: false)
            }

            stateLock.withLock { $0.requestID = requestID }
            cancellation.setPhotoRequestID(requestID)
        }
    }
}
