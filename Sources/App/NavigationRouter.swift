import SwiftUI

/// Lightweight value-type navigation router shared across SwipeClean v5.1's 3-tab `NavigationStack`s.
/// Every `MediaBucket` route is deterministic and hashed strictly by `id` (ZERO large arrays in `NavigationPath`).
enum AppRoute: Hashable, Sendable {
    case bucket(MediaBucket)
    case wavePlanner(MediaBucket)
    case swipeDeck(MediaBucket)
    case gridBrowser(MediaBucket)
    case storageCommandCenter
    case appsAlbums
    case heavyDays
    case places
    case savedJunk
    case duplicates
    case filesCleaner
    case editedOriginals
    case cacheCleaner
    case studyClutterRadar
    case staticVideoRadar
    case junkPhotoRadar
    case similarShots
    case onThisDay
}

extension View {
    /// Attaches the unified route destination switch to a tab's single root `NavigationStack`.
    func withAppRouteDestinations(libraryStore: PhotoLibraryStore) -> some View {
        navigationDestination(for: AppRoute.self) { route in
            switch route {
            case .bucket(let bucket):
                BucketDetailView(bucket: bucket, libraryStore: libraryStore)
            case .wavePlanner(let bucket):
                WavePlannerView(bucket: bucket, libraryStore: libraryStore)
            case .swipeDeck(let bucket):
                SwipeDeckView(bucket: bucket, libraryStore: libraryStore)
            case .gridBrowser(let bucket):
                GridBrowserView(bucket: bucket, libraryStore: libraryStore)
            case .storageCommandCenter:
                StorageCommandCenterView(libraryStore: libraryStore)
            case .appsAlbums:
                AppsAlbumsView(libraryStore: libraryStore)
            case .heavyDays:
                HeavyDaysView(libraryStore: libraryStore)
            case .places:
                PlacesSniperView(libraryStore: libraryStore)
            case .savedJunk:
                SavedJunkView(libraryStore: libraryStore)
            case .duplicates:
                DuplicateFinderView(libraryStore: libraryStore)
            case .filesCleaner:
                FilesCleanerView(libraryStore: libraryStore)
            case .editedOriginals:
                EditedOriginalsView(libraryStore: libraryStore)
            case .cacheCleaner:
                CacheCleanerView()
            case .studyClutterRadar:
                StudyClutterView(libraryStore: libraryStore)
            case .staticVideoRadar:
                StaticVideoRadarView(libraryStore: libraryStore)
            case .junkPhotoRadar:
                JunkRadarView(libraryStore: libraryStore)
            case .similarShots:
                SimilarShotsView(libraryStore: libraryStore)
            case .onThisDay:
                OnThisDayView(libraryStore: libraryStore)
            }
        }
    }
}

/// Shared pure-OLED dark-mode visual tokens (`#000000` canvas, `#141416` cards, `#242428` subtle borders).
enum OLEDTheme {
    static let canvas = Color.black
    static let cardSurface = Color(red: 20.0 / 255.0, green: 20.0 / 255.0, blue: 22.0 / 255.0)
    static let elevatedSurface = Color(red: 28.0 / 255.0, green: 28.0 / 255.0, blue: 32.0 / 255.0)
    static let hairline = Color(red: 36.0 / 255.0, green: 36.0 / 255.0, blue: 40.0 / 255.0)
    static let cyanAccent = Color(red: 0.34, green: 0.86, blue: 1.0)
    static let emeraldAccent = Color(red: 0.22, green: 0.90, blue: 0.56)
    static let amberAccent = Color(red: 1.0, green: 0.72, blue: 0.24)
    static let coralAccent = Color(red: 0.96, green: 0.28, blue: 0.34)
    static let violetAccent = Color(red: 0.66, green: 0.44, blue: 1.0)
}

extension Color {
    /// Parses a `#RRGGBB` hex string safely with a crisp cyan fallback.
    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var rgb: UInt64 = 0
        guard cleaned.count == 6, Scanner(string: cleaned).scanHexInt64(&rgb) else {
            self = OLEDTheme.cyanAccent
            return
        }
        let r = Double((rgb & 0xFF0000) >> 16) / 255.0
        let g = Double((rgb & 0x00FF00) >> 8) / 255.0
        let b = Double(rgb & 0x0000FF) / 255.0
        self = Color(red: r, green: g, blue: b)
    }
}

/// Tactile press animation shared across cards and buttons.
struct CardPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.975 : 1.0)
            .animation(.spring(response: 0.22, dampingFraction: 0.82), value: configuration.isPressed)
    }
}
