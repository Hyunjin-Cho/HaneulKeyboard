import Foundation

/// 앱 이동·전체 제거 흐름의 **판단 부분**만 모아둔 순수 함수·값 타입. (review-0712 P3-8)
///
/// 실제 파일 복사·삭제·admin 프롬프트·TIS 조작은 AppKit/Security/Carbon에 묶여
/// 있어서 CI에서 돌릴 수 없다. 그래서 "어디로 옮길지 / 덮어써도 되는지 /
/// 메인 앱을 지워도 되는지 / 사용자에게 뭐라고 말할지"라는 **결정**만 Foundation
/// 전용으로 떼어냈다. 이 파일은 `scripts/run_ime_tests.sh`가 그대로 컴파일해
/// 검증한다 — 예전엔 이 판단들이 컴파일만 되고 행동 테스트가 없어서, 리뷰가
/// 잡은 P2들(남의 앱 덮어쓰기·삭제 실패 후 복구 수단 상실)이 "213개 통과"
/// 상태로 숨어 있었다.

// MARK: - /Applications 이동

enum AppMoveDecision {
    /// 메인 앱 bundle identifier — 목적지가 "우리 앱"인지 판별하는 기준.
    static let mainAppBundleID = "com.hyunjincho.haneulkeyboard"

    /// /Applications에 놓일 **고정** 파일명. 실행 중인 번들의 파일명을 그대로
    /// 쓰면, 사용자가 받은 앱을 SomeApp.app으로 바꿔 실행했을 때 무관한
    /// /Applications/SomeApp.app을 덮어쓴다. (review-0712 P2-1)
    static let destinationName = "HaneulKeyboard.app"

    static func destinationURL(applicationsDir: String = "/Applications") -> URL {
        URL(fileURLWithPath: applicationsDir, isDirectory: true)
            .appendingPathComponent(destinationName)
    }

    /// 설치 위치로 보는 응용 프로그램 폴더(모든 계정의 것과 내 홈 폴더의 것). 전체 제거(`Uninstaller`)와 자기 정리(`OrphanDecision.scanRoots`)가 보는 곳과 같다.
    static let applicationsDirs = ["/Applications", FileManager.default.homeDirectoryForCurrentUser.path + "/Applications"]

    /// 이미 응용 프로그램 폴더 안에서 실행 중인가 — 그러면 옮길 필요가 없다.
    /// 2026-12-30 (#286, 리뷰 20): 예전엔 `/Applications`만 봐서, 제거와 자기 정리는 설치본으로 치는 `~/Applications`의 앱에 켤 때마다 옮기겠냐고 물었다.
    /// 관리자 권한이 없는 계정은 옮기기가 늘 실패해 매번 창 두 개를 지나야 켜졌고, 로그인할 때 열기도 되지 않았다.
    static func isAlreadyInPlace(bundlePath: String) -> Bool {
        applicationsDirs.contains { bundlePath.hasPrefix($0 + "/") }
    }

    /// 앱 안 업데이트가 새 버전을 놓는 자리.
    enum UpdatePlace {
        /// `/Applications/HaneulKeyboard.app`. 관리자 암호로 바꾸는 길은 여기서만 쓴다.
        case standard
        /// 응용 프로그램 폴더 안의 다른 자리(홈 폴더의 것, 하위 폴더, 이름을 바꾼 앱). 지금 있는 그 자리에서 바꾼다.
        case inPlace
        /// 그 밖(다운로드 폴더, 디스크 이미지, macOS가 임시 자리에서 켠 사본). 바꾸지 않는다.
        case outside
    }

    /// 2026-12-30 (#316, 오너 결정): 예전엔 정해진 자리의 앱만 바꿨다. 관리자 암호를 모르는 계정은 `~/Applications`에 둘 수밖에 없는데, 켤 때는 제자리로 치면서 업데이트만 되지 않았다.
    /// - throughLink: 경로에 링크가 있는가. macOS는 링크를 풀어서 앱을 여니(같은 날 실측) 남아 있으면 터미널에서 바로 켠 것이다. 링크는 새 앱으로 바꿀 수 없다.
    static func updatePlace(bundlePath: String, throughLink: Bool) -> UpdatePlace {
        if bundlePath == destinationURL().path { return .standard }
        return isAlreadyInPlace(bundlePath: bundlePath) && !throughLink ? .inPlace : .outside
    }

    /// 목적지에 이미 있는 번들을 덮어써도 되는가.
    /// bundle ID가 우리 것이고 **서명 Team까지 같을 때만** true.
    /// 하나라도 어긋나면 남의 앱으로 보고 건드리지 않는다.
    static func canReplaceDestination(
        destinationBundleID: String?,
        isSameTeamSigned: Bool
    ) -> Bool {
        destinationBundleID == mainAppBundleID && isSameTeamSigned
    }
}

/// 앱이 업데이트된 뒤처럼 설치된 입력기가 앱에 든 입력기보다 낡았는지. 업데이트를 누가 했는지는 보지 않고 빌드 번호만 본다.
/// 2026-12-30 (#305): 업데이트 코드를 OnePercent로 바꾸며 `UpdateDecision.shouldRefreshIME`에서 옮겼다. 판단은 그대로다.
enum IMERefreshDecision {
    /// 설치본 빌드번호 < 임베드 빌드번호일 때만 갈아야 한다. 하나라도 못 읽으면 false(시작 시 복사 금지 원칙 H-01 유지).
    static func shouldRefresh(installedBuild: Int?, bundledBuild: Int?) -> Bool {
        guard let installedBuild, let bundledBuild else { return false }
        return installedBuild < bundledBuild
    }
}

// MARK: - 입력 소스 켜기 (2026-12-30 #330)

/// 하늘키보드를 입력 소스로 고를 수 있는가. 아니면 무엇이 꺼져 있는가.
/// macOS는 입력기와 그 안의 입력 모드를 따로 켜고, 둘 다 켜져야 고를 수 있다(SDK `TextInputSources.h`).
/// 한 번도 켜지 않은 입력기도, 시스템 설정에서 뺀 입력기도 모드에는 켜짐 표시가 남는다(macOS 27.3.1 실측).
/// 예전엔 모드만 봐서, 처음 설치한 Mac에서 켜 달라고 한 번도 하지 않은 채 `설치 완료`라고 했다.
enum InputSourceActivation: Equatable {
    /// macOS의 입력 소스 목록에 없다.
    case notRegistered
    case inputMethodOff
    case modeOff
    case ready

    struct Source {
        var id: String?
        var enabled: Bool?
    }

    enum Target { case inputMethod, mode }

    /// - sources: 우리 번들의 입력 소스. 등록이 겹쳐 같은 줄이 여러 번 올 수 있다.
    static func resolve(_ sources: [Source], inputMethodID: String, modeID: String) -> Self {
        guard !sources.isEmpty else { return .notRegistered }
        let inputMethods = sources.filter { $0.id == inputMethodID }
        // 입력기 줄이 아예 없으면 모드의 표시로 판단한다.
        if !inputMethods.isEmpty, !inputMethods.contains(where: { $0.enabled == true }) { return .inputMethodOff }
        return sources.contains { $0.id == modeID && $0.enabled == true } ? .ready : .modeOff
    }

    /// 켜 달라고 할 것. 한 번에 하나다. 이미 켜진 것은 다시 켜지 않는다 — 입력 소스 목록에 같은 줄이 쌓였다(2026-06-06, 597줄).
    /// 입력기와 모드를 이어서 부르면 macOS는 창을 하나만 띄우고, 어느 쪽을 물을지는 그때그때 다르다(27.3.1 실측).
    /// 모드를 묻는 창(`하늘키보드 (두벌식)`)에서는 허용을 눌러도 꺼진 입력기가 그대로다. 입력기를 묻는 창에서 허용하면 모드까지 켜진다.
    /// - requestedByUser: 사용자가 설치나 ‘다시 켜기’를 눌렀는가. macOS는 부를 때마다 창을 띄워 묻는다.
    ///   앱을 켤 때도 부르면, 시스템 설정에서 일부러 뺀 사람에게 로그인할 때마다 그 창이 뜬다. 모드만 꺼진 때는 예전처럼 앱을 켤 때도 켠다.
    func target(requestedByUser: Bool) -> Target? {
        switch self {
        case .inputMethodOff: requestedByUser ? .inputMethod : nil
        case .modeOff: .mode
        case .notRegistered, .ready: nil
        }
    }
}

/// 켜 달라고 한 뒤 언제까지 기다릴지. macOS는 시스템 설정을 열어 사용자에게 묻고, 답은 알려 주지 않는다. 그래서 상태를 되풀이해 읽는다.
struct InputSourceEnableWait {
    static let interval: Duration = .milliseconds(250)
    /// 시스템 설정이 이만큼(10초) 지나도 앞에 나오지 않으면 묻는 창이 뜨지 않은 것으로 본다.
    static let openLimit = 40
    /// 시스템 설정이 앞에 있는 동안 답을 기다리는 시간(3분).
    static let answerLimit = 720
    /// 다른 앱으로 옮겨 간 뒤 더 보는 시간(1.5초). 허용하자마자 옮겨 가면 표시가 조금 늦게 바뀔 수 있다.
    static let leaveLimit = 6
    /// 이미 허용한 입력기라 목록만 다시 만들었을 때 켜짐이 보일 때까지 보는 시간(3초).
    static let rebuildLimit = 12
    /// 앱을 켤 때는 물어볼 사람을 기다리지 않는다. 표시가 늦게 바뀌는 것만 본다(0.5초).
    static let launchLimit = 2

    private let requestedByUser: Bool
    private var ticks = 0
    private var opened = false
    private var ticksAway = 0

    init(requestedByUser: Bool) { self.requestedByUser = requestedByUser }

    /// 상태를 읽을 때마다 부른다. `interval`만큼 쉬고 다시 볼 것이면 true.
    mutating func continues(_ activation: InputSourceActivation, settingsInFront: Bool) -> Bool {
        if activation == .ready { return false }
        ticks += 1
        guard requestedByUser else { return ticks <= Self.launchLimit }
        if settingsInFront { opened = true; ticksAway = 0 } else { ticksAway += 1 }
        guard opened else { return ticks <= Self.openLimit }
        return ticks <= Self.answerLimit && ticksAway <= Self.leaveLimit
    }
}

/// 2026-11-13 (#226, 리뷰 install-update-F-7): 앱 이동 뒤 설치본을 여는 방법. 예전엔 두 갈래('옮기고 다시 열기'·'기존 최신 버전 열기') 모두
/// 무조건 새 인스턴스로 설치본을 열고 자기만 끝냈다. 응용 프로그램 폴더의 하늘키보드가 이미 실행 중이면(로그인 항목이라 보통 그렇다)
/// 메뉴바 아이콘이 둘이 되고, 교체한 경우 한쪽은 옛 코드로 계속 돌며, 그 상태에서 전체 제거가 '다른 하늘키보드 앱을 종료해 주세요'로 막혔다.
/// 설치 위치에서 실행 중인 다른 인스턴스(자기 제외, 끝나지 않은 것)만 센다. 다른 위치의 사본은 우리가 끄지 않는다.
enum AppHandoffDecision {
    struct Instance: Equatable {
        let pid: pid_t
        let bundlePath: String?
        let terminated: Bool
    }

    enum Action: Equatable {
        /// 설치 위치에서 실행 중인 인스턴스가 없다 — 새 인스턴스로 연다.
        case openNew
        /// 기존 최신 버전이 이미 실행 중이다 — 새로 띄우지 않고 그것을 앞으로 가져온다.
        case activate(pid_t)
        /// 방금 교체한 설치본이 옛 코드로 실행 중이다 — 정상 종료를 요청하고 끝난 것을 확인한 뒤 연다.
        case quitThenOpen([pid_t])
    }

    static func action(replacedInstalledCopy: Bool, others: [Instance], destinationPath: String, selfPID: pid_t) -> Action {
        let destination = URL(fileURLWithPath: destinationPath).standardizedFileURL.path
        let running = others.filter { instance in
            guard instance.pid != selfPID, !instance.terminated, let path = instance.bundlePath else { return false }
            return URL(fileURLWithPath: path).standardizedFileURL.path == destination
        }.map(\.pid)
        guard let first = running.first else { return .openNew }
        return replacedInstalledCopy ? .quitThenOpen(running) : .activate(first)
    }

    /// 끝날 때까지 `step`씩 기다린다. `timeout` 안에 끝나지 않으면 false — 그때는 새로 띄우지 않는다(두 인스턴스가 되지 않게).
    static func waitUntilTerminated(timeout: TimeInterval, step: TimeInterval = 0.1,
                                    isTerminated: () -> Bool, pause: (TimeInterval) -> Void) -> Bool {
        var waited: TimeInterval = 0
        while !isTerminated() {
            if waited >= timeout { return false }
            pause(step)
            waited += step
        }
        return true
    }
}

// MARK: - 앱 시작 순서

/// 옮기기 판단의 결과. `AppMover`가 돌려준다.
enum AppMoveOutcome: Equatable, CaseIterable, Sendable {
    /// 이미 응용 프로그램 폴더 안이다.
    case alreadyInPlace
    /// 옮기기를 거절해 이 인스턴스가 끝난다.
    case declined
    /// 옮긴 앱을 새 인스턴스로 여는 중이라 이 인스턴스는 끝난다.
    case relaunchingMovedCopy
    /// 기존 최신본을 여는 중이라 이 인스턴스는 끝난다.
    case openingExistingCopy
    /// 같은 이름의 다른 앱이 있어 옮기지 못했다. 이 인스턴스가 계속 돈다.
    case blockedByOtherApp
    /// 옮기지 못했다. 이 인스턴스가 계속 돈다.
    case moveFailed
}

/// 2026-11-07 (#176, 리뷰 install-update-F-9·B-P3-3): 앱 시작 때의 순서. `AppDelegate`는 시험 빌드에 못 넣어 여기로 뺐다.
/// 옮기기 창이 떠 있는 동안이나 곧 끝나는 인스턴스가 설치된 입력기를 교체하지 않게, 입력기 갱신·활성화는 옮기기 판단 뒤에
/// 계속 도는 인스턴스에서만 한다. 옮긴 앱 열기가 나중에 실패하면 인스턴스가 남지만 "직접 실행해 주세요"라고 안내하므로 갱신하지 않는다.
enum AppLaunchSequence {
    static func shouldActivateIME(after outcome: AppMoveOutcome) -> Bool {
        switch outcome {
        case .alreadyInPlace, .blockedByOtherApp, .moveFailed: return true
        case .declined, .relaunchingMovedCopy, .openingExistingCopy: return false
        }
    }

    /// 옮기기 결과를 돌려준다 — 시작의 나머지를 할지는 `AppLaunchCompletion`이 이 값으로 정한다.
    @MainActor
    static func run(moveApp: () -> AppMoveOutcome, recordAppPath: () -> Void, activateIME: () -> Void) -> AppMoveOutcome {
        let outcome = moveApp()
        recordAppPath()
        if shouldActivateIME(after: outcome) { activateIME() }
        return outcome
    }
}

/// 2026-12-30 (#286, 리뷰 36): 시작의 나머지(메뉴바 아이콘·창·'업데이트했어요' 기록·자동 확인)를 **남는 인스턴스에서 한 번만** 한다.
/// 옮긴 앱을 여는 일은 비동기라 곧 끝날 인스턴스도 `applicationDidFinishLaunching`을 지난다. 예전엔 거기서 아이콘과 창을 띄우고 이번 버전을 먼저 적어 버려,
/// 새 인스턴스가 '업데이트했어요' 줄(#273)을 보이지 못했다. 설치본을 열지 못하면 이 인스턴스가 남으므로 건너뛴 나머지를 그때 한다.
/// 여는 데 실패한 소식이 `applicationDidFinishLaunching`보다 먼저 올 수 있어(작은 AppKit 앱으로 확인) 순서에 기대지 않는다.
struct AppLaunchCompletion {
    enum Event: Equatable {
        /// 옮기기 판단이 끝났다(`AppLaunchSequence.run`의 결과).
        case moveDecided(AppMoveOutcome)
        /// `applicationDidFinishLaunching`에 왔다.
        case didFinishLaunching
        /// 설치본을 열지 못해 이 인스턴스가 남는다(`AppMover`의 L-03).
        case handOffFailed
    }

    private var ready = false, stays = false, done = false

    /// 이 일이 일어난 지금 나머지를 해야 하면 true다. true는 한 번만 나온다.
    mutating func note(_ event: Event) -> Bool {
        switch event {
        case .moveDecided(let outcome): if AppLaunchSequence.shouldActivateIME(after: outcome) { stays = true }   // 입력기 갱신과 같은 기준 = 계속 도는 인스턴스
        case .didFinishLaunching: ready = true
        case .handOffFailed: stays = true
        }
        guard ready, stays, !done else { return false }
        done = true
        return true
    }
}

// MARK: - 번들 정보

/// 2026-11-07 (#176, 리뷰 install-update-F-1): 번들의 Info.plist를 직접 읽는다. `Bundle(url:)`은 경로별로 프로세스 수명 동안
/// 캐시되어 교체·삭제 뒤에도 옛 값을 돌려준다. 그래서 입력기 자동 갱신이 성공해도 "입력기 갱신 필요"가 앱이 끝날 때까지 남았다.
enum BundleInfoFile {
    /// CFBundleVersion(단조증가 정수). 문자열 비교는 "10" < "9" 오류가 나므로 정수로 파싱한다. 못 읽으면 nil.
    static func buildNumber(at bundleURL: URL) -> Int? {
        let plist = bundleURL.appendingPathComponent("Contents/Info.plist")
        return (NSDictionary(contentsOf: plist)?["CFBundleVersion"] as? String).flatMap { Int($0) }
    }
}

// MARK: - 전체 제거

/// 전체 제거 결과. 필수 단계가 모두 확인돼야 종료한다.
struct UninstallOutcome {
    let report: RemovalReport
    var killedProcess: Bool { report.succeeded("process") }
    var removedIMEBundle: Bool { report.succeeded("ime") }
    var removedMainApp: Bool { report.succeeded("main") }
    var keptMainAppForRetry: Bool { !removedMainApp }
    var unregisteredLS: Bool { report.succeeded("registration") }
    var clearedUserDefaults: Bool { report.succeeded("settings") }
    var stillEnabledInPicker: Bool {
        report.steps.contains { if case .needsUserAction = $0.state { return $0.id == "input" || $0.id == "sources" }; return false }
    }
    var fullyRemoved: Bool { report.mode == .wholeProduct && report.complete && removedMainApp }

    /// 2026-11-09 오너(#216, 4차): 결과 창이 단계 기록(`제거 준비: 보존 — …`)을 그대로 보여 "도대체 무슨 말이야?"였다.
    /// 무슨 일이 있었는지 제목 한 줄과 할 일 한두 문장으로 먼저 말하고, 단계 기록은 `자세히`(`details`)에만 둔다.
    var headline: String {
        if fullyRemoved { return "하늘키보드를 모두 지웠어요" }
        if blockedReason != nil { return "지금은 지울 수 없어요" }
        return "다 지우지 못했어요"
    }
    var message: String {
        if fullyRemoved { return (userActions + ["확인을 누르면 앱을 닫아요."]).joined(separator: "\n") }
        if let blockedReason { return blockedReason }
        // 2026-12-30 (#316, 리뷰 2): 암호가 필요해 앱을 먼저 지웠는데 그 뒤 설정 정리가 실패했다. 다시 시도할 앱이 없으므로 할 일을 적지 않는다(이유는 `자세히`에 있다).
        if removedMainApp { return progress + "\n확인을 누르면 앱을 닫아요." }
        let next = userActions.isEmpty ? ["이 앱에서 다시 시도해 주세요."] : userActions
        return ([progress] + (closesApp ? ["확인을 누르면 앱을 닫아요."] : []) + next).joined(separator: "\n")
    }
    /// 결과 창의 버튼을 누르면 앱을 끝내는가. 2026-12-31 (#345): 앱이 남아도 사용자가 Finder에서 버려야 하면 끝낸다 —
    /// 켜져 있는 앱은 Finder가 휴지통에 넣지 않는다(macOS 27.3.1 실측: `항목이 열려 있기 때문에 휴지통으로 이동할 수 없습니다`).
    var closesApp: Bool {
        removedMainApp || report.steps.contains { $0.id == "main" && $0.state == .appNeedsFinder }
    }
    /// 지운 것과 남긴 것. 2026-12-30 (#287, 리뷰 17): 단계별 결과로 고른다. 예전엔 설정 단계가 성공했는지만 봐서, 입력기를 지운 뒤에 멈추거나
    /// 개인 사전을 지우다 멈춰도 "앱과 개인 사전은 그대로 남겨 뒀어요"라고 했다.
    private var progress: String {
        let inputMethods = report.steps.filter { $0.id == "ime" }.map(\.state)
        let removedInputMethod = inputMethods.contains(.removed)
        // 설정 정리를 시작하지 않았으면 `RemovalSequence`가 필수가 아닌 단계로 적는다.
        if let settings = report.steps.first(where: { $0.id == "settings" && $0.required })?.state {
            if settings.reachedGoal {
                return (removedInputMethod ? "입력기와 개인 사전·설정은" : "개인 사전·설정은") + " 지웠지만 앱은 남겨 뒀어요."
            }
            return (removedInputMethod ? "입력기는 지웠지만 개인 사전·설정은" : "개인 사전·설정을") + " 다 지우지 못했어요." + (removedMainApp ? "" : " 앱은 남겨 뒀어요.")
        }
        guard removedInputMethod else { return "앱과 개인 사전은 그대로 남겨 뒀어요." }
        return inputMethods.allSatisfy(\.reachedGoal) ? "입력기는 지웠지만 앱과 개인 사전은 남겨 뒀어요."
            : "입력기를 다 지우지 못했어요. 앱과 개인 사전은 그대로 남겨 뒀어요."
    }
    /// 단계 기록. 다 지웠거나 시작 전에 막혔으면 더 볼 것이 없어 nil이다.
    var details: String? { fullyRemoved || blockedReason != nil ? nil : report.statusText }

    /// `RemovalReport.blocked` — 다른 작업 중이거나 앱을 옮겨서 시작하지 않았다(아무것도 지우지 않았다).
    private var blockedReason: String? {
        guard report.steps.count == 1, let step = report.steps.first, step.id == "prepare",
              case .preserved(let reason) = step.state else { return nil }
        return Self.sentence(reason)
    }
    /// 사용자가 직접 해야 하는 일(입력 소스 전환·제거, 다른 앱 종료, 다른 계정 로그아웃).
    private var userActions: [String] {
        report.steps.compactMap { step in
            if case .needsUserAction(let reason) = step.state { return Self.sentence(reason) }
            return nil
        }
    }
    private static func sentence(_ text: String) -> String {
        text.hasSuffix(".") || text.hasSuffix("?") || text.hasSuffix("!") ? text : text + "."
    }
}

/// 2026-11-06 (#160): 로그인할 때 열기 자동 등록의 판단. 오너 결정 = 기본 켜짐, 원하지 않으면 사용자가 끈다.
/// 자동 등록은 안내를 끝낸 뒤 **한 번만** 한다. 그래야 사용자가 끈 것을 되돌리지 않는다.
/// 실행할 때마다 등록을 부르면 macOS 알림이 매번 뜬다는 보고가 있다(sindresorhus/LaunchAtLogin #100).
/// 응용 프로그램 폴더 밖의 사본(개발 빌드, 받은 그대로의 앱)은 등록하지 않는다.
/// 2026-11-08 오너(#201): 설정의 `로그인할 때 열기` 토글을 없애고 `메뉴바에 아이콘 보기` 하나로 합쳤다.
/// 켜면 아이콘과 로그인 항목을 함께 켜고, 끄면 함께 끈다. 그래서 아이콘을 꺼 둔 채로는 자동 등록하지 않는다.
enum LoginItemDecision {
    static let autoRegisteredKey = "haneul.loginItemAutoRegistered"

    static func shouldAutoRegister(onboardingDone: Bool, iconVisible: Bool, alreadyTried: Bool, bundlePath: String) -> Bool {
        onboardingDone && iconVisible && !alreadyTried && AppMoveDecision.isAlreadyInPlace(bundlePath: bundlePath)
    }

    /// 2026-12-30 (#286, 리뷰 40): 켜 보고, 시도했다고 적어도 되는지(다시 하지 않아도 되는지) 돌려준다.
    /// 오류가 났고 등록되지도 않았을 때만 적지 않는다 — 다음에 앱을 열 때 다시 해 본다. 등록된 적이 없으므로 사용자가 끈 것을 되돌리는 일이 아니다.
    /// 오류가 나도 이미 등록됐거나 시스템 설정에서 사용자가 허용할 차례(`.requiresApproval`)면 앱이 더 할 일이 없으므로 적는다.
    static func registrationSettled(register: () throws -> Void, isRegistered: () -> Bool) -> Bool {
        do {
            try register()
            return true
        } catch {
            return isRegistered()
        }
    }
}

/// 2026-11-06 (#157): 실행 중인 메인 앱을 휴지통에 넣었을 때 스스로 끝낼지의 판단.
/// 다른 폴더로 옮긴 것은 버린 것이 아니므로 그대로 둔다.
enum AppBundleWatchDecision {
    /// - currentPath: 번들이 지금 있는 곳. 번들이 지워졌으면 nil.
    /// - originalPathExists: 실행할 때의 경로에 무언가 있는가. nil과 함께 true면 새 번들로 교체된 것이다.
    /// - busy: 업데이트 교체 또는 전체 제거 중. 그 작업이 앱 종료까지 맡으므로 끼어들지 않는다.
    static func shouldQuit(currentPath: String?, originalPathExists: Bool, busy: Bool) -> Bool {
        if busy { return false }
        if let currentPath { return OrphanDecision.isInTrash(currentPath) }
        return !originalPathExists
    }
}

/// 2026-11-06 (#154): 메뉴바 아이콘 켜고 끄기의 판단. 기본은 켜짐이다.
/// 아이콘을 끈 동안에도 사용자가 앱을 직접 열면 반드시 창이 보여야 한다(아니면 눌러도 아무 일도 안 일어난 것처럼 보인다).
/// 로그인 항목으로 뜰 때는 사용자가 연 것이 아니므로 창을 띄우지 않는다.
enum MenuBarIconDecision {
    static let defaultsKey = "haneul.showsMenuBarIcon"

    /// `updateDone` = 설정의 「설치·업데이트」를 열어 업데이트 완료 줄을 보인다(2026-11-18 #273).
    /// `installIME` = 입력기가 없어 같은 곳의 설치 버튼을 보인다(2026-12-30 #286).
    enum LaunchWindow: Equatable { case onboarding, settings, updateDone, installIME, none }

    /// 저장값이 없으면(처음 실행, 전체 제거 뒤) 켜짐이다.
    static func isVisible(storedValue: Any?) -> Bool { storedValue as? Bool ?? true }

    /// 2026-11-18 (#273): 업데이트 직후의 첫 실행이면 아이콘을 켜 뒀어도 설정을 다시 연다. 오너 실기기에서 「새 버전 설치」를 누르자
    /// 설정 창이 사라진 채 아무 말이 없어 이상했다. 로그인 실행은 사용자가 연 것이 아니라 종전대로 창을 띄우지 않는다(완료 줄은 설정을 열면 보인다).
    static func launchWindow(onboardingDone: Bool, iconVisible: Bool, launchedAsLoginItem: Bool, justUpdated: Bool = false, imeMissing: Bool = false) -> LaunchWindow {
        if !onboardingDone { return .onboarding }
        if launchedAsLoginItem { return .none }
        if justUpdated { return .updateDone }
        if !iconVisible { return .settings }
        // 2026-12-30 (#286, 리뷰 16): 앱을 버리면 입력기는 스스로 지워지고 설정은 남는다(#32). 그 뒤 같은 버전을 다시 설치하면 안내도 업데이트 완료도 아니라
        // 입력기가 없는데 아무 창도 없었다. 직접 실행했으면 설치 버튼이 있는 곳을 연다. 아이콘을 꺼 뒀으면 위에서 종전대로 앱 관리가 열린다(#154).
        return imeMissing ? .installIME : .none
    }
}
