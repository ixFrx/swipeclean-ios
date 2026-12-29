import Photos
import SwiftUI

private struct TrashVictoryPayload: Equatable {
    let itemCount: Int
    let bytesReclaimed: Int64
    let shrunkOriginalsCleared: Int
}

/// Review grid displaying all items queued for deletion with live total size,
/// tap-to-keep restore, video Shrink shortcut, SweepBot v2 active sweeping & victory celebration,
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

    private var breakdownSubtitle: String {
        let photos = queuedAssets.filter { $0.mediaType == .image }.count
        let videos = queuedAssets.filter { $0.mediaType == .video }.count
        var parts: [String] = []
        if photos > 0 { parts.append("\(photos) \(photos == 1 ? "photo" : "photos")") }
        if videos > 0 { parts.append("\(videos) \(videos == 1 ? "video" : "videos")") }
        if libraryStore.trashQueueTotalBytes > 0 { parts.append(ByteSizeFormatter.format(libraryStore.trashQueueTotalBytes)) }
        return parts.isEmpty ? "No items queued" : parts.joined(separator: " · ")
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                if queuedAssets.isEmpty && victoryPayload == nil {
                    ContentUnavailableView(
                        "Trash Queue Empty",
                        systemImage: "trash",
                        description: Text("Swipe left or select items in any Grid or Wave to queue them here for one-tap batch deletion.")
                    )
                    .foregroundStyle(.white)
                } else {
                    VStack(spacing: 0) {
                        HStack(spacing: 8) {
                            Image(systemName: "hand.tap").font(.caption).foregroundStyle(.white.opacity(0.6))
                            Text("Tap item to keep • Purple shrinks videos")
                                .font(.caption).foregroundStyle(.white.opacity(0.62)).lineLimit(1)
                            Spacer()
                            Text(breakdownSubtitle)
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .foregroundStyle(.white.opacity(0.84)).lineLimit(1)
                        }
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        .background(Color(red: 0.07, green: 0.07, blue: 0.08))

                        GeometryReader { geo in
                            let side = max(1, (geo.size.width - gridSpacing * CGFloat(columnCount - 1)) / CGFloat(columnCount))
                            let columns = Array(repeating: GridItem(.fixed(side), spacing: gridSpacing), count: columnCount)

                            ScrollView {
                                LazyVGrid(columns: columns, spacing: gridSpacing) {
                                    ForEach(queuedAssets, id: \.localIdentifier) { asset in
                                        TrashThumbnailCell(
                                            asset: asset,
                                            sideLength: side,
                                            fileSizeBytes: libraryStore.cachedFileSize(for: asset.localIdentifier),
                                            onRestore: { unqueueAsset(asset) },
                                            onShrinkVideo: asset.mediaType == .video ? { videoToShrink = asset } : nil
                                        )
                                    }
                                }
                                .padding(.bottom, 16)
                            }
                        }
                    }
                    .safeAreaInset(edge: .bottom) { deleteActionFooter }
                }

                if libraryStore.isPerformingDeletion {
                    SweepBotActiveOverlay(
                        title: "Sweeping Trash Queue…",
                        subtitle: "Confirm deletion in Apple Photos to clear selected items."
                    )
                    .transition(.opacity).zIndex(100)
                }

                if let victory = victoryPayload {
                    SweepBotCelebrationOverlay(
                        bytesReclaimed: victory.bytesReclaimed,
                        itemCount: victory.itemCount,
                        shrunkOriginalsCleared: victory.shrunkOriginalsCleared
                    ) {
                        victoryPayload = nil
                        dismiss()
                    }
                    .transition(.opacity).zIndex(200)
                }
            }
            .animation(.easeInOut(duration: 0.22), value: libraryStore.isPerformingDeletion)
            .animation(.easeInOut(duration: 0.24), value: victoryPayload != nil)
            .navigationTitle("Trash Queue")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Color.black, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar((libraryStore.isPerformingDeletion || victoryPayload != nil) ? .hidden : .visible, for: .navigationBar)
            .interactiveDismissDisabled(libraryStore.isPerformingDeletion || victoryPayload != nil)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !queuedAssets.isEmpty {
                        Button("Keep All") { showClearQueueConfirmation = true }
                            .foregroundStyle(.white.opacity(0.82))
                            .disabled(libraryStore.isPerformingDeletion)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .fontWeight(.semibold).foregroundStyle(.white)
                        .disabled(libraryStore.isPerformingDeletion)
                }
            }
            .onAppear { reloadQueuedAssets() }
            .onChange(of: libraryStore.trashQueueOrder) { _, _ in reloadQueuedAssets() }
            .onChange(of: libraryStore.libraryChangeRevision) { _, _ in reloadQueuedAssets() }
            .sheet(isPresented: Binding(get: { videoToShrink != nil }, set: { if !$0 { videoToShrink = nil } })) {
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
            .alert("Deletion Failed", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("OK", role: .cancel) { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "An unexpected error occurred.")
            }
        }
        .preferredColorScheme(.dark)
    }

    private var deleteActionFooter: some View {
        VStack(spacing: 8) {
            Button { executeBatchDeletion() } label: {
                HStack(spacing: 8) {
                    if libraryStore.isPerformingDeletion { ProgressView().tint(.white) }
                    else { Image(systemName: "trash.fill").font(.body.weight(.bold)) }
                    Text(deleteButtonTitle).font(.headline.weight(.bold)).monospacedDigit()
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity).padding(.vertical, 16)
                .background(OLEDTheme.coralAccent, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(queuedAssets.isEmpty || libraryStore.isPerformingDeletion)

            Text("Deleted items move to iOS Recently Deleted for 30 days.")
                .font(.caption2).foregroundStyle(.white.opacity(0.5))
        }
        .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 10)
        .background(Color.black.opacity(0.92).background(.ultraThinMaterial).ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) { Rectangle().fill(OLEDTheme.hairline).frame(height: 0.75) }
    }

    private var deleteButtonTitle: String {
        if libraryStore.isPerformingDeletion { return "Deleting…" }
        let count = queuedAssets.count
        let noun = count == 1 ? "Item" : "Items"
        if libraryStore.trashQueueTotalBytes > 0 {
            return "Delete \(count) \(noun) • Free \(ByteSizeFormatter.format(libraryStore.trashQueueTotalBytes))"
        }
        return "Delete \(count) \(noun)"
    }

    private func reloadQueuedAssets() { queuedAssets = libraryStore.fetchQueuedTrashAssets() }

    private func unqueueAsset(_ asset: PHAsset) {
        guard !libraryStore.isPerformingDeletion else { return }
        HapticsManager.shared.buttonTap()
        let id = asset.localIdentifier
        withAnimation(.easeInOut(duration: 0.18)) { queuedAssets.removeAll { $0.localIdentifier == id } }
        libraryStore.removeFromTrashQueue(assetID: id)
    }

    private func executeBatchDeletion() {
        guard !queuedAssets.isEmpty, !libraryStore.isPerformingDeletion else { return }
        Task {
            let outcome = await libraryStore.deleteQueuedTrashAssets()
            switch outcome {
            case .deleted(let count, let bytesFreed, _, let shrunkCleared):
                queuedAssets = []
                victoryPayload = TrashVictoryPayload(itemCount: count, bytesReclaimed: bytesFreed, shrunkOriginalsCleared: shrunkCleared)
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

struct TrashThumbnailCell: View {
    let asset: PHAsset
    let sideLength: CGFloat
    let fileSizeBytes: Int64?
    let onRestore: () -> Void
    let onShrinkVideo: (() -> Void)?

    @Environment(\.displayScale) private var displayScale
    @State private var thumbnail: UIImage?
    @State private var requestID: PHImageRequestID = PHInvalidImageRequestID
    @State private var loadedKey: String = ""

    private var targetPixelSize: CGSize {
        MediaCacheManager.pixelSize(for: CGSize(width: sideLength, height: sideLength), displayScale: displayScale)
    }

    private var requestKey: String {
        "\(asset.localIdentifier)|\(Int(targetPixelSize.width))x\(Int(targetPixelSize.height))"
    }

    var body: some View {
        ZStack {
            Button(action: onRestore) {
                ZStack {
                    Color(red: 0.11, green: 0.11, blue: 0.13)
                    if let thumbnail {
                        Image(uiImage: thumbnail).resizable().aspectRatio(contentMode: .fill)
                            .frame(width: sideLength, height: sideLength).clipped()
                    } else {
                        ProgressView().controlSize(.mini).tint(.white.opacity(0.45))
                    }
                }
                .frame(width: sideLength, height: sideLength).clipped().contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            VStack {
                HStack(spacing: 4) {
                    if asset.mediaType == .video, let onShrinkVideo {
                        Button { HapticsManager.shared.buttonTap(); onShrinkVideo() } label: {
                            Image(systemName: "arrow.down.right.and.arrow.up.left")
                                .font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                                .padding(6).background(OLEDTheme.violetAccent.opacity(0.92), in: Circle())
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer()
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 19, weight: .semibold)).symbolRenderingMode(.palette)
                        .foregroundStyle(.white, Color.black.opacity(0.68)).allowsHitTesting(false)
                }
                .padding(5)

                Spacer()

                HStack(spacing: 4) {
                    if let bytes = fileSizeBytes, bytes > 0 {
                        Text(ByteSizeFormatter.format(bytes))
                            .font(.system(size: 9.5, weight: .bold, design: .rounded).monospacedDigit())
                            .foregroundStyle(.white).padding(.horizontal, 5).padding(.vertical, 2)
                            .background(Color.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    }
                    Spacer()
                    if asset.mediaType == .video {
                        Text(ByteSizeFormatter.formatDuration(asset.duration))
                            .font(.system(size: 9.5, weight: .semibold, design: .rounded).monospacedDigit())
                            .foregroundStyle(.white).padding(.horizontal, 5).padding(.vertical, 2)
                            .background(Color.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    }
                }
                .padding(5).allowsHitTesting(false)
            }
        }
        .frame(width: sideLength, height: sideLength).clipped()
        .onAppear { loadThumb() }
        .onChange(of: requestKey) { _, _ in loadThumb() }
        .onDisappear { cancelThumb() }
    }

    private func loadThumb() {
        let key = requestKey
        guard key != loadedKey, targetPixelSize.width > 1, targetPixelSize.height > 1 else { return }
        cancelThumb(); loadedKey = key
        requestID = MediaCacheManager.shared.requestGridThumbnail(for: asset, targetPixelSize: targetPixelSize) { img in
            guard loadedKey == key else { return }
            if let img { thumbnail = img }
        }
    }

    private func cancelThumb() {
        if requestID != PHInvalidImageRequestID {
            MediaCacheManager.shared.cancelRequest(requestID)
            requestID = PHInvalidImageRequestID
        }
    }
}
