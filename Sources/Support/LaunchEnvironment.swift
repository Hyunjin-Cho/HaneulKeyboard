import Foundation

/// 2026-12-30 (#312): 앱을 띄운 쪽이 넘긴 환경 변수는 이 앱이 여는 셸과 도구에 그대로 이어진다. 관리자 권한으로 여는 셸도 마찬가지다.
/// 앱은 환경 변수로 받는 설정이 없으니, 시작하자마자 시스템이 늘 넣는 이름만 남겨 어떻게 띄우든 같은 상태에서 일하게 한다.
/// 임시 폴더를 정하는 변수도 지운다 — 없으면 macOS가 이 계정의 임시 폴더를 알려 준다.
enum LaunchEnvironment {
    static let kept: Set<String> = ["HOME", "USER", "LOGNAME", "SHELL", "__CF_USER_TEXT_ENCODING", "__CFBundleIdentifier",
                                    "XPC_FLAGS", "XPC_SERVICE_NAME", "SECURITYSESSIONID", "LaunchInstanceID"]

    /// 남길 값만 꺼낸 뒤 통째로 비우고 다시 넣는다. 목록을 훑어 하나씩 지우면, 값의 모양 때문에 목록에 안 나오는 것이 남는다.
    static func reduce() {
        let values = kept.compactMap { name in getenv(name).map { (name, String(cString: $0)) } }
        environ.pointee = nil
        for (name, value) in values { setenv(name, value, 1) }
        setenv("PATH", "/usr/bin:/bin:/usr/sbin:/sbin", 1)
    }
}
