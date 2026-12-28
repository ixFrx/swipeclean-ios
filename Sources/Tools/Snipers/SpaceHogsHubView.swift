import Photos
import SwiftUI

private struct SendableHogFetchBox: @unchecked Sendable {
    let fetchResult: PHFetchResult<PHAsset>
}

/// Smart Sniper E: Compact 3-card hub for native PhotoKit space hogs
/// (Screen Recordings, RAW / ProRAW, and Slo-Mo Videos) opening directly into the Swipe Deck.
struct SpaceHogsHubView: View {
    let libraryStore: PhotoLibraryStore

    @State private var countsByKind: [SpaceHogKind: Int] = [:]
    @State private var bytesByKind: [SpaceHogKind: Int64] = [:]
    @State private var isCalculatingSizes = false
    @State private var sizeTask: Task<Void, Never>?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Target the heaviest hidden formats in your library. Each deck opens sorted Largest First so you can reclaim gigabytes fast.")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.58))
                        .padding(.horizontal, 4)

                    ForEach(SpaceHogKind.allCases) { kind in
                        let count = countsByKind[kind] ?? 0
                        let bytes = bytesByKind[kind] ?? 0

                        NavigationLink(value: SwipeDeckSource.spaceHog(kind)) {
                            HStack(spacing: 14) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                                        .fill(kind.accentColor.opacity(0.18))
                                        .frame(width: 52, height: 52)
                                    Image(systemName: kind.systemImage)
                                        .font(.system(size: 22, weight: .semibold))
                                        .foregroundStyle(kind.accentColor)
                                }

                                VStack(alignment: .leading, spacing: 4) {
                                    Text(kind.title)
                                        .font(.headline.weight(.bold))
                                        .foregroundStyle(.white)

                                    Text(kind.subtitle)
                                        .font(.caption)
                                        .foregroundStyle(.white.opacity(0.56))
                                        .lineLimit(1)

                                    HStack(spacing: 8) {
                                        Text("\(count.formatted()) \(count == 1 ? "item" : "items")")
                                            .font(.caption.weight(.bold).monospacedDigit())
                                            .foregroundStyle(kind.accentColor)

                                        if bytes > 0 {
                                            Text("•")
                                                .foregroundStyle(.white.opacity(0.3))
                                            Text(ByteSizeFormatter.format(bytes))
                                                .font(.caption.weight(.bold).monospacedDigit())
                                                .foregroundStyle(.white.opacity(0.84))
                                        } else if isCalculatingSizes && count > 0 {
                                            ProgressView().controlSize(.mini).tint(.white.opacity(0.5))
                                        }
                                    }
                                    .padding(.top, 2)
                                }

                                Spacer(minLength: 6)

                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(.white.opacity(0.32))
                            }
                            .padding(16)
                            .background(Color(red: 0.085, green: 0.085, blue: 0.098), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 20, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.085), lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(18)
            }
        }
        .navigationTitle("Space Hogs")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Color.black, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .onAppear {
            loadCountsAndSizes()
        }
        .onChange(of: libraryStore.libraryChangeRevision) { _, _ in
            loadCountsAndSizes()
        }
        .onDisappear {
            sizeTask?.cancel()
            sizeTask = nil
        }
    }

    private func loadCountsAndSizes() {
        sizeTask?.cancel()

        var fetchBoxes: [(SpaceHogKind, SendableHogFetchBox)] = []
        for kind in SpaceHogKind.allCases {
            let result = libraryStore.fetchAssets(for: .spaceHog(kind), sortOrder: .newestFirst, timeFilter: .allTime)
            countsByKind[kind] = result.count
            fetchBoxes.append((kind, SendableHogFetchBox(fetchResult: result)))
        }

        let cachedSizes = libraryStore.allCachedFileSizesSnapshot()
        isCalculatingSizes = true

        sizeTask = Task.detached(priority: .userInitiated) {
            var totals: [SpaceHogKind: Int64] = [:]
            var newlyComputed: [String: Int64] = [:]

            for (kind, box) in fetchBoxes {
                if Task.isCancelled { return }
                var sum: Int64 = 0
                let count = box.fetchResult.count
                var idx = 0
                while idx < count {
                    if Task.isCancelled { return }
                    let end = min(idx + 200, count)
                    autoreleasepool {
                        for i in idx..<end {
                            let asset = box.fetchResult.object(at: i)
                            let id = asset.localIdentifier
                            if let cached = cachedSizes[id], cached > 0 {
                                sum += cached
                            } else {
                                let bytes = FileSizeCacheStore.computeAssetByteSize(asset)
                                if bytes > 0 {
                                    sum += bytes
                                    newlyComputed[id] = bytes
                                }
                            }
                        }
                    }
                    idx = end
                }
                totals[kind] = sum
            }

            let finalTotals = totals
            let discovered = newlyComputed
            await MainActor.run {
                if !discovered.isEmpty {
                    libraryStore.mergeComputedFileSizes(discovered)
                }
                bytesByKind = finalTotals
                isCalculatingSizes = false
            }
        }
    }
}
