import Foundation

/// Push to talk on modifiers alone (⌥⇧). The modifiers must be held on their
/// own for `delay` before the mic opens, so ⌥⇧K and other shortcuts never
/// start listening; a key pressed while listening cancels instead of sending.
/// The app feeds it flagsChanged and keyDown events and runs the action each
/// call returns (`arm` asks for `fire()` after `delay`).
public struct ModifierHold: Equatable, Sendable {
    public enum Action: Equatable, Sendable { case none, arm, disarm, start, stop, cancel }
    public enum Phase: Equatable, Sendable { case idle, armed, active, spoiled }

    public static let delay: TimeInterval = 0.2

    public let target: TalkKey.Mods
    public private(set) var phase: Phase = .idle
    private var held: TalkKey.Mods = []

    public init(target: TalkKey.Mods) { self.target = target }

    /// The modifiers now held changed.
    public mutating func flags(_ now: TalkKey.Mods) -> Action {
        held = now
        switch phase {
        case .idle:
            if now == target { phase = .armed; return .arm }
            return .none
        case .armed:
            if now == target { return .none }
            // Let go of one: start over. Added another (⌥⇧⌘): a shortcut, wait for a full release.
            phase = now.isSubset(of: target) ? .idle : .spoiled
            return .disarm
        case .active:
            if now == target { return .none }
            if now.isSubset(of: target) { phase = .idle; return .stop }
            phase = .spoiled
            return .cancel
        case .spoiled:
            if now.isEmpty { phase = .idle }
            return .none
        }
    }

    /// Any other key went down.
    public mutating func keyDown() -> Action {
        switch phase {
        case .idle:
            if !held.isEmpty { phase = .spoiled }  // ⇧ while typing, ⌥⇧⌘K: not a talk hold
            return .none
        case .armed: phase = .spoiled; return .disarm
        case .active: phase = .spoiled; return .cancel
        case .spoiled: return .none
        }
    }

    /// `delay` passed since `arm`.
    public mutating func fire() -> Action {
        guard phase == .armed else { return .none }
        phase = .active
        return .start
    }
}
