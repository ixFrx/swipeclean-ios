import SwiftUI

/// Tab 3 (**Tools**): Clean, spacious hub for Power Utilities & Insights:
/// 1. Storage & Bloat Report (`StorageCommandCenterView`)
/// 2. Near-Duplicate Finder (`DuplicateFinderView`)
/// 3. Files Cleaner (`FilesCleanerView`)
struct ToolsHubView: View {
    let libraryStore: PhotoLibraryStore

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
        NavigationStack {
            ZStack {
                OLEDTheme.canvas.ignoresSafeArea()

                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 14) {
                        // Smart Clutter Radars (Review-First, Zero Auto-Delete)
                        HStack(alignment: .center) {
                            Text("SMART CLUTTER RADARS")
                                .font(.caption2.weight(.bold))
                                .tracking(0.8)
                                .foregroundStyle(.white.opacity(0.55))
                            Spacer()
                            Button {
                                HapticsManager.shared.buttonTap()
                                showProtectedSheet = true
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "lock.shield.fill")
                                        .font(.caption2.weight(.bold))
                                    Text("Protected Items (\(libraryStore.protectedAssetIDs.count))")
                                        .font(.caption2.weight(.bold).monospacedDigit())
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
                                title: "Study & LMS Clutter Radar",
                                subtitle: "Find Madrasati, Moodle, Blackboard, Arabic & English notes, slides, and study recordings grouped by similarity.",
                                badge: "Arabic & English OCR",
                                icon: "graduationcap.fill",
                                accent: OLEDTheme.emeraldAccent
                            )
                        }
                        .buttonStyle(CardPressStyle())

                        NavigationLink(value: AppRoute.staticVideoRadar) {
                            toolFeatureCard(
                                title: "Static-Background Video Radar",
                                subtitle: "Spot long music/lyric cover videos and static lecture recordings with instant 3-frame Start • Mid • End filmstrips.",
                                badge: "3-Frame Filmstrip",
                                icon: "film.stack.fill",
                                accent: OLEDTheme.violetAccent
                            )
                        }
                        .buttonStyle(CardPressStyle())

                        NavigationLink(value: AppRoute.junkPhotoRadar) {
                            toolFeatureCard(
                                title: "Junk & Utility Photo Radar",
                                subtitle: "Surface pitch-black pocket shots, heavily blurred photos, and clutter receipts/documents on-device.",
                                badge: "Blurry, Dark & Docs",
                                icon: "wand.and.stars.inverse",
                                accent: OLEDTheme.amberAccent
                            )
                        }
                        .buttonStyle(CardPressStyle())

                        Text("POWER UTILITIES")
                            .font(.caption2.weight(.bold))
                            .tracking(0.8)
                            .foregroundStyle(.white.opacity(0.55))
                            .padding(.horizontal, 4)
                            .padding(.top, 8)

                        NavigationLink(value: AppRoute.storageCommandCenter) {
                            toolFeatureCard(
                                title: "Storage & Bloat Report",
                                subtitle: storageReportSubtitle,
                                badge: totalEstimatedReclaimable > 50_000_000
                                    ? "~\(ByteSizeFormatter.formatGigabytes(totalEstimatedReclaimable)) waiting"
                                    : nil,
                                icon: "chart.xyaxis.line",
                                accent: OLEDTheme.emeraldAccent
                            )
                        }
                        .buttonStyle(CardPressStyle())

                        NavigationLink(value: AppRoute.similarShots) {
                            toolFeatureCard(
                                title: "Similar Shot Triage",
                                subtitle: "Group consecutive ±60s burst & similar shots with Best Shot ranking and synchronized pinch-to-zoom comparison.",
                                badge: "Sync Zoom Compare",
                                icon: "rectangle.split.2x2.fill",
                                accent: OLEDTheme.cyanAccent
                            )
                        }
                        .buttonStyle(CardPressStyle())

                        NavigationLink(value: AppRoute.duplicates) {
                            toolFeatureCard(
                                title: "Near-Duplicate Finder",
                                subtitle: "Find visually similar photos on-device with sharpest Best Shot badges. Nothing is auto-selected.",
                                badge: "On-Device",
                                icon: "sparkles.rectangle.stack.fill",
                                accent: OLEDTheme.cyanAccent
                            )
                        }
                        .buttonStyle(CardPressStyle())

                        NavigationLink(value: AppRoute.filesCleaner) {
                            toolFeatureCard(
                                title: "Files Cleaner",
                                subtitle: "Clean up large PDFs, ZIP archives, and Downloads folders from On My iPhone or iCloud Drive.",
                                badge: libraryStore.savedFolderBookmarks.isEmpty
                                    ? nil
                                    : "\(libraryStore.savedFolderBookmarks.count) saved",
                                icon: "folder.fill.badge.gearshape",
                                accent: OLEDTheme.amberAccent
                            )
                        }
                        .buttonStyle(CardPressStyle())

                        NavigationLink(value: AppRoute.editedOriginals) {
                            toolFeatureCard(
                                title: "Flatten Edited Originals",
                                subtitle: "Losslessly keep your edited photos & trimmed videos while shedding oversized unedited original bundles.",
                                badge: "Lossless",
                                icon: "square.stack.3d.down.right.fill",
                                accent: OLEDTheme.emeraldAccent
                            )
                        }
                        .buttonStyle(CardPressStyle())

                        NavigationLink(value: AppRoute.cacheCleaner) {
                            toolFeatureCard(
                                title: "APFS Cache Cleaner",
                                subtitle: "Inspect live purgeable system storage and safely trigger iOS CacheDelete with a strict 150 MB floor.",
                                badge: "Safe Multi-Pass",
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
            .navigationTitle("Tools")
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
                            Text("\(libraryStore.trashCount)")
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
                    .accessibilityLabel("Settings")
                }
            }
            .withAppRouteDestinations(libraryStore: libraryStore)
            .sheet(isPresented: $showTrashSheet) {
                TrashReviewSheet(libraryStore: libraryStore)
            }
            .sheet(isPresented: $showSettingsSheet) {
                SettingsView(libraryStore: libraryStore)
            }
            .sheet(isPresented: $showProtectedSheet) {
                ProtectedItemsSheet(libraryStore: libraryStore)
            }
        }
    }

    private var storageReportSubtitle: String {
        if libraryStore.totalIndexedLibraryBytes > 0 {
            return "Track your \(ByteSizeFormatter.formatGigabytes(libraryStore.totalIndexedLibraryBytes)) library footprint, savings by type, and biggest space-saving targets."
        }
        return "See verified space freed, category breakdowns, and your biggest space-saving opportunities."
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

                Image(systemName: "chevron.right")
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
