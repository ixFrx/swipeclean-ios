import CoreImage
import Foundation
import Photos
import UIKit
import Vision

private struct SendableFetchResultBox: @unchecked Sendable {
    let fetchResult: PHFetchResult<PHAsset>
}

/// On-device Vision (`VNGenerateImageFeaturePrintRequest` Revision 2) + Core Image sharpness
/// near-duplicate scanner operating off the main actor in bounded `autoreleasepool` batches.
enum VisionDuplicateScanner {
    /// Builds the scoped `PHFetchResult<PHAsset>` for still images matching the chosen scan scope.
    static func fetchScopedPhotos(
        scope: DuplicateScanScopeKind,
        selectedYear: Int,
        selectedMonth: Int?,
        calendar: Calendar = .current
    ) -> PHFetchResult<PHAsset> {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.includeHiddenAssets = false
        options.includeAllBurstAssets = false

        let now = Date()
        switch scope {
        case .last30Days:
            if let cutoff = calendar.date(byAdding: .day, value: -30, to: now) {
                options.predicate = NSPredicate(format: "creationDate >= %@", cutoff as NSDate)
            }
        case .last90Days:
            if let cutoff = calendar.date(byAdding: .day, value: -90, to: now) {
                options.predicate = NSPredicate(format: "creationDate >= %@", cutoff as NSDate)
            }
        case .latest500:
            options.fetchLimit = 500
        case .latest1000:
            options.fetchLimit = 1_000
        case .yearMonth:
            let filter: TimeFilter = if let month = selectedMonth {
                .yearMonth(year: selectedYear, month: month)
            } else {
                .year(selectedYear)
            }
            options.predicate = filter.makeDatePredicate(referenceDate: now, calendar: calendar)
        }

        return PHAsset.fetchAssets(with: .image, options: options)
    }

    /// Scans the provided fetch result off the main thread in bounded batches, clusters visually
    /// similar images via `VNFeaturePrintObservation.computeDistance(_:to:)`, and ranks the sharpest,
    /// highest-resolution **Best Shot** per cluster.
    static func scan(
        fetchResult: PHFetchResult<PHAsset>,
        strictness: DuplicateStrictness,
        cachedFileSizes: [String: Int64],
        onProgress: @escaping @Sendable (DuplicateScanProgress) -> Void
    ) async throws -> (clusters: [DuplicateCluster], newlyComputedSizes: [String: Int64]) {
        let box = SendableFetchResultBox(fetchResult: fetchResult)
        let threshold = strictness.maxFeatureDistance

        return try await Task.detached(priority: .userInitiated) {
            let total = box.fetchResult.count
            guard total > 1 else { return ([], [:]) }

            struct AnalyzedPhoto {
                let assetID: String
                let pixelWidth: Int
                let pixelHeight: Int
                let fileSizeBytes: Int64
                let sharpnessScore: Double
                let creationDate: Date?
                let featurePrint: VNFeaturePrintObservation
            }

            let ciContext = CIContext(options: [.useSoftwareRenderer: false])
            let imageManager = PHImageManager.default()
            let requestOptions = PHImageRequestOptions()
            requestOptions.isSynchronous = true
            requestOptions.deliveryMode = .fastFormat
            requestOptions.resizeMode = .fast
            requestOptions.isNetworkAccessAllowed = false

            let analysisSize = CGSize(width: 299, height: 299)
            var analyzed: [AnalyzedPhoto] = []
            analyzed.reserveCapacity(min(total, 1_500))
            var newlyComputedSizes: [String: Int64] = [:]

            let batchSize = 20
            var index = 0
            while index < total {
                if Task.isCancelled { throw CancellationError() }
                let end = min(index + batchSize, total)

                autoreleasepool {
                    for i in index..<end {
                        if Task.isCancelled { return }
                        let asset = box.fetchResult.object(at: i)
                        let assetID = asset.localIdentifier

                        var cgImage: CGImage?
                        imageManager.requestImage(
                            for: asset,
                            targetSize: analysisSize,
                            contentMode: .aspectFit,
                            options: requestOptions
                        ) { image, _ in
                            cgImage = image?.cgImage
                        }

                        guard let cgImage else { continue }

                        // Vision Feature Print (Revision 2 on iOS 17+)
                        let request = VNGenerateImageFeaturePrintRequest()
                        request.revision = VNGenerateImageFeaturePrintRequestRevision2
                        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
                        do {
                            try handler.perform([request])
                        } catch {
                            continue
                        }

                        guard let observation = request.results?.first else {
                            continue
                        }

                        let sharpness = computeSharpnessScore(cgImage: cgImage, context: ciContext)
                        let bytes: Int64
                        if let cached = cachedFileSizes[assetID], cached > 0 {
                            bytes = cached
                        } else {
                            let computed = LibraryIndexEngine.computeAssetByteSize(asset)
                            bytes = computed
                            if computed > 0 {
                                newlyComputedSizes[assetID] = computed
                            }
                        }

                        analyzed.append(
                            AnalyzedPhoto(
                                assetID: assetID,
                                pixelWidth: asset.pixelWidth,
                                pixelHeight: asset.pixelHeight,
                                fileSizeBytes: bytes,
                                sharpnessScore: sharpness,
                                creationDate: asset.creationDate,
                                featurePrint: observation
                            )
                        )
                    }
                }

                index = end
                onProgress(
                    DuplicateScanProgress(
                        completed: index,
                        total: total,
                        phaseTitle: L10n.pick("Analyzing photos with Vision…", ar: "جارٍ تحليل الصور بالذكاء البصري…")
                    )
                )
            }

            if Task.isCancelled { throw CancellationError() }
            let count = analyzed.count
            guard count > 1 else { return ([], newlyComputedSizes) }

            onProgress(
                DuplicateScanProgress(
                    completed: total,
                    total: total,
                    phaseTitle: L10n.pick("Grouping similar photos…", ar: "جارٍ تجميع الصور المتشابهة…")
                )
            )

            // Disjoint Set Union (Union-Find) clustering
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
                if ra != rb {
                    parent[rb] = ra
                }
            }

            // Full pairwise for <= 1,200 photos; bounded chronological neighborhood for huge year scopes
            // so clustering stays sub-second and thermally cool.
            let neighborWindow = count <= 1_200 ? count : 90
            for i in 0..<(count - 1) {
                if i % 40 == 0 && Task.isCancelled { throw CancellationError() }
                let fpA = analyzed[i].featurePrint
                let upper = min(count, i + 1 + neighborWindow)
                for j in (i + 1)..<upper {
                    var distance: Float = Float.greatestFiniteMagnitude
                    do {
                        try fpA.computeDistance(&distance, to: analyzed[j].featurePrint)
                        if distance <= threshold {
                            unite(i, j)
                        }
                    } catch {
                        continue
                    }
                }
            }

            var groupedIndices: [Int: [Int]] = [:]
            for i in 0..<count {
                let root = find(i)
                groupedIndices[root, default: []].append(i)
            }

            // Build clusters of 2+ items and select the Best Shot (sharpness + pixel resolution).
            var clusters: [DuplicateCluster] = []
            for members in groupedIndices.values where members.count >= 2 {
                let memberPhotos = members.map { analyzed[$0] }
                let maxPixels = Double(memberPhotos.map { $0.pixelWidth * $0.pixelHeight }.max() ?? 1)
                let maxSharpness = max(memberPhotos.map(\.sharpnessScore).max() ?? 0.001, 0.001)

                func qualityScore(_ photo: AnalyzedPhoto) -> Double {
                    let normPixels = Double(photo.pixelWidth * photo.pixelHeight) / max(maxPixels, 1.0)
                    let normSharpness = photo.sharpnessScore / maxSharpness
                    // Prioritize sharpness (65%) so blurred shots are never picked over crisp ones,
                    // while still rewarding higher native resolution (35%).
                    return (normSharpness * 0.65) + (normPixels * 0.35)
                }

                let sorted = memberPhotos.sorted { lhs, rhs in
                    qualityScore(lhs) > qualityScore(rhs)
                }

                let candidates = sorted.enumerated().map { idx, photo in
                    DuplicateCandidate(
                        id: photo.assetID,
                        pixelWidth: photo.pixelWidth,
                        pixelHeight: photo.pixelHeight,
                        fileSizeBytes: photo.fileSizeBytes,
                        sharpnessScore: photo.sharpnessScore,
                        creationDate: photo.creationDate,
                        isBestShot: idx == 0
                    )
                }

                if let firstID = candidates.first?.id {
                    clusters.append(DuplicateCluster(id: firstID, items: candidates))
                }
            }

            // Show largest space-saving clusters first.
            clusters.sort { $0.potentialReclaimBytes > $1.potentialReclaimBytes }
            return (clusters, newlyComputedSizes)
        }.value
    }

    /// Computes a fast GPU-accelerated sharpness score using Core Image `CIEdges` + `CIAreaAverage`.
    /// Higher values indicate crisp high-frequency edge detail; blurred shots score significantly lower.
    private static func computeSharpnessScore(cgImage: CGImage, context: CIContext) -> Double {
        let ciImage = CIImage(cgImage: cgImage)
        guard let edgesFilter = CIFilter(name: "CIEdges") else { return 0 }
        edgesFilter.setValue(ciImage, forKey: kCIInputImageKey)
        edgesFilter.setValue(2.0, forKey: kCIInputIntensityKey)
        guard let edgeOutput = edgesFilter.outputImage else { return 0 }

        guard let avgFilter = CIFilter(name: "CIAreaAverage") else { return 0 }
        avgFilter.setValue(edgeOutput, forKey: kCIInputImageKey)
        avgFilter.setValue(CIVector(cgRect: edgeOutput.extent), forKey: kCIInputExtentKey)
        guard let avgOutput = avgFilter.outputImage else { return 0 }

        var pixel = [UInt8](repeating: 0, count: 4)
        context.render(
            avgOutput,
            toBitmap: &pixel,
            rowBytes: 4,
            bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
            format: .RGBA8,
            colorSpace: CGColorSpaceCreateDeviceRGB()
        )

        // Perceptual luminance of the mean edge magnitude.
        let r = Double(pixel[0]) / 255.0
        let g = Double(pixel[1]) / 255.0
        let b = Double(pixel[2]) / 255.0
        return (0.299 * r) + (0.587 * g) + (0.114 * b)
    }
}
