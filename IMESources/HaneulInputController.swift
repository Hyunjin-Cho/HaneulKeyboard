import Cocoa
import Carbon
import InputMethodKit
import os.log

/// Bridges the Foundation-only KoreanComposer to the IMK client.
private struct IMKComposerClient: ComposerClient, ExternalEnglishContextClient {
    let client: IMKTextInput
    let trace: RoundTripTrace
    let composer: KoreanComposer
    var isCurrentSession: () -> Bool = { true }

    func insertText(_ text: String) {
        guard isCurrentSession() else { return }
        trace.call(.composerInsert, composer: composer) {
            client.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        }
    }

    /// 2026-11-04 오너 결정: 조합 중 글자에 밑줄. 꾸밈 없는 문자열을 넘기면 텍스트 칸(NSTextView 등)이 기본값으로
    /// 노란 배경(어두운 화면은 올리브)을 칠해 선택한 것처럼 보였다(실측). 밑줄 색은 밝음·어두움 둘 다에서 보이는 중간 회색 —
    /// 색을 안 주면 어두운 화면에서 검정 밑줄이 거의 안 보였고, 시스템 표준값(mark(forStyle:))도 진한 회색 0.17이다(실측).
    static let markedAttributes: [NSAttributedString.Key: Any] = [
        .underlineStyle: NSUnderlineStyle.single.rawValue,
        .underlineColor: NSColor(calibratedWhite: 0.5, alpha: 1),
        .markedClauseSegment: 0,
    ]

    func setMarkedText(_ text: String) {
        guard isCurrentSession() else { return }
        trace.call(.composerMark, composer: composer) {
            client.setMarkedText(
                NSAttributedString(string: text, attributes: Self.markedAttributes),
                selectionRange: NSRange(location: (text as NSString).length, length: 0),
                replacementRange: NSRange(location: NSNotFound, length: 0)
            )
        }
    }

    func contextSelection() -> NSRange { HaneulInputController.plausible(trace.call(.selection, composer: composer) { client.selectedRange() }) }
    func contextMarkedRange() -> NSRange { HaneulInputController.plausible(trace.call(.markedRange, composer: composer) { client.markedRange() }) }
    func contextSubstring(in range: NSRange) -> String? {
        trace.call(.substring, composer: composer) { client.attributedSubstring(from: range)?.string }
    }
}

/// 2026-12-30 (#285): 조합기가 확정한 글자를 조합 자리 대신 정해 둔 곳에 넣는다(이미 영어로 확정한 낱말을 되돌릴 때).
private struct ClosureComposerClient: ComposerClient {
    let insert: (String) -> Void
    func insertText(_ text: String) { insert(text) }
    func setMarkedText(_ text: String) {}
}

@objc(HaneulInputController)
final class HaneulInputController: IMKInputController {
    private let log = Logger(subsystem: "com.hyunjincho.haneulkeyboard", category: "ime")
    private let composer = KoreanComposer()
    private let roundTripTrace = RoundTripTrace()
    private var didOverrideKeyboard = false
    private var slashEnglish = SlashEnglishSession()
    private weak var slashClient: AnyObject?
    private var externalContextPending = true
    // 2026-10-20: client RPCs can service a session callback while awaiting a reply.
    // Never continue a captured conversion into a different input session.
    private var sessionGeneration: UInt = 0
    private var inputSequence: UInt = 0
    /// 2026-12-30 (#285, 리뷰 69): 지금 처리하는 키 도중에 입력칸을 떠났는가.
    private var leftDuringKey = false
    /// 2026-12-30 (#285, 리뷰 79): 조합하는 동안 이 앱이 조합 범위를 알려 주었는가. 그런 앱의 '조합 없음'만 믿는다(`compositionIsGone`).
    /// 앱마다 처음 조합할 때 한 번 묻고, 알려 주지 않으면 세션마다 한 번만 다시 묻는다.
    private var clientReportsMark = false
    private var markAskedSession: UInt?

    // Chromium hosts can acknowledge replacement before their text snapshot updates.
    // Keep only a candidate until a later shortcut verifies the expected surface.
    // It never enables English context by itself or survives an input-session boundary.
    // 2026-12-31 (#348): 다음 키가 글자이면 후보는 버리고, 앞말은 그 낱말을 치기 직전에 화면에서 읽는다.
    private struct DeferredManualToggle {
        let identifier = UUID()
        let generation: UInt
        let start: Int
        let trailing: String
        let hangul: String
        let english: String
        let toEnglish: Bool
        let origin: KoreanComposer.ConversionOrigin
    }
    private var deferredManualToggle: DeferredManualToggle?

    // 2026-11-07 (#173, 리뷰 F-2): 저장 쌍의 교체도 늦은 읽기 호스트에서는 거부로 읽힌다(화면은 이미 바뀌었다).
    // 다음 키에서 한 번만 표면을 대조해 미뤄 둔 상태 전이·기록을 마친다. 타이머는 쓰지 않고 세션 경계를 넘지 않는다.
    private struct DeferredPairToggle {
        let start: Int
        let hangul: String
        let english: String
        let toEnglish: Bool
        let origin: KoreanComposer.ConversionOrigin
        let previousEnglishWord: String?
        /// 2026-12-30 (#285): 교체 뒤 커서가 있을 자리. 다음 키에서 커서가 여기를 떠났으면 이 낱말의 영어 문맥을 새 자리로 가져가지 않는다.
        let caret: CaretAnchor
    }
    private var deferredPairToggle: DeferredPairToggle?

    /// 2026-12-30 (#285): 변환 단축키(Shift+Space)가 방금 한 일. 바로 다음 키 한 번만 본다.
    /// 다음 글자(ㅃ·ㅖ·`(`)를 치려고 Shift를 스페이스보다 먼저 누르면 단축키와 구분되지 않아 앞 낱말이 영어로 바뀌고 스페이스가
    /// 사라졌다(`사과 빵`→`apple빵`). 누르는 순간에는 알 수 없으니 일단 바꾸고, `RevertKey.shiftRolloverWindow` 안에 Shift 글자가
    /// 이어지면 바꾸기 전으로 되돌린 뒤 스페이스를 넣는다. 시각·자리·바꾼 낱말만 메모리에 두고 다음 키에서 버린다.
    private struct ShiftSpaceReceipt {
        enum Change {
            /// 되돌리지 않는다: 연달아 눌렀거나 이미 띄어 쓴 낱말이다(일부러 누른 것).
            case deliberate
            /// 화면은 그대로이고 키만 사라졌다(커서 앞을 읽지 못하는 앱).
            case swallowed
            /// 조합 중인 낱말의 표시만 바꿨다(조사 미리보기).
            case preview
            /// 조합 중이던 등록 낱말을 `inserted`로 확정했다.
            case composition(start: Int, inserted: String)
            /// 확정된 낱말 `old`를 `new`로 바꿨다. 앱이 아직 반영하지 않았거나 거부했을 수도 있다.
            case replacement(start: Int, old: String, new: String, trailing: String)
        }
        let change: Change
        let time: TimeInterval
        let generation: UInt
        let state: KoreanComposer.Snapshot
        let externalContextPending: Bool
        /// 바꾼 낱말 바로 왼쪽이 여는 큰따옴표인가 — 그러면 이어 친 `"`는 닫는 따옴표다.
        let openedByQuote: Bool
        /// 되돌림 기록을 남겼으면 남기기 전 목록.
        let previousReverts: RecentReverts?
    }
    private var shiftSpaceReceipt: ShiftSpaceReceipt?
    /// 지금 처리 중인 단축키 입력(바꾸기 전 상태). Shift+Space가 아니면 nil.
    private var shiftSpaceInProgress: (time: TimeInterval, repeated: Bool, state: KoreanComposer.Snapshot, contextPending: Bool)?

    /// 2026-12-30 (#285): 직전 키가 Backspace였고 조합이 비었다 — 바로 다음 글자가 지우고 남은 한글에 이어지는지 한 번 본다.
    private var mayContinueHangul = false
    /// 2026-12-30 (#285): 지금 눌려 있는 단축키가 이미 낱말을 바꾸는 데 쓰였는가. 길게 누르면 반복되는 키가 같은 낱말을 계속 뒤집어, 떼는 순간에
    /// 따라 영어가 남기도 한글이 남기도 했다. 새로 누른 키에서 지운다.
    private var shortcutPressUsed = false

    /// 2026-11-12 (#224, 리뷰 input-core-F-9): 보안 입력 판정을 바꿔 끼울 수 있게 한다. 제품은 늘 이 기본값(시스템 함수)을 쓴다.
    /// 컨트롤러 시험이 시험용 판정을 넣어, 실제 Mac의 보안 입력 상태와 무관하게 켜짐·꺼짐 갈래를 모두 돌린다.
    /// 이 파일에서 시스템 함수 `IsSecureEventInputEnabled`를 직접 부르는 곳은 이 기본값 하나뿐이다(scripts/run_controller_tests.py가 센다).
    ///
    /// 2026-11-14 (#224, 리뷰 input-core-F-2 — 오너 결정: **좁히지 않고 알린다**): `IsSecureEventInputEnabled`는 세션 전체 값이라
    /// 뒤로 간 앱이 켜 둔 보안 입력에도 참이 된다. 실기기에서 재현했다 — 크롬 로그인 화면의 비밀번호 칸에 커서를 둔 채 다른 앱으로 가면
    /// 크롬이 보안 입력을 계속 켜 두고, 그동안 이 입력기는 모든 앱에서 조합하지 않는다(애플 2벌식은 조합한다).
    /// 좁히는 설계(켠 앱과 지금 클라이언트를 비교)는 두 검토(Fable 5.2·Codex)가 막았다: 시스템은 켠 앱을 하나만 알려 줘 여러 앱이 켜면
    /// 지금 앱의 암호 프롬프트에서 보호가 꺼질 수 있고, 아무 프로세스나 먼저 켜 두면 보호를 끌 수 있게 되며, 조합으로 판정되면 읽기·기록 경로도 열린다.
    /// 또 2026-11-12 이 자리의 설계 메모가 쓰려던 `CGSessionCopyCurrentDictionary()`의 `kCGSSessionSecureInputPID`는 켠 앱이 아니라
    /// **맨 앞 앱**을 따라간다(실측) — 쓰지 않는다. 그래서 이 판정은 그대로 두고, 메뉴바 앱이 메뉴를 열 때 이유를 알린다(`SecureInputNotice`, #246).
    /// 다시 좁히려면 #224 댓글의 실측과 검토 결과부터 본다.
    var isSecureInputActive: () -> Bool = { IsSecureEventInputEnabled() }

    /// 2026-11-12 (#224, 리뷰 input-core-F-1, 오너 결정 가): 직전 keyDown이 Shift가 붙은 글자 키였으면 그 시각(NSEvent.timestamp), 아니면 nil.
    /// 키 내용은 남기지 않는다 — "Shift 글자였다"는 사실과 시각만. flagsChanged는 여전히 구독하지 않는다(아래 recognizedEvents).
    private var lastShiftedCharacterTime: TimeInterval?

    /// 2026-12-30 (#315): 직전 키가 앱에 바로 보낸 숫자였으면 그 시각, 아니면 nil. 어떤 숫자인지는 남기지 않는다.
    /// 커서 앞을 읽지 못하는 앱(Ghostty)에서 `12/30`의 `/`를 알아보는 데만 쓴다. 터미널의 `1. Yes / 2. No`에서 고른 숫자는 글자로 들어가지
    /// 않으므로, `typedTogetherWindow`를 넘겨 친 `/`(고른 뒤의 `/clear`)는 숫자 뒤로 보지 않는다.
    private var lastDigitTime: TimeInterval?
    private static let typedTogetherWindow: TimeInterval = 1

    /// 2026-11-12 (#224, 리뷰 input-core-F-3·F-6): 경계 뒤 커서가 있어야 할 자리. 커서 자리에 기대는 기억(영어 문맥·보낸 숫자·수량·
    /// 되돌림 쌍)이 남을 때만 적고, 바로 다음 키 한 번만 쓴다. 조합이 없을 때의 마우스 클릭은 호스트가 알려 주지 않을 수 있다(크롬)
    /// — 다음 키에서 커서가 이 자리가 아니면 앞 낱말의 기억을 버린다. 위치만 다루고 글자는 읽지 않는다.
    private struct CaretAnchor {
        /// 경계 키를 처리하며 읽은 커서(앱이 경계 글자를 넣기 전). 다음 키에도 이 값이면 커서가 늘 같은 값인 호스트(Ghostty형)이거나
        /// 앱이 경계 글자를 넣지 않은 것이라 이동인지 알 수 없다 — 지금처럼 기억을 쓴다.
        let observed: Int
        /// 다음 키 때 커서가 있어야 할 자리. 둘째 값은 확정 직후 넣기 전 커서를 주는 호스트(크로미움형 가정)용이다.
        let expected: [Int]
        /// 2026-12-31 (#346): 그 자리 바로 앞에 있어야 할 글자(방금 넣은 낱말과 경계). 다음 키에서 커서가 어긋났을 때만 커서 앞과 견준다(`sentTextPrecedes`).
        let sent: String
        /// `sent`에 낱말이 들어 있는가. 경계뿐이면(숫자 뒤의 스페이스) 다른 자리에도 흔하므로 커서가 그대로라는 증거로는 쓰지 않는다.
        let holdsWord: Bool
        /// 2026-12-31 (#353): 자리를 적은 뒤 마우스 단추를 눌렀는가. 글자로도 커서로도 알 수 없을 때, 눌렀으면 옮겨진 것으로 본다.
        var mousePressed = false
    }
    private var caretAnchor: CaretAnchor?
    /// 2026-11-13 (#224, 좁은 재검토 input P2-1): 이 입력 세션에서 커서 값이 적어 둔 자리와 **한 번이라도 맞았는지**(그 세대 번호).
    /// 조합 중에는 커서를 주고 키가 끝나면 0으로 되돌리는 앱(숨은 입력칸으로 키만 받는 편집기)에서는 클릭이 없어도 늘 '옮겨짐'으로 읽혀
    /// 영어 문맥을 낱말마다 버렸다(`want to go` → `want 새 해`). 커서를 제대로 알려 주는 것이 확인된 세션에서만 이동으로 판정한다
    /// — 슬래시 쪽 `caretMatched`와 같은 생각. 2026-12-31 (#346): 커서 앞의 글자로 가릴 수 있으면 그것이 먼저고(`sentTextPrecedes`),
    /// 이 값은 글자로 알 수 없을 때만 본다. 예전에는 세션의 첫 영어 낱말 바로 뒤 클릭을 잡지 못했다.
    private var caretTrustedSession: UInt?

    /// 2026-12-30 (#328): 커서 앞에서 영어 낱말을 읽은 자리. 그 낱말을 앞말로 들고 있는 동안만 값이 있다(`dropStaleExternalContext`).
    private var externalContextCaret: Int?

    // Listen ONLY for .keyDown and mouse button presses. macOS routes
    // CapsLock-based Korean<->ABC switching automatically via
    // TICapsLockLanguageSwitchCapable in plist, and we must NOT subscribe to
    // .flagsChanged — every Shift press fires a flagsChanged event, and if we
    // react to it (even just to read state) it's easy to accidentally flush
    // the in-flight Hangul syllable, which is what breaks 쌍자음 input
    // (ㅆ ㄲ ㄸ ㅉ ㅃ).
    // 2026-12-31 (#352): 마우스 단추를 누르는 순간도 받는다. 키만 받겠다고 하면 조합하던 중의 누름을 InputMethodKit이 대신 처리하고(IMKInputController.h
    // `recognizedEvents:`), Safari는 그 누름을 입력기가 쓴 것으로 보아 페이지에 넘기지 않는다 — 치던 채 단추나 링크를 누르면 두 번 눌러야 했다
    // (macOS 27.3.1 실측). 떼기·끌기·움직임은 받지 않는다.
    override func recognizedEvents(_ sender: Any!) -> Int {
        Int(NSEvent.EventTypeMask.keyDown.union(Self.mousePresses).rawValue)
    }

    private static let mousePresses: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]

    /// 2026-12-31 (#352): 마우스 단추를 눌렀다. 조합하던 글자는 보이는 그대로 확정한다 — 전에는 InputMethodKit이 같은 콜백을 불러 주었다. 누름은 부른 쪽이
    /// 앱에 그대로 돌려준다. 이벤트에 든 누른 자리는 읽지 않는다.
    /// 조합이 없으면 다음 낱말 직전에 커서 앞을 다시 보게만 한다(#353). 커서가 정말 옮겨졌는지는 다음 키에서 안다. 크롬은 조합이 없을 때의 누름을 알려 주지 않는다.
    private func mousePressed(_ sender: Any!) {
        guard composer.hasPendingComposition else {
            caretAnchor?.mousePressed = true
            externalContextPending = true
            return
        }
        commitComposition(sender)
    }

    override func activateServer(_ sender: Any!) {
        sessionGeneration &+= 1
        deferredManualToggle = nil
        deferredPairToggle = nil
        shiftSpaceReceipt = nil
        shiftSpaceInProgress = nil
        lastDigitTime = nil
        mayContinueHangul = false
        caretAnchor = nil
        roundTripTrace.record(.activateBegin, composer: composer)
        defer { roundTripTrace.record(.activateEnd, composer: composer) }
        log.log("activateServer")
        slashEnglish.reset()
        externalContextPending = true
        slashClient = sender as AnyObject?
        leftDuringKey = false
        // NOTE: never query the client (markedRange/attributes/...) in here —
        // it deadlocks Chromium-based apps. Defaults reads only.
        // 2026-09-19 (#32): 메인 앱이 지워졌는지 확인 — 즉시 반환하고 백그라운드에서
        // 60초에 한 번만 조회한다(전환 경로에 동기 작업을 얹지 않는다).
        OrphanWatcher.shared.checkIfDue()
        composer.autoEnglishEnabled =
            UserDefaults.standard.object(forKey: "haneul.autoEnglishEnabled") as? Bool ?? true
        // 2026-09-21 (#53): 개인 사전도 같은 시점에 읽는다(defaults 읽기뿐 — 클라이언트 질의 아님).
        composer.personalDictionary = PersonalDictionary.load(from: .standard)
        composer.resetEnglishContext() // 새 필드/앱 — 영어 문맥은 이어지지 않음
        if let client = sender as? IMKTextInput {
            client.overrideKeyboard(withKeyboardNamed: "com.apple.keylayout.ABC")
            didOverrideKeyboard = true
        }
    }

    override func deactivateServer(_ sender: Any!) {
        sessionGeneration &+= 1
        deferredManualToggle = nil
        deferredPairToggle = nil
        shiftSpaceReceipt = nil
        shiftSpaceInProgress = nil
        lastDigitTime = nil
        mayContinueHangul = false
        caretAnchor = nil
        roundTripTrace.record(.deactivateBegin, composer: composer)
        defer { roundTripTrace.record(.deactivateEnd, composer: composer) }
        log.log("deactivateServer")
        slashEnglish.reset()
        externalContextPending = false
        slashClient = nil
        leftDuringKey = true
        // 묻는 사이 다음 키가 와도 새 조합으로 시작하도록 조합을 먼저 꺼낸다.
        let pending = sender is IMKTextInput ? composer.takeComposition() : nil
        // 2026-12-30 (#319): 떠난 칸의 마지막 낱말·숫자를 다음에 켜질 때까지 들고 있지 않는다. 묻기 전에 비운다 — 묻는 사이 켜진 새 칸의 것을 지우면
        // 거기서 친 `10mm`가 `10ㅡㅡ`로 남는다.
        composer.resetEnglishContext()
        if let client = sender as? IMKTextInput, let left = pending, !compositionIsGone(client) {
            let target = IMKComposerClient(client: client, trace: roundTripTrace, composer: composer)
            target.insertText(left)
            target.setMarkedText("")
        }
        super.deactivateServer(sender)
    }

    /// 2026-12-30 (#285, 리뷰 79): 떠나는 칸에 우리 조합이 이미 없는가. 사파리는 페이지가 조합하던 칸을 지우거나 창을 띄우면 조합을 제가 끝내고 새 칸으로
    /// 옮긴 뒤에야 떠난다고 알린다. 그때 확정하면 앞 칸의 글자가 새 칸에 한 번 더 들어간다(비밀번호 칸에도 들어갔다 — 27.3.1 실측).
    /// 조합 범위를 알려 주던 앱이 없다고 답할 때만 그렇게 본다. 모르면 확정한다 — 글자를 잃는 쪽이 더 나쁘다.
    /// 보안 입력이 켜져 있어도 조합 범위(숫자)만은 묻는다. 커서와 글자는 묻지 않는다.
    private func compositionIsGone(_ client: IMKTextInput) -> Bool {
        guard clientReportsMark else { return false }
        let marked = roundTripTrace.call(.markedRange, composer: composer) { client.markedRange() }
        guard marked.location == NSNotFound || marked.length == 0 else { return false }
        // 답을 받지 못해도 '없음'으로 읽힌다. 커서를 답하면 앱이 답한 것이다.
        return isSecureInputActive() || tracedSelection(client).location != NSNotFound
    }

    override func commitComposition(_ sender: Any!) {
        sessionGeneration &+= 1
        deferredManualToggle = nil
        deferredPairToggle = nil
        shiftSpaceReceipt = nil
        shiftSpaceInProgress = nil
        mayContinueHangul = false
        caretAnchor = nil
        roundTripTrace.record(.commitBegin, composer: composer)
        defer { roundTripTrace.record(.commitEnd, composer: composer) }
        // #87: 이 콜백에는 확정 원인/키 이벤트 ID가 없다. 같은 프록시도 다른 입력칸을
        // 나타낼 수 있으므로 세션 종료 요청은 항상 초기화한다. 직전 Enter/Tab/Esc만
        // 보고 다음 commit을 무시하면 다음 마우스·포커스 이동을 삼킬 수 있다.
        // 키 자체로는 종료하지 않지만, 호스트가 명시적으로 세션 종료를 요청하면 종료한다.
        // Apple IMKServerInput.commitComposition: 종료 시 per-session variables를 정리.
        slashEnglish.reset()
        externalContextPending = true
        slashClient = sender as AnyObject?
        guard let client = sender as? IMKTextInput else { return }
        composer.commit(to: IMKComposerClient(client: client, trace: roundTripTrace, composer: composer))
        composer.resetEnglishContext() // 클릭/포커스 이동 = 문맥 단절
    }

    override func handle(_ event: NSEvent!, client sender: Any!) -> Bool {
        guard let event else { return false }
        if Self.mousePresses.contains(NSEvent.EventTypeMask(type: event.type)) {
            mousePressed(sender)
            return false
        }
        guard event.type == .keyDown else { return false }
        guard let client = sender as? IMKTextInput else { return false }
        inputSequence &+= 1
        let eventSequence = inputSequence

        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        // 2026-11-12 (#224, 리뷰 input-core-F-1): 직전 키가 Shift 글자였는지와 그 시각만 남긴다(키 내용은 남기지 않는다).
        let previousShiftedCharacterTime = lastShiftedCharacterTime
        lastShiftedCharacterTime = RevertKey.isShiftedCharacterKey(keyCode: event.keyCode,
            modifierFlagsRaw: mods.rawValue, characters: event.characters) ? event.timestamp : nil
        let previousDigitTime = lastDigitTime
        lastDigitTime = nil
        // Key codes/characters are keystroke content — never log them as
        // .public (an IME writing keystrokes to the unified log is a
        // keylogger). Even with .private redaction, emitting one log record
        // per keystroke is poor hygiene for an IME — so the whole typing-path
        // log is Debug-only; release builds write nothing per keystroke.
        #if DEBUG
        log.log("keyDown code=\(event.keyCode, privacy: .private) shift=\(mods.contains(.shift), privacy: .public) caps=\(mods.contains(.capsLock), privacy: .public)")
        #endif

        if !didOverrideKeyboard {
            client.overrideKeyboard(withKeyboardNamed: "com.apple.keylayout.ABC")
            didOverrideKeyboard = true
        }

        let composerClient = IMKComposerClient(client: client, trace: roundTripTrace, composer: composer)

        // 클라이언트 교체 시 이전 대상의 임시 영어 상태를 넘기지 않는다.
        // 객체 식별만 비교하며 입력 내용·커서·앱 정보를 추가 조회하지 않는다.
        if slashClient !== (sender as AnyObject?) {
            sessionGeneration &+= 1
            deferredManualToggle = nil
            deferredPairToggle = nil
            roundTripTrace.record(.clientChangedBegin, composer: composer)
            defer { roundTripTrace.record(.clientChangedEnd, composer: composer) }
            slashEnglish.reset()
            slashClient = sender as AnyObject?
            composer.resetEnglishContext()
            externalContextPending = true
            caretAnchor = nil
            mayContinueHangul = false
            clientReportsMark = false
            markAskedSession = nil
        }
        // 2026-12-30 (#285, 리뷰 69): 앱의 답을 기다리는 사이 입력칸을 떠났으면 이 키의 글자를 조합으로 남기지 않는다. 남으면 다음 칸에서 이어졌다.
        // 바로 아래의 첫 질문 사이에 떠난 것도 알아야 하므로 묻기 전에 시작한다.
        leftDuringKey = false
        defer { if leftDuringKey { composer.commit(to: composerClient) } }
        if composer.hasPendingComposition, !clientReportsMark, markAskedSession != sessionGeneration {
            markAskedSession = sessionGeneration
            let marked = tracedMarkedRange(client)
            clientReportsMark = marked.location != NSNotFound && marked.length > 0
        }
        let eventSession = sessionGeneration
        // 2026-11-12 (#224): 앞 경계에서 적어 둔 커서 자리는 이 키에서만 쓴다 — 어느 갈래로 빠지든 낡은 값이 남지 않게 먼저 비운다.
        var anchor = caretAnchor
        caretAnchor = nil
        // 2026-12-30 (#285): 직전 단축키의 기록도 이 키에서만 쓴다.
        let receipt = shiftSpaceReceipt
        shiftSpaceReceipt = nil
        shiftSpaceInProgress = nil
        let afterDelete = mayContinueHangul
        mayContinueHangul = false

        let revertKey = RevertKey.couldMatch(keyCode: event.keyCode, modifierFlagsRaw: mods.rawValue)
            ? RevertKey.resolve(rawValue: UserDefaults.standard.string(forKey: RevertKey.defaultsKey)) : nil
        let shortcutMatched = revertKey?.matches(keyCode: event.keyCode, modifierFlagsRaw: mods.rawValue) ?? false
        // 2026-12-30 (#285): 반복된 키는 새로 누른 단축키가 아니다. 첫 누름이 낱말을 바꿨으면 반복은 버리고(Shift를 먼저 떼어 보통
        // 스페이스로 바뀐 반복도 같다), 바꿀 것이 없어 스페이스로 나갔으면 반복도 스페이스다.
        let toggleMatched = shortcutMatched && !event.isARepeat
        if !event.isARepeat { shortcutPressUsed = false }
        let heldAfterToggle = shortcutPressUsed && event.keyCode == 49
        // 2026-11-12 (#224, 리뷰 input-core-F-1, 오너 결정 가): Shift로 친 글자(`세계`의 ㅖ·`?` 등) 뒤 Shift를 떼기 전에 누른 Space는
        // 변환 단축키가 아니라 스페이스다 — 0.35초 안이면 아래 일반 경계로 보낸다. 저장 쌍 되돌리기(방금 자동 변환한 낱말)는
        // 그대로 둔다(toggleMatched로 판정). 다른 수정자를 일부러 함께 누르는 단축키(Option·Control 조합)는 해당 없다(RevertKey).
        let shiftRollover = toggleMatched && revertKey?.isShiftRollover(
            previousShiftedCharacterAt: previousShiftedCharacterTime, now: event.timestamp) == true
        let isToggle = toggleMatched && !shiftRollover
        if !isToggle, !heldAfterToggle {
            // 2026-12-31 (#348): 크롬은 바꾼 글자를 한 박자 늦게 알려 주어, 단축키의 결과를 확인하지 못한 채 다음 글자가 온다. 그래서 `새 `를 `to `로 바꾸고 친
            // `해 `가 한글로 남았다. 다음 낱말 직전에 커서 앞을 읽어 앞말로 삼는다. 정말 거부한 앱에는 한글이 남아 있어 앞말이 되지 않는다.
            // 뜻으로 바꾼 낱말(`사과`→`apple`)은 `applyToggle`과 같이 앞말로 치지 않는다.
            if let toggle = deferredManualToggle, toggle.toEnglish, toggle.origin == .keyboard { externalContextPending = true }
            deferredManualToggle = nil
        }

        // (secure-input) 정상적인 secure 필드는 macOS가 서드파티 IME를 아예
        // 우회하지만(PRIVACY.md #4), 그 우회가 안 걸리는 예외 상황에 대비한
        // 방어선이다 — 조합 중이던 자모를 흘리지 않고 커밋한 뒤, 이번 키는
        // 조합하지 않고 그대로 통과시킨다(review0706 P3-4).
        if isSecureInputActive() {
            deferredManualToggle = nil
            deferredPairToggle = nil
            slashEnglish.reset()
            externalContextPending = false
            composer.commit(to: composerClient)
            composer.resetEnglishContext()
            return false
        }

        if heldAfterToggle {
            caretAnchor = anchor   // 다음에 새로 누른 키가 쓸 기억은 그대로 둔다
            shiftSpaceReceipt = receipt
            return true
        }

        // R12: bounded opt-in state diagnostics; no keystroke/text logging.
        let traceState = roundTripTrace.beginHandle(isToggle: isToggle, composer: composer)
        defer { roundTripTrace.endHandle(traceState, composer: composer) }

        // 2026-12-30 (#285): 직전 Shift+Space가 단축키가 아니라 다음 글자의 Shift를 먼저 누른 띄어쓰기였으면 되돌리고 이어서 처리한다.
        if let receipt, startsWordAfterShiftSpace(event, mods: mods, receipt: receipt) {
            undoShiftSpace(receipt, client: client, generation: eventSession, inputSequence: eventSequence)
            anchor = nil   // 되돌리며 커서가 옮겨졌다
            if eventSession != sessionGeneration, isSecureInputActive() { return false }
        }

        // 이번 키가 무엇이든 앞 키의 되돌리기를 먼저 마무리한다(다음 단어가 조합되기 전에 문맥이 화면과 맞아야 한다).
        if deferredPairToggle != nil {
            settleDeferredPairToggle(client: client, generation: eventSession, inputSequence: eventSequence)
            guard eventSession == sessionGeneration else { return isToggle }
        }

        // #87: Backspace·Shift+Space·단축키보다 먼저 분기한다. 영어 상태에서는
        // 키를 소비하거나 재삽입하지 않아 앱의 삭제·단축키·Option 입력이 그대로 동작한다.
        // OFF도 다음 키부터 반영한다. 입력 내용은 이 상태에 저장되지 않는다.
        // 세션이 바뀌어도 아직 처리하지 않은 원래 키는 앱에 전달한다.
        // 아래 명시적 변환 경로의 stale 작업 취소와 달리 키 자체를 소비하면 안 된다.
        let slashEnabled = SlashEnglishSession.isEnabled(in: .standard)
        var slashContext: SlashEnglishSession.Context?
        if slashEnabled, slashEnglish.isActive {
            var left: String?   // `/` 바로 앞 글자. 입력칸 맨 앞이면 빈 문자열, 모르면 nil
            if let trigger = slashEnglish.triggerRange {
                let selection = tracedSelection(client)
                guard eventSession == sessionGeneration else { return false }
                let marked = tracedMarkedRange(client)
                guard eventSession == sessionGeneration else { return false }
                var triggerText = tracedSubstring(client, from: trigger)?.string
                guard eventSession == sessionGeneration else { return false }
                // 2026-11-12 (#224, 리뷰 input-core-F-5): 확정 직후 커서를 늦게 주는 호스트(가짜 호스트로 재현)는 길이가 바뀌는 변환
                // 바로 뒤 `/`의 자리를 옛 커서로 잡게 한다(`and/or` → `and/ㅐㄱ`). 그 자리 글자가 `/`가 아니고, 커서에서 `/` 뒤에 친 글자
                // 수만큼 앞이 `/`이면 그 자리로 다시 잡는다(읽기 1회). 다른 경우는 지금처럼 "기호가 사라짐"으로 본다.
                // 2026-12-30 (#315): 자리를 읽지 못했을 때(nil)도, 첫 키가 아니어도 찾아본다. 크롬은 페이지가 칸을 비운 뒤 `/`의 자리를
                // 비우기 전 커서로 잡게 하고, 그 자리는 새 글보다 뒤라 읽히지 않는다(가상 Mac 실측).
                if triggerText != "/", let typed = slashEnglish.typedAfterTrigger, selection.length == 0, SlashEnglishSession.noMarkedText(marked),
                   selection.location != NSNotFound, selection.location > typed, selection.location - 1 - typed != trigger.location {
                    let location = selection.location - 1 - typed
                    let before = tracedSubstring(client, from: NSRange(location: location, length: 1))?.string
                    guard eventSession == sessionGeneration else { return false }
                    if before == "/", slashEnglish.relocateTrigger(to: location) { triggerText = "/" }
                }
                if slashEnglish.needsLeft, triggerText == "/", let start = slashEnglish.triggerRange?.location {
                    left = start == 0 ? "" : tracedSubstring(client, from: NSRange(location: start - 1, length: 1))?.string
                    guard eventSession == sessionGeneration else { return false }
                }
                slashContext = .init(selection: selection, markedRange: marked, triggerText: triggerText)
                // 2026-12-30 (#290): 글자를 못 읽는 앱에서만, 필요한 동안만 커서의 화면 위치를 읽는다.
                if triggerText == nil, slashEnglish.wantsCaret {
                    let caret = tracedCaret(client, at: selection)
                    guard eventSession == sessionGeneration else { return false }
                    slashContext?.caret = caret
                }
            }
            slashEnglish.decide(left: left)
        }
        let slashAction = slashEnglish.process(
            characters: event.characters, keyCode: event.keyCode,
            modifierFlagsRaw: mods.rawValue,
            enabled: slashEnabled, context: slashContext)
        if slashAction == .begin {
            externalContextPending = false
            let startsAbbreviation = composer.isSingleShiftedKey   // `A/S`·`O/X`의 앞 글자
            // Fn 등 passive modifier 분기로 빠지지 않게 slash 시작 경계를 먼저 처리.
            // 문자열 누락의 물리 키 fallback도 확정 경계는 실제 '/'와 동일하다.
            let committed = commitActiveBoundary("/", client: client).committed
            guard eventSession == sessionGeneration else { return false }
            // 2026-12-30 (#315) 오너 결정: 숫자나 한글 바로 뒤의 `/`(`12/30에`·`남/여`)는 영어를 시작하지 않는다. 방금 확정한 낱말이 있으면
            // 그 낱말로 정하고, 없으면 다음 키에서 `/` 앞 한 글자를 읽어 정한다. 읽지 못하는 앱에서는 바로 앞에 이어 친 숫자만 안다.
            if !startsAbbreviation {
                if committed.isEmpty {
                    slashEnglish.decideLeftOnNextKey(ifUnreadable: previousDigitTime.map { event.timestamp - $0 < Self.typedTogetherWindow } ?? false)
                } else if SlashEnglishSession.followsNumberOrHangul(committed) {
                    slashEnglish.reset()
                }
            }
            if slashEnglish.isActive {
                // 변환으로 앞 단어 길이가 달라질 수 있으므로 확정 이후의 위치를 쓴다.
                let selection = tracedSelection(client)
                guard eventSession == sessionGeneration else { return false }
                let marked = tracedMarkedRange(client)
                guard eventSession == sessionGeneration else { return false }
                // 커서 번호를 제대로 주는 앱에는 묻지 않는다 — 늘 0이라고 답하는 앱(Ghostty)과 입력칸 맨 앞에서만 한 번 읽는다.
                let caret = selection.location == 0 && selection.length == 0 ? tracedCaret(client, at: selection) : nil
                guard eventSession == sessionGeneration else { return false }
                slashEnglish.captureTrigger(in: selection, markedRange: marked, caret: caret)
            }
            return false
        }
        if slashAction == .passThrough || slashAction == .end {
            externalContextPending = false
            composer.resetEnglishContext()
            return false
        }

        dropStaleExternalContext(client: client, generation: eventSession)
        if eventSession != sessionGeneration, isSecureInputActive() {   // 읽는 사이 보안 입력이 켜졌다 — 첫머리의 방어선과 같게 끝낸다
            composer.commit(to: composerClient)
            composer.resetEnglishContext()
            return false
        }

        if event.keyCode == 51 {
            externalContextPending = false
            // (H-08) Cmd/Opt/Ctrl+Backspace(단어·줄 삭제)는 composer가 먹지
            // 않고 클라이언트가 처리하게 한다 — 조합 중에도 일상 단축키가 한
            // 자모 삭제로 둔갑하지 않도록. 무수정 Backspace만 자모를 떼어낸다.
            if mods.contains(.command) || mods.contains(.option) || mods.contains(.control) {
                composer.commit(to: composerClient)
                composer.resetEnglishContext()
                return false
            }
            refreshAutomaticSettings(client: client)
            if isSecureInputActive() {
                composer.commit(to: composerClient)
                composer.resetEnglishContext()
                externalContextPending = false
                return false
            }
            let handled = composer.deleteBackward(client: composerClient)
            // Backspace into already-committed text (composer absorbed
            // nothing) breaks any English run — otherwise a wrongly-converted
            // word (새→to) can't be fixed by delete+retype (it re-converts).
            if !handled {
                // 2026-11-04: 앱에 보낸 숫자를 지우면 기억한 숫자열에서도 뺀다(12.5ml을 지우고 oz → 12oz).
                // 2026-12-30 (#285, 리뷰 85): 커서가 그 숫자 뒤에 있을 때만이다. 클릭과 Cmd+A는 입력기에 오지 않아, 다른 곳을 눌러 지우거나 골라 지워도
                // 숫자를 계속 기억했다(`10`을 치고 윗줄을 눌러 지운 뒤 `ㅡㅡ` → `mm`). 지운 뒤의 자리도 적어 다음 키에서 다시 맞춰 본다.
                var run = composer.digitRunAfterHostDelete()
                if run != nil, let anchor {
                    let selection = tracedSelection(client)
                    if eventSession == sessionGeneration {
                        if !caretStayed(selection, at: anchor, client: client) { run = nil }
                        else if selection.length == 0, selection.location != NSNotFound, selection.location > 0 {
                            caretAnchor = CaretAnchor(observed: selection.location, expected: [selection.location - 1],
                                                      sent: run ?? "", holdsWord: false)
                        }
                    }
                }
                composer.resetEnglishContext(keepingTypedWord: true)
                composer.setSentDigits(run)
            }
            mayContinueHangul = eventSession == sessionGeneration && !composer.hasPendingComposition
            return handled
        }

        if toggleMatched, revertKey == .shiftSpace {
            shiftSpaceInProgress = (event.timestamp, receipt != nil, composer.snapshot(), externalContextPending)
        }

        if isToggle, deferredManualToggle != nil {
            guard confirmDeferredManualToggle(client: client, generation: eventSession) else {
                // Unknown/stale reads must not fall through to keyboard inversion.
                noteShiftSpace(.deliberate)
                return true
            }
        }

        // 미확정 혼합 표시는 문서 재삽입 없이 조합 범위 안에서 원문과 왕복한다.
        if isToggle, let displayed = composer.pendingParticlePreviewText {
            let marked = tracedMarkedRange(client)
            guard eventSession == sessionGeneration else { return true }
            let selection = tracedSelection(client)
            guard eventSession == sessionGeneration else { return true }
            // 2026-12-30 (#328): 조합 자리의 글자는 읽지 않는다. 크롬은 조합하기 전의 글자로 답한다. 바꾸는 것은 우리가 띄운 조합의 표시뿐이라
            // 앱에 우리 조합이 그대로 있는지(길이와 커서)만 본다.
            if marked.location != NSNotFound, marked.length == (displayed as NSString).length,
               Self.caretEndsComposition(selection, marked: marked) {
                refreshAutomaticSettings(client: client)
                guard eventSession == sessionGeneration else { return true }
                if isSecureInputActive() {
                    composer.commit(to: composerClient)
                    composer.resetEnglishContext()
                    externalContextPending = false
                    return false
                }
                if composer.togglePendingParticlePreview(
                    client: guardedComposerClient(client, generation: eventSession)) {
                    guard eventSession == sessionGeneration else { return true }
                    externalContextPending = false
                    noteShiftSpace(.preview)
                    return true
                }
            }
        }

        // 되돌리기 키(기본 Shift+Space): 마지막 변환을 영어↔한글 토글로 교체(㉠ 직후만).
        // 커서 직전 텍스트를 읽어 boundary(스페이스·구두점)를 건너뛰고 영어/
        // 한글을 정확히 찾아 replace — 변환 시 입력된 공백("i ") 때문에 커서가
        // 영어 바로 뒤가 아니어도 옳게 동작한다. lastConversion을 유지해 연속
        // 되돌리기로 영↔한을 반복 토글(다음 글자 입력/백스페이스 시 리셋).
        // 한글 모드는 CapsLock 전환 방식이라 keyDown의 modifierFlags에
        // .capsLock이 상시 포함될 수 있다 — 엄격 비교하면 한글 모드에서 토글이
        // 발동하지 않는다(영어 모드에선 OK라 더 헷갈린다). capsLock/function을
        // 빼고 비교하는 규칙은 RevertKey.matches 안에 그대로 있다.
        // 2026-09-21 (#54): 키 조합은 설정값(haneul.revertKey, 고정 후보 4종)이다 —
        // 하드코딩 Shift+Space를 순수 타입 RevertKey로 옮겼다. defaults는 키
        // 이벤트마다 읽지 않고 **Space 키코드 + 되돌릴 변환이 있을 때만** 읽는다
        // (autoEnglishEnabled를 경계마다 다시 읽는 것과 같은 비용 수준).
        // 2026-11-12 (#224, 리뷰 input-core-F-1): 이 갈래는 Shift 겹쳐 누름이어도 탄다(toggleMatched) — 오너 결정의 예외.
        if toggleMatched, let conv = composer.lastConversion {
            let origin = composer.lastConversionOrigin
            let sel = tracedSelection(client)
            guard eventSession == sessionGeneration else { return true }
            // 2026-11-12 (#224, 리뷰 input-core-F-6): 커서가 앞 경계 뒤 적어 둔 자리 그대로면 커서 앞 쌍은 방금 넣은 글자다 —
            // 숫자·영문에 붙여 친 낱말(`안녕1apple`·`APIapple`)도 그 낱말만 되돌린다. 자리를 모르면 지금처럼 왼쪽 경계를 묻는다.
            let caretAnchored = sel.length == 0 && anchor?.expected.contains(sel.location) == true
            #if DEBUG
            log.log("ss진단A: selLoc=\(sel.location, privacy: .public) selLen=\(sel.length, privacy: .public)")
            #endif
            // 2026-11-07 (#173, 리뷰 F-6): 쌍이 있는데 커서 위치를 모르면 되돌릴 수 없다 — 흘려보내면 (T1)이 막으려는
            // 증상 그대로 되돌리기 자리에 스페이스가 들어간다. 아무것도 하지 않고 키만 소비한다.
            if sel.location == NSNotFound { noteShiftSpace(.swallowed); return true }
            // (L3) 드래그 선택 중(length>0)이면 손대지 않음.
            if sel.length == 0 {
                // 2026-11-07 (#173, 리뷰 F-15): 수동 경로는 뒤 경계를 readSpan까지 건너뛰는데 여기는 4글자만 읽어 두 번째 입력이
                // 돌아오지 못했다. 평소 읽기는 그대로 좁게 두고(긴 읽기를 잘라 주는 호스트 회귀 방지) 못 찾았을 때만 넓혀 본다.
                let pairLength = max((conv.english as NSString).length, (conv.hangul as NSString).length)
                var resolved: (text: String, replaceLen: Int, offsetFromEnd: Int)?
                var surfaceKnown = true
                var surface: NSString = ""
                for slack in [4, ManualToggle.readSpan] {
                    let readStart = max(0, sel.location - pairLength - slack)
                    let reqLen = sel.location - readStart
                    let attr = tracedSubstring(client,
                        from: NSRange(location: readStart, length: reqLen))
                    guard eventSession == sessionGeneration else { return true }
                    let before = (attr?.string ?? "") as NSString
                    #if DEBUG
                    log.log("ss진단B: reqLen=\(reqLen, privacy: .public) beforeLen=\(before.length, privacy: .public)")
                    #endif
                    // (T1) 커서 앞을 읽어줄 수 없는 클라이언트(Ghostty 등 일부 터미널)
                    // 에서는 되돌리기가 원리적으로 불가능하다 — 아래로 흘려보내면
                    // 되돌리기를 요청한 자리에 엉뚱한 스페이스만 끼어드니, 아무것도
                    // 하지 않고 키만 소비한다. 판정은 순수함수로 분리해 테스트한다(#30).
                    if KoreanComposer.toggleUnsupported(cursorLocation: sel.location,
                                                        didReadText: attr != nil) {
                        noteShiftSpace(.swallowed)
                        return true
                    }
                    // (H1) Chromium/Electron 등이 substring을 잘라 반환하면 좌표가
                    // 어긋나 인접 글자를 덮어쓴다 — 요청 길이와 다르면 안전하게 포기.
                    // boundary skip·좌측경계·매칭은 순수함수 resolveToggle이 담당
                    // (M1: IMK 비의존이라 단위테스트로 검증).
                    guard before.length == reqLen else {
                        surfaceKnown = false
                        break
                    }
                    resolved = KoreanComposer.resolveToggle(before: before as String,
                        english: conv.english, hangul: conv.hangul, atDocStart: readStart == 0,
                        requireLeftBoundary: !caretAnchored)
                    surface = before
                    if resolved != nil || readStart == 0 { break }
                }
                if let r = resolved {
                    let start = sel.location - r.offsetFromEnd
                    let wordStart = surface.length - r.offsetFromEnd
                    let trailing = surface.substring(from: wordStart + r.replaceLen)
                    replaceWord(at: start, length: r.replaceLen, with: r.text, trailing: trailing, client: client)
                    guard eventSession == sessionGeneration else { return true }
                    // (T2) Terminal.app 등은 이 교체를 조용히 무시한다 — 교체 자리를
                    // 다시 읽어 옛 글자가 그대로면 거부로 판정하고, 화면을 더
                    // 건드리지 않은 채 키만 소비한다(스페이스가 끼어들지 않게). 연속
                    // 시도해도 같은 결과가 되도록 lastConversion은 유지한다(#30).
                    let previous = r.text == conv.english ? conv.hangul : conv.english
                    // 뒤에 경계 글자 없이 바로 되바꾼 등록 낱말은 방금 단축키로 바꾼 것이다(일부러 왕복).
                    let change: ShiftSpaceReceipt.Change = trailing.isEmpty && origin != .automatic ? .deliberate
                        : .replacement(start: start, old: previous, new: r.text, trailing: trailing)
                    let openedByQuote = wordStart > 0 && surface.character(at: wordStart - 1) == 0x22
                    let rejected = KoreanComposer.toggleWasRejected(
                        textAtReplacement: tracedSubstring(client, stage: .readback,
                            from: NSRange(location: start, length: r.replaceLen))?.string,
                        previousText: previous)
                    guard eventSession == sessionGeneration else { return true }
                    #if DEBUG
                    log.log("ss진단C: rejected=\(rejected, privacy: .public)")
                    #endif
                    if rejected {
                        // 2026-11-07 (#173, 리뷰 F-2): 늦은 읽기 호스트(노션 기록)는 화면이 바뀌었어도 옛 글자를 돌려준다.
                        // 한글로 되돌리는 쪽은 영어 문맥을 바로 끊고, 기록과 영어 쪽 전이는 다음 키의 확인 뒤에 한다.
                        // 같은 날 독립 리뷰 A-P2-1: 진짜 거부(Terminal.app형)는 다음 키에서 옛 영어가 읽힌다 — 그때 끊기 전 문맥으로 되돌린다.
                        guard eventSequence == inputSequence else { return true }
                        let toEnglish = r.text == conv.english
                        let previousEnglishWord = composer.lastEnglishWord
                        if !toEnglish {
                            composer.applyToggle(toEnglish: false, hangul: conv.hangul,
                                                 english: conv.english, origin: origin)
                        }
                        deferredPairToggle = DeferredPairToggle(start: start, hangul: conv.hangul,
                            english: conv.english, toEnglish: toEnglish, origin: origin,
                            previousEnglishWord: previousEnglishWord,
                            caret: Self.replacementAnchor(start: start, text: r.text, trailing: trailing, previous: sel.location))
                        roundTripTrace.record(.deferredStored, composer: composer)
                        noteShiftSpace(change, openedByQuote: openedByQuote)
                        return true
                    }
                    // (M-01) 화면만 바꾸지 말고 내부 영어 문맥도 방향에 맞춰 전이 —
                    // r.text가 영어면 영어 문맥 복원, 한글이면 끊김. (안 하면 다음
                    // 단어가 옛 문맥으로 잘못 변환됨.)
                    composer.applyToggle(toEnglish: r.text == conv.english,
                                         hangul: conv.hangul, english: conv.english, origin: origin)
                    externalContextPending = false
                    anchorCaretAfterReplacement(start: start, text: r.text, trailing: trailing, previous: sel.location)
                    // 2026-09-21 (#53): 영어→한글로 되돌린 순간만 기록한다(한글→영어 재토글은
                    // 기록 대상이 아님 — "오변환이었다"는 신호는 되돌림 쪽뿐).
                    var previousReverts: RecentReverts?
                    if r.text != conv.english, composer.shouldRecordAutomaticRevert {
                        previousReverts = RecentReverts.load(from: .standard)
                        recordRevert(hangul: conv.hangul, english: conv.english)
                    }
                    noteShiftSpace(change, openedByQuote: openedByQuote, previousReverts: previousReverts)
                    return true
                }
                // 2026-11-07 (#173, 리뷰 F-16): 위치를 알고 읽었는데 쌍이 없다 = 저장 쌍이 낡았다(앱의 자동 교정·커서 이동).
                // 쌍과 문맥을 버리고 아래 수동 경로로 넘긴다. 쌍이 없을 때 되는 일이 쌍이 있어서 안 되던 어긋남을 없앤다.
                if surfaceKnown { composer.resetEnglishContext() }
            }
            // (M2) 불안전(읽기 잘림·드래그 선택) → 토글하지 않고 아래 일반 경계 처리로 흘려보낸다
            // (키를 먹지 않게 — 최소한 스페이스는 입력됨).
        }

        // #84 · 2026-10-09: 저장된 변환 쌍 → 등록 발음 → 기존 자판 토글 순서.
        // 일반 Space는 couldMatch에서 탈락하며 발음 사전을 조회하지 않는다.
        if composer.lastConversion == nil, isToggle {
            let phoneticEnabled = UserDefaults.standard.object(forKey: RevertKey.phoneticKey) as? Bool
                ?? RevertKey.phoneticDefault
            if composer.hasPendingComposition {
                if phoneticEnabled, handlePendingPhonetic(client: client, generation: eventSession) {
                    guard eventSession == sessionGeneration else { return true }
                    externalContextPending = false
                    return true
                }
            } else if handleManualToggle(client: client, phoneticEnabled: phoneticEnabled,
                                         generation: eventSession, inputSequence: eventSequence) {
                guard eventSession == sessionGeneration else { return true }
                externalContextPending = false
                return true
            }
        }

        // 2026-12-30 (#285): 변환 단축키로 고른 조합인데 바꿀 것이 없으면 Shift+Space와 똑같이 보통 스페이스로 끝낸다. Option·Control이 든
        // 조합을 아래 수정키 갈래로 넘기면 조합 중인 영타가 바뀌지 않은 채 굳고, Option+Space는 앱이 U+00A0을 넣는다.
        if shortcutMatched, mods.contains(.control) || mods.contains(.option) {
            let lengths = commitActiveBoundary(" ", client: client)
            anchorCaret(afterBoundary: " ", lengths: lengths, client: client, generation: eventSession)
            guard eventSession == sessionGeneration else { return true }
            tracedInsert(client, text: " " as NSString, replacementRange: NSRange(location: NSNotFound, length: 0))
            return true
        }

        // (M-02) `.numericPad`는 passive 목록에서 뺀다 — 화살표/탐색키는
        // `.function`도 함께 달려 위에서 passive로 잡히지만, 키패드 숫자·Enter는
        // `.numericPad`만 달려 예전엔 변환 없이 그대로 확정됐다. 이제 키패드
        // 문자·Enter는 아래 active boundary로 흘러 영타 변환 대상이 된다.
        // 2026-12-30 (#285): 변환 단축키는 여기로 오지 않는다 — Fn이 함께 잡힌 Shift+Space도 아래에서 스페이스로 확정한다.
        // 2026-12-30 (#315) 오너 결정: Return·Enter도 오지 않는다 — Option·Command를 누른 채 치면 영타가 깨진 한글로 굳었다(`apple`+Option+Return).
        // 수정키가 붙어도 그냥 Return과 똑같이 맨 아래에서 확정한다.
        let isReturn = event.keyCode == 36 || event.keyCode == 76
        if !shortcutMatched, !isReturn, mods.contains(.control) || mods.contains(.command)
           || mods.contains(.option) || mods.contains(.function) {
            composer.commit(to: composerClient) // passive: 변환 안 함
            composer.resetEnglishContext()      // 커서 이동/단축키 = 문맥 단절
            externalContextPending = true       // 다음 조합에서 현재 커서 앞을 다시 검증
            return false
        }

        // 2026-11-12 (#224, 리뷰 input-core-F-3): 조합이 없는 첫 키에서, 앞 경계 뒤 적어 둔 자리와 커서가 다르면(마우스 클릭 등
        // 호스트가 알려 주지 않은 이동) 앞 낱말의 영어 문맥·숫자 기억을 버리고 화살표 이동과 같이 새 자리의 문맥을 다시 본다.
        // 위치를 모르면(읽기 실패·NSNotFound) 지금처럼 둔다. 보안 입력이 켜졌으면 읽지 않는다(tracedSelection).
        if let anchor, !composer.hasPendingComposition, composer.hasCaretDependentState {
            let selection = tracedSelection(client)
            if eventSession == sessionGeneration, !caretStayed(selection, at: anchor, client: client) {
                composer.resetEnglishContext()
                externalContextPending = true
            }
            if eventSession != sessionGeneration, isSecureInputActive() {
                // 읽는 사이 보안 입력이 켜졌다 — 예전처럼 키를 그대로 넘긴다(비밀번호 칸 보호).
                return false
            }
            // 2026-11-13 (#224, 좁은 재검토 input P3-1): 읽는 사이 세션 콜백만 끼어든 경우에는 대조만 건너뛰고 키는 계속 처리한다.
            // 예전엔 여기서 false를 돌려 한글 키가 영문 낱자로 들어갔다(`want tㅐ`). #224 전에는 이 읽기 자체가 없었다.
        }

        let shifted = mods.contains(.shift)

        if let inputChar = KeyboardLayout2Set.inputCharacter(
            charactersIgnoringModifiers: event.charactersIgnoringModifiers,
            characters: event.characters,
            keyCode: Int(event.keyCode),
            shifted: shifted
        ) {
            refreshAutomaticSettings(client: client)
            prepareExternalEnglishContext(client: client)
            let continuesHangul = afterDelete && caretFollowsHangul(client: client, generation: eventSession)
            // 문맥 읽기 왕복 중 secure 상태가 바뀌면 이번 키도 IME에서 처리하지 않는다.
            if isSecureInputActive() {
                composer.commit(to: composerClient)
                composer.resetEnglishContext()
                externalContextPending = false
                return false
            }
            // 2026-12-30 (#285): 괄호·따옴표·물음표의 Shift를 늦게 떼어 첫 자모까지 걸린 Shift는 영어 대문자로 보지 않는다.
            composer.beginWord(leadingShiftIsRollover: shifted
                && RevertKey.isWithinShiftRollover(since: previousShiftedCharacterTime, now: event.timestamp),
                continuesHangul: continuesHangul)
            return composer.handleInput(String(inputChar), client: composerClient)
        }

        // 2026-09-19 (#34): 조합 중의 `'`는 경계가 아니라 단어 내부 문자다 —
        // i'm·don't 같은 축약형을 통째로 변환하려면 `'`가 단어에 붙어 있어야
        // 한다. 단어가 비어 있거나(여는 따옴표 `'안녕`) 이미 `'`가 있으면
        // composer가 false를 돌려주고, 그대로 아래 기존 경계 처리로 흘러간다.
        // (L-02와 같은 이유로 실제 출력 문자 기준 — Shift+'는 `"`라 안 걸린다.)
        if let typed = event.characters?.first, Contractions.isApostrophe(typed),
           composer.handleApostrophe(typed, client: composerClient) {
            externalContextPending = false
            return true
        }

        // 2026-10-06 (#5): 등록된 영숫자 이름의 숫자를 단어 안에 유지한다.
        // 개인 사전에 방금 추가한 이름도 첫 숫자부터 인식하도록 새 값을 읽는다.
        if let typed = event.characters?.first, AlphanumericWords.isDigit(typed) {
            composer.personalDictionary = PersonalDictionary.load(from: .standard)
            if composer.handleDigit(typed, client: composerClient) {
                externalContextPending = false
                return true
            }
            // 2026-11-04 (오너 신고 — CLI 숫자 선택이 안 먹었다): 붙잡지 않은 숫자는 경계로 앱에 바로 보내고,
            // 다음 단어의 수량·영숫자 판정(10kg·3d)을 위해 보낸 숫자열만 기억한다.
            let run = composer.digitRunAfterSending(typed)
            lastDigitTime = event.timestamp
            let lengths = commitActiveBoundary(typed, client: client)
            composer.setSentDigits(run, landed: false)   // 2026-12-30 (#285): 글자로 들어갔는지는 다음 키의 커서 자리로 안다
            anchorCaret(afterBoundary: String(typed), lengths: lengths, client: client, generation: eventSession, overSelection: true)
            return false
        }

        // 2026-11-12 (#224, 리뷰 input-core-F-11): 여기 있던 `handleQuantityPoint`는 2026-11-04 뒤로 참이 될 수 없어 지웠다(조합기 주석 참고).
        if event.characters == "." {
            let run = composer.pointRunAfterSending()     // 2026-11-04: 1.5kg — 보낸 숫자 뒤 소수점 하나
            let lengths = commitActiveBoundary(".", client: client)
            composer.setSentDigits(run)
            anchorCaret(afterBoundary: ".", lengths: lengths, client: client, generation: eventSession)
            return false
        }

        // Active boundary: the user typed a non-jamo key (space, punctuation,
        // digit, Enter...) — the only path where English auto-conversion may
        // fire. Re-read the toggle so Settings changes apply immediately.
        let lengths = commitActiveBoundary(event.characters?.first, client: client)
        anchorCaret(afterBoundary: event.characters, lengths: lengths, client: client, generation: eventSession)
        return false
    }

    /// 2026-11-12 (#224, 리뷰 input-core-F-3): 경계 글자를 앱에 넘기기 직전 커서를 한 번 읽어 다음 키 때 있어야 할 자리를 적는다.
    /// 커서 자리에 기대는 기억이 남을 때만 읽는다(평범한 한글 낱말 사이에서는 읽지 않는다). 위치만 읽고 글자는 읽지 않는다.
    /// `overSelection`: 고른 글자 위에 친 경계도 적는다 — 그 글자가 자리를 대신하므로 시작 자리에서 잰다(숫자가 들어갔는지 볼 때만 쓴다).
    private func anchorCaret(afterBoundary boundary: String?, lengths: (displayed: Int, committed: String),
                             client: IMKTextInput, generation: UInt, overSelection: Bool = false) {
        guard generation == sessionGeneration, composer.hasCaretDependentState,
              let boundary, !boundary.isEmpty else { return }
        let selection = tracedSelection(client)
        guard generation == sessionGeneration, selection.location != NSNotFound, selection.length == 0 || overSelection else { return }
        let (fresh, overflow) = selection.location.addingReportingOverflow((boundary as NSString).length)
        guard !overflow else { return }
        // 확정 직후에도 넣기 전 커서(조합 끝)를 주는 호스트라면 실제 자리는 확정 글자와 보이던 글자의 길이 차이만큼 다르다.
        let stale = fresh &+ ((lengths.committed as NSString).length - lengths.displayed)
        caretAnchor = CaretAnchor(observed: selection.location, expected: stale == fresh ? [fresh] : [fresh, stale],
                                  sent: lengths.committed + boundary, holdsWord: !lengths.committed.isEmpty)
    }

    /// 커서 앞의 낱말을 바꾼다. 2026-12-30 (#334): 낱말 뒤에 있던 경계(`trailing`, 읽은 그대로)까지 한 번에 바꾼다. 사파리는 바꾼 글자 끝에 커서를
    /// 두어, 낱말만 바꾸면 커서가 스페이스 앞에 남는다 — 이어 친 낱말이 앞말에 붙고 스페이스가 뒤로 밀렸다(`메ㅔㅣㄷ책 `).
    /// 경계는 같은 줄의 빈칸과 닫는 기호뿐이다(`KoreanComposer.isSkippableTrailing`). 줄바꿈은 들어오지 않는다.
    private func replaceWord(at start: Int, length: Int, with text: String, trailing: String, client: IMKTextInput) {
        tracedInsert(client, text: (text + trailing) as NSString,
                     replacementRange: NSRange(location: start, length: length + (trailing as NSString).length))
    }

    /// 2026-11-12 (#224, 리뷰 input-core-F-6): 단축키로 낱말을 바꾼 뒤의 커서 자리. 범위 교체 뒤 커서를 교체 끝에 두는 호스트와
    /// 원래 뒤 경계 뒤에 두는 호스트(NSTextView)를 모두 받는다 — 연속 되돌리기에서도 붙여 친 낱말을 찾게.
    private func anchorCaretAfterReplacement(start: Int, text: String, trailing: String, previous: Int) {
        guard composer.hasCaretDependentState else { return }
        caretAnchor = Self.replacementAnchor(start: start, text: text, trailing: trailing, previous: previous)
    }

    private static func replacementAnchor(start: Int, text: String, trailing: String, previous: Int) -> CaretAnchor {
        let end = start &+ (text as NSString).length
        return CaretAnchor(observed: previous, expected: trailing.isEmpty ? [end] : [end, end &+ (trailing as NSString).length],
                           sent: text + trailing, holdsWord: true)
    }

    /// 커서가 적어 둔 자리 그대로인가. 옮겨진 것이 확실할 때만 거짓이다 — 위치를 모르거나, 커서를 제대로 준 적이 없는 앱에서 커서 앞의 글자로도
    /// 알 수 없으면 참(지금처럼 기억을 쓴다). 2026-12-31 (#304): Terminal.app은 확정한 직후에 아직 넣기 전의 커서를 주어 적어 둔 자리가 틀린다. 숫자를
    /// 한 번 쳐서 커서를 믿게 된 뒤에는 낱말마다 '옮겨짐'이 되어 점 뒤의 확장자(`파일.xml`)를 못 알아봤다. 그래서 글자가 그대로 있으면 옮겨진 것이 아니다.
    /// 방금 앱에 보낸 숫자가 커서 앞에 있는 것이 확인되면 글자로 들어간 것으로 적는다.
    /// 2026-12-31 (#353): 그사이 마우스 단추를 눌렀으면 알 수 없을 때 옮겨진 것으로 본다. `보내기` 단추로 글을 보내면 칸이 비어 커서가 맨 앞인데,
    /// 키만 받는 숨은 칸도 늘 그래서 새 글의 첫 낱말이 보낸 글의 앞말을 썼다(`apple `을 보내고 친 `내`가 `so`).
    private func caretStayed(_ selection: NSRange, at anchor: CaretAnchor, client: IMKTextInput) -> Bool {
        if selection.location != NSNotFound, anchor.expected.contains(selection.location) {
            caretTrustedSession = sessionGeneration
            composer.confirmSentDigits()
            return true
        }
        if sentDigitsPrecede(selection, client: client) {
            composer.confirmSentDigits()
            return true
        }
        guard Self.caretMoved(selection, from: anchor) else { return true }
        return sentTextPrecedes(anchor, selection, client: client) ?? (!anchor.mousePressed && caretTrustedSession != sessionGeneration)
    }

    /// 2026-12-31 (#346): 방금 넣은 글자(`sent`)가 커서 바로 앞에 그대로 있는가. 커서가 적어 둔 자리에 없을 때만, 넣은 글자의 길이만큼 읽는다.
    /// 새 문서의 첫 영어 낱말 뒤에 다른 줄을 누르고 치면 앞말을 그대로 써서 `내`가 `so`가 됐다(텍스트 편집기, 가상 Mac).
    /// 모르면 nil이다 — 못 읽거나, 커서가 맨 앞이거나(숨은 입력칸으로 키만 받는 편집기), 숨은 칸이 보이지 않는 글자를 들고 있거나, 같은 글자가
    /// 있어도 낱말이 아닐 때(`holdsWord`).
    private func sentTextPrecedes(_ anchor: CaretAnchor, _ selection: NSRange, client: IMKTextInput) -> Bool? {
        let sent = anchor.sent as NSString
        guard sent.length > 0, selection.location > 0 else { return nil }
        let length = min(sent.length, selection.location)
        guard let before = tracedSubstring(client, from: NSRange(location: selection.location - length, length: length))?.string,
              (before as NSString).length == length,
              !before.unicodeScalars.contains(where: { [.format, .control].contains($0.properties.generalCategory) && !$0.properties.isWhitespace })
        else { return nil }
        // 웹의 꾸미는 칸은 끝의 스페이스를 U+00A0으로 바꿔 넣는다.
        guard before.replacingOccurrences(of: "\u{a0}", with: " ") == sent.substring(from: sent.length - length) else { return false }
        return anchor.holdsWord ? true : nil
    }

    /// 2026-11-12 (#224, 리뷰 input-core-F-3): 커서가 적어 둔 자리에서 옮겨졌는가. 모르면 거짓(지금처럼 기억을 쓴다).
    /// 선택 범위가 적어 둔 자리에서 시작하면 왼쪽 글자는 그대로라 옮겨지지 않은 것으로 본다.
    private static func caretMoved(_ selection: NSRange, from anchor: CaretAnchor) -> Bool {
        guard selection.location != NSNotFound else { return false }
        if anchor.expected.contains(selection.location) { return false }
        if selection.length == 0, selection.location == anchor.observed { return false }
        return true
    }

    /// 2026-12-30 (#328): 방금 앱에 보낸 숫자가 커서 바로 앞에 그대로 있는가. 커서가 적어 둔 자리에 없을 때만 읽는다. 크롬은 페이지가 칸을 비운 뒤
    /// 첫 글자를 칠 때 비우기 전 커서를 주어, 다음 키에서 커서가 옮겨졌거나 숫자가 들어가지 않은 것(메뉴에서 고른 숫자)으로 읽힌다
    /// (`안녕 `을 보낸 뒤 `3d` → `3ㅇ`). 숫자가 커서 앞에 있으면 둘 다 아니다.
    private func sentDigitsPrecede(_ selection: NSRange, client: IMKTextInput) -> Bool {
        guard let digits = composer.openDigitRun, selection.length == 0 else { return false }
        let length = (digits as NSString).length
        guard selection.location != NSNotFound, selection.location >= length else { return false }
        return tracedSubstring(client, from: NSRange(location: selection.location - length, length: length))?.string == digits
    }

    // MARK: - 다음 글자의 Shift를 먼저 누른 스페이스 (2026-12-30 #285)

    /// 변환 단축키로 무언가를 했으면(키를 먹었으면) 그 자리에서 한 번 부른다. 되돌릴 기록은 Shift+Space일 때만 남긴다.
    private func noteShiftSpace(_ change: ShiftSpaceReceipt.Change, openedByQuote: Bool = false,
                                previousReverts: RecentReverts? = nil) {
        shortcutPressUsed = true
        guard let start = shiftSpaceInProgress else { return }
        var change = change
        // 연달아 누른 것은 일부러 왕복한 것이고, 이미 띄어 쓴 낱말(`apple `) 뒤의 Shift+Space는 띄어쓰기일 리 없다.
        if start.repeated { change = .deliberate }
        if case .replacement(_, _, _, let trailing) = change, trailing.last?.isWhitespace == true { change = .deliberate }
        shiftSpaceReceipt = ShiftSpaceReceipt(change: change, time: start.time, generation: sessionGeneration, state: start.state,
            externalContextPending: start.contextPending, openedByQuote: openedByQuote, previousReverts: previousReverts)
    }

    /// 직전 Shift+Space가 이 글자를 치려고 먼저 누른 Shift와 겹친 띄어쓰기인가.
    private func startsWordAfterShiftSpace(_ event: NSEvent, mods: NSEvent.ModifierFlags, receipt: ShiftSpaceReceipt) -> Bool {
        guard receipt.generation == sessionGeneration, !event.isARepeat,
              RevertKey.isShiftedCharacterKey(keyCode: event.keyCode, modifierFlagsRaw: mods.rawValue, characters: event.characters),
              !mods.contains(.option),
              RevertKey.isWithinShiftRollover(since: receipt.time, now: event.timestamp),
              let typed = event.characters?.first, RevertKey.startsNextWord(typed) else { return false }
        if case .deliberate = receipt.change { return false }
        return !(typed == "\"" && receipt.openedByQuote)
    }

    /// 단축키가 한 일을 되돌리고 스페이스를 넣는다. 되돌릴 자리의 글자와 커서가 우리가 바꾼 그대로일 때만 낱말을 되돌리고,
    /// 확인되지 않으면(커서 이동·교체 거부·읽기 불가) 낱말은 두고 스페이스만 넣는다 — 친 스페이스가 사라지지는 않게.
    private func undoShiftSpace(_ receipt: ShiftSpaceReceipt, client: IMKTextInput, generation: UInt, inputSequence eventSequence: UInt) {
        func isCurrent() -> Bool { generation == sessionGeneration && eventSequence == inputSequence }
        func insertSpace() {
            guard isCurrent() else { return }
            tracedInsert(client, text: " " as NSString, replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        /// 커서가 허용한 자리에 있고 `start`부터의 글자가 `text`인가.
        func surfaceIs(_ text: String, at start: Int, caret: [Int]) -> Bool {
            let selection = tracedSelection(client)
            guard isCurrent(), selection.length == 0, caret.contains(selection.location) else { return false }
            let read = tracedSubstring(client, from: NSRange(location: start, length: (text as NSString).length))?.string
            return isCurrent() && read == text
        }
        func rewind() {
            composer.restore(receipt.state)
            externalContextPending = receipt.externalContextPending
            deferredPairToggle = nil
            let defaults = UserDefaults.standard
            receipt.previousReverts?.save(to: defaults)
        }

        switch receipt.change {
        case .deliberate:
            return
        case .swallowed:
            rewind()
            commitActiveBoundary(" ", client: client)
            insertSpace()
        case .preview:
            rewind()
            commitActiveBoundary(" ", client: client)
            insertSpace()
        case .composition(let start, let inserted):
            let length = (inserted as NSString).length
            if surfaceIs(inserted, at: start, caret: [start + length]) {
                rewind()
                commitActiveBoundary(" ", client: client, into: ClosureComposerClient { text in
                    self.tracedInsert(client, text: text as NSString, replacementRange: NSRange(location: start, length: length))
                })
            } else if isCurrent() {
                commitActiveBoundary(" ", client: client)
            }
            insertSpace()
        case .replacement(let start, let old, let new, let trailing):
            let end = start + (new as NSString).length, trailingLength = (trailing as NSString).length
            if surfaceIs(new + trailing, at: start, caret: trailing.isEmpty ? [end] : [end, end + trailingLength]) {
                rewind()
                commitActiveBoundary(" ", client: client)
                guard isCurrent() else { return }
                // 뒤 경계까지 한 번에 바꾼다. 교체 뒤 커서를 낱말 끝에 두는 앱에서도 스페이스가 제자리(경계 뒤)에 들어간다.
                tracedInsert(client, text: (old + trailing + " ") as NSString,
                             replacementRange: NSRange(location: start, length: end - start + trailingLength))
                return
            }
            guard isCurrent() else { return }
            // 교체를 거부한 앱이면 화면은 바꾸기 전 그대로다 — 상태만 맞춘다.
            if surfaceIs(old + trailing, at: start, caret: [start + ((old + trailing) as NSString).length]) { rewind() }
            guard isCurrent() else { return }
            commitActiveBoundary(" ", client: client)
            insertSpace()
        }
    }

    /// 2026-11-12 (#224, 리뷰 security-overlap-C-3): 호스트의 커서·글자를 읽거나 범위를 바꾸기 **직전**마다 보안 입력을 다시 본다.
    /// 키 처리 첫머리 검사 뒤 왕복 사이에 켜질 수 있다(다른 앱의 비밀번호 칸이 포커스를 얻는 등). 켜져 있으면 읽지도 바꾸지도 않고
    /// 세션 경계처럼 이번 작업을 끝낸다 — 세대 번호를 올려 각 경로의 기존 `eventSession == sessionGeneration` 확인이 그 자리에서 멈춘다.
    /// 조합 중이던 글자는 여기서 넣지 않는다. 다음 키의 첫머리 검사가 보이던 그대로 확정하고 키를 넘긴다(지금과 같은 방어선).
    private func stopIfSecureInput() -> Bool {
        guard isSecureInputActive() else { return false }
        sessionGeneration &+= 1
        deferredManualToggle = nil
        deferredPairToggle = nil
        shiftSpaceReceipt = nil
        shiftSpaceInProgress = nil
        mayContinueHangul = false
        caretAnchor = nil
        slashEnglish.reset()
        externalContextPending = false
        composer.resetEnglishContext()
        return true
    }

    /// 2026-12-30 (#319): 앱이 준 자리는 믿지 않는다. 문서에 있을 수 없는 값(음수, 더하면 넘치는 값)은 '모름'(NSNotFound)으로 바꿔 지금 있는 갈래를 따른다.
    fileprivate static func plausible(_ range: NSRange) -> NSRange {
        guard range.location != NSNotFound else { return range }
        let limit = 0...(Int.max / 4)
        return limit.contains(range.location) && limit.contains(range.length) ? range : NSRange(location: NSNotFound, length: 0)
    }

    private func tracedSelection(_ client: IMKTextInput) -> NSRange {
        if stopIfSecureInput() { return NSRange(location: NSNotFound, length: 0) }
        return Self.plausible(roundTripTrace.call(.selection, composer: composer) { client.selectedRange() })
    }

    private func tracedMarkedRange(_ client: IMKTextInput) -> NSRange {
        if stopIfSecureInput() { return NSRange(location: NSNotFound, length: 0) }
        return Self.plausible(roundTripTrace.call(.markedRange, composer: composer) { client.markedRange() })
    }

    private func tracedSubstring(_ client: IMKTextInput, stage: RoundTripTrace.Stage = .substring,
                                 from range: NSRange) -> NSAttributedString? {
        if stopIfSecureInput() { return nil }
        return roundTripTrace.call(stage, composer: composer) { client.attributedSubstring(from: range) }
    }

    /// 2026-12-30 (#290): 커서의 화면 위치. 후보 창을 띄우는 입력기들이 쓰는 것과 같은 조회다. 모르면 nil.
    private func tracedCaret(_ client: IMKTextInput, at selection: NSRange) -> NSRect? {
        if stopIfSecureInput() { return nil }
        guard selection.location != NSNotFound, selection.location >= 0 else { return nil }
        return roundTripTrace.call(.caret, composer: composer) {
            var rect = NSRect.zero
            _ = client.attributes(forCharacterIndex: selection.location, lineHeightRectangle: &rect)
            return rect == .zero ? nil : rect
        }
    }

    private func tracedInsert(_ client: IMKTextInput, text: Any, replacementRange: NSRange) {
        if stopIfSecureInput() { return }
        roundTripTrace.call(.replacement, composer: composer) {
            client.insertText(text, replacementRange: replacementRange)
        }
    }

    private func guardedComposerClient(_ client: IMKTextInput, generation: UInt) -> IMKComposerClient {
        IMKComposerClient(client: client, trace: roundTripTrace, composer: composer,
                          isCurrentSession: { self.sessionGeneration == generation })
    }

    /// #87 · 2026-10-12: 일반 활성 경계와 slash 시작이 같은 설정·사전 정책을 사용한다.
    /// 2026-11-12 (#224): 확정 전 보이던 조합 길이(UTF-16)와 실제로 넣은 글자를 돌려준다 — 커서 자리 후보 계산용.
    /// 2026-12-30 (#315): 길이 대신 글자를 돌려준다 — `/`가 무엇 뒤에 붙었는지도 이 값으로 안다.
    @discardableResult
    private func commitActiveBoundary(_ character: Character?, client: IMKTextInput,
                                      into target: ComposerClient? = nil) -> (displayed: Int, committed: String) {
        if composer.hasPendingComposition { externalContextPending = false }
        refreshAutomaticSettings(client: client)
        let displayed = composer.displayedCompositionLength
        let committed = composer.commit(to: target ?? IMKComposerClient(client: client, trace: roundTripTrace, composer: composer),
                                        convertEnglish: true, before: character)
        // 영어 문맥은 Space/쉼표만 이어간다. 실제 출력 문자 기준이다.
        composer.completeBoundary(character)
        return (displayed, committed)
    }

    /// #14: 활성화 콜백/일반 타이핑마다 읽지 않고 새 조합의 첫 문자 직전에 한 번만 읽는다.
    private func prepareExternalEnglishContext(client: IMKTextInput) {
        guard externalContextPending, !composer.hasPendingComposition else { return }
        externalContextPending = false
        refreshAutomaticSettings(client: client)
        guard composer.autoEnglishEnabled, composer.lastEnglishWord == nil,
              composer.lastConversion == nil else { return }
        let previous = ExternalEnglishContext.capture(
            from: IMKComposerClient(client: client, trace: roundTripTrace, composer: composer),
            enabled: InputInferencePolicy.externalEnglishContextEnabled(in: .standard),
            secureInput: { self.isSecureInputActive() },
            isKnownEnglishWord: EnglishDetector.isExplicitEnglishContextWord)
        composer.beginExternalEnglishContext(previous?.word)
        externalContextCaret = previous?.caret
    }

    /// 2026-12-30 (#328): 크롬은 페이지가 칸을 비운 뒤(채팅의 보내기) 다음 글자가 들어갈 때까지 비우기 전의 글자와 커서로 답한다. 그래서 이미 보낸
    /// `get rid of `를 앞말로 읽고 `야노`를 `dish`로 바꿨다. 조합을 시작하면 한두 키 뒤에 진짜 커서가 온다(가상 Mac 실측).
    /// 앞말을 들고 있는 동안 키마다 커서가 `읽은 자리 + 조합 길이`인지 보고, 아니면 앞말을 버린다. 위치만 보고 글자는 읽지 않는다.
    /// 조합하는 동안 커서를 시작 자리로 주는 앱도 있으므로 읽은 자리 그대로인 것은 받아들인다. 위치를 모르면 지금처럼 앞말을 쓴다.
    private func dropStaleExternalContext(client: IMKTextInput, generation: UInt) {
        guard let caret = externalContextCaret else { return }
        guard composer.hasPendingComposition else { externalContextCaret = nil; return }
        let selection = tracedSelection(client)
        guard generation == sessionGeneration, selection.location != NSNotFound,
              selection.location != caret, selection.location != caret &+ composer.displayedCompositionLength else { return }
        composer.clearExternalEnglishContext()
        externalContextCaret = nil
    }

    /// 2026-12-30 (#285): 커서 바로 앞이 한글 음절인가. Backspace 바로 다음에 새 단어를 시작할 때만, 커서 앞 한 글자만 읽는다.
    /// 자동 변환이 꺼져 있거나 읽지 못하면 거짓이다(지금까지의 동작).
    private func caretFollowsHangul(client: IMKTextInput, generation: UInt) -> Bool {
        guard composer.autoEnglishEnabled, !composer.hasPendingComposition, generation == sessionGeneration,
              let scalar = characterBeforeCaret(client: client, generation: generation, allowsSelection: false)?.unicodeScalars.last
        else { return false }
        return (0xAC00...0xD7A3).contains(scalar.value)
    }

    /// 커서 바로 앞 한 글자. 고른 글자가 있으면 그 앞 글자다. 입력칸 맨 앞이거나, 읽지 못하거나, 읽는 사이 세션이 바뀌면 nil이다.
    private func characterBeforeCaret(client: IMKTextInput, generation: UInt, allowsSelection: Bool = true) -> String? {
        let selection = tracedSelection(client)
        guard generation == sessionGeneration, selection.location != NSNotFound, selection.location > 0,
              allowsSelection || selection.length == 0 else { return nil }
        let left = tracedSubstring(client, from: NSRange(location: selection.location - 1, length: 1))?.string
        return generation == sessionGeneration && left?.isEmpty == false ? left : nil
    }

    private func refreshAutomaticSettings(client: IMKTextInput) {
        // secure input은 호출하는 handle 진입부에서 이미 걸러지므로 여기서는 항상 false.
        // 2026-09-21 (#54): 앱별 끄기 — 목록(haneul.disabledAppBundleIDs)에 이 클라이언트의
        // bundle ID가 있으면 이번 경계에선 변환하지 않는다. 판정은 순수함수
        // AutoConvertPolicy.allowed(테스트 있음). 클라이언트 왕복(bundleIdentifier)은
        // 목록이 비어 있지 않을 때만 — 비어 있으면 결과가 어차피 "허용"이다.
        // bundle ID를 못 얻으면(nil) 허용(기본 동작으로 복귀).
        let defaults = UserDefaults.standard
        let disabledAppIDs = PersonalDictionary.storedStrings(in: defaults, forKey: AutoConvertPolicy.disabledAppsKey)  // 2026-12-30 (#286, 리뷰 10): 형이 다른 값만 버린다.
        composer.autoEnglishEnabled = AutoConvertPolicy.allowed(
            globalEnabled: defaults.object(forKey: "haneul.autoEnglishEnabled") as? Bool ?? true,
            disabledIDs: disabledAppIDs,
            clientBundleID: disabledAppIDs.isEmpty ? nil : client.bundleIdentifier())
        // 개인 사전은 미리보기가 바뀔 수 있는 문자/삭제와 확정 경계에서 읽는다.
        // 주변 문맥을 읽거나 키 내용을 기록하지 않으며, OFF/금지를 다음 입력부터 반영한다.
        composer.personalDictionary = PersonalDictionary.load(from: .standard)
        composer.dictionaryCompoundEnabled = InputInferencePolicy.dictionaryCompoundEnabled(in: defaults)
        if !InputInferencePolicy.externalEnglishContextEnabled(in: defaults) {
            composer.clearExternalEnglishContext()
        }
    }

    /// 앞 키의 저장 쌍 교체가 거부로 읽혔을 때, 이번 키에서 그 자리를 다시 읽어 확정한다. 후보는 한 번만 쓰고 버린다.
    /// 옛 글자가 그대로면 진짜 거부(Terminal.app형)다 — 되돌린 적이 없으니 기록하지 않고 끊어 둔 영어 문맥을 되돌린다.
    /// 둘 다 아니면(읽기 실패·다른 글자) 어느 쪽인지 모르니 끊어 둔 채로 둔다(안전한 실패).
    private func settleDeferredPairToggle(client: IMKTextInput, generation: UInt, inputSequence eventSequence: UInt) {
        guard let candidate = deferredPairToggle else { return }
        deferredPairToggle = nil
        func isCurrent() -> Bool {
            generation == sessionGeneration && eventSequence == inputSequence
                && composer.lastConversion?.hangul == candidate.hangul
                && composer.lastConversion?.english == candidate.english
        }
        func surface(_ text: String) -> String? {
            tracedSubstring(client, stage: .readback,
                from: NSRange(location: candidate.start, length: (text as NSString).length))?.string
        }
        /// 2026-12-30 (#285): 그사이 다른 곳을 클릭했으면 이 낱말의 영어 문맥은 새 자리의 것이 아니다 — 버리고 새 자리의 문맥을 다시 본다.
        /// 단축키를 누를 때 커서 바로 앞에서 낱말을 찾았으니 커서 값은 믿을 수 있다. 커서를 모르면 지금까지처럼 문맥을 살린다.
        func dropContextIfCaretMoved() {
            let selection = tracedSelection(client)
            guard isCurrent(), Self.caretMoved(selection, from: candidate.caret) else { return }
            composer.resetEnglishContext()
            externalContextPending = true
        }
        let expected = candidate.toEnglish ? candidate.english : candidate.hangul
        let surfaceNow = surface(expected)
        guard isCurrent() else { return }
        if surfaceNow == expected {
            composer.applyToggle(toEnglish: candidate.toEnglish, hangul: candidate.hangul,
                                 english: candidate.english, origin: candidate.origin)
            externalContextPending = false
            roundTripTrace.record(.deferredConfirmed, composer: composer)
            if !candidate.toEnglish, composer.shouldRecordAutomaticRevert {
                recordRevert(hangul: candidate.hangul, english: candidate.english)
            }
            dropContextIfCaretMoved()
            return
        }
        guard !candidate.toEnglish else { return }   // 영어 방향은 끊은 적이 없어 되돌릴 것이 없다
        let oldSurface = surface(candidate.english)
        guard isCurrent(), oldSurface == candidate.english else { return }
        composer.restoreEnglishContext(candidate.previousEnglishWord)
        dropContextIfCaretMoved()
    }

    /// Verify a previous replacement on the next explicit shortcut, never on a timer.
    /// Both cursor positions (at replacement end / after the old trailing boundary)
    /// are accepted only when the same anchored result and word boundaries match.
    private func confirmDeferredManualToggle(client: IMKTextInput, generation: UInt) -> Bool {
        guard let candidate = deferredManualToggle else { return true }
        func isCurrent() -> Bool {
            generation == sessionGeneration && deferredManualToggle?.identifier == candidate.identifier
        }
        func discard() -> Bool {
            if isCurrent() { deferredManualToggle = nil }
            return false
        }
        guard candidate.generation == generation, !composer.hasPendingComposition,
              composer.lastConversion == nil else { return discard() }
        let selection = tracedSelection(client)
        guard isCurrent() else { return false }
        guard selection.location != NSNotFound else { return false }
        guard selection.length == 0 else { return discard() }
        let expected = candidate.toEnglish ? candidate.english : candidate.hangul
        let opposite = candidate.toEnglish ? candidate.hangul : candidate.english
        let expectedEnd = candidate.start + (expected as NSString).length
        let previousEnd = candidate.start + (opposite as NSString).length
        let trailingLength = (candidate.trailing as NSString).length
        guard selection.location == expectedEnd || selection.location == expectedEnd + trailingLength else {
            // The caret can be stale along with the text snapshot. Never retry a
            // replacement against it. A clearly different position ends the candidate.
            if selection.location == previousEnd || selection.location == previousEnd + trailingLength { return false }
            return discard()
        }
        let marked = tracedMarkedRange(client)
        guard isCurrent() else { return false }
        guard marked.location == NSNotFound || marked.length == 0 else { return discard() }
        // 2026-11-07 (#173, 리뷰 F-15): 뒤 경계가 4글자를 넘으면 단어가 창 밖으로 나가 후보를 버리고 자판 역변환으로 샜다.
        let span = max((candidate.english as NSString).length, (candidate.hangul as NSString).length)
            + trailingLength + 4
        let readStart = max(0, selection.location - span)
        let length = selection.location - readStart
        let before = tracedSubstring(client, from: NSRange(location: readStart, length: length))?.string
        guard isCurrent() else { return false }
        guard let before, (before as NSString).length == length else { return false }
        guard let result = KoreanComposer.resolveToggle(before: before,
                  english: candidate.english, hangul: candidate.hangul, atDocStart: readStart == 0),
              selection.location - result.offsetFromEnd == candidate.start else { return discard() }
        // A genuine rejection or a still-stale original is not a confirmed result.
        guard result.text == opposite, result.replaceLen == (expected as NSString).length else { return false }
        if trailingLength > 0 {
            let trailing = tracedSubstring(client, from: NSRange(location: expectedEnd, length: trailingLength))?.string
            guard isCurrent() else { return false }
            guard let trailing, (trailing as NSString).length == trailingLength else { return false }
            guard trailing == candidate.trailing else { return discard() }
        } else {
            let right = tracedSubstring(client, from: NSRange(location: expectedEnd, length: 1))?.string
            guard isCurrent() else { return false }
            guard PhoneticDictionary.isBoundary(right) else { return discard() }
        }
        guard !isSecureInputActive() else { return discard() }
        deferredManualToggle = nil
        composer.applyToggle(toEnglish: candidate.toEnglish, hangul: candidate.hangul,
                             english: candidate.english, origin: candidate.origin)
        roundTripTrace.record(.deferredConfirmed, composer: composer)
        return true
    }

    /// 커서가 조합 끝에 있는가. 2026-12-30 (#328): 크롬은 페이지가 칸을 비운 뒤(채팅의 보내기) 시작한 조합의 범위를 비우기 전 자리로 준다.
    /// 길이와 커서는 맞으므로, 커서가 조합 길이와 같으면 입력칸 맨 앞에서 시작한 조합으로 본다.
    private static func caretEndsComposition(_ selection: NSRange, marked: NSRange) -> Bool {
        selection.length == 0 && (selection.location == NSMaxRange(marked) || selection.location == marked.length)
    }

    /// 조합 중 등록 단어는 확정된 문서를 재작성하지 않고 marked text로 한 번에 바꾼다.
    /// 우리 조합이 앱에 그대로 있고(길이와 커서) 양옆에 글자가 붙어 있지 않을 때만 실행하여 다른 단어의 일부를 바꾸지 않는다.
    private func handlePendingPhonetic(client: IMKTextInput, generation: UInt) -> Bool {
        guard let conversion = composer.pendingPhoneticConversion() else { return false }
        let marked = tracedMarkedRange(client)
        guard generation == sessionGeneration else { return true }
        let selection = tracedSelection(client)
        guard generation == sessionGeneration else { return true }
        guard marked.location != NSNotFound else {
            roundTripTrace.record(.pendingMarkedUnavailable, composer: composer); return false
        }
        guard marked.length == (conversion.hangul as NSString).length else {
            roundTripTrace.record(.pendingMarkedLengthMismatch, composer: composer); return false
        }
        guard selection.length == 0 else {
            roundTripTrace.record(.pendingSelectionNonCaret, composer: composer); return false
        }
        guard Self.caretEndsComposition(selection, marked: marked) else {
            roundTripTrace.record(.pendingSelectionNotAtEnd, composer: composer); return false
        }
        let start = selection.location - marked.length
        var openedByQuote = false
        // 조합 범위와 커서가 어긋나면 앱이 아는 글자도 비우기 전의 것이다. 조합은 입력칸 맨 앞에서 시작했으니 옆에 붙은 글자도 없다.
        if start == marked.location {
            let shown = tracedSubstring(client, from: marked)?.string
            guard generation == sessionGeneration else { return true }
            if start > 0 {
                let left = tracedSubstring(client, from: NSRange(location: start - 1, length: 1))?.string
                guard generation == sessionGeneration else { return true }
                guard let left, PhoneticDictionary.isBoundary(left) else { return false }
                openedByQuote = left == "\""
            }
            // 2026-12-30 (#328): 크롬은 조합하는 동안 '조합하기 전의 글자'로 답한다(가상 Mac 실측). 조합 자리를 물으면 조합 글자가 아니라
            // 그 오른쪽에 있던 글자가 오고, 글 끝이면 아무것도 오지 않는다. 예전에는 조합 글자가 아니면 포기해 크롬에서 단축키가 듣지 않았다.
            // (오른쪽에 붙은 글자가 조합한 낱말과 똑같으면 가리지 못하고 바꾼다.)
            var right = shown
            if shown == conversion.hangul {
                right = tracedSubstring(client, from: NSRange(location: NSMaxRange(marked), length: 1))?.string
                guard generation == sessionGeneration else { return true }
            }
            guard PhoneticDictionary.isBoundary(right) else { return false }
        }
        // 2026-11-12 (#224, 리뷰 security-overlap-C-3): 조합 범위를 바꾸기 직전에도 다시 본다(이 쓰기는 traced 도우미를 거치지 않는다).
        if stopIfSecureInput() { return true }
        let converted = composer.commitPhonetic(to: guardedComposerClient(client, generation: generation),
                                                isCurrentSession: { self.sessionGeneration == generation })
        if converted, generation == sessionGeneration {
            noteShiftSpace(.composition(start: start, inserted: conversion.english), openedByQuote: openedByQuote)
        }
        return converted
    }

    /// 커서 앞 확정 단어: 등록 발음 우선, 미등록이면 기존 자판 배열 토글.
    /// 읽기 길이·선택·교체 거부 방어선은 기존 수동 토글과 동일하다.
    /// 2026-11-10 오너(#216): 자판 배열 토글은 늘 켜져 있다(설정 토글 삭제 — `RevertKey` 주석).
    private func handleManualToggle(client: IMKTextInput, phoneticEnabled: Bool,
                                    generation: UInt, inputSequence eventSequence: UInt) -> Bool {
        let sel = tracedSelection(client)
        guard generation == sessionGeneration else { return true }
        // (L3) 드래그 선택 중(length>0)이거나 커서 위치를 모르면 손대지 않음 — 자동 경로와 동일.
        guard sel.location != NSNotFound, sel.length == 0 else { return false }
        let readStart = max(0, sel.location - ManualToggle.readSpan)
        let reqLen = sel.location - readStart
        let attr = tracedSubstring(client, from: NSRange(location: readStart, length: reqLen))
        guard generation == sessionGeneration else { return true }
        #if DEBUG
        log.log("mt진단A: selLoc=\(sel.location, privacy: .public) reqLen=\(reqLen, privacy: .public) read=\(attr != nil, privacy: .public)")
        #endif
        // (T1) 커서 앞을 읽어줄 수 없는 클라이언트(Ghostty 등 터미널)에서는 원리적으로 불가능 —
        // 아무것도 하지 않고 키만 소비한다(#30). 아래로 흘려보내면 되돌리기를 요청한 자리에
        // 엉뚱한 스페이스만 끼어든다.
        guard let attr else {
            guard sel.location == 0 else { noteShiftSpace(.swallowed); return true }
            // 2026-11-07 (#173, 리뷰 F-5): NSTextView는 길이 0 읽기에 nil을 줘서(실측) 문서 맨 앞을 미지원 호스트로 오판하고
            // 키를 삼켰다. 오른쪽 글자가 읽히면 읽기 지원 호스트다 → 스페이스를 넘긴다. 빈 칸은 Ghostty형(늘 0, 읽기 nil)과
            // 구분되지 않아 #30 약속대로 키를 소비한다 — 빈 NSTextView 칸의 삼킴은 오너 판단 대기.
            let right = tracedSubstring(client, from: NSRange(location: 0, length: 1))
            guard generation == sessionGeneration else { return true }
            if right == nil { noteShiftSpace(.swallowed) }
            return right == nil
        }
        // 커서가 문서 맨 앞 = 앞에 단어가 없는 **정상 상태**다. 자동 경로의 `toggleUnsupported`는
        // 이걸 "거짓 보고"로 보고 키를 먹는데(변환 직후라면 앞에 글자가 반드시 있으므로),
        // 수동 경로에선 뜻이 다르다 — 빈 필드에서 스페이스가 사라지지 않게 흘려보낸다.
        guard sel.location > 0 else { return false }
        let before = attr.string as NSString
        // (H1) 요청 길이와 다르게 잘라 주는 클라이언트(Chromium/Electron 등)는 좌표가 어긋나
        // 인접 글자를 덮어쓴다 — 안전하게 포기한다.
        guard before.length == reqLen,
              let target = KoreanComposer.wordBeforeCursor(
                  before: before as String, atDocStart: readStart == 0) else { return false }
        let right = target.trailing == 0
            ? tracedSubstring(client, from: NSRange(location: sel.location, length: 1))?.string : nil
        guard generation == sessionGeneration else { return true }
        guard let result = ManualToggle.resolve(word: target.word,
            phoneticEnabled: phoneticEnabled && PhoneticDictionary.isBoundary(right),
            keyboardEnabled: true) else { return false }
        // 2026-12-30 (#285): 방금 한글로 확정된 낱말이면 거꾸로 푼 키가 아니라 실제로 친 키열을 쓴다(대문자를 지킨다).
        let typed = result.toEnglish && result.origin == .keyboard ? composer.typedKeys(for: target.word) : nil
        let toggled = typed ?? result.text
        let wordLength = (target.word as NSString).length
        let start = sel.location - wordLength - target.trailing
        guard start >= 0 else { return false }
        let trailing = before.substring(from: before.length - target.trailing)
        replaceWord(at: start, length: wordLength, with: toggled, trailing: trailing, client: client)
        guard generation == sessionGeneration else { return true }
        // (T2) Terminal.app 등은 범위 교체를 조용히 무시한다 — 그 자리에 옛 글자가 그대로면
        // 거부로 판정하고, 화면·내부 상태를 손대지 않은 채 키만 소비한다(#30).
        let rejected = KoreanComposer.toggleWasRejected(
            textAtReplacement: tracedSubstring(client, stage: .readback,
                from: NSRange(location: start, length: wordLength))?.string,
            previousText: target.word)
        guard generation == sessionGeneration else { return true }
        #if DEBUG
        log.log("mt진단B: rejected=\(rejected, privacy: .public)")
        #endif
        // A nested key can invalidate this operation without changing sessions.
        // Do not overwrite that key's newer candidate or confirmed conversion.
        guard eventSequence == inputSequence else { return true }
        let wordStart = before.length - target.trailing - wordLength
        noteShiftSpace(.replacement(start: start, old: target.word, new: toggled, trailing: trailing),
                       openedByQuote: wordStart > 0 && before.character(at: wordStart - 1) == 0x22)
        if rejected {
            deferredManualToggle = DeferredManualToggle(generation: generation, start: start,
                trailing: trailing,
                hangul: result.toEnglish ? target.word : toggled,
                english: result.toEnglish ? toggled : target.word,
                toEnglish: result.toEnglish, origin: result.origin)
            roundTripTrace.record(.deferredStored, composer: composer)
            return true
        }
        // 한 번 더 누르면 되돌아오게 `lastConversion`을 세운다 — 그러면 **기존** 되돌리기 경로가
        // 그대로 매칭해 역토글한다(수동 경로를 두 번 타지 않고, 좌표 로직도 하나만 쓴다).
        //
        // `applyToggle`은 영어 문맥(`lastEnglishWord`)까지 함께 옮기는데, 그 부작용이 여기서도
        // 맞다(코드 확인 후 결정): 화면 끝이 실제로 영어 단어가 됐으면 다음 단어는 영어 문맥으로
        // 판정돼야 하고(M-01과 같은 이유 — 화면과 내부 상태가 어긋나면 다음 단어가 잘못 변환된다),
        // 한글로 바꿨으면 문맥은 끊겨야 한다. 숫자 이름은 영어로 돌려도 문맥을 시작하지 않는다(#5).
        let toEnglish = result.toEnglish
        composer.applyToggle(toEnglish: toEnglish,
                             hangul: toEnglish ? target.word : toggled,
                             english: toEnglish ? toggled : target.word, origin: result.origin)
        anchorCaretAfterReplacement(start: start, text: toggled, trailing: trailing, previous: sel.location)
        // 수동 경로는 #53 `recordRevert`를 **부르지 않는다**. "최근 되돌린 변환"은 자동변환이
        // 틀렸다는 신호를 모으는 목록인데, 여기서 바꾼 단어는 애초에 자동변환된 적이 없다 —
        // 넣으면 일어나지도 않은 오변환에 "금지" 버튼을 달게 된다.
        return true
    }

    /// 2026-09-21 (#53): 되돌린 변환을 "최근 되돌린 변환" 목록에 남긴다 — (한글 표기, 영어)
    /// 쌍만. 키스트로크·앞뒤 문맥·앱 이름·시각은 담지 않고, 로그에도 남기지 않는다(키로거
    /// 금지). secure input은 `handle` 진입부에서 이미 걸러져 여기까지 오지 않는다.
    /// 이 키는 IME만 쓴다(설정 앱은 읽기+삭제) — 형식·상한은 `RecentReverts`가 정본.
    private func recordRevert(hangul: String, english: String) {
        let defaults = UserDefaults.standard
        RecentReverts.load(from: defaults)
            .recording(hangul: hangul, english: english)
            .save(to: defaults)
    }
}
