import AppKit
import Foundation

/// 2026-12-30 (#286, 리뷰 1): 업데이트 뒤 새 앱을 열고 이 앱을 끝내는 마지막 단계.
/// 설정 창에 시트(응원하기·단어 제안·앱 추가)가 붙어 있으면 AppKit이 `NSApp.terminate`를 조용히 거절한다(#252와 같은 원인).
/// 실제 앱은 열거나 끝내지 않는다. 흐름은 바꿔 끼운 동작으로, AppKit의 거절은 이 시험 파일을 자식 프로세스로 띄워 본다.
@MainActor enum UpdateRelaunchTests {
    static let probeKey = "HANEUL_QUIT_PROBE"

    static func run(_ check: (Bool, String) -> Void) async {
        await flow(check)
        appKitProbe(check)
    }

    private static func flow(_ check: (Bool, String) -> Void) async {
        let target = URL(fileURLWithPath: "/fixture/HaneulKeyboard.app")
        let gate = ProductOperationGate()
        let defaults = TestPreferenceDomains.fresh(TestPreferenceDomains.updater)
        defer { TestPreferenceDomains.clear(TestPreferenceDomains.updater) }
        var events: [String] = []
        var updater = Updater(defaults: defaults, operationGate: gate)
        var pauses = 0
        var actions = Updater.RelaunchActions(
            open: { events.append("open:\($0.lastPathComponent)") },
            releaseSheets: { events.append("sheets") },
            terminate: { events.append("quit") },
            pause: { pauses += 1; events.append("pause") })

        // 바꿔 끼운 종료는 늘 돌아온다(= 거절). 실제로 받아들여지면 돌아오지 않는다.
        try? await updater.relaunch(at: target, actions: actions)
        check(Array(events.prefix(3)) == ["open:HaneulKeyboard.app", "sheets", "quit"], "재실행: 새 앱을 연 뒤 시트를 풀고 끝냄 \(events.prefix(3))")
        check(updater.phase == .upToDate, "재실행: 종료가 거절되면 '설치 중'을 풂")
        await updater.quitRetry?.value
        check(Array(events.dropFirst(3).prefix(3)) == ["pause", "sheets", "quit"], "재실행: 거절되면 잠시 뒤 시트를 다시 풀고 끝내 봄 \(events.prefix(6))")
        check(pauses == Updater.quitRetryLimit && events.filter { $0 == "quit" }.count == Updater.quitRetryLimit + 1,
              "재실행: 다시 끝내 보는 횟수에 끝이 있음")

        // 그사이 사용자가 시작한 작업(제거·설치)은 끊지 않는다. 끝난 뒤에 끝낸다.
        events = []
        pauses = 0
        updater = Updater(defaults: defaults, operationGate: gate)
        var token: UUID?
        actions.pause = {
            pauses += 1
            events.append("pause")
            if pauses == 1 { token = gate.begin(.removingProduct) }
            if pauses == 3, let token { gate.finish(token) }
        }
        try? await updater.relaunch(at: target, actions: actions)
        await updater.quitRetry?.value
        check(Array(events.prefix(8)) == ["open:HaneulKeyboard.app", "sheets", "quit", "pause", "pause", "pause", "sheets", "quit"],
              "재실행: 다른 작업이 도는 동안에는 끝내지 않음 \(events.prefix(8))")

        // 새 앱을 열지 못하면 이 앱을 끝내지 않는다(종전 그대로).
        events = []
        updater = Updater(defaults: defaults, operationGate: gate)
        actions.open = { _ in throw UpdateError.relaunchFailed("fixture") }
        var failed = false
        do { try await updater.relaunch(at: target, actions: actions) } catch { failed = true }
        check(failed && events.isEmpty && updater.quitRetry == nil, "재실행: 새 앱을 열지 못하면 끝내지 않고 오류를 올림")
    }

    /// 실제 AppKit으로 본다. 대조군(`plain`)은 시트를 그대로 두고 종료를 부르고, `product`는 제품이 쓰는 동작을 그대로 부른다.
    private static func appKitProbe(_ check: (Bool, String) -> Void) {
        let control = launchProbe("plain")
        if control == 20 { print("참고: 이 환경에서는 시트를 붙이지 못해 종료 거절을 재현하지 못했어요") }
        check(control == 10 || control == 20, "재실행(실제 AppKit): 시트가 붙어 있으면 종료가 거절됨(대조군) \(control)")
        let product = launchProbe("product")
        check(product == 0 || product == 20, "재실행(실제 AppKit): 시트와 그 위의 시트가 있어도 제품 방식으로는 끝남 \(product)")
    }

    private static func launchProbe(_ mode: String) -> Int32 {
        let task = Process()
        task.executableURL = Bundle.main.executableURL
        task.environment = ProcessInfo.processInfo.environment.merging([probeKey: mode]) { _, new in new }
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        do { try task.run() } catch { return -1 }
        task.waitUntilExit()
        return task.terminationStatus
    }

    /// 자식 프로세스에서만 돈다. 끝나면 0(종료됨), 돌아오면 10(거절됨), 시트를 못 붙이면 20. 창은 투명하고 앱은 활성화하지 않는다.
    static func probe(_ mode: String) -> Never {
        DispatchQueue.global().asyncAfter(deadline: .now() + 20) { exit(9) }
        let app = NSApplication.shared
        app.finishLaunching()
        func window() -> NSWindow {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 80, height: 40), styleMask: [.titled], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.alphaValue = 0
            return window
        }
        let root = window(), sheet = window(), nested = window()
        root.orderFrontRegardless()
        root.beginSheet(sheet) { _ in }
        sheet.beginSheet(nested) { _ in }
        guard root.attachedSheet === sheet, sheet.attachedSheet === nested else { exit(20) }
        let live = Updater.RelaunchActions.live
        if mode == "product" { live.releaseSheets() }
        live.terminate()
        exit(10)
    }
}
