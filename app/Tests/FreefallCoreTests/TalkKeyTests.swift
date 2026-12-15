import Testing
@testable import FreefallCore

@Suite struct TalkKeyTests {
    @Test func defaultIsControlSpace() {
        #expect(TalkKey.default.display == "⌃Space")
        #expect(TalkKey.default.carbonModifiers == 0x1000)
        #expect(TalkKey.default.problem == nil)
    }

    @Test func displayAndCarbonBitsFollowTheModifiers() {
        let k = TalkKey(keyCode: 40, modifiers: [.command, .option, .shift, .control])
        #expect(k.display == "⌃⌥⇧⌘K")
        #expect(k.carbonModifiers == 0x1B00)
        #expect(TalkKey(keyCode: 96, modifiers: []).display == "F5")
    }

    @Test func keysThatWouldFireWhileTypingAreRefused() {
        #expect(TalkKey(keyCode: 0, modifiers: []).problem == .needsModifier)  // A
        #expect(TalkKey(keyCode: 49, modifiers: [.shift]).problem == .needsModifier)  // ⇧Space
        #expect(TalkKey(keyCode: 49, modifiers: [.option]).problem == nil)  // ⌥Space
        #expect(TalkKey(keyCode: 96, modifiers: []).problem == nil)  // F5 alone
        #expect(TalkKey(keyCode: 53, modifiers: [.control]).problem == .reserved)  // Esc is the stop key
    }

    @Test func clashWithAnEnabledMacShortcutIsSeen() {
        // Shapes as `defaults export com.apple.symbolichotkeys` gives them.
        let hotkeys: [String: Any] = [
            "60": ["enabled": true, "value": ["parameters": [32, 49, 262144], "type": "standard"]],  // ⌃Space: input source
            "64": ["enabled": 0, "value": ["parameters": ["65535", "49", "1048576"], "type": "standard"]],  // ⌘Space, off
        ]
        #expect(TalkKey.default.clashesWithSystem(hotkeys))
        #expect(!TalkKey(keyCode: 49, modifiers: [.command]).clashesWithSystem(hotkeys))  // disabled
        #expect(!TalkKey(keyCode: 49, modifiers: [.option]).clashesWithSystem(hotkeys))
    }

    @Test func storedValuesFallBackToTheDefault() {
        #expect(TalkKey.stored(keyCode: nil, modifiers: nil) == .default)
        #expect(TalkKey.stored(keyCode: 0, modifiers: 0) == .default)  // plain A is not allowed
        #expect(TalkKey.stored(keyCode: -1, modifiers: 1) == .default)
        #expect(TalkKey.stored(keyCode: 49, modifiers: 2) == TalkKey(keyCode: 49, modifiers: [.option]))
    }
}
