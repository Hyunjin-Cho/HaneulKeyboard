import Foundation
import OnePercent

/// 2026-12-30 (#305): 이미 깔린 2026.11.17(얼려 둔 `scripts/legacy_update_rules.swift`)과 그다음 앱(OnePercent)이 버전을 똑같이 읽는가.
/// 갈라지면 한쪽 사용자에게만 새 버전이 보이거나, 내린 버전이 새 버전으로 보인다. scripts/test_update_zip_rules.py가 컴파일해 돌린다.
@main
enum LegacyUpdateRulesTests {
    static func main() {
        var passed = 0, failed = 0
        func check(_ condition: Bool, _ name: String) {
            if condition { passed += 1 } else { failed += 1; print("FAIL: \(name)") }
        }
        let scheme = VersionScheme.calendar()
        let readable = ["2026.07", "2026.9", "2026.10", "2026.08.1", "2026.11.04", "2026.11.17", "2026.11.17_hotfix1", "2026.11.17_hotfix2", "2026.11.17_hotfix10",
                        "2026.12.30", "2026.12.30_hotfix999", "2027.01.05", "2028.02.29_hotfix1", "2099.1"]
        let unreadable = ["", "2026", "v2026.12.30", "2026.12.30.1", "2026..12", "2026.-1", "2026.12.30 ", "２０２６.12.30", "2026.12.30_hotfix", "2026.12.30_hotfix0",
                          "2026.12.30_hotfix01", "2026.12.30_hotfix1000", "2026.12.30_HOTFIX1", "2026.12_hotfix1", "2026.02.29_hotfix1", "2026.12.30_beta1", "2026.12.30-1"]
        for text in readable { check(CalVer(text) != nil && scheme.isValid(text), "둘 다 읽음 \(text)") }
        for text in unreadable { check(CalVer(text) == nil && !scheme.isValid(text), "둘 다 거부 '\(text)'") }
        for a in readable {
            for b in readable {
                guard let x = CalVer(a), let y = CalVer(b) else { continue }
                check((x < y) == scheme.isNewer(b, than: a) && (x == y) == scheme.isSame(a, b), "순서가 같음 \(a) · \(b)")
            }
        }
        print("Legacy version rules: \(passed) passed, \(failed) failed")
        exit(failed == 0 ? 0 : 1)
    }
}
