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
        case .all: return L10n.t("All")
        case .manual: return L10n.t("Manual")
        case .shrunk: return L10n.t("Shrunk")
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
    @EnvironmentObject private var languageManager: AppLanguageManager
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
        if photos > 0 { parts.append(L10n.countPhotos(photos)) }
        if videos > 0 { parts.append(L10n.countVideos(videos)) }
        if displayedBytes > 0 { parts.append(ByteSizeFormatter.format(displayedBytes)) }
        return parts.isEmpty ? L10n.pick("No items queued", ar: "لا توجد عناصر") : parts.joined(separator: " · ")
    }

    private var infoHintText: String {
        switch selectedTab {
        case .shrunk:
            return L10n.pick(
                "Tap item to keep • Originals replaced by shrunk copies",
                ar: "اضغط على أي عنصر لإبقائه • أصول تم استبدالها بنسخ مضغوطة"
            )
        case .all, .manual:
            return L10n.pick(
                "Tap item to keep • Purple shrinks videos",
                ar: "اضغط على أي عنصر لإبقائه • البنفسجي لضغط الفيديو"
            )
        }
    }

    private var keepToolbarTitle: String {
        switch selectedTab {
        case .all: return L10n.pick("Keep All", ar: "إبقاء الكل")
        case .manual: return L10n.pick("Keep Manual", ar: "إبقاء اليدوي")
        case .shrunk: return L10n.pick("Keep Shrunk", ar: "إبقاء الأصول")
        }
    }

    private var keepConfirmationTitle: String {
        let n = displayedAssets.count
        switch selectedTab {
        case .all:
            return L10n.pick(
                "Remove all \(L10n.countItems(n)) from Trash Queue?",
                ar: "إزالة كل العناصر (\(L10n.num(n))) من سلة المحذوفات؟"
            )
        case .manual:
            return L10n.pick(
                "Remove \(L10n.num(n)) manual \(n == 1 ? "item" : "items") from Trash Queue?",
                ar: "إزالة \(L10n.num(n)) من المحذوفات اليدوية من السلة؟"
            )
        case .shrunk:
            return L10n.pick(
                "Remove \(L10n.countOriginals(n)) from Trash Queue?",
                ar: "إزالة \(L10n.countOriginals(n)) مضغوطة من سلة المحذوفات؟"
            )
        }
    }

    private var keepConfirmationButtonTitle: String {
        switch selectedTab {
        case .all: return L10n.pick("Keep All Items", ar: "إبقاء جميع العناصر")
        case .manual: return L10n.pick("Keep Manual Items", ar: "إبقاء العناصر اليدوية")
        case .shrunk: return L10n.pick("Keep Shrunk Originals", ar: "إبقاء الأصول المضغوطة")
        }
    }

    private var activeSweepTitle: String {
        switch selectedTab {
        case .all: return L10n.pick("Sweeping Trash Queue…", ar: "جارٍ تفريغ سلة المحذوفات…")
        case .manual: return L10n.pick("Deleting Manual Items…", ar: "جارٍ حذف المختار يدوياً…")
        case .shrunk: return L10n.pick("Flushing Shrunk Originals…", ar: "جارٍ حذف الأصول المضغوطة…")
        }
    }

    private var activeSweepSubtitle: String {
        switch selectedTab {
        case .all:
            return L10n.pick(
                "Confirm deletion in Apple Photos to clear all queued items.",
                ar: "أكّد الحذف في صور Apple لتفريغ جميع العناصر المحددة."
            )
        case .manual:
            return shrunkAssets.isEmpty
                ? L10n.pick(
                    "Confirm deletion in Apple Photos to clear selected manual items.",
                    ar: "أكّد الحذف في صور Apple لحذف العناصر المختارة يدوياً."
                )
                : L10n.pick(
                    "Confirm deletion in Apple Photos. Shrunk originals remain untouched.",
                    ar: "أكّد الحذف في صور Apple. ستبقى الأصول المضغوطة دون مساس."
                )
        case .shrunk:
            return manualAssets.isEmpty
                ? L10n.pick(
                    "Confirm deletion in Apple Photos to flush replaced originals.",
                    ar: "أكّد الحذف في صور Apple لحذف الأصول المضغوطة."
                )
                : L10n.pick(
                    "Confirm deletion in Apple Photos. Manual deletions remain untouched for review.",
                    ar: "أكّد الحذف في صور Apple. ستبقى المحذوفات اليدوية للمراجعة."
                )
        }
    }

    private var deleteFooterCaption: String {
        switch selectedTab {
        case .all:
            return L10n.pick(
                "Deleted items move to iOS Recently Deleted for 30 days.",
                ar: "تنتقل العناصر المحذوفة إلى «المحذوفة مؤخراً» لمدة 30 يوماً."
            )
        case .manual:
            return shrunkAssets.isEmpty
                ? L10n.pick(
                    "Manual deletions move to iOS Recently Deleted for 30 days.",
                    ar: "تنتقل المحذوفات اليدوية إلى «المحذوفة مؤخراً» لمدة 30 يوماً."
                )
                : L10n.pick(
                    "Moves only manual items to Recently Deleted. Shrunk originals stay queued.",
                    ar: "ينقل المختار يدوياً فقط إلى المحذوفة مؤخراً، وتبقى الأصول المضغوطة في السلة."
                )
        case .shrunk:
            return manualAssets.isEmpty
                ? L10n.pick(
                    "Replaced originals move to iOS Recently Deleted for 30 days.",
                    ar: "تنتقل الأصول المضغوطة إلى «المحذوفة مؤخراً» لمدة 30 يوماً."
                )
                : L10n.pick(
                    "Flushes only replaced originals. Manual items stay untouched for review.",
                    ar: "يحذف الأصول المضغوطة فقط، وتبقى المحذوفات اليدوية للمراجعة."
                )
        }
    }

    var body: some View {
        let _ = languageManager.language
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                if allAssets.isEmpty && victoryPayload == nil {
                    ContentUnavailableView(
                        L10n.pick("Trash Queue Empty", ar: "سلة المحذوفات فارغة"),
                        systemImage: "trash",
                        description: Text(L10n.pick(
                            "Swipe left or select items in any Grid or Wave to queue them here for one-tap batch deletion.",
                            ar: "اسحب لليسار أو حدد العناصر من الشبكة أو الدفعات لإضافتها هنا وحذفها بضغطة واحدة."
                        ))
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
            .navigationTitle(L10n.t("Trash Queue"))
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
                    Button(L10n.t("Done")) { dismiss() }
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
                        .applyAppLanguage()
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
                Button(L10n.t("Cancel"), role: .cancel) {}
            } message: {
                Text(L10n.pick("Nothing will be deleted from your Photo Library.", ar: "لن يتم حذف أي شيء من مكتبة الصور."))
            }
            .alert(L10n.pick("Deletion Failed", ar: "تعذر الحذف"), isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button(L10n.t("OK"), role: .cancel) { errorMessage = nil }
            } message: {
                Text(errorMessage ?? L10n.pick("An unexpected error occurred.", ar: "حدث خطأ غير متوقع."))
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
                    Text("\(tab.title) (\(L10n.num(tabCount)))")
                        .font(.caption.weight(.bold).monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.72)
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
        let title = isManualTab
            ? L10n.pick("No manual deletions queued", ar: "لا توجد محذوفات يدوية")
            : L10n.pick("No shrunk originals queued", ar: "لا توجد أصول مضغوطة")
        let subtitle = isManualTab
            ? L10n.pick(
                "Items you swipe left or manually select for deletion will appear here.",
                ar: "العناصر التي تسحبها لليسار أو تختار حذفها يدوياً ستظهر هنا."
            )
            : L10n.pick(
                "Originals replaced by compressed photos or videos will appear here.",
                ar: "الأصول التي استُبدلت بنسخ مضغوطة من الصور أو الفيديوهات ستظهر هنا."
            )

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
                    ? L10n.pick("View Shrunk Originals (\(L10n.num(otherCount)))", ar: "عرض الأصول المضغوطة (\(L10n.num(otherCount)))")
                    : L10n.pick("View Manual Deletions (\(L10n.num(otherCount)))", ar: "عرض المحذوفات اليدوية (\(L10n.num(otherCount)))")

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
            return selectedTab == .shrunk
                ? L10n.pick("Flushing Originals…", ar: "جارٍ حذف الأصول…")
                : L10n.pick("Deleting…", ar: "جارٍ الحذف…")
        }
        let countText = L10n.num(displayedAssets.count)
        let detail = displayedBytes > 0
            ? "\(countText) • \(ByteSizeFormatter.format(displayedBytes))"
            : countText
        switch selectedTab {
        case .all:
            return L10n.pick("Delete All (\(detail))", ar: "حذف الكل (\(detail))")
        case .manual:
            return L10n.pick("Delete Manual (\(detail))", ar: "حذف المختار يدوياً (\(detail))")
        case .shrunk:
            return L10n.pick("Flush Shrunk Originals (\(detail))", ar: "حذف الأصول المضغوطة (\(detail))")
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
    @EnvironmentObject private var languageManager: AppLanguageManager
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
        let _ = languageManager.language
        if isShrunkOriginal {
            HStack(spacing: 2.5) {
                Image(systemName: "sparkles")
                    .font(.system(size: 8, weight: .bold))
                Text(L10n.pick("Shrunk", ar: "مضغوط"))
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
            Text(L10n.pick("Manual", ar: "يدوي"))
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
