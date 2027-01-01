import Foundation

/// Bounded scan scopes so Vision feature-print analysis stays fast and thermally cool
/// even on 47,000+ item iCloud libraries.
enum DuplicateScanScopeKind: String, CaseIterable, Identifiable, Sendable {
    case last30Days
    case last90Days
    case latest500
    case latest1000
    case yearMonth

    var id: String { rawValue }

    var title: String {
        switch self {
        case .last30Days:
            return L10n.pick("Last 30 Days", ar: "آخر 30 يوماً")
        case .last90Days:
            return L10n.pick("Last 90 Days", ar: "آخر 90 يوماً")
        case .latest500:
            return L10n.pick("Latest 500", ar: "أحدث 500")
        case .latest1000:
            return L10n.pick("Latest 1,000", ar: "أحدث 1,000")
        case .yearMonth:
            return L10n.pick("Year / Month", ar: "السنة / الشهر")
        }
    }

    var systemImage: String {
        switch self {
        case .last30Days:
            return "calendar.badge.clock"
        case .last90Days:
            return "calendar"
        case .latest500:
            return "square.stack.3d.up"
        case .latest1000:
            return "square.stack.3d.up.fill"
        case .yearMonth:
            return "clock.arrow.circlepath"
        }
    }
}

/// Matching strictness mapped to iOS 17+ `VNGenerateImageFeaturePrintRequestRevision2`
/// normalized feature-print distance thresholds.
enum DuplicateStrictness: Int, CaseIterable, Identifiable, Sendable {
    case strict = 0
    case balanced = 1
    case loose = 2

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .strict:
            return L10n.pick("Strict", ar: "دقيق")
        case .balanced:
            return L10n.pick("Balanced", ar: "متوازن")
        case .loose:
            return L10n.pick("Loose", ar: "واسع")
        }
    }

    var subtitle: String {
        switch self {
        case .strict:
            return L10n.pick("Nearly identical photos & re-saves", ar: "صور شبه متطابقة تماماً أو محفوظة مرتين")
        case .balanced:
            return L10n.pick("Recommended — bursts & near-duplicates", ar: "موصى به — اللقطات المتتابعة والمكررة")
        case .loose:
            return L10n.pick("Similar scenes, angles & lighting", ar: "مشاهد وزوايا وإضاءة متقاربة")
        }
    }

    /// Revision 2 cosine-equivalent Euclidean threshold (0.0 = exact match, ~1.4 = unrelated).
    var maxFeatureDistance: Float {
        switch self {
        case .strict:
            return 0.30
        case .balanced:
            return 0.48
        case .loose:
            return 0.68
        }
    }
}

/// A single photo belonging to a visually similar cluster.
struct DuplicateCandidate: Identifiable, Hashable, Sendable {
    let id: String // PHAsset.localIdentifier
    let pixelWidth: Int
    let pixelHeight: Int
    let fileSizeBytes: Int64
    let sharpnessScore: Double
    let creationDate: Date?
    let isBestShot: Bool

    var resolutionLabel: String {
        "\(pixelWidth)×\(pixelHeight)"
    }
}

/// A group of visually similar photos with the sharpest, highest-resolution Best Shot identified first.
struct DuplicateCluster: Identifiable, Hashable, Sendable {
    let id: String
    let items: [DuplicateCandidate]

    var duplicateItems: [DuplicateCandidate] {
        items.filter { !$0.isBestShot }
    }

    var potentialReclaimBytes: Int64 {
        duplicateItems.reduce(0) { $0 + max(0, $1.fileSizeBytes) }
    }
}

struct DuplicateScanProgress: Sendable {
    let completed: Int
    let total: Int
    let phaseTitle: String

    var fraction: Double {
        guard total > 0 else { return 0 }
        return min(1.0, Double(completed) / Double(total))
    }
}
