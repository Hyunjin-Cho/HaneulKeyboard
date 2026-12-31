import AppKit

/// 앱이 응용 프로그램 폴더 밖(압축 푼 위치·translocated 임시폴더)에서 실행되면
/// 사용자에게 묻고 /Applications로 옮긴 뒤 재실행한다.
///
/// macOS는 인터넷에서 받은(격리 속성) 앱을 Applications 밖에서 실행하면 읽기전용
/// 임시폴더로 복제해 돌리는데(App Translocation), 이 상태에서 메뉴바(MenuBarExtra)
/// 앱이 첫 실행에 status item을 못 그리는 문제가 있다. Applications로 옮기면
/// translocation이 풀려 항상 첫 실행에 정상 동작한다.
///
/// IME 보안: 외부 라이브러리(LetsMove 등) 없이 AppKit만으로 직접 구현 —
/// 의존성을 추가하지 않는다.
enum AppMover {
    /// 2026-11-07 (#176): 판단 결과를 돌려준다. 입력기 갱신 여부는 `AppLaunchSequence`가 이 값으로 정한다.
    /// 2026-12-30 (#286, 리뷰 36): `onOpenFailed` = 설치본을 열지 못해 이 인스턴스가 남는다. 건너뛴 시작의 나머지를 그때 한다(`AppLaunchCompletion`).
    @MainActor static func moveToApplicationsIfNeeded(onOpenFailed: @escaping @MainActor () -> Void) -> AppMoveOutcome {
        let fm = FileManager.default
        let bundleURL = Bundle.main.bundleURL
        // (review-0712 P2-1 / P3-8) 목적지 파일명은 항상 고정이고, 그 판단은
        // `AppMoveDecision`(InstallDecisions.swift)에 있다 — 테스트 하네스가
        // 검증한다. 예전엔 실행 중인 번들의 파일명을 그대로 목적지로 써서,
        // 사용자가 받은 앱을 SomeApp.app으로 바꿔 실행하면
        // /Applications/SomeApp.app(무관한 남의 앱)을 덮어썼다.
        let destURL = AppMoveDecision.destinationURL()

        // 이미 응용 프로그램 폴더(홈 폴더의 것 포함)에서 실행 중이면 아무것도 하지 않는다.
        guard !AppMoveDecision.isAlreadyInPlace(bundlePath: bundleURL.path) else { return .alreadyInPlace }

        let alert = NSAlert()
        alert.messageText = "HaneulKeyboard를 응용 프로그램 폴더로 옮길까요?"
        alert.informativeText = "압축을 푼 위치에서 바로 실행하면 macOS 보안 기능(앱 격리) 때문에 메뉴바 아이콘이 첫 실행에 안 뜰 수 있어요. 응용 프로그램 폴더로 옮기면 안정적으로 동작해요."
        alert.addButton(withTitle: "옮기고 다시 열기")
        alert.addButton(withTitle: "옮기지 않고 종료")
        alert.alertStyle = .informational
        NSApp.activate(ignoringOtherApps: true)
        // (#9) 옮기지 않으면 종료한다. translocated 상태로 메뉴바를 띄우면
        // "나중에"가 사실상 거절이 아니게 되어(시작하기 누르면 옮긴 것과 동일)
        // 사용자를 혼란시킨다 — 거절은 깔끔히 종료로 처리.
        guard alert.runModal() == .alertFirstButtonReturn else {
            InterruptedReplacement.restoreInsteadOfMoving()
            NSApp.terminate(nil)
            return .declined
        }

        do {
            if fm.fileExists(atPath: destURL.path) {
                // (review-0712 P2-1) 덮어쓰기 전에 목적지가 진짜 우리 앱인지
                // 확인한다. bundle ID가 다르거나 서명 Team이 다르면 남의 앱이므로
                // 절대 건드리지 않고 중단한다(빌드 번호만 보고 교체하던 예전
                // 로직은 무관한 앱의 데이터를 날릴 수 있었다).
                guard isOurApp(at: destURL) else {
                    let block = NSAlert()
                    block.messageText = "응용 프로그램 폴더에 다른 앱이 있어요"
                    block.informativeText = "\(destURL.path)이(가) HaneulKeyboard가 아니에요. 안전을 위해 덮어쓰지 않고 중단했어요. 그 앱을 옮기거나 이름을 바꾼 뒤 다시 시도해 주세요."
                    block.alertStyle = .warning
                    block.runModal()
                    return .blockedByOtherApp
                }
                // (H-02) 다운그레이드 방지 — /Applications의 기존 설치본이 더
                // 최신(빌드 번호 큼)이면 확인받는다. 취소하면 기존 최신본을 열고
                // 현재(구버전) 인스턴스는 종료한다.
                if let existing = buildNumber(at: destURL),
                   let incoming = buildNumber(at: bundleURL),
                   incoming < existing {
                    let warn = NSAlert()
                    warn.messageText = "이미 더 최신 버전이 설치돼 있어요"
                    warn.informativeText = "응용 프로그램 폴더의 HaneulKeyboard가 지금 실행한 버전보다 최신이에요. 그래도 이 (구)버전으로 덮어쓸까요?"
                    warn.addButton(withTitle: "기존 최신 버전 열기")
                    warn.addButton(withTitle: "구버전으로 덮어쓰기")
                    warn.alertStyle = .warning
                    if warn.runModal() == .alertFirstButtonReturn {
                        handOff(to: destURL, replacedInstalledCopy: false, failureTitle: "응용 프로그램 폴더의 앱을 여는 데 실패했어요", onOpenFailed: onOpenFailed)
                        return .openingExistingCopy
                    }
                }
            }
            // (H-02) 원자 교체 — 예전엔 destURL을 먼저 지워서 복사 실패 시 앱이 통째로 사라질 수 있었다.
            try placeCopy(of: bundleURL, at: destURL)
        } catch {
            InterruptedReplacement.restoreInsteadOfMoving()
            let fail = NSAlert()
            fail.messageText = "옮기지 못했어요"
            fail.informativeText = "Finder에서 직접 응용 프로그램 폴더로 드래그해 주세요.\n(\(error.localizedDescription))"
            fail.alertStyle = .warning
            fail.runModal()
            return .moveFailed
        }

        // 옮긴 앱을 새 인스턴스로 실행하고, 현재(임시/원위치) 인스턴스는 원본을 지운 뒤 종료.
        handOff(to: destURL, replacedInstalledCopy: true, failureTitle: "옮긴 앱을 여는 데 실패했어요", onOpenFailed: onOpenFailed,
                original: bundleURL.standardizedFileURL == destURL.standardizedFileURL ? nil : bundleURL)
        return .relaunchingMovedCopy
    }

    /// 설치본으로 넘겨준다. 2026-11-13 (#226, 리뷰 install-update-F-7): 응용 프로그램 폴더의 하늘키보드가 이미 실행 중이면 인스턴스를 하나 더 띄우지 않는다
    /// (판단은 `AppHandoffDecision`). 교체한 설치본이 옛 코드로 돌고 있으면 정상 종료를 요청해 끝난 것을 확인한 뒤 새로 열고, 기존 최신 버전이 실행 중이면
    /// 그것을 앞으로 가져오기만 한다. 끝나지 않으면 새로 띄우지 않고 직접 끈 뒤 다시 열어 달라고 알린다.
    /// 다른 인스턴스를 끝낸 뒤에야 열기 때문에 기다리는 동안(최대 10초) 이 창은 잠시 멈춘다. 실제 동작은 실기 확인 항목이다.
    private static func handOff(to destURL: URL, replacedInstalledCopy: Bool, failureTitle: String, onOpenFailed: @escaping @MainActor () -> Void,
                                original: URL? = nil) {
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: AppMoveDecision.mainAppBundleID).map {
            AppHandoffDecision.Instance(pid: $0.processIdentifier, bundlePath: $0.bundleURL?.path, terminated: $0.isTerminated)
        }
        switch AppHandoffDecision.action(replacedInstalledCopy: replacedInstalledCopy, others: others,
                                         destinationPath: destURL.path, selfPID: getpid()) {
        case .activate(let pid):
            NSRunningApplication(processIdentifier: pid)?.activate()
            NSApp.terminate(nil)
        case .quitThenOpen(let pids):
            let running = pids.compactMap(NSRunningApplication.init(processIdentifier:))
            running.forEach { $0.terminate() }
            let ended = AppHandoffDecision.waitUntilTerminated(timeout: 10, isTerminated: { running.allSatisfy(\.isTerminated) },
                                                              pause: { RunLoop.current.run(until: Date().addingTimeInterval($0)) })
            guard ended else {
                let busy = NSAlert()
                busy.messageText = "이미 켜져 있는 하늘키보드가 꺼지지 않았어요"
                busy.informativeText = "메뉴 막대의 하늘키보드를 종료한 뒤 응용 프로그램 폴더의 HaneulKeyboard를 열어 주세요."
                busy.alertStyle = .warning
                busy.runModal()
                quit(removing: original)
                return
            }
            openInstalledCopy(at: destURL, failureTitle: failureTitle, onOpenFailed: onOpenFailed, original: original)
        case .openNew:
            openInstalledCopy(at: destURL, failureTitle: failureTitle, onOpenFailed: onOpenFailed, original: original)
        }
    }

    /// 설치본을 새 인스턴스로 열고 현재 인스턴스를 끝낸다. 같은 번들 ID의 자기 자신이 떠 있어 새 인스턴스를 명시한다.
    private static func openInstalledCopy(at destURL: URL, failureTitle: String, onOpenFailed: @escaping @MainActor () -> Void, original: URL?) {
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: destURL, configuration: config) { _, error in
            DispatchQueue.main.async {
                // (L-03) 옮긴 앱 실행이 실패했는데 무조건 종료하면 메뉴바 앱이
                // 설명 없이 사라진다 — 에러를 알리고 현재 인스턴스는 유지한다.
                // 2026-11-13 (#226): '기존 최신 버전 열기'도 같은 처리를 한다(예전엔 오류를 무시하고 끝냈다).
                if let error {
                    let fail = NSAlert()
                    fail.messageText = failureTitle
                    fail.informativeText = "응용 프로그램 폴더의 HaneulKeyboard를 직접 실행해 주세요.\n(\(error.localizedDescription))"
                    fail.alertStyle = .warning
                    fail.runModal()
                    onOpenFailed()
                    return
                }
                quit(removing: original)
            }
        }
    }

    /// (#12) 옮긴 뒤 원본을 정리하고 끝낸다 — 안 지우면 원본도 LaunchServices에
    /// 등록돼 Launchpad에 중복으로 뜬다. (translocated 임시본은 읽기전용이라
    /// 삭제 실패할 수 있으나 OS가 자동 정리하므로 무방 — try?로 무시.)
    /// 2026-12-31 (#356): 옮긴 앱을 연 뒤에 지운다. 원본이 바탕화면·다운로드처럼 보호된 폴더에 있으면 macOS가 접근해도 되는지 묻고, 답할 때까지 지우기가 멈춘다.
    /// 예전엔 먼저 지워서 답하기 전에는 옮긴 앱이 열리지 않았다(가상 Mac 실측). 열지 못하면 이 인스턴스가 계속 도므로 원본도 남긴다.
    /// 답이 없으면 1분 뒤 원본을 남기고 끝낸다. 남아 있는 이 인스턴스가 전체 제거를 막는다(`RemovalMainAppOperations`).
    private static func quit(removing original: URL?) {
        guard let original else { return NSApp.terminate(nil) }
        DispatchQueue.global(qos: .userInitiated).async {
            discard(original)
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { NSApp.terminate(nil) }
    }

    /// 원본을 같은 볼륨의 임시 폴더로 한 번에 옮긴 뒤 지운다. 옮기지 못하면(접근 거절, 읽기 전용) 원본은 그대로 남는다.
    /// 2026-12-31 (#356): 제자리에서 하나씩 지우다 도중에 막히면 실행 파일이 없는 앱이 남는다(가상 Mac 실측: 172개 중 4개만 지워짐).
    @discardableResult static func discard(_ original: URL) -> Bool {
        let fm = FileManager.default
        guard let trash = try? fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: original, create: true) else { return false }
        defer { try? fm.removeItem(at: trash) }
        // `moveItem`은 볼륨이 다르면 복사하고 하나씩 지운다. 그러면 다시 도중에 막힐 수 있어 `rename`을 쓴다.
        return rename(original.path, trash.appendingPathComponent(original.lastPathComponent).path) == 0
    }

    /// 2026-11-07 (#176, 리뷰 install-update-F-3·F-10): 같은 볼륨의 staging에서 복사·검증·격리 해제를 끝낸 뒤에만 정본 경로에 놓는다.
    /// - 복사 도중 디스크/IO 오류가 나도 기존 설치본은 그대로이고 반쪽 앱이 남지 않는다. 예전 첫 설치는 정본 경로로 바로 복사해,
    ///   실패하면 반쪽 번들이 남아 다음 시도를 "다른 앱이 있어요"로 막았다(교체는 H-02 때부터 staging을 썼다).
    /// - `copyItem`은 격리 속성을 그대로 옮긴다(재현 확인). 그대로 두면 옮긴 앱이 다시 App Translocation으로 실행될 수 있어(추측, 실기기 확인 항목)
    ///   안쪽까지 벗긴다(`stripQuarantine(at:)`). 우리 앱임을 확인한 복사본에서만 벗긴다.
    static func placeCopy(of source: URL, at destination: URL,
                          verify: (URL) -> Bool = { isOurApp(at: $0) },
                          stripQuarantine: (URL) -> Void = { AppMover.stripQuarantine(at: $0) }) throws {
        let fm = FileManager.default
        let staging = ReplacementCopy.movingApp.url(beside: destination)
        defer { try? fm.removeItem(at: staging) }
        try fm.copyItem(at: source, to: staging)
        guard verify(staging) else { throw AppMoveError.untrustedCopy }
        stripQuarantine(staging)
        if fm.fileExists(atPath: destination.path) {
            _ = try fm.replaceItemAt(destination, withItemAt: staging)
        } else {
            try fm.moveItem(at: staging, to: destination)
        }
    }

    /// 격리 속성을 안쪽 파일까지 벗긴다. 없으면 xattr가 비영으로 끝날 수 있으므로 결과는 로그로만 남긴다.
    /// 2026-12-30 (#305): 업데이트 코드에 있던 것을 옮겼다(이제 여기서만 쓴다. 업데이트로 받은 앱의 격리는 OnePercent가 벗긴다).
    static func stripQuarantine(at app: URL) {
        let task = Process(), pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
        task.arguments = ["-dr", "com.apple.quarantine", app.path]
        task.standardOutput = pipe
        task.standardError = pipe
        do { try task.run() } catch {
            haneulLog("HaneulKeyboard: quarantine strip did not run: \(error.localizedDescription)")
            return
        }
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        task.waitUntilExit()
        if task.terminationStatus != 0, !output.isEmpty, !output.contains("No such xattr") {
            haneulLog("HaneulKeyboard: quarantine strip returned \(task.terminationStatus): \(output)")
        }
    }

    /// (review-0712 P2-1) 목적지 번들이 우리 제품인가.
    /// ① bundle ID가 우리 것이고 ② (Release) 코드 서명이 유효하며 메인 앱과
    /// 같은 Team Identifier일 때만 true. 하나라도 어긋나면 남의 앱으로 보고
    /// 교체하지 않는다. Debug 빌드는 미서명이라 ②를 건너뛰지만(IMEInstaller와
    /// 같은 정책) ①은 그대로 적용된다.
    /// bundle ID부터 확인해 아닐 때 서명 검사(느림)를 건너뛴다.
    private static func isOurApp(at url: URL) -> Bool {
        guard let bundleID = Bundle(url: url)?.bundleIdentifier,
              bundleID == AppMoveDecision.mainAppBundleID else { return false }
        return AppMoveDecision.canReplaceDestination(
            destinationBundleID: bundleID,
            isSameTeamSigned: IMEInstaller.isSameTeamSignedBundle(at: url)
        )
    }

    /// 번들의 빌드 번호(CFBundleVersion, 단조증가 정수). 다운그레이드 판별용. (H-02)
    static func buildNumber(at url: URL) -> Int? {
        BundleInfoFile.buildNumber(at: url)
    }
}

enum AppMoveError: LocalizedError, Equatable {
    case untrustedCopy
    var errorDescription: String? { "복사한 앱의 서명을 확인하지 못해 옮기지 않았어요" }
}
