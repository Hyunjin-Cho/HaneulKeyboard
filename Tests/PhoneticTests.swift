import Foundation

/// #84 · 2026-10-09: 실제 배포 사전과 조합/명시 변환/되돌림 경로를 함께 검사한다.
func runPhoneticTests() {
    guard let data = try? Data(contentsOf: URL(fileURLWithPath: "Resources/IM/phonetic_dictionary.json")),
          let dictionary = try? PhoneticDictionary.load(data: data) else {
        expect(false, true, "발음 사전 로드")
        return
    }
    expect(dictionary.entries.count, 6855, "발음 사전 입력 표기 수")
    expect(Set(dictionary.entries.map(\.english)).count, 6022, "발음 사전 영문 출력 수")
    expect(dictionary.entries.filter { $0.category == "phone-confirmed" }.count, 29, "확인한 번호 별칭")
    expect(dictionary.entries.filter { $0.category == "phone-reserved" }.count, 6, "다음 3개 번호 별칭")
    for (hangul, english) in ["레스토랑": "restaurant", "라이트": "light", "워크": "work",
                               "애플": "Apple", "엔비디아": "NVIDIA", "삼성": "Samsung",
                               "맥스튜디오": "Mac Studio", "갤럭시24": "Galaxy24", "아이폰17": "iPhone17",
                               "축구": "football", "미식축구": "american football", "야구": "baseball",
                               "라이더": "rider", "스포츠": "sports", "아메리칸": "american",
                               "시각효과": "VFX", "브이에프엑스": "VFX", "초현실주의": "surrealism",
                               "케닝": "kerning", "리깅": "rigging", "프록시": "proxy",
                               "색보정": "color grading", "색교정": "color correction",
                               "폴리": "foley", "아메리카노": "americano", "베이글": "bagel",
                               "기내수하물": "carry-on baggage", "와이파이": "Wi-Fi",
                               "파인튜닝": "fine-tuning", "인공지능": "AI", "검색증강생성": "RAG",
                               "로그라이크": "roguelike", "로그라이트": "roguelite", "셰이더": "shader",
                               "애니메이션": "animation", "스톱모션": "stop-motion", "영화": "movie",
                               "디스코드": "Discord",
                               "선물": "gift", "선물거래": "futures trading", "선물계약": "futures contract",
                               "지수": "index", "메시": "mesh", "줌": "zoom",
                               "사과": "apple", "딸기": "strawberry", "포도": "grape", "수박": "watermelon",
                               "알파": "alpha", "베타": "beta", "감마": "gamma", "원자": "atom",
                               "현물": "spot", "솔리드": "solid", "글래스": "glass", "글라스": "glass"] {
        expect(dictionary.english(for: hangul) ?? "", english, "오너 예시: \(hangul)")
    }
    // #100 · 2026-10-28: 기본 명사와 일반 관계/역할은 고유 인명이 아니다.
    // 실제 사전 조회를 검증하고, 명사 추가가 일반 Space 번역을 켜지는 않는지 아래 전체 경로에서도 검사한다.
    for (hangul, english) in ["학교": "school", "식당": "restaurant", "가게": "store",
                               "주방": "kitchen", "견적서": "quotation",
                               "가족": "family", "친구": "friend", "부모": "parents",
                               "학생": "student", "선생님": "teacher", "형제자매": "siblings",
                               "연구자": "researcher", "성당": "Catholic church",
                               "경차": "small car", "곱창": "small intestine"] {
        expect(dictionary.english(for: hangul) ?? "", english, "기본 명사 지정 의미: \(hangul)")
    }
    // 2026-11-05 (#140): 시인·교수·교사·약사 등은 대표 뜻이 분명해 넣었다. 뜻이 정말 둘인 말만 남긴다.
    for ambiguous in ["일식", "문진", "음차", "교구", "조카"] {
        expect(dictionary.english(for: ambiguous) == nil, true, "새 기본 명사의 다의어 보류: \(ambiguous)")
    }
    // #104 · 2026-10-28: 오너가 확정한 일상 대표 뜻만 복원한다.
    // 일반 Space·조합·NFD·원문 왕복은 아래 사전 전체/신규 배치 검사에도 세 단어를 포함한다.
    for (word, english) in ["선반": "shelf", "세제": "detergent", "장갑": "gloves"] {
        expect(dictionary.english(for: word) ?? "", english, "확정한 대표 뜻 복원: \(word)")
        let selected = ManualToggle.resolve(word: word, phoneticEnabled: true, keyboardEnabled: true,
                                            dictionary: dictionary)
        expect(selected?.text ?? "", english, "대표 뜻은 자판 역변환보다 우선: \(word)")
        expect(selected?.origin == .phonetic, true, "대표 뜻은 등록 단어 변환 출처: \(word)")
    }
    // 2026-11-05 오너(#140): 기본 단어를 넣는다. 일상에서 뜻이 둘인 말만 뺀다("눈 같이 의미가 2개").
    // 사전 뜻 번호가 둘이라고 보류하던 예전 기준을 바꿔, 2026-10-28에 보류한 25개 중 22개도 되돌렸다.
    for (word, english) in ["카드": "card", "집": "house", "책": "book", "회사": "company", "전화": "phone", "사람": "person",
                            "사랑": "love", "하늘": "sky", "오늘": "today", "내일": "tomorrow", "음식": "food", "음악": "music",
                            "여행": "travel", "시간": "time", "꽃": "flower", "나무": "tree", "산": "mountain", "강": "river",
                            "돈": "money", "문": "door", "빵": "bread", "시계": "clock", "칼": "knife", "고기": "meat",
                            "화장실": "restroom", "건조기": "dryer", "금고": "safe", "간장": "soy sauce", "전복": "abalone",
                            "밥": "rice", "사탕": "candy", "유부": "fried tofu", "개미": "ant", "서리": "frost", "군청": "county office",
                            "카페": "cafe", "상점": "shop", "사찰": "Buddhist temple", "리무진": "limousine", "열기구": "hot-air balloon",
                            "로켓": "rocket", "차도": "roadway", "선로": "railroad track", "코": "nose", "유리": "glass", "직선": "straight line"] {
        expect(dictionary.english(for: word) ?? "", english, "기본 단어 등록: \(word)")
        expect(ManualToggle.resolve(word: word, phoneticEnabled: true, keyboardEnabled: true,
                                    dictionary: dictionary)?.origin == .phonetic, true, "기본 단어는 등록 단어 변환 출처: \(word)")
    }
    // 일상에서 뜻이 둘인 말은 넣지 않는다.
    for word in ["과도", "대두", "수수", "눈", "밤", "말", "차", "다리", "머리", "병", "풀", "팔", "키", "기타", "연기", "일"] {
        expect(dictionary.english(for: word) == nil, true, "뜻이 둘인 말 제외: \(word)")
        expect(ManualToggle.resolve(word: word, phoneticEnabled: true, keyboardEnabled: false,
                                   dictionary: dictionary) == nil, true, "뜻이 둘인 말은 변환 후보 없음: \(word)")
    }
    // 자판 그대로 옮기면 영어가 되는 말은 넣지 않는다 — 넣으면 단축키 자판 변환이 깨진다.
    for (word, keys) in ["새": "to", "내": "so", "무": "an", "해": "go", "애": "do"] {
        expect(dictionary.english(for: word) == nil, true, "자판 영어와 겹치는 말 제외: \(word)")
        expect(ManualToggle.resolve(word: word, phoneticEnabled: true, keyboardEnabled: true,
                                    dictionary: dictionary)?.text ?? "", keys, "자판 변환 유지: \(word)→\(keys)")
    }
    for word in ["눈"] {
        let keyboard = ManualToggle.resolve(word: word, phoneticEnabled: true, keyboardEnabled: true,
                                            dictionary: dictionary)
        expect(keyboard?.origin == .keyboard, true, "사전 제외와 기존 자판 변환은 별개: \(word)")
        expect(keyboard?.text ?? "", ManualToggle.hangulToKeys(word)!, "제외된 표기의 자판 위치 변환 유지")
    }
    for word in ["겔럭시", "에플", "레스토런트", "레스토랑에서", "애플은", "맥 스튜디오", "갤럭시024",
                 "갤럭시1", "갤럭시11", "갤럭시19", "갤럭시30", "갤럭시99", "아이폰9", "아이폰10",
                 "아이폰22", "갤럭시24울트라", "아이폰17프로맥스", "갤럭시２４", "애플 ", " 애플", "삼성전자",
                 "축구를", "미식 축구", "라이더가", "스포트", "펑크",
                 "시각 효과", "시각효과를", "브이에프엑쓰", "케닝을", "파인 튜닝", "베이글은", "타임",
                 "선물을", "선물옵션", "디스코오드",
                 "테일러스위프트", "아이유", "봉준호", "뷔", "제이홉", "리오넬메시",
                 "블랙핑크지수", "방탄소년단", "블랙핑크", "비틀스", "콜드플레이"] {
        expect(dictionary.english(for: word) == nil, true, "정확한 등록 표기만 허용: \(word)")
        let fallback = ManualToggle.resolve(word: word, phoneticEnabled: true, keyboardEnabled: true, dictionary: dictionary)
        expect(fallback?.origin != .phonetic, true, "미등록 표기의 발음 추측 없음: \(word)")
        expect(fallback?.text ?? "", ManualToggle.manualToggle(word: word) ?? "", "미등록은 기존 자판 토글: \(word)")
    }
    for word in ["갤럭시27", "갤럭시28", "갤럭시29", "아이폰19", "아이폰20", "아이폰21"] {
        expect(dictionary.english(for: word) != nil, true, "명시 예약 번호: \(word)")
    }

    // 사전 전체를 실제 두벌식 입력으로 재현한다. 숫자는 기존 컨트롤러처럼 문서에 확정된 뒤 조회한다.
    for entry in dictionary.entries {
        guard let keys = ManualToggle.hangulToKeys(entry.hangul) else {
            expect(false, true, "두벌식 도달 불가: \(entry.hangul)")
            continue
        }
        // 2026-10-14: 대표 표본뿐 아니라 등록 전체의 일반 Space 보존과
        // 확정된 한글의 명시 변환도 검사한다. 사전 등록이 자동 번역을 켜지 않는다.
        expect(typeViaController(keys + " ").committedText, entry.hangul + " ",
               "등록 전체 일반 Space 원문 보존: \(entry.hangul)")
        let explicit = ManualToggle.resolve(word: entry.hangul, phoneticEnabled: true,
                                            keyboardEnabled: false, dictionary: dictionary)
        expect(explicit?.text ?? "", entry.english, "등록 전체 확정 명시 변환: \(entry.hangul)")
        expect(explicit?.origin == .phonetic, true, "등록 전체 명시 변환 출처: \(entry.hangul)")
        let client = FakeClient(), composer = KoreanComposer()
        for key in keys { typeKeyViaController(key, composer: composer, client: client) }
        if entry.hangul.contains(where: { $0.isNumber }) {
            composer.commit(to: client) // 숫자 이름은 확정 문서 전체에서 찾는다.
            expect(client.committedText, entry.hangul, "숫자 제품명 원문 보존: \(entry.hangul)")
            let result = ManualToggle.resolve(word: client.committedText, phoneticEnabled: true,
                                              keyboardEnabled: true, dictionary: dictionary)
            expect(result?.text ?? "", entry.english, "숫자 제품명 변환: \(entry.hangul)")
            composer.applyToggle(toEnglish: true, hangul: entry.hangul, english: entry.english, origin: .phonetic)
        } else {
            expect(client.marked, entry.hangul, "발음 단어 조합: \(entry.hangul)")
            expect(composer.commitPhonetic(to: client, dictionary: dictionary), true, "조합 중 한 번 변환: \(entry.hangul)")
            expect(client.committedText, entry.english, "영문 대소문자·공백 보존: \(entry.hangul)")
            expect(composer.hasPendingComposition, false, "확정 후 조합 정리: \(entry.hangul)")
        }
        expect(composer.lastEnglishWord == nil, true, "발음 변환이 자동 영타 문맥을 만들지 않음: \(entry.hangul)")
        let before = "문장 " + entry.english + " "
        let toggle = KoreanComposer.resolveToggle(before: before, english: entry.english, hangul: entry.hangul, atDocStart: true)
        expect(toggle?.text ?? "", entry.hangul, "원래 한글로 되돌림: \(entry.hangul)")
        if let toggle {
            let replaced = (before as NSString).replacingCharacters(
                in: NSRange(location: (before as NSString).length - toggle.offsetFromEnd, length: toggle.replaceLen),
                with: toggle.text)
            expect(replaced, "문장 " + entry.hangul + " ", "인접 문장·공백 유지: \(entry.hangul)")
        }
        for toEnglish in [false, true, false] {
            composer.applyToggle(toEnglish: toEnglish, hangul: entry.hangul, english: entry.english)
            expect(composer.shouldRecordAutomaticRevert, false, "수동 왕복은 오변환 기록에서 제외: \(entry.hangul)")
        }
        let nfd = entry.hangul.decomposedStringWithCanonicalMapping
        expect(dictionary.english(for: nfd) ?? "", entry.english, "붙여넣은 NFD 표기: \(entry.hangul)")
    }

    // 2026-10-14: 새 일반 명사는 영어 문맥·설정·개인 금지와 섞어 검사한다.
    // 사전 확장이 문장 추측이나 조사 제거로 번지지 않는지 확인한다.
    for fixturePath in ["dictionary/records/2026-10-14-phonetic-common-nouns.tsv", "dictionary/records/2026-10-18-phonetic-common-nouns.tsv", "dictionary/records/2026-10-18-phonetic-reviewed-nouns.tsv", "dictionary/records/2026-10-28-phonetic-basic-nouns.tsv"] {
        if let nounFixture = try? String(contentsOfFile: fixturePath, encoding: .utf8) {
            for line in nounFixture.split(separator: "\n").dropFirst() {
                let columns = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
                guard columns.count >= 2 else { expect(false, true, "명사 표본 열 누락"); continue }
                let original = columns[0], english = columns[1]
                let keys = ManualToggle.hangulToKeys(original)!
                expect(dictionary.english(for: original) ?? "", english, "새 명사 지정 의미: \(original)")
                for previous in ["the", "want"] {
                    expect(typeWordsViaController([previous, keys]).last ?? "", original,
                           "영어 뒤 새 명사 Space 유지: \(previous) \(original)")
                }
                expect(ManualToggle.resolve(word: original, phoneticEnabled: false,
                    keyboardEnabled: false, dictionary: dictionary) == nil, true, "새 명사 두 설정 OFF: \(original)")
                expect(ManualToggle.resolve(word: original, phoneticEnabled: false,
                    keyboardEnabled: true, dictionary: dictionary)?.text ?? "", keys, "새 명사 발음 OFF는 자판 토글: \(original)")
                for suffix in ["는", "를", "의", "에서"] {
                    let extended = original + suffix
                    expect(dictionary.english(for: extended) == nil, true, "새 명사 조사 추측 없음: \(extended)")
                    expect(ManualToggle.resolve(word: extended, phoneticEnabled: true,
                        keyboardEnabled: false, dictionary: dictionary) == nil, true, "새 명사 조사 일부만 번역하지 않음: \(extended)")
                }
                for (followingKeys, followingHangul) in [("so", "내"), ("to", "새")] {
                    let composer = KoreanComposer(), client = FakeClient()
                    composer.autoEnglishEnabled = false
                    composer.personalDictionary = PersonalDictionary(forceList: [keys], blockList: [keys, original])
                    let personalBefore = composer.personalDictionary
                    composer.beginExternalEnglishContext("the")
                    for key in keys { typeKeyViaController(key, composer: composer, client: client) }
                    expect(composer.commitPhonetic(to: client, dictionary: dictionary), true,
                           "새 명사 자동 OFF·금지에서도 명시 변환: \(original)")
                    expect(client.committedText, english, "새 명사 명시 변환 결과: \(original)")
                    expect(composer.lastConversion?.hangul ?? "", original, "새 명사 원문 쌍 보존: \(original)")
                    expect(composer.lastEnglishWord == nil, true, "새 명사 변환 뒤 영어 문맥 없음: \(original)")
                    expect(composer.shouldRecordAutomaticRevert, false, "새 명사 변환은 자동 오류 기록 아님: \(original)")
                    expect(composer.personalDictionary == personalBefore, true, "새 명사 명시 변환이 개인 사전을 수정하지 않음: \(original)")
                    composer.autoEnglishEnabled = true
                    typeKeyViaController(" ", composer: composer, client: client)
                    for key in followingKeys { typeKeyViaController(key, composer: composer, client: client) }
                    composer.commit(to: client, convertEnglish: true)
                    expect(client.committedText, english + " " + followingHangul,
                           "새 명사 변환이 뒤 한국어를 영어로 만들지 않음: \(original) \(followingHangul)")
                }
            }
        } else {
            expect(false, true, "새 명사 독립 표본 목록 로드")
        }
    }
    for ambiguous in ["용량", "눈", "밤", "말", "차"] {
        expect(dictionary.english(for: ambiguous) == nil, true, "새 명사 애매한 뜻 제외: \(ambiguous)")
    }
    expect(dictionary.english(for: "배") ?? "", "pear", "기존 지정 과일 뜻은 명사 확장으로 삭제하지 않음")
    // 2026-12-30 (#315) 오너 결정: 일상 말과 겹치거나 영어가 틀린 다섯만 뺐다. 단축키는 다른 미등록 낱말처럼 자판 그대로 바꾼다.
    for (word, keys) in [("조정", "whwjd"), ("퓨전", "vbwjs"), ("모호", "ahgh"), ("피", "vl"), ("냉이", "soddl")] {
        expect(dictionary.english(for: word) == nil, true, "#315 뺀 낱말: \(word)")
        expect(ManualToggle.resolve(word: word, phoneticEnabled: true, keyboardEnabled: true, dictionary: dictionary)?.text ?? "", keys,
               "#315 뺀 낱말은 자판 변환: \(word)")
    }
    for (word, english) in [("고추냉이", "wasabi"), ("요트", "yacht"), ("파이", "pie")] {
        expect(dictionary.english(for: word) ?? "", english, "#315 이웃 낱말 유지: \(word)")
    }

    // 자동 변환/수동 키 배열 변환과 다른 원문을 기억해야 한다.
    expect(ManualToggle.resolve(word: "재가", phoneticEnabled: true, keyboardEnabled: true, dictionary: dictionary)?.text ?? "", "work", "기존 재가→work")
    expect(ManualToggle.resolve(word: "work", phoneticEnabled: true, keyboardEnabled: true, dictionary: dictionary)?.text ?? "", "재가", "새 영어 입력은 기존 자판 역변환")
    expect(ManualToggle.resolve(word: "워크", phoneticEnabled: false, keyboardEnabled: true, dictionary: dictionary)?.text ?? "", "dnjzm", "발음 설정 OFF")
    expect(ManualToggle.resolve(word: "워크", phoneticEnabled: true, keyboardEnabled: false, dictionary: dictionary)?.text ?? "", "work", "발음과 모든 단어 토글 설정 독립")
    expect(ManualToggle.resolve(word: "워크", phoneticEnabled: false, keyboardEnabled: false, dictionary: dictionary) == nil, true, "두 설정 OFF")
    expect(ManualToggle.resolve(word: "워크", phoneticEnabled: true, keyboardEnabled: true, dictionary: .empty)?.text ?? "", "dnjzm", "사전 누락은 기존 기능 유지")

    for hangul in ["레스토랑", "워크", "라이트", "애플", "아이폰", "맥스튜디오", "엔비디아", "삼성", "갤럭시24",
                   "축구", "미식축구", "야구", "라이더", "스포츠",
                   "시각효과", "브이에프엑스", "컬러그레이딩", "파인튜닝", "기내수하물", "로그라이크",
                   "선물", "선물거래", "디스코드", "사과", "딸기", "포도", "수박",
                   "알파", "베타", "감마", "원자", "현물", "솔리드", "글래스", "글라스"] {
        let keys = ManualToggle.hangulToKeys(hangul)!
        expect(typeViaController(keys + " ").committedText, hangul + " ", "일반 Space는 발음 변환 없음: \(hangul)")
        let client = FakeClient(), composer = KoreanComposer()
        composer.autoEnglishEnabled = false
        composer.personalDictionary = PersonalDictionary(block: [keys])
        for key in keys { typeKeyViaController(key, composer: composer, client: client) }
        if !hangul.contains(where: { $0.isNumber }) {
            expect(composer.commitPhonetic(to: client, dictionary: dictionary), true, "자동 변환 OFF/금지와 명시 변환 독립: \(hangul)")
        }
    }
    // 같은 의미의 여러 표기는 원래 입력한 한글 각각으로 돌아와야 한다.
    for original in ["축구", "풋볼"] {
        expect(KoreanComposer.resolveToggle(before: "football ", english: "football", hangul: original,
                                             atDocStart: true)?.text ?? "", original, "별칭 원문 보존: \(original)")
    }
    for original in ["시각효과", "브이에프엑스"] {
        expect(KoreanComposer.resolveToggle(before: "VFX ", english: "VFX", hangul: original,
                                             atDocStart: true)?.text ?? "", original, "VFX 별칭 원문 보존: \(original)")
    }
    expect(dictionary.english(for: "코트") ?? "", "coat", "스포츠 확장으로 기존 의류 뜻을 덮어쓰지 않음")
    expect(dictionary.english(for: "타이어펑크") ?? "", "puncture", "펑크 장르와 타이어 문제 구분")
    expect(dictionary.english(for: "쿨다운") ?? "", "cool-down", "게임 확장도 기존 출력 표기 유지")
    // 금융 문맥 뒤에서도 단독 선물의 지정 의미를 바꾸지 않는다.
    do {
        let composer = KoreanComposer(), client = FakeClient()
        for key in "stock " { typeKeyViaController(key, composer: composer, client: client) }
        for key in ManualToggle.hangulToKeys("선물")! { typeKeyViaController(key, composer: composer, client: client) }
        expect(composer.commitPhonetic(to: client, dictionary: dictionary), true, "금융 문맥 뒤 선물 명시 변환")
        expect(client.committedText, "stock gift", "선물은 문맥과 무관하게 gift")
        expect(composer.lastConversion?.hangul ?? "", "선물", "금융 문맥 뒤에도 원래 단어 보존")
    }
    for word in ["american", "American", "AMERICAN", "rider", "sports", "football", "baseball"] {
        expect(typeViaController(word).committedText, word, "기존 영타 자동 변환: \(word)")
    }
    expect(typeViaController("american football ").committedText, "american football ", "미식축구 영문 직접 입력")
    do {
        let composer = KoreanComposer(), client = FakeClient()
        for key in "apple" { _ = composer.handleInput(String(key), client: client) }
        composer.commit(to: client, convertEnglish: true)
        expect(composer.shouldRecordAutomaticRevert, true, "기존 자동 변환 기록 유지")
        let pair = composer.lastConversion!
        composer.applyToggle(toEnglish: false, hangul: pair.hangul, english: pair.english)
        expect(composer.shouldRecordAutomaticRevert, true, "자동 변환 되돌림 기록 유지")
        composer.resetEnglishContext()
        expect(composer.shouldRecordAutomaticRevert, false, "포커스 변경 시 변환 출처 초기화")
    }
    do {
        let composer = KoreanComposer(), client = FakeClient()
        for key in ManualToggle.hangulToKeys("애플")! { _ = composer.handleInput(String(key), client: client) }
        _ = composer.deleteBackward(client: client)
        expect(composer.commitPhonetic(to: client, dictionary: dictionary), false, "조합 수정 후 오래된 후보 사용 금지")
    }
    for neighbor in ["가", "ㄱ", "ᄀ", "A", "9", "'", "’"] {
        expect(PhoneticDictionary.isBoundary(neighbor), false, "단어 중간 보호: \(neighbor)")
    }
    for neighbor in [nil, "", " ", ".", ",", "\n", "🙂"] as [String?] {
        expect(PhoneticDictionary.isBoundary(neighbor), true, "단어 경계 허용")
    }
    // malformed dictionary must fail as a whole, not let duplicate/invalid data silently win.
    for json in [
        #"{"schemaVersion":2,"entries":[]}"#,
        #"{"schemaVersion":1,"entries":[{"hangul":"애플","english":"Apple","category":"brand"},{"hangul":"애플","english":"apple","category":"brand"}]}"#,
        #"{"schemaVersion":1,"entries":[{"hangul":"에 플","english":"Apple","category":"brand"}]}"#,
        #"{"schemaVersion":1,"entries":[{"hangul":"애플","english":"Apple\n","category":"brand"}]}"#,
        #"{"schemaVersion":1,"entries":[{"hangul":"애플","english":"Apple","category":"guessed"}]}"#
    ] {
        expect((try? PhoneticDictionary.load(data: Data(json.utf8))) == nil, true, "잘못된 사전 안전 차단")
    }
}
