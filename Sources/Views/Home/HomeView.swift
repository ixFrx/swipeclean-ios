import SwiftUI

/// Lazily loaded Smart Sniper hub destinations.
private enum SmartSniperRoute: String, Hashable, Identifiable {
    case appsAndAlbums
    case heavyDays
    case places
    case spaceHogs

    var id: String { rawValue }
}

/// Lazily loaded Power Tools destinations.
private enum PowerToolDestination: String, Hashable, Identifiable {
    case batchMediaShrink
    case nearDuplicates
    case filesCleaner

    var id: String { rawValue }
}

/// Clean, breathable OLED dark-mode Home dashboard organized into:
/// 1. Top Header (SwipeClean + compact Trash Queue pill + Settings gear)
/// 2. Compact Storage Freed Hero Card
/// 3. Core Decks (2×2 Grid: All Media, Videos, Photos, Screenshots)
/// 4. Smart Snipers (Clean Grouped Inset Card List — 5 rows)
/// 5. Power Tools (Clean Grouped Inset Card List — 3 rows)
struct HomeView: View {
    let libraryStore: PhotoLibraryStore

    @State private var showTrashSheet = false
    @State private var showSettingsSheet = false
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
                    VStack(alignment: .leading, spacing: 22) {
                        headerSection

                        storageFreedHeroCard

                        if libraryStore.isLimitedAccess {
                            LimitedAccessBanner {
                                showLimitedPicker = true
                            }
                        }

                        // 2×2 Core Decks Grid
                        LazyVGrid(columns: gridColumns, spacing: 14) {
                            ForEach(MediaSection.allCases) { section in
                                NavigationLink(value: SwipeDeckSource.section(section)) {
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

                        smartSnipersGroup

                        powerToolsGroup
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 10)
                    .padding(.bottom, 36)
                }
            }
            .navigationDestination(for: SwipeDeckSource.self) { source in
                SwipeSectionView(source: source, libraryStore: libraryStore)
            }
            .navigationDestination(for: SmartSniperRoute.self) { route in
                switch route {
                case .appsAndAlbums:
                    AppsAlbumsView(libraryStore: libraryStore)
                case .heavyDays:
                    HeavyDaysView(libraryStore: libraryStore)
                case .places:
                    PlacesSniperView(libraryStore: libraryStore)
                case .spaceHogs:
                    SpaceHogsHubView(libraryStore: libraryStore)
                }
            }
            .navigationDestination(for: PowerToolDestination.self) { tool in
                switch tool {
                case .batchMediaShrink:
                    BatchMediaShrinkHubView(libraryStore: libraryStore)
                case .nearDuplicates:
                    DuplicateFinderView(libraryStore: libraryStore)
                case .filesCleaner:
                    FilesCleanerView(libraryStore: libraryStore)
                }
            }
            .navigationDestination(for: BatchShrinkScope.self) { scope in
                BatchMediaShrinkView(scope: scope, libraryStore: libraryStore)
            }
            .toolbar(.hidden, for: .navigationBar)
            .sheet(isPresented: $showTrashSheet) {
                TrashReviewSheet(libraryStore: libraryStore)
            }
            .sheet(isPresented: $showSettingsSheet) {
                SettingsSheet(libraryStore: libraryStore)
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

    // MARK: - 1. Top Header (Title + Compact Trash Queue Pill + Settings Gear)

    private var headerSection: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("SwipeClean")
                    .font(.system(size: 32, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)

                let total = libraryStore.totalLibraryCount
                Text(total == 0 ? "Your library is ready" : "\(total.formatted()) items in library")
                    .font(.caption.weight(.medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.52))
            }

            Spacer(minLength: 8)

            // Compact Trash Queue Pill (count + GB)
            Button {
                HapticsManager.shared.buttonTap()
                showTrashSheet = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "trash.fill")
                        .font(.caption.weight(.bold))
                    Text(headerTrashLabel)
                        .font(.caption.weight(.bold).monospacedDigit())
                        .lineLimit(1)
                }
                .foregroundStyle(libraryStore.trashCount > 0 ? .white : .white.opacity(0.58))
                .padding(.horizontal, 12)
                .frame(height: 36)
                .background(
                    Capsule()
                        .fill(
                            libraryStore.trashCount > 0
                                ? Color(red: 0.90, green: 0.22, blue: 0.28)
                                : Color(red: 0.11, green: 0.11, blue: 0.13)
                        )
                )
                .overlay(
                    Capsule()
                        .strokeBorder(Color.white.opacity(libraryStore.trashCount > 0 ? 0.18 : 0.08), lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Review Trash Queue, \(headerTrashLabel)")

            // Settings Gear Icon
            Button {
                HapticsManager.shared.buttonTap()
                showSettingsSheet = true
            } label: {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.86))
                    .frame(width: 36, height: 36)
                    .background(Color(red: 0.11, green: 0.11, blue: 0.13), in: Circle())
                    .overlay(
                        Circle()
                            .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Settings")
        }
        .padding(.top, 6)
    }

    private var headerTrashLabel: String {
        if libraryStore.trashCount > 0 && libraryStore.trashQueueTotalBytes > 0 {
            return "\(libraryStore.trashCount) • \(ByteSizeFormatter.format(libraryStore.trashQueueTotalBytes))"
        }
        return "\(libraryStore.trashCount)"
    }

    // MARK: - 2. Compact Storage Freed Hero Card

    private var storageFreedHeroCard: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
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
                    .frame(width: 48, height: 48)

                Image(systemName: "internaldrive.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(Color(red: 0.24, green: 0.88, blue: 0.58))
            }

            VStack(alignment: .leading, spacing: 3) {
                Text("STORAGE FREED")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(0.8)
                    .foregroundStyle(.white.opacity(0.48))

                Text("\(ByteSizeFormatter.formatHero(libraryStore.totalBytesFreed)) Freed")
                    .font(.system(.title3, design: .rounded).weight(.bold).monospacedDigit())
                    .foregroundStyle(.white)
                    .contentTransition(.numericText())
                    .animation(.easeOut(duration: 0.25), value: libraryStore.totalBytesFreed)

                Text(heroBreakdownLine)
                    .font(.caption.monospacedDigit().weight(.medium))
                    .foregroundStyle(.white.opacity(0.62))
                    .lineLimit(2)
            }

            Spacer(minLength: 0)
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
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
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            Color(red: 0.20, green: 0.86, blue: 0.55).opacity(0.34),
                            Color.white.opacity(0.08)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )
        )
    }

    // MARK: - 4. Smart Snipers (Clean Grouped Inset Card List — 5 Rows)

    private var smartSnipersGroup: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Smart Snipers")
                .font(.caption.weight(.bold))
                .tracking(0.7)
                .textCase(.uppercase)
                .foregroundStyle(.white.opacity(0.46))
                .padding(.horizontal, 4)

            VStack(spacing: 0) {
                NavigationLink(value: SmartSniperRoute.appsAndAlbums) {
                    groupedListRow(
                        title: "Apps & Albums",
                        subtitle: "WhatsApp, Snapchat, Instagram & custom albums",
                        systemImage: "square.grid.2x2.fill",
                        accent: Color(red: 0.32, green: 0.72, blue: 1.0)
                    )
                }
                .buttonStyle(.plain)

                rowDivider

                NavigationLink(value: SwipeDeckSource.noGPSJunk) {
                    groupedListRow(
                        title: "Saved / No-GPS Junk",
                        subtitle: "Downloads, memes & saves without camera GPS",
                        systemImage: "arrow.down.circle.fill",
                        accent: Color(red: 1.0, green: 0.56, blue: 0.24)
                    )
                }
                .buttonStyle(.plain)

                rowDivider

                NavigationLink(value: SmartSniperRoute.heavyDays) {
                    groupedListRow(
                        title: "Heavy Days",
                        subtitle: "Biggest camera-spam days ranked top to bottom",
                        systemImage: "flame.fill",
                        accent: Color(red: 1.0, green: 0.36, blue: 0.34)
                    )
                }
                .buttonStyle(.plain)

                rowDivider

                NavigationLink(value: SmartSniperRoute.places) {
                    groupedListRow(
                        title: "Places",
                        subtitle: "Geotagged library grouped cleanly by city",
                        systemImage: "mappin.and.ellipse",
                        accent: Color(red: 0.22, green: 0.84, blue: 0.68)
                    )
                }
                .buttonStyle(.plain)

                rowDivider

                NavigationLink(value: SmartSniperRoute.spaceHogs) {
                    groupedListRow(
                        title: "Space Hogs",
                        subtitle: "Screen Recordings, RAW / ProRAW & Slo-Mo",
                        systemImage: "externaldrive.fill",
                        accent: Color(red: 0.74, green: 0.46, blue: 1.0)
                    )
                }
                .buttonStyle(.plain)
            }
            .background(Color(red: 0.085, green: 0.085, blue: 0.098), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.085), lineWidth: 1)
            )
        }
    }

    // MARK: - 5. Power Tools (Clean Grouped Inset Card List — 3 Rows)

    private var heroBreakdownLine: String {
        let deleted = ByteSizeFormatter.format(libraryStore.deletedBytes)
        let shrunk = ByteSizeFormatter.format(libraryStore.totalCompressionBytesSaved)
        let items = libraryStore.totalItemsCleaned.formatted()
        let noun = libraryStore.totalItemsCleaned == 1 ? "item" : "items"
        return "\(deleted) deleted • \(shrunk) shrunk • \(items) \(noun) cleaned"
    }

    private var powerToolsGroup: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Power Tools")
                .font(.caption.weight(.bold))
                .tracking(0.7)
                .textCase(.uppercase)
                .foregroundStyle(.white.opacity(0.46))
                .padding(.horizontal, 4)

            VStack(spacing: 0) {
                NavigationLink(value: PowerToolDestination.batchMediaShrink) {
                    groupedListRow(
                        title: "Batch Media Shrink",
                        subtitle: "Mass shrink Videos (60fps), ProRAW & Photos",
                        systemImage: "square.stack.3d.down.right.fill",
                        accent: Color(red: 0.34, green: 0.86, blue: 1.0)
                    )
                }
                .buttonStyle(.plain)

                rowDivider

                NavigationLink(value: PowerToolDestination.nearDuplicates) {
                    groupedListRow(
                        title: "Vision Near-Duplicate Finder",
                        subtitle: "On-device similarity clustering & Best Shot ranking",
                        systemImage: "sparkles.rectangle.stack.fill",
                        accent: Color(red: 0.22, green: 0.82, blue: 0.76)
                    )
                }
                .buttonStyle(.plain)

                rowDivider

                NavigationLink(value: PowerToolDestination.filesCleaner) {
                    groupedListRow(
                        title: "Files Cleaner",
                        subtitle: "Clean Downloads, PDFs, ZIPs & iCloud Drive",
                        systemImage: "folder.fill.badge.gearshape",
                        accent: Color(red: 1.0, green: 0.64, blue: 0.24)
                    )
                }
                .buttonStyle(.plain)
            }
            .background(Color(red: 0.085, green: 0.085, blue: 0.098), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.085), lineWidth: 1)
            )
        }
    }

    private var rowDivider: some View {
        Divider()
            .background(Color.white.opacity(0.08))
            .padding(.leading, 64)
    }

    private func groupedListRow(
        title: String,
        subtitle: String,
        systemImage: String,
        accent: Color
    ) -> some View {
        HStack(spacing: 13) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(accent.opacity(0.16))
                    .frame(width: 38, height: 38)
                Image(systemName: systemImage)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(accent)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.54))
                    .lineLimit(1)
            }

            Spacer(minLength: 6)

            Image(systemName: "chevron.right")
                .font(.caption.weight(.bold))
                .foregroundStyle(.white.opacity(0.30))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
    }

    private var resetDialogTitle: String {
        if let section = sectionPendingReset {
            return "Reset \(section.title) Progress?"
        }
        return "Reset Progress?"
    }
}

/// Subtle tactile scale animation for dashboard grid cards.
private struct CardPressButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .animation(.spring(response: 0.24, dampingFraction: 0.8), value: configuration.isPressed)
    }
}
