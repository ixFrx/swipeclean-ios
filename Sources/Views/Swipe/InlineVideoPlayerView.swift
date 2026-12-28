import AVFoundation
import AVKit
import Observation
import Photos
import SwiftUI

/// Hardware-accelerated `AVPlayerLayer` host view with `.resizeAspect` gravity and zero touch interception,
/// ensuring 120Hz swipe gestures pass straight through without AVPlayerViewController chrome interference.
private struct AspectFitPlayerLayerView: UIViewRepresentable {
    let player: AVPlayer?

    func makeUIView(context: Context) -> PlayerLayerUIView {
        let view = PlayerLayerUIView()
        view.backgroundColor = .clear
        view.playerLayer?.videoGravity = .resizeAspect
        view.playerLayer?.backgroundColor = UIColor.clear.cgColor
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: PlayerLayerUIView, context: Context) {
        if uiView.playerLayer?.player !== player {
            uiView.playerLayer?.player = player
        }
    }

    final class PlayerLayerUIView: UIView {
        override class var layerClass: AnyClass {
            AVPlayerLayer.self
        }

        var playerLayer: AVPlayerLayer? {
            layer as? AVPlayerLayer
        }
    }
}

/// Manages a single inline `AVPlayer` lifecycle for the active video card.
/// Guarantees immediate pause, observer cleanup, and item release on swipe or disappear.
@MainActor
@Observable
final class InlineVideoPlayerController {
    private(set) var player: AVPlayer?
    private(set) var isMuted: Bool = true
    private(set) var isReadyToDisplay: Bool = false
    private(set) var currentTime: Double = 0
    private(set) var duration: Double = 0
    private(set) var isDownloadingFromCloud: Bool = false
    private(set) var cloudProgress: Double = 0

    private var activeAssetID: String?
    private var videoRequestID: PHImageRequestID = PHInvalidImageRequestID
    private var timeObserverToken: Any?
    private var endObserver: NSObjectProtocol?
    private var isExternallyPaused: Bool = false

    var progressFraction: Double {
        guard duration > 0.05 else { return 0 }
        return min(max(currentTime / duration, 0), 1)
    }

    func activate(for asset: PHAsset, paused: Bool) {
        isExternallyPaused = paused

        if activeAssetID == asset.localIdentifier, let existingPlayer = player {
            if paused {
                existingPlayer.pause()
            } else {
                existingPlayer.play()
            }
            return
        }

        teardown()

        activeAssetID = asset.localIdentifier
        duration = max(asset.duration, 0)
        currentTime = 0
        isMuted = true
        isReadyToDisplay = false
        isDownloadingFromCloud = false
        cloudProgress = 0

        configureAudioSession(muted: true)

        let targetAssetID = asset.localIdentifier
        videoRequestID = MediaCacheManager.shared.requestVideoPlayerItem(
            for: asset,
            onCloudProgress: { [weak self] progress in
                guard let self, self.activeAssetID == targetAssetID else { return }
                self.isDownloadingFromCloud = progress < 1.0
                self.cloudProgress = progress
            },
            completion: { [weak self] playerItem, _ in
                guard let self, self.activeAssetID == targetAssetID else { return }
                self.videoRequestID = PHInvalidImageRequestID
                self.isDownloadingFromCloud = false
                self.cloudProgress = 1.0

                guard let playerItem else { return }
                self.attachPlayer(with: playerItem)
            }
        )
    }

    func setPaused(_ paused: Bool) {
        isExternallyPaused = paused
        guard let player else { return }
        if paused {
            player.pause()
        } else {
            player.play()
        }
    }

    func toggleMute() {
        isMuted.toggle()
        configureAudioSession(muted: isMuted)
        player?.isMuted = isMuted
        HapticsManager.shared.buttonTap()
    }

    func teardown() {
        if videoRequestID != PHInvalidImageRequestID {
            MediaCacheManager.shared.cancelRequest(videoRequestID)
            videoRequestID = PHInvalidImageRequestID
        }

        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }

        if let player {
            player.pause()
            if let token = timeObserverToken {
                player.removeTimeObserver(token)
                timeObserverToken = nil
            }
            player.replaceCurrentItem(with: nil)
        }

        player = nil
        activeAssetID = nil
        isReadyToDisplay = false
        isDownloadingFromCloud = false
        cloudProgress = 0
        currentTime = 0
    }

    // MARK: - Private Setup

    private func attachPlayer(with item: AVPlayerItem) {
        let newPlayer = AVPlayer(playerItem: item)
        newPlayer.isMuted = isMuted
        newPlayer.actionAtItemEnd = .none
        newPlayer.automaticallyWaitsToMinimizeStalling = true

        let interval = CMTime(seconds: 0.05, preferredTimescale: 600)
        timeObserverToken = newPlayer.addPeriodicTimeObserver(
            forInterval: interval,
            queue: .main
        ) { [weak self] time in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let seconds = time.seconds
                if seconds.isFinite && seconds >= 0 {
                    self.currentTime = seconds
                }
                if let itemDuration = self.player?.currentItem?.duration.seconds,
                   itemDuration.isFinite && itemDuration > 0
                {
                    self.duration = itemDuration
                }
                if self.player?.currentItem?.status == .readyToPlay {
                    self.isReadyToDisplay = true
                }
            }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let activePlayer = self.player, !self.isExternallyPaused else { return }
                activePlayer.seek(to: .zero) { _ in
                    Task { @MainActor [weak self] in
                        guard let self, !self.isExternallyPaused else { return }
                        self.player?.play()
                    }
                }
            }
        }

        self.player = newPlayer
        if !isExternallyPaused {
            newPlayer.play()
        }
    }

    private func configureAudioSession(muted: Bool) {
        let session = AVAudioSession.sharedInstance()
        do {
            if muted {
                // Keep background music uninterrupted while auto-playing muted videos.
                try session.setCategory(.ambient, mode: .default, options: [.mixWithOthers])
            } else {
                try session.setCategory(.playback, mode: .moviePlayback)
                try session.setActive(true)
            }
        } catch {
            // Non-fatal: continue playback with default audio routing.
        }
    }
}

/// Auto-playing muted inline video view layered cleanly over the preloaded poster image
/// with a tap-to-unmute control and smooth playback progress bar.
struct InlineVideoPlayerView: View {
    let asset: PHAsset
    let posterImage: UIImage?
    let containerSize: CGSize
    let isActive: Bool
    let isPaused: Bool
    let onCloudStateChange: (Bool, Double) -> Void

    @State private var controller = InlineVideoPlayerController()

    var body: some View {
        ZStack {
            // Video canvas layer (tap anywhere on the video frame to toggle mute)
            ZStack {
                Color.black

                // Keep the crystal-clear poster image underneath until video frames are rendering.
                if let posterImage {
                    Image(uiImage: posterImage)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: containerSize.width, maxHeight: containerSize.height)
                        .opacity(controller.isReadyToDisplay ? 0.0 : 1.0)
                }

                if isActive, let player = controller.player {
                    AspectFitPlayerLayerView(player: player)
                        .frame(width: containerSize.width, height: containerSize.height)
                        .opacity(controller.isReadyToDisplay ? 1.0 : 0.0)
                        .animation(.easeOut(duration: 0.14), value: controller.isReadyToDisplay)
                }
            }
            .frame(width: containerSize.width, height: containerSize.height)
            .contentShape(Rectangle())
            .onTapGesture {
                guard isActive else { return }
                controller.toggleMute()
            }

            // Playback controls overlay (top-right mute button + sleek progress bar)
            if isActive {
                VStack(spacing: 0) {
                    HStack {
                        Spacer()
                        Button {
                            controller.toggleMute()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: controller.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                    .font(.caption.weight(.semibold))
                                Text(controller.isMuted ? "Muted" : "Sound On")
                                    .font(.caption2.weight(.semibold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 7)
                            .background(.ultraThinMaterial, in: Capsule())
                            .overlay(
                                Capsule()
                                    .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.6)
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(controller.isMuted ? "Unmute video" : "Mute video")
                    }
                    .padding(.top, 12)
                    .padding(.trailing, 14)

                    Spacer()

                    // Thin inline video progress bar sitting neatly above the metadata pill
                    VStack(spacing: 4) {
                        GeometryReader { barGeo in
                            ZStack(alignment: .leading) {
                                Capsule()
                                    .fill(Color.white.opacity(0.22))
                                Capsule()
                                    .fill(Color.white.opacity(0.92))
                                    .frame(width: max(0, barGeo.size.width * controller.progressFraction))
                            }
                        }
                        .frame(height: 3)

                        HStack {
                            Text(AssetMetadataOverlay.formattedDuration(controller.currentTime))
                            Spacer()
                            Text(AssetMetadataOverlay.formattedDuration(controller.duration))
                        }
                        .font(.caption2.monospacedDigit().weight(.medium))
                        .foregroundStyle(.white.opacity(0.75))
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 78)
                    .allowsHitTesting(false)
                }
            }
        }
        .frame(width: containerSize.width, height: containerSize.height)
        .onAppear {
            syncPlaybackLifecycle()
        }
        .onChange(of: isActive) { _, _ in
            syncPlaybackLifecycle()
        }
        .onChange(of: isPaused) { _, paused in
            if isActive {
                controller.setPaused(paused)
            }
        }
        .onChange(of: asset.localIdentifier) { _, _ in
            syncPlaybackLifecycle()
        }
        .onChange(of: controller.isDownloadingFromCloud) { _, downloading in
            onCloudStateChange(downloading, controller.cloudProgress)
        }
        .onChange(of: controller.cloudProgress) { _, progress in
            onCloudStateChange(controller.isDownloadingFromCloud, progress)
        }
        .onDisappear {
            controller.teardown()
            onCloudStateChange(false, 0)
        }
    }

    private func syncPlaybackLifecycle() {
        if isActive {
            controller.activate(for: asset, paused: isPaused)
        } else {
            controller.teardown()
            onCloudStateChange(false, 0)
        }
    }
}
