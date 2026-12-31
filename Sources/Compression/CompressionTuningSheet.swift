import SwiftUI

/// Media-type-aware Quality Settings sheet shared across `ShrinkHubSheet`, `WavePlannerView`, and `SettingsView`.
/// - Photo-only buckets show ONLY Photo HEIC controls (never video presets).
/// - Video-only buckets show ONLY Video controls (never photo presets).
/// - Screen Recordings buckets show ONLY Screen Recording HEVC controls.
/// - Mixed buckets / Settings show all sections cleanly.
struct CompressionTuningSheet: View {
    @Binding var settings: CompressionSettings
    let mediaScope: CompressionMediaScope
    let onCommit: ((CompressionSettings) -> Void)?

    @Environment(\.dismiss) private var dismiss

    init(
        settings: Binding<CompressionSettings>,
        mediaScope: CompressionMediaScope = .mixed,
        onCommit: ((CompressionSettings) -> Void)? = nil
    ) {
        self._settings = settings
        self.mediaScope = mediaScope
        self.onCommit = onCommit
    }

    private var navigationBarTitle: String {
        switch mediaScope {
        case .photosOnly: return "Photo Quality Settings"
        case .videosOnly: return "Video Quality Settings"
        case .screenRecordingsOnly: return "Recording Quality Settings"
        case .mixed: return "Quality Settings"
        }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 20) {
                        if mediaScope.showsVideoControls {
                            videoStudioSection
                        }

                        if mediaScope.showsScreenRecordingControls {
                            screenRecordingSection
                        }

                        if mediaScope.showsPhotoControls {
                            photoStudioSection
                        }

                        organizationSection
                    }
                    .padding(18)
                }
            }
            .navigationTitle(navigationBarTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Color.black, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Defaults") {
                        HapticsManager.shared.buttonTap()
                        let defaults = CompressionSettings.default
                        var updated = settings
                        if mediaScope.showsVideoControls {
                            updated.videoPreset = defaults.videoPreset
                            updated.videoProfile = defaults.videoProfile
                            updated.customVideoResolutionCap = defaults.customVideoResolutionCap
                            updated.customVideoRelativeMultiplier = defaults.customVideoRelativeMultiplier
                            updated.capVideoAt30FPS = defaults.capVideoAt30FPS
                            updated.audioBitrateKbps = defaults.audioBitrateKbps
                        }
                        if mediaScope.showsScreenRecordingControls {
                            updated.capScreenRecordingsAt30FPS = defaults.capScreenRecordingsAt30FPS
                            updated.autoAlbumShrunkRecordings = defaults.autoAlbumShrunkRecordings
                        }
                        if mediaScope.showsPhotoControls {
                            updated.photoPreset = defaults.photoPreset
                            updated.useCustomPhotoTuning = defaults.useCustomPhotoTuning
                            updated.customPhotoQuality = defaults.customPhotoQuality
                            updated.customPhotoLongEdge = defaults.customPhotoLongEdge
                            updated.livePhotoMode = defaults.livePhotoMode
                            updated.autoAlbumShrunkScreenshots = defaults.autoAlbumShrunkScreenshots
                        }
                        updated.preserveExistingUserAlbums = defaults.preserveExistingUserAlbums
                        updated.recordCompressedIDs = defaults.recordCompressedIDs
                        settings = updated
                    }
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.75))
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") {
                        HapticsManager.shared.buttonTap()
                        onCommit?(settings)
                        dismiss()
                    }
                    .fontWeight(.bold)
                    .foregroundStyle(OLEDTheme.cyanAccent)
                }
            }
        }
        .preferredColorScheme(.dark)
        .onChange(of: settings) { _, updated in
            onCommit?(updated)
        }
    }

    // MARK: - 1. Video Quality Profile & Custom Sliders

    private var videoStudioSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("VIDEO QUALITY")

            VStack(alignment: .leading, spacing: 14) {
                Picker("Video Quality Profile", selection: $settings.videoProfile) {
                    ForEach(VideoQualityProfile.allCases) { profile in
                        Text(profile.title).tag(profile)
                    }
                }
                .pickerStyle(.segmented)

                Text(settings.videoProfile.subtitle)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.60))

                if settings.videoProfile != .custom {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Maximum Resolution (Never Upscales)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.75))

                        Picker("Smart Cap", selection: $settings.videoPreset) {
                            ForEach(SmartCapPreset.allCases) { preset in
                                Text(preset.shortTitle).tag(preset)
                            }
                        }
                        .pickerStyle(.segmented)

                        Text(settings.videoPreset.subtitle)
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.54))
                    }
                } else {
                    Divider().background(Color.white.opacity(0.08))

                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("Resolution Cap")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                            Spacer()
                            Picker("Resolution Cap", selection: $settings.customVideoResolutionCap) {
                                ForEach(VideoResolutionCap.allCases) { cap in
                                    Text(cap.title).tag(cap)
                                }
                            }
                            .tint(OLEDTheme.cyanAccent)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("Target Bitrate")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                                Spacer()
                                Text("\(Int((settings.customVideoRelativeMultiplier * 100).rounded()))% of original")
                                    .font(.caption.weight(.bold).monospacedDigit())
                                    .foregroundStyle(OLEDTheme.cyanAccent)
                            }
                            Slider(value: $settings.customVideoRelativeMultiplier, in: 0.40...0.80, step: 0.05)
                                .tint(OLEDTheme.cyanAccent)
                        }

                        Toggle(isOn: $settings.capVideoAt30FPS) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Cap Frame Rate at 30fps")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                                Text("Off keeps smooth 60fps. On reduces file size further.")
                                    .font(.caption2)
                                    .foregroundStyle(.white.opacity(0.55))
                            }
                        }
                        .tint(OLEDTheme.cyanAccent)

                        HStack {
                            Text("Audio Quality")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                            Spacer()
                            Picker("Audio Bitrate", selection: $settings.audioBitrateKbps) {
                                Text("128 kbps").tag(128)
                                Text("96 kbps").tag(96)
                            }
                            .pickerStyle(.segmented)
                            .frame(width: 170)
                        }
                    }
                }
            }
            .padding(14)
            .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))
        }
    }

    // MARK: - 2. Screen Recordings Optimization

    private var screenRecordingSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("SCREEN RECORDINGS")

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: "record.circle.fill")
                        .foregroundStyle(OLEDTheme.coralAccent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Smart Screen Recording Compression")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                        Text("Tuned for sharp on-screen text at 1.2–3.2 Mbps (60fps) or 0.7–2.0 Mbps (30fps).")
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.56))
                    }
                }

                Divider().background(Color.white.opacity(0.08))

                Toggle(isOn: $settings.capScreenRecordingsAt30FPS) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Cap Screen Recordings at 30fps")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                        Text("Saves an extra ~40% on scrolling tutorials and social clips.")
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.56))
                    }
                }
                .tint(OLEDTheme.coralAccent)
            }
            .padding(14)
            .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))
        }
    }

    // MARK: - 3. Photo, Screenshot & ProRAW HEIC Settings

    private var photoStudioSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("PHOTO & SCREENSHOT QUALITY")

            VStack(alignment: .leading, spacing: 14) {
                if !settings.useCustomPhotoTuning {
                    Picker("Photo Preset", selection: $settings.photoPreset) {
                        ForEach(PhotoShrinkPreset.allCases) { preset in
                            Text(preset.shortTitle).tag(preset)
                        }
                    }
                    .pickerStyle(.segmented)

                    Text(settings.photoPreset.subtitle)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.60))
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("HEIC Quality")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                                Spacer()
                                Text("\(Int((settings.customPhotoQuality * 100).rounded()))%")
                                    .font(.caption.weight(.bold).monospacedDigit())
                                    .foregroundStyle(OLEDTheme.emeraldAccent)
                            }
                            Slider(value: $settings.customPhotoQuality, in: 0.55...0.95, step: 0.01)
                                .tint(OLEDTheme.emeraldAccent)
                        }

                        HStack {
                            Text("Max Resolution")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                            Spacer()
                            Picker("Max Long Edge", selection: $settings.customPhotoLongEdge) {
                                ForEach(PhotoLongEdgeCap.allCases) { cap in
                                    Text(cap.title).tag(cap)
                                }
                            }
                            .tint(OLEDTheme.emeraldAccent)
                        }
                    }
                }

                Divider().background(Color.white.opacity(0.08))

                Toggle(isOn: $settings.useCustomPhotoTuning) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Use Custom Quality Sliders")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                        Text("Manually set exact HEIC quality and max pixel size.")
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.56))
                    }
                }
                .tint(OLEDTheme.emeraldAccent)

                Divider().background(Color.white.opacity(0.08))

                VStack(alignment: .leading, spacing: 8) {
                    Text("Live Photo Handling")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)

                    Picker("Live Photo Handling", selection: $settings.livePhotoMode) {
                        ForEach(LivePhotoHandlingMode.allCases) { mode in
                            Text(mode.shortTitle).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)

                    Text(settings.livePhotoMode.subtitle)
                        .font(.caption2)
                        .foregroundStyle(
                            settings.livePhotoMode == .convertToStill
                                ? OLEDTheme.amberAccent
                                : .white.opacity(0.58)
                        )
                }
            }
            .padding(14)
            .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))
        }
    }

    // MARK: - 4. Post-Shrink Organization

    private var organizationSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("ALBUMS & HISTORY")

            VStack(spacing: 12) {
                Toggle(isOn: $settings.preserveExistingUserAlbums) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Keep Original Albums")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                        Text("Places shrunk copies back into the albums the original belonged to.")
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.55))
                    }
                }
                .tint(OLEDTheme.cyanAccent)

                if mediaScope.showsPhotoControls {
                    Divider().background(Color.white.opacity(0.08))

                    Toggle(isOn: $settings.autoAlbumShrunkScreenshots) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Group in \"Shrunk Screenshots\" Album")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                            Text("Keeps shrunk screenshots organized cleanly in one album.")
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.55))
                        }
                    }
                    .tint(OLEDTheme.emeraldAccent)
                }

                if mediaScope.showsScreenRecordingControls {
                    Divider().background(Color.white.opacity(0.08))

                    Toggle(isOn: $settings.autoAlbumShrunkRecordings) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Group in \"Shrunk Recordings\" Album")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                            Text("Keeps shrunk screen recordings neatly in one album.")
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.55))
                        }
                    }
                    .tint(OLEDTheme.coralAccent)
                }

                Divider().background(Color.white.opacity(0.08))

                Toggle(isOn: $settings.recordCompressedIDs) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Remember Already Shrunk Items")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                        Text("Automatically skips compressed copies in future batches.")
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.55))
                    }
                }
                .tint(OLEDTheme.cyanAccent)
            }
            .padding(14)
            .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))
        }
    }

    private func sectionHeader(_ text: String) -> some View {
        Text(text)
            .font(.caption2.weight(.bold))
            .tracking(0.8)
            .foregroundStyle(.white.opacity(0.48))
            .padding(.horizontal, 4)
    }
}
