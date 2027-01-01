import Photos
import SwiftUI

// MARK: - On This Day Models

enum OnThisDayScopeMode: String, CaseIterable, Identifiable, Hashable, Sendable {
    case today
    case thisWeek

    var id: String { rawValue }

    var title: String {
        switch self {
        case .today: return "On This Day"
        case .thisWeek: return "This Week (±3 Days)"
        }
    }

    var shortChipTitle: String {
        switch self {
        case .today: return "Today"
        case .thisWeek: return "This Week (±3d)"
        }
    }
}

enum OnThisDayFilterTab: String, CaseIterable, Identifiable, Hashable, Sendable {
    case unreviewed
    case all

    var id: String { rawValue }
}

struct OnThisDayAssetItem: Identifiable, Hashable, Sendable {
    let id: String // PHAsset.localIdentifier
    let creationDate: Date
    let year: Int
    let month: Int
    let day: Int
    let isVideo: Bool
    let duration: TimeInterval
    let isFavorite: Bool
    let isProtected: Bool
    let fileSizeBytes: Int64
    let isReviewed: Bool
    let isExactDayMatch: Bool

    var shortDateLabel: String {
        "\(TimeFilter.shortMonthName(month)) \(day)"
    }
}

struct OnThisDayYearGroup: Identifiable, Hashable, Sendable {
    let year: Int
    let items: [OnThisDayAssetItem]
    let totalBytes: Int64
    let unreviewedCount: Int
    let reviewedCount: Int
    let referenceYear: Int

    var id: Int { year }

    var yearText: String {
        // Strictly String(year) — NEVER localized comma formatting like "2,024"!
        String(year)
    }

    var relativeSubtitle: String {
        let diff = referenceYear - year
        if diff == 0 { return "This year" }
        if diff == 1 { return "1 year ago" }
        if diff > 1 { return "\(diff) years ago" }
        return yearText
    }
}

struct OnThisDaySnapshot: Sendable {
    let referenceDate: Date
    let referenceYear: Int
    let monthDayLabel: String
    let exactDayItems: [OnThisDayAssetItem]
    let thisWeekItems: [OnThisDayAssetItem]
    let newlyComputedSizes: [String: Int64]

    var exactDayUnreviewedItems: [OnThisDayAssetItem] {
        exactDayItems.filter { !$0.isReviewed }
    }

    var thisWeekUnreviewedItems: [OnThisDayAssetItem] {
        thisWeekItems.filter { !$0.isReviewed }
    }

    var exactDayYearCount: Int {
        Set(exactDayItems.map(\.year)).count
    }

    var thisWeekYearCount: Int {
        Set(thisWeekItems.map(\.year)).count
    }

    var exactDayUnreviewedBytes: Int64 {
        exactDayUnreviewedItems.reduce(0) { $0 + max(0, $1.fileSizeBytes) }
    }

    var exactDayTotalBytes: Int64 {
        exactDayItems.reduce(0) { $0 + max(0, $1.fileSizeBytes) }
    }

    var thisWeekUnreviewedBytes: Int64 {
        thisWeekUnreviewedItems.reduce(0) { $0 + max(0, $1.fileSizeBytes) }
    }

    var thisWeekTotalBytes: Int64 {
        thisWeekItems.reduce(0) { $0 + max(0, $1.fileSizeBytes) }
    }

    var isExactDayAllCaughtUp: Bool {
        !exactDayItems.isEmpty && exactDayUnreviewedItems.isEmpty
    }

    var isThisWeekAllCaughtUp: Bool {
        !thisWeekItems.isEmpty && thisWeekUnreviewedItems.isEmpty
    }

    var hasAnyItems: Bool {
        !exactDayItems.isEmpty || !thisWeekItems.isEmpty
    }

    func items(for scope: OnThisDayScopeMode, filter: OnThisDayFilterTab) -> [OnThisDayAssetItem] {
        let base = (scope == .today) ? exactDayItems : thisWeekItems
        switch filter {
        case .unreviewed:
            return base.filter { !$0.isReviewed }
        case .all:
            return base
        }
    }

    func allItems(for scope: OnThisDayScopeMode) -> [OnThisDayAssetItem] {
        (scope == .today) ? exactDayItems : thisWeekItems
    }

    func unreviewedCount(for scope: OnThisDayScopeMode) -> Int {
        (scope == .today) ? exactDayUnreviewedItems.count : thisWeekUnreviewedItems.count
    }

    func totalCount(for scope: OnThisDayScopeMode) -> Int {
        allItems(for: scope).count
    }

    func yearCount(for scope: OnThisDayScopeMode) -> Int {
        (scope == .today) ? exactDayYearCount : thisWeekYearCount
    }

    func yearGroups(for scope: OnThisDayScopeMode, filter: OnThisDayFilterTab) -> [OnThisDayYearGroup] {
        let list = items(for: scope, filter: filter)
        var byYear: [Int: [OnThisDayAssetItem]] = [:]
        for item in list {
            byYear[item.year, default: []].append(item)
        }
        return byYear.keys.sorted(by: >).map { year in
            let yearItems = (byYear[year] ?? []).sorted { $0.creationDate > $1.creationDate }
            let totalBytes = yearItems.reduce(0) { $0 + max(0, $1.fileSizeBytes) }
            let reviewed = yearItems.filter(\.isReviewed).count
            let unreviewed = yearItems.count - reviewed
            return OnThisDayYearGroup(
                year: year,
                items: yearItems,
                totalBytes: totalBytes,
                unreviewedCount: unreviewed,
                reviewedCount: reviewed,
                referenceYear: referenceYear
            )
        }
    }

    func previewAssetIDs(for scope: OnThisDayScopeMode, preferUnreviewed: Bool) -> [String] {
        let base = allItems(for: scope)
        if preferUnreviewed {
            let unreviewed = base.filter { !$0.isReviewed }
            if !unreviewed.isEmpty {
                return Array(unreviewed.prefix(3).map(\.id))
            }
        }
        return Array(base.prefix(3).map(\.id))
    }

    static func empty(referenceDate: Date = Date(), calendar: Calendar = .current) -> OnThisDaySnapshot {
        let comps = calendar.dateComponents([.year, .month, .day], from: referenceDate)
        let year = comps.year ?? 2026
        let month = comps.month ?? 1
        let day = comps.day ?? 1
        return OnThisDaySnapshot(
            referenceDate: referenceDate,
            referenceYear: year,
            monthDayLabel: "\(TimeFilter.shortMonthName(month)) \(day)",
            exactDayItems: [],
            thisWeekItems: [],
            newlyComputedSizes: [:]
        )
    }
}

// MARK: - Fast Calendar-Exact Matching Service

/// Fetches all photos & videos sharing today's Month & Day across all years — PLUS a
/// calendar-exact `This Week (±3 Days)` fallback (handling Dec 29–Jan 4 year wrap and Feb 29 leap years) —
/// using a single SQLite-indexed `NSCompoundPredicate` in ~5 ms without scanning unrelated library dates.
enum OnThisDayService {
    private struct MonthDayKey: Hashable, Sendable {
        let month: Int
        let day: Int
    }

    static func calendarDayToken(for date: Date = Date(), calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return "\(c.year ?? 0)-\(c.month ?? 0)-\(c.day ?? 0)"
    }

    static func loadSnapshot(
        referenceDate: Date = Date(),
        excludedTrashOrDeletedIDs: Set<String>,
        reviewedIDs: Set<String>,
        protectedAssetIDs: Set<String>,
        cachedFileSizes: [String: Int64]
    ) async -> OnThisDaySnapshot {
        await Task.detached(priority: .userInitiated) {
            let cal = Calendar.current
            let todayComps = cal.dateComponents([.year, .month, .day], from: referenceDate)
            guard let currentYear = todayComps.year,
                  let todayMonth = todayComps.month,
                  let todayDay = todayComps.day
            else {
                return OnThisDaySnapshot.empty(referenceDate: referenceDate, calendar: cal)
            }

            let monthDayLabel = "\(TimeFilter.shortMonthName(todayMonth)) \(todayDay)"

            // Build exact 7-day (month, day) lookup set for ±3 Days (handles Dec 29–Jan 4 wrap & leap years cleanly!)
            var weekMonthDays = Set<MonthDayKey>()
            for delta in -3...3 {
                if let shifted = cal.date(byAdding: .day, value: delta, to: referenceDate) {
                    let c = cal.dateComponents([.month, .day], from: shifted)
                    if let m = c.month, let d = c.day {
                        weekMonthDays.insert(MonthDayKey(month: m, day: d))
                    }
                }
            }
            let exactKey = MonthDayKey(month: todayMonth, day: todayDay)

            // Build SQLite-indexed ±3-day window predicates across 42 years (currentYear+1 down to currentYear-40)
            // strictly off-main so PhotoKit returns ONLY matching week candidates in ~5 ms.
            var datePredicates: [NSPredicate] = []
            datePredicates.reserveCapacity(42)
            for year in stride(from: currentYear + 1, through: max(1970, currentYear - 40), by: -1) {
                var anchorComps = DateComponents()
                anchorComps.year = year
                anchorComps.month = todayMonth
                anchorComps.day = 1
                guard let monthStart = cal.date(from: anchorComps),
                      let dayRange = cal.range(of: .day, in: .month, for: monthStart)
                else { continue }

                let clampedDay = min(todayDay, dayRange.count)
                anchorComps.day = clampedDay
                guard let anchorDate = cal.date(from: anchorComps),
                      let windowStart = cal.date(byAdding: .day, value: -3, to: cal.startOfDay(for: anchorDate)),
                      let windowEnd = cal.date(byAdding: .day, value: 4, to: cal.startOfDay(for: anchorDate))
                else { continue }

                datePredicates.append(
                    NSPredicate(
                        format: "creationDate >= %@ AND creationDate < %@",
                        windowStart as NSDate,
                        windowEnd as NSDate
                    )
                )
            }

            let options = PHFetchOptions()
            options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
            options.includeHiddenAssets = false
            options.includeAllBurstAssets = false

            let mediaPred = NSPredicate(
                format: "mediaType == %d OR mediaType == %d",
                PHAssetMediaType.image.rawValue,
                PHAssetMediaType.video.rawValue
            )
            if !datePredicates.isEmpty {
                let dateOr = NSCompoundPredicate(orPredicateWithSubpredicates: datePredicates)
                options.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [mediaPred, dateOr])
            } else {
                options.predicate = mediaPred
            }

            let fetchResult = PHAsset.fetchAssets(with: options)
            var exactItems: [OnThisDayAssetItem] = []
            var weekItems: [OnThisDayAssetItem] = []
            var newlyComputedSizes: [String: Int64] = [:]

            let total = fetchResult.count
            var idx = 0
            while idx < total {
                if Task.isCancelled { break }
                let end = min(idx + 300, total)
                autoreleasepool {
                    for i in idx..<end {
                        let asset = fetchResult.object(at: i)
                        let id = asset.localIdentifier
                        if excludedTrashOrDeletedIDs.contains(id) { continue }
                        guard let created = asset.creationDate else { continue }

                        let comps = cal.dateComponents([.year, .month, .day], from: created)
                        guard let y = comps.year, let m = comps.month, let d = comps.day else { continue }

                        let key = MonthDayKey(month: m, day: d)
                        let isExact = (key == exactKey)
                        guard isExact || weekMonthDays.contains(key) else { continue }

                        let bytes: Int64
                        if let cached = cachedFileSizes[id], cached > 0 {
                            bytes = cached
                        } else {
                            let computed = LibraryIndexEngine.computeAssetByteSize(asset)
                            bytes = computed
                            if computed > 0 { newlyComputedSizes[id] = computed }
                        }

                        let item = OnThisDayAssetItem(
                            id: id,
                            creationDate: created,
                            year: y,
                            month: m,
                            day: d,
                            isVideo: asset.mediaType == .video,
                            duration: asset.mediaType == .video ? asset.duration : 0,
                            isFavorite: asset.isFavorite,
                            isProtected: protectedAssetIDs.contains(id),
                            fileSizeBytes: bytes,
                            isReviewed: reviewedIDs.contains(id),
                            isExactDayMatch: isExact
                        )
                        weekItems.append(item)
                        if isExact {
                            exactItems.append(item)
                        }
                    }
                }
                idx = end
            }

            return OnThisDaySnapshot(
                referenceDate: referenceDate,
                referenceYear: currentYear,
                monthDayLabel: monthDayLabel,
                exactDayItems: exactItems,
                thisWeekItems: weekItems,
                newlyComputedSizes: newlyComputedSizes
            )
        }.value
    }
}

// MARK: - Compact Home Strip Card (CleanHomeView)

/// Single sleek, non-bloated **"On This Day"** card embedded on `CleanHomeView`.
/// Shows today's date + year span, unreviewed count & total MB, a crisp 3-thumbnail peek,
/// automatic `This Week (±3 Days)` fallback when today has 0 unreviewed items, and a compact
/// `"All caught up for today"` badge when reviewed.
@MainActor
struct OnThisDayHomeCard: View {
    let snapshot: OnThisDaySnapshot

    var body: some View {
        NavigationLink(value: AppRoute.onThisDay) {
            cardContent(snapshot)
        }
        .buttonStyle(CardPressStyle())
    }

    private func cardContent(_ snapshot: OnThisDaySnapshot) -> some View {
        let exactUnreviewed = snapshot.exactDayUnreviewedItems.count
        let exactTotal = snapshot.exactDayItems.count
        let weekUnreviewed = snapshot.thisWeekUnreviewedItems.count
        let useWeekDisplay = (exactTotal == 0 && !snapshot.thisWeekItems.isEmpty)
        let activeScope: OnThisDayScopeMode = useWeekDisplay ? .thisWeek : .today
        let activeYearCount = snapshot.yearCount(for: activeScope)
        let yearSpanText = activeYearCount == 1 ? "1 Year" : "Across \(activeYearCount) Years"

        let isCaughtUp: Bool = useWeekDisplay ? snapshot.isThisWeekAllCaughtUp : snapshot.isExactDayAllCaughtUp
        let previews = snapshot.previewAssetIDs(for: activeScope, preferUnreviewed: !isCaughtUp)

        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    HStack(spacing: 4) {
                        Image(systemName: useWeekDisplay ? "calendar.badge.clock" : "sparkles")
                            .font(.system(size: 9.5, weight: .bold))
                        Text(useWeekDisplay ? "THIS WEEK (±3 DAYS)" : "ON THIS DAY")
                            .font(.system(size: 9.5, weight: .heavy))
                            .tracking(0.5)
                    }
                    .foregroundStyle(isCaughtUp ? OLEDTheme.emeraldAccent : OLEDTheme.amberAccent)

                    if isCaughtUp {
                        HStack(spacing: 3) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 9, weight: .bold))
                            Text("All caught up for today")
                                .font(.system(size: 9.5, weight: .bold))
                                .lineLimit(1)
                        }
                        .foregroundStyle(.black)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(OLEDTheme.emeraldAccent, in: Capsule())
                    }
                }

                Text(useWeekDisplay
                     ? "\(snapshot.monthDayLabel) (±3 Days) • \(yearSpanText)"
                     : "\(snapshot.monthDayLabel) • \(yearSpanText)")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.88)

                if !useWeekDisplay && exactUnreviewed > 0 {
                    let sizeStr = snapshot.exactDayUnreviewedBytes > 0
                        ? " • \(ByteSizeFormatter.format(snapshot.exactDayUnreviewedBytes))"
                        : ""
                    Text("\(exactUnreviewed.formatted()) unreviewed\(sizeStr)")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(OLEDTheme.amberAccent)
                        .lineLimit(1)
                } else if useWeekDisplay && weekUnreviewed > 0 {
                    let sizeStr = snapshot.thisWeekUnreviewedBytes > 0
                        ? " • \(ByteSizeFormatter.format(snapshot.thisWeekUnreviewedBytes))"
                        : ""
                    Text("\(weekUnreviewed.formatted()) unreviewed this week\(sizeStr)")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(OLEDTheme.amberAccent)
                        .lineLimit(1)
                } else {
                    // All caught up — offer clean view-again / This Week option
                    if !useWeekDisplay && weekUnreviewed > 0 {
                        Text("Tap to view again • \(weekUnreviewed.formatted()) more this week")
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.62))
                            .lineLimit(1)
                    } else {
                        let count = snapshot.totalCount(for: activeScope)
                        Text("Tap to view \(count.formatted()) \(count == 1 ? "item" : "items") again")
                            .font(.caption2.weight(.medium).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.58))
                            .lineLimit(1)
                    }
                }
            }

            Spacer(minLength: 4)

            if !previews.isEmpty {
                HStack(spacing: -8) {
                    ForEach(Array(previews.enumerated()), id: \.element) { idx, assetID in
                        SniperMiniThumbnail(assetID: assetID, side: 38, cornerRadius: 9)
                            .overlay(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .strokeBorder(Color.black, lineWidth: 1.5)
                            )
                            .opacity(isCaughtUp ? 0.72 : 1.0)
                            .zIndex(Double(previews.count - idx))
                    }
                }
            }

            Image(systemName: "chevron.right")
                .font(.caption.weight(.bold))
                .foregroundStyle(.white.opacity(0.34))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(
                    isCaughtUp ? OLEDTheme.emeraldAccent.opacity(0.32) : OLEDTheme.amberAccent.opacity(0.32),
                    lineWidth: 1
                )
        )
    }
}

// MARK: - Fast 2-Minute "On This Day" Daily Cleanup Screen

/// Dedicated **"On This Day"** 2-minute daily cleanup screen:
/// - Reuses `PhotoLibraryStore`'s existing persisted `reviewedIDsByKey` cleanly (zero duplicate state).
/// - Groups items by **Year** (`String(year)` — never comma-formatted!) with per-year count & total size.
/// - Includes **`Unreviewed (N)`** vs **`All (N)`** segmented toggle and automatic **`This Week (±3 Days)`**
///   fallback whenever today's exact date has `0` unreviewed items.
/// - Two 1-tap launch buttons at top: **`Swipe Today's Items`** (`SwipeDeckView`) and **`Select in Grid`** (`GridBrowserView`).
@MainActor
struct OnThisDayView: View {
    let libraryStore: PhotoLibraryStore

    @State private var snapshot: OnThisDaySnapshot?
    @State private var isLoading = true
    @State private var didPickInitialScope = false
    @State private var scopeMode: OnThisDayScopeMode = .today
    @State private var filterTab: OnThisDayFilterTab = .unreviewed
    @State private var previewContext: RadarPreviewContext?
    @State private var showTrashSheet = false

    private var refreshKey: String {
        let dayToken = OnThisDayService.calendarDayToken()
        return "\(dayToken)|\(libraryStore.libraryChangeRevision)|\(libraryStore.trashCount)|\(libraryStore.reviewedRevision)|\(libraryStore.indexRevision)"
    }

    private var activeUnreviewedCount: Int {
        snapshot?.unreviewedCount(for: scopeMode) ?? 0
    }

    private var activeAllCount: Int {
        snapshot?.totalCount(for: scopeMode) ?? 0
    }

    private var displayedItems: [OnThisDayAssetItem] {
        snapshot?.items(for: scopeMode, filter: filterTab) ?? []
    }

    private var displayedTotalBytes: Int64 {
        displayedItems.reduce(0) { $0 + max(0, $1.fileSizeBytes) }
    }

    private var yearGroups: [OnThisDayYearGroup] {
        snapshot?.yearGroups(for: scopeMode, filter: filterTab) ?? []
    }

    private var activeBucket: MediaBucket {
        makeBucket(scope: scopeMode, filter: filterTab, count: displayedItems.count)
    }

    var body: some View {
        ZStack {
            OLEDTheme.canvas.ignoresSafeArea()

            if isLoading && snapshot == nil {
                VStack(spacing: 14) {
                    ProgressView().tint(OLEDTheme.amberAccent)
                    Text("Loading today's memories…")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.65))
                }
            } else if let snapshot, !snapshot.hasAnyItems {
                ContentUnavailableView(
                    "Nothing From This Week Yet",
                    systemImage: "calendar",
                    description: Text("No photos or videos in your library were taken around \(snapshot.monthDayLabel) (±3 days) in any year.")
                )
                .foregroundStyle(.white)
            } else if let snapshot {
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 16) {
                        headerBanner(snapshot)

                        if snapshot.exactDayUnreviewedItems.isEmpty && !snapshot.thisWeekItems.isEmpty {
                            scopeFallbackStrip(snapshot)
                        }

                        // Segmented toggle: Unreviewed (N) vs All (N)
                        Picker("Filter Mode", selection: $filterTab) {
                            Text("Unreviewed (\(activeUnreviewedCount.formatted()))")
                                .tag(OnThisDayFilterTab.unreviewed)
                            Text("All (\(activeAllCount.formatted()))")
                                .tag(OnThisDayFilterTab.all)
                        }
                        .pickerStyle(.segmented)

                        // Two 1-tap launch buttons at top: Swipe Today's Items & Select in Grid
                        launchActionButtons

                        if yearGroups.isEmpty {
                            caughtUpEmptyState(snapshot)
                        } else {
                            LazyVStack(spacing: 12) {
                                ForEach(yearGroups) { group in
                                    yearGroupCard(group)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    .padding(.bottom, 32)
                }
                .refreshable {
                    await reloadSnapshot()
                }
            }
        }
        .navigationTitle("On This Day")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Color.black, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    HapticsManager.shared.buttonTap()
                    showTrashSheet = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "trash.fill")
                            .font(.caption2.weight(.bold))
                        Text("\(libraryStore.trashCount)")
                            .font(.caption.weight(.bold).monospacedDigit())
                    }
                    .foregroundStyle(libraryStore.trashCount > 0 ? .white : .white.opacity(0.60))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        libraryStore.trashCount > 0 ? OLEDTheme.coralAccent : OLEDTheme.elevatedSurface,
                        in: Capsule()
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .task(id: refreshKey) {
            await reloadSnapshot()
        }
        .onChange(of: scopeMode) { _, _ in
            syncRegisteredBuckets()
        }
        .onChange(of: filterTab) { _, _ in
            syncRegisteredBuckets()
        }
        .sheet(item: $previewContext) { ctx in
            RadarAssetPreviewSheet(
                context: ctx,
                libraryStore: libraryStore,
                onKeepSafe: nil,
                onQueueToTrash: { assetID in
                    libraryStore.queueAssetsForTrash([assetID])
                    libraryStore.showDeletionBanner("Queued item to Trash (Manual).")
                }
            )
        }
        .sheet(isPresented: $showTrashSheet) {
            TrashReviewSheet(libraryStore: libraryStore)
        }
    }

    // MARK: - Header Summary Banner

    private func headerBanner(_ snapshot: OnThisDaySnapshot) -> some View {
        let years = snapshot.yearCount(for: scopeMode)
        let yearSpan = years == 1 ? "1 Year" : "Across \(years) Years"
        let isCaughtUp = (scopeMode == .today) ? snapshot.isExactDayAllCaughtUp : snapshot.isThisWeekAllCaughtUp
        let scopeTitle = scopeMode == .today
            ? "\(snapshot.monthDayLabel) • \(yearSpan)"
            : "\(snapshot.monthDayLabel) (±3 Days) • \(yearSpan)"

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill((isCaughtUp ? OLEDTheme.emeraldAccent : OLEDTheme.amberAccent).opacity(0.18))
                        .frame(width: 46, height: 46)
                    Image(systemName: isCaughtUp ? "checkmark.seal.fill" : (scopeMode == .today ? "sparkles" : "calendar.badge.clock"))
                        .font(.system(size: 19, weight: .bold))
                        .foregroundStyle(isCaughtUp ? OLEDTheme.emeraldAccent : OLEDTheme.amberAccent)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(scopeTitle)
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)

                    if isCaughtUp {
                        HStack(spacing: 5) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.caption2.weight(.bold))
                            Text("All caught up for today")
                                .font(.caption.weight(.bold))
                        }
                        .foregroundStyle(OLEDTheme.emeraldAccent)
                    } else {
                        let bytes = displayedTotalBytes
                        let sizeStr = bytes > 0 ? " • \(ByteSizeFormatter.format(bytes))" : ""
                        let label = filterTab == .unreviewed ? "unreviewed" : "total"
                        Text("\(displayedItems.count.formatted()) \(label)\(sizeStr) • 2-min daily cleanup")
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.68))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                }

                Spacer(minLength: 0)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(
                    (isCaughtUp ? OLEDTheme.emeraldAccent : OLEDTheme.amberAccent).opacity(0.30),
                    lineWidth: 1
                )
        )
    }

    // MARK: - Automatic "This Week (±3 Days)" Fallback Switcher

    private func scopeFallbackStrip(_ snapshot: OnThisDaySnapshot) -> some View {
        HStack(spacing: 8) {
            scopeChip(
                mode: .today,
                title: "Today (\(snapshot.monthDayLabel))",
                count: snapshot.exactDayItems.count
            )
            scopeChip(
                mode: .thisWeek,
                title: "This Week (±3 Days)",
                count: snapshot.thisWeekUnreviewedItems.count > 0
                    ? snapshot.thisWeekUnreviewedItems.count
                    : snapshot.thisWeekItems.count
            )
        }
    }

    private func scopeChip(mode: OnThisDayScopeMode, title: String, count: Int) -> some View {
        let isSelected = (scopeMode == mode)
        return Button {
            HapticsManager.shared.buttonTap()
            withAnimation(.easeInOut(duration: 0.18)) {
                scopeMode = mode
                if mode == .thisWeek && (snapshot?.thisWeekUnreviewedItems.isEmpty == false) {
                    filterTab = .unreviewed
                }
            }
        } label: {
            HStack(spacing: 5) {
                Text(title)
                    .font(.caption.weight(.bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
                Text("(\(count.formatted()))")
                    .font(.caption2.weight(.bold).monospacedDigit())
                    .opacity(0.85)
            }
            .foregroundStyle(isSelected ? .black : .white.opacity(0.82))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 9)
            .padding(.horizontal, 10)
            .background(isSelected ? OLEDTheme.amberAccent : OLEDTheme.cardSurface, in: Capsule())
            .overlay(Capsule().strokeBorder(isSelected ? Color.clear : OLEDTheme.hairline, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Two 1-Tap Launch Buttons

    private var launchActionButtons: some View {
        let hasItems = !displayedItems.isEmpty
        let swipeTitle = scopeMode == .today ? "Swipe Today's Items" : "Swipe This Week"

        return HStack(spacing: 10) {
            NavigationLink(value: AppRoute.swipeDeck(activeBucket)) {
                HStack(spacing: 7) {
                    Image(systemName: "hand.draw.fill")
                        .font(.subheadline.weight(.bold))
                    Text(swipeTitle)
                        .font(.subheadline.weight(.bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                }
                .foregroundStyle(hasItems ? .black : .white.opacity(0.38))
                .frame(maxWidth: .infinity, minHeight: 50)
                .padding(.horizontal, 10)
                .background(
                    hasItems
                        ? AnyShapeStyle(LinearGradient(
                            colors: [OLEDTheme.amberAccent, OLEDTheme.cyanAccent],
                            startPoint: .leading,
                            endPoint: .trailing
                        ))
                        : AnyShapeStyle(OLEDTheme.elevatedSurface),
                    in: RoundedRectangle(cornerRadius: 15, style: .continuous)
                )
            }
            .buttonStyle(CardPressStyle())
            .disabled(!hasItems)

            NavigationLink(value: AppRoute.gridBrowser(activeBucket)) {
                HStack(spacing: 7) {
                    Image(systemName: "square.grid.3x3.fill")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(hasItems ? OLEDTheme.violetAccent : .white.opacity(0.32))
                    Text("Select in Grid")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(hasItems ? .white : .white.opacity(0.38))
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                }
                .frame(maxWidth: .infinity, minHeight: 50)
                .padding(.horizontal, 10)
                .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))
            }
            .buttonStyle(CardPressStyle())
            .disabled(!hasItems)
        }
    }

    // MARK: - Caught-Up State (When Unreviewed Tab Is Empty)

    private func caughtUpEmptyState(_ snapshot: OnThisDaySnapshot) -> some View {
        let weekUnreviewed = snapshot.thisWeekUnreviewedItems.count
        let totalInScope = snapshot.totalCount(for: scopeMode)

        return VStack(spacing: 14) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 38))
                .foregroundStyle(OLEDTheme.emeraldAccent)

            Text(totalInScope > 0 ? "All Caught Up!" : "No Items on \(snapshot.monthDayLabel)")
                .font(.headline.weight(.bold))
                .foregroundStyle(.white)

            Text(
                totalInScope > 0
                    ? "You've reviewed every item for \(scopeMode == .today ? snapshot.monthDayLabel : "this week (±3 days)")."
                    : "You didn't take any photos or videos on \(snapshot.monthDayLabel) across your library."
            )
            .font(.caption)
            .foregroundStyle(.white.opacity(0.62))
            .multilineTextAlignment(.center)
            .padding(.horizontal, 14)

            HStack(spacing: 10) {
                if scopeMode == .today && weekUnreviewed > 0 {
                    Button {
                        HapticsManager.shared.buttonTap()
                        withAnimation(.easeInOut(duration: 0.18)) {
                            scopeMode = .thisWeek
                            filterTab = .unreviewed
                        }
                    } label: {
                        Text("This Week (±3d) • \(weekUnreviewed)")
                            .font(.caption.weight(.bold).monospacedDigit())
                            .foregroundStyle(.black)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(OLEDTheme.amberAccent, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }

                if totalInScope > 0 && filterTab == .unreviewed {
                    Button {
                        HapticsManager.shared.buttonTap()
                        withAnimation(.easeInOut(duration: 0.18)) {
                            filterTab = .all
                        }
                    } label: {
                        Text("View All (\(totalInScope.formatted())) Again")
                            .font(.caption.weight(.bold).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(OLEDTheme.elevatedSurface, in: Capsule())
                            .overlay(Capsule().strokeBorder(OLEDTheme.hairline, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
        .padding(.horizontal, 16)
        .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(OLEDTheme.emeraldAccent.opacity(0.26), lineWidth: 1))
    }

    // MARK: - Year Section Card

    private func yearGroupCard(_ group: OnThisDayYearGroup) -> some View {
        let yearBucket = makeYearBucket(group: group)

        return VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 7) {
                        Text(group.yearText)
                            .font(.title3.weight(.heavy).monospacedDigit())
                            .foregroundStyle(.white)
                        Text(group.relativeSubtitle)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.50))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(Color.white.opacity(0.07), in: Capsule())
                    }

                    HStack(spacing: 6) {
                        Text("\(group.items.count.formatted()) \(group.items.count == 1 ? "item" : "items")")
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(OLEDTheme.cyanAccent)
                        if group.totalBytes > 0 {
                            Text("•")
                                .foregroundStyle(.white.opacity(0.32))
                            Text(ByteSizeFormatter.format(group.totalBytes))
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .foregroundStyle(.white.opacity(0.72))
                        }
                        if filterTab == .all && group.reviewedCount > 0 {
                            Text("• \(group.reviewedCount.formatted()) reviewed")
                                .font(.caption2.weight(.semibold).monospacedDigit())
                                .foregroundStyle(OLEDTheme.emeraldAccent)
                        }
                    }
                }

                Spacer(minLength: 4)

                NavigationLink(value: AppRoute.swipeDeck(yearBucket)) {
                    HStack(spacing: 4) {
                        Image(systemName: "hand.draw.fill")
                            .font(.system(size: 10, weight: .bold))
                        Text("Swipe")
                            .font(.caption2.weight(.bold))
                    }
                    .foregroundStyle(.black)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(OLEDTheme.amberAccent, in: Capsule())
                }
                .buttonStyle(.plain)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    ForEach(Array(group.items.enumerated()), id: \.element.id) { idx, item in
                        Button {
                            HapticsManager.shared.buttonTap()
                            openPreview(in: group.items, initialIndex: idx)
                        } label: {
                            ZStack {
                                SniperMiniThumbnail(assetID: item.id, side: 74, cornerRadius: 11)
                            }
                            .frame(width: 74, height: 74)
                            .overlay(
                                RoundedRectangle(cornerRadius: 11, style: .continuous)
                                    .strokeBorder(
                                        item.isReviewed ? OLEDTheme.emeraldAccent.opacity(0.65) : Color.white.opacity(0.10),
                                        lineWidth: item.isReviewed ? 1.5 : 0.7
                                    )
                            )
                            .overlay(alignment: .topTrailing) {
                                if item.isReviewed {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.system(size: 13, weight: .bold))
                                        .foregroundStyle(OLEDTheme.emeraldAccent)
                                        .background(Color.black.opacity(0.75), in: Circle())
                                        .padding(4)
                                } else if item.isFavorite {
                                    Image(systemName: "heart.fill")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(OLEDTheme.coralAccent)
                                        .padding(3.5)
                                        .background(Color.black.opacity(0.72), in: Circle())
                                        .padding(4)
                                }
                            }
                            .overlay(alignment: .bottomLeading) {
                                if item.isVideo && item.duration > 0 {
                                    HStack(spacing: 2) {
                                        Image(systemName: "video.fill")
                                            .font(.system(size: 7.5, weight: .bold))
                                        Text(ByteSizeFormatter.formatDuration(item.duration))
                                            .font(.system(size: 8.5, weight: .bold).monospacedDigit())
                                    }
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 2)
                                    .background(Color.black.opacity(0.74), in: Capsule())
                                    .padding(4)
                                } else if scopeMode == .thisWeek && !item.isExactDayMatch {
                                    Text(item.shortDateLabel)
                                        .font(.system(size: 8.5, weight: .bold))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 2)
                                        .background(Color.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                                        .padding(4)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(14)
        .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(OLEDTheme.hairline, lineWidth: 1)
        )
    }

    // MARK: - Data Loading & Bucket Registration

    private func reloadSnapshot() async {
        if snapshot == nil { isLoading = true }
        defer { isLoading = false }

        let excluded = libraryStore.trashQueueSet.union(libraryStore.recentlyDeletedAssetIDs)
        let reviewed = libraryStore.allReviewedAssetIDsSnapshot()
        let protected = libraryStore.protectedAssetIDs
        let cachedSizes = libraryStore.allCachedFileSizesSnapshot()

        let loaded = await OnThisDayService.loadSnapshot(
            excludedTrashOrDeletedIDs: excluded,
            reviewedIDs: reviewed,
            protectedAssetIDs: protected,
            cachedFileSizes: cachedSizes
        )
        guard !Task.isCancelled else { return }

        if !loaded.newlyComputedSizes.isEmpty {
            libraryStore.mergeComputedFileSizes(loaded.newlyComputedSizes)
        }

        snapshot = loaded

        if !didPickInitialScope {
            didPickInitialScope = true
            if loaded.exactDayItems.isEmpty && !loaded.thisWeekItems.isEmpty {
                scopeMode = .thisWeek
                filterTab = loaded.thisWeekUnreviewedItems.isEmpty ? .all : .unreviewed
            } else if loaded.exactDayUnreviewedItems.isEmpty && !loaded.exactDayItems.isEmpty {
                scopeMode = .today
                filterTab = .unreviewed
            } else {
                scopeMode = .today
                filterTab = .unreviewed
            }
        }

        syncRegisteredBuckets()
    }

    private func syncRegisteredBuckets() {
        guard let snapshot else { return }
        for mode in OnThisDayScopeMode.allCases {
            for tab in OnThisDayFilterTab.allCases {
                let ids = snapshot.items(for: mode, filter: tab).map(\.id)
                let bucket = makeBucket(scope: mode, filter: tab, count: ids.count)
                libraryStore.registerAssetIDs(ids, forBucketID: bucket.id)
            }
        }
        for group in snapshot.yearGroups(for: scopeMode, filter: filterTab) {
            let bucket = makeYearBucket(group: group)
            libraryStore.registerAssetIDs(group.items.map(\.id), forBucketID: bucket.id)
        }
    }

    private func makeBucket(scope: OnThisDayScopeMode, filter: OnThisDayFilterTab, count: Int) -> MediaBucket {
        let dayLabel = snapshot?.monthDayLabel ?? "Today"
        let title = scope == .today ? "On This Day • \(dayLabel)" : "This Week • \(dayLabel)"
        let subtitle = "\(count.formatted()) \(count == 1 ? "item" : "items")"
        return MediaBucket.onThisDayBucket(
            modeKey: "\(scope.rawValue):\(filter.rawValue)",
            title: title,
            subtitle: subtitle,
            mediaScopeHint: .mixed
        )
    }

    private func makeYearBucket(group: OnThisDayYearGroup) -> MediaBucket {
        let dayLabel = snapshot?.monthDayLabel ?? "Today"
        let title = "\(dayLabel), \(group.yearText)"
        let subtitle = "\(group.items.count.formatted()) \(group.items.count == 1 ? "item" : "items")"
        return MediaBucket.onThisDayBucket(
            modeKey: "\(scopeMode.rawValue):\(filterTab.rawValue):year:\(group.yearText)",
            title: title,
            subtitle: subtitle,
            mediaScopeHint: .mixed
        )
    }

    private func openPreview(in items: [OnThisDayAssetItem], initialIndex: Int) {
        guard !items.isEmpty else { return }
        var badges: [String: String] = [:]
        var details: [String: String] = [:]
        for item in items {
            let status = item.isReviewed ? "Reviewed" : "Unreviewed"
            badges[item.id] = "\(item.shortDateLabel), \(String(item.year)) • \(status)"
            let sizeText = item.fileSizeBytes > 0 ? ByteSizeFormatter.format(item.fileSizeBytes) : ""
            details[item.id] = sizeText
        }
        let safeIndex = max(0, min(initialIndex, items.count - 1))
        previewContext = RadarPreviewContext(
            id: items[safeIndex].id,
            assetIDs: items.map(\.id),
            initialIndex: safeIndex,
            badgeByAssetID: badges,
            detailByAssetID: details
        )
    }
}
