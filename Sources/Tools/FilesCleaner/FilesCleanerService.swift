import Foundation
import UniformTypeIdentifiers

/// Outcome of attempting batch file deletion via `FileManager.default.trashItem`.
struct FileDeletionReport: Sendable {
    let deletedIDs: Set<String>
    let freedBytes: Int64
    /// Items where `trashItem` is unsupported on the underlying volume/provider,
    /// requiring explicit user confirmation before permanent `removeItem`.
    let itemsRequiringPermanentDelete: [ScannedFileItem]
}

/// Manages security-scoped bookmark resolution, recursive folder indexing,
/// and safe coordinated file deletion (`trashItem` first, explicit permanent fallback second).
enum FilesCleanerService {
    struct ResolvedFolder: Sendable {
        let url: URL
        let refreshedBookmarkData: Data?
    }

    /// Resolves a persisted bookmark into a security-scoped folder URL and calls `startAccessingSecurityScopedResource()`.
    /// Caller MUST call `url.stopAccessingSecurityScopedResource()` when done with the folder session.
    static func openBookmarkedFolder(_ bookmark: SavedFolderBookmark) throws -> ResolvedFolder {
        var isStale = false
        let resolvedURL = try URL(
            resolvingBookmarkData: bookmark.bookmarkData,
            options: [],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        )

        guard resolvedURL.startAccessingSecurityScopedResource() else {
            throw NSError(
                domain: "SwipeClean.FilesCleaner",
                code: 1,
                userInfo: [
                    NSLocalizedDescriptionKey: L10n.pick(
                        "Permission to access \"\(bookmark.name)\" expired. Please add the folder again.",
                        ar: "انتهت صلاحية الوصول إلى «\(bookmark.name)». يُرجى إضافة المجلد مرة أخرى."
                    )
                ]
            )
        }

        var refreshed: Data?
        if isStale {
            refreshed = try? resolvedURL.bookmarkData(
                options: [.minimalBookmark],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
        }

        return ResolvedFolder(url: resolvedURL, refreshedBookmarkData: refreshed)
    }

    /// Recursively indexes all regular files inside an already-accessed security-scoped folder off the main thread.
    static func indexFiles(in folderURL: URL) async -> [ScannedFileItem] {
        await Task.detached(priority: .userInitiated) {
            enumerateFilesSynchronously(in: folderURL)
        }.value
    }

    /// Synchronous helper avoids calling `FileManager.DirectoryEnumerator.makeIterator()` from an async context.
    private static func enumerateFilesSynchronously(in folderURL: URL) -> [ScannedFileItem] {
        let fileManager = FileManager.default
        let keys: [URLResourceKey] = [
            .isRegularFileKey,
            .fileSizeKey,
            .contentModificationDateKey,
            .contentTypeKey
        ]

        guard let enumerator = fileManager.enumerator(
            at: folderURL,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            return []
        }

        let basePath = folderURL.standardizedFileURL.path
        var results: [ScannedFileItem] = []

        while let next = enumerator.nextObject() as? URL {
            if Task.isCancelled { break }
            guard let resourceValues = try? next.resourceValues(forKeys: Set(keys)),
                  resourceValues.isRegularFile == true
            else {
                continue
            }

            let standardized = next.standardizedFileURL
            let fullPath = standardized.path
            let relative: String
            if fullPath.hasPrefix(basePath) {
                let trimmed = String(fullPath.dropFirst(basePath.count))
                relative = trimmed.hasPrefix("/") ? String(trimmed.dropFirst()) : trimmed
            } else {
                relative = standardized.lastPathComponent
            }

            let parentSubpath = (relative as NSString).deletingLastPathComponent
            let size = Int64(resourceValues.fileSize ?? 0)

            results.append(
                ScannedFileItem(
                    id: fullPath,
                    url: next,
                    name: next.lastPathComponent,
                    relativeSubpath: parentSubpath,
                    fileExtension: next.pathExtension,
                    byteSize: max(0, size),
                    modificationDate: resourceValues.contentModificationDate,
                    typeIdentifier: resourceValues.contentType?.identifier
                )
            )
        }

        return results
    }

    /// Attempts to move each queued file to Trash first using `FileManager.default.trashItem(at:resultingItemURL:)`.
    /// Any items that cannot be moved to Trash are returned in `itemsRequiringPermanentDelete` so the UI can warn the user.
    static func trashFiles(_ items: [ScannedFileItem]) async -> FileDeletionReport {
        await Task.detached(priority: .userInitiated) {
            let fileManager = FileManager.default
            let coordinator = NSFileCoordinator()

            var deletedIDs = Set<String>()
            var freedBytes: Int64 = 0
            var needsPermanent: [ScannedFileItem] = []

            for item in items {
                var coordError: NSError?
                var trashed = false

                coordinator.coordinate(writingItemAt: item.url, options: .forDeleting, error: &coordError) { secureURL in
                    do {
                        try fileManager.trashItem(at: secureURL, resultingItemURL: nil)
                        trashed = true
                    } catch {
                        trashed = false
                    }
                }

                if trashed {
                    deletedIDs.insert(item.id)
                    freedBytes += item.byteSize
                } else {
                    needsPermanent.append(item)
                }
            }

            return FileDeletionReport(
                deletedIDs: deletedIDs,
                freedBytes: freedBytes,
                itemsRequiringPermanentDelete: needsPermanent
            )
        }.value
    }

    /// Permanently removes items via `FileManager.default.removeItem(at:)` ONLY after explicit user confirmation.
    static func permanentlyRemoveFiles(_ items: [ScannedFileItem]) async -> (deletedIDs: Set<String>, freedBytes: Int64, failedCount: Int) {
        await Task.detached(priority: .userInitiated) {
            let fileManager = FileManager.default
            let coordinator = NSFileCoordinator()

            var deletedIDs = Set<String>()
            var freedBytes: Int64 = 0
            var failedCount = 0

            for item in items {
                var coordError: NSError?
                var removed = false

                coordinator.coordinate(writingItemAt: item.url, options: .forDeleting, error: &coordError) { secureURL in
                    do {
                        try fileManager.removeItem(at: secureURL)
                        removed = true
                    } catch {
                        removed = false
                    }
                }

                if removed {
                    deletedIDs.insert(item.id)
                    freedBytes += item.byteSize
                } else {
                    failedCount += 1
                }
            }

            return (deletedIDs, freedBytes, failedCount)
        }.value
    }
}
