import Photos
import SwiftUI
import UIKit

// MARK: - Launch Scopes & Filter Enums

enum BatchVideoFilter: String, CaseIterable, Identifiable, Hashable, Sendable {
    case allVideos
    case fourKOnly
    case fullHDAndBelow

    var id: String { rawValue }

    var title: String {
        switch self {
        case .allVideos: return "All Videos"
        case .fourKOnly: return "4K Only"
        case .fullHDAndBelow: return "1080p & Below"
        }
    }
}

enum BatchPhotoFilter: String, CaseIterable, Identifiable, Hashable, Sendable {
    case allPhotos
    case rawOnly
    case screenshotsOnly
    case largeOver3MB

    var id: String { rawValue }

    var title: String {
        switch self {
        case .allPhotos: return "All Photos"
        case .rawOnly: return "RAW / ProRAW"
        case .screenshotsOnly: return "Screenshots"
        case .largeOver3MB: return "Large (>3 MB)"
        }
    }
}

enum BatchAlbumMediaFilter: String, CaseIterable, Identifiable, Hashable, Sendable {
    case allMedia
    case photos
    case videos

    var id: String { rawValue }

    var title: String {
        switch self {
        case .allMedia: return "All Media"
        case .photos: return "Photos"
        case .videos: return "Videos"
        }
    }
}

/// Target scope for unified Batch Media Shrink (Global Videos, Global Photos/RAW, or Per-Album Mixed Media).
enum BatchShrinkScope: Hashable, Sendable {
    case allVideos
    case allPhotos(initialFilter: BatchPhotoFilter = .allPhotos)
    case album(localIdentifier: String, title: String)

    var navigationTitle: String {
        switch self {
        case .allVideos:
            return "Batch Video Shrink"
        case .allPhotos(let initial):
            return initial == .rawOnly ? "Batch Shrink RAW" : "Batch Photo Shrink"
        case .album(_, let title):
            return "Shrink: \(title)"
        }
    }

    var targetAlbumID: String? {
        if case .album(let id, _) = self { return id }
        return nil
    }

    var displayScopeLabel: String {
        switch self {
        case .allVideos: return "All Videos"
        case .allPhotos: return "Photos & RAW"
        case .album(_, let title): return title
        }
    }
}

// MARK: - Unified Lightweight Media Row Item

private struct SendableMediaFetchBox: @unchecked Sendable {
    let fetchResult: PHFetchResult<PHAsset>
}

/// Lightweight row item for Batch Media Shrink (stores only metadata + ID, never pixel buffers).
struct BatchMediaItem: Identifiable, Hashable, Sendable {
    let id: String
    let mediaKind: BatchMediaKind
    let pixelWidth: Int
    let pixelHeight: Int
    let duration: TimeInterval
    let fileSizeBytes: Int64
    let creationDate: Date?
    let isRAW: Bool
    let isScreenshot: Bool
    let isLivePhoto: Bool

    var shortEdge: Int { min(pixelWidth, pixelHeight) }
    var longEdge: Int { max(pixelWidth, pixelHeight) }

    var is4K: Bool {
        mediaKind == .video && (shortEdge >= 2000 || longEdge >= 3800)
    }

    var is1080pOrBelow: Bool {
        mediaKind == .video && shortEdge <= 1100
    }

    var megapixels: Int {
        guard pixelWidth > 0 && pixelHeight > 0 else { return 0 }
        return max(1, Int((Double(pixelWidth * pixelHeight) / 1_000_000.0).rounded()))
    }

    var resolutionTag: String {
        switch mediaKind {
        case .video:
            if is4K { return "4K" }
            if shortEdge >= 1400 { return "2K" }
            if shortEdge >= 1000 { return "1080p" }
            if shortEdge >= 700 { return "720p" }
            return "\(shortEdge)p"

        case .photo:
            if isRAW {
                return megapixels > 0 ? "RAW • \(megapixels)MP" : "RAW"
            }
            if isScreenshot {
                return "Screenshot"
            }
            if megapixels > 0 {
                return "\(megapixels)MP"
            }
            return "Photo"
        }
    }

    static func fromAsset(_ asset: PHAsset, cachedBytes: Int64?) -> BatchMediaItem {
        let bytes = (cachedBytes ?? 0) > 0 ? (cachedBytes ?? 0) : FileSizeCacheStore.computeAssetByteSize(asset)
        let isVideo = asset.mediaType == .video
        let isRAW = isVideo ? false : PhotoCompressorService.isRAWAsset(asset)
        return BatchMediaItem(
            id: asset.localIdentifier,
            mediaKind: isVideo ? .video : .photo,
            pixelWidth: asset.pixelWidth,
            pixelHeight: asset.pixelHeight,
            duration: isVideo ? asset.duration : 0,
            fileSizeBytes: bytes,
            creationDate: asset.creationDate,
            isRAW: isRAW,
            isScreenshot: asset.mediaSubtypes.contains(.photoScreenshot),
            isLivePhoto: asset.mediaSubtypes.contains(.photoLive)
        )
    }
}

// MARK: - Power Tools Tabbed Hub (Videos | Photos & RAW)

private enum BatchHubTab: String, CaseIterable, Identifiable {
    case videos
    case photos

    var id: String { rawValue }

    var title: String {
        switch self {
        case .videos: return "Videos"
        case .photos: return "Photos & RAW"
        }
    }
}

/// Clean tabbed hub opened from Home → Power Tools → **Batch Media Shrink**,
/// giving 1-tap access to global **Videos** and **Photos & RAW** batch compression.
struct BatchMediaShrinkHubView: View {
    let libraryStore: PhotoLibraryStore
    @State private var selectedTab: BatchHubTab = .videos
    @State private var isChildRunningOrBusy = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 0) {
                if !isChildRunningOrBusy {
                    Picker("Batch Media Type", selection: $selectedTab) {
                        ForEach(BatchHubTab.allCases) { tab in
                            Text(tab.title).tag(tab)
                        }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Color(red: 0.06, green: 0.06, blue: 0.075))
                }

                Group {
                    switch selectedTab {
                    case .videos:
                        BatchMediaShrinkView(
                            scope: .allVideos,
                            libraryStore: libraryStore,
                            embeddedInHub: true,
                            onBusyStateChange: { busy in isChildRunningOrBusy = busy }
                        )
                    case .photos:
                        BatchMediaShrinkView(
                            scope: .allPhotos(initialFilter: .allPhotos),
                            libraryStore: libraryStore,
                            embeddedInHub: true,
                            onBusyStateChange: { busy in isChildRunningOrBusy = busy }
                        )
                    }
                }
                .id(selectedTab)
            }
        }
        .navigationTitle("Batch Media Shrink")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Color.black, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
    }
}

// MARK: - Unified Batch Media Shrink Engine View

/// Unified Mass Batch Shrink engine supporting:
/// - **Videos** (Smart Cap 60fps HEVC — strict no-upscale + relative bitrates)
/// - **Photos & ProRAW** (Display P3 ImageIO/CoreImage HEIC — strict no-upscale + Live Photo protection)
/// - **Per-Album Mixed Media** (e.g., Pinterest, WhatsApp, custom albums — preserves album membership)
/// - Quick-select chips (`Top 10`, `Top 50`, `Top 100`, `Top 500`, `All`, `Custom...`)
/// - Dual-layer background keep-alive, persisted auto-resuming queue, OLED Blackout Mode & SweepBot visuals.
struct BatchMediaShrinkView: View {
    let scope: BatchShrinkScope
    let libraryStore: PhotoLibraryStore
    let embeddedInHub: Bool
    let onBusyStateChange: ((Bool) -> Void)?

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var backgroundManager = BatchBackgroundManager()
    @State private var queuePersistence = BatchQueuePersistenceStore()

    @State private var allItems: [BatchMediaItem] = []
    @State private var selectedIDs: Set<String> = []

    // Scope sub-filters
    @State private var videoFilter: BatchVideoFilter = .allVideos
    @State private var photoFilter: BatchPhotoFilter
    @State private var albumFilter: BatchAlbumMediaFilter = .allMedia

    // Presets & options
    @State private var selectedVideoPreset: SmartCapPreset = .cap1080p
    @State private var selectedPhotoPreset: PhotoShrinkPreset = .visualMatch
    @State private var includeLivePhotos: Bool = false

    // Custom quick-select alert state
    @State private var showCustomCountAlert = false
    @State private var customCountText = ""

    // Progressive scan state
    @State private var isScanning = true
    @State private var scanCompleted = 0
    @State private var scanTotal = 0
    @State private var scanTask: Task<Void, Never>?

    // Active & persisted queue state
    @State private var activeQueueState: PersistedBatchQueueState?
    @State private var unfinishedSavedQueue: PersistedBatchQueueState?
    @State private var isRunningQueue = false
    @State private var isPausedByIOS = false
    @State private var isQueueFinished = false

    @State private var currentItemProgress: Double = 0
    @State private var currentPhaseLabel: String = ""
    @State private var currentActiveItem: BatchMediaItem?
    @State private var processedRecords: [PersistedBatchRecord] = []
    @State private var totalSavedBytes: Int64 = 0
    @State private var displayedSummarySavedBytes: Int64 = 0
    @State private var queueTotalCount = 0

    @State private var queueTask: Task<Void, Never>?
    @State private var activeHandle = CompressionCancellationHandle()
    @State private var isBlackoutActive = false
    @State private var showTrashSheet = false

    init(
        scope: BatchShrinkScope,
        libraryStore: PhotoLibraryStore,
        embeddedInHub: Bool = false,
        onBusyStateChange: ((Bool) -> Void)? = nil
    ) {
        self.scope = scope
        self.libraryStore = libraryStore
        self.embeddedInHub = embeddedInHub
        self.onBusyStateChange = onBusyStateChange

        if case .allPhotos(let initial) = scope {
            _photoFilter = State(initialValue: initial)
        } else {
            _photoFilter = State(initialValue: .allPhotos)
        }
    }

    // MARK: - Derived Selection & Filter Collections

    private var filteredItems: [BatchMediaItem] {
        switch scope {
        case .allVideos:
            switch videoFilter {
            case .allVideos:
                return allItems
            case .fourKOnly:
                return allItems.filter(\.is4K)
            case .fullHDAndBelow:
                return allItems.filter(\.is1080pOrBelow)
            }

        case .allPhotos:
            switch photoFilter {
            case .allPhotos:
                return allItems
            case .rawOnly:
                return allItems.filter(\.isRAW)
            case .screenshotsOnly:
                return allItems.filter(\.isScreenshot)
            case .largeOver3MB:
                return allItems.filter { $0.fileSizeBytes > 3_000_000 }
            }

        case .album:
            switch albumFilter {
            case .allMedia:
                return allItems
            case .photos:
                return allItems.filter { $0.mediaKind == .photo }
            case .videos:
                return allItems.filter { $0.mediaKind == .video }
            }
        }
    }

    private var selectedItemsOrdered: [BatchMediaItem] {
        // Keep Largest-First ordering from `allItems`
        allItems.filter { selectedIDs.contains($0.id) }
    }

    private var selectedTotalBytes: Int64 {
        selectedItemsOrdered.reduce(0) { $0 + max(0, $1.fileSizeBytes) }
    }

    private var selectedContainsVideos: Bool {
        selectedItemsOrdered.contains { $0.mediaKind == .video }
    }

    private var selectedContainsPhotos: Bool {
        selectedItemsOrdered.contains { $0.mediaKind == .photo }
    }

    private var shouldShowVideoPresetPicker: Bool {
        switch scope {
        case .allVideos:
            return true
        case .allPhotos:
            return false
        case .album:
            if selectedIDs.isEmpty {
                return albumFilter != .photos && filteredItems.contains { $0.mediaKind == .video }
            }
            return selectedContainsVideos
        }
    }

    private var shouldShowPhotoPresetPicker: Bool {
        switch scope {
        case .allVideos:
            return false
        case .allPhotos:
            return true
        case .album:
            if selectedIDs.isEmpty {
                return albumFilter != .videos && filteredItems.contains { $0.mediaKind == .photo }
            }
            return selectedContainsPhotos
        }
    }

    private var completedCount: Int { processedRecords.count }

    private var remainingCount: Int {
        activeQueueState?.pendingAssetIDs.count ?? max(0, queueTotalCount - completedCount)
    }

    private var compressedSuccessCount: Int {
        processedRecords.filter {
            if case .saved = $0.outcome { return true }
            return false
        }.count
    }

    private var skippedCount: Int {
        processedRecords.filter {
            if case .skipped = $0.outcome { return true }
            return false
        }.count
    }

    private var keepRunningBinding: Binding<Bool> {
        Binding(
            get: { backgroundManager.keepRunningInBackground },
            set: { newValue in
                HapticsManager.shared.buttonTap()
                backgroundManager.keepRunningInBackground = newValue
            }
        )
    }

    private var isBusyState: Bool {
        isRunningQueue || isPausedByIOS || isQueueFinished
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if isRunningQueue {
                queueRunnerView
            } else if isPausedByIOS {
                pausedByIOSView
            } else if isQueueFinished {
                queueSummaryView
            } else {
                selectionListView
            }

            if isBlackoutActive {
                oledBlackoutOverlay
                    .transition(.opacity)
                    .zIndex(200)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: isBlackoutActive)
        .modifier(OptionalNavigationTitleModifier(title: embeddedInHub ? nil : scope.navigationTitle))
        .toolbar(isBlackoutActive ? .hidden : .visible, for: .navigationBar)
        .statusBarHidden(isBlackoutActive)
        .persistentSystemOverlays(isBlackoutActive ? .hidden : .automatic)
        .toolbar {
            if isRunningQueue && !isBlackoutActive {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        HapticsManager.shared.buttonTap()
                        isBlackoutActive = true
                    } label: {
                        Image(systemName: "moon.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.85))
                    }
                    .accessibilityLabel("Enable OLED Blackout Mode")
                }
            }
        }
        .sheet(isPresented: $showTrashSheet) {
            TrashReviewSheet(libraryStore: libraryStore)
        }
        .alert("Select Top Largest Items", isPresented: $showCustomCountAlert) {
            TextField("e.g. 250", text: $customCountText)
                .keyboardType(.numberPad)
            Button("Select") {
                applyCustomTopSelection()
            }
            Button("Cancel", role: .cancel) {
                customCountText = ""
            }
        } message: {
            Text("Type how many of the largest items in the current view (up to \(filteredItems.count.formatted())) to select.")
        }
        .task {
            if let saved = await queuePersistence.load(), !isRunningQueue && !isPausedByIOS {
                unfinishedSavedQueue = saved
            }
            if allItems.isEmpty {
                startMediaSizeScan()
            }
        }
        .onChange(of: isBusyState) { _, busy in
            onBusyStateChange?(busy)
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active && isPausedByIOS {
                autoResumePausedBatch()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            if isPausedByIOS {
                autoResumePausedBatch()
            }
        }
        .onDisappear {
            scanTask?.cancel()
            scanTask = nil
            isBlackoutActive = false
            onBusyStateChange?(false)
            if isRunningQueue {
                stopActiveQueueKeepingPersistence()
            } else {
                UIApplication.shared.isIdleTimerDisabled = false
                backgroundManager.stopBatchSession(succeeded: false)
            }
        }
    }

    // MARK: - Phase 1: Largest-First Selection View

    private var selectionListView: some View {
        VStack(spacing: 0) {
            if isScanning {
                VStack(spacing: 8) {
                    HStack {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.mini).tint(Color(red: 0.34, green: 0.86, blue: 1.0))
                            Text("Sorting \(scope.displayScopeLabel.lowercased()) by size…")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white)
                        }
                        Spacer()
                        Text("\(scanCompleted.formatted()) / \(scanTotal.formatted())")
                            .font(.caption2.monospacedDigit().weight(.medium))
                            .foregroundStyle(.white.opacity(0.68))
                    }
                    ProgressView(value: scanTotal > 0 ? Double(scanCompleted) / Double(scanTotal) : 0)
                        .tint(Color(red: 0.34, green: 0.86, blue: 1.0))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Color(red: 0.08, green: 0.08, blue: 0.10))
            }

            if allItems.isEmpty && !isScanning && unfinishedSavedQueue == nil {
                ContentUnavailableView(
                    "No Media Found",
                    systemImage: "photo.on.rectangle.angled",
                    description: Text("No compressible items were found in \(scope.displayScopeLabel).")
                )
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 15) {
                        if let unfinished = unfinishedSavedQueue {
                            resumeUnfinishedBanner(unfinished)
                        }

                        scopeFilterBar

                        if shouldShowVideoPresetPicker {
                            videoSmartCapSelectorCard
                        }

                        if shouldShowPhotoPresetPicker {
                            photoSmartCapSelectorCard
                            livePhotosToggleCard
                        }

                        backgroundModeToggleCard
                        quickSelectCountBar

                        if filteredItems.isEmpty && !isScanning {
                            Text("No items match this filter.")
                                .font(.subheadline)
                                .foregroundStyle(.white.opacity(0.55))
                                .frame(maxWidth: .infinity, alignment: .center)
                                .padding(.vertical, 28)
                        } else {
                            LazyVStack(spacing: 8) {
                                ForEach(filteredItems) { item in
                                    BatchMediaSelectRow(
                                        item: item,
                                        isSelected: selectedIDs.contains(item.id),
                                        libraryStore: libraryStore
                                    ) {
                                        HapticsManager.shared.buttonTap()
                                        if selectedIDs.contains(item.id) {
                                            selectedIDs.remove(item.id)
                                        } else {
                                            selectedIDs.insert(item.id)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .padding(16)
                    .padding(.bottom, 16)
                }
                .safeAreaInset(edge: .bottom) {
                    startQueueFooter
                }
            }
        }
    }

    // MARK: - Scope Sub-Filters

    @ViewBuilder
    private var scopeFilterBar: some View {
        switch scope {
        case .allVideos:
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(BatchVideoFilter.allCases) { filter in
                        filterPill(
                            title: filter.title,
                            isSelected: videoFilter == filter,
                            accent: Color(red: 0.34, green: 0.86, blue: 1.0)
                        ) {
                            HapticsManager.shared.buttonTap()
                            videoFilter = filter
                        }
                    }
                }
            }

        case .allPhotos:
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(BatchPhotoFilter.allCases) { filter in
                        filterPill(
                            title: filter.title,
                            isSelected: photoFilter == filter,
                            accent: filter == .rawOnly
                                ? Color(red: 1.0, green: 0.72, blue: 0.24)
                                : Color(red: 0.26, green: 0.88, blue: 0.76)
                        ) {
                            HapticsManager.shared.buttonTap()
                            photoFilter = filter
                        }
                    }
                }
            }

        case .album:
            Picker("Album Media Filter", selection: $albumFilter) {
                ForEach(BatchAlbumMediaFilter.allCases) { filter in
                    Text(filter.title).tag(filter)
                }
            }
            .pickerStyle(.segmented)
        }
    }

    private func filterPill(title: String, isSelected: Bool, accent: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.bold))
                .foregroundStyle(isSelected ? .black : .white.opacity(0.84))
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(isSelected ? accent : Color.white.opacity(0.10), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Quick-Select Count Chips (Top 10 | 50 | 100 | 500 | All | Custom...)

    private var quickSelectCountBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("QUICK SELECT (LARGEST FIRST)")
                    .font(.caption2.weight(.bold))
                    .tracking(0.6)
                    .foregroundStyle(.white.opacity(0.48))

                Spacer()

                if !selectedIDs.isEmpty {
                    Button("Clear (\(selectedIDs.count.formatted()))") {
                        HapticsManager.shared.buttonTap()
                        selectedIDs.removeAll()
                    }
                    .font(.caption.weight(.bold).monospacedDigit())
                    .foregroundStyle(Color(red: 1.0, green: 0.42, blue: 0.46))
                    .buttonStyle(.plain)
                } else {
                    Text("\(filteredItems.count.formatted()) shown")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.45))
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach([10, 50, 100, 500], id: \.self) { count in
                        quickChip(title: "Top \(count)") {
                            selectTopLargest(count)
                        }
                        .disabled(filteredItems.isEmpty)
                    }

                    quickChip(title: "All (\(filteredItems.count.formatted()))") {
                        selectTopLargest(filteredItems.count)
                    }
                    .disabled(filteredItems.isEmpty)

                    quickChip(title: "Custom…", highlighted: true) {
                        HapticsManager.shared.buttonTap()
                        customCountText = ""
                        showCustomCountAlert = true
                    }
                    .disabled(filteredItems.isEmpty)
                }
            }
        }
    }

    private func selectTopLargest(_ count: Int) {
        HapticsManager.shared.buttonTap()
        let capped = max(0, min(count, filteredItems.count))
        selectedIDs = Set(filteredItems.prefix(capped).map(\.id))
    }

    private func applyCustomTopSelection() {
        let digits = customCountText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsed = Int(digits), parsed > 0 else { return }
        selectTopLargest(parsed)
    }

    private func quickChip(title: String, highlighted: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.bold).monospacedDigit())
                .foregroundStyle(highlighted ? Color(red: 0.34, green: 0.86, blue: 1.0) : .white)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(
                    highlighted
                        ? Color(red: 0.14, green: 0.78, blue: 0.96).opacity(0.16)
                        : Color.white.opacity(0.11),
                    in: Capsule()
                )
                .overlay(
                    Capsule().strokeBorder(
                        highlighted
                            ? Color(red: 0.34, green: 0.86, blue: 1.0).opacity(0.42)
                            : Color.white.opacity(0.10),
                        lineWidth: 0.75
                    )
                )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Preset Selector Cards

    private var videoSmartCapSelectorCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("VIDEO SMART CAP (STRICT NO-UPSCALE • KEEP FPS)")
                .font(.caption2.weight(.bold))
                .tracking(0.6)
                .foregroundStyle(.white.opacity(0.5))

            ForEach(SmartCapPreset.allCases) { preset in
                let isSelected = selectedVideoPreset == preset
                Button {
                    HapticsManager.shared.buttonTap()
                    selectedVideoPreset = preset
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .font(.title3)
                            .foregroundStyle(
                                isSelected ? Color(red: 0.34, green: 0.86, blue: 1.0) : .white.opacity(0.32)
                            )

                        VStack(alignment: .leading, spacing: 2) {
                            Text(preset.title)
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(.white)
                            Text(preset.subtitle)
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.60))
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(11)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(
                                isSelected
                                    ? Color(red: 0.14, green: 0.78, blue: 0.96).opacity(0.14)
                                    : Color(red: 0.085, green: 0.085, blue: 0.098)
                            )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(
                                isSelected
                                    ? Color(red: 0.34, green: 0.86, blue: 1.0).opacity(0.65)
                                    : Color.white.opacity(0.08),
                                lineWidth: 1
                            )
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var photoSmartCapSelectorCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("PHOTO & RAW HEIC PRESET (STRICT NO-UPSCALE)")
                .font(.caption2.weight(.bold))
                .tracking(0.6)
                .foregroundStyle(.white.opacity(0.5))

            ForEach(PhotoShrinkPreset.allCases) { preset in
                let isSelected = selectedPhotoPreset == preset
                Button {
                    HapticsManager.shared.buttonTap()
                    selectedPhotoPreset = preset
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .font(.title3)
                            .foregroundStyle(
                                isSelected ? Color(red: 0.26, green: 0.88, blue: 0.76) : .white.opacity(0.32)
                            )

                        VStack(alignment: .leading, spacing: 2) {
                            Text(preset.title)
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(.white)
                            Text(preset.subtitle)
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.60))
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(11)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(
                                isSelected
                                    ? Color(red: 0.18, green: 0.84, blue: 0.72).opacity(0.14)
                                    : Color(red: 0.085, green: 0.085, blue: 0.098)
                            )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(
                                isSelected
                                    ? Color(red: 0.26, green: 0.88, blue: 0.76).opacity(0.65)
                                    : Color.white.opacity(0.08),
                                lineWidth: 1
                            )
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var livePhotosToggleCard: some View {
        Toggle(isOn: $includeLivePhotos) {
            HStack(spacing: 11) {
                Image(systemName: "livephoto")
                    .font(.title3)
                    .foregroundStyle(Color(red: 1.0, green: 0.76, blue: 0.26))

                VStack(alignment: .leading, spacing: 2) {
                    Text("Include Live Photos (converts to still)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                    Text("Off by default so Live Photos are safely skipped without losing motion.")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.55))
                }
            }
        }
        .tint(Color(red: 1.0, green: 0.76, blue: 0.26))
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(Color(red: 0.085, green: 0.085, blue: 0.098), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
        )
    }

    private var backgroundModeToggleCard: some View {
        Toggle(isOn: keepRunningBinding) {
            HStack(spacing: 11) {
                Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                    .font(.title3)
                    .foregroundStyle(Color(red: 0.34, green: 0.86, blue: 1.0))

                VStack(alignment: .leading, spacing: 2) {
                    Text("Keep Running in Background")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                    Text("Continues while locked or switching apps without pausing your music.")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.55))
                }
            }
        }
        .tint(Color(red: 0.22, green: 0.78, blue: 0.96))
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(Color(red: 0.085, green: 0.085, blue: 0.098), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
        )
    }

    private func resumeUnfinishedBanner(_ saved: PersistedBatchQueueState) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "arrow.clockwise.circle.fill")
                .font(.title2)
                .foregroundStyle(Color(red: 0.34, green: 0.86, blue: 1.0))

            VStack(alignment: .leading, spacing: 2) {
                Text("Resume Unfinished Batch (\(saved.pendingAssetIDs.count) left)")
                    .font(.subheadline.weight(.bold).monospacedDigit())
                    .foregroundStyle(.white)
                let scopeLabel = saved.scopeTitle ?? "Batch Shrink"
                Text("\(scopeLabel) • \(ByteSizeFormatter.format(saved.totalSavedBytes)) saved so far")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.62))
            }

            Spacer(minLength: 4)

            Button("Resume") {
                HapticsManager.shared.buttonTap()
                unfinishedSavedQueue = nil
                resumeQueue(from: saved)
            }
            .font(.caption.weight(.bold))
            .foregroundStyle(.black)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Color(red: 0.34, green: 0.86, blue: 1.0), in: Capsule())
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
            .accessibilityLabel("Dismiss unfinished batch")
        }
        .padding(13)
        .background(Color(red: 0.08, green: 0.11, blue: 0.13), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color(red: 0.34, green: 0.86, blue: 1.0).opacity(0.42), lineWidth: 1)
        )
    }

    private var startQueueFooter: some View {
        VStack(spacing: 8) {
            Button {
                startFreshBatchQueue()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles")
                        .font(.body.weight(.bold))
                    Text(startButtonTitle)
                        .font(.headline.weight(.bold).monospacedDigit())
                        .lineLimit(1)
                }
                .foregroundStyle(.black)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .background(
                    selectedIDs.isEmpty
                        ? Color.white.opacity(0.28)
                        : Color(red: 0.34, green: 0.86, blue: 1.0),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                )
            }
            .buttonStyle(.plain)
            .disabled(selectedIDs.isEmpty)

            Text("Preserves dates, GPS, favorites & album memberships • Originals move safely to Trash Queue.")
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.48))
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 10)
        .background(Color.black.opacity(0.92).background(.ultraThinMaterial).ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) {
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 0.75)
        }
    }

    private var startButtonTitle: String {
        let count = selectedIDs.count
        guard count > 0 else { return "Select Items to Shrink" }
        let noun: String = {
            if selectedContainsVideos && !selectedContainsPhotos { return count == 1 ? "Video" : "Videos" }
            if selectedContainsPhotos && !selectedContainsVideos { return count == 1 ? "Photo" : "Photos" }
            return count == 1 ? "Item" : "Items"
        }()
        if selectedTotalBytes > 0 {
            return "Shrink \(count.formatted()) \(noun) (\(ByteSizeFormatter.format(selectedTotalBytes)))"
        }
        return "Shrink \(count.formatted()) \(noun)"
    }

    // MARK: - Phase 2: Sequential Queue Runner (With Mini SweepBot Avatar)

    private var queueRunnerView: some View {
        let displayIndex = min(completedCount + 1, max(queueTotalCount, 1))

        return VStack(spacing: 18) {
            Spacer(minLength: 6)

            VStack(spacing: 14) {
                HStack(spacing: 12) {
                    SweepBotView(mood: .miniActive, size: 54)

                    VStack(alignment: .leading, spacing: 3) {
                        Text("Processing \(displayIndex.formatted()) of \(queueTotalCount.formatted())")
                            .font(.headline.monospacedDigit())
                            .foregroundStyle(.white)
                        Text(activePresetSummaryTag)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color(red: 0.34, green: 0.86, blue: 1.0))
                    }

                    Spacer()
                }

                ProgressView(
                    value: queueTotalCount > 0
                        ? min(1.0, (Double(completedCount) + currentItemProgress) / Double(queueTotalCount))
                        : 0
                )
                .tint(Color(red: 0.20, green: 0.86, blue: 0.48))

                Divider().background(Color.white.opacity(0.08))

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(currentPhaseLabel.isEmpty ? "Shrinking…" : currentPhaseLabel)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.9))
                        Spacer()
                        Text("\(Int(min(max(currentItemProgress, 0), 1) * 100))%")
                            .font(.subheadline.weight(.bold).monospacedDigit())
                            .foregroundStyle(Color(red: 0.34, green: 0.86, blue: 1.0))
                    }

                    ProgressView(value: min(max(currentItemProgress, 0), 1))
                        .tint(Color(red: 0.34, green: 0.86, blue: 1.0))

                    if let active = currentActiveItem {
                        let details: String = active.mediaKind == .video
                            ? "\(active.resolutionTag) • \(AssetMetadataOverlay.formattedDuration(active.duration)) • \(active.fileSizeBytes > 0 ? ByteSizeFormatter.format(active.fileSizeBytes) : "iCloud")"
                            : "\(active.resolutionTag) • \(active.pixelWidth)×\(active.pixelHeight) • \(active.fileSizeBytes > 0 ? ByteSizeFormatter.format(active.fileSizeBytes) : "iCloud")"
                        Text(details)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.56))
                    }
                }
            }
            .padding(16)
            .background(Color(red: 0.085, green: 0.085, blue: 0.098), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.09), lineWidth: 1)
            )

            // Live Rolling Total Space Saved
            HStack {
                Label("Total Space Saved So Far", systemImage: "internaldrive.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.82))
                Spacer()
                Text(ByteSizeFormatter.format(totalSavedBytes))
                    .font(.headline.weight(.bold).monospacedDigit())
                    .foregroundStyle(Color(red: 0.20, green: 0.86, blue: 0.48))
                    .contentTransition(.numericText())
            }
            .padding(15)
            .background(Color(red: 0.08, green: 0.11, blue: 0.10), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color(red: 0.20, green: 0.86, blue: 0.48).opacity(0.32), lineWidth: 1)
            )

            if !processedRecords.isEmpty {
                ScrollView(showsIndicators: false) {
                    LazyVStack(spacing: 8) {
                        ForEach(processedRecords.reversed()) { record in
                            processedRecordRow(record)
                        }
                    }
                }
                .frame(maxHeight: 210)
            }

            Spacer()

            VStack(spacing: 10) {
                Text(
                    backgroundManager.keepRunningInBackground
                        ? "Background keep-alive active • Tap the moon icon for zero-glow OLED mode."
                        : "Screen stays awake while shrinking 1 item at a time for low RAM usage."
                )
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.45))
                .multilineTextAlignment(.center)

                Button(role: .destructive) {
                    cancelAndClearQueue()
                } label: {
                    Text("Cancel & Clear Queue")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(Color(red: 1.0, green: 0.36, blue: 0.40))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(Color(red: 1.0, green: 0.25, blue: 0.31).opacity(0.16), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(18)
    }

    private var activePresetSummaryTag: String {
        switch scope {
        case .allVideos:
            return selectedVideoPreset.shortTitle
        case .allPhotos:
            return selectedPhotoPreset.shortTitle
        case .album(_, let title):
            return "\(title) • \(selectedPhotoPreset.shortTitle) / \(selectedVideoPreset.shortTitle)"
        }
    }

    // MARK: - Paused by iOS Interruption Recovery View

    private var pausedByIOSView: some View {
        VStack(spacing: 20) {
            Spacer()

            ZStack {
                Circle()
                    .fill(Color(red: 1.0, green: 0.68, blue: 0.24).opacity(0.16))
                    .frame(width: 84, height: 84)
                Image(systemName: "pause.circle.fill")
                    .font(.system(size: 44))
                    .foregroundStyle(Color(red: 1.0, green: 0.72, blue: 0.28))
            }

            VStack(spacing: 8) {
                Text("Paused by iOS")
                    .font(.title2.bold())
                    .foregroundStyle(.white)

                Text("iOS temporarily paused background media encoding while another app was active. Tap below to resume the remaining \(remainingCount.formatted()) \(remainingCount == 1 ? "item" : "items") cleanly.")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.65))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)
            }

            VStack(spacing: 12) {
                Button {
                    HapticsManager.shared.buttonTap()
                    autoResumePausedBatch()
                } label: {
                    Label("Resume Remaining (\(remainingCount.formatted()))", systemImage: "play.fill")
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(Color(red: 0.34, green: 0.86, blue: 1.0), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .buttonStyle(.plain)

                Button(role: .destructive) {
                    cancelAndClearQueue()
                } label: {
                    Text("Cancel & Clear Queue")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color(red: 1.0, green: 0.38, blue: 0.42))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 6)

            Spacer()
        }
        .padding(22)
    }

    // MARK: - Minimal OLED Blackout Overlay

    private var oledBlackoutOverlay: some View {
        let displayIndex = min(completedCount + 1, max(queueTotalCount, 1))

        return ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 10) {
                Text("Compressing \(displayIndex.formatted()) of \(queueTotalCount.formatted()) • \(ByteSizeFormatter.format(totalSavedBytes)) saved")
                    .font(.subheadline.weight(.medium).monospacedDigit())
                    .foregroundStyle(Color.white.opacity(0.35))
                    .multilineTextAlignment(.center)

                Text("Tap anywhere to wake")
                    .font(.caption)
                    .foregroundStyle(Color.white.opacity(0.26))
            }
            .padding(.horizontal, 28)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            isBlackoutActive = false
        }
    }

    // MARK: - Phase 3: SweepBot Celebratory Summary Card

    private var queueSummaryView: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 18) {
                VStack(spacing: 10) {
                    SweepBotView(mood: .celebrating, size: 172)

                    Text("Batch Shrink Complete")
                        .font(.title2.bold())
                        .foregroundStyle(.white)

                    Text("\(ByteSizeFormatter.formatHero(displayedSummarySavedBytes)) Saved")
                        .font(.system(.title, design: .rounded).weight(.heavy).monospacedDigit())
                        .foregroundStyle(
                            LinearGradient(
                                colors: [
                                    Color(red: 0.24, green: 0.94, blue: 0.60),
                                    Color(red: 0.34, green: 0.88, blue: 1.0)
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .contentTransition(.numericText())
                        .onAppear {
                            animateSummaryCounter()
                        }

                    HStack(spacing: 14) {
                        Label("\(compressedSuccessCount.formatted()) shrunk", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.white.opacity(0.88))
                        if skippedCount > 0 {
                            Label("\(skippedCount.formatted()) skipped", systemImage: "minus.circle")
                                .foregroundStyle(.white.opacity(0.58))
                        }
                    }
                    .font(.caption.weight(.semibold).monospacedDigit())
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 18)
                .padding(.vertical, 20)
                .background(Color(red: 0.075, green: 0.10, blue: 0.105), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [
                                    Color(red: 0.24, green: 0.94, blue: 0.60).opacity(0.45),
                                    Color(red: 0.34, green: 0.88, blue: 1.0).opacity(0.22)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 1
                        )
                )

                if libraryStore.trashCount > 0 {
                    Button {
                        HapticsManager.shared.buttonTap()
                        showTrashSheet = true
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "trash.fill")
                            Text("Empty Originals in Trash Queue (\(libraryStore.trashCount.formatted()))")
                                .font(.headline.weight(.bold).monospacedDigit())
                        }
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(Color(red: 0.92, green: 0.22, blue: 0.28), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    isQueueFinished = false
                    processedRecords = []
                    selectedIDs.removeAll()
                    startMediaSizeScan()
                } label: {
                    Text("Shrink More Items")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(Color.white.opacity(0.11), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                }
                .buttonStyle(.plain)

                if !processedRecords.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("QUEUE RESULTS")
                            .font(.caption2.weight(.bold))
                            .tracking(0.7)
                            .foregroundStyle(.white.opacity(0.45))

                        ForEach(processedRecords) { record in
                            processedRecordRow(record)
                        }
                    }
                }
            }
            .padding(18)
        }
    }

    private func processedRecordRow(_ record: PersistedBatchRecord) -> some View {
        HStack(spacing: 10) {
            switch record.outcome {
            case .saved(let orig, let comp, let fps):
                let savedBytes = max(0, orig - comp)
                let savedPct = orig > 0 ? Int((Double(savedBytes) / Double(orig) * 100.0).rounded()) : 0
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(Color(red: 0.20, green: 0.86, blue: 0.48))
                VStack(alignment: .leading, spacing: 2) {
                    if record.mediaKind == .video {
                        Text("\(record.resolutionTag) • \(AssetMetadataOverlay.formattedDuration(record.duration)) • \(Int(fps.rounded())) fps")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                    } else {
                        Text("\(record.resolutionTag) • HEIC")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                    }
                    Text("\(ByteSizeFormatter.format(orig)) → \(ByteSizeFormatter.format(comp)) (-\(savedPct)%) • Original queued")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.62))
                }
                Spacer()
                Text("-\(ByteSizeFormatter.format(savedBytes))")
                    .font(.caption.weight(.bold).monospacedDigit())
                    .foregroundStyle(Color(red: 0.20, green: 0.86, blue: 0.48))

            case .skipped(let reason):
                Image(systemName: "minus.circle.fill")
                    .foregroundStyle(.white.opacity(0.45))
                VStack(alignment: .leading, spacing: 2) {
                    let header = record.mediaKind == .video
                        ? "\(record.resolutionTag) • \(AssetMetadataOverlay.formattedDuration(record.duration))"
                        : record.resolutionTag
                    Text(header)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.75))
                    Text("Skipped • \(reason)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.55))
                }
                Spacer()

            case .failed(let msg):
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(Color(red: 1.0, green: 0.56, blue: 0.24))
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(record.resolutionTag) • Failed")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                    Text(msg)
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.55))
                        .lineLimit(2)
                }
                Spacer()
            }
        }
        .padding(12)
        .background(Color(red: 0.085, green: 0.085, blue: 0.098), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: - Progressive Off-Main Size & Format Scan

    private func startMediaSizeScan() {
        scanTask?.cancel()

        let fetchResult: PHFetchResult<PHAsset>
        switch scope {
        case .allVideos:
            fetchResult = libraryStore.fetchAssets(for: .videos, sortOrder: .newestFirst, timeFilter: .allTime)
        case .allPhotos:
            let options = PHFetchOptions()
            options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
            options.includeHiddenAssets = false
            options.includeAllBurstAssets = false
            fetchResult = PHAsset.fetchAssets(with: .image, options: options)
        case .album(let localIdentifier, let title):
            fetchResult = libraryStore.fetchAssets(
                for: .album(localIdentifier: localIdentifier, title: title),
                sortOrder: .newestFirst,
                timeFilter: .allTime
            )
        }

        // Fast O(1) lookup set of RAW asset IDs from Apple's native smartAlbumRAW
        let rawSmartAlbumIDs: Set<String> = {
            if case .allVideos = scope { return [] }
            let rawFetch = libraryStore.fetchAssets(for: .spaceHog(.rawPhotos), sortOrder: .newestFirst, timeFilter: .allTime)
            var ids = Set<String>()
            ids.reserveCapacity(rawFetch.count)
            rawFetch.enumerateObjects { asset, _, _ in
                ids.insert(asset.localIdentifier)
            }
            return ids
        }()

        let total = fetchResult.count
        scanTotal = total
        scanCompleted = 0
        isScanning = total > 0

        guard total > 0 else {
            allItems = []
            return
        }

        let box = SendableMediaFetchBox(fetchResult: fetchResult)
        let cachedSizes = libraryStore.allCachedFileSizesSnapshot()

        scanTask = Task.detached(priority: .userInitiated) {
            var rows: [BatchMediaItem] = []
            rows.reserveCapacity(total)
            var newlyComputed: [String: Int64] = [:]

            let batch = 150
            var idx = 0
            while idx < total {
                if Task.isCancelled { return }
                let end = min(idx + batch, total)
                autoreleasepool {
                    for i in idx..<end {
                        let asset = box.fetchResult.object(at: i)
                        guard asset.mediaType == .image || asset.mediaType == .video else { continue }
                        let id = asset.localIdentifier
                        let bytes: Int64
                        if let cached = cachedSizes[id], cached > 0 {
                            bytes = cached
                        } else {
                            let computed = FileSizeCacheStore.computeAssetByteSize(asset)
                            bytes = computed
                            if computed > 0 {
                                newlyComputed[id] = computed
                            }
                        }

                        let isVideo = asset.mediaType == .video
                        let isRAW = !isVideo && (rawSmartAlbumIDs.contains(id) || (bytes > 18_000_000 && PhotoCompressorService.isRAWAsset(asset)))

                        rows.append(
                            BatchMediaItem(
                                id: id,
                                mediaKind: isVideo ? .video : .photo,
                                pixelWidth: asset.pixelWidth,
                                pixelHeight: asset.pixelHeight,
                                duration: isVideo ? asset.duration : 0,
                                fileSizeBytes: bytes,
                                creationDate: asset.creationDate,
                                isRAW: isRAW,
                                isScreenshot: asset.mediaSubtypes.contains(.photoScreenshot),
                                isLivePhoto: asset.mediaSubtypes.contains(.photoLive)
                            )
                        )
                    }
                }
                idx = end
                let done = idx
                await MainActor.run {
                    scanCompleted = done
                }
            }

            if Task.isCancelled { return }

            rows.sort { lhs, rhs in
                let lk = lhs.fileSizeBytes > 0
                let rk = rhs.fileSizeBytes > 0
                if lk != rk { return lk }
                if lhs.fileSizeBytes == rhs.fileSizeBytes {
                    return (lhs.creationDate ?? .distantPast) > (rhs.creationDate ?? .distantPast)
                }
                return lhs.fileSizeBytes > rhs.fileSizeBytes
            }

            let finalRows = rows
            let discovered = newlyComputed
            await MainActor.run {
                if !discovered.isEmpty {
                    libraryStore.mergeComputedFileSizes(discovered)
                }
                allItems = finalRows
                isScanning = false
            }
        }
    }

    // MARK: - Sequential 1-at-a-Time Queue Runner + Persistence + Interruption Recovery

    private func startFreshBatchQueue() {
        let targets = selectedItemsOrdered
        guard !targets.isEmpty else { return }

        HapticsManager.shared.buttonTap()
        unfinishedSavedQueue = nil

        let orderedIDs = targets.map(\.id)
        let initialState = PersistedBatchQueueState(
            orderedAssetIDs: orderedIDs,
            pendingAssetIDs: orderedIDs,
            preset: selectedVideoPreset,
            photoPreset: selectedPhotoPreset,
            includeLivePhotos: includeLivePhotos,
            targetAlbumID: scope.targetAlbumID,
            scopeTitle: scope.displayScopeLabel,
            completedRecords: [],
            totalSavedBytes: 0
        )
        resumeQueue(from: initialState)
    }

    private func autoResumePausedBatch() {
        guard isPausedByIOS, let state = activeQueueState, !state.pendingAssetIDs.isEmpty else {
            return
        }
        resumeQueue(from: state)
    }

    private func resumeQueue(from initialState: PersistedBatchQueueState) {
        queueTask?.cancel()
        activeHandle.cancel()

        selectedVideoPreset = initialState.preset
        selectedPhotoPreset = initialState.photoPreset
        includeLivePhotos = initialState.includeLivePhotos
        activeQueueState = initialState
        processedRecords = initialState.completedRecords
        totalSavedBytes = initialState.totalSavedBytes
        queueTotalCount = max(
            initialState.orderedAssetIDs.count,
            initialState.completedRecords.count + initialState.pendingAssetIDs.count
        )

        isPausedByIOS = false
        isQueueFinished = false
        isRunningQueue = true
        currentItemProgress = 0
        currentPhaseLabel = "Preparing…"

        UIApplication.shared.isIdleTimerDisabled = true
        backgroundManager.startBatchSession(
            totalCount: queueTotalCount,
            completedCount: processedRecords.count,
            savedBytes: totalSavedBytes
        )

        let rowLookup = Dictionary(uniqueKeysWithValues: allItems.map { ($0.id, $0) })

        queueTask = Task { @MainActor in
            var state = initialState
            await queuePersistence.save(state)

            var pausedDueToInterruption = false
            var cancelledByUser = false

            while let nextID = state.pendingAssetIDs.first {
                if Task.isCancelled {
                    cancelledByUser = true
                    break
                }

                let fetched = PHAsset.fetchAssets(withLocalIdentifiers: [nextID], options: nil)
                guard let asset = fetched.firstObject else {
                    state.pendingAssetIDs.removeFirst()
                    activeQueueState = state
                    await queuePersistence.save(state)
                    continue
                }

                let row = rowLookup[nextID]
                    ?? BatchMediaItem.fromAsset(asset, cachedBytes: libraryStore.cachedFileSize(for: nextID))

                currentActiveItem = row
                currentItemProgress = 0
                currentPhaseLabel = (asset.mediaType == .video) ? "Loading video…" : "Loading photo…"

                let handle = CompressionCancellationHandle()
                activeHandle = handle
                let startedInBackground = (UIApplication.shared.applicationState != .active)

                do {
                    let record: PersistedBatchRecord

                    if asset.mediaType == .video {
                        let result = try await VideoCompressorService.compressWithSmartCap(
                            phAsset: asset,
                            preset: state.preset,
                            targetAlbumID: state.targetAlbumID,
                            knownOriginalBytes: row.fileSizeBytes,
                            cancellation: handle
                        ) { progress in
                            Task { @MainActor in
                                switch progress {
                                case .downloadingFromCloud(let p):
                                    currentPhaseLabel = "Downloading video from iCloud…"
                                    currentItemProgress = p
                                case .transcoding(let p):
                                    currentPhaseLabel = "Shrinking HEVC (Native FPS)…"
                                    currentItemProgress = p
                                case .savingToLibrary:
                                    currentPhaseLabel = "Saving copy to Photos…"
                                    currentItemProgress = 1.0
                                }
                            }
                        }

                        switch result {
                        case .saved(let orig, let comp, let fps, _, _):
                            let saved = max(0, orig - comp)
                            state.totalSavedBytes += saved
                            withAnimation(.easeOut(duration: 0.2)) {
                                totalSavedBytes = state.totalSavedBytes
                            }
                            libraryStore.recordCompressionSaved(originalAssetID: nextID, bytesSaved: saved)
                            libraryStore.queueAssetsForTrash([nextID])
                            record = PersistedBatchRecord(
                                id: nextID,
                                resolutionTag: row.resolutionTag,
                                duration: row.duration,
                                mediaKind: .video,
                                outcome: .saved(originalBytes: orig, compressedBytes: comp, fps: fps)
                            )

                        case .skipped(let reason, _, _):
                            record = PersistedBatchRecord(
                                id: nextID,
                                resolutionTag: row.resolutionTag,
                                duration: row.duration,
                                mediaKind: .video,
                                outcome: .skipped(reason: reason)
                            )
                        }
                    } else {
                        let result = try await PhotoCompressorService.compressAndSave(
                            phAsset: asset,
                            preset: state.photoPreset,
                            includeLivePhotos: state.includeLivePhotos,
                            targetAlbumID: state.targetAlbumID,
                            knownOriginalBytes: row.fileSizeBytes,
                            cancellation: handle
                        ) { progress in
                            Task { @MainActor in
                                switch progress {
                                case .downloadingFromCloud(let p):
                                    currentPhaseLabel = "Downloading photo from iCloud…"
                                    currentItemProgress = p * 0.5
                                case .encoding:
                                    currentPhaseLabel = row.isRAW ? "Encoding ProRAW → HEIC…" : "Encoding Display P3 HEIC…"
                                    currentItemProgress = 0.72
                                case .savingToLibrary:
                                    currentPhaseLabel = "Saving HEIC to Photos…"
                                    currentItemProgress = 0.96
                                }
                            }
                        }

                        switch result {
                        case .saved(let orig, let comp, _, _):
                            let saved = max(0, orig - comp)
                            state.totalSavedBytes += saved
                            withAnimation(.easeOut(duration: 0.2)) {
                                totalSavedBytes = state.totalSavedBytes
                            }
                            libraryStore.recordCompressionSaved(originalAssetID: nextID, bytesSaved: saved)
                            libraryStore.queueAssetsForTrash([nextID])
                            record = PersistedBatchRecord(
                                id: nextID,
                                resolutionTag: row.resolutionTag,
                                duration: 0,
                                mediaKind: .photo,
                                outcome: .saved(originalBytes: orig, compressedBytes: comp, fps: 0)
                            )

                        case .skipped(let reason, _, _):
                            record = PersistedBatchRecord(
                                id: nextID,
                                resolutionTag: row.resolutionTag,
                                duration: 0,
                                mediaKind: .photo,
                                outcome: .skipped(reason: reason)
                            )
                        }
                    }

                    state.pendingAssetIDs.removeFirst()
                    state.completedRecords.append(record)
                    processedRecords = state.completedRecords
                    activeQueueState = state

                    await queuePersistence.save(state)
                    backgroundManager.updateProgress(
                        completedCount: state.completedRecords.count,
                        totalCount: queueTotalCount,
                        savedBytes: state.totalSavedBytes
                    )
                } catch is CancellationError {
                    cancelledByUser = true
                    break
                } catch {
                    let appNotActive = startedInBackground || (UIApplication.shared.applicationState != .active)
                    if BatchQueuePersistenceStore.isRecoverableBackgroundInterruption(
                        error,
                        appWasBackgrounded: appNotActive
                    ) {
                        pausedDueToInterruption = true
                        activeQueueState = state
                        await queuePersistence.save(state)
                        backgroundManager.notifyBatchPausedByIOS(remainingCount: state.pendingAssetIDs.count)
                        break
                    }

                    let failRecord = PersistedBatchRecord(
                        id: nextID,
                        resolutionTag: row.resolutionTag,
                        duration: row.duration,
                        mediaKind: row.mediaKind,
                        outcome: .failed(message: error.localizedDescription)
                    )
                    state.pendingAssetIDs.removeFirst()
                    state.completedRecords.append(failRecord)
                    processedRecords = state.completedRecords
                    activeQueueState = state
                    await queuePersistence.save(state)
                    backgroundManager.updateProgress(
                        completedCount: state.completedRecords.count,
                        totalCount: queueTotalCount,
                        savedBytes: state.totalSavedBytes
                    )
                }
            }

            UIApplication.shared.isIdleTimerDisabled = false
            isBlackoutActive = false
            currentActiveItem = nil
            isRunningQueue = false

            if pausedDueToInterruption {
                isPausedByIOS = true
                backgroundManager.stopBatchSession(succeeded: false)
            } else if cancelledByUser {
                backgroundManager.stopBatchSession(succeeded: false)
            } else {
                await queuePersistence.clear()
                activeQueueState = nil
                unfinishedSavedQueue = nil
                isQueueFinished = true
                backgroundManager.stopBatchSession(succeeded: true)

                let shrunk = state.completedRecords.filter {
                    if case .saved = $0.outcome { return true }
                    return false
                }.count
                backgroundManager.notifyBatchCompletedIfBackgrounded(
                    shrunkCount: shrunk,
                    savedBytes: state.totalSavedBytes
                )
                if shrunk > 0 {
                    HapticsManager.shared.celebrationSequence()
                }
            }
        }
    }

    private func stopActiveQueueKeepingPersistence() {
        activeHandle.cancel()
        queueTask?.cancel()
        queueTask = nil
        UIApplication.shared.isIdleTimerDisabled = false
        isBlackoutActive = false
        isRunningQueue = false
        backgroundManager.stopBatchSession(succeeded: false)
    }

    private func animateSummaryCounter() {
        let target = totalSavedBytes
        guard target > 0 else {
            displayedSummarySavedBytes = 0
            return
        }
        if reduceMotion {
            displayedSummarySavedBytes = target
            return
        }
        displayedSummarySavedBytes = 0
        Task { @MainActor in
            let steps = 14
            for step in 1...steps {
                let fraction = Double(step) / Double(steps)
                let eased = 1.0 - pow(1.0 - fraction, 3.0)
                withAnimation(.easeOut(duration: 0.055)) {
                    displayedSummarySavedBytes = Int64((Double(target) * eased).rounded())
                }
                try? await Task.sleep(nanoseconds: 45_000_000)
            }
            withAnimation(.easeOut(duration: 0.08)) {
                displayedSummarySavedBytes = target
            }
        }
    }

    private func cancelAndClearQueue() {
        HapticsManager.shared.buttonTap()
        activeHandle.cancel()
        queueTask?.cancel()
        queueTask = nil
        UIApplication.shared.isIdleTimerDisabled = false
        isBlackoutActive = false
        isRunningQueue = false
        isPausedByIOS = false
        activeQueueState = nil
        unfinishedSavedQueue = nil
        backgroundManager.stopBatchSession(succeeded: false)

        Task {
            await queuePersistence.clear()
        }

        if !processedRecords.isEmpty {
            isQueueFinished = true
        }
    }
}

// MARK: - Optional Navigation Title Modifier (Avoids Title Overwrite Inside Tabbed Hub)

private struct OptionalNavigationTitleModifier: ViewModifier {
    let title: String?

    func body(content: Content) -> some View {
        if let title {
            content
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbarBackground(Color.black, for: .navigationBar)
                .toolbarBackground(.visible, for: .navigationBar)
        } else {
            content
        }
    }
}

// MARK: - Selectable Media Row (Photos, ProRAW & Videos)

private struct BatchMediaSelectRow: View {
    let item: BatchMediaItem
    let isSelected: Bool
    let libraryStore: PhotoLibraryStore
    let onToggle: () -> Void

    @Environment(\.displayScale) private var displayScale
    @State private var thumbnail: UIImage?
    @State private var fps: Double?
    @State private var requestID: PHImageRequestID = PHInvalidImageRequestID

    private var accentColor: Color {
        if item.isRAW { return Color(red: 1.0, green: 0.72, blue: 0.24) }
        if item.mediaKind == .video { return Color(red: 0.34, green: 0.86, blue: 1.0) }
        return Color(red: 0.26, green: 0.88, blue: 0.76)
    }

    var body: some View {
        Button(action: onToggle) {
            HStack(spacing: 12) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? accentColor : .white.opacity(0.3))

                ZStack(alignment: .bottomTrailing) {
                    Color(red: 0.12, green: 0.12, blue: 0.14)
                    if let thumbnail {
                        Image(uiImage: thumbnail)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: 58, height: 58)
                            .clipped()
                    } else {
                        Image(systemName: item.mediaKind == .video ? "video.fill" : "photo.fill")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.35))
                    }

                    if item.mediaKind == .video {
                        Image(systemName: "play.fill")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(4)
                            .background(Color.black.opacity(0.68), in: Circle())
                            .padding(4)
                    } else if item.isRAW {
                        Text("RAW")
                            .font(.system(size: 8, weight: .heavy))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1.5)
                            .background(Color(red: 1.0, green: 0.76, blue: 0.28), in: Capsule())
                            .padding(4)
                    }
                }
                .frame(width: 58, height: 58)
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(primaryBadgeLabel)
                            .font(.caption.weight(.bold))
                            .foregroundStyle((item.is4K || item.isRAW) ? accentColor : .white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(
                                (item.is4K || item.isRAW)
                                    ? accentColor.opacity(0.18)
                                    : Color.white.opacity(0.10),
                                in: Capsule()
                            )

                        if item.mediaKind == .video {
                            Text(AssetMetadataOverlay.formattedDuration(item.duration))
                                .font(.caption.monospacedDigit().weight(.medium))
                                .foregroundStyle(.white.opacity(0.7))
                        } else if item.isLivePhoto {
                            Text("LIVE")
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundStyle(Color(red: 1.0, green: 0.78, blue: 0.30))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(Color(red: 1.0, green: 0.72, blue: 0.24).opacity(0.16), in: Capsule())
                        }
                    }

                    if let date = item.creationDate {
                        Text(date.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.5))
                    }
                }

                Spacer(minLength: 6)

                Text(item.fileSizeBytes > 0 ? ByteSizeFormatter.format(item.fileSizeBytes) : "iCloud")
                    .font(.subheadline.weight(.bold).monospacedDigit())
                    .foregroundStyle(item.fileSizeBytes > 0 ? .white : Color(red: 0.62, green: 0.80, blue: 1.0))
            }
            .padding(11)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(
                        isSelected
                            ? accentColor.opacity(0.10)
                            : Color(red: 0.085, green: 0.085, blue: 0.098)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(
                        isSelected ? accentColor.opacity(0.55) : Color.white.opacity(0.07),
                        lineWidth: 1
                    )
            )
        }
        .buttonStyle(.plain)
        .task(id: item.id) {
            loadThumbAndMetadata()
        }
        .onDisappear {
            if requestID != PHInvalidImageRequestID {
                MediaCacheManager.shared.cancelRequest(requestID)
                requestID = PHInvalidImageRequestID
            }
        }
    }

    private var primaryBadgeLabel: String {
        if item.mediaKind == .video, let fps, fps > 0 {
            return "\(item.resolutionTag) • \(Int(fps.rounded()))fps"
        }
        return item.resolutionTag
    }

    private func loadThumbAndMetadata() {
        guard thumbnail == nil else { return }
        let fetched = PHAsset.fetchAssets(withLocalIdentifiers: [item.id], options: nil)
        guard let asset = fetched.firstObject else { return }

        let px = MediaCacheManager.pixelSize(for: CGSize(width: 58, height: 58), displayScale: displayScale)
        requestID = MediaCacheManager.shared.requestGridThumbnail(for: asset, targetPixelSize: px) { img in
            if let img { thumbnail = img }
        }

        if item.mediaKind == .video {
            if let cached = libraryStore.cachedVideoFPS(for: item.id) {
                fps = cached
            } else {
                Task {
                    fps = await libraryStore.resolveVideoFPS(for: asset)
                }
            }
        }
    }
}
