import SwiftUI

/// Unified value-type navigation router driving SwipeClean v5's Command Center `NavigationStack`.
/// Every media type, smart album, user album, year/month, sniper result, bloat slice, and sub-folder
/// pushes seamlessly into `UniversalBucketHubView`, `WavePlannerView`, `SwipeDeckView`, or `GridBrowserView`.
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
}

/// Shared OLED dark-mode visual tokens for SwipeClean v5.
enum OLEDTheme {
    static let canvas = Color.black
    static let cardSurface = Color(red: 0.082, green: 0.084, blue: 0.098)
    static let elevatedSurface = Color(red: 0.112, green: 0.114, blue: 0.132)
    static let hairline = Color.white.opacity(0.085)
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
