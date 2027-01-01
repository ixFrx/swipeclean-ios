import SwiftUI

/// Clean 3-tab bottom navigation architecture for SwipeClean v5.1:
/// - **Clean**: Simple, calm, actionable Home dashboard
/// - **Folders**: Albums, Years, Special Media Types, and Smart Finds with top search
/// - **Tools**: Storage & Bloat Report, Near-Duplicate Finder, and Files Cleaner
/// Each tab owns ONE single root `NavigationStack` so back navigation and swipe-back stay rock-solid.
/// Also observes `BatchNotificationManager.shared.pendingRoute` for interactive notification deep links.
struct MainTabView: View {
    let libraryStore: PhotoLibraryStore

    @EnvironmentObject private var languageManager: AppLanguageManager
    @State private var selectedTab: Int = 0
    @State private var notificationManager = BatchNotificationManager.shared
    @State private var batchEngine = ChunkedBatchEngine.shared

    @State private var showDeepLinkTrashSheet = false
    @State private var showDeepLinkSummaryRunner = false
    @State private var deepLinkResumeLaunch: ActiveWaveLaunch?

    var body: some View {
        let _ = languageManager.language
        TabView(selection: $selectedTab) {
            CleanHomeView(libraryStore: libraryStore)
                .tabItem {
                    Label(L10n.t("Clean"), systemImage: "sparkles")
                }
                .tag(0)

            FoldersHubView(libraryStore: libraryStore)
                .tabItem {
                    Label(L10n.t("Folders"), systemImage: "folder.fill")
                }
                .tag(1)

            ToolsHubView(libraryStore: libraryStore)
                .tabItem {
                    Label(L10n.t("Tools"), systemImage: "wrench.and.screwdriver.fill")
                }
                .tag(2)
        }
        .tint(OLEDTheme.cyanAccent)
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showDeepLinkTrashSheet) {
            TrashReviewSheet(libraryStore: libraryStore)
                .applyAppLanguage()
        }
        .fullScreenCover(isPresented: $showDeepLinkSummaryRunner) {
            ActiveWaveRunnerView(
                launch: nil,
                libraryStore: libraryStore,
                onFinishedAll: {
                    showDeepLinkSummaryRunner = false
                    Task { await libraryStore.refreshUnfinishedBatchQueue() }
                }
            )
            .applyAppLanguage()
        }
        .fullScreenCover(item: $deepLinkResumeLaunch) { launch in
            ActiveWaveRunnerView(
                launch: launch,
                libraryStore: libraryStore,
                onFinishedAll: {
                    deepLinkResumeLaunch = nil
                    Task { await libraryStore.refreshUnfinishedBatchQueue() }
                }
            )
            .applyAppLanguage()
        }
        .onChange(of: notificationManager.pendingRoute) { _, route in
            guard route != nil else { return }
            handlePendingNotificationRoute()
        }
        .onAppear {
            if notificationManager.pendingRoute != nil {
                handlePendingNotificationRoute()
            }
        }
    }

    private func handlePendingNotificationRoute() {
        guard let route = notificationManager.consumePendingRoute() else { return }
        selectedTab = 0

        switch route {
        case .openTrashQueue:
            showDeepLinkTrashSheet = true

        case .openBatchSummary:
            if batchEngine.hasSummaryAvailable || batchEngine.isRunning || batchEngine.isPaused {
                if !batchEngine.isRunnerVisible {
                    showDeepLinkSummaryRunner = true
                }
            } else {
                showDeepLinkTrashSheet = true
            }

        case .resumeBatch:
            if batchEngine.isRunning || batchEngine.isPaused {
                if !batchEngine.isRunnerVisible {
                    showDeepLinkSummaryRunner = true
                }
            } else if let saved = libraryStore.unfinishedBatchQueue {
                deepLinkResumeLaunch = ActiveWaveLaunch(
                    title: saved.scopeTitle ?? L10n.pick("Resumed Batch", ar: "دفعة مستأنفة"),
                    assetIDs: saved.orderedAssetIDs,
                    category: saved.category,
                    targetAlbumID: saved.targetAlbumID,
                    planID: saved.planID,
                    chunkID: saved.chunkID,
                    paceModeOverride: saved.paceMode,
                    respectSkipAlreadyShrunk: saved.respectSkipAlreadyShrunk,
                    resumedQueueState: saved
                )
            } else {
                Task { @MainActor in
                    await libraryStore.refreshUnfinishedBatchQueue()
                    if let saved = libraryStore.unfinishedBatchQueue {
                        deepLinkResumeLaunch = ActiveWaveLaunch(
                            title: saved.scopeTitle ?? L10n.pick("Resumed Batch", ar: "دفعة مستأنفة"),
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
                }
            }
        }
    }
}
