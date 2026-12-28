import Photos
import SwiftUI

/// Quick sub-filters shown inside the "Saved / No-GPS Junk" sniper deck.
enum NoGPSFilterMode: String, CaseIterable, Identifiable, Hashable, Sendable {
    case allNoGPS
    case excludeScreenshots
    case videosOnly

    var id: String { rawValue }

    var title: String {
        switch self {
        case .allNoGPS:
            return "All No-GPS"
        case .excludeScreenshots:
            return "Exclude Screenshots"
        case .videosOnly:
            return "Videos Only"
        }
    }
}

/// Native PhotoKit smart-album space hogs grouped under the Space Hogs hub.
enum SpaceHogKind: String, CaseIterable, Identifiable, Hashable, Sendable {
    case screenRecordings
    case rawPhotos
    case slomoVideos

    var id: String { rawValue }

    var title: String {
        switch self {
        case .screenRecordings:
            return "Screen Recordings"
        case .rawPhotos:
            return "RAW / ProRAW"
        case .slomoVideos:
            return "Slo-Mo Videos"
        }
    }

    var subtitle: String {
        switch self {
        case .screenRecordings:
            return "Captured screen clips & tutorials"
        case .rawPhotos:
            return "Uncompressed ProRAW & DNG captures"
        case .slomoVideos:
            return "High-frame-rate 120/240fps clips"
        }
    }

    var systemImage: String {
        switch self {
        case .screenRecordings:
            return "record.circle.fill"
        case .rawPhotos:
            return "camera.aperture"
        case .slomoVideos:
            return "slowmo"
        }
    }

    var accentColor: Color {
        switch self {
        case .screenRecordings:
            return Color(red: 1.0, green: 0.34, blue: 0.42)
        case .rawPhotos:
            return Color(red: 0.98, green: 0.68, blue: 0.24)
        case .slomoVideos:
            return Color(red: 0.68, green: 0.44, blue: 1.0)
        }
    }

    var smartAlbumSubtype: PHAssetCollectionSubtype {
        switch self {
        case .screenRecordings:
            return .smartAlbumScreenRecordings
        case .rawPhotos:
            return .smartAlbumRAW
        case .slomoVideos:
            return .smartAlbumSlomoVideos
        }
    }
}

/// Unified deck source driving both the 4 core Home sections and all 5 Smart Snipers
/// through the single 120Hz `SwipeSectionView` + `SwipeDeckViewModel` engine.
enum SwipeDeckSource: Hashable, Identifiable, Sendable {
    case section(MediaSection)
    case album(localIdentifier: String, title: String)
    case noGPSJunk
    case heavyDay(startOfDay: Date, title: String)
    case place(cityName: String)
    case spaceHog(SpaceHogKind)

    var id: String { progressKey }

    /// Stable persistence key. Core sections intentionally use `section.rawValue`
    /// so all existing v1/v2 reviewed progress and sort preferences migrate seamlessly.
    var progressKey: String {
        switch self {
        case .section(let section):
            return section.rawValue
        case .album(let localIdentifier, _):
            return "album:\(localIdentifier)"
        case .noGPSJunk:
            return "sniper:noGPSJunk"
        case .heavyDay(let startOfDay, _):
            return "sniper:day:\(Int(startOfDay.timeIntervalSince1970))"
        case .place(let cityName):
            return "sniper:place:\(cityName)"
        case .spaceHog(let kind):
            return "sniper:spaceHog:\(kind.rawValue)"
        }
    }

    var title: String {
        switch self {
        case .section(let section):
            return section.title
        case .album(_, let title):
            return title
        case .noGPSJunk:
            return "Saved / No-GPS"
        case .heavyDay(_, let title):
            return title
        case .place(let cityName):
            return cityName
        case .spaceHog(let kind):
            return kind.title
        }
    }

    var systemImage: String {
        switch self {
        case .section(let section):
            return section.systemImage
        case .album:
            return "rectangle.stack.fill"
        case .noGPSJunk:
            return "arrow.down.circle.fill"
        case .heavyDay:
            return "flame.fill"
        case .place:
            return "mappin.and.ellipse"
        case .spaceHog(let kind):
            return kind.systemImage
        }
    }

    var accentColor: Color {
        switch self {
        case .section(let section):
            return section.accentColor
        case .album:
            return Color(red: 0.32, green: 0.72, blue: 1.0)
        case .noGPSJunk:
            return Color(red: 1.0, green: 0.56, blue: 0.24)
        case .heavyDay:
            return Color(red: 1.0, green: 0.36, blue: 0.34)
        case .place:
            return Color(red: 0.22, green: 0.84, blue: 0.68)
        case .spaceHog(let kind):
            return kind.accentColor
        }
    }

    var defaultSortOrder: SortOrder {
        switch self {
        case .spaceHog:
            return .largestFirst
        default:
            return .newestFirst
        }
    }

    var supportsTimeMachine: Bool {
        switch self {
        case .heavyDay:
            return false
        default:
            return true
        }
    }

    var isVideosSection: Bool {
        if case .section(.videos) = self { return true }
        return false
    }

    var albumIdentifier: String? {
        if case .album(let localIdentifier, _) = self { return localIdentifier }
        return nil
    }

    /// Matching Batch Media Shrink scope for decks that expose a toolbar Batch Shrink action.
    var batchShrinkScope: BatchShrinkScope? {
        switch self {
        case .section(.videos):
            return .allVideos
        case .album(let localIdentifier, let title):
            return .album(localIdentifier: localIdentifier, title: title)
        case .spaceHog(.rawPhotos):
            return .allPhotos(initialFilter: .rawOnly)
        default:
            return nil
        }
    }

    var coreSection: MediaSection? {
        if case .section(let section) = self { return section }
        return nil
    }

    var emptyStateDescription: String {
        switch self {
        case .section(let section):
            return section.emptyStateDescription
        case .album(_, let title):
            return "No photos or videos were found inside \"\(title)\"."
        case .noGPSJunk:
            return "No assets without GPS location metadata matched this filter."
        case .heavyDay(_, let title):
            return "No photos or videos remain for \(title)."
        case .place(let cityName):
            return "No geotagged photos or videos remain for \(cityName)."
        case .spaceHog(let kind):
            return "No \(kind.title.lowercased()) were found in your Photo Library."
        }
    }
}
