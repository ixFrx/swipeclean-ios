import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import Photos
import UIKit
import Vision
import os

// MARK: - Study & LMS Clutter Models

enum StudyClutterCategory: String, CaseIterable, Identifiable, Hashable, Sendable {
    case madrasati
    case moodleAndQuizzes
    case whiteNotesAndQuestions
    case darkSlidesAndProblems
    case studyScreenRecordings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .madrasati: return L10n.pick("Madrasati & School Portals", ar: "مدرستي والمنصات المدرسية")
        case .moodleAndQuizzes: return L10n.pick("Moodle / Blackboard & Quizzes", ar: "مودل / بلاكبورد والاختبارات")
        case .whiteNotesAndQuestions: return L10n.pick("White-Background Notes & Questions", ar: "ملاحظات وأسئلة بخلفية بيضاء")
        case .darkSlidesAndProblems: return L10n.pick("Dark-Mode Slides & Solved Problems", ar: "شرائح ومسائل بالوضع الداكن")
        case .studyScreenRecordings: return L10n.pick("Study Screen Recordings", ar: "تسجيلات الشرح والدراسة")
        }
    }

    var shortTitle: String {
        switch self {
        case .madrasati: return L10n.pick("Madrasati", ar: "مدرستي")
        case .moodleAndQuizzes: return L10n.pick("Moodle / LMS", ar: "مودل / جامعي")
        case .whiteNotesAndQuestions: return L10n.pick("White Notes", ar: "ملاحظات بيضاء")
        case .darkSlidesAndProblems: return L10n.pick("Dark Slides", ar: "شرائح داكنة")
        case .studyScreenRecordings: return L10n.pick("Recordings", ar: "تسجيلات")
        }
    }

    var systemImage: String {
        switch self {
        case .madrasati: return "building.columns.fill"
        case .moodleAndQuizzes: return "doc.questionmark.fill"
        case .whiteNotesAndQuestions: return "doc.text.fill"
        case .darkSlidesAndProblems: return "rectangle.on.rectangle.angled"
        case .studyScreenRecordings: return "record.circle.fill"
        }
    }

    var accentHex: String {
        switch self {
        case .madrasati: return "#38E68F"
        case .moodleAndQuizzes: return "#57DCFF"
        case .whiteNotesAndQuestions: return "#FFB83D"
        case .darkSlidesAndProblems: return "#A870FF"
        case .studyScreenRecordings: return "#F54757"
        }
    }
}

struct StudyClutterItem: Identifiable, Hashable, Sendable {
    let id: String // PHAsset.localIdentifier
    let category: StudyClutterCategory
    let fileSizeBytes: Int64
    let creationDate: Date?
    let isVideo: Bool
    let duration: TimeInterval
    let isScreenshot: Bool
    let matchedKeywords: [String]
    let ocrPreviewSnippet: String
    let textLineCount: Int

    var creationYear: Int? {
        creationDate.map { Calendar.current.component(.year, from: $0) }
    }
}

struct StudyClutterCluster: Identifiable, Hashable, Sendable {
    let id: String
    let category: StudyClutterCategory
    let items: [StudyClutterItem]
    let totalBytes: Int64
    let yearSpanLabel: String
    let topKeywords: [String]

    var itemCount: Int { items.count }

    var clusterTitle: String {
        if items.count == 1 {
            if let kw = topKeywords.first {
                return "\(category.shortTitle) • \(kw)"
            }
            return category.shortTitle
        }
        return L10n.pick(
            "\(category.shortTitle) Group (\(L10n.num(items.count)))",
            ar: "مجموعة \(category.shortTitle) (\(L10n.num(items.count)))"
        )
    }
}

struct StudyScanProgress: Sendable {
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

struct StudyScanResult: Sendable {
    let clusters: [StudyClutterCluster]
    let totalFoundCount: Int
    let totalFoundBytes: Int64
    let skippedCloudCount: Int
    let newlyComputedSizes: [String: Int64]
    let wasStoppedEarly: Bool
}

/// Thread-safe early-stop signal so "Stop & Review Found Items" preserves and clusters everything found so far.
final class RadarStopToken: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: false)

    var isStopped: Bool {
        lock.withLock { $0 }
    }

    func requestStop() {
        lock.withLock { $0 = true }
    }
}

// MARK: - Sendable Wrappers

private struct SendableStudyFetchBox: @unchecked Sendable {
    let fetchResult: PHFetchResult<PHAsset>
}

// MARK: - Study & LMS Clutter Radar Service

/// Multi-signal, 100% on-device Arabic & English Study / LMS Clutter Radar:
/// 1. Year-Range Sniper predicate BEFORE any Vision or AVFoundation decode
/// 2. Automatic Safety Lock excluding Favorites, `protectedAssetIDs`, and `trashQueue`
/// 3. No-Camera-EXIF Safety Shield keeping family/personal camera shots safe
/// 4. Fast 96×96 white/dark background + crisp text-edge pre-screen
/// 5. Bilingual Arabic (`ar-SA`) + English (`en-US`) OCR via `VNRecognizeTextRequest`
/// 6. Study Screen Recording 3-frame sampling + Vision FeaturePrint visual clustering
enum StudyClutterService {
    /// Instant zero-decode count of images & screen recordings in the chosen year range.
    static func previewScopeCounts(
        yearFilter: RadarYearFilter,
        knownScreenRecordingIDs: Set<String>
    ) -> (imageCount: Int, screenRecordingCount: Int) {
        let imageResult = fetchScopedImages(yearFilter: yearFilter)
        let recIDs = collectScopedScreenRecordingIDs(
            yearFilter: yearFilter,
            knownScreenRecordingIDs: knownScreenRecordingIDs
        )
        return (imageResult.count, recIDs.count)
    }

    static func fetchScopedImages(yearFilter: RadarYearFilter) -> PHFetchResult<PHAsset> {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.includeHiddenAssets = false
        options.includeAllBurstAssets = false
        options.predicate = yearFilter.makeDatePredicate()
        return PHAsset.fetchAssets(with: .image, options: options)
    }

    private static func collectScopedScreenRecordingIDs(
        yearFilter: RadarYearFilter,
        knownScreenRecordingIDs: Set<String>
    ) -> [String] {
        var combined = knownScreenRecordingIDs
        let smartCollections = PHAssetCollection.fetchAssetCollections(
            with: .smartAlbum,
            subtype: .smartAlbumScreenRecordings,
            options: nil
        )
        if let smartAlbum = smartCollections.firstObject {
            let smartOpts = PHFetchOptions()
            smartOpts.predicate = yearFilter.makeDatePredicate()
            let fetched = PHAsset.fetchAssets(in: smartAlbum, options: smartOpts)
            fetched.enumerateObjects { asset, _, _ in
                combined.insert(asset.localIdentifier)
            }
        }
        guard !combined.isEmpty else { return [] }
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.predicate = yearFilter.makeDatePredicate()
        let verified = PHAsset.fetchAssets(withLocalIdentifiers: Array(combined), options: options)
        var ids: [String] = []
        ids.reserveCapacity(verified.count)
        verified.enumerateObjects { asset, _, _ in
            if asset.mediaType == .video {
                ids.append(asset.localIdentifier)
            }
        }
        return ids
    }

    /// Runs the full multi-signal Study & LMS Clutter Radar off-main, streaming partial clustered results
    /// incrementally so large 23,000+ libraries stay responsive and reviewable at any time.
    static func scan(
        yearFilter: RadarYearFilter,
        includeCloudThumbnails: Bool,
        excludedAssetIDs: Set<String>,
        knownScreenRecordingIDs: Set<String>,
        cachedFileSizes: [String: Int64],
        stopToken: RadarStopToken,
        onProgress: @escaping @Sendable (StudyScanProgress) -> Void,
        onPartialClusters: @escaping @Sendable ([StudyClutterCluster]) -> Void
    ) async throws -> StudyScanResult {
        let imageFetch = fetchScopedImages(yearFilter: yearFilter)
        let imageBox = SendableStudyFetchBox(fetchResult: imageFetch)
        let screenRecIDs = collectScopedScreenRecordingIDs(
            yearFilter: yearFilter,
            knownScreenRecordingIDs: knownScreenRecordingIDs
        )
        let screenRecFetch = screenRecIDs.isEmpty
            ? PHAsset.fetchAssets(withLocalIdentifiers: [], options: nil)
            : PHAsset.fetchAssets(withLocalIdentifiers: screenRecIDs, options: {
                let opts = PHFetchOptions()
                opts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
                return opts
            }())
        let recBox = SendableStudyFetchBox(fetchResult: screenRecFetch)

        let worker: Task<StudyScanResult, Error> = Task.detached(priority: .userInitiated) {
            let totalImages = imageBox.fetchResult.count
            let totalRecs = recBox.fetchResult.count
            let grandTotal = totalImages + totalRecs
            guard grandTotal > 0 else {
                return StudyScanResult(
                    clusters: [],
                    totalFoundCount: 0,
                    totalFoundBytes: 0,
                    skippedCloudCount: 0,
                    newlyComputedSizes: [:],
                    wasStoppedEarly: false
                )
            }

            let ocrConfig = resolveBestBilingualOCRConfig()

            struct DetectedRecord {
                let item: StudyClutterItem
                let featurePrint: VNFeaturePrintObservation?
            }

            var detected: [DetectedRecord] = []
            detected.reserveCapacity(min(grandTotal, 1_024))
            var newlyComputedSizes: [String: Int64] = [:]
            var foundBytes: Int64 = 0
            var skippedCloudCount = 0
            var scannedCount = 0
            var lastStreamedCount = 0

            let imageManager = PHImageManager.default()
            let fastOptions = PHImageRequestOptions()
            fastOptions.isSynchronous = true
            fastOptions.deliveryMode = .fastFormat
            fastOptions.resizeMode = .fast
            fastOptions.isNetworkAccessAllowed = includeCloudThumbnails

            let crispOptions = PHImageRequestOptions()
            crispOptions.isSynchronous = true
            crispOptions.deliveryMode = .highQualityFormat
            crispOptions.resizeMode = .fast
            crispOptions.isNetworkAccessAllowed = includeCloudThumbnails

            let targetSize = CGSize(width: 720, height: 720)

            // MARK: Phase 1 — Scan Images & Screenshots
            for i in 0..<totalImages {
                if Task.isCancelled { throw CancellationError() }
                if stopToken.isStopped { break }

                autoreleasepool {
                    let asset = imageBox.fetchResult.object(at: i)
                    let assetID = asset.localIdentifier
                    scannedCount += 1

                    // Automatic Safety Lock: NEVER touch Favorites, Keep-Safe items, or Trash Queue
                    guard !asset.isFavorite, !excludedAssetIDs.contains(assetID) else { return }

                    var decodedCG: CGImage?
                    var decodedOrientation: CGImagePropertyOrientation = .up
                    var wasInCloudOnly = false

                    imageManager.requestImage(
                        for: asset,
                        targetSize: targetSize,
                        contentMode: .aspectFit,
                        options: fastOptions
                    ) { image, info in
                        if let image, let cg = image.cgImage {
                            decodedCG = cg
                            decodedOrientation = RadarBitmapAnalyzer.cgImagePropertyOrientation(for: image.imageOrientation)
                        } else if (info?[PHImageResultIsInCloudKey] as? Bool) == true {
                            wasInCloudOnly = true
                        }
                    }

                    // Upgrade tiny fast-format cached thumbnails when local crisp decode is available
                    if let cg = decodedCG, max(cg.width, cg.height) < 340 {
                        imageManager.requestImage(
                            for: asset,
                            targetSize: targetSize,
                            contentMode: .aspectFit,
                            options: crispOptions
                        ) { image, info in
                            if let image, let crispCG = image.cgImage {
                                decodedCG = crispCG
                                decodedOrientation = RadarBitmapAnalyzer.cgImagePropertyOrientation(for: image.imageOrientation)
                            } else if (info?[PHImageResultIsInCloudKey] as? Bool) == true {
                                wasInCloudOnly = true
                            }
                        }
                    } else if decodedCG == nil && !wasInCloudOnly {
                        imageManager.requestImage(
                            for: asset,
                            targetSize: targetSize,
                            contentMode: .aspectFit,
                            options: crispOptions
                        ) { image, info in
                            if let image, let cg = image.cgImage {
                                decodedCG = cg
                                decodedOrientation = RadarBitmapAnalyzer.cgImagePropertyOrientation(for: image.imageOrientation)
                            } else if (info?[PHImageResultIsInCloudKey] as? Bool) == true {
                                wasInCloudOnly = true
                            }
                        }
                    }

                    guard let cgImage = decodedCG else {
                        if wasInCloudOnly && !includeCloudThumbnails {
                            skippedCloudCount += 1
                        }
                        return
                    }

                    // Skip tiny degraded iCloud thumbnails that are too low-res for reliable OCR
                    if max(cgImage.width, cgImage.height) < 200
                        && max(asset.pixelWidth, asset.pixelHeight) >= 400
                        && !includeCloudThumbnails
                    {
                        skippedCloudCount += 1
                        return
                    }

                    let isScreenshot = asset.mediaSubtypes.contains(.photoScreenshot)

                    // Fast Pre-Screen (96×96 white/dark background + crisp edge density)
                    guard let stats = RadarBitmapAnalyzer.analyzeContrastStats(cgImage: cgImage) else { return }
                    let passesPreScreen: Bool = {
                        if stats.looksLikeStudyOrSlideSurface { return true }
                        if isScreenshot && (stats.whiteBackgroundFraction >= 0.34 || stats.darkBackgroundFraction >= 0.34) && stats.crispEdgeFraction >= 0.020 {
                            return true
                        }
                        return false
                    }()
                    guard passesPreScreen else { return }

                    // No-Camera-EXIF Safety Shield
                    let isLikelyCameraPhoto: Bool = {
                        if isScreenshot { return false }
                        if asset.mediaSubtypes.contains(.photoLive)
                            || asset.mediaSubtypes.contains(.photoDepthEffect)
                            || asset.mediaSubtypes.contains(.photoPanorama)
                        {
                            return true
                        }
                        return hasLocalCameraEXIF(for: asset, imageManager: imageManager)
                    }()

                    // Bilingual Arabic + English OCR ONLY on pre-screened candidates (upright EXIF orientation)
                    let ocr = runBilingualOCR(cgImage: cgImage, orientation: decodedOrientation, config: ocrConfig)
                    guard let match = classifyStudySignals(
                        ocrLines: ocr.lines,
                        stats: stats,
                        isScreenshot: isScreenshot,
                        isVideo: false,
                        isLikelyCameraPhoto: isLikelyCameraPhoto
                    ) else { return }

                    let bytes: Int64
                    if let cached = cachedFileSizes[assetID], cached > 0 {
                        bytes = cached
                    } else {
                        let computed = LibraryIndexEngine.computeAssetByteSize(asset)
                        bytes = computed
                        if computed > 0 { newlyComputedSizes[assetID] = computed }
                    }

                    let featurePrint = computeFeaturePrint(cgImage: cgImage, orientation: decodedOrientation)
                    let item = StudyClutterItem(
                        id: assetID,
                        category: match.category,
                        fileSizeBytes: bytes,
                        creationDate: asset.creationDate,
                        isVideo: false,
                        duration: 0,
                        isScreenshot: isScreenshot,
                        matchedKeywords: match.matchedKeywords,
                        ocrPreviewSnippet: match.snippet,
                        textLineCount: ocr.lines.count
                    )
                    detected.append(DetectedRecord(item: item, featurePrint: featurePrint))
                    foundBytes += max(0, bytes)
                }

                if scannedCount % 25 == 0 || i == totalImages - 1 {
                    let shouldEmitPartial = (detected.count - lastStreamedCount >= 6) || (scannedCount % 120 == 0 && detected.count > lastStreamedCount)
                    if shouldEmitPartial {
                        lastStreamedCount = detected.count
                        let quickClusters = buildClusters(from: detected.map { ($0.item, $0.featurePrint) })
                        onPartialClusters(quickClusters)
                    }

                    onProgress(
                        StudyScanProgress(
                            scanned: scannedCount,
                            total: grandTotal,
                            foundCount: detected.count,
                            foundBytes: foundBytes,
                            skippedCloudCount: skippedCloudCount,
                            phaseTitle: L10n.pick("Scanning photos & screenshots…", ar: "جارٍ فحص الصور ولقطات الشاشة…"),
                            isCoolingDown: false
                        )
                    )

                    let snapScanned = scannedCount
                    let snapFoundCount = detected.count
                    let snapFoundBytes = foundBytes
                    let snapSkippedCloud = skippedCloudCount
                    await RadarThermalPacer.breatheIfNeeded(heavyWork: false) { cooling in
                        if cooling {
                            onProgress(
                                StudyScanProgress(
                                    scanned: snapScanned,
                                    total: grandTotal,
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

            // MARK: Phase 2 — Scan Study Screen Recordings (Sample 3 Frames)
            for j in 0..<totalRecs {
                if Task.isCancelled { throw CancellationError() }
                if stopToken.isStopped { break }

                let asset = recBox.fetchResult.object(at: j)
                let assetID = asset.localIdentifier
                scannedCount += 1

                guard !asset.isFavorite, !excludedAssetIDs.contains(assetID) else { continue }

                let avResult = await RadarAVAssetLoader.requestAVAsset(
                    for: asset,
                    includeCloud: includeCloudThumbnails
                )
                if Task.isCancelled { throw CancellationError() }
                guard let avBox = avResult.avBox else {
                    if !includeCloudThumbnails && (avResult.isInCloud || !avResult.hadOtherError) {
                        skippedCloudCount += 1
                    }
                    if j % 5 == 0 || j == totalRecs - 1 {
                        onProgress(
                            StudyScanProgress(
                                scanned: scannedCount,
                                total: grandTotal,
                                foundCount: detected.count,
                                foundBytes: foundBytes,
                                skippedCloudCount: skippedCloudCount,
                                phaseTitle: L10n.pick("Checking screen recordings…", ar: "جارٍ فحص تسجيلات الشاشة…"),
                                isCoolingDown: false
                            )
                        )
                    }
                    continue
                }

                let dur = asset.duration
                guard dur.isFinite && dur >= 1.5 else { continue }
                let sampleFractions: [Double] = [0.15, 0.50, 0.85]
                let sampledFrames = await extractSampleFrames(
                    avAsset: avBox.avAsset,
                    duration: dur,
                    fractions: sampleFractions,
                    maxSize: CGSize(width: 640, height: 640)
                )

                var matchedRecord: DetectedRecord?
                autoreleasepool {
                    for frameCG in sampledFrames {
                        guard let stats = RadarBitmapAnalyzer.analyzeContrastStats(cgImage: frameCG) else { continue }
                        let passesSurface = stats.looksLikeStudyOrSlideSurface
                            || ((stats.whiteBackgroundFraction >= 0.34 || stats.darkBackgroundFraction >= 0.34) && stats.crispEdgeFraction >= 0.018)
                        guard passesSurface else { continue }

                        let ocr = runBilingualOCR(cgImage: frameCG, config: ocrConfig)
                        if let match = classifyStudySignals(
                            ocrLines: ocr.lines,
                            stats: stats,
                            isScreenshot: true,
                            isVideo: true,
                            isLikelyCameraPhoto: false
                        ) {
                            let bytes: Int64
                            if let cached = cachedFileSizes[assetID], cached > 0 {
                                bytes = cached
                            } else {
                                let computed = LibraryIndexEngine.computeAssetByteSize(asset)
                                bytes = computed
                                if computed > 0 { newlyComputedSizes[assetID] = computed }
                            }
                            let fp = computeFeaturePrint(cgImage: frameCG)
                            let item = StudyClutterItem(
                                id: assetID,
                                category: .studyScreenRecordings,
                                fileSizeBytes: bytes,
                                creationDate: asset.creationDate,
                                isVideo: true,
                                duration: dur,
                                isScreenshot: false,
                                matchedKeywords: match.matchedKeywords,
                                ocrPreviewSnippet: match.snippet,
                                textLineCount: ocr.lines.count
                            )
                            matchedRecord = DetectedRecord(item: item, featurePrint: fp)
                            break
                        }
                    }
                }

                if let matchedRecord {
                    detected.append(matchedRecord)
                    foundBytes += max(0, matchedRecord.item.fileSizeBytes)
                }

                if j % 3 == 0 || j == totalRecs - 1 {
                    if detected.count > lastStreamedCount {
                        lastStreamedCount = detected.count
                        let quickClusters = buildClusters(from: detected.map { ($0.item, $0.featurePrint) })
                        onPartialClusters(quickClusters)
                    }
                    onProgress(
                        StudyScanProgress(
                            scanned: scannedCount,
                            total: grandTotal,
                            foundCount: detected.count,
                            foundBytes: foundBytes,
                            skippedCloudCount: skippedCloudCount,
                            phaseTitle: L10n.pick("Checking screen recordings…", ar: "جارٍ فحص تسجيلات الشاشة…"),
                            isCoolingDown: false
                        )
                    )
                    await RadarThermalPacer.breatheIfNeeded(heavyWork: true)
                }
            }

            if Task.isCancelled { throw CancellationError() }

            onProgress(
                StudyScanProgress(
                    scanned: scannedCount,
                    total: grandTotal,
                    foundCount: detected.count,
                    foundBytes: foundBytes,
                    skippedCloudCount: skippedCloudCount,
                    phaseTitle: L10n.pick("Grouping visually similar pages…", ar: "جارٍ تجميع الصفحات المتشابهة…"),
                    isCoolingDown: false
                )
            )

            let finalClusters = buildClusters(from: detected.map { ($0.item, $0.featurePrint) })

            return StudyScanResult(
                clusters: finalClusters,
                totalFoundCount: detected.count,
                totalFoundBytes: foundBytes,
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

    // MARK: - Bilingual Arabic + English OCR Configuration & Matching

    private struct BilingualOCRConfig: Sendable {
        let level: VNRequestTextRecognitionLevel
        let languages: [String]
    }

    private nonisolated static func resolveBestBilingualOCRConfig() -> BilingualOCRConfig {
        let fastReq = VNRecognizeTextRequest()
        fastReq.recognitionLevel = .fast
        let fastSupported = (try? fastReq.supportedRecognitionLanguages()) ?? []

        if let arabicFast = fastSupported.first(where: { $0.lowercased().hasPrefix("ar") }) {
            var langs = [arabicFast]
            if fastSupported.contains("en-US") { langs.append("en-US") }
            return BilingualOCRConfig(level: .fast, languages: langs)
        }

        // Arabic OCR on iOS 17–26 uses `.accurate` when `.fast` only supports Latin scripts.
        let accurateReq = VNRecognizeTextRequest()
        accurateReq.recognitionLevel = .accurate
        let accurateSupported = (try? accurateReq.supportedRecognitionLanguages()) ?? []
        var langs: [String] = []
        if let arabicAcc = accurateSupported.first(where: { $0.lowercased().hasPrefix("ar") }) {
            langs.append(arabicAcc)
        }
        if accurateSupported.contains("en-US") {
            langs.append("en-US")
        }
        if !langs.isEmpty {
            return BilingualOCRConfig(level: .accurate, languages: langs)
        }
        return BilingualOCRConfig(level: .fast, languages: ["en-US"])
    }

    private nonisolated static func runBilingualOCR(
        cgImage: CGImage,
        orientation: CGImagePropertyOrientation = .up,
        config: BilingualOCRConfig
    ) -> (lines: [String], fullText: String) {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = config.level
        request.recognitionLanguages = config.languages
        request.usesLanguageCorrection = false
        request.minimumTextHeight = 0.015

        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: orientation, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return ([], "")
        }

        guard let observations = request.results, !observations.isEmpty else {
            return ([], "")
        }

        var lines: [String] = []
        lines.reserveCapacity(observations.count)
        for obs in observations {
            if let top = obs.topCandidates(1).first {
                let trimmed = top.string.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    lines.append(trimmed)
                }
            }
        }
        return (lines, lines.joined(separator: "\n"))
    }

    /// Normalizes Arabic diacritics, tatweel, and Alef/Teh forms so OCR hits match cleanly.
    private nonisolated static func normalizeTextForMatching(_ input: String) -> String {
        var out = String()
        out.reserveCapacity(input.count)
        for scalar in input.lowercased().unicodeScalars {
            let v = scalar.value
            // Strip Arabic tashkeel / harakat & tatweel
            if (v >= 0x064B && v <= 0x065F) || v == 0x0670 || v == 0x0640 {
                continue
            }
            switch scalar {
            case "\u{0622}", "\u{0623}", "\u{0625}", "\u{0671}": // آ أ إ ٱ -> ا
                out.unicodeScalars.append("\u{0627}")
            case "\u{0649}": // ى -> ي
                out.unicodeScalars.append("\u{064A}")
            default:
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    private struct StudySignalMatch {
        let category: StudyClutterCategory
        let matchedKeywords: [String]
        let snippet: String
    }

    private nonisolated static let madrasatiSignals: [(needle: String, display: String)] = [
        ("schools.madrasati.sa", "madrasati.sa"),
        ("madrasati.sa", "madrasati.sa"),
        ("madrasati", "Madrasati"),
        (normalizeTextForMatching("مدرستي"), "مدرستي"),
        (normalizeTextForMatching("حل الواجب"), "حل الواجب"),
        (normalizeTextForMatching("تفاصيل الواجب"), "تفاصيل الواجب"),
        (normalizeTextForMatching("لم يتم حل"), "لم يتم حل"),
        (normalizeTextForMatching("الواجبات المدرسية"), "الواجبات"),
        (normalizeTextForMatching("منصة مدرستي"), "منصة مدرستي"),
        (normalizeTextForMatching("الجدول الدراسي"), "الجدول الدراسي"),
        (normalizeTextForMatching("عين الإثرائية"), "عين")
    ]

    private nonisolated static let lmsPortalSignals: [(needle: String, display: String)] = [
        ("moodle", "Moodle"),
        ("blackboard", "Blackboard"),
        ("classroom.google", "Google Classroom"),
        ("google classroom", "Classroom"),
        ("docs.google.com/forms", "Google Forms"),
        ("forms.gle", "Google Forms"),
        ("lms", "LMS"),
        ("syllabus", "Syllabus"),
        ("midterm", "Midterm"),
        ("homework", "Homework"),
        ("assignment", "Assignment"),
        ("attempt", "Quiz Attempt"),
        ("quiz", "Quiz"),
        ("lecture", "Lecture"),
        ("chapter", "Chapter"),
        ("slide", "Slide"),
        ("grade", "Grade"),
        ("exam", "Exam"),
        ("final exam", "Final Exam")
    ]

    private nonisolated static let arabicStudySignals: [(needle: String, display: String)] = [
        (normalizeTextForMatching("الواجب"), "الواجب"),
        (normalizeTextForMatching("السؤال"), "السؤال"),
        (normalizeTextForMatching("الاختبار"), "الاختبار"),
        (normalizeTextForMatching("اختبار"), "اختبار"),
        (normalizeTextForMatching("الدرجة"), "الدرجة"),
        (normalizeTextForMatching("رياضيات"), "رياضيات"),
        (normalizeTextForMatching("فيزياء"), "فيزياء"),
        (normalizeTextForMatching("كيمياء"), "كيمياء"),
        (normalizeTextForMatching("أحياء"), "أحياء"),
        (normalizeTextForMatching("الاحتمال"), "الاحتمال"),
        (normalizeTextForMatching("محاضرة"), "محاضرة"),
        (normalizeTextForMatching("شريحة"), "شريحة"),
        (normalizeTextForMatching("تمرين"), "تمرين"),
        (normalizeTextForMatching("الإجابة"), "الإجابة"),
        (normalizeTextForMatching("إجابة"), "إجابة"),
        (normalizeTextForMatching("صح أو خطأ"), "صح أو خطأ"),
        (normalizeTextForMatching("اختر الإجابة"), "اختر الإجابة"),
        (normalizeTextForMatching("معادلة"), "معادلة")
    ]

    private nonisolated static func classifyStudySignals(
        ocrLines: [String],
        stats: FastImageContrastStats,
        isScreenshot: Bool,
        isVideo: Bool,
        isLikelyCameraPhoto: Bool
    ) -> StudySignalMatch? {
        guard !ocrLines.isEmpty else { return nil }
        let joinedRaw = ocrLines.joined(separator: "\n")
        let normalized = normalizeTextForMatching(joinedRaw)
        let totalChars = normalized.count

        var madrasatiHits: [String] = []
        for entry in madrasatiSignals where normalized.contains(entry.needle) {
            if !madrasatiHits.contains(entry.display) { madrasatiHits.append(entry.display) }
        }

        var lmsHits: [String] = []
        for entry in lmsPortalSignals where containsWholeWordOrPhrase(normalized, needle: entry.needle) {
            if !lmsHits.contains(entry.display) { lmsHits.append(entry.display) }
        }

        var arabicHits: [String] = []
        for entry in arabicStudySignals where normalized.contains(entry.needle) {
            if !arabicHits.contains(entry.display) { arabicHits.append(entry.display) }
        }

        // MCQ / Question list pattern scoring
        var mcqScore = 0
        var mcqBadges: [String] = []

        if normalized.contains("true / false")
            || normalized.contains("true/false")
            || normalized.contains("true or false")
            || normalized.contains(normalizeTextForMatching("صح أو خطأ"))
            || normalized.contains(normalizeTextForMatching("صح ام خطا"))
            || normalized.contains(normalizeTextForMatching("اختر الإجابة"))
        {
            mcqScore += 2
            mcqBadges.append(L10n.pick("MCQ / True-False", ar: "اختيار / صح وخطأ"))
        }

        var optionLineHits = 0
        var numberedLineHits = 0
        var qNumberHits = 0
        for line in ocrLines {
            let t = line.trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = t.lowercased()
            if lower.hasPrefix("a)") || lower.hasPrefix("b)") || lower.hasPrefix("c)") || lower.hasPrefix("d)")
                || lower.hasPrefix("a.") || lower.hasPrefix("b.") || lower.hasPrefix("c.") || lower.hasPrefix("d.")
                || lower.hasPrefix("(a)") || lower.hasPrefix("(b)") || lower.hasPrefix("(c)") || lower.hasPrefix("(d)")
                || t.hasPrefix("أ)") || t.hasPrefix("ب)") || t.hasPrefix("ج)") || t.hasPrefix("د)")
                || t.hasPrefix("أ-") || t.hasPrefix("ب-") || t.hasPrefix("ج-") || t.hasPrefix("د-")
            {
                optionLineHits += 1
            }

            if lower.hasPrefix("question ") || lower.hasPrefix("q1") || lower.hasPrefix("q2")
                || lower.hasPrefix("q3") || lower.hasPrefix("q4") || lower.hasPrefix("q5")
                || lower.hasPrefix("q6") || lower.hasPrefix("q7") || lower.hasPrefix("q8")
                || lower.hasPrefix("q9")
            {
                qNumberHits += 1
            }

            if let first = t.first, first.isNumber {
                let secondIndex = t.index(after: t.startIndex)
                if secondIndex < t.endIndex {
                    let second = t[secondIndex]
                    if second == "." || second == ")" || second == "-" {
                        numberedLineHits += 1
                    }
                }
            }
        }

        if optionLineHits >= 2 {
            mcqScore += 2
            let badge = L10n.t("MCQ Options")
            if !mcqBadges.contains(badge) { mcqBadges.append(badge) }
        }
        if qNumberHits >= 1 {
            mcqScore += 1
            let badge = L10n.t("Q&A")
            if !mcqBadges.contains(badge) { mcqBadges.append(badge) }
        }
        if numberedLineHits >= 3 {
            mcqScore += 2
            let badge = L10n.t("Question List")
            if !mcqBadges.contains(badge) { mcqBadges.append(badge) }
        }

        let strongPortalCount = madrasatiHits.count + lmsHits.count
        let totalStudySignals = strongPortalCount + arabicHits.count

        // No-Camera-EXIF Safety Shield: real family/camera photos need unmistakable LMS/study signals
        if isLikelyCameraPhoto {
            let clearlyStudyCameraPhoto =
                (strongPortalCount >= 1 && ocrLines.count >= 3)
                || (totalStudySignals >= 2 && ocrLines.count >= 5)
                || (mcqScore >= 2 && totalStudySignals >= 1 && ocrLines.count >= 5)
            guard clearlyStudyCameraPhoto else { return nil }
        } else {
            let highStructuredTextDensity = ocrLines.count >= 8
                && totalChars >= 120
                && (stats.whiteBackgroundFraction >= 0.48 || stats.darkBackgroundFraction >= 0.48)
            let matched =
                strongPortalCount >= 1
                || arabicHits.count >= 1
                || mcqScore >= 2
                || highStructuredTextDensity
            guard matched else { return nil }
        }

        // Choose best category bucket
        let category: StudyClutterCategory
        if isVideo {
            category = .studyScreenRecordings
        } else if !madrasatiHits.isEmpty {
            category = .madrasati
        } else if !lmsHits.isEmpty || (mcqScore >= 2 && !arabicHits.isEmpty) {
            category = .moodleAndQuizzes
        } else if stats.darkBackgroundFraction > stats.whiteBackgroundFraction && stats.darkBackgroundFraction >= 0.40 {
            category = .darkSlidesAndProblems
        } else {
            category = .whiteNotesAndQuestions
        }

        var combinedKeywords: [String] = []
        for kw in (madrasatiHits + lmsHits + arabicHits + mcqBadges) {
            if !combinedKeywords.contains(kw) {
                combinedKeywords.append(kw)
            }
            if combinedKeywords.count >= 4 { break }
        }
        if combinedKeywords.isEmpty {
            let lineCountStr = L10n.num(ocrLines.count)
            combinedKeywords.append(
                isScreenshot
                    ? L10n.pick("Text Screenshot (\(lineCountStr) lines)", ar: "لقطة نصية (\(lineCountStr) سطر)")
                    : L10n.pick("Notes (\(lineCountStr) lines)", ar: "ملاحظات (\(lineCountStr) سطر)")
            )
        }

        let snippet = ocrLines
            .prefix(2)
            .joined(separator: " • ")
            .prefix(110)

        return StudySignalMatch(
            category: category,
            matchedKeywords: combinedKeywords,
            snippet: String(snippet)
        )
    }

    private nonisolated static func containsWholeWordOrPhrase(_ text: String, needle: String) -> Bool {
        guard needle.count <= 4 else {
            return text.contains(needle)
        }
        // Short English tokens like "lms", "quiz", "exam" require word boundaries across all occurrences.
        var searchStart = text.startIndex
        while searchStart < text.endIndex,
              let range = text.range(of: needle, range: searchStart..<text.endIndex)
        {
            let beforeOK: Bool = {
                guard range.lowerBound > text.startIndex else { return true }
                let ch = text[text.index(before: range.lowerBound)]
                return !ch.isLetter && !ch.isNumber
            }()
            let afterOK: Bool = {
                guard range.upperBound < text.endIndex else { return true }
                let ch = text[range.upperBound]
                return !ch.isLetter && !ch.isNumber
            }()
            if beforeOK && afterOK { return true }
            searchStart = range.upperBound
        }
        return false
    }

    // MARK: - Lightweight Local Camera EXIF Probe (Zero Cloud Download, Zero Pixel Decode)

    private nonisolated static func hasLocalCameraEXIF(
        for asset: PHAsset,
        imageManager: PHImageManager
    ) -> Bool {
        let opts = PHImageRequestOptions()
        opts.isSynchronous = true
        opts.isNetworkAccessAllowed = false
        opts.deliveryMode = .fastFormat

        var foundCameraEXIF = false
        imageManager.requestImageDataAndOrientation(for: asset, options: opts) { data, _, _, _ in
            guard let data,
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]
            else { return }

            let tiff = props[kCGImagePropertyTIFFDictionary as String] as? [String: Any]
            let exif = props[kCGImagePropertyExifDictionary as String] as? [String: Any]
            let make = (tiff?[kCGImagePropertyTIFFMake as String] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let model = (tiff?[kCGImagePropertyTIFFModel as String] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let lens = (exif?[kCGImagePropertyExifLensModel as String] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let fNumber = exif?[kCGImagePropertyExifFNumber as String] as? Double

            if !make.isEmpty || !model.isEmpty || !lens.isEmpty || (fNumber != nil && (fNumber ?? 0) > 0) {
                foundCameraEXIF = true
            }
        }
        return foundCameraEXIF
    }

    // MARK: - Vision Feature Print & Duplicate-Style Visual Clustering

    private nonisolated static func computeFeaturePrint(
        cgImage: CGImage,
        orientation: CGImagePropertyOrientation = .up
    ) -> VNFeaturePrintObservation? {
        let request = VNGenerateImageFeaturePrintRequest()
        request.revision = VNGenerateImageFeaturePrintRequestRevision2
        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: orientation, options: [:])
        do {
            try handler.perform([request])
            return request.results?.first
        } catch {
            return nil
        }
    }

    private nonisolated static func buildClusters(
        from entries: [(item: StudyClutterItem, featurePrint: VNFeaturePrintObservation?)]
    ) -> [StudyClutterCluster] {
        guard !entries.isEmpty else { return [] }

        var byCategory: [StudyClutterCategory: [(item: StudyClutterItem, featurePrint: VNFeaturePrintObservation?)]] = [:]
        for entry in entries {
            byCategory[entry.item.category, default: []].append(entry)
        }

        var allClusters: [StudyClutterCluster] = []

        for (category, catEntries) in byCategory {
            let sorted = catEntries.sorted {
                ($0.item.creationDate ?? .distantPast) > ($1.item.creationDate ?? .distantPast)
            }
            let count = sorted.count
            if count == 1 {
                allClusters.append(makeCluster(category: category, items: [sorted[0].item]))
                continue
            }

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

            // Bounded neighborhood clustering keeps even 2,000+ study items sub-second
            let window = count <= 400 ? count : 60
            for i in 0..<(count - 1) {
                let entryA = sorted[i]
                let upper = min(count, i + 1 + window)
                for j in (i + 1)..<upper {
                    let entryB = sorted[j]
                    var shouldMerge = false

                    if let fpA = entryA.featurePrint, let fpB = entryB.featurePrint {
                        var dist: Float = Float.greatestFiniteMagnitude
                        if (try? fpA.computeDistance(&dist, to: fpB)) != nil, dist.isFinite {
                            if dist <= 0.62 {
                                shouldMerge = true
                            } else if dist <= 0.80,
                                      let dA = entryA.item.creationDate,
                                      let dB = entryB.item.creationDate,
                                      abs(dA.timeIntervalSince(dB)) <= 720 // within 12 minutes
                            {
                                shouldMerge = true
                            }
                        }
                    } else if let dA = entryA.item.creationDate,
                              let dB = entryB.item.creationDate,
                              abs(dA.timeIntervalSince(dB)) <= 300
                    {
                        shouldMerge = true
                    }

                    if shouldMerge {
                        unite(i, j)
                    }
                }
            }

            var grouped: [Int: [StudyClutterItem]] = [:]
            for i in 0..<count {
                grouped[find(i), default: []].append(sorted[i].item)
            }

            for members in grouped.values {
                allClusters.append(makeCluster(category: category, items: members))
            }
        }

        // Largest space-saving clusters first, then largest count
        allClusters.sort { lhs, rhs in
            if lhs.totalBytes != rhs.totalBytes { return lhs.totalBytes > rhs.totalBytes }
            return lhs.itemCount > rhs.itemCount
        }
        return allClusters
    }

    private nonisolated static func makeCluster(
        category: StudyClutterCategory,
        items: [StudyClutterItem]
    ) -> StudyClutterCluster {
        let ordered = items.sorted {
            ($0.creationDate ?? .distantPast) > ($1.creationDate ?? .distantPast)
        }
        let totalBytes = ordered.reduce(Int64(0)) { $0 + max(0, $1.fileSizeBytes) }

        let years = ordered.compactMap(\.creationYear)
        let yearSpanLabel: String = {
            guard let minY = years.min(), let maxY = years.max() else {
                return L10n.pick("Unknown year", ar: "سنة غير معروفة")
            }
            return minY == maxY ? L10n.year(minY) : L10n.ltr("\(minY)–\(maxY)")
        }()

        var keywordCounts: [String: Int] = [:]
        for item in ordered {
            for kw in item.matchedKeywords {
                keywordCounts[kw, default: 0] += 1
            }
        }
        let topKeywords = keywordCounts
            .sorted { lhs, rhs in
                if lhs.value != rhs.value { return lhs.value > rhs.value }
                return lhs.key < rhs.key
            }
            .prefix(3)
            .map(\.key)

        let id = "\(category.rawValue):\(ordered.first?.id ?? UUID().uuidString)"
        return StudyClutterCluster(
            id: id,
            category: category,
            items: ordered,
            totalBytes: totalBytes,
            yearSpanLabel: yearSpanLabel,
            topKeywords: topKeywords
        )
    }

    // MARK: - Frame Sampling for Study Screen Recordings

    private static func extractSampleFrames(
        avAsset: AVAsset,
        duration: TimeInterval,
        fractions: [Double],
        maxSize: CGSize
    ) async -> [CGImage] {
        guard duration.isFinite && duration > 0 else { return [] }
        let generator = AVAssetImageGenerator(asset: avAsset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = maxSize
        let tol = CMTime(seconds: max(1.0, duration * 0.05), preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tol
        generator.requestedTimeToleranceAfter = tol

        var frames: [CGImage] = []
        frames.reserveCapacity(fractions.count)

        for frac in fractions {
            if Task.isCancelled { break }
            let sec = max(0, min(max(0, duration - 0.1), duration * frac))
            guard sec.isFinite else { continue }
            let cm = CMTime(seconds: sec, preferredTimescale: 600)
            if let result = try? await generator.image(at: cm) {
                frames.append(result.image)
            }
        }
        return frames
    }
}
