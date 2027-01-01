import CoreGraphics
import Foundation

/// Crystal-clear, honest reason why SwipeClean will skip (or skipped) an item.
enum CompressionSkipReason: Equatable, Hashable, Sendable {
    case livePhotoProtected
    case alreadyShrunkBySwipeClean
    case alreadyLean(detail: String)
    case outputWithinThreshold(thresholdPercent: Int)

    /// Concise micro-reason displayed after `"Skipped • "` in ActiveWaveRunnerView & Diagnostics.
    var runnerLabel: String {
        switch self {
        case .livePhotoProtected:
            return L10n.pick("Live Photo (Protected)", ar: "صورة حية (محمية)")
        case .alreadyShrunkBySwipeClean:
            return L10n.pick("Already Shrunk Previously", ar: "مضغوط مسبقاً")
        case .alreadyLean(let detail):
            return detail.isEmpty
                ? L10n.pick("Already Lean", ar: "حجمه مثالي بالفعل")
                : L10n.pick("Already Lean (\(detail))", ar: "حجمه مثالي بالفعل (\(L10n.t(detail)))")
        case .outputWithinThreshold(let pct):
            return L10n.pick("Output Within \(pct)% of Original", ar: "التوفير أقل من \(pct)% من الأصل")
        }
    }

    /// Honest badge headline shown in `MediaXRayInspectorView`.
    var xrayBadgeTitle: String {
        switch self {
        case .livePhotoProtected:
            return L10n.pick("Skipped in Batch (Live Photo)", ar: "يُتخطى في الدفعات (صورة حية)")
        case .alreadyShrunkBySwipeClean:
            return L10n.pick("Compressed by SwipeClean ✓", ar: "مضغوط عبر SwipeClean ✓")
        case .alreadyLean:
            return L10n.pick("Already Lean", ar: "حجمه مثالي بالفعل")
        case .outputWithinThreshold:
            return L10n.pick("Already Optimal", ar: "مضغوط بأفضل شكل بالفعل")
        }
    }

    /// Plain-English / Arabic explanation shown inside `MediaXRayInspectorView`.
    var xrayExplanation: String {
        switch self {
        case .livePhotoProtected:
            return L10n.pick(
                "Live Photo protection is ON — Batch Shrink skips this item. Change Live Photo mode in Shrink Settings, or tap Shrink Now below to shrink this one.",
                ar: "تخطي الصور الحية مفعّل في الدفعات. يمكنك تغيير خيار الصور الحية من إعدادات الضغط أو الضغط على «ضغط الآن» أدناه."
            )
        case .alreadyShrunkBySwipeClean:
            return L10n.pick(
                "Already optimized by SwipeClean and skipped automatically in future batches.",
                ar: "تم ضغطه مسبقاً بواسطة SwipeClean ويُتخطى تلقائياً في الدفعات القادمة."
            )
        case .alreadyLean(let detail):
            return detail.isEmpty
                ? L10n.pick("Already lean under your current quality preset.", ar: "حجم الملف مثالي بالفعل وفق إعدادات الجودة الحالية.")
                : L10n.pick(
                    "Already lean (\(detail)) under your current quality preset.",
                    ar: "حجم الملف مثالي بالفعل (\(L10n.t(detail))) وفق إعدادات الجودة الحالية."
                )
        case .outputWithinThreshold(let pct):
            return L10n.pick(
                "Compressed output stayed within \(pct)% of the original at safe OLED quality.",
                ar: "النسخة المضغوطة بقيت ضمن \(pct)% من حجم الأصل مع الحفاظ على الجودة."
            )
        }
    }
}

/// Single-source-of-truth compression forecast shared by:
/// - **Media X-Ray Inspector** (live estimate & bloat badge)
/// - **Shrink Hub & Wave Planner** (smart pre-filtering before Top 10 / 50 / 100 / Waves)
/// - **Chunked Batch Engine** (pre-download skip gate to avoid wasted iCloud downloads)
/// - **PhotoCompressorService & VideoCompressorService** (matching pre-encode rules)
enum CompressionPlan: Equatable, Sendable {
    case willSkip(reason: CompressionSkipReason)
    case willCompress(
        estimatedOutputBytes: Int64,
        estimatedSavingsPercent: Int,
        actionSummary: String
    )

    var willSkip: Bool {
        if case .willSkip = self { return true }
        return false
    }

    var skipReason: CompressionSkipReason? {
        if case .willSkip(let reason) = self { return reason }
        return nil
    }

    var estimatedOutputBytes: Int64? {
        if case .willCompress(let bytes, _, _) = self { return bytes }
        return nil
    }

    var estimatedSavingsPercent: Int {
        if case .willCompress(_, let pct, _) = self { return pct }
        return 0
    }

    var actionSummary: String? {
        if case .willCompress(_, _, let summary) = self { return summary }
        return nil
    }
}

/// Pure-logic, zero-I/O compression decision & estimation engine.
/// Guarantees 100% alignment between Media X-Ray, Single Shrink, Shrink Hub pre-filtering,
/// Wave Planner, and `ChunkedBatchEngine` execution!
enum CompressionPlanner {
    /// Bloated still-image density threshold (bytes per megapixel) above which
    /// `PhotoCompressorService` applies fast in-memory adaptive quality step-down.
    /// `160_000 B/MP` ≈ `1.92 MB` for 12 MP, `3.84 MB` for 24 MP.
    static let photoAdaptiveBloatBytesPerMP: Double = 160_000.0

    /// Minimum savings required to save a photo copy (8%).
    static let photoMinimumSavingsFraction: Double = 0.08
    /// Minimum savings required to save a non-trimmed video copy (5%).
    static let videoMinimumSavingsFraction: Double = 0.05

    /// Margin over `floorBps` below which an already-HEVC, non-downscaled, non-FPS-capped video is skipped.
    static let videoLeanFloorMargin: Double = 1.20

    /// Hard mathematical invariant shared across Photo & Video compressors and UI sheets:
    /// returns `true` iff `outputBytes` saves strictly `>= minFraction` of `reclaimableOriginalBytes`.
    /// Guarantees it is structurally impossible to report "Output (X) stayed within N% of Y"
    /// unless `Double(Y - X) / Double(Y) < N%` is literally true.
    static func meetsMinimumSavings(
        reclaimableOriginalBytes: Int64,
        outputBytes: Int64,
        minFraction: Double
    ) -> Bool {
        guard reclaimableOriginalBytes > 0, outputBytes > 0 else { return false }
        guard outputBytes < reclaimableOriginalBytes else { return false }
        let savedFraction = Double(reclaimableOriginalBytes - outputBytes) / Double(reclaimableOriginalBytes)
        return savedFraction >= minFraction
    }

    // MARK: - Unified Entry Point from Cached `AssetMetadataRecord`

    static func plan(
        record: AssetMetadataRecord,
        isAlreadyShrunk: Bool,
        settings: CompressionSettings,
        respectSkipAlreadyShrunk: Bool = true,
        presetOverride: PhotoShrinkPreset? = nil,
        livePhotoOverride: LivePhotoHandlingMode? = nil,
        videoCapShortEdgeOverride: CGFloat? = nil,
        knownVideoBitrateBps: Double? = nil,
        knownIsSourceHEVC: Bool? = nil,
        knownActualFPS: Double? = nil,
        knownStillPhotoBytes: Int64? = nil,
        knownPairedVideoBytes: Int64? = nil
    ) -> CompressionPlan {
        if respectSkipAlreadyShrunk && isAlreadyShrunk {
            return .willSkip(reason: .alreadyShrunkBySwipeClean)
        }

        // Un-enriched legacy size-only records lack mediaType/dimensions — never misroute a video into planPhoto!
        guard record.isEnriched && (record.isVideo || record.isPhoto) else {
            return .willCompress(
                estimatedOutputBytes: 0,
                estimatedSavingsPercent: 30,
                actionSummary: L10n.pick("Optimize Media", ar: "تحسين وضغط الوسائط")
            )
        }

        if record.isVideo {
            return planVideo(
                displayWidth: record.pixelWidth,
                displayHeight: record.pixelHeight,
                duration: record.duration,
                fileSizeBytes: record.fileSizeBytes,
                nominalFPS: knownActualFPS ?? record.nominalFPS,
                bitrateBps: knownVideoBitrateBps ?? record.estimatedVideoBitrateBps ?? 0,
                isSourceHEVC: knownIsSourceHEVC ?? record.isVideoHEVC,
                isScreenRecording: record.isScreenRecording,
                isAlreadyShrunk: isAlreadyShrunk,
                settings: settings,
                respectSkipAlreadyShrunk: respectSkipAlreadyShrunk,
                capShortEdgeOverride: videoCapShortEdgeOverride
            )
        } else {
            return planPhoto(
                pixelWidth: record.pixelWidth,
                pixelHeight: record.pixelHeight,
                totalFileSizeBytes: record.fileSizeBytes,
                stillImageBytes: knownStillPhotoBytes ?? record.stillPhotoBytes,
                pairedVideoBytes: knownPairedVideoBytes ?? record.pairedVideoBytes,
                isRAW: record.isRAW,
                isPNG: record.isPNG,
                isHEIC: record.isHEIC,
                isLivePhoto: record.isLivePhoto,
                isScreenshot: record.isScreenshot,
                isAlreadyShrunk: isAlreadyShrunk,
                settings: settings,
                respectSkipAlreadyShrunk: respectSkipAlreadyShrunk,
                presetOverride: presetOverride,
                livePhotoOverride: livePhotoOverride
            )
        }
    }

    // MARK: - Unified Photo Decision & Estimator

    static func planPhoto(
        pixelWidth: Int,
        pixelHeight: Int,
        totalFileSizeBytes: Int64,
        stillImageBytes: Int64? = nil,
        pairedVideoBytes: Int64? = nil,
        isRAW: Bool,
        isPNG: Bool,
        isHEIC: Bool,
        isLivePhoto: Bool,
        isScreenshot: Bool,
        isAlreadyShrunk: Bool,
        settings: CompressionSettings,
        respectSkipAlreadyShrunk: Bool = true,
        presetOverride: PhotoShrinkPreset? = nil,
        livePhotoOverride: LivePhotoHandlingMode? = nil
    ) -> CompressionPlan {
        if respectSkipAlreadyShrunk && isAlreadyShrunk {
            return .willSkip(reason: .alreadyShrunkBySwipeClean)
        }

        let liveMode = livePhotoOverride ?? settings.livePhotoMode
        if isLivePhoto && liveMode == .skip {
            return .willSkip(reason: .livePhotoProtected)
        }

        let quality = presetOverride?.quality ?? settings.effectivePhotoQuality
        let maxLongEdge: Int? = (presetOverride != nil)
            ? presetOverride?.maxLongEdge
            : settings.effectivePhotoMaxLongEdge
        let leanThreshold = presetOverride?.leanHEICThresholdBytes ?? settings.effectivePhotoLeanThresholdBytes

        let sourceLongEdge = max(pixelWidth, pixelHeight)
        let willDownscale: Bool = {
            guard let cap = maxLongEdge, sourceLongEdge > 0 else { return false }
            return sourceLongEdge > cap
        }()

        let sourceMP: Double = {
            guard pixelWidth > 0 && pixelHeight > 0 else { return 12.0 }
            return max(0.3, Double(pixelWidth * pixelHeight) / 1_000_000.0)
        }()

        let downscaleAreaRatio: Double = {
            guard willDownscale, let cap = maxLongEdge, sourceLongEdge > 0 else { return 1.0 }
            let linear = Double(cap) / Double(sourceLongEdge)
            return max(0.05, linear * linear)
        }()
        let targetMP = max(0.3, sourceMP * downscaleAreaRatio)

        // Expected HEIC bytes-per-megapixel for a typical camera photo at `quality`
        // (0.85 -> ~145 KB/MP, 0.82 -> ~128 KB/MP, 0.75 -> ~92 KB/MP, 0.64 -> ~72 KB/MP)
        let nominalTargetBpm = expectedHEICBytesPerMP(quality: quality, isScreenshot: isScreenshot)

        // Branch A: Live Photo -> Keep Motion (shrinks both still HEIC + paired `.mov`)
        if isLivePhoto && liveMode == .shrinkKeepMotion {
            // If file size is unknown (unindexed iCloud), assume shrinkable
            if totalFileSizeBytes <= 0 {
                return .willCompress(
                    estimatedOutputBytes: 0,
                    estimatedSavingsPercent: 45,
                    actionSummary: L10n.pick("Shrink Live Photo + Video (Keep Motion)", ar: "ضغط الصورة الحية مع إبقاء الحركة")
                )
            }

            let resolvedStillBytes: Int64 = {
                if let s = stillImageBytes, s > 0 { return s }
                return Int64(Double(totalFileSizeBytes) * 0.38)
            }()
            let resolvedPairedBytes: Int64 = {
                if let v = pairedVideoBytes, v > 0 { return v }
                return max(0, totalFileSizeBytes - resolvedStillBytes)
            }()

            // Already tiny Live Photo (<1.8 MB combined) with no downscaling
            if !isRAW && !willDownscale && totalFileSizeBytes <= 1_800_000 {
                return .willSkip(reason: .alreadyLean(detail: "Compact Live Photo"))
            }

            let estStill = estimateStillOutputBytes(
                stillBytes: resolvedStillBytes,
                sourceMP: sourceMP,
                targetMP: targetMP,
                willDownscale: willDownscale,
                isRAW: isRAW,
                isPNG: isPNG,
                quality: quality,
                nominalTargetBpm: nominalTargetBpm
            )
            // Paired 3-sec Live Photo .mov typically shrinks to ~1.0–1.5 MB at 2.8 Mbps HEVC
            let estPairedVideo: Int64 = {
                guard resolvedPairedBytes > 0 else { return 0 }
                if resolvedPairedBytes <= 1_100_000 {
                    return Int64(Double(resolvedPairedBytes) * 0.85)
                }
                return min(resolvedPairedBytes, max(950_000, Int64(Double(resolvedPairedBytes) * 0.36)))
            }()

            let estCombined = min(totalFileSizeBytes, estStill + estPairedVideo)
            let savedBytes = max(0, totalFileSizeBytes - estCombined)
            let pct = totalFileSizeBytes > 0 ? Int((Double(savedBytes) / Double(totalFileSizeBytes) * 100.0).rounded()) : 0
            if pct < 8 {
                return .willSkip(reason: .alreadyLean(detail: "Compact Live Photo"))
            }
            return .willCompress(
                estimatedOutputBytes: estCombined,
                estimatedSavingsPercent: pct,
                actionSummary: L10n.pick("Shrink Live Photo + Video (Keep Motion)", ar: "ضغط الصورة الحية مع إبقاء الحركة")
            )
        }

        // Branch B: Live Photo -> Convert to Still HEIC (Max Savings)
        if isLivePhoto && liveMode == .convertToStill {
            if totalFileSizeBytes <= 0 {
                return .willCompress(
                    estimatedOutputBytes: 0,
                    estimatedSavingsPercent: 68,
                    actionSummary: L10n.pick("Convert Live Photo → Still HEIC", ar: "تحويل الصورة الحية إلى صورة HEIC ثابتة")
                )
            }
            let resolvedStillBytes: Int64 = {
                if let s = stillImageBytes, s > 0 { return s }
                return Int64(Double(totalFileSizeBytes) * 0.40)
            }()
            let estStill = estimateStillOutputBytes(
                stillBytes: resolvedStillBytes,
                sourceMP: sourceMP,
                targetMP: targetMP,
                willDownscale: willDownscale,
                isRAW: isRAW,
                isPNG: isPNG,
                quality: quality,
                nominalTargetBpm: nominalTargetBpm
            )
            let clampedOut = min(totalFileSizeBytes, estStill)
            let pct = totalFileSizeBytes > 0
                ? Int((Double(max(0, totalFileSizeBytes - clampedOut)) / Double(totalFileSizeBytes) * 100.0).rounded())
                : 68
            if pct < 8 && totalFileSizeBytes <= leanThreshold {
                return .willSkip(reason: .alreadyLean(detail: "Compact HEIC"))
            }
            return .willCompress(
                estimatedOutputBytes: clampedOut,
                estimatedSavingsPercent: max(pct, 10),
                actionSummary: L10n.pick("Convert Live Photo → Still HEIC", ar: "تحويل الصورة الحية إلى صورة HEIC ثابتة")
            )
        }

        // Branch C: Standard Still Photo, Screenshot, PNG, or ProRAW
        let activeStillBytes = (stillImageBytes ?? 0) > 0 ? (stillImageBytes ?? 0) : totalFileSizeBytes

        // Unindexed iCloud photo (size unknown yet): never falsely pre-skip
        if totalFileSizeBytes <= 0 {
            let summary = isRAW
                ? L10n.pick("Convert ProRAW → Display-P3 HEIC", ar: "تحويل ProRAW إلى HEIC بألوان P3")
                : L10n.pick("Encode Display-P3 HEIC", ar: "ضغط HEIC بألوان Display-P3")
            return .willCompress(
                estimatedOutputBytes: 0,
                estimatedSavingsPercent: isRAW ? 85 : (willDownscale ? 55 : 30),
                actionSummary: summary
            )
        }

        // Fast pre-encode lean check (shared identically with PhotoCompressorService!)
        // Always compare against total reclaimable original bytes so multi-resource/edited photos
        // (e.g. 6.2 MB total bundle with a 1.35 MB rendered still) are NEVER falsely pre-skipped!
        if !isRAW && !isPNG && isHEIC && !willDownscale && totalFileSizeBytes > 0 {
            if totalFileSizeBytes <= leanThreshold {
                return .willSkip(reason: .alreadyLean(detail: "Compact HEIC"))
            }
            let hasMultiResourceOverhead = activeStillBytes > 0
                && Double(totalFileSizeBytes) > Double(activeStillBytes) * 1.08
            if !hasMultiResourceOverhead && activeStillBytes > 0 {
                let bytesPerMP = Double(activeStillBytes) / sourceMP
                // If below adaptive bloat threshold AND already close to target quality density, don't promise big savings
                if bytesPerMP <= photoAdaptiveBloatBytesPerMP && bytesPerMP <= nominalTargetBpm * 1.10 {
                    return .willSkip(reason: .alreadyLean(detail: "Compact HEIC"))
                }
            }
        }

        if isPNG && !willDownscale && totalFileSizeBytes <= 300_000 {
            return .willSkip(reason: .alreadyLean(detail: "Tiny PNG"))
        }

        let estOutput = estimateStillOutputBytes(
            stillBytes: activeStillBytes,
            reclaimableTotalBytes: totalFileSizeBytes,
            sourceMP: sourceMP,
            targetMP: targetMP,
            willDownscale: willDownscale,
            isRAW: isRAW,
            isPNG: isPNG,
            quality: quality,
            nominalTargetBpm: nominalTargetBpm
        )
        let clampedOutput = min(totalFileSizeBytes, estOutput)
        let savedBytes = max(0, totalFileSizeBytes - clampedOutput)
        let pct = Int((Double(savedBytes) / Double(totalFileSizeBytes) * 100.0).rounded())

        if !isRAW && !isPNG && !willDownscale && !meetsMinimumSavings(
            reclaimableOriginalBytes: totalFileSizeBytes,
            outputBytes: clampedOutput,
            minFraction: photoMinimumSavingsFraction
        ) {
            return .willSkip(reason: .alreadyLean(detail: "Compact HEIC"))
        }

        let summary: String = {
            if isRAW { return L10n.pick("Convert ProRAW → Display-P3 HEIC", ar: "تحويل ProRAW إلى HEIC بألوان P3") }
            if isPNG || isScreenshot {
                return willDownscale
                    ? L10n.pick("Resize & Convert to HEIC", ar: "تحجيم وتحويل إلى HEIC")
                    : L10n.pick("Convert to Compact HEIC", ar: "تحويل إلى HEIC مدمج")
            }
            if willDownscale, let cap = maxLongEdge {
                return L10n.pick(
                    "Downscale (\(cap)px Cap) • HEIC \(Int((quality * 100).rounded()))%",
                    ar: "تصغير لحد \(cap)px • جودة HEIC \(Int((quality * 100).rounded()))%"
                )
            }
            if activeStillBytes > 0 && Double(totalFileSizeBytes) > Double(activeStillBytes) * 1.12 {
                return L10n.pick(
                    "Flatten Edited Bundle → HEIC \(Int((quality * 100).rounded()))%",
                    ar: "تنظيف الأصل المخفي إلى HEIC \(Int((quality * 100).rounded()))%"
                )
            }
            let bpm = Double(activeStillBytes) / sourceMP
            if bpm > photoAdaptiveBloatBytesPerMP {
                return L10n.pick("Adaptive OLED HEIC Compression", ar: "ضغط HEIC ذكي لشاشات OLED")
            }
            let pctQ = Int((quality * 100).rounded())
            return L10n.pick("Display-P3 HEIC \(pctQ)%", ar: "HEIC بألوان P3 (\(pctQ)%)")
        }()

        return .willCompress(
            estimatedOutputBytes: clampedOutput,
            estimatedSavingsPercent: max(pct, 8),
            actionSummary: summary
        )
    }

    // MARK: - Unified Video Decision & Estimator

    static func planVideo(
        displayWidth: Int,
        displayHeight: Int,
        duration: TimeInterval,
        fileSizeBytes: Int64,
        nominalFPS: Double,
        bitrateBps: Double,
        isSourceHEVC: Bool?,
        isScreenRecording: Bool,
        isAlreadyShrunk: Bool,
        settings: CompressionSettings,
        respectSkipAlreadyShrunk: Bool = true,
        capShortEdgeOverride: CGFloat? = nil
    ) -> CompressionPlan {
        if respectSkipAlreadyShrunk && isAlreadyShrunk {
            return .willSkip(reason: .alreadyShrunkBySwipeClean)
        }

        let baseCap = capShortEdgeOverride ?? settings.effectiveVideoCapShortEdge
        let effectiveCapShortEdge: CGFloat = isScreenRecording ? min(baseCap, 1080) : baseCap

        let sourceShortEdge = min(CGFloat(max(0, displayWidth)), CGFloat(max(0, displayHeight)))
        let actualOutputShortEdge: CGFloat = sourceShortEdge > 0
            ? min(sourceShortEdge, effectiveCapShortEdge)
            : effectiveCapShortEdge
        let willDownscale = sourceShortEdge > 0 && (sourceShortEdge - actualOutputShortEdge) > 1.0

        let safeNominalFPS = (nominalFPS.isFinite && nominalFPS > 0) ? nominalFPS : 30.0
        let safeDuration = (duration.isFinite && duration > 0) ? duration : 0
        let safeBitrateBps = (bitrateBps.isFinite && bitrateBps > 0) ? bitrateBps : 0

        let sourceFPS = safeNominalFPS
        let shouldCap30FPS = (isScreenRecording && settings.capScreenRecordingsAt30FPS) || settings.capVideoAt30FPS
        let willCapFPS = shouldCap30FPS && sourceFPS > 34.0
        let effectiveOutputFPS = willCapFPS ? 30.0 : sourceFPS

        let audioBps = Double(settings.effectiveAudioBitrateBps)
        let fileDerivedVideoBps: Double = (fileSizeBytes > 0 && safeDuration > 0.2)
            ? max(0, (Double(fileSizeBytes) * 8.0 / safeDuration) - audioBps)
            : 0
        let effectiveSourceBps: Double = {
            if safeBitrateBps > 0 && fileDerivedVideoBps > 0 {
                // Protect against broken/under-reported AVAssetTrack estimatedDataRate on VFR/fragmented files
                return max(safeBitrateBps, fileDerivedVideoBps * 0.94)
            }
            return safeBitrateBps > 0 ? safeBitrateBps : fileDerivedVideoBps
        }()

        // Never assume HEVC when unknown — avoids falsely skipping H.264 videos!
        let assumedHEVCForTarget = isSourceHEVC ?? false
        let bitratePlan = VideoCompressionPreset.smartTargetBitrate(
            outputShortEdge: actualOutputShortEdge,
            outputFPS: effectiveOutputFPS,
            sourceBitrateBps: effectiveSourceBps,
            isSourceHEVC: assumedHEVCForTarget,
            isScreenRecording: isScreenRecording,
            settings: settings
        )

        // Pre-encode / pre-download lean skip check:
        // NEVER pre-skip if downscaling, capping FPS, or above floor margin —
        // AND NEVER promise savings when the target bitrate is already >= 95% of source bitrate!
        if !willDownscale && !willCapFPS && effectiveSourceBps > 0 {
            if isSourceHEVC == true && effectiveSourceBps <= bitratePlan.floorBps * videoLeanFloorMargin {
                let mbps = L10n.ltr("\(L10n.decimal(effectiveSourceBps / 1_000_000.0, places: 1)) Mbps HEVC")
                return .willSkip(reason: .alreadyLean(detail: mbps))
            }
            // If target bitrate is already >= 95% of source bitrate (e.g. a very lean 1.4 Mbps H.264 clip
            // already below the 1080p HEVC quality floor), re-encoding cannot save >= 5% at safe quality.
            if Double(bitratePlan.targetBps) >= effectiveSourceBps * 0.95 {
                let codecTag = (isSourceHEVC == true) ? " HEVC" : ""
                let mbps = L10n.ltr("\(L10n.decimal(effectiveSourceBps / 1_000_000.0, places: 1)) Mbps\(codecTag)")
                return .willSkip(reason: .alreadyLean(detail: mbps))
            }
            // Even when codec isn't loaded yet (cached index), if the TOTAL file video bitrate is ALREADY
            // below the encoder's lean floor (<= 0.92× floorBps), re-encoding cannot shrink it below 95%.
            if isSourceHEVC == nil && !isScreenRecording && fileDerivedVideoBps > 0 && fileDerivedVideoBps <= bitratePlan.floorBps * 0.92 {
                let mbps = L10n.ltr("\(L10n.decimal(fileDerivedVideoBps / 1_000_000.0, places: 1)) Mbps")
                return .willSkip(reason: .alreadyLean(detail: mbps))
            }
        }

        // Unindexed iCloud video (size/duration unknown): mark shrinkable
        guard fileSizeBytes > 0, safeDuration > 0.2 else {
            return .willCompress(
                estimatedOutputBytes: 0,
                estimatedSavingsPercent: isScreenRecording ? 60 : (willDownscale ? 55 : 35),
                actionSummary: videoActionSummary(
                    outputShortEdge: actualOutputShortEdge,
                    willDownscale: willDownscale,
                    effectiveOutputFPS: effectiveOutputFPS,
                    isScreenRecording: isScreenRecording,
                    targetBps: bitratePlan.targetBps
                )
            )
        }

        // Accurate output byte estimate: (targetVideoBps + audioBps) * duration / 8 * 1.03 container overhead
        let estTotalBps = Double(bitratePlan.targetBps) + audioBps
        let rawEstBytes = Int64(((estTotalBps * safeDuration) / 8.0 * 1.03).rounded())
        let clampedOutput = min(fileSizeBytes, max(50_000, rawEstBytes))
        let savedBytes = max(0, fileSizeBytes - clampedOutput)
        let pct = Int((Double(savedBytes) / Double(fileSizeBytes) * 100.0).rounded())

        if !willDownscale && !willCapFPS && !meetsMinimumSavings(
            reclaimableOriginalBytes: fileSizeBytes,
            outputBytes: clampedOutput,
            minFraction: videoMinimumSavingsFraction
        ) {
            let codecTag = (isSourceHEVC == true) ? " HEVC" : ""
            let mbps = L10n.ltr("\(L10n.decimal(effectiveSourceBps / 1_000_000.0, places: 1)) Mbps\(codecTag)")
            return .willSkip(reason: .alreadyLean(detail: mbps))
        }

        return .willCompress(
            estimatedOutputBytes: clampedOutput,
            estimatedSavingsPercent: max(pct, 5),
            actionSummary: videoActionSummary(
                outputShortEdge: actualOutputShortEdge,
                willDownscale: willDownscale,
                effectiveOutputFPS: effectiveOutputFPS,
                isScreenRecording: isScreenRecording,
                targetBps: bitratePlan.targetBps
            )
        )
    }

    // MARK: - Private Estimation Math Helpers

    private static func expectedHEICBytesPerMP(quality: Double, isScreenshot: Bool) -> Double {
        let clampedQ = min(max(quality, 0.55), 0.95)
        // Smooth curve calibrated to Apple Silicon hardware ImageIO HEIC output:
        // 0.60 -> ~68 KB/MP, 0.72 -> ~95 KB/MP, 0.75 -> ~102 KB/MP, 0.82 -> ~132 KB/MP, 0.85 -> ~148 KB/MP, 0.95 -> ~215 KB/MP
        let base = 60_000.0 + pow((clampedQ - 0.55) / 0.40, 1.35) * 155_000.0
        return isScreenshot ? base * 0.72 : base
    }

    private static func estimateStillOutputBytes(
        stillBytes: Int64,
        reclaimableTotalBytes: Int64 = 0,
        sourceMP: Double,
        targetMP: Double,
        willDownscale: Bool,
        isRAW: Bool,
        isPNG: Bool,
        quality: Double,
        nominalTargetBpm: Double
    ) -> Int64 {
        guard stillBytes > 0 else { return 0 }
        if isRAW {
            let rawTarget = Int64((targetMP * nominalTargetBpm * 1.15).rounded())
            return min(Int64(Double(stillBytes) * 0.22), max(600_000, rawTarget))
        }
        if isPNG {
            let pngTarget = Int64((targetMP * nominalTargetBpm * 0.85).rounded())
            return min(Int64(Double(stillBytes) * 0.45), max(120_000, pngTarget))
        }
        let sourceBpm = Double(stillBytes) / max(0.3, sourceMP)
        if willDownscale {
            // Downscaling scales pixels AND applies target quality cleanly
            let areaEst = Double(stillBytes) * (targetMP / max(0.3, sourceMP)) * 0.82
            let densityEst = targetMP * nominalTargetBpm
            return Int64(max(120_000.0, min(Double(stillBytes) * 0.85, (areaEst + densityEst) * 0.5)).rounded())
        }
        // If pass 1 at requested quality already clears >= 12% of total reclaimable bytes
        // (e.g. edited multi-resource photo), PhotoCompressorService accepts pass 1 without step-down!
        let pass1Est = min(Double(stillBytes), max(120_000.0, targetMP * nominalTargetBpm))
        if reclaimableTotalBytes > 0 {
            let pass1Savings = 1.0 - (pass1Est / Double(reclaimableTotalBytes))
            if pass1Savings >= 0.12 {
                return Int64(pass1Est.rounded())
            }
        }
        if sourceBpm > photoAdaptiveBloatBytesPerMP {
            // Adaptive step-down brings bloated native-res photos cleanly into ~105–130 KB/MP OLED sweet spot
            let adaptiveQuality = max(0.64, quality - 0.12)
            let adaptiveBpm = expectedHEICBytesPerMP(quality: adaptiveQuality, isScreenshot: false)
            let est = min(Double(stillBytes) * 0.72, targetMP * adaptiveBpm * 1.08)
            return Int64(max(180_000.0, est).rounded())
        }
        return Int64(pass1Est.rounded())
    }

    private static func videoActionSummary(
        outputShortEdge: CGFloat,
        willDownscale: Bool,
        effectiveOutputFPS: Double,
        isScreenRecording: Bool,
        targetBps: Int
    ) -> String {
        let mbps = "\(L10n.decimal(Double(targetBps) / 1_000_000.0, places: 1)) Mbps HEVC"
        let fpsTag = "\(Int(effectiveOutputFPS.rounded()))fps"
        let resTag: String = {
            if outputShortEdge >= 2000 { return "4K" }
            if outputShortEdge >= 1400 { return "2K" }
            if outputShortEdge >= 1000 { return "1080p" }
            if outputShortEdge >= 700 { return "720p" }
            return "\(Int(outputShortEdge.rounded()))p"
        }()
        if isScreenRecording {
            return L10n.pick(
                "Screen Rec HEVC • \(fpsTag) • ~\(mbps)",
                ar: "ضغط تسجيل شاشة HEVC • \(fpsTag) • ~\(mbps)"
            )
        }
        return willDownscale
            ? L10n.pick("Downscale → \(resTag) • \(fpsTag) • ~\(mbps)", ar: "تصغير إلى \(resTag) • \(fpsTag) • ~\(mbps)")
            : L10n.pick("Smart HEVC \(resTag) • \(fpsTag) • ~\(mbps)", ar: "ضغط ذكي HEVC \(resTag) • \(fpsTag) • ~\(mbps)")
    }
}
