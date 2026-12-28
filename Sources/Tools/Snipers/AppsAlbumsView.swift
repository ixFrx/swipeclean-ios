import Photos
import SwiftUI

private struct AlbumBucketItem: Identifiable, Hashable, Sendable {
    let id: String // PHAssetCollection.localIdentifier
    let title: String
    let count: Int
    let coverAssetID: String?
    let isKnownApp: Bool
    let symbolName: String
    let accentRed: Double
    let accentGreen: Double
    let accentBlue: Double

    var accentColor: Color {
        Color(red: accentRed, green: accentGreen, blue: accentBlue)
    }
}

/// Smart Sniper A: Categorizes non-empty user/app albums into known Apps (WhatsApp, Snapchat, Instagram, etc.)
/// and Other Albums, opening straight into the full 120Hz Swipe Deck.
struct AppsAlbumsView: View {
    let libraryStore: PhotoLibraryStore

    @State private var appAlbums: [AlbumBucketItem] = []
    @State private var otherAlbums: [AlbumBucketItem] = []
    @State private var isLoading = true
    @State private var contextShrinkAlbum: AlbumBucketItem?
    @State private var contextDeckAlbum: AlbumBucketItem?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if isLoading {
                VStack(spacing: 14) {
                    ProgressView().tint(.white)
                    Text("Loading albums…")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.62))
                }
            } else if appAlbums.isEmpty && otherAlbums.isEmpty {
                VStack(spacing: 18) {
                    ContentUnavailableView(
                        "No App or Custom Albums",
                        systemImage: "rectangle.stack",
                        description: Text("No non-empty custom or app albums were found. Try Saved / No-GPS Junk to clean downloaded images & memes.")
                    )
                    .foregroundStyle(.white)

                    NavigationLink(value: SwipeDeckSource.noGPSJunk) {
                        Label("Open Saved / No-GPS Junk", systemImage: "arrow.down.circle.fill")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 12)
                            .background(Color.white, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            } else {
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 22) {
                        if !appAlbums.isEmpty {
                            albumGroupSection(title: "APPS", albums: appAlbums)
                        }

                        if !otherAlbums.isEmpty {
                            albumGroupSection(title: "OTHER ALBUMS", albums: otherAlbums)
                        }

                        // Helpful iOS Photos note + direct link to Saved / No-GPS Junk
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: "info.circle.fill")
                                    .font(.subheadline)
                                    .foregroundStyle(.white.opacity(0.5))
                                    .padding(.top, 1)
                                Text("iOS exposes albums created by apps such as WhatsApp, Snapchat, and Instagram. Media saved from browsers or apps that don't create albums can be cleaned quickly via Saved / No-GPS Junk.")
                                    .font(.caption)
                                    .foregroundStyle(.white.opacity(0.56))
                            }

                            NavigationLink(value: SwipeDeckSource.noGPSJunk) {
                                HStack(spacing: 8) {
                                    Image(systemName: "arrow.down.circle.fill")
                                        .foregroundStyle(Color(red: 1.0, green: 0.56, blue: 0.24))
                                    Text("Open Saved / No-GPS Junk")
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(.white)
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(.white.opacity(0.35))
                                }
                                .padding(12)
                                .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(14)
                        .background(Color(red: 0.075, green: 0.075, blue: 0.088), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.06), lineWidth: 1)
                        )
                    }
                    .padding(18)
                }
            }
        }
        .navigationTitle("Apps & Albums")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Color.black, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .navigationDestination(item: $contextShrinkAlbum) { album in
            BatchMediaShrinkView(
                scope: .album(localIdentifier: album.id, title: album.title),
                libraryStore: libraryStore
            )
        }
        .navigationDestination(item: $contextDeckAlbum) { album in
            SwipeSectionView(
                source: .album(localIdentifier: album.id, title: album.title),
                libraryStore: libraryStore
            )
        }
        .task {
            await loadAlbums()
        }
        .onChange(of: libraryStore.libraryChangeRevision) { _, _ in
            Task { await loadAlbums() }
        }
    }

    private func albumGroupSection(title: String, albums: [AlbumBucketItem]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.caption2.weight(.bold))
                .tracking(0.8)
                .foregroundStyle(.white.opacity(0.48))
                .padding(.horizontal, 4)

            VStack(spacing: 0) {
                ForEach(Array(albums.enumerated()), id: \.element.id) { index, album in
                    HStack(spacing: 8) {
                        NavigationLink(
                            value: SwipeDeckSource.album(localIdentifier: album.id, title: album.title)
                        ) {
                            HStack(spacing: 12) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                                        .fill(album.accentColor.opacity(0.18))
                                        .frame(width: 40, height: 40)
                                    Image(systemName: album.symbolName)
                                        .font(.system(size: 16, weight: .semibold))
                                        .foregroundStyle(album.accentColor)
                                }

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(album.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.white)
                                        .lineLimit(1)
                                    Text("\(album.count.formatted()) \(album.count == 1 ? "item" : "items")")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.white.opacity(0.55))
                                }

                                Spacer(minLength: 6)

                                if let coverID = album.coverAssetID {
                                    SniperMiniThumbnail(assetID: coverID, side: 38, cornerRadius: 8)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        // Quick per-album Batch Shrink shortcut (Photos + Videos)
                        NavigationLink(
                            value: BatchShrinkScope.album(localIdentifier: album.id, title: album.title)
                        ) {
                            Image(systemName: "arrow.down.right.and.arrow.up.left")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(Color(red: 0.34, green: 0.86, blue: 1.0))
                                .frame(width: 32, height: 32)
                                .background(Color(red: 0.14, green: 0.78, blue: 0.96).opacity(0.16), in: Circle())
                                .overlay(
                                    Circle()
                                        .strokeBorder(Color(red: 0.34, green: 0.86, blue: 1.0).opacity(0.32), lineWidth: 0.75)
                                )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Batch Shrink \(album.title)")

                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white.opacity(0.28))
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                    .contextMenu {
                        Button {
                            contextShrinkAlbum = album
                        } label: {
                            Label("Batch Shrink \(album.title)", systemImage: "square.stack.3d.down.right.fill")
                        }
                        Button {
                            contextDeckAlbum = album
                        } label: {
                            Label("Open Swipe Deck", systemImage: "rectangle.stack.fill")
                        }
                    }

                    if index < albums.count - 1 {
                        Divider()
                            .background(Color.white.opacity(0.08))
                            .padding(.leading, 66)
                    }
                }
            }
            .background(Color(red: 0.085, green: 0.085, blue: 0.098), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
            )
        }
    }

    private func loadAlbums() async {
        let fetched = await Task.detached(priority: .userInitiated) { () -> ([AlbumBucketItem], [AlbumBucketItem]) in
            let collections = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
            let countOptions = PHFetchOptions()
            countOptions.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
            countOptions.predicate = NSPredicate(
                format: "mediaType == %d OR mediaType == %d",
                PHAssetMediaType.image.rawValue,
                PHAssetMediaType.video.rawValue
            )

            var apps: [AlbumBucketItem] = []
            var others: [AlbumBucketItem] = []

            collections.enumerateObjects { collection, _, _ in
                let assets = PHAsset.fetchAssets(in: collection, options: countOptions)
                guard assets.count > 0 else { return }

                let title = collection.localizedTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
                let displayTitle = (title?.isEmpty == false) ? (title ?? "Album") : "Untitled Album"
                let match = Self.classifyKnownApp(title: displayTitle)

                let item = AlbumBucketItem(
                    id: collection.localIdentifier,
                    title: displayTitle,
                    count: assets.count,
                    coverAssetID: assets.firstObject?.localIdentifier,
                    isKnownApp: match != nil,
                    symbolName: match?.symbol ?? "folder.fill",
                    accentRed: match?.r ?? 0.35,
                    accentGreen: match?.g ?? 0.62,
                    accentBlue: match?.b ?? 1.0
                )

                if item.isKnownApp {
                    apps.append(item)
                } else {
                    others.append(item)
                }
            }

            apps.sort { $0.count > $1.count }
            others.sort { $0.count > $1.count }
            return (apps, others)
        }.value

        appAlbums = fetched.0
        otherAlbums = fetched.1
        isLoading = false
    }

    private nonisolated static func classifyKnownApp(title: String) -> (symbol: String, r: Double, g: Double, b: Double)? {
        let lower = title.lowercased()
        let rules: [(keywords: [String], symbol: String, r: Double, g: Double, b: Double)] = [
            (["whatsapp"], "message.fill", 0.18, 0.84, 0.45),
            (["snapchat"], "bolt.fill", 1.0, 0.84, 0.16),
            (["instagram"], "camera.fill", 0.96, 0.34, 0.62),
            (["telegram"], "paperplane.fill", 0.22, 0.68, 0.98),
            (["tiktok"], "music.note", 0.98, 0.28, 0.48),
            (["capcut", "inshot"], "film.fill", 0.46, 0.78, 1.0),
            (["messenger"], "bubble.left.and.bubble.right.fill", 0.36, 0.54, 1.0),
            (["twitter", " x"], "at", 0.62, 0.72, 0.88),
            (["reddit"], "flame.fill", 1.0, 0.42, 0.18),
            (["discord"], "headphones", 0.46, 0.50, 1.0),
            (["facebook"], "person.2.fill", 0.24, 0.54, 0.98),
            (["viber", "signal", "line", "wechat"], "bubble.left.fill", 0.58, 0.40, 0.98),
            (["lightroom", "snapseed", "vsco", "remini", "canva", "picsart", "faceapp", "bazaart", "pinterest"], "wand.and.stars", 0.22, 0.82, 0.76)
        ]

        if lower == "x" {
            return ("at", 0.62, 0.72, 0.88)
        }
        for rule in rules {
            if rule.keywords.contains(where: { lower.contains($0) }) {
                return (rule.symbol, rule.r, rule.g, rule.b)
            }
        }
        return nil
    }
}

/// Reusable pixel-exact mini thumbnail shared across Smart Sniper lists (Apps, Heavy Days, Places).
struct SniperMiniThumbnail: View {
    let assetID: String
    let side: CGFloat
    let cornerRadius: CGFloat

    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage?
    @State private var requestID: PHImageRequestID = PHInvalidImageRequestID

    var body: some View {
        ZStack {
            Color(red: 0.14, green: 0.14, blue: 0.16)
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: side, height: side)
                    .clipped()
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .onAppear { load() }
        .onDisappear { cancel() }
    }

    private func load() {
        guard image == nil else { return }
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [assetID], options: nil).firstObject else { return }
        let px = MediaCacheManager.pixelSize(for: CGSize(width: side, height: side), displayScale: displayScale)
        requestID = MediaCacheManager.shared.requestGridThumbnail(for: asset, targetPixelSize: px) { fetched in
            if let fetched { image = fetched }
        }
    }

    private func cancel() {
        if requestID != PHInvalidImageRequestID {
            MediaCacheManager.shared.cancelRequest(requestID)
            requestID = PHInvalidImageRequestID
        }
    }
}
