import SwiftUI

/// Tab 3 (**Tools**): Clean, spacious hub for Power Utilities & Insights:
/// 1. Storage & Bloat Report (`StorageCommandCenterView`)
/// 2. Near-Duplicate Finder (`DuplicateFinderView`)
/// 3. Files Cleaner (`FilesCleanerView`)
struct ToolsHubView: View {
    let libraryStore: PhotoLibraryStore

    @EnvironmentObject private var languageManager: AppLanguageManager
    @State private var showTrashSheet = false
    @State private var showSettingsSheet = false
    @State private var showProtectedSheet = false

    private var totalEstimatedReclaimable: Int64 {
        let vid = libraryStore.reclaimableBytes(for: .videos)
        let pho = libraryStore.reclaimableBytes(for: .photos)
        let shot = libraryStore.reclaimableBytes(for: .screenshots)
        return vid + pho + shot
    }

    var body: some View {
        let _ = languageManager.language
        NavigationStack {
            ZStack {
                OLEDTheme.canvas.ignoresSafeArea()

                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 14) {
                        // Smart Clutter Radars (Review-First, Zero Auto-Delete)
                        HStack(alignment: .center) {
                            Text(L10n.pick("SMART CLUTTER RADARS", ar: "الرادارات الذكية"))
                                .font(.caption2.weight(.bold))
                                .tracking(L10n.isArabic ? 0 : 0.8)
                                .foregroundStyle(.white.opacity(0.55))
                            Spacer()
                            Button {
                                HapticsManager.shared.buttonTap()
                                showProtectedSheet = true
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "lock.shield.fill")
                                        .font(.caption2.weight(.bold))
                                    Text(L10n.pick(
                                        "Protected Items (\(L10n.num(libraryStore.protectedAssetIDs.count)))",
                                        ar: "محمي (\(L10n.num(libraryStore.protectedAssetIDs.count)))"
                                    ))
                                        .font(.caption2.weight(.bold).monospacedDigit())
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.8)
                                }
                                .foregroundStyle(OLEDTheme.emeraldAccent)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(OLEDTheme.emeraldAccent.opacity(0.14), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 4)

                        NavigationLink(value: AppRoute.studyClutterRadar) {
                            toolFeatureCard(
                                title: L10n.t("Study & LMS Clutter Radar"),
                                subtitle: L10n.pick(
                                    "Find Madrasati, Moodle, Blackboard, Arabic & English notes, slides, and study recordings grouped by similarity.",
                                    ar: "رصد لقطات مدرستي ومودل وبلاكبورد والملخصات والشرائح وتسجيلات الدروس مجمّعة تلقائياً."
                                ),
                                badge: L10n.pick("Arabic & English OCR", ar: "قراءة نص عربي وإنجليزي"),
                                icon: "graduationcap.fill",
                                accent: OLEDTheme.emeraldAccent
                            )
                        }
                        .buttonStyle(CardPressStyle())

                        NavigationLink(value: AppRoute.staticVideoRadar) {
                            toolFeatureCard(
                                title: L10n.t("Static-Background Video Radar"),
                                subtitle: L10n.pick(
                                    "Spot long music/lyric cover videos and static lecture recordings with instant 3-frame Start • Mid • End filmstrips.",
                                    ar: "اكتشف فيديوهات الخلفية الثابتة والمحاضرات الطويلة مع معاينة فورية لـ 3 لقطات (بداية • منتصف • نهاية)."
                                ),
                                badge: L10n.pick("3-Frame Filmstrip", ar: "معاينة 3 لقطات"),
                                icon: "film.stack.fill",
                                accent: OLEDTheme.violetAccent
                            )
                        }
                        .buttonStyle(CardPressStyle())

                        NavigationLink(value: AppRoute.junkPhotoRadar) {
                            toolFeatureCard(
                                title: L10n.t("Junk & Utility Radar"),
                                subtitle: L10n.pick(
                                    "Surface pitch-black pocket shots, heavily blurred photos, and clutter receipts/documents on-device.",
                                    ar: "رصد الصور المشوشة والمظلمة ولقطات الجيب والإيصالات والمستندات المؤقتة على جهازك فقط."
                                ),
                                badge: L10n.pick("Blurry, Dark & Docs", ar: "مشوشة، مظلمة وإيصالات"),
                                icon: "wand.and.stars.inverse",
                                accent: OLEDTheme.amberAccent
                            )
                        }
                        .buttonStyle(CardPressStyle())

                        Text(L10n.pick("POWER UTILITIES", ar: "أدوات التخزين والتنظيف"))
                            .font(.caption2.weight(.bold))
                            .tracking(L10n.isArabic ? 0 : 0.8)
                            .foregroundStyle(.white.opacity(0.55))
                            .padding(.horizontal, 4)
                            .padding(.top, 8)

                        NavigationLink(value: AppRoute.storageCommandCenter) {
                            toolFeatureCard(
                                title: L10n.pick("Storage & Bloat Report", ar: "تقرير التخزين والمساحة"),
                                subtitle: storageReportSubtitle,
                                badge: totalEstimatedReclaimable > 50_000_000
                                    ? L10n.pick(
                                        "~\(ByteSizeFormatter.formatGigabytes(totalEstimatedReclaimable)) waiting",
                                        ar: "~\(ByteSizeFormatter.formatGigabytes(totalEstimatedReclaimable)) قابلة للتوفير"
                                    )
                                    : nil,
                                icon: "chart.xyaxis.line",
                                accent: OLEDTheme.emeraldAccent
                            )
                        }
                        .buttonStyle(CardPressStyle())

                        NavigationLink(value: AppRoute.similarShots) {
                            toolFeatureCard(
                                title: L10n.t("Similar Shots"),
                                subtitle: L10n.pick(
                                    "Group consecutive ±60s burst & similar shots with Best Shot ranking and synchronized pinch-to-zoom comparison.",
                                    ar: "تجميع الصور المتشابهة المتتالية مع ترشيح أفضل لقطة ومقارنة بالتكبير المتزامن."
                                ),
                                badge: L10n.t("Sync Zoom Compare"),
                                icon: "rectangle.split.2x2.fill",
                                accent: OLEDTheme.cyanAccent
                            )
                        }
                        .buttonStyle(CardPressStyle())

                        NavigationLink(value: AppRoute.duplicates) {
                            toolFeatureCard(
                                title: L10n.t("Duplicates"),
                                subtitle: L10n.pick(
                                    "Find visually similar photos on-device with sharpest Best Shot badges. Nothing is auto-selected.",
                                    ar: "العثور على الصور المكررة على جهازك مع تمييز أوضح لقطة، دون حذف أي شيء تلقائياً."
                                ),
                                badge: L10n.t("100% On-Device"),
                                icon: "sparkles.rectangle.stack.fill",
                                accent: OLEDTheme.cyanAccent
                            )
                        }
                        .buttonStyle(CardPressStyle())

                        NavigationLink(value: AppRoute.filesCleaner) {
                            toolFeatureCard(
                                title: L10n.t("Files Cleaner"),
                                subtitle: L10n.pick(
                                    "Clean up large PDFs, ZIP archives, and Downloads folders from On My iPhone or iCloud Drive.",
                                    ar: "تنظيف ملفات PDF و ZIP ومجلدات التنزيلات من جهازك أو iCloud Drive بسهولة."
                                ),
                                badge: libraryStore.savedFolderBookmarks.isEmpty
                                    ? nil
                                    : L10n.pick(
                                        "\(L10n.num(libraryStore.savedFolderBookmarks.count)) saved",
                                        ar: "\(L10n.countFolders(libraryStore.savedFolderBookmarks.count))"
                                    ),
                                icon: "folder.fill.badge.gearshape",
                                accent: OLEDTheme.amberAccent
                            )
                        }
                        .buttonStyle(CardPressStyle())

                        NavigationLink(value: AppRoute.editedOriginals) {
                            toolFeatureCard(
                                title: L10n.t("Flatten Edited Originals"),
                                subtitle: L10n.pick(
                                    "Losslessly keep your edited photos & trimmed videos while shedding oversized unedited original bundles.",
                                    ar: "احتفظ بنسختك المعدّلة أو المقصوصة مع استعادة المساحة المخفية من النسخة الأصلية قبل التعديل."
                                ),
                                badge: L10n.pick("Lossless", ar: "بدون فقدان التعديل"),
                                icon: "square.stack.3d.down.right.fill",
                                accent: OLEDTheme.emeraldAccent
                            )
                        }
                        .buttonStyle(CardPressStyle())

                        NavigationLink(value: AppRoute.cacheCleaner) {
                            toolFeatureCard(
                                title: L10n.t("Cache Cleaner"),
                                subtitle: L10n.pick(
                                    "Inspect live purgeable system storage and safely trigger iOS CacheDelete with a strict 150 MB floor.",
                                    ar: "فحص الكاش المؤقت القابل للتنظيف ومسح الملفات المؤقتة بأمان تام دون المساس بصورك."
                                ),
                                badge: L10n.pick("Safe Multi-Pass", ar: "تنظيف آمن متعدد المراحل"),
                                icon: "internaldrive.fill",
                                accent: OLEDTheme.violetAccent
                            )
                        }
                        .buttonStyle(CardPressStyle())
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    .padding(.bottom, 32)
                }
            }
            .navigationTitle(L10n.t("Tools"))
            .navigationBarTitleDisplayMode(.large)
            .toolbarBackground(Color.black, for: .navigationBar)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        HapticsManager.shared.buttonTap()
                        showTrashSheet = true
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "trash.fill")
                                .font(.caption2.weight(.bold))
                            Text(L10n.num(libraryStore.trashCount))
                                .font(.caption.weight(.bold).monospacedDigit())
                        }
                        .foregroundStyle(libraryStore.trashCount > 0 ? .white : .white.opacity(0.65))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            libraryStore.trashCount > 0 ? OLEDTheme.coralAccent : OLEDTheme.elevatedSurface,
                            in: Capsule()
                        )
                    }
                    .buttonStyle(.plain)

                    Button {
                        HapticsManager.shared.buttonTap()
                        showSettingsSheet = true
                    } label: {
                        Image(systemName: "gearshape.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.85))
                    }
                    .accessibilityLabel(L10n.t("Settings"))
                }
            }
            .withAppRouteDestinations(libraryStore: libraryStore)
            .sheet(isPresented: $showTrashSheet) {
                TrashReviewSheet(libraryStore: libraryStore)
                    .applyAppLanguage()
            }
            .sheet(isPresented: $showSettingsSheet) {
                SettingsView(libraryStore: libraryStore)
                    .applyAppLanguage()
            }
            .sheet(isPresented: $showProtectedSheet) {
                ProtectedItemsSheet(libraryStore: libraryStore)
                    .applyAppLanguage()
            }
        }
    }

    private var storageReportSubtitle: String {
        if libraryStore.totalIndexedLibraryBytes > 0 {
            return L10n.pick(
                "Track your \(ByteSizeFormatter.formatGigabytes(libraryStore.totalIndexedLibraryBytes)) library footprint, savings by type, and biggest space-saving targets.",
                ar: "تتبّع حجم مكتبتك (\(ByteSizeFormatter.formatGigabytes(libraryStore.totalIndexedLibraryBytes)))، والتوفير حسب النوع، وأكبر فرص تحرير المساحة."
            )
        }
        return L10n.pick(
            "See verified space freed, category breakdowns, and your biggest space-saving opportunities.",
            ar: "شاهد المساحة المُوفَّرة فعلياً وتفاصيل كل فئة وأكبر فرص التوفير."
        )
    }

    private func toolFeatureCard(
        title: String,
        subtitle: String,
        badge: String?,
        icon: String,
        accent: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill(accent.opacity(0.18))
                        .frame(width: 46, height: 46)
                    Image(systemName: icon)
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(accent)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.white)
                    if let badge {
                        Text(badge)
                            .font(.caption2.weight(.bold).monospacedDigit())
                            .foregroundStyle(accent)
                    }
                }

                Spacer(minLength: 6)

                Image(systemName: "chevron.forward")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white.opacity(0.32))
            }

            Text(subtitle)
                .font(.caption)
                .foregroundStyle(.white.opacity(0.62))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(OLEDTheme.hairline, lineWidth: 1)
        )
    }
}
