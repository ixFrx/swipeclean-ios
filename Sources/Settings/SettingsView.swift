import SwiftUI
import UIKit

/// Clean OLED dark-mode Settings sheet for SwipeClean v5.1+:
/// - Sticky Default Video Audio (`Unmuted` / `Muted`)
/// - Default Compression Quality, Pace Mode (`Steady` vs `Fast`), Auto-Pause Flush Limit, Thermal Guard & Background Running
/// - Zero-Spam Notifications (Silent 25% / 50% / 75% Milestone Updates toggle)
/// - Local Performance Caches (Library Size Index & Places Cache)
/// - Batch Diagnostics Log viewer (`Documents/batch_diagnostics.log`, copyable & clearable)
/// - Verified Storage Counters Reset & About SwipeClean
struct SettingsView: View {
    let libraryStore: PhotoLibraryStore

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var languageManager: AppLanguageManager

    @State private var backgroundManager = BatchBackgroundManager.shared
    @State private var notificationManager = BatchNotificationManager.shared
    @State private var cachedIndexEntries: Int = 0
    @State private var cachedPlacesEntries: Int = 0
    @State private var diagnosticsCount: Int = 0
    @State private var showTuningSheet = false
    @State private var showDiagnosticsSheet = false
    @State private var showProtectedSheet = false
    @State private var showClearSizeCacheConfirm = false
    @State private var showClearPlacesCacheConfirm = false
    @State private var showResetStatsAlert = false

    private var videoAudioBinding: Binding<Bool> {
        Binding(
            get: { libraryStore.isVideoMuted },
            set: { newMuted in
                HapticsManager.shared.buttonTap()
                libraryStore.setVideoMuted(newMuted)
            }
        )
    }

    private var paceModeBinding: Binding<CompressionPaceMode> {
        Binding(
            get: { libraryStore.compressionSettings.paceMode },
            set: { newPace in
                HapticsManager.shared.buttonTap()
                var copy = libraryStore.compressionSettings
                copy.paceMode = newPace
                libraryStore.updateCompressionSettings(copy)
            }
        )
    }

    private var autoPauseFlushBinding: Binding<AutoPauseFlushInterval> {
        Binding(
            get: { libraryStore.compressionSettings.autoPauseFlushInterval },
            set: { newVal in
                HapticsManager.shared.buttonTap()
                var copy = libraryStore.compressionSettings
                copy.autoPauseFlushInterval = newVal
                libraryStore.updateCompressionSettings(copy)
            }
        )
    }

    private var thermalGuardBinding: Binding<Bool> {
        Binding(
            get: { libraryStore.compressionSettings.thermalCooldownGuard },
            set: { newVal in
                var copy = libraryStore.compressionSettings
                copy.thermalCooldownGuard = newVal
                libraryStore.updateCompressionSettings(copy)
            }
        )
    }

    private var keepRunningBinding: Binding<Bool> {
        Binding(
            get: { backgroundManager.keepRunningInBackground },
            set: { newVal in
                HapticsManager.shared.buttonTap()
                backgroundManager.keepRunningInBackground = newVal
            }
        )
    }

    private var autoOLEDBlackoutBinding: Binding<Bool> {
        Binding(
            get: { backgroundManager.autoOLEDBlackoutEnabled },
            set: { newVal in
                HapticsManager.shared.buttonTap()
                backgroundManager.autoOLEDBlackoutEnabled = newVal
            }
        )
    }

    private var silentMilestonesBinding: Binding<Bool> {
        Binding(
            get: { notificationManager.silentMilestonesEnabled },
            set: { newVal in
                HapticsManager.shared.buttonTap()
                notificationManager.silentMilestonesEnabled = newVal
            }
        )
    }

    var body: some View {
        let _ = languageManager.language
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 20) {
                        // Language / اللغة (Instant Live Switcher)
                        VStack(alignment: .leading, spacing: 10) {
                            sectionTitle(L10n.t("Language / اللغة"))
                            VStack(alignment: .leading, spacing: 12) {
                                HStack(spacing: 12) {
                                    Image(systemName: "globe")
                                        .font(.body.weight(.semibold))
                                        .foregroundStyle(OLEDTheme.cyanAccent)
                                        .frame(width: 32, height: 32)
                                        .background(OLEDTheme.cyanAccent.opacity(0.16), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(L10n.t("App Language"))
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.white)
                                        Text(L10n.t("Switches the entire app and layout direction instantly."))
                                            .font(.caption)
                                            .foregroundStyle(.white.opacity(0.56))
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }

                                HStack(spacing: 8) {
                                    ForEach(AppLanguage.allCases) { option in
                                        let isSelected = languageManager.language == option
                                        Button {
                                            withAnimation(.easeInOut(duration: 0.2)) {
                                                languageManager.setLanguage(option)
                                            }
                                        } label: {
                                            Text(option.displayName)
                                                .font(.subheadline.weight(.bold))
                                                .lineLimit(1)
                                                .minimumScaleFactor(0.85)
                                                .foregroundStyle(isSelected ? .black : .white.opacity(0.82))
                                                .frame(maxWidth: .infinity)
                                                .padding(.vertical, 10)
                                                .background(
                                                    isSelected ? OLEDTheme.cyanAccent : Color.white.opacity(0.07),
                                                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                )
                                                .overlay(
                                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                        .strokeBorder(isSelected ? Color.clear : OLEDTheme.hairline, lineWidth: 1)
                                                )
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                            .padding(16)
                            .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(OLEDTheme.cyanAccent.opacity(0.32), lineWidth: 1))
                        }

                        // Video Playback Audio
                        VStack(alignment: .leading, spacing: 10) {
                            sectionTitle(L10n.t("Playback & Audio"))
                            VStack(alignment: .leading, spacing: 12) {
                                HStack(spacing: 12) {
                                    Image(systemName: libraryStore.isVideoMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                        .font(.body.weight(.semibold)).foregroundStyle(OLEDTheme.cyanAccent).frame(width: 28)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(L10n.t("Default Video Audio")).font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                                        Text(L10n.pick(
                                            "Stays remembered whenever you tap Mute or Unmute on a video.",
                                            ar: "يُحفظ اختيارك تلقائياً عند كتم أو تشغيل الصوت على أي فيديو."
                                        )).font(.caption).foregroundStyle(.white.opacity(0.56))
                                    }
                                }
                                Picker(L10n.t("Default Video Audio"), selection: videoAudioBinding) {
                                    Text(L10n.t("Unmuted")).tag(false)
                                    Text(L10n.t("Muted")).tag(true)
                                }
                                .pickerStyle(.segmented)
                            }
                            .padding(16)
                            .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))
                        }

                        // Compression Pace, Quality & Background Safety
                        VStack(alignment: .leading, spacing: 10) {
                            sectionTitle(L10n.pick("Shrinking & Background", ar: "الضغط والتشغيل في الخلفية"))
                            VStack(alignment: .leading, spacing: 12) {
                                Button {
                                    HapticsManager.shared.buttonTap()
                                    showTuningSheet = true
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: "slider.horizontal.3")
                                            .font(.subheadline.weight(.bold)).foregroundStyle(OLEDTheme.cyanAccent)
                                            .frame(width: 32, height: 32)
                                            .background(OLEDTheme.cyanAccent.opacity(0.16), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(L10n.pick("Default Quality Settings", ar: "إعدادات الجودة الافتراضية")).font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                                            Text(libraryStore.compressionSettings.summaryTag(for: .mixed)).font(.caption2).foregroundStyle(.white.opacity(0.56))
                                        }
                                        Spacer()
                                        Image(systemName: "chevron.forward").font(.caption.weight(.bold)).foregroundStyle(.white.opacity(0.32))
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                Divider().background(Color.white.opacity(0.08))

                                VStack(alignment: .leading, spacing: 6) {
                                    HStack {
                                        Text(L10n.pick("Default Compression Pace", ar: "سرعة الضغط الافتراضية"))
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.white)
                                        Spacer()
                                        Text(libraryStore.compressionSettings.paceMode == .steady
                                            ? L10n.pick("Cooler & Safer", ar: "أبرد وأكثر أماناً")
                                            : L10n.pick("Full Speed", ar: "أقصى سرعة"))
                                            .font(.caption2.weight(.bold))
                                            .foregroundStyle(libraryStore.compressionSettings.paceMode == .steady ? OLEDTheme.emeraldAccent : OLEDTheme.cyanAccent)
                                    }
                                    Picker(L10n.pick("Default Compression Pace", ar: "سرعة الضغط"), selection: paceModeBinding) {
                                        ForEach(CompressionPaceMode.allCases) { pace in
                                            Text(pace.badgeTitle).tag(pace)
                                        }
                                    }
                                    .pickerStyle(.segmented)
                                    Text(libraryStore.compressionSettings.paceMode.subtitle)
                                        .font(.caption2)
                                        .foregroundStyle(.white.opacity(0.54))
                                }

                                Divider().background(Color.white.opacity(0.08))

                                VStack(alignment: .leading, spacing: 6) {
                                    Text(L10n.pick("Pause & Prompt to Flush Originals", ar: "إيقاف تلقائي لحذف الأصول"))
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.white)
                                    Picker(L10n.pick("Auto-Pause Flush", ar: "تنظيف تلقائي"), selection: autoPauseFlushBinding) {
                                        ForEach(AutoPauseFlushInterval.allCases) { interval in
                                            Text(interval.title).tag(interval)
                                        }
                                    }
                                    .pickerStyle(.segmented)
                                    Text(L10n.pick(
                                        "Optional safety checkpoint so large batches never fill temporary storage before clearing Trash.",
                                        ar: "نقطة توقف اختيارية لحذف الأصول وتوفير المساحة أثناء الدفعات الكبيرة."
                                    ))
                                        .font(.caption2)
                                        .foregroundStyle(.white.opacity(0.54))
                                }

                                Divider().background(Color.white.opacity(0.08))

                                Toggle(L10n.pick("Pause Briefly If iPhone Warms Up", ar: "تهدئة تلقائية عند ارتفاع حرارة الآيفون"), isOn: thermalGuardBinding)
                                    .font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                                    .tint(OLEDTheme.amberAccent)

                                Divider().background(Color.white.opacity(0.08))

                                Toggle(L10n.t("Keep Running in Background"), isOn: keepRunningBinding)
                                    .font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                                    .tint(OLEDTheme.cyanAccent)

                                Divider().background(Color.white.opacity(0.08))

                                Toggle(isOn: autoOLEDBlackoutBinding) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(L10n.pick("Auto OLED Blackout (30s)", ar: "التعتيم التلقائي للشاشة (30ث)"))
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.white)
                                        Text(L10n.pick(
                                            "Fades to pure #000000 after 30s idle during active batches so iPhone stays awake overnight without Auto-Locking.",
                                            ar: "يعتم الشاشة للأسود الخالص بعد 30 ثانية أثناء الدفعات الطويلة لتوفير البطارية وإبقاء الجهاز يعمل دون قفل."
                                        ))
                                            .font(.caption2)
                                            .foregroundStyle(.white.opacity(0.54))
                                    }
                                }
                                .tint(OLEDTheme.emeraldAccent)
                            }
                            .padding(14)
                            .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))
                        }

                        // Safe & Protected Whitelist
                        VStack(alignment: .leading, spacing: 10) {
                            sectionTitle(L10n.pick("Safe & Protected Whitelist", ar: "قائمة الحماية والأمان"))
                            Button {
                                HapticsManager.shared.buttonTap()
                                showProtectedSheet = true
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "lock.shield.fill")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(OLEDTheme.emeraldAccent)
                                        .frame(width: 32, height: 32)
                                        .background(OLEDTheme.emeraldAccent.opacity(0.16), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(L10n.pick(
                                            "Protected Items (\(L10n.num(libraryStore.protectedAssetIDs.count)))",
                                            ar: "العناصر المحمية (\(L10n.num(libraryStore.protectedAssetIDs.count)))"
                                        ))
                                            .font(.subheadline.weight(.semibold).monospacedDigit())
                                            .foregroundStyle(.white)
                                        Text(L10n.pick(
                                            "Locked out of every Smart Clutter Radar. Apple Photos Favorites are also auto-protected.",
                                            ar: "مخفية ومحمية من جميع الرادارات الذكية. صور المفضلة محمية تلقائياً أيضاً."
                                        ))
                                            .font(.caption2)
                                            .foregroundStyle(.white.opacity(0.55))
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.forward")
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(.white.opacity(0.32))
                                }
                                .padding(14)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))
                        }

                        // Notifications
                        VStack(alignment: .leading, spacing: 10) {
                            sectionTitle(L10n.pick("Notifications", ar: "الإشعارات"))
                            VStack(alignment: .leading, spacing: 10) {
                                Toggle(isOn: silentMilestonesBinding) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(L10n.pick(
                                            "Silent Milestone Updates (25% / 50% / 75%)",
                                            ar: "تحديثات التقدم الصامتة (\(L10n.ltr("25% / 50% / 75%")))"
                                        ))
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.white)
                                        Text(L10n.pick(
                                            "Quietly updates one Lock Screen banner with zero sound or vibration. Batch completion & pause alerts stay active.",
                                            ar: "تحديث صامت لإشعار واحد على شاشة القفل بدون صوت أو اهتزاز، مع بقاء تنبيهات الاكتمال والتوقف."
                                        ))
                                            .font(.caption2)
                                            .foregroundStyle(.white.opacity(0.55))
                                    }
                                }
                                .tint(OLEDTheme.emeraldAccent)
                            }
                            .padding(14)
                            .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))
                        }

                        // Diagnostics & Local Speed Caches
                        VStack(alignment: .leading, spacing: 10) {
                            sectionTitle(L10n.pick("Diagnostics & Caches", ar: "التشخيص والذاكرة المؤقتة"))
                            VStack(spacing: 0) {
                                Button {
                                    HapticsManager.shared.buttonTap()
                                    showDiagnosticsSheet = true
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: "waveform.path.ecg")
                                            .font(.subheadline.weight(.semibold)).foregroundStyle(OLEDTheme.emeraldAccent)
                                            .frame(width: 32, height: 32)
                                            .background(OLEDTheme.emeraldAccent.opacity(0.15), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(L10n.t("Batch Diagnostics Log")).font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                                            Text(diagnosticsCount > 0
                                                ? L10n.pick(
                                                    "\(L10n.num(diagnosticsCount)) recent events, thermal & memory logs",
                                                    ar: "\(L10n.num(diagnosticsCount)) حدث حديث وسجلات الحرارة والذاكرة"
                                                )
                                                : L10n.pick("No batch events logged yet", ar: "لا توجد أحداث مسجلة بعد"))
                                                .font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.55))
                                        }
                                        Spacer()
                                        Image(systemName: "chevron.forward").font(.caption.weight(.bold)).foregroundStyle(.white.opacity(0.32))
                                    }
                                    .padding(14)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                Divider().background(Color.white.opacity(0.08)).padding(.leading, 56)

                                cacheRow(
                                    icon: "internaldrive.fill",
                                    accent: OLEDTheme.cyanAccent,
                                    title: L10n.t("Library Size Index"),
                                    subtitle: L10n.pick(
                                        "\(L10n.num(cachedIndexEntries)) items cached on device",
                                        ar: "\(L10n.num(cachedIndexEntries)) عنصر مفهرس على الجهاز"
                                    ),
                                    isEmpty: cachedIndexEntries == 0
                                ) { showClearSizeCacheConfirm = true }

                                Divider().background(Color.white.opacity(0.08)).padding(.leading, 56)

                                cacheRow(
                                    icon: "mappin.and.ellipse",
                                    accent: OLEDTheme.amberAccent,
                                    title: L10n.pick("Places City Cache", ar: "ذاكرة المواقع والمدن"),
                                    subtitle: L10n.pick(
                                        "\(L10n.num(cachedPlacesEntries)) locations cached",
                                        ar: "\(L10n.num(cachedPlacesEntries)) موقع محفوظ مؤقتاً"
                                    ),
                                    isEmpty: cachedPlacesEntries == 0
                                ) { showClearPlacesCacheConfirm = true }
                            }
                            .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))
                        }

                        // Storage Stats Reset
                        VStack(alignment: .leading, spacing: 10) {
                            sectionTitle(L10n.t("Storage Counters"))
                            HStack(spacing: 12) {
                                Image(systemName: "checkmark.seal.fill")
                                    .font(.subheadline.weight(.semibold)).foregroundStyle(OLEDTheme.emeraldAccent)
                                    .frame(width: 32, height: 32)
                                    .background(OLEDTheme.emeraldAccent.opacity(0.16), in: RoundedRectangle(cornerRadius: 9, style: .continuous))

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(L10n.pick(
                                        "\(ByteSizeFormatter.formatHero(libraryStore.verifiedTotalBytesFreed)) Freed",
                                        ar: "تم توفير \(ByteSizeFormatter.formatHero(libraryStore.verifiedTotalBytesFreed))"
                                    ))
                                        .font(.subheadline.weight(.semibold).monospacedDigit()).foregroundStyle(.white)
                                    Text(L10n.pick(
                                        "\(ByteSizeFormatter.format(libraryStore.verifiedDeletedBytes)) deleted • \(ByteSizeFormatter.format(libraryStore.verifiedShrunkNetBytes)) shrunk • \(L10n.num(libraryStore.verifiedItemsCleaned)) cleaned",
                                        ar: "\(ByteSizeFormatter.format(libraryStore.verifiedDeletedBytes)) محذوف • \(ByteSizeFormatter.format(libraryStore.verifiedShrunkNetBytes)) ضغط • \(L10n.num(libraryStore.verifiedItemsCleaned)) عنصر"
                                    ))
                                        .font(.caption2.monospacedDigit()).foregroundStyle(.white.opacity(0.55)).lineLimit(2)
                                }

                                Spacer(minLength: 6)

                                let isZero = libraryStore.verifiedTotalBytesFreed == 0 && libraryStore.verifiedItemsCleaned == 0
                                Button(L10n.t("Reset")) {
                                    HapticsManager.shared.buttonTap()
                                    showResetStatsAlert = true
                                }
                                .font(.caption.weight(.bold))
                                .foregroundStyle(isZero ? .white.opacity(0.28) : OLEDTheme.coralAccent)
                                .padding(.horizontal, 12).padding(.vertical, 6)
                                .background(isZero ? Color.white.opacity(0.05) : OLEDTheme.coralAccent.opacity(0.15), in: Capsule())
                                .buttonStyle(.plain).disabled(isZero)
                            }
                            .padding(14)
                            .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))
                        }

                        // About v5.1
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("SwipeClean").font(.subheadline.weight(.bold)).foregroundStyle(.white)
                                Spacer()
                                Text("v5.1").font(.caption.weight(.bold).monospacedDigit()).foregroundStyle(OLEDTheme.cyanAccent)
                            }
                            Text(L10n.pick(
                                "100% on-device photo, video, screen recording, ProRAW, and file cleaning. Zero third-party packages; your media never leaves your iPhone.",
                                ar: "تنظيف وضغط الصور والفيديوهات وتسجيلات الشاشة و ProRAW والملفات 100% على جهازك فقط. بدون أي حزم خارجية، وملفاتك لا تغادر الآيفون أبداً."
                            ))
                                .font(.caption).foregroundStyle(.white.opacity(0.54))
                        }
                        .padding(16)
                        .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))
                    }
                    .padding(18)
                }
            }
            .navigationTitle(L10n.t("Settings"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Color.black, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L10n.t("Done")) { dismiss() }.fontWeight(.semibold).foregroundStyle(.white)
                }
            }
        }
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showTuningSheet) {
            CompressionTuningSheet(
                settings: Binding(
                    get: { libraryStore.compressionSettings },
                    set: { libraryStore.updateCompressionSettings($0) }
                ),
                mediaScope: .mixed
            )
            .applyAppLanguage()
        }
        .sheet(isPresented: $showDiagnosticsSheet, onDismiss: {
            Task { await refreshCounts() }
        }) {
            BatchDiagnosticsSheet()
                .applyAppLanguage()
        }
        .sheet(isPresented: $showProtectedSheet) {
            ProtectedItemsSheet(libraryStore: libraryStore)
                .applyAppLanguage()
        }
        .task { await refreshCounts() }
        .confirmationDialog(L10n.pick("Rebuild Library Size Index?", ar: "إعادة بناء فهرس أحجام المكتبة؟"), isPresented: $showClearSizeCacheConfirm, titleVisibility: .visible) {
            Button(L10n.pick("Clear & Rebuild", ar: "مسح وإعادة البناء"), role: .destructive) {
                Task {
                    await libraryStore.clearFileSizeCache()
                    await refreshCounts()
                }
            }
            Button(L10n.t("Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.pick(
                "File sizes will re-measure in the background. Reviewed progress, Wave checklists, and Trash Queue stay safe.",
                ar: "سيعاد قياس أحجام الملفات تلقائياً في الخلفية. تقدمك وسلة المحذوفات وقوائم الدفعات تبقى آمنة."
            ))
        }
        .confirmationDialog(L10n.t("Clear Places Cache?"), isPresented: $showClearPlacesCacheConfirm, titleVisibility: .visible) {
            Button(L10n.t("Clear Places Cache"), role: .destructive) {
                Task {
                    await libraryStore.clearPlacesCache()
                    await refreshCounts()
                }
            }
            Button(L10n.t("Cancel"), role: .cancel) {}
        }
        .alert(L10n.pick("Reset Storage Counters?", ar: "تصفير عدادات المساحة؟"), isPresented: $showResetStatsAlert) {
            Button(L10n.t("Reset Counters"), role: .destructive) {
                HapticsManager.shared.buttonTap()
                libraryStore.resetVerifiedStorageStats()
            }
            Button(L10n.t("Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.pick(
                "Resets Freed, Deleted, Shrunk, Cleaned count, and History back to 0. Reviewed history, Wave checklists, and Trash Queue stay safe.",
                ar: "سيعيد عدادات المساحة المُوفَّرة والمحذوفة والمضغوطة والسجل إلى 0 فقط، دون حذف أي صور أو فيديوهات."
            ))
        }
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text).font(.subheadline.weight(.bold)).foregroundStyle(.white.opacity(0.62)).padding(.horizontal, 4)
    }

    private func cacheRow(icon: String, accent: Color, title: String, subtitle: String, isEmpty: Bool, onClear: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.subheadline.weight(.semibold)).foregroundStyle(accent)
                .frame(width: 32, height: 32)
                .background(accent.opacity(0.15), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                Text(subtitle).font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.55))
            }
            Spacer()
            Button(L10n.t("Clear"), action: onClear)
                .font(.caption.weight(.bold))
                .foregroundStyle(isEmpty ? .white.opacity(0.28) : OLEDTheme.coralAccent)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(isEmpty ? Color.white.opacity(0.05) : OLEDTheme.coralAccent.opacity(0.15), in: Capsule())
                .buttonStyle(.plain).disabled(isEmpty)
        }
        .padding(14)
    }

    private func refreshCounts() async {
        cachedIndexEntries = await libraryStore.cachedFileSizeEntryCount()
        cachedPlacesEntries = await libraryStore.cachedPlacesEntryCount()
        diagnosticsCount = await BatchDiagnosticsLogger.shared.recentLines(limit: 50).count
    }
}

// MARK: - Settings -> Batch Diagnostics Viewer Sheet

private struct BatchDiagnosticsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var languageManager: AppLanguageManager

    @State private var lines: [String] = []
    @State private var copiedConfirmation = false
    @State private var isLoading = true

    var body: some View {
        let _ = languageManager.language
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                if isLoading {
                    ProgressView().tint(OLEDTheme.cyanAccent)
                } else if lines.isEmpty {
                    ContentUnavailableView(
                        L10n.pick("No Batch Events Yet", ar: "لا توجد سجلات بعد"),
                        systemImage: "waveform.path.ecg",
                        description: Text(L10n.pick(
                            "Batch starts, thermal cooldowns, memory warnings, pauses, and item errors are logged here automatically in plain English.",
                            ar: "يتم تسجيل بدء الدفعات والتهدئة الحرارية وتنبيهات الذاكرة والتوقف والأخطاء هنا تلقائياً."
                        ))
                    )
                    .foregroundStyle(.white)
                } else {
                    ScrollView(showsIndicators: true) {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            ForEach(Array(lines.reversed().enumerated()), id: \.offset) { _, line in
                                Text(line)
                                    .font(.system(.caption2, design: .monospaced))
                                    .foregroundStyle(colorForLogLine(line))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(10)
                                    .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    .environment(\.layoutDirection, .leftToRight)
                            }
                        }
                        .padding(16)
                    }
                }
            }
            .navigationTitle(L10n.pick("Batch Diagnostics", ar: "سجل التشخيص"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Color.black, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !lines.isEmpty {
                        Button(L10n.t("Clear"), role: .destructive) {
                            HapticsManager.shared.buttonTap()
                            Task {
                                await BatchDiagnosticsLogger.shared.clear()
                                lines = []
                            }
                        }
                        .foregroundStyle(OLEDTheme.coralAccent)
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if !lines.isEmpty {
                        Button {
                            HapticsManager.shared.buttonTap()
                            Task {
                                let text = await BatchDiagnosticsLogger.shared.exportPlainText(limit: 50)
                                UIPasteboard.general.string = text
                                copiedConfirmation = true
                                try? await Task.sleep(nanoseconds: 2_000_000_000)
                                copiedConfirmation = false
                            }
                        } label: {
                            Label(copiedConfirmation ? L10n.t("Copied!") : L10n.t("Copy"), systemImage: copiedConfirmation ? "checkmark" : "doc.on.doc")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(copiedConfirmation ? OLEDTheme.emeraldAccent : OLEDTheme.cyanAccent)
                        }
                    }

                    Button(L10n.t("Done")) { dismiss() }
                        .fontWeight(.semibold)
                        .foregroundStyle(.white)
                }
            }
        }
        .preferredColorScheme(.dark)
        .task {
            lines = await BatchDiagnosticsLogger.shared.recentLines(limit: 50)
            isLoading = false
        }
    }

    private func colorForLogLine(_ line: String) -> Color {
        if line.contains("[Memory]") || line.contains("[ItemError]") {
            return OLEDTheme.coralAccent
        } else if line.contains("[Thermal]") || line.contains("[Background]") || line.contains("[VideoRetry]") {
            return OLEDTheme.amberAccent
        } else if line.contains("[VideoSkip]") || line.contains("[PhotoSkip]") || line.contains("[PreSkip]") {
            return OLEDTheme.emeraldAccent.opacity(0.92)
        } else if line.contains("[Pace]") || line.contains("[Hygiene]") {
            return OLEDTheme.cyanAccent
        }
        return .white.opacity(0.84)
    }
}
