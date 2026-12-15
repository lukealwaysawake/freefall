import Foundation

/// Which app a background request works in, so the user can keep using
/// everything else meanwhile: an app the request names (one that is running,
/// or a well-known one to open quietly), else the app the user was looking at
/// when they asked. Freefall then sees only that app's windows and sends its
/// input to that app alone.
public enum TargetPick {
    public struct App: Equatable, Sendable {
        public var bundleID: String
        public var name: String
        public init(bundleID: String, name: String) {
            self.bundleID = bundleID
            self.name = name
        }
    }

    public struct Pick: Equatable, Sendable {
        public var app: App
        /// Not running yet: open it without bringing it to the front.
        public var launch: Bool
        /// Named in the request (else it is the app the user was in).
        public var named: Bool
    }

    /// Names people say for common apps, Korean included. Only distinctive
    /// ones: a word like "사진" or "mail" is too often not about the app.
    public static let aliases: [(words: [String], app: App)] = [
        (["사파리", "safari"], App(bundleID: "com.apple.Safari", name: "Safari")),
        (["크롬", "chrome"], App(bundleID: "com.google.Chrome", name: "Google Chrome")),
        (["파인더", "finder"], App(bundleID: "com.apple.finder", name: "Finder")),
        (["메모 앱", "메모앱", "메모장"], App(bundleID: "com.apple.Notes", name: "Notes")),
        (["텍스트 편집기", "텍스트편집기", "textedit"], App(bundleID: "com.apple.TextEdit", name: "TextEdit")),
        (["미리보기"], App(bundleID: "com.apple.Preview", name: "Preview")),
        (["계산기", "calculator"], App(bundleID: "com.apple.calculator", name: "Calculator")),
        (["터미널", "terminal"], App(bundleID: "com.apple.Terminal", name: "Terminal")),
        (["캘린더", "calendar app"], App(bundleID: "com.apple.iCal", name: "Calendar")),
        (["슬랙", "slack"], App(bundleID: "com.tinyspeck.slackmacgap", name: "Slack")),
        (["노션", "notion"], App(bundleID: "notion.id", name: "Notion")),
        (["카카오톡", "카톡", "kakaotalk"], App(bundleID: "com.kakao.KakaoTalkMac", name: "KakaoTalk")),
        (["디스코드", "discord"], App(bundleID: "com.hnc.Discord", name: "Discord")),
        (["스포티파이", "spotify"], App(bundleID: "com.spotify.client", name: "Spotify")),
    ]

    /// Running app names that are everyday words: they count only as
    /// "<name> app" / "<name> 앱".
    public static let generic: Set<String> = [
        "mail", "notes", "music", "maps", "photos", "books", "news", "home", "clock", "weather", "stocks",
        "messages", "reminders", "calendar", "contacts", "freeform", "shortcuts", "podcasts", "tv", "preview",
        "passwords", "journal", "phone", "games", "tips", "settings", "system settings", "find my", "image playground",
        "zoom", "word", "teams", "linear", "things", "bear", "craft", "spark", "cursor", "code", "arc", "mimestream",
        "메일", "메모", "음악", "지도", "사진", "도서", "뉴스", "홈", "시계", "날씨", "주식", "메시지", "미리 알림",
        "캘린더", "연락처", "단축어", "팟캐스트", "설정", "시스템 설정", "전화", "게임", "암호",
    ]

    /// Korean particles that may follow a name ("사파리에서", "슬랙으로").
    static let particles = ["에서", "에게", "으로", "로", "에", "을", "를", "이", "가", "은", "는", "의", "도", "랑", "하고", "앱", " 앱", "만"]

    public static func choose(text: String, running: [App], front: App?, installed: (String) -> Bool) -> Pick? {
        let t = text.lowercased()
        // 1. A running app the request names; the longest name wins ("Google Chrome" over "Chrome").
        let named = running
            .filter { app in
                let n = app.name.lowercased()
                guard n.count >= 2 else { return false }
                return generic.contains(n) ? mentions(t, n + " app") || mentions(t, n + " 앱") || mentions(t, n + "앱") : mentions(t, n)
            }
            .max { $0.name.count < $1.name.count }
        if let app = named { return Pick(app: app, launch: false, named: true) }
        // 2. A well-known app by a name people say, running or not.
        for (words, app) in aliases where words.contains(where: { mentions(t, $0) }) {
            if let r = running.first(where: { $0.bundleID.lowercased() == app.bundleID.lowercased() }) {
                return Pick(app: r, launch: false, named: true)
            }
            if installed(app.bundleID) { return Pick(app: app, launch: true, named: true) }
        }
        // 3. The app the user was looking at.
        return front.map { Pick(app: $0, launch: false, named: false) }
    }

    /// `name` appears in `text` as a word: Latin names on word boundaries,
    /// Korean ones followed by nothing, a space, punctuation or a particle
    /// ("메모리" is not "메모").
    public static func mentions(_ text: String, _ name: String) -> Bool {
        guard !name.isEmpty else { return false }
        var from = text.startIndex
        while let r = text.range(of: name, range: from..<text.endIndex) {
            from = r.upperBound
            let before = r.lowerBound == text.startIndex ? nil : text[text.index(before: r.lowerBound)]
            let after = r.upperBound == text.endIndex ? nil : text[r.upperBound]
            if let b = before, isWordChar(b) { continue }  // inside another word
            guard let a = after else { return true }
            if !isWordChar(a) { return true }
            if isHangul(a), particles.contains(where: { text[r.upperBound...].hasPrefix($0) }) { return true }
        }
        return false
    }

    static func isHangul(_ c: Character) -> Bool { c.unicodeScalars.allSatisfy { (0xAC00...0xD7A3).contains($0.value) || (0x3131...0x318E).contains($0.value) } }
    static func isWordChar(_ c: Character) -> Bool { c.isLetter || c.isNumber }
}
