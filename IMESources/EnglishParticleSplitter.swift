import Foundation

/// 영어+조사의 확정 판정과 입력 중 표시. 규칙 설명: docs/input-conversion-rules.md.
enum EnglishParticleSplitter {
    enum Decision: Equatable {
        case mixed(String)
        case preserveHangul
    }

    // 조사의 역할과 결합 순서를 정의한다. 실행 목록을 다른 곳에 중복 보관하지 않는다.
    static let particles: Set<String> = {
        let caseMarkers: Set<String> = ["이", "가", "을", "를", "의", "께서", "이나", "나"]
        let standalone: Set<String> = ["은", "는", "도", "만", "조차", "마저",
                                       "밖에", "뿐", "라도", "이라도"]
        let connectors: Set<String> = ["와", "과", "하고", "랑", "이랑"]
        let relations: Set<String> = [
            "에", "에서", "에게", "한테", "께", "에게서", "한테서",
            "로", "으로", "로서", "으로서", "로써", "으로써",
            "처럼", "보다", "만큼", "부터", "까지",
        ]
        let origins = Set(["에서", "에게서", "한테서", "로", "으로"].map { $0 + "부터" })
        let extensible = relations.union(connectors).union(origins).union(["만", "조차", "마저"])
        var forms = caseMarkers.union(standalone).union(extensible)
        for base in extensible {
            // 받침에 따라 '이랑은', '에서는'처럼 보조사를 결합한다.
            let final = base.unicodeScalars.last!.value
            let topic = (final - 0xAC00) % 28 == 0 ? "는" : "은"
            forms.insert(base + topic)
            forms.insert(base + "도")
            if base != "만" { forms.insert(base + "만") }
        }
        // 2026-10-28 (#101): 국립국어원 한글맞춤법 제41항의 조사 연속 원칙과
        // 한국어기초사전 '라도/이라도'에 맞춘 관계·출발점 뒤 선택 조사다.
        // 앞 영어의 발음은 추측하지 않고 실제 친 라도/이라도만 보존한다.
        for base in relations.union(origins).union(["만"]) {
            let final = base.unicodeScalars.last!.value
            forms.insert(base + ((final - 0xAC00) % 28 == 0 ? "라도" : "이라도"))
        }
        forms.formUnion(["밖에는", "뿐만", "뿐만은", "뿐만이라도"])
        forms.formUnion(["에선", "에겐", "한텐", "으론"])
        // 대화체의 '를요', '에서요', '에서부터는요'도 입력한 그대로 보존한다.
        // 조사 '뿐' 뒤의 서술 표현(뿐이요/뿐이에요)은 별도 활용형이다.
        forms.formUnion(forms.filter { $0 != "뿐" }.map { $0 + "요" })
        // '이다' 꼴은 위 '요' 결합 뒤에 넣어 '예요요'처럼 겹치지 않게 한다.
        return forms.union(copulaForms).union(laterForms)
    }()

    /// 서술격 조사 '이다'의 꼴(#220). 받침에 맞춰 고르지 않고 친 꼴을 그대로 남긴다(예요·이에요 둘 다).
    /// `split`의 한 글자 관문이 이 꼴에만 걸리므로 따로 둔다.
    static let copulaForms: Set<String> = {
        // 2026-11-10 (#220): 자주 쓰는 꼴. `20MB예요`·`10kg이에요`가 자모로 남았다(#218 대본 시험에서 발견).
        var forms: Set<String> = ["이에요", "예요", "이야", "야", "이라", "라", "이라서", "라서", "이라고", "라고",
                                  "입니다", "인데", "인데요"]
        // 2026-11-10 (#220 2차, 오너 "과거형이랑 '일거에요' 같은 미래형도"): 과거형은 받침 뒤 '이었-', 모음 뒤 '였-'을 둘 다 받는다.
        // 추측·관형형은 '일'·'인'(띄어 쓴 `github일 거예요`·`20MB인 파일`)과 붙여 쓰는 흔한 꼴. `일거에요`는 표준이 아니지만
        // 친 꼴을 고치지 않는 원칙대로 그대로 받는다.
        // 2026-11-10 (#220 3차, 오너 "더 넣자 … 우리 조건상 이상이 없다면"): 비표준 '이였-'도 '이었-'과 같은 끝으로 받는다.
        for ending in ["다", "어", "어요", "습니다", "는데", "고", "지만", "으면"] {
            forms.insert("이었" + ending)
            forms.insert("였" + ending)
            forms.insert("이였" + ending)
        }
        forms.formUnion(["인", "일", "일거예요", "일거에요", "일거야", "일걸", "일걸요", "일까", "일까요", "일지도", "일텐데", "일듯"])
        // 2026-11-10 (#220 3차): 연결·조건·인용 꼴(Fable 검수가 문서 빈도로 고른 묶음 + 받침 짝)과 비표준 표기.
        // 넣지 않은 것: 다·이다·요·서(`갠다`→`ros다`·`좨요`가 깨진다), 인지·인가(`새주인지`→`town인지`).
        forms.formUnion(["면", "이면", "며", "이며", "고", "이고", "라는", "이라는", "므로", "이므로", "지만", "이지만",
                         "여야", "이어야", "여서", "이어서", "여도", "이어도", "거나", "이거나", "든", "이든", "라면", "이라면",
                         "이예요", "일꺼야", "일꺼예요", "일꺼에요", "일껄", "일껄요"])
        return forms
    }()

    /// 2026-12-30 (#285, 리뷰 26): 나중에 더한 조사·'이다' 꼴. `API마다`가 `몌ㅑ마다`로, `github에서의`가 `햐소ㅕㅠ에서의`로 남았다.
    /// 위 꼴로 먼저 읽고, 읽히지 않을 때만 이 꼴로 읽는다(`split`). 한 줄에 세우면 oreo로(or대로)·pattern나(patte구나)·beaks으로(be만으로)처럼
    /// 되던 영어가 두 가지로 읽혀 한글로 돌아간다(전수 검사에서 확인).
    /// 고른 기준: 실제 글에서 서로 다른 영어 둘 이상 또는 한글 명사 열 이상 뒤에 쓰인 꼴, 그 꼴의 받침·높임·준말 짝, 흔한 표준 보조사 '야말로'.
    /// 넣지 않은 것(위 `copulaForms`의 다·이다·요·서·인지·인가도 그대로 뺀다):
    /// - 네·니·냐·래: 영어 낱말을 치는 도중 `tran네`(transport)·`mu냐`(music)·`com래`(comfort)로 비친다.
    /// - 지·지요: `헷지`→`gpt지`. 임·임을·인거: `새주임`→`town임`. 같이·보고: `걍같이`→`rid같이`.
    /// - 자·던·치고·고도·고는·고요·지만요: 영어 낱말 뒤에 거의 쓰이지 않는다.
    static let laterForms: Set<String> = {
        var forms: Set<String> = [
            "마다", "대로", "커녕", "은커녕", "는커녕", "야말로", "이야말로", "란", "이란", "든지", "이든지", "에다", "에다가", "에서나",
            "라든가", "이라든가", "라든지", "이라든지", "라던가", "이라던가", "라던지", "이라던지", // '-던'은 비표준이지만 친 꼴 그대로 받는다
            "엔", "론", "까진", "부턴", "보단", "만으론", // '는'의 준말
            "만이", "만을", "만의", "만으로", "만으로는", "만으로도",
        ]
        // 격 조사 '라고'·'께서'와 '에다가'에도 위 관계 조사처럼 는·도·만이 붙는다.
        for base in ["께서", "에다가", "라고", "이라고"] {
            for particle in ["는", "도", "만"] { forms.insert(base + particle) }
        }
        for base in ["에", "에서", "까지", "부터", "로", "으로", "와", "과", "만큼", "로서", "으로서", "로부터", "으로부터"] {
            forms.insert(base + "의")
        }
        // '이다' 꼴. 모음 뒤 꼴이 위 이유로 빠진 것은 받침 뒤 꼴만 있다(이네·이니·이자·이지·이지요·이던).
        forms.formUnion(["니까", "이니까", "니까요", "이니까요", "죠", "이죠", "이지", "이지요", "네요", "이네", "이네요", "입니까",
                         "구나", "이구나", "군요", "이군요", "거든", "이거든", "거든요", "이거든요", "잖아", "이잖아", "잖아요", "이잖아요",
                         "이니", "이자", "이던", "면서", "이면서", "더라도", "이더라도", "인데도", "일때", "일수록", "라는게", "이라는게"])
        for ending in ["던", "음", "을", "다는", "다면", "거든", "거든요", "잖아", "잖아요", "죠", "네요", "구나", "으니까"] {
            for stem in ["이었", "였", "이였"] { forms.insert(stem + ending) }
        }
        for ending in ["이다", "이야", "이에요", "입니다", "이고", "이라", "인데", "이며", "이면", "이었다"] { forms.insert("뿐" + ending) }
        return forms
    }()

    private struct Ending {
        let text: String
        let keys: String
        let isLater: Bool
    }

    // 조사 규칙을 두벌식 키 패턴으로 한 번만 만든다. 매 키 입력에서는 호출하지 않는다.
    // 긴 꼴부터 둔다 — `split`이 새 꼴끼리 겹칠 때 먼저 만난 것을 고른다.
    private static let endings: [Ending] = particles.sorted().compactMap { text in
        ManualToggle.hangulToKeys(text).map { Ending(text: text, keys: $0, isLater: laterForms.contains(text)) }
    }.sorted { $0.keys.count > $1.keys.count }

    /// 마지막 키가 같은 꼴끼리 묶은 것. 묶음 안의 순서는 `endings`와 같다(긴 꼴부터).
    private static let endingsByLastKey = Dictionary(grouping: endings) { $0.keys.last! }

    /// 입력기가 켜질 때 조사 목록을 미리 만들어 둔다. 안 그러면 첫 키가 그 몫(약 1.5ms)을 낸다.
    static func preload() {
        DispatchQueue.global(qos: .utility).async { _ = endingsByLastKey }
    }

    /// 친 키가 조사로 끝나는 모든 꼴. 글자마다 부르므로 마지막 키가 같은 꼴만 견준다(2026-12-30 #331).
    /// 비싼 관문(`maySplit`)보다 먼저 부른다 — 조사로 끝나지 않으면 사전을 볼 일이 없다.
    private static func matchedEndings(_ keys: [Character]) -> [Ending] {
        // 조사 비교에만 같은 자모의 키를 통일한다. 영어 대소문자와 되돌릴 원문은 보존한다.
        let matchingKeys = String(keys.map(canonicalParticleKey))
        guard let last = matchingKeys.last, let candidates = endingsByLastKey[last] else { return [] }
        return candidates.filter { matchingKeys.hasSuffix($0.keys) }
    }

    struct Preview {
        let prefix: String
        let text: String
    }

    /// 완성된 조사에서 시작한 표시만 유효한 조사 연장 동안 유지한다.
    /// 확정은 split으로 다시 판단하며, 미완성 조사를 새 변환 규칙으로 인정하지 않는다.
    /// `leadingShiftIsRollover`는 앞말 판정(`EnglishDetector.shouldConvert`)에 그대로 넘긴다(2026-12-30 #285).
    /// `previousEnglishWord`는 바로 앞의 영어 낱말이다. 앞말을 봐야 정해지는 말에만 쓴다(2026-12-30 #315, `prefixDecision`).
    static func preview(keys: [Character], hangul: String,
                        personalDictionary: PersonalDictionary, previousPrefix: String?,
                        leadingShiftIsRollover: Bool = false, previousEnglishWord: String? = nil,
                        extensionPosition: FileExtensions.Position = .notAfterDot) -> Preview? {
        let matched = matchedEndings(keys)
        guard !matched.isEmpty || previousPrefix != nil,
              maySplit(keys: keys, hangul: hangul, personalDictionary: personalDictionary,
                       previousEnglishWord: previousEnglishWord, extensionPosition: extensionPosition) else { return nil }
        switch splitAfterGate(keys: keys, hangul: hangul, matched: matched, personalDictionary: personalDictionary,
                              leadingShiftIsRollover: leadingShiftIsRollover, previousEnglishWord: previousEnglishWord,
                              extensionPosition: extensionPosition) {
        case .mixed(let text):
            // 2026-11-06 오너(#152): 헷갈리게를 치면 헷가에서 gpt가로 비쳤다가 돌아왔다.
            // 아직 더 긴 우리말로 이어질 수 있으면 미리 바꾸지 않는다. 확정 판정은 그대로라 헷가 + Space는 gpt가다.
            if KoreanDictionary.mayContinue(hangul) { return nil }
            return Preview(prefix: String(text.prefix { $0.isASCII && ($0.isLetter || $0.isNumber) }), text: text)
        case .preserveHangul:
            return nil
        case nil:
            break
        }
        let typed = String(keys)
        guard let prefix = previousPrefix, typed.hasPrefix(prefix), keys.count > prefix.count,
              let prefixHangul = ManualToggle.keysToHangul(prefix) else { return nil }
        guard prefixDecision(prefix, hangul: prefixHangul, personalDictionary: personalDictionary,
                             leadingShiftIsRollover: leadingShiftIsRollover, previousEnglishWord: previousEnglishWord, extensionPosition: extensionPosition) == .accept else {
            return nil
        }
        let suffix = String(typed.dropFirst(prefix.count))
        let matchingSuffix = String(suffix.map(canonicalParticleKey))
        // 2026-12-30 (#285, 리뷰 26): 완성된 꼴인데 위 `split`이 받지 않았으면 확정도 한글이다. A으로의·A라면이 입력 중에만 Adm로의·Afk면으로 보였다.
        guard endings.contains(where: { $0.keys.hasPrefix(matchingSuffix) }), !endings.contains(where: { $0.keys == matchingSuffix }),
              let suffixHangul = ManualToggle.keysToHangul(suffix) else { return nil }
        return Preview(prefix: prefix, text: prefix + suffixHangul)
    }

    /// 2026-12-30 (#315): 우리말샘에 없지만 표제어와 똑같이 지키는 말. 갠잖아(걔는 잖아)는 `ros잖아`가 됐다.
    private static let unlistedKoreanWords: Set<String> = ["갠잖아", "갠잖아요"]

    /// 영어+조사로 갈라지면 안 되는 우리말인가. 네둥이(세둥이·네둥이)는 `spend이`가 됐다 — 오너 결정(2026-12-30 #315)으로 한글로 두되,
    /// 바로 앞이 영어이거나(`marketing spend이`) 대문자로 시작하면(`Spend이`) 영어다.
    private static func isKoreanWord(_ hangul: String, firstKey: Character?, after previousEnglishWord: String?) -> Bool {
        unlistedKoreanWords.contains(hangul) || KoreanDictionary.contains(hangul)
            || (hangul == "네둥이" && previousEnglishWord == nil && firstKey?.isLowercase == true)
    }

    private static func maySplit(keys: [Character], hangul: String, personalDictionary: PersonalDictionary,
                                 previousEnglishWord: String?, extensionPosition: FileExtensions.Position) -> Bool {
        // 2026-11-08 (#202): I(ㅑ)+두 키 조사(ㅑ가 = Irk)가 들어오도록 3키부터 본다. 한 글자 앞부분은 `allowsPrefix`가 I만 받는다.
        guard keys.count >= 3, keys.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }),
              KoreanDictionary.isLoaded else { return false }
        let typed = String(keys)
        return personalDictionary.decision(word: typed, hangul: hangul) == nil
            && !isKoreanWord(hangul, firstKey: keys.first, after: previousEnglishWord)
            && !AlphanumericWords.contains(typed)
            && !FileExtensions.matches(typed, at: extensionPosition)   // 2026-12-30 (#304): idml(ㅑ의)이 `i의`로 갈라졌다
            && (!EnglishDetector.isExplicitEnglishContextWord(typed.lowercased()) || isPronounIWithParticle(keys))
    }

    /// 낱자에 `이…`·`으…` 조사를 붙인 말인가(ㄷ으로·ㄱ이랑). 2026-12-30 (#295): `edm로`·`rdl랑`으로 갈라졌다.
    /// 영어로 읽어도 `EDM으로`·`CDL이랑`이 맞아 조사 첫 글자를 앞말에 붙이는 풀이는 틀리다. 대문자로 친 것과 I(ㅑ)는 그대로 둔다.
    /// ㅢ도 그대로 둔다. 단위 ml의 키라 `10 ml으로`·`1.5ml이에요`가 한글로 남았다. 글쇠 둘로 된 낱자 가운데 영어로 읽던 것은 ㅢ뿐이다(단위와 조사 전수).
    private static func isJamoWithLinkedParticle(keys: [Character], hangul: String) -> Bool {
        guard let jamo = hangul.first, EnglishDetector.isStandaloneJamo(jamo), keys.first != "i", jamo != "ㅢ",
              keys.allSatisfy({ $0.isLowercase || "QWERTOP".contains($0) }) else { return false }  // ㄲㄸㅃㅆㅉㅒㅖ의 Shift는 한글이다
        let ending = hangul.dropFirst()
        return ending.count >= 2 && (ending.hasPrefix("이") || ending.hasPrefix("으")) && particles.contains(String(ending))
    }

    /// I(ㅑ) 바로 뒤가 완성된 조사 하나뿐인가. 단어 전체가 영어 낱말이면 조사를 떼지 않는 관문(smirk가 smi가로 깨지지 않게)의
    /// 유일한 예외다. 2026-11-08 (#202): irk(ㅑ가)·isms(ㅑ는)·irp(ㅑ께)는 영어 낱말이지만 한글 모드에서는 I+조사로 읽는다.
    private static func isPronounIWithParticle(_ keys: [Character]) -> Bool {
        guard let first = keys.first, first == "I" || first == "i" else { return false }
        let rest = String(keys.dropFirst().map(canonicalParticleKey))
        return endings.contains { $0.keys == rest }
    }

    private enum PrefixDecision { case accept, reject, block }

    /// 앞부분은 두 글자 이상이다. 한 글자는 대명사 I(ㅑ)만 받는다 — A는·B가 같은 한 글자 변수는 ㅠ는(우는 표정)처럼
    /// 흔한 한글 입력과 겹쳐 넣지 않았다(P2).
    /// 2026-11-08 (#202, 오너): 예전엔 I 뒤 조사가 안 붙었다. ㅑ를·ㅑ에는 한글로 남고, ㅑ가·ㅑ는은 키열 irk·isms가 영어 사전에 있어
    /// Irk·Isms가 됐다. i+조사 키가 영어 낱말과 겹치는 것은 irk·isms·irp 3개뿐이다(전수 확인).
    static func allowsPrefix(_ prefix: String) -> Bool {
        prefix.count >= 2 || prefix == "I" || prefix == "i"
    }

    /// 숫자 접두어는 등록 제품명, 개인 사전 전체 일치, 숫자 바로 뒤의 정확한 단위 기호만 허용한다.
    /// 일반 영어의 문맥/복합어 추론이나 임의 영숫자를 새 근거로 쓰지 않는다.
    /// (2026-11-10 오너 결정 #222: 예전엔 수량+단위도 근거로 쓰지 않았다(#101) — `16GB`는 되는데 `16GB에`는 `16휴에`였다.)
    private static func prefixDecision(_ prefix: String, hangul: String, personalDictionary: PersonalDictionary,
                                       leadingShiftIsRollover: Bool, previousEnglishWord: String?, extensionPosition: FileExtensions.Position) -> PrefixDecision {
        let preference = personalDictionary.decision(word: prefix, hangul: hangul)
        if preference == .block { return .block }
        if FileExtensions.matches(prefix, at: extensionPosition) { return .accept }
        if prefix.contains(where: AlphanumericWords.isDigit) {
            // 기존 수량 경로와 같이 단위 금지는 개인 전체 추가보다 우선한다.
            if let quantity = MeasurementUnits.splitQuantity(prefix),
               personalDictionary.decision(word: quantity.unit,
                   hangul: String(hangul.dropFirst(quantity.amount.count))) == .block { return .block }
            // 2026-11-10 오너 결정(#222 B안): 숫자 바로 뒤의 정확한 단위 기호는 조사가 붙어도 단위로 본다 — 붙여 쓴 수량 경로와 같은 조건.
            // `20mb예요`·`16GB에`·`35mm는`·`1TB에서`가 바뀌고 `5m는`→`5msms` 같은 쓰레기가 사라진다. `10이`(dl)·`3치`(cl)는 계속 한글이다.
            if let quantity = MeasurementUnits.splitQuantity(prefix),
               MeasurementUnits.allowsAfterQuantity(quantity.unit, hangul: String(hangul.dropFirst(quantity.amount.count)),
                                                    attached: true) { return .accept }
            if MeasurementUnits.isOrdinalOrSize(prefix) { return .accept } // 2026-12-30 (#294): `1st는`·`1920x1080으로`
            guard prefix.contains(where: { $0.isASCII && $0.isLetter }),
                  preference == .forceConvert || AlphanumericWords.contains(prefix) else { return .reject }
            return .accept
        }
        if preference == .forceConvert { return .accept }
        // '내+가', '재가+에서'는 한글이다. 문맥이나 복합어 추론으로 우회하지 않는다.
        // 2026-11-07 (#174): The 예외는 단어 전체일 때만이다. 쏟는·쏟은·쏟을이 The는·The은·The을이 되면 안 된다.
        // 2026-12-30 (#315) 오너 결정: 앞말을 봐야 정해지는 말(야노=dish·걍=rid)에만 앞 영어를 넘긴다(`main dish는`). 모든 앞말에 넘기면
        // `render 새는`이 `render to는`이 된다. fm·ad·qa는 조사가 붙은 것만으로 영어가 분명하다(`fm대로`·`qa는`).
        let word = prefix.lowercased()
        let context = EnglishDetector.joinedAbbreviations.contains(word) ? previousEnglishWord ?? word
            : EnglishDetector.readsPrecedingWord(hangul) ? previousEnglishWord : nil
        return !isKoreanWord(hangul, firstKey: prefix.first, after: previousEnglishWord)
            && !EnglishDetector.isSentenceStartThe(Array(prefix))
            && EnglishDetector.shouldConvert(units: hangul.map(String.init), keys: Array(prefix), previousEnglishWord: context,
                                             leadingShiftIsRollover: leadingShiftIsRollover) ? .accept : .reject
    }

    static func split(keys: [Character], hangul: String, personalDictionary: PersonalDictionary,
                      leadingShiftIsRollover: Bool = false, previousEnglishWord: String? = nil,
                      extensionPosition: FileExtensions.Position = .notAfterDot) -> Decision? {
        // 전체 항목의 개인 지정과 사전 일치는 기존 단어 판정에서 처리한다.
        let matched = matchedEndings(keys)
        guard !matched.isEmpty,
              maySplit(keys: keys, hangul: hangul, personalDictionary: personalDictionary,
                       previousEnglishWord: previousEnglishWord, extensionPosition: extensionPosition) else { return nil }
        return splitAfterGate(keys: keys, hangul: hangul, matched: matched, personalDictionary: personalDictionary,
                              leadingShiftIsRollover: leadingShiftIsRollover, previousEnglishWord: previousEnglishWord,
                              extensionPosition: extensionPosition)
    }

    /// `maySplit`을 지난 키열만 받는다. `matched`는 그 키열의 `matchedEndings`다.
    private static func splitAfterGate(keys: [Character], hangul: String, matched: [Ending], personalDictionary: PersonalDictionary,
                                       leadingShiftIsRollover: Bool, previousEnglishWord: String?,
                                       extensionPosition: FileExtensions.Position) -> Decision? {
        let typed = String(keys)
        var outputs: Set<String> = []
        var containsBlockedPrefix = false
        // 2026-11-07 (#174, 리뷰 F-9): 다른 자리에서 끊으면 앞부분이 표제어인 말(부메랑+은)은 한국어 읽기가 있으니 분리하지 않는다.
        // 부메(qnap)+랑은으로 끊겨 qnap랑은이 됐다. 사용자가 그 앞말을 직접 추가했으면 그 뜻이 우선이다.
        var hasKoreanReading = false
        var hasForcedPrefix = false
        // 2026-12-30 (#285, 리뷰 26): 예전 꼴로 먼저 읽는다. 앞말도 금지도 한국어 읽기도 없을 때만 나중에 더한 꼴로 읽어, 되던 결과가 바뀌지 않게 한다.
        let linkedJamo = isJamoWithLinkedParticle(keys: keys, hangul: hangul)
        for later in [false, true] {
            if later, containsBlockedPrefix || hasKoreanReading || !outputs.isEmpty { break }
            // 2026-11-10 (#220 3차): 한 글자 뒤 전체가 조사로 읽히면(C+이고·A+라고·I+까지만) 그 조사 첫 음절을 앞말에 붙여
            // '이다' 꼴로 끊지 않는다. cdl·afk·irk 같은 broad 낱말이 앞말이 되어 Cdl고·Afk고·IRk지만이 됐다.
            // 한 글자 앞말은 I만 받으므로 C이고는 main처럼 한글로 남고 I까지만은 I까지만이다.
            // 예전 조사에는 걸지 않는다 — gdp만(g+에만)이 ㅎ에만으로 깨지는 것처럼 원래 맞던 약어가 깨진다(시험으로 확인).
            // 나중에 더한 꼴에는 모두 건다(C이란→Cdl란, A으론→Adm론).
            let singleLetterReading = matched.contains { (later || !$0.isLater) && typed.count - $0.keys.count == 1 }
            for ending in matched where ending.isLater == later {
                let prefix = String(typed.dropLast(ending.keys.count))
                guard allowsPrefix(prefix),
                      let prefixHangul = ManualToggle.keysToHangul(prefix) else { continue }
                let isForced = personalDictionary.decision(word: prefix, hangul: prefixHangul) == .forceConvert
                // 2026-12-30 (#341): 점 뒤의 확장자는 낱자나 한 글자 뒤의 조사로 읽지 않는다. `파일.edl랑`이 `파일.ㄷ이랑`, `파일.mdl죠`가 `파일.ㅡ이죠`가 됐다.
                if !isForced, !FileExtensions.matches(prefix, at: extensionPosition),
                   linkedJamo || (singleLetterReading && prefix.count > 1 && (later || copulaForms.contains(ending.text))) { continue }

                switch prefixDecision(prefix, hangul: prefixHangul, personalDictionary: personalDictionary,
                                      leadingShiftIsRollover: leadingShiftIsRollover, previousEnglishWord: previousEnglishWord, extensionPosition: extensionPosition) {
                case .block:
                    containsBlockedPrefix = true
                case .reject:
                    if isKoreanWord(prefixHangul, firstKey: prefix.first, after: previousEnglishWord) { hasKoreanReading = true }
                case .accept:
                    // 새 꼴끼리 겹치면 긴 꼴이 맞다: API는커녕은 APIsms+커녕이 아니다. 개인 추가 앞말은 건너뛰지 않는다.
                    if later, !outputs.isEmpty, !isForced { continue }
                    outputs.insert(prefix + ending.text)
                    if isForced { hasForcedPrefix = true }
                }
            }
        }

        // 금지 또는 복수 해석을 전체 영어 굴절형 추정이 다시 덮지 못하게 한다.
        if containsBlockedPrefix || outputs.count > 1 { return .preserveHangul }
        if hasKoreanReading, !hasForcedPrefix { return nil }
        guard let only = outputs.first else { return nil }
        return .mixed(only)
    }

    /// 같은 자모를 만드는 Shift만 동등하게 취급한다. ㄲ·ㅒ·ㅖ 등은 구분한다. 대문자 말고는 통일해도 자기 자신이다.
    private static func canonicalParticleKey(_ key: Character) -> Character {
        guard let ascii = key.asciiValue, (65...90).contains(ascii) else { return key }
        return canonicalUppercase[Int(ascii) - 65]
    }

    private static let canonicalUppercase = (UInt8(65)...90).map { unshifted(Character(UnicodeScalar($0))) }

    private static func unshifted(_ key: Character) -> Character {
        let lower = Character(String(key).lowercased())
        switch (KeyboardLayout2Set.jamo(for: key), KeyboardLayout2Set.jamo(for: lower)) {
        case let (.consonant(original)?, .consonant(unshifted)?) where original == unshifted:
            return lower
        case let (.vowel(original)?, .vowel(unshifted)?) where original == unshifted:
            return lower
        default:
            return key
        }
    }
}
