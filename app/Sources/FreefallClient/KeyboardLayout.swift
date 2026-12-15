import Carbon
import Foundation
import FreefallCore

/// Maps characters to virtual key codes for the user's current keyboard
/// layout. Virtual key codes are positions, not letters: on AZERTY, code 0 is
/// "q", so `press cmd+a` must not send code 0 blindly (that would be cmd+q).
public final class KeyboardLayout {
    public static let shared = KeyboardLayout()

    private var cache: [String: UInt16] = [:]
    private var layoutID = ""
    private let lock = NSLock()
    private var observer: NSObjectProtocol?

    /// Key code that types `char` (lowercase, no modifiers) on the current
    /// layout, or nil when no single key does. Off the main thread this reads
    /// the table `prime()` made (sessions prime it when they start).
    public func keyCode(for char: String) -> UInt16? {
        if Thread.isMainThread { prime() }
        lock.lock()
        defer { lock.unlock() }
        return cache[char.lowercased()]
    }

    /// Read the current layout and follow layout changes. Text Input Sources
    /// only work on the main thread (macOS 27 traps elsewhere: Freefall
    /// crashed typing in Background mode), so off it this is queued there.
    public func prime() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { self.prime() }
            return
        }
        if observer == nil {
            observer = DistributedNotificationCenter.default().addObserver(
                forName: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String), object: nil, queue: .main
            ) { [weak self] _ in self?.prime() }
        }
        lock.lock()
        defer { lock.unlock() }
        refreshIfNeeded()
    }

    /// Resolve a grammar key name: character keys go through the layout,
    /// named keys (return, tab, arrows, F-keys, modifiers) keep their fixed codes.
    public func resolve(_ key: String) -> UInt16? {
        if key.count == 1 { return keyCode(for: key) }
        return Keys.codes[key]
    }

    /// Main thread only, under `lock`.
    private func refreshIfNeeded() {
        dispatchPrecondition(condition: .onQueue(.main))
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue() else {
            cache.removeAll()
            return
        }
        let id = (TISGetInputSourceProperty(source, kTISPropertyInputSourceID)).map {
            Unmanaged<CFString>.fromOpaque($0).takeUnretainedValue() as String
        } ?? ""
        if id == layoutID, !cache.isEmpty { return }
        layoutID = id
        var table = Self.table(for: source)
        // Korean 2-Set (and other non-Roman layouts) type jamo on every letter
        // key: letters for shortcuts (cmd+a) come from the ASCII-capable layout,
        // as they do for macOS key equivalents.
        if let ascii = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue() {
            for (k, v) in Self.table(for: ascii) where table[k] == nil { table[k] = v }
        }
        cache = table
    }

    static func table(for source: TISInputSource) -> [String: UInt16] {
        guard let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return [:] }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        var out: [String: UInt16] = [:]
        data.withUnsafeBytes { (buf: UnsafeRawBufferPointer) in
            guard let layout = buf.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return }
            for code in UInt16(0)..<UInt16(128) {
                var dead: UInt32 = 0
                var chars = [UniChar](repeating: 0, count: 4)
                var len = 0
                let err = UCKeyTranslate(layout, code, UInt16(kUCKeyActionDown), 0, UInt32(LMGetKbdType()),
                                         OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, chars.count, &len, &chars)
                guard err == noErr, len == 1 else { continue }
                let s = String(utf16CodeUnits: chars, count: len).lowercased()
                // Keep the first (lowest) code for a character; skip control chars.
                if out[s] == nil, let u = s.unicodeScalars.first, u.value >= 0x20 { out[s] = code }
            }
        }
        return out
    }

    public var currentLayoutID: String {
        if Thread.isMainThread { prime() }
        lock.lock()
        defer { lock.unlock() }
        return layoutID
    }
}
