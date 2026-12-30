import Foundation

/// 되돌리기(영타↔한글 토글) 키의 **후보 목록과 매칭**만 모은 순수 타입. (#54, 2026-09-21)
///
/// 종전엔 `HaneulInputController.handle`이 Shift+Space(keyCode 49 + `.shift`)를 하드코딩했다.
/// 설정에서 고를 수 있게 하되 **자유 입력이 아니라 고정 후보**만 둔다 — 임의 조합을 받으면
/// 자모 키나 시스템 단축키와 겹치는 조합을 사용자가 만들 수 있고, 그건 IME가 키를 삼키는
/// 사고로 이어진다. Ctrl+Space는 macOS 기본 "이전 입력 소스 선택" 단축키라 후보에서 뺐다.
///
/// AppKit 비의존: `NSEvent.ModifierFlags`의 rawValue(UInt)를 그대로 받는다. 이 파일은
/// IME·설정 앱 **양쪽 타겟**에 들어가고(저장 키·후보의 단일 진실) `scripts/run_ime_tests.sh`가
/// Foundation만으로 컴파일해 검증한다 — `OrphanDecision`·`InstallDecisions`와 같은 분리 패턴.
enum RevertKey: String, CaseIterable {
    case shiftSpace
    case optionSpace
    case controlShiftSpace
    case optionShiftSpace

    /// 기본값. 저장값이 없거나 알 수 없는 문자열이면 여기로 돌아온다.
    static let `default`: RevertKey = .shiftSpace

    /// IME defaults 도메인(`com.hyunjincho.inputmethod.haneul`)의 키. 값은 `rawValue` 문자열.
    /// 설정 앱은 `UserDefaults(suiteName:)`으로 쓰고, IME는 `UserDefaults.standard`로 읽는다
    /// (`haneul.autoEnglishEnabled`와 같은 경로). "전체 제거"의 `haneul.*` 일괄 삭제에 포함된다.
    static let defaultsKey = "haneul.revertKey"

    /// Space의 가상 키코드(kVK_Space). 되돌리기 후보는 전부 Space 조합이다.
    static let spaceKeyCode: UInt16 = 49

    /// 2026-11-10 오너(#216, 6차): `미리 친 단어 한/영 바꾸기` 토글을 없앴다 — 변환 단축키가 하는 일의 하나라 따로 끌 이유가 없다.
    /// 이제 늘 켜져 있다. 옛 버전이 남긴 `haneul.manualToggleAllWords` 값은 더 읽지 않는다(전체 제거의 `haneul.*` 일괄 삭제가 지운다).
    /// 2026-09-21 (#15)에 기본 켜짐 토글로 만들었었다.

    /// #84 · 2026-10-09: 같은 단축키에서 등록된 한글 발음의 영문 표기를 우선한다.
    /// 기존 자판 토글과 독립적으로 끌 수 있다. 일반 Space 자동 변환과는 무관하다.
    static let phoneticKey = "haneul.phoneticConversionEnabled"
    static let phoneticDefault = true

    /// `NSEvent.ModifierFlags`와 비트가 같은 자체 OptionSet — AppKit 없이 비교하기 위한 것.
    /// 값은 macOS SDK `NSEvent.h`의 정의 그대로(2026-09-21 Xcode 27 SDK에서 실측 확인),
    /// 테스트가 이 상수를 SDK 값과 대조한다.
    struct Modifiers: OptionSet, Equatable {
        let rawValue: UInt

        static let capsLock = Modifiers(rawValue: 1 << 16)
        static let shift = Modifiers(rawValue: 1 << 17)
        static let control = Modifiers(rawValue: 1 << 18)
        static let option = Modifiers(rawValue: 1 << 19)
        static let command = Modifiers(rawValue: 1 << 20)
        static let numericPad = Modifiers(rawValue: 1 << 21)
        static let help = Modifiers(rawValue: 1 << 22)
        static let function = Modifiers(rawValue: 1 << 23)
        /// `NSEvent.ModifierFlags.deviceIndependentFlagsMask` — 하위 16비트는 장치별 비트라 버린다.
        static let deviceIndependentMask = Modifiers(rawValue: 0xFFFF_0000)

        /// 비교에서 빼는 플래그. 한글 모드는 CapsLock 전환 방식이라 keyDown의 modifierFlags에
        /// `.capsLock`이 상시 포함될 수 있다 — 엄격 비교하면 한글 모드에서만 되돌리기가 안 먹는다
        /// (영어 모드에선 되니 더 헷갈린다). `.function`도 같은 이유로 뺀다. 종전 컨트롤러의
        /// `mods.subtracting([.capsLock, .function]) == .shift` 규칙을 그대로 옮겼다.
        static let ignoredForMatching: Modifiers = [.capsLock, .function]
    }

    /// 이 후보가 요구하는 수정자 조합 — **정확 일치**여야 한다(Command가 더 붙으면 아님).
    var requiredModifiers: Modifiers {
        switch self {
        case .shiftSpace: return [.shift]
        case .optionSpace: return [.option]
        case .controlShiftSpace: return [.control, .shift]
        case .optionShiftSpace: return [.option, .shift]
        }
    }

    /// 설정 화면·문서에 보이는 이름.
    var displayName: String {
        switch self {
        case .shiftSpace: return "Shift + Space"
        case .optionSpace: return "Option + Space"
        case .controlShiftSpace: return "Control + Shift + Space"
        case .optionShiftSpace: return "Option + Shift + Space"
        }
    }

    /// 저장된 rawValue → 후보. nil·빈 문자열·모르는 값(옛 버전이 남긴 값 포함)은 기본값으로.
    static func resolve(rawValue: String?) -> RevertKey {
        guard let rawValue, let key = RevertKey(rawValue: rawValue) else { return .default }
        return key
    }

    /// 이 keyDown이 되돌리기 키인가.
    /// - keyCode: `NSEvent.keyCode`. Space(49)가 아니면 무조건 false.
    /// - modifierFlagsRaw: `NSEvent.modifierFlags.rawValue`. 컨트롤러가 이미 deviceIndependent로
    ///   걸러 넘기지만, 안 걸러진 값이 와도 같게 동작하도록 여기서 다시 거른다.
    func matches(keyCode: UInt16, modifierFlagsRaw: UInt) -> Bool {
        guard keyCode == Self.spaceKeyCode else { return false }
        let mods = Modifiers(rawValue: modifierFlagsRaw)
            .intersection(.deviceIndependentMask)
            .subtracting(.ignoredForMatching)
        return mods == requiredModifiers
    }

    /// 2026-11-12 (#224, 리뷰 input-core-F-1, 오너 결정 가): Shift 겹쳐 누름으로 보는 간격(초, NSEvent.timestamp 차이).
    /// `세계`(ㅖ)·`밖`(ㄲ)·`안녕?`처럼 Shift로 끝나는 글자 뒤 Shift를 떼기 전에 누른 Space가 단축키로 읽혀 낱말이 영어로 바뀌고
    /// 스페이스가 사라졌다. 입력기는 keyDown만 받는다(flagsChanged를 구독하면 쌍자음이 깨진다) — Shift를 뗐다 다시 눌렀는지는
    /// 알 수 없어 직전 키와 시간 간격으로 판단한다. 좌·우 Shift는 구분하지 않는다(어느 쪽이든 겹침이 같다).
    static let shiftRolloverWindow: TimeInterval = 0.35

    /// 2026-11-12 (#224): 이 keyDown이 Shift가 붙은 **글자 키**인가 — 글자 하나를 내는 키(Space·Return·Tab·제어 문자·기능 키 제외),
    /// Command·Control 단축키가 아닌 것. 키 내용은 판정에만 쓰고 남기지 않는다.
    static func isShiftedCharacterKey(keyCode: UInt16, modifierFlagsRaw: UInt, characters: String?) -> Bool {
        let mods = Modifiers(rawValue: modifierFlagsRaw).intersection(.deviceIndependentMask)
        guard mods.contains(.shift), mods.isDisjoint(with: [.command, .control]),
              keyCode != spaceKeyCode, keyCode != 36, keyCode != 76,   // Space·Return·키패드 Enter
              let scalars = characters?.unicodeScalars, scalars.count == 1, let scalar = scalars.first else { return false }
        return scalar.value > 0x20 && scalar.value != 0x7F && !(0xF700...0xF8FF).contains(scalar.value)
    }

    /// 2026-11-12 (#224): 이번 단축키 입력이 Shift 겹쳐 누름(직전 Shift 글자 키의 Shift를 떼기 전에 누른 Space)으로 보이는가.
    /// Shift **하나만** 쓰는 단축키(Shift+Space)에만 해당한다. Option·Control을 함께 누르는 단축키는 일부러 누른 것이라 해당 없고,
    /// Option+Space를 고른 경우 Shift+Space는 애초에 단축키가 아니다(일반 스페이스).
    /// 시각을 모르면(직전이 Shift 글자가 아님) 거짓. 시계가 거꾸로 가면 판단하지 않는다(거짓).
    func isShiftRollover(previousShiftedCharacterAt previous: TimeInterval?, now: TimeInterval) -> Bool {
        requiredModifiers == [.shift] && Self.isWithinShiftRollover(since: previous, now: now)
    }

    /// 2026-12-30 (#285): 직전 Shift 글자 키와 이번 키가 한 번 누른 Shift로 이어진 것으로 볼 간격인가. 단축키 종류와 무관하다
    /// — 괄호·따옴표 뒤 첫 자모의 Shift(`HaneulInputController.handle`)와 단축키 바로 다음 Shift 글자도 이 창으로 판단한다.
    /// 시각을 모르거나 시계가 거꾸로 가면 거짓.
    static func isWithinShiftRollover(since previous: TimeInterval?, now: TimeInterval) -> Bool {
        guard let previous else { return false }
        let elapsed = now - previous
        return elapsed >= 0 && elapsed < shiftRolloverWindow
    }

    /// 2026-12-30 (#285): Shift+Space 바로 뒤 이 글자가 이어지면 그 Shift는 이 글자를 치려고 먼저 누른 것일 수 있다 —
    /// 낱말을 새로 시작하는 글자(ㅃ·ㅖ·A)와 띄어 쓴 뒤에 오는 기호다. `?`·`!`·`)`·`:`·`%`처럼 앞 낱말에 붙여 쓰는 기호는
    /// 일부러 바꾼 뒤 이어 친 것이라 넣지 않는다(`apple?`).
    static func startsNextWord(_ character: Character) -> Bool {
        character.isLetter || "(\"{<@#$&".contains(character)
    }

    /// 2026-09-21 (#15): defaults를 읽기 전에 거는 **값싼 사전 필터**.
    ///
    /// 종전엔 "Space 키코드 + 되돌릴 변환이 있을 때"만 defaults를 읽었는데, 모든 단어 토글이
    /// 생기면서 `lastConversion`이 없을 때도 되돌리기 키를 판정해야 한다. 그대로 두면 **맨
    /// 스페이스를 칠 때마다** defaults를 읽게 된다. 후보 4종이 전부 수정자를 하나 이상 요구하므로
    /// (Ctrl+Space는 macOS 예약이라 후보에 없다) "Space + 수정자 있음"으로 먼저 거르면 평범한
    /// 스페이스는 예전처럼 defaults를 건드리지 않는다. 통과해도 실제 판정은 `matches`가 한다.
    static func couldMatch(keyCode: UInt16, modifierFlagsRaw: UInt) -> Bool {
        guard keyCode == spaceKeyCode else { return false }
        let mods = Modifiers(rawValue: modifierFlagsRaw)
            .intersection(.deviceIndependentMask)
            .subtracting(.ignoredForMatching)
        return !mods.isEmpty
    }
}
