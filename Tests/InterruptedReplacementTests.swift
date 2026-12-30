import Darwin
import Foundation

/// 2026-12-30 (#286, 리뷰 21): 교체 도중 꺼져 남은 숨김 사본을 지우고 되돌리는 판단. 임시 폴더의 가짜 번들만 쓴다.
/// 지우는 코드라, 지울 수 있는 상태를 먼저 만들어 두고 조건을 하나씩만 어긋나게 해서 그대로 남는지 본다.
@MainActor enum InterruptedReplacementTests {
    static let probeKey = "HANEUL_RESTORE_PROBE"
    private static let fm = FileManager.default

    static func run(_ check: (Bool, String) -> Void) {
        guard let root = resolvedTemporaryRoot("haneul-interrupted") else {
            check(false, "남은 사본 검사 준비: 임시 폴더 경로를 풀지 못함")
            return
        }
        defer { try? fm.removeItem(at: root) }
        names(check)
        do {
            try producers(in: root.appendingPathComponent("producers"), check)
            try cleanup(in: root.appendingPathComponent("cleanup"), check)
            try preserved(in: root.appendingPathComponent("preserved"), check)
            try inProgress(in: root.appendingPathComponent("progress"), check)
            try restore(in: root.appendingPathComponent("restore"), check)
            try restoreKept(in: root.appendingPathComponent("restore-kept"), check)
            try restoreInterrupted(in: root.appendingPathComponent("restore-killed"), check)
        } catch { check(false, "남은 사본 검사 준비·실행 실패: \(error)") }
        wiring(check)
    }

    // MARK: - 가짜 번들

    /// 응용 프로그램 폴더와 입력기 폴더 한 벌.
    private struct Fixture {
        let base: URL
        var app: URL { base.appendingPathComponent("Applications/HaneulKeyboard.app") }
        var ime: URL { base.appendingPathComponent("Input Methods/HaneulKeyboardIM.app") }

        init(_ base: URL) throws {
            self.base = base
            for body in [app, ime] { try FileManager.default.createDirectory(at: body.deletingLastPathComponent(), withIntermediateDirectories: true) }
        }
        func body(_ copy: ReplacementCopy) -> URL { copy == .inputMethod ? ime : app }

        /// 파일 시각(ctime)은 시험에서 되돌려 적을 수 없어 지금 시각을 `later`초 뒤로 넘긴다.
        func context(later: TimeInterval = 2 * 60 * 60, other: Bool = false,
                     trusted: @escaping (URL) -> Bool = { _ in true }) -> InterruptedReplacement.Context {
            var context = InterruptedReplacement.Context(otherInstance: other)
            context.app = app
            context.inputMethod = ime
            context.now = Date().addingTimeInterval(later)
            context.isTrusted = trusted
            return context
        }
    }

    @discardableResult
    private static func bundle(_ url: URL, _ text: String, identifier: String? = nil) throws -> URL {
        let identifier = identifier ?? (url.lastPathComponent.contains("HaneulKeyboardIM") ? RemovalObservation.imeID : RemovalObservation.mainID)
        try fm.createDirectory(at: url.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": identifier, "CFBundleVersion": "107"], format: .xml, options: 0)
            .write(to: url.appendingPathComponent("Contents/Info.plist"))
        try Data(text.utf8).write(to: url.appendingPathComponent("Contents/MacOS/app"))
        return url
    }
    private static func text(_ url: URL) -> String? { try? String(contentsOf: url.appendingPathComponent("Contents/MacOS/app"), encoding: .utf8) }
    private static func list(_ folder: URL) -> [String] { ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }
    private static func inode(_ url: URL) -> UInt64? { (try? fm.attributesOfItem(atPath: url.path))?[.systemFileNumber] as? UInt64 }
    private static func exists(_ url: URL) -> Bool { var info = stat(); return lstat(url.path, &info) == 0 }
    /// `URL`의 `==`는 끝의 `/`까지 본다. 있는 폴더로 만든 URL에는 `/`가 붙어 같은 자리도 달라 보인다.
    private static func same(_ a: URL, _ b: URL) -> Bool { a.path == b.path }

    // MARK: - 이름

    private static func names(_ check: (Bool, String) -> Void) {
        let app = URL(fileURLWithPath: "/fixture/HaneulKeyboard.app"), ime = URL(fileURLWithPath: "/fixture/HaneulKeyboardIM.app")
        let id = "0A1B2C3D-4E5F-4607-8899-AABBCCDDEEFF"
        for (copy, body, name) in [(ReplacementCopy.movingApp, app, ".HaneulKeyboard.app.staging-\(id)"), (.updatingApp, app, ".HaneulKeyboard.app.update-\(id)"),
                                   (.previousApp, app, ".HaneulKeyboard.app.old-\(id)"), (.inputMethod, ime, ".HaneulKeyboardIM.app.staging-\(id)")] {
            check(copy.url(beside: body, token: UUID(uuidString: id)!).path == "/fixture/\(name)" && copy.made(name, beside: body), "숨김 사본 이름: \(name)")
            let kinds: [ReplacementCopy] = copy == .inputMethod ? [.inputMethod] : [.movingApp, .updatingApp, .previousApp]
            check(kinds.filter { $0.made(name, beside: body) } == [copy], "숨김 사본 이름: 다른 단계와 섞이지 않음 \(name)")
        }
        for name in [".HaneulKeyboard.app.old-\(id.lowercased())", ".HaneulKeyboard.app.old-", ".HaneulKeyboard.app.old-\(id) 2", ".HaneulKeyboard.app.old-\(id).app",
                     ".HaneulKeyboard.app.old-{\(id)}", ".HaneulKeyboard.app.old-\(id.dropLast())", ".HaneulKeyboard.app.old-\(id)\n", ".HaneulKeyboard.app.old-\(id)\u{301}",
                     "HaneulKeyboard.app.old-\(id)", " .HaneulKeyboard.app.old-\(id)", ".haneulkeyboard.app.old-\(id)", ".HaneulKeyboard.old-\(id)", ".HaneulKeyboard.app.backup-\(id)",
                     ".HaneulKeyboard.app.old_\(id)", ".HaneulKeyboard.app..old-\(id)", ".HaneulKeyboard 2.app.old-\(id)", ".OtherApp.app.old-\(id)", ".HaneulKeyboardIM.app.staging-\(id)", id, ""] {
            check(!ReplacementCopy.allCases.contains { $0.made(name, beside: app) }, "숨김 사본 이름: 비슷하지만 우리 것이 아님 '\(name)'")
        }
    }

    /// 실제로 사본을 만드는 네 곳이 그 이름을 쓰는가. 여기가 어긋나면 남은 사본을 알아보지 못한다.
    private static func producers(in base: URL, _ check: (Bool, String) -> Void) throws {
        let f = try Fixture(base)
        let source = try bundle(base.appendingPathComponent("source/HaneulKeyboard.app"), "new")
        let bundled = try bundle(base.appendingPathComponent("source/HaneulKeyboardIM.app"), "new")
        var seen: [URL] = []

        try? AppMover.placeCopy(of: source, at: f.app, verify: { seen.append($0); return false })
        check(seen.count == 1 && ReplacementCopy.movingApp.made(seen[0].lastPathComponent, beside: f.app), "숨김 사본 이름: 앱 옮기기")

        seen = []
        let verified = Updater.VerifiedUpdate(app: source, identity: .init(bundleID: RemovalObservation.mainID, version: "1", build: "107"))
        try? Updater.replaceAtomically(destination: f.app, with: verified) { copy, _ in seen.append(copy); return false }
        check(seen.count == 1 && ReplacementCopy.updatingApp.made(seen[0].lastPathComponent, beside: f.app), "숨김 사본 이름: 업데이트")

        seen = []
        try bundle(f.ime, "old")
        _ = try? IMEInstaller.installBundleOnDisk(operations(f, bundled: bundled, trusted: { if !same($0, f.ime) && !same($0, bundled) { seen.append($0) }; return same($0, bundled) }))
        check(seen.count == 1 && ReplacementCopy.inputMethod.made(seen[0].lastPathComponent, beside: f.ime), "숨김 사본 이름: 입력기 교체")

        // 관리자 업데이트는 암호창이 떠야 돌아서 소스로만 본다. 이름을 따로 적은 곳도 없어야 한다.
        var written: [String] = []
        for path in ["Sources/Update/Updater.swift", "Sources/Install/AppMover.swift", "Sources/Install/IMEInstaller.swift"] {
            let code = ((try? String(contentsOfFile: path, encoding: .utf8)) ?? "").split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            if code.isEmpty { written.append("\(path) 못 읽음") }
            written += code.filter { line in [".staging-", ".update-", ".old-"].contains { line.contains($0) } }.map(String.init)
        }
        check(written.isEmpty, "숨김 사본 이름: 만드는 곳마다 따로 적지 않음 \(written)")
        let updater = (try? String(contentsOfFile: "Sources/Update/Updater.swift", encoding: .utf8)) ?? ""
        check(updater.contains("let old = ReplacementCopy.previousApp.url(beside: destination, token: token)"), "숨김 사본 이름: 관리자 업데이트의 백업")
    }

    private static func operations(_ f: Fixture, bundled: URL, trusted: @escaping (URL) -> Bool, stop: @escaping () -> Void = {}) -> IMEInstaller.DiskOperations {
        var operations = IMEInstaller.DiskOperations.live
        operations.systemURL = f.base.appendingPathComponent("none/HaneulKeyboardIM.app")
        operations.userURL = f.ime
        operations.bundledURL = { bundled }
        operations.isTrusted = trusted
        operations.stopIME = { stop() }
        operations.removeUserLeftover = {}
        operations.register = { _ in }
        operations.unregister = { _ in }
        return operations
    }

    // MARK: - 지우기

    private static func cleanup(in root: URL, _ check: (Bool, String) -> Void) throws {
        for bodyRequired in [true, false] {
            let label = bodyRequired ? "앱을 켤 때" : "전체 제거"
            for (index, copy) in ReplacementCopy.allCases.enumerated() {
                let f = try Fixture(root.appendingPathComponent("\(bodyRequired)-\(index)"))
                let body = f.body(copy)
                // 전체 제거 때 입력기는 이미 지운 뒤다. 본체가 없어도 지운다.
                if bodyRequired || copy != .inputMethod { try bundle(body, "본체") }
                let folder = body.deletingLastPathComponent()
                let leftovers = try [copy.url(beside: body), copy.url(beside: body)].map { try bundle($0, "남은 사본") }
                // 이름이 비슷한 남의 것들. 내용은 우리 번들과 똑같이 만들어 이름만으로 갈리는지 본다.
                let mark = copy.url(beside: body, token: UUID()).lastPathComponent
                for name in [String(mark.dropFirst()), mark + " 2", mark.lowercased(), ".\(body.lastPathComponent).backup", "HaneulKeyboard 2.app", ".Other.app.old-\(UUID().uuidString)"] {
                    try bundle(folder.appendingPathComponent(name), "남의 것")
                }
                let before = list(folder)
                let removed = InterruptedReplacement.removeLeftovers(bodyRequired: bodyRequired, f.context())
                check(Set(removed.map(\.path)) == Set(leftovers.map(\.path)) && leftovers.allSatisfy { !exists($0) }, "남은 사본(\(label)): 조건이 모두 맞으면 지움 \(copy)")
                check(list(folder) == before.filter { name in !leftovers.contains { $0.lastPathComponent == name } }, "남은 사본(\(label)): 본체와 이름이 비슷한 것은 그대로 \(copy)")
                check(InterruptedReplacement.removeLeftovers(bodyRequired: bodyRequired, f.context()).isEmpty, "남은 사본(\(label)): 다시 불러도 더 지우지 않음 \(copy)")
            }
        }
        // 다른 자리에서 나올 수 없는 이름은 보지 않는다.
        let f = try Fixture(root.appendingPathComponent("elsewhere"))
        try bundle(f.app, "본체"); try bundle(f.ime, "본체")
        let id = UUID().uuidString
        let strays = try [f.ime.deletingLastPathComponent().appendingPathComponent(".HaneulKeyboard.app.old-\(id)"),
                          f.ime.deletingLastPathComponent().appendingPathComponent(".HaneulKeyboardIM.app.old-\(id)"),
                          f.app.deletingLastPathComponent().appendingPathComponent(".HaneulKeyboardIM.app.staging-\(id)")].map { try bundle($0, "남의 것") }
        check(InterruptedReplacement.removeLeftovers(bodyRequired: false, f.context()).isEmpty && strays.allSatisfy { text($0) == "남의 것" }, "남은 사본: 우리가 만들지 않는 자리의 이름은 그대로")
    }

    /// 지울 수 있는 상태(위 `cleanup`이 지워지는 것을 본다)에서 한 가지만 어긋나게 하고 그대로 남는지 본다.
    private static func preserved(in root: URL, _ check: (Bool, String) -> Void) throws {
        typealias Context = InterruptedReplacement.Context
        let elsewhere = try bundle(root.appendingPathComponent("elsewhere/HaneulKeyboard.app"), "다른 곳의 앱")
        let hour = InterruptedReplacement.minimumAge
        // (이름, 켤 때만 보는 조건인가, 상태를 어긋나게 만들고 context를 돌려주는 일)
        let cases: [(String, Bool, (Fixture, URL) throws -> Context)] = [
            ("생긴 지 한 시간이 안 됨", false, { f, _ in f.context(later: hour - 60) }),
            ("방금 생김", false, { f, _ in f.context(later: 0) }),
            ("시계가 뒤로 감", false, { f, _ in f.context(later: -3 * hour) }),
            ("다른 하늘키보드 앱이 떠 있음", false, { f, _ in f.context(other: true) }),
            ("내 소유가 아님", false, { f, _ in var c = f.context(); c.uid += 1; return c }),
            ("서명이 우리 것이 아님", false, { f, leftover in f.context(trusted: { !same($0, leftover) }) }),
            ("번들 ID가 다름", false, { f, leftover in try bundle(leftover, "남은 사본", identifier: "com.example.other"); return f.context() }),
            ("복사하다 만 사본(Info.plist 없음)", false, { f, leftover in try fm.removeItem(at: leftover.appendingPathComponent("Contents/Info.plist")); return f.context() }),
            ("지금 실행 중인 번들", false, { f, leftover in var c = f.context(); c.runningBundle = leftover; return c }),
            ("폴더가 아니라 파일", false, { f, leftover in try fm.removeItem(at: leftover); try Data("파일".utf8).write(to: leftover); return f.context() }),
            ("폴더가 아니라 링크", false, { f, leftover in try fm.removeItem(at: leftover); try fm.createSymbolicLink(at: leftover, withDestinationURL: elsewhere); return f.context() }),
            ("그 폴더로 가는 길이 링크", false, { f, _ in
                let link = f.base.appendingPathComponent("linked")
                try fm.createSymbolicLink(at: link, withDestinationURL: f.app.deletingLastPathComponent())
                var c = f.context(); c.app = link.appendingPathComponent(f.app.lastPathComponent); return c
            }),
            ("확인하는 사이 다른 폴더로 바뀜", false, { f, leftover in
                var swapped = false
                return f.context(trusted: { url in
                    if same(url, leftover), !swapped {
                        swapped = true
                        try? fm.moveItem(at: leftover, to: f.base.appendingPathComponent("aside"))
                        _ = try? bundle(leftover, "남은 사본")
                    }
                    return true
                })
            }),
            ("본체가 없음", true, { f, _ in try fm.removeItem(at: f.app); return f.context() }),
            ("본체 서명이 깨짐", true, { f, _ in f.context(trusted: { !same($0, f.app) }) }),
            ("본체가 다른 앱", true, { f, _ in try bundle(f.app, "본체", identifier: "com.example.other"); return f.context() }),
            ("본체가 링크", true, { f, _ in try fm.removeItem(at: f.app); try fm.createSymbolicLink(at: f.app, withDestinationURL: elsewhere); return f.context() }),
        ]
        for (index, (label, launchOnly, prepare)) in cases.enumerated() {
            for bodyRequired in launchOnly ? [true] : [true, false] {
                let f = try Fixture(root.appendingPathComponent("\(index)-\(bodyRequired)"))
                try bundle(f.app, "본체")
                let leftover = try bundle(ReplacementCopy.previousApp.url(beside: f.app), "남은 사본")
                let context = try prepare(f, leftover)
                let before = list(f.app.deletingLastPathComponent())
                let removed = InterruptedReplacement.removeLeftovers(bodyRequired: bodyRequired, context)
                check(removed.isEmpty && list(f.app.deletingLastPathComponent()) == before && exists(leftover), "남은 사본 보존(\(bodyRequired ? "앱을 켤 때" : "전체 제거")): \(label)")
            }
            if launchOnly {
                let f = try Fixture(root.appendingPathComponent("\(index)-removal"))
                try bundle(f.app, "본체")
                let leftover = try bundle(ReplacementCopy.previousApp.url(beside: f.app), "남은 사본")
                let context = try prepare(f, leftover)
                check(InterruptedReplacement.removeLeftovers(bodyRequired: false, context).map(\.path) == [leftover.path], "남은 사본: 전체 제거는 본체를 따지지 않음 — \(label)")
            }
        }
        check(text(elsewhere) == "다른 곳의 앱", "남은 사본 보존: 링크가 가리키는 앱은 그대로")
        // 못 읽는 폴더는 조용히 지나간다.
        let f = try Fixture(root.appendingPathComponent("no-folder"))
        try fm.removeItem(at: f.app.deletingLastPathComponent())
        check(InterruptedReplacement.removeLeftovers(bodyRequired: false, f.context()).isEmpty && InterruptedReplacement.restoreApp(f.context()) == nil, "남은 사본: 폴더가 없으면 아무 일도 없음")
    }

    /// 실제 교체 함수가 도는 한가운데에서 정리를 부른다. ① 다른 계정의 교체는 보이지 않으므로 나이로, ② 교체 중에 Mac이 잠들었다 깨어나
    /// 오래돼 보이면 그 앱이 떠 있는 것으로 걸러야 한다. 켤 때와 전체 제거, 되돌리기 모두 본다.
    private static func inProgress(in root: URL, _ check: (Bool, String) -> Void) throws {
        func disturb(_ f: Fixture) -> Bool {
            [f.context(later: 0), f.context(later: 8 * 60 * 60, other: true)].allSatisfy { context in
                InterruptedReplacement.removeLeftovers(bodyRequired: true, context).isEmpty
                    && InterruptedReplacement.removeLeftovers(bodyRequired: false, context).isEmpty
                    && InterruptedReplacement.restoreApp(context) == nil
            }
        }
        for first in [true, false] {
            let f = try Fixture(root.appendingPathComponent("move-\(first)"))
            let source = try bundle(f.base.appendingPathComponent("source/HaneulKeyboard.app"), "새 앱")
            if !first { try bundle(f.app, "옛 앱") }
            var untouched = false
            try AppMover.placeCopy(of: source, at: f.app, verify: { staging in untouched = disturb(f) && text(staging) == "새 앱"; return true }, stripQuarantine: { _ in })
            check(untouched && text(f.app) == "새 앱" && list(f.app.deletingLastPathComponent()) == ["HaneulKeyboard.app"], "진행 중인 교체: 앱 옮기기(\(first ? "첫 복사" : "교체"))를 건드리지 않음")
        }
        do {
            let f = try Fixture(root.appendingPathComponent("update"))
            let source = try bundle(f.base.appendingPathComponent("source/HaneulKeyboard.app"), "새 앱")
            try bundle(f.app, "옛 앱")
            var untouched = false
            try Updater.replaceAtomically(destination: f.app, with: .init(app: source, identity: .init(bundleID: RemovalObservation.mainID, version: "1", build: "107"))) { staging, _ in
                untouched = disturb(f) && text(staging) == "새 앱"; return true
            }
            check(untouched && text(f.app) == "새 앱" && list(f.app.deletingLastPathComponent()) == ["HaneulKeyboard.app"], "진행 중인 교체: 업데이트를 건드리지 않음")
        }
        do {
            let f = try Fixture(root.appendingPathComponent("ime"))
            let bundled = try bundle(f.base.appendingPathComponent("source/HaneulKeyboardIM.app"), "새 입력기")
            try bundle(f.ime, "옛 입력기")
            var untouched = false
            _ = try IMEInstaller.installBundleOnDisk(operations(f, bundled: bundled, trusted: { !same($0, f.ime) }, stop: { untouched = disturb(f) }))
            check(untouched && text(f.ime) == "새 입력기" && list(f.ime.deletingLastPathComponent()) == ["HaneulKeyboardIM.app"], "진행 중인 교체: 입력기 교체를 건드리지 않음")
        }
        do {
            // 관리자 업데이트의 두 이동 사이: 옛 앱을 막 비켜 뒀고 본체 자리는 비어 있다. `mv`로 이름만 바꾼 폴더는 만든 지 오래됐어도 방금 생긴 것이다.
            let f = try Fixture(root.appendingPathComponent("admin"))
            try bundle(f.app, "옛 앱")
            try fm.setAttributes([.creationDate: Date(timeIntervalSince1970: 0), .modificationDate: Date(timeIntervalSince1970: 0)], ofItemAtPath: f.app.path)
            let backup = ReplacementCopy.previousApp.url(beside: f.app)
            try fm.moveItem(at: f.app, to: backup)
            check(disturb(f) && text(backup) == "옛 앱" && !exists(f.app), "진행 중인 교체: 관리자 업데이트의 두 이동 사이를 건드리지 않음")
        }
    }

    // MARK: - 되돌리기

    private static func restore(in root: URL, _ check: (Bool, String) -> Void) throws {
        let f = try Fixture(root.appendingPathComponent("only-backup"))
        let backup = try bundle(ReplacementCopy.previousApp.url(beside: f.app), "옛 앱")
        let number = inode(backup)
        check(InterruptedReplacement.restoreApp(f.context())?.path == f.app.path && text(f.app) == "옛 앱" && number != nil && inode(f.app) == number, "되돌리기: 백업만 있으면 그 폴더 그대로 제자리로")
        check(list(f.app.deletingLastPathComponent()) == ["HaneulKeyboard.app"], "되돌리기: 백업 이름은 남지 않음")
        check(InterruptedReplacement.restoreApp(f.context()) == nil && text(f.app) == "옛 앱", "되돌리기: 본체가 있으면 아무 일도 없음")

        // 여럿이면 가장 나중에 비켜 둔 것. 나머지는 본체가 생겼으니 정리가 지운다.
        let many = try Fixture(root.appendingPathComponent("many"))
        for name in ["첫째", "둘째", "셋째"] {
            try bundle(ReplacementCopy.previousApp.url(beside: many.app), name)
            usleep(2_000)
        }
        check(InterruptedReplacement.restoreApp(many.context())?.path == many.app.path && text(many.app) == "셋째", "되돌리기: 백업이 여럿이면 가장 나중 것")
        check(InterruptedReplacement.removeLeftovers(bodyRequired: true, many.context()).count == 2 && list(many.app.deletingLastPathComponent()) == ["HaneulKeyboard.app"] && text(many.app) == "셋째",
              "되돌리기: 되돌린 뒤에는 나머지 백업을 지움")
        // 가장 나중 것이 깨졌으면 온전한 것을 고른다.
        let broken = try Fixture(root.appendingPathComponent("broken-latest"))
        let good = try bundle(ReplacementCopy.previousApp.url(beside: broken.app), "온전함")
        usleep(2_000)
        try bundle(ReplacementCopy.previousApp.url(beside: broken.app), "깨짐")
        check(InterruptedReplacement.restoreApp(broken.context(trusted: { same($0, good) }))?.path == broken.app.path && text(broken.app) == "온전함", "되돌리기: 서명이 깨진 백업은 건너뜀")
    }

    private static func restoreKept(in root: URL, _ check: (Bool, String) -> Void) throws {
        typealias Context = InterruptedReplacement.Context
        let elsewhere = try bundle(root.appendingPathComponent("elsewhere/HaneulKeyboard.app"), "다른 곳의 앱")
        let cases: [(String, (Fixture, URL) throws -> Context)] = [
            ("방금 생김", { f, _ in f.context(later: 0) }),
            ("다른 하늘키보드 앱이 떠 있음", { f, _ in f.context(other: true) }),
            ("다른 계정 소유", { f, _ in var c = f.context(); c.uid += 1; return c }),
            ("서명이 우리 것이 아님", { f, _ in f.context(trusted: { _ in false }) }),
            ("번들 ID가 다름", { f, backup in try bundle(backup, "옛 앱", identifier: "com.example.other"); return f.context() }),
            ("지금 실행 중인 번들", { f, backup in var c = f.context(); c.runningBundle = backup; return c }),
            ("백업이 링크", { f, backup in try fm.removeItem(at: backup); try fm.createSymbolicLink(at: backup, withDestinationURL: elsewhere); return f.context() }),
            ("본체 자리에 끊어진 링크", { f, _ in try fm.createSymbolicLink(atPath: f.app.path, withDestinationPath: "/nonexistent/haneul"); return f.context() }),
            ("본체 자리에 파일", { f, _ in try Data("파일".utf8).write(to: f.app); return f.context() }),
            ("본체 자리에 빈 폴더", { f, _ in try fm.createDirectory(at: f.app, withIntermediateDirectories: false); return f.context() }),
            // 확인하는 사이 다른 앱(새로 받은 앱)이 그 자리에 놓였다. 보통의 이름 바꾸기는 빈 폴더를 덮어쓴다.
            ("확인하는 사이 본체 자리에 폴더가 생김", { f, _ in f.context(trusted: { _ in try? fm.createDirectory(at: f.app, withIntermediateDirectories: false); return true }) }),
        ]
        for (index, (label, prepare)) in cases.enumerated() {
            let f = try Fixture(root.appendingPathComponent("\(index)"))
            let backup = try bundle(ReplacementCopy.previousApp.url(beside: f.app), "옛 앱")
            let context = try prepare(f, backup)
            let restored = InterruptedReplacement.restoreApp(context)
            check(restored == nil && exists(backup) && text(f.app) == nil, "되돌리지 않음: \(label)")
        }
        // 응용 프로그램 폴더에 쓸 수 없는 계정이다. 되돌리지도 지우지도 못하고 그대로 둔다(관리자 암호를 묻지 않는다).
        do {
            let f = try Fixture(root.appendingPathComponent("read-only"))
            let folder = f.app.deletingLastPathComponent()
            let backup = try bundle(ReplacementCopy.previousApp.url(beside: f.app), "옛 앱")
            try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
            defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
            check(InterruptedReplacement.restoreApp(f.context()) == nil && InterruptedReplacement.removeLeftovers(bodyRequired: false, f.context()).isEmpty
                  && text(backup) == "옛 앱" && !exists(f.app), "되돌리지 않음: 폴더에 쓸 권한이 없음")
        }
        // 준비 사본은 백업이 아니다. 검증이 끝나기 전에 꺼진 것일 수 있어 앱 자리에 놓지 않는다.
        for copy in [ReplacementCopy.movingApp, .updatingApp] {
            let f = try Fixture(root.appendingPathComponent("\(copy)"))
            let staging = try bundle(copy.url(beside: f.app), "준비 사본")
            check(InterruptedReplacement.restoreApp(f.context()) == nil && text(staging) == "준비 사본" && !exists(f.app), "되돌리지 않음: 준비 사본 \(copy)")
        }
    }

    /// 되돌리는 도중 또 꺼져도 앱이 사라지지 않는다. 자식 프로세스가 되돌리기를 되풀이하는 동안 아무 때나 SIGKILL로 끊고, 두 이름 중 하나로 온전히 남았는지 본다.
    private static func restoreInterrupted(in root: URL, _ check: (Bool, String) -> Void) throws {
        var intact = 0, problems: [String] = []
        let rounds = 8
        for round in 0..<rounds {
            let f = try Fixture(root.appendingPathComponent("\(round)"))
            let backup = try bundle(ReplacementCopy.previousApp.url(beside: f.app), "옛 앱")
            for index in 0..<60 { try Data(repeating: UInt8(index), count: 4096).write(to: backup.appendingPathComponent("Contents/\(index)")) }
            let child = Process()
            child.executableURL = Bundle.main.executableURL
            child.environment = ProcessInfo.processInfo.environment.merging([probeKey: f.base.path]) { _, new in new }
            child.standardOutput = FileHandle.nullDevice
            child.standardError = FileHandle.nullDevice
            try child.run()
            // 되풀이가 시작됐다는 표시를 기다린 뒤 조금 있다가 끊는다.
            let started = f.base.appendingPathComponent("started")
            for _ in 0..<3_000 where !exists(started) && child.isRunning { usleep(10_000) }
            usleep(UInt32.random(in: 1_000...40_000))
            let running = child.isRunning
            kill(child.processIdentifier, SIGKILL)
            child.waitUntilExit()
            let names = list(f.app.deletingLastPathComponent())
            let survivor = f.app.deletingLastPathComponent().appendingPathComponent(names.first ?? "없음")
            let complete = text(survivor) == "옛 앱" && (0..<60).allSatisfy { (try? Data(contentsOf: survivor.appendingPathComponent("Contents/\($0)"))) == Data(repeating: UInt8($0), count: 4096) }
            if running && names.count == 1 && complete && (same(survivor, f.app) || same(survivor, backup)) { intact += 1 }
            else { problems.append("\(round): 실행 중 \(running), \(names), 온전함 \(complete)") }
        }
        check(intact == rounds, "되돌리기: 도중에 아무 때나 꺼져도 앱은 한 이름으로 온전히 남음 \(problems)")
    }

    /// 자식 프로세스에서만 돈다. 부모가 끊을 때까지 되돌리고 다시 비켜 두기를 되풀이한다.
    static func probe(_ base: String) -> Never {
        DispatchQueue.global().asyncAfter(deadline: .now() + 60) { exit(9) }
        guard let f = try? Fixture(URL(fileURLWithPath: base)), let backup = list(f.app.deletingLastPathComponent()).first.map({ f.app.deletingLastPathComponent().appendingPathComponent($0) }) else { exit(8) }
        fm.createFile(atPath: f.base.appendingPathComponent("started").path, contents: nil)
        while true {
            guard InterruptedReplacement.restoreApp(f.context()) != nil, rename(f.app.path, backup.path) == 0 else { exit(7) }
        }
    }

    // MARK: - 부르는 곳

    /// `AppDelegate`·`AppCore`·전체 제거 순서는 시험에 넣지 못해 소스로 순서를 본다.
    private static func wiring(_ check: (Bool, String) -> Void) {
        func ordered(_ path: String, _ marks: [String]) -> Bool {
            var rest = ((try? String(contentsOfFile: path, encoding: .utf8)) ?? "")[...]
            for mark in marks {
                guard let found = rest.range(of: mark) else { return false }
                rest = rest[found.upperBound...]
            }
            return true
        }
        let restoring = "InterruptedReplacement.restoreInsteadOfMoving()"
        check(ordered("Sources/Install/AppMover.swift", ["guard alert.runModal() == .alertFirstButtonReturn else {", restoring, "NSApp.terminate(nil)", "return .declined",
                                                         "try placeCopy(of: bundleURL, at: destURL)", "} catch {", restoring, "return .moveFailed"])
              && (try? String(contentsOfFile: "Sources/Install/AppMover.swift", encoding: .utf8))?.components(separatedBy: restoring).count == 3,
              "남은 사본: 되돌리기는 새 사본을 놓지 않게 된 두 길(옮기지 않음, 옮기지 못함)에서만")
        check(ordered("Sources/App/AppCore.swift", ["func ensureIMEActive()", "operationGate.begin(.activating)", "defer { self.operationGate.finish(token) }",
                                                     "await InterruptedReplacement.cleanUpAtLaunch()", "IMEInstaller.imeBuildNumbersForRefresh()", "func installIME()"]),
              "남은 사본: 켤 때의 정리는 작업권을 쥔 채로")
        check(ordered("Sources/Install/UninstallManager.swift", ["removeMainApps: {", "RemovalObservation.otherMainInstance()", "guard registration.reachedGoal",
                                                                 "InterruptedReplacement.removeLeftovers(bodyRequired: false", "for target in mainTargets {", "otherAccountNotice: {"]),
              "남은 사본: 전체 제거는 다른 앱이 없는 것을 본 뒤, 지금 실행본을 지우기 전에")
    }
}
