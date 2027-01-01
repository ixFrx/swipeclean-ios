import SwiftUI

private enum WaveFixedCountChoice: Hashable, Equatable {
    case preset(Int)
    case custom(Int)

    var count: Int {
        switch self {
        case .preset(let n), .custom(let n): return n
        }
    }
}

/// Full **Divide & Conquer Wave Planner** Mission Console accessible from ANY `MediaBucket`.
/// Splits giant buckets (e.g., 11,604 videos or 14,000 screenshots) cleanly by:
/// - **Percentage** (10% / 20% / 25% / 50%)
/// - **Count** (50 / 100 / 250 / 500 / Custom…)
/// - **Balanced Storage Weight GB** (2 GB / 5 GB / 10 GB)
/// - **By Folder** (Year / Month / Size Tier)
/// Persists mission checklists in `Documents/wave_plans.json`, supports per-wave preview in Grid/Swipe,
/// expandable Quality Studio customization, and launches `ActiveWaveRunnerView`.
struct WavePlannerView: View {
    let bucket: MediaBucket
    let libraryStore: PhotoLibraryStore

    @EnvironmentObject private var languageManager: AppLanguageManager

    @State private var backgroundManager = BatchBackgroundManager.shared
    @State private var queuePersistence = BatchQueuePersistenceStore()

    @State private var bucketAssetIDs: [String] = []
    @State private var splitCategory: WaveSplitCategory = .fixedCount
    @State private var selectedPercent: Int = 20
    @State private var fixedCountChoice: WaveFixedCountChoice = .preset(100)
    @State private var selectedGB: Double = 5.0
    @State private var selectedFolderGrouping: WaveFolderGrouping = .year
    @State private var sortMode: WaveSortMode = .largestFirst
    @State private var excludeAlreadyShrunk: Bool = true
    @State private var selectedPace: CompressionPaceMode = CompressionPaceMode.loadPersistedPreference()

    @State private var activePlan: WavePlan?
    @State private var isPlanPinned = false
    @State private var isBuildingPlan = true
    @State private var hasCompletedInitialLoad = false
    @State private var unfinishedSavedQueue: PersistedBatchQueueState?

    @State private var showCustomCountAlert = false
    @State private var customCountText = ""
    @State private var showTuningSheet = false
    @State private var activeWaveLaunch: ActiveWaveLaunch?
    @State private var previewBucketForGrid: MediaBucket?
    @State private var previewBucketForSwipe: MediaBucket?

    private var currentStrategy: WaveSplitStrategy {
        switch splitCategory {
        case .percentage: return .percentage(selectedPercent)
        case .fixedCount: return .fixedCount(fixedCountChoice.count)
        case .storageWeightGB: return .storageWeightGB(selectedGB)
        case .byFolder: return .byFolder(selectedFolderGrouping)
        }
    }

    private var thermalGuardBinding: Binding<Bool> {
        Binding(
            get: { libraryStore.compressionSettings.thermalCooldownGuard },
            set: { newVal in
                var copy = libraryStore.compressionSettings
                copy.thermalCooldownGuard = newVal
                libraryStore.updateCompressionSettings(copy)
            }
        )
    }

    private var keepRunningBinding: Binding<Bool> {
        Binding(
            get: { backgroundManager.keepRunningInBackground },
            set: { newVal in
                HapticsManager.shared.buttonTap()
                backgroundManager.keepRunningInBackground = newVal
            }
        )
    }

    var body: some View {
        let _ = languageManager.language
        ZStack {
            OLEDTheme.canvas.ignoresSafeArea()

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 18) {
                    if let unfinished = unfinishedSavedQueue {
                        resumeUnfinishedBanner(unfinished)
                    }

                    if let plan = activePlan {
                        missionProgressHeader(plan)
                    }

                    splitStrategyCard
                    controlsAndQualityCard
                    waveChecklistSection
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 36)
            }
        }
        .navigationTitle(L10n.pick("Divide & Conquer", ar: "تقسيم لدفعات"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Color.black, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    HapticsManager.shared.buttonTap()
                    togglePinPlan()
                } label: {
                    Image(systemName: isPlanPinned ? "pin.fill" : "pin")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(isPlanPinned ? OLEDTheme.cyanAccent : .white.opacity(0.8))
                }
                .accessibilityLabel(
                    isPlanPinned
                        ? L10n.pick("Unpin saved mission", ar: "إلغاء تثبيت الخطة")
                        : L10n.pick("Save mission checklist", ar: "حفظ خطة الدفعات")
                )
            }
        }
        .alert(L10n.pick("Custom Items Per Wave", ar: "عدد العناصر لكل دفعة"), isPresented: $showCustomCountAlert) {
            TextField(L10n.pick("e.g. 150", ar: "مثال: 150"), text: $customCountText)
                .keyboardType(.numberPad)
            Button(L10n.t("Apply")) {
                let normalized = L10n.westernDigits(customCountText).trimmingCharacters(in: .whitespacesAndNewlines)
                if let val = Int(normalized), val > 0 {
                    fixedCountChoice = .custom(val)
                    rebuildPlanFromSettings()
                }
            }
            Button(L10n.t("Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.pick("Enter how many items each wave should process.", ar: "أدخل عدد العناصر التي تُعالج في كل دفعة."))
        }
        .sheet(isPresented: $showTuningSheet) {
            CompressionTuningSheet(
                settings: Binding(
                    get: { libraryStore.compressionSettings },
                    set: { libraryStore.updateCompressionSettings($0) }
                ),
                mediaScope: bucket.effectiveMediaScope
            )
            .applyAppLanguage()
        }
        .fullScreenCover(item: $activeWaveLaunch) { launch in
            ActiveWaveRunnerView(
                launch: launch,
                libraryStore: libraryStore,
                onFinishedAll: {
                    activeWaveLaunch = nil
                    Task { await reloadSavedPlanProgress() }
                }
            )
            .applyAppLanguage()
        }
        .navigationDestination(item: $previewBucketForGrid) { subBucket in
            GridBrowserView(bucket: subBucket, libraryStore: libraryStore)
        }
        .navigationDestination(item: $previewBucketForSwipe) { subBucket in
            SwipeDeckView(bucket: subBucket, libraryStore: libraryStore)
        }
        .task {
            excludeAlreadyShrunk = libraryStore.compressionSettings.excludeAlreadyShrunkByDefault
            selectedPace = libraryStore.compressionSettings.paceMode
            unfinishedSavedQueue = await queuePersistence.load()
            await initializePlanner()
            hasCompletedInitialLoad = true
        }
        .onChange(of: libraryStore.compressionSettings.planningFingerprint) { _, _ in
            guard hasCompletedInitialLoad else { return }
            rebuildPlanFromSettings()
        }
    }

    // MARK: - Unfinished Batch Auto-Resume Banner

    private func resumeUnfinishedBanner(_ saved: PersistedBatchQueueState) -> some View {
        let completed = saved.completedCount
        let total = max(1, saved.totalCount)
        let resumeFrom = saved.nextResumeItemNumber

        return HStack(spacing: 12) {
            Image(systemName: "arrow.clockwise.circle.fill")
                .font(.title2)
                .foregroundStyle(OLEDTheme.cyanAccent)

            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.pick(
                    "Interrupted at \(L10n.num(completed)) of \(L10n.num(total))",
                    ar: "توقّف عند \(L10n.num(completed)) من \(L10n.num(total))"
                ))
                    .font(.subheadline.weight(.bold).monospacedDigit())
                    .foregroundStyle(.white)
                let savedStr = saved.totalSavedBytes > 0
                    ? L10n.pick(
                        "\(ByteSizeFormatter.format(saved.totalSavedBytes)) saved so far",
                        ar: "تم توفير \(ByteSizeFormatter.format(saved.totalSavedBytes)) حتى الآن"
                    )
                    : L10n.pick("\(L10n.num(saved.remainingCount)) left", ar: "متبقي \(L10n.num(saved.remainingCount))")
                Text("\(L10n.localizeBucketTitle(saved.scopeTitle ?? L10n.pick("Wave", ar: "دفعة"))) • \(savedStr)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.62))
            }

            Spacer(minLength: 4)

            Button(L10n.pick("Resume #\(L10n.num(resumeFrom))", ar: "استئناف #\(L10n.num(resumeFrom))")) {
                HapticsManager.shared.buttonTap()
                unfinishedSavedQueue = nil
                activeWaveLaunch = ActiveWaveLaunch(
                    title: saved.scopeTitle ?? L10n.pick("Resumed Wave", ar: "استئناف الدفعة"),
                    assetIDs: saved.orderedAssetIDs,
                    category: saved.category,
                    targetAlbumID: saved.targetAlbumID,
                    planID: saved.planID,
                    chunkID: saved.chunkID,
                    paceModeOverride: saved.paceMode,
                    respectSkipAlreadyShrunk: saved.respectSkipAlreadyShrunk,
                    resumedQueueState: saved
                )
            }
            .font(.caption.weight(.bold).monospacedDigit())
            .foregroundStyle(.black)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(OLEDTheme.cyanAccent, in: Capsule())
            .buttonStyle(.plain)

            Button {
                HapticsManager.shared.buttonTap()
                unfinishedSavedQueue = nil
                Task { await queuePersistence.clear() }
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white.opacity(0.55))
                    .padding(6)
                    .background(Color.white.opacity(0.08), in: Circle())
            }
            .buttonStyle(.plain)
        }
        .padding(13)
        .background(Color(red: 0.08, green: 0.11, blue: 0.13), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(OLEDTheme.cyanAccent.opacity(0.42), lineWidth: 1))
    }

    // MARK: - Mission Progress Header

    private func missionProgressHeader(_ plan: WavePlan) -> some View {
        let totalWaves = max(1, plan.chunks.count)
        let doneWaves = plan.completedWaveCount
        let fraction = min(1.0, Double(doneWaves) / Double(totalWaves))

        return VStack(alignment: .leading, spacing: 11) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.isArabic ? bucket.displayTitle : bucket.displayTitle.uppercased())
                        .font(.system(size: 10, weight: .bold))
                        .tracking(L10n.isArabic ? 0 : 0.8)
                        .foregroundStyle(bucket.accentColor)
                    Text(L10n.pick(
                        "\(L10n.num(doneWaves)) of \(L10n.num(plan.chunks.count)) Waves Complete",
                        ar: "اكتملت \(L10n.num(doneWaves)) من \(L10n.num(plan.chunks.count)) دفعات"
                    ))
                        .font(.headline.weight(.bold).monospacedDigit())
                        .foregroundStyle(.white)
                }

                Spacer()

                if plan.totalSavedBytes > 0 {
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(ByteSizeFormatter.format(plan.totalSavedBytes))
                            .font(.subheadline.weight(.heavy).monospacedDigit())
                            .foregroundStyle(OLEDTheme.emeraldAccent)
                        Text(L10n.pick("saved so far", ar: "تم توفيرها"))
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.5))
                    }
                } else {
                    Text(L10n.countItems(plan.totalItemCount))
                        .font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.75))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.white.opacity(0.09), in: Capsule())
                }
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.10))
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [OLEDTheme.cyanAccent, OLEDTheme.emeraldAccent],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: max(doneWaves > 0 ? 8 : 0, geo.size.width * fraction))
                }
            }
            .frame(height: 6)

            if isPlanPinned {
                Label(L10n.pick("Mission checklist pinned & auto-saved", ar: "الخطة مثبّتة ومحفوظة تلقائياً"), systemImage: "pin.fill")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(OLEDTheme.cyanAccent.opacity(0.9))
            }
        }
        .padding(15)
        .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(bucket.accentColor.opacity(0.32), lineWidth: 1))
    }

    // MARK: - Split Strategy Picker

    private var splitStrategyCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.pick("SPLIT STRATEGY", ar: "طريقة التقسيم"))
                .font(.caption2.weight(.bold))
                .tracking(L10n.isArabic ? 0 : 0.8)
                .foregroundStyle(.white.opacity(0.48))

            Picker(L10n.pick("Split Mode", ar: "طريقة التقسيم"), selection: $splitCategory) {
                ForEach(WaveSplitCategory.allCases) { cat in
                    Text(cat.title).tag(cat)
                }
            }
            .pickerStyle(.segmented)
            .onChange(of: splitCategory) { _, _ in
                guard hasCompletedInitialLoad else { return }
                HapticsManager.shared.buttonTap()
                rebuildPlanFromSettings()
            }

            // Contextual Quick Chips
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    switch splitCategory {
                    case .percentage:
                        ForEach([10, 20, 25, 50], id: \.self) { pct in
                            strategyChip("\(pct)% (\(L10n.countWaves(100 / pct)))", selected: selectedPercent == pct) {
                                selectedPercent = pct
                                rebuildPlanFromSettings()
                            }
                        }

                    case .fixedCount:
                        let maxItems = bucketAssetIDs.count
                        let visiblePresets = [50, 100, 250, 500].filter { maxItems == 0 || $0 <= maxItems }
                        ForEach(visiblePresets, id: \.self) { cnt in
                            strategyChip(L10n.countItems(cnt), selected: fixedCountChoice == .preset(cnt)) {
                                fixedCountChoice = .preset(cnt)
                                rebuildPlanFromSettings()
                            }
                        }
                        let isCustomSelected: Bool = {
                            if case .custom = fixedCountChoice { return true }
                            return false
                        }()
                        let customTitle: String = {
                            if case .custom(let n) = fixedCountChoice { return L10n.pick("Custom: \(L10n.num(n))", ar: "مخصص: \(L10n.num(n))") }
                            return L10n.pick("Custom…", ar: "مخصص…")
                        }()
                        strategyChip(customTitle, selected: isCustomSelected, highlight: true) {
                            customCountText = "\(fixedCountChoice.count)"
                            showCustomCountAlert = true
                        }

                    case .storageWeightGB:
                        ForEach([2.0, 5.0, 10.0], id: \.self) { gb in
                            strategyChip(L10n.pick("\(Int(gb)) GB / wave", ar: "\(Int(gb)) GB / دفعة"), selected: selectedGB == gb) {
                                selectedGB = gb
                                rebuildPlanFromSettings()
                            }
                        }

                    case .byFolder:
                        ForEach(WaveFolderGrouping.allCases) { grp in
                            strategyChip(L10n.pick("By \(grp.title)", ar: "حسب \(grp.title)"), selected: selectedFolderGrouping == grp) {
                                selectedFolderGrouping = grp
                                rebuildPlanFromSettings()
                            }
                        }
                    }
                }
            }

            Divider().background(Color.white.opacity(0.08))

            // Sort Mode Picker
            HStack {
                Text(L10n.pick("Wave Ordering", ar: "ترتيب الدفعات"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.65))
                Spacer()
                Menu {
                    ForEach(WaveSortMode.availableModes(for: bucket.effectiveMediaScope)) { mode in
                        Button {
                            HapticsManager.shared.buttonTap()
                            sortMode = mode
                            rebuildPlanFromSettings()
                        } label: {
                            if sortMode == mode {
                                Label(mode.title, systemImage: "checkmark")
                            } else {
                                Text(mode.title)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text(sortMode.title)
                            .font(.caption.weight(.bold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2)
                    }
                    .foregroundStyle(sortMode == .bloatRateFirst ? OLEDTheme.amberAccent : OLEDTheme.cyanAccent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        (sortMode == .bloatRateFirst ? OLEDTheme.amberAccent : OLEDTheme.cyanAccent).opacity(0.14),
                        in: Capsule()
                    )
                }
            }
        }
        .padding(14)
        .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))
    }

    private func strategyChip(_ title: String, selected: Bool, highlight: Bool = false, action: @escaping () -> Void) -> some View {
        Button {
            HapticsManager.shared.buttonTap()
            action()
        } label: {
            Text(title)
                .font(.caption.weight(.bold).monospacedDigit())
                .foregroundStyle(selected ? .black : (highlight ? OLEDTheme.cyanAccent : .white))
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(
                    selected
                        ? OLEDTheme.cyanAccent
                        : (highlight ? OLEDTheme.cyanAccent.opacity(0.14) : Color.white.opacity(0.10)),
                    in: Capsule()
                )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Controls & Expandable Compression Studio Drawer

    private var controlsAndQualityCard: some View {
        VStack(spacing: 11) {
            Toggle(isOn: $excludeAlreadyShrunk) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.pick("Exclude Already Shrunk Items", ar: "استبعاد العناصر المضغوطة مسبقاً"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                    Text(L10n.pick("Automatically skips SwipeClean compressed outputs.", ar: "يتخطى تلقائياً النسخ التي ضغطها SwipeClean."))
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.54))
                }
            }
            .tint(OLEDTheme.emeraldAccent)
            .onChange(of: excludeAlreadyShrunk) { _, _ in
                guard hasCompletedInitialLoad else { return }
                rebuildPlanFromSettings()
            }

            Divider().background(Color.white.opacity(0.08))

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(L10n.pick("Compression Pace", ar: "سرعة الضغط"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                    Spacer()
                    Text(selectedPace == .steady ? L10n.pick("Cooler & Safer", ar: "أبرد وأكثر أماناً") : L10n.pick("Full Speed", ar: "أقصى سرعة"))
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(selectedPace == .steady ? OLEDTheme.emeraldAccent : OLEDTheme.cyanAccent)
                }

                Picker(L10n.pick("Compression Pace", ar: "سرعة الضغط"), selection: Binding(
                    get: { selectedPace },
                    set: { newPace in
                        HapticsManager.shared.buttonTap()
                        selectedPace = newPace
                        newPace.persistToUserDefaults()
                        var copy = libraryStore.compressionSettings
                        copy.paceMode = newPace
                        libraryStore.updateCompressionSettings(copy)
                    }
                )) {
                    ForEach(CompressionPaceMode.allCases) { pace in
                        Text(pace.badgeTitle).tag(pace)
                    }
                }
                .pickerStyle(.segmented)
            }

            Divider().background(Color.white.opacity(0.08))

            Toggle(isOn: thermalGuardBinding) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.pick("Thermal Cooldown Guard", ar: "الحماية الحرارية"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                    Text(L10n.pick("Auto-pauses briefly if iPhone gets hot, then resumes smoothly.", ar: "يتوقف مؤقتاً إذا سخن الآيفون ثم يستأنف بسلاسة."))
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.54))
                }
            }
            .tint(OLEDTheme.amberAccent)

            Divider().background(Color.white.opacity(0.08))

            Toggle(isOn: keepRunningBinding) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.pick("Keep Running in Background", ar: "متابعة العمل في الخلفية"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                    Text(L10n.pick("Continues while locked or switching apps (never pauses your music).", ar: "يستمر أثناء قفل الشاشة أو التبديل بين التطبيقات دون إيقاف الصوتيات."))
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.54))
                }
            }
            .tint(OLEDTheme.cyanAccent)

            Divider().background(Color.white.opacity(0.08))

            Button {
                HapticsManager.shared.buttonTap()
                showTuningSheet = true
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(OLEDTheme.cyanAccent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.pick("Quality Settings", ar: "إعدادات الجودة"))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                        Text(libraryStore.compressionSettings.summaryTag(for: bucket.effectiveMediaScope))
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.55))
                    }
                    Spacer()
                    Image(systemName: "chevron.forward")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white.opacity(0.32))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(14)
        .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))
    }

    // MARK: - Wave Checklist Cards

    private var waveChecklistSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L10n.pick("MISSION WAVES", ar: "دفعات المهمة"))
                    .font(.caption2.weight(.bold))
                    .tracking(L10n.isArabic ? 0 : 0.8)
                    .foregroundStyle(.white.opacity(0.48))
                Spacer()
                if let plan = activePlan {
                    Text(L10n.countWaves(plan.chunks.count))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.48))
                }
            }
            .padding(.horizontal, 4)

            if isBuildingPlan {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small).tint(OLEDTheme.cyanAccent)
                    Text(L10n.pick("Calculating balanced waves…", ar: "جارٍ حساب الدفعات المتوازنة…"))
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.62))
                }
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 28)
            } else if let plan = activePlan, !plan.chunks.isEmpty {
                LazyVStack(spacing: 10) {
                    ForEach(plan.chunks) { chunk in
                        waveChunkCard(chunk, plan: plan)
                    }
                }
            } else {
                ContentUnavailableView(
                    L10n.pick("All Items Already Optimized", ar: "جميع العناصر مضغوطة مسبقاً"),
                    systemImage: "checkmark.seal.fill",
                    description: Text(L10n.pick(
                        "No unshrunk items remain in this bucket. Toggle off \"Exclude Already Shrunk Items\" to include previous outputs.",
                        ar: "لا توجد عناصر غير مضغوطة في هذا المجلد. أوقف خيار «استبعاد العناصر المضغوطة مسبقاً» لتضمينها."
                    ))
                )
                .foregroundStyle(.white)
                .padding(.vertical, 16)
            }
        }
    }

    private func waveChunkCard(_ chunk: WaveChunk, plan: WavePlan) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(chunk.displayTitle)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)

                    HStack(spacing: 6) {
                        Text(L10n.countItems(chunk.assetIDs.count))
                        if chunk.totalBytes > 0 {
                            Text("•")
                            Text(ByteSizeFormatter.format(chunk.totalBytes))
                        }
                        if sortMode == .bloatRateFirst, let rate = chunk.averageVideoBloatRateMBPerMin {
                            Text("•")
                            Text(AssetMetadataRecord.formatBloatRate(rate))
                                .foregroundStyle(OLEDTheme.amberAccent)
                        } else if chunk.estimatedSavingsBytes > 1_000_000 && !chunk.status.isCompleted {
                            Text("•")
                            Text(L10n.pick(
                                "Est. ~\(ByteSizeFormatter.format(chunk.estimatedSavingsBytes))",
                                ar: "توفير ~\(ByteSizeFormatter.format(chunk.estimatedSavingsBytes))"
                            ))
                                .foregroundStyle(OLEDTheme.emeraldAccent)
                        }
                    }
                    .font(.caption.monospacedDigit().weight(.medium))
                    .foregroundStyle(.white.opacity(0.65))
                }

                Spacer(minLength: 4)

                statusBadge(for: chunk)
            }

            HStack(spacing: 8) {
                Button {
                    launchWave(chunk: chunk, plan: plan)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: chunk.status.isCompleted ? "arrow.clockwise" : "play.fill")
                            .font(.caption.weight(.bold))
                        Text(chunk.status.isCompleted ? L10n.pick("Re-Run", ar: "إعادة") : L10n.pick("Run Wave", ar: "بدء الدفعة"))
                            .font(.caption.weight(.bold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .foregroundStyle(chunk.status.isCompleted ? .white : .black)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(
                        chunk.status.isCompleted ? Color.white.opacity(0.12) : OLEDTheme.cyanAccent,
                        in: Capsule()
                    )
                }
                .buttonStyle(.plain)

                Button {
                    HapticsManager.shared.buttonTap()
                    previewBucketForGrid = makeWavePreviewBucket(chunk: chunk)
                } label: {
                    Label(L10n.t("Grid"), systemImage: "square.grid.3x3")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.84))
                        .padding(.horizontal, 11)
                        .padding(.vertical, 9)
                        .background(Color.white.opacity(0.09), in: Capsule())
                }
                .buttonStyle(.plain)

                Button {
                    HapticsManager.shared.buttonTap()
                    previewBucketForSwipe = makeWavePreviewBucket(chunk: chunk)
                } label: {
                    Label(L10n.t("Swipe"), systemImage: "hand.draw")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.84))
                        .padding(.horizontal, 11)
                        .padding(.vertical, 9)
                        .background(Color.white.opacity(0.09), in: Capsule())
                }
                .buttonStyle(.plain)

                Spacer(minLength: 0)
            }
        }
        .padding(14)
        .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(
                    chunk.status.isCompleted ? OLEDTheme.emeraldAccent.opacity(0.35) : OLEDTheme.hairline,
                    lineWidth: 1
                )
        )
    }

    @ViewBuilder
    private func statusBadge(for chunk: WaveChunk) -> some View {
        switch chunk.status {
        case .ready:
            Text(L10n.pick("Ready", ar: "جاهز"))
                .font(.caption2.weight(.bold))
                .foregroundStyle(OLEDTheme.cyanAccent)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(OLEDTheme.cyanAccent.opacity(0.15), in: Capsule())

        case .paused(let done):
            let pct = chunk.assetIDs.isEmpty ? 0 : Int((Double(done) / Double(chunk.assetIDs.count) * 100).rounded())
            Text(L10n.pick("Paused (\(pct)%)", ar: "متوقف (\(pct)%)"))
                .font(.caption2.weight(.bold).monospacedDigit())
                .foregroundStyle(OLEDTheme.amberAccent)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(OLEDTheme.amberAccent.opacity(0.16), in: Capsule())

        case .completed(_, _, let savedBytes):
            let label = savedBytes > 0
                ? L10n.pick("Done ✓ -\(ByteSizeFormatter.format(savedBytes))", ar: "تم ✓ \(L10n.ltr("-\(ByteSizeFormatter.format(savedBytes))"))")
                : L10n.pick("Done ✓", ar: "تم ✓")
            Text(label)
                .font(.caption2.weight(.bold).monospacedDigit())
                .foregroundStyle(OLEDTheme.emeraldAccent)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(OLEDTheme.emeraldAccent.opacity(0.16), in: Capsule())
        }
    }

    // MARK: - Plan Lifecycle

    private func initializePlanner() async {
        isBuildingPlan = true
        if let registered = libraryStore.registeredAssetIDs(forBucketID: bucket.id) {
            bucketAssetIDs = registered
        } else {
            let out = await libraryStore.buildBucketTelemetry(for: bucket)
            bucketAssetIDs = out.assetIDs
        }

        if let saved = await libraryStore.wavePlanStore.plan(for: bucket.id) {
            activePlan = saved
            isPlanPinned = true
            sortMode = saved.sortMode
            excludeAlreadyShrunk = saved.excludeAlreadyShrunk
            switch saved.strategy {
            case .percentage(let p): splitCategory = .percentage; selectedPercent = p
            case .fixedCount(let c):
                splitCategory = .fixedCount
                fixedCountChoice = [50, 100, 250, 500].contains(c) ? .preset(c) : .custom(c)
            case .storageWeightGB(let gb): splitCategory = .storageWeightGB; selectedGB = gb
            case .byFolder(let g): splitCategory = .byFolder; selectedFolderGrouping = g
            }
            isBuildingPlan = false
            return
        }

        await buildPlanAsync()
    }

    private func rebuildPlanFromSettings() {
        Task { await buildPlanAsync() }
    }

    private func buildPlanAsync() async {
        isBuildingPlan = true
        let plan = await WavePlanBuilder.buildPlan(
            bucket: bucket,
            assetIDs: bucketAssetIDs,
            strategy: currentStrategy,
            sortMode: sortMode,
            excludeAlreadyShrunk: excludeAlreadyShrunk,
            settings: libraryStore.compressionSettings,
            metadataByID: libraryStore.allMetadataSnapshot(),
            compressedOutputIDs: libraryStore.compressedOutputIDsSnapshot(),
            excludedAssetIDs: libraryStore.trashQueueSet
        )
        activePlan = plan
        if isPlanPinned {
            await libraryStore.wavePlanStore.savePlan(plan)
        }
        isBuildingPlan = false
    }

    private func reloadSavedPlanProgress() async {
        if let saved = await libraryStore.wavePlanStore.plan(for: bucket.id) {
            activePlan = saved
            isPlanPinned = true
        }
    }

    private func togglePinPlan() {
        guard let plan = activePlan else { return }
        if isPlanPinned {
            isPlanPinned = false
            Task { await libraryStore.wavePlanStore.removePlan(for: bucket.id) }
        } else {
            isPlanPinned = true
            Task { await libraryStore.wavePlanStore.savePlan(plan) }
        }
    }

    private func launchWave(chunk: WaveChunk, plan: WavePlan) {
        HapticsManager.shared.buttonTap()
        // Persist mission plan automatically when running a wave so progress survives restarts!
        isPlanPinned = true
        Task { await libraryStore.wavePlanStore.savePlan(plan) }

        activeWaveLaunch = ActiveWaveLaunch(
            title: "\(bucket.displayTitle) • \(chunk.displayTitle)",
            assetIDs: chunk.assetIDs,
            category: plan.category,
            targetAlbumID: plan.targetAlbumID,
            planID: plan.id,
            chunkID: chunk.id,
            paceModeOverride: selectedPace,
            respectSkipAlreadyShrunk: excludeAlreadyShrunk
        )
    }

    private func makeWavePreviewBucket(chunk: WaveChunk) -> MediaBucket {
        let previewID = "sub:\(bucket.id):wave:\(chunk.index)"
        libraryStore.registerAssetIDs(chunk.assetIDs, forBucketID: previewID)
        return MediaBucket(
            id: previewID,
            title: "\(bucket.displayTitle) • \(chunk.displayTitle)",
            subtitle: L10n.countItems(chunk.assetIDs.count),
            breadcrumb: "\(bucket.displayTitle) › \(chunk.displayTitle)",
            icon: bucket.icon,
            accentHex: bucket.accentHex,
            bucketKind: .subFolder,
            albumIdentifier: bucket.albumIdentifier,
            appliedDimensions: Set(SegregationDimension.allCases),
            depth: MediaBucket.maxDepth,
            mediaScopeHint: bucket.effectiveMediaScope
        )
    }
}
