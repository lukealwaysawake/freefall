import AppKit
import Combine
import QuartzCore
import SwiftUI

/// State of the companion and everything around it (label pill, bubble,
/// confirmation pill, ink). Positions are Quartz global points. Advanced at
/// 60 Hz by `OverlayController`; views read `pose` and the published fields.
public final class BuddyModel: ObservableObject {
    public struct Pose: Equatable {
        public var tip: CGPoint = .zero
        public var tilt: Double = 0
        public var scale: Double = 1
        public var breath: Double = 0  // 0...1
        public var trail: [TrailDot] = []
        public var shake: CGFloat = 0
        public var time: Double = 0
    }

    public struct TrailDot: Equatable, Identifiable {
        public var id: Int
        public var point: CGPoint
        public var size: CGFloat
        public var alpha: Double
    }

    public struct Bubble: Equatable {
        public enum Style: Equatable { case transcript, say }
        public var text: String
        public var style: Style
        public var start: Double
        /// Characters visible at `time` (type-on 22 ms per char, capped 0.9 s).
        public func visible(at time: Double) -> Int {
            guard style == .say else { return text.count }
            let per = min(0.022, 0.9 / Double(max(1, text.count)))
            return min(text.count, Int((time - start) / per))
        }
        public func expired(at time: Double) -> Bool {
            guard style == .say else { return false }
            let typed = min(0.9, 0.022 * Double(text.count))
            let words = Double(text.split(separator: " ").count)
            return time > start + typed + 3 + 0.04 * words + Theme.Duration.slow
        }
        public func opacity(at time: Double) -> Double {
            guard style == .say else { return 1 }
            let typed = min(0.9, 0.022 * Double(text.count))
            let words = Double(text.split(separator: " ").count)
            let fadeStart = start + typed + 3 + 0.04 * words
            return time < fadeStart ? 1 : max(0, 1 - (time - fadeStart) / Theme.Duration.slow)
        }
    }

    public struct Confirm: Equatable {
        public var id: String
        public var summary: String
        public var total: Double
        public var start: Double
        public var pausedFor: Double = 0
        public var hoverStart: Double?
        public func remaining(at time: Double) -> Double {
            let paused = pausedFor + (hoverStart.map { time - $0 } ?? 0)
            return max(0, total - (time - start - paused))
        }
    }

    public struct Ink: Identifiable, Equatable {
        public var id = UUID()
        public var shape: String
        public var rect: CGRect  // global points
        public var color: Color
        public var until: Double
        public var text: String?
    }

    /// What the user asked, floating at the top of the screen while Freefall
    /// works on it and a moment after. Never takes clicks.
    public struct Request: Equatable, Identifiable {
        public enum Outcome: Equatable { case working, done, failed, stopped }
        public var id = UUID()
        public var text: String
        /// The app Freefall works in (background mode), shown under the request.
        public var app: String?
        /// The latest thing Freefall said about it.
        public var reply: String?
        /// False while a spoken request is still being heard (live partials).
        public var heard = true
        public var outcome: Outcome = .working
        public var start: Double
        /// Last news about it (a label, a reply): a request nothing touches fades.
        public var touched: Double
        public var ended: Double?
        /// Where the pointer was when it was asked: the banner shows on that screen.
        public var point: CGPoint
        /// Live turns are short: one with no news for this long is over.
        public var idleLimit: Double

        public init(text: String, app: String? = nil, heard: Bool = true, start: Double, touched: Double, point: CGPoint, idleLimit: Double) {
            self.text = text
            self.app = app
            self.heard = heard
            self.start = start
            self.touched = touched
            self.point = point
            self.idleLimit = idleLimit
        }

        public static let fade = 0.7
        /// How long a finished request stays: longer when it did not land.
        public static func linger(_ o: Outcome) -> Double { o == .done ? 2.6 : 4.5 }

        /// When the banner starts to fade: after the linger, or once idle too long.
        public var fadeStart: Double { ended.map { $0 + Self.linger(outcome) } ?? (touched + idleLimit) }
        public func gone(at t: Double) -> Bool { t > fadeStart + Self.fade }
    }

    @Published public var state: BuddyState = .idle
    @Published public var labelText: String = ""
    @Published public private(set) var pose = Pose()
    @Published public var bubble: Bubble?
    @Published public var confirm: Confirm?
    @Published public var micLevel: Double = 0
    @Published public var ink: [Ink] = []
    @Published public var visible = true
    /// Hide the Drop and its pills while nothing happens: it shows while the
    /// mic is open, a task runs, or a confirmation waits.
    @Published public var onlyWhenActive = false
    /// The talk key is held (or Live is on). The brain says "Listening" whenever
    /// it waits for input; that is shown as listening only while the mic is open.
    public var micOpen = false

    /// Whether the Drop and its pills are drawn at all.
    public var shown: Bool { visible && (!onlyWhenActive || state != .idle || confirm != nil) }
    @Published public private(set) var burstStart: Double?
    @Published public private(set) var ripple: (point: CGPoint, time: Double)? {
        didSet {}
    }

    public var followPointer = true
    /// Global frame of the visible pill (for click routing), set by the view.
    public var pillRect: CGRect?
    @Published public private(set) var request: Request?
    /// Float the request at the top of the screen (Settings > General).
    @Published public var showsRequest = true

    public var onStop: (() -> Void)?
    public var onConfirm: ((String, Bool) -> Void)?

    var flight: Flight?
    var landing: [(Double, () -> Void)] = []
    var velocity = CGPoint.zero
    var lastAdvance: Double = 0
    var lastStateChange: Double = 0
    var errorStart: Double?
    var stateReset: Double?
    var rawLevel: Double = 0

    public init() {
        let p = Displays.pointer
        pose.tip = CGPoint(x: p.x + Theme.Buddy.restOffset.width, y: p.y + Theme.Buddy.restOffset.height)
    }

    public static var now: Double { CACurrentMediaTime() }

    // MARK: - Commands from the session

    public func setLabel(_ label: String, detail: String? = nil) {
        var s = BuddyState(label: label)
        if s == .listening && !micOpen { s = .idle }  // ready for input, not hearing anything
        set(state: s, text: s == .working ? detail.map { String($0.prefix(28)) } : nil)
    }

    public func set(state s: BuddyState, text: String? = nil) {
        let changed = s != state
        state = s
        labelText = text ?? s.word
        if changed {
            lastStateChange = Self.now
            Announcer.shared.announce(labelText.isEmpty ? String(localized: "Freefall is idle") : String(localized: "Freefall is \(labelText)"))
        }
        errorStart = s == .error ? Self.now : nil
        if s == .done { burstStart = Self.now }
        stateReset = (s == .error || s == .done) ? Self.now + 4 : nil
        if s != .waiting { confirm = nil }
    }

    public func showError(_ text: String) { set(state: .error, text: String(text.prefix(40))) }

    /// What Freefall says goes under the request while one shows, else into the bubble.
    public func say(_ text: String, at t: Double = BuddyModel.now) {
        if showsRequest, var r = request, !r.gone(at: t) {
            r.reply = String(text.prefix(300))
            r.touched = t
            request = r
            return
        }
        bubble = Bubble(text: text, style: .say, start: t)
    }

    /// What the user said in Live: the request at the top (updated in place
    /// while it is still being heard), else the bubble.
    public func transcript(_ text: String, final: Bool = true, at t: Double = BuddyModel.now) {
        guard showsRequest else { bubble = Bubble(text: text, style: .transcript, start: t); return }
        showRequest(text, heard: final, idleLimit: 30, at: t)
    }

    /// The user asked for something: float it at the top. A live utterance
    /// still being heard is updated in place, so the banner does not jump.
    public func showRequest(_ text: String, app: String? = nil, heard: Bool = true, idleLimit: Double = 90,
                            at t: Double = BuddyModel.now, point: CGPoint = Displays.pointer) {
        let words = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300))
        guard !words.isEmpty else { return }
        if var r = request, r.ended == nil, r.text == words {  // the brain echoing what we already show
            r.touched = t
            r.heard = r.heard || heard
            if let app { r.app = app }
            request = r
            return
        }
        if var r = request, !r.heard, r.ended == nil {
            r.text = words
            r.heard = heard
            r.touched = t
            if let app { r.app = app }
            request = r
            return
        }
        request = Request(text: words, app: app, heard: heard, start: t, touched: t, point: point, idleLimit: idleLimit)
    }

    /// The app the current request works in (known once the session picked it).
    public func requestApp(_ name: String?) {
        guard var r = request, r.ended == nil else { return }
        r.app = name
        request = r
    }

    /// Something happened about the request (a label, a step): keep it up.
    public func touchRequest(at t: Double = BuddyModel.now) {
        guard var r = request, r.ended == nil else { return }
        r.touched = t
        request = r
    }

    /// The request finished: it stays a moment with the outcome, then fades.
    public func endRequest(_ outcome: Request.Outcome, at t: Double = BuddyModel.now) {
        guard var r = request, r.ended == nil else { return }
        r.outcome = outcome
        r.ended = t
        r.heard = true
        request = r
    }

    public func requestConfirm(id: String, summary: String, countdown: Double) {
        confirm = Confirm(id: id, summary: summary, total: max(1, countdown), start: Self.now)
        set(state: .waiting)
        Announcer.shared.announce(String(localized: "Freefall wants to \(summary.lowercased()) in \(Int(countdown)) seconds"), high: true)
    }

    public func answerConfirm(_ approved: Bool) {
        guard let c = confirm else { return }
        confirm = nil
        onConfirm?(c.id, approved)
        set(state: approved ? .working : .idle)
    }

    public func hoverConfirm(_ inside: Bool) {
        guard var c = confirm else { return }
        let t = Self.now
        if inside, c.hoverStart == nil { c.hoverStart = t }
        if !inside, let h = c.hoverStart { c.pausedFor += t - h; c.hoverStart = nil }
        confirm = c
    }

    public func setMicLevel(_ level: Double) { rawLevel = min(1, max(0, level)) }

    public func draw(_ i: Ink) { ink.append(i) }

    /// Fly the tip to a global point; `then` runs 50 ms after landing (the click).
    /// `quick`: a short dart, for flights that run alongside an action.
    public func fly(to target: CGPoint, quick: Bool = false, then: (() -> Void)? = nil) {
        let t = Self.now
        if Theme.Motion.reduce {
            pose.tip = target
            flight = nil
            if let then { landing.append((t + 0.15, then)) }
            return
        }
        flight = Flight.plan(from: pose.tip, to: target, at: t, quick: quick)
        if let then, let f = flight { landing.append((f.startTime + f.duration + 0.05, then)) }
    }

    /// Async variant for the executor: returns once the Drop has landed.
    public func flyAndLand(to target: CGPoint) async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { self.fly(to: target) { c.resume() } }
        }
    }

    public func clickRipple(at p: CGPoint) { ripple = (p, Self.now) }

    // MARK: - Frame step

    public func advance(pointer: CGPoint, now t: Double = BuddyModel.now) {
        let dt = lastAdvance == 0 ? 1.0 / 60 : min(0.05, t - lastAdvance)
        lastAdvance = t
        var p = pose
        p.time = t
        // mic level: 40 ms attack, 180 ms release
        let tau = rawLevel > micLevel ? 0.04 : 0.18
        let lv = micLevel + (rawLevel - micLevel) * (1 - exp(-dt / tau))
        if abs(lv - micLevel) > 0.002 { micLevel = lv }

        if let f = flight {
            let pz = f.pose(at: t)
            p.tip = pz.point
            p.tilt = pz.tilt
            p.scale = pz.scale
            p.trail = f.trail(at: t).enumerated().map { TrailDot(id: $0.offset, point: $0.element.0, size: $0.element.1, alpha: $0.element.2) }
            if f.finished(at: t) {
                flight = nil
                p.trail = []
                p.tilt = 0
                p.scale = 1
                clickRipple(at: f.end)
            }
        } else if followPointer && state != .working && state != .waiting {
            // Critically-damped-ish spring toward pointer + rest offset.
            let target = CGPoint(x: pointer.x + Theme.Buddy.restOffset.width, y: pointer.y + Theme.Buddy.restOffset.height)
            let k = 120.0, damp = 2 * sqrt(k) * 0.72
            let ax = k * (target.x - p.tip.x) - damp * velocity.x
            let ay = k * (target.y - p.tip.y) - damp * velocity.y
            velocity = CGPoint(x: velocity.x + ax * dt, y: velocity.y + ay * dt)
            p.tip = CGPoint(x: p.tip.x + velocity.x * dt, y: p.tip.y + velocity.y * dt)
            p.trail = []
        }
        // landing callbacks
        if !landing.isEmpty {
            let due = landing.filter { $0.0 <= t }
            landing.removeAll { $0.0 <= t }
            due.forEach { $0.1() }
        }
        // idle breathing 2 s after the last state change
        if !Theme.Motion.reduce, flight == nil, t - lastStateChange > 2 {
            p.breath = (1 - cos(2 * .pi * (t - lastStateChange - 2) / Theme.Buddy.breathPeriod)) / 2
        } else {
            p.breath = 0
        }
        // error shake: 3 cycles, 6 pt, 0.4 s
        if let e = errorStart, t - e < 0.4, !Theme.Motion.reduce {
            p.shake = 6 * sin((t - e) / 0.4 * 3 * 2 * .pi) * (1 - (t - e) / 0.4)
        } else {
            p.shake = 0
        }
        if let r = stateReset, t > r { stateReset = nil; set(state: .idle, text: "") }
        if let b = bubble, b.expired(at: t) { bubble = nil }
        if let r = request, r.gone(at: t) { request = nil }
        if let c = confirm, c.remaining(at: t) <= 0 { answerConfirm(false) }  // time-out means no
        if ink.contains(where: { $0.until < t }) { ink.removeAll { $0.until < t } }
        if let r = ripple, t - r.time > 0.6 { ripple = nil }
        if let b = burstStart, t - b > 0.7 { burstStart = nil }
        pose = p
    }
}

/// VoiceOver announcements, throttled to one per 1.5 s (high priority skips the throttle).
public final class Announcer {
    public static let shared = Announcer()
    var last: Double = 0
    public func announce(_ text: String, high: Bool = false) {
        let t = CACurrentMediaTime()
        guard high || t - last > 1.5 else { return }
        last = t
        let priority: NSAccessibilityPriorityLevel = high ? .high : .medium
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: priority.rawValue])
    }
}
