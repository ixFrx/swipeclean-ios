import SwiftUI

@main
struct SwipeCleanApp: App {
    @State private var libraryStore = PhotoLibraryStore()

    var body: some Scene {
        WindowGroup {
            RootView(libraryStore: libraryStore)
        }
    }
}
