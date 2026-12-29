import SwiftUI

/// Expandable "Customize Quality & Controls" Compression Studio sheet shared across
/// Wave Planner, Quick Shrink, and Settings. Keeps main screens uncluttered while exposing
/// pro-level video, screen recording, photo/ProRAW, and post-shrink auto-album controls.
struct CompressionTuningSheet: View {
    @Binding var settings: CompressionSettings
    let onCommit: ((CompressionSettings) -> Void)?

    @Environment(\.dismiss) private var dismiss

    init(
        settings: Binding<CompressionSettings>,
        onCommit: ((CompressionSettings) -> Void)? = nil
    ) {
        self._settings = settings
        self.onCommit = onCommit
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 20) {
                        videoStudioSection
                        screenRecordingSection
                        photoStudioSection
                        organizationSection
                    }
                    .padding(18)
                }
            }
            .navigationTitle("Compression Studio")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Color.black, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Defaults") {
                        HapticsManager.shared.buttonTap()
                        let preservedHero = settings.homeHeroDisplayMode
                        let preservedBaseline = settings.manualBaselineBytes
                        var reset = CompressionSettings.default
                        reset.homeHeroDisplayMode = preservedHero
                        reset.manualBaselineBytes = preservedBaseline
                        settings = reset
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
                    .foregroundStyle(Color(red: 0.34, green: 0.86, blue: 1.0))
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
            sectionHeader("VIDEO QUALITY & BITRATE")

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
                        Text("Smart Cap Resolution (Never Upscales)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.75))

                        Picker("Smart Cap", selection: $settings.videoPreset) {
                            ForEach(SmartCapPreset.allCases) { preset in
                                Text(preset.shortTitle).tag(preset)
                            }
                        }
                        .pickerStyle(.segmented)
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
                            .tint(Color(red: 0.34, green: 0.86, blue: 1.0))
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("Relative Bitrate Target")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                                Spacer()
                                Text("\(Int((settings.customVideoRelativeMultiplier * 100).rounded()))% of source")
                                    .font(.caption.weight(.bold).monospacedDigit())
                                    .foregroundStyle(Color(red: 0.34, green: 0.86, blue: 1.0))
                            }
                            Slider(value: $settings.customVideoRelativeMultiplier, in: 0.40...0.80, step: 0.05)
                                .tint(Color(red: 0.34, green: 0.86, blue: 1.0))
                        }

                        Toggle(isOn: $settings.capVideoAt30FPS) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Cap Frame Rate at 30fps")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                                Text("Off keeps native 60fps. On halves frame count for maximum savings.")
                                    .font(.caption2)
                                    .foregroundStyle(.white.opacity(0.55))
                            }
                        }
                        .tint(Color(red: 0.34, green: 0.86, blue: 1.0))

                        HStack {
                            Text("Audio Bitrate (AAC Stereo)")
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
            .background(Color(red: 0.085, green: 0.085, blue: 0.098), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
        }
    }

    // MARK: - 2. Dedicated Screen Recording HEVC Optimization

    private var screenRecordingSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("SCREEN RECORDINGS OPTIMIZATION")

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: "record.circle.fill")
                        .foregroundStyle(Color(red: 1.0, green: 0.34, blue: 0.42))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Tailored UI HEVC Engine Active")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                        Text("60fps: 1.4–3.8 Mbps • 30fps: 0.8–2.2 Mbps • Razor-sharp UI text.")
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
                        Text("Extra ~40% smaller on scrolling tutorials & social captures.")
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.56))
                    }
                }
                .tint(Color(red: 1.0, green: 0.34, blue: 0.42))
            }
            .padding(14)
            .background(Color(red: 0.085, green: 0.085, blue: 0.098), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
        }
    }

    // MARK: - 3. Photo & ProRAW HEIC Studio

    private var photoStudioSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("PHOTOS, SCREENSHOTS & PRORAW HEIC")

            VStack(alignment: .leading, spacing: 14) {
                Toggle(isOn: $settings.useCustomPhotoTuning) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Custom HEIC Sliders")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                        Text("Override presets with exact HEIC quality & pixel cap.")
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.56))
                    }
                }
                .tint(Color(red: 0.26, green: 0.88, blue: 0.76))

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
                                Text(String(format: "%.2f", settings.customPhotoQuality))
                                    .font(.caption.weight(.bold).monospacedDigit())
                                    .foregroundStyle(Color(red: 0.26, green: 0.88, blue: 0.76))
                            }
                            Slider(value: $settings.customPhotoQuality, in: 0.55...0.95, step: 0.01)
                                .tint(Color(red: 0.26, green: 0.88, blue: 0.76))
                        }

                        HStack {
                            Text("Max Long Edge")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                            Spacer()
                            Picker("Max Long Edge", selection: $settings.customPhotoLongEdge) {
                                ForEach(PhotoLongEdgeCap.allCases) { cap in
                                    Text(cap.title).tag(cap)
                                }
                            }
                            .tint(Color(red: 0.26, green: 0.88, blue: 0.76))
                        }
                    }
                }

                Divider().background(Color.white.opacity(0.08))

                Toggle(isOn: $settings.includeLivePhotos) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Include Live Photos (converts to still)")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                        Text("Off by default so Live Photo motion clips stay safely untouched.")
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.56))
                    }
                }
                .tint(Color(red: 1.0, green: 0.76, blue: 0.26))
            }
            .padding(14)
            .background(Color(red: 0.085, green: 0.085, blue: 0.098), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
        }
    }

    // MARK: - 4. Smart Post-Shrink Organization

    private var organizationSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("POST-SHRINK ORGANIZATION & SAFETY")

            VStack(spacing: 12) {
                Toggle(isOn: $settings.preserveExistingUserAlbums) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Preserve Existing User Albums")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                        Text("Adds shrunk copies back into every editable album the original belonged to.")
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.55))
                    }
                }
                .tint(Color(red: 0.34, green: 0.86, blue: 1.0))

                Divider().background(Color.white.opacity(0.08))

                Toggle(isOn: $settings.autoAlbumShrunkScreenshots) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Auto-Album \"Shrunk Screenshots\"")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                        Text("Keeps compressed HEIC screenshots grouped cleanly out of Recents clutter.")
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.55))
                    }
                }
                .tint(Color(red: 0.22, green: 0.88, blue: 0.70))

                Divider().background(Color.white.opacity(0.08))

                Toggle(isOn: $settings.autoAlbumShrunkRecordings) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Auto-Album \"Shrunk Recordings\"")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                        Text("Groups compressed screen recordings automatically inside one neat album.")
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.55))
                    }
                }
                .tint(Color(red: 1.0, green: 0.34, blue: 0.42))

                Divider().background(Color.white.opacity(0.08))

                Toggle(isOn: $settings.recordCompressedIDs) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Record Compressed IDs (Skip in Future Waves)")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                        Text("Marks every SwipeClean output so future waves never re-compress it.")
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.55))
                    }
                }
                .tint(Color(red: 0.34, green: 0.86, blue: 1.0))
            }
            .padding(14)
            .background(Color(red: 0.085, green: 0.085, blue: 0.098), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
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
