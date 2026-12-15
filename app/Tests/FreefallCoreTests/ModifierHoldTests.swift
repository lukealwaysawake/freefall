import Testing
@testable import FreefallCore

@Suite struct ModifierHoldTests {
    let os: TalkKey.Mods = [.option, .shift]

    @Test func holdingTheModifiersAloneStartsAndReleasingStops() {
        var h = ModifierHold(target: os)
        #expect(h.flags([.option]) == .none)
        #expect(h.flags(os) == .arm)
        #expect(h.fire() == .start)
        #expect(h.phase == .active)
        #expect(h.flags([.shift]) == .stop)  // let go of ⌥ first
        #expect(h.flags([]) == .none)
        #expect(h.phase == .idle)
        #expect(h.flags(os) == .arm)  // and again
    }

    @Test func aShortcutBeforeTheDelayNeverStarts() {
        var h = ModifierHold(target: os)
        #expect(h.flags(os) == .arm)
        #expect(h.keyDown() == .disarm)  // ⌥⇧K
        #expect(h.fire() == .none)  // the stale timer does nothing
        #expect(h.flags(os) == .none)  // K released, ⌥⇧ still held: no re-arm
        #expect(h.flags([.option]) == .none)
        #expect(h.flags(os) == .none)  // ⇧ again without letting go of ⌥: still the shortcut
        #expect(h.flags([]) == .none)
        #expect(h.flags(os) == .arm)
    }

    @Test func aKeyWhileListeningCancels() {
        var h = ModifierHold(target: os)
        _ = h.flags(os)
        _ = h.fire()
        #expect(h.keyDown() == .cancel)
        #expect(h.flags([.option]) == .none)
        #expect(h.flags([]) == .none)
        #expect(h.phase == .idle)
    }

    @Test func anExtraModifierIsAnotherShortcut() {
        var h = ModifierHold(target: os)
        _ = h.flags(os)
        #expect(h.flags([.option, .shift, .command]) == .disarm)
        #expect(h.flags(os) == .none)  // ⌘ released first: still not a talk hold
        #expect(h.flags([]) == .none)
        _ = h.flags(os)
        _ = h.fire()
        #expect(h.flags([.option, .shift, .control]) == .cancel)
    }

    @Test func releasingEarlyIsNotATalk() {
        var h = ModifierHold(target: os)
        _ = h.flags(os)
        #expect(h.flags([.shift]) == .disarm)
        #expect(h.fire() == .none)
        #expect(h.flags(os) == .arm)  // pressing ⌥ again counts
    }

    @Test func typingWithAModifierHeldBlocksUntilAllAreUp() {
        var h = ModifierHold(target: os)
        _ = h.flags([.shift])
        #expect(h.keyDown() == .none)  // ⇧A while typing
        #expect(h.flags(os) == .none)  // then ⌥ joins: not a talk hold
        #expect(h.fire() == .none)
        #expect(h.flags([]) == .none)
        #expect(h.flags(os) == .arm)
        #expect(h.keyDown() == .disarm)
    }
}
