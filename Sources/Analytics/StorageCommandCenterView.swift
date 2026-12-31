import SwiftUI

/// Full **Storage & Bloat Report** accessible from the Home Hero Card and Tools tab:
/// 1. Before vs. After Comparison (Earlier v1–v4 Estimate vs. Verified Exact v5+)
/// 2. Verified Savings by Category (Videos, Screen Recordings, Photos & RAW, Screenshots, Files)
/// 3. Real Library Footprint Tracker + Editable Pre-SwipeClean Baseline (e.g. 160 GB)
/// 4. Space-Saving Opportunities (1-tap launch into Waves or Folder Detail!)
/// 5. Cleanup History Log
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
            .refreshable {
                await reloadTargets()
            }
        }
        .navigationTitle("Storage Report")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Color.black, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .alert("Starting Library Size (GB)", isPresented: $showBaselineAlert) {
            TextField("e.g. 160", text: $baselineGBText)
                .keyboardType(.decimalPad)
            Button("Save Baseline") {
                let cleaned = baselineGBText
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .replacingOccurrences(of: ",", with: ".")
                if cleaned.isEmpty {
                    libraryStore.setManualBaselineBytes(nil)
                } else if let gb = Double(cleaned), gb.isFinite, gb > 0, gb <= 100_000 {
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
            Text("Enter how many GB your Photo Library originally used before cleaning (e.g. 160) to track your total drop.")
        }
        .task {
            await reloadTargets()
        }
    }

    private func reloadTargets() async {
        isLoadingRadar = true
        defer { isLoadingRadar = false }
        bloatTargets = await libraryStore.computeBloatRadarTargets()
    }

    // MARK: - 1. Earlier vs. Verified Exact Comparison

    private var beforeVsAfterComparisonCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Storage Savings Summary")
                .font(.headline.weight(.bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 2)

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Earlier (v1–v4)", systemImage: "clock.arrow.2.circlepath")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(OLEDTheme.amberAccent)

                    if let legacy = libraryStore.legacyArchive {
                        Text("~\(ByteSizeFormatter.formatHero(legacy.estimatedLegacyNetFreedBytes))")
                            .font(.title3.weight(.heavy).monospacedDigit())
                            .foregroundStyle(.white)
                        Text("Estimated net freed")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(OLEDTheme.amberAccent.opacity(0.9))

                        Divider().background(Color.white.opacity(0.08))

                        VStack(alignment: .leading, spacing: 2) {
                            Text("Deleted: \(ByteSizeFormatter.format(legacy.recordedLegacyDeletedBytes))")
                            Text("Shrunk: \(ByteSizeFormatter.format(legacy.recordedLegacyShrunkBytes))")
                            Text("Items: \(legacy.recordedLegacyItemsCleaned.formatted())")
                        }
                        .font(.system(size: 10, weight: .medium).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.55))
                    } else {
                        Text("0 MB")
                            .font(.title3.weight(.heavy).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.5))
                        Text("No prior v1–v4 data")
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.48))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .padding(13)
                .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(OLEDTheme.amberAccent.opacity(0.28), lineWidth: 1))

                VStack(alignment: .leading, spacing: 8) {
                    Label("Verified Exact", systemImage: "checkmark.seal.fill")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(OLEDTheme.emeraldAccent)

                    Text(ByteSizeFormatter.formatHero(libraryStore.verifiedTotalBytesFreed))
                        .font(.title3.weight(.heavy).monospacedDigit())
                        .foregroundStyle(.white)
                        .contentTransition(.numericText())
                    Text("Exact net space freed")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(OLEDTheme.emeraldAccent)

                    Divider().background(Color.white.opacity(0.08))

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Deleted: \(ByteSizeFormatter.format(libraryStore.verifiedDeletedBytes))")
                        Text("Shrunk: \(ByteSizeFormatter.format(libraryStore.verifiedShrunkNetBytes))")
                        Text("Cleaned: \(libraryStore.verifiedItemsCleaned.formatted())")
                    }
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.75))
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .padding(13)
                .background(Color(red: 0.075, green: 0.105, blue: 0.10), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(OLEDTheme.emeraldAccent.opacity(0.40), lineWidth: 1))
            }

            if libraryStore.legacyArchive != nil {
                Text("Earlier versions counted both compression savings and deleted originals. Every savings figure since v5 is tracked strictly once.")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.50))
                    .padding(.horizontal, 4)
            }
        }
    }

    // MARK: - 2. Category Savings Breakdown

    private var categoryBreakdownCard: some View {
        let maxBytes = max(1, libraryStore.verifiedSavingsByCategory.values.max() ?? 1)

        return VStack(alignment: .leading, spacing: 10) {
            Text("Savings by Type")
                .font(.headline.weight(.bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 2)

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

    // MARK: - 3. Biggest Space-Saving Opportunities

    private var bloatRadarSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Biggest Space-Saving Opportunities")
                    .font(.headline.weight(.bold))
                    .foregroundStyle(.white)
                Spacer()
                if totalRadarReclaimable > 0 {
                    Text("~\(ByteSizeFormatter.formatGigabytes(totalRadarReclaimable))")
                        .font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(OLEDTheme.emeraldAccent)
                }
            }
            .padding(.horizontal, 2)

            if isLoadingRadar {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small).tint(OLEDTheme.cyanAccent)
                    Text("Looking for space-saving opportunities…")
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
                    Text("Your library looks very lean — or is still measuring sizes in the background.")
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
                            mediaScopeHint: target.mediaScope
                        )

                        NavigationLink(value: AppRoute.bucket(radarBucket)) {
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
                                        .lineLimit(1)
                                    Text("\(target.itemCount.formatted()) items • \(ByteSizeFormatter.formatGigabytes(target.totalBytes))")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.white.opacity(0.56))
                                }

                                Spacer(minLength: 6)

                                VStack(alignment: .trailing, spacing: 2) {
                                    Text("~\(ByteSizeFormatter.formatGigabytes(target.estimatedReclaimableBytes))")
                                        .font(.caption.weight(.heavy).monospacedDigit())
                                        .foregroundStyle(OLEDTheme.emeraldAccent)
                                    Text("Open ›")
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
