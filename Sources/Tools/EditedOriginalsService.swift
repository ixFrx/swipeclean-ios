import AVFoundation
import Foundation
import Photos
import UniformTypeIdentifiers
import os

/// Media classification for an edited asset holding a heavy unedited original alongside its rendered edit.
enum EditedOriginalMediaKind: String, CaseIterable, Identifiable, Hashable, Sendable {
    case video
    case photo

    var id: String { rawValue }
    var label: String { self == .video ? "Video" : "Photo" }
    var systemImage: String { self == .video ? "video.fill" : "photo.fill" }
}

/// Detected edited PhotoKit asset holding both original and rendered edited resources.
struct EditedOriginalItem: Identifiable, Hashable, Sendable {
    let assetID: String
    let kind: EditedOriginalMediaKind
    let totalOriginalAssetBytes: Int64
    let renderedEditBytes: Int64
    let estimatedSavingsBytes: Int64
    let creationDate: Date?
    let pixelWidth: Int
    let pixelHeight: Int
    let duration: TimeInterval
    let storageCategory: StorageCategory

    var id: String { assetID }

    var resolutionLabel: String {
        guard pixelWidth > 0 && pixelHeight > 0 else { return kind.label }
        return "\(pixelWidth)×\(pixelHeight)"
    }
}

/// Result of flattening a single edited original asset.
enum FlattenEditedOutcome: Sendable {
    case flattened(
        originalBytes: Int64,
        outputBytes: Int64,
        netSavedBytes: Int64,
        createdAssetID: String?,
        usedPassthrough: Bool
    )
    case skipped(reason: String)
}

enum FlattenEditedError: LocalizedError, Sendable {
    case assetNotFound
    case unavailableVideoAsset
    case unavailablePhotoData
    case exportFailed(String)

    var errorDescription: String? {
        switch self {
        case .assetNotFound:
            return "This item is no longer available in your Photo Library."
        case .unavailableVideoAsset:
            return "Unable to load the edited video from Photos or iCloud."
        case .unavailablePhotoData:
            return "Unable to load the rendered edited photo from Photos or iCloud."
        case .exportFailed(let detail):
            return "Flatten export failed: \(detail)"
        }
    }
}

private struct SendableEditedFetchBox: @unchecked Sendable {
    let fetchResult: PHFetchResult<PHAsset>
}

private struct SendableEditedAssetBox: @unchecked Sendable {
    let asset: PHAsset
}

private struct SendableEditedAVBox: @unchecked Sendable {
    let avAsset: AVAsset
}

private struct SendableEditedExportSessionBox: @unchecked Sendable {
    let session: AVAssetExportSession
}

/// Scans for edited photos/videos carrying bloated unedited originals (`PHAssetResource`) and
/// losslessly flattens them into clean standalone assets while preserving metadata, favorites & user albums.
enum EditedOriginalsService {
    /// Minimum byte delta (`512 KB`) and minimum ratio (`1.25×`) required before flagging an edited asset.
    static let minimumExtraBytes: Int64 = 512_000
    static let minimumTotalToEditRatio: Double = 1.25

    // MARK: - 1. Batched Detection Scanner

    static func scanEditedOriginals(
        excludingAssetIDs: Set<String>,
        onProgress: @escaping @Sendable (Int, Int) -> Void
    ) async -> [EditedOriginalItem] {
        await Task.detached(priority: .userInitiated) {
            let smartScreenRecIDs = LibraryIndexEngine.fetchLocalIDSet(for: .smartAlbumScreenRecordings)

            let options = PHFetchOptions()
            options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
            options.includeHiddenAssets = false
            options.includeAllBurstAssets = false
            options.predicate = NSPredicate(
                format: "mediaType == %d OR mediaType == %d",
                PHAssetMediaType.image.rawValue,
                PHAssetMediaType.video.rawValue
            )

            let fetch = PHAsset.fetchAssets(with: options)
            let box = SendableEditedFetchBox(fetchResult: fetch)
            let total = box.fetchResult.count

            var flagged: [EditedOriginalItem] = []
            let batchSize = 200
            var idx = 0

            while idx < total {
                if Task.isCancelled { break }
                let end = min(idx + batchSize, total)

                autoreleasepool {
                    for i in idx..<end {
                        let asset = box.fetchResult.object(at: i)
                        let assetID = asset.localIdentifier
                        if excludingAssetIDs.contains(assetID) { continue }

                        if let candidate = inspectAssetForEditedOriginal(
                            asset,
                            smartScreenRecordingIDs: smartScreenRecIDs
                        ) {
                            flagged.append(candidate)
                        }
                    }
                }

                idx = end
                onProgress(idx, total)
                await Task.yield()
            }

            flagged.sort { lhs, rhs in
                if lhs.estimatedSavingsBytes != rhs.estimatedSavingsBytes {
                    return lhs.estimatedSavingsBytes > rhs.estimatedSavingsBytes
                }
                return lhs.totalOriginalAssetBytes > rhs.totalOriginalAssetBytes
            }
            return flagged
        }.value
    }

    private nonisolated static func inspectAssetForEditedOriginal(
        _ asset: PHAsset,
        smartScreenRecordingIDs: Set<String>
    ) -> EditedOriginalItem? {
        let resources = PHAssetResource.assetResources(for: asset)
        guard resources.count >= 2 else { return nil }

        var totalBytes: Int64 = 0
        var hasFullSizeVideo = false
        var hasBaseVideo = false
        var fullSizeVideoBytes: Int64 = 0

        var hasFullSizePhoto = false
        var hasBasePhoto = false
        var hasAdjustmentData = false
        var fullSizePhotoBytes: Int64 = 0
        var isScreenRec = smartScreenRecordingIDs.contains(asset.localIdentifier)

        for resource in resources {
            let rawValue = resource.value(forKey: "fileSize")
            let size: Int64 = (rawValue as? Int64) ?? (rawValue as? NSNumber)?.int64Value ?? 0
            if size > 0 { totalBytes += size }

            switch resource.type {
            case .fullSizeVideo:
                hasFullSizeVideo = true
                if size > 0 { fullSizeVideoBytes = size }
            case .video:
                hasBaseVideo = true
            case .fullSizePhoto:
                hasFullSizePhoto = true
                if size > 0 { fullSizePhotoBytes = size }
            case .photo:
                hasBasePhoto = true
            case .adjustmentData:
                hasAdjustmentData = true
            default:
                break
            }

            if asset.mediaType == .video && resource.originalFilename.lowercased().hasPrefix("rpreplay") {
                isScreenRec = true
            }
        }

        let kind: EditedOriginalMediaKind
        let renderedEditBytes: Int64

        if asset.mediaType == .video && hasFullSizeVideo && hasBaseVideo {
            kind = .video
            renderedEditBytes = fullSizeVideoBytes
        } else if asset.mediaType == .image && hasFullSizePhoto && hasBasePhoto && hasAdjustmentData {
            kind = .photo
            renderedEditBytes = fullSizePhotoBytes
        } else {
            return nil
        }

        guard renderedEditBytes > 0, totalBytes > renderedEditBytes + minimumExtraBytes else {
            return nil
        }

        let ratioFloorDouble = Double(renderedEditBytes) * minimumTotalToEditRatio
        guard ratioFloorDouble.isFinite else { return nil }
        let minimumTotalBytes = Int64(ratioFloorDouble)
        guard totalBytes >= minimumTotalBytes else { return nil }

        let savings = max(0, totalBytes - renderedEditBytes)
        let category: StorageCategory = {
            if kind == .video {
                return isScreenRec ? .screenRecordings : .videos
            }
            if asset.mediaSubtypes.contains(.photoScreenshot) {
                return .screenshots
            }
            return .photosAndRAW
        }()

        return EditedOriginalItem(
            assetID: asset.localIdentifier,
            kind: kind,
            totalOriginalAssetBytes: totalBytes,
            renderedEditBytes: renderedEditBytes,
            estimatedSavingsBytes: savings,
            creationDate: asset.creationDate,
            pixelWidth: asset.pixelWidth,
            pixelHeight: asset.pixelHeight,
            duration: asset.mediaType == .video && asset.duration.isFinite ? max(0, asset.duration) : 0,
            storageCategory: category
        )
    }

    // MARK: - 2. Lossless Flatten Execution

    static func flatten(
        item: EditedOriginalItem,
        preserveExistingUserAlbums: Bool
    ) async throws -> FlattenEditedOutcome {
        try Task.checkCancellation()

        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [item.assetID], options: nil).firstObject else {
            throw FlattenEditedError.assetNotFound
        }

        let liveTotalBytes = max(item.totalOriginalAssetBytes, LibraryIndexEngine.computeAssetByteSize(asset))

        switch item.kind {
        case .video:
            return try await flattenEditedVideo(
                asset: asset,
                totalOriginalAssetBytes: liveTotalBytes,
                preserveExistingUserAlbums: preserveExistingUserAlbums
            )
        case .photo:
            return try await flattenEditedPhoto(
                asset: asset,
                totalOriginalAssetBytes: liveTotalBytes,
                preserveExistingUserAlbums: preserveExistingUserAlbums
            )
        }
    }

    // MARK: - Video Flatten (Passthrough First, HighestQuality Fallback)

    private static func flattenEditedVideo(
        asset: PHAsset,
        totalOriginalAssetBytes: Int64,
        preserveExistingUserAlbums: Bool
    ) async throws -> FlattenEditedOutcome {
        let avBox = try await requestCurrentEditedAVAsset(for: asset)
        try Task.checkCancellation()

        let passthroughURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("swipeclean_flatten_vid_pt_\(UUID().uuidString).mov")
        let fallbackURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("swipeclean_flatten_vid_hq_\(UUID().uuidString).mov")
        defer {
            try? FileManager.default.removeItem(at: passthroughURL)
            try? FileManager.default.removeItem(at: fallbackURL)
        }

        var exportedURL: URL?
        var usedPassthrough = false

        // Attempt 1: Lossless Passthrough (zero re-encode!)
        if let ptSuccess = try await runExportSession(
            avBox: avBox,
            presetName: AVAssetExportPresetPassthrough,
            destinationURL: passthroughURL
        ) {
            exportedURL = ptSuccess
            usedPassthrough = true
        } else {
            try Task.checkCancellation()
            // Attempt 2: HighestQuality fallback only when passthrough is unsupported or fails
            if let hqSuccess = try await runExportSession(
                avBox: avBox,
                presetName: AVAssetExportPresetHighestQuality,
                destinationURL: fallbackURL
            ) {
                exportedURL = hqSuccess
                usedPassthrough = false
            }
        }

        try Task.checkCancellation()

        guard let finalURL = exportedURL else {
            throw FlattenEditedError.exportFailed("Neither passthrough nor highest-quality export succeeded.")
        }

        let outputBytes = fileSizeOnDisk(at: finalURL)
        guard outputBytes > 0 else {
            throw FlattenEditedError.exportFailed("Exported video file was empty.")
        }

        guard outputBytes < totalOriginalAssetBytes else {
            return .skipped(reason: "Flattened video was not smaller than the original bundle.")
        }

        let albumIDs = PhotoAlbumPreserver.modifiableAlbumIdentifiers(
            containing: asset,
            includeExistingUserAlbums: preserveExistingUserAlbums
        )

        let createdID = try await PhotoAlbumPreserver.saveMediaToLibrary(
            fileURL: finalURL,
            resourceType: .video,
            originalCreationDate: asset.creationDate,
            originalLocation: asset.location,
            originalIsFavorite: asset.isFavorite,
            modifiableAlbumIDs: albumIDs
        )

        let netSaved = max(0, totalOriginalAssetBytes - outputBytes)
        return .flattened(
            originalBytes: totalOriginalAssetBytes,
            outputBytes: outputBytes,
            netSavedBytes: netSaved,
            createdAssetID: createdID,
            usedPassthrough: usedPassthrough
        )
    }

    private static func requestCurrentEditedAVAsset(for asset: PHAsset) async throws -> SendableEditedAVBox {
        let assetBox = SendableEditedAssetBox(asset: asset)
        let requestIDLock = OSAllocatedUnfairLock<PHImageRequestID>(initialState: PHInvalidImageRequestID)

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let resumedLock = OSAllocatedUnfairLock(initialState: false)
                let resumeOnce: @Sendable (Result<SendableEditedAVBox, Error>) -> Void = { result in
                    let shouldResume = resumedLock.withLock { already -> Bool in
                        if already { return false }
                        already = true
                        return true
                    }
                    guard shouldResume else { return }
                    switch result {
                    case .success(let box): continuation.resume(returning: box)
                    case .failure(let err): continuation.resume(throwing: err)
                    }
                }

                let options = PHVideoRequestOptions()
                options.version = .current
                options.deliveryMode = .highQualityFormat
                options.isNetworkAccessAllowed = true

                let reqID = PHImageManager.default().requestAVAsset(forVideo: assetBox.asset, options: options) { avAsset, _, info in
                    let cancelled = (info?[PHImageCancelledKey] as? Bool) ?? false
                    if cancelled {
                        resumeOnce(.failure(CancellationError()))
                        return
                    }
                    if let avAsset {
                        resumeOnce(.success(SendableEditedAVBox(avAsset: avAsset)))
                    } else if let err = info?[PHImageErrorKey] as? Error {
                        resumeOnce(.failure(err))
                    } else {
                        resumeOnce(.failure(FlattenEditedError.unavailableVideoAsset))
                    }
                }
                requestIDLock.withLock { $0 = reqID }
            }
        } onCancel: {
            let id = requestIDLock.withLock { $0 }
            if id != PHInvalidImageRequestID {
                PHImageManager.default().cancelImageRequest(id)
            }
        }
    }

    private static func runExportSession(
        avBox: SendableEditedAVBox,
        presetName: String,
        destinationURL: URL
    ) async throws -> URL? {
        try? FileManager.default.removeItem(at: destinationURL)
        guard let session = AVAssetExportSession(asset: avBox.avAsset, presetName: presetName) else {
            return nil
        }

        let sessionBox = SendableEditedExportSessionBox(session: session)
        let supported: [AVFileType]
        if #available(iOS 18.0, *) {
            supported = await sessionBox.session.compatibleFileTypes
        } else {
            supported = sessionBox.session.supportedFileTypes
        }
        let chosenType: AVFileType
        if supported.contains(.mov) {
            chosenType = .mov
        } else if supported.contains(.mp4) {
            chosenType = .mp4
        } else if let first = supported.first {
            chosenType = first
        } else {
            return nil
        }

        sessionBox.session.shouldOptimizeForNetworkUse = true

        return try await withTaskCancellationHandler {
            if #available(iOS 18.0, *) {
                do {
                    try await sessionBox.session.export(to: destinationURL, as: chosenType)
                    return FileManager.default.fileExists(atPath: destinationURL.path) ? destinationURL : nil
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    if Task.isCancelled { throw CancellationError() }
                    return nil
                }
            } else {
                sessionBox.session.outputURL = destinationURL
                sessionBox.session.outputFileType = chosenType
                await sessionBox.session.export()
                if Task.isCancelled || sessionBox.session.status == .cancelled {
                    throw CancellationError()
                }
                if sessionBox.session.status == .completed,
                   FileManager.default.fileExists(atPath: destinationURL.path)
                {
                    return destinationURL
                }
                return nil
            }
        } onCancel: {
            sessionBox.session.cancelExport()
        }
    }

    // MARK: - Photo Flatten (Exact Rendered Edited Image Data)

    private static func flattenEditedPhoto(
        asset: PHAsset,
        totalOriginalAssetBytes: Int64,
        preserveExistingUserAlbums: Bool
    ) async throws -> FlattenEditedOutcome {
        let fetched = try await requestRenderedEditedPhotoData(for: asset)
        try Task.checkCancellation()

        let renderedData = fetched.data
        let outputBytes = Int64(renderedData.count)
        guard outputBytes > 0 else {
            throw FlattenEditedError.unavailablePhotoData
        }

        guard outputBytes < totalOriginalAssetBytes else {
            return .skipped(reason: "Rendered photo was not smaller than the original bundle.")
        }

        let ext: String = {
            if let uti = fetched.dataUTI, let preferred = UTType(uti)?.preferredFilenameExtension, !preferred.isEmpty {
                return preferred
            }
            return "heic"
        }()

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("swipeclean_flatten_img_\(UUID().uuidString).\(ext)")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        try renderedData.write(to: tempURL, options: [.atomic])
        try Task.checkCancellation()

        let albumIDs = PhotoAlbumPreserver.modifiableAlbumIdentifiers(
            containing: asset,
            includeExistingUserAlbums: preserveExistingUserAlbums
        )

        let createdID = try await PhotoAlbumPreserver.saveMediaToLibrary(
            fileURL: tempURL,
            resourceType: .photo,
            originalCreationDate: asset.creationDate,
            originalLocation: asset.location,
            originalIsFavorite: asset.isFavorite,
            modifiableAlbumIDs: albumIDs
        )

        let netSaved = max(0, totalOriginalAssetBytes - outputBytes)
        return .flattened(
            originalBytes: totalOriginalAssetBytes,
            outputBytes: outputBytes,
            netSavedBytes: netSaved,
            createdAssetID: createdID,
            usedPassthrough: true
        )
    }

    private static func requestRenderedEditedPhotoData(
        for asset: PHAsset
    ) async throws -> (data: Data, dataUTI: String?) {
        let assetBox = SendableEditedAssetBox(asset: asset)
        let requestIDLock = OSAllocatedUnfairLock<PHImageRequestID>(initialState: PHInvalidImageRequestID)

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let resumedLock = OSAllocatedUnfairLock(initialState: false)
                let resumeOnce: @Sendable (Result<(Data, String?), Error>) -> Void = { result in
                    let shouldResume = resumedLock.withLock { already -> Bool in
                        if already { return false }
                        already = true
                        return true
                    }
                    guard shouldResume else { return }
                    switch result {
                    case .success(let payload): continuation.resume(returning: payload)
                    case .failure(let err): continuation.resume(throwing: err)
                    }
                }

                let options = PHImageRequestOptions()
                options.version = .current
                options.deliveryMode = .highQualityFormat
                options.isNetworkAccessAllowed = true
                options.isSynchronous = false

                let reqID = PHImageManager.default().requestImageDataAndOrientation(
                    for: assetBox.asset,
                    options: options
                ) { data, dataUTI, _, info in
                    let cancelled = (info?[PHImageCancelledKey] as? Bool) ?? false
                    if cancelled {
                        resumeOnce(.failure(CancellationError()))
                        return
                    }
                    if let data, !data.isEmpty {
                        resumeOnce(.success((data, dataUTI)))
                    } else if let err = info?[PHImageErrorKey] as? Error {
                        resumeOnce(.failure(err))
                    } else {
                        resumeOnce(.failure(FlattenEditedError.unavailablePhotoData))
                    }
                }
                requestIDLock.withLock { $0 = reqID }
            }
        } onCancel: {
            let id = requestIDLock.withLock { $0 }
            if id != PHInvalidImageRequestID {
                PHImageManager.default().cancelImageRequest(id)
            }
        }
    }

    private nonisolated static func fileSizeOnDisk(at url: URL) -> Int64 {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let num = attrs[.size] as? NSNumber
        else { return 0 }
        return max(0, num.int64Value)
    }
}
