import SwiftUI

/// Full-screen OLED dark-mode swipe experience for a single `MediaSection`.
@MainActor
struct SwipeSectionView: View {
    let section: MediaSection
    let libraryStore: PhotoLibraryStore

    @Environment(\.dismiss) private var dismiss

    @State private var viewModel: SwipeDeckViewModel
    @State private var programmaticDecision: SwipeDecision?
    @State private var showTrashSheet = false
    @State private var showResetConfirmation = false
    @State private var showLimitedPicker = false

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

                deckArea
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.horizontal, 10)
                    .padding(.top, 10)
                    .padding(.bottom, 12)

                bottomActionBar
                    .padding(.horizontal, 20)
                    .padding(.bottom, 14)
            }
        }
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
        HStack(spacing: 10) {
            Button {
                HapticsManager.shared.buttonTap()
                dismiss()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .background(Color.white.opacity(0.10), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Back to Home")

            VStack(alignment: .leading, spacing: 2) {
                Text(section.title)
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)

                if viewModel.totalCount > 0 {
                    Text("\(viewModel.currentDisplayPosition.formatted()) / \(viewModel.totalCount.formatted())")
                        .font(.caption.monospacedDigit().weight(.medium))
                        .foregroundStyle(.white.opacity(0.58))
                } else {
                    Text("0 / 0")
                        .font(.caption.monospacedDigit().weight(.medium))
                        .foregroundStyle(.white.opacity(0.45))
                }
            }

            Spacer(minLength: 6)

            // One-tap sort order toggle
            Button {
                viewModel.toggleSortOrder()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.caption2.weight(.bold))
                    Text(viewModel.sortOrder.shortTitle)
                        .font(.caption.weight(.semibold))
                }
                .foregroundStyle(.white.opacity(0.92))
                .padding(.horizontal, 11)
                .padding(.vertical, 8)
                .background(Color.white.opacity(0.10), in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.75)
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Sort order: \(viewModel.sortOrder.title). Tap to toggle.")

            // Section options menu (Sort, Reset Progress, Limited Library Picker)
            Menu {
                Section("Sort Order") {
                    ForEach(SortOrder.allCases) { order in
                        Button {
                            viewModel.setSortOrder(order)
                        } label: {
                            if viewModel.sortOrder == order {
                                Label(order.title, systemImage: "checkmark")
                            } else {
                                Text(order.title)
                            }
                        }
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
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .background(Color.white.opacity(0.10), in: Circle())
            }
            .accessibilityLabel("Section Options")
        }
        .padding(.horizontal, 14)
        .padding(.top, 6)
        .padding(.bottom, 10)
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

    // MARK: - Main Card Deck / Empty States

    @ViewBuilder
    private var deckArea: some View {
        if viewModel.isLoadingDeck {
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
                isOverlayActive: showTrashSheet || showResetConfirmation || showLimitedPicker,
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
                "No \(section.title)",
                systemImage: section.systemImage,
                description: Text(section.emptyStateDescription)
            )
            .foregroundStyle(.white)

            if libraryStore.isLimitedAccess {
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

                Text("You reviewed all \(viewModel.totalCount.formatted()) items in \(section.title).")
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
                            "Review Trash (\(libraryStore.trashCount))",
                            systemImage: "trash.fill"
                        )
                        .font(.headline)
                        .foregroundStyle(.white)
                        .frame(maxWidth: 260)
                        .padding(.vertical, 14)
                        .background(
                            Color(red: 0.92, green: 0.22, blue: 0.28),
                            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                        )
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    showResetConfirmation = true
                } label: {
                    Label("Reset Section Progress", systemImage: "arrow.counterclockwise")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.88))
                        .frame(maxWidth: 260)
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

    // MARK: - Bottom Quick-Action Bar

    private var bottomActionBar: some View {
        HStack(spacing: 18) {
            // Undo
            actionCircleButton(
                systemImage: "arrow.uturn.backward",
                diameter: 52,
                iconSize: 19,
                foreground: viewModel.canUndo ? .white : .white.opacity(0.28),
                background: Color(red: 0.12, green: 0.12, blue: 0.14),
                borderColor: Color.white.opacity(viewModel.canUndo ? 0.14 : 0.05),
                accessibilityLabel: "Undo last swipe"
            ) {
                viewModel.undoLastSwipe()
            }
            .disabled(!viewModel.canUndo)

            // Trash (Swipe Left)
            actionCircleButton(
                systemImage: "trash.fill",
                diameter: 64,
                iconSize: 24,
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
                diameter: 64,
                iconSize: 25,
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

            // Review Trash Queue (with live count badge)
            Button {
                HapticsManager.shared.buttonTap()
                showTrashSheet = true
            } label: {
                ZStack(alignment: .topTrailing) {
                    Circle()
                        .fill(
                            libraryStore.trashCount > 0
                                ? Color(red: 0.18, green: 0.10, blue: 0.12)
                                : Color(red: 0.12, green: 0.12, blue: 0.14)
                        )
                        .frame(width: 52, height: 52)
                        .overlay(
                            Circle()
                                .strokeBorder(
                                    libraryStore.trashCount > 0
                                        ? Color(red: 1.0, green: 0.28, blue: 0.34).opacity(0.45)
                                        : Color.white.opacity(0.12),
                                    lineWidth: 1
                                )
                        )
                        .overlay {
                            Image(systemName: "tray.full.fill")
                                .font(.system(size: 19, weight: .semibold))
                                .foregroundStyle(
                                    libraryStore.trashCount > 0
                                        ? Color(red: 1.0, green: 0.38, blue: 0.42)
                                        : .white.opacity(0.72)
                                )
                        }

                    if libraryStore.trashCount > 0 {
                        Text(libraryStore.trashCount > 999 ? "999+" : "\(libraryStore.trashCount)")
                            .font(.system(size: 11, weight: .bold, design: .rounded).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color(red: 0.92, green: 0.22, blue: 0.28), in: Capsule())
                            .overlay(
                                Capsule()
                                    .strokeBorder(Color.black, lineWidth: 1.5)
                            )
                            .offset(x: 6, y: -5)
                    }
                }
            }
            .buttonStyle(ActionCircleButtonStyle())
            .accessibilityLabel("Review Trash, \(libraryStore.trashCount) items")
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
