import SwiftUI

/// Lazily navigated Power Tools destinations below the 4 core SwipeClean sections.
private enum PowerToolDestination: String, Hashable, Identifiable {
    case nearDuplicates
    case filesCleaner

    var id: String { rawValue }
}

/// Minimal dark-mode-first Home dashboard presenting the Lifetime Storage Freed hero card,
/// the 4 core swipe sections, live Trash Queue summary, and modular Power Tools.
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
                    VStack(alignment: .leading, spacing: 18) {
                        headerSection

                        storageFreedHeroCard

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

                        powerToolsSection
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 12)
                    .padding(.bottom, 34)
                }
            }
            .navigationDestination(for: MediaSection.self) { section in
                SwipeSectionView(section: section, libraryStore: libraryStore)
            }
            .navigationDestination(for: PowerToolDestination.self) { tool in
                switch tool {
                case .nearDuplicates:
                    DuplicateFinderView(libraryStore: libraryStore)
                case .filesCleaner:
                    FilesCleanerView(libraryStore: libraryStore)
                }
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

    // MARK: - Header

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
                    Text(headerTrashLabel)
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .lineLimit(1)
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
            .accessibilityLabel("Review Trash Queue, \(headerTrashLabel)")
        }
        .padding(.top, 8)
    }

    private var headerTrashLabel: String {
        if libraryStore.trashCount > 0 && libraryStore.trashQueueTotalBytes > 0 {
            return "\(libraryStore.trashCount) • \(ByteSizeFormatter.format(libraryStore.trashQueueTotalBytes))"
        }
        return "\(libraryStore.trashCount)"
    }

    // MARK: - Top Hero Card: Lifetime Storage Freed

    private var storageFreedHeroCard: some View {
        HStack(spacing: 16) {
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(red: 0.18, green: 0.84, blue: 0.56).opacity(0.24),
                                Color(red: 0.24, green: 0.54, blue: 1.0).opacity(0.20)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 52, height: 52)

                Image(systemName: "internaldrive.fill")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(Color(red: 0.24, green: 0.88, blue: 0.58))
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("TOTAL STORAGE FREED")
                    .font(.system(size: 10.5, weight: .bold))
                    .tracking(0.8)
                    .foregroundStyle(.white.opacity(0.5))

                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("\(ByteSizeFormatter.formatHero(libraryStore.totalBytesFreed)) Freed")
                        .font(.system(.title2, design: .rounded).weight(.bold).monospacedDigit())
                        .foregroundStyle(.white)
                }

                HStack(spacing: 8) {
                    Text("\(libraryStore.totalItemsCleaned.formatted()) cleaned")
                        .font(.caption.monospacedDigit().weight(.medium))
                        .foregroundStyle(.white.opacity(0.62))

                    if libraryStore.totalCompressionBytesSaved > 0 {
                        Text("•")
                            .foregroundStyle(.white.opacity(0.32))
                        Text("\(ByteSizeFormatter.format(libraryStore.totalCompressionBytesSaved)) shrunk")
                            .font(.caption.monospacedDigit().weight(.medium))
                            .foregroundStyle(Color(red: 0.72, green: 0.50, blue: 1.0))
                    }
                }
            }

            Spacer(minLength: 0)
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.08, green: 0.105, blue: 0.105),
                            Color(red: 0.075, green: 0.078, blue: 0.095)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            Color(red: 0.20, green: 0.86, blue: 0.55).opacity(0.35),
                            Color.white.opacity(0.08)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )
        )
    }

    // MARK: - Trash Queue Summary Panel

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
                    Text(trashPanelTitle)
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(.white)
                        .monospacedDigit()

                    Text(
                        libraryStore.trashCount > 0
                            ? "Review queued items, shrink videos, or delete in one tap"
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

    private var trashPanelTitle: String {
        guard libraryStore.trashCount > 0 else { return "Trash Queue" }
        if libraryStore.trashQueueTotalBytes > 0 {
            return "Trash Queue (\(libraryStore.trashCount) • \(ByteSizeFormatter.format(libraryStore.trashQueueTotalBytes)))"
        }
        return "Trash Queue (\(libraryStore.trashCount))"
    }

    // MARK: - Power Tools Section (Loaded Lazily on Tap)

    private var powerToolsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Power Tools")
                .font(.footnote.weight(.bold))
                .tracking(0.6)
                .textCase(.uppercase)
                .foregroundStyle(.white.opacity(0.48))
                .padding(.horizontal, 2)
                .padding(.top, 4)

            VStack(spacing: 12) {
                NavigationLink(value: PowerToolDestination.nearDuplicates) {
                    powerToolRow(
                        title: "Near-Duplicate Finder",
                        subtitle: "On-device Apple Vision clustering with Best Shot ranking",
                        systemImage: "sparkles.rectangle.stack.fill",
                        accent: Color(red: 0.22, green: 0.82, blue: 0.76)
                    )
                }
                .buttonStyle(CardPressButtonStyle())

                NavigationLink(value: PowerToolDestination.filesCleaner) {
                    powerToolRow(
                        title: "Files Cleaner",
                        subtitle: "Clean Downloads, PDFs, ZIPs & iCloud Drive with QuickLook",
                        systemImage: "folder.fill.badge.gearshape",
                        accent: Color(red: 1.0, green: 0.64, blue: 0.24)
                    )
                }
                .buttonStyle(CardPressButtonStyle())
            }
        }
    }

    private func powerToolRow(
        title: String,
        subtitle: String,
        systemImage: String,
        accent: Color
    ) -> some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(accent.opacity(0.16))
                    .frame(width: 44, height: 44)
                Image(systemName: systemImage)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(accent)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.56))
                    .lineLimit(2)
            }

            Spacer(minLength: 6)

            Image(systemName: "chevron.right")
                .font(.caption.weight(.bold))
                .foregroundStyle(.white.opacity(0.32))
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color(red: 0.085, green: 0.085, blue: 0.098))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color.white.opacity(0.085), lineWidth: 1)
        )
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
