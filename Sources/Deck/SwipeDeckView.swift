import AVFoundation
import AVKit
import Observation
import Photos
import SwiftUI

/// Full-screen 120Hz OLED Swipe Deck working identically on ANY `MediaBucket`!
/// Keeps fixed Shuffle lock, persistent sticky unmuted video audio, prominent Shrink / Trim+Shrink pills,
/// `(i)` Media X-Ray Inspector on every card, Time-Machine scrubber, Undo, and quick jumps to
/// Divide & Conquer Waves or Browse Grid.
@MainActor
struct SwipeDeckView: View {
    let bucket: MediaBucket
    let libraryStore: PhotoLibraryStore

    @Environment(\.dismiss) private var dismiss

    @State private var viewModel: SwipeDeckViewModel
    @State private var programmaticDecision: SwipeDecision?
    @State private var showTrashSheet = false
    @State private var showTimeMachineSheet = false
    @State private var showResetConfirmation = false
    @State private var showLimitedPicker = false
    @State private var videoAssetToCompress: PHAsset?
    @State private var photoAssetToCompress: PHAsset?
    @State private var assetForXRay: PHAsset?
    @State private var activePhotoIsRAW: Bool = false
    @State private var activePhotoByteSize: Int64 = 0

    init(bucket: MediaBucket, libraryStore: PhotoLibraryStore) {
        self.bucket = bucket
        self.libraryStore = libraryStore
        _viewModel = State(initialValue: SwipeDeckViewModel(bucket: bucket, libraryStore: libraryStore))
    }

    private var activeVideoAsset: PHAsset? {
        guard let asset = viewModel.activeAsset, asset.mediaType == .video else { return nil }
        return asset
    }

    private var activePhotoAsset: PHAsset? {
        guard let asset = viewModel.activeAsset, asset.mediaType == .image else { return nil }
        return asset
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 0) {
                topBar
                progressStrip

                if viewModel.isRunningBackgroundIndexScan {
                    backgroundScanBanner
                        .padding(.horizontal, 12)
                        .padding(.top, 10)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }

                deckArea
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.horizontal, 10)
                    .padding(.top, 10)
                    .padding(.bottom, 10)

                if let videoAsset = activeVideoAsset {
                    prominentVideoShrinkButton(for: videoAsset)
                        .padding(.horizontal, 18)
                        .padding(.bottom, 10)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                } else if let photoAsset = activePhotoAsset {
                    prominentPhotoShrinkButton(for: photoAsset)
                        .padding(.horizontal, 18)
                        .padding(.bottom, 10)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }

                bottomActionBar
                    .padding(.horizontal, 16)
                    .padding(.bottom, 14)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: viewModel.isRunningBackgroundIndexScan)
        .animation(.spring(response: 0.26, dampingFraction: 0.84), value: viewModel.activeAsset?.localIdentifier)
        .toolbar(.hidden, for: .navigationBar)
        .onAppear { viewModel.loadIfNeeded() }
        .task(id: viewModel.activeAsset?.localIdentifier) { await refreshActivePhotoBadge() }
        .onChange(of: libraryStore.libraryChangeRevision) { _, _ in viewModel.syncWithLibraryRevisionIfNeeded() }
        .onDisappear { viewModel.cleanupCaching() }
        .sheet(isPresented: $showTrashSheet) {
            TrashReviewSheet(libraryStore: libraryStore)
        }
        .sheet(isPresented: $showTimeMachineSheet) {
            DeckTimeMachineSheet(
                bucket: bucket,
                currentFilter: viewModel.timeFilter,
                libraryStore: libraryStore
            ) { selected in
                viewModel.setTimeFilter(selected)
            }
        }
        .sheet(
            isPresented: Binding(
                get: { assetForXRay != nil },
                set: { if !$0 { assetForXRay = nil } }
            )
        ) {
            if let asset = assetForXRay {
                MediaXRayInspectorView(
                    asset: asset,
                    libraryStore: libraryStore,
                    onShrinkNow: {
                        if asset.mediaType == .video {
                            videoAssetToCompress = asset
                        } else {
                            photoAssetToCompress = asset
                        }
                    },
                    onAddToTrash: {
                        if viewModel.activeAsset?.localIdentifier == asset.localIdentifier {
                            viewModel.commitSwipe(.trash)
                        } else {
                            libraryStore.queueAssetsForTrash([asset.localIdentifier])
                        }
                    }
                )
            }
        }
        .sheet(
            isPresented: Binding(
                get: { videoAssetToCompress != nil },
                set: { if !$0 { videoAssetToCompress = nil } }
            )
        ) {
            if let videoAsset = videoAssetToCompress {
                VideoCompressSheet(
                    asset: videoAsset,
                    libraryStore: libraryStore,
                    targetAlbumID: bucket.albumIdentifier
                ) {
                    if viewModel.activeAsset?.localIdentifier == videoAsset.localIdentifier {
                        viewModel.commitSwipe(.trash)
                    }
                }
            }
        }
        .sheet(
            isPresented: Binding(
                get: { photoAssetToCompress != nil },
                set: { if !$0 { photoAssetToCompress = nil } }
            )
        ) {
            if let photoAsset = photoAssetToCompress {
                PhotoCompressSheet(
                    asset: photoAsset,
                    libraryStore: libraryStore,
                    targetAlbumID: bucket.albumIdentifier
                ) {
                    if viewModel.activeAsset?.localIdentifier == photoAsset.localIdentifier {
                        viewModel.commitSwipe(.trash)
                    }
                }
            }
        }
        .limitedLibraryPicker(isPresented: $showLimitedPicker)
        .confirmationDialog(
            "Reset \(bucket.title) Progress?",
            isPresented: $showResetConfirmation,
            titleVisibility: .visible
        ) {
            Button("Reset Progress", role: .destructive) { viewModel.resetSectionProgress() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Reviewed items in \(bucket.title) will reappear for swiping. Items already in your Trash Queue stay queued.")
        }
    }

    // MARK: - Top Bar

    private var topBar: some View {
        HStack(spacing: 7) {
            Button {
                HapticsManager.shared.buttonTap()
                dismiss()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(Color.white.opacity(0.10), in: Circle())
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 2) {
                Text(bucket.title)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)

                Text("\(viewModel.currentDisplayPosition.formatted()) / \(viewModel.totalCount.formatted())")
                    .font(.caption2.monospacedDigit().weight(.medium))
                    .foregroundStyle(.white.opacity(0.58))
            }

            Spacer(minLength: 4)

            // Time-Machine Jump Pill
            if bucket.bucketKind != .heavyDay {
                HStack(spacing: 0) {
                    Button {
                        HapticsManager.shared.buttonTap()
                        showTimeMachineSheet = true
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "clock.arrow.circlepath")
                                .font(.caption2.weight(.bold))
                            Text(viewModel.timeFilter.chipTitle)
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                        }
                        .foregroundStyle(viewModel.timeFilter.isActive ? .black : .white.opacity(0.92))
                        .padding(.leading, 9)
                        .padding(.trailing, viewModel.timeFilter.isActive ? 5 : 9)
                        .padding(.vertical, 7)
                    }
                    .buttonStyle(.plain)

                    if viewModel.timeFilter.isActive {
                        Button { viewModel.clearTimeFilter() } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.black.opacity(0.75))
                                .padding(.trailing, 7)
                                .padding(.vertical, 7)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .background(
                    Capsule().fill(viewModel.timeFilter.isActive ? bucket.accentColor : Color.white.opacity(0.10))
                )
            }

            // 5-Mode Sort Menu
            Menu {
                Section("Sort Order") {
                    ForEach(SortOrder.allCases) { order in
                        Button { viewModel.setSortOrder(order) } label: {
                            if viewModel.sortOrder == order {
                                Label(order.title, systemImage: "checkmark")
                            } else {
                                Label(order.title, systemImage: order.systemImage)
                            }
                        }
                    }
                }
                if viewModel.sortOrder == .randomized {
                    Section {
                        Button { viewModel.reshuffle() } label: {
                            Label("Re-Shuffle Now", systemImage: "shuffle")
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: viewModel.sortOrder.systemImage)
                        .font(.caption2.weight(.bold))
                    Text(viewModel.sortOrder.shortTitle)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(.white.opacity(0.92))
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .background(Color.white.opacity(0.10), in: Capsule())
            }

            // Options Menu
            Menu {
                if let asset = viewModel.activeAsset {
                    Button { assetForXRay = asset } label: {
                        Label("Media X-Ray Info", systemImage: "info.circle")
                    }
                }
                if viewModel.sortOrder == .randomized {
                    Button { viewModel.reshuffle() } label: {
                        Label("Re-Shuffle Deck", systemImage: "shuffle")
                    }
                }
                Button(role: .destructive) { showResetConfirmation = true } label: {
                    Label("Reset Reviewed Progress", systemImage: "arrow.counterclockwise")
                }
                .disabled(viewModel.reviewedCount == 0)

                if libraryStore.isLimitedAccess {
                    Button { showLimitedPicker = true } label: {
                        Label("Select More Photos…", systemImage: "photo.badge.plus")
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(Color.white.opacity(0.10), in: Circle())
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 9)
    }

    private var progressStrip: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Rectangle().fill(Color.white.opacity(0.08))
                Rectangle()
                    .fill(bucket.accentColor)
                    .frame(width: max(0, geo.size.width * viewModel.progressFraction))
                    .animation(.easeOut(duration: 0.22), value: viewModel.progressFraction)
            }
        }
        .frame(height: 2.5)
    }

    private var backgroundScanBanner: some View {
        VStack(spacing: 8) {
            HStack {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.mini).tint(bucket.accentColor)
                    Text(viewModel.scanBannerTitle)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                }
                Spacer()
                Text("\(viewModel.scanCompleted.formatted()) / \(viewModel.scanTotal.formatted())")
                    .font(.caption2.monospacedDigit().weight(.medium))
                    .foregroundStyle(.white.opacity(0.7))
                Button("Cancel") { viewModel.cancelSizeScan() }
                    .font(.caption.weight(.bold))
                    .foregroundStyle(OLEDTheme.coralAccent)
                    .padding(.leading, 6)
            }
            ProgressView(value: viewModel.scanProgress).tint(bucket.accentColor)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: - Prominent Video & Photo Shrink Buttons

    private func prominentVideoShrinkButton(for videoAsset: PHAsset) -> some View {
        let isRec = libraryStore.isScreenRecording(videoAsset)
        return Button {
            HapticsManager.shared.buttonTap()
            videoAssetToCompress = videoAsset
        } label: {
            HStack(spacing: 10) {
                Image(systemName: isRec ? "record.circle.fill" : "arrow.down.right.and.arrow.up.left")
                    .font(.system(size: 16, weight: .bold))
                Text(isRec ? "Shrink Recording" : "Shrink Video")
                    .font(.subheadline.weight(.heavy))
                Text(isRec ? "• Crisp UI HEVC" : "• Trim & Keep FPS")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.86))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 22)
            .frame(maxWidth: .infinity, minHeight: 46)
            .background(
                LinearGradient(
                    colors: isRec
                        ? [Color(red: 0.86, green: 0.18, blue: 0.34), Color(red: 0.56, green: 0.16, blue: 0.62)]
                        : [Color(red: 0.08, green: 0.56, blue: 0.84), Color(red: 0.36, green: 0.32, blue: 0.92)],
                    startPoint: .leading,
                    endPoint: .trailing
                ),
                in: Capsule()
            )
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.32), lineWidth: 1.1))
        }
        .buttonStyle(DeckButtonStyle())
    }

    private func prominentPhotoShrinkButton(for photoAsset: PHAsset) -> some View {
        let isRAW = activePhotoIsRAW
        let isLarge = activePhotoByteSize > 3_000_000

        return Button {
            HapticsManager.shared.buttonTap()
            photoAssetToCompress = photoAsset
        } label: {
            HStack(spacing: 9) {
                Image(systemName: isRAW ? "camera.aperture" : "arrow.down.right.and.arrow.up.left")
                    .font(.system(size: 15, weight: .bold))
                if isRAW {
                    Text("RAW")
                        .font(.system(size: 10, weight: .black))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(OLEDTheme.amberAccent, in: Capsule())
                }
                Text(isRAW ? "Shrink ProRAW" : "Shrink Photo")
                    .font(.subheadline.weight(.heavy))
                if isRAW {
                    Text("• HEIC P3").font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.86))
                } else if isLarge {
                    Text("• \(ByteSizeFormatter.format(activePhotoByteSize))")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.86))
                } else {
                    Text("• HEIC").font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.7))
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 20)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(
                LinearGradient(
                    colors: isRAW
                        ? [Color(red: 0.86, green: 0.46, blue: 0.08), Color(red: 0.68, green: 0.28, blue: 0.08)]
                        : (isLarge
                           ? [Color(red: 0.08, green: 0.56, blue: 0.54), Color(red: 0.10, green: 0.42, blue: 0.66)]
                           : [Color(red: 0.13, green: 0.14, blue: 0.16), Color(red: 0.10, green: 0.11, blue: 0.13)]),
                    startPoint: .leading,
                    endPoint: .trailing
                ),
                in: Capsule()
            )
            .overlay(Capsule().strokeBorder(Color.white.opacity(isRAW ? 0.45 : 0.18), lineWidth: 1))
        }
        .buttonStyle(DeckButtonStyle())
    }

    private func refreshActivePhotoBadge() async {
        guard let photo = activePhotoAsset else {
            activePhotoIsRAW = false; activePhotoByteSize = 0; return
        }
        let targetID = photo.localIdentifier
        activePhotoByteSize = libraryStore.cachedFileSize(for: targetID) ?? 0
        activePhotoIsRAW = libraryStore.cachedMetadata(for: targetID)?.isRAW ?? false
        let resolvedSize = await libraryStore.resolveFileSize(for: photo)
        let specs = await PhotoCompressorService.inspectSpecs(for: photo, knownByteSize: resolvedSize)
        guard !Task.isCancelled, viewModel.activeAsset?.localIdentifier == targetID else { return }
        activePhotoByteSize = specs.fileSizeBytes
        activePhotoIsRAW = specs.isRAW
    }

    // MARK: - Deck Area

    @ViewBuilder
    private var deckArea: some View {
        if viewModel.isRunningBackgroundIndexScan {
            VStack(spacing: 14) {
                Image(systemName: bucket.icon).font(.system(size: 36)).foregroundStyle(bucket.accentColor)
                Text(viewModel.scanBannerTitle).font(.headline).foregroundStyle(.white)
                Text(viewModel.scanBannerSubtitle).font(.caption).foregroundStyle(.white.opacity(0.58)).multilineTextAlignment(.center).padding(.horizontal, 32)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if viewModel.isLoadingDeck {
            VStack(spacing: 14) {
                ProgressView().tint(.white)
                Text("Resuming where you left off…").font(.subheadline).foregroundStyle(.white.opacity(0.62))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if viewModel.isSectionEmpty {
            VStack(spacing: 16) {
                ContentUnavailableView(
                    viewModel.timeFilter.isActive ? "No Items in \(viewModel.timeFilter.chipTitle)" : "No \(bucket.title)",
                    systemImage: viewModel.timeFilter.isActive ? "calendar.badge.exclamationmark" : bucket.icon,
                    description: Text(viewModel.timeFilter.isActive ? "Try choosing another date range or reset back to All Time." : "Nothing left to review in this bucket.")
                )
                .foregroundStyle(.white)

                if viewModel.timeFilter.isActive {
                    Button { viewModel.clearTimeFilter() } label: {
                        Label("Back to All Time", systemImage: "arrow.counterclockwise")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 18).padding(.vertical, 12)
                            .background(Color.white, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if viewModel.isSectionCompleted {
            VStack(spacing: 20) {
                SweepBotView(mood: .celebrating, size: 150)
                VStack(spacing: 6) {
                    Text("All Caught Up!").font(.title2.bold()).foregroundStyle(.white)
                    Text("You reviewed all \(viewModel.totalCount.formatted()) items in \(bucket.title).")
                        .font(.subheadline).foregroundStyle(.white.opacity(0.64)).multilineTextAlignment(.center)
                }
                if libraryStore.trashCount > 0 {
                    Button {
                        HapticsManager.shared.buttonTap()
                        showTrashSheet = true
                    } label: {
                        Label("Review Trash (\(libraryStore.trashCount))", systemImage: "trash.fill")
                            .font(.headline).foregroundStyle(.white)
                            .frame(maxWidth: 280).padding(.vertical, 14)
                            .background(OLEDTheme.coralAccent, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
                Button { showResetConfirmation = true } label: {
                    Label("Reset Progress", systemImage: "arrow.counterclockwise")
                        .font(.subheadline.weight(.semibold)).foregroundStyle(.white.opacity(0.88))
                        .frame(maxWidth: 280).padding(.vertical, 13)
                        .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            SwipeCardDeckView(
                visibleAssets: viewModel.visibleAssets,
                libraryStore: libraryStore,
                isOverlayActive: showTrashSheet || showTimeMachineSheet || showResetConfirmation || showLimitedPicker || videoAssetToCompress != nil || photoAssetToCompress != nil || assetForXRay != nil,
                programmaticDecision: $programmaticDecision,
                onCardSizeChange: { size, scale in viewModel.updateCardPointSize(size, displayScale: scale) },
                onCommitSwipe: { decision in viewModel.commitSwipe(decision) },
                onInspectXRay: { asset in
                    HapticsManager.shared.buttonTap()
                    assetForXRay = asset
                }
            )
        }
    }

    // MARK: - Bottom Bar

    private var bottomActionBar: some View {
        HStack(spacing: 14) {
            actionCircle(systemImage: "arrow.uturn.backward", diameter: 50, iconSize: 18,
                         foreground: viewModel.canUndo ? .white : .white.opacity(0.28),
                         background: Color(red: 0.12, green: 0.12, blue: 0.14),
                         border: Color.white.opacity(viewModel.canUndo ? 0.14 : 0.05)) {
                viewModel.undoLastSwipe()
            }
            .disabled(!viewModel.canUndo)

            if viewModel.sortOrder == .randomized {
                actionCircle(systemImage: "shuffle", diameter: 46, iconSize: 17,
                             foreground: bucket.accentColor,
                             background: bucket.accentColor.opacity(0.15),
                             border: bucket.accentColor.opacity(0.35)) {
                    viewModel.reshuffle()
                }
            }

            actionCircle(systemImage: "trash.fill", diameter: 62, iconSize: 23,
                         foreground: viewModel.visibleAssets.isEmpty ? OLEDTheme.coralAccent.opacity(0.3) : OLEDTheme.coralAccent,
                         background: OLEDTheme.coralAccent.opacity(0.16),
                         border: OLEDTheme.coralAccent.opacity(0.42)) {
                programmaticDecision = .trash
            }
            .disabled(viewModel.visibleAssets.isEmpty)

            actionCircle(systemImage: "checkmark", diameter: 62, iconSize: 24,
                         foreground: viewModel.visibleAssets.isEmpty ? OLEDTheme.emeraldAccent.opacity(0.3) : OLEDTheme.emeraldAccent,
                         background: OLEDTheme.emeraldAccent.opacity(0.16),
                         border: OLEDTheme.emeraldAccent.opacity(0.42)) {
                programmaticDecision = .keep
            }
            .disabled(viewModel.visibleAssets.isEmpty)

            Button {
                HapticsManager.shared.buttonTap()
                showTrashSheet = true
            } label: {
                VStack(spacing: 2) {
                    HStack(spacing: 4) {
                        Image(systemName: "tray.full.fill").font(.system(size: 13, weight: .bold))
                        Text("\(libraryStore.trashCount)")
                            .font(.system(size: 13, weight: .bold, design: .rounded).monospacedDigit())
                    }
                    if libraryStore.trashCount > 0 && libraryStore.trashQueueTotalBytes > 0 {
                        Text(ByteSizeFormatter.format(libraryStore.trashQueueTotalBytes))
                            .font(.system(size: 10, weight: .semibold, design: .rounded).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.9))
                            .lineLimit(1)
                    }
                }
                .foregroundStyle(libraryStore.trashCount > 0 ? .white : .white.opacity(0.65))
                .padding(.horizontal, 12)
                .frame(minWidth: 54, minHeight: 50)
                .background(
                    RoundedRectangle(cornerRadius: 25, style: .continuous)
                        .fill(libraryStore.trashCount > 0 ? OLEDTheme.coralAccent : Color(red: 0.12, green: 0.12, blue: 0.14))
                )
            }
            .buttonStyle(DeckButtonStyle())
        }
    }

    private func actionCircle(
        systemImage: String,
        diameter: CGFloat,
        iconSize: CGFloat,
        foreground: Color,
        background: Color,
        border: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Circle()
                .fill(background)
                .frame(width: diameter, height: diameter)
                .overlay(Circle().strokeBorder(border, lineWidth: 1.2))
                .overlay { Image(systemName: systemImage).font(.system(size: iconSize, weight: .bold)).foregroundStyle(foreground) }
        }
        .buttonStyle(DeckButtonStyle())
    }
}

private struct DeckButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.90 : 1.0)
            .animation(.spring(response: 0.20, dampingFraction: 0.72), value: configuration.isPressed)
    }
}

// MARK: - 3-Card 120Hz Interactive Deck

struct SwipeCardDeckView: View {
    let visibleAssets: [PHAsset]
    let libraryStore: PhotoLibraryStore
    let isOverlayActive: Bool
    @Binding var programmaticDecision: SwipeDecision?
    let onCardSizeChange: (CGSize, CGFloat) -> Void
    let onCommitSwipe: (SwipeDecision) -> Void
    let onInspectXRay: (PHAsset) -> Void

    @Environment(\.displayScale) private var displayScale
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var dragOffset: CGSize = .zero
    @State private var isDragging: Bool = false
    @State private var isCommittingSwipe: Bool = false
    @State private var hasCrossedThreshold: Bool = false
    @State private var isActiveCardZoomed: Bool = false
    @State private var edgeShimmerDecision: SwipeDecision?
    @State private var edgeShimmerOpacity: Double = 0

    private let swipeThreshold: CGFloat = 108
    private var swipeProgress: CGFloat { min(1.0, abs(dragOffset.width) / swipeThreshold) }
    private var isVideoPaused: Bool { isOverlayActive || isDragging || isCommittingSwipe || scenePhase != .active }

    var body: some View {
        GeometryReader { geometry in
            let cardSize = CGSize(width: max(1, geometry.size.width), height: max(1, geometry.size.height))

            ZStack {
                ForEach(Array(visibleAssets.enumerated().reversed()), id: \.element.localIdentifier) { index, asset in
                    let isTopCard = (index == 0)
                    let cardScale: CGFloat = index == 0 ? 1.0 : (index == 1 ? 0.95 + 0.05 * swipeProgress : 0.90 + 0.05 * swipeProgress)
                    let cardYOffset: CGFloat = index == 0 ? 0 : (index == 1 ? 10 * (1.0 - swipeProgress) : 20 - 10 * swipeProgress)
                    let cardDim: CGFloat = index == 0 ? 0 : (index == 1 ? 0.34 * (1.0 - swipeProgress) : 0.65 - 0.31 * swipeProgress)

                    ZStack {
                        MediaCardView(
                            asset: asset,
                            cardSize: cardSize,
                            isActive: isTopCard,
                            isVideoPaused: isVideoPaused,
                            libraryStore: libraryStore,
                            isZoomed: isTopCard ? $isActiveCardZoomed : .constant(false),
                            onInspectXRay: { onInspectXRay(asset) }
                        )

                        if cardDim > 0.001 {
                            RoundedRectangle(cornerRadius: 20, style: .continuous)
                                .fill(Color.black.opacity(cardDim))
                                .allowsHitTesting(false)
                        }

                        if isTopCard {
                            directionalOverlay.allowsHitTesting(false)
                        }
                    }
                    .frame(width: cardSize.width, height: cardSize.height)
                    .scaleEffect(cardScale)
                    .offset(x: isTopCard ? dragOffset.width : 0, y: isTopCard ? (dragOffset.height * 0.22) : cardYOffset)
                    .rotationEffect(isTopCard ? .degrees(Double(dragOffset.width) / 22.0) : .zero, anchor: .bottom)
                    .zIndex(Double(visibleAssets.count - index))
                    .allowsHitTesting(isTopCard && !isCommittingSwipe)
                    .gesture(
                        swipeDragGesture(containerWidth: cardSize.width),
                        including: (isTopCard && !isActiveCardZoomed && !isCommittingSwipe) ? .all : .none
                    )
                }

                if let shimmerDecision = edgeShimmerDecision, edgeShimmerOpacity > 0.001 {
                    let isTrash = (shimmerDecision == .trash)
                    let primary = isTrash ? OLEDTheme.coralAccent : OLEDTheme.emeraldAccent
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(primary.opacity(0.9), lineWidth: 3.5)
                        .background(
                            RoundedRectangle(cornerRadius: 20, style: .continuous)
                                .fill(LinearGradient(colors: [primary.opacity(0.24), .clear], startPoint: isTrash ? .leading : .trailing, endPoint: .center))
                        )
                        .opacity(edgeShimmerOpacity)
                        .allowsHitTesting(false)
                        .zIndex(99)
                }
            }
            .frame(width: cardSize.width, height: cardSize.height)
            .onAppear { onCardSizeChange(cardSize, displayScale) }
            .onChange(of: geometry.size) { _, newSize in onCardSizeChange(newSize, displayScale) }
            .onChange(of: displayScale) { _, newScale in onCardSizeChange(geometry.size, newScale) }
            .onChange(of: programmaticDecision) { _, decision in
                guard let decision else { return }
                programmaticDecision = nil
                guard !isCommittingSwipe, !visibleAssets.isEmpty else { return }
                HapticsManager.shared.buttonTap()
                isActiveCardZoomed = false
                completeSwipeAnimation(decision, containerWidth: cardSize.width)
            }
            .onChange(of: visibleAssets.first?.localIdentifier) { _, _ in
                isActiveCardZoomed = false
            }
        }
    }

    @ViewBuilder
    private var directionalOverlay: some View {
        let strength = Double(swipeProgress)
        if dragOffset.width < 0 && strength > 0.02 {
            ZStack {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(OLEDTheme.coralAccent.opacity(0.22 * strength))
                    .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(OLEDTheme.coralAccent.opacity(0.85 * strength), lineWidth: 2.5))
                VStack {
                    HStack {
                        Spacer()
                        stamp(title: "TRASH", icon: "trash.fill", color: OLEDTheme.coralAccent)
                            .rotationEffect(.degrees(10))
                            .opacity(min(1.0, strength * 1.25))
                            .padding(.top, 26).padding(.trailing, 22)
                    }
                    Spacer()
                }
            }
        } else if dragOffset.width > 0 && strength > 0.02 {
            ZStack {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(OLEDTheme.emeraldAccent.opacity(0.20 * strength))
                    .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(OLEDTheme.emeraldAccent.opacity(0.85 * strength), lineWidth: 2.5))
                VStack {
                    HStack {
                        stamp(title: "KEEP", icon: "checkmark.circle.fill", color: OLEDTheme.emeraldAccent)
                            .rotationEffect(.degrees(-10))
                            .opacity(min(1.0, strength * 1.25))
                            .padding(.top, 26).padding(.leading, 22)
                        Spacer()
                    }
                    Spacer()
                }
            }
        }
    }

    private func stamp(title: String, icon: String, color: Color) -> some View {
        HStack(spacing: 7) {
            Image(systemName: icon).font(.headline.weight(.bold))
            Text(title).font(.headline.weight(.heavy)).tracking(1.2)
        }
        .foregroundStyle(color)
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(Color.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(color, lineWidth: 2))
    }

    private func swipeDragGesture(containerWidth: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .local)
            .onChanged { value in
                if !isDragging {
                    isDragging = true
                    HapticsManager.shared.prepareForSwipe()
                }
                dragOffset = value.translation
                let crossed = abs(value.translation.width) >= swipeThreshold
                if crossed && !hasCrossedThreshold {
                    hasCrossedThreshold = true
                    HapticsManager.shared.swipeThresholdCrossed()
                } else if !crossed && hasCrossedThreshold {
                    hasCrossedThreshold = false
                    HapticsManager.shared.swipeThresholdReleased()
                }
            }
            .onEnded { value in
                isDragging = false
                let tx = value.translation.width
                let px = value.predictedEndTranslation.width
                let velTriggered = abs(px) > (swipeThreshold * 2.1) && abs(tx) > 36

                if abs(tx) >= swipeThreshold || velTriggered {
                    let decision: SwipeDecision = (tx < 0 || (tx == 0 && px < 0)) ? .trash : .keep
                    if !hasCrossedThreshold { HapticsManager.shared.swipeThresholdCrossed() }
                    completeSwipeAnimation(decision, containerWidth: containerWidth)
                } else {
                    hasCrossedThreshold = false
                    withAnimation(.interactiveSpring(response: 0.30, dampingFraction: 0.78, blendDuration: 0.1)) {
                        dragOffset = .zero
                    }
                }
            }
    }

    private func completeSwipeAnimation(_ decision: SwipeDecision, containerWidth: CGFloat) {
        guard !isCommittingSwipe, let swipingAssetID = visibleAssets.first?.localIdentifier else { return }
        isCommittingSwipe = true
        hasCrossedThreshold = false

        HapticsManager.shared.swipeCommitted(decision)
        if !reduceMotion {
            edgeShimmerDecision = decision
            edgeShimmerOpacity = 1.0
            withAnimation(.easeOut(duration: 0.25)) { edgeShimmerOpacity = 0.0 }
        }

        let targetX: CGFloat = (decision == .trash ? -1 : 1) * max(containerWidth * 1.45, 520)
        withAnimation(.easeOut(duration: 0.21)) {
            dragOffset = CGSize(width: targetX, height: dragOffset.height * 0.4)
        }

        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 215_000_000)
            var tx = Transaction()
            tx.disablesAnimations = true
            withTransaction(tx) {
                dragOffset = .zero
                if visibleAssets.first?.localIdentifier == swipingAssetID {
                    onCommitSwipe(decision)
                }
                isCommittingSwipe = false
            }
        }
    }
}

// MARK: - Media Card View (With `(i)` X-Ray Inspector Button)

struct MediaCardView: View {
    let asset: PHAsset
    let cardSize: CGSize
    let isActive: Bool
    let isVideoPaused: Bool
    let libraryStore: PhotoLibraryStore
    @Binding var isZoomed: Bool
    var onInspectXRay: (() -> Void)? = nil

    @Environment(\.displayScale) private var displayScale

    @State private var image: UIImage?
    @State private var hasFullQualityImage: Bool = false
    @State private var imageLoadFailed: Bool = false
    @State private var imageRequestID: PHImageRequestID = PHInvalidImageRequestID
    @State private var loadedKey: String = ""
    @State private var isImageDownloadingFromCloud: Bool = false
    @State private var imageCloudProgress: Double = 0
    @State private var isVideoDownloadingFromCloud: Bool = false
    @State private var videoCloudProgress: Double = 0
    @State private var resolvedFileSize: Int64?
    @State private var resolvedVideoFPS: Double?

    private var targetPixelSize: CGSize {
        MediaCacheManager.pixelSize(for: cardSize, displayScale: displayScale)
    }

    private var requestSignature: String {
        "\(asset.localIdentifier)|\(Int(targetPixelSize.width))x\(Int(targetPixelSize.height))"
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black

            if asset.mediaType == .video {
                InlineVideoPlayerView(
                    asset: asset,
                    posterImage: image,
                    containerSize: cardSize,
                    isActive: isActive,
                    isPaused: isVideoPaused,
                    isMuted: libraryStore.isVideoMuted,
                    onToggleMute: { libraryStore.toggleVideoMuted() }
                ) { downloading, progress in
                    isVideoDownloadingFromCloud = downloading
                    videoCloudProgress = progress
                }
            } else {
                ZoomablePhotoView(
                    asset: asset,
                    baseImage: image,
                    containerSize: cardSize,
                    isActive: isActive,
                    isZoomed: $isZoomed
                )
            }

            if image == nil && !(isImageDownloadingFromCloud || isVideoDownloadingFromCloud) {
                if imageLoadFailed {
                    VStack(spacing: 10) {
                        Image(systemName: "icloud.slash").font(.system(size: 30)).foregroundStyle(.white.opacity(0.55))
                        Text("Unable to load from iCloud").font(.caption).foregroundStyle(.white.opacity(0.6))
                        Button("Retry") { loadedKey = ""; loadImageIfNeeded() }
                            .font(.caption.weight(.bold)).foregroundStyle(.black)
                            .padding(.horizontal, 14).padding(.vertical, 6)
                            .background(Color.white, in: Capsule())
                            .buttonStyle(.plain)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ProgressView().tint(.white.opacity(0.6)).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }

            // Top-left sleek `(i)` Media X-Ray button (hidden while zoomed in)
            if isActive && !isZoomed {
                VStack {
                    HStack {
                        if let onInspectXRay {
                            Button(action: onInspectXRay) {
                                HStack(spacing: 4) {
                                    Image(systemName: "info.circle.fill")
                                        .font(.caption.weight(.bold))
                                    Text("X-Ray")
                                        .font(.caption2.weight(.bold))
                                }
                                .foregroundStyle(.white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(.ultraThinMaterial, in: Capsule())
                                .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.7))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Inspect media details")
                        }

                        if libraryStore.isCompressedOutput(asset.localIdentifier) {
                            Label("Shrunk ✓", systemImage: "checkmark.seal.fill")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(OLEDTheme.emeraldAccent)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 6)
                                .background(Color.black.opacity(0.72), in: Capsule())
                        }

                        Spacer()
                    }
                    .padding(.top, 12)
                    .padding(.leading, 14)

                    Spacer()
                }
            }

            // Bottom metadata overlay
            if !isZoomed {
                LinearGradient(colors: [.clear, Color.black.opacity(0.68)], startPoint: .top, endPoint: .bottom)
                    .frame(height: 104)
                    .overlay(alignment: .bottom) {
                        AssetMetadataOverlay(
                            asset: asset,
                            fileSizeBytes: resolvedFileSize,
                            videoFPS: resolvedVideoFPS,
                            isDownloadingFromCloud: isImageDownloadingFromCloud || isVideoDownloadingFromCloud,
                            cloudProgress: isVideoDownloadingFromCloud ? videoCloudProgress : imageCloudProgress
                        )
                        .padding(.horizontal, 12)
                        .padding(.bottom, 12)
                    }
                    .allowsHitTesting(false)
            }
        }
        .frame(width: cardSize.width, height: cardSize.height)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Color.white.opacity(0.08), lineWidth: 0.75))
        .onAppear { loadImageIfNeeded() }
        .onChange(of: requestSignature) { _, _ in loadImageIfNeeded() }
        .task(id: asset.localIdentifier) { await loadMetadataStats() }
        .onDisappear { cancelImageRequest() }
    }

    private func loadMetadataStats() async {
        let assetID = asset.localIdentifier
        resolvedFileSize = libraryStore.cachedFileSize(for: assetID)
        resolvedVideoFPS = libraryStore.cachedVideoFPS(for: assetID)
        if resolvedFileSize == nil {
            let bytes = await libraryStore.resolveFileSize(for: asset)
            guard !Task.isCancelled, asset.localIdentifier == assetID else { return }
            resolvedFileSize = bytes
        }
        if asset.mediaType == .video && resolvedVideoFPS == nil {
            let fps = await libraryStore.resolveVideoFPS(for: asset)
            guard !Task.isCancelled, asset.localIdentifier == assetID else { return }
            resolvedVideoFPS = fps
        }
    }

    private func loadImageIfNeeded() {
        let signature = requestSignature
        guard signature != loadedKey || (image == nil && !imageLoadFailed && imageRequestID == PHInvalidImageRequestID) else { return }
        guard targetPixelSize.width > 1, targetPixelSize.height > 1 else { return }

        cancelImageRequest()
        loadedKey = signature
        imageLoadFailed = false
        isImageDownloadingFromCloud = false
        imageCloudProgress = 0

        if let cached = MediaCacheManager.shared.cachedDisplayImage(for: asset.localIdentifier, targetPixelSize: targetPixelSize) {
            image = cached; hasFullQualityImage = true; return
        }
        image = nil; hasFullQualityImage = false

        let requestedSignature = signature
        imageRequestID = MediaCacheManager.shared.requestDisplayImage(
            for: asset,
            targetPixelSize: targetPixelSize,
            onCloudProgress: { progress in
                guard loadedKey == requestedSignature else { return }
                isImageDownloadingFromCloud = progress < 1.0
                imageCloudProgress = progress
            },
            completion: { fetchedImage, isDegraded, _ in
                guard loadedKey == requestedSignature else { return }
                if let fetchedImage {
                    imageLoadFailed = false
                    if !isDegraded || !hasFullQualityImage { image = fetchedImage }
                    if !isDegraded {
                        hasFullQualityImage = true
                        isImageDownloadingFromCloud = false
                        imageCloudProgress = 1.0
                        imageRequestID = PHInvalidImageRequestID
                    }
                } else if !isDegraded {
                    isImageDownloadingFromCloud = false
                    if image == nil { imageLoadFailed = true }
                    imageRequestID = PHInvalidImageRequestID
                }
            }
        )
    }

    private func cancelImageRequest() {
        if imageRequestID != PHInvalidImageRequestID {
            MediaCacheManager.shared.cancelRequest(imageRequestID)
            imageRequestID = PHInvalidImageRequestID
        }
    }
}

// MARK: - Asset Metadata Overlay

struct AssetMetadataOverlay: View {
    let asset: PHAsset
    let fileSizeBytes: Int64?
    let videoFPS: Double?
    let isDownloadingFromCloud: Bool
    let cloudProgress: Double

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(asset.creationDate.map(Self.formattedDate) ?? "Unknown Date")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    if asset.isFavorite {
                        Image(systemName: "heart.fill")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(Color(red: 1.0, green: 0.32, blue: 0.44))
                    }
                }

                HStack(spacing: 7) {
                    if asset.pixelWidth > 0 && asset.pixelHeight > 0 {
                        Text("\(asset.pixelWidth) × \(asset.pixelHeight)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.72))
                    }
                    if asset.mediaType == .video {
                        let base = ByteSizeFormatter.formatDuration(asset.duration)
                        let timing = (videoFPS ?? 0) > 0 ? "\(base) • \(Int((videoFPS ?? 0).rounded())) fps" : base
                        Label(timing, systemImage: "video.fill")
                            .font(.caption.weight(.medium).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.84))
                            .lineLimit(1)
                    } else if asset.mediaSubtypes.contains(.photoScreenshot) {
                        Text("Screenshot")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(OLEDTheme.amberAccent)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Color.white.opacity(0.12), in: Capsule())
                    } else if asset.mediaSubtypes.contains(.photoLive) {
                        Text("LIVE")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.82))
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Color.white.opacity(0.12), in: Capsule())
                    }
                }
            }

            Spacer(minLength: 6)

            HStack(spacing: 6) {
                if isDownloadingFromCloud {
                    HStack(spacing: 5) {
                        Image(systemName: "icloud.and.arrow.down").font(.caption.weight(.semibold)).foregroundStyle(.white)
                        ProgressView().controlSize(.mini).tint(.white)
                        if cloudProgress > 0.01 && cloudProgress < 0.99 {
                            Text("\(Int(cloudProgress * 100))%").font(.caption2.monospacedDigit()).foregroundStyle(.white)
                        }
                    }
                    .padding(.horizontal, 9).padding(.vertical, 5)
                    .background(.ultraThinMaterial, in: Capsule())
                }

                if let bytes = fileSizeBytes {
                    if bytes > 0 {
                        Text(ByteSizeFormatter.format(bytes))
                            .font(.caption.weight(.bold).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 9).padding(.vertical, 5)
                            .background(Color.white.opacity(0.14), in: Capsule())
                    } else {
                        Label("iCloud", systemImage: "icloud")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color(red: 0.62, green: 0.80, blue: 1.0))
                            .padding(.horizontal, 9).padding(.vertical, 5)
                            .background(Color(red: 0.35, green: 0.56, blue: 1.0).opacity(0.18), in: Capsule())
                    }
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.black.opacity(0.60))
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        )
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.white.opacity(0.10), lineWidth: 0.75))
    }

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter(); f.dateStyle = .medium; f.timeStyle = .short; return f
    }()

    static func formattedDate(_ date: Date) -> String { dateFormatter.string(from: date) }
    static func formattedDuration(_ duration: TimeInterval) -> String { ByteSizeFormatter.formatDuration(duration) }
}

// MARK: - Inline Video Player (Sticky Unmuted Audio + `.playback` Session)

private struct AspectFitPlayerLayerView: UIViewRepresentable {
    let player: AVPlayer?
    func makeUIView(context: Context) -> PlayerLayerUIView {
        let v = PlayerLayerUIView()
        v.backgroundColor = .clear
        v.playerLayer?.videoGravity = .resizeAspect
        v.isUserInteractionEnabled = false
        return v
    }
    func updateUIView(_ uiView: PlayerLayerUIView, context: Context) {
        if uiView.playerLayer?.player !== player { uiView.playerLayer?.player = player }
    }
    final class PlayerLayerUIView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer? { layer as? AVPlayerLayer }
    }
}

@MainActor
@Observable
final class InlineVideoPlayerController {
    private(set) var player: AVPlayer?
    private(set) var isReadyToDisplay: Bool = false
    private(set) var currentTime: Double = 0
    private(set) var duration: Double = 0
    private(set) var isDownloadingFromCloud: Bool = false
    private(set) var cloudProgress: Double = 0

    private var activeAssetID: String?
    private var videoRequestID: PHImageRequestID = PHInvalidImageRequestID
    private var timeObserverToken: Any?
    private var endObserver: NSObjectProtocol?
    private var isExternallyPaused: Bool = false
    private var currentMutedPreference: Bool = false

    var progressFraction: Double {
        guard duration > 0.05 else { return 0 }
        return min(max(currentTime / duration, 0), 1)
    }

    func activate(for asset: PHAsset, paused: Bool, isMuted: Bool) {
        isExternallyPaused = paused
        currentMutedPreference = isMuted
        if activeAssetID == asset.localIdentifier, let existing = player {
            applyMuteState(isMuted)
            if paused { existing.pause() } else { existing.play() }
            return
        }
        teardown()
        activeAssetID = asset.localIdentifier
        duration = max(asset.duration, 0)
        configureAudioSession(muted: isMuted, active: !paused)

        let targetID = asset.localIdentifier
        videoRequestID = MediaCacheManager.shared.requestVideoPlayerItem(
            for: asset,
            onCloudProgress: { [weak self] p in
                guard let self, self.activeAssetID == targetID else { return }
                self.isDownloadingFromCloud = p < 1.0
                self.cloudProgress = p
            },
            completion: { [weak self] item, _ in
                guard let self, self.activeAssetID == targetID else { return }
                self.videoRequestID = PHInvalidImageRequestID
                self.isDownloadingFromCloud = false
                self.cloudProgress = 1.0
                guard let item else { return }
                self.attachPlayer(with: item)
            }
        )
    }

    func applyMuteState(_ muted: Bool) {
        currentMutedPreference = muted
        configureAudioSession(muted: muted, active: !isExternallyPaused)
        player?.isMuted = muted
    }

    func setPaused(_ paused: Bool) {
        isExternallyPaused = paused
        guard let player else { return }
        if paused { player.pause() } else {
            configureAudioSession(muted: currentMutedPreference, active: true)
            player.isMuted = currentMutedPreference
            player.play()
        }
    }

    func teardown() {
        if videoRequestID != PHInvalidImageRequestID {
            MediaCacheManager.shared.cancelRequest(videoRequestID)
            videoRequestID = PHInvalidImageRequestID
        }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver); self.endObserver = nil }
        if let player {
            player.pause()
            if let token = timeObserverToken { player.removeTimeObserver(token); timeObserverToken = nil }
            player.replaceCurrentItem(with: nil)
        }
        player = nil; activeAssetID = nil; isReadyToDisplay = false
        isDownloadingFromCloud = false; cloudProgress = 0; currentTime = 0
    }

    private func attachPlayer(with item: AVPlayerItem) {
        let newPlayer = AVPlayer(playerItem: item)
        newPlayer.isMuted = currentMutedPreference
        newPlayer.actionAtItemEnd = .none
        newPlayer.automaticallyWaitsToMinimizeStalling = true

        timeObserverToken = newPlayer.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.05, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if time.seconds.isFinite && time.seconds >= 0 { self.currentTime = time.seconds }
                if let dur = self.player?.currentItem?.duration.seconds, dur.isFinite && dur > 0 { self.duration = dur }
                if self.player?.currentItem?.status == .readyToPlay { self.isReadyToDisplay = true }
            }
        }

        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let activePlayer = self.player, !self.isExternallyPaused else { return }
                activePlayer.seek(to: .zero) { _ in
                    Task { @MainActor [weak self] in
                        guard let self, !self.isExternallyPaused else { return }
                        self.player?.play()
                    }
                }
            }
        }

        self.player = newPlayer
        if !isExternallyPaused {
            configureAudioSession(muted: currentMutedPreference, active: true)
            newPlayer.play()
        }
    }

    private func configureAudioSession(muted: Bool, active: Bool) {
        let session = AVAudioSession.sharedInstance()
        if muted {
            try? session.setCategory(.ambient, mode: .default, options: [.mixWithOthers])
        } else {
            try? session.setCategory(.playback, mode: .default)
            if active { try? session.setActive(true) }
        }
    }
}

struct InlineVideoPlayerView: View {
    let asset: PHAsset
    let posterImage: UIImage?
    let containerSize: CGSize
    let isActive: Bool
    let isPaused: Bool
    let isMuted: Bool
    let onToggleMute: () -> Void
    let onCloudStateChange: (Bool, Double) -> Void

    @State private var controller = InlineVideoPlayerController()

    var body: some View {
        ZStack {
            ZStack {
                Color.black
                if let posterImage {
                    Image(uiImage: posterImage)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: containerSize.width, maxHeight: containerSize.height)
                        .opacity(controller.isReadyToDisplay ? 0.0 : 1.0)
                }
                if isActive, let player = controller.player {
                    AspectFitPlayerLayerView(player: player)
                        .frame(width: containerSize.width, height: containerSize.height)
                        .opacity(controller.isReadyToDisplay ? 1.0 : 0.0)
                        .animation(.easeOut(duration: 0.14), value: controller.isReadyToDisplay)
                }
            }
            .frame(width: containerSize.width, height: containerSize.height)
            .contentShape(Rectangle())
            .onTapGesture {
                guard isActive else { return }
                HapticsManager.shared.buttonTap()
                onToggleMute()
            }

            if isActive {
                VStack(spacing: 0) {
                    HStack {
                        Spacer()
                        Button {
                            HapticsManager.shared.buttonTap()
                            onToggleMute()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill").font(.caption.weight(.semibold))
                                Text(isMuted ? "Muted" : "Sound On").font(.caption2.weight(.semibold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .background(.ultraThinMaterial, in: Capsule())
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.7))
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.top, 12).padding(.trailing, 14)

                    Spacer()

                    VStack(spacing: 4) {
                        GeometryReader { barGeo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.22))
                                Capsule().fill(Color.white.opacity(0.92))
                                    .frame(width: max(0, barGeo.size.width * controller.progressFraction))
                            }
                        }
                        .frame(height: 3)

                        HStack {
                            Text(ByteSizeFormatter.formatDuration(controller.currentTime))
                            Spacer()
                            Text(ByteSizeFormatter.formatDuration(controller.duration))
                        }
                        .font(.caption2.monospacedDigit().weight(.medium))
                        .foregroundStyle(.white.opacity(0.75))
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 78)
                    .allowsHitTesting(false)
                }
            }
        }
        .frame(width: containerSize.width, height: containerSize.height)
        .onAppear { syncLifecycle() }
        .onChange(of: isActive) { _, _ in syncLifecycle() }
        .onChange(of: isPaused) { _, p in if isActive { controller.setPaused(p) } }
        .onChange(of: isMuted) { _, m in if isActive { controller.applyMuteState(m) } }
        .onChange(of: asset.localIdentifier) { _, _ in syncLifecycle() }
        .onChange(of: controller.isDownloadingFromCloud) { _, d in onCloudStateChange(d, controller.cloudProgress) }
        .onChange(of: controller.cloudProgress) { _, p in onCloudStateChange(controller.isDownloadingFromCloud, p) }
        .onDisappear { controller.teardown(); onCloudStateChange(false, 0) }
    }

    private func syncLifecycle() {
        if isActive {
            controller.activate(for: asset, paused: isPaused, isMuted: isMuted)
        } else {
            controller.teardown()
            onCloudStateChange(false, 0)
        }
    }
}

// MARK: - Zoomable Still Photo View

struct ZoomablePhotoView: View {
    let asset: PHAsset
    let baseImage: UIImage?
    let containerSize: CGSize
    let isActive: Bool
    @Binding var isZoomed: Bool

    @State private var scale: CGFloat = 1.0
    @State private var committedScale: CGFloat = 1.0
    @State private var panOffset: CGSize = .zero
    @State private var committedPanOffset: CGSize = .zero
    @State private var highResImage: UIImage?
    @State private var highResRequestID: PHImageRequestID = PHInvalidImageRequestID

    var body: some View {
        ZStack {
            Color.black
            if let image = highResImage ?? baseImage {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: containerSize.width, maxHeight: containerSize.height)
                    .scaleEffect(scale)
                    .offset(panOffset)
                    .contentShape(Rectangle())
                    .gesture(panGesture, including: isZoomed ? .all : .none)
                    .simultaneousGesture(magnifyGesture, including: isActive ? .all : .none)
                    .onTapGesture(count: 2) {
                        guard isActive else { return }
                        toggleDoubleTap()
                    }
            }
        }
        .frame(width: containerSize.width, height: containerSize.height)
        .clipped()
        .onChange(of: asset.localIdentifier) { _, _ in resetZoom(); cancelHighRes(); highResImage = nil }
        .onChange(of: isActive) { _, active in if !active { resetZoom() } }
        .onChange(of: isZoomed) { _, z in if !z && scale > 1.01 { resetZoom() } }
        .onDisappear { cancelHighRes() }
    }

    private var magnifyGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                let clamped = min(max(committedScale * value.magnification, 1.0), 4.0)
                scale = clamped
                panOffset = clampedPan(committedPanOffset, for: clamped)
                updateZoomBinding(clamped)
                if clamped > 1.5 { requestHighRes() }
            }
            .onEnded { value in
                let proposed = committedScale * value.magnification
                if proposed <= 1.05 {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                        scale = 1.0; committedScale = 1.0; panOffset = .zero; committedPanOffset = .zero
                    }
                    updateZoomBinding(1.0)
                } else {
                    let finalS = min(proposed, 4.0)
                    let cp = clampedPan(panOffset, for: finalS)
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                        scale = finalS; committedScale = finalS; panOffset = cp; committedPanOffset = cp
                    }
                    updateZoomBinding(finalS)
                }
            }
    }

    private var panGesture: some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { value in
                let cand = CGSize(width: committedPanOffset.width + value.translation.width, height: committedPanOffset.height + value.translation.height)
                panOffset = clampedPan(cand, for: scale)
            }
            .onEnded { _ in committedPanOffset = panOffset }
    }

    private func toggleDoubleTap() {
        if scale > 1.05 {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                scale = 1.0; committedScale = 1.0; panOffset = .zero; committedPanOffset = .zero
            }
            updateZoomBinding(1.0)
        } else {
            requestHighRes()
            withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) {
                scale = 2.5; committedScale = 2.5; panOffset = .zero; committedPanOffset = .zero
            }
            updateZoomBinding(2.5)
        }
    }

    private func updateZoomBinding(_ s: CGFloat) {
        let z = s > 1.02
        if isZoomed != z { isZoomed = z }
    }

    private func resetZoom() {
        scale = 1.0; committedScale = 1.0; panOffset = .zero; committedPanOffset = .zero
        if isZoomed { isZoomed = false }
    }

    private func clampedPan(_ offset: CGSize, for s: CGFloat) -> CGSize {
        guard s > 1.0 else { return .zero }
        let mx = max(0, (containerSize.width * (s - 1.0)) / 2.0)
        let my = max(0, (containerSize.height * (s - 1.0)) / 2.0)
        return CGSize(width: min(max(offset.width, -mx), mx), height: min(max(offset.height, -my), my))
    }

    private func requestHighRes() {
        guard highResImage == nil, highResRequestID == PHInvalidImageRequestID else { return }
        let targetID = asset.localIdentifier
        highResRequestID = MediaCacheManager.shared.requestZoomUpgradeImage(for: asset) { img in
            guard asset.localIdentifier == targetID else { return }
            if let img { highResImage = img }
            highResRequestID = PHInvalidImageRequestID
        }
    }

    private func cancelHighRes() {
        if highResRequestID != PHInvalidImageRequestID {
            MediaCacheManager.shared.cancelRequest(highResRequestID)
            highResRequestID = PHInvalidImageRequestID
        }
    }
}

// MARK: - Deck Time-Machine Jump Sheet

struct DeckTimeMachineSheet: View {
    let bucket: MediaBucket
    let currentFilter: TimeFilter
    let libraryStore: PhotoLibraryStore
    let onSelect: (TimeFilter) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var index: TimeMachineIndex?
    @State private var expandedYears: Set<Int> = []

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                if let index {
                    ScrollView(showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 18) {
                            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                                smartChip(.allTime, title: "All Time", count: index.allTimeCount, icon: "infinity")
                                smartChip(.thisMonth, title: "This Month", count: index.thisMonthCount, icon: "calendar")
                                smartChip(.onThisDay, title: "On This Day", count: index.onThisDayCount, icon: "sparkles")
                                smartChip(.throwback, title: "3+ Yrs Ago", count: index.throwbackCount, icon: "clock.arrow.circlepath")
                            }

                            ForEach(index.years) { yearStats in
                                yearCard(yearStats)
                            }
                        }
                        .padding(16)
                    }
                } else {
                    VStack(spacing: 12) {
                        ProgressView().tint(bucket.accentColor)
                        Text("Indexing timeline…").font(.subheadline).foregroundStyle(.white.opacity(0.6))
                    }
                }
            }
            .navigationTitle("Time Machine")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Color.black, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }.foregroundStyle(.white)
                }
            }
        }
        .preferredColorScheme(.dark)
        .task {
            let built = await libraryStore.buildTimeMachineIndex(for: bucket)
            index = built
            if let firstYear = built.years.first?.year { expandedYears.insert(firstYear) }
        }
    }

    private func smartChip(_ filter: TimeFilter, title: String, count: Int, icon: String) -> some View {
        let active = currentFilter == filter
        return Button {
            HapticsManager.shared.buttonTap()
            onSelect(filter)
            dismiss()
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: icon).foregroundStyle(active ? .black : bucket.accentColor)
                    Spacer()
                    Text(count.formatted()).font(.caption.weight(.bold).monospacedDigit()).foregroundStyle(active ? .black.opacity(0.8) : .white.opacity(0.6))
                }
                Text(title).font(.subheadline.weight(.bold)).foregroundStyle(active ? .black : .white)
            }
            .padding(12)
            .background(active ? bucket.accentColor : OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func yearCard(_ stats: TimeMachineYearStats) -> some View {
        let expanded = expandedYears.contains(stats.year)
        return VStack(spacing: 0) {
            HStack {
                Button {
                    HapticsManager.shared.buttonTap()
                    onSelect(.year(stats.year))
                    dismiss()
                } label: {
                    HStack(spacing: 8) {
                        Text("\(stats.year)").font(.headline.weight(.bold).monospacedDigit()).foregroundStyle(.white)
                        Text("\(stats.totalCount.formatted()) items").font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.56))
                    }
                }
                .buttonStyle(.plain)

                Spacer()

                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        if expanded { expandedYears.remove(stats.year) } else { expandedYears.insert(stats.year) }
                    }
                } label: {
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white.opacity(0.6))
                        .padding(8)
                }
                .buttonStyle(.plain)
            }
            .padding(14)

            if expanded {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                    ForEach(stats.months) { m in
                        let f = TimeFilter.yearMonth(year: m.year, month: m.month)
                        let sel = currentFilter == f
                        Button {
                            HapticsManager.shared.buttonTap()
                            onSelect(f)
                            dismiss()
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(TimeFilter.shortMonthName(m.month)).font(.caption.weight(.bold)).foregroundStyle(sel ? .black : .white)
                                Text("\(m.totalCount.formatted())").font(.caption2.monospacedDigit()).foregroundStyle(sel ? .black.opacity(0.8) : .white.opacity(0.55))
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(9)
                            .background(sel ? bucket.accentColor : OLEDTheme.elevatedSurface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding([.horizontal, .bottom], 12)
            }
        }
        .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}
