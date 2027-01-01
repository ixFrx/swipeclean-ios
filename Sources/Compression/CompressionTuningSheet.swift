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
    @EnvironmentObject private var languageManager: AppLanguageManager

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
        case .photosOnly: return L10n.pick("Photo Quality Settings", ar: "إعدادات جودة الصور")
        case .videosOnly: return L10n.pick("Video Quality Settings", ar: "إعدادات جودة الفيديو")
        case .screenRecordingsOnly: return L10n.pick("Recording Quality Settings", ar: "إعدادات جودة التسجيلات")
        case .mixed: return L10n.pick("Quality Settings", ar: "إعدادات الجودة")
        }
    }

    var body: some View {
        let _ = languageManager.language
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
                    Button(L10n.pick("Defaults", ar: "الافتراضي")) {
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
                    Button(L10n.t("Done")) {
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
            sectionHeader(L10n.pick("VIDEO QUALITY", ar: "جودة الفيديو"))

            VStack(alignment: .leading, spacing: 14) {
                Picker(L10n.t("Video Quality"), selection: $settings.videoProfile) {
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
                        Text(L10n.pick("Maximum Resolution (Never Upscales)", ar: "أقصى دقة (لا يقوم بالتكبير أبداً)"))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.75))

                        Picker(L10n.t("Smart Cap"), selection: $settings.videoPreset) {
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
                            Text(L10n.t("Resolution Cap"))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                            Spacer()
                            Picker(L10n.t("Resolution Cap"), selection: $settings.customVideoResolutionCap) {
                                ForEach(VideoResolutionCap.allCases) { cap in
                                    Text(cap.title).tag(cap)
                                }
                            }
                            .tint(OLEDTheme.cyanAccent)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(L10n.pick("Target Bitrate", ar: "معدل البت المستهدف"))
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                                Spacer()
                                Text(L10n.pick(
                                    "\(Int((settings.customVideoRelativeMultiplier * 100).rounded()))% of original",
                                    ar: "\(Int((settings.customVideoRelativeMultiplier * 100).rounded()))% من الأصل"
                                ))
                                    .font(.caption.weight(.bold).monospacedDigit())
                                    .foregroundStyle(OLEDTheme.cyanAccent)
                            }
                            Slider(value: $settings.customVideoRelativeMultiplier, in: 0.40...0.80, step: 0.05)
                                .tint(OLEDTheme.cyanAccent)
                        }

                        Toggle(isOn: $settings.capVideoAt30FPS) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(L10n.pick("Cap Frame Rate at 30fps", ar: "تحديد الإطارات عند 30fps"))
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                                Text(L10n.pick(
                                    "Off keeps smooth 60fps. On reduces file size further.",
                                    ar: "عند الإيقاف يحافظ على سلاسة 60fps، وعند التشغيل يوفّر مساحة أكبر."
                                ))
                                    .font(.caption2)
                                    .foregroundStyle(.white.opacity(0.55))
                            }
                        }
                        .tint(OLEDTheme.cyanAccent)

                        HStack {
                            Text(L10n.t("Audio Quality"))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                            Spacer()
                            Picker(L10n.t("Audio Quality"), selection: $settings.audioBitrateKbps) {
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
            sectionHeader(L10n.pick("SCREEN RECORDINGS", ar: "تسجيلات الشاشة"))

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: "record.circle.fill")
                        .foregroundStyle(OLEDTheme.coralAccent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.pick("Smart Screen Recording Compression", ar: "ضغط ذكي لتسجيلات الشاشة"))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                        Text(L10n.pick(
                            "Tuned for sharp on-screen text at 1.2–3.2 Mbps (60fps) or 0.7–2.0 Mbps (30fps).",
                            ar: "مصمم لوضوح النصوص على الشاشة بمعدل 1.2–3.2 Mbps (60fps) أو 0.7–2.0 Mbps (30fps)."
                        ))
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.56))
                    }
                }

                Divider().background(Color.white.opacity(0.08))

                Toggle(isOn: $settings.capScreenRecordingsAt30FPS) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.pick("Cap Screen Recordings at 30fps", ar: "تحديد تسجيلات الشاشة عند 30fps"))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                        Text(L10n.pick(
                            "Saves an extra ~40% on scrolling tutorials and social clips.",
                            ar: "يوفّر نحو 40% إضافية في الشروحات ومقاطع التصفح."
                        ))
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
            sectionHeader(L10n.pick("PHOTO & SCREENSHOT QUALITY", ar: "جودة الصور ولقطات الشاشة"))

            VStack(alignment: .leading, spacing: 14) {
                if !settings.useCustomPhotoTuning {
                    Picker(L10n.t("Photo Quality"), selection: $settings.photoPreset) {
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
                                Text(L10n.pick("HEIC Quality", ar: "جودة HEIC"))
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
                            Text(L10n.t("Max Resolution"))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                            Spacer()
                            Picker(L10n.t("Max Resolution"), selection: $settings.customPhotoLongEdge) {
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
                        Text(L10n.pick("Use Custom Quality Sliders", ar: "تخصيص الجودة يدوياً"))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                        Text(L10n.pick("Manually set exact HEIC quality and max pixel size.", ar: "تحكّم دقيق في جودة HEIC والحد الأقصى للأبعاد."))
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.56))
                    }
                }
                .tint(OLEDTheme.emeraldAccent)

                Divider().background(Color.white.opacity(0.08))

                VStack(alignment: .leading, spacing: 8) {
                    Text(L10n.t("Live Photo Handling"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)

                    Picker(L10n.t("Live Photo Handling"), selection: $settings.livePhotoMode) {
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
            sectionHeader(L10n.pick("ALBUMS & HISTORY", ar: "الألبومات والسجل"))

            VStack(spacing: 12) {
                Toggle(isOn: $settings.preserveExistingUserAlbums) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.pick("Keep Original Albums", ar: "الحفاظ على الألبومات الأصلية"))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                        Text(L10n.pick("Places shrunk copies back into the albums the original belonged to.", ar: "يضيف النسخة المضغوطة تلقائياً لنفس الألبومات التي كان فيها الأصل."))
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.55))
                    }
                }
                .tint(OLEDTheme.cyanAccent)

                if mediaScope.showsPhotoControls {
                    Divider().background(Color.white.opacity(0.08))

                    Toggle(isOn: $settings.autoAlbumShrunkScreenshots) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.pick("Group in \"Shrunk Screenshots\" Album", ar: "تجميع في ألبوم «Shrunk Screenshots»"))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                            Text(L10n.pick("Keeps shrunk screenshots organized cleanly in one album.", ar: "يحفظ لقطات الشاشة المضغوطة مرتّبة في ألبوم واحد."))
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
                            Text(L10n.pick("Group in \"Shrunk Recordings\" Album", ar: "تجميع في ألبوم «Shrunk Recordings»"))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                            Text(L10n.pick("Keeps shrunk screen recordings neatly in one album.", ar: "يحفظ تسجيلات الشاشة المضغوطة مرتّبة في ألبوم واحد."))
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.55))
                        }
                    }
                    .tint(OLEDTheme.coralAccent)
                }

                Divider().background(Color.white.opacity(0.08))

                Toggle(isOn: $settings.recordCompressedIDs) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.pick("Remember Already Shrunk Items", ar: "تذكّر العناصر المضغوطة مسبقاً"))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                        Text(L10n.pick("Automatically skips compressed copies in future batches.", ar: "يتخطى النسخ المضغوطة تلقائياً في الدفعات القادمة."))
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
            .tracking(L10n.isArabic ? 0 : 0.8)
            .foregroundStyle(.white.opacity(0.48))
            .padding(.horizontal, 4)
    }
}
