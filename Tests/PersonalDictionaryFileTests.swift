import Foundation

// 2026-12-30 (#291): 개인 사전 내보내기·가져오기 파일의 형식 검사. 화면과 설정 도메인은 건드리지 않고, 파일은 임시 폴더에만 만든다.
//   scripts/run_onboarding_tests.sh  (저장소 루트에서 실행)
// 컴파일: IMESources/PersonalDictionary.swift · Sources/Settings/PersonalDictionaryFile.swift

private typealias PDFile = PersonalDictionaryFile

private var failures = 0
private var passes = 0

private func expect(_ condition: Bool, _ label: String) {
    if condition { passes += 1 } else { failures += 1; print("FAIL \(label)") }
}

private func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ label: String) {
    if actual == expected { passes += 1 } else { failures += 1; print("FAIL \(label): expected \(expected), got \(actual)") }
}

private func contents(_ data: Data, _ label: String) -> PDFile.Contents {
    switch PDFile.parse(data) {
    case .success(let value): return value
    case .failure(let error): expect(false, "\(label): 읽지 못함(\(error))"); return PDFile.Contents()
    }
}

private func contents(_ text: String, _ label: String) -> PDFile.Contents { contents(Data(text.utf8), label) }

private func error(_ data: Data) -> PDFile.ReadError? {
    if case .failure(let error) = PDFile.parse(data) { return error }
    return nil
}

/// 유니코드 스칼라까지 같은지 본다(String의 ==는 NFC와 NFD를 같다고 한다).
private func scalars(_ list: [String]) -> [[UInt32]] { list.map { $0.unicodeScalars.map(\.value) } }

/// 화면에서 직접 넣을 수 있는 단어인가. 설정 화면의 `addForce`·`addBlock`이 부르는 함수 그대로다.
private func screenForce(_ line: String) -> [String]? { PersonalDictionary.addingForceEntry(line, to: []) }
private func screenBlock(_ line: String) -> [String]? { PersonalDictionary.normalizedBlockEntry(line).map { [$0] } }

private let sampleForce = PersonalDictionary.forceEntries(["QuickTime", "vismo", "a7R", "don't", "1.5ml", "T800", "got"])
private let sampleBlock = ["apple", "메ㅔㅣㄷ", "애ㅜ'ㅅ", "ㅁ24", "가나다", "1.5ㅢ"].sorted()

// MARK: - 내보내기

private func runExportTests() {
    let text = PDFile.text(force: ["vismo", "QuickTime", "a7R"], block: ["메ㅔㅣㄷ", "apple"])
    expectEqual(text, """
        # 하늘키보드 개인 사전
        # 한 줄에 한 단어씩 적어요.
        # 설정의 개인 사전에서 ‘가져오기...’로 불러올 수 있어요.

        [변환 추가]
        a7R
        QuickTime
        vismo

        [변환 금지]
        apple
        메ㅔㅣㄷ

        """, "내보낸 글 전체(설명 세 줄 + 두 묶음, 다른 정보 없음)")
    expect(!text.unicodeScalars.contains("\r") && !text.hasPrefix("\u{FEFF}"), "줄바꿈은 LF, BOM 없음")

    let bytes = Data(PDFile.text(force: sampleForce, block: sampleBlock).utf8)
    expectEqual(Data(PDFile.text(force: sampleForce, block: sampleBlock).utf8), bytes, "두 번 내보내면 바이트까지 같다")
    var random = SystemRandomNumberGenerator()
    for _ in 0..<20 {
        let shuffled = PDFile.text(force: sampleForce.shuffled(using: &random), block: sampleBlock.shuffled(using: &random))
        expectEqual(Data(shuffled.utf8), bytes, "넣은 순서와 상관없이 바이트까지 같다")
    }
    let empty = contents(PDFile.text(force: [], block: []), "빈 사전")
    expectEqual(empty, PDFile.Contents(), "빈 사전을 내보낸 글도 읽힌다")
}

// MARK: - 왕복·되풀이

private func runRoundTripTests() {
    let exported = PDFile.text(force: sampleForce, block: sampleBlock)
    let parsed = contents(exported, "왕복")
    let first = PDFile.merge(parsed, force: [], block: [])
    expectEqual(scalars(first.force), scalars(sampleForce), "왕복: 변환 추가가 똑같다(대소문자 표기까지)")
    expectEqual(scalars(first.block), scalars(sampleBlock), "왕복: 변환 금지가 똑같다(한글 표기까지)")
    expectEqual([first.added, first.existing, first.skipped], [sampleForce.count + sampleBlock.count, 0, 0], "왕복: 개수")
    expectEqual(PDFile.text(force: first.force, block: first.block), exported, "왕복 뒤 다시 내보내도 같다")

    let second = PDFile.merge(parsed, force: first.force, block: first.block)
    expectEqual(second.force, first.force, "두 번 가져와도 변환 추가 그대로")
    expectEqual(second.block, first.block, "두 번 가져와도 변환 금지 그대로")
    expectEqual([second.added, second.existing, second.skipped], [0, sampleForce.count + sampleBlock.count, 0], "두 번째는 전부 이미 있음")
}

// MARK: - 너그럽게 읽는 것

private func runLenientReadingTests() {
    let exported = PDFile.text(force: sampleForce, block: sampleBlock)
    let expected = contents(exported, "기준")
    func merged(_ value: PDFile.Contents) -> [[[UInt32]]] {
        let result = PDFile.merge(value, force: [], block: [])
        return [scalars(result.force), scalars(result.block)]
    }
    let bom = Data([0xEF, 0xBB, 0xBF])
    let crlf = exported.replacingOccurrences(of: "\n", with: "\r\n")
    let nfd = exported.decomposedStringWithCanonicalMapping
    expect(Data(nfd.utf8) != Data(exported.utf8), "대조군: NFD로 푼 글은 바이트가 다르다")
    let variants: [(String, Data)] = [
        ("BOM", bom + Data(exported.utf8)), ("CRLF", Data(crlf.utf8)), ("CR", Data(exported.replacingOccurrences(of: "\n", with: "\r").utf8)),
        ("NFD(제목·단어 모두)", Data(nfd.utf8)), ("BOM+CRLF+NFD", bom + Data(crlf.decomposedStringWithCanonicalMapping.utf8)),
        ("마지막 줄바꿈 없음", Data(exported.dropLast().utf8)),
    ]
    for (name, data) in variants {
        let value = contents(data, name)
        expectEqual(value.skippedLines, 0, "\(name): 건너뛴 줄 없음")
        expectEqual(merged(value), merged(expected), "\(name): 같은 단어(저장 값의 스칼라까지)")
    }

    let messy = contents("\n\n  # 설명\n#설명\n \t[변환 추가]\t \n\n\t vismo  \n\u{3000}QuickTime\u{A0}\n#apple\n[변환 금지]\n  메ㅔㅣㄷ \n[변환 추가]\nslab\n", "공백·빈 줄·설명")
    expectEqual(messy, PDFile.Contents(force: ["vismo", "QuickTime", "slab"], block: ["메ㅔㅣㄷ"], skippedLines: 0), "앞뒤 공백·빈 줄·# 줄·되풀이된 제목")
    let quotes = PDFile.merge(contents("[변환 추가]\ndon\u{2019}t\n", "곱은 따옴표"), force: [], block: [])
    expectEqual(quotes.force, ["don't"], "곱은 따옴표는 화면에서처럼 '로")
}

// MARK: - 건너뛰는 줄·묶음 제목

private func runSkippedLineTests() {
    let value = contents("""
        머리말 한 줄
        apple
        [변환 추가]
        vismo
        app le
        메ㅔㅣㄷ
        '
        [메모]
        note
        memo
        [변환 금지]
        apple
        apple메
        123
        """, "건너뛰는 줄")
    expectEqual(value, PDFile.Contents(force: ["vismo"], block: ["apple"], skippedLines: 2 + 3 + 3 + 2), "제목 앞 2 · 규칙 밖 3 · 모르는 묶음 3(제목 포함) · 규칙 밖 2")
    let result = PDFile.merge(value, force: ["vismo"], block: [])
    expectEqual([result.added, result.existing, result.skipped], [1, 1, 10], "새 단어 · 이미 있음 · 못 넣은 줄")

    // 제목을 잘못 고친 파일: 아래 단어가 앞 묶음(변환 추가)으로 들어가면 안 된다.
    for broken in ["[변환 금지", "[변환 금지]\u{301}", "[변환금지]", "[금지]", "[ 변환 금지 ]", "[변환 금지] ;"] {
        let wrong = contents("[변환 추가]\nvismo\n\(broken)\napple\n", broken)
        expectEqual(wrong, PDFile.Contents(force: ["vismo"], block: [], skippedLines: 2), "잘못된 제목 \(broken) 아래는 건너뛴다")
    }
    for text in ["", "\n\n", "apple\nbanana\n", "# 하늘키보드 개인 사전\napple\n", "[core]\nname\n", "변환 추가\napple\n"] {
        expectEqual(error(Data(text.utf8)), .notDictionary, "아는 묶음 제목이 없으면 하늘키보드 파일이 아니다: \(text.debugDescription)")
    }
    let duplicated = PDFile.merge(contents("[변환 추가]\nvismo\nvismo\nVISMO\n[변환 금지]\napple\nApple\n", "되풀이"), force: [], block: [])
    expectEqual([duplicated.added, duplicated.existing, duplicated.skipped], [2, 3, 0], "파일 안에서 되풀이된 단어는 한 번만 새 단어")
    expectEqual(duplicated.block, ["apple"], "변환 금지는 대소문자를 가리지 않고 하나")
}

// MARK: - 깨진 파일·큰 파일

private func runBrokenFileTests() {
    let head = Data("[변환 추가]\n".utf8)
    let invalid: [(String, [UInt8])] = [
        ("홀로 선 이어지는 바이트", [0x80]), ("잘린 한글", [0xEB, 0xA9]), ("너무 긴 표현", [0xC0, 0xAF]), ("서로게이트", [0xED, 0xA0, 0x80]),
        ("범위 밖", [0xF4, 0x90, 0x80, 0x80]), ("0xFF", [0xFF]), ("CP949 '가'", [0xB0, 0xA1]),
    ]
    for (name, bytes) in invalid {
        expectEqual(error(head + Data("vismo\n".utf8) + Data(bytes) + Data("\n".utf8)), .notText, "깨진 UTF-8: \(name)")
        expectEqual(error(head + Data("vismo\n".utf8) + Data(bytes)), .notText, "깨진 UTF-8(파일 끝): \(name)")
    }
    let exported = PDFile.text(force: sampleForce, block: sampleBlock)
    for (name, encoding) in [("UTF-16", String.Encoding.utf16), ("UTF-16LE", .utf16LittleEndian), ("UTF-16BE", .utf16BigEndian), ("UTF-32", .utf32)] {
        expectEqual(error(exported.data(using: encoding)!), .notText, "\(name)은 UTF-8이 아니다")
    }
    expectEqual(error(head + Data([0x76, 0x00, 0x69, 0x0A])), .notText, "NUL이 든 파일")
    expectEqual(error(head + Data([0x00])), .notText, "NUL이 끝에 든 파일")

    func padded(_ count: Int) -> Data { head + Data("vismo\n".utf8) + Data(repeating: UInt8(ascii: "\n"), count: count - head.count - 6) }
    expectEqual(contents(padded(PDFile.maxBytes), "상한").force, ["vismo"], "딱 상한 크기는 읽는다")
    expectEqual(error(padded(PDFile.maxBytes + 1)), .tooLarge, "상한보다 1바이트 크면 멈춘다")
    // 상한이 손으로 만든 사전을 막지 않는지: 8글자 단어 1만 개를 내보낸 파일도 들어간다.
    let many = (0..<10_000).map { i in "w" + String(repeating: "x", count: 7 - String(i, radix: 26).count) + String(i, radix: 26).map { $0.isNumber ? String(UnicodeScalar(UInt8(ascii: "q") + UInt8(String($0))!)) : String($0) }.joined() }
    let large = Data(PDFile.text(force: many, block: []).utf8)
    expect(large.count <= PDFile.maxBytes, "단어 1만 개 파일(\(large.count)바이트)이 상한 안")
    expectEqual(PDFile.merge(contents(large, "1만 개"), force: [], block: []).added, Set(many).count, "단어 1만 개 왕복")

    expect(Set(PDFile.ReadError.allCases.map(\.message)).count == PDFile.ReadError.allCases.count, "이유마다 다른 문구")
}

// MARK: - 이상한 줄: 화면에서 못 넣는 단어는 파일로도 못 넣는다

private func runStrangeLineTests() {
    let strange: [(String, String)] = [
        ("제어 문자 SOH", "ap\u{1}ple"), ("제어 문자 BEL", "apple\u{7}"), ("ESC 색 코드", "\u{1B}[31mapple"), ("DEL", "app\u{7F}le"), ("탭 사이", "app\tle"),
        ("세로 탭", "app\u{B}le"), ("쪽 나눔", "app\u{C}le"), ("NEL", "app\u{85}le"), ("줄 구분자", "app\u{2028}le"), ("문단 구분자", "app\u{2029}le"),
        ("폭 없는 공백", "app\u{200B}le"), ("폭 없는 비결합", "app\u{200C}le"), ("폭 없는 결합", "app\u{200D}le"), ("단어 결합", "app\u{2060}le"), ("가운데 BOM", "app\u{FEFF}le"),
        ("앞 BOM", "\u{FEFF}apple"), ("부드러운 하이픈", "app\u{AD}le"), ("오른쪽에서 왼쪽 덮어쓰기", "\u{202E}elppa"), ("방향 격리", "\u{2066}apple\u{2069}"), ("RLM", "apple\u{200F}"), ("LRM", "\u{200E}apple"),
        ("태그 문자", "apple\u{E0061}"), ("변형 선택자", "apple\u{FE0F}"), ("결합 악센트", "apple\u{301}"), ("전각 글자", "ａｐｐｌｅ"), ("키릴 а", "\u{430}pple"),
        ("이모지", "apple🍎"), ("이모지만", "🍎"), ("한글에 폭 없는 공백", "메\u{200B}ㅔㅣㄷ"), ("한글에 방향 문자", "\u{202E}메ㅔㅣㄷ"), ("한글 채움 문자", "메\u{3164}"), ("홀로 선 첫가끝 자모", "\u{1100}"),
        ("옛한글", "\u{1112}\u{119E}\u{11AB}"), ("켈빈 기호", "\u{212A}ing"), ("점 있는 대문자 I", "\u{130}ce"), ("독일어 ß", "stra\u{DF}e"), ("위첨자", "x\u{B2}"), ("아라비아 숫자", "a\u{661}"),
        ("도메인", "apple.com"), ("경로", "../../etc/passwd"), ("셸 문자", "$(id)"), ("따옴표 앞", "'apple"), ("따옴표 둘", "a'b'c"), ("쉼표", "apple,banana"), ("등호", "a=b"), ("숫자뿐", "2026"),
        ("소수뿐", "1.5"), ("수량", "1.5ml"), ("한글 수량", "1.5ㅢ"), ("영한 혼합", "apple메"), ("앞뒤 폭 없는 공백", "\u{200B}apple\u{200B}"), ("앞뒤 전각 공백", "\u{3000}apple\u{3000}"),
    ]
    var accepted = 0
    for (name, line) in strange {
        let value = contents("[변환 추가]\n\(line)\n[변환 금지]\n\(line)\n", name)
        let result = PDFile.merge(value, force: [], block: [])
        expectEqual(scalars(result.force), scalars(screenForce(line) ?? []), "변환 추가: 화면과 같은 판정 — \(name)")
        expectEqual(scalars(result.block), scalars(screenBlock(line) ?? []), "변환 금지: 화면과 같은 판정 — \(name)")
        expectEqual(result.added + result.existing + result.skipped, 2, "두 줄이 빠짐없이 세어진다 — \(name)")
        accepted += result.added
        // U+3164(한글 채움 문자)는 기존 금지 규칙이 호환 자모 범위로 받는다. 화면도 똑같이 받으므로 여기서 따로 막지 않고 뺀다.
        for word in result.force + result.block {
            expect(word.unicodeScalars.filter { $0 != "\u{3164}" }.allSatisfy { !$0.properties.isDefaultIgnorableCodePoint && $0.properties.generalCategory != .control && $0.properties.generalCategory != .format },
                   "보이지 않는 문자가 저장되지 않는다 — \(name)")
        }
    }
    expect(accepted > 0 && accepted < strange.count, "대조군: 받은 것과 거른 것이 모두 있다(\(accepted)/\(strange.count * 2))")

    // 아주 긴 줄. 상한까지는 화면과 같은 판정이고, 넘으면 한 줄로 세고 다음 줄을 읽는다.
    let longest = String(repeating: "a", count: PDFile.maxLineBytes)
    expectEqual(contents("[변환 추가]\n\(longest)\n\(longest)a\nvismo\n", "긴 단어"), PDFile.Contents(force: [longest, "vismo"], block: [], skippedLines: 1), "줄 상한까지는 받고 1바이트 넘으면 건너뛴다")
    // 45글자 영어 낱말(pneumono…coniosis)을 한글 모드에서 친 글자. NFD로 풀려도 들어간다.
    let longestBlock = "ㅔㅜ뎌ㅡㅐㅜㅐㅕㅣㅅㄱ므ㅑㅊ갠채ㅔㅑㅊ냐ㅣㅑ채패ㅣㅊ무ㅐ채ㅜㅑㅐ냔"
    for word in [longestBlock, longestBlock.decomposedStringWithCanonicalMapping] {
        expectEqual(contents("[변환 금지]\n\(word)\n", "가장 긴 낱말").block.count, 1, "가장 긴 낱말의 한글 표기(\(word.utf8.count)바이트)")
    }
    // 결합 문자가 끝없이 이어지는 줄. U+0F73·U+0F75·U+0F81은 결합 순서 값이 0이지만 풀면 결합 문자 둘이 된다.
    for (name, unit) in [("U+0301·U+0316", "\u{301}\u{316}"), ("U+0F73", "\u{F73}"), ("U+0F75", "\u{F75}"), ("U+0F81", "\u{F81}")] {
        for (header, base) in [("변환 추가", "e"), ("변환 금지", "가")] {
            let head = "[\(header)]\n\(base)", tail = "\n[변환 금지]\napple\n"
            let slow = head + String(repeating: unit, count: (PDFile.maxBytes - head.utf8.count - tail.utf8.count) / unit.utf8.count) + tail
            let started = Date()
            expectEqual(contents(slow, name), PDFile.Contents(force: [], block: ["apple"], skippedLines: 1), "\(header): \(name)이 상한까지 이어진 줄은 한 줄로 센다")
            let elapsed = Date().timeIntervalSince(started)
            // 먼저 끊지 않으면 한 줄에 4초가 넘었다(2026-12-30).
            expect(elapsed < 2, "\(header): \(name) 줄을 2초 안에 읽는다: \(String(format: "%.2f", elapsed))초")
        }
    }
}

// MARK: - 합치기

private func runMergeTests() {
    // 추가와 금지에 모두 걸린 단어: 화면에서 넣을 때처럼 양쪽에 다 두고, 판정은 금지가 먼저다.
    let conflict = contents("[변환 추가]\napple\nvismo\n[변환 금지]\nbanana\nvismo\n", "충돌")
    let result = PDFile.merge(conflict, force: ["banana"], block: ["apple"])
    expectEqual(result.force, ["apple", "banana", "vismo"], "충돌: 변환 추가에 다 있다")
    expectEqual(result.block, ["apple", "banana", "vismo"], "충돌: 변환 금지에 다 있다")
    expectEqual([result.added, result.existing, result.skipped], [4, 0, 0], "충돌: 줄마다 새 항목")
    let merged = PersonalDictionary(forceList: result.force, blockList: result.block)
    for word in ["apple", "banana", "vismo"] {
        expect(merged.decision(word: word, hangul: "") == .block, "충돌: 금지가 먼저 — \(word)")
    }

    // 확인 창에 보이는 단어 = 목록에 새로 생기는 단어.
    let shown = PDFile.merge(contents("[변환 추가]\nvismo\nslab\nVISMO\n[변환 금지]\napple\nbanana\n", "보이는 단어"), force: ["slab"], block: ["apple"])
    expectEqual(shown.addedForce, ["VISMO", "vismo"].filter(shown.force.contains), "새로 들어갈 변환 추가")
    expectEqual(shown.addedBlock, ["banana"], "새로 들어갈 변환 금지")

    // 합친 목록의 상한: 파일마다 상한 안이어도 여러 번 가져와 넘으면 넣지 않는다. 넣은 목록은 언제나 다시 가져올 수 있다.
    func words(_ first: String, _ count: Int) -> [String] {
        (0..<count).map { i in first + String([i / 676 % 26, i / 26 % 26, i % 26].map { Character(UnicodeScalar(UInt8(97 + $0))) }) + "xxxx" }
    }
    let half = contents(PDFile.text(force: words("a", 9_000), block: []), "첫 파일"), other = contents(PDFile.text(force: words("b", 9_000), block: []), "둘째 파일")
    let one = PDFile.merge(half, force: [], block: []), both = PDFile.merge(other, force: one.force, block: one.block)
    expect(one.fitsInFile && one.added == 9_000, "파일 하나는 상한 안")
    expect(!both.fitsInFile && both.added == 9_000, "합쳐서 상한을 넘으면 넣지 않는다")
    expect(PDFile.merge(half, force: one.force, block: one.block).fitsInFile, "같은 파일을 다시 가져오는 것은 괜찮다")
    var full = one, letters = "bcdefghijklmnopqrstuvwxyz".map(String.init)[...]
    while let letter = letters.popFirst() {
        let next = PDFile.merge(PDFile.Contents(force: words(letter, 500), block: []), force: full.force, block: full.block)
        if !next.fitsInFile { break }
        full = next
    }
    let again = contents(PDFile.text(force: full.force, block: full.block), "꽉 찬 목록")
    expectEqual(again.force.count, full.force.count, "꽉 찬 목록(\(full.force.count)개)을 내보낸 파일도 다시 읽힌다")

    // 대소문자만 다른 단어.
    let kept = PDFile.merge(contents("[변환 추가]\nquicktime\nQUICKTIME\n", "표기"), force: ["QuickTime"], block: [])
    expectEqual(kept.force, ["QuickTime"], "있던 대문자 표기를 지킨다")
    expectEqual([kept.added, kept.existing], [0, 2], "표기만 다르면 이미 있는 단어")
    let upgraded = PDFile.merge(contents("[변환 추가]\nQuickTime\n", "표기"), force: ["quicktime"], block: [])
    expectEqual(upgraded.force, ["QuickTime"], "소문자뿐이면 파일의 대문자 표기를 더한다")
    expectEqual([upgraded.added, upgraded.existing], [1, 0], "표기가 새로 생기면 새 항목")
    let upgradedDictionary = PersonalDictionary(forceList: upgraded.force, blockList: [])
    expect(upgradedDictionary.decision(word: "quicktime", hangul: "") == .forceConvert, "표기를 더해도 소문자 키열은 그대로 바뀐다")

    // 기존 목록은 하나도 사라지지 않는다. 낱말 몇 개를 겹쳐 뽑아 충돌·표기 차이·되풀이를 많이 만든다.
    let pool = ["apple", "Apple", "APPLE", "quicktime", "QuickTime", "a7r", "a7R", "got", "Got", "don't", "Don\u{2019}t", "1.5ml", "vismo", "메ㅔㅣㄷ", "메ㅔㅣㄷ".decomposedStringWithCanonicalMapping, "애ㅜ'ㅅ", "app le", "123", "ㅁ24"]
    var random = SeededGenerator(state: 20261230)
    var lost = 0, miscounted = 0, unstable = 0, reordered = 0
    for _ in 0..<2_000 {
        func pick() -> [String] { (0..<Int.random(in: 0...8, using: &random)).map { _ in pool.randomElement(using: &random)! } }
        let force = PersonalDictionary.forceEntries(pick()), block = Set(pick().compactMap(PersonalDictionary.normalizedBlockEntry)).sorted()
        let fileForce = pick(), fileBlock = pick()
        let value = contents("[변환 추가]\n" + fileForce.joined(separator: "\n") + "\n[변환 금지]\n" + fileBlock.joined(separator: "\n"), "무작위")
        let result = PDFile.merge(value, force: force, block: block)
        let keys = Set(result.force.compactMap(PersonalDictionary.normalizedForceEntry))
        let after = PersonalDictionary(forceList: result.force, blockList: result.block)
        for word in force {
            // 낱말이 남고, 등록한 대문자 표기도 그대로고, 금지에 걸리지 않는 한 전처럼 바뀐다.
            if !keys.contains(PersonalDictionary.normalizedForceEntry(word)!) { lost += 1 }
            if word.contains(where: \.isUppercase), !result.force.contains(word) { lost += 1 }
            let expected: PersonalDictionary.Decision = after.block.contains(PersonalDictionary.normalizedForceEntry(word)!) ? .block : .forceConvert
            if after.decision(word: word, hangul: "") != expected { lost += 1 }
        }
        if !Set(block).isSubset(of: result.block) { lost += 1 }
        if result.added + result.existing + result.skipped != fileForce.count + fileBlock.count || result.added < 0 || result.existing < 0 { miscounted += 1 }
        let again = PDFile.merge(value, force: result.force, block: result.block)
        if again.force != result.force || again.block != result.block || again.added != 0 { unstable += 1 }
        // 화면이 저장하는 순서와 같아야 다음에 화면에서 단어를 넣어도 목록이 뒤섞이지 않는다.
        if result.force != PersonalDictionary.forceEntries(result.force) || result.block != result.block.sorted() { reordered += 1 }
    }
    expectEqual(lost, 0, "무작위 2,000번: 있던 단어·표기·판정을 잃은 경우")
    expectEqual(miscounted, 0, "무작위 2,000번: 줄 수가 안 맞는 경우")
    expectEqual(unstable, 0, "무작위 2,000번: 두 번째 가져오기가 무언가 바꾼 경우")
    expectEqual(reordered, 0, "무작위 2,000번: 저장 순서가 화면과 다른 경우")
}

private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

// MARK: - 실제 파일

private func runFileTests() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("haneul-dict-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    func failure(_ url: URL) -> PDFile.ReadError? {
        if case .failure(let error) = PDFile.read(url) { return error }
        return nil
    }

    // 설정 화면이 저장하는 방법 그대로.
    let exported = PDFile.text(force: sampleForce, block: sampleBlock)
    let file = folder.appendingPathComponent(PDFile.defaultFileName)
    try exported.write(to: file, atomically: true, encoding: .utf8)
    expectEqual(try Data(contentsOf: file), Data(exported.utf8), "저장한 파일의 바이트 = 내보낸 글(BOM 없음)")
    expectEqual(try PDFile.read(file).get(), contents(exported, "파일 왕복"), "저장한 파일을 다시 읽으면 같다")
    expectEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).count, 1, "임시 파일이 남지 않는다")

    let link = folder.appendingPathComponent("link.txt")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
    expect(failure(link) == nil, "심볼릭 링크는 원본을 읽는다")

    let big = folder.appendingPathComponent("big.txt")
    try (Data("[변환 추가]\nvismo\n".utf8) + Data(repeating: 0x0A, count: 3_000_000)).write(to: big)
    expectEqual(failure(big), .tooLarge, "큰 파일은 상한에서 멈춘다")
    expectEqual(failure(folder), .unreadable, "폴더")
    expectEqual(failure(folder.appendingPathComponent("none.txt")), .unreadable, "없는 파일")
    let locked = folder.appendingPathComponent("locked.txt")
    try exported.write(to: locked, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
    expectEqual(failure(locked), .unreadable, "읽기 권한이 없는 파일")
    let pipe = folder.appendingPathComponent("pipe.txt")
    expectEqual(mkfifo(pipe.path, 0o600), 0, "이름 있는 파이프 준비")
    expectEqual(failure(pipe), .unreadable, "파이프는 열지 않는다(열면 앱이 멈춘다)")
}

// MARK: - 소스 연결

private func runWiringTests() throws {
    // 입력기 타깃은 IMESources·Shared만 컴파일한다(`scripts/test_ime_no_network.py`가 project.yml을 본다). 그 안에서 이 파일을 쓰지 않아야 한다.
    for directory in ["IMESources", "Shared"] {
        let names = try FileManager.default.contentsOfDirectory(atPath: directory).filter { $0.hasSuffix(".swift") }
        expect(!names.isEmpty, "\(directory) 소스를 찾음")
        for name in names {
            let source = try String(contentsOfFile: "\(directory)/\(name)", encoding: .utf8)
            expect(!source.contains("PersonalDictionaryFile"), "입력기에는 파일 가져오기가 없다: \(name)")
        }
    }
    // 확인을 누른 순간에 저장된 목록을 다시 읽고 나서 합친다.
    let screen = try String(contentsOfFile: "Sources/Settings/PersonalDictionarySettingsSection.swift", encoding: .utf8)
    if let start = screen.range(of: "private func importWords("), let end = screen.range(of: "\n    }\n", range: start.upperBound..<screen.endIndex) {
        let body = screen[start.upperBound..<end.lowerBound]
        if let load = body.range(of: "load()"), let merge = body.range(of: "PersonalDictionaryFile.merge(") {
            expect(load.upperBound < merge.lowerBound, "가져오기 확인: 다시 읽은 뒤 합친다")
        } else {
            expect(false, "가져오기 확인: load()와 merge가 있다")
        }
    } else {
        expect(false, "importWords 위치를 찾음")
    }
    expect(screen.contains("write(to: url, atomically: true, encoding: .utf8)"), "내보내기는 한 번에 바꿔 쓴다(atomic)")
    expect(screen.contains("guard preview.fitsInFile else"), "합친 목록이 상한을 넘으면 묻기 전에 멈춘다")
}

@main
struct PersonalDictionaryFileTests {
    static func main() throws {
        runExportTests()
        runRoundTripTests()
        runLenientReadingTests()
        runSkippedLineTests()
        runBrokenFileTests()
        runStrangeLineTests()
        runMergeTests()
        try runFileTests()
        try runWiringTests()
        print("PersonalDictionaryFile: \(passes) passed, \(failures) failed")
        exit(failures == 0 ? 0 : 1)
    }
}
