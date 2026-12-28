import Photos
import SwiftUI

/// Full-screen OLED dark-mode swipe experience for any `SwipeDeckSource`
/// (All 4 Core Sections + Apps/Albums, No-GPS Junk, Heavy Days, Places, and Space Hogs).
/// Features 5 sort modes + Re-Shuffle, Time-Machine Jump Scrubber, sticky video audio,
/// an unmistakable 46pt+ primary Shrink button on video cards, Batch Shrink toolbar entry in Videos,
/// and live storage-reclaimed Trash Queue indicators.
@MainActor
struct SwipeSectionView: View {
    let source: SwipeDeckSource
    let libraryStore: PhotoLibraryStore

    @Environment(\.dismiss) private var dismiss

    @State private var viewModel: SwipeDeckViewModel
    @State private var programmaticDecision: SwipeDecision?
    @State private var showTrashSheet = false
    @State private var showTimeMachineSheet = false
    @State private var showBatchShrinkSheet = false
    @State private var showResetConfirmation = false
    @State private var showLimitedPicker = false
    @State private var videoAssetToCompress: PHAsset?
    @State private var photoAssetToCompress: PHAsset?
    @State private var activePhotoIsRAW: Bool = false
    @State private var activePhotoByteSize: Int64 = 0

    init(source: SwipeDeckSource, libraryStore: PhotoLibraryStore) {
        self.source = source
        self.libraryStore = libraryStore
        _viewModel = State(
            initialValue: SwipeDeckViewModel(source: source, libraryStore: libraryStore)
        )
    }

    init(section: MediaSection, libraryStore: PhotoLibraryStore) {
        self.init(source: .section(section), libraryStore: libraryStore)
    }

    private var activeVideoAsset: PHAsset? {
        guard let asset = viewModel.activeAsset, asset.mediaType == .video else { return nil }
        return asset
    }

    private var activePhotoAsset: PHAsset? {
        guard let asset = viewModel.activeAsset, asset.mediaType == .image else { return nil }
        return asset
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 0) {
                topBar
                progressStrip

                if source == .noGPSJunk {
                    noGPSFilterBar
                        .padding(.horizontal, 12)
                        .padding(.top, 9)
                }

                if viewModel.isRunningBackgroundIndexScan {
                    backgroundScanBanner
                        .padding(.horizontal, 12)
                        .padding(.top, 10)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }

                deckArea
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.horizontal, 10)
                    .padding(.top, 10)
                    .padding(.bottom, 10)

                // Prominent Shrink button for both Videos (Trim + 60fps HEVC) and Photos (ProRAW / HEIC)
                if let videoAsset = activeVideoAsset {
                    prominentVideoShrinkButton(for: videoAsset)
                        .padding(.horizontal, 18)
                        .padding(.bottom, 10)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                } else if let photoAsset = activePhotoAsset {
                    prominentPhotoShrinkButton(for: photoAsset)
                        .padding(.horizontal, 18)
                        .padding(.bottom, 10)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }

                bottomActionBar
                    .padding(.horizontal, 16)
                    .padding(.bottom, 14)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: viewModel.isRunningBackgroundIndexScan)
        .animation(.spring(response: 0.26, dampingFraction: 0.84), value: viewModel.activeAsset?.localIdentifier)
        .toolbar(.hidden, for: .navigationBar)
        .onAppear {
            viewModel.loadIfNeeded()
        }
        .task(id: viewModel.activeAsset?.localIdentifier) {
            await refreshActivePhotoShrinkBadge()
        }
        .onChange(of: libraryStore.libraryChangeRevision) { _, _ in
            viewModel.syncWithLibraryRevisionIfNeeded()
        }
        .onDisappear {
            viewModel.cleanupCaching()
        }
        .sheet(isPresented: $showTrashSheet) {
            TrashReviewSheet(libraryStore: libraryStore)
        }
        .sheet(isPresented: $showTimeMachineSheet) {
            TimeMachineSheet(
                source: source,
                noGPSFilter: viewModel.noGPSFilter,
                currentFilter: viewModel.timeFilter,
                libraryStore: libraryStore
            ) { selectedFilter in
                viewModel.setTimeFilter(selectedFilter)
            }
        }
        .sheet(isPresented: $showBatchShrinkSheet) {
            if let batchScope = source.batchShrinkScope {
                NavigationStack {
                    BatchMediaShrinkView(scope: batchScope, libraryStore: libraryStore)
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button("Done") { showBatchShrinkSheet = false }
                                    .fontWeight(.semibold)
                                    .foregroundStyle(.white)
                            }
                        }
                }
                .preferredColorScheme(.dark)
            }
        }
        .sheet(
            isPresented: Binding(
                get: { videoAssetToCompress != nil },
                set: { if !$0 { videoAssetToCompress = nil } }
            )
        ) {
            if let videoAsset = videoAssetToCompress {
                VideoCompressSheet(
                    asset: videoAsset,
                    libraryStore: libraryStore,
                    targetAlbumID: source.albumIdentifier
                ) {
                    if viewModel.activeAsset?.localIdentifier == videoAsset.localIdentifier {
                        viewModel.commitSwipe(.trash)
                    }
                }
            }
        }
        .sheet(
            isPresented: Binding(
                get: { photoAssetToCompress != nil },
                set: { if !$0 { photoAssetToCompress = nil } }
            )
        ) {
            if let photoAsset = photoAssetToCompress {
                PhotoCompressSheet(
                    asset: photoAsset,
                    libraryStore: libraryStore,
                    targetAlbumID: source.albumIdentifier
                ) {
                    if viewModel.activeAsset?.localIdentifier == photoAsset.localIdentifier {
                        viewModel.commitSwipe(.trash)
                    }
                }
            }
        }
        .limitedLibraryPicker(isPresented: $showLimitedPicker)
        .confirmationDialog(
            "Reset \(source.title) Progress?",
            isPresented: $showResetConfirmation,
            titleVisibility: .visible
        ) {
            Button("Reset Progress", role: .destructive) {
                viewModel.resetSectionProgress()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Reviewed items in \(source.title) will reappear so you can swipe through them again. Items already in your Trash Queue will stay queued.")
        }
    }

    // MARK: - Top Navigation & Controls

    private var topBar: some View {
        HStack(spacing: 7) {
            Button {
                HapticsManager.shared.buttonTap()
                dismiss()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(Color.white.opacity(0.10), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Back")

            VStack(alignment: .leading, spacing: 2) {
                Text(source.title)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)

                Text("\(viewModel.currentDisplayPosition.formatted()) / \(viewModel.totalCount.formatted())")
                    .font(.caption2.monospacedDigit().weight(.medium))
                    .foregroundStyle(.white.opacity(0.58))
            }

            Spacer(minLength: 4)

            // Batch Shrink toolbar shortcut inside Videos, Albums, and RAW Space Hogs
            if source.batchShrinkScope != nil {
                Button {
                    HapticsManager.shared.buttonTap()
                    showBatchShrinkSheet = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "square.stack.3d.down.right.fill")
                            .font(.caption2.weight(.bold))
                        Text("Batch")
                            .font(.caption.weight(.bold))
                    }
                    .foregroundStyle(Color(red: 0.34, green: 0.86, blue: 1.0))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Color(red: 0.14, green: 0.78, blue: 0.96).opacity(0.16), in: Capsule())
                    .overlay(
                        Capsule()
                            .strokeBorder(Color(red: 0.34, green: 0.86, blue: 1.0).opacity(0.35), lineWidth: 0.75)
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Batch Shrink \(source.title)")
            }

            // Time-Machine Jump Pill
            if source.supportsTimeMachine {
                HStack(spacing: 0) {
                    Button {
                        HapticsManager.shared.buttonTap()
                        showTimeMachineSheet = true
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "clock.arrow.circlepath")
                                .font(.caption2.weight(.bold))
                            Text(viewModel.timeFilter.chipTitle)
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                        }
                        .foregroundStyle(viewModel.timeFilter.isActive ? .black : .white.opacity(0.92))
                        .padding(.leading, 9)
                        .padding(.trailing, viewModel.timeFilter.isActive ? 5 : 9)
                        .padding(.vertical, 7)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Time Jump: \(viewModel.timeFilter.accessibilityTitle)")

                    if viewModel.timeFilter.isActive {
                        Button {
                            viewModel.clearTimeFilter()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.black.opacity(0.75))
                                .padding(.trailing, 7)
                                .padding(.vertical, 7)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Reset time filter to All Time")
                    }
                }
                .background(
                    Capsule()
                        .fill(viewModel.timeFilter.isActive ? source.accentColor : Color.white.opacity(0.10))
                )
                .overlay(
                    Capsule()
                        .strokeBorder(Color.white.opacity(viewModel.timeFilter.isActive ? 0.0 : 0.08), lineWidth: 0.75)
                )
            }

            // 5-Mode Sort Menu
            Menu {
                Section("Sort Order") {
                    ForEach(SortOrder.allCases) { order in
                        Button {
                            viewModel.setSortOrder(order)
                        } label: {
                            if viewModel.sortOrder == order {
                                Label(order.title, systemImage: "checkmark")
                            } else {
                                Label(order.title, systemImage: order.systemImage)
                            }
                        }
                    }
                }

                if viewModel.sortOrder == .randomized {
                    Section {
                        Button {
                            viewModel.reshuffle()
                        } label: {
                            Label("Re-Shuffle Now", systemImage: "shuffle")
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: viewModel.sortOrder.systemImage)
                        .font(.caption2.weight(.bold))
                    Text(viewModel.sortOrder.shortTitle)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(.white.opacity(0.92))
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .background(Color.white.opacity(0.10), in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.75)
                )
            }
            .accessibilityLabel("Sort order: \(viewModel.sortOrder.title)")

            // Options menu
            Menu {
                if source.batchShrinkScope != nil {
                    Button {
                        showBatchShrinkSheet = true
                    } label: {
                        Label("Batch Shrink \(source.title)…", systemImage: "square.stack.3d.down.right.fill")
                    }
                }

                if viewModel.sortOrder == .randomized {
                    Button {
                        viewModel.reshuffle()
                    } label: {
                        Label("Re-Shuffle Deck", systemImage: "shuffle")
                    }
                }

                if source.supportsTimeMachine {
                    Button {
                        showTimeMachineSheet = true
                    } label: {
                        Label("Time-Machine Jump…", systemImage: "clock.arrow.circlepath")
                    }
                }

                Section {
                    Button(role: .destructive) {
                        showResetConfirmation = true
                    } label: {
                        Label("Reset Reviewed Progress", systemImage: "arrow.counterclockwise")
                    }
                    .disabled(viewModel.reviewedCount == 0)
                }

                if libraryStore.isLimitedAccess {
                    Section {
                        Button {
                            showLimitedPicker = true
                        } label: {
                            Label("Select More Photos…", systemImage: "photo.badge.plus")
                        }
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(Color.white.opacity(0.10), in: Circle())
            }
            .accessibilityLabel("Section Options")
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 9)
    }

    private var progressStrip: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Rectangle()
                    .fill(Color.white.opacity(0.08))
                Rectangle()
                    .fill(source.accentColor)
                    .frame(width: max(0, geo.size.width * viewModel.progressFraction))
                    .animation(.easeOut(duration: 0.22), value: viewModel.progressFraction)
            }
        }
        .frame(height: 2.5)
    }

    // MARK: - No-GPS Quick Filter Chips

    private var noGPSFilterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(NoGPSFilterMode.allCases) { mode in
                    let isSelected = (viewModel.noGPSFilter == mode)
                    Button {
                        viewModel.setNoGPSFilter(mode)
                    } label: {
                        Text(mode.title)
                            .font(.caption.weight(.bold))
                            .foregroundStyle(isSelected ? .black : .white.opacity(0.85))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(
                                isSelected ? source.accentColor : Color.white.opacity(0.10),
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var backgroundScanBanner: some View {
        VStack(spacing: 8) {
            HStack {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(source.accentColor)
                    Text(viewModel.scanBannerTitle)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                }

                Spacer()

                Text("\(viewModel.scanCompleted.formatted()) / \(viewModel.scanTotal.formatted())")
                    .font(.caption2.monospacedDigit().weight(.medium))
                    .foregroundStyle(.white.opacity(0.7))

                if viewModel.canCancelScanToNewest {
                    Button("Cancel") {
                        viewModel.cancelSizeScan()
                    }
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Color(red: 1.0, green: 0.42, blue: 0.46))
                    .padding(.leading, 6)
                }
            }

            ProgressView(value: viewModel.scanProgress)
                .tint(source.accentColor)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color(red: 0.10, green: 0.10, blue: 0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(source.accentColor.opacity(0.32), lineWidth: 0.8)
        )
    }

    // MARK: - Prominent Shrink Buttons (Video Trim+FPS & Photo/ProRAW HEIC)

    private func prominentVideoShrinkButton(for videoAsset: PHAsset) -> some View {
        Button {
            HapticsManager.shared.buttonTap()
            videoAssetToCompress = videoAsset
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "arrow.down.right.and.arrow.up.left")
                    .font(.system(size: 16, weight: .bold))
                Text("Shrink Video")
                    .font(.subheadline.weight(.heavy))
                Text("• Trim & Keep FPS")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.86))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 22)
            .frame(maxWidth: .infinity, minHeight: 46)
            .background(
                LinearGradient(
                    colors: [
                        Color(red: 0.08, green: 0.56, blue: 0.84),
                        Color(red: 0.36, green: 0.32, blue: 0.92)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                ),
                in: Capsule()
            )
            .overlay(
                Capsule()
                    .strokeBorder(Color(red: 0.48, green: 0.90, blue: 1.0).opacity(0.55), lineWidth: 1.2)
            )
            .shadow(color: Color(red: 0.14, green: 0.60, blue: 0.95).opacity(0.35), radius: 10, y: 4)
        }
        .buttonStyle(ActionCircleButtonStyle())
        .accessibilityLabel("Shrink video, trim clip and preserve original frame rate")
    }

    private func prominentPhotoShrinkButton(for photoAsset: PHAsset) -> some View {
        let isRAW = activePhotoIsRAW
        let isLarge = activePhotoByteSize > 3_000_000

        return Button {
            HapticsManager.shared.buttonTap()
            photoAssetToCompress = photoAsset
        } label: {
            HStack(spacing: 9) {
                Image(systemName: isRAW ? "camera.aperture" : "arrow.down.right.and.arrow.up.left")
                    .font(.system(size: 15, weight: .bold))

                if isRAW {
                    Text("RAW")
                        .font(.system(size: 10, weight: .black))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color(red: 1.0, green: 0.82, blue: 0.32), in: Capsule())
                }

                Text(isRAW ? "Shrink ProRAW" : "Shrink Photo")
                    .font(.subheadline.weight(.heavy))

                if isRAW {
                    Text("• HEIC P3")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.86))
                } else if isLarge {
                    Text("• \(ByteSizeFormatter.format(activePhotoByteSize))")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.86))
                } else {
                    Text("• HEIC")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.70))
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 20)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(photoShrinkBackground(isRAW: isRAW, isLarge: isLarge), in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(
                        isRAW
                            ? Color(red: 1.0, green: 0.80, blue: 0.34).opacity(0.75)
                            : (isLarge ? Color(red: 0.30, green: 0.90, blue: 0.78).opacity(0.55) : Color.white.opacity(0.16)),
                        lineWidth: isRAW ? 1.3 : 1.0
                    )
            )
            .shadow(
                color: isRAW
                    ? Color(red: 1.0, green: 0.64, blue: 0.16).opacity(0.35)
                    : (isLarge ? Color(red: 0.14, green: 0.72, blue: 0.64).opacity(0.26) : .clear),
                radius: 8,
                y: 3
            )
        }
        .buttonStyle(ActionCircleButtonStyle())
        .accessibilityLabel(isRAW ? "Shrink ProRAW photo to HEIC" : "Shrink photo to HEIC")
    }

    private func photoShrinkBackground(isRAW: Bool, isLarge: Bool) -> LinearGradient {
        if isRAW {
            return LinearGradient(
                colors: [
                    Color(red: 0.86, green: 0.46, blue: 0.08),
                    Color(red: 0.68, green: 0.28, blue: 0.08)
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
        } else if isLarge {
            return LinearGradient(
                colors: [
                    Color(red: 0.08, green: 0.56, blue: 0.54),
                    Color(red: 0.10, green: 0.42, blue: 0.66)
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
        } else {
            return LinearGradient(
                colors: [
                    Color(red: 0.13, green: 0.14, blue: 0.16),
                    Color(red: 0.10, green: 0.11, blue: 0.13)
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
        }
    }

    private func refreshActivePhotoShrinkBadge() async {
        guard let photo = activePhotoAsset else {
            activePhotoIsRAW = false
            activePhotoByteSize = 0
            return
        }
        let targetID = photo.localIdentifier
        activePhotoByteSize = libraryStore.cachedFileSize(for: targetID) ?? 0
        activePhotoIsRAW = false

        let resolvedSize = await libraryStore.resolveFileSize(for: photo)
        let specs = await PhotoCompressorService.inspectSpecs(for: photo, knownByteSize: resolvedSize)
        guard !Task.isCancelled, viewModel.activeAsset?.localIdentifier == targetID else { return }
        activePhotoByteSize = specs.fileSizeBytes
        activePhotoIsRAW = specs.isRAW
    }

    // MARK: - Main Card Deck / Empty States

    @ViewBuilder
    private var deckArea: some View {
        if viewModel.isRunningBackgroundIndexScan {
            VStack(spacing: 14) {
                Image(systemName: source.systemImage)
                    .font(.system(size: 36))
                    .foregroundStyle(source.accentColor)
                Text(viewModel.scanBannerTitle)
                    .font(.headline)
                    .foregroundStyle(.white)
                Text(viewModel.scanBannerSubtitle)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.58))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if viewModel.isLoadingDeck {
            VStack(spacing: 14) {
                ProgressView()
                    .controlSize(.regular)
                    .tint(.white)
                Text("Resuming where you left off…")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.62))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if viewModel.isSectionEmpty {
            emptySectionView
        } else if viewModel.isSectionCompleted {
            completedSectionView
        } else {
            SwipeCardDeckView(
                visibleAssets: viewModel.visibleAssets,
                libraryStore: libraryStore,
                isOverlayActive: showTrashSheet
                    || showTimeMachineSheet
                    || showBatchShrinkSheet
                    || showResetConfirmation
                    || showLimitedPicker
                    || videoAssetToCompress != nil
                    || photoAssetToCompress != nil,
                programmaticDecision: $programmaticDecision,
                onCardSizeChange: { size, scale in
                    viewModel.updateCardPointSize(size, displayScale: scale)
                },
                onCommitSwipe: { decision in
                    viewModel.commitSwipe(decision)
                }
            )
        }
    }

    private var emptySectionView: some View {
        VStack(spacing: 18) {
            ContentUnavailableView(
                viewModel.timeFilter.isActive
                    ? "No Items in \(viewModel.timeFilter.chipTitle)"
                    : "No \(source.title)",
                systemImage: viewModel.timeFilter.isActive ? "calendar.badge.exclamationmark" : source.systemImage,
                description: Text(
                    viewModel.timeFilter.isActive
                        ? "Try choosing another date range or reset back to All Time."
                        : source.emptyStateDescription
                )
            )
            .foregroundStyle(.white)

            if viewModel.timeFilter.isActive {
                Button {
                    viewModel.clearTimeFilter()
                } label: {
                    Label("Back to All Time", systemImage: "arrow.counterclockwise")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 12)
                        .background(Color.white, in: Capsule())
                }
                .buttonStyle(.plain)
            } else if libraryStore.isLimitedAccess {
                Button {
                    showLimitedPicker = true
                } label: {
                    Label("Select More Photos", systemImage: "photo.badge.plus")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 12)
                        .background(Color(red: 1.0, green: 0.76, blue: 0.28), in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var completedSectionView: some View {
        VStack(spacing: 22) {
            ZStack {
                Circle()
                    .fill(Color(red: 0.20, green: 0.86, blue: 0.48).opacity(0.16))
                    .frame(width: 84, height: 84)
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 42, weight: .semibold))
                    .foregroundStyle(Color(red: 0.20, green: 0.86, blue: 0.48))
            }

            VStack(spacing: 6) {
                Text("All Caught Up!")
                    .font(.title2.bold())
                    .foregroundStyle(.white)

                Text(
                    viewModel.timeFilter.isActive
                        ? "You reviewed all \(viewModel.totalCount.formatted()) items in \(viewModel.timeFilter.chipTitle)."
                        : "You reviewed all \(viewModel.totalCount.formatted()) items in \(source.title)."
                )
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.64))
                .multilineTextAlignment(.center)
            }

            VStack(spacing: 12) {
                if libraryStore.trashCount > 0 {
                    Button {
                        HapticsManager.shared.buttonTap()
                        showTrashSheet = true
                    } label: {
                        Label(trashSummaryLabel, systemImage: "trash.fill")
                            .font(.headline)
                            .foregroundStyle(.white)
                            .frame(maxWidth: 280)
                            .padding(.vertical, 14)
                            .background(
                                Color(red: 0.92, green: 0.22, blue: 0.28),
                                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                            )
                    }
                    .buttonStyle(.plain)
                }

                if viewModel.timeFilter.isActive {
                    Button {
                        viewModel.clearTimeFilter()
                    } label: {
                        Label("Show All Time", systemImage: "clock.arrow.circlepath")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.black)
                            .frame(maxWidth: 280)
                            .padding(.vertical, 13)
                            .background(Color.white, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    showResetConfirmation = true
                } label: {
                    Label("Reset Progress", systemImage: "arrow.counterclockwise")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.88))
                        .frame(maxWidth: 280)
                        .padding(.vertical, 13)
                        .background(
                            Color.white.opacity(0.10),
                            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var trashSummaryLabel: String {
        if libraryStore.trashQueueTotalBytes > 0 {
            return "Review Trash (\(libraryStore.trashCount) • \(ByteSizeFormatter.format(libraryStore.trashQueueTotalBytes)))"
        }
        return "Review Trash (\(libraryStore.trashCount))"
    }

    // MARK: - Bottom Quick-Action Bar

    private var bottomActionBar: some View {
        HStack(spacing: 14) {
            actionCircleButton(
                systemImage: "arrow.uturn.backward",
                diameter: 50,
                iconSize: 18,
                foreground: viewModel.canUndo ? .white : .white.opacity(0.28),
                background: Color(red: 0.12, green: 0.12, blue: 0.14),
                borderColor: Color.white.opacity(viewModel.canUndo ? 0.14 : 0.05),
                accessibilityLabel: "Undo last swipe"
            ) {
                viewModel.undoLastSwipe()
            }
            .disabled(!viewModel.canUndo)

            if viewModel.sortOrder == .randomized {
                actionCircleButton(
                    systemImage: "shuffle",
                    diameter: 46,
                    iconSize: 17,
                    foreground: source.accentColor,
                    background: source.accentColor.opacity(0.15),
                    borderColor: source.accentColor.opacity(0.35),
                    accessibilityLabel: "Re-Shuffle cards"
                ) {
                    viewModel.reshuffle()
                }
            }

            actionCircleButton(
                systemImage: "trash.fill",
                diameter: 62,
                iconSize: 23,
                foreground: viewModel.visibleAssets.isEmpty
                    ? Color(red: 1.0, green: 0.30, blue: 0.36).opacity(0.3)
                    : Color(red: 1.0, green: 0.30, blue: 0.36),
                background: Color(red: 1.0, green: 0.25, blue: 0.31).opacity(0.16),
                borderColor: Color(red: 1.0, green: 0.28, blue: 0.34).opacity(0.42),
                accessibilityLabel: "Move to Trash Queue"
            ) {
                programmaticDecision = .trash
            }
            .disabled(viewModel.visibleAssets.isEmpty)

            actionCircleButton(
                systemImage: "checkmark",
                diameter: 62,
                iconSize: 24,
                foreground: viewModel.visibleAssets.isEmpty
                    ? Color(red: 0.20, green: 0.86, blue: 0.48).opacity(0.3)
                    : Color(red: 0.20, green: 0.86, blue: 0.48),
                background: Color(red: 0.20, green: 0.86, blue: 0.48).opacity(0.16),
                borderColor: Color(red: 0.20, green: 0.86, blue: 0.48).opacity(0.42),
                accessibilityLabel: "Keep item"
            ) {
                programmaticDecision = .keep
            }
            .disabled(viewModel.visibleAssets.isEmpty)

            Button {
                HapticsManager.shared.buttonTap()
                showTrashSheet = true
            } label: {
                VStack(spacing: 2) {
                    HStack(spacing: 4) {
                        Image(systemName: "tray.full.fill")
                            .font(.system(size: 13, weight: .bold))
                        Text("\(libraryStore.trashCount)")
                            .font(.system(size: 13, weight: .bold, design: .rounded).monospacedDigit())
                    }
                    if libraryStore.trashCount > 0 && libraryStore.trashQueueTotalBytes > 0 {
                        Text(ByteSizeFormatter.format(libraryStore.trashQueueTotalBytes))
                            .font(.system(size: 10, weight: .semibold, design: .rounded).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.9))
                            .lineLimit(1)
                    }
                }
                .foregroundStyle(libraryStore.trashCount > 0 ? .white : .white.opacity(0.65))
                .padding(.horizontal, 12)
                .frame(minWidth: 54, minHeight: 50)
                .background(
                    RoundedRectangle(cornerRadius: 25, style: .continuous)
                        .fill(
                            libraryStore.trashCount > 0
                                ? Color(red: 0.88, green: 0.20, blue: 0.26)
                                : Color(red: 0.12, green: 0.12, blue: 0.14)
                        )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 25, style: .continuous)
                        .strokeBorder(
                            Color.white.opacity(libraryStore.trashCount > 0 ? 0.20 : 0.12),
                            lineWidth: 1
                        )
                )
            }
            .buttonStyle(ActionCircleButtonStyle())
            .accessibilityLabel(trashSummaryLabel)
        }
    }

    private func actionCircleButton(
        systemImage: String,
        diameter: CGFloat,
        iconSize: CGFloat,
        foreground: Color,
        background: Color,
        borderColor: Color,
        accessibilityLabel: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Circle()
                .fill(background)
                .frame(width: diameter, height: diameter)
                .overlay(
                    Circle()
                        .strokeBorder(borderColor, lineWidth: 1.2)
                )
                .overlay {
                    Image(systemName: systemImage)
                        .font(.system(size: iconSize, weight: .bold))
                        .foregroundStyle(foreground)
                }
        }
        .buttonStyle(ActionCircleButtonStyle())
        .accessibilityLabel(accessibilityLabel)
    }
}

private struct ActionCircleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.90 : 1.0)
            .animation(.spring(response: 0.20, dampingFraction: 0.72), value: configuration.isPressed)
    }
}
