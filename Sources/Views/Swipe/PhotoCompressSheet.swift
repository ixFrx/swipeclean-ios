import Photos
import SwiftUI

/// Single-photo & ProRAW Hardware HEIC Shrink bottom sheet with 3 Smart Cap presets,
/// amber Live Photo warning badge, live progress + Cancel, Before → After savings summary,
/// metadata & album preservation, and one-tap Queue Original for Trash.
struct PhotoCompressSheet: View {
    let asset: PHAsset
    let libraryStore: PhotoLibraryStore
    let targetAlbumID: String?
    let onOriginalQueued: (() -> Void)?

    @Environment(\.dismiss) private var dismiss

    @State private var specs: PhotoSourceSpecs?
    @State private var selectedPreset: PhotoShrinkPreset = .visualMatch
    @State private var phase: SheetPhase = .loadingSpecs
    @State private var queuedOriginal = false
    @State private var cancellationHandle = CompressionCancellationHandle()
    @State private var activeTask: Task<Void, Never>?

    private enum SheetPhase {
        case loadingSpecs
        case ready
        case downloading(Double)
        case encoding
        case saving
        case completed(originalBytes: Int64, compressedBytes: Int64, outWidth: Int, outHeight: Int)
        case skipped(reason: String, originalBytes: Int64, attemptedBytes: Int64?)
        case failed(String)

        var isRunning: Bool {
            switch self {
            case .downloading, .encoding, .saving:
                return true
            default:
                return false
            }
        }
    }

    init(
        asset: PHAsset,
        libraryStore: PhotoLibraryStore,
        targetAlbumID: String? = nil,
        onOriginalQueued: (() -> Void)? = nil
    ) {
        self.asset = asset
        self.libraryStore = libraryStore
        self.targetAlbumID = targetAlbumID
        self.onOriginalQueued = onOriginalQueued
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 18) {
                        sourceSpecsCard

                        if specs?.isLivePhoto == true || asset.mediaSubtypes.contains(.photoLive) {
                            livePhotoWarningBanner
                        }

                        switch phase {
                        case .loadingSpecs:
                            HStack(spacing: 12) {
                                ProgressView().tint(.white)
                                Text("Inspecting photo format…")
                                    .font(.subheadline)
                                    .foregroundStyle(.white.opacity(0.68))
                            }
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 28)

                        case .ready:
                            presetSelectionSection
                            startCompressButton

                        case .downloading(let progress):
                            progressSection(
                                title: "Downloading from iCloud…",
                                subtitle: "Fetching full-resolution image before hardware HEIC encoding",
                                progress: progress
                            )

                        case .encoding:
                            progressSection(
                                title: "Encoding Display P3 HEIC…",
                                subtitle: "Preserving EXIF metadata, GPS location, wide color & orientation",
                                progress: nil
                            )

                        case .saving:
                            progressSection(
                                title: "Saving to Photo Library…",
                                subtitle: "Restoring capture date, location, favorite status & albums",
                                progress: 1.0
                            )

                        case .completed(let origBytes, let compBytes, let outW, let outH):
                            completedSection(
                                originalBytes: origBytes,
                                compressedBytes: compBytes,
                                outWidth: outW,
                                outHeight: outH
                            )

                        case .skipped(let reason, let origBytes, let attemptedBytes):
                            skippedSection(
                                reason: reason,
                                originalBytes: origBytes,
                                attemptedBytes: attemptedBytes
                            )

                        case .failed(let message):
                            failedSection(message: message)
                        }
                    }
                    .padding(18)
                }
            }
            .navigationTitle(specs?.isRAW == true ? "Shrink ProRAW / RAW" : "Shrink Photo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Color.black, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(phase.isRunning ? "Cancel" : "Done") {
                        if phase.isRunning {
                            cancelCompression()
                        } else {
                            dismiss()
                        }
                    }
                    .fontWeight(.semibold)
                    .foregroundStyle(.white)
                }
            }
        }
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled(phase.isRunning)
        .task {
            await loadSpecs()
        }
        .onDisappear {
            cancellationHandle.cancel()
            activeTask?.cancel()
        }
    }

    // MARK: - Source Card & Live Photo Warning

    private var sourceSpecsCard: some View {
        let isRAW = specs?.isRAW == true
        let accent = isRAW
            ? Color(red: 1.0, green: 0.72, blue: 0.24)
            : Color(red: 0.26, green: 0.86, blue: 0.76)

        return HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(accent.opacity(0.20))
                    .frame(width: 48, height: 48)
                Image(systemName: isRAW ? "camera.aperture" : "photo.fill")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(accent)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text("Source Photo")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.55))

                    if isRAW {
                        Text("RAW")
                            .font(.system(size: 9.5, weight: .heavy))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color(red: 1.0, green: 0.76, blue: 0.28), in: Capsule())
                    }
                }

                if let specs {
                    Text(specs.summaryLine)
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .foregroundStyle(.white)
                } else {
                    Text("\(asset.pixelWidth)×\(asset.pixelHeight)")
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .foregroundStyle(.white)
                }

                Text("Display P3 HEIC • Never upscales • Keeps date, GPS & albums")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.56))
            }

            Spacer()
        }
        .padding(14)
        .background(Color(red: 0.09, green: 0.09, blue: 0.11), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(accent.opacity(isRAW ? 0.38 : 0.14), lineWidth: 1)
        )
    }

    private var livePhotoWarningBanner: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "livephoto.badge.automatic")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(Color(red: 1.0, green: 0.76, blue: 0.26))
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 2) {
                Text("Live Photo Notice")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Color(red: 1.0, green: 0.80, blue: 0.34))
                Text("Shrinking converts this copy to a high-efficiency still HEIC photo (motion clip is not kept in the compressed copy). The original Live Photo stays safe unless you queue it for Trash.")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.72))
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(red: 1.0, green: 0.72, blue: 0.22).opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color(red: 1.0, green: 0.76, blue: 0.26).opacity(0.38), lineWidth: 1)
        )
    }

    // MARK: - Presets

    private var presetSelectionSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("HEIC Smart Cap Preset")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.white.opacity(0.65))

            ForEach(PhotoShrinkPreset.allCases) { preset in
                let isSelected = selectedPreset == preset
                Button {
                    HapticsManager.shared.buttonTap()
                    selectedPreset = preset
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .font(.title3)
                            .foregroundStyle(
                                isSelected ? Color(red: 0.26, green: 0.88, blue: 0.76) : .white.opacity(0.32)
                            )

                        VStack(alignment: .leading, spacing: 3) {
                            Text(preset.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                            Text(preset.subtitle)
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.60))
                        }

                        Spacer(minLength: 0)
                    }
                    .padding(14)
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(
                                isSelected
                                    ? Color(red: 0.18, green: 0.84, blue: 0.72).opacity(0.14)
                                    : Color(red: 0.09, green: 0.09, blue: 0.11)
                            )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(
                                isSelected
                                    ? Color(red: 0.26, green: 0.88, blue: 0.76).opacity(0.65)
                                    : Color.white.opacity(0.08),
                                lineWidth: 1
                            )
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var startCompressButton: some View {
        Button {
            startCompression()
        } label: {
            Label("Shrink & Save HEIC Copy", systemImage: "sparkles")
                .font(.headline.weight(.bold))
                .foregroundStyle(.black)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .padding(.top, 2)
    }

    // MARK: - Progress, Completed, Skipped & Error States

    private func progressSection(title: String, subtitle: String, progress: Double?) -> some View {
        VStack(spacing: 16) {
            VStack(spacing: 10) {
                HStack {
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(.white)
                    Spacer()
                    if let progress {
                        Text("\(Int(min(max(progress, 0), 1) * 100))%")
                            .font(.subheadline.weight(.bold).monospacedDigit())
                            .foregroundStyle(Color(red: 0.26, green: 0.88, blue: 0.76))
                    } else {
                        ProgressView()
                            .controlSize(.small)
                            .tint(Color(red: 0.26, green: 0.88, blue: 0.76))
                    }
                }

                if let progress {
                    ProgressView(value: min(max(progress, 0), 1))
                        .tint(Color(red: 0.26, green: 0.88, blue: 0.76))
                }

                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.60))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(16)
            .background(Color(red: 0.09, green: 0.09, blue: 0.11), in: RoundedRectangle(cornerRadius: 18, style: .continuous))

            Button(role: .destructive) {
                cancelCompression()
            } label: {
                Text("Cancel")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color(red: 1.0, green: 0.36, blue: 0.40))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(Color(red: 1.0, green: 0.25, blue: 0.31).opacity(0.14), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
        }
    }

    private func completedSection(
        originalBytes: Int64,
        compressedBytes: Int64,
        outWidth: Int,
        outHeight: Int
    ) -> some View {
        let saved = max(0, originalBytes - compressedBytes)
        let pct = originalBytes > 0 ? Int((Double(saved) / Double(originalBytes) * 100.0).rounded()) : 0
        let alreadyInTrash = libraryStore.trashQueueSet.contains(asset.localIdentifier) || queuedOriginal

        return VStack(spacing: 16) {
            VStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 40))
                    .foregroundStyle(Color(red: 0.20, green: 0.86, blue: 0.48))

                Text("Compressed HEIC Saved!")
                    .font(.title3.bold())
                    .foregroundStyle(.white)

                Text("\(ByteSizeFormatter.format(originalBytes)) → \(ByteSizeFormatter.format(compressedBytes))")
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(.white)

                HStack(spacing: 8) {
                    Text("Saved \(ByteSizeFormatter.format(saved)) (\(pct)%)")
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .foregroundStyle(Color(red: 0.20, green: 0.86, blue: 0.48))
                    if outWidth > 0 && outHeight > 0 {
                        Text("•")
                            .foregroundStyle(.white.opacity(0.35))
                        Text("\(outWidth)×\(outHeight)")
                            .font(.caption.monospacedDigit().weight(.medium))
                            .foregroundStyle(.white.opacity(0.78))
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .padding(18)
            .background(Color(red: 0.09, green: 0.11, blue: 0.10), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color(red: 0.20, green: 0.86, blue: 0.48).opacity(0.35), lineWidth: 1)
            )

            if alreadyInTrash {
                HStack(spacing: 8) {
                    Image(systemName: "trash.fill")
                        .foregroundStyle(Color(red: 1.0, green: 0.36, blue: 0.40))
                    Text("Original photo is queued in Trash Queue for batch deletion.")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.white.opacity(0.75))
                }
                .padding(12)
                .frame(maxWidth: .infinity)
                .background(Color(red: 0.12, green: 0.09, blue: 0.10), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            } else {
                Button {
                    HapticsManager.shared.buttonTap()
                    libraryStore.queueAssetsForTrash([asset.localIdentifier])
                    queuedOriginal = true
                    onOriginalQueued?()
                } label: {
                    Label("Queue Original for Trash", systemImage: "trash.fill")
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 15)
                        .background(Color(red: 0.92, green: 0.22, blue: 0.28), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .buttonStyle(.plain)
            }

            Button {
                dismiss()
            } label: {
                Text("Done")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
        }
    }

    private func skippedSection(reason: String, originalBytes: Int64, attemptedBytes: Int64?) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 36))
                .foregroundStyle(Color(red: 0.35, green: 0.62, blue: 1.0))

            Text(reason)
                .font(.headline)
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)

            if let attemptedBytes, attemptedBytes > 0 {
                Text("The \(selectedPreset.shortTitle) HEIC output (\(ByteSizeFormatter.format(attemptedBytes))) did not save at least 10% over the original (\(ByteSizeFormatter.format(originalBytes))), so nothing was saved.")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.68))
                    .multilineTextAlignment(.center)
            } else {
                Text("This photo is already stored cleanly as a compact HEIC image.")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.68))
                    .multilineTextAlignment(.center)
            }

            Button {
                phase = .ready
            } label: {
                Text("Try Another Preset")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
        }
        .padding(18)
        .background(Color(red: 0.09, green: 0.09, blue: 0.11), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func failedSection(message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 34))
                .foregroundStyle(Color(red: 1.0, green: 0.56, blue: 0.24))

            Text("Compression Failed")
                .font(.headline)
                .foregroundStyle(.white)

            Text(message)
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.68))
                .multilineTextAlignment(.center)

            Button {
                phase = .ready
            } label: {
                Text("Try Again")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
        }
        .padding(18)
        .background(Color(red: 0.09, green: 0.09, blue: 0.11), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    // MARK: - Actions

    private func loadSpecs() async {
        let knownBytes = libraryStore.cachedFileSize(for: asset.localIdentifier)
        let loaded = await PhotoCompressorService.inspectSpecs(for: asset, knownByteSize: knownBytes)
        specs = loaded
        if loaded.isRAW {
            selectedPreset = .visualMatch
        } else if loaded.longEdge > 4032 {
            selectedPreset = .balanced12MP
        } else if asset.mediaSubtypes.contains(.photoScreenshot) {
            selectedPreset = .spaceSaver2_5K
        } else {
            selectedPreset = .visualMatch
        }
        phase = .ready
    }

    private func startCompression() {
        HapticsManager.shared.buttonTap()
        cancellationHandle = CompressionCancellationHandle()
        phase = .encoding

        let preset = selectedPreset
        let knownBytes = specs?.fileSizeBytes ?? libraryStore.cachedFileSize(for: asset.localIdentifier) ?? 0
        let handle = cancellationHandle

        activeTask = Task {
            do {
                let result = try await PhotoCompressorService.compressAndSave(
                    phAsset: asset,
                    preset: preset,
                    includeLivePhotos: true, // Explicit single-photo action with visible Live Photo warning
                    targetAlbumID: targetAlbumID,
                    knownOriginalBytes: knownBytes,
                    cancellation: handle
                ) { progress in
                    Task { @MainActor in
                        switch progress {
                        case .downloadingFromCloud(let p):
                            phase = .downloading(p)
                        case .encoding:
                            phase = .encoding
                        case .savingToLibrary:
                            phase = .saving
                        }
                    }
                }

                switch result {
                case .saved(let origBytes, let compBytes, let outW, let outH):
                    let saved = max(0, origBytes - compBytes)
                    libraryStore.recordCompressionSaved(
                        originalAssetID: asset.localIdentifier,
                        bytesSaved: saved
                    )
                    HapticsManager.shared.deletionSucceeded()
                    phase = .completed(
                        originalBytes: origBytes,
                        compressedBytes: compBytes,
                        outWidth: outW,
                        outHeight: outH
                    )

                case .skipped(let reason, let origBytes, let attemptedBytes):
                    phase = .skipped(
                        reason: reason,
                        originalBytes: origBytes,
                        attemptedBytes: attemptedBytes
                    )
                }
            } catch is CancellationError {
                phase = .ready
            } catch {
                HapticsManager.shared.deletionFailed()
                phase = .failed(error.localizedDescription)
            }
        }
    }

    private func cancelCompression() {
        HapticsManager.shared.buttonTap()
        cancellationHandle.cancel()
        activeTask?.cancel()
        activeTask = nil
        phase = .ready
    }
}
