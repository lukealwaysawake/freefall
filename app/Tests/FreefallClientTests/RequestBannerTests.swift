import AVFoundation
import Foundation
import Testing
@testable import FreefallClient
@testable import FreefallCore

@Suite struct RequestBannerTests {
    @Test func aRequestFloatsWhileItWorksThenLingersAndFades() {
        let m = BuddyModel()
        m.showRequest("Safari에서 Jev 검색해 줘", app: "Safari", at: 10, point: .zero)
        let r = m.request!
        #expect(r.text == "Safari에서 Jev 검색해 줘" && r.app == "Safari" && r.outcome == .working && r.heard)
        m.touchRequest(at: 60)  // a long task keeps reporting steps: still up
        m.touchRequest(at: 95)
        m.advance(pointer: .zero, now: 100)
        #expect(m.request != nil)
        m.say("검색했어요", at: 101)
        #expect(m.request?.reply == "검색했어요" && m.bubble == nil)  // the reply goes on the banner
        m.endRequest(.done, at: 102)
        m.endRequest(.failed, at: 102.5)  // the first ending sticks
        #expect(m.request?.outcome == .done)
        m.advance(pointer: .zero, now: 102 + BuddyModel.Request.linger(.done) + 0.1)
        #expect(m.request != nil)  // fading
        m.advance(pointer: .zero, now: 102 + BuddyModel.Request.linger(.done) + BuddyModel.Request.fade + 0.1)
        #expect(m.request == nil)
        m.say("hello", at: 200)
        #expect(m.bubble?.text == "hello")  // no request: the bubble as before
    }

    @Test func liveWordsUpdateInPlaceAndAnEchoDoesNotRestartIt() {
        let m = BuddyModel()
        m.transcript("검색", final: false, at: 1)
        let id = m.request!.id
        m.transcript("검색창에 Jev", final: false, at: 1.2)
        #expect(m.request!.id == id && !m.request!.heard)
        m.transcript("검색창에 Jev 입력해 줘", final: true, at: 1.5)
        #expect(m.request!.id == id && m.request!.heard)
        m.showRequest("검색창에 Jev 입력해 줘", app: "Safari", heard: true, at: 1.6, point: .zero)  // the brain's echo
        #expect(m.request!.id == id && m.request!.app == "Safari")
        m.transcript("고마워", final: true, at: 5)  // the next utterance is a new request
        #expect(m.request!.id != id)
        // A live request nobody touches fades after its idle limit.
        m.advance(pointer: .zero, now: 5 + 30 + BuddyModel.Request.fade + 0.1)
        #expect(m.request == nil)
    }

    @Test func aRequestNothingReportsOnFades() {
        let m = BuddyModel()
        m.showRequest("hi", at: 0, point: .zero)
        m.advance(pointer: .zero, now: 89)
        #expect(m.request != nil)
        m.advance(pointer: .zero, now: 90 + BuddyModel.Request.fade + 0.1)
        #expect(m.request == nil)
    }

    @Test func offMeansTheBubbleAsBefore() {
        let m = BuddyModel()
        m.showsRequest = false
        m.transcript("검색해 줘", at: 1)
        #expect(m.request == nil && m.bubble?.style == .transcript)
    }

    @Test func speakerPicksKoreanForHangulAndConvertsToThePlayerFormat() throws {
        #expect(Speaker.language(for: "검색했어요") == "ko-KR")
        #expect(Speaker.language(for: "Done.") == nil)
        let sp = Speaker(player: VoicePlayer())
        let src = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 22_050, channels: 1, interleaved: false))
        let b = try #require(AVAudioPCMBuffer(pcmFormat: src, frameCapacity: 2205))
        b.frameLength = 2205
        for i in 0..<2205 { b.floatChannelData![0][i] = sin(Float(i) / 10) * 0.5 }
        let out = try #require(sp.convert(b))
        #expect(out.format == sp.player.format && abs(Int(out.frameLength) - 2400) < 40)  // 0.1 s at 24 kHz
    }
}
