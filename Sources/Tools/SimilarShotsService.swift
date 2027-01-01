import Accelerate
import CoreGraphics
import Foundation
import ImageIO
import Photos
import UIKit
import Vision
import os

// MARK: - Similar Shots Models

/// Feature-print similarity threshold presets for time-clustered burst/near-duplicate triage.
enum SimilarShotSensitivity: String, CaseIterable, Identifiable, Hashable, Sendable {
    case strict
    case balanced
    case relaxed

    var id: String { rawValue }

    var title: String {
        switch self {
        case .strict: return L10n.pick("Strict", ar: "دقيق")
        case .balanced: return L10n.pick("Balanced", ar: "متوازن")
        case .relaxed: return L10n.pick("Relaxed", ar: "واسع")
        }
    }

    var subtitle: String {
        switch self {
        case .strict: return L10n.pick("Nearly identical bursts (≤ 0.45)", ar: "لقطات شبه متطابقة (≤ 0.45)")
        case .balanced: return L10n.pick("Recommended bursts & angles (≤ 0.60)", ar: "موصى به للقطات المتتالية والزوايا (≤ 0.60)")
        case .relaxed: return L10n.pick("Broader same-moment shots (≤ 0.72)", ar: "نطاق أوسع للقطات نفس اللحظة (≤ 0.72)")
        }
    }

    /// `VNGenerateImageFeaturePrintRequestRevision2` distance cutoff.
    var maxFeatureDistance: Float {
        switch self {
        case .strict: return 0.45
        case .balanced: return 0.60
        case .relaxed: return 0.72
        }
    }
}

/// A single ranked candidate photo inside a time-clustered similar-shot group.
struct SimilarShotCandidate: Identifiable, Hashable, Sendable {
    let id: String // PHAsset.localIdentifier
    let creationDate: Date?
    let pixelWidth: Int
    let pixelHeight: Int
    let fileSizeBytes: Int64
    let isFavorite: Bool
    let isProtected: Bool
    let isBestShot: Bool
    /// Normalized composite quality score in `[0.0, 1.0]` (higher = sharper/better).
    let qualityScore: Double
    let aestheticsScore: Double?
    let faceQualityScore: Double?
    let laplacianVariance: Double
    let usedNeuralAesthetics: Bool

    /// Safety Lock: Favorited OR globally Keep-Safe protected photos are ALWAYS locked as Keep.
    var isLockedSafe: Bool {
        isFavorite || isProtected
    }

    var pixelArea: Int {
        max(0, pixelWidth) * max(0, pixelHeight)
    }

    var megapixelsLabel: String {
        guard pixelArea > 0 else { return "" }
        let mp = Double(pixelArea) / 1_000_000.0
        guard mp.isFinite && mp > 0 else { return "" }
        if mp >= 10 {
            return L10n.ltr("\(L10n.decimal(mp, places: 0)) MP")
        }
        return L10n.ltr("\(L10n.decimal(mp, places: 1)) MP")
    }

    var aspectRatio: CGFloat {
        guard pixelWidth > 0, pixelHeight > 0 else { return 1.0 }
        let ratio = CGFloat(pixelWidth) / CGFloat(pixelHeight)
        return ratio.isFinite && ratio > 0 ? ratio : 1.0
    }
}

/// A visually verified burst / near-duplicate cluster taken within a ±60-second chain.
struct SimilarShotCluster: Identifiable, Hashable, Sendable {
    let id: String
    let items: [SimilarShotCandidate]
    let anchorDate: Date?

    /// Default Keep IDs: Priority 1 (all Favorite/Protected) + top-ranked Best Shot.
    var defaultKeptIDs: Set<String> {
        var kept = Set<String>()
        for item in items where item.isLockedSafe || item.isBestShot {
            kept.insert(item.id)
        }
        if kept.isEmpty, let first = items.first {
            kept.insert(first.id)
        }
        return kept
    }

    /// Items that would be queued to Manual Trash by "Keep Best & Trash Rest" (NEVER Favorite or Protected!).
    var defaultTrashCandidates: [SimilarShotCandidate] {
        let kept = defaultKeptIDs
        return items.filter { !kept.contains($0.id) && !$0.isLockedSafe }
    }

    var totalBytes: Int64 {
        items.reduce(0) { $0 + max(0, $1.fileSizeBytes) }
    }

    var reclaimableBytes: Int64 {
        defaultTrashCandidates.reduce(0) { $0 + max(0, $1.fileSizeBytes) }
    }

    var lockedSafeCount: Int {
        items.filter(\.isLockedSafe).count
    }

    var formattedDateTime: String {
        guard let anchorDate else { return L10n.t("Unknown Date") }
        return L10n.formatDate(anchorDate, dateStyle: .medium, timeStyle: .short)
    }
}

/// Live incremental scan progress reported to `SimilarShotsView`.
struct SimilarShotsScanProgress: Sendable {
    let scannedGroups: Int
    let totalGroups: Int
    let totalPhotosInScope: Int
    let isolatedPhotosSkipped: Int
    let foundClusterCount: Int
    let reclaimableBytes: Int64
    let skippedCloudCount: Int
    let phaseTitle: String
    let isCoolingDown: Bool

    var fraction: Double {
        guard totalGroups > 0 else { return 0 }
        let ratio = Double(scannedGroups) / Double(totalGroups)
        return ratio.isFinite ? max(0, min(1, ratio)) : 0
    }
}

struct SimilarShotsScanResult: Sendable {
    let clusters: [SimilarShotCluster]
    let totalGroupsAnalyzed: Int
    let isolatedPhotosSkipped: Int
    let skippedCloudCount: Int
    let newlyComputedSizes: [String: Int64]
    let wasStoppedEarly: Bool
    let usedIOS18NeuralEngine: Bool
}

// MARK: - Sendable Wrappers

private struct SendableSimilarFetchBox: @unchecked Sendable {
    let fetchResult: PHFetchResult<PHAsset>
}

private struct SendableSimilarAssetBox: @unchecked Sendable {
    let asset: PHAsset
}

struct SendableSimilarUIImageBox: @unchecked Sendable {
    let image: UIImage
}

// MARK: - Cancellation-Safe, Resume-Once Display Image Loader (~1600px for Compare Stage)

/// Deadlock-free, resume-once `PHImageManager.requestImage` loader using `OSAllocatedUnfairLock`
/// for loading crisp ~1600px display-resolution images inside the Synchronized Zoom Compare Stage.
enum SimilarShotStageImageLoader {
    private final class ImageRequestGate: @unchecked Sendable {
        struct State: Sendable {
            var continuation: CheckedContinuation<SendableSimilarUIImageBox?, Never>?
            var requestID: PHImageRequestID = PHInvalidImageRequestID
            var isFinished: Bool = false
        }

        private let lock = OSAllocatedUnfairLock(initialState: State())

        func installContinuation(_ continuation: CheckedContinuation<SendableSimilarUIImageBox?, Never>) -> Bool {
            let alreadyFinished: Bool = lock.withLock { state in
                if state.isFinished { return true }
                state.continuation = continuation
                return false
            }
            if alreadyFinished {
                continuation.resume(returning: nil)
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

        func finish(with box: SendableSimilarUIImageBox?) {
            let cont: CheckedContinuation<SendableSimilarUIImageBox?, Never>? = lock.withLock { state in
                guard !state.isFinished else { return nil }
                state.isFinished = true
                state.requestID = PHInvalidImageRequestID
                let c = state.continuation
                state.continuation = nil
                return c
            }
            cont?.resume(returning: box)
        }

        func cancel() {
            let (cont, reqID): (CheckedContinuation<SendableSimilarUIImageBox?, Never>?, PHImageRequestID) = lock.withLock { state in
                let id = state.requestID
                state.requestID = PHInvalidImageRequestID
                guard !state.isFinished else { return (nil, id) }
                state.isFinished = true
                let c = state.continuation
                state.continuation = nil
                return (c, id)
            }
            if reqID != PHInvalidImageRequestID {
                PHImageManager.default().cancelImageRequest(reqID)
            }
            cont?.resume(returning: nil)
        }
    }

    static func loadDisplayImageBox(
        for assetID: String,
        maxDimension: CGFloat = 1600,
        allowNetwork: Bool = true
    ) async -> SendableSimilarUIImageBox? {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [assetID], options: nil).firstObject else {
            return nil
        }
        let assetBox = SendableSimilarAssetBox(asset: asset)
        let clampedMax = max(256, min(3200, maxDimension.isFinite ? maxDimension : 1600))
        let targetSize = CGSize(width: clampedMax, height: clampedMax)
        let gate = ImageRequestGate()

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard gate.installContinuation(continuation) else { return }

                let options = PHImageRequestOptions()
                options.deliveryMode = .highQualityFormat
                options.resizeMode = .exact
                options.isNetworkAccessAllowed = allowNetwork
                options.isSynchronous = false

                let requestID = PHImageManager.default().requestImage(
                    for: assetBox.asset,
                    targetSize: targetSize,
                    contentMode: .aspectFit,
                    options: options
                ) { image, info in
                    let isCancelled = (info?[PHImageCancelledKey] as? Bool) ?? false
                    if isCancelled {
                        gate.finish(with: nil)
                        return
                    }
                    let isDegraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                    if isDegraded && image != nil {
                        return
                    }
                    if let image {
                        gate.finish(with: SendableSimilarUIImageBox(image: image))
                    } else {
                        gate.finish(with: nil)
                    }
                }
                gate.installRequestID(requestID)
            }
        } onCancel: {
            gate.cancel()
        }
    }

    static func loadDisplayImage(
        for assetID: String,
        maxDimension: CGFloat = 1600,
        allowNetwork: Bool = true
    ) async -> UIImage? {
        await loadDisplayImageBox(for: assetID, maxDimension: maxDimension, allowNetwork: allowNetwork)?.image
    }
}

// MARK: - Time-Clustered Similar Shots Service

/// Fast O(N) time-clustered "Similar Shot" detector:
/// 1. Fetches photos in the selected `RadarYearFilter` sorted chronologically (`creationDate` ascending),
///    excluding items already queued in `trashQueue` or deleted.
/// 2. Chains consecutive photos taken within **±60 seconds** of the previous photo, immediately skipping
///    all isolated single shots before decoding a single pixel.
/// 3. Inside each time group (size >= 2), decodes local ~512px thumbnails (`autoreleasepool` per item,
///    `isNetworkAccessAllowed = false` by default) and computes `VNGenerateImageFeaturePrintRequest` (Rev 2).
/// 4. Sub-clusters photos within the time window whose feature-print distance is `<= threshold` (default `0.60`),
///    discarding unrelated photos taken seconds apart.
/// 5. Ranks each cluster with **Priority 1 Safety Lock** (Favorites & `protectedAssetIDs` ALWAYS kept)
///    and **Priority 2 On-Device Quality** (iOS 18+ `VNCalculateImageAestheticsScoresRequest` +
///    `VNDetectFaceCaptureQualityRequest` + resolution/sharpness; iOS 17 Laplacian sharpness +
///    `VNDetectFaceCaptureQualityRequest` + resolution).
/// 6. Streams clusters incrementally with instant **Stop & Review** and thermal breathers.
enum SimilarShotsService {
    /// Maximum gap between consecutive shots in a chronological burst chain (±60 seconds).
    static let maxConsecutiveGapSeconds: TimeInterval = 60.0

    static var supportsIOS18NeuralAesthetics: Bool {
        if #available(iOS 18.0, *) {
            return true
        }
        return false
    }

    static func previewScopeCount(yearFilter: RadarYearFilter) -> Int {
        fetchScopedImagesChronological(yearFilter: yearFilter).count
    }

    static func fetchScopedImagesChronological(yearFilter: RadarYearFilter) -> PHFetchResult<PHAsset> {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        options.includeHiddenAssets = false
        options.includeAllBurstAssets = false
        options.predicate = yearFilter.makeDatePredicate()
        return PHAsset.fetchAssets(with: .image, options: options)
    }

    static func scan(
        yearFilter: RadarYearFilter,
        sensitivity: SimilarShotSensitivity,
        includeCloudThumbnails: Bool,
        excludedTrashOrDeletedIDs: Set<String>,
        protectedAssetIDs: Set<String>,
        cachedFileSizes: [String: Int64],
        stopToken: RadarStopToken,
        onProgress: @escaping @Sendable (SimilarShotsScanProgress) -> Void,
        onPartialClusters: @escaping @Sendable ([SimilarShotCluster]) -> Void
    ) async throws -> SimilarShotsScanResult {
        let fetchResult = fetchScopedImagesChronological(yearFilter: yearFilter)
        let fetchBox = SendableSimilarFetchBox(fetchResult: fetchResult)
        let threshold = sensitivity.maxFeatureDistance
        let isIOS18Available = supportsIOS18NeuralAesthetics

        let worker: Task<SimilarShotsScanResult, Error> = Task.detached(priority: .userInitiated) {
            let totalPhotos = fetchBox.fetchResult.count
            guard totalPhotos >= 2 else {
                return SimilarShotsScanResult(
                    clusters: [],
                    totalGroupsAnalyzed: 0,
                    isolatedPhotosSkipped: totalPhotos,
                    skippedCloudCount: 0,
                    newlyComputedSizes: [:],
                    wasStoppedEarly: false,
                    usedIOS18NeuralEngine: isIOS18Available
                )
            }

            // Phase 1: Pure metadata chronological ±60s grouping (zero pixel decodes!).
            onProgress(
                SimilarShotsScanProgress(
                    scannedGroups: 0,
                    totalGroups: 0,
                    totalPhotosInScope: totalPhotos,
                    isolatedPhotosSkipped: 0,
                    foundClusterCount: 0,
                    reclaimableBytes: 0,
                    skippedCloudCount: 0,
                    phaseTitle: L10n.pick("Grouping shots taken within ±60s…", ar: "تجميع اللقطات المتقاربة ضمن ±60 ثانية…"),
                    isCoolingDown: false
                )
            )

            var timeGroups: [[Int]] = []
            var currentGroup: [Int] = []
            var lastTimestamp: TimeInterval?
            var isolatedSkipped = 0

            var scanIdx = 0
            while scanIdx < totalPhotos {
                if Task.isCancelled { throw CancellationError() }
                if stopToken.isStopped { break }
                let end = min(scanIdx + 500, totalPhotos)
                autoreleasepool {
                    for i in scanIdx..<end {
                        let asset = fetchBox.fetchResult.object(at: i)
                        let assetID = asset.localIdentifier
                        if excludedTrashOrDeletedIDs.contains(assetID) { continue }
                        guard let date = asset.creationDate else {
                            isolatedSkipped += 1
                            continue
                        }
                        let ts = date.timeIntervalSince1970
                        guard ts.isFinite else {
                            isolatedSkipped += 1
                            continue
                        }

                        if let prev = lastTimestamp, abs(ts - prev) <= maxConsecutiveGapSeconds {
                            currentGroup.append(i)
                        } else {
                            if currentGroup.count >= 2 {
                                timeGroups.append(currentGroup)
                            } else if currentGroup.count == 1 {
                                isolatedSkipped += 1
                            }
                            currentGroup = [i]
                        }
                        lastTimestamp = ts
                    }
                }
                scanIdx = end
            }

            if currentGroup.count >= 2 {
                timeGroups.append(currentGroup)
            } else if currentGroup.count == 1 {
                isolatedSkipped += 1
            }

            if Task.isCancelled { throw CancellationError() }

            let totalGroups = timeGroups.count
            guard totalGroups > 0 else {
                return SimilarShotsScanResult(
                    clusters: [],
                    totalGroupsAnalyzed: 0,
                    isolatedPhotosSkipped: isolatedSkipped,
                    skippedCloudCount: 0,
                    newlyComputedSizes: [:],
                    wasStoppedEarly: stopToken.isStopped,
                    usedIOS18NeuralEngine: isIOS18Available
                )
            }

            // Process newest groups first so recent bursts stream to the user immediately!
            timeGroups.reverse()

            // Phase 2: Vision FeaturePrint + Sub-clustering + Best-Shot Ranking per time group
            let imageManager = PHImageManager.default()

            let fastThumbOptions = PHImageRequestOptions()
            fastThumbOptions.isSynchronous = true
            fastThumbOptions.deliveryMode = .fastFormat
            fastThumbOptions.resizeMode = .fast
            fastThumbOptions.isNetworkAccessAllowed = includeCloudThumbnails

            let crispThumbOptions = PHImageRequestOptions()
            crispThumbOptions.isSynchronous = true
            crispThumbOptions.deliveryMode = .highQualityFormat
            crispThumbOptions.resizeMode = .fast
            crispThumbOptions.isNetworkAccessAllowed = includeCloudThumbnails

            let analysisSize = CGSize(width: 512, height: 512)

            struct GroupMemberFeature {
                let fetchIndex: Int
                let assetID: String
                let creationDate: Date?
                let pixelWidth: Int
                let pixelHeight: Int
                let isFavorite: Bool
                let isProtected: Bool
                let laplacianVariance: Double
                let featurePrint: VNFeaturePrintObservation
            }

            var foundClusters: [SimilarShotCluster] = []
            foundClusters.reserveCapacity(min(totalGroups, 512))
            var newlyComputedSizes: [String: Int64] = [:]
            var totalReclaimableBytes: Int64 = 0
            var skippedCloudCount = 0
            var scannedGroups = 0
            var lastStreamedClusterCount = 0

            for (groupIdx, groupIndices) in timeGroups.enumerated() {
                if Task.isCancelled { throw CancellationError() }
                if stopToken.isStopped { break }

                var members: [GroupMemberFeature] = []
                members.reserveCapacity(groupIndices.count)

                for fetchIndex in groupIndices {
                    if Task.isCancelled { throw CancellationError() }
                    if stopToken.isStopped { break }

                    autoreleasepool {
                        let asset = fetchBox.fetchResult.object(at: fetchIndex)
                        let assetID = asset.localIdentifier
                        if excludedTrashOrDeletedIDs.contains(assetID) { return }

                        let decoded = loadLocalCGImage(
                            asset: asset,
                            imageManager: imageManager,
                            targetSize: analysisSize,
                            fastOptions: fastThumbOptions,
                            crispOptions: crispThumbOptions,
                            includeCloudThumbnails: includeCloudThumbnails
                        )

                        guard let cgImage = decoded.cgImage else {
                            if decoded.isCloudOnly && !includeCloudThumbnails {
                                skippedCloudCount += 1
                            }
                            return
                        }

                        // Run Vision FeaturePrint (Revision 2 on iOS 17+)
                        let fpRequest = VNGenerateImageFeaturePrintRequest()
                        fpRequest.revision = VNGenerateImageFeaturePrintRequestRevision2
                        let handler = VNImageRequestHandler(
                            cgImage: cgImage,
                            orientation: decoded.orientation,
                            options: [:]
                        )
                        do {
                            try handler.perform([fpRequest])
                        } catch {
                            return
                        }

                        guard let observation = fpRequest.results?.first else { return }

                        let lapVar = computeLaplacianSharpness(cgImage: cgImage) ?? 0.0
                        members.append(
                            GroupMemberFeature(
                                fetchIndex: fetchIndex,
                                assetID: assetID,
                                creationDate: asset.creationDate,
                                pixelWidth: asset.pixelWidth,
                                pixelHeight: asset.pixelHeight,
                                isFavorite: asset.isFavorite,
                                isProtected: protectedAssetIDs.contains(assetID),
                                laplacianVariance: lapVar,
                                featurePrint: observation
                            )
                        )
                    }
                }

                // Sub-cluster inside this ±60s group using Union-Find so unrelated shots are discarded.
                if members.count >= 2 && !stopToken.isStopped {
                    let count = members.count
                    var parent = Array(0..<count)

                    func find(_ x: Int) -> Int {
                        var curr = x
                        while parent[curr] != curr {
                            parent[curr] = parent[parent[curr]]
                            curr = parent[curr]
                        }
                        return curr
                    }

                    func unite(_ a: Int, _ b: Int) {
                        let ra = find(a)
                        let rb = find(b)
                        if ra != rb { parent[rb] = ra }
                    }

                    // Full pairwise for normal bursts (<= 40), bounded neighborhood for giant continuous shoots.
                    let window = count <= 40 ? count : 24
                    for i in 0..<(count - 1) {
                        let fpA = members[i].featurePrint
                        let upper = min(count, i + 1 + window)
                        for j in (i + 1)..<upper {
                            var distance: Float = Float.greatestFiniteMagnitude
                            do {
                                try fpA.computeDistance(&distance, to: members[j].featurePrint)
                                if distance.isFinite && distance <= threshold {
                                    unite(i, j)
                                }
                            } catch {
                                continue
                            }
                        }
                    }

                    var subGroups: [Int: [Int]] = [:]
                    for idx in 0..<count {
                        subGroups[find(idx), default: []].append(idx)
                    }

                    // Rank & emit every sub-cluster of size >= 2 that has at least 1 unlocked candidate.
                    for memberOffsets in subGroups.values where memberOffsets.count >= 2 {
                        let clusterMembers = memberOffsets.map { members[$0] }
                        // Skip clusters where EVERY photo is already Favorite or Protected (nothing trashable).
                        guard clusterMembers.contains(where: { !$0.isFavorite && !$0.isProtected }) else {
                            continue
                        }

                        // Compute per-candidate neural aesthetics / face quality scores inside autoreleasepool.
                        struct QualitySignals {
                            let aesthetics: Double?
                            let faceQuality: Double?
                            let usedNeural: Bool
                        }

                        var signalsByID: [String: QualitySignals] = [:]
                        var sizesByID: [String: Int64] = [:]

                        for member in clusterMembers {
                            autoreleasepool {
                                let asset = fetchBox.fetchResult.object(at: member.fetchIndex)
                                let id = member.assetID

                                if let cached = cachedFileSizes[id], cached > 0 {
                                    sizesByID[id] = cached
                                } else {
                                    let computed = LibraryIndexEngine.computeAssetByteSize(asset)
                                    sizesByID[id] = computed
                                    if computed > 0 { newlyComputedSizes[id] = computed }
                                }

                                let decoded = loadLocalCGImage(
                                    asset: asset,
                                    imageManager: imageManager,
                                    targetSize: analysisSize,
                                    fastOptions: fastThumbOptions,
                                    crispOptions: crispThumbOptions,
                                    includeCloudThumbnails: includeCloudThumbnails
                                )
                                guard let cg = decoded.cgImage else {
                                    signalsByID[id] = QualitySignals(aesthetics: nil, faceQuality: nil, usedNeural: false)
                                    return
                                }

                                if #available(iOS 18.0, *) {
                                    let s = evaluateQualityIOS18(cgImage: cg, orientation: decoded.orientation)
                                    signalsByID[id] = QualitySignals(
                                        aesthetics: s.aesthetics,
                                        faceQuality: s.faceQuality,
                                        usedNeural: s.usedNeural
                                    )
                                } else {
                                    let fq = evaluateFaceQualityIOS17(cgImage: cg, orientation: decoded.orientation)
                                    signalsByID[id] = QualitySignals(
                                        aesthetics: nil,
                                        faceQuality: fq,
                                        usedNeural: false
                                    )
                                }
                            }
                        }

                        let maxPixels = Double(max(1, clusterMembers.map { max(1, $0.pixelWidth * $0.pixelHeight) }.max() ?? 1))
                        let maxLap = max(0.0001, clusterMembers.map(\.laplacianVariance).max() ?? 0.0001)

                        struct ScoredMember {
                            let member: GroupMemberFeature
                            let bytes: Int64
                            let compositeScore: Double
                            let aesthetics: Double?
                            let faceQuality: Double?
                            let usedNeural: Bool
                        }

                        let scored: [ScoredMember] = clusterMembers.map { m in
                            let sig = signalsByID[m.assetID] ?? QualitySignals(aesthetics: nil, faceQuality: nil, usedNeural: false)
                            let normRes = max(0.0, min(1.0, Double(max(1, m.pixelWidth * m.pixelHeight)) / maxPixels))
                            let rawSharp = m.laplacianVariance / maxLap
                            let normSharp = rawSharp.isFinite ? max(0.0, min(1.0, rawSharp)) : 0.0

                            let composite: Double
                            if let aes = sig.aesthetics, aes.isFinite {
                                // Map Apple Aesthetics overallScore [-1.0, +1.0] -> [0.0, 1.0]
                                let normAes = max(0.0, min(1.0, (aes + 1.0) * 0.5))
                                if let fq = sig.faceQuality, fq.isFinite {
                                    let clampedFQ = max(0.0, min(1.0, fq))
                                    composite = (normAes * 0.42) + (clampedFQ * 0.30) + (normSharp * 0.18) + (normRes * 0.10)
                                } else {
                                    composite = (normAes * 0.52) + (normSharp * 0.33) + (normRes * 0.15)
                                }
                            } else {
                                // Native iOS 17 fallback (Laplacian sharpness + Face Capture Quality + resolution)
                                if let fq = sig.faceQuality, fq.isFinite {
                                    let clampedFQ = max(0.0, min(1.0, fq))
                                    composite = (normSharp * 0.45) + (clampedFQ * 0.35) + (normRes * 0.20)
                                } else {
                                    composite = (normSharp * 0.72) + (normRes * 0.28)
                                }
                            }

                            let safeScore = composite.isFinite ? max(0.0, min(1.0, composite)) : 0.0
                            return ScoredMember(
                                member: m,
                                bytes: sizesByID[m.assetID] ?? 0,
                                compositeScore: safeScore,
                                aesthetics: sig.aesthetics,
                                faceQuality: sig.faceQuality,
                                usedNeural: sig.usedNeural
                            )
                        }

                        // Priority 1: Safety Lock (Favorite / Protected ALWAYS first!)
                        // Priority 2: On-Device Composite Quality Score
                        let ranked = scored.sorted { lhs, rhs in
                            let lLocked = lhs.member.isFavorite || lhs.member.isProtected
                            let rLocked = rhs.member.isFavorite || rhs.member.isProtected
                            if lLocked != rLocked { return lLocked }
                            if abs(lhs.compositeScore - rhs.compositeScore) > 0.0001 {
                                return lhs.compositeScore > rhs.compositeScore
                            }
                            let lArea = lhs.member.pixelWidth * lhs.member.pixelHeight
                            let rArea = rhs.member.pixelWidth * rhs.member.pixelHeight
                            if lArea != rArea { return lArea > rArea }
                            return (lhs.member.creationDate ?? .distantPast) < (rhs.member.creationDate ?? .distantPast)
                        }

                        let candidates: [SimilarShotCandidate] = ranked.enumerated().map { idx, item in
                            SimilarShotCandidate(
                                id: item.member.assetID,
                                creationDate: item.member.creationDate,
                                pixelWidth: item.member.pixelWidth,
                                pixelHeight: item.member.pixelHeight,
                                fileSizeBytes: item.bytes,
                                isFavorite: item.member.isFavorite,
                                isProtected: item.member.isProtected,
                                isBestShot: idx == 0,
                                qualityScore: item.compositeScore,
                                aestheticsScore: item.aesthetics,
                                faceQualityScore: item.faceQuality,
                                laplacianVariance: item.member.laplacianVariance,
                                usedNeuralAesthetics: item.usedNeural
                            )
                        }

                        if let anchorID = candidates.first?.id {
                            let cluster = SimilarShotCluster(
                                id: anchorID,
                                items: candidates,
                                anchorDate: candidates.compactMap(\.creationDate).min()
                            )
                            foundClusters.append(cluster)
                            totalReclaimableBytes += cluster.reclaimableBytes
                        }
                    }
                }

                scannedGroups += 1

                if scannedGroups % 6 == 0 || groupIdx == totalGroups - 1 || foundClusters.count - lastStreamedClusterCount >= 3 {
                    if foundClusters.count > lastStreamedClusterCount {
                        lastStreamedClusterCount = foundClusters.count
                        onPartialClusters(foundClusters)
                    }

                    onProgress(
                        SimilarShotsScanProgress(
                            scannedGroups: scannedGroups,
                            totalGroups: totalGroups,
                            totalPhotosInScope: totalPhotos,
                            isolatedPhotosSkipped: isolatedSkipped,
                            foundClusterCount: foundClusters.count,
                            reclaimableBytes: totalReclaimableBytes,
                            skippedCloudCount: skippedCloudCount,
                            phaseTitle: isIOS18Available
                                ? L10n.pick("Matching bursts & scoring best shots…", ar: "مقارنة اللقطات واختيار الأفضل…")
                                : L10n.pick("Matching bursts & analyzing sharpness…", ar: "مقارنة اللقطات وفحص الوضوح…"),
                            isCoolingDown: false
                        )
                    )

                    let snapScannedGroups = scannedGroups
                    let snapIsolated = isolatedSkipped
                    let snapFoundClusters = foundClusters.count
                    let snapReclaimable = totalReclaimableBytes
                    let snapSkippedCloud = skippedCloudCount
                    await RadarThermalPacer.breatheIfNeeded(heavyWork: false) { cooling in
                        if cooling {
                            onProgress(
                                SimilarShotsScanProgress(
                                    scannedGroups: snapScannedGroups,
                                    totalGroups: totalGroups,
                                    totalPhotosInScope: totalPhotos,
                                    isolatedPhotosSkipped: snapIsolated,
                                    foundClusterCount: snapFoundClusters,
                                    reclaimableBytes: snapReclaimable,
                                    skippedCloudCount: snapSkippedCloud,
                                    phaseTitle: L10n.pick("Cooling down iPhone…", ar: "تبريد الآيفون مؤقتاً…"),
                                    isCoolingDown: true
                                )
                            )
                        }
                    }
                }
            }

            if Task.isCancelled { throw CancellationError() }

            // Sort largest reclaimable space first for fastest storage impact.
            foundClusters.sort { lhs, rhs in
                if lhs.reclaimableBytes != rhs.reclaimableBytes {
                    return lhs.reclaimableBytes > rhs.reclaimableBytes
                }
                return (lhs.anchorDate ?? .distantPast) > (rhs.anchorDate ?? .distantPast)
            }

            return SimilarShotsScanResult(
                clusters: foundClusters,
                totalGroupsAnalyzed: scannedGroups,
                isolatedPhotosSkipped: isolatedSkipped,
                skippedCloudCount: skippedCloudCount,
                newlyComputedSizes: newlyComputedSizes,
                wasStoppedEarly: stopToken.isStopped,
                usedIOS18NeuralEngine: isIOS18Available
            )
        }

        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    // MARK: - Local Thumbnail Decode Helper

    private nonisolated static func loadLocalCGImage(
        asset: PHAsset,
        imageManager: PHImageManager,
        targetSize: CGSize,
        fastOptions: PHImageRequestOptions,
        crispOptions: PHImageRequestOptions,
        includeCloudThumbnails: Bool
    ) -> (cgImage: CGImage?, orientation: CGImagePropertyOrientation, isCloudOnly: Bool) {
        var cgImage: CGImage?
        var cgOrientation: CGImagePropertyOrientation = .up
        var isCloudOnly = false

        imageManager.requestImage(
            for: asset,
            targetSize: targetSize,
            contentMode: .aspectFit,
            options: fastOptions
        ) { image, info in
            if let image, let cg = image.cgImage {
                cgImage = cg
                cgOrientation = RadarBitmapAnalyzer.cgImagePropertyOrientation(for: image.imageOrientation)
            } else if (info?[PHImageResultIsInCloudKey] as? Bool) == true {
                isCloudOnly = true
            }
        }

        let needsUpgrade: Bool = {
            if let cg = cgImage {
                return max(cg.width, cg.height) < 220
            }
            return !isCloudOnly
        }()

        if needsUpgrade {
            imageManager.requestImage(
                for: asset,
                targetSize: targetSize,
                contentMode: .aspectFit,
                options: crispOptions
            ) { image, info in
                if let image, let cg = image.cgImage {
                    cgImage = cg
                    cgOrientation = RadarBitmapAnalyzer.cgImagePropertyOrientation(for: image.imageOrientation)
                } else if (info?[PHImageResultIsInCloudKey] as? Bool) == true {
                    isCloudOnly = true
                }
            }
        }

        if let cg = cgImage,
           max(cg.width, cg.height) < 160,
           max(asset.pixelWidth, asset.pixelHeight) >= 400,
           !includeCloudThumbnails
        {
            return (nil, .up, true)
        }

        return (cgImage, cgOrientation, isCloudOnly)
    }

    // MARK: - On-Device Quality Scorers (iOS 18+ Neural Engine & iOS 17 Fallback)

    @available(iOS 18.0, *)
    private nonisolated static func evaluateQualityIOS18(
        cgImage: CGImage,
        orientation: CGImagePropertyOrientation
    ) -> (aesthetics: Double?, faceQuality: Double?, usedNeural: Bool) {
        let aestheticsRequest = VNCalculateImageAestheticsScoresRequest()
        let faceQualityRequest = VNDetectFaceCaptureQualityRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: orientation, options: [:])
        do {
            try handler.perform([aestheticsRequest, faceQualityRequest])
        } catch {
            let fq = evaluateFaceQualityIOS17(cgImage: cgImage, orientation: orientation)
            return (nil, fq, false)
        }

        let aestheticsScore: Double? = {
            guard let raw = aestheticsRequest.results?.first?.overallScore else { return nil }
            let val = Double(raw)
            return val.isFinite ? max(-1.0, min(1.0, val)) : nil
        }()

        let faceQuality = extractAverageFaceQuality(from: faceQualityRequest.results)
        return (aestheticsScore, faceQuality, aestheticsScore != nil)
    }

    private nonisolated static func evaluateFaceQualityIOS17(
        cgImage: CGImage,
        orientation: CGImagePropertyOrientation
    ) -> Double? {
        let faceQualityRequest = VNDetectFaceCaptureQualityRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: orientation, options: [:])
        guard (try? handler.perform([faceQualityRequest])) != nil else { return nil }
        return extractAverageFaceQuality(from: faceQualityRequest.results)
    }

    private nonisolated static func extractAverageFaceQuality(
        from observations: [VNFaceObservation]?
    ) -> Double? {
        guard let observations, !observations.isEmpty else { return nil }
        let values = observations
            .compactMap { $0.faceCaptureQuality.map { Double($0) } }
            .filter { $0.isFinite && $0 >= 0 && $0 <= 1 }
        guard !values.isEmpty else { return nil }
        // Blend mean and worst face so a blinking/blurry person in a group shot lowers the rank cleanly.
        let mean = values.reduce(0, +) / Double(values.count)
        let worst = values.min() ?? mean
        let blended = (mean * 0.65) + (worst * 0.35)
        return blended.isFinite ? max(0.0, min(1.0, blended)) : nil
    }

    // MARK: - Accelerate Laplacian Sharpness Variance (Zero NaN / Zero CoreImage Churn)

    private nonisolated static func computeLaplacianSharpness(cgImage: CGImage) -> Double? {
        let side = 128
        let pixelCount = side * side
        var grayBytes = [UInt8](repeating: 0, count: pixelCount)

        let graySpace = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(
            data: &grayBytes,
            width: side,
            height: side,
            bitsPerComponent: 8,
            bytesPerRow: side,
            space: graySpace,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else { return nil }

        ctx.interpolationQuality = .low
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))

        var rawFloats = [Float](repeating: 0, count: pixelCount)
        vDSP_vfltu8(grayBytes, 1, &rawFloats, 1, vDSP_Length(pixelCount))

        var normalized = [Float](repeating: 0, count: pixelCount)
        var inv255: Float = 1.0 / 255.0
        vDSP_vsmul(rawFloats, 1, &inv255, &normalized, 1, vDSP_Length(pixelCount))

        let lapKernel: [Float] = [
            0,  1, 0,
            1, -4, 1,
            0,  1, 0
        ]
        var laplacian = [Float](repeating: 0, count: pixelCount)
        let rowBytes = side * MemoryLayout<Float>.stride

        let convolveError: vImage_Error = normalized.withUnsafeMutableBufferPointer { srcPtr in
            laplacian.withUnsafeMutableBufferPointer { dstPtr in
                guard let srcBase = srcPtr.baseAddress, let dstBase = dstPtr.baseAddress else {
                    return vImage_Error(kvImageNullPointerArgument)
                }
                var srcBuf = vImage_Buffer(
                    data: srcBase,
                    height: vImagePixelCount(side),
                    width: vImagePixelCount(side),
                    rowBytes: rowBytes
                )
                var dstBuf = vImage_Buffer(
                    data: dstBase,
                    height: vImagePixelCount(side),
                    width: vImagePixelCount(side),
                    rowBytes: rowBytes
                )
                return vImageConvolve_PlanarF(
                    &srcBuf,
                    &dstBuf,
                    nil,
                    0,
                    0,
                    lapKernel,
                    3,
                    3,
                    0,
                    vImage_Flags(kvImageEdgeExtend)
                )
            }
        }

        guard convolveError == vImage_Error(kvImageNoError) else { return nil }

        var lapMeanF: Float = 0
        vDSP_meanv(laplacian, 1, &lapMeanF, vDSP_Length(pixelCount))

        var lapMeanSqF: Float = 0
        vDSP_measqv(laplacian, 1, &lapMeanSqF, vDSP_Length(pixelCount))

        let lapMean = Double(lapMeanF)
        let lapVar = max(0.0, Double(lapMeanSqF) - (lapMean * lapMean))
        return lapVar.isFinite ? lapVar : nil
    }
}
