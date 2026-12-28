import Foundation

/// Controls ordering inside each media swipe section.
enum SortOrder: String, CaseIterable, Identifiable, Codable, Sendable {
    case newestFirst
    case oldestFirst
    case largestFirst
    case smallestFirst
    case randomized

    var id: String { rawValue }

    var title: String {
        switch self {
        case .newestFirst:
            return "Newest First"
        case .oldestFirst:
            return "Oldest First"
        case .largestFirst:
            return "Largest First"
        case .smallestFirst:
            return "Smallest First"
        case .randomized:
            return "Randomize (Shuffle)"
        }
    }

    var shortTitle: String {
        switch self {
        case .newestFirst:
            return "Newest"
        case .oldestFirst:
            return "Oldest"
        case .largestFirst:
            return "Largest"
        case .smallestFirst:
            return "Smallest"
        case .randomized:
            return "Shuffle"
        }
    }

    var systemImage: String {
        switch self {
        case .newestFirst:
            return "arrow.down"
        case .oldestFirst:
            return "arrow.up"
        case .largestFirst:
            return "arrow.up.right.square"
        case .smallestFirst:
            return "arrow.down.left.square"
        case .randomized:
            return "shuffle"
        }
    }

    var isAscendingDate: Bool {
        self == .oldestFirst
    }

    var requiresFileSizeScan: Bool {
        self == .largestFirst || self == .smallestFirst
    }
}
