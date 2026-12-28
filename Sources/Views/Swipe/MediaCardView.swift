import Photos
import SwiftUI

/// Renders a single media card (still photo or inline auto-playing video) at full OLED clarity,
/// cancelling any in-flight `PHImageRequestID` immediately when recycled or dismissed,
/// displaying exact cached file sizes, video FPS, and a quick Shrink button on videos.
struct MediaCardView: View {
    let asset: PHAsset
    let cardSize: CGSize
    let isActive: Bool
    let isVideoPaused: Bool
    let libraryStore: PhotoLibraryStore
    let onRequestCompressVideo: ((PHAsset) -> Void)?
    @Binding var isZoomed: Bool

    @Environment(\.displayScale) private var displayScale

    @State private var image: UIImage?
    @State private var hasFullQualityImage: Bool = false
    @State private var imageLoadFailed: Bool = false
    @State private var imageRequestID: PHImageRequestID = PHInvalidImageRequestID
    @State private var loadedKey: String = ""
    @State private var isImageDownloadingFromCloud: Bool = false
    @State private var imageCloudProgress: Double = 0
    @State private var isVideoDownloadingFromCloud: Bool = false
    @State private var videoCloudProgress: Double = 0

    @State private var resolvedFileSize: Int64?
    @State private var resolvedVideoFPS: Double?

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
                if imageLoadFailed {
                    VStack(spacing: 10) {
                        Image(systemName: "icloud.slash")
                            .font(.system(size: 30))
                            .foregroundStyle(.white.opacity(0.55))
                        Text("Unable to load from iCloud")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.white.opacity(0.6))
                        Button("Retry") {
                            loadedKey = ""
                            loadImageIfNeeded()
                        }
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .background(Color.white, in: Capsule())
                        .buttonStyle(.plain)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ProgressView()
                        .tint(.white.opacity(0.6))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }

            // Top-left Shrink video shortcut pill on active video cards
            if isActive && asset.mediaType == .video, let onRequestCompressVideo {
                VStack {
                    HStack {
                        Button {
                            HapticsManager.shared.buttonTap()
                            onRequestCompressVideo(asset)
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "arrow.down.right.and.arrow.up.left")
                                    .font(.caption.weight(.bold))
                                Text("Shrink")
                                    .font(.caption2.weight(.bold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 7)
                            .background(Color(red: 0.56, green: 0.34, blue: 0.96).opacity(0.78), in: Capsule())
                            .background(.ultraThinMaterial, in: Capsule())
                            .overlay(
                                Capsule()
                                    .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.6)
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Shrink video to save space while preserving frame rate")

                        Spacer()
                    }
                    .padding(.top, 12)
                    .padding(.leading, 14)

                    Spacer()
                }
            }

            // Clean metadata overlay anchored neatly at bottom (hidden while zoomed in)
            if !isZoomed {
                VStack(spacing: 0) {
                    LinearGradient(
                        colors: [.clear, Color.black.opacity(0.68)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 104)
                    .allowsHitTesting(false)
                }
                .overlay(alignment: .bottom) {
                    AssetMetadataOverlay(
                        asset: asset,
                        fileSizeBytes: resolvedFileSize,
                        videoFPS: resolvedVideoFPS,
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
        .task(id: asset.localIdentifier) {
            await loadMetadataStats()
        }
        .onDisappear {
            cancelImageRequest()
        }
    }

    // MARK: - File Size & FPS Resolution

    private func loadMetadataStats() async {
        let assetID = asset.localIdentifier
        resolvedFileSize = libraryStore.cachedFileSize(for: assetID)
        resolvedVideoFPS = libraryStore.cachedVideoFPS(for: assetID)

        if resolvedFileSize == nil {
            let bytes = await libraryStore.resolveFileSize(for: asset)
            guard !Task.isCancelled, asset.localIdentifier == assetID else { return }
            resolvedFileSize = bytes
        }

        if asset.mediaType == .video && resolvedVideoFPS == nil {
            let fps = await libraryStore.resolveVideoFPS(for: asset)
            guard !Task.isCancelled, asset.localIdentifier == assetID else { return }
            resolvedVideoFPS = fps
        }
    }

    // MARK: - Pixel-Sharp Image Loading & Cancellation

    private func loadImageIfNeeded() {
        let signature = requestSignature
        guard signature != loadedKey || (image == nil && !imageLoadFailed && imageRequestID == PHInvalidImageRequestID) else {
            return
        }
        guard targetPixelSize.width > 1, targetPixelSize.height > 1 else { return }

        cancelImageRequest()
        loadedKey = signature
        imageLoadFailed = false
        isImageDownloadingFromCloud = false
        imageCloudProgress = 0

        if let cached = MediaCacheManager.shared.cachedDisplayImage(
            for: asset.localIdentifier,
            targetPixelSize: targetPixelSize
        ) {
            image = cached
            hasFullQualityImage = true
            return
        }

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
                    imageLoadFailed = false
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
                    if image == nil {
                        imageLoadFailed = true
                    }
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
