import Foundation
import OnePercent

/// 앱 안 업데이트의 설정값과, 옛 판에서 이어받는 것. 확인·내려받기·검사·교체는 모두 OnePercent가 한다.
///
/// 2026-12-30 (#305): 직접 만든 업데이트 코드(2026-09-21 #19)를 그것을 일반화한 오너의 패키지 OnePercent로 바꿨다. 어느 커밋을 쓰는지는 project.yml에 적혀 있다.
/// 메인 앱에만 붙인다. 입력기는 네트워크를 쓰지 않는다.
enum HaneulUpdate {
    /// 배포판이 쓰는 값. 기본값과 다른 것만 이유를 적는다.
    static func configuration(place: AppMoveDecision.UpdatePlace = runningPlace, defaults: UserDefaults = .standard) -> OnePercentConfiguration {
        var configuration = OnePercentConfiguration(
            repository: "Hyunjin-Cho/HaneulKeyboard",
            teamIdentifier: "6RH6FXY82P",
            bundleIdentifier: AppMoveDecision.mainAppBundleID,
            appName: "HaneulKeyboard",
            versionScheme: versionScheme,
            versionSuffixInfoKey: versionSuffixKey,
            // 메뉴바 앱은 응용 프로그램 폴더에 있어야 한다(`AppMover`). 다른 곳에서 켠 사본을 새 버전으로 바꾸지 않는다.
            // 2026-12-30 (#316, 오너 결정): 홈 폴더의 것 등 응용 프로그램 폴더 안의 다른 자리면 지금 있는 그 자리에서 바꾼다.
            installLocation: place == .inPlace ? .inPlace : .applicationsFolder,
            defaultsKeyPrefix: UpdateStore.prefix,
            // 예전 상한 그대로. ZIP은 60MB 남짓이고 항목은 수백 개다. scripts/legacy_update_rules.swift의 옛 앱 상한과 같다.
            limits: Limits(maxAssetBytes: 200 * 1024 * 1024, maxMetadataBytes: 2 * 1024 * 1024,
                           archive: ArchiveLimits(entries: 2_000, bytes: 512 * 1024 * 1024, seconds: 120)))
        // 내 계정 소유가 아닌 앱(관리자가 대신 설치한 Mac 등)은 관리자 암호를 물어 바꾼다. 예전 업데이트 코드에도 있던 길이라 켜 둔다.
        // 2026-12-30 (#305): OnePercent는 이 길을 실제 암호 창으로 해 보기 전까지 기본으로 꺼 둔다. 배포 전 실기기 확인을 통과하지 못하면 끄고 낸다.
        // 2026-12-30 (#316): `/Applications`의 정해진 자리에서만 켠다. 그 설정은 위의 `.applicationsFolder`라 OnePercent도 다른 자리를 받지 않는다.
        configuration.allowsAdministratorInstall = place == .standard
        #if DEBUG
        // 시험 저장소. 두 키를 모두 적어야 하고, 앱을 켤 때 한 번 읽는다. 배포판에는 이 코드가 없다.
        if defaults.bool(forKey: "haneul.updateAllowUnofficialRepo") {
            configuration.testRepository = defaults.string(forKey: "haneul.updateRepoOverride")
        }
        #endif
        return configuration
    }

    /// 지금 실행 중인 앱의 자리.
    static var runningPlace: AppMoveDecision.UpdatePlace {
        let bundle = Bundle.main.bundleURL
        return AppMoveDecision.updatePlace(bundlePath: bundle.path, throughLink: !RemovalObservation.pathSafety(bundle).reachedGoal)
    }

    /// 설치·활성화·제거와 같은 작업권을 쓰는 업데이터.
    @MainActor static func makeUpdater(gate: ProductOperationGate) -> OnePercentUpdater {
        OnePercentUpdater(configuration: configuration(), defaults: UpdateStore(), gate: gate.shared)
    }

    // MARK: - 버전

    /// `YYYY.MM.DD`와 `_hotfixN`(#131). 두 칸짜리 내부 후보 번호도 비교한다.
    static let versionScheme = VersionScheme.calendar()
    private static let versionSuffixKey = "HaneulReleaseSuffix"

    /// 번들의 공개 버전. Apple 표준 버전(숫자)에 서명된 접미어를 붙인다. 읽을 수 없으면 nil.
    static func releaseVersion(info: [String: Any]?) -> String? {
        guard var version = info?["CFBundleShortVersionString"] as? String else { return nil }
        if let raw = info?[versionSuffixKey] {
            guard let suffix = raw as? String, suffix.isEmpty || suffix.hasPrefix("_hotfix") else { return nil }
            version += suffix
        }
        return versionScheme.isValid(version) ? version : nil
    }

    // MARK: - 업데이트 뒤 첫 실행 (#273)

    /// 실행한 버전을 남기지 않는 마지막 배포판. 그다음 판부터는 `noteLaunch()`가 남긴다.
    static let lastReleaseWithoutLaunchRecord = "2026.11.17"

    /// 실행할 때 한 번 부른다(앱 옮기기 판단이 끝나 남는 인스턴스에서). 업데이트 뒤 첫 실행이면 올라온 버전, 아니면 nil.
    @MainActor static func noteLaunch(_ updater: OnePercentUpdater, defaults: UserDefaults = .standard, onboardingDone: Bool) -> String? {
        if let earlier = earlierVersion(current: updater.currentVersion, lastLaunched: defaults.string(forKey: UpdateStore.lastLaunchedVersion),
                                        latestSeen: defaults.string(forKey: UpdateStore.latestVersion), onboardingDone: onboardingDone) {
            defaults.set(earlier, forKey: UpdateStore.lastLaunchedVersion)
        }
        let updated = updater.noteLaunch()
        if let updated { haneulLog("HaneulKeyboard: first launch after update to \(updated)") }
        return updated
    }

    /// 실행 기록이 없을 때, 옛 판에서 올라온 것이 확실하면 그 옛 판의 버전. OnePercent는 기록이 없으면 처음 설치로 본다.
    /// 옛 앱은 확인할 때마다 최신 번호를 저장하고 앱 안 업데이트는 그 결과로만 시작하므로, 저장된 번호가 지금 버전과 같으면 거기서 올라온 것이다.
    /// 처음 설치(전체 제거 뒤 포함)는 저장된 번호가 없거나 시작하기를 마치지 않았다.
    static func earlierVersion(current: String, lastLaunched: String?, latestSeen: String?, onboardingDone: Bool) -> String? {
        guard lastLaunched == nil, onboardingDone, let latestSeen, versionScheme.isSame(latestSeen, current) else { return nil }
        return lastReleaseWithoutLaunchRecord
    }

    // MARK: - 남은 사본

    /// 전체 제거 때, 하다 만 업데이트의 준비 사본과 임시 폴더를 지운다. 켤 때는 `noteLaunch()`가 지금 실행 중인 앱 옆을 스스로 치운다.
    /// 옛 업데이트 코드가 남긴 사본은 `InterruptedReplacement`가 맡는다.
    /// - apps: 앱의 자리. 준비 사본은 그 옆에 앱과 같은 이름으로 생긴다. 앱이 이미 없어도 된다.
    static func removeLeftovers(beside apps: [URL]) {
        for app in apps { OnePercentUpdater.removeLeftovers(configuration: configuration(), installedApp: app, olderThan: 0) }
    }
}

/// OnePercent의 저장값을 예전부터 쓰던 이름 그대로 읽고 쓴다. 이름을 바꾸면 자동 확인을 꺼 둔 사람에게 다시 켜진다.
/// 값의 꼴은 예전과 같아서 옮겨 적을 것이 없고, 옛 판으로 되돌아가도 그대로 읽힌다. (2026-12-30 #305)
final class UpdateStore: OnePercentStore {
    static let prefix = "haneul.update."
    static let automaticChecks = "haneul.updateAutoCheck"
    static let latestVersion = "haneul.updateLatestVersion"
    static let lastLaunchedVersion = "haneul.updateLastLaunchedVersion"

    /// OnePercent의 이름(접두어 뺀 것) → 저장하는 이름. 뒤의 셋은 OnePercent가 새로 남기는 값이다.
    static let names = [
        "automaticChecks": automaticChecks,
        "lastCheck": "haneul.updateLastCheck",
        "latestVersion": latestVersion,
        "lastNotifiedVersion": "haneul.updateLastNotifiedVersion",
        "lastLaunchedVersion": lastLaunchedVersion,
        "incompatibleUpdate": "haneul.updateIncompatibleUpdate",
        "awaitingAsset": "haneul.updateAwaitingAsset",
        "installedTag": "haneul.updateInstalledTag",
    ]

    private let defaults: UserDefaults
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    /// 표에 없는 이름(뒤의 판이 더한 값)은 받은 그대로 쓴다.
    static func name(_ key: String) -> String {
        guard key.hasPrefix(prefix) else { return key }
        return names[String(key.dropFirst(prefix.count))] ?? key
    }

    func object(forKey key: String) -> Any? { defaults.object(forKey: Self.name(key)) }
    func set(_ value: Any?, forKey key: String) { defaults.set(value, forKey: Self.name(key)) }
    func removeObject(forKey key: String) { defaults.removeObject(forKey: Self.name(key)) }
}
