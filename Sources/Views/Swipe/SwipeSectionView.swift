import Photos
import SwiftUI

/// Full-screen OLED dark-mode swipe experience for a single `MediaSection`,
/// featuring 5 sort modes + Re-Shuffle, Time-Machine Jump Scrubber, 60fps Video Shrink,
/// and live storage-reclaimed Trash Queue indicators.
@MainActor
struct SwipeSectionView: View {
    let section: MediaSection
    let libraryStore: PhotoLibraryStore

    @Environment(\.dismiss) private var dismiss

    @State private var viewModel: SwipeDeckViewModel
    @State private var programmaticDecision: SwipeDecision?
    @State private var showTrashSheet = false
    @State private var showTimeMachineSheet = false
    @State private var showResetConfirmation = false
    @State private var showLimitedPicker = false
    @State private var videoAssetToCompress: PHAsset?

    init(section: MediaSection, libraryStore: PhotoLibraryStore) {
        self.section = section
        self.libraryStore = libraryStore
        _viewModel = State(
            initialValue: SwipeDeckViewModel(section: section, libraryStore: libraryStore)
        )
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 0) {
                topBar
                progressStrip

                if viewModel.isScanningFileSizes {
                    sizeScanBanner
                        .padding(.horizontal, 12)
                        .padding(.top, 10)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }

                deckArea
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.horizontal, 10)
                    .padding(.top, 10)
                    .padding(.bottom, 12)

                bottomActionBar
                    .padding(.horizontal, 16)
                    .padding(.bottom, 14)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: viewModel.isScanningFileSizes)
        .toolbar(.hidden, for: .navigationBar)
        .onAppear {
            viewModel.loadIfNeeded()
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
                section: section,
                currentFilter: viewModel.timeFilter,
                libraryStore: libraryStore
            ) { selectedFilter in
                viewModel.setTimeFilter(selectedFilter)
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
                    libraryStore: libraryStore
                ) {
                    // Original was queued into Trash; advance deck cleanly if it is still the top card.
                    if viewModel.activeAsset?.localIdentifier == videoAsset.localIdentifier {
                        viewModel.commitSwipe(.trash)
                    }
                }
            }
        }
        .limitedLibraryPicker(isPresented: $showLimitedPicker)
        .confirmationDialog(
            "Reset \(section.title) Progress?",
            isPresented: $showResetConfirmation,
            titleVisibility: .visible
        ) {
            Button("Reset Progress", role: .destructive) {
                viewModel.resetSectionProgress()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Reviewed items in \(section.title) will reappear so you can swipe through them again. Items already in your Trash Queue will stay queued.")
        }
    }

    // MARK: - Top Navigation & Controls

    private var topBar: some View {
        HStack(spacing: 8) {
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
            .accessibilityLabel("Back to Home")

            VStack(alignment: .leading, spacing: 2) {
                Text(section.title)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)

                Text("\(viewModel.currentDisplayPosition.formatted()) / \(viewModel.totalCount.formatted())")
                    .font(.caption2.monospacedDigit().weight(.medium))
                    .foregroundStyle(.white.opacity(0.58))
            }

            Spacer(minLength: 4)

            // Time-Machine Jump Pill (with inline one-tap clear '×' when active)
            HStack(spacing: 0) {
                Button {
                    HapticsManager.shared.buttonTap()
                    showTimeMachineSheet = true
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.caption2.weight(.bold))
                        Text(viewModel.timeFilter.chipTitle)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(viewModel.timeFilter.isActive ? .black : .white.opacity(0.92))
                    .padding(.leading, 10)
                    .padding(.trailing, viewModel.timeFilter.isActive ? 6 : 10)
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
                    .fill(viewModel.timeFilter.isActive ? section.accentColor : Color.white.opacity(0.10))
            )
            .overlay(
                Capsule()
                    .strokeBorder(Color.white.opacity(viewModel.timeFilter.isActive ? 0.0 : 0.08), lineWidth: 0.75)
            )

            // 5-Mode Sort Menu (with quick Re-Shuffle inside Randomize mode)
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
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Color.white.opacity(0.10), in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.75)
                )
            }
            .accessibilityLabel("Sort order: \(viewModel.sortOrder.title)")

            // Options menu (Re-Shuffle shortcut, Reset Progress, Limited Access)
            Menu {
                if viewModel.sortOrder == .randomized {
                    Button {
                        viewModel.reshuffle()
                    } label: {
                        Label("Re-Shuffle Deck", systemImage: "shuffle")
                    }
                }

                Button {
                    showTimeMachineSheet = true
                } label: {
                    Label("Time-Machine Jump…", systemImage: "clock.arrow.circlepath")
                }

                Section {
                    Button(role: .destructive) {
                        showResetConfirmation = true
                    } label: {
                        Label("Reset Reviewed Progress", systemImage: "arrow.counterclockwise")
                    }
                    .disabled(libraryStore.reviewedCount(for: section) == 0)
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
                    .fill(section.accentColor)
                    .frame(width: max(0, geo.size.width * viewModel.progressFraction))
                    .animation(.easeOut(duration: 0.22), value: viewModel.progressFraction)
            }
        }
        .frame(height: 2.5)
    }

    private var sizeScanBanner: some View {
        VStack(spacing: 8) {
            HStack {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(section.accentColor)
                    Text("Sorting by \(viewModel.sortOrder.shortTitle)…")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                }

                Spacer()

                Text("\(viewModel.sizeScanCompleted.formatted()) / \(viewModel.sizeScanTotal.formatted())")
                    .font(.caption2.monospacedDigit().weight(.medium))
                    .foregroundStyle(.white.opacity(0.7))

                Button("Cancel") {
                    viewModel.cancelSizeScan()
                }
                .font(.caption.weight(.bold))
                .foregroundStyle(Color(red: 1.0, green: 0.42, blue: 0.46))
                .padding(.leading, 6)
            }

            ProgressView(value: viewModel.sizeScanProgress)
                .tint(section.accentColor)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color(red: 0.10, green: 0.10, blue: 0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(section.accentColor.opacity(0.32), lineWidth: 0.8)
        )
    }

    // MARK: - Main Card Deck / Empty States

    @ViewBuilder
    private var deckArea: some View {
        if viewModel.isScanningFileSizes {
            VStack(spacing: 14) {
                Image(systemName: "externaldrive.fill.badge.timemachine")
                    .font(.system(size: 36))
                    .foregroundStyle(section.accentColor)
                Text("Reading file sizes…")
                    .font(.headline)
                    .foregroundStyle(.white)
                Text("Sizes are cached locally so future sorts are near-instant.")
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
                    || showResetConfirmation
                    || showLimitedPicker
                    || videoAssetToCompress != nil,
                programmaticDecision: $programmaticDecision,
                onCardSizeChange: { size, scale in
                    viewModel.updateCardPointSize(size, displayScale: scale)
                },
                onCommitSwipe: { decision in
                    viewModel.commitSwipe(decision)
                },
                onRequestCompressVideo: { videoAsset in
                    videoAssetToCompress = videoAsset
                }
            )
        }
    }

    private var emptySectionView: some View {
        VStack(spacing: 18) {
            ContentUnavailableView(
                viewModel.timeFilter.isActive
                    ? "No Items in \(viewModel.timeFilter.chipTitle)"
                    : "No \(section.title)",
                systemImage: viewModel.timeFilter.isActive ? "calendar.badge.exclamationmark" : section.systemImage,
                description: Text(
                    viewModel.timeFilter.isActive
                        ? "Try choosing another date range or reset back to All Time."
                        : section.emptyStateDescription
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
                        : "You reviewed all \(viewModel.totalCount.formatted()) items in \(section.title)."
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
                        Label(
                            trashSummaryLabel,
                            systemImage: "trash.fill"
                        )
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
                    Label("Reset Section Progress", systemImage: "arrow.counterclockwise")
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
            // Undo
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

            // Re-Shuffle quick button when in Randomize mode
            if viewModel.sortOrder == .randomized {
                actionCircleButton(
                    systemImage: "shuffle",
                    diameter: 46,
                    iconSize: 17,
                    foreground: section.accentColor,
                    background: section.accentColor.opacity(0.15),
                    borderColor: section.accentColor.opacity(0.35),
                    accessibilityLabel: "Re-Shuffle cards"
                ) {
                    viewModel.reshuffle()
                }
            }

            // Trash (Swipe Left)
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

            // Keep (Swipe Right)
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

            // Live Storage-Reclaimed Trash Queue Pill (e.g., "14 • 1.84 GB")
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
