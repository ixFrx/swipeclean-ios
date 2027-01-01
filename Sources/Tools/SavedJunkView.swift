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
        case .allNoGPS: return L10n.pick("All Saved", ar: "كل المحفوظات")
        case .excludeScreenshots: return L10n.pick("No Screenshots", ar: "بدون لقطات الشاشة")
        case .videosOnly: return L10n.pick("Videos Only", ar: "الفيديوهات فقط")
        }
    }

    var mediaScope: CompressionMediaScope {
        self == .videosOnly ? .videosOnly : .mixed
    }
}

/// Saved & Downloaded Smart Find — scans off-main for web downloads, memes, and forwarded files
/// lacking camera location (`asset.location == nil`), registers the IDs cleanly in `PhotoLibraryStore`,
/// and embeds `BucketDetailView` stably without view-destruction loops.
struct SavedJunkView: View {
    let libraryStore: PhotoLibraryStore

    @EnvironmentObject private var languageManager: AppLanguageManager

    @State private var filterMode: NoGPSFilterMode = .allNoGPS
    @State private var activeBucket: MediaBucket?
    @State private var isScanning = true

    var body: some View {
        let _ = languageManager.language
        ZStack {
            OLEDTheme.canvas.ignoresSafeArea()

            VStack(spacing: 0) {
                Picker(L10n.pick("Filter Saved Items", ar: "تصفية المحفوظات"), selection: $filterMode) {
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
                        Text(L10n.pick("Finding saved and downloaded items…", ar: "جارٍ البحث عن المحفوظات والتنزيلات…"))
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.62))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let bucket = activeBucket {
                    BucketDetailView(bucket: bucket, libraryStore: libraryStore, isEmbedded: true)
                }
            }
        }
        .navigationTitle(L10n.pick("Saved & Downloaded", ar: "المحفوظات والتنزيلات"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Color.black, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .task(id: filterMode) {
            await scanNoGPS()
        }
    }

    private func scanNoGPS() async {
        isScanning = true
        defer { isScanning = false }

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

        let bucket = MediaBucket.savedJunkBucket(
            modeKey: filterMode.rawValue,
            title: filterMode == .allNoGPS
                ? L10n.pick("Saved & Downloaded", ar: "المحفوظات والتنزيلات")
                : L10n.pick("Saved • \(filterMode.title)", ar: "المحفوظات • \(filterMode.title)"),
            count: ids.count,
            mediaScopeHint: filterMode.mediaScope
        )
        libraryStore.registerAssetIDs(ids, forBucketID: bucket.id)
        activeBucket = bucket
    }
}
