import Photos
import SwiftUI

/// Pixel-sharp square thumbnail cell in the Trash Review grid with proper `PHImageRequestID` cancellation.
struct TrashThumbnailCell: View {
    let asset: PHAsset
    let sideLength: CGFloat
    let onRestore: () -> Void

    @Environment(\.displayScale) private var displayScale

    @State private var thumbnail: UIImage?
    @State private var requestID: PHImageRequestID = PHInvalidImageRequestID
    @State private var loadedKey: String = ""

    private var targetPixelSize: CGSize {
        MediaCacheManager.pixelSize(
            for: CGSize(width: sideLength, height: sideLength),
            displayScale: displayScale
        )
    }

    private var requestKey: String {
        "\(asset.localIdentifier)|\(Int(targetPixelSize.width))x\(Int(targetPixelSize.height))"
    }

    var body: some View {
        Button(action: onRestore) {
            ZStack {
                Color(red: 0.11, green: 0.11, blue: 0.13)

                if let thumbnail {
                    Image(uiImage: thumbnail)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: sideLength, height: sideLength)
                        .clipped()
                } else {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(.white.opacity(0.45))
                }

                // Top-right un-queue badge
                VStack {
                    HStack {
                        Spacer()
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 20, weight: .semibold))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, Color.black.opacity(0.68))
                            .padding(6)
                    }
                    Spacer()

                    // Bottom indicators (video duration & favorite heart)
                    HStack(spacing: 4) {
                        if asset.isFavorite {
                            Image(systemName: "heart.fill")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(Color(red: 1.0, green: 0.34, blue: 0.45))
                                .shadow(color: .black.opacity(0.8), radius: 2)
                        }

                        Spacer()

                        if asset.mediaType == .video {
                            Text(AssetMetadataOverlay.formattedDuration(asset.duration))
                                .font(.caption2.monospacedDigit().weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(Color.black.opacity(0.68), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        }
                    }
                    .padding(6)
                }
            }
            .frame(width: sideLength, height: sideLength)
            .clipped()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Remove item from Trash Queue and keep it")
        .onAppear {
            loadThumbnail()
        }
        .onChange(of: requestKey) { _, _ in
            loadThumbnail()
        }
        .onDisappear {
            cancelThumbnailRequest()
        }
    }

    private func loadThumbnail() {
        let key = requestKey
        guard key != loadedKey else { return }
        guard targetPixelSize.width > 1, targetPixelSize.height > 1 else { return }

        cancelThumbnailRequest()
        loadedKey = key

        let expectedKey = key
        requestID = MediaCacheManager.shared.requestGridThumbnail(
            for: asset,
            targetPixelSize: targetPixelSize
        ) { fetched in
            guard loadedKey == expectedKey else { return }
            if let fetched {
                thumbnail = fetched
            }
        }
    }

    private func cancelThumbnailRequest() {
        if requestID != PHInvalidImageRequestID {
            MediaCacheManager.shared.cancelRequest(requestID)
            requestID = PHInvalidImageRequestID
        }
    }
}
