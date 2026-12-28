import Foundation

/// Controls chronological ordering inside each swipe section.
enum SortOrder: String, CaseIterable, Identifiable, Codable, Sendable {
    case newestFirst
    case oldestFirst

    var id: String { rawValue }

    var title: String {
        switch self {
        case .newestFirst:
            return "Newest First"
        case .oldestFirst:
            return "Oldest First"
        }
    }

    var shortTitle: String {
        switch self {
        case .newestFirst:
            return "Newest"
        case .oldestFirst:
            return "Oldest"
        }
    }

    var isAscending: Bool {
        self == .oldestFirst
    }

    var toggled: SortOrder {
        self == .newestFirst ? .oldestFirst : .newestFirst
    }
}
