import Foundation

// 2026-11-07 (#177): 메인 앱 화면 쪽 판단·자원 검사. 화면(AppKit·SwiftUI)은 띄우지 않는다.
//   scripts/run_onboarding_tests.sh  (저장소 루트에서 실행 — 자원 경로는 현재 폴더 기준)
// 컴파일: Shared/HaneulDefaultsKeys.swift · Sources/App/AppUIDecisions.swift · Sources/Onboarding/OnboardingScrollData.swift

var failures = 0
var passes = 0

func expect(_ condition: Bool, _ label: String) {
    if condition { passes += 1 } else { failures += 1; print("FAIL \(label)") }
}

func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ label: String) {
    if actual == expected { passes += 1 } else { failures += 1; print("FAIL \(label): expected \(expected), got \(actual)") }
}

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)

func readSource(_ path: String) -> String? {
    try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
}

/// 마크다운에서 `heading` 줄 다음부터 다음 `## ` 제목 앞까지. 그 제목이 없으면 nil.
func markdownSection(_ text: String, heading: String) -> String? {
    guard let start = text.range(of: "\n\(heading)\n") else { return nil }
    let rest = text[start.upperBound...]
    return String(rest[..<(rest.range(of: "\n## ")?.lowerBound ?? rest.endIndex)])
}

/// 2026-11-17 (폴더 정리): 앱 소스는 `Sources/` 아래 기능별 하위 폴더에 있다. 하위 폴더까지 훑는다.
/// 예전처럼 `Sources` 바로 아래만 보면 파일을 옮긴 뒤 검사가 아무 파일도 안 읽고 통과한다.
let appSourcePaths: [String] = {
    guard let walker = FileManager.default.enumerator(atPath: root.appendingPathComponent("Sources").path) else { return [] }
    return walker.compactMap { $0 as? String }.filter { $0.hasSuffix(".swift") }.map { "Sources/" + $0 }.sorted()
}()

/// 앱 화면 검사(설정 키 리터럴·상태 글자색)가 훑는 파일. 2026-11-17 (#267 Codex 리뷰 P2): BundleTrust는 Shared로 옮겼지만
/// 예전처럼 검사 범위에 남긴다(Shared의 다른 파일은 정의 파일이라 넣지 않는다 — HaneulDefaultsKeys가 키의 정본).
let appScanPaths: [String] = appSourcePaths + ["Shared/BundleTrust.swift"]

/// 앱 소스를 파일 이름으로 찾아 읽는다. 없거나 같은 이름이 둘 이상이면 실패로 센다(빈 글로 조용히 넘어가지 않게).
func appSource(_ name: String) -> String {
    let hits = appSourcePaths.filter { ($0 as NSString).lastPathComponent == name }
    guard hits.count == 1, let text = readSource(hits[0]) else {
        expect(false, "앱 소스 찾기: \(name) — \(hits.count)개")
        return ""
    }
    return text
}

// MARK: - 안내 1페이지 설치 칸 강조 (#187)

func runOnboardingInstallPanelTests() {
    typealias P = OnboardingInstallPanel
    expectEqual(P.resolve(statusKnown: false, busy: false, installed: false, refreshNeeded: false), .checking, "읽기 전에는 빨갛게 하지 않는다")
    expectEqual(P.resolve(statusKnown: true, busy: true, installed: false, refreshNeeded: false), .checking, "설치 중에는 빨갛게 하지 않는다")
    expectEqual(P.resolve(statusKnown: true, busy: false, installed: false, refreshNeeded: false), .actionNeeded, "읽었고 없음 = 강조")
    expectEqual(P.resolve(statusKnown: true, busy: false, installed: true, refreshNeeded: true), .actionNeeded, "입력기가 낡음 = 강조")
    expectEqual(P.resolve(statusKnown: false, busy: false, installed: true, refreshNeeded: true), .checking, "낡음도 읽기 전에는 강조하지 않는다")
    expectEqual(P.resolve(statusKnown: true, busy: false, installed: true, refreshNeeded: false), .ready, "설치 완료")
    expectEqual(P.resolve(statusKnown: true, busy: true, installed: true, refreshNeeded: false), .checking, "업데이트 교체 중 = 확인 중")
}

// MARK: - 후원 주소 (#20) — 주소가 틀리면 돈이 잘못 간다

func runSupportLinkTests() {
    expectEqual(SupportLink.sponsors.absoluteString, "https://github.com/sponsors/Hyunjin-Cho", "오너가 대조한 후원 주소")
    expect(readSource(".github/FUNDING.yml")?.contains("github: \(SupportLink.account)") == true, "FUNDING.yml이 앱과 같은 계정")
    expect(readSource("PRIVACY.md")?.contains(SupportLink.sponsors.absoluteString) == true, "개인정보 문서가 앱과 같은 주소")
    expect(readSource("README.md")?.contains(SupportLink.sponsors.absoluteString) == true, "README가 앱과 같은 주소")
    // 2026-11-08 (#20): 응원 창 A안 — 후원처 목록. 첫 줄은 GitHub Sponsors이고 주소가 정본과 같다.
    expectEqual(SupportLink.channels.first?.url, SupportLink.sponsors, "후원처 목록 첫 줄 = GitHub Sponsors")
    expect(Set(SupportLink.channels.map(\.id)).count == SupportLink.channels.count, "후원처 id가 겹치지 않는다")
    expect(SupportLink.channels.count <= 3, "응원 창에는 후원처가 3곳까지 들어간다")
}

// MARK: - 입력기 상태 표시 (리뷰 app-ui-F-1)

func runIMEStatusTests() {
    typealias P = IMEStatusPresentation
    // 읽기 전: 캐시된 false를 "미설치"로 말하지 않는다.
    expectEqual(P.resolve(statusKnown: false, busy: false, installed: false, disabled: false), .checking, "읽기 전 = 확인 중")
    // 로그인 직후 입력기 준비 중(ensureIMEActive): 설치된 입력기를 "미설치"라고 하지 않는다.
    expectEqual(P.resolve(statusKnown: true, busy: true, installed: false, disabled: false), .checking, "작업 중 = 확인 중(미설치 아님)")
    // 작업 중에는 "다시 켜기"도 권하지 않는다(작업권을 잡고 있어 눌러도 busy 오류).
    expectEqual(P.resolve(statusKnown: true, busy: true, installed: false, disabled: true), .checking, "작업 중 = 다시 켜기 아님")
    expectEqual(P.resolve(statusKnown: true, busy: false, installed: false, disabled: false), .notInstalled, "읽었고 없음 = 미설치")
    expectEqual(P.resolve(statusKnown: true, busy: false, installed: false, disabled: true), .disabled, "읽었고 꺼짐 = 다시 켜기")
    // 이미 쓸 수 있는 입력기는 다른 작업(업데이트 등)이 돌아도 안내 칸을 만들지 않는다.
    expectEqual(P.resolve(statusKnown: true, busy: true, installed: true, disabled: false), .ready, "설치됨 + 작업 중 = 정상")
    expectEqual(P.resolve(statusKnown: false, busy: false, installed: true, disabled: false), .ready, "설치됨 = 정상")
    expect(P.ready.menuTitle == nil, "정상이면 메뉴 칸 제목 없음")
    expect(P.checking.menuTitle?.contains("확인") == true, "확인 중 제목에 '확인'")
    expect(P.checking.menuTitle?.contains("미설치") == false, "확인 중 제목에 '미설치' 없음")
    expect(P.notInstalled.menuTitle?.contains("미설치") == true, "미설치 제목")
    expect(P.disabled.menuTitle?.contains("다시 켜기") == true, "꺼짐 제목")
    // 2026-12-30 (#286): 준비 판단은 AppCore 한 곳이다. 안내의 마지막 버튼과 다른 자리가 서로 다른 뜻으로 "준비됨"을 말하지 않게 한다.
    expect(appSource("AppCore.swift").contains("var isIMEReady: Bool { imeInstalled && !imeRefreshNeeded && !isPreparingIME }"), "준비 판단의 정의")
    expect(appSource("OnboardingView.swift").contains("private var ready: Bool { core.isIMEReady }"), "안내가 같은 준비 판단을 쓴다")
}

// MARK: - 입력 소스 문구 (리뷰 app-ui-F-7)

func runInputSourceTests() {
    typealias D = InputSourceDescription
    let haneul = "com.hyunjincho.inputmethod.haneul.korean"
    let cases: [(String?, String?, D)] = [
        (haneul, "하늘키보드", .haneul),
        ("com.apple.inputmethod.Korean.2SetKorean", "두벌식", .otherKorean(name: "두벌식")),
        ("com.apple.inputmethod.Korean.HNCRomaja", nil, .otherKorean(name: nil)),
        ("com.apple.keylayout.ABC", "ABC", .other(name: "ABC")),
        ("com.apple.inputmethod.Kotoeri.RomajiTyping.Japanese", "히라가나", .other(name: "히라가나")),
        ("com.apple.keylayout.French", "프랑스어", .other(name: "프랑스어")),
        ("com.apple.keylayout.ABC", "  ", .other(name: nil)),
        (nil, nil, .unknown),
    ]
    for (id, name, expected) in cases {
        expectEqual(D.classify(sourceID: id, localizedName: name, haneulID: haneul), expected, "분류 \(id ?? "nil")")
    }
    // 하늘키보드는 이름과 상관없이 ID 정확 일치만 인정한다(접두어만 같은 다른 모드는 하늘키보드가 아니다 — 안내 창의 `selectedHaneul`과 같은 규칙).
    expectEqual(D.classify(sourceID: haneul + ".other", localizedName: nil, haneulID: haneul), .otherKorean(name: nil), "접두어만 같음 = 하늘키보드 아님")
    expectEqual(D.classify(sourceID: "com.hyunjincho.inputmethod.haneul", localizedName: nil, haneulID: haneul), .other(name: nil), "부모 ID만 같음 = 하늘키보드 아님")

    // 한국어 외 입력 소스를 "영어"라고 말하지 않는다. (메뉴·툴팁·VoiceOver 모두)
    for source in [D.other(name: "ABC"), .other(name: "히라가나"), .other(name: nil), .unknown, .otherKorean(name: "두벌식")] {
        for text in [source.menuLine, source.toolTip, source.accessibilityLabel] {
            expect(!text.contains("영어"), "'영어' 단정 없음: \(text)")
        }
    }
    expectEqual(D.haneul.menuLine, "현재 입력 소스: 하늘키보드", "하늘키보드 메뉴 문구")
    expectEqual(D.other(name: "ABC").menuLine, "현재 입력 소스: ABC", "ABC 메뉴 문구(이름 그대로)")
    expectEqual(D.other(name: nil).menuLine, "현재 입력 소스: 다른 입력 소스", "이름을 모를 때 메뉴 문구")
    expect(D.otherKorean(name: "두벌식").menuLine.contains("하늘키보드가 아니에요"), "Apple 두벌식은 하늘키보드가 아니라고 말한다")
    expect(D.otherKorean(name: nil).menuLine.contains("한국어 입력 소스"), "이름 모르는 한국어 소스")
    expectEqual(D.unknown.menuLine, "현재 입력 소스를 확인하지 못했어요", "읽지 못했을 때")
    expectEqual(D.other(name: "ABC").toolTip, "하늘키보드 · 현재 입력 소스: ABC", "툴팁")
    expectEqual(D.other(name: "ABC").accessibilityLabel, "하늘키보드, 현재 입력 소스 ABC", "VoiceOver")
    expectEqual(D.unknown.accessibilityLabel, "하늘키보드, 현재 입력 소스를 확인하지 못했어요", "VoiceOver(알 수 없음)")
}

// MARK: - defaults 키·도메인 (리뷰 app-ui-F-8)

func runDefaultsKeyTests() {
    // 저장 형식이 바뀌면 안 된다 — 사용자 저장소에 이미 쓰인 값이다.
    expectEqual(HaneulDefaultsKey.hasCompletedOnboarding, "haneul.hasCompletedOnboarding", "키: 안내 완료")
    expectEqual(HaneulDefaultsKey.autoEnglishEnabled, "haneul.autoEnglishEnabled", "키: 영타 자동 변환")
    expectEqual(HaneulDefaultsKey.mainAppPath, "haneul.mainAppPath", "키: 메인 앱 경로")
    expectEqual(HaneulDefaultsKey.mainAppFileID, "haneul.mainAppFileID", "키: 메인 앱 파일 번호")

    // 입력기(IMESources)는 아직 같은 문자열을 직접 쓴다. 한쪽만 바뀌면 설정이 입력기에 조용히 반영되지 않으므로 소스 글로 일치를 확인한다.
    // 입력기가 이 상수로 옮겨 가면 `HaneulDefaultsKey.<이름>` 표기도 인정한다.
    let imeUses: [(file: String, key: String, name: String)] = [
        ("IMESources/HaneulInputController.swift", HaneulDefaultsKey.autoEnglishEnabled, "autoEnglishEnabled"),
        ("IMESources/OrphanWatcher.swift", HaneulDefaultsKey.mainAppPath, "mainAppPath"),
        ("IMESources/OrphanWatcher.swift", HaneulDefaultsKey.mainAppFileID, "mainAppFileID"),
    ]
    for use in imeUses {
        guard let text = readSource(use.file) else { expect(false, "입력기 소스 읽기: \(use.file)"); continue }
        expect(text.contains("\"\(use.key)\"") || text.contains("HaneulDefaultsKey.\(use.name)"),
               "입력기(\(use.file))가 같은 키를 쓴다: \(use.key)")
    }
    // 앱 쪽에 같은 문자열이 상수 밖에 다시 퍼지지 않았는지(복제 회귀 방지). 정의 파일 자신은 제외한다.
    expect(appSourcePaths.count >= 40, "앱 소스를 하위 폴더까지 찾음: \(appSourcePaths.count)개")
    var strays: [String] = []
    for path in appScanPaths {
        guard let text = readSource(path) else { expect(false, "앱 소스 읽기: \(path)"); continue }
        let file = (path as NSString).lastPathComponent
        for literal in ["\"com.hyunjincho.inputmethod.haneul\"", "\"haneul.hasCompletedOnboarding\"",
                        "\"haneul.autoEnglishEnabled\"", "\"haneul.mainAppPath\"", "\"haneul.mainAppFileID\""]
        where text.contains(literal) {
            // 입력기 번들 ID의 정본 정의 한 줄(IMEInstaller.imeBundleID)만 허용한다.
            if file == "IMEInstaller.swift", literal == "\"com.hyunjincho.inputmethod.haneul\"",
               text.components(separatedBy: literal).count == 2 { continue }
            strays.append("\(file): \(literal)")
        }
    }
    expect(strays.isEmpty, "앱 Sources에 흩어진 설정 도메인·키 리터럴 없음 \(strays)")
}

// MARK: - 풀린 입력기 오류 거두기 (2026-12-30 #286, 리뷰 33)

func runResolvedIMEErrorTests() {
    typealias D = IMEErrorDecision
    // 리뷰 재현: 설치는 됐는데 켜지지 않아 오류가 났고, 사용자가 시스템 설정에서 직접 켰다.
    expect(D.isResolved(ready: true, refreshNeeded: false, duplicateOnDisk: false), "입력기를 쓸 수 있게 됐으면 지난 오류를 거둔다")
    // 아직 맞는 말인 오류는 남긴다.
    expect(!D.isResolved(ready: true, refreshNeeded: true, duplicateOnDisk: false), "입력기가 앱보다 낡았으면 업데이트 실패 오류를 남긴다")
    expect(!D.isResolved(ready: true, refreshNeeded: false, duplicateOnDisk: true), "시스템·사용자 폴더에 입력기가 함께 있으면 잔재를 지우지 못한 오류를 남긴다")
    for stale in [false, true] { for duplicate in [false, true] {
        expect(!D.isResolved(ready: false, refreshNeeded: stale, duplicateOnDisk: duplicate), "미설치·꺼짐이면 오류를 남긴다: 낡음=\(stale) 둘 다 있음=\(duplicate)")
    }}
    // 화면은 띄울 수 없어 연결만 본다. 오류를 거두는 심판은 AppCore 한 곳이고, 두 화면은 자기가 들고 있던 문장을 그 신호로 비운다.
    let core = appSource("AppCore.swift")
    func body(_ signature: String) -> String {
        guard let start = core.range(of: signature), let end = core.range(of: "\n    }\n", range: start.upperBound..<core.endIndex) else {
            expect(false, "AppCore에서 찾음: \(signature)"); return ""
        }
        return String(core[start.upperBound..<end.lowerBound])
    }
    let update = body("private func updateIMEStatus() async {")
    expect(update.contains("IMEErrorDecision.isResolved(ready: ready, refreshNeeded: stale, duplicateOnDisk: ") && update.contains("imeActivationError = nil"),
           "입력기 상태를 읽을 때마다 풀린 오류를 거둔다")
    // 등록이 늦게 켜져 상태를 다시 읽는 사이에 풀린 오류를 화면이 새로 받아 들고 있지 않게 한다.
    let install = body("func installIME() async -> Error? {")
    expect(install.contains("return imeActivationError") && !install.contains("return error\n"), "설치는 다시 읽은 뒤에도 남은 오류만 돌려준다")
    expect(core.contains("var isIMEReadyWithoutError: Bool { isIMEReady && imeActivationError == nil }"), "오류까지 풀렸다는 신호의 정의")
    expect(appSource("OnboardingView.swift").contains(".onChange(of: core.isIMEReadyWithoutError) { _, resolved in if resolved { installError = nil } }"),
           "안내가 들고 있던 설치 오류를 비운다")
    expect(appSource("InputMethodSettingsSection.swift").contains(".onChange(of: core.isIMEReadyWithoutError) { _, resolved in if resolved { operationError = nil } }"),
           "설정이 들고 있던 설치·업데이트 오류를 비운다")
}

// MARK: - 로그인 항목 등록 (2026-12-30 #286, 리뷰 40)

func runLoginItemRegistrationTests() {
    // 판단은 `ComposerTests.runLoginItemTests()`가 본다. 여기서는 켜는 두 자리(안내를 끝낸 뒤 자동 등록 · 아이콘 토글)가 그 답으로 적는지 본다.
    expect(appSource("LoginItem.swift").contains("LoginItemDecision.registrationSettled(register:"), "켜기는 시도했다고 적어도 되는지를 돌려준다")
    expect(appSource("HaneulKeyboardApp.swift").contains("if LoginItem.state != .off || LoginItem.turnOn() { defaults.set(true, forKey: LoginItemDecision.autoRegisteredKey) }"),
           "자동 등록: 이미 등록됐거나 허용을 기다리면 등록을 부르지 않고, 실패하면 적지 않는다")
    expect(appSource("AppManagementSettingsTab.swift").contains("UserDefaults.standard.set(LoginItem.turnOn(), forKey: LoginItemDecision.autoRegisteredKey)"),
           "아이콘 토글: 켜기에 실패하면 적지 않는다")
    let strays = appSourcePaths.filter { (readSource($0) ?? "").contains("LoginItem.set(enabled: true)") }
    expect(strays.isEmpty, "결과를 버리고 켜는 자리가 없다 \(strays)")
}

// MARK: - 시연의 다시 보기 버튼 (2026-12-30 #286, 리뷰 41)

func runConversionDemoReplayTests() {
    // 동작 줄이기에서는 시연이 돌지 않고 결과만 보여, 다시 보기를 눌러도 아무 일이 없었다. 그때는 버튼을 그리지 않는다.
    // 화면은 띄울 수 없어 코드로 본다: 버튼은 하나이고, 동작 줄이기를 보는 조건 안에 있으며, 보는 중에 설정이 바뀌면 시연을 새로 시작한다.
    let sketch = appSource("OnboardingSketch.swift")
    guard let start = sketch.range(of: "struct OnboardingConversionDemo: View {") else { expect(false, "시연 뷰를 찾음"); return }
    let demo = String(sketch[start.upperBound...])
    expectEqual(demo.components(separatedBy: "Button(").count - 1, 1, "시연의 버튼은 다시 보기 하나")
    expect(demo.range(of: #"if !reduceMotion \{\s*Button\("다시 보기""#, options: .regularExpression) != nil, "동작 줄이기가 켜져 있으면 다시 보기를 그리지 않는다")
    expect(demo.contains(".task(id: \"\\(replay)-\\(reduceMotion)\")"), "보는 중에 동작 줄이기를 바꾸면 시연을 새로 시작한다")
}

// MARK: - 저장된 목록 읽기 (2026-12-30 #286, 리뷰 10)

/// `stringArray(forKey:)`는 문자열이 아닌 값이 하나만 섞여도 배열 전체를 nil로 돌려준다. 앱별 자동 변환 끄기 목록이 통째로 풀리고,
/// 설정이 빈 목록에 앱 하나를 더해 저장하면 나머지가 지워졌다. 개인 사전(#225)처럼 문자열만 고르는 `PersonalDictionary.storedStrings`로 읽는다.
func runStoredListReaderTests() {
    let imeSourcePaths = ["IMESources", "Shared"].flatMap { folder in
        ((try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(folder).path)) ?? [])
            .filter { $0.hasSuffix(".swift") }.map { "\(folder)/\($0)" }.sorted()
    }
    expect(imeSourcePaths.count >= 20, "입력기 소스를 찾음: \(imeSourcePaths.count)개")
    var strays: [String] = []
    for path in appSourcePaths + imeSourcePaths {
        guard let text = readSource(path) else { expect(false, "소스 읽기: \(path)"); continue }
        if text.contains(".stringArray(forKey:") { strays.append(path) }
    }
    expect(strays.isEmpty, "저장된 목록을 stringArray(forKey:)로 읽는 곳 없음 \(strays)")
    // 이 목록을 읽는 세 곳: 설정 화면 · 안내 연습의 꺼짐 경고 · 입력기.
    let reader = #"PersonalDictionary\.storedStrings\(in: [^,()]+, forKey: AutoConvertPolicy\.disabledAppsKey\)"#
    for (name, text) in [("설정", appSource("RevertKeySettingsSection.swift")), ("안내", appSource("OnboardingView.swift")),
                         ("입력기", readSource("IMESources/HaneulInputController.swift") ?? "")] {
        expect(text.range(of: reader, options: .regularExpression) != nil, "앱별 자동 변환 끄기 목록을 storedStrings로 읽는다: \(name)")
    }
}

// MARK: - 상태 글자 대비 (리뷰 app-ui-F-5)

/// 2026-11-13 (#227): 상태 글자(초록·주황·빨강)는 밝은·어두운 화면 모두 4.5:1 이상이어야 한다(WCAG 2 보통 글자).
/// 바탕은 실제 화면에 깔리는 색을 소스 값 그대로 옮겨 쓰고, 아래에서 소스 글로 값이 같은지 확인한다(바뀌면 여기도 고친다).
/// 설정의 묶음 표(Form) 바탕은 실측하지 못했다 — 한지보다 6% 어둡거나(밝은 화면) 흰색 10%를 덮은(어두운 화면) 여유 바탕을 더해 본다.
func runStatusContrastTests() {
    let ivory = StatusRGB(247 / 255, 242 / 255, 229 / 255)          // OnboardingRiso.ivory (한지 바탕 평균)
    let card = StatusRGB(250 / 255, 246 / 255, 236 / 255)           // 안내 카드 종이(OnboardingView.cardPaper)
    let meok = StatusRGB(0.150, 0.140, 0.128)                       // OnboardingRiso.meok (어두운 화면 종이)
    let cyan = StatusRGB(3 / 255, 150 / 255, 251 / 255)             // FeedbackTone.information
    let yellow = StatusRGB(252 / 255, 220 / 255, 12 / 255)          // FeedbackTone.advice
    let red = StatusRGB(0.85, 0.16, 0.20)                           // FeedbackTone.warning
    let light: [(String, StatusRGB)] = [
        ("한지", ivory), ("카드 종이", card), ("흰 바탕", StatusRGB(1, 1, 1)),
        ("하늘색 띠", ivory.overlaid(with: cyan, alpha: 0.10)), ("노란 띠", ivory.overlaid(with: yellow, alpha: 0.10)),
        ("경고 띠", ivory.overlaid(with: red, alpha: 0.10)), ("눌러야 하는 칸", StatusRGB(0.98, 0.91, 0.91)),
        ("여유: 한지 6% 어둡게", ivory.overlaid(with: StatusRGB(0, 0, 0), alpha: 0.06)),
    ]
    let dark: [(String, StatusRGB)] = [
        ("먹색", meok), ("하늘색 띠", meok.overlaid(with: cyan, alpha: 0.16)), ("노란 띠", meok.overlaid(with: yellow, alpha: 0.16)),
        ("경고 띠", meok.overlaid(with: red, alpha: 0.16)), ("눌러야 하는 칸", StatusRGB(0.226, 0.146, 0.139)),
        ("여유: 먹색에 흰색 10%", meok.overlaid(with: StatusRGB(1, 1, 1), alpha: 0.10)),
    ]
    for status in FeedbackStatus.allCases {
        for (isDark, backgrounds) in [(false, light), (true, dark)] {
            for (name, background) in backgrounds {
                let ratio = status.rgb(dark: isDark).contrast(with: background)
                expect(ratio >= 4.5, "상태 글자 대비 \(status) \(isDark ? "어두운" : "밝은") 화면 · \(name): \(String(format: "%.2f", ratio))")
            }
        }
    }
    // 대조군: 예전 설정이 쓰던 시스템 초록(밝은 화면 52,199,89)은 한지에서 기준에 못 미친다 — 계산이 살아 있다는 증거.
    expect(StatusRGB(52 / 255, 199 / 255, 89 / 255).contrast(with: ivory) < 3, "대조군: 시스템 초록은 한지에서 3:1 미만")
    expectEqual((StatusRGB(0, 0, 0).contrast(with: StatusRGB(1, 1, 1)) * 100).rounded(), 2100, "대조군: 검정/흰색 = 21:1")

    // 위에 옮겨 쓴 바탕 값이 소스와 같은지(소스가 바뀌면 이 검사를 고친다).
    let riso = appSource("OnboardingRiso.swift")
    let style = appSource("FeedbackStyle.swift")
    let onboarding = appSource("OnboardingView.swift")
    for (text, literal) in [(riso, "ivory = Color(red: 247 / 255, green: 242 / 255, blue: 229 / 255)"),
                            (riso, "meok = Color(red: 0.150, green: 0.140, blue: 0.128)"),
                            (riso, "cyan = Color(red: 3 / 255, green: 150 / 255, blue: 251 / 255)"),
                            (riso, "yellow = Color(red: 252 / 255, green: 220 / 255, blue: 12 / 255)"),
                            (style, "Color(red: 0.85, green: 0.16, blue: 0.20)"),
                            (style, "Color(red: 0.226, green: 0.146, blue: 0.139) : Color(red: 0.98, green: 0.91, blue: 0.91)"),
                            (style, "tint.opacity(scheme == .dark ? 0.16 : 0.10)"),
                            (onboarding, "Color(red: 250 / 255, green: 246 / 255, blue: 236 / 255)")] {
        expect(text.contains(literal), "대비 검사의 바탕 값이 소스와 같다: \(literal)")
    }

    // 앱 화면 소스에 시스템 초록·주황·빨강 글자가 다시 들어오지 않게(버튼 칠 `tint: .red`는 글자가 아니라 제외).
    var strays: [String] = []
    for path in appScanPaths {
        guard let text = readSource(path) else { expect(false, "앱 소스 읽기: \(path)"); continue }
        let file = (path as NSString).lastPathComponent
        for pattern in ["foregroundStyle(.red)", "foregroundStyle(.orange)", "foregroundStyle(.green)",
                        "foregroundStyle(Color.red)", "foregroundStyle(Color.orange)", "foregroundStyle(Color.green)",
                        "titleColor: .red"] where text.contains(pattern) {
            strays.append("\(file): \(pattern)")
        }
    }
    expect(strays.isEmpty, "시스템 초록·주황·빨강 글자 없음 \(strays)")
}

// MARK: - 설치·업데이트 탭·메뉴의 상태 판단 (2026-11-13 #227, 리뷰 app-ui-F-2·F-3·F-4·F-10)

func runInstallUpdatePresentationTests() {
    typealias S = InputMethodSectionPresentation
    let bools = [false, true]
    // 갱신 안내는 위 구획에 실제로 보이는 버튼만 가리킨다(F-3). 모든 상태 조합을 돈다.
    for known in bools { for busy in bools { for installed in bools { for disabled in bools {
        for refresh in bools { for blocked in bools where !blocked || refresh {
            let section = S.resolve(statusKnown: known, busy: busy, installed: installed, disabled: disabled,
                                    refreshNeeded: refresh, blockedBySystemInstall: blocked)
            let label = "known=\(known) busy=\(busy) installed=\(installed) disabled=\(disabled) refresh=\(refresh) blocked=\(blocked)"
            let notice = section.refreshNotice(refreshNeeded: refresh, blockedBySystemInstall: blocked)
            expectEqual(notice != nil, refresh, "갱신 안내는 낡았을 때만: \(label)")
            if let notice {
                if notice.contains("‘\(S.updateButtonTitle)’") { expect(section.showsUpdateButton, "안내가 가리킨 업데이트 버튼이 보인다: \(label)") }
                if notice.contains("‘\(S.installButtonTitle)’") { expect(section.showsInstallButton, "안내가 가리킨 설치 버튼이 보인다: \(label)") }
            }
            expect(!(section.showsInstallButton && section.showsUpdateButton), "두 버튼이 함께 보이지 않는다: \(label)")
            if section.status == .checking { expect(!section.showsInstallButton && !section.showsUpdateButton, "확인 중에는 버튼 없음: \(label)") }
        }}
    }}}}
    // 리뷰 재현: 입력 소스가 꺼진 채 사용자 폴더 입력기가 낡음 → 위에는 `입력기 설치`만 있다.
    let disabledStale = S.resolve(statusKnown: true, busy: false, installed: false, disabled: true, refreshNeeded: true, blockedBySystemInstall: false)
    expectEqual(disabledStale.status, .disabled, "꺼짐 + 낡음 = 꺼짐")
    expect(disabledStale.refreshNotice(refreshNeeded: true, blockedBySystemInstall: false)?.contains("‘입력기 설치’") == true,
           "꺼짐 + 낡음: 안내가 `입력기 설치`를 가리킨다")
    let stale = S.resolve(statusKnown: true, busy: false, installed: true, disabled: false, refreshNeeded: true, blockedBySystemInstall: false)
    expect(stale.showsUpdateButton && stale.refreshNotice(refreshNeeded: true, blockedBySystemInstall: false)?.contains("‘입력기 업데이트’") == true,
           "설치됨 + 낡음: `입력기 업데이트`")
    let system = S.resolve(statusKnown: true, busy: false, installed: true, disabled: false, refreshNeeded: true, blockedBySystemInstall: true)
    expect(!system.showsUpdateButton && system.refreshNotice(refreshNeeded: true, blockedBySystemInstall: true)?.contains("전체 제거") == true,
           "시스템 폴더 입력기: 버튼 없이 전체 제거 안내")
    expectEqual(S.resolve(statusKnown: false, busy: false, installed: false, disabled: false, refreshNeeded: false, blockedBySystemInstall: false).status,
                .checking, "읽기 전 = 확인 중")
    // 화면이 버튼 이름을 이 상수에서 가져오는지(문자열이 갈라지면 안내가 다시 없는 버튼을 가리킨다).
    let section = appSource("InputMethodSettingsSection.swift")
    expect(section.contains("Button(maru: InputMethodSectionPresentation.installButtonTitle)")
           && section.contains("Button(maru: InputMethodSectionPresentation.updateButtonTitle)"), "입력기 버튼 이름은 상수에서")
    let updateSection = appSource("UpdateSettingsSection.swift")
    expect(updateSection.contains("refreshNotice(") && !updateSection.contains("위 ‘입력기 업데이트’"), "갱신 안내 문장은 판단 함수에서")

    // 업데이트 상태 줄과 메뉴 줄(F-2). 무엇을 보일지의 판단은 `UpdateScreen`이고 scripts/run_updater_tests.sh가 시험한다(2026-12-30 #305).
    expect(updateSection.contains("private var screen: UpdateScreen { updater.screen }"), "상태 줄은 판단 함수를 쓴다")
    expect(updateSection.contains("Button(maru: MenuBarMenuItem.quitTitle) { NSApplication.shared.terminate(nil) }"), "다시 열기 실패: 종료 버튼이 있다")
    // `지금 확인`과 `새 버전 설치` 둘 다. 누를 수 있으면 막아 둔 상태에서 요청이 나간다.
    expectEqual(updateSection.components(separatedBy: ".disabled(screen.isBusy || core.isPreparingIME)").count - 1, 2, "진행 중에는 확인·설치를 막는다")
    expect(updateSection.contains("await core.updateInstaller.install()") && !updateSection.contains("installAvailableUpdate("), "설치는 종료까지 맡는 `UpdateInstaller`로만")
    expect(updateSection.contains("Link(\"직접 내려받기\", destination: page)") && updateSection.contains("if screen.showsDownloadLink, let latest"), "실패 줄에 직접 내려받기 링크(#324: 보일지는 판단 함수가 정한다)")
    expectEqual(MenuBarMenuItem.updateTitle(version: "2026.11.20"), "새 버전 2026.11.20 — 설치·업데이트…", "메뉴 줄 글자")

    // 메뉴의 입력기 줄(F-4): 미설치 줄도 눌러서 설치 칸으로 간다.
    typealias I = IMEStatusPresentation
    expectEqual(I.notInstalled.menuAction, .openInstallSettings, "미설치 줄을 누르면 설치 칸")
    expectEqual(I.disabled.menuAction, .reenable, "꺼짐 줄을 누르면 다시 켜기")
    expectEqual(I.ready.menuAction, .none, "정상 = 줄 없음")
    expectEqual(I.checking.menuAction, .none, "확인 중 = 줄 없음")
    let app = appSource("HaneulKeyboardApp.swift")
    expect(app.contains("presentation.menuAction") && app.contains("#selector(openInstallSettings)"), "메뉴가 입력기 줄 동작을 판단 함수에서 고른다")
    expect(app.contains("showsMenuNotice"), "메뉴의 새 버전 줄도 같은 판단을 쓴다")

    // `설정…`·다시 열기에서 처음 보일 메뉴(F-4·F-8).
    typealias E = SettingsEntryDecision
    expectEqual(E.preferredTab(imeStatus: .notInstalled, refreshNeeded: false, iconVisible: true), .update, "미설치면 설치·업데이트로")
    expectEqual(E.preferredTab(imeStatus: .ready, refreshNeeded: true, iconVisible: true), .update, "입력기가 낡았으면 설치·업데이트로")
    expectEqual(E.preferredTab(imeStatus: .ready, refreshNeeded: false, iconVisible: true), nil, "정상이면 마지막 메뉴")
    expectEqual(E.preferredTab(imeStatus: .disabled, refreshNeeded: false, iconVisible: true), nil, "꺼짐은 메뉴의 다시 켜기가 맡는다")
    expectEqual(E.preferredTab(imeStatus: .checking, refreshNeeded: true, iconVisible: true), nil, "확인 중에는 정하지 않는다")
    expectEqual(E.preferredTab(imeStatus: .notInstalled, refreshNeeded: false, iconVisible: false), .appManagement, "아이콘을 껐으면 앱 관리(#154)")

    // 안내 1페이지 설치 칸 문장(옮기기 전과 같은 문장).
    typealias O = OnboardingInstallPanel
    expectEqual(O.statusText(panel: .checking, blockedBySystemInstall: false, refreshNeeded: false, disabled: false), "설치 상태를 확인하고 있어요", "안내 설치 칸: 확인 중")
    expectEqual(O.statusText(panel: .ready, blockedBySystemInstall: false, refreshNeeded: false, disabled: false), "설치 완료", "안내 설치 칸: 완료")
    expect(O.statusText(panel: .actionNeeded, blockedBySystemInstall: true, refreshNeeded: true, disabled: false).contains("지우고 다시 설치"), "안내 설치 칸: 시스템 폴더")
    expect(O.statusText(panel: .actionNeeded, blockedBySystemInstall: false, refreshNeeded: true, disabled: true).contains("업데이트"), "안내 설치 칸: 낡음이 꺼짐보다 먼저")
    expect(O.statusText(panel: .actionNeeded, blockedBySystemInstall: false, refreshNeeded: false, disabled: true).contains("다시 켜"), "안내 설치 칸: 꺼짐")
    expect(O.statusText(panel: .actionNeeded, blockedBySystemInstall: false, refreshNeeded: false, disabled: false).contains("오른쪽 버튼"), "안내 설치 칸: 미설치")

    // 안내 연습의 꺼진 기능 경고와 `설정 열기`가 가는 곳.
    typealias L = OnboardingLesson
    expect(L.automatic.isDisabled(autoEnabled: false, phoneticEnabled: true, slashEnabled: true), "자동 변환 꺼짐 → 3페이지 경고")
    expect(L.reversal.isDisabled(autoEnabled: false, phoneticEnabled: true, slashEnabled: true), "자동 변환 꺼짐 → 4페이지 경고")
    expect(!L.reversal.isDisabled(autoEnabled: true, phoneticEnabled: false, slashEnabled: false), "되돌리기 연습은 자동 변환만 본다")
    expect(L.registeredWord.isDisabled(autoEnabled: true, phoneticEnabled: false, slashEnabled: true), "한글 단어 바꾸기 꺼짐 → 5페이지 경고")
    expect(!L.registeredWord.isDisabled(autoEnabled: false, phoneticEnabled: true, slashEnabled: false), "5페이지는 한글 단어 바꾸기만 본다")
    expect(L.slash.isDisabled(autoEnabled: true, phoneticEnabled: true, slashEnabled: false), "슬래시 꺼짐 → 6페이지 경고")
    expectEqual(L.reversal.settingsTab(autoEnabled: false), .automatic, "자동 변환이 꺼졌으면 자동 변환 메뉴")
    expectEqual(L.registeredWord.settingsTab(autoEnabled: false), .shortcuts, "한글 단어 바꾸기는 단축키·슬래시 메뉴")
    expectEqual(L.slash.settingsTab(autoEnabled: true), .shortcuts, "슬래시는 단축키·슬래시 메뉴")
    // 2026-12-30 (#286, 리뷰 32): `설정 열기`로 켜고 돌아오면 경고와 단축키 이름이 바로 바뀐다. 알림 자체(자기 창만)는 OnboardingPracticeTests가 본다.
    let guide = appSource("OnboardingView.swift")
    expect(guide.contains("OnboardingPageNavigation(windowBecameKey: { refreshSettings() }, "), "안내 창이 다시 키 창이 되면 설정 값을 새로 읽는다")
    if let start = guide.range(of: "private func refreshSettings() {"),
       let end = guide.range(of: "\n    }\n", range: start.upperBound..<guide.endIndex) {
        let body = String(guide[start.upperBound..<end.lowerBound])
        for value in ["shortcut = ", "phoneticEnabled = ", "slashEnabled = ", "autoEnabled = "] {
            expect(body.contains(value), "안내가 새로 읽는 설정 값: \(value)")
        }
    } else {
        expect(false, "안내의 설정 값 읽기를 찾음")
    }
}

// MARK: - 안내 문장 (2026-12-30 #287 — 사용자가 읽고 고르는 데 필요한 사실이 빠지지 않는지만 본다. 넘침은 실기 확인)

func runGuidanceTextTests() {
    // 리뷰 6: GitHub 제안은 공개 글이고, Enter만으로 넘어가지 않는다.
    let suggestion = appSource("WordSuggestionSettingsSection.swift")
    expect(suggestion.contains("적은 내용이 GitHub로 넘어가고, 올린 글은 누구나 볼 수 있어요."), "단어 제안: GitHub는 공개 글이라고 말한다")
    if let start = suggestion.range(of: "Button(maru: \"GitHub에서 등록\")"),
       let end = suggestion.range(of: ".disabled(url == nil)", range: start.upperBound..<suggestion.endIndex) {
        expect(!suggestion[start.upperBound..<end.lowerBound].contains(".keyboardShortcut(.defaultAction)"), "단어 제안: GitHub 버튼은 Enter로 눌리지 않는다")
    } else {
        expect(false, "단어 제안의 GitHub 버튼을 찾음")
    }
    // 리뷰 11: 조사가 붙은 말은 그 꼴만 막는다(`RecentReverts.Entry.blockEntry`).
    expect(appSource("PersonalDictionarySettingsSection.swift").contains("조사까지 붙은 말은 그 글자 그대로일 때만 막아요."), "변환 금지: 조사가 붙은 말의 범위를 말한다")
    // 리뷰 13: 아이콘을 끄면 앱이 떠 있지 않아 새 버전 확인도 돌지 않는다.
    expect(appSource("AppManagementSettingsTab.swift").contains("새 버전 알림은 하늘키보드를 열었을 때만 와요."), "아이콘 끄기: 새 버전 알림이 언제 오는지 말한다")
    let guide = appSource("OnboardingView.swift")
    // 리뷰 37: 작은 창에는 아래 안내 문장이 없다. 바뀐 뒤에는 위 손글씨가 성공을 말한다.
    expect(guide.contains("case .converted: return \"됐어요! 한 번 더 누르면 한글로\""), "안내 5쪽: camera로 바뀌면 됐다고 말한다")
    // 리뷰 38: 띄우지 못한 것과 이미 떠 있는 것을 나눈다.
    let installer = appSource("IMEInstaller.swift")
    if let start = installer.range(of: "static func launchIMEIfNeeded() async -> LaunchResult {"),
       let end = installer.range(of: "\n    }\n", range: start.upperBound..<installer.endIndex) {
        let body = String(installer[start.upperBound..<end.lowerBound])
        expect(body.contains(".isEmpty else { return .notNeeded }") && body.contains("guard let trusted else { return .failed }"), "입력기 띄우기: 이미 떠 있음과 실패를 나눈다")
        expectEqual(body.components(separatedBy: "return .failed").count - 1, 2, "입력기 띄우기: 신뢰 실패·열기 오류가 실패")
        expect(!body.contains("return false") && !body.contains("return true"), "입력기 띄우기: 예·아니오로 뭉개지 않는다")
    } else {
        expect(false, "입력기 띄우기 함수를 찾음")
    }
    expect(guide.contains("case .failed: if selectedHaneul { sourceError = \"입력기가 켜지지 않았어요."), "안내: 입력기를 띄우지 못하면 이유를 말한다")
}

// MARK: - 창·실행 경로 (2026-11-13 #227, 리뷰 app-ui-F-6·F-7·F-8·F-9 — 화면을 띄울 수 없어 판단과 소스 연결만 본다. 동작은 실기 확인)

func runWindowAndLaunchTests() {
    // F-6: 전체 제거 중에는 설정 창을 닫지 않고, 결과가 나오면 창을 앞에 올린다.
    typealias W = RemovalWindowDecision
    expectEqual(W.closeResponse(removingNow: true, finishedAwaitingExit: false, resultSheetShowing: false), .block, "제거 중에는 설정 창을 닫지 않는다")
    expectEqual(W.closeResponse(removingNow: false, finishedAwaitingExit: false, resultSheetShowing: false), .close, "평소에는 닫힌다")
    // 2026-11-15 (#252): 다 지운 뒤 결과 창이 떠 있으면 막고(버튼으로 끝낸다), 결과 창이 이미 없으면 앱을 끝낸다 — 예전엔 영원히 잠겼다.
    expectEqual(W.closeResponse(removingNow: false, finishedAwaitingExit: true, resultSheetShowing: true), .block, "다 지운 뒤 결과 창이 있으면 막는다")
    expectEqual(W.closeResponse(removingNow: false, finishedAwaitingExit: true, resultSheetShowing: false), .quitApp, "다 지운 뒤 결과 창이 없으면 앱을 끝낸다")
    let app = appSource("HaneulKeyboardApp.swift")
    let settings = appSource("SettingsView.swift")
    // 2026-12-30 (#330): 설정 창은 크기를 정한 뒤 가운데에 둔다. 순서가 바뀌면 작은 화면에서 창 아래쪽이 화면 밖으로 나간다.
    if let start = app.range(of: "private func showSettings(tab: SettingsTab?) {"), let end = app.range(of: "\n    }\n", range: start.upperBound..<app.endIndex),
       let size = app.range(of: "win.setContentSize(hosting.view.fittingSize)", range: start.upperBound..<end.lowerBound),
       let place = app.range(of: "else { win.center() }", range: start.upperBound..<end.lowerBound) {
        expect(size.upperBound <= place.lowerBound, "설정 창: 크기를 정한 뒤 가운데에 둔다")
    } else {
        expect(false, "설정 창: 크기를 정한 뒤 가운데에 둔다")
    }
    expect(app.contains("func windowShouldClose(") && app.contains("RemovalWindowDecision.closeResponse(") && app.contains("case .quitApp:"),
           "AppDelegate가 제거 중 설정 창 닫기를 막고, 다 지운 뒤엔 앱을 끝낸다")
    // 2026-11-15 (#252): 결과 창 버튼은 종료하지 않고 표시만 한다 — 종료는 시트가 다 닫힌 뒤(onDismiss). 같은 순간 종료는 AppKit이 거절했다(재현).
    if let sheetStart = settings.range(of: "RemovalResultSheet(outcome:"), let sheetEnd = settings.range(of: ".interactiveDismissDisabled()", range: sheetStart.upperBound..<settings.endIndex) {
        let buttons = String(settings[sheetStart.lowerBound..<sheetEnd.lowerBound])
        expect(!buttons.contains("NSApp.terminate"), "결과 창 버튼 안에서 바로 종료하지 않는다")
        // 2026-12-30 (#316, 리뷰 2): 앱이 지워졌으면 끝낸다. 설정 정리만 실패한 때도 지워진 앱이 계속 돌면 안 된다.
        expect(buttons.components(separatedBy: "exitAfterResultDismiss = uninstallResult?.closesApp == true").count - 1 == 2, "두 버튼 모두 종료 여부만 적는다")
    } else {
        expect(false, "결과 창 코드 위치를 찾음")
    }
    expect(settings.contains("onDismiss: {") && settings.contains("if exitAfterResultDismiss { NSApp.terminate(nil) }"), "시트가 닫힌 뒤 종료")
    // 2026-12-30 (#286, 리뷰 34): 제거 중에는 ⌘Q로 끝나지 않는다. 로그아웃·재시동·시스템 종료는 취소시키지 않고 제거가 끝난 뒤 이어 간다.
    expectEqual(W.quitResponse(removingNow: true, endingSession: false), .block, "제거 중에는 ⌘Q로 끝나지 않는다")
    expectEqual(W.quitResponse(removingNow: true, endingSession: true), .quitAfterRemoval, "제거 중의 로그아웃은 제거가 끝난 뒤 이어 간다")
    for endingSession in [false, true] {
        expectEqual(W.quitResponse(removingNow: false, endingSession: endingSession), .quit, "제거 중이 아니면 그대로 끝난다: 로그아웃=\(endingSession)")
    }
    if let start = app.range(of: "func applicationShouldTerminate("), let end = app.range(of: "\n    }\n", range: start.upperBound..<app.endIndex) {
        let body = String(app[start.lowerBound..<end.lowerBound])
        expect(body.contains("RemovalWindowDecision.quitResponse(removingNow: core.isRemovalInProgress, endingSession: endingSession)") && body.contains("kAEQuitReason"),
               "앱 종료 요청이 제거 중인지와 로그아웃인지를 보고 답한다")
        expect(body.contains(".terminateNow") && body.contains(".terminateCancel") && body.contains(".terminateLater") && body.contains("quitWhenRemovalEnds()"), "세 답을 모두 쓴다")
    } else {
        expect(false, "앱 종료 요청에 답하는 곳을 찾음")
    }
    expect(app.contains("NSApp.reply(toApplicationShouldTerminate: !removing)"), "미뤄 둔 종료에 반드시 답한다")
    // 다 지우고 스스로 끝나는 길과 업데이트 뒤의 종료가 막히지 않게, '제거 중'에는 그 둘이 들어 있지 않아야 한다.
    let core = appSource("AppCore.swift")
    if let start = core.range(of: "var isRemovalInProgress: Bool {"), let end = core.range(of: "}", range: start.upperBound..<core.endIndex) {
        let body = String(core[start.upperBound..<end.lowerBound])
        expect(body.contains(".removingProduct") && !body.contains("removalPendingExit") && !body.contains("updating"), "제거가 끝나고 종료를 기다리는 동안과 업데이트는 '제거 중'이 아니다")
    } else {
        expect(false, "제거 중 판단을 찾음")
    }
    // 2026-12-31 (#349): 사용자가 Finder에서 버려야 하는 앱이 남았을 때도 같다. 설정을 이미 지웠으므로 업데이트 확인을 다시 켜면 설정이 새로 생긴다.
    expect(core.contains("removalPendingExit = result.closesApp") && core.contains("if !result.closesApp { updater.resume(); await updateIMEStatus() }"),
           "앱을 끝낼 차례면 업데이트 확인을 다시 켜지 않고 종료를 기다린다")
    // 2026-12-31 (#356): 새 버전을 받아 설치하는 동안 설정에 `입력기를 관리하는 중…`이 나타나 화면이 밀렸다. 단추를 막는 판단(`isPreparingIME`)은 그대로다.
    expect(core.contains("var isManagingIME: Bool { isPreparingIME && operationGate.operation != .updating }"), "업데이트는 입력기를 관리하는 중이 아니다")
    let inputMethod = appSource("InputMethodSettingsSection.swift")
    expect(inputMethod.contains("if core.isManagingIME {\n                ProgressView(\"입력기를 관리하는 중…\")"), "진행 줄은 입력기를 다룰 때만 보인다")
    // 2026-12-30 (#335): 떠 있는 창도 앞에 올린다. 관리자 암호 창이 닫히면 macOS가 그 전에 쓰던 앱을 앞으로 가져와 결과 창이 그 뒤에 숨었다(가상 Mac 실측).
    if let start = app.range(of: "private func revealSettingsForRemovalResult() {"), let end = app.range(of: "\n    }\n", range: start.upperBound..<app.endIndex) {
        let body = String(app[start.upperBound..<end.lowerBound])
        expect(body.contains("settingsWindow?.orderFrontRegardless()") && !body.contains("isVisible"), "제거 결과가 나오면 설정 창이 떠 있어도 앞에 올린다")
        expect(!body.contains("activate"), "다른 앱에 치던 글자를 뺏지 않는다")
    } else {
        expect(false, "제거 결과를 앞에 올리는 곳을 찾음")
    }
    // 결과 창이 붙을 때 AppKit이 설정 창을 앞 앱의 창 뒤로 도로 넣는다(실측 0.03초 뒤). 붙은 다음 차례에 한 번 더 올려야 앞에 남는다.
    if let start = app.range(of: "func windowWillBeginSheet(_ notification: Notification) {"), let end = app.range(of: "\n    }\n", range: start.upperBound..<app.endIndex) {
        let body = String(app[start.upperBound..<end.lowerBound])
        expect(body.contains("=== settingsWindow") && body.contains("DispatchQueue.main.async") && body.contains("orderFrontRegardless()") && !body.contains("activate"),
               "결과 창이 붙은 뒤에도 설정 창을 앞에 둔다")
    } else {
        expect(false, "결과 창이 붙은 뒤에도 설정 창을 앞에 둔다")
    }
    if let done = settings.range(of: "uninstallResult = await core.removeFullProduct()"), let reveal = settings.range(of: "onRemovalFinished()", range: done.upperBound..<settings.endIndex) {
        expect(settings[done.upperBound..<reveal.lowerBound].allSatisfy(\.isWhitespace), "결과가 나온 바로 뒤에 올린다")
    } else {
        expect(false, "결과가 나온 바로 뒤에 올린다")
    }

    // 2026-12-30 (#286, 리뷰 35): 안내 창을 닫기 버튼·⌘W로 닫아도 입력기가 준비됐으면 끝낸 것으로 적는다.
    typealias C = OnboardingCloseDecision
    expect(C.recordsCompletion(closingOnboarding: true, imeReady: true), "입력기가 준비된 뒤 안내 창을 닫으면 완료로 적는다")
    expect(!C.recordsCompletion(closingOnboarding: true, imeReady: false), "준비가 안 됐으면 완료로 적지 않는다(오너 결정)")
    for ready in [false, true] {
        expect(!C.recordsCompletion(closingOnboarding: false, imeReady: ready), "다른 창을 닫을 때는 적지 않는다: 준비=\(ready)")
    }
    // `windowShouldClose`는 사용자가 닫을 때만 지나간다. `windowWillClose`는 앱이 끝날 때(종료·업데이트·앱이 지워짐)도 불리므로(실측) 거기서 적으면 안 된다.
    func appBody(_ signature: String) -> String {
        guard let start = app.range(of: signature), let end = app.range(of: "\n    }\n", range: start.upperBound..<app.endIndex) else {
            expect(false, "HaneulKeyboardApp에서 찾음: \(signature)"); return ""
        }
        return String(app[start.upperBound..<end.lowerBound])
    }
    let shouldClose = appBody("func windowShouldClose(_ sender: NSWindow) -> Bool {")
    expect(shouldClose.contains("if OnboardingCloseDecision.recordsCompletion(closingOnboarding: sender === onboardingWindow, imeReady: core.isIMEReady) {")
            && shouldClose.contains("UserDefaults.standard.set(true, forKey: HaneulDefaultsKey.hasCompletedOnboarding)")
            && shouldClose.contains("registerLoginItemIfNeeded()"), "안내 창을 닫을 때 준비됐으면 완료로 적고 로그인 항목을 등록한다")
    for signature in ["func windowWillClose(_ notification: Notification) {", "private func releaseClosedWindow(_ window: NSWindow) {"] {
        let body = appBody(signature)
        expect(!body.contains("hasCompletedOnboarding") && !body.contains("registerLoginItemIfNeeded"), "앱이 끝날 때도 지나는 길에서는 완료를 적지 않는다: \(signature)")
    }

    // 2026-12-31 (#356): 다른 앱의 비밀번호 칸에 커서가 있으면 macOS가 활성화를 거절한다. 사용자가 연 세 창은 활성화되지 않아도 앞에 올린다.
    let raising = appBody("private func showInFront(_ window: NSWindow) {")
    expect(raising.contains("window.makeKeyAndOrderFront(nil)") && raising.contains("window.orderFrontRegardless()"), "연 창을 활성화와 상관없이 앞에 올린다")
    for signature in ["private func showSettings(tab: SettingsTab?) {", "@objc private func openSupport() {", "@objc private func showOnboarding() {"] {
        let body = appBody(signature)
        expect(body.components(separatedBy: "showInFront(win)").count == 3 && !body.contains("makeKeyAndOrderFront"), "이미 있는 창과 새 창을 모두 앞에 올린다: \(signature)")
    }

    // F-7: ⌘,(앱 설정 명령)는 AppDelegate의 설정 창을 연다. SwiftUI Settings 장면에는 두 번째 설정 화면을 두지 않는다.
    if let body = app.range(of: "var body: some Scene"), let end = app.range(of: "final class AppDelegate") {
        let scene = String(app[body.upperBound..<end.lowerBound])
        expect(scene.contains("CommandGroup(replacing: .appSettings)") && scene.contains("openSettingsFromCommand()"),
               "⌘,가 우리 설정 창을 연다")
        expect(!scene.contains("SettingsView("), "Settings 장면에 두 번째 SettingsView 없음")
    } else {
        expect(false, "App 장면 소스 찾기")
    }

    // F-8: 직접 실행했는데 아이콘이 화면에 없으면(시스템이 숨김) 설정을 연다. 로그인 실행은 창을 띄우지 않는다.
    typealias E = SettingsEntryDecision
    for login in [false, true] { for pref in [false, true] { for icon in [E.IconPlacement.shown, .menuBarAway, .missing] {
        expectEqual(E.shouldOpenSettingsAfterLaunch(launchedAsLoginItem: login, iconPreferenceOn: pref, icon: icon),
                    !login && pref && icon == .missing, "실행 뒤 설정 창: login=\(login) pref=\(pref) icon=\(icon)")
    }}}
    // 2026-12-30 (#345, 리뷰 70): macOS 27.3.1에서 잰 값. 화면 1470×956, 메뉴 막대 높이 30.
    let screen = CGRect(x: 0, y: 0, width: 1470, height: 956), second = CGRect(x: 1470, y: 0, width: 1920, height: 1080)
    let bar = CGRect(x: 0, y: 926, width: 1470, height: 30), secondBar = CGRect(x: 1470, y: 1050, width: 1920, height: 30)
    let inBar = CGRect(x: 1176, y: 926, width: 38, height: 30)
    func placement(_ visible: Bool, _ icon: CGRect?, _ bars: [CGRect], screens: [CGRect] = [screen]) -> E.IconPlacement {
        E.iconPlacement(visible: visible, icon: icon, screens: screens, menuBars: bars)
    }
    expectEqual(placement(true, inBar, [bar]), .shown, "아이콘: 보통")
    expectEqual(placement(true, inBar, []), .shown, "아이콘: 메뉴 막대를 못 찾아도 보이면 있는 것")
    expectEqual(placement(false, inBar, []), .menuBarAway, "아이콘: 다른 앱이 전체 화면이거나 메뉴 막대 자동 가리기")
    expectEqual(placement(false, inBar, [secondBar], screens: [screen, second]), .menuBarAway, "아이콘: 옆 모니터에만 메뉴 막대가 있음")
    expectEqual(placement(false, CGRect(x: 0, y: 0, width: 38, height: 0), [bar]), .missing, "아이콘: 시스템 설정에서 끔")
    expectEqual(placement(false, CGRect(x: 0, y: 0, width: 38, height: 0), []), .missing, "아이콘: 시스템 설정에서 끄고 전체 화면")
    expectEqual(placement(false, inBar, [bar]), .missing, "아이콘: 메뉴 막대는 있는데 자리가 모자라 가려짐")
    expectEqual(placement(false, CGRect(x: 1176, y: -30, width: 38, height: 30), [bar]), .missing, "아이콘: 자리가 모자라 화면 밖으로 밀림")
    expectEqual(placement(false, nil, [bar]), .missing, "아이콘: 창을 못 찾음")
    expect(app.contains("SettingsEntryDecision.shouldOpenSettingsAfterLaunch") && app.contains("SettingsEntryDecision.iconPlacement(")
            && app.contains("CGWindowListCopyWindowInfo(.optionOnScreenOnly"), "실행 경로가 아이콘이 실제로 보이는지, 메뉴 막대가 나와 있는지 확인한다")

    // 2026-12-30 (#345, 리뷰 77): 물러나 있는 앱에는 macOS가 분산 알림을 붙잡아 두었다가 한 박자 늦게 준다.
    expectEqual(app.components(separatedBy: "suspensionBehavior: .deliverImmediately)").count - 1, 2, "입력 소스 알림 두 개를 바로 받는다")
    expect(!app.contains("DistributedNotificationCenter.default.addObserver("), "늦게 오는 등록이 남아 있지 않다")
    expect(appBody("func menuNeedsUpdate(_ menu: NSMenu) {").contains("updateButtonDescription()"), "메뉴를 열 때도 아이콘 설명을 맞춘다")
    // 2026-12-30 (#345, 리뷰 72): 버린 앱이 로그인 항목에 빈 줄로 남지 않는다. 휴지통에 있는 동안만 뺄 수 있어 끝나기 전에 한다.
    if let gone = app.range(of: "onGone: { [weak self] in"), let end = app.range(of: "NSApp.terminate(nil)", range: gone.upperBound..<app.endIndex) {
        expect(app[gone.upperBound..<end.lowerBound].contains("self?.leaveLoginItems()"), "버려져 끝나기 전에 로그인 항목에서 뺀다")
    } else { expect(false, "버려졌을 때 하는 일 찾기") }
    expect(appBody("private func leaveLoginItems() {").contains("if state == .on { UserDefaults.standard.removeObject(forKey: LoginItemDecision.autoRegisteredKey) }"),
           "켜져 있던 것만 되살렸을 때 다시 등록한다")

    // F-9: 되돌린 단어 한 줄의 두 버튼을 VoiceOver가 따로 누를 수 있게 줄을 하나로 합치지 않는다.
    let dictionary = appSource("PersonalDictionarySettingsSection.swift")
    expect(!dictionary.contains("accessibilityElement(children: .combine)"), "되돌린 단어 줄을 한 요소로 합치지 않는다")
    // 2026-12-31 (#345): 목록을 바꿔도 아래(내보내기·단어 제안)가 움직이지 않는다 — 설명은 셋을 겹쳐 가장 큰 높이를, 단추 줄은 입력 줄의 높이를 갖는다.
    expect(dictionary.contains("ForEach(ListKind.allCases, id: \\.self)") && dictionary.contains(".opacity(kind == listKind ? 1 : 0)"), "개인 사전: 설명 셋을 겹쳐 높이를 맞춘다")
    expect(dictionary.contains("addRow(text: .constant(\"\"), prompt: \"\""), "개인 사전: 되돌린 단어의 단추 줄도 입력 줄 높이다")
}

// MARK: - 두루마리 자원 (리뷰 app-ui-F-6)

func runScrollResourceTests() {
    let dir = root.appendingPathComponent("Resources/Onboarding")
    guard let scrollData = try? Data(contentsOf: dir.appendingPathComponent("OnboardingScroll.json")),
          let peopleData = try? Data(contentsOf: dir.appendingPathComponent("OnboardingPeople.json")) else {
        expect(false, "두루마리 JSON 두 개를 읽을 수 있다"); return
    }
    // 제품이 쓰는 같은 구조체로 실제 디코드한다. 키 이름이 바뀌면(haneul-art 재출력) 앱이 녹색·빈 무대로 뜨기 전에 여기서 실패한다.
    guard let scroll = try? JSONDecoder().decode(OnboardingScrollArt.Scroll.self, from: scrollData) else {
        expect(false, "OnboardingScroll.json 디코드"); return
    }
    guard let people = try? JSONDecoder().decode(OnboardingScrollArt.People.self, from: peopleData) else {
        expect(false, "OnboardingPeople.json 디코드"); return
    }
    expect(true, "두 JSON 디코드")
    expectEqual(scroll.stations.count, 7, "정거장 7개(1~7페이지)")
    expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("OnboardingScroll.jpg").path), "두루마리 그림 OnboardingScroll.jpg")

    // 참조 PNG가 모두 있어야 한다 — 제품은 없으면 조용히 nil(그림 없음)이다.
    func png(_ file: String) -> URL {
        dir.appendingPathComponent(OnboardingScrollArt.pngResourceName(file) + ".png")
    }
    var referenced: [String] = scroll.props?.map(\.file) ?? []
    if let roll = scroll.roll { referenced.append(roll.file) }
    referenced += people.sprites.values.map(\.file)
    expect(referenced.count >= 20, "참조 PNG가 충분히 있다(\(referenced.count)개)")
    for file in referenced {
        expect(FileManager.default.fileExists(atPath: png(file).path), "참조 PNG 존재: \(file)")
    }
    // 제품 코드가 만드는 자세 이름도 sprites에 있어야 한다: 사람마다 p1~p6·walkA·walkB, 공중 자세(hops)의 up·down.
    for who in people.order {
        for pose in (1...6).map({ "p\($0)" }) + ["walkA", "walkB"] {
            expect(people.sprites["\(who)_\(pose)"] != nil, "자세 있음: \(who)_\(pose)")
        }
    }
    for at in scroll.people {
        for hop in at.hops ?? [] {
            guard people.order.indices.contains(hop.who) else { expect(false, "hop.who 범위: \(hop.who)"); continue }
            let who = people.order[hop.who]
            for pose in [hop.up, hop.down] {
                expect(people.sprites["\(who)_\(pose)"] != nil, "공중 자세 있음: \(who)_\(pose)")
            }
        }
    }

    // 대조군: 필수 키(stage_pt)를 빼면 실패해야 한다 — 위 검사가 살아 있다는 증거.
    if var object = (try? JSONSerialization.jsonObject(with: scrollData)) as? [String: Any] {
        object.removeValue(forKey: "stage_pt")
        let broken = try? JSONSerialization.data(withJSONObject: object)
        expect((try? JSONDecoder().decode(OnboardingScrollArt.Scroll.self, from: broken ?? Data())) == nil,
               "대조군: stage_pt를 빼면 디코드 실패")
    } else {
        expect(false, "대조군 JSON 준비")
    }
}

/// 2026-11-14 오너(#246) · #224 결정: 메뉴바 메뉴 줄임표 빼기·아이콘, 보안 입력 안내 줄.
func runMenuBarMenuTests() {
    typealias M = MenuBarMenuItem
    for title in [M.onboardingTitle(hasCompleted: true), M.onboardingTitle(hasCompleted: false), M.settingsTitle] {
        expect(!title.contains("…") && !title.contains("..."), "메뉴 항목에 줄임표 없음: \(title)")
    }
    expectEqual(M.onboardingTitle(hasCompleted: true), "시작하기 다시 보기", "안내를 끝냈으면 다시 보기")
    expectEqual([M.onboardingSymbol, M.settingsSymbol, M.supportSymbol], ["book", "gearshape", "heart"], "아이콘 = 책·톱니·하트(오너 지정)")
    let app = appSource("HaneulKeyboardApp.swift")
    let menuStart = app.range(of: "func menuNeedsUpdate")
    let menuEnd = app.range(of: "func menuWillOpen")
    if let menuStart, let menuEnd, menuStart.upperBound < menuEnd.lowerBound {
        let menuBody = String(app[menuStart.upperBound..<menuEnd.lowerBound])
        expect(!menuBody.contains("…\", #selector"), "메뉴를 만드는 곳에 줄임표 붙인 제목이 남지 않음")
        expect(menuBody.contains("SupportView.title, #selector(openSupport), symbol: MenuBarMenuItem.supportSymbol"), "응원하기 줄에 하트")
        expect(menuBody.contains("SecureInputNotice.menuLines(secureInputOn: IsSecureEventInputEnabled())"), "메뉴를 열 때 보안 입력을 본다")
    } else {
        expect(false, "메뉴 코드 위치를 찾음")
    }
    expect(app.contains("item.image = NSImage(systemSymbolName: symbol"), "아이콘을 직접 단다")
    // 2026-12-30 (#287, 리뷰 39): 아이콘을 끄면 메뉴가 없다. 같은 문장을 설정에서도 보이고, 앱으로 돌아올 때 새로 읽는다.
    let inputSection = appSource("InputMethodSettingsSection.swift"), management = appSource("AppManagementSettingsTab.swift")
    expect(inputSection.contains("SecureInputNotice.menuLines(secureInputOn: core.secureInputOn)") && inputSection.contains("            SecureInputNoticeRow(core: core)\n"),
           "설치·업데이트에 보안 입력 안내")
    expect(management.contains("if !showsMenuBarIcon { SecureInputNoticeRow(core: core) }"), "아이콘을 껐으면 앱 관리에도 보안 입력 안내")
    let coreSource = appSource("AppCore.swift")
    if let start = coreSource.range(of: "func refreshIMEStatus() {"), let end = coreSource.range(of: "\n    }\n", range: start.upperBound..<coreSource.endIndex) {
        expect(coreSource[start.upperBound..<end.lowerBound].contains("let secure = IsSecureEventInputEnabled()"), "입력기 상태를 읽을 때 보안 입력도 읽는다")
    } else {
        expect(false, "입력기 상태 읽기를 찾음")
    }
    // 2026-11-15 (#246): macOS 27은 메뉴 이미지를 보통 숨긴다 — 27 이상에서만 항상 보이게, 26 이하는 손대지 않는다.
    expect(app.contains("if #available(macOS 27.0, *) { item.preferredImageVisibility = .visible }"), "macOS 27 이상에서 아이콘을 항상 보이게")

    let lines = SecureInputNotice.menuLines(secureInputOn: true)
    expectEqual(lines.count, 2, "보안 입력 안내 = 이유 한 줄 + 푸는 법 한 줄")
    expect(lines.first == "비밀번호 칸에 커서가 있어 한글이 나오지 않아요" && lines.last?.contains("돌아와요") == true, "안내 문구")
    expect(lines.allSatisfy { !$0.contains("…") && $0.count <= 30 }, "안내 줄은 짧게")
    expect(SecureInputNotice.menuLines(secureInputOn: false).isEmpty, "보안 입력이 꺼져 있으면 안내 없음")
    // 2026-12-30 (#284): README 한계 절의 비밀번호 칸 줄은 정상 동작이라 지웠다(2026-11-21 오너, #275).
    // 그 문장을 요구하던 검사를, 지운 줄이 되살아나지 않는지 보는 검사로 바꾼다. 절을 못 찾으면 실패로 센다(빈 글로 통과하지 않게).
    let readme = readSource("README.md") ?? ""
    for (heading, word) in [("## 요구 사항과 알려진 한계", "비밀번호"), ("## Requirements and limits", "password")] {
        let section = markdownSection(readme, heading: heading)?.lowercased()
        expect(section?.contains("두벌식") == true || section?.contains("two-set") == true, "README 한계 절을 읽음: \(heading)")
        expect(section?.contains(word) == false, "README 한계 절에 정상 동작(비밀번호 칸)을 적지 않음: \(heading)")
    }
}

@main
struct AppUITests {
    static func main() {
        runOnboardingInstallPanelTests()
        runSupportLinkTests()
        runIMEStatusTests()
        runResolvedIMEErrorTests()
        runLoginItemRegistrationTests()
        runConversionDemoReplayTests()
        runInputSourceTests()
        runDefaultsKeyTests()
        runStoredListReaderTests()
        runScrollResourceTests()
        runStatusContrastTests()
        runInstallUpdatePresentationTests()
        runWindowAndLaunchTests()
        runMenuBarMenuTests()
        runGuidanceTextTests()
        print("AppUI: \(passes) passed, \(failures) failed")
        exit(failures == 0 ? 0 : 1)
    }
}
