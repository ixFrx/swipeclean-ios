import Photos
import SwiftUI

/// Plain-English breakdown dimensions tracked per route to prevent repeated or circular sub-folders.
enum SegregationDimension: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case quality
    case fileSize
    case yearMonth
    case length
    case status

    var id: String { rawValue }

    var title: String {
        switch self {
        case .quality: return L10n.t("Quality")
        case .fileSize: return L10n.t("File Size")
        case .yearMonth: return L10n.t("Year / Month")
        case .length: return L10n.t("Length")
        case .status: return L10n.t("Status")
        }
    }

    var systemImage: String {
        switch self {
        case .quality: return "sparkles.rectangle.stack"
        case .fileSize: return "externaldrive.fill"
        case .yearMonth: return "calendar"
        case .length: return "timer"
        case .status: return "checkmark.seal"
        }
    }
}

/// Media-type scope driving media-accurate controls and copy inside `ShrinkHubSheet` & `CompressionTuningSheet`.
enum CompressionMediaScope: String, Codable, Hashable, Sendable {
    case photosOnly
    case videosOnly
    case screenRecordingsOnly
    case mixed

    var showsPhotoControls: Bool {
        self == .photosOnly || self == .mixed
    }

    var showsVideoControls: Bool {
        self == .videosOnly || self == .mixed
    }

    var showsScreenRecordingControls: Bool {
        self == .screenRecordingsOnly || self == .videosOnly || self == .mixed
    }
}

/// Classification of any unified `MediaBucket` across SwipeClean v5.1.
enum MediaBucketKind: String, Codable, Hashable, Sendable {
    // Core Media Categories
    case allMedia
    case videos
    case photos
    case screenshots
    case screenRecordings
    case rawPhotos

    // Special Media Types
    case livePhotos
    case slomoVideos
    case timelapses
    case cinematic
    case portraits
    case panoramas
    case bursts
    case favorites

    // Time Machine, Albums, Smart Finds & Sub-Folders
    case year
    case yearMonth
    case userAlbum
    case noGPSJunk
    case heavyDay
    case place
    case subFolder
    case bloatRadar
    case onThisDay

    var defaultSortOrder: SortOrder {
        switch self {
        case .screenRecordings, .rawPhotos, .slomoVideos, .bloatRadar:
            return .largestFirst
        default:
            return .newestFirst
        }
    }

    var smartAlbumSubtype: PHAssetCollectionSubtype? {
        switch self {
        case .videos: return .smartAlbumVideos
        case .screenshots: return .smartAlbumScreenshots
        case .screenRecordings: return .smartAlbumScreenRecordings
        case .rawPhotos: return .smartAlbumRAW
        case .livePhotos: return .smartAlbumLivePhotos
        case .slomoVideos: return .smartAlbumSlomoVideos
        case .timelapses: return .smartAlbumTimelapses
        case .cinematic: return .smartAlbumCinematic
        case .portraits: return .smartAlbumDepthEffect
        case .panoramas: return .smartAlbumPanoramas
        case .bursts: return .smartAlbumBursts
        case .favorites: return .smartAlbumFavorites
        default: return nil
        }
    }

    var defaultStorageCategory: StorageCategory {
        switch self {
        case .screenRecordings: return .screenRecordings
        case .videos, .slomoVideos, .timelapses, .cinematic: return .videos
        case .screenshots: return .screenshots
        default: return .photosAndRAW
        }
    }

    var defaultMediaScope: CompressionMediaScope {
        switch self {
        case .screenRecordings:
            return .screenRecordingsOnly
        case .videos, .slomoVideos, .timelapses, .cinematic:
            return .videosOnly
        case .photos, .screenshots, .rawPhotos, .livePhotos, .portraits, .panoramas, .bursts:
            return .photosOnly
        default:
            return .mixed
        }
    }
}

/// Lightweight, deterministic value-type route representing ANY folder, smart album, user album,
/// year/month, smart find, or breakdown sub-folder.
///
/// **Navigation Stability Guarantee:**
/// - `id` is ALWAYS deterministic (never `UUID()` in a view body).
/// - `Equatable` and `Hashable` compare strictly by `id` (ZERO large arrays in `NavigationPath`!).
/// - Tracks `appliedDimensions` and `depth` (max 2 sub-levels) so circular loops are impossible.
struct MediaBucket: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let subtitle: String
    let breadcrumb: String?
    let icon: String
    let accentHex: String
    let bucketKind: MediaBucketKind
    let albumIdentifier: String?
    let filterYear: Int?
    let filterMonth: Int?
    let heavyDayTimestamp: TimeInterval?
    let appliedDimensions: Set<SegregationDimension>
    let depth: Int
    let mediaScopeHint: CompressionMediaScope?

    /// Maximum drill-down depth (`Bucket (0) → Sub-Folder (1) → Leaf Folder (2)`).
    static let maxDepth: Int = 2

    init(
        id: String,
        title: String,
        subtitle: String,
        breadcrumb: String? = nil,
        icon: String,
        accentHex: String,
        bucketKind: MediaBucketKind,
        albumIdentifier: String? = nil,
        filterYear: Int? = nil,
        filterMonth: Int? = nil,
        heavyDayTimestamp: TimeInterval? = nil,
        appliedDimensions: Set<SegregationDimension> = [],
        depth: Int = 0,
        mediaScopeHint: CompressionMediaScope? = nil
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.breadcrumb = breadcrumb
        self.icon = icon
        self.accentHex = accentHex
        self.bucketKind = bucketKind
        self.albumIdentifier = albumIdentifier
        self.filterYear = filterYear
        self.filterMonth = filterMonth
        self.heavyDayTimestamp = heavyDayTimestamp
        self.appliedDimensions = appliedDimensions
        self.depth = max(0, depth)
        self.mediaScopeHint = mediaScopeHint
    }

    static func == (lhs: MediaBucket, rhs: MediaBucket) -> Bool {
        lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }

    var accentColor: Color {
        Color(hex: accentHex)
    }

    /// Live-localized title safe for cached buckets and static definitions.
    var displayTitle: String {
        L10n.localizeBucketTitle(title)
    }

    /// Live-localized subtitle safe for cached buckets and static definitions.
    var displaySubtitle: String {
        L10n.t(subtitle)
    }

    /// Live-localized breadcrumb trail respecting RTL/LTR separators.
    var displayBreadcrumb: String? {
        guard let breadcrumb else { return nil }
        let parts = breadcrumb.components(separatedBy: " › ").map { L10n.localizeBucketTitle($0) }
        return parts.joined(separator: L10n.isArabic ? " ‹ " : " › ")
    }

    var effectiveMediaScope: CompressionMediaScope {
        mediaScopeHint ?? bucketKind.defaultMediaScope
    }

    var usesRegisteredAssetIDs: Bool {
        switch bucketKind {
        case .subFolder, .place, .noGPSJunk, .bloatRadar, .onThisDay:
            return true
        default:
            return false
        }
    }

    var isOnThisDayAllMode: Bool {
        bucketKind == .onThisDay && id.contains(":all")
    }

    /// Plain-English / Arabic primary button title for `BucketDetailView` (e.g., "Shrink Videos", "ضغط الفيديوهات").
    func shrinkActionTitle(videoCount: Int, photoCount: Int, screenRecordingCount: Int) -> String {
        switch bucketKind {
        case .videos, .slomoVideos, .timelapses, .cinematic:
            return L10n.t("Shrink Videos")
        case .screenRecordings:
            return L10n.t("Shrink Recordings")
        case .screenshots:
            return L10n.t("Shrink Screenshots")
        case .rawPhotos:
            return L10n.t("Shrink RAW Photos")
        case .photos, .livePhotos, .portraits, .panoramas, .bursts:
            return L10n.t("Shrink Photos")
        default:
            if videoCount > 0 && photoCount == 0 {
                return screenRecordingCount == videoCount ? L10n.t("Shrink Recordings") : L10n.t("Shrink Videos")
            }
            if photoCount > 0 && videoCount == 0 {
                return L10n.t("Shrink Photos")
            }
            return L10n.t("Shrink Media")
        }
    }

    /// Localized media noun used inside Shrink confirmation buttons (e.g., "Shrink 50 Photos").
    func itemNoun(count: Int, scope: CompressionMediaScope) -> String {
        if L10n.isArabic {
            let few = (3...10).contains(count % 100)
            switch bucketKind {
            case .screenshots:
                return few ? "لقطات شاشة" : "لقطة شاشة"
            case .screenRecordings:
                return few ? "تسجيلات شاشة" : "تسجيل شاشة"
            case .rawPhotos:
                return few ? "صور RAW" : "صورة RAW"
            default:
                switch scope {
                case .screenRecordingsOnly: return few ? "تسجيلات شاشة" : "تسجيل شاشة"
                case .videosOnly: return few ? "فيديوهات" : "فيديو"
                case .photosOnly: return few ? "صور" : "صورة"
                case .mixed: return few ? "عناصر" : "عنصر"
                }
            }
        }
        let singular = (count == 1)
        switch bucketKind {
        case .screenshots:
            return singular ? "Screenshot" : "Screenshots"
        case .screenRecordings:
            return singular ? "Recording" : "Recordings"
        case .rawPhotos:
            return singular ? "RAW Photo" : "RAW Photos"
        default:
            switch scope {
            case .screenRecordingsOnly:
                return singular ? "Recording" : "Recordings"
            case .videosOnly:
                return singular ? "Video" : "Videos"
            case .photosOnly:
                return singular ? "Photo" : "Photos"
            case .mixed:
                return singular ? "Item" : "Items"
            }
        }
    }

    /// Stable persistence key compatible with v1–v5 reviewed progress keys.
    var progressKey: String {
        switch bucketKind {
        case .allMedia: return "allMedia"
        case .videos: return "videos"
        case .photos: return "photos"
        case .screenshots: return "screenshots"
        case .userAlbum:
            return "album:\(albumIdentifier ?? id)"
        case .noGPSJunk:
            return "sniper:noGPSJunk"
        case .onThisDay:
            return "allMedia"
        default:
            return id
        }
    }

    // MARK: - Canonical Core & Special Buckets

    static let allMediaBucket = MediaBucket(
        id: "core:allMedia",
        title: "All Media",
        subtitle: "Photos, videos & screenshots",
        icon: "photo.on.rectangle.angled",
        accentHex: "#599EFF",
        bucketKind: .allMedia,
        mediaScopeHint: .mixed
    )

    static let videosBucket = MediaBucket(
        id: "core:videos",
        title: "Videos",
        subtitle: "Clips & 4K movies",
        icon: "video.fill",
        accentHex: "#A870FF",
        bucketKind: .videos,
        mediaScopeHint: .videosOnly
    )

    static let photosBucket = MediaBucket(
        id: "core:photos",
        title: "Photos",
        subtitle: "Excludes screenshots",
        icon: "photo.fill",
        accentHex: "#38D9B8",
        bucketKind: .photos,
        mediaScopeHint: .photosOnly
    )

    static let screenshotsBucket = MediaBucket(
        id: "core:screenshots",
        title: "Screenshots",
        subtitle: "Captures & receipts",
        icon: "camera.viewfinder",
        accentHex: "#FF9F3D",
        bucketKind: .screenshots,
        mediaScopeHint: .photosOnly
    )

    static let screenRecordingsBucket = MediaBucket(
        id: "core:screenRecordings",
        title: "Screen Recordings",
        subtitle: "Screen captures",
        icon: "record.circle.fill",
        accentHex: "#FF576B",
        bucketKind: .screenRecordings,
        mediaScopeHint: .screenRecordingsOnly
    )

    static let rawPhotosBucket = MediaBucket(
        id: "core:rawPhotos",
        title: "ProRAW / RAW",
        subtitle: "Full-size camera RAW",
        icon: "camera.aperture",
        accentHex: "#FFB83D",
        bucketKind: .rawPhotos,
        mediaScopeHint: .photosOnly
    )

    /// The 4 non-overlapping core cards displayed in the Home 2×2 grid.
    static let homePrimaryGridBuckets: [MediaBucket] = [
        videosBucket,
        photosBucket,
        screenshotsBucket,
        screenRecordingsBucket
    ]

    /// All 6 core buckets for count refreshing.
    static let coreBentoBuckets: [MediaBucket] = [
        allMediaBucket,
        videosBucket,
        photosBucket,
        screenshotsBucket,
        screenRecordingsBucket,
        rawPhotosBucket
    ]

    /// Special media types displayed in the Folders tab (only shown when item count > 0).
    static let specialMediaTypeBuckets: [MediaBucket] = [
        rawPhotosBucket,
        MediaBucket(
            id: "more:livePhotos",
            title: "Live Photos",
            subtitle: "Motion photos",
            icon: "livephoto",
            accentHex: "#FFCE47",
            bucketKind: .livePhotos,
            mediaScopeHint: .photosOnly
        ),
        MediaBucket(
            id: "more:slomo",
            title: "Slo-Mo",
            subtitle: "High-speed videos",
            icon: "slowmo",
            accentHex: "#B578FF",
            bucketKind: .slomoVideos,
            mediaScopeHint: .videosOnly
        ),
        MediaBucket(
            id: "more:timelapse",
            title: "Time-Lapse",
            subtitle: "Sped-up videos",
            icon: "timelapse",
            accentHex: "#57DCFF",
            bucketKind: .timelapses,
            mediaScopeHint: .videosOnly
        ),
        MediaBucket(
            id: "more:cinematic",
            title: "Cinematic",
            subtitle: "Depth-focus videos",
            icon: "film.stack.fill",
            accentHex: "#FF6B9C",
            bucketKind: .cinematic,
            mediaScopeHint: .videosOnly
        ),
        MediaBucket(
            id: "more:portraits",
            title: "Portraits",
            subtitle: "Depth-effect photos",
            icon: "person.crop.rectangle.fill",
            accentHex: "#5EC4FF",
            bucketKind: .portraits,
            mediaScopeHint: .photosOnly
        ),
        MediaBucket(
            id: "more:panoramas",
            title: "Panoramas",
            subtitle: "Wide panoramic photos",
            icon: "pano.fill",
            accentHex: "#47E08A",
            bucketKind: .panoramas,
            mediaScopeHint: .photosOnly
        ),
        MediaBucket(
            id: "more:bursts",
            title: "Bursts",
            subtitle: "Rapid-fire shots",
            icon: "square.stack.3d.forward.dottedline.fill",
            accentHex: "#FF8C42",
            bucketKind: .bursts,
            mediaScopeHint: .photosOnly
        ),
        MediaBucket(
            id: "more:favorites",
            title: "Favorites",
            subtitle: "Hearted items",
            icon: "heart.fill",
            accentHex: "#FF4D6D",
            bucketKind: .favorites,
            mediaScopeHint: .mixed
        )
    ]

    static let moreMediaTypeBuckets: [MediaBucket] = specialMediaTypeBuckets.filter { $0.bucketKind != .rawPhotos }

    static func yearBucket(_ year: Int, count: Int, bytes: Int64) -> MediaBucket {
        let yearStr = L10n.year(year)
        let sizeLabel = bytes > 0 ? " • \(ByteSizeFormatter.formatGigabytes(bytes))" : ""
        return MediaBucket(
            id: "year:\(yearStr)",
            title: yearStr,
            subtitle: "\(L10n.countItems(count))\(sizeLabel)",
            icon: "calendar",
            accentHex: "#57DCFF",
            bucketKind: .year,
            filterYear: year,
            mediaScopeHint: .mixed
        )
    }

    static func albumBucket(
        localIdentifier: String,
        title: String,
        count: Int,
        icon: String,
        accentHex: String
    ) -> MediaBucket {
        MediaBucket(
            id: "album:\(localIdentifier)",
            title: title,
            subtitle: L10n.countItems(count),
            icon: icon,
            accentHex: accentHex,
            bucketKind: .userAlbum,
            albumIdentifier: localIdentifier,
            mediaScopeHint: .mixed
        )
    }

    static func heavyDayBucket(
        startOfDay: Date,
        formattedDate: String,
        count: Int,
        knownBytes: Int64
    ) -> MediaBucket {
        let sizeLabel = knownBytes > 0 ? " • \(ByteSizeFormatter.format(knownBytes))" : ""
        return MediaBucket(
            id: "day:\(Int(startOfDay.timeIntervalSince1970))",
            title: formattedDate,
            subtitle: "\(L10n.countItems(count))\(sizeLabel)",
            icon: "flame.fill",
            accentHex: "#FF5C57",
            bucketKind: .heavyDay,
            heavyDayTimestamp: startOfDay.timeIntervalSince1970,
            appliedDimensions: [.yearMonth],
            mediaScopeHint: .mixed
        )
    }

    static func placeBucket(cityName: String, count: Int) -> MediaBucket {
        MediaBucket(
            id: "place:\(cityName)",
            title: cityName,
            subtitle: L10n.countItems(count),
            icon: "mappin.and.ellipse",
            accentHex: "#38D6AD",
            bucketKind: .place,
            mediaScopeHint: .mixed
        )
    }

    static func savedJunkBucket(
        modeKey: String = "all",
        title: String = "Saved & Downloaded",
        count: Int? = nil,
        mediaScopeHint: CompressionMediaScope = .mixed
    ) -> MediaBucket {
        let sub = count.map {
            L10n.pick(
                "\(L10n.countItems($0)) without camera location",
                ar: "\(L10n.countItems($0)) بدون موقع الكاميرا"
            )
        } ?? L10n.t("Downloads, memes & saves without camera location")
        return MediaBucket(
            id: "sniper:noGPSJunk:\(modeKey)",
            title: title,
            subtitle: sub,
            icon: "arrow.down.circle.fill",
            accentHex: "#FF8F3D",
            bucketKind: .noGPSJunk,
            mediaScopeHint: mediaScopeHint
        )
    }

    static func onThisDayBucket(
        modeKey: String,
        title: String,
        subtitle: String,
        mediaScopeHint: CompressionMediaScope = .mixed
    ) -> MediaBucket {
        MediaBucket(
            id: "onThisDay:\(modeKey)",
            title: title,
            subtitle: subtitle,
            icon: "sparkles.rectangle.stack",
            accentHex: "#FFB83D",
            bucketKind: .onThisDay,
            appliedDimensions: [.yearMonth],
            mediaScopeHint: mediaScopeHint
        )
    }
}

/// Telemetry summary displayed in the header of `BucketDetailView` and sub-folder rows.
struct BucketTelemetry: Hashable, Sendable {
    let totalItems: Int
    let totalBytes: Int64
    let estimatedReclaimableBytes: Int64
    let reviewedCount: Int
    let shrunkCount: Int
    let videoCount: Int
    let photoCount: Int
    let screenRecordingCount: Int

    var reviewedFraction: Double {
        totalItems > 0 ? min(1.0, Double(reviewedCount) / Double(totalItems)) : 0
    }

    var shrunkFraction: Double {
        totalItems > 0 ? min(1.0, Double(shrunkCount) / Double(totalItems)) : 0
    }

    var resolvedMediaScope: CompressionMediaScope {
        if videoCount > 0 && photoCount == 0 {
            return (screenRecordingCount == videoCount && screenRecordingCount > 0)
                ? .screenRecordingsOnly
                : .videosOnly
        }
        if photoCount > 0 && videoCount == 0 {
            return .photosOnly
        }
        return .mixed
    }

    static let empty = BucketTelemetry(
        totalItems: 0,
        totalBytes: 0,
        estimatedReclaimableBytes: 0,
        reviewedCount: 0,
        shrunkCount: 0,
        videoCount: 0,
        photoCount: 0,
        screenRecordingCount: 0
    )
}
