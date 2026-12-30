import AppKit
import Carbon
import Foundation
import Security

enum IMEInstaller {
    static let bundleName = "HaneulKeyboardIM.app"
    /// IME 번들 ID이자 설정(defaults) 도메인 이름. 2026-09-20 (#46): 공유 비활성화 함수용으로 추가.
    /// 2026-11-07 (#177, 리뷰 app-ui-F-8): 앱 쪽의 같은 리터럴(이 파일 안 `registerWithTIS`·`tisActivationState`와
    /// 설정 화면 여러 곳)을 모두 이 상수로 모았다. 값은 그대로다(입력기 Info.plist·사용자 저장소와 같아야 한다).
    static let imeBundleID = "com.hyunjincho.inputmethod.haneul"

    static var installURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Input Methods/\(bundleName)")
    }

    /// System-wide install path — where scripts/build_notarize_install.sh
    /// puts the IME. When this exists it is the CANONICAL install; creating
    /// a second copy in the user domain produces duplicate rows in the
    /// System Settings input-source list (learned 2026-06-06).
    static var systemInstallURL: URL {
        URL(fileURLWithPath: "/Library/Input Methods/\(bundleName)")
    }

    /// IME bundle that ships next to the main app — both Debug builds land in
    /// the same DerivedData/Products folder, and a released app would carry
    /// the IME inside its Contents/Helpers folder. We probe both.
    static var bundledIMEURL: URL? {
        let embedded = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/\(bundleName)")
        var candidates: [URL] = []
        #if DEBUG
        // 개발 편의(Debug 전용): 두 타겟이 같은 DerivedData/Products 폴더에
        // 떨어지므로 sibling 번들도 후보로 본다. Release에서는 신뢰 경계
        // 때문에 내장 Helper만 허용한다 (H-01 — 앱 서명 범위 밖 코드 차단).
        let parent = Bundle.main.bundleURL.deletingLastPathComponent()
        candidates.append(parent.appendingPathComponent(bundleName))
        #endif
        candidates.append(embedded)
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    struct ActivationResult: Sendable {
        let url: URL
        /// 입력 소스로 고를 수 있는가. 앱을 켤 때는 꺼져 있어도 켜 달라고 하지 않아 false일 수 있다(2026-12-30 #330).
        let enabled: Bool
        let settingsRefreshWarning: String?
    }

    /// A bundle on disk is only a candidate. Call `isInstalled()` when
    /// reporting user-visible installation state; it also verifies TIS state.
    static func isInstalled() async -> Bool {
        await installationState() == .ready
    }

    /// 사용자에게 보여줄 설치 상태 3단계. (#32, 2026-09-19)
    /// 예전엔 `isInstalled()`의 Bool 하나라, 사용자가 시스템 설정에서 입력 소스를 "-"로
    /// 뺀 경우도 "미설치"로 표시됐다. 번들은 있는데 꺼진 상태를 구분해 메뉴에서 바로
    /// 다시 켤 수 있게 한다(역방향 연동).
    enum InstallationState: Equatable {
        case notInstalled
        /// 신뢰할 수 있는 번들은 있지만 TIS에서 활성(enabled)이 아님.
        case installedDisabled
        case ready
    }

    /// 두 설치 위치에 입력기 파일이 **없다고 확인됐는가**. 읽지 못하면 없다고 보지 않는다(끊어진 링크도 있는 것으로 친다).
    static func isMissingFromDisk(_ locations: [URL] = [RemovalObservation.userIME, RemovalObservation.systemIME]) -> Bool {
        locations.allSatisfy { RemovalObservation.absence(at: $0) == .alreadyAbsent }
    }

    static func installationState() async -> InstallationState {
        let trustedBundleExists = await InstallWork.run {
            installedBundleURL().map { isTrustedIMEBundle(at: $0) } ?? false
        }
        guard trustedBundleExists else { return .notInstalled }
        switch await MainActor.run(body: { inputSourceActivation() }) {
        // TIS가 우리를 아예 모르면(등록 자체가 없음) "꺼짐"이 아니라 미설치로 본다 —
        // 설치 버튼 경로가 등록까지 한다. (리뷰 M-3)
        case .notRegistered: return .notInstalled
        case .inputMethodOff, .modeOff: return .installedDisabled
        case .ready: return .ready
        }
    }

    /// Apple이 발급한 인증서로 서명됐고 메인 앱과 같은 Team인지 확인한다.
    /// 포크는 자기 Team으로 서명한 메인 앱/IME를 사용할 수 있다.
    static func isTrustedIMEBundle(at url: URL) -> Bool {
        isSameTeamSignedBundle(at: url)
    }

    /// Debug도 기본 검증. 미서명 개발 테스트는 haneul.debugSkipTeamCheck 명시 허용이 필요하다.
    static func isSameTeamSignedBundle(at url: URL) -> Bool {
        BundleTrust.isSameTeamSignedBundle(at: url)
    }

    /// 번들의 빌드 번호(CFBundleVersion, 단조증가 정수). 버전 비교용. 문자열
    /// 비교는 "10" < "9" 오류가 나므로 정수로 파싱한다. nil = 추출 실패. (H-03)
    static func buildNumber(at url: URL) -> Int? {
        BundleInfoFile.buildNumber(at: url)
    }

    /// 2026-09-21 (#19): 자동 업데이트로 앱이 교체된 뒤 첫 실행에서 "설치된 IME가 임베드본보다
    /// 오래됐는가"를 `AppCore`가 판단하는 데 쓰는 재료. 판단 자체는
    /// `IMERefreshDecision.shouldRefresh`(테스트 대상)에 있다. 설치본이 없으면 전부 nil.
    /// `installedURL`이 `systemInstallURL`이면 root 소유라 앱이 스스로 갈 수 없다.
    static func imeBuildNumbersForRefresh() -> (installed: Int?, bundled: Int?, installedURL: URL?) {
        guard let installed = installedBundleURL() else { return (nil, nil, nil) }
        return (buildNumber(at: installed), bundledIMEURL.flatMap(buildNumber(at:)), installed)
    }

    /// 시스템 도메인이 기준일 때도 사용자 잔재 삭제 실패를 성공으로 처리하지 않는다.
    private static func removeUserDomainLeftover() throws {
        try stopIMEProcess()
        let (target, state) = RemovalObservation.capture(installURL, identifier: imeBundleID)
        try requireReplaceable(state)
        if let target { try requireReplaceable(RemovalObservation.remove(target)) }
        try requireReplaceable(RemovalObservation.unregister([installURL], identifier: imeBundleID))
    }

    /// 2026-12-30 (#287, 리뷰 19): 예전엔 설치·교체가 막혀도 `uninstallFailed`를 던져, 설치를 누른 사람이 "IME 제거 실패: …"를 읽었다.
    private static func requireReplaceable(_ state: RemovalState) throws {
        if let reason = state.reason { throw IMEInstallError.replaceFailed(reason) }
    }

    /// 설치 교체도 실제 프로세스 종료를 재확인한다. 조회 실패·다른 실행본은 교체를 중단한다.
    static func stopIMEProcess(control: RemovalObservation.ProcessControl = .init()) throws {
        try requireReplaceable(RemovalObservation.stopIMEProcesses(control: control))
    }

    /// trusted source를 staging에 복사해 서명을 확인한 뒤, 바꾸기 직전에 실행 중인 IME를 멈추고 원자 교체한다.
    /// staging 준비·종료·교체가 실패하면 기존 설치본은 그대로 남는다.
    /// 2026-12-30 (#286, 리뷰 18): 예전엔 멈추기부터 했다. 준비가 계속 실패하면(디스크가 가득 참, 폴더에 쓸 수 없음) 앱을 켤 때마다
    /// 바꾸지도 못하면서 치던 입력만 끊었다.
    private static func atomicallyReplaceIMEBundle(at destination: URL, with source: URL, _ operations: DiskOperations) throws {
        let staging = ReplacementCopy.inputMethod.url(beside: destination)
        defer { try? FileManager.default.removeItem(at: staging) }
        try FileManager.default.copyItem(at: source, to: staging)
        guard operations.isTrusted(staging) else { throw IMEInstallError.untrustedBundle }
        try operations.stopIME()
        _ = try FileManager.default.replaceItemAt(destination, withItemAt: staging)
    }

    /// 2026-12-30 (#330): 첫 설치도 다 된 사본을 한 번에 놓는다. 예전엔 입력기 폴더 안에 바로 복사했다. 속이 덜 찼을 때 macOS가 그 폴더를 훑으면
    /// 입력기가 아닌 것으로 기억하고, 속이 차도 폴더의 수정 시각은 그대로라 다시 보지 않는다. 그러면 허용해도 켜지지 않고 입력 메뉴에도 없다(27.3.1 실측).
    /// 사본은 폴더 밖에 만든다. macOS는 그 시각을 초 단위로 견줘, 폴더 안에서 준비하면 같은 1초 안에 훑은 옛 목록이 그대로 남을 수 있다.
    private static func placeFirstIMEBundle(at destination: URL, from source: URL, _ operations: DiskOperations) throws {
        let fm = FileManager.default
        let folder = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: destination.deletingLastPathComponent(), create: true)
        defer { try? fm.removeItem(at: folder) }
        let copy = folder.appendingPathComponent(destination.lastPathComponent)
        try fm.copyItem(at: source, to: copy)
        guard operations.isTrusted(copy) else { throw IMEInstallError.untrustedBundle }
        try fm.moveItem(at: copy, to: destination)
    }

    /// 입력기 설치 판단이 쓰는 경로와 OS 동작. 2026-11-13 (#226, 리뷰 install-update-F-6): 예전엔 설치 판단(시스템 설치본 우선, 미신뢰 설치본 교체,
    /// 빌드 번호 가드, 복사 전 Team 검증)이 컴파일만 되고 시험에서 한 번도 실행되지 않았다. 시험이 임시 폴더의 가짜 번들로 그 판단을 실제로 돌리도록
    /// 경로·신뢰 판정·입력기 종료·LaunchServices 등록만 바꿔 끼울 수 있게 했다. 복사·원자 교체·빌드 번호 읽기는 그대로다. 제품은 항상 `live`다.
    struct DiskOperations {
        var systemURL: URL
        var userURL: URL
        var bundledURL: () -> URL?
        var isTrusted: (URL) -> Bool
        var stopIME: () throws -> Void
        var removeUserLeftover: () throws -> Void
        var register: (URL) throws -> Void
        var unregister: (URL) -> Void

        static var live: DiskOperations {
            DiskOperations(systemURL: systemInstallURL, userURL: installURL, bundledURL: { bundledIMEURL },
                           isTrusted: { isTrustedIMEBundle(at: $0) }, stopIME: { try stopIMEProcess() },
                           removeUserLeftover: { try removeUserDomainLeftover() },
                           register: { try registerWithLaunchServices(at: $0) }, unregister: { unregisterFromLaunchServices(at: $0) })
        }
    }

    /// - requestedByUser: 사용자가 설치 버튼을 눌렀는가. 그때만 입력 소스를 켜 달라고 한다(`InputSourceActivation.target`).
    @discardableResult
    static func installBundle(requestedByUser: Bool) async throws -> ActivationResult {
        let url = try await InstallWork.run {
            try installBundleOnDisk(.live)
        }
        try await registerWithTIS(at: url)
        // 2026-12-30 (#330): 예전엔 켠 뒤에 띄웠다. 이제 켤 때 사용자의 허용을 기다리므로, 허용하자마자 골라도 되게 먼저 띄운다.
        await launchIMEIfNeeded()
        return try await activateBundle(at: url, requestedByUser: requestedByUser)
    }

    /// 2026-11-05 (#146): 입력기 프로세스를 우리가 먼저 띄운다.
    /// 오너 첫 설치 로그(2026-11-05 21:27): 앱 안에서 하늘키보드를 고른 순간 시스템 imklaunchagent가
    /// `LaunchInputMethod() Error, status=-50`으로 입력기를 못 띄웠고 재시도도 없었다. 그래서 안내 입력칸에서
    /// 한글이 안 쳐졌다. 18초 뒤 메모를 열자 그 요청으로 입력기가 떴고, 돌아오니 쳐졌다.
    /// 입력기는 시작할 때 IMKServer가 연결 주소를 스스로 등록한다(같은 로그의 `setIMKXPCEndpoint`).
    /// 그래서 먼저 띄워 두면 실패한 경로를 타지 않는다. -50이 왜 나는지는 시스템 내부라 확인하지 못했다.
    /// 실행 중이면 아무것도 하지 않는다. 신뢰 검증을 통과한 설치본만 띄운다.
    @MainActor private static var launchInFlight = false

    /// 2026-12-30 (#287, 리뷰 38): 예전엔 '이미 떠 있음'과 '실패'가 모두 false라, 입력기를 띄우지 못해도 안내가 '하늘키보드 선택됨'만 보였다.
    enum LaunchResult {
        /// 실제로 띄웠다 — 입력칸의 세션을 다시 이어야 한다.
        case launched
        /// 이미 떠 있거나 다른 자리에서 띄우는 중이다.
        case notNeeded
        /// 설치본을 믿을 수 없거나 macOS가 열지 못했다.
        case failed
    }

    @MainActor @discardableResult
    static func launchIMEIfNeeded() async -> LaunchResult {
        guard !launchInFlight,
              NSRunningApplication.runningApplications(withBundleIdentifier: imeBundleID).isEmpty else { return .notNeeded }
        launchInFlight = true
        defer { launchInFlight = false }
        let trusted = await InstallWork.run { () -> URL? in
            guard let url = installedBundleURL(), isTrustedIMEBundle(at: url) else { return nil }
            return url
        }
        guard let trusted else { return .failed }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        do {
            _ = try await NSWorkspace.shared.openApplication(at: trusted, configuration: configuration)
            // 같은 로그에서 프로세스 시작부터 연결 주소 등록까지 0.8초였다. 등록 뒤에 입력칸 세션을 다시 잇게 기다린다.
            try? await Task.sleep(for: .seconds(1))
            return .launched
        } catch {
            haneulLog("HaneulKeyboard: 입력기 먼저 띄우기 실패 — \(error.localizedDescription)")
            return .failed
        }
    }

    static func installBundleOnDisk(_ operations: DiskOperations) throws -> URL {
        let fm = FileManager.default
        let system = operations.systemURL
        let user = operations.userURL
        // A system-domain install (from the build script) is canonical.
        // NEVER lay a second copy in the user domain on top of it — that's
        // exactly what produced the duplicated input-source rows. Instead,
        // clean any user-domain leftover and just (re)activate the canonical
        // bundle with TIS.
        if fm.fileExists(atPath: system.path) {
            guard operations.isTrusted(system) else {
                throw IMEInstallError.installedBundleUntrusted(system.path)
            }
            if fm.fileExists(atPath: user.path) {
                // (H-03 엣지) user-domain 잔재를 지우기 전에 IME를 정지한다 —
                // 실행 중인 번들을 삭제하면 강제 종료/불안정 위험이 있다. system이
                // canonical이므로 정지 후 잔재를 제거하고, 아래 system 번들
                // 재등록/활성화에서 IMK가 새로 기동한다. (leftover가 있을 때만
                // 정지하므로 평상시 실행 경로엔 영향 없음.)
                try operations.removeUserLeftover()
            }
            try operations.register(system)
            return system
        }

        let source = try trustedBundledIMEURL(operations)

        let inputMethodsDir = user.deletingLastPathComponent()
        try fm.createDirectory(at: inputMethodsDir, withIntermediateDirectories: true)

        if fm.fileExists(atPath: user.path) {
            // (H-02) 이미 깔린 user-domain 번들도 재등록 직전에 다시 신뢰 검증한다.
            // 손상/타 Team 번들이면 TIS에 넣지 말고, 우리가 들고 온 trusted
            // embedded copy로 교체한 뒤에만 계속 진행한다.
            if !operations.isTrusted(user) {
                try atomicallyReplaceIMEBundle(at: user, with: source, operations)
                operations.unregister(user)
                try operations.register(user)
                return user
            }
            // (H-03) 버전 가드 — 설치된 IME가 같거나 최신이면 복사하지 않고
            // 재등록/활성화만 한다. 이게 (a)구버전 앱의 다운그레이드 방지 +
            // (b)매 실행 비원자 교체 제거 + (c)실행 중인 IME를 안 건드림을 모두
            // 해결한다. 빌드 번호(CFBundleVersion)는 정수로 비교한다("10" < "9"
            // 같은 문자열 비교 오류 방지).
            let installedBuild = buildNumber(at: user)
            let bundledBuild = buildNumber(at: source)
            if let installedBuild, let bundledBuild, installedBuild >= bundledBuild {
                try operations.register(user)
                return user
            }
            // 진짜 업그레이드(번들 > 설치본) 또는 버전 정보 손상 → 교체한다.
            // 실행 중인 IME 번들을 그대로 바꾸면 OS가 강제 종료할 수 있으므로,
            // staging에 복사해 두고 프로세스를 확실히 종료한 뒤(종료 확인) 원자 교체한다.
            try atomicallyReplaceIMEBundle(at: user, with: source, operations)
        } else {
            try placeFirstIMEBundle(at: user, from: source, operations)
        }
        try operations.register(user)
        return user
    }

    /// 앱을 켤 때와 사용자가 ‘다시 켜기’를 눌렀을 때 설치된 입력기를 다시 등록·활성화한다. macOS 26 picker 가시성 회귀를
    /// 막기 위해 GUI 앱 안에서 TIS register/enable은 계속 수행하되, 설치본이 없으면
    /// 만들지 않는다 — 첫 설치는 명시적 설치 버튼 경로로만 한다. (H-01)
    /// 2026-12-30 (#330): 꺼진 입력기를 켜 달라고 하는 것은 사용자가 눌렀을 때만이다.
    /// 2026-12-30 (#286, 리뷰 22): 예전 주석은 시작할 때 복사를 절대 하지 않는다고 했지만 사실과 다르다. 서명이 깨졌거나 우리 Team이 아닌 설치본은
    /// 여기서도 앱 안의 사본으로 바꾼다(`prepareInstalledBundle`). 빌드가 낮은 설치본은 부르는 쪽(`AppCore.ensureIMEActive`)이 `installBundle`로 갱신한다(#19).
    @discardableResult
    static func activateInstalled(requestedByUser: Bool) async throws -> ActivationResult? {
        let url = try await InstallWork.run {
            try prepareInstalledBundle(.live)
        }
        guard let url else { return nil }
        try await registerWithTIS(at: url)
        if requestedByUser { await launchIMEIfNeeded() }
        return try await activateBundle(at: url, requestedByUser: requestedByUser)
    }

    static func prepareInstalledBundle(_ operations: DiskOperations) throws -> URL? {
        let fm = FileManager.default
        let system = operations.systemURL
        let user = operations.userURL
        if fm.fileExists(atPath: system.path) {
            guard operations.isTrusted(system) else {
                throw IMEInstallError.installedBundleUntrusted(system.path)
            }
            if fm.fileExists(atPath: user.path) {
                try operations.removeUserLeftover()
            }
            try operations.register(system)
            return system
        }

        guard fm.fileExists(atPath: user.path) else {
            return nil
        }

        if !operations.isTrusted(user) {
            let source = try trustedBundledIMEURL(operations)
            try atomicallyReplaceIMEBundle(at: user, with: source, operations)
            operations.unregister(user)
        }
        try operations.register(user)
        return user
    }

    // 2026-11-08 (#201): 입력기만 지우는 `uninstall()`을 없앴다(설정의 '입력기 제거' 버튼 삭제). 지우기는 전체 제거(`Uninstaller.run()`)만 한다.

    /// `do shell script ... with administrator privileges` — shows the
    /// standard macOS admin password dialog. Throws if the user cancels.
    /// (internal: Uninstaller's 전체 제거 reuses this for the system bundle.)
    /// 2026-12-30 (#342): `team`은 제거를 시작할 때 읽어 둔 것을 받는다. 여기서 읽으면 지금 실행본을 먼저 지운 뒤에는 읽지 못한다.
    static func removeWithAdminPrivileges(target: RemovalTarget, team: String?) throws {
        guard let team else {
            throw IMEInstallError.uninstallFailed("제품 Team을 확인하지 못해 관리자 삭제를 중단했어요")
        }
        let command = RemovalAdminScript(target: target, team: team)
        var errorInfo: NSDictionary?
        guard let script = NSAppleScript(source: command.appleScriptSource) else {
            throw IMEInstallError.uninstallFailed("관리자 권한 요청 스크립트 생성 실패")
        }
        script.executeAndReturnError(&errorInfo)
        if let errorInfo {
            let code = (errorInfo[NSAppleScript.errorNumber] as? NSNumber)?.intValue
            if code == -128 { throw RemovalCancelled() }
            // `do shell script`의 오류 번호는 셸의 종료 코드다. 이때는 아무것도 지우지 않았다.
            if command.leavesAppToUser(exitCode: code) { throw RemovalAppNeedsFinder() }
            if code == Int(RemovalAdminScript.mixedOwnership) { throw IMEInstallError.uninstallFailed("Finder에서 앱을 휴지통으로 옮겨 주세요") }
            throw IMEInstallError.uninstallFailed("관리자 삭제 실패 또는 대상 변경: \(errorInfo[NSAppleScript.errorMessage] as? String ?? "알 수 없는 오류")")
        }
    }

    @MainActor static func openInputSourcesSettings() {
        Task {
            let trustedBundleExists = await InstallWork.run {
                installedBundleURL().map { isTrustedIMEBundle(at: $0) } ?? false
            }
            do { try await InputSourceSettings.open(refreshInputMethodList: trustedBundleExists) }
            catch {
                let alert = NSAlert()
                alert.messageText = "키보드 설정을 확인해 주세요"
                alert.informativeText = error.localizedDescription
                alert.addButton(withTitle: "확인")
                NSApp.activate(ignoringOtherApps: true)
                alert.runModal()
            }
        }
    }

    private static func trustedBundledIMEURL(_ operations: DiskOperations) throws -> URL {
        guard let source = operations.bundledURL() else {
            throw IMEInstallError.bundleNotFound
        }

        // (H-01) 외부 코드를 사용자 입력기로 채택하지 않도록, 복사 전에 후보
        // 번들이 메인 앱과 같은 Team으로 서명됐는지 검증한다.
        guard operations.isTrusted(source) else {
            throw IMEInstallError.untrustedBundle
        }
        return source
    }

    /// 등록이 끝난 입력기를 입력 소스로 켠다.
    @MainActor
    private static func activateBundle(at url: URL, requestedByUser: Bool) async throws -> ActivationResult {
        // 켜 달라고 하면 시스템 설정이 열린다. 거기서 직접 추가할 수도 있으니 목록을 먼저 새로 읽게 한다.
        let warning = await InputSourceSettings.refreshAfterRegistration()
        let enabled = try await turnOnInputSource(.live, requestedByUser: requestedByUser)
        // 앱을 켤 때 꺼져 있는 것은 오류가 아니다. 메뉴와 설정이 꺼졌다고 말하고 켤 자리를 준다.
        if requestedByUser, !enabled { throw IMEInstallError.tisEnableFailed }
        return ActivationResult(url: url, enabled: enabled, settingsRefreshWarning: warning)
    }

    /// 입력 소스를 켜는 데 쓰는 macOS 동작. 시험은 실측한 대로 답하는 가짜를 넣는다. 제품은 항상 `live`다.
    @MainActor struct InputSourceOperations {
        var activation: @MainActor () -> InputSourceActivation
        /// macOS가 이미 허용한 입력기면 입력 메뉴의 목록을 다시 만들고 true.
        var rebuildList: @MainActor () async -> Bool
        var quitSettings: @MainActor () async -> Void
        var enable: @MainActor (InputSourceActivation.Target) -> Void
        var settingsInFront: @MainActor () -> Bool
        var refreshMenu: @MainActor () -> Void
        var sleep: @MainActor (Duration) async throws -> Void

        static var live: InputSourceOperations {
            InputSourceOperations(activation: { inputSourceActivation() }, rebuildList: { await EnabledInputSourceList.rebuildInNewProcess() },
                                  quitSettings: { await InputSourceSettings.quitBeforeEnabling() },
                                  enable: { requestEnabling($0) }, settingsInFront: { InputSourceSettings.isInFront },
                                  refreshMenu: { nudgeMenuBarPicker(forBundleID: imeBundleID) }, sleep: { try await Task.sleep(for: $0) })
        }
    }

    /// 꺼진 것을 켜 달라고 하고 켜질 때까지 기다린다. 켜졌으면 true.
    /// macOS는 시스템 설정을 앞으로 꺼내 `…활성화하도록 허용하겠습니까?`라고 묻는다(27.3.1 실측). 호출은 묻기도 전에 성공을 돌려주므로 상태로만 안다.
    /// 한 번에 하나만 묻고, 같은 것을 두 번 묻지 않는다(`InputSourceActivation.target`).
    @MainActor static func turnOnInputSource(_ operations: InputSourceOperations, requestedByUser: Bool) async throws -> Bool {
        let before = operations.activation()
        guard before != .notRegistered else { throw IMEInstallError.tisRegistrationMissing }
        // 지운 적이 있는 Mac이면 macOS는 이미 허용한 것으로 안다(#336). 물어도 바뀌는 것이 없으니 목록만 다시 만들게 한다.
        // 켜졌다고 보여도 입력 메뉴에는 없을 수 있어, 사용자가 눌렀으면 늘 먼저 확인한다.
        if requestedByUser, await operations.rebuildList() {
            for _ in 0..<InputSourceEnableWait.rebuildLimit where operations.activation() != .ready { try await operations.sleep(InputSourceEnableWait.interval) }
            if operations.activation() == .ready {
                operations.refreshMenu()
                return true
            }
        }
        guard before.target(requestedByUser: requestedByUser) != nil else { return before == .ready }
        var asked: Set<InputSourceActivation.Target> = []
        var wait = InputSourceEnableWait(requestedByUser: requestedByUser)
        while true {
            if let target = operations.activation().target(requestedByUser: requestedByUser), asked.insert(target).inserted {
                if requestedByUser { await operations.quitSettings() }
                operations.enable(target)
                wait = InputSourceEnableWait(requestedByUser: requestedByUser)
            }
            guard wait.continues(operations.activation(), settingsInFront: operations.settingsInFront()) else { break }
            try await operations.sleep(InputSourceEnableWait.interval)
        }
        guard operations.activation() == .ready else { return false }
        operations.refreshMenu()
        return true
    }

    private static let lsregisterPath = "/System/Library/Frameworks/CoreServices.framework/Versions/Current/Frameworks/LaunchServices.framework/Versions/Current/Support/lsregister"

    private static func registerWithLaunchServices(at url: URL) throws {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: lsregisterPath)
        task.arguments = ["-f", "-R", "-trusted", url.path]
        try task.run()
        task.waitUntilExit()
        // (위생-1) 실패를 조용히 삼키지 않고 로그로 남긴다. lsregister 실패는
        // TIS 등록(핵심)과 별개라 치명적이진 않지만 진단 가능해야 한다.
        if task.terminationStatus != 0 {
            haneulLog("HaneulKeyboard: lsregister 등록 실패 (status=\(task.terminationStatus)) — \(url.path)")
        }
    }

    /// Removes a stale copy from the LaunchServices database so it stops
    /// appearing as an extra row in the input-source list.
    private static func unregisterFromLaunchServices(at url: URL) {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: lsregisterPath)
        task.arguments = ["-u", url.path]
        try? task.run()
        task.waitUntilExit()
    }

    /// McBopomofo's InputSourceHelper pattern (MIT, learned 2026-05-17):
    /// register the bundle, then call TISEnableInputSource on our sources.
    /// macOS 12+ silently rejects the IME in the picker if TISEnableInputSource
    /// is not called from inside a signed+notarized GUI NSApplication context —
    /// which is exactly what this main app provides when launched by the user.
    ///
    /// IDEMPOTENT BY CONTRACT (2026-06-06): repeated TISRegisterInputSource /
    /// TISEnableInputSource calls pile DUPLICATE instances into Tahoe's
    /// input-source cache — the user's enabled list ballooned to 597 rows.
    /// So: register only if TIS doesn't already know our bundle, enable only
    /// what is currently disabled, and nudge only when something actually changed.
    @MainActor
    private static func registerWithTIS(at url: URL) throws {
        guard inputSourceActivation() == .notRegistered else { return }
        let status = TISRegisterInputSource(url as CFURL)
        guard status == noErr else { throw IMEInstallError.tisRegistrationFailed(status) }
    }

    /// 지금 macOS가 말하는 상태. 판단은 `InputSourceActivation`이 한다.
    @MainActor private static func inputSourceActivation() -> InputSourceActivation {
        .resolve((RemovalObservation.inputSources() ?? []).map(RemovalObservation.snapshot))
    }

    @MainActor private static func requestEnabling(_ target: InputSourceActivation.Target) {
        let id = target == .inputMethod ? imeBundleID : InputSwitcher.koreanModeID
        // 같은 줄이 겹쳐 있어도 한 번만 부른다. 부를 때마다 줄이 늘 수 있다(위의 2026-06-06 기록).
        guard let source = RemovalObservation.inputSources()?.first(where: { RemovalObservation.property($0, kTISPropertyInputSourceID) == id }) else {
            haneulLog("HaneulKeyboard: enable — \(id) not found in TIS list (skip)")
            return
        }
        let status = TISEnableInputSource(source)
        haneulLog("HaneulKeyboard: enable — asked macOS to turn on \(id) (status=\(status))")
    }

    private static func installedBundleURL() -> URL? {
        if FileManager.default.fileExists(atPath: systemInstallURL.path) { return systemInstallURL }
        if FileManager.default.fileExists(atPath: installURL.path) { return installURL }
        return nil
    }

    /// Fix for "first install needs a second app launch before menu-bar picker
    /// shows the IME". `TISEnableInputSource` updates the system input-source
    /// list (visible in System Settings) but TextInputMenuAgent — the daemon
    /// that draws the top-of-screen Korean/English (한/A) picker — doesn't always reflect the
    /// new source on the first install. A flip-flop select (briefly select
    /// our mode, then immediately revert) is the strongest documented signal
    /// that nudges TextInputMenuAgent into refreshing its menu.
    ///
    /// `killall TextInputMenuAgent` is blocked on macOS 26 Tahoe; flip-flop
    /// is the only userspace path that works without a reboot.
    private static func nudgeMenuBarPicker(forBundleID targetBundleID: String) {
        guard let all = TISCreateInputSourceList(nil, true)?.takeRetainedValue() as? [TISInputSource] else {
            return
        }
        var ourMode: TISInputSource?
        for source in all {
            guard let bundleIDPtr = TISGetInputSourceProperty(source, kTISPropertyBundleID),
                  TISGetInputSourceProperty(source, kTISPropertyInputModeID) != nil else {
                continue
            }
            let bundleID = Unmanaged<CFString>.fromOpaque(bundleIDPtr).takeUnretainedValue() as String
            if bundleID == targetBundleID {
                ourMode = source
                break
            }
        }
        guard let ourMode else {
            haneulLog("HaneulKeyboard: nudge — our IME mode not found in TIS list (skip)")
            return
        }

        // 2026-09-20 (#42, 리뷰 F-7): 암시적 언랩 제거 — TIS가 현재 자판을 못 돌려주는
        // 드문 상태에서 설치 도중 크래시하지 않게 InputSwitcher.currentSourceID와 같은
        // 옵셔널 처리로 통일한다. 되돌릴 원본이 없으면 nudge 자체를 건너뛴다(선택만 하고
        // 못 되돌리면 사용자의 활성 입력 소스가 바뀐 채 남는다).
        guard let original = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else {
            haneulLog("HaneulKeyboard: nudge — current input source unavailable (skip)")
            return
        }
        let selectStatus = TISSelectInputSource(ourMode)
        haneulLog("HaneulKeyboard: nudge — selected our IME (status=\(selectStatus))")

        // Revert on next run loop tick so TextInputMenuAgent gets two events
        // back-to-back (select-ours, select-original). The user perceives no
        // active-input-source change.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            let revertStatus = TISSelectInputSource(original)
            haneulLog("HaneulKeyboard: nudge — reverted to original source (status=\(revertStatus))")
        }
    }
}

enum IMEInstallError: LocalizedError {
    case bundleNotFound
    case untrustedBundle
    case installedBundleUntrusted(String)
    case tisRegistrationFailed(OSStatus)
    case tisRegistrationMissing
    case tisEnableFailed
    /// 설치·교체가 막혔다(실행 중인 입력기를 멈추지 못했거나 남은 사본을 치우지 못했다).
    case replaceFailed(String)
    /// 전체 제거의 관리자 삭제가 실패했다.
    case uninstallFailed(String)

    var errorDescription: String? {
        switch self {
        case .bundleNotFound:
            return "HaneulKeyboardIM.app을 찾을 수 없어요. 메인 앱과 같은 폴더(또는 Contents/Helpers)에 입력기 번들이 있어야 해요. (HaneulKeyboardIM.app not found — the IME bundle must sit next to the main app or under Contents/Helpers.)"
        case .untrustedBundle:
            return "입력기 번들의 서명을 믿을 수 없어요. 메인 앱과 같은 개발자(Team)로 서명된 HaneulKeyboardIM.app만 설치할 수 있어요. (Refusing to install an IME bundle not signed by the same Team as the main app.)"
        case .installedBundleUntrusted(let path):
            return "설치된 입력기 번들의 서명을 확인하지 못했어요: \(path). 믿을 수 있는 HaneulKeyboardIM.app으로 다시 설치한 뒤 다시 시도해 주세요. (Refusing to register an installed IME bundle whose signature or Team no longer matches the main app.)"
        case .tisRegistrationFailed(let status):
            return "입력기는 설치됐지만 입력 소스로 등록하지 못했어요. (TISRegisterInputSource: \(status))"
        case .tisRegistrationMissing:
            return "입력기는 설치됐지만 macOS 입력 소스 목록에 보이지 않아요. 다시 설치하거나 로그아웃한 뒤 다시 시도해 주세요."
        case .tisEnableFailed:
            return "입력기는 등록됐지만 켜지지 않았어요. 시스템 설정의 키보드 입력 소스에서 HaneulKeyboard를 켜 주세요."
        case .replaceFailed(let reason):
            return "입력기를 바꾸지 못했어요. " + (reason.hasSuffix(".") ? reason : reason + ".")
        case .uninstallFailed(let reason):
            return "IME 제거 실패: \(reason)"
        }
    }
}
