import Photos
import SwiftUI

/// RADAR 3: **Junk & Utility Photo Radar**.
/// Review-first 2-tab grid separating **Blurry & Dark** shots from **Receipts & Docs**,
/// powered by iOS 18+ `VNCalculateImageAestheticsScoresRequest` + `VNDetectFaceCaptureQualityRequest`
/// with a fast native iOS 17 Accelerate fallback. NEVER auto-deletes: strictly **Keep Safe**
/// or **Queue to Trash (Manual)**.
@MainActor
struct JunkRadarView: View {
    let libraryStore: PhotoLibraryStore

    @State private var yearFilter: RadarYearFilter = .allYears
    @State private var includeCloudThumbnails: Bool = false
    @State private var scopePhotoCount: Int = 0

    @State private var isScanning = false
    @State private var hasResults = false
    @State private var wasStoppedEarly = false
    @State private var scanProgress = JunkScanProgress(
        scanned: 0,
        total: 0,
        foundBlurryDark: 0,
        foundReceiptsDocs: 0,
        foundBytes: 0,
        skippedCloudCount: 0,
        phaseTitle: "",
        isCoolingDown: false
    )
    @State private var allItems: [JunkPhotoCandidate] = []
    @State private var selectedCategory: JunkPhotoCategory = .blurryAndDark
    @State private var sortMode: JunkRadarSortMode = .largestFirst
    @State private var selectedIDs: Set<String> = []
    @State private var skippedCloudCount: Int = 0

    @State private var scanTask: Task<Void, Never>?
    @State private var activeScanID = UUID()
    @State private var activeStopToken: RadarStopToken?
    @State private var previewContext: RadarPreviewContext?
    @State private var showTrashSheet = false
    @State private var showProtectedSheet = false
    @State private var errorMessage: String?

    private var blurryDarkCount: Int {
        allItems.filter { $0.category == .blurryAndDark }.count
    }

    private var receiptsDocsCount: Int {
        allItems.filter { $0.category == .receiptsAndDocs }.count
    }

    private var displayedItems: [JunkPhotoCandidate] {
        let filtered = allItems.filter { $0.category == selectedCategory }
        switch sortMode {
        case .largestFirst:
            return filtered.sorted { lhs, rhs in
                if lhs.fileSizeBytes != rhs.fileSizeBytes { return lhs.fileSizeBytes > rhs.fileSizeBytes }
                return lhs.qualityScore < rhs.qualityScore
            }
        case .lowestScoreFirst:
            return filtered.sorted { lhs, rhs in
                if lhs.qualityScore != rhs.qualityScore { return lhs.qualityScore < rhs.qualityScore }
                return lhs.fileSizeBytes > rhs.fileSizeBytes
            }
        }
    }

    private var totalFoundBytes: Int64 {
        allItems.reduce(0) { $0 + max(0, $1.fileSizeBytes) }
    }

    private var selectedVisibleItems: [JunkPhotoCandidate] {
        displayedItems.filter { selectedIDs.contains($0.id) }
    }

    private var selectedVisibleBytes: Int64 {
        selectedVisibleItems.reduce(0) { $0 + max(0, $1.fileSizeBytes) }
    }

    var body: some View {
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
        .navigationTitle("Junk & Utility Radar")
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
                    .accessibilityLabel("Adjust Scan Filters")
                }

                Button {
                    HapticsManager.shared.buttonTap()
                    showTrashSheet = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "trash.fill")
                            .font(.caption2.weight(.bold))
                        Text("\(libraryStore.trashCount)")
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
        .onDisappear {
            activeScanID = UUID()
            scanTask?.cancel()
            scanTask = nil
        }
        .sheet(item: $previewContext) { ctx in
            RadarAssetPreviewSheet(
                context: ctx,
                libraryStore: libraryStore,
                onKeepSafe: { assetID in
                    keepSafeAssets([assetID])
                },
                onQueueToTrash: { assetID in
                    queueAssetsToManualTrash([assetID])
                }
            )
        }
        .sheet(isPresented: $showTrashSheet) {
            TrashReviewSheet(libraryStore: libraryStore)
        }
        .sheet(isPresented: $showProtectedSheet) {
            ProtectedItemsSheet(libraryStore: libraryStore)
        }
        .alert(
            "Scan Error",
            isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
        ) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "Something went wrong.")
        }
    }

    // MARK: - Phase 1: Setup

    private var setupView: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(OLEDTheme.amberAccent.opacity(0.18))
                            .frame(width: 50, height: 50)
                        Image(systemName: "wand.and.stars.inverse")
                            .font(.title3.weight(.bold))
                            .foregroundStyle(OLEDTheme.amberAccent)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text("Junk & Utility Photo Radar")
                                .font(.headline.weight(.bold))
                                .foregroundStyle(.white)
                        }
                        Text(JunkRadarService.supportsIOS18NeuralAesthetics
                             ? "Uses Apple Vision Neural Aesthetics & Face Quality on-device to flag pitch-black pocket shots, heavily blurred photos, and clutter receipts/documents."
                             : "Uses Accelerate sharpness, luminance & Face Quality on-device to catch pitch-black pocket shots, blurred photos, and document snaps.")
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
                        .strokeBorder(OLEDTheme.amberAccent.opacity(0.30), lineWidth: 1)
                )

                // Year-Range Sniper
                VStack(alignment: .leading, spacing: 12) {
                    RadarYearFilterBar(selection: $yearFilter, accent: OLEDTheme.amberAccent)

                    Divider().background(Color.white.opacity(0.08))

                    HStack {
                        Label("\(scopePhotoCount.formatted()) photos in range", systemImage: "photo.on.rectangle.angled")
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.75))
                        Spacer()
                        Text(JunkRadarService.supportsIOS18NeuralAesthetics ? "Neural Engine" : "Accelerate Engine")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(OLEDTheme.amberAccent)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(OLEDTheme.amberAccent.opacity(0.16), in: Capsule())
                    }
                }
                .padding(14)
                .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))

                // Local-only + Safety Lock
                VStack(alignment: .leading, spacing: 12) {
                    Toggle(isOn: $includeCloudThumbnails) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Include iCloud Thumbnails")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                            Text("Off by default so scans run locally at high speed without network waits.")
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.55))
                        }
                    }
                    .tint(OLEDTheme.amberAccent)

                    Divider().background(Color.white.opacity(0.08))

                    HStack(spacing: 10) {
                        Image(systemName: "lock.shield.fill")
                            .foregroundStyle(OLEDTheme.emeraldAccent)
                        Text("Favorites & \(libraryStore.protectedAssetIDs.count) Keep Safe items are automatically excluded.")
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.62))
                        Spacer()
                        if !libraryStore.protectedAssetIDs.isEmpty {
                            Button("Manage") {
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
                        Image(systemName: "sparkle.magnifyingglass")
                            .font(.body.weight(.bold))
                        Text("Scan \(scopePhotoCount.formatted()) Photos (\(yearFilter.chipTitle))")
                            .font(.headline.weight(.bold).monospacedDigit())
                    }
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                    .background(
                        scopePhotoCount > 0 ? OLEDTheme.amberAccent : Color.white.opacity(0.25),
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                    )
                }
                .buttonStyle(.plain)
                .disabled(scopePhotoCount == 0)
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
                    .fill(OLEDTheme.amberAccent.opacity(0.16))
                    .frame(width: 84, height: 84)
                ProgressView()
                    .controlSize(.large)
                    .tint(OLEDTheme.amberAccent)
            }

            VStack(spacing: 6) {
                Text(scanProgress.isCoolingDown ? "Cooling Down Briefly…" : (scanProgress.phaseTitle.isEmpty ? "Scoring Photos…" : scanProgress.phaseTitle))
                    .font(.headline.weight(.bold))
                    .foregroundStyle(.white)
                Text("Scanned \(scanProgress.scanned.formatted()) of \(scanProgress.total.formatted()) • Found \(scanProgress.totalFound.formatted())")
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.70))
                if scanProgress.skippedCloudCount > 0 {
                    Text("\(scanProgress.skippedCloudCount.formatted()) iCloud photos skipped (local-only)")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.48))
                }
            }

            ProgressView(value: scanProgress.fraction)
                .tint(OLEDTheme.amberAccent)
                .padding(.horizontal, 40)

            Button {
                cancelScanCompletely()
            } label: {
                Text("Cancel Scan")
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

    // MARK: - Phase 3: 2-Tab Review-First Grid

    private var resultsView: some View {
        Group {
            if !isScanning && allItems.isEmpty {
                VStack(spacing: 18) {
                    ContentUnavailableView(
                        "Library Looks Clean",
                        systemImage: "checkmark.seal.fill",
                        description: Text("No pitch-black shots, severely blurred photos, or utility receipts/docs matched in \(yearFilter.chipTitle).")
                    )
                    .foregroundStyle(.white)

                    if skippedCloudCount > 0 && !includeCloudThumbnails {
                        Text("\(skippedCloudCount.formatted()) iCloud photos skipped • Turn on iCloud scan if needed")
                            .font(.caption)
                            .foregroundStyle(OLEDTheme.amberAccent)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 28)
                    }

                    Button {
                        HapticsManager.shared.buttonTap()
                        resetToSetup()
                    } label: {
                        Text("Adjust Year Range")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 22)
                            .padding(.vertical, 12)
                            .background(Color.white, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            } else {
                VStack(spacing: 0) {
                    VStack(spacing: 10) {
                        if isScanning {
                            liveStreamingBanner
                        } else {
                            summaryStrip
                        }

                        twoTabBar
                        sortAndSelectBar
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 10)
                    .padding(.bottom, 10)
                    .background(Color.black)

                    if displayedItems.isEmpty {
                        VStack(spacing: 12) {
                            Spacer()
                            Image(systemName: selectedCategory.systemImage)
                                .font(.system(size: 28))
                                .foregroundStyle(.white.opacity(0.4))
                            Text("No items in \(selectedCategory.title)")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.65))
                            Spacer()
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        GeometryReader { geo in
                            let spacing: CGFloat = 5
                            let columnsCount = 3
                            let side = max(1, (geo.size.width - 20 - spacing * CGFloat(columnsCount - 1)) / CGFloat(columnsCount))
                            let columns = Array(repeating: GridItem(.fixed(side), spacing: spacing), count: columnsCount)

                            ScrollView(showsIndicators: false) {
                                LazyVGrid(columns: columns, spacing: spacing) {
                                    ForEach(Array(displayedItems.enumerated()), id: \.element.id) { idx, item in
                                        JunkGridTile(
                                            item: item,
                                            side: side,
                                            isSelected: selectedIDs.contains(item.id),
                                            onToggleSelect: { toggleSelection(item.id) },
                                            onInspect: { openPreview(index: idx) }
                                        )
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.bottom, 20)
                            }
                        }
                    }
                }
                .safeAreaInset(edge: .bottom) {
                    if !displayedItems.isEmpty {
                        bottomDecisionBar
                    }
                }
            }
        }
    }

    private var liveStreamingBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                    .tint(OLEDTheme.amberAccent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(scanProgress.isCoolingDown ? "Cooling down iPhone…" : "Scanned \(scanProgress.scanned.formatted()) of \(scanProgress.total.formatted())")
                        .font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(.white)
                    Text("Found \(scanProgress.totalFound.formatted()) • \(ByteSizeFormatter.format(scanProgress.foundBytes))")
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(OLEDTheme.amberAccent)
                }
                Spacer()
                Button {
                    stopAndReviewNow()
                } label: {
                    Text("Stop & Review")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(OLEDTheme.amberAccent, in: Capsule())
                }
                .buttonStyle(.plain)
            }
            ProgressView(value: scanProgress.fraction)
                .tint(OLEDTheme.amberAccent)
        }
        .padding(12)
        .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(OLEDTheme.amberAccent.opacity(0.35), lineWidth: 1)
        )
    }

    private var summaryStrip: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("\(allItems.count.formatted()) Flagged • \(ByteSizeFormatter.format(totalFoundBytes))")
                    .font(.subheadline.weight(.bold).monospacedDigit())
                    .foregroundStyle(.white)
                Spacer()
                Text(yearFilter.chipTitle)
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(OLEDTheme.amberAccent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(OLEDTheme.amberAccent.opacity(0.15), in: Capsule())
            }
            if skippedCloudCount > 0 && !includeCloudThumbnails {
                Text("\(skippedCloudCount.formatted()) iCloud photos skipped • Turn on iCloud scan if needed")
                    .font(.caption2)
                    .foregroundStyle(OLEDTheme.amberAccent.opacity(0.88))
            } else if wasStoppedEarly {
                Text("Stopped early — tap any tile to inspect before deciding.")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.55))
            }
        }
        .padding(.horizontal, 2)
    }

    private var twoTabBar: some View {
        HStack(spacing: 6) {
            ForEach(JunkPhotoCategory.allCases) { cat in
                let isSelected = selectedCategory == cat
                let count = cat == .blurryAndDark ? blurryDarkCount : receiptsDocsCount
                let accent = Color(hex: cat.accentHex)
                Button {
                    HapticsManager.shared.buttonTap()
                    selectedCategory = cat
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: cat.systemImage)
                            .font(.caption2.weight(.bold))
                        Text("\(cat.title) (\(count.formatted()))")
                            .font(.caption.weight(.bold).monospacedDigit())
                            .lineLimit(1)
                            .minimumScaleFactor(0.82)
                    }
                    .foregroundStyle(isSelected ? .black : .white.opacity(0.82))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .padding(.horizontal, 8)
                    .background(isSelected ? accent : OLEDTheme.cardSurface, in: Capsule())
                    .overlay(Capsule().strokeBorder(isSelected ? Color.clear : OLEDTheme.hairline, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var sortAndSelectBar: some View {
        HStack(spacing: 8) {
            ForEach(JunkRadarSortMode.allCases) { mode in
                let isSelected = sortMode == mode
                Button {
                    HapticsManager.shared.buttonTap()
                    sortMode = mode
                } label: {
                    Text(mode.title)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(isSelected ? .white : .white.opacity(0.58))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            isSelected ? OLEDTheme.elevatedSurface : Color.clear,
                            in: Capsule()
                        )
                        .overlay(
                            Capsule().strokeBorder(isSelected ? OLEDTheme.hairline : Color.clear, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
            }

            Spacer()

            let visIDs = Set(displayedItems.map(\.id))
            let allSelected = !visIDs.isEmpty && visIDs.isSubset(of: selectedIDs)
            if !visIDs.isEmpty {
                Button(allSelected ? "Clear" : "Select All") {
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
                        Text(count > 0 ? "Keep Safe (\(count))" : "Keep Safe")
                            .font(.subheadline.weight(.bold).monospacedDigit())
                            .lineLimit(1)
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
                            .minimumScaleFactor(0.84)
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
        guard count > 0 else { return "Queue to Trash" }
        if bytes > 0 {
            return "Trash \(count) • \(ByteSizeFormatter.format(bytes))"
        }
        return "Trash \(count)"
    }

    // MARK: - Actions

    private func updateScopePreview() {
        scopePhotoCount = JunkRadarService.previewScopeCount(yearFilter: yearFilter)
    }

    private func startScan() {
        HapticsManager.shared.buttonTap()
        let filter = yearFilter
        let includeCloud = includeCloudThumbnails
        let excluded = libraryStore.radarExcludedAssetIDsSnapshot()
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
        skippedCloudCount = 0
        scanProgress = JunkScanProgress(
            scanned: 0,
            total: max(1, scopePhotoCount),
            foundBlurryDark: 0,
            foundReceiptsDocs: 0,
            foundBytes: 0,
            skippedCloudCount: 0,
            phaseTitle: "Starting Junk & Utility Radar…",
            isCoolingDown: false
        )

        scanTask?.cancel()
        scanTask = Task {
            do {
                let result = try await JunkRadarService.scan(
                    yearFilter: filter,
                    includeCloudThumbnails: includeCloud,
                    excludedAssetIDs: excluded,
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
                            allItems = partial.filter { !activeExcluded.contains($0.id) }
                        }
                    }
                )

                guard activeScanID == scanID else { return }

                if !result.newlyComputedSizes.isEmpty {
                    libraryStore.mergeComputedFileSizes(result.newlyComputedSizes)
                }

                let activeExcluded = libraryStore.radarExcludedAssetIDsSnapshot()
                let filtered = result.items.filter { !activeExcluded.contains($0.id) }
                allItems = filtered
                skippedCloudCount = result.skippedCloudCount
                wasStoppedEarly = result.wasStoppedEarly

                // Auto-focus the non-empty tab if the default tab has 0 items
                if !filtered.contains(where: { $0.category == selectedCategory }),
                   let firstCat = filtered.first?.category
                {
                    selectedCategory = firstCat
                }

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

    private func openPreview(index: Int) {
        HapticsManager.shared.buttonTap()
        let items = displayedItems
        guard !items.isEmpty else { return }
        var badges: [String: String] = [:]
        var details: [String: String] = [:]
        for entry in items {
            badges[entry.id] = "\(entry.category.title) • \(entry.badgeText)"
            details[entry.id] = entry.reasonDetail
        }
        previewContext = RadarPreviewContext(
            id: items[min(index, items.count - 1)].id,
            assetIDs: items.map(\.id),
            initialIndex: index,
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
            "Locked \(ids.count) \(ids.count == 1 ? "photo" : "photos") in Keep Safe."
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
            "Queued \(ids.count) \(ids.count == 1 ? "photo" : "photos") to Trash (Manual)."
        )
    }
}

// MARK: - Junk Grid Tile

private struct JunkGridTile: View {
    let item: JunkPhotoCandidate
    let side: CGFloat
    let isSelected: Bool
    let onToggleSelect: () -> Void
    let onInspect: () -> Void

    @Environment(\.displayScale) private var displayScale
    @State private var thumbnail: UIImage?
    @State private var requestID: PHImageRequestID = PHInvalidImageRequestID

    var body: some View {
        ZStack {
            Color(red: 0.12, green: 0.12, blue: 0.14)
            if let thumbnail {
                Image(uiImage: thumbnail)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: side, height: side)
                    .clipped()
            } else {
                ProgressView().controlSize(.mini).tint(.white.opacity(0.4))
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    isSelected ? OLEDTheme.coralAccent : Color.white.opacity(0.08),
                    lineWidth: isSelected ? 2 : 0.6
                )
        )
        .contentShape(Rectangle())
        .onTapGesture { onInspect() }
        .overlay(alignment: .topLeading) {
            Text(item.badgeText)
                .font(.system(size: 8.5, weight: .heavy, design: .rounded))
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(Color(hex: item.category.accentHex).opacity(0.85), in: Capsule())
                .padding(5)
                .allowsHitTesting(false)
        }
        .overlay(alignment: .topTrailing) {
            Button(action: onToggleSelect) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 20, weight: .semibold))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(
                        isSelected ? .white : .white.opacity(0.85),
                        isSelected ? OLEDTheme.coralAccent : Color.black.opacity(0.55)
                    )
                    .padding(4)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isSelected ? "Unselect photo" : "Select photo")
        }
        .overlay(alignment: .bottomLeading) {
            if item.fileSizeBytes > 0 {
                Text(ByteSizeFormatter.format(item.fileSizeBytes))
                    .font(.system(size: 9.5, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Color.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    .padding(4)
                    .allowsHitTesting(false)
            }
        }
        .onAppear { loadThumbnail() }
        .onDisappear { cancelThumbnail() }
    }

    private func loadThumbnail() {
        guard thumbnail == nil else { return }
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [item.id], options: nil).firstObject else { return }
        let px = MediaCacheManager.pixelSize(for: CGSize(width: side, height: side), displayScale: displayScale)
        requestID = MediaCacheManager.shared.requestGridThumbnail(for: asset, targetPixelSize: px) { img in
            if let img { thumbnail = img }
        }
    }

    private func cancelThumbnail() {
        if requestID != PHInvalidImageRequestID {
            MediaCacheManager.shared.cancelRequest(requestID)
            requestID = PHInvalidImageRequestID
        }
    }
}
