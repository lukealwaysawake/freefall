import SwiftUI

/// The Drop: a circle (r 9, centre 16,16 in a 28 pt box) with a tangent point
/// at (3, 3), which is the hotspot.
public struct DropShape: Shape {
    public init() {}
    public func path(in rect: CGRect) -> Path {
        let k = rect.width / 28
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * k, y: rect.minY + y * k) }
        var path = Path()
        path.move(to: p(3, 3))
        path.addLine(to: p(18.43, 7.34))
        let c = p(16, 16)
        let a0 = atan2(7.34 - 16, 18.43 - 16)
        let a1 = atan2(18.43 - 16, 7.34 - 16)
        path.addArc(center: c, radius: 9 * k, startAngle: .radians(a0), endAngle: .radians(a1), clockwise: false)
        path.closeSubpath()
        return path
    }
}

/// Inner glyph: pause bars, check or "!".
struct BuddyGlyph: View {
    let state: BuddyState
    var body: some View {
        Group {
            switch state {
            case .paused, .waiting:
                HStack(spacing: 2.2) {
                    RoundedRectangle(cornerRadius: 0.8).frame(width: 2.2, height: 7)
                    RoundedRectangle(cornerRadius: 0.8).frame(width: 2.2, height: 7)
                }
            case .error:
                Text("!").font(.system(size: 10, weight: .heavy))
            case .done:
                Image(systemName: "checkmark").font(.system(size: 7.5, weight: .heavy))
            default:
                EmptyView()
            }
        }
        .foregroundStyle(.white)
        .position(x: 16, y: 16)
        .transition(.scale.combined(with: .opacity))
    }
}

/// The companion body with its state effects. 28 x 28, tip at (3, 3).
public struct BuddyView: View {
    public let state: BuddyState
    public var micLevel: Double = 0
    public var time: Double = 0
    public var breath: Double = 0
    public var burst: Double? = nil  // seconds since a done burst started

    public init(state: BuddyState, micLevel: Double = 0, time: Double = 0, breath: Double = 0, burst: Double? = nil) {
        self.state = state
        self.micLevel = micLevel
        self.time = time
        self.breath = breath
        self.burst = burst
    }

    var glow: (Color, CGFloat, CGFloat) {
        switch state {
        case .waiting, .paused: return (Theme.Palette.hold.opacity(0.45), 7, 4)
        case .error: return (Theme.Palette.cutaway.opacity(0.4), 6, 4)
        case .working: return (Theme.Palette.canopy.opacity(0.55), 10, 6)
        default: return (Theme.Palette.canopy.opacity(0.40), 6, 4)
        }
    }

    public var body: some View {
        let reduce = Theme.Motion.reduce
        ZStack {
            if state == .listening {
                let lv = micLevel
                Circle().stroke(Theme.Palette.canopy, lineWidth: 1.6)
                    .frame(width: 22, height: 22)
                    .scaleEffect(reduce ? 1.3 : 1 + lv * 0.9)
                    .opacity(reduce ? 0.2 + lv * 0.5 : 0.55)
                    .position(x: 16, y: 16)
                if !reduce {
                    Circle().stroke(Theme.Palette.canopy, lineWidth: 1.2)
                        .frame(width: 22, height: 22)
                        .scaleEffect(1.3 + lv * 1.3)
                        .opacity(0.22)
                        .position(x: 16, y: 16)
                }
            }
            if let b = burst, b < 0.6 {
                Circle().stroke(Theme.Palette.landed, lineWidth: 2)
                    .frame(width: 22, height: 22)
                    .scaleEffect(0.6 + 1.6 * (b / 0.6))
                    .opacity(0.5 * (1 - b / 0.6))
                    .position(x: 16, y: 16)
            }
            // Two stacked fills so state colour crossfades instead of interpolating gradients.
            DropShape().fill(Theme.Gradient.body(for: .idle)).opacity(state.usesCanopy ? 1 : 0)
            DropShape().fill(Theme.Gradient.body(for: state)).opacity(state.usesCanopy ? 0 : 1)
            if state == .thinking {
                ShimmerBand(time: time).frame(width: 28, height: 28).clipped().mask(DropShape())
            }
            Ellipse().fill(.white.opacity(0.35)).frame(width: 9, height: 6)
                .rotationEffect(.degrees(-45)).position(x: 12.5, y: 12.5)
            if Theme.Accessibility.increaseContrast {
                DropShape().stroke(Theme.Palette.ink.opacity(0.6), lineWidth: 2.6)
            }
            DropShape().stroke(.white.opacity(0.95), lineWidth: 1.6)
            BuddyGlyph(state: state)
        }
        .frame(width: 28, height: 28)
        .compositingGroup()
        .shadow(color: glow.0, radius: glow.1, y: glow.2)
        .scaleEffect(1 + 0.035 * breath, anchor: UnitPoint(x: 16 / 28, y: 16 / 28))
        .offset(y: -1.5 * breath)
        .animation(.easeInOut(duration: Theme.Duration.fast), value: state)
        .accessibilityHidden(true)
    }
}

extension BuddyState {
    var usesCanopy: Bool { !(self == .waiting || self == .paused || self == .error) }
}

/// A light band sweeping across at 115 degrees every 1.1 s.
struct ShimmerBand: View {
    let time: Double
    var body: some View {
        let phase: Double = time.truncatingRemainder(dividingBy: 1.1) / 1.1
        let colors: [Color] = [Color.clear, Color.white.opacity(0.8), Theme.Palette.sky.opacity(0.5), Color.clear]
        let x: CGFloat = -24 + 48 * CGFloat(phase)
        return LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing)
            .frame(width: 14, height: 48)
            .rotationEffect(.degrees(25))
            .offset(x: x)
            .frame(width: 28, height: 28)
    }
}

/// Capsule under the buddy: state dot, word, stop button.
public struct LabelPill: View {
    public let state: BuddyState
    public let text: String
    public var time: Double = 0
    public var onStop: () -> Void

    public init(state: BuddyState, text: String, time: Double = 0, onStop: @escaping () -> Void) {
        self.state = state
        self.text = text
        self.time = time
        self.onStop = onStop
    }

    public var body: some View {
        HStack(spacing: 7) {
            Circle().fill(state.dot).frame(width: 6, height: 6)
                .opacity(state == .listening ? 0.55 + 0.45 * cos(2 * .pi * time / 1.2) : 1)
            labelText
            Button(action: onStop) {
                ZStack {
                    Circle().fill(Theme.Palette.ink.opacity(0.10))
                    RoundedRectangle(cornerRadius: 1.5).fill(Theme.Palette.ink).frame(width: 7, height: 7)
                }
                .frame(width: 18, height: 18)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Stop task")
        }
        .padding(.leading, 10)
        .padding(.trailing, 4)
        .frame(height: 26)
        .floatingSurface(Capsule(), material: .ultraThinMaterial)
        .fixedSize()
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Freefall, \(text)")
    }

    @ViewBuilder var labelText: some View {
        let t = Text(text).font(Theme.Typography.label).foregroundStyle(Theme.Palette.ink)
        if state == .thinking && !Theme.Motion.reduce {
            let phase = time.truncatingRemainder(dividingBy: 1.1) / 1.1
            t.overlay(
                LinearGradient(stops: [.init(color: .clear, location: max(0, phase - 0.25)),
                                       .init(color: Theme.Palette.sky, location: phase),
                                       .init(color: .clear, location: min(1, phase + 0.25))],
                               startPoint: .leading, endPoint: .trailing)
                    .mask(t)
            )
        } else {
            t.contentTransition(.interpolate)
        }
    }
}

/// Countdown ring + summary + Cancel / Now. Replaces the label pill.
public struct ConfirmPill: View {
    public let summary: String
    public let remaining: Double
    public let total: Double
    public var hovering = false
    public var onApprove: () -> Void
    public var onCancel: () -> Void

    public init(summary: String, remaining: Double, total: Double, hovering: Bool = false,
                onApprove: @escaping () -> Void, onCancel: @escaping () -> Void)
    {
        self.summary = summary
        self.remaining = remaining
        self.total = total
        self.hovering = hovering
        self.onApprove = onApprove
        self.onCancel = onCancel
    }

    public var body: some View {
        let secs = Int(remaining.rounded(.up))
        HStack(spacing: 8) {
            ZStack {
                Circle().stroke(hovering ? Theme.Palette.hold.opacity(0.2) : Theme.Palette.ink.opacity(0.12), lineWidth: 2.2)
                Circle().trim(from: 0, to: total > 0 ? remaining / total : 0)
                    .stroke(Theme.Palette.hold, style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text("\(secs)").font(Theme.Typography.monoStrong).foregroundStyle(Theme.Palette.ink)
            }
            .frame(width: 22, height: 22)
            Text(summary).font(Theme.Typography.label).foregroundStyle(Theme.Palette.ink).lineLimit(1)
            Text("in \(secs) s").font(Theme.Typography.callout.monospacedDigit()).foregroundStyle(Theme.Palette.ink2)
            Rectangle().fill(Theme.Palette.hairlineStrong).frame(width: 0.5, height: 18)
            Button("Cancel", action: onCancel)
                .buttonStyle(PillTextButton(color: Theme.Palette.ink, filled: true))
                .keyboardShortcut(.cancelAction)
            Button("Now", action: onApprove)
                .buttonStyle(PillTextButton(color: Theme.Palette.canopy, filled: false))
                .keyboardShortcut(.defaultAction)
        }
        .padding(.leading, 6)
        .padding(.trailing, 6)
        .frame(height: 34)
        .floatingSurface(Capsule(), material: .ultraThinMaterial)
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Freefall wants to \(summary.lowercased()) in \(secs) seconds")
        .accessibilityAction(named: "Cancel", onCancel)
        .accessibilityAction(named: "Do it now", onApprove)
    }
}

struct PillTextButton: ButtonStyle {
    let color: Color
    let filled: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.Typography.label)
            .foregroundStyle(color)
            .padding(.horizontal, 9)
            .frame(height: 22)
            .background(Capsule().fill(filled ? Theme.Palette.ink.opacity(configuration.isPressed ? 0.14 : 0.07) : .clear))
            .contentShape(Capsule())
    }
}

/// Rounded bubble with a tail toward the buddy.
public struct BubbleShape: Shape {
    public var tailOnLeft: Bool
    public func path(in r: CGRect) -> Path {
        let tail: CGFloat = 8
        let rect = CGRect(x: tailOnLeft ? r.minX + tail : r.minX, y: r.minY, width: r.width - tail, height: r.height)
        var p = Path(roundedRect: rect, cornerRadius: min(Theme.Radius.bubble, rect.height / 2), style: .continuous)
        let cy = r.midY
        if tailOnLeft {
            p.move(to: CGPoint(x: rect.minX + 1, y: cy - 5))
            p.addQuadCurve(to: CGPoint(x: r.minX, y: cy), control: CGPoint(x: rect.minX - 2, y: cy - 1))
            p.addQuadCurve(to: CGPoint(x: rect.minX + 1, y: cy + 5), control: CGPoint(x: rect.minX - 2, y: cy + 1))
        } else {
            p.move(to: CGPoint(x: rect.maxX - 1, y: cy - 5))
            p.addQuadCurve(to: CGPoint(x: r.maxX, y: cy), control: CGPoint(x: rect.maxX + 2, y: cy - 1))
            p.addQuadCurve(to: CGPoint(x: rect.maxX - 1, y: cy + 5), control: CGPoint(x: rect.maxX + 2, y: cy + 1))
        }
        return p
    }
}

public struct SpeechBubble: View {
    public let bubble: BuddyModel.Bubble
    public let time: Double
    public let tailOnLeft: Bool

    public var body: some View {
        let shown = String(bubble.text.prefix(bubble.visible(at: time)))
        HStack(spacing: 1) {
            Text(shown)
                .font(Theme.Typography.bubble)
                .foregroundStyle(bubble.style == .transcript ? Theme.Palette.ink2 : Theme.Palette.ink)
            if bubble.style == .transcript {
                Rectangle().fill(Theme.Palette.canopy).frame(width: 1.5, height: 15)
                    .opacity(time.truncatingRemainder(dividingBy: 1) < 0.5 ? 1 : 0)
            }
        }
        .lineLimit(4)
        .frame(maxWidth: 240 - 24, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 9)
        .padding(.leading, 12 + (tailOnLeft ? 8 : 0))
        .padding(.trailing, 12 + (tailOnLeft ? 0 : 8))
        .floatingSurface(BubbleShape(tailOnLeft: tailOnLeft), material: .regularMaterial)
        .opacity(bubble.opacity(at: time))
        .offset(y: -4 * (1 - bubble.opacity(at: time)))
        .accessibilityHidden(true)
    }
}


/// The user's request, floating at the top of the screen while Freefall works
/// on it, as one piece of Liquid Glass (macOS 26 and later): a status lens on
/// the left and the words beside it. It falls in as a round drop and stretches
/// open to the side, a light sweeps over it while it works, and when the task
/// ends it closes back into a drop and rises away. Drawn from `time`, on the
/// overlay's clock.
public struct RequestBanner: View {
    public let request: BuddyModel.Request
    public let time: Double
    @Environment(\.colorScheme) private var scheme

    public init(request: BuddyModel.Request, time: Double) {
        self.request = request
        self.time = time
    }

    typealias R = BuddyModel.Request
    static let radius: CGFloat = 26

    // MARK: motion (0...1 curves from time)

    static func clamp(_ x: Double) -> Double { min(1, max(0, x)) }
    /// Ease out with a small overshoot, like a light spring.
    static func back(_ k: Double, _ c: Double = 1.4) -> Double { 1 + (c + 1) * pow(k - 1, 3) + c * pow(k - 1, 2) }
    static func smooth(_ k: Double) -> Double { k * k * (3 - 2 * k) }

    /// The drop falling in.
    var dropIn: Double { Self.back(Self.clamp((time - request.start) / 0.36)) }
    /// The drop stretching open.
    var openIn: Double { Self.back(Self.clamp((time - request.start - 0.16) / 0.5), 0.9) }
    var out: Double { Self.clamp((time - request.fadeStart) / R.fade) }
    /// 0 -> 1 just after it ends: the mark pops.
    var pop: Double { request.ended.map { Self.back(Self.clamp((time - $0) / 0.4), 2.2) } ?? 1 }

    var secondary: String? {
        if let r = request.reply, !r.isEmpty { return r }
        switch request.outcome {
        case .working: return request.app.map { String(localized: "Working in \($0)") }
        case .done: return String(localized: "Done")
        case .failed: return String(localized: "Didn't finish")
        case .stopped: return String(localized: "Stopped")
        }
    }

    var tint: Color {
        switch request.outcome {
        case .working: return Theme.Palette.canopy
        case .done: return Theme.Palette.landed
        case .failed: return Theme.Palette.cutaway
        case .stopped: return Theme.Palette.hold
        }
    }

    public var body: some View {
        let reduce = Theme.Motion.reduce
        // Closing: it folds back into a drop first, then the drop rises away.
        let open = reduce ? 1 : min(openIn, 1.03) * (1 - Self.smooth(Self.clamp(out / 0.55)))
        let drop = reduce ? 1 : dropIn
        let away = reduce ? 0 : Self.smooth(Self.clamp((out - 0.5) / 0.5))
        let shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
        HStack(alignment: .center, spacing: 12) {
            lens
            words
                .opacity(Self.clamp((open - 0.35) / 0.65))
                .blur(radius: reduce ? 0 : 5 * (1 - Self.clamp(open)))
        }
        .padding(.leading, 10)
        .padding(.trailing, 20)
        .padding(.vertical, 10)
        .frame(minHeight: 2 * Self.radius)
        .modifier(Reveal(open: open, closed: 2 * Self.radius))
        .overlay { sweep(shape) }
        .clipShape(shape)
        .modifier(GlassSurface(shape: shape, tint: request.outcome == .working ? nil : tint.opacity(0.10)))
        .shadow(color: .black.opacity(scheme == .dark ? 0.32 : 0.14), radius: 16, y: 9)
        .scaleEffect(reduce ? 1 : (0.45 + 0.55 * drop) * (1 - 0.25 * away))
        .offset(y: reduce ? 0 : -28 * (1 - Self.clamp(dropIn)) - 18 * away)
        .opacity(reduce ? 1 - out : Self.clamp(drop * 1.5) * (1 - away))
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("Freefall request: \(request.text)"))
    }

    /// The status, in a small lens: a bead with a turning light while it works,
    /// then a mark.
    var lens: some View {
        let dark = scheme == .dark
        return ZStack {
            Circle().fill(request.outcome == .working ? (dark ? Color.white.opacity(0.07) : Color.black.opacity(0.035))
                                                      : tint.opacity(dark ? 0.22 : 0.14))
            switch request.outcome {
            case .working:
                Circle().fill(Theme.Gradient.body(for: .working)).frame(width: 9, height: 9)
                    .scaleEffect(Theme.Motion.reduce ? 1 : 0.85 + 0.15 * sin(2 * .pi * time / 1.4))
                if !Theme.Motion.reduce {
                    Circle()
                        .trim(from: 0, to: 0.3)
                        .stroke(AngularGradient(colors: [Theme.Palette.canopy.opacity(0), Theme.Palette.canopy], center: .center),
                                style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .frame(width: 22, height: 22)
                        .rotationEffect(.degrees(time.truncatingRemainder(dividingBy: 1.1) / 1.1 * 360))
                }
            case .done:
                Image(systemName: "checkmark").font(.system(size: 14, weight: .bold)).foregroundStyle(Theme.Palette.landed).scaleEffect(pop)
            case .failed:
                Image(systemName: "xmark").font(.system(size: 13, weight: .bold)).foregroundStyle(Theme.Palette.cutaway).scaleEffect(pop)
            case .stopped:
                Image(systemName: "pause.fill").font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.Palette.hold).scaleEffect(pop)
            }
            GlassSheen(shape: Circle())
        }
        .frame(width: 2 * Self.radius - 20, height: 2 * Self.radius - 20)
    }

    var words: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(request.text)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.primary.opacity(request.heard ? 1 : 0.55))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            if let line = secondary {
                Text(line)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.primary.opacity(scheme == .dark ? 0.68 : 0.6))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(Theme.Motion.soft, value: secondary)
        .frame(minWidth: 150, maxWidth: 480, alignment: .leading)
        .fixedSize(horizontal: true, vertical: false)
    }

    /// Light passing over the glass while it works.
    @ViewBuilder func sweep(_ shape: RoundedRectangle) -> some View {
        if request.outcome == .working && request.heard && !Theme.Motion.reduce {
            let phase = time.truncatingRemainder(dividingBy: 2.4) / 2.4 * 1.4 - 0.2
            LinearGradient(stops: [.init(color: .white.opacity(0), location: phase - 0.18),
                                   .init(color: .white.opacity(scheme == .dark ? 0.12 : 0.4), location: phase),
                                   .init(color: .white.opacity(0), location: phase + 0.18)],
                           startPoint: UnitPoint(x: 0, y: 0.15), endPoint: UnitPoint(x: 1, y: 0.85))
                .blendMode(scheme == .dark ? .plusLighter : .normal)
                .allowsHitTesting(false)
        }
    }
}

/// Lays its content out at full size but takes only part of the width:
/// `closed` when `open` is 0, the content's own width at 1. Paired with a clip,
/// it stretches the glass open from a drop.
struct Reveal: ViewModifier {
    let open: Double
    let closed: CGFloat
    func body(content: Content) -> some View {
        RevealLayout(open: open, closed: closed) { content }
    }
}

struct RevealLayout: Layout {
    let open: Double
    let closed: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let full = subviews.first?.sizeThatFits(.unspecified) else { return .zero }
        let w = closed + (full.width - closed) * CGFloat(max(0, open))
        return CGSize(width: max(closed, w), height: max(closed, full.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let first = subviews.first else { return }
        let full = first.sizeThatFits(.unspecified)
        first.place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(full))
    }
}

/// Liquid Glass on macOS 26 and later, which follows the system's own glass
/// settings (Reduce Transparency, Tinted, Increase Contrast); frosted material
/// before, or a solid surface when those settings ask for it. A rim of light and
/// a gloss on top make it read as glass even when the system draws it opaque.
struct GlassSurface<S: InsettableShape>: ViewModifier {
    let shape: S
    let tint: Color?

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content
                .glassEffect(tint.map { .regular.tint($0) } ?? .regular, in: shape)
                .overlay { GlassSheen(shape: shape) }
        } else if Theme.Accessibility.reduceTransparency || Theme.Accessibility.increaseContrast {
            content.floatingSurface(shape)
        } else {
            content.floatingSurface(shape, material: .ultraThinMaterial)
                .overlay(shape.fill(tint ?? .clear).allowsHitTesting(false))
                .overlay { GlassSheen(shape: shape) }
        }
    }
}

/// Light caught by the glass: bright on the upper-left edge, faint along the
/// sides, a softer bounce at the lower right, and a gloss over the top half.
/// (SwiftUI hides overlays inside a GlassEffectContainer, so glass that wants
/// this stays outside one.)
struct GlassSheen<S: InsettableShape>: View {
    let shape: S
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if !Theme.Accessibility.increaseContrast {
            let dark = scheme == .dark
            ZStack {
                shape.fill(LinearGradient(stops: [.init(color: .white.opacity(dark ? 0.09 : 0.4), location: 0),
                                                  .init(color: .white.opacity(0), location: 0.55)],
                                          startPoint: .top, endPoint: .bottom))
                shape.strokeBorder(LinearGradient(stops: [.init(color: .white.opacity(dark ? 0.55 : 0.95), location: 0),
                                                          .init(color: .white.opacity(dark ? 0.06 : 0.3), location: 0.4),
                                                          .init(color: .white.opacity(dark ? 0.06 : 0.3), location: 0.62),
                                                          .init(color: .white.opacity(dark ? 0.3 : 0.75), location: 1)],
                                                  startPoint: .topLeading, endPoint: .bottomTrailing),
                                   lineWidth: 1)
            }
            .allowsHitTesting(false)
        }
    }
}
