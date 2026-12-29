import Photos
import SwiftUI

private struct SendableNoGPSFetchBox: @unchecked Sendable {
    let fetchResult: PHFetchResult<PHAsset>
}

enum NoGPSFilterMode: String, CaseIterable, Identifiable, Hashable, Sendable {
    case allNoGPS
    case excludeScreenshots
    case videosOnly

    var id: String { rawValue }
    var title: String {
        switch self {
        case .allNoGPS: return "All No-GPS"
        case .excludeScreenshots: return "Exclude Screenshots"
        case .videosOnly: return "Videos Only"
        }
    }
}

/// Saved / No-GPS Junk Sniper — scans off-main for downloads, memes, and forwarded clips
/// lacking camera GPS (`asset.location == nil`), then hands the live bucket straight into
/// `UniversalBucketHubView` (Divide & Conquer, Segregation, Browse Grid, Swipe Deck, Quick Shrink)!
struct SavedJunkView: View {
    let libraryStore: PhotoLibraryStore

    @State private var filterMode: NoGPSFilterMode = .allNoGPS
    @State private var matchingIDs: [String] = []
    @State private var isScanning = true

    private var resolvedBucket: MediaBucket {
        MediaBucket.savedJunkBucket(
            title: filterMode == .allNoGPS ? "Saved / No-GPS Junk" : "No-GPS • \(filterMode.title)",
            assetIDs: matchingIDs
        )
    }

    var body: some View {
        ZStack {
            OLEDTheme.canvas.ignoresSafeArea()

            VStack(spacing: 0) {
                Picker("No-GPS Filter", selection: $filterMode) {
                    ForEach(NoGPSFilterMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Color(red: 0.06, green: 0.06, blue: 0.075))

                if isScanning {
                    VStack(spacing: 14) {
                        ProgressView().tint(OLEDTheme.amberAccent)
                        Text("Scanning library for Saved / No-GPS media…")
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.62))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    UniversalBucketHubView(bucket: resolvedBucket, libraryStore: libraryStore)
                        .id("\(filterMode.rawValue)|\(matchingIDs.count)")
                }
            }
        }
        .navigationTitle("Saved / No-GPS Junk")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Color.black, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .task(id: "\(filterMode.rawValue)|\(libraryStore.libraryChangeRevision)") {
            await scanNoGPS()
        }
    }

    private func scanNoGPS() async {
        isScanning = true
        let opts = PHFetchOptions()
        opts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        opts.includeHiddenAssets = false
        opts.includeAllBurstAssets = false

        let fetch: PHFetchResult<PHAsset>
        switch filterMode {
        case .allNoGPS:
            opts.predicate = NSPredicate(
                format: "mediaType == %d OR mediaType == %d",
                PHAssetMediaType.image.rawValue,
                PHAssetMediaType.video.rawValue
            )
            fetch = PHAsset.fetchAssets(with: opts)
        case .excludeScreenshots:
            opts.predicate = NSPredicate(
                format: "(mediaType == %d OR mediaType == %d) AND (mediaSubtype & %d) == 0",
                PHAssetMediaType.image.rawValue,
                PHAssetMediaType.video.rawValue,
                PHAssetMediaSubtype.photoScreenshot.rawValue
            )
            fetch = PHAsset.fetchAssets(with: opts)
        case .videosOnly:
            fetch = PHAsset.fetchAssets(with: .video, options: opts)
        }

        let box = SendableNoGPSFetchBox(fetchResult: fetch)
        let ids: [String] = await Task.detached(priority: .userInitiated) {
            var found: [String] = []
            let total = box.fetchResult.count
            var idx = 0
            while idx < total {
                if Task.isCancelled { break }
                let end = min(idx + 500, total)
                autoreleasepool {
                    for i in idx..<end {
                        let asset = box.fetchResult.object(at: i)
                        if asset.location == nil {
                            found.append(asset.localIdentifier)
                        }
                    }
                }
                idx = end
            }
            return found
        }.value

        guard !Task.isCancelled else { return }
        matchingIDs = ids
        isScanning = false
    }
}
