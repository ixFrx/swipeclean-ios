import SwiftUI

/// Tab 1 (**Clean**): Calm, spacious, Apple-grade Home screen.
/// 1. Native large title `SwipeClean` + compact `Trash (N)` pill + `Settings` gear icon
/// 2. **Storage Hero Card** with 100% exact verified math (`deleted + shrunk = headline`),
///    plus a clean non-truncating footer pill for Earlier (v1–v4) estimate & Full Report
/// 3. **Conditional Active Wave Resume Card** (only shown if a paused/unfinished wave exists)
/// 4. **Clean 2×2 Core Media Grid** (Videos, Photos excl. screenshots, Screenshots, Screen Recordings)
/// 5. **All Media** sleek row + conditional **ProRAW / RAW** card (only if count > 0)
/// 6. **Trash Queue Bar** showing pending count & exact GB ready to delete
struct CleanHomeView: View {
    let libraryStore: PhotoLibraryStore

    @State private var showTrashSheet = false
    @State private var showSettingsSheet = false
    @State private var showLimitedPicker = false
    @State private var resumedWaveLaunch: ActiveWaveLaunch?
    @State private var onThisDaySnapshot: OnThisDaySnapshot?

    private var onThisDayRefreshKey: String {
        let dayToken = OnThisDayService.calendarDayToken()
        return "\(dayToken)|\(libraryStore.libraryChangeRevision)|\(libraryStore.trashCount)|\(libraryStore.reviewedRevision)|\(libraryStore.indexRevision)|\(libraryStore.hasPhotoAccess)"
    }

    private let gridColumns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12)
    ]

    var body: some View {
        NavigationStack {
            ZStack {
                OLEDTheme.canvas.ignoresSafeArea()

                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 18) {
                        storageHeroCard

                        if let unfinished = libraryStore.unfinishedBatchQueue {
                            activeWaveResumeCard(unfinished)
                        }

                        if libraryStore.isIndexingLibrary {
                            indexingStatusStrip
                        }

                        if libraryStore.isLimitedAccess {
                            LimitedAccessBanner { showLimitedPicker = true }
                        }

                        if let onThisDaySnapshot, onThisDaySnapshot.hasAnyItems {
                            OnThisDayHomeCard(snapshot: onThisDaySnapshot)
                        }

                        coreMediaGridSection
                        allMediaRowCard

                        if libraryStore.count(for: .rawPhotos) > 0 {
                            rawQuickCard
                        }

                        trashQueueBarCard
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 28)
                }
            }
            .navigationTitle("SwipeClean")
            .navigationBarTitleDisplayMode(.large)
            .toolbarBackground(Color.black, for: .navigationBar)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        HapticsManager.shared.buttonTap()
                        showTrashSheet = true
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "trash.fill")
                                .font(.caption2.weight(.bold))
                            Text("\(libraryStore.trashCount)")
                                .font(.caption.weight(.bold).monospacedDigit())
                        }
                        .foregroundStyle(libraryStore.trashCount > 0 ? .white : .white.opacity(0.65))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            libraryStore.trashCount > 0 ? OLEDTheme.coralAccent : OLEDTheme.elevatedSurface,
                            in: Capsule()
                        )
                    }
                    .buttonStyle(.plain)

                    Button {
                        HapticsManager.shared.buttonTap()
                        showSettingsSheet = true
                    } label: {
                        Image(systemName: "gearshape.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.85))
                    }
                    .accessibilityLabel("Settings")
                }
            }
            .withAppRouteDestinations(libraryStore: libraryStore)
            .sheet(isPresented: $showTrashSheet) {
                TrashReviewSheet(libraryStore: libraryStore)
            }
            .sheet(isPresented: $showSettingsSheet) {
                SettingsView(libraryStore: libraryStore)
            }
            .fullScreenCover(item: $resumedWaveLaunch) { launch in
                ActiveWaveRunnerView(
                    launch: launch,
                    libraryStore: libraryStore,
                    onFinishedAll: {
                        resumedWaveLaunch = nil
                        Task { await libraryStore.refreshUnfinishedBatchQueue() }
                    }
                )
            }
            .limitedLibraryPicker(isPresented: $showLimitedPicker)
            .task {
                await libraryStore.refreshUnfinishedBatchQueue()
            }
            .task(id: onThisDayRefreshKey) {
                guard libraryStore.hasPhotoAccess else {
                    onThisDaySnapshot = nil
                    return
                }
                let excluded = libraryStore.trashQueueSet.union(libraryStore.recentlyDeletedAssetIDs)
                let reviewed = libraryStore.allReviewedAssetIDsSnapshot()
                let protected = libraryStore.protectedAssetIDs
                let cachedSizes = libraryStore.allCachedFileSizesSnapshot()

                let loaded = await OnThisDayService.loadSnapshot(
                    excludedTrashOrDeletedIDs: excluded,
                    reviewedIDs: reviewed,
                    protectedAssetIDs: protected,
                    cachedFileSizes: cachedSizes
                )
                guard !Task.isCancelled else { return }
                if !loaded.newlyComputedSizes.isEmpty {
                    libraryStore.mergeComputedFileSizes(loaded.newlyComputedSizes)
                }
                onThisDaySnapshot = loaded
            }
        }
    }

    // MARK: - 1. Crystal-Clear Storage Hero Card (Zero Math Mismatch!)

    private var storageHeroCard: some View {
        // Strictly verifiedDeletedBytes + verifiedShrunkNetBytes — ALWAYS matches subtitle!
        let verifiedTotal = libraryStore.verifiedTotalBytesFreed

        return NavigationLink(value: AppRoute.storageCommandCenter) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [OLEDTheme.emeraldAccent.opacity(0.24), OLEDTheme.cyanAccent.opacity(0.18)],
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
                        Text("\(ByteSizeFormatter.formatHero(verifiedTotal)) Freed")
                            .font(.system(.title2, design: .rounded).weight(.heavy).monospacedDigit())
                            .foregroundStyle(.white)
                            .contentTransition(.numericText())
                            .animation(.easeOut(duration: 0.25), value: verifiedTotal)

                        Text("\(ByteSizeFormatter.format(libraryStore.verifiedDeletedBytes)) deleted • \(ByteSizeFormatter.format(libraryStore.verifiedShrunkNetBytes)) shrunk • \(libraryStore.verifiedItemsCleaned.formatted()) cleaned")
                            .font(.caption.monospacedDigit().weight(.medium))
                            .foregroundStyle(.white.opacity(0.62))
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 0)
                }

                // Clean footer pill — never truncates mid-word
                HStack(spacing: 6) {
                    if let legacy = libraryStore.legacyArchive {
                        Image(systemName: "clock.arrow.2.circlepath")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(OLEDTheme.amberAccent)
                        Text("Earlier (v1–v4): ~\(ByteSizeFormatter.formatHero(legacy.estimatedLegacyNetFreedBytes)) est.")
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.75))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    } else {
                        Image(systemName: "chart.bar.fill")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(OLEDTheme.cyanAccent)
                        Text("Storage Report & Savings")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.75))
                            .lineLimit(1)
                    }

                    Spacer(minLength: 6)

                    HStack(spacing: 3) {
                        Text("Full Report")
                            .font(.caption2.weight(.bold))
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .bold))
                    }
                    .foregroundStyle(OLEDTheme.cyanAccent)
                    .fixedSize()
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 8)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            }
            .padding(16)
            .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(OLEDTheme.emeraldAccent.opacity(0.30), lineWidth: 1)
            )
        }
        .buttonStyle(CardPressStyle())
    }

    // MARK: - 2. Conditional Crash-Recovery & Unfinished Batch Resume Banner

    private func activeWaveResumeCard(_ saved: PersistedBatchQueueState) -> some View {
        let title = saved.scopeTitle ?? "Batch Shrink"
        let completed = saved.completedCount
        let total = max(1, saved.totalCount)
        let resumeNumber = saved.nextResumeItemNumber
        let savedStr = saved.totalSavedBytes > 0
            ? " • \(ByteSizeFormatter.format(saved.totalSavedBytes)) saved so far"
            : ""
        let statusPrefix: String = {
            switch saved.pauseReason {
            case .pausedByUser:
                return "Paused at \(completed.formatted()) of \(total.formatted())"
            case .pausedForOriginalsFlush:
                return "Flush checkpoint at \(completed.formatted()) of \(total.formatted())"
            default:
                return "Interrupted at \(completed.formatted()) of \(total.formatted())"
            }
        }()

        return VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .top, spacing: 11) {
                Image(systemName: "arrow.clockwise.circle.fill")
                    .font(.title2)
                    .foregroundStyle(OLEDTheme.cyanAccent)
                    .padding(.top, 1)

                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(OLEDTheme.cyanAccent)
                        .lineLimit(1)
                    Text("\(statusPrefix)\(savedStr)")
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .foregroundStyle(.white)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Zero completed items were lost. Continue cleanly where you left off.")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.60))
                }

                Spacer(minLength: 4)

                Button {
                    HapticsManager.shared.buttonTap()
                    Task { await libraryStore.clearUnfinishedBatchQueue() }
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white.opacity(0.5))
                        .padding(6)
                        .background(Color.white.opacity(0.08), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss unfinished batch")
            }

            Button {
                HapticsManager.shared.buttonTap()
                resumedWaveLaunch = ActiveWaveLaunch(
                    title: title,
                    assetIDs: saved.orderedAssetIDs,
                    category: saved.category,
                    targetAlbumID: saved.targetAlbumID,
                    planID: saved.planID,
                    chunkID: saved.chunkID,
                    paceModeOverride: saved.paceMode,
                    respectSkipAlreadyShrunk: saved.respectSkipAlreadyShrunk,
                    resumedQueueState: saved
                )
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "play.fill")
                        .font(.caption.weight(.bold))
                    Text("Resume from #\(resumeNumber.formatted())")
                        .font(.subheadline.weight(.bold).monospacedDigit())
                }
                .foregroundStyle(.black)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 11)
                .background(OLEDTheme.cyanAccent, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
        }
        .padding(14)
        .background(Color(red: 0.08, green: 0.11, blue: 0.13), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(OLEDTheme.cyanAccent.opacity(0.42), lineWidth: 1)
        )
    }

    private var indexingStatusStrip: some View {
        HStack(spacing: 9) {
            ProgressView().controlSize(.mini).tint(OLEDTheme.cyanAccent)
            Text("Measuring library sizes (\(libraryStore.indexCompleted.formatted()) / \(libraryStore.indexTotal.formatted()))…")
                .font(.caption2.monospacedDigit().weight(.medium))
                .foregroundStyle(.white.opacity(0.66))
                .lineLimit(1)
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(OLEDTheme.cardSurface, in: Capsule())
        .overlay(Capsule().strokeBorder(OLEDTheme.hairline, lineWidth: 1))
    }

    // MARK: - 3. Clean 2×2 Core Media Grid (Zero Overlap!)

    private var coreMediaGridSection: some View {
        LazyVGrid(columns: gridColumns, spacing: 12) {
            ForEach(MediaBucket.homePrimaryGridBuckets) { bucket in
                let count = libraryStore.count(for: bucket.bucketKind)
                let bytes = libraryStore.indexedBytes(for: bucket.bucketKind)
                let reclaim = libraryStore.reclaimableBytes(for: bucket.bucketKind)

                NavigationLink(value: AppRoute.bucket(bucket)) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .top) {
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
                                    .foregroundStyle(.white.opacity(0.82))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(Color.white.opacity(0.08), in: Capsule())
                            }
                        }

                        VStack(alignment: .leading, spacing: 3) {
                            Text(bucket.title)
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                                .minimumScaleFactor(0.9)

                            Text("\(count.formatted()) items")
                                .font(.caption.monospacedDigit().weight(.medium))
                                .foregroundStyle(.white.opacity(0.60))

                            if reclaim > 50_000_000 {
                                Text("Save ~\(ByteSizeFormatter.formatGigabytes(reclaim))")
                                    .font(.caption2.weight(.bold).monospacedDigit())
                                    .foregroundStyle(OLEDTheme.emeraldAccent)
                                    .lineLimit(1)
                            } else if bucket.bucketKind == .photos {
                                Text("Excludes screenshots")
                                    .font(.caption2)
                                    .foregroundStyle(.white.opacity(0.45))
                                    .lineLimit(1)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 112, alignment: .topLeading)
                    .padding(14)
                    .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .strokeBorder(OLEDTheme.hairline, lineWidth: 1)
                    )
                }
                .buttonStyle(CardPressStyle())
            }
        }
    }

    // MARK: - 4. All Media Row + Conditional ProRAW Card

    private var allMediaRowCard: some View {
        let bucket = MediaBucket.allMediaBucket
        let total = libraryStore.totalLibraryCount
        let bytes = libraryStore.totalIndexedLibraryBytes

        return NavigationLink(value: AppRoute.bucket(bucket)) {
            HStack(spacing: 13) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(bucket.accentColor.opacity(0.18))
                        .frame(width: 40, height: 40)
                    Image(systemName: bucket.icon)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(bucket.accentColor)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text("All Media")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                    let sizeText = bytes > 0 ? " • \(ByteSizeFormatter.formatGigabytes(bytes))" : ""
                    Text("\(total.formatted()) items\(sizeText)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.58))
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white.opacity(0.32))
            }
            .padding(14)
            .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(OLEDTheme.hairline, lineWidth: 1)
            )
        }
        .buttonStyle(CardPressStyle())
    }

    private var rawQuickCard: some View {
        let bucket = MediaBucket.rawPhotosBucket
        let count = libraryStore.count(for: .rawPhotos)
        let bytes = libraryStore.indexedBytes(for: .rawPhotos)

        return NavigationLink(value: AppRoute.bucket(bucket)) {
            HStack(spacing: 13) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(OLEDTheme.amberAccent.opacity(0.20))
                        .frame(width: 40, height: 40)
                    Image(systemName: bucket.icon)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(OLEDTheme.amberAccent)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text("ProRAW / RAW")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                    let sizeText = bytes > 0 ? " • \(ByteSizeFormatter.formatGigabytes(bytes))" : ""
                    Text("\(count.formatted()) photos\(sizeText) • Huge savings")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(OLEDTheme.amberAccent)
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white.opacity(0.35))
            }
            .padding(14)
            .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(OLEDTheme.amberAccent.opacity(0.32), lineWidth: 1)
            )
        }
        .buttonStyle(CardPressStyle())
    }

    // MARK: - 5. Trash Queue Bar

    private var trashQueueBarCard: some View {
        let count = libraryStore.trashCount
        let bytes = libraryStore.trashQueueTotalBytes
        let hasItems = count > 0

        return Button {
            HapticsManager.shared.buttonTap()
            showTrashSheet = true
        } label: {
            HStack(spacing: 13) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill((hasItems ? OLEDTheme.coralAccent : Color.white).opacity(hasItems ? 0.22 : 0.08))
                        .frame(width: 40, height: 40)
                    Image(systemName: "trash.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(hasItems ? OLEDTheme.coralAccent : .white.opacity(0.55))
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text("Trash Queue")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                    if hasItems {
                        let sizeStr = bytes > 0 ? " (\(ByteSizeFormatter.format(bytes)))" : ""
                        Text("\(count.formatted()) \(count == 1 ? "item" : "items") ready to delete\(sizeStr)")
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .foregroundStyle(OLEDTheme.coralAccent)
                    } else {
                        Text("Empty • Swiped or shrunk originals wait here")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.52))
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 6)

                if hasItems {
                    Text("Review")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(OLEDTheme.coralAccent, in: Capsule())
                } else {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white.opacity(0.28))
                }
            }
            .padding(14)
            .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(hasItems ? OLEDTheme.coralAccent.opacity(0.42) : OLEDTheme.hairline, lineWidth: 1)
            )
        }
        .buttonStyle(CardPressStyle())
    }
}
