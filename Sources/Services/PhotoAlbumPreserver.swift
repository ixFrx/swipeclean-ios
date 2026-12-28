import CoreLocation
import Foundation
import Photos

private struct SendableLocationBox: @unchecked Sendable {
    let location: CLLocation?
}

/// Shared PhotoKit helper that saves compressed photos and videos while preserving:
/// - `creationDate`, `location`, and `isFavorite`
/// - Membership in EVERY user-modifiable album containing the original asset
///   (strictly filtered via `collection.canPerform(.addContent)` so smart/read-only albums are never touched)
///   plus any explicitly requested target album identifier.
enum PhotoAlbumPreserver {
    /// Collects the `localIdentifier` strings of all user-modifiable `.album` collections containing `asset`
    /// plus an optional explicit `extraAlbumID`.
    static func modifiableAlbumIdentifiers(
        containing asset: PHAsset,
        extraAlbumID: String? = nil
    ) -> [String] {
        var seen = Set<String>()
        var result: [String] = []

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

    /// Saves a local compressed photo or video file to the Photo Library in a single atomic
    /// `PHPhotoLibrary.performChanges` transaction preserving metadata and album memberships.
    static func saveMediaToLibrary(
        fileURL: URL,
        resourceType: PHAssetResourceType,
        originalCreationDate: Date?,
        originalLocation: CLLocation?,
        originalIsFavorite: Bool,
        modifiableAlbumIDs: [String]
    ) async throws {
        let locationBox = SendableLocationBox(location: originalLocation)

        try await PHPhotoLibrary.shared().performChanges {
            let creationRequest = PHAssetCreationRequest.forAsset()
            creationRequest.addResource(with: resourceType, fileURL: fileURL, options: nil)
            creationRequest.creationDate = originalCreationDate
            creationRequest.location = locationBox.location
            creationRequest.isFavorite = originalIsFavorite

            if let placeholder = creationRequest.placeholderForCreatedAsset, !modifiableAlbumIDs.isEmpty {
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
}
