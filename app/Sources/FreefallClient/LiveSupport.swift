import AVFoundation
import AppKit
import FreefallCore

/// Answers `ax.query`: the actionable elements of the target app (or, only
/// in a session without a target, the frontmost app) with their frames in
/// screenshot pixels. The brain matches spoken targets ("the search field",
/// "the second result") against these before it pays for a grounding model.
public enum AXSearch {
    static let roles: Set<String> = AXNode.textRoles.union(AXNode.pressRoles).union([
        "AXStaticText", "AXCell", "AXRow", "AXImage", "AXLink", "AXDisclosureTriangle",
    ])

    /// The app AX may read. With a target set, only that target: the process
    /// instance the capture is bound to (pid plus start time) when there is
    /// one, else the target by name, bundle id or pid; nil when it is not
    /// running. Never another app then, not even the frontmost one. Only a
    /// session without a target falls back to the frontmost app.
    public static func app(target: String?, bound: ProcessIdentity? = nil) -> NSRunningApplication? {
        if let t = target {
            if let b = bound {
                guard ProcessIdentity.stillBound(b, current: ProcessIdentity.of(b.pid)) else { return nil }
                return NSRunningApplication(processIdentifier: b.pid)
            }
            return ScreenCapturer.targetProcess(t)
        }
        let own = ProcessInfo.processInfo.processIdentifier
        if let f = Apps.frontmost, f.processIdentifier != own { return f }
        return nil
    }

    /// Password fields (NSSecureTextField reports role AXTextField with
    /// subrole AXSecureTextField) are never listed, so their values never leave.
    public static func isSecure(role: String, subrole: String) -> Bool {
        role == "AXSecureTextField" || subrole == "AXSecureTextField"
    }

    public static func elements(of a: NSRunningApplication?, mapping: Mapping?, limit: Int = 300, maxNodes: Int = 4000) -> (String?, [AXElementInfo]) {
        let (name, found) = collect(of: a, mapping: mapping, limit: limit, maxNodes: maxNodes)
        return (name, found.map(\.1))
    }

    /// The walk behind `elements` and the element table (`ElementReader`):
    /// each listed element with its AX handle.
    static func collect(of a: NSRunningApplication?, mapping: Mapping?, limit: Int, maxNodes: Int) -> (String?, [(AXNode, AXElementInfo)]) {
        guard let a, let m = mapping else { return (nil, []) }
        let root = AXNode.application(pid: a.processIdentifier)
        var out: [(AXNode, AXElementInfo)] = []
        var stack = root.allWindows
        var seen = 0
        while let n = stack.popLast(), seen < maxNodes, out.count < limit {
            seen += 1
            let role = n.role
            if isSecure(role: role, subrole: n.subrole) { continue }  // and nothing under it
            if roles.contains(role), let f = n.frame, f.width > 1, f.height > 1,
               let p0 = m.toShot(f.minX, f.minY), let p1 = m.toShot(min(f.maxX, m.display.x + m.display.widthPt - 0.5),
                                                                     min(f.maxY, m.display.y + m.display.heightPt - 0.5))
            {
                let title = n.title, label = n.label, id = n.identifier
                let placeholder = n.string("AXPlaceholderValue") ?? ""
                let value = String((n.value ?? "").prefix(120))
                if !(title.isEmpty && label.isEmpty && id.isEmpty && placeholder.isEmpty && value.isEmpty) {
                    out.append((n, AXElementInfo(role: role, title: title.nilIfEmpty, label: label.nilIfEmpty, placeholder: placeholder.nilIfEmpty,
                                                 id: id.nilIfEmpty, value: value.nilIfEmpty,
                                                 x: p0.x, y: p0.y, w: max(1, p1.x - p0.x), h: max(1, p1.y - p0.y))))
                }
            }
            // Text fields and buttons rarely hold more actionable children.
            if !AXNode.textRoles.contains(role) { stack.append(contentsOf: n.children.reversed()) }
        }
        return (a.localizedName, out)
    }

    /// The app's on-screen window rectangles in frame pixels (the same
    /// rectangles the capture mask keeps), so the brain can check that a
    /// frame shows nothing outside them.
    public static func windowRects(of a: NSRunningApplication?, mapping: Mapping?) -> [[Int]] {
        guard let a, let m = mapping else { return [] }
        return CaptureSource.maskRects(windows: ScreenCapturer.windowBounds(pid: a.processIdentifier), mapping: m)
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

/// Plays the live agent's voice (PCM16 24 kHz mono chunks) as it streams in.
public final class VoicePlayer {
    let engine = AVAudioEngine()
    let node = AVAudioPlayerNode()
    let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000, channels: 1, interleaved: false)!
    var started = false
    public var onLevel: ((Double) -> Void)?

    public init() {}

    /// Until when the agent's voice is audible (plus a short tail), for any
    /// player: a recognizer listening on the mic ignores that span, so the
    /// agent never hears itself.
    static let gate = NSLock()
    nonisolated(unsafe) static var until = Date.distantPast
    public static var speaking: Bool {
        gate.lock(); defer { gate.unlock() }
        return Date() < until
    }
    static func extend(by seconds: TimeInterval) {
        gate.lock(); defer { gate.unlock() }
        until = max(until, Date()) + seconds
    }
    static func silence() {
        gate.lock(); defer { gate.unlock() }
        until = Date() + 0.3
    }

    public func play(_ pcm: Data) {
        let n = pcm.count / 2
        guard n > 0, let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n)) else { return }
        buf.frameLength = AVAudioFrameCount(n)
        var samples = [Int16](repeating: 0, count: n)
        _ = samples.withUnsafeMutableBytes { pcm.copyBytes(to: $0) }
        let dst = buf.floatChannelData![0]
        for i in 0..<n { dst[i] = Float(Int16(littleEndian: samples[i])) / 32768 }
        play(buffer: buf)
    }

    /// A buffer already in `format` (24 kHz mono float).
    public func play(buffer buf: AVAudioPCMBuffer) {
        let n = Int(buf.frameLength)
        guard n > 0, buf.format == format, let src = buf.floatChannelData?[0] else { return }
        Self.extend(by: Double(n) / 24_000 + (Self.speaking ? 0 : 0.4))
        onLevel?(AudioLevel.level(stride(from: 0, to: n, by: 4).map { Int16(max(-1, min(1, src[$0])) * 32767) }))
        if !started {
            engine.attach(node)
            engine.connect(node, to: engine.mainMixerNode, format: format)
            do { try engine.start() } catch { return }
            node.play()
            started = true
        }
        node.scheduleBuffer(buf)
    }

    /// Barge-in: drop whatever is still queued.
    public func flush() {
        guard started else { return }
        Self.silence()
        node.stop()
        node.play()
    }

    public func stop() {
        guard started else { return }
        node.stop()
        engine.stop()
        started = false
    }
}


/// The agent's voice made on this Mac (AVSpeechSynthesizer, the system's
/// own voices), for a live model that answers in text. About 20-80 ms to the
/// first sound once warm, against ~1 s for a `say` process per reply. Audio
/// goes through `VoicePlayer`, so the echo gate and barge-in work as before.
public final class Speaker {
    let synth = AVSpeechSynthesizer()
    let player: VoicePlayer
    var converters: [String: AVAudioConverter] = [:]
    /// Bumped by stop(): buffers of an utterance cut off are dropped.
    var generation = 0

    public init(player: VoicePlayer) { self.player = player }

    /// Voice for `text`: Korean when it has Hangul, else the system language.
    public static func language(for text: String) -> String? {
        text.unicodeScalars.contains { (0xAC00...0xD7A3).contains($0.value) } ? "ko-KR" : nil
    }

    public func speak(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        write(String(t.prefix(600)), language: Self.language(for: t), keep: true)
    }

    /// Load the voices before the first reply (the first utterance costs ~0.6 s).
    public func warm() {
        write("가", language: "ko-KR", keep: false)
    }

    public func stop() {
        generation += 1
        synth.stopSpeaking(at: .immediate)
    }

    func write(_ text: String, language: String?, keep: Bool) {
        let u = AVSpeechUtterance(string: text)
        u.voice = AVSpeechSynthesisVoice(language: language ?? AVSpeechSynthesisVoice.currentLanguageCode())
        let gen = generation
        synth.write(u) { [weak self] b in
            guard keep, let pcm = b as? AVAudioPCMBuffer, pcm.frameLength > 0 else { return }
            DispatchQueue.main.async {
                guard let self, gen == self.generation, let out = self.convert(pcm) else { return }
                self.player.play(buffer: out)
            }
        }
    }

    /// To the player's 24 kHz mono float.
    func convert(_ b: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        let dst = player.format
        if b.format == dst { return b }
        let key = "\(b.format.sampleRate)/\(b.format.commonFormat.rawValue)/\(b.format.channelCount)/\(b.format.isInterleaved)"
        guard let conv = converters[key] ?? AVAudioConverter(from: b.format, to: dst) else { return nil }
        converters[key] = conv
        let cap = AVAudioFrameCount((Double(b.frameLength) * dst.sampleRate / b.format.sampleRate).rounded(.up)) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: dst, frameCapacity: cap) else { return nil }
        var fed = false
        var err: NSError?
        conv.convert(to: out, error: &err) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true
            status.pointee = .haveData
            return b
        }
        return err == nil && out.frameLength > 0 ? out : nil
    }
}
