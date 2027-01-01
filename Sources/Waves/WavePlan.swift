import Foundation

/// High-level segmented mode in `WavePlannerView`.
enum WaveSplitCategory: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case percentage
    case fixedCount
    case storageWeightGB
    case byFolder

    var id: String { rawValue }

    var title: String {
        switch self {
        case .percentage: return L10n.pick("Percent", ar: "نسبة")
        case .fixedCount: return L10n.pick("Count", ar: "العدد")
        case .storageWeightGB: return L10n.pick("Balanced GB", ar: "حسب الحجم")
        case .byFolder: return L10n.pick("By Folder", ar: "حسب المجلد")
        }
    }
}

enum WaveFolderGrouping: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case year
    case month
    case sizeTier

    var id: String { rawValue }

    var title: String {
        switch self {
        case .year: return L10n.pick("Year", ar: "السنة")
        case .month: return L10n.pick("Month", ar: "الشهر")
        case .sizeTier: return L10n.pick("Size Tier", ar: "فئة الحجم")
        }
    }
}

/// Exact Divide & Conquer splitting strategy persisted inside `Documents/wave_plans.json`.
enum WaveSplitStrategy: Codable, Hashable, Sendable {
    case percentage(Int)            // 10, 20, 25, 50
    case fixedCount(Int)            // 50, 100, 250, 500, custom
    case storageWeightGB(Double)    // 2.0, 5.0, 10.0 GB balanced chunks
    case byFolder(WaveFolderGrouping)

    var summaryLabel: String {
        switch self {
        case .percentage(let pct): return L10n.pick("\(pct)% Chunks", ar: "دفعات \(pct)%")
        case .fixedCount(let count): return L10n.pick("\(L10n.num(count))/wave", ar: "\(L10n.num(count))/دفعة")
        case .storageWeightGB(let gb): return L10n.pick("\(Int(gb)) GB/wave", ar: "\(Int(gb)) GB/دفعة")
        case .byFolder(let grouping): return L10n.pick("By \(grouping.title)", ar: "حسب \(grouping.title)")
        }
    }
}

/// Ordering applied to assets before splitting into waves.
enum WaveSortMode: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case largestFirst
    case bloatRateFirst
    case highestBloatFirst
    case oldestFirst
    case newestFirst

    var id: String { rawValue }

    var title: String {
        switch self {
        case .largestFirst: return L10n.pick("Largest First", ar: "الأكبر حجماً")
        case .bloatRateFirst: return L10n.pick("Bloat Rate (MB/min)", ar: "معدل الحجم (MB/دقيقة)")
        case .highestBloatFirst: return L10n.pick("Biggest Savings First", ar: "الأعلى توفيراً")
        case .oldestFirst: return L10n.pick("Oldest First", ar: "الأقدم أولاً")
        case .newestFirst: return L10n.pick("Newest First", ar: "الأحدث أولاً")
        }
    }

    static func availableModes(for scope: CompressionMediaScope) -> [WaveSortMode] {
        scope == .photosOnly
            ? [.largestFirst, .highestBloatFirst, .oldestFirst, .newestFirst]
            : WaveSortMode.allCases
    }
}

/// Persistent progress status of a single wave chunk.
enum WaveChunkStatus: Codable, Hashable, Sendable {
    case ready
    case paused(completedCount: Int)
    case completed(shrunkCount: Int, skippedCount: Int, savedBytes: Int64)

    var isCompleted: Bool {
        if case .completed = self { return true }
        return false
    }

    var savedBytes: Int64 {
        if case .completed(_, _, let saved) = self { return saved }
        return 0
    }
}

/// Single actionable wave inside a Divide & Conquer mission checklist.
struct WaveChunk: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    var index: Int
    var title: String
    var assetIDs: [String]
    var totalBytes: Int64
    var estimatedSavingsBytes: Int64
    var status: WaveChunkStatus
    var averageVideoBloatRateMBPerMin: Double?

    var displayTitle: String {
        L10n.localizeBucketTitle(title)
    }

    init(
        id: UUID = UUID(),
        index: Int,
        title: String,
        assetIDs: [String],
        totalBytes: Int64,
        estimatedSavingsBytes: Int64,
        status: WaveChunkStatus = .ready,
        averageVideoBloatRateMBPerMin: Double? = nil
    ) {
        self.id = id
        self.index = index
        self.title = title
        self.assetIDs = assetIDs
        self.totalBytes = max(0, totalBytes)
        self.estimatedSavingsBytes = max(0, estimatedSavingsBytes)
        self.status = status
        if let rate = averageVideoBloatRateMBPerMin, rate.isFinite && rate > 0 {
            self.averageVideoBloatRateMBPerMin = rate
        } else {
            self.averageVideoBloatRateMBPerMin = nil
        }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.index = try c.decodeIfPresent(Int.self, forKey: .index) ?? 1
        self.title = try c.decodeIfPresent(String.self, forKey: .title) ?? "Wave"
        self.assetIDs = try c.decodeIfPresent([String].self, forKey: .assetIDs) ?? []
        self.totalBytes = max(0, try c.decodeIfPresent(Int64.self, forKey: .totalBytes) ?? 0)
        self.estimatedSavingsBytes = max(0, try c.decodeIfPresent(Int64.self, forKey: .estimatedSavingsBytes) ?? 0)
        self.status = try c.decodeIfPresent(WaveChunkStatus.self, forKey: .status) ?? .ready
        if let rate = try c.decodeIfPresent(Double.self, forKey: .averageVideoBloatRateMBPerMin),
           rate.isFinite && rate > 0
        {
            self.averageVideoBloatRateMBPerMin = rate
        } else {
            self.averageVideoBloatRateMBPerMin = nil
        }
    }
}

/// Saved/pinned Divide & Conquer mission persisted per bucket in `Documents/wave_plans.json`.
struct WavePlan: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    let bucketID: String
    var title: String
    var category: StorageCategory
    var targetAlbumID: String?
    var strategy: WaveSplitStrategy
    var sortMode: WaveSortMode
    var excludeAlreadyShrunk: Bool
    var chunks: [WaveChunk]
    var createdAt: Date
    var updatedAt: Date

    var completedWaveCount: Int {
        chunks.filter { $0.status.isCompleted }.count
    }

    var totalSavedBytes: Int64 {
        chunks.reduce(0) { $0 + $1.status.savedBytes }
    }

    var totalItemCount: Int {
        chunks.reduce(0) { $0 + $1.assetIDs.count }
    }

    init(
        id: UUID = UUID(),
        bucketID: String,
        title: String,
        category: StorageCategory,
        targetAlbumID: String?,
        strategy: WaveSplitStrategy,
        sortMode: WaveSortMode,
        excludeAlreadyShrunk: Bool,
        chunks: [WaveChunk],
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.bucketID = bucketID
        self.title = title
        self.category = category
        self.targetAlbumID = targetAlbumID
        self.strategy = strategy
        self.sortMode = sortMode
        self.excludeAlreadyShrunk = excludeAlreadyShrunk
        self.chunks = chunks
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.bucketID = try c.decodeIfPresent(String.self, forKey: .bucketID) ?? ""
        self.title = try c.decodeIfPresent(String.self, forKey: .title) ?? "Wave Plan"
        self.category = try c.decodeIfPresent(StorageCategory.self, forKey: .category) ?? .videos
        self.targetAlbumID = try c.decodeIfPresent(String.self, forKey: .targetAlbumID)
        self.strategy = try c.decodeIfPresent(WaveSplitStrategy.self, forKey: .strategy) ?? .fixedCount(100)
        self.sortMode = try c.decodeIfPresent(WaveSortMode.self, forKey: .sortMode) ?? .largestFirst
        self.excludeAlreadyShrunk = try c.decodeIfPresent(Bool.self, forKey: .excludeAlreadyShrunk) ?? true
        self.chunks = try c.decodeIfPresent([WaveChunk].self, forKey: .chunks) ?? []
        self.createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        self.updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }
}

/// Launch descriptor passed to `ActiveWaveRunnerView` from Wave Planner, Quick Shrink, or Grid Browser.
struct ActiveWaveLaunch: Identifiable, Hashable, Sendable {
    let id: UUID
    let title: String
    let assetIDs: [String]
    let category: StorageCategory
    let targetAlbumID: String?
    let planID: UUID?
    let chunkID: UUID?
    let paceModeOverride: CompressionPaceMode?
    let respectSkipAlreadyShrunk: Bool
    let resumedQueueState: PersistedBatchQueueState?

    init(
        id: UUID = UUID(),
        title: String,
        assetIDs: [String],
        category: StorageCategory,
        targetAlbumID: String?,
        planID: UUID?,
        chunkID: UUID?,
        paceModeOverride: CompressionPaceMode? = nil,
        respectSkipAlreadyShrunk: Bool = true,
        resumedQueueState: PersistedBatchQueueState? = nil
    ) {
        self.id = id
        self.title = title
        self.assetIDs = assetIDs
        self.category = category
        self.targetAlbumID = targetAlbumID
        self.planID = planID
        self.chunkID = chunkID
        self.paceModeOverride = paceModeOverride
        self.respectSkipAlreadyShrunk = respectSkipAlreadyShrunk
        self.resumedQueueState = resumedQueueState
    }

    static func == (lhs: ActiveWaveLaunch, rhs: ActiveWaveLaunch) -> Bool {
        lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

// MARK: - Off-Main-Thread Wave Splitting Engine

enum WavePlanBuilder {
    static func buildPlan(
        bucket: MediaBucket,
        assetIDs: [String],
        strategy: WaveSplitStrategy,
        sortMode: WaveSortMode,
        excludeAlreadyShrunk: Bool,
        settings: CompressionSettings = .default,
        metadataByID: [String: AssetMetadataRecord],
        compressedOutputIDs: Set<String>,
        excludedAssetIDs: Set<String> = []
    ) async -> WavePlan {
        await Task.detached(priority: .userInitiated) {
            // Pre-filter using CompressionPlanner so waves ONLY contain genuinely shrinkable items
            // (never packing trashed originals, Live Photos when Skip Live is on, or already-lean files!).
            let eligible = assetIDs.filter { id in
                if excludedAssetIDs.contains(id) { return false }
                let isShrunk = compressedOutputIDs.contains(id)
                if excludeAlreadyShrunk && isShrunk { return false }
                guard let rec = metadataByID[id], rec.isEnriched && (rec.isVideo || rec.isPhoto) else {
                    // Unindexed / un-enriched item: keep eligible so we never silently lose items before indexing completes
                    return true
                }
                let plan = CompressionPlanner.plan(
                    record: rec,
                    isAlreadyShrunk: isShrunk,
                    settings: settings,
                    respectSkipAlreadyShrunk: excludeAlreadyShrunk
                )
                return !plan.willSkip
            }

            let sorted: [String]
            switch sortMode {
            case .largestFirst:
                sorted = eligible.sorted { (metadataByID[$0]?.fileSizeBytes ?? 0) > (metadataByID[$1]?.fileSizeBytes ?? 0) }
            case .bloatRateFirst:
                sorted = eligible.sorted { lhs, rhs in
                    let lr = metadataByID[lhs]?.videoBloatRateMBPerMin ?? -1
                    let rr = metadataByID[rhs]?.videoBloatRateMBPerMin ?? -1
                    if lr != rr { return lr > rr }
                    return (metadataByID[lhs]?.fileSizeBytes ?? 0) > (metadataByID[rhs]?.fileSizeBytes ?? 0)
                }
            case .highestBloatFirst:
                sorted = eligible.sorted {
                    let ls = metadataByID[$0]?.bloatScore(isAlreadyShrunk: compressedOutputIDs.contains($0), settings: settings) ?? 0
                    let rs = metadataByID[$1]?.bloatScore(isAlreadyShrunk: compressedOutputIDs.contains($1), settings: settings) ?? 0
                    if ls == rs { return (metadataByID[$0]?.fileSizeBytes ?? 0) > (metadataByID[$1]?.fileSizeBytes ?? 0) }
                    return ls > rs
                }
            case .oldestFirst:
                sorted = eligible.sorted { (metadataByID[$0]?.creationTimestamp ?? 0) < (metadataByID[$1]?.creationTimestamp ?? 0) }
            case .newestFirst:
                sorted = eligible.sorted { (metadataByID[$0]?.creationTimestamp ?? 0) > (metadataByID[$1]?.creationTimestamp ?? 0) }
            }

            func makeChunk(index: Int, title: String, ids: [String]) -> WaveChunk {
                var totalB: Int64 = 0
                var estSave: Int64 = 0
                var videoBytesSum: Int64 = 0
                var videoDurSum: TimeInterval = 0
                var videoCount = 0
                for id in ids {
                    if let rec = metadataByID[id] {
                        totalB += rec.fileSizeBytes
                        if rec.isVideo && rec.fileSizeBytes > 0 && rec.duration.isFinite && rec.duration > 0 {
                            videoCount += 1
                            videoBytesSum += rec.fileSizeBytes
                            videoDurSum += rec.duration
                        }
                        let isShrunk = compressedOutputIDs.contains(id)
                        let plan = CompressionPlanner.plan(
                            record: rec,
                            isAlreadyShrunk: isShrunk,
                            settings: settings,
                            respectSkipAlreadyShrunk: excludeAlreadyShrunk
                        )
                        if case .willCompress(let outBytes, _, _) = plan, rec.fileSizeBytes > 0 {
                            estSave += max(0, rec.fileSizeBytes - outBytes)
                        }
                    }
                }
                let avgRate = videoCount > 0
                    ? AssetMetadataRecord.computeVideoBloatRateMBPerMin(
                        fileSizeBytes: videoBytesSum,
                        durationSeconds: videoDurSum
                    )
                    : nil
                return WaveChunk(
                    index: index,
                    title: title,
                    assetIDs: ids,
                    totalBytes: totalB,
                    estimatedSavingsBytes: estSave,
                    averageVideoBloatRateMBPerMin: avgRate
                )
            }

            var chunks: [WaveChunk] = []
            guard !sorted.isEmpty else {
                return WavePlan(
                    bucketID: bucket.id,
                    title: "\(bucket.title) — \(strategy.summaryLabel)",
                    category: bucket.bucketKind.defaultStorageCategory,
                    targetAlbumID: bucket.albumIdentifier,
                    strategy: strategy,
                    sortMode: sortMode,
                    excludeAlreadyShrunk: excludeAlreadyShrunk,
                    chunks: []
                )
            }

            switch strategy {
            case .percentage(let pct):
                let clampedPct = max(5, min(100, pct))
                let chunkSize = max(1, Int(ceil(Double(sorted.count) * (Double(clampedPct) / 100.0))))
                var start = 0
                var waveNum = 1
                while start < sorted.count {
                    let end = min(start + chunkSize, sorted.count)
                    chunks.append(makeChunk(index: waveNum, title: "Wave \(waveNum)", ids: Array(sorted[start..<end])))
                    start = end
                    waveNum += 1
                }

            case .fixedCount(let rawCount):
                let chunkSize = max(1, rawCount)
                var start = 0
                var waveNum = 1
                while start < sorted.count {
                    let end = min(start + chunkSize, sorted.count)
                    chunks.append(makeChunk(index: waveNum, title: "Wave \(waveNum)", ids: Array(sorted[start..<end])))
                    start = end
                    waveNum += 1
                }

            case .storageWeightGB(let targetGB):
                let budgetBytes = Int64(max(0.5, targetGB) * 1_000_000_000.0)
                let fallbackMaxItemsPerWave = 250
                var currentIDs: [String] = []
                var currentBytes: Int64 = 0
                var waveNum = 1

                for id in sorted {
                    let itemBytes = metadataByID[id]?.fileSizeBytes ?? 0
                    let exceedsBudget = !currentIDs.isEmpty
                        && (currentBytes + itemBytes > budgetBytes || currentIDs.count >= fallbackMaxItemsPerWave)
                    if exceedsBudget {
                        chunks.append(makeChunk(index: waveNum, title: "Wave \(waveNum)", ids: currentIDs))
                        currentIDs = []
                        currentBytes = 0
                        waveNum += 1
                    }
                    currentIDs.append(id)
                    currentBytes += itemBytes
                }
                if !currentIDs.isEmpty {
                    chunks.append(makeChunk(index: waveNum, title: "Wave \(waveNum)", ids: currentIDs))
                }

            case .byFolder(let grouping):
                var bucketsMap: [String: (title: String, order: Int, ids: [String])] = [:]

                for id in sorted {
                    let rec = metadataByID[id]
                    let key: String
                    let title: String
                    let order: Int

                    switch grouping {
                    case .year:
                        if let y = rec?.creationYear {
                            let yStr = String(y)
                            key = yStr; title = yStr; order = -y
                        } else {
                            key = "unknown"; title = "Unknown Year"; order = 999_999
                        }

                    case .month:
                        if let y = rec?.creationYear, let m = rec?.creationMonth {
                            let enShortMonths = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
                            let shortMonth = (1...12).contains(m) ? enShortMonths[m - 1] : "\(m)"
                            key = String(format: "%04d-%02d", y, m)
                            title = "\(shortMonth) \(String(y))"
                            order = -(y * 100 + m)
                        } else {
                            key = "unknown"; title = "Unknown Date"; order = 999_999
                        }

                    case .sizeTier:
                        let b = rec?.fileSizeBytes ?? 0
                        if rec?.isVideo == true {
                            if b >= 500_000_000 { key = "v1"; title = "Monsters (>500 MB)"; order = 1 }
                            else if b >= 100_000_000 { key = "v2"; title = "Heavy (100–500 MB)"; order = 2 }
                            else if b >= 25_000_000 { key = "v3"; title = "Medium (25–100 MB)"; order = 3 }
                            else { key = "v4"; title = "Compact (<25 MB)"; order = 4 }
                        } else {
                            if b >= 15_000_000 { key = "p1"; title = "Huge (>15 MB)"; order = 1 }
                            else if b >= 5_000_000 { key = "p2"; title = "Heavy (5–15 MB)"; order = 2 }
                            else if b >= 2_000_000 { key = "p3"; title = "Medium (2–5 MB)"; order = 3 }
                            else { key = "p4"; title = "Light (<2 MB)"; order = 4 }
                        }
                    }

                    var entry = bucketsMap[key] ?? (title, order, [])
                    entry.ids.append(id)
                    bucketsMap[key] = entry
                }

                let orderedGroups = bucketsMap.values.sorted { $0.order < $1.order }
                for (offset, group) in orderedGroups.enumerated() where !group.ids.isEmpty {
                    chunks.append(makeChunk(index: offset + 1, title: group.title, ids: group.ids))
                }
            }

            return WavePlan(
                bucketID: bucket.id,
                title: "\(bucket.title) — \(strategy.summaryLabel) (\(chunks.count) \(chunks.count == 1 ? "Wave" : "Waves"))",
                category: bucket.bucketKind.defaultStorageCategory,
                targetAlbumID: bucket.albumIdentifier,
                strategy: strategy,
                sortMode: sortMode,
                excludeAlreadyShrunk: excludeAlreadyShrunk,
                chunks: chunks
            )
        }.value
    }
}

// MARK: - Persisted Mission Checklist Store (`Documents/wave_plans.json`)

actor WavePlanStore {
    private let fileURL: URL
    private var plansByBucketID: [String: WavePlan] = [:]
    private var isLoaded = false

    init(filename: String = "wave_plans.json") {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.fileURL = docs.appendingPathComponent(filename)
    }

    func loadAll() -> [String: WavePlan] {
        if isLoaded { return plansByBucketID }
        isLoaded = true
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            plansByBucketID = [:]
            return plansByBucketID
        }
        do {
            let data = try Data(contentsOf: fileURL)
            plansByBucketID = try JSONDecoder().decode([String: WavePlan].self, from: data)
        } catch {
            plansByBucketID = [:]
        }
        return plansByBucketID
    }

    func plan(for bucketID: String) -> WavePlan? {
        if !isLoaded { _ = loadAll() }
        return plansByBucketID[bucketID]
    }

    func savePlan(_ plan: WavePlan) {
        if !isLoaded { _ = loadAll() }
        var updated = plan
        updated.updatedAt = Date()
        plansByBucketID[plan.bucketID] = updated
        writeToDisk()
    }

    func updateChunkStatus(planID: UUID, chunkID: UUID, status: WaveChunkStatus) {
        if !isLoaded { _ = loadAll() }
        for (bucketID, var plan) in plansByBucketID where plan.id == planID {
            if let idx = plan.chunks.firstIndex(where: { $0.id == chunkID }) {
                plan.chunks[idx].status = status
                plan.updatedAt = Date()
                plansByBucketID[bucketID] = plan
                writeToDisk()
            }
            return
        }
    }

    func removePlan(for bucketID: String) {
        if !isLoaded { _ = loadAll() }
        plansByBucketID.removeValue(forKey: bucketID)
        writeToDisk()
    }

    private func writeToDisk() {
        do {
            let data = try JSONEncoder().encode(plansByBucketID)
            try data.write(to: fileURL, options: [.atomic])
        } catch {
            // Non-fatal.
        }
    }
}
