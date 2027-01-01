import AVFoundation
import CoreLocation
import ImageIO
import MapKit
import Photos
import SwiftUI
import UniformTypeIdentifiers
import os

private struct SendableXRayAssetBox: @unchecked Sendable {
    let asset: PHAsset
}

private struct SendableXRayAVBox: @unchecked Sendable {
    let avAsset: AVAsset
}

private enum BloatLevel: Sendable {
    case highBloat
    case moderate
    case lightSavings
    case skippedLivePhoto
    case alreadyLean
    case compressedBySwipeClean

    var title: String {
        switch self {
        case .highBloat: return L10n.t("High Bloat")
        case .moderate: return L10n.pick("Moderate", ar: "متوسط الحجم")
        case .lightSavings: return L10n.pick("Light Savings", ar: "توفير خفيف")
        case .skippedLivePhoto: return L10n.pick("Skipped in Batch (Live Photo)", ar: "يُتخطى في الدفعات (صورة حية)")
        case .alreadyLean: return L10n.pick("Already Lean", ar: "حجمه مثالي بالفعل")
        case .compressedBySwipeClean: return L10n.pick("Compressed by SwipeClean ✓", ar: "مضغوط عبر SwipeClean ✓")
        }
    }

    var color: Color {
        switch self {
        case .highBloat: return Color(red: 1.0, green: 0.36, blue: 0.38)
        case .moderate: return Color(red: 1.0, green: 0.72, blue: 0.24)
        case .lightSavings: return Color(red: 0.34, green: 0.86, blue: 1.0)
        case .skippedLivePhoto: return Color(red: 1.0, green: 0.74, blue: 0.22)
        case .alreadyLean: return Color(red: 0.34, green: 0.86, blue: 1.0)
        case .compressedBySwipeClean: return Color(red: 0.22, green: 0.90, blue: 0.56)
        }
    }
}

private struct MediaXRayReport: Sendable {
    let fileSizeBytes: Int64
    let stillPhotoBytes: Int64?
    let pairedVideoBytes: Int64?
    let bloatLevel: BloatLevel
    let compressionPlan: CompressionPlan
    let activePresetSummary: String
    let formatCodecLabel: String
    let resolutionLabel: String
    let fpsBitrateLabel: String?
    let hdrColorLabel: String
    let audioTrackLabel: String?
    let captureDateLabel: String
    let albumNames: [String]
    let cameraLensLabel: String?
    let latitude: Double?
    let longitude: Double?
    let isScreenRecording: Bool
    let isRAW: Bool
    let isLivePhoto: Bool

    var coordinate: CLLocationCoordinate2D? {
        guard let latitude, let longitude else { return nil }
        return CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

/// Fast half-sheet **Media X-Ray Inspector** (`(i)` button on Swipe Deck, Grid Browser, and Wave/Batch rows).
/// Reveals codec, bitrate, FPS, HDR/color profile, audio specs, albums, camera EXIF, GPS map pin,
/// live shrink estimator, and 1-tap Shrink / Trim+Shrink / Trash actions.
struct MediaXRayInspectorView: View {
    let asset: PHAsset
    let libraryStore: PhotoLibraryStore
    let onShrinkNow: (() -> Void)?
    let onAddToTrash: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.displayScale) private var displayScale
    @EnvironmentObject private var languageManager: AppLanguageManager

    @State private var thumbnail: UIImage?
    @State private var report: MediaXRayReport?
    @State private var isLoading = true
    @State private var showVideoShrink = false
    @State private var showPhotoShrink = false
    @State private var showTuningSheet = false

    private let specColumns = [
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10)
    ]

    init(
        asset: PHAsset,
        libraryStore: PhotoLibraryStore,
        onShrinkNow: (() -> Void)? = nil,
        onAddToTrash: (() -> Void)? = nil
    ) {
        self.asset = asset
        self.libraryStore = libraryStore
        self.onShrinkNow = onShrinkNow
        self.onAddToTrash = onAddToTrash
    }

    var body: some View {
        let _ = languageManager.language
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 16) {
                        heroSummaryRow

                        if isLoading {
                            HStack(spacing: 12) {
                                ProgressView().tint(Color(red: 0.34, green: 0.86, blue: 1.0))
                                Text(L10n.pick("Running X-Ray telemetry…", ar: "جارٍ فحص بيانات الملف…"))
                                    .font(.subheadline)
                                    .foregroundStyle(.white.opacity(0.65))
                            }
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 26)
                        } else if let report {
                            liveShrinkEstimatorCard(report)
                            specsGrid(report)

                            if !report.albumNames.isEmpty {
                                albumsRow(report.albumNames)
                            }

                            if let coord = report.coordinate {
                                mapPreviewCard(coordinate: coord)
                            }

                            actionButtonsRow
                        }
                    }
                    .padding(18)
                }
            }
            .navigationTitle(L10n.t("Media X-Ray"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Color.black, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L10n.t("Done")) { dismiss() }
                        .fontWeight(.semibold)
                        .foregroundStyle(.white)
                }
            }
        }
        .preferredColorScheme(.dark)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .task {
            loadThumbnail()
            report = await buildXRayReport()
            isLoading = false
        }
        .sheet(isPresented: $showVideoShrink) {
            VideoCompressSheet(asset: asset, libraryStore: libraryStore)
                .applyAppLanguage()
        }
        .sheet(isPresented: $showPhotoShrink) {
            PhotoCompressSheet(asset: asset, libraryStore: libraryStore)
                .applyAppLanguage()
        }
        .sheet(isPresented: $showTuningSheet, onDismiss: {
            Task {
                report = await buildXRayReport()
            }
        }) {
            CompressionTuningSheet(
                settings: Binding(
                    get: { libraryStore.compressionSettings },
                    set: { libraryStore.updateCompressionSettings($0) }
                ),
                mediaScope: report?.isScreenRecording == true
                    ? .screenRecordingsOnly
                    : (asset.mediaType == .video ? .videosOnly : .photosOnly)
            )
            .applyAppLanguage()
        }
    }

    // MARK: - Hero Header

    private var heroSummaryRow: some View {
        HStack(spacing: 14) {
            ZStack {
                Color(red: 0.11, green: 0.11, blue: 0.13)
                if let thumbnail {
                    Image(uiImage: thumbnail)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 72, height: 72)
                        .clipped()
                } else {
                    Image(systemName: asset.mediaType == .video ? "video.fill" : "photo.fill")
                        .foregroundStyle(.white.opacity(0.4))
                }
            }
            .frame(width: 72, height: 72)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
            )

            VStack(alignment: .leading, spacing: 5) {
                if let report {
                    Text(report.fileSizeBytes > 0 ? ByteSizeFormatter.format(report.fileSizeBytes) : L10n.t("iCloud Only"))
                        .font(.title2.weight(.heavy).monospacedDigit())
                        .foregroundStyle(.white)

                    Text(report.bloatLevel.title)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(report.bloatLevel.color)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(report.bloatLevel.color.opacity(0.16), in: Capsule())
                        .overlay(Capsule().strokeBorder(report.bloatLevel.color.opacity(0.38), lineWidth: 0.8))
                } else {
                    Text(L10n.ltr("\(asset.pixelWidth) × \(asset.pixelHeight)"))
                        .font(.headline.monospacedDigit())
                        .foregroundStyle(.white)
                }
            }

            Spacer(minLength: 0)
        }
    }

    // MARK: - Live Shrink Estimator (100% Unified with CompressionPlanner & Active Settings)

    private func liveShrinkEstimatorCard(_ report: MediaXRayReport) -> some View {
        let accent: Color = {
            switch report.compressionPlan {
            case .willCompress:
                return Color(red: 0.20, green: 0.88, blue: 0.56)
            case .willSkip(let reason):
                switch reason {
                case .livePhotoProtected:
                    return Color(red: 1.0, green: 0.74, blue: 0.22)
                case .alreadyShrunkBySwipeClean:
                    return Color(red: 0.22, green: 0.90, blue: 0.56)
                case .alreadyLean, .outputWithinThreshold:
                    return Color(red: 0.34, green: 0.86, blue: 1.0)
                }
            }
        }()

        let iconName: String = {
            switch report.compressionPlan {
            case .willCompress:
                return "sparkles"
            case .willSkip(let reason):
                switch reason {
                case .livePhotoProtected: return "livephoto.slash"
                case .alreadyShrunkBySwipeClean: return "checkmark.seal.fill"
                case .alreadyLean, .outputWithinThreshold: return "checkmark.circle.fill"
                }
            }
        }()

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(accent.opacity(0.18))
                        .frame(width: 40, height: 40)
                    Image(systemName: iconName)
                        .font(.body.weight(.bold))
                        .foregroundStyle(accent)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.pick(
                        "LIVE SHRINK ESTIMATE • \(report.activePresetSummary.uppercased())",
                        ar: "تقدير الضغط المباشر • \(report.activePresetSummary)"
                    ))
                        .font(.system(size: 9.2, weight: .bold))
                        .tracking(L10n.isArabic ? 0 : 0.6)
                        .foregroundStyle(.white.opacity(0.5))
                        .lineLimit(1)

                    switch report.compressionPlan {
                    case .willCompress(let estOutput, let estPct, let actionSummary):
                        if report.fileSizeBytes > 0 && estOutput > 0 {
                            Text(L10n.ltr("\(ByteSizeFormatter.format(report.fileSizeBytes)) → ~\(ByteSizeFormatter.format(estOutput)) (-\(estPct)%)"))
                                .font(.subheadline.weight(.bold).monospacedDigit())
                                .foregroundStyle(.white)
                        } else {
                            Text(L10n.pick("Estimated savings: ~\(estPct)%", ar: "التوفير المتوقع: ~\(estPct)%"))
                                .font(.subheadline.weight(.bold).monospacedDigit())
                                .foregroundStyle(.white)
                        }
                        Text(actionSummary)
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.62))

                    case .willSkip(let reason):
                        Text(reason.xrayBadgeTitle)
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(accent)
                        Text(reason.xrayExplanation)
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.66))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Spacer(minLength: 0)
            }

            if case .willSkip(.livePhotoProtected) = report.compressionPlan {
                HStack(spacing: 8) {
                    Button {
                        HapticsManager.shared.buttonTap()
                        showTuningSheet = true
                    } label: {
                        Label(L10n.pick("Change Live Photo Mode", ar: "تغيير وضع الصور الحية"), systemImage: "slider.horizontal.3")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(Color(red: 1.0, green: 0.74, blue: 0.22), in: Capsule())
                    }
                    .buttonStyle(.plain)

                    if let still = report.stillPhotoBytes, let paired = report.pairedVideoBytes, still > 0, paired > 0 {
                        Text(L10n.pick(
                            "Still \(ByteSizeFormatter.format(still)) + Clip \(ByteSizeFormatter.format(paired))",
                            ar: "صورة \(ByteSizeFormatter.format(still)) + فيديو \(ByteSizeFormatter.format(paired))"
                        ))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.55))
                            .lineLimit(1)
                    }
                }
            }
        }
        .padding(13)
        .background(Color(red: 0.08, green: 0.105, blue: 0.105), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(accent.opacity(0.24), lineWidth: 1))
    }

    // MARK: - Technical Specs 2-Column OLED Grid

    private func specsGrid(_ report: MediaXRayReport) -> some View {
        LazyVGrid(columns: specColumns, spacing: 10) {
            specPill(label: L10n.pick("FORMAT / CODEC", ar: "الصيغة / الترميز"), value: report.formatCodecLabel, icon: "cpu")
            specPill(label: L10n.pick("RESOLUTION", ar: "الدقة"), value: report.resolutionLabel, icon: "aspectratio")

            if let fpsBitrate = report.fpsBitrateLabel {
                specPill(label: L10n.pick("FPS & BITRATE", ar: "الإطارات ومعدل البت"), value: fpsBitrate, icon: "speedometer")
            }

            specPill(label: L10n.pick("COLOR / HDR", ar: "الألوان / HDR"), value: report.hdrColorLabel, icon: "sun.max.fill")

            if let audio = report.audioTrackLabel {
                specPill(label: L10n.pick("AUDIO TRACK", ar: "مسار الصوت"), value: audio, icon: "waveform")
            }

            specPill(label: L10n.pick("CAPTURED", ar: "تاريخ الالتقاط"), value: report.captureDateLabel, icon: "calendar")

            if let camera = report.cameraLensLabel {
                specPill(label: L10n.pick("CAMERA / LENS", ar: "الكاميرا / العدسة"), value: camera, icon: "camera.fill")
            }
        }
    }

    private func specPill(label: String, value: String, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(Color(red: 0.34, green: 0.86, blue: 1.0))
                Text(label)
                    .font(.system(size: 9.5, weight: .bold))
                    .tracking(L10n.isArabic ? 0 : 0.5)
                    .foregroundStyle(.white.opacity(0.46))
                    .lineLimit(1)
            }
            Text(value)
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(.white)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(11)
        .background(Color(red: 0.085, green: 0.085, blue: 0.098), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(0.08), lineWidth: 0.8))
    }

    private func albumsRow(_ albums: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.pick("ALBUMS", ar: "الألبومات"))
                .font(.system(size: 10, weight: .bold))
                .tracking(L10n.isArabic ? 0 : 0.7)
                .foregroundStyle(.white.opacity(0.46))

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    ForEach(albums, id: \.self) { name in
                        Label(name, systemImage: "folder.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.88))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.white.opacity(0.09), in: Capsule())
                    }
                }
            }
        }
    }

    private func mapPreviewCard(coordinate: CLLocationCoordinate2D) -> some View {
        let region = MKCoordinateRegion(
            center: coordinate,
            span: MKCoordinateSpan(latitudeDelta: 0.015, longitudeDelta: 0.015)
        )
        return VStack(alignment: .leading, spacing: 6) {
            Text(L10n.pick("GPS LOCATION", ar: "الموقع الجغرافي"))
                .font(.system(size: 10, weight: .bold))
                .tracking(L10n.isArabic ? 0 : 0.7)
                .foregroundStyle(.white.opacity(0.46))

            Map(initialPosition: .region(region), interactionModes: []) {
                Marker(L10n.pick("Captured Here", ar: "تم الالتقاط هنا"), coordinate: coordinate)
                    .tint(Color(red: 0.34, green: 0.86, blue: 1.0))
            }
            .frame(height: 118)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.white.opacity(0.10), lineWidth: 0.8))
        }
    }

    private var actionButtonsRow: some View {
        HStack(spacing: 10) {
            Button {
                HapticsManager.shared.buttonTap()
                if let onShrinkNow {
                    dismiss()
                    onShrinkNow()
                } else if asset.mediaType == .video {
                    showVideoShrink = true
                } else {
                    showPhotoShrink = true
                }
            } label: {
                Label(
                    asset.mediaType == .video
                        ? L10n.pick("Trim + Shrink", ar: "قص وضغط")
                        : L10n.pick("Shrink Now", ar: "ضغط الآن"),
                    systemImage: "sparkles"
                )
                .font(.subheadline.weight(.bold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .foregroundStyle(.black)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(Color(red: 0.34, green: 0.86, blue: 1.0), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)

            Button {
                HapticsManager.shared.buttonTap()
                if let onAddToTrash {
                    onAddToTrash()
                } else {
                    libraryStore.queueAssetsForTrash([asset.localIdentifier])
                }
                dismiss()
            } label: {
                Label(
                    libraryStore.trashQueueSet.contains(asset.localIdentifier)
                        ? L10n.pick("In Trash", ar: "في السلة")
                        : L10n.t("Add to Trash"),
                    systemImage: "trash.fill"
                )
                .font(.subheadline.weight(.bold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(Color(red: 0.90, green: 0.22, blue: 0.28), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(libraryStore.trashQueueSet.contains(asset.localIdentifier))
        }
        .padding(.top, 4)
    }

    // MARK: - X-Ray Inspection Pipeline

    private func loadThumbnail() {
        let px = MediaCacheManager.pixelSize(for: CGSize(width: 72, height: 72), displayScale: displayScale)
        _ = MediaCacheManager.shared.requestGridThumbnail(for: asset, targetPixelSize: px) { img in
            if let img { thumbnail = img }
        }
    }

    private func buildXRayReport() async -> MediaXRayReport {
        let assetBox = SendableXRayAssetBox(asset: asset)
        let isCompressed = libraryStore.isCompressedOutput(asset.localIdentifier)
        let knownBytes = libraryStore.cachedFileSize(for: asset.localIdentifier) ?? 0
        let settings = libraryStore.compressionSettings

        // Inspect AVAsset tracks asynchronously if video
        var videoCodecName = "Video"
        var videoIsHEVC: Bool? = nil
        var videoFPS: Double = 0
        var videoBitrate: Double = 0
        var videoAudioLabel: String? = nil
        var videoHDRLabel = "SDR (Rec. 709)"

        if asset.mediaType == .video {
            let avBox: SendableXRayAVBox? = await withCheckedContinuation { cont in
                let resumedLock = OSAllocatedUnfairLock(initialState: false)
                let resumeOnce: @Sendable (SendableXRayAVBox?) -> Void = { value in
                    let shouldResume = resumedLock.withLock { already -> Bool in
                        if already { return false }
                        already = true
                        return true
                    }
                    guard shouldResume else { return }
                    cont.resume(returning: value)
                }

                let opts = PHVideoRequestOptions()
                opts.isNetworkAccessAllowed = false
                opts.deliveryMode = .highQualityFormat
                opts.version = .current
                PHImageManager.default().requestAVAsset(forVideo: assetBox.asset, options: opts) { av, _, _ in
                    resumeOnce(av.map { SendableXRayAVBox(avAsset: $0) })
                }
            }

            if let av = avBox?.avAsset {
                if let vTrack = try? await av.loadTracks(withMediaType: .video).first {
                    let rawFPS = Double((try? await vTrack.load(.nominalFrameRate)) ?? 0)
                    videoFPS = (rawFPS.isFinite && rawFPS > 0) ? rawFPS : 0
                    let rawRate = Double((try? await vTrack.load(.estimatedDataRate)) ?? 0)
                    videoBitrate = (rawRate.isFinite && rawRate > 0) ? rawRate : 0
                    if let descs = try? await vTrack.load(.formatDescriptions), let first = descs.first {
                        let subType = CMFormatDescriptionGetMediaSubType(first)
                        switch subType {
                        case kCMVideoCodecType_HEVC:
                            videoCodecName = "HEVC (H.265)"
                            videoIsHEVC = true
                        case kCMVideoCodecType_H264:
                            videoCodecName = "H.264 / AVC"
                            videoIsHEVC = false
                        case kCMVideoCodecType_AppleProRes422, kCMVideoCodecType_AppleProRes4444:
                            videoCodecName = "Apple ProRes"
                            videoIsHEVC = false
                        default:
                            videoCodecName = "Video"
                            videoIsHEVC = false
                        }
                        if let ext = CMFormatDescriptionGetExtensions(first) as? [String: Any],
                           let transfer = ext[kCVImageBufferTransferFunctionKey as String] as? String
                        {
                            if transfer.contains("HLG") || transfer.contains("2020") {
                                videoHDRLabel = "Dolby Vision / HLG HDR"
                            } else if transfer.contains("SMPTE_ST_2084") {
                                videoHDRLabel = "HDR10 (PQ)"
                            }
                        }
                    }
                }

                if let aTrack = try? await av.loadTracks(withMediaType: .audio).first {
                    let rawAudioRate = Double((try? await aTrack.load(.estimatedDataRate)) ?? 0)
                    let aRate = (rawAudioRate.isFinite && rawAudioRate > 0) ? rawAudioRate : 0
                    var chLabel = "Stereo"
                    if let descs = try? await aTrack.load(.formatDescriptions),
                       let first = descs.first,
                       let asbd = first.audioStreamBasicDescription
                    {
                        switch asbd.mChannelsPerFrame {
                        case 1: chLabel = "Mono"
                        case 2: chLabel = "Stereo"
                        case let ch where ch > 2: chLabel = "\(ch)ch"
                        default: chLabel = "Stereo"
                        }
                    }
                    let kbps = aRate > 0 ? "\(Int((aRate / 1000).rounded())) kbps" : "AAC"
                    videoAudioLabel = "AAC • \(kbps) • \(chLabel)"
                }
            }

            if videoFPS > 0 || videoIsHEVC != nil || videoBitrate > 0 {
                libraryStore.cacheVideoTelemetry(
                    for: asset.localIdentifier,
                    fps: videoFPS > 0 ? videoFPS : nil,
                    isHEVC: videoIsHEVC,
                    bitrateBps: videoBitrate > 0 ? videoBitrate : nil
                )
            }
        }

        let capturedCodec = videoCodecName
        let capturedIsHEVC = videoIsHEVC
        let capturedFPS = videoFPS
        let capturedBitrate = videoBitrate
        let capturedAudio = videoAudioLabel
        let capturedVideoHDR = videoHDRLabel

        // Inspect PhotoKit resources, albums, EXIF, and live shrink estimate off main thread
        return await Task.detached(priority: .userInitiated) {
            let ph = assetBox.asset
            let bytes = knownBytes > 0 ? knownBytes : LibraryIndexEngine.computeAssetByteSize(ph)
            let isScreenRec = LibraryIndexEngine.isScreenRecordingAsset(ph)
            let isRAW = PhotoCompressorService.isRAWAsset(ph)

            // Albums containing asset
            var albums: [String] = []
            let cols = PHAssetCollection.fetchAssetCollectionsContaining(ph, with: .album, options: nil)
            cols.enumerateObjects { col, _, _ in
                if let name = col.localizedTitle, !name.isEmpty { albums.append(name) }
            }

            // Format / Codec + Color + Camera EXIF
            var formatLabel = capturedCodec
            var colorLabel = ph.mediaType == .video ? capturedVideoHDR : "Display P3"
            var cameraLens: String? = nil

            if ph.mediaType == .image {
                let resources = PHAssetResource.assetResources(for: ph)
                if isRAW {
                    formatLabel = "Apple ProRAW / DNG"
                } else if ph.mediaSubtypes.contains(.photoLive) {
                    formatLabel = "Live Photo (HEIC)"
                } else if let primary = resources.first(where: { $0.type == .fullSizePhoto }) ?? resources.first(where: { $0.type == .photo }) ?? resources.first,
                          let ut = UTType(primary.uniformTypeIdentifier)
                {
                    if ut.conforms(to: .heic) || ut.conforms(to: .heif) { formatLabel = "HEIC" }
                    else if ut.conforms(to: .png) { formatLabel = "PNG (Lossless)" }
                    else if ut.conforms(to: .jpeg) { formatLabel = "JPEG" }
                    else { formatLabel = (primary.originalFilename as NSString).pathExtension.uppercased() }
                } else {
                    formatLabel = "Photo"
                }

                // Quick local EXIF probe without network fetch
                let imgOpts = PHImageRequestOptions()
                imgOpts.isSynchronous = true
                imgOpts.isNetworkAccessAllowed = false
                imgOpts.deliveryMode = .fastFormat
                PHImageManager.default().requestImageDataAndOrientation(for: ph, options: imgOpts) { data, _, _, _ in
                    guard let data, let src = CGImageSourceCreateWithData(data as CFData, nil),
                          let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any]
                    else { return }
                    if let profile = props[kCGImagePropertyProfileName as String] as? String, !profile.isEmpty {
                        colorLabel = profile
                    }
                    let tiff = props[kCGImagePropertyTIFFDictionary as String] as? [String: Any]
                    let exif = props[kCGImagePropertyExifDictionary as String] as? [String: Any]
                    let model = tiff?[kCGImagePropertyTIFFModel as String] as? String
                    let lens = exif?[kCGImagePropertyExifLensModel as String] as? String
                    if let lens, !lens.isEmpty {
                        cameraLens = lens
                    } else if let model, !model.isEmpty {
                        cameraLens = model
                    }
                }
            } else if isScreenRec {
                formatLabel = "Screen Recording • \(capturedCodec)"
            }

            // Resolution + Aspect Ratio
            let w = ph.pixelWidth
            let h = ph.pixelHeight
            let shortEdge = min(w, h)
            let tierTag: String = {
                if ph.mediaType == .video {
                    if shortEdge >= 2000 { return "4K" }
                    if shortEdge >= 1400 { return "2K" }
                    if shortEdge >= 1000 { return "1080p" }
                    return "\(shortEdge)p"
                } else {
                    let mp = max(1, Int((Double(w * h) / 1_000_000.0).rounded()))
                    return "\(mp) MP"
                }
            }()
            let resolutionLabel = L10n.ltr("\(w) × \(h) • \(tierTag)")

            // Video FPS & Bitrate label
            var fpsBitrate: String? = nil
            if ph.mediaType == .video {
                let effectiveBps = capturedBitrate > 0
                    ? capturedBitrate
                    : (ph.duration > 0 && bytes > 0 ? max(0, (Double(bytes) * 8.0 / ph.duration) - 128_000) : 0)
                let fpsStr = capturedFPS > 0 ? L10n.ltr("\(L10n.decimal(capturedFPS, places: 2)) fps") : L10n.t("Video")
                let mbpsStr = effectiveBps > 0 ? L10n.ltr("\(L10n.decimal(effectiveBps / 1_000_000.0, places: 1)) Mbps") : "iCloud"
                fpsBitrate = "\(fpsStr) • \(mbpsStr)"
            }

            // Unified Live Shrink Plan (100% aligned with Batch Shrink & Active Settings!)
            let rec = LibraryIndexEngine.inspectAssetMetadata(
                ph,
                knownScreenRecordingIDs: isScreenRec ? [ph.localIdentifier] : [],
                knownRAWIDs: isRAW ? [ph.localIdentifier] : [],
                existingCachedSize: bytes,
                existingFPS: capturedFPS
            )

            let plan = CompressionPlanner.plan(
                record: rec,
                isAlreadyShrunk: isCompressed,
                settings: settings,
                respectSkipAlreadyShrunk: true,
                knownVideoBitrateBps: capturedBitrate > 0 ? capturedBitrate : nil,
                knownIsSourceHEVC: capturedIsHEVC,
                knownActualFPS: capturedFPS > 0 ? capturedFPS : nil,
                knownStillPhotoBytes: rec.stillPhotoBytes,
                knownPairedVideoBytes: rec.pairedVideoBytes
            )

            let bloat: BloatLevel
            switch plan {
            case .willSkip(let reason):
                switch reason {
                case .alreadyShrunkBySwipeClean:
                    bloat = .compressedBySwipeClean
                case .livePhotoProtected:
                    bloat = .skippedLivePhoto
                case .alreadyLean, .outputWithinThreshold:
                    bloat = .alreadyLean
                }
            case .willCompress(_, let estPct, _):
                if estPct >= 45 || isRAW || isScreenRec {
                    bloat = .highBloat
                } else if estPct >= 20 {
                    bloat = .moderate
                } else {
                    bloat = .lightSavings
                }
            }

            let scopeForSummary: CompressionMediaScope = {
                if isScreenRec { return .screenRecordingsOnly }
                if ph.mediaType == .video { return .videosOnly }
                return .photosOnly
            }()
            let dateStr = ph.creationDate.map { L10n.formatDate($0, dateStyle: .medium, timeStyle: .short) } ?? L10n.t("Unknown Date")

            return MediaXRayReport(
                fileSizeBytes: bytes,
                stillPhotoBytes: rec.stillPhotoBytes,
                pairedVideoBytes: rec.pairedVideoBytes,
                bloatLevel: bloat,
                compressionPlan: plan,
                activePresetSummary: settings.summaryTag(for: scopeForSummary),
                formatCodecLabel: formatLabel,
                resolutionLabel: resolutionLabel,
                fpsBitrateLabel: fpsBitrate,
                hdrColorLabel: colorLabel,
                audioTrackLabel: capturedAudio,
                captureDateLabel: dateStr,
                albumNames: albums,
                cameraLensLabel: cameraLens,
                latitude: ph.location?.coordinate.latitude,
                longitude: ph.location?.coordinate.longitude,
                isScreenRecording: isScreenRec,
                isRAW: isRAW,
                isLivePhoto: ph.mediaSubtypes.contains(.photoLive)
            )
        }.value
    }
}
