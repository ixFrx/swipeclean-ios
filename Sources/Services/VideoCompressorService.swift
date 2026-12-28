import AVFoundation
import CoreMedia
import Foundation
import Photos
import os

/// Resolution presets for the 60fps-preserving HEVC video compressor.
enum VideoCompressionPreset: String, CaseIterable, Identifiable, Sendable {
    case qhd1440p
    case fullHD1080p
    case hd720p

    var id: String { rawValue }

    var title: String {
        switch self {
        case .qhd1440p:
            return "2K (1440p)"
        case .fullHD1080p:
            return "1080p"
        case .hd720p:
            return "720p"
        }
    }

    var targetShortEdge: CGFloat {
        switch self {
        case .qhd1440p:
            return 1440
        case .fullHD1080p:
            return 1080
        case .hd720p:
            return 720
        }
    }

    /// Target HEVC average bitrate (bits/sec) tailored for native high-FPS vs standard-FPS playback.
    func targetBitrate(forFPS fps: Double) -> Int {
        let isHighFPS = fps >= 45.0
        switch self {
        case .qhd1440p:
            return isHighFPS ? 14_000_000 : 9_000_000
        case .fullHD1080p:
            return isHighFPS ? 9_000_000 : 5_500_000
        case .hd720p:
            return isHighFPS ? 4_500_000 : 2_800_000
        }
    }

    func bitrateLabel(forFPS fps: Double) -> String {
        let mbps = Double(targetBitrate(forFPS: fps)) / 1_000_000.0
        if mbps.truncatingRemainder(dividingBy: 1) == 0 {
            return String(format: "~%.0f Mbps HEVC", mbps)
        }
        return String(format: "~%.1f Mbps HEVC", mbps)
    }

    /// Determines whether this preset makes sense for the inspected source video.
    func isEnabled(for specs: VideoSourceSpecs) -> Bool {
        let shortEdge = specs.shortEdge
        switch self {
        case .qhd1440p:
            return shortEdge > 1440
        case .fullHD1080p:
            if shortEdge > 1080 { return true }
            let target = Double(targetBitrate(forFPS: specs.nominalFPS))
            return specs.estimatedBitrate > target * 1.25
        case .hd720p:
            return true
        }
    }
}

/// Source video specifications displayed in the Shrink sheet prior to transcoding.
struct VideoSourceSpecs: Sendable {
    let displayWidth: Int
    let displayHeight: Int
    let naturalSize: CGSize
    let nominalFPS: Double
    let duration: TimeInterval
    let fileSizeBytes: Int64
    let estimatedBitrate: Double

    var shortEdge: CGFloat {
        min(CGFloat(displayWidth), CGFloat(displayHeight))
    }

    var formattedFPS: String {
        let rounded = nominalFPS.rounded()
        if abs(nominalFPS - rounded) < 0.2 {
            return "\(Int(rounded)) fps"
        }
        return String(format: "%.1f fps", nominalFPS)
    }

    var summaryLine: String {
        var parts: [String] = []
        if displayWidth > 0 && displayHeight > 0 {
            parts.append("\(displayWidth)×\(displayHeight)")
        }
        if nominalFPS > 0 {
            parts.append(formattedFPS)
        }
        if fileSizeBytes > 0 {
            parts.append(ByteSizeFormatter.format(fileSizeBytes))
        } else {
            parts.append("iCloud")
        }
        return parts.joined(separator: " • ")
    }
}

/// Progress phase emitted while fetching from iCloud and transcoding via `AVAssetReader`/`AVAssetWriter`.
enum VideoCompressionProgress: Sendable {
    case downloadingFromCloud(Double)
    case transcoding(Double)
    case savingToLibrary
}

/// Final outcome after transcoding and size comparison.
enum VideoCompressionResult: Sendable {
    case saved(originalBytes: Int64, compressedBytes: Int64, preservedFPS: Double)
    case alreadyOptimized(originalBytes: Int64, attemptedBytes: Int64)
}

enum VideoCompressionError: LocalizedError, Sendable {
    case missingVideoTrack
    case unavailableAVAsset
    case failedToStartPipeline(String)
    case transcodingFailed(String)

    var errorDescription: String? {
        switch self {
        case .missingVideoTrack:
            return "Could not read a valid video track from this asset."
        case .unavailableAVAsset:
            return "Unable to load this video from Photos or iCloud."
        case .failedToStartPipeline(let detail):
            return "Could not initialize hardware encoder: \(detail)"
        case .transcodingFailed(let detail):
            return "Video compression failed: \(detail)"
        }
    }
}

private struct SendableAVAssetBox: @unchecked Sendable {
    let avAsset: AVAsset
}

private struct SendablePHAssetBox: @unchecked Sendable {
    let asset: PHAsset
}

/// Thread-safe cancellation token shared between SwiftUI UI controls, PhotoKit iCloud fetches,
/// and `AVAssetReader`/`AVAssetWriter` serial processing queues.
final class CompressionCancellationHandle: @unchecked Sendable {
    private struct State {
        var isCancelled = false
        var photoRequestID: PHImageRequestID = PHInvalidImageRequestID
        var reader: AVAssetReader?
        var writer: AVAssetWriter?
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    var isCancelled: Bool {
        lock.withLock { $0.isCancelled }
    }

    func setPhotoRequestID(_ id: PHImageRequestID) {
        let shouldCancelNow: Bool = lock.withLock { state in
            state.photoRequestID = id
            return state.isCancelled
        }
        if shouldCancelNow && id != PHInvalidImageRequestID {
            PHImageManager.default().cancelImageRequest(id)
        }
    }

    func attachPipeline(reader: AVAssetReader, writer: AVAssetWriter) {
        let shouldCancelNow: Bool = lock.withLock { state in
            state.reader = reader
            state.writer = writer
            return state.isCancelled
        }
        if shouldCancelNow {
            reader.cancelReading()
            writer.cancelWriting()
        }
    }

    func cancel() {
        let targets: (PHImageRequestID, AVAssetReader?, AVAssetWriter?) = lock.withLock { state in
            state.isCancelled = true
            let requestID = state.photoRequestID
            state.photoRequestID = PHInvalidImageRequestID
            let reader = state.reader
            let writer = state.writer
            return (requestID, reader, writer)
        }

        if targets.0 != PHInvalidImageRequestID {
            PHImageManager.default().cancelImageRequest(targets.0)
        }
        targets.1?.cancelReading()
        targets.2?.cancelWriting()
    }
}

/// Hardware-accelerated HEVC video transcoder built directly on `AVAssetReader` + `AVAssetWriter`
/// so native source frame rates (including 60fps / 120fps) and exact presentation timestamps are
/// strictly preserved without frame dropping or upsampling.
enum VideoCompressorService {
    /// Inspects source dimensions, frame rate, duration, and byte size asynchronously.
    static func inspectSpecs(
        for phAsset: PHAsset,
        knownByteSize: Int64?,
        cancellation: CompressionCancellationHandle
    ) async throws -> VideoSourceSpecs {
        let byteSize: Int64
        if let knownByteSize, knownByteSize > 0 {
            byteSize = knownByteSize
        } else {
            let box = SendablePHAssetBox(asset: phAsset)
            byteSize = await Task.detached(priority: .userInitiated) {
                FileSizeCacheStore.computeAssetByteSize(box.asset)
            }.value
        }

        // First try local metadata without waiting for a full iCloud download if possible.
        let localAVAsset = try? await requestAVAsset(
            for: phAsset,
            allowNetwork: false,
            cancellation: cancellation,
            onCloudProgress: { _ in }
        )

        if let avAsset = localAVAsset?.avAsset,
           let videoTrack = try? await avAsset.loadTracks(withMediaType: .video).first
        {
            let naturalSize = (try? await videoTrack.load(.naturalSize)) ?? CGSize(width: phAsset.pixelWidth, height: phAsset.pixelHeight)
            let preferredTransform = (try? await videoTrack.load(.preferredTransform)) ?? .identity
            let nominalFPS = Double((try? await videoTrack.load(.nominalFrameRate)) ?? 30)
            let dataRate = Double((try? await videoTrack.load(.estimatedDataRate)) ?? 0)
            let transformed = naturalSize.applying(preferredTransform)
            let displayW = max(1, Int(abs(transformed.width).rounded()))
            let displayH = max(1, Int(abs(transformed.height).rounded()))
            let fallbackBitrate = phAsset.duration > 0 ? (Double(byteSize) * 8.0 / phAsset.duration) : 0

            return VideoSourceSpecs(
                displayWidth: displayW,
                displayHeight: displayH,
                naturalSize: naturalSize,
                nominalFPS: nominalFPS > 0 ? nominalFPS : 30.0,
                duration: phAsset.duration,
                fileSizeBytes: byteSize,
                estimatedBitrate: dataRate > 0 ? dataRate : fallbackBitrate
            )
        }

        // Fallback for un-downloaded iCloud videos: use PHAsset metadata immediately until user starts Shrink.
        let fallbackBitrate = (phAsset.duration > 0 && byteSize > 0)
            ? (Double(byteSize) * 8.0 / phAsset.duration)
            : 25_000_000.0
        return VideoSourceSpecs(
            displayWidth: phAsset.pixelWidth,
            displayHeight: phAsset.pixelHeight,
            naturalSize: CGSize(width: phAsset.pixelWidth, height: phAsset.pixelHeight),
            nominalFPS: 30.0,
            duration: phAsset.duration,
            fileSizeBytes: byteSize,
            estimatedBitrate: fallbackBitrate
        )
    }

    /// Transcodes the video via hardware HEVC while strictly preserving exact source FPS and orientation,
    /// compares output vs original byte size, and saves to the Photo Library preserving date & location
    /// only when the output is genuinely smaller.
    static func compressAndSave(
        phAsset: PHAsset,
        preset: VideoCompressionPreset,
        knownOriginalBytes: Int64,
        cancellation: CompressionCancellationHandle,
        onProgress: @escaping @Sendable (VideoCompressionProgress) -> Void
    ) async throws -> VideoCompressionResult {
        if cancellation.isCancelled { throw CancellationError() }

        let avAssetBox = try await requestAVAsset(
            for: phAsset,
            allowNetwork: true,
            cancellation: cancellation,
            onCloudProgress: { progress in
                onProgress(.downloadingFromCloud(progress))
            }
        )
        if cancellation.isCancelled { throw CancellationError() }

        let avAsset = avAssetBox.avAsset
        let videoTracks = try await avAsset.loadTracks(withMediaType: .video)
        guard let videoTrack = videoTracks.first else {
            throw VideoCompressionError.missingVideoTrack
        }

        let naturalSize = try await videoTrack.load(.naturalSize)
        let preferredTransform = try await videoTrack.load(.preferredTransform)
        let nominalFPS = Double(try await videoTrack.load(.nominalFrameRate))
        let effectiveFPS = nominalFPS > 0 ? nominalFPS : 30.0
        let durationTime = try await avAsset.load(.duration)
        let durationSeconds = max(durationTime.seconds.isFinite ? durationTime.seconds : phAsset.duration, 0.1)

        // Resolve exact original file size (after iCloud download if previously 0).
        var originalBytes = knownOriginalBytes
        if originalBytes <= 0 {
            if let urlAsset = avAsset as? AVURLAsset,
               let values = try? urlAsset.url.resourceValues(forKeys: [.fileSizeKey]),
               let fileSize = values.fileSize
            {
                originalBytes = Int64(fileSize)
            } else {
                originalBytes = FileSizeCacheStore.computeAssetByteSize(phAsset)
            }
        }

        let audioTracks = (try? await avAsset.loadTracks(withMediaType: .audio)) ?? []
        let audioTrack = audioTracks.first

        // Compute even output dimensions preserving exact aspect ratio of raw sensor naturalSize.
        let outputDimensions = computeOutputDimensions(
            naturalSize: naturalSize,
            targetShortEdge: preset.targetShortEdge
        )
        let targetBitrate = preset.targetBitrate(forFPS: effectiveFPS)

        // Prepare clean temporary output file.
        let tempOutputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("swipeclean_hevc_\(UUID().uuidString).mov")
        defer {
            try? FileManager.default.removeItem(at: tempOutputURL)
        }

        try await runReaderWriterTranscode(
            avAsset: avAsset,
            videoTrack: videoTrack,
            audioTrack: audioTrack,
            outputURL: tempOutputURL,
            outputDimensions: outputDimensions,
            preferredTransform: preferredTransform,
            effectiveFPS: effectiveFPS,
            targetBitrate: targetBitrate,
            durationSeconds: durationSeconds,
            cancellation: cancellation,
            onProgress: { progress in
                onProgress(.transcoding(progress))
            }
        )

        if cancellation.isCancelled { throw CancellationError() }

        let outputValues = try tempOutputURL.resourceValues(forKeys: [.fileSizeKey])
        let compressedBytes = Int64(outputValues.fileSize ?? 0)

        // Only save if the compressed video is actually smaller than the original.
        if originalBytes > 0 && compressedBytes >= originalBytes {
            return .alreadyOptimized(originalBytes: originalBytes, attemptedBytes: compressedBytes)
        }

        onProgress(.savingToLibrary)

        let originalCreationDate = phAsset.creationDate
        let originalLocation = phAsset.location

        try await PHPhotoLibrary.shared().performChanges {
            let creationRequest = PHAssetCreationRequest.forAsset()
            creationRequest.addResource(with: .video, fileURL: tempOutputURL, options: nil)
            creationRequest.creationDate = originalCreationDate
            creationRequest.location = originalLocation
        }

        return .saved(
            originalBytes: max(originalBytes, compressedBytes),
            compressedBytes: compressedBytes,
            preservedFPS: effectiveFPS
        )
    }

    // MARK: - Private Pipeline Helpers

    private static func requestAVAsset(
        for phAsset: PHAsset,
        allowNetwork: Bool,
        cancellation: CompressionCancellationHandle,
        onCloudProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> SendableAVAssetBox {
        try await withCheckedThrowingContinuation { continuation in
            let resumeGuard = OSAllocatedUnfairLock(initialState: false)
            let options = PHVideoRequestOptions()
            options.isNetworkAccessAllowed = allowNetwork
            options.deliveryMode = .highQualityFormat
            options.version = .current
            options.progressHandler = { progress, error, _, _ in
                guard error == nil else { return }
                onCloudProgress(progress)
            }

            let requestID = PHImageManager.default().requestAVAsset(
                forVideo: phAsset,
                options: options
            ) { avAsset, _, info in
                let alreadyResumed = resumeGuard.withLock { flag -> Bool in
                    if flag { return true }
                    flag = true
                    return false
                }
                guard !alreadyResumed else { return }

                let isCancelled = (info?[PHImageCancelledKey] as? Bool) ?? false
                if isCancelled || cancellation.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                if let error = info?[PHImageErrorKey] as? Error {
                    continuation.resume(throwing: error)
                    return
                }
                guard let avAsset else {
                    continuation.resume(throwing: VideoCompressionError.unavailableAVAsset)
                    return
                }
                continuation.resume(returning: SendableAVAssetBox(avAsset: avAsset))
            }

            cancellation.setPhotoRequestID(requestID)
        }
    }

    private static func computeOutputDimensions(
        naturalSize: CGSize,
        targetShortEdge: CGFloat
    ) -> (width: Int, height: Int) {
        let rawWidth = max(2, abs(naturalSize.width))
        let rawHeight = max(2, abs(naturalSize.height))
        let sourceShortEdge = min(rawWidth, rawHeight)

        let scale = sourceShortEdge > targetShortEdge ? (targetShortEdge / sourceShortEdge) : 1.0
        let scaledW = makeEven(rawWidth * scale)
        let scaledH = makeEven(rawHeight * scale)
        return (scaledW, scaledH)
    }

    private static func makeEven(_ value: CGFloat) -> Int {
        let rounded = Int(value.rounded())
        let even = rounded - (rounded % 2)
        return max(2, even)
    }

    /// Preserves exact rotation & mirroring from `preferredTransform` while zeroing stale source-resolution translations.
    private static func normalizedTransform(_ transform: CGAffineTransform) -> CGAffineTransform {
        CGAffineTransform(
            a: transform.a,
            b: transform.b,
            c: transform.c,
            d: transform.d,
            tx: 0,
            ty: 0
        )
    }

    private static func runReaderWriterTranscode(
        avAsset: AVAsset,
        videoTrack: AVAssetTrack,
        audioTrack: AVAssetTrack?,
        outputURL: URL,
        outputDimensions: (width: Int, height: Int),
        preferredTransform: CGAffineTransform,
        effectiveFPS: Double,
        targetBitrate: Int,
        durationSeconds: Double,
        cancellation: CompressionCancellationHandle,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws {
        // Inspect audio parameters asynchronously before entering the reader/writer session.
        var audioSampleRate: Double = 44_100
        var audioChannels: Int = 2
        if let audioTrack {
            if let descriptions = try? await audioTrack.load(.formatDescriptions),
               let firstDesc = descriptions.first,
               let asbd = firstDesc.audioStreamBasicDescription
            {
                if asbd.mSampleRate > 0 {
                    audioSampleRate = asbd.mSampleRate
                }
                if asbd.mChannelsPerFrame > 0 {
                    audioChannels = min(max(Int(asbd.mChannelsPerFrame), 1), 2)
                }
            }
        }

        let reader = try AVAssetReader(asset: avAsset)
        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mov)
        writer.shouldOptimizeForNetworkUse = true

        // Video reader output: hardware-native biplanar 4:2:0 NV12 pixel buffers.
        let videoReaderSettings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        ]
        let videoReaderOutput = AVAssetReaderTrackOutput(
            track: videoTrack,
            outputSettings: videoReaderSettings
        )
        videoReaderOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(videoReaderOutput) else {
            throw VideoCompressionError.failedToStartPipeline("Cannot attach video reader output.")
        }
        reader.add(videoReaderOutput)

        // Video writer input: hardware HEVC strictly forwarding original sample timestamps (exact FPS preserved).
        let roundedFPS = max(1, Int(effectiveFPS.rounded()))
        let compressionProperties: [String: Any] = [
            AVVideoAverageBitRateKey: targetBitrate,
            AVVideoExpectedSourceFrameRateKey: roundedFPS,
            AVVideoMaxKeyFrameIntervalKey: roundedFPS,
            AVVideoAllowFrameReorderingKey: true
        ]
        let videoWriterSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: outputDimensions.width,
            AVVideoHeightKey: outputDimensions.height,
            AVVideoScalingModeKey: AVVideoScalingModeResizeAspect,
            AVVideoCompressionPropertiesKey: compressionProperties
        ]
        let videoWriterInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoWriterSettings)
        videoWriterInput.expectsMediaDataInRealTime = false
        videoWriterInput.transform = normalizedTransform(preferredTransform)
        guard writer.canAdd(videoWriterInput) else {
            throw VideoCompressionError.failedToStartPipeline("Cannot attach HEVC video writer input.")
        }
        writer.add(videoWriterInput)

        // Optional audio track pipeline (PCM decode -> clean 128 kbps AAC encode).
        var audioReaderOutput: AVAssetReaderTrackOutput?
        var audioWriterInput: AVAssetWriterInput?

        if let audioTrack {
            let pcmSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: audioSampleRate,
                AVNumberOfChannelsKey: audioChannels,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsNonInterleaved: false
            ]
            let aOutput = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: pcmSettings)
            aOutput.alwaysCopiesSampleData = false

            let aacSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVEncoderBitRateKey: 128_000,
                AVSampleRateKey: audioSampleRate,
                AVNumberOfChannelsKey: audioChannels
            ]
            let aInput = AVAssetWriterInput(mediaType: .audio, outputSettings: aacSettings)
            aInput.expectsMediaDataInRealTime = false

            if reader.canAdd(aOutput) && writer.canAdd(aInput) {
                reader.add(aOutput)
                writer.add(aInput)
                audioReaderOutput = aOutput
                audioWriterInput = aInput
            }
        }

        cancellation.attachPipeline(reader: reader, writer: writer)

        guard reader.startReading() else {
            let msg = reader.error?.localizedDescription ?? "Reader failed to start."
            throw VideoCompressionError.failedToStartPipeline(msg)
        }
        guard writer.startWriting() else {
            reader.cancelReading()
            let msg = writer.error?.localizedDescription ?? "Writer failed to start."
            throw VideoCompressionError.failedToStartPipeline(msg)
        }
        writer.startSession(atSourceTime: .zero)

        let session = TranscodeExecutionSession(
            reader: reader,
            writer: writer,
            videoOutput: videoReaderOutput,
            videoInput: videoWriterInput,
            audioOutput: audioReaderOutput,
            audioInput: audioWriterInput,
            durationSeconds: durationSeconds,
            cancellation: cancellation,
            onProgress: onProgress
        )

        try await session.execute()
    }
}

/// Coordinates concurrent serial video & audio `requestMediaDataWhenReady` pumps cleanly
/// and guarantees single-resume completion on success, error, or cancellation.
private final class TranscodeExecutionSession: @unchecked Sendable {
    private let reader: AVAssetReader
    private let writer: AVAssetWriter
    private let videoOutput: AVAssetReaderTrackOutput
    private let videoInput: AVAssetWriterInput
    private let audioOutput: AVAssetReaderTrackOutput?
    private let audioInput: AVAssetWriterInput?
    private let durationSeconds: Double
    private let cancellation: CompressionCancellationHandle
    private let onProgress: @Sendable (Double) -> Void

    private let videoQueue = DispatchQueue(label: "com.fahad.swipeclean.compress.video", qos: .userInitiated)
    private let audioQueue = DispatchQueue(label: "com.fahad.swipeclean.compress.audio", qos: .userInitiated)
    private let stateLock = OSAllocatedUnfairLock(initialState: PumpState())

    private struct PumpState {
        var videoFinished = false
        var audioFinished = false
        var failureError: Error?
        var lastReportedProgress: Double = -1
    }

    init(
        reader: AVAssetReader,
        writer: AVAssetWriter,
        videoOutput: AVAssetReaderTrackOutput,
        videoInput: AVAssetWriterInput,
        audioOutput: AVAssetReaderTrackOutput?,
        audioInput: AVAssetWriterInput?,
        durationSeconds: Double,
        cancellation: CompressionCancellationHandle,
        onProgress: @escaping @Sendable (Double) -> Void
    ) {
        self.reader = reader
        self.writer = writer
        self.videoOutput = videoOutput
        self.videoInput = videoInput
        self.audioOutput = audioOutput
        self.audioInput = audioInput
        self.durationSeconds = durationSeconds
        self.cancellation = cancellation
        self.onProgress = onProgress
    }

    func execute() async throws {
        let group = DispatchGroup()

        group.enter()
        videoInput.requestMediaDataWhenReady(on: videoQueue) { [self] in
            while videoInput.isReadyForMoreMediaData {
                if cancellation.isCancelled {
                    finishVideoTrack(group: group, error: CancellationError())
                    return
                }

                if reader.status == .reading, let sampleBuffer = videoOutput.copyNextSampleBuffer() {
                    let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
                    if pts.isFinite && pts >= 0 {
                        let progress = min(max(pts / durationSeconds, 0), 0.99)
                        let shouldEmit = stateLock.withLock { state -> Bool in
                            if progress - state.lastReportedProgress >= 0.015 {
                                state.lastReportedProgress = progress
                                return true
                            }
                            return false
                        }
                        if shouldEmit {
                            onProgress(progress)
                        }
                    }

                    if !videoInput.append(sampleBuffer) {
                        let err = writer.error ?? VideoCompressionError.transcodingFailed("Video encoder rejected frame.")
                        finishVideoTrack(group: group, error: err)
                        return
                    }
                } else {
                    let err: Error? = (reader.status == .failed)
                        ? (reader.error ?? VideoCompressionError.transcodingFailed("Video reader failed."))
                        : nil
                    finishVideoTrack(group: group, error: err)
                    return
                }
            }
        }

        if let audioInput, let audioOutput {
            group.enter()
            audioInput.requestMediaDataWhenReady(on: audioQueue) { [self] in
                while audioInput.isReadyForMoreMediaData {
                    if cancellation.isCancelled {
                        finishAudioTrack(group: group, error: CancellationError())
                        return
                    }

                    if reader.status == .reading, let sampleBuffer = audioOutput.copyNextSampleBuffer() {
                        if !audioInput.append(sampleBuffer) {
                            let err = writer.error ?? VideoCompressionError.transcodingFailed("Audio encoder rejected buffer.")
                            finishAudioTrack(group: group, error: err)
                            return
                        }
                    } else {
                        let err: Error? = (reader.status == .failed)
                            ? (reader.error ?? VideoCompressionError.transcodingFailed("Audio reader failed."))
                            : nil
                        finishAudioTrack(group: group, error: err)
                        return
                    }
                }
            }
        }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            group.notify(queue: videoQueue) { [self] in
                let recordedError = stateLock.withLock { $0.failureError }

                if cancellation.isCancelled || recordedError is CancellationError {
                    reader.cancelReading()
                    writer.cancelWriting()
                    continuation.resume(throwing: CancellationError())
                    return
                }

                if let recordedError {
                    reader.cancelReading()
                    writer.cancelWriting()
                    continuation.resume(throwing: recordedError)
                    return
                }

                if reader.status == .failed {
                    writer.cancelWriting()
                    continuation.resume(
                        throwing: reader.error ?? VideoCompressionError.transcodingFailed("Reader failed.")
                    )
                    return
                }

                writer.finishWriting { [self] in
                    if cancellation.isCancelled {
                        continuation.resume(throwing: CancellationError())
                    } else if writer.status == .completed {
                        onProgress(1.0)
                        continuation.resume(returning: ())
                    } else {
                        let msg = writer.error?.localizedDescription ?? "Writer did not finish cleanly."
                        continuation.resume(throwing: VideoCompressionError.transcodingFailed(msg))
                    }
                }
            }
        }
    }

    private func finishVideoTrack(group: DispatchGroup, error: Error?) {
        let shouldLeave = stateLock.withLock { state -> Bool in
            if state.videoFinished { return false }
            state.videoFinished = true
            if let error, state.failureError == nil {
                state.failureError = error
            }
            return true
        }
        guard shouldLeave else { return }
        videoInput.markAsFinished()
        if error != nil {
            reader.cancelReading()
        }
        group.leave()
    }

    private func finishAudioTrack(group: DispatchGroup, error: Error?) {
        let shouldLeave = stateLock.withLock { state -> Bool in
            if state.audioFinished { return false }
            state.audioFinished = true
            if let error, state.failureError == nil {
                state.failureError = error
            }
            return true
        }
        guard shouldLeave else { return }
        audioInput?.markAsFinished()
        if error != nil {
            reader.cancelReading()
        }
        group.leave()
    }
}
