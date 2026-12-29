import SwiftUI

/// Full **Storage Command Center** opened by tapping the Home Hero Card:
/// 1. Before vs. After Update Comparison Card (Legacy v1–v4 Estimate vs. Verified Exact v5+)
/// 2. Category Savings Breakdown (Videos, Screen Recordings, Photos & RAW, Screenshots, Files)
/// 3. Real Library Footprint Tracker + Editable Manual Pre-SwipeClean Baseline (e.g. 160 GB)
/// 4. Reclaimable Bloat Radar (1-tap jump into Divide & Conquer Wave Planner!)
/// 5. Chronological Cleanup History Ledger
struct StorageCommandCenterView: View {
    let libraryStore: PhotoLibraryStore

    @State private var bloatTargets: [BloatRadarTarget] = []
    @State private var isLoadingRadar = true
    @State private var showBaselineAlert = false
    @State private var baselineGBText = ""

    private var totalRadarReclaimable: Int64 {
        bloatTargets.reduce(0) { $0 + $1.estimatedReclaimableBytes }
    }

    var body: some View {
        ZStack {
            OLEDTheme.canvas.ignoresSafeArea()

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 20) {
                    beforeVsAfterComparisonCard
                    categoryBreakdownCard

                    LibraryFootprintChartView(
                        snapshots: libraryStore.footprintSnapshots,
                        currentIndexedBytes: libraryStore.totalIndexedLibraryBytes,
                        manualBaselineBytes: libraryStore.compressionSettings.manualBaselineBytes,
                        onEditBaseline: {
                            if let existing = libraryStore.compressionSettings.manualBaselineBytes {
                                baselineGBText = String(format: "%.0f", Double(existing) / 1_000_000_000.0)
                            } else {
                                baselineGBText = ""
                            }
                            showBaselineAlert = true
                        }
                    )

                    bloatRadarSection

                    CleanupLedgerView(entries: libraryStore.cleanupLedger)
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 36)
            }
        }
        .navigationTitle("Storage Command Center")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Color.black, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .alert("Pre-SwipeClean Library Baseline (GB)", isPresented: $showBaselineAlert) {
            TextField("e.g. 160", text: $baselineGBText)
                .keyboardType(.decimalPad)
            Button("Save Baseline") {
                let cleaned = baselineGBText.trimmingCharacters(in: .whitespacesAndNewlines)
                if cleaned.isEmpty {
                    libraryStore.setManualBaselineBytes(nil)
                } else if let gb = Double(cleaned), gb > 0 {
                    libraryStore.setManualBaselineBytes(Int64((gb * 1_000_000_000.0).rounded()))
                }
            }
            if libraryStore.compressionSettings.manualBaselineBytes != nil {
                Button("Clear Baseline", role: .destructive) {
                    libraryStore.setManualBaselineBytes(nil)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Enter how many GB your iCloud Photos library originally used before cleaning (e.g., 160) to track your real drop.")
        }
        .task(id: "\(libraryStore.indexRevision)|\(libraryStore.libraryChangeRevision)") {
            isLoadingRadar = true
            bloatTargets = await libraryStore.computeBloatRadarTargets()
            isLoadingRadar = false
        }
    }

    // MARK: - 1. Before vs. After Update Comparison Card

    private var beforeVsAfterComparisonCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("LEGACY ESTIMATE VS. VERIFIED EXACT")
                .font(.caption2.weight(.bold))
                .tracking(0.8)
                .foregroundStyle(.white.opacity(0.48))
                .padding(.horizontal, 4)

            HStack(spacing: 10) {
                // LEFT: Before Accurate Tracking (v1–v4)
                VStack(alignment: .leading, spacing: 8) {
                    Label("Before v5", systemImage: "clock.arrow.2.circlepath")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(OLEDTheme.amberAccent)

                    if let legacy = libraryStore.legacyArchive {
                        Text("~\(ByteSizeFormatter.formatHero(legacy.estimatedLegacyNetFreedBytes))")
                            .font(.title3.weight(.heavy).monospacedDigit())
                            .foregroundStyle(.white)
                        Text("Est. Real Net Freed")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(OLEDTheme.amberAccent.opacity(0.9))

                        Divider().background(Color.white.opacity(0.08))

                        VStack(alignment: .leading, spacing: 2) {
                            Text("Raw deleted: \(ByteSizeFormatter.format(legacy.recordedLegacyDeletedBytes))")
                            Text("Raw shrunk: \(ByteSizeFormatter.format(legacy.recordedLegacyShrunkBytes))")
                            Text("Items: \(legacy.recordedLegacyItemsCleaned.formatted())")
                        }
                        .font(.system(size: 10, weight: .medium).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.55))
                    } else {
                        Text("0 MB")
                            .font(.title3.weight(.heavy).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.5))
                        Text("Fresh v5 Install")
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.48))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .padding(13)
                .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(OLEDTheme.amberAccent.opacity(0.28), lineWidth: 1))

                // RIGHT: After Accurate Tracking (v5+ Exact)
                VStack(alignment: .leading, spacing: 8) {
                    Label("v5+ Exact", systemImage: "checkmark.seal.fill")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(OLEDTheme.emeraldAccent)

                    Text(ByteSizeFormatter.formatHero(libraryStore.verifiedTotalBytesFreed))
                        .font(.title3.weight(.heavy).monospacedDigit())
                        .foregroundStyle(.white)
                        .contentTransition(.numericText())
                    Text("100% Verified Net")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(OLEDTheme.emeraldAccent)

                    Divider().background(Color.white.opacity(0.08))

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Net deleted: \(ByteSizeFormatter.format(libraryStore.verifiedDeletedBytes))")
                        Text("Net shrunk: \(ByteSizeFormatter.format(libraryStore.verifiedShrunkNetBytes))")
                        Text("Cleaned: \(libraryStore.verifiedItemsCleaned.formatted())")
                    }
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.72))
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .padding(13)
                .background(Color(red: 0.075, green: 0.105, blue: 0.10), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(OLEDTheme.emeraldAccent.opacity(0.40), lineWidth: 1))
            }

            if libraryStore.legacyArchive != nil {
                Text("Earlier versions counted both compressed savings and deleted originals. v5 tracks every shrunk original ID so savings are counted strictly once.")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.50))
                    .padding(.horizontal, 4)
            }
        }
    }

    // MARK: - 2. Category Savings Breakdown

    private var categoryBreakdownCard: some View {
        let maxBytes = max(1, libraryStore.verifiedSavingsByCategory.values.max() ?? 1)

        return VStack(alignment: .leading, spacing: 12) {
            Text("VERIFIED SAVINGS BY CATEGORY")
                .font(.caption2.weight(.bold))
                .tracking(0.8)
                .foregroundStyle(.white.opacity(0.48))
                .padding(.horizontal, 4)

            VStack(spacing: 12) {
                ForEach(StorageCategory.allCases) { category in
                    let bytes = libraryStore.verifiedSavingsByCategory[category] ?? 0
                    let ratio = bytes > 0 ? max(0.04, Double(bytes) / Double(maxBytes)) : 0
                    let color = Color(hex: category.accentHex)

                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Label(category.title, systemImage: category.systemImage)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white)
                            Spacer()
                            Text(bytes > 0 ? ByteSizeFormatter.format(bytes) : "0 MB")
                                .font(.caption.weight(.bold).monospacedDigit())
                                .foregroundStyle(bytes > 0 ? color : .white.opacity(0.4))
                        }

                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.08))
                                Capsule()
                                    .fill(color)
                                    .frame(width: geo.size.width * ratio)
                            }
                        }
                        .frame(height: 6)
                    }
                }
            }
            .padding(15)
            .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))
        }
    }

    // MARK: - 4. Reclaimable Bloat Radar

    private var bloatRadarSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("RECLAIMABLE BLOAT RADAR")
                    .font(.caption2.weight(.bold))
                    .tracking(0.8)
                    .foregroundStyle(.white.opacity(0.48))
                Spacer()
                if totalRadarReclaimable > 0 {
                    Text("~\(ByteSizeFormatter.formatGigabytes(totalRadarReclaimable)) waiting")
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .foregroundStyle(OLEDTheme.emeraldAccent)
                }
            }
            .padding(.horizontal, 4)

            if isLoadingRadar {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small).tint(OLEDTheme.cyanAccent)
                    Text("Scanning indexed library for reclaimable bloat…")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.58))
                }
                .frame(maxWidth: .infinity)
                .padding(18)
                .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            } else if bloatTargets.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.seal.fill")
                        .foregroundStyle(OLEDTheme.emeraldAccent)
                    Text("Library looks super lean — or still indexing in background.")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.65))
                }
                .padding(15)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(bloatTargets.enumerated()), id: \.element.id) { idx, target in
                        let radarBucket = MediaBucket(
                            id: target.id,
                            title: target.title,
                            subtitle: target.subtitle,
                            icon: target.icon,
                            accentHex: target.accentHex,
                            bucketKind: .bloatRadar,
                            assetIdentifiers: target.assetIDs
                        )

                        NavigationLink(value: AppRoute.wavePlanner(radarBucket)) {
                            HStack(spacing: 12) {
                                let accent = Color(hex: target.accentHex)
                                ZStack {
                                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                                        .fill(accent.opacity(0.18))
                                        .frame(width: 40, height: 40)
                                    Image(systemName: target.icon)
                                        .font(.system(size: 16, weight: .bold))
                                        .foregroundStyle(accent)
                                }

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(target.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.white)
                                    Text("\(target.itemCount.formatted()) items • \(ByteSizeFormatter.formatGigabytes(target.totalBytes)) total")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.white.opacity(0.56))
                                }

                                Spacer(minLength: 6)

                                VStack(alignment: .trailing, spacing: 2) {
                                    Text("~\(ByteSizeFormatter.formatGigabytes(target.estimatedReclaimableBytes))")
                                        .font(.caption.weight(.heavy).monospacedDigit())
                                        .foregroundStyle(OLEDTheme.emeraldAccent)
                                    Text("Waves ›")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(OLEDTheme.cyanAccent)
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        if idx < bloatTargets.count - 1 {
                            Divider()
                                .background(Color.white.opacity(0.08))
                                .padding(.leading, 66)
                        }
                    }
                }
                .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))
            }
        }
    }
}
