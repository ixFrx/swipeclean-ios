import Photos
import SwiftUI

private enum GridSortMode: String, CaseIterable, Identifiable {
    case largest
    case highestBloat
    case newest
    case oldest

    var id: String { rawValue }
    var title: String {
        switch self {
        case .largest: return "Largest"
        case .highestBloat: return "Biggest Savings"
        case .newest: return "Newest"
        case .oldest: return "Oldest"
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

    @State private var orderedIDs: [String] = []
    @State private var sortMode: GridSortMode = .largest
    @State private var columnCount: Int = 3
    @State private var isSelecting = false
    @State private var selectedIDs: Set<String> = []
    @State private var activeQuickSelect: GridQuickSelectChoice?
    @State private var lastSelectedIndex: Int?
    @State private var isLoading = true

    @State private var assetForXRay: PHAsset?
    @State private var waveLaunchForSelected: ActiveWaveLaunch?
    @State private var showTrashSheet = false

    private let gridSpacing: CGFloat = 2.5

    private var selectedTotalBytes: Int64 {
        let meta = libraryStore.allMetadataSnapshot()
        return selectedIDs.reduce(0) { $0 + (meta[$1]?.fileSizeBytes ?? 0) }
    }

    var body: some View {
        ZStack {
            OLEDTheme.canvas.ignoresSafeArea()

            if isLoading {
                VStack(spacing: 12) {
                    ProgressView().tint(bucket.accentColor)
                    Text("Loading grid…")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.6))
                }
            } else if orderedIDs.isEmpty {
                ContentUnavailableView(
                    "No Media Items",
                    systemImage: bucket.icon,
                    description: Text("This bucket has no remaining photos or videos.")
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
                            .padding(.bottom, isSelecting ? 104 : 24)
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
        .navigationTitle(bucket.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Color.black, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(isSelecting ? "Done" : "Select") {
                    HapticsManager.shared.buttonTap()
                    withAnimation(.easeInOut(duration: 0.18)) {
                        isSelecting.toggle()
                        if !isSelecting {
                            selectedIDs.removeAll()
                            activeQuickSelect = nil
                            lastSelectedIndex = nil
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
            }
        }
        .sheet(isPresented: $showTrashSheet) {
            TrashReviewSheet(libraryStore: libraryStore)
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
        }
        .task(id: "\(bucket.id)|\(sortMode.rawValue)|\(libraryStore.libraryChangeRevision)") {
            await loadAndSortIDs()
        }
        .onDisappear {
            MediaCacheManager.shared.stopAllCaching()
        }
    }

    // MARK: - Top Control Strip (3/4/5-Column Toggle, Sort Switcher & Multi-Select Quick Chips)

    private var controlBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                // Sort menu
                Menu {
                    ForEach(GridSortMode.allCases) { mode in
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
                        Text(sortMode.title)
                            .font(.caption.weight(.bold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(OLEDTheme.elevatedSurface, in: Capsule())
                }

                Text("\(orderedIDs.count.formatted()) items")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.55))

                Spacer()

                // 3 / 4 / 5 column density switcher
                HStack(spacing: 2) {
                    ForEach([3, 4, 5], id: \.self) { cols in
                        Button {
                            HapticsManager.shared.buttonTap()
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
                        ForEach([25, 50, 100].filter { $0 <= total }, id: \.self) { n in
                            quickSelectPill("Top \(n)", choice: .top(n)) {
                                selectTop(n)
                                activeQuickSelect = .top(n)
                            }
                        }
                        quickSelectPill("All (\(total.formatted()))", choice: .all) {
                            selectedIDs = Set(orderedIDs)
                            activeQuickSelect = .all
                        }
                        if !selectedIDs.isEmpty {
                            Button("Clear") {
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
                Text("\(selectedIDs.count.formatted()) selected")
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
                    Label("Shrink Selected", systemImage: "sparkles")
                        .font(.subheadline.weight(.bold))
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
                    Label("Trash Selected", systemImage: "trash.fill")
                        .font(.subheadline.weight(.bold))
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
        libraryStore.showDeletionBanner("Queued \(ids.count.formatted()) items into Trash Queue.")
        selectedIDs.removeAll()
        isSelecting = false
    }

    private func shrinkSelected() {
        let trashed = libraryStore.trashQueueSet
        let ids = orderedIDs.filter { selectedIDs.contains($0) && !trashed.contains($0) }
        guard !ids.isEmpty else {
            libraryStore.showDeletionBanner("Selected items are already queued in Trash.")
            return
        }
        HapticsManager.shared.buttonTap()
        let isVideoHeavy = (bucket.effectiveMediaScope == .videosOnly || bucket.effectiveMediaScope == .screenRecordingsOnly)
        let recommendedPace = CompressionPaceMode.recommended(forItemCount: ids.count, isVideoHeavy: isVideoHeavy)
        waveLaunchForSelected = ActiveWaveLaunch(
            title: "Grid Shrink • \(bucket.title)",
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

        let sorted: [String] = await Task.detached(priority: .userInitiated) {
            let live = baseIDs.filter { !deletedIDs.contains($0) }
            switch mode {
            case .largest:
                return live.sorted { (meta[$0]?.fileSizeBytes ?? 0) > (meta[$1]?.fileSizeBytes ?? 0) }
            case .highestBloat:
                return live.sorted {
                    let ls = meta[$0]?.bloatScore(isAlreadyShrunk: shrunkIDs.contains($0), settings: activeSettings) ?? 0
                    let rs = meta[$1]?.bloatScore(isAlreadyShrunk: shrunkIDs.contains($1), settings: activeSettings) ?? 0
                    return ls > rs
                }
            case .newest:
                return live.sorted { (meta[$0]?.creationTimestamp ?? 0) > (meta[$1]?.creationTimestamp ?? 0) }
            case .oldest:
                return live.sorted { (meta[$0]?.creationTimestamp ?? 0) < (meta[$1]?.creationTimestamp ?? 0) }
            }
        }.value

        guard !Task.isCancelled else { return }
        orderedIDs = sorted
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
    let onTap: () -> Void
    let onLongPressInspect: () -> Void

    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage?
    @State private var requestID: PHImageRequestID = PHInvalidImageRequestID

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

                if !compact {
                    HStack(spacing: 3) {
                        if let bytes = metadata?.fileSizeBytes, bytes > 0 {
                            Text(ByteSizeFormatter.format(bytes))
                                .font(.system(size: 8.5, weight: .bold, design: .rounded).monospacedDigit())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1.5)
                                .background(Color.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        }

                        Spacer()

                        if metadata?.isVideo == true {
                            Text(ByteSizeFormatter.formatDuration(metadata?.duration ?? 0))
                                .font(.system(size: 8.5, weight: .semibold, design: .rounded).monospacedDigit())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1.5)
                                .background(Color.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        } else if metadata?.isRAW == true {
                            Text("RAW")
                                .font(.system(size: 8, weight: .heavy))
                                .foregroundStyle(.black)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1.5)
                                .background(OLEDTheme.amberAccent, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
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
