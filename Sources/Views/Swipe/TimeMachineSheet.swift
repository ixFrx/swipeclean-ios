import SwiftUI

/// Interactive Time-Machine Jump Scrubber with smart chips and an expandable Year → Month visual grid.
struct TimeMachineSheet: View {
    let source: SwipeDeckSource
    let noGPSFilter: NoGPSFilterMode
    let currentFilter: TimeFilter
    let libraryStore: PhotoLibraryStore
    let onSelectFilter: (TimeFilter) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var index: TimeMachineIndex?
    @State private var expandedYears: Set<Int> = []
    @State private var isLoading = true

    private let monthColumns = [
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10)
    ]

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                if isLoading && index == nil {
                    VStack(spacing: 14) {
                        ProgressView().tint(.white)
                        Text("Indexing \(source.title) timeline…")
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.65))
                    }
                } else if let index {
                    ScrollView(showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 22) {
                            smartChipsSection(index: index)
                            yearsSection(index: index)
                        }
                        .padding(18)
                    }
                }
            }
            .navigationTitle("Time Jump")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Color.black, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if currentFilter.isActive {
                        Button("Reset") {
                            choose(.allTime)
                        }
                        .foregroundStyle(source.accentColor)
                    }
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") {
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .foregroundStyle(.white)
                }
            }
        }
        .preferredColorScheme(.dark)
        .task {
            let built = await libraryStore.buildTimeMachineIndex(for: source, noGPSFilter: noGPSFilter)
            index = built
            if let firstYear = built.years.first?.year {
                expandedYears.insert(firstYear)
            }
            switch currentFilter {
            case .year(let y), .yearMonth(let y, _):
                expandedYears.insert(y)
            default:
                break
            }
            isLoading = false
        }
    }

    // MARK: - Smart Chips

    private func smartChipsSection(index: TimeMachineIndex) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Quick Jumps")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.white.opacity(0.58))

            LazyVGrid(
                columns: [
                    GridItem(.flexible(), spacing: 10),
                    GridItem(.flexible(), spacing: 10)
                ],
                spacing: 10
            ) {
                smartChip(
                    filter: .allTime,
                    title: "All Time",
                    subtitle: "\(index.allTimeCount.formatted()) items",
                    icon: "infinity"
                )
                smartChip(
                    filter: .thisMonth,
                    title: "This Month",
                    subtitle: "\(index.thisMonthCount.formatted()) items",
                    icon: "calendar"
                )
                smartChip(
                    filter: .onThisDay,
                    title: "On This Day",
                    subtitle: "\(index.onThisDayCount.formatted()) memories",
                    icon: "sparkles"
                )
                smartChip(
                    filter: .throwback,
                    title: "Throwback (3+ yrs)",
                    subtitle: "\(index.throwbackCount.formatted()) items",
                    icon: "clock.arrow.circlepath"
                )
            }
        }
    }

    private func smartChip(
        filter: TimeFilter,
        title: String,
        subtitle: String,
        icon: String
    ) -> some View {
        let isSelected = (currentFilter == filter)
        return Button {
            choose(filter)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(isSelected ? .black : source.accentColor)
                    .frame(width: 30, height: 30)
                    .background(
                        isSelected ? Color.white : source.accentColor.opacity(0.16),
                        in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                    )

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.58))
                        .lineLimit(1)
                }

                Spacer(minLength: 0)
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(
                        isSelected
                            ? source.accentColor.opacity(0.24)
                            : Color(red: 0.09, green: 0.09, blue: 0.11)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(
                        isSelected ? source.accentColor : Color.white.opacity(0.08),
                        lineWidth: isSelected ? 1.5 : 1
                    )
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Year → Month Expandable Grid

    private func yearsSection(index: TimeMachineIndex) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Jump by Year & Month")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.white.opacity(0.58))

            if index.years.isEmpty {
                Text("No dated items found in \(source.title).")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.5))
                    .padding(.vertical, 16)
            } else {
                ForEach(index.years) { yearStats in
                    yearCard(yearStats)
                }
            }
        }
    }

    private func yearCard(_ yearStats: TimeMachineYearStats) -> some View {
        let isExpanded = expandedYears.contains(yearStats.year)
        let isYearSelected = (currentFilter == .year(yearStats.year))

        return VStack(spacing: 12) {
            HStack(spacing: 10) {
                Button {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                        if isExpanded {
                            expandedYears.remove(yearStats.year)
                        } else {
                            expandedYears.insert(yearStats.year)
                        }
                    }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white.opacity(0.5))
                            .frame(width: 14)

                        Text("\(yearStats.year)")
                            .font(.system(.title3, design: .rounded).weight(.bold).monospacedDigit())
                            .foregroundStyle(.white)

                        Text("\(yearStats.totalCount.formatted())")
                            .font(.caption.monospacedDigit().weight(.medium))
                            .foregroundStyle(.white.opacity(0.55))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.white.opacity(0.08), in: Capsule())

                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button {
                    choose(.year(yearStats.year))
                } label: {
                    Text(isYearSelected ? "Selected" : "All \(yearStats.year)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(isYearSelected ? .black : .white)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(
                            isYearSelected ? source.accentColor : Color.white.opacity(0.12),
                            in: Capsule()
                        )
                }
                .buttonStyle(.plain)
            }

            // Year progress strip
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.09))
                    Capsule()
                        .fill(yearStats.progress >= 1 ? Color(red: 0.20, green: 0.86, blue: 0.48) : source.accentColor)
                        .frame(width: max(0, geo.size.width * yearStats.progress))
                }
            }
            .frame(height: 3.5)

            if isExpanded {
                LazyVGrid(columns: monthColumns, spacing: 10) {
                    ForEach(yearStats.months) { monthStats in
                        monthTile(monthStats)
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(14)
        .background(Color(red: 0.085, green: 0.085, blue: 0.098), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(
                    isYearSelected ? source.accentColor.opacity(0.75) : Color.white.opacity(0.08),
                    lineWidth: 1
                )
        )
    }

    private func monthTile(_ monthStats: TimeMachineMonthStats) -> some View {
        let targetFilter = TimeFilter.yearMonth(year: monthStats.year, month: monthStats.month)
        let isSelected = (currentFilter == targetFilter)
        let isDone = monthStats.totalCount > 0 && monthStats.reviewedCount >= monthStats.totalCount

        return Button {
            choose(targetFilter)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(TimeFilter.shortMonthName(monthStats.month))
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                    Spacer()
                    if isDone {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.caption2)
                            .foregroundStyle(Color(red: 0.20, green: 0.86, blue: 0.48))
                    }
                }

                Text("\(monthStats.totalCount.formatted())")
                    .font(.caption.monospacedDigit().weight(.medium))
                    .foregroundStyle(.white.opacity(0.62))

                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.10))
                        Capsule()
                            .fill(isDone ? Color(red: 0.20, green: 0.86, blue: 0.48) : source.accentColor)
                            .frame(width: max(0, geo.size.width * monthStats.progress))
                    }
                }
                .frame(height: 3)
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(
                        isSelected
                            ? source.accentColor.opacity(0.24)
                            : Color(red: 0.13, green: 0.13, blue: 0.15)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(
                        isSelected ? source.accentColor : Color.white.opacity(0.07),
                        lineWidth: isSelected ? 1.5 : 0.75
                    )
            )
        }
        .buttonStyle(.plain)
    }

    private func choose(_ filter: TimeFilter) {
        onSelectFilter(filter)
        dismiss()
    }
}
