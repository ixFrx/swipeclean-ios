import Photos
import SwiftUI

private struct SendableHeavyDaysFetchBox: @unchecked Sendable {
    let fetchResult: PHFetchResult<PHAsset>
}

private enum HeavyDaysSortMode: String, CaseIterable, Identifiable {
    case mostItems
    case largestSize

    var id: String { rawValue }

    var title: String {
        switch self {
        case .mostItems: return "Most Items"
        case .largestSize: return "Largest Size"
        }
    }
}

private struct HeavyDayCluster: Identifiable, Hashable, Sendable {
    let startOfDay: Date
    let formattedDate: String
    let itemCount: Int
    let knownBytes: Int64
    let previewAssetIDs: [String]

    var id: TimeInterval { startOfDay.timeIntervalSince1970 }
}

/// Smart Sniper C: Ranks camera-spam days (≥5 items) by item count or cached storage footprint,
/// showing a 3-photo mini preview strip and opening straight into the full Swipe Deck for that day.
struct HeavyDaysView: View {
    let libraryStore: PhotoLibraryStore

    @State private var days: [HeavyDayCluster] = []
    @State private var sortMode: HeavyDaysSortMode = .mostItems
    @State private var isLoading = true

    private var sortedDays: [HeavyDayCluster] {
        switch sortMode {
        case .mostItems:
            return days.sorted {
                if $0.itemCount == $1.itemCount { return $0.startOfDay > $1.startOfDay }
                return $0.itemCount > $1.itemCount
            }
        case .largestSize:
            return days.sorted {
                if $0.knownBytes == $1.knownBytes { return $0.itemCount > $1.itemCount }
                return $0.knownBytes > $1.knownBytes
            }
        }
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if isLoading {
                VStack(spacing: 14) {
                    ProgressView().tint(.white)
                    Text("Finding your heaviest days…")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.62))
                }
            } else if days.isEmpty {
                ContentUnavailableView(
                    "No Heavy Days Found",
                    systemImage: "flame",
                    description: Text("Days with 5 or more photos or videos will appear here for fast burst cleanup.")
                )
                .foregroundStyle(.white)
            } else {
                VStack(spacing: 0) {
                    Picker("Sort Heavy Days", selection: $sortMode) {
                        ForEach(HeavyDaysSortMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Color(red: 0.06, green: 0.06, blue: 0.07))

                    ScrollView(showsIndicators: false) {
                        LazyVStack(spacing: 10) {
                            ForEach(sortedDays) { day in
                                NavigationLink(
                                    value: SwipeDeckSource.heavyDay(
                                        startOfDay: day.startOfDay,
                                        title: day.formattedDate
                                    )
                                ) {
                                    heavyDayRow(day)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(16)
                    }
                }
            }
        }
        .navigationTitle("Heavy Days")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Color.black, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .task {
            await scanHeavyDays()
        }
        .onChange(of: libraryStore.libraryChangeRevision) { _, _ in
            Task { await scanHeavyDays() }
        }
    }

    private func heavyDayRow(_ day: HeavyDayCluster) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text(day.formattedDate)
                    .font(.headline.weight(.bold))
                    .foregroundStyle(.white)

                HStack(spacing: 8) {
                    Label("\(day.itemCount.formatted()) items", systemImage: "flame.fill")
                        .font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(Color(red: 1.0, green: 0.42, blue: 0.36))

                    if day.knownBytes > 0 {
                        Text("•")
                            .foregroundStyle(.white.opacity(0.3))
                        Text(ByteSizeFormatter.format(day.knownBytes))
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.68))
                    }
                }
            }

            Spacer(minLength: 8)

            // 3-photo mini thumbnail strip
            HStack(spacing: 4) {
                ForEach(day.previewAssetIDs.prefix(3), id: \.self) { id in
                    SniperMiniThumbnail(assetID: id, side: 44, cornerRadius: 8)
                }
            }

            Image(systemName: "chevron.right")
                .font(.caption.weight(.bold))
                .foregroundStyle(.white.opacity(0.32))
        }
        .padding(13)
        .background(Color(red: 0.085, green: 0.085, blue: 0.098), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
        )
    }

    private func scanHeavyDays() async {
        let allResult = libraryStore.fetchAssets(for: .allMedia, sortOrder: .newestFirst, timeFilter: .allTime)
        let box = SendableHeavyDaysFetchBox(fetchResult: allResult)
        let cachedSizes = libraryStore.allCachedFileSizesSnapshot()

        let scanned: [HeavyDayCluster] = await Task.detached(priority: .userInitiated) {
            struct Bucket {
                var count: Int = 0
                var bytes: Int64 = 0
                var previewIDs: [String] = []
            }

            let calendar = Calendar.current
            let formatter = DateFormatter()
            formatter.dateStyle = .medium
            formatter.timeStyle = .none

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
                        var bucket = byDay[dayStart] ?? Bucket()
                        bucket.count += 1
                        let id = asset.localIdentifier
                        if let cached = cachedSizes[id], cached > 0 {
                            bucket.bytes += cached
                        }
                        if bucket.previewIDs.count < 3 {
                            bucket.previewIDs.append(id)
                        }
                        byDay[dayStart] = bucket
                    }
                }
                idx = end
            }

            return byDay.compactMap { dayStart, bucket -> HeavyDayCluster? in
                guard bucket.count >= 5 else { return nil }
                return HeavyDayCluster(
                    startOfDay: dayStart,
                    formattedDate: formatter.string(from: dayStart),
                    itemCount: bucket.count,
                    knownBytes: bucket.bytes,
                    previewAssetIDs: bucket.previewIDs
                )
            }
        }.value

        days = scanned
        isLoading = false
    }
}
