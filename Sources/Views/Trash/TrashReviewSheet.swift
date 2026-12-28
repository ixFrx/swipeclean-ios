import Photos
import SwiftUI

private struct TrashVictoryPayload: Equatable {
    let itemCount: Int
    let bytesReclaimed: Int64
    let shrunkOriginalsCleared: Int
}

/// Review grid displaying all items queued for deletion with live total reclaimed size,
/// tap-to-keep restore, video Shrink shortcut, SweepBot vacuuming progress & victory celebration,
/// and single native PhotoKit batch deletion.
struct TrashReviewSheet: View {
    let libraryStore: PhotoLibraryStore

    @Environment(\.dismiss) private var dismiss

    @State private var queuedAssets: [PHAsset] = []
    @State private var showClearQueueConfirmation = false
    @State private var videoToShrink: PHAsset?
    @State private var victoryPayload: TrashVictoryPayload?
    @State private var errorMessage: String?

    private let gridSpacing: CGFloat = 3
    private let columnCount: Int = 3

    private var photoCount: Int {
        queuedAssets.filter { $0.mediaType == .image }.count
    }

    private var videoCount: Int {
        queuedAssets.filter { $0.mediaType == .video }.count
    }

    private var breakdownSubtitle: String {
        var parts: [String] = []
        if photoCount > 0 {
            parts.append("\(photoCount) \(photoCount == 1 ? "photo" : "photos")")
        }
        if videoCount > 0 {
            parts.append("\(videoCount) \(videoCount == 1 ? "video" : "videos")")
        }
        if libraryStore.trashQueueTotalBytes > 0 {
            parts.append(ByteSizeFormatter.format(libraryStore.trashQueueTotalBytes))
        }
        return parts.isEmpty ? "No items queued" : parts.joined(separator: " · ")
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                if queuedAssets.isEmpty {
                    ContentUnavailableView(
                        "Trash Queue Empty",
                        systemImage: "trash",
                        description: Text("Swipe left on photos or videos to queue them here for one-tap batch deletion.")
                    )
                    .foregroundStyle(.white)
                } else {
                    VStack(spacing: 0) {
                        HStack(spacing: 8) {
                            Image(systemName: "hand.tap")
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.6))
                            Text("Tap item to keep • Purple icon shrinks videos")
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.62))
                                .lineLimit(1)
                            Spacer()
                            Text(breakdownSubtitle)
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .foregroundStyle(.white.opacity(0.82))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(Color(red: 0.07, green: 0.07, blue: 0.08))

                        GeometryReader { geometry in
                            let totalSpacing = gridSpacing * CGFloat(columnCount - 1)
                            let cellSide = max(1, (geometry.size.width - totalSpacing) / CGFloat(columnCount))
                            let columns = Array(
                                repeating: GridItem(.fixed(cellSide), spacing: gridSpacing),
                                count: columnCount
                            )

                            ScrollView {
                                LazyVGrid(columns: columns, spacing: gridSpacing) {
                                    ForEach(queuedAssets, id: \.localIdentifier) { asset in
                                        TrashThumbnailCell(
                                            asset: asset,
                                            sideLength: cellSide,
                                            fileSizeBytes: libraryStore.cachedFileSize(for: asset.localIdentifier),
                                            onRestore: {
                                                unqueueAsset(asset)
                                            },
                                            onShrinkVideo: asset.mediaType == .video ? {
                                                videoToShrink = asset
                                            } : nil
                                        )
                                    }
                                }
                                .padding(.bottom, 16)
                            }
                        }
                    }
                    .safeAreaInset(edge: .bottom) {
                        deleteActionFooter
                    }
                }

                if libraryStore.isPerformingDeletion {
                    SweepBotActiveOverlay(
                        title: "Sweeping Trash Queue…",
                        subtitle: "Confirm deletion in Apple Photos to clear selected items."
                    )
                    .transition(.opacity)
                    .zIndex(100)
                }

                if let victory = victoryPayload {
                    SweepBotVictoryOverlay(
                        bytesReclaimed: victory.bytesReclaimed,
                        itemCount: victory.itemCount,
                        shrunkOriginalsCleared: victory.shrunkOriginalsCleared
                    ) {
                        victoryPayload = nil
                        dismiss()
                    }
                    .transition(.opacity)
                    .zIndex(200)
                }
            }
            .animation(.easeInOut(duration: 0.22), value: libraryStore.isPerformingDeletion)
            .animation(.easeInOut(duration: 0.24), value: victoryPayload != nil)
            .navigationTitle("Trash Queue")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Color.black, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar(
                (libraryStore.isPerformingDeletion || victoryPayload != nil) ? .hidden : .visible,
                for: .navigationBar
            )
            .interactiveDismissDisabled(libraryStore.isPerformingDeletion || victoryPayload != nil)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !queuedAssets.isEmpty {
                        Button("Keep All") {
                            showClearQueueConfirmation = true
                        }
                        .foregroundStyle(.white.opacity(0.82))
                        .disabled(libraryStore.isPerformingDeletion)
                    }
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") {
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .foregroundStyle(.white)
                    .disabled(libraryStore.isPerformingDeletion)
                }
            }
            .onAppear {
                reloadQueuedAssets()
            }
            .onChange(of: libraryStore.trashQueueOrder) { _, _ in
                reloadQueuedAssets()
            }
            .onChange(of: libraryStore.libraryChangeRevision) { _, _ in
                reloadQueuedAssets()
            }
            .sheet(
                isPresented: Binding(
                    get: { videoToShrink != nil },
                    set: { if !$0 { videoToShrink = nil } }
                )
            ) {
                if let video = videoToShrink {
                    VideoCompressSheet(asset: video, libraryStore: libraryStore)
                }
            }
            .confirmationDialog(
                "Remove all \(queuedAssets.count) items from Trash Queue?",
                isPresented: $showClearQueueConfirmation,
                titleVisibility: .visible
            ) {
                Button("Keep All Items") {
                    HapticsManager.shared.buttonTap()
                    withAnimation(.easeInOut(duration: 0.2)) {
                        libraryStore.clearTrashQueue()
                        queuedAssets = []
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Nothing will be deleted from your Photo Library.")
            }
            .alert(
                "Deletion Failed",
                isPresented: Binding(
                    get: { errorMessage != nil },
                    set: { if !$0 { errorMessage = nil } }
                )
            ) {
                Button("OK", role: .cancel) {
                    errorMessage = nil
                }
            } message: {
                Text(errorMessage ?? "An unexpected error occurred while deleting your photos.")
            }
        }
        .preferredColorScheme(.dark)
    }

    // MARK: - Bottom Batch Delete Bar

    private var deleteActionFooter: some View {
        VStack(spacing: 8) {
            Button {
                executeBatchDeletion()
            } label: {
                HStack(spacing: 8) {
                    if libraryStore.isPerformingDeletion {
                        ProgressView()
                            .tint(.white)
                    } else {
                        Image(systemName: "trash.fill")
                            .font(.body.weight(.bold))
                    }

                    Text(deleteButtonTitle)
                        .font(.headline.weight(.bold))
                        .monospacedDigit()
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .background(
                    Color(red: 0.92, green: 0.22, blue: 0.28),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                )
            }
            .buttonStyle(.plain)
            .disabled(queuedAssets.isEmpty || libraryStore.isPerformingDeletion)

            Text("Deleted items move to iOS Recently Deleted for 30 days.")
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.5))
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 10)
        .background(
            Color.black.opacity(0.92)
                .background(.ultraThinMaterial)
                .ignoresSafeArea(edges: .bottom)
        )
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 0.75)
        }
    }

    private var deleteButtonTitle: String {
        if libraryStore.isPerformingDeletion {
            return "Deleting…"
        }
        let count = queuedAssets.count
        let noun = count == 1 ? "Item" : "Items"
        if libraryStore.trashQueueTotalBytes > 0 {
            return "Delete \(count) \(noun) • Free \(ByteSizeFormatter.format(libraryStore.trashQueueTotalBytes))"
        }
        return "Delete \(count) \(noun)"
    }

    // MARK: - Actions

    private func reloadQueuedAssets() {
        queuedAssets = libraryStore.fetchQueuedTrashAssets()
    }

    private func unqueueAsset(_ asset: PHAsset) {
        guard !libraryStore.isPerformingDeletion else { return }
        HapticsManager.shared.buttonTap()
        let id = asset.localIdentifier
        withAnimation(.easeInOut(duration: 0.18)) {
            queuedAssets.removeAll { $0.localIdentifier == id }
        }
        libraryStore.removeFromTrashQueue(assetID: id)
    }

    private func executeBatchDeletion() {
        guard !queuedAssets.isEmpty, !libraryStore.isPerformingDeletion else { return }
        Task {
            let outcome = await libraryStore.deleteQueuedTrashAssets()
            switch outcome {
            case .deleted(let count, let bytesFreed, _, let shrunkCleared):
                queuedAssets = []
                victoryPayload = TrashVictoryPayload(
                    itemCount: count,
                    bytesReclaimed: bytesFreed,
                    shrunkOriginalsCleared: shrunkCleared
                )
            case .nothingToDelete:
                dismiss()
            case .cancelled:
                break
            case .failed(let reason):
                errorMessage = reason
            }
        }
    }
}
