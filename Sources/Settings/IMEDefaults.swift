import Foundation

/// 입력기의 설정. 설정 화면은 모두 이것으로 읽고 쓴다.
/// 2026-12-30 (#299): 화면마다 따로 열던 것을 모았다. `IMEInstaller.imeBundleID`로 여는 자리를 늘리지 않는다.
///
/// IME 헬퍼는 자기 프로세스의 defaults 도메인(`com.hyunjincho.inputmethod.haneul`)만 읽는다.
/// `UserDefaults.standard`로 쓰면 메인 앱 도메인에 들어가 IME는 영영 보지 못한다.
enum IMEDefaults {
    static let shared = UserDefaults(suiteName: IMEInstaller.imeBundleID)
}
