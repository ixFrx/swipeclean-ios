import SwiftUI
import UIKit

/// Root container handling authorization gating, lifecycle persistence flushes,
/// and global post-deletion confirmation banners.
struct RootView: View {
    let libraryStore: PhotoLibraryStore

    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var languageManager: AppLanguageManager

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.ignoresSafeArea()

            if !libraryStore.isInitialized {
                ProgressView()
                    .tint(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if libraryStore.hasPhotoAccess {
                MainTabView(libraryStore: libraryStore)
            } else {
                PermissionView(
                    status: libraryStore.authorizationStatus,
                    onRequestAccess: {
                        Task { await libraryStore.requestAuthorization() }
                    },
                    onOpenSettings: {
                        libraryStore.openAppSettings()
                    }
                )
            }

            if let message = libraryStore.deletionBannerMessage {
                DeletionConfirmationBanner(message: message) {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        libraryStore.dismissDeletionBanner()
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .transition(.move(edge: .top).combined(with: .opacity))
                .zIndex(100)
            }
        }
        .animation(.spring(response: 0.34, dampingFraction: 0.84), value: libraryStore.deletionBannerMessage != nil)
        .preferredColorScheme(.dark)
        .task {
            BatchNotificationManager.shared.configureAtLaunch()
            Task.detached(priority: .utility) {
                CacheCleanerService.sweepLeftoverScratchFiles()
            }
            ChunkedBatchEngine.shared.attachLibraryStore(libraryStore)
            await libraryStore.bootstrap()
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                libraryStore.refreshAuthorizationStatus()
                BatchNotificationManager.shared.clearLiveNotifications()
                UIApplication.shared.isIdleTimerDisabled = ChunkedBatchEngine.shared.isRunning
                if !ChunkedBatchEngine.shared.isRunning {
                    Task { await libraryStore.refreshUnfinishedBatchQueue() }
                }
            case .inactive, .background:
                Task { await libraryStore.flushPersistenceImmediately() }
            @unknown default:
                break
            }
        }
    }
}
