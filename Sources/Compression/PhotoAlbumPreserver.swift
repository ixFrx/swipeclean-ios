import CoreLocation
import Foundation
import Photos
import os

private struct SendableLocationBox: @unchecked Sendable {
    let location: CLLocation?
}

/// Shared PhotoKit helper saving compressed photos and videos atomically while:
/// - Preserving `creationDate`, `location`, and `isFavorite`
/// - Preserving membership in user-modifiable albums containing the original (`canPerform(.addContent)`)
/// - Optionally adding shrunk screenshots / screen recordings to auto-created `"Shrunk Screenshots"` or `"Shrunk Recordings"` albums
/// - Returning the newly created asset's `localIdentifier` so SwipeClean tracks `compressedOutputAssetIDs`!
enum PhotoAlbumPreserver {
    /// Collects `localIdentifier` strings of all user-modifiable `.album` collections containing `asset`,
    /// plus an optional explicit `extraAlbumID`.
    static func modifiableAlbumIdentifiers(
        containing asset: PHAsset,
        includeExistingUserAlbums: Bool = true,
        extraAlbumID: String? = nil
    ) -> [String] {
        var seen = Set<String>()
        var result: [String] = []

        if includeExistingUserAlbums {
            let containing = PHAssetCollection.fetchAssetCollectionsContaining(
                asset,
                with: .album,
                options: nil
            )
            containing.enumerateObjects { collection, _, _ in
                guard collection.canPerform(.addContent) else { return }
                let id = collection.localIdentifier
                if seen.insert(id).inserted {
                    result.append(id)
                }
            }
        }

        if let extraAlbumID, !extraAlbumID.isEmpty, !seen.contains(extraAlbumID) {
            let explicit = PHAssetCollection.fetchAssetCollections(
                withLocalIdentifiers: [extraAlbumID],
                options: nil
            )
            if let album = explicit.firstObject, album.canPerform(.addContent) {
                seen.insert(extraAlbumID)
                result.append(extraAlbumID)
            }
        }

        return result
    }

    /// Finds an existing user album matching `title` (case-insensitive) or creates it cleanly once.
    static func findOrCreateUserAlbum(named title: String) async -> String? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let existingID = existingModifiableAlbumID(named: trimmed) {
            return existingID
        }

        let createdIDLock = OSAllocatedUnfairLock<String?>(initialState: nil)
        do {
            try await PHPhotoLibrary.shared().performChanges {
                let req = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: trimmed)
                let newID = req.placeholderForCreatedAssetCollection.localIdentifier
                createdIDLock.withLock { $0 = newID }
            }
            return createdIDLock.withLock { $0 } ?? existingModifiableAlbumID(named: trimmed)
        } catch {
            return existingModifiableAlbumID(named: trimmed)
        }
    }

    private static func existingModifiableAlbumID(named title: String) -> String? {
        let lowerTarget = title.lowercased()
        let collections = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: nil)
        var foundID: String?
        collections.enumerateObjects { collection, _, stop in
            guard collection.canPerform(.addContent) else { return }
            if collection.localizedTitle?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == lowerTarget {
                foundID = collection.localIdentifier
                stop.pointee = true
            }
        }
        return foundID
    }

    /// Saves a local compressed media file to the Photo Library in a single atomic transaction
    /// and returns the created asset's `localIdentifier`.
    @discardableResult
    static func saveMediaToLibrary(
        fileURL: URL,
        resourceType: PHAssetResourceType,
        originalCreationDate: Date?,
        originalLocation: CLLocation?,
        originalIsFavorite: Bool,
        modifiableAlbumIDs: [String]
    ) async throws -> String? {
        let locationBox = SendableLocationBox(location: originalLocation)
        let createdIDLock = OSAllocatedUnfairLock<String?>(initialState: nil)

        try await PHPhotoLibrary.shared().performChanges {
            let creationRequest = PHAssetCreationRequest.forAsset()
            creationRequest.addResource(with: resourceType, fileURL: fileURL, options: nil)
            creationRequest.creationDate = originalCreationDate
            creationRequest.location = locationBox.location
            creationRequest.isFavorite = originalIsFavorite

            if let placeholder = creationRequest.placeholderForCreatedAsset {
                let placeholderID = placeholder.localIdentifier
                createdIDLock.withLock { $0 = placeholderID }

                if !modifiableAlbumIDs.isEmpty {
                    let collections = PHAssetCollection.fetchAssetCollections(
                        withLocalIdentifiers: modifiableAlbumIDs,
                        options: nil
                    )
                    collections.enumerateObjects { collection, _, _ in
                        guard collection.canPerform(.addContent) else { return }
                        if let albumChange = PHAssetCollectionChangeRequest(for: collection) {
                            albumChange.addAssets(NSArray(array: [placeholder]))
                        }
                    }
                }
            }
        }

        return createdIDLock.withLock { $0 }
    }

    /// Saves a compressed Live Photo (still HEIC + paired `.mov` sharing matching content identifiers)
    /// in a single atomic PhotoKit transaction while preserving date, GPS, favorite, and user albums.
    @discardableResult
    static func saveLivePhotoToLibrary(
        photoURL: URL,
        pairedVideoURL: URL,
        originalCreationDate: Date?,
        originalLocation: CLLocation?,
        originalIsFavorite: Bool,
        modifiableAlbumIDs: [String]
    ) async throws -> String? {
        let locationBox = SendableLocationBox(location: originalLocation)
        let createdIDLock = OSAllocatedUnfairLock<String?>(initialState: nil)

        try await PHPhotoLibrary.shared().performChanges {
            let creationRequest = PHAssetCreationRequest.forAsset()
            let photoOptions = PHAssetResourceCreationOptions()
            photoOptions.shouldMoveFile = false
            let videoOptions = PHAssetResourceCreationOptions()
            videoOptions.shouldMoveFile = false

            creationRequest.addResource(with: .photo, fileURL: photoURL, options: photoOptions)
            creationRequest.addResource(with: .pairedVideo, fileURL: pairedVideoURL, options: videoOptions)
            creationRequest.creationDate = originalCreationDate
            creationRequest.location = locationBox.location
            creationRequest.isFavorite = originalIsFavorite

            if let placeholder = creationRequest.placeholderForCreatedAsset {
                let placeholderID = placeholder.localIdentifier
                createdIDLock.withLock { $0 = placeholderID }

                if !modifiableAlbumIDs.isEmpty {
                    let collections = PHAssetCollection.fetchAssetCollections(
                        withLocalIdentifiers: modifiableAlbumIDs,
                        options: nil
                    )
                    collections.enumerateObjects { collection, _, _ in
                        guard collection.canPerform(.addContent) else { return }
                        if let albumChange = PHAssetCollectionChangeRequest(for: collection) {
                            albumChange.addAssets(NSArray(array: [placeholder]))
                        }
                    }
                }
            }
        }

        return createdIDLock.withLock { $0 }
    }
}
