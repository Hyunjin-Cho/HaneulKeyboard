import Foundation

/// 2026-10-11 B안: 실행 결과와 확인된 목표 상태를 구분한다. OS 실행은 별도 어댑터다.
enum RemovalState: Equatable, Sendable {
    case verified, removed, alreadyAbsent
    case preserved(String), cancelled(String), failed(String), unknown(String), needsUserAction(String)

    var reachedGoal: Bool {
        switch self { case .verified, .removed, .alreadyAbsent: return true; default: return false }
    }
    /// 이유 문장만. `실패 — ` 같은 상태 이름이 필요 없는 화면 문구가 쓴다.
    var reason: String? {
        switch self {
        case .verified, .removed, .alreadyAbsent: return nil
        case .preserved(let reason), .cancelled(let reason), .failed(let reason), .unknown(let reason), .needsUserAction(let reason): return reason
        }
    }
    var text: String {
        switch self {
        case .verified: return "확인됨"
        case .removed: return "제거됨"
        case .alreadyAbsent: return "이미 없음"
        case .preserved(let reason): return "보존 — \(reason)"
        case .cancelled(let reason): return "취소 — \(reason)"
        case .failed(let reason): return "실패 — \(reason)"
        case .unknown(let reason): return "확인 불가 — \(reason)"
        case .needsUserAction(let reason): return "사용자 조치 필요 — \(reason)"
        }
    }
}

extension RemovalState {
    /// 2026-12-31 (#345): 앱 안에 주인이 섞여 있으면 관리자 권한으로도 지우지 않는다. 다시 시도해도 같은 곳에서 멈추므로 사용자가 버려야 한다.
    static let appNeedsFinder = RemovalState.needsUserAction("Finder에서 앱을 휴지통으로 옮겨 주세요")
}

struct RemovalStep: Equatable, Sendable {
    let id: String
    let title: String
    let state: RemovalState
    var target: String? = nil
    var required = true
}

struct RemovalReport: Equatable, Sendable {
    enum Mode: String, Sendable { case inputMethod, wholeProduct, orphan, commandLine }
    let mode: Mode
    var steps: [RemovalStep]
    var complete: Bool { steps.contains(where: \.required) && steps.allSatisfy { !$0.required || $0.state.reachedGoal } }
    func succeeded(_ id: String) -> Bool {
        let matches = steps.filter { $0.id == id }
        return !matches.isEmpty && matches.allSatisfy { $0.state.reachedGoal }
    }
    var statusText: String {
        steps.map { "\($0.title): \($0.state.text)" + ($0.target.map { "\n  \($0)" } ?? "") }.joined(separator: "\n")
    }
    static func blocked(mode: Mode, reason: String) -> Self {
        Self(mode: mode, steps: [RemovalStep(id: "prepare", title: "제거 준비", state: .preserved(reason))])
    }
}

/// 네 진입점이 같은 C1 관문을 사용한다. Finder 자동 정리는 설정을 지우지 않는다.
enum RemovalPolicy {
    static func canClearSettings(mode: RemovalReport.Mode, inputMethods: [RemovalState], processes: RemovalState) -> Bool {
        (mode == .wholeProduct || mode == .commandLine) && !inputMethods.isEmpty && inputMethods.allSatisfy(\.reachedGoal) && processes.reachedGoal
    }
    static func canRemoveMainApp(critical: [RemovalState]) -> Bool {
        !critical.isEmpty && critical.allSatisfy(\.reachedGoal)
    }
}

/// 실제 제품 흐름. 실패 주입도 이 함수를 실행하며 개인 데이터/OS 작업만 대체한다.
enum RemovalSequence {
    struct Operations {
        let prepare: () -> RemovalState
        /// 우리 입력기가 선택돼 있으면 다른 자판으로 바꾼다. 아직 끄지 않는다(#335).
        let secureInput: () -> RemovalState
        let stopProcesses: () -> RemovalState
        let removeInputMethods: () -> [RemovalStep]
        let verifyInputMethods: () -> [RemovalStep]
        let unregister: () -> RemovalState
        /// 남은 입력 소스를 끄고 꺼졌는지 본다. 2026-12-30 (#335): 입력기 파일이 없어진 것을 확인한 뒤에만 부른다 —
        /// 앱이 끈 것은 앱이 되돌릴 수 없어서, 먼저 끄고 멈추면 입력 메뉴에서 하늘키보드가 사라진 채로 남았다.
        let observeInputSources: () -> RemovalState
        let clearSettings: () -> RemovalState
        let removeMainApps: () -> RemovalState
        /// 2026-11-07 (#176): 다른 계정이 시스템 입력기를 쓰는 중일 때의 안내. 제거를 막지 않는다.
        var otherAccountNotice: () -> RemovalState? = { nil }
        /// 2026-11-13 (#226, 리뷰 install-update-F-4): 로그인할 때 열기 해제. 메인 앱을 실제로 지우기 바로 앞에서만 부른다(CLI는 기본값 — 아무것도 안 함).
        /// 2026-12-30 (#316): 앱 파일이 없어진 뒤에는 macOS가 받아 주지 않는다(가상 Mac 실측: `Invalid argument`, 시스템 설정에 빈 아이콘으로 남는다). 반드시 먼저 푼다.
        var releaseLoginItem: () -> Void = {}
        /// 2026-12-30 (#316): 암호 창을 취소하거나 실패해 앱이 남았으면 방금 푼 로그인 항목을 되돌린다. 사용자가 Finder에서 버려야 하는 앱이면 되돌리지 않는다(2026-12-31 #349).
        var restoreLoginItem: () -> Void = {}
        /// 2026-12-30 (#316, 리뷰 2): 메인 앱을 지우려면 관리자 암호가 필요한가. 보기만 하고 아무것도 지우지 않는다. 전체 제거에서만 묻는다(CLI는 앱을 지우지 않는다).
        var mainAppNeedsPassword: () -> Bool = { false }
        /// 2026-12-30 (#316, 리뷰 2): 개인 사전·설정을 정리할 수 있는지 읽기만 해 본다. 암호 창보다 먼저 본다 — 앱이 먼저 없어지면 다시 시도할 곳이 없다.
        var inspectSettings: () -> RemovalState = { .verified }
    }
    static func run(mode: RemovalReport.Mode, operations op: Operations) -> RemovalReport {
        var report = RemovalReport(mode: mode, steps: [])
        func add(_ id: String, _ title: String, _ state: RemovalState, required: Bool = true) {
            report.steps.append(RemovalStep(id: id, title: title, state: state, required: required))
        }
        func keepDataAndApp(_ reason: String) {
            add("settings", "개인 사전·설정", .preserved(reason), required: false)
            add("main", "메인 앱", .preserved("이 앱에서 다시 시도할 수 있어요"), required: false)
        }
        let preparation = op.prepare(); add("prepare", "제거 대상 확인", preparation)
        guard preparation.reachedGoal else { keepDataAndApp("안전한 제거를 확인하지 못했어요"); return report }
        let input = op.secureInput(); add("input", "안전한 입력 소스", input)
        guard input.reachedGoal else { keepDataAndApp("입력 소스를 안전하게 전환하지 못했어요"); return report }
        let stopped = op.stopProcesses(); add("process", "입력기 실행 종료", stopped)
        guard stopped.reachedGoal else { keepDataAndApp("실행 종료를 확인하지 못했어요"); return report }
        if let notice = op.otherAccountNotice() { add("other-accounts", "다른 계정의 입력기", notice, required: false) }
        let files = op.removeInputMethods(); report.steps += files
        guard !files.isEmpty && files.allSatisfy({ $0.state.reachedGoal }) else {
            keepDataAndApp("입력기 제거를 끝내지 못했어요"); return report
        }
        // 다른 실행본/재기동이 설정을 다시 쓰는 경우를 삭제 관문 직전에 확인한다.
        let quiet = op.stopProcesses(); add("process", "입력기 실행 재확인", quiet)
        guard quiet.reachedGoal else { keepDataAndApp("입력기 실행이 남아 있어요"); return report }
        let verifiedFiles = op.verifyInputMethods(); report.steps += verifiedFiles
        guard !verifiedFiles.isEmpty && verifiedFiles.allSatisfy({ $0.state.reachedGoal }) else {
            keepDataAndApp("입력기 파일의 부재를 확인하지 못했어요"); return report
        }
        let registration = op.unregister(); add("registration", "시스템 등록 해제", registration)
        let sources = op.observeInputSources(); add("sources", "입력 소스 정리", sources)
        guard mode == .wholeProduct || mode == .commandLine else {
            add("settings", "개인 사전·설정", .preserved("입력기만 제거할 때는 보존해요"), required: false)
            add("main", "메인 앱", .preserved("입력기만 제거할 때는 보존해요"), required: false)
            return report
        }
        guard registration.reachedGoal && sources.reachedGoal,
              RemovalPolicy.canClearSettings(mode: mode, inputMethods: files.map(\.state), processes: quiet) else {
            keepDataAndApp("필수 정리 단계가 남아 있어요"); return report
        }
        let finalFiles = op.verifyInputMethods(); report.steps += finalFiles
        guard !finalFiles.isEmpty && finalFiles.allSatisfy({ $0.state.reachedGoal }) else {
            keepDataAndApp("입력기가 다시 생겼거나 조회가 불명확해요"); return report
        }
        let finalQuiet = op.stopProcesses(); add("process", "설정 정리 전 실행 확인", finalQuiet)
        guard finalQuiet.reachedGoal else { keepDataAndApp("입력기 실행 종료를 확인하지 못했어요"); return report }
        // 2026-12-30 (#316, 리뷰 2 · 오너 결정): 메인 앱을 바로 지울 수 없으면(관리자가 아닌 계정, 다른 계정이나 root가 설치한 앱, 잠근 앱) 앱을 먼저 지운다.
        // 예전엔 개인 사전·설정을 지운 뒤에야 관리자 암호 창이 처음 떠서, 취소하면 앱은 남았는데 개인 사전·설정은 이미 없었다.
        // 이제 취소하거나 실패하면 앱·개인 사전·설정·로그인 항목이 모두 그대로다. 입력기를 못 지웠을 때 앱을 남기는 것은 전과 같다(위의 관문들을 지난 뒤다).
        if mode == .wholeProduct && op.mainAppNeedsPassword() {
            // 앱이 먼저 없어지면 다시 시도할 곳이 없다. 정리할 수 없는 설정이면 암호 창을 띄우지 않고, 아래 '설정 정리 실패'와 같은 결과로 멈춘다.
            let readable = op.inspectSettings()
            guard readable.reachedGoal else {
                add("settings", "개인 사전·설정 정리", readable)
                add("main", "메인 앱", .preserved("정리하지 못한 항목을 이 앱에서 다시 시도해 주세요"), required: false)
                return report
            }
            // 지운 앱을 가리키는 로그인 항목이 남지 않게 먼저 풀고, 앱이 남으면 되돌린다.
            op.releaseLoginItem()
            let app = op.removeMainApps(); add("main", "메인 앱 제거", app)
            // 2026-12-31 (#349, 오너 결정): 관리자 권한으로도 지우지 못해 사용자가 Finder에서 버려야 하는 앱이면 나머지는 여기서 모두 지운다.
            // 다시 시도해도 같은 곳에서 멈추고, 앱을 버린 뒤에는 개인 사전·설정·로그인 항목을 지워 줄 앱이 없다.
            guard app.reachedGoal || app == .appNeedsFinder else {
                op.restoreLoginItem()
                add("settings", "개인 사전·설정", .preserved("필수 정리 단계가 남아 있어요"), required: false)
                return report
            }
            add("settings", "개인 사전·설정 정리", op.clearSettings())
            return report
        }
        let settings = op.clearSettings(); add("settings", "개인 사전·설정 정리", settings)
        guard RemovalPolicy.canRemoveMainApp(critical: [registration, sources, settings]) else {
            add("main", "메인 앱", .preserved("정리하지 못한 항목을 이 앱에서 다시 시도해 주세요"), required: false)
            return report
        }
        if mode == .commandLine {
            add("main", "메인 앱", .needsUserAction("Finder에서 설치한 메인 앱을 휴지통으로 옮겨 주세요"), required: false)
        } else {
            // 2026-11-13 (#226, 리뷰 install-update-F-4): 로그인 항목은 여기서 처음 푼다. 예전엔 등록 해제 단계에서 먼저 풀어,
            // 그 뒤 단계(입력 소스·설정·관리자 암호)에서 멈추면 앱은 남았는데 로그인할 때 열리지 않았다. 지운 앱을 가리키는 항목을
            // 남기지 않는다는 원래 목적은 삭제 직전에 풀어도 지켜진다. 여기까지 왔으면 설정이 이미 지워져, 삭제가 실패해도
            // 다음 실행의 안내를 마칠 때 자동 등록이 다시 돈다.
            op.releaseLoginItem()
            add("main", "메인 앱 제거", op.removeMainApps())
        }
        return report
    }
}


/// 자동 정리는 개인 데이터에 접근할 작업 자체를 받지 않는다. 실패하면 실행을 유지해 재시도한다.
enum OrphanRemovalSequence {
    struct Operations {
        let recheck: () -> RemovalState
        let remove: () -> RemovalState
        let unregister: () -> RemovalState
    }
    static func run(operations: Operations) -> RemovalReport {
        var steps = [RemovalStep(id: "prepare", title: "메인 앱 부재 재확인", state: operations.recheck())]
        guard steps[0].state.reachedGoal else { return RemovalReport(mode: .orphan, steps: steps) }
        let removed = operations.remove()
        steps.append(RemovalStep(id: "ime", title: "자동 입력기 제거", state: removed))
        if removed.reachedGoal {
            steps.append(RemovalStep(id: "registration", title: "시스템 등록 해제", state: operations.unregister()))
        }
        steps.append(RemovalStep(id: "settings", title: "개인 사전·설정", state: .preserved("자동 정리에서는 항상 보존해요"), required: false))
        return RemovalReport(mode: .orphan, steps: steps)
    }
}
