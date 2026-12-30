import AppKit
import Foundation

/// 2026-11-13 (#226, 리뷰 install-update-F-5): 시험이 쓰는 설정 도메인은 고정 이름이다. 예전엔 실행마다 UUID 이름을 써서
/// `removePersistentDomain` 뒤에도 남는 빈 plist(42바이트)가 실행 횟수만큼 ~/Library/Preferences에 쌓였고(1,512개),
/// `main`이 `exit()`로 끝나 defer가 돌지 않아 updater 계열 세 도메인은 값이 든 채 남았다. `SlashEnglishTests`(2026-11-07)와 같은 방식이다:
/// 시작할 때 비워 앞서 중단된 실행의 값이 섞이지 않게 하고, 끝날 때 `exit` 앞에서 직접 비운다.
/// 같은 Mac에서 이 시험을 동시에 두 번 돌리지 않는다(두 실행이 같은 도메인을 쓴다).
enum TestPreferenceDomains {
    static let prefix = "com.hyunjincho.haneulkeyboard."
    static let updater = prefix + "updater-tests"
    static let security = prefix + "update-security-tests"
    /// 2026-11-18 (#273): 업데이트 뒤 첫 실행 판단(`HaneulUpdate.noteLaunch`).
    static let launch = prefix + "updater-launch-tests"
    static let removal = [prefix + "removal-tests.main", prefix + "removal-tests.ime", prefix + "removal-tests.global"]
    static var all: [String] { [updater, security, launch] + removal }

    /// 지운 뒤 같은 이름으로 새로 만든 저장소를 돌려준다.
    static func fresh(_ name: String) -> UserDefaults {
        clear(name)
        return UserDefaults(suiteName: name)!
    }
    static func clear(_ name: String) {
        UserDefaults(suiteName: name)?.removePersistentDomain(forName: name)
    }
    static func clearAll() { all.forEach(clear) }
}

/// 2026-11-13 (#226, 리뷰 install-update-F-5): 임시 번들은 현재 폴더의 `.tmp`가 아니라 시스템 임시 폴더의 실제 경로(`/var` → `/private/var`)에 만든다.
/// 저장소 루트가 아닌 곳에서 돌려도 대상 저장소에 흔적을 남기지 않는다. 경로 검사가 조상 링크를 거부하므로 링크를 푼 경로를 쓴다.
func resolvedTemporaryRoot(_ name: String) -> URL? {
    guard let resolved = realpath(FileManager.default.temporaryDirectory.path, nil) else { return nil }
    defer { free(resolved) }
    return URL(fileURLWithPath: String(cString: resolved)).appendingPathComponent("\(name)-\(UUID().uuidString)")
}

@main @MainActor enum UpdaterTests {
    static var passed = 0
    static var failed = 0
    static func check(_ condition: Bool, _ name: String) {
        if condition { passed += 1 } else { failed += 1; print("FAIL: \(name)") }
    }

    static func main() async {
        // 2026-12-30 (#286): 자식 프로세스로 떴으면(종료 거절, 되돌리다 꺼짐) 그 확인만 하고 끝난다.
        if let mode = ProcessInfo.processInfo.environment[UpdateRelaunchTests.probeKey] { UpdateRelaunchTests.probe(mode) }
        if let base = ProcessInfo.processInfo.environment[InterruptedReplacementTests.probeKey] { InterruptedReplacementTests.probe(base) }
        TestPreferenceDomains.clearAll()
        await HaneulUpdateTests.run(check)
        await UpdateRelaunchTests.run(check)
        BundleTrustTests.run(check)
        BundleTrustTests.overlapping(check)
        UninstallTests.run { check($0, $1) }
        InputSourceSettingsTests.run { check($0, $1) }
        await InstallFlowTests.run { check($0, $1) }
        await InputSourceActivationTests.run { check($0, $1) }
        InterruptedReplacementTests.run { check($0, $1) }
        // `exit`는 defer를 돌리지 않는다. 시험 도메인은 여기서 직접 비운다.
        TestPreferenceDomains.clearAll()
        print("Updater: \(passed) passed, \(failed) failed")
        exit(failed == 0 ? 0 : 1)
    }
}
