import Foundation
import OnePercent

/// 「설치·업데이트」의 상태 줄과 메뉴바 메뉴의 새 버전 줄이 함께 쓰는 판단.
/// 2026-12-30 (#305): 상태와 문장은 OnePercent가 정하고, 여기서는 하늘키보드 화면의 규칙만 더한다.
struct UpdateScreen: Equatable {
    enum Line: Equatable { case none, checking, newVersion, downloading, verifying, installing, reopenNeeded, failed }

    var line: Line
    var text = ""
    /// `새 버전 설치` 버튼. 다시 켠 뒤처럼 받을 파일을 모르면 누를 때 OnePercent가 먼저 다시 묻는다.
    var showsInstallButton = false
    /// 실패한 뒤 설치 버튼 옆의 `직접 내려받기` 링크(릴리스 페이지 — DMG가 있다).
    /// 2026-12-30 (#324): 받은 파일을 믿을 수 없어서 멈췄으면 보이지 않는다. 방금 거부한 릴리스로 다시 보내는 링크가 된다.
    var showsDownloadLink = false
    /// `취소` 버튼. 내려받고 확인하는 동안만이고, 바꾸기 시작하면 멈출 수 없다.
    var showsCancelButton = false
    /// 메뉴바 메뉴의 `새 버전 … — 설치·업데이트…` 줄.
    var showsMenuNotice = false

    /// 확인·설치를 새로 시작할 수 없다. 다시 열기를 기다리는 동안(#287, 리뷰 7)도 막는다. 떠 있는 옛 앱이 할 일은 끝나는 것뿐이다.
    var isBusy: Bool {
        switch line {
        case .checking, .downloading, .verifying, .installing, .reopenNeeded: true
        case .none, .newVersion, .failed: false
        }
    }

    /// - reopenNeeded: 새 버전은 깔렸는데 이 앱(옛 버전)이 떠 있다. 새 앱을 열지 못했거나, 이 앱이 꺼지지 않았거나, 다른 사본이 먼저 바꿔 놓았다.
    static func resolve(_ state: UpdateStatusPresentation, reopenNeeded: Bool) -> Self {
        // 2026-12-30 (#287, 리뷰 7): 떠 있는 동안에는 앱을 다시 열어도 macOS가 이 앱을 앞으로 가져올 뿐이라, 먼저 종료해야 한다.
        // OnePercent의 문장은 그 말을 하지 않아 이 자리만 하늘키보드의 문장을 쓴다. 이미 깔린 버전을 또 권하지 않는다.
        // 디스크에 놓인 것보다 더 새 버전을 받는 중이면(다른 사본이 먼저 바꿔 놓은 뒤) 그 진행을 보인다. 끝나면 새 앱이 열린다.
        let isInstalling = switch state.line {
        case .downloading, .verifying, .installing: true
        case .none, .checking, .newVersion: false
        }
        if reopenNeeded, !isInstalling {
            return Self(line: .reopenNeeded, text: "새 버전을 설치했지만 다시 열지 못했어요.\n메뉴바 앱을 종료한 뒤 하늘키보드를 다시 열어 주세요.")
        }
        // 2026-12-30 (#287, 리뷰 5): 실패해도 받을 새 버전이 있으면 설치 버튼과 메뉴 줄을 둔다.
        // 사용자가 스스로 취소한 것은 실패로 보이지 않는다.
        if let error = state.errorText, state.error != .cancelled {
            return Self(line: .failed, text: error, showsInstallButton: state.showsInstallButton,
                        showsDownloadLink: state.showsInstallButton && !distrustsFile(state.error), showsMenuNotice: state.showsMenuNotice)
        }
        let line: Line = switch state.line {
        case .none: .none
        case .checking: .checking
        case .newVersion: .newVersion
        case .downloading: .downloading
        case .verifying: .verifying
        case .installing: .installing
        }
        return Self(line: line, text: state.text ?? "", showsInstallButton: state.showsInstallButton,
                    showsCancelButton: state.showsCancelButton, showsMenuNotice: state.showsMenuNotice)
    }

    /// 받은 파일 자체가 이상해서 멈춘 오류인가. 네트워크·앱 위치·교체 실패는 파일 탓이 아니다.
    private static func distrustsFile(_ error: OnePercentError?) -> Bool {
        switch error {
        case .digestMismatch, .extractFailed, .archiveRejected, .verificationFailed: true
        default: false
        }
    }
}

extension OnePercentUpdater {
    var screen: UpdateScreen { .resolve(presentation, reopenNeeded: installedThisRun != nil) }
}
