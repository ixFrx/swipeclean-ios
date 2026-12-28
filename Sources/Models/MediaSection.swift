import SwiftUI

/// The four core cleaning sections displayed on the Home dashboard.
enum MediaSection: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case allMedia
    case videos
    case photos
    case screenshots

    var id: String { rawValue }

    var title: String {
        switch self {
        case .allMedia:
            return "All Media"
        case .videos:
            return "Videos"
        case .photos:
            return "Photos"
        case .screenshots:
            return "Screenshots"
        }
    }

    var subtitle: String {
        switch self {
        case .allMedia:
            return "Photos & videos"
        case .videos:
            return "Clips & recordings"
        case .photos:
            return "Camera & saved stills"
        case .screenshots:
            return "Screen captures"
        }
    }

    var systemImage: String {
        switch self {
        case .allMedia:
            return "photo.stack.fill"
        case .videos:
            return "video.fill"
        case .photos:
            return "photo.fill"
        case .screenshots:
            return "camera.viewfinder"
        }
    }

    var accentColor: Color {
        switch self {
        case .allMedia:
            return Color(red: 0.35, green: 0.56, blue: 1.0)
        case .videos:
            return Color(red: 0.72, green: 0.44, blue: 1.0)
        case .photos:
            return Color(red: 0.22, green: 0.82, blue: 0.76)
        case .screenshots:
            return Color(red: 1.0, green: 0.64, blue: 0.24)
        }
    }

    var emptyStateDescription: String {
        switch self {
        case .allMedia:
            return "Your Photo Library doesn't contain any photos or videos yet."
        case .videos:
            return "No videos were found in your Photo Library."
        case .photos:
            return "No non-screenshot photos were found in your Photo Library."
        case .screenshots:
            return "No screenshots were found in your Photo Library."
        }
    }
}
