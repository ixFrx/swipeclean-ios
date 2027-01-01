import SwiftUI
import UIKit

@MainActor
final class SwipeCleanAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        BatchNotificationManager.shared.configureAtLaunch()
        Task.detached(priority: .utility) {
            CacheCleanerService.sweepLeftoverScratchFiles()
        }
        return true
    }
}

@main
struct SwipeCleanApp: App {
    @UIApplicationDelegateAdaptor(SwipeCleanAppDelegate.self) private var appDelegate
    @State private var libraryStore = PhotoLibraryStore()
    @StateObject private var languageManager = AppLanguageManager.shared

    var body: some Scene {
        WindowGroup {
            RootView(libraryStore: libraryStore)
                .environmentObject(languageManager)
                .environment(\.layoutDirection, languageManager.language.layoutDirection)
                .environment(\.locale, languageManager.language.locale)
        }
    }
}
