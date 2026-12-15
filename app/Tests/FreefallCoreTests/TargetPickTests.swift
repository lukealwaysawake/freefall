import XCTest
@testable import FreefallCore

final class TargetPickTests: XCTestCase {
    typealias App = TargetPick.App
    let safari = App(bundleID: "com.apple.Safari", name: "Safari")
    let notes = App(bundleID: "com.apple.Notes", name: "Notes")
    let chrome = App(bundleID: "com.google.Chrome", name: "Google Chrome")
    let slack = App(bundleID: "com.tinyspeck.slackmacgap", name: "Slack")
    let kakao = App(bundleID: "com.kakao.KakaoTalkMac", name: "KakaoTalk")

    func pick(_ text: String, running: [App]? = nil, front: App? = nil, installed: Set<String> = []) -> TargetPick.Pick? {
        TargetPick.choose(text: text, running: running ?? [safari, notes, chrome, slack], front: front ?? safari,
                          installed: { installed.contains($0) })
    }

    func testTheAppInViewByDefault() {
        XCTAssertEqual(pick("검색창에 Jev 입력해 줘"), TargetPick.Pick(app: safari, launch: false, named: false))
        XCTAssertNil(TargetPick.choose(text: "hi", running: [], front: nil, installed: { _ in true }))
    }

    func testARunningAppTheRequestNames() {
        XCTAssertEqual(pick("Slack에서 팀에 인사해 줘")?.app, slack)
        XCTAssertEqual(pick("open google chrome and search")?.app, chrome)  // longest name
        XCTAssertEqual(pick("슬랙으로 보내 줘")?.app, slack)  // Korean alias + particle
        XCTAssertEqual(pick("크롬에서 열어")?.app, chrome)
        XCTAssertTrue(pick("Slack에서")!.named)
    }

    func testEverydayWordsAreNotApps() {
        XCTAssertEqual(pick("take notes on this page")?.app, safari)  // "notes" alone is a word
        XCTAssertEqual(pick("open the Notes app")?.app, notes)
        XCTAssertEqual(pick("메모리 사용량 알려 줘")?.app, safari)  // 메모리 is not 메모
        XCTAssertEqual(pick("메모 앱에 적어 줘")?.app, notes)
        XCTAssertEqual(pick("slacking off")?.app, safari)  // inside another word
        let cursor = App(bundleID: "com.todesktop.cursor", name: "Cursor")
        XCTAssertEqual(pick("move the cursor to the top", running: [safari, cursor])?.app, safari)
        XCTAssertEqual(pick("open the Cursor app", running: [safari, cursor])?.app, cursor)
        XCTAssertEqual(pick("사파리가 느려")?.app, safari)
        XCTAssertEqual(pick("사파리아 열어", front: notes)?.app, notes)  // not a particle
    }

    func testAKnownAppThatIsNotRunningOpensQuietly() {
        XCTAssertEqual(pick("카톡 열어서 엄마한테 보내 줘", installed: [kakao.bundleID]), TargetPick.Pick(app: kakao, launch: true, named: true))
        XCTAssertEqual(pick("카톡 열어 줘")?.app, safari)  // not installed: stay
        let running = [safari, App(bundleID: "com.kakao.KakaoTalkMac", name: "카카오톡")]
        XCTAssertEqual(pick("카톡 봐 줘", running: running), TargetPick.Pick(app: running[1], launch: false, named: true))
    }

    func testMentions() {
        XCTAssertTrue(TargetPick.mentions("safari, please", "safari"))
        XCTAssertTrue(TargetPick.mentions("in safari", "safari"))
        XCTAssertFalse(TargetPick.mentions("safariland", "safari"))
        XCTAssertTrue(TargetPick.mentions("노션에서 찾아", "노션"))
        XCTAssertFalse(TargetPick.mentions("노션스 찾아", "노션"))
        XCTAssertTrue(TargetPick.mentions("x 노션 노션에", "노션"))
    }
}
