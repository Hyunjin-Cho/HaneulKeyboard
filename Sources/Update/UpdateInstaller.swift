import AppKit
import OnePercent

/// 「새 버전 설치」를 누른 뒤의 일. 내려받기부터 새 앱을 여는 것까지 OnePercent가 하고, 여기서는 이 앱이 확실히 꺼지게 한다.
///
/// 2026-12-30 (#286, 리뷰 1): 창에 시트(응원하기·단어 제안·앱 추가)가 붙어 있으면 AppKit이 종료를 조용히 거절하고 돌아온다(#252와 같은 원인).
/// 그러면 옛 앱이 새 앱과 함께 남는다. 시트가 종료를 막지 않게 풀고 끝낸다(시트는 AppKit이 닫는다).
/// 2026-12-30 (#305): OnePercent는 새 앱을 열기 **전에** `willRelaunch`를 부른다. 여는 사이에 시트가 또 열릴 수 있어, 거절되면 다시 풀고 끝내 본다.
@MainActor
final class UpdateInstaller {
    /// 이 앱을 끝내는 손. 시험이 바꿔 끼운다. 제품은 늘 `live`다.
    struct Actions {
        var releaseSheets: @MainActor () -> Void
        var terminate: @MainActor () -> Void
        var pause: @MainActor () async -> Void

        static var live: Actions {
            Actions(
                // 시트 위에 뜬 시트도 `NSApp.windows`에 든 창(아래 시트)의 `attachedSheet`라, 창마다 한 겹씩 풀면 모두 풀린다.
                releaseSheets: { for window in NSApp.windows { window.attachedSheet?.preventsApplicationTerminationWhenModal = false } },
                terminate: { NSApp.terminate(nil) },
                pause: { try? await Task.sleep(for: .seconds(2)) })
        }
    }

    /// 다시 끝내 보는 횟수. 2초 간격이라 1분쯤이다. 그 뒤에는 화면의 `메뉴바 앱 종료`로 직접 끌 수 있다.
    static let quitRetryLimit = 30

    private let updater: OnePercentUpdater
    private let gate: ProductOperationGate
    private let actions: Actions
    /// 종료가 거절됐을 때 다시 끝내 보는 작업.
    private(set) var quitRetry: Task<Void, Never>?

    init(updater: OnePercentUpdater, gate: ProductOperationGate, actions: Actions = .live) {
        self.updater = updater
        self.gate = gate
        self.actions = actions
        updater.willRelaunch = { actions.releaseSheets() }
    }

    func install() async {
        await updater.installAvailableUpdate()
        // 여기까지 왔으면 이 앱은 아직 떠 있다. 새 앱을 열지 못했으면 끝내지 않는다(메뉴바 앱이 설명 없이 사라지지 않게).
        guard updater.lastError == .quitCancelled, quitRetry == nil else { return }
        haneulLog("HaneulKeyboard: quit after update was refused — retrying")
        quitRetry = Task { [gate, actions] in
            for attempt in 0...Self.quitRetryLimit {
                if attempt > 0 { await actions.pause() }
                // 그사이 사용자가 시작한 설치·제거는 끊지 않는다. 끝난 뒤 다음 차례에 끝낸다.
                guard gate.operation == nil else { continue }
                actions.releaseSheets()
                actions.terminate()
            }
        }
    }
}
