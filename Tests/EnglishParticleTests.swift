import Foundation

// 실사전 + 실제 조합기/활성 경계/되돌리기 순수 경로. OS IMK 검사는 수동 검사표에 따로 둔다.
/// 2026-11-06 (#152): 입력 중 영어가 비치는 것과 어간 오변환을 막는다. 기준은 docs/input-conversion-rules.md의 P13과 어간 거부.
private func runLivePreviewHoldTests() {
    func typing(_ keys: String) -> (showedLatin: Bool, committed: String) {
        let composer = KoreanComposer()
        let client = FakeClient()
        var showed = false
        for key in keys {
            _ = composer.handleInput(String(key), client: client)
            if client.marked.contains(where: { $0.isASCII && $0.isLetter }) { showed = true }
        }
        composer.commit(to: client, convertEnglish: true)
        return (showed, client.committedText)
    }
    // 더 긴 우리말로 이어지는 동안에는 영어를 비치지 않는다.
    for (keys, word) in [("gptrkfflrp", "헷갈리게"), ("gptrkfflsms", "헷갈리는"), ("diskdlwm", "야나이즈"),
                         ("cmdhksk", "츠와나"), ("tidrkd", "샹강"), ("cmfmfm", "츠르르"), ("epfldpfm", "데리에르")] {
        let result = typing(keys)
        expect(result.showedLatin, false, "#152 입력 중 영어 없음: \(word)")
        expect(result.committed, word, "#152 확정은 한글: \(word)")
    }
    // 그대로 끝내면 확정은 영어+조사다. 미리보기만 미룬다.
    for (keys, expected) in [("gptrk", "gpt가"), ("diskdl", "disk이"), ("cmdhk", "cm와")] {
        let result = typing(keys)
        expect(result.showedLatin, false, "#152 미리보기 미룸: \(expected)")
        expect(result.committed, expected, "#152 확정 유지: \(expected)")
    }
    // 우리말로 이어질 수 없는 조합은 미리보기를 계속 보여 준다.
    for (keys, expected) in [("gptsms", "gpt는"), ("gptfmf", "gpt를"), ("anddl", "and이"), ("whork", "who가")] {
        let result = typing(keys)
        expect(result.showedLatin, true, "#152 미리보기 유지: \(expected)")
        expect(result.committed, expected, "#152 미리보기 유지 확정: \(expected)")
    }
    // X다가 표제어면 X는 어간이다. 단독으로도, 조사처럼 보이는 어미가 붙어도 한글이다.
    for (keys, word) in [("dix", "얕"), ("dixdms", "얕은"), ("dixdmf", "얕을"), ("dixrp", "얕게"),
                         ("dixdmsanf", "얕은물"), ("epfl", "데리"), ("epfldp", "데리에")] {
        let result = typing(keys)
        expect(result.showedLatin, false, "#152 어간 입력 중: \(word)")
        expect(result.committed, word, "#152 어간 확정: \(word)")
    }
    // 앞부분 검사 자체: 받침이 더 붙는 경우, 다음 글자로 넘어가는 경우, 이어질 말이 없는 경우.
    expect(KoreanDictionary.mayContinue("헷가"), true, "#152 헷가 → 헷갈리다")
    expect(KoreanDictionary.mayContinue("헷는"), false, "#152 헷는은 이어질 말 없음")
    expect(KoreanDictionary.mayContinue("얕은"), true, "#152 얕은 → 얕은꾀")
    expect(KoreanDictionary.mayContinue("낱"), true, "#152 낱 → 낱말")
    expect(KoreanDictionary.mayContinue("가ㄱ"), false, "#152 끝이 낱자면 검사하지 않는다")
    expect(KoreanDictionary.mayContinue(""), false, "#152 빈 문자열")
    // 이진 탐색의 전제: 표제어 파일이 UTF-8 바이트 순이다.
    if let text = try? String(contentsOfFile: "Resources/IM/korean_words.txt", encoding: .utf8) {
        let lines = text.split(separator: "\n").filter { !$0.hasPrefix("#") }.map { Array($0.utf8) }
        expect(zip(lines, lines.dropFirst()).allSatisfy { $0.lexicographicallyPrecedes($1) }, true,
               "#152 korean_words.txt는 바이트 순 정렬")
    } else {
        expect(false, true, "#152 korean_words.txt 읽기")
    }
}

/// 2026-11-08 (#202, 오너): I(ㅑ) 뒤 조사. 예전엔 ㅑ를은 한글로 남고 ㅑ가·ㅑ는은 Irk·Isms가 됐다.
private func runPronounIParticleTests() {
    func keys(_ english: String, _ particle: String) -> String { english + ManualToggle.hangulToKeys(particle)! }
    for particle in ["는", "가", "를", "의", "에", "도", "와", "랑", "에게", "보다", "처럼", "로", "만", "에서"] {
        expect(type(keys("I", particle)).committedText, "I" + particle, "#202 I+\(particle)")
        expect(type(keys("i", particle)).committedText, "i" + particle, "#202 i+\(particle) — 친 대소문자 그대로")
    }
    // 단어 전체가 영어 사전 낱말로 바뀌던 두 경우. 이제는 I+조사로 읽는다.
    expect(type("Irk").committedText, "I가", "#202 Irk가 아니라 I가")
    expect(type("Isms").committedText, "I는", "#202 Isms가 아니라 I는")
    // 입력 중에도 I는으로 보인다.
    let composer = KoreanComposer(); let client = FakeClient()
    for key in keys("I", "는") { _ = composer.handleInput(String(key), client: client) }
    expect(client.marked, "I는", "#202 입력 중 미리보기")
    // I 단독과 문맥 변환은 그대로다.
    expect(type("I").committedText, "I", "#202 I 단독")
    expect(typeWords(["I", "go", "to"]) == ["I", "go", "to"], true, "#202 I 뒤 문맥 변환 유지(해→go, 새→to)")
    // 다른 한 글자(A·B 같은 변수)는 조사를 떼지 않는다. ㅠ는(우는 표정) 같은 한글 입력과 겹친다.
    // (bsms·ark처럼 단어 전체가 영어 낱말이면 예전처럼 그 낱말로 바뀐다 — 이번 변경과 무관.)
    expect(type(keys("b", "는")).committedText != "b는", true, "#202 한 글자 b는 조사 분리 안 함")
    expect(type(keys("a", "가")).committedText != "a가", true, "#202 한 글자 a는 조사 분리 안 함")
    // 단어 전체가 영어 낱말이면 조사를 떼지 않는 관문은 I 말고는 그대로다.
    expect(type("smirk").committedText, "smirk", "#202 smirk는 smi가가 아니다")
    // 앞이 우리말이면 그대로다(한글 표제어 거부는 I에도 같다).
    expect(EnglishParticleSplitter.allowsPrefix("I"), true, "#202 I 허용")
    expect(EnglishParticleSplitter.allowsPrefix("a"), false, "#202 a 불허")
}

/// 2026-11-10 (#220): 서술격 조사 '이다'의 꼴. 단위·영어 뒤 `예요`·`이에요`·`야`·`라`가 자모로 남았다(20ㅡㅠ예요).
/// 목록 전체 × github(확정·미리보기·Shift 동등)와 × T800·a24는 아래 기존 반복이 이미 본다. 여기선 숫자+단위 경로와 우리말 보호를 본다.
private func runCopulaParticleTests() {
    func raw(_ prefix: String, _ particle: String) -> String { prefix + ManualToggle.hangulToKeys(particle)! }
    func hangul(_ keys: String) -> String { ManualToggle.keysToHangul(keys)! }
    // 숫자+단위: 실제 컨트롤러처럼 숫자를 먼저 앱에 넣고 단위+조사를 조합한다.
    for (prefix, particle) in [("20MB", "예요"), ("20MB", "라"), ("20MB", "야"), ("20MB", "입니다"), ("20MB", "라서"),
                               ("10kg", "이에요"), ("10kg", "이야"), ("10kg", "인데"), ("10kg", "인데요"), ("3km", "예요"),
                               ("100ml", "이라고"), ("1.5kg", "이에요"),
                               // 2026-11-10 (#220 2차): 과거형·추측·관형형
                               ("20MB", "였어요"), ("10kg", "이었어요"), ("20MB", "일거예요"), ("20MB", "인"), ("10kg", "일걸요"),
                               ("3km", "였다"), ("100ml", "일까요"),
                               // 2026-11-10 (#220 3차): 연결·조건·인용 꼴과 비표준 표기
                               ("20MB", "면"), ("10kg", "이면"), ("20MB", "지만"), ("10kg", "이지만"), ("3km", "라는"),
                               ("100ml", "이라면"), ("20MB", "여도"), ("10kg", "이어서"), ("10kg", "이였어요"), ("20MB", "일꺼야")] {
        expect(typeViaController(raw(prefix, particle)).committedText, prefix + particle, "#220 단위+이다 꼴: \(prefix)\(particle)")
    }
    // 숫자 덕에만 단위로 읽히는 표기(16GB의 GB=휴, 35mm의 mm=ㅡㅡ)도 이다 꼴은 다른 조사와 같은 결과를 낸다.
    // (2026-11-10 #222 B안부터 둘 다 바뀐다 — 예전엔 둘 다 한글이었다.)
    for prefix in ["16GB", "35mm"] {
        expect(typeViaController(raw(prefix, "예요")).committedText, prefix + "예요", "#220·#222 수량 단위 + 이다 꼴: \(prefix)")
        expect(typeViaController(raw(prefix, "에")).committedText, prefix + "에", "#220·#222 수량 단위 + 조사: \(prefix)")
    }
    // 숫자 없는 단위·영어 단어 뒤도 같다.
    for (english, particle) in [("meeting", "이에요"), ("API", "예요"), ("email", "이야"), ("CSV", "라서"),
                                ("hello", "라고"), ("kg", "이에요"), ("github", "입니다"),
                                ("meeting", "이었어요"), ("API", "였다"), ("github", "일거에요"), ("email", "일까요"),
                                ("CSV", "인"), ("github", "이었는데"), ("API", "일지도"),
                                // 2026-11-10 (#220 3차)
                                ("github", "이면"), ("API", "면"), ("Mac", "이고"), ("API", "고"), ("github", "이며"), ("API", "며"),
                                ("github", "이라는"), ("CSV", "라는"), ("github", "이므로"), ("API", "므로"), ("Swift", "지만"),
                                ("github", "이지만"), ("API", "여야"), ("github", "이어야"), ("API", "여서"), ("github", "이어서"),
                                ("API", "여도"), ("github", "이어도"), ("API", "거나"), ("github", "이거나"), ("API", "든"),
                                ("github", "이든"), ("API", "라면"), ("github", "이라면"), ("github", "이였어요"), ("API", "이예요"),
                                ("github", "일꺼야"), ("API", "일껄")] {
        expect(type(raw(english, particle)).committedText, english + particle, "#220 영어+이다 꼴: \(english)\(particle)")
    }
    // 2026-11-10 (#220 3차): 한 글자 뒤 전체가 조사로 읽히면 그 첫 음절을 앞말에 붙인 broad 낱말(cdl·afk·irk·cgk)로 끊지 않는다.
    // 예전엔 C이고→Cdl고, C이야→Cdl야, A라고→Afk고, I까지만→ㅑ까지만이었다. 한 글자 앞말은 I만 받으므로 나머지는 한글로 남는다.
    for keys in [raw("C", "이고"), raw("C", "이야"), raw("R", "이라"), raw("H", "이면"), raw("K", "이지만"), raw("A", "라고"),
                 raw("A", "라면"), raw("C", "하고"), raw("A", "까지만")] {
        expect(type(keys).committedText, hangul(keys), "#220 한 글자 + 조사 첫 음절을 앞말로 먹지 않음: \(hangul(keys))")
    }
    expect(type(raw("I", "까지만")).committedText, "I까지만", "#220 I+까지만(irk+지만 아님)")
    expect(type(raw("I", "이므로")).committedText, "I이므로", "#220 I+이므로")
    // 예전 조사에는 이 관문을 걸지 않는다 — g+에만으로 읽혀 gdp만이 ㅎ에만으로 깨지면 안 된다(모든 조사에 건 시험판에서 확인).
    // (대문자 GDP는 다른 경로로 바뀌어 이 검사가 안 된다.)
    for (english, particle) in [("gdp", "만"), ("gdp", "도"), ("gdp", "는")] {
        expect(type(raw(english, particle)).committedText, english + particle, "#220 관문은 이다 꼴에만: \(english)\(particle)")
    }
    // 사용자가 그 앞말을 직접 추가했으면 그 뜻이 우선이다.
    expect(typeWithPersonalDictionary(raw("cdl", "고"), PersonalDictionary(force: ["cdl"])).client.committedText, "cdl고",
           "#220 개인 추가 앞말은 한 글자 관문보다 우선")
    // 입력 중 미리보기가 github이 → github이에 → github이에요로 이어진다(예전엔 이에에서 한글로 돌아갔다).
    let composer = KoreanComposer(); let client = FakeClient()
    var shown: [String] = []
    for key in raw("github", "이에요") { _ = composer.handleInput(String(key), client: client); shown.append(client.marked) }
    expect(shown.contains("github이에"), true, "#220 미리보기 연장 중 영어 유지")
    expect(shown.last ?? "", "github이에요", "#220 미리보기 완성")
    // 같은 끝을 가진 우리말은 그대로다(앞말이 표제어이거나 영어가 아니다).
    for word in ["뭐야", "해야", "봐야", "돼야", "써야", "가야", "와야", "줘야", "아니야", "진짜야", "누구야", "나야", "거야",
                 "그거야", "학교야", "가라", "해라", "봐라", "와라", "먹어라", "몰라", "달라", "빨라", "놀라", "올라", "골라",
                 "그런데", "아닌데", "학생인데", "뭔데", "감사합니다", "학생입니다", "고맙습니다", "사람이라서", "몰라서",
                 "친구라고", "오라고", "하라고", "뭐예요", "아니에요", "학생이에요", "사과예요", "어디야", "그래야",
                 // 2026-11-10 (#220 2차): 과거형·'일'·'인'과 끝이 같은 우리말
                 "생일", "매일", "할일", "개인", "주인", "누구였어요", "뭐였어", "어디였는데", "학생이었어요", "친구였다",
                 "있을까요", "아닐까요", "좋을거예요", "사람인데", "학생일까", "사과일걸", "그였다", "이었다", "였다",
                 // 2026-11-10 (#220 3차): 연결·조건·인용 꼴과 비표준 표기와 끝이 같은 우리말
                 "그러면", "하면", "보면", "사람이면", "학생이고", "먹고", "하며", "사람이며", "그러므로", "하므로", "하지만",
                 "그렇지만", "사람이지만", "학생이어야", "학생이어서", "그래도", "사람이어도", "하거나", "사람이거나", "뭐든",
                 "어디든", "누구든", "사람이든", "그렇다면", "사람이라면", "학생이라는", "친구라는", "사람이예요",
                 "학생이였어요", "생일이였다", "그럴꺼야", "있을껄", "좋을껄요", "가려면", "오면", "작지만", "무엇이든"] {
        expect(type(ManualToggle.hangulToKeys(word)!).committedText, word, "#220 우리말 보호: \(word)")
    }
    // 2026-11-10 (#220 검수 — Fable 변이 시험): 꼴 하나를 지워도, 꼴 추가를 '요' 결합 앞으로 옮겨 '예요요'가 생겨도 실패가 0이었다.
    // 꼴 목록을 통째로 못 박고(빠지거나 더해지면 실패) '요' 겹침이 없는지 본다. 2026-11-10 3차에 38꼴을 더해 79꼴.
    var copula: Set<String> = ["이에요", "예요", "이야", "야", "이라", "라", "이라서", "라서", "이라고", "라고", "입니다", "인데", "인데요",
                               "인", "일", "일거예요", "일거에요", "일거야", "일걸", "일걸요", "일까", "일까요", "일지도", "일텐데", "일듯",
                               "면", "이면", "며", "이며", "고", "이고", "라는", "이라는", "므로", "이므로", "지만", "이지만",
                               "여야", "이어야", "여서", "이어서", "여도", "이어도", "거나", "이거나", "든", "이든", "라면", "이라면",
                               "이예요", "일꺼야", "일꺼예요", "일꺼에요", "일껄", "일껄요"]
    for ending in ["다", "어", "어요", "습니다", "는데", "고", "지만", "으면"] {
        copula.insert("이었" + ending); copula.insert("였" + ending); copula.insert("이였" + ending)
    }
    expect(copula.count, 79, "#220 이다 꼴 수")
    expect(EnglishParticleSplitter.copulaForms == copula, true, "#220 이다 꼴 목록 그대로: 더함 \(EnglishParticleSplitter.copulaForms.subtracting(copula).sorted()) 빠짐 \(copula.subtracting(EnglishParticleSplitter.copulaForms).sorted())")
    for form in copula.sorted() {
        expect(EnglishParticleSplitter.particles.contains(form), true, "#220 이다 꼴 목록에 있음: \(form)")
    }
    // 넣지 않기로 한 꼴(우리말이 깨진다 — docs/input-conversion-rules.md)
    for excluded in ["다", "이다", "요", "서", "인지", "인가"] {
        expect(EnglishParticleSplitter.particles.contains(excluded), false, "#220 넣지 않은 꼴: \(excluded)")
    }
    for doubled in ["예요요", "이에요요", "야요", "이야요", "라요", "이라요", "인요", "일요", "입니다요", "였다요", "일까요요",
                    "면요", "지만요", "라는요", "이였다요"] {
        expect(EnglishParticleSplitter.particles.contains(doubled), false, "#220 '요' 겹침 없음: \(doubled)")
    }
    // 개인 사전 금지와 자동 변환 OFF가 우선한다.
    for blocked in ["github", hangul("github")] {
        let result = typeWithPersonalDictionary(raw("github", "이에요"), PersonalDictionary(block: [blocked]))
        expect(result.client.committedText, hangul(raw("github", "이에요")), "#220 접두어 금지 우선: \(blocked)")
    }
    expect(type(raw("github", "예요"), autoEnglish: false).committedText, hangul(raw("github", "예요")), "#220 자동 변환 OFF")
    expect(typeViaController(raw("20MB", "예요"), autoEnglish: false).committedText, "20" + hangul(raw("MB", "예요")),
           "#220 단위 자동 변환 OFF")
}

/// 2026-12-30 (#285, 리뷰 26): 나중에 더한 조사·'이다' 꼴. `API마다`가 `몌ㅑ마다`로, `github에서의`가 `햐소ㅕㅠ에서의`로 남았다.
/// 목록 전체 × github(확정·미리보기·Shift 동등)와 × T800·a24, 한글 낱말 × 목록 전체는 아래 기존 반복이 이미 본다.
private func runLaterParticleTests() {
    func raw(_ prefix: String, _ particle: String) -> String { prefix + ManualToggle.hangulToKeys(particle)! }
    func hangul(_ keys: String) -> String { ManualToggle.keysToHangul(keys)! }
    // 되는 것: 자주 쓰는 영어·약어 뒤.
    for (english, form) in [("API", "마다"), ("PDF", "대로"), ("USB", "커녕"), ("API", "는커녕"), ("github", "은커녕"), ("AI", "야말로"),
                            ("API", "란"), ("github", "이란"), ("PC", "든지"), ("iPhone", "이든지"), ("Slack", "이라던가"), ("URL", "이라든지"),
                            ("CSV", "에다가"), ("CEO", "께서는"), ("API", "엔"), ("PR", "까진"), ("API", "론"), ("GPT", "보단"),
                            ("PDF", "만으로"), ("iPhone", "만으로는"), ("AI", "만으로도"), ("CSS", "만으론"), ("RAW", "만이"), ("iPad", "만의"),
                            ("github", "에서의"), ("API", "까지의"), ("iPad", "로의"), ("github", "으로의"), ("AI", "와의"), ("iPhone", "과의"),
                            ("GPT", "로서의"), ("API", "로부터의"), ("Mac", "에서나"),
                            ("API", "니까"), ("github", "이니까"), ("github", "이니까요"), ("API", "죠"), ("PDF", "이죠"), ("API", "네요"),
                            ("github", "이네요"), ("AI", "입니까"), ("USB", "구나"), ("github", "이구나"), ("API", "거든요"), ("github", "이잖아"),
                            ("CSV", "면서"), ("github", "이더라도"), ("LTE", "인데도"), ("RAW", "일때"), ("API", "라는게"), ("github", "이라고만"),
                            ("API", "였던"), ("github", "이었던"), ("API", "였다면"), ("GPT", "였죠"), ("PDF", "였음"), ("API", "뿐이다"), ("USB", "뿐입니다")] {
        expect(type(raw(english, form)).committedText, english + form, "#285 영어+새 꼴: \(english)\(form)")
    }
    // 숫자+단위: 실제 컨트롤러처럼 숫자를 먼저 앱에 넣고 단위+조사를 조합한다.
    for (prefix, form) in [("20MB", "마다"), ("16GB", "만으로"), ("35mm", "에서의"), ("10kg", "이네요"), ("100ml", "이니까"), ("3km", "까지의"),
                           ("20mb", "죠"), ("1TB", "뿐이다")] {
        expect(typeViaController(raw(prefix, form)).committedText, prefix + form, "#285 단위+새 꼴: \(prefix)\(form)")
    }
    // 되돌아감 없음: 예전 꼴로 읽히면 그대로 그 읽기다. 새 꼴로도 읽힌다고(or+대로·patte+구나·be+만으로) 한글로 돌아가지 않는다.
    for (english, particle) in [("oreo", "로"), ("cameo", "로"), ("Vimeo", "로"), ("mimeo", "로는"), ("pattern", "나"), ("learn", "나"),
                                ("modern", "나"), ("beaks", "으로"), ("streaks", "이"), ("kayaks", "의"), ("weaks", "을"),
                                ("matej", "라도"), ("me", "까지"), ("gdp", "만"), ("tcl", "고"), ("jfk", "며"), ("items", "가")] {
        expect(type(raw(english, particle)).committedText, english + particle, "#285 되던 영어+조사 유지: \(english)\(particle)")
    }
    // 새 꼴끼리 겹치면 긴 꼴로 읽는다: API+는커녕이지 APIsms+커녕이 아니다.
    expect(type(raw("API", "는커녕")).committedText, "API는커녕", "#285 새 꼴끼리는 긴 꼴")
    // 사용자가 짧은 꼴의 앞말(apisms)을 직접 추가했으면 고르지 않고 원문을 남긴다(예전 복수 해석과 같다).
    expect(typeWithPersonalDictionary(raw("api", "는커녕"), PersonalDictionary(force: [raw("api", "는")])).client.committedText,
           hangul(raw("api", "는커녕")), "#285 개인 추가 앞말과 겹치면 원문")
    // 한 글자 + 새 꼴을 broad 낱말(cdl·adm)로 끊지 않는다. I는 받는다.
    for keys in [raw("C", "이란"), raw("C", "이죠"), raw("C", "으로의"), raw("C", "이네요"), raw("A", "라고만")] {
        expect(type(keys).committedText, hangul(keys), "#285 한 글자 + 새 꼴은 한글: \(hangul(keys))")
    }
    expect(type(raw("I", "이니까")).committedText, "I이니까", "#285 I+새 꼴")
    // 같은 끝을 가진 우리말은 그대로다. 입력 중에도 영어가 비치지 않는다(#152).
    for word in ["사람마다", "날마다", "마음대로", "그대로", "이대로", "밥은커녕", "말은커녕", "너야말로", "사랑이란", "누구든지", "뭐든지", "책이라든지",
                 "학교에다", "책상에다가", "선생님께서는", "집엔", "어디론", "여기까진", "지금부턴", "그보단", "이것만으로", "말만으로는",
                 "우리만의", "나만이", "너만을", "학교에서의", "지금까지의", "처음부터의", "서울로의", "집으로의", "친구와의", "사람과의", "그만큼의",
                 "학생으로서의", "하늘로부터의", "어디에서나", "그러니까", "보니까", "학생이니까", "그렇죠", "맞죠", "가죠", "학생이죠", "좋네요",
                 "하네요", "학생이네요", "뭡니까", "학생입니까", "그렇구나", "하는구나", "학생이구나", "그렇군요", "하거든", "했거든요", "있잖아",
                 "했잖아요", "학생이잖아", "보이던", "하면서", "보면서", "학생이면서", "하더라도", "그런데도", "사람인데도", "생일때", "갈수록",
                 "사람일수록", "하나뿐이다", "그뿐이야", "했던", "학생이었던", "누구였던", "갔다면", "했음", "먹었을", "있었구나",
                 // 앞말이 영어로도 읽히는 우리말(rid·gpt·and·who·ros·fm)과 뺀 꼴
                 "걍보고", "헷지", "헷지요", "뭉치고", "뭉고도", "좨지", "갠다", "르네",
                 // 영어 낱말+기존 조사와 키가 같은 우리말(dorns+나·doaks+으로)
                 "애구나", "애만으로",
                 // 2026-12-30 (#315) 오너 결정으로 한글로 지키는 말: 앞이 영어일 때만 영어로 읽는다(rid·duckduckgo·spend+이·ros+잖아)
                 "걍같이", "걍이지", "걍이야", "걍은", "여차여차해야", "네둥이", "네둥이가", "갠잖아", "갠잖아요"] {
        let composer = KoreanComposer(); let client = FakeClient()
        var showedLatin = false
        for key in ManualToggle.hangulToKeys(word)! {
            _ = composer.handleInput(String(key), client: client)
            if client.marked.contains(where: { $0.isASCII && $0.isLetter }) { showedLatin = true }
        }
        expect(composer.commit(to: client, convertEnglish: true), word, "#285 우리말 보호: \(word)")
        expect(showedLatin, false, "#285 입력 중 영어 없음: \(word)")
    }
    // 입력 중에는 예전부터 기존 조사 자리(town이)에서 잠깐 영어로 보인다. 확정은 한글이어야 한다.
    for word in ["새주임", "새주임을", "새주인거", "새주인지", "새주인가"] {
        expect(type(ManualToggle.hangulToKeys(word)!).committedText, word, "#285 우리말 보호: \(word)")
    }
    // 영어를 치는 도중에 뺀 한 음절 꼴로 비치지 않는다(mu냐·in냐·com래·tran네).
    for word in ["music", "insist", "comfort", "transport", "island"] {
        let composer = KoreanComposer(); let client = FakeClient()
        for key in word {
            _ = composer.handleInput(String(key), client: client)
            let mixed = client.marked.contains { $0.isASCII && $0.isLetter } && client.marked.contains { !$0.isASCII }
            expect(mixed, false, "#285 영어 낱말 도중 조사 없음: \(word) \(client.marked)")
        }
    }
    // 새 꼴로 이어지는 동안 영어 앞말을 유지한다(에서 → 에서의, 만 → 만으로는).
    for (form, first) in [("에서의", "에서"), ("만으로는", "만"), ("이니까요", "이"), ("이라고만", "이라고")] {
        let composer = KoreanComposer(); let client = FakeClient()
        var started = false
        for key in raw("github", form) {
            _ = composer.handleInput(String(key), client: client)
            if client.marked == "github" + first { started = true }
            if started { expect(client.marked.hasPrefix("github"), true, "#285 연장 중 영어 유지: \(form) \(client.marked)") }
        }
        expect(started, true, "#285 연장 시작: \(first)")
        expect(client.marked, "github" + form, "#285 연장 완성: \(form)")
    }
    // 완성됐는데 한 글자 관문이 거절한 꼴은 입력 중에도 앞 단계의 영어(Adm로·Wfh·Afk)를 이어 보이지 않는다. 확정과 화면이 같아야 한다.
    for (letter, form) in [("A", "으로의"), ("F", "으로서의"), ("E", "으로부터의"), ("W", "로부터의"), ("A", "라든지"), ("A", "라면"), ("A", "으론")] {
        let composer = KoreanComposer(); let client = FakeClient()
        for key in raw(letter, form) { _ = composer.handleInput(String(key), client: client) }
        let shown = client.marked
        expect(shown, hangul(raw(letter, form)), "#285 한 글자 + 완성된 꼴 표시: \(letter)\(form)")
        expect(composer.commit(to: client, convertEnglish: true), shown, "#285 화면과 확정이 같다: \(letter)\(form)")
    }
    // 목록을 통째로 못 박는다(빠지거나 더해지면 실패).
    var later: Set<String> = ["마다", "대로", "커녕", "은커녕", "는커녕", "야말로", "이야말로", "란", "이란", "든지", "이든지", "에다", "에다가", "에서나",
                              "라든가", "이라든가", "라든지", "이라든지", "라던가", "이라던가", "라던지", "이라던지",
                              "엔", "론", "까진", "부턴", "보단", "만으론", "만이", "만을", "만의", "만으로", "만으로는", "만으로도",
                              "에의", "에서의", "까지의", "부터의", "로의", "으로의", "와의", "과의", "만큼의", "로서의", "으로서의", "로부터의", "으로부터의",
                              "니까", "이니까", "니까요", "이니까요", "죠", "이죠", "이지", "이지요", "네요", "이네", "이네요", "입니까", "구나", "이구나",
                              "군요", "이군요", "거든", "이거든", "거든요", "이거든요", "잖아", "이잖아", "잖아요", "이잖아요", "이니", "이자", "이던",
                              "면서", "이면서", "더라도", "이더라도", "인데도", "일때", "일수록", "라는게", "이라는게",
                              "뿐이다", "뿐이야", "뿐이에요", "뿐입니다", "뿐이고", "뿐이라", "뿐인데", "뿐이며", "뿐이면", "뿐이었다"]
    for base in ["께서", "에다가", "라고", "이라고"] { for ending in ["는", "도", "만"] { later.insert(base + ending) } }
    for ending in ["던", "음", "을", "다는", "다면", "거든", "거든요", "잖아", "잖아요", "죠", "네요", "구나", "으니까"] {
        later.insert("이었" + ending); later.insert("였" + ending); later.insert("이였" + ending)
    }
    expect(later.count, 144, "#285 새 꼴 수")
    expect(EnglishParticleSplitter.laterForms == later, true, "#285 새 꼴 목록 그대로: 더함 \(EnglishParticleSplitter.laterForms.subtracting(later).sorted()) 빠짐 \(later.subtracting(EnglishParticleSplitter.laterForms).sorted())")
    // 넣지 않기로 한 꼴. 이유는 `laterForms` 주석과 docs/input-conversion-rules.md.
    for excluded in ["네", "니", "냐", "래", "자", "지", "지요", "지만요", "던", "같이", "보고", "치고", "치고는", "고는", "고도", "고요", "임", "임을",
                     "인거", "인지도", "인가요", "뿐요", "다", "이다", "요", "서", "인지", "인가"] {
        expect(EnglishParticleSplitter.particles.contains(excluded), false, "#285 넣지 않은 꼴: \(excluded)")
    }
    // 개인 사전 금지와 자동 변환 OFF가 우선한다.
    for blocked in ["github", hangul("github")] {
        expect(typeWithPersonalDictionary(raw("github", "에서의"), PersonalDictionary(block: [blocked])).client.committedText,
               hangul(raw("github", "에서의")), "#285 접두어 금지 우선: \(blocked)")
    }
    expect(type(raw("API", "마다"), autoEnglish: false).committedText, hangul(raw("API", "마다")), "#285 자동 변환 OFF")
}

/// 2026-11-10 오너 결정(#222 B안): 숫자 바로 뒤에 친 단위는 조사가 붙어도 단위로 본다. 소문자 바이트 단위(kb·mb·gb·tb·pb)는 숫자 뒤에서만.
/// 예전엔 20mb→20ㅡㅠ, 16GB에→16휴에, 1TB에서→1쓔에서, 5m는→5msms였다.
private func runQuantityUnitParticleTests() {
    func raw(_ prefix: String, _ particle: String) -> String { prefix + ManualToggle.hangulToKeys(particle)! }
    func hangul(_ keys: String) -> String { ManualToggle.keysToHangul(keys)! }
    for word in ["20mb", "1tb", "20gb", "20kb", "3pb"] {
        expect(typeViaController(word).committedText, word, "#222 숫자+소문자 바이트 단위: \(word)")
    }
    for (prefix, particle) in [("20mb", "는"), ("20mb", "예요"), ("20mb", "로"), ("16gb", "는"), ("16gb", "가"), ("16gb", "로"),
                               ("1tb", "에서"), ("1TB", "에서"), ("2TB", "예요"), ("16GB", "에"), ("35mm", "는"), ("100g", "을"),
                               ("5m", "는"), ("10s", "야"), ("60W", "야"), ("20kb", "에"), ("100mm", "에")] {
        expect(typeViaController(raw(prefix, particle)).committedText, prefix + particle, "#222 숫자+단위+조사: \(prefix)\(particle)")
    }
    // 괄호 뒤 조사(홍보 영상 대본 #218)
    expect(typeViaController("(20mb)" + ManualToggle.hangulToKeys("는")!).committedText, "(20mb)는", "#222 (20mb)는")
    // 숫자 없이 친 우는 표정·한숨은 그대로다(#194). 숫자 뒤 진짜 한글도 그대로다(allowsAfterQuantity).
    for keys in ["mb", "gb", "tb"] {
        expect(type(keys).committedText, hangul(keys), "#222 숫자 없는 소문자 단위는 한글: \(hangul(keys))")
    }
    for keys in ["10dl", "3cl", "2wk", "5em"] {
        expect(typeViaController(keys).committedText, String(keys.prefix { $0.isNumber }) + hangul(String(keys.drop { $0.isNumber })),
               "#222 숫자 뒤 우리말 보호: \(keys)")
    }
    // 휴·슈 예외는 붙여 쓴 경우만이다. 띄어 쓴 `20 휴`는 한글, `20 mb`·`20 GB`는 종전대로 바뀐다.
    expect(typeViaController("20 gb").committedText, "20 휴", "#222 띄어 쓴 휴는 한글")
    expect(typeViaController("20 mb").committedText, "20 mb", "#222 띄어 쓴 mb")
    expect(typeViaController("20 GB").committedText, "20 GB", "#222 띄어 쓴 GB")
    // 개인 사전 금지와 자동 변환 OFF가 우선한다.
    expect(typeViaControllerWithPersonalDictionary(raw("20mb", "예요"), PersonalDictionary(block: ["mb"])).committedText == "20mb예요",
           false, "#222 단위 금지는 조사 결합도 막음")
    expect(typeViaController(raw("20mb", "예요"), autoEnglish: false).committedText, "20" + hangul(raw("mb", "예요")), "#222 자동 변환 OFF")
}

/// 2026-12-30 (#304): 점 바로 뒤의 확장자. 고치기 전에는 `파일.xml`=파일.틔, `scene.ma`=scene.ㅡㅁ였다.
private func runFileExtensionTests() {
    func screen(_ keys: String) -> String { typeViaController(keys).committedText }
    // 한글·영어·숫자 뒤의 확장자 전부. 조사가 붙어도 같다(ma·ts처럼 짧은 것은 점 앞이 영어일 때만).
    for name in FileExtensions.afterDot.sorted() {
        for (keys, expected) in [("vkdlf." + name, "파일." + name), ("file." + name.uppercased(), "file." + name.uppercased()),
                                 ("vkdlf." + name + "fmf", "파일." + name + "를")] {
            expect(screen(keys), expected, "확장자: \(expected)")
        }
        expect(typeWordsViaController([name]).joined(), type(name).committedText, "확장자: 점 없으면 예전 그대로 \(name)")
    }
    for name in FileExtensions.afterASCIIDot.sorted() {
        let hangul = ManualToggle.keysToHangul(name)!
        for (keys, expected) in [("file." + name, "file." + name), ("file010." + name, "file010." + name), ("1080." + name, "1080." + name),
                                 ("whgdkdy." + name, "좋아요." + hangul), ("1." + name, "1." + hangul)] {
            expect(screen(keys), expected, "짧은 확장자: \(expected)")
        }
    }
    // edl(ㄷ이)·mdl(ㅡ이)에 붙은 조사는 '낱자+이랑'(#295)으로도 읽힌다. 점 뒤면 확장자, 점이 없으면 낱자다.
    for (name, jamo) in [("edl", "ㄷ이"), ("mdl", "ㅡ이")] {
        for particle in EnglishParticleSplitter.particles.sorted() {
            expect(screen("vkdlf." + name + ManualToggle.hangulToKeys(particle)!), "파일." + name + particle, "확장자+조사: \(name)\(particle)")
        }
        expect(screen(name + ManualToggle.hangulToKeys("랑")!), jamo + "랑", "점 없는 낱자+이랑: \(jamo)랑")
    }
    // 문장부호로 쓴 점은 건드리지 않는다: 말줄임, 새 문장, 이모티콘, 끊어 쓴 낱말, 소수.
    for (keys, expected) in [("dkssud..xml", "안녕..틔"), ("dkssud...xls", "안녕...틴"), ("whgdkdy.mb", "좋아요.ㅡㅠ"), ("cjd.tks.rb.fl", "청.산.규.리"),
                             ("alcuTek.zpr", "미쳤다.켁"), ("1.5xml", "1.5틔"), ("dkssud.dkssud", "안녕.안녕"), ("vkdlf.xmL", "파일.틔")] {
        expect(screen(keys), expected, "점은 문장부호: \(expected)")
    }
    expect(screen("vkdlf.xml so"), "파일.xml 내", "확장자: 뒤의 한국어를 영어 문맥으로 만들지 않음")
    expect(screen("vkdlf. xml"), "파일. 틔", "확장자: 점 뒤에 띄어 쓰면 아님")
    expect(screen("'vkdlf.xml'"), "'파일.xml'", "확장자: 따옴표 안")
    expect(typeViaController("vkdlf.xml", autoEnglish: false).committedText, "파일.틔", "확장자: 자동 변환 끔")
    expect(typeViaControllerWithPersonalDictionary("vkdlf.xml", PersonalDictionary(block: ["xml"])).committedText, "파일.틔", "확장자: 개인 사전 금지")

    // 커서가 옮겨지거나 점을 지우면 잊는다. 친 글자만 지우고 다시 치면 그대로다. 바꾼 뒤에는 되돌릴 수 있다.
    let client = FakeClient(), composer = KoreanComposer()
    func press(_ keys: String) { for key in keys { typeKeyViaController(key, composer: composer, client: client) } }
    press("vkdlf."); expect(composer.hasCaretDependentState, true, "확장자: 점 뒤에는 커서 자리를 확인한다")
    composer.resetEnglishContext(); press("xml "); expect(client.committedText, "파일.틔 ", "확장자: 커서가 옮겨지면 아님")
    press("vkdlf.xm"); for _ in 0..<2 { deleteKeyViaController(composer: composer, client: client) }
    press("xml"); composer.commit(to: client, convertEnglish: true)
    expect(client.committedText, "파일.틔 파일.xml", "확장자: 지우고 다시 쳐도 바뀜")
    expect(composer.lastConversion.map { $0.hangul + "/" + $0.english } ?? "없음", "틔/xml", "확장자: 되돌리기 쌍")
    composer.completeBoundary(" "); client.insertText(" ")
    press("vkdlf."); deleteKeyViaController(composer: composer, client: client)
    press("xml "); expect(client.committedText, "파일.틔 파일.xml 파일틔 ", "확장자: 점을 지우면 아님")
}

func runEnglishParticleTests() {
    runEnglishRulesTests()
    runLivePreviewHoldTests()
    runPronounIParticleTests()
    runExpandedParticleTests()
    runCopulaParticleTests()
    runQuantityUnitParticleTests()
    runLaterParticleTests()
    runFileExtensionTests()
    runEnglishDictReview1112Tests() // 2026-11-13 (#225)
    func raw(_ english: String, _ particle: String) -> String {
        english + ManualToggle.hangulToKeys(particle)!
    }
    func hangul(_ keys: String) -> String { ManualToggle.keysToHangul(keys)! }

    for (english, particle) in [("github", "에"), ("google", "에서"), ("apple", "를"),
        ("API", "는"), ("UI", "로"), ("PC", "에서도"), ("render", "까지"),
        ("DaVinci", "보다"), ("iPhone", "으로"), ("hello", "와"), ("github", "에서부터"),
        ("github", "에서부터는요"), ("API", "에게는"), ("UI", "랑은"),
        ("render", "까지는"), ("google", "에겐"), ("github", "조차"), ("PC", "로부터")] {
        let keys = raw(english, particle)
        let expected = english + particle
        expect(type(keys).committedText, expected, "조사: \(english)+\(particle)")
    }
    for particle in EnglishParticleSplitter.particles.sorted() {
        expect(type(raw("github", particle)).committedText, "github" + particle, "조사 목록: \(particle)")
        let live = KoreanComposer(); let sink = FakeClient()
        for key in raw("github", particle) { _ = live.handleInput(String(key), client: sink) }
        expect(sink.marked, "github" + particle, "전체 조사 미리보기: \(particle)")
    }

    // Shift를 늦게 놓아도 두벌식 자모가 같으면 조사 판정은 같아야 한다.
    for (typed, expected) in [("githubDp", "github에"), ("APISMS", "API는"),
                              ("APIsMs", "API는"), ("APIDMF", "API을"),
                              ("GitHubDmf", "GitHub을"), ("githubRptJ", "github께서")] {
        expect(type(typed).committedText, expected, "조사 Shift 동등 입력: \(typed)")
    }
    let noEffectShift = Set("asdfghjklzxcvbnmyui")
    for particle in EnglishParticleSplitter.particles.sorted() {
        let suffix = ManualToggle.hangulToKeys(particle)!
        let shifted = String(suffix.map { key in
            noEffectShift.contains(key) ? Character(String(key).uppercased()) : key
        })
        expect(type("github" + shifted).committedText, "github" + particle,
               "조사 Shift 동등 결합: \(particle)")
    }
    for typed in ["githubDP", "githubRk", "githubQhek", "githubWl", "githubEh", "githubdpTj"] {
        expect(type(typed).committedText, hangul(typed), "실제 자모를 바꾸는 Shift 보존: \(typed)")
    }
    for blocked in ["api", hangul("API")] {
        for typed in ["APIsms", "APISMS", "APIsMs", "APIDMF"] {
            let result = typeWithPersonalDictionary(typed, PersonalDictionary(block: [blocked]))
            expect(result.client.committedText, hangul(typed), "Shift 조사도 접두어 금지 준수")
            expect(result.composer.lastConversion == nil, true, "Shift 금지는 변환 쌍 없음")
        }
    }
    expect(typeWords(["APISMS", "so"]).last ?? "", "내", "Shift 혼합 결과 뒤 한글 문맥")
    expect(typeWords(["APIDMF", "to"]).last ?? "", "새", "Shift 혼합 결과 뒤 짧은 한글 보호")
    let shiftedOriginal = hangul("APISMS")
    let shiftedPair = typeWithPersonalDictionary("APISMS", .empty).composer.lastConversion
    expect(shiftedPair?.hangul ?? "", shiftedOriginal, "Shift 조사 원문 쌍 보존")
    expect(shiftedPair?.english ?? "", "API는", "Shift 조사 혼합 쌍 보존")

    // 한글 표제어+조사는 표제어 사전의 전체 일치만으로 보호할 수 없다. 접두어도 보호한다.
    let korean = ["한글", "한국", "사람", "영상", "편집", "영어", "조사", "키보드", "입력",
                  "학교", "나무", "사과", "책", "내", "새", "재가", "양", "해", "모든", "과외",
                  "값", "삶", "흙", "닭", "씨", "때", "우리", "고양이", "파일", "프로그램"]
    for word in korean {
        for particle in EnglishParticleSplitter.particles.sorted() {
            let text = word + particle
            let keys = ManualToggle.hangulToKeys(text)!
            expect(EnglishParticleSplitter.split(keys: Array(keys), hangul: text,
                                                personalDictionary: .empty) == nil,
                   true, "한글 조사 보호: \(text)")
        }
    }
    for keys in ["sork", "workdptj", "formdptj", "hello", "someone", "anywhere", "apples",
                 "walking", "githubrkxdmsrjs", "githubgkek", "githubzz", "zqxyqdp", "xdp"] {
        expect(EnglishParticleSplitter.split(keys: Array(keys), hangul: hangul(keys),
                                            personalDictionary: .empty) == nil,
               true, "분리 제외: \(keys)")
    }

    let keys = "githubdp"
    let original = hangul(keys)
    expect(type(keys, autoEnglish: false).committedText, original, "조사: 자동 변환 OFF")
    expect(typePassive(keys).committedText, "github에", "조사: 클릭/포커스 확정은 미리보기 그대로")
    let disabled = KoreanComposer()
    disabled.autoEnglishEnabled = AutoConvertPolicy.allowed(globalEnabled: true,
        disabledIDs: ["com.apple.Terminal"], clientBundleID: "com.apple.Terminal")
    let disabledClient = FakeClient()
    for key in keys { _ = disabled.handleInput(String(key), client: disabledClient) }
    expect(disabled.commit(to: disabledClient, convertEnglish: true), original, "조사: 앱별 OFF")

    for blocked in [keys, original, "github", hangul("github")] {
        let dictionary = PersonalDictionary(force: ["github"], block: [blocked])
        expect(typeWithPersonalDictionary(keys, dictionary).client.committedText,
               original, "조사: 전체/접두어 금지 우선 \(blocked)")
    }
    expect(typeWithPersonalDictionary("vismotivedp", PersonalDictionary(force: ["vismotive"])).client.committedText,
           "vismotive에", "조사: 개인 영어 추가")
    expect(typeWithPersonalDictionary("workdptj", PersonalDictionary(force: ["work"])).client.committedText,
           "work에서", "조사: 명시한 개인 접두어는 한글 충돌 예외")
    expect(typeWithPersonalDictionary(keys, PersonalDictionary(force: [keys])).client.committedText,
           keys, "조사: 전체 개인 추가는 전체 영어 의도 유지")
    let ambiguous = "githubdptjeh"
    expect(EnglishParticleSplitter.split(keys: Array(ambiguous), hangul: hangul(ambiguous),
        personalDictionary: PersonalDictionary(force: ["github", "githubdptj"])) == .preserveHangul,
           true, "조사: github+에서도 / githubdptj+도 모호하면 보류")
    for blocked in ["api", hangul("API")] {
        let result = typeWithPersonalDictionary("APIsms", PersonalDictionary(block: [blocked]))
        expect(result.client.committedText, hangul("APIsms"), "조사: 접두어 금지를 전체 굴절형 추정으로 우회하지 않음")
        expect(result.composer.lastConversion == nil, true, "조사: 금지 결과는 변환 기록 안 남김")
    }
    let ambiguousResult = typeWithPersonalDictionary(ambiguous,
        PersonalDictionary(force: ["github", "githubdptj"]))
    expect(ambiguousResult.client.committedText, hangul(ambiguous), "조사: 모호한 분리는 원문 유지")
    expect(ambiguousResult.composer.lastConversion == nil, true, "조사: 모호한 결과는 변환 기록 안 남김")

    // 미리보기는 marked text만 바꾸며, 확정 전 원본 키와 되돌림 상태는 유지한다.
    let composer = KoreanComposer()
    let client = FakeClient()
    for key in keys { _ = composer.handleInput(String(key), client: client) }
    expect(client.marked, "github에", "조사: Space 전 혼합 미리보기")
    expect(client.committedText, "", "조사: Space 전 삽입 안 함")
    typeKeyViaController(" ", composer: composer, client: client)
    expect(client.committedText, "github에 ", "조사: Space 경로")
    expect(client.marked, "", "조사: 확정 뒤 조합 제거")
    expect(composer.lastConversion?.hangul ?? "", original, "조사: 되돌리기 원문 보존")
    expect(composer.lastConversion?.english ?? "", "github에", "조사: 되돌리기 결과 보존")
    expect(composer.shouldRecordAutomaticRevert, true, "조사: 자동 되돌림 기록 대상")
    expect(composer.lastEnglishWord == nil, true, "조사: 한국어 문맥")

    for (before, replacement) in [("github에 ", original), (original + " ", "github에"),
                                   ("github에, ", original)] {
        let toggle = KoreanComposer.resolveToggle(before: before, english: "github에", hangul: original,
                                                 atDocStart: true)
        expect(toggle?.text ?? "", replacement, "조사: Shift+Space 양방향 \(before)")
    }
    composer.applyToggle(toEnglish: false, hangul: original, english: "github에")
    composer.applyToggle(toEnglish: true, hangul: original, english: "github에")
    expect(composer.lastEnglishWord == nil, true, "조사: 재토글 후에도 영어 문맥 없음")
    for key in "so" { _ = composer.handleInput(String(key), client: client) }
    expect(composer.commit(to: client, convertEnglish: true), "내", "조사: 뒤의 내 보호")
    expect(typeWords([keys, "to"]).last ?? "", "새", "조사: 뒤의 새 보호")
    expect(typeWords(["want", keys, "so"]).last ?? "", "내", "조사: 앞 영어 문맥 차단")

    let entry = RecentReverts.Entry(hangul: original, english: "github에")
    expect(entry.blockEntry ?? "", original, "조사: 최근 되돌림 금지 키")
    let roundTrip = RecentReverts(plist: RecentReverts(entries: [entry]).plist)
    expect(roundTrip.entries.first?.blockEntry ?? "", original, "조사: 저장/복원 후 금지 키")
    expect(typeWithPersonalDictionary(keys, PersonalDictionary(block: [entry.blockEntry!])).client.committedText,
           original, "조사: 최근 되돌림 금지 실제 적용")
    expect(RecentReverts.Entry(hangul: "메ㅔㅣㄷ", english: "Apple").blockEntry ?? "", "apple",
           "조사: 기존 영어 되돌림 금지 유지")

    // 서로 다른 원문을 금지할 때는 아직 금지하지 않은 기록을 목록에 남긴다.
    let upper = RecentReverts.Entry(hangul: hangul("APIdp"), english: "API에")
    let lower = RecentReverts.Entry(hangul: hangul("apidp"), english: "api에")
    let recorded = RecentReverts().recording(hangul: upper.hangul, english: upper.english)
        .recording(hangul: lower.hangul, english: lower.english)
    let restored = RecentReverts(plist: recorded.plist)
    expect(restored.entries.count, 2, "혼합 최근 기록 대소문자 두 원문 보존")
    let remaining = restored.removing(blockedBy: upper.blockEntry!)
    expect(remaining.entries.count, 1, "혼합 금지 후 다른 금지키 기록은 유지")
    expect(remaining.entries.first?.english ?? "", "api에", "미금지 변형의 기록 유지")
    let blockedUpper = PersonalDictionary(block: [upper.blockEntry!])
    expect(typeWithPersonalDictionary("APIdp", blockedUpper).client.committedText,
           upper.hangul, "선택한 혼합 원문 금지 적용")
    expect(typeWithPersonalDictionary("apidp", blockedUpper).client.committedText,
           lower.english, "다른 혼합 원문은 기존 변환 유지")

    let sameUpper = RecentReverts.Entry(hangul: hangul("UIdp"), english: "UI에")
    let sameLower = RecentReverts.Entry(hangul: hangul("uidp"), english: "ui에")
    expect(sameUpper.blockEntry == sameLower.blockEntry, true, "동등 Shift 원문은 같은 금지 키")
    let sameRecords = RecentReverts(entries: [sameUpper, sameLower, lower])
    let sameRemoved = sameRecords.removing(blockedBy: sameUpper.blockEntry!)
    expect(sameRemoved.entries == [lower], true, "실제로 같은 금지 키에 걸리는 혼합 기록은 함께 제거")
    expect(sameRecords.removing(blockedBy: "혼합mixed") == sameRecords, true, "잘못된 금지 키는 기록 유지")

    // 표시 중에는 원본 키·문맥·확정 기록을 바꾸지 않는다.
    for (typed, expected) in [("githubdp", "github에"), ("googledptj", "google에서"),
                              ("APISMS", "API는"), ("githubRptJ", "github께서")] {
        let live = KoreanComposer()
        let sink = FakeClient()
        for key in typed { _ = live.handleInput(String(key), client: sink) }
        expect(sink.marked, expected, "라이브 미리보기: \(typed)")
        expect(sink.committedText, "", "미리보기는 문서 확정 없음")
        expect(live.lastConversion == nil, true, "미리보기는 확정 되돌림 쌍 없음")
        expect(live.hasPendingComposition, true, "미리보기는 조합 유지")
        expect(live.togglePendingParticlePreview(client: sink), true, "조합 중 원문 되돌리기")
        expect(sink.marked, hangul(typed), "미리보기 원문은 Shift까지 복원")
        expect(live.togglePendingParticlePreview(client: sink), true, "조합 중 혼합 재표시")
        expect(sink.marked, expected, "조합 중 혼합 왕복")
        expect(live.commit(to: sink), expected, "클릭/입력 소스 전환은 화면 그대로")
        expect(sink.marked, "", "passive 확정 뒤 조합 종료")
        expect(live.pendingParticlePreviewText == nil, true, "확정 뒤 미리보기 상태 초기화")
    }
    let extended = KoreanComposer()
    let extendedSink = FakeClient()
    for key in "githubdp" { _ = extended.handleInput(String(key), client: extendedSink) }
    expect(extendedSink.marked, "github에", "연장 전 완성 조사")
    _ = extended.handleInput("t", client: extendedSink)
    expect(extendedSink.marked, "github엣", "조사 연장 중 영어 접두어 유지")
    _ = extended.handleInput("j", client: extendedSink)
    expect(extendedSink.marked, "github에서", "연장 조사 완성")
    _ = extended.deleteBackward(client: extendedSink)
    expect(extendedSink.marked, "github엣", "삭제 중 영어 접두어 유지")
    _ = extended.deleteBackward(client: extendedSink)
    expect(extendedSink.marked, "github에", "삭제로 짧은 조사 복귀")
    _ = extended.deleteBackward(client: extendedSink)
    expect(extendedSink.marked, hangul("github"), "완성 음절 조사를 모두 지우면 원래 한글 조합")
    _ = extended.handleInput("d", client: extendedSink)
    expect(extendedSink.marked, hangul("githubd"), "미완성 조사부터 새 표시 시작하지 않음")
    _ = extended.handleInput("p", client: extendedSink)
    expect(extendedSink.marked, "github에", "완성 조사에서 미리보기 재개")
    _ = extended.handleInput("z", client: extendedSink)
    expect(extendedSink.marked, hangul("githubdpz"), "조사 연장 밖으로 나가면 후보 해제")

    // 유효한 연장 도중 클릭은 표시를 보존하지만, Space는 완성 조사 정책을 다시 확인한다.
    for active in [false, true] {
        let partial = KoreanComposer(); let sink = FakeClient()
        for key in "githubdpt" { _ = partial.handleInput(String(key), client: sink) }
        expect(sink.marked, "github엣", "미완성 연장 표시")
        let result = partial.commit(to: sink, convertEnglish: active)
        expect(result, active ? hangul("githubdpt") : "github엣", "경계별 미완성 조사 처리")
    }
    let rejected = KoreanComposer(); let rejectedSink = FakeClient()
    for key in "githubdp" { _ = rejected.handleInput(String(key), client: rejectedSink) }
    _ = rejected.togglePendingParticlePreview(client: rejectedSink)
    _ = rejected.handleInput("t", client: rejectedSink)
    _ = rejected.handleInput("j", client: rejectedSink)
    expect(rejectedSink.marked, hangul("githubdptj"), "원문 선택은 같은 단어 연장에도 유지")
    expect(rejected.commit(to: rejectedSink, convertEnglish: true), hangul("githubdptj"), "원문 선택 후 Space 재변환 방지")
    for key in "githubdp" { _ = rejected.handleInput(String(key), client: rejectedSink) }
    expect(rejectedSink.marked, "github에", "다음 단어에는 미리보기 다시 활성화")

    for dictionary in [PersonalDictionary(block: ["github"]),
                       PersonalDictionary(block: [hangul("github")]),
                       PersonalDictionary(block: ["githubdp"]),
                       PersonalDictionary(block: [hangul("githubdp")]),
                       PersonalDictionary(force: ["githubdp"])] {
        let live = KoreanComposer(); live.personalDictionary = dictionary
        let sink = FakeClient()
        for key in "githubdp" { _ = live.handleInput(String(key), client: sink) }
        expect(sink.marked, hangul("githubdp"), "전체 지정/금지와 접두어 금지는 미리보기보다 우선")
    }
    let changedSettings = KoreanComposer(); let changedSink = FakeClient()
    for key in "githubdp" { _ = changedSettings.handleInput(String(key), client: changedSink) }
    changedSettings.autoEnglishEnabled = false
    _ = changedSettings.handleInput("t", client: changedSink)
    expect(changedSink.marked, hangul("githubdpt"), "입력 도중 OFF는 다음 키부터 원문")
    changedSettings.autoEnglishEnabled = true
    _ = changedSettings.handleInput("j", client: changedSink)
    expect(changedSink.marked, "github에서", "입력 도중 ON 복귀")
    changedSettings.personalDictionary = PersonalDictionary(block: ["github"])
    _ = changedSettings.deleteBackward(client: changedSink)
    let rawAfterDeletion = KoreanComposer(); rawAfterDeletion.autoEnglishEnabled = false
    let rawAfterDeletionSink = FakeClient()
    for key in "githubdptj" { _ = rawAfterDeletion.handleInput(String(key), client: rawAfterDeletionSink) }
    _ = rawAfterDeletion.deleteBackward(client: rawAfterDeletionSink)
    expect(changedSink.marked, rawAfterDeletionSink.marked, "입력 도중 금지 변경은 삭제에도 반영")
    let emptied = KoreanComposer(); let emptiedSink = FakeClient()
    for key in "githubdp" { _ = emptied.handleInput(String(key), client: emptiedSink) }
    _ = emptied.togglePendingParticlePreview(client: emptiedSink)
    var deletes = 0
    while emptied.hasPendingComposition && deletes < 30 {
        _ = emptied.deleteBackward(client: emptiedSink); deletes += 1
    }
    expect(emptied.hasPendingComposition, false, "원문 표시 후 전체 삭제")
    expect(emptiedSink.marked, "", "전체 삭제 뒤 표시도 비움")
    for key in "githubdp" { _ = emptied.handleInput(String(key), client: emptiedSink) }
    expect(emptiedSink.marked, "github에", "전체 삭제 뒤 새 단어 억제 상태 누출 방지")
    expect(emptied.commit(to: emptiedSink, convertEnglish: true), "github에", "전체 삭제 뒤 새 단어 확정")

    let blockedPartial = KoreanComposer(); let blockedPartialSink = FakeClient()
    for key in "githubdp" { _ = blockedPartial.handleInput(String(key), client: blockedPartialSink) }
    blockedPartial.personalDictionary = PersonalDictionary(force: ["githubdpt"])
    _ = blockedPartial.handleInput("t", client: blockedPartialSink)
    expect(blockedPartialSink.marked, hangul("githubdpt"), "연장 후보도 전체 개인 지정 우선")

    let deleted = KoreanComposer()
    let edited = FakeClient()
    for key in "githubd" { _ = deleted.handleInput(String(key), client: edited) }
    expect(deleted.deleteBackward(client: edited), true, "조사: 뒷부분 삭제")
    for key in "fmf" { _ = deleted.handleInput(String(key), client: edited) }
    expect(deleted.commit(to: edited, convertEnglish: true), "github를", "조사: 삭제 후 다른 조사")
    expect(typeViaController("githubdp, googlefmf.").committedText, "github에, google를.",
           "조사: 기존 문장부호 경계")

    // 2026-10-20 빌드90: 닫는 작은따옴표가 혼합 표시를 축약형 원문으로 바꾸면 안 된다.
    // 실제 컨트롤러처럼 handleApostrophe → 활성 경계 순서로 입력한다.
    for (typed, mixed) in [("githubfh", "github로"), ("githubdptj", "github에서"), ("APISMS", "API는")] {
        for quote: Character in ["'", "’"] {
            for toggles in 0...2 {
                let live = KoreanComposer(); let sink = FakeClient()
                typeKeyViaController("'", composer: live, client: sink)
                for key in typed { typeKeyViaController(key, composer: live, client: sink) }
                expect(sink.marked, mixed, "따옴표 전 조사 미리보기: \(typed)")
                for _ in 0..<toggles {
                    expect(live.togglePendingParticlePreview(client: sink), true, "따옴표 전 미리보기 수동 왕복")
                }
                let displayed = toggles == 1 ? hangul(typed) : mixed
                expect(sink.marked, displayed, "따옴표 전 사용자 표시 선택 보존")
                typeKeyViaController(quote, composer: live, client: sink)
                expect(sink.committedText, "'" + displayed + String(quote), "닫는 작은따옴표로 조사 표시 확정")
                expect(sink.marked, "", "닫는 작은따옴표 뒤 미확정 조합 없음")
                expect(live.hasPendingComposition, false, "작은따옴표는 조사 뒤 활성 경계")
                expect(live.lastEnglishWord == nil, true, "닫는 작은따옴표 뒤 영어 문맥 없음")
                for key in " so" { typeKeyViaController(key, composer: live, client: sink) }
                _ = live.commit(to: sink, convertEnglish: true)
                expect(sink.committedText, "'" + displayed + String(quote) + " 내",
                       "닫는 작은따옴표 뒤 정상 한글 보호")
            }
        }
    }
    for quote in ["'", "’"] {
        expect(typeViaController("'githubfh" + quote, autoEnglish: false).committedText,
               "'" + hangul("githubfh") + quote, "조사 따옴표도 자동 변환 OFF 보존")
    }
    let long = String(repeating: "githubdp", count: 20)
    expect(type(long).committedText, hangul(long), "조사: 긴 입력 spill 뒤 부분 변환 없음")
}

/// 2026-10-28 (#101): 실제 컨트롤러처럼 숫자를 조합기에 보관한 뒤 조사와 함께 판정한다.
private func runExpandedParticleTests() {
    func raw(_ prefix: String, _ particle: String) -> String {
        prefix + ManualToggle.hangulToKeys(particle)!
    }
    func hangul(_ keys: String) -> String { ManualToggle.keysToHangul(keys)! }
    func live(_ keys: String, dictionary: PersonalDictionary = .empty,
              enabled: Bool = true) -> (KoreanComposer, FakeClient) {
        let composer = KoreanComposer(); let client = FakeClient()
        composer.personalDictionary = dictionary
        composer.autoEnglishEnabled = enabled
        for key in keys { typeKeyViaController(key, composer: composer, client: client) }
        return (composer, client)
    }

    for particle in ["밖에", "밖에는", "뿐", "뿐만", "뿐만은", "뿐만이라도", "라도", "이라도",
                     "까지라도", "에서라도", "에게라도", "에서부터라도", "만이라도"] {
        let keys = raw("github", particle)
        let (composer, client) = live(keys)
        expect(client.marked, "github" + particle, "확장 조사 미리보기: \(particle)")
        expect(composer.commit(to: client, convertEnglish: true), "github" + particle,
               "확장 조사 확정: \(particle)")
    }

    for (prefix, particle) in [("T800", "에"), ("800T", "는"), ("a24", "에서"),
                               ("a16z", "라도"), ("a7R", "뿐"), ("A24", "에서부터는요")] {
        let keys = raw(prefix, particle)
        let original = hangul(keys)
        let expected = prefix + particle
        let (composer, client) = live(keys)
        // 2026-11-04 (오너 결정 — CLI 숫자): 첫머리 숫자(800T의 800)는 먼저 앱에 들어간다. 화면 = 확정 + 조합 중.
        expect(client.committedText + client.marked, expected, "숫자 제품명 조사 미리보기: \(expected)")
        composer.commit(to: client, convertEnglish: true)
        expect(client.committedText, expected, "숫자 제품명 조사 확정: \(expected)")
        expect(composer.lastConversion?.hangul ?? "", original, "숫자 조사 원문 쌍")
        expect(composer.lastConversion?.english ?? "", expected, "숫자 조사 결과 쌍")
        expect(composer.lastEnglishWord == nil, true, "숫자 조사 뒤 영어 문맥 차단")
        expect(KoreanComposer.resolveToggle(before: expected + " ", english: expected,
            hangul: original, atDocStart: true)?.text ?? "", original, "숫자 조사 확정 뒤 원문 복원")
        expect(KoreanComposer.resolveToggle(before: original + " ", english: expected,
            hangul: original, atDocStart: true)?.text ?? "", expected, "숫자 조사 확정 뒤 재적용")

        let (off, offClient) = live(keys, enabled: false)
        off.commit(to: offClient, convertEnglish: true)
        expect(offClient.committedText, original, "숫자 조사 전체 OFF")
        for block in [prefix.lowercased(), hangul(prefix), keys.lowercased(), original] {
            let (blocked, sink) = live(keys,
                dictionary: PersonalDictionary(force: [prefix.lowercased()], block: [block]))
            expect(sink.committedText + sink.marked, original, "숫자 조사 전체/접두어 금지 표시")
            blocked.commit(to: sink, convertEnglish: true)
            expect(sink.committedText, original, "숫자 조사 금지 우선")
            expect(blocked.lastConversion == nil, true, "숫자 조사 금지는 원문쌍 없음")
        }
        let (whole, wholeClient) = live(keys, dictionary: PersonalDictionary(force: [keys.lowercased()]))
        expect(wholeClient.committedText + wholeClient.marked, original, "숫자 조사 전체 force는 미리보기 분리 금지")
        whole.commit(to: wholeClient, convertEnglish: true)
        expect(wholeClient.committedText, keys, "숫자 조사 전체 force 우선")
        let entry = RecentReverts.Entry(hangul: original, english: expected)
        expect(entry.blockEntry ?? "", original, "숫자 조사 최근 되돌림 금지 키")
    }

    let customKeys = raw("z9", "에")
    let (custom, customClient) = live(customKeys, dictionary: PersonalDictionary(force: ["z9"]))
    expect(customClient.marked, "z9에", "개인 등록 제품명 조사 표시")
    expect(custom.commit(to: customClient, convertEnglish: true), "z9에", "개인 등록 제품명 조사 확정")

    // 수량만으로는 제품명을 새로 추정하지 않으며 개인 force도 단위 금지를 우회하지 못한다.
    // 2026-11-01 (#106): ml이 단독 변환 단어가 되어 100ml에는 mg와 같이 "영어+조사"로
    // 바뀐다. 수량 추론 금지는 단독으로는 보호되는 mm(ㅡㅡ)으로 확인한다.
    // 2026-11-10 오너 결정(#222 B안): 숫자 바로 뒤의 정확한 단위 기호는 조사가 붙어도 단위다 — 100mm에는 이제 100mm에(아래 #222 검사).
    // 단위가 아닌 숫자 접두어(z9·123)의 추론 금지는 그대로다.
    expect(typeViaController(raw("100mm", "에")).committedText, "100mm에", "#222 숫자+단위+조사(예전 #101 고정 단언을 뒤집음)")
    for prefix in ["z9", "123"] {
        let keys = raw(prefix, "에")
        let (composer, client) = live(keys)
        expect(client.committedText + client.marked, hangul(keys), "미등록 숫자 접두어 조사 표시 보존")
        _ = composer.commit(to: client, convertEnglish: true)
        if prefix != "123" {
            expect(client.committedText == prefix + "에", false, "임의 숫자 접두어 조사 추론 없음")
        }
    }
    // #106: 단독 변환되는 단위(mg·ml)는 숫자 뒤 조사와 함께 같은 결과를 낸다.
    for prefix in ["100mg", "100ml"] {
        let keys = raw(prefix, "에")
        let (composer, client) = live(keys)
        _ = composer.commit(to: client, convertEnglish: true)
        expect(client.committedText, prefix + "에", "#106 단독 변환 단위 + 조사: \(prefix)")
        let (blocked, blockedClient) = live(keys, dictionary: PersonalDictionary(block: [String(prefix.dropFirst(3))]))
        _ = blocked.commit(to: blockedClient, convertEnglish: true)
        expect(blockedClient.committedText == prefix + "에", false, "#106 단위 금지는 조사 결합도 막음: \(prefix)")
    }

    let ambiguousKeys = raw("a24", "에서도")
    let (ambiguous, ambiguousSink) = live(ambiguousKeys,
        dictionary: PersonalDictionary(force: ["a24", raw("a24", "에서")]))
    expect(ambiguousSink.marked, hangul(ambiguousKeys), "숫자 조사 복수 분해는 표시 보류")
    expect(ambiguous.commit(to: ambiguousSink, convertEnglish: true), hangul(ambiguousKeys),
           "숫자 조사 복수 분해는 원문 확정")

    // 접두어 판정, 표시, 확정에서 같은 결합 목록을 사용한다.
    for prefix in ["T800", "a24"] {
        for particle in EnglishParticleSplitter.particles.sorted() {
            let keys = raw(prefix, particle)
            let (composer, client) = live(keys)
            expect(client.marked, prefix + particle, "등록 숫자 이름 전체 조사 미리보기: \(prefix)+\(particle)")
            expect(composer.commit(to: client, convertEnglish: true), prefix + particle,
                   "등록 숫자 이름 전체 조사 확정: \(prefix)+\(particle)")
        }
    }
    for block in ["ml", "ㅢ"] {
        let keys = raw("100ml", "에")
        let (composer, client) = live(keys, dictionary: PersonalDictionary(force: ["100ml"], block: [block]))
        // 2026-11-04: 첫머리 숫자 100은 먼저 앱에 들어간다 — 화면(확정 + 조합 중)으로 본다.
        expect(client.committedText + client.marked, hangul(keys), "숫자 조사 개인 추가도 단위 금지 표시 준수")
        composer.commit(to: client, convertEnglish: true)
        expect(client.committedText, hangul(keys), "숫자 조사 개인 추가도 단위 금지 준수")
    }

    let extended = live(raw("a24", "에"))
    expect(extended.1.marked, "a24에", "숫자 조사 연장 시작")
    _ = extended.0.handleInput("t", client: extended.1)
    expect(extended.1.marked, "a24엣", "숫자 조사 연장 중 prefix 전체 유지")
    _ = extended.0.handleInput("j", client: extended.1)
    expect(extended.1.marked, "a24에서", "숫자 조사 연장 완성")
    expect(extended.0.togglePendingParticlePreview(client: extended.1), true, "숫자 조사 조합 중 원문 선택")
    expect(extended.1.marked, hangul(raw("a24", "에서")), "숫자 조사 조합 중 원문 전체 복원")
    expect(extended.0.togglePendingParticlePreview(client: extended.1), true, "숫자 조사 조합 중 혼합 재선택")
    expect(extended.1.marked, "a24에서", "숫자 조사 조합 중 혼합 전체 복원")
    _ = extended.0.deleteBackward(client: extended.1)
    expect(extended.1.marked, "a24엣", "숫자 조사 삭제 중 prefix 전체 유지")
    _ = extended.0.deleteBackward(client: extended.1)
    expect(extended.1.marked, "a24에", "숫자 조사 삭제 후 짧은 조사")
    expect(extended.0.commit(to: extended.1), "a24에", "숫자 조사 passive는 표시 그대로")
}
