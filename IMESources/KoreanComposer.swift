import Foundation

/// Abstraction over the IMK client so the composer stays testable without
/// InputMethodKit (HaneulInputController wraps IMKTextInput in an adapter).
protocol ComposerClient {
    /// Insert finalized text at the cursor (replaces any marked text).
    func insertText(_ text: String)
    /// Show composition-in-progress text, cursor pinned at the end.
    /// An empty string clears the marked text.
    func setMarkedText(_ text: String)
}

/// Stateful Hangul word composer driven by 2-set jamo input.
///
/// Completed syllables accumulate into a word-level buffer (shown as marked
/// text) instead of committing eagerly. The whole word commits at a boundary:
/// space/punctuation, modifier shortcut, focus change, or deactivate.
/// Digits stay in the word for registered identifiers (#5) or quantities (#82).
/// At that point, if the composed word is broken as Korean and the raw
/// keystrokes form a known English word (e.g. 메ㅔㅣㄷ ← "apple"), the
/// original keystrokes are committed instead — see EnglishDetector.
final class KoreanComposer {
    /// Gates English conversion and its particle preview. The word-level
    /// buffering itself is always on.
    var autoEnglishEnabled = true

    /// #24: 정확 curated 단어 두 개를 붙여 쓴 경우만 보수적으로 판정한다.
    var dictionaryCompoundEnabled = InputInferencePolicy.dictionaryCompoundDefault

    /// 2026-09-21 (#53): 개인 사전(변환 추가·변환 금지). 컨트롤러가 표시 갱신과
    /// 확정 전에 defaults에서 읽어 넘긴다(`autoEnglishEnabled`와 같은 시점).
    /// 조사 판정도 전체/접두어에 같은 개인 사전 정책을 적용한다.
    var personalDictionary = PersonalDictionary.empty

    /// The most recent commit, when it was English (lowercased; nil = the
    /// last commit was Korean or context was reset). Feeds EnglishDetector's
    /// context rules. The controller resets it on boundaries that end the English run.
    /// 2026-11-13 (#224, 리뷰 english-dict-F-7, 오너 결정 "지금 조건문이 잘 작동한다"): 예전 주석은 "github 뒤의 새는 한글로 남는다"였지만
    /// 트리거 목록은 2026-06-19 "앞이 영어면 무조건"으로 없어졌다 — 지금은 어떤 영어 낱말 뒤에서든 짧은 단어(새→to·내→so 등)가 바뀌고,
    /// 2026-10-14부터는 ABC로 친 영어 뒤(바깥 문맥, 설정에서 끌 수 있음)에서도 같다. 오너가 이 동작을 그대로 두기로 했다.
    private(set) var lastEnglishWord: String?
    /// #14: 전환/커서 이동 뒤 첫 단어 한 번만 소비한다. 내부 체이닝과 별개다.
    private var externalEnglishWord: String?

    func beginExternalEnglishContext(_ word: String?) {
        guard !hasPendingComposition, lastEnglishWord == nil else { return }
        externalEnglishWord = word.flatMap {
            let normalized = Contractions.normalizedKey(Array($0))
            return EnglishDetector.isExplicitEnglishContextWord(normalized) ? normalized : nil
        }
    }

    func clearExternalEnglishContext() { externalEnglishWord = nil }

    /// 판정에 쓰는 바로 앞 영어 낱말. 방금 확정한 것이 먼저이고, 없으면 커서 앞에서 읽어 둔 것이다.
    private var previousEnglishWord: String? { lastEnglishWord ?? externalEnglishWord }

    /// 직전에 영어로 변환된 단어 — (변환 전 한글, 변환 후 영어). shift+space로
    /// 영어↔한글을 토글할 때 쓴다(㉠ 직후만). 다음 입력(자모/백스페이스)이
    /// 들어오면 nil로 리셋 = "변환 직후, 다음 글자 치기 전"에만 유효.
    private(set) var lastConversion: (hangul: String, english: String)? {
        didSet {
            if lastConversion == nil {
                lastConversionUsedQuantity = false
                lastConversionOrigin = .automatic
            }
        }
    }
    private var lastConversionUsedQuantity = false
    enum ConversionOrigin { case automatic, keyboard, phonetic }
    private(set) var lastConversionOrigin: ConversionOrigin = .automatic
    var shouldRecordAutomaticRevert: Bool {
        lastConversion != nil && lastConversionOrigin == .automatic
    }

    var lastCommitWasEnglish: Bool { lastEnglishWord != nil }

    /// 2026-12-30 (#285): 활성 경계에서 한글 그대로 확정한 낱말과 실제로 친 키열. 한글을 거꾸로 풀면 Shift를 알 수 없어, 단축키로 바꾼
    /// `Haneul`이 `haneul`이 됐다. 다음 낱말을 시작하거나 커서·세션이 바뀌면 지운다. 기록·저장하지 않는 메모리 값이다(조합 중 단어와 같은 성격).
    private var keptWord: (hangul: String, keys: String)?

    /// 화면의 낱말이 방금 그 낱말이면 친 키열을 돌려준다. 앱에 바로 보낸 앞뒤 숫자(`5ㅗ무뎌ㅣ`·`ㅡ5`)는 그대로 붙인다.
    func typedKeys(for shown: String) -> String? {
        guard let kept = keptWord else { return nil }
        if shown == kept.hangul { return kept.keys }
        let lead = shown.prefix(while: AlphanumericWords.isDigit)
        let tail = shown.dropFirst(lead.count).reversed().prefix(while: AlphanumericWords.isDigit).reversed()
        guard shown.dropFirst(lead.count).dropLast(tail.count) == kept.hangul else { return nil }
        return lead + kept.keys + String(tail)
    }

    /// 2026-12-30 (#285): 지금 단어의 첫 자모에 걸린 Shift가 앞 기호(괄호·따옴표·물음표)의 Shift를 늦게 뗀 것인가.
    /// 컨트롤러가 새 단어의 첫 자모 직전에 시각으로 판단해 넣고, 그 단어가 끝나면 지운다. 단어 중간에는 바뀌지 않는다.
    private(set) var leadingShiftIsRollover = false

    /// 2026-12-30 (#285): 지우고 남은 한글에 바로 이어 치는 조각인가(`노레가`에서 `레가`를 지우고 친 `래가`). 위 값과 함께 넣고 지운다.
    /// `래가`(fork)·`재가`(work)·`밋`(alt)을 영어로 보는 근거는 단독으로 쓰지 않는 말이라는 것인데, 이 조각은 단독이 아니다.
    private var continuesHangul = false
    /// 그런 조각이 멀쩡한 한글이면 자동으로 바꾸지 않는다. 깨진 한글(`안녕` 뒤에 붙여 친 메ㅔㅣㄷ)은 영어를 친 것이라 평소대로 판정한다.
    private var keepsHangulTail: Bool {
        continuesHangul && !EnglishDetector.isBrokenAsKorean(word.map(\.text) + (buffer.isEmpty ? [] : [buffer.previewString()]))
    }

    /// 새 단어의 첫 자모 직전에만 부른다(조합 중이면 무시).
    func beginWord(leadingShiftIsRollover: Bool, continuesHangul: Bool = false) {
        guard !hasPendingComposition else { return }
        self.leadingShiftIsRollover = leadingShiftIsRollover
        self.continuesHangul = continuesHangul
    }

    /// 2026-12-30 (#304): 점 바로 뒤의 확장자(`파일.xml`)를 알아보려고 커서 바로 앞에 무엇을 보냈는지만 기억한다(글자는 남기지 않는다).
    fileprivate enum Tail { case other, ascii, dot }
    private var tail = Tail.other
    private var extensionPosition = FileExtensions.Position.notAfterDot

    private var alphanumericStartAllowed = true
    /// 활성 경계에서 확정한 수량. 바로 다음 Space 한 번 뒤 단위에만 사용한다.
    private var lastQuantity: String?
    /// 2026-11-04 (오너 신고 — CLI에서 숫자가 안 먹는다): 단어 첫머리 숫자를 조합 중 글자로 붙잡지 않고 앱에 바로 보낸다
    /// (터미널은 조합 중 글자를 키로 받지 못한다 — 1. Yes / 2. No 선택이 안 됐다). 수량·영숫자 이름 판정(10kg·3d)은
    /// 바로 앞에 보낸 숫자(소수점 하나 포함)를 기억했다가, 이어지는 단어를 확정할 때 앞에 붙여 예전 판정을 그대로 쓴다.
    /// 경계·커서 이동·삭제에서 지운다. 기록·저장하지 않는 메모리 값이다(조합 중 단어와 같은 성격).
    private var sentDigits = ""
    /// 다음 숫자·소수점을 이어 붙일 수 있는지 — 글자를 치기 시작하면 닫히고, 그 단어를 확정할 때 쓰고 지운다.
    private var sentDigitsOpen = false
    /// 2026-12-30 (#285): 기억하는 숫자(`sentDigits`, 띄어 쓴 `lastQuantity`)가 정말 글자로 들어갔는가. 터미널의 `1. Yes / 2. No`에서는 숫자 키가
    /// 선택이 되고 글자는 들어가지 않는다. 컨트롤러가 숫자를 보낼 때 거짓으로 두고, 다음 키에서 커서가 숫자만큼 움직였으면 참으로 바꾼다.
    private var digitsLanded = true

    /// 숫자 바로 다음 키에서만 받는다. 그 뒤 스페이스가 들어간 것은 숫자가 들어갔다는 뜻이 아니다.
    func confirmSentDigits() { if sentDigitsOpen { digitsLanded = true } }

    /// 선택으로 쓰였을 수 있는 한 자리 숫자 뒤의 짧은 대답인가. 개인 사전에 직접 넣은 이름(`3d`)은 그대로 따른다.
    private func mayAnswerMenu(digits: String, keys: [Character], hangul: String) -> Bool {
        !digitsLanded && digits.count == 1 && MeasurementUnits.replyLookalikes.contains(String(keys))
            && personalDictionary.decision(word: digits + String(keys), hangul: digits + hangul) != .forceConvert
    }

    /// `keepingTypedWord`는 커서가 그 낱말 뒤에 그대로 있는 경우(마침표 같은 경계, 앱이 지운 한 글자)에만 참으로 부른다.
    func resetEnglishContext(keepingTypedWord: Bool = false) {
        if !keepingTypedWord { keptWord = nil }
        tail = .other; extensionPosition = .notAfterDot
        lastQuantity = nil
        sentDigits = ""; sentDigitsOpen = false
        alphanumericStartAllowed = true
        lastEnglishWord = nil
        externalEnglishWord = nil
        // (H1) 커서 이동이 동반되는 경계(클릭·포커스이동·단축키·화살표·마침표·
        // 엔터)에서 이 메서드가 호출된다 — 그때 lastConversion도 함께 비워
        // stale 상태로 엉뚱한 위치를 교체하는 사고를 막는다. 스페이스·쉼표
        // 경계는 resetEnglishContext를 부르지 않으므로 되돌리기는 유지된다.
        lastConversion = nil
    }

    /// 2026-11-12 (#224, 리뷰 input-core-F-3): 커서 자리에 기대는 기억(영어 문맥·보낸 숫자·수량·숫자 뒤 표시·되돌림 쌍)이 남았는지.
    /// 컨트롤러가 이 값이 참일 때만 경계 뒤 커서 자리를 적어 두고, 다음 키에서 커서가 그 자리인지 한 번 대조한다(위치만 — 글자는 읽지 않는다).
    var hasCaretDependentState: Bool {
        lastEnglishWord != nil || externalEnglishWord != nil || lastQuantity != nil || !sentDigits.isEmpty
            || !alphanumericStartAllowed || lastConversion != nil || extensionPosition != .notAfterDot
    }

    /// 2026-11-12 (#224, 리뷰 input-core-F-3): 지금 조합 중으로 보이는 글자의 UTF-16 길이(조합이 없으면 0).
    /// 확정 직후 커서를 늦게 알려 주는 호스트를 위해, 확정 전후 길이 차이로 커서 자리 후보를 하나 더 만든다.
    var displayedCompositionLength: Int {
        guard hasPendingComposition else { return 0 }
        return ((lastMarkedText ?? (wordText() + buffer.previewString())) as NSString).length
    }

    /// 실제 비자모 경계를 지난 뒤 호출. 이미 밖으로 보낸 숫자 뒤에서는
    /// 새 후보를 시작하지 않아 123a24의 끝 a24만 바꾸지 않는다.
    func completeBoundary(_ character: Character?) {
        // 2026-11-04: 앱에 보낸 수량 뒤 Space는 예전 `10 ㅏㅎ → 10 kg`처럼 다음 단어의 단위 판정에 넘긴다.
        if character == " ", !sentDigits.isEmpty, autoEnglishEnabled, MeasurementUnits.isQuantity(sentDigits) {
            lastQuantity = sentDigits
        }
        if character != " " { lastQuantity = nil }
        let isDigit = character.map(AlphanumericWords.isDigit) ?? false
        // 한두 자리 숫자뿐이면 목록 번호(`1.유`)일 때가 많아 점 앞이 영어인 것으로 치지 않는다.
        let position: FileExtensions.Position = character != "." || tail == .dot ? .notAfterDot
            : tail == .ascii && !(1...2).contains(sentDigits.count) ? .afterASCIIDot : .afterDot
        sentDigits = ""; sentDigitsOpen = false
        if character != " " && character != "," { resetEnglishContext(keepingTypedWord: true) }
        alphanumericStartAllowed = !isDigit
        extensionPosition = position
        tail = character == "." ? .dot : isDigit ? .ascii : .other
    }

    /// 2026-11-04: 숫자 하나를 앱에 보내기 전(경계 처리 전)에 부른다 — 보낸 뒤 기억할 숫자열(없으면 nil).
    /// 조합 중 단어 바로 뒤의 숫자(`무게10`)는 예전처럼 수량 후보를 시작하지 않는다.
    func digitRunAfterSending(_ digit: Character) -> String? {
        if sentDigitsOpen { return sentDigits + String(digit) }
        guard !hasPendingComposition, alphanumericStartAllowed else { return nil }
        return String(digit)
    }

    /// 소수점 하나는 보낸 숫자열에 이어 붙인다(1.5kg). 이미 점이 있거나 숫자로 끝나지 않으면 끊는다.
    func pointRunAfterSending() -> String? {
        guard sentDigitsOpen, !hasPendingComposition, let last = sentDigits.last,
              AlphanumericWords.isDigit(last), !sentDigits.contains(".") else { return nil }
        return sentDigits + "."
    }

    /// 앱에 보냈고 아직 이어지는 숫자열. 없으면 nil.
    var openDigitRun: String? { sentDigitsOpen ? sentDigits : nil }

    /// 경계 처리(completeBoundary) 뒤에 부른다 — 경계가 지운 값을 이번 숫자열로 바꾼다.
    func setSentDigits(_ run: String?, landed: Bool = true) {
        sentDigits = run ?? ""
        sentDigitsOpen = run != nil
        digitsLanded = landed
    }

    /// 조합이 없을 때의 Backspace는 앱이 커서 앞 한 글자를 지운다 — 보낸 숫자열에서도 마지막 글자를 뺀다(12.5 → 12.).
    /// 경계 정리(resetEnglishContext) 전에 부르고, 결과를 setSentDigits로 되돌린다.
    func digitRunAfterHostDelete() -> String? {
        guard !sentDigits.isEmpty, !hasPendingComposition else { return nil }
        let rest = String(sentDigits.dropLast())
        return rest.isEmpty ? nil : rest
    }

    /// (M-01) shift+space 토글이 화면 텍스트를 영어↔한글로 바꾼 뒤, 내부 영어
    /// 문맥도 화면과 일치시킨다. resolveToggle은 화면만 교체하므로 이걸 호출하지
    /// 않으면 화면은 한글인데 lastEnglishWord는 영어로 남아 다음 단어가 잘못
    /// 변환된다(예: "want "→"ㅈ무ㅅ " 되돌린 뒤 "to "의 새가 다시 to로 변환).
    /// lastConversion은 (hangul, english)를 그대로 유지해 연속 토글을 가능케 한다.
    /// - toEnglish: 토글 결과가 영어면 true(영어 문맥 복원), 한글이면 false(끊김).
    func applyToggle(toEnglish: Bool, hangul: String, english: String,
                     origin: ConversionOrigin? = nil) {
        externalEnglishWord = nil
        lastQuantity = nil
        let samePair = lastConversion?.hangul == hangul && lastConversion?.english == english
        let conversionOrigin = origin ?? (samePair ? lastConversionOrigin : .keyboard)
        let quantityToggle = lastConversionUsedQuantity
            && samePair
        // 발음 변환은 한국어 문장 안에서 의도적으로 바꾼 한 단어다.
        // 이를 근거로 뒤의 정상 한글까지 자동 영타 변환하지 않는다.
        lastEnglishWord = toEnglish && conversionOrigin != .phonetic && !quantityToggle && Self.isEnglishText(english)
            ? english.lowercased() : nil
        lastConversion = (hangul: hangul, english: english)
        lastConversionUsedQuantity = quantityToggle
        lastConversionOrigin = conversionOrigin
    }

    /// 2026-11-07 (#173, 독립 리뷰 A-P2-1): 되돌리기가 화면에 반영되지 않았다고 확인되면 끊어 둔 문맥을 끊기 전 값으로 되돌린다.
    /// `applyToggle(toEnglish: true)`를 쓰면 원래 문맥을 넘기지 않던 단어(`apple'`·문맥 전용 동형어)에도 문맥이 생긴다.
    func restoreEnglishContext(_ word: String?) { lastEnglishWord = word }

    /// 2026-10-06 (#76): 숫자·NFD 자모도 단어의 일부다. 아포스트로피는
    /// 양쪽에 단어 문자가 있을 때만 내부 연결자로 취급한다(여는 따옴표 보호).
    static func isWordChar(_ c: unichar) -> Bool {
        (0x30...0x39).contains(c) || (0x61...0x7A).contains(c) || (0x41...0x5A).contains(c)
            || (0xAC00...0xD7A3).contains(c) || (0x3130...0x318F).contains(c)
            || (0x1100...0x11FF).contains(c)
    }

    private static func isApostrophe(_ c: unichar) -> Bool { c == 0x27 || c == 0x2019 }

    private static func hasLeftBoundary(_ s: NSString, start: Int, atDocStart: Bool) -> Bool {
        guard start > 0 else { return atDocStart }
        let previous = s.character(at: start - 1)
        if isWordChar(previous) { return false }
        if isApostrophe(previous) {
            if start == 1 { return atDocStart } // 읽기 창 밖의 접두어를 모르면 포기
            return !isWordChar(s.character(at: start - 2))
        }
        return true
    }

    /// 2026-11-07 (#173, 리뷰 F-3 오너 결정): 되돌리기가 커서 뒤로 건너뛰는 글자는 같은 줄의 공백과 닫는 기호·따옴표뿐이다.
    /// 예전엔 단어 글자가 아니면 전부 건너뛰어 다음 줄 들여쓰기·이모지·한자 뒤에서 앞 단어가 조용히 바뀌었다.
    /// 그 밖의 글자(줄바꿈 포함)를 만나면 바꾸지 않고 스페이스를 앱에 넘긴다.
    /// 같은 날 루트 판단: "공백"에 NBSP도 넣는다 — 크롬 계열 contenteditable이 줄 끝 공백을 NBSP로 줄 수 있어
    /// 안 넣으면 변환 직후 되돌리기가 깨질 수 있다(실기기 미확인).
    private static func isSkippableTrailing(_ c: unichar) -> Bool {
        switch c {
        case 0x20, 0x09, 0xA0,           // 스페이스·탭·NBSP
             0x21, 0x3F, 0x2E, 0x2C,     // ! ? . ,
             0x29, 0x5D, 0x7D,           // ) ] }
             0x27, 0x22, 0x2019, 0x201D: // ' " ’ ”
            return true
        default:
            return false
        }
    }

    /// 원본 UTF-16 범위를 유지한다. 내부 숫자/아포스트로피를 포함하되
    /// 끝의 따옴표·구두점은 제자리에 남긴다. 숫자만 있으면 변환 함수가 거부한다.
    static func wordBeforeCursor(before: String, atDocStart: Bool) -> (word: String, trailing: Int)? {
        let s = before as NSString
        var end = s.length
        while end > 0, !isWordChar(s.character(at: end - 1)) {
            guard isSkippableTrailing(s.character(at: end - 1)) else { return nil }
            end -= 1
        }
        var start = end
        while start > 0 {
            let c = s.character(at: start - 1)
            if isWordChar(c) { start -= 1; continue }
            if isApostrophe(c), start > 1, start < end,
               isWordChar(s.character(at: start - 2)), isWordChar(s.character(at: start)) {
                start -= 1; continue
            }
            break
        }
        guard start < end, hasLeftBoundary(s, start: start, atDocStart: atDocStart) else { return nil }
        return (s.substring(with: NSRange(location: start, length: end - start)), s.length - end)
    }

    /// 저장된 전체 변환 쌍을 먼저 대조한 뒤 경계 문자를 건너뛴다.
    /// 이 순서로 a24/800T뿐 아니라 i'처럼 끝의 아포스트로피도 되돌릴 수 있다.
    /// 2026-11-12 (#224, 리뷰 input-core-F-6): `requireLeftBoundary: false`는 커서가 방금 우리가 넣은 자리 그대로라고 확인됐을 때만 쓴다
    /// (컨트롤러의 커서 자리 대조). 그때 커서 앞 쌍은 방금 넣은 글자라 앞 글자가 숫자·영문이어도(`안녕1apple`·`APIapple`) 그 낱말만 바꿔도 안전하다.
    /// 확인이 안 된 경우(기본값)는 지금처럼 왼쪽 경계를 묻는다 — `brand`의 `and`처럼 남의 낱말 끝을 바꾸지 않게.
    static func resolveToggle(before: String, english: String, hangul: String,
                              atDocStart: Bool, requireLeftBoundary: Bool = true)
        -> (text: String, replaceLen: Int, offsetFromEnd: Int)? {
        let s = before as NSString
        var end = s.length
        while end > 0 {
            for (original, replacement) in [(english, hangul), (hangul, english)] {
                let length = (original as NSString).length
                let start = end - length
                if length > 0, start >= 0,
                   !requireLeftBoundary || hasLeftBoundary(s, start: start, atDocStart: atDocStart),
                   s.substring(with: NSRange(location: start, length: length)) == original {
                    return (replacement, length, s.length - start)
                }
            }
            // 2026-11-07 (#173, 리뷰 F-3·F-15): 읽는 창을 넓히면서 저장 쌍도 수동 경로와 같은 글자만 건너뛴다.
            guard isSkippableTrailing(s.character(at: end - 1)) else { break }
            end -= 1
        }
        return nil
    }

    /// (T1) 되돌리기를 아예 지원할 수 없는 클라이언트인지 — IMK 비의존 순수함수.
    ///
    /// 직전에 영타 변환이 일어났다면 커서 앞에는 그 글자가 반드시 있다. 그런데도
    /// 커서를 "문서 맨 앞"(0)이라 답하거나 커서 앞 텍스트를 아예 못 읽어주는
    /// 클라이언트가 있다(Ghostty 등 일부 터미널: `selectedRange`가 항상 0,
    /// `attributedSubstring`이 nil). 터미널에 입력된 글자는 즉시 셸 프로세스
    /// 소유가 되어 앱조차 회수할 수단이 없기 때문으로, 이런 앱에서 되돌리기는
    /// 원리적으로 불가능하다 — 시도조차 하지 않는다(#30).
    /// - cursorLocation: `selectedRange().location`
    /// - didReadText: `attributedSubstring`이 nil 아닌 값을 돌려줬는지
    static func toggleUnsupported(cursorLocation: Int, didReadText: Bool) -> Bool {
        cursorLocation == 0 || !didReadText
    }

    /// (T2) 교체 요청이 클라이언트에 실제로 반영됐는지 — IMK 비의존 순수함수.
    ///
    /// Terminal.app은 읽기 API에는 정상 응답하면서 `insertText(_:replacementRange:)`의
    /// 범위 교체는 조용히 무시한다(실측: 9번 눌러도 커서가 80에서 불변). 그런데도
    /// 성공으로 믿고 키를 소비하면 되돌리기도 안 되고 스페이스까지 사라진다.
    /// 교체 자리에 옛 글자가 **그대로** 남아 있는 것이 확인될 때만 거부로 판정하고,
    /// 읽기가 안 되면(nil) 판정 불가로 보아 false를 돌려준다 — 정상 앱 회귀 방지(#30).
    /// - textAtReplacement: 교체 직후 그 자리에서 다시 읽은 텍스트(못 읽으면 nil)
    /// - previousText: 교체 전 그 자리에 있던 글자
    static func toggleWasRejected(textAtReplacement: String?, previousText: String) -> Bool {
        textAtReplacement == previousText
    }

    private var buffer = SyllableBuffer()
    /// Completed units (syllables or standalone jamo) of the current word,
    /// each paired with the keystrokes that produced it.
    private var word: [(text: String, keys: [Character])] = []
    /// Keystrokes that produced the current in-flight syllable buffer.
    private var pendingKeys: [Character] = []

    /// Safety cap — a run this long without a boundary is not a word. Spill
    /// it as Hangul rather than growing the marked text without bound.
    private let maxWordUnits = 40
    private var didSpillWord = false

    private var particlePreview: EnglishParticleSplitter.Preview?
    private var particlePreviewSuppressed = false
    private var lastMarkedText: String?

    /// 컨트롤러가 조합 범위·커서를 대조한 뒤 미확정 표시만 토글한다.
    var pendingParticlePreviewText: String? {
        particlePreview == nil ? nil : lastMarkedText
    }

    @discardableResult
    func togglePendingParticlePreview(client: ComposerClient) -> Bool {
        updateParticlePreview()
        guard particlePreview != nil else { return false }
        particlePreviewSuppressed.toggle()
        refreshMarkedText(client: client)
        return true
    }

    /// 2026-12-30 (#285): 조합·문맥 상태 전체의 복사본. 단축키로 바꾼 직후의 되돌리기(`HaneulInputController.undoShiftSpace`)처럼
    /// "바꾸기 전으로" 돌아갈 때만 쓴다. 메모리에만 있고 바로 다음 키에서 버린다(조합 중 글자와 같은 성격).
    /// 설정값(`autoEnglishEnabled`·`dictionaryCompoundEnabled`·`personalDictionary`)은 담지 않는다 — 키마다 새로 읽는 값이다.
    /// 저장 속성을 새로 더하면 여기에도 더한다. 빠뜨리면 `Tests/ComposerTests.swift`가 실패한다.
    struct Snapshot {
        fileprivate let lastEnglishWord: String?
        fileprivate let externalEnglishWord: String?
        fileprivate let lastConversion: (hangul: String, english: String)?
        fileprivate let lastConversionUsedQuantity: Bool
        fileprivate let lastConversionOrigin: ConversionOrigin
        fileprivate let keptWord: (hangul: String, keys: String)?
        fileprivate let leadingShiftIsRollover: Bool
        fileprivate let continuesHangul: Bool
        fileprivate let tail: Tail
        fileprivate let extensionPosition: FileExtensions.Position
        fileprivate let alphanumericStartAllowed: Bool
        fileprivate let lastQuantity: String?
        fileprivate let sentDigits: String
        fileprivate let sentDigitsOpen: Bool
        fileprivate let digitsLanded: Bool
        fileprivate let buffer: SyllableBuffer
        fileprivate let word: [(text: String, keys: [Character])]
        fileprivate let pendingKeys: [Character]
        fileprivate let didSpillWord: Bool
        fileprivate let particlePreview: EnglishParticleSplitter.Preview?
        fileprivate let particlePreviewSuppressed: Bool
        fileprivate let lastMarkedText: String?
    }

    func snapshot() -> Snapshot {
        Snapshot(lastEnglishWord: lastEnglishWord, externalEnglishWord: externalEnglishWord, lastConversion: lastConversion,
                 lastConversionUsedQuantity: lastConversionUsedQuantity, lastConversionOrigin: lastConversionOrigin, keptWord: keptWord,
                 leadingShiftIsRollover: leadingShiftIsRollover, continuesHangul: continuesHangul,
                 tail: tail, extensionPosition: extensionPosition, alphanumericStartAllowed: alphanumericStartAllowed,
                 lastQuantity: lastQuantity, sentDigits: sentDigits, sentDigitsOpen: sentDigitsOpen, digitsLanded: digitsLanded,
                 buffer: buffer, word: word,
                 pendingKeys: pendingKeys, didSpillWord: didSpillWord, particlePreview: particlePreview,
                 particlePreviewSuppressed: particlePreviewSuppressed, lastMarkedText: lastMarkedText)
    }

    func restore(_ state: Snapshot) {
        lastEnglishWord = state.lastEnglishWord
        externalEnglishWord = state.externalEnglishWord
        lastConversion = state.lastConversion   // nil이면 아래 두 값을 지운다(didSet) — 그래서 먼저 넣는다
        lastConversionUsedQuantity = state.lastConversionUsedQuantity
        lastConversionOrigin = state.lastConversionOrigin
        keptWord = state.keptWord
        leadingShiftIsRollover = state.leadingShiftIsRollover
        continuesHangul = state.continuesHangul
        tail = state.tail
        extensionPosition = state.extensionPosition
        alphanumericStartAllowed = state.alphanumericStartAllowed
        lastQuantity = state.lastQuantity
        sentDigits = state.sentDigits
        sentDigitsOpen = state.sentDigitsOpen
        digitsLanded = state.digitsLanded
        buffer = state.buffer
        word = state.word
        pendingKeys = state.pendingKeys
        didSpillWord = state.didSpillWord
        particlePreview = state.particlePreview
        particlePreviewSuppressed = state.particlePreviewSuppressed
        lastMarkedText = state.lastMarkedText
    }

    private func clearParticlePreview() {
        particlePreview = nil
        particlePreviewSuppressed = false
        lastMarkedText = nil
    }

    /// #84: 조합 중 등록 발음은 한 번의 단축키로 확정한다. 미등록 조합의 기존 경계 처리는 유지한다.
    var hasPendingComposition: Bool { !word.isEmpty || !buffer.isEmpty }

    /// 2026-12-30 (#315): 조합 중인 것이 Shift로 친 키 하나뿐인가 — `A/S`·`O/X`처럼 `/` 앞에 오는 약어 글자를 알아본다.
    var isSingleShiftedKey: Bool {
        let keys = word.flatMap(\.keys) + pendingKeys
        return keys.count == 1 && keys[0].isUppercase
    }

    func pendingPhoneticConversion(dictionary: PhoneticDictionary = .bundled)
        -> (hangul: String, english: String)? {
        guard !didSpillWord, alphanumericStartAllowed else { return nil }
        let hangul = wordText() + buffer.previewString()
        guard let english = dictionary.english(for: hangul) else { return nil }
        return (hangul, english)
    }

    /// marked text 교체는 조합기의 원본을 사용한다. 문서의 좌우 경계 확인은 컨트롤러가 담당한다.
    /// 일반 commit/Space 경로에서는 절대 호출하지 않는다.
    @discardableResult
    func commitPhonetic(to client: ComposerClient, dictionary: PhoneticDictionary = .bundled,
                        isCurrentSession: () -> Bool = { true }) -> Bool {
        guard let conversion = pendingPhoneticConversion(dictionary: dictionary) else { return false }
        buffer = SyllableBuffer()
        pendingKeys = []
        word = []
        didSpillWord = false
        leadingShiftIsRollover = false
        continuesHangul = false
        clearParticlePreview()
        tail = .ascii; extensionPosition = .notAfterDot
        client.insertText(conversion.english)
        client.setMarkedText("")
        // 2026-10-20: an RPC can finish a new input session before it returns.
        // Do not resurrect the old pair or erase a conversion made in the new one.
        guard isCurrentSession() else { return true }
        applyToggle(toEnglish: true, hangul: conversion.hangul, english: conversion.english, origin: .phonetic)
        return true
    }

    func handleInput(_ input: String, client: ComposerClient) -> Bool {
        guard let scalar = input.unicodeScalars.first else { return false }
        let character = Character(scalar)
        lastConversion = nil // 새 글자 입력 = 되돌리기 기회 끝
        keptWord = nil

        guard let jamo = KeyboardLayout2Set.jamo(for: character) else {
            commit(to: client, convertEnglish: true)
            return false
        }
        sentDigitsOpen = false   // 2026-11-04: 보낸 숫자 뒤 단어가 시작됐다 — 숫자는 그 단어를 확정할 때 쓴다

        switch jamo {
        case .consonant(let c):
            appendConsonant(c)
        case .vowel(let v):
            appendVowel(v)
        }
        pendingKeys.append(character)

        if word.count >= maxWordUnits {
            let hangul = wordText()
            // 2026-11-07 (#173, 리뷰 F-4): 상태를 먼저 비운 뒤 앱에 넣는다(commit과 같은 재진입 방어).
            word = []
            didSpillWord = true
            clearParticlePreview()
            lastEnglishWord = nil // spill emits Hangul — breaks English context
            if !hangul.isEmpty { client.insertText(hangul) }
        }

        refreshMarkedText(client: client)
        return true
    }

    /// #5/#82: 등록 이름 접두어 또는 단어 처음의 수량을 marked text에 붙인다.
    /// 일단 붙인 숫자는 후보가 나중에 어긋나도 경계까지 보관하고 기존 경로로 폴백한다.
    @discardableResult
    func handleDigit(_ character: Character, client: ComposerClient) -> Bool {
        guard AlphanumericWords.isDigit(character) else { return false }
        let candidate = PersonalDictionary.normalizedEnglish(String(word.flatMap(\.keys) + pendingKeys + [character]))
        let hangulCandidate = (wordText() + buffer.previewString() + String(character))
            .replacingOccurrences(of: "’", with: "'")
        let personalPrefix = personalDictionary.force.contains {
            $0.contains(where: AlphanumericWords.isDigit) && $0.hasPrefix(candidate)
        } || personalDictionary.block.contains {
            $0.contains(where: AlphanumericWords.isDigit)
                && ($0.hasPrefix(candidate) || $0.hasPrefix(hangulCandidate))
        }
        // 2026-11-04: 조합 중인 단어가 없으면 숫자는 붙잡지 않는다(앱에 바로 — 컨트롤러가 setSentDigits로 기억).
        // 글자로 시작한 단어 속 숫자(a24·mp3)는 예전처럼 단어 안에 둔다.
        // 2026-11-04 Fable 리뷰 F1·F6: 앞에 보낸 숫자에 이어진 단어(예전엔 숫자로 시작한 한 단어 10a·3ㅇ)는 예전처럼
        // 뒤 숫자도 단어 안에 둔다 — 그래야 개인 사전 10a2(추가)·3d2(금지)가 통째로 판정되고 3d2가 반쪽(3d+2)만 바뀌지 않는다.
        let continuesSentDigits = !sentDigits.isEmpty && !sentDigitsOpen
        guard !didSpillWord, hasPendingComposition, continuesSentDigits || hasBufferedDigits || (alphanumericStartAllowed
            && (AlphanumericWords.hasPrefix(candidate) || personalPrefix)) else { return false }
        lastConversion = nil
        stashBuffer()
        word.append((text: String(character), keys: [character]))
        if word.count > maxWordUnits {
            let spilled = wordText()   // 2026-11-07 (#173, 리뷰 F-4): 위 handleInput과 같은 순서
            word = []
            didSpillWord = true
            clearParticlePreview()
            lastEnglishWord = nil
            client.insertText(spilled)
        }
        refreshMarkedText(client: client)
        return true
    }

    private var hasBufferedDigits: Bool {
        word.contains { $0.keys.count == 1 && AlphanumericWords.isDigit($0.keys[0]) }
    }

    // 2026-11-13 (#229, 리뷰 input-core-F-11): 수량 소수점을 조합 안에 보관하던 handleQuantityPoint를 지웠다 — 2026-11-04 뒤로
    // 참이 될 수 없었다(무작위 60,000회에서 참 0회, #224에서 확인). 소수점은 컨트롤러의 pointRunAfterSending 경로가 맡는다.

    /// 2026-09-19 (#34): 단어에 끼워 넣은 아포스트로피 유닛의 위치 (없으면 nil).
    /// 상태 플래그가 아니라 `word`에서 매번 유도하므로, Backspace로 `'` 유닛을
    /// 지우면 "아직 `'`가 없는 단어"로 자동 복귀한다.
    private var apostropheIndex: Int? {
        word.firstIndex { $0.keys.count == 1 && Contractions.isApostrophe($0.keys[0]) }
    }

    /// 2026-09-19 (#34): 조합 중에 들어온 `'`를 **경계가 아니라 단어 내부 문자**로
    /// 흡수한다. 자모가 아니므로 text·keys 모두 친 글자 그대로인 유닛을 붙여
    /// marked text에 보이게 하고, 커밋 때 `i'm`·`don't`를 통째로 변환할 수
    /// 있게 한다. (예전엔 `'`가 active boundary라 `ㅑ`만 `i`로 변환되고 `m`은
    /// `ㅡ` 한 글자로 남아 화면에 `i'ㅡ`가 됐다.)
    ///
    /// 흡수하지 않는 경우(false를 돌려 컨트롤러의 기존 경계 처리로 넘긴다):
    ///   - 단어가 비어 있을 때 → 여는 따옴표다 (`'안녕`)
    ///   - 이미 `'`가 하나 있을 때 → 두 번째 `'`는 경계로 본다 (단순화)
    ///   - 조사 미리보기가 있을 때 → 닫는 따옴표로 현재 조사/원문 선택을 확정한다
    ///   - 2026-12-30 (#285): 지금 끝내면 단위·숫자 이름·영어+조사로 바뀌는 단어일 때 → 닫는 따옴표다 (`'16GB'`·`'gpt가'`)
    /// - Returns: 키를 소비했으면 true.
    func handleApostrophe(_ character: Character, client: ComposerClient) -> Bool {
        guard Contractions.isApostrophe(character) else { return false }
        guard !word.isEmpty || !buffer.isEmpty else { return false }
        guard apostropheIndex == nil else { return false }
        // 2026-10-20 빌드90: github로 같은 조사 미리보기 뒤의 따옴표는 활성 경계다.
        // 축약형으로 흡수하면 미리보기와 조사 판정이 사라져 원문으로 되돌아간다.
        // 원문 표시로 수동 취소한 경우도 commit의 억제 상태를 그대로 적용한다.
        guard particlePreview == nil else { return false }
        guard !apostropheClosesWord(character) else { return false }
        lastConversion = nil // 새 글자 입력 = 되돌리기 기회 끝 (handleInput과 동일)
        stashBuffer()
        word.append((text: String(character), keys: [character]))
        refreshMarkedText(client: client)
        return true
    }

    /// 2026-12-30 (#285): 조합 중인 단어 뒤의 `'`가 닫는 따옴표인가.
    /// 축약형 경로는 숫자·단위·조사를 판정하지 않아 `'16GB'`가 `'16휴'`, `'gpt가'`가 `'헷가'`로 남았다. 이런 단어에 `'`를 붙인 축약형은
    /// 없으므로, 여기서 끝냈을 때의 확정 판정이 바꾸는 단어면 경계로 넘긴다. 개인 사전에 `'`까지 적은 항목(`a24's`)을 치는 중이면 흡수한다.
    private func apostropheClosesWord(_ apostrophe: Character) -> Bool {
        guard autoEnglishEnabled, !didSpillWord, !keepsHangulTail else { return false }
        let keys = word.flatMap(\.keys) + pendingKeys, hangul = wordText() + buffer.previewString()
        let typed = PersonalDictionary.normalizedEnglish(sentDigits + String(keys + [apostrophe])), shown = sentDigits + hangul + "'"
        guard !personalDictionary.force.contains(where: { $0.hasPrefix(typed) }),
              !personalDictionary.block.contains(where: { $0.hasPrefix(typed) || $0.hasPrefix(shown) }) else { return false }
        if sentDigits.isEmpty, !hasBufferedDigits {
            guard case .mixed? = EnglishParticleSplitter.split(keys: keys, hangul: hangul, personalDictionary: personalDictionary,
                                                               leadingShiftIsRollover: leadingShiftIsRollover,
                                                               previousEnglishWord: previousEnglishWord, extensionPosition: extensionPosition) else { return false }
            return true
        }
        let state = snapshot()
        defer { restore(state) }
        return finishWord(convertEnglish: true) != hangul
    }

    /// Word boundary: commit the buffered word once. Returns the text that
    /// was actually inserted (tests assert on this to verify exactly what
    /// got committed).
    ///
    /// `convertEnglish` is true only for ACTIVE boundaries — a space,
    /// punctuation, digit, or Enter the user actually typed. Passive
    /// boundaries (focus change, mouse click, input-source switch, modifier
    /// shortcuts) must commit exactly the marked text the user saw on
    /// screen, never something different.
    ///
    /// `next`는 이 단어를 끝낸 글자다. 숫자가 바로 붙은 약어(`fm24`)를 알아보는 데만 쓴다(2026-12-30 #315).
    @discardableResult
    func commit(to client: ComposerClient, convertEnglish: Bool = false, before next: Character? = nil) -> String {
        // 2026-11-07 (#173, 리뷰 F-4): 판정과 상태 정리를 끝낸 뒤에야 앱에 넣는다(commitPhonetic과 같은 방어).
        // 왕복 중 세션 콜백이 commit을 다시 부르면 남은 word를 또 넣어 `가가 `가 됐다(합성 호스트 재현, 실기기 발생 여부는 미확인).
        guard let text = finishWord(convertEnglish: convertEnglish, before: next) else {
            // #93: without our own composition, empty marked text replaces the
            // host's selection. Passive shortcuts must leave that selection alone.
            return ""
        }
        tail = text.last.map { $0.isASCII && ($0.isLetter || $0.isNumber) } == true ? .ascii : .other
        extensionPosition = .notAfterDot
        client.insertText(text)
        client.setMarkedText("")
        return text
    }

    /// 2026-12-30 (#285): 보이던 그대로의 조합을 넣지 않고 꺼낸다. 넣을 자리가 아직 있는지 앱에 물어보고 정할 때 쓴다.
    func takeComposition() -> String? { finishWord(convertEnglish: false) }

    /// 조합을 확정할 글자로 판정하고 조합 상태를 비운다. 앱 왕복은 하지 않는다. 넣을 글자가 없으면 nil.
    private func finishWord(convertEnglish: Bool, before next: Character? = nil) -> String? {
        stashBuffer()
        var nextQuantity: String?
        defer {
            word = []; didSpillWord = false; lastQuantity = nextQuantity
            externalEnglishWord = nil; leadingShiftIsRollover = false; continuesHangul = false
            clearParticlePreview()
        }

        let hangul = wordText()
        guard !hangul.isEmpty else { return nil }
        let typed = convertEnglish && !didSpillWord && word.allSatisfy { !$0.keys.isEmpty } ? String(word.flatMap(\.keys)) : nil
        defer { keptWord = lastConversion == nil ? typed.map { (hangul, $0) } : nil }

        // 클릭/입력 소스 전환은 마지막으로 보인 조합을 그대로 확정한다.
        // 미리보기에서 원본으로 되돌린 선택도 현재 단어가 끝날 때까지 유지한다.
        if !convertEnglish || particlePreviewSuppressed {
            let displayed = convertEnglish ? hangul : (lastMarkedText ?? hangul)
            // 2026-12-30 (#285): 원문을 골라 Space로 끝낸 단어도 단축키로 다시 고를 수 있게 반대쪽 글자를 남긴다. 쌍이 없으면
            // 단축키가 한글 전체를 자판으로 풀어 `github로`가 `githubfh`가 됐다. 자동 변환을 되돌린 것이 아니라 최근 되돌림에는 적지 않는다.
            let other = convertEnglish ? conversionWithoutSuppression() : nil
            sentDigits = ""; sentDigitsOpen = false
            lastEnglishWord = nil
            lastConversion = displayed != hangul ? (hangul, displayed) : other
            lastConversionOrigin = other == nil ? .automatic : .keyboard
            return displayed
        }

        let committed: String
        lastConversionUsedQuantity = false
        lastConversionOrigin = .automatic
        let keys = word.flatMap(\.keys)
        let units = word.map(\.text)
        // Conversion may only fire when EVERY unit carries the keys that
        // produced it — an accepted suggestion's units have empty keys, and
        // converting then would commit text that differs from (and drops
        // part of) the marked text the user saw.
        let convertible = convertEnglish && autoEnglishEnabled && !didSpillWord && !keepsHangulTail
            && word.allSatisfy { !$0.keys.isEmpty }
        let digitsBefore = sentDigits
        sentDigits = ""; sentDigitsOpen = false
        if !digitsBefore.isEmpty, apostropheIndex == nil, !mayAnswerMenu(digits: digitsBefore, keys: keys, hangul: hangul) {
            // 2026-11-04: 예전엔 숫자와 단어가 한 조합(10ㅏㅎ)이었다. 같은 판정(수량·영숫자 이름·개인 사전·조사)을 그대로 쓰려고
            // 앞에 보낸 숫자를 붙여 판정하고, 결과에서 숫자 부분만 떼어 넣는다. 숫자 부분이 달라지는 결과는 쓰지 않는다.
            let fullKeys = Array(digitsBefore) + keys
            let text = commitAlphanumeric(convertible: convertible, hangul: digitsBefore + hangul, keys: fullKeys,
                                          unitKeys: digitsBefore.map { [$0] } + word.map(\.keys))
            if text.hasPrefix(digitsBefore) {
                // (Fable 리뷰 F7: 여기 있던 수량 전달 줄은 조합 중 단어에 자모가 늘 있어 도달하지 않았다 — 지웠다.
                //  `10 kg`의 수량 전달은 completeBoundary(" ")가 맡는다.)
                // 되돌림 쌍은 숫자를 포함한 전체로 둔다 — 화면에는 800T가 한 단어로 있어 Shift+Space가 단어 전체를 찾는다.
                // (같은 날 1차에 숫자를 뗀 쌍(ㅆ↔T)을 썼더니 앞 숫자에 붙은 T를 단어로 못 찾아 되돌리기가 안 됐다.)
                let rest = String(text.dropFirst(digitsBefore.count))
                // Fable 리뷰 F5: 단위·이름이 아닌 일반 단어(10apple)는 판정이 뒷부분만의 쌍(메ㅔㅣㄷ↔apple)을 남긴다.
                // 화면엔 10apple이 한 단어라 그 쌍으론 Shift+Space가 단어를 못 찾는다 — 뒷부분이 쌍과 같으면 숫자를 붙인다.
                if let pair = lastConversion, !pair.english.hasPrefix(digitsBefore), pair.english == rest {
                    lastConversion = (digitsBefore + pair.hangul, digitsBefore + pair.english)
                }
                return rest
            }
        }
        if hasBufferedDigits {
            if convertible, MeasurementUnits.isQuantity(String(keys)) { nextQuantity = String(keys); digitsLanded = true }
            return commitAlphanumeric(convertible: convertible, hangul: hangul, keys: keys, unitKeys: word.map(\.keys))
        }
        if let apostrophe = apostropheIndex {
            // 2026-09-19 (#34): `'`를 품은 단어는 축약형 경로로 판정한다.
            committed = commitTextWithApostrophe(
                at: apostrophe, convertible: convertible, hangul: hangul)
        } else if convertible,
                  let decision = EnglishParticleSplitter.split(keys: keys, hangul: hangul,
                                                               personalDictionary: personalDictionary,
                                                               leadingShiftIsRollover: leadingShiftIsRollover,
                                                               previousEnglishWord: previousEnglishWord, extensionPosition: extensionPosition) {
            // 활성 경계에서 완성된 조사를 재검증한다. 미리보기의 임시 연장만으로 확정하지 않는다.
            // 혼합 단어는 한국어 문맥으로 끝나지만, 전체 원문 ↔ 혼합 결과 되돌리기는 남긴다.
            lastEnglishWord = nil
            switch decision {
            case .mixed(let text):
                committed = text
                lastConversion = (hangul, text)
            case .preserveHangul:
                committed = hangul
                lastConversion = nil
            }
            return committed
        } else if convertible, shouldConvertWord(units: units, keys: keys,
                                                 tailIsEnglish: next.map(AlphanumericWords.isDigit) == true
                                                     && EnglishDetector.joinedAbbreviations.contains(String(keys).lowercased())) {
            committed = String(keys)
        } else {
            committed = hangul
        }
        // English context chains through every CONVERTED word ("that was
        // great" — was must arm great), EXCEPT clean-Hangul whitelist hits
        // (새→to): those exist only because of context and must not start
        // chains of their own (a run of 새/무 homographs would otherwise
        // cascade). Korean commits always break the run.
        // 2026-09-19 (#34): 축약형(i'm)은 `'`를 품고도 "영어로 커밋됐다".
        // 아포스트로피를 허용하지 않으면 lastEnglishWord/lastConversion이
        // nil이 되어 뒤 단어의 문맥 변환도, shift+space 되돌리기도 끊긴다.
        // 글자가 하나도 없는 `'` 단독은 영어로 치지 않는다.
        let isAscii = Self.isEnglishText(committed)
        if isAscii, FileExtensions.matches(String(keys), at: extensionPosition) {
            // 확장자는 뒤의 한국어를 영어 문맥으로 만들지 않는다(`파일.xml 내 거`).
            lastEnglishWord = nil
            lastConversion = (hangul, committed)
        } else if isAscii, lastQuantity != nil, MeasurementUnits.contains(String(keys)) {
            // 숫자 다음 단위가 뒤의 정상 한글을 영어 문맥으로 만들지 않는다.
            lastEnglishWord = nil
            lastConversion = (hangul, committed)
            lastConversionUsedQuantity = true
        } else if isAscii {
            // 2026-09-20 (#44, 리뷰 F-6): 문맥 단어는 사전 조회와 같은 정규화를 거친다 —
            // 곱은 아포스트로피(U+2019)를 `'`로 통일해야 `don’t` 뒤의 해(go)가
            // goDoTriggers(직선 따옴표만)와 맞는다. 화면에 넣는 committed·lastConversion은
            // 친 글자 그대로 유지한다. 아포스트로피가 없는 단어는 종전 소문자화와 동일.
            let wordLower = Contractions.normalizedKey(keys)
            let cleanHangul = !units.contains { unit in
                unit.unicodeScalars.contains { (0x3131...0x3163).contains($0.value) }
            }
            // whitelistOnly = clean homograph(새→to 등)는 다음 단어에 영어 문맥을
            // 넘기지 않는다(체이닝 방지). 단 (H2) goDoTriggers 멤버(to 등)는 예외 —
            // "to go"의 go가 문맥을 받아 변환되게 한다(사용자 결정). 다음 단어가
            // 한국어면 어차피 변환 안 되므로 안전.
            let whitelistOnly = EnglishDetector.shortWords.contains(wordLower) && cleanHangul
                && !EnglishDetector.goDoTriggers.contains(wordLower)
            // 2026-09-19 (#34): `'`로 **끝나는** 커밋(`apple'`)은 닫는 따옴표일 가능성이
            // 복수 소유격(students')보다 훨씬 높다 — `'apple' 내 생각`에서 `내`가 so로
            // 오변환되지 않게 문맥을 끊는다(`'`가 경계였던 예전과 같은 동작).
            let endsWithApostrophe = committed.last.map(Contractions.isApostrophe) ?? false
            lastEnglishWord = (whitelistOnly || endsWithApostrophe) ? nil : wordLower
            // 방금 영어로 변환됨 — shift+space 즉시 되돌리기용(㉠ 직후만).
            lastConversion = (hangul: hangul, english: committed)
        } else if apostropheIndex != nil, committed != hangul {
            // 2026-12-30 (#285): `'`의 한쪽만 바뀐 단어(`재가'를`→`work'를`, `안녕'메ㅔㅣㄷ`→`안녕'apple`)도 조사를 붙인 단어처럼
            // 전체 쌍을 남겨 되돌릴 수 있게 한다. 한국어로 끝나거나 이어지는 말이라 영어 문맥은 만들지 않는다.
            lastEnglishWord = nil
            lastConversion = (hangul: hangul, english: committed)
        } else {
            lastEnglishWord = nil
            lastConversion = nil
        }
        return committed
    }

    /// 조사 미리보기에서 한글 원문을 고른 단어를, 고르지 않고 끝냈으면 남았을 되돌리기 쌍(보낸 숫자까지 붙은 전체).
    private func conversionWithoutSuppression() -> (hangul: String, english: String)? {
        let state = snapshot()
        defer { restore(state) }
        particlePreviewSuppressed = false
        _ = finishWord(convertEnglish: true)
        return lastConversion
    }

    /// 조사까지 포함한 혼합 결과는 재토글해도 다음 단어의 영어 문맥을 만들지 않는다.
    private static func isEnglishText(_ text: String) -> Bool {
        text.contains { $0.isASCII && $0.isLetter }
            && text.allSatisfy { ($0.isASCII && $0.isLetter) || Contractions.isApostrophe($0) }
    }

    /// 숫자 후보는 명시 목록/개인 사전 전체 일치만 영어로 확정한다.
    /// 후보에서 벗어나면 숫자마다 단어를 끝내던 기존 결과와 마지막 변환 상태를 재현한다.
    /// - unitKeys: 화면에 보이던 조합 단위별 키(보낸 숫자는 한 글자씩 한 단위). 이어 붙이면 `keys`와 같다.
    private func commitAlphanumeric(convertible: Bool, hangul: String, keys: [Character],
                                    unitKeys: [[Character]]) -> String {
        let raw = String(keys)
        let decision = personalDictionary.decision(word: raw, hangul: hangul)
        let mayConvert = convertible && KoreanDictionary.isLoaded
        // 2026-10-28 (#101): 숫자 등록 이름에도 공통 조사 판정을 사용한다.
        // 전체 개인 지정·등록 이름은 split에서 보호하고 접두어/단위 금지도 같은 판정에 포함한다.
        if mayConvert,
           let particle = EnglishParticleSplitter.split(keys: keys, hangul: hangul,
                                                        personalDictionary: personalDictionary,
                                                        leadingShiftIsRollover: leadingShiftIsRollover) {
            let text: String
            lastEnglishWord = nil
            switch particle {
            case .mixed(let mixed):
                text = mixed
                lastConversion = (hangul, mixed)
            case .preserveHangul:
                text = hangul
                lastConversion = nil
            }
            return text
        }
        let quantity = MeasurementUnits.splitQuantity(raw)
        let unitHangul = quantity.map { String(hangul.dropFirst($0.amount.count)) } ?? ""
        // `ml` 또는 `ㅢ` 금지도 `100ml`에 적용한다. 전체 항목과 단위 금지 모두 우선.
        let unitBlocked = quantity.map {
            personalDictionary.decision(word: $0.unit, hangul: unitHangul) == .block
        } ?? false
        let quantityMatches = quantity.map {
            MeasurementUnits.allowsAfterQuantity($0.unit, hangul: unitHangul, attached: true)
        } ?? false
        let matched = decision == .forceConvert || AlphanumericWords.contains(raw) || quantityMatches
            || (KoreanDictionary.isLoaded && MeasurementUnits.isOrdinalOrSize(raw))
        let text: String
        if !mayConvert || decision == .block || unitBlocked {
            text = hangul
            lastEnglishWord = nil
            lastConversion = nil
        } else if matched {
            text = raw
            // 제품 코드는 다음 한국어를 영어 문맥으로 만들지 않는다.
            lastEnglishWord = nil
            lastConversion = (hangul, raw)
            lastConversionUsedQuantity = quantityMatches
        } else {
            let fallback = KoreanComposer()
            let sink = BufferedClient()
            fallback.personalDictionary = personalDictionary
            fallback.dictionaryCompoundEnabled = dictionaryCompoundEnabled
            fallback.lastEnglishWord = lastEnglishWord
            fallback.leadingShiftIsRollover = leadingShiftIsRollover   // 첫 단어에만 쓰이고 그 단어가 끝나면 지워진다
            // 2026-11-12 (#224, 리뷰 input-core-F-7): 키를 처음부터 다시 넣으면 Backspace로 생긴 조합 단위의 끊김(한그|ㄹ·가|ㄴ·ㄱ|ㅏ)이
            // 사라져 `6한그ㄹ`이 `6한글`로 확정됐다(보이던 글자와 다름). 단위마다 앞 음절을 닫고 그 단위의 키만 넣는다 —
            // 한 단위의 키는 빈 버퍼에서 그 단위 글자를 그대로 만든다(조합기가 단위를 만든 키만 함께 보관한다). Backspace가 없던 입력은
            // 예전 키 재생과 같은 단위가 나오므로 결과가 같다. 단위가 키열과 어긋나면(일어나지 않아야 한다) 예전처럼 키를 하나씩 넣는다.
            let partitioned = unitKeys.flatMap { $0 } == keys
            for unit in partitioned ? unitKeys : keys.map({ [$0] }) {
                if unit.count == 1, let key = unit.first, AlphanumericWords.isDigit(key) {
                    fallback.commit(to: sink, convertEnglish: true, before: key)
                    sink.insertText(String(key))
                    fallback.resetEnglishContext()
                } else if unit.count == 1, let key = unit.first, Contractions.isApostrophe(key) {
                    if !fallback.handleApostrophe(key, client: sink) {
                        fallback.commit(to: sink, convertEnglish: true)
                        sink.insertText(String(key))
                        fallback.resetEnglishContext()
                    }
                } else if unit.allSatisfy({ KeyboardLayout2Set.jamo(for: $0) != nil }) {
                    if partitioned { fallback.stashBuffer() }
                    for key in unit { _ = fallback.handleInput(String(key), client: sink) }
                } else {
                    for key in unit {
                        fallback.commit(to: sink, convertEnglish: true)
                        sink.insertText(String(key))
                        fallback.resetEnglishContext()
                        if key == "." { fallback.extensionPosition = extensionPosition }   // 보낸 숫자 뒤의 점(`1080.ts`)
                    }
                }
            }
            fallback.commit(to: sink, convertEnglish: true)
            text = sink.text
            lastEnglishWord = fallback.lastEnglishWord
            lastConversion = fallback.lastConversion
            lastConversionOrigin = fallback.lastConversionOrigin
            lastConversionUsedQuantity = fallback.lastConversionUsedQuantity
        }
        return text
    }

    private final class BufferedClient: ComposerClient {
        var text = ""
        func insertText(_ value: String) { text += value }
        func setMarkedText(_ value: String) {}
    }

    /// 2026-09-19 (#34): `'`를 품은 단어의 커밋 텍스트를 만든다.
    ///
    /// (a) 축약형 소사전 정확 일치(i'm·don't·o'clock) → 통째로 영어.
    /// (b) base가 **기존 규칙 그대로** 변환되고 `'` 뒤가 허용 접미(s·d·m·t·
    ///     re·ve·ll·빈 문자열)면 → 통째로 영어 (apple's, `ㅑ'` → `i'`).
    /// (c) 그 외 → `'` 앞에서 끊어 base만 base 규칙대로(변환 or 한글 유지),
    ///     `'`와 뒤 조각은 친 그대로. 뒤가 자모면 `'`가 경계였던 예전과 같은
    ///     결과라 회귀가 없다 (`안녕'하세요` → `안녕'하세요`).
    ///     2026-12-30 (#285): base가 멀쩡한 한글이면 `'`는 여는 따옴표다 — 뒤 조각이 깨진 한글일 때만 따로 친 단어로
    ///     판정한다 (`안녕'apple`). 멀쩡한 한글(`서울'은`)은 조사일 때가 대부분이라 묻지 않고 그대로 둔다.
    private func commitTextWithApostrophe(
        at index: Int, convertible: Bool, hangul: String
    ) -> String {
        // (H-10과 같은 fail-closed) 한국어 veto 사전이 정상이 아니면 자동변환을
        // 전부 끈다 — 축약형만 예외로 살려 두면 "사전이 깨지면 변환하지 않는다"는
        // 단일 불변식이 조용히 무너진다.
        guard convertible, KoreanDictionary.isLoaded else { return hangul }

        let keys = word.flatMap(\.keys)
        // 2026-09-21 (#53): 통째 판정을 소사전보다 먼저 — `don't`(또는 그 한글형 애ㅜ'ㅅ)를
        // 금지했으면 축약형 소사전에 있어도 한글로 남기고, `y'know`처럼 추가했으면 소사전에
        // 없어도 통째로 변환한다. block이 force보다 먼저인 이유는 shouldConvertWord와 같다.
        switch personalDictionary.decision(word: String(keys), hangul: hangul) {
        case .block: return hangul
        case .forceConvert: return String(keys)
        case nil: break
        }
        if Contractions.matchesDictionary(keys) { return String(keys) }

        // base만 떼어 기존 판정에 그대로 묻는다 — 축약형 전용 규칙을 새로 만들지
        // 않고 이미 검증된 EnglishDetector를 재사용한다(오변환 채널 최소화).
        // 2026-09-21 (#53): base 판정도 일반 경로와 같은 합성(shouldConvertWord)을 거친다 —
        // apple을 금지했으면 apple's도 한글, vismo를 추가했으면 vismo's도 영어. base의
        // 한글 표기(`'` 앞부분)로도 금지가 걸리므로 메ㅔㅣㄷ 금지가 메ㅔㅣㄷ'ㄴ까지 막는다.
        // 2026-12-30 (#315): 앞이 영어일 때만 바꾸는 말도 `'s`가 붙으면 영어다(`dish's`). `'`만 붙은 것은 닫는 따옴표라 한글이다(`'야노'`).
        let base = Array(word[..<index]), hasSuffix = Contractions.hasAllowedSuffix(keys)
        let baseConverts = shouldConvertWord(units: base.map(\.text), keys: base.flatMap(\.keys),
            tailIsEnglish: hasSuffix && index < word.count - 1
                && EnglishDetector.koreanUnlessAfterEnglish.contains(base.map(\.text).joined()))
        if baseConverts, hasSuffix { return String(keys) }

        let baseText = baseConverts
            ? String(base.flatMap(\.keys))
            : base.map(\.text).joined()
        let tail = Array(word[(index + 1)...]), tailHangul = tail.map(\.text).joined()
        if !baseConverts, !base.isEmpty, !base.contains(where: { EnglishDetector.containsStandaloneJamo($0.text) }),
           tail.contains(where: { EnglishDetector.containsStandaloneJamo($0.text) }) {
            return baseText + word[index].text + standaloneText(units: tail.map(\.text), keys: tail.flatMap(\.keys), hangul: tailHangul)
        }
        return baseText + word[index].text + tailHangul
    }

    /// 2026-12-30 (#285): 앞말과 이어지지 않는 조각을 처음부터 친 단어처럼 판정한다. 조사 분리 → 개인 사전 → 영어 판정 순서는 확정
    /// 경로와 같고, 앞 단어의 영어 문맥·수량·늦게 뗀 Shift는 쓰지 않는다.
    private func standaloneText(units: [String], keys: [Character], hangul: String) -> String {
        switch EnglishParticleSplitter.split(keys: keys, hangul: hangul, personalDictionary: personalDictionary) {
        case .mixed(let text)?: return text
        case .preserveHangul?: return hangul
        case nil: break
        }
        switch personalDictionary.decision(word: String(keys), hangul: hangul) {
        case .block?: return hangul
        case .forceConvert?: return String(keys)
        case nil: break
        }
        return EnglishDetector.shouldConvert(units: units, keys: keys, dictionaryCompoundsEnabled: dictionaryCompoundEnabled,
                                             blockedCompoundWords: personalDictionary.block) ? String(keys) : hangul
    }

    /// 2026-09-21 (#53): `EnglishDetector.shouldConvert`에 개인 사전 판정을 합성한다.
    /// `shouldConvert`를 부르던 두 곳(일반 경로·축약형의 base 경로)이 모두 여기를 거친다 —
    /// 합성 규칙이 한 곳에만 있어야 두 경로가 갈라지지 않는다.
    ///
    /// 순서 = block → force → EnglishDetector.
    ///   - **block이 맨 앞**: "절대 변환하지 않는다"는 약속은 같은 단어를 양쪽에 넣는 실수에도
    ///     지켜져야 한다(안 바뀌는 쪽이 항상 안전한 실패). 영어 키열과 한글 표기 둘 다 대조.
    ///   - **force가 EnglishDetector보다 앞**: 사전 등급·구조 룰(ㅋㅋㅋ 가드 포함)·우리말샘
    ///     veto 전부를 건너뛰는 것이 명세다(사용자 명시 > 사전). "친 키가 그 단어를 이루어야
    ///     한다"는 조건은 별도 검사가 필요 없다 — `word`가 실제 키열에서 만들어지므로 다른 키로
    ///     친 우연한 한글이 강제 변환될 수는 없다. 2026-11-07 (#174): Shift는 예외라 대소문자가 보이게
    ///     친 키열 그대로 넘기고, 혼합 대소문자(goT=했·wOrk=쟤가)는 `decision`이 force에서 뺀다.
    ///   - **남기는 관문은 둘뿐**: ① 호출자의 `convertible`(활성 경계 + 자동 변환 켜짐 —
    ///     passive 경계는 화면 그대로 커밋해야 하고 마스터 스위치는 개인 사전보다 위다),
    ///     ② `KoreanDictionary.isLoaded` fail-closed(H-10). "veto 사전이 깨지면 자동변환을
    ///     전부 끈다"는 단일 불변식이라(commitTextWithApostrophe 참조) force도 예외로 두지
    ///     않는다 — 사용자 입장에서도 "기능이 통째로 꺼진 상태"와 일치한다.
    ///
    /// `tailIsEnglish`: 앞이 영어일 때만 바꾸는 말인데, 바로 붙은 숫자(`fm24`)나 `'s`(`dish's`)만으로 영어가 분명한가.
    /// 앞이 영어인 것과 같게 판정한다(2026-12-30 #315).
    private func shouldConvertWord(units: [String], keys: [Character], tailIsEnglish: Bool = false) -> Bool {
        switch personalDictionary.decision(
            word: String(keys), hangul: units.joined()
        ) {
        case .block:
            return false
        case .forceConvert:
            return KoreanDictionary.isLoaded
        case nil:
            if let quantity = lastQuantity, !mayAnswerMenu(digits: quantity, keys: keys, hangul: units.joined()),
               MeasurementUnits.allowsAfterQuantity(String(keys), hangul: units.joined()) {
                return true
            }
            if KoreanDictionary.isLoaded, FileExtensions.matches(String(keys), at: extensionPosition) { return true }
            return EnglishDetector.shouldConvert(
                units: units, keys: keys,
                previousEnglishWord: previousEnglishWord ?? (tailIsEnglish ? String(keys).lowercased() : nil),
                dictionaryCompoundsEnabled: dictionaryCompoundEnabled,
                blockedCompoundWords: personalDictionary.block,
                leadingShiftIsRollover: leadingShiftIsRollover)
        }
    }

    /// Peels one jamo from the in-flight syllable, or one whole unit from the
    /// word buffer. Returns true if the composer absorbed the backspace;
    /// false means everything was empty and the system should perform a
    /// normal delete on the text behind the cursor.
    func deleteBackward(client: ComposerClient) -> Bool {
        lastConversion = nil // 백스페이스 = 되돌리기 기회 끝
        // 2026-11-07 (#173, 리뷰 F-13): 넘친 입력을 다 지우면 다음 글자는 새 단어다 — 넘침 표시가 남아 변환이 빠졌다.
        // refreshMarkedText에서 지우면 안 된다. handleDigit의 넘침 직후에도 조합이 빈 채로 불린다.
        defer { if !hasPendingComposition { didSpillWord = false; leadingShiftIsRollover = false; continuesHangul = false } }
        if !buffer.isEmpty {
            peelJamo()
            if !pendingKeys.isEmpty { pendingKeys.removeLast() }
            if word.isEmpty, buffer.isEmpty, !sentDigits.isEmpty { sentDigitsOpen = true }   // 2026-11-04: 위와 같은 이유
            refreshMarkedText(client: client)
            return true
        }

        if !word.isEmpty {
            defer {
                // 2026-11-04: 숫자 뒤 단어를 다 지우면 다시 숫자·소수점을 이어 붙일 수 있다(12ml → 12 → 12.5).
                if word.isEmpty, buffer.isEmpty, !sentDigits.isEmpty { sentDigitsOpen = true }
            }
            let removed = word.removeLast()
            // 숫자 직전 음절을 다시 조합 중으로 돌린다. a1 → Backspace → k는 「마」다.
            // 숫자 때문에 보관했던 음절이므로, 숫자를 지운 뒤 「ㅁㅏ」로 갈라지지 않게 한다.
            // 2026-11-07 (#173, 리뷰 F-12): 아포스트로피도 같다(간' → Backspace → ㅏ는 「가나」).
            if removed.keys.count == 1, let key = removed.keys.first,
               AlphanumericWords.isDigit(key) || Contractions.isApostrophe(key), let previous = word.last,
               previous.keys.allSatisfy({ KeyboardLayout2Set.jamo(for: $0) != nil }) {
                word.removeLast()
                for key in previous.keys { _ = handleInput(String(key), client: client) }
            }
            refreshMarkedText(client: client)
            return true
        }

        return false
    }

    // MARK: - State transitions

    private func appendConsonant(_ c: Consonant) {
        if buffer.medial == nil {
            if buffer.initial != nil {
                stashBuffer()
            }
            buffer.initial = c
            return
        }

        // Bare vowel (no initial) followed by a consonant — e.g. English
        // typed in the wrong layout. Start a new unit; attaching the
        // consonant as a final would silently drop it, since a syllable
        // block can't assemble without an initial.
        if buffer.initial == nil {
            stashBuffer()
            buffer.initial = c
            return
        }

        if buffer.final == nil {
            if c.finalIndex != nil {
                buffer.final = .single(c)
            } else {
                stashBuffer()
                buffer.initial = c
            }
            return
        }

        if case let .single(prev) = buffer.final,
           CompoundFinal.index(first: prev, second: c) != nil {
            buffer.final = .compound(first: prev, second: c)
            return
        }

        stashBuffer()
        buffer.initial = c
    }

    private func appendVowel(_ v: Vowel) {
        if let final = buffer.final {
            // 도깨비불: the final consonant carries into the next syllable.
            // Its key is always the most recent one in pendingKeys.
            let (committedFinal, carry) = splitFinal(final)
            let committed = SyllableBuffer(
                initial: buffer.initial,
                medial: buffer.medial,
                final: committedFinal
            )
            let carryKey = pendingKeys.last
            stash(committed, keys: Array(pendingKeys.dropLast()))
            buffer = SyllableBuffer(initial: carry, medial: v, final: nil)
            pendingKeys = carryKey.map { [$0] } ?? []
            return
        }

        if let existing = buffer.medial {
            if let combined = Vowel.combine(existing, v) {
                buffer.medial = combined
            } else {
                stashBuffer()
                buffer.medial = v
            }
            return
        }

        buffer.medial = v
    }

    private func splitFinal(_ final: SyllableBuffer.Final) -> (commit: SyllableBuffer.Final?, carry: Consonant) {
        switch final {
        case .single(let c):
            return (nil, c)
        case .compound(let first, let second):
            return (.single(first), second)
        }
    }

    /// Inverse of Vowel.combine for compound vowels — returns the base vowel
    /// that the user "started with" before adding the modifier.
    private func decomposeVowel(_ v: Vowel) -> Vowel? {
        switch v {
        case .wa, .wae, .oe: return .o
        case .wo, .we, .wi:  return .u
        case .ui:            return .eu
        default:             return nil
        }
    }

    /// One backspace = one jamo off the in-flight syllable.
    private func peelJamo() {
        if let final = buffer.final {
            switch final {
            case .compound(let first, _):
                buffer.final = .single(first)
            case .single:
                buffer.final = nil
            }
            return
        }

        if let medial = buffer.medial {
            buffer.medial = decomposeVowel(medial)
            return
        }

        if buffer.initial != nil {
            buffer.initial = nil
        }
    }

    // MARK: - Word buffer

    private func stashBuffer() {
        if !buffer.isEmpty {
            stash(buffer, keys: pendingKeys)
        }
        buffer.reset()
        pendingKeys = []
    }

    private func stash(_ syllable: SyllableBuffer, keys: [Character]) {
        let text = syllable.assembled()
        if !text.isEmpty {
            word.append((text, keys))
        }
    }

    private func wordText() -> String {
        return word.map(\.text).joined()
    }

    // MARK: - Output

    private func updateParticlePreview() {
        // keysToHangul 내부 조합기는 자동 변환 OFF다. 이 관문이 재귀 판정도 막는다.
        guard autoEnglishEnabled, !didSpillWord, !keepsHangulTail, word.allSatisfy({ !$0.keys.isEmpty }) else {
            particlePreview = nil
            return
        }
        // 2026-11-04: 앞에 보낸 숫자(800T는의 800)도 판정에 붙이고, 화면에는 숫자 뒤 부분만 보인다(숫자는 이미 앱에 있다).
        let lead = sentDigitsOpen ? "" : sentDigits
        guard let preview = EnglishParticleSplitter.preview(
            keys: Array(lead) + word.flatMap(\.keys) + pendingKeys, hangul: lead + wordText() + buffer.previewString(),
            personalDictionary: personalDictionary, previousPrefix: particlePreview.map { lead + $0.prefix },
            leadingShiftIsRollover: leadingShiftIsRollover, previousEnglishWord: previousEnglishWord, extensionPosition: extensionPosition),
            preview.text.hasPrefix(lead), preview.prefix.hasPrefix(lead) else {
            particlePreview = nil
            return
        }
        particlePreview = EnglishParticleSplitter.Preview(prefix: String(preview.prefix.dropFirst(lead.count)),
                                                         text: String(preview.text.dropFirst(lead.count)))
    }

    private func refreshMarkedText(client: ComposerClient) {
        if !hasPendingComposition {
            clearParticlePreview()
            client.setMarkedText("")
            return
        }
        updateParticlePreview()
        let text = !particlePreviewSuppressed ? particlePreview?.text : nil
        let displayed = text ?? (wordText() + buffer.previewString())
        lastMarkedText = displayed
        client.setMarkedText(displayed)
    }
}

// MARK: - Buffer

struct SyllableBuffer {
    enum Final {
        case single(Consonant)
        case compound(first: Consonant, second: Consonant)
    }

    var initial: Consonant?
    var medial: Vowel?
    var final: Final?

    var isEmpty: Bool {
        return initial == nil && medial == nil && final == nil
    }

    mutating func reset() {
        initial = nil
        medial = nil
        final = nil
    }

    func previewString() -> String {
        return assembled()
    }

    func assembled() -> String {
        if let initial, let medial {
            let finalIdx: Int
            switch final {
            case .none:
                finalIdx = 0
            case .single(let c):
                finalIdx = c.finalIndex ?? 0
            case .compound(let a, let b):
                finalIdx = CompoundFinal.index(first: a, second: b) ?? 0
            }
            let code = 0xAC00 + (initial.initialIndex * 21 + medial.medialIndex) * 28 + finalIdx
            if let scalar = UnicodeScalar(code) {
                return String(scalar)
            }
            return ""
        }

        if let initial {
            return String(initial.compatibility)
        }
        if let medial {
            return String(medial.compatibility)
        }
        return ""
    }
}
