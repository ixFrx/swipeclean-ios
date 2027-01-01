import Photos
import SwiftUI

/// Tab 2 (**Folders**): Everything organized calmly in one searchable hub so Home stays uncluttered.
/// 1. Apps & Albums (loaded stably into `@State` — tapping pushes lightweight deterministic `AppRoute.bucket`, ZERO bounce-back!)
/// 2. By Year (horizontal cards formatted with `String(year)` — ZERO commas!)
/// 3. Special Media Types (ONLY shows types with `> 0` items!)
/// 4. Smart Finds (Heavy Days, Places, Saved & Downloaded)
struct FoldersHubView: View {
    let libraryStore: PhotoLibraryStore

    @EnvironmentObject private var languageManager: AppLanguageManager
    @State private var searchText: String = ""
    @State private var albums: [FolderAlbumRow] = []
    @State private var cachedCities: [String] = []
    @State private var isLoadingAlbums = true
    @State private var hasLoadedOnce = false

    private var query: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private var filteredAlbums: [FolderAlbumRow] {
        guard !query.isEmpty else { return albums }
        return albums.filter { $0.title.lowercased().contains(query) }
    }

    private var filteredYears: [YearBucketSummary] {
        guard !query.isEmpty else { return libraryStore.yearSummaries }
        return libraryStore.yearSummaries.filter { String($0.year).contains(query) }
    }

    private var nonEmptySpecialTypes: [MediaBucket] {
        MediaBucket.specialMediaTypeBuckets.filter { bucket in
            let count = libraryStore.count(for: bucket.bucketKind)
            guard count > 0 else { return false }
            if !query.isEmpty {
                let localizedTitle = L10n.localizeBucketTitle(bucket.title).lowercased()
                let localizedSub = L10n.t(bucket.subtitle).lowercased()
                return bucket.title.lowercased().contains(query)
                    || bucket.subtitle.lowercased().contains(query)
                    || localizedTitle.contains(query)
                    || localizedSub.contains(query)
            }
            return true
        }
    }

    private var matchingCities: [String] {
        guard !query.isEmpty else { return [] }
        return cachedCities.filter { $0.lowercased().contains(query) }
    }

    var body: some View {
        let _ = languageManager.language
        NavigationStack {
            ZStack {
                OLEDTheme.canvas.ignoresSafeArea()

                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 24) {
                        if !matchingCities.isEmpty {
                            matchingCitiesSection
                        }

                        albumsSection

                        if !filteredYears.isEmpty {
                            byYearSection
                        }

                        if !nonEmptySpecialTypes.isEmpty {
                            specialMediaTypesSection
                        }

                        if query.isEmpty || "heavy days places saved downloaded junk الأيام الأثقل المواقع الأماكن المحفوظة".contains(query) {
                            smartFindsSection
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 32)
                }
                .refreshable {
                    await loadFoldersData()
                }
            }
            .navigationTitle(L10n.t("Folders"))
            .navigationBarTitleDisplayMode(.large)
            .toolbarBackground(Color.black, for: .navigationBar)
            .searchable(text: $searchText, prompt: L10n.pick("Search albums, years, or cities...", ar: "ابحث في الألبومات أو السنوات أو المدن…"))
            .withAppRouteDestinations(libraryStore: libraryStore)
            // Load once on first appearance (never overwrite active list mid-navigation on libraryChangeRevision!)
            .task {
                guard !hasLoadedOnce else { return }
                hasLoadedOnce = true
                await loadFoldersData()
            }
        }
    }

    // MARK: - 1. Apps & Albums

    private var albumsSection: some View {
        let previewLimit = query.isEmpty ? 6 : filteredAlbums.count
        let visibleAlbums = Array(filteredAlbums.prefix(previewLimit))

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L10n.t("Apps & Albums"))
                    .font(.headline.weight(.bold))
                    .foregroundStyle(.white)
                Spacer()
                if filteredAlbums.count > 6 && query.isEmpty {
                    NavigationLink(value: AppRoute.appsAlbums) {
                        Text(L10n.pick("See All (\(L10n.num(filteredAlbums.count)))", ar: "عرض الكل (\(L10n.num(filteredAlbums.count)))"))
                            .font(.caption.weight(.bold))
                            .foregroundStyle(OLEDTheme.cyanAccent)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 2)

            if isLoadingAlbums && albums.isEmpty {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small).tint(.white.opacity(0.6))
                    Text(L10n.pick("Loading albums…", ar: "جارٍ تحميل الألبومات…"))
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.56))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 20)
                .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            } else if visibleAlbums.isEmpty {
                Text(query.isEmpty
                    ? L10n.pick("No app or custom albums found.", ar: "لم يتم العثور على ألبومات تطبيقات أو ألبومات خاصة.")
                    : L10n.pick("No albums match \"\(searchText)\".", ar: "لا توجد ألبومات مطابقة لـ «\(searchText)»."))
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.52))
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(visibleAlbums.enumerated()), id: \.element.id) { idx, album in
                        NavigationLink(value: AppRoute.bucket(album.mediaBucket)) {
                            HStack(spacing: 12) {
                                let accent = Color(hex: album.accentHex)
                                ZStack {
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(accent.opacity(0.18))
                                        .frame(width: 38, height: 38)
                                    Image(systemName: album.symbolName)
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(accent)
                                }

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(album.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.white)
                                        .lineLimit(1)
                                    Text(L10n.countItems(album.count))
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.white.opacity(0.55))
                                }

                                Spacer(minLength: 6)

                                if let coverID = album.coverAssetID {
                                    SniperMiniThumbnail(assetID: coverID, side: 36, cornerRadius: 8)
                                }

                                Image(systemName: "chevron.forward")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(.white.opacity(0.28))
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 11)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        if idx < visibleAlbums.count - 1 {
                            Divider().background(Color.white.opacity(0.08)).padding(.leading, 64)
                        }
                    }

                    if filteredAlbums.count > 6 && query.isEmpty {
                        Divider().background(Color.white.opacity(0.08))
                        NavigationLink(value: AppRoute.appsAlbums) {
                            HStack {
                                Text(L10n.pick("View All \(L10n.num(filteredAlbums.count)) Albums", ar: "عرض كل الألبومات (\(L10n.num(filteredAlbums.count)))"))
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(OLEDTheme.cyanAccent)
                                Spacer()
                                Image(systemName: "chevron.forward")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(OLEDTheme.cyanAccent.opacity(0.75))
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))
            }
        }
    }

    // MARK: - 2. By Year (Strictly `String(year)` — ZERO commas!)

    private var byYearSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.t("By Year"))
                .font(.headline.weight(.bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 2)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(filteredYears) { summary in
                        let bucket = MediaBucket.yearBucket(
                            summary.year,
                            count: summary.itemCount,
                            bytes: summary.totalBytes
                        )
                        NavigationLink(value: AppRoute.bucket(bucket)) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(L10n.year(summary.year))
                                    .font(.headline.weight(.heavy).monospacedDigit())
                                    .foregroundStyle(.white)
                                Text(L10n.countItems(summary.itemCount))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.white.opacity(0.58))
                                if summary.totalBytes > 0 {
                                    Text(ByteSizeFormatter.formatGigabytes(summary.totalBytes))
                                        .font(.caption2.weight(.bold).monospacedDigit())
                                        .foregroundStyle(OLEDTheme.cyanAccent)
                                }
                            }
                            .frame(minWidth: 96, alignment: .leading)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                            .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))
                        }
                        .buttonStyle(CardPressStyle())
                    }
                }
            }
        }
    }

    // MARK: - 3. Special Media Types (ONLY > 0 items shown!)

    private var specialMediaTypesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.t("Special Media Types"))
                .font(.headline.weight(.bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 2)

            VStack(spacing: 0) {
                ForEach(Array(nonEmptySpecialTypes.enumerated()), id: \.element.id) { idx, bucket in
                    let count = libraryStore.count(for: bucket.bucketKind)
                    NavigationLink(value: AppRoute.bucket(bucket)) {
                        HStack(spacing: 12) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(bucket.accentColor.opacity(0.18))
                                    .frame(width: 36, height: 36)
                                Image(systemName: bucket.icon)
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(bucket.accentColor)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(L10n.localizeBucketTitle(bucket.title))
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                                Text(L10n.t(bucket.subtitle))
                                    .font(.caption)
                                    .foregroundStyle(.white.opacity(0.52))
                            }
                            Spacer()
                            Text(L10n.num(count))
                                .font(.caption.weight(.bold).monospacedDigit())
                                .foregroundStyle(.white.opacity(0.72))
                            Image(systemName: "chevron.forward")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.white.opacity(0.28))
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 11)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if idx < nonEmptySpecialTypes.count - 1 {
                        Divider().background(Color.white.opacity(0.08)).padding(.leading, 62)
                    }
                }
            }
            .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))
        }
    }

    // MARK: - 4. Smart Finds

    private var smartFindsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.t("Smart Finds"))
                .font(.headline.weight(.bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 2)

            VStack(spacing: 0) {
                NavigationLink(value: AppRoute.heavyDays) {
                    smartFindRow(
                        title: L10n.t("Heavy Days"),
                        subtitle: L10n.pick("Days with the most photos and videos", ar: "الأيام التي تحتوي على أكبر عدد من الصور والفيديوهات"),
                        icon: "flame.fill",
                        accent: OLEDTheme.coralAccent
                    )
                }.buttonStyle(.plain)

                Divider().background(Color.white.opacity(0.08)).padding(.leading, 62)

                NavigationLink(value: AppRoute.places) {
                    smartFindRow(
                        title: L10n.t("Places Sniper"),
                        subtitle: L10n.pick("Photos and videos grouped by city", ar: "الصور والفيديوهات مجمّعة حسب المدينة"),
                        icon: "mappin.and.ellipse",
                        accent: OLEDTheme.emeraldAccent
                    )
                }.buttonStyle(.plain)

                Divider().background(Color.white.opacity(0.08)).padding(.leading, 62)

                NavigationLink(value: AppRoute.savedJunk) {
                    smartFindRow(
                        title: L10n.pick("Saved & Downloaded", ar: "المحفوظة والمنزّلة"),
                        subtitle: L10n.pick("Memes and saved files without camera location", ar: "صور محفوظة وميمز بدون بيانات كاميرا"),
                        icon: "arrow.down.circle.fill",
                        accent: OLEDTheme.amberAccent
                    )
                }.buttonStyle(.plain)
            }
            .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))
        }
    }

    private var matchingCitiesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.pick("Matching Places", ar: "الأماكن المطابقة"))
                .font(.headline.weight(.bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 2)

            NavigationLink(value: AppRoute.places) {
                HStack(spacing: 12) {
                    Image(systemName: "mappin.and.ellipse")
                        .foregroundStyle(OLEDTheme.emeraldAccent)
                    Text(matchingCities.prefix(3).joined(separator: " • "))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Spacer()
                    Text(L10n.pick("Open Places", ar: "عرض الأماكن"))
                        .font(.caption.weight(.bold))
                        .foregroundStyle(OLEDTheme.cyanAccent)
                }
                .padding(14)
                .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))
            }
            .buttonStyle(.plain)
        }
    }

    private func smartFindRow(title: String, subtitle: String, icon: String, accent: Color) -> some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(accent.opacity(0.18))
                    .frame(width: 36, height: 36)
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(accent)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.54))
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            Image(systemName: "chevron.forward")
                .font(.caption.weight(.bold))
                .foregroundStyle(.white.opacity(0.28))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
    }

    // MARK: - Data Loading

    private func loadFoldersData() async {
        isLoadingAlbums = true
        defer { isLoadingAlbums = false }

        async let loadedAlbums = FolderAlbumLoader.fetchAllNonEmptyAlbums()
        async let loadedPlaces = libraryStore.placesCacheStore.loadAll()

        let fetchedAlbums = await loadedAlbums
        let placesMap = await loadedPlaces
        guard !Task.isCancelled else { return }

        albums = fetchedAlbums
        cachedCities = Array(Set(placesMap.values)).sorted()
    }
}

/// Shared lightweight album row model used by both `FoldersHubView` and `AppsAlbumsView`.
struct FolderAlbumRow: Identifiable, Hashable, Sendable {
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

enum FolderAlbumLoader {
    static func fetchAllNonEmptyAlbums() async -> [FolderAlbumRow] {
        await Task.detached(priority: .userInitiated) {
            let collections = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
            let opts = PHFetchOptions()
            opts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
            opts.predicate = NSPredicate(
                format: "mediaType == %d OR mediaType == %d",
                PHAssetMediaType.image.rawValue,
                PHAssetMediaType.video.rawValue
            )

            var apps: [FolderAlbumRow] = []
            var others: [FolderAlbumRow] = []

            collections.enumerateObjects { col, _, _ in
                let assets = PHAsset.fetchAssets(in: col, options: opts)
                guard assets.count > 0 else { return }
                let raw = col.localizedTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
                let title = (raw?.isEmpty == false) ? (raw ?? "Album") : "Untitled Album"
                let match = Self.classifyApp(title: title)
                let row = FolderAlbumRow(
                    id: col.localIdentifier,
                    title: title,
                    count: assets.count,
                    coverAssetID: assets.firstObject?.localIdentifier,
                    isKnownApp: match != nil,
                    symbolName: match?.symbol ?? "folder.fill",
                    accentHex: match?.hex ?? "#599EFF"
                )
                if row.isKnownApp { apps.append(row) } else { others.append(row) }
            }

            apps.sort { $0.count > $1.count }
            others.sort { $0.count > $1.count }
            return apps + others
        }.value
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
            (["pinterest", "lightroom", "snapseed", "vsco", "remini", "canva", "picsart"], "wand.and.stars", "#38D1C2"),
            (["shrunk screenshots"], "camera.viewfinder", "#38E0B4"),
            (["shrunk recordings"], "record.circle.fill", "#FF576B")
        ]
        if lower == "x" { return ("at", "#9EB8E0") }
        for r in rules where r.keywords.contains(where: { lower.contains($0) }) {
            return (r.symbol, r.hex)
        }
        return nil
    }
}
