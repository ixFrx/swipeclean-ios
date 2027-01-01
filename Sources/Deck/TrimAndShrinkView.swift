import AVFoundation
import CoreMedia
import ImageIO
import Photos
import SwiftUI
import UniformTypeIdentifiers
import os

// MARK: - Full-Resolution Single Video Frame Grabber

private struct SendableFramePHAssetBox: @unchecked Sendable {
    let asset: PHAsset
}

private struct SendableFrameAVAssetBox: @unchecked Sendable {
    let avAsset: AVAsset
}

enum VideoFrameGrabError: LocalizedError, Sendable {
    case unavailableVideoAsset
    case failedToExtractFrame
    case failedToEncodeImage

    var errorDescription: String? {
        switch self {
        case .unavailableVideoAsset:
            return L10n.pick("Video isn't ready yet — wait a moment or check iCloud connection.", ar: "الفيديو غير جاهز بعد — انتظر لحظة أو تحقق من اتصال iCloud.")
        case .failedToExtractFrame:
            return L10n.pick("Could not extract a full-resolution frame at this timestamp.", ar: "تعذر استخراج لقطة كاملة الدقة عند هذا التوقيت.")
        case .failedToEncodeImage:
            return L10n.pick("Could not encode the captured frame to HEIC/JPEG.", ar: "تعذر حفظ اللقطة بصيغة HEIC/JPEG.")
        }
    }
}

/// Extracts an exact, full-resolution video frame at zero time tolerance (`appliesPreferredTrackTransform = true`)
/// and saves it to Apple Photos preserving the original video's `creationDate` and `location`.
enum VideoFrameGrabber {
    @discardableResult
    static func grabAndSaveFrame(
        from phAsset: PHAsset,
        avAsset: AVAsset? = nil,
        at timeSeconds: Double
    ) async throws -> String? {
        let resolvedAVBox: SendableFrameAVAssetBox
        if let avAsset {
            resolvedAVBox = SendableFrameAVAssetBox(avAsset: avAsset)
        } else {
            resolvedAVBox = try await requestHighQualityAVAsset(for: phAsset)
        }

        let safeSeconds: Double = (timeSeconds.isFinite && timeSeconds >= 0) ? timeSeconds : 0
        let cgImage: CGImage = try await extractCGImage(from: resolvedAVBox.avAsset, atSeconds: safeSeconds)

        let tempFileURL: URL = try await Task.detached(priority: .userInitiated) {
            try writeCGImageToTempFile(cgImage)
        }.value
        defer { try? FileManager.default.removeItem(at: tempFileURL) }

        return try await PhotoAlbumPreserver.saveMediaToLibrary(
            fileURL: tempFileURL,
            resourceType: .photo,
            originalCreationDate: phAsset.creationDate,
            originalLocation: phAsset.location,
            originalIsFavorite: false,
            modifiableAlbumIDs: []
        )
    }

    private final class FrameRequestGate: @unchecked Sendable {
        struct State: Sendable {
            var continuation: CheckedContinuation<SendableFrameAVAssetBox, Error>?
            var requestID: PHImageRequestID = PHInvalidImageRequestID
            var isFinished = false
        }

        private let lock = OSAllocatedUnfairLock(initialState: State())

        func install(_ cont: CheckedContinuation<SendableFrameAVAssetBox, Error>) -> Bool {
            let alreadyFinished: Bool = lock.withLock { state in
                if state.isFinished { return true }
                state.continuation = cont
                return false
            }
            if alreadyFinished {
                cont.resume(throwing: CancellationError())
                return false
            }
            return true
        }

        func installRequestID(_ id: PHImageRequestID) {
            let cancelNow: Bool = lock.withLock { state in
                if state.isFinished { return true }
                state.requestID = id
                return false
            }
            if cancelNow && id != PHInvalidImageRequestID {
                PHImageManager.default().cancelImageRequest(id)
            }
        }

        func finish(_ result: Result<SendableFrameAVAssetBox, Error>) {
            let cont: CheckedContinuation<SendableFrameAVAssetBox, Error>? = lock.withLock { state in
                guard !state.isFinished else { return nil }
                state.isFinished = true
                state.requestID = PHInvalidImageRequestID
                let c = state.continuation
                state.continuation = nil
                return c
            }
            guard let cont else { return }
            switch result {
            case .success(let avBox): cont.resume(returning: avBox)
            case .failure(let err): cont.resume(throwing: err)
            }
        }

        func cancel() {
            let (cont, id): (CheckedContinuation<SendableFrameAVAssetBox, Error>?, PHImageRequestID) = lock.withLock { state in
                let reqID = state.requestID
                state.requestID = PHInvalidImageRequestID
                guard !state.isFinished else { return (nil, reqID) }
                state.isFinished = true
                let c = state.continuation
                state.continuation = nil
                return (c, reqID)
            }
            if id != PHInvalidImageRequestID {
                PHImageManager.default().cancelImageRequest(id)
            }
            cont?.resume(throwing: CancellationError())
        }
    }

    private static func requestHighQualityAVAsset(for phAsset: PHAsset) async throws -> SendableFrameAVAssetBox {
        let box = SendableFramePHAssetBox(asset: phAsset)
        let gate = FrameRequestGate()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard gate.install(continuation) else { return }

                let options = PHVideoRequestOptions()
                options.version = .current
                options.deliveryMode = .highQualityFormat
                options.isNetworkAccessAllowed = true

                let reqID = PHImageManager.default().requestAVAsset(forVideo: box.asset, options: options) { avAsset, _, info in
                    if (info?[PHImageCancelledKey] as? Bool) == true {
                        gate.finish(.failure(CancellationError()))
                        return
                    }
                    if let avAsset {
                        gate.finish(.success(SendableFrameAVAssetBox(avAsset: avAsset)))
                    } else if let err = info?[PHImageErrorKey] as? Error {
                        gate.finish(.failure(err))
                    } else {
                        gate.finish(.failure(VideoFrameGrabError.unavailableVideoAsset))
                    }
                }
                gate.installRequestID(reqID)
            }
        } onCancel: {
            gate.cancel()
        }
    }

    private static func extractCGImage(from avAsset: AVAsset, atSeconds seconds: Double) async throws -> CGImage {
        let generator = AVAssetImageGenerator(asset: avAsset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        generator.maximumSize = .zero

        var durationSeconds: Double = 0
        if let cm = try? await avAsset.load(.duration), cm.isNumeric && cm.seconds.isFinite && cm.seconds > 0 {
            durationSeconds = cm.seconds
        }

        let clampedSeconds: Double = durationSeconds > 0.04
            ? min(max(0, seconds), max(0, durationSeconds - 0.02))
            : max(0, seconds)
        let primaryTime = CMTime(seconds: clampedSeconds, preferredTimescale: 600)

        do {
            let result = try await generator.image(at: primaryTime)
            return result.image
        } catch {
            // Retry slightly earlier if exact EOF frame boundary refused decoding
            let fallbackSeconds = max(0, clampedSeconds - 0.08)
            let fallbackTime = CMTime(seconds: fallbackSeconds, preferredTimescale: 600)
            do {
                let result = try await generator.image(at: fallbackTime)
                return result.image
            } catch {
                throw VideoFrameGrabError.failedToExtractFrame
            }
        }
    }

    private nonisolated static func writeCGImageToTempFile(_ cgImage: CGImage) throws -> URL {
        let tempDir = FileManager.default.temporaryDirectory
        let heicURL = tempDir.appendingPathComponent("swipeclean_still_\(UUID().uuidString).heic")
        if let dest = CGImageDestinationCreateWithURL(heicURL as CFURL, UTType.heic.identifier as CFString, 1, nil) {
            let options: [CFString: Any] = [
                kCGImageDestinationLossyCompressionQuality: 0.92
            ]
            CGImageDestinationAddImage(dest, cgImage, options as CFDictionary)
            if CGImageDestinationFinalize(dest) {
                return heicURL
            }
            try? FileManager.default.removeItem(at: heicURL)
        }

        let jpegURL = tempDir.appendingPathComponent("swipeclean_still_\(UUID().uuidString).jpg")
        guard let jpegDest = CGImageDestinationCreateWithURL(jpegURL as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw VideoFrameGrabError.failedToEncodeImage
        }
        let options: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 0.94
        ]
        CGImageDestinationAddImage(jpegDest, cgImage, options as CFDictionary)
        guard CGImageDestinationFinalize(jpegDest) else {
            try? FileManager.default.removeItem(at: jpegURL)
            throw VideoFrameGrabError.failedToEncodeImage
        }
        return jpegURL
    }
}

// MARK: - Single-Video Trim + 60fps HEVC Shrink Sheet

private struct TrimPreviewPlayerView: UIViewRepresentable {
    let player: AVPlayer?
    func makeUIView(context: Context) -> HostView {
        let view = HostView()
        view.backgroundColor = .black
        view.playerLayer?.videoGravity = .resizeAspect
        return view
    }
    func updateUIView(_ uiView: HostView, context: Context) {
        if uiView.playerLayer?.player !== player { uiView.playerLayer?.player = player }
    }
    final class HostView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer? { layer as? AVPlayerLayer }
    }
}

struct VideoCompressSheet: View {
    let asset: PHAsset
    let libraryStore: PhotoLibraryStore
    let targetAlbumID: String?
    let onOriginalQueued: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var languageManager: AppLanguageManager

    @State private var specs: VideoSourceSpecs?
    @State private var selectedPreset: VideoCompressionPreset = .fullHD1080p
    @State private var phase: SheetPhase = .loadingSpecs
    @State private var queuedOriginal = false
    @State private var cancellationHandle = CompressionCancellationHandle()
    @State private var activeTask: Task<Void, Never>?

    @State private var filmstrip: [UIImage] = []
    @State private var isLoadingFilmstrip = true
    @State private var trimStart: Double = 0
    @State private var trimEnd: Double = 1
    @State private var totalDuration: Double = 1
    @State private var previewPlayer: AVPlayer?
    @State private var isPlayingPreview = false
    @State private var playheadSeconds: Double = 0
    @State private var previewTimeObserver: Any?
    @State private var isGrabbingFrame = false
    @State private var frameToastMessage: String?
    @State private var frameToastIsError = false
    @State private var frameToastTask: Task<Void, Never>?

    private enum SheetPhase {
        case loadingSpecs, ready
        case downloading(Double)
        case transcoding(Double)
        case saving
        case completed(originalBytes: Int64, compressedBytes: Int64, preservedFPS: Double, originalDuration: TimeInterval, outputDuration: TimeInterval)
        case skipped(reason: String, originalBytes: Int64, attemptedBytes: Int64?)
        case failed(String)

        var isRunning: Bool {
            switch self {
            case .downloading, .transcoding, .saving: return true
            default: return false
            }
        }
    }

    init(asset: PHAsset, libraryStore: PhotoLibraryStore, targetAlbumID: String? = nil, onOriginalQueued: (() -> Void)? = nil) {
        self.asset = asset
        self.libraryStore = libraryStore
        self.targetAlbumID = targetAlbumID
        self.onOriginalQueued = onOriginalQueued
        let initialDur = max(asset.duration, 0.5)
        _totalDuration = State(initialValue: initialDur)
        _trimEnd = State(initialValue: initialDur)
    }

    private var isTrimmed: Bool { trimStart > 0.05 || trimEnd < (totalDuration - 0.05) }
    private var trimmedDuration: Double { max(0.5, trimEnd - trimStart) }

    var body: some View {
        let _ = languageManager.language
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 18) {
                        sourceSpecsCard
                        switch phase {
                        case .loadingSpecs:
                            HStack(spacing: 12) {
                                ProgressView().tint(.white)
                                Text(L10n.pick("Inspecting video stream…", ar: "جارٍ فحص الفيديو…")).font(.subheadline).foregroundStyle(.white.opacity(0.68))
                            }
                            .frame(maxWidth: .infinity).padding(.vertical, 28)

                        case .ready:
                            trimRangeSection
                            presetSelectionSection
                            Button { startCompression() } label: {
                                Label(
                                    isTrimmed
                                        ? L10n.pick("Trim, Shrink & Save Copy", ar: "قص وضغط وحفظ نسخة")
                                        : L10n.pick("Shrink & Save Copy", ar: "ضغط وحفظ نسخة"),
                                    systemImage: "sparkles"
                                )
                                    .font(.headline.weight(.bold)).foregroundStyle(.black)
                                    .frame(maxWidth: .infinity).padding(.vertical, 16)
                                    .background(Color.white, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            }
                            .buttonStyle(.plain)

                        case .downloading(let p):
                            progressView(
                                title: L10n.t("Downloading from iCloud…"),
                                subtitle: L10n.pick("Fetching full clip before hardware HEVC encode", ar: "جارٍ تنزيل المقطع الكامل قبل الضغط بـ HEVC"),
                                progress: p
                            )
                        case .transcoding(let p):
                            progressView(
                                title: isTrimmed
                                    ? L10n.t("Trimming & Shrinking…")
                                    : L10n.pick("Shrinking Video (HEVC)…", ar: "جارٍ ضغط الفيديو (HEVC)…"),
                                subtitle: specs?.isScreenRecording == true
                                    ? L10n.pick("Screen Recording UI HEVC profile active", ar: "وضع ضغط تسجيلات الشاشة HEVC نشط")
                                    : L10n.pick("Single-pass hardware encode • Native FPS preserved", ar: "ضغط عتادي سريع • يحافظ على الإطارات الأصلية"),
                                progress: p
                            )
                        case .saving:
                            progressView(
                                title: L10n.pick("Saving to Photo Library…", ar: "جارٍ الحفظ في مكتبة الصور…"),
                                subtitle: L10n.pick("Preserving date, GPS, favorites & albums", ar: "يحافظ على التاريخ والموقع والمفضلة والألبومات"),
                                progress: 1.0
                            )
                        case .completed(let orig, let comp, let fps, let origDur, let outDur):
                            completedView(orig: orig, comp: comp, fps: fps, origDur: origDur, outDur: outDur)
                        case .skipped(let reason, let orig, let attempted):
                            skippedView(reason: reason, orig: orig, attempted: attempted)
                        case .failed(let msg):
                            failedView(message: msg)
                        }
                    }
                    .padding(18)
                }

                if let toast = frameToastMessage {
                    VStack {
                        HStack(spacing: 7) {
                            Image(systemName: frameToastIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(frameToastIsError ? OLEDTheme.amberAccent : OLEDTheme.emeraldAccent)
                            Text(toast)
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.white)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(Color.black.opacity(0.86), in: Capsule())
                        .overlay(
                            Capsule().strokeBorder(
                                (frameToastIsError ? OLEDTheme.amberAccent : OLEDTheme.emeraldAccent).opacity(0.45),
                                lineWidth: 1
                            )
                        )
                        .padding(.top, 10)
                        Spacer()
                    }
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .allowsHitTesting(false)
                }
            }
            .animation(.spring(response: 0.28, dampingFraction: 0.84), value: frameToastMessage)
            .navigationTitle(specs?.isScreenRecording == true ? L10n.pick("Shrink Recording", ar: "ضغط تسجيل الشاشة") : L10n.t("Trim & Shrink Video"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Color.black, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(phase.isRunning ? L10n.t("Cancel") : L10n.t("Done")) {
                        if phase.isRunning { cancelCompression() } else { dismiss() }
                    }
                    .fontWeight(.semibold).foregroundStyle(.white)
                }
            }
        }
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled(phase.isRunning)
        .task { await loadSpecsAndFilmstrip() }
        .onDisappear {
            frameToastTask?.cancel()
            teardownPreviewPlayer()
            cancellationHandle.cancel()
            activeTask?.cancel()
        }
    }

    private var sourceSpecsCard: some View {
        let isRec = specs?.isScreenRecording == true
        return HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill((isRec ? OLEDTheme.coralAccent : OLEDTheme.cyanAccent).opacity(0.20))
                    .frame(width: 48, height: 48)
                Image(systemName: isRec ? "record.circle.fill" : "arrow.down.right.and.arrow.up.left")
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(isRec ? OLEDTheme.coralAccent : OLEDTheme.cyanAccent)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(isRec
                    ? L10n.pick("Screen Recording (UI HEVC Optimized)", ar: "تسجيل شاشة (ضغط HEVC مخصص)")
                    : L10n.pick("Source Video", ar: "الفيديو الأصلي"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(isRec ? OLEDTheme.coralAccent : .white.opacity(0.55))
                Text(specs?.summaryLine ?? L10n.ltr("\(asset.pixelWidth)×\(asset.pixelHeight) • \(ByteSizeFormatter.formatDuration(asset.duration))"))
                    .font(.subheadline.weight(.bold).monospacedDigit())
                    .foregroundStyle(.white)
                Text(L10n.pick(
                    "Duration \(Self.formatPrecise(specs?.duration ?? asset.duration)) • Keeps metadata & albums",
                    ar: "المدة \(L10n.ltr(Self.formatPrecise(specs?.duration ?? asset.duration))) • يحافظ على البيانات والألبومات"
                ))
                    .font(.caption).foregroundStyle(.white.opacity(0.58))
            }
            Spacer()
        }
        .padding(14)
        .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))
    }

    private var trimRangeSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(L10n.pick("Trim Clip (Optional)", ar: "قص المقطع (اختياري)"), systemImage: "scissors")
                    .font(.footnote.weight(.semibold)).foregroundStyle(.white.opacity(0.75))
                Spacer()
                if isTrimmed {
                    Button(L10n.pick("Reset Trim", ar: "إلغاء القص")) {
                        HapticsManager.shared.buttonTap()
                        trimStart = 0; trimEnd = totalDuration; seekPreview(to: 0)
                        ensureValidPresetSelected(trimmed: false)
                    }
                    .font(.caption.weight(.bold)).foregroundStyle(OLEDTheme.cyanAccent).buttonStyle(.plain)
                }
            }

            if let player = previewPlayer {
                ZStack(alignment: .bottom) {
                    TrimPreviewPlayerView(player: player)
                        .frame(height: 160)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .onTapGesture { togglePreviewPlayback() }

                    HStack(spacing: 8) {
                        Button { grabCurrentFrame() } label: {
                            HStack(spacing: 5) {
                                if isGrabbingFrame {
                                    ProgressView().controlSize(.mini).tint(.white)
                                } else {
                                    Image(systemName: "camera.viewfinder").font(.caption2.weight(.bold))
                                }
                                Text(L10n.t("Grab Frame")).font(.caption2.weight(.bold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(.ultraThinMaterial, in: Capsule())
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.20), lineWidth: 0.7))
                        }
                        .buttonStyle(.plain)
                        .disabled(isGrabbingFrame)

                        Spacer()

                        Button { togglePreviewPlayback() } label: {
                            HStack(spacing: 5) {
                                Image(systemName: isPlayingPreview ? "pause.fill" : "play.fill").font(.caption2.weight(.bold))
                                Text(isPlayingPreview ? L10n.t("Pause") : L10n.pick("Preview Cut", ar: "معاينة القص")).font(.caption2.weight(.bold))
                            }
                            .foregroundStyle(.white).padding(.horizontal, 11).padding(.vertical, 6)
                            .background(.ultraThinMaterial, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(10)
                }
            } else {
                HStack {
                    Spacer()
                    Button { grabCurrentFrame() } label: {
                        HStack(spacing: 5) {
                            if isGrabbingFrame {
                                ProgressView().controlSize(.mini).tint(.white)
                            } else {
                                Image(systemName: "camera.viewfinder").font(.caption2.weight(.bold))
                            }
                            Text(L10n.t("Grab Frame")).font(.caption2.weight(.bold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(Color.white.opacity(0.12), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(isGrabbingFrame)
                }
            }

            TrimFilmstripSlider(
                thumbnails: filmstrip,
                isLoading: isLoadingFilmstrip,
                totalDuration: totalDuration,
                trimStart: $trimStart,
                trimEnd: $trimEnd,
                playheadSeconds: playheadSeconds,
                onScrubTime: { sec in pausePreview(); seekPreview(to: sec) }
            )
            .environment(\.layoutDirection, .leftToRight)
            .frame(height: 54)

            HStack {
                tsChip(L10n.t("START"), Self.formatPrecise(trimStart))
                Spacer()
                tsChip(L10n.t("NEW DURATION"), Self.formatPrecise(trimmedDuration), accent: true)
                Spacer()
                tsChip(L10n.t("END"), Self.formatPrecise(trimEnd))
            }
            .environment(\.layoutDirection, .leftToRight)
        }
        .padding(14)
        .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func tsChip(_ label: String, _ value: String, accent: Bool = false) -> some View {
        VStack(spacing: 2) {
            Text(label).font(.system(size: 9, weight: .bold)).tracking(L10n.isArabic ? 0 : 0.6).foregroundStyle(.white.opacity(0.45))
            Text(value).font(.caption.weight(.bold).monospacedDigit()).foregroundStyle(accent ? OLEDTheme.cyanAccent : .white)
        }
    }

    private var presetSelectionSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.pick("Output Resolution (Original FPS Preserved)", ar: "دقة الإخراج (مع الحفاظ على الإطارات الأصلية)"))
                .font(.footnote.weight(.semibold)).foregroundStyle(.white.opacity(0.65))
            if let specs {
                ForEach(VideoCompressionPreset.allCases) { preset in
                    let enabled = preset.isEnabled(for: specs, isTrimmed: isTrimmed, settings: libraryStore.compressionSettings)
                    let isSelected = selectedPreset == preset
                    Button {
                        guard enabled else { return }
                        HapticsManager.shared.buttonTap()
                        selectedPreset = preset
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .font(.title3)
                                .foregroundStyle(!enabled ? .white.opacity(0.18) : (isSelected ? OLEDTheme.cyanAccent : .white.opacity(0.35)))
                            VStack(alignment: .leading, spacing: 3) {
                                Text(L10n.pick("\(preset.title) • Keep Original FPS", ar: "\(preset.title) • إطارات أصلية"))
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(enabled ? .white : .white.opacity(0.35))
                                Text(enabled
                                    ? L10n.pick(
                                        "\(preset.bitrateLabel(for: specs, settings: libraryStore.compressionSettings)) • Keeps \(specs.formattedFPS)",
                                        ar: "\(preset.bitrateLabel(for: specs, settings: libraryStore.compressionSettings)) • يحافظ على \(specs.formattedFPS)"
                                    )
                                    : L10n.pick(
                                        "Source is already at or below \(preset.title)",
                                        ar: "الفيديو الأصلي بدقة \(preset.title) أو أقل بالفعل"
                                    ))
                                    .font(.caption).foregroundStyle(enabled ? .white.opacity(0.6) : .white.opacity(0.3))
                            }
                            Spacer()
                        }
                        .padding(14)
                        .background(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(isSelected && enabled ? OLEDTheme.cyanAccent.opacity(0.14) : OLEDTheme.cardSurface)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .strokeBorder(isSelected && enabled ? OLEDTheme.cyanAccent.opacity(0.65) : OLEDTheme.hairline, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain).disabled(!enabled)
                }
            }
        }
    }

    private func progressView(title: String, subtitle: String, progress: Double) -> some View {
        VStack(spacing: 16) {
            VStack(spacing: 8) {
                HStack {
                    Text(title).font(.headline).foregroundStyle(.white)
                    Spacer()
                    Text("\(Int(min(max(progress, 0), 1) * 100))%").font(.subheadline.weight(.bold).monospacedDigit()).foregroundStyle(OLEDTheme.cyanAccent)
                }
                ProgressView(value: min(max(progress, 0), 1)).tint(OLEDTheme.cyanAccent)
                Text(subtitle).font(.caption).foregroundStyle(.white.opacity(0.6)).frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(16)
            .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))

            Button(role: .destructive) { cancelCompression() } label: {
                Text(L10n.pick("Cancel Compression", ar: "إلغاء الضغط")).font(.subheadline.weight(.semibold)).foregroundStyle(OLEDTheme.coralAccent)
                    .frame(maxWidth: .infinity).padding(.vertical, 13)
                    .background(OLEDTheme.coralAccent.opacity(0.15), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
        }
    }

    private func completedView(orig: Int64, comp: Int64, fps: Double, origDur: TimeInterval, outDur: TimeInterval) -> some View {
        let saved = max(0, orig - comp)
        let pct = orig > 0 ? Int((Double(saved) / Double(orig) * 100.0).rounded()) : 0
        let inTrash = libraryStore.trashQueueSet.contains(asset.localIdentifier) || queuedOriginal

        return VStack(spacing: 16) {
            VStack(spacing: 10) {
                SweepBotView(mood: .celebrating, size: 130)
                Text(L10n.pick("Compressed Copy Saved!", ar: "تم حفظ النسخة المضغوطة!")).font(.title3.bold()).foregroundStyle(.white)
                Text(L10n.sizeArrow(before: orig, after: comp)).font(.headline.monospacedDigit()).foregroundStyle(.white)
                if abs(origDur - outDur) > 0.2 {
                    Text(L10n.pick(
                        "Duration \(L10n.ltr("\(Self.formatPrecise(origDur)) → \(Self.formatPrecise(outDur))"))",
                        ar: "المدة \(L10n.ltr("\(Self.formatPrecise(origDur)) → \(Self.formatPrecise(outDur))"))"
                    ))
                        .font(.caption.weight(.semibold).monospacedDigit()).foregroundStyle(OLEDTheme.cyanAccent)
                }
                Text(L10n.pick(
                    "Saved \(ByteSizeFormatter.format(saved)) (\(pct)%) • \(Int(fps.rounded())) fps kept",
                    ar: "تم توفير \(ByteSizeFormatter.format(saved)) (\(pct)%) • مع الحفاظ على \(Int(fps.rounded())) fps"
                ))
                    .font(.subheadline.weight(.bold).monospacedDigit()).foregroundStyle(OLEDTheme.emeraldAccent)
            }
            .frame(maxWidth: .infinity).padding(18)
            .background(Color(red: 0.08, green: 0.11, blue: 0.10), in: RoundedRectangle(cornerRadius: 18, style: .continuous))

            if !inTrash {
                Button {
                    HapticsManager.shared.buttonTap()
                    libraryStore.queueAssetsForTrash([asset.localIdentifier])
                    queuedOriginal = true
                    onOriginalQueued?()
                } label: {
                    Label(L10n.t("Queue Original to Trash"), systemImage: "trash.fill")
                        .font(.headline.weight(.bold)).foregroundStyle(.white)
                        .frame(maxWidth: .infinity).padding(.vertical, 15)
                        .background(OLEDTheme.coralAccent, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .buttonStyle(.plain)
            }

            Button { dismiss() } label: {
                Text(L10n.t("Done")).font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                    .frame(maxWidth: .infinity).padding(.vertical, 13)
                    .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
        }
    }

    private func skippedView(reason: String, orig: Int64, attempted: Int64?) -> some View {
        let detailMessage: String = {
            if let attempted, orig > 0,
               !CompressionPlanner.meetsMinimumSavings(
                   reclaimableOriginalBytes: orig,
                   outputBytes: attempted,
                   minFraction: CompressionPlanner.videoMinimumSavingsFraction
               )
            {
                return L10n.pick(
                    "Output (\(ByteSizeFormatter.format(attempted))) did not save at least 5% over \(ByteSizeFormatter.format(orig)), so nothing was saved.",
                    ar: "النسخة المضغوطة (\(ByteSizeFormatter.format(attempted))) لم توفّر 5% على الأقل مقارنة بالأصل (\(ByteSizeFormatter.format(orig)))، لذلك لم يتم الحفظ."
                )
            }
            return L10n.pick("Already lean HEVC without needing recompression.", ar: "مضغوط بـ HEVC بكفاءة بالفعل ولا يحتاج إعادة ضغط.")
        }()
        return VStack(spacing: 14) {
            Image(systemName: "checkmark.seal.fill").font(.system(size: 36)).foregroundStyle(OLEDTheme.cyanAccent)
            Text(reason).font(.headline).foregroundStyle(.white).multilineTextAlignment(.center)
            Text(detailMessage)
                .font(.footnote).foregroundStyle(.white.opacity(0.68)).multilineTextAlignment(.center)
            Button { phase = .ready } label: {
                Text(L10n.pick("Try Lower Resolution or Trim", ar: "جرّب دقة أقل أو قص المقطع")).font(.subheadline.weight(.semibold)).foregroundStyle(.black)
                    .frame(maxWidth: .infinity).padding(.vertical, 13)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
        }
        .padding(18).background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func failedView(message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 34)).foregroundStyle(OLEDTheme.amberAccent)
            Text(L10n.pick("Compression Failed", ar: "تعذر الضغط")).font(.headline).foregroundStyle(.white)
            Text(message).font(.footnote).foregroundStyle(.white.opacity(0.68)).multilineTextAlignment(.center)
            Button { phase = .ready } label: {
                Text(L10n.t("Retry")).font(.subheadline.weight(.semibold)).foregroundStyle(.black)
                    .frame(maxWidth: .infinity).padding(.vertical, 13)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
        }
        .padding(18).background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func loadSpecsAndFilmstrip() async {
        let knownBytes = libraryStore.cachedFileSize(for: asset.localIdentifier)
        let isRec = libraryStore.isScreenRecording(asset)
        if let loaded = try? await VideoCompressorService.inspectSpecs(
            for: asset,
            knownByteSize: knownBytes,
            isKnownScreenRecording: isRec,
            cancellation: cancellationHandle
        ) {
            specs = loaded
            let dur = max(loaded.duration, 0.5)
            totalDuration = dur; trimStart = 0; trimEnd = dur; playheadSeconds = 0
            let settings = libraryStore.compressionSettings
            let preferredFromSettings: VideoCompressionPreset = {
                let cap = settings.effectiveVideoCapShortEdge
                if cap >= 1400 { return .qhd1440p }
                if cap >= 1000 { return .fullHD1080p }
                return .hd720p
            }()
            if preferredFromSettings.isEnabled(for: loaded, isTrimmed: false, settings: settings) {
                selectedPreset = preferredFromSettings
            } else {
                ensureValidPresetSelected(trimmed: false)
            }
            libraryStore.cacheVideoTelemetry(
                for: asset.localIdentifier,
                fps: loaded.nominalFPS > 0 ? loaded.nominalFPS : nil,
                isHEVC: loaded.isSourceHEVC,
                bitrateBps: loaded.estimatedBitrate > 0 ? loaded.estimatedBitrate : nil
            )
        }
        phase = .ready

        let preview = await VideoCompressorService.loadTrimPreviewAndFilmstrip(for: asset, frameCount: 9, cancellation: cancellationHandle)
        guard !Task.isCancelled else { return }
        filmstrip = preview.thumbnails; isLoadingFilmstrip = false
        if let item = preview.playerItem { setupPreviewPlayer(with: item) }
    }

    private func ensureValidPresetSelected(trimmed: Bool) {
        guard let specs else { return }
        let settings = libraryStore.compressionSettings
        if selectedPreset.isEnabled(for: specs, isTrimmed: trimmed, settings: settings) {
            return
        }
        if VideoCompressionPreset.fullHD1080p.isEnabled(for: specs, isTrimmed: trimmed, settings: settings) {
            selectedPreset = .fullHD1080p
        } else if VideoCompressionPreset.qhd1440p.isEnabled(for: specs, isTrimmed: trimmed, settings: settings) {
            selectedPreset = .qhd1440p
        } else {
            selectedPreset = .hd720p
        }
    }

    private func setupPreviewPlayer(with item: AVPlayerItem) {
        teardownPreviewPlayer()
        let p = AVPlayer(playerItem: item)
        p.isMuted = libraryStore.isVideoMuted
        previewTimeObserver = p.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.05, preferredTimescale: 600), queue: .main) { time in
            Task { @MainActor in
                let sec = time.seconds
                guard sec.isFinite else { return }
                playheadSeconds = sec
                if isPlayingPreview && sec >= trimEnd { seekPreview(to: trimStart); previewPlayer?.play() }
            }
        }
        previewPlayer = p
    }

    private func togglePreviewPlayback() {
        guard let p = previewPlayer else { return }
        HapticsManager.shared.buttonTap()
        if isPlayingPreview { pausePreview() } else {
            if !libraryStore.isVideoMuted {
                try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
                try? AVAudioSession.sharedInstance().setActive(true)
            }
            p.isMuted = libraryStore.isVideoMuted
            if playheadSeconds < trimStart || playheadSeconds >= (trimEnd - 0.1) { seekPreview(to: trimStart) }
            isPlayingPreview = true; p.play()
        }
    }

    private func pausePreview() { isPlayingPreview = false; previewPlayer?.pause() }
    private func seekPreview(to seconds: Double) {
        let clamped = min(max(seconds, 0), totalDuration)
        playheadSeconds = clamped
        previewPlayer?.seek(to: CMTime(seconds: clamped, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }
    private func teardownPreviewPlayer() {
        isPlayingPreview = false
        if let p = previewPlayer {
            p.pause()
            if let obs = previewTimeObserver { p.removeTimeObserver(obs); previewTimeObserver = nil }
            p.replaceCurrentItem(with: nil)
        }
        previewPlayer = nil
    }

    private func startCompression() {
        HapticsManager.shared.buttonTap()
        pausePreview()
        cancellationHandle = CompressionCancellationHandle()
        phase = .transcoding(0)

        let preset = selectedPreset
        let knownBytes = specs?.fileSizeBytes ?? libraryStore.cachedFileSize(for: asset.localIdentifier) ?? 0
        let isRec = specs?.isScreenRecording ?? libraryStore.isScreenRecording(asset)
        let handle = cancellationHandle
        let settings = libraryStore.compressionSettings
        let trim: CMTimeRange? = isTrimmed ? CMTimeRange(start: CMTime(seconds: trimStart, preferredTimescale: 600), duration: CMTime(seconds: trimmedDuration, preferredTimescale: 600)) : nil

        activeTask = Task {
            do {
                let result = try await VideoCompressorService.compressAndSave(
                    phAsset: asset,
                    preset: preset,
                    settings: settings,
                    isKnownScreenRecording: isRec,
                    trimRange: trim,
                    targetAlbumID: targetAlbumID,
                    knownOriginalBytes: knownBytes,
                    cancellation: handle
                ) { prog in
                    Task { @MainActor in
                        switch prog {
                        case .downloadingFromCloud(let v): phase = .downloading(v)
                        case .transcoding(let v): phase = .transcoding(v)
                        case .savingToLibrary: phase = .saving
                        }
                    }
                }

                switch result {
                case .saved(let orig, let comp, let fps, let origDur, let outDur, let createdID):
                    libraryStore.recordCompressionSaved(
                        originalAssetID: asset.localIdentifier,
                        createdAssetID: createdID,
                        category: isRec ? .screenRecordings : .videos,
                        originalBytes: orig,
                        compressedBytes: comp,
                        recordLedgerNow: true,
                        ledgerTitle: isRec ? "Shrink Screen Recording" : "Shrink Video"
                    )
                    HapticsManager.shared.celebrationSequence()
                    phase = .completed(originalBytes: orig, compressedBytes: comp, preservedFPS: fps, originalDuration: origDur, outputDuration: outDur)

                case .skipped(let reason, let orig, let attempted):
                    phase = .skipped(reason: reason, originalBytes: orig, attemptedBytes: attempted)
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
        cancellationHandle.cancel(); activeTask?.cancel(); activeTask = nil; phase = .ready
    }

    private func grabCurrentFrame() {
        guard !isGrabbingFrame else { return }
        HapticsManager.shared.buttonTap()
        isGrabbingFrame = true
        let targetAsset = asset
        let loadedAVAsset = previewPlayer?.currentItem?.asset
        let captureTime = playheadSeconds

        Task { @MainActor in
            defer { isGrabbingFrame = false }
            do {
                _ = try await VideoFrameGrabber.grabAndSaveFrame(
                    from: targetAsset,
                    avAsset: loadedAVAsset,
                    at: captureTime
                )
                HapticsManager.shared.deletionSucceeded()
                showFrameToast(
                    L10n.pick(
                        "Frame saved to Photos (\(Self.formatPrecise(captureTime)))",
                        ar: "تم حفظ اللقطة في الصور (\(L10n.ltr(Self.formatPrecise(captureTime))))"
                    ),
                    isError: false
                )
            } catch {
                HapticsManager.shared.deletionFailed()
                showFrameToast(error.localizedDescription, isError: true)
            }
        }
    }

    private func showFrameToast(_ message: String, isError: Bool) {
        frameToastIsError = isError
        frameToastMessage = message
        frameToastTask?.cancel()
        frameToastTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_400_000_000)
            guard !Task.isCancelled else { return }
            frameToastMessage = nil
        }
    }

    private static func formatPrecise(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "0:00.0" }
        let m = Int(seconds) / 60
        return String(format: "%d:%04.1f", locale: Locale(identifier: "en_US_POSIX"), m, seconds - Double(m * 60))
    }
}

private struct TrimFilmstripSlider: View {
    let thumbnails: [UIImage]
    let isLoading: Bool
    let totalDuration: Double
    @Binding var trimStart: Double
    @Binding var trimEnd: Double
    let playheadSeconds: Double
    let onScrubTime: (Double) -> Void

    private let handleWidth: CGFloat = 18
    private let minClipSeconds: Double = 0.5

    var body: some View {
        GeometryReader { geo in
            let totalWidth = max(geo.size.width, handleWidth * 2 + 10)
            let usableWidth = max(1, totalWidth - handleWidth * 2)
            let safeTotal = max(totalDuration, 0.5)
            let startX = min(max(trimStart / safeTotal, 0), 1) * usableWidth
            let endX = min(max(trimEnd / safeTotal, 0), 1) * usableWidth
            let playFrac = min(max(playheadSeconds / safeTotal, 0), 1)

            ZStack(alignment: .leading) {
                HStack(spacing: 0) {
                    if thumbnails.isEmpty {
                        Rectangle().fill(Color(red: 0.14, green: 0.14, blue: 0.17))
                            .overlay { if isLoading { ProgressView().controlSize(.mini).tint(.white.opacity(0.5)) } }
                    } else {
                        ForEach(Array(thumbnails.enumerated()), id: \.offset) { _, thumb in
                            Image(uiImage: thumb).resizable().aspectRatio(contentMode: .fill)
                                .frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
                        }
                    }
                }
                .frame(width: totalWidth, height: geo.size.height)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                if startX > 0 {
                    Rectangle().fill(Color.black.opacity(0.68)).frame(width: startX + handleWidth * 0.5, height: geo.size.height).allowsHitTesting(false)
                }
                let rightW = max(0, usableWidth - endX)
                if rightW > 0 {
                    Rectangle().fill(Color.black.opacity(0.68)).frame(width: rightW + handleWidth * 0.5, height: geo.size.height).offset(x: endX + handleWidth * 1.5).allowsHitTesting(false)
                }

                Capsule().fill(Color.white).frame(width: 2.5, height: geo.size.height - 6)
                    .offset(x: handleWidth + playFrac * usableWidth - 1.25).allowsHitTesting(false)

                RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(OLEDTheme.cyanAccent, lineWidth: 2.5)
                    .frame(width: max(handleWidth * 2, (endX - startX) + handleWidth * 2), height: geo.size.height)
                    .offset(x: startX).allowsHitTesting(false)

                trimHandle(isLeft: true).frame(width: handleWidth, height: geo.size.height).offset(x: startX)
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("trimTrack")).onChanged { v in
                        let px = min(max(0, v.location.x - handleWidth / 2), endX)
                        let clamped = min(max(0, (px / usableWidth) * safeTotal), max(0, trimEnd - minClipSeconds))
                        trimStart = clamped; onScrubTime(clamped)
                    })

                trimHandle(isLeft: false).frame(width: handleWidth, height: geo.size.height).offset(x: endX + handleWidth)
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("trimTrack")).onChanged { v in
                        let px = min(max(startX, v.location.x - handleWidth * 1.5), usableWidth)
                        let clamped = min(max(min(safeTotal, trimStart + minClipSeconds), (px / usableWidth) * safeTotal), safeTotal)
                        trimEnd = clamped; onScrubTime(clamped)
                    })
            }
            .coordinateSpace(name: "trimTrack")
        }
    }

    private func trimHandle(isLeft: Bool) -> some View {
        UnevenRoundedRectangle(
            topLeadingRadius: isLeft ? 10 : 2,
            bottomLeadingRadius: isLeft ? 10 : 2,
            bottomTrailingRadius: isLeft ? 2 : 10,
            topTrailingRadius: isLeft ? 2 : 10
        )
        .fill(OLEDTheme.cyanAccent)
        .overlay { Capsule().fill(Color.black.opacity(0.65)).frame(width: 3, height: 18) }
        .contentShape(Rectangle().inset(by: -10))
    }
}

// MARK: - Single-Photo & ProRAW HEIC Shrink Sheet

struct PhotoCompressSheet: View {
    let asset: PHAsset
    let libraryStore: PhotoLibraryStore
    let targetAlbumID: String?
    let onOriginalQueued: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var languageManager: AppLanguageManager

    @State private var specs: PhotoSourceSpecs?
    @State private var selectedPreset: PhotoShrinkPreset = .visualMatch
    @State private var singleLivePhotoMode: LivePhotoHandlingMode = .shrinkKeepMotion
    @State private var phase: SheetPhase = .loadingSpecs
    @State private var queuedOriginal = false
    @State private var cancellationHandle = CompressionCancellationHandle()
    @State private var activeTask: Task<Void, Never>?

    private enum SheetPhase {
        case loadingSpecs, ready
        case downloading(Double)
        case encoding, saving
        case completed(originalBytes: Int64, compressedBytes: Int64, outW: Int, outH: Int)
        case skipped(reason: String, originalBytes: Int64, attemptedBytes: Int64?)
        case failed(String)

        var isRunning: Bool {
            switch self {
            case .downloading, .encoding, .saving: return true
            default: return false
            }
        }
    }

    init(asset: PHAsset, libraryStore: PhotoLibraryStore, targetAlbumID: String? = nil, onOriginalQueued: (() -> Void)? = nil) {
        self.asset = asset
        self.libraryStore = libraryStore
        self.targetAlbumID = targetAlbumID
        self.onOriginalQueued = onOriginalQueued
    }

    var body: some View {
        let _ = languageManager.language
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 18) {
                        sourceCard
                        if specs?.isLivePhoto == true || asset.mediaSubtypes.contains(.photoLive) {
                            livePhotoModeCard
                        }
                        switch phase {
                        case .loadingSpecs:
                            HStack(spacing: 12) {
                                ProgressView().tint(.white)
                                Text(L10n.pick("Inspecting photo format…", ar: "جارٍ فحص صيغة الصورة…")).font(.subheadline).foregroundStyle(.white.opacity(0.68))
                            }
                            .frame(maxWidth: .infinity).padding(.vertical, 28)

                        case .ready:
                            presetPicker
                            Button { startCompression() } label: {
                                Label(L10n.pick("Shrink & Save HEIC Copy", ar: "ضغط وحفظ نسخة HEIC"), systemImage: "sparkles")
                                    .font(.headline.weight(.bold)).foregroundStyle(.black)
                                    .frame(maxWidth: .infinity).padding(.vertical, 16)
                                    .background(Color.white, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            }
                            .buttonStyle(.plain)

                        case .downloading(let p):
                            progressBox(title: L10n.t("Downloading from iCloud…"), progress: p)
                        case .encoding:
                            progressBox(title: L10n.t("Encoding HEIC…"), progress: nil)
                        case .saving:
                            progressBox(title: L10n.pick("Saving HEIC & organizing albums…", ar: "جارٍ الحفظ وترتيب الألبومات…"), progress: 1.0)
                        case .completed(let orig, let comp, let w, let h):
                            completedBox(orig: orig, comp: comp, w: w, h: h)
                        case .skipped(let reason, let orig, let attempted):
                            skippedBox(reason: reason, orig: orig, attempted: attempted)
                        case .failed(let msg):
                            failedBox(message: msg)
                        }
                    }
                    .padding(18)
                }
            }
            .navigationTitle(specs?.isRAW == true ? L10n.t("Shrink RAW Photos") : L10n.pick("Shrink Photo", ar: "ضغط الصورة"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Color.black, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(phase.isRunning ? L10n.t("Cancel") : L10n.t("Done")) {
                        if phase.isRunning { cancelCompression() } else { dismiss() }
                    }
                    .fontWeight(.semibold).foregroundStyle(.white)
                }
            }
        }
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled(phase.isRunning)
        .task {
            let loaded = await PhotoCompressorService.inspectSpecs(for: asset, knownByteSize: libraryStore.cachedFileSize(for: asset.localIdentifier))
            specs = loaded
            let settings = libraryStore.compressionSettings
            // Match active Batch settings by default so single shrink & batch shrink behave identically!
            if loaded.isRAW {
                selectedPreset = .visualMatch
            } else {
                selectedPreset = settings.photoPreset
            }
            singleLivePhotoMode = (settings.livePhotoMode == .convertToStill) ? .convertToStill : .shrinkKeepMotion
            phase = .ready
        }
        .onDisappear { cancellationHandle.cancel(); activeTask?.cancel() }
    }

    private var sourceCard: some View {
        let isRAW = specs?.isRAW == true
        let accent = isRAW ? OLEDTheme.amberAccent : OLEDTheme.emeraldAccent
        return HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous).fill(accent.opacity(0.20)).frame(width: 48, height: 48)
                Image(systemName: isRAW ? "camera.aperture" : "photo.fill").font(.system(size: 20, weight: .bold)).foregroundStyle(accent)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(isRAW ? L10n.pick("ProRAW / RAW Source", ar: "صورة ProRAW / RAW أصلية") : L10n.pick("Source Photo", ar: "الصورة الأصلية")).font(.caption.weight(.semibold)).foregroundStyle(isRAW ? OLEDTheme.amberAccent : .white.opacity(0.55))
                Text(specs?.summaryLine ?? L10n.ltr("\(asset.pixelWidth)×\(asset.pixelHeight)")).font(.subheadline.weight(.bold).monospacedDigit()).foregroundStyle(.white)
                Text(L10n.pick("Display-P3 HEIC • Never upscales • Keeps date, GPS & albums", ar: "HEIC ألوان P3 • بدون تكبير • يحافظ على التاريخ والموقع والألبومات")).font(.caption2).foregroundStyle(.white.opacity(0.56))
            }
            Spacer()
        }
        .padding(14).background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var livePhotoModeCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: singleLivePhotoMode == .shrinkKeepMotion ? "livephoto" : "livephoto.slash")
                    .foregroundStyle(singleLivePhotoMode == .shrinkKeepMotion ? OLEDTheme.emeraldAccent : OLEDTheme.amberAccent)
                Text(L10n.t("Live Photo Handling"))
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)
            }

            Picker(L10n.t("Live Photo Handling"), selection: $singleLivePhotoMode) {
                Text(L10n.t("Keep Motion")).tag(LivePhotoHandlingMode.shrinkKeepMotion)
                Text(L10n.t("Convert to Still")).tag(LivePhotoHandlingMode.convertToStill)
            }
            .pickerStyle(.segmented)

            Text(
                singleLivePhotoMode == .shrinkKeepMotion
                    ? L10n.pick("Compresses both the still HEIC and paired video while preserving Live Photo playback.", ar: "يضغط الصورة ومقطع الحركة مع الحفاظ على تشغيل الصورة الحية.")
                    : L10n.pick("Flattens this copy to a crisp still HEIC (often -70% to -75%). Original stays safe unless queued for Trash.", ar: "يحوّل هذه النسخة لصورة HEIC ثابتة واضحة (توفر عادة 70%–75%). الأصل يبقى محفوظاً حتى تنقله للسلة.")
            )
            .font(.caption2)
            .foregroundStyle(singleLivePhotoMode == .convertToStill ? OLEDTheme.amberAccent : .white.opacity(0.72))
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            (singleLivePhotoMode == .shrinkKeepMotion ? OLEDTheme.emeraldAccent : OLEDTheme.amberAccent).opacity(0.11),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder((singleLivePhotoMode == .shrinkKeepMotion ? OLEDTheme.emeraldAccent : OLEDTheme.amberAccent).opacity(0.36), lineWidth: 1)
        )
    }

    private var presetPicker: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.pick("HEIC Smart Cap Preset", ar: "إعدادات ضغط HEIC الذكية")).font(.footnote.weight(.semibold)).foregroundStyle(.white.opacity(0.65))
            ForEach(PhotoShrinkPreset.allCases) { preset in
                let sel = selectedPreset == preset
                Button { HapticsManager.shared.buttonTap(); selectedPreset = preset } label: {
                    HStack(spacing: 12) {
                        Image(systemName: sel ? "checkmark.circle.fill" : "circle").font(.title3)
                            .foregroundStyle(sel ? OLEDTheme.emeraldAccent : .white.opacity(0.32))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(preset.title).font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                            Text(preset.subtitle).font(.caption2).foregroundStyle(.white.opacity(0.60))
                        }
                        Spacer()
                    }
                    .padding(14)
                    .background(sel ? OLEDTheme.emeraldAccent.opacity(0.14) : OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(sel ? OLEDTheme.emeraldAccent.opacity(0.65) : OLEDTheme.hairline, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func progressBox(title: String, progress: Double?) -> some View {
        VStack(spacing: 14) {
            HStack {
                Text(title).font(.headline).foregroundStyle(.white)
                Spacer()
                if let progress {
                    Text("\(Int(min(max(progress, 0), 1) * 100))%").font(.subheadline.weight(.bold).monospacedDigit()).foregroundStyle(OLEDTheme.emeraldAccent)
                } else {
                    ProgressView().tint(OLEDTheme.emeraldAccent)
                }
            }
            if let progress { ProgressView(value: min(max(progress, 0), 1)).tint(OLEDTheme.emeraldAccent) }
        }
        .padding(16).background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func completedBox(orig: Int64, comp: Int64, w: Int, h: Int) -> some View {
        let saved = max(0, orig - comp)
        let pct = orig > 0 ? Int((Double(saved) / Double(orig) * 100.0).rounded()) : 0
        let inTrash = libraryStore.trashQueueSet.contains(asset.localIdentifier) || queuedOriginal
        return VStack(spacing: 16) {
            VStack(spacing: 10) {
                SweepBotView(mood: .celebrating, size: 130)
                Text(L10n.pick("Compressed HEIC Saved!", ar: "تم حفظ نسخة HEIC المضغوطة!")).font(.title3.bold()).foregroundStyle(.white)
                Text(L10n.sizeArrow(before: orig, after: comp)).font(.headline.monospacedDigit()).foregroundStyle(.white)
                Text(L10n.pick(
                    "Saved \(ByteSizeFormatter.format(saved)) (\(pct)%) • \(w)×\(h)",
                    ar: "تم توفير \(ByteSizeFormatter.format(saved)) (\(pct)%) • \(L10n.ltr("\(w)×\(h)"))"
                ))
                    .font(.subheadline.weight(.bold).monospacedDigit()).foregroundStyle(OLEDTheme.emeraldAccent)
            }
            .frame(maxWidth: .infinity).padding(18)
            .background(Color(red: 0.08, green: 0.11, blue: 0.10), in: RoundedRectangle(cornerRadius: 18, style: .continuous))

            if !inTrash {
                Button {
                    HapticsManager.shared.buttonTap()
                    libraryStore.queueAssetsForTrash([asset.localIdentifier])
                    queuedOriginal = true
                    onOriginalQueued?()
                } label: {
                    Label(L10n.t("Queue Original to Trash"), systemImage: "trash.fill")
                        .font(.headline.weight(.bold)).foregroundStyle(.white)
                        .frame(maxWidth: .infinity).padding(.vertical, 15)
                        .background(OLEDTheme.coralAccent, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .buttonStyle(.plain)
            }

            Button { dismiss() } label: {
                Text(L10n.t("Done")).font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                    .frame(maxWidth: .infinity).padding(.vertical, 13)
                    .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
        }
    }

    private func skippedBox(reason: String, orig: Int64, attempted: Int64?) -> some View {
        let detailMessage: String = {
            if let attempted, orig > 0,
               !CompressionPlanner.meetsMinimumSavings(
                   reclaimableOriginalBytes: orig,
                   outputBytes: attempted,
                   minFraction: CompressionPlanner.photoMinimumSavingsFraction
               )
            {
                return L10n.pick(
                    "Output (\(ByteSizeFormatter.format(attempted))) stayed within 8% of \(ByteSizeFormatter.format(orig)) even after adaptive OLED tuning.",
                    ar: "النسخة المضغوطة (\(ByteSizeFormatter.format(attempted))) بقيت ضمن 8% من حجم الأصل (\(ByteSizeFormatter.format(orig))) حتى بعد الضبط الذكي."
                )
            }
            return L10n.pick("Already stored cleanly without needing recompression.", ar: "الصورة مضغوطة بكفاءة بالفعل ولا تحتاج إعادة ضغط.")
        }()
        return VStack(spacing: 14) {
            Image(systemName: "checkmark.seal.fill").font(.system(size: 36)).foregroundStyle(OLEDTheme.cyanAccent)
            Text(reason).font(.headline).foregroundStyle(.white)
            Text(detailMessage)
                .font(.footnote).foregroundStyle(.white.opacity(0.68)).multilineTextAlignment(.center)
            Button { phase = .ready } label: {
                Text(L10n.pick("Try Another Preset", ar: "جرّب إعداداً آخر")).font(.subheadline.weight(.semibold)).foregroundStyle(.black)
                    .frame(maxWidth: .infinity).padding(.vertical, 13)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
        }
        .padding(18).background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func failedBox(message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 34)).foregroundStyle(OLEDTheme.amberAccent)
            Text(L10n.pick("Compression Failed", ar: "تعذر الضغط")).font(.headline).foregroundStyle(.white)
            Text(message).font(.footnote).foregroundStyle(.white.opacity(0.68)).multilineTextAlignment(.center)
            Button { phase = .ready } label: {
                Text(L10n.t("Retry")).font(.subheadline.weight(.semibold)).foregroundStyle(.black)
                    .frame(maxWidth: .infinity).padding(.vertical, 13)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
        }
        .padding(18).background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func startCompression() {
        HapticsManager.shared.buttonTap()
        cancellationHandle = CompressionCancellationHandle()
        phase = .encoding
        let preset = selectedPreset
        let knownBytes = specs?.fileSizeBytes ?? libraryStore.cachedFileSize(for: asset.localIdentifier) ?? 0
        let isShot = specs?.isScreenshot ?? asset.mediaSubtypes.contains(.photoScreenshot)
        let isLive = specs?.isLivePhoto ?? asset.mediaSubtypes.contains(.photoLive)
        let liveModeForSingle = isLive ? singleLivePhotoMode : nil
        let settings = libraryStore.compressionSettings
        let handle = cancellationHandle

        activeTask = Task {
            do {
                let result = try await PhotoCompressorService.compressAndSave(
                    phAsset: asset,
                    settings: settings,
                    overridePreset: preset,
                    overrideLivePhotoMode: liveModeForSingle,
                    targetAlbumID: targetAlbumID,
                    knownOriginalBytes: knownBytes,
                    encodePriority: .userInitiated,
                    cancellation: handle
                ) { prog in
                    Task { @MainActor in
                        switch prog {
                        case .downloadingFromCloud(let p): phase = .downloading(p)
                        case .encoding: phase = .encoding
                        case .savingToLibrary: phase = .saving
                        }
                    }
                }
                switch result {
                case .saved(let orig, let comp, let w, let h, let createdID):
                    libraryStore.recordCompressionSaved(
                        originalAssetID: asset.localIdentifier,
                        createdAssetID: createdID,
                        category: isShot ? .screenshots : .photosAndRAW,
                        originalBytes: orig,
                        compressedBytes: comp,
                        recordLedgerNow: true,
                        ledgerTitle: isShot ? "Shrink Screenshot" : "Shrink Photo"
                    )
                    HapticsManager.shared.celebrationSequence()
                    phase = .completed(originalBytes: orig, compressedBytes: comp, outW: w, outH: h)
                case .skipped(let reason, let orig, let attempted):
                    phase = .skipped(reason: reason, originalBytes: orig, attemptedBytes: attempted)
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
        cancellationHandle.cancel(); activeTask?.cancel(); activeTask = nil; phase = .ready
    }
}
