import AppKit
import SwiftUI

// 2026-12-30: 안내 7페이지의 손글씨(필요할 땐 여기!)가 아래 분홍 '응원하기' 칸에 닿지 않는지, 제품 화면을 그대로 그려 화소로 잰다.
// 막는 결함: 부제가 두 줄에서 한 줄로 줄자(2026-11-08, #209) 칸이 올라와 글자가 칸 안으로 5~15pt 들어갔던 것.
// 설치·입력 소스·설정 도메인을 만지는 세 형식은 대역을 쓴다. 진짜는 컴파일 목록에 넣지 않는다.
// 2026-12-31 (#356): 연습 줄의 단축키 이름이 잘리지 않는지도 같은 방법으로 잰다.

@MainActor @Observable final class AppCore {
    var imeInstalled = true
    var imeStatusKnown = true
    var imeDisabled = false
    var imeRefreshNeeded = false
    var imeRefreshBlockedBySystemInstall = false
    var isPreparingIME = false
    var imeActivationError: Error?
    var imeSettingsRefreshWarning: String?
    var isIMEReady: Bool { true }
    var isIMEReadyWithoutError: Bool { true }
    func refreshIMEStatus() {}
    func installIME() async -> Error? { nil }
}
enum IMEInstaller {
    static let imeBundleID = "test.haneul.onboarding-last-page"
    static func openInputSourcesSettings() {}
    enum LaunchResult { case launched, notNeeded, failed }
    static func launchIMEIfNeeded() async -> LaunchResult { .notNeeded }
}
enum InputSwitcher {
    static let koreanModeID = "stub"
    static func currentSourceID() -> String? { nil }
    static func selectKorean() -> Bool { false }
}
func haneulLog(_ message: String) { print("LOG", message) }
extension RevertKey { var terminalLimitNotice: String { "" } }   // 4페이지 문장. 정본은 RevertKeySettingsSection.swift

@main @MainActor enum OnboardingLastPageTests {
    static let gap: CGFloat = 6

    /// 화면을 @2x로 그려 화소 색을 읽는다.
    static func pixels(of view: NSView) -> (_ x: Int, _ y: Int) -> (Int, Int, Int) {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width) * 2, pixelsHigh: Int(view.bounds.height) * 2, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: rep)
        return { x, y in
            var p = [Int](repeating: 0, count: 4)
            rep.getPixel(&p, atX: x, y: y)
            return (p[0], p[1], p[2])
        }
    }

    /// 손글씨 잉크(남색)가 끝나는 줄과 분홍 칸 위 테두리(@2x 화소 줄).
    static func measure(height: CGFloat) -> (ink: Int, tile: Int) {
        var root = OnboardingView(core: AppCore(), initialStep: OnboardingView.stagePage)
        root.windowSize = NSSize(width: OnboardingView.size.width, height: height)
        let view = NSHostingView(rootView: root)
        view.safeAreaRegions = []
        view.appearance = NSAppearance(named: .aqua)
        view.frame = NSRect(origin: .zero, size: root.windowSize)
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
        let (h, rgb) = (Int(view.bounds.height) * 2, pixels(of: view))
        let card = Int((OnboardingView.size.width / OnboardingView.stageAspect).rounded()) * 2 + 40   // 카드 안쪽(위 여백 아래)
        // 분홍 칸은 오른쪽 끝. 손글씨 오른쪽 빈 세로줄(x = 755pt)에서 처음 만나는 진한 분홍 줄이 칸의 위 테두리다.
        let tile = (card..<h).first { let c = rgb(1510, $0); return c.0 > 230 && c.1 < 200 && c.2 > 170 } ?? 0
        let ink = (card..<min(tile + 80, h)).last { y in
            (1230..<1480).contains { let c = rgb($0, y); return c.0 < 130 && c.2 - c.0 > 60 }
        } ?? 0
        return (ink, tile)
    }

    static func textView(in view: NSView) -> NSTextView? {
        (view as? NSTextView) ?? view.subviews.lazy.compactMap { textView(in: $0) }.first
    }

    /// 5페이지에서 `카메라`를 치는 중과 `camera`로 바꾼 뒤, 단축키 이름 상자의 폭(pt). 하늘키보드를 아직 고르지 않아 자리가 가장 좁은 상태다.
    static func keycapWidths(height: CGFloat) -> [CGFloat] {
        var root = OnboardingView(core: AppCore(), initialStep: 4)
        root.windowSize = NSSize(width: OnboardingView.size.width, height: height)
        let view = NSHostingView(rootView: root)
        view.safeAreaRegions = []
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -6000, y: -6000), size: root.windowSize), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
        defer { window.close() }
        guard let field = textView(in: view) else { return [] }
        let steps: [() -> Void] = [
            { field.setMarkedText("카메라", selectedRange: NSRange(location: 3, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0)) },
            { field.insertText("camera", replacementRange: field.markedRange()) },
        ]
        return steps.map { step in
            step()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
            let rgb = pixels(of: view)
            var widest = 0
            // 상자 안쪽의 연한 노랑이 가장 길게 이어지는 가로줄. 글자 위아래의 빈 띠가 상자 폭과 같다(테두리는 양쪽 1pt).
            for y in Int(OnboardingView.size.width / OnboardingView.stageAspect) * 2..<Int(height) * 2 {
                var run = 0
                for x in 0..<Int(root.windowSize.width) * 2 {
                    let c = rgb(x, y)
                    run = c.0 > 235 && (215..<250).contains(c.1) && (185..<225).contains(c.2) && c.0 - c.2 > 28 ? run + 1 : 0
                    widest = max(widest, run)
                }
            }
            return CGFloat(widest) / 2 + 2
        }
    }

    static func checkKeycaps() -> Int {
        let defaults = UserDefaults(suiteName: IMEInstaller.imeBundleID)!
        defer { defaults.removePersistentDomain(forName: IMEInstaller.imeBundleID) }
        var failed = 0, count = 0
        for key in RevertKey.allCases {
            defaults.set(key.rawValue, forKey: RevertKey.defaultsKey)
            let full = NSHostingView(rootView: Text(key.displayName).font(AppFont.font(size: 15, weight: .semibold)).fixedSize()).fittingSize.width + 18
            for height in OnboardingView.presetHeights {
                count += 1
                let widths = keycapWidths(height: height)
                let ok = widths.count == 2 && widths.allSatisfy { abs($0 - full) <= 1.5 }
                if !ok { failed += 1 }
                print("\(ok ? "PASS" : "FAIL") 창 \(Int(height)): \(key.displayName) 상자 \(widths)pt · 다 보이면 \(full)pt")
            }
        }
        print("onboarding-keycap: \(count - failed) passed, \(failed) failed")
        return failed
    }

    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        var failed = 0
        for height in OnboardingView.presetHeights {
            let m = measure(height: height)
            let space = CGFloat(m.tile - m.ink - 1) / 2
            let ok = m.tile > 0 && m.ink > 0 && space >= gap
            if !ok { failed += 1 }
            print("\(ok ? "PASS" : "FAIL") 창 \(Int(height)): 손글씨 끝 \(CGFloat(m.ink + 1) / 2)pt · 분홍 칸 위 \(CGFloat(m.tile) / 2)pt · 간격 \(space)pt")
        }
        print("onboarding-last-page: \(OnboardingView.presetHeights.count - failed) passed, \(failed) failed")
        let cut = checkKeycaps()
        exit(failed + cut == 0 ? 0 : 1)
    }
}
