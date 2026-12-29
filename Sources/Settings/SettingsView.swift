import SwiftUI

/// Clean dark-mode Settings screen for SwipeClean v5 Command Center:
/// - Home Hero Card Display Mode (`Verified v5+` vs `Combined Total`)
/// - Sticky Default Video Audio (`Unmuted` / `Muted`)
/// - Compression Studio Defaults + Thermal Cooldown Guard + Background Keep-Alive
/// - Local Performance Caches (Library Metadata Index & Places Cache)
/// - Verified Storage Statistics Reset + About SwipeClean v5.0
struct SettingsView: View {
    let libraryStore: PhotoLibraryStore

    @Environment(\.dismiss) private var dismiss

    @State private var backgroundManager = BatchBackgroundManager()
    @State private var cachedIndexEntries: Int = 0
    @State private var cachedPlacesEntries: Int = 0
    @State private var showTuningSheet = false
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

    private var heroModeBinding: Binding<HomeHeroDisplayMode> {
        Binding(
            get: { libraryStore.compressionSettings.homeHeroDisplayMode },
            set: { newMode in
                HapticsManager.shared.buttonTap()
                var copy = libraryStore.compressionSettings
                copy.homeHeroDisplayMode = newMode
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

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 20) {
                        // Home Hero Card Display Mode
                        VStack(alignment: .leading, spacing: 10) {
                            sectionTitle("HOME COMMAND CENTER")
                            VStack(alignment: .leading, spacing: 12) {
                                HStack(spacing: 12) {
                                    Image(systemName: "chart.bar.doc.horizontal.fill")
                                        .font(.body.weight(.semibold))
                                        .foregroundStyle(OLEDTheme.emeraldAccent)
                                        .frame(width: 28)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("Home Hero Card Mode")
                                            .font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                                        Text("Choose between 100% Verified v5+ exact savings or combined estimate.")
                                            .font(.caption).foregroundStyle(.white.opacity(0.56))
                                    }
                                }
                                Picker("Home Hero Display Mode", selection: heroModeBinding) {
                                    ForEach(HomeHeroDisplayMode.allCases) { mode in
                                        Text(mode.shortTitle).tag(mode)
                                    }
                                }
                                .pickerStyle(.segmented)
                            }
                            .padding(16)
                            .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))
                        }

                        // Video Playback Audio
                        VStack(alignment: .leading, spacing: 10) {
                            sectionTitle("VIDEO PLAYBACK")
                            VStack(alignment: .leading, spacing: 12) {
                                HStack(spacing: 12) {
                                    Image(systemName: libraryStore.isVideoMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                        .font(.body.weight(.semibold)).foregroundStyle(OLEDTheme.cyanAccent).frame(width: 28)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("Default Video Audio").font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                                        Text("Stays synced whenever you toggle sound on any video card.").font(.caption).foregroundStyle(.white.opacity(0.56))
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

                        // Compression Studio & Wave Engine
                        VStack(alignment: .leading, spacing: 10) {
                            sectionTitle("COMPRESSION STUDIO & WAVES")
                            VStack(spacing: 12) {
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
                                            Text("Customize Quality & Controls").font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                                            Text(libraryStore.compressionSettings.compactSummaryTag).font(.caption2).foregroundStyle(.white.opacity(0.56))
                                        }
                                        Spacer()
                                        Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(.white.opacity(0.32))
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                Divider().background(Color.white.opacity(0.08))

                                Toggle("Thermal Cooldown Guard", isOn: thermalGuardBinding)
                                    .font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                                    .tint(OLEDTheme.amberAccent)

                                Divider().background(Color.white.opacity(0.08))

                                Toggle("Keep Running in Background", isOn: keepRunningBinding)
                                    .font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                                    .tint(OLEDTheme.cyanAccent)
                            }
                            .padding(14)
                            .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))
                        }

                        // Local Performance Caches
                        VStack(alignment: .leading, spacing: 10) {
                            sectionTitle("LOCAL PERFORMANCE INDEX")
                            VStack(spacing: 0) {
                                cacheRow(
                                    icon: "internaldrive.fill",
                                    accent: OLEDTheme.cyanAccent,
                                    title: "Library Metadata Index",
                                    subtitle: "\(cachedIndexEntries.formatted()) assets cached locally",
                                    isEmpty: cachedIndexEntries == 0
                                ) { showClearSizeCacheConfirm = true }

                                Divider().background(Color.white.opacity(0.08)).padding(.leading, 56)

                                cacheRow(
                                    icon: "mappin.and.ellipse",
                                    accent: OLEDTheme.amberAccent,
                                    title: "Places Geocode Cache",
                                    subtitle: "\(cachedPlacesEntries.formatted()) locations cached locally",
                                    isEmpty: cachedPlacesEntries == 0
                                ) { showClearPlacesCacheConfirm = true }
                            }
                            .background(OLEDTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(OLEDTheme.hairline, lineWidth: 1))
                        }

                        // Verified Storage Stats Reset
                        VStack(alignment: .leading, spacing: 10) {
                            sectionTitle("VERIFIED STORAGE LEDGER")
                            HStack(spacing: 12) {
                                Image(systemName: "checkmark.seal.fill")
                                    .font(.subheadline.weight(.semibold)).foregroundStyle(OLEDTheme.emeraldAccent)
                                    .frame(width: 32, height: 32)
                                    .background(OLEDTheme.emeraldAccent.opacity(0.16), in: RoundedRectangle(cornerRadius: 9, style: .continuous))

                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(ByteSizeFormatter.formatHero(libraryStore.verifiedTotalBytesFreed)) Verified Freed")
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

                        // About v5.0
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("SwipeClean Command Center").font(.subheadline.weight(.bold)).foregroundStyle(.white)
                                Spacer()
                                Text("v5.0").font(.caption.weight(.bold).monospacedDigit()).foregroundStyle(OLEDTheme.cyanAccent)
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
                )
            )
        }
        .task { await refreshCounts() }
        .confirmationDialog("Rebuild Library Metadata Index?", isPresented: $showClearSizeCacheConfirm, titleVisibility: .visible) {
            Button("Clear & Rebuild Index", role: .destructive) {
                Task {
                    await libraryStore.clearFileSizeCache()
                    await refreshCounts()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("File sizes and codec metadata will re-index in the background. Reviewed progress, Wave Plans, and Trash Queue are untouched.")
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
        .alert("Reset Verified v5+ Stats?", isPresented: $showResetStatsAlert) {
            Button("Reset Verified Counters", role: .destructive) {
                HapticsManager.shared.buttonTap()
                libraryStore.resetVerifiedStorageStats()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Resets Verified Deleted, Verified Shrunk, Items Cleaned, and Cleanup Ledger back to 0. Legacy Archive, reviewed history, Wave Plans, and Trash Queue stay safe.")
        }
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text).font(.caption2.weight(.bold)).tracking(0.8).foregroundStyle(.white.opacity(0.48)).padding(.horizontal, 4)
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
    }
}
