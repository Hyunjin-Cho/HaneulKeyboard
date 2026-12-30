import Foundation

/// 설치본의 서명을 확인하고 파일을 바꾸는 일을 메인 스레드도 Swift 동시성 스레드도 아닌 곳에서 한 번에 하나씩 한다.
///
/// 2026-12-30 (#335): 서명 검사(`SecStaticCodeCheckValidity`)는 안에서 일을 나눠 맡기고, 다 끝날 때까지 부른 스레드를 붙잡는다.
/// Swift 동시성 스레드는 코어 수만큼뿐이라 그만큼 겹치면 맡긴 일이 돌 자리가 없고, 모두 영원히 기다린다(6코어에서 6개, 10코어에서 10개 — macOS 27 실측).
/// 예전엔 `Task.detached`로 했다. 입력 소스가 바뀔 때마다 설치 상태를 다시 읽는 바람에 전체 제거가 끝나지 않고 앱도 종료되지 않는 일이 있었다.
enum InstallWork {
    private static let queue = DispatchQueue(label: "com.hyunjincho.haneulkeyboard.install-work", qos: .userInitiated)

    static func run<Value: Sendable>(_ work: @escaping @Sendable () -> Value) async -> Value {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: work()) }
        }
    }

    static func run<Value: Sendable>(_ work: @escaping @Sendable () throws -> Value) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result { try work() }) }
        }
    }
}

/// 같은 일을 여러 번 부탁받아도 도는 것 하나와, 그동안 온 부탁을 모은 한 번만 한다.
/// 2026-12-30 (#335): 입력 소스가 바뀌는 알림은 한꺼번에 여러 번 온다. 예전엔 올 때마다 설치 상태 읽기를 새로 시작했다.
@MainActor final class LatestWork {
    private var running = false
    private var wanted = false

    func request(_ work: @escaping @MainActor () async -> Void) {
        wanted = true
        guard !running else { return }
        running = true
        Task {
            while wanted {
                wanted = false
                await work()
            }
            running = false
        }
    }
}
