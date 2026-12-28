import SwiftUI

/// Visual behavioral state of the native OLED Robo-Sweeper mascot (**SweepBot**).
enum SweepBotMood: Equatable, Sendable {
    /// Active vacuuming/compressing with spiraling micro-tile particles and focused blinking eyes.
    case sweeping
    /// Bouncy celebration hop with happy `^ ^` eyes and radial neon confetti/starlight burst.
    case celebrating
    /// Compact hovering avatar with blinking eyes and subtle energy sparkles for active batch headers.
    case miniActive
}

/// Pure-SwiftUI 120Hz animated OLED Robo-Sweeper mascot built strictly with `TimelineView` + `Canvas`
/// (zero third-party libraries, zero per-frame view-tree churn, respects `accessibilityReduceMotion`).
@MainActor
struct SweepBotView: View {
    let mood: SweepBotMood
    var size: CGFloat = 180

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var animationStartDate: Date = Date()

    var body: some View {
        TimelineView(.animation(minimumInterval: nil, paused: reduceMotion)) { timeline in
            let elapsed = reduceMotion
                ? (mood == .celebrating ? 0.65 : 0.0)
                : max(0, timeline.date.timeIntervalSince(animationStartDate))
            let currentMood = mood
            let isReduced = reduceMotion

            Canvas { context, canvasSize in
                Self.drawScene(
                    in: &context,
                    size: canvasSize,
                    mood: currentMood,
                    elapsed: elapsed,
                    reducedMotion: isReduced
                )
            }
            .frame(width: size, height: size)
        }
        .onAppear {
            animationStartDate = Date()
        }
        .onChange(of: mood) { _, _ in
            animationStartDate = Date()
        }
        .accessibilityHidden(true)
    }

    // MARK: - 120fps Canvas Renderer

    private nonisolated static func drawScene(
        in context: inout GraphicsContext,
        size: CGSize,
        mood: SweepBotMood,
        elapsed: TimeInterval,
        reducedMotion: Bool
    ) {
        let minSide = min(size.width, size.height)
        let center = CGPoint(x: size.width * 0.5, y: size.height * 0.52)

        // Vertical hover / celebratory hop motion
        let bobOffset: CGFloat
        let hopScale: CGFloat
        if reducedMotion {
            bobOffset = 0
            hopScale = 1.0
        } else {
            switch mood {
            case .sweeping:
                bobOffset = CGFloat(sin(elapsed * 3.8)) * (minSide * 0.032)
                hopScale = 1.0 + CGFloat(sin(elapsed * 7.6)) * 0.015
            case .miniActive:
                bobOffset = CGFloat(sin(elapsed * 3.4)) * (minSide * 0.04)
                hopScale = 1.0
            case .celebrating:
                let bouncePhase = min(elapsed, 1.4)
                let decay = exp(-bouncePhase * 2.6)
                let jump = abs(sin(bouncePhase * .pi * 2.4)) * decay
                let gentleIdle = sin(elapsed * 2.8) * 0.018
                bobOffset = -CGFloat(jump) * (minSide * 0.11) + CGFloat(gentleIdle) * minSide
                hopScale = 1.0 + CGFloat(jump) * 0.07
            }
        }

        let botCenter = CGPoint(x: center.x, y: center.y + bobOffset)
        let accentPrimary = (mood == .celebrating)
            ? Color(red: 0.20, green: 0.92, blue: 0.58)
            : Color(red: 0.24, green: 0.88, blue: 1.0)
        let accentSecondary = (mood == .celebrating)
            ? Color(red: 0.26, green: 0.86, blue: 1.0)
            : Color(red: 0.32, green: 0.48, blue: 1.0)

        // 1. Soft OLED ambient halo
        let haloRadius = minSide * (mood == .miniActive ? 0.48 : 0.44)
        let haloRect = CGRect(
            x: botCenter.x - haloRadius,
            y: botCenter.y - haloRadius,
            width: haloRadius * 2,
            height: haloRadius * 2
        )
        context.fill(
            Path(ellipseIn: haloRect),
            with: .radialGradient(
                Gradient(colors: [
                    accentPrimary.opacity(mood == .miniActive ? 0.28 : 0.24),
                    accentSecondary.opacity(0.08),
                    .clear
                ]),
                center: botCenter,
                startRadius: minSide * 0.06,
                endRadius: haloRadius
            )
        )

        // 2. Rotating segmented energy ring
        drawEnergyRing(
            in: &context,
            center: botCenter,
            radius: minSide * (mood == .miniActive ? 0.41 : 0.34),
            lineWidth: max(1.5, minSide * 0.016),
            mood: mood,
            elapsed: reducedMotion ? 0 : elapsed,
            primaryColor: accentPrimary,
            secondaryColor: accentSecondary
        )

        // 3. Particle systems (behind/around bot)
        if !reducedMotion {
            switch mood {
            case .sweeping:
                drawVacuumParticles(in: &context, center: botCenter, minSide: minSide, elapsed: elapsed)
            case .miniActive:
                drawMiniSparkles(in: &context, center: botCenter, minSide: minSide, elapsed: elapsed)
            case .celebrating:
                drawCelebrationConfetti(in: &context, center: center, minSide: minSide, elapsed: elapsed)
            }
        } else if mood == .celebrating {
            drawStaticCelebrationStars(in: &context, center: center, minSide: minSide)
        }

        // 4. Thruster glow underneath chassis
        let podRadius = minSide * (mood == .miniActive ? 0.28 : 0.215) * hopScale
        let thrusterCenter = CGPoint(x: botCenter.x, y: botCenter.y + podRadius * 1.12)
        let flamePulse: CGFloat = reducedMotion ? 1.0 : (0.86 + 0.18 * CGFloat(sin(elapsed * 14.0)))
        let thrusterW = podRadius * 0.72 * flamePulse
        let thrusterH = podRadius * 0.34 * flamePulse
        let thrusterRect = CGRect(
            x: thrusterCenter.x - thrusterW * 0.5,
            y: thrusterCenter.y - thrusterH * 0.3,
            width: thrusterW,
            height: thrusterH
        )
        context.fill(
            Path(ellipseIn: thrusterRect),
            with: .radialGradient(
                Gradient(colors: [
                    accentPrimary.opacity(0.85),
                    accentSecondary.opacity(0.32),
                    .clear
                ]),
                center: thrusterCenter,
                startRadius: 1,
                endRadius: max(thrusterW, thrusterH) * 0.65
            )
        )

        // 5. Antenna + glowing cyan/emerald beacon orb
        let stemBottom = CGPoint(x: botCenter.x, y: botCenter.y - podRadius * 0.88)
        let stemTop = CGPoint(x: botCenter.x, y: botCenter.y - podRadius * 1.24)
        var stemPath = Path()
        stemPath.move(to: stemBottom)
        stemPath.addLine(to: stemTop)
        context.stroke(
            stemPath,
            with: .color(Color(red: 0.55, green: 0.62, blue: 0.72)),
            style: StrokeStyle(lineWidth: max(1.8, podRadius * 0.11), lineCap: .round)
        )

        let orbRadius = podRadius * 0.16
        let orbRect = CGRect(
            x: stemTop.x - orbRadius,
            y: stemTop.y - orbRadius,
            width: orbRadius * 2,
            height: orbRadius * 2
        )
        context.fill(Path(ellipseIn: orbRect), with: .color(accentPrimary))
        let orbGlowRect = orbRect.insetBy(dx: -orbRadius * 0.8, dy: -orbRadius * 0.8)
        context.fill(
            Path(ellipseIn: orbGlowRect),
            with: .radialGradient(
                Gradient(colors: [accentPrimary.opacity(0.6), .clear]),
                center: stemTop,
                startRadius: orbRadius * 0.4,
                endRadius: orbRadius * 1.8
            )
        )

        // 6. Side mini ear pods (metallic accents)
        let earW = podRadius * 0.22
        let earH = podRadius * 0.56
        let leftEar = RoundedRectangle(cornerRadius: earW * 0.5)
            .path(in: CGRect(x: botCenter.x - podRadius * 1.14, y: botCenter.y - earH * 0.5, width: earW, height: earH))
        let rightEar = RoundedRectangle(cornerRadius: earW * 0.5)
            .path(in: CGRect(x: botCenter.x + podRadius * 1.14 - earW, y: botCenter.y - earH * 0.5, width: earW, height: earH))
        let earFill = GraphicsContext.Shading.linearGradient(
            Gradient(colors: [
                Color(red: 0.28, green: 0.32, blue: 0.40),
                Color(red: 0.14, green: 0.16, blue: 0.22)
            ]),
            startPoint: CGPoint(x: botCenter.x, y: botCenter.y - earH * 0.5),
            endPoint: CGPoint(x: botCenter.x, y: botCenter.y + earH * 0.5)
        )
        context.fill(leftEar, with: earFill)
        context.fill(rightEar, with: earFill)

        // 7. Glossy dark-metallic rounded robot chassis pod
        let podWidth = podRadius * 2.12
        let podHeight = podRadius * 1.82
        let podRect = CGRect(
            x: botCenter.x - podWidth * 0.5,
            y: botCenter.y - podHeight * 0.5,
            width: podWidth,
            height: podHeight
        )
        let podPath = RoundedRectangle(cornerRadius: podHeight * 0.42, style: .continuous).path(in: podRect)
        context.fill(
            podPath,
            with: .linearGradient(
                Gradient(colors: [
                    Color(red: 0.26, green: 0.30, blue: 0.38),
                    Color(red: 0.12, green: 0.14, blue: 0.20),
                    Color(red: 0.06, green: 0.08, blue: 0.12)
                ]),
                startPoint: CGPoint(x: podRect.midX, y: podRect.minY),
                endPoint: CGPoint(x: podRect.midX, y: podRect.maxY)
            )
        )
        // Specular top sheen
        let sheenRect = CGRect(
            x: podRect.minX + podWidth * 0.16,
            y: podRect.minY + podHeight * 0.06,
            width: podWidth * 0.68,
            height: podHeight * 0.22
        )
        context.fill(
            Path(ellipseIn: sheenRect),
            with: .linearGradient(
                Gradient(colors: [Color.white.opacity(0.24), Color.white.opacity(0.0)]),
                startPoint: CGPoint(x: sheenRect.midX, y: sheenRect.minY),
                endPoint: CGPoint(x: sheenRect.midX, y: sheenRect.maxY)
            )
        )
        // Neon rim stroke
        context.stroke(
            podPath,
            with: .linearGradient(
                Gradient(colors: [accentPrimary.opacity(0.75), Color.white.opacity(0.18), accentSecondary.opacity(0.55)]),
                startPoint: CGPoint(x: podRect.minX, y: podRect.minY),
                endPoint: CGPoint(x: podRect.maxX, y: podRect.maxY)
            ),
            lineWidth: max(1.2, podRadius * 0.06)
        )

        // 8. Pure black OLED face visor inset
        let visorRect = podRect.insetBy(dx: podWidth * 0.12, dy: podHeight * 0.18)
        let visorPath = RoundedRectangle(cornerRadius: visorRect.height * 0.42, style: .continuous).path(in: visorRect)
        context.fill(visorPath, with: .color(Color(red: 0.02, green: 0.03, blue: 0.05)))
        context.stroke(visorPath, with: .color(Color.white.opacity(0.10)), lineWidth: max(0.8, podRadius * 0.03))

        // 9. Expressive Eyes
        drawEyes(
            in: &context,
            visorRect: visorRect,
            mood: mood,
            elapsed: elapsed,
            reducedMotion: reducedMotion,
            eyeColor: accentPrimary
        )
    }

    private nonisolated static func drawEnergyRing(
        in context: inout GraphicsContext,
        center: CGPoint,
        radius: CGFloat,
        lineWidth: CGFloat,
        mood: SweepBotMood,
        elapsed: TimeInterval,
        primaryColor: Color,
        secondaryColor: Color
    ) {
        let baseAngle = elapsed * (mood == .sweeping ? 2.4 : 1.1)
        let segmentCount = 3
        let span = Double.pi * 0.46

        for i in 0..<segmentCount {
            let start = baseAngle + (Double(i) * (Double.pi * 2.0 / Double(segmentCount)))
            let end = start + span
            var arc = Path()
            arc.addArc(
                center: center,
                radius: radius,
                startAngle: .radians(start),
                endAngle: .radians(end),
                clockwise: false
            )
            let color = (i % 2 == 0) ? primaryColor.opacity(0.45) : secondaryColor.opacity(0.32)
            context.stroke(
                arc,
                with: .color(color),
                style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
            )
        }
    }

    private nonisolated static func drawEyes(
        in context: inout GraphicsContext,
        visorRect: CGRect,
        mood: SweepBotMood,
        elapsed: TimeInterval,
        reducedMotion: Bool,
        eyeColor: Color
    ) {
        let eyeSpacing = visorRect.width * 0.24
        let glanceX: CGFloat = (reducedMotion || mood == .celebrating)
            ? 0
            : CGFloat(sin(elapsed * 1.4)) * (visorRect.width * 0.035)
        let leftCenter = CGPoint(x: visorRect.midX - eyeSpacing + glanceX, y: visorRect.midY)
        let rightCenter = CGPoint(x: visorRect.midX + eyeSpacing + glanceX, y: visorRect.midY)

        if mood == .celebrating {
            // Happy `^ ^` upward celebration arcs
            let arcRadius = visorRect.height * 0.22
            let strokeWidth = max(2.2, visorRect.height * 0.13)
            for eyeCenter in [leftCenter, rightCenter] {
                var arc = Path()
                arc.addArc(
                    center: CGPoint(x: eyeCenter.x, y: eyeCenter.y + arcRadius * 0.35),
                    radius: arcRadius,
                    startAngle: .degrees(205),
                    endAngle: .degrees(335),
                    clockwise: false
                )
                context.stroke(
                    arc,
                    with: .color(eyeColor),
                    style: StrokeStyle(lineWidth: strokeWidth, lineCap: .round)
                )
            }
            // Subtle joyful cheek glow dots
            let cheekR = visorRect.height * 0.08
            let cheekY = visorRect.midY + visorRect.height * 0.21
            for dx in [-visorRect.width * 0.33, visorRect.width * 0.33] {
                let cRect = CGRect(x: visorRect.midX + dx - cheekR, y: cheekY - cheekR * 0.65, width: cheekR * 2, height: cheekR * 1.3)
                context.fill(Path(ellipseIn: cRect), with: .color(Color(red: 0.26, green: 0.86, blue: 1.0).opacity(0.38)))
            }
            return
        }

        // Natural blink cycle every 3.4 seconds (brief 130ms close/open)
        let blinkCycle = elapsed.truncatingRemainder(dividingBy: 3.4)
        let blinkScaleY: CGFloat
        if !reducedMotion && blinkCycle > 3.24 {
            let t = (blinkCycle - 3.24) / 0.16
            blinkScaleY = max(0.14, abs(CGFloat(cos(t * .pi))))
        } else {
            blinkScaleY = 1.0
        }

        let eyeW = visorRect.width * 0.18
        let eyeH = visorRect.height * 0.44 * blinkScaleY
        let tiltDeg: Double = (mood == .sweeping) ? 9.0 : 0.0

        for (index, eyeCenter) in [leftCenter, rightCenter].enumerated() {
            var eyeCtx = context
            eyeCtx.translateBy(x: eyeCenter.x, y: eyeCenter.y)
            if tiltDeg > 0 {
                // Slight focused inward tilt while vacuuming
                let angle = (index == 0) ? Angle.degrees(tiltDeg) : Angle.degrees(-tiltDeg)
                eyeCtx.rotate(by: angle)
            }

            let rect = CGRect(x: -eyeW * 0.5, y: -eyeH * 0.5, width: eyeW, height: eyeH)
            let pill = RoundedRectangle(cornerRadius: eyeW * 0.5).path(in: rect)

            // Soft eye glow
            let glowRect = rect.insetBy(dx: -eyeW * 0.4, dy: -eyeW * 0.35)
            eyeCtx.fill(
                Path(ellipseIn: glowRect),
                with: .radialGradient(
                    Gradient(colors: [eyeColor.opacity(0.42), .clear]),
                    center: .zero,
                    startRadius: 1,
                    endRadius: max(glowRect.width, glowRect.height) * 0.6
                )
            )
            eyeCtx.fill(pill, with: .color(eyeColor))

            // Tiny white eye sparkle dot when open
            if blinkScaleY > 0.55 {
                let glintR = eyeW * 0.18
                let glintRect = CGRect(x: -eyeW * 0.18, y: -eyeH * 0.28, width: glintR * 2, height: glintR * 2)
                eyeCtx.fill(Path(ellipseIn: glintRect), with: .color(.white.opacity(0.85)))
            }
        }
    }

    /// Spiraling colorful photo/video/RAW micro-tiles pulled into SweepBot's vortex core and dissolving into cyan sparkles.
    private nonisolated static func drawVacuumParticles(
        in context: inout GraphicsContext,
        center: CGPoint,
        minSide: CGFloat,
        elapsed: TimeInterval
    ) {
        let tileColors: [Color] = [
            Color(red: 0.34, green: 0.72, blue: 1.0), // Photo blue
            Color(red: 0.68, green: 0.44, blue: 1.0), // Video purple
            Color(red: 1.0, green: 0.72, blue: 0.24),  // ProRAW gold
            Color(red: 1.0, green: 0.42, blue: 0.48),  // Trash coral
            Color(red: 0.22, green: 0.90, blue: 0.72)  // Mint sparkle
        ]

        let count = 18
        let cycleDuration = 1.65

        for i in 0..<count {
            let seed = Double(i)
            let phase = (elapsed / cycleDuration + seed / Double(count)).truncatingRemainder(dividingBy: 1.0)
            let eased = phase * phase // accelerates as it gets sucked into the vortex

            let baseAngle = seed * 2.399963 // golden angle distribution
            let swirlAngle = baseAngle + eased * 3.1
            let startRadius = minSide * (0.46 + 0.04 * sin(seed * 1.9))
            let endRadius = minSide * 0.12
            let radius = startRadius + (endRadius - startRadius) * eased

            let px = center.x + CGFloat(cos(swirlAngle)) * radius
            let py = center.y + CGFloat(sin(swirlAngle)) * radius
            let color = tileColors[i % tileColors.count]

            if phase < 0.80 {
                // Translucent media micro-tile spiraling inward
                let alpha = min(1.0, phase * 4.0) * (1.0 - max(0, (phase - 0.60) / 0.20))
                let tileScale = max(0.25, 1.0 - eased * 0.78)
                let w = minSide * 0.068 * tileScale
                let h = minSide * 0.052 * tileScale

                var tileCtx = context
                tileCtx.translateBy(x: px, y: py)
                tileCtx.rotate(by: .radians(swirlAngle + seed))
                let rect = CGRect(x: -w * 0.5, y: -h * 0.5, width: w, height: h)
                let path = RoundedRectangle(cornerRadius: max(1.5, w * 0.22)).path(in: rect)
                tileCtx.fill(path, with: .color(color.opacity(0.75 * alpha)))
                tileCtx.stroke(path, with: .color(Color.white.opacity(0.45 * alpha)), lineWidth: 0.8)
            } else {
                // Dissolving bright cyan/mint sparkle right near the vortex core
                let sparkT = (phase - 0.80) / 0.20
                let sparkAlpha = 1.0 - sparkT
                let sparkR = minSide * 0.018 * (0.7 + sparkT * 0.8)
                let sRect = CGRect(x: px - sparkR, y: py - sparkR, width: sparkR * 2, height: sparkR * 2)
                context.fill(
                    Path(ellipseIn: sRect),
                    with: .color(Color(red: 0.36, green: 0.96, blue: 1.0).opacity(0.95 * sparkAlpha))
                )
            }
        }
    }

    /// Subtle compact cyan sparkles for the miniature active Batch Runner SweepBot avatar.
    private nonisolated static func drawMiniSparkles(
        in context: inout GraphicsContext,
        center: CGPoint,
        minSide: CGFloat,
        elapsed: TimeInterval
    ) {
        let count = 6
        for i in 0..<count {
            let phase = (elapsed * 0.95 + Double(i) / Double(count)).truncatingRemainder(dividingBy: 1.0)
            let angle = Double(i) * (Double.pi * 2.0 / Double(count)) + elapsed * 1.4
            let radius = minSide * (0.47 - phase * 0.22)
            let alpha = sin(phase * .pi)
            let r = minSide * 0.035 * (0.6 + 0.4 * alpha)
            let px = center.x + CGFloat(cos(angle)) * radius
            let py = center.y + CGFloat(sin(angle)) * radius
            let rect = CGRect(x: px - r, y: py - r, width: r * 2, height: r * 2)
            context.fill(
                Path(ellipseIn: rect),
                with: .color(Color(red: 0.34, green: 0.92, blue: 1.0).opacity(0.85 * alpha))
            )
        }
    }

    /// Radial 120fps neon confetti & starlight physics burst for Victory / Celebration overlays.
    private nonisolated static func drawCelebrationConfetti(
        in context: inout GraphicsContext,
        center: CGPoint,
        minSide: CGFloat,
        elapsed: TimeInterval
    ) {
        let palette: [Color] = [
            Color(red: 0.20, green: 0.94, blue: 0.56), // Emerald
            Color(red: 0.28, green: 0.88, blue: 1.0),  // Neon Cyan
            Color(red: 1.0, green: 0.78, blue: 0.24),  // Gold
            Color(red: 0.72, green: 0.46, blue: 1.0),  // Violet
            Color(red: 1.0, green: 0.40, blue: 0.58)   // Rose
        ]

        let count = 34
        let burstCycle = 2.6
        let t = elapsed.truncatingRemainder(dividingBy: burstCycle)
        let normT = t / burstCycle

        for i in 0..<count {
            let seed = Double(i) + 1.0
            let angle = (seed * 2.399963) + sin(seed * 3.7) * 0.25
            let speed = (0.34 + 0.26 * abs(sin(seed * 7.13))) * Double(minSide)
            // Drag deceleration curve: quick burst outward then gentle float
            let radialDist = speed * (1.0 - exp(-t * 2.4))
            let gravity = 0.08 * Double(minSide) * t * t

            let px = center.x + CGFloat(cos(angle) * radialDist)
            let py = center.y + CGFloat(sin(angle) * radialDist + gravity - Double(minSide) * 0.06)

            let fadeIn = min(1.0, t / 0.08)
            let fadeOut = max(0.0, 1.0 - max(0.0, (normT - 0.55) / 0.45))
            let alpha = fadeIn * fadeOut
            guard alpha > 0.01 else { continue }

            let color = palette[i % palette.count]
            let isStar = (i % 3 == 0)

            var pCtx = context
            pCtx.translateBy(x: px, y: py)
            pCtx.rotate(by: .radians(seed + t * (i % 2 == 0 ? 4.2 : -3.6)))

            if isStar {
                let r = minSide * 0.022
                var star = Path()
                star.move(to: CGPoint(x: 0, y: -r))
                star.addQuadCurve(to: CGPoint(x: r, y: 0), control: .zero)
                star.addQuadCurve(to: CGPoint(x: 0, y: r), control: .zero)
                star.addQuadCurve(to: CGPoint(x: -r, y: 0), control: .zero)
                star.addQuadCurve(to: CGPoint(x: 0, y: -r), control: .zero)
                pCtx.fill(star, with: .color(color.opacity(0.95 * alpha)))
            } else {
                let w = minSide * 0.032
                let h = minSide * 0.015
                let rect = CGRect(x: -w * 0.5, y: -h * 0.5, width: w, height: h)
                pCtx.fill(
                    RoundedRectangle(cornerRadius: h * 0.4).path(in: rect),
                    with: .color(color.opacity(0.90 * alpha))
                )
            }
        }
    }

    private nonisolated static func drawStaticCelebrationStars(
        in context: inout GraphicsContext,
        center: CGPoint,
        minSide: CGFloat
    ) {
        let points: [(dx: CGFloat, dy: CGFloat, color: Color)] = [
            (-0.36, -0.28, Color(red: 0.20, green: 0.94, blue: 0.56)),
            (0.36, -0.26, Color(red: 0.28, green: 0.88, blue: 1.0)),
            (-0.40, 0.14, Color(red: 1.0, green: 0.78, blue: 0.24)),
            (0.39, 0.18, Color(red: 0.72, green: 0.46, blue: 1.0)),
            (0.0, -0.42, Color(red: 0.28, green: 0.88, blue: 1.0))
        ]
        let r = minSide * 0.024
        for p in points {
            let cx = center.x + p.dx * minSide
            let cy = center.y + p.dy * minSide
            var star = Path()
            star.move(to: CGPoint(x: cx, y: cy - r))
            star.addQuadCurve(to: CGPoint(x: cx + r, y: cy), control: CGPoint(x: cx, y: cy))
            star.addQuadCurve(to: CGPoint(x: cx, y: cy + r), control: CGPoint(x: cx, y: cy))
            star.addQuadCurve(to: CGPoint(x: cx - r, y: cy), control: CGPoint(x: cx, y: cy))
            star.addQuadCurve(to: CGPoint(x: cx, y: cy - r), control: CGPoint(x: cx, y: cy))
            context.fill(star, with: .color(p.color.opacity(0.85)))
        }
    }
}

// MARK: - Active Sweeping Overlay (Shown While Deleting in Trash Queue)

@MainActor
struct SweepBotActiveOverlay: View {
    let title: String
    let subtitle: String

    var body: some View {
        ZStack {
            Color.black.opacity(0.84)
                .background(.ultraThinMaterial)
                .ignoresSafeArea()

            VStack(spacing: 16) {
                SweepBotView(mood: .sweeping, size: 190)

                Text(title)
                    .font(.title3.weight(.bold))
                    .foregroundStyle(.white)

                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.62))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
            }
            .padding(24)
        }
    }
}

// MARK: - Victory Celebration Overlay (Rolling Numeric Reclaimed Counter + Haptics)

@MainActor
struct SweepBotVictoryOverlay: View {
    let bytesReclaimed: Int64
    let itemCount: Int
    let shrunkOriginalsCleared: Int
    let onDismiss: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var displayedBytes: Int64 = 0
    @State private var appeared = false

    private var headlineLabel: String {
        if displayedBytes > 0 {
            return "+\(ByteSizeFormatter.formatHero(displayedBytes)) Reclaimed!"
        }
        let noun = itemCount == 1 ? "Item" : "Items"
        return "\(itemCount.formatted()) \(noun) Cleaned!"
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.90)
                .background(.ultraThinMaterial)
                .ignoresSafeArea()
                .onTapGesture {
                    onDismiss()
                }

            VStack(spacing: 18) {
                SweepBotView(mood: .celebrating, size: 220)
                    .scaleEffect(appeared ? 1.0 : 0.72)
                    .opacity(appeared ? 1.0 : 0.0)

                VStack(spacing: 8) {
                    Text(headlineLabel)
                        .font(.system(size: 30, weight: .heavy, design: .rounded).monospacedDigit())
                        .foregroundStyle(
                            LinearGradient(
                                colors: [
                                    Color(red: 0.24, green: 0.96, blue: 0.62),
                                    Color(red: 0.34, green: 0.88, blue: 1.0)
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .contentTransition(.numericText())
                        .multilineTextAlignment(.center)

                    let noun = itemCount == 1 ? "item" : "items"
                    Text("\(itemCount.formatted()) \(noun) moved to iOS Recently Deleted")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.86))

                    if shrunkOriginalsCleared > 0 {
                        let origNoun = shrunkOriginalsCleared == 1 ? "shrunk original" : "shrunk originals"
                        Text("Includes \(shrunkOriginalsCleared) \(origNoun) (net savings already counted once in Storage Freed).")
                            .font(.caption)
                            .foregroundStyle(Color(red: 0.34, green: 0.88, blue: 1.0).opacity(0.86))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 12)
                    }

                    Text("Empty Recently Deleted in Apple Photos to free storage on disk immediately.")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.54))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 18)
                        .padding(.top, 2)
                }

                Button {
                    HapticsManager.shared.buttonTap()
                    onDismiss()
                } label: {
                    Text("Awesome")
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.black)
                        .frame(maxWidth: 240)
                        .padding(.vertical, 15)
                        .background(
                            LinearGradient(
                                colors: [
                                    Color(red: 0.24, green: 0.94, blue: 0.60),
                                    Color(red: 0.32, green: 0.86, blue: 1.0)
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            ),
                            in: Capsule()
                        )
                }
                .buttonStyle(.plain)
                .padding(.top, 6)
            }
            .padding(26)
        }
        .onAppear {
            HapticsManager.shared.celebrationSequence()
            withAnimation(.spring(response: 0.45, dampingFraction: 0.72)) {
                appeared = true
            }
            animateRollingCounter()
        }
    }

    private func animateRollingCounter() {
        guard bytesReclaimed > 0 else {
            displayedBytes = 0
            return
        }
        if reduceMotion {
            displayedBytes = bytesReclaimed
            return
        }

        Task { @MainActor in
            let steps = 14
            for step in 1...steps {
                let fraction = Double(step) / Double(steps)
                let eased = 1.0 - pow(1.0 - fraction, 3.0)
                withAnimation(.easeOut(duration: 0.055)) {
                    displayedBytes = Int64((Double(bytesReclaimed) * eased).rounded())
                }
                try? await Task.sleep(nanoseconds: 45_000_000)
            }
            withAnimation(.easeOut(duration: 0.08)) {
                displayedBytes = bytesReclaimed
            }
        }
    }
}
