import Photos
import SwiftUI

private struct SendableHeavyDaysFetchBox: @unchecked Sendable {
    let fetchResult: PHFetchResult<PHAsset>
}

private enum HeavyDaysSortMode: String, CaseIterable, Identifiable {
    case mostItems
    case largestSize

    var id: String { rawValue }
    var title: String { self == .mostItems ? "Most Items" : "Largest Size" }
}

private struct HeavyDayCluster: Identifiable, Hashable, Sendable {
    let startOfDay: Date
    let formattedDate: String
    let itemCount: Int
    let knownBytes: Int64
    let previewAssetIDs: [String]

    var id: TimeInterval { startOfDay.timeIntervalSince1970 }

    var mediaBucket: MediaBucket {
        MediaBucket.heavyDayBucket(
            startOfDay: startOfDay,
            formattedDate: formattedDate,
            count: itemCount,
            knownBytes: knownBytes
        )
    }
}

/// Heavy Days Smart Find — ranks burst photo days (≥5 items) by count or size.
/// Tapping any day opens `BucketDetailView` reliably with lightweight deterministic routes.
struct HeavyDaysView: View {
    let libraryStore: PhotoLibraryStore

    @State private var days: [HeavyDayCluster] = []
    @State private var sortMode: HeavyDaysSortMode = .mostItems
    @State private var isLoading = true
    @State private var hasLoadedOnce = false

    private var sortedDays: [HeavyDayCluster] {
        switch sortMode {
        case .mostItems:
            return days.sorted { $0.itemCount == $1.itemCount ? ($0.startOfDay > $1.startOfDay) : ($0.itemCount > $1.itemCount) }
        case .largestSize:
            return days.sorted { $0.knownBytes == $1.knownBytes ? ($0.itemCount > $1.itemCount) : ($0.knownBytes > $1.knownBytes) }
        }
    }

    var body: some View {
        ZStack {
            OLEDTheme.canvas.ignoresSafeArea()

            if isLoading && days.isEmpty {
                VStack(spacing: 14) {
                    ProgressView().tint(.white)
                    Text("Finding your busiest days…").font(.subheadline).foregroundStyle(.white.opacity(0.62))
                }
            } else if days.isEmpty {
                ContentUnavailableView(
                    "No Heavy Days Found",
                    systemImage: "flame",
                    description: Text("Days with 5 or more photos or videos will appear here for fast cleanup.")
                )
                .foregroundStyle(.white)
            } else {
                VStack(spacing: 0) {
                    Picker("Sort Heavy Days", selection: $sortMode) {
                        ForEach(HeavyDaysSortMode.allCases) { mode in Text(mode.title).tag(mode) }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(Color(red: 0.06, green: 0.06, blue: 0.07))

                    ScrollView(showsIndicators: false) {
                        LazyVStack(spacing: 10) {
                            ForEach(sortedDays) { day in
                                NavigationLink(value: AppRoute.bucket(day.mediaBucket)) {
                                    HStack(spacing: 12) {
                                        VStack(alignment: .leading, spacing: 5) {
                                            Text(day.formattedDate).font(.headline.weight(.bold)).foregroundStyle(.white)
                                            HStack(spacing: 8) {
                                                Label("\(day.itemCount.formatted()) items", systemImage: "flame.fill")
                                                    .font(.caption.weight(.bold).monospacedDigit())
                                                    .foregroundStyle(OLEDTheme.coralAccent)
                                                if day.knownBytes > 0 {
                                                    Text("•").foregroundStyle(.white.opacity(0.3))
                                                    Text(ByteSizeFormatter.format(day.knownBytes))
                                                        .font(.caption.weight(.semibold).monospacedDigit())
                                                        .foregroundStyle(.white.opacity(0.68))
                                                }
                                            }
                                        }
                                        Spacer(minLength: 8)
                                        HStack(spacing: 4) {
                                            ForEach(day.previewAssetIDs, id: \.self) { id in
                                                SniperMiniThumbnail(assetID: id, side: 44, cornerRadius: 8)
                                            }
                                        }
                                        Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(.white.opacity(0.32))
                                    }
                                    .padding(13)
                                    .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(16)
                    }
                    .refreshable { await scanHeavyDays() }
                }
            }
        }
        .navigationTitle("Heavy Days")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Color.black, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .task {
            guard !hasLoadedOnce else { return }
            hasLoadedOnce = true
            await scanHeavyDays()
        }
    }

    private func scanHeavyDays() async {
        isLoading = true
        defer { isLoading = false }

        let allResult = libraryStore.fetchAssets(for: MediaBucket.allMediaBucket, sortOrder: .newestFirst, timeFilter: .allTime)
        let box = SendableHeavyDaysFetchBox(fetchResult: allResult)
        let cachedSizes = libraryStore.allCachedFileSizesSnapshot()

        let scanned: [HeavyDayCluster] = await Task.detached(priority: .userInitiated) {
            struct Bucket { var bytes: Int64 = 0; var count: Int = 0; var previews: [String] = [] }
            let calendar = Calendar.current
            let formatter = DateFormatter(); formatter.dateStyle = .medium; formatter.timeStyle = .none
            var byDay: [Date: Bucket] = [:]
            let total = box.fetchResult.count
            var idx = 0
            while idx < total {
                if Task.isCancelled { break }
                let end = min(idx + 500, total)
                autoreleasepool {
                    for i in idx..<end {
                        let asset = box.fetchResult.object(at: i)
                        guard let date = asset.creationDate else { continue }
                        let dayStart = calendar.startOfDay(for: date)
                        var b = byDay[dayStart] ?? Bucket()
                        let id = asset.localIdentifier
                        b.count += 1
                        if b.previews.count < 3 { b.previews.append(id) }
                        if let cached = cachedSizes[id], cached > 0 { b.bytes += cached }
                        byDay[dayStart] = b
                    }
                }
                idx = end
            }

            return byDay.compactMap { dayStart, b -> HeavyDayCluster? in
                guard b.count >= 5 else { return nil }
                return HeavyDayCluster(
                    startOfDay: dayStart,
                    formattedDate: formatter.string(from: dayStart),
                    itemCount: b.count,
                    knownBytes: b.bytes,
                    previewAssetIDs: b.previews
                )
            }
        }.value

        guard !Task.isCancelled else { return }
        days = scanned
    }
}
