import Photos
import SwiftUI

/// Renders a single media card (still photo or inline auto-playing video) at full OLED clarity,
/// cancelling any in-flight `PHImageRequestID` immediately when recycled or dismissed.
struct MediaCardView: View {
    let asset: PHAsset
    let cardSize: CGSize
    let isActive: Bool
    let isVideoPaused: Bool
    @Binding var isZoomed: Bool

    @Environment(\.displayScale) private var displayScale

    @State private var image: UIImage?
    @State private var hasFullQualityImage: Bool = false
    @State private var imageRequestID: PHImageRequestID = PHInvalidImageRequestID
    @State private var loadedKey: String = ""
    @State private var isImageDownloadingFromCloud: Bool = false
    @State private var imageCloudProgress: Double = 0
    @State private var isVideoDownloadingFromCloud: Bool = false
    @State private var videoCloudProgress: Double = 0

    private var targetPixelSize: CGSize {
        MediaCacheManager.pixelSize(for: cardSize, displayScale: displayScale)
    }

    private var requestSignature: String {
        "\(asset.localIdentifier)|\(Int(targetPixelSize.width))x\(Int(targetPixelSize.height))"
    }

    private var showCloudSpinner: Bool {
        isImageDownloadingFromCloud || isVideoDownloadingFromCloud
    }

    private var activeCloudProgress: Double {
        isVideoDownloadingFromCloud ? videoCloudProgress : imageCloudProgress
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black

            if asset.mediaType == .video {
                InlineVideoPlayerView(
                    asset: asset,
                    posterImage: image,
                    containerSize: cardSize,
                    isActive: isActive,
                    isPaused: isVideoPaused
                ) { downloading, progress in
                    isVideoDownloadingFromCloud = downloading
                    videoCloudProgress = progress
                }
            } else {
                ZoomablePhotoView(
                    asset: asset,
                    baseImage: image,
                    containerSize: cardSize,
                    isActive: isActive,
                    isZoomed: $isZoomed
                )
            }

            if image == nil && !showCloudSpinner {
                ProgressView()
                    .tint(.white.opacity(0.6))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            // Clean metadata overlay anchored neatly at bottom (hidden while zoomed in for unobstructed inspection)
            if !isZoomed {
                VStack(spacing: 0) {
                    LinearGradient(
                        colors: [.clear, Color.black.opacity(0.65)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 100)
                    .allowsHitTesting(false)
                }
                .overlay(alignment: .bottom) {
                    AssetMetadataOverlay(
                        asset: asset,
                        isDownloadingFromCloud: showCloudSpinner,
                        cloudProgress: activeCloudProgress
                    )
                    .padding(.horizontal, 12)
                    .padding(.bottom, 12)
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
        .frame(width: cardSize.width, height: cardSize.height)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.75)
        )
        .onAppear {
            loadImageIfNeeded()
        }
        .onChange(of: requestSignature) { _, _ in
            loadImageIfNeeded()
        }
        .onDisappear {
            cancelImageRequest()
        }
    }

    // MARK: - Pixel-Sharp Image Loading & Cancellation

    private func loadImageIfNeeded() {
        let signature = requestSignature
        guard signature != loadedKey else { return }
        guard targetPixelSize.width > 1, targetPixelSize.height > 1 else { return }

        cancelImageRequest()
        loadedKey = signature
        isImageDownloadingFromCloud = false
        imageCloudProgress = 0

        // Fast-path: synchronous zero-flash lookup if already decoded in our bounded NSCache.
        if let cached = MediaCacheManager.shared.cachedDisplayImage(
            for: asset.localIdentifier,
            targetPixelSize: targetPixelSize
        ) {
            image = cached
            hasFullQualityImage = true
            return
        }

        // Only clear the previous image if this view instance switched to a different asset.
        image = nil
        hasFullQualityImage = false

        let requestedSignature = signature
        imageRequestID = MediaCacheManager.shared.requestDisplayImage(
            for: asset,
            targetPixelSize: targetPixelSize,
            onCloudProgress: { progress in
                guard loadedKey == requestedSignature else { return }
                isImageDownloadingFromCloud = progress < 1.0
                imageCloudProgress = progress
            },
            completion: { fetchedImage, isDegraded, _ in
                guard loadedKey == requestedSignature else { return }

                if let fetchedImage {
                    // Never overwrite a full-quality image with a late degraded callback.
                    if !isDegraded || !hasFullQualityImage {
                        image = fetchedImage
                    }
                    if !isDegraded {
                        hasFullQualityImage = true
                        isImageDownloadingFromCloud = false
                        imageCloudProgress = 1.0
                        imageRequestID = PHInvalidImageRequestID
                    }
                } else if !isDegraded {
                    isImageDownloadingFromCloud = false
                    imageRequestID = PHInvalidImageRequestID
                }
            }
        )
    }

    private func cancelImageRequest() {
        if imageRequestID != PHInvalidImageRequestID {
            MediaCacheManager.shared.cancelRequest(imageRequestID)
            imageRequestID = PHInvalidImageRequestID
        }
    }
}
