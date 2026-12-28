import QuickLookThumbnailing
import SwiftUI

/// Renders crisp native QuickLook thumbnails via `QLThumbnailGenerator`
/// with a color-coded SF Symbol fallback for archives and non-visual documents.
struct FileThumbnailView: View {
    let item: ScannedFileItem
    let size: CGSize
    let cornerRadius: CGFloat

    @Environment(\.displayScale) private var displayScale
    @State private var thumbnail: UIImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(Color(red: 0.11, green: 0.11, blue: 0.13))

            if let thumbnail {
                Image(uiImage: thumbnail)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: size.width, maxHeight: size.height)
            } else {
                VStack(spacing: size.height > 120 ? 12 : 4) {
                    Image(systemName: item.fallbackSymbol)
                        .font(.system(size: size.height > 120 ? 52 : 20, weight: .semibold))
                        .foregroundStyle(item.badgeColor)

                    if size.height > 120 {
                        Text(item.categoryBadge)
                            .font(.caption.weight(.heavy).monospaced())
                            .foregroundStyle(.white.opacity(0.82))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(item.badgeColor.opacity(0.20), in: Capsule())
                    }
                }
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .task(id: "\(item.id)|\(Int(size.width))x\(Int(size.height))") {
            await generateThumbnail()
        }
    }

    private func generateThumbnail() async {
        guard size.width > 1, size.height > 1 else { return }
        let request = QLThumbnailGenerator.Request(
            fileAt: item.url,
            size: size,
            scale: displayScale,
            representationTypes: .thumbnail
        )
        do {
            let representation = try await QLThumbnailGenerator.shared.generateBestRepresentation(for: request)
            guard !Task.isCancelled else { return }
            thumbnail = representation.uiImage
        } catch {
            // Fall back cleanly to the SF Symbol file badge.
        }
    }
}
