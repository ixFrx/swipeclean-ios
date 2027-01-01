import Photos
import SwiftUI

private enum GridSortMode: String, CaseIterable, Identifiable {
    case largest
    case bloatRate
    case highestBloat
    case newest
    case oldest

    var id: String { rawValue }
    var title: String {
        switch self {
        case .largest: return L10n.t("Largest")
        case .bloatRate: return L10n.t("Bloat Rate (MB/min)")
        case .highestBloat: return L10n.pick("Biggest Savings", ar: "الأعلى توفيراً")
        case .newest: return L10n.t("Newest")
        case .oldest: return L10n.t("Oldest")
        }
    }

    var shortTitle: String {
        switch self {
        case .largest: return L10n.t("Largest")
        case .bloatRate: return L10n.isArabic ? "MB/دقيقة" : "MB/min"
        case .highestBloat: return L10n.pick("Savings", ar: "التوفير")
        case .newest: return L10n.t("Newest")
        case .oldest: return L10n.t("Oldest")
        }
    }
}

private enum GridQuickSelectChoice: Hashable, Equatable {
    case top(Int)
    case all
}

/// Ultra-fast 120Hz `LazyVGrid` media browser for ANY `MediaBucket`.
/// Supports 3/4/5-column toggle, `PHCachingImageManager` prefetching, sort switcher,
/// multi-select mode (range, Top-N, All), instant Trash Selected or Shrink Selected,
/// and tap / long-press **Media X-Ray Inspector**!
struct GridBrowserView: View {
    let bucket: MediaBucket
    let libraryStore: PhotoLibraryStore

    @Environment(\.displayScale) private var displayScale
    @Environment(\.layoutDirection) private var layoutDirection
    @EnvironmentObject private var languageManager: AppLanguageManager
    @AppStorage("swipeclean_gridShowInfoBadges") private var showInfoBadges: Bool = true

    @State private var orderedIDs: [String] = []
    @State private var hasVideosInGrid: Bool = false
    @State private var sortMode: GridSortMode = .largest
    @State private var columnCount: Int = 3
    @State private var isSelecting = false
    @State private var selectedIDs: Set<String> = []
    @State private var activeQuickSelect: GridQuickSelectChoice?
    @State private var lastSelectedIndex: Int?
    @State private var isLoading = true

    // Drag-to-Select state (horizontal-dominant start locks scroll cleanly without breaking normal vertical scrolling)
    @GestureState private var isGridDragGestureActive = false
    @State private var isDragSelecting = false
    @State private var dragDecidedScroll = false
    @State private var dragTargetSelectState: Bool? = nil
    @State private var lastDragLocation: CGPoint? = nil
    @State private var lastDragHapticTime: CFAbsoluteTime = 0

    @State private var assetForXRay: PHAsset?
    @State private var waveLaunchForSelected: ActiveWaveLaunch?
    @State private var showTrashSheet = false

    private let gridSpacing: CGFloat = 2.5

    private var availableSortModes: [GridSortMode] {
        let supportsVideos = hasVideosInGrid || bucket.effectiveMediaScope != .photosOnly
        return supportsVideos ? GridSortMode.allCases : [.largest, .highestBloat, .newest, .oldest]
    }

    private var selectedTotalBytes: Int64 {
        let meta = libraryStore.allMetadataSnapshot()
        return selectedIDs.reduce(0) { $0 + (meta[$1]?.fileSizeBytes ?? 0) }
    }

    var body: some View {
        let _ = languageManager.language
        ZStack {
            OLEDTheme.canvas.ignoresSafeArea()

            if isLoading {
                VStack(spacing: 12) {
                    ProgressView().tint(bucket.accentColor)
                    Text(L10n.pick("Loading grid…", ar: "جارٍ تحميل الشبكة…"))
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.6))
                }
            } else if orderedIDs.isEmpty {
                ContentUnavailableView(
                    L10n.t("No Media Found"),
                    systemImage: bucket.icon,
                    description: Text(L10n.pick("This bucket has no remaining photos or videos.", ar: "لا توجد صور أو فيديوهات متبقية في هذا المجلد."))
                )
                .foregroundStyle(.white)
            } else {
                VStack(spacing: 0) {
                    controlBar

                    GeometryReader { geo in
                        let totalSpacing = gridSpacing * CGFloat(columnCount - 1)
                        let side = max(1, (geo.size.width - totalSpacing) / CGFloat(columnCount))
                        let columns = Array(repeating: GridItem(.fixed(side), spacing: gridSpacing), count: columnCount)

                        ScrollView {
                            LazyVGrid(columns: columns, spacing: gridSpacing) {
                                ForEach(Array(orderedIDs.enumerated()), id: \.element) { idx, assetID in
                                    GridBrowserTile(
                                        assetID: assetID,
                                        side: side,
                                        metadata: libraryStore.cachedMetadata(for: assetID),
                                        isShrunk: libraryStore.isCompressedOutput(assetID),
                                        isInTrash: libraryStore.trashQueueSet.contains(assetID),
                                        isSelecting: isSelecting,
                                        isSelected: selectedIDs.contains(assetID),
                                        compact: columnCount >= 5,
                                        showInfoBadges: showInfoBadges,
                                        showBloatRateBadge: sortMode == .bloatRate,
                                        onTap: {
                                            handleTileTap(index: idx, assetID: assetID)
                                        },
                                        onLongPressInspect: {
                                            openXRay(for: assetID)
                                        }
                                    )
                                    .onAppear {
                                        if idx % 15 == 0 {
                                            preheatAhead(from: idx, side: side)
                                        }
                                    }
                                }
                            }
                            .simultaneousGesture(
                                dragSelectGesture(side: side, containerWidth: geo.size.width),
                                including: isSelecting ? .all : .none
                            )
                            .padding(.bottom, isSelecting ? 104 : 24)
                        }
                        .scrollDisabled(isDragSelecting)
                        .onChange(of: isGridDragGestureActive) { _, active in
                            if !active {
                                resetDragSelectState()
                            }
                        }
                    }
                }
                .safeAreaInset(edge: .bottom) {
                    if isSelecting {
                        multiSelectActionFooter
                    }
                }
            }
        }
        .navigationTitle(bucket.displayTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Color.black, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(isSelecting ? L10n.t("Done") : L10n.t("Select")) {
                    HapticsManager.shared.buttonTap()
                    withAnimation(.easeInOut(duration: 0.18)) {
                        isSelecting.toggle()
                        if !isSelecting {
                            selectedIDs.removeAll()
                            activeQuickSelect = nil
                            lastSelectedIndex = nil
                            resetDragSelectState()
                        }
                    }
                }
                .fontWeight(.semibold)
                .foregroundStyle(isSelecting ? OLEDTheme.cyanAccent : .white)
            }
        }
        .sheet(
            isPresented: Binding(
                get: { assetForXRay != nil },
                set: { if !$0 { assetForXRay = nil } }
            )
        ) {
            if let asset = assetForXRay {
                MediaXRayInspectorView(asset: asset, libraryStore: libraryStore)
                    .applyAppLanguage()
            }
        }
        .sheet(isPresented: $showTrashSheet) {
            TrashReviewSheet(libraryStore: libraryStore)
                .applyAppLanguage()
        }
        .fullScreenCover(item: $waveLaunchForSelected) { launch in
            ActiveWaveRunnerView(
                launch: launch,
                libraryStore: libraryStore,
                onFinishedAll: {
                    waveLaunchForSelected = nil
                    selectedIDs.removeAll()
                    isSelecting = false
                }
            )
            .applyAppLanguage()
        }
        .task(id: "\(bucket.id)|\(sortMode.rawValue)|\(libraryStore.libraryChangeRevision)") {
            await loadAndSortIDs()
        }
        .onDisappear {
            resetDragSelectState()
            MediaCacheManager.shared.stopAllCaching()
        }
    }

    // MARK: - Top Control Strip (3/4/5-Column Toggle, Sort Switcher & Multi-Select Quick Chips)

    private var controlBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                // Sort menu
                Menu {
                    ForEach(availableSortModes) { mode in
                        Button {
                            HapticsManager.shared.buttonTap()
                            sortMode = mode
                        } label: {
                            if sortMode == mode {
                                Label(mode.title, systemImage: "checkmark")
                            } else {
                                Text(mode.title)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.up.arrow.down")
                            .font(.caption2.weight(.bold))
                        Text(sortMode.shortTitle)
                            .font(.caption.weight(.bold))
                    }
                    .foregroundStyle(sortMode == .bloatRate ? OLEDTheme.amberAccent : .white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        sortMode == .bloatRate ? OLEDTheme.amberAccent.opacity(0.16) : OLEDTheme.elevatedSurface,
                        in: Capsule()
                    )
                }

                // Toggleable Info Badges pill (persisted in UserDefaults, default ON)
                Button {
                    HapticsManager.shared.buttonTap()
                    withAnimation(.easeInOut(duration: 0.15)) {
                        showInfoBadges.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: showInfoBadges ? "tag.fill" : "tag")
                            .font(.system(size: 10, weight: .bold))
                        Text(L10n.pick("Badges", ar: "الشارات"))
                            .font(.caption2.weight(.bold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(showInfoBadges ? .black : .white.opacity(0.75))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(
                        showInfoBadges ? OLEDTheme.cyanAccent : OLEDTheme.elevatedSurface,
                        in: Capsule()
                    )
                }
                .buttonStyle(.plain)

                Text(L10n.num(orderedIDs.count))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(1)

                Spacer(minLength: 2)

                // 3 / 4 / 5 column density switcher
                HStack(spacing: 2) {
                    ForEach([3, 4, 5], id: \.self) { cols in
                        Button {
                            HapticsManager.shared.buttonTap()
                            resetDragSelectState()
                            withAnimation(.easeInOut(duration: 0.16)) {
                                columnCount = cols
                            }
                        } label: {
                            Text("\(cols)")
                                .font(.caption2.weight(.bold).monospacedDigit())
                                .foregroundStyle(columnCount == cols ? .black : .white.opacity(0.72))
                                .frame(width: 26, height: 24)
                                .background(
                                    columnCount == cols ? Color.white : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(OLEDTheme.elevatedSurface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            }

            if isSelecting {
                let total = orderedIDs.count
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 7) {
                        Label(L10n.pick("Drag across to select", ar: "اسحب للتحديد"), systemImage: "hand.draw")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(OLEDTheme.cyanAccent.opacity(0.92))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(OLEDTheme.cyanAccent.opacity(0.12), in: Capsule())

                        ForEach([25, 50, 100].filter { $0 <= total }, id: \.self) { n in
                            quickSelectPill(L10n.pick("Top \(L10n.num(n))", ar: "أكبر \(L10n.num(n))"), choice: .top(n)) {
                                selectTop(n)
                                activeQuickSelect = .top(n)
                            }
                        }
                        quickSelectPill(L10n.pick("All (\(L10n.num(total)))", ar: "الكل (\(L10n.num(total)))"), choice: .all) {
                            selectedIDs = Set(orderedIDs)
                            activeQuickSelect = .all
                        }
                        if !selectedIDs.isEmpty {
                            Button(L10n.t("Clear")) {
                                HapticsManager.shared.buttonTap()
                                selectedIDs.removeAll()
                                activeQuickSelect = nil
                                lastSelectedIndex = nil
                            }
                            .font(.caption.weight(.bold))
                            .foregroundStyle(OLEDTheme.coralAccent)
                            .padding(.horizontal, 8)
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(Color(red: 0.06, green: 0.06, blue: 0.075))
    }

    private func quickSelectPill(_ title: String, choice: GridQuickSelectChoice, action: @escaping () -> Void) -> some View {
        let isSelected = (activeQuickSelect == choice)
        return Button {
            HapticsManager.shared.buttonTap()
            action()
        } label: {
            Text(title)
                .font(.caption2.weight(.bold).monospacedDigit())
                .foregroundStyle(isSelected ? .black : .white)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(isSelected ? OLEDTheme.emeraldAccent : Color.white.opacity(0.11), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Multi-Select Bottom Action Bar

    private var multiSelectActionFooter: some View {
        VStack(spacing: 8) {
            HStack {
                Text(L10n.pick("\(L10n.num(selectedIDs.count)) selected", ar: "تم تحديد \(L10n.num(selectedIDs.count))"))
                    .font(.caption.weight(.bold).monospacedDigit())
                    .foregroundStyle(.white)
                Spacer()
                if selectedTotalBytes > 0 {
                    Text(ByteSizeFormatter.format(selectedTotalBytes))
                        .font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(OLEDTheme.cyanAccent)
                }
            }

            HStack(spacing: 10) {
                Button {
                    shrinkSelected()
                } label: {
                    Label(L10n.t("Shrink Selected"), systemImage: "sparkles")
                        .font(.subheadline.weight(.bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(
                            selectedIDs.isEmpty ? Color.white.opacity(0.25) : OLEDTheme.cyanAccent,
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                        )
                }
                .buttonStyle(.plain)
                .disabled(selectedIDs.isEmpty)

                Button {
                    trashSelected()
                } label: {
                    Label(L10n.pick("Trash Selected", ar: "نقل المحدد للسلة"), systemImage: "trash.fill")
                        .font(.subheadline.weight(.bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(
                            selectedIDs.isEmpty ? OLEDTheme.coralAccent.opacity(0.32) : OLEDTheme.coralAccent,
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                        )
                }
                .buttonStyle(.plain)
                .disabled(selectedIDs.isEmpty)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 10)
        .background(Color.black.opacity(0.92).background(.ultraThinMaterial).ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) { Rectangle().fill(OLEDTheme.hairline).frame(height: 0.75) }
    }

    // MARK: - Drag-to-Select Gesture (Zero Scroll Conflict + Throttled Haptics)

    private func dragSelectGesture(side: CGFloat, containerWidth: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .local)
            .updating($isGridDragGestureActive) { _, state, _ in
                state = true
            }
            .onChanged { value in
                guard isSelecting, !orderedIDs.isEmpty else { return }
                if dragDecidedScroll { return }

                if !isDragSelecting {
                    let dx = abs(value.translation.width)
                    let dy = abs(value.translation.height)
                    guard max(dx, dy) >= 8 else { return }
                    if dy > dx * 1.15 {
                        // Normal vertical scroll — yield completely to ScrollView!
                        dragDecidedScroll = true
                        return
                    }

                    // Horizontal-dominant start locks into smooth drag-to-select across rows & columns
                    isDragSelecting = true
                    if let startIdx = gridIndex(at: value.startLocation, side: side, containerWidth: containerWidth) {
                        let startID = orderedIDs[startIdx]
                        dragTargetSelectState = !selectedIDs.contains(startID)
                    } else {
                        dragTargetSelectState = true
                    }
                    applyDragSelectionSegment(
                        from: value.startLocation,
                        to: value.location,
                        side: side,
                        containerWidth: containerWidth
                    )
                    lastDragLocation = value.location
                } else {
                    applyDragSelectionSegment(
                        from: lastDragLocation ?? value.location,
                        to: value.location,
                        side: side,
                        containerWidth: containerWidth
                    )
                    lastDragLocation = value.location
                }
            }
            .onEnded { _ in
                resetDragSelectState()
            }
    }

    private func resetDragSelectState() {
        isDragSelecting = false
        dragDecidedScroll = false
        dragTargetSelectState = nil
        lastDragLocation = nil
    }

    private func gridIndex(at point: CGPoint, side: CGFloat, containerWidth: CGFloat) -> Int? {
        guard side > 1, point.x >= 0, point.x <= containerWidth, point.y >= 0 else { return nil }
        let stride = side + gridSpacing
        guard stride > 0 else { return nil }
        let rawCol = min(max(0, Int(floor(point.x / stride))), columnCount - 1)
        let col = (layoutDirection == .rightToLeft) ? (columnCount - 1 - rawCol) : rawCol
        let row = Int(floor(point.y / stride))
        guard row >= 0 else { return nil }
        let idx = row * columnCount + col
        guard idx >= 0 && idx < orderedIDs.count else { return nil }
        return idx
    }

    private func applyDragSelectionSegment(
        from start: CGPoint,
        to end: CGPoint,
        side: CGFloat,
        containerWidth: CGFloat
    ) {
        guard let shouldSelect = dragTargetSelectState else { return }
        let dx = end.x - start.x
        let dy = end.y - start.y
        let distance = hypot(dx, dy)
        let step = max(8.0, side * 0.30)
        let steps = max(1, Int(ceil(distance / step)))
        var didChangeAny = false

        for s in 0...steps {
            let t = CGFloat(s) / CGFloat(steps)
            let sample = CGPoint(x: start.x + dx * t, y: start.y + dy * t)
            guard let idx = gridIndex(at: sample, side: side, containerWidth: containerWidth) else { continue }
            let id = orderedIDs[idx]
            if shouldSelect {
                if selectedIDs.insert(id).inserted {
                    didChangeAny = true
                    lastSelectedIndex = idx
                }
            } else {
                if selectedIDs.remove(id) != nil {
                    didChangeAny = true
                    lastSelectedIndex = idx
                }
            }
        }

        if didChangeAny {
            activeQuickSelect = nil
            let now = CFAbsoluteTimeGetCurrent()
            if now - lastDragHapticTime >= 0.045 {
                lastDragHapticTime = now
                HapticsManager.shared.selectionTick()
            }
        }
    }

    // MARK: - Actions & Prefetching

    private func handleTileTap(index: Int, assetID: String) {
        if isSelecting {
            HapticsManager.shared.buttonTap()
            activeQuickSelect = nil
            if selectedIDs.contains(assetID) {
                selectedIDs.remove(assetID)
            } else {
                selectedIDs.insert(assetID)
            }
            lastSelectedIndex = index
        } else {
            openXRay(for: assetID)
        }
    }

    private func openXRay(for assetID: String) {
        HapticsManager.shared.buttonTap()
        if let asset = PHAsset.fetchAssets(withLocalIdentifiers: [assetID], options: nil).firstObject {
            assetForXRay = asset
        }
    }

    private func selectTop(_ count: Int) {
        selectedIDs = Set(orderedIDs.prefix(min(count, orderedIDs.count)))
    }

    private func trashSelected() {
        let ids = orderedIDs.filter { selectedIDs.contains($0) }
        guard !ids.isEmpty else { return }
        HapticsManager.shared.buttonTap()
        libraryStore.queueAssetsForTrash(ids)
        libraryStore.showDeletionBanner(
            L10n.pick(
                "Queued \(L10n.countItems(ids.count)) into Trash Queue.",
                ar: "تم نقل \(L10n.countItems(ids.count)) إلى سلة المحذوفات."
            )
        )
        selectedIDs.removeAll()
        isSelecting = false
        resetDragSelectState()
    }

    private func shrinkSelected() {
        let trashed = libraryStore.trashQueueSet
        let ids = orderedIDs.filter { selectedIDs.contains($0) && !trashed.contains($0) }
        guard !ids.isEmpty else {
            libraryStore.showDeletionBanner(
                L10n.pick(
                    "Selected items are already queued in Trash.",
                    ar: "العناصر المحددة موجودة بالفعل في سلة المحذوفات."
                )
            )
            return
        }
        HapticsManager.shared.buttonTap()
        let isVideoHeavy = (bucket.effectiveMediaScope == .videosOnly || bucket.effectiveMediaScope == .screenRecordingsOnly)
        let recommendedPace = CompressionPaceMode.recommended(forItemCount: ids.count, isVideoHeavy: isVideoHeavy)
        waveLaunchForSelected = ActiveWaveLaunch(
            title: L10n.pick("Grid Shrink • \(bucket.displayTitle)", ar: "ضغط المحدد • \(bucket.displayTitle)"),
            assetIDs: ids,
            category: bucket.bucketKind.defaultStorageCategory,
            targetAlbumID: bucket.albumIdentifier,
            planID: nil,
            chunkID: nil,
            paceModeOverride: recommendedPace
        )
    }

    private func preheatAhead(from index: Int, side: CGFloat) {
        let start = min(index + 1, orderedIDs.count)
        let end = min(start + 24, orderedIDs.count)
        guard start < end else { return }
        let slice = Array(orderedIDs[start..<end])
        let fetched = PHAsset.fetchAssets(withLocalIdentifiers: slice, options: nil)
        var assets: [PHAsset] = []
        assets.reserveCapacity(fetched.count)
        fetched.enumerateObjects { asset, _, _ in assets.append(asset) }
        let px = MediaCacheManager.pixelSize(for: CGSize(width: side, height: side), displayScale: displayScale)
        MediaCacheManager.shared.preheatGridThumbnails(assets: assets, targetPixelSize: px)
    }

    private func loadAndSortIDs() async {
        isLoading = true
        let baseIDs: [String]
        if let registered = libraryStore.registeredAssetIDs(forBucketID: bucket.id) {
            baseIDs = registered
        } else {
            let out = await libraryStore.buildBucketTelemetry(for: bucket)
            baseIDs = out.assetIDs
        }

        let meta = libraryStore.allMetadataSnapshot()
        let shrunkIDs = libraryStore.compressedOutputIDsSnapshot()
        let deletedIDs = libraryStore.recentlyDeletedAssetIDs
        let activeSettings = libraryStore.compressionSettings
        let mode = sortMode

        let result: (sorted: [String], hasVideos: Bool) = await Task.detached(priority: .userInitiated) {
            let live = baseIDs.filter { !deletedIDs.contains($0) }
            let anyVideos = live.contains { meta[$0]?.isVideo == true }
            let ordered: [String]
            switch mode {
            case .largest:
                ordered = live.sorted { (meta[$0]?.fileSizeBytes ?? 0) > (meta[$1]?.fileSizeBytes ?? 0) }
            case .bloatRate:
                ordered = live.sorted { lhs, rhs in
                    let lr = meta[lhs]?.videoBloatRateMBPerMin ?? -1
                    let rr = meta[rhs]?.videoBloatRateMBPerMin ?? -1
                    if lr != rr { return lr > rr }
                    return (meta[lhs]?.fileSizeBytes ?? 0) > (meta[rhs]?.fileSizeBytes ?? 0)
                }
            case .highestBloat:
                ordered = live.sorted {
                    let ls = meta[$0]?.bloatScore(isAlreadyShrunk: shrunkIDs.contains($0), settings: activeSettings) ?? 0
                    let rs = meta[$1]?.bloatScore(isAlreadyShrunk: shrunkIDs.contains($1), settings: activeSettings) ?? 0
                    return ls > rs
                }
            case .newest:
                ordered = live.sorted { (meta[$0]?.creationTimestamp ?? 0) > (meta[$1]?.creationTimestamp ?? 0) }
            case .oldest:
                ordered = live.sorted { (meta[$0]?.creationTimestamp ?? 0) < (meta[$1]?.creationTimestamp ?? 0) }
            }
            return (ordered, anyVideos)
        }.value

        guard !Task.isCancelled else { return }
        orderedIDs = result.sorted
        hasVideosInGrid = result.hasVideos
        isLoading = false
    }
}

// MARK: - Grid Browser Tile

private struct GridBrowserTile: View {
    let assetID: String
    let side: CGFloat
    let metadata: AssetMetadataRecord?
    let isShrunk: Bool
    let isInTrash: Bool
    let isSelecting: Bool
    let isSelected: Bool
    let compact: Bool
    let showInfoBadges: Bool
    let showBloatRateBadge: Bool
    let onTap: () -> Void
    let onLongPressInspect: () -> Void

    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage?
    @State private var requestID: PHImageRequestID = PHInvalidImageRequestID

    private var microTag: (label: String, foreground: Color, background: Color)? {
        guard let metadata else { return nil }
        if metadata.isRAW {
            return ("RAW", .black, OLEDTheme.amberAccent)
        }
        if metadata.isVideo && metadata.isVideoHEVC == true {
            return ("HEVC", .black, OLEDTheme.cyanAccent.opacity(0.92))
        }
        if metadata.isLivePhoto {
            return ("LIVE", .black, Color(red: 1.0, green: 0.85, blue: 0.35))
        }
        return nil
    }

    var body: some View {
        ZStack {
            Color(red: 0.11, green: 0.11, blue: 0.13)

            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: side, height: side)
                    .clipped()
            }

            if isSelected {
                Color(red: 0.14, green: 0.78, blue: 0.96).opacity(0.26)
                Rectangle()
                    .strokeBorder(OLEDTheme.cyanAccent, lineWidth: 2.5)
            }

            VStack {
                HStack(spacing: 3) {
                    if isShrunk {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.system(size: compact ? 10 : 12, weight: .bold))
                            .foregroundStyle(OLEDTheme.emeraldAccent)
                            .shadow(color: .black, radius: 2)
                    } else if isInTrash {
                        Image(systemName: "trash.fill")
                            .font(.system(size: compact ? 9 : 11, weight: .bold))
                            .foregroundStyle(OLEDTheme.coralAccent)
                            .shadow(color: .black, radius: 2)
                    }

                    Spacer()

                    if isSelecting {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: compact ? 14 : 18, weight: .bold))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(isSelected ? .black : .white, isSelected ? OLEDTheme.cyanAccent : Color.black.opacity(0.55))
                    }
                }
                .padding(4)

                Spacer()

                if showInfoBadges {
                    HStack(spacing: 3) {
                        if showBloatRateBadge, let rate = metadata?.videoBloatRateMBPerMin {
                            Text(AssetMetadataRecord.formatBloatRate(rate))
                                .font(.system(size: compact ? 7.5 : 8.5, weight: .heavy, design: .rounded).monospacedDigit())
                                .foregroundStyle(.black)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1.5)
                                .background(OLEDTheme.amberAccent, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        } else if let bytes = metadata?.fileSizeBytes, bytes > 0 {
                            Text(ByteSizeFormatter.format(bytes))
                                .font(.system(size: compact ? 7.5 : 8.5, weight: .bold, design: .rounded).monospacedDigit())
                                .foregroundStyle(.white)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1.5)
                                .background(Color.black.opacity(0.68), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        }

                        Spacer(minLength: 2)

                        if !compact {
                            if let tag = microTag {
                                Text(tag.label)
                                    .font(.system(size: 7.5, weight: .heavy))
                                    .foregroundStyle(tag.foreground)
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1.5)
                                    .background(tag.background, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                            } else if metadata?.isVideo == true {
                                Text(ByteSizeFormatter.formatDuration(metadata?.duration ?? 0))
                                    .font(.system(size: 8.5, weight: .semibold, design: .rounded).monospacedDigit())
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1.5)
                                    .background(Color.black.opacity(0.68), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                            }
                        }
                    }
                    .padding(4)
                }
            }
        }
        .frame(width: side, height: side)
        .clipped()
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
        .onLongPressGesture(minimumDuration: 0.35, perform: onLongPressInspect)
        .onAppear { loadThumb() }
        .onDisappear { cancelThumb() }
    }

    private func loadThumb() {
        guard image == nil else { return }
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [assetID], options: nil).firstObject else { return }
        let px = MediaCacheManager.pixelSize(for: CGSize(width: side, height: side), displayScale: displayScale)
        requestID = MediaCacheManager.shared.requestGridThumbnail(for: asset, targetPixelSize: px) { fetched in
            if let fetched { image = fetched }
        }
    }

    private func cancelThumb() {
        if requestID != PHInvalidImageRequestID {
            MediaCacheManager.shared.cancelRequest(requestID)
            requestID = PHInvalidImageRequestID
        }
    }
}
