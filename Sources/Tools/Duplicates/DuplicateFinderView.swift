import Photos
import SwiftUI

/// On-device Apple Vision Near-Duplicate Finder tool with scoped scan picker,
/// strictness slider, Best-Shot auto-selection, full-screen tap inspection,
/// and direct Trash Queue or Batch Delete actions.
struct DuplicateFinderView: View {
    let libraryStore: PhotoLibraryStore

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var languageManager: AppLanguageManager

    @State private var scopeKind: DuplicateScanScopeKind = .last30Days
    @State private var selectedYear: Int = Calendar.current.component(.year, from: Date())
    @State private var selectedMonth: Int? = nil
    @State private var strictness: DuplicateStrictness = .balanced
    @State private var scopePhotoCount: Int = 0

    @State private var isScanning = false
    @State private var scanProgress = DuplicateScanProgress(completed: 0, total: 0, phaseTitle: "")
    @State private var hasCompletedScan = false
    @State private var clusters: [DuplicateCluster] = []
    @State private var selectedIDs: Set<String> = []
    @State private var scanTask: Task<Void, Never>?
    @State private var inspectedAssetID: String?
    @State private var errorMessage: String?

    private var availableYears: [Int] {
        let current = Calendar.current.component(.year, from: Date())
        return Array(((current - 14)...current).reversed())
    }

    private var allDuplicateIDs: Set<String> {
        var ids = Set<String>()
        for cluster in clusters {
            for item in cluster.duplicateItems {
                ids.insert(item.id)
            }
        }
        return ids
    }

    private var areAllDuplicatesSelected: Bool {
        let allDupes = allDuplicateIDs
        return !allDupes.isEmpty && allDupes.isSubset(of: selectedIDs)
    }

    private var selectedTotalBytes: Int64 {
        var bytes: Int64 = 0
        for cluster in clusters {
            for item in cluster.items where selectedIDs.contains(item.id) {
                bytes += max(0, item.fileSizeBytes)
            }
        }
        return bytes
    }

    var body: some View {
        let _ = languageManager.language
        ZStack {
            Color.black.ignoresSafeArea()

            if isScanning {
                scanningView
            } else if hasCompletedScan {
                resultsView
            } else {
                setupView
            }
        }
        .navigationTitle(L10n.t("Duplicates"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Color.black, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar {
            if hasCompletedScan && !isScanning {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if !clusters.isEmpty {
                        Button(
                            selectedIDs.isEmpty
                                ? L10n.pick("Select All Duplicates", ar: "تحديد كل المكرر")
                                : L10n.pick("Clear All", ar: "إلغاء الكل")
                        ) {
                            HapticsManager.shared.buttonTap()
                            if selectedIDs.isEmpty {
                                selectedIDs = allDuplicateIDs
                            } else {
                                selectedIDs.removeAll()
                            }
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(
                            selectedIDs.isEmpty
                                ? Color(red: 0.22, green: 0.82, blue: 0.76)
                                : Color(red: 1.0, green: 0.42, blue: 0.46)
                        )
                    }

                    Menu {
                        if !clusters.isEmpty {
                            Button {
                                HapticsManager.shared.buttonTap()
                                selectedIDs = allDuplicateIDs
                            } label: {
                                Label(L10n.pick("Select All Duplicates", ar: "تحديد كل المكرر"), systemImage: "checkmark.circle")
                            }
                            .disabled(areAllDuplicatesSelected)

                            Button {
                                HapticsManager.shared.buttonTap()
                                selectedIDs.removeAll()
                            } label: {
                                Label(L10n.pick("Clear All", ar: "إلغاء الكل"), systemImage: "xmark.circle")
                            }
                            .disabled(selectedIDs.isEmpty)

                            Divider()
                        }

                        Button {
                            HapticsManager.shared.buttonTap()
                            hasCompletedScan = false
                            clusters = []
                            selectedIDs = []
                            updateScopePreviewCount()
                        } label: {
                            Label(L10n.pick("New Scan", ar: "فحص جديد"), systemImage: "slider.horizontal.3")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .foregroundStyle(.white)
                    }
                    .accessibilityLabel(L10n.pick("Duplicate Scan Options", ar: "خيارات فحص المكررات"))
                }
            }
        }
        .onAppear {
            updateScopePreviewCount()
        }
        .onChange(of: scopeKind) { _, _ in updateScopePreviewCount() }
        .onChange(of: selectedYear) { _, _ in updateScopePreviewCount() }
        .onChange(of: selectedMonth) { _, _ in updateScopePreviewCount() }
        .onDisappear {
            scanTask?.cancel()
            scanTask = nil
        }
        .sheet(
            isPresented: Binding(
                get: { inspectedAssetID != nil },
                set: { if !$0 { inspectedAssetID = nil } }
            )
        ) {
            if let assetID = inspectedAssetID {
                DuplicateInspectSheet(assetID: assetID, libraryStore: libraryStore)
                    .applyAppLanguage()
            }
        }
        .alert(
            L10n.pick("Error", ar: "خطأ"),
            isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )
        ) {
            Button(L10n.t("OK"), role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? L10n.pick("Something went wrong.", ar: "حدث خطأ ما."))
        }
    }

    // MARK: - Phase 1: Scoped Scan Picker

    private var setupView: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 20) {
                // Header card
                HStack(spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color(red: 0.22, green: 0.82, blue: 0.76).opacity(0.16))
                            .frame(width: 48, height: 48)
                        Image(systemName: "sparkles.rectangle.stack.fill")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(Color(red: 0.22, green: 0.82, blue: 0.76))
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        Text(L10n.pick("Apple Vision Similarity", ar: "اكتشاف الصور المكررة بذكاء Vision"))
                            .font(.headline)
                            .foregroundStyle(.white)
                        Text(L10n.pick(
                            "100% on-device visual matching with automatic sharpest Best Shot ranking.",
                            ar: "مطابقة بصرية على الجهاز بنسبة 100% مع تحديد اللقطة الأوضح تلقائياً."
                        ))
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.62))
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(red: 0.085, green: 0.085, blue: 0.098), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                )

                // Scope selection
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(L10n.pick("Scan Scope", ar: "نطاق الفحص"))
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.65))
                        Spacer()
                        Text(L10n.countPhotos(scopePhotoCount))
                            .font(.caption.weight(.bold).monospacedDigit())
                            .foregroundStyle(Color(red: 0.22, green: 0.82, blue: 0.76))
                    }

                    LazyVGrid(
                        columns: [
                            GridItem(.flexible(), spacing: 10),
                            GridItem(.flexible(), spacing: 10)
                        ],
                        spacing: 10
                    ) {
                        ForEach(DuplicateScanScopeKind.allCases) { kind in
                            let isSelected = scopeKind == kind
                            Button {
                                HapticsManager.shared.buttonTap()
                                scopeKind = kind
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: kind.systemImage)
                                        .font(.caption.weight(.bold))
                                    Text(kind.title)
                                        .font(.caption.weight(.semibold))
                                        .lineLimit(1)
                                    Spacer(minLength: 0)
                                }
                                .foregroundStyle(isSelected ? .black : .white)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 12)
                                .background(
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .fill(
                                            isSelected
                                                ? Color(red: 0.22, green: 0.82, blue: 0.76)
                                                : Color(red: 0.10, green: 0.10, blue: 0.12)
                                        )
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .strokeBorder(Color.white.opacity(isSelected ? 0 : 0.08), lineWidth: 1)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    if scopeKind == .yearMonth {
                        HStack(spacing: 12) {
                            Menu {
                                ForEach(availableYears, id: \.self) { year in
                                    Button(String(year)) {
                                        selectedYear = year
                                    }
                                }
                            } label: {
                                HStack {
                                    Text(L10n.pick("Year: \(L10n.year(selectedYear))", ar: "السنة: \(L10n.year(selectedYear))"))
                                        .font(.subheadline.weight(.semibold).monospacedDigit())
                                    Spacer()
                                    Image(systemName: "chevron.up.chevron.down")
                                        .font(.caption)
                                }
                                .foregroundStyle(.white)
                                .padding(12)
                                .background(Color(red: 0.11, green: 0.11, blue: 0.13), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }

                            Menu {
                                Button(L10n.pick("All Months", ar: "كل الأشهر")) { selectedMonth = nil }
                                Divider()
                                ForEach(1...12, id: \.self) { month in
                                    Button(TimeFilter.fullMonthName(month)) {
                                        selectedMonth = month
                                    }
                                }
                            } label: {
                                HStack {
                                    Text(selectedMonth.map { TimeFilter.shortMonthName($0) } ?? L10n.pick("All Months", ar: "كل الأشهر"))
                                        .font(.subheadline.weight(.semibold))
                                    Spacer()
                                    Image(systemName: "chevron.up.chevron.down")
                                        .font(.caption)
                                }
                                .foregroundStyle(.white)
                                .padding(12)
                                .background(Color(red: 0.11, green: 0.11, blue: 0.13), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                        }
                        .padding(.top, 4)
                    }
                }

                // Strictness slider & picker
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(L10n.pick("Match Strictness", ar: "دقة المطابقة"))
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.65))
                        Spacer()
                        Text(strictness.title)
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                    }

                    Picker(L10n.pick("Strictness", ar: "الدقة"), selection: $strictness) {
                        ForEach(DuplicateStrictness.allCases) { level in
                            Text(level.title).tag(level)
                        }
                    }
                    .pickerStyle(.segmented)

                    Text(strictness.subtitle)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.56))
                }
                .padding(14)
                .background(Color(red: 0.085, green: 0.085, blue: 0.098), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                )

                Button {
                    startScan()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "sparkle.magnifyingglass")
                            .font(.body.weight(.bold))
                        Text(L10n.pick("Scan \(L10n.num(scopePhotoCount)) Photos", ar: "فحص \(L10n.num(scopePhotoCount)) صورة"))
                            .font(.headline.weight(.bold))
                            .monospacedDigit()
                    }
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                    .background(
                        scopePhotoCount > 1 ? Color.white : Color.white.opacity(0.3),
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                    )
                }
                .buttonStyle(.plain)
                .disabled(scopePhotoCount < 2)
            }
            .padding(18)
        }
    }

    // MARK: - Phase 2: Live Progress

    private var scanningView: some View {
        VStack(spacing: 22) {
            Spacer()

            ZStack {
                Circle()
                    .fill(Color(red: 0.22, green: 0.82, blue: 0.76).opacity(0.14))
                    .frame(width: 88, height: 88)
                ProgressView()
                    .controlSize(.large)
                    .tint(Color(red: 0.22, green: 0.82, blue: 0.76))
            }

            VStack(spacing: 8) {
                Text(scanProgress.phaseTitle.isEmpty ? L10n.pick("Analyzing Photos…", ar: "جارٍ تحليل الصور…") : scanProgress.phaseTitle)
                    .font(.headline)
                    .foregroundStyle(.white)

                Text(L10n.ltr("\(L10n.num(scanProgress.completed)) / \(L10n.num(scanProgress.total))"))
                    .font(.subheadline.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.white.opacity(0.68))
            }

            ProgressView(value: scanProgress.fraction)
                .tint(Color(red: 0.22, green: 0.82, blue: 0.76))
                .padding(.horizontal, 40)

            Button(role: .destructive) {
                cancelScan()
            } label: {
                Text(L10n.pick("Cancel Scan", ar: "إلغاء الفحص"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color(red: 1.0, green: 0.36, blue: 0.40))
                    .padding(.horizontal, 24)
                    .padding(.vertical, 12)
                    .background(Color(red: 1.0, green: 0.25, blue: 0.31).opacity(0.16), in: Capsule())
            }
            .buttonStyle(.plain)

            Spacer()
        }
        .padding(24)
    }

    // MARK: - Phase 3: Clustered Results

    private var resultsView: some View {
        Group {
            if clusters.isEmpty {
                VStack(spacing: 18) {
                    ContentUnavailableView(
                        L10n.pick("No Near-Duplicates Found", ar: "لم يُعثر على صور مكررة"),
                        systemImage: "checkmark.seal.fill",
                        description: Text(L10n.pick(
                            "No visually similar photo groups matched \(strictness.title) strictness in this scope.",
                            ar: "لا توجد صور مكررة مطابقة لدقة «\(strictness.title)» في هذا النطاق."
                        ))
                    )
                    .foregroundStyle(.white)

                    Button {
                        hasCompletedScan = false
                    } label: {
                        Text(L10n.pick("Adjust Scope or Strictness", ar: "تعديل النطاق أو الدقة"))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 12)
                            .background(Color.white, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            } else {
                ScrollView(showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        // Summary pill
                        HStack(alignment: .center) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(L10n.pick(
                                    "\(L10n.num(clusters.count)) Duplicate Groups • \(L10n.num(selectedIDs.count)) Selected",
                                    ar: "\(L10n.countGroups(clusters.count)) • محدد \(L10n.num(selectedIDs.count))"
                                ))
                                    .font(.headline.monospacedDigit())
                                    .foregroundStyle(.white)
                                Text(L10n.pick(
                                    "Nothing is pre-selected. Tap any photo to inspect, or select duplicates per group.",
                                    ar: "لم يُحدَّد شيء تلقائياً. اضغط أي صورة للمعاينة أو حدد المكررات في كل مجموعة."
                                ))
                                    .font(.caption)
                                    .foregroundStyle(.white.opacity(0.58))
                            }
                            Spacer()
                        }
                        .padding(.horizontal, 2)

                        ForEach(clusters) { cluster in
                            clusterCard(cluster)
                        }
                    }
                    .padding(16)
                    .padding(.bottom, 16)
                }
                .safeAreaInset(edge: .bottom) {
                    resultsFooterBar
                }
            }
        }
    }

    private func clusterCard(_ cluster: DuplicateCluster) -> some View {
        let clusterDuplicateIDs = Set(cluster.duplicateItems.map(\.id))
        let allClusterDuplicatesSelected = !clusterDuplicateIDs.isEmpty
            && clusterDuplicateIDs.isSubset(of: selectedIDs)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.countSimilarShots(cluster.items.count))
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)

                    if cluster.potentialReclaimBytes > 0 {
                        Text(L10n.pick(
                            "Up to \(ByteSizeFormatter.format(cluster.potentialReclaimBytes)) reclaimable",
                            ar: "يمكن توفير حتى \(ByteSizeFormatter.format(cluster.potentialReclaimBytes))"
                        ))
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(Color(red: 0.20, green: 0.86, blue: 0.48))
                    }
                }

                Spacer(minLength: 6)

                Button {
                    HapticsManager.shared.buttonTap()
                    if allClusterDuplicatesSelected {
                        selectedIDs.subtract(clusterDuplicateIDs)
                    } else {
                        selectedIDs.formUnion(clusterDuplicateIDs)
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: allClusterDuplicatesSelected ? "checkmark.circle.fill" : "checkmark.circle")
                            .font(.caption2.weight(.bold))
                        Text(
                            allClusterDuplicatesSelected
                                ? L10n.pick("Duplicates Selected", ar: "تم تحديد المكرر")
                                : L10n.pick("Select Duplicates", ar: "تحديد المكرر")
                        )
                            .font(.caption.weight(.bold))
                    }
                    .foregroundStyle(allClusterDuplicatesSelected ? .white : .black)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(
                        allClusterDuplicatesSelected
                            ? Color(red: 0.92, green: 0.22, blue: 0.28)
                            : Color.white,
                        in: Capsule()
                    )
                }
                .buttonStyle(.plain)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(cluster.items) { candidate in
                        DuplicateCandidateTile(
                            candidate: candidate,
                            isSelected: selectedIDs.contains(candidate.id),
                            onToggleSelect: {
                                HapticsManager.shared.buttonTap()
                                if selectedIDs.contains(candidate.id) {
                                    selectedIDs.remove(candidate.id)
                                } else {
                                    selectedIDs.insert(candidate.id)
                                }
                            },
                            onInspect: {
                                inspectedAssetID = candidate.id
                            }
                        )
                    }
                }
            }
        }
        .padding(14)
        .background(Color(red: 0.085, green: 0.085, blue: 0.098), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
        )
    }

    private var resultsFooterBar: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Button {
                    addSelectedToTrashQueue()
                } label: {
                    Text(L10n.pick("Add to Trash Queue", ar: "إضافة لسلة المحذوفات"))
                        .font(.subheadline.weight(.bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.78)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(selectedIDs.isEmpty || libraryStore.isPerformingDeletion)

                Button {
                    batchDeleteSelected()
                } label: {
                    HStack(spacing: 6) {
                        if libraryStore.isPerformingDeletion {
                            ProgressView().tint(.white)
                        } else {
                            Image(systemName: "trash.fill")
                                .font(.caption.weight(.bold))
                        }
                        Text(deleteSelectedLabel)
                            .font(.subheadline.weight(.bold).monospacedDigit())
                            .lineLimit(1)
                            .minimumScaleFactor(0.78)
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(
                        selectedIDs.isEmpty
                            ? Color(red: 0.92, green: 0.22, blue: 0.28).opacity(0.35)
                            : Color(red: 0.92, green: 0.22, blue: 0.28),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                    )
                }
                .buttonStyle(.plain)
                .disabled(selectedIDs.isEmpty || libraryStore.isPerformingDeletion)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 10)
        .background(
            Color.black.opacity(0.92)
                .background(.ultraThinMaterial)
                .ignoresSafeArea(edges: .bottom)
        )
        .overlay(alignment: .top) {
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 0.75)
        }
    }

    private var deleteSelectedLabel: String {
        let count = selectedIDs.count
        if count == 0 { return L10n.pick("Delete Selected", ar: "حذف المحدد") }
        if selectedTotalBytes > 0 {
            return L10n.pick(
                "Delete \(L10n.num(count)) • \(ByteSizeFormatter.format(selectedTotalBytes))",
                ar: "حذف \(L10n.num(count)) • \(ByteSizeFormatter.format(selectedTotalBytes))"
            )
        }
        return L10n.pick("Delete \(L10n.num(count))", ar: "حذف \(L10n.num(count))")
    }

    // MARK: - Actions

    private func updateScopePreviewCount() {
        let result = VisionDuplicateScanner.fetchScopedPhotos(
            scope: scopeKind,
            selectedYear: selectedYear,
            selectedMonth: selectedMonth
        )
        scopePhotoCount = result.count
    }

    private func startScan() {
        HapticsManager.shared.buttonTap()
        let result = VisionDuplicateScanner.fetchScopedPhotos(
            scope: scopeKind,
            selectedYear: selectedYear,
            selectedMonth: selectedMonth
        )
        guard result.count >= 2 else { return }

        isScanning = true
        hasCompletedScan = false
        clusters = []
        selectedIDs = []
        scanProgress = DuplicateScanProgress(completed: 0, total: result.count, phaseTitle: L10n.pick("Starting Vision scan…", ar: "جارٍ بدء فحص المكررات…"))

        let level = strictness
        let cachedSizes = libraryStore.allCachedFileSizesSnapshot()

        scanTask?.cancel()
        scanTask = Task {
            do {
                let output = try await VisionDuplicateScanner.scan(
                    fetchResult: result,
                    strictness: level,
                    cachedFileSizes: cachedSizes
                ) { progress in
                    Task { @MainActor in
                        scanProgress = progress
                    }
                }

                if !output.newlyComputedSizes.isEmpty {
                    libraryStore.mergeComputedFileSizes(output.newlyComputedSizes)
                }

                // Zero pre-selection by default so the user stays in full control.
                clusters = output.clusters
                selectedIDs = []
                isScanning = false
                hasCompletedScan = true
            } catch is CancellationError {
                isScanning = false
            } catch {
                isScanning = false
                errorMessage = error.localizedDescription
            }
        }
    }

    private func cancelScan() {
        HapticsManager.shared.buttonTap()
        scanTask?.cancel()
        scanTask = nil
        isScanning = false
    }

    private func addSelectedToTrashQueue() {
        let ids = Array(selectedIDs)
        guard !ids.isEmpty else { return }
        HapticsManager.shared.buttonTap()
        libraryStore.queueAssetsForTrash(ids)
        pruneHandledIDs(Set(ids))
        libraryStore.showDeletionBanner(
            L10n.pick(
                "Added \(L10n.countDuplicates(ids.count)) to Trash Queue.",
                ar: "تمت إضافة \(L10n.countDuplicates(ids.count)) إلى سلة المحذوفات."
            )
        )
    }

    private func batchDeleteSelected() {
        let ids = Array(selectedIDs)
        guard !ids.isEmpty else { return }
        Task {
            let outcome = await libraryStore.deleteSpecificAssets(ids, ledgerTitle: "Duplicate Cleanup")
            switch outcome {
            case .deleted:
                pruneHandledIDs(Set(ids))
            case .cancelled, .nothingToDelete:
                break
            case .failed(let msg):
                errorMessage = msg
            }
        }
    }

    private func pruneHandledIDs(_ removed: Set<String>) {
        selectedIDs.subtract(removed)
        clusters = clusters.compactMap { cluster in
            var remaining = cluster.items.filter { !removed.contains($0.id) }
            guard remaining.count >= 2 else { return nil }
            // If the original Best Shot was removed, promote the highest-ranked remaining shot cleanly.
            if !remaining.contains(where: \.isBestShot), let top = remaining.first {
                remaining[0] = DuplicateCandidate(
                    id: top.id,
                    pixelWidth: top.pixelWidth,
                    pixelHeight: top.pixelHeight,
                    fileSizeBytes: top.fileSizeBytes,
                    sharpnessScore: top.sharpnessScore,
                    creationDate: top.creationDate,
                    isBestShot: true
                )
            }
            return DuplicateCluster(id: remaining[0].id, items: remaining)
        }
    }
}

// MARK: - Duplicate Candidate Thumbnail Tile

private struct DuplicateCandidateTile: View {
    let candidate: DuplicateCandidate
    let isSelected: Bool
    let onToggleSelect: () -> Void
    let onInspect: () -> Void

    @Environment(\.displayScale) private var displayScale
    @State private var thumbnail: UIImage?
    @State private var requestID: PHImageRequestID = PHInvalidImageRequestID

    private let tileWidth: CGFloat = 132
    private let tileHeight: CGFloat = 166

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                Color(red: 0.12, green: 0.12, blue: 0.14)

                if let thumbnail {
                    Image(uiImage: thumbnail)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: tileWidth, height: tileHeight)
                        .clipped()
                } else {
                    ProgressView().controlSize(.mini).tint(.white.opacity(0.45))
                }
            }
            .frame(width: tileWidth, height: tileHeight)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(
                        isSelected
                            ? Color(red: 1.0, green: 0.28, blue: 0.34)
                            : (candidate.isBestShot ? Color(red: 0.20, green: 0.86, blue: 0.48) : Color.white.opacity(0.1)),
                        lineWidth: (isSelected || candidate.isBestShot) ? 2 : 0.75
                    )
            )
            .contentShape(Rectangle())
            .onTapGesture {
                onInspect()
            }
            .overlay(alignment: .topLeading) {
                if candidate.isBestShot {
                    Text(L10n.pick("BEST", ar: "الأفضل"))
                        .font(.system(size: 10, weight: .heavy, design: .rounded))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color(red: 0.20, green: 0.86, blue: 0.48), in: Capsule())
                        .padding(7)
                }
            }
            .overlay(alignment: .topTrailing) {
                Button(action: onToggleSelect) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 22, weight: .semibold))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(
                            isSelected ? .white : .white.opacity(0.85),
                            isSelected ? Color(red: 0.92, green: 0.22, blue: 0.28) : Color.black.opacity(0.55)
                        )
                        .padding(6)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isSelected ? L10n.pick("Unselect duplicate", ar: "إلغاء تحديد المكرر") : L10n.pick("Select for deletion", ar: "تحديد للحذف"))
            }

            HStack(spacing: 4) {
                Text(candidate.fileSizeBytes > 0 ? ByteSizeFormatter.format(candidate.fileSizeBytes) : "iCloud")
                    .font(.caption2.weight(.bold).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.88))
                Spacer()
                Text(candidate.resolutionLabel)
                    .font(.system(size: 9.5).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.5))
            }
            .frame(width: tileWidth)
        }
        .onAppear { loadThumbnail() }
        .onDisappear { cancelThumbnail() }
    }

    private func loadThumbnail() {
        guard thumbnail == nil else { return }
        let fetched = PHAsset.fetchAssets(withLocalIdentifiers: [candidate.id], options: nil)
        guard let asset = fetched.firstObject else { return }

        let pixelSize = MediaCacheManager.pixelSize(
            for: CGSize(width: tileWidth, height: tileHeight),
            displayScale: displayScale
        )
        requestID = MediaCacheManager.shared.requestGridThumbnail(for: asset, targetPixelSize: pixelSize) { img in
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

// MARK: - Full-Screen Inspection Sheet

private struct DuplicateInspectSheet: View {
    let assetID: String
    let libraryStore: PhotoLibraryStore

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var languageManager: AppLanguageManager
    @State private var isZoomed = false

    private var asset: PHAsset? {
        PHAsset.fetchAssets(withLocalIdentifiers: [assetID], options: nil).firstObject
    }

    var body: some View {
        let _ = languageManager.language
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                if let asset {
                    GeometryReader { geo in
                        MediaCardView(
                            asset: asset,
                            cardSize: geo.size,
                            isActive: true,
                            isVideoPaused: false,
                            libraryStore: libraryStore,
                            isZoomed: $isZoomed
                        )
                    }
                    .padding(10)
                } else {
                    ContentUnavailableView(L10n.pick("Photo Unavailable", ar: "الصورة غير متوفرة"), systemImage: "photo")
                }
            }
            .navigationTitle(L10n.pick("Inspect Photo", ar: "معاينة الصورة"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Color.black, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L10n.t("Done")) { dismiss() }
                        .fontWeight(.semibold)
                        .foregroundStyle(.white)
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}
