import AppKit
import SwiftUI

// 2026-12-30: 안내 7페이지의 손글씨(필요할 땐 여기!)가 아래 분홍 '응원하기' 칸에 닿지 않는지, 제품 화면을 그대로 그려 화소로 잰다.
// 막는 결함: 부제가 두 줄에서 한 줄로 줄자(2026-11-08, #209) 칸이 올라와 글자가 칸 안으로 5~15pt 들어갔던 것.
// 설치·입력 소스·설정 도메인을 만지는 세 형식은 대역을 쓴다. 진짜는 컴파일 목록에 넣지 않는다.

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
        let w = Int(view.bounds.width) * 2, h = Int(view.bounds.height) * 2
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                   isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: rep)
        func rgb(_ x: Int, _ y: Int) -> (Int, Int, Int) {
            var p = [Int](repeating: 0, count: 4)
            rep.getPixel(&p, atX: x, y: y)
            return (p[0], p[1], p[2])
        }
        let card = Int((OnboardingView.size.width / OnboardingView.stageAspect).rounded()) * 2 + 40   // 카드 안쪽(위 여백 아래)
        // 분홍 칸은 오른쪽 끝. 손글씨 오른쪽 빈 세로줄(x = 755pt)에서 처음 만나는 진한 분홍 줄이 칸의 위 테두리다.
        let tile = (card..<h).first { let c = rgb(1510, $0); return c.0 > 230 && c.1 < 200 && c.2 > 170 } ?? 0
        let ink = (card..<min(tile + 80, h)).last { y in
            (1230..<1480).contains { let c = rgb($0, y); return c.0 < 130 && c.2 - c.0 > 60 }
        } ?? 0
        return (ink, tile)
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
        exit(failed == 0 ? 0 : 1)
    }
}
