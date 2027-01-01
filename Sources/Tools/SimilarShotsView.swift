import Photos
import SwiftUI

private enum SimilarShotsSortMode: String, CaseIterable, Identifiable {
    case largestSavings
    case newestFirst

    var id: String { rawValue }
    var title: String {
        switch self {
        case .largestSavings: return L10n.pick("Largest Savings", ar: "الأعلى توفيراً")
        case .newestFirst: return L10n.pick("Newest First", ar: "الأحدث أولاً")
        }
    }
}

/// Time-Clustered **Similar Shot Triage** with **Synchronized Pinch-to-Zoom Compare**.
/// - Reuses `RadarYearFilter` to target specific eras cleanly before decoding pixels.
/// - Streams ±60s Vision-verified clusters incrementally with live `Scanned X of Y groups • Found N clusters`
///   and instant **Stop & Review**.
/// - Never auto-deletes: strictly queues unchecked, non-favorite, non-protected photos to `trashQueue` (Manual tab).
@MainActor
struct SimilarShotsView: View {
    let libraryStore: PhotoLibraryStore

    @EnvironmentObject private var languageManager: AppLanguageManager

    @State private var yearFilter: RadarYearFilter = .allYears
    @State private var sensitivity: SimilarShotSensitivity = .balanced
    @State private var includeCloudThumbnails: Bool = false
    @State private var scopePhotoCount: Int = 0

    @State private var isScanning = false
    @State private var hasResults = false
    @State private var wasStoppedEarly = false
    @State private var scanProgress = SimilarShotsScanProgress(
        scannedGroups: 0,
        totalGroups: 0,
        totalPhotosInScope: 0,
        isolatedPhotosSkipped: 0,
        foundClusterCount: 0,
        reclaimableBytes: 0,
        skippedCloudCount: 0,
        phaseTitle: "",
        isCoolingDown: false
    )
    @State private var clusters: [SimilarShotCluster] = []
    @State private var dismissedClusterIDs: Set<String> = []
    @State private var expandedClusterIDs: Set<String> = []
    @State private var sortMode: SimilarShotsSortMode = .largestSavings
    @State private var skippedCloudCount: Int = 0
    @State private var isolatedSkippedCount: Int = 0

    @State private var scanTask: Task<Void, Never>?
    @State private var activeScanID = UUID()
    @State private var activeStopToken: RadarStopToken?

    @State private var activeCompareCluster: SimilarShotCluster?
    @State private var showTrashSheet = false
    @State private var showProtectedSheet = false
    @State private var errorMessage: String?

    private var visibleClusters: [SimilarShotCluster] {
        let live = clusters.filter { !dismissedClusterIDs.contains($0.id) }
        switch sortMode {
        case .largestSavings:
            return live.sorted { lhs, rhs in
                if lhs.reclaimableBytes != rhs.reclaimableBytes {
                    return lhs.reclaimableBytes > rhs.reclaimableBytes
                }
                return (lhs.anchorDate ?? .distantPast) > (rhs.anchorDate ?? .distantPast)
            }
        case .newestFirst:
            return live.sorted { lhs, rhs in
                let ld = lhs.anchorDate ?? .distantPast
                let rd = rhs.anchorDate ?? .distantPast
                if ld != rd { return ld > rd }
                return lhs.reclaimableBytes > rhs.reclaimableBytes
            }
        }
    }

    private var totalReclaimableBytes: Int64 {
        visibleClusters.reduce(0) { $0 + max(0, $1.reclaimableBytes) }
    }

    private var totalRedundantPhotos: Int {
        visibleClusters.reduce(0) { $0 + $1.defaultTrashCandidates.count }
    }

    var body: some View {
        let _ = languageManager.language
        ZStack {
            OLEDTheme.canvas.ignoresSafeArea()

            if isScanning && visibleClusters.isEmpty {
                scanningFullScreenView
            } else if hasResults || (isScanning && !visibleClusters.isEmpty) {
                resultsView
            } else {
                setupView
            }
        }
        .navigationTitle(L10n.t("Similar Shots"))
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
        .fullScreenCover(item: $activeCompareCluster) { cluster in
            SimilarShotsCompareStageView(
                cluster: cluster,
                onQueueToTrash: { trashIDs in
                    queueTrashAndResolveCluster(clusterID: cluster.id, trashIDs: trashIDs)
                    activeCompareCluster = nil
                },
                onKeepAllSafe: { protectAll in
                    keepAllSafeAndResolveCluster(cluster: cluster, protectAll: protectAll)
                    activeCompareCluster = nil
                },
                onDismiss: {
                    activeCompareCluster = nil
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
                            .fill(OLEDTheme.cyanAccent.opacity(0.18))
                            .frame(width: 50, height: 50)
                        Image(systemName: "rectangle.split.2x2.fill")
                            .font(.title3.weight(.bold))
                            .foregroundStyle(OLEDTheme.cyanAccent)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.t("Similar Shots"))
                            .font(.headline.weight(.bold))
                            .foregroundStyle(.white)
                        Text(L10n.pick(
                            "Groups consecutive photos taken within ±60s using Apple Vision, ranks the sharpest Best Shot, and lets you pinch-to-zoom all shots in lockstep.",
                            ar: "يجمّع اللقطات المتتابعة خلال ±60 ثانية بذكاء Apple Vision، يختار اللقطة الأفضل تلقائياً، ويتيح لك التكبير المتزامن لمقارنتها بسهولة."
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
                        .strokeBorder(OLEDTheme.cyanAccent.opacity(0.32), lineWidth: 1)
                )

                // Shared Year-Range Sniper
                VStack(alignment: .leading, spacing: 12) {
                    RadarYearFilterBar(selection: $yearFilter, accent: OLEDTheme.cyanAccent)

                    Divider().background(Color.white.opacity(0.08))

                    HStack {
                        Label(
                            L10n.pick("\(L10n.num(scopePhotoCount)) photos in range", ar: "\(L10n.num(scopePhotoCount)) صورة في النطاق"),
                            systemImage: "photo.on.rectangle.angled"
                        )
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.75))
                        Spacer()
                        Text(
                            SimilarShotsService.supportsIOS18NeuralAesthetics
                                ? L10n.pick("Neural Best-Shot", ar: "تقييم ذكي للأفضل")
                                : L10n.pick("Sharpness + Face", ar: "الحدة + الوجوه")
                        )
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(OLEDTheme.cyanAccent)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(OLEDTheme.cyanAccent.opacity(0.16), in: Capsule())
                    }
                }
                .padding(14)
                .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))

                // Similarity strictness selector
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label(L10n.pick("Match Sensitivity", ar: "حساسية التشابه"), systemImage: "dial.medium.fill")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white.opacity(0.68))
                        Spacer()
                        Text(sensitivity.subtitle)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(OLEDTheme.cyanAccent)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }

                    HStack(spacing: 8) {
                        ForEach(SimilarShotSensitivity.allCases) { level in
                            let isSelected = sensitivity == level
                            Button {
                                HapticsManager.shared.buttonTap()
                                sensitivity = level
                            } label: {
                                Text(level.title)
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(isSelected ? .black : .white.opacity(0.82))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 9)
                                    .background(isSelected ? OLEDTheme.cyanAccent : OLEDTheme.elevatedSurface, in: Capsule())
                                    .overlay(Capsule().strokeBorder(isSelected ? Color.clear : OLEDTheme.hairline, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(14)
                .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))

                // Local-only + Safety Lock
                VStack(alignment: .leading, spacing: 12) {
                    Toggle(isOn: $includeCloudThumbnails) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.pick("Include iCloud Thumbnails", ar: "تضمين مصغّرات iCloud"))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                            Text(L10n.pick(
                                "Off by default so bursts scan locally in seconds without network downloads.",
                                ar: "متوقف افتراضياً لفحص اللقطات المتتابعة محلياً خلال ثوانٍ دون انتظار الشبكة."
                            ))
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.55))
                        }
                    }
                    .tint(OLEDTheme.cyanAccent)

                    Divider().background(Color.white.opacity(0.08))

                    HStack(spacing: 10) {
                        Image(systemName: "lock.shield.fill")
                            .foregroundStyle(OLEDTheme.emeraldAccent)
                        Text(L10n.pick(
                            "Favorites & \(L10n.num(libraryStore.protectedAssetIDs.count)) Keep Safe items are ALWAYS locked as Keep and never suggested for Trash.",
                            ar: "المفضلة و\(L10n.num(libraryStore.protectedAssetIDs.count)) عنصر محمي تبقى دائماً محفوظة ولا تُقترح للحذف أبداً."
                        ))
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.62))
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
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
                        Image(systemName: "sparkles.rectangle.stack.fill")
                            .font(.body.weight(.bold))
                        Text(L10n.pick(
                            "Find Similar Shots (\(yearFilter.chipTitle))",
                            ar: "البحث عن الصور المتشابهة (\(yearFilter.chipTitle))"
                        ))
                            .font(.headline.weight(.bold).monospacedDigit())
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                    .background(
                        scopePhotoCount >= 2 ? OLEDTheme.cyanAccent : Color.white.opacity(0.25),
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                    )
                }
                .buttonStyle(.plain)
                .disabled(scopePhotoCount < 2)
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
                    .fill(OLEDTheme.cyanAccent.opacity(0.16))
                    .frame(width: 84, height: 84)
                ProgressView()
                    .controlSize(.large)
                    .tint(OLEDTheme.cyanAccent)
            }

            VStack(spacing: 6) {
                Text(scanProgress.isCoolingDown
                     ? L10n.pick("Cooling Down Briefly…", ar: "تبريد سريع للجهاز…")
                     : (scanProgress.phaseTitle.isEmpty
                        ? L10n.pick("Grouping Time Bursts…", ar: "جارٍ تجميع اللقطات المتتابعة…")
                        : scanProgress.phaseTitle))
                    .font(.headline.weight(.bold))
                    .foregroundStyle(.white)

                if scanProgress.totalGroups > 0 {
                    Text(L10n.pick(
                        "Scanned \(L10n.num(scanProgress.scannedGroups)) of \(L10n.num(scanProgress.totalGroups)) groups • Found \(L10n.countClusters(scanProgress.foundClusterCount))",
                        ar: "تم فحص \(L10n.num(scanProgress.scannedGroups)) من \(L10n.num(scanProgress.totalGroups)) مجموعة • عُثر على \(L10n.countClusters(scanProgress.foundClusterCount))"
                    ))
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.74))
                        .multilineTextAlignment(.center)
                } else {
                    Text(L10n.pick(
                        "Checking \(L10n.countPhotos(scanProgress.totalPhotosInScope)) for ±60s sequences…",
                        ar: "فحص \(L10n.countPhotos(scanProgress.totalPhotosInScope)) بحثاً عن لقطات متتابعة…"
                    ))
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.70))
                        .multilineTextAlignment(.center)
                }

                if scanProgress.isolatedPhotosSkipped > 0 {
                    Text(L10n.pick(
                        "Skipped \(L10n.num(scanProgress.isolatedPhotosSkipped)) isolated single shots instantly",
                        ar: "تم تخطي \(L10n.num(scanProgress.isolatedPhotosSkipped)) لقطة منفردة فوراً"
                    ))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(OLEDTheme.emeraldAccent.opacity(0.85))
                }
            }

            if scanProgress.totalGroups > 0 {
                ProgressView(value: scanProgress.fraction)
                    .tint(OLEDTheme.cyanAccent)
                    .padding(.horizontal, 40)
            }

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

    // MARK: - Phase 3: Cluster List & Live Streaming

    private var resultsView: some View {
        Group {
            if !isScanning && visibleClusters.isEmpty {
                VStack(spacing: 18) {
                    ContentUnavailableView(
                        clusters.isEmpty
                            ? L10n.pick("No Similar Bursts Found", ar: "لم يُعثر على صور متشابهة")
                            : L10n.pick("All Clusters Triaged!", ar: "تمت مراجعة جميع المجموعات!"),
                        systemImage: clusters.isEmpty ? "checkmark.seal.fill" : "sparkles",
                        description: Text(
                            clusters.isEmpty
                                ? L10n.pick(
                                    "No consecutive ±60s similar-shot clusters were found in \(yearFilter.chipTitle).",
                                    ar: "لم يُعثر على مجموعات لقطات متشابهة خلال ±60 ثانية في \(yearFilter.chipTitle)."
                                )
                                : L10n.pick(
                                    "Every similar-shot group from this scan has been reviewed. Open Trash Queue when you are ready to delete.",
                                    ar: "تمت مراجعة جميع مجموعات الصور المتشابهة. افتح سلة المحذوفات عندما تكون جاهزاً للحذف."
                                )
                        )
                    )
                    .foregroundStyle(.white)

                    if skippedCloudCount > 0 && !includeCloudThumbnails {
                        Text(L10n.pick(
                            "\(L10n.num(skippedCloudCount)) iCloud photos skipped • Turn on iCloud thumbnails to include them",
                            ar: "تم تخطي \(L10n.num(skippedCloudCount)) صورة في iCloud • فعّل مصغّرات iCloud لتضمينها"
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
                        Text(L10n.pick("New Scan / Change Years", ar: "فحص جديد / تغيير السنوات"))
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 22)
                            .padding(.vertical, 12)
                            .background(Color.white, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            } else {
                VStack(spacing: 0) {
                    VStack(spacing: 10) {
                        if isScanning {
                            liveStreamingBanner
                        } else {
                            summaryStrip
                        }

                        sortBar
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 10)
                    .padding(.bottom, 10)
                    .background(Color.black)

                    ScrollView(showsIndicators: false) {
                        LazyVStack(spacing: 12) {
                            ForEach(visibleClusters) { cluster in
                                SimilarShotClusterCard(
                                    cluster: cluster,
                                    isExpanded: expandedClusterIDs.contains(cluster.id),
                                    onToggleExpand: {
                                        HapticsManager.shared.buttonTap()
                                        withAnimation(.easeInOut(duration: 0.2)) {
                                            if expandedClusterIDs.contains(cluster.id) {
                                                expandedClusterIDs.remove(cluster.id)
                                            } else {
                                                expandedClusterIDs.insert(cluster.id)
                                            }
                                        }
                                    },
                                    onOpenCompare: {
                                        HapticsManager.shared.buttonTap()
                                        activeCompareCluster = cluster
                                    },
                                    onKeepBestTrashRest: {
                                        let trashIDs = cluster.defaultTrashCandidates.map(\.id)
                                        queueTrashAndResolveCluster(clusterID: cluster.id, trashIDs: trashIDs)
                                    },
                                    onKeepAll: {
                                        keepAllSafeAndResolveCluster(cluster: cluster, protectAll: false)
                                    }
                                )
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.top, 6)
                        .padding(.bottom, 28)
                    }
                }
            }
        }
    }

    private var liveStreamingBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                    .tint(OLEDTheme.cyanAccent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(scanProgress.isCoolingDown
                         ? L10n.pick("Cooling down iPhone…", ar: "جارٍ تبريد الآيفون…")
                         : L10n.pick(
                            "Scanned \(L10n.num(scanProgress.scannedGroups)) of \(L10n.num(scanProgress.totalGroups)) groups • Found \(L10n.countClusters(scanProgress.foundClusterCount))",
                            ar: "تم فحص \(L10n.num(scanProgress.scannedGroups)) من \(L10n.num(scanProgress.totalGroups)) • \(L10n.countClusters(scanProgress.foundClusterCount))"
                         ))
                        .font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(.white)
                        .lineLimit(2)
                    Text(L10n.pick(
                        "\(ByteSizeFormatter.format(scanProgress.reclaimableBytes)) reclaimable so far",
                        ar: "قابل للتوفير حتى الآن: \(ByteSizeFormatter.format(scanProgress.reclaimableBytes))"
                    ))
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(OLEDTheme.cyanAccent)
                }
                Spacer(minLength: 6)
                Button {
                    stopAndReviewNow()
                } label: {
                    Text(L10n.pick("Stop & Review", ar: "إيقاف ومراجعة"))
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(OLEDTheme.cyanAccent, in: Capsule())
                }
                .buttonStyle(.plain)
            }
            ProgressView(value: scanProgress.fraction)
                .tint(OLEDTheme.cyanAccent)
        }
        .padding(12)
        .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(OLEDTheme.cyanAccent.opacity(0.35), lineWidth: 1)
        )
    }

    private var summaryStrip: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(L10n.pick(
                    "\(L10n.countClusters(visibleClusters.count)) • \(ByteSizeFormatter.format(totalReclaimableBytes)) reclaimable",
                    ar: "\(L10n.countClusters(visibleClusters.count)) • توفير \(ByteSizeFormatter.format(totalReclaimableBytes))"
                ))
                    .font(.subheadline.weight(.bold).monospacedDigit())
                    .foregroundStyle(.white)
                Spacer()
                Text(yearFilter.chipTitle)
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(OLEDTheme.cyanAccent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(OLEDTheme.cyanAccent.opacity(0.15), in: Capsule())
            }
            HStack(spacing: 6) {
                Text(L10n.pick(
                    "\(L10n.num(totalRedundantPhotos)) extra shots • Tap any card to Sync-Zoom Compare",
                    ar: "\(L10n.num(totalRedundantPhotos)) لقطة إضافية • اضغط أي بطاقة للمقارنة بالتكبير"
                ))
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.56))
                if wasStoppedEarly {
                    Text(L10n.pick("• Stopped early", ar: "• توقف مبكر"))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(OLEDTheme.amberAccent)
                }
            }
            if skippedCloudCount > 0 && !includeCloudThumbnails {
                Text(L10n.pick(
                    "\(L10n.num(skippedCloudCount)) iCloud photos skipped (local-only mode)",
                    ar: "تم تخطي \(L10n.num(skippedCloudCount)) صورة في iCloud (محلي فقط)"
                ))
                    .font(.caption2)
                    .foregroundStyle(OLEDTheme.amberAccent.opacity(0.88))
            }
        }
        .padding(.horizontal, 2)
    }

    private var sortBar: some View {
        HStack(spacing: 8) {
            ForEach(SimilarShotsSortMode.allCases) { mode in
                let isSelected = sortMode == mode
                Button {
                    HapticsManager.shared.buttonTap()
                    sortMode = mode
                } label: {
                    Text(mode.title)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(isSelected ? .white : .white.opacity(0.58))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(isSelected ? OLEDTheme.elevatedSurface : Color.clear, in: Capsule())
                        .overlay(Capsule().strokeBorder(isSelected ? OLEDTheme.hairline : Color.clear, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
            Spacer()
            if isolatedSkippedCount > 0 && !isScanning {
                Text(L10n.pick("Skipped \(L10n.num(isolatedSkippedCount)) singles", ar: "تخطّي \(L10n.num(isolatedSkippedCount)) منفردة"))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.42))
            }
        }
    }

    // MARK: - Actions

    private func updateScopePreview() {
        scopePhotoCount = SimilarShotsService.previewScopeCount(yearFilter: yearFilter)
    }

    private func startScan() {
        HapticsManager.shared.buttonTap()
        let filter = yearFilter
        let selectedSensitivity = sensitivity
        let includeCloud = includeCloudThumbnails
        let excludedTrashDeleted = libraryStore.trashQueueSet.union(libraryStore.recentlyDeletedAssetIDs)
        let protectedIDs = libraryStore.protectedAssetIDs
        let cachedSizes = libraryStore.allCachedFileSizesSnapshot()

        let token = RadarStopToken()
        activeStopToken = token
        let scanID = UUID()
        activeScanID = scanID

        isScanning = true
        hasResults = false
        wasStoppedEarly = false
        clusters = []
        dismissedClusterIDs = []
        expandedClusterIDs = []
        skippedCloudCount = 0
        isolatedSkippedCount = 0
        scanProgress = SimilarShotsScanProgress(
            scannedGroups: 0,
            totalGroups: 0,
            totalPhotosInScope: scopePhotoCount,
            isolatedPhotosSkipped: 0,
            foundClusterCount: 0,
            reclaimableBytes: 0,
            skippedCloudCount: 0,
            phaseTitle: L10n.pick("Grouping shots taken within ±60s…", ar: "جارٍ تجميع اللقطات خلال ±60 ثانية…"),
            isCoolingDown: false
        )

        scanTask?.cancel()
        scanTask = Task {
            do {
                let result = try await SimilarShotsService.scan(
                    yearFilter: filter,
                    sensitivity: selectedSensitivity,
                    includeCloudThumbnails: includeCloud,
                    excludedTrashOrDeletedIDs: excludedTrashDeleted,
                    protectedAssetIDs: protectedIDs,
                    cachedFileSizes: cachedSizes,
                    stopToken: token,
                    onProgress: { progress in
                        Task { @MainActor in
                            guard activeScanID == scanID else { return }
                            scanProgress = progress
                            skippedCloudCount = progress.skippedCloudCount
                            isolatedSkippedCount = progress.isolatedPhotosSkipped
                        }
                    },
                    onPartialClusters: { partial in
                        Task { @MainActor in
                            guard activeScanID == scanID else { return }
                            clusters = pruneClustersAgainstTrash(partial)
                        }
                    }
                )

                guard activeScanID == scanID else { return }

                if !result.newlyComputedSizes.isEmpty {
                    libraryStore.mergeComputedFileSizes(result.newlyComputedSizes)
                }

                clusters = pruneClustersAgainstTrash(result.clusters)
                skippedCloudCount = result.skippedCloudCount
                isolatedSkippedCount = result.isolatedPhotosSkipped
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

    /// Removes any items already queued to Trash while keeping clusters with >= 2 remaining items
    /// and ensuring the top remaining item always carries the `Best` badge.
    private func pruneClustersAgainstTrash(_ input: [SimilarShotCluster]) -> [SimilarShotCluster] {
        let trashed = libraryStore.trashQueueSet
        let deleted = libraryStore.recentlyDeletedAssetIDs
        return input.compactMap { cluster in
            var remaining = cluster.items.filter { !trashed.contains($0.id) && !deleted.contains($0.id) }
            guard remaining.count >= 2, remaining.contains(where: { !$0.isLockedSafe }) else { return nil }
            if !remaining.contains(where: \.isBestShot), let first = remaining.first {
                remaining[0] = SimilarShotCandidate(
                    id: first.id,
                    creationDate: first.creationDate,
                    pixelWidth: first.pixelWidth,
                    pixelHeight: first.pixelHeight,
                    fileSizeBytes: first.fileSizeBytes,
                    isFavorite: first.isFavorite,
                    isProtected: first.isProtected,
                    isBestShot: true,
                    qualityScore: first.qualityScore,
                    aestheticsScore: first.aestheticsScore,
                    faceQualityScore: first.faceQualityScore,
                    laplacianVariance: first.laplacianVariance,
                    usedNeuralAesthetics: first.usedNeuralAesthetics
                )
            }
            return SimilarShotCluster(id: cluster.id, items: remaining, anchorDate: cluster.anchorDate)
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
        dismissedClusterIDs = []
        expandedClusterIDs = []
        updateScopePreview()
    }

    private func queueTrashAndResolveCluster(clusterID: String, trashIDs: [String]) {
        // Double-enforce Safety Lock: NEVER queue Favorite or Protected photos!
        let protected = libraryStore.protectedAssetIDs
        let safeTrashIDs: [String]
        if let cluster = clusters.first(where: { $0.id == clusterID }) {
            let lockedIDs = Set(cluster.items.filter { $0.isLockedSafe || protected.contains($0.id) }.map(\.id))
            safeTrashIDs = trashIDs.filter { !lockedIDs.contains($0) }
        } else {
            safeTrashIDs = trashIDs.filter { !protected.contains($0) }
        }

        if !safeTrashIDs.isEmpty {
            HapticsManager.shared.swipeCommitted(.trash)
            // Strictly enqueue to Trash Queue Manual tab (NEVER shrunkOriginalAssetIDs, ZERO auto-delete!)
            libraryStore.queueAssetsForTrash(safeTrashIDs)
            libraryStore.showDeletionBanner(
                L10n.pick(
                    "Queued \(L10n.countSimilarShots(safeTrashIDs.count)) to Trash (Manual).",
                    ar: "تمت إضافة \(L10n.countSimilarShots(safeTrashIDs.count)) إلى سلة المحذوفات."
                )
            )
        }

        withAnimation(.easeInOut(duration: 0.22)) {
            dismissedClusterIDs.insert(clusterID)
            clusters.removeAll { $0.id == clusterID }
        }
    }

    private func keepAllSafeAndResolveCluster(cluster: SimilarShotCluster, protectAll: Bool) {
        HapticsManager.shared.swipeCommitted(.keep)
        if protectAll {
            libraryStore.markAssetsProtected(cluster.items.map(\.id))
            libraryStore.showDeletionBanner(
                L10n.pick(
                    "Kept & locked all \(L10n.countPhotos(cluster.items.count)) in Keep Safe.",
                    ar: "تمت حماية وإبقاء \(L10n.countPhotos(cluster.items.count))."
                )
            )
        } else {
            libraryStore.showDeletionBanner(
                L10n.pick(
                    "Kept all \(L10n.countPhotos(cluster.items.count)) safe.",
                    ar: "تم إبقاء \(L10n.countPhotos(cluster.items.count))."
                )
            )
        }

        withAnimation(.easeInOut(duration: 0.22)) {
            dismissedClusterIDs.insert(cluster.id)
            clusters.removeAll { $0.id == cluster.id }
        }
    }
}

// MARK: - Expandable Cluster Card

@MainActor
private struct SimilarShotClusterCard: View {
    let cluster: SimilarShotCluster
    let isExpanded: Bool
    let onToggleExpand: () -> Void
    let onOpenCompare: () -> Void
    let onKeepBestTrashRest: () -> Void
    let onKeepAll: () -> Void

    var body: some View {
        let trashCount = cluster.defaultTrashCandidates.count
        let reclaimStr = cluster.reclaimableBytes > 0 ? ByteSizeFormatter.format(cluster.reclaimableBytes) : nil

        VStack(alignment: .leading, spacing: 12) {
            // Tappable header + strip opens Compare Stage
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(L10n.countSimilarShots(cluster.items.count))
                                .font(.subheadline.weight(.bold).monospacedDigit())
                                .foregroundStyle(.white)
                            if cluster.totalBytes > 0 {
                                Text("• \(ByteSizeFormatter.format(cluster.totalBytes))")
                                    .font(.caption.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(.white.opacity(0.65))
                            }
                        }

                        HStack(spacing: 6) {
                            Text(cluster.formattedDateTime)
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.white.opacity(0.55))
                            if let reclaimStr {
                                Text(L10n.pick("• Save \(reclaimStr)", ar: "• توفير \(reclaimStr)"))
                                    .font(.caption2.weight(.bold).monospacedDigit())
                                    .foregroundStyle(OLEDTheme.emeraldAccent)
                            }
                        }
                    }

                    Spacer(minLength: 4)

                    // Expand/collapse details toggle
                    Button(action: onToggleExpand) {
                        Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white.opacity(0.6))
                            .frame(width: 28, height: 28)
                            .background(OLEDTheme.elevatedSurface, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isExpanded ? L10n.pick("Collapse shot details", ar: "طيّ التفاصيل") : L10n.pick("Expand shot details", ar: "عرض التفاصيل"))
                }

                // Thumbnail preview strip
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 8) {
                        ForEach(cluster.items) { candidate in
                            ClusterStripThumb(candidate: candidate)
                        }
                    }
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: onOpenCompare)

            // Optional expandable detail rows showing per-shot ranking & size
            if isExpanded {
                VStack(spacing: 6) {
                    ForEach(Array(cluster.items.enumerated()), id: \.element.id) { idx, item in
                        HStack(spacing: 8) {
                            Text("#\(idx + 1)")
                                .font(.caption2.weight(.bold).monospacedDigit())
                                .foregroundStyle(item.isBestShot ? OLEDTheme.emeraldAccent : .white.opacity(0.45))
                                .frame(width: 22, alignment: .leading)

                            if item.isBestShot {
                                Text(L10n.pick("Best", ar: "الأفضل"))
                                    .font(.system(size: 9.5, weight: .heavy))
                                    .foregroundStyle(.black)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(OLEDTheme.emeraldAccent, in: Capsule())
                            }
                            if item.isFavorite {
                                Label(L10n.pick("Favorite", ar: "مفضلة"), systemImage: "heart.fill")
                                    .font(.system(size: 9.5, weight: .bold))
                                    .foregroundStyle(OLEDTheme.coralAccent)
                            } else if item.isProtected {
                                Label(L10n.pick("Safe", ar: "محمي"), systemImage: "lock.shield.fill")
                                    .font(.system(size: 9.5, weight: .bold))
                                    .foregroundStyle(OLEDTheme.emeraldAccent)
                            }

                            Spacer()

                            if !item.megapixelsLabel.isEmpty {
                                Text(item.megapixelsLabel)
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.white.opacity(0.48))
                            }

                            if item.fileSizeBytes > 0 {
                                Text(ByteSizeFormatter.format(item.fileSizeBytes))
                                    .font(.caption2.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(.white.opacity(0.75))
                            }

                            Text(
                                item.isLockedSafe || item.isBestShot
                                    ? L10n.t("Keep")
                                    : L10n.pick("Extra", ar: "إضافية")
                            )
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(item.isLockedSafe || item.isBestShot ? OLEDTheme.emeraldAccent : OLEDTheme.coralAccent)
                                .frame(minWidth: 38, alignment: .trailing)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(OLEDTheme.elevatedSurface.opacity(0.75), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
            }

            // Action strip: Compare Stage + Quick Keep Best & Trash Rest + Keep All
            HStack(spacing: 8) {
                Button(action: onOpenCompare) {
                    HStack(spacing: 5) {
                        Image(systemName: "plus.magnifyingglass")
                            .font(.caption2.weight(.bold))
                        Text(L10n.pick("Compare Zoom", ar: "مقارنة"))
                            .font(.caption.weight(.bold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .foregroundStyle(.black)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(OLEDTheme.cyanAccent, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                }
                .buttonStyle(.plain)

                if trashCount > 0 {
                    Button(action: onKeepBestTrashRest) {
                        HStack(spacing: 4) {
                            Image(systemName: "trash.fill")
                                .font(.system(size: 10, weight: .bold))
                            Text(keepBestLabel(count: trashCount, bytes: cluster.reclaimableBytes))
                                .font(.caption.weight(.bold).monospacedDigit())
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                        }
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 9)
                        .background(OLEDTheme.coralAccent.opacity(0.88), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }

                Button(action: onKeepAll) {
                    Image(systemName: "checkmark.shield.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(OLEDTheme.emeraldAccent)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 9)
                        .background(OLEDTheme.emeraldAccent.opacity(0.15), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.pick("Keep all shots in cluster", ar: "إبقاء جميع اللقطات"))
            }
        }
        .padding(14)
        .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(OLEDTheme.hairline, lineWidth: 1)
        )
    }

    private func keepBestLabel(count: Int, bytes: Int64) -> String {
        if bytes > 0 {
            return L10n.pick(
                "Keep Best & Trash Rest (\(L10n.num(count)) • \(ByteSizeFormatter.format(bytes)))",
                ar: "إبقاء الأفضل وحذف البقية (\(L10n.num(count)) • \(ByteSizeFormatter.format(bytes)))"
            )
        }
        return L10n.pick(
            "Keep Best & Trash Rest (\(L10n.num(count)))",
            ar: "إبقاء الأفضل وحذف البقية (\(L10n.num(count)))"
        )
    }
}

private struct ClusterStripThumb: View {
    let candidate: SimilarShotCandidate

    var body: some View {
        ZStack {
            SniperMiniThumbnail(assetID: candidate.id, side: 82, cornerRadius: 12)
        }
        .frame(width: 82, height: 82)
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    candidate.isBestShot || candidate.isLockedSafe
                        ? OLEDTheme.emeraldAccent
                        : Color.white.opacity(0.12),
                    lineWidth: candidate.isBestShot || candidate.isLockedSafe ? 2 : 0.8
                )
        )
        .overlay(alignment: .topLeading) {
            if candidate.isBestShot {
                Text(L10n.pick("Best", ar: "الأفضل"))
                    .font(.system(size: 9, weight: .heavy, design: .rounded))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(OLEDTheme.emeraldAccent, in: Capsule())
                    .padding(4)
            }
        }
        .overlay(alignment: .topTrailing) {
            if candidate.isFavorite {
                Image(systemName: "heart.fill")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(4)
                    .background(OLEDTheme.coralAccent.opacity(0.92), in: Circle())
                    .padding(4)
            } else if candidate.isProtected {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(.black)
                    .padding(4)
                    .background(OLEDTheme.emeraldAccent.opacity(0.95), in: Circle())
                    .padding(4)
            }
        }
        .overlay(alignment: .bottomLeading) {
            if candidate.fileSizeBytes > 0 {
                Text(ByteSizeFormatter.format(candidate.fileSizeBytes))
                    .font(.system(size: 9, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Color.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    .padding(4)
            }
        }
    }
}

// MARK: - Synchronized Pinch-to-Zoom Compare Stage

@MainActor
private struct SimilarShotsCompareStageView: View {
    let cluster: SimilarShotCluster
    let onQueueToTrash: ([String]) -> Void
    let onKeepAllSafe: (Bool) -> Void
    let onDismiss: () -> Void

    @EnvironmentObject private var languageManager: AppLanguageManager

    @State private var keptIDs: Set<String>
    @State private var stageAssetIDs: [String]
    @State private var useHorizontalTwoUp: Bool
    @State private var protectAllWhenKeepingAll: Bool = false
    @State private var lockNoticeMessage: String?

    // Shared 120Hz Synchronized Zoom & Pan State (drives EVERY visible pane simultaneously!)
    @State private var zoomScale: CGFloat = 1.0
    @State private var committedZoomScale: CGFloat = 1.0
    @State private var panOffset: CGSize = .zero
    @State private var committedPanOffset: CGSize = .zero

    // Crisp ~1600px display images cached per asset ID while stage is open
    @State private var loadedImagesByID: [String: UIImage] = [:]

    init(
        cluster: SimilarShotCluster,
        onQueueToTrash: @escaping ([String]) -> Void,
        onKeepAllSafe: @escaping (Bool) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.cluster = cluster
        self.onQueueToTrash = onQueueToTrash
        self.onKeepAllSafe = onKeepAllSafe
        self.onDismiss = onDismiss

        _keptIDs = State(initialValue: cluster.defaultKeptIDs)
        _stageAssetIDs = State(initialValue: Array(cluster.items.prefix(4).map(\.id)))

        // Smart default for 2-up compare: portrait photos look best side-by-side; landscape photos look best stacked.
        let firstRatio = cluster.items.first?.aspectRatio ?? 1.0
        _useHorizontalTwoUp = State(initialValue: firstRatio < 0.95)
    }

    private var stageCandidates: [SimilarShotCandidate] {
        let map = Dictionary(cluster.items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return stageAssetIDs.compactMap { map[$0] }
    }

    private var trashCandidates: [SimilarShotCandidate] {
        cluster.items.filter { !keptIDs.contains($0.id) && !$0.isLockedSafe }
    }

    private var trashBytes: Int64 {
        trashCandidates.reduce(0) { $0 + max(0, $1.fileSizeBytes) }
    }

    var body: some View {
        let _ = languageManager.language
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 0) {
                topBar

                if let lockNoticeMessage {
                    HStack(spacing: 6) {
                        Image(systemName: "lock.shield.fill")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(OLEDTheme.emeraldAccent)
                        Text(lockNoticeMessage)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.9))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(OLEDTheme.cardSurface, in: Capsule())
                    .overlay(Capsule().strokeBorder(OLEDTheme.emeraldAccent.opacity(0.4), lineWidth: 1))
                    .padding(.bottom, 6)
                    .transition(.opacity)
                }

                // Main Synchronized Zoom Stage
                GeometryReader { geo in
                    let stageItems = stageCandidates
                    let gap: CGFloat = 4
                    let stageW = max(1, geo.size.width - 8)
                    let stageH = max(1, geo.size.height - 4)

                    if stageItems.count <= 2 {
                        let paneSize: CGSize = useHorizontalTwoUp
                            ? CGSize(width: max(1, (stageW - gap) * 0.5), height: stageH)
                            : CGSize(width: stageW, height: max(1, (stageH - gap) * 0.5))

                        Group {
                            if useHorizontalTwoUp {
                                HStack(spacing: gap) {
                                    ForEach(stageItems) { item in
                                        makePane(item: item, paneSize: paneSize)
                                    }
                                }
                            } else {
                                VStack(spacing: gap) {
                                    ForEach(stageItems) { item in
                                        makePane(item: item, paneSize: paneSize)
                                    }
                                }
                            }
                        }
                        .frame(width: stageW, height: stageH)
                        .position(x: geo.size.width * 0.5, y: geo.size.height * 0.5)
                        .onAppear { syncPaneSize(paneSize) }
                        .onChange(of: paneSize) { _, newSize in syncPaneSize(newSize) }
                    } else {
                        // Uniform 2x2 grid so shared zoomScale + panOffset match pixel-for-pixel across 3 or 4 panes!
                        let paneSize = CGSize(
                            width: max(1, (stageW - gap) * 0.5),
                            height: max(1, (stageH - gap) * 0.5)
                        )
                        let topRow = Array(stageItems.prefix(2))
                        let bottomRow = Array(stageItems.dropFirst(2).prefix(2))

                        VStack(spacing: gap) {
                            HStack(spacing: gap) {
                                ForEach(topRow) { item in
                                    makePane(item: item, paneSize: paneSize)
                                }
                            }
                            HStack(spacing: gap) {
                                ForEach(bottomRow) { item in
                                    makePane(item: item, paneSize: paneSize)
                                }
                            }
                        }
                        .frame(width: stageW, height: stageH)
                        .position(x: geo.size.width * 0.5, y: geo.size.height * 0.5)
                        .onAppear { syncPaneSize(paneSize) }
                        .onChange(of: paneSize) { _, newSize in syncPaneSize(newSize) }
                    }
                }

                // Slim bottom thumbnail strip when cluster has 5+ shots (toggle which 2–4 are on stage)
                if cluster.items.count >= 5 {
                    stagePickerStrip
                }

                bottomActionBar
            }
        }
        .preferredColorScheme(.dark)
        .task(id: stageAssetIDs) {
            await preloadStageImages(for: stageAssetIDs)
        }
    }

    // MARK: - Top Toolbar

    private var topBar: some View {
        HStack(spacing: 10) {
            Button {
                HapticsManager.shared.buttonTap()
                onDismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(OLEDTheme.elevatedSurface, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.pick("Close Compare Stage", ar: "إغلاق شاشة المقارنة"))

            VStack(alignment: .leading, spacing: 1) {
                Text(L10n.pick("Sync Zoom Compare", ar: "مقارنة متزامنة"))
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                Text("\(L10n.countShots(cluster.items.count)) • \(cluster.formattedDateTime)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.58))
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            if stageCandidates.count == 2 {
                Button {
                    HapticsManager.shared.buttonTap()
                    withAnimation(.easeInOut(duration: 0.2)) {
                        useHorizontalTwoUp.toggle()
                        resetTransform(animated: false)
                    }
                } label: {
                    Image(systemName: useHorizontalTwoUp ? "rectangle.split.1x2.fill" : "rectangle.split.2x1.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white.opacity(0.88))
                        .frame(width: 34, height: 34)
                        .background(OLEDTheme.elevatedSurface, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.pick("Switch split orientation", ar: "تبديل اتجاه العرض"))
            }

            Button {
                HapticsManager.shared.buttonTap()
                resetTransform(animated: true)
            } label: {
                Text(L10n.zoomMultiplier(zoomScale))
                    .font(.caption.weight(.bold).monospacedDigit())
                    .foregroundStyle(zoomScale > 1.05 ? .black : .white.opacity(0.85))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        zoomScale > 1.05 ? OLEDTheme.cyanAccent : OLEDTheme.elevatedSurface,
                        in: Capsule()
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.pick("Reset zoom to 1x", ar: "إعادة التكبير إلى 1×"))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    // MARK: - Synchronized Pane Builder

    private func makePane(item: SimilarShotCandidate, paneSize: CGSize) -> some View {
        let isKept = keptIDs.contains(item.id) || item.isLockedSafe
        return SynchronizedComparePane(
            candidate: item,
            image: loadedImagesByID[item.id],
            paneSize: paneSize,
            isKept: isKept,
            zoomScale: $zoomScale,
            committedZoomScale: $committedZoomScale,
            panOffset: $panOffset,
            committedPanOffset: $committedPanOffset,
            onToggleKeep: { toggleKeep(for: item) }
        )
    }

    // MARK: - 5+ Shots Bottom Filmstrip

    private var stagePickerStrip: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(L10n.pick(
                    "ON STAGE (\(L10n.num(stageAssetIDs.count)) of 4 max) • TAP TO TOGGLE",
                    ar: "المعروض للمقارنة (\(L10n.num(stageAssetIDs.count)) من 4) • اضغط للتبديل"
                ))
                    .font(.system(size: 9.5, weight: .bold))
                    .tracking(L10n.isArabic ? 0 : 0.5)
                    .foregroundStyle(.white.opacity(0.52))
                Spacer()
                Text(L10n.pick("\(L10n.num(keptIDs.count)) kept", ar: "تم إبقاء \(L10n.num(keptIDs.count))"))
                    .font(.caption2.weight(.bold).monospacedDigit())
                    .foregroundStyle(OLEDTheme.emeraldAccent)
            }
            .padding(.horizontal, 14)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 8) {
                    ForEach(cluster.items) { item in
                        let isOnStage = stageAssetIDs.contains(item.id)
                        let isKept = keptIDs.contains(item.id) || item.isLockedSafe
                        Button {
                            toggleStageMembership(item.id)
                        } label: {
                            ZStack {
                                SniperMiniThumbnail(assetID: item.id, side: 52, cornerRadius: 9)
                                    .opacity(isOnStage ? 1.0 : 0.62)
                            }
                            .frame(width: 52, height: 52)
                            .overlay(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .strokeBorder(
                                        isOnStage ? OLEDTheme.cyanAccent : (isKept ? OLEDTheme.emeraldAccent.opacity(0.5) : OLEDTheme.coralAccent.opacity(0.45)),
                                        lineWidth: isOnStage ? 2.2 : 1.0
                                    )
                            )
                            .overlay(alignment: .topTrailing) {
                                Image(systemName: item.isLockedSafe ? "lock.fill" : (isKept ? "checkmark.circle.fill" : "trash.circle.fill"))
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(isKept ? OLEDTheme.emeraldAccent : OLEDTheme.coralAccent)
                                    .padding(2)
                                    .background(Color.black.opacity(0.72), in: Circle())
                                    .padding(2)
                            }
                            .overlay(alignment: .bottomLeading) {
                                if item.isBestShot {
                                    Text(L10n.pick("Best", ar: "الأفضل"))
                                        .font(.system(size: 7.5, weight: .heavy))
                                        .foregroundStyle(.black)
                                        .padding(.horizontal, 4)
                                        .padding(.vertical, 1)
                                        .background(OLEDTheme.emeraldAccent, in: Capsule())
                                        .padding(2)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 14)
            }
        }
        .padding(.vertical, 8)
        .background(OLEDTheme.cardSurface.opacity(0.9))
        .overlay(alignment: .top) { Rectangle().fill(OLEDTheme.hairline).frame(height: 0.75) }
    }

    // MARK: - Bottom Action Bar

    private var bottomActionBar: some View {
        let trashCount = trashCandidates.count
        return VStack(spacing: 8) {
            // Primary full-width action: Keep Selected & Queue Rest to Trash (N • X MB)
            Button {
                let ids = trashCandidates.map(\.id)
                guard !ids.isEmpty else { return }
                onQueueToTrash(ids)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "trash.fill")
                        .font(.caption.weight(.bold))
                    Text(queueButtonTitle(trashCount: trashCount, bytes: trashBytes))
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.76)
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .padding(.horizontal, 12)
                .background(
                    trashCount > 0 ? OLEDTheme.coralAccent : OLEDTheme.coralAccent.opacity(0.32),
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                )
            }
            .buttonStyle(.plain)
            .disabled(trashCount == 0)

            // Secondary row: Keep All Safe + optional Protect All toggle
            HStack(spacing: 8) {
                Button {
                    onKeepAllSafe(protectAllWhenKeepingAll)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: protectAllWhenKeepingAll ? "lock.shield.fill" : "checkmark.shield.fill")
                            .font(.caption.weight(.bold))
                        Text(
                            protectAllWhenKeepingAll
                                ? L10n.pick("Keep All & Protect", ar: "إبقاء وحماية الكل")
                                : L10n.pick("Keep All Safe", ar: "إبقاء الكل بأمان")
                        )
                            .font(.caption.weight(.bold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(OLEDTheme.emeraldAccent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(OLEDTheme.emeraldAccent.opacity(0.15), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(OLEDTheme.emeraldAccent.opacity(0.35), lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)

                Button {
                    HapticsManager.shared.buttonTap()
                    protectAllWhenKeepingAll.toggle()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: protectAllWhenKeepingAll ? "checkmark.circle.fill" : "circle")
                            .font(.caption.weight(.bold))
                        Text(L10n.pick("Protect All", ar: "حماية الكل"))
                            .font(.caption.weight(.bold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(protectAllWhenKeepingAll ? .black : .white.opacity(0.76))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(
                        protectAllWhenKeepingAll ? OLEDTheme.emeraldAccent : OLEDTheme.elevatedSurface,
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(protectAllWhenKeepingAll ? Color.clear : OLEDTheme.hairline, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.pick("Protect all photos in this cluster when keeping all safe", ar: "حماية جميع صور هذه المجموعة"))
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 9)
        .padding(.bottom, 10)
        .background(Color.black.opacity(0.95))
        .overlay(alignment: .top) { Rectangle().fill(OLEDTheme.hairline).frame(height: 0.75) }
    }

    // MARK: - Stage Logic

    private func queueButtonTitle(trashCount: Int, bytes: Int64) -> String {
        guard trashCount > 0 else { return L10n.pick("All Selected to Keep", ar: "تم اختيار إبقاء الكل") }
        if bytes > 0 {
            return L10n.pick(
                "Keep Selected & Queue Rest to Trash (\(L10n.num(trashCount)) • \(ByteSizeFormatter.format(bytes)))",
                ar: "إبقاء المختار ونقل البقية للسلة (\(L10n.num(trashCount)) • \(ByteSizeFormatter.format(bytes)))"
            )
        }
        return L10n.pick(
            "Keep Selected & Queue Rest to Trash (\(L10n.num(trashCount)))",
            ar: "إبقاء المختار ونقل البقية للسلة (\(L10n.num(trashCount)))"
        )
    }

    private func toggleKeep(for candidate: SimilarShotCandidate) {
        if candidate.isLockedSafe {
            HapticsManager.shared.selectionTick()
            let reason = candidate.isFavorite
                ? L10n.pick("Favorited photos are locked as Keep and cannot be trashed.", ar: "الصور المفضلة محمية تلقائياً ولا يمكن نقلها للسلة.")
                : L10n.pick("Keep Safe photos are locked as Keep and cannot be trashed.", ar: "الصور المحمية مقفلة على الإبقاء ولا يمكن نقلها للسلة.")
            withAnimation(.easeInOut(duration: 0.18)) {
                lockNoticeMessage = reason
            }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 2_600_000_000)
                if lockNoticeMessage == reason {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        lockNoticeMessage = nil
                    }
                }
            }
            return
        }

        HapticsManager.shared.buttonTap()
        if keptIDs.contains(candidate.id) {
            keptIDs.remove(candidate.id)
        } else {
            keptIDs.insert(candidate.id)
        }
    }

    private func toggleStageMembership(_ id: String) {
        HapticsManager.shared.buttonTap()
        if let existingIndex = stageAssetIDs.firstIndex(of: id) {
            guard stageAssetIDs.count > 2 else { return }
            stageAssetIDs.remove(at: existingIndex)
        } else {
            if stageAssetIDs.count < 4 {
                stageAssetIDs.append(id)
            } else {
                // Swap out the last slot so slot 0 (Best/Locked) stays anchored for easy comparison.
                stageAssetIDs[stageAssetIDs.count - 1] = id
            }
        }
    }

    private func syncPaneSize(_ size: CGSize) {
        guard size.width > 1, size.height > 1 else { return }
        let clamped = SynchronizedComparePane.clampedPan(panOffset, scale: zoomScale, paneSize: size)
        if clamped != panOffset {
            panOffset = clamped
            committedPanOffset = clamped
        }
    }

    private func resetTransform(animated: Bool) {
        if animated {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                zoomScale = 1.0
                committedZoomScale = 1.0
                panOffset = .zero
                committedPanOffset = .zero
            }
        } else {
            zoomScale = 1.0
            committedZoomScale = 1.0
            panOffset = .zero
            committedPanOffset = .zero
        }
    }

    private func preloadStageImages(for ids: [String]) async {
        await withTaskGroup(of: (String, SendableSimilarUIImageBox?).self) { group in
            for id in ids where loadedImagesByID[id] == nil {
                group.addTask {
                    let imgBox = await SimilarShotStageImageLoader.loadDisplayImageBox(
                        for: id,
                        maxDimension: 1600,
                        allowNetwork: true
                    )
                    return (id, imgBox)
                }
            }
            for await (id, imageBox) in group {
                guard !Task.isCancelled else { return }
                if let imageBox {
                    loadedImagesByID[id] = imageBox.image
                }
            }
        }
    }
}

// MARK: - Individual Synchronized Compare Pane

@MainActor
private struct SynchronizedComparePane: View {
    let candidate: SimilarShotCandidate
    let image: UIImage?
    let paneSize: CGSize
    let isKept: Bool

    @Binding var zoomScale: CGFloat
    @Binding var committedZoomScale: CGFloat
    @Binding var panOffset: CGSize
    @Binding var committedPanOffset: CGSize

    let onToggleKeep: () -> Void

    @GestureState private var isMagnifying = false
    @GestureState private var isPanning = false
    @State private var placeholderThumb: UIImage?
    @State private var thumbRequestID: PHImageRequestID = PHInvalidImageRequestID

    static func clampedPan(_ raw: CGSize, scale: CGFloat, paneSize: CGSize) -> CGSize {
        guard scale.isFinite, scale > 1.0,
              paneSize.width.isFinite, paneSize.height.isFinite,
              paneSize.width > 1, paneSize.height > 1
        else { return .zero }

        let safeW = raw.width.isFinite ? raw.width : 0
        let safeH = raw.height.isFinite ? raw.height : 0
        let maxX = max(0, (paneSize.width * (scale - 1.0)) * 0.5)
        let maxY = max(0, (paneSize.height * (scale - 1.0)) * 0.5)
        return CGSize(
            width: min(max(safeW, -maxX), maxX),
            height: min(max(safeH, -maxY), maxY)
        )
    }

    var body: some View {
        ZStack {
            Color(red: 0.06, green: 0.06, blue: 0.07)

            if let displayImage = image ?? placeholderThumb {
                Image(uiImage: displayImage)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: paneSize.width, height: paneSize.height)
                    .scaleEffect(zoomScale)
                    .offset(panOffset)
            } else {
                ProgressView()
                    .tint(OLEDTheme.cyanAccent)
            }
        }
        .frame(width: paneSize.width, height: paneSize.height)
        .clipped()
        .contentShape(Rectangle())
        .gesture(panGesture, including: zoomScale > 1.01 ? .all : .none)
        .simultaneousGesture(magnifyGesture)
        .simultaneousGesture(doubleTapGesture)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    isKept ? OLEDTheme.emeraldAccent.opacity(0.85) : OLEDTheme.coralAccent.opacity(0.75),
                    lineWidth: isKept ? 2.0 : 1.5
                )
                .allowsHitTesting(false)
        )
        // Top-left: Best + Favorite/Safe badges
        .overlay(alignment: .topLeading) {
            HStack(spacing: 4) {
                if candidate.isBestShot {
                    Text(L10n.pick("Best", ar: "الأفضل"))
                        .font(.system(size: 10, weight: .heavy, design: .rounded))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(OLEDTheme.emeraldAccent, in: Capsule())
                }
                if candidate.isFavorite {
                    HStack(spacing: 3) {
                        Image(systemName: "heart.fill")
                            .font(.system(size: 9, weight: .bold))
                        Text(L10n.pick("Favorite", ar: "مفضلة"))
                            .font(.system(size: 9.5, weight: .bold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(OLEDTheme.coralAccent.opacity(0.92), in: Capsule())
                } else if candidate.isProtected {
                    HStack(spacing: 3) {
                        Image(systemName: "lock.shield.fill")
                            .font(.system(size: 9, weight: .bold))
                        Text(L10n.pick("Safe", ar: "محمي"))
                            .font(.system(size: 9.5, weight: .bold))
                    }
                    .foregroundStyle(.black)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(OLEDTheme.emeraldAccent.opacity(0.94), in: Capsule())
                }
            }
            .padding(7)
            .allowsHitTesting(false)
        }
        // Top-right: Crisp Keep / Checkmark Toggle
        .overlay(alignment: .topTrailing) {
            Button(action: onToggleKeep) {
                HStack(spacing: 4) {
                    Image(systemName: candidate.isLockedSafe ? "lock.fill" : (isKept ? "checkmark.circle.fill" : "circle"))
                        .font(.system(size: 15, weight: .bold))
                    Text(isKept ? L10n.t("Keep") : L10n.pick("Trash", ar: "حذف"))
                        .font(.system(size: 10.5, weight: .heavy, design: .rounded))
                }
                .foregroundStyle(isKept ? .black : .white)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    isKept ? OLEDTheme.emeraldAccent : Color.black.opacity(0.72),
                    in: Capsule()
                )
                .overlay(
                    Capsule()
                        .strokeBorder(isKept ? Color.clear : OLEDTheme.coralAccent.opacity(0.85), lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .padding(7)
            .accessibilityLabel(isKept ? L10n.pick("Keep photo selected", ar: "محدد للإبقاء") : L10n.pick("Marked for Trash, tap to Keep", ar: "محدد للحذف، اضغط للإبقاء"))
        }
        // Bottom-left: File size & megapixels pill
        .overlay(alignment: .bottomLeading) {
            HStack(spacing: 5) {
                if candidate.fileSizeBytes > 0 {
                    Text(ByteSizeFormatter.format(candidate.fileSizeBytes))
                        .font(.system(size: 10.5, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.white)
                }
                if !candidate.megapixelsLabel.isEmpty {
                    Text(candidate.megapixelsLabel)
                        .font(.system(size: 9.5, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.72))
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.black.opacity(0.74), in: Capsule())
            .padding(7)
            .allowsHitTesting(false)
        }
        .onAppear { loadQuickPlaceholderIfNeeded() }
        .onDisappear { cancelQuickPlaceholder() }
        .onChange(of: isMagnifying) { _, active in
            if !active {
                let finalScale = zoomScale.isFinite ? min(max(zoomScale, 1.0), 5.0) : 1.0
                if finalScale <= 1.05 {
                    zoomScale = 1.0
                    committedZoomScale = 1.0
                    panOffset = .zero
                    committedPanOffset = .zero
                } else {
                    committedZoomScale = finalScale
                    let clamped = Self.clampedPan(panOffset, scale: finalScale, paneSize: paneSize)
                    panOffset = clamped
                    committedPanOffset = clamped
                }
            }
        }
        .onChange(of: isPanning) { _, active in
            if !active {
                let clamped = Self.clampedPan(panOffset, scale: zoomScale, paneSize: paneSize)
                panOffset = clamped
                committedPanOffset = clamped
            }
        }
    }

    // MARK: - Synchronized Gestures (Mutate Shared Transform State Directly at 120Hz)

    private var magnifyGesture: some Gesture {
        MagnifyGesture()
            .updating($isMagnifying) { _, state, _ in
                state = true
            }
            .onChanged { value in
                let rawMag = value.magnification.isFinite ? value.magnification : 1.0
                let nextScale = min(max(committedZoomScale * rawMag, 1.0), 5.0)
                let ratio = committedZoomScale > 0.01 ? (nextScale / committedZoomScale) : 1.0
                let scaledPan = CGSize(
                    width: committedPanOffset.width * ratio,
                    height: committedPanOffset.height * ratio
                )
                zoomScale = nextScale
                panOffset = Self.clampedPan(scaledPan, scale: nextScale, paneSize: paneSize)
            }
            .onEnded { value in
                let rawMag = value.magnification.isFinite ? value.magnification : 1.0
                let proposed = committedZoomScale * rawMag
                if !proposed.isFinite || proposed <= 1.05 {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                        zoomScale = 1.0
                        committedZoomScale = 1.0
                        panOffset = .zero
                        committedPanOffset = .zero
                    }
                } else {
                    let finalScale = min(max(proposed, 1.0), 5.0)
                    let clamped = Self.clampedPan(panOffset, scale: finalScale, paneSize: paneSize)
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                        zoomScale = finalScale
                        committedZoomScale = finalScale
                        panOffset = clamped
                        committedPanOffset = clamped
                    }
                }
            }
    }

    private var panGesture: some Gesture {
        DragGesture(minimumDistance: 2)
            .updating($isPanning) { _, state, _ in
                state = true
            }
            .onChanged { value in
                let next = CGSize(
                    width: committedPanOffset.width + value.translation.width,
                    height: committedPanOffset.height + value.translation.height
                )
                panOffset = Self.clampedPan(next, scale: zoomScale, paneSize: paneSize)
            }
            .onEnded { _ in
                committedPanOffset = panOffset
            }
    }

    private var doubleTapGesture: some Gesture {
        SpatialTapGesture(count: 2)
            .onEnded { value in
                HapticsManager.shared.selectionTick()
                if zoomScale > 1.05 {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                        zoomScale = 1.0
                        committedZoomScale = 1.0
                        panOffset = .zero
                        committedPanOffset = .zero
                    }
                } else {
                    let targetScale: CGFloat = 3.0
                    let dx = value.location.x - (paneSize.width * 0.5)
                    let dy = value.location.y - (paneSize.height * 0.5)
                    let focusPan = CGSize(
                        width: -dx * (targetScale - 1.0),
                        height: -dy * (targetScale - 1.0)
                    )
                    let clamped = Self.clampedPan(focusPan, scale: targetScale, paneSize: paneSize)
                    withAnimation(.spring(response: 0.30, dampingFraction: 0.82)) {
                        zoomScale = targetScale
                        committedZoomScale = targetScale
                        panOffset = clamped
                        committedPanOffset = clamped
                    }
                }
            }
    }

    private func loadQuickPlaceholderIfNeeded() {
        guard image == nil, placeholderThumb == nil else { return }
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [candidate.id], options: nil).firstObject else { return }
        thumbRequestID = MediaCacheManager.shared.requestGridThumbnail(
            for: asset,
            targetPixelSize: CGSize(width: 480, height: 480)
        ) { fetched in
            if let fetched { placeholderThumb = fetched }
        }
    }

    private func cancelQuickPlaceholder() {
        if thumbRequestID != PHInvalidImageRequestID {
            MediaCacheManager.shared.cancelRequest(thumbRequestID)
            thumbRequestID = PHInvalidImageRequestID
        }
    }
}
