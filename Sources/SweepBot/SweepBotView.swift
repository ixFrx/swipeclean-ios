import SwiftUI

/// Visual behavioral state of the native OLED Robo-Sweeper mascot (**SweepBot v2**).
enum SweepBotMood: Equatable, Sendable {
    /// Calm ready/idle hover with blinking cyan eyes.
    case idle
    /// Active vacuuming/compressing with spiraling colorful media shards and focused eyes.
    case sweeping
    /// Smart Thermal Cooldown state with icy-blue aura, spinning cooling fan blades, and calm squinting eyes.
    case coolingDown
    /// Bouncy celebration hop with happy `^ ^` eyes and radial 120fps neon confetti/starlight burst.
    case celebrating
    /// Compact hovering avatar with blinking eyes and mini cyan sparkles for active runner headers.
    case miniActive
}

/// Pure-SwiftUI 120Hz animated OLED Robo-Sweeper mascot (**SweepBot v2**) built strictly with
/// `TimelineView` + `Canvas` (zero third-party libraries, respects `accessibilityReduceMotion`).
@MainActor
struct SweepBotView: View {
    let mood: SweepBotMood
    var size: CGFloat = 180
    var isAnimationPaused: Bool = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var animationStartDate: Date = Date()

    private var shouldPauseTimeline: Bool {
        reduceMotion || isAnimationPaused || scenePhase != .active
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: nil, paused: shouldPauseTimeline)) { timeline in
            let elapsed = shouldPauseTimeline
                ? (mood == .celebrating ? 0.65 : 0.0)
                : max(0, timeline.date.timeIntervalSince(animationStartDate))
            let currentMood = mood
            let isStatic = shouldPauseTimeline

            Canvas { context, canvasSize in
                Self.drawScene(
                    in: &context,
                    size: canvasSize,
                    mood: currentMood,
                    elapsed: elapsed,
                    reducedMotion: isStatic
                )
            }
            .frame(width: size, height: size)
        }
        .onAppear { animationStartDate = Date() }
        .onChange(of: mood) { _, _ in animationStartDate = Date() }
        .accessibilityHidden(true)
    }

    // MARK: - Nonisolated 120fps Canvas Renderer (100% Swift 6 Safe)

    private nonisolated static func drawScene(
        in context: inout GraphicsContext,
        size: CGSize,
        mood: SweepBotMood,
        elapsed: TimeInterval,
        reducedMotion: Bool
    ) {
        let minSide = min(size.width, size.height)
        let center = CGPoint(x: size.width * 0.5, y: size.height * 0.52)

        let bobOffset: CGFloat
        let hopScale: CGFloat
        if reducedMotion {
            bobOffset = 0
            hopScale = 1.0
        } else {
            switch mood {
            case .idle:
                bobOffset = CGFloat(sin(elapsed * 2.2)) * (minSide * 0.024)
                hopScale = 1.0
            case .sweeping:
                bobOffset = CGFloat(sin(elapsed * 3.8)) * (minSide * 0.032)
                hopScale = 1.0 + CGFloat(sin(elapsed * 7.6)) * 0.015
            case .coolingDown:
                bobOffset = CGFloat(sin(elapsed * 1.8)) * (minSide * 0.020)
                hopScale = 1.0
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
        let accentPrimary: Color
        let accentSecondary: Color
        switch mood {
        case .celebrating:
            accentPrimary = Color(red: 0.20, green: 0.92, blue: 0.58)
            accentSecondary = Color(red: 0.26, green: 0.86, blue: 1.0)
        case .coolingDown:
            accentPrimary = Color(red: 0.42, green: 0.88, blue: 1.0)
            accentSecondary = Color(red: 0.16, green: 0.54, blue: 1.0)
        default:
            accentPrimary = Color(red: 0.24, green: 0.88, blue: 1.0)
            accentSecondary = Color(red: 0.32, green: 0.48, blue: 1.0)
        }

        // 1. Ambient OLED halo
        let haloRadius = minSide * (mood == .miniActive ? 0.48 : 0.44)
        let haloRect = CGRect(x: botCenter.x - haloRadius, y: botCenter.y - haloRadius, width: haloRadius * 2, height: haloRadius * 2)
        context.fill(
            Path(ellipseIn: haloRect),
            with: .radialGradient(
                Gradient(colors: [
                    accentPrimary.opacity(mood == .coolingDown ? 0.32 : (mood == .miniActive ? 0.28 : 0.24)),
                    accentSecondary.opacity(0.09),
                    .clear
                ]),
                center: botCenter,
                startRadius: minSide * 0.06,
                endRadius: haloRadius
            )
        )

        // 2. Rotating segmented energy ring or spinning cooling fan blades
        if mood == .coolingDown {
            drawCoolingFanBlades(
                in: &context,
                center: botCenter,
                radius: minSide * 0.38,
                elapsed: reducedMotion ? 0 : elapsed,
                iceColor: accentPrimary
            )
        } else {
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
        }

        // 3. Particle systems
        if !reducedMotion {
            switch mood {
            case .sweeping:
                drawVacuumParticles(in: &context, center: botCenter, minSide: minSide, elapsed: elapsed)
            case .coolingDown:
                drawFrostMistParticles(in: &context, center: botCenter, minSide: minSide, elapsed: elapsed)
            case .miniActive:
                drawMiniSparkles(in: &context, center: botCenter, minSide: minSide, elapsed: elapsed)
            case .celebrating:
                drawCelebrationConfetti(in: &context, center: center, minSide: minSide, elapsed: elapsed)
            case .idle:
                drawMiniSparkles(in: &context, center: botCenter, minSide: minSide * 0.92, elapsed: elapsed * 0.65)
            }
        } else if mood == .celebrating {
            drawStaticCelebrationStars(in: &context, center: center, minSide: minSide)
        }

        // 4. Thruster plasma glow
        let podRadius = minSide * (mood == .miniActive ? 0.28 : 0.215) * hopScale
        let thrusterCenter = CGPoint(x: botCenter.x, y: botCenter.y + podRadius * 1.12)
        let flamePulse: CGFloat = reducedMotion ? 1.0 : (0.86 + 0.18 * CGFloat(sin(elapsed * 14.0)))
        let thrusterW = podRadius * 0.72 * flamePulse
        let thrusterH = podRadius * 0.34 * flamePulse
        let thrusterRect = CGRect(x: thrusterCenter.x - thrusterW * 0.5, y: thrusterCenter.y - thrusterH * 0.3, width: thrusterW, height: thrusterH)
        context.fill(
            Path(ellipseIn: thrusterRect),
            with: .radialGradient(
                Gradient(colors: [accentPrimary.opacity(0.85), accentSecondary.opacity(0.32), .clear]),
                center: thrusterCenter,
                startRadius: 1,
                endRadius: max(thrusterW, thrusterH) * 0.65
            )
        )

        // 5. Antenna + glowing orb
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
        let orbRect = CGRect(x: stemTop.x - orbRadius, y: stemTop.y - orbRadius, width: orbRadius * 2, height: orbRadius * 2)
        context.fill(Path(ellipseIn: orbRect), with: .color(accentPrimary))

        // 6. Metallic ear pods
        let earW = podRadius * 0.22
        let earH = podRadius * 0.56
        let leftEar = RoundedRectangle(cornerRadius: earW * 0.5)
            .path(in: CGRect(x: botCenter.x - podRadius * 1.14, y: botCenter.y - earH * 0.5, width: earW, height: earH))
        let rightEar = RoundedRectangle(cornerRadius: earW * 0.5)
            .path(in: CGRect(x: botCenter.x + podRadius * 1.14 - earW, y: botCenter.y - earH * 0.5, width: earW, height: earH))
        let earFill = GraphicsContext.Shading.linearGradient(
            Gradient(colors: [Color(red: 0.28, green: 0.32, blue: 0.40), Color(red: 0.14, green: 0.16, blue: 0.22)]),
            startPoint: CGPoint(x: botCenter.x, y: botCenter.y - earH * 0.5),
            endPoint: CGPoint(x: botCenter.x, y: botCenter.y + earH * 0.5)
        )
        context.fill(leftEar, with: earFill)
        context.fill(rightEar, with: earFill)

        // 7. Glossy dark-metallic rounded robot chassis pod
        let podWidth = podRadius * 2.12
        let podHeight = podRadius * 1.82
        let podRect = CGRect(x: botCenter.x - podWidth * 0.5, y: botCenter.y - podHeight * 0.5, width: podWidth, height: podHeight)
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
        let sheenRect = CGRect(x: podRect.minX + podWidth * 0.16, y: podRect.minY + podHeight * 0.06, width: podWidth * 0.68, height: podHeight * 0.22)
        context.fill(
            Path(ellipseIn: sheenRect),
            with: .linearGradient(
                Gradient(colors: [Color.white.opacity(0.24), .clear]),
                startPoint: CGPoint(x: sheenRect.midX, y: sheenRect.minY),
                endPoint: CGPoint(x: sheenRect.midX, y: sheenRect.maxY)
            )
        )
        context.stroke(
            podPath,
            with: .linearGradient(
                Gradient(colors: [accentPrimary.opacity(0.75), Color.white.opacity(0.18), accentSecondary.opacity(0.55)]),
                startPoint: CGPoint(x: podRect.minX, y: podRect.minY),
                endPoint: CGPoint(x: podRect.maxX, y: podRect.maxY)
            ),
            lineWidth: max(1.2, podRadius * 0.06)
        )

        // 8. Pure black OLED visor
        let visorRect = podRect.insetBy(dx: podWidth * 0.12, dy: podHeight * 0.18)
        let visorPath = RoundedRectangle(cornerRadius: visorRect.height * 0.42, style: .continuous).path(in: visorRect)
        context.fill(visorPath, with: .color(Color(red: 0.02, green: 0.03, blue: 0.05)))
        context.stroke(visorPath, with: .color(Color.white.opacity(0.10)), lineWidth: max(0.8, podRadius * 0.03))

        // 9. Expressive Eyes
        drawEyes(in: &context, visorRect: visorRect, mood: mood, elapsed: elapsed, reducedMotion: reducedMotion, eyeColor: accentPrimary)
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
        let speed = (mood == .sweeping) ? 2.4 : (mood == .idle ? 0.65 : 1.1)
        let baseAngle = elapsed * speed
        let segmentCount = 3
        let span = Double.pi * 0.46

        for i in 0..<segmentCount {
            let start = baseAngle + (Double(i) * (Double.pi * 2.0 / Double(segmentCount)))
            var arc = Path()
            arc.addArc(center: center, radius: radius, startAngle: .radians(start), endAngle: .radians(start + span), clockwise: false)
            let color = (i % 2 == 0) ? primaryColor.opacity(0.45) : secondaryColor.opacity(0.32)
            context.stroke(arc, with: .color(color), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
        }
    }

    /// Spinning frosty cooling-fan blades drawn behind SweepBot during Thermal Cooldown Guard pauses.
    private nonisolated static func drawCoolingFanBlades(
        in context: inout GraphicsContext,
        center: CGPoint,
        radius: CGFloat,
        elapsed: TimeInterval,
        iceColor: Color
    ) {
        let bladeCount = 5
        let spin = elapsed * 4.5
        for i in 0..<bladeCount {
            let angle = spin + Double(i) * (Double.pi * 2.0 / Double(bladeCount))
            var fanCtx = context
            fanCtx.translateBy(x: center.x, y: center.y)
            fanCtx.rotate(by: .radians(angle))
            let bladeRect = CGRect(x: -radius * 0.16, y: -radius, width: radius * 0.32, height: radius * 0.68)
            let bladePath = Capsule().path(in: bladeRect)
            fanCtx.fill(bladePath, with: .color(iceColor.opacity(0.22)))
            fanCtx.stroke(bladePath, with: .color(iceColor.opacity(0.45)), lineWidth: 1.0)
        }
    }

    private nonisolated static func drawFrostMistParticles(
        in context: inout GraphicsContext,
        center: CGPoint,
        minSide: CGFloat,
        elapsed: TimeInterval
    ) {
        let count = 10
        for i in 0..<count {
            let seed = Double(i)
            let phase = (elapsed * 0.55 + seed / Double(count)).truncatingRemainder(dividingBy: 1.0)
            let angle = seed * 2.399963 + phase * 1.2
            let radius = minSide * (0.26 + phase * 0.22)
            let alpha = sin(phase * .pi) * 0.75
            let px = center.x + CGFloat(cos(angle)) * radius
            let py = center.y + CGFloat(sin(angle)) * radius
            let r = minSide * 0.022 * (1.0 - phase * 0.4)
            let rect = CGRect(x: px - r, y: py - r, width: r * 2, height: r * 2)
            context.fill(Path(ellipseIn: rect), with: .color(Color(red: 0.62, green: 0.94, blue: 1.0).opacity(alpha)))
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
        let glanceX: CGFloat = (reducedMotion || mood == .celebrating || mood == .coolingDown)
            ? 0
            : CGFloat(sin(elapsed * 1.4)) * (visorRect.width * 0.035)
        let leftCenter = CGPoint(x: visorRect.midX - eyeSpacing + glanceX, y: visorRect.midY)
        let rightCenter = CGPoint(x: visorRect.midX + eyeSpacing + glanceX, y: visorRect.midY)

        if mood == .celebrating {
            let arcRadius = visorRect.height * 0.22
            let strokeWidth = max(2.2, visorRect.height * 0.13)
            for eyeCenter in [leftCenter, rightCenter] {
                var arc = Path()
                arc.addArc(center: CGPoint(x: eyeCenter.x, y: eyeCenter.y + arcRadius * 0.35), radius: arcRadius, startAngle: .degrees(205), endAngle: .degrees(335), clockwise: false)
                context.stroke(arc, with: .color(eyeColor), style: StrokeStyle(lineWidth: strokeWidth, lineCap: .round))
            }
            let cheekR = visorRect.height * 0.08
            let cheekY = visorRect.midY + visorRect.height * 0.21
            for dx in [-visorRect.width * 0.33, visorRect.width * 0.33] {
                let cRect = CGRect(x: visorRect.midX + dx - cheekR, y: cheekY - cheekR * 0.65, width: cheekR * 2, height: cheekR * 1.3)
                context.fill(Path(ellipseIn: cRect), with: .color(Color(red: 0.26, green: 0.86, blue: 1.0).opacity(0.38)))
            }
            return
        }

        if mood == .coolingDown {
            // Calm relaxing half-closed horizontal icy-blue eyes
            let eyeW = visorRect.width * 0.24
            let eyeH = max(2.4, visorRect.height * 0.14)
            for eyeCenter in [leftCenter, rightCenter] {
                let rect = CGRect(x: eyeCenter.x - eyeW * 0.5, y: eyeCenter.y - eyeH * 0.5, width: eyeW, height: eyeH)
                context.fill(Capsule().path(in: rect), with: .color(eyeColor.opacity(0.92)))
            }
            return
        }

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
                eyeCtx.rotate(by: index == 0 ? .degrees(tiltDeg) : .degrees(-tiltDeg))
            }
            let rect = CGRect(x: -eyeW * 0.5, y: -eyeH * 0.5, width: eyeW, height: eyeH)
            let pill = RoundedRectangle(cornerRadius: eyeW * 0.5).path(in: rect)
            let glowRect = rect.insetBy(dx: -eyeW * 0.4, dy: -eyeW * 0.35)
            eyeCtx.fill(
                Path(ellipseIn: glowRect),
                with: .radialGradient(Gradient(colors: [eyeColor.opacity(0.42), .clear]), center: .zero, startRadius: 1, endRadius: max(glowRect.width, glowRect.height) * 0.6)
            )
            eyeCtx.fill(pill, with: .color(eyeColor))
            if blinkScaleY > 0.55 {
                let glintR = eyeW * 0.18
                let glintRect = CGRect(x: -eyeW * 0.18, y: -eyeH * 0.28, width: glintR * 2, height: glintR * 2)
                eyeCtx.fill(Path(ellipseIn: glintRect), with: .color(.white.opacity(0.85)))
            }
        }
    }

    private nonisolated static func drawVacuumParticles(
        in context: inout GraphicsContext,
        center: CGPoint,
        minSide: CGFloat,
        elapsed: TimeInterval
    ) {
        let tileColors: [Color] = [
            Color(red: 0.34, green: 0.72, blue: 1.0),
            Color(red: 0.68, green: 0.44, blue: 1.0),
            Color(red: 1.0, green: 0.72, blue: 0.24),
            Color(red: 1.0, green: 0.42, blue: 0.48),
            Color(red: 0.22, green: 0.90, blue: 0.72)
        ]
        let count = 18
        let cycleDuration = 1.65

        for i in 0..<count {
            let seed = Double(i)
            let phase = (elapsed / cycleDuration + seed / Double(count)).truncatingRemainder(dividingBy: 1.0)
            let eased = phase * phase
            let swirlAngle = seed * 2.399963 + eased * 3.1
            let startRadius = minSide * (0.46 + 0.04 * sin(seed * 1.9))
            let radius = startRadius + (minSide * 0.12 - startRadius) * eased
            let px = center.x + CGFloat(cos(swirlAngle)) * radius
            let py = center.y + CGFloat(sin(swirlAngle)) * radius
            let color = tileColors[i % tileColors.count]

            if phase < 0.80 {
                let alpha = min(1.0, phase * 4.0) * (1.0 - max(0, (phase - 0.60) / 0.20))
                let tileScale = max(0.25, 1.0 - eased * 0.78)
                let w = minSide * 0.068 * tileScale
                let h = minSide * 0.052 * tileScale
                var tileCtx = context
                tileCtx.translateBy(x: px, y: py)
                tileCtx.rotate(by: .radians(swirlAngle + seed))
                let path = RoundedRectangle(cornerRadius: max(1.5, w * 0.22)).path(in: CGRect(x: -w * 0.5, y: -h * 0.5, width: w, height: h))
                tileCtx.fill(path, with: .color(color.opacity(0.75 * alpha)))
                tileCtx.stroke(path, with: .color(Color.white.opacity(0.45 * alpha)), lineWidth: 0.8)
            } else {
                let sparkT = (phase - 0.80) / 0.20
                let sparkR = minSide * 0.018 * (0.7 + sparkT * 0.8)
                let sRect = CGRect(x: px - sparkR, y: py - sparkR, width: sparkR * 2, height: sparkR * 2)
                context.fill(Path(ellipseIn: sRect), with: .color(Color(red: 0.36, green: 0.96, blue: 1.0).opacity(0.95 * (1.0 - sparkT))))
            }
        }
    }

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
            context.fill(Path(ellipseIn: CGRect(x: px - r, y: py - r, width: r * 2, height: r * 2)), with: .color(Color(red: 0.34, green: 0.92, blue: 1.0).opacity(0.85 * alpha)))
        }
    }

    private nonisolated static func drawCelebrationConfetti(
        in context: inout GraphicsContext,
        center: CGPoint,
        minSide: CGFloat,
        elapsed: TimeInterval
    ) {
        let palette: [Color] = [
            Color(red: 0.20, green: 0.94, blue: 0.56),
            Color(red: 0.28, green: 0.88, blue: 1.0),
            Color(red: 1.0, green: 0.78, blue: 0.24),
            Color(red: 0.72, green: 0.46, blue: 1.0),
            Color(red: 1.0, green: 0.40, blue: 0.58)
        ]
        let count = 34
        let burstCycle = 2.6
        let t = elapsed.truncatingRemainder(dividingBy: burstCycle)
        let normT = t / burstCycle

        for i in 0..<count {
            let seed = Double(i) + 1.0
            let angle = (seed * 2.399963) + sin(seed * 3.7) * 0.25
            let speed = (0.34 + 0.26 * abs(sin(seed * 7.13))) * Double(minSide)
            let radialDist = speed * (1.0 - exp(-t * 2.4))
            let gravity = 0.08 * Double(minSide) * t * t
            let px = center.x + CGFloat(cos(angle) * radialDist)
            let py = center.y + CGFloat(sin(angle) * radialDist + gravity - Double(minSide) * 0.06)
            let alpha = min(1.0, t / 0.08) * max(0.0, 1.0 - max(0.0, (normT - 0.55) / 0.45))
            guard alpha > 0.01 else { continue }

            let color = palette[i % palette.count]
            var pCtx = context
            pCtx.translateBy(x: px, y: py)
            pCtx.rotate(by: .radians(seed + t * (i % 2 == 0 ? 4.2 : -3.6)))

            if i % 3 == 0 {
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
                pCtx.fill(RoundedRectangle(cornerRadius: h * 0.4).path(in: CGRect(x: -w * 0.5, y: -h * 0.5, width: w, height: h)), with: .color(color.opacity(0.90 * alpha)))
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
