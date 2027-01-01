import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// Sort options for the Files Cleaner tool.
enum FileSortOrder: String, CaseIterable, Identifiable, Sendable {
    case largestFirst
    case smallestFirst
    case newestFirst
    case oldestFirst
    case randomized

    var id: String { rawValue }

    var title: String {
        switch self {
        case .largestFirst:
            return L10n.pick("Largest First", ar: "الأكبر حجماً")
        case .smallestFirst:
            return L10n.pick("Smallest First", ar: "الأصغر حجماً")
        case .newestFirst:
            return L10n.pick("Newest First", ar: "الأحدث أولاً")
        case .oldestFirst:
            return L10n.pick("Oldest First", ar: "الأقدم أولاً")
        case .randomized:
            return L10n.pick("Randomize", ar: "عشوائي")
        }
    }

    var shortTitle: String {
        switch self {
        case .largestFirst:
            return L10n.pick("Largest", ar: "الأكبر")
        case .smallestFirst:
            return L10n.pick("Smallest", ar: "الأصغر")
        case .newestFirst:
            return L10n.pick("Newest", ar: "الأحدث")
        case .oldestFirst:
            return L10n.pick("Oldest", ar: "الأقدم")
        case .randomized:
            return L10n.pick("Shuffle", ar: "عشوائي")
        }
    }

    var systemImage: String {
        switch self {
        case .largestFirst:
            return "arrow.up.right.square"
        case .smallestFirst:
            return "arrow.down.left.square"
        case .newestFirst:
            return "arrow.down"
        case .oldestFirst:
            return "arrow.up"
        case .randomized:
            return "shuffle"
        }
    }
}

enum FileCleanerViewMode: String, CaseIterable, Identifiable, Sendable {
    case swipe
    case list

    var id: String { rawValue }

    var title: String {
        switch self {
        case .swipe:
            return L10n.t("Swipe")
        case .list:
            return L10n.pick("List", ar: "القائمة")
        }
    }

    var systemImage: String {
        switch self {
        case .swipe:
            return "rectangle.stack.fill"
        case .list:
            return "list.bullet"
        }
    }
}

/// Indexed file discovered recursively inside a security-scoped user folder.
struct ScannedFileItem: Identifiable, Hashable, Sendable {
    let id: String
    let url: URL
    let name: String
    let relativeSubpath: String
    let fileExtension: String
    let byteSize: Int64
    let modificationDate: Date?
    let typeIdentifier: String?

    var utType: UTType? {
        if let typeIdentifier, let type = UTType(typeIdentifier) {
            return type
        }
        if !fileExtension.isEmpty {
            return UTType(filenameExtension: fileExtension)
        }
        return nil
    }

    var categoryBadge: String {
        if !fileExtension.isEmpty {
            return fileExtension.uppercased()
        }
        return "FILE"
    }

    var fallbackSymbol: String {
        guard let type = utType else { return "doc.fill" }
        if type.conforms(to: .pdf) { return "doc.richtext.fill" }
        if type.conforms(to: .archive) || ["zip", "rar", "7z", "tar", "gz"].contains(fileExtension.lowercased()) {
            return "doc.zipper"
        }
        if type.conforms(to: .image) { return "photo.fill" }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return "film.fill" }
        if type.conforms(to: .audio) { return "waveform" }
        if type.conforms(to: .spreadsheet) { return "tablecells.fill" }
        if type.conforms(to: .presentation) { return "rectangle.on.rectangle.angled" }
        if type.conforms(to: .sourceCode) || type.conforms(to: .plainText) { return "doc.text.fill" }
        return "doc.fill"
    }

    var badgeColor: Color {
        guard let type = utType else { return Color(red: 0.48, green: 0.54, blue: 0.68) }
        if type.conforms(to: .pdf) { return Color(red: 0.96, green: 0.34, blue: 0.36) }
        if type.conforms(to: .archive) || ["zip", "rar", "7z", "tar", "gz"].contains(fileExtension.lowercased()) {
            return Color(red: 1.0, green: 0.68, blue: 0.24)
        }
        if type.conforms(to: .image) { return Color(red: 0.22, green: 0.82, blue: 0.76) }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return Color(red: 0.72, green: 0.44, blue: 1.0) }
        if type.conforms(to: .audio) { return Color(red: 1.0, green: 0.38, blue: 0.64) }
        return Color(red: 0.35, green: 0.58, blue: 1.0)
    }
}

struct FileUndoEntry: Equatable, Sendable {
    let item: ScannedFileItem
    let decision: SwipeDecision
}
