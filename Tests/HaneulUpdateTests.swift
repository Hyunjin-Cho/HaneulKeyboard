import AppKit
import Foundation
@testable import OnePercent

/// 정해 둔 주소에만 답하는 가짜 GitHub. 인터넷에는 아무것도 나가지 않는다.
final class UpdateServerStub: URLProtocol {
    static let latestPath = "/repos/Hyunjin-Cho/HaneulKeyboard/releases/latest"
    static func zipPath(_ tag: String) -> String { "/Hyunjin-Cho/HaneulKeyboard/releases/download/\(tag)/HaneulKeyboard_\(tag).zip" }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var replies: [String: Data] = [:]
    nonisolated(unsafe) private static var requests: [URLRequest] = []
    nonisolated(unsafe) private static var holding: String?
    nonisolated(unsafe) private static var held: (() -> Void)?

    static func reset() { lock.withLock { replies = [:]; requests = []; holding = nil; held = nil } }
    static var sent: [URLRequest] { lock.withLock { requests } }
    static var isHolding: Bool { lock.withLock { held != nil } }
    /// 이 주소의 다음 응답을 `release()`까지 붙잡는다. 앞의 절반은 먼저 보낸다.
    static func hold(_ path: String) { lock.withLock { holding = path } }
    static func release() { lock.withLock { () -> (() -> Void)? in defer { held = nil }; return held }?() }

    static func publish(_ tag: String, zip: Data? = Data(count: 100)) {
        var asset: [String: Any] = ["name": "HaneulKeyboard_\(tag).zip", "browser_download_url": "https://github.com" + zipPath(tag)]
        asset["size"] = zip?.count ?? 0
        let release: [String: Any] = ["tag_name": tag, "draft": false, "prerelease": false,
                                      "html_url": "https://github.com/Hyunjin-Cho/HaneulKeyboard/releases/tag/\(tag)",
                                      "assets": zip == nil ? [] : [asset]]
        let body = try! JSONSerialization.data(withJSONObject: release)
        lock.withLock { replies = [latestPath: body, zipPath(tag): zip ?? Data()] }
    }

    static func session() -> URLSession {
        let config = OnePercentUpdater.sessionConfiguration()
        config.protocolClasses = [UpdateServerStub.self]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let path = request.url!.path
        let (body, hold) = Self.lock.withLock { () -> (Data?, Bool) in
            Self.requests.append(request)
            let hold = Self.holding == path
            if hold { Self.holding = nil }
            return (Self.replies[path], hold)
        }
        let data = body ?? Data()
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: body == nil ? 404 : 200, httpVersion: "HTTP/1.1",
                                                              headerFields: ["Content-Length": "\(data.count)"])!, cacheStoragePolicy: .notAllowed)
        let half = hold ? data.count / 2 : data.count
        client?.urlProtocol(self, didLoad: data.prefix(half))
        let finish = { [self] in
            if half < data.count { client?.urlProtocol(self, didLoad: data.suffix(from: half)) }
            client?.urlProtocolDidFinishLoading(self)
        }
        if hold { Self.lock.withLock { Self.held = finish } } else { finish() }
    }
    override func stopLoading() {}
}

/// 임시 폴더에 놓은 가짜 응용 프로그램 폴더와, 실제 설정값(`HaneulUpdate.configuration`)·실제 저장 이름(`UpdateStore`)으로 도는 업데이터.
/// 바꿔 끼우는 것은 Apple 서명이 있어야 통과하는 검사와, 암호 창·앱 열기뿐이다. 내려받기·압축 풀기·교체는 실제로 한다.
@MainActor final class UpdateBench {
    let root: URL
    let defaults: UserDefaults
    let gate = ProductOperationGate()
    let version: String
    private(set) var updater: OnePercentUpdater!
    var clock = Date(timeIntervalSince1970: 4_070_908_800)   // 2099-01-01
    var admin = false
    var adminScripts: [AdminReplacementScript] = []
    var opened: [URL] = []
    var openError: OnePercentError?
    var onOpen: () -> Void = {}
    /// 켠 앱과 그 자리. 바꾼 뒤에는 `restart()`로 다시 켠다.
    var running: URL
    var place = AppMoveDecision.UpdatePlace.standard

    var app: URL { root.appendingPathComponent("Applications/HaneulKeyboard.app") }

    init(_ name: String, version: String = "2099.01.01", domain: String = TestPreferenceDomains.updater, keepSettings: Bool = false) throws {
        guard let root = resolvedTemporaryRoot("haneul-update-\(name)") else { throw CocoaError(.fileNoSuchFile) }
        self.root = root
        self.version = version
        defaults = keepSettings ? UserDefaults(suiteName: domain)! : TestPreferenceDomains.fresh(domain)
        running = root.appendingPathComponent("Applications/HaneulKeyboard.app")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Temp"), withIntermediateDirectories: true)
        try Self.makeApp(app, version: version, build: "100")
        restart()
    }

    /// 앱을 다시 켠 것처럼 같은 설정으로 업데이터를 새로 만든다.
    func restart() {
        let environment = OnePercentUpdater.Environment(
            currentVersion: { [version] _ in version }, currentBuild: { "100" }, currentIdentifier: { AppMoveDecision.mainAppBundleID },
            runningBundleURL: { [unowned self] in running }, applicationsDirectory: root.appendingPathComponent("Applications").path,
            temporaryDirectory: root.appendingPathComponent("Temp"),
            checks: BundleChecks(signedByTeam: { _, _ in true }, codesignValid: { _, _ in true }, notarizationAccepted: { _ in true }),
            strategy: { [unowned self] _ in admin ? .adminPrompt : .userAtomic }, verifyCopy: { _, _ in true },
            adminReplace: { [unowned self] script in adminScripts.append(script); throw OnePercentError.cancelled },
            relaunch: { [unowned self] url in opened.append(url); onOpen(); if let openError { throw openError } },
            firstCheckDelay: .zero)
        updater = OnePercentUpdater(configuration: HaneulUpdate.configuration(place: place, defaults: defaults), store: UpdateStore(defaults: defaults),
                                    session: UpdateServerStub.session(), now: { [unowned self] in clock }, gate: gate.shared, environment: environment)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    /// `tag`의 배포 ZIP을 배포 스크립트와 같은 명령으로 만들어 가짜 GitHub에 올린다.
    func publish(_ tag: String, build: String = "101", extra: [String: Any] = [:]) throws {
        let source = root.appendingPathComponent("release-\(UUID().uuidString)/HaneulKeyboard.app")
        try Self.makeApp(source, version: tag, build: build, extra: extra)
        let zip = source.deletingLastPathComponent().appendingPathComponent("release.zip")
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        task.arguments = ["-c", "-k", "--norsrc", "--keepParent", source.path, zip.path]
        try task.run(); task.waitUntilExit()
        UpdateServerStub.publish(tag, zip: try Data(contentsOf: zip))
    }

    static func makeApp(_ url: URL, version: String, build: String, extra: [String: Any] = [:]) throws {
        try FileManager.default.createDirectory(at: url.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        var info: [String: Any] = ["CFBundleIdentifier": AppMoveDecision.mainAppBundleID, "CFBundlePackageType": "APPL", "CFBundleVersion": build]
        let parts = version.components(separatedBy: "_")
        info["CFBundleShortVersionString"] = parts[0]
        info["HaneulReleaseSuffix"] = parts.count > 1 ? "_" + parts[1] : ""
        info.merge(extra) { _, new in new }
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: url.appendingPathComponent("Contents/Info.plist"))
        try Data("code".utf8).write(to: url.appendingPathComponent("Contents/MacOS/HaneulKeyboard"))
    }

    /// `path`(임시 폴더 기준)에 있는 사본을 켠다.
    func run(at path: String, place: AppMoveDecision.UpdatePlace) throws {
        running = root.appendingPathComponent(path, isDirectory: true)
        self.place = place
        try Self.makeApp(running, version: version, build: "100")
        restart()
    }

    static func version(of app: URL) -> String? {
        HaneulUpdate.releaseVersion(info: NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")) as? [String: Any])
    }
    /// `app`이 든 폴더의 이름 전부(숨김 포함).
    static func folder(of app: URL) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: app.deletingLastPathComponent().path)) ?? []).sorted() }
    var installedVersion: String? { Self.version(of: app) }
    var applicationsFolder: [String] { Self.folder(of: app) }
    /// 이 시험이 저장한 이름 전부.
    func storedNames(_ domain: String = TestPreferenceDomains.updater) -> Set<String> {
        Set((defaults.persistentDomain(forName: domain) ?? [:]).keys)
    }
}

/// 2026-12-30 (#305): 하늘키보드가 OnePercent를 쓰는 연결부. 확인·내려받기·검사·교체 자체는 OnePercent의 시험이 맡는다.
@MainActor enum HaneulUpdateTests {
    typealias Check = (Bool, String) -> Void
    private static let reopenText = "새 버전을 설치했지만 다시 열지 못했어요.\n메뉴바 앱을 종료한 뒤 하늘키보드를 다시 열어 주세요."

    static func run(_ check: Check) async {
        defer { UpdateServerStub.reset(); TestPreferenceDomains.clear(TestPreferenceDomains.updater); TestPreferenceDomains.clear(TestPreferenceDomains.launch) }
        settings(check)
        places(check)
        projectFile(check)
        versions(check)
        storeNames(check)
        screens(check)
        do {
            try await earlierSettings(check)
            try firstLaunch(check)
            try await checks(check)
            try await removal(check)
            try await install(check)
            try await inPlace(check)
            try await installProblems(check)
            try leftovers(check)
        } catch { check(false, "업데이트 연결 시험 준비·실행 실패: \(error)") }
        await sharedGate(check)
    }

    // MARK: - 설정값

    private static func settings(_ check: Check) {
        let defaults = TestPreferenceDomains.fresh(TestPreferenceDomains.updater)
        let c = HaneulUpdate.configuration(place: .standard, defaults: defaults)
        check(c.problems.isEmpty, "설정값: 쓸 수 있는 값 \(c.problems)")
        // 이미 깔린 앱이 이 값으로 새 버전을 찾는다. 하나라도 바꾸면 그 앱들의 업데이트가 끊긴다.
        check(c.repository == "Hyunjin-Cho/HaneulKeyboard" && c.teamIdentifier == "6RH6FXY82P" && c.bundleIdentifier == "com.hyunjincho.haneulkeyboard"
              && c.appFolderName == "HaneulKeyboard.app" && c.tagPrefix.isEmpty, "설정값: 저장소·Team·번들 ID·앱 이름")
        for tag in ["2026.12.30", "2026.12.30_hotfix1"] { check(c.assetFileName(forTag: tag) == "HaneulKeyboard_\(tag).zip", "설정값: 자산 이름 \(tag)") }
        check(c.versionSuffixInfoKey == "HaneulReleaseSuffix" && c.requireBuildIncrease, "설정값: 핫픽스 접미어, 빌드 번호도 커야 함")
        check(c.schedule == .monthly && c.automaticChecksByDefault, "설정값: 매월 1일, 처음에는 켜 둠")
        check(c.testRepository == nil, "설정값: 시험 저장소 없음")
        defaults.set("Hyunjin-Cho/HaneulKeyboard-updatetest", forKey: "haneul.updateRepoOverride")
        check(HaneulUpdate.configuration(defaults: defaults).testRepository == nil, "설정값: 허용 없이 적은 시험 저장소는 무시")
        defaults.set(true, forKey: "haneul.updateAllowUnofficialRepo")
        #if DEBUG
        check(HaneulUpdate.configuration(defaults: defaults).testRepository == "Hyunjin-Cho/HaneulKeyboard-updatetest", "설정값: Debug에서 두 키를 모두 적으면 시험 저장소")
        #else
        check(HaneulUpdate.configuration(defaults: defaults).testRepository == nil, "설정값: 배포판은 시험 저장소 설정을 모두 무시")
        #endif

        // 배포 스크립트가 ZIP을 검사할 때 쓰는 값과, 2026.11.17 앱의 상한. 갈라지면 스크립트를 통과한 ZIP을 앱이 거부한다.
        let mebibyte = 1024 * 1024, limits = c.limits
        let script = text("scripts/build_notarize_install.sh")
        let options = "--max-asset-mb \(limits.maxAssetBytes / mebibyte) --max-metadata-kb \(limits.maxMetadataBytes / 1024) --max-entries \(limits.archive.entries) "
            + "--max-unpacked-mb \(Int(limits.archive.bytes) / mebibyte) --unpack-seconds \(Int(limits.archive.seconds))"
        check(script.contains(options), "배포 스크립트: 앱과 같은 상한 \(options)")
        for option in ["--repository \(c.repository)", "--team \(c.teamIdentifier)", "--bundle-id \(c.bundleIdentifier)", "--app-name \(c.appName)",
                       "--scheme calendar", "--suffix-key \(c.versionSuffixInfoKey ?? "")"] {
            check(script.contains(option), "배포 스크립트: 앱과 같은 값 \(option)")
        }
        let legacy = text("scripts/legacy_update_rules.swift")
        check(limits.maxAssetBytes == 200 * mebibyte && legacy.contains("let legacyMaxAssetBytes = 200 * 1024 * 1024")
              && limits.archive == ArchiveLimits(entries: 2_000, bytes: UInt64(512 * mebibyte), seconds: 120)
              && legacy.contains("ArchiveLimits(entries: 2_000, bytes: 512 * 1024 * 1024, seconds: 120)"), "상한: 2026.11.17 앱과 같음")
    }

    /// 2026-12-30 (#316, 오너 결정): 앱이 있는 자리 → 설정값 → OnePercent가 새 버전을 놓는 자리.
    private static func places(_ check: Check) {
        let defaults = TestPreferenceDomains.fresh(TestPreferenceDomains.updater), home = FileManager.default.homeDirectoryForCurrentUser.path
        func decide(_ path: String, throughLink: Bool = false) -> (configuration: OnePercentConfiguration, target: Result<String, OnePercentError>) {
            let c = HaneulUpdate.configuration(place: AppMoveDecision.updatePlace(bundlePath: path, throughLink: throughLink), defaults: defaults)
            return (c, UpdateDecision.installTarget(runningBundlePath: path, configuration: c, isReadOnlyVolume: false))
        }
        let standard = decide("/Applications/HaneulKeyboard.app")
        check(standard.target == .success("/Applications/HaneulKeyboard.app"), "자리: /Applications의 앱은 전과 같음")
        // 관리자 암호로 바꾸는 길을 켠 설정은 다른 자리를 받아 주지 않아야 한다.
        check(standard.configuration.allowsAdministratorInstall && standard.configuration.installLocation == .applicationsFolder, "자리: 관리자 암호로 바꾸는 길은 /Applications/HaneulKeyboard.app에서만")
        for path in ["/Applications/하늘.app", "/Applications/Utilities/HaneulKeyboard.app", home + "/Applications/HaneulKeyboard.app",
                     home + "/Applications/하늘.app", home + "/Applications/도구/HaneulKeyboard.app"] {
            let label = path.replacingOccurrences(of: home, with: "~"), here = decide(path)
            check(here.configuration.installLocation == .inPlace && here.target == .success(path), "자리: 지금 있는 자리에서 바꿈 \(label)")
            check(!here.configuration.allowsAdministratorInstall, "자리: 관리자 암호로 바꾸는 길을 쓰지 않음 \(label)")
        }
        // 다운로드 폴더, 디스크 이미지, macOS가 임시 자리에서 켠 사본, 다른 계정이나 이름이 비슷한 폴더.
        for path in [home + "/Downloads/HaneulKeyboard.app", home + "/Desktop/Applications/HaneulKeyboard.app", "/Volumes/HaneulKeyboard/HaneulKeyboard.app",
                     "/private/var/folders/ab/T/AppTranslocation/X/d/HaneulKeyboard.app", home + "-other/Applications/HaneulKeyboard.app",
                     "/Users/Shared/Applications/HaneulKeyboard.app", home + "/ApplicationsBackup/HaneulKeyboard.app", "/ApplicationsBackup/HaneulKeyboard.app"] {
            let label = path.replacingOccurrences(of: home, with: "~"), away = decide(path)
            check((try? away.target.get()) == nil, "자리: 응용 프로그램 폴더 밖이면 바꾸지 않음 \(label)")
            check(!away.configuration.allowsAdministratorInstall, "자리: 관리자 암호로 바꾸는 길을 쓰지 않음 \(label)")
        }
        // 이 시험 앱은 임시 폴더에 있다. 업데이터의 설정은 지금 켠 앱의 자리로 정한다.
        check(HaneulUpdate.runningPlace == .outside && !HaneulUpdate.configuration(defaults: defaults).allowsAdministratorInstall, "자리: 지금 켠 앱의 자리로 정함")
        check(text("Sources/Update/HaneulUpdate.swift").contains("AppMoveDecision.updatePlace(bundlePath: bundle.path, throughLink: !RemovalObservation.pathSafety(bundle).reachedGoal)"), "자리: 켠 앱의 경로에 링크가 있는지 봄")
        // macOS는 링크를 풀어서 연다. 경로에 링크가 남아 있으면 터미널에서 바로 켠 것이고, 그 자리에는 새 앱을 놓을 수 없다.
        for path in [home + "/Applications/HaneulKeyboard.app", "/Applications/하늘.app", home + "/Desktop/HaneulKeyboard.app"] {
            let label = path.replacingOccurrences(of: home, with: "~"), linked = decide(path, throughLink: true)
            check((try? linked.target.get()) == nil, "자리: 링크로 켠 앱은 바꾸지 않음 \(label)")
            check(!linked.configuration.allowsAdministratorInstall, "자리: 링크로 켠 앱은 관리자 암호로도 바꾸지 않음 \(label)")
        }
    }

    /// 입력기에는 붙이지 않고, 메인 앱은 한국어 앱이라고 알린다.
    private static func projectFile(_ check: Check) {
        let project = text("project.yml")
        guard let app = project.range(of: "\n  HaneulKeyboard:\n"), let ime = project.range(of: "\n  HaneulKeyboardIM:\n") else { return check(false, "project.yml: 두 타깃") }
        let main = project[app.upperBound..<ime.lowerBound], input = project[ime.upperBound...]
        check(main.contains("- package: OnePercent"), "project.yml: 메인 앱에 OnePercent")
        check(main.contains("CFBundleDevelopmentRegion: ko\n") && main.contains("CFBundleLocalizations: [ko]\n"), "project.yml: 메인 앱의 언어는 한국어")
        check(!input.contains("package:") && !input.contains("CFBundleLocalizations"), "project.yml: 입력기는 OnePercent도 언어 선언도 없음")
        for folder in ["IMESources", "Shared"] {
            let files = (FileManager.default.enumerator(atPath: folder)?.allObjects as? [String] ?? []).filter { $0.hasSuffix(".swift") }
            check(!files.isEmpty && files.allSatisfy { !text("\(folder)/\($0)").contains("import OnePercent") }, "입력기 소스: OnePercent를 쓰지 않음 \(folder)")
        }
    }

    private static func versions(_ check: Check) {
        func version(_ info: [String: Any]) -> String? { HaneulUpdate.releaseVersion(info: info) }
        check(version(["CFBundleShortVersionString": "2026.10.15", "HaneulReleaseSuffix": "_hotfix2"]) == "2026.10.15_hotfix2", "공개 버전: 핫픽스")
        check(version(["CFBundleShortVersionString": "2026.10.15", "HaneulReleaseSuffix": ""]) == "2026.10.15", "공개 버전: 빈 접미어는 기본판")
        check(version(["CFBundleShortVersionString": "2026.9"]) == "2026.9", "공개 버전: 내부 후보 두 칸")
        for suffix in ["oops", "_hotfix", "_hotfix0", "hotfix1", "_hotfix1_hotfix1"] as [String] {
            check(version(["CFBundleShortVersionString": "2026.10.15", "HaneulReleaseSuffix": suffix]) == nil, "공개 버전: 모르는 접미어 거부 \(suffix)")
        }
        check(version(["CFBundleShortVersionString": "2026.10.15", "HaneulReleaseSuffix": 1]) == nil, "공개 버전: 접미어 꼴이 다르면 거부")
        check(version(["CFBundleShortVersionString": "2026.10_", "HaneulReleaseSuffix": "_hotfix1"]) == nil && version([:]) == nil, "공개 버전: 읽을 수 없으면 없음")
    }

    // MARK: - 저장 이름

    private static func storeNames(_ check: Check) {
        let configuration = HaneulUpdate.configuration()
        let names = OnePercentUpdater.storedKeys(configuration: configuration).map(UpdateStore.name)
        check(names.sorted() == ["haneul.updateAutoCheck", "haneul.updateAwaitingAsset", "haneul.updateIncompatibleUpdate", "haneul.updateInstalledTag",
                                 "haneul.updateLastCheck", "haneul.updateLastLaunchedVersion", "haneul.updateLastNotifiedVersion", "haneul.updateLatestVersion"],
              "저장 이름: OnePercent가 쓰는 값이 모두 예전 꼴의 이름으로 \(names)")
        check(Set(UpdateStore.names.values).count == UpdateStore.names.count, "저장 이름: 겹치지 않음")
        check(UpdateStore.name("haneul.update.somethingNew") == "haneul.update.somethingNew" && UpdateStore.name("other") == "other", "저장 이름: 모르는 이름은 그대로")
    }

    /// 2026.11.17이 남긴 설정으로 켰을 때. 자동 확인을 꺼 둔 사람에게 다시 켜지면 안 된다.
    private static func earlierSettings(_ check: Check) async throws {
        let bench = try UpdateBench("earlier")
        let lastCheck = Date(timeIntervalSince1970: 1_800_000_000)
        bench.defaults.set(false, forKey: "haneul.updateAutoCheck")
        bench.defaults.set(lastCheck, forKey: "haneul.updateLastCheck")
        bench.defaults.set("2099.01.01", forKey: "haneul.updateLatestVersion")
        bench.defaults.set("2099.01.01", forKey: "haneul.updateLastNotifiedVersion")
        bench.restart()
        let updater = bench.updater!
        check(!updater.automaticChecksEnabled, "옛 설정: 꺼 둔 새 버전 알림은 꺼진 채")
        check(updater.lastCheck == lastCheck && updater.latestVersion == "2099.01.01", "옛 설정: 마지막 확인과 최신 버전")
        UpdateServerStub.reset()
        UpdateServerStub.publish("2099.02.01")
        _ = HaneulUpdate.noteLaunch(updater, defaults: bench.defaults, onboardingDone: true)
        await updater.checkNow(userInitiated: false)
        updater.startAutomaticChecks()
        try await Task.sleep(for: .milliseconds(200))
        check(UpdateServerStub.sent.isEmpty, "옛 설정: 꺼 두었으면 스스로 묻지 않음")
        updater.stopAutomaticChecks()
        check(bench.defaults.object(forKey: "haneul.updateAutoCheck") as? Bool == false, "옛 설정: 꺼 둔 값을 고쳐 쓰지 않음")
        await updater.checkNow(showNotice: false)
        check(UpdateServerStub.sent.count == 1 && updater.latestVersion == "2099.02.01", "옛 설정: 직접 누르면 확인")
        check(!updater.automaticChecksEnabled && bench.defaults.object(forKey: "haneul.updateAutoCheck") as? Bool == false, "옛 설정: 직접 확인해도 꺼진 채")
        updater.setAutomaticChecksEnabled(true)
        check(bench.defaults.object(forKey: "haneul.updateAutoCheck") as? Bool == true, "옛 설정: 스위치는 같은 이름에 저장")
        updater.setAutomaticChecksEnabled(false)
        bench.restart()
        check(!bench.updater.automaticChecksEnabled, "옛 설정: 끈 것이 다시 켠 뒤에도 남음")
        check(try UpdateBench("fresh").updater.automaticChecksEnabled, "처음 설치: 새 버전 알림이 켜져 있음")
    }

    // MARK: - 업데이트 뒤 첫 실행 (#273)

    private static func firstLaunch(_ check: Check) throws {
        /// 앱을 한 번 켠다. nil이 아니면 설정에 완료 줄이 나온다.
        func launch(_ version: String, onboardingDone: Bool = true, fresh: Bool = false, _ stored: [String: String] = [:]) throws -> String? {
            let bench = try UpdateBench("launch", version: version, domain: TestPreferenceDomains.launch, keepSettings: !fresh)
            for (key, value) in stored { bench.defaults.set(value, forKey: "haneul.update" + key) }
            let result = HaneulUpdate.noteLaunch(bench.updater, defaults: bench.defaults, onboardingDone: onboardingDone)
            check(bench.updater.justUpdatedTo == result, "첫 실행 \(version): 완료 줄이 쓰는 값도 같음")
            check(bench.defaults.string(forKey: "haneul.updateLastLaunchedVersion") == version, "첫 실행 \(version): 실행한 버전을 기록")
            check(HaneulUpdate.noteLaunch(bench.updater, defaults: bench.defaults, onboardingDone: onboardingDone) == result, "첫 실행 \(version): 두 번 불러도 같은 답")
            return result
        }
        // 2026.11.17은 실행한 버전을 남기지 않았고, 앱 안 업데이트를 시작할 때 본 최신 번호만 남겼다.
        check(try launch("2026.12.30", fresh: true, ["LatestVersion": "2026.12.30"]) == "2026.12.30", "2026.11.17에서 앱 안 업데이트: 완료 줄이 나옴")
        check(try launch("2026.12.30") == nil, "2026.11.17에서 앱 안 업데이트: 다시 켜면 나오지 않음")
        check(try launch("2027.01.05") == "2027.01.05", "그다음 업데이트: 실행 기록보다 올라가면 나옴")
        check(try launch("2027.01.05_hotfix1") == "2027.01.05_hotfix1", "핫픽스 업데이트: 나옴")
        check(try launch("2026.12.30") == nil, "낮은 버전으로 되돌림: 나오지 않음")
        check(try launch("2026.12.30_hotfix1", fresh: true, ["LatestVersion": "2026.12.30_hotfix1"]) == "2026.12.30_hotfix1", "2026.11.17에서 핫픽스로: 나옴")
        check(try launch("2026.12.30", onboardingDone: false, fresh: true) == nil, "처음 설치: 나오지 않음")
        check(try launch("2026.12.30") == nil, "처음 설치한 다음 실행: 나오지 않음")
        check(try launch("2026.12.30", onboardingDone: false, fresh: true, ["LatestVersion": "2026.12.30"]) == nil, "시작하기를 마치지 않음: 나오지 않음")
        check(try launch("2026.12.30", fresh: true) == nil, "확인한 적 없음: 나오지 않음")
        check(try launch("2026.12.30", fresh: true, ["LatestVersion": "2027.01.05"]) == nil, "확인한 최신이 다른 버전: 나오지 않음")
        check(try launch("2026.12.30", fresh: true, ["LatestVersion": "2026.12.30_hotfix1"]) == nil, "핫픽스 번호가 다름: 나오지 않음")
        check(try launch("2026.11.17", fresh: true, ["LatestVersion": "2026.11.17"]) == nil, "기록을 남기지 않던 판 자신: 나오지 않음")
        check(try launch("2026.12.30", fresh: true, ["LatestVersion": "2026.12.30", "LastLaunchedVersion": "깨진 값"]) == nil, "실행 기록이 깨짐: 나오지 않음")

        for (version, line) in [("2026.12.30", "2026.12.30으로 업데이트했어요."), ("2026.11.17", "2026.11.17로 업데이트했어요."), ("2027.01.05_hotfix1", "2027.01.05_hotfix1로 업데이트했어요.")] {
            check(OnePercentText.updated(to: version) == line, "완료 줄: \(OnePercentText.updated(to: version))")
        }
        let updater = try UpdateBench("page").updater!
        check(updater.releasePageURL(forVersion: "2026.12.30_hotfix2")?.absoluteString
              == "https://github.com/Hyunjin-Cho/HaneulKeyboard/releases/tag/2026.12.30_hotfix2", "완료 줄: 바뀐 내용 주소")
        check(updater.releasePageURL(forVersion: "2026.12.30/../x") == nil, "완료 줄: 버전이 아니면 주소 없음")
    }

    // MARK: - 화면

    private static func screens(_ check: Check) {
        check(Bundle.main.preferredLocalizations == ["ko"] && Locale.preferredLanguages.first == "en", "시험 준비: 영어 Mac에서 켠 한국어 앱")
        func resolve(_ line: UpdateStatusPresentation.Line, install: Bool = false, cancel: Bool = false, menu: Bool = false,
                     error: OnePercentError? = nil, reopen: Bool = false) -> UpdateScreen {
            .resolve(UpdateStatusPresentation(line: line, showsInstallButton: install, showsCancelButton: cancel, showsMenuNotice: menu, error: error), reopenNeeded: reopen)
        }
        // 문장은 2026.11.17까지와 한 글자도 다르지 않아야 한다. 새로 생긴 것은 내려받는 비율뿐이다.
        check(resolve(.none) == UpdateScreen(line: .none), "화면: 최신이면 상태 줄 없음(#201)")
        check(resolve(.checking) == UpdateScreen(line: .checking, text: "확인 중…"), "화면: 확인 중 \(resolve(.checking))")
        let newVersion = UpdateScreen(line: .newVersion, text: "새 버전이 있어요.", showsInstallButton: true, showsMenuNotice: true)
        check(resolve(.newVersion, install: true, menu: true) == newVersion, "화면: 새 버전")
        check(resolve(.downloading(fraction: nil), cancel: true) == UpdateScreen(line: .downloading, text: "내려받는 중…", showsCancelButton: true), "화면: 받는 중")
        check(resolve(.downloading(fraction: 0.42), cancel: true).text == "내려받는 중… 42%", "화면: 받는 중의 비율 \(resolve(.downloading(fraction: 0.42)).text)")
        check(resolve(.verifying, cancel: true) == UpdateScreen(line: .verifying, text: "안전한 파일인지 확인하는 중…", showsCancelButton: true), "화면: 검사 중")
        check(resolve(.installing) == UpdateScreen(line: .installing, text: "설치 중이에요. 잠시 뒤 앱이 다시 열려요."), "화면: 설치 중에는 취소 없음")
        // 2026-12-30 (#287, 리뷰 5): 받을 새 버전이 있으면 실패한 뒤에도 설치 버튼과 메뉴 줄을 둔다.
        let failed = resolve(.newVersion, install: true, menu: true, error: .network("오프라인"))
        check(failed == UpdateScreen(line: .failed, text: "업데이트 오류: 네트워크 오류 — 오프라인 (network)", showsInstallButton: true, showsDownloadLink: true, showsMenuNotice: true), "화면: 실패 \(failed)")
        // 2026-12-30 (#324): 받은 파일을 믿을 수 없어서 멈췄으면 같은 릴리스로 보내지 않는다. 설치 버튼은 남는다.
        for error: OnePercentError in [.digestMismatch, .extractFailed("x"), .archiveRejected(.missingApp(appFolder: "HaneulKeyboard.app")), .verificationFailed([.notSignedByTeam])] {
            let state = resolve(.newVersion, install: true, menu: true, error: error)
            check(state.line == .failed && state.showsInstallButton && !state.showsDownloadLink, "화면: 믿을 수 없는 파일이면 직접 내려받기 없음 \(error.code)")
        }
        for error: OnePercentError in [.httpStatus(503), .rateLimited, .sizeMismatch(expected: 2, actual: 1), .translocated, .replaceFailed("x"), .fileSystem("x"), .administratorInstallDisabled] {
            check(resolve(.newVersion, install: true, menu: true, error: error).showsDownloadLink, "화면: 파일 탓이 아니면 직접 내려받기 있음 \(error.code)")
        }
        check(resolve(.none, error: .noRelease("a/b")) == UpdateScreen(line: .failed, text: OnePercentText.error(.noRelease("a/b"))), "화면: 새 버전을 모르면 오류만")
        check(resolve(.newVersion, install: true, menu: true, error: .cancelled) == newVersion, "화면: 스스로 취소한 것은 실패가 아님")
        // 2026-12-30 (#287, 리뷰 7): 깔린 새 버전을 다시 권하지 않고 먼저 종료하라고 한다.
        for state in [resolve(.none, reopen: true), resolve(.none, error: .relaunchFailed("x"), reopen: true), resolve(.none, error: .quitCancelled, reopen: true),
                      resolve(.newVersion, install: true, menu: true, error: .busy, reopen: true)] {
            check(state == UpdateScreen(line: .reopenNeeded, text: reopenText), "화면: 다시 열기 필요 \(state)")
        }
        check(resolve(.downloading(fraction: 0.5), cancel: true, reopen: true) == resolve(.downloading(fraction: 0.5), cancel: true), "화면: 더 새 버전을 받는 중이면 진행을 보임")
        let busy = [resolve(.checking), resolve(.downloading(fraction: 0.5), cancel: true), resolve(.verifying, cancel: true), resolve(.installing), resolve(.none, reopen: true)]
        check(busy.allSatisfy(\.isBusy) && ![resolve(.none), newVersion, failed].contains(where: \.isBusy), "화면: 진행 중에만 확인·설치를 막음")
        check(OnePercentText.cancel == "취소", "화면: 취소 버튼 글자")
    }

    // MARK: - 확인

    private static func checks(_ check: Check) async throws {
        let bench = try UpdateBench("check"), updater = bench.updater!
        var notices: [String] = []
        updater.onUpdateAvailable = { notices.append($0.tag) }
        UpdateServerStub.reset()
        UpdateServerStub.publish("2099.02.01")
        UpdateServerStub.hold(UpdateServerStub.latestPath)
        let pending = Task { await updater.checkNow(userInitiated: false) }
        while !UpdateServerStub.isHolding { try await Task.sleep(for: .milliseconds(2)) }
        check(updater.screen.line == .checking, "확인: 기다리는 동안 확인 중")
        UpdateServerStub.release()
        await pending.value
        check(updater.screen.line == .newVersion && updater.screen.showsInstallButton && updater.screen.showsMenuNotice && notices == ["2099.02.01"], "확인: 새 버전과 알림")
        // PRIVACY.md 9번이 적은 요청. 언어 설정이 나가지 않게 Accept-Language는 늘 en이다(2026-11-13 #226 오너 결정).
        let request = UpdateServerStub.sent.first
        check(request?.url?.absoluteString == "https://api.github.com" + UpdateServerStub.latestPath && request?.httpMethod == "GET" && request?.httpBody == nil, "확인: 묻는 주소")
        check(request?.allHTTPHeaderFields?.filter { ["Accept", "User-Agent", "Accept-Language"].contains($0.key) }
              == ["Accept": "application/vnd.github+json", "User-Agent": "HaneulKeyboard/2099.01.01", "Accept-Language": "en"]
              && updater.request(for: request!.url!).allHTTPHeaderFields?.count == 3, "확인: 넣는 헤더는 셋 \(request?.allHTTPHeaderFields ?? [:])")
        check(bench.storedNames() == ["haneul.updateLastCheck", "haneul.updateLatestVersion", "haneul.updateLastNotifiedVersion"], "확인: 예전 이름으로만 저장 \(bench.storedNames())")

        // 다시 켜면 받을 파일 정보는 없고 최신 번호만 남는다. 그래도 버튼과 메뉴 줄이 보인다(#227).
        bench.restart()
        check(bench.updater.screen.showsInstallButton && bench.updater.screen.showsMenuNotice && bench.updater.latestVersion == "2099.02.01", "확인: 다시 켠 뒤에도 설치 버튼")

        // 새 태그는 있는데 ZIP이 아직 없다(#286). 새 버전을 권하지 않고, 확인을 마친 것으로도 치지 않는다.
        let late = try UpdateBench("late")
        UpdateServerStub.publish("2099.02.01", zip: nil)
        await late.updater.checkNow(userInitiated: false)
        check(late.updater.screen == UpdateScreen(line: .failed, text: OnePercentText.error(.assetNotReady("2099.02.01"))) && late.updater.lastCheck == nil, "확인: ZIP이 아직 없음 \(late.updater.screen)")
        check(late.storedNames() == ["haneul.updateAwaitingAsset"], "확인: ZIP을 기다린다는 표시도 예전 꼴의 이름 \(late.storedNames())")
        late.clock += 60 * 60
        try late.publish("2099.02.01")
        await late.updater.checkNow(userInitiated: false)
        check(late.updater.screen.line == .newVersion && !late.storedNames().contains("haneul.updateAwaitingAsset"), "확인: 한 시간 뒤 ZIP이 올라오면 찾음")
    }

    // MARK: - 제거·설치와 겹칠 때

    private static func removal(_ check: Check) async throws {
        let bench = try UpdateBench("removal"), updater = bench.updater!
        UpdateServerStub.reset()
        UpdateServerStub.publish("2099.02.01")
        UpdateServerStub.hold(UpdateServerStub.latestPath)
        let pending = Task { await updater.checkNow() }
        while !UpdateServerStub.isHolding { try await Task.sleep(for: .milliseconds(2)) }
        // `AppCore.removeFullProduct`의 순서: 작업권 → 멈춤 → 설정 지우기.
        let token = bench.gate.begin(.removingProduct)!
        check(updater.suspend(), "제거: 확인하던 것을 멈춤")
        UpdateServerStub.release()
        await pending.value
        updater.setAutomaticChecksEnabled(false)
        _ = updater.noteLaunch()
        await updater.checkNow()
        await updater.checkNow(userInitiated: false)
        check(bench.storedNames().isEmpty, "제거: 늦은 응답도 스위치도 지운 설정을 다시 쓰지 않음 \(bench.storedNames())")
        check(updater.automaticChecksEnabled && UpdateServerStub.sent.count == 1 && updater.screen.line == .none, "제거: 멈춘 동안 묻지 않음")
        bench.gate.finish(token)
        updater.resume()
        await updater.checkNow()
        check(updater.screen.line == .newVersion && bench.defaults.string(forKey: "haneul.updateLatestVersion") == "2099.02.01", "제거가 끝나지 않음: 다시 확인할 수 있음")

        // 입력기 설치·제거 중에는 업데이트가 시작되지 않는다.
        for operation in [ProductOperationGate.Operation.installing, .activating, .removingInputMethod, .removingProduct] {
            let token = bench.gate.begin(operation)!
            await updater.installAvailableUpdate()
            check(bench.gate.operation == operation && updater.lastError == .busy && updater.screen.showsInstallButton && UpdateServerStub.sent.count == 2,
                  "작업권: \(operation.rawValue) 중에는 설치하지 않고 이유를 알림")
            bench.gate.finish(token)
        }
    }

    /// 앱이 만드는 그대로의 업데이터가 앱의 작업권을 쓴다.
    private static func sharedGate(_ check: Check) async {
        let gate = ProductOperationGate(), updater = HaneulUpdate.makeUpdater(gate: gate)
        let token = gate.begin(.installing)!
        await updater.checkNow()   // 작업권이 비어 있지 않으면 묻기 전에 돌아온다.
        check(updater.lastError == .busy, "작업권: 앱의 업데이터가 같은 작업권을 씀")
        gate.finish(token)
        check(gate.shared.begin("처음 보는 이름") != nil && gate.operation == .updating && gate.begin(.installing) == nil, "작업권: 모르는 작업도 작업 중")
    }

    // MARK: - 설치

    private static func install(_ check: Check) async throws {
        for (tag, build) in [("2099.02.01", "101"), ("2099.01.01_hotfix1", "102")] {
            let bench = try UpdateBench("install"), updater = bench.updater!
            try bench.publish(tag, build: build)
            await updater.checkNow(showNotice: false)
            UpdateServerStub.hold(UpdateServerStub.zipPath(tag))
            let installing = Task { await updater.installAvailableUpdate() }
            while !UpdateServerStub.isHolding { try await Task.sleep(for: .milliseconds(2)) }
            check(bench.gate.operation == .updating && bench.gate.begin(.removingProduct) == nil, "설치 \(tag): 받는 동안 작업권을 쥠")
            check(!updater.suspend(), "설치 \(tag): 받는 동안에는 제거를 시작하지 못함")
            check(updater.screen.line == .downloading && updater.screen.showsCancelButton && !updater.screen.showsInstallButton, "설치 \(tag): 받는 중과 취소 버튼")
            UpdateServerStub.release()
            await installing.value
            check(bench.installedVersion == tag && bench.opened == [bench.app], "설치 \(tag): 새 앱으로 바꾸고 엶 \(String(describing: updater.lastError))")
            check(bench.applicationsFolder == ["HaneulKeyboard.app"] && bench.gate.operation == nil, "설치 \(tag): 옆에 남은 것이 없고 작업권을 돌려줌")
            check(bench.defaults.string(forKey: "haneul.updateInstalledTag") == tag, "설치 \(tag): 깔린 태그 기록")
        }

        // 받는 도중 취소: 오류를 보이지 않고 다시 설치할 수 있다.
        let bench = try UpdateBench("cancel"), updater = bench.updater!
        try bench.publish("2099.02.01")
        await updater.checkNow(showNotice: false)
        UpdateServerStub.hold(UpdateServerStub.zipPath("2099.02.01"))
        let installing = Task { await updater.installAvailableUpdate() }
        while !UpdateServerStub.isHolding { try await Task.sleep(for: .milliseconds(2)) }
        updater.cancel()
        await installing.value
        check(updater.screen.line == .newVersion && updater.screen.showsInstallButton && bench.installedVersion == "2099.01.01" && bench.opened.isEmpty, "취소: 새 버전 줄로 돌아옴 \(updater.screen)")

        // 관리자 암호로 바꾸는 길. 비켜 둔 옛 앱의 이름은 `InterruptedReplacement`가 되돌릴 때 알아보는 이름과 같아야 한다.
        bench.admin = true
        await updater.installAvailableUpdate()
        let backup = bench.adminScripts.first?.backup
        check(bench.adminScripts.count == 1 && bench.adminScripts.first?.destination.path == bench.app.path, "관리자 교체: 응용 프로그램 폴더의 앱을 바꿈")
        check(backup.map { ReplacementCopy.previousApp.made($0.lastPathComponent, beside: bench.app) && $0.deletingLastPathComponent().path == bench.app.deletingLastPathComponent().path } == true,
              "관리자 교체: 비켜 둔 옛 앱의 이름 \(backup?.lastPathComponent ?? "없음")")
        check(updater.screen.line == .newVersion && updater.screen.showsInstallButton, "관리자 교체: 암호 창을 닫으면 새 버전 줄로 돌아옴")
    }

    /// 2026-12-30 (#316): 홈 폴더의 응용 프로그램 등에 둔 앱. 지금 있는 그 자리에서 바뀌고 그 앱이 다시 열린다.
    private static func inPlace(_ check: Check) async throws {
        for path in ["Home/Applications/HaneulKeyboard.app", "Home/Applications/도구/하늘.app"] {
            let bench = try UpdateBench("home")
            try bench.run(at: path, place: .inPlace)
            // 하다 만 업데이트의 사본은 앱 옆에 남는다. 앱을 켤 때 치운다.
            let staging = bench.running.deletingLastPathComponent().appendingPathComponent(UpdateReplacement.stagingPrefix(for: bench.running) + UUID().uuidString)
            try UpdateBench.makeApp(staging.appendingPathComponent("copy"), version: "2099.02.01", build: "101")
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -60 * 60)], ofItemAtPath: staging.path)
            _ = bench.updater.noteLaunch()
            for _ in 0..<500 where FileManager.default.fileExists(atPath: staging.path) { try await Task.sleep(for: .milliseconds(10)) }
            check(UpdateBench.folder(of: bench.running) == [bench.running.lastPathComponent], "제자리 \(path): 켤 때 그 옆의 남은 사본을 치움 \(UpdateBench.folder(of: bench.running))")

            check(UpdateReplacement.strategy(for: bench.running) == .userAtomic, "제자리 \(path): 내 계정 소유라 관리자 암호가 필요 없음")
            try bench.publish("2099.02.01")
            await bench.updater.checkNow(showNotice: false)
            check(bench.updater.screen.line == .newVersion && bench.updater.screen.showsInstallButton, "제자리 \(path): 설치할 수 없다는 말이 없음 \(bench.updater.screen)")
            await bench.updater.installAvailableUpdate()
            check(UpdateBench.version(of: bench.running) == "2099.02.01" && bench.opened == [bench.running] && bench.updater.lastError == nil,
                  "제자리 \(path): 그 앱을 바꾸고 다시 엶 \(String(describing: bench.updater.lastError))")
            check(UpdateBench.folder(of: bench.running) == [bench.running.lastPathComponent], "제자리 \(path): 옆에 남은 것이 없음")
            check(bench.installedVersion == "2099.01.01" && bench.adminScripts.isEmpty, "제자리 \(path): /Applications의 다른 사본은 그대로")

            // 내 권한으로 바꿀 수 없는 자리면 암호를 묻지 않고, 받기 전에 그렇게 말한다.
            let locked = try UpdateBench("locked")
            locked.admin = true
            try locked.run(at: path, place: .inPlace)
            try locked.publish("2099.02.01")
            await locked.updater.checkNow(showNotice: false)
            let asked = UpdateServerStub.sent.count
            await locked.updater.installAvailableUpdate()
            check(locked.updater.lastError == .administratorInstallDisabled && locked.adminScripts.isEmpty && UpdateServerStub.sent.count == asked,
                  "제자리 \(path): 관리자 암호로는 바꾸지 않음 \(String(describing: locked.updater.lastError))")
            check(UpdateBench.version(of: locked.running) == "2099.01.01" && locked.opened.isEmpty, "제자리 \(path): 바꿀 수 없으면 앱은 그대로")
        }
    }

    private static func installProblems(_ check: Check) async throws {
        // 새 앱은 깔렸는데 열지 못했거나, 이 앱이 꺼지지 않았다. 같은 버전을 다시 권하지 않는다.
        for error in [OnePercentError.relaunchFailed("시험"), .quitCancelled] {
            let bench = try UpdateBench("reopen"), updater = bench.updater!
            var notices = 0
            updater.onUpdateAvailable = { _ in notices += 1 }
            bench.openError = error
            try bench.publish("2099.02.01")
            await updater.checkNow(showNotice: false)
            await updater.installAvailableUpdate()
            check(bench.installedVersion == "2099.02.01" && updater.screen == UpdateScreen(line: .reopenNeeded, text: reopenText), "다시 열기 필요 \(error.code): \(updater.screen)")
            bench.clock += 40 * 24 * 60 * 60
            await updater.checkNow(userInitiated: false)
            check(updater.screen.line == .reopenNeeded && notices == 0, "다시 열기 필요 \(error.code): 그 뒤의 자동 확인도 같은 버전을 권하지 않음")
        }

        // 안내한 버전과 다른 앱이 든 ZIP. 바꾸지 않고 설치 버튼만 남긴다(2026-12-30 #324: `직접 내려받기`는 거둔다).
        let wrong = try UpdateBench("wrong")
        try wrong.publish("2099.02.01", extra: ["CFBundleShortVersionString": "2099.01.15"])
        await wrong.updater.checkNow(showNotice: false)
        await wrong.updater.installAvailableUpdate()
        let screen = wrong.updater.screen
        check(screen.line == .failed && screen.text.hasPrefix("업데이트 오류: 확인을 통과하지 못해 설치하지 않았어요") && screen.showsInstallButton && !screen.showsDownloadLink && screen.showsMenuNotice, "검사 실패: \(screen)")
        check(wrong.installedVersion == "2099.01.01" && wrong.opened.isEmpty && wrong.updater.latestVersion == "2099.02.01", "검사 실패: 앱은 그대로, 새 버전도 앎")

        // 응용 프로그램 폴더 밖에서 켠 사본.
        let elsewhere = try UpdateBench("elsewhere")
        try elsewhere.run(at: "Downloads/HaneulKeyboard.app", place: .outside)
        try elsewhere.publish("2099.02.01")
        await elsewhere.updater.checkNow(showNotice: false)
        let asked = UpdateServerStub.sent.count
        await elsewhere.updater.installAvailableUpdate()
        check(elsewhere.updater.screen.line == .failed && elsewhere.updater.lastError?.code == "notAtRequiredLocation" && UpdateServerStub.sent.count == asked,
              "다른 폴더에서 켠 사본: 내려받지 않고 이유를 알림 \(elsewhere.updater.screen.text)")
        check(elsewhere.installedVersion == "2099.01.01", "다른 폴더에서 켠 사본: 제자리의 앱을 건드리지 않음")

        // 이 Mac에서 열 수 없는 버전. 설치 버튼을 거두고 이유를 남긴다. 그 기록도 예전 꼴의 이름에 둔다.
        let old = try UpdateBench("system")
        try old.publish("2099.02.01", extra: ["LSMinimumSystemVersion": "99.0"])
        await old.updater.checkNow(showNotice: false)
        await old.updater.installAvailableUpdate()
        check(old.updater.screen.line == .failed && !old.updater.screen.showsInstallButton && !old.updater.screen.showsMenuNotice && old.installedVersion == "2099.01.01",
              "이 Mac에서 열 수 없는 버전: \(old.updater.screen)")
        check(old.storedNames().isSubset(of: Set(UpdateStore.names.values)) && old.storedNames().contains("haneul.updateIncompatibleUpdate"), "이 Mac에서 열 수 없는 버전: 기록 \(old.storedNames())")
    }

    // MARK: - 남은 사본

    /// 전체 제거가 부르는 청소는 OnePercent의 준비 사본만 지운다. 옛 판의 사본은 `InterruptedReplacement`가 조건을 더 보고 다룬다.
    private static func leftovers(_ check: Check) throws {
        let bench = try UpdateBench("leftovers")
        // 2026-12-30 (#316): 업데이트는 앱이 있는 자리에서 하므로 준비 사본도 그 옆에 남는다. 이름을 바꾼 앱의 사본은 그 이름을 쓴다.
        let apps = [bench.app] + ["Home/Applications/HaneulKeyboard.app", "Home/Applications/도구/하늘.app"].map(bench.root.appendingPathComponent)
        for app in apps.dropFirst() { try UpdateBench.makeApp(app, version: "2099.01.01", build: "100") }
        let staging = apps.map { $0.deletingLastPathComponent().appendingPathComponent(UpdateReplacement.stagingPrefix(for: $0) + UUID().uuidString) }
        let earlier = [ReplacementCopy.updatingApp, .previousApp].map { $0.url(beside: bench.app) }
        for url in staging + earlier { try UpdateBench.makeApp(url.appendingPathComponent("HaneulKeyboard.app"), version: "2099.01.01", build: "100") }
        HaneulUpdate.removeLeftovers(beside: apps)
        check(bench.applicationsFolder == (["HaneulKeyboard.app"] + earlier.map(\.lastPathComponent)).sorted(), "남은 사본: OnePercent의 것만 지움 \(bench.applicationsFolder)")
        check(staging.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) } && apps.allSatisfy { UpdateBench.version(of: $0) != nil }, "남은 사본: 앱마다 그 옆의 것을 지우고 앱은 그대로")
    }

    private static func text(_ path: String) -> String { (try? String(contentsOfFile: path, encoding: .utf8)) ?? "" }
}
