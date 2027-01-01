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
        self == .mostItems
            ? L10n.pick("Most Items", ar: "الأكثر عناصر")
            : L10n.pick("Largest Size", ar: "الأكبر حجماً")
    }
}

private struct HeavyDayCluster: Identifiable, Hashable, Sendable {
    let startOfDay: Date
    let formattedDate: String
    let itemCount: Int
    let knownBytes: Int64
    let previewAssetIDs: [String]

    var id: TimeInterval { startOfDay.timeIntervalSince1970 }

    var localizedDate: String {
        L10n.formatDate(startOfDay, dateStyle: .medium, timeStyle: .none)
    }

    var mediaBucket: MediaBucket {
        MediaBucket.heavyDayBucket(
            startOfDay: startOfDay,
            formattedDate: localizedDate,
            count: itemCount,
            knownBytes: knownBytes
        )
    }
}

/// Heavy Days Smart Find — ranks burst photo days (≥5 items) by count or size.
/// Tapping any day opens `BucketDetailView` reliably with lightweight deterministic routes.
struct HeavyDaysView: View {
    let libraryStore: PhotoLibraryStore

    @EnvironmentObject private var languageManager: AppLanguageManager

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
        let _ = languageManager.language
        ZStack {
            OLEDTheme.canvas.ignoresSafeArea()

            if isLoading && days.isEmpty {
                VStack(spacing: 14) {
                    ProgressView().tint(.white)
                    Text(L10n.pick("Finding your busiest days…", ar: "جارٍ البحث عن الأيام الأثقل…")).font(.subheadline).foregroundStyle(.white.opacity(0.62))
                }
            } else if days.isEmpty {
                ContentUnavailableView(
                    L10n.pick("No Heavy Days Found", ar: "لا توجد أيام ثقيلة"),
                    systemImage: "flame",
                    description: Text(L10n.pick(
                        "Days with 5 or more photos or videos will appear here for fast cleanup.",
                        ar: "الأيام التي تحتوي على 5 صور أو فيديوهات فأكثر ستظهر هنا لتنظيفها بسرعة."
                    ))
                )
                .foregroundStyle(.white)
            } else {
                VStack(spacing: 0) {
                    Picker(L10n.pick("Sort Heavy Days", ar: "ترتيب الأيام الأثقل"), selection: $sortMode) {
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
                                            Text(day.localizedDate).font(.headline.weight(.bold)).foregroundStyle(.white)
                                            HStack(spacing: 8) {
                                                Label(L10n.countItems(day.itemCount), systemImage: "flame.fill")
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
                                        Image(systemName: "chevron.forward").font(.caption.weight(.bold)).foregroundStyle(.white.opacity(0.32))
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
        .navigationTitle(L10n.t("Heavy Days"))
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
                    formattedDate: L10n.formatDate(dayStart, dateStyle: .medium, timeStyle: .none),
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
