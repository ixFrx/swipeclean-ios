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
    /// Dimmed, sleepy standby pose for paused batches (pair with `isAnimationPaused: true` for zero GPU work).
    case paused
}

/// Shared monotonic clock origin so every SweepBot's idle bob / blink / eye-tracking phase is continuous:
/// view re-creation, parent re-diffs, or mood changes never restart the motion from zero.
private let sweepBotClockEpoch: TimeInterval = Date.timeIntervalSinceReferenceDate

/// Pure-SwiftUI 120Hz animated OLED Robo-Sweeper mascot (**SweepBot v2**) built strictly with
/// `TimelineView(.animation)` + `Canvas`, flattened into a single Metal layer via `.drawingGroup()`.
///
/// - **Strict leaf view:** takes ONLY lightweight value inputs (`mood`, `size`, `isAnimationPaused`) — never a
///   store or engine — so live progress ticks elsewhere never invalidate or restart its animation state.
/// - **Zero-jump mood morphs:** every pose parameter (bob, ring speed, palette, eye shape, particle layers) is
///   interpolated from the previous mood over 0.45s using one continuous clock.
/// - **Zero blur / shadow passes** and no per-frame collection allocations inside `body`.
/// - Fully pauses (static pose, zero frames) on `accessibilityReduceMotion`, `isAnimationPaused`
///   (OLED Blackout / paused batch), or `scenePhase != .active`.
@MainActor
struct SweepBotView: View {
    let mood: SweepBotMood
    var size: CGFloat = 180
    var isAnimationPaused: Bool = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    @State private var fromMood: SweepBotMood?
    @State private var moodChangeClock: TimeInterval = Date.timeIntervalSinceReferenceDate - sweepBotClockEpoch
    @State private var ringAngleBase: Double = 0

    private var shouldPauseTimeline: Bool {
        reduceMotion || isAnimationPaused || scenePhase != .active
    }

    var body: some View {
        let paused = shouldPauseTimeline
        let currentMood = mood
        let previousMood = fromMood
        let changeClock = moodChangeClock
        let baseAngle = ringAngleBase

        TimelineView(.animation(minimumInterval: nil, paused: paused)) { timeline in
            let clock = timeline.date.timeIntervalSinceReferenceDate - sweepBotClockEpoch
            let frame = SweepBotRenderer.FrameInput(
                mood: currentMood,
                fromMood: previousMood,
                clock: clock,
                moodAge: max(0, clock - changeClock),
                ringAngleBase: baseAngle,
                animated: !paused
            )
            Canvas { context, canvasSize in
                SweepBotRenderer.drawScene(in: &context, size: canvasSize, frame: frame)
            }
        }
        .frame(width: size, height: size)
        .drawingGroup()
        .onAppear {
            fromMood = nil
            let now = Date.timeIntervalSinceReferenceDate - sweepBotClockEpoch
            moodChangeClock = now
            ringAngleBase = (now * SweepBotRenderer.ringAngularSpeed(for: mood))
                .truncatingRemainder(dividingBy: Double.pi * 2.0)
        }
        .onChange(of: mood) { oldMood, _ in
            let now = Date.timeIntervalSinceReferenceDate - sweepBotClockEpoch
            let ageAtSwitch = max(0, now - moodChangeClock)
            let continuousAngle = SweepBotRenderer.continuousRingAngle(
                baseAngle: ringAngleBase,
                fromMood: fromMood,
                toMood: oldMood,
                moodAge: ageAtSwitch
            )
            ringAngleBase = continuousAngle.truncatingRemainder(dividingBy: Double.pi * 2.0)
            fromMood = oldMood
            moodChangeClock = now
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Nonisolated 120fps Canvas Renderer (100% Swift 6 Safe, Value-Only Inputs)

private enum SweepBotRenderer {
    static let moodMorphDuration: TimeInterval = 0.45

    struct FrameInput: Sendable {
        let mood: SweepBotMood
        let fromMood: SweepBotMood?
        /// Continuous shared clock (seconds) driving all periodic motion.
        let clock: TimeInterval
        /// Seconds since the latest mood change (drives the celebration hop + morph progress).
        let moodAge: TimeInterval
        /// Continuous phase-locked ring angle at `moodChangeClock` so speed changes never snap or spin backwards.
        let ringAngleBase: Double
        let animated: Bool
    }

    /// Angular speed (rad/s) of the segmented orbital ring for each mood.
    static func ringAngularSpeed(for mood: SweepBotMood) -> Double {
        switch mood {
        case .idle: return 0.65
        case .sweeping: return 2.40
        case .coolingDown: return 0.65
        case .miniActive: return 1.10
        case .celebrating: return 1.10
        case .paused: return 0.30
        }
    }

    /// Closed-form C1-smooth integral of smoothstep-blended angular velocity `v(t)` over `moodAge`,
    /// guaranteeing zero jump and zero reverse-spin during mood transitions at any session uptime.
    static func continuousRingAngle(
        baseAngle: Double,
        fromMood: SweepBotMood?,
        toMood: SweepBotMood,
        moodAge: TimeInterval
    ) -> Double {
        let v1 = ringAngularSpeed(for: toMood)
        let tau = max(0, moodAge)
        guard let from = fromMood, from != toMood else {
            return baseAngle + v1 * tau
        }
        let v0 = ringAngularSpeed(for: from)
        let d = moodMorphDuration
        if tau <= d {
            let u = tau / d
            let u2 = u * u
            let integralSmoothstep = (u2 * u) - 0.5 * (u2 * u2)
            return baseAngle + (v0 * tau) + (v1 - v0) * d * integralSmoothstep
        } else {
            let morphDelta = 0.5 * (v0 + v1) * d
            return baseAngle + morphDelta + v1 * (tau - d)
        }
    }

    struct RGB: Sendable {
        var r: Double
        var g: Double
        var b: Double

        var color: Color { Color(red: r, green: g, blue: b) }

        static func lerp(_ a: RGB, _ b: RGB, _ t: Double) -> RGB {
            RGB(r: a.r + (b.r - a.r) * t, g: a.g + (b.g - a.g) * t, b: a.b + (b.b - a.b) * t)
        }
    }

    /// Every interpolatable scalar of one rendered SweepBot frame.
    struct Pose: Sendable {
        var bob: CGFloat = 0
        var hop: CGFloat = 1
        var podScale: CGFloat = 0.215
        var haloRadius: CGFloat = 0.44
        var haloOpacity: Double = 0.24
        var ringRadius: CGFloat = 0.34
        var ringAngle: Double = 0
        var ringWeight: Double = 1
        var fanAngle: Double = 0
        var fanWeight: Double = 0
        var primary = RGB(r: 0.24, g: 0.88, b: 1.0)
        var secondary = RGB(r: 0.32, g: 0.48, b: 1.0)
        var flame: CGFloat = 1
        var glance: CGFloat = 0
        var eyeWidth: CGFloat = 0.18
        var eyeHeight: CGFloat = 0.44
        var eyeTilt: Double = 0
        var eyeGlow: Double = 1
        var glint: Double = 1
        var happy: Double = 0
        var dim: Double = 0
        var vacuum: Double = 0
        var frost: Double = 0
        var idleSparkles: Double = 0
        var miniSparkles: Double = 0
        var confetti: Double = 0
        var staticStars: Double = 0

        static func lerp(_ a: Pose, _ b: Pose, _ t: Double) -> Pose {
            let c = CGFloat(t)
            func f(_ x: CGFloat, _ y: CGFloat) -> CGFloat { x + (y - x) * c }
            func d(_ x: Double, _ y: Double) -> Double { x + (y - x) * t }
            var p = Pose()
            p.bob = f(a.bob, b.bob)
            p.hop = f(a.hop, b.hop)
            p.podScale = f(a.podScale, b.podScale)
            p.haloRadius = f(a.haloRadius, b.haloRadius)
            p.haloOpacity = d(a.haloOpacity, b.haloOpacity)
            p.ringRadius = f(a.ringRadius, b.ringRadius)
            p.ringAngle = d(a.ringAngle, b.ringAngle)
            p.ringWeight = d(a.ringWeight, b.ringWeight)
            p.fanAngle = d(a.fanAngle, b.fanAngle)
            p.fanWeight = d(a.fanWeight, b.fanWeight)
            p.primary = RGB.lerp(a.primary, b.primary, t)
            p.secondary = RGB.lerp(a.secondary, b.secondary, t)
            p.flame = f(a.flame, b.flame)
            p.glance = f(a.glance, b.glance)
            p.eyeWidth = f(a.eyeWidth, b.eyeWidth)
            p.eyeHeight = f(a.eyeHeight, b.eyeHeight)
            p.eyeTilt = d(a.eyeTilt, b.eyeTilt)
            p.eyeGlow = d(a.eyeGlow, b.eyeGlow)
            p.glint = d(a.glint, b.glint)
            p.happy = d(a.happy, b.happy)
            p.dim = d(a.dim, b.dim)
            p.vacuum = d(a.vacuum, b.vacuum)
            p.frost = d(a.frost, b.frost)
            p.idleSparkles = d(a.idleSparkles, b.idleSparkles)
            p.miniSparkles = d(a.miniSparkles, b.miniSparkles)
            p.confetti = d(a.confetti, b.confetti)
            p.staticStars = d(a.staticStars, b.staticStars)
            return p
        }
    }

    // Static palettes (allocated once, never per frame)
    static let vacuumTileColors: [Color] = [
        Color(red: 0.34, green: 0.72, blue: 1.0),
        Color(red: 0.68, green: 0.44, blue: 1.0),
        Color(red: 1.0, green: 0.72, blue: 0.24),
        Color(red: 1.0, green: 0.42, blue: 0.48),
        Color(red: 0.22, green: 0.90, blue: 0.72)
    ]
    static let confettiColors: [Color] = [
        Color(red: 0.20, green: 0.94, blue: 0.56),
        Color(red: 0.28, green: 0.88, blue: 1.0),
        Color(red: 1.0, green: 0.78, blue: 0.24),
        Color(red: 0.72, green: 0.46, blue: 1.0),
        Color(red: 1.0, green: 0.40, blue: 0.58)
    ]
    static let earColors: [Color] = [Color(red: 0.28, green: 0.32, blue: 0.40), Color(red: 0.14, green: 0.16, blue: 0.22)]
    static let chassisColors: [Color] = [
        Color(red: 0.26, green: 0.30, blue: 0.38),
        Color(red: 0.12, green: 0.14, blue: 0.20),
        Color(red: 0.06, green: 0.08, blue: 0.12)
    ]
    static let sheenColors: [Color] = [Color.white.opacity(0.24), .clear]
    static let stemColor = Color(red: 0.55, green: 0.62, blue: 0.72)
    static let visorColor = Color(red: 0.02, green: 0.03, blue: 0.05)
    static let frostColor = Color(red: 0.62, green: 0.94, blue: 1.0)
    static let sparkleColor = Color(red: 0.34, green: 0.92, blue: 1.0)
    static let vacuumSparkColor = Color(red: 0.36, green: 0.96, blue: 1.0)
    static let cheekColor = Color(red: 0.26, green: 0.86, blue: 1.0).opacity(0.38)

    // MARK: Pose Resolution

    static func pose(for mood: SweepBotMood, clock t: TimeInterval, moodAge: TimeInterval, animated: Bool) -> Pose {
        var p = Pose()

        // Shared blink (idle / sweeping / mini)
        var blink: CGFloat = 1
        if animated {
            let blinkCycle = t.truncatingRemainder(dividingBy: 3.4)
            if blinkCycle > 3.24 {
                let bt = (blinkCycle - 3.24) / 0.16
                blink = max(0.14, abs(CGFloat(cos(bt * .pi))))
            }
        }
        let glance: CGFloat = animated ? CGFloat(sin(t * 1.4)) * 0.035 : 0
        let flame: CGFloat = animated ? (0.86 + 0.18 * CGFloat(sin(t * 14.0))) : 1.0
        let blinkGlint = Double(min(1, max(0, (blink - 0.45) / 0.2)))
        // Fan always tracks one continuous phase; only `fanWeight` fades 0 <-> 1 so cooling transitions never spin wildly.
        p.fanAngle = animated ? t * 4.5 : 0

        switch mood {
        case .idle:
            p.bob = animated ? CGFloat(sin(t * 2.2)) * 0.024 : 0
            p.flame = flame
            p.glance = glance
            p.eyeHeight = 0.44 * blink
            p.glint = blinkGlint
            p.idleSparkles = animated ? 1 : 0

        case .sweeping:
            p.bob = animated ? CGFloat(sin(t * 3.8)) * 0.032 : 0
            p.hop = animated ? 1.0 + CGFloat(sin(t * 7.6)) * 0.015 : 1
            p.flame = flame
            p.glance = glance
            p.eyeHeight = 0.44 * blink
            p.eyeTilt = 9
            p.glint = blinkGlint
            p.vacuum = animated ? 1 : 0

        case .coolingDown:
            p.bob = animated ? CGFloat(sin(t * 1.8)) * 0.020 : 0
            p.haloOpacity = 0.32
            p.ringWeight = 0
            p.fanWeight = 1
            p.primary = RGB(r: 0.42, g: 0.88, b: 1.0)
            p.secondary = RGB(r: 0.16, g: 0.54, b: 1.0)
            p.flame = flame
            p.eyeWidth = 0.24
            p.eyeHeight = 0.14
            p.eyeGlow = 0
            p.glint = 0
            p.frost = animated ? 1 : 0

        case .miniActive:
            p.bob = animated ? CGFloat(sin(t * 3.4)) * 0.04 : 0
            p.podScale = 0.28
            p.haloRadius = 0.48
            p.haloOpacity = 0.28
            p.ringRadius = 0.41
            p.flame = flame
            p.glance = glance
            p.eyeHeight = 0.44 * blink
            p.glint = blinkGlint
            p.miniSparkles = animated ? 1 : 0

        case .celebrating:
            if animated {
                let bouncePhase = min(moodAge, 1.4)
                let decay = exp(-bouncePhase * 2.6)
                let jump = abs(sin(bouncePhase * .pi * 2.4)) * decay
                let gentleIdle = sin(t * 2.8) * 0.018
                p.bob = -CGFloat(jump) * 0.11 + CGFloat(gentleIdle)
                p.hop = 1.0 + CGFloat(jump) * 0.07
            }
            p.primary = RGB(r: 0.20, g: 0.92, b: 0.58)
            p.secondary = RGB(r: 0.26, g: 0.86, b: 1.0)
            p.flame = flame
            p.eyeHeight = 0.10
            p.glint = 0
            p.happy = 1
            p.confetti = animated ? 1 : 0
            p.staticStars = animated ? 0 : 1

        case .paused:
            p.bob = animated ? CGFloat(sin(t * 1.2)) * 0.012 : 0
            p.haloOpacity = 0.12
            p.ringWeight = 0.5
            p.flame = 0.62
            p.eyeWidth = 0.22
            p.eyeHeight = 0.08
            p.eyeGlow = 0.3
            p.glint = 0
            p.dim = 1
        }
        return p
    }

    static func resolvedPose(for frame: FrameInput) -> Pose {
        var target = pose(for: frame.mood, clock: frame.clock, moodAge: frame.moodAge, animated: frame.animated)
        let angle = frame.animated
            ? continuousRingAngle(
                baseAngle: frame.ringAngleBase,
                fromMood: frame.fromMood,
                toMood: frame.mood,
                moodAge: frame.moodAge
            )
            : 0
        target.ringAngle = angle
        guard frame.animated, let from = frame.fromMood, from != frame.mood else { return target }
        let raw = min(1, max(0, frame.moodAge / moodMorphDuration))
        guard raw < 1 else { return target }
        let eased = raw * raw * (3 - 2 * raw) // smoothstep
        var source = pose(for: from, clock: frame.clock, moodAge: frame.moodAge + 5, animated: true)
        source.ringAngle = angle
        return Pose.lerp(source, target, eased)
    }

    // MARK: Scene

    static func drawScene(in context: inout GraphicsContext, size: CGSize, frame: FrameInput) {
        let p = resolvedPose(for: frame)
        let t = frame.clock
        let minSide = min(size.width, size.height)
        let center = CGPoint(x: size.width * 0.5, y: size.height * 0.52)
        let botCenter = CGPoint(x: center.x, y: center.y + p.bob * minSide)
        let accentPrimary = p.primary.color
        let accentSecondary = p.secondary.color

        var bot = context
        if p.dim > 0.01 {
            bot.opacity = 1.0 - 0.32 * p.dim
        }

        // 1. Ambient OLED halo
        let haloRadius = minSide * p.haloRadius
        let haloRect = CGRect(x: botCenter.x - haloRadius, y: botCenter.y - haloRadius, width: haloRadius * 2, height: haloRadius * 2)
        bot.fill(
            Path(ellipseIn: haloRect),
            with: .radialGradient(
                Gradient(colors: [accentPrimary.opacity(p.haloOpacity), accentSecondary.opacity(0.09), .clear]),
                center: botCenter,
                startRadius: minSide * 0.06,
                endRadius: haloRadius
            )
        )

        // 2. Spinning cooling fan blades / rotating segmented energy ring (weighted crossfade)
        if p.fanWeight > 0.01 {
            var fanCtx = bot
            fanCtx.opacity *= p.fanWeight
            drawCoolingFanBlades(in: &fanCtx, center: botCenter, radius: minSide * 0.38, angle: p.fanAngle, iceColor: accentPrimary)
        }
        if p.ringWeight > 0.01 {
            var ringCtx = bot
            ringCtx.opacity *= p.ringWeight
            drawEnergyRing(
                in: &ringCtx,
                center: botCenter,
                radius: minSide * p.ringRadius,
                lineWidth: max(1.5, minSide * 0.016),
                baseAngle: p.ringAngle,
                primaryColor: accentPrimary,
                secondaryColor: accentSecondary
            )
        }

        // 3. Particle layers (each weighted so mood morphs crossfade instead of popping)
        if p.vacuum > 0.01 {
            var layer = bot
            layer.opacity *= p.vacuum
            drawVacuumParticles(in: &layer, center: botCenter, minSide: minSide, elapsed: t)
        }
        if p.frost > 0.01 {
            var layer = bot
            layer.opacity *= p.frost
            drawFrostMistParticles(in: &layer, center: botCenter, minSide: minSide, elapsed: t)
        }
        if p.miniSparkles > 0.01 {
            var layer = bot
            layer.opacity *= p.miniSparkles
            drawMiniSparkles(in: &layer, center: botCenter, minSide: minSide, elapsed: t)
        }
        if p.idleSparkles > 0.01 {
            var layer = bot
            layer.opacity *= p.idleSparkles
            drawMiniSparkles(in: &layer, center: botCenter, minSide: minSide * 0.92, elapsed: t * 0.65)
        }
        if p.confetti > 0.01 {
            var layer = bot
            layer.opacity *= p.confetti
            let celebrationAge = frame.mood == .celebrating ? frame.moodAge : frame.moodAge + 5
            drawCelebrationConfetti(in: &layer, center: center, minSide: minSide, elapsed: celebrationAge)
        }
        if p.staticStars > 0.01 {
            var layer = bot
            layer.opacity *= p.staticStars
            drawStaticCelebrationStars(in: &layer, center: center, minSide: minSide)
        }

        // 4. Thruster plasma glow
        let podRadius = minSide * p.podScale * p.hop
        let thrusterCenter = CGPoint(x: botCenter.x, y: botCenter.y + podRadius * 1.12)
        let thrusterW = podRadius * 0.72 * p.flame
        let thrusterH = podRadius * 0.34 * p.flame
        let thrusterRect = CGRect(x: thrusterCenter.x - thrusterW * 0.5, y: thrusterCenter.y - thrusterH * 0.3, width: thrusterW, height: thrusterH)
        bot.fill(
            Path(ellipseIn: thrusterRect),
            with: .radialGradient(
                Gradient(colors: [accentPrimary.opacity(0.85), accentSecondary.opacity(0.32), .clear]),
                center: thrusterCenter,
                startRadius: 1,
                endRadius: max(1.5, max(thrusterW, thrusterH) * 0.65)
            )
        )

        // 5. Antenna + glowing orb
        let stemBottom = CGPoint(x: botCenter.x, y: botCenter.y - podRadius * 0.88)
        let stemTop = CGPoint(x: botCenter.x, y: botCenter.y - podRadius * 1.24)
        var stemPath = Path()
        stemPath.move(to: stemBottom)
        stemPath.addLine(to: stemTop)
        bot.stroke(stemPath, with: .color(stemColor), style: StrokeStyle(lineWidth: max(1.8, podRadius * 0.11), lineCap: .round))
        let orbRadius = podRadius * 0.16
        bot.fill(
            Path(ellipseIn: CGRect(x: stemTop.x - orbRadius, y: stemTop.y - orbRadius, width: orbRadius * 2, height: orbRadius * 2)),
            with: .color(accentPrimary)
        )

        // 6. Metallic ear pods
        let earW = podRadius * 0.22
        let earH = podRadius * 0.56
        let earFill = GraphicsContext.Shading.linearGradient(
            Gradient(colors: earColors),
            startPoint: CGPoint(x: botCenter.x, y: botCenter.y - earH * 0.5),
            endPoint: CGPoint(x: botCenter.x, y: botCenter.y + earH * 0.5)
        )
        bot.fill(
            Path(roundedRect: CGRect(x: botCenter.x - podRadius * 1.14, y: botCenter.y - earH * 0.5, width: earW, height: earH), cornerRadius: earW * 0.5),
            with: earFill
        )
        bot.fill(
            Path(roundedRect: CGRect(x: botCenter.x + podRadius * 1.14 - earW, y: botCenter.y - earH * 0.5, width: earW, height: earH), cornerRadius: earW * 0.5),
            with: earFill
        )

        // 7. Glossy dark-metallic rounded robot chassis pod
        let podWidth = podRadius * 2.12
        let podHeight = podRadius * 1.82
        let podRect = CGRect(x: botCenter.x - podWidth * 0.5, y: botCenter.y - podHeight * 0.5, width: podWidth, height: podHeight)
        let podPath = Path(roundedRect: podRect, cornerRadius: podHeight * 0.42, style: .continuous)
        bot.fill(
            podPath,
            with: .linearGradient(
                Gradient(colors: chassisColors),
                startPoint: CGPoint(x: podRect.midX, y: podRect.minY),
                endPoint: CGPoint(x: podRect.midX, y: podRect.maxY)
            )
        )
        let sheenRect = CGRect(x: podRect.minX + podWidth * 0.16, y: podRect.minY + podHeight * 0.06, width: podWidth * 0.68, height: podHeight * 0.22)
        bot.fill(
            Path(ellipseIn: sheenRect),
            with: .linearGradient(
                Gradient(colors: sheenColors),
                startPoint: CGPoint(x: sheenRect.midX, y: sheenRect.minY),
                endPoint: CGPoint(x: sheenRect.midX, y: sheenRect.maxY)
            )
        )
        bot.stroke(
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
        let visorPath = Path(roundedRect: visorRect, cornerRadius: visorRect.height * 0.42, style: .continuous)
        bot.fill(visorPath, with: .color(visorColor))
        bot.stroke(visorPath, with: .color(Color.white.opacity(0.10)), lineWidth: max(0.8, podRadius * 0.03))

        // 9. Expressive morphing eyes
        drawEyes(in: &bot, visorRect: visorRect, pose: p, eyeColor: accentPrimary)
    }

    // MARK: Components

    static func drawEnergyRing(
        in context: inout GraphicsContext,
        center: CGPoint,
        radius: CGFloat,
        lineWidth: CGFloat,
        baseAngle: Double,
        primaryColor: Color,
        secondaryColor: Color
    ) {
        let segmentCount = 3
        let span = Double.pi * 0.46
        let style = StrokeStyle(lineWidth: lineWidth, lineCap: .round)
        for i in 0..<segmentCount {
            let start = baseAngle + (Double(i) * (Double.pi * 2.0 / Double(segmentCount)))
            var arc = Path()
            arc.addArc(center: center, radius: radius, startAngle: .radians(start), endAngle: .radians(start + span), clockwise: false)
            let color = (i % 2 == 0) ? primaryColor.opacity(0.45) : secondaryColor.opacity(0.32)
            context.stroke(arc, with: .color(color), style: style)
        }
    }

    /// Spinning frosty cooling-fan blades drawn behind SweepBot during Thermal Cooldown Guard pauses.
    static func drawCoolingFanBlades(
        in context: inout GraphicsContext,
        center: CGPoint,
        radius: CGFloat,
        angle spin: Double,
        iceColor: Color
    ) {
        let bladeCount = 5
        let bladeRect = CGRect(x: -radius * 0.16, y: -radius, width: radius * 0.32, height: radius * 0.68)
        let bladePath = Path(roundedRect: bladeRect, cornerRadius: radius * 0.16, style: .circular)
        let fill = iceColor.opacity(0.22)
        let edge = iceColor.opacity(0.45)
        for i in 0..<bladeCount {
            let angle = spin + Double(i) * (Double.pi * 2.0 / Double(bladeCount))
            var fanCtx = context
            fanCtx.translateBy(x: center.x, y: center.y)
            fanCtx.rotate(by: .radians(angle))
            fanCtx.fill(bladePath, with: .color(fill))
            fanCtx.stroke(bladePath, with: .color(edge), lineWidth: 1.0)
        }
    }

    static func drawFrostMistParticles(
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
            context.fill(Path(ellipseIn: CGRect(x: px - r, y: py - r, width: r * 2, height: r * 2)), with: .color(frostColor.opacity(alpha)))
        }
    }

    static func drawEyes(
        in context: inout GraphicsContext,
        visorRect: CGRect,
        pose p: Pose,
        eyeColor: Color
    ) {
        let eyeSpacing = visorRect.width * 0.24
        let glanceX = p.glance * visorRect.width

        // Pill / capsule / sleepy-line eyes (continuously morphed width + height)
        let pillAlpha = 1.0 - p.happy
        if pillAlpha > 0.01 {
            var eyeLayer = context
            eyeLayer.opacity *= pillAlpha
            let eyeW = visorRect.width * p.eyeWidth
            let eyeH = max(2.0, visorRect.height * p.eyeHeight)
            let rect = CGRect(x: -eyeW * 0.5, y: -eyeH * 0.5, width: eyeW, height: eyeH)
            let pill = Path(roundedRect: rect, cornerRadius: min(eyeW, eyeH) * 0.5, style: .circular)
            let glowRect = rect.insetBy(dx: -eyeW * 0.4, dy: -eyeW * 0.35)
            let glowShading = GraphicsContext.Shading.radialGradient(
                Gradient(colors: [eyeColor.opacity(0.42 * p.eyeGlow), .clear]),
                center: .zero,
                startRadius: 1,
                endRadius: max(2, max(glowRect.width, glowRect.height) * 0.6)
            )
            let glintR = eyeW * 0.18
            let glintRect = CGRect(x: -eyeW * 0.18, y: -eyeH * 0.28, width: glintR * 2, height: glintR * 2)

            for side in 0..<2 {
                let sign: CGFloat = side == 0 ? -1 : 1
                var eyeCtx = eyeLayer
                eyeCtx.translateBy(x: visorRect.midX + sign * eyeSpacing + glanceX, y: visorRect.midY)
                if p.eyeTilt > 0.05 {
                    eyeCtx.rotate(by: .degrees(side == 0 ? p.eyeTilt : -p.eyeTilt))
                }
                if p.eyeGlow > 0.01 {
                    eyeCtx.fill(Path(ellipseIn: glowRect), with: glowShading)
                }
                eyeCtx.fill(pill, with: .color(eyeColor))
                if p.glint > 0.01 {
                    eyeCtx.fill(Path(ellipseIn: glintRect), with: .color(.white.opacity(0.85 * p.glint)))
                }
            }
        }

        // Happy `^ ^` celebration arcs + cheeks
        if p.happy > 0.01 {
            var happyLayer = context
            happyLayer.opacity *= p.happy
            let arcRadius = visorRect.height * 0.22
            let style = StrokeStyle(lineWidth: max(2.2, visorRect.height * 0.13), lineCap: .round)
            for side in 0..<2 {
                let sign: CGFloat = side == 0 ? -1 : 1
                let eyeCenter = CGPoint(x: visorRect.midX + sign * eyeSpacing + glanceX, y: visorRect.midY + arcRadius * 0.35)
                var arc = Path()
                arc.addArc(center: eyeCenter, radius: arcRadius, startAngle: .degrees(205), endAngle: .degrees(335), clockwise: false)
                happyLayer.stroke(arc, with: .color(eyeColor), style: style)
            }
            let cheekR = visorRect.height * 0.08
            let cheekY = visorRect.midY + visorRect.height * 0.21
            for side in 0..<2 {
                let dx = (side == 0 ? -1 : 1) * visorRect.width * 0.33
                let cRect = CGRect(x: visorRect.midX + dx - cheekR, y: cheekY - cheekR * 0.65, width: cheekR * 2, height: cheekR * 1.3)
                happyLayer.fill(Path(ellipseIn: cRect), with: .color(cheekColor))
            }
        }
    }

    static func drawVacuumParticles(
        in context: inout GraphicsContext,
        center: CGPoint,
        minSide: CGFloat,
        elapsed: TimeInterval
    ) {
        let count = 18
        let cycleDuration = 1.65
        let paletteCount = vacuumTileColors.count

        for i in 0..<count {
            let seed = Double(i)
            let phase = (elapsed / cycleDuration + seed / Double(count)).truncatingRemainder(dividingBy: 1.0)
            let eased = phase * phase
            let swirlAngle = seed * 2.399963 + eased * 3.1
            let startRadius = minSide * (0.46 + 0.04 * sin(seed * 1.9))
            let radius = startRadius + (minSide * 0.12 - startRadius) * eased
            let px = center.x + CGFloat(cos(swirlAngle)) * radius
            let py = center.y + CGFloat(sin(swirlAngle)) * radius

            if phase < 0.80 {
                let alpha = min(1.0, phase * 4.0) * (1.0 - max(0, (phase - 0.60) / 0.20))
                let tileScale = max(0.25, 1.0 - eased * 0.78)
                let w = minSide * 0.068 * tileScale
                let h = minSide * 0.052 * tileScale
                var tileCtx = context
                tileCtx.translateBy(x: px, y: py)
                tileCtx.rotate(by: .radians(swirlAngle + seed))
                let path = Path(roundedRect: CGRect(x: -w * 0.5, y: -h * 0.5, width: w, height: h), cornerRadius: max(1.5, w * 0.22))
                tileCtx.fill(path, with: .color(vacuumTileColors[i % paletteCount].opacity(0.75 * alpha)))
                tileCtx.stroke(path, with: .color(Color.white.opacity(0.45 * alpha)), lineWidth: 0.8)
            } else {
                let sparkT = (phase - 0.80) / 0.20
                let sparkR = minSide * 0.018 * (0.7 + sparkT * 0.8)
                let sRect = CGRect(x: px - sparkR, y: py - sparkR, width: sparkR * 2, height: sparkR * 2)
                context.fill(Path(ellipseIn: sRect), with: .color(vacuumSparkColor.opacity(0.95 * (1.0 - sparkT))))
            }
        }
    }

    static func drawMiniSparkles(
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
            context.fill(Path(ellipseIn: CGRect(x: px - r, y: py - r, width: r * 2, height: r * 2)), with: .color(sparkleColor.opacity(0.85 * alpha)))
        }
    }

    static func drawCelebrationConfetti(
        in context: inout GraphicsContext,
        center: CGPoint,
        minSide: CGFloat,
        elapsed: TimeInterval
    ) {
        let count = 34
        let burstCycle = 2.6
        let t = elapsed.truncatingRemainder(dividingBy: burstCycle)
        let normT = t / burstCycle
        let paletteCount = confettiColors.count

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

            let color = confettiColors[i % paletteCount]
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
                pCtx.fill(Path(roundedRect: CGRect(x: -w * 0.5, y: -h * 0.5, width: w, height: h), cornerRadius: h * 0.4), with: .color(color.opacity(0.90 * alpha)))
            }
        }
    }

    static func drawStaticCelebrationStars(
        in context: inout GraphicsContext,
        center: CGPoint,
        minSide: CGFloat
    ) {
        let r = minSide * 0.024
        for i in 0..<5 {
            let dx: CGFloat
            let dy: CGFloat
            switch i {
            case 0: dx = -0.36; dy = -0.28
            case 1: dx = 0.36; dy = -0.26
            case 2: dx = -0.40; dy = 0.14
            case 3: dx = 0.39; dy = 0.18
            default: dx = 0.0; dy = -0.42
            }
            let cx = center.x + dx * minSide
            let cy = center.y + dy * minSide
            let mid = CGPoint(x: cx, y: cy)
            var star = Path()
            star.move(to: CGPoint(x: cx, y: cy - r))
            star.addQuadCurve(to: CGPoint(x: cx + r, y: cy), control: mid)
            star.addQuadCurve(to: CGPoint(x: cx, y: cy + r), control: mid)
            star.addQuadCurve(to: CGPoint(x: cx - r, y: cy), control: mid)
            star.addQuadCurve(to: CGPoint(x: cx, y: cy - r), control: mid)
            context.fill(star, with: .color(confettiColors[i % confettiColors.count].opacity(0.85)))
        }
    }
}
