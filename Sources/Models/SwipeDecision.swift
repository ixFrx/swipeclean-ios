import Foundation

/// Outcome of a swipe or quick-action button on a media card.
enum SwipeDecision: String, Codable, Sendable {
    case keep
    case trash
}

/// Captures a single swipe action in the current session so Undo can restore it cleanly.
struct UndoEntry: Equatable, Sendable {
    let assetIndex: Int
    let assetID: String
    let decision: SwipeDecision
}
