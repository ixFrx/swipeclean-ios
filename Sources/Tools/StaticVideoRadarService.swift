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
    case min5 = 300

    var id: Double { rawValue }

    var chipTitle: String {
        switch self {
        case .sec45: return L10n.t("≥ 45s")
        case .min1: return L10n.t("≥ 1 min")
        case .min2: return L10n.t("≥ 2 min")
        case .min5: return L10n.t("≥ 5 min")
        }
    }
}

enum StaticVideoKind: String, CaseIterable, Identifiable, Hashable, Sendable {
    case musicOrCover
    case slidesOrLecture

    var id: String { rawValue }

    var title: String {
        switch self {
        case .musicOrCover: return L10n.t("Music / Lyrics")
        case .slidesOrLecture: return L10n.t("Slides / Lectures")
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

enum StaticVideoMatchStyle: String, Hashable, Sendable {
    case pureStatic
    case lyricOrOverlay
    case stillWithSwap

    var badgeTitle: String {
        switch self {
        case .pureStatic: return L10n.t("Pure Static")
        case .lyricOrOverlay: return L10n.t("Lyrics / Overlay")
        case .stillWithSwap: return L10n.t("Static / Mid Swap")
        }
    }

    var systemImage: String {
        switch self {
        case .pureStatic: return "photo.fill"
        case .lyricOrOverlay: return "text.quote"
        case .stillWithSwap: return "rectangle.2.swap"
        }
    }
}

struct StaticVideoCandidate: Identifiable, Hashable, Sendable {
    let id: String // PHAsset.localIdentifier
    let kind: StaticVideoKind
    let matchStyle: StaticVideoMatchStyle
    let fileSizeBytes: Int64
    let duration: TimeInterval
    let creationDate: Date?
    let staticScorePercent: Int // 0...100
    let meanFrameDelta: Double
    let maxFrameDelta: Double
    let hasAudioTrack: Bool
    let isScreenRecording: Bool
    /// Compact JPEG-encoded inner-body 20% / 40% / 80% filmstrip frames (~3–6 KB each) so thumbnails skip blank fades.
    let startFrameJPEG: Data?
    let midFrameJPEG: Data?
    let endFrameJPEG: Data?

    var summaryTelemetryLine: String {
        let sizeText = fileSizeBytes > 0
            ? ByteSizeFormatter.format(fileSizeBytes)
            : L10n.t("Size pending")
        let durText = L10n.ltr(ByteSizeFormatter.formatDuration(duration))
        return L10n.f("%@%% static • %@ • %@", L10n.num(staticScorePercent), durText, sizeText)
    }
}

struct StaticVideoScanProgress: Sendable {
    let scanned: Int
    let total: Int
    let foundCount: Int
    let foundBytes: Int64
    let skippedCloudCount: Int
    let timedOutCloudCount: Int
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
    let timedOutCloudCount: Int
    let newlyComputedSizes: [String: Int64]
    let wasStoppedEarly: Bool
}

// MARK: - Sendable Wrappers & Timeout Gates

private struct SendableVideoFetchBox: @unchecked Sendable {
    let fetchResult: PHFetchResult<PHAsset>
}

private struct SendableStaticPHAssetBox: @unchecked Sendable {
    let asset: PHAsset
}

private struct SendableStaticAVBox: @unchecked Sendable {
    let avAsset: AVAsset
}

private struct SendableImageGeneratorBox: @unchecked Sendable {
    let generator: AVAssetImageGenerator
}

private struct SendableCGImageBox: @unchecked Sendable {
    let image: CGImage
}

private struct DecodedInnerFrame: Sendable {
    let fraction: Double
    let imageBox: SendableCGImageBox
}

private struct VideoInspectionPayload: Sendable {
    let hasAudio: Bool
    let frames: [DecodedInnerFrame]
}

private struct VideoAVFetchOutcome: Sendable {
    let avBox: SendableStaticAVBox?
    let isInCloud: Bool
    let timedOut: Bool
    let hadOtherError: Bool
}

private enum InspectionRaceOutcome: Sendable {
    case completed(VideoInspectionPayload)
    case timedOut
    case cancelled
}

private final class StaticVideoFetchGate: @unchecked Sendable {
    struct State: Sendable {
        var continuation: CheckedContinuation<VideoAVFetchOutcome, Never>?
        var requestID: PHImageRequestID = PHInvalidImageRequestID
        var timeoutTask: Task<Void, Never>?
        var isFinished: Bool = false
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func installContinuation(_ continuation: CheckedContinuation<VideoAVFetchOutcome, Never>) -> Bool {
        let alreadyFinished: Bool = lock.withLock { state in
            if state.isFinished { return true }
            state.continuation = continuation
            return false
        }
        if alreadyFinished {
            continuation.resume(
                returning: VideoAVFetchOutcome(avBox: nil, isInCloud: false, timedOut: false, hadOtherError: false)
            )
            return false
        }
        return true
    }

    func installRequestID(_ id: PHImageRequestID) {
        let shouldCancelImmediately: Bool = lock.withLock { state in
            if state.isFinished { return true }
            state.requestID = id
            return false
        }
        if shouldCancelImmediately && id != PHInvalidImageRequestID {
            PHImageManager.default().cancelImageRequest(id)
        }
    }

    func installTimeoutTask(_ task: Task<Void, Never>) {
        let shouldCancelImmediately: Bool = lock.withLock { state in
            if state.isFinished { return true }
            state.timeoutTask = task
            return false
        }
        if shouldCancelImmediately {
            task.cancel()
        }
    }

    func finish(avBox: SendableStaticAVBox?, isInCloud: Bool, hadOtherError: Bool) {
        let (cont, timeoutTask): (CheckedContinuation<VideoAVFetchOutcome, Never>?, Task<Void, Never>?) = lock.withLock { state in
            guard !state.isFinished else { return (nil, nil) }
            state.isFinished = true
            state.requestID = PHInvalidImageRequestID
            let c = state.continuation
            state.continuation = nil
            let t = state.timeoutTask
            state.timeoutTask = nil
            return (c, t)
        }
        timeoutTask?.cancel()
        cont?.resume(
            returning: VideoAVFetchOutcome(
                avBox: avBox,
                isInCloud: isInCloud,
                timedOut: false,
                hadOtherError: hadOtherError
            )
        )
    }

    func timeout() {
        let (cont, reqID): (CheckedContinuation<VideoAVFetchOutcome, Never>?, PHImageRequestID) = lock.withLock { state in
            guard !state.isFinished else { return (nil, PHInvalidImageRequestID) }
            state.isFinished = true
            let id = state.requestID
            state.requestID = PHInvalidImageRequestID
            state.timeoutTask = nil
            let c = state.continuation
            state.continuation = nil
            return (c, id)
        }
        if reqID != PHInvalidImageRequestID {
            PHImageManager.default().cancelImageRequest(reqID)
        }
        cont?.resume(
            returning: VideoAVFetchOutcome(avBox: nil, isInCloud: true, timedOut: true, hadOtherError: false)
        )
    }

    func cancel() {
        let (cont, reqID, timeoutTask): (
            CheckedContinuation<VideoAVFetchOutcome, Never>?,
            PHImageRequestID,
            Task<Void, Never>?
        ) = lock.withLock { state in
            let id = state.requestID
            state.requestID = PHInvalidImageRequestID
            let t = state.timeoutTask
            state.timeoutTask = nil
            guard !state.isFinished else { return (nil, id, t) }
            state.isFinished = true
            let c = state.continuation
            state.continuation = nil
            return (c, id, t)
        }
        timeoutTask?.cancel()
        if reqID != PHInvalidImageRequestID {
            PHImageManager.default().cancelImageRequest(reqID)
        }
        cont?.resume(
            returning: VideoAVFetchOutcome(avBox: nil, isInCloud: false, timedOut: false, hadOtherError: false)
        )
    }
}

private final class StaticInspectionTimeoutGate: @unchecked Sendable {
    struct State: Sendable {
        var continuation: CheckedContinuation<InspectionRaceOutcome, Never>?
        var workTask: Task<Void, Never>?
        var timerTask: Task<Void, Never>?
        var isFinished: Bool = false
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func installContinuation(_ continuation: CheckedContinuation<InspectionRaceOutcome, Never>) -> Bool {
        let alreadyFinished: Bool = lock.withLock { state in
            if state.isFinished { return true }
            state.continuation = continuation
            return false
        }
        if alreadyFinished {
            continuation.resume(returning: .cancelled)
            return false
        }
        return true
    }

    func installTasks(work: Task<Void, Never>, timer: Task<Void, Never>) {
        let shouldCancelImmediately: Bool = lock.withLock { state in
            if state.isFinished { return true }
            state.workTask = work
            state.timerTask = timer
            return false
        }
        if shouldCancelImmediately {
            work.cancel()
            timer.cancel()
        }
    }

    func finish(_ payload: VideoInspectionPayload) {
        let (cont, timer): (CheckedContinuation<InspectionRaceOutcome, Never>?, Task<Void, Never>?) = lock.withLock { state in
            guard !state.isFinished else { return (nil, nil) }
            state.isFinished = true
            let c = state.continuation
            let t = state.timerTask
            state.continuation = nil
            state.workTask = nil
            state.timerTask = nil
            return (c, t)
        }
        timer?.cancel()
        cont?.resume(returning: .completed(payload))
    }

    func timeout() {
        let (cont, work): (CheckedContinuation<InspectionRaceOutcome, Never>?, Task<Void, Never>?) = lock.withLock { state in
            guard !state.isFinished else { return (nil, nil) }
            state.isFinished = true
            let c = state.continuation
            let w = state.workTask
            state.continuation = nil
            state.workTask = nil
            state.timerTask = nil
            return (c, w)
        }
        work?.cancel()
        cont?.resume(returning: .timedOut)
    }

    func cancel() {
        let (cont, work, timer): (
            CheckedContinuation<InspectionRaceOutcome, Never>?,
            Task<Void, Never>?,
            Task<Void, Never>?
        ) = lock.withLock { state in
            let w = state.workTask
            let t = state.timerTask
            state.workTask = nil
            state.timerTask = nil
            guard !state.isFinished else { return (nil, w, t) }
            state.isFinished = true
            let c = state.continuation
            state.continuation = nil
            return (c, w, t)
        }
        work?.cancel()
        timer?.cancel()
        cont?.resume(returning: .cancelled)
    }
}

// MARK: - 8×8 Inner-Body Grid Stability Model

private struct StaticBlockCell: Sendable {
    let r: Double
    let g: Double
    let b: Double
    let luma: Double
}

private struct StaticFrameGrid: Sendable {
    /// 64 cells in row-major order (8×8 grid downscaled from a 64×64 RGBA bitmap).
    let blocks: [StaticBlockCell]
    let averageLuma: Double
}

private struct InnerPairMetrics: Sendable {
    let overallStableFraction: Double // fraction of all 64 blocks below threshold
    let borderStableFraction: Double  // fraction of 28 outer-perimeter blocks below threshold
    let meanRGBDelta: Double
    let meanLumaDelta: Double
    let globalLumaDrift: Double
    let passedOverallStability: Bool
    let passedBorderLock: Bool

    var isStaticBackground: Bool {
        passedOverallStability || passedBorderLock
    }
}

// MARK: - Static-Background Video Radar Service

/// Fade-proof, lyric-tolerant inner-body video analyzer catching song/lyric/album-cover videos
/// and static slide/lecture recordings using 4 inner frames (`20%`, `40%`, `60%`, `80%`) and
/// an 8×8 spatial block + outer-border stability check, with optional fast-proxy iCloud streaming,
/// per-video timeout guards, strict `autoreleasepool` memory hygiene, and instant cancellation.
enum StaticVideoRadarService {
    /// Per-video timeout budget when iCloud proxy streaming is enabled (seconds).
    private static let cloudPerVideoTimeoutSeconds: Double = 14.0
    /// Defensive per-video timeout budget for local-only assets (seconds).
    private static let localPerVideoTimeoutSeconds: Double = 10.0

    /// Instant zero-decode count of candidate videos matching the Year-Range Sniper + Min Duration.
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
        let allowCloud = includeCloudVideos
        let perVideoBudget = allowCloud ? cloudPerVideoTimeoutSeconds : localPerVideoTimeoutSeconds

        let worker: Task<StaticVideoScanResult, Error> = Task.detached(priority: .userInitiated) {
            let total = fetchBox.fetchResult.count
            guard total > 0 else {
                return StaticVideoScanResult(
                    items: [],
                    skippedCloudCount: 0,
                    timedOutCloudCount: 0,
                    newlyComputedSizes: [:],
                    wasStoppedEarly: false
                )
            }

            // Strictly inner-body sampling avoids 0–15% fade-ins and 85–100% fade-outs.
            let sampleFractions: [Double] = [0.20, 0.40, 0.60, 0.80]
            let activePhaseTitle = allowCloud
                ? L10n.t("Analyzing local & iCloud videos…")
                : L10n.t("Analyzing video timelines…")

            var foundItems: [StaticVideoCandidate] = []
            foundItems.reserveCapacity(min(total, 256))
            var newlyComputedSizes: [String: Int64] = [:]
            var foundBytes: Int64 = 0
            var skippedCloudCount = 0
            var timedOutCloudCount = 0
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

                let videoStartTime = CFAbsoluteTimeGetCurrent()
                let avFetch = await requestAVAssetWithTimeout(
                    for: asset,
                    includeCloud: allowCloud,
                    timeoutSeconds: perVideoBudget
                )
                if Task.isCancelled { throw CancellationError() }
                if stopToken.isStopped { break }

                guard let avBox = avFetch.avBox else {
                    if !allowCloud {
                        if avFetch.isInCloud || !avFetch.hadOtherError {
                            skippedCloudCount += 1
                        }
                    } else if avFetch.timedOut {
                        skippedCloudCount += 1
                        timedOutCloudCount += 1
                    } else if avFetch.isInCloud || avFetch.hadOtherError {
                        skippedCloudCount += 1
                    }

                    if allowCloud || scannedCount % 5 == 0 || i == total - 1 {
                        onProgress(
                            StaticVideoScanProgress(
                                scanned: scannedCount,
                                total: total,
                                foundCount: foundItems.count,
                                foundBytes: foundBytes,
                                skippedCloudCount: skippedCloudCount,
                                timedOutCloudCount: timedOutCloudCount,
                                phaseTitle: activePhaseTitle,
                                isCoolingDown: false
                            )
                        )
                    }
                    continue
                }

                let elapsed = CFAbsoluteTimeGetCurrent() - videoStartTime
                let remainingBudget = perVideoBudget - elapsed
                guard remainingBudget > 0.75 else {
                    if allowCloud {
                        skippedCloudCount += 1
                        timedOutCloudCount += 1
                    }
                    onProgress(
                        StaticVideoScanProgress(
                            scanned: scannedCount,
                            total: total,
                            foundCount: foundItems.count,
                            foundBytes: foundBytes,
                            skippedCloudCount: skippedCloudCount,
                            timedOutCloudCount: timedOutCloudCount,
                            phaseTitle: activePhaseTitle,
                            isCoolingDown: false
                        )
                    )
                    continue
                }

                let inspectionOutcome = await extractVideoInspectionWithTimeout(
                    avBox: avBox,
                    duration: dur,
                    fractions: sampleFractions,
                    timeoutSeconds: remainingBudget
                )
                if Task.isCancelled { throw CancellationError() }

                let payload: VideoInspectionPayload
                switch inspectionOutcome {
                case .completed(let data):
                    payload = data
                case .timedOut:
                    if allowCloud {
                        skippedCloudCount += 1
                        timedOutCloudCount += 1
                    }
                    onProgress(
                        StaticVideoScanProgress(
                            scanned: scannedCount,
                            total: total,
                            foundCount: foundItems.count,
                            foundBytes: foundBytes,
                            skippedCloudCount: skippedCloudCount,
                            timedOutCloudCount: timedOutCloudCount,
                            phaseTitle: activePhaseTitle,
                            isCoolingDown: false
                        )
                    )
                    continue
                case .cancelled:
                    if Task.isCancelled { throw CancellationError() }
                    continue
                }

                let hasAudio = payload.hasAudio
                let decodedFrames = payload.frames

                var candidate: StaticVideoCandidate?
                autoreleasepool {
                    guard decodedFrames.count >= 3 else { return }

                    var grids: [StaticFrameGrid] = []
                    grids.reserveCapacity(decodedFrames.count)
                    for frame in decodedFrames {
                        if let grid = makeFrameGrid64(cgImage: frame.imageBox.image) {
                            grids.append(grid)
                        }
                    }
                    guard grids.count >= 3 else { return }

                    var pairMetrics: [InnerPairMetrics] = []
                    pairMetrics.reserveCapacity(grids.count - 1)
                    for idx in 0..<(grids.count - 1) {
                        pairMetrics.append(compareFrameGrids(grids[idx], grids[idx + 1]))
                    }

                    let passingPairs = pairMetrics.filter(\.isStaticBackground)
                    // Require at least 2 of 3 consecutive inner pairs to pass (tolerates 1 light mid-video swap).
                    guard passingPairs.count >= 2 else { return }

                    let allMeanDelta = pairMetrics.map(\.meanRGBDelta).reduce(0.0, +) / Double(pairMetrics.count)
                    let allMaxDelta = pairMetrics.map(\.meanRGBDelta).max() ?? 1.0
                    guard allMeanDelta.isFinite && allMaxDelta.isFinite else { return }

                    let passingMeanOverall = passingPairs.map(\.overallStableFraction).reduce(0.0, +) / Double(passingPairs.count)
                    let passingMeanDelta = passingPairs.map(\.meanRGBDelta).reduce(0.0, +) / Double(passingPairs.count)

                    let matchStyle: StaticVideoMatchStyle
                    if passingPairs.count < pairMetrics.count {
                        matchStyle = .stillWithSwap
                    } else if passingMeanOverall >= 0.90 && passingMeanDelta < 0.025 {
                        matchStyle = .pureStatic
                    } else {
                        matchStyle = .lyricOrOverlay
                    }

                    // Compute accurate, informative stillness score (55–100%)
                    var passingScoreSum = 0.0
                    for pair in passingPairs {
                        let blockStability = max(pair.overallStableFraction, pair.borderStableFraction * 0.92)
                        let deltaQuality = max(0.0, min(1.0, 1.0 - (pair.meanRGBDelta * 3.5)))
                        passingScoreSum += (0.65 * blockStability) + (0.35 * deltaQuality)
                    }
                    let avgPassingScore = passingScoreSum / Double(passingPairs.count)
                    let consistencyRatio = Double(passingPairs.count) / Double(pairMetrics.count)
                    let combinedScore = (0.80 * avgPassingScore) + (0.20 * consistencyRatio)
                    let stillnessPct = combinedScore.isFinite
                        ? max(55, min(100, Int((combinedScore * 100.0).rounded())))
                        : 75

                    // Select 3 clear inner frames for the UI filmstrip: 20%, 40%, 80%
                    let earlyImage = decodedFrames[0].imageBox.image
                    let midImage = decodedFrames[1].imageBox.image
                    let lateImage = decodedFrames[decodedFrames.count - 1].imageBox.image

                    let isScreenRec = LibraryIndexEngine.isScreenRecordingAsset(
                        asset,
                        knownSmartAlbumIDs: knownScreenRecordingIDs
                    )
                    let midStats = RadarBitmapAnalyzer.analyzeContrastStats(cgImage: midImage)
                    let looksLikeWhiteSlide = midStats?.looksLikeWhiteDocument ?? false

                    let kind: StaticVideoKind
                    if isScreenRec || !hasAudio || looksLikeWhiteSlide {
                        kind = .slidesOrLecture
                    } else {
                        kind = .musicOrCover
                    }

                    let bytes: Int64
                    if let cached = cachedFileSizes[assetID], cached > 0 {
                        bytes = cached
                    } else {
                        let computed = LibraryIndexEngine.computeAssetByteSize(asset)
                        bytes = computed
                        if computed > 0 { newlyComputedSizes[assetID] = computed }
                    }

                    let startJPEG = encodeCompactThumbJPEG(earlyImage)
                    let midJPEG = encodeCompactThumbJPEG(midImage)
                    let endJPEG = encodeCompactThumbJPEG(lateImage)

                    candidate = StaticVideoCandidate(
                        id: assetID,
                        kind: kind,
                        matchStyle: matchStyle,
                        fileSizeBytes: bytes,
                        duration: dur,
                        creationDate: asset.creationDate,
                        staticScorePercent: stillnessPct,
                        meanFrameDelta: allMeanDelta,
                        maxFrameDelta: allMaxDelta,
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
                    let sortedSnapshot = foundItems.sorted { lhs, rhs in
                        if lhs.fileSizeBytes != rhs.fileSizeBytes { return lhs.fileSizeBytes > rhs.fileSizeBytes }
                        return lhs.duration > rhs.duration
                    }
                    onPartialItems(sortedSnapshot)
                }

                if allowCloud || scannedCount % 3 == 0 || i == total - 1 {
                    onProgress(
                        StaticVideoScanProgress(
                            scanned: scannedCount,
                            total: total,
                            foundCount: foundItems.count,
                            foundBytes: foundBytes,
                            skippedCloudCount: skippedCloudCount,
                            timedOutCloudCount: timedOutCloudCount,
                            phaseTitle: activePhaseTitle,
                            isCoolingDown: false
                        )
                    )

                    let snapScanned = scannedCount
                    let snapFoundCount = foundItems.count
                    let snapFoundBytes = foundBytes
                    let snapSkippedCloud = skippedCloudCount
                    let snapTimedOutCloud = timedOutCloudCount
                    await RadarThermalPacer.breatheIfNeeded(heavyWork: true) { cooling in
                        if cooling {
                            onProgress(
                                StaticVideoScanProgress(
                                    scanned: snapScanned,
                                    total: total,
                                    foundCount: snapFoundCount,
                                    foundBytes: snapFoundBytes,
                                    skippedCloudCount: snapSkippedCloud,
                                    timedOutCloudCount: snapTimedOutCloud,
                                    phaseTitle: L10n.t("Cooling down iPhone…"),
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
                timedOutCloudCount: timedOutCloudCount,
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

    // MARK: - Timeout-Guarded Asset & Inner-Body Frame Loading

    private static func requestAVAssetWithTimeout(
        for asset: PHAsset,
        includeCloud: Bool,
        timeoutSeconds: Double
    ) async -> VideoAVFetchOutcome {
        let assetBox = SendableStaticPHAssetBox(asset: asset)
        let gate = StaticVideoFetchGate()
        let timeoutNS = UInt64(max(1.0, timeoutSeconds) * 1_000_000_000.0)

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard gate.installContinuation(continuation) else { return }

                let options = PHVideoRequestOptions()
                options.isNetworkAccessAllowed = includeCloud
                options.deliveryMode = .fastFormat
                options.version = .current

                let timeoutTask = Task.detached(priority: .utility) {
                    try? await Task.sleep(nanoseconds: timeoutNS)
                    if !Task.isCancelled {
                        gate.timeout()
                    }
                }
                gate.installTimeoutTask(timeoutTask)

                let requestID = PHImageManager.default().requestAVAsset(
                    forVideo: assetBox.asset,
                    options: options
                ) { avAsset, _, info in
                    let inCloud = (info?[PHImageResultIsInCloudKey] as? Bool) ?? false
                    let hasError = info?[PHImageErrorKey] != nil
                    if let avAsset {
                        gate.finish(
                            avBox: SendableStaticAVBox(avAsset: avAsset),
                            isInCloud: inCloud,
                            hadOtherError: false
                        )
                    } else {
                        gate.finish(
                            avBox: nil,
                            isInCloud: inCloud,
                            hadOtherError: hasError && !inCloud
                        )
                    }
                }
                gate.installRequestID(requestID)
            }
        } onCancel: {
            gate.cancel()
        }
    }

    private static func extractVideoInspectionWithTimeout(
        avBox: SendableStaticAVBox,
        duration: TimeInterval,
        fractions: [Double],
        timeoutSeconds: Double
    ) async -> InspectionRaceOutcome {
        let gate = StaticInspectionTimeoutGate()
        let timeoutNS = UInt64(max(0.75, timeoutSeconds) * 1_000_000_000.0)

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard gate.installContinuation(continuation) else { return }

                let workTask = Task.detached(priority: .userInitiated) {
                    let payload = await extractInnerFramesAndAudio(
                        avBox: avBox,
                        duration: duration,
                        fractions: fractions
                    )
                    gate.finish(payload)
                }

                let timerTask = Task.detached(priority: .utility) {
                    try? await Task.sleep(nanoseconds: timeoutNS)
                    if !Task.isCancelled {
                        gate.timeout()
                    }
                }

                gate.installTasks(work: workTask, timer: timerTask)
            }
        } onCancel: {
            gate.cancel()
        }
    }

    private static func extractInnerFramesAndAudio(
        avBox: SendableStaticAVBox,
        duration: TimeInterval,
        fractions: [Double]
    ) async -> VideoInspectionPayload {
        guard duration.isFinite && duration > 0 else {
            return VideoInspectionPayload(hasAudio: false, frames: [])
        }

        let generator = AVAssetImageGenerator(asset: avBox.avAsset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 240, height: 240)
        // Fast keyframe tolerance kept strictly <= 4% of duration so 20%/40%/60%/80%
        // windows never overlap and never drift into 0–15% / 85–100% fades.
        let toleranceSeconds = min(4.0, max(1.0, duration * 0.04))
        let tolerance = CMTime(seconds: toleranceSeconds, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        let genBox = SendableImageGeneratorBox(generator: generator)

        return await withTaskCancellationHandler {
            if Task.isCancelled {
                return VideoInspectionPayload(hasAudio: false, frames: [])
            }

            let audioTracks = (try? await avBox.avAsset.loadTracks(withMediaType: .audio)) ?? []
            let hasAudio = !audioTracks.isEmpty

            var decoded: [DecodedInnerFrame] = []
            decoded.reserveCapacity(fractions.count)

            for frac in fractions {
                if Task.isCancelled { break }
                let sec = max(0, min(max(0, duration - 0.1), duration * frac))
                guard sec.isFinite else { continue }
                let cmTime = CMTime(seconds: sec, preferredTimescale: 600)
                if let result = try? await genBox.generator.image(at: cmTime) {
                    decoded.append(
                        DecodedInnerFrame(
                            fraction: frac,
                            imageBox: SendableCGImageBox(image: result.image)
                        )
                    )
                }
            }
            return VideoInspectionPayload(hasAudio: hasAudio, frames: decoded)
        } onCancel: {
            genBox.generator.cancelAllCGImageGeneration()
            avBox.avAsset.cancelLoading()
        }
    }

    // MARK: - 64×64 RGBA → 8×8 Block Stability Analysis

    /// Downscales a frame into a 64×64 RGBA bitmap and computes mean RGB + luma across an 8×8 grid (64 blocks).
    private nonisolated static func makeFrameGrid64(cgImage: CGImage) -> StaticFrameGrid? {
        let side = 64
        let bytesPerRow = side * 4
        var buffer = [UInt8](repeating: 0, count: side * side * 4)

        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                data: &buffer,
                width: side,
                height: side,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
              )
        else { return nil }

        ctx.interpolationQuality = .low
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))

        var blocks: [StaticBlockCell] = []
        blocks.reserveCapacity(64)
        let invBlockScale = 1.0 / (64.0 * 255.0)
        var totalLuma = 0.0

        for by in 0..<8 {
            let yStart = by * 8
            for bx in 0..<8 {
                let xStart = bx * 8
                var sumR = 0
                var sumG = 0
                var sumB = 0
                for py in yStart..<(yStart + 8) {
                    let rowBase = py * bytesPerRow
                    for px in xStart..<(xStart + 8) {
                        let offset = rowBase + (px * 4)
                        sumR += Int(buffer[offset])
                        sumG += Int(buffer[offset + 1])
                        sumB += Int(buffer[offset + 2])
                    }
                }
                let r = Double(sumR) * invBlockScale
                let g = Double(sumG) * invBlockScale
                let b = Double(sumB) * invBlockScale
                let luma = (0.299 * r) + (0.587 * g) + (0.114 * b)
                blocks.append(StaticBlockCell(r: r, g: g, b: b, luma: luma))
                totalLuma += luma
            }
        }

        let avgLuma = totalLuma / 64.0
        guard avgLuma.isFinite else { return nil }
        return StaticFrameGrid(blocks: blocks, averageLuma: avgLuma)
    }

    /// Evaluates an inner-body frame pair using both overall 8×8 stability (≥ 68% of 64 blocks)
    /// and outer-border lock (≥ 80% of 28 perimeter blocks with modest overall color/luma drift).
    private nonisolated static func compareFrameGrids(
        _ a: StaticFrameGrid,
        _ b: StaticFrameGrid
    ) -> InnerPairMetrics {
        guard a.blocks.count == 64, b.blocks.count == 64 else {
            return InnerPairMetrics(
                overallStableFraction: 0,
                borderStableFraction: 0,
                meanRGBDelta: 1,
                meanLumaDelta: 1,
                globalLumaDrift: 1,
                passedOverallStability: false,
                passedBorderLock: false
            )
        }

        let perChannelThreshold = 0.048 // ~12/255 per channel: absorbs compression noise, rejects real motion
        let overallStableMin = 0.68     // >= 68% of 64 blocks
        let borderStableMin = 0.80      // >= 80% of 28 outer-perimeter blocks
        let borderMaxMeanRGB = 0.11
        let borderMaxMeanLuma = 0.095
        let borderMaxGlobalLumaDrift = 0.08

        var stableAll = 0
        var stableBorder = 0
        var rgbDeltaSum = 0.0
        var lumaDeltaSum = 0.0

        for row in 0..<8 {
            let rowOffset = row * 8
            let isBorderRow = (row == 0 || row == 7)
            for col in 0..<8 {
                let idx = rowOffset + col
                let ca = a.blocks[idx]
                let cb = b.blocks[idx]

                let dr = abs(ca.r - cb.r)
                let dg = abs(ca.g - cb.g)
                let db = abs(ca.b - cb.b)
                let dl = abs(ca.luma - cb.luma)

                let isStaticBlock = dr < perChannelThreshold
                    && dg < perChannelThreshold
                    && db < perChannelThreshold
                if isStaticBlock {
                    stableAll += 1
                    if isBorderRow || col == 0 || col == 7 {
                        stableBorder += 1
                    }
                }

                rgbDeltaSum += (dr + dg + db) / 3.0
                lumaDeltaSum += dl
            }
        }

        let overallFraction = Double(stableAll) / 64.0
        let borderFraction = Double(stableBorder) / 28.0
        let meanRGBDelta = rgbDeltaSum / 64.0
        let meanLumaDelta = lumaDeltaSum / 64.0
        let globalLumaDrift = abs(a.averageLuma - b.averageLuma)

        let passedOverall = overallFraction >= overallStableMin
        let passedBorder = borderFraction >= borderStableMin
            && meanRGBDelta <= borderMaxMeanRGB
            && meanLumaDelta <= borderMaxMeanLuma
            && globalLumaDrift <= borderMaxGlobalLumaDrift

        return InnerPairMetrics(
            overallStableFraction: overallFraction,
            borderStableFraction: borderFraction,
            meanRGBDelta: meanRGBDelta.isFinite ? meanRGBDelta : 1.0,
            meanLumaDelta: meanLumaDelta.isFinite ? meanLumaDelta : 1.0,
            globalLumaDrift: globalLumaDrift.isFinite ? globalLumaDrift : 1.0,
            passedOverallStability: passedOverall,
            passedBorderLock: passedBorder
        )
    }

    private nonisolated static func encodeCompactThumbJPEG(_ cgImage: CGImage?) -> Data? {
        guard let cgImage else { return nil }
        return UIImage(cgImage: cgImage).jpegData(compressionQuality: 0.62)
    }
}
