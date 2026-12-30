import Carbon
import CoreServices
import Foundation
import Darwin

struct RemovalTarget: Sendable {
    let url: URL
    let identifier: String
    let fileNumber: UInt64
    let device: UInt64
}

struct RemovalCancelled: LocalizedError {
    var errorDescription: String? { "관리자 권한 요청을 취소했어요" }
}

/// `RemovalState.appNeedsFinder`로 알릴 까닭으로 관리자 제거가 멈췄다(#345).
struct RemovalAppNeedsFinder: Error {}

/// 2026-10-11: 같은 정책을 쓰되 실제 OS 관측 오류는 숨기지 않는다.
/// 2026-11-07 (#176): 이 파일은 입력기에도 컴파일되므로 입력기가 자기 정리에 쓰는 것만 둔다 — 관측, 자기 번들 삭제,
/// lsregister 등록 해제, 입력 소스 바꾸기와 끄기(`secureInput`·`turnOffInputSources`). ps·kill·defaults 실행과 설정 정리는
/// `Sources/Install/RemovalMainAppOperations.swift`에 있어 입력기 바이너리에 들어가지 않는다.
enum RemovalObservation {
    static let mainID = "com.hyunjincho.haneulkeyboard"
    static let imeID = "com.hyunjincho.inputmethod.haneul"
    static let userIME = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Input Methods/HaneulKeyboardIM.app")
    static let systemIME = URL(fileURLWithPath: "/Library/Input Methods/HaneulKeyboardIM.app")
    static let lsregister = "/System/Library/Frameworks/CoreServices.framework/Versions/Current/Frameworks/LaunchServices.framework/Versions/Current/Support/lsregister"

    static func isMissing(_ error: Error) -> Bool {
        let error = error as NSError
        return error.domain == NSCocoaErrorDomain && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code)
            || error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT)
    }
    static func absence(at url: URL) -> RemovalState {
        do { _ = try FileManager.default.attributesOfItem(atPath: url.path); return .failed("파일이 남아 있어요: \(url.path)") }
        catch { return isMissing(error) ? .alreadyAbsent : .unknown("경로를 읽지 못했어요: \(url.path)") }
    }

    static func pathSafety(_ url: URL) -> RemovalState {
        var current = url
        while current.path != "/" {
            do {
                if try FileManager.default.attributesOfItem(atPath: current.path)[.type] as? FileAttributeType == .typeSymbolicLink {
                    return .preserved("연결된 경로는 자동으로 지우지 않아요: \(current.path)")
                }
            } catch { if !isMissing(error) { return .unknown("경로를 읽지 못했어요: \(current.path)") } }
            current.deleteLastPathComponent()
        }
        return .verified
    }

    static func verifyInputMethods(_ urls: [URL] = [userIME, systemIME]) -> [RemovalStep] {
        urls.map { RemovalStep(id: "ime", title: "입력기 파일 부재 재확인", state: absence(at: $0), target: $0.path) }
    }

    /// 끊어진 링크도 존재로 취급하고, 링크 및 조상 링크를 따라 지우지 않는다.
    static func capture(_ url: URL, identifier: String,
                        trust: (URL) -> Bool = { BundleTrust.isSameTeamSignedBundle(at: $0) }) -> (RemovalTarget?, RemovalState) {
        let fm = FileManager.default
        var bundleExists = false
        do {
            let attrs = try fm.attributesOfItem(atPath: url.path)
            bundleExists = true
            guard attrs[.type] as? FileAttributeType == .typeDirectory else {
                return (nil, .preserved("디렉터리 또는 제품 번들이 아니에요: \(url.path)"))
            }
            let safe = pathSafety(url)
            guard safe.reachedGoal else { return (nil, safe) }
            let data = try Data(contentsOf: url.appendingPathComponent("Contents/Info.plist"))
            let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
            guard info?["CFBundleIdentifier"] as? String == identifier else {
                return (nil, .preserved("제품 ID가 다르거나 읽을 수 없어요: \(url.path)"))
            }
            guard trust(url) else { return (nil, .preserved("제품 서명이 손상됐거나 Team을 확인하지 못했어요: \(url.path)")) }
            guard let inode = attrs[.systemFileNumber] as? NSNumber, let device = attrs[.systemNumber] as? NSNumber else {
                return (nil, .unknown("파일 식별자를 확인하지 못했어요: \(url.path)"))
            }
            return (RemovalTarget(url: url, identifier: identifier, fileNumber: inode.uint64Value, device: device.uint64Value), .verified)
        } catch {
            return (nil, !bundleExists && isMissing(error) ? .alreadyAbsent : .unknown("제거 대상을 읽지 못했어요: \(url.path)"))
        }
    }

    static func remove(_ target: RemovalTarget, admin: ((RemovalTarget) throws -> Void)? = nil,
                       trust: (URL) -> Bool = { BundleTrust.isSameTeamSignedBundle(at: $0) },
                       removeItem: (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) }) -> RemovalState {
        let (current, state) = capture(target.url, identifier: target.identifier, trust: trust)
        if state == .alreadyAbsent { return state }
        guard let current, state.reachedGoal else { return state }
        guard current.fileNumber == target.fileNumber && current.device == target.device else {
            return .preserved("삭제 직전에 대상이 바뀌었어요: \(target.url.path)")
        }
        // 2026-10-12 #90: removeItem은 일부 내용을 지운 뒤 실패할 수 있다.
        // 재귀 삭제를 권한 검사로 쓰지 않고, 번들 전체를 읽기 전용으로 먼저 확인한다.
        let canRemoveLocally = canRemoveWithoutAdmin(target.url)
        let (latest, latestState) = capture(target.url, identifier: target.identifier, trust: trust)
        if latestState == .alreadyAbsent { return latestState }
        guard let latest, latestState.reachedGoal else { return latestState }
        guard latest.fileNumber == target.fileNumber && latest.device == target.device else {
            return .preserved("권한 확인 중 제거 대상이 바뀌었어요: \(target.url.path)")
        }
        do {
            if canRemoveLocally {
                // 권한은 검사 뒤에도 바뀔 수 있다. 실제 삭제가 실패하면 그대로 실패로
                // 보고하고, 이미 변경됐을 수 있는 번들로 관리자 인증을 다시 요청하지 않는다.
                try removeItem(target.url)
            } else {
                guard let admin else { return .preserved("제거 권한이 없어 파일을 보존했어요: \(target.url.path)") }
                try admin(target)
            }
            let remaining = absence(at: target.url)
            return remaining == .alreadyAbsent ? .removed : remaining
        } catch is RemovalCancelled { return .cancelled("관리자 권한 요청을 취소했어요") }
        catch is RemovalAppNeedsFinder { return .appNeedsFinder }
        catch { return .failed("삭제하지 못했어요: \(target.url.path) (\(error.localizedDescription))") }
    }

    /// 권한 조회는 삭제 성공의 보장이 아니라 실행 경로 선택이다. 링크의 대상은 순회하지 않는다.
    /// 2026-12-30 (#316, 리뷰 2): 전체 제거가 개인 사전·설정을 건드리기 전에 메인 앱에도 묻는다. 아무것도 바꾸지 않는다.
    static func canRemoveWithoutAdmin(_ url: URL) -> Bool {
        let fm = FileManager.default
        func writableDirectory(_ directory: URL) -> Bool {
            fm.isWritableFile(atPath: directory.path) && fm.isExecutableFile(atPath: directory.path)
        }
        func canRemoveEntry(_ item: URL) -> Bool {
            guard writableDirectory(item.deletingLastPathComponent()), fm.isDeletableFile(atPath: item.path),
                  let attributes = try? fm.attributesOfItem(atPath: item.path),
                  // 잠근 파일(Finder의 `잠금`)은 지울 권한이 있어도 지워지지 않는다. `isDeletableFile`은 이것을 보지 않는다(2026-12-30 #316 실측).
                  attributes[.immutable] as? Bool != true, attributes[.appendOnly] as? Bool != true else { return false }
            if attributes[.type] as? FileAttributeType == .typeDirectory {
                return writableDirectory(item) && fm.isReadableFile(atPath: item.path)
            }
            return true
        }
        guard canRemoveEntry(url) else { return false }
        var unreadable = false
        guard let entries = fm.enumerator(at: url, includingPropertiesForKeys: nil, options: [], errorHandler: { _, _ in
            unreadable = true
            return false
        }) else { return false }
        for case let item as URL in entries {
            guard canRemoveEntry(item) else { return false }
        }
        return !unreadable
    }

    enum Registration {
        case paths([URL]), unknown(String)
    }
    /// deprecated API를 사용해 오류를 함께 얻는다. NSWorkspace의 빈 배열과 조회 실패를 구분한다.
    static func registrations(for identifier: String) -> Registration {
        var error: Unmanaged<CFError>?
        if let list = LSCopyApplicationURLsForBundleIdentifier(identifier as CFString, &error)?.takeRetainedValue() as? [URL] {
            return .paths(list.map(\.standardizedFileURL))
        }
        if let error = error?.takeRetainedValue() {
            let code = CFErrorGetCode(error)
            if code == Int(kLSApplicationNotFoundErr) { return .paths([]) }
            return .unknown("앱 등록을 조회하지 못했어요 (\(code))")
        }
        return .unknown("앱 등록 조회가 결과 없이 끝났어요")
    }
    static func unregister(_ urls: [URL], identifier: String) -> RemovalState {
        var removed = false
        for url in urls {
            switch registrations(for: identifier) {
            case .unknown(let reason): return .unknown(reason)
            case .paths(let paths):
                guard paths.contains(url.standardizedFileURL) else { continue }
            }
            let task = Process(); let pipe = Pipe()
            task.executableURL = URL(fileURLWithPath: lsregister); task.arguments = ["-u", url.path]
            task.standardOutput = pipe; task.standardError = pipe
            do {
                try task.run(); _ = pipe.fileHandleForReading.readDataToEndOfFile(); task.waitUntilExit()
            } catch { return .failed("시스템 등록 해제 명령을 실행하지 못했어요") }
            switch registrations(for: identifier) {
            case .unknown(let reason): return .unknown(reason)
            case .paths(let paths):
                if paths.contains(url.standardizedFileURL) {
                    return .failed("등록이 남아 있어요: \(url.path) (명령 결과 \(task.terminationStatus))")
                }
                removed = true // nonzero라도 정확한 경로의 부재를 재조회한 경우에만 목표 달성.
            }
        }
        return removed ? .removed : .alreadyAbsent
    }

    @MainActor static func inputSources() -> [TISInputSource]? {
        TISCreateInputSourceList(nil, true)?.takeRetainedValue() as? [TISInputSource]
    }
    static func property(_ source: TISInputSource, _ key: CFString) -> String? {
        guard let p = TISGetInputSourceProperty(source, key) else { return nil }
        return Unmanaged<CFString>.fromOpaque(p).takeUnretainedValue() as String
    }
    static func flag(_ source: TISInputSource, _ key: CFString) -> Bool? {
        guard let p = TISGetInputSourceProperty(source, key) else { return nil }
        return CFBooleanGetValue(Unmanaged<CFBoolean>.fromOpaque(p).takeUnretainedValue())
    }
    static func isOurs(_ source: InputSourceSnapshot) -> Bool {
        source.bundleID == imeID || (source.id?.hasPrefix(imeID) ?? false)
    }

    /// 제거가 입력 소스를 읽고 고르고 끄는 macOS 동작. 시험은 실측한 대로 답하는 가짜를 넣는다. 제품은 항상 `live`다.
    @MainActor struct InputSourceControl {
        var list: @MainActor () -> [InputSourceSnapshot]?
        var current: @MainActor () -> InputSourceSnapshot?
        var select: @MainActor (InputSourceSnapshot) -> Bool
        var disable: @MainActor (InputSourceSnapshot) -> Void

        static var live: InputSourceControl {
            InputSourceControl(list: { inputSources()?.map(snapshot) },
                               current: { (TISCopyCurrentKeyboardInputSource()?.takeRetainedValue()).map(snapshot) },
                               select: { $0.reference.map { TISSelectInputSource($0) == noErr } ?? false },
                               disable: { if let source = $0.reference { _ = TISDisableInputSource(source) } })
        }
    }

    /// 우리 입력기가 선택돼 있으면 영문 자판으로 바꾼다. 여기서는 끄지 않는다.
    /// 2026-12-30 (#335): 예전엔 이 자리에서 껐다. 앱이 끄면 지금 로그인의 목록에서만 빠지고 macOS가 저장해 둔 목록은 그대로다
    /// (그 목록을 고칠 권한이 앱에 없다, 27.3.1 실측). 그 뒤 제거가 멈추면 입력 메뉴에서 사라진 하늘키보드를 앱이 되돌리지 못했다.
    @MainActor static func secureInput() -> RemovalState { secureInput(.live) }
    @MainActor static func secureInput(_ control: InputSourceControl) -> RemovalState {
        guard let current = control.current(), current.id != nil else { return .unknown("현재 입력 소스를 읽지 못했어요") }
        guard isOurs(current) else { return .verified }
        // 2026-11-13 (#226, 리뷰 install-update-F-3): 대체 소스는 선택 가능한 키보드 입력 소스로 고른다(`fallbackIndex`).
        // 예전 조건(우리 것 아님·켜짐·ASCII 가능)에는 문자 팔레트도 걸렸고, 팔레트를 고르면 키보드 입력 소스가 그대로라 제거가 멈췄다.
        guard let sources = control.list(), let index = fallbackIndex(sources), control.select(sources[index]),
              let selected = control.current(), !isOurs(selected) else {
            return .failed("영문 입력 소스로 전환하지 못했어요. 입력 소스에서 영문 자판을 선택한 뒤 다시 시도해 주세요")
        }
        return .verified
    }

    /// 입력기 파일이 없어진 것을 확인한 뒤에만 부른다(#335). 파일을 지워도 입력 메뉴에는 고를 수 없는 줄이 남아서 끈다.
    @MainActor static func turnOffInputSources() -> RemovalState { turnOffInputSources(.live) }
    @MainActor static func turnOffInputSources(_ control: InputSourceControl) -> RemovalState {
        // 관리자 암호를 기다리는 사이 다시 골랐을 수 있다.
        let input = secureInput(control)
        guard input.reachedGoal else { return input }
        guard let sources = control.list() else { return .unknown("입력 소스 목록을 조회하지 못했어요") }
        for source in sources where isOurs(source) && source.enabled == true { control.disable(source) }
        return observeInputSources(control)
    }

    struct InputSourceSnapshot {
        var id: String?
        var bundleID: String?
        var type: String?
        var enabled: Bool?
        var selected: Bool?
        /// 2026-11-13 (#226): 대체 소스 고르기(`fallbackIndex`)에 쓴다.
        var category: String?
        var asciiCapable: Bool?
        var selectCapable: Bool?
        /// 읽어 온 원본. 고르거나 끌 때 쓴다.
        var reference: TISInputSource?
    }

    static func snapshot(_ source: TISInputSource) -> InputSourceSnapshot {
        InputSourceSnapshot(id: property(source, kTISPropertyInputSourceID),
            bundleID: property(source, kTISPropertyBundleID), type: property(source, kTISPropertyInputSourceType),
            enabled: flag(source, kTISPropertyInputSourceIsEnabled), selected: flag(source, kTISPropertyInputSourceIsSelected),
            category: property(source, kTISPropertyInputSourceCategory),
            asciiCapable: flag(source, kTISPropertyInputSourceIsASCIICapable),
            selectCapable: flag(source, kTISPropertyInputSourceIsSelectCapable), reference: source)
    }

    /// 제거·자기 정리 때 우리 입력기 대신 고를 입력 소스. 2026-11-13 (#226, 리뷰 install-update-F-3):
    /// 우리 것이 아니고, 켜져 있고, ASCII 입력이 되고, 선택할 수 있는 **키보드 입력 소스**(범주 `TISCategoryKeyboardInputSource`)만 고른다.
    /// 문자 팔레트(이모지·기호, 길게 누르기, 받아쓰기 — 범주 `TISCategoryPaletteInputSource`)는 골라도 키보드 입력 소스가 바뀌지 않는다.
    /// 키보드 자판(`TISTypeKeyboardLayout`, 예 ABC)을 먼저 고르고, 없으면 다른 입력기의 영문 모드를 고른다. 속성을 못 읽으면 제외한다.
    static func fallbackIndex(_ sources: [InputSourceSnapshot]) -> Int? {
        let candidates = sources.indices.filter { index in
            let source = sources[index]
            return !isOurs(source) && source.enabled == true && source.asciiCapable == true && source.selectCapable == true
                && source.category == kTISCategoryKeyboardInputSource as String
        }
        return candidates.first { sources[$0].type == kTISTypeKeyboardLayout as String } ?? candidates.first
    }

    /// TextInputSources.h: 자식 모드는 자신과 부모가 모두 enabled일 때만 선택 가능하다.
    /// 부모를 끈 뒤에도 남는 자식 enabled 플래그를 실제 활성 입력기로 오인하지 않는다.
    static func inputSourceState(_ sources: [InputSourceSnapshot], currentID: String?) -> RemovalState {
        guard let currentID else { return .unknown("현재 입력 소스를 확인하지 못했어요") }
        guard !currentID.hasPrefix(imeID) else {
            return .needsUserAction("영문이나 다른 입력 소스로 전환한 뒤 다시 시도해 주세요")
        }
        let ours = sources.filter(isOurs)
        let parents = ours.filter {
            $0.id == imeID && $0.bundleID == imeID
                && $0.type == kTISTypeKeyboardInputMethodModeEnabled as String
        }
        for source in ours {
            guard let enabled = source.enabled else { return .unknown("입력 소스 활성 상태를 확인하지 못했어요") }
            if !enabled { continue }
            if source.id == imeID + ".korean", source.bundleID == imeID,
               source.type == kTISTypeKeyboardInputMode as String,
               source.selected == false, parents.count == 1, parents[0].enabled == false {
                continue
            }
            return .needsUserAction("시스템 설정 → 키보드 → 입력 소스에서 하늘키보드를 제거한 뒤 다시 시도해 주세요")
        }
        return ours.isEmpty ? .alreadyAbsent : .verified
    }

    @MainActor static func observeInputSources() -> RemovalState { observeInputSources(.live) }
    @MainActor static func observeInputSources(_ control: InputSourceControl) -> RemovalState {
        guard let sources = control.list() else { return .unknown("입력 소스 목록을 조회하지 못했어요") }
        return inputSourceState(sources, currentID: control.current()?.id)
    }
}
