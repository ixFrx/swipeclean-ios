import Foundation
import Photos
import UniformTypeIdentifiers

/// Enriched per-asset metadata cached locally in `Documents/file_size_cache.json`.
/// Compact value type so even 50,000 entries take only a few megabytes in RAM and load in <0.3s.
struct AssetMetadataRecord: Codable, Hashable, Sendable {
    var fileSizeBytes: Int64
    var pixelWidth: Int
    var pixelHeight: Int
    var duration: TimeInterval
    var mediaTypeRaw: Int
    var mediaSubtypesRaw: UInt
    var isScreenRecording: Bool
    var isRAW: Bool
    var isPNG: Bool
    var isHEIC: Bool
    var isLivePhoto: Bool
    var creationTimestamp: TimeInterval?
    var creationYear: Int?
    var creationMonth: Int?
    var hasLocation: Bool
    var nominalFPS: Double
    var uniformTypeHint: String?
    var isEnriched: Bool
    // v5.3 precision compression metadata (backward-compatible via decodeIfPresent)
    var stillPhotoBytes: Int64?
    var pairedVideoBytes: Int64?
    var isVideoHEVC: Bool?
    var estimatedVideoBitrateBps: Double?

    init(
        fileSizeBytes: Int64,
        pixelWidth: Int = 0,
        pixelHeight: Int = 0,
        duration: TimeInterval = 0,
        mediaTypeRaw: Int = PHAssetMediaType.unknown.rawValue,
        mediaSubtypesRaw: UInt = 0,
        isScreenRecording: Bool = false,
        isRAW: Bool = false,
        isPNG: Bool = false,
        isHEIC: Bool = false,
        isLivePhoto: Bool = false,
        creationTimestamp: TimeInterval? = nil,
        creationYear: Int? = nil,
        creationMonth: Int? = nil,
        hasLocation: Bool = false,
        nominalFPS: Double = 0,
        uniformTypeHint: String? = nil,
        isEnriched: Bool = false,
        stillPhotoBytes: Int64? = nil,
        pairedVideoBytes: Int64? = nil,
        isVideoHEVC: Bool? = nil,
        estimatedVideoBitrateBps: Double? = nil
    ) {
        self.fileSizeBytes = max(0, fileSizeBytes)
        self.pixelWidth = max(0, pixelWidth)
        self.pixelHeight = max(0, pixelHeight)
        self.duration = max(0, duration)
        self.mediaTypeRaw = mediaTypeRaw
        self.mediaSubtypesRaw = mediaSubtypesRaw
        self.isScreenRecording = isScreenRecording
        self.isRAW = isRAW
        self.isPNG = isPNG
        self.isHEIC = isHEIC
        self.isLivePhoto = isLivePhoto
        self.creationTimestamp = creationTimestamp
        if let creationYear, let creationMonth {
            self.creationYear = creationYear
            self.creationMonth = creationMonth
        } else if let ts = creationTimestamp {
            let comps = Calendar.current.dateComponents([.year, .month], from: Date(timeIntervalSince1970: ts))
            self.creationYear = creationYear ?? comps.year
            self.creationMonth = creationMonth ?? comps.month
        } else {
            self.creationYear = creationYear
            self.creationMonth = creationMonth
        }
        self.hasLocation = hasLocation
        self.nominalFPS = max(0, nominalFPS)
        self.uniformTypeHint = uniformTypeHint
        self.isEnriched = isEnriched
        self.stillPhotoBytes = stillPhotoBytes.flatMap { $0 > 0 ? $0 : nil }
        self.pairedVideoBytes = pairedVideoBytes.flatMap { $0 > 0 ? $0 : nil }
        self.isVideoHEVC = isVideoHEVC
        self.estimatedVideoBitrateBps = estimatedVideoBitrateBps.flatMap { $0 > 0 ? $0 : nil }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.fileSizeBytes = max(0, try c.decodeIfPresent(Int64.self, forKey: .fileSizeBytes) ?? 0)
        self.pixelWidth = max(0, try c.decodeIfPresent(Int.self, forKey: .pixelWidth) ?? 0)
        self.pixelHeight = max(0, try c.decodeIfPresent(Int.self, forKey: .pixelHeight) ?? 0)
        self.duration = max(0, try c.decodeIfPresent(TimeInterval.self, forKey: .duration) ?? 0)
        self.mediaTypeRaw = try c.decodeIfPresent(Int.self, forKey: .mediaTypeRaw) ?? PHAssetMediaType.unknown.rawValue
        self.mediaSubtypesRaw = try c.decodeIfPresent(UInt.self, forKey: .mediaSubtypesRaw) ?? 0
        self.isScreenRecording = try c.decodeIfPresent(Bool.self, forKey: .isScreenRecording) ?? false
        self.isRAW = try c.decodeIfPresent(Bool.self, forKey: .isRAW) ?? false
        self.isPNG = try c.decodeIfPresent(Bool.self, forKey: .isPNG) ?? false
        self.isHEIC = try c.decodeIfPresent(Bool.self, forKey: .isHEIC) ?? false
        self.isLivePhoto = try c.decodeIfPresent(Bool.self, forKey: .isLivePhoto) ?? false
        let ts = try c.decodeIfPresent(TimeInterval.self, forKey: .creationTimestamp)
        self.creationTimestamp = ts
        let decodedYear = try c.decodeIfPresent(Int.self, forKey: .creationYear)
        let decodedMonth = try c.decodeIfPresent(Int.self, forKey: .creationMonth)
        if let decodedYear, let decodedMonth {
            self.creationYear = decodedYear
            self.creationMonth = decodedMonth
        } else if let ts {
            let comps = Calendar.current.dateComponents([.year, .month], from: Date(timeIntervalSince1970: ts))
            self.creationYear = decodedYear ?? comps.year
            self.creationMonth = decodedMonth ?? comps.month
        } else {
            self.creationYear = decodedYear
            self.creationMonth = decodedMonth
        }
        self.hasLocation = try c.decodeIfPresent(Bool.self, forKey: .hasLocation) ?? false
        self.nominalFPS = max(0, try c.decodeIfPresent(Double.self, forKey: .nominalFPS) ?? 0)
        self.uniformTypeHint = try c.decodeIfPresent(String.self, forKey: .uniformTypeHint)
        self.isEnriched = try c.decodeIfPresent(Bool.self, forKey: .isEnriched) ?? false
        self.stillPhotoBytes = try c.decodeIfPresent(Int64.self, forKey: .stillPhotoBytes)
        self.pairedVideoBytes = try c.decodeIfPresent(Int64.self, forKey: .pairedVideoBytes)
        self.isVideoHEVC = try c.decodeIfPresent(Bool.self, forKey: .isVideoHEVC)
        self.estimatedVideoBitrateBps = try c.decodeIfPresent(Double.self, forKey: .estimatedVideoBitrateBps)
    }

    var isVideo: Bool { mediaTypeRaw == PHAssetMediaType.video.rawValue }
    var isPhoto: Bool { mediaTypeRaw == PHAssetMediaType.image.rawValue }
    var isScreenshot: Bool { (mediaSubtypesRaw & PHAssetMediaSubtype.photoScreenshot.rawValue) != 0 }
    var isSlomo: Bool { (mediaSubtypesRaw & PHAssetMediaSubtype.videoHighFrameRate.rawValue) != 0 }
    var isTimelapse: Bool { (mediaSubtypesRaw & PHAssetMediaSubtype.videoTimelapse.rawValue) != 0 }
    var isCinematic: Bool { (mediaSubtypesRaw & PHAssetMediaSubtype.videoCinematic.rawValue) != 0 }
    var isHDR: Bool { (mediaSubtypesRaw & PHAssetMediaSubtype.photoHDR.rawValue) != 0 }
    var shortEdge: Int { min(pixelWidth, pixelHeight) }
    var longEdge: Int { max(pixelWidth, pixelHeight) }
    var is4K: Bool { isVideo && (shortEdge >= 2000 || longEdge >= 3800) }
    var is2K: Bool { isVideo && !is4K && shortEdge >= 1400 }
    var is1080p: Bool { isVideo && !is4K && !is2K && shortEdge >= 1000 }
    var isHighFPS: Bool { nominalFPS >= 45.0 }
    var megapixels: Int {
        guard pixelWidth > 0 && pixelHeight > 0 else { return 0 }
        return max(1, Int((Double(pixelWidth * pixelHeight) / 1_000_000.0).rounded()))
    }
    var creationDate: Date? {
        creationTimestamp.map { Date(timeIntervalSince1970: $0) }
    }

    var storageCategory: StorageCategory {
        if isScreenRecording { return .screenRecordings }
        if isVideo { return .videos }
        if isScreenshot { return .screenshots }
        return .photosAndRAW
    }

    /// Estimates real reclaimable savings (in bytes) using the unified `CompressionPlanner`.
    func estimatedReclaimableBytes(
        isAlreadyShrunk: Bool,
        settings: CompressionSettings = .default
    ) -> Int64 {
        guard isEnriched && (isVideo || isPhoto), fileSizeBytes > 0 else { return 0 }
        let plan = CompressionPlanner.plan(
            record: self,
            isAlreadyShrunk: isAlreadyShrunk,
            settings: settings,
            respectSkipAlreadyShrunk: true
        )
        switch plan {
        case .willSkip:
            return 0
        case .willCompress(let estOutput, _, _):
            guard estOutput > 0 else { return 0 }
            return max(0, fileSizeBytes - estOutput)
        }
    }

    /// Safely computes video bloat rate in `MB/min`: `(fileSizeBytes / 1_048_576) / max(duration / 60, 0.05)`.
    /// Strictly guards `duration <= 0` and non-finite values so zero/corrupt durations never produce `NaN`, `Infinity`, or bogus spikes.
    var videoBloatRateMBPerMin: Double? {
        guard isVideo, fileSizeBytes > 0, duration.isFinite, duration > 0 else { return nil }
        let minutes = max(duration / 60.0, 0.05)
        let rate = (Double(fileSizeBytes) / 1_048_576.0) / minutes
        guard rate.isFinite && rate > 0 else { return nil }
        return rate
    }

    static func computeVideoBloatRateMBPerMin(fileSizeBytes: Int64, durationSeconds: TimeInterval) -> Double? {
        guard fileSizeBytes > 0, durationSeconds.isFinite, durationSeconds > 0 else { return nil }
        let minutes = max(durationSeconds / 60.0, 0.05)
        let rate = (Double(fileSizeBytes) / 1_048_576.0) / minutes
        guard rate.isFinite && rate > 0 else { return nil }
        return rate
    }

    static func formatBloatRate(_ mbPerMin: Double) -> String {
        let unit = L10n.isArabic ? "MB/دقيقة" : "MB/min"
        guard mbPerMin.isFinite && mbPerMin > 0 else { return L10n.ltr("0 \(unit)") }
        if mbPerMin >= 10 {
            return L10n.ltr("\(Int(mbPerMin.rounded())) \(unit)")
        }
        return L10n.ltr("\(L10n.decimal(mbPerMin, places: 1)) \(unit)")
    }

    /// Priority score for "Biggest Savings First" wave & grid sorting (ProRAW, Screen Recordings, 4K60, PNGs first).
    func bloatScore(isAlreadyShrunk: Bool, settings: CompressionSettings = .default) -> Double {
        guard !isAlreadyShrunk else { return -1.0 }
        let reclaimableMB = Double(estimatedReclaimableBytes(isAlreadyShrunk: false, settings: settings)) / 1_000_000.0
        var multiplier = 1.0
        if isRAW { multiplier = 2.6 }
        else if isScreenRecording { multiplier = 2.2 }
        else if is4K && isHighFPS { multiplier = 1.9 }
        else if is4K { multiplier = 1.55 }
        else if isPNG || (isScreenshot && fileSizeBytes > 1_500_000) { multiplier = 1.5 }
        return reclaimableMB * multiplier
    }

    var resolutionTag: String {
        if isScreenRecording {
            let recLabel = L10n.pick("Rec", ar: "تسجيل")
            return "\(recLabel) • \(shortEdge >= 1000 ? "HD" : "\(shortEdge)p")"
        }
        if isVideo {
            if is4K { return isHighFPS ? "4K 60" : "4K" }
            if is2K { return "2K" }
            if is1080p { return isHighFPS ? "1080p 60" : "1080p" }
            if shortEdge >= 700 { return "720p" }
            return shortEdge > 0 ? "\(shortEdge)p" : L10n.t("Video")
        }
        if isRAW { return megapixels > 0 ? "RAW • \(megapixels)MP" : "RAW" }
        if isScreenshot { return L10n.t("Screenshot") }
        if isPNG { return "PNG" }
        if megapixels > 0 { return "\(megapixels)MP" }
        return L10n.t("Photo")
    }
}

/// Backward-compatible v5 wrapper written to `Documents/file_size_cache.json`.
private struct EnrichedMetadataCachePayload: Codable, Sendable {
    var schemaVersion: Int
    var records: [String: AssetMetadataRecord]
}

/// Summary produced after a full off-main-thread library index pass.
struct LibraryIndexSummary: Sendable {
    let totalItems: Int
    let totalIndexedBytes: Int64
    let videosBytes: Int64
    let photosBytes: Int64
    let screenshotsBytes: Int64
    let screenRecordingsBytes: Int64
    let rawBytes: Int64
    let videosReclaimableBytes: Int64
    let photosReclaimableBytes: Int64
    let screenshotsReclaimableBytes: Int64
    let screenRecordingsReclaimableBytes: Int64
    let rawReclaimableBytes: Int64
    let screenRecordingIDs: Set<String>
    let rawIDs: Set<String>
    let yearSummaries: [YearBucketSummary]
}

struct YearBucketSummary: Identifiable, Hashable, Sendable {
    let year: Int
    let itemCount: Int
    let totalBytes: Int64

    var id: Int { year }
}

private struct SendableIndexFetchBox: @unchecked Sendable {
    let fetchResult: PHFetchResult<PHAsset>
}

/// Actor-isolated indexing engine & backward-compatible metadata cache persisted in
/// `Documents/file_size_cache.json`. Performs all `PHAsset` / `PHAssetResource` enumeration
/// completely off the main thread in chunked `autoreleasepool` + `Task.yield()` batches.
actor LibraryIndexEngine {
    private let fileURL: URL
    private var records: [String: AssetMetadataRecord] = [:]
    private var isLoaded = false
    private var pendingSaveTask: Task<Void, Never>?

    init(filename: String = "file_size_cache.json") {
        let documentsURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.fileURL = documentsURL.appendingPathComponent(filename)
    }

    // MARK: - Backward-Compatible Load (v2–v4 `[String: Int64]` OR v5 `EnrichedMetadataCachePayload`)

    func loadAll() -> [String: AssetMetadataRecord] {
        if isLoaded { return records }
        isLoaded = true
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            records = [:]
            return records
        }
        do {
            let data = try Data(contentsOf: fileURL)
            if let enriched = try? JSONDecoder().decode(EnrichedMetadataCachePayload.self, from: data) {
                records = enriched.records
                return records
            }
            if let legacySizes = try? JSONDecoder().decode([String: Int64].self, from: data) {
                var migrated: [String: AssetMetadataRecord] = [:]
                migrated.reserveCapacity(legacySizes.count)
                for (id, bytes) in legacySizes where bytes > 0 {
                    migrated[id] = AssetMetadataRecord(fileSizeBytes: bytes, isEnriched: false)
                }
                records = migrated
                return records
            }
        } catch {
            records = [:]
        }
        return records
    }

    func record(for assetID: String) -> AssetMetadataRecord? {
        if !isLoaded { _ = loadAll() }
        return records[assetID]
    }

    func setSize(_ bytes: Int64, for assetID: String) {
        if !isLoaded { _ = loadAll() }
        guard bytes > 0 else { return }
        if var existing = records[assetID] {
            guard existing.fileSizeBytes != bytes else { return }
            existing.fileSizeBytes = bytes
            records[assetID] = existing
        } else {
            records[assetID] = AssetMetadataRecord(fileSizeBytes: bytes, isEnriched: false)
        }
        scheduleSave()
    }

    func mergeRecords(_ incoming: [String: AssetMetadataRecord]) {
        if !isLoaded { _ = loadAll() }
        guard !incoming.isEmpty else { return }
        var changed = false
        for (id, rec) in incoming {
            if records[id] != rec {
                records[id] = rec
                changed = true
            }
        }
        if changed {
            scheduleSave()
        }
    }

    func mergeSizes(_ entries: [String: Int64]) {
        if !isLoaded { _ = loadAll() }
        var changed = false
        for (id, bytes) in entries where bytes > 0 {
            if var existing = records[id] {
                if existing.fileSizeBytes != bytes {
                    existing.fileSizeBytes = bytes
                    records[id] = existing
                    changed = true
                }
            } else {
                records[id] = AssetMetadataRecord(fileSizeBytes: bytes, isEnriched: false)
                changed = true
            }
        }
        if changed {
            scheduleSave()
        }
    }

    func updateVideoFPS(_ fps: Double, for assetID: String) {
        if !isLoaded { _ = loadAll() }
        guard fps > 0 else { return }
        if var existing = records[assetID], abs(existing.nominalFPS - fps) > 0.2 {
            existing.nominalFPS = fps
            records[assetID] = existing
            scheduleSave()
        }
    }

    func updateVideoTelemetry(
        for assetID: String,
        fps: Double? = nil,
        isHEVC: Bool? = nil,
        bitrateBps: Double? = nil
    ) {
        if !isLoaded { _ = loadAll() }
        guard var existing = records[assetID] else { return }
        var changed = false
        if let fps, fps > 0, abs(existing.nominalFPS - fps) > 0.2 {
            existing.nominalFPS = fps
            changed = true
        }
        if let isHEVC, existing.isVideoHEVC != isHEVC {
            existing.isVideoHEVC = isHEVC
            changed = true
        }
        if let bitrateBps, bitrateBps > 0 {
            let old = existing.estimatedVideoBitrateBps ?? 0
            if abs(old - bitrateBps) > 50_000 {
                existing.estimatedVideoBitrateBps = bitrateBps
                changed = true
            }
        }
        if changed {
            records[assetID] = existing
            scheduleSave()
        }
    }

    func removeRecords(for assetIDs: Set<String>) {
        if !isLoaded { _ = loadAll() }
        var changed = false
        for id in assetIDs {
            if records.removeValue(forKey: id) != nil {
                changed = true
            }
        }
        if changed {
            scheduleSave()
        }
    }

    func cachedCount() -> Int {
        if !isLoaded { _ = loadAll() }
        return records.count
    }

    func clearAll() {
        pendingSaveTask?.cancel()
        pendingSaveTask = nil
        isLoaded = true
        records.removeAll()
        try? FileManager.default.removeItem(at: fileURL)
    }

    func saveImmediately() {
        pendingSaveTask?.cancel()
        pendingSaveTask = nil
        writeToDisk()
    }

    // MARK: - Full Off-Main-Thread Library Indexing (200-item `autoreleasepool` + `Task.yield`)

    func runFullIndexPass(
        compressedOutputIDs: Set<String> = [],
        compressionSettings: CompressionSettings = .default,
        onProgress: @escaping @Sendable (Int, Int) -> Void
    ) async -> (records: [String: AssetMetadataRecord], summary: LibraryIndexSummary) {
        if !isLoaded { _ = loadAll() }

        let smartScreenRecIDs = Self.fetchLocalIDSet(for: .smartAlbumScreenRecordings)
        let smartRAWIDs = Self.fetchLocalIDSet(for: .smartAlbumRAW)

        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.includeHiddenAssets = false
        options.includeAllBurstAssets = false
        options.predicate = NSPredicate(
            format: "mediaType == %d OR mediaType == %d",
            PHAssetMediaType.image.rawValue,
            PHAssetMediaType.video.rawValue
        )
        let fetchResult = PHAsset.fetchAssets(with: options)
        let total = fetchResult.count
        let box = SendableIndexFetchBox(fetchResult: fetchResult)
        let calendar = Calendar.current

        var updatedRecords = records
        var liveIDs = Set<String>()
        liveIDs.reserveCapacity(total)

        var screenRecordingIDs = smartScreenRecIDs
        var rawIDs = smartRAWIDs
        var totalBytes: Int64 = 0
        var videosBytes: Int64 = 0
        var photosBytes: Int64 = 0
        var screenshotsBytes: Int64 = 0
        var screenRecBytes: Int64 = 0
        var rawBytes: Int64 = 0

        var videosReclaim: Int64 = 0
        var photosReclaim: Int64 = 0
        var screenshotsReclaim: Int64 = 0
        var screenRecReclaim: Int64 = 0
        var rawReclaim: Int64 = 0

        var yearMap: [Int: (count: Int, bytes: Int64)] = [:]

        let chunkSize = 200
        var idx = 0
        while idx < total {
            if Task.isCancelled { break }
            let end = min(idx + chunkSize, total)

            autoreleasepool {
                for i in idx..<end {
                    let asset = box.fetchResult.object(at: i)
                    let id = asset.localIdentifier
                    liveIDs.insert(id)

                    let existing = updatedRecords[id]
                    let hasPrecisionResourceSplit: Bool = {
                        guard let existing else { return false }
                        if existing.isPhoto {
                            if existing.stillPhotoBytes == nil { return false }
                            if existing.isLivePhoto && existing.pairedVideoBytes == nil { return false }
                        }
                        return true
                    }()
                    let rec: AssetMetadataRecord
                    if let existing, existing.isEnriched, existing.fileSizeBytes > 0, hasPrecisionResourceSplit {
                        var copy = existing
                        if smartScreenRecIDs.contains(id) { copy.isScreenRecording = true }
                        if smartRAWIDs.contains(id) { copy.isRAW = true }
                        if copy.creationYear == nil, let ts = copy.creationTimestamp {
                            let comps = calendar.dateComponents([.year, .month], from: Date(timeIntervalSince1970: ts))
                            copy.creationYear = comps.year
                            copy.creationMonth = comps.month
                        }
                        rec = copy
                    } else {
                        rec = Self.inspectAssetMetadata(
                            asset,
                            knownScreenRecordingIDs: smartScreenRecIDs,
                            knownRAWIDs: smartRAWIDs,
                            existingCachedSize: existing?.fileSizeBytes ?? 0,
                            existingFPS: existing?.nominalFPS ?? 0
                        )
                    }

                    updatedRecords[id] = rec
                    if rec.isScreenRecording { screenRecordingIDs.insert(id) }
                    if rec.isRAW { rawIDs.insert(id) }

                    let bytes = rec.fileSizeBytes
                    let isShrunk = compressedOutputIDs.contains(id)
                    let reclaim = rec.estimatedReclaimableBytes(isAlreadyShrunk: isShrunk, settings: compressionSettings)
                    totalBytes += bytes

                    if rec.isVideo {
                        videosBytes += bytes
                        videosReclaim += reclaim
                        if rec.isScreenRecording {
                            screenRecBytes += bytes
                            screenRecReclaim += reclaim
                        }
                    } else if rec.isScreenshot {
                        screenshotsBytes += bytes
                        screenshotsReclaim += reclaim
                    } else if rec.isPhoto {
                        // Photos strictly excludes Screenshots so the 4 core cards have zero overlap.
                        photosBytes += bytes
                        photosReclaim += reclaim
                        if rec.isRAW {
                            rawBytes += bytes
                            rawReclaim += reclaim
                        }
                    }

                    if let year = rec.creationYear {
                        var entry = yearMap[year] ?? (0, 0)
                        entry.count += 1
                        entry.bytes += bytes
                        yearMap[year] = entry
                    }
                }
            }

            idx = end
            onProgress(idx, total)
            await Task.yield()
        }

        if !Task.isCancelled && total > 0 {
            let stale = Set(updatedRecords.keys).subtracting(liveIDs)
            for staleID in stale {
                updatedRecords.removeValue(forKey: staleID)
            }
            records = updatedRecords
            writeToDisk()
        }

        let yearSummaries = yearMap.keys.sorted(by: >).map { year in
            let entry = yearMap[year] ?? (0, 0)
            return YearBucketSummary(year: year, itemCount: entry.count, totalBytes: entry.bytes)
        }

        let summary = LibraryIndexSummary(
            totalItems: total,
            totalIndexedBytes: totalBytes,
            videosBytes: videosBytes,
            photosBytes: photosBytes,
            screenshotsBytes: screenshotsBytes,
            screenRecordingsBytes: screenRecBytes,
            rawBytes: rawBytes,
            videosReclaimableBytes: videosReclaim,
            photosReclaimableBytes: photosReclaim,
            screenshotsReclaimableBytes: screenshotsReclaim,
            screenRecordingsReclaimableBytes: screenRecReclaim,
            rawReclaimableBytes: rawReclaim,
            screenRecordingIDs: screenRecordingIDs,
            rawIDs: rawIDs,
            yearSummaries: yearSummaries
        )

        return (updatedRecords, summary)
    }

    // MARK: - Synchronous Single-Asset Inspection Helpers (Nonisolated)

    nonisolated static func fetchLocalIDSet(for subtype: PHAssetCollectionSubtype) -> Set<String> {
        let collections = PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: subtype, options: nil)
        guard let album = collections.firstObject else { return [] }
        let assets = PHAsset.fetchAssets(in: album, options: nil)
        var ids = Set<String>()
        ids.reserveCapacity(assets.count)
        assets.enumerateObjects { asset, _, _ in
            ids.insert(asset.localIdentifier)
        }
        return ids
    }

    /// Detects Screen Recordings reliably via smart album membership OR `RPReplay` filename prefix.
    nonisolated static func isScreenRecordingAsset(
        _ asset: PHAsset,
        knownSmartAlbumIDs: Set<String> = []
    ) -> Bool {
        guard asset.mediaType == .video else { return false }
        if knownSmartAlbumIDs.contains(asset.localIdentifier) { return true }
        let resources = PHAssetResource.assetResources(for: asset)
        for resource in resources {
            if resource.originalFilename.lowercased().hasPrefix("rpreplay") {
                return true
            }
        }
        return false
    }

    /// Safe KVC file-size computation summing `PHAssetResource.assetResources(for:)`.
    nonisolated static func computeAssetByteSize(_ asset: PHAsset) -> Int64 {
        let resources = PHAssetResource.assetResources(for: asset)
        var total: Int64 = 0
        for resource in resources {
            let rawValue = resource.value(forKey: "fileSize")
            let size: Int64 = (rawValue as? Int64) ?? (rawValue as? NSNumber)?.int64Value ?? 0
            if size > 0 { total += size }
        }
        return total
    }

    /// Inspects all lightweight `PHAsset` + `PHAssetResource` metadata without decoding pixels or audio tracks.
    nonisolated static func inspectAssetMetadata(
        _ asset: PHAsset,
        knownScreenRecordingIDs: Set<String> = [],
        knownRAWIDs: Set<String> = [],
        existingCachedSize: Int64 = 0,
        existingFPS: Double = 0
    ) -> AssetMetadataRecord {
        let id = asset.localIdentifier
        let resources = PHAssetResource.assetResources(for: asset)

        var totalBytes: Int64 = 0
        var fullSizePhotoBytes: Int64 = 0
        var basePhotoBytes: Int64 = 0
        var fullSizePairedVideoBytes: Int64 = 0
        var basePairedVideoBytes: Int64 = 0
        var isScreenRec = knownScreenRecordingIDs.contains(id)
        var isRAW = knownRAWIDs.contains(id)
        var isPNG = false
        var isHEIC = false
        var primaryUTI: String?

        for resource in resources {
            let rawValue = resource.value(forKey: "fileSize")
            let size: Int64 = (rawValue as? Int64) ?? (rawValue as? NSNumber)?.int64Value ?? 0
            if size > 0 { totalBytes += size }

            switch resource.type {
            case .fullSizePhoto:
                if size > 0 { fullSizePhotoBytes = size }
            case .photo:
                if size > 0 { basePhotoBytes = size }
            case .fullSizePairedVideo:
                if size > 0 { fullSizePairedVideoBytes = size }
            case .pairedVideo:
                if size > 0 { basePairedVideoBytes = size }
            default:
                break
            }

            let filenameLower = resource.originalFilename.lowercased()
            if asset.mediaType == .video && filenameLower.hasPrefix("rpreplay") {
                isScreenRec = true
            }

            if primaryUTI == nil {
                primaryUTI = resource.uniformTypeIdentifier
            }

            if asset.mediaType == .image {
                let uti = resource.uniformTypeIdentifier
                let ext = (filenameLower as NSString).pathExtension
                let utType = UTType(uti)
                if utType?.conforms(to: .rawImage) == true
                    || ext == "dng" || ext == "raw" || ext == "cr2" || ext == "cr3" || ext == "nef" || ext == "arw" || ext == "raf"
                {
                    isRAW = true
                    primaryUTI = uti
                }
            }
        }

        // Determine active still image format strictly from the primary rendered still resource
        // (.fullSizePhoto ?? .photo ?? first) so edited PNG/HEIC photos never set BOTH isPNG & isHEIC!
        if asset.mediaType == .image && !isRAW {
            let primaryStill = resources.first(where: { $0.type == .fullSizePhoto })
                ?? resources.first(where: { $0.type == .photo })
                ?? resources.first
            if let primaryStill {
                let uti = primaryStill.uniformTypeIdentifier
                let ext = (primaryStill.originalFilename as NSString).pathExtension.lowercased()
                let utType = UTType(uti)
                primaryUTI = uti
                if utType?.conforms(to: .png) == true || ext == "png" {
                    isPNG = true
                } else if utType?.conforms(to: .heic) == true || utType?.conforms(to: .heif) == true || ext == "heic" {
                    isHEIC = true
                }
            }
        }

        let resolvedStillBytes: Int64? = {
            if fullSizePhotoBytes > 0 { return fullSizePhotoBytes }
            if basePhotoBytes > 0 { return basePhotoBytes }
            return nil
        }()
        let resolvedPairedVideoBytes: Int64? = {
            if fullSizePairedVideoBytes > 0 { return fullSizePairedVideoBytes }
            if basePairedVideoBytes > 0 { return basePairedVideoBytes }
            return nil
        }()

        let resolvedBytes = totalBytes > 0 ? totalBytes : existingCachedSize
        let inferredFPS: Double = {
            if existingFPS > 0 { return existingFPS }
            if asset.mediaSubtypes.contains(.videoHighFrameRate) { return 120.0 }
            if asset.mediaType == .video { return 30.0 }
            return 0
        }()

        let creationDate = asset.creationDate
        let comps = creationDate.map { Calendar.current.dateComponents([.year, .month], from: $0) }

        return AssetMetadataRecord(
            fileSizeBytes: resolvedBytes,
            pixelWidth: asset.pixelWidth,
            pixelHeight: asset.pixelHeight,
            duration: asset.mediaType == .video ? asset.duration : 0,
            mediaTypeRaw: asset.mediaType.rawValue,
            mediaSubtypesRaw: asset.mediaSubtypes.rawValue,
            isScreenRecording: isScreenRec,
            isRAW: isRAW,
            isPNG: isPNG,
            isHEIC: isHEIC,
            isLivePhoto: asset.mediaSubtypes.contains(.photoLive),
            creationTimestamp: creationDate?.timeIntervalSince1970,
            creationYear: comps?.year,
            creationMonth: comps?.month,
            hasLocation: asset.location != nil,
            nominalFPS: inferredFPS,
            uniformTypeHint: primaryUTI,
            isEnriched: true,
            stillPhotoBytes: resolvedStillBytes,
            pairedVideoBytes: resolvedPairedVideoBytes
        )
    }

    // MARK: - Persistence

    private func scheduleSave(delayNanoseconds: UInt64 = 900_000_000) {
        pendingSaveTask?.cancel()
        pendingSaveTask = Task {
            do {
                try await Task.sleep(nanoseconds: delayNanoseconds)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self.writeToDisk()
        }
    }

    private func writeToDisk() {
        do {
            let payload = EnrichedMetadataCachePayload(schemaVersion: 5, records: records)
            let data = try JSONEncoder().encode(payload)
            try data.write(to: fileURL, options: [.atomic])
        } catch {
            // Non-fatal.
        }
    }
}
