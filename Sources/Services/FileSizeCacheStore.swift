import Foundation
import Photos

/// Actor persisting `Documents/file_size_cache.json` (`[String: Int64]`) so PhotoKit file sizes
/// and Largest/Smallest sorting resolve near-instantly after the first scan.
actor FileSizeCacheStore {
    private let fileURL: URL
    private var cache: [String: Int64] = [:]
    private var isLoaded = false
    private var pendingSaveTask: Task<Void, Never>?

    init(filename: String = "file_size_cache.json") {
        let documentsURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.fileURL = documentsURL.appendingPathComponent(filename)
    }

    /// Loads the persisted cache dictionary once from disk.
    func loadAll() -> [String: Int64] {
        if isLoaded {
            return cache
        }
        isLoaded = true
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            cache = [:]
            return cache
        }
        do {
            let data = try Data(contentsOf: fileURL)
            cache = try JSONDecoder().decode([String: Int64].self, from: data)
        } catch {
            cache = [:]
        }
        return cache
    }

    func size(for assetID: String) -> Int64? {
        if !isLoaded { _ = loadAll() }
        return cache[assetID]
    }

    func setSize(_ bytes: Int64, for assetID: String) {
        if !isLoaded { _ = loadAll() }
        guard bytes > 0 else { return }
        if cache[assetID] == bytes { return }
        cache[assetID] = bytes
        scheduleSave()
    }

    func mergeSizes(_ entries: [String: Int64]) {
        if !isLoaded { _ = loadAll() }
        var changed = false
        for (id, bytes) in entries where bytes > 0 {
            if cache[id] != bytes {
                cache[id] = bytes
                changed = true
            }
        }
        if changed {
            scheduleSave()
        }
    }

    func removeSizes(for assetIDs: Set<String>) {
        if !isLoaded { _ = loadAll() }
        var changed = false
        for id in assetIDs {
            if cache.removeValue(forKey: id) != nil {
                changed = true
            }
        }
        if changed {
            scheduleSave()
        }
    }

    func saveImmediately() {
        pendingSaveTask?.cancel()
        pendingSaveTask = nil
        writeToDisk()
    }

    func cachedCount() -> Int {
        if !isLoaded { _ = loadAll() }
        return cache.count
    }

    func clearAll() {
        pendingSaveTask?.cancel()
        pendingSaveTask = nil
        isLoaded = true
        cache.removeAll()
        try? FileManager.default.removeItem(at: fileURL)
    }

    /// Computes an asset's byte size safely by summing `PHAssetResource.assetResources(for:)`
    /// via safe KVC lookup (`fileSize`). Returns `0` for un-downloaded iCloud-only stubs.
    nonisolated static func computeAssetByteSize(_ asset: PHAsset) -> Int64 {
        let resources = PHAssetResource.assetResources(for: asset)
        var total: Int64 = 0
        for resource in resources {
            let rawValue = resource.value(forKey: "fileSize")
            let size: Int64 = (rawValue as? Int64) ?? (rawValue as? NSNumber)?.int64Value ?? 0
            if size > 0 {
                total += size
            }
        }
        return total
    }

    private func scheduleSave(delayNanoseconds: UInt64 = 800_000_000) {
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
            let data = try JSONEncoder().encode(cache)
            try data.write(to: fileURL, options: [.atomic])
        } catch {
            // Non-fatal: cache remains in memory and retries on next mutation.
        }
    }
}
