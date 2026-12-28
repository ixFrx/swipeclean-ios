import Foundation

/// Actor persisting `Documents/places_cache.json` (`[String: String]` mapping coarse spatial grid key
/// to resolved city/area name) so Apple's reverse-geocoder rate limits are never hit across sessions.
actor PlacesCacheStore {
    private let fileURL: URL
    private var cache: [String: String] = [:]
    private var isLoaded = false

    init(filename: String = "places_cache.json") {
        let documentsURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.fileURL = documentsURL.appendingPathComponent(filename)
    }

    func loadAll() -> [String: String] {
        if isLoaded { return cache }
        isLoaded = true
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            cache = [:]
            return cache
        }
        do {
            let data = try Data(contentsOf: fileURL)
            cache = try JSONDecoder().decode([String: String].self, from: data)
        } catch {
            cache = [:]
        }
        return cache
    }

    func cachedName(for bucketKey: String) -> String? {
        if !isLoaded { _ = loadAll() }
        return cache[bucketKey]
    }

    func setName(_ cityName: String, for bucketKey: String) {
        if !isLoaded { _ = loadAll() }
        let trimmed = cityName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if cache[bucketKey] == trimmed { return }
        cache[bucketKey] = trimmed
        writeToDisk()
    }

    func count() -> Int {
        if !isLoaded { _ = loadAll() }
        return cache.count
    }

    func clearAll() {
        isLoaded = true
        cache.removeAll()
        try? FileManager.default.removeItem(at: fileURL)
    }

    private func writeToDisk() {
        do {
            let data = try JSONEncoder().encode(cache)
            try data.write(to: fileURL, options: [.atomic])
        } catch {
            // Non-fatal: cache remains in memory for the current session.
        }
    }
}
