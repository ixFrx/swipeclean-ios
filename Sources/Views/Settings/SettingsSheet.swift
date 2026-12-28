import SwiftUI

/// Clean dark-mode Settings sheet for sticky default video audio preference and local cache management.
struct SettingsSheet: View {
    let libraryStore: PhotoLibraryStore

    @Environment(\.dismiss) private var dismiss

    @State private var cachedSizeEntries: Int = 0
    @State private var cachedPlacesEntries: Int = 0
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

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 22) {
                        // Video Playback Preference
                        VStack(alignment: .leading, spacing: 10) {
                            Text("VIDEO PLAYBACK")
                                .font(.caption2.weight(.bold))
                                .tracking(0.8)
                                .foregroundStyle(.white.opacity(0.48))
                                .padding(.horizontal, 4)

                            VStack(alignment: .leading, spacing: 12) {
                                HStack(spacing: 12) {
                                    Image(systemName: libraryStore.isVideoMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                        .font(.body.weight(.semibold))
                                        .foregroundStyle(Color(red: 0.35, green: 0.62, blue: 1.0))
                                        .frame(width: 28)

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("Default Video Audio")
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.white)
                                        Text("Stays synced whenever you toggle sound on any video card.")
                                            .font(.caption)
                                            .foregroundStyle(.white.opacity(0.56))
                                    }
                                }

                                Picker("Default Video Audio", selection: videoAudioBinding) {
                                    Text("Unmuted").tag(false)
                                    Text("Muted").tag(true)
                                }
                                .pickerStyle(.segmented)
                            }
                            .padding(16)
                            .background(Color(red: 0.085, green: 0.085, blue: 0.098), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 18, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                            )
                        }

                        // Local Metadata Caches
                        VStack(alignment: .leading, spacing: 10) {
                            Text("LOCAL PERFORMANCE CACHES")
                                .font(.caption2.weight(.bold))
                                .tracking(0.8)
                                .foregroundStyle(.white.opacity(0.48))
                                .padding(.horizontal, 4)

                            VStack(spacing: 0) {
                                cacheRow(
                                    icon: "internaldrive.fill",
                                    accent: Color(red: 0.22, green: 0.82, blue: 0.76),
                                    title: "File Size Cache",
                                    subtitle: "\(cachedSizeEntries.formatted()) assets cached locally",
                                    isEmpty: cachedSizeEntries == 0
                                ) {
                                    showClearSizeCacheConfirm = true
                                }

                                Divider()
                                    .background(Color.white.opacity(0.08))
                                    .padding(.leading, 56)

                                cacheRow(
                                    icon: "mappin.and.ellipse",
                                    accent: Color(red: 1.0, green: 0.64, blue: 0.24),
                                    title: "Places Geocode Cache",
                                    subtitle: "\(cachedPlacesEntries.formatted()) locations cached locally",
                                    isEmpty: cachedPlacesEntries == 0
                                ) {
                                    showClearPlacesCacheConfirm = true
                                }
                            }
                            .background(Color(red: 0.085, green: 0.085, blue: 0.098), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 18, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                            )

                            Text("Clearing caches never touches your reviewed progress, Trash Queue, or Lifetime Storage Freed.")
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.45))
                                .padding(.horizontal, 4)
                        }

                        // Storage Statistics Reset
                        VStack(alignment: .leading, spacing: 10) {
                            Text("STORAGE STATISTICS")
                                .font(.caption2.weight(.bold))
                                .tracking(0.8)
                                .foregroundStyle(.white.opacity(0.48))
                                .padding(.horizontal, 4)

                            HStack(spacing: 12) {
                                Image(systemName: "chart.bar.fill")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Color(red: 0.24, green: 0.88, blue: 0.58))
                                    .frame(width: 32, height: 32)
                                    .background(Color(red: 0.24, green: 0.88, blue: 0.58).opacity(0.16), in: RoundedRectangle(cornerRadius: 9, style: .continuous))

                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(ByteSizeFormatter.formatHero(libraryStore.totalBytesFreed)) Freed")
                                        .font(.subheadline.weight(.semibold).monospacedDigit())
                                        .foregroundStyle(.white)
                                    Text("\(ByteSizeFormatter.format(libraryStore.deletedBytes)) deleted • \(ByteSizeFormatter.format(libraryStore.totalCompressionBytesSaved)) shrunk • \(libraryStore.totalItemsCleaned.formatted()) cleaned")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.white.opacity(0.54))
                                        .lineLimit(2)
                                }

                                Spacer(minLength: 6)

                                let isZero = libraryStore.totalBytesFreed == 0 && libraryStore.totalItemsCleaned == 0
                                Button("Reset") {
                                    HapticsManager.shared.buttonTap()
                                    showResetStatsAlert = true
                                }
                                .font(.caption.weight(.bold))
                                .foregroundStyle(isZero ? .white.opacity(0.28) : Color(red: 1.0, green: 0.38, blue: 0.42))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(
                                    isZero
                                        ? Color.white.opacity(0.05)
                                        : Color(red: 1.0, green: 0.25, blue: 0.31).opacity(0.15),
                                    in: Capsule()
                                )
                                .buttonStyle(.plain)
                                .disabled(isZero)
                            }
                            .padding(14)
                            .background(Color(red: 0.085, green: 0.085, blue: 0.098), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 18, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                            )

                            Text("Reset Storage Stats zeroes only the freed-storage counters so you can start fresh without affecting reviewed progress, Trash Queue, or caches.")
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.45))
                                .padding(.horizontal, 4)
                        }

                        // About Card
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("SwipeClean")
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(.white)
                                Spacer()
                                Text("v4.0")
                                    .font(.caption.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(.white.opacity(0.55))
                            }
                            Text("100% on-device photo, video, ProRAW, and file cleaning. Your media never leaves your iPhone.")
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.54))
                        }
                        .padding(16)
                        .background(Color(red: 0.085, green: 0.085, blue: 0.098), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                        )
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
                    Button("Done") { dismiss() }
                        .fontWeight(.semibold)
                        .foregroundStyle(.white)
                }
            }
        }
        .preferredColorScheme(.dark)
        .task {
            await refreshCacheCounts()
        }
        .confirmationDialog(
            "Clear File Size Cache?",
            isPresented: $showClearSizeCacheConfirm,
            titleVisibility: .visible
        ) {
            Button("Clear Size Cache", role: .destructive) {
                Task {
                    await libraryStore.clearFileSizeCache()
                    await refreshCacheCounts()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("File sizes will be re-read from Photos as needed. Your reviewed progress and Trash Queue are untouched.")
        }
        .confirmationDialog(
            "Clear Places Cache?",
            isPresented: $showClearPlacesCacheConfirm,
            titleVisibility: .visible
        ) {
            Button("Clear Places Cache", role: .destructive) {
                Task {
                    await libraryStore.clearPlacesCache()
                    await refreshCacheCounts()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("City names will be resolved again the next time you open Places.")
        }
        .alert("Reset Storage Stats?", isPresented: $showResetStatsAlert) {
            Button("Reset Counters", role: .destructive) {
                HapticsManager.shared.buttonTap()
                libraryStore.resetStorageStats()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This resets Deleted Bytes, Shrunk Bytes, and Items Cleaned back to 0. Your reviewed history, Trash Queue, and file-size cache will not be touched.")
        }
    }

    private func cacheRow(
        icon: String,
        accent: Color,
        title: String,
        subtitle: String,
        isEmpty: Bool,
        onClear: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(accent)
                .frame(width: 32, height: 32)
                .background(accent.opacity(0.15), in: RoundedRectangle(cornerRadius: 9, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                Text(subtitle)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.55))
            }

            Spacer()

            Button("Clear", action: onClear)
                .font(.caption.weight(.bold))
                .foregroundStyle(isEmpty ? .white.opacity(0.28) : Color(red: 1.0, green: 0.38, blue: 0.42))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    isEmpty
                        ? Color.white.opacity(0.05)
                        : Color(red: 1.0, green: 0.25, blue: 0.31).opacity(0.15),
                    in: Capsule()
                )
                .buttonStyle(.plain)
                .disabled(isEmpty)
        }
        .padding(14)
    }

    private func refreshCacheCounts() async {
        cachedSizeEntries = await libraryStore.cachedFileSizeEntryCount()
        cachedPlacesEntries = await libraryStore.cachedPlacesEntryCount()
    }
}
