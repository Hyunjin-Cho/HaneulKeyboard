import Foundation
import OnePercent

/// 앱의 설치·활성화·업데이트 교체·제거가 같은 작업권을 공유한다.
/// 2026-12-30 (#305): 작업권은 OnePercent의 것 하나이고, 여기서는 이름을 붙여 쓴다. 업데이트는 OnePercent가 같은 작업권을 직접 잡는다.
@MainActor
final class ProductOperationGate {
    enum Operation: String {
        case installing, activating, removingInputMethod, removingProduct
        case updating = "OnePercent.update"
    }

    let shared = OperationGate()
    /// 모르는 이름도 작업 중이다. 비어 있다고 하면 두 작업이 겹친다. 이 앱이 붙이지 않은 이름은 OnePercent의 것뿐이다.
    var operation: Operation? { shared.operation.map { Operation(rawValue: $0) ?? .updating } }
    func begin(_ next: Operation) -> UUID? { shared.begin(next.rawValue) }
    func finish(_ id: UUID) { shared.finish(id) }
}

/// Busy를 성공(nil)으로 돌려주지 않는다.
enum ProductOperationError: LocalizedError {
    case busy
    var errorDescription: String? { "설치·업데이트·제거 중인 작업이 있어요. 끝난 뒤 다시 시도해 주세요" }
}
