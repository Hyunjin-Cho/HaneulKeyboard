import AppKit
import Foundation
@testable import OnePercent

/// 2026-12-30 (#286, 리뷰 1): 업데이트 뒤 새 앱을 열고 이 앱을 끝내는 마지막 단계.
/// 설정 창에 시트(응원하기·단어 제안·앱 추가)가 붙어 있으면 AppKit이 `NSApp.terminate`를 조용히 거절한다(#252와 같은 원인).
/// 실제 앱은 열거나 끝내지 않는다. 흐름은 바꿔 끼운 동작으로, AppKit의 거절은 이 시험 파일을 자식 프로세스로 띄워 본다.
@MainActor enum UpdateRelaunchTests {
    static let probeKey = "HANEUL_QUIT_PROBE"

    static func run(_ check: (Bool, String) -> Void) async {
        do { try await flow(check) } catch { check(false, "재실행 시험 준비·실행 실패: \(error)") }
        appKitProbe(check)
    }

    /// 가짜 새 버전을 실제로 설치해 마지막 단계까지 간다. 바꿔 끼운 종료는 늘 돌아온다(= 거절). 실제로 받아들여지면 돌아오지 않는다.
    private static func flow(_ check: (Bool, String) -> Void) async throws {
        var events: [String] = []
        var pauses = 0
        func prepare(_ error: OnePercentError) async throws -> (UpdateBench, UpdateInstaller.Actions) {
            events = []
            pauses = 0
            let bench = try UpdateBench("relaunch")
            bench.onOpen = { events.append("open") }
            bench.openError = error
            try bench.publish("2099.02.01")
            await bench.updater.checkNow(showNotice: false)
            return (bench, UpdateInstaller.Actions(releaseSheets: { events.append("sheets") }, terminate: { events.append("quit") },
                                                   pause: { pauses += 1; events.append("pause") }))
        }

        // OnePercent는 새 앱을 열고 스스로 한 번 끝내 본 뒤 `quitCancelled`를 돌려준다. 시트는 그 전에 풀려 있어야 한다.
        do {
            let (bench, actions) = try await prepare(.quitCancelled)
            let installer = UpdateInstaller(updater: bench.updater, gate: bench.gate, actions: actions)
            await installer.install()
            check(bench.installedVersion == "2099.02.01" && bench.updater.screen.line == .reopenNeeded, "재실행: 종료가 거절되면 '설치 중'을 풀고 종료를 안내")
            await installer.quitRetry?.value
            check(Array(events.prefix(7)) == ["sheets", "open", "sheets", "quit", "pause", "sheets", "quit"], "재실행: 시트를 풀고 새 앱을 연 뒤, 거절되면 다시 풀고 끝내 봄 \(events.prefix(7))")
            check(pauses == UpdateInstaller.quitRetryLimit && events.filter { $0 == "quit" }.count == UpdateInstaller.quitRetryLimit + 1, "재실행: 다시 끝내 보는 횟수에 끝이 있음")
        }

        // 그사이 사용자가 시작한 작업(제거·설치)은 끊지 않는다. 끝난 뒤에 끝낸다.
        do {
            var (bench, actions) = try await prepare(.quitCancelled)
            var token: UUID?
            let gate = bench.gate
            actions.pause = {
                pauses += 1
                events.append("pause")
                if pauses == 1 { token = gate.begin(.removingProduct) }
                if pauses == 3, let token { gate.finish(token) }
            }
            let installer = UpdateInstaller(updater: bench.updater, gate: gate, actions: actions)
            await installer.install()
            await installer.quitRetry?.value
            check(Array(events.prefix(9)) == ["sheets", "open", "sheets", "quit", "pause", "pause", "pause", "sheets", "quit"], "재실행: 다른 작업이 도는 동안에는 끝내지 않음 \(events.prefix(9))")
        }

        // 새 앱을 열지 못하면 이 앱을 끝내지 않는다. 메뉴바 앱이 설명 없이 사라지지 않게.
        do {
            let (bench, actions) = try await prepare(.relaunchFailed("시험"))
            let installer = UpdateInstaller(updater: bench.updater, gate: bench.gate, actions: actions)
            await installer.install()
            check(events == ["sheets", "open"] && installer.quitRetry == nil && bench.updater.screen.line == .reopenNeeded, "재실행: 새 앱을 열지 못하면 끝내지 않음 \(events)")
        }
    }

    /// 실제 AppKit으로 본다. 대조군(`plain`)은 시트를 그대로 두고 종료를 부르고, `product`는 제품이 연결해 둔 `willRelaunch`를 먼저 부른다.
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
        if mode == "product" {
            let gate = ProductOperationGate(), updater = HaneulUpdate.makeUpdater(gate: gate)
            let installer = UpdateInstaller(updater: updater, gate: gate)
            withExtendedLifetime(installer) { updater.willRelaunch?() }
        }
        NSApp.terminate(nil)   // OnePercent가 새 앱을 연 뒤에 하는 것
        exit(10)
    }
}
