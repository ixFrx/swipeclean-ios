import SwiftUI

/// Clean 3-tab bottom navigation architecture for SwipeClean v5.1:
/// - **Clean**: Simple, calm, actionable Home dashboard
/// - **Folders**: Albums, Years, Special Media Types, and Smart Finds with top search
/// - **Tools**: Storage & Bloat Report, Near-Duplicate Finder, and Files Cleaner
/// Each tab owns ONE single root `NavigationStack` so back navigation and swipe-back stay rock-solid.
struct MainTabView: View {
    let libraryStore: PhotoLibraryStore

    @State private var selectedTab: Int = 0

    var body: some View {
        TabView(selection: $selectedTab) {
            CleanHomeView(libraryStore: libraryStore)
                .tabItem {
                    Label("Clean", systemImage: "sparkles")
                }
                .tag(0)

            FoldersHubView(libraryStore: libraryStore)
                .tabItem {
                    Label("Folders", systemImage: "folder.fill")
                }
                .tag(1)

            ToolsHubView(libraryStore: libraryStore)
                .tabItem {
                    Label("Tools", systemImage: "wrench.and.screwdriver.fill")
                }
                .tag(2)
        }
        .tint(OLEDTheme.cyanAccent)
        .preferredColorScheme(.dark)
    }
}
