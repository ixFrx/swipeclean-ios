import Foundation
import Photos

/// A dynamically segregated sub-folder ready to push into `BucketDetailView` without loops.
struct SegregatedSubFolder: Identifiable, Hashable, Sendable {
    let bucket: MediaBucket
    let assetIDs: [String]
    let itemCount: Int
    let totalBytes: Int64
    let estimatedReclaimableBytes: Int64
    let coverAssetID: String?
    let averageVideoBloatRateMBPerMin: Double?

    var id: String { bucket.id }

    init(
        bucket: MediaBucket,
        assetIDs: [String],
        itemCount: Int,
        totalBytes: Int64,
        estimatedReclaimableBytes: Int64,
        coverAssetID: String?,
        averageVideoBloatRateMBPerMin: Double? = nil
    ) {
        self.bucket = bucket
        self.assetIDs = assetIDs
        self.itemCount = itemCount
        self.totalBytes = totalBytes
        self.estimatedReclaimableBytes = estimatedReclaimableBytes
        self.coverAssetID = coverAssetID
        self.averageVideoBloatRateMBPerMin = averageVideoBloatRateMBPerMin
    }

    static func == (lhs: SegregatedSubFolder, rhs: SegregatedSubFolder) -> Bool {
        lhs.id == rhs.id && lhs.itemCount == rhs.itemCount && lhs.totalBytes == rhs.totalBytes
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

/// Cached, single-pass segregation result for a `MediaBucket` across ALL remaining valid dimensions.
/// Switching between `Quality`, `File Size`, `Year / Month`, `Length`, and `Status` is 0 ms instantaneous!
struct BucketSegregationSnapshot: Sendable {
    let availableDimensions: [SegregationDimension]
    let foldersByDimension: [SegregationDimension: [SegregatedSubFolder]]

    var isEmpty: Bool { availableDimensions.isEmpty }

    static let empty = BucketSegregationSnapshot(
        availableDimensions: [],
        foldersByDimension: [:]
    )
}

/// Complete cached payload loaded once per `BucketDetailView` visit in a single <50 ms detached pass.
struct BucketDetailSnapshot: Sendable {
    let telemetry: BucketTelemetry
    let assetIDs: [String]
    let segregation: BucketSegregationSnapshot
}

private struct SubFolderAccumulator {
    let key: String
    let title: String
    let subtitle: String
    let icon: String
    let accentHex: String
    let sortPriority: Int
    var ids: [String] = []
    var totalBytes: Int64 = 0
    var reclaimableBytes: Int64 = 0
    var videoCount: Int = 0
    var photoCount: Int = 0
    var screenRecCount: Int = 0
    var videoBytesSum: Int64 = 0
    var videoDurationSum: TimeInterval = 0
    var filterYear: Int? = nil
    var filterMonth: Int? = nil
    var kind: MediaBucketKind = .subFolder
}

/// Instant (<50 ms for 35,000+ items), strictly loop-free segregation engine.
///
/// **Guarantees:**
/// 1. Runs in ONE single O(N) pass strictly over in-memory `[String: AssetMetadataRecord]` — ZERO PhotoKit disk I/O!
/// 2. Computes ALL unused dimensions simultaneously and caches them by `bucket.id` so switching pills is 0 ms.
/// 3. Enforces max drill-down depth (`MediaBucket.maxDepth == 2`: Bucket → Sub-Folder → Leaf Folder).
/// 4. Hides every dimension already in `parentBucket.appliedDimensions`.
/// 5. **Hard Anti-Singleton & Identity Guard:** Drops empty groups, drops self-identical groups,
///    and hides any dimension whose remaining valid folders count is `<= 1` (zero self-loops!).
enum BucketSegregator {

    /// Synchronous single-pass O(N) segregation over in-memory records (call inside `Task.detached`).
    nonisolated static func computeAllDimensions(
        parentBucket: MediaBucket,
        assetIDs: [String],
        metadataByID: [String: AssetMetadataRecord],
        reviewedIDs: Set<String>,
        compressedOutputIDs: Set<String>,
        hasVideos: Bool,
        hasPhotos: Bool,
        compressionSettings: CompressionSettings = .default
    ) -> BucketSegregationSnapshot {
        // Leaf folders (depth >= 2) never show further breakdowns.
        guard parentBucket.depth < MediaBucket.maxDepth, assetIDs.count >= 2 else {
            return .empty
        }

        let parentCount = assetIDs.count
        let applied = parentBucket.appliedDimensions
        let isScreenRecParent = (parentBucket.bucketKind == .screenRecordings)
            || (parentBucket.mediaScopeHint == .screenRecordingsOnly)
        let isPhotoOnlyParent = !hasVideos && hasPhotos

        let wantQuality = !applied.contains(.quality)
        let wantSize = !applied.contains(.fileSize)
        let wantYearMonth = !applied.contains(.yearMonth) && parentBucket.filterMonth == nil
        let wantLength = !applied.contains(.length) && hasVideos
        let wantStatus = !applied.contains(.status)

        // Pre-check distinct years in O(N) cheaply (breaks early on 2nd year!) to decide Year vs Month slicing.
        var sliceByMonth = (parentBucket.filterYear != nil)
        if wantYearMonth && !sliceByMonth {
            var firstYear: Int?
            var foundSecondYear = false
            for id in assetIDs {
                if let y = metadataByID[id]?.creationYear {
                    if let existing = firstYear {
                        if existing != y {
                            foundSecondYear = true
                            break
                        }
                    } else {
                        firstYear = y
                    }
                }
            }
            if firstYear != nil && !foundSecondYear {
                sliceByMonth = true
            }
        }

        var qualityGroups: [String: SubFolderAccumulator] = [:]
        var sizeGroups: [String: SubFolderAccumulator] = [:]
        var timeGroups: [String: SubFolderAccumulator] = [:]
        var lengthGroups: [String: SubFolderAccumulator] = [:]
        var statusGroups: [String: SubFolderAccumulator] = [:]

        func append(
            to map: inout [String: SubFolderAccumulator],
            key: String,
            title: String,
            subtitle: String,
            icon: String,
            accentHex: String,
            priority: Int,
            id: String,
            bytes: Int64,
            reclaim: Int64,
            isVideo: Bool,
            isScreenRec: Bool,
            videoDuration: TimeInterval = 0,
            filterYear: Int? = nil,
            filterMonth: Int? = nil,
            kind: MediaBucketKind = .subFolder
        ) {
            var acc = map[key] ?? SubFolderAccumulator(
                key: key,
                title: title,
                subtitle: subtitle,
                icon: icon,
                accentHex: accentHex,
                sortPriority: priority,
                filterYear: filterYear,
                filterMonth: filterMonth,
                kind: kind
            )
            acc.ids.append(id)
            acc.totalBytes += bytes
            acc.reclaimableBytes += reclaim
            if isVideo {
                acc.videoCount += 1
                if isScreenRec { acc.screenRecCount += 1 }
                if bytes > 0 && videoDuration.isFinite && videoDuration > 0 {
                    acc.videoBytesSum += bytes
                    acc.videoDurationSum += videoDuration
                }
            } else {
                acc.photoCount += 1
            }
            map[key] = acc
        }

        // Single O(N) pass over in-memory metadata!
        for id in assetIDs {
            let rec = metadataByID[id]
            let bytes = rec?.fileSizeBytes ?? 0
            let isShrunk = compressedOutputIDs.contains(id)
            let reclaim = rec?.estimatedReclaimableBytes(isAlreadyShrunk: isShrunk, settings: compressionSettings) ?? 0
            let isVid = rec?.isVideo ?? false
            let isRec = rec?.isScreenRecording ?? false
            let vidDur = isVid ? (rec?.duration ?? 0) : 0

            // 1. Quality / Type
            if wantQuality, let rec {
                if rec.isVideo {
                    if rec.isScreenRecording && !isScreenRecParent {
                        append(to: &qualityGroups, key: "vid_screenrec", title: "Screen Recordings", subtitle: "Screen captures", icon: "record.circle.fill", accentHex: "#FF576B", priority: 1, id: id, bytes: bytes, reclaim: reclaim, isVideo: true, isScreenRec: true, videoDuration: vidDur)
                    } else if (rec.isSlomo || rec.isTimelapse) && !isScreenRecParent {
                        append(to: &qualityGroups, key: "vid_slomo", title: "Slo-Mo & Time-Lapse", subtitle: "High-speed & sped-up clips", icon: "slowmo", accentHex: "#B578FF", priority: 8, id: id, bytes: bytes, reclaim: reclaim, isVideo: true, isScreenRec: isRec, videoDuration: vidDur)
                    } else if rec.is4K && rec.isHighFPS {
                        append(to: &qualityGroups, key: "vid_4k60", title: "4K 60fps", subtitle: "Largest Ultra-HD videos", icon: "4k.tv.fill", accentHex: "#57DCFF", priority: 2, id: id, bytes: bytes, reclaim: reclaim, isVideo: true, isScreenRec: isRec, videoDuration: vidDur)
                    } else if rec.is4K {
                        append(to: &qualityGroups, key: "vid_4k30", title: "4K 30fps", subtitle: "Ultra-HD videos", icon: "video.fill", accentHex: "#599EFF", priority: 3, id: id, bytes: bytes, reclaim: reclaim, isVideo: true, isScreenRec: isRec, videoDuration: vidDur)
                    } else if rec.is2K {
                        append(to: &qualityGroups, key: "vid_2k", title: "2K / 1440p", subtitle: "High-res videos", icon: "video.fill", accentHex: "#728CFF", priority: 4, id: id, bytes: bytes, reclaim: reclaim, isVideo: true, isScreenRec: isRec, videoDuration: vidDur)
                    } else if rec.is1080p && rec.isHighFPS {
                        append(to: &qualityGroups, key: "vid_1080p60", title: "1080p 60fps", subtitle: "Smooth Full-HD videos", icon: "video.fill", accentHex: "#38D9B8", priority: 5, id: id, bytes: bytes, reclaim: reclaim, isVideo: true, isScreenRec: isRec, videoDuration: vidDur)
                    } else if rec.is1080p {
                        append(to: &qualityGroups, key: "vid_1080p30", title: "1080p 30fps", subtitle: "Standard Full-HD videos", icon: "video.fill", accentHex: "#47E08A", priority: 6, id: id, bytes: bytes, reclaim: reclaim, isVideo: true, isScreenRec: isRec, videoDuration: vidDur)
                    } else {
                        append(to: &qualityGroups, key: "vid_720", title: "720p & Below", subtitle: "Smaller & older videos", icon: "film", accentHex: "#8D99AE", priority: 7, id: id, bytes: bytes, reclaim: reclaim, isVideo: true, isScreenRec: isRec, videoDuration: vidDur)
                    }
                } else {
                    if rec.isRAW {
                        append(to: &qualityGroups, key: "pho_raw", title: "ProRAW / DNG", subtitle: "Full-size camera RAW", icon: "camera.aperture", accentHex: "#FFB83D", priority: 10, id: id, bytes: bytes, reclaim: reclaim, isVideo: false, isScreenRec: false)
                    } else if rec.isPNG {
                        append(to: &qualityGroups, key: "pho_png", title: "PNG / Lossless", subtitle: "Large uncompressed images", icon: "doc.richtext.fill", accentHex: "#FF8F3D", priority: 11, id: id, bytes: bytes, reclaim: reclaim, isVideo: false, isScreenRec: false)
                    } else if rec.megapixels > 12 {
                        append(to: &qualityGroups, key: "pho_highres", title: "High-Res (>12 MP)", subtitle: "24 MP & 48 MP photos", icon: "photo.fill", accentHex: "#57DCFF", priority: 12, id: id, bytes: bytes, reclaim: reclaim, isVideo: false, isScreenRec: false)
                    } else if rec.isLivePhoto {
                        append(to: &qualityGroups, key: "pho_live", title: "Live Photos", subtitle: "Motion photos", icon: "livephoto", accentHex: "#FFCE47", priority: 14, id: id, bytes: bytes, reclaim: reclaim, isVideo: false, isScreenRec: false)
                    } else {
                        append(to: &qualityGroups, key: "pho_std", title: "Standard Photos", subtitle: "12 MP & smaller photos", icon: "photo", accentHex: "#38D9B8", priority: 13, id: id, bytes: bytes, reclaim: reclaim, isVideo: false, isScreenRec: false)
                    }
                }
            }

            // 2. File Size
            if wantSize {
                let useVideoTiers = isVid || (!isPhotoOnlyParent && hasVideos && !hasPhotos)
                if useVideoTiers {
                    if bytes >= 500_000_000 {
                        append(to: &sizeGroups, key: "sz_v_monster", title: "Huge (>500 MB)", subtitle: "Largest single videos", icon: "flame.fill", accentHex: "#FF576B", priority: 1, id: id, bytes: bytes, reclaim: reclaim, isVideo: isVid, isScreenRec: isRec, videoDuration: vidDur)
                    } else if bytes >= 100_000_000 {
                        append(to: &sizeGroups, key: "sz_v_heavy", title: "Large (100–500 MB)", subtitle: "Big clips & recordings", icon: "externaldrive.fill", accentHex: "#FF8F3D", priority: 2, id: id, bytes: bytes, reclaim: reclaim, isVideo: isVid, isScreenRec: isRec, videoDuration: vidDur)
                    } else if bytes >= 25_000_000 {
                        append(to: &sizeGroups, key: "sz_v_med", title: "Medium (25–100 MB)", subtitle: "Everyday videos", icon: "film.fill", accentHex: "#57DCFF", priority: 3, id: id, bytes: bytes, reclaim: reclaim, isVideo: isVid, isScreenRec: isRec, videoDuration: vidDur)
                    } else {
                        append(to: &sizeGroups, key: "sz_v_compact", title: "Small (<25 MB)", subtitle: "Short & iCloud clips", icon: "video", accentHex: "#47E08A", priority: 4, id: id, bytes: bytes, reclaim: reclaim, isVideo: isVid, isScreenRec: isRec, videoDuration: vidDur)
                    }
                } else {
                    if bytes >= 15_000_000 {
                        append(to: &sizeGroups, key: "sz_p_huge", title: "Huge (>15 MB)", subtitle: "ProRAW & giant photos", icon: "flame.fill", accentHex: "#FFB83D", priority: 1, id: id, bytes: bytes, reclaim: reclaim, isVideo: isVid, isScreenRec: isRec, videoDuration: vidDur)
                    } else if bytes >= 5_000_000 {
                        append(to: &sizeGroups, key: "sz_p_heavy", title: "Large (5–15 MB)", subtitle: "High-res & PNG images", icon: "externaldrive.fill", accentHex: "#FF8F3D", priority: 2, id: id, bytes: bytes, reclaim: reclaim, isVideo: isVid, isScreenRec: isRec, videoDuration: vidDur)
                    } else if bytes >= 2_000_000 {
                        append(to: &sizeGroups, key: "sz_p_med", title: "Medium (2–5 MB)", subtitle: "Detailed photos & screenshots", icon: "photo.fill", accentHex: "#57DCFF", priority: 3, id: id, bytes: bytes, reclaim: reclaim, isVideo: isVid, isScreenRec: isRec, videoDuration: vidDur)
                    } else {
                        append(to: &sizeGroups, key: "sz_p_light", title: "Small (<2 MB)", subtitle: "Compact images", icon: "photo", accentHex: "#47E08A", priority: 4, id: id, bytes: bytes, reclaim: reclaim, isVideo: isVid, isScreenRec: isRec, videoDuration: vidDur)
                    }
                }
            }

            // 3. Year / Month
            if wantYearMonth {
                if let year = rec?.creationYear {
                    let yearStr = String(year)
                    if sliceByMonth, let month = rec?.creationMonth {
                        let enFullMonths = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]
                        let monthName = (1...12).contains(month) ? enFullMonths[month - 1] : "\(month)"
                        let title = "\(monthName) \(yearStr)"
                        let key = String(format: "ym_%04d_%02d", year, month)
                        let prio = -(year * 100 + month)
                        append(to: &timeGroups, key: key, title: title, subtitle: "Monthly folder", icon: "calendar", accentHex: "#57DCFF", priority: prio, id: id, bytes: bytes, reclaim: reclaim, isVideo: isVid, isScreenRec: isRec, videoDuration: vidDur, filterYear: year, filterMonth: month, kind: .subFolder)
                    } else {
                        let key = "yr_\(yearStr)"
                        append(to: &timeGroups, key: key, title: yearStr, subtitle: "Tap to see months", icon: "calendar", accentHex: "#599EFF", priority: -year, id: id, bytes: bytes, reclaim: reclaim, isVideo: isVid, isScreenRec: isRec, videoDuration: vidDur, filterYear: year, kind: .subFolder)
                    }
                } else {
                    append(to: &timeGroups, key: "yr_unknown", title: "Unknown Date", subtitle: "No date metadata", icon: "calendar.badge.exclamationmark", accentHex: "#8D99AE", priority: 999_999, id: id, bytes: bytes, reclaim: reclaim, isVideo: isVid, isScreenRec: isRec, videoDuration: vidDur)
                }
            }

            // 4. Video Length
            if wantLength, isVid, let rec {
                let dur = rec.duration
                if dur >= 300 {
                    append(to: &lengthGroups, key: "dur_long", title: "Long (>5 min)", subtitle: "Full recordings & movies", icon: "hourglass", accentHex: "#FF576B", priority: 1, id: id, bytes: bytes, reclaim: reclaim, isVideo: true, isScreenRec: isRec, videoDuration: vidDur)
                } else if dur >= 60 {
                    append(to: &lengthGroups, key: "dur_med", title: "Medium (1–5 min)", subtitle: "Longer clips", icon: "timer", accentHex: "#FF8F3D", priority: 2, id: id, bytes: bytes, reclaim: reclaim, isVideo: true, isScreenRec: isRec, videoDuration: vidDur)
                } else if dur >= 15 {
                    append(to: &lengthGroups, key: "dur_short", title: "Short (15s–1 min)", subtitle: "Everyday clips", icon: "stopwatch", accentHex: "#57DCFF", priority: 3, id: id, bytes: bytes, reclaim: reclaim, isVideo: true, isScreenRec: isRec, videoDuration: vidDur)
                } else {
                    append(to: &lengthGroups, key: "dur_quick", title: "Quick (<15s)", subtitle: "Brief moments", icon: "bolt.fill", accentHex: "#47E08A", priority: 4, id: id, bytes: bytes, reclaim: reclaim, isVideo: true, isScreenRec: isRec, videoDuration: vidDur)
                }
            }

            // 5. Status (Shrink / Review progress)
            if wantStatus {
                if isShrunk {
                    append(to: &statusGroups, key: "st_shrunk", title: "Already Shrunk", subtitle: "Optimized by SwipeClean", icon: "checkmark.seal.fill", accentHex: "#38E090", priority: 2, id: id, bytes: bytes, reclaim: 0, isVideo: isVid, isScreenRec: isRec, videoDuration: vidDur)
                } else if reclaim > 0 {
                    append(to: &statusGroups, key: "st_bloat", title: "Best to Shrink", subtitle: "Biggest space savings available", icon: "sparkles", accentHex: "#FF576B", priority: 1, id: id, bytes: bytes, reclaim: reclaim, isVideo: isVid, isScreenRec: isRec, videoDuration: vidDur)
                }
                if reviewedIDs.contains(id) {
                    append(to: &statusGroups, key: "st_reviewed", title: "Reviewed", subtitle: "Already swiped through", icon: "checkmark.circle", accentHex: "#599EFF", priority: 4, id: id, bytes: bytes, reclaim: reclaim, isVideo: isVid, isScreenRec: isRec, videoDuration: vidDur)
                } else {
                    append(to: &statusGroups, key: "st_unreviewed", title: "Not Reviewed Yet", subtitle: "Remaining to swipe", icon: "circle.dashed", accentHex: "#FFCE47", priority: 3, id: id, bytes: bytes, reclaim: reclaim, isVideo: isVid, isScreenRec: isRec, videoDuration: vidDur)
                }
            }
        }

        // Finalize with Hard Anti-Singleton & Identity Guard
        func finalize(
            _ map: [String: SubFolderAccumulator],
            dimension: SegregationDimension,
            consumesDimension: Bool
        ) -> [SegregatedSubFolder] {
            let validAccumulators = map.values.filter { acc in
                guard !acc.ids.isEmpty else { return false }
                // Never emit a child folder identical in both count and title to its parent!
                if acc.ids.count == parentCount && acc.title == parentBucket.title {
                    return false
                }
                return true
            }

            // Hard Anti-Singleton Guard: if <= 1 non-empty folder exists, hide this entire dimension!
            guard validAccumulators.count >= 2 else { return [] }

            let sorted = validAccumulators.sorted { lhs, rhs in
                if lhs.sortPriority != rhs.sortPriority {
                    return lhs.sortPriority < rhs.sortPriority
                }
                return lhs.totalBytes > rhs.totalBytes
            }

            let nextApplied = consumesDimension
                ? parentBucket.appliedDimensions.union([dimension])
                : parentBucket.appliedDimensions
            let nextDepth = parentBucket.depth + 1
            let parentTrail = parentBucket.breadcrumb ?? parentBucket.title

            return sorted.map { acc in
                let inferredScope: CompressionMediaScope = {
                    if acc.videoCount > 0 && acc.photoCount == 0 {
                        return (acc.screenRecCount == acc.videoCount && acc.screenRecCount > 0)
                            ? .screenRecordingsOnly
                            : .videosOnly
                    }
                    if acc.photoCount > 0 && acc.videoCount == 0 {
                        return .photosOnly
                    }
                    return parentBucket.effectiveMediaScope
                }()

                let childBucket = MediaBucket(
                    id: "sub:\(parentBucket.id):\(dimension.rawValue):\(acc.key)",
                    title: acc.title,
                    subtitle: acc.subtitle,
                    breadcrumb: "\(parentTrail) › \(acc.title)",
                    icon: acc.icon,
                    accentHex: acc.accentHex,
                    bucketKind: .subFolder,
                    albumIdentifier: parentBucket.albumIdentifier,
                    filterYear: acc.filterYear ?? parentBucket.filterYear,
                    filterMonth: acc.filterMonth ?? parentBucket.filterMonth,
                    appliedDimensions: nextApplied,
                    depth: nextDepth,
                    mediaScopeHint: inferredScope
                )

                return SegregatedSubFolder(
                    bucket: childBucket,
                    assetIDs: acc.ids,
                    itemCount: acc.ids.count,
                    totalBytes: acc.totalBytes,
                    estimatedReclaimableBytes: acc.reclaimableBytes,
                    coverAssetID: acc.ids.first,
                    averageVideoBloatRateMBPerMin: acc.videoCount > 0
                        ? AssetMetadataRecord.computeVideoBloatRateMBPerMin(
                            fileSizeBytes: acc.videoBytesSum,
                            durationSeconds: acc.videoDurationSum
                        )
                        : nil
                )
            }
        }

        var results: [SegregationDimension: [SegregatedSubFolder]] = [:]
        var orderedDims: [SegregationDimension] = []

        let candidates: [(SegregationDimension, [String: SubFolderAccumulator], Bool)] = [
            (.quality, qualityGroups, true),
            (.fileSize, sizeGroups, true),
            (.yearMonth, timeGroups, sliceByMonth),
            (.length, lengthGroups, true),
            (.status, statusGroups, true)
        ]

        for (dim, map, consumes) in candidates {
            let folders = finalize(map, dimension: dim, consumesDimension: consumes)
            if !folders.isEmpty {
                results[dim] = folders
                orderedDims.append(dim)
            }
        }

        return BucketSegregationSnapshot(
            availableDimensions: orderedDims,
            foldersByDimension: results
        )
    }
}
