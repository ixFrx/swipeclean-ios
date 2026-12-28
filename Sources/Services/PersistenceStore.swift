import Foundation

/// Actor responsible for lightweight, atomic JSON persistence in the app's Documents directory.
/// Uses coalesced debounced writes so rapid 120Hz swipes never stall the main thread.
actor PersistenceStore {
    private let fileURL: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private var pendingSaveTask: Task<Void, Never>?
    private var latestPendingState: PersistedState?

    init(filename: String = "swipeclean_state.json") {
        let documentsURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.fileURL = documentsURL.appendingPathComponent(filename)

        let jsonEncoder = JSONEncoder()
        jsonEncoder.outputFormatting = [.sortedKeys]
        self.encoder = jsonEncoder
        self.decoder = JSONDecoder()
    }

    func load() -> PersistedState {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return .empty
        }
        do {
            let data = try Data(contentsOf: fileURL)
            return try decoder.decode(PersistedState.self, from: data)
        } catch {
            return .empty
        }
    }

    /// Schedules a debounced atomic write to coalesce rapid swipe updates.
    func scheduleSave(_ state: PersistedState, delayNanoseconds: UInt64 = 300_000_000) {
        latestPendingState = state
        pendingSaveTask?.cancel()
        pendingSaveTask = Task {
            do {
                try await Task.sleep(nanoseconds: delayNanoseconds)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self.writePendingIfNeeded()
        }
    }

    /// Immediately flushes any pending or provided state atomically to disk.
    func saveImmediately(_ state: PersistedState? = nil) {
        if let state {
            latestPendingState = state
        }
        pendingSaveTask?.cancel()
        pendingSaveTask = nil
        writePendingIfNeeded()
    }

    private func writePendingIfNeeded() {
        guard let state = latestPendingState else { return }
        latestPendingState = nil
        do {
            let data = try encoder.encode(state)
            try data.write(to: fileURL, options: [.atomic])
        } catch {
            // Keep state in memory; next mutation will retry persistence.
        }
    }
}
