import AVFoundation
import CoreGraphics
import Foundation
import Photos
import UIKit
import os

// MARK: - Static Video Radar Models

enum StaticVideoMinDuration: Double, CaseIterable, Identifiable, Hashable, Sendable {
    case sec45 = 45
    case min1 = 60
    case min2 = 120

    var id: Double { rawValue }

    var chipTitle: String {
        switch self {
        case .sec45: return L10n.pick("45s+", ar: "+45 ث")
        case .min1: return L10n.pick("1m+", ar: "+1 د")
        case .min2: return L10n.pick("2m+", ar: "+2 د")
        }
    }
}

enum StaticVideoKind: String, CaseIterable, Identifiable, Hashable, Sendable {
    case musicOrCover
    case slidesOrLecture

    var id: String { rawValue }

    var title: String {
        switch self {
        case .musicOrCover: return L10n.pick("Music / Cover", ar: "موسيقى / أغلفة")
        case .slidesOrLecture: return L10n.pick("Slides / Lectures", ar: "شرائح / محاضرات")
        }
    }

    var systemImage: String {
        switch self {
        case .musicOrCover: return "music.note.tv.fill"
        case .slidesOrLecture: return "rectangle.on.rectangle.angled"
        }
    }

    var accentHex: String {
        switch self {
        case .musicOrCover: return "#A870FF"
        case .slidesOrLecture: return "#57DCFF"
        }
    }
}

struct StaticVideoCandidate: Identifiable, Hashable, Sendable {
    let id: String // PHAsset.localIdentifier
    let kind: StaticVideoKind
    let fileSizeBytes: Int64
    let duration: TimeInterval
    let creationDate: Date?
    let staticScorePercent: Int // 0...100
    let meanFrameDelta: Double
    let maxFrameDelta: Double
    let hasAudioTrack: Bool
    let isScreenRecording: Bool
    /// Compact JPEG-encoded Start / Mid / End filmstrip frames (~3–6 KB each) for instant zero-lag row rendering.
    let startFrameJPEG: Data?
    let midFrameJPEG: Data?
    let endFrameJPEG: Data?

    var summaryTelemetryLine: String {
        let sizeText = fileSizeBytes > 0
            ? ByteSizeFormatter.format(fileSizeBytes)
            : L10n.pick("Size pending", ar: "الحجم قيد الحساب")
        return L10n.pick(
            "\(staticScorePercent)% static • \(ByteSizeFormatter.formatDuration(duration)) • \(sizeText)",
            ar: "ثبات \(staticScorePercent)% • \(ByteSizeFormatter.formatDuration(duration)) • \(sizeText)"
        )
    }
}

struct StaticVideoScanProgress: Sendable {
    let scanned: Int
    let total: Int
    let foundCount: Int
    let foundBytes: Int64
    let skippedCloudCount: Int
    let phaseTitle: String
    let isCoolingDown: Bool

    var fraction: Double {
        guard total > 0 else { return 0 }
        let ratio = Double(scanned) / Double(total)
        return ratio.isFinite ? max(0, min(1, ratio)) : 0
    }
}

struct StaticVideoScanResult: Sendable {
    let items: [StaticVideoCandidate]
    let skippedCloudCount: Int
    let newlyComputedSizes: [String: Int64]
    let wasStoppedEarly: Bool
}

// MARK: - Sendable Wrappers

private struct SendableVideoFetchBox: @unchecked Sendable {
    let fetchResult: PHFetchResult<PHAsset>
}

// MARK: - Static-Background Long Video Radar Service

/// Ultra-fast multi-frame timeline analyzer catching long music/lyric/album-cover videos
/// and static slide/lecture recordings hogging gigabytes — zero Neural Engine spikes,
/// zero iCloud storms by default, strict `autoreleasepool` and `OSAllocatedUnfairLock` guards.
enum StaticVideoRadarService {
    /// Instant zero-decode count of candidate long videos matching the Year-Range Sniper + Min Duration.
    static func previewScopeCount(
        yearFilter: RadarYearFilter,
        minDuration: StaticVideoMinDuration
    ) -> Int {
        fetchScopedVideos(yearFilter: yearFilter, minDuration: minDuration).count
    }

    static func fetchScopedVideos(
        yearFilter: RadarYearFilter,
        minDuration: StaticVideoMinDuration
    ) -> PHFetchResult<PHAsset> {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.includeHiddenAssets = false
        options.includeAllBurstAssets = false

        let durationPred = NSPredicate(format: "duration >= %f", minDuration.rawValue)
        if let datePred = yearFilter.makeDatePredicate() {
            options.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [durationPred, datePred])
        } else {
            options.predicate = durationPred
        }
        return PHAsset.fetchAssets(with: .video, options: options)
    }

    static func scan(
        yearFilter: RadarYearFilter,
        minDuration: StaticVideoMinDuration,
        includeCloudVideos: Bool,
        excludedAssetIDs: Set<String>,
        knownScreenRecordingIDs: Set<String>,
        cachedFileSizes: [String: Int64],
        stopToken: RadarStopToken,
        onProgress: @escaping @Sendable (StaticVideoScanProgress) -> Void,
        onPartialItems: @escaping @Sendable ([StaticVideoCandidate]) -> Void
    ) async throws -> StaticVideoScanResult {
        let fetchResult = fetchScopedVideos(yearFilter: yearFilter, minDuration: minDuration)
        let fetchBox = SendableVideoFetchBox(fetchResult: fetchResult)
        let minSeconds = minDuration.rawValue

        let worker: Task<StaticVideoScanResult, Error> = Task.detached(priority: .userInitiated) {
            let total = fetchBox.fetchResult.count
            guard total > 0 else {
                return StaticVideoScanResult(
                    items: [],
                    skippedCloudCount: 0,
                    newlyComputedSizes: [:],
                    wasStoppedEarly: false
                )
            }

            let sampleFractions: [Double] = [0.10, 0.26, 0.42, 0.58, 0.74, 0.90]
            var foundItems: [StaticVideoCandidate] = []
            foundItems.reserveCapacity(min(total, 256))
            var newlyComputedSizes: [String: Int64] = [:]
            var foundBytes: Int64 = 0
            var skippedCloudCount = 0
            var scannedCount = 0

            for i in 0..<total {
                if Task.isCancelled { throw CancellationError() }
                if stopToken.isStopped { break }

                let asset = fetchBox.fetchResult.object(at: i)
                let assetID = asset.localIdentifier
                scannedCount += 1

                // Automatic Safety Lock: skip Favorites, Keep Safe items, and Trash Queue
                guard !asset.isFavorite, !excludedAssetIDs.contains(assetID) else { continue }

                let dur = asset.duration
                guard dur.isFinite && dur >= minSeconds else { continue }

                let avFetch = await RadarAVAssetLoader.requestAVAsset(for: asset, includeCloud: includeCloudVideos)
                if Task.isCancelled { throw CancellationError() }
                guard let avBox = avFetch.avBox else {
                    if !includeCloudVideos && (avFetch.isInCloud || !avFetch.hadOtherError) {
                        skippedCloudCount += 1
                    }
                    if scannedCount % 5 == 0 || i == total - 1 {
                        onProgress(
                            StaticVideoScanProgress(
                                scanned: scannedCount,
                                total: total,
                                foundCount: foundItems.count,
                                foundBytes: foundBytes,
                                skippedCloudCount: skippedCloudCount,
                                phaseTitle: L10n.pick("Analyzing video timelines…", ar: "جارٍ تحليل الفيديوهات…"),
                                isCoolingDown: false
                            )
                        )
                    }
                    continue
                }

                let audioTracks = (try? await avBox.avAsset.loadTracks(withMediaType: .audio)) ?? []
                let hasAudio = !audioTracks.isEmpty

                // Extract 6 tiny keyframes (192×192, loose tolerance for instant keyframe decode)
                let extractedFrames = await extractTimelineFrames(
                    avAsset: avBox.avAsset,
                    duration: dur,
                    fractions: sampleFractions
                )

                var candidate: StaticVideoCandidate?
                autoreleasepool {
                    guard extractedFrames.count >= 4 else { return }

                    let isScreenRec = LibraryIndexEngine.isScreenRecordingAsset(
                        asset,
                        knownSmartAlbumIDs: knownScreenRecordingIDs
                    )

                    var grids: [[UInt8]] = []
                    grids.reserveCapacity(extractedFrames.count)
                    for cg in extractedFrames {
                        if let grid = RadarBitmapAnalyzer.downsampleRGB32(cgImage: cg) {
                            grids.append(grid)
                        }
                    }
                    guard grids.count >= 4 else { return }

                    var deltas: [Double] = []
                    deltas.reserveCapacity(grids.count - 1)
                    var nearStaticPairs = 0

                    for idx in 0..<(grids.count - 1) {
                        let d = RadarBitmapAnalyzer.normalizedRGBDelta(grids[idx], grids[idx + 1])
                        guard d.isFinite else { continue }
                        deltas.append(d)
                        if d < 0.028 {
                            nearStaticPairs += 1
                        }
                    }
                    guard !deltas.isEmpty else { return }

                    let meanDelta = deltas.reduce(0.0, +) / Double(deltas.count)
                    let maxDelta = deltas.max() ?? 1.0
                    guard meanDelta.isFinite && maxDelta.isFinite else { return }

                    let midIndex = extractedFrames.count / 2
                    let midStats = RadarBitmapAnalyzer.analyzeContrastStats(cgImage: extractedFrames[midIndex])
                    let midLooksLikeSlide = midStats?.looksLikeStudyOrSlideSurface ?? false

                    // Smart Classification: Music / Album Cover vs Slides / Lectures
                    let classifiedKind: StaticVideoKind?
                    if meanDelta < 0.035 && maxDelta < 0.080 && hasAudio && !isScreenRec {
                        classifiedKind = .musicOrCover
                    } else if meanDelta < 0.025 && maxDelta < 0.060 && hasAudio && !midLooksLikeSlide {
                        classifiedKind = .musicOrCover
                    } else if meanDelta < 0.075 && nearStaticPairs >= 3 {
                        classifiedKind = .slidesOrLecture
                    } else if isScreenRec && meanDelta < 0.095 && midLooksLikeSlide {
                        classifiedKind = .slidesOrLecture
                    } else if meanDelta < 0.035 && maxDelta < 0.080 && !hasAudio {
                        classifiedKind = .slidesOrLecture
                    } else {
                        classifiedKind = nil
                    }

                    guard let kind = classifiedKind else { return }

                    // Stillness score (0–100%), cleanly clamped and finite
                    let rawStillness = max(0.0, min(1.0, 1.0 - (meanDelta * 4.5)))
                    let stillnessPct = max(50, min(100, Int((rawStillness * 100.0).rounded())))

                    let bytes: Int64
                    if let cached = cachedFileSizes[assetID], cached > 0 {
                        bytes = cached
                    } else {
                        let computed = LibraryIndexEngine.computeAssetByteSize(asset)
                        bytes = computed
                        if computed > 0 { newlyComputedSizes[assetID] = computed }
                    }

                    // Encode compact Start • Mid • End filmstrip thumbnails (~3–5 KB each)
                    let startJPEG = encodeCompactThumbJPEG(extractedFrames.first)
                    let midJPEG = encodeCompactThumbJPEG(extractedFrames[midIndex])
                    let endJPEG = encodeCompactThumbJPEG(extractedFrames.last)

                    candidate = StaticVideoCandidate(
                        id: assetID,
                        kind: kind,
                        fileSizeBytes: bytes,
                        duration: dur,
                        creationDate: asset.creationDate,
                        staticScorePercent: stillnessPct,
                        meanFrameDelta: meanDelta,
                        maxFrameDelta: maxDelta,
                        hasAudioTrack: hasAudio,
                        isScreenRecording: isScreenRec,
                        startFrameJPEG: startJPEG,
                        midFrameJPEG: midJPEG,
                        endFrameJPEG: endJPEG
                    )
                }

                if let candidate {
                    foundItems.append(candidate)
                    foundBytes += max(0, candidate.fileSizeBytes)
                    // Stream incrementally sorted Largest File First
                    let sortedSnapshot = foundItems.sorted { lhs, rhs in
                        if lhs.fileSizeBytes != rhs.fileSizeBytes { return lhs.fileSizeBytes > rhs.fileSizeBytes }
                        return lhs.duration > rhs.duration
                    }
                    onPartialItems(sortedSnapshot)
                }

                if scannedCount % 3 == 0 || i == total - 1 {
                    onProgress(
                        StaticVideoScanProgress(
                            scanned: scannedCount,
                            total: total,
                            foundCount: foundItems.count,
                            foundBytes: foundBytes,
                            skippedCloudCount: skippedCloudCount,
                            phaseTitle: L10n.pick("Analyzing video timelines…", ar: "جارٍ تحليل الفيديوهات…"),
                            isCoolingDown: false
                        )
                    )

                    let snapScanned = scannedCount
                    let snapFoundCount = foundItems.count
                    let snapFoundBytes = foundBytes
                    let snapSkippedCloud = skippedCloudCount
                    await RadarThermalPacer.breatheIfNeeded(heavyWork: true) { cooling in
                        if cooling {
                            onProgress(
                                StaticVideoScanProgress(
                                    scanned: snapScanned,
                                    total: total,
                                    foundCount: snapFoundCount,
                                    foundBytes: snapFoundBytes,
                                    skippedCloudCount: snapSkippedCloud,
                                    phaseTitle: L10n.pick("Cooling down iPhone…", ar: "جارٍ تبريد الآيفون…"),
                                    isCoolingDown: true
                                )
                            )
                        }
                    }
                }
            }

            if Task.isCancelled { throw CancellationError() }

            foundItems.sort { lhs, rhs in
                if lhs.fileSizeBytes != rhs.fileSizeBytes { return lhs.fileSizeBytes > rhs.fileSizeBytes }
                return lhs.duration > rhs.duration
            }

            return StaticVideoScanResult(
                items: foundItems,
                skippedCloudCount: skippedCloudCount,
                newlyComputedSizes: newlyComputedSizes,
                wasStoppedEarly: stopToken.isStopped
            )
        }

        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    // MARK: - Helpers

    private static func extractTimelineFrames(
        avAsset: AVAsset,
        duration: TimeInterval,
        fractions: [Double]
    ) async -> [CGImage] {
        guard duration.isFinite && duration > 0 else { return [] }
        let generator = AVAssetImageGenerator(asset: avAsset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 192, height: 192)
        // Loose keyframe tolerance keeps decode blazing fast (<15 ms per video)
        let tolerance = CMTime(seconds: max(1.5, duration * 0.04), preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance

        var frames: [CGImage] = []
        frames.reserveCapacity(fractions.count)

        for frac in fractions {
            if Task.isCancelled { break }
            let sec = max(0, min(max(0, duration - 0.1), duration * frac))
            guard sec.isFinite else { continue }
            let cmTime = CMTime(seconds: sec, preferredTimescale: 600)
            if let result = try? await generator.image(at: cmTime) {
                frames.append(result.image)
            }
        }
        return frames
    }

    private nonisolated static func encodeCompactThumbJPEG(_ cgImage: CGImage?) -> Data? {
        guard let cgImage else { return nil }
        return UIImage(cgImage: cgImage).jpegData(compressionQuality: 0.62)
    }
}
