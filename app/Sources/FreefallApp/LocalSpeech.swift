import AVFoundation
import Foundation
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
