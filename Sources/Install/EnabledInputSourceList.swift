import AppKit
import Carbon
import Foundation

/// macOS가 이미 허용한 하늘키보드를 지금 로그인의 입력 메뉴에 다시 넣는다.
///
/// 2026-12-30 (#336): 하늘키보드를 지워도 macOS가 저장해 둔 '켜진 입력 소스' 목록에는 남는다(앱에는 그 목록을 고칠 권한이 없다). 그런 Mac에 다시 설치하면
/// macOS는 이미 켜진 것으로 보아, 켜 달라고 하고 `허용`을 눌러도 바뀌는 것이 없었다. 입력 메뉴에는 Mac을 다시 시동해야 나왔다(27.3.1 실측).
///
/// 입력 소스를 하나라도 켜거나 끄면 macOS가 입력 메뉴의 목록을 다시 만든다. 그래서 꺼져 있던 애플 자판 하나를 켰다 바로 끈다.
/// 목록은 켜고 끈 프로세스가 아는 대로 만들어진다. 설치하기 전부터 떠 있던 앱은 하늘키보드를 꺼진 것으로 기억하고 있어, 새로 띄운 프로세스가 해야 한다.
///
/// 2026-12-30 (#345): 그것만으로는 모자랐다. 앱들은 입력기 폴더를 직접 보지 않고 macOS가 메모판에 적어 둔 폴더 날짜를 보는데, 그 날짜가 설치 뒤에도 옛날 그대로일 때가 있다.
/// 그러면 입력기를 지운 동안 열린 텍스트 편집기 같은 앱은 새 입력기를 모른다. 메뉴에서 하늘키보드를 골라도 영문 그대로이고, 앱을 다시 열어도 같다(27.3.1에서 재현).
/// 그래서 적어 둔 날짜부터 지운다. 지워지면 앱들이 폴더를 다시 본다.
enum EnabledInputSourceList {
    typealias Snapshot = RemovalObservation.InputSourceSnapshot

    static let argument = "--rebuild-enabled-input-sources"

    enum Outcome: Int32 {
        case rebuilt = 0
        /// macOS가 아직 허용받지 않았다. 켜 달라고 물어야 한다.
        case notAllowed = 3
        case failed = 4
    }

    // MARK: - 새로 띄운 프로세스가 하는 일

    /// 입력 소스를 읽고 켜고 끄는 macOS 동작. 시험은 가짜를 넣는다.
    struct Control {
        /// macOS가 메모판에 적어 둔 입력기·자판 폴더 날짜를 지운다.
        var forgetFolderDates: () -> Void
        var list: () -> [Snapshot]?
        var enable: (Snapshot) -> Bool
        var disable: (Snapshot) -> Void

        @MainActor static var live: Control {
            Control(forgetFolderDates: { NSPasteboard(name: folderDates).clearContents() },
                    list: { MainActor.assumeIsolated { RemovalObservation.inputSources()?.map(RemovalObservation.snapshot) } },
                    enable: { $0.reference.map { TISEnableInputSource($0) == noErr } ?? false },
                    disable: { if let source = $0.reference { _ = TISDisableInputSource(source) } })
        }
    }

    /// macOS가 쓰는 이름이다. 이름이 바뀐 macOS에서는 빈 메모판을 하나 비울 뿐 아무 일도 없다.
    private static let folderDates = NSPasteboard.Name("AppleIntlFileCacheModificationDatePasteboard")

    /// 앱이 시작하는 자리(`HaneulKeyboardMain`)가 맨 먼저 부른다. 이 일만 하러 띄운 실행이면 하고 끝낸다.
    @MainActor static func runIfRequested(_ arguments: [String] = CommandLine.arguments) {
        guard arguments.dropFirst().first == argument else { return }
        let outcome = rebuild(.live)
        // 켜고 끈 것이 다른 앱에 전해질 틈을 준다.
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        exit(outcome.rawValue)
    }

    static func rebuild(_ control: Control) -> Outcome {
        // 아직 허용하지 않은 입력기여도 지운다. 이어서 허용하면 그때 앱들이 새로 읽는다.
        control.forgetFolderDates()
        guard let sources = control.list() else { return .failed }
        guard InputSourceActivation.resolve(sources) == .ready else { return .notAllowed }
        guard let index = spareLayout(sources) else { return .failed }
        let enabled = control.enable(sources[index])
        control.disable(sources[index])
        return enabled ? .rebuilt : .failed
    }

    /// 켰다 끌 자판. 꺼져 있는 애플 영문 자판만 고른다 — macOS가 허용할지 묻지 않고, 사용자가 켜 둔 것이 바뀌지 않는다.
    static func spareLayout(_ sources: [Snapshot]) -> Int? {
        let candidates = sources.indices.filter { index in
            let source = sources[index]
            return source.type == kTISTypeKeyboardLayout as String && source.id?.hasPrefix("com.apple.keylayout.") == true
                && source.enabled == false && source.asciiCapable == true && source.selectCapable == true
        }
        return candidates.first { sources[$0].id == "com.apple.keylayout.British" } ?? candidates.first
    }

    // MARK: - 설치하는 앱이 하는 일

    /// macOS가 이미 허용한 입력기여서 목록을 다시 만들었으면 true. 이 앱에 켜짐이 보이는 것은 조금 뒤다.
    static func rebuildInNewProcess(executable: URL? = Bundle.main.executableURL, timeLimit: TimeInterval = 5) async -> Bool {
        guard let executable else { return false }
        let process = Process()
        process.executableURL = executable
        process.arguments = [argument]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let status: Int32? = await withCheckedContinuation { continuation in
            process.terminationHandler = { continuation.resume(returning: $0.terminationReason == .exit ? $0.terminationStatus : nil) }
            do { try process.run() } catch {
                process.terminationHandler = nil
                continuation.resume(returning: nil)
                return
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeLimit) { if process.isRunning { process.terminate() } }
        }
        haneulLog("HaneulKeyboard: enabled input source list — \(status.flatMap(Outcome.init).map { "\($0)" } ?? "no answer")")
        return status == Outcome.rebuilt.rawValue
    }
}

extension InputSourceActivation {
    /// macOS에서 읽은 입력 소스 전체로 판단한다.
    static func resolve(_ sources: [RemovalObservation.InputSourceSnapshot]) -> Self {
        resolve(sources.filter { $0.bundleID == RemovalObservation.imeID }.map { source in
            // 모드는 켜져 있어도 고를 수 없는 것이면 켜진 것으로 치지 않는다.
            Source(id: source.id, enabled: source.id == InputSwitcher.koreanModeID ? source.enabled == true && source.selectCapable == true : source.enabled)
        }, inputMethodID: RemovalObservation.imeID, modeID: InputSwitcher.koreanModeID)
    }
}
