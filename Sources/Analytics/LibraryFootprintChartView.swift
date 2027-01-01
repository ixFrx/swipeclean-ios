import SwiftUI

/// Native SwiftUI OLED sparkline/bar chart displaying real daily indexed library footprint snapshots
/// compared against the first v5 snapshot OR an optional user-entered Pre-SwipeClean Baseline (e.g., 160 GB).
struct LibraryFootprintChartView: View {
    let snapshots: [LibraryFootprintSnapshot]
    let currentIndexedBytes: Int64
    let manualBaselineBytes: Int64?
    let onEditBaseline: () -> Void

    @EnvironmentObject private var languageManager: AppLanguageManager

    private var comparisonBaselineBytes: Int64? {
        if let manualBaselineBytes, manualBaselineBytes > 0 { return manualBaselineBytes }
        return snapshots.first?.totalIndexedBytes
    }

    private var footprintDeltaBytes: Int64? {
        guard let base = comparisonBaselineBytes, currentIndexedBytes > 0 else { return nil }
        return base - currentIndexedBytes
    }

    var body: some View {
        let _ = languageManager.language
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.t("Library Size Over Time"))
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white.opacity(0.65))

                    Text(currentIndexedBytes > 0 ? ByteSizeFormatter.formatGigabytes(currentIndexedBytes) : L10n.pick("Measuring…", ar: "جارٍ القياس…"))
                        .font(.title2.weight(.heavy).monospacedDigit())
                        .foregroundStyle(.white)

                    if let delta = footprintDeltaBytes, let base = comparisonBaselineBytes {
                        let baseLabelEn = manualBaselineBytes != nil ? "starting size" : "first snapshot"
                        let baseLabelAr = manualBaselineBytes != nil ? "الحجم الابتدائي" : "أول قياس"
                        if delta > 0 {
                            Text(L10n.pick(
                                "Down \(ByteSizeFormatter.formatGigabytes(delta)) from \(ByteSizeFormatter.formatGigabytes(base)) \(baseLabelEn)",
                                ar: "انخفضت بمقدار \(ByteSizeFormatter.formatGigabytes(delta)) عن \(ByteSizeFormatter.formatGigabytes(base)) (\(baseLabelAr))"
                            ))
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .foregroundStyle(OLEDTheme.emeraldAccent)
                        } else if delta < 0 {
                            Text(L10n.pick(
                                "Up \(ByteSizeFormatter.formatGigabytes(-delta)) from \(ByteSizeFormatter.formatGigabytes(base)) \(baseLabelEn)",
                                ar: "زادت بمقدار \(ByteSizeFormatter.formatGigabytes(-delta)) عن \(ByteSizeFormatter.formatGigabytes(base)) (\(baseLabelAr))"
                            ))
                                .font(.caption.weight(.medium).monospacedDigit())
                                .foregroundStyle(.white.opacity(0.60))
                        } else {
                            Text(L10n.pick(
                                "Matches \(ByteSizeFormatter.formatGigabytes(base)) \(baseLabelEn)",
                                ar: "مطابقة لـ \(ByteSizeFormatter.formatGigabytes(base)) (\(baseLabelAr))"
                            ))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.white.opacity(0.56))
                        }
                    }
                }

                Spacer(minLength: 8)

                Button {
                    HapticsManager.shared.buttonTap()
                    onEditBaseline()
                } label: {
                    Label(
                        manualBaselineBytes != nil
                            ? L10n.pick("Edit Baseline", ar: "تعديل البداية")
                            : L10n.pick("Set Baseline", ar: "تحديد البداية"),
                        systemImage: "flag.fill"
                    )
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(OLEDTheme.cyanAccent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(OLEDTheme.cyanAccent.opacity(0.15), in: Capsule())
                }
                .buttonStyle(.plain)
            }

            if !snapshots.isEmpty {
                let recent = Array(snapshots.suffix(14))
                let maxVal = max(
                    recent.map(\.totalIndexedBytes).max() ?? 1,
                    manualBaselineBytes ?? 0,
                    1
                )

                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .bottom, spacing: 6) {
                        ForEach(recent) { snap in
                            let ratio = max(0.08, Double(snap.totalIndexedBytes) / Double(maxVal))
                            VStack(spacing: 4) {
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(
                                        LinearGradient(
                                            colors: [OLEDTheme.cyanAccent, OLEDTheme.violetAccent.opacity(0.75)],
                                            startPoint: .top,
                                            endPoint: .bottom
                                        )
                                    )
                                    .frame(height: max(8, 72 * ratio))

                                Text(L10n.formatShortMonthDay(snap.date))
                                    .font(.system(size: 8.5, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.45))
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity)
                        }
                    }
                    .frame(height: 92, alignment: .bottom)
                }
                .environment(\.layoutDirection, .leftToRight)
            } else {
                Text(L10n.pick(
                    "Daily ground-truth snapshots are captured automatically each time SwipeClean finishes indexing your library.",
                    ar: "يتم تسجيل حجم مكتبتك تلقائياً كل يوم عند اكتمال الفهرسة لتتبع التوفير مع الوقت."
                ))
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.52))
            }
        }
        .padding(16)
        .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))
    }
}
