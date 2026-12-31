import Photos
import SwiftUI

/// Explicit single-selection filter for separating manual user deletions from replaced shrunk originals.
enum TrashFilterTab: String, CaseIterable, Hashable, Identifiable, Sendable {
    case all
    case manual
    case shrunk

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "All"
        case .manual: return "Manual"
        case .shrunk: return "Shrunk"
        }
    }
}

private struct TrashVictoryPayload: Equatable, Sendable {
    let itemCount: Int
    let bytesReclaimed: Int64
    let shrunkOriginalsCleared: Int
}

/// Review grid displaying queued items organized into `All`, `Manual`, and `Shrunk` tabs
/// with live per-tab byte totals, tap-to-keep restore, video Shrink shortcut,
/// SweepBot v2 active sweeping & victory celebration, and tab-scoped native PhotoKit batch deletion.
@MainActor
struct TrashReviewSheet: View {
    let libraryStore: PhotoLibraryStore

    @Environment(\.dismiss) private var dismiss
    @Namespace private var tabHighlightNamespace

    @State private var selectedTab: TrashFilterTab = .all
    @State private var allAssets: [PHAsset] = []
    @State private var manualAssets: [PHAsset] = []
    @State private var shrunkAssets: [PHAsset] = []
    @State private var shrunkIDSet: Set<String> = []
    @State private var allBytes: Int64 = 0
    @State private var manualBytes: Int64 = 0
    @State private var shrunkBytes: Int64 = 0

    @State private var showClearQueueConfirmation = false
    @State private var videoToShrink: PHAsset?
    @State private var victoryPayload: TrashVictoryPayload?
    @State private var errorMessage: String?

    private let gridSpacing: CGFloat = 3
    private let columnCount: Int = 3

    private var displayedAssets: [PHAsset] {
        switch selectedTab {
        case .all: return allAssets
        case .manual: return manualAssets
        case .shrunk: return shrunkAssets
        }
    }

    private var displayedBytes: Int64 {
        switch selectedTab {
        case .all: return allBytes
        case .manual: return manualBytes
        case .shrunk: return shrunkBytes
        }
    }

    private func count(for tab: TrashFilterTab) -> Int {
        switch tab {
        case .all: return allAssets.count
        case .manual: return manualAssets.count
        case .shrunk: return shrunkAssets.count
        }
    }

    private var breakdownSubtitle: String {
        let assets = displayedAssets
        let photos = assets.filter { $0.mediaType == .image }.count
        let videos = assets.filter { $0.mediaType == .video }.count
        var parts: [String] = []
        if photos > 0 { parts.append("\(photos) \(photos == 1 ? "photo" : "photos")") }
        if videos > 0 { parts.append("\(videos) \(videos == 1 ? "video" : "videos")") }
        if displayedBytes > 0 { parts.append(ByteSizeFormatter.format(displayedBytes)) }
        return parts.isEmpty ? "No items queued" : parts.joined(separator: " · ")
    }

    private var infoHintText: String {
        switch selectedTab {
        case .shrunk:
            return "Tap item to keep • Originals replaced by shrunk copies"
        case .all, .manual:
            return "Tap item to keep • Purple shrinks videos"
        }
    }

    private var keepToolbarTitle: String {
        switch selectedTab {
        case .all: return "Keep All"
        case .manual: return "Keep Manual"
        case .shrunk: return "Keep Shrunk"
        }
    }

    private var keepConfirmationTitle: String {
        let n = displayedAssets.count
        let noun = n == 1 ? "item" : "items"
        switch selectedTab {
        case .all:
            return "Remove all \(n.formatted()) \(noun) from Trash Queue?"
        case .manual:
            return "Remove \(n.formatted()) manual \(noun) from Trash Queue?"
        case .shrunk:
            return "Remove \(n.formatted()) shrunk \(n == 1 ? "original" : "originals") from Trash Queue?"
        }
    }

    private var keepConfirmationButtonTitle: String {
        switch selectedTab {
        case .all: return "Keep All Items"
        case .manual: return "Keep Manual Items"
        case .shrunk: return "Keep Shrunk Originals"
        }
    }

    private var activeSweepTitle: String {
        switch selectedTab {
        case .all: return "Sweeping Trash Queue…"
        case .manual: return "Deleting Manual Items…"
        case .shrunk: return "Flushing Shrunk Originals…"
        }
    }

    private var activeSweepSubtitle: String {
        switch selectedTab {
        case .all:
            return "Confirm deletion in Apple Photos to clear all queued items."
        case .manual:
            return shrunkAssets.isEmpty
                ? "Confirm deletion in Apple Photos to clear selected manual items."
                : "Confirm deletion in Apple Photos. Shrunk originals remain untouched."
        case .shrunk:
            return manualAssets.isEmpty
                ? "Confirm deletion in Apple Photos to flush replaced originals."
                : "Confirm deletion in Apple Photos. Manual deletions remain untouched for review."
        }
    }

    private var deleteFooterCaption: String {
        switch selectedTab {
        case .all:
            return "Deleted items move to iOS Recently Deleted for 30 days."
        case .manual:
            return shrunkAssets.isEmpty
                ? "Manual deletions move to iOS Recently Deleted for 30 days."
                : "Moves only manual items to Recently Deleted. Shrunk originals stay queued."
        case .shrunk:
            return manualAssets.isEmpty
                ? "Replaced originals move to iOS Recently Deleted for 30 days."
                : "Flushes only replaced originals. Manual items stay untouched for review."
        }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                if allAssets.isEmpty && victoryPayload == nil {
                    ContentUnavailableView(
                        "Trash Queue Empty",
                        systemImage: "trash",
                        description: Text("Swipe left or select items in any Grid or Wave to queue them here for one-tap batch deletion.")
                    )
                    .foregroundStyle(.white)
                } else if !allAssets.isEmpty {
                    VStack(spacing: 0) {
                        segmentedFilterBar

                        if displayedAssets.isEmpty {
                            perTabEmptyState
                        } else {
                            HStack(spacing: 8) {
                                Image(systemName: "hand.tap")
                                    .font(.caption)
                                    .foregroundStyle(.white.opacity(0.6))
                                Text(infoHintText)
                                    .font(.caption)
                                    .foregroundStyle(.white.opacity(0.62))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.84)
                                Spacer(minLength: 6)
                                Text(breakdownSubtitle)
                                    .font(.caption.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(.white.opacity(0.84))
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(Color(red: 0.07, green: 0.07, blue: 0.08))

                            GeometryReader { geo in
                                let side = max(1, (geo.size.width - gridSpacing * CGFloat(columnCount - 1)) / CGFloat(columnCount))
                                let columns = Array(repeating: GridItem(.fixed(side), spacing: gridSpacing), count: columnCount)

                                ScrollView {
                                    LazyVGrid(columns: columns, spacing: gridSpacing) {
                                        ForEach(displayedAssets, id: \.localIdentifier) { asset in
                                            let isShrunk = shrunkIDSet.contains(asset.localIdentifier)
                                            TrashThumbnailCell(
                                                asset: asset,
                                                sideLength: side,
                                                fileSizeBytes: libraryStore.cachedFileSize(for: asset.localIdentifier),
                                                isShrunkOriginal: isShrunk,
                                                showOriginBadge: selectedTab == .all,
                                                onRestore: { unqueueAsset(asset) },
                                                onShrinkVideo: (asset.mediaType == .video && !isShrunk)
                                                    ? { videoToShrink = asset }
                                                    : nil
                                            )
                                        }
                                    }
                                    .padding(.bottom, 16)
                                }
                            }
                        }
                    }
                    .safeAreaInset(edge: .bottom) {
                        if !displayedAssets.isEmpty {
                            deleteActionFooter
                        }
                    }
                }

                if libraryStore.isPerformingDeletion {
                    SweepBotActiveOverlay(
                        title: activeSweepTitle,
                        subtitle: activeSweepSubtitle
                    )
                    .transition(.opacity)
                    .zIndex(100)
                }

                if let victory = victoryPayload {
                    SweepBotCelebrationOverlay(
                        bytesReclaimed: victory.bytesReclaimed,
                        itemCount: victory.itemCount,
                        shrunkOriginalsCleared: victory.shrunkOriginalsCleared
                    ) {
                        victoryPayload = nil
                        reloadQueuedAssets()
                        if allAssets.isEmpty {
                            dismiss()
                        }
                    }
                    .transition(.opacity)
                    .zIndex(200)
                }
            }
            .animation(.easeInOut(duration: 0.22), value: libraryStore.isPerformingDeletion)
            .animation(.easeInOut(duration: 0.24), value: victoryPayload != nil)
            .navigationTitle("Trash Queue")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Color.black, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar((libraryStore.isPerformingDeletion || victoryPayload != nil) ? .hidden : .visible, for: .navigationBar)
            .interactiveDismissDisabled(libraryStore.isPerformingDeletion || victoryPayload != nil)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !displayedAssets.isEmpty {
                        Button(keepToolbarTitle) { showClearQueueConfirmation = true }
                            .foregroundStyle(.white.opacity(0.82))
                            .disabled(libraryStore.isPerformingDeletion)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .fontWeight(.semibold)
                        .foregroundStyle(.white)
                        .disabled(libraryStore.isPerformingDeletion)
                }
            }
            .onAppear { reloadQueuedAssets() }
            .onChange(of: libraryStore.trashQueueOrder) { _, _ in reloadQueuedAssets() }
            .onChange(of: libraryStore.shrunkOriginalsRevision) { _, _ in reloadQueuedAssets() }
            .onChange(of: libraryStore.libraryChangeRevision) { _, _ in reloadQueuedAssets() }
            .onChange(of: libraryStore.trashQueueTotalBytes) { _, _ in recomputeTabBytes() }
            .onChange(of: libraryStore.indexRevision) { _, _ in recomputeTabBytes() }
            .sheet(
                isPresented: Binding(get: { videoToShrink != nil }, set: { if !$0 { videoToShrink = nil } }),
                onDismiss: { reloadQueuedAssets() }
            ) {
                if let video = videoToShrink {
                    VideoCompressSheet(asset: video, libraryStore: libraryStore)
                }
            }
            .confirmationDialog(
                keepConfirmationTitle,
                isPresented: $showClearQueueConfirmation,
                titleVisibility: .visible
            ) {
                Button(keepConfirmationButtonTitle) {
                    keepItemsInActiveTab()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Nothing will be deleted from your Photo Library.")
            }
            .alert("Deletion Failed", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("OK", role: .cancel) { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "An unexpected error occurred.")
            }
        }
        .preferredColorScheme(.dark)
    }

    // MARK: - 3-Pill Segmented Filter Selector

    private var segmentedFilterBar: some View {
        HStack(spacing: 4) {
            ForEach(TrashFilterTab.allCases) { tab in
                let isSelected = (selectedTab == tab)
                let tabCount = count(for: tab)

                Button {
                    guard selectedTab != tab else { return }
                    HapticsManager.shared.buttonTap()
                    withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
                        selectedTab = tab
                    }
                } label: {
                    Text("\(tab.title) (\(tabCount.formatted()))")
                        .font(.caption.weight(.bold).monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.80)
                        .foregroundStyle(tabForegroundColor(for: tab, isSelected: isSelected))
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 9)
                        .background {
                            if isSelected {
                                tabHighlightFill(for: tab)
                                    .clipShape(Capsule())
                                    .matchedGeometryEffect(id: "activeTrashTab", in: tabHighlightNamespace)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(4)
        .background(OLEDTheme.cardSurface, in: Capsule())
        .overlay(
            Capsule().strokeBorder(OLEDTheme.hairline, lineWidth: 1)
        )
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 10)
        .background(Color.black)
    }

    private func tabForegroundColor(for tab: TrashFilterTab, isSelected: Bool) -> Color {
        guard isSelected else { return .white.opacity(0.68) }
        switch tab {
        case .all: return .black
        case .manual: return .white
        case .shrunk: return .black
        }
    }

    @ViewBuilder
    private func tabHighlightFill(for tab: TrashFilterTab) -> some View {
        switch tab {
        case .all:
            Color.white
        case .manual:
            OLEDTheme.coralAccent
        case .shrunk:
            LinearGradient(
                colors: [OLEDTheme.emeraldAccent, OLEDTheme.cyanAccent],
                startPoint: .leading,
                endPoint: .trailing
            )
        }
    }

    // MARK: - Per-Tab Compact Empty State

    private var perTabEmptyState: some View {
        let isManualTab = (selectedTab == .manual)
        let iconName = isManualTab ? "checkmark.circle.fill" : "sparkles"
        let iconColor = isManualTab ? OLEDTheme.coralAccent : OLEDTheme.emeraldAccent
        let title = isManualTab ? "No manual deletions queued" : "No shrunk originals queued"
        let subtitle = isManualTab
            ? "Items you swipe left or manually select for deletion will appear here."
            : "Originals replaced by compressed photos or videos will appear here."

        let otherTab: TrashFilterTab? = {
            if isManualTab && !shrunkAssets.isEmpty { return .shrunk }
            if !isManualTab && !manualAssets.isEmpty { return .manual }
            return nil
        }()

        return VStack(spacing: 14) {
            Spacer()

            ZStack {
                Circle()
                    .fill(iconColor.opacity(0.14))
                    .frame(width: 56, height: 56)
                Image(systemName: iconName)
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(iconColor)
            }

            VStack(spacing: 6) {
                Text(title)
                    .font(.headline.weight(.bold))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)

                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.58))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)
            }

            if let otherTab {
                let otherCount = count(for: otherTab)
                let label = otherTab == .shrunk
                    ? "View Shrunk Originals (\(otherCount.formatted()))"
                    : "View Manual Deletions (\(otherCount.formatted()))"

                Button {
                    HapticsManager.shared.buttonTap()
                    withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
                        selectedTab = otherTab
                    }
                } label: {
                    Text(label)
                        .font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(OLEDTheme.elevatedSurface, in: Capsule())
                        .overlay(Capsule().strokeBorder(OLEDTheme.hairline, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .padding(.top, 4)
            }

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Tab-Scoped Destructive Footer

    private var deleteActionFooter: some View {
        VStack(spacing: 8) {
            Button { executeBatchDeletion() } label: {
                HStack(spacing: 8) {
                    if libraryStore.isPerformingDeletion {
                        ProgressView().tint(.white)
                    } else {
                        Image(systemName: "trash.fill").font(.body.weight(.bold))
                    }
                    Text(deleteButtonTitle)
                        .font(.headline.weight(.bold).monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 14)
                .padding(.vertical, 16)
                .background(OLEDTheme.coralAccent, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(displayedAssets.isEmpty || libraryStore.isPerformingDeletion)

            Text(deleteFooterCaption)
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.5))
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 10)
        .background(Color.black.opacity(0.92).background(.ultraThinMaterial).ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) { Rectangle().fill(OLEDTheme.hairline).frame(height: 0.75) }
    }

    private var deleteButtonTitle: String {
        if libraryStore.isPerformingDeletion {
            return selectedTab == .shrunk ? "Flushing Originals…" : "Deleting…"
        }
        let countText = displayedAssets.count.formatted()
        let detail = displayedBytes > 0
            ? "\(countText) • \(ByteSizeFormatter.format(displayedBytes))"
            : countText
        switch selectedTab {
        case .all:
            return "Delete All (\(detail))"
        case .manual:
            return "Delete Manual (\(detail))"
        case .shrunk:
            return "Flush Shrunk Originals (\(detail))"
        }
    }

    // MARK: - Actions & Partitioning

    private func reloadQueuedAssets() {
        let fetched = libraryStore.fetchQueuedTrashAssets()
        var manual: [PHAsset] = []
        var shrunk: [PHAsset] = []
        var shrunkIDs = Set<String>()
        manual.reserveCapacity(fetched.count)
        shrunk.reserveCapacity(fetched.count)

        for asset in fetched {
            let id = asset.localIdentifier
            if libraryStore.isShrunkOriginal(id) {
                shrunk.append(asset)
                shrunkIDs.insert(id)
            } else {
                manual.append(asset)
            }
        }

        allAssets = fetched
        manualAssets = manual
        shrunkAssets = shrunk
        shrunkIDSet = shrunkIDs
        recomputeTabBytes()
    }

    private func recomputeTabBytes() {
        let mBytes = libraryStore.cachedTotalBytes(for: manualAssets)
        let sBytes = libraryStore.cachedTotalBytes(for: shrunkAssets)
        manualBytes = mBytes
        shrunkBytes = sBytes
        allBytes = mBytes + sBytes
    }

    private func unqueueAsset(_ asset: PHAsset) {
        guard !libraryStore.isPerformingDeletion else { return }
        HapticsManager.shared.buttonTap()
        let id = asset.localIdentifier
        withAnimation(.easeInOut(duration: 0.18)) {
            allAssets.removeAll { $0.localIdentifier == id }
            manualAssets.removeAll { $0.localIdentifier == id }
            shrunkAssets.removeAll { $0.localIdentifier == id }
            shrunkIDSet.remove(id)
            recomputeTabBytes()
        }
        libraryStore.removeFromTrashQueue(assetID: id)
    }

    private func keepItemsInActiveTab() {
        guard !displayedAssets.isEmpty, !libraryStore.isPerformingDeletion else { return }
        HapticsManager.shared.buttonTap()
        let tabToClear = selectedTab
        let idsToRemove = displayedAssets.map(\.localIdentifier)

        withAnimation(.easeInOut(duration: 0.2)) {
            switch tabToClear {
            case .all:
                libraryStore.clearTrashQueue()
            case .manual, .shrunk:
                libraryStore.removeFromTrashQueue(assetIDs: idsToRemove)
            }
            reloadQueuedAssets()
        }
    }

    private func executeBatchDeletion() {
        guard !displayedAssets.isEmpty, !libraryStore.isPerformingDeletion else { return }
        let tabToDelete = selectedTab
        Task {
            let outcome = await libraryStore.deleteQueuedTrashAssets(for: tabToDelete)
            switch outcome {
            case .deleted(let count, let bytesFreed, _, let shrunkCleared):
                reloadQueuedAssets()
                victoryPayload = TrashVictoryPayload(
                    itemCount: count,
                    bytesReclaimed: bytesFreed,
                    shrunkOriginalsCleared: shrunkCleared
                )
            case .nothingToDelete:
                reloadQueuedAssets()
                if allAssets.isEmpty {
                    dismiss()
                }
            case .cancelled:
                break
            case .failed(let reason):
                errorMessage = reason
            }
        }
    }
}

@MainActor
struct TrashThumbnailCell: View {
    let asset: PHAsset
    let sideLength: CGFloat
    let fileSizeBytes: Int64?
    let isShrunkOriginal: Bool
    let showOriginBadge: Bool
    let onRestore: () -> Void
    let onShrinkVideo: (() -> Void)?

    @Environment(\.displayScale) private var displayScale
    @State private var thumbnail: UIImage?
    @State private var requestID: PHImageRequestID = PHInvalidImageRequestID
    @State private var loadedKey: String = ""

    private var targetPixelSize: CGSize {
        MediaCacheManager.pixelSize(for: CGSize(width: sideLength, height: sideLength), displayScale: displayScale)
    }

    private var requestKey: String {
        "\(asset.localIdentifier)|\(Int(targetPixelSize.width))x\(Int(targetPixelSize.height))"
    }

    var body: some View {
        ZStack {
            Button(action: onRestore) {
                ZStack {
                    Color(red: 0.11, green: 0.11, blue: 0.13)
                    if let thumbnail {
                        Image(uiImage: thumbnail)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: sideLength, height: sideLength)
                            .clipped()
                    } else {
                        ProgressView().controlSize(.mini).tint(.white.opacity(0.45))
                    }
                }
                .frame(width: sideLength, height: sideLength)
                .clipped()
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            VStack {
                HStack(spacing: 4) {
                    if asset.mediaType == .video, let onShrinkVideo {
                        Button {
                            HapticsManager.shared.buttonTap()
                            onShrinkVideo()
                        } label: {
                            Image(systemName: "arrow.down.right.and.arrow.up.left")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(6)
                                .background(OLEDTheme.violetAccent.opacity(0.92), in: Circle())
                        }
                        .buttonStyle(.plain)
                    }

                    if showOriginBadge {
                        originBadge
                            .allowsHitTesting(false)
                    }

                    Spacer(minLength: 2)

                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 19, weight: .semibold))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, Color.black.opacity(0.68))
                        .allowsHitTesting(false)
                }
                .padding(5)

                Spacer()

                HStack(spacing: 4) {
                    if let bytes = fileSizeBytes, bytes > 0 {
                        Text(ByteSizeFormatter.format(bytes))
                            .font(.system(size: 9.5, weight: .bold, design: .rounded).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Color.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    }
                    Spacer()
                    if asset.mediaType == .video {
                        Text(ByteSizeFormatter.formatDuration(asset.duration))
                            .font(.system(size: 9.5, weight: .semibold, design: .rounded).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Color.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    }
                }
                .padding(5)
                .allowsHitTesting(false)
            }
        }
        .frame(width: sideLength, height: sideLength)
        .clipped()
        .onAppear { loadThumb() }
        .onChange(of: requestKey) { _, _ in loadThumb() }
        .onDisappear { cancelThumb() }
    }

    @ViewBuilder
    private var originBadge: some View {
        if isShrunkOriginal {
            HStack(spacing: 2.5) {
                Image(systemName: "sparkles")
                    .font(.system(size: 8, weight: .bold))
                Text("Shrunk")
                    .font(.system(size: 9, weight: .bold, design: .rounded))
                    .lineLimit(1)
            }
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(.black)
            .padding(.horizontal, 5.5)
            .padding(.vertical, 2.5)
            .background(
                LinearGradient(
                    colors: [OLEDTheme.emeraldAccent, OLEDTheme.cyanAccent],
                    startPoint: .leading,
                    endPoint: .trailing
                ),
                in: Capsule()
            )
            .shadow(color: .black.opacity(0.45), radius: 2, y: 1)
        } else {
            Text("Manual")
                .font(.system(size: 9, weight: .bold, design: .rounded))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(.white)
                .padding(.horizontal, 5.5)
                .padding(.vertical, 2.5)
                .background(OLEDTheme.coralAccent.opacity(0.88), in: Capsule())
                .overlay(
                    Capsule().strokeBorder(Color.white.opacity(0.20), lineWidth: 0.5)
                )
                .shadow(color: .black.opacity(0.45), radius: 2, y: 1)
        }
    }

    private func loadThumb() {
        let key = requestKey
        guard key != loadedKey, targetPixelSize.width > 1, targetPixelSize.height > 1 else { return }
        cancelThumb()
        loadedKey = key
        requestID = MediaCacheManager.shared.requestGridThumbnail(for: asset, targetPixelSize: targetPixelSize) { img in
            guard loadedKey == key else { return }
            if let img { thumbnail = img }
        }
    }

    private func cancelThumb() {
        if requestID != PHInvalidImageRequestID {
            MediaCacheManager.shared.cancelRequest(requestID)
            requestID = PHInvalidImageRequestID
        }
    }
}
