import Photos
import SwiftUI

/// Classification of any unified `MediaBucket` across SwipeClean v5.
enum MediaBucketKind: String, Codable, Hashable, Sendable {
    // 6 First-Class Core Bento Buckets
    case allMedia
    case videos
    case photos
    case screenshots
    case screenRecordings
    case rawPhotos

    // 8 Expandable "More Media Types"
    case livePhotos
    case slomoVideos
    case timelapses
    case cinematic
    case portraits
    case panoramas
    case bursts
    case favorites

    // Time Machine, Albums, Snipers & Dynamic Sub-Folders
    case year
    case yearMonth
    case userAlbum
    case noGPSJunk
    case heavyDay
    case place
    case subFolder
    case bloatRadar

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
}

/// Unified bucket model backing EVERY core section, smart album, user album, year, month,
/// sniper result, bloat radar slice, and dynamic segregation sub-folder in SwipeClean v5.
///
/// When `assetIdentifiers` is `nil`, the bucket resolves lazily via PhotoKit / `LibraryIndexEngine`.
/// When `assetIdentifiers` is populated (e.g., sub-folders, Places, Heavy Days, Bloat slices),
/// every tool (Divide & Conquer, Swipe Deck, Browse Grid, Quick Shrink, Sub-Folder Matrix)
/// operates strictly on that exact slice!
struct MediaBucket: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let subtitle: String
    let icon: String
    let accentHex: String
    let bucketKind: MediaBucketKind
    /// Optional explicit asset subset (used by segregated sub-folders, Places, Heavy Days, Bloat slices, etc.).
    let assetIdentifiers: [String]?
    /// Optional `PHAssetCollection.localIdentifier` when bucket represents a user/app album.
    let albumIdentifier: String?
    /// Optional calendar year/month scope when bucket represents a Time Machine slice.
    let filterYear: Int?
    let filterMonth: Int?
    /// Optional calendar day timestamp for Heavy Days.
    let heavyDayTimestamp: TimeInterval?

    init(
        id: String,
        title: String,
        subtitle: String,
        icon: String,
        accentHex: String,
        bucketKind: MediaBucketKind,
        assetIdentifiers: [String]? = nil,
        albumIdentifier: String? = nil,
        filterYear: Int? = nil,
        filterMonth: Int? = nil,
        heavyDayTimestamp: TimeInterval? = nil
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.icon = icon
        self.accentHex = accentHex
        self.bucketKind = bucketKind
        self.assetIdentifiers = assetIdentifiers
        self.albumIdentifier = albumIdentifier
        self.filterYear = filterYear
        self.filterMonth = filterMonth
        self.heavyDayTimestamp = heavyDayTimestamp
    }

    var accentColor: Color {
        Color(hex: accentHex)
    }

    /// Stable persistence key compatible with v1–v4 reviewed progress keys!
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
        default:
            return id
        }
    }

    // MARK: - Canonical Core Bento & Expandable Smart Buckets

    static let coreBentoBuckets: [MediaBucket] = [
        MediaBucket(
            id: "core:allMedia",
            title: "All Media",
            subtitle: "Entire library",
            icon: "photo.on.rectangle.angled",
            accentHex: "#599EFF",
            bucketKind: .allMedia
        ),
        MediaBucket(
            id: "core:videos",
            title: "Videos",
            subtitle: "Clips & 4K movies",
            icon: "video.fill",
            accentHex: "#A870FF",
            bucketKind: .videos
        ),
        MediaBucket(
            id: "core:photos",
            title: "Photos",
            subtitle: "All still images",
            icon: "photo.fill",
            accentHex: "#38D9B8",
            bucketKind: .photos
        ),
        MediaBucket(
            id: "core:screenshots",
            title: "Screenshots",
            subtitle: "Captures & receipts",
            icon: "camera.viewfinder",
            accentHex: "#FF9F3D",
            bucketKind: .screenshots
        ),
        MediaBucket(
            id: "core:screenRecordings",
            title: "Screen Recordings",
            subtitle: "RPReplay & UI clips",
            icon: "record.circle.fill",
            accentHex: "#FF576B",
            bucketKind: .screenRecordings
        ),
        MediaBucket(
            id: "core:rawPhotos",
            title: "RAW / ProRAW",
            subtitle: "Uncompressed DNGs",
            icon: "camera.aperture",
            accentHex: "#FFB83D",
            bucketKind: .rawPhotos
        )
    ]

    static let moreMediaTypeBuckets: [MediaBucket] = [
        MediaBucket(
            id: "more:livePhotos",
            title: "Live Photos",
            subtitle: "Motion stills",
            icon: "livephoto",
            accentHex: "#FFCE47",
            bucketKind: .livePhotos
        ),
        MediaBucket(
            id: "more:slomo",
            title: "Slo-Mo",
            subtitle: "120/240fps video",
            icon: "slowmo",
            accentHex: "#B578FF",
            bucketKind: .slomoVideos
        ),
        MediaBucket(
            id: "more:timelapse",
            title: "Time-Lapse",
            subtitle: "Sped-up sequences",
            icon: "timelapse",
            accentHex: "#57DCFF",
            bucketKind: .timelapses
        ),
        MediaBucket(
            id: "more:cinematic",
            title: "Cinematic",
            subtitle: "Depth-focus video",
            icon: "film.stack.fill",
            accentHex: "#FF6B9C",
            bucketKind: .cinematic
        ),
        MediaBucket(
            id: "more:portraits",
            title: "Portraits",
            subtitle: "Depth-effect photos",
            icon: "person.crop.rectangle.fill",
            accentHex: "#5EC4FF",
            bucketKind: .portraits
        ),
        MediaBucket(
            id: "more:panoramas",
            title: "Panoramas",
            subtitle: "Wide panoramic shots",
            icon: "pano.fill",
            accentHex: "#47E08A",
            bucketKind: .panoramas
        ),
        MediaBucket(
            id: "more:bursts",
            title: "Bursts",
            subtitle: "Rapid-fire stacks",
            icon: "square.stack.3d.forward.dottedline.fill",
            accentHex: "#FF8C42",
            bucketKind: .bursts
        ),
        MediaBucket(
            id: "more:favorites",
            title: "Favorites",
            subtitle: "Hearted highlights",
            icon: "heart.fill",
            accentHex: "#FF4D6D",
            bucketKind: .favorites
        )
    ]

    static func yearBucket(_ year: Int, count: Int, bytes: Int64) -> MediaBucket {
        let sizeLabel = bytes > 0 ? " • \(ByteSizeFormatter.formatGigabytes(bytes))" : ""
        return MediaBucket(
            id: "year:\(year)",
            title: "\(year)",
            subtitle: "\(count.formatted()) items\(sizeLabel)",
            icon: "calendar",
            accentHex: "#57DCFF",
            bucketKind: .year,
            filterYear: year
        )
    }

    static func yearMonthBucket(year: Int, month: Int, assetIDs: [String], totalBytes: Int64) -> MediaBucket {
        let monthTitle = "\(TimeFilter.fullMonthName(month)) \(year)"
        let sizeLabel = totalBytes > 0 ? " • \(ByteSizeFormatter.format(totalBytes))" : ""
        return MediaBucket(
            id: "ym:\(year)-\(month)",
            title: monthTitle,
            subtitle: "\(assetIDs.count.formatted()) items\(sizeLabel)",
            icon: "calendar.badge.clock",
            accentHex: "#57DCFF",
            bucketKind: .yearMonth,
            assetIdentifiers: assetIDs,
            filterYear: year,
            filterMonth: month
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
            subtitle: "\(count.formatted()) \(count == 1 ? "item" : "items")",
            icon: icon,
            accentHex: accentHex,
            bucketKind: .userAlbum,
            albumIdentifier: localIdentifier
        )
    }

    static func heavyDayBucket(
        startOfDay: Date,
        formattedDate: String,
        assetIDs: [String],
        knownBytes: Int64
    ) -> MediaBucket {
        let sizeLabel = knownBytes > 0 ? " • \(ByteSizeFormatter.format(knownBytes))" : ""
        return MediaBucket(
            id: "day:\(Int(startOfDay.timeIntervalSince1970))",
            title: formattedDate,
            subtitle: "\(assetIDs.count.formatted()) items\(sizeLabel)",
            icon: "flame.fill",
            accentHex: "#FF5C57",
            bucketKind: .heavyDay,
            assetIdentifiers: assetIDs,
            heavyDayTimestamp: startOfDay.timeIntervalSince1970
        )
    }

    static func placeBucket(cityName: String, assetIDs: [String]) -> MediaBucket {
        MediaBucket(
            id: "place:\(cityName)",
            title: cityName,
            subtitle: "\(assetIDs.count.formatted()) geotagged items",
            icon: "mappin.and.ellipse",
            accentHex: "#38D6AD",
            bucketKind: .place,
            assetIdentifiers: assetIDs
        )
    }

    static func savedJunkBucket(title: String = "Saved / No-GPS Junk", assetIDs: [String]? = nil) -> MediaBucket {
        let sub = assetIDs.map { "\($0.count.formatted()) items without camera GPS" }
            ?? "Downloads, memes & saves without GPS"
        return MediaBucket(
            id: "sniper:noGPSJunk",
            title: title,
            subtitle: sub,
            icon: "arrow.down.circle.fill",
            accentHex: "#FF8F3D",
            bucketKind: .noGPSJunk,
            assetIdentifiers: assetIDs
        )
    }
}

/// Telemetry summary displayed in the header of `UniversalBucketHubView` and sub-folder rows.
struct BucketTelemetry: Hashable, Sendable {
    let totalItems: Int
    let totalBytes: Int64
    let estimatedReclaimableBytes: Int64
    let reviewedCount: Int
    let shrunkCount: Int
    let videoCount: Int
    let photoCount: Int

    var reviewedFraction: Double {
        totalItems > 0 ? min(1.0, Double(reviewedCount) / Double(totalItems)) : 0
    }

    var shrunkFraction: Double {
        totalItems > 0 ? min(1.0, Double(shrunkCount) / Double(totalItems)) : 0
    }

    static let empty = BucketTelemetry(
        totalItems: 0,
        totalBytes: 0,
        estimatedReclaimableBytes: 0,
        reviewedCount: 0,
        shrunkCount: 0,
        videoCount: 0,
        photoCount: 0
    )
}
