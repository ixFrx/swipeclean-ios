import AVFoundation
import CoreLocation
import ImageIO
import MapKit
import Photos
import SwiftUI
import UniformTypeIdentifiers

private struct SendableXRayAssetBox: @unchecked Sendable {
    let asset: PHAsset
}

private struct SendableXRayAVBox: @unchecked Sendable {
    let avAsset: AVAsset
}

private enum BloatLevel: Sendable {
    case highBloat
    case moderate
    case alreadyLean
    case compressedBySwipeClean

    var title: String {
        switch self {
        case .highBloat: return "High Bloat"
        case .moderate: return "Moderate"
        case .alreadyLean: return "Already Lean"
        case .compressedBySwipeClean: return "Compressed by SwipeClean ✓"
        }
    }

    var color: Color {
        switch self {
        case .highBloat: return Color(red: 1.0, green: 0.36, blue: 0.38)
        case .moderate: return Color(red: 1.0, green: 0.72, blue: 0.24)
        case .alreadyLean: return Color(red: 0.34, green: 0.86, blue: 1.0)
        case .compressedBySwipeClean: return Color(red: 0.22, green: 0.90, blue: 0.56)
        }
    }
}

private struct MediaXRayReport: Sendable {
    let fileSizeBytes: Int64
    let bloatLevel: BloatLevel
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
    let estimatedOutputBytes: Int64
    let estimatedSavingsPercent: Int
    let isScreenRecording: Bool
    let isRAW: Bool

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

    @State private var thumbnail: UIImage?
    @State private var report: MediaXRayReport?
    @State private var isLoading = true
    @State private var showVideoShrink = false
    @State private var showPhotoShrink = false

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
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 16) {
                        heroSummaryRow

                        if isLoading {
                            HStack(spacing: 12) {
                                ProgressView().tint(Color(red: 0.34, green: 0.86, blue: 1.0))
                                Text("Running X-Ray telemetry…")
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
            .navigationTitle("Media X-Ray")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Color.black, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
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
        }
        .sheet(isPresented: $showPhotoShrink) {
            PhotoCompressSheet(asset: asset, libraryStore: libraryStore)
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
                    Text(report.fileSizeBytes > 0 ? ByteSizeFormatter.format(report.fileSizeBytes) : "iCloud Only")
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
                    Text("\(asset.pixelWidth) × \(asset.pixelHeight)")
                        .font(.headline.monospacedDigit())
                        .foregroundStyle(.white)
                }
            }

            Spacer(minLength: 0)
        }
    }

    // MARK: - Live Shrink Estimator

    private func liveShrinkEstimatorCard(_ report: MediaXRayReport) -> some View {
        let canSave = report.estimatedSavingsPercent >= 10 && report.bloatLevel != .compressedBySwipeClean
        return HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(
                        (canSave ? Color(red: 0.20, green: 0.88, blue: 0.56) : Color(red: 0.34, green: 0.86, blue: 1.0))
                            .opacity(0.18)
                    )
                    .frame(width: 40, height: 40)
                Image(systemName: canSave ? "sparkles" : "checkmark.seal.fill")
                    .font(.body.weight(.bold))
                    .foregroundStyle(canSave ? Color(red: 0.20, green: 0.88, blue: 0.56) : Color(red: 0.34, green: 0.86, blue: 1.0))
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("LIVE SHRINK ESTIMATE")
                    .font(.system(size: 9.5, weight: .bold))
                    .tracking(0.7)
                    .foregroundStyle(.white.opacity(0.5))

                if report.bloatLevel == .compressedBySwipeClean {
                    Text("Already optimized by SwipeClean")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(Color(red: 0.22, green: 0.90, blue: 0.56))
                } else if canSave && report.fileSizeBytes > 0 {
                    Text("\(ByteSizeFormatter.format(report.fileSizeBytes)) → ~\(ByteSizeFormatter.format(report.estimatedOutputBytes)) (-\(report.estimatedSavingsPercent)%)")
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .foregroundStyle(.white)
                } else {
                    Text("Already lean under current presets")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.84))
                }
            }

            Spacer(minLength: 0)
        }
        .padding(13)
        .background(Color(red: 0.08, green: 0.105, blue: 0.105), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.white.opacity(0.09), lineWidth: 1))
    }

    // MARK: - Technical Specs 2-Column OLED Grid

    private func specsGrid(_ report: MediaXRayReport) -> some View {
        LazyVGrid(columns: specColumns, spacing: 10) {
            specPill(label: "FORMAT / CODEC", value: report.formatCodecLabel, icon: "cpu")
            specPill(label: "RESOLUTION", value: report.resolutionLabel, icon: "aspectratio")

            if let fpsBitrate = report.fpsBitrateLabel {
                specPill(label: "FPS & BITRATE", value: fpsBitrate, icon: "speedometer")
            }

            specPill(label: "COLOR / HDR", value: report.hdrColorLabel, icon: "sun.max.fill")

            if let audio = report.audioTrackLabel {
                specPill(label: "AUDIO TRACK", value: audio, icon: "waveform")
            }

            specPill(label: "CAPTURED", value: report.captureDateLabel, icon: "calendar")

            if let camera = report.cameraLensLabel {
                specPill(label: "CAMERA / LENS", value: camera, icon: "camera.fill")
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
                    .tracking(0.5)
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
            Text("ALBUMS")
                .font(.system(size: 10, weight: .bold))
                .tracking(0.7)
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
            Text("GPS LOCATION")
                .font(.system(size: 10, weight: .bold))
                .tracking(0.7)
                .foregroundStyle(.white.opacity(0.46))

            Map(initialPosition: .region(region), interactionModes: []) {
                Marker("Captured Here", coordinate: coordinate)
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
                    asset.mediaType == .video ? "Trim + Shrink" : "Shrink Now",
                    systemImage: "sparkles"
                )
                .font(.subheadline.weight(.bold))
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
                    libraryStore.trashQueueSet.contains(asset.localIdentifier) ? "In Trash" : "Add to Trash",
                    systemImage: "trash.fill"
                )
                .font(.subheadline.weight(.bold))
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
        var videoFPS: Double = 0
        var videoBitrate: Double = 0
        var videoAudioLabel: String? = nil
        var videoHDRLabel = "SDR (Rec. 709)"

        if asset.mediaType == .video {
            let avBox: SendableXRayAVBox? = await withCheckedContinuation { cont in
                let opts = PHVideoRequestOptions()
                opts.isNetworkAccessAllowed = false
                opts.deliveryMode = .fastFormat
                opts.version = .current
                PHImageManager.default().requestAVAsset(forVideo: assetBox.asset, options: opts) { av, _, _ in
                    cont.resume(returning: av.map { SendableXRayAVBox(avAsset: $0) })
                }
            }

            if let av = avBox?.avAsset {
                if let vTrack = try? await av.loadTracks(withMediaType: .video).first {
                    videoFPS = Double((try? await vTrack.load(.nominalFrameRate)) ?? 0)
                    videoBitrate = Double((try? await vTrack.load(.estimatedDataRate)) ?? 0)
                    if let descs = try? await vTrack.load(.formatDescriptions), let first = descs.first {
                        let subType = CMFormatDescriptionGetMediaSubType(first)
                        switch subType {
                        case kCMVideoCodecType_HEVC: videoCodecName = "HEVC (H.265)"
                        case kCMVideoCodecType_H264: videoCodecName = "H.264 / AVC"
                        case kCMVideoCodecType_AppleProRes422, kCMVideoCodecType_AppleProRes4444:
                            videoCodecName = "Apple ProRes"
                        default: videoCodecName = "Video"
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
                    let aRate = Double((try? await aTrack.load(.estimatedDataRate)) ?? 0)
                    var chLabel = "Stereo"
                    if let descs = try? await aTrack.load(.formatDescriptions),
                       let first = descs.first,
                       let asbd = first.audioStreamBasicDescription
                    {
                        chLabel = (asbd.mChannelsPerFrame == 1) ? "Mono" : "Stereo"
                    }
                    let kbps = aRate > 0 ? "\(Int((aRate / 1000).rounded())) kbps" : "AAC"
                    videoAudioLabel = "AAC • \(kbps) • \(chLabel)"
                }
            }
        }

        let capturedCodec = videoCodecName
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
            let resolutionLabel = "\(w) × \(h) • \(tierTag)"

            // Video FPS & Bitrate label
            var fpsBitrate: String? = nil
            if ph.mediaType == .video {
                let effectiveBps = capturedBitrate > 0
                    ? capturedBitrate
                    : (ph.duration > 0 && bytes > 0 ? max(0, (Double(bytes) * 8.0 / ph.duration) - 128_000) : 0)
                let fpsStr = capturedFPS > 0 ? String(format: "%.2f fps", capturedFPS) : "Video"
                let mbpsStr = effectiveBps > 0 ? String(format: "%.1f Mbps", effectiveBps / 1_000_000.0) : "iCloud"
                fpsBitrate = "\(fpsStr) • \(mbpsStr)"
            }

            // Live Shrink Estimator
            let rec = LibraryIndexEngine.inspectAssetMetadata(
                ph,
                knownScreenRecordingIDs: isScreenRec ? [ph.localIdentifier] : [],
                knownRAWIDs: isRAW ? [ph.localIdentifier] : [],
                existingCachedSize: bytes,
                existingFPS: capturedFPS
            )
            var estReclaim = rec.estimatedReclaimableBytes(isAlreadyShrunk: isCompressed)
            if ph.mediaType == .video && settings.videoProfile == .maxSavings {
                estReclaim = Int64(min(Double(bytes) * 0.80, Double(estReclaim) * 1.15))
            }
            let estOutput = max(0, bytes - estReclaim)
            let estPct = bytes > 0 ? Int((Double(estReclaim) / Double(bytes) * 100.0).rounded()) : 0

            let bloat: BloatLevel
            if isCompressed {
                bloat = .compressedBySwipeClean
            } else if estPct >= 45 || isRAW || isScreenRec {
                bloat = .highBloat
            } else if estPct >= 20 {
                bloat = .moderate
            } else {
                bloat = .alreadyLean
            }

            let dateStr = ph.creationDate?.formatted(date: .abbreviated, time: .shortened) ?? "Unknown Date"

            return MediaXRayReport(
                fileSizeBytes: bytes,
                bloatLevel: bloat,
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
                estimatedOutputBytes: estOutput,
                estimatedSavingsPercent: estPct,
                isScreenRecording: isScreenRec,
                isRAW: isRAW
            )
        }.value
    }
}
