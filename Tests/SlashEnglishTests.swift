import AppKit

/// #87 · 2026-10-12: 순수 세션 정책과 실제 조합 코어의 경계 연동 검사.
/// OS가 IMK의 false 반환을 실제 앱에 전달하는 과정은 설치 후 실기 검사 대상이다.
private final class SlashTextClient: ComposerClient {
    var committed = ""
    var marked = ""
    var visible: String { committed + marked }
    func insertText(_ text: String) { committed += text; marked = "" }
    func setMarkedText(_ text: String) { marked = text }
}

@main enum SlashEnglishTests {
    static func main() {
        var checks = 0
        func check(_ value: Bool, _ message: String) {
            guard value else { fatalError(message) }
            checks += 1
        }
        func step(_ session: inout SlashEnglishSession, _ text: String?, key: UInt16 = 0,
                  flags: NSEvent.ModifierFlags = [], enabled: Bool = true,
                  context: SlashEnglishSession.Context? = nil) -> SlashEnglishSession.Action {
            session.process(characters: text, keyCode: key, modifierFlagsRaw: flags.rawValue,
                            enabled: enabled, context: context)
        }
        func context(_ location: Int, length: Int = 0, text: String? = "/",
                     marked: NSRange = NSRange(location: NSNotFound, length: 0)) -> SlashEnglishSession.Context {
            SlashEnglishSession.Context(selection: NSRange(location: location, length: length),
                                        markedRange: marked, triggerText: text)
        }
        func start(_ session: inout SlashEnglishSession, at location: Int) {
            session.reset()
            check(step(&session, "/", key: 44) == .begin, "삭제 검사 세션 시작")
            check(session.captureTrigger(in: NSRange(location: location, length: 0),
                                         markedRange: NSRange(location: NSNotFound, length: 0)),
                  "확정 뒤 slash 위치 캡처")
            check(session.triggerRange == NSRange(location: location, length: 1), "UTF16 한 글자만 추적")
        }

        // 2026-11-07 (#178, 리뷰 docs-license-F-10): 실행마다 새 UUID 이름을 쓰면 macOS가 removePersistentDomain 뒤에도 빈 plist(42바이트)를
        // ~/Library/Preferences에 남겨 실행 횟수만큼 쌓였다(이 Mac에서 71개 — 그중 7개는 검사 실패로 defer가 안 돌아 값이 든 채 남았다).
        // 고정 이름을 쓰면 파일이 하나로 고정된다. 시작할 때도 비워, 앞서 중단된 실행이 남긴 값이 섞이지 않게 한다.
        // 같은 Mac에서 이 스크립트를 동시에 두 번 돌리지 않는다(두 실행이 같은 도메인을 쓴다).
        let suiteName = "com.hyunjincho.haneulkeyboard.slash-tests"
        UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        check(SlashEnglishSession.defaultEnabled, "사용자 승인 기본 ON")
        check(SlashEnglishSession.isEnabled(in: defaults), "미저장 값은 ON")
        defaults.set(false, forKey: SlashEnglishSession.defaultsKey)
        check(!SlashEnglishSession.isEnabled(in: UserDefaults(suiteName: suiteName)!), "OFF 재로드")
        defaults.set(true, forKey: SlashEnglishSession.defaultsKey)
        check(SlashEnglishSession.isEnabled(in: UserDefaults(suiteName: suiteName)!), "ON 재로드")
        defaults.set(false, forKey: "haneul.autoEnglishEnabled")
        defaults.set(["example.app"], forKey: AutoConvertPolicy.disabledAppsKey)
        check(SlashEnglishSession.isEnabled(in: defaults), "자동 변환·앱별 예외와 독립")

        // 2026-12-30 (#315) 오너 결정: 숫자나 한글 바로 뒤의 `/`는 영어를 시작하지 않는다. 앞에 붙은 글자만으로 정한다.
        for left in ["남", "한글", "github로", "10원", "ㅇㅇ", "ㅏ", "\u{1102}\u{1161}\u{11B7}", "2", "12", "1.5", "ㅁ24"] {
            check(SlashEnglishSession.followsNumberOrHangul(left), "숫자·한글 뒤: \(left)")
        }
        for left in ["", "UI", "and", "km", "a24", "mp3", "i'm", " ", ":", ")", "'서울'", "남 ", "12.", "漢", "あ", "é", "👍", "２"] {
            check(!SlashEnglishSession.followsNumberOrHangul(left), "그 밖의 글자 뒤: \(left)")
        }

        var session = SlashEnglishSession()
        check(step(&session, "h") == .composeKorean, "슬래시 전 한글 경로")
        check(step(&session, "/", key: 44) == .begin, "슬래시 시작")
        for letter in "help" {
            check(step(&session, String(letter)) == .passThrough, "/help 즉시 전달")
            check(session.isActive, "영문 유지")
        }
        let nonEnding: [(String?, UInt16, NSEvent.ModifierFlags)] = [
            ("\t", 48, []), ("\u{1b}", 53, []), ("\r", 36, .command), ("\r", 36, .option),
            ("?", 44, .shift), ("/", 44, []), (".", 47, []), ("1", 18, []),
            ("\u{7f}", 51, []), ("\u{7f}", 51, .command),
            (" ", 49, .option), (" ", 49, [.control, .shift]),
            ("a", 0, .command), ("c", 8, .control), ("é", 14, .option),
            (nil, 123, [.function, .numericPad])
        ]
        for (text, key, flags) in nonEnding {
            check(step(&session, text, key: key, flags: flags) == .passThrough, "Space 외 키 전달: \(key)")
            check(session.isActive, "Space 외에는 종료하지 않음: \(key)")
        }
        // 2026-11-04 오너 결정: Return(·키패드 Enter·Shift+Return)도 종료하고 앱에 한 번 전달한다.
        for (text, key, flags): (String?, UInt16, NSEvent.ModifierFlags) in [("\r", 36, []), ("\u{3}", 76, [.numericPad]), ("\r", 36, .shift)] {
            var run = SlashEnglishSession(); _ = step(&run, "/")
            _ = step(&run, "c")
            check(step(&run, text, key: key, flags: flags) == .end && !run.isActive, "Return 종료: \(key)")
            check(step(&run, "g") == .composeKorean, "Return 뒤 한글: \(key)")
        }
        // 2026-12-30 (#285): 마지막 대문자의 Shift를 떼기 전에 누른 Space도 종료하고 앱에 한 번 전달한다.
        for text: String? in [" ", nil] {
            var run = SlashEnglishSession(); _ = step(&run, "/")
            _ = step(&run, "X", flags: .shift)
            check(step(&run, text, key: 49, flags: .shift) == .end && !run.isActive, "Shift+Space 종료")
            check(step(&run, "g") == .composeKorean, "Shift+Space 뒤 한글")
        }
        check(step(&session, " ", key: 49) == .end, "일반 Space 종료·전달")
        check(!session.isActive, "일반 Space 직후 한글 상태")
        check(step(&session, "g") == .composeKorean, "다음 키부터 한글")
        check(step(&session, "/", enabled: false) == .composeKorean, "OFF에서 시작 금지")
        _ = step(&session, "/")
        check(step(&session, "h", enabled: false) == .composeKorean && !session.isActive, "입력 중 OFF 즉시 초기화")
        check(step(&session, "h", enabled: true) == .composeKorean, "ON 복귀 때 과거 상태 복원 금지")
        for reason in ["입력 대상 교체", "입력 소스 비활성화", "입력 소스 활성화", "secure input", "호스트 세션 종료"] {
            _ = step(&session, "/")
            session.reset()
            check(!session.isActive && step(&session, "h") == .composeKorean, reason)
        }

        // 실제 AppKit 상수로 수정자 조합을 전수 확인한다. 하위 장치 비트·CapsLock·Fn은
        // 일반 Space를 막지 않고, Ctrl/Option/Cmd는 시작·종료 조건에 각각 적용한다. Shift+Space는 종료다(2026-12-30 #285).
        let flagBits: [NSEvent.ModifierFlags] = [.capsLock, .shift, .control, .option, .command, .function, .numericPad]
        for mask in 0..<(1 << flagBits.count) {
            var flags: NSEvent.ModifierFlags = []
            for bit in flagBits.indices where mask & (1 << bit) != 0 { flags.formUnion(flagBits[bit]) }
            session.reset()
            let action = step(&session, "/", key: 44, flags: flags)
            let shortcut = !flags.intersection([.control, .option, .command]).isEmpty
            check(action == (shortcut ? .composeKorean : .begin), "슬래시 수정자 조합 \(mask)")
            session.reset()
            _ = step(&session, "/")
            check(step(&session, " ", key: 49, flags: flags) == (shortcut ? .passThrough : .end),
                  "Space 수정자 조합 \(mask)")
        }
        for text in ["?", "／", "\\", "", "//"] {
            session.reset()
            check(step(&session, text, key: 44) == .composeKorean, "실제 슬래시 문자만 시작")
        }
        session.reset()
        _ = step(&session, "/")
        check(step(&session, " ", key: 0) == .passThrough, "물리 Space 아닌 문자로 종료 금지")
        check(step(&session, "\u{a0}", key: 49) == .passThrough, "특수 공백으로 종료 금지")
        for key: UInt16 in [44, 75] {
            session.reset()
            check(step(&session, nil, key: key) == .begin, "문자 누락 Slash/키패드 fallback")
            check(step(&session, nil, key: 49, flags: .option) == .passThrough, "문자 누락 Option+Space 유지")
            check(step(&session, nil, key: 49) == .end, "문자 누락 일반 Space 종료")
            check(step(&session, nil, key: key, flags: .shift) == .composeKorean, "문자 누락 Shift 슬래시 추측 금지")
            check(step(&session, nil, key: key, flags: .command) == .composeKorean, "문자 누락 Command 슬래시 보존")
        }

        EnglishDetector.bundledTablePath = "Resources/IM/english_bundled.txt"
        EnglishDetector.wordlistPaths = EnglishDetector.curatedWordlistNames.map { "Resources/IM/\($0).txt" }
        EnglishDetector.curatedPaths = Set(EnglishDetector.wordlistPaths)
        KoreanDictionary.wordlistPath = "Resources/IM/korean_words.txt"

        // 2026-10-20 빌드90: 시작 `/`를 실제로 지우는 이벤트만 종료한다.
        // 입력/삭제 자체는 호스트가 처리하고 다음 한글은 실제 조합기로 확인한다.
        for prefix in ["", "앞🙂 ", "이미 확정한 문장 "] {
            for suffix in ["", "abc"] {
                var run = SlashEnglishSession()
                let client = SlashTextClient()
                let composer = KoreanComposer()
                client.committed = prefix
                let anchor = (prefix as NSString).length
                start(&run, at: anchor)
                client.insertText("/")
                for key in suffix {
                    check(step(&run, String(key), context: context((client.visible as NSString).length)) == .passThrough,
                          "slash 뒤 영문은 직접 입력")
                    client.insertText(String(key))
                }
                for remaining in stride(from: suffix.count, through: 0, by: -1) {
                    let action = step(&run, "\u{7f}", key: 51,
                                      context: context((client.visible as NSString).length))
                    check(action == (remaining == 0 ? .end : .passThrough), "시작 slash를 지우는 순간만 종료")
                    client.committed.removeLast()
                }
                check(client.visible == prefix, "slash와 뒷글자 삭제가 앞 문장을 보존")
                check(!run.isActive && run.triggerRange == nil, "삭제 뒤 세션과 시작 위치 초기화")
                check(step(&run, "g") == .composeKorean, "slash 전체 삭제 뒤 다음 키는 한글")
                _ = composer.handleInput("g", client: client)
                check(client.visible == prefix + "ㅎ", "삭제 후 실제 한글 조합")
            }
        }

        // 앞의 한글 조합이 영어로 확정되면 길이가 바뀐다. 캡처는 확정된 커서 기준이다.
        do {
            var run = SlashEnglishSession()
            let client = SlashTextClient(); let composer = KoreanComposer()
            for key in "banana" { _ = composer.handleInput(String(key), client: client) }
            check(step(&run, "/") == .begin, "앞 조합이 있는 slash 시작")
            _ = composer.commit(to: client, convertEnglish: true)
            composer.completeBoundary("/")
            check(client.visible == "banana", "앞 조합의 활성 경계 확정")
            check(run.captureTrigger(in: NSRange(location: (client.visible as NSString).length, length: 0),
                                     markedRange: NSRange(location: NSNotFound, length: 0)),
                  "길이 변경 뒤 시작 위치 캡처")
            client.insertText("/")
            check(step(&run, "\u{7f}", key: 51, context: context(7)) == .end,
                  "확정 길이가 바뀌어도 slash 삭제 감지")
        }

        for flags: NSEvent.ModifierFlags in [[], .shift, .capsLock] {
            start(&session, at: 3)
            check(step(&session, "\u{7f}", key: 51, flags: flags, context: context(4)) == .end,
                  "문자 삭제 방향을 바꾸지 않는 수정자는 종료 허용")
        }
        start(&session, at: 3)
        check(step(&session, nil, key: 117, flags: [.function, .numericPad], context: context(3)) == .end,
              "forwardDelete로 시작 slash 삭제")

        for flags: NSEvent.ModifierFlags in [[], .command, .option] {
            start(&session, at: 3)
            check(step(&session, "a", key: 0, flags: .command, context: context(7)) == .passThrough,
                  "Cmd+A 자체는 앱에 전달")
            check(step(&session, "\u{7f}", key: 51, flags: flags, context: context(0, length: 7)) == .end,
                  "선택 범위에 slash가 있으면 선택 삭제 종료")
            check(step(&session, "g") == .composeKorean, "선택 삭제 뒤 한글 복귀")
        }
        start(&session, at: 3)
        check(step(&session, "\u{7f}", key: 51, context: context(4, length: 3)) == .passThrough,
              "slash 다음 글자만 선택 삭제하면 유지")
        for location in [7, 6, 4, 3, 2, 3, 4] {
            check(step(&session, nil, key: 123, flags: [.function, .numericPad],
                       context: context(location)) == .passThrough && session.isActive,
                  "좌우 이동 자체는 임시 영어를 종료하지 않음")
        }
        for flags: NSEvent.ModifierFlags in [.command, .option, .control, .function] {
            start(&session, at: 0)
            check(step(&session, "\u{7f}", key: 51, flags: flags, context: context(1)) == .passThrough,
                  "선택 없는 단어·줄·방향 변경 삭제 범위는 추측하지 않음")
            check(step(&session, "g", context: context(0, text: "")) == .composeKorean,
                  "수정자 삭제 뒤 기호가 없다고 확인되면 현재 키부터 복귀")
        }
        // 2026-11-07 (#173, 리뷰 F-1): 실제 NSTextView는 문서 끝 읽기에 빈 문자열이 아니라 nil을 준다(실측).
        // 시작 기호를 한 번이라도 읽어 본 호스트에서 nil + 커서가 시작 자리 이하면 기호가 사라진 것이다.
        for anchor in [0, 3] {
            for flags: NSEvent.ModifierFlags in [.command, .option] {
                start(&session, at: anchor)
                check(step(&session, "h", context: context(anchor + 1)) == .passThrough, "F-1 기호를 읽음")
                check(step(&session, "i", context: context(anchor + 2)) == .passThrough, "F-1 뒷글자")
                check(step(&session, "\u{7f}", key: 51, flags: flags, context: context(anchor + 3)) == .passThrough,
                      "F-1 수정자 삭제 자체는 앱에 전달")
                check(step(&session, "g", context: context(anchor, text: nil)) == .composeKorean && !session.isActive,
                      "F-1 문서 끝에서 기호가 사라지면 현재 키부터 한글: \(anchor)")
            }
            // Cmd+Backspace가 줄 전체를 지워 커서가 시작 자리보다 앞으로 가도 같다.
            start(&session, at: anchor)
            _ = step(&session, "h", context: context(anchor + 1))
            check(step(&session, "g", context: context(max(0, anchor - 1), text: nil)) == .composeKorean && !session.isActive,
                  "F-1 커서가 시작 자리 이하면 소실: \(anchor)")
        }
        // 대조: 처음부터 못 읽는 호스트(Ghostty형)는 소실을 알 수 없어 기존 보수 정책을 유지한다.
        do {
            start(&session, at: 0)
            check(step(&session, "h", context: context(1, text: nil)) == .passThrough, "F-1 대조 못 읽는 호스트")
            check(step(&session, "\u{7f}", key: 51, flags: .command, context: context(2, text: nil)) == .passThrough, "F-1 대조 수정자 삭제")
            check(step(&session, "g", context: context(0, text: nil)) == .passThrough && session.isActive,
                  "F-1 대조: 읽은 적 없으면 nil로 종료하지 않음")
            // 플래그는 세션마다 새로 시작한다 — 앞 세션에서 읽었어도 새 세션에서 못 읽으면 추측하지 않는다.
            start(&session, at: 0)
            _ = step(&session, "h", context: context(1))
            session.reset()
            start(&session, at: 0)
            check(step(&session, "g", context: context(0, text: nil)) == .passThrough && session.isActive,
                  "F-1 대조: 읽은 기록은 세션을 넘지 않음")
        }
        // 대조: 읽어 본 호스트라도 커서가 기호 뒤거나, 범위 선택·조합 중·위치 불명이면 일시적 읽기 실패로 본다.
        for snapshot in [context(1, text: nil), context(5, text: nil),
                         context(0, length: 2, text: nil),
                         context(0, text: nil, marked: NSRange(location: 0, length: 1)),
                         context(NSNotFound, text: nil)] {
            start(&session, at: 0)
            _ = step(&session, "h", context: context(1))
            check(step(&session, "g", context: snapshot) == .passThrough && session.isActive,
                  "F-1 대조: 소실로 단정하지 않는 읽기 실패 \(snapshot.selection)")
        }

        // The first plain Backspace directly after '/' does not need substring
        // support. Later edits still require the original verified geometry.
        for capture in [true, false] {
            var run = SlashEnglishSession()
            check(step(&run, "/", key: 44) == .begin,"immediate fallback start")
            if capture {
                check(run.captureTrigger(in: NSRange(location: 0, length: 0),
                                         markedRange: NSRange(location: NSNotFound, length: 0)),
                      "immediate fallback captured caret")
            }
            check(step(&run, "\u{7f}", key: 51,
                       context: capture ? context(1,text:nil) : nil) == .end,
                  "immediate slash deletion without host readback")
            check(!run.isActive && run.triggerRange == nil,"immediate fallback clears state")
            check(step(&run, "g") == .composeKorean,"immediate fallback resumes Korean")
        }
        for triggerText: String? in ["/", nil, ""] {
            var run = SlashEnglishSession(); start(&run,at:0)
            check(step(&run,"\u{7f}",key:51,
                       context:context(NSNotFound,text:triggerText)) == .end,
                  "selection support lost after slash still permits immediate plain deletion")
            check(!run.isActive && step(&run,"g") == .composeKorean,
                  "lost selection deletion returns to Korean without retaining a trigger")
        }
        for key: UInt16 in [0,123] {
            var run = SlashEnglishSession(); start(&run,at:0)
            _ = step(&run,key == 0 ? "a" : nil,key:key)
            // 2026-11-04: `/a` 뒤 커서는 2(왼쪽 이동이면 1). 예전 값 1은 a를 친 경우와 맞지 않았다.
            check(step(&run,"\u{7f}",key:51,context:context(key == 0 ? 2 : 1,text:nil)) == .passThrough,
                  "intervening text or navigation invalidates immediate fallback")
            // 2026-11-04 (#87 오너 신고): 글자 한 개(a)를 치고 지운 뒤의 일반 Backspace는 시작 기호 삭제다 —
            // 예전에는 영어로 남는 것을 정답으로 적어 두었다(이번 버그). 이동 키가 끼면 지금도 추측하지 않는다.
            check(step(&run,"\u{7f}",key:51,context:context(NSNotFound,text:nil)) == (key == 0 ? .end : .passThrough),
                  "counted typing lets unavailable geometry end at the slash; navigation still does not")
        }
        start(&session,at:0)
        check(step(&session,"\u{7f}",key:51,
                   context:context(NSNotFound,text:nil,marked:NSRange(location:0,length:1))) == .passThrough,
              "an active marked range blocks lost-selection fallback")
        for flags: NSEvent.ModifierFlags in [.command,.option,.control,.function] {
            var run = SlashEnglishSession(); _ = step(&run,"/")
            check(step(&run,"\u{7f}",key:51,flags:flags) == .passThrough,
                  "unknown host does not guess modified deletion")
        }
        start(&session,at:0)
        check(step(&session,"\u{7f}",key:51,context:context(7,text:nil)) == .passThrough,
              "readable caret away from slash blocks immediate fallback")
        for (delimiter,key,flags): (String,UInt16,NSEvent.ModifierFlags) in [
            (")",29,.shift),("]",30,[]),("}",30,.shift)
        ] {
            for text: String? in [delimiter,nil] {
                var run = SlashEnglishSession(); _ = step(&run,"/")
                check(step(&run,text,key:key,flags:flags) == .end,"closing delimiter ends slash")
                check(step(&run,"g") == .composeKorean,"closing delimiter resumes Korean")
            }
        }
        var actualCharacters = SlashEnglishSession(); _ = step(&actualCharacters,"/")
        check(step(&actualCharacters,"0",key:29,flags:.shift) == .passThrough,
              "actual characters override physical closing-parenthesis fallback")
        for flags: NSEvent.ModifierFlags in [.command,.option,.control] {
            var run = SlashEnglishSession(); _ = step(&run,"/")
            check(step(&run,")",key:29,flags:flags) == .passThrough,"modified parenthesis stays a host shortcut")
        }

        // 2026-11-04 오너 신고(#87): `/` 뒤 영어를 치고 `/`까지 전부 지운 뒤 다시 치면 한글이 아니라 영어가 나왔다.
        // 글자 조회가 안 되는 앱(터미널 등)에서는 시작 기호가 지워졌는지 확인할 길이 없었다.
        // → `/` 뒤에 친 글자 수만 세어(내용은 저장하지 않는다) 0에서 누른 일반 Backspace를 시작 기호 삭제로 본다.
        // 호스트 세 유형: 조회 전무(context 없음) · 커서가 늘 시작 자리(Ghostty형) · 커서는 맞고 글자만 없음.
        enum Host: CaseIterable { case none, frozenCaret, caretOnly }
        func hostContext(_ host: Host, typed: Int) -> SlashEnglishSession.Context? {
            switch host {
            case .none: return nil
            case .frozenCaret: return context(0, text: nil)
            case .caretOnly: return context(1 + typed, text: nil)
            }
        }
        func startHost(_ run: inout SlashEnglishSession, _ host: Host) {
            run.reset()
            check(step(&run, "/", key: 44) == .begin, "조회 제한 호스트 시작")
            if host != .none {
                check(run.captureTrigger(in: NSRange(location: 0, length: 0),
                                         markedRange: NSRange(location: NSNotFound, length: 0)), "시작 위치 캡처")
            }
        }
        for host in Host.allCases {
            for word in ["abc", "Help", "é1", ""] {
                var run = SlashEnglishSession(); startHost(&run, host)
                var typed = 0
                for key in word {
                    let flags: NSEvent.ModifierFlags = key == "é" ? .option : (key.isUppercase ? .shift : [])
                    check(step(&run, String(key), key: 0, flags: flags, context: hostContext(host, typed: typed)) == .passThrough,
                          "slash 뒤 글자 전달: \(host)")
                    typed += 1
                }
                while typed > 0 {
                    check(step(&run, "\u{7f}", key: 51, context: hostContext(host, typed: typed)) == .passThrough && run.isActive,
                          "뒷글자 삭제는 영어 유지: \(host) \(word)")
                    typed -= 1
                }
                check(step(&run, "\u{7f}", key: 51, context: hostContext(host, typed: 0)) == .end,
                      "조회 없이도 시작 slash 삭제를 알아챈다: \(host) \(word)")
                check(!run.isActive && step(&run, "g") == .composeKorean, "전부 지운 뒤 다음 키는 한글: \(host) \(word)")
            }
            // 셀 수 없는 편집이 끼면 추측하지 않는다(기존 보수 정책 유지).
            for (text, key, flags): (String?, UInt16, NSEvent.ModifierFlags) in [
                (nil, 123, [.function, .numericPad]), ("v", 9, .command), ("\u{7f}", 51, .option),
                ("", 14, .option), ("\t", 48, []), (nil, 117, [.function])
            ] {
                var run = SlashEnglishSession(); startHost(&run, host)
                _ = step(&run, "a", key: 0, context: hostContext(host, typed: 0))
                _ = step(&run, text, key: key, flags: flags, context: hostContext(host, typed: 1))
                for _ in 0..<3 {
                    check(step(&run, "\u{7f}", key: 51, context: hostContext(host, typed: 0)) == .passThrough && run.isActive,
                          "셀 수 없는 편집 뒤에는 개수로 종료하지 않음: \(host) \(key)")
                }
            }
        }
        // 2026-12-30 (#290): 글자를 못 읽는 앱에서 개수를 놓친 뒤에는 커서의 화면 위치로 시작 기호가 지워졌는지 본다.
        do {
            let origin = NSRect(x: 40, y: 300, width: 0, height: 18)
            func at(_ x: CGFloat, y: CGFloat = 300, height: CGFloat = 18) -> SlashEnglishSession.Context {
                var made = context(0, text: nil); made.caret = NSRect(x: x, y: y, width: 0, height: height); return made
            }
            func begin(_ run: inout SlashEnglishSession, caret: NSRect? = origin) {
                run.reset(); _ = step(&run, "/", key: 44)
                _ = run.captureTrigger(in: NSRange(location: 0, length: 0),
                                       markedRange: NSRange(location: NSNotFound, length: 0), caret: caret)
            }
            // (앞에서 커서가 따라오는 것을 봤는지, 개수를 놓쳤는지, 다음 키의 커서) → 한글로 돌아오는지
            for (advanced, lost, snapshot, ends) in [
                (true, true, at(40), true), (true, true, at(40.4), true), (true, true, at(8), true),
                (true, true, at(49), false), (true, true, at(40, y: 282), false), (true, true, at(40, height: 0), false),
                (true, true, at(.nan), false), (true, true, context(0, text: nil), false),
                (false, true, at(40), false), (true, false, at(40), false),
            ] {
                for (text, key) in [("g", UInt16(5)), ("\u{7f}", 51)] where lost || key != 51 {
                    var run = SlashEnglishSession(); begin(&run)
                    _ = step(&run, "a", context: at(advanced ? 49 : 40))
                    if lost { _ = step(&run, "\t", key: 48, context: at(advanced ? 58 : 40)) }
                    let action = step(&run, text, key: key, context: snapshot)
                    check((action == .composeKorean) == ends && run.isActive != ends,
                          "커서 화면 위치 판정 advanced=\(advanced) lost=\(lost) \(key)")
                }
            }
            var run = SlashEnglishSession(); begin(&run)
            _ = step(&run, "a", context: at(49)); _ = step(&run, "\t", key: 48, context: at(58))
            for (text, key, flags): (String?, UInt16, NSEvent.ModifierFlags) in [
                (nil, 123, [.function, .numericPad]), ("\t", 48, []), ("a", 0, .control)
            ] {
                check(step(&run, text, key: key, flags: flags, context: at(40)) == .passThrough && run.isActive,
                      "이동·단축키 자체로는 끝내지 않음 \(key)")
            }
            check(step(&run, "/", key: 44, context: at(40)) == .begin && !run.wantsCaret, "지운 자리의 새 slash는 새 세션")
            begin(&run)
            check(run.wantsCaret, "따라오는지 확인하기 전에는 위치가 필요")
            _ = step(&run, "a", context: at(49))
            check(!run.wantsCaret, "확인했고 개수를 알면 위치를 읽지 않음")
            _ = step(&run, "\t", key: 48, context: at(58))
            check(run.wantsCaret, "개수를 놓치면 다시 필요")
            for unusable in [nil, NSRect.zero, NSRect(x: CGFloat.infinity, y: 0, width: 0, height: 18)] {
                begin(&run, caret: unusable); check(!run.wantsCaret && run.isActive, "위치를 모르는 앱은 묻지 않음")
            }
            run.reset(); check(!run.wantsCaret, "끝난 세션은 위치를 갖지 않음")
        }
        // 커서를 알려 주는 앱에서 커서가 실제로 다른 곳에 있으면(마우스 이동 등) 개수가 0이어도 종료하지 않는다.
        do {
            var run = SlashEnglishSession(); startHost(&run, .caretOnly)
            _ = step(&run, "a", key: 0, context: context(1, text: nil))
            check(step(&run, "\u{7f}", key: 51, context: context(9, text: nil)) == .passThrough && run.isActive,
                  "커서가 시작 기호 뒤가 아니면 개수로 종료하지 않음")
            check(step(&run, "\u{7f}", key: 51, context: context(8, text: nil)) == .passThrough && run.isActive,
                  "한 번 어긋난 뒤에는 개수를 믿지 않음")
        }
        // 글자를 돌려주는 앱은 지금처럼 실제 기호로 판단한다(개수보다 우선).
        do {
            var run = SlashEnglishSession(); start(&run, at: 0)
            _ = step(&run, "a", key: 0, context: context(1))
            check(step(&run, "\u{7f}", key: 51, context: context(2)) == .passThrough, "조회 앱: 뒷글자 삭제는 유지")
            check(step(&run, "\u{7f}", key: 51, context: context(5)) == .passThrough && run.isActive,
                  "조회 앱: 커서가 기호 뒤가 아니면 개수가 0이어도 유지")
        }

        // 2026-11-04 Fable 리뷰(58ca392) 재현 테스트.
        // F2: 커서를 Int.max 근처로 돌려주는 호스트에서도 덧셈 넘침으로 입력기가 죽지 않는다.
        do {
            var run = SlashEnglishSession(); _ = step(&run, "/", key: 44)
            check(run.captureTrigger(in: NSRange(location: Int.max - 1, length: 0),
                                     markedRange: NSRange(location: NSNotFound, length: 0)), "거대 커서 캡처")
            for _ in 0..<3 {
                check(step(&run, "a", key: 0, context: context(Int.max - 1, text: nil)) == .passThrough, "리뷰 F2: 넘침 없이 전달")
            }
            check(step(&run, "\u{7f}", key: 51, context: context(Int.max - 1, text: nil)) == .passThrough, "리뷰 F2: 넘침 없이 삭제 판단")
        }
        // F3: 커서가 한 번이라도 개수와 맞았던 호스트(커서는 알려 주고 글자는 못 읽음)에서, 나중에 커서가 시작 자리로
        // 옮겨지면(마우스) '움직이지 않는 커서'로 오인하지 않는다 — 실제 이동으로 보고 개수로 끝내지 않는다.
        do {
            var run = SlashEnglishSession(); startHost(&run, .caretOnly)
            _ = step(&run, "a", key: 0, context: context(1, text: nil))
            _ = step(&run, "b", key: 0, context: context(2, text: nil))
            check(step(&run, "\u{7f}", key: 51, context: context(0, text: nil)) == .passThrough && run.isActive,
                  "리뷰 F3: 시작 자리로 옮긴 뒤 Backspace는 시작 기호 삭제가 아님")
            for location in [3, 2] {
                check(step(&run, "\u{7f}", key: 51, context: context(location, text: nil)) == .passThrough && run.isActive,
                      "리뷰 F3: 한 번 어긋난 뒤엔 개수로 끝내지 않음 \(location)")
            }
        }
        // 첫 키에서 커서 스냅샷이 한 박자 늦은 호스트는 다음 키에서 맞으면 정상 호스트로 돌아온다.
        do {
            var run = SlashEnglishSession(); startHost(&run, .caretOnly)
            _ = step(&run, "a", key: 0, context: context(0, text: nil))
            _ = step(&run, "b", key: 0, context: context(2, text: nil))
            _ = step(&run, "\u{7f}", key: 51, context: context(3, text: nil))
            _ = step(&run, "\u{7f}", key: 51, context: context(2, text: nil))
            check(step(&run, "\u{7f}", key: 51, context: context(1, text: nil)) == .end, "늦은 스냅샷 호스트도 시작 기호 삭제 감지")
        }

        let unavailable = [
            context(-1, text: ""),
            context(Int.max - 1, length: 2, text: ""),
            context(1, length: -1, text: ""),
            context(1, text: "", marked: NSRange(location: 0, length: 1)),
            context(1, text: "", marked: NSRange(location: -1, length: 0)),
        ]
        for snapshot in unavailable {
            start(&session, at: 0)
            check(step(&session, "\u{7f}", key: 51, context: snapshot) == .passThrough && session.isActive,
                  "조회 불가·불완전 범위는 삭제를 확정하지 않음")
            check(step(&session, " ", key: 49, context: snapshot) == .end && session.triggerRange == nil,
                  "조회 불가여도 기존 일반 Space 종료 유지")
        }
        for text in ["", "x"] {
            start(&session, at: 0)
            check(step(&session, "g", context: context(0, text: text)) == .composeKorean,
                  "시작 기호 소실을 확인하면 현재 입력부터 한글")
            check(!session.isActive && session.triggerRange == nil, "기호 소실은 추적 상태도 삭제")
        }
        start(&session, at: 0)
        check(step(&session, "/", context: context(0, text: "")) == .begin && session.triggerRange == nil,
              "옛 slash 삭제 뒤 새 slash는 새 세션으로 시작")
        session.reset()
        check(!session.captureTrigger(in: NSRange(location: 0, length: 0),
                                      markedRange: NSRange(location: NSNotFound, length: 0)),
              "RPC 도중 reset된 세션은 늦은 캡처로 되살리지 않음")
        check(!session.isActive && session.triggerRange == nil, "캡처는 시작 동작이 아님")
        for snapshot in [context(NSNotFound), context(1, marked: NSRange(location: 0, length: 1))] {
            _ = step(&session, "/")
            check(!session.captureTrigger(in: snapshot.selection, markedRange: snapshot.markedRange)
                    && session.isActive && session.triggerRange == nil,
                  "캡처 불가 호스트는 기존 정책으로 유지")
            session.reset()
        }
        start(&session, at: 0)
        check(step(&session, "g", enabled: false, context: context(1)) == .composeKorean
                && session.triggerRange == nil, "설정 OFF도 시작 위치를 초기화")

        // 실제 KoreanComposer를 사용해 slash 앞 기존 구두점 정책과 영문 뒤 한글 복귀를 검증.
        // 앱의 일반 입력은 insertText로 모사하며 IMK 서버를 대신했다고 주장하지 않는다.
        let beginnings: [(String?, UInt16, NSEvent.ModifierFlags)] = [
            ("/", 44, []), ("/", 44, .function), (nil, 44, []),
            (nil, 44, .function), (nil, 75, .numericPad)
        ]
        for globalEnabled in [true, false] {
            for disabled in [false, true] {
                for (slashText, slashKey, slashFlags) in beginnings {
                    let composer = KoreanComposer()
                    let client = SlashTextClient()
                    var run = SlashEnglishSession()
                    composer.autoEnglishEnabled = AutoConvertPolicy.allowed(globalEnabled: globalEnabled,
                        disabledIDs: disabled ? ["example.app"] : [], clientBundleID: "example.app")
                    for key in "banana" { _ = composer.handleInput(String(key), client: client) }
                    let beforeSlash = client.visible
                    check(step(&run, slashText, key: slashKey, flags: slashFlags) == .begin,
                          "조합 중 Fn·문자 누락 slash도 단어 시작 제한 없음")
                    composer.commit(to: client, convertEnglish: true)
                    composer.completeBoundary("/")
                    check(composer.lastConversion == nil && !composer.lastCommitWasEnglish,
                          "slash 경계는 이전 변환·영어 문맥 초기화")
                    client.insertText("/")
                    let expectedPrefix = globalEnabled && !disabled ? "banana" : beforeSlash
                    check(client.visible == expectedPrefix + "/", "슬래시 앞 기존 자동 변환 정책")
                    for key in "help" {
                        check(step(&run, String(key)) == .passThrough, "auto OFF·앱별 예외에서도 영어 전달")
                        client.insertText(String(key))
                    }
                    check(client.visible == expectedPrefix + "/help" && client.marked.isEmpty, "즉시 영문, 조합 없음")
                    check(step(&run, " ", key: 49) == .end, "연동 일반 Space 종료")
                    composer.resetEnglishContext()
                    client.insertText(" ")
                    check(step(&run, "g") == .composeKorean, "연동 한글 복귀")
                    _ = composer.handleInput("g", client: client)
                    check(client.visible == expectedPrefix + "/help ㅎ", "공백 한 번 + 다음 한글")
                }
            }
        }
        for personalBlock in [true, false] {
            let composer = KoreanComposer()
            let client = SlashTextClient()
            for key in "banana" { _ = composer.handleInput(String(key), client: client) }
            let original = client.visible
            defaults.set(personalBlock ? ["banana"] : [], forKey: PersonalDictionary.Keys.block)
            composer.personalDictionary = PersonalDictionary.load(from: defaults)
            composer.commit(to: client, convertEnglish: true)
            composer.completeBoundary("/")
            check(client.visible == (personalBlock ? original : "banana"), "slash 앞 개인 사전 재로드 정책")
        }

        // 2026-11-12 (#224, 리뷰 input-core-F-4): 글자를 넣는 키에서 읽은 커서가 슬래시 낱말을 떠났으면 그 키부터 한글.
        do { // 시작 기호 앞으로(위 줄 맨 앞 클릭·화살표)
            start(&session, at: 4)
            for (index, letter) in "usr".enumerated() {
                check(step(&session, String(letter), context: context(5 + index)) == .passThrough, "F-4 슬래시 낱말 입력")
            }
            check(step(&session, nil, key: 126, flags: [.function, .numericPad], context: context(8)) == .passThrough && session.isActive,
                  "F-4 위아래 이동 키 자체는 종료하지 않음")
            check(step(&session, "r", context: context(0)) == .composeKorean && !session.isActive, "F-4 시작 기호 앞이면 한글")
        }
        do { // 뒤쪽 다른 줄 클릭: 센 글자 수보다 뒤
            start(&session, at: 0)
            for (index, letter) in "usr".enumerated() {
                _ = step(&session, String(letter), context: context(1 + index))
            }
            check(step(&session, "d", context: context(10)) == .composeKorean && !session.isActive, "F-4 슬래시 낱말 뒤쪽이면 한글")
        }
        do { // 기호 바로 앞: 커서가 맞은 적 있는 호스트만 떠난 것으로 본다.
            start(&session, at: 3)
            _ = step(&session, "u", context: context(4))
            check(step(&session, "x", context: context(3)) == .composeKorean, "F-4 맞은 적 있는 호스트에서 기호 바로 앞")
            start(&session, at: 3)
            check(step(&session, "u", context: context(3)) == .passThrough && session.isActive,
                  "F-4 대조: 시작 직후 한 박자 늦은 커서(시작 자리)는 이동이 아님")
        }
        do { // 대조: 낱말 안에서 고치기·끝·개수를 놓친 뒤는 영어 유지
            start(&session, at: 0)
            for (index, letter) in "usr".enumerated() { _ = step(&session, String(letter), context: context(1 + index)) }
            check(step(&session, "x", context: context(3)) == .passThrough && session.isActive, "F-4 대조: 낱말 안 삽입")
            check(step(&session, "y", context: context(5)) == .passThrough && session.isActive, "F-4 대조: 낱말 끝(센 수와 같음)")
            check(step(&session, nil, key: 125, flags: [.function, .numericPad], context: context(6)) == .passThrough, "F-4 대조: 이동 키")
            check(step(&session, "z", context: context(40)) == .passThrough && session.isActive,
                  "F-4 대조: 이동 키로 개수를 놓친 뒤의 뒤쪽은 판단하지 않음")
            start(&session, at: 2)
            _ = step(&session, "u", context: context(3))
            check(step(&session, "\u{7f}", key: 51, context: context(0)) == .passThrough && session.isActive,
                  "F-4 대조: 글자를 넣지 않는 키는 이 규칙을 쓰지 않음")
            check(step(&session, "x", context: context(1, length: 3)) == .passThrough && session.isActive,
                  "F-4 대조: 선택 범위가 있으면 판단하지 않음")
            start(&session, at: 2)
            check(step(&session, "u", context: context(0, text: nil)) == .passThrough && session.isActive,
                  "F-4 대조: 기호를 못 읽으면 판단하지 않음")
        }
        // 2026-11-12 (#224, 리뷰 input-core-F-5): 시작 자리를 다시 잡을 수 있다. 2026-12-30 (#315): 첫 키가 아니어도 글자 수를 아는 동안은 된다.
        do {
            start(&session, at: 1)
            check(session.relocateTrigger(to: 3) && session.triggerRange == NSRange(location: 3, length: 1), "F-5 시작 자리 다시 잡기")
            check(step(&session, "o", context: context(4)) == .passThrough && session.isActive, "F-5 다시 잡은 자리로 계속")
            check(session.typedAfterTrigger == 1 && session.relocateTrigger(to: 0) && session.triggerRange == NSRange(location: 0, length: 1),
                  "F-5 글자 수를 아는 동안은 다시 잡음")
            check(!session.relocateTrigger(to: -1) && !session.relocateTrigger(to: NSNotFound), "F-5 없는 자리로는 옮기지 않음")
            _ = step(&session, "\u{f702}", key: 123, context: context(1))
            check(session.typedAfterTrigger == nil && !session.relocateTrigger(to: 3) && session.triggerRange == NSRange(location: 0, length: 1),
                  "F-5 이동 키로 글자 수를 놓친 뒤에는 바꾸지 않음")
            session.reset()
            check(!session.relocateTrigger(to: 0), "F-5 세션 밖에서는 바꾸지 않음")
        }
        // 2026-12-30 (#315): `/` 앞에 무엇이 붙었는지는 다음 키에서 한 번만 정한다.
        for (left, followsDigit, stays): (String?, Bool, Bool) in [("남",false,false), ("2",false,false), ("",true,true), (" ",true,true), ("a",true,true),
                                                                    (nil,true,false), (nil,false,true)] {
            start(&session, at: 1)
            check(!session.needsLeft, "앞 글자를 따로 묻지 않으면 정할 것이 없음")
            session.decideLeftOnNextKey(ifUnreadable: followsDigit)
            check(session.isActive && session.needsLeft, "다음 키까지는 영어로 둠")
            session.decide(left: left)
            check(session.isActive == stays && !session.needsLeft, "앞 글자로 정함: \(left ?? "모름") \(followsDigit)")
            session.decide(left: "남"); check(session.isActive == stays, "두 번 정하지 않음: \(left ?? "모름")")
        }
        do { // 2026-12-30 (#315): 조합한 적이 없는 문서는 조합 범위를 길이까지 NSNotFound로 준다. 자리를 잡고 삭제도 알아챈다.
            let none = NSRange(location: NSNotFound, length: NSNotFound)
            session.reset(); check(step(&session, "/") == .begin, "새 문서의 시작")
            check(session.captureTrigger(in: NSRange(location: 2, length: 0), markedRange: none), "새 문서에서도 시작 자리를 잡음")
            check(step(&session, "u", context: context(3, marked: none)) == .passThrough && session.isActive, "새 문서에서 영어 이어 치기")
            check(step(&session, "\u{7f}", key: 51, context: context(4, marked: none)) == .passThrough && session.isActive, "새 문서에서 뒷글자 지우기")
            check(step(&session, "\u{7f}", key: 51, context: context(3, marked: none)) == .end && !session.isActive, "새 문서에서 시작 기호 지우기")
        }
        do {
            session.reset(); session.decideLeftOnNextKey(ifUnreadable: true)
            check(!session.needsLeft, "세션 밖에서는 기다리지 않음")
            start(&session, at: 1); session.decideLeftOnNextKey(ifUnreadable: true); session.reset(); start(&session, at: 1)
            check(!session.needsLeft, "끝난 `/`의 기다림은 다음 `/`로 넘어가지 않음")
        }
        print("SlashEnglishTests: \(checks) passed, 0 failed")
    }
}
