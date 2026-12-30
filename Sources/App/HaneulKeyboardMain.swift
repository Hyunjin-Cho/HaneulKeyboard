/// 앱이 시작하는 자리. 입력 메뉴의 목록만 다시 만들려고 띄운 실행이면(#336) 창과 메뉴 막대 아이콘을 만들기 전에 그 일만 하고 끝낸다.
/// 물려받은 환경 변수는 무엇보다 먼저 줄인다(#312). 업데이터와 앱 델리게이트는 줄어든 환경에서 만들어진다.
@main
enum HaneulKeyboardMain {
    @MainActor static func main() {
        LaunchEnvironment.reduce()
        EnabledInputSourceList.runIfRequested()
        HaneulKeyboardApp.main()
    }
}
