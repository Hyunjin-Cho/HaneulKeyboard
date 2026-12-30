import Foundation
import Security

/// 입력기를 설치하기 전에 보는 서명 검사(`BundleTrust`). 업데이트 파일의 서명은 OnePercent가 본다.
/// 2026-12-30 (#305): `UpdateSecurityTests`에서 응답 수신·저장소 시험이 OnePercent와 `HaneulUpdateTests`로 가고 남은 부분이다.
enum BundleTrustTests {
    static func run(_ check: (Bool, String) -> Void) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try! FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let defaults = TestPreferenceDomains.fresh(TestPreferenceDomains.security)
        defer { TestPreferenceDomains.clear(TestPreferenceDomains.security) }
        check(!BundleTrust.allowsUnsignedDevelopment(defaults: defaults), "Debug도 기본 서명 검사")
        defaults.set(true, forKey: BundleTrust.debugSkipTeamCheckKey)
        #if DEBUG
        check(BundleTrust.allowsUnsignedDevelopment(defaults: defaults), "Debug 명시 허용 시에만 검사 생략")
        #else
        check(!BundleTrust.allowsUnsignedDevelopment(defaults: defaults), "Release는 검사 생략 설정 무시")
        #endif
        defaults.set(false, forKey: BundleTrust.debugSkipTeamCheckKey)
        check(BundleTrust.requirement(for: "6RH6FXY82P") != nil, "Apple Team requirement 컴파일")
        for team in ["", "short", "6RH6FXY82P\" or true", "6rh6fxy82p"] {
            check(BundleTrust.requirement(for: team) == nil, "잘못된 Team/requirement 주입 거절")
        }
        check(!BundleTrust.isAppleSignedBundle(at: directory, matchingTeam: "6RH6FXY82P"), "서명 없는 후보 거절")
        check(!BundleTrust.isSameTeamSignedBundle(at: directory, host: directory, defaults: defaults), "서명 없는 호스트 거절")
        if let path = ProcessInfo.processInfo.environment["HANEUL_SIGNED_FIXTURE"] {
            let app = URL(fileURLWithPath: path)
            check(BundleTrust.isAppleSignedBundle(at: app, matchingTeam: "6RH6FXY82P"), "실제 Developer ID 앱 허용")
            check(!BundleTrust.isAppleSignedBundle(at: app, matchingTeam: "AAAAAAAAAA"), "다른 Team 거부")
            let ime = app.appendingPathComponent("Contents/Helpers/HaneulKeyboardIM.app")
            check(BundleTrust.isSameTeamSignedBundle(at: ime, host: app, defaults: defaults), "실제 동일 Team 메인 앱/IME 허용")
            check(!BundleTrust.isSameTeamSignedBundle(at: directory, host: app, defaults: defaults), "서명된 호스트도 미서명 IME 거절")
            let damaged = directory.appendingPathComponent("Damaged.app")
            do {
                try FileManager.default.copyItem(at: ime, to: damaged)
                let executable = damaged.appendingPathComponent("Contents/MacOS/HaneulKeyboardIM")
                let handle = try FileHandle(forWritingTo: executable)
                try handle.seek(toOffset: 4096)
                try handle.write(contentsOf: Data(repeating: 0xFF, count: 64))
                try handle.close()
                check(!BundleTrust.isAppleSignedBundle(at: damaged, matchingTeam: "6RH6FXY82P"), "Team이 같아도 훼손된 서명 거절")
            } catch { check(false, "손상 서명 fixture: \(error)") }
        }
    }

    /// 2026-12-30 (#335): 입력 소스가 바뀔 때마다 설치 상태를 다시 읽는다. 그때마다 하는 서명 검사가 코어 수만큼 겹쳐도 끝나야 한다.
    /// 막히면 Swift 동시성 스레드가 모두 묶이므로, 기다리는 쪽은 그 스레드를 쓰지 않는다.
    static func overlapping(_ check: (Bool, String) -> Void) {
        final class Count: @unchecked Sendable {
            private let lock = NSLock(); private var passed = 0, finished = 0
            func add(_ ok: Bool) { lock.withLock { finished += 1; passed += ok ? 1 : 0 } }
            var now: (passed: Int, finished: Int) { lock.withLock { (passed, finished) } }
        }
        // 자원 파일이 하나라도 든 서명 번들이면 검사가 안에서 일을 나눠 맡긴다. macOS에 든 앱은 자원을 보지 않아 이 일이 재현되지 않는다(27.2.1 실측).
        let app = FileManager.default.temporaryDirectory.appendingPathComponent("haneul-overlap-\(UUID().uuidString)/Fixture.app")
        defer { try? FileManager.default.removeItem(at: app.deletingLastPathComponent()) }
        do {
            for folder in ["MacOS", "Resources"] { try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents/\(folder)"), withIntermediateDirectories: true) }
            try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: app.appendingPathComponent("Contents/MacOS/fixture"))
            try Data("fixture".utf8).write(to: app.appendingPathComponent("Contents/Resources/fixture.txt"))
            let info = ["CFBundleExecutable": "fixture", "CFBundleIdentifier": "com.example.overlap", "CFBundlePackageType": "APPL"]
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: app.appendingPathComponent("Contents/Info.plist"))
            let sign = Process(); sign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign"); sign.arguments = ["--force", "--sign", "-", app.path]
            sign.standardError = FileHandle.nullDevice
            try sign.run(); sign.waitUntilExit()
            guard sign.terminationStatus == 0 else { check(false, "겹친 서명 검사 준비: 시험 번들 서명 실패"); return }
        } catch { check(false, "겹친 서명 검사 준비 실패: \(error)"); return }
        let count = Count(), wanted = ProcessInfo.processInfo.activeProcessorCount + 4
        for _ in 0..<wanted {
            Task.detached {
                count.add(await InstallWork.run {
                    var code: SecStaticCode?
                    guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else { return false }
                    return SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode), nil) == errSecSuccess
                })
            }
        }
        let limit = Date().addingTimeInterval(20)
        while count.now.finished < wanted && Date() < limit { Thread.sleep(forTimeInterval: 0.02) }
        check(count.now == (wanted, wanted), "겹친 서명 검사: \(wanted)개가 모두 끝남 — 끝난 것 \(count.now.finished), 통과 \(count.now.passed)")
        for path in ["Sources/Install/IMEInstaller.swift", "Sources/Install/InterruptedReplacement.swift"] {
            let source = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
            check(source.contains("await InstallWork.run {") && !source.contains("Task.detached"), "\(path): 서명 검사를 Swift 동시성 스레드에서 하지 않음")
        }
    }
}
