import SwiftUI

/// Dark-mode dashboard tile displaying live count, reviewed progress, and completion bar for a section.
struct SectionCardView: View {
    let section: MediaSection
    let totalCount: Int
    let reviewedCount: Int

    private var progress: Double {
        guard totalCount > 0 else { return 0 }
        return min(1.0, Double(reviewedCount) / Double(totalCount))
    }

    private var remainingCount: Int {
        max(0, totalCount - reviewedCount)
    }

    private var isComplete: Bool {
        totalCount > 0 && reviewedCount >= totalCount
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(section.accentColor.opacity(0.16))
                        .frame(width: 42, height: 42)
                    Image(systemName: section.systemImage)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(section.accentColor)
                }

                Spacer()

                if isComplete {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.subheadline)
                        .foregroundStyle(Color(red: 0.20, green: 0.86, blue: 0.48))
                } else {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white.opacity(0.32))
                        .padding(.top, 4)
                }
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(section.title)
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)

                Text(section.subtitle)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.54))
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(totalCount.formatted())
                        .font(.system(.title2, design: .rounded).weight(.bold).monospacedDigit())
                        .foregroundStyle(.white)
                    Text(totalCount == 1 ? "item" : "items")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.5))
                }

                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.white.opacity(0.1))
                        Capsule()
                            .fill(isComplete ? Color(red: 0.20, green: 0.86, blue: 0.48) : section.accentColor)
                            .frame(width: max(0, geo.size.width * progress))
                    }
                }
                .frame(height: 4)

                HStack {
                    Text("\(reviewedCount.formatted()) reviewed")
                        .font(.caption2.monospacedDigit().weight(.medium))
                        .foregroundStyle(.white.opacity(0.64))
                    Spacer()
                    if totalCount > 0 {
                        Text(isComplete ? "Done" : "\(remainingCount.formatted()) left")
                            .font(.caption2.monospacedDigit().weight(.medium))
                            .foregroundStyle(isComplete ? Color(red: 0.20, green: 0.86, blue: 0.48) : .white.opacity(0.42))
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 176, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(Color(red: 0.085, green: 0.085, blue: 0.098))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Color.white.opacity(0.085), lineWidth: 1)
        )
    }
}
