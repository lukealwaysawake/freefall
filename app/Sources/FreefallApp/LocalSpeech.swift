import AVFoundation
import Foundation
import FreefallClient
import Speech

/// Push to talk recognized on this Mac by Apple's on-device model: the voice
/// never leaves the machine and no key is needed. Only the text goes to the
/// brain, the same as typing it.
final class LocalSpeech {
    let recognizer: SFSpeechRecognizer
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var best = ""
    private var done: ((String?) -> Void)?

    /// Nil when this language has no on-device model here.
    init?(language: String) {
        guard let r = SFSpeechRecognizer(locale: Locale(identifier: language)), r.supportsOnDeviceRecognition else { return nil }
        recognizer = r
    }

    static var status: SFSpeechRecognizerAuthorizationStatus { SFSpeechRecognizer.authorizationStatus() }

    static func requestAccess(_ then: @escaping (Bool) -> Void) {
        SFSpeechRecognizer.requestAuthorization { s in DispatchQueue.main.async { then(s == .authorized) } }
    }

    func begin() {
        cancel()
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.requiresOnDeviceRecognition = true
        req.shouldReportPartialResults = true
        req.addsPunctuation = true
        request = req
        best = ""
        // Results arrive on the recognizer's queue (main by default).
        task = recognizer.recognitionTask(with: req) { [weak self] result, error in
            guard let self else { return }
            if let result {
                self.best = result.bestTranscription.formattedString
                if result.isFinal { self.finish(self.best) }
            }
            if error != nil { self.finish(self.best.isEmpty ? nil : self.best) }
        }
    }

    /// From the microphone tap (any thread).
    func append(_ buffer: AVAudioPCMBuffer) { request?.append(buffer) }

    /// No more audio. `then` runs once on main with the text, or nil when
    /// nothing was recognized; after `timeout` it takes what it has.
    func end(timeout: TimeInterval = 4, _ then: @escaping (String?) -> Void) {
        done = then
        request?.endAudio()
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
            guard let self, self.done != nil else { return }
            self.finish(self.best.isEmpty ? nil : self.best)
            self.task?.cancel()
        }
    }

    /// Drop it: nothing is delivered.
    func cancel() {
        done = nil
        task?.cancel()
        task = nil
        request = nil
    }

    private func finish(_ text: String?) {
        guard let d = done else { return }
        done = nil
        task = nil
        request = nil
        let t = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        d(t?.isEmpty == false ? t : nil)
    }
}

/// Live mode with a text-input model (Claude): listens all the time on this
/// Mac, cuts the speech into utterances at pauses, and hands each one over as
/// text. While the agent's voice plays it hears nothing, so it never answers
/// itself.
final class LiveListener {
    let recognizer: SFSpeechRecognizer
    var onUtterance: ((String) -> Void)?
    /// Seconds of no new words that end an utterance.
    var pauseSeconds: TimeInterval = 0.9
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var current = UUID()
    private var text = ""
    private var pause: DispatchWorkItem?
    private var muted = false
    private var running = false

    init?(language: String) {
        guard let r = SFSpeechRecognizer(locale: Locale(identifier: language)), r.supportsOnDeviceRecognition else { return nil }
        recognizer = r
    }

    func start() {
        running = true
        restart()
    }

    func stop() {
        running = false
        current = UUID()
        pause?.cancel()
        task?.cancel()
        lock.lock(); request?.endAudio(); request = nil; lock.unlock()
        task = nil
    }

    /// From the microphone tap (any thread).
    func append(_ buffer: AVAudioPCMBuffer) {
        if VoicePlayer.speaking {
            lock.lock(); let first = !muted; muted = true; lock.unlock()
            // Drop what was heard so far: it may already hold the agent's first words.
            if first { DispatchQueue.main.async { [weak self] in self?.restart() } }
            return
        }
        lock.lock(); muted = false; let r = request; lock.unlock()
        r?.append(buffer)
    }

    private func restart() {
        guard running else { return }
        pause?.cancel()
        pause = nil
        task?.cancel()
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.requiresOnDeviceRecognition = true
        req.shouldReportPartialResults = true
        req.addsPunctuation = true
        lock.lock(); request = req; lock.unlock()
        text = ""
        let id = UUID()
        current = id
        task = recognizer.recognitionTask(with: req) { [weak self] result, error in
            guard let self, self.current == id else { return }
            if let result {
                self.text = result.bestTranscription.formattedString
                if result.isFinal { self.flush() } else { self.armPause() }
            } else if error != nil {
                if self.text.isEmpty {
                    // Nothing heard, or the recognizer's time limit: start over after a breath.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                        if self?.current == id { self?.restart() }
                    }
                } else {
                    self.flush()
                }
            }
        }
    }

    private func armPause() {
        pause?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.flush() }
        pause = w
        DispatchQueue.main.asyncAfter(deadline: .now() + pauseSeconds, execute: w)
    }

    private func flush() {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        restart()
        if !t.isEmpty { onUtterance?(t) }
    }
}
