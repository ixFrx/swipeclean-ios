import Photos
import SwiftUI

private struct AlbumBucketItem: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let count: Int
    let coverAssetID: String?
    let isKnownApp: Bool
    let symbolName: String
    let accentHex: String

    var mediaBucket: MediaBucket {
        MediaBucket.albumBucket(
            localIdentifier: id,
            title: title,
            count: count,
            icon: symbolName,
            accentHex: accentHex
        )
    }
}

/// Upgraded Apps & Custom Albums hub — EVERY album opens straight into `UniversalBucketHubView`
/// with full Divide & Conquer Wave Planner, Smart Segregation, Browse Grid, Swipe Deck, and Quick Shrink!
struct AppsAlbumsView: View {
    let libraryStore: PhotoLibraryStore

    @State private var appAlbums: [AlbumBucketItem] = []
    @State private var otherAlbums: [AlbumBucketItem] = []
    @State private var isLoading = true
    @State private var contextWavesBucket: MediaBucket?
    @State private var contextDeckBucket: MediaBucket?

    var body: some View {
        ZStack {
            OLEDTheme.canvas.ignoresSafeArea()

            if isLoading {
                VStack(spacing: 14) {
                    ProgressView().tint(.white)
                    Text("Loading albums…").font(.subheadline).foregroundStyle(.white.opacity(0.62))
                }
            } else if appAlbums.isEmpty && otherAlbums.isEmpty {
                VStack(spacing: 18) {
                    ContentUnavailableView(
                        "No App or Custom Albums",
                        systemImage: "rectangle.stack",
                        description: Text("No non-empty custom or app albums were found. Try Saved / No-GPS Junk for downloaded saves & memes.")
                    )
                    .foregroundStyle(.white)

                    NavigationLink(value: AppRoute.savedJunk) {
                        Label("Open Saved / No-GPS Junk", systemImage: "arrow.down.circle.fill")
                            .font(.subheadline.weight(.bold)).foregroundStyle(.black)
                            .padding(.horizontal, 18).padding(.vertical, 12)
                            .background(Color.white, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            } else {
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 22) {
                        if !appAlbums.isEmpty {
                            albumGroup(title: "APPS", albums: appAlbums)
                        }
                        if !otherAlbums.isEmpty {
                            albumGroup(title: "OTHER ALBUMS", albums: otherAlbums)
                        }

                        VStack(alignment: .leading, spacing: 10) {
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: "info.circle.fill").font(.subheadline).foregroundStyle(.white.opacity(0.5))
                                Text("Tap any album to open its full Command Hub (Divide & Conquer, Sub-Folders, Grid, Swipe & Shrink). Apps without albums can be cleaned via Saved / No-GPS Junk.")
                                    .font(.caption).foregroundStyle(.white.opacity(0.56))
                            }

                            NavigationLink(value: AppRoute.savedJunk) {
                                HStack(spacing: 8) {
                                    Image(systemName: "arrow.down.circle.fill").foregroundStyle(OLEDTheme.amberAccent)
                                    Text("Open Saved / No-GPS Junk").font(.caption.weight(.bold)).foregroundStyle(.white)
                                    Spacer()
                                    Image(systemName: "chevron.right").font(.caption2.weight(.bold)).foregroundStyle(.white.opacity(0.35))
                                }
                                .padding(12)
                                .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(14)
                        .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))
                    }
                    .padding(18)
                }
            }
        }
        .navigationTitle("Apps & Albums")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Color.black, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .navigationDestination(item: $contextWavesBucket) { bucket in
            WavePlannerView(bucket: bucket, libraryStore: libraryStore)
        }
        .navigationDestination(item: $contextDeckBucket) { bucket in
            SwipeDeckView(bucket: bucket, libraryStore: libraryStore)
        }
        .task { await loadAlbums() }
        .onChange(of: libraryStore.libraryChangeRevision) { _, _ in
            Task { await loadAlbums() }
        }
    }

    private func albumGroup(title: String, albums: [AlbumBucketItem]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.caption2.weight(.bold)).tracking(0.8)
                .foregroundStyle(.white.opacity(0.48)).padding(.horizontal, 4)

            VStack(spacing: 0) {
                ForEach(Array(albums.enumerated()), id: \.element.id) { idx, album in
                    let bucket = album.mediaBucket
                    let accent = Color(hex: album.accentHex)

                    HStack(spacing: 8) {
                        NavigationLink(value: AppRoute.bucket(bucket)) {
                            HStack(spacing: 12) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                                        .fill(accent.opacity(0.18)).frame(width: 40, height: 40)
                                    Image(systemName: album.symbolName)
                                        .font(.system(size: 16, weight: .semibold)).foregroundStyle(accent)
                                }

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(album.title).font(.subheadline.weight(.semibold)).foregroundStyle(.white).lineLimit(1)
                                    Text("\(album.count.formatted()) \(album.count == 1 ? "item" : "items")")
                                        .font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.55))
                                }

                                Spacer(minLength: 6)

                                if let coverID = album.coverAssetID {
                                    SniperMiniThumbnail(assetID: coverID, side: 38, cornerRadius: 8)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        // Quick trailing Divide & Conquer Waves shortcut
                        NavigationLink(value: AppRoute.wavePlanner(bucket)) {
                            Image(systemName: "square.stack.3d.down.right.fill")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(OLEDTheme.cyanAccent)
                                .frame(width: 32, height: 32)
                                .background(OLEDTheme.cyanAccent.opacity(0.16), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Divide & Conquer \(album.title)")

                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.bold)).foregroundStyle(.white.opacity(0.28))
                    }
                    .padding(.horizontal, 14).padding(.vertical, 11)
                    .contextMenu {
                        Button { contextWavesBucket = bucket } label: {
                            Label("Divide & Conquer Waves", systemImage: "square.stack.3d.down.right.fill")
                        }
                        Button { contextDeckBucket = bucket } label: {
                            Label("Open Swipe Deck", systemImage: "hand.draw.fill")
                        }
                    }

                    if idx < albums.count - 1 {
                        Divider().background(Color.white.opacity(0.08)).padding(.leading, 66)
                    }
                }
            }
            .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))
        }
    }

    private func loadAlbums() async {
        let fetched = await Task.detached(priority: .userInitiated) { () -> ([AlbumBucketItem], [AlbumBucketItem]) in
            let collections = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
            let opts = PHFetchOptions()
            opts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
            opts.predicate = NSPredicate(
                format: "mediaType == %d OR mediaType == %d",
                PHAssetMediaType.image.rawValue,
                PHAssetMediaType.video.rawValue
            )

            var apps: [AlbumBucketItem] = []
            var others: [AlbumBucketItem] = []

            collections.enumerateObjects { col, _, _ in
                let assets = PHAsset.fetchAssets(in: col, options: opts)
                guard assets.count > 0 else { return }
                let raw = col.localizedTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
                let title = (raw?.isEmpty == false) ? (raw ?? "Album") : "Untitled Album"
                let match = Self.classifyApp(title: title)
                let item = AlbumBucketItem(
                    id: col.localIdentifier,
                    title: title,
                    count: assets.count,
                    coverAssetID: assets.firstObject?.localIdentifier,
                    isKnownApp: match != nil,
                    symbolName: match?.symbol ?? "folder.fill",
                    accentHex: match?.hex ?? "#599EFF"
                )
                if item.isKnownApp { apps.append(item) } else { others.append(item) }
            }

            apps.sort { $0.count > $1.count }
            others.sort { $0.count > $1.count }
            return (apps, others)
        }.value

        appAlbums = fetched.0
        otherAlbums = fetched.1
        isLoading = false
    }

    private nonisolated static func classifyApp(title: String) -> (symbol: String, hex: String)? {
        let lower = title.lowercased()
        let rules: [(keywords: [String], symbol: String, hex: String)] = [
            (["whatsapp"], "message.fill", "#2ED673"),
            (["snapchat"], "bolt.fill", "#FFD629"),
            (["instagram"], "camera.fill", "#F5579E"),
            (["telegram"], "paperplane.fill", "#38ADFA"),
            (["tiktok"], "music.note", "#FA477A"),
            (["capcut", "inshot"], "film.fill", "#75C7FF"),
            (["messenger"], "bubble.left.and.bubble.right.fill", "#5C8AFF"),
            (["twitter", " x"], "at", "#9EB8E0"),
            (["reddit"], "flame.fill", "#FF6B2E"),
            (["discord"], "headphones", "#7580FF"),
            (["facebook"], "person.2.fill", "#3D8AFA"),
            (["viber", "signal", "line", "wechat"], "bubble.left.fill", "#9466FA"),
            (["pinterest", "lightroom", "snapseed", "vsco", "remini", "canva", "picsart"], "wand.and.stars", "#38D1C2")
        ]
        if lower == "x" { return ("at", "#9EB8E0") }
        for r in rules where r.keywords.contains(where: { lower.contains($0) }) {
            return (r.symbol, r.hex)
        }
        return nil
    }
}

/// Reusable pixel-exact mini thumbnail shared across Sub-Folders, Apps, Heavy Days, and Places.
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
                Image(uiImage: image).resizable().aspectRatio(contentMode: .fill)
                    .frame(width: side, height: side).clipped()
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
