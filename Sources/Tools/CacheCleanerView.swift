import SwiftUI

/// Power Utility: **Safe APFS Cache Cleaner**.
/// Displays live iOS volume storage breakdown (`Total`, `Raw Free`, `Free + Purgeable`, and
/// `Estimated Purgeable Space`) and runs a cancellable, safety-floored multi-pass `CacheDelete`
/// trigger with honest Before/After measurements.
struct CacheCleanerView: View {
    @EnvironmentObject private var languageManager: AppLanguageManager

    @State private var snapshot: DeviceStorageSnapshot = CacheCleanerService.readStorageSnapshot()
    @State private var isCleaning = false
    @State private var progress: CacheCleanProgress?
    @State private var summary: CacheCleanSummary?
    @State private var activeTask: Task<Void, Never>?

    var body: some View {
        let _ = languageManager.language
        ZStack {
            OLEDTheme.canvas.ignoresSafeArea()

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    storageBreakdownCard

                    if isCleaning, let progress {
                        activeCleanProgressCard(progress)
                    } else if let summary {
                        resultsSummaryCard(summary)
                    }

                    actionButtonSection
                    safetyDetailsCard
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 36)
            }
            .refreshable {
                guard !isCleaning else { return }
                refreshSnapshot()
            }
        }
        .navigationTitle(L10n.t("Cache Cleaner"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Color.black, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    HapticsManager.shared.buttonTap()
                    refreshSnapshot()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white.opacity(isCleaning ? 0.35 : 0.88))
                }
                .disabled(isCleaning)
                .accessibilityLabel(L10n.pick("Refresh storage readings", ar: "تحديث قراءات التخزين"))
            }
        }
        .onAppear {
            if !isCleaning {
                CacheCleanerService.sweepLeftoverScratchFiles()
                refreshSnapshot()
            }
        }
        .onDisappear {
            activeTask?.cancel()
            activeTask = nil
        }
    }

    // MARK: - Live Storage Breakdown Card

    private var storageBreakdownCard: some View {
        let displaySnap = progress?.currentSnapshot ?? snapshot
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.pick("ESTIMATED PURGEABLE SPACE", ar: "المساحة المؤقتة القابلة للتنظيف"))
                        .font(.system(size: 10, weight: .bold))
                        .tracking(L10n.isArabic ? 0 : 0.8)
                        .foregroundStyle(OLEDTheme.cyanAccent)
                    Text(ByteSizeFormatter.formatGigabytes(displaySnap.estimatedPurgeableBytes))
                        .font(.system(size: 32, weight: .heavy, design: .rounded).monospacedDigit())
                        .foregroundStyle(.white)
                    Text(L10n.pick(
                        "System caches iOS marks as reclaimable on demand",
                        ar: "ملفات كاش مؤقتة يسمح iOS بإخلائها عند الحاجة"
                    ))
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.6))
                }

                Spacer()

                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(OLEDTheme.cyanAccent.opacity(0.18))
                        .frame(width: 48, height: 48)
                    Image(systemName: "internaldrive.fill")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(OLEDTheme.cyanAccent)
                }
            }

            // Segmented Storage Bar
            GeometryReader { geo in
                let width = max(1, geo.size.width)
                let usedW = width * displaySnap.usedFraction
                let purgeW = width * displaySnap.purgeableFraction

                HStack(spacing: 2) {
                    if usedW > 0 {
                        Rectangle()
                            .fill(Color.white.opacity(0.28))
                            .frame(width: max(4, usedW))
                    }
                    if purgeW > 0 {
                        Rectangle()
                            .fill(OLEDTheme.cyanAccent)
                            .frame(width: max(4, purgeW))
                    }
                    Rectangle()
                        .fill(OLEDTheme.emeraldAccent.opacity(0.85))
                }
                .clipShape(Capsule())
            }
            .frame(height: 10)
            .background(Color.white.opacity(0.08), in: Capsule())

            // Exact Metrics Grid
            VStack(spacing: 9) {
                metricRow(
                    dotColor: OLEDTheme.emeraldAccent,
                    title: L10n.pick("Raw Free Space", ar: "المساحة الفارغة الفعلية"),
                    value: ByteSizeFormatter.formatGigabytes(displaySnap.rawFreeBytes)
                )
                metricRow(
                    dotColor: OLEDTheme.cyanAccent,
                    title: L10n.pick("Estimated Purgeable", ar: "الكاش القابل للتنظيف"),
                    value: ByteSizeFormatter.formatGigabytes(displaySnap.estimatedPurgeableBytes)
                )
                metricRow(
                    dotColor: OLEDTheme.violetAccent,
                    title: L10n.pick("Available (Free + Purgeable)", ar: "المتاح (فارغ + كاش)"),
                    value: ByteSizeFormatter.formatGigabytes(displaySnap.availableForImportantUsageBytes)
                )
                Divider().background(Color.white.opacity(0.08))
                metricRow(
                    dotColor: Color.white.opacity(0.35),
                    title: L10n.pick("Total Device Capacity", ar: "السعة الإجمالية للجهاز"),
                    value: ByteSizeFormatter.formatGigabytes(displaySnap.totalCapacityBytes)
                )
            }
        }
        .padding(16)
        .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(OLEDTheme.hairline, lineWidth: 1)
        )
    }

    private func metricRow(dotColor: Color, title: String, value: String) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(dotColor)
                .frame(width: 8, height: 8)
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(.white.opacity(0.75))
            Spacer()
            Text(value)
                .font(.subheadline.weight(.bold).monospacedDigit())
                .foregroundStyle(.white)
        }
    }

    // MARK: - Active Progress Card

    private func activeCleanProgressCard(_ p: CacheCleanProgress) -> some View {
        let passFraction = min(1.0, Double(p.currentPass) / Double(max(1, p.maxPasses)))
        return VStack(alignment: .leading, spacing: 11) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.pick(
                        "Pass \(L10n.num(p.currentPass)) of \(L10n.num(p.maxPasses))",
                        ar: "التمريرة \(L10n.num(p.currentPass)) من \(L10n.num(p.maxPasses))"
                    ))
                        .font(.headline.weight(.bold).monospacedDigit())
                        .foregroundStyle(.white)
                    Text(p.phase.label)
                        .font(.caption)
                        .foregroundStyle(OLEDTheme.cyanAccent)
                }
                Spacer()
                ProgressView()
                    .tint(OLEDTheme.cyanAccent)
            }

            ProgressView(value: passFraction)
                .tint(OLEDTheme.cyanAccent)

            HStack {
                Text(L10n.pick(
                    "Current Raw Free: \(ByteSizeFormatter.formatGigabytes(p.currentSnapshot.rawFreeBytes))",
                    ar: "المساحة الفارغة الآن: \(ByteSizeFormatter.formatGigabytes(p.currentSnapshot.rawFreeBytes))"
                ))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.7))
                Spacer()
                if p.allocatedInPassBytes > 0 {
                    Text(L10n.pick(
                        "Pressure: \(ByteSizeFormatter.formatGigabytes(p.allocatedInPassBytes))",
                        ar: "الحجز المؤقت: \(ByteSizeFormatter.formatGigabytes(p.allocatedInPassBytes))"
                    ))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.55))
                }
            }
        }
        .padding(16)
        .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(OLEDTheme.cyanAccent.opacity(0.42), lineWidth: 1)
        )
    }

    // MARK: - Honest Before / After Results Card

    private func resultsSummaryCard(_ result: CacheCleanSummary) -> some View {
        let reclaimed = result.netRawFreeReclaimedBytes
        let meaningfulGain = reclaimed >= CacheCleanerService.minimumUsefulGainBytes

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: result.wasCancelled ? "stop.circle.fill" : (meaningfulGain ? "checkmark.seal.fill" : "info.circle.fill"))
                    .font(.title3)
                    .foregroundStyle(result.wasCancelled ? OLEDTheme.amberAccent : (meaningfulGain ? OLEDTheme.emeraldAccent : OLEDTheme.cyanAccent))

                VStack(alignment: .leading, spacing: 2) {
                    Text(
                        result.wasCancelled
                            ? L10n.pick("Cleanup Cancelled (All Temp Files Removed)", ar: "تم إلغاء التنظيف (وحذف جميع الملفات المؤقتة)")
                            : (meaningfulGain
                                ? L10n.pick("Purgeable Cache Reclaimed!", ar: "تم تحرير الكاش المؤقت!")
                                : L10n.pick("Cache Check Complete", ar: "اكتمل فحص الكاش"))
                    )
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)

                    Text(
                        meaningfulGain
                            ? L10n.pick(
                                "Raw free space increased by \(ByteSizeFormatter.format(reclaimed)) across \(L10n.countPasses(result.passes.count)).",
                                ar: "زادت المساحة الفارغة بمقدار \(ByteSizeFormatter.format(reclaimed)) خلال \(L10n.countPasses(result.passes.count))."
                            )
                            : L10n.pick(
                                "iOS did not release significant additional purgeable cache right now (system caches are already lean or held by active apps).",
                                ar: "لم يُحرّر iOS كاشاً إضافياً كبيراً الآن (الكاش منخفض مسبقاً أو تستخدمه تطبيقات مفتوحة)."
                            )
                    )
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.68))
                    .fixedSize(horizontal: false, vertical: true)
                }
            }

            Divider().background(Color.white.opacity(0.08))

            HStack(spacing: 10) {
                beforeAfterBox(
                    label: L10n.pick("BEFORE RAW FREE", ar: "المساحة الفارغة قبل"),
                    value: ByteSizeFormatter.formatGigabytes(result.before.rawFreeBytes),
                    accent: .white.opacity(0.85)
                )
                Image(systemName: "arrow.forward")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white.opacity(0.4))
                beforeAfterBox(
                    label: L10n.pick("AFTER RAW FREE", ar: "المساحة الفارغة بعد"),
                    value: ByteSizeFormatter.formatGigabytes(result.after.rawFreeBytes),
                    accent: meaningfulGain ? OLEDTheme.emeraldAccent : .white
                )
            }

            HStack {
                Text(L10n.pick("Raw Free Gained", ar: "المساحة الفارغة المُكتسبة"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.7))
                Spacer()
                Text(L10n.ltr("+\(ByteSizeFormatter.format(reclaimed))"))
                    .font(.subheadline.weight(.heavy).monospacedDigit())
                    .foregroundStyle(meaningfulGain ? OLEDTheme.emeraldAccent : .white.opacity(0.75))
            }

            HStack {
                Text(L10n.pick("Remaining Purgeable", ar: "الكاش المتبقي"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.7))
                Spacer()
                Text(ByteSizeFormatter.formatGigabytes(result.after.estimatedPurgeableBytes))
                    .font(.caption.weight(.bold).monospacedDigit())
                    .foregroundStyle(OLEDTheme.cyanAccent)
            }
        }
        .padding(16)
        .background(
            meaningfulGain ? Color(red: 0.07, green: 0.12, blue: 0.10) : OLEDTheme.cardSurface,
            in: RoundedRectangle(cornerRadius: 20, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(
                    (meaningfulGain ? OLEDTheme.emeraldAccent : OLEDTheme.hairline).opacity(0.45),
                    lineWidth: 1
                )
        )
    }

    private func beforeAfterBox(label: String, value: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.system(size: 9, weight: .bold))
                .tracking(L10n.isArabic ? 0 : 0.6)
                .foregroundStyle(.white.opacity(0.45))
            Text(value)
                .font(.headline.weight(.bold).monospacedDigit())
                .foregroundStyle(accent)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - Action Button

    private var actionButtonSection: some View {
        Group {
            if isCleaning {
                Button(role: .destructive) {
                    HapticsManager.shared.buttonTap()
                    activeTask?.cancel()
                } label: {
                    Label(L10n.pick("Cancel & Delete Scratch Files", ar: "إلغاء وحذف الملفات المؤقتة"), systemImage: "stop.fill")
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(OLEDTheme.coralAccent, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .buttonStyle(.plain)
            } else {
                Button {
                    startCleanup()
                } label: {
                    Label(L10n.pick("Clean Purgeable Cache", ar: "تنظيف الكاش المؤقت"), systemImage: "sparkles")
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(
                            LinearGradient(
                                colors: [OLEDTheme.cyanAccent, OLEDTheme.emeraldAccent],
                                startPoint: .leading,
                                endPoint: .trailing
                            ),
                            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                        )
                }
                .buttonStyle(CardPressStyle())
                .disabled(snapshot.rawFreeBytes <= CacheCleanerService.minimumRequiredRawFreeToStartBytes)
            }
        }
    }

    // MARK: - Safety Invariants Explanation

    private var safetyDetailsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(L10n.pick("Built-In APFS Safety Guarantees", ar: "ضمانات الأمان المدمجة"), systemImage: "shield.checkered")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(.white)

            safetyRow(
                icon: "gauge.with.dots.needle.bottom.50percent",
                text: L10n.pick(
                    "Strict 150 MB raw-free floor — stops immediately before your device ever runs out of space.",
                    ar: "حد أمان صارم عند 150 MB فارغة — يتوقف فوراً قبل أن تمتلئ ذاكرة الجهاز."
                )
            )
            safetyRow(
                icon: "bolt.shield.fill",
                text: L10n.pick(
                    "Uses APFS F_PREALLOCATE first (minimal flash wear), deleting all temporary files immediately after every pass.",
                    ar: "يستخدم حجز APFS السريع أولاً لتقليل استهلاك الذاكرة، مع حذف كل الملفات المؤقتة فوراً بعد كل تمريرة."
                )
            )
            safetyRow(
                icon: "icloud.slash.fill",
                text: L10n.pick(
                    "Isolated scratch folder excluded from iCloud Backup and swept automatically on every app launch.",
                    ar: "مجلد مؤقت معزول ومستبعد من النسخ الاحتياطي لـ iCloud ويُنظَّف تلقائياً عند كل فتح للتطبيق."
                )
            )
        }
        .padding(16)
        .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(OLEDTheme.hairline, lineWidth: 1)
        )
    }

    private func safetyRow(icon: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.caption.weight(.bold))
                .foregroundStyle(OLEDTheme.cyanAccent)
                .frame(width: 18)
                .padding(.top, 2)
            Text(text)
                .font(.caption)
                .foregroundStyle(.white.opacity(0.66))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Actions

    private func refreshSnapshot() {
        snapshot = CacheCleanerService.readStorageSnapshot()
    }

    private func startCleanup() {
        guard !isCleaning else { return }
        HapticsManager.shared.buttonTap()
        isCleaning = true
        summary = nil
        progress = nil

        activeTask = Task { @MainActor in
            let result = await CacheCleanerService.runMultiPassCleanup { update in
                Task { @MainActor in
                    progress = update
                }
            }
            snapshot = result.after
            summary = result
            progress = nil
            isCleaning = false
            activeTask = nil

            if !result.wasCancelled && result.netRawFreeReclaimedBytes >= CacheCleanerService.minimumUsefulGainBytes {
                HapticsManager.shared.celebrationSequence()
            } else {
                HapticsManager.shared.buttonTap()
            }
        }
    }
}
