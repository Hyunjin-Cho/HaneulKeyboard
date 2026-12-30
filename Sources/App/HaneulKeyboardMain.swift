/// 앱이 시작하는 자리. 입력 메뉴의 목록만 다시 만들려고 띄운 실행이면(#336) 창과 메뉴 막대 아이콘을 만들기 전에 그 일만 하고 끝낸다.
@main
enum HaneulKeyboardMain {
    @MainActor static func main() {
        EnabledInputSourceList.runIfRequested()
        HaneulKeyboardApp.main()
    }
}
