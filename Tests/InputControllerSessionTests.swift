import AppKit
import Carbon
import InputMethodKit

// 2026-10-20: regression coverage for real controller method bodies with a fake IMK host.
// This process neither opens windows nor sends system keyboard events.
// All text below is synthetic test data. No text contents are written to logs.
final class OrphanWatcher { static let shared = OrphanWatcher(); func checkIfDue() {} }
final class MemoryDefaults: UserDefaults, @unchecked Sendable {
    var values: [String: Any] = [:]
    init() { super.init(suiteName: "local.synthetic.haneul-r12.\(UUID().uuidString)")! }
    override func object(forKey key: String) -> Any? { values[key] }
    override func string(forKey key: String) -> String? { values[key] as? String }
    override func stringArray(forKey key: String) -> [String]? { values[key] as? [String] }
    override func array(forKey key: String) -> [Any]? { values[key] as? [Any] }
    override func set(_ value: Any?, forKey key: String) { values[key] = value }
    /// 2026-12-30 (#285): 되돌림 기록을 비울 때(`RecentReverts.save`)도 메모리 값에서 지운다.
    override func removeObject(forKey key: String) { values[key] = nil }
}
let probeDefaults = MemoryDefaults()

class ProbeClient: NSObject, IMKTextInput {
    /// 2026-11-07 (#173, 리뷰 F-14): 실제 NSTextView를 재서 나온 값으로도 전 시나리오를 돌린다(off-screen 실측) —
    /// 길이 0·문서 끝 읽기는 nil, 넘친 읽기는 잘라서 반환, 조합이 없을 때 markedRange {caret,0}, 범위 교체 뒤 캐럿 유지.
    /// 합성 호스트의 빈 문자열 응답이 F-5를 숨겼다. IMK 프록시를 거친 실기기 값은 별도 확인 대상이다.
    static var nsTextViewByDefault = false
    var nsTextView = ProbeClient.nsTextViewByDefault
    var readLengths: [Int] = []
    /// `idleMark`: 조합이 없을 때 주는 조합 범위(2026-12-30 #328 실측 — 텍스트 편집기·사파리·크롬). 아직 조합한 적이 없으면 길이까지 NSNotFound이고,
    /// 그 뒤로는 마지막 조합이 끝난 자리다. `clearIdleMark`를 켜면 늘 `{NSNotFound, 0}`을 준다.
    struct Field {
        var text = ""; var selection = NSRange(location: 0, length: 0); var marked = NSRange(location: NSNotFound, length: 0)
        var idleMark = NSRange(location: NSNotFound, length: NSNotFound)
    }
    var fields = [Field(), Field()]
    var active = 0
    var text: String { get { fields[active].text } set { fields[active].text = newValue } }
    var selection: NSRange { get { fields[active].selection } set { fields[active].selection = newValue } }
    var marked: NSRange { get { fields[active].marked } set { fields[active].marked = newValue } }
    var afterInsert: (() -> Void)?
    var afterMark: (() -> Void)?
    var beforeSelection: (() -> Void)?
    var beforeSubstring: (() -> Void)?
    var beforeMarkedRange: (() -> Void)?
    var rejectReplacement = false
    var unreadable = false
    var shortenRead = false
    var delayReplacementReadback = false
    var preserveTrailingCaret = false
    var reportMissingMarkedRange = false
    var reportMissingSelectionRange = false
    /// 2026-12-30 (#319): 문서에 있을 수 없는 커서·조합 자리를 알려 주는 앱. 글자는 정상으로 다룬다.
    var reportedSelection: NSRange?
    var reportedMarked: NSRange?
    /// 앱이 받은 요청 가운데 어떤 문서에도 있을 수 없는 자리의 수.
    var impossibleReads = 0
    var idleMark: NSRange { get { fields[active].idleMark } set { fields[active].idleMark = newValue } }
    var clearIdleMark = false
    /// 2026-11-04 (#87): 커서 위치를 늘 0으로 돌려주는 호스트(Ghostty형 터미널).
    var frozenSelection = false
    /// 2026-12-30 (#328): 글의 끝보다 뒤에서 시작하는 자리를 물은 것. 범위를 검사하지 않는 앱에서는 예외가 날 수 있다.
    var readsPastEnd: [NSRange] = []
    /// 2026-12-30 (#328): 조합하는 동안 커서를 이 값으로만 주는 앱.
    var fixedSelectionWhileComposing: NSRange?
    /// 2026-12-30 (#290): 커서의 화면 위치를 알려 주는 호스트. nil이면 지금까지처럼 모른다고 답한다(0 사각형).
    var caretRect: ((ProbeClient) -> NSRect)?
    var caretReads = 0
    /// 2026-12-30 (#285): 크로미움처럼 커서 앞뒤 이만큼만 들고 있어, 더 긴 요청에는 겹치는 부분만 잘라 준다.
    var readableAroundCaret: Int?
    /// 2026-11-12 (#224, 리뷰 input-core-F-3·F-5): 글자를 넣은 직후 같은 키 처리 안에서는 넣기 전 커서를 돌려주는 호스트(크로미움형 가정).
    /// 다음 키가 오면(사람이 다음 키를 누를 무렵) 새 값을 준다. 실제 앱이 이런지는 실기기 확인 대상이다.
    var lateSelectionAfterInsert = false
    var lateSelection: NSRange?
    /// 2026-11-12 (#224, 리뷰 input-core-F-9): 선택 범위 조회 횟수와 앱 번들 ID 조회 시점(보안 입력이 그 사이에 켜지는 시나리오용).
    var selectionReads = 0
    var onBundleIdentifier: (() -> Void)?
    var replacementReadSnapshot: String?
    func beginKeyEvent() { replacementReadSnapshot = nil; lateSelection = nil }
    func insertText(_ value: Any!, replacementRange: NSRange) {
        if rejectReplacement && replacementRange.location != NSNotFound { return }
        if lateSelectionAfterInsert && lateSelection == nil { lateSelection = selection }
        if delayReplacementReadback && replacementRange.location != NSNotFound { replacementReadSnapshot = text }
        let string = (value as? NSAttributedString)?.string ?? (value as? String ?? "")
        let range = replacementRange.location != NSNotFound ? replacementRange : (marked.location != NSNotFound ? marked : selection)
        precondition(range.location != NSNotFound && NSMaxRange(range) <= (text as NSString).length)
        let trailing = (preserveTrailingCaret || nsTextView) && replacementRange.location != NSNotFound
            ? max(0, selection.location - NSMaxRange(range)) : 0
        text = (text as NSString).replacingCharacters(in: range, with: string)
        selection = NSRange(location: range.location + (string as NSString).length + trailing, length: 0)
        if marked.location != NSNotFound { idleMark = NSRange(location: range.location + (string as NSString).length, length: 0) }
        marked = NSRange(location: NSNotFound, length: 0)
        afterInsert?()
    }
    func setMarkedText(_ value: Any!, selectionRange: NSRange, replacementRange: NSRange) {
        let string = (value as? NSAttributedString)?.string ?? (value as? String ?? "")
        let range = replacementRange.location != NSNotFound ? replacementRange : (marked.location != NSNotFound ? marked : selection)
        text = (text as NSString).replacingCharacters(in: range, with: string)
        selection = NSRange(location: range.location + selectionRange.location, length: selectionRange.length)
        marked = string.isEmpty ? NSRange(location: NSNotFound, length: 0) : NSRange(location: range.location, length: (string as NSString).length)
        if string.isEmpty { idleMark = NSRange(location: range.location, length: 0) }
        afterMark?()
    }
    func selectedRange() -> NSRange {
        selectionReads += 1
        beforeSelection?()
        if let reportedSelection { return reportedSelection }
        if frozenSelection { return NSRange(location: 0, length: 0) }
        if marked.location != NSNotFound, let fixedSelectionWhileComposing { return fixedSelectionWhileComposing }
        if let lateSelection { return lateSelection }
        return reportMissingSelectionRange ? NSRange(location: NSNotFound, length: 0) : selection
    }
    func markedRange() -> NSRange {
        beforeMarkedRange?()
        if let reportedMarked { return reportedMarked }
        if reportMissingMarkedRange { return NSRange(location: NSNotFound, length: 0) }
        if nsTextView, marked.location == NSNotFound { return NSRange(location: selection.location, length: 0) }
        return marked.location != NSNotFound || clearIdleMark ? marked : idleMark
    }
    func attributedSubstring(from range: NSRange) -> NSAttributedString! {
        beforeSubstring?()
        readLengths.append(range.length)
        if !(0...Int.max / 4).contains(range.location) { impossibleReads += 1 }
        if range.location > (text as NSString).length { readsPastEnd.append(range) }
        let readable = replacementReadSnapshot ?? text
        if let span = readableAroundCaret, !unreadable, range.location != NSNotFound {
            let held = NSIntersectionRange(NSRange(location: 0, length: (readable as NSString).length),
                                           NSRange(location: max(0, selection.location - span), length: min(span, selection.location) + span))
            let actual = NSIntersectionRange(range, held)
            return actual.length > 0 ? NSAttributedString(string: (readable as NSString).substring(with: actual)) : nil
        }
        if nsTextView {
            let available = (readable as NSString).length - range.location
            guard !unreadable, range.location != NSNotFound, range.length > 0, available > 0 else { return nil }
            let clipped = min(range.length, available)
            let actual = NSRange(location: range.location, length: shortenRead ? clipped - 1 : clipped)
            return NSAttributedString(string: (readable as NSString).substring(with: actual))
        }
        guard !unreadable, range.location != NSNotFound, NSMaxRange(range) <= (readable as NSString).length else { return nil }
        let actual = shortenRead && range.length > 0 ? NSRange(location: range.location, length: range.length - 1) : range
        return NSAttributedString(string: (readable as NSString).substring(with: actual))
    }
    func length() -> Int { (text as NSString).length }
    func characterIndex(for point: NSPoint, tracking mappingMode: IMKLocationToOffsetMappingMode, inMarkedRange: UnsafeMutablePointer<ObjCBool>!) -> Int { NSNotFound }
    func attributes(forCharacterIndex index: Int, lineHeightRectangle: UnsafeMutablePointer<NSRect>!) -> [AnyHashable: Any]! {
        caretReads += 1
        if let caretRect { lineHeightRectangle?.pointee = caretRect(self) }
        return [:]
    }
    func validAttributesForMarkedText() -> [Any]! { [] }
    func overrideKeyboard(withKeyboardNamed name: String!) {}
    func selectMode(_ name: String!) {}
    func supportsUnicode() -> Bool { true }
    func bundleIdentifier() -> String! { onBundleIdentifier?(); return "local.haneul.controller-session-tests" }
    func windowLevel() -> CGWindowLevel { 0 }
    func supportsProperty(_ property: TSMDocumentPropertyTag) -> Bool { false }
    func uniqueClientIdentifierString() -> String! { UUID().uuidString }
    func string(from range: NSRange, actualRange: NSRangePointer!) -> String! { actualRange?.pointee = range; return attributedSubstring(from: range)?.string }
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer!) -> NSRect { .zero }
    func setField(_ index: Int, text value: String) {
        fields[index] = Field(text: value, selection: NSRange(location: (value as NSString).length, length: 0))
    }
}

/// 2026-12-30 (#315): 크롬(159)이 입력기에 실제로 돌려주는 값을 가상 Mac에서 재서 흉내 낸 앱. 가장 까다로운 점은 셋이다.
/// - 조합하는 동안 글자를 물으면 **조합하기 전의 글자**로 답한다. 조합 중인 글자는 들어 있지 않다.
/// - 페이지가 스크립트로 칸을 비워도(채팅의 보내기) 다음 글자가 들어갈 때까지 비우기 전의 글자와 커서로 답한다.
/// - 그 상태에서 조합을 시작하면 둘째 키까지는 `비우기 전 커서 + 조합 길이`, 셋째 키부터 진짜 커서로 답한다. 조합 범위의 시작은
///   조합이 끝날 때까지 비우기 전 자리다.
final class ChromiumClient: ProbeClient {
    private var known = Field()
    private var knownMarkStart = 0
    private var keysSinceMark = 0
    private var updateIn: Int?
    /// 넣은 글자가 화면에 반영됐다고 알려 주기까지 늦어지는 키 수(바쁜 페이지).
    var slowKeys = 0
    /// 사람이 클릭·이동·붙여넣기를 한 뒤. 크롬은 이런 변화는 바로 알려 준다.
    func sync() { known = Field(text: text, selection: selection); updateIn = nil }
    /// 페이지가 스크립트로 칸을 비운다. 크롬은 비우기 직전까지만 알고, 비운 것은 알려 주지 않는다.
    func pageClears() {
        if updateIn != nil { sync() }
        fields[active] = Field(idleMark: idleMark)
    }
    override func beginKeyEvent() {
        super.beginKeyEvent()
        if marked.location != NSNotFound { keysSinceMark += 1; return }
        guard let left = updateIn else { return }
        if left == 0 { sync() } else { updateIn = left - 1 }
    }
    override func insertText(_ value: Any!, replacementRange: NSRange) {
        let composing = marked.location != NSNotFound
        super.insertText(value, replacementRange: replacementRange)
        if composing, replacementRange.location == NSNotFound {
            let string = (value as? NSAttributedString)?.string ?? (value as? String ?? "")
            idleMark = NSRange(location: knownMarkStart + (string as NSString).length, length: 0)
            known.selection = idleMark
        }
        updateIn = slowKeys
    }
    override func setMarkedText(_ value: Any!, selectionRange: NSRange, replacementRange: NSRange) {
        let starting = marked.location == NSNotFound
        super.setMarkedText(value, selectionRange: selectionRange, replacementRange: replacementRange)
        if starting, marked.location != NSNotFound { knownMarkStart = known.selection.location; keysSinceMark = 0 }
    }
    override func selectedRange() -> NSRange {
        selectionReads += 1
        guard marked.location != NSNotFound else { return known.selection }
        return keysSinceMark < 2 ? NSRange(location: knownMarkStart + selection.location - marked.location, length: selection.length) : selection
    }
    override func markedRange() -> NSRange {
        marked.location == NSNotFound ? idleMark : NSRange(location: knownMarkStart, length: marked.length)
    }
    override func attributedSubstring(from range: NSRange) -> NSAttributedString! {
        readLengths.append(range.length)
        guard range.location != NSNotFound else { return nil }
        let actual = NSIntersectionRange(range, NSRange(location: 0, length: (known.text as NSString).length))
        return actual.length > 0 ? NSAttributedString(string: (known.text as NSString).substring(with: actual)) : nil
    }
}

/// 2026-12-31 (#346): 숨은 입력칸으로 키만 받는 편집기. 키가 끝나면 받은 글자를 가져가고 칸을 비운다(`keeps`만 남긴다). 그래서 다음 키에서 커서가 늘 어긋난다.
final class KeyOnlyClient: ProbeClient {
    var keeps = "", taken = ""
    var all: String { taken + String(text.dropFirst(keeps.count)) }
    override func beginKeyEvent() {
        super.beginKeyEvent()
        guard marked.location == NSNotFound else { return }
        taken += String(text.dropFirst(keeps.count))
        text = keeps; selection = NSRange(location: (keeps as NSString).length, length: 0)
    }
}

/// 2026-12-31 (#304): Terminal.app이 입력기에 돌려주는 값을 가상 Mac(macOS 27.3.1)에서 재서 흉내 낸 앱. 넣은 글자는 셸이 되돌려 준 뒤에야 보인다.
/// 그래서 넣은 직후에는 넣기 전의 글자와 조합이 시작된 자리의 커서로 답하고, 다음 키에서는 바르게 답한다. 범위를 바꾸는 요청은 조용히 무시한다.
final class TerminalClient: ProbeClient {
    private var echo = ""
    private let nowhere = NSRange(location: NSNotFound, length: 0)
    override func beginKeyEvent() {
        super.beginKeyEvent()
        guard !echo.isEmpty else { return }
        super.insertText(echo, replacementRange: nowhere); echo = ""
    }
    override func insertText(_ value: Any!, replacementRange: NSRange) {
        guard replacementRange.location == NSNotFound else { return }
        if marked.location != NSNotFound { super.setMarkedText("", selectionRange: NSRange(location: 0, length: 0), replacementRange: nowhere) }
        echo += (value as? NSAttributedString)?.string ?? (value as? String ?? "")
    }
}

@main enum InputControllerSessionTests {
    static var checks = 0
    static var failures: [String] = []
    static var scenarios: [[String: Any]] = []
    static var hostLabel = ""
    static func check(_ value: Bool, _ id: String) { checks += 1; if !value { failures.append(hostLabel + id) } }
    /// 2026-11-10 (#216): 없앤 `미리 친 단어 한/영 바꾸기` 토글이 남긴 옛 값. 입력기는 이 값을 더 읽지 않는다 — false로 남아 있어도 수동 변환이 된다.
    static let legacyManualToggleKey = "haneul.manualToggleAllWords"
    /// 2026-11-12 (#224, 리뷰 input-core-F-9): 시험이 정하는 보안 입력 상태. 실제 Mac의 보안 입력 상태와 무관하다.
    static var secureInput = false
    /// 2026-11-12 (#224, 리뷰 input-core-F-1): 키 이벤트 시각(NSEvent.timestamp). 기본은 키마다 1초씩 — 느긋하게 친 손이다.
    /// Shift 겹쳐 누름 시나리오만 `gap`으로 짧게 준다.
    static var clock: TimeInterval = 1_000
    static func fresh(key: RevertKey = .shiftSpace, keyboard: Bool = true) -> (HaneulInputController, ProbeClient) {
        let client = ProbeClient()
        return (start(client, key: key, keyboard: keyboard), client)
    }
    /// 크롬처럼 답하는 앱의 빈 입력칸.
    static func freshChromium(slowKeys: Int = 0) -> (HaneulInputController, ChromiumClient) {
        let client = ChromiumClient(); client.slowKeys = slowKeys
        return (start(client), client)
    }
    static func start(_ client: ProbeClient, key: RevertKey = .shiftSpace, keyboard: Bool = true) -> HaneulInputController {
        probeDefaults.values = [RevertKey.defaultsKey: key.rawValue, RevertKey.phoneticKey: true,
            legacyManualToggleKey: keyboard, SlashEnglishSession.defaultsKey: true,
            "haneul.autoEnglishEnabled": true]
        secureInput = false
        let controller = HaneulInputController()
        controller.isSecureInputActive = { InputControllerSessionTests.secureInput }
        controller.activateServer(client)
        return controller
    }
    @discardableResult static func press(_ controller: HaneulInputController, _ client: ProbeClient,
                                        _ text: String?, code: UInt16, flags: NSEvent.ModifierFlags = [],
                                        deliver: Bool = true, gap: TimeInterval = 1, repeating: Bool = false) -> Bool {
        clock += gap
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
            timestamp: clock, windowNumber: 0, context: nil, characters: text ?? "", charactersIgnoringModifiers: text ?? "",
            isARepeat: repeating, keyCode: code)!
        client.beginKeyEvent()
        let handled = controller.handle(event, client: client)
        if !handled && deliver, let text { client.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0)) }
        return handled
    }
    static func shortcut(_ c: HaneulInputController, _ h: ProbeClient, _ key: RevertKey = .shiftSpace,
                         extras: NSEvent.ModifierFlags = []) {
        let flags = NSEvent.ModifierFlags(rawValue: key.requiredModifiers.rawValue).union(extras)
        press(c, h, " ", code: 49, flags: flags)
    }
    // #101: real key codes and Shift information exercise the controller's digit,
    // two-set jamo, boundary and modifier dispatch rather than a direct composer call.
    static func typeKeys(_ keys: String, _ c: HaneulInputController, _ h: ProbeClient,
                         extras: NSEvent.ModifierFlags = []) {
        let codes: [Character: UInt16] = [
            "a":0,"s":1,"d":2,"f":3,"h":4,"g":5,"z":6,"x":7,"c":8,"v":9,"b":11,
            "q":12,"w":13,"e":14,"r":15,"y":16,"t":17,"1":18,"2":19,"3":20,"4":21,
            "6":22,"5":23,"9":25,"7":26,"8":28,"0":29,"o":31,"u":32,"i":34,"p":35,
            "l":37,"j":38,"k":40,"n":45,"m":46,
        ]
        for key in keys {
            let lower = Character(String(key).lowercased())
            guard let code = codes[lower] else { preconditionFailure("unsupported synthetic test key") }
            let flags = key.isUppercase ? extras.union(.shift) : extras
            press(c,h,String(key),code:code,flags:flags)
        }
    }
    static func typeOriginal(_ c: HaneulInputController, _ h: ProbeClient) {
        for (text, code): (String, UInt16) in [("t",17),("k",40),("r",15),("h",4),("k",40)] { press(c,h,text,code:code) }
    }
    static func convert(_ c: HaneulInputController, _ h: ProbeClient, committed: Bool = false,
                        key: RevertKey = .shiftSpace, extras: NSEvent.ModifierFlags = []) {
        typeOriginal(c,h)
        if committed { press(c,h," ",code:49) }
        shortcut(c,h,key,extras:extras)
        check(c.probeComposer.lastConversion?.hangul == "사과", "conversion_original_pair")
        check(c.probeComposer.lastConversionOrigin == .phonetic, "conversion_phonetic_origin")
        check(h.text == (committed ? "apple " : "apple"), "conversion_english_surface")
    }
    static func result(_ id: String, _ c: HaneulInputController, _ h: ProbeClient) {
        let classification: String
        if h.text.trimmingCharacters(in: .whitespacesAndNewlines) == "사과" { classification = "original" }
        else if h.text.trimmingCharacters(in: .whitespacesAndNewlines) == "apple" { classification = "english" }
        else if h.text.trimmingCharacters(in: .whitespacesAndNewlines) == "메ㅔㅣㄷ" { classification = "keyboardInverse" }
        else { classification = "other" }
        scenarios.append(["id": hostLabel + id, "surfaceClass": classification,
            "pairPresent": c.probeComposer.lastConversion != nil,
            "origin": String(describing: c.probeComposer.lastConversionOrigin),
            "englishContextPresent": c.probeComposer.lastEnglishWord != nil,
            "slashActive": c.probeSlashActive])
    }
    static func main() {
        EnglishDetector.bundledTablePath = "Resources/IM/english_bundled.txt"
        EnglishDetector.wordlistPaths = EnglishDetector.curatedWordlistNames.map { "Resources/IM/\($0).txt" }
        EnglishDetector.curatedPaths = Set(EnglishDetector.wordlistPaths)
        KoreanDictionary.wordlistPath = "Resources/IM/korean_words.txt"
        // 2026-11-07 (#173, 리뷰 F-14): 같은 시나리오를 합성 호스트와 NSTextView 실측 호스트로 두 번 돈다.
        for nsTextView in [false, true] {
            ProbeClient.nsTextViewByDefault = nsTextView
            hostLabel = nsTextView ? "nstextview:" : ""
            runScenarios()
            runInputCoreReviewScenarios()
            runInputCoreReview1112Scenarios()
            runReview1230Scenarios()
            runDecision1230Scenarios()
            runChromium1230Scenarios()
        }
        let output: [String:Any] = ["checks":checks,"failures":failures,"scenarioCount":scenarios.count,
            "scenarios":scenarios,"limits":"Controller method bodies with a synthetic IMK host. Physical input and OS timing still require separate validation."]
        let data = try! JSONSerialization.data(withJSONObject:output,options:[.prettyPrinted,.sortedKeys])
        print(String(decoding:data,as:UTF8.self))
        if !failures.isEmpty { exit(1) }
    }

    static func runScenarios() {
        check(PhoneticDictionary.bundled.english(for: "사과") == "apple", "bundled_dictionary_available")
        // #104: actual controller dispatch must use the registered spark word,
        // preserve surrounding text and keep the existing saved-pair undo.
        for extras: NSEvent.ModifierFlags in [[], .capsLock] {
            for keys in ["spark", "Spark"] {
                for prefix in ["", "앞말 😀 "] {
                    let (c,h) = fresh()
                    h.setField(0, text: prefix)
                    typeKeys(keys,c,h,extras:extras)
                    check(h.text == prefix + "넴가", "spark_composition_before_boundary")
                    press(c,h," ",code:49,flags:extras)
                    check(h.text == prefix + keys + " ", "spark_space_converts")
                    check(c.probeComposer.lastConversion?.hangul == "넴가", "spark_original_pair")
                    check(c.probeComposer.lastConversion?.english == keys, "spark_english_pair")
                    shortcut(c,h,extras:extras)
                    check(h.text == prefix + "넴가 ", "spark_undo_preserves_surroundings")
                    shortcut(c,h,extras:extras)
                    check(h.text == prefix + keys + " ", "spark_redo_preserves_surroundings")
                    result("spark_saved_pair_\(keys)_\(extras.rawValue)_\(prefix.count)",c,h)
                }
            }
        }
        for policy in ["global_off", "app_off", "app_off_mixed", "block_english", "block_hangul"] {
            let (c,h) = fresh()
            switch policy {
            case "global_off": probeDefaults.values["haneul.autoEnglishEnabled"] = false
            case "app_off": probeDefaults.values[AutoConvertPolicy.disabledAppsKey] = ["local.haneul.controller-session-tests"]
            // 2026-12-30 (#286, 리뷰 10): 목록에 문자열이 아닌 값이 섞여도 그 값만 버리고, 넣어 둔 앱에서는 계속 바꾸지 않는다.
            case "app_off_mixed": probeDefaults.values[AutoConvertPolicy.disabledAppsKey] = [1, "local.haneul.controller-session-tests", ["x"]] as [Any]
            case "block_english": probeDefaults.values[PersonalDictionary.Keys.block] = ["spark"]
            default: probeDefaults.values[PersonalDictionary.Keys.block] = ["넴가"]
            }
            typeKeys("spark",c,h)
            press(c,h," ",code:49)
            check(h.text == "넴가 ", "spark_policy_keeps_original_\(policy)")
            check(c.probeComposer.lastConversion == nil, "spark_policy_has_no_conversion_\(policy)")
            result("spark_\(policy)",c,h)
        }
        // #93: real controller modifier paths must leave settled selections untouched.
        for flags: NSEvent.ModifierFlags in [.command, .control, .option, .function] {
            let (c,h) = fresh()
            h.setField(0, text: "keep selected text")
            let selection = NSRange(location: 5, length: 8)
            h.selection = selection
            check(!press(c,h,"c",code:8,flags:flags,deliver:false), "empty_modifier_passes_through")
            check(h.text == "keep selected text", "empty_modifier_preserves_text")
            check(h.selection == selection, "empty_modifier_preserves_selection")
            result("empty_modifier_\(flags.rawValue)",c,h)
        }
        for committed in [false, true] {
            for key in RevertKey.allCases {
                for extras: NSEvent.ModifierFlags in [[], .capsLock, .function, [.capsLock, .function]] {
                    let (c,h) = fresh(key:key)
                    convert(c,h,committed:committed,key:key,extras:extras)
                    for target in ["사과", "apple", "사과"] {
                        shortcut(c,h,key,extras:extras)
                        check(h.text == target + (committed ? " " : ""), "normal_roundtrip")
                        check(c.probeComposer.lastConversionOrigin == .phonetic, "normal_origin")
                    }
                    result("normal_\(committed)_\(key.rawValue)_\(extras.rawValue)",c,h)
                }
            }
        }
        // Notion reproduction: display changes immediately, but this key's
        // readback still returns the previous snapshot. The next key sees new text.
        for preserveCaret in [false, true] {
            for prefix in ["", "앞말 ", "😀 "] {
                for suffix in ["", " ", ", ", "'", "’"] {
                    let (c,h) = fresh()
                    h.text = prefix + "사과" + suffix
                    h.selection = NSRange(location: (h.text as NSString).length, length: 0)
                    h.delayReplacementReadback = true; h.preserveTrailingCaret = preserveCaret
                    shortcut(c,h)
                    check(h.text == prefix + "apple" + suffix,"delayed_first_surface")
                    check(c.probeComposer.lastConversion == nil,"delayed_not_prematurely_confirmed")
                    check(c.probeComposer.lastEnglishWord == nil,"delayed_no_premature_context")
                    for target in ["사과", "apple", "사과"] {
                        shortcut(c,h)
                        check(h.text == prefix + target + suffix,"delayed_original_roundtrip")
                        check(c.probeComposer.lastConversionOrigin == .phonetic,"delayed_phonetic_origin")
                    }
                    result("delayed_readback_\(preserveCaret)_\(prefix.count)_\(suffix.count)",c,h)
                }
            }
        }
        for original in ["키보드", "zlqhem", "밀가루", "키보드".decomposedStringWithCanonicalMapping] {
            let (c,h) = fresh(); h.setField(0,text:"😀 " + original + " ")
            h.delayReplacementReadback = true; h.preserveTrailingCaret = true
            let expected = ManualToggle.resolve(word:original,phoneticEnabled:true,keyboardEnabled:true)!
            shortcut(c,h)
            check(h.text == "😀 " + expected.text + " ","delayed_alias_surface")
            shortcut(c,h)
            check(h.text == "😀 " + original + " ","delayed_exact_original_and_phrase")
            check(c.probeComposer.lastConversionOrigin == expected.origin,"delayed_original_origin")
            result("delayed_alias_\(original)",c,h)
        }
        // Match the trace's first failed marked geometry, then committed-space path.
        do {
            let (c,h) = fresh(); h.reportMissingMarkedRange = true
            typeOriginal(c,h); shortcut(c,h)
            check(h.text == "사과 ","missing_mark_geometry_commits_only")
            h.delayReplacementReadback = true; h.preserveTrailingCaret = true
            shortcut(c,h); check(h.text == "apple ","notion_sequence_converts")
            shortcut(c,h); check(h.text == "사과 ","notion_sequence_restores")
            result("notion_sequence_missing_mark_then_delayed_readback",c,h)
        }
        for failure in ["unreadable", "short", "still_old", "selected", "marked", "moved", "rejected"] {
            let (c,h) = fresh(); h.setField(0,text:"사과 ")
            h.delayReplacementReadback = true; h.preserveTrailingCaret = true
            if failure == "rejected" { h.rejectReplacement = true }
            shortcut(c,h)
            let expectedSurface = h.text
            let savedSelection = h.selection
            h.unreadable = failure == "unreadable"; h.shortenRead = failure == "short"
            if failure == "still_old" { h.beforeSubstring = { h.replacementReadSnapshot = "사과 " } }
            if failure == "selected" { h.selection.length = 1 }
            if failure == "marked" { h.marked = NSRange(location:0,length:5) }
            if failure == "moved" { h.selection.location = 0 }
            shortcut(c,h)
            check(h.text == expectedSurface,"deferred_uncertain_does_not_replace_\(failure)")
            check(c.probeComposer.lastConversion == nil,"deferred_uncertain_not_confirmed_\(failure)")
            check(c.probeComposer.lastEnglishWord == nil,"deferred_uncertain_no_context_\(failure)")
            h.unreadable = false; h.shortenRead = false; h.beforeSubstring = nil
            h.selection = savedSelection; h.marked = NSRange(location:NSNotFound,length:0)
            if ["selected", "marked", "moved"].contains(failure) {
                shortcut(c,h); check(!h.text.contains("사과"),"deferred_mismatch_discards_\(failure)")
            } else if failure != "rejected" {
                shortcut(c,h); check(h.text == "사과 ","deferred_later_verified_restore_\(failure)")
            } else {
                shortcut(c,h); check(h.text == "사과 ","deferred_true_rejection_stays_unchanged")
            }
            result("deferred_uncertain_\(failure)",c,h)
        }
        for boundary in ["commit", "activate", "deactivate", "new_proxy", "letter", "backspace", "arrow", "space", "other_shortcut"] {
            let (c,h) = fresh(); h.setField(0,text:"사과 ");h.delayReplacementReadback = true
            shortcut(c,h)
            switch boundary {
            case "commit": c.commitComposition(h)
            case "activate": c.activateServer(h)
            case "deactivate": c.deactivateServer(h); c.activateServer(h)
            case "letter": press(c,h,"s",code:1)
            case "backspace": _ = press(c,h,"\u{7f}",code:51,deliver:false)
            case "arrow": _ = press(c,h,"",code:123,flags:.function,deliver:false)
            case "space": press(c,h," ",code:49)
            case "other_shortcut": _ = press(c,h,"a",code:0,flags:.command,deliver:false)
            default: break
            }
            let destination = boundary == "new_proxy" ? ProbeClient() : h
            destination.setField(1,text:"apple "); destination.active = 1
            // No lifecycle callback here: ordinary key alone must also discard candidate.
            shortcut(c,destination)
            check(!destination.text.contains("사과"),"deferred_not_reused_after_\(boundary)")
            result("deferred_boundary_\(boundary)",c,destination)
        }
        for mutation in ["right_letter", "changed_suffix", "extra_suffix", "different_word", "same_session_key"] {
            let (c,h) = fresh();h.setField(0,text:mutation == "right_letter" ? "사과" : "사과 ")
            h.delayReplacementReadback = true;shortcut(c,h)
            switch mutation {
            case "right_letter": h.text = "apples";h.selection = NSRange(location:5,length:0)
            case "changed_suffix": h.text = "apple,";h.selection = NSRange(location:5,length:0)
            case "extra_suffix": h.text = "apple  ";h.selection = NSRange(location:7,length:0)
            case "different_word": h.text = "other ";h.selection = NSRange(location:5,length:0)
            default:
                h.beforeSubstring = {
                    h.beforeSubstring = nil
                    _ = press(c,h,"",code:123,flags:.function,deliver:false)
                }
            }
            let before = h.text;shortcut(c,h)
            check(h.text == before,"deferred_invalid_surface_untouched_\(mutation)")
            check(c.probeComposer.lastConversion == nil,"deferred_invalid_surface_not_armed_\(mutation)")
            result("deferred_invalid_\(mutation)",c,h)
        }
        for nested in ["ordinary_key", "newer_candidate"] {
            let (c,h) = fresh();h.setField(0,text:"사과 ");h.delayReplacementReadback = true
            h.afterInsert = {
                h.afterInsert = nil
                if nested == "ordinary_key" {
                    _ = press(c,h,"",code:123,flags:.function,deliver:false)
                } else {
                    h.setField(0,text:"키보드 ");shortcut(c,h)
                }
            }
            shortcut(c,h)
            shortcut(c,h)
            if nested == "ordinary_key" {
                check(h.text == "메ㅔㅣㄷ ","creation_nested_key_does_not_rearm_old_candidate")
            } else {
                check(h.text == "키보드 ","creation_nested_new_candidate_kept")
                check(c.probeComposer.lastConversion?.hangul == "키보드","creation_nested_new_origin_kept")
            }
            result("deferred_creation_nested_\(nested)",c,h)
        }
        for rpc in ["selection", "substring"] {
            let (c,h) = fresh(); h.setField(0,text:"사과 ");h.delayReplacementReadback = true
            shortcut(c,h)
            func nestedConversion() {
                h.beforeSelection = nil; h.beforeSubstring = nil
                c.deactivateServer(h);h.setField(1,text:"");h.active = 1;c.activateServer(h)
                for (text,code): (String,UInt16) in [("z",6),("l",37),("q",12),("h",4),("e",14),("m",46)] { press(c,h,text,code:code) }
                shortcut(c,h)
            }
            if rpc == "selection" { h.beforeSelection = nestedConversion } else { h.beforeSubstring = nestedConversion }
            shortcut(c,h)
            check(h.text == "keyboard","deferred_nested_new_surface_kept")
            check(c.probeComposer.lastConversion?.hangul == "키보드","deferred_nested_new_pair_kept")
            shortcut(c,h);check(h.text == "키보드","deferred_nested_new_roundtrip")
            result("deferred_nested_\(rpc)",c,h)
        }
        for reentrancy in ["insert_first", "insert_reverse", "selection_reverse", "substring_reverse"] {
            let (c,h) = fresh()
            if reentrancy != "insert_first" { convert(c,h) }
            func resetOnce() {
                h.afterInsert = nil; h.beforeSelection = nil; h.beforeSubstring = nil
                c.commitComposition(h)
            }
            if reentrancy.hasPrefix("insert") { h.afterInsert = resetOnce }
            else if reentrancy.hasPrefix("selection") { h.beforeSelection = resetOnce }
            else { h.beforeSubstring = resetOnce }
            if reentrancy == "insert_first" { typeOriginal(c,h) }
            shortcut(c,h)
            check(c.probeComposer.lastConversion == nil,"reentrant_callback_pair_not_rearmed_\(reentrancy)")
            check(c.probeComposer.lastEnglishWord == nil,"reentrant_context_not_rearmed_\(reentrancy)")
            result("artificial_reentrancy_\(reentrancy)",c,h)
        }
        for stage in ["selection", "substring"] {
            for value in ["apple", "hello"] {
                for mode in ["pending", "committed", "stored"] {
                    let (c,h) = fresh()
                    if mode == "stored" { convert(c,h) }
                    else { typeOriginal(c,h); if mode == "committed" { press(c,h," ",code:49) } }
                    let source = h.text
                    func changeField() {
                        h.beforeSelection = nil; h.beforeSubstring = nil
                        c.deactivateServer(h)
                        h.setField(1,text:value); h.active = 1
                        c.activateServer(h)
                    }
                    if stage == "selection" { h.beforeSelection = changeField }
                    else { h.beforeSubstring = changeField }
                    shortcut(c,h)
                    check(h.text == value, "changed_field_untouched_\(mode)_\(stage)")
                    check(h.fields[0].text == source, "source_field_kept_\(mode)_\(stage)")
                    check(c.probeComposer.lastConversion == nil, "changed_field_no_stale_pair_\(mode)_\(stage)")
                    result("changed_field_\(mode)_\(stage)_\(value)",c,h)
                }
            }
        }
        for action in ["unreadable", "truncated", "replacement_rejected"] {
            let (c,h) = fresh(); convert(c,h)
            h.unreadable = action == "unreadable"; h.shortenRead = action == "truncated"; h.rejectReplacement = action == "replacement_rejected"
            shortcut(c,h)
            check(h.text.hasPrefix("apple"),"unsupported_host_does_not_inverse")
            check(c.probeComposer.lastConversion != nil,"unsupported_host_keeps_pair")
            result(action,c,h)
        }
        // The old RPC must leave a conversion completed by a nested new session intact.
        for stage in ["preview_mark", "phonetic_insert"] {
            let (c,h) = fresh()
            if stage == "preview_mark" {
                for (text,code): (String,UInt16) in [("g",5),("i",34),("t",17),("h",4),("u",32),("b",11),("f",3),("h",4)] {
                    press(c,h,text,code:code)
                }
            } else { typeOriginal(c,h) }
            func convertInNewField() {
                h.afterInsert = nil; h.afterMark = nil
                c.deactivateServer(h)
                h.setField(1,text:""); h.active = 1
                c.activateServer(h)
                for (text,code): (String,UInt16) in [("z",6),("l",37),("q",12),("h",4),("e",14),("m",46)] {
                    press(c,h,text,code:code)
                }
                shortcut(c,h)
            }
            if stage == "preview_mark" { h.afterMark = convertInNewField }
            else { h.afterInsert = convertInNewField }
            shortcut(c,h)
            check(h.text == "keyboard","nested_new_field_text_kept_\(stage)")
            check(c.probeComposer.lastConversion?.hangul == "키보드","nested_new_pair_kept_\(stage)")
            check(c.probeComposer.lastConversionOrigin == .phonetic,"nested_new_origin_kept_\(stage)")
            shortcut(c,h)
            check(h.text == "키보드","nested_new_field_roundtrip_\(stage)")
            result("nested_new_session_\(stage)",c,h)
        }
        // The host owns deletion; the IME must forward it once, then compose Korean.
        func hostDelete(_ c: HaneulInputController, _ h: ProbeClient, forward: Bool = false) {
            let handled = press(c,h,forward ? "\u{f728}" : "\u{7f}",code:forward ? 117 : 51,deliver:false)
            check(!handled,"slash_delete_is_forwarded")
            guard !handled else { return }
            let selected = h.selection
            let range = selected.length > 0 ? selected
                : NSRange(location: forward ? selected.location : selected.location - 1,length:1)
            h.insertText("",replacementRange:range)
        }
        // A session callback while inspecting slash mode must not swallow the host key.
        for scenario in ["begin_selection", "letter_selection", "backspace_selection", "space_selection",
                         "letter_substring", "backspace_substring", "space_substring"] {
            let (c,h) = fresh()
            if !scenario.hasPrefix("begin") { press(c,h,"/",code:44) }
            var callbackCount = 0
            func endSession() {
                h.beforeSelection = nil; h.beforeSubstring = nil
                callbackCount += 1
                c.commitComposition(h)
            }
            if scenario.hasSuffix("selection") { h.beforeSelection = endSession }
            else { h.beforeSubstring = endSession }
            if scenario.hasPrefix("backspace") { hostDelete(c,h) }
            else {
                let text = scenario.hasPrefix("begin") ? "/" : scenario.hasPrefix("letter") ? "h" : " "
                let code: UInt16 = scenario.hasPrefix("begin") ? 44 : scenario.hasPrefix("letter") ? 4 : 49
                check(!press(c,h,text,code:code),"slash_session_change_forwards_\(scenario)")
            }
            let expected = scenario.hasPrefix("begin") ? "/" : scenario.hasPrefix("letter") ? "/h"
                : scenario.hasPrefix("backspace") ? "" : "/ "
            check(callbackCount == 1,"slash_session_callback_once_\(scenario)")
            check(h.text == expected,"slash_session_change_keeps_key_\(scenario)")
            check(!c.probeSlashActive,"slash_session_change_stays_ended_\(scenario)")
            result("slash_session_callback_\(scenario)",c,h)
        }
        // #87 · 2026-10-25: an immediate slash deletion must also work when the
        // host cannot expose a substring or even the pre-insertion caret range.
        for prefix in ["", "🙂"] {
            for unavailable in ["readable", "substring", "selection"] {
                let (c,h) = fresh(); h.setField(0,text:prefix)
                h.unreadable = unavailable == "substring"
                h.reportMissingSelectionRange = unavailable == "selection"
                press(c,h,"/",code:44)
                check(h.text == prefix + "/" && c.probeSlashActive,"immediate_slash_started_\(unavailable)")
                hostDelete(c,h)
                check(h.text == prefix && !c.probeSlashActive,"immediate_slash_delete_ends_\(unavailable)")
                press(c,h,"h",code:4)
                check(h.text == prefix + "ㅗ","immediate_slash_delete_korean_\(unavailable)")
                result("immediate_slash_delete_\(unavailable)_\(prefix.isEmpty)",c,h)
            }
        }
        // 2026-11-04 오너 신고: CLI에서 숫자 선택(1. Yes)이 안 먹었다 — 첫머리 숫자가 조합 중 글자로 붙잡혔다.
        // 조합이 없을 때 숫자는 앱에 바로 전달되고(조합 중 표시 없음), 수량 변환은 그대로 남는다.
        for host in ["readable", "unreadable"] {
            let (c,h) = fresh(); h.unreadable = host == "unreadable"
            check(!press(c,h,"1",code:18),"cli_digit_forwarded_\(host)")
            check(h.text == "1" && h.marked.location == NSNotFound,"cli_digit_no_marked_\(host)")
            press(c,h,"0",code:29)
            for (key, code) in [("k", UInt16(40)), ("g", 5)] { press(c,h,key,code:code) }
            press(c,h," ",code:49)
            check(h.text == "10kg ","cli_digit_quantity_still_converts_\(host)")
            result("cli_digit_\(host)",c,h)
        }
        // 2026-11-04 오너 신고(#87): `/` 뒤 영어를 치고 `/`까지 전부 지운 뒤 다시 치면 영어가 나왔다.
        // 글자를 돌려주지 않는 호스트(터미널 등)에서도 전부 지운 다음 키는 한글이어야 한다.
        for prefix in ["", "앞 "] {
            for host in ["readable", "substring", "selection", "frozen"] {
                let (c,h) = fresh(); h.setField(0,text:prefix)
                h.unreadable = host != "readable"
                h.reportMissingSelectionRange = host == "selection"
                h.frozenSelection = host == "frozen"
                press(c,h,"/",code:44)
                for (letter, code) in [("a", UInt16(0)), ("b", 11), ("c", 8)] {
                    check(!press(c,h,letter,code:code),"slash_delete_all_letter_forwarded_\(host)")
                }
                check(h.text == prefix + "/abc" && c.probeSlashActive,"slash_delete_all_typed_\(host)")
                for _ in 0..<3 { hostDelete(c,h) }
                check(h.text == prefix + "/" && c.probeSlashActive,"slash_delete_all_letters_keep_english_\(host)")
                hostDelete(c,h)
                check(h.text == prefix && !c.probeSlashActive,"slash_delete_all_slash_ends_\(host)")
                press(c,h,"h",code:4)
                check(h.text == prefix + "ㅗ","slash_delete_all_then_korean_\(host)")
                result("slash_delete_all_\(host)_\(prefix.isEmpty)",c,h)
            }
        }
        // 2026-12-30 (#290 오너 신고): Ghostty는 글자와 커서 번호를 안 주지만 커서의 화면 위치는 준다(공개 소스 firstRect 확인).
        // Tab·화살표·Esc·수정키 삭제로 개수를 놓친 뒤에도 `/`가 지워졌으면 한글, 남아 있으면 영어여야 한다.
        func ghostty(_ h: ProbeClient) {
            h.unreadable = true; h.frozenSelection = true
            h.caretRect = { host in NSRect(x: 100 + 8 * CGFloat(host.selection.location), y: 500, width: 0, height: 17) }
        }
        let arrows: NSEvent.ModifierFlags = [.function, .numericPad]
        let lost: [(String, String?, UInt16, NSEvent.ModifierFlags)] = [
            ("tab", "\t", 48, []), ("down", "\u{f701}", 125, arrows), ("escape", "\u{1b}", 53, [])
        ]
        for prefix in ["", "ls "] {
            for (name, text, code, flags) in lost {
                let (c,h) = fresh(); h.setField(0,text:prefix); ghostty(h)
                press(c,h,"/",code:44); typeKeys("cl",c,h)
                _ = press(c,h,text,code:code,flags:flags,deliver:false)
                for _ in 0..<2 { hostDelete(c,h) }
                check(h.text == prefix + "/" && c.probeSlashActive,"slash_caret_keeps_english_while_slash_remains_\(name)")
                hostDelete(c,h)
                check(h.text == prefix,"slash_caret_deleted_\(name)")
                press(c,h,"h",code:4)
                check(h.text == prefix + "ㅗ" && !c.probeSlashActive,"slash_caret_returns_to_korean_\(name)")
                result("slash_caret_\(name)_\(prefix.isEmpty)",c,h)
            }
            for (name, flags) in [("command", NSEvent.ModifierFlags.command), ("option", .option)] {
                for slashLeft in [false, true] { // Option+Delete는 프로그램에 따라 `/`를 남긴다.
                    let (c,h) = fresh(); h.setField(0,text:prefix); ghostty(h)
                    press(c,h,"/",code:44); typeKeys("clear",c,h)
                    _ = press(c,h,"\u{7f}",code:51,flags:flags,deliver:false)
                    h.setField(0,text:prefix + (slashLeft ? "/" : ""))
                    let handled = press(c,h,"h",code:4)
                    check(handled != slashLeft && c.probeSlashActive == slashLeft
                            && h.text == prefix + (slashLeft ? "/h" : "ㅗ"),
                          "slash_caret_modified_delete_\(name)_\(slashLeft)")
                    result("slash_caret_\(name)_\(slashLeft)_\(prefix.isEmpty)",c,h)
                }
            }
        }
        do { // Tab이 뒷글자를 채워 넣은 뒤 일부만 지우고 이어 치면 영어를 유지한다.
            let (c,h) = fresh(); ghostty(h)
            press(c,h,"/",code:44); typeKeys("cl",c,h)
            _ = press(c,h,"\t",code:48,deliver:false); h.setField(0,text:"/clear ")
            for _ in 0..<5 { hostDelete(c,h) }
            check(!press(c,h,"o",code:31) && h.text == "/co" && c.probeSlashActive,"slash_caret_completion_edit_stays_english")
            result("slash_caret_completion",c,h)
        }
        do { // 화면이 한 박자 늦어도, 글자 수를 아는 동안에는 위치로 끝내지 않는다.
            let (c,h) = fresh(); ghostty(h)
            h.caretRect = { _ in NSRect(x: 100, y: 500, width: 0, height: 17) }
            press(c,h,"/",code:44); typeKeys("usr",c,h)
            check(h.text == "/usr" && c.probeSlashActive,"slash_caret_late_echo_stays_english")
            // 커서를 한곳에 세워 두는 프로그램: 글자를 따라간 적이 없으므로 이동 뒤에도 추측하지 않는다.
            _ = press(c,h,"\t",code:48,deliver:false)
            check(!press(c,h,"b",code:11) && c.probeSlashActive,"slash_caret_parked_stays_english")
            result("slash_caret_parked",c,h)
        }
        do { // 줄이 바뀌면(줄바꿈·스크롤) 같은 가로 자리여도 추측하지 않는다.
            let (c,h) = fresh(); ghostty(h)
            press(c,h,"/",code:44); typeKeys("usr",c,h)
            _ = press(c,h,"\t",code:48,deliver:false)
            h.caretRect = { _ in NSRect(x: 100, y: 483, width: 0, height: 17) }
            check(!press(c,h,"b",code:11) && c.probeSlashActive,"slash_caret_other_line_stays_english")
            result("slash_caret_other_line",c,h)
        }
        // 글자를 읽는 앱은 많아야 입력칸 맨 앞에서 한 번, 못 읽는 앱도 따라오는 것을 확인하면 더 읽지 않는다.
        for (host, prefix, expected) in [("readable", "", 1), ("readable", "앞 ", 0), ("ghostty", "", 2), ("ghostty", "ls ", 2)] {
            let (c,h) = fresh(); h.setField(0,text:prefix); if host == "ghostty" { ghostty(h) }
            press(c,h,"/",code:44); typeKeys("clear",c,h)
            check(h.text == prefix + "/clear" && h.caretReads == expected,"slash_caret_reads_\(host)_\(prefix.isEmpty)_\(h.caretReads)")
            result("slash_caret_reads_\(host)_\(prefix.isEmpty)",c,h)
        }
        // #87: capability can disappear after '/' was already anchored. This
        // differs from a host whose selection is unavailable for the entire run.
        for prefix in ["", "앞🙂 "] {
            for readable in [false,true] {
                let (c,h) = fresh(); h.setField(0,text:prefix)
                press(c,h,"/",code:44)
                h.reportMissingSelectionRange = true
                h.unreadable = !readable
                hostDelete(c,h)
                check(h.text == prefix && !c.probeSlashActive,"slash_selection_disappears_delete_ends_\(readable)")
                h.reportMissingSelectionRange = false
                h.unreadable = false
                press(c,h,"h",code:4)
                check(h.text == prefix + "ㅗ","slash_selection_disappears_korean_\(readable)")
                result("slash_selection_disappears_\(readable)_\(prefix.isEmpty)",c,h)
            }
        }
        for (delimiter,key,flags): (String,UInt16,NSEvent.ModifierFlags) in [
            (")",29,.shift),("]",30,[]),("}",30,.shift)
        ] {
            for unavailable in [false,true] {
                let (c,h) = fresh(); h.unreadable = unavailable
                press(c,h,"/",code:44)
                check(!press(c,h,delimiter,code:key,flags:flags),"slash_closing_delimiter_forwarded_once")
                check(h.text == "/" + delimiter && !c.probeSlashActive,"slash_closing_delimiter_ends_mode")
                press(c,h,"h",code:4)
                check(h.text == "/" + delimiter + "ㅗ","slash_closing_delimiter_returns_to_korean")
                result("slash_closing_delimiter_\(delimiter)_\(unavailable)",c,h)
            }
        }
        for prefix in ["", "🙂"] {
            let (c,h) = fresh(); h.setField(0,text:prefix)
            press(c,h,"/",code:44); press(c,h,"h",code:4)
            hostDelete(c,h)
            check(c.probeSlashActive && h.text == prefix + "/","slash_tail_delete_keeps_mode")
            hostDelete(c,h)
            check(!c.probeSlashActive && h.text == prefix,"slash_trigger_delete_ends_mode")
            press(c,h,"h",code:4)
            check(h.text == prefix + "ㅗ","slash_delete_returns_to_korean")
            result("slash_delete_utf16_\(prefix.isEmpty)",c,h)
        }
        for forward in [false,true] {
            let (c,h) = fresh(); press(c,h,"/",code:44); press(c,h,"h",code:4)
            h.selection = NSRange(location:0,length:forward ? 0 : 2)
            hostDelete(c,h,forward:forward)
            check(!c.probeSlashActive,"slash_selected_or_forward_delete_ends_mode")
            press(c,h,"h",code:4)
            check(h.text.hasPrefix("ㅗ"),"slash_selected_or_forward_delete_korean")
            result("slash_delete_selection_forward_\(forward)",c,h)
        }
        // #101: composing and finalized surfaces must share the same original
        // pair, including UTF-16 offsets after an emoji and persistent CapsLock.
        let attached: [(String,String)] = [
            ("github","밖에"),("github","뿐"),("github","라도"),("github","까지라도"),
            ("T800","에"),("800T","는"),("a24","에서"),("a16z","만"),("a7R","로"),
        ]
        for (name,particle) in attached {
            let keys = name + ManualToggle.hangulToKeys(particle)!
            let original = ManualToggle.keysToHangul(keys)!
            for prefix in ["", "앞🙂 "] {
                for committed in [false,true] {
                    let (c,h) = fresh(); h.setField(0,text:prefix)
                    typeKeys(keys,c,h,extras:.capsLock)
                    check(h.text == prefix + name + particle,"attached_particle_preview_\(name)_\(particle)")
                    check(h.marked.location != NSNotFound,"attached_particle_still_composing")
                    if committed { press(c,h," ",code:49,flags:.capsLock) }
                    let trailing = committed ? " " : ""
                    check(h.text == prefix + name + particle + trailing,"attached_particle_boundary_surface")
                    for expected in [original,name + particle,original,name + particle] {
                        shortcut(c,h,extras:.capsLock)
                        check(h.text == prefix + expected + trailing,"attached_particle_original_roundtrip_\(name)_\(particle)")
                    }
                    check(c.probeComposer.lastEnglishWord == nil,"attached_particle_does_not_start_english_context")
                    press(c,h," ",code:49,flags:.capsLock)
                    typeKeys("so",c,h,extras:.capsLock)
                    press(c,h," ",code:49,flags:.capsLock)
                    check(h.text.trimmingCharacters(in:.whitespacesAndNewlines).hasSuffix(" 내"),"attached_particle_next_korean_protected_\(name)_\(particle)_\(prefix.isEmpty)_\(committed)")
                    check(c.probeComposer.lastEnglishWord == nil,"attached_particle_korean_context_after_next_word")
                    result("attached_particle_\(name)_\(particle)_\(prefix.isEmpty)_\(committed)",c,h)
                }
            }
            for protection in ["global_off","host_off","prefix_block","whole_block"] {
                let (c,h) = fresh()
                if protection == "global_off" { probeDefaults.set(false,forKey:"haneul.autoEnglishEnabled") }
                if protection == "host_off" {
                    probeDefaults.set(["local.haneul.controller-session-tests"],forKey:AutoConvertPolicy.disabledAppsKey)
                }
                if protection == "prefix_block" || protection == "whole_block" {
                    let blocked = protection == "prefix_block" ? name.lowercased() : keys.lowercased()
                    probeDefaults.set([blocked],forKey:PersonalDictionary.Keys.block)
                }
                typeKeys(keys,c,h)
                press(c,h," ",code:49)
                check(h.text == original + " ","attached_particle_protection_\(protection)_\(name)_\(particle)")
                result("attached_particle_protection_\(protection)_\(name)_\(particle)",c,h)
            }
        }
        for quote in ["'", "’"] {
            let (c,h) = fresh(); press(c,h,quote,code:39)
            for (text,code): (String,UInt16) in [("g",5),("i",34),("t",17),("h",4),("u",32),("b",11),("f",3),("h",4)] {
                press(c,h,text,code:code)
            }
            check(h.text == quote + "github로","quoted_particle_preview")
            press(c,h,quote,code:39)
            check(h.text == quote + "github로" + quote,"closing_quote_keeps_particle_conversion")
            result("quoted_particle_\(quote == "'")",c,h)
        }
        for action in ["same_field_commit", "new_field_same_proxy_commit", "new_proxy", "activate_same_proxy"] {
            let (c,h) = fresh()
            press(c,h,"/",code:44); press(c,h,"h",code:4)
            check(c.probeSlashActive, "slash_active_before_boundary")
            var target = h
            switch action {
            case "same_field_commit": c.commitComposition(h)
            case "new_field_same_proxy_commit": h.active = 1; c.commitComposition(h)
            case "new_proxy": target = ProbeClient()
            default: c.activateServer(h)
            }
            let handled = press(c,target,"h",code:4)
            check(handled && !c.probeSlashActive && target.text.hasSuffix("ㅗ"), "slash_resets_\(action)")
            result("slash_\(action)",c,target)
        }
        for (text, code, label): (String, UInt16, String) in [("\r",36,"enter"),("\t",48,"tab"),("\u{1b}",53,"escape")] {
            let (c,h) = fresh()
            press(c,h,"/",code:44); press(c,h,text,code:code)
            // 2026-11-04 오너 결정: Return은 이제 slash 영어를 끝낸다(Tab·Esc는 그대로 유지).
            check(c.probeSlashActive == (label != "enter"),"slash_special_key_alone_keeps_session")
            h.active = 1
            c.commitComposition(h)
            check(!c.probeSlashActive,"slash_later_commit_always_ends_session")
            check(press(c,h,"h",code:4),"slash_after_special_key_other_field_is_korean")
            result("slash_\(label)_then_other_field_commit",c,h)
        }
    }

    /// 2026-11-07 (#173): 입력 코어 리뷰(input-core-F-1~6·12·13·15·16) 회귀. 고친 동작마다 정상 동작 대조군을 함께 둔다.
    static func runInputCoreReviewScenarios() {
        func moveCaretToEnd(_ h: ProbeClient) { h.selection = NSRange(location: (h.text as NSString).length, length: 0) }
        func recentReverts() -> Int { RecentReverts.load(from: probeDefaults).entries.count }
        func shift(_ c: HaneulInputController, _ h: ProbeClient) -> Bool { press(c,h," ",code:49,flags:.shift) }

        // F-1: 수정키 삭제로 시작 기호가 문서 끝에서 사라지면 읽기가 nil이다 — 기호를 읽어 본 호스트면 소실로 본다.
        for flags: NSEvent.ModifierFlags in [.command, .option] {
            for prefix in ["", "앞 "] {
                let (c,h) = fresh(); h.setField(0,text:prefix)
                press(c,h,"/",code:44); press(c,h,"h",code:4); press(c,h,"i",code:34)
                check(h.text == prefix + "/hi" && c.probeSlashActive,"slash_modified_delete_started")
                check(!press(c,h,"\u{7f}",code:51,flags:flags,deliver:false),"slash_modified_delete_forwarded")
                h.text = prefix; moveCaretToEnd(h)
                check(press(c,h,"h",code:4),"slash_modified_delete_next_key_composes")
                check(h.text == prefix + "ㅗ" && !c.probeSlashActive,"slash_modified_delete_korean_\(flags.rawValue)_\(prefix.isEmpty)")
                result("slash_modified_delete_\(flags.rawValue)_\(prefix.isEmpty)",c,h)
            }
        }
        do { // 대조: 뒤에 글자가 남아 있으면 다른 글자가 읽혀 원래도 복귀한다.
            let (c,h) = fresh(); h.setField(0,text:"뒤"); h.selection = NSRange(location:0,length:0)
            press(c,h,"/",code:44); press(c,h,"h",code:4)
            _ = press(c,h,"\u{7f}",code:51,flags:.option,deliver:false)
            h.text = "뒤"; h.selection = NSRange(location:0,length:0)
            check(press(c,h,"h",code:4) && !c.probeSlashActive,"slash_modified_delete_following_text_control")
            result("slash_modified_delete_following_text_control",c,h)
        }
        for host in ["unreadable", "frozen"] { // 대조: 처음부터 못 읽는 호스트는 기호 소실을 알 수 없다 — 추측하지 않는다.
            let (c,h) = fresh(); h.unreadable = true; h.frozenSelection = host == "frozen"
            press(c,h,"/",code:44); press(c,h,"h",code:4)
            _ = press(c,h,"\u{7f}",code:51,flags:.command,deliver:false)
            h.text = ""; h.selection = NSRange(location:0,length:0)
            check(!press(c,h,"h",code:4) && c.probeSlashActive && h.text == "h","slash_never_readable_stays_english_\(host)")
            result("slash_never_readable_\(host)",c,h)
        }

        // F-2: 교체 직후 읽기가 옛 글자여도(노션형) 되돌림은 화면에 반영된다 — 영어 문맥을 끊고, 다음 키에서 확인해 기록한다.
        for host in ["immediate", "delayed", "rejected"] {
            let (c,h) = fresh()
            typeKeys("want",c,h); press(c,h," ",code:49)
            check(h.text == "want " && c.probeComposer.lastEnglishWord == "want","auto_revert_precondition_\(host)")
            h.delayReplacementReadback = host == "delayed"; h.rejectReplacement = host == "rejected"
            h.preserveTrailingCaret = true
            check(shift(c,h),"auto_revert_consumed_\(host)")
            let surface = host == "rejected" ? "want " : "ㅈ뭇 "
            check(h.text == surface,"auto_revert_surface_\(host)")
            check(c.probeComposer.lastEnglishWord == nil,"auto_revert_cuts_english_context_\(host)")
            check(c.probeComposer.lastConversion?.english == "want","auto_revert_keeps_pair_\(host)")
            typeKeys("to",c,h); press(c,h," ",code:49)
            // 2026-11-07 (#173, 독립 리뷰 A-P2-1): 진짜 거부(Terminal.app형)는 화면이 영어 그대로라 문맥도 돌아와야 한다.
            // 처음엔 `want 새 `를 정답으로 적었는데 예전 동작을 깨는 회귀였다. 기록도 하지 않는다.
            check(h.text == (host == "rejected" ? "want to " : surface + "새 "),"auto_revert_next_word_\(host)")
            check(recentReverts() == (host == "rejected" ? 0 : 1),"auto_revert_recorded_\(host)")
            result("auto_revert_\(host)",c,h)
        }
        for (first, second) in [("git","is"),("cd","ls")] { // 대조: 문맥과 무관하게 변환되는 단어는 거부 호스트에서도 같다.
            let (c,h) = fresh(); h.rejectReplacement = true; h.preserveTrailingCaret = true
            typeKeys(first,c,h); press(c,h," ",code:49)
            _ = shift(c,h)
            typeKeys(second,c,h); press(c,h," ",code:49)
            check(h.text == first + " " + second + " ","auto_revert_rejected_context_free_\(first)")
            result("auto_revert_rejected_context_free_\(first)",c,h)
        }
        do { // 거부 호스트에서 여러 번 눌러도 문맥은 처음 그대로다.
            let (c,h) = fresh(); h.rejectReplacement = true; h.preserveTrailingCaret = true
            typeKeys("want",c,h); press(c,h," ",code:49)
            for _ in 0..<3 { _ = shift(c,h) }
            typeKeys("to",c,h); press(c,h," ",code:49)
            check(h.text == "want to " && recentReverts() == 0,"auto_revert_rejected_repeat")
            result("auto_revert_rejected_repeat",c,h)
        }
        do { // 되돌리는 값은 쌍의 영어가 아니라 끊기 전 문맥이다 — `apple'`은 원래 문맥을 넘기지 않는다.
            let (c,h) = fresh(); h.rejectReplacement = true; h.preserveTrailingCaret = true
            typeKeys("apple",c,h)
            check(press(c,h,"'",code:39),"auto_revert_rejected_apostrophe_absorbed")
            press(c,h," ",code:49)
            check(c.probeComposer.lastConversion?.english == "apple'" && c.probeComposer.lastEnglishWord == nil,"auto_revert_rejected_apostrophe_precondition")
            _ = shift(c,h)
            typeKeys("t",c,h)
            check(c.probeComposer.lastEnglishWord == nil,"auto_revert_rejected_restores_previous_context_only")
            result("auto_revert_rejected_apostrophe",c,h)
        }
        do { // 대조: 다음 키에서 읽기가 안 되면 무엇이 맞는지 모른다 — 끊어 둔 채로 둔다(안전한 실패).
            let (c,h) = fresh(); h.rejectReplacement = true; h.preserveTrailingCaret = true
            typeKeys("want",c,h); press(c,h," ",code:49)
            _ = shift(c,h)
            h.unreadable = true
            typeKeys("to",c,h); press(c,h," ",code:49)
            check(h.text == "want 새 ","auto_revert_rejected_unknown_stays_cut")
            result("auto_revert_rejected_unknown",c,h)
        }
        do { // 지연 호스트의 재토글: 다음 키에서 영어로 확인되면 문맥이 돌아오고, 기록은 한글로 되돌린 한 번뿐이다.
            let (c,h) = fresh(); typeKeys("want",c,h); press(c,h," ",code:49)
            h.delayReplacementReadback = true; h.preserveTrailingCaret = true
            _ = shift(c,h); _ = shift(c,h)
            check(h.text == "want " && recentReverts() == 1,"auto_revert_delayed_redo_surface")
            typeKeys("to",c,h); press(c,h," ",code:49)
            check(h.text == "want to ","auto_revert_delayed_redo_restores_context")
            check(recentReverts() == 1,"auto_revert_delayed_redo_one_record")
            result("auto_revert_delayed_redo",c,h)
        }
        for boundary in ["commit", "deactivate", "new_proxy"] { // 세션이 바뀌면 후보를 버리고 기록하지 않는다.
            let (c,h) = fresh(); typeKeys("want",c,h); press(c,h," ",code:49)
            h.delayReplacementReadback = true; h.preserveTrailingCaret = true
            _ = shift(c,h)
            var next = h
            switch boundary {
            case "commit": c.commitComposition(h)
            case "deactivate": c.deactivateServer(h); c.activateServer(h)
            default: next = ProbeClient()
            }
            typeKeys("t",c,next)
            check(recentReverts() == 0,"auto_revert_candidate_dropped_\(boundary)")
            result("auto_revert_candidate_\(boundary)",c,next)
        }
        do { // 후보 확인 읽기 중 세션이 끝나면 원래 키는 앱에 넘기고 낡은 기록을 남기지 않는다.
            let (c,h) = fresh(); typeKeys("want",c,h); press(c,h," ",code:49)
            h.delayReplacementReadback = true; h.preserveTrailingCaret = true
            _ = shift(c,h)
            h.beforeSubstring = { h.beforeSubstring = nil; c.commitComposition(h) }
            check(!press(c,h,"h",code:4),"auto_revert_candidate_session_change_forwards_key")
            check(recentReverts() == 0,"auto_revert_candidate_session_change_no_record")
            result("auto_revert_candidate_session_change",c,h)
        }

        // F-3 (오너 결정 2026-11-07): 같은 줄의 공백·닫는 기호·따옴표만 건너뛴다. 그 밖의 글자를 만나면 바꾸지 않고 스페이스를 넘긴다.
        let blocked = ["hello\n\n", "안녕\n", "안녕\r\n", "func foo() {\n    ", "안녕 🎬", "안녕 漢字", "résumé", "안녕(", "안녕[", "안녕{", "안녕:", "안녕\u{3000}"]
        for (index, before) in blocked.enumerated() {
            let (c,h) = fresh(); h.setField(0,text:before)
            check(!shift(c,h),"manual_skip_blocked_passes_key_\(index)")
            check(h.text == before + " ","manual_skip_blocked_only_space_added_\(index)")
            check(c.probeComposer.lastConversion == nil,"manual_skip_blocked_no_pair_\(index)")
            result("manual_skip_blocked_\(index)",c,h)
        }

        // F-15: 건너뛸 수 있는 뒤 경계가 길어도 두 번째 입력으로 돌아온다(스페이스가 쌓이지 않는다).
        for prefix in ["", "앞말 ", "😀 "] {
            for trailing in [" ", "   ", "    ", "... ", "!!! ", ", ", "\t\t\t\t", "\"')] ", "’”", String(repeating: " ", count: 40), "\u{a0}", "\u{a0}\u{a0}\u{a0}\u{a0}", ",\u{a0}"] {
                for caret in [false, true] {
                    let (c,h) = fresh(); h.setField(0,text:prefix + "안녕" + trailing); h.preserveTrailingCaret = caret
                    for (step, expected) in ["dkssud","안녕","dkssud","안녕"].enumerated() {
                        check(shift(c,h),"manual_roundtrip_consumed_\(step)_\(trailing.count)_\(prefix.count)")
                        check(h.text == prefix + expected + trailing,"manual_roundtrip_surface_\(step)_\(trailing.count)_\(prefix.count)")
                    }
                    check(c.probeComposer.lastConversionOrigin == .keyboard,"manual_roundtrip_origin")
                    result("manual_roundtrip_\(prefix.count)_\(trailing.count)_\(caret)",c,h)
                }
            }
        }
        // 2026-12-30 (#334): 바꾼 뒤 이어 친 낱말은 뒤 경계 다음에 들어간다. 사파리는 범위를 바꾸면 커서를 바꾼 글자 끝에 둔다(가상 Mac 실측) —
        // 낱말만 바꾸면 커서가 스페이스 앞에 남아 `메ㅔㅣㄷ책 `이 됐다.
        for preserve in [false, true] {
            for delayed in [false, true] {
                for trailing in [" ", "  ", ". ", ", ", "\u{a0}", ")", "’"] {
                    let (c,h) = fresh(); h.preserveTrailingCaret = preserve
                    typeKeys("apple",c,h); press(c,h," ",code:49)
                    h.text = "앞말 apple" + trailing; moveCaretToEnd(h)
                    h.delayReplacementReadback = delayed
                    let label = "\(preserve)_\(delayed)_\(trailing.unicodeScalars.map { String($0.value, radix: 16) }.joined(separator: "_"))"
                    check(shift(c,h) && h.text == "앞말 메ㅔㅣㄷ" + trailing,"restore_then_type_restored_\(label)")
                    typeKeys("cor",c,h); press(c,h," ",code:49)
                    check(h.text == "앞말 메ㅔㅣㄷ" + trailing + "책 ","restore_then_type_next_word_\(label)")
                    let (m,g) = fresh(); g.setField(0,text:"앞말 사과" + trailing); g.preserveTrailingCaret = preserve
                    g.delayReplacementReadback = delayed
                    check(shift(m,g) && g.text == "앞말 apple" + trailing,"manual_then_type_replaced_\(label)")
                    typeKeys("cor",m,g); press(m,g," ",code:49)
                    check(g.text == "앞말 apple" + trailing + "책 ","manual_then_type_next_word_\(label)")
                    result("replace_then_type_\(label)",c,h)
                }
            }
        }
        // 2026-11-07 (#173, 루트 판단): 크롬 계열 contenteditable은 줄 끝 공백을 NBSP로 줄 수 있다(실기기 미확인) — 변환 직후 되돌리기가 깨지면 안 된다.
        do {
            let (c,h) = fresh(); typeKeys("apple",c,h); press(c,h," ",code:49)
            h.text = "apple\u{a0}"; moveCaretToEnd(h)
            for expected in ["메ㅔㅣㄷ\u{a0}","apple\u{a0}","메ㅔㅣㄷ\u{a0}"] { check(shift(c,h) && h.text == expected,"nbsp_pair_roundtrip") }
            check(c.probeComposer.lastConversionOrigin == .automatic,"nbsp_pair_keeps_saved_pair")
            result("nbsp_pair_roundtrip",c,h)
        }
        // 첫 교체를 호스트가 늦게 보여 줘도(노션형) 긴 뒤 경계에서 저장 쌍으로 돌아온다 — 자판 역변환(메ㅔㅣㄷ)으로 새지 않는다.
        for prefix in ["", "앞말 "] {
            for trailing in ["    ", "... ", "!!! "] {
                let (c,h) = fresh(); h.setField(0,text:prefix + "사과" + trailing)
                h.delayReplacementReadback = true; h.preserveTrailingCaret = true
                _ = shift(c,h)
                check(h.text == prefix + "apple" + trailing,"deferred_long_trailing_first")
                _ = shift(c,h)
                check(h.text == prefix + "사과" + trailing,"deferred_long_trailing_restores_\(prefix.count)_\(trailing.count)")
                result("deferred_long_trailing_\(prefix.count)_\(trailing.count)",c,h)
            }
        }
        do { // 자동 경로도 공백을 여러 번 친 뒤 저장 쌍으로 돌아온다(발음 쌍이 자판 역변환으로 바뀌지 않는다).
            let (c,h) = fresh(); h.setField(0,text:"앞말 ")
            typeOriginal(c,h); shortcut(c,h)
            check(h.text == "앞말 apple","pair_spaces_precondition")
            for _ in 0..<4 { press(c,h," ",code:49) }
            check(shift(c,h),"pair_spaces_consumed")
            check(h.text == "앞말 사과    ","pair_spaces_restores_saved_original")
            result("pair_spaces_restore",c,h)
        }
        do { // 대조: 일반 되돌리기는 읽는 범위가 넓어지지 않는다(긴 읽기를 잘라 주는 호스트 회귀·문맥 최소 읽기).
            let (c,h) = fresh(); h.setField(0,text:String(repeating: "앞", count: 80) + " ")
            typeKeys("apple",c,h); press(c,h," ",code:49)
            h.readLengths = []
            check(shift(c,h),"pair_read_narrow_consumed")
            check(h.text.hasSuffix(" 메ㅔㅣㄷ "),"pair_read_narrow_surface")
            check((h.readLengths.max() ?? 0) <= 9,"pair_read_narrow_length")
            result("pair_read_narrow",c,h)
        }

        // F-16: 저장 쌍이 화면과 다르면 쌍을 버리고 수동 경로로 넘어간다.
        do {
            let (c,h) = fresh(); typeKeys("apple",c,h); press(c,h," ",code:49)
            h.text = "Apple "; moveCaretToEnd(h)
            check(shift(c,h),"pair_mismatch_consumed")
            check(h.text == "메ㅔㅣㄷ ","pair_mismatch_manual_surface")
            check(c.probeComposer.lastConversion?.english == "Apple","pair_mismatch_new_pair")
            check(c.probeComposer.lastConversionOrigin == .keyboard,"pair_mismatch_new_origin")
            _ = shift(c,h)
            check(h.text == "Apple ","pair_mismatch_roundtrip")
            result("pair_mismatch_case",c,h)
        }
        do { // 커서가 다른 단어로 옮겨진 경우: 그 단어만 바뀌고 옛 단어는 건드리지 않는다.
            let (c,h) = fresh(); typeKeys("apple",c,h); press(c,h," ",code:49)
            h.text = "apple 안녕 "; moveCaretToEnd(h)
            check(shift(c,h),"pair_moved_consumed")
            check(h.text == "apple dkssud ","pair_moved_only_new_word")
            result("pair_moved_word",c,h)
        }
        do { // 바꿀 단어가 없으면 쌍을 버리고 스페이스 — 다음 입력이 옛 쌍을 다시 쓰지 않는다.
            let (c,h) = fresh(); typeKeys("apple",c,h); press(c,h," ",code:49)
            h.text = "apple 😀 "; moveCaretToEnd(h)
            check(!shift(c,h),"pair_blocked_passes_key")
            check(h.text == "apple 😀  ","pair_blocked_only_space_added")
            check(c.probeComposer.lastConversion == nil && c.probeComposer.lastEnglishWord == nil,"pair_blocked_clears_stale_state")
            result("pair_blocked",c,h)
        }
        do { // 2026-11-10 (#216): 옛 버전에서 토글을 꺼 둔 값이 남아 있어도 수동 변환은 늘 켜져 있다.
            let (c,h) = fresh(keyboard:false); typeKeys("apple",c,h); press(c,h," ",code:49)
            h.text = "Apple "; moveCaretToEnd(h)
            check(shift(c,h) && h.text == "메ㅔㅣㄷ ","pair_mismatch_legacy_off_still_toggles")
            result("pair_mismatch_legacy_off",c,h)
        }
        do { // 대조: 쌍이 맞으면 수동 경로를 타지 않고 저장 쌍으로 왕복한다.
            let (c,h) = fresh(); typeKeys("apple",c,h); press(c,h," ",code:49)
            for expected in ["메ㅔㅣㄷ ","apple ","메ㅔㅣㄷ "] { check(shift(c,h) && h.text == expected,"pair_match_control") }
            check(c.probeComposer.lastConversionOrigin == .automatic,"pair_match_control_origin")
            result("pair_match_control",c,h)
        }

        // F-4: 글자를 넣는 왕복 중 세션 콜백이 재진입해도 같은 단어를 두 번 넣지 않는다.
        for (scenario, keys, expected) in [("active","rk","가 "),("passive","rk","가"),("deactivate","rk","가 "),
                                           ("converted","apple","apple "),("particle","githubdp","github에 "),
                                           ("alphanumeric","a24","a24 "),("sent_digits","10kg","10kg ")] {
            let (c,h) = fresh()
            typeKeys(keys,c,h)
            h.afterInsert = {
                h.afterInsert = nil
                if scenario == "deactivate" { c.deactivateServer(h) } else { c.commitComposition(h) }
            }
            if scenario == "passive" { _ = press(c,h,"a",code:0,flags:.command,deliver:false) }
            else { press(c,h," ",code:49) }
            check(h.text == expected,"commit_reentrancy_once_\(scenario)")
            check(!c.probeComposer.hasPendingComposition,"commit_reentrancy_no_pending_\(scenario)")
            result("commit_reentrancy_\(scenario)",c,h)
        }
        do { // 넘침으로 앞부분을 내보내는 왕복 중 재진입해도 글자가 늘지 않는다.
            let (c,h) = fresh()
            for _ in 0..<45 {
                h.afterInsert = { h.afterInsert = nil; c.commitComposition(h) }
                typeKeys("rk",c,h)
            }
            h.afterInsert = nil
            check(h.text == String(repeating: "가", count: 45),"spill_reentrancy_once")
            result("spill_reentrancy",c,h)
        }
        do { // 대조: 재진입이 없으면 그대로.
            let (c,h) = fresh(); typeKeys("rk",c,h); press(c,h," ",code:49)
            check(h.text == "가 ","commit_no_reentrancy_control")
            result("commit_no_reentrancy_control",c,h)
        }

        // F-5: NSTextView는 길이 0 읽기에 nil을 준다. 글자가 있는 문서 맨 앞은 오른쪽 글자가 읽히니 스페이스를 넘긴다.
        do {
            let (c,h) = fresh(); h.setField(0,text:"abc"); h.selection = NSRange(location:0,length:0)
            check(!shift(c,h),"manual_doc_start_passes_key")
            check(h.text == " abc","manual_doc_start_space")
            result("manual_doc_start",c,h)
        }
        do { // 빈 칸: 길이 0 읽기에 빈 문자열을 주는 호스트는 넘긴다. nil을 주는 호스트는 아래 Ghostty형과 구분되지 않는다(오너 판단 대기).
            let (c,h) = fresh()
            check(shift(c,h) == h.nsTextView,"manual_empty_field_key")
            check(h.text == (h.nsTextView ? "" : " "),"manual_empty_field_surface")
            result("manual_empty_field",c,h)
        }
        do { // 대조(#30): 커서가 늘 0이고 못 읽는 터미널은 스페이스가 끼어들지 않는다.
            let (c,h) = fresh(); h.setField(0,text:"재가 "); h.unreadable = true; h.frozenSelection = true
            check(shift(c,h) && h.text == "재가 ","manual_ghostty_like_consumes_key")
            result("manual_ghostty_like",c,h)
        }

        // F-6: 쌍이 있는데 커서 위치를 모르면 키만 소비한다. 수동 경로(쌍 없음)는 일반 스페이스와 구분이 안 돼 그대로 넘긴다.
        do {
            let (c,h) = fresh(); typeKeys("apple",c,h); press(c,h," ",code:49)
            h.reportMissingSelectionRange = true
            check(shift(c,h),"pair_missing_selection_consumed")
            check(h.text == "apple ","pair_missing_selection_no_space")
            check(c.probeComposer.lastConversion != nil,"pair_missing_selection_keeps_pair")
            h.reportMissingSelectionRange = false
            check(shift(c,h) && h.text == "메ㅔㅣㄷ ","pair_missing_selection_later_recovers")
            result("pair_missing_selection",c,h)
        }
        do {
            let (c,h) = fresh(); h.setField(0,text:"재가 "); h.reportMissingSelectionRange = true
            check(!shift(c,h) && h.text == "재가  ","manual_missing_selection_control")
            result("manual_missing_selection_control",c,h)
        }

        // F-14 ④: 조합 중 Return·Tab·Esc는 조합을 활성 경계로 확정하고 키를 앱에 한 번 넘긴다. 문맥은 끊긴다.
        for (text, code, flags, label): (String, UInt16, NSEvent.ModifierFlags, String) in [
            ("\r",36,[],"return"), ("\r",36,.shift,"shift_return"), ("\u{3}",76,.numericPad,"keypad_enter"),
            ("\t",48,[],"tab"), ("\u{1b}",53,[],"escape"),
            // 2026-12-30 (#315) 오너 결정: 수정키가 붙은 Return도 Return이다(예전 기대값은 '보이던 글자 그대로'였다).
            ("\r",36,.command,"cmd_return"), ("\r",36,.option,"option_return"),
        ] {
            for (keys, committed) in [("rk","가"),("dkssud","안녕"),("apple","apple"),("githubdp","github에")] {
                let (c,h) = fresh(); typeKeys(keys,c,h)
                check(h.marked.location != NSNotFound,"composing_key_precondition_\(label)")
                check(!press(c,h,text,code:code,flags:flags,deliver:false),"composing_key_forwarded_\(label)_\(keys)")
                check(h.text == committed,"composing_key_commits_active_\(label)_\(keys)")
                check(h.marked.location == NSNotFound && !c.probeComposer.hasPendingComposition,"composing_key_ends_composition_\(label)_\(keys)")
                check(c.probeComposer.lastConversion == nil && c.probeComposer.lastEnglishWord == nil,"composing_key_breaks_context_\(label)_\(keys)")
                typeKeys("to",c,h); press(c,h," ",code:49)
                check(h.text == committed + "새 ","composing_key_next_word_korean_\(label)_\(keys)")
                result("composing_key_\(label)_\(keys)",c,h)
            }
        }
        for (text, code, flags, label): (String, UInt16, NSEvent.ModifierFlags, String) in [
            ("\t",48,.control,"ctrl_tab"), ("\u{1b}",53,.command,"cmd_escape"),
        ] { // 대조: 수정키가 붙으면 앱 단축키다 — 화면에 보이던 글자 그대로 확정한다(영타 변환 없음).
            let (c,h) = fresh(); typeKeys("apple",c,h)
            check(!press(c,h,text,code:code,flags:flags,deliver:false),"composing_shortcut_forwarded_\(label)")
            check(h.text == "메ㅔㅣㄷ" && !c.probeComposer.hasPendingComposition,"composing_shortcut_passive_\(label)")
            result("composing_shortcut_\(label)",c,h)
        }

        // 2026-11-07 (#173, 독립 리뷰 A-P3-2): 대문자가 두 글자가 되는 문자는 자모가 아니다 — 활성 경계로 넘기고 Debug에서도 죽지 않는다.
        do {
            let (c,h) = fresh(); typeKeys("rk",c,h)
            check(!press(c,h,"ß",code:27,flags:.shift),"sharp_s_shift_forwarded")
            check(h.text == "가ß" && !c.probeComposer.hasPendingComposition,"sharp_s_shift_boundary")
            result("sharp_s_shift",c,h)
        }

        // F-14 ④: 조합이 없으면 세션 콜백·단축키가 호스트의 선택 범위를 건드리지 않는다(#93 — 빈 marked text가 선택을 지운다).
        for action in ["commit", "deactivate", "deactivate_activate", "cmd_backspace", "arrow"] {
            let (c,h) = fresh(); h.setField(0,text:"keep selected text")
            let selection = NSRange(location:5,length:8)
            h.selection = selection
            var hostWrites = 0
            h.afterInsert = { hostWrites += 1 }; h.afterMark = { hostWrites += 1 }
            switch action {
            case "commit": c.commitComposition(h)
            case "deactivate": c.deactivateServer(h)
            case "deactivate_activate": c.deactivateServer(h); c.activateServer(h)
            case "cmd_backspace": check(!press(c,h,"\u{7f}",code:51,flags:.command,deliver:false),"selection_keep_forwarded_\(action)")
            default: check(!press(c,h,"\u{f702}",code:123,flags:.function,deliver:false),"selection_keep_forwarded_\(action)")
            }
            check(h.text == "keep selected text" && h.selection == selection,"selection_keep_surface_\(action)")
            check(hostWrites == 0,"selection_keep_no_host_write_\(action)")
            result("selection_keep_\(action)",c,h)
        }
        for action in ["commit", "deactivate"] { // 대조: 조합 중이면 보이던 글자를 확정하고 캐럿은 그 뒤다.
            let (c,h) = fresh(); h.setField(0,text:"앞 ")
            typeKeys("apple",c,h)
            if action == "commit" { c.commitComposition(h) } else { c.deactivateServer(h) }
            check(h.text == "앞 메ㅔㅣㄷ" && h.marked.location == NSNotFound,"selection_commit_visible_\(action)")
            check(h.selection == NSRange(location:6,length:0),"selection_commit_caret_\(action)")
            check(!c.probeComposer.hasPendingComposition,"selection_commit_no_pending_\(action)")
            result("selection_commit_\(action)",c,h)
        }

        // F-12·F-13: 실제 키 분배로 확인한다(조합 규칙 자체는 ComposerTests).
        for (keys, next, expected) in [("rks","k","가나"),("rk","s","간")] {
            let (c,h) = fresh(); typeKeys(keys,c,h)
            check(press(c,h,"'",code:39),"apostrophe_absorbed")
            check(press(c,h,"\u{7f}",code:51,deliver:false),"apostrophe_delete_absorbed")
            typeKeys(next,c,h)
            check(h.text == expected,"apostrophe_delete_reopens_syllable_\(keys)")
            result("apostrophe_delete_\(keys)",c,h)
        }
        do {
            let (c,h) = fresh()
            for _ in 0..<45 { typeKeys("rk",c,h) }
            while c.probeComposer.hasPendingComposition { _ = press(c,h,"\u{7f}",code:51,deliver:false) }
            typeKeys("apple",c,h); press(c,h," ",code:49)
            check(h.text.hasSuffix("apple "),"spill_deleted_next_word_converts")
            result("spill_deleted_next_word",c,h)
        }
    }

    /// 2026-11-12 (#224): 입력 코어 리뷰 2차(claude-fable-5-2 input-core-F-1·3~7·9, security-overlap-C-3) 회귀. 고친 동작마다 대조군을 둔다.
    static func runInputCoreReview1112Scenarios() {
        func moveCaretToEnd(_ h: ProbeClient) { h.selection = NSRange(location: (h.text as NSString).length, length: 0) }
        func clickTo(_ h: ProbeClient, _ location: Int) { h.selection = NSRange(location: location, length: 0) }
        func shiftSpace(_ c: HaneulInputController, _ h: ProbeClient, gap: TimeInterval = 1) -> Bool {
            press(c,h," ",code:49,flags:.shift,gap:gap)
        }
        func typeMixed(_ script: String, _ c: HaneulInputController, _ h: ProbeClient) {
            let digitCodes: [Character: UInt16] = ["1":18,"2":19,"3":20,"4":21,"5":23,"6":22,"7":26,"8":28,"9":25,"0":29]
            for ch in script {
                if let code = digitCodes[ch] { press(c,h,String(ch),code:code) }
                else if ch == " " { press(c,h," ",code:49) }
                else if ch == "⌫" { _ = press(c,h,"\u{7f}",code:51,deliver:false) }
                else { typeKeys(String(ch),c,h) }
            }
        }

        // F-1 (오너 결정 가, 2026-11-12): Shift로 친 글자 키 바로 뒤 0.35초 안의 Shift+Space는 변환 단축키가 아니라 스페이스다.
        for (keys, hangul, english) in [("tprP","세계","world"),("rhksrP","관계","relationship"),("eksrP","단계","stage"),
                                        ("qkR","밖","outside"),("ckfP","차례","turn")] {
            for gap in [0.05, 0.34] {
                let (c,h) = fresh(); h.setField(0,text:"앞말 ")
                typeKeys(keys,c,h)
                check(h.text == "앞말 " + hangul,"rollover_precondition_\(keys)")
                check(!shiftSpace(c,h,gap:gap),"rollover_composing_passes_space_\(keys)_\(gap)")
                check(h.text == "앞말 " + hangul + " ","rollover_composing_space_\(keys)_\(gap)")
                typeKeys("dugod",c,h)
                check(h.text == "앞말 " + hangul + " 여행","rollover_composing_next_word_\(keys)_\(gap)")
                result("rollover_composing_\(keys)_\(gap)",c,h)
            }
            // 대조: 0.35초가 지난 Shift+Space는 지금처럼 등록 낱말 변환이다.
            let (c,h) = fresh(); h.setField(0,text:"앞말 ")
            typeKeys(keys,c,h)
            check(shiftSpace(c,h,gap:0.36),"rollover_late_consumed_\(keys)")
            check(h.text == "앞말 " + english,"rollover_late_converts_\(keys)")
            result("rollover_late_\(keys)",c,h)
        }
        for (mark, code) in [("?",UInt16(44)),("!",18),(")",29),("\"",39),("~",50)] {
            for host in ["normal", "rejected", "ghostty"] {
                let (c,h) = fresh()
                h.rejectReplacement = host == "rejected"
                if host == "ghostty" { h.unreadable = true; h.frozenSelection = true }
                typeKeys("dkssud",c,h)
                press(c,h,mark,code:code,flags:.shift)
                check(!shiftSpace(c,h,gap:0.1),"rollover_mark_passes_space_\(mark)_\(host)")
                check(h.text == "안녕" + mark + " ","rollover_mark_space_\(mark)_\(host)")
                check(c.probeComposer.lastEnglishWord == nil && c.probeComposer.lastConversion == nil,"rollover_mark_no_state_\(mark)_\(host)")
                typeKeys("so",c,h); press(c,h," ",code:49)
                check(h.text == "안녕" + mark + " 내 ","rollover_mark_next_word_korean_\(mark)_\(host)")
                result("rollover_mark_\(mark)_\(host)",c,h)
            }
        }
        for (keys, shown) in [("apple","apple"),("tkrhk","사과")] { // 자동 변환된 낱말·등록 낱말 뒤 물음표도 그대로 둔다.
            let (c,h) = fresh()
            typeKeys(keys,c,h); press(c,h,"?",code:44,flags:.shift)
            check(!shiftSpace(c,h,gap:0.1) && h.text == shown + "? ","rollover_after_word_\(keys)")
            check(RecentReverts.load(from: probeDefaults).entries.isEmpty,"rollover_after_word_no_record_\(keys)")
            result("rollover_after_word_\(keys)",c,h)
        }
        do { // 대조: 0.35초가 지나면 물음표 뒤 낱말 바꾸기도 지금처럼 된다.
            let (c,h) = fresh()
            typeKeys("dkssud",c,h); press(c,h,"?",code:44,flags:.shift)
            check(shiftSpace(c,h,gap:0.5) && h.text == "dkssud?","rollover_mark_late_converts")
            result("rollover_mark_late",c,h)
        }
        do { // 대조: 저장 쌍 되돌리기는 시간과 무관하다(직전 키가 Shift 글자가 아닌 정상 경로).
            let (c,h) = fresh()
            typeKeys("apple",c,h); press(c,h," ",code:49)
            check(shiftSpace(c,h,gap:0.05) && h.text == "메ㅔㅣㄷ ","rollover_saved_pair_still_reverts")
            result("rollover_saved_pair",c,h)
        }
        for key in [RevertKey.optionShiftSpace, .controlShiftSpace] { // 대조: Option·Control을 일부러 함께 누른 단축키는 변환이다.
            let (c,h) = fresh(key: key)
            typeKeys("dkssud",c,h); press(c,h,"?",code:44,flags:.shift)
            check(press(c,h," ",code:49,flags:NSEvent.ModifierFlags(rawValue: key.requiredModifiers.rawValue),gap:0.1),"rollover_other_key_consumed_\(key.rawValue)")
            check(h.text == "dkssud?","rollover_other_key_converts_\(key.rawValue)")
            result("rollover_other_key_\(key.rawValue)",c,h)
        }
        do { // 대조: 단축키가 Option+Space면 Shift+Space는 원래 스페이스이고, Option+Space는 시간과 무관하게 변환이다.
            let (c,h) = fresh(key: .optionSpace)
            typeKeys("dkssud",c,h); press(c,h,"?",code:44,flags:.shift)
            check(!shiftSpace(c,h,gap:0.1) && h.text == "안녕? ","rollover_option_key_shift_space_is_space")
            check(press(c,h," ",code:49,flags:.option,gap:0.05) && h.text == "dkssud? ","rollover_option_key_converts")
            result("rollover_option_key",c,h)
        }

        // F-9: 보안 입력 갈래 — 시험이 정한 값으로 돈다(이 Mac의 실제 보안 입력 상태와 무관).
        do { // 처음부터 켜짐: 조합하지 않고 키를 그대로 넘긴다.
            let (c,h) = fresh(); secureInput = true
            typeKeys("dkssud",c,h); press(c,h," ",code:49)
            check(h.text == "dkssud " && h.marked.location == NSNotFound,"secure_on_passes_plain_keys")
            check(c.probeComposer.lastConversion == nil && c.probeComposer.lastEnglishWord == nil,"secure_on_no_conversion_state")
            check(!shiftSpace(c,h) && h.text == "dkssud  ","secure_on_shortcut_passes")
            result("secure_on",c,h)
        }
        do { // 조합 중 켜짐: 보이던 글자를 확정하고 이번 키부터 넘긴다.
            let (c,h) = fresh(); typeKeys("dks",c,h)
            secureInput = true
            check(!press(c,h,"s",code:1),"secure_mid_composition_passes_key")
            check(h.text == "안s" && h.marked.location == NSNotFound,"secure_mid_composition_commits_visible")
            typeKeys("ud",c,h); press(c,h," ",code:49)
            check(h.text == "안sud ","secure_mid_composition_rest_plain")
            result("secure_mid_composition",c,h)
        }
        for path in ["backspace", "jamo", "preview"] { // 키 처리 도중(앱 번들 ID를 묻는 사이) 켜짐
            let (c,h) = fresh()
            probeDefaults.values[AutoConvertPolicy.disabledAppsKey] = ["local.other.app"]
            typeKeys(path == "preview" ? "githubdp" : "dks",c,h)
            let shown = h.text
            h.onBundleIdentifier = { h.onBundleIdentifier = nil; secureInput = true }
            let handled: Bool
            switch path {
            case "backspace": handled = press(c,h,"\u{7f}",code:51,deliver:false)
            case "jamo": handled = press(c,h,"s",code:1)
            default: handled = shiftSpace(c,h)
            }
            check(!handled,"secure_inside_\(path)_passes_key")
            let expected = path == "backspace" ? shown : path == "jamo" ? shown + "s" : shown + " "
            check(h.text == expected && h.marked.location == NSNotFound,"secure_inside_\(path)_commits_visible")
            check(!c.probeComposer.hasPendingComposition,"secure_inside_\(path)_no_composition")
            result("secure_inside_\(path)",c,h)
        }
        do { // 늦게 반영되는 호스트의 보류 후보: 확인 읽기 중 켜지면 확정하지 않고 버린다.
            let (c,h) = fresh(); h.setField(0,text:"사과 "); h.delayReplacementReadback = true
            _ = shiftSpace(c,h)
            check(h.text == "apple ","secure_deferred_precondition")
            h.beforeSubstring = { h.beforeSubstring = nil; secureInput = true }
            _ = shiftSpace(c,h)
            check(h.text == "apple " && c.probeComposer.lastConversion == nil,"secure_deferred_not_confirmed")
            result("secure_deferred",c,h)
        }

        // C-3: 수동 변환·되돌리기·슬래시·조합 중 등록 낱말 경로에서 호스트를 읽거나 바꾸기 직전에 보안 입력을 다시 본다.
        for stage in ["selection", "substring"] {
            for path in ["manual", "pair", "pending"] {
                let (c,h) = fresh()
                switch path {
                case "manual": h.setField(0,text:"안녕 ")
                case "pair": typeKeys("apple",c,h); press(c,h," ",code:49)
                default: typeOriginal(c,h)
                }
                let before = h.text
                var writes = 0
                h.readLengths = []
                func flip() { h.beforeSelection = nil; h.beforeSubstring = nil; secureInput = true }
                if stage == "selection" { h.beforeSelection = flip } else { h.beforeSubstring = flip }
                h.afterInsert = { writes += 1 }; h.afterMark = { writes += 1 }
                _ = shiftSpace(c,h)
                check(writes == 0 && h.text == before,"secure_recheck_no_write_\(path)_\(stage)")
                check(h.readLengths.count == (stage == "selection" ? 0 : 1),"secure_recheck_stops_reading_\(path)_\(stage)")
                check(c.probeComposer.lastConversion == nil && c.probeComposer.lastEnglishWord == nil,"secure_recheck_no_state_\(path)_\(stage)")
                result("secure_recheck_\(path)_\(stage)",c,h)
            }
        }
        do { // 슬래시 영어: 상태 확인 읽기 중 켜지면 더 읽지 않고 끝낸다(키는 앱에).
            let (c,h) = fresh()
            press(c,h,"/",code:44); press(c,h,"h",code:4)
            h.readLengths = []
            h.beforeSelection = { h.beforeSelection = nil; secureInput = true }
            check(!press(c,h,"i",code:34),"secure_slash_passes_key")
            check(h.text == "/hi" && h.readLengths.isEmpty && !c.probeSlashActive,"secure_slash_stops")
            result("secure_slash",c,h)
        }
        do { // 슬래시 시작: 앞 조합을 넣는 사이 켜지면 시작 자리를 읽지 않는다.
            let (c,h) = fresh(); typeKeys("rk",c,h)
            let reads = h.selectionReads
            h.afterInsert = { h.afterInsert = nil; secureInput = true }
            check(!press(c,h,"/",code:44),"secure_slash_begin_passes_key")
            check(h.text == "가/" && !c.probeSlashActive && h.selectionReads == reads,"secure_slash_begin_stops")
            result("secure_slash_begin",c,h)
        }

        // F-3: 호스트가 알려 주지 않는 커서 이동(마우스 클릭) 뒤에는 앞 낱말의 영어 문맥·숫자 기억을 다음 낱말에 쓰지 않는다.
        // 2026-11-13 (#224, 좁은 재검토 input P2-1): 커서가 적어 둔 자리와 한 번이라도 맞은 세션에서만 커서 값으로 이동을 판정한다.
        // 2026-12-31 (#346): 예열 없이 세션의 첫 영어 낱말 바로 뒤에서 클릭한 것은 커서 앞의 글자로 가린다(예전엔 `가나다 to`로 받아들였다).
        for move in [false, true] {
            do {
                let (c,h) = fresh(); h.setField(0,text:"가나다 \n")
                typeKeys("want",c,h); press(c,h," ",code:49)
                if move { clickTo(h,4) }
                typeKeys("to",c,h); press(c,h," ",code:49)
                check(h.text == (move ? "가나다 새 \nwant " : "가나다 \nwant to "),"stale_context_english_untrusted_\(move)")
                result("stale_context_english_untrusted_\(move)",c,h)
            }
            if !move { // 2026-11-13 (#224, 좁은 재검토 input P3-1): 커서 대조 읽기 사이 세션 콜백(확정 요청)이 끼어들어도 그 키를 영문 낱자로
                // 넘기지 않는다 — 대조만 건너뛰고 한글로 조합한다(예전: `want tㅐ`).
                let (c,h) = fresh()
                typeKeys("want",c,h); press(c,h," ",code:49)
                h.beforeSelection = { h.beforeSelection = nil; c.commitComposition(h) }
                typeKeys("to",c,h); press(c,h," ",code:49)
                check(!h.text.contains("t") || h.text.hasSuffix("to "), "caret_read_session_change_no_latin_leak \(h.text)")
                check(h.text.hasPrefix("want "), "caret_read_session_change_keeps_prefix")
                result("caret_read_session_change",c,h)
            }
            do { // 예열: 영어 낱말 하나로 커서가 맞는 것을 확인한 뒤의 클릭은 잡는다.
                let (c,h) = fresh(); h.setField(0,text:"가나다 \n")
                typeKeys("hi",c,h); press(c,h," ",code:49)
                typeKeys("want",c,h); press(c,h," ",code:49)
                if move { clickTo(h,4) }
                typeKeys("to",c,h); press(c,h," ",code:49)
                check(h.text == (move ? "가나다 새 \nhi want " : "가나다 \nhi want to "),"stale_context_english_\(move)")
                result("stale_context_english_\(move)",c,h)
            }
            do {
                let (c,h) = fresh(); h.setField(0,text:"가나다 \n")
                press(c,h,"3",code:20); press(c,h,"5",code:23)
                if move { clickTo(h,4) }
                typeKeys("mm",c,h); press(c,h," ",code:49)
                check(h.text == (move ? "가나다 ㅡㅡ \n35" : "가나다 \n35mm "),"stale_context_digits_\(move)")
                result("stale_context_digits_\(move)",c,h)
            }
            do {
                let (c,h) = fresh(); h.setField(0,text:"가나다 \n")
                press(c,h,"3",code:20); press(c,h,"5",code:23); press(c,h," ",code:49)
                if move { clickTo(h,4) }
                typeKeys("mm",c,h); press(c,h," ",code:49)
                check(h.text == (move ? "가나다 ㅡㅡ \n35 " : "가나다 \n35 mm "),"stale_context_quantity_\(move)")
                result("stale_context_quantity_\(move)",c,h)
            }
        }
        do { // 대조: 넣은 직후 커서를 늦게 주는 호스트(크로미움형 가정)에서도 이동이 없으면 문맥이 이어진다.
            let (c,h) = fresh(); h.lateSelectionAfterInsert = true
            typeKeys("want",c,h); press(c,h," ",code:49)
            typeKeys("to",c,h); press(c,h," ",code:49)
            check(h.text == "want to ","stale_context_late_caret_keeps_context")
            result("stale_context_late_caret",c,h)
        }
        do { // 대조: 커서를 늘 0으로 주는 호스트(Ghostty형)는 이동을 알 수 없다 — 지금처럼 문맥·숫자를 쓴다.
            let (c,h) = fresh(); h.frozenSelection = true; h.unreadable = true
            typeKeys("want",c,h); press(c,h," ",code:49); typeKeys("to",c,h); press(c,h," ",code:49)
            press(c,h,"1",code:18); press(c,h,"0",code:29); typeKeys("kg",c,h); press(c,h," ",code:49)
            check(h.text == "want to 10kg ","stale_context_frozen_keeps")
            result("stale_context_frozen",c,h)
        }
        do { // 대조: 커서 위치를 못 주는 호스트는 지금처럼(이동을 알 수 없다).
            let (c,h) = fresh(); h.setField(0,text:"가나다 \n"); h.reportMissingSelectionRange = true
            typeKeys("want",c,h); press(c,h," ",code:49)
            clickTo(h,4)
            typeKeys("to",c,h); press(c,h," ",code:49)
            check(h.text == "가나다 to \nwant ","stale_context_unknown_caret_unchanged")
            result("stale_context_unknown_caret",c,h)
        }

        // F-6: 숫자·글자에 붙여 친 낱말도 변환 직후 Shift+Space로 되돌린다(커서가 방금 넣은 자리 그대로일 때만 왼쪽 경계를 묻지 않는다).
        for script in ["dkssud1apple ", "qjwjs2beta ", "10apple ", "apple "] {
            let (c,h) = fresh()
            typeMixed(script,c,h)
            guard let pair = c.probeComposer.lastConversion else { check(false,"glued_pair_exists_\(script)"); continue }
            let converted = h.text
            let reverted = String(converted.dropLast(pair.english.count + 1)) + pair.hangul + " "
            check(converted.hasSuffix(pair.english + " "),"glued_precondition_\(script)")
            for expected in [reverted, converted, reverted] {
                check(shiftSpace(c,h) && h.text == expected,"glued_roundtrip_\(script)")
            }
            result("glued_roundtrip_\(script)",c,h)
        }
        do {
            let (c,h) = fresh(); h.setField(0,text:"API")
            typeKeys("apple",c,h); press(c,h," ",code:49)
            check(h.text == "APIapple ","glued_letters_precondition")
            check(shiftSpace(c,h) && h.text == "API메ㅔㅣㄷ ","glued_letters_reverts_only_word")
            check(shiftSpace(c,h) && h.text == "APIapple ","glued_letters_redo")
            result("glued_letters",c,h)
        }
        do { // 대조: 커서가 다른 곳으로 옮겨졌으면 왼쪽 경계를 그대로 묻는다 — 다른 낱말의 끝을 바꾸지 않는다.
            let (c,h) = fresh()
            typeMixed("dkssud1apple ",c,h)
            // 클릭 자리는 적어 둔 후보(9·10)와 겹치지 않게 고른다 — 늦은 커서용 후보가 하나 더 있다.
            h.text = "x pineapple " + h.text; clickTo(h,12)
            _ = shiftSpace(c,h)
            check(!h.text.hasPrefix("x pine메ㅔㅣㄷ"),"glued_moved_caret_keeps_left_boundary")
            result("glued_moved_caret",c,h)
        }

        // F-7: 숫자 뒤 낱말을 Backspace로 고친 뒤 Space — 화면에 보이던 한글 그대로 확정한다.
        for (script, shown) in [("6gksrmfk⌫","6한그ㄹ"),("3rksk⌫","3가ㄴ"),("1rs⌫k","1ㄱㅏ"),
                                ("gksrmfk⌫","한그ㄹ"),("rksk⌫","가ㄴ"),("rs⌫k","ㄱㅏ")] {
            let (c,h) = fresh()
            typeMixed(script,c,h)
            check(h.text == shown,"digit_backspace_shown_\(script)")
            press(c,h," ",code:49)
            check(h.text == shown + " ","digit_backspace_commits_shown_\(script)")
            result("digit_backspace_\(script)",c,h)
        }

        // F-4: 슬래시 영어 중 커서가 슬래시 낱말을 떠난 것이 읽은 값으로 분명하면 그 키부터 한글이다.
        do { // 화살표로 위 줄 맨 앞(시작 기호 앞)
            let (c,h) = fresh(); h.setField(0,text:"첫 줄\n")
            press(c,h,"/",code:44); typeKeys("usr",c,h)
            check(h.text == "첫 줄\n/usr" && c.probeSlashActive,"slash_moved_precondition")
            _ = press(c,h,"\u{f700}",code:126,flags:[.function,.numericPad],deliver:false)
            clickTo(h,0)
            check(press(c,h,"r",code:15),"slash_moved_before_composes")
            check(h.text == "ㄱ첫 줄\n/usr" && !c.probeSlashActive,"slash_moved_before_korean")
            result("slash_moved_before",c,h)
        }
        do { // 뒤쪽 다른 줄 클릭(입력기에 아무 알림 없음)
            let (c,h) = fresh()
            press(c,h,"/",code:44); typeKeys("usr",c,h)
            h.text = "/usr\n둘째 줄 "; moveCaretToEnd(h)
            typeKeys("dkssud",c,h)
            check(h.text == "/usr\n둘째 줄 안녕" && !c.probeSlashActive,"slash_moved_after_korean")
            result("slash_moved_after",c,h)
        }
        do { // 대조: 슬래시 낱말 안에서 좌우로 고치면 영어 그대로다(2026-10 결정).
            let (c,h) = fresh()
            press(c,h,"/",code:44); typeKeys("usr",c,h)
            _ = press(c,h,"\u{f702}",code:123,flags:[.function,.numericPad],deliver:false); clickTo(h,3)
            check(!press(c,h,"x",code:7) && h.text == "/usxr" && c.probeSlashActive,"slash_edit_inside_stays_english")
            result("slash_edit_inside",c,h)
        }
        do { // 대조: 시작 기호를 못 읽는 호스트는 추측하지 않는다.
            let (c,h) = fresh(); h.setField(0,text:"첫 줄\n"); h.unreadable = true
            press(c,h,"/",code:44); typeKeys("usr",c,h)
            clickTo(h,0)
            check(!press(c,h,"r",code:15) && c.probeSlashActive,"slash_unreadable_stays_english")
            result("slash_unreadable_move",c,h)
        }

        // F-5: 확정 직후 커서를 늦게 주는 호스트에서 길이가 바뀌는 변환 바로 뒤의 슬래시도 영어가 이어진다.
        for late in [false, true] {
            let (c,h) = fresh(); h.lateSelectionAfterInsert = late
            typeKeys("and",c,h); press(c,h,"/",code:44); typeKeys("or",c,h)
            check(h.text == "and/or" && c.probeSlashActive,"slash_after_length_change_\(late)")
            result("slash_after_length_change_\(late)",c,h)
        }
    }

    /// 2026-12-30 (#285): 2026-12-30 전체 리뷰(보고서 0019)의 입력 항목 회귀. 고친 동작마다 바뀌면 안 되는 대조군을 둔다.
    static func runReview1230Scenarios() {
        reviewShiftedOpening()
        reviewEarlyShift()
        reviewClosingQuote()
        reviewRetypedTail()
        reviewOptionShortcut()
        reviewDeferredToggleMovedCaret()
        reviewTypedCase()
        reviewKeptOriginalRoundTrip()
        reviewHeldShortcut()
        reviewSlashShiftedSpace()
        reviewMenuDigit()
        reviewLongLeftContext()
        impossibleHostRanges()
        nothingHeldAfterLeaving()
    }

    /// 2026-12-30 (#319): 앱이 문서에 있을 수 없는 커서·조합 자리(음수, 더하면 넘치는 값)를 알려 줘도 입력기는 꺼지지 않고,
    /// 자리를 모르는 앱에서와 똑같이 움직인다.
    static func impossibleHostRanges() {
        typealias Lie = (ProbeClient) -> Void
        let scripts: [(String, (HaneulInputController, ProbeClient, Lie) -> Void)] = [
            ("empty", { c,h,lie in lie(h); shortcut(c,h); typeKeys("k",c,h) }),
            ("committed", { c,h,lie in typeKeys("tkrhk",c,h); press(c,h," ",code:49); lie(h); shortcut(c,h); typeKeys("k",c,h) }),
            ("composing", { c,h,lie in typeKeys("tkrhk",c,h); lie(h); shortcut(c,h); typeKeys("k",c,h) }),
            ("revert", { c,h,lie in typeKeys("apple",c,h); press(c,h," ",code:49); lie(h); shortcut(c,h); shortcut(c,h); typeKeys("k",c,h) }),
            ("late_revert", { c,h,lie in typeKeys("apple",c,h); press(c,h," ",code:49); h.delayReplacementReadback = true
                shortcut(c,h); lie(h); typeKeys("k",c,h) }),
            ("late_manual", { c,h,lie in typeKeys("tkrhk",c,h); press(c,h," ",code:49); h.delayReplacementReadback = true
                shortcut(c,h); lie(h); shortcut(c,h); typeKeys("k",c,h) }),
            ("slash", { c,h,lie in press(c,h,"/",code:44); lie(h); typeKeys("go",c,h); press(c,h," ",code:49); typeKeys("k",c,h) }),
            ("digits", { c,h,lie in typeKeys("3",c,h); lie(h); typeKeys("d",c,h); press(c,h," ",code:49); typeKeys("k",c,h) }),
        ]
        var impossibleReads = 0   // 앱이 준 값이 이상하거나 커서를 모른다고 해도, 있을 수 없는 자리의 글자를 묻지 않는다.
        func typed(_ script: (HaneulInputController, ProbeClient, Lie) -> Void, _ lie: @escaping Lie) -> String {
            let (c,h) = fresh(); h.setField(0,text:"앞말 "); script(c,h,lie); impossibleReads += h.impossibleReads; return h.text
        }
        let locations = [Int.min, Int.min + 1, Int.min + 63, Int.min + 96, -200, -1, Int.max / 2, Int.max - 64, Int.max - 2, Int.max - 1]
        let ranges = locations.flatMap { [NSRange(location: $0, length: 0), NSRange(location: $0, length: 2)] }
            + [-1, Int.min, Int.max / 2, Int.max].map { NSRange(location: 0, length: $0) }
        for (name, script) in scripts {
            let noSelection = typed(script) { $0.reportMissingSelectionRange = true }
            let noMarked = typed(script) { $0.reportMissingMarkedRange = true }
            let neither = typed(script) { $0.reportMissingSelectionRange = true; $0.reportMissingMarkedRange = true }
            for range in ranges {
                check(typed(script) { $0.reportedSelection = range } == noSelection, "impossible_selection_\(name)_\(range)")
                check(typed(script) { $0.reportedMarked = range } == noMarked, "impossible_marked_\(name)_\(range)")
                // 둘이 서로 맞는 거짓말(커서 = 조합 끝)도 같다. 넘쳐서 있을 수 있는 자리가 되면 견줄 것이 없다.
                let end = range.location &+ range.length
                guard !(0...Int.max / 4).contains(end) else { continue }
                check(typed(script) { $0.reportedMarked = range; $0.reportedSelection = NSRange(location: end, length: 0) } == neither,
                      "impossible_both_\(name)_\(range)")
            }
            check(impossibleReads == 0,"impossible_reads_\(name) \(impossibleReads)"); impossibleReads = 0
            result("impossible_ranges_\(name)",fresh().0,fresh().1)
        }
    }

    /// 2026-12-30 (#319): 입력칸을 떠나면 친 글자를 들고 있지 않는다 — 조합하던 글자는 확정하고 앞 낱말·숫자·되돌리기 짝은 비운다.
    static func nothingHeldAfterLeaving() {
        /// 컨트롤러와 조합기의 저장 값에서 글자를 모두 찾는다. 받는 앱(가짜 호스트)·진단 식별자·개인 사전은 친 글자가 아니다.
        func held(_ value: Any, _ depth: Int = 0) -> [String] {
            if let text = value as? String { return text.isEmpty ? [] : [text] }
            if let character = value as? Character { return [String(character)] }
            guard depth < 12 else { return [] }
            return Mirror(reflecting: value).children
                .filter { !["slashClient", "roundTripTrace", "personalDictionary"].contains($0.label ?? "") }
                .flatMap { held($0.value, depth + 1) }
        }
        let scripts: [(String, (HaneulInputController, ProbeClient) -> Void)] = [
            ("digits", { c,h in typeKeys("482913",c,h) }),
            ("digits_composing", { c,h in typeKeys("482913rk",c,h) }),
            ("hangul", { c,h in typeKeys("dkssud",c,h); press(c,h," ",code:49) }),
            ("composing", { c,h in typeKeys("dkssu",c,h) }),
            ("converted", { c,h in typeKeys("apple",c,h); press(c,h," ",code:49) }),
            ("reverted", { c,h in typeKeys("apple",c,h); press(c,h," ",code:49); shortcut(c,h) }),
            ("phonetic", { c,h in typeKeys("tkrhk",c,h); shortcut(c,h) }),
        ]
        for (name, script) in scripts {
            for leave in ["deactivate", "commit"] {
                let (c,h) = fresh(); script(c,h)
                check(!held(c).isEmpty, "held_before_leaving_\(name)") // 대조: 이 검사가 실제로 글자를 찾는다.
                if leave == "deactivate" { c.deactivateServer(h) } else { c.commitComposition(h) }
                check(held(c).isEmpty, "nothing_held_after_\(leave)_\(name) \(held(c))")
                result("nothing_held_\(leave)_\(name)",c,h)
            }
        }
    }

    /// 60번: `UI/UX`의 마지막 대문자 Shift를 떼기 전에 누른 스페이스도 `/` 영어를 끝낸다.
    static func reviewSlashShiftedSpace() {
        for key in RevertKey.allCases {
            for host in ["normal", "ghostty"] {
                for (script, tail, expected) in [("UI/UX", "elwkdls ", "UI/UX 디자인 "), ("web/API", "tjfwjd ", "web/API 설정 "), ("/HELP", "dkssud ", "/HELP 안녕 ")] {
                    let (c,h) = fresh(key: key); configure(h, as: host); h.setField(0,text:"")
                    for ch in script { if ch == "/" { press(c,h,"/",code:44) } else { typeKeys(String(ch),c,h) } }
                    check(!press(c,h," ",code:49,flags:.shift,gap:0.08),"slash_shift_space_forwarded_\(key.rawValue)_\(host)_\(script)")
                    check(!c.probeSlashActive,"slash_shift_space_ends_\(key.rawValue)_\(host)_\(script)")
                    typeScript(tail,c,h)
                    check(h.text == expected,"slash_shift_space_\(key.rawValue)_\(host)_\(script) \(h.text)")
                    result("slash_shift_space_\(key.rawValue)_\(host)_\(script)",c,h)
                }
            }
        }
        do { // 대조: Option·Control·Command가 든 스페이스는 지금처럼 앱에 넘기고 영어를 유지한다.
            for flags in [NSEvent.ModifierFlags.option, [.control, .shift], .command] {
                let (c,h) = fresh(); press(c,h,"/",code:44); typeKeys("go",c,h)
                check(!press(c,h," ",code:49,flags:flags,deliver:false) && c.probeSlashActive,"slash_other_space_keeps_\(flags.rawValue)")
                result("slash_other_space_\(flags.rawValue)",c,h)
            }
        }
    }

    /// 61번: 숫자 키가 글자가 아니라 선택이 되는 화면(`1. Yes / 2. No`)에서 고른 직후의 짧은 대답은 단위가 아니다.
    static func reviewMenuDigit() {
        let answers = [("d","ㅇ"), ("s","ㄴ"), ("g","ㅎ"), ("h","ㅗ"), ("mm","ㅡㅡ")]
        for host in ["normal", "ghostty", "unreadable", "noCaret", "redrawn"] {
            for (keys, answer) in answers {
                for (end, code) in [(" ", UInt16(49)), ("\n", 36), (".", 47)] {
                    let (c,h) = fresh(); h.setField(0,text:"1. Yes 2. No "); configure(h, as: host)
                    if host == "unreadable" { h.unreadable = true }
                    if host == "noCaret" { h.reportMissingSelectionRange = true }
                    check(!press(c,h,"1",code:18,deliver:false),"menu_digit_forwarded_\(host)_\(keys)")   // 앱이 선택으로 쓰고 글자는 넣지 않는다
                    if host == "redrawn" { h.setField(0,text:"> ") }
                    let before = h.text
                    typeKeys(keys,c,h); press(c,h,end,code:code)
                    check(h.text == before + answer + end,"menu_digit_\(host)_\(keys)_\(code) \(h.text.debugDescription)")
                    result("menu_digit_\(host)_\(keys)_\(code)",c,h)
                }
            }
            do { // 고른 뒤 스페이스를 먼저 쳐도 같다.
                let (c,h) = fresh(); h.setField(0,text:"1. Yes "); configure(h, as: host)
                if host == "unreadable" { h.unreadable = true }
                if host == "noCaret" { h.reportMissingSelectionRange = true }
                press(c,h,"2",code:19,deliver:false); if host == "redrawn" { h.setField(0,text:"> ") }
                let before = h.text
                typeScript(" d ",c,h)
                check(h.text == before + " ㅇ ","menu_digit_spaced_\(host) \(h.text.debugDescription)")
                result("menu_digit_spaced_\(host)",c,h)
            }
        }
        // 대조: 숫자가 글자로 들어간 것이 확인되면 지금처럼 단위로 바꾼다.
        for host in ["normal", "late", "preserve", "lateCaret", "rejected"] {
            for script in ["3d ", "5s ", "3g ", "1h ", "8mm ", "3 d ", "5 s ", "8 mm ", "1.5s ", "3dp "] {
                let (c,h) = fresh(); configure(h, as: host); h.setField(0,text:"앞말 "); typeScript(script,c,h)
                let expected = script == "3dp " ? "3에 " : script
                check(h.text == "앞말 " + expected,"typed_quantity_\(host)_\(script) \(h.text.debugDescription)")
                result("typed_quantity_\(host)_\(script)",c,h)
            }
            do { // 고른 글자 위에 쳐도 숫자가 그 자리를 대신한 것을 안다.
                let (c,h) = fresh(); configure(h, as: host); h.setField(0,text:"앞 xx 뒤"); h.selection = NSRange(location: 2, length: 2)
                typeScript("5s",c,h); press(c,h,",",code:43)
                check(h.text == "앞 5s, 뒤","typed_quantity_over_selection_\(host) \(h.text.debugDescription)")
                result("typed_quantity_over_selection_\(host)",c,h)
            }
        }
        // 대조: 커서를 믿을 수 없는 앱에서도 두 자리 이상이나 대답으로 쓰지 않는 단위는 그대로 바꾼다.
        for script in ["10g ", "35mm ", "10s ", "24h ", "1.5s ", "5kg ", "5m ", "2t ", "1l ", "3GB ", "10 mm "] {
            let (c,h) = fresh(); configure(h, as: "ghostty"); typeScript(script,c,h)
            check(h.text == script,"frozen_quantity_\(script) \(h.text.debugDescription)")
            result("frozen_quantity_\(script)",c,h)
        }
        do { // 개인 사전에 직접 넣은 이름은 그대로 따른다.
            let (c,h) = fresh(); probeDefaults.set(["3d"], forKey: PersonalDictionary.Keys.force); configure(h, as: "ghostty")
            typeScript("3d ",c,h); check(h.text == "3d ","frozen_quantity_personal \(h.text)")
            result("frozen_quantity_personal",c,h)
        }
    }

    /// 57번: 커서 앞뒤를 일부만 들고 있어 긴 요청을 잘라 주는 앱(크로미움)에서도 ABC로 친 영어 문맥을 읽는다.
    static func reviewLongLeftContext() {
        for count in [30, 90, 100, 150, 400] {
            let (c,h) = fresh(); h.readableAroundCaret = 100
            h.setField(0,text:String(repeating: "가", count: count) + " want ")
            typeScript("to ",c,h)
            check(h.text.hasSuffix(" want to "),"long_left_context_\(count) \(h.text.suffix(10))")
            result("long_left_context_\(count)",c,h)
        }
    }

    /// 55번: 자동으로 바뀌지 않은 낱말을 단축키로 바꾸면 친 대소문자가 그대로 나온다.
    static func reviewTypedCase() {
        for (script, hangul, english) in [("Haneum ", "ㅗ무뎌ㅡ ", "Haneum "), ("Haneum.", "ㅗ무뎌ㅡ.", "Haneum."), ("Haneum. ", "ㅗ무뎌ㅡ. ", "Haneum. "),
                                          ("HANEUM ", "ㅗ무뗘ㅡ ", "HANEUM "), ("haneum ", "ㅗ무뎌ㅡ ", "haneum "), ("M5 ", "ㅡ5 ", "M5 "), ("M55 ", "ㅡ55 ", "M55 "),
                                          ("5Haneum ", "5ㅗ무뎌ㅡ ", "5Haneum "), ("Haneum's ", "ㅗ무뎌ㅡ'ㄴ ", "Haneum's "), ("hAnEum ", "ㅗ무뗘ㅡ ", "hAnEum ")] {
            for host in ["normal", "preserve", "late"] {
                let (c,h) = fresh(); configure(h, as: host); h.setField(0,text:"앞말 ")
                typeScript(script,c,h)
                check(h.text == "앞말 " + hangul,"typed_case_precondition_\(host)_\(script) \(h.text)")
                shiftSpace(c,h)
                check(h.text == "앞말 " + english,"typed_case_\(host)_\(script) \(h.text)")
                shiftSpace(c,h)
                check(h.text == "앞말 " + hangul,"typed_case_back_\(host)_\(script) \(h.text)")
                shiftSpace(c,h)
                check(h.text == "앞말 " + english,"typed_case_again_\(host)_\(script) \(h.text)")
                result("typed_case_\(host)_\(script)",c,h)
            }
        }
        do { // 자동 변환을 꺼도 같다.
            let (c,h) = fresh(); probeDefaults.set(false, forKey: "haneul.autoEnglishEnabled")
            typeScript("Google ",c,h); shiftSpace(c,h)
            check(h.text == "Google ","typed_case_auto_off \(h.text)")
            result("typed_case_auto_off",c,h)
        }
        do { // 뒤에 붙은 스페이스를 지우고 눌러도 같다. 낱말까지 지웠으면 남은 글자를 지금처럼 푼다.
            let (c,h) = fresh(); typeScript("Haneum ",c,h); backspace(c,h); shiftSpace(c,h)
            check(h.text == "Haneum","typed_case_after_delete \(h.text)")
            result("typed_case_after_delete",c,h)
            let (d,g) = fresh(); typeScript("Haneum ",d,g); backspace(d,g,times: 2); shiftSpace(d,g)
            check(g.text == "haneu","typed_case_part_deleted \(g.text)")
            result("typed_case_part_deleted",d,g)
        }
        do { // 대조: 다음 낱말을 쳤거나 입력칸이 바뀌었으면 기억하지 않는다.
            let (c,h) = fresh(); typeScript("Haneum dkssud ",c,h); shiftSpace(c,h)
            check(h.text == "ㅗ무뎌ㅡ dkssud ","typed_case_next_word \(h.text)")
            result("typed_case_next_word",c,h)
            let (d,g) = fresh(); typeScript("Haneum ",d,g); d.deactivateServer(g); d.activateServer(g); shiftSpace(d,g)
            check(g.text == "haneum ","typed_case_new_session \(g.text)")
            result("typed_case_new_session",d,g)
        }
    }

    /// 58번: 조사 미리보기에서 한글 원문을 골라 Space로 확정한 뒤에도 단축키가 미리보기 글자로 바꾼다.
    static func reviewKeptOriginalRoundTrip() {
        for (keys, hangul, mixed) in [("githubfh","햐소ㅕㅠ로","github로"), ("a24dptj","ㅁ24에서","a24에서"), ("16GBdp","16휴에","16GB에")] {
            for host in ["normal", "preserve", "late"] {
                let (c,h) = fresh(); configure(h, as: host)
                typeScript(keys,c,h); shiftSpace(c,h); press(c,h," ",code:49)
                check(h.text == hangul + " ","kept_original_precondition_\(host)_\(keys) \(h.text)")
                shiftSpace(c,h)
                check(h.text == mixed + " ","kept_original_toggle_\(host)_\(keys) \(h.text)")
                shiftSpace(c,h)
                check(h.text == hangul + " ","kept_original_back_\(host)_\(keys) \(h.text)")
                typeKeys("rk",c,h)
                check(RecentReverts.load(from: probeDefaults).entries.isEmpty,"kept_original_no_record_\(host)_\(keys)")
                check(c.probeComposer.lastEnglishWord == nil,"kept_original_no_context_\(host)_\(keys)")
                result("kept_original_\(host)_\(keys)",c,h)
            }
        }
        do { // 대조: 클릭·단축키로 확정한 것은 지금처럼 쌍을 남기지 않는다.
            let (c,h) = fresh(); typeKeys("githubfh",c,h); c.commitComposition(h)
            check(c.probeComposer.lastConversion == nil,"kept_original_passive_no_pair")
            result("kept_original_passive",c,h)
        }
    }

    /// 59번: 단축키를 길게 눌러 키가 반복돼도 낱말은 한 번만 바뀐다. 스페이스로 나간 단축키의 반복은 스페이스다.
    static func reviewHeldShortcut() {
        for key in RevertKey.allCases {
            let flags = NSEvent.ModifierFlags(rawValue: key.requiredModifiers.rawValue)
            func hold(_ c: HaneulInputController, _ h: ProbeClient, repeats: Int = 7) {
                press(c,h," ",code:49,flags:flags)
                for index in 0..<repeats { press(c,h," ",code:49,flags:flags,gap:index == 0 ? 0.3 : 0.05,repeating:true) }
            }
            for host in ["normal", "preserve", "late", "rejected"] {
                for (script, shown) in [("tkrhk", "apple"), ("tkrhk ", "apple "), ("apple ", "메ㅔㅣㄷ "), ("dkssud ", "dkssud ")] {
                    if host == "rejected", script.hasSuffix(" ") { continue }
                    let (c,h) = fresh(key: key); configure(h, as: host); typeScript(script,c,h)
                    hold(c,h)
                    check(h.text == shown,"held_\(key.rawValue)_\(host)_\(script) \(h.text)")
                    let back = script == "apple " ? "apple " : script == "dkssud " ? "안녕 " : "사과" + (script.hasSuffix(" ") ? " " : "")
                    if host != "rejected" {
                        press(c,h," ",code:49,flags:flags)
                        check(h.text == back,"held_then_press_\(key.rawValue)_\(host)_\(script) \(h.text)")
                    }
                    result("held_\(key.rawValue)_\(host)_\(script)",c,h)
                }
            }
            do { // 바꿀 낱말이 없어 스페이스로 나간 단축키는 길게 눌러도 스페이스가 이어진다.
                let (c,h) = fresh(key: key); typeKeys("dkssud",c,h); hold(c,h,repeats:2)
                check(h.text == "안녕   ","held_space_\(key.rawValue) \(h.text.debugDescription)")
                let (d,g) = fresh(key: key); typeKeys("apple",d,g); hold(d,g,repeats:2)
                check(g.text == "apple   ","held_space_after_auto_\(key.rawValue) \(g.text.debugDescription)")
                result("held_space_\(key.rawValue)",d,g)
            }
            do { // 조사 미리보기도 한 번만 뒤집는다.
                let (c,h) = fresh(key: key); typeKeys("githubfh",c,h); hold(c,h)
                check(h.text == "햐소ㅕㅠ로","held_preview_\(key.rawValue) \(h.text)")
                result("held_preview_\(key.rawValue)",c,h)
            }
        }
        do { // 길게 누르다 Shift를 먼저 떼면 반복이 보통 스페이스로 온다 — 같은 누름이라 이것도 넣지 않는다. 새로 누른 스페이스는 넣는다.
            let (c,h) = fresh(); typeScript("tkrhk",c,h); shiftSpace(c,h)
            for _ in 0..<3 { press(c,h," ",code:49,gap:0.1,repeating:true) }
            check(h.text == "apple","held_shift_released \(h.text.debugDescription)")
            press(c,h," ",code:49)
            check(h.text == "apple ","held_shift_released_then_space \(h.text.debugDescription)")
            for _ in 0..<2 { press(c,h," ",code:49,gap:0.1,repeating:true) }
            check(h.text == "apple   ","plain_space_repeats \(h.text.debugDescription)")
            result("held_shift_released",c,h)
        }
        do { // 대조: 길게 누른 뒤에도 붙여 친 낱말의 커서 자리 기억이 남는다.
            let (c,h) = fresh(); h.setField(0,text:"API"); typeScript("apple ",c,h)
            check(h.text == "APIapple ","held_anchor_precondition \(h.text)")
            shiftSpace(c,h); shiftSpace(c,h,gap:0.3,repeating:true); shiftSpace(c,h)
            check(h.text == "APIapple ","held_anchor \(h.text)")
            result("held_anchor",c,h)
        }
    }

    /// 51번: Option·Control이 든 변환 단축키로 바꿀 것이 없으면 보통 스페이스다. 앱에 넘기면 Option+Space가 U+00A0을 넣는다.
    static func reviewOptionShortcut() {
        for key in [RevertKey.optionSpace, .optionShiftSpace, .controlShiftSpace] {
            let flags = NSEvent.ModifierFlags(rawValue: key.requiredModifiers.rawValue)
            /// 실제 앱처럼: 입력기가 먹지 않으면 앱이 그 키의 글자를 넣는다(Option이 들면 U+00A0, Control이 들면 아무것도 안 들어간다).
            func pressKey(_ c: HaneulInputController, _ h: ProbeClient, capsLock: Bool = false) -> Bool {
                let typed = key == .controlShiftSpace ? " " : "\u{A0}"
                let handled = press(c,h,typed,code:49,flags:capsLock ? flags.union(.capsLock) : flags,deliver:false)
                if !handled, key != .controlShiftSpace { h.insertText(typed, replacementRange: NSRange(location: NSNotFound, length: 0)) }
                return handled
            }
            for (keys, before, expected) in [("apple","","apple "), ("dkssud","","안녕 "), ("rkskek","앞말 ","앞말 가나다 "), ("","",""), ("","앞말 ","")] {
                for capsLock in [false, true] {
                    let (c,h) = fresh(key: key); h.setField(0,text:before); typeKeys(keys,c,h)
                    let handled = pressKey(c,h,capsLock:capsLock)
                    // 빈 NSTextView 칸은 Shift+Space와 같이 키를 삼킨다(커서 앞을 못 읽는 앱과 구분되지 않는다 — 오너 판단 대기, #173 F-5).
                    let want = keys.isEmpty ? (before.isEmpty && !h.nsTextView ? " " : nil) : expected
                    if let want { check(handled && h.text == want,"option_shortcut_\(key.rawValue)_\(keys)_\(before)_\(capsLock) \(h.text.debugDescription)") }
                    check(!h.text.contains("\u{A0}"),"option_shortcut_no_nbsp_\(key.rawValue)_\(keys)_\(before)_\(capsLock)")
                    result("option_shortcut_\(key.rawValue)_\(keys)_\(before)_\(capsLock)",c,h)
                }
            }
            do { // 스페이스로 끝낸 것과 같다: 영어 문맥이 이어지고, 다시 누르면 방금 바뀐 낱말을 되돌린다.
                let (c,h) = fresh(key: key); typeKeys("want",c,h); _ = pressKey(c,h); typeKeys("to",c,h); press(c,h," ",code:49)
                check(h.text == "want to ","option_shortcut_context_\(key.rawValue) \(h.text)")
                result("option_shortcut_context_\(key.rawValue)",c,h)
                let (d,g) = fresh(key: key); typeKeys("apple",d,g); _ = pressKey(d,g); _ = pressKey(d,g)
                check(g.text == "메ㅔㅣㄷ ","option_shortcut_then_revert_\(key.rawValue) \(g.text)")
                result("option_shortcut_then_revert_\(key.rawValue)",d,g)
            }
            do { // 대조: 등록 낱말·확정된 낱말은 지금처럼 바꾼다.
                let (c,h) = fresh(key: key); typeOriginal(c,h); check(pressKey(c,h) && h.text == "apple","option_shortcut_registered_\(key.rawValue) \(h.text)")
                result("option_shortcut_registered_\(key.rawValue)",c,h)
            }
            do { // 대조: 보안 입력에서는 키를 그대로 넘긴다.
                let (c,h) = fresh(key: key); typeKeys("rk",c,h); secureInput = true
                check(!press(c,h," ",code:49,flags:flags,deliver:false) && h.text == "가","option_shortcut_secure_\(key.rawValue) \(h.text)")
                result("option_shortcut_secure_\(key.rawValue)",c,h)
            }
            do { // 확정하는 사이 세션이 바뀌면 스페이스를 넣지 않는다.
                let (c,h) = fresh(key: key); typeKeys("dkssud",c,h)
                h.afterInsert = { h.afterInsert = nil; c.deactivateServer(h) }
                _ = press(c,h," ",code:49,flags:flags,deliver:false)
                check(h.text == "안녕","option_shortcut_session_change_\(key.rawValue) \(h.text)")
                result("option_shortcut_session_change_\(key.rawValue)",c,h)
            }
        }
        do { // 대조: 고르지 않은 Option+Space는 지금처럼 앱에 넘긴다(조합은 보이던 그대로 확정).
            let (c,h) = fresh(); typeKeys("apple",c,h)
            check(!press(c,h,"\u{A0}",code:49,flags:.option) && h.text == "메ㅔㅣㄷ\u{A0}","option_space_not_chosen \(h.text)")
            result("option_space_not_chosen",c,h)
        }
        do { // Shift+Space에 Fn이 함께 잡혀도 보통 스페이스처럼 확정한다.
            let (c,h) = fresh(); typeKeys("apple",c,h); press(c,h," ",code:49,flags:[.shift,.function])
            check(h.text == "apple ","fn_shift_space_active \(h.text)")
            result("fn_shift_space_active",c,h)
        }
    }

    /// 52번: 교체를 늦게 반영하는 앱에서 영어로 되바꾼 뒤 다른 곳을 클릭하면 옛 영어 문맥이 따라가지 않는다.
    static func reviewDeferredToggleMovedCaret() {
        for preserve in [false, true] {
            for (moved, expected) in [(true, "새 want "), (false, "want to ")] {
                let (c,h) = fresh(); h.setField(0,text:"")
                typeKeys("want",c,h); press(c,h," ",code:49)
                h.delayReplacementReadback = true; h.preserveTrailingCaret = preserve
                shiftSpace(c,h); shiftSpace(c,h)
                check(h.text == "want ","deferred_moved_precondition_\(preserve)_\(moved)")
                h.selection = NSRange(location: moved ? 0 : 5, length: 0)
                typeKeys("to",c,h); press(c,h," ",code:49)
                check(h.text == expected,"deferred_moved_caret_\(preserve)_\(moved) \(h.text)")
                result("deferred_moved_caret_\(preserve)_\(moved)",c,h)
            }
        }
        do { // 거부하는 앱에서 되돌리려다 실패한 뒤 다른 곳을 클릭해도 같다.
            let (c,h) = fresh(); h.rejectReplacement = true
            typeKeys("want",c,h); press(c,h," ",code:49); shiftSpace(c,h)
            h.selection = NSRange(location: 0, length: 0); typeKeys("to",c,h); press(c,h," ",code:49)
            check(h.text == "새 want ","deferred_moved_rejected \(h.text)")
            result("deferred_moved_rejected",c,h)
        }
        do { // 한글로 되돌린 것이 확인되면 커서가 옮겨졌어도 최근 되돌림에는 남긴다.
            let (c,h) = fresh(); typeKeys("want",c,h); press(c,h," ",code:49)
            h.delayReplacementReadback = true; shiftSpace(c,h)
            h.selection = NSRange(location: 0, length: 0); typeKeys("rk",c,h)
            check(RecentReverts.load(from: probeDefaults).entries.count == 1,"deferred_moved_still_recorded")
            result("deferred_moved_recorded",c,h)
        }
        do { // 커서를 알려 주지 않으면 지금처럼 문맥을 살린다.
            let (c,h) = fresh(); typeKeys("want",c,h); press(c,h," ",code:49)
            h.delayReplacementReadback = true; h.preserveTrailingCaret = true; shiftSpace(c,h); shiftSpace(c,h)
            h.reportMissingSelectionRange = true; typeKeys("to",c,h); press(c,h," ",code:49)
            check(h.text == "want to ","deferred_unknown_caret \(h.text)")
            result("deferred_unknown_caret",c,h)
        }
    }

    /// 실제 앱처럼 지운다: 조합기가 흡수하지 않으면 앱이 커서 앞 한 글자를 지운다.
    static func backspace(_ c: HaneulInputController, _ h: ProbeClient, times: Int = 1) {
        for _ in 0..<times where !press(c,h,"\u{7f}",code:51,deliver:false) && h.selection.location > 0 {
            h.insertText("", replacementRange: NSRange(location: h.selection.location - 1, length: 1))
        }
    }

    /// 30번: 확정한 낱말의 뒤 음절만 지우고 다시 친 조각은 왼쪽 한글에 이어지는 말이다 — 멀쩡한 한글이면 영어로 바꾸지 않는다.
    static func reviewRetypedTail() {
        // (먼저 확정한 낱말의 키열, 지울 글자 수(띄어쓰기 포함), 다시 친 키열, 화면)
        for (first, count, retyped, expected) in [
            ("shfprk", 3, "fork", "노래가 "), ("whswprk", 3, "work", "존재가 "), ("zjaltdmf", 3, "altdmf", "커밋을 "),
            ("ahfmsms", 3, "fmsms", "모르는 "), ("zjaltdmf", 3, "alt", "커밋 "), ("dksrud", 2, "rud", "안경 "), ("gksrmf", 2, "rmf", "한글 "),
            // 대조: 깨진 한글은 지금처럼 바뀐다(띄어쓰기를 지우고 영어를 붙여 치는 경우).
            ("dkssud", 1, "apple", "안녕apple "), ("dkssud", 1, "githubfmf", "안녕github를 "), ("dkssud", 1, "a24", "안녕a24 "),
            // 대조: 왼쪽이 한글이 아니면 지금처럼 바뀐다.
            ("dkssud", 3, "work", "work ")] {
            let (c,h) = fresh()
            typeScript(first + " ",c,h); backspace(c,h,times:count); typeScript(retyped,c,h)
            let shown = h.text
            press(c,h," ",code:49)
            check(h.text == expected,"retyped_tail_\(first)_\(count)_\(retyped) \(h.text)")
            if retyped != "apple", retyped != "a24" {
                check(shown + " " == expected || expected == "work ","retyped_tail_preview_\(first)_\(retyped) \(shown)")
            }
            typeScript("work ",c,h)
            check(h.text == expected + "work ","retyped_tail_next_word_\(first)_\(retyped) \(h.text)")
            result("retyped_tail_\(first)_\(count)_\(retyped)",c,h)
        }
        do { // 대조: 지우지 않고 띄어 친 낱말, 지운 뒤 띄어 친 낱말은 새 낱말이다.
            let (c,h) = fresh(); typeScript("shfprk ",c,h); backspace(c,h); typeScript(" work ",c,h)
            check(h.text == "노레가 work ","retyped_tail_spaced \(h.text)")
            result("retyped_tail_spaced",c,h)
        }
        do { // 치다가 다 지우고 다시 쳐도 여전히 왼쪽 한글에 이어진다.
            let (c,h) = fresh(); typeScript("shfprk ",c,h); backspace(c,h,times:3)
            typeScript("fk",c,h); backspace(c,h,times:2); typeScript("fork ",c,h)
            check(h.text == "노래가 ","retyped_tail_twice \(h.text)")
            result("retyped_tail_twice",c,h)
        }
        do { // 읽는 것은 지운 바로 다음 글자에서 커서 앞 한 글자뿐이다.
            let (c,h) = fresh(); typeScript("shfprk ",c,h); backspace(c,h,times:3)
            h.readLengths = []; typeScript("fo",c,h)
            check(h.readLengths == [1],"retyped_tail_reads_one \(h.readLengths)")
            h.readLengths = []; typeScript("rk",c,h)
            check(h.readLengths.isEmpty,"retyped_tail_reads_once \(h.readLengths)")
            result("retyped_tail_reads",c,h)
        }
        do { // 자동 변환을 껐으면 읽지 않는다. 읽지 못하는 앱에서는 지금처럼 동작한다.
            let (c,h) = fresh(); probeDefaults.set(false, forKey: "haneul.autoEnglishEnabled")
            typeScript("shfprk ",c,h); backspace(c,h,times:3); h.readLengths = []; typeScript("fork ",c,h)
            check(h.readLengths.isEmpty && h.text == "노래가 ","retyped_tail_auto_off \(h.text) \(h.readLengths)")
            result("retyped_tail_auto_off",c,h)
            let (d,g) = fresh(); typeScript("shfprk ",d,g); backspace(d,g,times:3); g.unreadable = true; typeScript("work ",d,g)
            check(g.text == "노work ","retyped_tail_unreadable \(g.text)")
            result("retyped_tail_unreadable",d,g)
        }
        do { // 읽는 사이 보안 입력이 켜지면 그 키는 그대로 넘긴다.
            let (c,h) = fresh(); typeScript("shfprk ",c,h); backspace(c,h,times:3)
            h.beforeSelection = { secureInput = true }
            check(!press(c,h,"f",code:3) && h.text == "노f","retyped_tail_secure \(h.text)")
            h.beforeSelection = nil
            result("retyped_tail_secure",c,h)
        }
        do { // 사용자가 직접 누른 변환 단축키는 막지 않는다.
            let (c,h) = fresh(); typeScript("shfprk ",c,h); backspace(c,h,times:3); typeScript("fork ",c,h)
            shiftSpace(c,h)
            check(h.text != "노래가 ","retyped_tail_shortcut_still_works \(h.text)")
            result("retyped_tail_shortcut",c,h)
        }
    }

    /// 두벌식 키열 그대로 친다. `'`·숫자·`.`·스페이스도 그 키로 친다.
    static func typeScript(_ script: String, _ c: HaneulInputController, _ h: ProbeClient) {
        let digits: [Character: UInt16] = ["0":29,"1":18,"2":19,"3":20,"4":21,"5":23,"6":22,"7":26,"8":28,"9":25]
        for ch in script {
            if let code = digits[ch] { press(c,h,String(ch),code:code) }
            else if ch == "'" { press(c,h,"'",code:39) }
            else if ch == "." { press(c,h,".",code:47) }
            else if ch == " " { press(c,h," ",code:49) }
            else if ch == "⌫" { press(c,h,"\u{8}",code:51) }
            else { typeKeys(String(ch),c,h) }
        }
    }

    /// 25·56번: 작은따옴표로 감싼 단위·이름·영어+조사와, 따옴표 뒤에 조사를 붙인 낱말.
    static func reviewClosingQuote() {
        // (친 키열, Space로 확정한 화면, Shift+Space로 되돌린 화면). 섞인 낱말(`gpt가`)은 따옴표·마침표로 끝내면 원래 되돌리기 대상이 아니다
        // (`"github에"`와 같다) — 그런 줄은 되돌린 화면을 비워 둔다.
        for (script, expected, reverted) in [
            ("'16GB'", "'16GB' ", "'16휴' "), ("'35mm'", "'35mm' ", "'35ㅡㅡ' "), ("'1.5kg'", "'1.5kg' ", ""),
            ("'A24'", "'A24' ", "'ㅁ24' "), ("'T800'", "'T800' ", "'ㅆ800' "), ("'800T'", "'800T' ", "'800ㅆ' "),
            ("'10apple'", "'10apple' ", "'10메ㅔㅣㄷ' "),
            ("'gptrk'", "'gpt가' ", ""), ("'diskdl'", "'disk이' ", ""), ("'cmdhk'", "'cm와' ", ""),
            ("'16GBdp'", "'16GB에' ", ""), ("'a24dptj'", "'a24에서' ", ""),
            ("dkssud'apple", "안녕'apple ", "안녕'메ㅔㅣㄷ "), ("dkssud'apple'", "안녕'apple' ", ""),
            ("dkssud'githubfmf", "안녕'github를 ", "안녕'햐소ㅕㅠ를 "),
            ("'work'fmf", "'work'를 ", "'재가'를 "), ("'goal'sms", "'goal'는 ", "'해미'는 ")] {
            let (c,h) = fresh()
            typeScript(script + " ",c,h)
            check(h.text == expected,"closing_quote_\(script) \(h.text)")
            check(c.probeComposer.lastEnglishWord == nil,"closing_quote_no_context_\(script)")
            if !reverted.isEmpty {
                shiftSpace(c,h)
                check(h.text == reverted,"closing_quote_reverted_\(script) \(h.text)")
                shiftSpace(c,h)
                check(h.text == expected,"closing_quote_round_trip_\(script) \(h.text)")
            }
            result("closing_quote_\(script)",c,h)
        }
        // 대조: 축약형·소유격, 한국어 뒤 조사, 여는 따옴표는 그대로다.
        for (script, expected) in [("I'm ", "I'm "), ("don't ", "don't "), ("apple's ", "apple's "), ("work's ", "work's "), ("students' ", "students' "),
                                   ("'apple' ", "'apple' "), ("'githubfh' ", "'github로' "), ("dkssud'gktpdy ", "안녕'하세요 "),
                                   ("'tjdnf'dms ", "'서울'은 "), ("'tjdnf'sms ", "'서울'는 "), ("'tjdnf'zz ", "'서울'ㅋㅋ "), ("'tjdnf'bb ", "'서울'ㅠㅠ "),
                                   ("'tjdnf'dlfksms ", "'서울'이라는 "), ("rks'⌫k ", "가나 "), ("a2'⌫k ", "ㅁ2ㅏ "), ("3'5 ", "3'5 "),
                                   ("'dkssud' ", "'안녕' "), ("'3tl' ", "'3시' "), ("'10dnjs' ", "'10원' "), ("apple'gktpdy ", "apple'하세요 ")] {
            let (c,h) = fresh(); typeScript(script,c,h)
            check(h.text == expected,"closing_quote_control_\(script) \(h.text)")
            result("closing_quote_control_\(script)",c,h)
        }
        // 영어 문맥: 한글 뒤 여는 따옴표의 뒤 조각은 앞의 영어와 이어지지 않는다.
        do {
            let (c,h) = fresh(); typeScript("apple dkssud'go ",c,h)
            check(h.text == "apple 안녕'해 ","closing_quote_tail_no_context \(h.text)")
            result("closing_quote_tail_no_context",c,h)
        }
        // 개인 사전: 따옴표가 든 항목은 끝까지 한 낱말로 보고, 금지는 그대로 지킨다.
        for (force, block, script, expected) in [(["a24's"], [], "a24's ", "a24's "), ([], ["a24's"], "a24's ", "ㅁ24'ㄴ "), ([], ["a24"], "'a24' ", "'ㅁ24' "),
                                                 ([], ["gb"], "'16gb' ", "'16휴' "), ([], ["github"], "dkssud'githubfmf ", "안녕'햐소ㅕㅠ를 "),
                                                 ([], ["apple"], "dkssud'apple ", "안녕'메ㅔㅣㄷ ")] as [([String],[String],String,String)] {
            let (c,h) = fresh()
            probeDefaults.set(force, forKey: PersonalDictionary.Keys.force); probeDefaults.set(block, forKey: PersonalDictionary.Keys.block)
            typeScript(script,c,h)
            check(h.text == expected,"closing_quote_personal_\(script)_\(force)\(block) \(h.text)")
            result("closing_quote_personal_\(script)",c,h)
        }
        do { // 자동 변환을 끄면 전과 같이 그대로 남는다.
            let (c,h) = fresh(); probeDefaults.set(false, forKey: "haneul.autoEnglishEnabled")
            typeScript("'16GB' ",c,h)
            check(h.text == "'16휴' ","closing_quote_auto_off \(h.text)")
            result("closing_quote_auto_off",c,h)
        }
    }

    /// 앱 종류를 흉내 낸 가짜 호스트. 이름은 시험 기록에만 쓴다.
    static let reviewHosts = ["normal", "late", "preserve", "lateCaret", "clearIdleMark"]
    static func configure(_ h: ProbeClient, as host: String) {
        switch host {
        case "late": h.delayReplacementReadback = true          // 교체 직후 같은 키 안에서는 옛 글자를 돌려준다(노션형)
        case "preserve": h.preserveTrailingCaret = true         // 교체 뒤 커서를 뒤 경계 뒤에 둔다(NSTextView형)
        case "lateCaret": h.lateSelectionAfterInsert = true     // 넣은 직후 같은 키 안에서는 옛 커서를 준다(크로미움형 가정)
        case "clearIdleMark": h.clearIdleMark = true            // 조합이 없을 때 늘 {NSNotFound, 0}을 준다(2026-12-30 #328)
        case "rejected": h.rejectReplacement = true             // 범위 교체를 조용히 무시한다(Terminal.app형)
        case "ghostty": h.unreadable = true; h.frozenSelection = true
        default: break
        }
    }
    @discardableResult static func shiftSpace(_ c: HaneulInputController, _ h: ProbeClient, gap: TimeInterval = 1,
                                              repeating: Bool = false) -> Bool {
        press(c,h," ",code:49,flags:.shift,gap:gap,repeating:repeating)
    }
    /// Shift를 누른 채 이어 친 키. 글자는 두벌식 키, 나머지는 기호 키다.
    @discardableResult static func shifted(_ text: String, _ c: HaneulInputController, _ h: ProbeClient, gap: TimeInterval = 0.12) -> Bool {
        let marks: [String: UInt16] = ["(":25,")":29,"\"":39,"?":44,"!":18,"{":33,"}":30,"<":43,">":47,"@":19,"#":20,"$":21,"&":26,
            ":":41,"~":50,"%":23,"+":24,"_":27]
        return press(c,h,text,code:marks[text] ?? keyCode(text),flags:.shift,gap:gap)
    }

    /// 4번: 다음 글자(ㅃ·`(`)의 Shift를 스페이스보다 먼저 누르면 그 스페이스는 변환 단축키가 아니라 띄어쓰기다.
    /// 누르는 순간에는 알 수 없어 일단 바꾸고, 0.35초 안에 Shift 글자가 이어지면 되돌리고 스페이스를 넣는다.
    static func reviewEarlyShift() {
        for host in reviewHosts {
            // 조합 중인 등록 낱말
            for (next, rest, shown) in [("Q","kd","빵"), ("T","kfka","싸람"), ("(","rk","(가"), ("\"","rk","\"가"), ("@","rk","@가"), ("A","pple","")] {
                let (c,h) = fresh(); configure(h, as: host); h.setField(0,text:"앞말 ")
                typeOriginal(c,h); shiftSpace(c,h)
                check(h.text == "앞말 apple","early_shift_precondition_\(host)_\(next)")
                shifted(next,c,h); typeKeys(rest,c,h)
                if next == "A" { press(c,h," ",code:49) }
                check(h.text == "앞말 사과 " + (next == "A" ? "Apple " : shown),"early_shift_composing_\(host)_\(next) \(h.text)")
                result("early_shift_composing_\(host)_\(next)",c,h)
            }
            // 이미 확정된 앞 낱말(문장부호 뒤). 등록 낱말·자판 변환·자동 변환 쌍
            for (keys, mark, code, expected) in [("dkssud",".",UInt16(47),"안녕. 또"), ("tkrhk",",",43,"사과, 또"), ("apple",",",43,"apple, 또"),
                                                 ("apple",".",47,"apple. 또")] {
                let (c,h) = fresh(); configure(h, as: host); h.setField(0,text:"앞말 ")
                typeKeys(keys,c,h); press(c,h,mark,code:code); shiftSpace(c,h)
                shifted("E",c,h); typeKeys("h",c,h)
                check(h.text == "앞말 " + expected,"early_shift_committed_\(host)_\(keys)\(mark) \(h.text)")
                check(RecentReverts.load(from: probeDefaults).entries.isEmpty,"early_shift_no_revert_record_\(host)_\(keys)\(mark)")
                result("early_shift_committed_\(host)_\(keys)\(mark)",c,h)
            }
            do { // 되돌린 뒤 영어 문맥도 보통 스페이스와 같다: `apple, ` 뒤의 내는 so다.
                let (c,h) = fresh(); configure(h, as: host)
                typeKeys("apple",c,h); press(c,h,",",code:43); shiftSpace(c,h)
                shifted("S",c,h); typeKeys("o",c,h); press(c,h," ",code:49)
                check(h.text == "apple, So ","early_shift_context_\(host) \(h.text)")
                result("early_shift_context_\(host)",c,h)
            }
            do { // 조사 미리보기가 보일 때
                let (c,h) = fresh(); configure(h, as: host)
                typeKeys("githubdp",c,h); check(h.text == "github에","early_shift_preview_precondition_\(host)")
                shiftSpace(c,h); shifted("E",c,h); typeKeys("h",c,h)
                check(h.text == "github에 또","early_shift_preview_\(host) \(h.text)")
                result("early_shift_preview_\(host)",c,h)
            }
            // 대조: 0.35초가 지났거나 끝내는 기호면 일부러 바꾼 것이다.
            for (next, gap, expected) in [("Q",0.36,"appleㅃ"), ("?",0.1,"apple?"), ("!",0.1,"apple!"), (")",0.1,"apple)"), (":",0.1,"apple:"), ("%",0.1,"apple%")] {
                let (c,h) = fresh(); configure(h, as: host)
                typeOriginal(c,h); shiftSpace(c,h); shifted(next,c,h,gap:gap)
                check(h.text == expected,"early_shift_deliberate_\(host)_\(next)_\(gap) \(h.text)")
                result("early_shift_deliberate_\(host)_\(next)_\(gap)",c,h)
            }
            do { // 대조: 따옴표 안의 낱말을 바꾸고 닫는 따옴표를 이어 친 것
                let (c,h) = fresh(); configure(h, as: host)
                shifted("\"",c,h); typeOriginal(c,h); shiftSpace(c,h); shifted("\"",c,h)
                check(h.text == "\"apple\"","early_shift_closing_quote_\(host) \(h.text)")
                result("early_shift_closing_quote_\(host)",c,h)
            }
            for (keys, before, after) in [("apple","apple ","메ㅔㅣㄷ 또"), ("tkrhk","사과 ","apple 또")] { // 대조: 이미 띄어 쓴 낱말은 일부러 바꾼 것이다.
                let (c,h) = fresh(); configure(h, as: host)
                typeKeys(keys,c,h); press(c,h," ",code:49); check(h.text == before,"early_shift_spaced_precondition_\(host)_\(keys)")
                shiftSpace(c,h); shifted("E",c,h); typeKeys("h",c,h)
                // 2026-12-30 (#334): 예전엔 교체 뒤 커서를 낱말 끝에 두는 앱에서 다음 글자가 띄어쓰기 앞에 들어가는 것(`메ㅔㅣㄷ또 `)을 그대로 적어 두었다.
                check(h.text == after,"early_shift_spaced_kept_\(host)_\(keys) \(h.text)")
                result("early_shift_spaced_\(host)_\(keys)",c,h)
            }
            do { // 대조: 연달아 두 번 누른 것은 일부러 왕복한 것이다.
                let (c,h) = fresh(); configure(h, as: host)
                typeOriginal(c,h); shiftSpace(c,h); shiftSpace(c,h,gap:0.3); shifted("Q",c,h)
                check(h.text == "사과ㅃ","early_shift_double_kept_\(host) \(h.text)")
                result("early_shift_double_\(host)",c,h)
            }
        }
        do { // 대조: Option이 든 단축키의 Shift는 다음 글자와 이어지지 않는다.
            for key in [RevertKey.optionSpace, .optionShiftSpace] {
                let (c,h) = fresh(key: key)
                typeOriginal(c,h); shortcut(c,h,key); shifted("Q",c,h)
                check(h.text == "appleㅃ","early_shift_other_key_\(key.rawValue) \(h.text)")
                result("early_shift_other_key_\(key.rawValue)",c,h)
            }
        }
        do { // 교체를 거부하는 앱: 낱말은 못 되돌려도 스페이스는 들어간다.
            for (keys, mark, code, expected) in [("tkrhk","",UInt16(0),"apple ㅃ"), ("dkssud",".",47,"안녕. ㅃ"), ("apple",",",43,"apple, ㅃ")] {
                let (c,h) = fresh(); configure(h, as: "rejected")
                typeKeys(keys,c,h); if !mark.isEmpty { press(c,h,mark,code:code) }
                shiftSpace(c,h); shifted("Q",c,h)
                check(h.text == expected,"early_shift_rejected_\(keys)\(mark) \(h.text)")
                result("early_shift_rejected_\(keys)\(mark)",c,h)
            }
        }
        do { // 커서 앞을 못 읽는 앱(Ghostty형): 바꾼 것이 없으니 스페이스만 넣는다.
            let (c,h) = fresh(); configure(h, as: "ghostty")
            typeKeys("apple",c,h); press(c,h,",",code:43); shiftSpace(c,h); shifted("Q",c,h)
            check(h.text == "apple, ㅃ","early_shift_ghostty \(h.text)")
            result("early_shift_ghostty",c,h)
        }
        do { // 바꾼 직후 다른 곳을 클릭했으면 낱말은 건드리지 않고 스페이스만 넣는다.
            let (c,h) = fresh(); h.setField(0,text:"첫 줄 ")
            typeOriginal(c,h); shiftSpace(c,h); h.selection = NSRange(location: 0, length: 0); shifted("Q",c,h)
            check(h.text == " ㅃ첫 줄 apple","early_shift_moved_caret \(h.text)")
            result("early_shift_moved_caret",c,h)
        }
        do { // 그사이 보안 입력이 켜지면 아무것도 되돌리지 않고 키를 그대로 넘긴다.
            let (c,h) = fresh(); typeOriginal(c,h); shiftSpace(c,h); secureInput = true
            check(!shifted("Q",c,h) && h.text == "appleQ","early_shift_secure \(h.text)")
            result("early_shift_secure",c,h)
        }
    }

    /// 3번: 괄호·따옴표의 Shift를 늦게 떼어 다음 낱말 첫 자모까지 Shift가 걸린 한글(`(책`·`)는`)은 한글이다.
    static func reviewShiftedOpening() {
        // (여는 기호, 키코드, 친 키열, 화면의 한글, 0.35초가 지난 뒤의 지금 결과)
        let cases: [(String, UInt16, String, String, String)] = [
            (")",29,"Sms","는","Sms"), ("(",25,"Dir","약","Dir"), ("(",25,"Cor","책","Cor"), ("(",25,"Ahems","모든","Ahems"),
            ("\"",39,"Cor","책","Cor"), ("?",44,"Sms","는","Sms"), ("~",50,"Dir","약","Dir"),
        ]
        for (mark, code, keys, hangul, late) in cases {
            for (gap, isLate) in [(0.05,false),(0.34,false),(0.36,true)] {
                let (c,h) = fresh()
                typeKeys("dkssud",c,h); press(c,h,mark,code:code,flags:.shift)
                let first = String(keys.prefix(1))
                press(c,h,first,code:keyCode(first),flags:.shift,gap:gap)
                typeKeys(String(keys.dropFirst()),c,h)
                check(h.text == "안녕" + mark + hangul,"late_shift_shown_\(mark)_\(keys)_\(gap)")
                press(c,h," ",code:49)
                check(h.text == "안녕" + mark + (isLate ? late : hangul) + " ","late_shift_\(mark)_\(keys)_\(gap) \(h.text)")
                result("late_shift_\(mark)_\(keys)_\(gap)",c,h)
            }
        }
        // 대조: 기호 바로 뒤에 이어 친 영어는 그대로 영어다. 전부 대문자·깨진 한글·표제어가 아닌 두 음절 이상.
        for (keys, english) in [("FPS","FPS"),("Google","Google"),("Alaska","Alaska"),("Christian","Christian"),("Apple","Apple"),("The","The")] {
            for (mark, code) in [("(",UInt16(25)),("\"",39)] {
                let (c,h) = fresh()
                press(c,h,mark,code:code,flags:.shift)
                press(c,h,String(keys.prefix(1)),code:keyCode(String(keys.prefix(1))),flags:.shift,gap:0.1)
                typeKeys(String(keys.dropFirst()),c,h); press(c,h," ",code:49)
                check(h.text == mark + english + " ","late_shift_english_kept_\(mark)\(keys) \(h.text)")
                result("late_shift_english_kept_\(mark)\(keys)",c,h)
            }
        }
        // 조사 분리의 앞말도 같은 기준이다: 얕은(Dix+은)은 한글, 알래스카 뒤 조사는 그대로 붙는다.
        for (keys, expected) in [("Dixdms","얕은"),("Alaskasms","Alaska는"),("Cordms","책은")] {
            let (c,h) = fresh()
            press(c,h,"(",code:25,flags:.shift)
            press(c,h,String(keys.prefix(1)),code:keyCode(String(keys.prefix(1))),flags:.shift,gap:0.1)
            typeKeys(String(keys.dropFirst()),c,h); press(c,h," ",code:49)
            check(h.text == "(" + expected + " ","late_shift_particle_\(keys) \(h.text)")
            result("late_shift_particle_\(keys)",c,h)
        }
        do { // 표시는 그 낱말에만 쓴다: 지우고 천천히 다시 친 대문자, 다음 낱말의 대문자는 지금처럼 영어다.
            let (c,h) = fresh()
            press(c,h,"(",code:25,flags:.shift); press(c,h,"C",code:8,flags:.shift,gap:0.1)
            _ = press(c,h,"\u{7f}",code:51,deliver:false)
            typeKeys("Cor",c,h); press(c,h," ",code:49)
            check(h.text == "(Cor ","late_shift_flag_cleared_by_delete \(h.text)")
            press(c,h,"(",code:25,flags:.shift); press(c,h,"C",code:8,flags:.shift,gap:0.1); typeKeys("or",c,h); press(c,h," ",code:49)
            typeKeys("Dir",c,h); press(c,h," ",code:49)
            check(h.text == "(Cor (책 Dir ","late_shift_flag_ends_with_word \(h.text)")
            result("late_shift_flag_scope",c,h)
        }
    }

    /// 2026-12-30 (#315) 오너 결정: 숫자·한글 바로 뒤의 `/`와, 수정키가 붙은 Return.
    static func runDecision1230Scenarios() {
        decisionSlashAfterKorean()
        decisionSlashAfterSending()
        decisionModifiedReturn()
    }

    /// `/`까지 든 키열을 친다. `⌫`는 앱이 실제로 한 글자를 지운다. 나머지 키는 `typeScript`와 같다.
    static func typeWithSlash(_ script: String, _ c: HaneulInputController, _ h: ProbeClient) {
        for ch in script {
            if ch == "/" { press(c,h,"/",code:44,gap:0.3) } else if ch == "⌫" { backspace(c,h) } else { typeScript(String(ch),c,h) }
        }
    }

    /// `12/30에`가 `12/30dp`, `남/여`가 `남/du`가 됐다. 숫자나 한글 바로 뒤의 `/`는 임시 영어를 시작하지 않는다.
    static func decisionSlashAfterKorean() {
        for host in reviewHosts + ["ghostty"] {
            for (script, expected) in [
                ("12/30dp ", "12/30에 "), ("2026/12/30 wndml ", "2026/12/30 주의 "), ("1/2zjq ", "1/2컵 "), ("24/7dlek ", "24/7이다 "),
                ("10/20kg ", "10/20kg "), ("1.5/2ro ", "1.5/2개 "), ("123⌫/4tl ", "12/4시 "),
                ("ska/du ", "남/여 "), ("gksrmf/duddj ", "한글/영어 "), ("dd/ss ", "ㅇㅇ/ㄴㄴ "), ("ska/du/dkdl ", "남/여/아이 "),
                ("10tl/11tl ", "10시/11시 "), ("githubfh/spdlqjfh ", "github로/네이버로 "), ("cor/book ", "책/book "), ("ska/apple ", "남/apple "),
                ("5000dnjs/kg ", "5000원/kg "), ("5000dnjs/kgdp ", "5000원/kg에 "),
                // 대조: 영어 낱말·기호·스페이스 뒤와 맨 앞은 지금처럼 영어가 이어진다.
                ("UI/UX elwkdls ", "UI/UX 디자인 "), ("and/or rmfo ", "and/or 그래 "), ("TCP/IP ", "TCP/IP "), ("10km/h ", "10km/h "),
                ("a24/a16 ", "a24/a16 "), ("mp3/mp4 vkdlf ", "mp3/mp4 파일 "), ("/help dkssud ", "/help 안녕 "), ("12 /help ", "12 /help "),
                ("ska /help ", "남 /help "), ("//help ", "//help "),
                // Shift로 친 낱자 하나는 약어의 앞 글자다(`A/S`·`O/X`). 뒤 글자가 영어로 남는 지금 동작을 지킨다.
                ("A/S tpsxj ", "ㅁ/S 센터 "), ("O/X znlwm ", "ㅒ/X 퀴즈 "),
            ] {
                if host == "ghostty", script.contains("⌫") { continue }   // 지운 뒤에 무엇이 남았는지 알 수 없는 앱이다
                let (c,h) = fresh(); configure(h, as: host); h.setField(0,text:"")
                typeWithSlash(script,c,h)
                check(h.text == expected,"slash_after_korean_\(host)_\(script) \(h.text)")
                check(!c.probeSlashActive,"slash_after_korean_ended_\(host)_\(script)")
                result("slash_after_korean_\(host)_\(script)",c,h)
            }
        }
        // 새 문서에서 첫 조합보다 먼저 친 `/`. 앞에 친 숫자를 읽고, `/`를 어떻게 지워도 한글로 돌아온다.
        for host in ["normal", "clearIdleMark"] {
            for (before, deletion) in [("", "command"), ("", "selection"), ("", "backspaces"), ("(", "command")] {
                let (c,h) = fresh(); configure(h, as: host); h.setField(0,text:before)
                typeWithSlash("/usr",c,h)
                switch deletion {
                case "command": _ = press(c,h,"\u{7f}",code:51,flags:.command,deliver:false); h.text = before; h.selection = NSRange(location: (before as NSString).length, length: 0)
                case "selection":
                    h.selection = NSRange(location: (before as NSString).length, length: 4)
                    _ = press(c,h,"\u{7f}",code:51,deliver:false); h.text = before; h.selection = NSRange(location: (before as NSString).length, length: 0)
                default:
                    for _ in 0..<4 {
                        _ = press(c,h,"\u{7f}",code:51,deliver:false)
                        h.text.removeLast(); h.selection = NSRange(location: (h.text as NSString).length, length: 0)
                    }
                }
                typeScript("rksk ",c,h)
                check(h.text == before + "가나 ","slash_deleted_first_\(host)_\(before)_\(deletion) \(h.text)")
            }
            let (c,h) = fresh(); configure(h, as: host)
            press(c,h,"1",code:18); press(c,h,"2",code:19); press(c,h,"/",code:44,gap:1.5); typeScript("30dp ",c,h)
            check(h.text == "12/30에 ","slash_after_pause_first_\(host) \(h.text)")
        }
        // 낱말 뒤에 스페이스 없이 바로 확인한다. 앞 낱말의 영어 문맥이 `/` 뒤로 넘어가지 않는다.
        for (script, active) in [("12/",false), ("ska/",false), ("d/",false), ("UI/",true), ("A/",true), ("/",true), ("ska /",true)] {
            let (c,h) = fresh(); typeWithSlash(script,c,h)
            check(!c.probeComposer.hasCaretDependentState,"slash_leaves_no_context_\(script)")
            press(c,h,"d",code:2)
            check(c.probeSlashActive == active,"slash_started_\(script)")
        }
        // 이 입력기로 친 직후가 아니면(칸을 옮겨 옴·클릭·단축키·지우기 뒤) `/` 다음 첫 키에서 `/`와 그 앞 한 글자만 읽어 정한다.
        for (left, starts) in [("남",false), ("ㅇ",false), ("12",false), ("\u{1102}\u{1161}\u{11B7}",false), ("hello",true), ("남 ",true), ("(",true), ("",true), ("👍",true), ("漢",true)] {
            for entry in ["activated", "clicked", "shortcut", "deleted"] {
                let (c,h) = fresh()
                switch entry {
                case "clicked":
                    typeKeys("sk",c,h); c.commitComposition(h); h.setField(0,text:left)
                case "shortcut":
                    typeKeys("sk",c,h); press(c,h,"v",code:9,flags:.command,deliver:false); h.setField(0,text:left)
                case "deleted":
                    h.setField(0,text:left + "x"); press(c,h,"\u{8}",code:51,deliver:false); h.setField(0,text:left)
                default: h.setField(0,text:left)
                }
                h.readLengths = []
                press(c,h,"/",code:44)
                check(h.readLengths.isEmpty,"slash_reads_nothing_yet_\(entry)_\(left.debugDescription) \(h.readLengths)")
                typeKeys("d",c,h)
                check(c.probeSlashActive == starts,"slash_left_\(entry)_\(left.debugDescription)")
                check(h.readLengths == (left.isEmpty ? [1] : [1,1]),"slash_left_reads_one_\(entry)_\(left.debugDescription) \(h.readLengths)")
                h.readLengths = []
                typeKeys("u",c,h)
                check(h.readLengths == (starts ? [1] : []),"slash_left_reads_once_\(entry)_\(left.debugDescription) \(h.readLengths)")
                press(c,h," ",code:49)
                check(h.text == left + (starts ? "/du " : "/여 "),"slash_left_typed_\(entry)_\(left.debugDescription) \(h.text)")
                result("slash_left_\(entry)_\(left.debugDescription)",c,h)
            }
        }
        do { // 고른 글자 위에 친 `/`는 고른 글자의 앞을 본다.
            let (c,h) = fresh(); h.setField(0,text:"남 여"); h.selection = NSRange(location: 1, length: 2)
            typeWithSlash("/du",c,h)
            check(h.text == "남/여" && !c.probeSlashActive,"slash_over_selection \(h.text)")
        }
        do { // 단축키로 되돌린 한글 바로 뒤도 한글 뒤다. 바꾼 영어 뒤는 영어다.
            let (c,h) = fresh(); typeOriginal(c,h); shiftSpace(c,h); shiftSpace(c,h)
            check(h.text == "사과","slash_after_toggle_precondition \(h.text)")
            typeWithSlash("/qo ",c,h); check(h.text == "사과/배 ","slash_after_toggle_korean \(h.text)")
            let (c2,h2) = fresh(); typeOriginal(c2,h2); shiftSpace(c2,h2)
            typeWithSlash("/qo ",c2,h2); check(h2.text == "apple/qo ","slash_after_toggle_english \(h2.text)")
        }
        for unknown in ["unreadable", "noCaret", "ghostty"] { // 읽지 못하는 앱은 지금처럼 영어를 시작한다.
            let (c,h) = fresh(); h.setField(0,text:"남"); configure(h, as: unknown)
            if unknown == "unreadable" { h.unreadable = true }
            if unknown == "noCaret" { h.reportMissingSelectionRange = true }
            typeWithSlash("/x",c,h)
            check(c.probeSlashActive && h.text == "남/x","slash_left_unknown_\(unknown)")
        }
        for (script, reads) in [("ska",[]), ("UI",[1]), ("A",[1]), ("ska12",[1,1]), ("12",[1,1]), ("ska ",[1,1])] as [(String,[Int])] {
            // 낱말을 치던 중이면 앞 글자를 읽지 않는다(영어가 이어지는 동안 `/`가 남았는지만 본다). 아니면 앞 한 글자를 더 읽는다.
            let (c,h) = fresh(); typeWithSlash(script,c,h); h.readLengths = []
            press(c,h,"/",code:44); check(h.readLengths.isEmpty,"slash_typed_reads_nothing_yet_\(script) \(h.readLengths)")
            press(c,h,"d",code:2); check(h.readLengths == reads,"slash_typed_reads_\(script) \(h.readLengths)")
        }
        // `/`를 치자마자 지우거나, 다른 곳을 클릭하거나, 끄면 아직 정하지 않은 `/`도 끝난다. `/`는 앱이 한 번만 지운다.
        for host in reviewHosts + ["ghostty"] {
            for script in ["12", "ska ", ""] {
                let (c,h) = fresh(); configure(h, as: host); typeWithSlash(script + "/",c,h); backspace(c,h)
                check(!c.probeSlashActive && (host == "ghostty" || !h.text.contains("/")),"slash_undecided_deleted_\(host)_\(script) \(h.text)")
                typeScript("rk ",c,h); check(h.text.hasSuffix("가 "),"slash_undecided_deleted_types_\(host)_\(script) \(h.text)")
                let (c2,h2) = fresh(); configure(h2, as: host); typeWithSlash(script + "/",c2,h2); c2.commitComposition(h2)
                typeScript("rk ",c2,h2); check(h2.text.hasSuffix("/가 "),"slash_undecided_clicked_\(host)_\(script) \(h2.text)")
                let (c3,h3) = fresh(); configure(h3, as: host); typeWithSlash(script + "/",c3,h3)
                probeDefaults.set(false, forKey: SlashEnglishSession.defaultsKey)
                typeScript("rk ",c3,h3); check(h3.text.hasSuffix("/가 "),"slash_undecided_disabled_\(host)_\(script) \(h3.text)")
            }
        }
        // 2026-12-30 (#315·#319): 떠난 칸에서 친 숫자는 새 칸의 `/`와 이어지지 않는다. 커서 앞을 읽지 못하는 앱에서만 시각을 보므로 그 앱으로 본다.
        for leave in ["none", "activate", "deactivate"] {
            let (c,h) = fresh(); configure(h, as: "ghostty"); typeWithSlash("12",c,h)
            switch leave {
            case "activate": c.activateServer(h)
            case "deactivate": c.deactivateServer(h)
            default: break
            }
            press(c,h,"/",code:44,gap:0.2); press(c,h,"d",code:2,gap:0.2)   // `/` 앞 글자는 다음 키에서 정한다
            check(c.probeSlashActive == (leave != "none"),"slash_digit_left_behind_\(leave)")
        }
        // 터미널의 `1. Yes / 2. No`에서 고른 숫자는 글자로 들어가지 않는다. 그 뒤의 `/clear`는 지금처럼 영어다.
        for host in ["normal", "ghostty"] {
            for picks in ["1", "11", "3"] {
                let (c,h) = fresh(); h.setField(0,text:"> "); configure(h, as: host)
                for digit in picks { press(c,h,String(digit),code:digit == "1" ? 18 : 20,deliver:false,gap:5) }
                press(c,h,"/",code:44,gap:2); typeKeys("clear",c,h)
                check(h.text == "> /clear" && c.probeSlashActive,"slash_after_menu_\(host)_\(picks) \(h.text)")
                result("slash_after_menu_\(host)_\(picks)",c,h)
            }
        }
        do { // 커서 앞을 읽는 앱은 고르자마자 쳐도 안다.
            let (c,h) = fresh(); h.setField(0,text:"> ")
            press(c,h,"1",code:18,deliver:false); press(c,h,"/",code:44,gap:0.2)
            check(c.probeSlashActive,"slash_after_menu_quick")
        }
        do { // 읽기 직전에 보안 입력이 켜지면 읽지 않고 키만 넘긴다.
            let (c,h) = fresh(); h.setField(0,text:"남"); h.beforeSelection = { InputControllerSessionTests.secureInput = true }
            h.readLengths = []
            check(!press(c,h,"/",code:44) && h.readLengths.isEmpty && !c.probeSlashActive,"slash_left_secure")
            h.beforeSelection = nil
            let (c2,h2) = fresh(); h2.setField(0,text:"남"); press(c2,h2,"/",code:44)
            h2.beforeSelection = { InputControllerSessionTests.secureInput = true }; h2.readLengths = []
            check(!press(c2,h2,"d",code:2) && h2.text == "남/d" && h2.readLengths.isEmpty && !c2.probeSlashActive,"slash_left_secure_next_key \(h2.text)")
            h2.beforeSelection = nil
        }
        for script in ["ska", "githubdp", "16GBdp", "10tl"] { // 시작하지 않는 `/`는 이 기능을 끈 것과 똑같이 끝난다.
            let states = [true, false].map { enabled -> String in
                let (c,h) = fresh(); probeDefaults.set(enabled, forKey: SlashEnglishSession.defaultsKey)
                typeWithSlash(script,c,h); h.selectionReads = 0; h.readLengths = []
                press(c,h,"/",code:44)
                return "\(h.text) \(h.selectionReads) \(h.readLengths) \(c.probeComposer.hasCaretDependentState) \(c.probeComposer.lastConversion?.hangul ?? "-")"
            }
            check(states[0] == states[1],"slash_like_punctuation_\(script) \(states)")
        }
        do { // 설정에서 끄면 아무것도 시작하지 않고 읽지도 않는다.
            let (c,h) = fresh(); probeDefaults.set(false, forKey: SlashEnglishSession.defaultsKey); h.setField(0,text:"남"); h.readLengths = []
            press(c,h,"/",code:44); check(!c.probeSlashActive && h.readLengths.isEmpty,"slash_left_disabled")
        }
    }

    /// 채팅의 보내기: Return을 누르면 페이지가 스크립트로 칸을 비운다. `refocus`는 그때 초점을 뺐다가 다시 주는 페이지다.
    static func send(_ c: HaneulInputController, _ h: ChromiumClient, refocus: Bool = false) {
        press(c,h,"\r",code:36,deliver:false); h.pageClears()
        if refocus { c.deactivateServer(h); c.activateServer(h) }
    }

    /// 크롬에서 `안녕`을 보낸 바로 뒤의 `/help`는 보낸 말에 붙은 것이 아니다. 크롬은 비워진 칸에 글자가 들어갈 때까지 보낸 글로 답하므로,
    /// `/` 앞은 다음 키에서 본다.
    static func decisionSlashAfterSending() {
        for sent in ["dkssud", "dkssudgktpdy qksrkqtmqslek", "12", "gksrmf12", "2", "hello ", "ska ", ""] {
            for refocus in [false, true] {
                for slowKeys in [0, 1, 2] {
                    for (script, expected) in [("/xkqz dkssud ","/xkqz 안녕 "), ("/help dkssud ","/help 안녕 "), ("12/30dp ","12/30에 "), ("ska/du ","남/여 "),
                                               ("UI/UX elwkdls ","UI/UX 디자인 "), ("//xkqz ","//xkqz ")] {
                        let id = "\(sent.debugDescription)_\(refocus)_\(slowKeys)_\(script)"
                        let (c,h) = freshChromium(slowKeys: slowKeys)
                        typeScript(sent,c,h); send(c,h,refocus: refocus)
                        typeWithSlash(script,c,h)
                        check(h.text == expected,"slash_after_sending_\(id) \(h.text)")
                        check(!c.probeSlashActive,"slash_after_sending_ended_\(id)")
                        result("slash_after_sending_\(id)",c,h)
                    }
                }
            }
        }
    }

    /// 62번: 영어를 치고 Option·Command를 누른 채 Return을 누르면 깨진 한글로 들어갔다. 그냥 Return과 같게 확정한다.
    static func decisionModifiedReturn() {
        let combinations: [(String, NSEvent.ModifierFlags)] = [("plain",[]), ("shift",.shift), ("option",.option), ("command",.command),
            ("option_shift",[.option,.shift]), ("command_shift",[.command,.shift]), ("control",.control), ("function",.function)]
        for (name, flags) in combinations {
            for (text, code): (String, UInt16) in [("\r",36), ("\u{3}",76)] {
                for (keys, shown) in [("apple","apple"), ("githubdp","github에"), ("dkssud","안녕"), ("16GB","16GB"), ("rid","걍"), ("i'm","i'm")] {
                    let (c,h) = fresh(); typeScript(keys,c,h)
                    check(!press(c,h,text,code:code,flags:flags),"return_forwarded_\(name)_\(code)_\(keys)")
                    check(h.text == shown + text,"return_converts_\(name)_\(code)_\(keys) \(h.text.debugDescription)")
                    check(!c.probeComposer.hasCaretDependentState,"return_ends_context_\(name)_\(code)_\(keys)")
                    result("return_\(name)_\(code)_\(keys)",c,h)
                }
            }
            do { // 줄을 바꾼 뒤의 `새`는 앞줄의 영어를 따라가지 않는다.
                let (c,h) = fresh(); typeKeys("want",c,h); press(c,h,"\r",code:36,flags:flags); typeScript("to ",c,h)
                check(h.text == "want\r새 ","return_no_carry_\(name) \(h.text.debugDescription)")
            }
            do { // 자동 변환을 끄면 친 대로 남는다.
                let (c,h) = fresh(); probeDefaults.set(false, forKey: "haneul.autoEnglishEnabled")
                typeKeys("apple",c,h); press(c,h,"\r",code:36,flags:flags)
                check(h.text == "메ㅔㅣㄷ\r","return_auto_off_\(name)")
            }
        }
        // 대조: 그 밖의 단축키·이동 키는 지금처럼 보이는 그대로 확정한다.
        for (text, code, flags): (String, UInt16, NSEvent.ModifierFlags) in [("a",0,.command), ("s",1,.command), ("\u{f702}",123,[.option,.function,.numericPad]),
            ("\t",48,.option), ("k",40,.control), ("\u{f700}",126,[.function,.numericPad])] {
            let (c,h) = fresh(); typeKeys("apple",c,h)
            check(!press(c,h,text,code:code,flags:flags,deliver:false) && h.text == "메ㅔㅣㄷ","other_shortcut_keeps_\(code)_\(flags.rawValue) \(h.text)")
        }
    }

    // MARK: - 크롬처럼 답하는 앱 (2026-12-30 #328)

    static func runChromium1230Scenarios() {
        chromiumShortcutWhileComposing()
        chromiumStaleContext()
        staleDigitsAfterDelete()
        clickAfterTheFirstWord()
        terminalAfterDigits()
        chromiumWordAfterShortcut()
        mousePresses()
        mousePressWithoutComposition()
        leavingAfterTheFieldIsGone()
        leavingDuringKey()
        leavingWhileAskingForTheMark()
        chromiumDigitsAfterSending()
        chromiumEverydayTyping()
    }

    /// 조합 중인 낱말의 변환 단축키. 크롬은 조합 자리의 글자를 물으면 조합하기 전의 글자로 답한다.
    static func chromiumShortcutWhileComposing() {
        // (앞 글, 뒤 글, 친 키열, 단축키를 누른 뒤의 칸). 옆에 글자가 붙어 있으면 낱말의 일부라 바꾸지 않고 스페이스가 들어간다.
        for (before, after, keys, expected) in [
            ("", "", "tkrhk", "apple"), ("나는 ", "", "tkrhk", "나는 apple"), ("(", "", "tkrhk", "(apple"), ("“", "", "tkrhk", "“apple"), ("가\n", "", "tkrhk", "가\napple"),
            ("나는 ", " 좋아", "tkrhk", "나는 apple 좋아"), ("나는 ", ", 배", "tkrhk", "나는 apple, 배"), ("", " 좋아", "tkrhk", "apple 좋아"), ("가 ", "\n나", "tkrhk", "가 apple\n나"),
            ("풋", "", "tkrhk", "풋사과 "), ("abc", "", "tkrhk", "abc사과 "), ("나는 ", "나무", "tkrhk", "나는 사과 나무"), ("", "나무", "tkrhk", "사과 나무"), ("12", "", "tkrhk", "12사과 "),
            ("나는 ", "", "rkskek", "나는 가나다 "),
        ] {
            let id = "\((before + "|" + after).debugDescription)_\(keys)"
            let (c,h) = freshChromium()
            h.text = before + after; h.selection = NSRange(location: (before as NSString).length, length: 0); h.sync()
            typeKeys(keys,c,h); shiftSpace(c,h)
            check(h.text == expected,"chromium_composing_\(id) \(h.text.debugDescription)")
            guard expected.contains("apple") else { continue }
            check(c.probeComposer.lastConversion?.hangul == "사과" && c.probeComposer.lastConversionOrigin == .phonetic,"chromium_composing_pair_\(id)")
            shiftSpace(c,h); check(h.text == before + "사과" + after,"chromium_composing_back_\(id) \(h.text.debugDescription)")
            shiftSpace(c,h); check(h.text == expected,"chromium_composing_again_\(id) \(h.text.debugDescription)")
            result("chromium_composing_\(id)",c,h)
        }
        // 글을 보내 칸이 비워진 뒤. 조합 범위의 시작과 옆 글자가 모두 보내기 전의 것이다.
        for sent in ["dkssud", "dkssud ", "dkssudgktpdy qksrkqtmqslek ", "want ", "12", "r", "tkrhk"] {
            for refocus in [false, true] {
                let id = "\(sent.debugDescription)_\(refocus)"
                let (c,h) = freshChromium(); typeScript(sent,c,h); send(c,h,refocus: refocus)
                typeKeys("tkrhk",c,h); shiftSpace(c,h)
                check(h.text == "apple","chromium_composing_after_sending_\(id) \(h.text)")
                shiftSpace(c,h); check(h.text == "사과","chromium_composing_after_sending_back_\(id) \(h.text)")
                result("chromium_composing_after_sending_\(id)",c,h)
                // 다음 글자의 Shift를 먼저 누른 띄어쓰기였으면 바꾼 것을 되돌린다(#285).
                let (c2,h2) = freshChromium(); typeScript(sent,c2,h2); send(c2,h2,refocus: refocus)
                typeKeys("tkrhk",c2,h2); shiftSpace(c2,h2); shifted("Q",c2,h2); typeKeys("kd",c2,h2)
                check(h2.text == "사과 빵","chromium_composing_early_shift_\(id) \(h2.text)")
            }
        }
        // 영어+조사로 보이는 조합을 한글로 되돌려 보기(`github에` ↔ `햐소ㅕㅠ에`).
        for sent in ["", "dkssudgktpdy "] {
            let (c,h) = freshChromium(); if !sent.isEmpty { typeScript(sent,c,h); send(c,h) }
            typeKeys("githubdp",c,h); check(h.text == "github에","chromium_preview_shown_\(sent) \(h.text)")
            shiftSpace(c,h); check(h.text == "햐소ㅕㅠ에","chromium_preview_back_\(sent) \(h.text)")
            shiftSpace(c,h); check(h.text == "github에","chromium_preview_again_\(sent) \(h.text)")
            press(c,h," ",code:49); check(h.text == "github에 ","chromium_preview_commits_\(sent) \(h.text)")
            result("chromium_preview_\(sent)",c,h)
        }
        // 앱에 우리 조합이 그대로 있다고 볼 수 없으면 지금처럼 바꾸지 않는다.
        for broken in ["length", "caret", "selected", "gone"] {
            let (c,h) = fresh(); h.setField(0,text:"나는 "); typeKeys("tkrhk",c,h)
            switch broken {
            case "length": h.marked.length = 1
            case "caret": h.selection.location = 1
            case "selected": h.selection = NSRange(location: 4, length: 1)
            default: h.reportMissingMarkedRange = true
            }
            shiftSpace(c,h); check(!h.text.contains("apple"),"composing_shortcut_refused_\(broken) \(h.text)")
        }
    }

    /// 초점을 다시 받은 칸의 첫 낱말은 커서 앞의 영어 낱말을 앞말로 본다(#14). 크롬이 이미 보낸 글로 답한 것이면 쓰지 않는다.
    static func chromiumStaleContext() {
        for slowKeys in [0, 1] {
            for (sent, keys, alone, afterEnglish) in [("get rid of ","disha ","야노 ","dish "), ("want ","to ","새 ","to "), ("we ","to ","새 ","to "), ("we ","rid ","걍 ","걍 "),
                                                      ("get ","rid ","걍 ","rid "), ("a ","dish ","야노 ","dish "), ("i want ","todp ","새에 ","새에 ")] {
                let id = "\(sent)_\(keys)_\(slowKeys)", keys = keys == "disha " ? "dish " : keys
                do { // 페이지가 칸을 비우고 초점을 다시 준 뒤
                    let (c,h) = freshChromium(slowKeys: slowKeys); h.text = sent; h.selection = NSRange(location: (sent as NSString).length, length: 0); h.sync()
                    c.activateServer(h); press(c,h,"\r",code:36,deliver:false); h.pageClears(); c.deactivateServer(h); c.activateServer(h)
                    typeScript(keys,c,h)
                    check(h.text == alone,"chromium_stale_context_\(id) \(h.text)")
                    result("chromium_stale_context_\(id)",c,h)
                }
                do { // 대조: 앞말이 정말 칸에 있으면 지금처럼 본다
                    let (c,h) = freshChromium(slowKeys: slowKeys); h.text = sent; h.selection = NSRange(location: (sent as NSString).length, length: 0); h.sync()
                    c.activateServer(h); typeScript(keys,c,h)
                    check(h.text == sent + afterEnglish,"chromium_real_context_\(id) \(h.text)")
                    result("chromium_real_context_\(id)",c,h)
                }
            }
        }
        // 조합하는 동안 커서를 다르게 주는 앱에서도 앞말을 그대로 쓴다.
        for host in ["normal", "start", "unknown"] {
            let (c,h) = fresh(); h.setField(0,text:"want "); c.activateServer(h)
            typeKeys("t",c,h)
            if host == "start" { h.fixedSelectionWhileComposing = NSRange(location: 5, length: 0) }
            if host == "unknown" { h.fixedSelectionWhileComposing = NSRange(location: NSNotFound, length: 0) }
            typeScript("o ",c,h); check(h.text == "want to ","context_kept_\(host) \(h.text)")
        }
        do { // 앞말을 들고 있지 않으면 조합하는 동안 커서를 묻지 않는다. 들고 있으면 키마다 한 번이다.
            for (left, reads) in [("안녕 ",0), ("want ",1)] {
                let (c,h) = fresh(); h.setField(0,text:left); c.activateServer(h); typeKeys("d",c,h)
                for key in ["k", "s", "s"] {
                    h.selectionReads = 0; typeKeys(key,c,h); check(h.selectionReads == reads,"context_reads_\(left)_\(key) \(h.selectionReads)")
                }
            }
            let (c,h) = fresh(); h.setField(0,text:"want "); c.activateServer(h); typeKeys("t",c,h)
            h.beforeSelection = { InputControllerSessionTests.secureInput = true }
            check(!press(c,h,"o",code:31) && h.text == "want ㅅo" && !c.probeComposer.hasPendingComposition,"context_secure_input \(h.text)")
            h.beforeSelection = nil
        }
    }

    /// 앱에 보낸 숫자 뒤의 이름과 단위. 칸이 비워진 뒤 첫 숫자를 칠 때 크롬은 비우기 전 커서를 준다.
    static func chromiumDigitsAfterSending() {
        for sent in ["dkssud ", "dkssud", "want to ", "dkssudgktpdy qksrkqtmqslek ", "3d ", "12 "] {
            for slowKeys in [0, 1] {
                for (keys, expected) in [("3d ","3d "), ("10kg ","10kg "), ("5s ","5s "), ("16GBdp ","16GB에 "), ("1.5kg ","1.5kg "), ("12tl ","12시 "), ("10 kg ","10 kg ")] {
                    // 바쁜 페이지라 다음 키에도 옛 커서가 오면 `ㅇ`·`ㄴ`은 메뉴에서 고른 숫자 뒤의 대답과 가릴 수 없다(#285의 61번).
                    if slowKeys == 1, ["3d ", "5s "].contains(keys) { continue }
                    let id = "\(sent)_\(slowKeys)_\(keys)"
                    let (c,h) = freshChromium(slowKeys: slowKeys); typeScript("apple " + sent,c,h); send(c,h); typeScript(keys,c,h)
                    check(h.text == expected,"chromium_digits_\(id) \(h.text)")
                    result("chromium_digits_\(id)",c,h)
                }
            }
        }
        // 숫자를 치고 나서부터 커서를 모른다고 답하는 앱에는 있을 수 없는 자리를 묻지 않는다.
        // 화면은 그대로다 — 커서를 몰라 숫자가 정말 앞에 있는지 확인하지 못하면 `ㅇ` 하나는 대답으로 본다(#285의 61번).
        for (keys, expected) in [("d ","가 3ㅇ "), ("0kg ","가 30kg "), ("tl ","가 3시 ")] {
            let (c,h) = fresh(); h.setField(0,text:"가 "); typeScript("3",c,h); h.reportMissingSelectionRange = true
            typeScript(keys,c,h)
            check(h.readsPastEnd.isEmpty,"digits_unknown_caret_no_impossible_read_\(keys) \(h.readsPastEnd)")
            check(h.text == expected,"digits_unknown_caret_text_\(keys) \(h.text)")
        }
        // 대조: 정말로 커서를 옮겼으면 지금처럼 숫자를 잊는다.
        for (text, at, expected) in [("가 3", 1, "가ㅇ 3"), ("가 3", 0, "ㅇ가 3")] {
            let (c,h) = freshChromium(); typeScript("rk ",c,h); typeScript("3",c,h)
            check(h.text == text,"chromium_digits_moved_precondition \(h.text)")
            h.beginKeyEvent(); h.selection = NSRange(location: at, length: 0); h.sync()
            typeKeys("d",c,h); press(c,h,"\r",code:36,deliver:false)
            check(h.text == expected,"chromium_digits_moved_\(at) \(h.text)")
        }
    }

    /// 2026-12-30 (#285, 리뷰 85): 숫자를 친 뒤 다른 곳을 눌러 지우거나 글자를 골라 지우면 그 숫자를 잊는다. 클릭과 Cmd+A는 입력기에 오지 않는다.
    static func staleDigitsAfterDelete() {
        let hosts: [(String, () -> (HaneulInputController, ProbeClient))] = [("probe", { fresh() }),
            ("textview", { let (c,h) = fresh(); h.nsTextView = true; return (c,h) }), ("chrome", { let (c,h) = freshChromium(); return (c,h) })]
        func move(_ h: ProbeClient, to range: NSRange) { h.beginKeyEvent(); h.selection = range; (h as? ChromiumClient)?.sync() }
        func deleteSelection(_ c: HaneulInputController, _ h: ProbeClient) {
            check(!press(c,h,"\u{7f}",code:51,deliver:false),"stale_digits_delete_forwarded")
            h.insertText("", replacementRange: h.selection)
        }
        func twoLines(_ first: String, _ second: String, _ c: HaneulInputController, _ h: ProbeClient) {
            typeScript(first,c,h); press(c,h,"\r",code:36,deliver:false)
            h.insertText("\n", replacementRange: NSRange(location: NSNotFound, length: 0)); typeScript(second,c,h)
        }
        for (name, make) in hosts {
            for (keys, stays) in [("mm ","ㅡㅡ "), ("g ","ㅎ "), ("s ","ㄴ ")] {
                do { // 전제: 숫자가 있으면 단위이고 없으면 한글인 낱말만 쓴다.
                    let (c,h) = make(); typeScript(keys + "10" + keys,c,h)
                    check(h.text == stays + "10" + keys,"stale_digits_unit_\(name)_\(keys) \(h.text)")
                }
                do { // 윗줄 끝을 눌러 스페이스 하나를 지운다.
                    let (c,h) = make(); twoLines("rkskek  ","10",c,h)
                    check(h.text == "가나다  \n10","stale_digits_precondition_\(name) \(h.text.debugDescription)")
                    move(h, to: NSRange(location: 5, length: 0)); backspace(c,h); typeScript(keys,c,h)
                    check(h.text == "가나다 " + stays + "\n10","stale_digits_clicked_\(name)_\(keys) \(h.text.debugDescription)")
                    result("stale_digits_clicked_\(name)_\(keys)",c,h)
                }
                do { // 전부 골라 지운다.
                    let (c,h) = make(); typeScript("100",c,h)
                    move(h, to: NSRange(location: 0, length: 3)); deleteSelection(c,h); typeScript(keys,c,h)
                    check(h.text == stays,"stale_digits_all_\(name)_\(keys) \(h.text.debugDescription)")
                    result("stale_digits_all_\(name)_\(keys)",c,h)
                }
                do { // 한 자리를 지운 뒤에 옮겨도 잊는다.
                    let (c,h) = make(); twoLines("rk ","120",c,h); backspace(c,h)
                    move(h, to: NSRange(location: 2, length: 0)); typeScript(keys,c,h)
                    check(h.text == "가 " + stays + "\n12","stale_digits_moved_after_delete_\(name)_\(keys) \(h.text.debugDescription)")
                    result("stale_digits_moved_after_delete_\(name)_\(keys)",c,h)
                }
            }
            // 대조: 숫자 바로 뒤에서 지우면 남은 숫자는 그대로 쓴다.
            for (typed, deletes, keys, expected) in [("120", 1, "mm ", "12mm "), ("1200", 2, "mm ", "12mm "), ("12.5", 1, "oz ", "12.oz "), ("12.5", 2, "oz ", "12oz "), ("169", 1, "GB ", "16GB "),
                                                     ("10", 2, "mm ", "ㅡㅡ ")] {
                let (c,h) = make(); typeScript(typed,c,h); backspace(c,h,times:deletes); typeScript(keys,c,h)
                check(h.text == expected,"stale_digits_kept_\(name)_\(typed)_\(deletes) \(h.text)")
                result("stale_digits_kept_\(name)_\(typed)_\(deletes)",c,h)
            }
        }
        // 대조: 커서를 알려 주지 않거나 늘 0으로 주는 앱에서는 지금처럼 숫자를 기억한다.
        for hidden in [true, false] {
            let (c,h) = fresh(); if hidden { h.reportMissingSelectionRange = true } else { h.frozenSelection = true }
            typeScript("120",c,h); backspace(c,h); typeScript("mm ",c,h)
            check(h.text == "12mm ","stale_digits_unknown_caret_\(hidden) \(h.text)")
        }
        do { // 지우는 사이 보안 입력이 켜지면 읽지 않고 키를 넘긴다.
            let (c,h) = fresh(); typeScript("120",c,h); let reads = h.selectionReads
            InputControllerSessionTests.secureInput = true; backspace(c,h); InputControllerSessionTests.secureInput = false
            check(h.text == "12" && h.selectionReads == reads,"stale_digits_secure_no_read \(h.text)")
        }
    }

    /// 2026-12-31 (#346): 새 입력칸의 첫 영어 낱말·숫자·마침표 바로 뒤에 다른 곳을 누르고 치면, 떠난 자리의 앞말을 쓰지 않는다.
    /// 커서가 적어 둔 자리와 맞아 본 적이 없는 세션이라 커서 값만으로는 알 수 없고, 방금 넣은 글자가 커서 앞에 있는지 본다.
    static func clickAfterTheFirstWord() {
        let hosts: [(String, () -> (HaneulInputController, ProbeClient))] = [("probe", { fresh() }),
            ("textview", { let (c,h) = fresh(); h.nsTextView = true; return (c,h) }), ("chrome", { let (c,h) = freshChromium(); return (c,h) })]
        func move(_ h: ProbeClient, to location: Int, length: Int = 0) {
            h.beginKeyEvent(); h.selection = NSRange(location: location, length: length); (h as? ChromiumClient)?.sync()
        }
        // (먼저 있던 글, 첫 글자들, 누르는 자리, 옮겨서 치는 것, 옮긴 자리에 나와야 하는 것, 옮기지 않으면)
        let cases: [(String, String, Int, String, String, String)] = [
            ("가나다 \n", "want ", 4, "to ", "새 ", "want to "), ("가나다 \n", "apple ", 4, "so ", "내 ", "apple so "),
            ("가 \n", "want ", 2, "to ", "새 ", "want to "),                 // 넣은 글자보다 앞이 짧은 자리
            ("가나다 \n", "vkdlf.", 4, "xls ", "틴 ", "파일.xls "),          // 점 뒤의 확장자(#304)
            ("가나다 \n", "3", 4, "d ", "ㅇ ", "3d "), ("가나다 \n", "3 ", 4, "mm ", "ㅡㅡ ", "3 mm "),
        ]
        for (name, make) in hosts {
            for (before, first, place, next, moved, stayed) in cases {
                for clicks in [true, false] {
                    let (c,h) = make(); h.setField(0,text:before); (h as? ChromiumClient)?.sync()
                    typeScript(first,c,h)
                    if clicks { move(h, to: place) }
                    typeScript(next,c,h)
                    let typed = first == "vkdlf." ? "파일." : first
                    let expected = clicks ? (before as NSString).replacingCharacters(in: NSRange(location: place, length: 0), with: moved) + typed : before + stayed
                    check(h.text == expected,"first_word_click_\(name)_\(first)_\(clicks) \(h.text.debugDescription)")
                    result("first_word_click_\(name)_\(first)_\(clicks)",c,h)
                }
            }
            do { // 옮긴 자리의 앞말이 영어면 그 앞말을 본다.
                let (c,h) = make(); h.setField(0,text:"get \n"); (h as? ChromiumClient)?.sync()
                typeScript("want ",c,h); move(h, to: 4); typeScript("to ",c,h)
                check(h.text == "get to \nwant ","first_word_click_reads_new_place_\(name) \(h.text.debugDescription)")
            }
            do { // 다른 곳의 글자를 골라 그 위에 친다.
                let (c,h) = make(); h.setField(0,text:"가나다 라마\n"); (h as? ChromiumClient)?.sync()
                typeScript("want ",c,h); move(h, to: 4, length: 2); typeScript("to ",c,h)
                check(h.text == "가나다 새 \nwant ","first_word_click_selection_\(name) \(h.text.debugDescription)")
            }
            for clicks in [true, false] { // 첫 낱말을 변환 단축키로 바꾼 뒤.
                let (c,h) = make(); h.setField(0,text:"가나다 \n메ㅔㅣㄷ "); (h as? ChromiumClient)?.sync()
                shiftSpace(c,h); check(h.text == "가나다 \napple ","first_word_click_shortcut_precondition_\(name) \(h.text.debugDescription)")
                if clicks { move(h, to: 4) }
                typeScript("so ",c,h)
                check(h.text == (clicks ? "가나다 내 \napple " : "가나다 \napple so "),"first_word_click_shortcut_\(name)_\(clicks) \(h.text.debugDescription)")
                result("first_word_click_shortcut_\(name)_\(clicks)",c,h)
            }
            do { // 커서가 어긋났을 때만, 넣은 글자의 길이만큼만 읽는다(그다음은 새 자리의 앞말이다). 옮기지 않았으면 읽지 않는다.
                let (c,h) = make(); h.setField(0,text:"가나다 \n"); (h as? ChromiumClient)?.sync()
                typeScript("want ",c,h); var reads = h.readLengths.count
                typeScript("to ",c,h); check(h.readLengths.count == reads,"first_word_click_no_read_in_place_\(name)")
                reads = h.readLengths.count; move(h, to: 4); typeScript("t",c,h)
                check(Array(h.readLengths.dropFirst(reads)) == [3, 4],"first_word_click_trusted_reads_\(name) \(h.readLengths.dropFirst(reads))")
                let (d,k) = make(); k.setField(0,text:"가나다라마바사 \n"); (k as? ChromiumClient)?.sync()
                typeScript("want ",d,k); reads = k.readLengths.count; move(k, to: 8); typeScript("t",d,k)
                check(k.readLengths.dropFirst(reads).first == 5,"first_word_click_reads_sent_length_\(name) \(k.readLengths.dropFirst(reads))")
            }
        }
        // 대조: 옮긴 것인지 알 수 없으면 지금처럼 앞말을 쓴다. 숨은 칸은 비어 있거나(커서 0) 보이지 않는 글자를 들고 있다.
        // 스페이스를 들고 있는 칸은 진짜 글과 구별할 수 없어, 스페이스로 끝난 앞말만 그대로 쓴다(점 뒤의 확장자는 한글로 남는다).
        for (keeps, last) in [("", "xml"), ("\u{200b}", "xml"), ("\u{feff}", "xml"), ("\u{1}\u{1}", "xml"), (" ", "틔")] {
            let client = KeyOnlyClient(); let c = start(client); client.keeps = keeps; client.setField(0,text:keeps)
            typeScript("want to go ",c,client); typeScript("10kg ",c,client); typeScript("vkdlf.xml ",c,client)
            check(client.all == "want to go 10kg 파일.\(last) ","first_word_click_key_only_\(keeps.unicodeScalars.map(\.value)) \(client.all)")
            result("first_word_click_key_only_\(keeps.count)",c,client)
        }
        for unreadable in [true, false] { // 커서를 늘 같은 자리로 주는 앱. 읽히는 앱이라도 커서가 맨 앞이면 모른다.
            let (c,h) = fresh(); h.reportedSelection = NSRange(location: unreadable ? 7 : 0, length: 0); h.unreadable = unreadable
            typeScript("want to go ",c,h)
            check(h.text == "want to go ","first_word_click_fixed_caret_\(unreadable) \(h.text)")
        }
        do { // 페이지가 앞에 글자를 끼워 넣어 커서가 밀렸어도 넣은 글자가 커서 앞에 있으면 그대로다. 꾸미는 칸의 끝 스페이스는 U+00A0이다.
            for space in [" ", "\u{a0}"] {
                let (c,h) = fresh(); typeScript("want ",c,h)
                h.text = "- want" + space; h.selection = NSRange(location: 7, length: 0); typeScript("to ",c,h)
                check(h.text == "- want" + space + "to ","first_word_click_page_inserts_\(space.unicodeScalars.first!.value) \(h.text.debugDescription)")
            }
        }
        do { // 커서를 묻는 사이 보안 입력이 켜지면 글자를 읽지 않고 키를 넘긴다.
            let (c,h) = fresh(); h.setField(0,text:"가나다 \n"); typeScript("want ",c,h)
            h.selection = NSRange(location: 4, length: 0); let reads = h.readLengths.count
            h.beforeSelection = { h.beforeSelection = nil; InputControllerSessionTests.secureInput = true }
            check(!press(c,h,"t",code:17) && h.text == "가나다 t\nwant " && h.readLengths.count == reads,"first_word_click_secure \(h.text.debugDescription)")
            InputControllerSessionTests.secureInput = false
        }
    }

    /// 2026-12-31 (#304): Terminal.app에서 숫자를 한 번 친 뒤에도 점 뒤의 확장자와 앞말을 알아본다. 확정한 직후의 커서가 옛 자리라 낱말마다 '옮겨짐'이 됐다.
    static func terminalAfterDigits() {
        for before in ["", "12 ", "3 want to ", "1.5kg ", "10", "apple 7 "] {
            let client = TerminalClient(), c = start(client)
            typeScript(before + "vkdlf.xml scene.ma vkdlf.xmlsms dkssud so want to ",c,client); client.beginKeyEvent()
            check(client.text == before + "파일.xml scene.ma 파일.xml는 안녕 내 want to ","terminal_after_digits_\(before) \(client.text)")
            result("terminal_after_digits_\(before)",c,client)
        }
        for (script, expected) in [("3d 10 mm vkdlf.xls ", "3d 10 mm 파일.xls "), ("3 so ", "3 내 ")] {   // 숫자·단위와 한글은 그대로다
            let client = TerminalClient(), c = start(client)
            typeScript(script,c,client); client.beginKeyEvent()
            check(client.text == expected,"terminal_digits_\(script) \(client.text)")
            result("terminal_digits_\(script)",c,client)
        }
    }

    /// 2026-12-31 (#348): 크롬은 바꾼 직후에 물으면 바꾸기 전의 글자로 답한다. 단축키로 영어로 바꾼 낱말도 다음 낱말의 앞말이 된다.
    static func chromiumWordAfterShortcut() {
        // (단축키를 누르기 전의 글, 그 뒤에 치는 것, 나와야 하는 것)
        for (before, next, expected) in [("새 ","go ","to go "), ("가나 새 ","go ","가나 to go "), ("메ㅔㅣㄷ ","so ","apple so "),
                                         ("새 ","rk ","to 가 "), ("사과 ","so ","apple 내 "), ("새 ","rks go ","to 간 해 ")] {
            for typed in [false, true] {
                let (c,h) = freshChromium()
                if typed { typeScript(["새 ":"to ", "가나 새 ":"rksk to ", "메ㅔㅣㄷ ":"", "사과 ":"tkrhk "][before] ?? "",c,h) } else { h.setField(0,text:before); h.sync() }
                guard h.text == before else { continue }   // 저절로 영어로 바뀌는 낱말은 이 경우가 아니다
                shiftSpace(c,h); typeScript(next,c,h)
                check(h.text == expected,"chrome_word_after_shortcut_\(before)\(next)_\(typed) \(h.text)")
                result("chrome_word_after_shortcut_\(before)\(next)_\(typed)",c,h)
            }
        }
        do { // 바꾼 뒤 다른 곳을 눌렀으면 옮긴 자리의 앞말을 본다.
            let (c,h) = freshChromium(); h.setField(0,text:"가나다 \n새 "); h.sync(); shiftSpace(c,h)
            h.beginKeyEvent(); h.selection = NSRange(location: 4, length: 0); h.sync(); typeScript("go ",c,h)
            check(h.text == "가나다 해 \nto ","chrome_word_after_shortcut_moved \(h.text.debugDescription)")
        }
        do { // 앱이 정말 거절했으면 화면이 한글이라 앞말이 되지 않는다.
            let (c,h) = fresh(); h.setField(0,text:"새 "); h.rejectReplacement = true; shiftSpace(c,h); typeScript("go ",c,h)
            check(h.text == "새 해 ","chrome_word_after_shortcut_rejected \(h.text)")
        }
        do { // 커서 앞의 영어를 읽지 않게 꺼 두었으면 지금까지와 같다.
            let (c,h) = freshChromium(); probeDefaults.values[InputInferencePolicy.externalEnglishContextKey] = false
            h.setField(0,text:"새 "); h.sync(); shiftSpace(c,h); typeScript("go ",c,h)
            check(h.text == "to 해 ","chrome_word_after_shortcut_off \(h.text)")
        }
    }

    /// 마우스 단추를 눌렀다. 앱은 입력기가 돌려준 누름으로 커서를 `place`에 옮긴다.
    @discardableResult static func mouse(_ c: HaneulInputController, _ h: ProbeClient, _ type: NSEvent.EventType = .leftMouseDown, to place: Int? = nil) -> Bool {
        let event = NSEvent.mouseEvent(with: type, location: NSPoint(x: 40, y: 40), modifierFlags: [], timestamp: clock, windowNumber: 0,
                                       context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        let handled = c.handle(event, client: h)
        if let place { h.beginKeyEvent(); h.selection = NSRange(location: place, length: 0) }
        return handled
    }

    /// 2026-12-31 (#352): 글자를 치던 채 마우스 단추를 누르면 보이는 그대로 확정하고, 누름은 늘 앱에 돌려준다. 삼키면 Safari에서 첫 번째 누름이 먹지 않는다.
    static func mousePresses() {
        let presses: [NSEvent.EventType] = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        let asked = NSEvent.EventTypeMask([.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown])   // Shift(flagsChanged)와 떼기·끌기·움직임은 받지 않는다
        check(fresh().0.recognizedEvents(nil) == Int(asked.rawValue),"mouse_events_asked")
        for type in presses {
            for (keys, stays) in [("dkssud","안녕"), ("d","ㅇ"), ("apple","메ㅔㅣㄷ"), ("githubfh","github로"), ("ahemsek","모든다")] {
                let (c,h) = fresh(); h.setField(0,text:"가나다 \n"); typeKeys(keys,c,h)
                check(!mouse(c,h,type,to:4) && !c.probeComposer.hasPendingComposition && h.marked.location == NSNotFound && h.text == "가나다 \n" + stays,
                      "mouse_press_commits_\(type.rawValue)_\(keys) \(h.text.debugDescription)")
                typeScript("so ",c,h)
                check(h.text == "가나다 내 \n" + stays,"mouse_press_next_word_\(type.rawValue)_\(keys) \(h.text.debugDescription)")
                result("mouse_press_\(type.rawValue)_\(keys)",c,h)
            }
            do { // 영어 뒤에서 치던 낱말도 바꾸지 않는다. 누른 자리의 앞말은 새로 본다.
                let (c,h) = fresh(); h.setField(0,text:"get \n"); typeScript("want to",c,h); mouse(c,h,type,to:4); typeScript("to ",c,h)
                check(h.text == "get to \nwant 새","mouse_press_context_\(type.rawValue) \(h.text.debugDescription)")
            }
            do { // 누른 것만으로 앱에 묻거나 넣는 것은 없다.
                let (c,h) = fresh(); typeScript("want ",c,h); let before = (h.selectionReads, h.readLengths.count, h.caretReads, h.text)
                check(!mouse(c,h,type) && (h.selectionReads, h.readLengths.count, h.caretReads, h.text) == before,"mouse_press_asks_nothing_\(type.rawValue)")
            }
        }
        for type in [NSEvent.EventType.leftMouseUp, .leftMouseDragged, .mouseMoved] {   // 받겠다고 하지 않은 이벤트가 와도 조합을 건드리지 않는다
            let (c,h) = fresh(); typeKeys("dks",c,h)
            check(!mouse(c,h,type) && c.probeComposer.hasPendingComposition,"mouse_other_events_\(type.rawValue)")
        }
        do { // 슬래시 영어 입력 중에 같은 자리를 누르면 영어가 이어지고, 다른 줄을 누르면 거기서는 한글이다.
            let (c,h) = fresh(); h.setField(0,text:"가 \n"); typeWithSlash("/us",c,h); mouse(c,h); typeWithSlash("r",c,h)
            check(h.text == "가 \n/usr","mouse_press_slash_stays \(h.text.debugDescription)")
            mouse(c,h,to:2); typeWithSlash("so ",c,h)
            check(h.text == "가 내 \n/usr","mouse_press_slash_moved \(h.text.debugDescription)")
        }
        do { // 키를 처리하며 앱의 답을 기다리는 사이에 눌러도 글자를 잃거나 두 번 넣지 않는다.
            for keys in ["r", "rk"] {
                let (c,h) = fresh(); h.setField(0,text:"want "); c.activateServer(h); typeKeys(String(keys.dropLast()),c,h)
                h.beforeSelection = { h.beforeSelection = nil; mouse(c,h) }
                typeKeys(String(keys.last!),c,h); c.commitComposition(h)
                check(h.beforeSelection == nil && h.text == (keys == "r" ? "want ㄱ" : "want ㄱㅏ"),"mouse_press_during_key_\(keys) \(h.text)")
            }
        }
    }

    /// 2026-12-31 (#353): 조합이 없을 때의 누름. 글을 `보내기` 단추로 보내면 칸이 비어 커서가 맨 앞이다. 키만 받는 숨은 칸도 늘 그래서 커서와 글자로는
    /// 구별할 수 없고, 그사이 눌렀는지로 안다. 숫자를 둘 이상 치거나 영어 낱말을 둘 이상 이어 치면 커서를 믿게 되어 누르지 않아도 안다.
    static func mousePressWithoutComposition() {
        for (sent, next, moved, stayed) in [("apple ","so ","내 ","so "), ("want ","to go ","새 해 ","to go "), ("vkdlf.","xls ","틴 ","xls "),
                                            ("100 ","g ","ㅎ ","ㅎ "), ("10","mm ","ㅡㅡ ","ㅡㅡ "), ("apple so ","so ","내 ","내 ")] {
            for pressed in [true, false] {
                let (c,h) = fresh(); typeScript(sent,c,h); if pressed { mouse(c,h) }
                h.setField(0,text:""); typeScript(next,c,h)
                check(h.text == (pressed ? moved : stayed),"mouse_send_\(sent)_\(next)_\(pressed) \(h.text)")
                result("mouse_send_\(sent)_\(next)_\(pressed)",c,h)
            }
        }
        // 같은 자리를 누르고 이어 친 것은 누르지 않은 것과 같다.
        for (first, next, expected) in [("want ","to ","want to "), ("10","kg ","10kg "), ("3 ","mm ","3 mm "), ("vkdlf.","xls ","파일.xls "), ("apple ","so ","apple so ")] {
            let (c,h) = fresh(); typeScript(first,c,h); mouse(c,h); typeScript(next,c,h)
            check(h.text == expected,"mouse_same_place_\(first)_\(next) \(h.text)")
        }
        do { // 앞에 친 것이 한글이어도 누른 자리의 영어를 앞말로 본다(방향키로 옮긴 것과 같다).
            let (c,h) = fresh(); h.setField(0,text:"want \n"); typeScript("dkssud ",c,h); mouse(c,h,to:5); typeScript("to ",c,h)
            check(h.text == "want to \n안녕 ","mouse_reads_new_place \(h.text.debugDescription)")
        }
        do { // 키만 받는 숨은 칸에서도 다른 곳을 눌렀으면 앞말을 잊는다. 그 뒤로는 다시 이어진다.
            let client = KeyOnlyClient(), c = start(client)
            typeScript("want ",c,client); mouse(c,client); typeScript("to want to ",c,client)
            check(client.all == "want 새 want to ","mouse_key_only \(client.all)")
        }
        do { // 커서를 늘 0으로 주고 글자도 주지 않는 앱(Ghostty형)에서는 지금처럼 앞말을 쓴다. 터미널은 눌러도 커서가 옮겨지지 않는다.
            let (c,h) = fresh(); h.frozenSelection = true; h.unreadable = true; typeScript("want ",c,h); mouse(c,h); typeScript("to ",c,h)
            check(h.text == "want to ","mouse_unreadable \(h.text)")
        }
    }

    /// 79번: 사파리는 페이지가 조합하던 칸을 지우거나 창을 띄우면 조합을 제가 끝내고 새 칸으로 옮긴 뒤에야 떠난다고 알린다(2026-12-30 가상 Mac 실측).
    /// 그때 확정하면 앞 칸의 글자가 새 칸에 한 번 더 들어간다. 조합이 아직 앱에 있거나 모르면 지금처럼 확정한다.
    static func leavingAfterTheFieldIsGone() {
        /// 앱이 조합을 스스로 끝내고 다른 칸으로 옮긴다. 입력기에는 알리지 않는다.
        func hostFinishesAndMoves(_ h: ProbeClient, to left: String) {
            h.marked = NSRange(location: NSNotFound, length: 0); h.setField(1,text:left); h.active = 1
        }
        for (left, typed, stays) in [("","dks","안"), ("검색","dks","안"), ("","dkssudgk","안녕하"), ("","githubfh","github로")] {
            let (c,h) = fresh(); typeKeys(typed,c,h); hostFinishesAndMoves(h, to: left)
            c.deactivateServer(h); c.activateServer(h)
            check(h.text == left && !c.probeComposer.hasPendingComposition,"field_gone_\(typed)_\(left) \(h.text)")
            typeScript("sk ",c,h)
            check(h.fields[0].text == stays && h.text == left + "나 ","field_gone_next_\(typed)_\(left) \(h.fields[0].text)|\(h.text)")
            result("field_gone_\(typed)_\(left)",c,h)
        }
        do { // 비밀번호 칸으로 옮겼으면 넣지도, 커서와 글자를 묻지도 않는다.
            let (c,h) = fresh(); typeKeys("dks",c,h); hostFinishesAndMoves(h, to: "")
            let reads = (h.selectionReads, h.readLengths.count)
            InputControllerSessionTests.secureInput = true; c.deactivateServer(h); InputControllerSessionTests.secureInput = false
            check(h.text.isEmpty && !c.probeComposer.hasPendingComposition,"field_gone_password \(h.text)")
            check((h.selectionReads, h.readLengths.count) == reads,"field_gone_password_no_read")
        }
        // 대조: 앱을 바꾸거나 Spotlight를 열어 떠난 것처럼 조합이 아직 앱에 있으면 그 칸에 확정한다. 다른 앱의 비밀번호 칸으로 갔어도 같다.
        for secure in [false, true] {
            let (c,h) = fresh(); typeKeys("dks",c,h)
            InputControllerSessionTests.secureInput = secure; c.deactivateServer(h); InputControllerSessionTests.secureInput = false
            check(h.text == "안" && h.marked.location == NSNotFound,"field_kept_\(secure) \(h.text)")
        }
        // 대조: 조합 범위를 알려 주지 않는 앱, 떠날 때 답을 받지 못한 앱, 알려 주는 앱인지 아직 모르는 첫 글쇠 뒤에는 확정한다.
        for unknown in ["never", "silent", "first_key"] {
            let (c,h) = fresh(); if unknown == "never" { h.reportMissingMarkedRange = true }
            typeKeys(unknown == "first_key" ? "d" : "dks",c,h)
            if unknown == "silent" { h.reportMissingMarkedRange = true; h.reportMissingSelectionRange = true }
            if unknown == "first_key" { h.reportMissingMarkedRange = true }
            c.deactivateServer(h)
            check(h.text == (unknown == "first_key" ? "ㅇ" : "안"),"field_unknown_\(unknown) \(h.text)")
        }
    }

    /// 69번: 키를 처리하며 앱의 답을 기다리는 사이 입력칸을 떠났으면, 그 키의 글자를 조합으로 남겨 두지 않는다.
    static func leavingDuringKey() {
        for wait in ["app", "caret", "text"] {
            let (c,h) = fresh(); h.setField(0,text:"want "); c.activateServer(h)
            func leave() { h.onBundleIdentifier = nil; h.beforeSelection = nil; h.beforeSubstring = nil; c.deactivateServer(h) }
            switch wait {
            case "app": probeDefaults.values[AutoConvertPolicy.disabledAppsKey] = ["local.haneul.other"]; h.onBundleIdentifier = leave
            case "caret": h.beforeSelection = leave
            default: h.beforeSubstring = leave
            }
            typeKeys("r",c,h)
            check(!c.probeComposer.hasPendingComposition && h.marked.location == NSNotFound,"left_during_key_\(wait) \(h.text)")
            h.setField(1,text:""); h.active = 1; c.activateServer(h); typeScript("sk ",c,h)
            check(h.text == "나 ","left_during_key_next_\(wait) \(h.text)")
            // 대조: 떠났다가 바로 돌아온 것이면 이어서 조합한다.
            let (d,g) = fresh(); g.setField(0,text:"want "); d.activateServer(g)
            func blink() { g.onBundleIdentifier = nil; g.beforeSelection = nil; g.beforeSubstring = nil; d.deactivateServer(g); d.activateServer(g) }
            switch wait {
            case "app": probeDefaults.values[AutoConvertPolicy.disabledAppsKey] = ["local.haneul.other"]; g.onBundleIdentifier = blink
            case "caret": g.beforeSelection = blink
            default: g.beforeSubstring = blink
            }
            typeKeys("rk",d,g); d.commitComposition(g)
            check(g.text == "want 가","blinked_during_key_\(wait) \(g.text)")
        }
    }

    /// 앱에 조합 범위를 묻는 사이에 입력칸이 바뀐 경우(#319와 #334가 만나는 자리).
    static func leavingWhileAskingForTheMark() {
        // 떠나는 앱의 답을 기다리는 사이 새 칸이 켜져 글자를 쳤다. 비우는 것은 떠난 칸의 기억뿐이고, 새 칸에서 친 것은 남는다.
        for (first, rest, expected) in [("10","mm ","10mm "), ("16","GB ","16GB "), ("vkdlf.","xml ","파일.xml "), ("want to ","go ","want to go ")] {
            let (c,h) = fresh(); typeKeys("rk",c,h)
            h.beforeMarkedRange = {
                h.beforeMarkedRange = nil; h.marked = NSRange(location: NSNotFound, length: 0); h.setField(1,text:""); h.active = 1
                c.activateServer(h); typeScript(first,c,h)
            }
            c.deactivateServer(h); typeScript(rest,c,h)
            check(h.beforeMarkedRange == nil && h.text == expected,"new_field_while_leaving_\(first)\(rest) \(h.text)")
        }
        // 조합 범위를 처음 묻는 사이에 떠났다. 그 키의 글자는 다음 칸으로 가지 않는다. 떠났다가 바로 돌아온 것이면 이어서 조합한다.
        for returns in [false, true] {
            let (c,h) = fresh(); typeKeys("r",c,h)
            h.beforeMarkedRange = { h.beforeMarkedRange = nil; c.deactivateServer(h); if returns { c.activateServer(h) } }
            typeKeys("k",c,h)
            check(h.beforeMarkedRange == nil && c.probeComposer.hasPendingComposition == returns,"left_during_first_mark_\(returns)")
            if !returns { h.setField(1,text:""); h.active = 1; c.activateServer(h); typeScript("sk ",c,h); check(h.text == "나 ","left_during_first_mark_next \(h.text)") }
        }
    }

    /// 크롬에서 지금 바르게 되는 것들이 그대로인가.
    static func chromiumEverydayTyping() {
        for sent in ["", "dkssud ", "get rid of "] {
            for (keys, expected) in [("apple ","apple "), ("want to go ","want to go "), ("dkssudgktpdy ","안녕하세요 "), ("skeh apple whgdk ","나도 apple 좋아 "), ("i'm ","i'm "),
                                     ("githubdptj ","github에서 "), ("get rid of ","get rid of "), ("rmsep rid ","근데 걍 "), ("10kg ","10kg "), ("a24fmf ","a24를 ")] {
                for slowKeys in [0, 1] {
                    let (c,h) = freshChromium(slowKeys: slowKeys); if !sent.isEmpty { typeScript(sent,c,h); send(c,h) }
                    typeScript(keys,c,h); check(h.text == expected,"chromium_typing_\(sent)_\(keys)_\(slowKeys) \(h.text)")
                    result("chromium_typing_\(sent)_\(keys)_\(slowKeys)",c,h)
                }
            }
        }
    }

    static func keyCode(_ key: String) -> UInt16 {
        let codes: [String: UInt16] = ["a":0,"s":1,"d":2,"f":3,"h":4,"g":5,"z":6,"x":7,"c":8,"v":9,"b":11,"q":12,"w":13,"e":14,
            "r":15,"y":16,"t":17,"o":31,"u":32,"i":34,"p":35,"l":37,"j":38,"k":40,"n":45,"m":46]
        return codes[key.lowercased()]!
    }
}
