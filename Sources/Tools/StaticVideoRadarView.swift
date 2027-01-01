import Photos
import SwiftUI
import UIKit

private enum StaticVideoTabFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case musicOrCover
    case slidesOrLecture

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return L10n.t("All Static")
        case .musicOrCover: return L10n.t("Music / Lyrics")
        case .slidesOrLecture: return L10n.t("Slides / Lectures")
        }
    }
}

/// RADAR 2: **Static-Background Video Radar**.
/// Instant-decision review UI displaying 3-Frame Inner-Body Filmstrips (`20% • 40% • 80%`),
/// stillness %, match style, duration, and file size sorted Largest File First — tap any row
/// for full video + audio preview. NEVER auto-deletes: only **Keep Safe**, **Shrink**, or **Queue to Trash (Manual)**.
@MainActor
struct StaticVideoRadarView: View {
    let libraryStore: PhotoLibraryStore

    @EnvironmentObject private var languageManager: AppLanguageManager

    @State private var yearFilter: RadarYearFilter = .allYears
    @State private var minDuration: StaticVideoMinDuration = .min1
    @State private var includeCloudVideos: Bool = false
    @State private var scopeVideoCount: Int = 0

    @State private var isScanning = false
    @State private var hasResults = false
    @State private var wasStoppedEarly = false
    @State private var scanProgress = StaticVideoScanProgress(
        scanned: 0,
        total: 0,
        foundCount: 0,
        foundBytes: 0,
        skippedCloudCount: 0,
        timedOutCloudCount: 0,
        phaseTitle: "",
        isCoolingDown: false
    )
    @State private var allItems: [StaticVideoCandidate] = []
    @State private var selectedTab: StaticVideoTabFilter = .all
    @State private var selectedIDs: Set<String> = []
    @State private var skippedCloudCount: Int = 0

    @State private var scanTask: Task<Void, Never>?
    @State private var activeScanID = UUID()
    @State private var activeStopToken: RadarStopToken?
    @State private var previewContext: RadarPreviewContext?
    @State private var videoAssetToShrink: PHAsset?
    @State private var activeDirectShrinkAssetID: String?
    @State private var directShrinkQueuedOriginalIDs: Set<String> = []
    @State private var showTrashSheet = false
    @State private var showProtectedSheet = false
    @State private var errorMessage: String?

    private var filteredItems: [StaticVideoCandidate] {
        switch selectedTab {
        case .all:
            return allItems
        case .musicOrCover:
            return allItems.filter { $0.kind == .musicOrCover }
        case .slidesOrLecture:
            return allItems.filter { $0.kind == .slidesOrLecture }
        }
    }

    private var musicCount: Int { allItems.filter { $0.kind == .musicOrCover }.count }
    private var slidesCount: Int { allItems.filter { $0.kind == .slidesOrLecture }.count }

    private var totalFoundBytes: Int64 {
        allItems.reduce(0) { $0 + max(0, $1.fileSizeBytes) }
    }

    private var selectedVisibleItems: [StaticVideoCandidate] {
        filteredItems.filter { selectedIDs.contains($0.id) }
    }

    private var selectedVisibleBytes: Int64 {
        selectedVisibleItems.reduce(0) { $0 + max(0, $1.fileSizeBytes) }
    }

    var body: some View {
        let _ = languageManager.language
        ZStack {
            OLEDTheme.canvas.ignoresSafeArea()

            if isScanning && allItems.isEmpty {
                scanningFullScreenView
            } else if hasResults || (isScanning && !allItems.isEmpty) {
                resultsView
            } else {
                setupView
            }
        }
        .navigationTitle(L10n.t("Static-Background Video Radar"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Color.black, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if hasResults && !isScanning {
                    Button {
                        HapticsManager.shared.buttonTap()
                        resetToSetup()
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.85))
                    }
                    .accessibilityLabel(L10n.t("Adjust Scan Filters"))
                }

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
        .onAppear { updateScopePreview() }
        .onChange(of: yearFilter) { _, _ in updateScopePreview() }
        .onChange(of: minDuration) { _, _ in updateScopePreview() }
        .onChange(of: libraryStore.shrunkOriginalsRevision) { _, _ in
            pruneShrunkVideosFromActiveList()
        }
        .onDisappear {
            activeScanID = UUID()
            scanTask?.cancel()
            scanTask = nil
        }
        .sheet(item: $previewContext) { ctx in
            StaticVideoPreviewSheet(
                context: ctx,
                libraryStore: libraryStore,
                onKeepSafe: { assetID in
                    keepSafeAssets([assetID])
                },
                onVideoShrunk: { assetID, queuedOriginalToTrash in
                    markVideoShrunkFromRadar(
                        assetID,
                        queuedOriginalToTrash: queuedOriginalToTrash,
                        showBanner: true
                    )
                },
                onQueueToTrash: { assetID in
                    queueAssetsToManualTrash([assetID])
                }
            )
            .applyAppLanguage()
            .environmentObject(languageManager)
        }
        .sheet(
            isPresented: Binding(
                get: { videoAssetToShrink != nil },
                set: { if !$0 { videoAssetToShrink = nil } }
            ),
            onDismiss: {
                if let finishedID = activeDirectShrinkAssetID {
                    activeDirectShrinkAssetID = nil
                    reconcileDirectShrinkDismiss(assetID: finishedID)
                }
            }
        ) {
            if let videoAsset = videoAssetToShrink {
                let assetID = videoAsset.localIdentifier
                VideoCompressSheet(
                    asset: videoAsset,
                    libraryStore: libraryStore
                ) {
                    directShrinkQueuedOriginalIDs.insert(assetID)
                    markVideoShrunkFromRadar(
                        assetID,
                        queuedOriginalToTrash: true,
                        showBanner: false
                    )
                }
                .applyAppLanguage()
                .environmentObject(languageManager)
            }
        }
        .sheet(isPresented: $showTrashSheet) {
            TrashReviewSheet(libraryStore: libraryStore)
                .applyAppLanguage()
                .environmentObject(languageManager)
        }
        .sheet(isPresented: $showProtectedSheet) {
            ProtectedItemsSheet(libraryStore: libraryStore)
                .applyAppLanguage()
                .environmentObject(languageManager)
        }
        .alert(
            L10n.t("Scan Error"),
            isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
        ) {
            Button(L10n.t("OK"), role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? L10n.t("Something went wrong."))
        }
    }

    // MARK: - Phase 1: Setup

    private var setupView: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 18) {
                // Hero card
                HStack(spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(OLEDTheme.violetAccent.opacity(0.18))
                            .frame(width: 50, height: 50)
                        Image(systemName: "film.stack.fill")
                            .font(.title3.weight(.bold))
                            .foregroundStyle(OLEDTheme.violetAccent)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.t("Static-Background Video Radar"))
                            .font(.headline.weight(.bold))
                            .foregroundStyle(.white)
                        Text(L10n.t("Catches song, lyric, album-cover videos, and static lecture recordings by analyzing 4 fade-proof inner frames (20%–80%) with lyric-tolerant background detection."))
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.64))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(OLEDTheme.violetAccent.opacity(0.30), lineWidth: 1)
                )

                // Year-Range Sniper + Min Duration chips
                VStack(alignment: .leading, spacing: 14) {
                    RadarYearFilterBar(selection: $yearFilter, accent: OLEDTheme.violetAccent)

                    Divider().background(Color.white.opacity(0.08))

                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Label(L10n.t("Minimum Video Length"), systemImage: "timer")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.white.opacity(0.68))
                            Spacer()
                            Text(L10n.f("%@ matching videos", L10n.num(scopeVideoCount)))
                                .font(.caption.weight(.bold).monospacedDigit())
                                .foregroundStyle(OLEDTheme.violetAccent)
                        }

                        HStack(spacing: 8) {
                            ForEach(StaticVideoMinDuration.allCases) { option in
                                let isSelected = minDuration == option
                                Button {
                                    HapticsManager.shared.buttonTap()
                                    minDuration = option
                                } label: {
                                    Text(option.chipTitle)
                                        .font(.caption.weight(.bold).monospacedDigit())
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.76)
                                        .foregroundStyle(isSelected ? .black : .white.opacity(0.84))
                                        .frame(maxWidth: .infinity)
                                        .padding(.horizontal, 4)
                                        .padding(.vertical, 9)
                                        .background(
                                            isSelected ? OLEDTheme.violetAccent : OLEDTheme.elevatedSurface,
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
                }
                .padding(14)
                .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))

                // Optional Include iCloud toggle + Wi-Fi recommendation + Safety Lock
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 8) {
                        Toggle(isOn: $includeCloudVideos) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(L10n.t("Include iCloud"))
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                                Text(L10n.t("Off by default to protect cellular data. Streams fast proxies with a per-video timeout guard when enabled."))
                                    .font(.caption2)
                                    .foregroundStyle(.white.opacity(0.55))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .tint(OLEDTheme.violetAccent)

                        HStack(spacing: 6) {
                            Image(systemName: "wifi")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(includeCloudVideos ? OLEDTheme.cyanAccent : .white.opacity(0.46))
                            Text(L10n.t("Wi-Fi is recommended for large iCloud libraries."))
                                .font(.caption2)
                                .foregroundStyle(includeCloudVideos ? OLEDTheme.cyanAccent.opacity(0.92) : .white.opacity(0.50))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    Divider().background(Color.white.opacity(0.08))

                    HStack(spacing: 10) {
                        Image(systemName: "lock.shield.fill")
                            .foregroundStyle(OLEDTheme.emeraldAccent)
                        Text(L10n.f("Favorites & %@ Keep Safe items are automatically excluded.", L10n.num(libraryStore.protectedAssetIDs.count)))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.62))
                        Spacer()
                        if !libraryStore.protectedAssetIDs.isEmpty {
                            Button(L10n.t("Manage")) {
                                HapticsManager.shared.buttonTap()
                                showProtectedSheet = true
                            }
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(OLEDTheme.emeraldAccent)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(OLEDTheme.emeraldAccent.opacity(0.16), in: Capsule())
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(14)
                .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))

                Button {
                    startScan()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "waveform.and.magnifyingglass")
                            .font(.body.weight(.bold))
                        Text(L10n.f("Scan %@ Videos", L10n.num(scopeVideoCount)))
                            .font(.headline.weight(.bold).monospacedDigit())
                    }
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                    .background(
                        scopeVideoCount > 0 ? OLEDTheme.violetAccent : Color.white.opacity(0.25),
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                    )
                }
                .buttonStyle(.plain)
                .disabled(scopeVideoCount == 0)
            }
            .padding(16)
            .padding(.bottom, 24)
        }
    }

    // MARK: - Phase 2: Initial Scanning

    private var scanningFullScreenView: some View {
        VStack(spacing: 20) {
            Spacer()

            ZStack {
                Circle()
                    .fill(OLEDTheme.violetAccent.opacity(0.16))
                    .frame(width: 84, height: 84)
                ProgressView()
                    .controlSize(.large)
                    .tint(OLEDTheme.violetAccent)
            }

            VStack(spacing: 6) {
                Text(
                    scanProgress.isCoolingDown
                        ? L10n.t("Cooling Down Briefly…")
                        : (includeCloudVideos ? L10n.t("Scanning Local & iCloud Videos…") : L10n.t("Analyzing Video Timelines…"))
                )
                    .font(.headline.weight(.bold))
                    .foregroundStyle(.white)
                Text(
                    L10n.f(
                        "Scanned %@ of %@ • Found %@",
                        L10n.num(scanProgress.scanned),
                        L10n.num(scanProgress.total),
                        L10n.num(scanProgress.foundCount)
                    )
                )
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.70))
                if scanProgress.skippedCloudCount > 0 {
                    Text(
                        includeCloudVideos
                            ? L10n.f("%@ iCloud videos timed out or skipped", L10n.num(scanProgress.skippedCloudCount))
                            : L10n.f("%@ iCloud videos skipped (local-only)", L10n.num(scanProgress.skippedCloudCount))
                    )
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.48))
                }
            }

            ProgressView(value: scanProgress.fraction)
                .tint(scanProgress.isCoolingDown ? OLEDTheme.amberAccent : OLEDTheme.violetAccent)
                .padding(.horizontal, 40)

            Button {
                cancelScanCompletely()
            } label: {
                Text(L10n.t("Cancel Scan"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(OLEDTheme.coralAccent)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 11)
                    .background(OLEDTheme.coralAccent.opacity(0.16), in: Capsule())
            }
            .buttonStyle(.plain)

            Spacer()
        }
        .padding(24)
    }

    // MARK: - Phase 3: Filmstrip Instant-Decision Review

    private var resultsView: some View {
        Group {
            if !isScanning && allItems.isEmpty {
                VStack(spacing: 18) {
                    ContentUnavailableView(
                        L10n.t("No Static Videos Found"),
                        systemImage: "checkmark.seal.fill",
                        description: Text(
                            L10n.f(
                                "No static song, lyric, or slide videos (%@) matched in %@.",
                                minDuration.chipTitle,
                                yearFilter.chipTitle
                            )
                        )
                    )
                    .foregroundStyle(.white)

                    if skippedCloudCount > 0 {
                        if !includeCloudVideos {
                            skippedCloudActionCard
                                .padding(.horizontal, 20)
                        } else {
                            Text(timedOutCloudSummaryText(count: skippedCloudCount))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(OLEDTheme.amberAccent.opacity(0.90))
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 28)
                        }
                    }

                    Button {
                        HapticsManager.shared.buttonTap()
                        resetToSetup()
                    } label: {
                        Text(L10n.t("Adjust Filters"))
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 22)
                            .padding(.vertical, 12)
                            .background(Color.white, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            } else {
                ScrollView(showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        if isScanning {
                            liveStreamingBanner
                        } else {
                            resultsHeaderCard
                        }

                        filterTabBar

                        if filteredItems.isEmpty {
                            Text(L10n.t("No videos in this category."))
                                .font(.subheadline)
                                .foregroundStyle(.white.opacity(0.55))
                                .frame(maxWidth: .infinity, alignment: .center)
                                .padding(.vertical, 32)
                        } else {
                            ForEach(filteredItems) { item in
                                staticVideoRow(item)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    .padding(.bottom, 24)
                }
                .safeAreaInset(edge: .bottom) {
                    if !filteredItems.isEmpty {
                        bottomDecisionBar
                    }
                }
            }
        }
    }

    private var skippedCloudActionCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 9) {
                Image(systemName: "icloud.slash.fill")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(OLEDTheme.amberAccent)
                    .padding(.top, 1)
                Text(skippedCloudHintText(count: skippedCloudCount))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.86))
                    .fixedSize(horizontal: false, vertical: true)
            }

            Button {
                enableCloudAndRescan()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "icloud.and.arrow.down.fill")
                        .font(.caption.weight(.bold))
                    Text(L10n.t("Include iCloud & Rescan"))
                        .font(.caption.weight(.bold))
                }
                .foregroundStyle(.black)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9)
                .background(OLEDTheme.amberAccent, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .background(OLEDTheme.amberAccent.opacity(0.11), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(OLEDTheme.amberAccent.opacity(0.32), lineWidth: 1)
        )
    }

    private func skippedCloudHintText(count: Int) -> String {
        if count == 1 {
            return L10n.t("1 iCloud video was skipped. Turn on Include iCloud (recommended on Wi-Fi) to scan it.")
        }
        return L10n.f(
            "%@ iCloud videos were skipped. Turn on Include iCloud (recommended on Wi-Fi) to scan them.",
            L10n.num(count)
        )
    }

    private func timedOutCloudSummaryText(count: Int) -> String {
        if count == 1 {
            return L10n.t("1 iCloud video timed out or was unavailable and was skipped.")
        }
        return L10n.f(
            "%@ iCloud videos timed out or were unavailable and were skipped.",
            L10n.num(count)
        )
    }

    private var liveStreamingBanner: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                    .tint(scanProgress.isCoolingDown ? OLEDTheme.amberAccent : OLEDTheme.violetAccent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(
                        scanProgress.isCoolingDown
                            ? L10n.t("Cooling down iPhone…")
                            : L10n.f(
                                "Scanned %@ of %@ videos",
                                L10n.num(scanProgress.scanned),
                                L10n.num(scanProgress.total)
                            )
                    )
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .foregroundStyle(.white)
                    Text(
                        L10n.f(
                            "Found %@ static • %@",
                            L10n.num(allItems.count),
                            ByteSizeFormatter.format(totalFoundBytes)
                        )
                    )
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(OLEDTheme.violetAccent)
                }
                Spacer()
                Button {
                    stopAndReviewNow()
                } label: {
                    Text(L10n.t("Stop & Review"))
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(OLEDTheme.amberAccent, in: Capsule())
                }
                .buttonStyle(.plain)
            }

            if scanProgress.skippedCloudCount > 0 {
                Text(
                    includeCloudVideos
                        ? L10n.f("%@ iCloud videos timed out or skipped", L10n.num(scanProgress.skippedCloudCount))
                        : L10n.f("%@ iCloud videos skipped (local-only)", L10n.num(scanProgress.skippedCloudCount))
                )
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.55))
            }

            ProgressView(value: scanProgress.fraction)
                .tint(scanProgress.isCoolingDown ? OLEDTheme.amberAccent : OLEDTheme.violetAccent)
        }
        .padding(14)
        .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(OLEDTheme.violetAccent.opacity(0.35), lineWidth: 1)
        )
    }

    private var resultsHeaderCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(
                        L10n.f(
                            "%@ Static Videos • %@",
                            L10n.num(allItems.count),
                            ByteSizeFormatter.format(totalFoundBytes)
                        )
                    )
                        .font(.headline.weight(.bold).monospacedDigit())
                        .foregroundStyle(.white)
                    Text(
                        wasStoppedEarly
                            ? L10n.t("Stopped early • Sorted Largest File First. Tap any filmstrip to play.")
                            : L10n.t("Sorted Largest File First • Tap any filmstrip to play with audio.")
                    )
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.60))
                }
                Spacer()
                let visIDs = Set(filteredItems.map(\.id))
                let allSelected = !visIDs.isEmpty && visIDs.isSubset(of: selectedIDs)
                Button(allSelected ? L10n.t("Clear") : L10n.t("Select All")) {
                    HapticsManager.shared.buttonTap()
                    if allSelected {
                        selectedIDs.subtract(visIDs)
                    } else {
                        selectedIDs.formUnion(visIDs)
                    }
                }
                .font(.caption.weight(.bold))
                .foregroundStyle(OLEDTheme.cyanAccent)
                .buttonStyle(.plain)
            }

            if skippedCloudCount > 0 {
                if !includeCloudVideos {
                    skippedCloudActionCard
                } else {
                    Text(timedOutCloudSummaryText(count: skippedCloudCount))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(OLEDTheme.amberAccent.opacity(0.90))
                }
            }
        }
        .padding(14)
        .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))
    }

    private var filterTabBar: some View {
        HStack(spacing: 8) {
            ForEach(StaticVideoTabFilter.allCases) { tab in
                let isSelected = selectedTab == tab
                let count: Int = {
                    switch tab {
                    case .all: return allItems.count
                    case .musicOrCover: return musicCount
                    case .slidesOrLecture: return slidesCount
                    }
                }()
                Button {
                    HapticsManager.shared.buttonTap()
                    selectedTab = tab
                } label: {
                    Text("\(tab.title) (\(L10n.num(count)))")
                        .font(.caption.weight(.bold).monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .foregroundStyle(isSelected ? .black : .white.opacity(0.84))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .padding(.horizontal, 6)
                        .background(isSelected ? Color.white : OLEDTheme.cardSurface, in: Capsule())
                        .overlay(Capsule().strokeBorder(isSelected ? Color.clear : OLEDTheme.hairline, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func staticVideoRow(_ item: StaticVideoCandidate) -> some View {
        let isSelected = selectedIDs.contains(item.id)
        let accent = Color(hex: item.kind.accentHex)

        return VStack(alignment: .leading, spacing: 10) {
            // Top bar: Checkbox + Category/Confidence Badges + Telemetry + Quick Keep Safe / Shrink / Trash
            HStack(spacing: 8) {
                Button {
                    toggleSelection(item.id)
                } label: {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isSelected ? OLEDTheme.coralAccent : .white.opacity(0.35))
                }
                .buttonStyle(.plain)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Label(item.kind.title, systemImage: item.kind.systemImage)
                            .font(.caption2.weight(.bold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .foregroundStyle(accent)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(accent.opacity(0.16), in: Capsule())

                        Label(item.matchStyle.badgeTitle, systemImage: item.matchStyle.systemImage)
                            .font(.caption2.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .foregroundStyle(.white.opacity(0.80))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.white.opacity(0.10), in: Capsule())
                    }

                    Text(item.summaryTelemetryLine)
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)

                    if let date = item.creationDate {
                        Text(L10n.formatDate(date, dateStyle: .medium, timeStyle: .none))
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.46))
                    }
                }

                Spacer(minLength: 4)

                HStack(spacing: 6) {
                    Button {
                        keepSafeAssets([item.id])
                    } label: {
                        Image(systemName: "lock.shield.fill")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(OLEDTheme.emeraldAccent)
                            .frame(width: 30, height: 30)
                            .background(OLEDTheme.emeraldAccent.opacity(0.16), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.t("Keep video safe"))

                    Button {
                        openVideoShrink(for: item.id)
                    } label: {
                        Image(systemName: "arrow.down.right.and.arrow.up.left")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(OLEDTheme.cyanAccent)
                            .frame(width: 30, height: 30)
                            .background(OLEDTheme.cyanAccent.opacity(0.16), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.t("Shrink Video"))

                    Button {
                        queueAssetsToManualTrash([item.id])
                    } label: {
                        Image(systemName: "trash.fill")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(OLEDTheme.coralAccent)
                            .frame(width: 30, height: 30)
                            .background(OLEDTheme.coralAccent.opacity(0.16), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.t("Queue video to Trash"))
                }
            }

            // 3-Frame Inner-Body Filmstrip (20% • 40% • 80%) — strictly LTR timeline progression!
            Button {
                openVideoPreview(item)
            } label: {
                ZStack {
                    HStack(spacing: 5) {
                        FilmstripFrameCell(jpegData: item.startFrameJPEG, label: L10n.ltr("20%"))
                        FilmstripFrameCell(jpegData: item.midFrameJPEG, label: L10n.ltr("40%"))
                        FilmstripFrameCell(jpegData: item.endFrameJPEG, label: L10n.ltr("80%"))
                    }
                    .environment(\.layoutDirection, .leftToRight)

                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 32))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, Color.black.opacity(0.65))
                        .shadow(color: .black.opacity(0.6), radius: 6, y: 2)
                }
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .background(
            isSelected ? OLEDTheme.coralAccent.opacity(0.10) : OLEDTheme.cardSurface,
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(isSelected ? OLEDTheme.coralAccent.opacity(0.55) : OLEDTheme.hairline, lineWidth: 1)
        )
        .contextMenu {
            Button {
                keepSafeAssets([item.id])
            } label: {
                Label(L10n.t("Keep Safe"), systemImage: "lock.shield.fill")
            }

            Button {
                openVideoShrink(for: item.id)
            } label: {
                Label(L10n.t("Shrink"), systemImage: "arrow.down.right.and.arrow.up.left")
            }

            Button(role: .destructive) {
                queueAssetsToManualTrash([item.id])
            } label: {
                Label(L10n.t("Queue to Trash"), systemImage: "trash.fill")
            }
        }
    }

    private var bottomDecisionBar: some View {
        let count = selectedVisibleItems.count
        return VStack(spacing: 8) {
            HStack(spacing: 10) {
                Button {
                    keepSafeAssets(selectedVisibleItems.map(\.id))
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "lock.shield.fill")
                            .font(.caption.weight(.bold))
                        Text(
                            count > 0
                                ? L10n.f("Keep Safe (%@)", L10n.num(count))
                                : L10n.t("Keep Safe")
                        )
                            .font(.subheadline.weight(.bold).monospacedDigit())
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .foregroundStyle(count > 0 ? .black : .white.opacity(0.42))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(
                        count > 0 ? OLEDTheme.emeraldAccent : OLEDTheme.elevatedSurface,
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                    )
                }
                .buttonStyle(.plain)
                .disabled(count == 0)

                Button {
                    queueAssetsToManualTrash(selectedVisibleItems.map(\.id))
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "trash.fill")
                            .font(.caption.weight(.bold))
                        Text(queueLabel(count: count, bytes: selectedVisibleBytes))
                            .font(.subheadline.weight(.bold).monospacedDigit())
                            .lineLimit(1)
                            .minimumScaleFactor(0.78)
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(
                        count > 0 ? OLEDTheme.coralAccent : OLEDTheme.coralAccent.opacity(0.32),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                    )
                }
                .buttonStyle(.plain)
                .disabled(count == 0)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 10)
        .background(Color.black.opacity(0.92).background(.ultraThinMaterial).ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) { Rectangle().fill(OLEDTheme.hairline).frame(height: 0.75) }
    }

    private func queueLabel(count: Int, bytes: Int64) -> String {
        guard count > 0 else { return L10n.t("Queue to Trash") }
        if bytes > 0 {
            return L10n.f("Trash %@ • %@", L10n.num(count), ByteSizeFormatter.format(bytes))
        }
        return L10n.f("Trash %@", L10n.num(count))
    }

    // MARK: - Actions

    private func updateScopePreview() {
        scopeVideoCount = StaticVideoRadarService.previewScopeCount(
            yearFilter: yearFilter,
            minDuration: minDuration
        )
    }

    private func enableCloudAndRescan() {
        includeCloudVideos = true
        startScan()
    }

    private func startScan() {
        HapticsManager.shared.buttonTap()
        let filter = yearFilter
        let minDur = minDuration
        let includeCloud = includeCloudVideos
        let excluded = libraryStore.radarExcludedAssetIDsSnapshot()
        let knownRecs = libraryStore.screenRecordingIDsSnapshot()
        let cachedSizes = libraryStore.allCachedFileSizesSnapshot()

        let token = RadarStopToken()
        activeStopToken = token
        let scanID = UUID()
        activeScanID = scanID

        isScanning = true
        hasResults = false
        wasStoppedEarly = false
        allItems = []
        selectedIDs = []
        selectedTab = .all
        skippedCloudCount = 0
        scanProgress = StaticVideoScanProgress(
            scanned: 0,
            total: max(1, scopeVideoCount),
            foundCount: 0,
            foundBytes: 0,
            skippedCloudCount: 0,
            timedOutCloudCount: 0,
            phaseTitle: L10n.t("Starting Static Video Radar…"),
            isCoolingDown: false
        )

        scanTask?.cancel()
        scanTask = Task {
            do {
                let result = try await StaticVideoRadarService.scan(
                    yearFilter: filter,
                    minDuration: minDur,
                    includeCloudVideos: includeCloud,
                    excludedAssetIDs: excluded,
                    knownScreenRecordingIDs: knownRecs,
                    cachedFileSizes: cachedSizes,
                    stopToken: token,
                    onProgress: { progress in
                        Task { @MainActor in
                            guard activeScanID == scanID else { return }
                            scanProgress = progress
                            skippedCloudCount = progress.skippedCloudCount
                        }
                    },
                    onPartialItems: { partial in
                        Task { @MainActor in
                            guard activeScanID == scanID else { return }
                            let activeExcluded = libraryStore.radarExcludedAssetIDsSnapshot()
                            allItems = partial.filter {
                                !activeExcluded.contains($0.id) && !libraryStore.isShrunkOriginal($0.id)
                            }
                        }
                    }
                )

                guard activeScanID == scanID else { return }

                if !result.newlyComputedSizes.isEmpty {
                    libraryStore.mergeComputedFileSizes(result.newlyComputedSizes)
                }

                let activeExcluded = libraryStore.radarExcludedAssetIDsSnapshot()
                allItems = result.items.filter {
                    !activeExcluded.contains($0.id) && !libraryStore.isShrunkOriginal($0.id)
                }
                skippedCloudCount = result.skippedCloudCount
                wasStoppedEarly = result.wasStoppedEarly
                isScanning = false
                hasResults = true
            } catch is CancellationError {
                guard activeScanID == scanID else { return }
                isScanning = false
            } catch {
                guard activeScanID == scanID else { return }
                isScanning = false
                errorMessage = error.localizedDescription
            }
        }
    }

    private func stopAndReviewNow() {
        HapticsManager.shared.buttonTap()
        activeStopToken?.requestStop()
    }

    private func cancelScanCompletely() {
        HapticsManager.shared.buttonTap()
        activeScanID = UUID()
        scanTask?.cancel()
        scanTask = nil
        activeStopToken = nil
        isScanning = false
        hasResults = false
        allItems = []
        skippedCloudCount = 0
    }

    private func resetToSetup() {
        activeScanID = UUID()
        scanTask?.cancel()
        scanTask = nil
        activeStopToken = nil
        isScanning = false
        hasResults = false
        allItems = []
        selectedIDs = []
        skippedCloudCount = 0
        updateScopePreview()
    }

    private func toggleSelection(_ id: String) {
        HapticsManager.shared.buttonTap()
        if selectedIDs.contains(id) {
            selectedIDs.remove(id)
        } else {
            selectedIDs.insert(id)
        }
    }

    private func openVideoPreview(_ item: StaticVideoCandidate) {
        HapticsManager.shared.buttonTap()
        let items = filteredItems
        let idx = items.firstIndex(where: { $0.id == item.id }) ?? 0
        var badges: [String: String] = [:]
        var details: [String: String] = [:]
        for entry in items {
            badges[entry.id] = L10n.f(
                "%@ • %@ • %@%% static",
                entry.kind.title,
                entry.matchStyle.badgeTitle,
                L10n.num(entry.staticScorePercent)
            )
            details[entry.id] = entry.summaryTelemetryLine
        }
        previewContext = RadarPreviewContext(
            id: item.id,
            assetIDs: items.map(\.id),
            initialIndex: idx,
            badgeByAssetID: badges,
            detailByAssetID: details
        )
    }

    private func keepSafeAssets(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        HapticsManager.shared.swipeCommitted(.keep)
        libraryStore.markAssetsProtected(ids)
        let removed = Set(ids)
        selectedIDs.subtract(removed)
        allItems.removeAll { removed.contains($0.id) }
        libraryStore.showDeletionBanner(
            L10n.f("Locked %@ in Keep Safe.", L10n.countVideos(ids.count))
        )
    }

    private func queueAssetsToManualTrash(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        HapticsManager.shared.swipeCommitted(.trash)
        // Strictly enqueue to Trash Queue -> Manual tab (NEVER auto-deletes!)
        libraryStore.queueAssetsForTrash(ids)
        let removed = Set(ids)
        selectedIDs.subtract(removed)
        allItems.removeAll { removed.contains($0.id) }
        libraryStore.showDeletionBanner(
            L10n.f("Queued %@ to Trash (Manual).", L10n.countVideos(ids.count))
        )
    }

    private func openVideoShrink(for assetID: String) {
        HapticsManager.shared.buttonTap()
        if let asset = PHAsset.fetchAssets(withLocalIdentifiers: [assetID], options: nil).firstObject {
            activeDirectShrinkAssetID = asset.localIdentifier
            videoAssetToShrink = asset
        } else {
            selectedIDs.remove(assetID)
            allItems.removeAll { $0.id == assetID }
        }
    }

    private func reconcileDirectShrinkDismiss(assetID: String) {
        let queuedOriginal = directShrinkQueuedOriginalIDs.remove(assetID) != nil
            || (libraryStore.isShrunkOriginal(assetID) && libraryStore.trashQueueSet.contains(assetID))
        let wasShrunk = queuedOriginal || libraryStore.isShrunkOriginal(assetID)
        guard wasShrunk else { return }
        markVideoShrunkFromRadar(
            assetID,
            queuedOriginalToTrash: queuedOriginal,
            showBanner: true
        )
    }

    private func markVideoShrunkFromRadar(
        _ assetID: String,
        queuedOriginalToTrash: Bool,
        showBanner: Bool
    ) {
        selectedIDs.remove(assetID)
        allItems.removeAll { $0.id == assetID }
        guard showBanner else { return }
        if queuedOriginalToTrash {
            libraryStore.showDeletionBanner(
                L10n.t("Shrunk original queued to Trash (Shrunk tab).")
            )
        } else {
            libraryStore.showDeletionBanner(
                L10n.t("Compressed copy saved. Video removed from radar.")
            )
        }
    }

    private func pruneShrunkVideosFromActiveList() {
        let shrunkIDs = Set(allItems.map(\.id).filter { libraryStore.isShrunkOriginal($0) })
        guard !shrunkIDs.isEmpty else { return }
        selectedIDs.subtract(shrunkIDs)
        allItems.removeAll { shrunkIDs.contains($0.id) }
    }
}

// MARK: - Static Video Preview Sheet (Keep Safe / Shrink / Queue to Trash)

@MainActor
private struct StaticVideoPreviewSheet: View {
    let context: RadarPreviewContext
    let libraryStore: PhotoLibraryStore
    let onKeepSafe: (String) -> Void
    let onVideoShrunk: (String, Bool) -> Void
    let onQueueToTrash: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var languageManager: AppLanguageManager

    @State private var remainingIDs: [String]
    @State private var currentIndex: Int
    @State private var loadedAsset: PHAsset?
    @State private var isZoomed = false
    @State private var isInteracting = false
    @State private var xrayAsset: PHAsset?
    @State private var pendingShrinkAssetAfterXRay: PHAsset?
    @State private var pendingAdvanceAssetIDAfterXRay: String?
    @State private var videoAssetToShrink: PHAsset?
    @State private var activeShrinkAssetID: String?
    @State private var queuedOriginalIDsDuringShrink: Set<String> = []

    init(
        context: RadarPreviewContext,
        libraryStore: PhotoLibraryStore,
        onKeepSafe: @escaping (String) -> Void,
        onVideoShrunk: @escaping (String, Bool) -> Void,
        onQueueToTrash: @escaping (String) -> Void
    ) {
        self.context = context
        self.libraryStore = libraryStore
        self.onKeepSafe = onKeepSafe
        self.onVideoShrunk = onVideoShrunk
        self.onQueueToTrash = onQueueToTrash
        _remainingIDs = State(initialValue: context.assetIDs)
        _currentIndex = State(initialValue: context.initialIndex)
        let initialID = (!context.assetIDs.isEmpty && context.initialIndex >= 0 && context.initialIndex < context.assetIDs.count)
            ? context.assetIDs[context.initialIndex]
            : nil
        let initialAsset = initialID.flatMap {
            PHAsset.fetchAssets(withLocalIdentifiers: [$0], options: nil).firstObject
        }
        _loadedAsset = State(initialValue: initialAsset)
    }

    private var activeAssetID: String? {
        guard !remainingIDs.isEmpty, currentIndex >= 0, currentIndex < remainingIDs.count else { return nil }
        return remainingIDs[currentIndex]
    }

    private func reloadActiveAsset() {
        isZoomed = false
        isInteracting = false
        guard let id = activeAssetID else {
            loadedAsset = nil
            return
        }
        loadedAsset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject
    }

    var body: some View {
        let _ = languageManager.language
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                if let asset = loadedAsset, let assetID = activeAssetID {
                    VStack(spacing: 10) {
                        if context.badgeByAssetID[assetID] != nil || context.detailByAssetID[assetID] != nil {
                            VStack(alignment: .leading, spacing: 3) {
                                if let badge = context.badgeByAssetID[assetID], !badge.isEmpty {
                                    Text(badge)
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(OLEDTheme.cyanAccent)
                                }
                                if let detail = context.detailByAssetID[assetID], !detail.isEmpty {
                                    Text(detail)
                                        .font(.caption2)
                                        .foregroundStyle(.white.opacity(0.68))
                                        .lineLimit(2)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(OLEDTheme.hairline, lineWidth: 1)
                            )
                            .padding(.horizontal, 12)
                        }

                        GeometryReader { geo in
                            MediaCardView(
                                asset: asset,
                                cardSize: geo.size,
                                isActive: true,
                                isVideoPaused: xrayAsset != nil || videoAssetToShrink != nil || scenePhase != .active,
                                libraryStore: libraryStore,
                                isZoomed: $isZoomed,
                                isInteracting: $isInteracting,
                                onInspectXRay: {
                                    xrayAsset = asset
                                }
                            )
                            .id(assetID)
                        }
                        .padding(.horizontal, 10)

                        if remainingIDs.count > 1 {
                            HStack(spacing: 16) {
                                Button {
                                    HapticsManager.shared.buttonTap()
                                    if currentIndex > 0 { currentIndex -= 1 }
                                } label: {
                                    Image(systemName: "chevron.backward.circle.fill")
                                        .font(.title2)
                                        .foregroundStyle(currentIndex > 0 ? .white : .white.opacity(0.25))
                                }
                                .buttonStyle(.plain)
                                .disabled(currentIndex <= 0)

                                Text(L10n.pick(
                                    "\(L10n.num(currentIndex + 1)) of \(L10n.num(remainingIDs.count))",
                                    ar: "\(L10n.num(currentIndex + 1)) من \(L10n.num(remainingIDs.count))"
                                ))
                                    .font(.caption.weight(.bold).monospacedDigit())
                                    .foregroundStyle(.white.opacity(0.75))

                                Button {
                                    HapticsManager.shared.buttonTap()
                                    if currentIndex < remainingIDs.count - 1 { currentIndex += 1 }
                                } label: {
                                    Image(systemName: "chevron.forward.circle.fill")
                                        .font(.title2)
                                        .foregroundStyle(currentIndex < remainingIDs.count - 1 ? .white : .white.opacity(0.25))
                                }
                                .buttonStyle(.plain)
                                .disabled(currentIndex >= remainingIDs.count - 1)
                            }
                        }

                        HStack(spacing: 8) {
                            Button {
                                HapticsManager.shared.swipeCommitted(.keep)
                                onKeepSafe(assetID)
                                advanceAfterDecision(removedID: assetID)
                            } label: {
                                VStack(spacing: 4) {
                                    Image(systemName: "lock.shield.fill")
                                        .font(.subheadline.weight(.bold))
                                    Text(L10n.t("Keep Safe"))
                                        .font(.caption.weight(.bold))
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.78)
                                }
                                .foregroundStyle(.black)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 11)
                                .padding(.horizontal, 6)
                                .background(OLEDTheme.emeraldAccent, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            }
                            .buttonStyle(.plain)

                            Button {
                                HapticsManager.shared.buttonTap()
                                presentShrinkSheet(for: asset)
                            } label: {
                                VStack(spacing: 4) {
                                    Image(systemName: "arrow.down.right.and.arrow.up.left")
                                        .font(.subheadline.weight(.bold))
                                    Text(L10n.t("Shrink"))
                                        .font(.caption.weight(.bold))
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.78)
                                }
                                .foregroundStyle(.black)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 11)
                                .padding(.horizontal, 6)
                                .background(OLEDTheme.cyanAccent, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            }
                            .buttonStyle(.plain)

                            Button {
                                HapticsManager.shared.swipeCommitted(.trash)
                                onQueueToTrash(assetID)
                                advanceAfterDecision(removedID: assetID)
                            } label: {
                                VStack(spacing: 4) {
                                    Image(systemName: "trash.fill")
                                        .font(.subheadline.weight(.bold))
                                    Text(L10n.t("Queue to Trash"))
                                        .font(.caption.weight(.bold))
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.74)
                                }
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 11)
                                .padding(.horizontal, 6)
                                .background(OLEDTheme.coralAccent, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 14)
                        .padding(.bottom, 10)
                    }
                    .padding(.top, 6)
                } else {
                    ContentUnavailableView(L10n.t("Media Unavailable"), systemImage: "film")
                        .foregroundStyle(.white)
                }
            }
            .navigationTitle(L10n.t("Preview Video"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Color.black, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L10n.t("Done")) { dismiss() }
                        .fontWeight(.semibold)
                        .foregroundStyle(.white)
                }
            }
        }
        .preferredColorScheme(.dark)
        .onChange(of: activeAssetID) { _, _ in reloadActiveAsset() }
        .sheet(
            isPresented: Binding(
                get: { xrayAsset != nil },
                set: { if !$0 { xrayAsset = nil } }
            ),
            onDismiss: {
                if let pendingShrink = pendingShrinkAssetAfterXRay {
                    pendingShrinkAssetAfterXRay = nil
                    presentShrinkSheet(for: pendingShrink)
                } else if let trashedID = pendingAdvanceAssetIDAfterXRay {
                    pendingAdvanceAssetIDAfterXRay = nil
                    advanceAfterDecision(removedID: trashedID)
                }
            }
        ) {
            if let asset = xrayAsset {
                MediaXRayInspectorView(
                    asset: asset,
                    libraryStore: libraryStore,
                    onShrinkNow: {
                        if asset.mediaType == .video {
                            pendingShrinkAssetAfterXRay = asset
                        }
                    },
                    onAddToTrash: {
                        onQueueToTrash(asset.localIdentifier)
                        pendingAdvanceAssetIDAfterXRay = asset.localIdentifier
                    }
                )
                .applyAppLanguage()
                .environmentObject(languageManager)
            }
        }
        .sheet(
            isPresented: Binding(
                get: { videoAssetToShrink != nil },
                set: { if !$0 { videoAssetToShrink = nil } }
            ),
            onDismiss: {
                if let finishedID = activeShrinkAssetID {
                    activeShrinkAssetID = nil
                    handleShrinkSheetDismiss(assetID: finishedID)
                }
            }
        ) {
            if let videoAsset = videoAssetToShrink {
                let assetID = videoAsset.localIdentifier
                VideoCompressSheet(
                    asset: videoAsset,
                    libraryStore: libraryStore
                ) {
                    queuedOriginalIDsDuringShrink.insert(assetID)
                }
                .applyAppLanguage()
                .environmentObject(languageManager)
            }
        }
    }

    private func presentShrinkSheet(for asset: PHAsset) {
        activeShrinkAssetID = asset.localIdentifier
        videoAssetToShrink = asset
    }

    private func handleShrinkSheetDismiss(assetID: String) {
        let queuedOriginal = queuedOriginalIDsDuringShrink.remove(assetID) != nil
            || (libraryStore.isShrunkOriginal(assetID) && libraryStore.trashQueueSet.contains(assetID))
        let wasShrunk = queuedOriginal || libraryStore.isShrunkOriginal(assetID)
        guard wasShrunk else { return }
        onVideoShrunk(assetID, queuedOriginal)
        advanceAfterDecision(removedID: assetID)
    }

    private func advanceAfterDecision(removedID: String) {
        remainingIDs.removeAll { $0 == removedID }
        if remainingIDs.isEmpty {
            dismiss()
        } else if currentIndex >= remainingIDs.count {
            currentIndex = remainingIDs.count - 1
        }
    }
}

// MARK: - Compact 3-Frame Inner-Body Filmstrip Cell

private struct FilmstripFrameCell: View {
    let jpegData: Data?
    let label: String

    @State private var decodedImage: UIImage?

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Color(red: 0.12, green: 0.12, blue: 0.15)
            if let decodedImage {
                Image(uiImage: decodedImage)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(maxWidth: .infinity, minHeight: 74, maxHeight: 74)
                    .clipped()
            } else {
                Image(systemName: "film")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.32))
            }

            Text(label)
                .font(.system(size: 9, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(.white.opacity(0.92))
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(Color.black.opacity(0.70), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                .padding(4)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 74)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.6)
        )
        .onAppear { decodeIfNeeded() }
        .onChange(of: jpegData) { _, _ in
            decodedImage = nil
            decodeIfNeeded()
        }
    }

    private func decodeIfNeeded() {
        guard decodedImage == nil, let jpegData else { return }
        decodedImage = UIImage(data: jpegData)
    }
}
