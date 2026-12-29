import SwiftUI

/// Interactive Smart Segregation Matrix embedded inside `UniversalBucketHubView`.
/// Slices any giant bucket into navigable sub-folders across Types & Quality, Size Tiers,
/// Year/Month, Duration, and Status — tapping any sub-folder pushes another `UniversalBucketHubView`!
struct SubFolderMatrixView: View {
    let parentBucket: MediaBucket
    let assetIDs: [String]
    let hasVideos: Bool
    let hasPhotos: Bool
    let libraryStore: PhotoLibraryStore

    @State private var selectedTab: BucketSegregationTab = .subTypesAndQuality
    @State private var subFolders: [SegregatedSubFolder] = []
    @State private var isComputing = true

    private var availableTabs: [BucketSegregationTab] {
        BucketSegregationTab.allCases.filter { tab in
            if tab == .duration && !hasVideos { return false }
            return true
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("SMART SEGREGATION")
                    .font(.caption2.weight(.bold))
                    .tracking(0.8)
                    .foregroundStyle(.white.opacity(0.48))
                Spacer()
                if !isComputing {
                    Text("\(subFolders.count) \(subFolders.count == 1 ? "folder" : "folders")")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.46))
                }
            }
            .padding(.horizontal, 4)

            // Horizontally scrollable pill tabs
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(availableTabs) { tab in
                        let isSelected = selectedTab == tab
                        Button {
                            HapticsManager.shared.buttonTap()
                            selectedTab = tab
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: tab.systemImage)
                                    .font(.caption2.weight(.bold))
                                Text(tab.title)
                                    .font(.caption.weight(.bold))
                            }
                            .foregroundStyle(isSelected ? .black : .white.opacity(0.82))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(
                                isSelected ? parentBucket.accentColor : OLEDTheme.cardSurface,
                                in: Capsule()
                            )
                            .overlay(
                                Capsule().strokeBorder(
                                    isSelected ? Color.clear : OLEDTheme.hairline,
                                    lineWidth: 0.8
                                )
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if isComputing {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small).tint(parentBucket.accentColor)
                    Text("Organizing sub-folders…")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.6))
                }
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 24)
            } else if subFolders.isEmpty {
                Text("No sub-folders for this view.")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.5))
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 20)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(subFolders.enumerated()), id: \.element.id) { idx, folder in
                        NavigationLink(value: AppRoute.bucket(folder.bucket)) {
                            subFolderRow(folder)
                        }
                        .buttonStyle(.plain)

                        if idx < subFolders.count - 1 {
                            Divider()
                                .background(Color.white.opacity(0.08))
                                .padding(.leading, 66)
                        }
                    }
                }
                .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(OLEDTheme.hairline, lineWidth: 1)
                )
            }
        }
        .task(id: "\(selectedTab.rawValue)|\(assetIDs.count)|\(libraryStore.indexRevision)|\(libraryStore.libraryChangeRevision)") {
            await recomputeSubFolders()
        }
    }

    private func subFolderRow(_ folder: SegregatedSubFolder) -> some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(folder.bucket.accentColor.opacity(0.18))
                    .frame(width: 40, height: 40)
                Image(systemName: folder.bucket.icon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(folder.bucket.accentColor)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(folder.bucket.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)

                HStack(spacing: 6) {
                    Text("\(folder.itemCount.formatted()) items")
                        .font(.caption.monospacedDigit().weight(.medium))
                        .foregroundStyle(.white.opacity(0.62))

                    if folder.totalBytes > 0 {
                        Text("•")
                            .foregroundStyle(.white.opacity(0.28))
                        Text(ByteSizeFormatter.format(folder.totalBytes))
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.white.opacity(0.84))
                    }

                    if folder.estimatedReclaimableBytes >= 2_000_000 {
                        Text("•")
                            .foregroundStyle(.white.opacity(0.28))
                        Text("~\(ByteSizeFormatter.format(folder.estimatedReclaimableBytes)) save")
                            .font(.caption2.monospacedDigit().weight(.bold))
                            .foregroundStyle(OLEDTheme.emeraldAccent)
                    }
                }
                .lineLimit(1)
            }

            Spacer(minLength: 6)

            if let coverID = folder.coverAssetID {
                SniperMiniThumbnail(assetID: coverID, side: 36, cornerRadius: 8)
            }

            Image(systemName: "chevron.right")
                .font(.caption.weight(.bold))
                .foregroundStyle(.white.opacity(0.30))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .contentShape(Rectangle())
    }

    private func recomputeSubFolders() async {
        isComputing = true
        let results = await BucketSegregator.segregate(
            parentBucket: parentBucket,
            assetIDs: assetIDs,
            tab: selectedTab,
            metadataByID: libraryStore.allMetadataSnapshot(),
            reviewedIDs: libraryStore.reviewedIDs(for: parentBucket),
            compressedOutputIDs: libraryStore.compressedOutputIDsSnapshot(),
            hasVideos: hasVideos,
            hasPhotos: hasPhotos
        )
        guard !Task.isCancelled else { return }
        subFolders = results
        isComputing = false
    }
}
