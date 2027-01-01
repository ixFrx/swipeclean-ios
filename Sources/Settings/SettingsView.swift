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
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 20) {
                        // Video Playback Audio
                        VStack(alignment: .leading, spacing: 10) {
                            sectionTitle("Video Playback")
                            VStack(alignment: .leading, spacing: 12) {
                                HStack(spacing: 12) {
                                    Image(systemName: libraryStore.isVideoMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                        .font(.body.weight(.semibold)).foregroundStyle(OLEDTheme.cyanAccent).frame(width: 28)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("Default Video Audio").font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                                        Text("Stays remembered whenever you tap Mute or Unmute on a video.").font(.caption).foregroundStyle(.white.opacity(0.56))
                                    }
                                }
                                Picker("Default Video Audio", selection: videoAudioBinding) {
                                    Text("Unmuted").tag(false)
                                    Text("Muted").tag(true)
                                }
                                .pickerStyle(.segmented)
                            }
                            .padding(16)
                            .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))
                        }

                        // Compression Pace, Quality & Background Safety
                        VStack(alignment: .leading, spacing: 10) {
                            sectionTitle("Shrinking & Background")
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
                                            Text("Default Quality Settings").font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                                            Text(libraryStore.compressionSettings.summaryTag(for: .mixed)).font(.caption2).foregroundStyle(.white.opacity(0.56))
                                        }
                                        Spacer()
                                        Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(.white.opacity(0.32))
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                Divider().background(Color.white.opacity(0.08))

                                VStack(alignment: .leading, spacing: 6) {
                                    HStack {
                                        Text("Default Compression Pace")
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.white)
                                        Spacer()
                                        Text(libraryStore.compressionSettings.paceMode == .steady ? "Cooler & Safer" : "Full Speed")
                                            .font(.caption2.weight(.bold))
                                            .foregroundStyle(libraryStore.compressionSettings.paceMode == .steady ? OLEDTheme.emeraldAccent : OLEDTheme.cyanAccent)
                                    }
                                    Picker("Default Compression Pace", selection: paceModeBinding) {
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
                                    Text("Pause & Prompt to Flush Originals")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.white)
                                    Picker("Auto-Pause Flush", selection: autoPauseFlushBinding) {
                                        ForEach(AutoPauseFlushInterval.allCases) { interval in
                                            Text(interval.title).tag(interval)
                                        }
                                    }
                                    .pickerStyle(.segmented)
                                    Text("Optional safety checkpoint so large batches never fill temporary storage before clearing Trash.")
                                        .font(.caption2)
                                        .foregroundStyle(.white.opacity(0.54))
                                }

                                Divider().background(Color.white.opacity(0.08))

                                Toggle("Pause Briefly If iPhone Warms Up", isOn: thermalGuardBinding)
                                    .font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                                    .tint(OLEDTheme.amberAccent)

                                Divider().background(Color.white.opacity(0.08))

                                Toggle("Keep Running in Background", isOn: keepRunningBinding)
                                    .font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                                    .tint(OLEDTheme.cyanAccent)

                                Divider().background(Color.white.opacity(0.08))

                                Toggle(isOn: autoOLEDBlackoutBinding) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("Auto OLED Blackout (30s)")
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.white)
                                        Text("Fades to pure #000000 after 30s idle during active batches so iPhone stays awake overnight without Auto-Locking.")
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
                            sectionTitle("Safe & Protected Whitelist")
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
                                        Text("Protected Items (\(libraryStore.protectedAssetIDs.count))")
                                            .font(.subheadline.weight(.semibold).monospacedDigit())
                                            .foregroundStyle(.white)
                                        Text("Locked out of every Smart Clutter Radar. Apple Photos Favorites are also auto-protected.")
                                            .font(.caption2)
                                            .foregroundStyle(.white.opacity(0.55))
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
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
                            sectionTitle("Notifications")
                            VStack(alignment: .leading, spacing: 10) {
                                Toggle(isOn: silentMilestonesBinding) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("Silent Milestone Updates (25% / 50% / 75%)")
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.white)
                                        Text("Quietly updates one Lock Screen banner with zero sound or vibration. Batch completion & pause alerts stay active.")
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
                            sectionTitle("Diagnostics & Caches")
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
                                            Text("Batch Diagnostics Log").font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                                            Text(diagnosticsCount > 0 ? "\(diagnosticsCount) recent events, thermal & memory logs" : "No batch events logged yet")
                                                .font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.55))
                                        }
                                        Spacer()
                                        Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(.white.opacity(0.32))
                                    }
                                    .padding(14)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                Divider().background(Color.white.opacity(0.08)).padding(.leading, 56)

                                cacheRow(
                                    icon: "internaldrive.fill",
                                    accent: OLEDTheme.cyanAccent,
                                    title: "Library Size Index",
                                    subtitle: "\(cachedIndexEntries.formatted()) items cached on device",
                                    isEmpty: cachedIndexEntries == 0
                                ) { showClearSizeCacheConfirm = true }

                                Divider().background(Color.white.opacity(0.08)).padding(.leading, 56)

                                cacheRow(
                                    icon: "mappin.and.ellipse",
                                    accent: OLEDTheme.amberAccent,
                                    title: "Places City Cache",
                                    subtitle: "\(cachedPlacesEntries.formatted()) locations cached",
                                    isEmpty: cachedPlacesEntries == 0
                                ) { showClearPlacesCacheConfirm = true }
                            }
                            .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))
                        }

                        // Storage Stats Reset
                        VStack(alignment: .leading, spacing: 10) {
                            sectionTitle("Storage Counters")
                            HStack(spacing: 12) {
                                Image(systemName: "checkmark.seal.fill")
                                    .font(.subheadline.weight(.semibold)).foregroundStyle(OLEDTheme.emeraldAccent)
                                    .frame(width: 32, height: 32)
                                    .background(OLEDTheme.emeraldAccent.opacity(0.16), in: RoundedRectangle(cornerRadius: 9, style: .continuous))

                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(ByteSizeFormatter.formatHero(libraryStore.verifiedTotalBytesFreed)) Freed")
                                        .font(.subheadline.weight(.semibold).monospacedDigit()).foregroundStyle(.white)
                                    Text("\(ByteSizeFormatter.format(libraryStore.verifiedDeletedBytes)) deleted • \(ByteSizeFormatter.format(libraryStore.verifiedShrunkNetBytes)) shrunk • \(libraryStore.verifiedItemsCleaned.formatted()) cleaned")
                                        .font(.caption2.monospacedDigit()).foregroundStyle(.white.opacity(0.55)).lineLimit(2)
                                }

                                Spacer(minLength: 6)

                                let isZero = libraryStore.verifiedTotalBytesFreed == 0 && libraryStore.verifiedItemsCleaned == 0
                                Button("Reset") {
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
                            Text("100% on-device photo, video, screen recording, ProRAW, and file cleaning. Zero third-party packages; your media never leaves your iPhone.")
                                .font(.caption).foregroundStyle(.white.opacity(0.54))
                        }
                        .padding(16)
                        .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))
                    }
                    .padding(18)
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Color.black, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }.fontWeight(.semibold).foregroundStyle(.white)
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
        }
        .sheet(isPresented: $showDiagnosticsSheet, onDismiss: {
            Task { await refreshCounts() }
        }) {
            BatchDiagnosticsSheet()
        }
        .sheet(isPresented: $showProtectedSheet) {
            ProtectedItemsSheet(libraryStore: libraryStore)
        }
        .task { await refreshCounts() }
        .confirmationDialog("Rebuild Library Size Index?", isPresented: $showClearSizeCacheConfirm, titleVisibility: .visible) {
            Button("Clear & Rebuild", role: .destructive) {
                Task {
                    await libraryStore.clearFileSizeCache()
                    await refreshCounts()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("File sizes will re-measure in the background. Reviewed progress, Wave checklists, and Trash Queue stay safe.")
        }
        .confirmationDialog("Clear Places Cache?", isPresented: $showClearPlacesCacheConfirm, titleVisibility: .visible) {
            Button("Clear Places Cache", role: .destructive) {
                Task {
                    await libraryStore.clearPlacesCache()
                    await refreshCounts()
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Reset Storage Counters?", isPresented: $showResetStatsAlert) {
            Button("Reset Counters", role: .destructive) {
                HapticsManager.shared.buttonTap()
                libraryStore.resetVerifiedStorageStats()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Resets Freed, Deleted, Shrunk, Cleaned count, and History back to 0. Reviewed history, Wave checklists, and Trash Queue stay safe.")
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
            Button("Clear", action: onClear)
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

    @State private var lines: [String] = []
    @State private var copiedConfirmation = false
    @State private var isLoading = true

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                if isLoading {
                    ProgressView().tint(OLEDTheme.cyanAccent)
                } else if lines.isEmpty {
                    ContentUnavailableView(
                        "No Batch Events Yet",
                        systemImage: "waveform.path.ecg",
                        description: Text("Batch starts, thermal cooldowns, memory warnings, pauses, and item errors are logged here automatically in plain English.")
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
                            }
                        }
                        .padding(16)
                    }
                }
            }
            .navigationTitle("Batch Diagnostics")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Color.black, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !lines.isEmpty {
                        Button("Clear", role: .destructive) {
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
                            Label(copiedConfirmation ? "Copied!" : "Copy", systemImage: copiedConfirmation ? "checkmark" : "doc.on.doc")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(copiedConfirmation ? OLEDTheme.emeraldAccent : OLEDTheme.cyanAccent)
                        }
                    }

                    Button("Done") { dismiss() }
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
