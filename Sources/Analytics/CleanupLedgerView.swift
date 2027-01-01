import SwiftUI

/// Chronological scrollable log of every completed Wave, Batch Shrink, Single Shrink, and Trash Flush.
struct CleanupLedgerView: View {
    let entries: [CleanupLedgerEntry]
    @EnvironmentObject private var languageManager: AppLanguageManager

    var body: some View {
        let _ = languageManager.language
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L10n.pick("Cleanup History", ar: "سجل التنظيف"))
                    .font(.headline.weight(.bold))
                    .foregroundStyle(.white)
                Spacer()
                Text(L10n.countSessions(entries.count))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.46))
            }
            .padding(.horizontal, 2)

            if entries.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.title3)
                        .foregroundStyle(.white.opacity(0.35))
                    Text(L10n.pick("No Cleanup Sessions Yet", ar: "لا توجد عمليات تنظيف بعد"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.75))
                    Text(L10n.pick(
                        "Every completed shrink batch and trash deletion will show exact before and after savings here.",
                        ar: "ستظهر هنا كل عملية ضغط أو حذف مع المقارنة الدقيقة قبل وبعد."
                    ))
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.48))
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(22)
                .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(entries.prefix(50).enumerated()), id: \.element.id) { idx, entry in
                        ledgerRow(entry)
                        if idx < min(entries.count, 50) - 1 {
                            Divider()
                                .background(Color.white.opacity(0.08))
                                .padding(.leading, 56)
                        }
                    }
                }
                .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))
            }
        }
    }

    private func ledgerRow(_ entry: CleanupLedgerEntry) -> some View {
        let accent = Color(hex: entry.category.accentHex)
        return HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(accent.opacity(0.18))
                    .frame(width: 34, height: 34)
                Image(systemName: entry.kind == .shrink ? "sparkles" : "trash.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(accent)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.localizeBucketTitle(entry.title))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)

                HStack(spacing: 5) {
                    Text(L10n.countItems(entry.itemCount))
                    Text("•")
                    if entry.kind == .shrink && entry.afterBytes > 0 {
                        Text(L10n.sizeArrow(before: entry.beforeBytes, after: entry.afterBytes))
                    } else {
                        Text(L10n.t("Deleted"))
                    }
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.white.opacity(0.55))
                .lineLimit(1)
            }

            Spacer(minLength: 6)

            VStack(alignment: .trailing, spacing: 2) {
                Text(L10n.ltr("+\(ByteSizeFormatter.format(entry.netSavedBytes))"))
                    .font(.caption.weight(.bold).monospacedDigit())
                    .foregroundStyle(OLEDTheme.emeraldAccent)
                Text(L10n.formatDate(entry.date, dateStyle: .medium, timeStyle: .short))
                    .font(.system(size: 9.5))
                    .foregroundStyle(.white.opacity(0.42))
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 10)
    }
}
