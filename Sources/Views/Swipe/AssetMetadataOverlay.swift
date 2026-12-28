import Photos
import SwiftUI

/// Non-intrusive bottom metadata strip displaying capture date, pixel resolution,
/// video duration, favorite status, and a subtle iCloud spinner only during active downloads.
struct AssetMetadataOverlay: View {
    let asset: PHAsset
    let isDownloadingFromCloud: Bool
    let cloudProgress: Double

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if let creationDate = asset.creationDate {
                        Text(Self.formattedDate(creationDate))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                    } else {
                        Text("Unknown Date")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.85))
                    }

                    if asset.isFavorite {
                        Image(systemName: "heart.fill")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(Color(red: 1.0, green: 0.32, blue: 0.44))
                            .accessibilityLabel("Favorite")
                    }
                }

                HStack(spacing: 8) {
                    if asset.pixelWidth > 0 && asset.pixelHeight > 0 {
                        Text("\(asset.pixelWidth) × \(asset.pixelHeight)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.72))
                    }

                    if asset.mediaType == .video {
                        Label(Self.formattedDuration(asset.duration), systemImage: "video.fill")
                            .font(.caption.weight(.medium).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.82))
                    } else if asset.mediaSubtypes.contains(.photoScreenshot) {
                        Text("Screenshot")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color(red: 1.0, green: 0.72, blue: 0.34))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.white.opacity(0.12), in: Capsule())
                    } else if asset.mediaSubtypes.contains(.photoLive) {
                        Text("LIVE")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.82))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.white.opacity(0.12), in: Capsule())
                    }
                }
            }

            Spacer(minLength: 8)

            if isDownloadingFromCloud {
                HStack(spacing: 6) {
                    Image(systemName: "icloud.and.arrow.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.9))

                    ProgressView()
                        .controlSize(.mini)
                        .tint(.white)

                    if cloudProgress > 0.01 && cloudProgress < 0.99 {
                        Text("\(Int(cloudProgress * 100))%")
                            .font(.caption2.monospacedDigit().weight(.medium))
                            .foregroundStyle(.white.opacity(0.85))
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5)
                )
                .transition(.opacity.combined(with: .scale(scale: 0.9)))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.black.opacity(0.58))
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.white.opacity(0.1), lineWidth: 0.75)
        )
        .animation(.easeInOut(duration: 0.2), value: isDownloadingFromCloud)
    }

    // MARK: - Cached Formatters

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    static func formattedDate(_ date: Date) -> String {
        dateFormatter.string(from: date)
    }

    static func formattedDuration(_ duration: TimeInterval) -> String {
        guard duration.isFinite && duration >= 0 else { return "0:00" }
        let totalSeconds = Int(duration.rounded())
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%d:%02d", minutes, seconds)
    }
}
