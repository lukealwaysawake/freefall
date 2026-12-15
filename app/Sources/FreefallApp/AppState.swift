import AppKit
import AVFoundation
import Combine
import FreefallClient
import FreefallCore
import Security

/// One executed line and its six clocks (ms), for the popover and History.
struct Step: Identifiable, Codable, Equatable {
    enum Status: String, Codable { case done, active, waiting, todo, failed }
    var id: String  // cmd_id
    var line: String
    var text: String  // plain words: "Typed \"Jev\""
    var status: Status
    var ok = true
    var via = ""
    var see: Double?, send: Double?, think: Double?, act: Double?, app: Double?, check: Double?
    var waitedMs: Double?  // confirmation wait inside Act
    var totalMs: Double { [see, send, think, act, app, check].compactMap { $0 }.reduce(0, +) }
}

struct TaskRecord: Identifiable, Codable, Equatable {
    var id: String
    var title: String
    var state: String  // active | queued | done | stopped
    var started: Date
    var ended: Date?
    var mode: String
    var notes: [String] = []
    var steps: [Step] = []
    var duration: Double { (ended ?? Date()).timeIntervalSince(started) }
    var landed: Bool { state == "done" }
}

enum ConnectionStatus: Equatable { case off, connecting, connected, unreachable(String) }

/// App-wide state. Settings persist in UserDefaults, history in Application
/// Support, API keys in the Keychain (never in files).
final class AppState: ObservableObject {
    static let shared = AppState()

    @Published var mode: InputMode {
        didSet {
            defaults.set(mode.rawValue, forKey: "mode")
            if mode != oldValue, let active = session {
                active.close()
                session = nil
                status = .off
            }
        }
    }
    @Published var brainURL: String { didSet { defaults.set(brainURL, forKey: "brainURL") } }
    @Published var provider: String { didSet { defaults.set(provider, forKey: "provider") } }
    @Published var model: String { didSet { defaults.set(model, forKey: "model") } }
    @Published var driveConsent: Bool { didSet { defaults.set(driveConsent, forKey: "driveConsent"); if !driveConsent && mode == .drive { mode = .background } } }
    @Published var confirmRisky: Bool { didSet { defaults.set(confirmRisky, forKey: "confirmRisky") } }
    @Published var countdown: Int { didSet { defaults.set(countdown, forKey: "countdown") } }
    @Published var showBuddy: Bool { didSet { defaults.set(showBuddy, forKey: "showBuddy"); overlay.model.visible = showBuddy } }
    @Published var followCursor: Bool { didSet { defaults.set(followCursor, forKey: "followCursor"); overlay.model.followPointer = followCursor } }
    /// Draw the buddy only while the talk key is held or a task runs.
    @Published var buddyOnlyWhenActive: Bool {
        didSet { defaults.set(buddyOnlyWhenActive, forKey: "buddyOnlyWhenActive"); overlay.model.onlyWhenActive = buddyOnlyWhenActive }
    }
    /// Push-to-talk shortcut; the app delegate re-registers it on change.
    @Published var talkKey: TalkKey {
        didSet {
            defaults.set(Int(talkKey.keyCode), forKey: "talkKeyCode")
            defaults.set(talkKey.modifiers.rawValue, forKey: "talkKeyMods")
        }
    }
    /// Recognize push-to-talk speech on this Mac (Apple's on-device model)
    /// instead of sending the audio to the brain's speech-to-text.
    @Published var localSpeech: Bool { didSet { defaults.set(localSpeech, forKey: "localSpeech") } }
    /// Language of that recognizer, e.g. "ko-KR".
    @Published var speechLanguage: String { didSet { defaults.set(speechLanguage, forKey: "speechLanguage"); speech = nil } }
    var speech: LocalSpeech?
    /// Claude Live's listener while Live is on.
    var heard: LiveListener?
    /// The recognizer of the talk in progress, nil when the brain transcribes it.
    var talking: LocalSpeech?
    /// The shortcut recorder is waiting for keys: the hot key is off meanwhile.
    @Published var recordingShortcut = false
    /// Set when the talk key could not be registered (another app holds it).
    @Published var talkKeyProblem: String?
    /// "system", "ko" or "en": this app's own language (AppleLanguages in its
    /// defaults), applied at the next launch.
    @Published var language: String {
        didSet {
            if language == "system" { defaults.removeObject(forKey: "AppleLanguages") } else { defaults.set([language], forKey: "AppleLanguages") }
        }
    }
    let launchLanguage: String
    @Published var speed: Double { didSet { defaults.set(speed, forKey: "speed") } }
    /// Background mode works in one app per request (the one in view or the
    /// one named), so the user keeps the rest of the Mac meanwhile.
    @Published var pinApp: Bool { didSet { defaults.set(pinApp, forKey: "pinApp") } }
    /// Float the user's request at the top of the screen while it runs.
    @Published var showRequest: Bool { didSet { defaults.set(showRequest, forKey: "showRequest"); overlay.model.showsRequest = showRequest } }
    @Published var letModelSeeFreefall: Bool { didSet { defaults.set(letModelSeeFreefall, forKey: "seeFreefall") } }
    @Published var onboarded: Bool { didSet { defaults.set(onboarded, forKey: "onboarded") } }

    @Published var autoStartBrain: Bool { didSet { defaults.set(autoStartBrain, forKey: "autoStartBrain") } }

    @Published var status: ConnectionStatus = .off
    @Published var label: BuddyState = .idle
    @Published var tasks: [TaskRecord] = []
    @Published var draft = ""
    @Published var listening = false
    @Published var live = false
    @Published var liveDetail: String?
    /// Why the last Live start failed, until the next try.
    @Published var liveError: String?
    @Published var liveProvider: String { didSet { defaults.set(liveProvider, forKey: "liveProvider") } }
    /// One line about the brain: who runs it, or what went wrong, in plain words.
    @Published var brainNote: String?
    /// The first-run dry run: nil = not run, else what happened.
    @Published var demo: DemoState = .idle

    enum DemoState: Equatable { case idle, running, done(planned: Int, said: String), failed(String) }

    let defaults = UserDefaults.standard
    let overlay = OverlayController()
    let brain = BrainProcess()
    var pendingText: [String] = []
    /// Live utterances waiting for a session that moved to another app.
    var pendingLive: [String] = []
    /// The app the open session works in (nil: the whole screen).
    var target: TargetPick.App?
    /// The last app in front that is not Freefall (the popover takes the front).
    var lastApp: TargetPick.App?
    var appWatch: NSObjectProtocol?
    /// The task started by the request on the banner: only its end ends the banner.
    var bannerTask: String?
    var bannerWaiting = false
    /// Brain task id -> history record id for the open session. Each session
    /// numbers its tasks from 1, so a new session's task 1 is a new record.
    var records: [String: String] = [:]
    var forcedMode: InputMode?
    var session: ClientSession?
    let mic = MicStreamer()
    var audioSeq: UInt32 = 0
    var confirmStarted: [String: Date] = [:]

    init() {
        let d = UserDefaults.standard
        mode = InputMode(rawValue: d.string(forKey: "mode") ?? "") ?? .background
        brainURL = d.string(forKey: "brainURL") ?? Freefall.defaultBrainURL
        provider = d.string(forKey: "provider") ?? "OpenAI"
        model = d.string(forKey: "model") ?? "gpt-6-luna"
        driveConsent = d.bool(forKey: "driveConsent")
        confirmRisky = d.object(forKey: "confirmRisky") as? Bool ?? true
        countdown = d.object(forKey: "countdown") as? Int ?? 3
        showBuddy = d.object(forKey: "showBuddy") as? Bool ?? true
        followCursor = d.object(forKey: "followCursor") as? Bool ?? true
        buddyOnlyWhenActive = d.object(forKey: "buddyOnlyWhenActive") as? Bool ?? true
        talkKey = TalkKey.stored(keyCode: d.object(forKey: "talkKeyCode") as? Int, modifiers: d.object(forKey: "talkKeyMods") as? Int)
        localSpeech = d.object(forKey: "localSpeech") as? Bool ?? true
        speechLanguage = d.string(forKey: "speechLanguage") ?? (Bundle.main.preferredLocalizations.first == "ko" ? "ko-KR" : "en-US")
        let own = (d.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "ai.freefall.app")?["AppleLanguages"] as? [String])?.first ?? ""
        let lang = own.hasPrefix("ko") ? "ko" : own.hasPrefix("en") ? "en" : "system"
        language = lang
        launchLanguage = lang
        speed = d.object(forKey: "speed") as? Double ?? 0.5
        pinApp = d.object(forKey: "pinApp") as? Bool ?? true
        showRequest = d.object(forKey: "showRequest") as? Bool ?? true
        letModelSeeFreefall = d.bool(forKey: "seeFreefall")
        onboarded = d.bool(forKey: "onboarded")
        // Anthropic users get Claude Live until they pick another one: it needs no other key.
        liveProvider = LiveProviders.forApp(d.string(forKey: "liveProvider") ?? (d.string(forKey: "provider") == "Anthropic" ? LiveProviders.claude : nil))
        autoStartBrain = d.object(forKey: "autoStartBrain") as? Bool ?? true
        tasks = HistoryStore.load()
        let me = ProcessInfo.processInfo.processIdentifier
        lastApp = Self.app(NSWorkspace.shared.frontmostApplication, own: me)
        appWatch = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] n in
            if let a = Self.app(n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, own: me) { self?.lastApp = a }
        }
    }

    /// An app Freefall may work in: not Freefall, with a bundle id; a menu-bar
    /// (accessory) app only when the request names it.
    static func app(_ r: NSRunningApplication?, own: pid_t, accessory: Bool = false) -> TargetPick.App? {
        guard let r, r.processIdentifier != own, let id = r.bundleIdentifier,
              r.activationPolicy == .regular || (accessory && r.activationPolicy == .accessory) else { return nil }
        return TargetPick.App(bundleID: id, name: r.localizedName ?? id)
    }

    // MARK: - Which app a request works in

    /// Why Freefall cannot act right now: macOS drops its clicks and keys
    /// without Accessibility (Dry run needs none).
    var accessibilityMissing: String? {
        guard effectiveMode != .dryRun, !AXIsProcessTrusted() else { return nil }
        return String(localized: "Freefall needs Accessibility to work in apps. Turn it on in System Settings > Privacy & Security > Accessibility, then ask again.")
    }

    /// Background mode with pinning on: the app this request is about.
    func pickTarget(for text: String) -> TargetPick.Pick? {
        guard pinApp, effectiveMode == .background else { return nil }
        let own = ProcessInfo.processInfo.processIdentifier
        let running = NSWorkspace.shared.runningApplications.compactMap { Self.app($0, own: own, accessory: true) }
        let front = Self.app(NSWorkspace.shared.frontmostApplication, own: own) ?? lastApp
        return TargetPick.choose(text: text, running: running, front: front,
                                 installed: { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil })
    }

    /// Point the session at `pick`'s app. True when that needs a new session
    /// (the caller queues what it wanted to send until it is up).
    func moveTarget(to pick: TargetPick.Pick?) -> Bool {
        guard pick?.app.bundleID != target?.bundleID else { return false }
        if let p = pick, p.launch, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: p.app.bundleID) {
            // Open it behind the current app: the user stays where they are.
            let c = NSWorkspace.OpenConfiguration()
            c.activates = false
            NSWorkspace.shared.openApplication(at: url, configuration: c) { _, _ in }
        }
        target = pick?.app
        return true
    }

    var providerSpec: String { BrainLaunch.spec(provider: provider, model: model) }

    /// What the session gets: Demo forces dry run whatever the mode switch says.
    var effectiveMode: InputMode {
        BrainLaunch.effectiveMode(requested: forcedMode ?? mode, provider: provider, driveConsent: driveConsent)
    }

    /// Keychain accounts handed to the brain we start, as environment variables
    /// of that process only: the selected provider's, the Live model's, and
    /// OpenAI's (speech-to-text, safety checker). Read only for our own brain.
    var keyAccountsForBrain: [String] {
        BrainLaunch.brainKeyAccounts(provider: provider, liveProvider: LiveProviders.forApp(liveProvider))
    }

    /// What to say when the app uses a brain it did not start.
    var externalBrainNote: String {
        let account = BrainLaunch.provider(named: provider).keyAccount
        return BrainLaunch.externalBrainNote(brainURL: brainURL, provider: provider,
                                             keySaved: account.map { KeychainStore.has(account: $0) } ?? false)
    }

    /// Plain-words check before a real run: does the picked provider have a key?
    var missingKey: String? {
        let p = BrainLaunch.provider(named: provider)
        guard let account = p.keyAccount, !KeychainStore.has(account: account) else { return nil }
        return String(localized: "\(p.name) needs a key. Paste it in Settings > Models.")
    }

    var current: TaskRecord? { tasks.first { $0.state == "active" } }
    var recent: [TaskRecord] { Array(tasks.filter { $0.state != "active" }.prefix(3)) }

    // MARK: - Session

    /// Start the local brain if needed (and allowed), then open the session.
    func connect() {
        session?.close()
        session = nil
        status = .connecting
        guard autoStartBrain, BrainLaunch.localEndpoint(brainURL) != nil else {
            brainNote = brain.running ? nil : externalBrainNote  // keys are never pushed to a brain we did not start
            openSession()
            return
        }
        brainNote = brain.running ? nil : String(localized: "Starting the brain")
        let accounts = keyAccountsForBrain
        brain.ensure(brainURL: brainURL, providerSpec: providerSpec, keys: { KeychainStore.keys(for: accounts) }) { [weak self] outcome in
            guard let self else { return }
            switch outcome {
            case .started:
                self.brainNote = nil
                self.openSession()
            case .alreadyRunning:
                self.brainNote = self.brain.running ? nil : self.externalBrainNote
                self.openSession()
            case .failed(let why):
                self.brainNote = why
                self.status = .unreachable(why)
                self.failPending(why)
            }
        }
    }

    /// A key or the model changed: restart the brain we started so it picks them up.
    func brainSettingsChanged() {
        guard brain.running else {
            if session != nil { connect() }  // re-apply the effective mode (Demo = dry run)
            return
        }
        DispatchQueue.global().async { [self] in
            brain.stop()
            DispatchQueue.main.async { self.connect() }
        }
    }

    func failPending(_ why: String) {
        if !pendingText.isEmpty || !pendingLive.isEmpty {
            overlay.model.say(why)
            overlay.model.endRequest(.failed)
        }
        pendingText.removeAll()
        pendingLive.removeAll()
        if demo == .running {
            demo = .failed(why)
            forcedMode = nil  // the next session uses the mode the user picked
        }
    }

    func openSession() {
        session?.close()
        var cfg = SessionConfig()
        if let u = URL(string: brainURL) { cfg.brainURL = u }
        cfg.brainToken = BrainLaunch.sessionToken(own: brain.running ? brain.token : nil, brainURL: brainURL,
                                                   read: { BrainAuth.readToken(port: $0) })
        cfg.mode = effectiveMode
        cfg.driveConsent = driveConsent
        // Background with a picked app: see and touch only that app.
        cfg.targetApp = effectiveMode == .background ? target?.bundleID : nil
        cfg.capture.includeOwnWindows = letModelSeeFreefall
        overlay.setVisibleToCapture(letModelSeeFreefall)
        cfg.speakLive = true
        let s = ClientSession(config: cfg, overlay: overlay)
        records.removeAll()
        s.events.connected = { [weak self, weak s] _ in
            guard let self, let s, self.session === s else { return }
            self.status = .connected
            let queued = self.pendingText
            self.pendingText.removeAll()
            queued.forEach { self.session?.sendText($0) }
            if self.live { s.startLive(provider: LiveProviders.forApp(self.liveProvider)) }  // a reconnect keeps Live on
            else { self.pendingLive.removeAll() }
        }
        s.events.disconnected = { [weak self, weak s] why in
            // A session we closed on purpose (reconnect, demo) reports late; ignore it.
            guard let self, let s, self.session === s else { return }
            self.status = .unreachable(why)
            self.failPending(why)
            if self.live { self.endLive(notify: false) }
        }
        s.events.liveState = { [weak self, weak s] l in
            guard let self, let s, self.session === s else { return }
            self.liveDetail = l.error ?? l.provider.map { "\($0.split(separator: ":").last ?? "") · \(Int((l.fps ?? 1).rounded())) fps" }
            if !l.on, l.error != nil {
                let why = l.missing_key.map { String(localized: "Live needs \($0). Save it in Settings > Models > API keys.") }
                    ?? String(localized: "Live could not start. Check the key and the network.")
                self.liveError = why
                self.overlay.model.showError(why)
            }
            if !l.on && self.live { self.endLive(notify: false) }
            if l.on {  // words heard while the session moved to another app
                let q = self.pendingLive
                self.pendingLive.removeAll()
                q.forEach { s.sendLiveText($0) }
            }
        }
        s.events.liveTranscript = { [weak self] t in
            guard let self, t.role == "user" else { return }
            self.overlay.model.requestApp(self.target?.name)
        }
        s.events.say = { [weak self] text in self?.demoSaid = text }
        s.events.label = { [weak self] l in
            guard let self else { return }
            // "Listening" from the brain means ready for input; only an open mic is listening.
            let b = BuddyState(label: l.label)
            self.label = b == .listening && !self.listening && !self.live ? .idle : b
            self.overlay.model.touchRequest()
        }
        s.events.task = { [weak self] t in self?.taskUpdated(t) }
        s.events.commandDone = { [weak self] c, out in self?.commandDone(c, out) }
        s.events.clock = { [weak self] c in self?.clock(c) }
        s.events.log = { NSLog("Freefall: %@", $0) }
        status = .connecting
        session = s
        s.start()
    }

    func ask(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        let pick = pickTarget(for: t)
        overlay.model.showRequest(t, app: pick?.app.name)
        if let why = accessibilityMissing {  // every click and key would be dropped
            overlay.model.say(why)
            overlay.model.endRequest(.failed)
            draft = ""
            return
        }
        bannerTask = nil
        bannerWaiting = true
        if moveTarget(to: pick) {
            pendingText.append(t)  // sent once the session for that app is up
            connect()
        } else if let session, status == .connected {
            session.sendText(t)  // also resumes input after a stop
        } else {
            // Sent once the session is up (the brain may take a few seconds to start).
            pendingText.append(t)
            if status != .connecting { connect() }
        }
        draft = ""
    }

    // MARK: - First-run dry run

    var demoSaid = ""
    var demoTaskID: String?

    /// A safe first run: a dry-run session (nothing is posted to any app) with
    /// the picked model, or the scripted Demo model when no key is set.
    func runDemo() {
        if let missing = missingKey {
            demo = .failed(missing + " " + String(localized: "Or go back and pick the Demo model."))
            return
        }
        demo = .running
        demoSaid = ""
        demoTaskID = nil
        forcedMode = .dryRun
        pendingText = ["Find the most obvious button on screen and say what it does. Dry run: do not change anything."]
        connect()
    }

    /// Called from task updates; finishes the demo and returns to the chosen mode.
    func demoProgress(_ t: TaskUpdated) {
        guard demo == .running else { return }
        if demoTaskID == nil { demoTaskID = t.task_id }
        guard t.task_id == demoTaskID, t.state == "done" || t.state == "stopped" else { return }
        let planned = tasks.first { $0.id == records[t.task_id] }?.steps.count ?? 0
        demo = t.state == "done" ? .done(planned: planned, said: demoSaid)
            : .failed(t.notes?.last ?? String(localized: "The dry run stopped before it finished."))
        forcedMode = nil
        connect()
    }

    func stop() {
        pendingText.removeAll()  // a request still waiting for the brain is dropped too
        pendingLive.removeAll()
        session?.userStop()
        overlay.model.endRequest(.stopped)
    }

    // MARK: - Live

    /// Live on: the mic streams continuously to the live model, which watches
    /// the screen and acts through the same safety gate and modes.
    func setLive(_ on: Bool) {
        if on == live { return }
        if !on { endLive(notify: true); return }
        liveError = nil
        if listening { stopListening() }
        mic.onBuffer = nil
        mic.onLevel = { [weak self] lv in DispatchQueue.main.async { self?.overlay.model.setMicLevel(lv) } }
        if LiveProviders.textInput(LiveProviders.forApp(liveProvider)) {
            // Claude: speech becomes text on this Mac; only the words go out.
            guard let listener = liveListener() else { return }
            listener.onUtterance = { [weak self] t in self?.liveHeard(t) }
            mic.onBuffer = { b in listener.append(b) }
            mic.onChunk = nil
            heard = listener
        } else {
            mic.onChunk = { [weak self] c in
                guard let self, self.live else { return }
                self.audioSeq &+= 1
                self.session?.sendAudio(c, seq: self.audioSeq)
            }
        }
        do { try mic.start() } catch {
            heard?.stop()
            heard = nil
            overlay.model.showError(String(localized: "Microphone unavailable"))
            return
        }
        heard?.start()
        live = true
        liveError = accessibilityMissing  // it can still talk; acting needs the permission
        overlay.model.micOpen = true
        liveDetail = String(localized: "Starting")
        if moveTarget(to: pickTarget(for: "")) {
            connect()  // a session for the app in view; Live starts once it is up
        } else if let session, status == .connected {
            session.startLive(provider: LiveProviders.forApp(liveProvider))
        } else if status != .connecting { connect() }
        overlay.model.set(state: .listening)
    }

    /// One utterance from Claude Live's listener. In background mode it works
    /// in the app it names or the one in view: moving there needs a new
    /// session, and the words wait for it.
    func liveHeard(_ text: String) {
        let pick = pickTarget(for: text)
        if moveTarget(to: pick) {
            overlay.model.showRequest(text, app: pick?.app.name, idleLimit: 30)
            pendingLive.append(text)
            connect()
            return
        }
        if let s = session, status == .connected, s.live != nil {
            s.sendLiveText(text)
        } else {
            pendingLive.append(text)  // the session is still coming up: sent once Live is on
        }
    }

    /// The on-device listener Claude Live needs, or nil with the reason shown.
    func liveListener() -> LiveListener? {
        let why: String
        switch LocalSpeech.status {
        case .authorized:
            if let l = LiveListener(language: speechLanguage) { return l }
            why = String(localized: "This Mac has no on-device speech model for this language. Pick another in Settings > Voice.")
        case .notDetermined:
            LocalSpeech.requestAccess { _ in }
            why = String(localized: "Claude Live recognizes speech on this Mac. Allow Speech Recognition, then turn Live on again.")
        default:
            why = String(localized: "Claude Live recognizes speech on this Mac. Turn on Freefall in System Settings > Privacy & Security > Speech Recognition.")
        }
        liveError = why
        overlay.model.showError(why)
        return nil
    }

    func endLive(notify: Bool) {
        guard live else { return }
        live = false
        liveDetail = nil
        heard?.stop()
        heard = nil
        mic.onBuffer = nil
        mic.stop()
        overlay.model.micOpen = false
        if notify { session?.stopLive() }
        overlay.model.setMicLevel(0)
        overlay.model.set(state: .idle)
    }

    /// Push to talk: hold the talk key (⌥⇧ unless changed). In Live mode the mic is already open.
    func startListening() {
        guard !listening, !live else { return }
        if session == nil || status != .connected { connect() }
        session?.resumeInput()
        let local = localRecognizer()
        if localSpeech && local == nil && LocalSpeech.status == .notDetermined {
            LocalSpeech.requestAccess { _ in }  // this press asks; the next one talks
            overlay.model.showError(String(localized: "Allow Speech Recognition, then hold the talk key again."))
            return
        }
        mic.onLevel = { [weak self] lv in DispatchQueue.main.async { self?.overlay.model.setMicLevel(lv) } }
        if let local {
            // Only the recognized text leaves this Mac.
            local.begin()
            mic.onBuffer = { b in local.append(b) }
            mic.onChunk = nil
        } else {
            mic.onBuffer = nil
            mic.onChunk = { [weak self] c in
                guard let self else { return }
                self.audioSeq &+= 1
                self.session?.sendAudio(c, seq: self.audioSeq)
            }
        }
        do {
            try mic.start()
            talking = local
            listening = true
            overlay.model.micOpen = true
            overlay.model.set(state: .listening)
        } catch {
            local?.cancel()
            overlay.model.showError(String(localized: "Microphone unavailable"))
        }
    }

    /// The on-device recognizer when it is on, allowed and has this language.
    func localRecognizer() -> LocalSpeech? {
        guard localSpeech, LocalSpeech.status == .authorized else { return nil }
        if speech == nil { speech = LocalSpeech(language: speechLanguage) }
        return speech
    }

    func stopListening() {
        guard listening, !live else { return }
        mic.stop()
        listening = false
        overlay.model.micOpen = false
        overlay.model.set(state: .thinking)
        guard let local = talking else { session?.endAudio(); return }
        talking = nil
        local.end { [weak self] text in
            guard let self else { return }
            guard let text else {
                self.overlay.model.showError(String(localized: "Didn't catch that. Hold the talk key and try again."))
                self.overlay.model.set(state: .idle)
                return
            }
            self.ask(text)
        }
    }

    /// A key went down while the modifier talk key was held: that was a
    /// shortcut, not speech. Close the mic and drop what was recorded.
    func cancelListening() {
        guard listening, !live else { return }
        mic.onChunk = nil  // stop() would send the tail
        mic.stop()
        listening = false
        overlay.model.micOpen = false
        if let local = talking { local.cancel(); talking = nil } else { session?.cancelAudio() }
        overlay.model.set(state: .idle)
    }

    // MARK: - Task bookkeeping

    func taskUpdated(_ t: TaskUpdated) {
        let isNew = records[t.task_id] == nil
        let rid = records[t.task_id] ?? (tasks.contains { $0.id == t.task_id } ? "\(t.task_id)-\(UUID().uuidString.prefix(8))" : t.task_id)
        records[t.task_id] = rid
        if let i = tasks.firstIndex(where: { $0.id == rid }) {
            tasks[i].state = t.state
            tasks[i].title = t.title
            if let n = t.notes { tasks[i].notes = n }
            if t.state == "done" || t.state == "stopped" { tasks[i].ended = tasks[i].ended ?? Date() }
        } else {
            tasks.insert(TaskRecord(id: rid, title: t.title, state: t.state, started: Date(), mode: effectiveMode.rawValue, notes: t.notes ?? []), at: 0)
        }
        HistoryStore.save(tasks)
        demoProgress(t)
        bannerProgress(t, new: isNew)
    }

    /// The first task that starts after a request is that request's: its end
    /// ends the banner (an older task stopping does not).
    func bannerProgress(_ t: TaskUpdated, new: Bool) {
        if bannerWaiting, new {
            bannerTask = t.task_id
            bannerWaiting = false
        }
        guard t.task_id == bannerTask else { return }
        switch t.state {
        case "done": overlay.model.endRequest(.done)
        case "stopped": overlay.model.endRequest(.stopped)
        default: overlay.model.touchRequest()
        }
    }

    func commandDone(_ c: WireCommand, _ out: ExecOutcome) {
        overlay.model.touchRequest()
        guard let i = tasks.firstIndex(where: { $0.state == "active" }) else { return }
        var s = Step(id: c.cmd_id, line: c.line, text: Step.words(for: c.line), status: out.ok ? .done : .failed, ok: out.ok, via: out.via)
        if let w = confirmStarted.removeValue(forKey: c.cmd_id) { s.waitedMs = Date().timeIntervalSince(w) * 1000 }
        if let j = tasks[i].steps.firstIndex(where: { $0.id == c.cmd_id }) { tasks[i].steps[j] = s } else { tasks[i].steps.append(s) }
    }

    func clock(_ c: ClockReport) {
        for i in tasks.indices {
            if let j = tasks[i].steps.firstIndex(where: { $0.id == c.cmd_id }) {
                tasks[i].steps[j].see = c.obs
                tasks[i].steps[j].send = c.net
                tasks[i].steps[j].think = c.inf
                tasks[i].steps[j].act = c.disp
                tasks[i].steps[j].app = c.app
                tasks[i].steps[j].check = c.fb
                HistoryStore.save(tasks)
                return
            }
        }
    }
}

extension Step {
    /// Plain words for a command line ("click 712 116" -> "Clicked").
    static func words(for line: String) -> String {
        guard let c = CommandParser.parse(line)?.command else { return line }
        switch c {
        case .type(let t): return String(localized: "Typed \"\(t)\"")
        case .click: return String(localized: "Clicked")
        case .double: return String(localized: "Double-clicked")
        case .press(let k): return String(localized: "Pressed \(k.joined(separator: "+"))")
        case .scroll: return String(localized: "Scrolled")
        case .drag: return String(localized: "Dragged")
        case .move: return String(localized: "Moved")
        case .wait(let ms): return String(localized: "Waited \(ms) ms")
        case .say(let t): return String(localized: "Said \"\(t)\"")
        case .done(let t): return t.isEmpty ? String(localized: "Done") : t
        case .inspect: return String(localized: "Looked closer")
        case .pressElement: return String(localized: "Pressed")
        case .typeElement(_, let t): return String(localized: "Typed \"\(t)\"")
        case .focusElement: return String(localized: "Focused")
        default: return line
        }
    }
}

enum HistoryStore {
    static var url: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Freefall")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("history.json")
    }
    static func load() -> [TaskRecord] {
        guard let d = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([TaskRecord].self, from: d)) ?? []
    }
    static func save(_ t: [TaskRecord]) {
        // Task and command text: owner-only, like the brain log.
        guard let d = try? JSONEncoder().encode(Array(t.prefix(200))) else { return }
        let u = url
        if (try? d.write(to: u, options: .atomic)) != nil {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: u.path)
        }
    }
}

/// Permission checks; none of these prompt.
final class PermissionsModel: ObservableObject {
    @Published var screen = CGPreflightScreenCaptureAccess()
    @Published var accessibility = AXIsProcessTrusted()
    @Published var microphone = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    var timer: Timer?

    func poll() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.refresh() }
    }
    func refresh() {
        screen = CGPreflightScreenCaptureAccess()
        accessibility = AXIsProcessTrusted()
        microphone = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }
    static func open(_ pane: String) {
        // The PrivacySecurity extension id opens the right list on macOS 13 and later; the old
        // com.apple.preference.security id lands on the Accessibility features page on macOS 27.
        if let u = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?\(pane)") { NSWorkspace.shared.open(u) }
    }
}
