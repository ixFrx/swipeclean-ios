import SwiftUI

/// Full **Storage & Bloat Report** accessible from the Home Hero Card and Tools tab:
/// 1. Before vs. After Comparison (Earlier v1–v4 Estimate vs. Verified Exact v5+)
/// 2. Verified Savings by Category (Videos, Screen Recordings, Photos & RAW, Screenshots, Files)
/// 3. Real Library Footprint Tracker + Editable Pre-SwipeClean Baseline (e.g. 160 GB)
/// 4. Space-Saving Opportunities (1-tap launch into Waves or Folder Detail!)
/// 5. Cleanup History Log
struct StorageCommandCenterView: View {
    let libraryStore: PhotoLibraryStore

    @EnvironmentObject private var languageManager: AppLanguageManager
    @State private var bloatTargets: [BloatRadarTarget] = []
    @State private var isLoadingRadar = true
    @State private var showBaselineAlert = false
    @State private var baselineGBText = ""

    private var totalRadarReclaimable: Int64 {
        bloatTargets.reduce(0) { $0 + $1.estimatedReclaimableBytes }
    }

    var body: some View {
        let _ = languageManager.language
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
                                baselineGBText = L10n.decimal(Double(existing) / 1_000_000_000.0, places: 0)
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
        .navigationTitle(L10n.pick("Storage Report", ar: "تقرير التخزين"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Color.black, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .alert(L10n.pick("Starting Library Size (GB)", ar: "حجم المكتبة الابتدائي (GB)"), isPresented: $showBaselineAlert) {
            TextField(L10n.pick("e.g. 160", ar: "مثال: 160"), text: $baselineGBText)
                .keyboardType(.decimalPad)
            Button(L10n.pick("Save Baseline", ar: "حفظ الحجم الابتدائي")) {
                let cleaned = L10n.westernDigits(baselineGBText)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .replacingOccurrences(of: ",", with: ".")
                if cleaned.isEmpty {
                    libraryStore.setManualBaselineBytes(nil)
                } else if let gb = Double(cleaned), gb.isFinite, gb > 0, gb <= 100_000 {
                    libraryStore.setManualBaselineBytes(Int64((gb * 1_000_000_000.0).rounded()))
                }
            }
            if libraryStore.compressionSettings.manualBaselineBytes != nil {
                Button(L10n.pick("Clear Baseline", ar: "مسح الحجم الابتدائي"), role: .destructive) {
                    libraryStore.setManualBaselineBytes(nil)
                }
            }
            Button(L10n.t("Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.pick(
                "Enter how many GB your Photo Library originally used before cleaning (e.g. 160) to track your total drop.",
                ar: "أدخل حجم مكتبة الصور بالجيجابايت قبل البدء بالتنظيف (مثلاً 160) لتتبع إجمالي المساحة التي انخفضت."
            ))
        }
        .task {
            await reloadTargets()
        }
        .onChange(of: languageManager.language) { _, _ in
            Task { await reloadTargets() }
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
            Text(L10n.pick("Storage Savings Summary", ar: "ملخص المساحة المُوفَّرة"))
                .font(.headline.weight(.bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 2)

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 8) {
                    Label(L10n.pick("Earlier (v1–v4)", ar: "سابقاً (v1–v4)"), systemImage: "clock.arrow.2.circlepath")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(OLEDTheme.amberAccent)

                    if let legacy = libraryStore.legacyArchive {
                        Text("~\(ByteSizeFormatter.formatHero(legacy.estimatedLegacyNetFreedBytes))")
                            .font(.title3.weight(.heavy).monospacedDigit())
                            .foregroundStyle(.white)
                        Text(L10n.pick("Estimated net freed", ar: "صافي التوفير التقديري"))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(OLEDTheme.amberAccent.opacity(0.9))

                        Divider().background(Color.white.opacity(0.08))

                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.pick("Deleted: \(ByteSizeFormatter.format(legacy.recordedLegacyDeletedBytes))", ar: "محذوف: \(ByteSizeFormatter.format(legacy.recordedLegacyDeletedBytes))"))
                            Text(L10n.pick("Shrunk: \(ByteSizeFormatter.format(legacy.recordedLegacyShrunkBytes))", ar: "ضغط: \(ByteSizeFormatter.format(legacy.recordedLegacyShrunkBytes))"))
                            Text(L10n.pick("Items: \(L10n.num(legacy.recordedLegacyItemsCleaned))", ar: "عناصر: \(L10n.num(legacy.recordedLegacyItemsCleaned))"))
                        }
                        .font(.system(size: 10, weight: .medium).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.55))
                    } else {
                        Text("0 MB")
                            .font(.title3.weight(.heavy).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.5))
                        Text(L10n.pick("No prior v1–v4 data", ar: "لا توجد بيانات سابقة"))
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.48))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .padding(13)
                .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(OLEDTheme.amberAccent.opacity(0.28), lineWidth: 1))

                VStack(alignment: .leading, spacing: 8) {
                    Label(L10n.pick("Verified Exact", ar: "موثّق بدقة"), systemImage: "checkmark.seal.fill")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(OLEDTheme.emeraldAccent)

                    Text(ByteSizeFormatter.formatHero(libraryStore.verifiedTotalBytesFreed))
                        .font(.title3.weight(.heavy).monospacedDigit())
                        .foregroundStyle(.white)
                        .contentTransition(.numericText())
                    Text(L10n.pick("Exact net space freed", ar: "صافي المساحة المُوفَّرة فعلياً"))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(OLEDTheme.emeraldAccent)

                    Divider().background(Color.white.opacity(0.08))

                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.pick("Deleted: \(ByteSizeFormatter.format(libraryStore.verifiedDeletedBytes))", ar: "محذوف: \(ByteSizeFormatter.format(libraryStore.verifiedDeletedBytes))"))
                        Text(L10n.pick("Shrunk: \(ByteSizeFormatter.format(libraryStore.verifiedShrunkNetBytes))", ar: "ضغط: \(ByteSizeFormatter.format(libraryStore.verifiedShrunkNetBytes))"))
                        Text(L10n.pick("Cleaned: \(L10n.num(libraryStore.verifiedItemsCleaned))", ar: "تم تنظيف: \(L10n.num(libraryStore.verifiedItemsCleaned))"))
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
                Text(L10n.pick(
                    "Earlier versions counted both compression savings and deleted originals. Every savings figure since v5 is tracked strictly once.",
                    ar: "الإصدارات السابقة كانت تحسب وفر الضغط وحذف الأصول معاً. منذ v5 تُحسب كل مساحة مُوفَّرة بدقة مرة واحدة فقط."
                ))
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
            Text(L10n.pick("Savings by Type", ar: "التوفير حسب النوع"))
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
                Text(L10n.pick("Biggest Space-Saving Opportunities", ar: "أكبر فرص توفير المساحة"))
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
                    Text(L10n.pick("Looking for space-saving opportunities…", ar: "جارٍ البحث عن فرص توفير المساحة…"))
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
                    Text(L10n.pick(
                        "Your library looks very lean — or is still measuring sizes in the background.",
                        ar: "مكتبتك منظّمة وخفيفة بالفعل — أو ما زال قياس الأحجام جارياً في الخلفية."
                    ))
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
                                    Text("\(L10n.countItems(target.itemCount)) • \(ByteSizeFormatter.formatGigabytes(target.totalBytes))")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.white.opacity(0.56))
                                }

                                Spacer(minLength: 6)

                                VStack(alignment: .trailing, spacing: 2) {
                                    Text("~\(ByteSizeFormatter.formatGigabytes(target.estimatedReclaimableBytes))")
                                        .font(.caption.weight(.heavy).monospacedDigit())
                                        .foregroundStyle(OLEDTheme.emeraldAccent)
                                    HStack(spacing: 2) {
                                        Text(L10n.t("Open"))
                                            .font(.system(size: 10, weight: .bold))
                                        Image(systemName: "chevron.forward")
                                            .font(.system(size: 8.5, weight: .bold))
                                    }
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
