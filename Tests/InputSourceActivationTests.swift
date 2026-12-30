import Foundation

/// 2026-12-30 (#330): 입력 소스가 정말 켜졌는지와, 켜 달라고 하고 답을 기다리는 흐름.
/// macOS 자리에는 실측한 대로 답하는 가짜를 둔다. 실제 입력 소스와 시스템 설정은 건드리지 않는다.
@MainActor enum InputSourceActivationTests {
    typealias Source = InputSourceActivation.Source
    static let method = IMEInstaller.imeBundleID, mode = InputSwitcher.koreanModeID

    static func run(_ check: (Bool, String) -> Void) async {
        resolving(check)
        await turningOn(check)
        await refreshing(check)
        wiring(check)
    }

    private static func resolving(_ check: (Bool, String) -> Void) {
        func state(_ sources: [Source]) -> InputSourceActivation { .resolve(sources, inputMethodID: method, modeID: mode) }
        func parent(_ on: Bool?) -> Source { Source(id: method, enabled: on) }
        func child(_ on: Bool?) -> Source { Source(id: mode, enabled: on) }
        check(state([]) == .notRegistered, "입력 소스: 목록에 없으면 등록 안 됨")
        check(state([parent(true), child(true)]) == .ready, "입력 소스: 입력기와 모드가 둘 다 켜져야 준비됨")
        // macOS 27.3.1 실측: 처음 설치한 직후와 시스템 설정에서 뺀 뒤가 모두 이 모양이다.
        check(state([parent(false), child(true)]) == .inputMethodOff, "입력 소스: 모드에 켜짐이 남아 있어도 입력기가 꺼졌으면 꺼진 것")
        check(state([child(true), parent(false)]) == .inputMethodOff, "입력 소스: 목록의 순서와 상관없음")
        check(state([parent(false), child(false)]) == .inputMethodOff, "입력 소스: 둘 다 꺼짐")
        check(state([parent(true), child(false)]) == .modeOff, "입력 소스: 모드만 꺼짐")
        check(state([parent(true)]) == .modeOff, "입력 소스: 모드 줄이 없으면 고를 수 없음")
        check(state([parent(nil), child(true)]) == .inputMethodOff, "입력 소스: 입력기 표시를 못 읽으면 켜졌다고 하지 않음")
        check(state([parent(true), child(nil)]) == .modeOff, "입력 소스: 모드 표시를 못 읽으면 켜졌다고 하지 않음")
        check(state([child(true)]) == .ready, "입력 소스: 입력기 줄이 없으면 모드로 판단")
        check(state([parent(false), parent(true), child(true)]) == .ready, "입력 소스: 같은 줄이 겹쳐 있으면 하나라도 켜진 것을 믿음")
        check(state([parent(true), Source(id: method + ".other", enabled: true)]) == .modeOff, "입력 소스: 다른 모드가 켜진 것은 세지 않음")

        typealias A = InputSourceActivation
        check(A.inputMethodOff.target(requestedByUser: true) == .inputMethod, "입력 소스 켜기: 입력기가 꺼졌으면 입력기 하나만")
        check(A.inputMethodOff.target(requestedByUser: false) == nil, "입력 소스 켜기: 앱을 켤 때는 꺼진 입력기를 켜 달라고 하지 않음")
        check(A.modeOff.target(requestedByUser: true) == .mode && A.modeOff.target(requestedByUser: false) == .mode, "입력 소스 켜기: 모드만 꺼졌으면 모드만")
        check([A.ready, .notRegistered].allSatisfy { $0.target(requestedByUser: true) == nil && $0.target(requestedByUser: false) == nil },
              "입력 소스 켜기: 켜졌거나 등록되지 않았으면 부르지 않음")
    }

    /// 켜 달라고 하면 시스템 설정이 앞으로 나와 묻고, 허용해야 켜지는 macOS.
    @MainActor private final class FakeMac {
        var parentOn: Bool, childOn: Bool, registered = true
        /// 시스템 설정이 키보드 화면으로 떠 있으면 창만 앞으로 오고 묻지 않는다(실측).
        var settingsOnKeyboardPane = false
        /// 물은 뒤 몇 번째 확인에서 무엇을 하는가.
        var script: [Int: () -> Void] = [:]
        var opensSettings = true
        /// 이어서 부르면 창은 하나만 뜨고, 어느 쪽을 물을지는 그때그때 다르다(27.3.1 실측). false면 나중에 부른 것을 묻는다.
        var firstRequestWins = true
        /// 입력기를 허용하면 모드까지 켜지는가. 27.3.1은 그렇다. 다른 판은 확인하지 못했다.
        var inputMethodBringsMode = true
        private(set) var settingsInFront = false
        private(set) var asking: InputSourceActivation.Target?
        private(set) var log: [String] = []
        private(set) var ticks = 0

        init(parentOn: Bool = false, childOn: Bool = true) { self.parentOn = parentOn; self.childOn = childOn }

        func answer(allow: Bool) {
            guard let asked = asking else { return }
            asking = nil
            guard allow else { return }
            // 모드를 묻는 창에서 허용하면 모드만 켠다. 꺼진 입력기는 그대로다(실측).
            if asked == .inputMethod { parentOn = true; childOn = childOn || inputMethodBringsMode } else { childOn = true }
        }
        func leaveSettings() { settingsInFront = false }
        func returnToSettings() { settingsInFront = true }

        var operations: IMEInstaller.InputSourceOperations {
            .init(activation: { [self] in
                      registered ? .resolve([Source(id: method, enabled: parentOn), Source(id: mode, enabled: childOn)], inputMethodID: method, modeID: mode) : .notRegistered
                  },
                  quitSettings: { [self] in log.append("설정 끄기"); settingsOnKeyboardPane = false; settingsInFront = false },
                  enable: { [self] target in
                      log.append(target == .inputMethod ? "입력기" : "모드")
                      guard opensSettings else { return }
                      settingsInFront = true
                      if asking != nil { if !firstRequestWins { asking = target } }
                      else if !settingsOnKeyboardPane { asking = target; settingsOnKeyboardPane = true }
                  },
                  settingsInFront: { [self] in settingsInFront },
                  refreshMenu: { [self] in log.append("메뉴 갱신") },
                  sleep: { [self] _ in ticks += 1; script[ticks]?() })
        }
    }

    private static func turningOn(_ check: (Bool, String) -> Void) async {
        typealias Wait = InputSourceEnableWait
        func turnOn(_ mac: FakeMac, byUser: Bool = true) async -> Bool? { try? await IMEInstaller.turnOnInputSource(mac.operations, requestedByUser: byUser) }
        let once = ["설정 끄기", "입력기"]

        for firstWins in [true, false] {
            let allowed = FakeMac(); allowed.firstRequestWins = firstWins; allowed.script = [9: { allowed.answer(allow: true) }]
            check(await turnOn(allowed) == true && allowed.log == once + ["메뉴 갱신"] && allowed.ticks == 9,
                  "처음 설치: 입력기만 한 번 묻고, 허용하면 바로 켜진 것으로 봄(먼저 부른 것을 \(firstWins ? "묻는" : "버리는") macOS)")
        }

        let both = FakeMac(childOn: false); both.inputMethodBringsMode = false
        both.script = [4: { both.answer(allow: true) }, 12: { both.answer(allow: true) }]
        check(await turnOn(both) == true && both.log == ["설정 끄기", "입력기", "설정 끄기", "모드", "메뉴 갱신"] && both.ticks == 12,
              "입력기를 허용한 뒤에도 모드가 꺼져 있으면 그때 모드를 물음 — \(both.log)")

        let open = FakeMac(); open.settingsOnKeyboardPane = true; open.script = [3: { open.answer(allow: true) }]
        check(await turnOn(open) == true, "처음 설치: 시스템 설정이 키보드 화면으로 떠 있어도 묻는 창이 뜸")

        let on = FakeMac(parentOn: true)
        check(await turnOn(on) == true && on.log.isEmpty && on.ticks == 0, "이미 켜져 있으면 아무것도 부르지 않음(목록에 줄이 쌓이지 않게)")

        let refused = FakeMac(); refused.script = [4: { refused.answer(allow: false) }, 6: { refused.leaveSettings() }]
        check(await turnOn(refused) == false && refused.log == once && refused.ticks == 6 + Wait.leaveLimit,
              "허용하지 않고 시스템 설정을 떠나면 곧 멈춤. 다시 조르지 않음")

        let staying = FakeMac(); staying.script = [4: { staying.answer(allow: false) }]
        check(await turnOn(staying) == false && staying.log == once && staying.ticks == Wait.answerLimit, "허용하지 않고 그대로 두면 정한 시간까지만 기다림")

        let quick = FakeMac(); quick.script = [5: { quick.leaveSettings() }, 7: { quick.answer(allow: true) }]
        check(await turnOn(quick) == true, "허용하자마자 다른 앱으로 가도, 늦게 바뀐 표시를 놓치지 않음")

        let wandering = FakeMac()
        // 떠나 있던 시간을 더하면 한도를 넘지만, 한 번 한 번은 짧다.
        wandering.script = [5: { wandering.leaveSettings() }, 10: { wandering.returnToSettings() }, 12: { wandering.leaveSettings() },
                            17: { wandering.returnToSettings() }, 30: { wandering.answer(allow: true) }]
        check(await turnOn(wandering) == true && wandering.ticks == 30, "잠깐 다른 창을 보고 돌아오면 이어서 기다림")

        let silent = FakeMac(); silent.opensSettings = false
        check(await turnOn(silent) == false && silent.ticks == Wait.openLimit, "시스템 설정이 뜨지 않으면 오래 붙잡지 않음")

        let direct = FakeMac(); direct.opensSettings = false; direct.script = [1: { direct.parentOn = true }]
        check(await turnOn(direct) == true && direct.ticks == 1, "묻지 않고 켜 주는 macOS에서는 바로 끝남")

        let modeOnly = FakeMac(parentOn: true, childOn: false); modeOnly.script = [2: { modeOnly.answer(allow: true) }]
        check(await turnOn(modeOnly) == true && modeOnly.log == ["설정 끄기", "모드", "메뉴 갱신"], "모드만 꺼져 있으면 모드만 켬")

        // 앱을 켤 때
        let launch = FakeMac()
        check(await turnOn(launch, byUser: false) == false && launch.log.isEmpty && launch.ticks == 0, "앱을 켤 때: 꺼진 입력기는 그대로 두고 꺼졌다고만 말함")
        let launchReady = FakeMac(parentOn: true)
        check(await turnOn(launchReady, byUser: false) == true && launchReady.log.isEmpty, "앱을 켤 때: 켜져 있으면 아무것도 부르지 않음")
        let launchMode = FakeMac(parentOn: true, childOn: false); launchMode.opensSettings = false; launchMode.script = [1: { launchMode.childOn = true }]
        check(await turnOn(launchMode, byUser: false) == true && launchMode.log == ["모드", "메뉴 갱신"], "앱을 켤 때: 모드만 꺼졌으면 예전처럼 켬. 시스템 설정은 끄지 않음")
        let launchStuck = FakeMac(parentOn: true, childOn: false)
        check(await turnOn(launchStuck, byUser: false) == false && launchStuck.ticks == Wait.launchLimit, "앱을 켤 때: 답을 기다리느라 붙잡지 않음")

        let unknown = FakeMac(); unknown.registered = false
        do { _ = try await IMEInstaller.turnOnInputSource(unknown.operations, requestedByUser: true); check(false, "등록되지 않았으면 오류") }
        catch IMEInstallError.tisRegistrationMissing { check(unknown.log.isEmpty, "등록되지 않았으면 켜 달라고 하지 않고 알림") }
        catch { check(false, "등록되지 않았을 때의 오류 종류: \(error)") }

        check(Wait.interval * Wait.openLimit <= .seconds(15) && Wait.interval * Wait.leaveLimit <= .seconds(2), "기다리는 시간: 창이 안 떴거나 떠났을 때는 짧음")
    }

    /// 2026-12-30 (#335): 입력 소스가 바뀌는 알림은 한꺼번에 여러 번 온다. 읽는 동안 온 것은 모아서 한 번만 더 읽는다.
    private static func refreshing(_ check: (Bool, String) -> Void) async {
        let work = LatestWork()
        var started = 0, finished = 0, overlapped = false
        func read() async {
            started += 1; overlapped = overlapped || started - finished > 1
            for _ in 0..<20 { await Task.yield() }
            finished += 1
        }
        /// 막혀도 시험이 멈추지 않게 정한 만큼만 기다린다.
        func wait(_ done: () -> Bool) async { for _ in 0..<2_000 where !done() { await Task.yield() } }
        for _ in 0..<25 { work.request { await read() } }
        await wait { finished == 1 }
        await wait { false }
        check(finished == 1 && started == 1, "상태 읽기: 한꺼번에 온 부탁은 한 번에 읽음 — \(started)번")
        work.request { await read() }
        await wait { started == 2 }
        for _ in 0..<25 { work.request { await read() } }   // 읽는 동안 온 부탁
        await wait { finished == 3 }
        await wait { false }
        check(finished == 3 && !overlapped, "상태 읽기: 읽는 동안 온 부탁은 끝난 뒤 한 번만 더 읽고, 겹치지 않음 — \(finished)번")
        work.request { await read() }
        await wait { finished == 4 }
        check(finished == 4, "상태 읽기: 다 끝난 뒤 부탁하면 다시 읽음")
        let core = (try? String(contentsOfFile: "Sources/App/AppCore.swift", encoding: .utf8)) ?? ""
        check(core.contains("statusRefresh.request { [weak self] in await self?.updateIMEStatus() }"), "알림이 올 때의 상태 읽기는 겹치지 않음")
    }

    /// macOS는 켜 달라고 할 때마다 창으로 묻는다. 앱을 켤 때 부르면 일부러 뺀 사람에게 로그인할 때마다 창이 뜬다.
    private static func wiring(_ check: (Bool, String) -> Void) {
        let core = (try? String(contentsOfFile: "Sources/App/AppCore.swift", encoding: .utf8)) ?? ""
        func body(_ signature: String) -> String {
            guard let start = core.range(of: signature), let end = core.range(of: "\n    }\n", range: start.upperBound..<core.endIndex) else { return "" }
            return String(core[start.upperBound..<end.lowerBound])
        }
        let launch = body("func ensureIMEActive() {"), button = body("func installIME() async -> Error? {"), menu = body("func reenableIME() async -> Error? {")
        check(launch.contains("installBundle(requestedByUser: false)") && launch.contains("activateInstalled(requestedByUser: false)") && !launch.contains("requestedByUser: true"),
              "앱을 켤 때는 켜 달라고 하지 않음")
        check(button.contains("installBundle(requestedByUser: true)") && menu.contains("activateInstalled(requestedByUser: true)"), "설치 버튼과 ‘다시 켜기’는 켜 달라고 함")
        let installer = (try? String(contentsOfFile: "Sources/Install/IMEInstaller.swift", encoding: .utf8)) ?? ""
        check(installer.components(separatedBy: "TISEnableInputSource(").count == 2, "켜 달라고 하는 자리는 한 곳뿐")
        check(installer.components(separatedBy: "kTISPropertyInputSourceIsEnabled").count == 1, "켜짐 표시를 따로 읽는 자리가 없음(판단은 `InputSourceActivation` 하나)")
    }
}
