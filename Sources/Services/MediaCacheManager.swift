import AVFoundation
import Photos
import UIKit

/// One-way handoff wrapper for transferring non-Sendable PhotoKit callback payloads onto @MainActor.
private struct UncheckedSendableBox<Value>: @unchecked Sendable {
    let value: Value
}

/// Manages `PHCachingImageManager` preheating, pixel-exact image decoding,
/// bounded memory caching for zero-flash deck promotion, and video item loading.
@MainActor
final class MediaCacheManager {
    static let shared = MediaCacheManager()

    private let cachingManager: PHCachingImageManager
    private let memoryCache = NSCache<NSString, UIImage>()

    private var preheatedAssetsByID: [String: PHAsset] = [:]
    private var lastPreheatPixelSize: CGSize = .zero

    private init() {
        let manager = PHCachingImageManager()
        manager.allowsCachingHighQualityImages = true
        self.cachingManager = manager

        memoryCache.countLimit = 12
        memoryCache.totalCostLimit = 64 * 1024 * 1024 // 64 MB ceiling; auto-evicted under memory pressure
    }

    // MARK: - Pixel Size Normalization

    /// Converts a logical SwiftUI point size into exact integer display pixels.
    nonisolated static func pixelSize(for pointSize: CGSize, displayScale: CGFloat) -> CGSize {
        let scale = max(displayScale, 1.0)
        let width = max(1, (pointSize.width * scale).rounded(.up))
        let height = max(1, (pointSize.height * scale).rounded(.up))
        return CGSize(width: width, height: height)
    }

    /// Shared `PHImageRequestOptions` used identically by both `startCachingImages`
    /// and `requestImage` to maximize PhotoKit cache hit rate.
    private func makeDisplayImageOptions(
        progressHandler: PHAssetImageProgressHandler? = nil
    ) -> PHImageRequestOptions {
        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic
        options.resizeMode = .exact
        options.isNetworkAccessAllowed = true
        options.isSynchronous = false
        options.progressHandler = progressHandler
        return options
    }

    private func cacheKey(assetID: String, pixelSize: CGSize) -> NSString {
        "\(assetID)|\(Int(pixelSize.width))x\(Int(pixelSize.height))" as NSString
    }

    // MARK: - Synchronous Memory Cache Lookup

    /// Returns a previously decoded full-resolution display image immediately if available,
    /// eliminating any blank frame when the next card promotes to the top of the deck.
    func cachedDisplayImage(for assetID: String, targetPixelSize: CGSize) -> UIImage? {
        let normalized = Self.pixelSize(for: targetPixelSize, displayScale: 1.0)
        return memoryCache.object(forKey: cacheKey(assetID: assetID, pixelSize: normalized))
    }

    private func storeDisplayImage(_ image: UIImage, assetID: String, targetPixelSize: CGSize) {
        let key = cacheKey(assetID: assetID, pixelSize: targetPixelSize)
        let pixelWidth = Int(image.size.width * image.scale)
        let pixelHeight = Int(image.size.height * image.scale)
        let byteCost = max(1, pixelWidth * pixelHeight * 4)
        memoryCache.setObject(image, forKey: key, cost: byteCost)
    }

    // MARK: - Sliding Preheat Window (6-8 Upcoming Assets)

    /// Updates `PHCachingImageManager`'s sliding preheat window so upcoming cards
    /// are decoded before the user finishes swiping.
    func updatePreheatWindow(assets: [PHAsset], targetPixelSize: CGSize) {
        guard targetPixelSize.width > 1, targetPixelSize.height > 1 else { return }
        let normalizedSize = Self.pixelSize(for: targetPixelSize, displayScale: 1.0)
        let options = makeDisplayImageOptions()

        // If the target pixel size changed (e.g. device rotation), restart caching cleanly.
        if abs(normalizedSize.width - lastPreheatPixelSize.width) > 2
            || abs(normalizedSize.height - lastPreheatPixelSize.height) > 2
        {
            cachingManager.stopCachingImagesForAllAssets()
            preheatedAssetsByID.removeAll()
            lastPreheatPixelSize = normalizedSize
        }

        let newAssetIDs = Set(assets.map(\.localIdentifier))
        var toAdd: [PHAsset] = []
        var toRemove: [PHAsset] = []

        for asset in assets where preheatedAssetsByID[asset.localIdentifier] == nil {
            toAdd.append(asset)
            preheatedAssetsByID[asset.localIdentifier] = asset
        }

        for (existingID, existingAsset) in preheatedAssetsByID where !newAssetIDs.contains(existingID) {
            toRemove.append(existingAsset)
            preheatedAssetsByID.removeValue(forKey: existingID)
        }

        if !toRemove.isEmpty {
            cachingManager.stopCachingImages(
                for: toRemove,
                targetSize: normalizedSize,
                contentMode: .aspectFit,
                options: options
            )
        }

        if !toAdd.isEmpty {
            cachingManager.startCachingImages(
                for: toAdd,
                targetSize: normalizedSize,
                contentMode: .aspectFit,
                options: options
            )
        }
    }

    func stopAllCaching() {
        cachingManager.stopCachingImagesForAllAssets()
        preheatedAssetsByID.removeAll()
        lastPreheatPixelSize = .zero
    }

    // MARK: - Pixel-Sharp Card Image Requests

    /// Requests a pixel-exact aspect-fit image using `.opportunistic` delivery so a fast preview
    /// appears immediately and upgrades seamlessly to razor-sharp full screen resolution.
    @discardableResult
    func requestDisplayImage(
        for asset: PHAsset,
        targetPixelSize: CGSize,
        onCloudProgress: @escaping @MainActor (Double) -> Void,
        completion: @escaping @MainActor (UIImage?, Bool, Bool) -> Void
    ) -> PHImageRequestID {
        let normalizedSize = Self.pixelSize(for: targetPixelSize, displayScale: 1.0)
        let assetID = asset.localIdentifier

        let options = makeDisplayImageOptions { progress, error, _, _ in
            guard error == nil else { return }
            Task { @MainActor in
                onCloudProgress(progress)
            }
        }

        return cachingManager.requestImage(
            for: asset,
            targetSize: normalizedSize,
            contentMode: .aspectFit,
            options: options
        ) { [weak self] image, info in
            let isCancelled = (info?[PHImageCancelledKey] as? Bool) ?? false
            if isCancelled { return }

            let isDegraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
            let isInCloud = (info?[PHImageResultIsInCloudKey] as? Bool) ?? false

            Task { @MainActor [weak self] in
                if let image, !isDegraded {
                    self?.storeDisplayImage(image, assetID: assetID, targetPixelSize: normalizedSize)
                }
                completion(image, isDegraded, isInCloud)
            }
        }
    }

    /// Requests an extra-sharp zoom upgrade when the user pinches or double-taps into a photo.
    @discardableResult
    func requestZoomUpgradeImage(
        for asset: PHAsset,
        maxPixelDimension: CGFloat = 3840,
        completion: @escaping @MainActor (UIImage?) -> Void
    ) -> PHImageRequestID {
        let targetWidth = min(CGFloat(asset.pixelWidth), maxPixelDimension)
        let targetHeight = min(CGFloat(asset.pixelHeight), maxPixelDimension)
        let targetSize = CGSize(
            width: max(1, targetWidth.rounded(.up)),
            height: max(1, targetHeight.rounded(.up))
        )

        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .exact
        options.isNetworkAccessAllowed = true
        options.isSynchronous = false

        return cachingManager.requestImage(
            for: asset,
            targetSize: targetSize,
            contentMode: .aspectFit,
            options: options
        ) { image, info in
            let isCancelled = (info?[PHImageCancelledKey] as? Bool) ?? false
            if isCancelled { return }
            Task { @MainActor in
                completion(image)
            }
        }
    }

    /// Requests a crisp square thumbnail for the Trash Review grid.
    @discardableResult
    func requestGridThumbnail(
        for asset: PHAsset,
        targetPixelSize: CGSize,
        completion: @escaping @MainActor (UIImage?) -> Void
    ) -> PHImageRequestID {
        let normalizedSize = Self.pixelSize(for: targetPixelSize, displayScale: 1.0)
        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic
        options.resizeMode = .exact
        options.isNetworkAccessAllowed = true
        options.isSynchronous = false

        return cachingManager.requestImage(
            for: asset,
            targetSize: normalizedSize,
            contentMode: .aspectFill,
            options: options
        ) { image, info in
            let isCancelled = (info?[PHImageCancelledKey] as? Bool) ?? false
            if isCancelled { return }
            Task { @MainActor in
                completion(image)
            }
        }
    }

    // MARK: - Inline Video Playback Requests

    /// Requests an `AVPlayerItem` with iCloud network access enabled for smooth inline playback.
    @discardableResult
    func requestVideoPlayerItem(
        for asset: PHAsset,
        onCloudProgress: @escaping @MainActor (Double) -> Void,
        completion: @escaping @MainActor (AVPlayerItem?, Error?) -> Void
    ) -> PHImageRequestID {
        let options = PHVideoRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .automatic
        options.version = .current
        options.progressHandler = { progress, error, _, _ in
            guard error == nil else { return }
            Task { @MainActor in
                onCloudProgress(progress)
            }
        }

        return cachingManager.requestPlayerItem(
            forVideo: asset,
            options: options
        ) { playerItem, info in
            let isCancelled = (info?[PHImageCancelledKey] as? Bool) ?? false
            if isCancelled { return }

            let error = info?[PHImageErrorKey] as? Error
            let boxedItem = UncheckedSendableBox(value: playerItem)
            Task { @MainActor in
                completion(boxedItem.value, error)
            }
        }
    }

    // MARK: - Cancellation

    func cancelRequest(_ requestID: PHImageRequestID) {
        guard requestID != PHInvalidImageRequestID else { return }
        cachingManager.cancelImageRequest(requestID)
    }
}
