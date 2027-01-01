import Accelerate
import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Photos
import UIKit
import Vision
import os

// MARK: - Junk & Utility Photo Radar Models

enum JunkPhotoCategory: String, CaseIterable, Identifiable, Hashable, Sendable {
    case blurryAndDark
    case receiptsAndDocs

    var id: String { rawValue }

    var title: String {
        switch self {
        case .blurryAndDark: return L10n.pick("Blurry & Dark", ar: "ضبابية ومظلمة")
        case .receiptsAndDocs: return L10n.pick("Receipts & Docs", ar: "فواتير ومستندات")
        }
    }

    var systemImage: String {
        switch self {
        case .blurryAndDark: return "camera.metering.unknown"
        case .receiptsAndDocs: return "doc.text.viewfinder"
        }
    }

    var accentHex: String {
        switch self {
        case .blurryAndDark: return "#FF576B"
        case .receiptsAndDocs: return "#FFB83D"
        }
    }
}

enum JunkRadarSortMode: String, CaseIterable, Identifiable, Hashable, Sendable {
    case largestFirst
    case lowestScoreFirst

    var id: String { rawValue }

    var title: String {
        switch self {
        case .largestFirst: return L10n.pick("Largest First", ar: "الأكبر حجماً")
        case .lowestScoreFirst: return L10n.pick("Lowest Score", ar: "الأقل جودة")
        }
    }
}

struct JunkPhotoCandidate: Identifiable, Hashable, Sendable {
    let id: String // PHAsset.localIdentifier
    let category: JunkPhotoCategory
    let fileSizeBytes: Int64
    let creationDate: Date?
    /// Normalized quality score where lower = worse quality / higher clutter confidence.
    let qualityScore: Double
    let badgeText: String
    let reasonDetail: String
    let usedNeuralAesthetics: Bool
}

struct JunkScanProgress: Sendable {
    let scanned: Int
    let total: Int
    let foundBlurryDark: Int
    let foundReceiptsDocs: Int
    let foundBytes: Int64
    let skippedCloudCount: Int
    let phaseTitle: String
    let isCoolingDown: Bool

    var totalFound: Int { foundBlurryDark + foundReceiptsDocs }

    var fraction: Double {
        guard total > 0 else { return 0 }
        let ratio = Double(scanned) / Double(total)
        return ratio.isFinite ? max(0, min(1, ratio)) : 0
    }
}

struct JunkScanResult: Sendable {
    let items: [JunkPhotoCandidate]
    let skippedCloudCount: Int
    let newlyComputedSizes: [String: Int64]
    let wasStoppedEarly: Bool
    let usedIOS18NeuralEngine: Bool
}

// MARK: - Sendable Wrapper

private struct SendableJunkFetchBox: @unchecked Sendable {
    let fetchResult: PHFetchResult<PHAsset>
}

// MARK: - Junk & Utility Photo Radar Service

/// On-device Junk & Utility Photo Radar:
/// - **iOS 18+:** Runs `VNCalculateImageAestheticsScoresRequest` (`overallScore`, `isUtility`)
///   + `VNDetectFaceCaptureQualityRequest` + Accelerate luminance/sharpness metrics.
/// - **iOS 17 Fallback:** Uses Accelerate (`vImageConvolve_PlanarF` + `vDSP`) mean luminance,
///   contrast variance, and Laplacian sharpness variance + `VNDetectFaceCaptureQualityRequest`.
/// - Respects Year-Range Sniper, Global Keep-Safe + Favorites Safety Lock, `autoreleasepool` per item,
///   zero iCloud download storms by default, incremental streaming, and thermal breathers.
enum JunkRadarService {
    static var supportsIOS18NeuralAesthetics: Bool {
        if #available(iOS 18.0, *) {
            return true
        }
        return false
    }

    static func previewScopeCount(yearFilter: RadarYearFilter) -> Int {
        fetchScopedImages(yearFilter: yearFilter).count
    }

    static func fetchScopedImages(yearFilter: RadarYearFilter) -> PHFetchResult<PHAsset> {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.includeHiddenAssets = false
        options.includeAllBurstAssets = false
        options.predicate = yearFilter.makeDatePredicate()
        return PHAsset.fetchAssets(with: .image, options: options)
    }

    static func scan(
        yearFilter: RadarYearFilter,
        includeCloudThumbnails: Bool,
        excludedAssetIDs: Set<String>,
        cachedFileSizes: [String: Int64],
        stopToken: RadarStopToken,
        onProgress: @escaping @Sendable (JunkScanProgress) -> Void,
        onPartialItems: @escaping @Sendable ([JunkPhotoCandidate]) -> Void
    ) async throws -> JunkScanResult {
        let fetchResult = fetchScopedImages(yearFilter: yearFilter)
        let fetchBox = SendableJunkFetchBox(fetchResult: fetchResult)
        let isIOS18Available = supportsIOS18NeuralAesthetics

        let worker: Task<JunkScanResult, Error> = Task.detached(priority: .userInitiated) {
            let total = fetchBox.fetchResult.count
            guard total > 0 else {
                return JunkScanResult(
                    items: [],
                    skippedCloudCount: 0,
                    newlyComputedSizes: [:],
                    wasStoppedEarly: false,
                    usedIOS18NeuralEngine: isIOS18Available
                )
            }

            let imageManager = PHImageManager.default()
            let requestOptions = PHImageRequestOptions()
            requestOptions.isSynchronous = true
            requestOptions.deliveryMode = .fastFormat
            requestOptions.resizeMode = .fast
            requestOptions.isNetworkAccessAllowed = includeCloudThumbnails

            let fallbackCrispOptions = PHImageRequestOptions()
            fallbackCrispOptions.isSynchronous = true
            fallbackCrispOptions.deliveryMode = .highQualityFormat
            fallbackCrispOptions.resizeMode = .fast
            fallbackCrispOptions.isNetworkAccessAllowed = includeCloudThumbnails

            let targetSize = CGSize(width: 512, height: 512)

            var foundItems: [JunkPhotoCandidate] = []
            foundItems.reserveCapacity(min(total, 1_024))
            var newlyComputedSizes: [String: Int64] = [:]
            var blurryDarkCount = 0
            var receiptsDocsCount = 0
            var foundBytes: Int64 = 0
            var skippedCloudCount = 0
            var scannedCount = 0
            var lastStreamedCount = 0

            for i in 0..<total {
                if Task.isCancelled { throw CancellationError() }
                if stopToken.isStopped { break }

                autoreleasepool {
                    let asset = fetchBox.fetchResult.object(at: i)
                    let assetID = asset.localIdentifier
                    scannedCount += 1

                    // Automatic Safety Lock: Favorites, Keep Safe whitelist, and Trash Queue are strictly excluded
                    guard !asset.isFavorite, !excludedAssetIDs.contains(assetID) else { return }

                    var cgImage: CGImage?
                    var cgOrientation: CGImagePropertyOrientation = .up
                    var isInCloudOnly = false

                    imageManager.requestImage(
                        for: asset,
                        targetSize: targetSize,
                        contentMode: .aspectFit,
                        options: requestOptions
                    ) { image, info in
                        if let image, let cg = image.cgImage {
                            cgImage = cg
                            cgOrientation = RadarBitmapAnalyzer.cgImagePropertyOrientation(for: image.imageOrientation)
                        } else if (info?[PHImageResultIsInCloudKey] as? Bool) == true {
                            isInCloudOnly = true
                        }
                    }

                    if let cg = cgImage, max(cg.width, cg.height) < 220 {
                        imageManager.requestImage(
                            for: asset,
                            targetSize: targetSize,
                            contentMode: .aspectFit,
                            options: fallbackCrispOptions
                        ) { image, info in
                            if let image, let crisp = image.cgImage {
                                cgImage = crisp
                                cgOrientation = RadarBitmapAnalyzer.cgImagePropertyOrientation(for: image.imageOrientation)
                            } else if (info?[PHImageResultIsInCloudKey] as? Bool) == true {
                                isInCloudOnly = true
                            }
                        }
                    } else if cgImage == nil && !isInCloudOnly {
                        imageManager.requestImage(
                            for: asset,
                            targetSize: targetSize,
                            contentMode: .aspectFit,
                            options: fallbackCrispOptions
                        ) { image, info in
                            if let image, let cg = image.cgImage {
                                cgImage = cg
                                cgOrientation = RadarBitmapAnalyzer.cgImagePropertyOrientation(for: image.imageOrientation)
                            } else if (info?[PHImageResultIsInCloudKey] as? Bool) == true {
                                isInCloudOnly = true
                            }
                        }
                    }

                    guard let decodedCG = cgImage else {
                        if isInCloudOnly && !includeCloudThumbnails {
                            skippedCloudCount += 1
                        }
                        return
                    }

                    // Avoid falsely flagging crisp iCloud photos as blurry when only a tiny degraded cache thumbnail is local
                    if max(decodedCG.width, decodedCG.height) < 220
                        && max(asset.pixelWidth, asset.pixelHeight) >= 400
                        && !includeCloudThumbnails
                    {
                        skippedCloudCount += 1
                        return
                    }

                    let isScreenshot = asset.mediaSubtypes.contains(.photoScreenshot)
                    guard let accel = computeAccelerateSharpnessAndLuma(cgImage: decodedCG) else { return }

                    let classification: JunkClassification?
                    if #available(iOS 18.0, *) {
                        classification = classifyOnIOS18(
                            cgImage: decodedCG,
                            orientation: cgOrientation,
                            accel: accel,
                            isScreenshot: isScreenshot
                        )
                    } else {
                        classification = classifyOnIOS17Fallback(
                            cgImage: decodedCG,
                            orientation: cgOrientation,
                            accel: accel,
                            isScreenshot: isScreenshot
                        )
                    }

                    guard let match = classification else { return }

                    let bytes: Int64
                    if let cached = cachedFileSizes[assetID], cached > 0 {
                        bytes = cached
                    } else {
                        let computed = LibraryIndexEngine.computeAssetByteSize(asset)
                        bytes = computed
                        if computed > 0 { newlyComputedSizes[assetID] = computed }
                    }

                    let candidate = JunkPhotoCandidate(
                        id: assetID,
                        category: match.category,
                        fileSizeBytes: bytes,
                        creationDate: asset.creationDate,
                        qualityScore: match.qualityScore,
                        badgeText: match.badgeText,
                        reasonDetail: match.reasonDetail,
                        usedNeuralAesthetics: match.usedNeuralAesthetics
                    )
                    foundItems.append(candidate)
                    foundBytes += max(0, bytes)
                    switch match.category {
                    case .blurryAndDark: blurryDarkCount += 1
                    case .receiptsAndDocs: receiptsDocsCount += 1
                    }
                }

                if scannedCount % 20 == 0 || i == total - 1 {
                    if foundItems.count - lastStreamedCount >= 8 || (scannedCount % 100 == 0 && foundItems.count > lastStreamedCount) {
                        lastStreamedCount = foundItems.count
                        onPartialItems(foundItems)
                    }

                    onProgress(
                        JunkScanProgress(
                            scanned: scannedCount,
                            total: total,
                            foundBlurryDark: blurryDarkCount,
                            foundReceiptsDocs: receiptsDocsCount,
                            foundBytes: foundBytes,
                            skippedCloudCount: skippedCloudCount,
                            phaseTitle: isIOS18Available
                                ? L10n.pick("Scoring with Vision Neural Engine…", ar: "جارٍ التقييم بالمحرك العصبي…")
                                : L10n.pick("Analyzing sharpness & exposure…", ar: "جارٍ تحليل الحدة والإضاءة…"),
                            isCoolingDown: false
                        )
                    )

                    let snapScanned = scannedCount
                    let snapBlurry = blurryDarkCount
                    let snapReceipts = receiptsDocsCount
                    let snapBytes = foundBytes
                    let snapSkipped = skippedCloudCount
                    await RadarThermalPacer.breatheIfNeeded(heavyWork: false) { cooling in
                        if cooling {
                            onProgress(
                                JunkScanProgress(
                                    scanned: snapScanned,
                                    total: total,
                                    foundBlurryDark: snapBlurry,
                                    foundReceiptsDocs: snapReceipts,
                                    foundBytes: snapBytes,
                                    skippedCloudCount: snapSkipped,
                                    phaseTitle: L10n.pick("Cooling down iPhone…", ar: "جارٍ تبريد الآيفون…"),
                                    isCoolingDown: true
                                )
                            )
                        }
                    }
                }
            }

            if Task.isCancelled { throw CancellationError() }

            return JunkScanResult(
                items: foundItems,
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

    // MARK: - Classification Engines (iOS 18+ Neural Engine & Native iOS 17 Fallback)

    private struct JunkClassification {
        let category: JunkPhotoCategory
        let qualityScore: Double
        let badgeText: String
        let reasonDetail: String
        let usedNeuralAesthetics: Bool
    }

    private struct AccelerateMetrics {
        let meanLuminance: Double
        let luminanceStdDev: Double
        let laplacianVariance: Double
    }

    @available(iOS 18.0, *)
    private nonisolated static func classifyOnIOS18(
        cgImage: CGImage,
        orientation: CGImagePropertyOrientation,
        accel: AccelerateMetrics,
        isScreenshot: Bool
    ) -> JunkClassification? {
        // Fast catch for pitch-black / pocket shots before even touching Vision
        if accel.meanLuminance < 0.08 && accel.luminanceStdDev < 0.065 {
            let pct = Int((accel.meanLuminance * 100).rounded())
            return JunkClassification(
                category: .blurryAndDark,
                qualityScore: -1.0 + accel.meanLuminance,
                badgeText: L10n.pick("Dark", ar: "مظلمة"),
                reasonDetail: L10n.pick(
                    "Pitch-dark or pocket shot (\(pct)% brightness)",
                    ar: "صورة شديدة الظلمة أو لقطة جيب (سطوع \(pct)%)"
                ),
                usedNeuralAesthetics: true
            )
        }

        let aestheticsRequest = VNCalculateImageAestheticsScoresRequest()
        let faceQualityRequest = VNDetectFaceCaptureQualityRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: orientation, options: [:])
        do {
            try handler.perform([aestheticsRequest, faceQualityRequest])
        } catch {
            // Fall back cleanly if Vision declines a corrupt/unusual thumbnail
            return classifyOnIOS17Fallback(
                cgImage: cgImage,
                orientation: orientation,
                accel: accel,
                isScreenshot: isScreenshot
            )
        }

        guard let obs = aestheticsRequest.results?.first else {
            return classifyOnIOS17Fallback(
                cgImage: cgImage,
                orientation: orientation,
                accel: accel,
                isScreenshot: isScreenshot
            )
        }

        let rawScore = Double(obs.overallScore)
        let overallScore = rawScore.isFinite ? max(-1.0, min(1.0, rawScore)) : 0.0
        let isUtility = obs.isUtility

        let minFaceQuality: Double? = faceQualityRequest.results?
            .compactMap { $0.faceCaptureQuality.map { Double($0) } }
            .filter { $0.isFinite && $0 >= 0 }
            .min()

        // 1. Dark / Pocket & Blurry Shots
        if let fq = minFaceQuality, fq < 0.22 && overallScore < -0.05 && !isUtility {
            let pct = Int((fq * 100).rounded())
            return JunkClassification(
                category: .blurryAndDark,
                qualityScore: min(overallScore, -0.45),
                badgeText: L10n.pick("Blurry Face", ar: "وجه غير واضح"),
                reasonDetail: L10n.pick(
                    "Low face capture quality (\(pct)%) • Aesthetics \(formatScore(overallScore))",
                    ar: "وضوح الوجه منخفض (\(pct)%) • التقييم \(formatScore(overallScore))"
                ),
                usedNeuralAesthetics: true
            )
        }

        if !isScreenshot && accel.laplacianVariance < 0.00050 && overallScore < 0.05 && !isUtility {
            return JunkClassification(
                category: .blurryAndDark,
                qualityScore: min(overallScore, -0.40),
                badgeText: L10n.pick("Blurry", ar: "ضبابية"),
                reasonDetail: L10n.pick(
                    "Severely out-of-focus shot • Aesthetics \(formatScore(overallScore))",
                    ar: "صورة مهزوزة أو خارج التركيز • التقييم \(formatScore(overallScore))"
                ),
                usedNeuralAesthetics: true
            )
        }

        if !isUtility && overallScore < -0.35 {
            return JunkClassification(
                category: .blurryAndDark,
                qualityScore: overallScore,
                badgeText: L10n.pick("Low Quality", ar: "جودة منخفضة"),
                reasonDetail: L10n.pick(
                    "Neural Aesthetics score \(formatScore(overallScore))",
                    ar: "تقييم الجودة الذكي \(formatScore(overallScore))"
                ),
                usedNeuralAesthetics: true
            )
        }

        // 2. Receipts, Docs & Utility Snaps (never flag high-aesthetics normal photography)
        if isUtility && overallScore < 0.35 {
            return JunkClassification(
                category: .receiptsAndDocs,
                qualityScore: overallScore,
                badgeText: isScreenshot ? L10n.pick("Utility", ar: "مؤقتة") : L10n.pick("Receipt / Doc", ar: "فاتورة / مستند"),
                reasonDetail: isScreenshot
                    ? L10n.pick(
                        "Utility screenshot • Score \(formatScore(overallScore))",
                        ar: "لقطة شاشة مؤقتة • التقييم \(formatScore(overallScore))"
                    )
                    : L10n.pick(
                        "Receipt, label, or document snap • Score \(formatScore(overallScore))",
                        ar: "فاتورة أو ملصق أو مستند • التقييم \(formatScore(overallScore))"
                    ),
                usedNeuralAesthetics: true
            )
        }

        return nil
    }

    private nonisolated static func classifyOnIOS17Fallback(
        cgImage: CGImage,
        orientation: CGImagePropertyOrientation,
        accel: AccelerateMetrics,
        isScreenshot: Bool
    ) -> JunkClassification? {
        // 1. Pitch-black / accidental pocket shot
        if accel.meanLuminance < 0.08 && accel.luminanceStdDev < 0.065 {
            let pct = Int((accel.meanLuminance * 100).rounded())
            return JunkClassification(
                category: .blurryAndDark,
                qualityScore: -1.0 + accel.meanLuminance,
                badgeText: L10n.pick("Dark", ar: "مظلمة"),
                reasonDetail: L10n.pick(
                    "Pitch-dark or pocket shot (\(pct)% brightness)",
                    ar: "صورة شديدة الظلمة أو لقطة جيب (سطوع \(pct)%)"
                ),
                usedNeuralAesthetics: false
            )
        }

        // 2. Face capture quality check (native on iOS 13+) for blurry portraits
        if !isScreenshot {
            let faceReq = VNDetectFaceCaptureQualityRequest()
            let handler = VNImageRequestHandler(cgImage: cgImage, orientation: orientation, options: [:])
            if (try? handler.perform([faceReq])) != nil,
               let minFQ = faceReq.results?
                .compactMap({ $0.faceCaptureQuality.map { Double($0) } })
                .filter({ $0.isFinite && $0 >= 0 })
                .min(),
               minFQ < 0.20
            {
                let pct = Int((minFQ * 100).rounded())
                return JunkClassification(
                    category: .blurryAndDark,
                    qualityScore: -0.80 + minFQ,
                    badgeText: L10n.pick("Blurry Face", ar: "وجه غير واضح"),
                    reasonDetail: L10n.pick(
                        "Low face capture quality (\(pct)%)",
                        ar: "وضوح الوجه منخفض (\(pct)%)"
                    ),
                    usedNeuralAesthetics: false
                )
            }
        }

        // 3. Severe blur via Accelerate Laplacian variance (non-screenshot)
        if !isScreenshot && accel.laplacianVariance < 0.00055 && accel.luminanceStdDev > 0.045 {
            let score = max(-0.90, min(-0.35, -0.85 + (accel.laplacianVariance * 600.0)))
            return JunkClassification(
                category: .blurryAndDark,
                qualityScore: score,
                badgeText: L10n.pick("Blurry", ar: "ضبابية"),
                reasonDetail: L10n.pick("Low sharpness variance (heavily blurred)", ar: "حدة منخفضة جداً (ضبابية)"),
                usedNeuralAesthetics: false
            )
        }

        // 4. Receipts & Document snaps heuristic (bright paper background + crisp text edges + low color saturation)
        if let stats = RadarBitmapAnalyzer.analyzeContrastStats(cgImage: cgImage),
           stats.whiteBackgroundFraction >= 0.48,
           stats.crispEdgeFraction >= 0.022,
           stats.meanChroma <= 0.14
        {
            let score = max(-0.60, min(0.0, -stats.whiteBackgroundFraction * 0.5))
            return JunkClassification(
                category: .receiptsAndDocs,
                qualityScore: score,
                badgeText: isScreenshot ? L10n.pick("Utility", ar: "مؤقتة") : L10n.pick("Receipt / Doc", ar: "فاتورة / مستند"),
                reasonDetail: L10n.pick("High-contrast paper/document snap", ar: "صورة ورقة أو مستند"),
                usedNeuralAesthetics: false
            )
        }

        return nil
    }

    // MARK: - Accelerate (vImage + vDSP) Luminance, Contrast & Laplacian Sharpness

    private nonisolated static func computeAccelerateSharpnessAndLuma(cgImage: CGImage) -> AccelerateMetrics? {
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

        // Convert UInt8 [0..255] -> Float [0.0..1.0] via vDSP (separate input/output buffers for strict exclusivity)
        var rawFloats = [Float](repeating: 0, count: pixelCount)
        vDSP_vfltu8(grayBytes, 1, &rawFloats, 1, vDSP_Length(pixelCount))

        var normalized = [Float](repeating: 0, count: pixelCount)
        var inv255: Float = 1.0 / 255.0
        vDSP_vsmul(rawFloats, 1, &inv255, &normalized, 1, vDSP_Length(pixelCount))

        var meanLumaF: Float = 0
        vDSP_meanv(normalized, 1, &meanLumaF, vDSP_Length(pixelCount))

        var meanSqLumaF: Float = 0
        vDSP_measqv(normalized, 1, &meanSqLumaF, vDSP_Length(pixelCount))

        let meanLuma = Double(meanLumaF)
        let lumaVar = max(0.0, Double(meanSqLumaF) - (meanLuma * meanLuma))
        let lumaStdDev = lumaVar.isFinite ? sqrt(lumaVar) : 0.0

        // 3×3 Discrete Laplacian convolution via vImageConvolve_PlanarF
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

        guard meanLuma.isFinite, lumaStdDev.isFinite, lapVar.isFinite else { return nil }
        return AccelerateMetrics(
            meanLuminance: meanLuma,
            luminanceStdDev: lumaStdDev,
            laplacianVariance: lapVar
        )
    }

    private nonisolated static func formatScore(_ score: Double) -> String {
        guard score.isFinite else { return "0.00" }
        return L10n.decimal(score, places: 2)
    }
}
