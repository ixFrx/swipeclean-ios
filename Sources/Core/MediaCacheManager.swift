import AVFoundation
import Photos
import UIKit

private struct UncheckedSendableBox<Value>: @unchecked Sendable {
    let value: Value
}

/// Manages `PHCachingImageManager` preheating, pixel-exact image decoding,
/// bounded memory caching for zero-flash deck promotion, grid prefetching, and video item loading.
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

        memoryCache.countLimit = 16
        memoryCache.totalCostLimit = 72 * 1024 * 1024
    }

    nonisolated static func pixelSize(for pointSize: CGSize, displayScale: CGFloat) -> CGSize {
        let scale = max(displayScale, 1.0)
        let width = max(1, (pointSize.width * scale).rounded(.up))
        let height = max(1, (pointSize.height * scale).rounded(.up))
        return CGSize(width: width, height: height)
    }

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

    func updatePreheatWindow(assets: [PHAsset], targetPixelSize: CGSize) {
        guard targetPixelSize.width > 1, targetPixelSize.height > 1 else { return }
        let normalizedSize = Self.pixelSize(for: targetPixelSize, displayScale: 1.0)
        let options = makeDisplayImageOptions()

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

    /// Preheats square aspect-fill thumbnails for smooth 120fps `GridBrowserView` scrolling.
    func preheatGridThumbnails(assets: [PHAsset], targetPixelSize: CGSize) {
        guard !assets.isEmpty, targetPixelSize.width > 1, targetPixelSize.height > 1 else { return }
        let normalizedSize = Self.pixelSize(for: targetPixelSize, displayScale: 1.0)
        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true
        cachingManager.startCachingImages(
            for: assets,
            targetSize: normalizedSize,
            contentMode: .aspectFill,
            options: options
        )
    }

    func stopAllCaching() {
        cachingManager.stopCachingImagesForAllAssets()
        preheatedAssetsByID.removeAll()
        lastPreheatPixelSize = .zero
    }

    /// Aggressively releases all PhotoKit caching, decoded display images, and shared URL caches
    /// during memory warnings or periodic batch memory-hygiene sweeps.
    func purgeAllCaches() {
        cachingManager.stopCachingImagesForAllAssets()
        memoryCache.removeAllObjects()
        preheatedAssetsByID.removeAll()
        lastPreheatPixelSize = .zero
        URLCache.shared.removeAllCachedResponses()
    }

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

    func cancelRequest(_ requestID: PHImageRequestID) {
        guard requestID != PHInvalidImageRequestID else { return }
        cachingManager.cancelImageRequest(requestID)
    }
}
