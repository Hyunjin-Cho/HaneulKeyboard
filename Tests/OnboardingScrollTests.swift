import AppKit
import QuartzCore

// 2026-12-30: 안내 두루마리의 넘김 박자 검사. 제품의 `OnboardingScrollStage.StageView`를 그대로 컴파일해 넘기고,
// 붙은 애니메이션 값을 읽어 "사람이 카메라와 같은 박자로 가는가"를 계산한다. 창·실제 시간·화면이 필요 없다.
// 막는 결함: 뒤로 갈 때 점프하는 사람만 시간이 뒤집혀(ease-in) 화면 밖으로 700pt 넘게 밀렸다가 끝에서 한꺼번에 달려 들어오던 것.

enum OnboardingView { static let stagePage = 6 }        // OnboardingScroll.swift가 읽는 값 하나(정본은 OnboardingView.swift)
func haneulLog(_ message: String) { print("LOG", message) }

@main @MainActor enum OnboardingScrollTests {
    static let size = CGSize(width: 820, height: 343)
    /// 점프 어긋남(내려앉는 자리 − 앉은 자리)은 지금 60pt가 가장 크다.
    static let limit: CGFloat = 100

    static func lerp(_ a: CGFloat, _ b: CGFloat, _ u: CGFloat) -> CGFloat { a + (b - a) * u }

    static func worldX(_ person: CALayer, at u: Double) -> CGFloat {
        if let keys = person.animation(forKey: "position") as? CAKeyframeAnimation,
           let points = keys.values?.compactMap({ ($0 as? NSValue)?.pointValue }), let times = keys.keyTimes?.map(\.doubleValue),
           let i = times.lastIndex(where: { $0 <= u }) {
            guard i + 1 < points.count else { return points[i].x }
            return lerp(points[i].x, points[i + 1].x, CGFloat((u - times[i]) / (times[i + 1] - times[i])))
        }
        guard let move = person.animation(forKey: "position") as? CABasicAnimation,
              let a = (move.fromValue as? NSValue)?.pointValue, let b = (move.toValue as? NSValue)?.pointValue else { return person.position.x }
        return lerp(a.x, b.x, CGFloat(OnboardingScrollStage.StageView.ease(u)))
    }

    static func main() {
        var passed = 0, failed = 0
        guard let art = OnboardingScrollArt.scroll, let order = OnboardingScrollArt.people?.order else { print("FAIL 두루마리 자원 없음"); exit(1) }
        // 2~6페이지는 카메라 배율이 같아 어긋남 = 점프뿐이다(1페이지는 줌이 섞이고, 7페이지에는 사람 자리가 없다).
        for from in 1...5 {
            for to in 1...5 where to != from {
                let stage = OnboardingScrollStage.StageView()
                stage.frame = CGRect(origin: .zero, size: size)
                stage.show(page: from, animated: false)
                let world = stage.layer!.sublayers![0].sublayers![0]
                let persons = Array(world.sublayers!.prefix(order.count))
                let start = persons.map(\.position.x)
                stage.show(page: to, animated: true)
                // 2026-12-31 (#359): 시작하기 전에 그려지는 화면에 도착한 자리가 보이지 않게, 붙은 움직임은 모두 앞을 출발 값으로 채운다.
                let bare = ([world] + persons).flatMap { layer in (layer.animationKeys() ?? []).filter { layer.animation(forKey: $0)?.fillMode != .backwards } }
                if bare.isEmpty, world.animation(forKey: "camera") != nil { passed += 1 } else {
                    failed += 1
                    print("FAIL \(from + 1)→\(to + 1): 앞을 채우지 않은 움직임 \(bare)")
                }
                // `동작 줄이기`의 디졸브도 같다. Core Animation은 붙일 때 준 이름과 상관없이 `kCATransition`으로 들고 있다.
                let still = OnboardingScrollStage.StageView()
                still.frame = stage.frame
                still.show(page: from, animated: false); still.show(page: to, animated: false)
                if still.layer?.animation(forKey: kCATransition)?.fillMode == .backwards { passed += 1 } else { failed += 1; print("FAIL \(from + 1)→\(to + 1): 디졸브가 앞을 채우지 않음") }
                let zoom = art.stations[to].zoom * size.width / art.stage_pt[0]
                let camera = (art.stations[from].cx, art.stations[to].cx)
                for (i, person) in persons.enumerated() {
                    var worst: CGFloat = 0
                    for k in 0...40 {
                        let u = Double(k) / 40, e = CGFloat(OnboardingScrollStage.StageView.ease(u))
                        let x = (worldX(person, at: u) - lerp(camera.0, camera.1, e)) * zoom
                        let straight = lerp((start[i] - camera.0) * zoom, (person.position.x - camera.1) * zoom, e)
                        worst = max(worst, abs(x - straight))
                    }
                    if worst <= limit { passed += 1 } else {
                        failed += 1
                        print("FAIL \(from + 1)→\(to + 1) \(order[i]): 카메라 박자에서 \(Int(worst))pt 벗어남(허용 \(Int(limit)))")
                    }
                }
            }
        }
        print("onboarding-scroll: \(passed) passed, \(failed) failed")
        exit(failed == 0 ? 0 : 1)
    }
}
