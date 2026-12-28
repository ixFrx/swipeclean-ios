import Photos
import SwiftUI

/// Pre-rendered 3-card `ZStack` deck with 120Hz `interactiveSpring` drag physics,
/// directional Keep/Trash overlays, threshold haptics, and zero-flash card promotion.
struct SwipeCardDeckView: View {
    let visibleAssets: [PHAsset]
    let libraryStore: PhotoLibraryStore
    let isOverlayActive: Bool
    @Binding var programmaticDecision: SwipeDecision?
    let onCardSizeChange: (CGSize, CGFloat) -> Void
    let onCommitSwipe: (SwipeDecision) -> Void

    @Environment(\.displayScale) private var displayScale
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var dragOffset: CGSize = .zero
    @State private var isDragging: Bool = false
    @State private var isCommittingSwipe: Bool = false
    @State private var hasCrossedThreshold: Bool = false
    @State private var isActiveCardZoomed: Bool = false
    @State private var edgeShimmerDecision: SwipeDecision?
    @State private var edgeShimmerOpacity: Double = 0

    private let swipeThreshold: CGFloat = 108

    private var swipeProgress: CGFloat {
        min(1.0, abs(dragOffset.width) / swipeThreshold)
    }

    private var isVideoPaused: Bool {
        isOverlayActive || isDragging || isCommittingSwipe || scenePhase != .active
    }

    var body: some View {
        GeometryReader { geometry in
            let cardSize = CGSize(
                width: max(1, geometry.size.width),
                height: max(1, geometry.size.height)
            )

            ZStack {
                ForEach(Array(visibleAssets.enumerated().reversed()), id: \.element.localIdentifier) { index, asset in
                    let isTopCard = (index == 0)
                    let cardScale = scaleForCard(at: index)
                    let cardYOffset = yOffsetForCard(at: index)
                    let cardDimOpacity = dimOpacityForCard(at: index)

                    ZStack {
                        MediaCardView(
                            asset: asset,
                            cardSize: cardSize,
                            isActive: isTopCard,
                            isVideoPaused: isVideoPaused,
                            libraryStore: libraryStore,
                            isZoomed: isTopCard ? $isActiveCardZoomed : .constant(false)
                        )

                        if cardDimOpacity > 0.001 {
                            RoundedRectangle(cornerRadius: 20, style: .continuous)
                                .fill(Color.black.opacity(cardDimOpacity))
                                .allowsHitTesting(false)
                        }

                        if isTopCard {
                            directionalOverlay
                                .allowsHitTesting(false)
                        }
                    }
                    .frame(width: cardSize.width, height: cardSize.height)
                    .scaleEffect(cardScale)
                    .offset(
                        x: isTopCard ? dragOffset.width : 0,
                        y: isTopCard ? (dragOffset.height * 0.22) : cardYOffset
                    )
                    .rotationEffect(
                        isTopCard ? .degrees(Double(dragOffset.width) / 22.0) : .zero,
                        anchor: .bottom
                    )
                    .zIndex(Double(visibleAssets.count - index))
                    .allowsHitTesting(isTopCard && !isCommittingSwipe)
                    .gesture(
                        swipeDragGesture(containerWidth: cardSize.width),
                        including: (isTopCard && !isActiveCardZoomed && !isCommittingSwipe) ? .all : .none
                    )
                }

                // Subtle, lag-free GPU edge glow shimmer when a card commits to Trash or Keep
                if let shimmerDecision = edgeShimmerDecision, edgeShimmerOpacity > 0.001 {
                    swipeCommitEdgeGlow(for: shimmerDecision)
                        .opacity(edgeShimmerOpacity)
                        .allowsHitTesting(false)
                        .zIndex(99)
                }
            }
            .frame(width: cardSize.width, height: cardSize.height)
            .onAppear {
                onCardSizeChange(cardSize, displayScale)
            }
            .onChange(of: geometry.size) { _, newSize in
                onCardSizeChange(newSize, displayScale)
            }
            .onChange(of: displayScale) { _, newScale in
                onCardSizeChange(geometry.size, newScale)
            }
            .onChange(of: programmaticDecision) { _, decision in
                guard let decision else { return }
                programmaticDecision = nil
                triggerProgrammaticSwipe(decision, containerWidth: cardSize.width)
            }
            .onChange(of: visibleAssets.first?.localIdentifier) { _, _ in
                isActiveCardZoomed = false
            }
        }
    }

    // MARK: - Depth & Visual Transforms

    private func scaleForCard(at index: Int) -> CGFloat {
        switch index {
        case 0:
            return 1.0
        case 1:
            return 0.95 + (0.05 * swipeProgress)
        default:
            return 0.90 + (0.05 * swipeProgress)
        }
    }

    private func yOffsetForCard(at index: Int) -> CGFloat {
        switch index {
        case 0:
            return 0
        case 1:
            return 10 * (1.0 - swipeProgress)
        default:
            return 20 - (10 * swipeProgress)
        }
    }

    private func dimOpacityForCard(at index: Int) -> CGFloat {
        switch index {
        case 0:
            return 0
        case 1:
            return 0.34 * (1.0 - swipeProgress)
        default:
            return 0.65 - (0.31 * swipeProgress)
        }
    }

    // MARK: - Directional Swipe Overlay

    @ViewBuilder
    private var directionalOverlay: some View {
        let strength = Double(swipeProgress)
        let isTrash = dragOffset.width < 0
        let isKeep = dragOffset.width > 0

        ZStack {
            if isTrash && strength > 0.02 {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(red: 1.0, green: 0.23, blue: 0.29).opacity(0.32 * strength),
                                Color(red: 1.0, green: 0.23, blue: 0.29).opacity(0.08 * strength)
                            ],
                            startPoint: .trailing,
                            endPoint: .leading
                        )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .strokeBorder(
                                Color(red: 1.0, green: 0.27, blue: 0.33).opacity(0.85 * strength),
                                lineWidth: 2.5
                            )
                    )

                VStack {
                    HStack {
                        Spacer()
                        swipeStamp(
                            title: "TRASH",
                            systemImage: "trash.fill",
                            color: Color(red: 1.0, green: 0.27, blue: 0.33)
                        )
                        .rotationEffect(.degrees(10))
                        .opacity(min(1.0, strength * 1.25))
                        .scaleEffect(0.85 + 0.15 * strength)
                        .padding(.top, 26)
                        .padding(.trailing, 22)
                    }
                    Spacer()
                }
            } else if isKeep && strength > 0.02 {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(red: 0.18, green: 0.84, blue: 0.45).opacity(0.30 * strength),
                                Color(red: 0.18, green: 0.84, blue: 0.45).opacity(0.06 * strength)
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .strokeBorder(
                                Color(red: 0.20, green: 0.86, blue: 0.48).opacity(0.85 * strength),
                                lineWidth: 2.5
                            )
                    )

                VStack {
                    HStack {
                        swipeStamp(
                            title: "KEEP",
                            systemImage: "checkmark.circle.fill",
                            color: Color(red: 0.20, green: 0.86, blue: 0.48)
                        )
                        .rotationEffect(.degrees(-10))
                        .opacity(min(1.0, strength * 1.25))
                        .scaleEffect(0.85 + 0.15 * strength)
                        .padding(.top, 26)
                        .padding(.leading, 22)
                        Spacer()
                    }
                    Spacer()
                }
            }
        }
    }

    private func swipeStamp(title: String, systemImage: String, color: Color) -> some View {
        HStack(spacing: 7) {
            Image(systemName: systemImage)
                .font(.headline.weight(.bold))
            Text(title)
                .font(.headline.weight(.heavy))
                .tracking(1.2)
        }
        .foregroundStyle(color)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(color, lineWidth: 2)
        )
    }

    // MARK: - 120Hz Drag Physics & Programmatic Swipes

    private func swipeDragGesture(containerWidth: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .local)
            .onChanged { value in
                if !isDragging {
                    isDragging = true
                    HapticsManager.shared.prepareForSwipe()
                }

                dragOffset = value.translation

                let crossed = abs(value.translation.width) >= swipeThreshold
                if crossed && !hasCrossedThreshold {
                    hasCrossedThreshold = true
                    HapticsManager.shared.swipeThresholdCrossed()
                } else if !crossed && hasCrossedThreshold {
                    hasCrossedThreshold = false
                    HapticsManager.shared.swipeThresholdReleased()
                }
            }
            .onEnded { value in
                isDragging = false
                let translationX = value.translation.width
                let predictedX = value.predictedEndTranslation.width
                let velocityTriggered = abs(predictedX) > (swipeThreshold * 2.1) && abs(translationX) > 36

                if abs(translationX) >= swipeThreshold || velocityTriggered {
                    let decision: SwipeDecision = (translationX < 0 || (translationX == 0 && predictedX < 0))
                        ? .trash
                        : .keep
                    if !hasCrossedThreshold {
                        HapticsManager.shared.swipeThresholdCrossed()
                    }
                    completeSwipeAnimation(decision, containerWidth: containerWidth)
                } else {
                    hasCrossedThreshold = false
                    withAnimation(.interactiveSpring(response: 0.30, dampingFraction: 0.78, blendDuration: 0.1)) {
                        dragOffset = .zero
                    }
                }
            }
    }

    private func triggerProgrammaticSwipe(_ decision: SwipeDecision, containerWidth: CGFloat) {
        guard !isCommittingSwipe, !visibleAssets.isEmpty else { return }
        HapticsManager.shared.buttonTap()
        isActiveCardZoomed = false
        completeSwipeAnimation(decision, containerWidth: containerWidth)
    }

    private func swipeCommitEdgeGlow(for decision: SwipeDecision) -> some View {
        let isTrash = (decision == .trash)
        let primary = isTrash
            ? Color(red: 1.0, green: 0.28, blue: 0.34)
            : Color(red: 0.20, green: 0.90, blue: 0.54)
        let secondary = isTrash
            ? Color(red: 1.0, green: 0.58, blue: 0.22)
            : Color(red: 0.28, green: 0.86, blue: 1.0)

        return RoundedRectangle(cornerRadius: 20, style: .continuous)
            .strokeBorder(
                LinearGradient(
                    colors: [primary.opacity(0.9), secondary.opacity(0.45), .clear],
                    startPoint: isTrash ? .leading : .trailing,
                    endPoint: isTrash ? .trailing : .leading
                ),
                lineWidth: 3.5
            )
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [primary.opacity(0.24), .clear],
                            startPoint: isTrash ? .leading : .trailing,
                            endPoint: .center
                        )
                    )
            )
    }

    private func triggerCommitEdgeShimmer(_ decision: SwipeDecision) {
        HapticsManager.shared.swipeCommitted(decision)
        guard !reduceMotion else { return }
        edgeShimmerDecision = decision
        edgeShimmerOpacity = 1.0
        withAnimation(.easeOut(duration: 0.26)) {
            edgeShimmerOpacity = 0.0
        }
    }

    private func completeSwipeAnimation(_ decision: SwipeDecision, containerWidth: CGFloat) {
        guard !isCommittingSwipe, let swipingAssetID = visibleAssets.first?.localIdentifier else {
            return
        }
        isCommittingSwipe = true
        hasCrossedThreshold = false
        triggerCommitEdgeShimmer(decision)

        let exitDirection: CGFloat = (decision == .trash) ? -1 : 1
        let targetX = exitDirection * max(containerWidth * 1.45, 520)

        withAnimation(.easeOut(duration: 0.21)) {
            dragOffset = CGSize(width: targetX, height: dragOffset.height * 0.4)
        }

        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 215_000_000)
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                dragOffset = .zero
                if visibleAssets.first?.localIdentifier == swipingAssetID {
                    onCommitSwipe(decision)
                }
                isCommittingSwipe = false
            }
        }
    }
}
