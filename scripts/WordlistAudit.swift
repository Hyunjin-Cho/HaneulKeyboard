import Foundation
import CoreFoundation

// ═════════════════════════════════════════════════════════════════════════
// WordlistAudit — 영어 사전 후보 검역(스윕) 도구
//
// 실제 IME 코드(KoreanComposer / EnglishDetector / KoreanDictionary)를 그대로
// 컴파일해 쓴다 (파이썬 재구현 금지 원칙). "이 후보 단어를 사전에 넣으면
// 실제로 뭐가 새로 변환되나"는 전부 실코드 shouldConvert()가 답하고,
// 이 파일은 ①두벌식 타이핑 시뮬레이션(실제 KoreanComposer) ②시나리오 호출
// ③결과 비교/CSV만 담당한다. 구조 분류·미도달 진단 "라벨"만 설명용 미러
// (EnglishDetector private 술어와 동일 로직 — 판정에는 미사용, 아래 표시).
//
// EnglishDetector의 사전 Set은 프로세스당 1회 lazy 로드(static let)라서
// "후보 제외 vs 포함" 비교는 프로세스를 나눠 실행한다 — 게이트/로딩 코드
// 무변경 원칙. 2026-11-07 (#175): --bundled-table·--system-words를 주면 배포본과 같은 방식으로 찾고,
// --wordlists의 파일은 그 위에 얹힌다. 오케스트레이션은 scripts/audit_wordlist.sh:
//   1) scan(베이스 사전)   → passA.tsv : 후보가 없을 때의 변환 여부
//   2) scan(베이스+후보)   → passB.tsv : 후보를 넣었을 때의 변환 여부
//   3) merge passA passB  → audit.csv : diff + Tier(F/A/B/C) + 휴리스틱 note
// 범위: 후보 전체 단어와 지정 reach 목록만 검사한다. curated 구성 단어 추가가
// 만드는 다른 붙여쓴 단어의 변화는 그 조합을 별도 reach 목록에 넣어 비교한다.
//
// 서브커맨드 (직접 호출 시):
//   WordlistAudit scan  --candidates F --wordlists p1,p2 --curated p1 \
//                       --korean-dict K [--bundled-table T] [--system-words S]
//   WordlistAudit merge passA.tsv passB.tsv --korean-dict K
//   WordlistAudit reach --words F --wordlists p1,p2 --curated p1 \
//                       --korean-dict K [--bundled-table T] [--system-words S]
//
// 시나리오 3종 (shouldConvert 인자):
//   standalone — 무맥락               (previousEnglishWord: nil)
//   context    — 일반 영어 문맥        (previousEnglishWord: "the", 비트리거)
//   trigger    — 화이트리스트 트리거 문맥 (previousEnglishWord: "want")
// 실제로 치는 꼴 4종 (2026-12-30 #284, 리뷰 49 — 입력기 확정 경로 KoreanComposer.commit으로 쳐 본다):
//   title    — 첫 글자 대문자 (City)     upper    — 전체 대문자 (CITY)
//   number   — 숫자 뒤 (3city)           particle — 조사가 붙은 꼴 (city는)
//
// Tier (merge 출력):
//   F — 검역 실패(2026-12-30 #284). 2차 결과에 없는 낱말, 2차에 사전으로 실리지 않은 낱말, 우리말 보호 대상(표제어·X다 어간·
//       초성체)인데 새로 영어로 바뀌는 낱말. 하나라도 있으면 CSV를 끝까지 쓴 뒤 3으로 끝난다. 예전엔 C(안전)로 적고 0으로 끝났다.
//   A — 한국어처럼 생긴 한글(clean·보호 대상 아님)이 영어 신호 없이 새로 바뀜: 무맥락·숫자 뒤·조사 붙은 꼴, 그리고 Shift가
//       글자를 바꾸는 첫 글자 대문자(바위 → 빠위) → 전수 리뷰 대상
//   B — clean이 신호가 있을 때만 새로 바뀜: 영어 문맥, 대문자. 보호 대상도 첫 자음 대문자(Gksmf=하늘)로는 규칙대로 바뀌므로
//       여기 적는다 → note의 의심 표시(보호 대상·조사결합·활용형)를 우선 리뷰
//   C — 그 밖(깨진 형·변화 없음). 단 class=all_jamo(완성음절 0)가
//       신규 변환되면 note에 ⚠️ — names 파일에서 기본 제외 대상(ㅗㅜㅑ류
//       자모 슬랭 보호).
// ═════════════════════════════════════════════════════════════════════════

// MARK: - 실코드 연결

/// 출력 무시 클라이언트 — 타이핑 시뮬레이션용.
final class NullClient: ComposerClient {
    private(set) var insertedDuringInput = false
    func insertText(_ text: String) { insertedDuringInput = true }
    func setMarkedText(_ text: String) {}
}

/// 단어 하나를 실제 KoreanComposer로 두벌식 타이핑해 한글형을 얻는다.
/// commit(convertEnglish: false)는 화면에 보이던 한글 그대로를 반환한다.
func hangulForm(of word: String) -> String? {
    guard word.count <= 48 else { return nil } // 정확 복합어의 최대 키 길이
    for ch in word where KeyboardLayout2Set.jamo(for: ch) == nil { return nil }
    let client = NullClient()
    let composer = KoreanComposer()
    composer.autoEnglishEnabled = false
    for ch in word { _ = composer.handleInput(String(ch), client: client) }
    // 키 수와 조합 단위 수는 다르다. 실제 composer가 40단위 상한을 넘겨
    // 앞부분을 확정했다면 잘린 나머지를 전체 단어처럼 판정하지 않는다.
    guard !client.insertedDuringInput else { return nil }
    let hangul = composer.commit(to: client) // passive commit = 표시된 한글
    return hangul.isEmpty ? nil : hangul
}

struct Eval {
    let word: String
    let hangul: String
    let cls: String // clean | broken | all_jamo | unmappable
    let inUrimalsaem: Bool
    let standalone: Bool
    let context: Bool
    let trigger: Bool
}

// 2026-10-14: 제품 기본값과 같은 복합어 정책. OFF 비교도 명시적으로 가능하다.
private var dictionaryCompoundEnabled = InputInferencePolicy.dictionaryCompoundDefault

func configureCompound(_ opts: Options) {
    guard let value = opts.values["compound"] else { return }
    switch value {
    case "on": dictionaryCompoundEnabled = true
    case "off": dictionaryCompoundEnabled = false
    default: fail("--compound는 on 또는 off만 가능")
    }
}

/// 후보 단어 1개 평가 — 변환 판정은 전부 실코드 shouldConvert().
/// 모든 word unit은 정확히 1글자(SyllableBuffer.assembled 불변식)라
/// units = 한글형의 글자 분해와 동일하다.
func evaluate(_ raw: String) -> Eval {
    let word = raw.lowercased()
    guard let hangul = hangulForm(of: word) else {
        return Eval(word: word, hangul: "", cls: "unmappable",
                    inUrimalsaem: false, standalone: false, context: false, trigger: false)
    }
    let units = hangul.map(String.init)
    let keys = Array(word)
    return Eval(
        word: word,
        hangul: hangul,
        cls: classify(hangul),
        inUrimalsaem: KoreanDictionary.contains(hangul),
        standalone: EnglishDetector.shouldConvert(units: units, keys: keys,
                                                  dictionaryCompoundsEnabled: dictionaryCompoundEnabled),
        context: EnglishDetector.shouldConvert(units: units, keys: keys,
                                               previousEnglishWord: "the",
                                               dictionaryCompoundsEnabled: dictionaryCompoundEnabled),
        trigger: EnglishDetector.shouldConvert(units: units, keys: keys,
                                               previousEnglishWord: "want",
                                               dictionaryCompoundsEnabled: dictionaryCompoundEnabled)
    )
}

// MARK: - 실제로 치는 꼴 (2026-12-30 #284, 리뷰 49)

/// 확정된 글자를 모으는 클라이언트.
final class TextClient: ComposerClient {
    private(set) var text = ""
    func insertText(_ value: String) { text += value }
    func setMarkedText(_ value: String) {}
}

/// 키를 치고 Space로 확정했을 때 들어가는 글자 — 입력기 확정 경로 그대로다. digits는 바로 앞에 앱으로 보낸 숫자.
func committedText(_ keys: String, after digits: String = "") -> String {
    let client = TextClient()
    let composer = KoreanComposer()
    composer.dictionaryCompoundEnabled = dictionaryCompoundEnabled
    if let last = digits.last {
        composer.completeBoundary(last)
        composer.setSentDigits(digits)
    }
    for key in keys { _ = composer.handleInput(String(key), client: client) }
    composer.commit(to: client, convertEnglish: true)
    return client.text
}

func titled(_ word: String) -> String { word.prefix(1).uppercased() + word.dropFirst() }

/// 조사 붙은 꼴을 볼 조사와 그 키열. 그 앞말이 조사를 받는지만 보므로 흔한 여섯 개로 충분하다
/// (2026-12-30: 실린 사전 네 개 3.7만 낱말에서 한 글자 조사 25개를 다 볼 때와 결과가 같았고 시간은 절반이다).
let probeParticles: [(text: String, keys: String)] = ["은", "는", "이", "가", "을", "에"]
    .filter(EnglishParticleSplitter.particles.contains).compactMap { text in ManualToggle.hangulToKeys(text).map { (text, $0) } }

struct Shapes {
    let title: Bool, upper: Bool, number: Bool, particle: Bool

    init(_ word: String) {
        title = committedText(titled(word)) == titled(word)
        upper = committedText(word.uppercased()) == word.uppercased()
        number = committedText(word, after: "3") == word
        particle = probeParticles.contains { committedText(word + $0.keys) == word + $0.text }
    }
}

/// 검역이 기대는 자료를 하나라도 못 읽으면 결과가 거짓이 된다(전부 "변화 없음"으로 보인다) — 스캔 전에 멈춘다.
/// 2026-12-30 (#284, 12-25 리뷰 english-dict-F-2): 한국어 보호 사전이 없거나 온전하지 않으면 입력기는 변환을 전부 끈다. 예전엔
/// 그 상태로 모든 후보를 C(안전)로 적었다.
func requireKoreanDictionary(_ path: String) {
    KoreanDictionary.wordlistPath = path
    guard KoreanDictionary.isLoaded else { fail("한국어 보호 사전을 온전히 읽지 못함(없음·개수·정렬 확인): \(path)") }
}

func configureDetector(wordlists: [String], curated: [String], koreanDict: String,
                       bundledTable: String?, systemWords: String?) {
    for path in wordlists + curated + [bundledTable, systemWords].compactMap({ $0 })
    where !FileManager.default.isReadableFile(atPath: path) {
        fail("영어 사전을 읽을 수 없음: \(path)")
    }
    // 첫 lookup 전에 설정해야 함 (lazy 1회 로드) — 테스트 하네스와 동일 패턴.
    EnglishDetector.bundledTablePath = bundledTable
    EnglishDetector.systemWordsPath = systemWords
    EnglishDetector.wordlistPaths = wordlists
    EnglishDetector.curatedPaths = Set(curated)
    requireKoreanDictionary(koreanDict)
    // 문맥 프로브 단어가 트리거 목록과 어긋나면 시나리오 의미가 깨진다.
    precondition(!EnglishDetector.whitelistTriggers.contains("the"),
                 "문맥 프로브 'the'가 whitelistTriggers에 들어감 — 프로브 교체 필요")
    precondition(EnglishDetector.whitelistTriggers.contains("want"),
                 "트리거 프로브 'want'가 whitelistTriggers에서 빠짐 — 프로브 교체 필요")
    precondition(probeParticles.count == 6, "조사 프로브가 입력기 조사표에 없음 — 프로브 교체 필요")
}

// MARK: - 구조 분류 (설명용 미러 — EnglishDetector private 술어와 동일 로직)

private let eucKR = String.Encoding(
    rawValue: CFStringConvertEncodingToNSStringEncoding(
        CFStringEncoding(CFStringEncodings.EUC_KR.rawValue)
    )
)

func isCompatJamo(_ ch: Character) -> Bool {
    ch.unicodeScalars.first.map { (0x3131...0x3163).contains($0.value) } ?? false
}

func isCompleteSyllable(_ ch: Character) -> Bool {
    ch.unicodeScalars.first.map { (0xAC00...0xD7A3).contains($0.value) } ?? false
}

/// clean: 완성 음절만 + 전부 KS X 1001 (detector의 brokenAsKorean=false 미러)
/// broken: 자모 노출 / 모음 시작(자모의 부분집합) / 비완성형 음절 포함
/// all_jamo: 완성 음절 0개 — names 파일 기본 제외 대상 (자모 슬랭 보호)
func classify(_ hangul: String) -> String {
    let chars = Array(hangul)
    if !chars.contains(where: isCompleteSyllable) { return "all_jamo" }
    if chars.contains(where: isCompatJamo) { return "broken" }
    // KS X 1001 밖 음절 (EUC-KR 인코딩 가능 = 멤버십, 햏은 의도 슬랭 예외)
    if chars.contains(where: { isCompleteSyllable($0) && $0 != "햏"
        && String($0).data(using: eucKR) == nil }) {
        return "broken"
    }
    return "clean"
}

// MARK: - 한글 휴리스틱 (Tier B 정렬용)

/// 끝 음절의 받침을 제거한 형태 (했→해) — 활용형 의심 휴리스틱용.
func finalStrippedForm(_ hangul: String) -> String? {
    let scalars = Array(hangul.unicodeScalars)
    guard let last = scalars.last, (0xAC00...0xD7A3).contains(last.value) else { return nil }
    let idx = Int(last.value) - 0xAC00
    guard idx % 28 != 0, let base = UnicodeScalar(0xAC00 + (idx / 28) * 28) else { return nil }
    return String(String.UnicodeScalarView(scalars.dropLast())) + String(Character(base))
}

/// 마지막 음절을 제거한 형태 (학교에→학교) — 조사결합 의심 휴리스틱용.
func lastSyllableRemovedForm(_ hangul: String) -> String? {
    guard hangul.count >= 2 else { return nil }
    let stem = String(hangul.dropLast())
    guard stem.allSatisfy(isCompleteSyllable) else { return nil }
    return stem
}

// MARK: - 입출력 헬퍼

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(("오류: " + message + "\n").data(using: .utf8)!)
    exit(1)
}

func note(_ message: String) {
    FileHandle.standardError.write((message + "\n").data(using: .utf8)!)
}

func readWords(_ path: String) -> [String] {
    guard let content = try? String(contentsOfFile: path, encoding: .utf8) else {
        fail("파일을 읽을 수 없음: \(path)")
    }
    var seen = Set<String>()
    var out: [String] = []
    for line in content.split(separator: "\n") {
        let w = line.trimmingCharacters(in: .whitespaces).lowercased()
        guard !w.isEmpty, !w.hasPrefix("#"), seen.insert(w).inserted else { continue }
        out.append(w)
    }
    return out
}

/// EnglishDetector.loadWords와 동일 필터의 설명용 미러 — reach 진단 라벨
/// 전용 (변환 판정에는 절대 미사용). exact 멤버십만 (활용형 fallback 없음).
func mirrorLoadWords(_ paths: [String]) -> Set<String> {
    var set = Set<String>()
    for path in paths {
        guard let content = try? String(contentsOfFile: path, encoding: .utf8) else { continue }
        for line in content.split(separator: "\n") {
            guard line.count >= 3,
                  let first = line.unicodeScalars.first, (0x61...0x7A).contains(first.value),
                  line.allSatisfy({ $0.isASCII && $0.isLetter }) else { continue }
            set.insert(line.lowercased())
        }
    }
    return set
}

func csvQuote(_ s: String) -> String {
    "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
}

struct Options {
    var positional: [String] = []
    var values: [String: String] = [:]
}

func parseArgs(_ args: [String]) -> Options {
    var opts = Options()
    var i = 0
    while i < args.count {
        let a = args[i]
        if a.hasPrefix("--") {
            let known: Set<String> = ["--candidates", "--words", "--wordlists", "--curated", "--korean-dict", "--compound",
                                      "--bundled-table", "--system-words"]
            guard known.contains(a) else { fail("알 수 없는 옵션: \(a)") }
            guard i + 1 < args.count else { fail("\(a) 값 누락") }
            opts.values[String(a.dropFirst(2))] = args[i + 1]
            i += 2
        } else {
            opts.positional.append(a)
            i += 1
        }
    }
    return opts
}

func requirePaths(_ opts: Options, _ key: String) -> [String] {
    guard let raw = opts.values[key] else { fail("--\(key) 필요") }
    return raw.split(separator: ",").map(String.init)
}

// MARK: - scan

func runScan(_ args: [String]) {
    let opts = parseArgs(args)
    configureCompound(opts)
    guard let candidates = opts.values["candidates"] else { fail("--candidates 필요") }
    let wordlists = requirePaths(opts, "wordlists")
    let curated = opts.values["curated"].map { $0.split(separator: ",").map(String.init) } ?? []
    guard let koreanDict = opts.values["korean-dict"] else { fail("--korean-dict 필요") }
    configureDetector(wordlists: wordlists, curated: curated, koreanDict: koreanDict,
                      bundledTable: opts.values["bundled-table"], systemWords: opts.values["system-words"])
    note("검역 범위: 후보 전체 단어만. 구성 단어 추가로 생기는 다른 조합은 별도 reach 목록으로 비교하세요.")

    // TSV: word, hangul, class, in_urimalsaem, standalone, context, trigger, title, upper, number, particle, known
    // known = 지금 구성에서 영어 낱말로 찾히는가. 2차 검사에서 0이면 후보가 사전으로 실리지 않은 것이라 비교가 헛것이 된다.
    for word in readWords(candidates) {
        let e = evaluate(word)
        let shapes = Shapes(e.word)
        let flags = [e.inUrimalsaem, e.standalone, e.context, e.trigger,
                     shapes.title, shapes.upper, shapes.number, shapes.particle,
                     EnglishDetector.isExplicitEnglishContextWord(e.word)]
        print(([e.word, e.hangul, e.cls] + flags.map { $0 ? "1" : "0" }).joined(separator: "\t"))
    }
}

// MARK: - merge

struct ScanRow {
    let word: String, hangul: String, cls: String
    let veto: Bool, standalone: Bool, context: Bool, trigger: Bool
    let title: Bool, upper: Bool, number: Bool, particle: Bool, known: Bool
}

/// 스캔 결과를 적힌 순서대로 읽는다. 모양이 다른 줄은 건너뛰지 않고 멈춘다(예전엔 말없이 버려 그 낱말이 비교에서 빠졌다).
func readScan(_ path: String) -> [ScanRow] {
    guard let content = try? String(contentsOfFile: path, encoding: .utf8) else {
        fail("스캔 결과를 읽을 수 없음: \(path)")
    }
    return content.split(separator: "\n").map { line in
        let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        guard f.count == 12 else { fail("스캔 결과의 줄 모양이 다름: \(path) — \(line)") }
        return ScanRow(word: f[0], hangul: f[1], cls: f[2],
                       veto: f[3] == "1", standalone: f[4] == "1", context: f[5] == "1", trigger: f[6] == "1",
                       title: f[7] == "1", upper: f[8] == "1", number: f[9] == "1", particle: f[10] == "1",
                       known: f[11] == "1")
    }
}

/// 사전에 무엇을 넣어도 영어로 바뀌면 안 되는 한글 — 입력기의 veto(표제어·X다 어간)와 초성체 목록.
func isProtected(_ hangul: String) -> Bool {
    KoreanDictionary.contains(hangul) || KoreanDictionary.contains(hangul + "다")
        || EnglishDetector.protectedSlang.contains(hangul)
}

/// 검역에서 실패(F)가 나온 경우의 종료 코드. CSV는 끝까지 쓴 뒤다(도구 오류의 1과 구분한다).
let auditFailedStatus: Int32 = 3

func runMerge(_ args: [String]) {
    let opts = parseArgs(args)
    guard opts.positional.count == 2 else { fail("merge passA.tsv passB.tsv 필요") }
    guard let koreanDict = opts.values["korean-dict"] else { fail("--korean-dict 필요") }
    requireKoreanDictionary(koreanDict) // 보호 대상·휴리스틱(조사/활용 의심)용

    let first = readScan(opts.positional[0]), second = readScan(opts.positional[1])
    let passA = Dictionary(first.map { ($0.word, $0) }, uniquingKeysWith: { a, _ in a })
    let passB = Dictionary(second.map { ($0.word, $0) }, uniquingKeysWith: { a, _ in a })

    enum Kind { case plain, context, capital }
    struct Out {
        let row: String
        let tier: String
        let suspicious: Bool
    }
    var outs: [Out] = []
    var tierCount: [String: Int] = [:]
    var allJamoNew = 0
    func append(_ a: ScanRow, _ b: ScanRow, tier: String, notes: [String], suspicious: Bool = false) {
        outs.append(Out(row: csvRow(a, b, tier: tier, note: notes.joined(separator: "; ")), tier: tier, suspicious: suspicious))
        tierCount[tier, default: 0] += 1
    }

    for a in first + second.filter({ passA[$0.word] == nil }) {
        guard passA[a.word] != nil, let b = passB[a.word] else {
            append(a, a, tier: "F", notes: ["검역 실패: \(passA[a.word] == nil ? "1차" : "2차") 결과에 없음 — 다시 돌릴 것"])
            continue
        }
        // 꼴마다 새로 바뀌는지와 그때 화면의 한글. capital = 대문자가 영어 신호인 꼴 — 첫 자음 대문자는 보호 대상도 바꾸는 것이
        // 입력기 규칙이고, 전체 대문자로 한국어를 치는 일은 없다. 첫 글자 Shift가 글자를 바꾸면(ㅂ → ㅃ) 한국어로도 치는 꼴이다.
        let titleForm = hangulForm(of: titled(a.word)) ?? "", upperForm = hangulForm(of: a.word.uppercased()) ?? ""
        let shapes: [(label: String, before: Bool, after: Bool, hangul: String, kind: Kind)] = [
            ("무맥락", a.standalone, b.standalone, a.hangul, .plain),
            ("숫자 뒤", a.number, b.number, a.hangul, .plain),
            ("조사 붙은 꼴", a.particle, b.particle, a.hangul, .plain),
            ("첫 글자 대문자", a.title, b.title, titleForm, titleForm == a.hangul ? .capital : .plain),
            ("영어 문맥", a.context, b.context, a.hangul, .context),
            ("트리거 문맥", a.trigger, b.trigger, a.hangul, .context),
            ("전체 대문자", a.upper, b.upper, upperForm, .capital),
        ]
        let new = shapes.filter { !$0.before && $0.after }
        let broken = new.filter { $0.kind != .capital && isProtected($0.hangul) }
        let koreanLike = new.filter { classify($0.hangul) == "clean" }

        var notes: [String] = []
        var suspicious = false
        if a.cls == "unmappable" {
            notes.append("두벌식 검사 범위 밖(비알파벳 또는 길이 상한) — 수동 확인")
        } else if !b.known {
            append(a, b, tier: "F", notes: ["검역 실패: 2차 검사에 사전으로 실리지 않음 — 후보 파일과 로더 조건 확인"])
            continue
        }
        var tier = "C"
        if !broken.isEmpty {
            tier = "F"
            notes.append("검역 실패: 우리말 보호 대상이 새로 영어로 바뀜(\(broken.map(\.label).joined(separator: "·")))")
        } else if koreanLike.contains(where: { $0.kind == .plain }) {
            tier = "A"
        } else if !koreanLike.isEmpty {
            tier = "B"
        }
        if a.veto {
            notes.append("우리말샘 등재(veto) — 구조 룰 변환 불가")
        }
        if a.cls == "all_jamo" {
            notes.append("⚠️ 전부 자모(완성음절 0) — names 기본 제외 권장(ㅗㅜㅑ류 슬랭 보호)")
            if new.contains(where: { $0.kind != .capital }) { allJamoNew += 1 }
        }
        if tier == "A" {
            notes.append(koreanLike.contains { $0.label == "무맥락" }
                         ? "무맥락 신규 변환(R5) — 전수 리뷰 대상" : "신호 없이 신규 변환 — 전수 리뷰 대상")
        }
        if tier != "C" {
            notes.append("새로 바뀌는 꼴: " + new.map { $0.hangul == a.hangul ? $0.label : "\($0.label)(\($0.hangul))" }
                .joined(separator: "·"))
        }
        if tier == "A" || tier == "B" {
            var seen = Set<String>()
            for form in koreanLike.map(\.hangul) where seen.insert(form).inserted {
                if isProtected(form) {
                    notes.append("보호 대상인데 대문자로는 바뀜('\(form)' — 첫 자음 대문자 규칙)")
                    suspicious = true
                    continue
                }
                if let stem = lastSyllableRemovedForm(form), KoreanDictionary.contains(stem) {
                    notes.append("조사결합 의심('\(stem)' 등재)")
                    suspicious = true
                }
                if let stripped = finalStrippedForm(form), KoreanDictionary.contains(stripped) {
                    notes.append("활용형 의심('\(stripped)' 등재)")
                    suspicious = true
                }
            }
        }
        if new.isEmpty, !a.veto, a.cls != "unmappable" {
            notes.append(shapes.contains { $0.before }
                         ? "변화 없음(베이스에서 이미 변환)" : "변화 없음(여전히 미도달)")
        }
        append(a, b, tier: tier, notes: notes, suspicious: suspicious)
    }

    // 리뷰 순서: F → A 전체 → B(의심 먼저) → C. 그룹 내 입력 순서 유지(stable).
    let rank: [String: Int] = ["F": 0, "A": 1, "B": 2, "C": 3]
    let sorted = outs.enumerated().sorted {
        let l = ($0.element, $0.offset), r = ($1.element, $1.offset)
        let lk = (rank[l.0.tier] ?? 9, l.0.suspicious ? 0 : 1, l.1)
        let rk = (rank[r.0.tier] ?? 9, r.0.suspicious ? 0 : 1, r.1)
        return lk < rk
    }.map(\.element)

    print("word,hangul_form,class,in_urimalsaem,standalone_before,standalone_after,"
        + "context_before,context_after,trigger_before,trigger_after,"
        + "title_before,title_after,upper_before,upper_after,number_before,number_after,particle_before,particle_after,tier,note")
    for out in sorted { print(out.row) }

    let failed = tierCount["F", default: 0]
    note("─ 검역 요약: Tier A \(tierCount["A", default: 0]) / "
        + "B \(tierCount["B", default: 0]) / C \(tierCount["C", default: 0])"
        + (failed > 0 ? " / ✗ 검역 실패(F) \(failed)" : "")
        + (allJamoNew > 0 ? " / ⚠️ 전부-자모 신규 변환 \(allJamoNew)건 (제외 권장)" : ""))
    if failed > 0 { exit(auditFailedStatus) }
}

func csvRow(_ a: ScanRow, _ b: ScanRow, tier: String, note: String) -> String {
    [a.word, a.hangul, a.cls, a.veto ? "1" : "0",
     a.standalone ? "1" : "0", b.standalone ? "1" : "0",
     a.context ? "1" : "0", b.context ? "1" : "0",
     a.trigger ? "1" : "0", b.trigger ? "1" : "0",
     a.title ? "1" : "0", b.title ? "1" : "0",
     a.upper ? "1" : "0", b.upper ? "1" : "0",
     a.number ? "1" : "0", b.number ? "1" : "0",
     a.particle ? "1" : "0", b.particle ? "1" : "0",
     tier, csvQuote(note)].joined(separator: ",")
}

// MARK: - reach (도달성 — and-class 구멍 자동 탐지)

func runReach(_ args: [String]) {
    let opts = parseArgs(args)
    configureCompound(opts)
    guard let wordsFile = opts.values["words"] else { fail("--words 필요") }
    let wordlists = requirePaths(opts, "wordlists")
    let curatedList = opts.values["curated"].map { $0.split(separator: ",").map(String.init) } ?? []
    guard let koreanDict = opts.values["korean-dict"] else { fail("--korean-dict 필요") }
    let bundledTable = opts.values["bundled-table"], systemWords = opts.values["system-words"]
    configureDetector(wordlists: wordlists, curated: curatedList, koreanDict: koreanDict,
                      bundledTable: bundledTable, systemWords: systemWords)

    // 진단 라벨 전용 미러 세트 (판정은 위 evaluate의 실코드가 담당)
    let broadMirror = mirrorLoadWords(wordlists + [bundledTable, systemWords].compactMap { $0 })
    let curatedMirror = mirrorLoadWords(curatedList)

    print("word,hangul_form,class,in_urimalsaem,standalone,context,trigger,reached,diagnosis")
    var gaps = 0
    var unsupported = 0
    note("검사 범위: 소문자 기본 사전/문맥 3종. 개인 사전·축약형·영숫자 이름·Shift·실제 앱 이벤트는 core/GUI 검사 대상입니다.")
    note("정확 복합어 정책: \(dictionaryCompoundEnabled ? "ON" : "OFF") (제품 기본 ON, --compound off로 비교)")
    for word in readWords(wordsFile) {
        let e = evaluate(word)
        let reached = e.standalone || e.context || e.trigger
        if e.cls == "unmappable" { unsupported += 1 }
        else if !reached { gaps += 1 }
        let row = [e.word, e.hangul, e.cls, e.inUrimalsaem ? "1" : "0",
                   e.standalone ? "1" : "0", e.context ? "1" : "0",
                   e.trigger ? "1" : "0", reached ? "1" : "0",
                   csvQuote(diagnose(e, broad: broadMirror, curated: curatedMirror))]
        print(row.joined(separator: ","))
    }
    note("─ 도달성 요약: 미도달 \(gaps)건 · 검사 불가 \(unsupported)건 (검사 불가는 실패 판정이 아님)")
}

func diagnose(_ e: Eval, broad: Set<String>, curated: Set<String>) -> String {
    if e.cls == "unmappable" { return "검사 범위 밖(비알파벳 또는 길이 상한)" }
    if e.standalone, dictionaryCompoundEnabled, !broad.contains(e.word),
       !EnglishDetector.shouldConvert(units: e.hangul.map(String.init), keys: Array(e.word),
                                      dictionaryCompoundsEnabled: false),
       let parts = EnglishDetector.dictionaryCompoundParts(e.word) {
        return "도달:정확 복합어(\(parts.0)+\(parts.1))"
    }
    if e.standalone { return "도달:무맥락(\(standaloneRuleGuess(e)))" }
    if e.context { return "도달:영어문맥(R2/override/화이트리스트)" }
    if e.trigger { return "도달:트리거전용(새→to류 화이트리스트)" }
    // 미도달 — 이유 추정 (라벨은 미러 기반, 참고용)
    if e.inUrimalsaem { return "미도달:veto('\(e.hangul)' 우리말샘 등재)" }
    if EnglishDetector.protectedSlang.contains(e.hangul) { return "미도달:보호 슬랭" }
    let keys = Array(e.word)
    if keys.count >= 2, Set(keys).count == 1 { return "미도달:동일키 가드" }
    if !broad.contains(e.word) {
        return dictionaryCompoundEnabled
            ? "미도달:exact 사전/허용된 정확 복합어 불일치"
            : "미도달:영어 사전 미등재(exact 기준), 복합어 OFF"
    }
    if e.cls == "clean" {
        if e.hangul.count == 1 {
            return "★미도달:and-class(clean 1음절 — shortWords 채널만 가능, 불변식 주석 확인)"
        }
        if !curated.contains(e.word) {
            return "미도달 추정:clean 2음절+ — curated 등재 시 R5 후보(개별 검역 필요)"
        }
    }
    return "미도달:기타(수동 확인)"
}

func standaloneRuleGuess(_ e: Eval) -> String {
    if e.cls == "clean" { return "추정:R5 curated 2음절+/명시 예외" }
    let consonantOnly = e.hangul.unicodeScalars.allSatisfy { (0x3131...0x314E).contains($0.value) }
    if consonantOnly, e.hangul.count >= 4 { return "자음열4+" }
    if let first = e.hangul.unicodeScalars.first, (0x314F...0x3163).contains(first.value) {
        return "R1/MAIN"
    }
    return "MAIN/R3"
}

// MARK: - main

@main
struct WordlistAudit {
    static func main() {
        var args = Array(CommandLine.arguments.dropFirst())
        guard !args.isEmpty else { usage() }
        let cmd = args.removeFirst()
        switch cmd {
        case "scan": runScan(args)
        case "merge": runMerge(args)
        case "reach": runReach(args)
        default: usage()
        }
    }

    static func usage() -> Never {
        note("""
        WordlistAudit — 영어 사전 후보 검역 (scripts/audit_wordlist.sh 경유 권장)
          scan  --candidates F --wordlists p1,p2 --curated p1 --korean-dict K [--bundled-table T] [--system-words S] [--compound on|off]
          merge passA.tsv passB.tsv --korean-dict K
          reach --words F --wordlists p1,p2 --curated p1 --korean-dict K [--bundled-table T] [--system-words S] [--compound on|off]
        """)
        exit(2)
    }
}
