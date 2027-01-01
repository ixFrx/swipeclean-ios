import Foundation

/// Controls ordering inside swipe decks and media grids.
enum SortOrder: String, CaseIterable, Identifiable, Codable, Sendable {
    case newestFirst
    case oldestFirst
    case largestFirst
    case smallestFirst
    case randomized

    var id: String { rawValue }

    var title: String {
        switch self {
        case .newestFirst: return L10n.t("Newest First")
        case .oldestFirst: return L10n.t("Oldest First")
        case .largestFirst: return L10n.t("Largest First")
        case .smallestFirst: return L10n.t("Smallest First")
        case .randomized: return L10n.pick("Randomize (Shuffle)", ar: "عشوائي (خلط)")
        }
    }

    var shortTitle: String {
        switch self {
        case .newestFirst: return L10n.t("Newest")
        case .oldestFirst: return L10n.t("Oldest")
        case .largestFirst: return L10n.t("Largest")
        case .smallestFirst: return L10n.t("Smallest")
        case .randomized: return L10n.t("Shuffle")
        }
    }

    var systemImage: String {
        switch self {
        case .newestFirst: return "arrow.down"
        case .oldestFirst: return "arrow.up"
        case .largestFirst: return "arrow.up.right.square"
        case .smallestFirst: return "arrow.down.left.square"
        case .randomized: return "shuffle"
        }
    }

    var isAscendingDate: Bool {
        self == .oldestFirst
    }

    var requiresFileSizeScan: Bool {
        self == .largestFirst || self == .smallestFirst
    }
}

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

/// Persisted security-scoped bookmark for a folder added to the Files Cleaner tool.
struct SavedFolderBookmark: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    var name: String
    var bookmarkData: Data
    let dateAdded: Date

    init(id: UUID = UUID(), name: String, bookmarkData: Data, dateAdded: Date = Date()) {
        self.id = id
        self.name = name
        self.bookmarkData = bookmarkData
        self.dateAdded = dateAdded
    }
}

/// Date filter selected via the Time-Machine Jump Scrubber.
enum TimeFilter: Equatable, Hashable, Sendable {
    case allTime
    case thisMonth
    case onThisDay
    case throwback
    case year(Int)
    case yearMonth(year: Int, month: Int)

    var isActive: Bool {
        self != .allTime
    }

    var chipTitle: String {
        switch self {
        case .allTime: return L10n.t("All Time")
        case .thisMonth: return L10n.t("This Month")
        case .onThisDay: return L10n.t("On This Day")
        case .throwback: return L10n.pick("3+ Yrs Ago", ar: "قبل 3+ سنوات")
        case .year(let year): return L10n.year(year)
        case .yearMonth(let year, let month): return "\(Self.shortMonthName(month)) \(L10n.year(year))"
        }
    }

    var accessibilityTitle: String {
        switch self {
        case .allTime: return L10n.t("All Time")
        case .thisMonth: return L10n.t("This Month")
        case .onThisDay: return L10n.pick("On This Day across previous years", ar: "في مثل هذا اليوم عبر السنوات السابقة")
        case .throwback: return L10n.pick("Throwback, 3 or more years ago", ar: "ذكريات قبل 3 سنوات أو أكثر")
        case .year(let year): return L10n.pick("Year \(L10n.year(year))", ar: "سنة \(L10n.year(year))")
        case .yearMonth(let year, let month): return "\(Self.fullMonthName(month)) \(L10n.year(year))"
        }
    }

    func matches(date: Date?, referenceDate: Date = Date(), calendar: Calendar = .current) -> Bool {
        switch self {
        case .allTime:
            return true
        case .thisMonth:
            guard let date else { return false }
            let nowC = calendar.dateComponents([.year, .month], from: referenceDate)
            let dC = calendar.dateComponents([.year, .month], from: date)
            return nowC.year == dC.year && nowC.month == dC.month
        case .throwback:
            guard let date, let cutoff = calendar.date(byAdding: .year, value: -3, to: referenceDate) else { return false }
            return date < cutoff
        case .year(let year):
            guard let date else { return false }
            return calendar.component(.year, from: date) == year
        case .yearMonth(let year, let month):
            guard let date else { return false }
            let comps = calendar.dateComponents([.year, .month], from: date)
            return comps.year == year && comps.month == month
        case .onThisDay:
            guard let date else { return false }
            let nowC = calendar.dateComponents([.year, .month, .day], from: referenceDate)
            let dC = calendar.dateComponents([.year, .month, .day], from: date)
            guard let cy = nowC.year, let dy = dC.year else { return false }
            return dy < cy && dC.month == nowC.month && dC.day == nowC.day
        }
    }

    func makeDatePredicate(referenceDate: Date = Date(), calendar: Calendar = .current) -> NSPredicate? {
        switch self {
        case .allTime:
            return nil
        case .thisMonth:
            guard let start = calendar.date(from: calendar.dateComponents([.year, .month], from: referenceDate)),
                  let end = calendar.date(byAdding: .month, value: 1, to: start)
            else { return nil }
            return NSPredicate(format: "creationDate >= %@ AND creationDate < %@", start as NSDate, end as NSDate)
        case .throwback:
            guard let cutoff = calendar.date(byAdding: .year, value: -3, to: referenceDate) else { return nil }
            return NSPredicate(format: "creationDate < %@", cutoff as NSDate)
        case .year(let year):
            var comps = DateComponents()
            comps.year = year
            comps.month = 1
            comps.day = 1
            guard let start = calendar.date(from: comps),
                  let end = calendar.date(byAdding: .year, value: 1, to: start)
            else { return nil }
            return NSPredicate(format: "creationDate >= %@ AND creationDate < %@", start as NSDate, end as NSDate)
        case .yearMonth(let year, let month):
            var comps = DateComponents()
            comps.year = year
            comps.month = month
            comps.day = 1
            guard let start = calendar.date(from: comps),
                  let end = calendar.date(byAdding: .month, value: 1, to: start)
            else { return nil }
            return NSPredicate(format: "creationDate >= %@ AND creationDate < %@", start as NSDate, end as NSDate)
        case .onThisDay:
            let todayComps = calendar.dateComponents([.year, .month, .day], from: referenceDate)
            guard let currentYear = todayComps.year, let month = todayComps.month, let day = todayComps.day else {
                return nil
            }
            var predicates: [NSPredicate] = []
            predicates.reserveCapacity(35)
            for offset in 1...35 {
                var comps = DateComponents()
                comps.year = currentYear - offset
                comps.month = month
                comps.day = day
                guard let start = calendar.date(from: comps),
                      calendar.component(.month, from: start) == month,
                      calendar.component(.day, from: start) == day,
                      let end = calendar.date(byAdding: .day, value: 1, to: start)
                else { continue }
                predicates.append(
                    NSPredicate(format: "creationDate >= %@ AND creationDate < %@", start as NSDate, end as NSDate)
                )
            }
            guard !predicates.isEmpty else { return nil }
            return NSCompoundPredicate(orPredicateWithSubpredicates: predicates)
        }
    }

    static func shortMonthName(_ month: Int) -> String {
        L10n.shortMonthName(month)
    }

    static func fullMonthName(_ month: Int) -> String {
        L10n.fullMonthName(month)
    }
}

struct TimeMachineMonthStats: Identifiable, Hashable, Sendable {
    let year: Int
    let month: Int
    let totalCount: Int
    let reviewedCount: Int

    var id: String { "\(year)-\(month)" }
    var progress: Double { totalCount > 0 ? min(1.0, Double(reviewedCount) / Double(totalCount)) : 0 }
}

struct TimeMachineYearStats: Identifiable, Hashable, Sendable {
    let year: Int
    let totalCount: Int
    let reviewedCount: Int
    let months: [TimeMachineMonthStats]

    var id: Int { year }
    var progress: Double { totalCount > 0 ? min(1.0, Double(reviewedCount) / Double(totalCount)) : 0 }
}

struct TimeMachineIndex: Sendable {
    let allTimeCount: Int
    let thisMonthCount: Int
    let onThisDayCount: Int
    let throwbackCount: Int
    let years: [TimeMachineYearStats]
}

/// Shared human-readable byte and duration formatting utilities.
/// Strictly emits clean Western Latin numerals (`0–9`) and standard technical units (`B`, `KB`, `MB`, `GB`)
/// via `en_US_POSIX` so numbers NEVER render as Arabic-Indic numerals or break RTL layouts.
enum ByteSizeFormatter {
    private static let posix = Locale(identifier: "en_US_POSIX")

    static func format(_ bytes: Int64) -> String {
        guard bytes > 0 else { return "0 MB" }
        if bytes >= 1_000_000_000_000 {
            let tb = Double(bytes) / 1_000_000_000_000.0
            return String(format: "%.2f TB", locale: posix, tb)
        }
        if bytes >= 1_000_000_000 {
            let gb = Double(bytes) / 1_000_000_000.0
            if gb >= 100 {
                return String(format: "%.1f GB", locale: posix, gb)
            } else if gb >= 10 {
                return String(format: "%.1f GB", locale: posix, gb)
            } else {
                return String(format: "%.2f GB", locale: posix, gb)
            }
        }
        if bytes >= 1_000_000 {
            let mb = Double(bytes) / 1_000_000.0
            if mb >= 100 {
                return String(format: "%.0f MB", locale: posix, mb)
            }
            return String(format: "%.1f MB", locale: posix, mb)
        }
        if bytes >= 1_000 {
            let kb = Double(bytes) / 1_000.0
            return String(format: "%.0f KB", locale: posix, kb)
        }
        return "\(bytes) B"
    }

    static func formatHero(_ bytes: Int64) -> String {
        format(bytes)
    }

    static func formatGigabytes(_ bytes: Int64) -> String {
        let gb = Double(max(0, bytes)) / 1_000_000_000.0
        if gb >= 100 {
            return String(format: "%.0f GB", locale: posix, gb)
        } else if gb >= 10 {
            return String(format: "%.1f GB", locale: posix, gb)
        } else if gb >= 0.1 {
            return String(format: "%.2f GB", locale: posix, gb)
        }
        return format(bytes)
    }

    static func formatDuration(_ duration: TimeInterval) -> String {
        guard duration.isFinite && duration >= 0 else { return "0:00" }
        let totalSeconds = Int(duration.rounded())
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", locale: posix, hours, minutes, seconds)
        }
        return String(format: "%d:%02d", locale: posix, minutes, seconds)
    }
}
