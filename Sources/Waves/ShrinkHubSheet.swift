import SwiftUI

private enum ShrinkHubMode: String, CaseIterable, Identifiable {
    case quickShrink
    case splitIntoWaves

    var id: String { rawValue }
    var title: String {
        switch self {
        case .quickShrink: return L10n.t("Quick Shrink")
        case .splitIntoWaves: return L10n.t("Split Into Waves")
        }
    }
}

/// Explicit single-source-of-truth selection enum for Quick-Select chips.
/// Guarantees ONLY ONE chip can ever highlight at a time (e.g., tapping `25%` when 25% == 100
/// highlights ONLY `25%`, never `100`; tapping `All` when total == 50 highlights ONLY `All`).
enum QuickSelectChoice: Hashable, Equatable {
    case count(Int)      // e.g. 10, 50, 100, 250, 500
    case percent(Int)    // e.g. 10, 20, 25, 50
    case all
    case custom(Int)

    func resolvedCount(total: Int) -> Int {
        guard total > 0 else { return 0 }
        switch self {
        case .count(let n):
            return min(max(1, n), total)
        case .percent(let pct):
            let computed = Int((Double(total) * (Double(pct) / 100.0)).rounded())
            return min(max(1, computed), total)
        case .all:
            return total
        case .custom(let n):
            return min(max(1, n), total)
        }
    }
}

private enum WavePresetChip: Hashable, Equatable {
    case percent(Int)
    case count(Int)
    case storageGB(Double)
    case customCount(Int)

    var strategy: WaveSplitStrategy {
        switch self {
        case .percent(let pct): return .percentage(pct)
        case .count(let n), .customCount(let n): return .fixedCount(n)
        case .storageGB(let gb): return .storageWeightGB(gb)
        }
    }
}

/// Unified, plain-English **Shrink Hub Sheet** opened by tapping the primary accent button
/// inside `BucketDetailView`. Combines **Quick Shrink** and **Split Into Waves (Divide & Conquer)**
/// cleanly under one 2-segment switcher, with:
/// - Exact single-selection `QuickSelectChoice` chips (zero multi-chip highlighting!)
/// - **Compression Pace** selector (`Steady` Recommended vs `Fast`, auto-defaulting to `Steady` for large batches)
/// - Media-type-accurate collapsible Quality & Safety settings (including optional auto-pause originals flush)
/// - Crystal-clear `Current Size → Est. After Size (save ~X)` previews.
struct ShrinkHubSheet: View {
    let bucket: MediaBucket
    let assetIDs: [String]
    let mediaScope: CompressionMediaScope
    let libraryStore: PhotoLibraryStore
    let onDidFinishWork: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var languageManager: AppLanguageManager

    @State private var backgroundManager = BatchBackgroundManager.shared
    @State private var mode: ShrinkHubMode = .quickShrink

    // Quick Shrink state (explicit single source of truth!)
    @State private var selectedChoice: QuickSelectChoice = .count(50)
    @State private var quickSortMode: WaveSortMode = .largestFirst
    @State private var skipAlreadyShrunk: Bool = true
    @State private var sortedEligibleIDs: [String] = []
    @State private var totalBucketLivePhotoCount: Int = 0
    @State private var excludedLivePhotoCount: Int = 0
    @State private var excludedAlreadyShrunkCount: Int = 0
    @State private var excludedAlreadyLeanCount: Int = 0
    @State private var isPreparingEligible = true

    // Compression Pace state
    @State private var selectedPace: CompressionPaceMode = CompressionPaceMode.loadPersistedPreference()
    @State private var userExplicitlyChosePaceInSession = false

    // Split Into Waves state
    @State private var waveChip: WavePresetChip = .count(100)
    @State private var waveSortMode: WaveSortMode = .largestFirst
    @State private var activePlan: WavePlan?
    @State private var isBuildingPlan = false

    // Shared UI state
    @State private var isQualityExpanded = false
    @State private var hasCompletedInitialLoad = false
    @State private var showFullTuningSheet = false
    @State private var showCustomQuickCountAlert = false
    @State private var customQuickCountText = ""
    @State private var showCustomWaveCountAlert = false
    @State private var customWaveCountText = ""
    @State private var activeLaunch: ActiveWaveLaunch?

    private static let presetQuickCounts = [10, 50, 100, 250, 500]

    init(
        bucket: MediaBucket,
        assetIDs: [String],
        mediaScope: CompressionMediaScope,
        libraryStore: PhotoLibraryStore,
        onDidFinishWork: (() -> Void)? = nil
    ) {
        self.bucket = bucket
        self.assetIDs = assetIDs
        self.mediaScope = mediaScope
        self.libraryStore = libraryStore
        self.onDidFinishWork = onDidFinishWork
    }

    private var isVideoHeavyScope: Bool {
        mediaScope == .videosOnly || mediaScope == .screenRecordingsOnly
    }

    private var resolvedQuickCount: Int {
        selectedChoice.resolvedCount(total: sortedEligibleIDs.count)
    }

    private var effectiveSelectedIDs: [String] {
        Array(sortedEligibleIDs.prefix(resolvedQuickCount))
    }

    private var isLargeBatchSelected: Bool {
        let count = mode == .quickShrink ? resolvedQuickCount : sortedEligibleIDs.count
        return isVideoHeavyScope ? (count > 50) : (count > 200)
    }

    private var quickEstimate: (currentBytes: Int64, estimatedSaveBytes: Int64, averageVideoBloatRate: Double?) {
        let meta = libraryStore.allMetadataSnapshot()
        let shrunkIDs = libraryStore.compressedOutputIDsSnapshot()
        let settings = libraryStore.compressionSettings
        let skipShrunk = skipAlreadyShrunk
        var current: Int64 = 0
        var save: Int64 = 0
        var videoBytesSum: Int64 = 0
        var videoDurSum: TimeInterval = 0
        var videoCount = 0
        for id in effectiveSelectedIDs {
            if let rec = meta[id] {
                current += rec.fileSizeBytes
                if rec.isVideo && rec.fileSizeBytes > 0 && rec.duration.isFinite && rec.duration > 0 {
                    videoCount += 1
                    videoBytesSum += rec.fileSizeBytes
                    videoDurSum += rec.duration
                }
                let plan = CompressionPlanner.plan(
                    record: rec,
                    isAlreadyShrunk: shrunkIDs.contains(id),
                    settings: settings,
                    respectSkipAlreadyShrunk: skipShrunk
                )
                if case .willCompress(let estOut, _, _) = plan, rec.fileSizeBytes > 0 {
                    save += max(0, rec.fileSizeBytes - estOut)
                }
            }
        }
        let avgRate = videoCount > 0
            ? AssetMetadataRecord.computeVideoBloatRateMBPerMin(fileSizeBytes: videoBytesSum, durationSeconds: videoDurSum)
            : nil
        return (current, min(current, save), avgRate)
    }

    private var livePhotoModeBinding: Binding<LivePhotoHandlingMode> {
        Binding(
            get: { libraryStore.compressionSettings.livePhotoMode },
            set: { newMode in
                HapticsManager.shared.buttonTap()
                var copy = libraryStore.compressionSettings
                copy.livePhotoMode = newMode
                libraryStore.updateCompressionSettings(copy)
            }
        )
    }

    private var excludedSummaryCaption: String? {
        var parts: [String] = []
        if excludedLivePhotoCount > 0 {
            parts.append(
                L10n.pick(
                    "\(L10n.countLivePhotos(excludedLivePhotoCount)) excluded by setting",
                    ar: "تم استبعاد \(L10n.countLivePhotos(excludedLivePhotoCount)) حسب الإعداد"
                )
            )
        }
        if excludedAlreadyLeanCount > 0 {
            parts.append(
                L10n.pick(
                    "\(L10n.num(excludedAlreadyLeanCount)) already lean",
                    ar: "\(L10n.num(excludedAlreadyLeanCount)) بحجم مثالي مسبقاً"
                )
            )
        }
        if excludedAlreadyShrunkCount > 0 {
            parts.append(
                L10n.pick(
                    "\(L10n.num(excludedAlreadyShrunkCount)) already shrunk",
                    ar: "\(L10n.num(excludedAlreadyShrunkCount)) مضغوط مسبقاً"
                )
            )
        }
        guard !parts.isEmpty else { return nil }
        if excludedLivePhotoCount > 0 {
            return parts.joined(separator: " • ") + L10n.pick(" • Change below", ar: " • غيّر الإعداد أدناه")
        }
        return parts.joined(separator: " • ") + L10n.pick(" excluded automatically", ar: " — مستبعد تلقائياً")
    }

    private var settingsBinding: Binding<CompressionSettings> {
        Binding(
            get: { libraryStore.compressionSettings },
            set: { libraryStore.updateCompressionSettings($0) }
        )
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

    private var autoPauseFlushBinding: Binding<AutoPauseFlushInterval> {
        Binding(
            get: { libraryStore.compressionSettings.autoPauseFlushInterval },
            set: { newVal in
                HapticsManager.shared.buttonTap()
                var copy = libraryStore.compressionSettings
                copy.autoPauseFlushInterval = newVal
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
        NavigationStack {
            ZStack {
                OLEDTheme.canvas.ignoresSafeArea()

                VStack(spacing: 0) {
                    // Clean 2-segment switcher at the top
                    Picker(L10n.pick("Shrink Mode", ar: "وضع الضغط"), selection: $mode) {
                        ForEach(ShrinkHubMode.allCases) { tab in
                            Text(tab.title).tag(tab)
                        }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Color(red: 0.055, green: 0.055, blue: 0.068))

                    ScrollView(showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 18) {
                            if mode == .quickShrink {
                                quickShrinkContent
                            } else {
                                splitIntoWavesContent
                            }
                        }
                        .padding(16)
                        .padding(.bottom, 20)
                    }
                }
            }
            .navigationTitle(L10n.pick("Shrink \(bucket.displayTitle)", ar: "ضغط \(bucket.displayTitle)"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Color.black, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L10n.t("Close")) { dismiss() }
                        .fontWeight(.semibold)
                        .foregroundStyle(.white)
                }
            }
        }
        .preferredColorScheme(.dark)
        .presentationDetents([.large])
        .alert(L10n.pick("Custom Item Count", ar: "عدد عناصر مخصص"), isPresented: $showCustomQuickCountAlert) {
            TextField(L10n.pick("e.g. 320", ar: "مثال: 320"), text: $customQuickCountText)
                .keyboardType(.numberPad)
            Button(L10n.t("Apply")) {
                let normalized = L10n.westernDigits(customQuickCountText).trimmingCharacters(in: .whitespacesAndNewlines)
                if let val = Int(normalized), val > 0 {
                    let clamped = min(val, max(1, sortedEligibleIDs.count))
                    selectedChoice = .custom(clamped)
                    applyRecommendedPaceIfNotOverridden()
                }
            }
            Button(L10n.t("Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.pick(
                "Type how many of the largest items (up to \(L10n.num(sortedEligibleIDs.count))) to shrink.",
                ar: "أدخل عدد أكبر العناصر التي تريد ضغطها (حتى \(L10n.num(sortedEligibleIDs.count)))."
            ))
        }
        .alert(L10n.pick("Custom Items Per Wave", ar: "عدد العناصر لكل دفعة"), isPresented: $showCustomWaveCountAlert) {
            TextField(L10n.pick("e.g. 200", ar: "مثال: 200"), text: $customWaveCountText)
                .keyboardType(.numberPad)
            Button(L10n.t("Apply")) {
                let normalized = L10n.westernDigits(customWaveCountText).trimmingCharacters(in: .whitespacesAndNewlines)
                if let val = Int(normalized), val > 0 {
                    waveChip = .customCount(val)
                    Task { await buildWavePlan() }
                }
            }
            Button(L10n.t("Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.pick("Type how many items each wave should process.", ar: "أدخل عدد العناصر التي تُعالج في كل دفعة."))
        }
        .sheet(isPresented: $showFullTuningSheet) {
            CompressionTuningSheet(
                settings: settingsBinding,
                mediaScope: mediaScope
            )
            .applyAppLanguage()
        }
        .fullScreenCover(item: $activeLaunch) { launch in
            ActiveWaveRunnerView(
                launch: launch,
                libraryStore: libraryStore,
                onFinishedAll: {
                    activeLaunch = nil
                    onDidFinishWork?()
                    Task {
                        await libraryStore.refreshUnfinishedBatchQueue()
                        await reloadSavedWavePlan()
                        if mode == .quickShrink {
                            dismiss()
                        }
                    }
                }
            )
            .applyAppLanguage()
        }
        .task {
            skipAlreadyShrunk = libraryStore.compressionSettings.excludeAlreadyShrunkByDefault
            selectedPace = libraryStore.compressionSettings.paceMode
            await prepareQuickShrinkList()
            await initializeWavePlan()
            hasCompletedInitialLoad = true
        }
        .onChange(of: skipAlreadyShrunk) { _, _ in
            guard hasCompletedInitialLoad else { return }
            Task {
                await prepareQuickShrinkList()
                await buildWavePlan()
            }
        }
        .onChange(of: libraryStore.compressionSettings.planningFingerprint) { _, _ in
            guard hasCompletedInitialLoad else { return }
            Task {
                await prepareQuickShrinkList()
                await buildWavePlan()
            }
        }
        .onChange(of: selectedChoice) { _, _ in
            applyRecommendedPaceIfNotOverridden()
        }
    }

    // MARK: - Live Photo Handling Card (Visible Immediately When Bucket Contains Live Photos)

    private var livePhotoHandlingCard: some View {
        let currentMode = libraryStore.compressionSettings.livePhotoMode
        let accent: Color = {
            switch currentMode {
            case .skip: return OLEDTheme.cyanAccent
            case .shrinkKeepMotion: return OLEDTheme.emeraldAccent
            case .convertToStill: return OLEDTheme.amberAccent
            }
        }()

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(L10n.pick("Live Photo Handling", ar: "التعامل مع الصور الحية"), systemImage: currentMode.systemImage)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                Spacer()
                Text(L10n.pick("\(L10n.num(totalBucketLivePhotoCount)) in folder", ar: "\(L10n.num(totalBucketLivePhotoCount)) في المجلد"))
                    .font(.caption2.weight(.bold).monospacedDigit())
                    .foregroundStyle(accent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(accent.opacity(0.15), in: Capsule())
            }

            Picker(L10n.pick("Live Photo Handling", ar: "التعامل مع الصور الحية"), selection: livePhotoModeBinding) {
                ForEach(LivePhotoHandlingMode.allCases) { mode in
                    Text(mode.shortTitle).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            if currentMode == .convertToStill {
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .foregroundStyle(OLEDTheme.amberAccent)
                        .padding(.top, 1)
                    Text(L10n.pick(
                        "Converts Live Photos to crisp still HEIC (max savings, often -75%). Motion clips are omitted on the new copy; originals stay safe until flushed.",
                        ar: "يحوّل الصور الحية إلى صور HEIC ثابتة واضحة (توفير أقصى يصل إلى 75%). لا تشمل النسخة الجديدة الحركة، وتبقى الأصول آمنة حتى تحذفها."
                    ))
                        .font(.caption2)
                        .foregroundStyle(OLEDTheme.amberAccent.opacity(0.95))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(OLEDTheme.amberAccent.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else {
                Text(currentMode.subtitle)
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.62))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(accent.opacity(0.24), lineWidth: 1))
    }

    // MARK: - Compression Pace Selector (Shared in BOTH Quick Shrink & Split Into Waves)

    private var compressionPaceCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L10n.pick("Compression Pace", ar: "سرعة الضغط"))
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                Spacer()
                if isLargeBatchSelected && selectedPace == .steady {
                    Text(L10n.pick("Auto-selected for large batch", ar: "اختيار تلقائي للدفعات الكبيرة"))
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(OLEDTheme.emeraldAccent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(OLEDTheme.emeraldAccent.opacity(0.14), in: Capsule())
                }
            }

            HStack(spacing: 10) {
                paceOptionCard(
                    pace: .steady,
                    title: L10n.pick("Steady", ar: "هادئ وآمن"),
                    badge: L10n.pick("Recommended", ar: "موصى به"),
                    detail: L10n.pick("Cooler & safer • Smart breathers", ar: "أبرد وأكثر أماناً • فترات راحة ذكية")
                )
                paceOptionCard(
                    pace: .fast,
                    title: L10n.pick("Fast", ar: "سريع"),
                    badge: L10n.pick("Full Speed", ar: "أقصى سرعة"),
                    detail: L10n.pick("Best for small 10–50 batches", ar: "مثالي للدفعات الصغيرة (10–50)")
                )
            }
        }
        .padding(14)
        .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))
    }

    private func paceOptionCard(
        pace: CompressionPaceMode,
        title: String,
        badge: String,
        detail: String
    ) -> some View {
        let isSelected = (selectedPace == pace)
        let accent = (pace == .steady) ? OLEDTheme.emeraldAccent : OLEDTheme.cyanAccent

        return Button {
            HapticsManager.shared.buttonTap()
            selectedPace = pace
            userExplicitlyChosePaceInSession = true
            pace.persistToUserDefaults()
            var copy = libraryStore.compressionSettings
            copy.paceMode = pace
            libraryStore.updateCompressionSettings(copy)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: pace.systemImage)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(isSelected ? accent : .white.opacity(0.6))
                    Text(title)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Spacer(minLength: 0)
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.subheadline)
                        .foregroundStyle(isSelected ? accent : .white.opacity(0.28))
                }

                Text(badge)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(isSelected ? accent : .white.opacity(0.55))

                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.60))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(11)
            .background(
                isSelected ? accent.opacity(0.14) : OLEDTheme.elevatedSurface,
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(isSelected ? accent.opacity(0.65) : Color.white.opacity(0.06), lineWidth: 1.1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Tab 1: Quick Shrink

    private var quickShrinkContent: some View {
        let total = max(0, sortedEligibleIDs.count)
        let quarter = QuickSelectChoice.percent(25).resolvedCount(total: total)
        let count = effectiveSelectedIDs.count
        let noun = bucket.itemNoun(count: count, scope: mediaScope)
        let est = quickEstimate
        let estAfter = max(0, est.currentBytes - est.estimatedSaveBytes)

        // Only show fixed-count chips that are <= total (never show 500 on a 42-item bucket!)
        let visibleCountChips = Self.presetQuickCounts.filter { $0 <= total }
        let customLabel: String = {
            if case .custom(let n) = selectedChoice {
                return L10n.pick("Custom: \(L10n.num(n))", ar: "مخصص: \(L10n.num(n))")
            }
            return L10n.pick("Custom…", ar: "مخصص…")
        }()
        let isCustomSelected: Bool = {
            if case .custom = selectedChoice { return true }
            return false
        }()

        return VStack(alignment: .leading, spacing: 16) {
            // How many items picker (STRICT single-selection via QuickSelectChoice enum equality!)
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(
                            count > 0
                                ? L10n.pick(
                                    "\(L10n.num(count)) shrinkable \(noun.lowercased()) selected",
                                    ar: "تم اختيار \(L10n.num(count)) قابلة للضغط"
                                )
                                : L10n.pick(
                                    "No shrinkable \(noun.lowercased()) available",
                                    ar: "لا توجد عناصر قابلة للضغط"
                                )
                        )
                            .font(.subheadline.weight(.bold).monospacedDigit())
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        Spacer(minLength: 4)
                        if mediaScope != .photosOnly {
                            Menu {
                                ForEach(WaveSortMode.availableModes(for: mediaScope)) { sort in
                                    Button {
                                        HapticsManager.shared.buttonTap()
                                        quickSortMode = sort
                                        Task { await prepareQuickShrinkList() }
                                    } label: {
                                        if quickSortMode == sort {
                                            Label(sort.title, systemImage: "checkmark")
                                        } else {
                                            Text(sort.title)
                                        }
                                    }
                                }
                            } label: {
                                HStack(spacing: 4) {
                                    Text(quickSortMode == .bloatRateFirst ? L10n.pick("MB/min", ar: "MB/دقيقة") : quickSortMode.title)
                                        .font(.caption2.weight(.bold))
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.78)
                                    Image(systemName: "chevron.up.chevron.down")
                                        .font(.system(size: 9, weight: .bold))
                                }
                                .foregroundStyle(quickSortMode == .bloatRateFirst ? OLEDTheme.amberAccent : OLEDTheme.cyanAccent)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(
                                    (quickSortMode == .bloatRateFirst ? OLEDTheme.amberAccent : OLEDTheme.cyanAccent).opacity(0.14),
                                    in: Capsule()
                                )
                            }
                        } else {
                            Text(L10n.pick("\(L10n.num(total)) shrinkable", ar: "\(L10n.num(total)) قابل للضغط"))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(OLEDTheme.emeraldAccent)
                        }
                    }

                    if let exclusionNote = excludedSummaryCaption {
                        Text(exclusionNote)
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.58))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 8)], spacing: 8) {
                    ForEach(visibleCountChips, id: \.self) { n in
                        quickChoiceChip(L10n.num(n), choice: .count(n), disabled: total == 0)
                    }

                    if total >= 4 {
                        quickChoiceChip("25% (\(L10n.num(quarter)))", choice: .percent(25), disabled: total == 0)
                    }

                    quickChoiceChip(L10n.pick("All (\(L10n.num(total)))", ar: "الكل (\(L10n.num(total)))"), choice: .all, disabled: total == 0)

                    Button {
                        HapticsManager.shared.buttonTap()
                        customQuickCountText = "\(resolvedQuickCount)"
                        showCustomQuickCountAlert = true
                    } label: {
                        Text(customLabel)
                            .font(.caption.weight(.bold).monospacedDigit())
                            .foregroundStyle(isCustomSelected ? .black : OLEDTheme.cyanAccent)
                            .lineLimit(1)
                            .minimumScaleFactor(0.80)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .padding(.horizontal, 6)
                            .background(
                                isCustomSelected ? OLEDTheme.emeraldAccent : OLEDTheme.cyanAccent.opacity(0.14),
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(
                                        isCustomSelected ? Color.clear : OLEDTheme.cyanAccent.opacity(0.38),
                                        lineWidth: 0.9
                                    )
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(total == 0)
                }
            }
            .padding(14)
            .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))

            // Immediately visible 3-option Live Photo Handling card whenever the bucket has Live Photos
            if mediaScope.showsPhotoControls && totalBucketLivePhotoCount > 0 {
                livePhotoHandlingCard
            }

            // Compression Pace Selector (Steady Recommended vs Fast)
            compressionPaceCard

            // Skip already shrunk toggle
            Toggle(isOn: $skipAlreadyShrunk) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.pick("Skip already shrunk", ar: "تخطي المضغوط مسبقاً"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                    Text(L10n.pick(
                        "Avoids re-compressing items SwipeClean already shrank.",
                        ar: "يتجنب إعادة ضغط العناصر التي ضغطها SwipeClean مسبقاً."
                    ))
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.54))
                }
            }
            .tint(OLEDTheme.emeraldAccent)
            .padding(14)
            .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))

            // Media-type-aware collapsible Quality & Safety Settings
            collapsibleQualityCard

            // Crystal-clear Before -> Est. After Savings Card + CTA
            VStack(spacing: 12) {
                if count > 0 && est.currentBytes > 0 {
                    VStack(spacing: 4) {
                        if est.estimatedSaveBytes > 500_000 {
                            Text(
                                L10n.pick(
                                    "\(ByteSizeFormatter.format(est.currentBytes)) now → ~\(ByteSizeFormatter.format(estAfter)) est.",
                                    ar: L10n.ltr("\(ByteSizeFormatter.format(est.currentBytes)) → ~\(ByteSizeFormatter.format(estAfter))")
                                )
                            )
                                .font(.subheadline.weight(.bold).monospacedDigit())
                                .foregroundStyle(.white)
                            Text(
                                L10n.pick(
                                    "Estimated savings: ~\(ByteSizeFormatter.format(est.estimatedSaveBytes))",
                                    ar: "التوفير المتوقع: ~\(ByteSizeFormatter.format(est.estimatedSaveBytes))"
                                )
                            )
                                .font(.caption.weight(.bold).monospacedDigit())
                                .foregroundStyle(OLEDTheme.emeraldAccent)
                            if quickSortMode == .bloatRateFirst, let avgRate = est.averageVideoBloatRate {
                                Text(
                                    L10n.pick(
                                        "Avg. video bloat rate: \(AssetMetadataRecord.formatBloatRate(avgRate))",
                                        ar: "متوسط معدل حجم الفيديو: \(AssetMetadataRecord.formatBloatRate(avgRate))"
                                    )
                                )
                                    .font(.caption2.weight(.bold).monospacedDigit())
                                    .foregroundStyle(OLEDTheme.amberAccent)
                            }
                        } else {
                            Text(
                                L10n.pick(
                                    "Current size: \(ByteSizeFormatter.format(est.currentBytes))",
                                    ar: "الحجم الحالي: \(ByteSizeFormatter.format(est.currentBytes))"
                                )
                            )
                                .font(.subheadline.weight(.semibold).monospacedDigit())
                                .foregroundStyle(.white.opacity(0.84))
                            Text(L10n.pick(
                                "Already-optimal items are skipped automatically.",
                                ar: "العناصر ذات الحجم المثالي يتم تخطيها تلقائياً."
                            ))
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.52))
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .padding(.horizontal, 12)
                    .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }

                Button {
                    launchQuickShrink()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "sparkles")
                            .font(.body.weight(.bold))
                        Text(
                            count > 0
                                ? L10n.pick("Shrink \(L10n.num(count)) \(noun)", ar: "ضغط \(L10n.num(count)) \(noun)")
                                : L10n.pick("Nothing Left to Shrink", ar: "لا يوجد ما يحتاج للضغط")
                        )
                            .font(.headline.weight(.bold).monospacedDigit())
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                    .background(
                        count > 0 && !isPreparingEligible ? OLEDTheme.cyanAccent : Color.white.opacity(0.25),
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                    )
                }
                .buttonStyle(.plain)
                .disabled(count == 0 || isPreparingEligible)
            }
        }
    }

    /// Highlights IF AND ONLY IF `selectedChoice == choice` — impossible for two chips to highlight together!
    private func quickChoiceChip(_ title: String, choice: QuickSelectChoice, disabled: Bool) -> some View {
        let active = !disabled && (selectedChoice == choice)
        return Button {
            HapticsManager.shared.buttonTap()
            selectedChoice = choice
        } label: {
            Text(title)
                .font(.caption.weight(.bold).monospacedDigit())
                .foregroundStyle(active ? .black : .white)
                .lineLimit(1)
                .minimumScaleFactor(0.82)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .padding(.horizontal, 6)
                .background(active ? OLEDTheme.emeraldAccent : OLEDTheme.elevatedSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }

    // MARK: - Tab 2: Split Into Waves (Divide & Conquer)

    private var splitIntoWavesContent: some View {
        let eligibleTotal = sortedEligibleIDs.count
        let customWaveLabel: String = {
            if case .customCount(let n) = waveChip { return L10n.pick("Custom: \(L10n.num(n))", ar: "مخصص: \(L10n.num(n))") }
            return L10n.pick("Custom…", ar: "مخصص…")
        }()
        let isCustomWaveSelected: Bool = {
            if case .customCount = waveChip { return true }
            return false
        }()

        return VStack(alignment: .leading, spacing: 16) {
            // 1-tap Split Chips (explicit WavePresetChip equality!)
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(L10n.pick("Wave Size", ar: "حجم الدفعة"))
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                    Spacer()
                    Menu {
                        ForEach(WaveSortMode.availableModes(for: mediaScope)) { sort in
                            Button {
                                HapticsManager.shared.buttonTap()
                                waveSortMode = sort
                                Task { await buildWavePlan() }
                            } label: {
                                if waveSortMode == sort {
                                    Label(sort.title, systemImage: "checkmark")
                                } else {
                                    Text(sort.title)
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(waveSortMode.title)
                                .font(.caption.weight(.bold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.78)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.caption2)
                        }
                        .foregroundStyle(waveSortMode == .bloatRateFirst ? OLEDTheme.amberAccent : OLEDTheme.cyanAccent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            (waveSortMode == .bloatRateFirst ? OLEDTheme.amberAccent : OLEDTheme.cyanAccent).opacity(0.14),
                            in: Capsule()
                        )
                    }
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        waveChipButton("10%", chip: .percent(10))
                        waveChipButton("20%", chip: .percent(20))
                        waveChipButton("25%", chip: .percent(25))
                        if eligibleTotal == 0 || eligibleTotal >= 100 {
                            waveChipButton(L10n.countItems(100), chip: .count(100))
                        }
                        if eligibleTotal == 0 || eligibleTotal >= 250 {
                            waveChipButton(L10n.countItems(250), chip: .count(250))
                        }
                        waveChipButton(L10n.pick("5 GB / wave", ar: "5 GB / دفعة"), chip: .storageGB(5.0))

                        Button {
                            HapticsManager.shared.buttonTap()
                            if case .customCount(let n) = waveChip {
                                customWaveCountText = "\(n)"
                            } else {
                                customWaveCountText = ""
                            }
                            showCustomWaveCountAlert = true
                        } label: {
                            Text(customWaveLabel)
                                .font(.caption.weight(.bold).monospacedDigit())
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                .foregroundStyle(isCustomWaveSelected ? .black : OLEDTheme.cyanAccent)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(
                                    isCustomWaveSelected ? OLEDTheme.cyanAccent : OLEDTheme.cyanAccent.opacity(0.14),
                                    in: Capsule()
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }

                Divider().background(Color.white.opacity(0.08))

                Toggle(L10n.pick("Skip already shrunk", ar: "تخطي المضغوط مسبقاً"), isOn: $skipAlreadyShrunk)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .tint(OLEDTheme.emeraldAccent)

                Divider().background(Color.white.opacity(0.08))

                Toggle(L10n.pick("Keep running in background", ar: "متابعة العمل في الخلفية"), isOn: keepRunningBinding)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .tint(OLEDTheme.cyanAccent)

                Divider().background(Color.white.opacity(0.08))

                Toggle(L10n.pick("Pause briefly if iPhone warms up", ar: "توقف مؤقت عند سخونة الآيفون"), isOn: thermalGuardBinding)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .tint(OLEDTheme.amberAccent)
            }
            .padding(14)
            .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))

            // Immediately visible 3-option Live Photo Handling card inside Waves tab too!
            if mediaScope.showsPhotoControls && totalBucketLivePhotoCount > 0 {
                livePhotoHandlingCard
            }

            // Compression Pace Selector inside Waves tab too!
            compressionPaceCard

            collapsibleQualityCard

            // Interactive Wave Checklist
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(L10n.pick("Your Waves", ar: "الدفعات"))
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                    Spacer()
                    if let plan = activePlan {
                        Text(L10n.pick(
                            "\(L10n.num(plan.completedWaveCount)) of \(L10n.num(plan.chunks.count)) done",
                            ar: "اكتمل \(L10n.num(plan.completedWaveCount)) من \(L10n.num(plan.chunks.count))"
                        ))
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(OLEDTheme.emeraldAccent)
                    }
                }
                .padding(.horizontal, 2)

                if isBuildingPlan {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small).tint(OLEDTheme.cyanAccent)
                        Text(L10n.pick("Splitting into balanced waves…", ar: "جارٍ التقسيم إلى دفعات متوازنة…"))
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.62))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                } else if let plan = activePlan, !plan.chunks.isEmpty {
                    LazyVStack(spacing: 10) {
                        ForEach(plan.chunks) { chunk in
                            waveRowCard(chunk: chunk, totalWaves: plan.chunks.count, plan: plan)
                        }
                    }
                } else {
                    Text(L10n.pick(
                        "All items here are already shrunk. Turn off \"Skip already shrunk\" to include them.",
                        ar: "كل العناصر هنا مضغوطة مسبقاً. أوقف خيار «تخطي المضغوط مسبقاً» لتضمينها."
                    ))
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.56))
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
            }
        }
    }

    private func waveChipButton(_ title: String, chip: WavePresetChip) -> some View {
        let selected = (waveChip == chip)
        return Button {
            HapticsManager.shared.buttonTap()
            waveChip = chip
            Task { await buildWavePlan() }
        } label: {
            Text(title)
                .font(.caption.weight(.bold).monospacedDigit())
                .foregroundStyle(selected ? .black : .white)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(selected ? OLEDTheme.cyanAccent : OLEDTheme.elevatedSurface, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func waveRowCard(chunk: WaveChunk, totalWaves: Int, plan: WavePlan) -> some View {
        let isDone = chunk.status.isCompleted

        return Button {
            launchWave(chunk: chunk, plan: plan)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: isDone ? "checkmark.circle.fill" : "play.circle.fill")
                    .font(.title2)
                    .foregroundStyle(isDone ? OLEDTheme.emeraldAccent : OLEDTheme.cyanAccent)

                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.pick(
                        "Wave \(L10n.num(chunk.index)) of \(L10n.num(totalWaves))",
                        ar: "الدفعة \(L10n.num(chunk.index)) من \(L10n.num(totalWaves))"
                    ))
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .foregroundStyle(.white)

                    HStack(spacing: 6) {
                        Text(L10n.countItems(chunk.assetIDs.count))
                        if chunk.totalBytes > 0 {
                            Text("•")
                            Text(ByteSizeFormatter.format(chunk.totalBytes))
                        }
                        if waveSortMode == .bloatRateFirst, let rate = chunk.averageVideoBloatRateMBPerMin {
                            Text("•")
                            Text(AssetMetadataRecord.formatBloatRate(rate))
                                .foregroundStyle(OLEDTheme.amberAccent)
                        } else if isDone, chunk.status.savedBytes > 0 {
                            Text("•")
                            Text(L10n.pick(
                                "Saved \(ByteSizeFormatter.format(chunk.status.savedBytes))",
                                ar: "وفّر \(ByteSizeFormatter.format(chunk.status.savedBytes))"
                            ))
                                .foregroundStyle(OLEDTheme.emeraldAccent)
                        } else if chunk.estimatedSavingsBytes > 1_000_000 {
                            Text("•")
                            Text(L10n.pick(
                                "Save ~\(ByteSizeFormatter.format(chunk.estimatedSavingsBytes))",
                                ar: "توفير ~\(ByteSizeFormatter.format(chunk.estimatedSavingsBytes))"
                            ))
                                .foregroundStyle(OLEDTheme.emeraldAccent)
                        }
                    }
                    .font(.caption.monospacedDigit().weight(.medium))
                    .foregroundStyle(.white.opacity(0.65))
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
                }

                Spacer(minLength: 4)

                Text(isDone ? L10n.pick("Re-Run", ar: "إعادة") : L10n.pick("Run", ar: "بدء"))
                    .font(.caption.weight(.bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .foregroundStyle(isDone ? .white.opacity(0.82) : .black)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(isDone ? Color.white.opacity(0.12) : OLEDTheme.cyanAccent, in: Capsule())
            }
            .padding(13)
            .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(isDone ? OLEDTheme.emeraldAccent.opacity(0.36) : OLEDTheme.hairline, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Media-Type-Aware Collapsible Quality & Safety Card

    private var collapsibleQualityCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                HapticsManager.shared.buttonTap()
                withAnimation(.easeInOut(duration: 0.2)) {
                    isQualityExpanded.toggle()
                }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(OLEDTheme.cyanAccent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.pick("Quality & Safety", ar: "الجودة والأمان"))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                        Text(libraryStore.compressionSettings.summaryTag(for: mediaScope))
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.60))
                            .lineLimit(1)
                    }
                    Spacer()
                    Image(systemName: isQualityExpanded ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white.opacity(0.45))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isQualityExpanded {
                Divider().background(Color.white.opacity(0.08))

                if mediaScope.showsPhotoControls {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L10n.pick("Photo Quality", ar: "جودة الصور"))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.68))

                        Picker(L10n.pick("Photo Preset", ar: "إعداد الصور"), selection: Binding(
                            get: { libraryStore.compressionSettings.photoPreset },
                            set: { preset in
                                var copy = libraryStore.compressionSettings
                                copy.useCustomPhotoTuning = false
                                copy.photoPreset = preset
                                libraryStore.updateCompressionSettings(copy)
                            }
                        )) {
                            ForEach(PhotoShrinkPreset.allCases) { preset in
                                Text(preset.shortTitle).tag(preset)
                            }
                        }
                        .pickerStyle(.segmented)

                        Text(libraryStore.compressionSettings.photoPreset.subtitle)
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.54))
                    }
                }

                if mediaScope.showsVideoControls {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L10n.pick("Video Resolution Cap", ar: "حد دقة الفيديو"))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.68))

                        Picker(L10n.pick("Video Cap", ar: "حد الفيديو"), selection: Binding(
                            get: { libraryStore.compressionSettings.videoPreset },
                            set: { preset in
                                var copy = libraryStore.compressionSettings
                                if copy.videoProfile == .custom { copy.videoProfile = .balancedOLED }
                                copy.videoPreset = preset
                                libraryStore.updateCompressionSettings(copy)
                            }
                        )) {
                            ForEach(SmartCapPreset.allCases) { preset in
                                Text(preset.shortTitle).tag(preset)
                            }
                        }
                        .pickerStyle(.segmented)

                        Text(libraryStore.compressionSettings.videoPreset.subtitle)
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.54))
                    }
                }

                if mediaScope == .screenRecordingsOnly {
                    Toggle(isOn: Binding(
                        get: { libraryStore.compressionSettings.capScreenRecordingsAt30FPS },
                        set: { val in
                            var copy = libraryStore.compressionSettings
                            copy.capScreenRecordingsAt30FPS = val
                            libraryStore.updateCompressionSettings(copy)
                        }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.pick("Cap Screen Recordings at 30fps", ar: "تحديد تسجيلات الشاشة على 30fps"))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white)
                            Text(L10n.pick(
                                "Off keeps smooth 60fps; On saves an extra ~40%.",
                                ar: "الإيقاف يحافظ على سلاسة 60fps؛ والتفعيل يوفّر ~40% إضافية."
                            ))
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.54))
                        }
                    }
                    .tint(OLEDTheme.coralAccent)
                }

                Divider().background(Color.white.opacity(0.08))

                // Optional Safe Auto-Stop Limit to prevent filling temporary phone storage on huge batches
                VStack(alignment: .leading, spacing: 6) {
                    Text(L10n.pick("Pause & Prompt to Flush Originals", ar: "إيقاف مؤقت لتفريغ الأصول المضغوطة"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.75))

                    Picker(L10n.pick("Auto-Pause Flush", ar: "توقف التفريغ التلقائي"), selection: autoPauseFlushBinding) {
                        ForEach(AutoPauseFlushInterval.allCases) { interval in
                            Text(interval.title).tag(interval)
                        }
                    }
                    .pickerStyle(.segmented)

                    Text(L10n.pick(
                        "Prevents temporary storage from filling up during huge multi-thousand-item batches.",
                        ar: "يمنع امتلاء المساحة المؤقتة أثناء الدفعات الكبيرة جداً."
                    ))
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.52))
                }

                Button {
                    HapticsManager.shared.buttonTap()
                    showFullTuningSheet = true
                } label: {
                    HStack {
                        Text(L10n.pick("Advanced Quality Options", ar: "خيارات الجودة المتقدمة"))
                            .font(.caption.weight(.bold))
                            .foregroundStyle(OLEDTheme.cyanAccent)
                        Spacer()
                        Image(systemName: "chevron.forward")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(OLEDTheme.cyanAccent)
                    }
                    .padding(.top, 2)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))
    }

    // MARK: - Data Preparation & Launch

    private func prepareQuickShrinkList() async {
        isPreparingEligible = true
        let meta = libraryStore.allMetadataSnapshot()
        let shrunkIDs = libraryStore.compressedOutputIDsSnapshot()
        let trashedIDs = libraryStore.trashQueueSet
        let settings = libraryStore.compressionSettings
        let skip = skipAlreadyShrunk
        let activeQuickSort = quickSortMode

        let result: (eligible: [String], totalLive: Int, exclLive: Int, exclShrunk: Int, exclLean: Int) = await Task.detached(priority: .userInitiated) {
            var eligible: [String] = []
            eligible.reserveCapacity(assetIDs.count)
            var totalLive = 0
            var exclLive = 0
            var exclShrunk = 0
            var exclLean = 0

            for id in assetIDs {
                // Never re-select originals already queued in Trash!
                if trashedIDs.contains(id) { continue }
                let isShrunk = shrunkIDs.contains(id)
                let rec = meta[id]
                if rec?.isLivePhoto == true {
                    totalLive += 1
                }
                if skip && isShrunk {
                    exclShrunk += 1
                    continue
                }
                guard let rec, rec.isEnriched && (rec.isVideo || rec.isPhoto) else {
                    // Unindexed / un-enriched asset: include so user never loses items while indexing finishes
                    eligible.append(id)
                    continue
                }
                let plan = CompressionPlanner.plan(
                    record: rec,
                    isAlreadyShrunk: isShrunk,
                    settings: settings,
                    respectSkipAlreadyShrunk: skip
                )
                switch plan {
                case .willCompress:
                    eligible.append(id)
                case .willSkip(let reason):
                    switch reason {
                    case .livePhotoProtected:
                        exclLive += 1
                    case .alreadyShrunkBySwipeClean:
                        exclShrunk += 1
                    case .alreadyLean, .outputWithinThreshold:
                        exclLean += 1
                    }
                }
            }

            switch activeQuickSort {
            case .largestFirst:
                eligible.sort { (meta[$0]?.fileSizeBytes ?? 0) > (meta[$1]?.fileSizeBytes ?? 0) }
            case .bloatRateFirst:
                eligible.sort { lhs, rhs in
                    let lr = meta[lhs]?.videoBloatRateMBPerMin ?? -1
                    let rr = meta[rhs]?.videoBloatRateMBPerMin ?? -1
                    if lr != rr { return lr > rr }
                    return (meta[lhs]?.fileSizeBytes ?? 0) > (meta[rhs]?.fileSizeBytes ?? 0)
                }
            case .highestBloatFirst:
                eligible.sort {
                    let ls = meta[$0]?.bloatScore(isAlreadyShrunk: shrunkIDs.contains($0), settings: settings) ?? 0
                    let rs = meta[$1]?.bloatScore(isAlreadyShrunk: shrunkIDs.contains($1), settings: settings) ?? 0
                    if ls == rs { return (meta[$0]?.fileSizeBytes ?? 0) > (meta[$1]?.fileSizeBytes ?? 0) }
                    return ls > rs
                }
            case .oldestFirst:
                eligible.sort { (meta[$0]?.creationTimestamp ?? 0) < (meta[$1]?.creationTimestamp ?? 0) }
            case .newestFirst:
                eligible.sort { (meta[$0]?.creationTimestamp ?? 0) > (meta[$1]?.creationTimestamp ?? 0) }
            }
            return (eligible, totalLive, exclLive, exclShrunk, exclLean)
        }.value

        sortedEligibleIDs = result.eligible
        totalBucketLivePhotoCount = result.totalLive
        excludedLivePhotoCount = result.exclLive
        excludedAlreadyShrunkCount = result.exclShrunk
        excludedAlreadyLeanCount = result.exclLean
        normalizeSelectedChoice(forTotal: result.eligible.count)
        applyRecommendedPaceIfNotOverridden()
        isPreparingEligible = false
    }

    private func normalizeSelectedChoice(forTotal total: Int) {
        guard total > 0 else { return }
        switch selectedChoice {
        case .count(let n) where n > total:
            if total >= 50 {
                selectedChoice = .count(50)
            } else if total >= 10 {
                selectedChoice = .count(10)
            } else {
                selectedChoice = .all
            }
        case .custom(let n) where n > total:
            selectedChoice = .custom(total)
        case .percent where total < 4:
            selectedChoice = .all
        default:
            break
        }
    }

    private func applyRecommendedPaceIfNotOverridden() {
        guard !userExplicitlyChosePaceInSession else { return }
        let selectedItemsCount = resolvedQuickCount
        if isVideoHeavyScope ? (selectedItemsCount > 50) : (selectedItemsCount > 200) {
            selectedPace = .steady
        } else {
            selectedPace = CompressionPaceMode.loadPersistedPreference()
        }
    }

    private func initializeWavePlan() async {
        if let saved = await libraryStore.wavePlanStore.plan(for: bucket.id) {
            activePlan = saved
            waveSortMode = saved.sortMode
            switch saved.strategy {
            case .percentage(let p): waveChip = .percent(p)
            case .fixedCount(let c):
                waveChip = (c == 100 || c == 250) ? .count(c) : .customCount(c)
            case .storageWeightGB(let gb): waveChip = .storageGB(gb)
            case .byFolder: waveChip = .count(100)
            }
            return
        }
        await buildWavePlan()
    }

    private func buildWavePlan() async {
        isBuildingPlan = true
        let plan = await WavePlanBuilder.buildPlan(
            bucket: bucket,
            assetIDs: assetIDs,
            strategy: waveChip.strategy,
            sortMode: waveSortMode,
            excludeAlreadyShrunk: skipAlreadyShrunk,
            settings: libraryStore.compressionSettings,
            metadataByID: libraryStore.allMetadataSnapshot(),
            compressedOutputIDs: libraryStore.compressedOutputIDsSnapshot(),
            excludedAssetIDs: libraryStore.trashQueueSet
        )
        activePlan = plan
        isBuildingPlan = false
    }

    private func reloadSavedWavePlan() async {
        if let saved = await libraryStore.wavePlanStore.plan(for: bucket.id) {
            activePlan = saved
        }
    }

    private func launchQuickShrink() {
        let ids = effectiveSelectedIDs
        guard !ids.isEmpty else { return }
        HapticsManager.shared.buttonTap()
        activeLaunch = ActiveWaveLaunch(
            title: L10n.pick("Shrink \(bucket.displayTitle)", ar: "ضغط \(bucket.displayTitle)"),
            assetIDs: ids,
            category: bucket.bucketKind.defaultStorageCategory,
            targetAlbumID: bucket.albumIdentifier,
            planID: nil,
            chunkID: nil,
            paceModeOverride: selectedPace,
            respectSkipAlreadyShrunk: skipAlreadyShrunk
        )
    }

    private func launchWave(chunk: WaveChunk, plan: WavePlan) {
        HapticsManager.shared.buttonTap()
        Task { await libraryStore.wavePlanStore.savePlan(plan) }
        let paceForChunk: CompressionPaceMode = userExplicitlyChosePaceInSession
            ? selectedPace
            : CompressionPaceMode.recommended(forItemCount: chunk.assetIDs.count, isVideoHeavy: isVideoHeavyScope)
        activeLaunch = ActiveWaveLaunch(
            title: "\(bucket.displayTitle) • \(chunk.displayTitle)",
            assetIDs: chunk.assetIDs,
            category: plan.category,
            targetAlbumID: plan.targetAlbumID,
            planID: plan.id,
            chunkID: chunk.id,
            paceModeOverride: paceForChunk,
            respectSkipAlreadyShrunk: skipAlreadyShrunk
        )
    }
}
