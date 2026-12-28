import SwiftUI

/// Minimal dark-mode-first Home dashboard presenting the 4 core swipe sections and Trash Queue summary.
struct HomeView: View {
    let libraryStore: PhotoLibraryStore

    @State private var showTrashSheet = false
    @State private var showLimitedPicker = false
    @State private var sectionPendingReset: MediaSection?

    private let gridColumns = [
        GridItem(.flexible(), spacing: 14),
        GridItem(.flexible(), spacing: 14)
    ]

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 20) {
                        headerSection

                        if libraryStore.isLimitedAccess {
                            LimitedAccessBanner {
                                showLimitedPicker = true
                            }
                        }

                        LazyVGrid(columns: gridColumns, spacing: 14) {
                            ForEach(MediaSection.allCases) { section in
                                NavigationLink(value: section) {
                                    SectionCardView(
                                        section: section,
                                        totalCount: libraryStore.totalCount(for: section),
                                        reviewedCount: libraryStore.reviewedCount(for: section)
                                    )
                                }
                                .buttonStyle(CardPressButtonStyle())
                                .contextMenu {
                                    if libraryStore.reviewedCount(for: section) > 0 {
                                        Button(role: .destructive) {
                                            sectionPendingReset = section
                                        } label: {
                                            Label("Reset \(section.title) Progress", systemImage: "arrow.counterclockwise")
                                        }
                                    }
                                }
                            }
                        }

                        trashQueuePanel
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 12)
                    .padding(.bottom, 32)
                }
            }
            .navigationDestination(for: MediaSection.self) { section in
                SwipeSectionView(section: section, libraryStore: libraryStore)
            }
            .toolbar(.hidden, for: .navigationBar)
            .sheet(isPresented: $showTrashSheet) {
                TrashReviewSheet(libraryStore: libraryStore)
            }
            .limitedLibraryPicker(isPresented: $showLimitedPicker)
            .confirmationDialog(
                resetDialogTitle,
                isPresented: Binding(
                    get: { sectionPendingReset != nil },
                    set: { if !$0 { sectionPendingReset = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let section = sectionPendingReset {
                    Button("Reset Progress", role: .destructive) {
                        libraryStore.resetProgress(for: section)
                        sectionPendingReset = nil
                    }
                }
                Button("Cancel", role: .cancel) {
                    sectionPendingReset = nil
                }
            } message: {
                Text("Reviewed items in this section will reappear for swiping. Items already in your Trash Queue remain safely queued.")
            }
        }
    }

    // MARK: - Subviews

    private var headerSection: some View {
        HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 4) {
                Text("SwipeClean")
                    .font(.system(size: 34, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)

                let total = libraryStore.totalLibraryCount
                Text(total == 0 ? "Your library is ready" : "\(total.formatted()) items in library")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.56))
                    .monospacedDigit()
            }

            Spacer()

            Button {
                HapticsManager.shared.buttonTap()
                showTrashSheet = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "trash.fill")
                        .font(.caption.weight(.bold))
                    Text("\(libraryStore.trashCount)")
                        .font(.subheadline.weight(.bold).monospacedDigit())
                }
                .foregroundStyle(libraryStore.trashCount > 0 ? .white : .white.opacity(0.55))
                .padding(.horizontal, 13)
                .padding(.vertical, 8)
                .background(
                    Capsule()
                        .fill(
                            libraryStore.trashCount > 0
                                ? Color(red: 0.92, green: 0.22, blue: 0.28)
                                : Color(red: 0.12, green: 0.12, blue: 0.14)
                        )
                )
                .overlay(
                    Capsule()
                        .strokeBorder(Color.white.opacity(libraryStore.trashCount > 0 ? 0.18 : 0.08), lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Review Trash Queue, \(libraryStore.trashCount) items")
        }
        .padding(.top, 8)
    }

    private var trashQueuePanel: some View {
        Button {
            HapticsManager.shared.buttonTap()
            showTrashSheet = true
        } label: {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill(
                            libraryStore.trashCount > 0
                                ? Color(red: 1.0, green: 0.25, blue: 0.31).opacity(0.18)
                                : Color.white.opacity(0.06)
                        )
                        .frame(width: 46, height: 46)

                    Image(systemName: libraryStore.trashCount > 0 ? "trash.fill" : "trash")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(
                            libraryStore.trashCount > 0
                                ? Color(red: 1.0, green: 0.30, blue: 0.36)
                                : .white.opacity(0.45)
                        )
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(libraryStore.trashCount > 0 ? "Trash Queue (\(libraryStore.trashCount))" : "Trash Queue")
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(.white)
                        .monospacedDigit()

                    Text(
                        libraryStore.trashCount > 0
                            ? "Review queued items & batch delete in one tap"
                            : "Swipe left on media to queue items without popups"
                    )
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.56))
                    .lineLimit(2)
                }

                Spacer(minLength: 8)

                if libraryStore.trashCount > 0 {
                    Text("Review")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Color(red: 0.92, green: 0.22, blue: 0.28), in: Capsule())
                } else {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white.opacity(0.3))
                }
            }
            .padding(16)
            .background(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(Color(red: 0.085, green: 0.085, blue: 0.098))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(
                        libraryStore.trashCount > 0
                            ? Color(red: 1.0, green: 0.27, blue: 0.33).opacity(0.34)
                            : Color.white.opacity(0.085),
                        lineWidth: 1
                    )
            )
        }
        .buttonStyle(CardPressButtonStyle())
    }

    private var resetDialogTitle: String {
        if let section = sectionPendingReset {
            return "Reset \(section.title) Progress?"
        }
        return "Reset Progress?"
    }
}

/// Subtle tactile scale animation for dashboard cards.
private struct CardPressButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .animation(.spring(response: 0.24, dampingFraction: 0.8), value: configuration.isPressed)
    }
}
