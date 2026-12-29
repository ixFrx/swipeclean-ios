import SwiftUI

/// The signature **Universal "Everything-in-Everything" Bucket Hub** for SwipeClean v5.
/// Works identically for ANY media type, smart album, user album, year, month, sniper result,
/// bloat radar slice, or infinitely drilled-down sub-folder:
/// 1. Compact Telemetry Header (Total Items • Indexed GB • Est. Reclaimable GB • Reviewed & Shrunk % bars)
/// 2. 4-Pill Universal Action Dock (`Divide & Conquer`, `Swipe Deck`, `Browse Grid`, `Quick Shrink`)
/// 3. Interactive Smart Segregation Matrix (`SubFolderMatrixView`) for infinite drill-down!
struct UniversalBucketHubView: View {
    let bucket: MediaBucket
    let libraryStore: PhotoLibraryStore

    @State private var telemetry: BucketTelemetry = .empty
    @State private var resolvedAssetIDs: [String] = []
    @State private var isLoading = true
    @State private var showQuickShrinkSheet = false
    @State private var showTrashSheet = false

    /// Bucket hydrated with exact resolved asset IDs so Divide & Conquer, Grid, and Quick Shrink launch instantly.
    private var activeBucket: MediaBucket {
        if bucket.assetIdentifiers != nil { return bucket }
        guard !resolvedAssetIDs.isEmpty else { return bucket }
        return MediaBucket(
            id: bucket.id,
            title: bucket.title,
            subtitle: bucket.subtitle,
            icon: bucket.icon,
            accentHex: bucket.accentHex,
            bucketKind: bucket.bucketKind,
            assetIdentifiers: resolvedAssetIDs,
            albumIdentifier: bucket.albumIdentifier,
            filterYear: bucket.filterYear,
            filterMonth: bucket.filterMonth,
            heavyDayTimestamp: bucket.heavyDayTimestamp
        )
    }

    var body: some View {
        ZStack {
            OLEDTheme.canvas.ignoresSafeArea()

            if isLoading && telemetry.totalItems == 0 {
                VStack(spacing: 14) {
                    ProgressView().tint(bucket.accentColor)
                    Text("Loading \(bucket.title)…")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.65))
                }
            } else if telemetry.totalItems == 0 {
                ContentUnavailableView(
                    "No Items in \(bucket.title)",
                    systemImage: bucket.icon,
                    description: Text("There are currently no photos or videos matching this bucket.")
                )
                .foregroundStyle(.white)
            } else {
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 18) {
                        telemetryHeaderCard
                        universalActionDock

                        SubFolderMatrixView(
                            parentBucket: activeBucket,
                            assetIDs: resolvedAssetIDs,
                            hasVideos: telemetry.videoCount > 0,
                            hasPhotos: telemetry.photoCount > 0,
                            libraryStore: libraryStore
                        )
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    .padding(.bottom, 32)
                }
            }
        }
        .navigationTitle(bucket.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Color.black, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    HapticsManager.shared.buttonTap()
                    showTrashSheet = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "trash.fill")
                            .font(.caption2.weight(.bold))
                        Text("\(libraryStore.trashCount)")
                            .font(.caption.weight(.bold).monospacedDigit())
                    }
                    .foregroundStyle(libraryStore.trashCount > 0 ? .white : .white.opacity(0.55))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        libraryStore.trashCount > 0
                            ? OLEDTheme.coralAccent
                            : OLEDTheme.elevatedSurface,
                        in: Capsule()
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .sheet(isPresented: $showTrashSheet) {
            TrashReviewSheet(libraryStore: libraryStore)
        }
        .sheet(isPresented: $showQuickShrinkSheet) {
            QuickShrinkSheet(
                bucket: activeBucket,
                assetIDs: resolvedAssetIDs,
                libraryStore: libraryStore
            )
        }
        .task(id: "\(bucket.id)|\(libraryStore.libraryChangeRevision)|\(libraryStore.indexRevision)") {
            await reloadTelemetry()
        }
    }

    // MARK: - 1. Compact Telemetry Header Card

    private var telemetryHeaderCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 13) {
                ZStack {
                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                        .fill(bucket.accentColor.opacity(0.20))
                        .frame(width: 50, height: 50)
                    Image(systemName: bucket.icon)
                        .font(.system(size: 21, weight: .semibold))
                        .foregroundStyle(bucket.accentColor)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(bucket.title)
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)

                    HStack(spacing: 6) {
                        Text("\(telemetry.totalItems.formatted()) items")
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.75))

                        if telemetry.totalBytes > 0 {
                            Text("•")
                                .foregroundStyle(.white.opacity(0.30))
                            Text(ByteSizeFormatter.formatGigabytes(telemetry.totalBytes))
                                .font(.caption.weight(.bold).monospacedDigit())
                                .foregroundStyle(.white)
                        }
                    }

                    if telemetry.estimatedReclaimableBytes > 1_000_000 {
                        Label(
                            "Est. ~\(ByteSizeFormatter.formatGigabytes(telemetry.estimatedReclaimableBytes)) Reclaimable",
                            systemImage: "sparkles"
                        )
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .foregroundStyle(OLEDTheme.emeraldAccent)
                    } else if libraryStore.isIndexingLibrary {
                        Text("Indexing file sizes in background…")
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.45))
                    }
                }

                Spacer(minLength: 0)
            }

            // Dual slim progress bars: Reviewed % & Already Shrunk %
            HStack(spacing: 14) {
                miniProgressStat(
                    label: "Reviewed",
                    valueText: "\(Int((telemetry.reviewedFraction * 100).rounded()))%",
                    fraction: telemetry.reviewedFraction,
                    color: bucket.accentColor
                )

                miniProgressStat(
                    label: "Shrunk",
                    valueText: "\(telemetry.shrunkCount.formatted()) (\(Int((telemetry.shrunkFraction * 100).rounded()))%)",
                    fraction: telemetry.shrunkFraction,
                    color: OLEDTheme.emeraldAccent
                )
            }
        }
        .padding(16)
        .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(bucket.accentColor.opacity(0.28), lineWidth: 1)
        )
    }

    private func miniProgressStat(label: String, valueText: String, fraction: Double, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(label)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.55))
                Spacer()
                Text(valueText)
                    .font(.caption2.weight(.bold).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.86))
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.10))
                    Capsule()
                        .fill(color)
                        .frame(width: max(fraction > 0 ? 4 : 0, geo.size.width * fraction))
                }
            }
            .frame(height: 4)
        }
    }

    // MARK: - 2. 4-Pill Universal Action Dock

    private var universalActionDock: some View {
        let dockColumns = [
            GridItem(.flexible(), spacing: 10),
            GridItem(.flexible(), spacing: 10)
        ]

        return LazyVGrid(columns: dockColumns, spacing: 10) {
            NavigationLink(value: AppRoute.wavePlanner(activeBucket)) {
                actionDockPill(
                    title: "Divide & Conquer",
                    subtitle: "Split into waves",
                    icon: "square.stack.3d.down.right.fill",
                    accent: OLEDTheme.cyanAccent,
                    prominent: true
                )
            }
            .buttonStyle(.plain)

            NavigationLink(value: AppRoute.swipeDeck(bucket)) {
                actionDockPill(
                    title: "Swipe Deck",
                    subtitle: "120Hz review",
                    icon: "hand.draw.fill",
                    accent: bucket.accentColor,
                    prominent: false
                )
            }
            .buttonStyle(.plain)

            NavigationLink(value: AppRoute.gridBrowser(activeBucket)) {
                actionDockPill(
                    title: "Browse Grid",
                    subtitle: "Multi-select & X-Ray",
                    icon: "square.grid.3x3.fill",
                    accent: OLEDTheme.violetAccent,
                    prominent: false
                )
            }
            .buttonStyle(.plain)

            Button {
                HapticsManager.shared.buttonTap()
                showQuickShrinkSheet = true
            } label: {
                actionDockPill(
                    title: "Quick Shrink",
                    subtitle: "Top-N / % batch",
                    icon: "sparkles",
                    accent: OLEDTheme.emeraldAccent,
                    prominent: false
                )
            }
            .buttonStyle(.plain)
        }
    }

    private func actionDockPill(
        title: String,
        subtitle: String,
        icon: String,
        accent: Color,
        prominent: Bool
    ) -> some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(accent.opacity(prominent ? 0.28 : 0.16))
                    .frame(width: 36, height: 36)
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(accent)
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.56))
                    .lineLimit(1)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 12)
        .background(
            prominent
                ? accent.opacity(0.14)
                : OLEDTheme.cardSurface,
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(prominent ? accent.opacity(0.50) : OLEDTheme.hairline, lineWidth: 1)
        )
    }

    // MARK: - Telemetry Loader

    private func reloadTelemetry() async {
        let output = await libraryStore.buildBucketTelemetry(for: bucket)
        guard !Task.isCancelled else { return }
        telemetry = output.telemetry
        resolvedAssetIDs = output.assetIDs
        isLoading = false
    }
}

// MARK: - Quick Shrink Bottom Sheet (Top 10 / 50 / 100 / 250 / 500 / 25% / All / Custom)

struct QuickShrinkSheet: View {
    let bucket: MediaBucket
    let assetIDs: [String]
    let libraryStore: PhotoLibraryStore

    @Environment(\.dismiss) private var dismiss

    @State private var selectedCount: Int = 50
    @State private var excludeAlreadyShrunk: Bool = true
    @State private var showCustomCountAlert = false
    @State private var customCountText = ""
    @State private var showTuningSheet = false
    @State private var activeWavePlanToRun: ActiveWaveLaunch?
    @State private var sortedEligibleIDs: [String] = []
    @State private var isPreparing = true

    private var effectiveSelectedIDs: [String] {
        Array(sortedEligibleIDs.prefix(min(selectedCount, sortedEligibleIDs.count)))
    }

    private var selectedEstimatedBytes: Int64 {
        let meta = libraryStore.allMetadataSnapshot()
        return effectiveSelectedIDs.reduce(0) { $0 + (meta[$1]?.fileSizeBytes ?? 0) }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 18) {
                        // Target summary
                        HStack(spacing: 12) {
                            Image(systemName: bucket.icon)
                                .font(.title2.weight(.semibold))
                                .foregroundStyle(bucket.accentColor)
                                .frame(width: 44, height: 44)
                                .background(bucket.accentColor.opacity(0.18), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                            VStack(alignment: .leading, spacing: 2) {
                                Text("Quick Shrink: \(bucket.title)")
                                    .font(.headline.weight(.bold))
                                    .foregroundStyle(.white)
                                Text("\(sortedEligibleIDs.count.formatted()) eligible items (sorted Largest First)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.white.opacity(0.58))
                            }
                            Spacer()
                        }
                        .padding(14)
                        .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                        // Quick count chips: Top 10 / 50 / 100 / 250 / 500 / 25% / All / Custom
                        VStack(alignment: .leading, spacing: 10) {
                            Text("HOW MANY LARGEST ITEMS?")
                                .font(.caption2.weight(.bold))
                                .tracking(0.7)
                                .foregroundStyle(.white.opacity(0.48))

                            let total = max(1, sortedEligibleIDs.count)
                            let quarter = max(1, Int((Double(total) * 0.25).rounded()))

                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 8)], spacing: 8) {
                                countChip("Top 10", count: min(10, total))
                                countChip("Top 50", count: min(50, total))
                                countChip("Top 100", count: min(100, total))
                                countChip("Top 250", count: min(250, total))
                                countChip("Top 500", count: min(500, total))
                                countChip("25% (\(quarter))", count: quarter)
                                countChip("All (\(total))", count: total)

                                Button {
                                    HapticsManager.shared.buttonTap()
                                    customCountText = ""
                                    showCustomCountAlert = true
                                } label: {
                                    Text("Custom…")
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(OLEDTheme.cyanAccent)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 10)
                                        .background(OLEDTheme.cyanAccent.opacity(0.15), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(OLEDTheme.cyanAccent.opacity(0.4), lineWidth: 0.9))
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        // Exclude Already Shrunk toggle
                        Toggle(isOn: $excludeAlreadyShrunk) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Exclude Already Shrunk Items")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                                Text("Skips SwipeClean outputs automatically.")
                                    .font(.caption2)
                                    .foregroundStyle(.white.opacity(0.55))
                            }
                        }
                        .tint(OLEDTheme.emeraldAccent)
                        .padding(14)
                        .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                        // Quality Studio Drawer Button
                        Button {
                            HapticsManager.shared.buttonTap()
                            showTuningSheet = true
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "slider.horizontal.3")
                                    .foregroundStyle(OLEDTheme.cyanAccent)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Customize Quality & Controls")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.white)
                                    Text(libraryStore.compressionSettings.compactSummaryTag)
                                        .font(.caption2)
                                        .foregroundStyle(.white.opacity(0.56))
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(.white.opacity(0.35))
                            }
                            .padding(14)
                            .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))
                        }
                        .buttonStyle(.plain)

                        // Launch CTA
                        Button {
                            launchQuickShrink()
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "sparkles")
                                    .font(.body.weight(.bold))
                                let c = effectiveSelectedIDs.count
                                let sizeStr = selectedEstimatedBytes > 0 ? " • \(ByteSizeFormatter.format(selectedEstimatedBytes))" : ""
                                Text("Shrink \(c.formatted()) \(c == 1 ? "Item" : "Items")\(sizeStr)")
                                    .font(.headline.weight(.bold).monospacedDigit())
                            }
                            .foregroundStyle(.black)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 16)
                            .background(
                                effectiveSelectedIDs.isEmpty ? Color.white.opacity(0.28) : OLEDTheme.cyanAccent,
                                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(effectiveSelectedIDs.isEmpty || isPreparing)
                    }
                    .padding(18)
                }
            }
            .navigationTitle("Quick Shrink")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Color.black, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Close") { dismiss() }
                        .foregroundStyle(.white)
                }
            }
        }
        .preferredColorScheme(.dark)
        .presentationDetents([.large])
        .alert("Select Custom Count", isPresented: $showCustomCountAlert) {
            TextField("e.g. 150", text: $customCountText)
                .keyboardType(.numberPad)
            Button("Apply") {
                if let val = Int(customCountText.trimmingCharacters(in: .whitespacesAndNewlines)), val > 0 {
                    selectedCount = min(val, max(1, sortedEligibleIDs.count))
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Enter how many of the largest items (up to \(sortedEligibleIDs.count.formatted())) to shrink.")
        }
        .sheet(isPresented: $showTuningSheet) {
            CompressionTuningSheet(
                settings: Binding(
                    get: { libraryStore.compressionSettings },
                    set: { libraryStore.updateCompressionSettings($0) }
                )
            )
        }
        .fullScreenCover(item: $activeWavePlanToRun) { launch in
            ActiveWaveRunnerView(
                launch: launch,
                libraryStore: libraryStore,
                onFinishedAll: {
                    activeWavePlanToRun = nil
                    dismiss()
                }
            )
        }
        .task(id: excludeAlreadyShrunk) {
            await prepareEligibleList()
        }
    }

    private func countChip(_ title: String, count: Int) -> some View {
        let active = selectedCount == count && count > 0
        return Button {
            HapticsManager.shared.buttonTap()
            selectedCount = count
        } label: {
            Text(title)
                .font(.caption.weight(.bold).monospacedDigit())
                .foregroundStyle(active ? .black : .white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(active ? OLEDTheme.emeraldAccent : OLEDTheme.elevatedSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func prepareEligibleList() async {
        isPreparing = true
        let meta = libraryStore.allMetadataSnapshot()
        let shrunkIDs = libraryStore.compressedOutputIDsSnapshot()
        let exclude = excludeAlreadyShrunk

        let sorted: [String] = await Task.detached(priority: .userInitiated) {
            let filtered = exclude ? assetIDs.filter { !shrunkIDs.contains($0) } : assetIDs
            return filtered.sorted { lhs, rhs in
                let lb = meta[lhs]?.fileSizeBytes ?? 0
                let rb = meta[rhs]?.fileSizeBytes ?? 0
                return lb > rb
            }
        }.value

        sortedEligibleIDs = sorted
        if selectedCount > sorted.count || selectedCount <= 0 {
            selectedCount = min(50, sorted.count)
        }
        isPreparing = false
    }

    private func launchQuickShrink() {
        let ids = effectiveSelectedIDs
        guard !ids.isEmpty else { return }
        HapticsManager.shared.buttonTap()
        activeWavePlanToRun = ActiveWaveLaunch(
            title: "Quick Shrink • \(bucket.title)",
            assetIDs: ids,
            category: bucket.bucketKind.defaultStorageCategory,
            targetAlbumID: bucket.albumIdentifier,
            planID: nil,
            chunkID: nil
        )
    }
}
