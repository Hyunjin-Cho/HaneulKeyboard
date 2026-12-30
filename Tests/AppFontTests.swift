import AppKit
import SwiftUI

/// 2026-12-30 (#316, 리뷰 2): 전체 제거의 결과 창은 앱 번들이 지워진 뒤에 그려진다. 글꼴 파일이 없어진 뒤에도 앱 글자가 제대로 나와야 한다.
/// 시험 실행 파일이 있는 임시 폴더를 앱 번들처럼 쓴다. 글꼴을 그 옆에 두고 화면에 한 번 쓴 다음 지운다. 창은 띄우지 않는다.
@main @MainActor enum AppFontTests {
    static func main() throws {
        var passed = 0, failed = 0
        func check(_ condition: Bool, _ message: String) {
            if condition { passed += 1 } else { failed += 1; print("FAIL: \(message)") }
        }
        let fm = FileManager.default, folder = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
        let files = ["MaruBuri-Regular", "MaruBuri-SemiBold", "MaruBuri-Bold"].map { "\($0).otf" }
        // `Bundle.main`은 처음 볼 때의 폴더 목록을 기억한다. AppKit보다 먼저 둔다.
        for file in files { try fm.copyItem(atPath: "Resources/Onboarding/\(file)", toPath: folder.appendingPathComponent(file).path) }
        _ = NSApplication.shared

        let weights: [(String, Font.Weight)] = [("보통", .regular), ("중간", .semibold), ("굵게", .bold)]
        /// 화면에 그려지는 그림 그대로(SwiftUI 글자).
        func drawn(_ text: String, _ size: CGFloat, _ weight: Font.Weight) -> Data? {
            let host = NSHostingView(rootView: Text(text).font(AppFont.font(size: size, weight: weight)).foregroundStyle(.black).padding(4).background(.white))
            host.frame = NSRect(origin: .zero, size: host.fittingSize)
            host.layoutSubtreeIfNeeded()
            guard let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
            host.cacheDisplay(in: host.bounds, to: image)
            return image.tiffRepresentation
        }
        let sentence = "하늘키보드를 모두 지웠어요 2026"
        let before = weights.map { drawn(sentence, 14, $0.1) }
        for (name, weight) in weights {
            let font = AppFont.nsFont(size: 23, weight: weight)
            check(font.fontName.hasPrefix("MaruBuri") && font.pointSize == 23, "앱 글꼴(\(name)): 마루부리로 그린다 — \(font)")
        }
        // 앱에서는 결과 창이 뜨기까지 화면이 계속 돈다. 이 사이가 있어야 지워진 파일 대신 엉뚱한 글꼴이 나오는 것이 되풀이된다.
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        for file in files { try fm.removeItem(at: folder.appendingPathComponent(file)) }

        for (index, (name, weight)) in weights.enumerated() {
            check(before[index] != nil && drawn(sentence, 14, weight) == before[index], "앱을 지운 뒤(\(name)): 같은 글이 전과 똑같이 그려진다")
            // 네모(`?`)로 나오면 글자 수가 같은 두 말이 똑같이 그려진다. 처음 쓰는 크기와 글자로 본다.
            check(drawn("가나다", 22, weight) != drawn("라마바", 22, weight), "앱을 지운 뒤(\(name)): 처음 쓰는 크기와 글자도 네모가 아니다")
        }
        print("AppFont: \(passed) passed, \(failed) failed")
        exit(failed == 0 ? 0 : 1)
    }
}
