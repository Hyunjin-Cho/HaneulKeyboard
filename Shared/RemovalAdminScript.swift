import Foundation

/// 인증창이 닫힌 뒤, 권한 상승한 실행기 안에서 경로·inode/device·ID·서명을 재확인한다.
/// 2026-11-07 (#176, 독립 리뷰 2.3절): `codesign --strict`를 뺐다. Finder로 복사한 앱은 최상위 폴더의 FinderInfo 때문에 --strict에 걸려
/// 관리자 제거가 exit 77로 막혔다. 여기는 삭제 직전 신원 확인이라 서명 유효성과 Team 요구사항이면 충분하고, `BundleTrust`도 strict 없이 본다.
/// 업데이트의 관리자 교체(OnePercent)는 ZIP을 푼 사본이라 FinderInfo가 없어 --strict를 유지한다.
///
/// 2026-12-30 (#312): 지울 폴더 안으로 먼저 들어가 서서(`cd -P`) 확인하고, 그 자리에 든 것만 지운 뒤 빈 폴더를 치운다. 들어간 뒤에는 이름이나
/// 윗 폴더가 바뀌어도 `.`은 확인한 바로 그 폴더다. root는 아무것도 옮기지 않는다.
/// 안에 든 것을 지우는 일은 그 폴더 주인의 권한으로 하고, root 권한은 확인과 빈 폴더를 치우는 데만 쓴다. root가 지우는 것은 root가 주인인 앱뿐이다.
/// 2026-11-13 (#226)의 격리 자리(root 전용 폴더로 옮겨 다시 확인한 뒤 지우고, 다르면 제자리로 돌려놓기)는 이 방식으로 바꿨다.
/// 격리 자리가 대상과 같은 볼륨이어야 하던 제한도 함께 없어졌다. 실제 관리자 계정에서의 동작은 실기 확인 항목이다.
struct RemovalAdminScript {
    let target: RemovalTarget
    let team: String

    /// 안에 주인이 섞였거나 남이 바꿀 수 있는 폴더가 있어 아무것도 지우지 않고 멈춘 종료 코드.
    static let mixedOwnership: Int32 = 78

    /// 이 종료 코드로 멈췄을 때 사용자가 Finder에서 앱을 버려야 하는가. 입력기는 앱이 아니라 여기 들지 않는다.
    func leavesAppToUser(exitCode: Int?) -> Bool {
        exitCode == Int(Self.mixedOwnership) && target.identifier == RemovalObservation.mainID
    }

    /// 세 도구는 시험에서만 바꾼다. `codesign`은 Apple 서명 fixture가 없어 요구사항만 뺀 실제 codesign을 쓰고 확인하는 사이의 바꿔치기를 흉내 낸다.
    /// `id`와 `sudo`는 암호 없이 도는 시험에서 '실행한 계정과 앱 주인이 다를 때'의 명령을 보려고 바꾼다.
    func shellCommand(codesign: String = "/usr/bin/codesign", id: String = "/usr/bin/id", sudo: String = "/usr/bin/sudo") -> String {
        let quote = Self.quote
        var ancestors: [String] = []
        var url = target.url
        while url.path != "/" { ancestors.append(url.path); url.deleteLastPathComponent() }
        let checks = ancestors.map { "[ ! -L \(quote($0)) ] || exit 73" }.joined(separator: "\n")
        let requirement = "-R=anchor apple generic and identifier \"\(target.identifier)\" and certificate leaf[subject.OU] = \"\(team)\""
        return """
        set -eu
        \(checks)
        target=\(quote(target.url.path))
        cd -P "$target" || exit 74
        [ "$(/usr/bin/stat -f '%i:%d' .)" = \(quote("\(target.fileNumber):\(target.device)")) ] || exit 75
        [ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' Contents/Info.plist)" = \(quote(target.identifier)) ] || exit 76
        \(quote(codesign)) --verify --all-architectures \(quote(requirement)) . || exit 77
        # 폴더 하나라도 주인이 다르거나, 남이 쓸 수 있거나, 주인이 못 쓰거나, 접근 목록이 붙어 있으면 손대지 않는다.
        owner="$(/usr/bin/stat -f %u .)"
        odd="$(/usr/bin/find -x . -type d '(' ! -user "$owner" -o -perm +022 -o ! -perm -700 -o -acl ')' -print -quit)" || exit \(Self.mixedOwnership)
        [ -z "$odd" ] || exit \(Self.mixedOwnership)
        # Finder에서 잠근 앱: 잠금을 먼저 푼다. 안 풀면 지우다 만 앱이 남는다.
        # -x: 안에 다른 볼륨이 붙어 있어도 들어가지 않는다. 링크는 링크만 지운다.
        set -- /bin/sh -c '/usr/bin/chflags -R nouchg,nouappnd . && /usr/bin/find -x . -mindepth 1 -delete'
        [ "$owner" = "$(\(quote(id)) -u)" ] || set -- \(quote(sudo)) -n -u "#$owner" -- "$@"
        "$@" || true
        cd -P ..
        /bin/rmdir "./${target##*/}" || true
        # 성공은 제자리에 아무것도 없는 것으로 정한다.
        [ ! -e "$target" ] && [ ! -L "$target" ]
        """
    }
    /// 관리자 셸이 부르는 도구는 빈 환경에서 돈다. 셸 자신이 물려받는 환경은 앱이 시작할 때 줄여 둔다(`LaunchEnvironment`).
    var administratorCommand: String { "/usr/bin/env -i /bin/sh -c \(Self.quote(shellCommand()))" }
    /// 2026-12-30 (#312): 바꿀 글자를 하나씩 그대로 찾는다(`.literal`). 기본 비교는 눈에 보이는 글자 단위라 빠뜨리는 것이 있다.
    var appleScriptSource: String {
        let text = administratorCommand.replacingOccurrences(of: "\\", with: "\\\\", options: .literal)
            .replacingOccurrences(of: "\"", with: "\\\"", options: .literal)
            .replacingOccurrences(of: "\n", with: "\\n", options: .literal).replacingOccurrences(of: "\r", with: "\\r", options: .literal)
        return "do shell script \"\(text)\" with administrator privileges"
    }
    private static func quote(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "'\\''", options: .literal) + "'" }
}
