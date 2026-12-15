import Foundation

/// The push-to-talk shortcut: one virtual key code plus modifiers, or
/// modifiers held on their own (⌥⇧). The app stores it in UserDefaults and
/// registers a key combination as a global hot key; modifiers alone are
/// watched with event monitors (see ModifierHold).
public struct TalkKey: Equatable, Sendable {
    public struct Mods: OptionSet, Equatable, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let control = Mods(rawValue: 1)
        public static let option = Mods(rawValue: 2)
        public static let shift = Mods(rawValue: 4)
        public static let command = Mods(rawValue: 8)
        public var count: Int { rawValue.nonzeroBitCount }
    }

    public enum Problem: Equatable, Sendable {
        /// A plain key (or Shift + key) would fire while typing.
        case needsModifier
        /// Esc is the stop key.
        case reserved
        /// One modifier on its own (⇧, ⌥) is held too often for other things.
        case needsTwoModifiers
    }

    public var keyCode: UInt32
    public var modifiers: Mods

    public init(keyCode: UInt32, modifiers: Mods) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    /// Key code meaning "no key": the modifiers are held on their own.
    public static let modifiersOnly: UInt32 = 0xFFFF
    public var isModifierOnly: Bool { keyCode == Self.modifiersOnly }

    /// ⌥⇧ held on its own. (⌃Space, the old default, selects the previous
    /// input source on most Macs, so it rarely reached Freefall.)
    public static let `default` = TalkKey(keyCode: modifiersOnly, modifiers: [.option, .shift])

    static let escape: UInt32 = 53
    static let functionKeys: [UInt32: String] = [
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10",
        103: "F11", 111: "F12", 105: "F13", 107: "F14", 113: "F15", 106: "F16", 64: "F17", 79: "F18", 80: "F19", 90: "F20",
    ]
    static let named: [UInt32: String] = [
        49: "Space", 36: "Return", 48: "Tab", 51: "Delete", 117: "⌦", 53: "Esc",
        123: "←", 124: "→", 125: "↓", 126: "↑", 115: "Home", 119: "End", 116: "Page Up", 121: "Page Down",
        // US-layout characters by key position (the ABC layout most people type with)
        0: "A", 11: "B", 8: "C", 2: "D", 14: "E", 3: "F", 5: "G", 4: "H", 34: "I", 38: "J", 40: "K", 37: "L", 46: "M",
        45: "N", 31: "O", 35: "P", 12: "Q", 15: "R", 1: "S", 17: "T", 32: "U", 9: "V", 13: "W", 7: "X", 16: "Y", 6: "Z",
        29: "0", 18: "1", 19: "2", 20: "3", 21: "4", 23: "5", 22: "6", 26: "7", 28: "8", 25: "9",
        27: "-", 24: "=", 33: "[", 30: "]", 42: "\\", 41: ";", 39: "'", 43: ",", 47: ".", 44: "/", 50: "`",
    ]

    /// Why this combination cannot be the talk key, or nil when it can.
    public var problem: Problem? {
        if isModifierOnly { return modifiers.count >= 2 ? nil : .needsTwoModifiers }
        if keyCode == Self.escape { return .reserved }
        if Self.functionKeys[keyCode] != nil { return nil }  // F-keys never type text
        return modifiers.isDisjoint(with: [.control, .option, .command]) ? .needsModifier : nil
    }

    /// Key name without modifiers ("Space", "K", "F5"; empty for modifiers alone).
    public var keyName: String {
        if isModifierOnly { return "" }
        return Self.functionKeys[keyCode] ?? Self.named[keyCode] ?? "Key \(keyCode)"
    }

    /// Modifier symbols in the order macOS menus use: ⌃⌥⇧⌘.
    public var modifierSymbols: [String] {
        [(Mods.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
            .filter { modifiers.contains($0.0) }.map(\.1)
    }

    /// "⌥⇧", "⌃Space", "⌥⌘K", "F5".
    public var display: String { modifierSymbols.joined() + keyName }

    /// Carbon modifier bits for RegisterEventHotKey (cmdKey, shiftKey, optionKey, controlKey).
    public var carbonModifiers: UInt32 {
        var m: UInt32 = 0
        if modifiers.contains(.command) { m |= 0x0100 }
        if modifiers.contains(.shift) { m |= 0x0200 }
        if modifiers.contains(.option) { m |= 0x0800 }
        if modifiers.contains(.control) { m |= 0x1000 }
        return m
    }

    /// True when an enabled macOS shortcut uses the same keys (⌃Space selects
    /// the previous input source by default, so it never reaches Freefall).
    /// `hotkeys` is AppleSymbolicHotKeys from com.apple.symbolichotkeys.
    public func clashesWithSystem(_ hotkeys: [String: Any]) -> Bool {
        if isModifierOnly { return false }  // macOS shortcuts always include a key
        func int(_ v: Any) -> Int? { (v as? Int) ?? (v as? NSNumber)?.intValue ?? (v as? String).flatMap { Int($0) } }
        for case let entry as [String: Any] in hotkeys.values {
            guard let on = entry["enabled"].flatMap(int), on != 0,
                  let p = (entry["value"] as? [String: Any])?["parameters"] as? [Any], p.count >= 3,
                  let code = int(p[1]), let flags = int(p[2]) else { continue }
            var m: Mods = []
            if flags & 0x40000 != 0 { m.insert(.control) }
            if flags & 0x80000 != 0 { m.insert(.option) }
            if flags & 0x20000 != 0 { m.insert(.shift) }
            if flags & 0x100000 != 0 { m.insert(.command) }
            if code == Int(keyCode) && m == modifiers { return true }
        }
        return false
    }

    /// Read back from UserDefaults integers; anything unusable gives the default.
    public static func stored(keyCode: Int?, modifiers: Int?) -> TalkKey {
        guard let keyCode, let modifiers, (0...0xFFFF).contains(keyCode) else { return .default }
        let k = TalkKey(keyCode: UInt32(keyCode), modifiers: Mods(rawValue: modifiers & 0xF))
        return k.problem == nil ? k : .default
    }
}
