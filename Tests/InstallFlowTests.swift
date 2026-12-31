import Foundation

/// 2026-11-07 (#176): 설치·업데이트·제거 흐름의 회귀 검사. 임시 폴더 fixture와 주입된 동작만 쓴다.
/// 실제 설치 경로·설정 도메인·입력기 프로세스는 건드리지 않는다.
@MainActor enum InstallFlowTests {
    static func run(_ check: (Bool, String) -> Void) async {
        imeTargetBoundary(check)
        processScope(check)
        let fm = FileManager.default
        // 관리자 스크립트가 조상 링크를 거부하므로 /var → /private/var를 푼 실제 경로에서 돌린다.
        guard let resolved = realpath(fm.temporaryDirectory.path, nil) else {
            check(false, "설치 흐름 검사 준비: 임시 폴더 경로를 풀지 못함")
            return
        }
        defer { free(resolved) }
        let root = URL(fileURLWithPath: String(cString: resolved)).appendingPathComponent("haneul-install-flow-\(UUID().uuidString)")
        do {
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: root) }
            try buildNumbersAfterReplacement(in: root.appendingPathComponent("builds"), check)
            try imeInstallDecisions(in: root.appendingPathComponent("ime-install"), check)
            try imeReplacementOrder(in: root.appendingPathComponent("ime-replace"), check)
            try imeFirstPlacement(in: root.appendingPathComponent("ime-first"), check)
            try missingIME(in: root.appendingPathComponent("missing-ime"), check)
            try appPlacement(in: root.appendingPathComponent("placement"), check)
            try adminRemovalIdentity(in: root.appendingPathComponent("admin"), check)
            try realProcessList(in: root.appendingPathComponent("process"), check)
            try launchEnvironment(in: root.appendingPathComponent("environment"), check)
        } catch {
            check(false, "설치 흐름 검사 준비·실행 실패: \(error)")
        }
        appHandoff(check)
        orphanProtectedFolders(check)
        launchSequence(check)
        launchAfterFailedHandOff(check)
        launchOrder(check)
    }

    /// 리뷰 2.3절: 관리자 제거는 삭제 직전 신원 확인이다. Finder로 복사한 앱의 최상위 FinderInfo 때문에 막히면 안 되고,
    /// 서명 유효성·Team 요구사항·inode·번들 ID는 그대로 봐야 한다.
    /// Apple 서명 fixture가 없어 ad-hoc 서명 번들에 실제 codesign을 돌리되 `-R=` 요구사항만 뺀다. 요구사항 자체는 `real-codesign`이 본다.
    private static func adminRemovalIdentity(in root: URL, _ check: (Bool, String) -> Void) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let identifier = RemovalObservation.imeID
        let team = RemovalCommand.officialTeam
        func signedBundle(_ name: String) throws -> URL {
            let url = root.appendingPathComponent(name)
            try fm.createDirectory(at: url.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
            let info = ["CFBundleIdentifier": identifier, "CFBundleExecutable": "app", "CFBundlePackageType": "APPL"]
            let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            try data.write(to: url.appendingPathComponent("Contents/Info.plist"))
            let code = url.appendingPathComponent("Contents/MacOS/app")
            try "#!/bin/sh\nexit 0\n".write(to: code, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: code.path)
            check(tool("/usr/bin/codesign", ["--force", "--sign", "-", url.path]) == 0, "관리자 제거 fixture: ad-hoc 서명 \(name)")
            return url
        }
        let codesignLog = root.appendingPathComponent("codesign.log")
        let wrapper = root.appendingPathComponent("codesign-no-requirement.sh")
        try """
        #!/bin/sh
        printf '%s\\n' "$@" >> \(shellQuoted(codesignLog.path))
        count=$#
        while [ "$count" -gt 0 ]; do
            argument=$1
            shift
            case "$argument" in
                -R=*) ;;
                *) set -- "$@" "$argument" ;;
            esac
            count=$((count - 1))
        done
        exec /usr/bin/codesign "$@"
        """.write(to: wrapper, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: wrapper.path)
        func runScript(_ url: URL, codesign: String) -> Int32? {
            guard let target = RemovalObservation.capture(url, identifier: identifier, trust: { _ in true }).0 else { return nil }
            return tool("/bin/bash", ["-c", RemovalAdminScript(target: target, team: team).shellCommand(codesign: codesign)])
        }

        let finder = try signedBundle("finder-copy.app")
        let finderInfo = (Data(count: 8) + Data([0x01, 0x00]) + Data(count: 22)).map { String(format: "%02x", $0) }.joined()
        check(tool("/usr/bin/xattr", ["-wx", "com.apple.FinderInfo", finderInfo, finder.path]) == 0, "관리자 제거 fixture: FinderInfo 붙임")
        check(tool("/usr/bin/codesign", ["--verify", "--strict", "--all-architectures", finder.path]) != 0,
              "관리자 제거 fixture: FinderInfo가 있으면 실제 codesign --strict가 거부")
        check(runScript(finder, codesign: wrapper.path) == 0 && !fm.fileExists(atPath: finder.path),
              "관리자 제거: Finder로 복사한 앱(최상위 FinderInfo)을 막지 않음")
        let log = (try? String(contentsOf: codesignLog, encoding: .utf8)) ?? ""
        let arguments = log.components(separatedBy: "\n")
        check(arguments.contains("--verify") && arguments.contains("--all-architectures") && !arguments.contains("--strict"),
              "관리자 제거: 서명 유효성은 보되 --strict는 쓰지 않음")
        check(arguments.contains("-R=anchor apple generic and identifier \"\(identifier)\" and certificate leaf[subject.OU] = \"\(team)\""),
              "관리자 제거: Apple 인증서 사슬·번들 ID·Team 요구사항 유지")

        let tampered = try signedBundle("tampered.app")
        try "#!/bin/sh\nexit 1\n".write(to: tampered.appendingPathComponent("Contents/MacOS/app"), atomically: true, encoding: .utf8)
        check(runScript(tampered, codesign: wrapper.path) == 77 && fm.fileExists(atPath: tampered.path), "관리자 제거: 서명이 깨진 번들은 지우지 않음")

        let renamed = try signedBundle("other-id.app")
        guard let renamedTarget = RemovalObservation.capture(renamed, identifier: identifier, trust: { _ in true }).0 else {
            check(false, "관리자 제거 fixture: 대상 확인 실패")
            return
        }
        let other = ["CFBundleIdentifier": "com.example.other", "CFBundleExecutable": "app", "CFBundlePackageType": "APPL"]
        let otherData = try PropertyListSerialization.data(fromPropertyList: other, format: .xml, options: 0)
        let handle = try FileHandle(forWritingTo: renamed.appendingPathComponent("Contents/Info.plist"))
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: otherData)
        try handle.close()
        check(tool("/bin/bash", ["-c", RemovalAdminScript(target: renamedTarget, team: team).shellCommand(codesign: wrapper.path)]) == 76
                && fm.fileExists(atPath: renamed.path), "관리자 제거: 인증 뒤 번들 ID 재확인 유지")

        let adHoc = try signedBundle("real-codesign.app")
        check(runScript(adHoc, codesign: "/usr/bin/codesign") == 77 && fm.fileExists(atPath: adHoc.path),
              "관리자 제거: 실제 codesign이 Apple 서명이 아닌 번들을 거부")

        // 2026-12-30 (#312): 지울 폴더 안에 들어가 서서 확인하고, 그 안의 것만 지운다.
        let outside = root.appendingPathComponent("outside")
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        let outsideFile = outside.appendingPathComponent("keep")
        try Data("keep".utf8).write(to: outsideFile)
        func kept(_ url: URL) -> Bool { (try? Data(contentsOf: url)) == Data("keep".utf8) }
        let plain = try signedBundle("plain.app")
        let neighbor = root.appendingPathComponent("plain.app.keep")
        try Data("keep".utf8).write(to: neighbor)
        try fm.createSymbolicLink(at: plain.appendingPathComponent("Contents/MacOS/link"), withDestinationURL: outside)
        try fm.createSymbolicLink(at: plain.appendingPathComponent(".hidden-link"), withDestinationURL: outsideFile)
        try Data().write(to: plain.appendingPathComponent("-rf"))
        check(runScript(plain, codesign: "/usr/bin/true") == 0 && !fm.fileExists(atPath: plain.path) && kept(outsideFile) && kept(neighbor),
              "관리자 제거: 폴더를 남김없이 지우고, 안의 링크가 가리키던 것과 옆 파일은 그대로")
        let finderLocked = try signedBundle("finder-locked.app")
        check(tool("/usr/bin/chflags", ["uchg", finderLocked.path]) == 0 && runScript(finderLocked, codesign: wrapper.path) == 0
                && !fm.fileExists(atPath: finderLocked.path), "관리자 제거: Finder에서 잠근 앱도 안의 것만 지우다 멈추지 않음")
        let innerLocked = try signedBundle("inner-locked.app")
        for path in ["Contents/Info.plist", "Contents/MacOS"] {
            check(tool("/usr/bin/chflags", ["uchg", innerLocked.appendingPathComponent(path).path]) == 0, "관리자 제거 fixture: 안쪽 잠금 \(path)")
        }
        check(runScript(innerLocked, codesign: wrapper.path) == 0 && !fm.fileExists(atPath: innerLocked.path), "관리자 제거: 안에 든 파일·폴더를 잠가 둔 앱도 남김없이 지움")
        // 지우다 남은 것이 있으면 성공이라고 하지 않는다. 파일에 삭제 금지를 걸어 남게 한다.
        let stubborn = try signedBundle("stubborn.app"), stubbornFile = stubborn.appendingPathComponent("Contents/Info.plist")
        check(tool("/bin/chmod", ["+a", "everyone deny delete", stubbornFile.path]) == 0 && runScript(stubborn, codesign: wrapper.path) != 0
                && fm.fileExists(atPath: stubbornFile.path), "관리자 제거: 남은 것이 있으면 성공이라고 하지 않음")
        _ = tool("/bin/chmod", ["-N", stubbornFile.path])

        // 안에 든 것은 폴더 주인의 권한으로 지운다. 주인만 바꿀 수 있는 폴더로만 되어 있지 않으면 하나도 지우지 않고 멈춘다.
        func listing(_ url: URL) -> [String] { (fm.enumerator(atPath: url.path)?.allObjects as? [String] ?? []).sorted() }
        for (title, arguments) in [("남이 쓸 수 있는 안쪽 폴더", ["775"]), ("주인이 못 쓰는 안쪽 폴더", ["555"]), ("접근 목록이 붙은 안쪽 폴더", ["+a", "everyone allow add_file"])] {
            let mixed = try signedBundle("mixed-\(arguments[0]).app"), inner = mixed.appendingPathComponent("Contents/MacOS")
            check(tool("/bin/chmod", arguments + [inner.path]) == 0, "관리자 제거 fixture: \(title)")
            let before = listing(mixed)
            check(runScript(mixed, codesign: wrapper.path) == RemovalAdminScript.mixedOwnership && listing(mixed) == before && !before.isEmpty,
                  "관리자 제거: \(title)가 있으면 하나도 지우지 않음")
            _ = tool("/bin/chmod", ["-N", inner.path]); _ = tool("/bin/chmod", ["755", inner.path])
        }
        // 실행한 계정이 앱 주인이 아닐 때(관리자 암호로 돌 때). `id`는 root라고 답하게 하고, `sudo`는 받은 말을 적은 뒤 명령만 그대로 돌린다.
        let sudoLog = root.appendingPathComponent("sudo.log"), asRoot = root.appendingPathComponent("id.sh")
        let runs = root.appendingPathComponent("sudo-runs.sh"), refuses = root.appendingPathComponent("sudo-refuses.sh")
        for (url, body) in [(asRoot, "echo 0"), (runs, "printf '%s\\n' \"$@\" > \(shellQuoted(sudoLog.path))\nshift 4\nexec \"$@\""), (refuses, "exit 1")] {
            try "#!/bin/sh\n\(body)\n".write(to: url, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        }
        for (name, sudo) in [("owner-runs.app", runs), ("owner-refuses.app", refuses)] {
            let owned = try signedBundle(name), before = listing(owned)
            guard let target = RemovalObservation.capture(owned, identifier: identifier, trust: { _ in true }).0 else {
                check(false, "관리자 제거 \(name): 대상 확인"); continue
            }
            let status = tool("/bin/sh", ["-c", RemovalAdminScript(target: target, team: team).shellCommand(codesign: wrapper.path, id: asRoot.path, sudo: sudo.path)])
            if sudo == runs {
                let words = ((try? String(contentsOf: sudoLog, encoding: .utf8)) ?? "").components(separatedBy: "\n")
                check(status == 0 && !fm.fileExists(atPath: owned.path), "관리자 제거: 주인의 권한으로 지운 뒤 빈 폴더를 치움")
                check(words.prefix(6) == ["-n", "-u", "#\(getuid())", "--", "/bin/sh", "-c"], "관리자 제거: 암호를 묻지 않고 앱 주인으로 바꿔 지움")
            } else {
                check(status != 0 && listing(owned) == before, "관리자 제거: 주인으로 바꾸지 못하면 하나도 지우지 않음")
            }
        }

        // 이름에 따옴표·역사선·줄바꿈이 있고 바로 뒤에 결합 문자가 붙어도 경로를 글자 그대로 넘긴다. 이름 첫머리의 결합 문자와 `-`도 본다.
        for (title, mark) in [("글자만", ""), ("U+0301", "\u{301}"), ("U+200C", "\u{200C}"), ("U+200D", "\u{200D}"), ("U+FE0F", "\u{FE0F}")] {
            for lead in ["odd", "\(mark)-"] {
                let odd = try signedBundle("\(lead) '\(mark);exit 3;'\(mark) \"\(mark) \\\(mark) \n\(mark) \r\(mark) $(exit 4) `exit 5`.app")
                guard let target = RemovalObservation.capture(odd, identifier: identifier, trust: { _ in true }).0 else {
                    check(false, "관리자 제거 \(title): 특이한 이름의 대상 확인"); continue
                }
                // AppleScript 문장은 권한 문구 없이 문자열만 되돌려 받아 비교한다(암호 창을 띄우지 않는다).
                let script = RemovalAdminScript(target: target, team: team), source = script.appleScriptSource
                let prefix = "do shell script ", suffix = " with administrator privileges"
                var error: NSDictionary?
                let echoed = source.hasPrefix(prefix) && source.hasSuffix(suffix)
                    ? NSAppleScript(source: "return " + source.dropFirst(prefix.count).dropLast(suffix.count))?.executeAndReturnError(&error).stringValue : nil
                check(error == nil && echoed.map { $0.unicodeScalars.elementsEqual(script.administratorCommand.unicodeScalars) } == true,
                      "관리자 제거 \(title): AppleScript 문장의 경로·명령 왕복")
                // 관리자 셸이 받는 명령을 그대로 돌리면 안쪽 셸까지 경로가 온전히 가서, Apple 서명이 아닌 이 앱을 실제 codesign이 거부한다.
                check(tool("/bin/sh", ["-c", script.administratorCommand]) == 77 && fm.fileExists(atPath: odd.path),
                      "관리자 제거 \(title): 한 겹 더 감싼 명령도 같은 대상을 확인")
                check(runScript(odd, codesign: wrapper.path) == 0 && !fm.fileExists(atPath: odd.path) && kept(neighbor),
                      "관리자 제거 \(title): 특이한 이름의 앱도 그 앱만 끝까지 지움")
            }
        }

        // 확인하는 사이에 같은 이름의 다른 것이 들어오거나(폴더·링크) 윗 폴더가 통째로 바뀌는 경우. 서명 확인 자리에서 바꿔치기를 흉내 낸다.
        for kind in ["folder", "link", "parent"] {
            let place = root.appendingPathComponent("place-\(kind)"), elsewhere = root.appendingPathComponent("elsewhere-\(kind)")
            try fm.createDirectory(at: place, withIntermediateDirectories: true)
            try fm.createDirectory(at: elsewhere, withIntermediateDirectories: true)
            let original = try signedBundle("place-\(kind)/App.app"), decoy = try signedBundle("elsewhere-\(kind)/App.app")
            let sentinel = decoy.appendingPathComponent("Contents/keep")
            try Data("keep".utf8).write(to: sentinel)
            let (from, to) = (shellQuoted(original.path), shellQuoted(decoy.path))
            let swap = switch kind {
            case "folder": "/bin/mv \(from) \(from).moved && /bin/mv \(to) \(from)"
            case "link": "/bin/mv \(from) \(from).moved && /bin/ln -s \(to) \(from)"
            default: "/bin/mv \(shellQuoted(place.path)) \(shellQuoted(place.path)).moved && /bin/ln -s \(shellQuoted(elsewhere.path)) \(shellQuoted(place.path))"
            }
            let swapper = root.appendingPathComponent("swap-\(kind).sh")
            try "#!/bin/sh\n\(swap) || exit 1\nexec \(shellQuoted(wrapper.path)) \"$@\"\n".write(to: swapper, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: swapper.path)
            let status = runScript(original, codesign: swapper.path)
            check(status != nil && status != 0, "관리자 제거 \(kind): 그 자리에 다른 것이 있으면 성공이라고 하지 않음")
            check(kept(kind == "folder" ? original.appendingPathComponent("Contents/keep") : sentinel), "관리자 제거 \(kind): 바꿔 놓인 것의 내용을 지우지 않음")
            let link = kind == "link" ? original : place
            check(kind == "folder" || (try? fm.destinationOfSymbolicLink(atPath: link.path)) != nil, "관리자 제거 \(kind): 바꿔 놓인 링크도 그대로")
            let moved = kind == "parent" ? URL(fileURLWithPath: place.path + ".moved/App.app") : URL(fileURLWithPath: original.path + ".moved")
            check((try? fm.contentsOfDirectory(atPath: moved.path))?.isEmpty ?? (kind == "parent"), "관리자 제거 \(kind): 확인한 폴더만 비움")
        }

        guard let ordered = RemovalObservation.capture(adHoc, identifier: identifier, trust: { _ in true }).0 else {
            check(false, "관리자 제거 fixture: 순서 검사 대상 확인 실패"); return
        }
        let text = RemovalAdminScript(target: ordered, team: team).shellCommand()
        let marks = ["cd -P \"$target\"", "/usr/bin/stat -f '%i:%d' .", "Contents/Info.plist", "--verify --all-architectures", "/usr/bin/stat -f %u .", "-print -quit",
                     "/usr/bin/find -x . -mindepth 1 -delete", "'/usr/bin/sudo' -n -u \"#$owner\"", "/bin/rmdir"].map { text.range(of: $0)?.lowerBound }
        check(!marks.contains(nil) && zip(marks, marks.dropFirst()).allSatisfy { $0! < $1! }, "관리자 제거: 들어가 서기 → 파일 번호·제품·서명 → 폴더 주인 확인 → 삭제 순서")
        check(!text.contains("/bin/mv") && !text.contains("/bin/rm "), "관리자 제거: root가 무엇을 옮기거나 경로로 지우지 않음")
        check(RemovalAdminScript(target: ordered, team: team).administratorCommand.hasPrefix("/usr/bin/env -i /bin/sh -c '"), "관리자 제거: 도구는 빈 환경에서")
    }

    /// 2026-12-30 (#312): 앱을 띄운 쪽이 넣은 환경 변수가 앱이 여는 셸로 이어지지 않는다.
    private static func launchEnvironment(in root: URL, _ check: (Bool, String) -> Void) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let before = ProcessInfo.processInfo.environment
        defer {
            environ.pointee = nil
            for (name, value) in before { setenv(name, value, 1) }
        }
        /// Foundation이 풀어 준 목록이 아니라 실제로 자식에게 가는 목록의 이름.
        func names() -> Set<String> {
            var names: Set<String> = [], entry = environ
            while let text = entry.pointee { names.insert(String(decoding: Data(bytes: text, count: strcspn(text, "=")), as: UTF8.self)); entry += 1 }
            return names
        }
        let trace = root.appendingPathComponent("trace")
        let planted = ["SHELLOPTS": "xtrace", "PS4": "$(echo traced >> \(shellQuoted(trace.path)))", "BASH_FUNC_cd%%": "() { echo changed; }",
                       "MallocStackLogging": "1", "TMPDIR": root.path, "PATH": root.path, "HANEUL_MARK": "\u{301}first"]
        for (name, value) in planted { setenv(name, value, 1) }
        check(Set(planted.keys).isSubset(of: names()), "환경 변수 준비: 심은 값이 모두 실제 목록에 있음")
        _ = tool("/bin/sh", ["-c", "cd /"])
        check(fm.fileExists(atPath: trace.path), "환경 변수 준비: 줄이기 전에는 셸에 이어짐")
        try fm.removeItem(at: trace)
        LaunchEnvironment.reduce()
        _ = tool("/bin/sh", ["-c", "cd /"])
        let left = ProcessInfo.processInfo.environment
        check(!fm.fileExists(atPath: trace.path) && names().isSubset(of: LaunchEnvironment.kept.union(["PATH"])) && names() == Set(left.keys),
              "환경 변수: 시스템이 늘 넣는 이름만 남고 셸에 이어지지 않음")
        check(left["PATH"] == "/usr/bin:/bin:/usr/sbin:/sbin" && left["HOME"] == before["HOME"], "환경 변수: PATH는 기본값, HOME은 그대로")
        var isDirectory: ObjCBool = false
        let temporary = fm.temporaryDirectory
        check(!temporary.path.hasPrefix(root.path) && fm.fileExists(atPath: temporary.path, isDirectory: &isDirectory) && isDirectory.boolValue,
              "환경 변수: 이 계정의 원래 임시 폴더를 찾음")
    }

    /// 리뷰 B-P3-3: 순수 함수만이 아니라 실제 `ps` 출력에서 현재 계정 필터까지 이어지는지 본다.
    /// `/bin/sleep`을 입력기 실행 파일 이름의 링크로 띄운다. 복사하면 OS가 바로 죽인다(실측 -9). 조회만 하고 종료 함수는 부르지 않는다.
    private static func realProcessList(in root: URL, _ check: (Bool, String) -> Void) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let fake = root.appendingPathComponent("HaneulKeyboardIM")
        try fm.createSymbolicLink(at: fake, withDestinationURL: URL(fileURLWithPath: "/bin/sleep"))
        let task = Process()
        task.executableURL = fake
        task.arguments = ["30"]
        try task.run()
        defer { task.terminate(); task.waitUntilExit() }
        let pid = task.processIdentifier
        func found(_ result: Result<[(pid_t, String)], Error>) -> Bool {
            guard case .success(let list) = result else { return false }
            return list.contains { $0.0 == pid && $0.1.hasSuffix("/HaneulKeyboardIM") }
        }
        var direct = false
        for _ in 0..<40 where !direct {
            direct = found(RemovalObservation.imeProcesses())
            if !direct { Thread.sleep(forTimeInterval: 0.05) }
        }
        check(direct, "프로세스: 실제 ps 출력에서 내 입력기 실행본을 찾음")
        check(found(RemovalObservation.ProcessControl().list()), "프로세스: 종료 경로의 기본 조회도 같은 목록을 씀")
    }

    /// 2026-11-13 (#226, 리뷰 install-update-F-7): 설치본이 이미 실행 중이면 앱 이동이 인스턴스를 하나 더 띄우지 않는다.
    private static func appHandoff(_ check: (Bool, String) -> Void) {
        typealias Instance = AppHandoffDecision.Instance
        let destination = "/Applications/HaneulKeyboard.app"
        let me: pid_t = 100
        let installed = Instance(pid: 200, bundlePath: destination, terminated: false)
        let elsewhere = Instance(pid: 300, bundlePath: "/Users/someone/Downloads/HaneulKeyboard.app", terminated: false)
        let ended = Instance(pid: 400, bundlePath: destination, terminated: true)
        let selfCopy = Instance(pid: me, bundlePath: destination, terminated: false)
        func action(_ replaced: Bool, _ others: [Instance]) -> AppHandoffDecision.Action {
            AppHandoffDecision.action(replacedInstalledCopy: replaced, others: others, destinationPath: destination, selfPID: me)
        }
        check(action(true, []) == .openNew && action(false, []) == .openNew, "앱 이동: 실행 중인 설치본이 없으면 새로 연다")
        check(action(true, [installed]) == .quitThenOpen([200]), "앱 이동: 교체한 설치본이 옛 코드로 실행 중이면 끝낸 뒤 연다")
        check(action(false, [installed]) == .activate(200), "앱 이동: 기존 최신 버전이 이미 실행 중이면 새로 띄우지 않고 앞으로")
        check(action(true, [elsewhere, ended, selfCopy]) == .openNew && action(false, [elsewhere, ended, selfCopy]) == .openNew,
              "앱 이동: 다른 위치의 사본·끝난 인스턴스·자기 자신은 셈하지 않음")
        check(action(true, [Instance(pid: 201, bundlePath: destination + "/", terminated: false)]) == .quitThenOpen([201]),
              "앱 이동: 경로 표기 차이(끝의 /)는 같은 설치본")
        check(action(true, [Instance(pid: 202, bundlePath: nil, terminated: false)]) == .openNew, "앱 이동: 경로를 모르는 인스턴스는 끄지 않음")

        var ticks = 0
        check(AppHandoffDecision.waitUntilTerminated(timeout: 1, step: 0.25, isTerminated: { ticks >= 2 }, pause: { _ in ticks += 1 }),
              "앱 이동: 끝날 때까지 기다림")
        ticks = 0
        check(!AppHandoffDecision.waitUntilTerminated(timeout: 1, step: 0.25, isTerminated: { false }, pause: { _ in ticks += 1 }) && ticks == 4,
              "앱 이동: 끝나지 않으면 정해진 시간 뒤 포기(새로 띄우지 않음)")
        let mover = (try? String(contentsOfFile: "Sources/Install/AppMover.swift", encoding: .utf8)) ?? ""
        check(mover.contains("handOff(to: destURL, replacedInstalledCopy: false") && mover.contains("handOff(to: destURL, replacedInstalledCopy: true")
              && mover.components(separatedBy: "createsNewApplicationInstance = true").count - 1 == 1,
              "앱 이동: 두 갈래 모두 같은 넘겨주기 판단을 거침")
        // 2026-12-31 (#356): 원본이 바탕화면·다운로드 폴더에 있으면 지울 때 macOS가 접근을 묻고 답할 때까지 멈춘다. 옮긴 앱을 연 뒤, 메인 스레드 밖에서 지운다.
        func part(_ start: String, _ end: String) -> String {
            guard let from = mover.range(of: start), let to = mover.range(of: end, range: from.upperBound..<mover.endIndex) else { return "" }
            return String(mover[from.upperBound..<to.lowerBound])
        }
        check(!part("try placeCopy(of: bundleURL, at: destURL)", "return .relaunchingMovedCopy").contains("removeItem"), "앱 이동: 옮긴 앱을 열기 전에 원본을 지우지 않음")
        let opening = part("private static func openInstalledCopy(", "private static func quit(removing original: URL?) {")
        check(opening.contains("onOpenFailed()\n                    return\n                }\n                quit(removing: original)"),
              "앱 이동: 옮긴 앱이 열린 뒤에만 원본을 지우고, 열지 못하면 남김")
        let quitting = part("private static func quit(removing original: URL?) {", "\n    }\n")
        check(quitting.contains("DispatchQueue.global(qos: .userInitiated).async {\n            discard(original)")
              && quitting.contains("DispatchQueue.main.asyncAfter(deadline: .now() + 60) { NSApp.terminate(nil) }"), "앱 이동: 지우기가 멈춰 있어도 1분 뒤에는 끝남")
        check(!part("handOff(to: destURL, replacedInstalledCopy: false", "return .openingExistingCopy").contains("original"), "앱 이동: 기존 최신 버전을 열 때는 원본을 그대로 둠")
    }

    /// 2026-11-13 (#226, 리뷰 install-update-F-8): 입력기의 고아 관찰은 보호 폴더 안 경로의 존재를 확인하지 않는다(권한 창 가능성 차단).
    /// 보호 폴더 밖에서 살아 있는 사본을 찾으면 나머지는 보지 않고, 보호 폴더 안 경로만 남으면 '있을 수 있음'으로 정리를 미룬다.
    private static func orphanProtectedFolders(_ check: (Bool, String) -> Void) {
        let home = "/Users/fixture"
        let roots = [home + "/Desktop", home + "/Documents", home + "/Downloads"]
        func protected(_ path: String) -> Bool { OrphanDecision.isProtectedLocation(path, protectedRoots: roots) }
        let realHome = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        check(OrphanDecision.protectedRoots() == ["Desktop", "Documents", "Downloads"].map { realHome + "/" + $0 },
              "고아 관찰: 보호 폴더는 시스템이 알려 주는 이 계정의 데스크탑·문서·다운로드")
        for path in [home + "/Downloads/HaneulKeyboard.app", home + "/Desktop/x/HaneulKeyboard.app", home + "/Documents/HaneulKeyboard.app",
                     home + "/Downloads/../Downloads/HaneulKeyboard.app"] {
            check(protected(path), "고아 관찰: 보호 폴더 \(path)")
        }
        for path in ["/Applications/HaneulKeyboard.app", home + "/Applications/HaneulKeyboard.app", home + "/DownloadsOld/HaneulKeyboard.app",
                     home + "/.Trash/HaneulKeyboard.app", "/Users/other/Downloads/HaneulKeyboard.app"] {
            check(!protected(path), "고아 관찰: 보호 폴더 아님 \(path)")
        }
        // 2026-11-13 (#226, 좁은 재검토 install P3-1): 판단에 쓰는 URL은 디스크를 보지 않는다 — 있는 폴더·있는 파일·없는 경로의 꼴이 같다.
        let probeRoot = FileManager.default.temporaryDirectory.appendingPathComponent("haneul-lexical-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: probeRoot.appendingPathComponent("Real.app"), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: probeRoot.appendingPathComponent("file.txt").path, contents: Data())
        let shapes = ["Real.app", "file.txt", "Missing.app"].map { OrphanDecision.lexicalURL(probeRoot.appendingPathComponent($0).path).hasDirectoryPath }
        check(Set(shapes).count == 1, "고아 관찰: 경로 판단은 디스크를 보지 않음(있는 폴더·파일·없는 경로가 같은 꼴)")
        try? FileManager.default.removeItem(at: probeRoot)
        let orphanSource = (try? String(contentsOfFile: "IMESources/OrphanDecision.swift", encoding: .utf8)) ?? ""
        check(!orphanSource.isEmpty && !orphanSource.contains("URL(fileURLWithPath: path)"), "고아 관찰: 휴지통·보호 폴더 판단이 디스크를 보는 URL을 쓰지 않음")
        for (path, trash) in [(home + "/.Trash/HaneulKeyboard.app/", true), (home + "/.Trash/../Applications/HaneulKeyboard.app", false),
                              ("/Volumes/Ext/.Trashes/501/HaneulKeyboard.app", true), (home + "/Trash-like/HaneulKeyboard.app", false)] {
            check(OrphanDecision.isInTrash(path) == trash, "고아 관찰: 휴지통 판단 \(path)")
        }
        check(protected(home + "/Downloads/") && protected(home + "/Downloads") && !protected(home + "/Downloads/../Applications/HaneulKeyboard.app"),
              "고아 관찰: 끝 / ·`..`가 있어도 보호 폴더 판단이 같음")
        let installed = "/Applications/HaneulKeyboard.app"
        let downloads = home + "/Downloads/HaneulKeyboard.app"
        let trashed = home + "/.Trash/HaneulKeyboard.app"
        func observe(_ paths: [String], existing: Set<String>, unreadable: Set<String> = []) -> (OrphanDecision.AppPresence?, [String]) {
            var probed: [String] = []
            let presence = OrphanDecision.observe(candidatePaths: paths, isProtected: protected) { path in
                probed.append(path)
                return unreadable.contains(path) ? nil : existing.contains(path)
            }
            return (presence, probed)
        }
        let normal = observe([downloads, installed], existing: [installed, downloads])
        check(normal.0 == .present && normal.1 == [installed], "고아 관찰: 평소(설치본 있음)에는 다운로드 폴더 사본을 확인하지 않음")
        let gone = observe([installed, downloads], existing: [])
        check(gone.0 == nil && gone.1 == [installed], "고아 관찰: 설치본이 없어도 보호 폴더는 열지 않고 '있을 수 있음'으로 정리 미룸")
        check(observe([installed, trashed], existing: [trashed]).0 == .trashed, "고아 관찰: 휴지통에만 있으면 trashed")
        check(observe([installed], existing: []).0 == .missing, "고아 관찰: 어디에도 없으면 missing")
        check(observe([installed], existing: [], unreadable: [installed]).0 == nil, "고아 관찰: 읽지 못하면 관찰 불가")
        let trashFirst = observe([trashed, installed], existing: [trashed, installed])
        check(trashFirst.0 == .present && trashFirst.1 == [installed], "고아 관찰: 휴지통 밖을 먼저 보고 살아 있으면 바로 present")
        check(observe([installed, installed], existing: []).1 == [installed], "고아 관찰: 같은 경로는 한 번만 확인")
        check(observe([downloads], existing: [downloads]).1.isEmpty, "고아 관찰: 기록된 경로가 보호 폴더여도 열지 않음")
        // 자기 정리의 두 번 관찰·유예 규칙은 그대로다.
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        check(!OrphanDecision.shouldSelfRemove(current: .missing, previousAbsentAt: now.addingTimeInterval(-1799), now: now, trashedInterval: 120, missingInterval: 1800)
              && OrphanDecision.shouldSelfRemove(current: .missing, previousAbsentAt: now.addingTimeInterval(-1800), now: now, trashedInterval: 120, missingInterval: 1800)
              && !OrphanDecision.shouldSelfRemove(current: .trashed, previousAbsentAt: nil, now: now, trashedInterval: 120, missingInterval: 1800),
              "고아 관찰: 30분·두 번 관찰 규칙 유지")
        let watcher = (try? String(contentsOfFile: "IMESources/OrphanWatcher.swift", encoding: .utf8)) ?? ""
        check(watcher.contains("OrphanDecision.observe(") && watcher.contains("isProtectedLocation"), "고아 관찰: 입력기가 같은 판단을 씀")
    }

    /// install-update-F-9: 옮기기 결과에 따라 입력기를 건드릴지 정한다. 곧 끝나는 인스턴스는 건드리지 않는다.
    private static func launchSequence(_ check: (Bool, String) -> Void) {
        let staying: [AppMoveOutcome] = [.alreadyInPlace, .blockedByOtherApp, .moveFailed]
        for outcome in AppMoveOutcome.allCases {
            var events: [String] = []
            let result = AppLaunchSequence.run(moveApp: { events.append("move"); return outcome },
                                               recordAppPath: { events.append("record") },
                                               activateIME: { events.append("activate") })
            let keepsRunning = staying.contains(outcome)
            check(result == outcome, "앱 시작 \(outcome): 옮기기 결과를 돌려줌")
            // 2026-12-30 (#286, 리뷰 36): 곧 끝날 인스턴스는 시작의 나머지(아이콘·창·'업데이트했어요' 기록)를 하지 않는다.
            check(remainder([.moveDecided(outcome), .didFinishLaunching]) == [false, keepsRunning], "앱 시작 \(outcome): 나머지는 남는 인스턴스에서만")
            check(remainder([.didFinishLaunching, .moveDecided(outcome)]) == [false, keepsRunning], "앱 시작 \(outcome): 옮기기 판단이 늦어도 그 뒤에만")
            check(AppLaunchSequence.shouldActivateIME(after: outcome) == keepsRunning, "앱 시작 \(outcome): 입력기 갱신 판단")
            check(events == ["move", "record"] + (keepsRunning ? ["activate"] : []), "앱 시작 \(outcome): 옮기기 판단 → 경로 기록 → 입력기 갱신 순서")
        }
    }

    /// 2026-12-30 (#286, 리뷰 16): 입력기가 없다고 **확인됐을 때만** 설치 화면을 연다. 못 읽은 것을 없다고 하지 않는다.
    private static func missingIME(in root: URL, _ check: (Bool, String) -> Void) throws {
        let fm = FileManager.default
        let user = root.appendingPathComponent("user/HaneulKeyboardIM.app"), system = root.appendingPathComponent("system/HaneulKeyboardIM.app")
        check(IMEInstaller.isMissingFromDisk([user, system]), "입력기 없음: 두 위치 모두 없으면(폴더째 없어도) 없음")
        try fm.createDirectory(at: system, withIntermediateDirectories: true)
        check(!IMEInstaller.isMissingFromDisk([user, system]), "입력기 없음: 시스템 위치에만 있어도 있음")
        try fm.removeItem(at: system)
        try fm.createDirectory(at: user.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: user, withDestinationURL: root.appendingPathComponent("gone"))
        check(!IMEInstaller.isMissingFromDisk([user, system]), "입력기 없음: 끊어진 링크는 있는 것으로 봄")
        try fm.removeItem(at: user)
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: user.deletingLastPathComponent().path)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: user.deletingLastPathComponent().path) }
        check(!IMEInstaller.isMissingFromDisk([user, system]), "입력기 없음: 읽지 못하면 없다고 하지 않음")
    }

    /// 일어난 일마다 그때 시작의 나머지를 하는지.
    private static func remainder(_ events: [AppLaunchCompletion.Event]) -> [Bool] {
        var launch = AppLaunchCompletion()
        return events.map { launch.note($0) }
    }

    /// 2026-12-30 (#286, 리뷰 36): 옮긴 앱을 열지 못하면 이 인스턴스가 남는다(L-03). 건너뛴 나머지를 그때 한 번 해야 아이콘도 창도 없는 채로 남지 않는다.
    /// 여는 데 실패한 소식은 `applicationDidFinishLaunching`보다 먼저 올 수도 있다(작은 AppKit 앱으로 확인).
    private static func launchAfterFailedHandOff(_ check: (Bool, String) -> Void) {
        for outcome in [AppMoveOutcome.relaunchingMovedCopy, .openingExistingCopy] {
            check(remainder([.moveDecided(outcome), .didFinishLaunching, .handOffFailed]) == [false, false, true], "앱 시작 \(outcome): 열지 못하면 건너뛴 나머지를 함")
            check(remainder([.moveDecided(outcome), .handOffFailed, .didFinishLaunching]) == [false, false, true], "앱 시작 \(outcome): 실패를 먼저 알아도 한 번만 함")
        }
        check(remainder([.moveDecided(.alreadyInPlace), .didFinishLaunching, .didFinishLaunching, .handOffFailed]) == [false, true, false, false], "앱 시작: 나머지는 한 번만")
    }

    private static func shellQuoted(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    @discardableResult
    private static func tool(_ executable: String, _ arguments: [String]) -> Int32 {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: executable)
        task.arguments = arguments
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        do {
            try task.run()
        } catch {
            return -1
        }
        task.waitUntilExit()
        return task.terminationStatus
    }

    private static func makeBundle(_ url: URL, build: String = "107", identifier: String = AppMoveDecision.mainAppBundleID) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        let info: [String: Any] = ["CFBundleIdentifier": identifier, "CFBundleVersion": build, "CFBundlePackageType": "APPL"]
        let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try data.write(to: url.appendingPathComponent("Contents/Info.plist"))
        try Data("code".utf8).write(to: url.appendingPathComponent("Contents/MacOS/app"))
    }

    /// 2026-11-13 (#226, 리뷰 install-update-F-6): 입력기 설치 판단을 임시 폴더의 가짜 번들로 실제로 돌린다.
    /// 예전엔 컴파일만 되고 실행되는 시험이 없어, 신뢰 검사를 복사 뒤로 옮기거나 빌드 번호 비교의 부등호를 뒤집어도 시험이 통과했다.
    /// 바꿔 끼우는 것은 경로·신뢰 판정·입력기 종료·LaunchServices 등록뿐이고, 복사·원자 교체·빌드 번호 읽기는 실제 코드다.
    private static func imeInstallDecisions(in root: URL, _ check: (Bool, String) -> Void) throws {
        let fm = FileManager.default
        let imeID = IMEInstaller.imeBundleID
        func marker(_ url: URL) -> String? { try? String(contentsOf: url.appendingPathComponent("Contents/MacOS/app"), encoding: .utf8) }
        struct Fixture {
            let system: URL, user: URL, bundled: URL
            var untrusted: Set<String> = []
        }
        func run(_ name: String, system: String? = nil, user: String? = nil, bundled: String? = "107",
                 untrusted: Set<String> = [], prepare: Bool = false,
                 _ verify: (Result<URL?, Error>, [String], Fixture) -> Void) throws {
            let base = root.appendingPathComponent(name)
            let fixture = Fixture(system: base.appendingPathComponent("Library/Input Methods/HaneulKeyboardIM.app"),
                                  user: base.appendingPathComponent("home/Library/Input Methods/HaneulKeyboardIM.app"),
                                  bundled: base.appendingPathComponent("HaneulKeyboard.app/Contents/Helpers/HaneulKeyboardIM.app"),
                                  untrusted: untrusted)
            for (url, build, label) in [(fixture.system, system, "system"), (fixture.user, user, "user"), (fixture.bundled, bundled, "bundled")] {
                guard let build else { continue }
                try makeBundle(url, build: build, identifier: imeID)
                try Data(label.utf8).write(to: url.appendingPathComponent("Contents/MacOS/app"))
            }
            var events: [String] = []
            func tag(_ url: URL) -> String {
                url == fixture.system ? "system" : url == fixture.user ? "user" : url == fixture.bundled ? "bundled" : url.lastPathComponent
            }
            var operations = IMEInstaller.DiskOperations.live
            operations.systemURL = fixture.system
            operations.userURL = fixture.user
            operations.bundledURL = { fm.fileExists(atPath: fixture.bundled.path) ? fixture.bundled : nil }
            operations.isTrusted = { url in
                events.append("trust:\(tag(url))" + (tag(url) == "bundled" && !fm.fileExists(atPath: fixture.user.path) ? "(user absent)" : ""))
                return !fixture.untrusted.contains(tag(url))
            }
            operations.stopIME = { events.append("stop") }
            operations.removeUserLeftover = { events.append("remove-leftover") }
            operations.register = { events.append("register:\(tag($0))") }
            operations.unregister = { events.append("unregister:\(tag($0))") }
            let result = Result { prepare ? try IMEInstaller.prepareInstalledBundle(operations) : try IMEInstaller.installBundleOnDisk(operations) }
            verify(result, events, fixture)
        }
        func error(_ result: Result<URL?, Error>) -> IMEInstallError? {
            if case .failure(let error) = result { return error as? IMEInstallError }
            return nil
        }

        // 설치 버튼(installBundleOnDisk)
        try run("system-trusted", system: "107") { result, events, f in
            check((try? result.get()) == f.system && events == ["trust:system", "register:system"] && !fm.fileExists(atPath: f.user.path),
                  "입력기 설치: 시스템 설치본이 있으면 사용자 폴더에 복사하지 않고 그것만 등록")
        }
        try run("system-leftover", system: "107", user: "106") { result, events, f in
            check((try? result.get()) == f.system && events == ["trust:system", "remove-leftover", "register:system"],
                  "입력기 설치: 시스템 설치본 우선, 사용자 폴더 잔재는 정리")
        }
        try run("system-untrusted", system: "107", untrusted: ["system"]) { result, events, f in
            if case .installedBundleUntrusted = error(result) { check(true, "입력기 설치: 믿을 수 없는 시스템 설치본은 등록 거부") }
            else { check(false, "입력기 설치: 믿을 수 없는 시스템 설치본 \(result)") }
            check(!events.contains { $0.hasPrefix("register") } && !fm.fileExists(atPath: f.user.path), "입력기 설치: 거부 때 아무것도 등록·복사하지 않음")
        }
        try run("bundled-untrusted", untrusted: ["bundled"]) { result, events, f in
            if case .untrustedBundle = error(result) { check(true, "입력기 설치: 내장 입력기 서명 Team이 다르면 거부") }
            else { check(false, "입력기 설치: 내장 입력기 신뢰 \(result)") }
            check(!fm.fileExists(atPath: f.user.path) && events == ["trust:bundled(user absent)"], "입력기 설치: Team 검증은 복사 전에, 실패하면 복사하지 않음")
        }
        try run("bundled-missing", bundled: nil) { result, _, f in
            if case .bundleNotFound = error(result) { check(!fm.fileExists(atPath: f.user.path), "입력기 설치: 내장 입력기가 없으면 실패") }
            else { check(false, "입력기 설치: 내장 입력기 없음 \(result)") }
        }
        try run("first-copy") { result, events, f in
            check((try? result.get()) == f.user && marker(f.user) == "bundled" && IMEInstaller.buildNumber(at: f.user) == 107,
                  "입력기 설치: 첫 설치는 검증한 내장 입력기를 복사")
            check(events == ["trust:bundled(user absent)", "trust:HaneulKeyboardIM.app", "register:user"], "입력기 설치: 첫 설치 순서(내장본 확인 → 사본 확인 → 놓고 등록)")
        }
        for (installed, replaced) in [("107", false), ("108", false), ("106", true), ("숫자 아님", true)] {
            try run("user-\(installed)", user: installed) { result, events, f in
                check((try? result.get()) == f.user && marker(f.user) == (replaced ? "bundled" : "user"),
                      "입력기 설치: 설치본 빌드 \(installed) / 내장 107 → \(replaced ? "교체" : "그대로 재등록")")
                check(events.contains("stop") == replaced && events.last == "register:user",
                      "입력기 설치: 교체할 때만 입력기를 멈춤 (\(installed))")
            }
        }
        try run("user-untrusted", user: "200", untrusted: ["user"]) { result, events, f in
            check((try? result.get()) == f.user && marker(f.user) == "bundled" && IMEInstaller.buildNumber(at: f.user) == 107,
                  "입력기 설치: 믿을 수 없는 설치본은 빌드 번호가 커도 내장 입력기로 교체")
            check(events.suffix(3) == ["stop", "unregister:user", "register:user"], "입력기 설치: 교체 뒤 옛 등록을 지우고 다시 등록")
        }

        // 앱 시작(prepareInstalledBundle): 디스크에 새 번들을 만들지 않는다(H-01).
        try run("prepare-none", prepare: true) { result, events, f in
            check((try? result.get()) == .some(nil) && events.isEmpty && !fm.fileExists(atPath: f.user.path), "앱 시작: 설치본이 없으면 아무것도 하지 않음")
        }
        try run("prepare-older", user: "106", prepare: true) { result, events, f in
            check((try? result.get()) == f.user && marker(f.user) == "user" && !events.contains("stop"),
                  "앱 시작: 내장본이 더 새 것이어도 시작할 때는 복사하지 않음")
        }
        try run("prepare-untrusted", user: "106", untrusted: ["user"], prepare: true) { result, events, f in
            check((try? result.get()) == f.user && marker(f.user) == "bundled" && events.contains("stop") && events.last == "register:user",
                  "앱 시작: 믿을 수 없는 설치본만 믿을 수 있는 내장본으로 교체")
        }
        try run("prepare-both-untrusted", user: "106", untrusted: ["user", "bundled"], prepare: true) { result, events, f in
            if case .untrustedBundle = error(result) { check(marker(f.user) == "user" && !events.contains("stop"), "앱 시작: 내장본도 못 믿으면 설치본을 건드리지 않음") }
            else { check(false, "앱 시작: 내장본 불신 \(result)") }
        }
        try run("prepare-system", system: "107", user: "106", prepare: true) { result, events, f in
            check((try? result.get()) == f.system && events == ["trust:system", "remove-leftover", "register:system"], "앱 시작: 시스템 설치본 우선")
        }
    }

    /// 2026-12-30 (#286, 리뷰 18): 입력기는 새 사본이 다 준비된 뒤, 바꾸기 직전에만 멈춘다. 예전엔 먼저 멈춰서 교체가 계속 실패하는 동안
    /// (디스크가 가득 참·폴더에 쓸 수 없음) 앱을 켤 때마다 치던 한글이 끊겼다. 설치 버튼과 앱 시작 둘 다 같은 길을 지난다.
    private static func imeReplacementOrder(in root: URL, _ check: (Bool, String) -> Void) throws {
        let fm = FileManager.default
        for prepare in [false, true] {
            let label = prepare ? "앱 시작" : "설치"
            let folder = root.appendingPathComponent(prepare ? "prepare" : "install").appendingPathComponent("Input Methods")
            let user = folder.appendingPathComponent("HaneulKeyboardIM.app")
            let bundled = folder.deletingLastPathComponent().appendingPathComponent("bundled/HaneulKeyboardIM.app")
            let payload = bundled.appendingPathComponent("Contents/Resources/dictionary.txt")
            func reset() throws {
                try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
                for (url, build) in [(user, "106"), (bundled, "107")] {
                    try? fm.removeItem(at: url)
                    try makeBundle(url, build: build, identifier: IMEInstaller.imeBundleID)
                }
                try fm.createDirectory(at: payload.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("사전".utf8).write(to: payload)
            }
            /// 돌려주는 값: 오류, 멈춘 횟수.
            func replace(trustsStaging: Bool = true, stop: @escaping () throws -> Void = {}) -> (Error?, Int) {
                var stops = 0
                var operations = IMEInstaller.DiskOperations.live
                operations.systemURL = root.appendingPathComponent("none/HaneulKeyboardIM.app")
                operations.userURL = user
                operations.bundledURL = { bundled }
                operations.isTrusted = { url in url == user ? !prepare : url == bundled ? true : trustsStaging }
                operations.stopIME = { stops += 1; try stop() }
                operations.removeUserLeftover = {}
                operations.register = { _ in }
                operations.unregister = { _ in }
                do {
                    _ = try prepare ? IMEInstaller.prepareInstalledBundle(operations) : IMEInstaller.installBundleOnDisk(operations)
                    return (nil, stops)
                } catch { return (error, stops) }
            }
            func untouched() -> Bool {
                try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
                return IMEInstaller.buildNumber(at: user) == 106 && (try? fm.contentsOfDirectory(atPath: folder.path)) == ["HaneulKeyboardIM.app"]
            }

            try reset()
            try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: payload.path)
            let copyFailure = replace()
            check(copyFailure.0 != nil && copyFailure.1 == 0, "입력기 교체(\(label)): 복사하다 실패하면 입력기를 멈추지 않음")
            check(untouched(), "입력기 교체(\(label)): 복사하다 실패하면 옛 입력기 그대로, 잔재 없음")

            try reset()
            try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
            let readOnly = replace()
            check(readOnly.0 != nil && readOnly.1 == 0 && untouched(), "입력기 교체(\(label)): 폴더에 쓸 수 없으면 입력기를 멈추지 않음")

            try reset()
            let badCopy = replace(trustsStaging: false)
            if case .untrustedBundle? = badCopy.0 as? IMEInstallError { check(badCopy.1 == 0 && untouched(), "입력기 교체(\(label)): 복사본 서명이 틀리면 멈추지도 바꾸지도 않음") }
            else { check(false, "입력기 교체(\(label)): 복사본 서명 확인 \(String(describing: badCopy.0))") }

            try reset()
            var ready = false
            let success = replace(stop: {
                let staged = (try? fm.contentsOfDirectory(atPath: folder.path))?.filter { $0.contains(".staging-") } ?? []
                let copy = folder.appendingPathComponent(staged.first ?? "없음")
                ready = staged.count == 1 && IMEInstaller.buildNumber(at: copy) == 107 && IMEInstaller.buildNumber(at: user) == 106
                    && (try? String(contentsOf: copy.appendingPathComponent("Contents/Resources/dictionary.txt"), encoding: .utf8)) == "사전"
            })
            check(success.0 == nil && success.1 == 1 && ready, "입력기 교체(\(label)): 새 사본이 다 준비된 뒤, 옛 입력기를 바꾸기 직전에 한 번 멈춤")
            check(IMEInstaller.buildNumber(at: user) == 107 && (try? fm.contentsOfDirectory(atPath: folder.path)) == ["HaneulKeyboardIM.app"], "입력기 교체(\(label)): 새 입력기만 남음")

            try reset()
            let notStopped = replace(stop: { throw IMEInstallError.replaceFailed("멈추지 못함") })
            check(notStopped.0 != nil && untouched(), "입력기 교체(\(label)): 멈추지 못하면 바꾸지 않음")
        }
    }

    /// 2026-12-30 (#330): 처음 설치도 다른 자리에서 다 된 사본을 한 번에 놓는다. 예전엔 입력기 폴더 안에 바로 복사해, 속이 덜 찼을 때 macOS가 그 폴더를
    /// 훑으면 입력기가 아닌 것으로 굳었다. 폴더의 수정 시각은 속이 차도 그대로라 다시 보지 않는다(27.3.1 가상 Mac에서 재현 — 허용해도 켜지지 않았다).
    private static func imeFirstPlacement(in root: URL, _ check: (Bool, String) -> Void) throws {
        let fm = FileManager.default
        let folder = root.appendingPathComponent("Input Methods"), user = folder.appendingPathComponent("HaneulKeyboardIM.app")
        let bundled = root.appendingPathComponent("bundled/HaneulKeyboardIM.app")
        let payload = bundled.appendingPathComponent("Contents/Resources/dictionary.txt")
        let before = Date(timeIntervalSince1970: 1_700_000_000)
        func listing() -> [String] { (try? fm.contentsOfDirectory(atPath: folder.path)) ?? ["?"] }
        func modified() -> Date? { (try? fm.attributesOfItem(atPath: folder.path))?[.modificationDate] as? Date }
        /// 돌려주는 값: 오류, 서명을 본 사본마다 그 순간의 (사본이 폴더 밖에서 다 됨, 폴더는 아직 그대로임), 확인한 사본의 자리.
        func install(trustsCopy: Bool = true) throws -> (Error?, [(Bool, Bool)], [URL]) {
            try? fm.removeItem(at: root)
            try makeBundle(bundled, identifier: IMEInstaller.imeBundleID)
            try fm.createDirectory(at: payload.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("사전".utf8).write(to: payload)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try fm.setAttributes([.modificationDate: before], ofItemAtPath: folder.path)
            if !trustsCopy { try Data("다른 사전".utf8).write(to: payload) }
            var seen: [(Bool, Bool)] = [], copies: [URL] = []
            var operations = IMEInstaller.DiskOperations.live
            operations.systemURL = root.appendingPathComponent("none/HaneulKeyboardIM.app")
            operations.userURL = user
            operations.bundledURL = { bundled }
            operations.isTrusted = { url in
                guard url != bundled else { return true }
                copies.append(url)
                seen.append((!url.path.hasPrefix(folder.path) && fm.contentsEqual(atPath: url.path, andPath: bundled.path), listing().isEmpty && modified() == before))
                return trustsCopy
            }
            operations.stopIME = {}
            operations.removeUserLeftover = {}
            operations.register = { _ in }
            operations.unregister = { _ in }
            do { _ = try IMEInstaller.installBundleOnDisk(operations); return (nil, seen, copies) } catch { return (error, seen, copies) }
        }

        let first = try install()
        check(first.0 == nil && first.1.count == 1 && first.1.allSatisfy { $0.0 }, "입력기 첫 설치: 입력기 폴더 밖에서 다 된 사본을 확인함")
        check(first.1.allSatisfy { $0.1 }, "입력기 첫 설치: 놓기 전에는 입력기 폴더에 아무것도 만들지 않음")
        check(listing() == ["HaneulKeyboardIM.app"] && fm.contentsEqual(atPath: user.path, andPath: bundled.path), "입력기 첫 설치: 온전한 입력기 하나만 놓음")
        check(first.2.allSatisfy { !fm.fileExists(atPath: $0.path) && !fm.fileExists(atPath: $0.deletingLastPathComponent().path) }, "입력기 첫 설치: 준비한 자리를 치움")

        let untrusted = try install(trustsCopy: false)
        if case .untrustedBundle? = untrusted.0 as? IMEInstallError { check(listing().isEmpty && modified() == before, "입력기 첫 설치: 사본의 서명이 틀리면 놓지 않음") }
        else { check(false, "입력기 첫 설치: 사본 서명 확인 \(String(describing: untrusted.0))") }

        try? fm.removeItem(at: root)
        try makeBundle(bundled, identifier: IMEInstaller.imeBundleID)
        try fm.createDirectory(at: payload.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("사전".utf8).write(to: payload)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: payload.path)
        var operations = IMEInstaller.DiskOperations.live
        operations.systemURL = root.appendingPathComponent("none/HaneulKeyboardIM.app")
        operations.userURL = user
        operations.bundledURL = { bundled }
        operations.isTrusted = { _ in true }
        operations.stopIME = {}
        operations.removeUserLeftover = {}
        operations.register = { _ in }
        operations.unregister = { _ in }
        var failed = false
        do { _ = try IMEInstaller.installBundleOnDisk(operations) } catch { failed = true }
        check(failed && listing().isEmpty, "입력기 첫 설치: 복사하다 실패하면 반쪽 입력기를 남기지 않음")
    }

    /// install-update-F-1: 교체·삭제·재설치 뒤에는 같은 경로에서 새 빌드 번호를 읽어야 한다.
    /// `Bundle(url:)` 캐시로 옛 빌드를 읽으면 갱신이 성공해도 "입력기 갱신 필요"가 앱이 끝날 때까지 남았다.
    private static func buildNumbersAfterReplacement(in root: URL, _ check: (Bool, String) -> Void) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        for (label, read) in [("입력기", IMEInstaller.buildNumber(at:)), ("앱 이동", AppMover.buildNumber(at:))] {
            let installed = root.appendingPathComponent("\(label).app")
            try makeBundle(installed, build: "106")
            check(read(installed) == 106, "빌드 번호 \(label): 교체 전")
            let incoming = root.appendingPathComponent(".\(label).incoming")
            try makeBundle(incoming, build: "107")
            _ = try fm.replaceItemAt(installed, withItemAt: incoming)
            check(read(installed) == 107, "빌드 번호 \(label): 교체 뒤 같은 프로세스에서 새 값")
            try fm.removeItem(at: installed)
            check(read(installed) == nil, "빌드 번호 \(label): 삭제 뒤 없음")
            try makeBundle(installed, build: "108")
            check(read(installed) == 108, "빌드 번호 \(label): 재설치 뒤 새 값")
            try makeBundle(installed, build: "숫자 아님")
            check(read(installed) == nil, "빌드 번호 \(label): 정수가 아니면 없음")
        }
        check(IMERefreshDecision.shouldRefresh(installedBuild: AppMover.buildNumber(at: root.appendingPathComponent("없음.app")), bundledBuild: 107) == false,
              "빌드 번호: 못 읽으면 갱신하지 않음")
    }

    private static let quarantine = "com.apple.quarantine"
    private static func setQuarantine(_ url: URL) {
        let value = "0181;66000000;Safari;"
        _ = setxattr(url.path, quarantine, value, value.utf8.count, 0, 0)
    }
    private static func hasQuarantine(_ url: URL) -> Bool { getxattr(url.path, quarantine, nil, 0, 0, 0) >= 0 }

    /// install-update-F-3·F-10: 복사본을 staging에서 검증·격리 해제한 뒤에만 정본 경로에 놓는다.
    private static func appPlacement(in root: URL, _ check: (Bool, String) -> Void) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        func leftovers(_ directory: URL) -> [String] {
            ((try? fm.contentsOfDirectory(atPath: directory.path)) ?? []).filter { $0.contains("staging") }
        }
        func codeFile(_ app: URL) -> URL { app.appendingPathComponent("Contents/MacOS/app") }

        // 첫 복사: 격리된 원본 → 목적지는 격리 없음, 원본은 그대로, staging 안 남음
        let first = root.appendingPathComponent("first")
        try fm.createDirectory(at: first, withIntermediateDirectories: true)
        let source = first.appendingPathComponent("source.app")
        try makeBundle(source, build: "107")
        setQuarantine(source); setQuarantine(codeFile(source))
        check(hasQuarantine(source) && hasQuarantine(codeFile(source)), "앱 이동: 격리 fixture 준비")
        let destination = first.appendingPathComponent("HaneulKeyboard.app")
        var verified: [URL] = []
        var events: [String] = []
        var placedDuringVerify = true
        try AppMover.placeCopy(of: source, at: destination, verify: { url in
            verified.append(url); events.append("verify")
            placedDuringVerify = fm.fileExists(atPath: destination.path)
            return fm.fileExists(atPath: url.appendingPathComponent("Contents/Info.plist").path)
        }, stripQuarantine: { url in
            events.append("strip"); AppMover.stripQuarantine(at: url)
        })
        check(verified.count == 1 && verified.first != source && verified.first != destination, "앱 이동: 원본이 아니라 복사본을 검증")
        check(!placedDuringVerify, "앱 이동: 검증이 끝나기 전에는 정본 경로에 없음")
        check(events == ["verify", "strip"], "앱 이동: 서명 확인 뒤 격리 해제")
        check(AppMover.buildNumber(at: destination) == 107, "앱 이동: 첫 복사 정상 배치")
        check(!hasQuarantine(destination) && !hasQuarantine(codeFile(destination)), "앱 이동: 목적지 번들·내부 파일의 격리 해제")
        check(hasQuarantine(source), "앱 이동: 원본의 격리 속성은 건드리지 않음")
        check(leftovers(first).isEmpty, "앱 이동: 첫 복사 뒤 staging 없음")

        // 교체: 옛 번들의 격리가 새 번들로 옮아오지 않는다
        let replace = root.appendingPathComponent("replace")
        try fm.createDirectory(at: replace, withIntermediateDirectories: true)
        let existing = replace.appendingPathComponent("HaneulKeyboard.app")
        try makeBundle(existing, build: "106")
        setQuarantine(existing); setQuarantine(codeFile(existing))
        try AppMover.placeCopy(of: source, at: existing, verify: { _ in true })
        check(AppMover.buildNumber(at: existing) == 107 && !hasQuarantine(existing) && !hasQuarantine(codeFile(existing)),
              "앱 이동: 교체 뒤에도 격리 없음")
        check(leftovers(replace).isEmpty, "앱 이동: 교체 뒤 staging 없음")

        // 복사본 검증 실패: 첫 설치는 아무것도 안 남고, 교체는 옛 앱이 그대로다
        let rejected = root.appendingPathComponent("rejected")
        try fm.createDirectory(at: rejected, withIntermediateDirectories: true)
        let rejectedDestination = rejected.appendingPathComponent("HaneulKeyboard.app")
        var stripped = false
        var thrown = false
        do {
            try AppMover.placeCopy(of: source, at: rejectedDestination, verify: { _ in false }, stripQuarantine: { _ in stripped = true })
        } catch { thrown = (error as? AppMoveError) == .untrustedCopy }
        check(thrown && !fm.fileExists(atPath: rejectedDestination.path) && leftovers(rejected).isEmpty, "앱 이동: 검증 실패한 첫 복사는 남기지 않음")
        check(!stripped, "앱 이동: 검증 실패한 복사본의 격리를 벗기지 않음")
        try makeBundle(rejectedDestination, build: "106")
        thrown = false
        do { try AppMover.placeCopy(of: source, at: rejectedDestination, verify: { _ in false }) }
        catch { thrown = (error as? AppMoveError) == .untrustedCopy }
        check(thrown && AppMover.buildNumber(at: rejectedDestination) == 106 && leftovers(rejected).isEmpty, "앱 이동: 검증 실패한 교체는 옛 앱 보존")

        // 복사 중 실패: 반쪽 앱이 정본 경로에 남으면 다음 시도가 "다른 앱이 있어요"로 막힌다
        let partial = root.appendingPathComponent("partial")
        try fm.createDirectory(at: partial, withIntermediateDirectories: true)
        let brokenSource = partial.appendingPathComponent("source.app")
        try makeBundle(brokenSource)
        let unreadable = brokenSource.appendingPathComponent("Contents/zzz-locked")
        try Data("x".utf8).write(to: unreadable)
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: unreadable.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: unreadable.path) }
        let partialDestination = partial.appendingPathComponent("HaneulKeyboard.app")
        var failed = false
        do { try AppMover.placeCopy(of: brokenSource, at: partialDestination, verify: { _ in true }) } catch { failed = true }
        check(failed, "앱 이동: 복사 실패를 오류로 돌려줌")
        check(!fm.fileExists(atPath: partialDestination.path), "앱 이동: 복사 실패 뒤 정본 경로에 반쪽 앱 없음")
        check(leftovers(partial).isEmpty, "앱 이동: 복사 실패 뒤 staging 없음")

        // 2026-12-31 (#356): 옮긴 뒤 원본 치우기. 도중에 막혀도 실행 파일 없는 앱이 남지 않는다 — 통째로 없어지거나 그대로 남는다.
        let folder = root.appendingPathComponent("downloads")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let original = folder.appendingPathComponent("HaneulKeyboard.app")
        try makeBundle(original)
        func contents() -> [String] { ((try? fm.subpathsOfDirectory(atPath: original.path)) ?? []).sorted() }
        let whole = contents()
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        let blocked = AppMover.discard(original)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        check(!blocked && whole.count > 2 && contents() == whole, "앱 이동: 원본을 치우지 못하면 파일 하나 빠짐없이 그대로 남김")
        check(AppMover.discard(original) && !fm.fileExists(atPath: original.path), "앱 이동: 원본을 통째로 치움")
        check(!AppMover.discard(original), "앱 이동: 원본이 이미 없으면 아무것도 하지 않음")
    }

    /// install-update-F-9: 판단은 `launchSequence`가 실제로 돌려 본다. 앱 시작 코드는 시험 빌드에 못 넣어, 그 함수를 거치는지만 원문으로 본다.
    private static func launchOrder(_ check: (Bool, String) -> Void) {
        let app = (try? String(contentsOfFile: "Sources/App/HaneulKeyboardApp.swift", encoding: .utf8)) ?? ""
        check(app.contains("let core = AppCore(activateIMEOnLaunch: false)"), "앱 시작: 코어를 만들 때 입력기를 건드리지 않음")
        check(app.contains("AppLaunchSequence.run("), "앱 시작: 옮기기 판단과 입력기 갱신을 한 순서로 묶음")
        check(app.components(separatedBy: "ensureIMEActive").count - 1 == 1, "앱 시작: 입력기 갱신을 그 순서 밖에서 부르지 않음")
        // 2026-12-30 (#286, 리뷰 36): 창·아이콘·버전 기록은 모두 `finishLaunching`에 있고, 거기로 가는 길은 `AppLaunchCompletion` 하나다.
        func body(_ start: String) -> String {
            guard let from = app.range(of: start), let to = app.range(of: "\n    }\n", range: from.upperBound..<app.endIndex) else { return "" }
            return String(app[from.upperBound..<to.lowerBound])
        }
        let didFinish = body("func applicationDidFinishLaunching(_ notification: Notification) {")
        check(didFinish.contains("note(.didFinishLaunching)") && !didFinish.contains("noteLaunch(") && !didFinish.contains("launchWindow"),
              "앱 시작: 끝날 인스턴스가 창을 띄우거나 버전을 적지 않게 나머지를 따로 둠")
        check(body("func finishLaunching() {").contains("HaneulUpdate.noteLaunch(core.updater, onboardingDone: onboardingDone)")
              && app.components(separatedBy: "finishLaunching()").count - 1 == 2 && app.contains("if launch.note(event) { finishLaunching() }"),
              "앱 시작: 나머지로 가는 길은 하나")
        check(app.contains("moveToApplicationsIfNeeded(onOpenFailed:") && app.contains("note(.handOffFailed)"), "앱 시작: 옮긴 앱을 열지 못한 소식을 받음")
        // 2026-12-30 (#286, 리뷰 16)
        check(app.contains("imeMissing: IMEInstaller.isMissingFromDisk()") && app.contains("case .updateDone, .installIME: self.showSettings(tab: .update)"),
              "앱 시작: 입력기가 없으면 설정의 설치·업데이트를 엶")
    }

    /// install-update-F-4: 다른 계정의 입력기 프로세스가 교체·제거를 막지 않는다.
    private static func processScope(_ check: (Bool, String) -> Void) {
        let me = uid_t(501), other = uid_t(502)
        let userPath = RemovalObservation.userIME.appendingPathComponent("Contents/MacOS/HaneulKeyboardIM").path
        let systemPath = RemovalObservation.systemIME.appendingPathComponent("Contents/MacOS/HaneulKeyboardIM").path
        let otherHomePath = "/Users/다른 계정/Library/Input Methods/HaneulKeyboardIM.app/Contents/MacOS/HaneulKeyboardIM"
        let output = """
            1     0 /sbin/launchd
          100   \(me) \(userPath)
          200 \(other) \(otherHomePath)
          300 \(other) \(systemPath)
          400   \(me) /Applications/HaneulKeyboard.app/Contents/MacOS/HaneulKeyboard
          500   \(me) /tmp/HaneulKeyboardIMHelper
        깨진 줄
          abc   \(me) \(userPath)
          600   xyz \(userPath)
        """
        let parsed = RemovalObservation.parseIMEProcesses(output)
        check(parsed.map(\.pid) == [100, 200, 300], "프로세스: 입력기 실행본만 고르고 깨진 줄은 건너뜀")
        check(parsed.first { $0.pid == 200 }?.path == otherHomePath, "프로세스: 경로의 공백을 보존")
        let own = RemovalObservation.ownIMEProcesses(parsed, currentUID: me)
        check(own.map(\.0) == [100] && own.first?.1 == userPath, "프로세스: 현재 계정의 입력기만 센다")
        check(RemovalObservation.ownIMEProcesses(parsed, currentUID: 503).isEmpty, "프로세스: 내 입력기가 없으면 비어 있음")

        // 리뷰 B-P3-3: 조회 함수가 실제 현재 계정(getuid)으로 거르는 연결까지 본다.
        let current = getuid()
        let connected = RemovalObservation.imeProcesses(list: {
            .success([RemovalObservation.IMEProcess(pid: 100, uid: current, path: userPath),
                      RemovalObservation.IMEProcess(pid: 200, uid: current &+ 1, path: otherHomePath),
                      RemovalObservation.IMEProcess(pid: 300, uid: current &+ 1, path: systemPath)])
        })
        if case .success(let list) = connected {
            check(list.map(\.0) == [100], "프로세스: 조회 함수가 다른 계정 실행본을 뺌")
        } else { check(false, "프로세스: 조회 함수가 목록을 돌려줌") }
        struct ListFailure: Error {}
        if case .failure = RemovalObservation.imeProcesses(list: { .failure(ListFailure()) }) {
            check(true, "프로세스: 조회 실패를 그대로 올림")
        } else { check(false, "프로세스: 조회 실패를 빈 목록으로 숨기지 않음") }

        let notice = RemovalObservation.otherAccountNotice(parsed, currentUID: me, removingSystemIME: true)
        check(notice != nil && notice?.reachedGoal == false && notice?.text.contains("다른 계정") == true,
              "프로세스: 시스템 입력기를 다른 계정이 쓰면 알림")
        check(RemovalObservation.otherAccountNotice(parsed, currentUID: me, removingSystemIME: false) == nil,
              "프로세스: 시스템 입력기를 지우지 않으면 알리지 않음")
        check(RemovalObservation.otherAccountNotice(parsed.filter { $0.pid != 300 }, currentUID: me, removingSystemIME: true) == nil,
              "프로세스: 다른 계정 자기 폴더의 입력기는 종료를 기다리라고 하지 않음")

        struct Boom: Error {}
        func stop(_ snapshots: [Result<[(pid_t, String)], Error>], errors: [Int32: Int32] = [:]) -> (RemovalState, [(pid_t, Int32)]) {
            var signals: [(pid_t, Int32)] = []
            var remaining = snapshots
            var control = RemovalObservation.ProcessControl()
            control.list = { remaining.count > 1 ? remaining.removeFirst() : remaining[0] }
            control.signal = { pid, signal in
                signals.append((pid, signal))
                return errors[signal] ?? (signal == 0 ? ESRCH : 0)
            }
            control.pause = { _ in }
            return (RemovalObservation.stopIMEProcesses(control: control), signals)
        }
        let mine: [(pid_t, String)] = [(100, userPath)]
        let clean = stop([.success(mine), .success([]), .success([])])
        check(clean.0 == .removed && clean.1.first?.1 == SIGTERM, "프로세스: 내 입력기는 종료 후 제거됨으로 보고")
        check(!clean.1.contains { $0.1 == SIGKILL }, "프로세스: 정상 종료되면 강제 종료하지 않음")
        check(stop([.success([])]).0 == .alreadyAbsent, "프로세스: 실행본이 없으면 이미 없음")
        check(stop([.failure(Boom())]).0.reachedGoal == false, "프로세스: 목록 조회 실패를 없음으로 보지 않음")
        let foreign = stop([.success([(700, "/tmp/HaneulKeyboardIM")])])
        check(foreign.1.isEmpty && foreign.0.reachedGoal == false, "프로세스: 내 계정의 다른 위치 실행본은 건드리지 않고 멈춤")
        let denied = stop([.success(mine)], errors: [SIGTERM: EPERM, 0: EPERM])
        check(denied.0.reachedGoal == false && denied.0.text.contains("권한"), "프로세스: 종료 권한이 없으면 그 이유를 말함")
        check(denied.1.filter { $0.1 == SIGTERM }.count == 1 && !denied.1.contains { $0.1 == SIGKILL },
              "프로세스: 권한이 없으면 기다리거나 강제 종료하지 않음")
        // 2026-12-30 (#287, 리뷰 19): 설치·업데이트를 누른 사람에게 '제거 실패'라고 하지 않는다. 이유와 할 일은 그대로 보인다.
        for (label, list, denied, expected) in [
            ("권한 없음", mine, true, "입력기를 바꾸지 못했어요. 입력기 실행본을 종료할 권한이 없어요. 그 실행본을 띄운 계정에서 로그아웃한 뒤 다시 시도해 주세요."),
            ("다른 위치", [(700, "/tmp/HaneulKeyboardIM")], false, "입력기를 바꾸지 못했어요. 다른 위치의 입력기 실행본을 종료한 뒤 다시 시도해 주세요.")] {
            var control = RemovalObservation.ProcessControl()
            control.list = { .success(list) }; control.pause = { _ in }
            control.signal = { _, _ in denied ? EPERM : 0 }
            var message: String?
            do { try IMEInstaller.stopIMEProcess(control: control) } catch { message = error.localizedDescription }
            check(message == expected, "입력기 교체 오류(\(label)): \(message ?? "오류 없음")")
        }
        var quietControl = RemovalObservation.ProcessControl()
        quietControl.list = { .success([]) }
        do { try IMEInstaller.stopIMEProcess(control: quietControl); check(true, "입력기 교체: 실행본이 없으면 그대로 진행") }
        catch { check(false, "입력기 교체: 실행본이 없으면 그대로 진행 — \(error)") }
        let stubborn = stop([.success(mine), .success(mine), .success([])], errors: [0: 0])
        check(stubborn.0 == .removed && stubborn.1.contains { $0.0 == 100 && $0.1 == SIGKILL }, "프로세스: 안 끝나면 같은 실행본만 강제 종료")

        let noticed = RemovalSequence.run(mode: .wholeProduct, operations: .init(
            prepare: { .verified }, secureInput: { .verified }, stopProcesses: { .alreadyAbsent },
            removeInputMethods: { [RemovalStep(id: "ime", title: "시스템 입력기", state: .removed)] },
            verifyInputMethods: { [RemovalStep(id: "ime", title: "부재", state: .alreadyAbsent)] },
            unregister: { .removed }, observeInputSources: { .verified }, clearSettings: { .removed },
            removeMainApps: { .removed }, otherAccountNotice: { .needsUserAction("다른 계정") }))
        check(noticed.complete && noticed.steps.filter { $0.id == "other-accounts" }.count == 1,
              "프로세스: 다른 계정 안내는 제거를 막지 않고 보고서에 한 번 남음")
    }

    /// security-overlap-F-4 (2): 입력기 바이너리에는 프로세스 종료·ps·defaults 실행 코드가 없어야 한다.
    /// 입력기가 자기 정리에 쓰는 lsregister 호출은 남아 있어야 한다.
    private static func imeTargetBoundary(_ check: (Bool, String) -> Void) {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: fm.currentDirectoryPath)
        func text(_ path: String) -> String {
            (try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? ""
        }
        // 2026-11-17 (폴더 정리): 하위 폴더까지 훑고, 목록의 파일이 실제로 있는지도 본다 — 없는 파일은 빈 글이라 금지어 검사가 헛돈다.
        let imeFiles = ["IMESources", "Shared"].flatMap { directory -> [String] in
            let walker = fm.enumerator(atPath: root.appendingPathComponent(directory).path)
            return ((walker?.allObjects as? [String]) ?? [])
                .filter { $0.hasSuffix(".swift") }
                .map { "\(directory)/\($0)" }
        }
        check(imeFiles.count > 20 && imeFiles.contains("Shared/BundleTrust.swift")
              && imeFiles.allSatisfy { fm.fileExists(atPath: root.appendingPathComponent($0).path) },
              "입력기 경계: 입력기 소스를 찾음(\(imeFiles.count)개, BundleTrust 포함)")
        // 2026-11-17 (#267 Codex 리뷰 P2): 읽기에 실패하면 빈 글이 되어 금지어 검사가 위반 없음으로 센다 — 못 읽은 파일을 실패로 본다.
        let unreadable = imeFiles.filter { text($0).isEmpty }
        check(unreadable.isEmpty, "입력기 경계: 입력기 소스를 모두 읽음 \(unreadable)")
        for forbidden in ["kill(", "/bin/ps", "/usr/bin/defaults", "NSRunningApplication", "CFPreferencesSetValue"] {
            let offenders = imeFiles.filter { text($0).contains(forbidden) }
            check(offenders.isEmpty, "입력기 경계: \(forbidden) 없음 \(offenders)")
        }
        let shared = text("Shared/RemovalObservation.swift")
        check(shared.contains("lsregister") && shared.contains("\"-u\""), "입력기 경계: 자기 정리의 lsregister 호출은 유지")
        check(imeFiles.map { text($0).components(separatedBy: "Process()").count - 1 }.reduce(0, +) == 1,
              "입력기 경계: 프로세스 실행은 lsregister 한 곳뿐")

        let project = text("project.yml")
        guard let start = project.range(of: "\n  HaneulKeyboardIM:\n"),
              let end = project.range(of: "\n    info:", range: start.upperBound..<project.endIndex) else {
            check(false, "입력기 경계: project.yml에서 입력기 타깃을 찾지 못함")
            return
        }
        let imeTarget = project[start.upperBound..<end.lowerBound]
        check(!imeTarget.contains("- path: Sources") && !imeTarget.contains("RemovalMainAppOperations"),
              "입력기 경계: 메인 앱 전용 파일이 입력기 타깃에 없음")
        check(project.contains("      - path: Sources\n"), "입력기 경계: 메인 앱 타깃은 Sources 폴더를 통째로 포함")
        let mainOnly = text("Sources/Install/RemovalMainAppOperations.swift")
        check(mainOnly.contains("stopIMEProcesses") && mainOnly.contains("clearProductSettings"),
              "입력기 경계: 프로세스 종료·설정 정리는 메인 앱 전용 파일에 있음")
        let listed = text("scripts/uninstall.sh") + text("scripts/run_updater_tests.sh")
        check(listed.components(separatedBy: "RemovalMainAppOperations.swift").count - 1 == 2,
              "입력기 경계: 복구 CLI·테스트 컴파일 목록에 메인 앱 전용 파일 포함")
    }
}
