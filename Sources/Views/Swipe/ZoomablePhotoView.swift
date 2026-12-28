import Photos
import SwiftUI

/// Renders a still photo at full clarity (`.aspectRatio(contentMode: .fit)`) on pure black OLED
/// with smooth pinch-to-zoom (`MagnifyGesture`), double-tap zoom, and zoomed panning that never
/// interferes with the parent card deck's 120Hz swipe gesture at 1x scale.
struct ZoomablePhotoView: View {
    let asset: PHAsset
    let baseImage: UIImage?
    let containerSize: CGSize
    let isActive: Bool
    @Binding var isZoomed: Bool

    @State private var scale: CGFloat = 1.0
    @State private var committedScale: CGFloat = 1.0
    @State private var panOffset: CGSize = .zero
    @State private var committedPanOffset: CGSize = .zero
    @State private var highResImage: UIImage?
    @State private var highResRequestID: PHImageRequestID = PHInvalidImageRequestID

    private let minScale: CGFloat = 1.0
    private let maxScale: CGFloat = 4.0
    private let doubleTapScale: CGFloat = 2.5

    private var displayedImage: UIImage? {
        highResImage ?? baseImage
    }

    var body: some View {
        ZStack {
            Color.black

            if let image = displayedImage {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: containerSize.width, maxHeight: containerSize.height)
                    .scaleEffect(scale)
                    .offset(panOffset)
                    .contentShape(Rectangle())
                    .gesture(panGesture, including: isZoomed ? .all : .none)
                    .simultaneousGesture(magnifyGesture, including: isActive ? .all : .none)
                    .onTapGesture(count: 2) {
                        guard isActive else { return }
                        toggleDoubleTapZoom()
                    }
            }
        }
        .frame(width: containerSize.width, height: containerSize.height)
        .clipped()
        .onChange(of: asset.localIdentifier) { _, _ in
            resetZoomState()
            cancelHighResRequest()
            highResImage = nil
        }
        .onChange(of: isActive) { _, active in
            if !active {
                resetZoomState()
            }
        }
        .onChange(of: isZoomed) { _, zoomed in
            if !zoomed && scale > 1.01 {
                resetZoomState()
            }
        }
        .onDisappear {
            cancelHighResRequest()
        }
    }

    // MARK: - Gestures

    private var magnifyGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                let proposed = committedScale * value.magnification
                let clamped = min(max(proposed, minScale), maxScale)
                scale = clamped
                panOffset = clampedPanOffset(committedPanOffset, for: clamped)
                updateZoomBinding(for: clamped)

                if clamped > 1.5 {
                    requestHighResUpgradeIfNeeded()
                }
            }
            .onEnded { value in
                let proposed = committedScale * value.magnification
                if proposed <= 1.05 {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                        scale = 1.0
                        committedScale = 1.0
                        panOffset = .zero
                        committedPanOffset = .zero
                    }
                    updateZoomBinding(for: 1.0)
                } else {
                    let finalScale = min(proposed, maxScale)
                    let clampedPan = clampedPanOffset(panOffset, for: finalScale)
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                        scale = finalScale
                        committedScale = finalScale
                        panOffset = clampedPan
                        committedPanOffset = clampedPan
                    }
                    updateZoomBinding(for: finalScale)
                }
            }
    }

    private var panGesture: some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { value in
                let candidate = CGSize(
                    width: committedPanOffset.width + value.translation.width,
                    height: committedPanOffset.height + value.translation.height
                )
                panOffset = clampedPanOffset(candidate, for: scale)
            }
            .onEnded { _ in
                committedPanOffset = panOffset
            }
    }

    // MARK: - Helpers

    private func toggleDoubleTapZoom() {
        if scale > 1.05 {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                scale = 1.0
                committedScale = 1.0
                panOffset = .zero
                committedPanOffset = .zero
            }
            updateZoomBinding(for: 1.0)
        } else {
            requestHighResUpgradeIfNeeded()
            withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) {
                scale = doubleTapScale
                committedScale = doubleTapScale
                panOffset = .zero
                committedPanOffset = .zero
            }
            updateZoomBinding(for: doubleTapScale)
        }
    }

    private func updateZoomBinding(for newScale: CGFloat) {
        let zoomed = newScale > 1.02
        if isZoomed != zoomed {
            isZoomed = zoomed
        }
    }

    private func resetZoomState() {
        scale = 1.0
        committedScale = 1.0
        panOffset = .zero
        committedPanOffset = .zero
        if isZoomed {
            isZoomed = false
        }
    }

    private func clampedPanOffset(_ offset: CGSize, for currentScale: CGFloat) -> CGSize {
        guard currentScale > 1.0 else { return .zero }
        let maxX = max(0, (containerSize.width * (currentScale - 1.0)) / 2.0)
        let maxY = max(0, (containerSize.height * (currentScale - 1.0)) / 2.0)
        return CGSize(
            width: min(max(offset.width, -maxX), maxX),
            height: min(max(offset.height, -maxY), maxY)
        )
    }

    private func requestHighResUpgradeIfNeeded() {
        guard highResImage == nil, highResRequestID == PHInvalidImageRequestID else { return }
        let requestedAssetID = asset.localIdentifier
        highResRequestID = MediaCacheManager.shared.requestZoomUpgradeImage(for: asset) { image in
            guard asset.localIdentifier == requestedAssetID else { return }
            if let image {
                highResImage = image
            }
            highResRequestID = PHInvalidImageRequestID
        }
    }

    private func cancelHighResRequest() {
        if highResRequestID != PHInvalidImageRequestID {
            MediaCacheManager.shared.cancelRequest(highResRequestID)
            highResRequestID = PHInvalidImageRequestID
        }
    }
}
