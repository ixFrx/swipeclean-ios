import Photos
import SwiftUI

/// RADAR 1: **Study & LMS Clutter Radar**.
/// Review-first on-device detector for Madrasati, Moodle, Blackboard, white-background Q&A/notes,
/// dark-mode slides/solved problems, and study screen recordings — grouped into Duplicate-style
/// expandable Similarity Cards. NEVER auto-deletes: only **Keep Safe** or **Queue to Trash (Manual)**.
@MainActor
struct StudyClutterView: View {
    let libraryStore: PhotoLibraryStore

    @EnvironmentObject private var languageManager: AppLanguageManager

    @State private var yearFilter: RadarYearFilter = .era2020To2022
    @State private var includeCloudThumbnails: Bool = false
    @State private var scopeImageCount: Int = 0
    @State private var scopeRecordingCount: Int = 0

    @State private var isScanning = false
    @State private var hasResults = false
    @State private var wasStoppedEarly = false
    @State private var scanProgress = StudyScanProgress(
        scanned: 0,
        total: 0,
        foundCount: 0,
        foundBytes: 0,
        skippedCloudCount: 0,
        phaseTitle: "",
        isCoolingDown: false
    )
    @State private var clusters: [StudyClutterCluster] = []
    @State private var selectedCategory: StudyClutterCategory? = nil // nil = All
    @State private var selectedIDs: Set<String> = []
    @State private var expandedClusterIDs: Set<String> = []
    @State private var skippedCloudCount: Int = 0

    @State private var scanTask: Task<Void, Never>?
    @State private var activeScanID = UUID()
    @State private var activeStopToken: RadarStopToken?
    @State private var previewContext: RadarPreviewContext?
    @State private var showTrashSheet = false
    @State private var showProtectedSheet = false
    @State private var errorMessage: String?

    private var filteredClusters: [StudyClutterCluster] {
        guard let selectedCategory else { return clusters }
        return clusters.filter { $0.category == selectedCategory }
    }

    private var totalFoundItems: Int {
        clusters.reduce(0) { $0 + $1.itemCount }
    }

    private var totalFoundBytes: Int64 {
        clusters.reduce(0) { $0 + $1.totalBytes }
    }

    private var visibleItemIDs: Set<String> {
        var ids = Set<String>()
        for cluster in filteredClusters {
            for item in cluster.items { ids.insert(item.id) }
        }
        return ids
    }

    private var selectedVisibleIDs: [String] {
        var ordered: [String] = []
        for cluster in filteredClusters {
            for item in cluster.items where selectedIDs.contains(item.id) {
                ordered.append(item.id)
            }
        }
        return ordered
    }

    private var selectedVisibleBytes: Int64 {
        var sum: Int64 = 0
        for cluster in filteredClusters {
            for item in cluster.items where selectedIDs.contains(item.id) {
                sum += max(0, item.fileSizeBytes)
            }
        }
        return sum
    }

    var body: some View {
        let _ = languageManager.language
        ZStack {
            OLEDTheme.canvas.ignoresSafeArea()

            if isScanning && clusters.isEmpty {
                scanningFullScreenView
            } else if hasResults || (isScanning && !clusters.isEmpty) {
                resultsView
            } else {
                setupView
            }
        }
        .navigationTitle(L10n.t("Study & LMS Clutter Radar"))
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

    // MARK: - Phase 1: Setup & Year-Range Sniper

    private var setupView: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 18) {
                // Hero card
                HStack(spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(OLEDTheme.emeraldAccent.opacity(0.18))
                            .frame(width: 50, height: 50)
                        Image(systemName: "graduationcap.fill")
                            .font(.title3.weight(.bold))
                            .foregroundStyle(OLEDTheme.emeraldAccent)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.t("Study & LMS Clutter Radar"))
                            .font(.headline.weight(.bold))
                            .foregroundStyle(.white)
                        Text(L10n.pick(
                            "Finds Madrasati, Moodle, Blackboard, Arabic & English Q&A notes, slides, and solved-problem recordings. Review everything first—nothing auto-deletes.",
                            ar: "يكتشف لقطات مدرستي ومودل وبلاكبورد وأسئلة الاختبارات والشرائح وتسجيلات الشرح. تراجع كل شيء بنفسك ولا يُحذف شيء تلقائياً."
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
                        .strokeBorder(OLEDTheme.emeraldAccent.opacity(0.28), lineWidth: 1)
                )

                // Year-Range Sniper card
                VStack(alignment: .leading, spacing: 12) {
                    RadarYearFilterBar(selection: $yearFilter, accent: OLEDTheme.emeraldAccent)

                    Divider().background(Color.white.opacity(0.08))

                    HStack {
                        Label(L10n.countPhotos(scopeImageCount), systemImage: "photo.fill")
                        Text("•").foregroundStyle(.white.opacity(0.3))
                        Label(L10n.pick("\(L10n.num(scopeRecordingCount)) recordings", ar: "\(L10n.num(scopeRecordingCount)) تسجيل شاشة"), systemImage: "record.circle.fill")
                        Spacer()
                    }
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.75))
                }
                .padding(14)
                .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))

                // Local-first & Safety Shield options
                VStack(alignment: .leading, spacing: 12) {
                    Toggle(isOn: $includeCloudThumbnails) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.pick("Include iCloud Thumbnails", ar: "تضمين مصغّرات iCloud"))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                            Text(L10n.pick(
                                "Off by default for blazing-fast local scanning with zero iCloud download stalls.",
                                ar: "متوقف افتراضياً لفحص محلي فائق السرعة دون انتظار تنزيلات iCloud."
                            ))
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.55))
                        }
                    }
                    .tint(OLEDTheme.emeraldAccent)

                    Divider().background(Color.white.opacity(0.08))

                    HStack(spacing: 10) {
                        Image(systemName: "lock.shield.fill")
                            .foregroundStyle(OLEDTheme.emeraldAccent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.pick("Automatic Safety Lock Active", ar: "قفل الحماية التلقائي نشط"))
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.white)
                            Text(L10n.pick(
                                "Apple Photos Favorites, \(L10n.num(libraryStore.protectedAssetIDs.count)) Keep Safe items, and personal camera EXIF photos are shielded.",
                                ar: "مفضلات Apple و\(L10n.num(libraryStore.protectedAssetIDs.count)) عنصر محمي وصور الكاميرا الشخصية محمية تلقائياً."
                            ))
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.58))
                                .fixedSize(horizontal: false, vertical: true)
                        }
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

                let totalScope = scopeImageCount + scopeRecordingCount
                Button {
                    startScan()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "sparkle.magnifyingglass")
                            .font(.body.weight(.bold))
                        Text(L10n.pick(
                            "Scan \(L10n.num(totalScope)) Items (\(yearFilter.chipTitle))",
                            ar: "فحص \(L10n.num(totalScope)) عنصر (\(yearFilter.chipTitle))"
                        ))
                            .font(.headline.weight(.bold).monospacedDigit())
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                    .background(
                        totalScope > 0 ? OLEDTheme.emeraldAccent : Color.white.opacity(0.25),
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                    )
                }
                .buttonStyle(.plain)
                .disabled(totalScope == 0)
            }
            .padding(16)
            .padding(.bottom, 24)
        }
    }

    // MARK: - Phase 2: Initial Scanning Screen (Transitions Live as Soon as Matches Stream In)

    private var scanningFullScreenView: some View {
        VStack(spacing: 20) {
            Spacer()

            ZStack {
                Circle()
                    .fill(OLEDTheme.emeraldAccent.opacity(0.15))
                    .frame(width: 84, height: 84)
                ProgressView()
                    .controlSize(.large)
                    .tint(OLEDTheme.emeraldAccent)
            }

            VStack(spacing: 6) {
                Text(
                    scanProgress.isCoolingDown
                        ? L10n.pick("Cooling Down Briefly…", ar: "تبريد سريع للجهاز…")
                        : (scanProgress.phaseTitle.isEmpty
                            ? L10n.pick("Scanning Study Clutter…", ar: "جارٍ فحص ملفات الدراسة…")
                            : scanProgress.phaseTitle)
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
                        "\(L10n.num(scanProgress.skippedCloudCount)) iCloud items skipped (local-only)",
                        ar: "تم تخطي \(L10n.num(scanProgress.skippedCloudCount)) عنصر في iCloud (فحص محلي فقط)"
                    ))
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.48))
                }
            }

            ProgressView(value: scanProgress.fraction)
                .tint(scanProgress.isCoolingDown ? OLEDTheme.amberAccent : OLEDTheme.emeraldAccent)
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

    // MARK: - Phase 3: Clustered Review UI (Also Streams Incrementally While Scanning!)

    private var resultsView: some View {
        Group {
            if !isScanning && clusters.isEmpty {
                VStack(spacing: 18) {
                    ContentUnavailableView(
                        L10n.pick("No Study Clutter Found", ar: "لا توجد ملفات دراسة زائدة"),
                        systemImage: "checkmark.seal.fill",
                        description: Text(L10n.pick(
                            "No Madrasati, Moodle, quiz screenshots, notes, or study recordings matched in \(yearFilter.chipTitle).",
                            ar: "لم يُعثر على لقطات مدرستي أو مودل أو ملاحظات أو تسجيلات دراسية في \(yearFilter.chipTitle)."
                        ))
                    )
                    .foregroundStyle(.white)

                    if skippedCloudCount > 0 && !includeCloudThumbnails {
                        Text(L10n.pick(
                            "\(L10n.num(skippedCloudCount)) iCloud items were skipped. Turn on Include iCloud Thumbnails to scan them too.",
                            ar: "تم تخطي \(L10n.num(skippedCloudCount)) عنصر في iCloud. فعّل خيار مصغّرات iCloud لفحصها أيضاً."
                        ))
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.60))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 28)
                    }

                    Button {
                        HapticsManager.shared.buttonTap()
                        resetToSetup()
                    } label: {
                        Text(L10n.pick("Adjust Year Range", ar: "تعديل نطاق السنوات"))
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
                    LazyVStack(alignment: .leading, spacing: 14) {
                        if isScanning {
                            liveStreamingProgressBanner
                        } else {
                            resultsSummaryBanner
                        }

                        categoryFilterChips

                        if filteredClusters.isEmpty {
                            Text(L10n.pick("No items in this category.", ar: "لا توجد عناصر في هذا التصنيف."))
                                .font(.subheadline)
                                .foregroundStyle(.white.opacity(0.55))
                                .frame(maxWidth: .infinity, alignment: .center)
                                .padding(.vertical, 32)
                        } else {
                            ForEach(filteredClusters) { cluster in
                                studyClusterCard(cluster)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    .padding(.bottom, 24)
                }
                .safeAreaInset(edge: .bottom) {
                    if !filteredClusters.isEmpty {
                        bottomDecisionBar
                    }
                }
            }
        }
    }

    private var liveStreamingProgressBanner: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                    .tint(scanProgress.isCoolingDown ? OLEDTheme.amberAccent : OLEDTheme.emeraldAccent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(
                        scanProgress.isCoolingDown
                            ? L10n.pick("Cooling down iPhone…", ar: "جارٍ تبريد الآيفون…")
                            : L10n.pick(
                                "Scanned \(L10n.num(scanProgress.scanned)) of \(L10n.num(scanProgress.total))",
                                ar: "تم فحص \(L10n.num(scanProgress.scanned)) من \(L10n.num(scanProgress.total))"
                            )
                    )
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .foregroundStyle(.white)
                    Text(L10n.pick(
                        "Found \(L10n.countItems(scanProgress.foundCount)) • \(ByteSizeFormatter.format(scanProgress.foundBytes))",
                        ar: "عُثر على \(L10n.countItems(scanProgress.foundCount)) • \(ByteSizeFormatter.format(scanProgress.foundBytes))"
                    ))
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(OLEDTheme.emeraldAccent)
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
                .tint(scanProgress.isCoolingDown ? OLEDTheme.amberAccent : OLEDTheme.emeraldAccent)
        }
        .padding(14)
        .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(OLEDTheme.emeraldAccent.opacity(0.35), lineWidth: 1)
        )
    }

    private var resultsSummaryBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.pick(
                        "\(L10n.num(totalFoundItems)) Study Items • \(ByteSizeFormatter.format(totalFoundBytes))",
                        ar: "\(L10n.num(totalFoundItems)) ملف دراسي • \(ByteSizeFormatter.format(totalFoundBytes))"
                    ))
                        .font(.headline.weight(.bold).monospacedDigit())
                        .foregroundStyle(.white)
                    Text(wasStoppedEarly
                         ? L10n.pick(
                            "Stopped early in \(yearFilter.chipTitle) • Review clusters below.",
                            ar: "توقف مبكر في \(yearFilter.chipTitle) • راجع المجموعات أدناه."
                         )
                         : L10n.pick(
                            "\(L10n.countClusters(clusters.count)) in \(yearFilter.chipTitle) • Tap any tile to preview.",
                            ar: "\(L10n.countClusters(clusters.count)) في \(yearFilter.chipTitle) • اضغط أي صورة للمعاينة."
                         ))
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.60))
                }
                Spacer()
                let allVis = visibleItemIDs
                let allSelected = !allVis.isEmpty && allVis.isSubset(of: selectedIDs)
                Button(allSelected ? L10n.pick("Clear", ar: "إلغاء") : L10n.t("Select All")) {
                    HapticsManager.shared.buttonTap()
                    if allSelected {
                        selectedIDs.subtract(allVis)
                    } else {
                        selectedIDs.formUnion(allVis)
                    }
                }
                .font(.caption.weight(.bold))
                .foregroundStyle(OLEDTheme.cyanAccent)
                .buttonStyle(.plain)
            }

            if skippedCloudCount > 0 && !includeCloudThumbnails {
                Text(L10n.pick(
                    "\(L10n.num(skippedCloudCount)) iCloud items skipped • Turn on iCloud scan if needed",
                    ar: "تم تخطي \(L10n.num(skippedCloudCount)) عنصر في iCloud • فعّل فحص iCloud عند الحاجة"
                ))
                    .font(.caption2)
                    .foregroundStyle(OLEDTheme.amberAccent.opacity(0.9))
            }
        }
        .padding(14)
        .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))
    }

    private var categoryFilterChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                categoryChip(title: L10n.t("All"), count: totalFoundItems, accent: .white, isSelected: selectedCategory == nil) {
                    selectedCategory = nil
                }

                ForEach(StudyClutterCategory.allCases) { cat in
                    let count = clusters
                        .filter { $0.category == cat }
                        .reduce(0) { $0 + $1.itemCount }
                    if count > 0 {
                        categoryChip(
                            title: cat.shortTitle,
                            count: count,
                            accent: Color(hex: cat.accentHex),
                            isSelected: selectedCategory == cat
                        ) {
                            selectedCategory = cat
                        }
                    }
                }
            }
        }
    }

    private func categoryChip(
        title: String,
        count: Int,
        accent: Color,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            HapticsManager.shared.buttonTap()
            action()
        } label: {
            Text("\(title) (\(L10n.num(count)))")
                .font(.caption.weight(.bold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .foregroundStyle(isSelected ? .black : .white.opacity(0.84))
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(isSelected ? accent : OLEDTheme.cardSurface, in: Capsule())
                .overlay(Capsule().strokeBorder(isSelected ? Color.clear : OLEDTheme.hairline, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private func studyClusterCard(_ cluster: StudyClutterCluster) -> some View {
        let clusterIDs = Set(cluster.items.map(\.id))
        let allSelected = !clusterIDs.isEmpty && clusterIDs.isSubset(of: selectedIDs)
        let isExpanded = expandedClusterIDs.contains(cluster.id)
        let accent = Color(hex: cluster.category.accentHex)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(accent.opacity(0.18))
                        .frame(width: 34, height: 34)
                    Image(systemName: cluster.category.systemImage)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(accent)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(cluster.clusterTitle)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        Text(ByteSizeFormatter.format(cluster.totalBytes))
                            .foregroundStyle(OLEDTheme.emeraldAccent)
                        Text("•").foregroundStyle(.white.opacity(0.35))
                        Text(cluster.yearSpanLabel)
                            .foregroundStyle(.white.opacity(0.62))
                    }
                    .font(.caption2.weight(.semibold).monospacedDigit())
                }

                Spacer(minLength: 4)

                // Keep Safe entire cluster
                Button {
                    keepSafeAssets(cluster.items.map(\.id))
                } label: {
                    Image(systemName: "lock.shield.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(OLEDTheme.emeraldAccent)
                        .padding(7)
                        .background(OLEDTheme.emeraldAccent.opacity(0.16), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.pick("Keep group safe", ar: "حماية المجموعة"))

                // Select entire cluster
                Button {
                    HapticsManager.shared.buttonTap()
                    if allSelected {
                        selectedIDs.subtract(clusterIDs)
                    } else {
                        selectedIDs.formUnion(clusterIDs)
                    }
                } label: {
                    Text(allSelected ? L10n.pick("Selected", ar: "محدد") : L10n.pick("Select", ar: "تحديد"))
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(allSelected ? .white : .black)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(allSelected ? OLEDTheme.coralAccent : Color.white, in: Capsule())
                }
                .buttonStyle(.plain)
            }

            if !cluster.topKeywords.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(cluster.topKeywords, id: \.self) { kw in
                            Text(kw)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(accent)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(accent.opacity(0.13), in: Capsule())
                        }
                    }
                }
            }

            if isExpanded {
                let cols = [
                    GridItem(.flexible(), spacing: 8),
                    GridItem(.flexible(), spacing: 8),
                    GridItem(.flexible(), spacing: 8)
                ]
                LazyVGrid(columns: cols, spacing: 8) {
                    ForEach(Array(cluster.items.enumerated()), id: \.element.id) { idx, item in
                        StudyItemTile(
                            item: item,
                            width: nil,
                            height: 126,
                            isSelected: selectedIDs.contains(item.id),
                            onToggleSelect: { toggleSelection(item.id) },
                            onKeepSafe: { keepSafeAssets([item.id]) },
                            onInspect: { openPreview(cluster: cluster, index: idx) }
                        )
                    }
                }
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 9) {
                        ForEach(Array(cluster.items.enumerated()), id: \.element.id) { idx, item in
                            StudyItemTile(
                                item: item,
                                width: 112,
                                height: 142,
                                isSelected: selectedIDs.contains(item.id),
                                onToggleSelect: { toggleSelection(item.id) },
                                onKeepSafe: { keepSafeAssets([item.id]) },
                                onInspect: { openPreview(cluster: cluster, index: idx) }
                            )
                        }
                    }
                }
            }

            if cluster.itemCount > 3 {
                Button {
                    HapticsManager.shared.buttonTap()
                    withAnimation(.easeInOut(duration: 0.2)) {
                        if isExpanded {
                            expandedClusterIDs.remove(cluster.id)
                        } else {
                            expandedClusterIDs.insert(cluster.id)
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(
                            isExpanded
                                ? L10n.pick("Collapse Strip", ar: "طيّ الشريط")
                                : L10n.pick("Expand All \(L10n.num(cluster.itemCount)) Items", ar: "عرض الكل (\(L10n.num(cluster.itemCount)))")
                        )
                            .font(.caption2.weight(.bold))
                        Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 9, weight: .bold))
                    }
                    .foregroundStyle(.white.opacity(0.65))
                    .frame(maxWidth: .infinity)
                    .padding(.top, 2)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))
    }

    private var bottomDecisionBar: some View {
        let count = selectedVisibleIDs.count
        return VStack(spacing: 8) {
            HStack(spacing: 10) {
                Button {
                    keepSafeAssets(selectedVisibleIDs)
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
                    queueAssetsToManualTrash(selectedVisibleIDs)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "trash.fill")
                            .font(.caption.weight(.bold))
                        Text(queueButtonLabel(count: count, bytes: selectedVisibleBytes))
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

    private func queueButtonLabel(count: Int, bytes: Int64) -> String {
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
        let counts = StudyClutterService.previewScopeCounts(
            yearFilter: yearFilter,
            knownScreenRecordingIDs: libraryStore.screenRecordingIDsSnapshot()
        )
        scopeImageCount = counts.imageCount
        scopeRecordingCount = counts.screenRecordingCount
    }

    private func startScan() {
        HapticsManager.shared.buttonTap()
        let filter = yearFilter
        let includeCloud = includeCloudThumbnails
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
        clusters = []
        selectedIDs = []
        selectedCategory = nil
        skippedCloudCount = 0
        scanProgress = StudyScanProgress(
            scanned: 0,
            total: max(1, scopeImageCount + scopeRecordingCount),
            foundCount: 0,
            foundBytes: 0,
            skippedCloudCount: 0,
            phaseTitle: L10n.pick("Starting Study & LMS Radar…", ar: "جارٍ بدء رادار ملفات الدراسة…"),
            isCoolingDown: false
        )

        scanTask?.cancel()
        scanTask = Task {
            do {
                let result = try await StudyClutterService.scan(
                    yearFilter: filter,
                    includeCloudThumbnails: includeCloud,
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
                    onPartialClusters: { partial in
                        Task { @MainActor in
                            guard activeScanID == scanID else { return }
                            // Filter out anything the user already protected or trashed mid-scan
                            let activeExcluded = libraryStore.radarExcludedAssetIDsSnapshot()
                            clusters = pruneExcludedFromClusters(partial, excluded: activeExcluded)
                        }
                    }
                )

                guard activeScanID == scanID else { return }

                if !result.newlyComputedSizes.isEmpty {
                    libraryStore.mergeComputedFileSizes(result.newlyComputedSizes)
                }

                let activeExcluded = libraryStore.radarExcludedAssetIDsSnapshot()
                clusters = pruneExcludedFromClusters(result.clusters, excluded: activeExcluded)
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
        clusters = []
    }

    private func resetToSetup() {
        activeScanID = UUID()
        scanTask?.cancel()
        scanTask = nil
        activeStopToken = nil
        isScanning = false
        hasResults = false
        clusters = []
        selectedIDs = []
        selectedCategory = nil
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

    private func openPreview(cluster: StudyClutterCluster, index: Int) {
        HapticsManager.shared.buttonTap()
        var badges: [String: String] = [:]
        var details: [String: String] = [:]
        for item in cluster.items {
            let kwText = item.matchedKeywords.joined(separator: " • ")
            badges[item.id] = "\(item.category.shortTitle)\(kwText.isEmpty ? "" : " • \(kwText)")"
            if !item.ocrPreviewSnippet.isEmpty {
                details[item.id] = item.ocrPreviewSnippet
            }
        }
        previewContext = RadarPreviewContext(
            id: "\(cluster.id)-\(index)",
            assetIDs: cluster.items.map(\.id),
            initialIndex: index,
            badgeByAssetID: badges,
            detailByAssetID: details
        )
    }

    private func keepSafeAssets(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        HapticsManager.shared.swipeCommitted(.keep)
        libraryStore.markAssetsProtected(ids)
        pruneHandledIDs(Set(ids))
        libraryStore.showDeletionBanner(
            L10n.pick(
                "Locked \(L10n.countItems(ids.count)) in Keep Safe — Radars will skip them.",
                ar: "تمت حماية \(L10n.countItems(ids.count)) — ستتجاهلها الرادارات."
            )
        )
    }

    private func queueAssetsToManualTrash(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        HapticsManager.shared.swipeCommitted(.trash)
        // Strictly enqueue to Trash Queue -> Manual tab (NEVER auto-deletes or marks shrunkOriginal)
        libraryStore.queueAssetsForTrash(ids)
        pruneHandledIDs(Set(ids))
        libraryStore.showDeletionBanner(
            L10n.pick(
                "Queued \(L10n.countItems(ids.count)) to Trash (Manual).",
                ar: "تمت إضافة \(L10n.countItems(ids.count)) إلى سلة المحذوفات."
            )
        )
    }

    private func pruneHandledIDs(_ removed: Set<String>) {
        selectedIDs.subtract(removed)
        clusters = pruneExcludedFromClusters(clusters, excluded: removed)
        if selectedCategory != nil && filteredClusters.isEmpty && !clusters.isEmpty {
            selectedCategory = nil
        }
    }

    private func pruneExcludedFromClusters(
        _ input: [StudyClutterCluster],
        excluded: Set<String>
    ) -> [StudyClutterCluster] {
        guard !excluded.isEmpty else { return input }
        return input.compactMap { cluster in
            let remaining = cluster.items.filter { !excluded.contains($0.id) }
            guard !remaining.isEmpty else { return nil }
            let bytes = remaining.reduce(Int64(0)) { $0 + max(0, $1.fileSizeBytes) }
            return StudyClutterCluster(
                id: cluster.id,
                category: cluster.category,
                items: remaining,
                totalBytes: bytes,
                yearSpanLabel: cluster.yearSpanLabel,
                topKeywords: cluster.topKeywords
            )
        }
    }
}

// MARK: - Study Item Thumbnail Tile

private struct StudyItemTile: View {
    let item: StudyClutterItem
    let width: CGFloat?
    let height: CGFloat
    let isSelected: Bool
    let onToggleSelect: () -> Void
    let onKeepSafe: () -> Void
    let onInspect: () -> Void

    @Environment(\.displayScale) private var displayScale
    @State private var thumbnail: UIImage?
    @State private var requestID: PHImageRequestID = PHInvalidImageRequestID

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ZStack {
                Color(red: 0.12, green: 0.12, blue: 0.14)
                if let thumbnail {
                    Image(uiImage: thumbnail)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(maxWidth: width ?? .infinity, minHeight: height, maxHeight: height)
                        .clipped()
                } else {
                    ProgressView().controlSize(.mini).tint(.white.opacity(0.4))
                }
            }
            .frame(width: width, height: height)
            .frame(maxWidth: width == nil ? .infinity : width)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        isSelected ? OLEDTheme.coralAccent : Color.white.opacity(0.10),
                        lineWidth: isSelected ? 2 : 0.75
                    )
            )
            .contentShape(Rectangle())
            .onTapGesture { onInspect() }
            .overlay(alignment: .topLeading) {
                Button(action: onKeepSafe) {
                    Image(systemName: "lock.shield.fill")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(OLEDTheme.emeraldAccent)
                        .padding(5)
                        .background(Color.black.opacity(0.68), in: Circle())
                        .padding(5)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.t("Keep Safe"))
            }
            .overlay(alignment: .topTrailing) {
                Button(action: onToggleSelect) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 20, weight: .semibold))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(
                            isSelected ? .white : .white.opacity(0.85),
                            isSelected ? OLEDTheme.coralAccent : Color.black.opacity(0.55)
                        )
                        .padding(5)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(
                    isSelected
                        ? L10n.pick("Unselect item", ar: "إلغاء تحديد العنصر")
                        : L10n.pick("Select item", ar: "تحديد العنصر")
                )
            }
            .overlay(alignment: .bottomLeading) {
                HStack(spacing: 4) {
                    if item.fileSizeBytes > 0 {
                        Text(ByteSizeFormatter.format(item.fileSizeBytes))
                            .font(.system(size: 9.5, weight: .bold, design: .rounded).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Color.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    }
                    if item.isVideo && item.duration > 0 {
                        Text(ByteSizeFormatter.formatDuration(item.duration))
                            .font(.system(size: 9.5, weight: .bold, design: .rounded).monospacedDigit())
                            .foregroundStyle(OLEDTheme.cyanAccent)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Color.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    }
                }
                .padding(5)
                .allowsHitTesting(false)
            }
        }
        .frame(width: width)
        .onAppear { loadThumbnail() }
        .onDisappear { cancelThumbnail() }
    }

    private func loadThumbnail() {
        guard thumbnail == nil else { return }
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [item.id], options: nil).firstObject else { return }
        let targetW = width ?? 120
        let px = MediaCacheManager.pixelSize(for: CGSize(width: targetW, height: height), displayScale: displayScale)
        requestID = MediaCacheManager.shared.requestGridThumbnail(for: asset, targetPixelSize: px) { img in
            if let img { thumbnail = img }
        }
    }

    private func cancelThumbnail() {
        if requestID != PHInvalidImageRequestID {
            MediaCacheManager.shared.cancelRequest(requestID)
            requestID = PHInvalidImageRequestID
        }
    }
}
