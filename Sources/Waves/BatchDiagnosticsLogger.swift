import Foundation

/// Single plain-English diagnostic entry persisted in `Documents/batch_diagnostics.log`.
struct BatchDiagnosticEntry: Identifiable, Hashable, Sendable {
    let id: UUID
    let timestamp: Date
    let category: String
    let message: String

    init(id: UUID = UUID(), timestamp: Date = Date(), category: String, message: String) {
        self.id = id
        self.timestamp = timestamp
        self.category = category
        self.message = message
    }

    var formattedLine: String {
        "[\(Self.isoFormatter.string(from: timestamp))] [\(category)] \(message)"
    }

    private static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withFullDate, .withTime, .withDashSeparatorInDate, .withColonSeparatorInTime]
        return f
    }()
}

/// Lightweight, crash-safe actor logging the last 50+ batch events, errors, thermal state transitions,
/// and iOS memory warnings into `Documents/batch_diagnostics.log` for Settings → Diagnostics.
actor BatchDiagnosticsLogger {
    static let shared = BatchDiagnosticsLogger()

    private let fileURL: URL
    private let maxStoredLines = 120
    private let defaultVisibleLimit = 50
    private var cachedLines: [String] = []
    private var isLoaded = false

    init(filename: String = "batch_diagnostics.log") {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.fileURL = docs.appendingPathComponent(filename)
    }

    func log(category: String, _ message: String) {
        loadIfNeeded()
        let thermal = Self.thermalTag(ProcessInfo.processInfo.thermalState)
        let entry = BatchDiagnosticEntry(
            category: category,
            message: "\(message) (Thermal: \(thermal))"
        )
        cachedLines.append(entry.formattedLine)
        if cachedLines.count > maxStoredLines {
            cachedLines.removeFirst(cachedLines.count - maxStoredLines)
        }
        persistLines()
    }

    func recentLines(limit: Int = 50) -> [String] {
        loadIfNeeded()
        let count = max(1, min(limit, maxStoredLines))
        return Array(cachedLines.suffix(count))
    }

    func exportPlainText(limit: Int = 50) -> String {
        let lines = recentLines(limit: limit)
        if lines.isEmpty {
            return "SwipeClean Diagnostics Log — No batch events recorded yet."
        }
        let header = "SwipeClean Diagnostics Log (Last \(lines.count) events)"
        return ([header, String(repeating: "-", count: header.count)] + lines).joined(separator: "\n")
    }

    func clear() {
        isLoaded = true
        cachedLines.removeAll()
        try? FileManager.default.removeItem(at: fileURL)
    }

    private func loadIfNeeded() {
        guard !isLoaded else { return }
        isLoaded = true
        guard FileManager.default.fileExists(atPath: fileURL.path),
              let content = try? String(contentsOf: fileURL, encoding: .utf8)
        else {
            cachedLines = []
            return
        }
        cachedLines = Array(
            content
                .split(whereSeparator: \.isNewline)
                .map(String.init)
                .suffix(maxStoredLines)
        )
    }

    private func persistLines() {
        let payload = cachedLines.joined(separator: "\n") + "\n"
        guard let data = payload.data(using: .utf8) else { return }
        try? data.write(to: fileURL, options: [.atomic])
    }

    private nonisolated static func thermalTag(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "Nominal"
        case .fair: return "Fair"
        case .serious: return "Serious"
        case .critical: return "Critical"
        @unknown default: return "Unknown"
        }
    }
}

/// Startup & post-batch temp-file hygiene utility removing orphaned `swipeclean_*` temporary files
/// left behind in `FileManager.default.temporaryDirectory` after a prior iOS crash or Jetsam kill.
enum BatchTempFileCleaner {
    @discardableResult
    static func sweepStaleTempFiles(minimumAgeSeconds: TimeInterval = 0) async -> (removedCount: Int, reclaimedBytes: Int64) {
        await Task.detached(priority: .utility) {
            let fm = FileManager.default
            let tmpDir = fm.temporaryDirectory
            guard let items = try? fm.contentsOfDirectory(
                at: tmpDir,
                includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else {
                return (0, 0)
            }

            let now = Date()
            var removed = 0
            var reclaimed: Int64 = 0

            for url in items {
                let name = url.lastPathComponent.lowercased()
                guard name.hasPrefix("swipeclean_") else { continue }

                if minimumAgeSeconds > 0,
                   let vals = try? url.resourceValues(forKeys: [.contentModificationDateKey]),
                   let modified = vals.contentModificationDate,
                   now.timeIntervalSince(modified) < minimumAgeSeconds
                {
                    continue
                }

                let size = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                if (try? fm.removeItem(at: url)) != nil {
                    removed += 1
                    reclaimed += max(0, size)
                }
            }

            if removed > 0 {
                await BatchDiagnosticsLogger.shared.log(
                    category: "Hygiene",
                    "Cleaned \(removed) stale temp file(s) (\(ByteSizeFormatter.format(reclaimed))) from previous session."
                )
            }
            return (removed, reclaimed)
        }.value
    }
}
