import AppKit
import Carbon
import FreefallClient
import FreefallCore
import SwiftUI

// Freefall: menu-bar app. The Drop lives on screen; this shell is the quiet
// utility around it (popover, onboarding, settings, history).
//
//   Freefall.app                      normal launch
//   FreefallApp --import-key NAME < file   save one API key (Settings > Models names) from stdin
//   FreefallApp --shot popover|onboarding|settings|history [--theme light|dark] [--frame-file PATH]
//                                     render one window with sample data for screenshots
//                                     (no brain connection, no microphone, no prompts)

final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    let state = AppState.shared
    var statusItem: NSStatusItem?
    let popover = NSPopover()
    var windows: [String: NSWindow] = [:]
    var hotkey: Hotkey?
    var modifierKey: ModifierTalkKey?
    var labelObserver: Any?
    var talkKeyObserver: Any?

    func applicationDidFinishLaunching(_ n: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = StatusIcon.image(running: false)
        item.button?.target = self
        item.button?.action = #selector(togglePopover)
        item.button?.setAccessibilityLabel("Freefall")
        statusItem = item

        popover.behavior = .transient
        popover.delegate = self
        popover.contentViewController = NSHostingController(rootView: PopoverView(
            state: state, openSettings: { [weak self] in self?.show("settings") }, openHistory: { [weak self] in self?.show("history") }))

        state.overlay.model.visible = state.showBuddy
        state.overlay.model.followPointer = state.followCursor
        state.overlay.model.onlyWhenActive = state.buddyOnlyWhenActive
        state.overlay.model.showsRequest = state.showRequest
        state.overlay.show()
        // End-to-end checks: `-qaAsk "words" -qaTarget AppName` on the command
        // line only (never read from saved defaults) asks once, as if typed in
        // the popover, and only when the request would work in that app.
        let args = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        if let q = args["qaAsk"] as? String, let want = args["qaTarget"] as? String {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                guard let self, self.state.pickTarget(for: q)?.app.name == want else { NSLog("Freefall: qaAsk skipped, target is not %@", want); return }
                self.state.ask(q)
            }
        }
        labelObserver = state.$label.sink { [weak self] s in
            self?.statusItem?.button?.image = StatusIcon.image(running: s != .idle)
            self?.statusItem?.button?.setAccessibilityLabel(s == .idle ? "Freefall" : "Freefall, \(s.word)")
        }

        // Re-register whenever the shortcut changes; off while the recorder listens for keys.
        talkKeyObserver = state.$talkKey.combineLatest(state.$recordingShortcut).sink { [weak self] key, recording in
            self?.registerTalkKey(key, paused: recording)
        }
        if !state.onboarded { show("onboarding") } else { state.connect(); show("home") }
    }

    /// Opening the app again (Finder, Spotlight) while it runs. The menu bar
    /// icon can be out of sight (a full-screen Space hides the menu bar, the
    /// notch can cover it), so a window is the reliable way back in.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        show(state.onboarded ? "home" : "onboarding")
        return false
    }

    func registerTalkKey(_ key: TalkKey, paused: Bool) {
        hotkey = nil  // unregister the old one first
        modifierKey = nil
        guard !paused else { return }
        if key.isModifierOnly {
            let mk = ModifierTalkKey(key.modifiers, start: { [weak self] in self?.state.startListening() },
                                     stop: { [weak self] in self?.state.stopListening() },
                                     cancel: { [weak self] in self?.state.cancelListening() },
                                     trusted: { [weak self] in self?.registerTalkKey(key, paused: false) })
            modifierKey = mk
            // Watching other apps' keys needs Accessibility; without it only Freefall's own windows see ⌥⇧.
            state.talkKeyProblem = mk.trusted ? nil
                : String(localized: "\(key.display) on its own needs Accessibility. Turn on Freefall in System Settings > Privacy & Security > Accessibility.")
            NSLog("Freefall: talk key %@ %@", key.display, mk.trusted ? "watched" : "waiting for Accessibility")
            return
        }
        let hk = Hotkey(keyCode: key.keyCode, modifiers: key.carbonModifiers,
                        down: { [weak self] in self?.state.startListening() },
                        up: { [weak self] in self?.state.stopListening() })
        hotkey = hk.registered ? hk : nil
        let system = UserDefaults(suiteName: "com.apple.symbolichotkeys")?.dictionary(forKey: "AppleSymbolicHotKeys") ?? [:]
        state.talkKeyProblem = !hk.registered ? String(localized: "Another app already uses \(key.display). Pick other keys.")
            : key.clashesWithSystem(system) ? String(localized: "macOS already uses \(key.display) (for example to switch input sources). Pick other keys in Settings > Shortcuts.")
            : nil
        NSLog("Freefall: talk key %@ %@", key.display, hk.registered ? "registered" : "not registered")
    }

    func applicationWillTerminate(_ n: Notification) {
        state.session?.close()
        state.brain.stop()  // only stops a brain this app started
    }

    @objc func togglePopover() {
        guard let b = statusItem?.button else { return }
        if popover.isShown { popover.performClose(nil) } else { popover.show(relativeTo: b.bounds, of: b, preferredEdge: .minY) }
    }

    /// Quit and open this app again (a language change applies at launch).
    static func relaunch() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; /usr/bin/open \"$0\"",
                       Bundle.main.bundlePath, String(ProcessInfo.processInfo.processIdentifier)]
        try? p.run()
        NSApp.terminate(nil)
    }

    func show(_ name: String) {
        popover.performClose(nil)
        if let w = windows[name] {
            w.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let w = AppWindows.make(name, state: state, onboardingDone: { [weak self] in
            self?.windows[name]?.close()
            self?.state.connect()
        }, open: { [weak self] in self?.show($0) })
        w.isReleasedWhenClosed = false
        w.center()
        windows[name] = w
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

enum AppWindows {
    static func make(_ name: String, state: AppState, onboardingDone: @escaping () -> Void = {},
                     open: @escaping (String) -> Void = { _ in }) -> NSWindow {
        let view: AnyView
        var style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable]
        var title = "Freefall"
        switch name {
        case "onboarding":
            view = AnyView(OnboardingView(state: state, finish: onboardingDone))
            style.insert(.fullSizeContentView)
        case "settings":
            view = AnyView(SettingsView(state: state))
            title = "Settings"
            style.insert(.fullSizeContentView)
        case "history":
            view = AnyView(HistoryView(state: state))
            title = "History"
            style.insert(.fullSizeContentView)
        default:
            view = AnyView(PopoverView(state: state, openSettings: { open("settings") }, openHistory: { open("history") })
                .background(.regularMaterial))
        }
        let host = NSHostingController(rootView: view)
        let w = NSWindow(contentViewController: host)
        w.styleMask = style
        w.title = title
        if name == "onboarding" {
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
        }
        if name == "settings" || name == "history" {
            // Quiet chrome like the mock: no visible title, content runs under the bar.
            w.titleVisibility = .hidden
            w.titlebarAppearsTransparent = true
        }
        return w
    }
}

/// Menu-bar icon: Drop outline as a template image, plus a canopy dot while a task runs.
enum StatusIcon {
    static func image(running: Bool) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let img = NSImage(size: size, flipped: true) { _ in
            let k: CGFloat = 14 / 28
            let p = NSBezierPath()
            func pt(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: 2 + x * k, y: 2 + y * k) }
            p.move(to: pt(3, 3))
            p.line(to: pt(18.43, 7.34))
            p.appendArc(withCenter: pt(16, 16), radius: 9 * k, startAngle: atan2(7.34 - 16, 18.43 - 16) * 180 / .pi,
                        endAngle: atan2(18.43 - 16, 7.34 - 16) * 180 / .pi, clockwise: false)
            p.close()
            p.lineWidth = 1.4
            NSColor.black.setStroke()
            p.stroke()
            if running {
                NSColor(srgbRed: 1, green: 0.384, blue: 0.2, alpha: 1).setFill()
                NSBezierPath(ovalIn: NSRect(x: 13, y: 13, width: 4, height: 4)).fill()
            }
            return true
        }
        img.isTemplate = !running
        return img
    }
}

/// Global hotkey with press and release (push to talk), via Carbon.
final class Hotkey {
    var ref: EventHotKeyRef?
    var handler: EventHandlerRef?
    /// False when the system refused the combination (another app holds it).
    private(set) var registered = false
    let down: () -> Void
    let up: () -> Void

    init(keyCode: UInt32, modifiers: UInt32, down: @escaping () -> Void, up: @escaping () -> Void) {
        self.down = down
        self.up = up
        var types = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                     EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
        let me = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, data in
            guard let data, let event else { return noErr }
            let hk = Unmanaged<Hotkey>.fromOpaque(data).takeUnretainedValue()
            if GetEventKind(event) == UInt32(kEventHotKeyPressed) { hk.down() } else { hk.up() }
            return noErr
        }, 2, &types, me, &handler)
        registered = RegisterEventHotKey(keyCode, modifiers, EventHotKeyID(signature: OSType(0x4646_4C4C), id: 1),
                                         GetApplicationEventTarget(), 0, &ref) == noErr && ref != nil
    }

    deinit {
        if let ref { UnregisterEventHotKey(ref) }
        if let handler { RemoveEventHandler(handler) }
    }
}

/// Push to talk on modifiers alone (⌥⇧): flagsChanged and keyDown monitors
/// drive a ModifierHold. Global monitors only see other apps' keys with
/// Accessibility, so without it this polls for the grant and calls `trusted`.
final class ModifierTalkKey {
    var hold: ModifierHold
    var monitors: [Any] = []
    var timer: DispatchWorkItem?
    var watch: Timer?
    let trusted: Bool
    let start: () -> Void, stop: () -> Void, cancel: () -> Void

    init(_ mods: TalkKey.Mods, start: @escaping () -> Void, stop: @escaping () -> Void,
         cancel: @escaping () -> Void, trusted onTrusted: @escaping () -> Void) {
        hold = ModifierHold(target: mods)
        self.start = start
        self.stop = stop
        self.cancel = cancel
        trusted = AXIsProcessTrusted()
        let flags: (NSEvent) -> Void = { [weak self] e in self?.run { $0.flags(TalkKey.Mods(e.modifierFlags)) } }
        let key: (NSEvent) -> Void = { [weak self] _ in self?.run { $0.keyDown() } }
        monitors = [
            NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: flags),
            NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: key),
            NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { flags($0); return $0 },
            NSEvent.addLocalMonitorForEvents(matching: .keyDown) { key($0); return $0 },
        ].compactMap { $0 }
        if !trusted {
            watch = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { t in
                guard AXIsProcessTrusted() else { return }
                t.invalidate()
                DispatchQueue.main.async(execute: onTrusted)  // re-add the monitors now that they can see
            }
        }
    }

    func run(_ step: (inout ModifierHold) -> ModifierHold.Action) {
        switch step(&hold) {
        case .none: break
        case .arm:
            timer?.cancel()
            let w = DispatchWorkItem { [weak self] in self?.run { $0.fire() } }
            timer = w
            DispatchQueue.main.asyncAfter(deadline: .now() + ModifierHold.delay, execute: w)
        case .disarm: timer?.cancel(); timer = nil
        case .start:
            start()
            check()
        case .stop: stop()
        case .cancel: cancel()
        }
    }

    /// While talking, compare with the live modifier state now and then: a
    /// release can go unseen (a password field turns global key events off),
    /// and the mic must not stay open.
    func check() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, self.hold.phase == .active else { return }
            let f = CGEventSource.flagsState(.combinedSessionState)
            var now: TalkKey.Mods = []
            if f.contains(.maskControl) { now.insert(.control) }
            if f.contains(.maskAlternate) { now.insert(.option) }
            if f.contains(.maskShift) { now.insert(.shift) }
            if f.contains(.maskCommand) { now.insert(.command) }
            self.run { $0.flags(now) }
            self.check()
        }
    }

    deinit {
        monitors.forEach(NSEvent.removeMonitor)
        timer?.cancel()
        watch?.invalidate()
        if hold.phase == .active { cancel() }
    }
}

// MARK: - Entry

let argv = CommandLine.arguments
let app = NSApplication.shared
if let i = argv.firstIndex(of: "--import-key"), i + 1 < argv.count {
    // `Freefall --import-key TYPESAFE_API_KEY < file`: save a key from stdin
    // into the Keychain as Freefall itself, so the value never appears in a
    // command line and Freefall can read it back without a Keychain prompt.
    let account = argv[i + 1]
    guard BrainLaunch.keyAccounts.contains(account) else {
        FileHandle.standardError.write(Data("unknown key \(account); known: \(BrainLaunch.keyAccounts.joined(separator: ", "))\n".utf8))
        exit(2)
    }
    let raw = String(decoding: FileHandle.standardInput.readDataToEndOfFile().prefix(8192), as: UTF8.self)
    let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !value.isEmpty, !value.contains(where: \.isNewline), value.count <= 4096 else {
        FileHandle.standardError.write(Data("expected one key on stdin\n".utf8))
        exit(2)
    }
    guard KeychainStore.save(value, account: account) else {
        FileHandle.standardError.write(Data("could not save \(account) to the Keychain\n".utf8))
        exit(1)
    }
    print("saved \(account) in the Keychain")
    exit(0)
} else if let i = argv.firstIndex(of: "--shot"), i + 1 < argv.count {
    Shots.run(name: argv[i + 1], argv: argv)
} else {
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() }
}
