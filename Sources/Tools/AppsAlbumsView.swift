import Photos
import SwiftUI

/// Full Apps & Custom Albums list pushed from the Folders tab.
/// Loads albums stably into `@State` ONCE (never tears down rows mid-navigation on library changes!),
/// and pushes lightweight deterministic `AppRoute.bucket` routes so back navigation never bounces back.
struct AppsAlbumsView: View {
    let libraryStore: PhotoLibraryStore

    @EnvironmentObject private var languageManager: AppLanguageManager

    @State private var appAlbums: [FolderAlbumRow] = []
    @State private var otherAlbums: [FolderAlbumRow] = []
    @State private var isLoading = true
    @State private var hasLoadedOnce = false
    @State private var contextWavesBucket: MediaBucket?
    @State private var contextDeckBucket: MediaBucket?

    var body: some View {
        let _ = languageManager.language
        ZStack {
            OLEDTheme.canvas.ignoresSafeArea()

            if isLoading && appAlbums.isEmpty && otherAlbums.isEmpty {
                VStack(spacing: 14) {
                    ProgressView().tint(.white)
                    Text(L10n.pick("Loading albums…", ar: "جارٍ تحميل الألبومات…")).font(.subheadline).foregroundStyle(.white.opacity(0.62))
                }
            } else if appAlbums.isEmpty && otherAlbums.isEmpty {
                VStack(spacing: 18) {
                    ContentUnavailableView(
                        L10n.pick("No App or Custom Albums", ar: "لا توجد ألبومات تطبيقات أو ألبومات مخصصة"),
                        systemImage: "rectangle.stack",
                        description: Text(L10n.pick(
                            "No non-empty custom or app albums were found. Try Saved & Downloaded for web saves and memes.",
                            ar: "لم يُعثر على ألبومات غير فارغة. جرّب «المحفوظات والتنزيلات» لتنظيف الصور المحفوظة."
                        ))
                    )
                    .foregroundStyle(.white)

                    NavigationLink(value: AppRoute.savedJunk) {
                        Label(L10n.pick("Open Saved & Downloaded", ar: "فتح المحفوظات والتنزيلات"), systemImage: "arrow.down.circle.fill")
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
                            albumGroup(title: L10n.pick("Apps", ar: "التطبيقات"), albums: appAlbums)
                        }
                        if !otherAlbums.isEmpty {
                            albumGroup(title: L10n.pick("Other Albums", ar: "ألبومات أخرى"), albums: otherAlbums)
                        }

                        VStack(alignment: .leading, spacing: 10) {
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: "info.circle.fill").font(.subheadline).foregroundStyle(.white.opacity(0.5))
                                Text(L10n.pick(
                                    "Tap any album to shrink, swipe, browse in grid, or break down into smaller folders. Apps without albums can be cleaned via Saved & Downloaded.",
                                    ar: "اضغط أي ألبوم للضغط أو التصفح السريع أو تقسيمه لمجلدات أصغر. التطبيقات التي لا تملك ألبوماً يمكن تنظيفها من «المحفوظات والتنزيلات»."
                                ))
                                    .font(.caption).foregroundStyle(.white.opacity(0.56))
                            }

                            NavigationLink(value: AppRoute.savedJunk) {
                                HStack(spacing: 8) {
                                    Image(systemName: "arrow.down.circle.fill").foregroundStyle(OLEDTheme.amberAccent)
                                    Text(L10n.pick("Open Saved & Downloaded", ar: "فتح المحفوظات والتنزيلات")).font(.caption.weight(.bold)).foregroundStyle(.white)
                                    Spacer()
                                    Image(systemName: "chevron.forward").font(.caption2.weight(.bold)).foregroundStyle(.white.opacity(0.35))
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
                    .padding(16)
                }
                .refreshable { await loadAlbums() }
            }
        }
        .navigationTitle(L10n.pick("Apps & Albums", ar: "التطبيقات والألبومات"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Color.black, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .navigationDestination(item: $contextWavesBucket) { bucket in
            WavePlannerView(bucket: bucket, libraryStore: libraryStore)
        }
        .navigationDestination(item: $contextDeckBucket) { bucket in
            SwipeDeckView(bucket: bucket, libraryStore: libraryStore)
        }
        .task {
            guard !hasLoadedOnce else { return }
            hasLoadedOnce = true
            await loadAlbums()
        }
    }

    private func albumGroup(title: String, albums: [FolderAlbumRow]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.headline.weight(.bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 2)

            VStack(spacing: 0) {
                ForEach(Array(albums.enumerated()), id: \.element.id) { idx, album in
                    let bucket = album.mediaBucket
                    let accent = Color(hex: album.accentHex)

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
                                Text(L10n.countItems(album.count))
                                    .font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.55))
                            }

                            Spacer(minLength: 6)

                            if let coverID = album.coverAssetID {
                                SniperMiniThumbnail(assetID: coverID, side: 38, cornerRadius: 8)
                            }

                            Image(systemName: "chevron.forward")
                                .font(.caption.weight(.bold)).foregroundStyle(.white.opacity(0.28))
                        }
                        .padding(.horizontal, 14).padding(.vertical, 11)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button { contextWavesBucket = bucket } label: {
                            Label(L10n.t("Split Into Waves"), systemImage: "square.stack.3d.down.right.fill")
                        }
                        Button { contextDeckBucket = bucket } label: {
                            Label(L10n.pick("Swipe to Clean", ar: "التصفح للتنظيف"), systemImage: "hand.draw.fill")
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
        isLoading = true
        defer { isLoading = false }
        let all = await FolderAlbumLoader.fetchAllNonEmptyAlbums()
        guard !Task.isCancelled else { return }
        appAlbums = all.filter(\.isKnownApp)
        otherAlbums = all.filter { !$0.isKnownApp }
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
