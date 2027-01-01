import Photos
import SwiftUI
import UIKit

private enum StaticVideoTabFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case musicOrCover
    case slidesOrLecture

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return L10n.pick("All Static", ar: "الكل")
        case .musicOrCover: return L10n.pick("Music / Cover", ar: "موسيقى / أغلفة")
        case .slidesOrLecture: return L10n.pick("Slides / Lectures", ar: "شرائح / محاضرات")
        }
    }
}

/// RADAR 2: **Static-Background Long Video Radar**.
/// Instant-decision review UI displaying 3-Frame Filmstrips (`Start • Mid • End`), stillness %,
/// duration, and file size sorted Largest File First — tap any row for full video + audio preview.
/// NEVER auto-deletes: only **Keep Safe** or **Queue to Trash (Manual)**.
@MainActor
struct StaticVideoRadarView: View {
    let libraryStore: PhotoLibraryStore

    @EnvironmentObject private var languageManager: AppLanguageManager

    @State private var yearFilter: RadarYearFilter = .allYears
    @State private var minDuration: StaticVideoMinDuration = .min1
    @State private var includeCloudVideos: Bool = false
    @State private var scopeVideoCount: Int = 0

    @State private var isScanning = false
    @State private var hasResults = false
    @State private var wasStoppedEarly = false
    @State private var scanProgress = StaticVideoScanProgress(
        scanned: 0,
        total: 0,
        foundCount: 0,
        foundBytes: 0,
        skippedCloudCount: 0,
        phaseTitle: "",
        isCoolingDown: false
    )
    @State private var allItems: [StaticVideoCandidate] = []
    @State private var selectedTab: StaticVideoTabFilter = .all
    @State private var selectedIDs: Set<String> = []
    @State private var skippedCloudCount: Int = 0

    @State private var scanTask: Task<Void, Never>?
    @State private var activeScanID = UUID()
    @State private var activeStopToken: RadarStopToken?
    @State private var previewContext: RadarPreviewContext?
    @State private var showTrashSheet = false
    @State private var showProtectedSheet = false
    @State private var errorMessage: String?

    private var filteredItems: [StaticVideoCandidate] {
        switch selectedTab {
        case .all:
            return allItems
        case .musicOrCover:
            return allItems.filter { $0.kind == .musicOrCover }
        case .slidesOrLecture:
            return allItems.filter { $0.kind == .slidesOrLecture }
        }
    }

    private var musicCount: Int { allItems.filter { $0.kind == .musicOrCover }.count }
    private var slidesCount: Int { allItems.filter { $0.kind == .slidesOrLecture }.count }

    private var totalFoundBytes: Int64 {
        allItems.reduce(0) { $0 + max(0, $1.fileSizeBytes) }
    }

    private var selectedVisibleItems: [StaticVideoCandidate] {
        filteredItems.filter { selectedIDs.contains($0.id) }
    }

    private var selectedVisibleBytes: Int64 {
        selectedVisibleItems.reduce(0) { $0 + max(0, $1.fileSizeBytes) }
    }

    var body: some View {
        let _ = languageManager.language
        ZStack {
            OLEDTheme.canvas.ignoresSafeArea()

            if isScanning && allItems.isEmpty {
                scanningFullScreenView
            } else if hasResults || (isScanning && !allItems.isEmpty) {
                resultsView
            } else {
                setupView
            }
        }
        .navigationTitle(L10n.t("Static-Background Video Radar"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Color.black, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if hasResults && !isScanning {
                    Button {
                        HapticsManager.shared.buttonTap()
                        resetToSetup()
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.85))
                    }
                    .accessibilityLabel(L10n.pick("Adjust Scan Filters", ar: "تعديل فلاتر الفحص"))
                }

                Button {
                    HapticsManager.shared.buttonTap()
                    showTrashSheet = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "trash.fill")
                            .font(.caption2.weight(.bold))
                        Text(L10n.num(libraryStore.trashCount))
                            .font(.caption.weight(.bold).monospacedDigit())
                    }
                    .foregroundStyle(libraryStore.trashCount > 0 ? .white : .white.opacity(0.60))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        libraryStore.trashCount > 0 ? OLEDTheme.coralAccent : OLEDTheme.elevatedSurface,
                        in: Capsule()
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .onAppear { updateScopePreview() }
        .onChange(of: yearFilter) { _, _ in updateScopePreview() }
        .onChange(of: minDuration) { _, _ in updateScopePreview() }
        .onDisappear {
            activeScanID = UUID()
            scanTask?.cancel()
            scanTask = nil
        }
        .sheet(item: $previewContext) { ctx in
            RadarAssetPreviewSheet(
                context: ctx,
                libraryStore: libraryStore,
                onKeepSafe: { assetID in
                    keepSafeAssets([assetID])
                },
                onQueueToTrash: { assetID in
                    queueAssetsToManualTrash([assetID])
                }
            )
            .applyAppLanguage()
        }
        .sheet(isPresented: $showTrashSheet) {
            TrashReviewSheet(libraryStore: libraryStore)
                .applyAppLanguage()
        }
        .sheet(isPresented: $showProtectedSheet) {
            ProtectedItemsSheet(libraryStore: libraryStore)
                .applyAppLanguage()
        }
        .alert(
            L10n.pick("Scan Error", ar: "خطأ في الفحص"),
            isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
        ) {
            Button(L10n.t("OK"), role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? L10n.pick("Something went wrong.", ar: "حدث خطأ ما."))
        }
    }

    // MARK: - Phase 1: Setup

    private var setupView: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 18) {
                // Hero card
                HStack(spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(OLEDTheme.violetAccent.opacity(0.18))
                            .frame(width: 50, height: 50)
                        Image(systemName: "film.stack.fill")
                            .font(.title3.weight(.bold))
                            .foregroundStyle(OLEDTheme.violetAccent)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.t("Static-Background Video Radar"))
                            .font(.headline.weight(.bold))
                            .foregroundStyle(.white)
                        Text(L10n.pick(
                            "Catches long music/lyric album-cover videos and static lecture recordings hogging gigabytes by sampling 6 instant keyframes across the timeline.",
                            ar: "يكتشف فيديوهات الأغاني ذات الصورة الثابتة وتسجيلات المحاضرات الطويلة التي تستهلك الجيجابايتات بفحص 6 لقطات سريعة عبر المقطع."
                        ))
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.64))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(OLEDTheme.violetAccent.opacity(0.30), lineWidth: 1)
                )

                // Year-Range Sniper + Min Duration chips
                VStack(alignment: .leading, spacing: 14) {
                    RadarYearFilterBar(selection: $yearFilter, accent: OLEDTheme.violetAccent)

                    Divider().background(Color.white.opacity(0.08))

                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Label(L10n.pick("Minimum Video Length", ar: "أقل مدة للفيديو"), systemImage: "timer")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.white.opacity(0.68))
                            Spacer()
                            Text(L10n.pick("\(L10n.num(scopeVideoCount)) matching videos", ar: "\(L10n.num(scopeVideoCount)) فيديو مطابق"))
                                .font(.caption.weight(.bold).monospacedDigit())
                                .foregroundStyle(OLEDTheme.violetAccent)
                        }

                        HStack(spacing: 8) {
                            ForEach(StaticVideoMinDuration.allCases) { option in
                                let isSelected = minDuration == option
                                Button {
                                    HapticsManager.shared.buttonTap()
                                    minDuration = option
                                } label: {
                                    Text(option.chipTitle)
                                        .font(.caption.weight(.bold).monospacedDigit())
                                        .foregroundStyle(isSelected ? .black : .white.opacity(0.84))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 9)
                                        .background(
                                            isSelected ? OLEDTheme.violetAccent : OLEDTheme.elevatedSurface,
                                            in: Capsule()
                                        )
                                        .overlay(
                                            Capsule().strokeBorder(isSelected ? Color.clear : OLEDTheme.hairline, lineWidth: 1)
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .padding(14)
                .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))

                // Zero-iCloud-Storm toggle + Safety Lock
                VStack(alignment: .leading, spacing: 12) {
                    Toggle(isOn: $includeCloudVideos) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.pick("Include iCloud Videos", ar: "تضمين فيديوهات iCloud"))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                            Text(L10n.pick(
                                "Off by default so local videos scan in seconds without triggering gigabytes of iCloud downloads.",
                                ar: "متوقف افتراضياً لفحص الفيديوهات المحلية في ثوانٍ دون استهلاك تنزيلات iCloud."
                            ))
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.55))
                        }
                    }
                    .tint(OLEDTheme.violetAccent)

                    Divider().background(Color.white.opacity(0.08))

                    HStack(spacing: 10) {
                        Image(systemName: "lock.shield.fill")
                            .foregroundStyle(OLEDTheme.emeraldAccent)
                        Text(L10n.pick(
                            "Favorites & \(L10n.num(libraryStore.protectedAssetIDs.count)) Keep Safe items are automatically excluded.",
                            ar: "يتم استبعاد المفضلة و\(L10n.num(libraryStore.protectedAssetIDs.count)) عنصر محمي تلقائياً."
                        ))
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.62))
                        Spacer()
                        if !libraryStore.protectedAssetIDs.isEmpty {
                            Button(L10n.pick("Manage", ar: "إدارة")) {
                                HapticsManager.shared.buttonTap()
                                showProtectedSheet = true
                            }
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(OLEDTheme.emeraldAccent)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(OLEDTheme.emeraldAccent.opacity(0.16), in: Capsule())
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(14)
                .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))

                Button {
                    startScan()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "waveform.and.magnifyingglass")
                            .font(.body.weight(.bold))
                        Text(L10n.pick("Scan \(L10n.num(scopeVideoCount)) Long Videos", ar: "فحص \(L10n.num(scopeVideoCount)) فيديو طويل"))
                            .font(.headline.weight(.bold).monospacedDigit())
                    }
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                    .background(
                        scopeVideoCount > 0 ? OLEDTheme.violetAccent : Color.white.opacity(0.25),
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                    )
                }
                .buttonStyle(.plain)
                .disabled(scopeVideoCount == 0)
            }
            .padding(16)
            .padding(.bottom, 24)
        }
    }

    // MARK: - Phase 2: Initial Scanning

    private var scanningFullScreenView: some View {
        VStack(spacing: 20) {
            Spacer()

            ZStack {
                Circle()
                    .fill(OLEDTheme.violetAccent.opacity(0.16))
                    .frame(width: 84, height: 84)
                ProgressView()
                    .controlSize(.large)
                    .tint(OLEDTheme.violetAccent)
            }

            VStack(spacing: 6) {
                Text(
                    scanProgress.isCoolingDown
                        ? L10n.pick("Cooling Down Briefly…", ar: "تبريد سريع للجهاز…")
                        : L10n.pick("Analyzing Video Timelines…", ar: "جارٍ تحليل الفيديوهات…")
                )
                    .font(.headline.weight(.bold))
                    .foregroundStyle(.white)
                Text(L10n.pick(
                    "Scanned \(L10n.num(scanProgress.scanned)) of \(L10n.num(scanProgress.total)) • Found \(L10n.num(scanProgress.foundCount))",
                    ar: "تم فحص \(L10n.num(scanProgress.scanned)) من \(L10n.num(scanProgress.total)) • عُثر على \(L10n.num(scanProgress.foundCount))"
                ))
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.70))
                if scanProgress.skippedCloudCount > 0 {
                    Text(L10n.pick(
                        "\(L10n.num(scanProgress.skippedCloudCount)) iCloud videos skipped (local-only)",
                        ar: "تم تخطي \(L10n.num(scanProgress.skippedCloudCount)) فيديو في iCloud (محلي فقط)"
                    ))
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.48))
                }
            }

            ProgressView(value: scanProgress.fraction)
                .tint(scanProgress.isCoolingDown ? OLEDTheme.amberAccent : OLEDTheme.violetAccent)
                .padding(.horizontal, 40)

            Button {
                cancelScanCompletely()
            } label: {
                Text(L10n.pick("Cancel Scan", ar: "إلغاء الفحص"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(OLEDTheme.coralAccent)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 11)
                    .background(OLEDTheme.coralAccent.opacity(0.16), in: Capsule())
            }
            .buttonStyle(.plain)

            Spacer()
        }
        .padding(24)
    }

    // MARK: - Phase 3: Filmstrip Instant-Decision Review

    private var resultsView: some View {
        Group {
            if !isScanning && allItems.isEmpty {
                VStack(spacing: 18) {
                    ContentUnavailableView(
                        L10n.pick("No Static Long Videos Found", ar: "لم يُعثر على فيديوهات بخلفية ثابتة"),
                        systemImage: "checkmark.seal.fill",
                        description: Text(L10n.pick(
                            "No static music/cover videos or static slide recordings (\(minDuration.chipTitle)) matched in \(yearFilter.chipTitle).",
                            ar: "لا توجد فيديوهات أغاني بصورة ثابتة أو تسجيلات شرائح (\(minDuration.chipTitle)) في \(yearFilter.chipTitle)."
                        ))
                    )
                    .foregroundStyle(.white)

                    if skippedCloudCount > 0 && !includeCloudVideos {
                        Text(L10n.pick(
                            "\(L10n.num(skippedCloudCount)) iCloud videos skipped • Turn on iCloud scan if needed",
                            ar: "تم تخطي \(L10n.num(skippedCloudCount)) فيديو في iCloud • فعّل فحص iCloud عند الحاجة"
                        ))
                            .font(.caption)
                            .foregroundStyle(OLEDTheme.amberAccent)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 28)
                    }

                    Button {
                        HapticsManager.shared.buttonTap()
                        resetToSetup()
                    } label: {
                        Text(L10n.pick("Adjust Filters", ar: "تعديل الفلاتر"))
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 22)
                            .padding(.vertical, 12)
                            .background(Color.white, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            } else {
                ScrollView(showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        if isScanning {
                            liveStreamingBanner
                        } else {
                            resultsHeaderCard
                        }

                        filterTabBar

                        if filteredItems.isEmpty {
                            Text(L10n.pick("No videos in this category.", ar: "لا توجد فيديوهات في هذا التصنيف."))
                                .font(.subheadline)
                                .foregroundStyle(.white.opacity(0.55))
                                .frame(maxWidth: .infinity, alignment: .center)
                                .padding(.vertical, 32)
                        } else {
                            ForEach(filteredItems) { item in
                                staticVideoRow(item)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    .padding(.bottom, 24)
                }
                .safeAreaInset(edge: .bottom) {
                    if !filteredItems.isEmpty {
                        bottomDecisionBar
                    }
                }
            }
        }
    }

    private var liveStreamingBanner: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                    .tint(scanProgress.isCoolingDown ? OLEDTheme.amberAccent : OLEDTheme.violetAccent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(
                        scanProgress.isCoolingDown
                            ? L10n.pick("Cooling down iPhone…", ar: "جارٍ تبريد الآيفون…")
                            : L10n.pick(
                                "Scanned \(L10n.num(scanProgress.scanned)) of \(L10n.num(scanProgress.total)) videos",
                                ar: "تم فحص \(L10n.num(scanProgress.scanned)) من \(L10n.num(scanProgress.total)) فيديو"
                            )
                    )
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .foregroundStyle(.white)
                    Text(L10n.pick(
                        "Found \(L10n.num(scanProgress.foundCount)) static • \(ByteSizeFormatter.format(scanProgress.foundBytes))",
                        ar: "عُثر على \(L10n.num(scanProgress.foundCount)) ثابت • \(ByteSizeFormatter.format(scanProgress.foundBytes))"
                    ))
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(OLEDTheme.violetAccent)
                }
                Spacer()
                Button {
                    stopAndReviewNow()
                } label: {
                    Text(L10n.pick("Stop & Review", ar: "إيقاف ومراجعة"))
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(OLEDTheme.amberAccent, in: Capsule())
                }
                .buttonStyle(.plain)
            }

            ProgressView(value: scanProgress.fraction)
                .tint(scanProgress.isCoolingDown ? OLEDTheme.amberAccent : OLEDTheme.violetAccent)
        }
        .padding(14)
        .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(OLEDTheme.violetAccent.opacity(0.35), lineWidth: 1)
        )
    }

    private var resultsHeaderCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.pick(
                        "\(L10n.num(allItems.count)) Static Videos • \(ByteSizeFormatter.format(totalFoundBytes))",
                        ar: "\(L10n.num(allItems.count)) فيديو بخلفية ثابتة • \(ByteSizeFormatter.format(totalFoundBytes))"
                    ))
                        .font(.headline.weight(.bold).monospacedDigit())
                        .foregroundStyle(.white)
                    Text(wasStoppedEarly
                         ? L10n.pick(
                            "Stopped early • Sorted Largest File First. Tap any filmstrip to play.",
                            ar: "توقف مبكر • مرتبة حسب الأكبر حجماً. اضغط الشريط للتشغيل."
                         )
                         : L10n.pick(
                            "Sorted Largest File First • Tap any filmstrip to play with audio.",
                            ar: "مرتبة حسب الأكبر حجماً • اضغط أي شريط للتشغيل مع الصوت."
                         ))
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.60))
                }
                Spacer()
                let visIDs = Set(filteredItems.map(\.id))
                let allSelected = !visIDs.isEmpty && visIDs.isSubset(of: selectedIDs)
                Button(allSelected ? L10n.pick("Clear", ar: "إلغاء") : L10n.t("Select All")) {
                    HapticsManager.shared.buttonTap()
                    if allSelected {
                        selectedIDs.subtract(visIDs)
                    } else {
                        selectedIDs.formUnion(visIDs)
                    }
                }
                .font(.caption.weight(.bold))
                .foregroundStyle(OLEDTheme.cyanAccent)
                .buttonStyle(.plain)
            }

            if skippedCloudCount > 0 && !includeCloudVideos {
                Text(L10n.pick(
                    "\(L10n.num(skippedCloudCount)) iCloud videos skipped • Turn on iCloud scan if needed",
                    ar: "تم تخطي \(L10n.num(skippedCloudCount)) فيديو في iCloud • فعّل فحص iCloud عند الحاجة"
                ))
                    .font(.caption2)
                    .foregroundStyle(OLEDTheme.amberAccent.opacity(0.92))
            }
        }
        .padding(14)
        .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))
    }

    private var filterTabBar: some View {
        HStack(spacing: 8) {
            ForEach(StaticVideoTabFilter.allCases) { tab in
                let isSelected = selectedTab == tab
                let count: Int = {
                    switch tab {
                    case .all: return allItems.count
                    case .musicOrCover: return musicCount
                    case .slidesOrLecture: return slidesCount
                    }
                }()
                Button {
                    HapticsManager.shared.buttonTap()
                    selectedTab = tab
                } label: {
                    Text("\(tab.title) (\(L10n.num(count)))")
                        .font(.caption.weight(.bold).monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .foregroundStyle(isSelected ? .black : .white.opacity(0.84))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .padding(.horizontal, 6)
                        .background(isSelected ? Color.white : OLEDTheme.cardSurface, in: Capsule())
                        .overlay(Capsule().strokeBorder(isSelected ? Color.clear : OLEDTheme.hairline, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func staticVideoRow(_ item: StaticVideoCandidate) -> some View {
        let isSelected = selectedIDs.contains(item.id)
        let accent = Color(hex: item.kind.accentHex)

        return VStack(alignment: .leading, spacing: 10) {
            // Top bar: Checkbox + Category + Telemetry + Quick Keep Safe
            HStack(spacing: 10) {
                Button {
                    toggleSelection(item.id)
                } label: {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isSelected ? OLEDTheme.coralAccent : .white.opacity(0.35))
                }
                .buttonStyle(.plain)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Label(item.kind.title, systemImage: item.kind.systemImage)
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(accent)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(accent.opacity(0.16), in: Capsule())

                        if let date = item.creationDate {
                            Text(L10n.formatDate(date, dateStyle: .medium, timeStyle: .none))
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.48))
                        }
                    }

                    Text(item.summaryTelemetryLine)
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.86)
                }

                Spacer(minLength: 4)

                Button {
                    keepSafeAssets([item.id])
                } label: {
                    Image(systemName: "lock.shield.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(OLEDTheme.emeraldAccent)
                        .padding(8)
                        .background(OLEDTheme.emeraldAccent.opacity(0.16), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.pick("Keep video safe", ar: "حماية الفيديو"))

                Button {
                    queueAssetsToManualTrash([item.id])
                } label: {
                    Image(systemName: "trash.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(OLEDTheme.coralAccent)
                        .padding(8)
                        .background(OLEDTheme.coralAccent.opacity(0.16), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.pick("Queue video to Trash", ar: "نقل الفيديو للسلة"))
            }

            // 3-Frame Filmstrip (Start • Mid • End) — strictly LTR timeline progression!
            Button {
                openVideoPreview(item)
            } label: {
                ZStack {
                    HStack(spacing: 5) {
                        FilmstripFrameCell(jpegData: item.startFrameJPEG, label: L10n.pick("Start", ar: "البداية"))
                        FilmstripFrameCell(jpegData: item.midFrameJPEG, label: L10n.pick("Mid", ar: "المنتصف"))
                        FilmstripFrameCell(jpegData: item.endFrameJPEG, label: L10n.pick("End", ar: "النهاية"))
                    }
                    .environment(\.layoutDirection, .leftToRight)

                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 32))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, Color.black.opacity(0.65))
                        .shadow(color: .black.opacity(0.6), radius: 6, y: 2)
                }
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .background(
            isSelected ? OLEDTheme.coralAccent.opacity(0.10) : OLEDTheme.cardSurface,
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(isSelected ? OLEDTheme.coralAccent.opacity(0.55) : OLEDTheme.hairline, lineWidth: 1)
        )
    }

    private var bottomDecisionBar: some View {
        let count = selectedVisibleItems.count
        return VStack(spacing: 8) {
            HStack(spacing: 10) {
                Button {
                    keepSafeAssets(selectedVisibleItems.map(\.id))
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "lock.shield.fill")
                            .font(.caption.weight(.bold))
                        Text(
                            count > 0
                                ? L10n.pick("Keep Safe (\(L10n.num(count)))", ar: "حماية (\(L10n.num(count)))")
                                : L10n.t("Keep Safe")
                        )
                            .font(.subheadline.weight(.bold).monospacedDigit())
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .foregroundStyle(count > 0 ? .black : .white.opacity(0.42))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(
                        count > 0 ? OLEDTheme.emeraldAccent : OLEDTheme.elevatedSurface,
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                    )
                }
                .buttonStyle(.plain)
                .disabled(count == 0)

                Button {
                    queueAssetsToManualTrash(selectedVisibleItems.map(\.id))
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "trash.fill")
                            .font(.caption.weight(.bold))
                        Text(queueLabel(count: count, bytes: selectedVisibleBytes))
                            .font(.subheadline.weight(.bold).monospacedDigit())
                            .lineLimit(1)
                            .minimumScaleFactor(0.78)
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(
                        count > 0 ? OLEDTheme.coralAccent : OLEDTheme.coralAccent.opacity(0.32),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                    )
                }
                .buttonStyle(.plain)
                .disabled(count == 0)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 10)
        .background(Color.black.opacity(0.92).background(.ultraThinMaterial).ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) { Rectangle().fill(OLEDTheme.hairline).frame(height: 0.75) }
    }

    private func queueLabel(count: Int, bytes: Int64) -> String {
        guard count > 0 else { return L10n.pick("Queue to Trash", ar: "نقل للسلة") }
        if bytes > 0 {
            return L10n.pick(
                "Trash \(L10n.num(count)) • \(ByteSizeFormatter.format(bytes))",
                ar: "سلة (\(L10n.num(count))) • \(ByteSizeFormatter.format(bytes))"
            )
        }
        return L10n.pick("Trash \(L10n.num(count))", ar: "نقل للسلة (\(L10n.num(count)))")
    }

    // MARK: - Actions

    private func updateScopePreview() {
        scopeVideoCount = StaticVideoRadarService.previewScopeCount(
            yearFilter: yearFilter,
            minDuration: minDuration
        )
    }

    private func startScan() {
        HapticsManager.shared.buttonTap()
        let filter = yearFilter
        let minDur = minDuration
        let includeCloud = includeCloudVideos
        let excluded = libraryStore.radarExcludedAssetIDsSnapshot()
        let knownRecs = libraryStore.screenRecordingIDsSnapshot()
        let cachedSizes = libraryStore.allCachedFileSizesSnapshot()

        let token = RadarStopToken()
        activeStopToken = token
        let scanID = UUID()
        activeScanID = scanID

        isScanning = true
        hasResults = false
        wasStoppedEarly = false
        allItems = []
        selectedIDs = []
        selectedTab = .all
        skippedCloudCount = 0
        scanProgress = StaticVideoScanProgress(
            scanned: 0,
            total: max(1, scopeVideoCount),
            foundCount: 0,
            foundBytes: 0,
            skippedCloudCount: 0,
            phaseTitle: L10n.pick("Starting Static Video Radar…", ar: "جارٍ بدء رادار الفيديوهات الثابتة…"),
            isCoolingDown: false
        )

        scanTask?.cancel()
        scanTask = Task {
            do {
                let result = try await StaticVideoRadarService.scan(
                    yearFilter: filter,
                    minDuration: minDur,
                    includeCloudVideos: includeCloud,
                    excludedAssetIDs: excluded,
                    knownScreenRecordingIDs: knownRecs,
                    cachedFileSizes: cachedSizes,
                    stopToken: token,
                    onProgress: { progress in
                        Task { @MainActor in
                            guard activeScanID == scanID else { return }
                            scanProgress = progress
                            skippedCloudCount = progress.skippedCloudCount
                        }
                    },
                    onPartialItems: { partial in
                        Task { @MainActor in
                            guard activeScanID == scanID else { return }
                            let activeExcluded = libraryStore.radarExcludedAssetIDsSnapshot()
                            allItems = partial.filter { !activeExcluded.contains($0.id) }
                        }
                    }
                )

                guard activeScanID == scanID else { return }

                if !result.newlyComputedSizes.isEmpty {
                    libraryStore.mergeComputedFileSizes(result.newlyComputedSizes)
                }

                let activeExcluded = libraryStore.radarExcludedAssetIDsSnapshot()
                allItems = result.items.filter { !activeExcluded.contains($0.id) }
                skippedCloudCount = result.skippedCloudCount
                wasStoppedEarly = result.wasStoppedEarly
                isScanning = false
                hasResults = true
            } catch is CancellationError {
                guard activeScanID == scanID else { return }
                isScanning = false
            } catch {
                guard activeScanID == scanID else { return }
                isScanning = false
                errorMessage = error.localizedDescription
            }
        }
    }

    private func stopAndReviewNow() {
        HapticsManager.shared.buttonTap()
        activeStopToken?.requestStop()
    }

    private func cancelScanCompletely() {
        HapticsManager.shared.buttonTap()
        activeScanID = UUID()
        scanTask?.cancel()
        scanTask = nil
        activeStopToken = nil
        isScanning = false
        hasResults = false
        allItems = []
    }

    private func resetToSetup() {
        activeScanID = UUID()
        scanTask?.cancel()
        scanTask = nil
        activeStopToken = nil
        isScanning = false
        hasResults = false
        allItems = []
        selectedIDs = []
        updateScopePreview()
    }

    private func toggleSelection(_ id: String) {
        HapticsManager.shared.buttonTap()
        if selectedIDs.contains(id) {
            selectedIDs.remove(id)
        } else {
            selectedIDs.insert(id)
        }
    }

    private func openVideoPreview(_ item: StaticVideoCandidate) {
        HapticsManager.shared.buttonTap()
        let items = filteredItems
        let idx = items.firstIndex(where: { $0.id == item.id }) ?? 0
        var badges: [String: String] = [:]
        var details: [String: String] = [:]
        for entry in items {
            badges[entry.id] = L10n.pick(
                "\(entry.kind.title) • \(entry.staticScorePercent)% static",
                ar: "\(entry.kind.title) • ثبات \(entry.staticScorePercent)%"
            )
            details[entry.id] = entry.summaryTelemetryLine
        }
        previewContext = RadarPreviewContext(
            id: item.id,
            assetIDs: items.map(\.id),
            initialIndex: idx,
            badgeByAssetID: badges,
            detailByAssetID: details
        )
    }

    private func keepSafeAssets(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        HapticsManager.shared.swipeCommitted(.keep)
        libraryStore.markAssetsProtected(ids)
        let removed = Set(ids)
        selectedIDs.subtract(removed)
        allItems.removeAll { removed.contains($0.id) }
        libraryStore.showDeletionBanner(
            L10n.pick(
                "Locked \(L10n.countVideos(ids.count)) in Keep Safe.",
                ar: "تمت حماية \(L10n.countVideos(ids.count))."
            )
        )
    }

    private func queueAssetsToManualTrash(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        HapticsManager.shared.swipeCommitted(.trash)
        // Strictly enqueue to Trash Queue -> Manual tab (NEVER auto-deletes!)
        libraryStore.queueAssetsForTrash(ids)
        let removed = Set(ids)
        selectedIDs.subtract(removed)
        allItems.removeAll { removed.contains($0.id) }
        libraryStore.showDeletionBanner(
            L10n.pick(
                "Queued \(L10n.countVideos(ids.count)) to Trash (Manual).",
                ar: "تمت إضافة \(L10n.countVideos(ids.count)) إلى سلة المحذوفات."
            )
        )
    }
}

// MARK: - Compact 3-Frame Filmstrip Cell

private struct FilmstripFrameCell: View {
    let jpegData: Data?
    let label: String

    @State private var decodedImage: UIImage?

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Color(red: 0.12, green: 0.12, blue: 0.15)
            if let decodedImage {
                Image(uiImage: decodedImage)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(maxWidth: .infinity, minHeight: 74, maxHeight: 74)
                    .clipped()
            } else {
                Image(systemName: "film")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.32))
            }

            Text(label)
                .font(.system(size: 9, weight: .bold, design: .rounded))
                .foregroundStyle(.white.opacity(0.92))
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(Color.black.opacity(0.70), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                .padding(4)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 74)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.6)
        )
        .onAppear { decodeIfNeeded() }
        .onChange(of: jpegData) { _, _ in
            decodedImage = nil
            decodeIfNeeded()
        }
    }

    private func decodeIfNeeded() {
        guard decodedImage == nil, let jpegData else { return }
        decodedImage = UIImage(data: jpegData)
    }
}
