import SwiftUI

private enum BucketFolderSortMode: String, CaseIterable, Identifiable {
    case smartDefault
    case largest
    case bloatRate

    var id: String { rawValue }

    var title: String {
        switch self {
        case .smartDefault: return L10n.pick("Default", ar: "الافتراضي")
        case .largest: return L10n.t("Largest")
        case .bloatRate: return L10n.t("Bloat Rate (MB/min)")
        }
    }

    var shortTitle: String {
        switch self {
        case .smartDefault: return L10n.pick("Default", ar: "الافتراضي")
        case .largest: return L10n.t("Largest")
        case .bloatRate: return L10n.isArabic ? "MB/دقيقة" : "MB/min"
        }
    }
}

/// Redesigned, calm, Apple-grade folder detail screen replacing `UniversalBucketHubView`.
/// Works identically for Videos, Photos, Screenshots, Screen Recordings, Albums, Years, Smart Finds,
/// and sub-folders (max 2 levels deep with zero self-loops and <50 ms instant breakdowns!):
/// 1. Native iOS Back Navigation + optional breadcrumb trail (`Videos › 1080p 30fps`) + compact Trash pill
/// 2. Simple Summary Banner (`11,602 videos • 73.8 GB` + `~19.8 GB can likely be saved`)
/// 3. Clear Action Hierarchy:
///    - 1 Prominent Full-Width Primary Accent Button (`Shrink Videos` / `Shrink Photos` / etc. → `ShrinkHubSheet`)
///    - 2 Clean Secondary Buttons Side-by-Side (`Swipe to Clean` & `Select in Grid`)
/// 4. Plain-English **Break Down Further** section (ONLY when `depth < 2` and ≥ 1 valid dimension splits into ≥ 2 folders)
struct BucketDetailView: View {
    let bucket: MediaBucket
    let libraryStore: PhotoLibraryStore
    var isEmbedded: Bool = false

    @EnvironmentObject private var languageManager: AppLanguageManager
    @State private var telemetry: BucketTelemetry = .empty
    @State private var resolvedAssetIDs: [String] = []
    @State private var segregation: BucketSegregationSnapshot = .empty
    @State private var selectedDimension: SegregationDimension?
    @State private var folderSortMode: BucketFolderSortMode = .smartDefault
    @State private var isLoading = true
    @State private var showShrinkHubSheet = false
    @State private var showTrashSheet = false

    private var activeMediaScope: CompressionMediaScope {
        if telemetry.totalItems > 0 {
            return telemetry.resolvedMediaScope
        }
        return bucket.effectiveMediaScope
    }

    private var primaryShrinkTitle: String {
        bucket.shrinkActionTitle(
            videoCount: telemetry.videoCount,
            photoCount: telemetry.photoCount,
            screenRecordingCount: telemetry.screenRecordingCount
        )
    }

    private var hasVideosInBucket: Bool {
        telemetry.videoCount > 0 || activeMediaScope != .photosOnly
    }

    private var availableFolderSortModes: [BucketFolderSortMode] {
        hasVideosInBucket ? BucketFolderSortMode.allCases : [.smartDefault, .largest]
    }

    private var displayedFolders: [SegregatedSubFolder] {
        guard let dim = selectedDimension else { return [] }
        let base = segregation.foldersByDimension[dim] ?? []
        switch folderSortMode {
        case .smartDefault:
            return base
        case .largest:
            return base.sorted { $0.totalBytes > $1.totalBytes }
        case .bloatRate:
            return base.sorted { lhs, rhs in
                let lr = lhs.averageVideoBloatRateMBPerMin ?? -1
                let rr = rhs.averageVideoBloatRateMBPerMin ?? -1
                if lr != rr { return lr > rr }
                return lhs.totalBytes > rhs.totalBytes
            }
        }
    }

    var body: some View {
        let _ = languageManager.language
        ZStack {
            OLEDTheme.canvas.ignoresSafeArea()

            if isLoading && telemetry.totalItems == 0 {
                VStack(spacing: 14) {
                    ProgressView().tint(bucket.accentColor)
                    Text(L10n.pick("Loading \(bucket.displayTitle)…", ar: "جارٍ تحميل \(bucket.displayTitle)…"))
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.65))
                }
            } else if telemetry.totalItems == 0 {
                ContentUnavailableView(
                    L10n.pick("Nothing in \(bucket.displayTitle)", ar: "لا توجد عناصر في \(bucket.displayTitle)"),
                    systemImage: bucket.icon,
                    description: Text(L10n.pick(
                        "There are no photos or videos in this folder right now.",
                        ar: "لا توجد صور أو فيديوهات في هذا المجلد حالياً."
                    ))
                )
                .foregroundStyle(.white)
            } else {
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 20) {
                        if let breadcrumb = bucket.displayBreadcrumb {
                            Text(breadcrumb)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.55))
                                .lineLimit(2)
                                .padding(.horizontal, 4)
                        }

                        summaryBanner
                        actionHierarchySection

                        if bucket.depth < MediaBucket.maxDepth && !segregation.availableDimensions.isEmpty {
                            breakDownFurtherSection
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    .padding(.bottom, 36)
                }
                .refreshable {
                    await loadBucketSnapshot(forceRefresh: true)
                }
            }
        }
        .navigationTitle(isEmbedded ? L10n.t("Saved & Downloaded") : bucket.displayTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Color.black, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    HapticsManager.shared.buttonTap()
                    showTrashSheet = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "trash.fill")
                            .font(.caption2.weight(.bold))
                        Text(L10n.num(libraryStore.trashCount))
                            .font(.caption.weight(.bold).monospacedDigit())
                    }
                    .foregroundStyle(libraryStore.trashCount > 0 ? .white : .white.opacity(0.60))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        libraryStore.trashCount > 0 ? OLEDTheme.coralAccent : OLEDTheme.elevatedSurface,
                        in: Capsule()
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .sheet(isPresented: $showTrashSheet, onDismiss: {
            Task { await loadBucketSnapshot(forceRefresh: true) }
        }) {
            TrashReviewSheet(libraryStore: libraryStore)
                .applyAppLanguage()
        }
        .sheet(isPresented: $showShrinkHubSheet) {
            ShrinkHubSheet(
                bucket: bucket,
                assetIDs: resolvedAssetIDs,
                mediaScope: activeMediaScope,
                libraryStore: libraryStore,
                onDidFinishWork: {
                    Task { await loadBucketSnapshot(forceRefresh: true) }
                }
            )
            .applyAppLanguage()
        }
        // Keyed strictly on bucket.id so background indexing ticks NEVER cancel or restart loading!
        .task(id: bucket.id) {
            await loadBucketSnapshot(forceRefresh: false)
        }
    }

    // MARK: - 1. Simple Summary Banner

    private var summaryBanner: some View {
        let noun = bucket.itemNoun(count: telemetry.totalItems, scope: activeMediaScope).lowercased()
        let reviewedPct = Int((telemetry.reviewedFraction * 100).rounded())

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 13) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(bucket.accentColor.opacity(0.18))
                        .frame(width: 48, height: 48)
                    Image(systemName: bucket.icon)
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(bucket.accentColor)
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text("\(L10n.num(telemetry.totalItems)) \(noun)")
                            .font(.headline.weight(.bold).monospacedDigit())
                            .foregroundStyle(.white)
                        if telemetry.totalBytes > 0 {
                            Text("•")
                                .foregroundStyle(.white.opacity(0.35))
                            Text(ByteSizeFormatter.formatGigabytes(telemetry.totalBytes))
                                .font(.headline.weight(.bold).monospacedDigit())
                                .foregroundStyle(.white)
                        }
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)

                    if telemetry.estimatedReclaimableBytes > 50_000_000 {
                        Label(
                            L10n.pick(
                                "~\(ByteSizeFormatter.formatGigabytes(telemetry.estimatedReclaimableBytes)) can likely be saved",
                                ar: "يمكن توفير ~\(ByteSizeFormatter.formatGigabytes(telemetry.estimatedReclaimableBytes)) تقريباً"
                            ),
                            systemImage: "sparkles"
                        )
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(OLEDTheme.emeraldAccent)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    } else if libraryStore.isIndexingLibrary && telemetry.totalBytes == 0 {
                        Text(L10n.pick("Calculating sizes in background…", ar: "جارٍ حساب الأحجام في الخلفية…"))
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.55))
                    }

                    Text(L10n.pick(
                        "\(L10n.num(telemetry.shrunkCount)) already shrunk • \(reviewedPct)% reviewed",
                        ar: "\(L10n.num(telemetry.shrunkCount)) مضغوط مسبقاً • \(reviewedPct)% تمت مراجعتها"
                    ))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.52))
                }

                Spacer(minLength: 0)
            }
        }
        .padding(16)
        .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(OLEDTheme.hairline, lineWidth: 1)
        )
    }

    // MARK: - 2. Clear Action Hierarchy (1 Primary + 2 Secondary)

    private var actionHierarchySection: some View {
        VStack(spacing: 10) {
            // Prominent Full-Width Primary Accent Button
            Button {
                HapticsManager.shared.buttonTap()
                showShrinkHubSheet = true
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "sparkles")
                        .font(.body.weight(.bold))
                    Text(primaryShrinkTitle)
                        .font(.headline.weight(.bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                    Spacer()
                    Text(L10n.pick("Quick or Waves", ar: "سريع أو دفعات"))
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.black.opacity(0.70))
                        .lineLimit(1)
                    Image(systemName: "chevron.forward")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.black.opacity(0.70))
                }
                .foregroundStyle(.black)
                .padding(.horizontal, 18)
                .frame(maxWidth: .infinity, minHeight: 56)
                .background(
                    LinearGradient(
                        colors: [OLEDTheme.cyanAccent, OLEDTheme.emeraldAccent],
                        startPoint: .leading,
                        endPoint: .trailing
                    ),
                    in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                )
            }
            .buttonStyle(CardPressStyle())

            // Two Clean Secondary Buttons Side-by-Side
            HStack(spacing: 10) {
                NavigationLink(value: AppRoute.swipeDeck(bucket)) {
                    HStack(spacing: 8) {
                        Image(systemName: "hand.draw.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(bucket.accentColor)
                        Text(L10n.pick("Swipe to Clean", ar: "تنظيف بالسحب"))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.80)
                    }
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))
                }
                .buttonStyle(CardPressStyle())

                NavigationLink(value: AppRoute.gridBrowser(bucket)) {
                    HStack(spacing: 8) {
                        Image(systemName: "square.grid.3x3.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(OLEDTheme.violetAccent)
                        Text(L10n.pick("Select in Grid", ar: "تحديد من الشبكة"))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.80)
                    }
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))
                }
                .buttonStyle(CardPressStyle())
            }
        }
    }

    // MARK: - 3. Plain-English "Break Down Further" Section (0 ms Cached Tab Switching)

    private var breakDownFurtherSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(L10n.pick("Break Down Further", ar: "تقسيم المجلد أكثر"))
                    .font(.headline.weight(.bold))
                    .foregroundStyle(.white)
                Spacer()

                Menu {
                    ForEach(availableFolderSortModes) { mode in
                        Button {
                            HapticsManager.shared.buttonTap()
                            folderSortMode = mode
                        } label: {
                            if folderSortMode == mode {
                                Label(mode.title, systemImage: "checkmark")
                            } else {
                                Text(mode.title)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.up.arrow.down")
                            .font(.system(size: 10, weight: .bold))
                        Text(folderSortMode.shortTitle)
                            .font(.caption2.weight(.bold))
                    }
                    .foregroundStyle(folderSortMode == .bloatRate ? OLEDTheme.amberAccent : .white.opacity(0.82))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(
                        folderSortMode == .bloatRate ? OLEDTheme.amberAccent.opacity(0.16) : OLEDTheme.elevatedSurface,
                        in: Capsule()
                    )
                }

                Text(L10n.num(displayedFolders.count))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.48))
            }
            .padding(.horizontal, 2)

            // Valid, unused dimension filter pills only
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(segregation.availableDimensions) { dim in
                        let isSelected = (selectedDimension == dim)
                        Button {
                            HapticsManager.shared.buttonTap()
                            selectedDimension = dim
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: dim.systemImage)
                                    .font(.caption2.weight(.bold))
                                Text(dim.title)
                                    .font(.caption.weight(.bold))
                            }
                            .foregroundStyle(isSelected ? .black : .white.opacity(0.85))
                            .padding(.horizontal, 13)
                            .padding(.vertical, 8)
                            .background(
                                isSelected ? Color.white : OLEDTheme.cardSurface,
                                in: Capsule()
                            )
                            .overlay(
                                Capsule().strokeBorder(isSelected ? Color.clear : OLEDTheme.hairline, lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            VStack(spacing: 0) {
                ForEach(Array(displayedFolders.enumerated()), id: \.element.id) { idx, folder in
                    NavigationLink(value: AppRoute.bucket(folder.bucket)) {
                        subFolderRow(folder)
                    }
                    .buttonStyle(.plain)

                    if idx < displayedFolders.count - 1 {
                        Divider()
                            .background(Color.white.opacity(0.08))
                            .padding(.leading, 64)
                    }
                }
            }
            .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(OLEDTheme.hairline, lineWidth: 1)
            )
        }
    }

    private func subFolderRow(_ folder: SegregatedSubFolder) -> some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(folder.bucket.accentColor.opacity(0.18))
                    .frame(width: 40, height: 40)
                Image(systemName: folder.bucket.icon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(folder.bucket.accentColor)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(folder.bucket.displayTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)

                HStack(spacing: 6) {
                    Text(L10n.countItems(folder.itemCount))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.60))

                    if folder.totalBytes > 0 {
                        Text("•")
                            .foregroundStyle(.white.opacity(0.28))
                        Text(ByteSizeFormatter.format(folder.totalBytes))
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.white.opacity(0.84))
                    }

                    if folderSortMode == .bloatRate, let rate = folder.averageVideoBloatRateMBPerMin {
                        Text("•")
                            .foregroundStyle(.white.opacity(0.28))
                        Text(AssetMetadataRecord.formatBloatRate(rate))
                            .font(.caption2.monospacedDigit().weight(.bold))
                            .foregroundStyle(OLEDTheme.amberAccent)
                    } else if folder.estimatedReclaimableBytes >= 2_000_000 {
                        Text("•")
                            .foregroundStyle(.white.opacity(0.28))
                        Text(L10n.pick(
                            "~\(ByteSizeFormatter.format(folder.estimatedReclaimableBytes)) save",
                            ar: "وفر ~\(ByteSizeFormatter.format(folder.estimatedReclaimableBytes))"
                        ))
                            .font(.caption2.monospacedDigit().weight(.bold))
                            .foregroundStyle(OLEDTheme.emeraldAccent)
                    }
                }
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            }

            Spacer(minLength: 6)

            if let coverID = folder.coverAssetID {
                SniperMiniThumbnail(assetID: coverID, side: 36, cornerRadius: 8)
            }

            Image(systemName: "chevron.forward")
                .font(.caption.weight(.bold))
                .foregroundStyle(.white.opacity(0.30))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .contentShape(Rectangle())
    }

    // MARK: - Single-Pass <50 ms Snapshot Loader (Never Freezes!)

    private func loadBucketSnapshot(forceRefresh: Bool) async {
        isLoading = true
        defer { isLoading = false }

        let snapshot = await libraryStore.loadBucketDetailSnapshot(for: bucket, forceRefresh: forceRefresh)
        guard !Task.isCancelled else { return }

        telemetry = snapshot.telemetry
        resolvedAssetIDs = snapshot.assetIDs
        segregation = snapshot.segregation

        if let current = selectedDimension, snapshot.segregation.availableDimensions.contains(current) {
            selectedDimension = current
        } else {
            selectedDimension = snapshot.segregation.availableDimensions.first
        }
    }
}
