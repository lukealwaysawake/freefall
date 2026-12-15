import Testing
@testable import FreefallCore

@Suite struct TalkKeyTests {
    @Test func defaultIsOptionShiftOnItsOwn() {
        #expect(TalkKey.default.display == "⌥⇧")
        #expect(TalkKey.default.isModifierOnly)
        #expect(TalkKey.default.problem == nil)
        #expect(TalkKey(keyCode: 49, modifiers: [.control]).display == "⌃Space")
        #expect(TalkKey(keyCode: 49, modifiers: [.control]).carbonModifiers == 0x1000)
    }

    @Test func modifiersAloneNeedTwo() {
        let only = TalkKey.modifiersOnly
        #expect(TalkKey(keyCode: only, modifiers: [.shift]).problem == .needsTwoModifiers)
        #expect(TalkKey(keyCode: only, modifiers: [.option]).problem == .needsTwoModifiers)
        #expect(TalkKey(keyCode: only, modifiers: []).problem == .needsTwoModifiers)
        #expect(TalkKey(keyCode: only, modifiers: [.control, .shift]).problem == nil)
        #expect(TalkKey(keyCode: only, modifiers: [.command, .option, .control]).display == "⌃⌥⌘")
        #expect(TalkKey(keyCode: only, modifiers: [.option, .shift]).keyName == "")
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
        #expect(TalkKey(keyCode: 49, modifiers: [.control]).clashesWithSystem(hotkeys))
        #expect(!TalkKey.default.clashesWithSystem(hotkeys))  // ⌥⇧ alone
        #expect(!TalkKey(keyCode: 49, modifiers: [.command]).clashesWithSystem(hotkeys))  // disabled
        #expect(!TalkKey(keyCode: 49, modifiers: [.option]).clashesWithSystem(hotkeys))
        #expect(!TalkKey(keyCode: TalkKey.modifiersOnly, modifiers: [.control]).clashesWithSystem(
            ["1": ["enabled": 1, "value": ["parameters": [65535, 65535, 262144]]]]))  // modifiers alone never clash
    }

    @Test func storedValuesFallBackToTheDefault() {
        #expect(TalkKey.stored(keyCode: nil, modifiers: nil) == .default)
        #expect(TalkKey.stored(keyCode: 0, modifiers: 0) == .default)  // plain A is not allowed
        #expect(TalkKey.stored(keyCode: -1, modifiers: 1) == .default)
        #expect(TalkKey.stored(keyCode: 49, modifiers: 2) == TalkKey(keyCode: 49, modifiers: [.option]))
        #expect(TalkKey.stored(keyCode: 0xFFFF, modifiers: 5) == TalkKey(keyCode: 0xFFFF, modifiers: [.control, .shift]))
        #expect(TalkKey.stored(keyCode: 0xFFFF, modifiers: 4) == .default)  // ⇧ alone is not allowed
        #expect(TalkKey.stored(keyCode: 0x10000, modifiers: 6) == .default)
    }
}

@Suite struct LiveChoiceTests {
    @Test func everyChoiceIsUsableAndNamesItsKey() {
        for c in LiveProviders.choices {
            #expect(LiveProviders.forApp(c.spec) == c.spec)
            #expect(LiveProviders.keyAccount(for: c.spec) == c.keyAccount)
        }
        #expect(LiveProviders.keyAccount(for: "gemini-live:x") == "GEMINI_API_KEY")
        #expect(LiveProviders.keyAccount(for: "OpenAI-Realtime:x") == "OPENAI_API_KEY")
        #expect(LiveProviders.keyAccount(for: "qwen:x") == nil)
        #expect(LiveProviders.keyAccount(for: LiveProviders.claude) == "ANTHROPIC_API_KEY")
        #expect(LiveProviders.textInput(LiveProviders.claude) && LiveProviders.textInput("anthropic:x"))
        #expect(!LiveProviders.textInput(LiveProviders.appDefault) && !LiveProviders.textInput("openai-realtime:x"))
    }
}
