import Photos
import SwiftUI

/// Non-intrusive bottom metadata strip displaying capture date, pixel resolution, exact file size
/// (or clean `iCloud` badge if 0 bytes), video duration + FPS, favorite status, and active iCloud spinner.
struct AssetMetadataOverlay: View {
    let asset: PHAsset
    let fileSizeBytes: Int64?
    let videoFPS: Double?
    let isDownloadingFromCloud: Bool
    let cloudProgress: Double

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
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

                HStack(spacing: 7) {
                    if asset.pixelWidth > 0 && asset.pixelHeight > 0 {
                        Text("\(asset.pixelWidth) × \(asset.pixelHeight)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.72))
                    }

                    if asset.mediaType == .video {
                        Label(videoTimingLabel, systemImage: "video.fill")
                            .font(.caption.weight(.medium).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.84))
                            .lineLimit(1)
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

            Spacer(minLength: 6)

            HStack(spacing: 6) {
                if isDownloadingFromCloud {
                    HStack(spacing: 5) {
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
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(
                        Capsule()
                            .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5)
                    )
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
                }

                fileSizeBadge
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.black.opacity(0.60))
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.75)
        )
        .animation(.easeInOut(duration: 0.2), value: isDownloadingFromCloud)
    }

    // MARK: - Badges & Formatters

    @ViewBuilder
    private var fileSizeBadge: some View {
        if let bytes = fileSizeBytes {
            if bytes > 0 {
                Text(ByteSizeFormatter.format(bytes))
                    .font(.caption.weight(.bold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(Color.white.opacity(0.14), in: Capsule())
                    .overlay(
                        Capsule()
                            .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5)
                    )
            } else {
                Label("iCloud", systemImage: "icloud")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Color(red: 0.62, green: 0.80, blue: 1.0))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(Color(red: 0.35, green: 0.56, blue: 1.0).opacity(0.18), in: Capsule())
                    .overlay(
                        Capsule()
                            .strokeBorder(Color(red: 0.55, green: 0.76, blue: 1.0).opacity(0.28), lineWidth: 0.5)
                    )
            }
        }
    }

    private var videoTimingLabel: String {
        let base = Self.formattedDuration(asset.duration)
        if let fps = videoFPS, fps > 0 {
            return "\(base) • \(Int(fps.rounded())) fps"
        }
        return base
    }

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
