import Foundation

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
}
