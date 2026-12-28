import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import ImageIO
import Photos
import UniformTypeIdentifiers
import os

/// Smart Cap HEIC presets for Photo & ProRAW compression — strictly NEVER upscales any image.
enum PhotoShrinkPreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case visualMatch
    case balanced12MP
    case spaceSaver2_5K

    var id: String { rawValue }

    var title: String {
        switch self {
        case .visualMatch:
            return "Visual Match (Keep Full Res)"
        case .balanced12MP:
            return "Balanced (12 MP Cap)"
        case .spaceSaver2_5K:
            return "Space Saver (2.5K Cap)"
        }
    }

    var shortTitle: String {
        switch self {
        case .visualMatch:
            return "Full Res"
        case .balanced12MP:
            return "12 MP Cap"
        case .spaceSaver2_5K:
            return "2.5K Cap"
        }
    }

    var subtitle: String {
        switch self {
        case .visualMatch:
            return "Best for ProRAW (65 MB → ~5 MB) • Full resolution • Display P3"
        case .balanced12MP:
            return "48 MP → 12 MP • ≤12 MP stays native • Sharp on OLED"
        case .spaceSaver2_5K:
            return "Best for Pinterest, screenshots & memes • Ultra compact"
        }
    }

    /// Maximum output long edge in pixels, or `nil` to keep native resolution.
    var maxLongEdge: Int? {
        switch self {
        case .visualMatch:
            return nil
        case .balanced12MP:
            return 4032
        case .spaceSaver2_5K:
            return 2560
        }
    }

    var quality: Double {
        switch self {
        case .visualMatch:
            return 0.85
        case .balanced12MP:
            return 0.82
        case .spaceSaver2_5K:
            return 0.75
        }
    }

    /// Fast-skip byte threshold for non-RAW HEIC images that are not being downscaled.
    var leanHEICThresholdBytes: Int64 {
        switch self {
        case .visualMatch:
            return 1_200_000
        case .balanced12MP:
            return 900_000
        case .spaceSaver2_5K:
            return 450_000
        }
    }
}

/// Source photo metadata shown in the single-photo Shrink sheet.
struct PhotoSourceSpecs: Sendable {
    let pixelWidth: Int
    let pixelHeight: Int
    let fileSizeBytes: Int64
    let formatLabel: String
    let isRAW: Bool
    let isLivePhoto: Bool
    let isAlreadyHEIC: Bool

    var longEdge: Int {
        max(pixelWidth, pixelHeight)
    }

    var summaryLine: String {
        var parts: [String] = []
        if pixelWidth > 0 && pixelHeight > 0 {
            parts.append("\(pixelWidth)×\(pixelHeight)")
        }
        parts.append(formatLabel)
        if fileSizeBytes > 0 {
            parts.append(ByteSizeFormatter.format(fileSizeBytes))
        } else {
            parts.append("iCloud")
        }
        return parts.joined(separator: " • ")
    }
}

/// Progress phase emitted during iCloud fetch, ImageIO/CoreImage HEIC encoding, and library save.
enum PhotoCompressionProgress: Sendable {
    case downloadingFromCloud(Double)
    case encoding
    case savingToLibrary
}

/// Final outcome after fast screening or hardware HEIC encoding + 10% minimum savings guard.
enum PhotoCompressionResult: Sendable {
    case saved(
        originalBytes: Int64,
        compressedBytes: Int64,
        outputWidth: Int,
        outputHeight: Int
    )
    case skipped(
        reason: String,
        originalBytes: Int64,
        attemptedBytes: Int64?
    )
}

enum PhotoCompressionError: LocalizedError, Sendable {
    case unavailableImageData
    case encodingFailed(String)

    var errorDescription: String? {
        switch self {
        case .unavailableImageData:
            return "Unable to load full-resolution photo data from Photos or iCloud."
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

/// High-speed native `ImageIO` + `CoreImage` hardware HEIC compressor supporting
/// Apple ProRAW (`.dng`), third-party RAW, PNG, JPEG, and oversized HEIC.
///
/// Wraps every encode pass inside `autoreleasepool` so sequential 48MP ProRAW batch runs
/// never spike RAM or trigger iOS Jetsam terminations.
enum PhotoCompressorService {
    private static let ciContextHolder = SendableCIContextHolder()

    // MARK: - Format & RAW Detection

    /// Detects Apple ProRAW (`.dng`) and third-party camera RAW assets via resource UTIs and extensions.
    static func isRAWAsset(_ asset: PHAsset) -> Bool {
        guard asset.mediaType == .image else { return false }
        let resources = PHAssetResource.assetResources(for: asset)
        for resource in resources {
            if let utType = UTType(resource.uniformTypeIdentifier), utType.conforms(to: .rawImage) {
                return true
            }
            let ext = (resource.originalFilename as NSString).pathExtension.lowercased()
            if ext == "dng" || ext == "raw" || ext == "cr2" || ext == "cr3" || ext == "nef" || ext == "arw" || ext == "raf" {
                return true
            }
        }
        return false
    }

    /// Inspects primary resource format (`ProRAW / RAW`, `HEIC`, `JPEG`, `PNG`, etc.) without decoding pixels.
    static func inspectSpecs(
        for asset: PHAsset,
        knownByteSize: Int64?
    ) async -> PhotoSourceSpecs {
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
                if conformsToRAW
                    || ext == "dng" || ext == "raw" || ext == "cr2" || ext == "cr3" || ext == "nef" || ext == "arw" || ext == "raf"
                {
                    isRAW = true
                    formatLabel = (ext == "dng") ? "ProRAW / DNG" : "RAW"
                    break
                }
            }

            if !isRAW {
                let primary = resources.first(where: { $0.type == .fullSizePhoto })
                    ?? resources.first(where: { $0.type == .photo })
                    ?? resources.first
                if let primary {
                    let uti = primary.uniformTypeIdentifier
                    if let utType = UTType(uti) {
                        if utType.conforms(to: .heic) || utType.conforms(to: .heif) {
                            isHEIC = true
                            formatLabel = "HEIC"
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
            }

            let bytes: Int64
            if let knownByteSize, knownByteSize > 0 {
                bytes = knownByteSize
            } else {
                bytes = FileSizeCacheStore.computeAssetByteSize(phAsset)
            }

            return PhotoSourceSpecs(
                pixelWidth: phAsset.pixelWidth,
                pixelHeight: phAsset.pixelHeight,
                fileSizeBytes: bytes,
                formatLabel: formatLabel,
                isRAW: isRAW,
                isLivePhoto: phAsset.mediaSubtypes.contains(.photoLive),
                isAlreadyHEIC: isHEIC
            )
        }.value
    }

    // MARK: - Compress & Save Pipeline

    /// Hardware-encodes a photo or ProRAW asset to Display-P3 HEIC with strict no-upscale sizing,
    /// fast pre-encode skip for already-lean HEICs, Live Photo protection, 10% minimum savings guard,
    /// and atomic metadata + album preservation.
    static func compressAndSave(
        phAsset: PHAsset,
        preset: PhotoShrinkPreset,
        includeLivePhotos: Bool,
        targetAlbumID: String? = nil,
        knownOriginalBytes: Int64,
        cancellation: CompressionCancellationHandle,
        onProgress: @escaping @Sendable (PhotoCompressionProgress) -> Void
    ) async throws -> PhotoCompressionResult {
        if cancellation.isCancelled { throw CancellationError() }

        // 1. Live Photo safety protection
        if phAsset.mediaSubtypes.contains(.photoLive) && !includeLivePhotos {
            return .skipped(
                reason: "Live Photo",
                originalBytes: knownOriginalBytes,
                attemptedBytes: nil
            )
        }

        // 2. Zero-decode fast pre-encode skip when local resource metadata already confirms lean HEIC
        let specs = await inspectSpecs(for: phAsset, knownByteSize: knownOriginalBytes)
        if cancellation.isCancelled { throw CancellationError() }

        let estimatedLongEdge = max(specs.pixelWidth, specs.pixelHeight)
        let willDownscaleEstimated: Bool = {
            guard let cap = preset.maxLongEdge, estimatedLongEdge > 0 else { return false }
            return estimatedLongEdge > cap
        }()

        if !specs.isRAW
            && specs.isAlreadyHEIC
            && !willDownscaleEstimated
            && specs.fileSizeBytes > 0
            && specs.fileSizeBytes <= preset.leanHEICThresholdBytes
        {
            return .skipped(
                reason: "Already Lean (HEIC)",
                originalBytes: specs.fileSizeBytes,
                attemptedBytes: nil
            )
        }

        // 3. Fetch full-resolution photo data off the main thread (iCloud supported)
        let fetched = try await requestFullImageData(
            for: phAsset,
            cancellation: cancellation,
            onCloudProgress: { progress in
                onProgress(.downloadingFromCloud(progress))
            }
        )
        if cancellation.isCancelled { throw CancellationError() }

        let imageData = fetched.data
        let dataUTI = fetched.dataUTI
        let rawOriginalBytes = specs.fileSizeBytes > 0 ? specs.fileSizeBytes : Int64(imageData.count)
        let effectiveOriginalBytes = max(rawOriginalBytes, Int64(imageData.count))

        let fetchedIsRAW: Bool = {
            if specs.isRAW { return true }
            if let dataUTI, let ut = UTType(dataUTI), ut.conforms(to: .rawImage) { return true }
            return false
        }()
        let fetchedIsHEIC: Bool = {
            if let dataUTI, let ut = UTType(dataUTI) {
                return ut.conforms(to: .heic) || ut.conforms(to: .heif)
            }
            return specs.isAlreadyHEIC
        }()

        // Re-check fast skip now that exact downloaded UTI & byte size are known
        if !fetchedIsRAW
            && fetchedIsHEIC
            && !willDownscaleEstimated
            && effectiveOriginalBytes > 0
            && effectiveOriginalBytes <= preset.leanHEICThresholdBytes
        {
            return .skipped(
                reason: "Already Lean (HEIC)",
                originalBytes: effectiveOriginalBytes,
                attemptedBytes: nil
            )
        }

        onProgress(.encoding)

        // 4. Hardware ImageIO transcode (with CIRAWFilter/CoreImage Display P3 fallback) inside autoreleasepool
        let tempOutputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("swipeclean_heic_\(UUID().uuidString).heic")
        defer {
            try? FileManager.default.removeItem(at: tempOutputURL)
        }

        let encodeOutput = try await Task.detached(priority: .userInitiated) { () throws -> (bytes: Int64, width: Int, height: Int) in
            try encodeDataToHEIC(
                imageData: imageData,
                dataUTI: dataUTI,
                isRAW: fetchedIsRAW,
                preset: preset,
                outputURL: tempOutputURL
            )
        }.value

        if cancellation.isCancelled { throw CancellationError() }

        let compressedBytes = encodeOutput.bytes
        guard compressedBytes > 0 else {
            throw PhotoCompressionError.encodingFailed("Output HEIC file was empty.")
        }

        // 5. Minimum 10% savings guard — never save bloated or redundant copies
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

        // 6. Save atomically to Photo Library preserving creationDate, location, isFavorite, and all modifiable albums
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
            resourceType: .photo,
            originalCreationDate: originalCreationDate,
            originalLocation: originalLocation,
            originalIsFavorite: originalIsFavorite,
            modifiableAlbumIDs: modifiableAlbumIDs
        )

        return .saved(
            originalBytes: effectiveOriginalBytes,
            compressedBytes: compressedBytes,
            outputWidth: encodeOutput.width,
            outputHeight: encodeOutput.height
        )
    }

    // MARK: - Private ImageIO + CoreImage Pipeline

    /// Runs primary ImageIO transcoding (preserving EXIF, GPS, Display P3, orientation & HDR gain maps)
    /// and falls back cleanly to `CIRAWFilter` / `CIImage` + `CIContext.writeHEIFRepresentation`
    /// for exotic camera RAW formats. Always runs strictly inside `autoreleasepool`.
    private static func encodeDataToHEIC(
        imageData: Data,
        dataUTI: String?,
        isRAW: Bool,
        preset: PhotoShrinkPreset,
        outputURL: URL
    ) throws -> (bytes: Int64, width: Int, height: Int) {
        var primarySucceeded = false
        var outputWidth = 0
        var outputHeight = 0

        autoreleasepool {
            guard let source = CGImageSourceCreateWithData(imageData as CFData, nil) else {
                return
            }

            let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]
            let srcWidth = (props?[kCGImagePropertyPixelWidth as String] as? NSNumber)?.intValue ?? 0
            let srcHeight = (props?[kCGImagePropertyPixelHeight as String] as? NSNumber)?.intValue ?? 0
            let sourceLongEdge = max(srcWidth, srcHeight)

            // Strict NO-UPSCALE math: targetLongEdge = min(sourceLongEdge, maxLongEdge)
            let targetLongEdge: Int
            let shouldDownscale: Bool
            if let cap = preset.maxLongEdge, sourceLongEdge > cap {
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
            ) else {
                return
            }

            var options: [String: Any] = [
                kCGImageDestinationLossyCompressionQuality as String: preset.quality,
                kCGImageDestinationOptimizeColorForSharing as String: false
            ]
            if shouldDownscale && targetLongEdge > 0 {
                options[kCGImageDestinationImageMaxPixelSize as String] = targetLongEdge
            }

            CGImageDestinationAddImageFromSource(destination, source, 0, options as CFDictionary)

            if CGImageDestinationFinalize(destination) {
                if let fileSize = (try? outputURL.resourceValues(forKeys: [.fileSizeKey]).fileSize),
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
        }

        if primarySucceeded {
            let values = try outputURL.resourceValues(forKeys: [.fileSizeKey])
            return (Int64(values.fileSize ?? 0), outputWidth, outputHeight)
        }

        // Remove any partial primary file before attempting CoreImage RAW fallback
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

                // Preserve source EXIF/GPS metadata while stripping orientation (already applied upright).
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

                // Strict NO-UPSCALE downscale if needed
                let extent = ciImage.extent
                let srcLongEdge = max(extent.width, extent.height)
                if let cap = preset.maxLongEdge, srcLongEdge > CGFloat(cap), srcLongEdge > 0 {
                    let scale = CGFloat(cap) / srcLongEdge
                    let lanczos = CIFilter.lanczosScaleTransform()
                    lanczos.inputImage = ciImage
                    lanczos.scale = Float(scale)
                    lanczos.aspectRatio = 1.0
                    if let scaled = lanczos.outputImage {
                        ciImage = scaled
                    } else {
                        ciImage = ciImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                    }
                }

                let qualityOptionKey = CIImageRepresentationOption(
                    rawValue: kCGImageDestinationLossyCompressionQuality as String
                )
                try ciContextHolder.context.writeHEIFRepresentation(
                    of: ciImage,
                    to: outputURL,
                    format: .RGBA8,
                    colorSpace: p3,
                    options: [qualityOptionKey: preset.quality]
                )

                outputWidth = max(1, Int(ciImage.extent.width.rounded()))
                outputHeight = max(1, Int(ciImage.extent.height.rounded()))
            } catch {
                fallbackError = error
            }
        }

        if let fallbackError {
            throw fallbackError
        }

        let values = try outputURL.resourceValues(forKeys: [.fileSizeKey])
        let size = Int64(values.fileSize ?? 0)
        guard size > 0 else {
            throw PhotoCompressionError.encodingFailed("HEIC encoder produced an empty output.")
        }
        return (size, outputWidth, outputHeight)
    }

    private static func requestFullImageData(
        for phAsset: PHAsset,
        cancellation: CompressionCancellationHandle,
        onCloudProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> (data: Data, dataUTI: String?) {
        try await withCheckedThrowingContinuation { continuation in
            let resumeGuard = OSAllocatedUnfairLock(initialState: false)
            let options = PHImageRequestOptions()
            options.isNetworkAccessAllowed = true
            options.deliveryMode = .highQualityFormat
            options.version = .current
            options.isSynchronous = false
            options.progressHandler = { progress, error, _, _ in
                guard error == nil else { return }
                onCloudProgress(progress)
            }

            let requestID = PHImageManager.default().requestImageDataAndOrientation(
                for: phAsset,
                options: options
            ) { data, dataUTI, _, info in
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
                guard let data, !data.isEmpty else {
                    continuation.resume(throwing: PhotoCompressionError.unavailableImageData)
                    return
                }
                continuation.resume(returning: (data, dataUTI))
            }

            cancellation.setPhotoRequestID(requestID)
        }
    }
}
