import Darwin
import Foundation

/// Live APFS volume storage breakdown read from `URLResourceValues`.
struct DeviceStorageSnapshot: Equatable, Sendable {
    let totalCapacityBytes: Int64
    let rawFreeBytes: Int64
    let availableForImportantUsageBytes: Int64

    /// Estimated APFS purgeable space (`max(0, availableForImportantUsage - rawFree)`).
    var estimatedPurgeableBytes: Int64 {
        max(0, availableForImportantUsageBytes - rawFreeBytes)
    }

    /// Approximate actively used space excluding APFS purgeable caches.
    var activeUsedBytes: Int64 {
        max(0, totalCapacityBytes - availableForImportantUsageBytes)
    }

    var usedFraction: Double {
        guard totalCapacityBytes > 0 else { return 0 }
        let ratio = Double(activeUsedBytes) / Double(totalCapacityBytes)
        return ratio.isFinite ? min(max(ratio, 0), 1) : 0
    }

    var purgeableFraction: Double {
        guard totalCapacityBytes > 0 else { return 0 }
        let ratio = Double(estimatedPurgeableBytes) / Double(totalCapacityBytes)
        return ratio.isFinite ? min(max(ratio, 0), 1) : 0
    }

    var rawFreeFraction: Double {
        guard totalCapacityBytes > 0 else { return 0 }
        let ratio = Double(rawFreeBytes) / Double(totalCapacityBytes)
        return ratio.isFinite ? min(max(ratio, 0), 1) : 0
    }
}

enum CacheCleanPhase: String, Sendable {
    case allocating
    case releasingAndWaiting
    case measuring

    var label: String {
        switch self {
        case .allocating: return L10n.pick("Triggering iOS CacheDelete…", ar: "جارٍ تحفيز تنظيف كاش iOS…")
        case .releasingAndWaiting: return L10n.pick("Releasing scratch & waiting for eviction…", ar: "جارٍ تحرير الملفات المؤقتة وانتظار الإخلاء…")
        case .measuring: return L10n.pick("Measuring reclaimed raw free space…", ar: "جارٍ قياس المساحة المحرّرة…")
        }
    }
}

struct CacheCleanProgress: Sendable {
    let currentPass: Int
    let maxPasses: Int
    let phase: CacheCleanPhase
    let allocatedInPassBytes: Int64
    let currentSnapshot: DeviceStorageSnapshot
}

struct CacheCleanPassReport: Identifiable, Equatable, Sendable {
    let passNumber: Int
    let beforeRawFreeBytes: Int64
    let afterRawFreeBytes: Int64
    let peakAllocatedBytes: Int64
    let hitENOSPC: Bool
    let usedWriteFallback: Bool

    var id: Int { passNumber }
    var rawFreeGainBytes: Int64 { afterRawFreeBytes - beforeRawFreeBytes }
}

struct CacheCleanSummary: Equatable, Sendable {
    let before: DeviceStorageSnapshot
    let after: DeviceStorageSnapshot
    let passes: [CacheCleanPassReport]
    let wasCancelled: Bool
    let stoppedAtSafetyFloor: Bool

    var netRawFreeReclaimedBytes: Int64 {
        max(0, after.rawFreeBytes - before.rawFreeBytes)
    }

    var purgeableDeltaBytes: Int64 {
        max(0, before.estimatedPurgeableBytes - after.estimatedPurgeableBytes)
    }
}

/// Safe, sandbox-compliant APFS Purgeable Cache Cleaner that requests iOS `CacheDelete` eviction:
/// - Dedicated scratch directory strictly inside `Application Support` with `isExcludedFromBackup = true` (NEVER `tmp/`)
/// - Mandatory launch sweep deleting any leftover scratch files on every app startup
/// - Strict **150 MB raw-free safety floor** (stops immediately at floor or `ENOSPC`)
/// - Up to 5 cancellable passes allocating 64–128 MB chunks via `fcntl(fd, F_PREALLOCATE, ...)` verified
///   with `fstat` (`st_blocks * 512`), falling back to bounded `autoreleasepool` non-zero writes only if APFS
///   does not commit physical blocks
/// - Guaranteed `defer` scratch cleanup after EVERY pass + ~1.2s wait for async `CacheDelete` eviction
/// - Early-stop when a pass gains `< 15 MB`.
enum CacheCleanerService {
    static let maxPasses = 5
    static let safetyFloorBytes: Int64 = 150 * 1_048_576          // 150 MB strict raw-free floor
    static let safetyMarginBytes: Int64 = 8 * 1_048_576           // Extra 8 MB buffer above 150 MB floor
    static let minimumUsefulGainBytes: Int64 = 15 * 1_048_576     // 15 MB early-stop threshold
    static let largeChunkBytes: Int64 = 128 * 1_048_576           // 128 MB chunk
    static let mediumChunkBytes: Int64 = 64 * 1_048_576           // 64 MB chunk
    static let minimumChunkBytes: Int64 = 16 * 1_048_576          // 16 MB tail chunk above floor
    static let writeBufferBytes: Int = 4 * 1_048_576              // 4 MB reusable non-zero write buffer
    static let cacheDeleteWaitNanoseconds: UInt64 = 1_200_000_000 // 1.2 seconds

    static var minimumRequiredRawFreeToStartBytes: Int64 {
        safetyFloorBytes + minimumChunkBytes + safetyMarginBytes
    }

    private static let scratchFolderName = "SwipeCleanCacheTrigger"

    // MARK: - Live Volume Breakdown

    nonisolated static func readStorageSnapshot() -> DeviceStorageSnapshot {
        let homeURL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        let keys: Set<URLResourceKey> = [
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey
        ]

        guard let values = try? homeURL.resourceValues(forKeys: keys) else {
            return DeviceStorageSnapshot(
                totalCapacityBytes: 0,
                rawFreeBytes: 0,
                availableForImportantUsageBytes: 0
            )
        }

        let total = Int64(max(0, values.volumeTotalCapacity ?? 0))
        let rawFree = Int64(max(0, values.volumeAvailableCapacity ?? 0))
        let important = max(rawFree, values.volumeAvailableCapacityForImportantUsage ?? rawFree)

        return DeviceStorageSnapshot(
            totalCapacityBytes: total,
            rawFreeBytes: rawFree,
            availableForImportantUsageBytes: important
        )
    }

    // MARK: - Dedicated Application Support Scratch Directory & Mandatory Launch Sweep

    nonisolated static func scratchDirectoryURL() -> URL? {
        guard let appSupport = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first else {
            return nil
        }
        return appSupport.appendingPathComponent(scratchFolderName, isDirectory: true)
    }

    /// Creates the dedicated `Application Support/SwipeCleanCacheTrigger/` directory and marks it
    /// `isExcludedFromBackup = true` so iCloud Backup never syncs scratch space.
    private nonisolated static func prepareScratchDirectory() -> URL? {
        guard let dirURL = scratchDirectoryURL() else { return nil }
        let fm = FileManager.default
        if !fm.fileExists(atPath: dirURL.path) {
            do {
                try fm.createDirectory(at: dirURL, withIntermediateDirectories: true)
            } catch {
                return nil
            }
        }
        var rv = URLResourceValues()
        rv.isExcludedFromBackup = true
        var mutableURL = dirURL
        try? mutableURL.setResourceValues(rv)
        return dirURL
    }

    /// Mandatory launch & post-pass sweep deleting EVERY file inside `Application Support/SwipeCleanCacheTrigger/`.
    nonisolated static func sweepLeftoverScratchFiles() {
        guard let dirURL = scratchDirectoryURL() else { return }
        let fm = FileManager.default
        guard fm.fileExists(atPath: dirURL.path) else { return }
        guard let contents = try? fm.contentsOfDirectory(
            at: dirURL,
            includingPropertiesForKeys: nil,
            options: []
        ) else {
            return
        }
        for fileURL in contents {
            try? fm.removeItem(at: fileURL)
        }
    }

    // MARK: - Multi-Pass Safe CacheDelete Trigger

    static func runMultiPassCleanup(
        onProgress: @escaping @Sendable (CacheCleanProgress) -> Void
    ) async -> CacheCleanSummary {
        let worker: Task<CacheCleanSummary, Never> = Task.detached(priority: .userInitiated) {
            // Belt-and-suspenders sweep before AND after entire run
            sweepLeftoverScratchFiles()
            defer { sweepLeftoverScratchFiles() }

            let initialSnapshot = readStorageSnapshot()
            guard let scratchDir = prepareScratchDirectory() else {
                return CacheCleanSummary(
                    before: initialSnapshot,
                    after: initialSnapshot,
                    passes: [],
                    wasCancelled: false,
                    stoppedAtSafetyFloor: false
                )
            }

            // Build one reusable non-zero pattern buffer in case APFS F_PREALLOCATE doesn't commit blocks
            let patternBuffer = makeNonZeroPatternBuffer(length: writeBufferBytes)

            var reports: [CacheCleanPassReport] = []
            var wasCancelled = false
            var stoppedAtFloor = false

            for pass in 1...maxPasses {
                if Task.isCancelled {
                    wasCancelled = true
                    break
                }

                let beforePass = readStorageSnapshot()
                if beforePass.rawFreeBytes <= minimumRequiredRawFreeToStartBytes {
                    stoppedAtFloor = true
                    break
                }

                onProgress(
                    CacheCleanProgress(
                        currentPass: pass,
                        maxPasses: maxPasses,
                        phase: .allocating,
                        allocatedInPassBytes: 0,
                        currentSnapshot: beforePass
                    )
                )

                // Single pass allocation with GUARANTEED defer cleanup of ALL scratch files after EVERY pass!
                let passAllocation = runSinglePassAllocation(
                    passNumber: pass,
                    scratchDir: scratchDir,
                    patternBuffer: patternBuffer,
                    onChunkAllocated: { allocatedSoFar, snap in
                        onProgress(
                            CacheCleanProgress(
                                currentPass: pass,
                                maxPasses: maxPasses,
                                phase: .allocating,
                                allocatedInPassBytes: allocatedSoFar,
                                currentSnapshot: snap
                            )
                        )
                    }
                )

                // Scratch files are now 100% deleted by defer inside `runSinglePassAllocation`.
                if passAllocation.wasCancelled || Task.isCancelled {
                    wasCancelled = true
                    break
                }

                onProgress(
                    CacheCleanProgress(
                        currentPass: pass,
                        maxPasses: maxPasses,
                        phase: .releasingAndWaiting,
                        allocatedInPassBytes: passAllocation.peakAllocatedBytes,
                        currentSnapshot: readStorageSnapshot()
                    )
                )

                // Allow iOS CacheDelete ~1.2s to finish asynchronous purgeable eviction
                do {
                    try await Task.sleep(nanoseconds: cacheDeleteWaitNanoseconds)
                } catch {
                    wasCancelled = true
                    break
                }

                onProgress(
                    CacheCleanProgress(
                        currentPass: pass,
                        maxPasses: maxPasses,
                        phase: .measuring,
                        allocatedInPassBytes: 0,
                        currentSnapshot: readStorageSnapshot()
                    )
                )

                let afterPass = readStorageSnapshot()
                let report = CacheCleanPassReport(
                    passNumber: pass,
                    beforeRawFreeBytes: beforePass.rawFreeBytes,
                    afterRawFreeBytes: afterPass.rawFreeBytes,
                    peakAllocatedBytes: passAllocation.peakAllocatedBytes,
                    hitENOSPC: passAllocation.hitENOSPC,
                    usedWriteFallback: passAllocation.usedWriteFallback
                )
                reports.append(report)

                if passAllocation.stoppedAtFloor && !passAllocation.hitENOSPC && report.rawFreeGainBytes < minimumUsefulGainBytes {
                    stoppedAtFloor = true
                }

                // Early stop whenever a pass gains < 15 MB of raw free space
                if report.rawFreeGainBytes < minimumUsefulGainBytes {
                    break
                }
            }

            let finalSnapshot = readStorageSnapshot()
            return CacheCleanSummary(
                before: initialSnapshot,
                after: finalSnapshot,
                passes: reports,
                wasCancelled: wasCancelled,
                stoppedAtSafetyFloor: stoppedAtFloor
            )
        }

        return await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    // MARK: - Single Pass Physical Block Allocation

    private struct PassAllocationOutcome {
        let peakAllocatedBytes: Int64
        let hitENOSPC: Bool
        let stoppedAtFloor: Bool
        let usedWriteFallback: Bool
        let wasCancelled: Bool
    }

    private enum ChunkAllocationResult {
        case allocated(bytes: Int64, usedFallback: Bool)
        case hitENOSPC(partialBytes: Int64, usedFallback: Bool)
        case cancelled
        case failed
    }

    private nonisolated static func runSinglePassAllocation(
        passNumber: Int,
        scratchDir: URL,
        patternBuffer: [UInt8],
        onChunkAllocated: (Int64, DeviceStorageSnapshot) -> Void
    ) -> PassAllocationOutcome {
        // Guaranteed cleanup after EVERY pass regardless of how we exit!
        defer { sweepLeftoverScratchFiles() }

        var totalAllocated: Int64 = 0
        var hitENOSPC = false
        var stoppedAtFloor = false
        var usedFallback = false
        var chunkIndex = 0
        // Hard sanity cap on chunks per pass to avoid runaway loops on huge multi-TB volumes
        let maxChunksPerPass = 512

        while chunkIndex < maxChunksPerPass {
            if Task.isCancelled {
                return PassAllocationOutcome(
                    peakAllocatedBytes: totalAllocated,
                    hitENOSPC: hitENOSPC,
                    stoppedAtFloor: stoppedAtFloor,
                    usedWriteFallback: usedFallback,
                    wasCancelled: true
                )
            }

            let snap = readStorageSnapshot()
            let headroom = snap.rawFreeBytes - safetyFloorBytes
            guard headroom >= minimumChunkBytes + safetyMarginBytes else {
                stoppedAtFloor = true
                break
            }

            let chunkSize: Int64
            if headroom >= largeChunkBytes * 2 {
                chunkSize = largeChunkBytes
            } else if headroom >= mediumChunkBytes + minimumChunkBytes + safetyMarginBytes {
                chunkSize = mediumChunkBytes
            } else {
                // Stay strictly above the 150 MB safety floor with the full 8 MB safety margin
                chunkSize = min(mediumChunkBytes, headroom - safetyMarginBytes)
            }

            chunkIndex += 1
            let fileURL = scratchDir.appendingPathComponent(
                "pass\(passNumber)_chunk\(chunkIndex)_\(UUID().uuidString).dat"
            )

            let result = allocatePhysicalChunk(
                at: fileURL,
                targetBytes: chunkSize,
                patternBuffer: patternBuffer
            )

            switch result {
            case .allocated(let bytes, let fallback):
                totalAllocated += bytes
                if fallback { usedFallback = true }
                onChunkAllocated(totalAllocated, readStorageSnapshot())

            case .hitENOSPC(let partial, let fallback):
                totalAllocated += partial
                if fallback { usedFallback = true }
                hitENOSPC = true
                onChunkAllocated(totalAllocated, readStorageSnapshot())
                return PassAllocationOutcome(
                    peakAllocatedBytes: totalAllocated,
                    hitENOSPC: true,
                    stoppedAtFloor: false,
                    usedWriteFallback: usedFallback,
                    wasCancelled: false
                )

            case .cancelled:
                return PassAllocationOutcome(
                    peakAllocatedBytes: totalAllocated,
                    hitENOSPC: hitENOSPC,
                    stoppedAtFloor: stoppedAtFloor,
                    usedWriteFallback: usedFallback,
                    wasCancelled: true
                )

            case .failed:
                return PassAllocationOutcome(
                    peakAllocatedBytes: totalAllocated,
                    hitENOSPC: hitENOSPC,
                    stoppedAtFloor: stoppedAtFloor,
                    usedWriteFallback: usedFallback,
                    wasCancelled: false
                )
            }
        }

        return PassAllocationOutcome(
            peakAllocatedBytes: totalAllocated,
            hitENOSPC: hitENOSPC,
            stoppedAtFloor: stoppedAtFloor,
            usedWriteFallback: usedFallback,
            wasCancelled: false
        )
    }

    private nonisolated static func allocatePhysicalChunk(
        at fileURL: URL,
        targetBytes: Int64,
        patternBuffer: [UInt8]
    ) -> ChunkAllocationResult {
        guard targetBytes > 0 else { return .failed }
        guard FileManager.default.createFile(atPath: fileURL.path, contents: nil) else {
            return .failed
        }

        var rv = URLResourceValues()
        rv.isExcludedFromBackup = true
        var mutableURL = fileURL
        try? mutableURL.setResourceValues(rv)

        let fd = Darwin.open(fileURL.path, O_RDWR)
        guard fd >= 0 else {
            if errno == ENOSPC { return .hitENOSPC(partialBytes: 0, usedFallback: false) }
            return .failed
        }
        defer { Darwin.close(fd) }

        // Step 1: Fast zero-write-amplification APFS preallocation via fcntl(fd, F_PREALLOCATE, ...)
        var fstore = fstore_t(
            fst_flags: UInt32(F_ALLOCATEALL),
            fst_posmode: Int32(F_PEOFPOSMODE),
            fst_offset: off_t(0),
            fst_length: off_t(targetBytes),
            fst_bytesalloc: off_t(0)
        )

        let preallocStatus = withUnsafeMutablePointer(to: &fstore) { ptr in
            Darwin.fcntl(fd, F_PREALLOCATE, UnsafeMutableRawPointer(ptr))
        }

        if preallocStatus == -1 && errno == ENOSPC {
            return .hitENOSPC(partialBytes: 0, usedFallback: false)
        }

        if preallocStatus != -1 {
            if Darwin.ftruncate(fd, off_t(targetBytes)) == -1 && errno == ENOSPC {
                return .hitENOSPC(partialBytes: 0, usedFallback: false)
            }
            var st = stat()
            if Darwin.fstat(fd, &st) == 0 {
                let committedBytes = Int64(st.st_blocks) * 512
                if committedBytes >= targetBytes / 2 {
                    return .allocated(bytes: max(committedBytes, targetBytes), usedFallback: false)
                }
            }
        }

        // Step 2: Bounded autoreleasepool non-zero write fallback ONLY if APFS did not commit physical blocks
        _ = Darwin.lseek(fd, 0, SEEK_SET)
        _ = Darwin.ftruncate(fd, 0)

        var writtenTotal: Int64 = 0
        var bytesSinceFloorCheck: Int64 = 0
        let bufLen = patternBuffer.count
        guard bufLen > 0 else { return .failed }

        while writtenTotal < targetBytes {
            if Task.isCancelled { return .cancelled }

            // Re-verify 150 MB floor + margin periodically during physical writes
            if bytesSinceFloorCheck >= 16 * 1_048_576 {
                bytesSinceFloorCheck = 0
                if readStorageSnapshot().rawFreeBytes <= safetyFloorBytes + safetyMarginBytes {
                    return .allocated(bytes: writtenTotal, usedFallback: true)
                }
            }

            let remainingForChunk = Int(min(Int64(bufLen), targetBytes - writtenTotal))
            var sliceOutcome: Int32 = 0 // 0 = ok, 1 = ENOSPC, -1 = error
            var sliceWritten: Int = 0

            autoreleasepool {
                patternBuffer.withUnsafeBytes { rawBuf in
                    guard let basePtr = rawBuf.baseAddress else {
                        sliceOutcome = -1
                        return
                    }
                    var offset = 0
                    while offset < remainingForChunk {
                        let res = Darwin.write(fd, basePtr.advanced(by: offset), remainingForChunk - offset)
                        if res > 0 {
                            offset += res
                        } else if res == -1 && errno == EINTR {
                            continue
                        } else if res == -1 && errno == ENOSPC {
                            sliceOutcome = 1
                            break
                        } else {
                            sliceOutcome = -1
                            break
                        }
                    }
                    sliceWritten = offset
                }
            }

            writtenTotal += Int64(sliceWritten)
            bytesSinceFloorCheck += Int64(sliceWritten)

            if sliceOutcome == 1 {
                return .hitENOSPC(partialBytes: writtenTotal, usedFallback: true)
            } else if sliceOutcome != 0 {
                return writtenTotal > 0
                    ? .allocated(bytes: writtenTotal, usedFallback: true)
                    : .failed
            }
        }

        return .allocated(bytes: writtenTotal, usedFallback: true)
    }

    /// Creates a deterministic non-zero pseudo-random buffer so APFS transparent compression
    /// and sparse-zero elimination cannot collapse physical disk blocks.
    private nonisolated static func makeNonZeroPatternBuffer(length: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: length)
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        for i in 0..<length {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            let val = UInt8(truncatingIfNeeded: state)
            bytes[i] = (val == 0) ? 0xA5 : val
        }
        return bytes
    }
}
