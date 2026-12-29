import Foundation
import Photos

/// Interactive smart segregation tabs inside `UniversalBucketHubView`.
enum BucketSegregationTab: String, CaseIterable, Identifiable, Hashable, Sendable {
    case subTypesAndQuality
    case sizeTiers
    case chronological
    case duration
    case status

    var id: String { rawValue }

    var title: String {
        switch self {
        case .subTypesAndQuality: return "Types & Quality"
        case .sizeTiers: return "Size Tiers"
        case .chronological: return "Year / Month"
        case .duration: return "Duration"
        case .status: return "Status"
        }
    }

    var systemImage: String {
        switch self {
        case .subTypesAndQuality: return "sparkles.rectangle.stack"
        case .sizeTiers: return "externaldrive.fill"
        case .chronological: return "calendar"
        case .duration: return "timer"
        case .status: return "checkmark.seal"
        }
    }
}

/// A dynamically segregated sub-folder ready to push another `UniversalBucketHubView` infinitely.
struct SegregatedSubFolder: Identifiable, Hashable, Sendable {
    let bucket: MediaBucket
    let itemCount: Int
    let totalBytes: Int64
    let estimatedReclaimableBytes: Int64
    let coverAssetID: String?

    var id: String { bucket.id }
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
    var filterYear: Int? = nil
    var filterMonth: Int? = nil
    var kind: MediaBucketKind = .subFolder
}

/// Off-main-thread dynamic segregation engine that slices ANY `MediaBucket`'s asset IDs
/// into bite-sized navigable sub-folders across Types & Quality, Size Tiers, Chronological
/// (Years or Months), Duration (videos), and Status (Unshrunk Bloat / Already Shrunk / Reviewed).
enum BucketSegregator {
    static func segregate(
        parentBucket: MediaBucket,
        assetIDs: [String],
        tab: BucketSegregationTab,
        metadataByID: [String: AssetMetadataRecord],
        reviewedIDs: Set<String>,
        compressedOutputIDs: Set<String>,
        hasVideos: Bool,
        hasPhotos: Bool
    ) async -> [SegregatedSubFolder] {
        await Task.detached(priority: .userInitiated) {
            guard !assetIDs.isEmpty else { return [] }

            var groups: [String: SubFolderAccumulator] = [:]
            let calendar = Calendar.current

            func add(
                key: String,
                title: String,
                subtitle: String,
                icon: String,
                accentHex: String,
                priority: Int,
                assetID: String,
                bytes: Int64,
                reclaim: Int64,
                filterYear: Int? = nil,
                filterMonth: Int? = nil,
                kind: MediaBucketKind = .subFolder
            ) {
                var acc = groups[key] ?? SubFolderAccumulator(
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
                acc.ids.append(assetID)
                acc.totalBytes += bytes
                acc.reclaimableBytes += reclaim
                groups[key] = acc
            }

            // Detect whether chronological tab should slice by Month (single year) or Year (multi-year)
            var distinctYears = Set<Int>()
            if tab == .chronological {
                for id in assetIDs {
                    if let ts = metadataByID[id]?.creationTimestamp {
                        distinctYears.insert(calendar.component(.year, from: Date(timeIntervalSince1970: ts)))
                        if distinctYears.count > 1 { break }
                    }
                }
            }
            let sliceByMonth = (parentBucket.filterYear != nil) || (distinctYears.count == 1)

            for id in assetIDs {
                let rec = metadataByID[id]
                let bytes = rec?.fileSizeBytes ?? 0
                let isShrunk = compressedOutputIDs.contains(id)
                let reclaim = rec?.estimatedReclaimableBytes(isAlreadyShrunk: isShrunk) ?? 0

                switch tab {
                case .subTypesAndQuality:
                    guard let rec else {
                        add(key: "unindexed", title: "Indexing Metadata…", subtitle: "Sizes loading in background", icon: "clock", accentHex: "#7A8CA8", priority: 99, assetID: id, bytes: bytes, reclaim: reclaim)
                        continue
                    }
                    if rec.isVideo {
                        if rec.isScreenRecording {
                            add(key: "vid_screenrec", title: "Screen Recordings", subtitle: "UI & RPReplay captures", icon: "record.circle.fill", accentHex: "#FF576B", priority: 1, assetID: id, bytes: bytes, reclaim: reclaim)
                        } else if rec.isSlomo || rec.isTimelapse {
                            add(key: "vid_slomo", title: "Slo-Mo & Time-Lapse", subtitle: "Specialty frame-rate clips", icon: "slowmo", accentHex: "#B578FF", priority: 8, assetID: id, bytes: bytes, reclaim: reclaim)
                        } else if rec.is4K && rec.isHighFPS {
                            add(key: "vid_4k60", title: "4K 60fps", subtitle: "Heaviest Ultra-HD clips", icon: "4k.tv.fill", accentHex: "#57DCFF", priority: 2, assetID: id, bytes: bytes, reclaim: reclaim)
                        } else if rec.is4K {
                            add(key: "vid_4k30", title: "4K 30fps", subtitle: "Ultra-HD cinema clips", icon: "video.fill", accentHex: "#599EFF", priority: 3, assetID: id, bytes: bytes, reclaim: reclaim)
                        } else if rec.is2K {
                            add(key: "vid_2k", title: "2K / 1440p", subtitle: "Quad-HD clips", icon: "video.fill", accentHex: "#728CFF", priority: 4, assetID: id, bytes: bytes, reclaim: reclaim)
                        } else if rec.is1080p && rec.isHighFPS {
                            add(key: "vid_1080p60", title: "1080p 60fps", subtitle: "Smooth Full-HD clips", icon: "video.fill", accentHex: "#38D9B8", priority: 5, assetID: id, bytes: bytes, reclaim: reclaim)
                        } else if rec.is1080p {
                            add(key: "vid_1080p30", title: "1080p 30fps", subtitle: "Standard Full-HD clips", icon: "video.fill", accentHex: "#47E08A", priority: 6, assetID: id, bytes: bytes, reclaim: reclaim)
                        } else {
                            add(key: "vid_720", title: "720p & Below", subtitle: "Compact & legacy clips", icon: "film", accentHex: "#8D99AE", priority: 7, assetID: id, bytes: bytes, reclaim: reclaim)
                        }
                    } else {
                        if rec.isRAW {
                            add(key: "pho_raw", title: "ProRAW / DNG", subtitle: "Uncompressed camera RAW", icon: "camera.aperture", accentHex: "#FFB83D", priority: 10, assetID: id, bytes: bytes, reclaim: reclaim)
                        } else if rec.isPNG {
                            add(key: "pho_png", title: "PNG / Lossless", subtitle: "Heavy uncompressed captures", icon: "doc.richtext.fill", accentHex: "#FF8F3D", priority: 11, assetID: id, bytes: bytes, reclaim: reclaim)
                        } else if rec.megapixels > 12 {
                            add(key: "pho_highres", title: "High-Res (>12 MP)", subtitle: "24 MP & 48 MP camera shots", icon: "photo.fill", accentHex: "#57DCFF", priority: 12, assetID: id, bytes: bytes, reclaim: reclaim)
                        } else if rec.isLivePhoto {
                            add(key: "pho_live", title: "Live Photos", subtitle: "Motion photo bundles", icon: "livephoto", accentHex: "#FFCE47", priority: 14, assetID: id, bytes: bytes, reclaim: reclaim)
                        } else {
                            add(key: "pho_std", title: "Standard Photos", subtitle: "≤12 MP still images", icon: "photo", accentHex: "#38D9B8", priority: 13, assetID: id, bytes: bytes, reclaim: reclaim)
                        }
                    }

                case .sizeTiers:
                    let useVideoTiers = (rec?.isVideo == true) || (hasVideos && !hasPhotos)
                    if useVideoTiers {
                        if bytes >= 500_000_000 {
                            add(key: "sz_v_monster", title: "Monsters (>500 MB)", subtitle: "Single-clip storage hogs", icon: "flame.fill", accentHex: "#FF576B", priority: 1, assetID: id, bytes: bytes, reclaim: reclaim)
                        } else if bytes >= 100_000_000 {
                            add(key: "sz_v_heavy", title: "Heavy (100–500 MB)", subtitle: "Large movies & recordings", icon: "externaldrive.fill", accentHex: "#FF8F3D", priority: 2, assetID: id, bytes: bytes, reclaim: reclaim)
                        } else if bytes >= 25_000_000 {
                            add(key: "sz_v_med", title: "Medium (25–100 MB)", subtitle: "Everyday camera clips", icon: "film.fill", accentHex: "#57DCFF", priority: 3, assetID: id, bytes: bytes, reclaim: reclaim)
                        } else {
                            add(key: "sz_v_compact", title: "Compact (<25 MB)", subtitle: "Short & iCloud clips", icon: "video", accentHex: "#47E08A", priority: 4, assetID: id, bytes: bytes, reclaim: reclaim)
                        }
                    } else {
                        if bytes >= 15_000_000 {
                            add(key: "sz_p_huge", title: "Huge (>15 MB)", subtitle: "ProRAW & giant captures", icon: "flame.fill", accentHex: "#FFB83D", priority: 1, assetID: id, bytes: bytes, reclaim: reclaim)
                        } else if bytes >= 5_000_000 {
                            add(key: "sz_p_heavy", title: "Heavy (5–15 MB)", subtitle: "48 MP & lossless PNGs", icon: "externaldrive.fill", accentHex: "#FF8F3D", priority: 2, assetID: id, bytes: bytes, reclaim: reclaim)
                        } else if bytes >= 2_000_000 {
                            add(key: "sz_p_med", title: "Medium (2–5 MB)", subtitle: "Detailed stills & screenshots", icon: "photo.fill", accentHex: "#57DCFF", priority: 3, assetID: id, bytes: bytes, reclaim: reclaim)
                        } else {
                            add(key: "sz_p_light", title: "Light (<2 MB)", subtitle: "Lean HEIC & small saves", icon: "photo", accentHex: "#47E08A", priority: 4, assetID: id, bytes: bytes, reclaim: reclaim)
                        }
                    }

                case .chronological:
                    if let ts = rec?.creationTimestamp {
                        let date = Date(timeIntervalSince1970: ts)
                        let comps = calendar.dateComponents([.year, .month], from: date)
                        let year = comps.year ?? 2026
                        let month = comps.month ?? 1
                        if sliceByMonth {
                            let title = "\(TimeFilter.fullMonthName(month)) \(year)"
                            let key = String(format: "ym_%04d_%02d", year, month)
                            let prio = -(year * 100 + month)
                            add(key: key, title: title, subtitle: "Monthly slice", icon: "calendar", accentHex: "#57DCFF", priority: prio, assetID: id, bytes: bytes, reclaim: reclaim, filterYear: year, filterMonth: month, kind: .yearMonth)
                        } else {
                            let key = "yr_\(year)"
                            add(key: key, title: "\(year)", subtitle: "Tap to drill into months", icon: "calendar", accentHex: "#599EFF", priority: -year, assetID: id, bytes: bytes, reclaim: reclaim, filterYear: year, kind: .year)
                        }
                    } else {
                        add(key: "yr_unknown", title: "Unknown Date", subtitle: "No creation date", icon: "calendar.badge.exclamationmark", accentHex: "#8D99AE", priority: 999_999, assetID: id, bytes: bytes, reclaim: reclaim)
                    }

                case .duration:
                    guard let rec, rec.isVideo else { continue }
                    let dur = rec.duration
                    if dur >= 300 {
                        add(key: "dur_long", title: "Long (>5 min)", subtitle: "Movies, lectures & long recordings", icon: "hourglass", accentHex: "#FF576B", priority: 1, assetID: id, bytes: bytes, reclaim: reclaim)
                    } else if dur >= 60 {
                        add(key: "dur_med", title: "Medium (1–5 min)", subtitle: "Full songs & full clips", icon: "timer", accentHex: "#FF8F3D", priority: 2, assetID: id, bytes: bytes, reclaim: reclaim)
                    } else if dur >= 15 {
                        add(key: "dur_short", title: "Short (15s–1 min)", subtitle: "Social & everyday clips", icon: "stopwatch", accentHex: "#57DCFF", priority: 3, assetID: id, bytes: bytes, reclaim: reclaim)
                    } else {
                        add(key: "dur_quick", title: "Quick Clips (<15s)", subtitle: "Snippets & quick bursts", icon: "bolt.fill", accentHex: "#47E08A", priority: 4, assetID: id, bytes: bytes, reclaim: reclaim)
                    }

                case .status:
                    if isShrunk {
                        add(key: "st_shrunk", title: "Already Shrunk by SwipeClean ✓", subtitle: "Optimized copies tracked safely", icon: "checkmark.seal.fill", accentHex: "#38E090", priority: 2, assetID: id, bytes: bytes, reclaim: 0)
                    } else if reclaim > 0 {
                        add(key: "st_bloat", title: "High-Bloat Candidates (Unshrunk)", subtitle: "Best targets for immediate GB savings", icon: "sparkles", accentHex: "#FF576B", priority: 1, assetID: id, bytes: bytes, reclaim: reclaim)
                    }
                    if reviewedIDs.contains(id) {
                        add(key: "st_reviewed", title: "Reviewed", subtitle: "Already swiped in this bucket", icon: "checkmark.circle", accentHex: "#599EFF", priority: 4, assetID: id, bytes: bytes, reclaim: reclaim)
                    } else {
                        add(key: "st_unreviewed", title: "Unreviewed", subtitle: "Remaining to swipe", icon: "circle.dashed", accentHex: "#FFCE47", priority: 3, assetID: id, bytes: bytes, reclaim: reclaim)
                    }
                }
            }

            return groups.values
                .filter { !$0.ids.isEmpty }
                .sorted { lhs, rhs in
                    if lhs.sortPriority != rhs.sortPriority {
                        return lhs.sortPriority < rhs.sortPriority
                    }
                    return lhs.totalBytes > rhs.totalBytes
                }
                .map { acc in
                    let subBucket = MediaBucket(
                        id: "\(parentBucket.id)::\(tab.rawValue)::\(acc.key)",
                        title: acc.title,
                        subtitle: "\(parentBucket.title) • \(acc.subtitle)",
                        icon: acc.icon,
                        accentHex: acc.accentHex,
                        bucketKind: acc.kind,
                        assetIdentifiers: acc.ids,
                        albumIdentifier: parentBucket.albumIdentifier,
                        filterYear: acc.filterYear ?? parentBucket.filterYear,
                        filterMonth: acc.filterMonth ?? parentBucket.filterMonth
                    )
                    return SegregatedSubFolder(
                        bucket: subBucket,
                        itemCount: acc.ids.count,
                        totalBytes: acc.totalBytes,
                        estimatedReclaimableBytes: acc.reclaimableBytes,
                        coverAssetID: acc.ids.first
                    )
                }
        }.value
    }
}
