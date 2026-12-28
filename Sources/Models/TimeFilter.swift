import Foundation

/// Date filter selected via the Time-Machine Jump Scrubber in any media section.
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
        case .allTime:
            return "All Time"
        case .thisMonth:
            return "This Month"
        case .onThisDay:
            return "On This Day"
        case .throwback:
            return "3+ Yrs Ago"
        case .year(let year):
            return "\(year)"
        case .yearMonth(let year, let month):
            return "\(Self.shortMonthName(month)) \(year)"
        }
    }

    var accessibilityTitle: String {
        switch self {
        case .allTime:
            return "All Time"
        case .thisMonth:
            return "This Month"
        case .onThisDay:
            return "On This Day across previous years"
        case .throwback:
            return "Throwback, 3 or more years ago"
        case .year(let year):
            return "Year \(year)"
        case .yearMonth(let year, let month):
            return "\(Self.fullMonthName(month)) \(year)"
        }
    }

    /// Builds a native PhotoKit `NSPredicate` targeting `creationDate` ranges so filtering stays
    /// lazy in SQLite without loading `PHAsset` objects into memory.
    func makeDatePredicate(referenceDate: Date = Date(), calendar: Calendar = .current) -> NSPredicate? {
        switch self {
        case .allTime:
            return nil

        case .thisMonth:
            guard let start = calendar.date(from: calendar.dateComponents([.year, .month], from: referenceDate)),
                  let end = calendar.date(byAdding: .month, value: 1, to: start)
            else {
                return nil
            }
            return NSPredicate(format: "creationDate >= %@ AND creationDate < %@", start as NSDate, end as NSDate)

        case .throwback:
            guard let cutoff = calendar.date(byAdding: .year, value: -3, to: referenceDate) else {
                return nil
            }
            return NSPredicate(format: "creationDate < %@", cutoff as NSDate)

        case .year(let year):
            var comps = DateComponents()
            comps.year = year
            comps.month = 1
            comps.day = 1
            guard let start = calendar.date(from: comps),
                  let end = calendar.date(byAdding: .year, value: 1, to: start)
            else {
                return nil
            }
            return NSPredicate(format: "creationDate >= %@ AND creationDate < %@", start as NSDate, end as NSDate)

        case .yearMonth(let year, let month):
            var comps = DateComponents()
            comps.year = year
            comps.month = month
            comps.day = 1
            guard let start = calendar.date(from: comps),
                  let end = calendar.date(byAdding: .month, value: 1, to: start)
            else {
                return nil
            }
            return NSPredicate(format: "creationDate >= %@ AND creationDate < %@", start as NSDate, end as NSDate)

        case .onThisDay:
            let todayComps = calendar.dateComponents([.year, .month, .day], from: referenceDate)
            guard let currentYear = todayComps.year,
                  let month = todayComps.month,
                  let day = todayComps.day
            else {
                return nil
            }

            // Match today's calendar month & day across up to 35 previous years.
            var predicates: [NSPredicate] = []
            predicates.reserveCapacity(35)
            for offset in 1...35 {
                let targetYear = currentYear - offset
                var comps = DateComponents()
                comps.year = targetYear
                comps.month = month
                comps.day = day
                guard let start = calendar.date(from: comps),
                      calendar.component(.month, from: start) == month,
                      calendar.component(.day, from: start) == day,
                      let end = calendar.date(byAdding: .day, value: 1, to: start)
                else {
                    continue
                }
                predicates.append(
                    NSPredicate(format: "creationDate >= %@ AND creationDate < %@", start as NSDate, end as NSDate)
                )
            }
            guard !predicates.isEmpty else { return nil }
            return NSCompoundPredicate(orPredicateWithSubpredicates: predicates)
        }
    }

    static func shortMonthName(_ month: Int) -> String {
        let symbols = Calendar.current.shortMonthSymbols
        guard month >= 1 && month <= symbols.count else { return "M\(month)" }
        return symbols[month - 1]
    }

    static func fullMonthName(_ month: Int) -> String {
        let symbols = Calendar.current.monthSymbols
        guard month >= 1 && month <= symbols.count else { return "Month \(month)" }
        return symbols[month - 1]
    }
}

/// Summary statistics for a single calendar month inside the Time-Machine sheet.
struct TimeMachineMonthStats: Identifiable, Hashable, Sendable {
    let year: Int
    let month: Int
    let totalCount: Int
    let reviewedCount: Int

    var id: String { "\(year)-\(month)" }

    var progress: Double {
        guard totalCount > 0 else { return 0 }
        return min(1.0, Double(reviewedCount) / Double(totalCount))
    }
}

/// Summary statistics for an expandable calendar year inside the Time-Machine sheet.
struct TimeMachineYearStats: Identifiable, Hashable, Sendable {
    let year: Int
    let totalCount: Int
    let reviewedCount: Int
    let months: [TimeMachineMonthStats]

    var id: Int { year }

    var progress: Double {
        guard totalCount > 0 else { return 0 }
        return min(1.0, Double(reviewedCount) / Double(totalCount))
    }
}

/// Precomputed smart-chip counts and year/month grid for a given section.
struct TimeMachineIndex: Sendable {
    let allTimeCount: Int
    let thisMonthCount: Int
    let onThisDayCount: Int
    let throwbackCount: Int
    let years: [TimeMachineYearStats]
}
