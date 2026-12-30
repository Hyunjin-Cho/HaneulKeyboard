import Darwin
import Foundation

/// 교체하는 동안 본체 옆에 잠깐 생기는 숨김 사본. 남은 사본을 이름으로 알아보므로(`InterruptedReplacement`) 만드는 곳과 꼴이 갈라지면 안 된다.
/// 2026-12-30 (#305): 앱 옮기기와 입력기 교체는 이름을 여기서 만든다. 업데이트의 둘은 앱이 만들지 않는다 — 준비 사본은 옛 판이 남긴 것이고,
/// 백업은 옛 판과 OnePercent가 같은 꼴로 만든다(시험이 대조한다). OnePercent의 준비 사본(`.onepercent-`)은 OnePercent가 치운다.
enum ReplacementCopy: CaseIterable {
    /// 앱 옮기기의 준비 사본(`AppMover.placeCopy`).
    case movingApp
    /// 업데이트의 준비 사본. 2026.11.17까지의 배포판이 만들었다.
    case updatingApp
    /// 관리자 업데이트가 새 앱을 놓는 동안 비켜 둔 옛 앱.
    case previousApp
    /// 입력기 교체의 준비 사본(`IMEInstaller`).
    case inputMethod

    private var mark: String {
        switch self {
        case .movingApp, .inputMethod: return "staging"
        case .updatingApp: return "update"
        case .previousApp: return "old"
        }
    }

    func url(beside body: URL, token: UUID = UUID()) -> URL {
        body.deletingLastPathComponent().appendingPathComponent(".\(body.lastPathComponent).\(mark)-\(token.uuidString)")
    }

    /// `name`이 `body` 옆에 만드는 이 사본의 이름과 한 글자도 다르지 않은가.
    func made(_ name: String, beside body: URL) -> Bool {
        guard let token = UUID(uuidString: String(name.suffix(36))) else { return false }
        return Array(url(beside: body, token: token).lastPathComponent.utf8) == Array(name.utf8)
    }
}

/// 2026-12-30 (#286, 리뷰 21): 교체 도중 앱이나 Mac이 꺼지면 앱 통째의 숨김 사본이 남았다. 치우는 코드가 같은 함수의 `defer`뿐이라 전체 제거 뒤에도 자리를 차지했고,
/// 관리자 업데이트의 두 이동 사이에 꺼지면 앱이 숨김 백업 이름으로만 남았다. 앱을 켤 때와 전체 제거 때 남은 사본을 지우고, 백업만 있으면 제자리로 되돌린다(`restoreApp`).
///
/// 지우는 코드라 **하나라도 확인되지 않으면 그대로 둔다.** 아래가 모두 맞아야 지운다.
/// - 다른 하늘키보드 앱이 떠 있지 않다. 부르는 쪽은 작업권(`ProductOperationGate`)을 쥐고 있어 이 앱이 하는 교체와도 겹치지 않는다.
/// - 본체 옆에 있고 이름이 `ReplacementCopy`와 정확히 같다. 링크가 아닌 폴더이고 내 소유다. 지금 실행 중인 번들이 아니다.
/// - 생긴 지 한 시간이 넘었다. 다른 계정이 지금 하고 있는 교체를 여기서는 볼 수 없어서 넉넉히 둔다.
/// - 번들 ID와 서명이 우리 것이고 조상에도 링크가 없다(`RemovalObservation` — 지우기 직전에 같은 폴더인지까지 다시 본다).
/// - 앱을 켤 때는 본체도 제자리에 온전히 있다. 아니면 그 사본이 하나 남은 앱일 수 있다.
///
/// 그래서 남는 것: 복사하다 꺼진 반쪽 사본(서명이 맞을 수 없다)과 내 소유가 아닌 사본. 이것 때문에 관리자 암호를 묻지는 않는다.
enum InterruptedReplacement {
    static let minimumAge: TimeInterval = 60 * 60

    /// 보는 자리와 판정. 시험이 임시 폴더의 가짜 번들로 아래 판단을 그대로 돌리도록 바꿔 끼운다. 제품은 `otherInstance` 말고는 기본값을 쓴다.
    struct Context {
        /// 본체 자리. 숨김 사본은 늘 그 옆에 생긴다.
        /// 2026-12-30 (#316): 홈 폴더의 응용 프로그램 등 다른 자리는 보지 않아도 된다. 옮기기·옛 판의 업데이트·관리자 업데이트는 모두 여기서만 하고, 그 밖의 자리는 OnePercent가 바꾸고 스스로 치운다.
        var app = AppMoveDecision.destinationURL()
        var inputMethod = IMEInstaller.installURL
        var otherInstance: Bool
        var runningBundle = Bundle.main.bundleURL
        var now = Date()
        var uid = getuid()
        var isTrusted: (URL) -> Bool = { BundleTrust.isSameTeamSignedBundle(at: $0) }
    }

    private struct Leftover {
        let url: URL
        let copy: ReplacementCopy
        let body: URL
        let identifier: String
        let owner: uid_t
        let fileNumber: UInt64
        /// ctime. 만든 때와 이름을 바꾼 때에 찍히고 되돌려 적을 수 없다(복사본의 수정·생성 시각은 원본 것이라 못 쓴다).
        let since: TimeInterval
    }

    /// 이름·종류·나이가 맞는 숨김 사본. 번들 내용은 아직 보지 않는다.
    private static func leftovers(_ context: Context) -> [Leftover] {
        guard !context.otherInstance else { return [] }
        let places: [(URL, String, [ReplacementCopy])] = [
            (context.app, RemovalObservation.mainID, [.movingApp, .updatingApp, .previousApp]),
            (context.inputMethod, RemovalObservation.imeID, [.inputMethod]),
        ]
        return places.flatMap { body, identifier, copies -> [Leftover] in
            let folder = body.deletingLastPathComponent()
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            return names.compactMap { name in
                guard let copy = copies.first(where: { $0.made(name, beside: body) }) else { return nil }
                let url = folder.appendingPathComponent(name)
                var info = stat()
                guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
                      url.standardizedFileURL.path != context.runningBundle.standardizedFileURL.path else { return nil }
                let since = TimeInterval(info.st_ctimespec.tv_sec) + TimeInterval(info.st_ctimespec.tv_nsec) / 1e9
                guard context.now.timeIntervalSince1970 - since >= minimumAge else { return nil }
                return Leftover(url: url, copy: copy, body: body, identifier: identifier, owner: info.st_uid,
                                fileNumber: UInt64(info.st_ino), since: since)
            }
        }
    }

    /// 우리 번들 ID·서명이고 방금 소유자와 나이를 본 그 폴더일 때만 돌려준다.
    private static func verified(_ leftover: Leftover, _ context: Context) -> RemovalTarget? {
        let target = RemovalObservation.capture(leftover.url, identifier: leftover.identifier, trust: context.isTrusted).0
        return target?.fileNumber == leftover.fileNumber ? target : nil
    }

    /// 남은 숨김 사본을 지우고, 지운 것을 돌려준다.
    /// - bodyRequired: 앱을 켤 때 true. 전체 제거는 본체까지 지우는 일이라 false다.
    @discardableResult
    static func removeLeftovers(bodyRequired: Bool, _ context: Context) -> [URL] {
        leftovers(context).filter { leftover in
            guard leftover.owner == context.uid else { return false }
            if bodyRequired {
                guard RemovalObservation.capture(leftover.body, identifier: leftover.identifier, trust: context.isTrusted).0 != nil else { return false }
            }
            guard let target = verified(leftover, context) else { return false }
            return RemovalObservation.remove(target, trust: context.isTrusted) == .removed
        }.map(\.url)
    }

    /// 본체 없이 관리자 업데이트의 백업만 남았으면 제자리로 되돌리고, 되돌린 본체 자리를 돌려준다. 여럿이면 가장 나중에 비켜 둔 것이다.
    /// 이름을 한 번 바꾸는 것뿐이라 도중에 또 꺼져도 앱은 두 이름 중 하나로 온전히 남는다. 그사이 본체가 생겼으면 덮어쓰지 않는다(`RENAME_EXCL`).
    /// 백업은 옛 앱의 소유자를 그대로 갖고 있어 root 소유도 되돌린다(이름을 바꿀 권한이 없으면 그대로 남는다).
    @discardableResult
    static func restoreApp(_ context: Context) -> URL? {
        guard RemovalObservation.absence(at: context.app) == .alreadyAbsent else { return nil }
        let backups = leftovers(context).filter { $0.copy == .previousApp && ($0.owner == context.uid || $0.owner == 0) }
        for backup in backups.sorted(by: { $0.since > $1.since }) where verified(backup, context) != nil {
            return renamex_np(backup.url.path, backup.body.path, UInt32(RENAME_EXCL)) == 0 ? backup.body : nil
        }
        return nil
    }

    // MARK: - 앱을 켤 때

    /// 응용 프로그램 폴더 밖에서 켠 사본을 옮기지 않기로 했거나 옮기지 못했을 때 부른다(`AppMover`). 숨김 백업은 `.app`으로 끝나지 않아 macOS가 앱으로 보지 않는다(확인함).
    /// 그래서 본체가 없는데 이 앱이 떠 있으면 늘 다른 사본에서 켜진 것이고, 그 사본을 옮기면 그것이 새 본체다. 묻기 전에 되돌리지 않는 까닭도 이것이다 —
    /// 백업은 대개 root 소유라, 빈자리에 놓기만 하면 될 새 사본이 남의 소유인 옛 앱을 바꾸는 일이 되어 실패할 수 있다.
    @MainActor static func restoreInsteadOfMoving() {
        if let app = restoreApp(Context(otherInstance: !RemovalObservation.otherMainInstance().reachedGoal)) {
            haneulLog("HaneulKeyboard: interrupted update — restored \(app.path) from its backup")
        }
    }

    /// 작업권을 쥔 채로 부른다(`AppCore.ensureIMEActive`). 서명 확인과 삭제는 메인 스레드 밖에서 한다.
    @MainActor static func cleanUpAtLaunch() async {
        let otherInstance = !RemovalObservation.otherMainInstance().reachedGoal
        let removed = await Task.detached(priority: .utility) {
            removeLeftovers(bodyRequired: true, Context(otherInstance: otherInstance))
        }.value
        for url in removed { haneulLog("HaneulKeyboard: interrupted replacement — removed \(url.path)") }
    }
}
