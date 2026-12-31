import CoreGraphics
import Foundation

/// Video quality profile selectable inside `CompressionTuningSheet` and Wave Planner.
enum VideoQualityProfile: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case ultraSharp
    case balancedOLED
    case maxSavings
    case custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .ultraSharp: return "Ultra Sharp"
        case .balancedOLED: return "Balanced OLED"
        case .maxSavings: return "Max Savings"
        case .custom: return "Custom"
        }
    }

    var subtitle: String {
        switch self {
        case .ultraSharp: return "1.25× bitrate headroom • Near-master fidelity"
        case .balancedOLED: return "1.0× smart caps • Razor-sharp on iPhone OLED"
        case .maxSavings: return "0.75× caps • 96 kbps AAC • Maximum GB freed"
        case .custom: return "Fine-tune resolution, bitrate %, FPS & audio"
        }
    }

    var bitrateScale: Double {
        switch self {
        case .ultraSharp: return 1.25
        case .balancedOLED: return 1.0
        case .maxSavings: return 0.75
        case .custom: return 1.0
        }
    }
}

/// Resolution cap for Custom Video Studio (strictly NEVER upscales).
enum VideoResolutionCap: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case native
    case qhd1440p
    case fullHD1080p
    case hd720p

    var id: String { rawValue }

    var title: String {
        switch self {
        case .native: return "Native"
        case .qhd1440p: return "2K (1440p)"
        case .fullHD1080p: return "1080p"
        case .hd720p: return "720p"
        }
    }

    var capShortEdge: CGFloat {
        switch self {
        case .native: return 10_000
        case .qhd1440p: return 1440
        case .fullHD1080p: return 1080
        case .hd720p: return 720
        }
    }
}

/// Photo max long-edge cap for Custom Photo Studio (strictly NEVER upscales).
enum PhotoLongEdgeCap: Int, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case native = 0
    case cap4032 = 4032
    case cap3072 = 3072
    case cap2560 = 2560
    case cap1920 = 1920

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .native: return "Native"
        case .cap4032: return "4032 px (12 MP)"
        case .cap3072: return "3072 px"
        case .cap2560: return "2560 px (2.5K)"
        case .cap1920: return "1920 px (HD)"
        }
    }

    var maxPixels: Int? {
        self == .native ? nil : rawValue
    }
}

/// Smart Cap presets for Batch Video Shrink — strictly NEVER upscales any video.
enum SmartCapPreset: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case cap2K1440p
    case cap1080p
    case cap720p

    var id: String { rawValue }

    var title: String {
        switch self {
        case .cap2K1440p: return "Smart Cap: 2K (Max 1440p)"
        case .cap1080p: return "Smart Cap: 1080p (Max 1080p)"
        case .cap720p: return "Smart Cap: 720p (Max 720p)"
        }
    }

    var shortTitle: String {
        switch self {
        case .cap2K1440p: return "Max 2K"
        case .cap1080p: return "Max 1080p"
        case .cap720p: return "Max 720p"
        }
    }

    var subtitle: String {
        switch self {
        case .cap2K1440p: return "4K → 2K • 1080p & 720p stay native • Never upscales"
        case .cap1080p: return "4K & 2K → 1080p • 720p & lower stay native • Never upscales"
        case .cap720p: return "Above 720p → 720p • ≤720p stays native • Never upscales"
        }
    }

    var capShortEdge: CGFloat {
        switch self {
        case .cap2K1440p: return 1440
        case .cap1080p: return 1080
        case .cap720p: return 720
        }
    }
}

/// Smart Cap HEIC presets for Photo & ProRAW compression — strictly NEVER upscales any image.
enum PhotoShrinkPreset: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case visualMatch
    case balanced12MP
    case spaceSaver2_5K

    var id: String { rawValue }

    var title: String {
        switch self {
        case .visualMatch: return "Visual Match (Keep Full Res)"
        case .balanced12MP: return "Balanced (12 MP Cap)"
        case .spaceSaver2_5K: return "Space Saver (2.5K Cap)"
        }
    }

    var shortTitle: String {
        switch self {
        case .visualMatch: return "Full Res"
        case .balanced12MP: return "12 MP Cap"
        case .spaceSaver2_5K: return "2.5K Cap"
        }
    }

    var subtitle: String {
        switch self {
        case .visualMatch: return "Best for ProRAW (65 MB → ~5 MB) • Full resolution • Display P3"
        case .balanced12MP: return "48 MP → 12 MP • ≤12 MP stays native • Sharp on OLED"
        case .spaceSaver2_5K: return "Best for Pinterest, screenshots & memes • Ultra compact"
        }
    }

    var maxLongEdge: Int? {
        switch self {
        case .visualMatch: return nil
        case .balanced12MP: return 4032
        case .spaceSaver2_5K: return 2560
        }
    }

    var quality: Double {
        switch self {
        case .visualMatch: return 0.85
        case .balanced12MP: return 0.82
        case .spaceSaver2_5K: return 0.75
        }
    }

    var leanHEICThresholdBytes: Int64 {
        switch self {
        case .visualMatch: return 1_200_000
        case .balanced12MP: return 900_000
        case .spaceSaver2_5K: return 450_000
        }
    }
}

/// Controls compression speed vs. thermal & memory safety for batch/wave runs.
enum CompressionPaceMode: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case steady
    case fast

    static let userDefaultsKey = "swipeclean_compressionPaceMode"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .steady: return "Steady"
        case .fast: return "Fast"
        }
    }

    var badgeTitle: String {
        switch self {
        case .steady: return "Steady (Recommended)"
        case .fast: return "Fast (Full Speed)"
        }
    }

    var subtitle: String {
        switch self {
        case .steady:
            return "Cooler & safer • ~70% speed with smart breathers & cache sweeps"
        case .fast:
            return "Full speed • Best for small quick batches (10–50 items)"
        }
    }

    var systemImage: String {
        switch self {
        case .steady: return "snowflake"
        case .fast: return "bolt.fill"
        }
    }

    /// Loads persisted pace preference from UserDefaults (defaults to `.steady`).
    static func loadPersistedPreference() -> CompressionPaceMode {
        if let raw = UserDefaults.standard.string(forKey: userDefaultsKey),
           let parsed = CompressionPaceMode(rawValue: raw) {
            return parsed
        }
        return .steady
    }

    func persistToUserDefaults() {
        UserDefaults.standard.set(rawValue, forKey: Self.userDefaultsKey)
    }

    /// Automatically recommends `.steady` whenever > 50 videos or > 200 photos are selected.
    static func recommended(forItemCount count: Int, isVideoHeavy: Bool) -> CompressionPaceMode {
        if isVideoHeavy {
            return count > 50 ? .steady : loadPersistedPreference()
        } else {
            return count > 200 ? .steady : loadPersistedPreference()
        }
    }
}

/// Optional safety pause interval prompting the user to flush originals before filling device storage.
enum AutoPauseFlushInterval: Int, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case off = 0
    case every100 = 100
    case every250 = 250

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .off: return "Off"
        case .every100: return "Every 100"
        case .every250: return "Every 250"
        }
    }
}

/// Explicit 3-option Live Photo policy shared across Shrink Hub, Media X-Ray, Single Shrink, and Batch.
enum LivePhotoHandlingMode: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case skip
    case shrinkKeepMotion
    case convertToStill

    var id: String { rawValue }

    var shortTitle: String {
        switch self {
        case .skip: return "Skip Live"
        case .shrinkKeepMotion: return "Keep Motion"
        case .convertToStill: return "To Still"
        }
    }

    var title: String {
        switch self {
        case .skip: return "Skip Live Photos"
        case .shrinkKeepMotion: return "Shrink Live Video (Keep Motion)"
        case .convertToStill: return "Convert to Still HEIC (Max Savings)"
        }
    }

    var subtitle: String {
        switch self {
        case .skip:
            return "Default • Leaves Live Photos and their motion clips untouched."
        case .shrinkKeepMotion:
            return "Compresses both still HEIC & paired video while keeping Live Photo playback."
        case .convertToStill:
            return "Flattens Live Photos to crisp HEIC stills (often -70% to -75%)."
        }
    }

    var systemImage: String {
        switch self {
        case .skip: return "livephoto.slash"
        case .shrinkKeepMotion: return "livephoto"
        case .convertToStill: return "photo.fill"
        }
    }
}

/// Complete persisted Compression Studio & App Behavior Preferences (100% `Codable` + `Sendable`).
struct CompressionSettings: Codable, Hashable, Sendable {
    // Video Controls
    var videoPreset: SmartCapPreset
    var videoProfile: VideoQualityProfile
    var customVideoResolutionCap: VideoResolutionCap
    var customVideoRelativeMultiplier: Double // 0.40 ... 0.80
    var capVideoAt30FPS: Bool
    var capScreenRecordingsAt30FPS: Bool
    var audioBitrateKbps: Int // 128 or 96

    // Photo Controls
    var photoPreset: PhotoShrinkPreset
    var useCustomPhotoTuning: Bool
    var customPhotoQuality: Double // 0.55 ... 0.95
    var customPhotoLongEdge: PhotoLongEdgeCap
    var livePhotoMode: LivePhotoHandlingMode {
        didSet {
            let shouldInclude = (livePhotoMode != .skip)
            if includeLivePhotos != shouldInclude {
                includeLivePhotos = shouldInclude
            }
        }
    }
    /// Legacy boolean kept in sync with `livePhotoMode` for 100% JSON backward compatibility.
    var includeLivePhotos: Bool {
        didSet {
            if includeLivePhotos && livePhotoMode == .skip {
                livePhotoMode = .convertToStill
            } else if !includeLivePhotos && livePhotoMode != .skip {
                livePhotoMode = .skip
            }
        }
    }

    // Smart Post-Shrink Organization
    var preserveExistingUserAlbums: Bool
    var autoAlbumShrunkScreenshots: Bool
    var autoAlbumShrunkRecordings: Bool
    var recordCompressedIDs: Bool

    // Wave & Device Safety
    var thermalCooldownGuard: Bool
    var excludeAlreadyShrunkByDefault: Bool
    var paceMode: CompressionPaceMode
    var autoPauseFlushInterval: AutoPauseFlushInterval

    // Display Preferences
    var homeHeroDisplayMode: HomeHeroDisplayMode
    var manualBaselineBytes: Int64?

    static let `default` = CompressionSettings(
        videoPreset: .cap1080p,
        videoProfile: .balancedOLED,
        customVideoResolutionCap: .fullHD1080p,
        customVideoRelativeMultiplier: 0.60,
        capVideoAt30FPS: false,
        capScreenRecordingsAt30FPS: false,
        audioBitrateKbps: 128,
        photoPreset: .visualMatch,
        useCustomPhotoTuning: false,
        customPhotoQuality: 0.82,
        customPhotoLongEdge: .cap4032,
        livePhotoMode: .skip,
        includeLivePhotos: false,
        preserveExistingUserAlbums: true,
        autoAlbumShrunkScreenshots: true,
        autoAlbumShrunkRecordings: true,
        recordCompressedIDs: true,
        thermalCooldownGuard: true,
        excludeAlreadyShrunkByDefault: true,
        paceMode: .steady,
        autoPauseFlushInterval: .off,
        homeHeroDisplayMode: .verifiedOnly,
        manualBaselineBytes: nil
    )

    init(
        videoPreset: SmartCapPreset = .cap1080p,
        videoProfile: VideoQualityProfile = .balancedOLED,
        customVideoResolutionCap: VideoResolutionCap = .fullHD1080p,
        customVideoRelativeMultiplier: Double = 0.60,
        capVideoAt30FPS: Bool = false,
        capScreenRecordingsAt30FPS: Bool = false,
        audioBitrateKbps: Int = 128,
        photoPreset: PhotoShrinkPreset = .visualMatch,
        useCustomPhotoTuning: Bool = false,
        customPhotoQuality: Double = 0.82,
        customPhotoLongEdge: PhotoLongEdgeCap = .cap4032,
        livePhotoMode: LivePhotoHandlingMode? = nil,
        includeLivePhotos: Bool = false,
        preserveExistingUserAlbums: Bool = true,
        autoAlbumShrunkScreenshots: Bool = true,
        autoAlbumShrunkRecordings: Bool = true,
        recordCompressedIDs: Bool = true,
        thermalCooldownGuard: Bool = true,
        excludeAlreadyShrunkByDefault: Bool = true,
        paceMode: CompressionPaceMode = .steady,
        autoPauseFlushInterval: AutoPauseFlushInterval = .off,
        homeHeroDisplayMode: HomeHeroDisplayMode = .verifiedOnly,
        manualBaselineBytes: Int64? = nil
    ) {
        self.videoPreset = videoPreset
        self.videoProfile = videoProfile
        self.customVideoResolutionCap = customVideoResolutionCap
        self.customVideoRelativeMultiplier = min(max(customVideoRelativeMultiplier, 0.40), 0.80)
        self.capVideoAt30FPS = capVideoAt30FPS
        self.capScreenRecordingsAt30FPS = capScreenRecordingsAt30FPS
        self.audioBitrateKbps = (audioBitrateKbps == 96) ? 96 : 128
        self.photoPreset = photoPreset
        self.useCustomPhotoTuning = useCustomPhotoTuning
        self.customPhotoQuality = min(max(customPhotoQuality, 0.55), 0.95)
        self.customPhotoLongEdge = customPhotoLongEdge
        let resolvedLiveMode = livePhotoMode ?? (includeLivePhotos ? .convertToStill : .skip)
        self.livePhotoMode = resolvedLiveMode
        self.includeLivePhotos = (resolvedLiveMode != .skip)
        self.preserveExistingUserAlbums = preserveExistingUserAlbums
        self.autoAlbumShrunkScreenshots = autoAlbumShrunkScreenshots
        self.autoAlbumShrunkRecordings = autoAlbumShrunkRecordings
        self.recordCompressedIDs = recordCompressedIDs
        self.thermalCooldownGuard = thermalCooldownGuard
        self.excludeAlreadyShrunkByDefault = excludeAlreadyShrunkByDefault
        self.paceMode = paceMode
        self.autoPauseFlushInterval = autoPauseFlushInterval
        self.homeHeroDisplayMode = homeHeroDisplayMode
        self.manualBaselineBytes = manualBaselineBytes
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = CompressionSettings.default
        self.videoPreset = try c.decodeIfPresent(SmartCapPreset.self, forKey: .videoPreset) ?? d.videoPreset
        self.videoProfile = try c.decodeIfPresent(VideoQualityProfile.self, forKey: .videoProfile) ?? d.videoProfile
        self.customVideoResolutionCap = try c.decodeIfPresent(VideoResolutionCap.self, forKey: .customVideoResolutionCap) ?? d.customVideoResolutionCap
        self.customVideoRelativeMultiplier = min(max(try c.decodeIfPresent(Double.self, forKey: .customVideoRelativeMultiplier) ?? d.customVideoRelativeMultiplier, 0.40), 0.80)
        self.capVideoAt30FPS = try c.decodeIfPresent(Bool.self, forKey: .capVideoAt30FPS) ?? d.capVideoAt30FPS
        self.capScreenRecordingsAt30FPS = try c.decodeIfPresent(Bool.self, forKey: .capScreenRecordingsAt30FPS) ?? d.capScreenRecordingsAt30FPS
        let rawAudio = try c.decodeIfPresent(Int.self, forKey: .audioBitrateKbps) ?? d.audioBitrateKbps
        self.audioBitrateKbps = (rawAudio == 96) ? 96 : 128
        self.photoPreset = try c.decodeIfPresent(PhotoShrinkPreset.self, forKey: .photoPreset) ?? d.photoPreset
        self.useCustomPhotoTuning = try c.decodeIfPresent(Bool.self, forKey: .useCustomPhotoTuning) ?? d.useCustomPhotoTuning
        self.customPhotoQuality = min(max(try c.decodeIfPresent(Double.self, forKey: .customPhotoQuality) ?? d.customPhotoQuality, 0.55), 0.95)
        self.customPhotoLongEdge = try c.decodeIfPresent(PhotoLongEdgeCap.self, forKey: .customPhotoLongEdge) ?? d.customPhotoLongEdge
        let decodedIncludeLive = try c.decodeIfPresent(Bool.self, forKey: .includeLivePhotos) ?? d.includeLivePhotos
        if let decodedLiveMode = try c.decodeIfPresent(LivePhotoHandlingMode.self, forKey: .livePhotoMode) {
            self.livePhotoMode = decodedLiveMode
        } else {
            self.livePhotoMode = decodedIncludeLive ? .convertToStill : .skip
        }
        self.includeLivePhotos = (self.livePhotoMode != .skip)
        self.preserveExistingUserAlbums = try c.decodeIfPresent(Bool.self, forKey: .preserveExistingUserAlbums) ?? d.preserveExistingUserAlbums
        self.autoAlbumShrunkScreenshots = try c.decodeIfPresent(Bool.self, forKey: .autoAlbumShrunkScreenshots) ?? d.autoAlbumShrunkScreenshots
        self.autoAlbumShrunkRecordings = try c.decodeIfPresent(Bool.self, forKey: .autoAlbumShrunkRecordings) ?? d.autoAlbumShrunkRecordings
        self.recordCompressedIDs = try c.decodeIfPresent(Bool.self, forKey: .recordCompressedIDs) ?? d.recordCompressedIDs
        self.thermalCooldownGuard = try c.decodeIfPresent(Bool.self, forKey: .thermalCooldownGuard) ?? d.thermalCooldownGuard
        self.excludeAlreadyShrunkByDefault = try c.decodeIfPresent(Bool.self, forKey: .excludeAlreadyShrunkByDefault) ?? d.excludeAlreadyShrunkByDefault
        self.paceMode = try c.decodeIfPresent(CompressionPaceMode.self, forKey: .paceMode) ?? CompressionPaceMode.loadPersistedPreference()
        self.autoPauseFlushInterval = try c.decodeIfPresent(AutoPauseFlushInterval.self, forKey: .autoPauseFlushInterval) ?? d.autoPauseFlushInterval
        self.homeHeroDisplayMode = try c.decodeIfPresent(HomeHeroDisplayMode.self, forKey: .homeHeroDisplayMode) ?? d.homeHeroDisplayMode
        self.manualBaselineBytes = try c.decodeIfPresent(Int64.self, forKey: .manualBaselineBytes)
    }

    // MARK: - Effective Resolution, Quality & Audio Helpers

    var effectiveVideoCapShortEdge: CGFloat {
        if videoProfile == .custom {
            return customVideoResolutionCap.capShortEdge
        }
        return videoPreset.capShortEdge
    }

    var effectiveAudioBitrateBps: Int {
        if videoProfile == .maxSavings { return 96_000 }
        return audioBitrateKbps * 1_000
    }

    var effectivePhotoQuality: Double {
        useCustomPhotoTuning ? customPhotoQuality : photoPreset.quality
    }

    var effectivePhotoMaxLongEdge: Int? {
        useCustomPhotoTuning ? customPhotoLongEdge.maxPixels : photoPreset.maxLongEdge
    }

    var effectivePhotoLeanThresholdBytes: Int64 {
        if !useCustomPhotoTuning {
            return photoPreset.leanHEICThresholdBytes
        }
        if customPhotoQuality <= 0.76 { return 450_000 }
        if customPhotoQuality <= 0.83 { return 900_000 }
        return 1_200_000
    }

    var compactSummaryTag: String {
        summaryTag(for: .mixed)
    }

    /// Fingerprint of ONLY the settings that affect `CompressionPlanner` eligibility & output size
    /// (excludes pace, thermal guard, auto-pause flush, albums, and display preferences).
    var planningFingerprint: String {
        [
            videoPreset.rawValue,
            videoProfile.rawValue,
            customVideoResolutionCap.rawValue,
            String(format: "%.2f", customVideoRelativeMultiplier),
            capVideoAt30FPS ? "1" : "0",
            capScreenRecordingsAt30FPS ? "1" : "0",
            "\(audioBitrateKbps)",
            photoPreset.rawValue,
            useCustomPhotoTuning ? "1" : "0",
            String(format: "%.2f", customPhotoQuality),
            "\(customPhotoLongEdge.rawValue)",
            livePhotoMode.rawValue
        ].joined(separator: "|")
    }

    /// Plain-English, media-type-accurate summary shown in ShrinkHubSheet & Settings.
    /// Photo-only buckets NEVER show video strings; video-only buckets NEVER show photo strings.
    func summaryTag(for scope: CompressionMediaScope) -> String {
        let photoTag: String = {
            let base: String
            if useCustomPhotoTuning {
                let pct = Int((customPhotoQuality * 100).rounded())
                base = "\(customPhotoLongEdge.title) • HEIC \(pct)%"
            } else {
                let pct = Int((photoPreset.quality * 100).rounded())
                base = "\(photoPreset.shortTitle) • HEIC \(pct)%"
            }
            return "\(base) • Live: \(livePhotoMode.shortTitle)"
        }()

        let videoTag: String = {
            if videoProfile == .custom {
                let fps = capVideoAt30FPS ? "30fps cap" : "Native FPS"
                return "\(customVideoResolutionCap.title) • \(Int((customVideoRelativeMultiplier * 100).rounded()))% • \(fps)"
            }
            return "\(videoPreset.shortTitle) • \(videoProfile.title) • Native FPS"
        }()

        let screenRecTag: String = capScreenRecordingsAt30FPS
            ? "Screen Recording HEVC • 30fps cap"
            : "Screen Recording HEVC • Native FPS"

        switch scope {
        case .photosOnly:
            return photoTag
        case .videosOnly:
            return videoTag
        case .screenRecordingsOnly:
            return screenRecTag
        case .mixed:
            return "Video: \(videoPreset.shortTitle) • Photo: \(photoTag)"
        }
    }
}
