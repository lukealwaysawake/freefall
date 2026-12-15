import AppKit
import FreefallClient
import FreefallCore
import SwiftUI

/// Settings: 700 x 520, sidebar + grouped forms.
struct SettingsView: View {
    enum Pane: String, CaseIterable, Identifiable {
        case general = "General", voice = "Voice", models = "Models", safety = "Safety", shortcuts = "Shortcuts", privacy = "Privacy", about = "About"
        var id: String { rawValue }
        var icon: (String, Color) {
            switch self {
            case .general: return ("gearshape.fill", .gray)
            case .voice: return ("mic.fill", P.canopy)
            case .models: return ("cpu", P.sky)
            case .safety: return ("shield.fill", P.hold)
            case .shortcuts: return ("command", .gray)
            case .privacy: return ("lock.fill", P.landed)
            case .about: return ("info", .gray)
            }
        }
    }

    @ObservedObject var state: AppState
    /// `-settingsPane Voice` on the command line opens that pane (screenshots).
    @State var pane: Pane? = Pane(rawValue: UserDefaults.standard.string(forKey: "settingsPane") ?? "") ?? .general

    var body: some View {
        NavigationSplitView {
            List(Pane.allCases, selection: $pane) { p in
                Label {
                    Text(LocalizedStringKey(p.rawValue)).font(T.body)
                } icon: {
                    Image(systemName: p.icon.0).font(.system(size: 10, weight: .semibold)).foregroundStyle(.white)
                        .frame(width: 20, height: 20)
                        .background(RoundedRectangle(cornerRadius: 5).fill(p.icon.1.opacity(0.85)))
                }
                .tag(p)
            }
            .navigationSplitViewColumnWidth(170)
        } detail: {
            Group {
                switch pane ?? .general {
                case .general: general
                case .models: models
                case .safety: safety
                case .privacy: privacy
                case .shortcuts: shortcuts
                case .voice: voice
                case .about: about
                }
            }
            .formStyle(.grouped)
            .toggleStyle(CanopySwitch())
            .safeAreaInset(edge: .top, spacing: 0) {
                Text(LocalizedStringKey((pane ?? .general).rawValue)).font(T.title).foregroundStyle(P.ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20).padding(.top, 14)
            }
        }
        .tint(P.canopy)
        .frame(width: 700, height: 520)
    }

    var general: some View {
        Form {
            Section(header: FormHeader("Behaviour")) {
                LabeledContent("Input mode") {
                    ModeSegments(mode: $state.mode, driveAllowed: state.driveConsent).frame(width: 250)
                }
                Toggle(isOn: $state.pinApp) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Work only in the app I ask about")
                        Text("In Background mode Freefall sees and moves only in the app you were using when you asked, or the app you name. Keep using everything else meanwhile. Turn off for tasks that go across apps.")
                            .font(T.callout).foregroundStyle(P.ink2)
                    }
                }
                .disabled(state.mode != .background)
                Toggle("Float my request at the top of the screen", isOn: $state.showRequest)
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text("Speed")
                        Spacer()
                        Text("Careful").font(T.caption).foregroundStyle(P.ink3)
                        Slider(value: $state.speed, in: 0...1, step: 0.5).frame(width: 150)
                        Text("Fast").font(T.caption).foregroundStyle(P.ink3)
                    }
                    Text("Careful waits for the screen to settle after every step.").font(T.callout).foregroundStyle(P.ink2)
                }
                Toggle("Show the buddy", isOn: $state.showBuddy)
                Toggle(isOn: $state.buddyOnlyWhenActive) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Only while I talk or a task runs")
                        Text("Hidden when idle. Hold \(state.talkKey.display) to bring it up.").font(T.callout).foregroundStyle(P.ink2)
                    }
                }
                .disabled(!state.showBuddy)
                Toggle("Follow my cursor when idle", isOn: $state.followCursor)
                    .disabled(!state.showBuddy || state.buddyOnlyWhenActive)
            }
            languageSection
            safetySection
            brainSection
        }
    }

    var languageSection: some View {
        Section(header: FormHeader("Language")) {
            Picker("Language", selection: $state.language) {
                Text("System").tag("system")
                Text(verbatim: "한국어").tag("ko")
                Text(verbatim: "English").tag("en")
            }
            if state.language != state.launchLanguage {
                LabeledContent {
                    Button("Restart now") { AppDelegate.relaunch() }
                } label: {
                    Text("Applies after Freefall restarts.").font(T.callout).foregroundStyle(P.ink2)
                }
            }
        }
    }

    var safetySection: some View {
        Section(header: FormHeader("Safety")) {
            Toggle("Confirm before sending, deleting or paying", isOn: $state.confirmRisky)
            Stepper(value: $state.countdown, in: 1...10) {
                HStack { Text("Countdown"); Spacer(); Text("\(state.countdown) s").font(T.mono.monospacedDigit()).foregroundStyle(P.ink2) }
            }
            Toggle(isOn: $state.driveConsent) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Allow Drive mode")
                    Text("Drive uses your real mouse and keyboard. Press Esc twice to stop.").font(T.callout).foregroundStyle(P.ink2)
                }
            }
            LabeledContent("Stop") { Text("Esc twice, always on").foregroundStyle(P.ink2) }
        }
    }

    var brainSection: some View {
        Section(header: FormHeader("Brain")) {
            LabeledContent("Brain") {
                HStack(spacing: 8) {
                    statusDot
                    TextField("", text: $state.brainURL).font(T.mono).textFieldStyle(.roundedBorder).frame(width: 230)
                    if case .unreachable = state.status { Button("Retry") { state.connect() } }
                }
            }
            if let note = state.brainNote {
                Text(note).font(T.callout).foregroundStyle(P.ink2).textSelection(.enabled)
            }
            Toggle(isOn: $state.autoStartBrain) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Start the brain automatically")
                    Text("When nothing answers at a local brain URL, Freefall starts one with your model and keys.")
                        .font(T.callout).foregroundStyle(P.ink2)
                }
            }
            LabeledContent("Provider and model") {
                HStack {
                    Picker("", selection: Binding(get: { state.provider }, set: { name in
                        state.provider = name
                        state.model = BrainLaunch.provider(named: name).defaultModel
                        state.brainSettingsChanged()
                    })) {
                        ForEach(BrainLaunch.providers, id: \.name) { Text($0.name).tag($0.name) }
                    }.labelsHidden().frame(width: 110)
                    TextField("", text: $state.model).font(T.mono).textFieldStyle(.roundedBorder).frame(width: 130)
                        .onSubmit { state.brainSettingsChanged() }
                }
            }
        }
    }

    var statusDot: some View {
        let (text, color): (String, Color) = {
            switch state.status {
            case .connected: return (String(localized: "Connected"), P.landed)
            case .connecting: return (String(localized: "Connecting"), P.hold)
            case .unreachable: return (String(localized: "Not reachable"), P.cutaway)
            case .off: return (String(localized: "Not connected"), P.ink3)
            }
        }()
        return HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(text).font(T.caption).foregroundStyle(P.ink2)
        }
    }

    @State var speechAsked = false
    @State var keyDraft = ""
    @State var keyAccount = "OPENAI_API_KEY"
    @State var keySaved = false
    @State var replacing = false
    @State var saveFailed = false

    var models: some View {
        Form {
            brainSection
            Section(header: FormHeader("API keys")) {
                Picker("Key", selection: $keyAccount) {
                    ForEach(BrainLaunch.keyAccounts, id: \.self) { Text($0).font(T.mono) }
                }
                .onChange(of: keyAccount) { _, _ in
                    replacing = false
                    saveFailed = false
                    keyDraft = ""
                }
                if KeychainStore.has(account: keyAccount) && !replacing {
                    LabeledContent("Saved in Keychain") {
                        Button("Replace") { replacing = true }
                    }
                } else {
                    HStack {
                        SecureField("Paste the key", text: $keyDraft)
                        Button("Save") {
                            saveFailed = !KeychainStore.save(keyDraft.trimmingCharacters(in: .whitespacesAndNewlines), account: keyAccount)
                            guard !saveFailed else { return }
                            replacing = false
                            keyDraft = ""
                            keySaved.toggle()
                            state.brainSettingsChanged()
                        }.disabled(keyDraft.isEmpty)
                    }
                }
                if saveFailed { Text("Could not save to Keychain. Try again.").foregroundStyle(.red) }
                if keyAccount == BrainLaunch.checkerKeyAccount {
                    Text("Optional. With a TypeSafe key, Freefall asks Jev whether a task is done (about 0.25 s), sending it the screenshot of the app it works in and your request, instead of spending another model turn on it. The safety check stays on this Mac.")
                        .font(T.callout).foregroundStyle(P.ink2)
                }
                Text("Keys stay in your login Keychain. Freefall hands the selected model's key (and the OpenAI key, for voice, and the TypeSafe key, for done checks) only to the brain it starts on this Mac, as that process's environment: never over the network, never to files or logs. Saving a key or changing the model restarts that brain. A brain you start yourself, or a remote one, uses its own environment.")
                    .font(T.callout).foregroundStyle(P.ink2)
            }
            .id(keySaved)
        }
    }

    var safety: some View { Form { safetySection } }

    var privacy: some View {
        Form {
            Section(header: FormHeader("What the model sees")) {
                Toggle("Let the model see Freefall", isOn: $state.letModelSeeFreefall)
                Text("Off: the buddy, pills and popover are hidden from screen capture.").font(T.callout).foregroundStyle(P.ink2)
            }
            Section(header: FormHeader("Permissions")) {
                permissionRow("Screen Recording", CGPreflightScreenCaptureAccess(), "Privacy_ScreenCapture")
                permissionRow("Accessibility", AXIsProcessTrusted(), "Privacy_Accessibility")
                permissionRow("Microphone", MicStreamer.permission == .authorized, "Privacy_Microphone")
            }
        }
    }

    func permissionRow(_ name: LocalizedStringKey, _ ok: Bool, _ pane: String) -> some View {
        LabeledContent(name) {
            HStack {
                Image(systemName: ok ? "checkmark.circle.fill" : "circle").foregroundStyle(ok ? P.landed : P.ink3)
                Button("Open") { PermissionsModel.open(pane) }
            }
        }
    }

    var shortcuts: some View {
        Form {
            Section(header: FormHeader("Keys")) {
                LabeledContent("Push to talk") { TalkKeyRecorder(state: state) }
                if let problem = state.talkKeyProblem {
                    Text(problem).font(T.callout).foregroundStyle(P.cutaway)
                }
                LabeledContent("Stop everything") { Keycap(text: "Esc Esc") }
                LabeledContent("Confirm / cancel") { HStack { Keycap(text: "Return"); Keycap(text: "Esc") } }
            }
        }
    }

    var voice: some View {
        Form {
            Section(header: FormHeader("Voice")) {
                LabeledContent("Microphone") { Text("System default").foregroundStyle(P.ink2) }
                LabeledContent("Format") { Text("24 kHz mono, 40 ms chunks").font(T.mono).foregroundStyle(P.ink2) }
                Text("The microphone opens only while you hold \(state.talkKey.display).").font(T.callout).foregroundStyle(P.ink2)
            }
            Section(header: FormHeader("Speech recognition")) {
                Toggle("Recognize speech on this Mac", isOn: $state.localSpeech)
                if state.localSpeech {
                    Picker("Language", selection: $state.speechLanguage) {
                        Text(verbatim: "한국어").tag("ko-KR")
                        Text(verbatim: "English").tag("en-US")
                    }
                    LabeledContent("Permission") {
                        switch LocalSpeech.status {
                        case .authorized: Text("Allowed").foregroundStyle(P.ink2)
                        case .notDetermined: Button("Allow") { LocalSpeech.requestAccess { _ in speechAsked.toggle() } }
                        default: Button("Open") { PermissionsModel.open("Privacy_SpeechRecognition") }
                        }
                    }
                    .id(speechAsked)
                }
                Text(state.localSpeech
                     ? String(localized: "Apple's on-device recognizer turns your voice into text here: the audio never leaves this Mac and needs no key. Only the text goes to the model.")
                     : String(localized: "The brain transcribes your voice with its speech-to-text service (an OpenAI key by default)."))
                    .font(T.callout).foregroundStyle(P.ink2)
            }
            Section(header: FormHeader("Live")) {
                Picker("Live model", selection: Binding(get: { state.liveProvider }, set: { v in
                    guard v != state.liveProvider else { return }
                    state.liveProvider = v
                    state.brainSettingsChanged()  // the brain gets the new provider's key at start
                })) {
                    ForEach(LiveProviders.choices, id: \.spec) { Text($0.name).tag($0.spec) }
                    if !LiveProviders.choices.contains(where: { $0.spec == state.liveProvider }) {
                        Text(verbatim: state.liveProvider).tag(state.liveProvider)
                    }
                }
                if let account = LiveProviders.keyAccount(for: state.liveProvider) {
                    LabeledContent(account) {
                        if KeychainStore.has(account: account) {
                            Text("Saved in Keychain").foregroundStyle(P.ink2)
                        } else {
                            Button("Add the key") { pane = .models; keyAccount = account }
                        }
                    }
                    .font(T.callout)
                }
                Text(LiveProviders.textInput(state.liveProvider)
                     ? String(localized: "Claude has no realtime voice, so Freefall recognizes your speech on this Mac and reads Claude's replies aloud with a macOS voice. Only the words and screenshots go to Anthropic. Uses your Anthropic key.")
                     : String(localized: "Live streams your voice and screen to this provider while it is on."))
                    .font(T.callout).foregroundStyle(P.ink2)
            }
        }
    }

    var about: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    DropMark(size: 36)
                    VStack(alignment: .leading) {
                        Text("Freefall").font(T.title)
                        Text("Version \(Freefall.version). Open source, model-agnostic.").font(T.callout).foregroundStyle(P.ink2)
                    }
                }
            }
        }
    }
}

/// Click, then press the new keys (or press and release modifiers alone, like
/// ⌥⇧). Esc cancels. The talk key is off while it listens, so pressing the
/// current shortcut records it instead of talking.
struct TalkKeyRecorder: View {
    @ObservedObject var state: AppState
    @State var monitors: [Any] = []
    @State var problem: String?

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            HStack(spacing: 8) {
                Button {
                    state.recordingShortcut ? stop() : start()
                } label: {
                    if state.recordingShortcut {
                        Text("Press the new keys…").font(T.callout).foregroundStyle(P.canopy)
                    } else {
                        Text(verbatim: state.talkKey.display).font(T.mono)
                    }
                }
                .help(Text("Click, then press the keys you want, or press and release modifiers alone (like ⌥⇧). Esc cancels."))
                if state.talkKey != .default && !state.recordingShortcut {
                    Button("Reset") { state.talkKey = .default }
                }
            }
            if let problem { Text(problem).font(T.caption).foregroundStyle(P.cutaway) }
        }
        .onDisappear { stop() }
    }

    func start() {
        problem = nil
        state.recordingShortcut = true
        var peak: TalkKey.Mods = []  // modifiers held together since the last full release
        monitors = [
            NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
                let mods = TalkKey.Mods(e.modifierFlags)
                if e.keyCode == 53 && mods.isEmpty { stop(); return nil }  // Esc: keep the old keys
                peak = []
                take(TalkKey(keyCode: UInt32(e.keyCode), modifiers: mods))
                return nil  // the keys are for the recorder, not the window
            },
            // Modifiers pressed and released with no other key: ⌥⇧ on its own.
            NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { e in
                let mods = TalkKey.Mods(e.modifierFlags)
                if mods.isEmpty {
                    if !peak.isEmpty { take(TalkKey(keyCode: TalkKey.modifiersOnly, modifiers: peak)) }
                    peak = []
                } else {
                    peak.formUnion(mods)
                }
                return e
            },
        ].compactMap { $0 }
    }

    func take(_ k: TalkKey) {
        switch k.problem {
        case .needsModifier?: problem = String(localized: "Add ⌃, ⌥ or ⌘, use an F-key, or hold two modifiers on their own (like ⌥⇧).")
        case .needsTwoModifiers?: problem = String(localized: "On their own, hold at least two modifiers (like ⌥⇧).")
        case .reserved?: problem = String(localized: "Esc is the stop key. Pick other keys.")
        case nil:
            state.talkKey = k
            stop()
        }
    }

    func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        if state.recordingShortcut { state.recordingShortcut = false }
    }
}

extension TalkKey.Mods {
    init(_ flags: NSEvent.ModifierFlags) {
        var m: TalkKey.Mods = []
        if flags.contains(.control) { m.insert(.control) }
        if flags.contains(.option) { m.insert(.option) }
        if flags.contains(.shift) { m.insert(.shift) }
        if flags.contains(.command) { m.insert(.command) }
        self = m
    }
}
