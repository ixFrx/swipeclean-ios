import Photos
import SwiftUI

/// Pixel-sharp square thumbnail cell in the Trash Review grid with file-size badge,
/// video Shrink shortcut, and proper `PHImageRequestID` cancellation.
struct TrashThumbnailCell: View {
    let asset: PHAsset
    let sideLength: CGFloat
    let fileSizeBytes: Int64?
    let onRestore: () -> Void
    let onShrinkVideo: (() -> Void)?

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
        ZStack {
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
                }
                .frame(width: sideLength, height: sideLength)
                .clipped()
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove item from Trash Queue and keep it")

            // Top row: Shrink button (for queued videos) + Restore indicator
            VStack {
                HStack(spacing: 4) {
                    if asset.mediaType == .video, let onShrinkVideo {
                        Button {
                            HapticsManager.shared.buttonTap()
                            onShrinkVideo()
                        } label: {
                            Image(systemName: "arrow.down.right.and.arrow.up.left")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(6)
                                .background(Color(red: 0.56, green: 0.34, blue: 0.96).opacity(0.9), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Shrink queued video")
                    }

                    Spacer()

                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 19, weight: .semibold))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, Color.black.opacity(0.68))
                        .allowsHitTesting(false)
                }
                .padding(5)

                Spacer()

                // Bottom row: file size + video duration
                HStack(spacing: 4) {
                    if let bytes = fileSizeBytes, bytes > 0 {
                        Text(ByteSizeFormatter.format(bytes))
                            .font(.system(size: 9.5, weight: .bold, design: .rounded).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Color.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    } else if asset.isFavorite {
                        Image(systemName: "heart.fill")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(Color(red: 1.0, green: 0.34, blue: 0.45))
                    }

                    Spacer()

                    if asset.mediaType == .video {
                        Text(AssetMetadataOverlay.formattedDuration(asset.duration))
                            .font(.system(size: 9.5, weight: .semibold, design: .rounded).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Color.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    }
                }
                .padding(5)
                .allowsHitTesting(false)
            }
        }
        .frame(width: sideLength, height: sideLength)
        .clipped()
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
