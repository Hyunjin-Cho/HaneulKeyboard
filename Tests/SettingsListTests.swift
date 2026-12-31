import AppKit
import SwiftUI

// 2026-12-31 (#355): 설정의 목록 네 개가 안에서 스크롤되는지, 제품 화면을 그대로 창에 넣고 휠을 보내 확인한다.
// 막는 결함: macOS 27에서 `Form` 안의 시스템 `List`는 휠을 바깥 화면으로 넘겨, 목록 높이를 넘는 줄을 볼 수도 지울 수도 없었다.
// 창은 띄우지 않되 자리는 화면 안에 둔다 — 화면 밖이면 macOS 27.0.1(CI)이 휠을 처리하지 않았다(창의 `screen`이 없음). 저장소와 아래 세 이름은 대역이고, 진짜 파일은 컴파일 목록에 넣지 않는다.

let suite = "haneul.settings-list-tests.\(getpid())"
enum IMEDefaults { static let shared = UserDefaults(suiteName: suite) }
enum RemovalSheetLayout { static let titleGap: CGFloat = 11 }
enum HaneulUpdate { static func releaseVersion(info: [String: Any]?) -> String? { nil } }
func haneulLog(_ message: String) { print("LOG", message) }

@main @MainActor enum SettingsListTests {
    static var passed = 0, failed = 0

    static func check(_ ok: Bool, _ what: String) {
        if ok { passed += 1 } else { failed += 1; print("FAIL \(what)") }
    }

    static func all<T: NSView>(_ view: NSView, _ type: T.Type) -> [T] {
        ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { all($0, type) }
    }

    static func settle(_ seconds: Double = 0.2) { RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds)) }

    static func window<V: View>(_ tab: V) -> NSWindow {
        let host = NSHostingView(rootView: tab.frame(width: 639, height: 560))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 639, height: 560), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded(); settle(0.4); host.layoutSubtreeIfNeeded()
        check(window.screen != nil, "창이 화면 안에 있지 않아 휠을 볼 수 없음")
        return window
    }

    /// 양수면 아래쪽 줄이 보이게 굴린다. 목록 위에 포인터가 있을 때와 같게 안쪽 스크롤 뷰에 보낸다.
    static func wheel(_ view: NSView, _ points: Int32) {
        let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -points, wheel2: 0, wheel3: 0)!
        view.scrollWheel(with: NSEvent(cgEvent: event)!)
        settle()
    }

    static func y(_ scroll: NSScrollView) -> CGFloat { scroll.contentView.bounds.origin.y }

    /// 바깥(설정 화면)과 안쪽(높이 `height`인 목록) 스크롤 뷰.
    static func pair(_ window: NSWindow, height: CGFloat) -> (outer: NSScrollView, list: NSScrollView)? {
        let scrolls = all(window.contentView!, NSScrollView.self)
        guard let outer = scrolls.first, let list = scrolls.dropFirst().first(where: { abs($0.frame.height - height) < 1 }) else { return nil }
        return (outer, list)
    }

    static func checkLong(_ window: NSWindow, height: CGFloat, atLeast content: CGFloat, _ name: String) {
        guard let (outer, list) = pair(window, height: height) else { return check(false, "\(name): 목록 스크롤 뷰를 못 찾음") }
        let start = y(outer)
        wheel(list, 60)
        check(y(list) > 0, "\(name): 굴려도 목록이 움직이지 않음")
        check(y(outer) == start, "\(name): 목록 대신 설정 화면이 움직임")
        wheel(list, 20_000)
        let end = (list.documentView?.frame.height ?? 0) - list.contentView.bounds.height
        check((list.documentView?.frame.height ?? 0) >= content, "\(name): 줄이 모자람(글 높이 \(list.documentView?.frame.height ?? 0))")
        check(end > 0 && abs(y(list) - end) < 1, "\(name): 마지막 줄까지 못 감(\(y(list)) / \(end))")
    }

    static func checkShort(_ window: NSWindow, height: CGFloat, _ name: String) {
        guard let (outer, list) = pair(window, height: height) else { return check(false, "\(name): 목록 스크롤 뷰를 못 찾음") }
        let start = y(outer)
        wheel(list, 60)
        check(y(list) == 0, "\(name): 넘치지 않는 목록이 움직임")
        check(y(outer) > start, "\(name): 짧은 목록 위에서 설정 화면이 움직이지 않음")
    }

    static func fill(_ count: Int) {
        let defaults = IMEDefaults.shared!
        let words = (0..<count).map { "word\($0)" }
        defaults.set(words, forKey: PersonalDictionary.Keys.force)
        defaults.set(words, forKey: PersonalDictionary.Keys.block)
        defaults.set(words.map { ["english": $0, "hangul": "재ㅇ\($0)"] }, forKey: RecentReverts.key)
        defaults.set(words.map { "test.haneul.\($0)" }, forKey: AutoConvertPolicy.disabledAppsKey)
    }

    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        for count in [0, 3, 40] {
            fill(count)
            for (index, name) in ["변환 추가", "변환 금지", "되돌린 단어"].enumerated() {
                let dictionary = window(PersonalDictionaryTab())
                guard let picker = all(dictionary.contentView!, NSSegmentedControl.self).first else { check(false, "개인 사전 고르기 칸을 못 찾음"); continue }
                picker.selectedSegment = index
                picker.sendAction(picker.action, to: picker.target)
                settle(0.4)
                if count == 40 { checkLong(dictionary, height: 220, atLeast: 40 * 24, "\(name) \(count)줄") } else { checkShort(dictionary, height: 220, "\(name) \(count)줄") }
                dictionary.close()
            }
            let automatic = window(EnglishConversionSettingsTab())
            if count == 40 { checkLong(automatic, height: 104, atLeast: 40 * 24, "앱별 끄기 \(count)줄") } else { checkShort(automatic, height: 104, "앱별 끄기 \(count)줄") }
            automatic.close()
        }
        UserDefaults.standard.removePersistentDomain(forName: suite)
        print("settings-list: \(passed) passed, \(failed) failed")
        exit(failed == 0 ? 0 : 1)
    }
}
