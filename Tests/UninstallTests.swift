import Foundation
import Carbon

/// 공통 제품 순서를 그대로 실행한다. 개인 데이터 대신 임시 폴더·독립 defaults 도메인만 쓴다.
@MainActor enum UninstallTests {
    static func run(_ check: (Bool, String) -> Void) {
        let parent = RemovalObservation.InputSourceSnapshot(id: RemovalObservation.imeID,
            bundleID: RemovalObservation.imeID, type: kTISTypeKeyboardInputMethodModeEnabled as String,
            enabled: false, selected: false)
        let child = RemovalObservation.InputSourceSnapshot(id: RemovalObservation.imeID + ".korean",
            bundleID: RemovalObservation.imeID, type: kTISTypeKeyboardInputMode as String,
            enabled: true, selected: false)
        let other = "com.apple.keylayout.ABC"
        check(RemovalObservation.inputSourceState([parent, child], currentID: other).reachedGoal,
              "입력 소스: 꺼진 부모 아래 enabled 자식 잔류는 선택 불가")
        var enabledParent = parent; enabledParent.enabled = true
        check(!RemovalObservation.inputSourceState([enabledParent, child], currentID: other).reachedGoal,
              "입력 소스: 켜진 부모/자식은 계속 차단")
        var unknownParent = parent; unknownParent.enabled = nil
        check(!RemovalObservation.inputSourceState([unknownParent, child], currentID: other).reachedGoal,
              "입력 소스: 부모 활성 불명은 차단")
        check(!RemovalObservation.inputSourceState([child], currentID: other).reachedGoal,
              "입력 소스: 부모 미발견은 꺼짐으로 추정하지 않음")
        check(!RemovalObservation.inputSourceState([parent, child], currentID: child.id).reachedGoal,
              "입력 소스: 현재 우리 모드 선택 중이면 차단")
        check(!RemovalObservation.inputSourceState([parent, child], currentID: nil).reachedGoal,
              "입력 소스: 현재 소스 불명이면 차단")
        check(!RemovalObservation.inputSourceState([parent, parent, child], currentID: other).reachedGoal,
              "입력 소스: 중복 부모는 모호하므로 차단")
        var selectedChild = child; selectedChild.selected = true
        check(!RemovalObservation.inputSourceState([parent, selectedChild], currentID: other).reachedGoal,
              "입력 소스: selected 자식과 현재 소스 불일치는 차단")
        var unknownChild = child; unknownChild.selected = nil
        check(!RemovalObservation.inputSourceState([parent, unknownChild], currentID: other).reachedGoal,
              "입력 소스: 자식 선택 상태 불명은 차단")
        var otherChild = child; otherChild.id = RemovalObservation.imeID + ".unexpected"
        check(!RemovalObservation.inputSourceState([parent, otherChild], currentID: other).reachedGoal,
              "입력 소스: 알려지지 않은 다른 모드는 예외로 풀지 않음")
        check(RemovalObservation.inputSourceState([], currentID: other) == .alreadyAbsent,
              "입력 소스: 부모/모드 모두 없으면 부재")
        fallbackSourceChecks(check)
        inputSourceOrderChecks(check)
        // 2026-12-30 (#316, 리뷰 2): 여기서는 앱을 바로 지울 수 있다고 봤다(기본값). `main-failed`는 확인과 삭제 사이에 바뀌어 지우지 못한 경우다.
        // 관리자 암호가 필요한 앱은 순서가 달라 `passwordFirstChecks`가 본다.
        let cases = ["success", "already-absent", "prepare-unknown", "input-unknown", "process-unknown", "cancel", "file-failed", "reappeared", "late-reappeared", "registration-unknown", "source-enabled", "source-unknown", "settings-failed", "main-failed"]
        for mode in [RemovalReport.Mode.wholeProduct, .inputMethod, .commandLine] {
            for scenario in cases {
                var events: [String] = []; var verification = 0
                let original = ["haneul.personalDict.force": ["x9q"], "haneul.personalDict.block": ["apple"], "haneul.recentReverts": ["fixture"], "haneul.disabledAppBundleIDs": ["fixture.app"]]
                var settings = original
                let absent = scenario == "already-absent"
                let op = RemovalSequence.Operations(
                    prepare: { events.append("prepare"); return scenario == "prepare-unknown" ? .unknown("조회 실패") : .verified },
                    secureInput: { events.append("input"); return scenario == "input-unknown" ? .unknown("조회 실패") : .verified },
                    stopProcesses: { events.append("process"); return scenario == "process-unknown" ? .unknown("조회 실패") : .alreadyAbsent },
                    removeInputMethods: {
                        events.append("ime")
                        let state: RemovalState = scenario == "cancel" ? .cancelled("암호창 취소") : scenario == "file-failed" ? .failed("권한 거부") : absent ? .alreadyAbsent : .removed
                        return [RemovalStep(id: "ime", title: "사용자 입력기", state: state), RemovalStep(id: "ime", title: "시스템 입력기", state: .alreadyAbsent)]
                    },
                    verifyInputMethods: {
                        events.append("verify"); verification += 1
                        return [RemovalStep(id: "ime", title: "파일 부재 재확인", state: scenario == "reappeared" || scenario == "late-reappeared" && verification == 2 ? .failed("새 파일 발견") : .alreadyAbsent)]
                    },
                    unregister: { events.append("registration"); return scenario == "registration-unknown" ? .unknown("조회 실패") : .alreadyAbsent },
                    observeInputSources: { events.append("sources"); return scenario == "source-enabled" ? .needsUserAction("설정에서 제거") : scenario == "source-unknown" ? .unknown("조회 실패") : .verified },
                    clearSettings: { events.append("settings"); if scenario == "settings-failed" { return .failed("저장 실패") }; settings.removeAll(); return .removed },
                    removeMainApps: { events.append("main"); return scenario == "main-failed" ? .failed("권한 거부") : .removed },
                    releaseLoginItem: { events.append("login") }
                )
                let report = RemovalSequence.run(mode: mode, operations: op)
                let prefix = "제거 \(mode.rawValue)/\(scenario)"
                let preFailure = ["prepare-unknown", "input-unknown", "process-unknown", "cancel", "file-failed", "reappeared", "registration-unknown", "source-enabled", "source-unknown"].contains(scenario)
                let blocksSettings = preFailure || scenario == "late-reappeared"
                if mode == .inputMethod {
                    check(settings == original && !events.contains("settings") && !events.contains("main") && !events.contains("login"),
                          "\(prefix): 입력기만 제거하면 설정/앱/로그인 항목 보존")
                    check(report.complete == !preFailure, "\(prefix): 입력기 범위에서만 완료 판정")
                } else {
                    check(events.contains("settings") == !blocksSettings, "\(prefix): 파일·실행·등록·소스 관문 뒤에만 설정 정리")
                    check(settings == (blocksSettings || scenario == "settings-failed" ? original : [:]), "\(prefix): 실패/취소/불명 상태의 개인 데이터 보존")
                    let mainExpected = mode == .wholeProduct && !blocksSettings && scenario != "settings-failed"
                    check(events.contains("main") == mainExpected, "\(prefix): 필수 정리 실패 시 메인 앱 삭제 미호출")
                    // 2026-11-13 (#226, 리뷰 install-update-F-4): 로그인 항목은 메인 앱을 실제로 지우기 바로 앞에서만 푼다.
                    // 중간에 멈춘 제거는 앱이 남으므로 로그인 항목도 그대로 둔다(예전엔 등록 해제 단계에서 먼저 풀고 되돌리지 않았다).
                    check(events.contains("login") == mainExpected
                          && (!mainExpected || events.firstIndex(of: "login")! + 1 == events.firstIndex(of: "main")!),
                          "\(prefix): 로그인 항목은 메인 앱 삭제 직전에만 해제")
                    let complete = !blocksSettings && scenario != "settings-failed" && (mode == .commandLine || scenario != "main-failed")
                    check(report.complete == complete, "\(prefix): 정확한 범위 완료")
                    if mode == .wholeProduct {
                        let outcome = UninstallOutcome(report: report)
                        check(outcome.fullyRemoved == complete && outcome.keptMainAppForRetry == !complete, "\(prefix): UI 종료/재시도 판정")
                        // 2026-11-09 (#216): 결과 창은 제목이 결과를 말하고, 단계 기록(`—`가 든 줄)은 `자세히`에만 둔다.
                        check(outcome.headline == (complete ? "하늘키보드를 모두 지웠어요" : "다 지우지 못했어요")
                              && (outcome.details == nil) == complete && !outcome.message.contains(" — "), "\(prefix): 결과 창 제목·문장")
                        if scenario == "source-enabled" {
                            check(outcome.message.contains("설정에서 제거.") && outcome.message.contains("남겨 뒀어요"), "\(prefix): 사용자가 할 일을 문장으로")
                        }
                        // 2026-12-30 (#287, 리뷰 17): 첫 문장은 실제로 지워진 것과 맞아야 한다.
                        let kept = "앱과 개인 사전은 그대로 남겨 뒀어요."
                        let first: [String: String] = [
                            "prepare-unknown": kept, "input-unknown": kept, "process-unknown": kept, "cancel": kept, "file-failed": kept,
                            "reappeared": "입력기를 다 지우지 못했어요. " + kept, "late-reappeared": "입력기를 다 지우지 못했어요. " + kept,
                            "registration-unknown": "입력기는 지웠지만 앱과 개인 사전은 남겨 뒀어요.",
                            "source-enabled": "입력기는 지웠지만 앱과 개인 사전은 남겨 뒀어요.",
                            "source-unknown": "입력기는 지웠지만 앱과 개인 사전은 남겨 뒀어요.",
                            "settings-failed": "입력기는 지웠지만 개인 사전·설정은 다 지우지 못했어요. 앱은 남겨 뒀어요.",
                            "main-failed": "입력기와 개인 사전·설정은 지웠지만 앱은 남겨 뒀어요."]
                        check(complete || outcome.message.components(separatedBy: "\n").first == first[scenario],
                              "\(prefix): 지운 것과 남긴 것을 사실대로 — \(outcome.message)")
                    } else { check(RemovalCommand.exitCode(report) == (complete ? 0 : 1), "\(prefix): CLI 실패는 nonzero") }
                }
                if ["cancel", "file-failed"].contains(scenario) {
                    check(!events.contains("registration"), "\(prefix): 파일 실패 때 등록 해제 미호출")
                }
                if scenario == "success" && mode == .wholeProduct {
                    check(events == ["prepare", "input", "process", "ime", "process", "verify", "registration", "sources", "verify", "process", "settings", "login", "main"], "\(prefix): 실제 순서·C1 직전 재조회")
                }
            }
        }
        passwordFirstChecks(check)
        for state in [RemovalState.failed("권한 거부"), .cancelled("취소"), .unknown("조회 실패"), .removed, .alreadyAbsent] {
            var registered = false
            let report = OrphanRemovalSequence.run(operations: .init(recheck: { .verified }, remove: { state }, unregister: { registered = true; return .removed }))
            check(registered == state.reachedGoal && report.succeeded("ime") == state.reachedGoal, "자동 정리 \(state.text): 실패 시 등록 해제/종료 관문 닫힘")
            check(report.steps.contains { $0.id == "settings" && !$0.required && !$0.state.reachedGoal }, "자동 정리 \(state.text): 설정 항상 보존")
        }
        var removed = false
        let restored = OrphanRemovalSequence.run(operations: .init(recheck: { .unknown("앱 복원/조회 실패") }, remove: { removed = true; return .removed }, unregister: { .removed }))
        check(!removed && !restored.complete, "자동 정리: 최종 관찰 불명 때 파일 삭제 미호출")
        fileAndPreferenceChecks(check)
        // 2026-11-09 (#216): 다른 작업 중이라 시작하지 못한 제거는 이유 한 문장만 보이고 단계 기록이 없다.
        let blocked = UninstallOutcome(report: .blocked(mode: .wholeProduct, reason: "업데이트를 설치하는 중이에요. 끝난 뒤 다시 시도해 주세요"))
        check(!blocked.fullyRemoved && blocked.keptMainAppForRetry && blocked.headline == "지금은 지울 수 없어요"
              && blocked.message == "업데이트를 설치하는 중이에요. 끝난 뒤 다시 시도해 주세요." && blocked.details == nil,
              "제거 결과: 시작 전에 막히면 이유 한 문장")
        outcomeSentenceChecks(check)
        let gate = ProductOperationGate()
        let install = gate.begin(.installing)!
        check(gate.begin(.removingProduct) == nil && gate.begin(.updating) == nil, "작업권: 설치 도중 제거/업데이트 차단")
        gate.finish(UUID()); check(gate.operation == .installing, "작업권: 다른 작업의 토큰으로 반납 불가")
        gate.finish(install); check(gate.begin(.removingProduct) != nil, "작업권: 완료 뒤 제거 재시도 가능")
    }

    /// 2026-12-30 (#316, 리뷰 2 · 오너 결정): 메인 앱을 지우려면 관리자 암호가 필요할 때(관리자가 아닌 계정, 다른 계정이나 root가 설치한 앱, 잠근 앱).
    /// 암호 창이 개인 사전·설정·로그인 항목보다 먼저다. 취소하거나 실패하면 앱까지 넷이 모두 그대로고, 입력기보다 앱을 먼저 지우지는 않는다.
    private static func passwordFirstChecks(_ check: (Bool, String) -> Void) {
        /// 시험용 Mac. 처음엔 모두 있다.
        final class Mac { var events: [String] = [], dictionary = ["x9q"], loginItem = true, app = true }
        func remove(_ mode: RemovalReport.Mode = .wholeProduct, password: Bool = true, ime: RemovalState = .removed, lateIME: Bool = false,
                    readable: RemovalState = .verified, app: RemovalState = .removed, settings: RemovalState = .removed) -> (mac: Mac, outcome: UninstallOutcome) {
            let mac = Mac(); var verification = 0
            let report = RemovalSequence.run(mode: mode, operations: .init(
                prepare: { mac.events.append("prepare"); return .verified },
                secureInput: { mac.events.append("input"); return .verified },
                stopProcesses: { mac.events.append("process"); return .alreadyAbsent },
                removeInputMethods: { mac.events.append("ime"); return [RemovalStep(id: "ime", title: "사용자 입력기", state: ime)] },
                verifyInputMethods: {
                    mac.events.append("verify"); verification += 1
                    return [RemovalStep(id: "ime", title: "파일 부재 재확인", state: lateIME && verification == 2 ? .failed("새 파일 발견") : .alreadyAbsent)]
                },
                unregister: { mac.events.append("registration"); return .removed },
                observeInputSources: { mac.events.append("sources"); return .verified },
                clearSettings: { mac.events.append("settings"); if settings.reachedGoal { mac.dictionary = [] }; return settings },
                removeMainApps: { mac.events.append("main"); if app.reachedGoal { mac.app = false }; return app },
                // 실제 macOS처럼: 앱 파일이 없어진 뒤에는 풀리지 않는다(2026-12-30 가상 Mac 실측 — `Invalid argument`, 시스템 설정에 빈 아이콘으로 남는다).
                releaseLoginItem: { mac.events.append("login"); if mac.app { mac.loginItem = false } },
                restoreLoginItem: { mac.events.append("login back"); if mac.app { mac.loginItem = true } },
                mainAppNeedsPassword: { mac.events.append("ask"); return password },
                inspectSettings: { mac.events.append("read"); return readable }))
            return (mac, UninstallOutcome(report: report))
        }
        let common = ["prepare", "input", "process", "ime", "process", "verify", "registration", "sources", "verify", "process"]
        let retry = "\n이 앱에서 다시 시도해 주세요."

        let done = remove()
        check(done.mac.events == common + ["ask", "read", "login", "main", "settings"], "암호가 필요한 앱: 로그인 항목은 앱을 지우기 바로 전, 설정은 지운 뒤 — \(done.mac.events)")
        check(!done.mac.loginItem, "암호가 필요한 앱: 지운 앱을 가리키는 로그인 항목이 남지 않음")
        check(done.outcome.fullyRemoved && done.outcome.message == "확인을 누르면 앱을 닫아요." && done.outcome.details == nil, "암호가 필요한 앱: 다 지웠으면 결과는 전과 같음")
        for state in [RemovalState.cancelled("관리자 권한 요청을 취소했어요"), .failed("권한 거부"), .preserved("삭제 직전에 대상이 바뀌었어요"), .unknown("조회 실패")] {
            let kept = remove(app: state)
            check(kept.mac.app && kept.mac.dictionary == ["x9q"] && kept.mac.loginItem, "암호 창 \(state.text): 앱·개인 사전·설정·로그인 항목이 그대로 — \(kept.mac.events)")
            check(kept.mac.events.suffix(3) == ["login", "main", "login back"], "암호 창 \(state.text): 앱이 남으면 로그인 항목을 되돌린다 — \(kept.mac.events)")
            check(!kept.outcome.removedMainApp && !kept.outcome.fullyRemoved && kept.outcome.headline == "다 지우지 못했어요"
                  && kept.outcome.message == "입력기는 지웠지만 앱과 개인 사전은 남겨 뒀어요." + retry, "암호 창 \(state.text): 지운 것과 남은 것을 사실대로 — \(kept.outcome.message)")
        }
        // 2026-12-31 (#345): 앱 안에 주인이 섞여 멈췄다. 다시 시도하라고 하지 않고 할 일을 바로 말하며, 확인을 누르면 앱이 끝나야 Finder에서 버릴 수 있다.
        // 2026-12-31 (#349, 오너 결정): 앱을 버린 뒤에는 나머지를 지워 줄 앱이 없으므로, 이때만 개인 사전·설정·로그인 항목까지 지운다.
        let finder = "\n확인을 누르면 앱을 닫아요.\nFinder에서 앱을 휴지통으로 옮겨 주세요."
        let mixed = remove(app: .appNeedsFinder)
        check(mixed.mac.events == common + ["ask", "read", "login", "main", "settings"], "앱 안에 주인이 섞임: 로그인 항목을 되돌리지 않고, 앱에서 멈춘 뒤 설정을 지운다 — \(mixed.mac.events)")
        check(mixed.mac.app && mixed.mac.dictionary.isEmpty && !mixed.mac.loginItem, "앱 안에 주인이 섞임: 앱만 남는다")
        check(!mixed.outcome.removedMainApp && !mixed.outcome.fullyRemoved && mixed.outcome.closesApp && mixed.outcome.headline == "다 지우지 못했어요" && mixed.outcome.details != nil, "앱 안에 주인이 섞임: 다 지웠다고 하지 않고, 확인을 누르면 앱을 끝낸다")
        check(mixed.outcome.message == "입력기와 개인 사전·설정은 지웠지만 앱은 남겨 뒀어요." + finder, "앱 안에 주인이 섞임: 결과 문장 — \(mixed.outcome.message)")
        let mixedAgain = remove(ime: .alreadyAbsent, app: .appNeedsFinder)
        check(mixedAgain.mac.dictionary.isEmpty && mixedAgain.outcome.message == "개인 사전·설정은 지웠지만 앱은 남겨 뒀어요." + finder, "앱 안에 주인이 섞임: 입력기가 이미 없던 때의 결과 문장 — \(mixedAgain.outcome.message)")
        let mixedKept = remove(app: .appNeedsFinder, settings: .failed("저장 실패"))
        check(mixedKept.mac.dictionary == ["x9q"] && mixedKept.outcome.closesApp && mixedKept.outcome.message == "입력기는 지웠지만 개인 사전·설정은 다 지우지 못했어요. 앱은 남겨 뒀어요." + finder,
              "앱 안에 주인이 섞이고 설정 정리도 실패: 지우지 못한 것을 사실대로 — \(mixedKept.outcome.message)")
        // 할 일이 있어도 다시 시도하면 되는 까닭이면 아무것도 지우지 않는다.
        let running = remove(app: .needsUserAction("다른 하늘키보드 앱을 종료한 뒤 다시 시도해 주세요"))
        check(running.mac.dictionary == ["x9q"] && running.mac.loginItem && running.mac.events.suffix(2) == ["main", "login back"], "다른 앱이 켜져 있어 멈춤: 개인 사전·설정·로그인 항목이 그대로 — \(running.mac.events)")
        check(!remove(app: .cancelled("취소")).outcome.closesApp && !remove(app: .needsUserAction("다른 하늘키보드 앱을 종료한 뒤 다시 시도해 주세요")).outcome.closesApp && done.outcome.closesApp,
              "제거 결과: 다시 시도할 앱이 남으면 끝내지 않고, 다 지웠으면 끝낸다")
        func script(_ identifier: String) -> RemovalAdminScript { RemovalAdminScript(target: RemovalTarget(url: URL(fileURLWithPath: "/tmp/x.app"), identifier: identifier, fileNumber: 1, device: 1), team: "ABCDE12345") }
        check(script(RemovalObservation.mainID).leavesAppToUser(exitCode: 78) && [nil, 0, 1, 77, -128].allSatisfy { !script(RemovalObservation.mainID).leavesAppToUser(exitCode: $0) }
              && !script(RemovalObservation.imeID).leavesAppToUser(exitCode: 78), "관리자 제거의 종료 코드: 앱의 주인이 섞였을 때만 사용자에게 맡긴다")
        // 다시 시도했다가 또 취소: 입력기는 이미 없다.
        let again = remove(ime: .alreadyAbsent, app: .cancelled("관리자 권한 요청을 취소했어요"))
        check(again.mac.dictionary == ["x9q"] && again.outcome.message == "앱과 개인 사전은 그대로 남겨 뒀어요." + retry, "암호 창: 다시 시도해 또 취소해도 그대로 — \(again.outcome.message)")
        // 입력기가 남아 있으면 앱을 지우지 않는다(다시 시도할 곳을 남긴다).
        for stuck in [remove(ime: .failed("권한 거부")), remove(ime: .cancelled("취소")), remove(lateIME: true)] {
            check(!stuck.mac.events.contains("main") && stuck.mac.app && stuck.mac.dictionary == ["x9q"] && stuck.mac.loginItem, "암호가 필요한 앱: 입력기가 남았으면 앱을 먼저 지우지 않음 — \(stuck.mac.events)")
        }
        // 설정을 읽지 못하면 암호 창을 띄우지 않는다. 지금까지의 '설정 정리 실패'와 같은 결과라 앱에서 다시 시도할 수 있다.
        let unreadable = remove(readable: .unknown("삭제 전 설정을 읽지 못했어요"))
        check(!unreadable.mac.events.contains("main") && !unreadable.mac.events.contains("settings") && unreadable.mac.app && unreadable.mac.loginItem, "암호가 필요한 앱: 설정을 정리할 수 없으면 암호 창 전에 멈춤 — \(unreadable.mac.events)")
        check(unreadable.outcome.message == "입력기는 지웠지만 개인 사전·설정은 다 지우지 못했어요. 앱은 남겨 뒀어요." + retry, "암호가 필요한 앱: 설정을 못 읽은 결과 — \(unreadable.outcome.message)")
        // 앱을 지운 뒤에 설정 정리가 실패: 다시 시도할 앱이 없으니 '이 앱에서'라고도 '남겨 뒀다'고도 하지 않는다. 확인을 누르면 앱이 끝난다.
        let leftover = remove(settings: .failed("저장 실패"))
        check(!leftover.mac.app && !leftover.mac.loginItem && leftover.outcome.removedMainApp && !leftover.outcome.fullyRemoved, "앱을 지운 뒤 설정 실패: 로그인 항목은 이미 풀림 — \(leftover.mac.events)")
        check(leftover.outcome.headline == "다 지우지 못했어요" && leftover.outcome.details != nil
              && leftover.outcome.message == "입력기는 지웠지만 개인 사전·설정은 다 지우지 못했어요.\n확인을 누르면 앱을 닫아요.", "앱을 지운 뒤 설정 실패: 결과 문장 — \(leftover.outcome.message)")
        // 바로 지울 수 있다고 봤는데 지우지 못했다(확인과 삭제 사이에 바뀜): 설정은 이미 없으므로 그렇게 말한다.
        let changed = remove(password: false, app: .cancelled("관리자 권한 요청을 취소했어요"))
        check(changed.mac.events == common + ["ask", "settings", "login", "main"] && changed.mac.app, "바로 지울 수 있는 앱: 순서는 전과 같음 — \(changed.mac.events)")
        check(changed.outcome.message == "입력기와 개인 사전·설정은 지웠지만 앱은 남겨 뒀어요." + retry, "바로 지울 수 있다고 봤는데 실패: 지워진 것을 사실대로 — \(changed.outcome.message)")
        // 앱을 지우지 않는 갈래에서는 묻지도 않는다.
        for mode in [RemovalReport.Mode.commandLine, .inputMethod] {
            let other = remove(mode)
            check(other.mac.events == (mode == .commandLine ? common + ["settings"] : Array(common.dropLast(2))) && other.mac.app && other.mac.loginItem, "암호가 필요한 앱: \(mode.rawValue)는 전과 같음 — \(other.mac.events)")
        }
        let manager = (try? String(contentsOfFile: "Sources/Install/UninstallManager.swift", encoding: .utf8)) ?? ""
        check(manager.contains("mainAppNeedsPassword: {") && manager.contains("RemovalObservation.removalOrder(mainTargets)")
              && manager.contains("inspectSettings: { RemovalObservation.clearProductSettings(inspectOnly: true) }"), "전체 제거: 지우기 전에 암호가 필요한지와 설정을 읽을 수 있는지 본다")
        // 사용자가 시스템 설정의 목록에서 뺀 항목은 되살리지 않는다. 스위치로 꺼 둔 항목은 다시 등록해도 꺼진 채다(실측).
        check(manager.contains("loginItemWasRegistered = LoginItem.state != .off") && manager.contains("guard loginItemWasRegistered else { return }"), "전체 제거: 등록돼 있던 로그인 항목만 되돌린다")
    }

    /// 입력 소스를 고르고 끄는 macOS. 실제 입력 소스는 건드리지 않는다.
    @MainActor private final class FakeSources {
        var ours = [("모드", RemovalObservation.imeID + ".korean", kTISTypeKeyboardInputMode as String), ("입력기", RemovalObservation.imeID, kTISTypeKeyboardInputMethodModeEnabled as String)]
        var on: Set<String> = ["모드", "입력기"]
        var currentID: String? = RemovalObservation.imeID + ".korean"
        var selects = true, turnsOff = true, listed = true
        private(set) var log: [String] = []
        static let latin = "com.apple.keylayout.ABC"

        func source(_ id: String, bundle: String, type: String, enabled: Bool) -> RemovalObservation.InputSourceSnapshot {
            .init(id: id, bundleID: bundle, type: type, enabled: enabled, selected: id == currentID, category: kTISCategoryKeyboardInputSource as String, asciiCapable: true, selectCapable: true)
        }
        var control: RemovalObservation.InputSourceControl {
            .init(list: { [self] in
                      guard listed else { return nil }
                      // macOS는 모드를 끈 뒤에도 켜짐으로 보인다(실측). 입력기 표시만 바뀐다.
                      return ours.map { source($0.1, bundle: RemovalObservation.imeID, type: $0.2, enabled: $0.0 == "모드" || on.contains($0.0)) }
                          + [source("com.example.inputmethod", bundle: "com.example.inputmethod", type: kTISTypeKeyboardInputMethodModeEnabled as String, enabled: true)]
                          + [source(Self.latin, bundle: "com.apple.keyboardlayout.all", type: kTISTypeKeyboardLayout as String, enabled: true)]
                  },
                  current: { [self] in currentID.map { source($0, bundle: $0.hasPrefix(RemovalObservation.imeID) ? RemovalObservation.imeID : "com.apple.keyboardlayout.all", type: "", enabled: true) } },
                  select: { [self] in
                      log.append("고르기 \($0.id == Self.latin ? "ABC" : $0.id ?? "?")")
                      if selects { currentID = $0.id }
                      return selects
                  },
                  disable: { [self] source in
                      let name = ours.first { $0.1 == source.id }?.0 ?? source.id ?? "?"
                      log.append("끄기 \(name)")
                      if turnsOff { on.remove(name) }
                  })
        }
    }

    /// 2026-12-30 (#335): 앱이 입력 소스를 끄면 이번 로그인의 목록에서만 빠지고, macOS가 저장해 둔 목록은 그대로다(앱에는 고칠 권한이 없다).
    /// 그 뒤에 제거가 멈추면 입력 메뉴에서 사라진 하늘키보드를 앱이 되돌릴 수 없다. 그래서 파일이 없어진 것을 확인한 뒤에만 끈다.
    private static func inputSourceOrderChecks(_ check: (Bool, String) -> Void) {
        let using = FakeSources()
        check(RemovalObservation.secureInput(using.control) == .verified && using.log == ["고르기 ABC"] && using.on.count == 2,
              "안전한 입력 소스: 영문 자판으로 바꾸기만 하고 끄지 않음 — \(using.log)")
        let away = FakeSources(); away.currentID = FakeSources.latin
        check(RemovalObservation.secureInput(away.control) == .verified && away.log.isEmpty, "안전한 입력 소스: 이미 다른 자판이면 아무것도 하지 않음 — \(away.log)")
        let stuck = FakeSources(); stuck.selects = false
        check(!RemovalObservation.secureInput(stuck.control).reachedGoal && !stuck.log.contains { $0.hasPrefix("끄기") }, "안전한 입력 소스: 바꾸지 못하면 멈추고 끄지 않음 — \(stuck.log)")
        let unknown = FakeSources(); unknown.currentID = nil
        check(RemovalObservation.secureInput(unknown.control) == .unknown("현재 입력 소스를 읽지 못했어요"), "안전한 입력 소스: 지금 자판을 모르면 멈춤")

        let gone = FakeSources(); gone.currentID = FakeSources.latin
        check(RemovalObservation.turnOffInputSources(gone.control).reachedGoal && gone.log == ["끄기 모드", "끄기 입력기"], "입력 소스 끄기: 우리 것만 끔 — \(gone.log)")
        let back = FakeSources()
        check(RemovalObservation.turnOffInputSources(back.control).reachedGoal && back.log == ["고르기 ABC", "끄기 모드", "끄기 입력기"], "입력 소스 끄기: 그사이 다시 골랐으면 먼저 바꿈 — \(back.log)")
        let vanished = FakeSources(); vanished.currentID = FakeSources.latin; vanished.ours = []
        check(RemovalObservation.turnOffInputSources(vanished.control) == .alreadyAbsent && vanished.log.isEmpty, "입력 소스 끄기: 목록에서 이미 없어졌으면 끝")
        let stubborn = FakeSources(); stubborn.currentID = FakeSources.latin; stubborn.turnsOff = false
        check(RemovalObservation.turnOffInputSources(stubborn.control) == .needsUserAction("시스템 설정 → 키보드 → 입력 소스에서 하늘키보드를 제거한 뒤 다시 시도해 주세요"), "입력 소스 끄기: 꺼지지 않았으면 할 일을 알림")
        let unreadable = FakeSources(); unreadable.currentID = FakeSources.latin; unreadable.listed = false
        check(RemovalObservation.turnOffInputSources(unreadable.control) == .unknown("입력 소스 목록을 조회하지 못했어요"), "입력 소스 끄기: 목록을 못 읽으면 멈춤")

        // 실제 순서에 넣는다. 파일이 없어진 것을 확인하기 전에 멈추면 하나도 끄지 않는다.
        for stop in ["prepare", "process", "cancel", "file", "running-again", "reappeared", "none"] {
            for mode in [RemovalReport.Mode.wholeProduct, .commandLine, .inputMethod] {
                let mac = FakeSources(); var stops = 0
                let report = RemovalSequence.run(mode: mode, operations: .init(
                    prepare: { stop == "prepare" ? .unknown("조회 실패") : .verified },
                    secureInput: { RemovalObservation.secureInput(mac.control) },
                    stopProcesses: { stops += 1; return stop == "process" || stop == "running-again" && stops == 2 ? .needsUserAction("다른 위치의 입력기 실행본을 종료한 뒤 다시 시도해 주세요") : .alreadyAbsent },
                    removeInputMethods: { [RemovalStep(id: "ime", title: "입력기", state: stop == "cancel" ? .cancelled("취소") : stop == "file" ? .failed("권한 거부") : .removed)] },
                    verifyInputMethods: { [RemovalStep(id: "ime", title: "부재", state: stop == "reappeared" ? .failed("새 파일 발견") : .alreadyAbsent)] },
                    unregister: { .removed }, observeInputSources: { RemovalObservation.turnOffInputSources(mac.control) },
                    clearSettings: { .removed }, removeMainApps: { .removed }))
                let off = mac.log.filter { $0.hasPrefix("끄기") }
                check(report.complete == (stop == "none") && off == (stop == "none" ? ["끄기 모드", "끄기 입력기"] : []) && (mac.on.count == 2) == (stop != "none"),
                      "제거 \(mode.rawValue)/\(stop): 멈추면 입력 소스는 켜진 그대로 — \(mac.log)")
            }
        }
        func source(_ path: String) -> String { (try? String(contentsOfFile: path, encoding: .utf8)) ?? "" }
        for path in ["Sources/Install/UninstallManager.swift", "scripts/RemovalCommand.swift"] {
            check(source(path).components(separatedBy: "turnOffInputSources()").count == 2 && source(path).contains("observeInputSources: {") && !source(path).contains("RemovalObservation.observeInputSources()"),
                  "\(path): 파일을 확인한 뒤의 단계에서만 끔")
        }
        let watcher = source("IMESources/OrphanWatcher.swift")
        check(watcher.components(separatedBy: "turnOffInputSources()").count == 2
              && watcher.range(of: "report.succeeded(\"ime\")").map { watcher[$0.upperBound...].contains("turnOffInputSources()") } == true,
              "입력기 자동 정리: 파일을 지운 뒤에만 끔")
    }

    /// 2026-12-30 (#287, 리뷰 15·17·24): 결과 창의 첫 문장·할 일, 옮긴 앱, 다른 계정 안내.
    private static func outcomeSentenceChecks(_ check: (Bool, String) -> Void) {
        func message(_ steps: [RemovalStep]) -> String { UninstallOutcome(report: RemovalReport(mode: .wholeProduct, steps: steps)).message }
        func step(_ id: String, _ state: RemovalState, required: Bool = true) -> RemovalStep { RemovalStep(id: id, title: id, state: state, required: required) }
        let keptData = [step("settings", .preserved("이유"), required: false), step("main", .preserved("이유"), required: false)]
        let retry = "\n이 앱에서 다시 시도해 주세요."
        // 내 입력기는 지웠는데 시스템 영역 입력기의 암호 창을 취소했다.
        check(message([step("ime", .removed), step("ime", .cancelled("관리자 권한 요청을 취소했어요"))] + keptData)
              == "입력기를 다 지우지 못했어요. 앱과 개인 사전은 그대로 남겨 뒀어요." + retry, "제거 결과: 입력기 둘 중 하나만 지웠으면 다 지우지 못했다고 말함")
        // 입력기가 처음부터 없었으면 지웠다고 하지 않는다.
        let absent = [step("ime", .alreadyAbsent), step("ime", .alreadyAbsent)]
        check(message(absent + [step("sources", .unknown("조회 실패"))] + keptData) == "앱과 개인 사전은 그대로 남겨 뒀어요." + retry,
              "제거 결과: 입력기가 원래 없었고 아무것도 안 지움")
        check(message(absent + [step("settings", .failed("저장 실패")), step("main", .preserved("이유"), required: false)])
              == "개인 사전·설정을 다 지우지 못했어요. 앱은 남겨 뒀어요." + retry, "제거 결과: 입력기가 원래 없었고 설정 정리에서 멈춤")
        check(message(absent + [step("settings", .removed), step("main", .failed("권한 거부"))])
              == "개인 사전·설정은 지웠지만 앱은 남겨 뒀어요." + retry, "제거 결과: 입력기가 원래 없었고 앱만 남음")

        // 할 일이 있는 이유는 `자세히`를 펼치지 않아도 보인다. 실제 함수가 돌려주는 상태로 본다.
        var control = RemovalObservation.ProcessControl()
        control.pause = { _ in }
        control.list = { .success([(700, "/tmp/HaneulKeyboardIM")]) }
        check(message([step("process", RemovalObservation.stopIMEProcesses(control: control))] + keptData)
              == "앱과 개인 사전은 그대로 남겨 뒀어요.\n다른 위치의 입력기 실행본을 종료한 뒤 다시 시도해 주세요.", "제거 결과: 다른 위치 실행본을 끄라는 말이 바로 보임")
        control.list = { .success([(100, RemovalObservation.userIME.appendingPathComponent("Contents/MacOS/HaneulKeyboardIM").path)]) }
        control.signal = { _, _ in EPERM }
        check(message([step("process", RemovalObservation.stopIMEProcesses(control: control))] + keptData).contains("그 실행본을 띄운 계정에서 로그아웃한 뒤 다시 시도해 주세요."),
              "제거 결과: 권한이 없는 까닭과 할 일이 바로 보임")

        // 켜 둔 채 옮기거나 이름을 바꾼 앱: 시작하지 않고 다시 열라고 한다.
        let fm = FileManager.default
        guard let root = resolvedTemporaryRoot("HaneulMovedAppTests") else { check(false, "임시 폴더 경로를 풀지 못함"); return }
        defer { try? fm.removeItem(at: root) }
        let app = root.appendingPathComponent("HaneulKeyboard.app")
        do {
            try fm.createDirectory(at: app, withIntermediateDirectories: true)
            check(RemovalObservation.blockedByMovedApp(bundle: app) == nil, "옮긴 앱: 제자리에 있으면 막지 않음")
            try fm.moveItem(at: app, to: root.appendingPathComponent("이름을 바꾼 앱.app"))
        } catch { check(false, "옮긴 앱 fixture: \(error)"); return }
        let moved = RemovalObservation.blockedByMovedApp(bundle: app).map(UninstallOutcome.init(report:))
        check(moved?.headline == "지금은 지울 수 없어요" && moved?.details == nil && moved?.fullyRemoved == false
              && moved?.message == "앱을 옮겼거나 이름을 바꿨어요. 하늘키보드를 종료했다가 다시 연 뒤 시도해 주세요.", "옮긴 앱: 시작하지 않고 다시 열라고 말함")

        // 다른 계정 안내: 함께 쓰는 자리의 앱이고, 로그인할 수 있는 계정이 또 있을 때만.
        func reaches(_ path: String, _ owners: [uid_t], missing: Set<uid_t> = []) -> Bool {
            RemovalObservation.removalReachesOtherAccounts(bundlePath: path, homeOwners: owners, currentUID: 501, accountExists: { !missing.contains($0) })
        }
        let shared = "/Applications/HaneulKeyboard.app"
        check(reaches(shared, [0, 501, 502]), "다른 계정: 계정이 둘이면 알림")
        check(!reaches(shared, [0, 501]) && !reaches(shared, []), "다른 계정: 혼자 쓰는 Mac에서는 알리지 않음")
        check(!reaches(shared, [0, 201, 501]), "다른 계정: 손님 계정은 세지 않음")
        check(!reaches(shared, [0, 501, 502], missing: [502]), "다른 계정: 지운 계정이 남긴 폴더는 세지 않음")
        check(!reaches("/Users/someone/Applications/HaneulKeyboard.app", [0, 501, 502]), "다른 계정: 내 홈의 앱은 나만 쓴다")
    }

    /// 2026-11-13 (#226, 리뷰 install-update-F-3): 제거·자기 정리 때 고르는 대체 입력 소스는 선택 가능한 키보드 입력 소스여야 한다.
    /// 이 Mac(macOS 27.2) 실측: '우리 것 아님·켜짐·ASCII 가능' 조건에 ABC 자판 1개와 문자 팔레트 3개(이모지·기호, 길게 누르기, 받아쓰기)가 걸렸다.
    /// 팔레트를 고르면 선택은 성공해도 키보드 입력 소스는 그대로라 제거가 멈췄다. 목록 순서는 시스템이 정하므로 팔레트가 먼저 오는 목록으로 본다.
    private static func fallbackSourceChecks(_ check: (Bool, String) -> Void) {
        typealias Snapshot = RemovalObservation.InputSourceSnapshot
        let keyboard = kTISCategoryKeyboardInputSource as String
        func source(_ id: String, category: String = kTISCategoryKeyboardInputSource as String, type: String = kTISTypeKeyboardLayout as String,
                    enabled: Bool? = true, ascii: Bool? = true, selectable: Bool? = true, bundle: String? = nil) -> Snapshot {
            Snapshot(id: id, bundleID: bundle, type: type, enabled: enabled, selected: false,
                     category: category, asciiCapable: ascii, selectCapable: selectable)
        }
        let palette = source("com.apple.CharacterPaletteIM", category: kTISCategoryPaletteInputSource as String, type: kTISTypeCharacterPalette as String)
        let pressAndHold = source("com.apple.PressAndHold", category: kTISCategoryPaletteInputSource as String, type: kTISTypeCharacterPalette as String)
        let abc = source("com.apple.keylayout.ABC")
        func pick(_ list: [Snapshot]) -> String? { RemovalObservation.fallbackIndex(list).flatMap { list[$0].id } }
        check(pick([palette, pressAndHold, abc]) == "com.apple.keylayout.ABC", "대체 입력 소스: 팔레트가 먼저 와도 키보드 자판을 고름")
        check(pick([palette, pressAndHold]) == nil, "대체 입력 소스: 팔레트뿐이면 고르지 않음(실패로 알림)")
        let ours = source(RemovalObservation.imeID + ".korean", type: kTISTypeKeyboardInputMode as String, bundle: RemovalObservation.imeID)
        check(pick([ours, abc]) == "com.apple.keylayout.ABC", "대체 입력 소스: 우리 입력기는 제외")
        check(pick([source("com.apple.keylayout.US", enabled: false), abc]) == "com.apple.keylayout.ABC", "대체 입력 소스: 꺼진 자판 제외")
        check(pick([source("com.apple.keylayout.2SetHangul", ascii: false), abc]) == "com.apple.keylayout.ABC", "대체 입력 소스: ASCII 불가 제외")
        check(pick([source("com.apple.keylayout.Hidden", selectable: false), abc]) == "com.apple.keylayout.ABC", "대체 입력 소스: 선택 불가 제외")
        check(pick([source("com.apple.keylayout.Unknown", ascii: nil), source("x", enabled: nil)]) == nil, "대체 입력 소스: 속성을 못 읽으면 제외")
        let romaji = source("com.apple.inputmethod.Kotoeri.RomajiTyping.Roman", type: kTISTypeKeyboardInputMode as String, bundle: "com.apple.inputmethod.Kotoeri")
        check(pick([palette, romaji, abc]) == "com.apple.keylayout.ABC", "대체 입력 소스: 자판이 있으면 다른 입력기 모드보다 자판")
        check(pick([palette, romaji]) == romaji.id, "대체 입력 소스: 자판이 없으면 선택 가능한 다른 입력기의 영문 모드")
        check(keyboard == "TISCategoryKeyboardInputSource", "대체 입력 소스: 범주 상수")
    }

    private static func fileAndPreferenceChecks(_ check: (Bool, String) -> Void) {
        let fm = FileManager.default
        // 2026-11-13 (#226, 리뷰 install-update-F-5): 저장소의 `.tmp` 대신 링크를 푼 시스템 임시 폴더를 쓴다.
        guard let root = resolvedTemporaryRoot("HaneulRemovalTests") else { check(false, "임시 폴더 경로를 풀지 못함"); return }
        let id = "com.hyunjincho.inputmethod.haneul"
        let trust: (URL) -> Bool = { _ in true } // OS 서명만 대체. 제품 ID/path/inode/삭제는 실제 함수.
        func fixture(_ name: String, identifier: String = "com.hyunjincho.inputmethod.haneul") throws -> URL {
            let url = root.appendingPathComponent(name)
            try fm.createDirectory(at: url.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
            let data = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": identifier], format: .xml, options: 0)
            try data.write(to: url.appendingPathComponent("Contents/Info.plist"))
            try Data("keep executable bytes".utf8).write(to: url.appendingPathComponent("Contents/MacOS/HaneulKeyboardIM"))
            return url
        }
        func contents(_ url: URL) throws -> [Data] {
            try ["Contents/Info.plist", "Contents/MacOS/HaneulKeyboardIM"].map {
                try Data(contentsOf: url.appendingPathComponent($0))
            }
        }
        defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path); try? fm.removeItem(at: root) }
        do {
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            let absent = root.appendingPathComponent("absent.app")
            check(RemovalObservation.capture(absent, identifier: id, trust: trust).1 == .alreadyAbsent, "파일: 이미 없는 번들은 정상 목표")
            let broken = root.appendingPathComponent("no-info.app"); try fm.createDirectory(at: broken, withIntermediateDirectories: true)
            check(!RemovalObservation.capture(broken, identifier: id, trust: trust).1.reachedGoal, "파일: Info 읽기 실패를 없음으로 취급하지 않음")
            let foreign = try fixture("foreign.app", identifier: "other.product")
            check(!RemovalObservation.capture(foreign, identifier: id, trust: trust).1.reachedGoal && fm.fileExists(atPath: foreign.path), "파일: 다른 제품 ID 보존")
            let owned = try fixture("owned.app")
            let (initialTarget, initialState) = RemovalObservation.capture(owned, identifier: id, trust: trust)
            guard let captured = initialTarget else { check(false, "파일 fixture 확인: \(initialState.text)"); return }
            check(!RemovalObservation.capture(owned, identifier: id, trust: { _ in false }).1.reachedGoal, "파일: 손상 서명/다른 Team 차단")
            let link = root.appendingPathComponent("link.app"); try fm.createSymbolicLink(at: link, withDestinationURL: owned)
            check(!RemovalObservation.capture(link, identifier: id, trust: trust).1.reachedGoal, "파일: 번들 symlink 차단")
            let dangling = root.appendingPathComponent("dangling.app"); try fm.createSymbolicLink(at: dangling, withDestinationURL: absent)
            check(RemovalObservation.absence(at: dangling) != .alreadyAbsent, "파일: 깨진 링크도 존재로 취급")
            let parent = root.appendingPathComponent("parent-link"); try fm.createSymbolicLink(at: parent, withDestinationURL: root)
            check(!RemovalObservation.capture(parent.appendingPathComponent("owned.app"), identifier: id, trust: trust).1.reachedGoal, "파일: 조상 symlink 차단")
            try fm.moveItem(at: owned, to: root.appendingPathComponent("original.app")); _ = try fixture("owned.app")
            check(!RemovalObservation.remove(captured, trust: trust).reachedGoal && fm.fileExists(atPath: owned.path), "파일: 같은 경로의 교체된 inode를 지우지 않음")
            let swappedAdmin = RemovalAdminScript(target: captured, team: RemovalCommand.officialTeam)
            let task = Process(); task.executableURL = URL(fileURLWithPath: "/bin/bash"); task.arguments = ["-c", swappedAdmin.shellCommand()]
            task.standardOutput = FileHandle.nullDevice; task.standardError = FileHandle.nullDevice
            try task.run(); task.waitUntilExit()
            check(task.terminationStatus == 75 && fm.fileExists(atPath: owned.path), "관리자: 인증 후 실행기의 inode 재검증이 대상 교체 차단")
            let fresh = RemovalObservation.capture(owned, identifier: id, trust: trust).0!
            var unexpectedAdmin = false
            check(RemovalObservation.remove(fresh, admin: { _ in unexpectedAdmin = true }, trust: trust) == .removed && RemovalObservation.absence(at: owned) == .alreadyAbsent, "파일: 삭제 호출 뒤 실제 부재 재확인")
            check(!unexpectedAdmin, "파일: 일반 권한으로 지울 수 있으면 관리자 요청 없음")
            let denied = try fixture("denied.app")
            let protected = RemovalObservation.capture(denied, identifier: id, trust: trust).0!
            let originalContents = try contents(denied)
            try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: root.path)
            let failure = RemovalObservation.remove(protected, trust: trust)
            check(!failure.reachedGoal && fm.fileExists(atPath: denied.path), "파일: 실제 권한 거부를 실패로 보고")
            check((try? contents(denied)) == originalContents, "권한 거부: 폴더뿐 아니라 Info와 실행 파일 바이트도 보존")
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)

            let ioFailure = try fixture("io-failure.app")
            let ioTarget = RemovalObservation.capture(ioFailure, identifier: id, trust: trust).0!
            let beforeIO = try contents(ioFailure)
            var retriedWithAdmin = false
            let ioResult = RemovalObservation.remove(ioTarget, admin: { _ in retriedWithAdmin = true }, trust: trust,
                removeItem: { _ in throw NSError(domain: NSPOSIXErrorDomain, code: Int(EIO)) })
            check(!ioResult.reachedGoal && !retriedWithAdmin, "삭제 시작 후 I/O 오류: 관리자 재시도로 넘어가지 않음")
            check((try? contents(ioFailure)) == beforeIO, "삭제 호출 실패를 관리자 취소/성공으로 숨기지 않음")

            // 2026-10-12 #90: removeItem 실패 뒤 관리자 요청은 이미 번들 내용을 지울 수 있다.
            // 상위 폴더와 내부 디렉터리 각각의 권한 거부에서, 인증 전에 내용을 보존한다.
            for internalDenial in [false, true] {
                for scenario in ["cancel", "admin-failed", "admin-mixed", "admin-no-op", "admin-success"] {
                    let app = try fixture("permission-\(internalDenial)-\(scenario).app")
                    let target = RemovalObservation.capture(app, identifier: id, trust: trust).0!
                    let before = try contents(app)
                    let restricted = internalDenial ? app.appendingPathComponent("Contents/MacOS") : root
                    try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: restricted.path)
                    defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: restricted.path) }
                    if scenario == "cancel" {
                        let noAdmin = RemovalObservation.remove(target, trust: trust)
                        check(!noAdmin.reachedGoal && (try? contents(app)) == before,
                              "관리자 없는 자동 정리: 부모/내부 권한 거부 시 번들 내용 보존")
                    }
                    var adminCalls = 0
                    var sameTargetAtAdmin = false
                    var intactAtAdmin = false
                    let result = RemovalObservation.remove(target, admin: { received in
                        adminCalls += 1
                        sameTargetAtAdmin = received.fileNumber == target.fileNumber && received.device == target.device
                        intactAtAdmin = (try? contents(app)) == before
                        if scenario == "cancel" { throw RemovalCancelled() }
                        if scenario == "admin-mixed" { throw RemovalAppNeedsFinder() }
                        if scenario == "admin-failed" { throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteNoPermissionError) }
                        if scenario == "admin-success" {
                            // 실제 인증창 대신 임시 폴더의 권한만 복구해 승인 후 삭제를 실행한다.
                            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: restricted.path)
                            try fm.removeItem(at: received.url)
                        }
                    }, trust: trust)
                    let label = "권한 거부 \(internalDenial ? "내부" : "부모")/\(scenario)"
                    check(adminCalls == 1, "\(label): 삭제를 시도하기 전에 관리자 경로 선택")
                    check(sameTargetAtAdmin, "\(label): 처음 검증한 대상만 관리자에게 전달")
                    check(intactAtAdmin, "\(label): 관리자 요청 시점에 번들 전체 보존")
                    if scenario == "admin-success" {
                        check(result == .removed && RemovalObservation.absence(at: app) == .alreadyAbsent, "\(label): 승인 후 부재 확인")
                    } else {
                        check(!result.reachedGoal && (try? contents(app)) == before, "\(label): 실패/취소 시 내부 파일 보존")
                        let recaptured = RemovalObservation.capture(app, identifier: id, trust: trust).0
                        check(recaptured?.fileNumber == target.fileNumber, "\(label): 서명 검사의 입력과 재시도 대상 보존")
                        if scenario == "cancel" {
                            if case .cancelled = result { check(true, "\(label): 취소로 보고") }
                            else { check(false, "\(label): 취소로 보고") }
                        }
                        // 2026-12-31 (#345): 다시 시도해도 멈추는 까닭은 실패가 아니라 사용자가 할 일로 보고한다.
                        check((result == .appNeedsFinder) == (scenario == "admin-mixed"), "\(label): 할 일인지 실패인지 — \(result.text)")
                        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: restricted.path)
                        check(RemovalObservation.remove(target, trust: trust) == .removed, "\(label): 같은 대상으로 제거 재시도 성공")
                    }
                }
            }
            // 2026-12-30 (#316, 리뷰 2): 암호가 필요한지는 지우기 전에 정해진다. 그 판단은 실제로 지워지는지와 같아야 하고, 아무것도 바꾸지 않아야 한다.
            for scenario in ["보통", "부모 폴더 권한", "안쪽 폴더 권한", "앱 잠금", "안쪽 파일 잠금"] {
                let place = root.appendingPathComponent("judge-\(scenario)"); try fm.createDirectory(at: place, withIntermediateDirectories: true)
                let app = try fixture("judge-\(scenario)/HaneulKeyboard.app")
                let before = try contents(app)
                let inner = app.appendingPathComponent("Contents/MacOS"), file = inner.appendingPathComponent("HaneulKeyboardIM")
                switch scenario {
                case "부모 폴더 권한": try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: place.path)
                case "안쪽 폴더 권한": try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: inner.path)
                case "앱 잠금": try fm.setAttributes([.immutable: true], ofItemAtPath: app.path)
                case "안쪽 파일 잠금": try fm.setAttributes([.immutable: true], ofItemAtPath: file.path)
                default: break
                }
                let judged = RemovalObservation.canRemoveWithoutAdmin(app)
                check((try? contents(app)) == before, "지울 수 있는지 보기(\(scenario)): 아무것도 바꾸지 않음")
                let removed = (try? fm.removeItem(at: app)) != nil
                check(judged == removed && judged == (scenario == "보통"), "지울 수 있는지 보기(\(scenario)): 실제 삭제와 같은 판단 — 판단 \(judged), 실제 \(removed)")
                for url in [app, file] { try? fm.setAttributes([.immutable: false], ofItemAtPath: url.path) }
                for url in [place, inner] { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path) }
            }
            // 사본이 둘이면 암호가 필요한 것부터 지운다. 나머지 차례(현재 실행본이 맨 뒤)는 그대로다.
            let copies = ["/Applications/A.app", "/Applications/B.app", "/Users/x/Applications/C.app"].map { RemovalTarget(url: URL(fileURLWithPath: $0), identifier: id, fileNumber: 1, device: 1) }
            func order(locked: Set<String>) -> ([String], Bool) {
                let plan = RemovalObservation.removalOrder(copies, removableNow: { !locked.contains($0.lastPathComponent) })
                return (plan.targets.map(\.url.lastPathComponent), plan.needsPassword)
            }
            check(order(locked: []) == (["A.app", "B.app", "C.app"], false), "앱 사본의 차례: 모두 바로 지울 수 있으면 그대로")
            check(order(locked: ["C.app"]) == (["C.app", "A.app", "B.app"], true), "앱 사본의 차례: 암호가 필요한 것이 먼저")
            check(order(locked: ["B.app", "C.app"]) == (["B.app", "C.app", "A.app"], true), "앱 사본의 차례: 암호가 필요한 것끼리는 원래 차례")
            let outside = root.appendingPathComponent("external"); try fm.createDirectory(at: outside, withIntermediateDirectories: true)
            let sentinel = outside.appendingPathComponent("HaneulKeyboard/sentinel"); try fm.createDirectory(at: sentinel.deletingLastPathComponent(), withIntermediateDirectories: true); try Data("keep".utf8).write(to: sentinel)
            let linkedBundle = try fixture("internal-link.app")
            try fm.createSymbolicLink(at: linkedBundle.appendingPathComponent("Contents/external-link"), withDestinationURL: outside)
            let linkedTarget = RemovalObservation.capture(linkedBundle, identifier: id, trust: trust).0!
            try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: outside.path)
            var linkAdmin = false
            let linkResult = RemovalObservation.remove(linkedTarget, admin: { _ in linkAdmin = true }, trust: trust)
            check(linkResult == .removed && !linkAdmin, "번들 내부 링크: 바깥 폴더 권한을 따라 관리자 요청하지 않음")
            check((try? Data(contentsOf: sentinel)) == Data("keep".utf8), "번들 내부 링크: 외부 파일 내용 보존")
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: outside.path)
            let supportLink = root.appendingPathComponent("Application Support"); try fm.createSymbolicLink(at: supportLink, withDestinationURL: outside)
            let suite = TestPreferenceDomains.removal[0]
            let domains = TestPreferenceDomains.removal
            domains.forEach(TestPreferenceDomains.clear)
            defer { domains.forEach(TestPreferenceDomains.clear) }
            let guarded = RemovalObservation.clearProductSettings(mainDomain: domains[0], inputDomain: domains[1], globalDomain: domains[2], supportURL: supportLink.appendingPathComponent("HaneulKeyboard"))
            check(!guarded.reachedGoal && fm.fileExists(atPath: sentinel.path), "설정: 부모 symlink 바깥 파일 보존")
            for name in domains { let defaults = UserDefaults(suiteName: name)!; defaults.set(["fixture"], forKey: "haneul.personalDict.force"); defaults.set(1, forKey: "haneul.fixture.v2"); defaults.synchronize() }
            let global = UserDefaults(suiteName: domains[2])!; global.set("preserve", forKey: "other.setting"); global.synchronize()
            let support = root.appendingPathComponent("settings"); try fm.createDirectory(at: support, withIntermediateDirectories: true); try Data("legacy".utf8).write(to: support.appendingPathComponent("old-data"))
            // 2026-12-30 (#316, 리뷰 2): 암호 창 앞에서는 읽기만 해 본다. 정리할 수 없는 상태는 지울 때와 같은 이유로 돌려준다.
            let inspected = RemovalObservation.clearProductSettings(mainDomain: domains[0], inputDomain: domains[1], globalDomain: domains[2], supportURL: support, inspectOnly: true)
            func checkSettingsIntact(_ label: String) {
                check(fm.fileExists(atPath: support.appendingPathComponent("old-data").path), "\(label): 옛 폴더를 지우지 않음")
                for (index, name) in domains.enumerated() {
                    guard case .success(let stored) = RemovalObservation.storedPreferences(name) else { check(false, "\(label): 설정을 다시 읽기"); continue }
                    check(stored.count == (index == 2 ? 3 : 2) && stored["haneul.personalDict.force"] as? [String] == ["fixture"], "\(label): 개인 사전과 설정을 지우지 않음 — \(name)")
                }
            }
            check(inspected == .verified, "설정을 읽기만 할 때: 정리할 수 있음 — \(inspected.text)")
            checkSettingsIntact("설정을 읽기만 할 때")
            check(RemovalObservation.clearProductSettings(mainDomain: domains[0], inputDomain: domains[1], globalDomain: domains[2], supportURL: supportLink.appendingPathComponent("HaneulKeyboard"), inspectOnly: true) == guarded,
                  "설정을 읽기만 할 때: 정리할 수 없는 까닭은 지울 때와 같음")
            // 2026-12-30 (#316, 리뷰 2): 암호를 넣었는데도 하나도 지우지 못하고 멈춘 경우. 실제 파일과 시험용 설정으로 끝까지 돌린다. 무엇 때문에 멈췄는지는 가리지 않는다.
            let refusedFolder = root.appendingPathComponent("refused"); try fm.createDirectory(at: refusedFolder, withIntermediateDirectories: true)
            let refusedApp = try fixture("refused/HaneulKeyboard.app"), beforeRefusal = try contents(refusedApp)
            let refusedTarget = RemovalObservation.capture(refusedApp, identifier: id, trust: trust).0!
            try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: refusedFolder.path)
            var passwordPrompts = 0, loginItem = true
            let refused = UninstallOutcome(report: RemovalSequence.run(mode: .wholeProduct, operations: .init(
                prepare: { .verified }, secureInput: { .verified }, stopProcesses: { .alreadyAbsent },
                removeInputMethods: { [RemovalStep(id: "ime", title: "사용자 입력기", state: .removed)] },
                verifyInputMethods: { [RemovalStep(id: "ime", title: "파일 부재 재확인", state: .alreadyAbsent)] },
                unregister: { .removed }, observeInputSources: { .verified },
                clearSettings: { RemovalObservation.clearProductSettings(mainDomain: domains[0], inputDomain: domains[1], globalDomain: domains[2], supportURL: support) },
                removeMainApps: { RemovalObservation.remove(refusedTarget, admin: { _ in passwordPrompts += 1; throw CocoaError(.fileWriteUnknown) }, trust: trust) },
                releaseLoginItem: { loginItem = false }, restoreLoginItem: { loginItem = true },
                mainAppNeedsPassword: { RemovalObservation.removalOrder([refusedTarget]).needsPassword },
                inspectSettings: { RemovalObservation.clearProductSettings(mainDomain: domains[0], inputDomain: domains[1], globalDomain: domains[2], supportURL: support, inspectOnly: true) })))
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: refusedFolder.path)
            check(passwordPrompts == 1 && (try? contents(refusedApp)) == beforeRefusal && loginItem, "암호를 넣었는데 지우지 못함: 앱과 로그인 항목이 그대로")
            checkSettingsIntact("암호를 넣었는데 지우지 못함")
            check(!refused.removedMainApp && refused.message == "입력기는 지웠지만 앱과 개인 사전은 남겨 뒀어요.\n이 앱에서 다시 시도해 주세요.", "암호를 넣었는데 지우지 못함: 결과 문장 — \(refused.message)")
            let cleared = RemovalObservation.clearProductSettings(mainDomain: domains[0], inputDomain: domains[1], globalDomain: domains[2], supportURL: support)
            check(cleared.reachedGoal && RemovalObservation.absence(at: support) == .alreadyAbsent, "설정: 실제 독립 도메인/옛 폴더 정리·재조회")
            if case .success(let remaining) = RemovalObservation.storedPreferences(domains[2]) {
                check(remaining.count == 1 && remaining["other.setting"] as? String == "preserve", "설정: 점·숫자를 포함한 모든 haneul.* 제거, 다른 키 보존")
            } else { check(false, "설정: 별도 프로세스 재조회") }
            check(RemovalObservation.clearProductSettings(mainDomain: domains[0], inputDomain: domains[1], globalDomain: domains[2], supportURL: support) == .alreadyAbsent, "설정: 빈/없는 도메인·폴더의 재시도 정상")
            let badPreferences = root.appendingPathComponent("bad-preferences"); try fm.createDirectory(at: badPreferences, withIntermediateDirectories: true)
            let badDomain = domains[0] + ".bad"
            try Data("broken plist".utf8).write(to: badPreferences.appendingPathComponent(badDomain + ".plist"))
            if case .failure = RemovalObservation.storedPreferences(badDomain, preferencesDirectory: badPreferences) { check(true, "설정: 손상 plist를 이미 없음으로 오판하지 않음") }
            else { check(false, "설정: 손상 plist를 이미 없음으로 오판하지 않음") }
            check(RemovalObservation.unregister([absent], identifier: suite) == .alreadyAbsent, "등록: 미등록 경로는 조회로 부재 확인, exit1을 임의 성공 처리하지 않음")
        } catch { check(false, "임시 파일/설정 검사 준비: \(error)") }
    }
}
