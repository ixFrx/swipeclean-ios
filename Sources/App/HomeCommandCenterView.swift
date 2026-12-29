import SwiftUI

/// SwipeClean v5 **Home Command Center**:
/// 1. Top Header (`SwipeClean` + compact Trash Queue pill + Settings gear)
/// 2. Tappable **Verified Exact Storage Freed Hero Card** (with Legacy Estimate pill → Storage Command Center)
/// 3. **Core Media Buckets** (Clean 2-column Bento Grid: All Media, Videos, Photos, Screenshots, Screen Recordings, RAW / ProRAW)
/// 4. **More Media Types** (Compact horizontal chips: Live Photos, Slo-Mo, Time-Lapse, Cinematic, Portraits, Panoramas, Bursts, Favorites)
/// 5. **Time Machine (By Year)** (Horizontal year cards drilling straight into Months & Waves)
/// 6. **Smart Snipers & Albums** (Apps & Albums, Saved / No-GPS Junk, Heavy Days, Places — all opening UniversalBucketHubView)
/// 7. **Power Tools** (Storage Command Center, Vision Near-Duplicate Finder, Files Cleaner)
struct HomeCommandCenterView: View {
    let libraryStore: PhotoLibraryStore

    @State private var showTrashSheet = false
    @State private var showSettingsSheet = false
    @State private var showLimitedPicker = false
    @State private var showMoreMediaTypes = true

    private let bentoColumns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12)
    ]

    var body: some View {
        NavigationStack {
            ZStack {
                OLEDTheme.canvas.ignoresSafeArea()

                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 20) {
                        headerSection
                        storageHeroCard

                        if libraryStore.isIndexingLibrary {
                            indexingStatusStrip
                        }

                        if libraryStore.isLimitedAccess {
                            LimitedAccessBanner { showLimitedPicker = true }
                        }

                        coreBentoSection
                        moreMediaTypesSection

                        if !libraryStore.yearSummaries.isEmpty {
                            timeMachineYearsSection
                        }

                        smartSnipersSection
                        powerToolsSection
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 36)
                }
            }
            .navigationDestination(for: AppRoute.self) { route in
                switch route {
                case .bucket(let bucket):
                    UniversalBucketHubView(bucket: bucket, libraryStore: libraryStore)
                case .wavePlanner(let bucket):
                    WavePlannerView(bucket: bucket, libraryStore: libraryStore)
                case .swipeDeck(let bucket):
                    SwipeDeckView(bucket: bucket, libraryStore: libraryStore)
                case .gridBrowser(let bucket):
                    GridBrowserView(bucket: bucket, libraryStore: libraryStore)
                case .storageCommandCenter:
                    StorageCommandCenterView(libraryStore: libraryStore)
                case .appsAlbums:
                    AppsAlbumsView(libraryStore: libraryStore)
                case .heavyDays:
                    HeavyDaysView(libraryStore: libraryStore)
                case .places:
                    PlacesSniperView(libraryStore: libraryStore)
                case .savedJunk:
                    SavedJunkView(libraryStore: libraryStore)
                case .duplicates:
                    DuplicateFinderView(libraryStore: libraryStore)
                case .filesCleaner:
                    FilesCleanerView(libraryStore: libraryStore)
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .sheet(isPresented: $showTrashSheet) {
                TrashReviewSheet(libraryStore: libraryStore)
            }
            .sheet(isPresented: $showSettingsSheet) {
                SettingsView(libraryStore: libraryStore)
            }
            .limitedLibraryPicker(isPresented: $showLimitedPicker)
        }
    }

    // MARK: - 1. Top Header

    private var headerSection: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("SwipeClean")
                    .font(.system(size: 32, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)

                let total = libraryStore.totalLibraryCount
                let indexedGB = libraryStore.totalIndexedLibraryBytes
                let subtitle: String = {
                    if total == 0 { return "Command Center Ready" }
                    if indexedGB > 0 {
                        return "\(total.formatted()) items • \(ByteSizeFormatter.formatGigabytes(indexedGB))"
                    }
                    return "\(total.formatted()) items in library"
                }()
                Text(subtitle)
                    .font(.caption.weight(.medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.52))
            }

            Spacer(minLength: 6)

            Button {
                HapticsManager.shared.buttonTap()
                showTrashSheet = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "trash.fill").font(.caption.weight(.bold))
                    Text(headerTrashLabel)
                        .font(.caption.weight(.bold).monospacedDigit())
                        .lineLimit(1)
                }
                .foregroundStyle(libraryStore.trashCount > 0 ? .white : .white.opacity(0.6))
                .padding(.horizontal, 12).frame(height: 36)
                .background(Capsule().fill(libraryStore.trashCount > 0 ? OLEDTheme.coralAccent : OLEDTheme.elevatedSurface))
                .overlay(Capsule().strokeBorder(Color.white.opacity(libraryStore.trashCount > 0 ? 0.18 : 0.08), lineWidth: 1))
            }
            .buttonStyle(.plain)

            Button {
                HapticsManager.shared.buttonTap()
                showSettingsSheet = true
            } label: {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.86))
                    .frame(width: 36, height: 36)
                    .background(OLEDTheme.elevatedSurface, in: Circle())
                    .overlay(Circle().strokeBorder(OLEDTheme.hairline, lineWidth: 1))
            }
            .buttonStyle(.plain)
        }
        .padding(.top, 6)
    }

    private var headerTrashLabel: String {
        if libraryStore.trashCount > 0 && libraryStore.trashQueueTotalBytes > 0 {
            return "\(libraryStore.trashCount) • \(ByteSizeFormatter.format(libraryStore.trashQueueTotalBytes))"
        }
        return "\(libraryStore.trashCount)"
    }

    // MARK: - 2. Tappable Storage Freed Hero Card (Verified v5+ vs Legacy Estimate)

    private var storageHeroCard: some View {
        let isCombined = libraryStore.compressionSettings.homeHeroDisplayMode == .combinedWithLegacyEstimate
        let headlineBytes = libraryStore.heroDisplayedBytesFreed
        let badgeTitle = isCombined ? "COMBINED EST. FREED" : "VERIFIED EXACT FREED (v5+)"

        return NavigationLink(value: AppRoute.storageCommandCenter) {
            VStack(alignment: .leading, spacing: 11) {
                HStack(spacing: 13) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [OLEDTheme.emeraldAccent.opacity(0.26), OLEDTheme.cyanAccent.opacity(0.20)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            .frame(width: 48, height: 48)
                        Image(systemName: "checkmark.seal.fill")
                            .font(.system(size: 21, weight: .semibold))
                            .foregroundStyle(OLEDTheme.emeraldAccent)
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        Text(badgeTitle)
                            .font(.system(size: 9.5, weight: .bold))
                            .tracking(0.8)
                            .foregroundStyle(OLEDTheme.emeraldAccent.opacity(0.92))

                        Text("\(ByteSizeFormatter.formatHero(headlineBytes)) Freed")
                            .font(.system(.title3, design: .rounded).weight(.heavy).monospacedDigit())
                            .foregroundStyle(.white)
                            .contentTransition(.numericText())
                            .animation(.easeOut(duration: 0.25), value: headlineBytes)

                        Text("\(ByteSizeFormatter.format(libraryStore.verifiedDeletedBytes)) deleted • \(ByteSizeFormatter.format(libraryStore.verifiedShrunkNetBytes)) shrunk • \(libraryStore.verifiedItemsCleaned.formatted()) cleaned")
                            .font(.caption2.monospacedDigit().weight(.medium))
                            .foregroundStyle(.white.opacity(0.62))
                            .lineLimit(2)
                    }

                    Spacer(minLength: 0)

                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white.opacity(0.35))
                }

                // Subtle bottom pill linking Legacy Estimate & Full Storage Command Center
                HStack(spacing: 6) {
                    if let legacy = libraryStore.legacyArchive {
                        Image(systemName: "clock.arrow.2.circlepath")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(OLEDTheme.amberAccent)
                        Text("Before v5 Update: ~\(ByteSizeFormatter.formatHero(legacy.estimatedLegacyNetFreedBytes)) est. • Tap for Full Storage Breakdown")
                            .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.72))
                            .lineLimit(1)
                    } else {
                        Image(systemName: "waveform.path.ecg")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(OLEDTheme.cyanAccent)
                        Text("Tap for Storage Command Center, Footprint & Bloat Radar")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.72))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white.opacity(0.45))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color(red: 0.075, green: 0.105, blue: 0.105), Color(red: 0.075, green: 0.078, blue: 0.098)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [OLEDTheme.emeraldAccent.opacity(0.38), Color.white.opacity(0.09)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1
                    )
            )
        }
        .buttonStyle(BentoPressStyle())
    }

    private var indexingStatusStrip: some View {
        HStack(spacing: 9) {
            ProgressView().controlSize(.mini).tint(OLEDTheme.cyanAccent)
            Text("Indexing library sizes off-main (\(libraryStore.indexCompleted.formatted()) / \(libraryStore.indexTotal.formatted()))…")
                .font(.caption2.monospacedDigit().weight(.medium))
                .foregroundStyle(.white.opacity(0.66))
            Spacer()
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(OLEDTheme.cardSurface, in: Capsule())
        .overlay(Capsule().strokeBorder(OLEDTheme.hairline, lineWidth: 0.8))
    }

    // MARK: - 3. Core 2-Column Bento Grid (6 First-Class Buckets)

    private var coreBentoSection: some View {
        LazyVGrid(columns: bentoColumns, spacing: 12) {
            ForEach(MediaBucket.coreBentoBuckets) { bucket in
                let count = libraryStore.count(for: bucket.bucketKind)
                let bytes = libraryStore.indexedBytes(for: bucket.bucketKind)
                let reviewed = libraryStore.reviewedCount(for: bucket, total: count)
                let fraction = count > 0 ? min(1.0, Double(reviewed) / Double(count)) : 0

                NavigationLink(value: AppRoute.bucket(bucket)) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            ZStack {
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(bucket.accentColor.opacity(0.18))
                                    .frame(width: 40, height: 40)
                                Image(systemName: bucket.icon)
                                    .font(.system(size: 17, weight: .semibold))
                                    .foregroundStyle(bucket.accentColor)
                            }
                            Spacer()
                            if bytes > 0 {
                                Text(ByteSizeFormatter.formatGigabytes(bytes))
                                    .font(.caption2.weight(.bold).monospacedDigit())
                                    .foregroundStyle(.white.opacity(0.75))
                                    .padding(.horizontal, 7).padding(.vertical, 3)
                                    .background(Color.white.opacity(0.08), in: Capsule())
                            }
                        }

                        VStack(alignment: .leading, spacing: 2) {
                            Text(bucket.title)
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            Text("\(count.formatted()) items")
                                .font(.caption.monospacedDigit().weight(.medium))
                                .foregroundStyle(.white.opacity(0.58))
                        }

                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.08))
                                Capsule()
                                    .fill(bucket.accentColor)
                                    .frame(width: max(fraction > 0 ? 4 : 0, geo.size.width * fraction))
                            }
                        }
                        .frame(height: 3.5)
                    }
                    .padding(14)
                    .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))
                }
                .buttonStyle(BentoPressStyle())
            }
        }
    }

    // MARK: - 4. Expandable "More Media Types" Strip

    private var moreMediaTypesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                HapticsManager.shared.buttonTap()
                withAnimation(.easeInOut(duration: 0.2)) { showMoreMediaTypes.toggle() }
            } label: {
                HStack {
                    Text("MORE MEDIA TYPES")
                        .font(.caption2.weight(.bold)).tracking(0.8).foregroundStyle(.white.opacity(0.48))
                    Spacer()
                    Image(systemName: showMoreMediaTypes ? "chevron.up" : "chevron.down")
                        .font(.caption2.weight(.bold)).foregroundStyle(.white.opacity(0.42))
                }
                .padding(.horizontal, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if showMoreMediaTypes {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(MediaBucket.moreMediaTypeBuckets) { bucket in
                            let count = libraryStore.count(for: bucket.bucketKind)
                            NavigationLink(value: AppRoute.bucket(bucket)) {
                                HStack(spacing: 7) {
                                    Image(systemName: bucket.icon)
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(bucket.accentColor)
                                    Text(bucket.title)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.white)
                                    Text(count.formatted())
                                        .font(.caption2.monospacedDigit().weight(.bold))
                                        .foregroundStyle(.white.opacity(0.55))
                                }
                                .padding(.horizontal, 12).padding(.vertical, 9)
                                .background(OLEDTheme.cardSurface, in: Capsule())
                                .overlay(Capsule().strokeBorder(OLEDTheme.hairline, lineWidth: 0.9))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    // MARK: - 5. Time Machine (By Year → Drills into Months & Waves)

    private var timeMachineYearsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("TIME MACHINE BY YEAR")
                .font(.caption2.weight(.bold)).tracking(0.8)
                .foregroundStyle(.white.opacity(0.48))
                .padding(.horizontal, 4)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(libraryStore.yearSummaries) { summary in
                        let bucket = MediaBucket.yearBucket(summary.year, count: summary.itemCount, bytes: summary.totalBytes)
                        NavigationLink(value: AppRoute.bucket(bucket)) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("\(summary.year)")
                                    .font(.headline.weight(.heavy).monospacedDigit())
                                    .foregroundStyle(.white)
                                Text("\(summary.itemCount.formatted()) items")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.white.opacity(0.58))
                                if summary.totalBytes > 0 {
                                    Text(ByteSizeFormatter.formatGigabytes(summary.totalBytes))
                                        .font(.caption2.weight(.bold).monospacedDigit())
                                        .foregroundStyle(OLEDTheme.cyanAccent)
                                }
                            }
                            .frame(minWidth: 96, alignment: .leading)
                            .padding(.horizontal, 13).padding(.vertical, 11)
                            .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))
                        }
                        .buttonStyle(BentoPressStyle())
                    }
                }
            }
        }
    }

    // MARK: - 6. Smart Snipers & Albums

    private var smartSnipersSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("SMART SNIPERS & ALBUMS")
                .font(.caption2.weight(.bold)).tracking(0.8)
                .foregroundStyle(.white.opacity(0.48))
                .padding(.horizontal, 4)

            VStack(spacing: 0) {
                NavigationLink(value: AppRoute.appsAlbums) {
                    groupedRow(title: "Apps & Custom Albums", subtitle: "WhatsApp, Snapchat, Instagram, Pinterest & albums", icon: "square.grid.2x2.fill", accent: OLEDTheme.cyanAccent)
                }.buttonStyle(.plain)

                rowDivider

                NavigationLink(value: AppRoute.savedJunk) {
                    groupedRow(title: "Saved / No-GPS Junk", subtitle: "Downloads, memes & saves without camera GPS", icon: "arrow.down.circle.fill", accent: OLEDTheme.amberAccent)
                }.buttonStyle(.plain)

                rowDivider

                NavigationLink(value: AppRoute.heavyDays) {
                    groupedRow(title: "Heavy Days", subtitle: "Biggest camera-spam days ranked top to bottom", icon: "flame.fill", accent: OLEDTheme.coralAccent)
                }.buttonStyle(.plain)

                rowDivider

                NavigationLink(value: AppRoute.places) {
                    groupedRow(title: "Places", subtitle: "Geotagged library grouped cleanly by city", icon: "mappin.and.ellipse", accent: OLEDTheme.emeraldAccent)
                }.buttonStyle(.plain)
            }
            .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))
        }
    }

    // MARK: - 7. Power Tools

    private var powerToolsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("POWER TOOLS")
                .font(.caption2.weight(.bold)).tracking(0.8)
                .foregroundStyle(.white.opacity(0.48))
                .padding(.horizontal, 4)

            VStack(spacing: 0) {
                NavigationLink(value: AppRoute.storageCommandCenter) {
                    groupedRow(title: "Storage Command Center", subtitle: "Verified ledger, footprint sparkline & Bloat Radar", icon: "chart.xyaxis.line", accent: OLEDTheme.emeraldAccent)
                }.buttonStyle(.plain)

                rowDivider

                NavigationLink(value: AppRoute.duplicates) {
                    groupedRow(title: "Vision Near-Duplicate Finder", subtitle: "On-device similarity clustering & Best Shot ranking", icon: "sparkles.rectangle.stack.fill", accent: OLEDTheme.cyanAccent)
                }.buttonStyle(.plain)

                rowDivider

                NavigationLink(value: AppRoute.filesCleaner) {
                    groupedRow(title: "Files Cleaner", subtitle: "Clean Downloads, PDFs, ZIPs & iCloud Drive", icon: "folder.fill.badge.gearshape", accent: OLEDTheme.amberAccent)
                }.buttonStyle(.plain)
            }
            .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))
        }
    }

    private var rowDivider: some View {
        Divider().background(Color.white.opacity(0.08)).padding(.leading, 64)
    }

    private func groupedRow(title: String, subtitle: String, icon: String, accent: Color) -> some View {
        HStack(spacing: 13) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous).fill(accent.opacity(0.16)).frame(width: 38, height: 38)
                Image(systemName: icon).font(.system(size: 16, weight: .semibold)).foregroundStyle(accent)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                Text(subtitle).font(.caption).foregroundStyle(.white.opacity(0.54)).lineLimit(1)
            }
            Spacer(minLength: 6)
            Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(.white.opacity(0.30))
        }
        .padding(.horizontal, 14).padding(.vertical, 12).contentShape(Rectangle())
    }
}

private struct BentoPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .animation(.spring(response: 0.24, dampingFraction: 0.8), value: configuration.isPressed)
    }
}
