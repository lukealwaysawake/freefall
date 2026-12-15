import Foundation
import Testing
@testable import FreefallClient

@Suite struct VoiceGateTests {
    /// The on-device listener ignores the mic while the agent's voice plays.
    @Test func speakingLastsForTheQueuedAudioThenATailAfterAFlush() async throws {
        VoicePlayer.silence()
        try await Task.sleep(nanoseconds: 350_000_000)
        #expect(!VoicePlayer.speaking)
        VoicePlayer.extend(by: 0.2)
        VoicePlayer.extend(by: 0.2)  // queued chunks add up
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(VoicePlayer.speaking)
        VoicePlayer.silence()  // barge-in: a short tail, then the mic counts again
        #expect(VoicePlayer.speaking)
        try await Task.sleep(nanoseconds: 350_000_000)
        #expect(!VoicePlayer.speaking)
    }
}
