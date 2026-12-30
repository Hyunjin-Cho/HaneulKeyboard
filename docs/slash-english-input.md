# 슬래시 영어 입력

기준일: 2026-12-30(Shift가 붙은 Space도 종료 — #285 · 숫자·한글 바로 뒤의 `/`는 시작하지 않음 — #315). 그 전 기준일: 2026-11-13(아래 2026-11-04·2026-11-12 절 추가 — #229). 처음 기준일: 2026-10-28. 기준 커밋: main `175e1a7439dbcdd0edf6e7b2d587e79e177b0923`에 빌드99 후속 수정을 추가한 후보. [요구사항 #87](https://github.com/Hyunjin-Cho/HaneulKeyboard/issues/87). 사용자가 구현·기본 ON·삭제 후 한글 복귀를 요청했고, OFF 토글을 요구했다. 실제 설치본의 새 동작 검증 전에는 테스트 후보다.

2026-10-28 후속: `/` 시작 때는 커서 위치를 제공하다가 바로 다음 Backspace에서 선택 위치가 `NSNotFound`로 바뀌는 호스트를 보완했다. 기존에는 이 상태를 이미 이동한 커서처럼 취급해 임시 영어가 남았다. 같은 세션의 바로 다음 일반 Backspace이며 다른 조합이 없을 때만 영어 상태를 끝내고 삭제는 앱에 한 번 맡긴다. 정상 좌표가 실제로 다른 위치를 가리키거나 중간 문자·이동·수정키·조합이 있으면 기존 보호를 유지한다. 실제 controller 메서드의 수정 전8실패 → 수정 후849/0·153시나리오, 슬래시797/0. 실행 조건은 위 기준 소스와 `scripts/run_controller_tests.py`·`scripts/run_slash_tests.sh`다. 사용자 발생 앱의 원인을 이 재현만으로 확정하지 않는다.

한글 모드에서 `/help`를 치면 슬래시가 그대로 남고 뒤의 글자는 즉시 영어로 들어간다. 일반 Space가 공백을 한 번 넣은 뒤 다음 키부터 한글을 조합한다. 닫는 괄호 `) ] }`도 한 번만 앱에 전달하고 다음 키부터 한글로 돌아온다. 종료 기호는 추천 범위로 구현했으며 추가 선호 답변이 있으면 반영한다. `.`·`:`·`/`·`_` 등은 URL·경로 입력을 위해 임시 영어를 유지한다. ~~단어 시작 제한은 없다.~~ *(2026-12-30 #315: 숫자·한글 바로 뒤의 `/`는 시작하지 않는다 — 아래 절. 영어·기호·빈칸·줄 맨 앞은 전과 같다.)* 슬래시 앞의 조합에는 기존 자동 변환·앱별 예외·개인 사전 정책을 적용하고 그 뒤의 임시 영어는 사전 판단을 거치지 않는다.

시작 `/`를 삭제하면 다음 키부터 한글로 돌아온다. 앞 조합 확정 후의 UTF-16 위치를 기억하고, 세션 중 해당 위치의 한 글자·선택 범위·조합 유무를 일시 조회한다. 정확히 `/`를 지우는 Backspace/forward Delete/선택 삭제는 키를 앱에 한 번 전달하고 영어 상태를 끝낸다. 다른 글자로 대체된 것이 확인되어도 끝낸다. `/` 뒤 문자만 지울 때는 영어 상태를 유지한다. 수정키로 단어/줄 전체를 지우는 범위를 추측하지 않는다.

2026-10-25: 시작 `/` 바로 다음 키가 일반 Backspace이면 주변 글자 조회를 제공하지 않는 앱에서도 임시 영어를 끝낸다. 위치 조회가 가능하면 커서가 시작 기호 바로 뒤인지 확인한다. 위치 조회 자체가 불가능한 경우는 `/` 직후라는 단일 키 순서만 사용한다. 중간에 문자·커서 이동·단축키가 끼거나 Fn·Cmd·Option·Ctrl 삭제, 선택 범위 불일치, 조합 중인 범위가 있으면 이 보완 규칙을 쓰지 않는다. 실제 삭제는 원래 앱이 한 번만 수행한다.

2026-11-07 (#173): 수정키 삭제·잘라내기·실행 취소로 `/`가 문서 끝에서 사라지면 실제 NSTextView는 그 자리 읽기에 빈 문자열이 아니라 nil을 준다(실측). 같은 세션에서 `/`를 한 번이라도 읽은 호스트가 nil을 주고 커서가 시작 자리 이하이면 기호가 사라진 것으로 보고 현재 키부터 한글로 돌린다. 읽었다는 사실만 기억하고 글자는 저장하지 않는다. 처음부터 못 읽는 호스트는 추측하지 않고 기존 정책을 유지한다. IMK를 거친 실기기 값은 체크리스트로 확인한다. 근거: `SlashEnglishSession.triggerWasRead`, `Tests/SlashEnglishTests.swift`.

2026-11-04 (#87 오너 신고·결정): ① **Return도 종료 키**다 — Return·키패드 Enter(Cmd·Ctrl·Option 없이, Shift 줄바꿈 포함)는 원래 앱에 한 번 전달한 뒤 다음 키부터 한글로 돌아온다. 글자를 돌려주지 않는 터미널에서 `/clear`를 실행한 뒤 다음 입력이 영어로 남던 것을 고쳤다. ② **글자 조회가 안 되는 앱에서도 개수로 삭제를 알아챈다** — `/` 뒤에 앱이 넣은 글자 **수**만 세고(`typedAfterTrigger`), 그 수가 0일 때의 일반 Backspace를 시작 기호 삭제로 본다. 셀 수 없는 편집(이동·붙여넣기·수정키 삭제·Enter·dead key 등)이 끼면 개수를 버리고 개수로는 끝내지 않는다. 커서 위치를 주는 앱이면 개수와 커서가 맞는지도 보고(한 번이라도 어긋나면 그 뒤로 개수를 믿지 않는다), 커서가 늘 시작 자리인 앱(Ghostty형)은 따로 표시한다. 근거: `SlashEnglishSession.typedAfterTrigger/countedDeletionAllowed/process`.

2026-11-12 (#224, 리뷰 input-core-F-4·F-5): ① **커서가 슬래시 낱말을 떠나면 그 키부터 한글** — 글자를 넣는 키에서 읽은 커서가 시작 기호보다 앞이거나, 같은 자리(커서가 맞은 적 있는 앱만)이거나, '기호 뒤 + 센 글자 수'보다 뒤면 그 키부터 한글로 돌린다. 추가 읽기는 없다. 낱말 안에서 좌우로 고치는 것은 영어를 유지하고, 화살표·단축키로 글자 수를 놓친 뒤의 아래쪽 이동은 판단하지 않는다(이동 키 자체로는 끝내지 않는 기존 결정 유지). ② **첫 키에서 시작 자리 다시 잡기** — 확정 직후 옛 커서를 알려 주는 앱에서 시작 자리를 잘못 잡으면 `and/or`가 `and/ㅐㄱ`이 됐다(가짜 호스트 재현). 시작 직후 첫 키에서 시작 자리 글자가 `/`가 아니면 커서 바로 앞 1글자를 한 번 더 읽어 `/` 자리를 다시 잡는다. 실제 앱(Chrome 주소창·Notion·Slack)에서 일어나는지는 실기 확인 항목이다. 근거: `SlashEnglishSession.isAwaitingFirstKey/relocateTrigger/caretLeftSlashWord`, `Tests/SlashEnglishTests.swift`.

2026-12-30 (#285): **Shift가 붙은 Space도 종료 키**다 — `UI/UX 디자인`처럼 대문자로 끝나는 낱말에서 Shift를 떼기 전에 Space를 누르면 영어가 끝나지 않아 다음 한글이 `elwkdls`로 들어갔다. 그 Space는 예전에도 앱에 공백으로 한 번 들어갔고 지금도 같다. 변환 단축키(기본 Shift+Space)를 이 상태에서 넘기던 것은 오너 결정이 아니라 구현 설명이었다(#87 확인). Option·Control·Command가 든 Space는 그대로 앱에 넘기고 영어를 유지한다. 근거: `SlashEnglishSession.process`, `Tests/SlashEnglishTests.swift`, `Tests/InputControllerSessionTests.swift`의 `reviewSlashShiftedSpace`.

2026-12-30 (#315, 오너 결정): **숫자나 한글 바로 뒤의 `/`는 임시 영어를 시작하지 않는다** — `12/30에`가 `12/30dp`로, `남/여`가 `남/du`로 들어갔다. 글에서 `/`를 '또는'·날짜·분수로 쓰는 자리다.

- 바로 앞이 한글(`남/여`·`서울/부산`·`ㅋㅋ/ㅎㅎ`)이거나 숫자(`12/30에`·`1/2컵`)면 `/`만 앱에 넘기고 한글을 이어 친다. 영문자가 섞인 숫자 이름(`a24/a16`·`mp3/mp4`) 뒤는 전처럼 영어다.
- 그대로인 것: 빈칸·줄 맨 앞의 `/help`, 영어 뒤(`UI/UX`·`and/or`·`TCP/IP`), 기호 뒤(`https://`·`(남)/`·`50%/`), Shift로 친 글자 하나 뒤(`A/S`·`O/X`).
- **받아들인 대가:** 한글 바로 뒤에 붙여 친 경로와 약어는 한글로 남는다 — `폴더/src/main`의 `src`, `r/s`. 깨진 한글이 되는 낱말은 평소의 자동 변환이 받는다. 빈칸을 두거나 변환 단축키로 바꾼다.
- **무엇을 보나:** `/`를 칠 때 조합 중인 낱말이 있으면 그 확정 결과를 본다. 조합이 없으면 커서 바로 앞 1글자를 앱에 묻는다(선택 중이면 선택 시작 앞). 읽은 글자는 그 판정에만 쓴다.
- **글자를 못 읽는 앱(Ghostty 등):** 바로 전에 친 키가 숫자이고 1초 안에 이어 친 `/`만 숫자 뒤로 본다. 숫자로 메뉴를 고른 뒤 치는 `/clear`를 영어로 두기 위해서다(고른 숫자는 화면에 들어가지 않는데 입력기는 알 수 없다). 이런 앱에서 한글을 확정한 뒤 쉬었다가 치는 `/`나 지운 직후의 `/`는 예전처럼 영어다.
- 숫자를 친 시각 하나만 다음 키까지 메모리에 둔다. 어떤 숫자인지는 여기에 남기지 않는다.
- 근거: `SlashEnglishSession.followsNumberOrHangul`, `HaneulInputController.handle`의 `.begin` 갈래·`characterBeforeCaret`·`typedTogetherWindow`, `KoreanComposer.isSingleShiftedKey`, `Tests/SlashEnglishTests.swift`, `Tests/InputControllerSessionTests.swift`의 `decisionSlashAfterKorean`.

위 조회는 `handle`에서만 하며 RPC 중 세션이 바뀌면 즉시 중단한다. 활성화 콜백에는 새 조회가 없다. 근거: `SlashEnglishSession.Context/captureTrigger/process/deletesTrigger`, `HaneulInputController.handle`. 새 상태에 보관하는 값은 시작 위치이며 원문 내용은 아니다. *(2026-11-13 보충: 2026-11-04부터 `/` 뒤 글자 **개수**와 커서 상태 표시(늘 같은 자리·한 번 어긋남·한 번 맞음)도 보관한다 — 아래 절. 글자 내용·키 순서는 보관하지 않는다.)*

저장 키·기본값·순수 상태 전이는 `Shared/SlashEnglishSession.swift`의 `defaultsKey/defaultEnabled/process/reset`가 소유한다. 기본 ON이며 `Sources/Settings/SlashEnglishSettingsSection.swift`가 IME defaults 도메인 `com.hyunjincho.inputmethod.haneul`에 ON/OFF를 쓴다. 위치는 입력 기능 → 단축키 변환 → 슬래시 영어 입력. 자동 변환 토글과 앱별 예외 목록은 이 명시적인 영어 상태와 독립적이다.

`IMESources/HaneulInputController.swift::handle`에서 보안 입력 검사 뒤, 기존 Backspace·변환 단축키 앞에 상태 분기를 둔다. 시작은 `commitActiveBoundary("/")`로 앞 조합을 확정하고, 이후에는 키를 소비/재삽입하지 않고 false로 원래 앱에 전달한다. 일반 Space도 앱이 한 번 입력한다. Backspace·지정 변환 키·Tab·Esc·구두점·Option/Ctrl/Cmd 단축키는 원래 앱 동작을 따른다. *(2026-12-30 정정: 여기 함께 적었던 Shift+Space는 이제 공백으로 전달한 뒤 이 상태를 끝낸다.)* *(2026-11-13 정정: Return·키패드 Enter는 2026-11-04부터 원래 앱에 한 번 전달한 뒤 이 상태를 직접 끝낸다 — 아래 2026-11-04 절.)* event 문자가 nil일 때만 기존 물리 키 fallback 원칙에 따라 슬래시/키패드와 Space를 판단한다. 실제 문자가 있으면 항상 문자가 우선이다.

입력 소스 활성/비활성, 클라이언트 객체 교체, 보안 입력, 설정 OFF, **앱의 명시적인 commitComposition 요청**에서는 초기화한다. [Apple의 commitComposition 계약](https://developer.apple.com/documentation/objectivec/nsobject-swift.class/commitcomposition%28_%3A%29)은 입력 세션 종료와 상태 정리를 요구하고 종료 원인을 전달하지 않는다. 따라서 *(2026-11-13: Enter는 이제 입력기가 직접 끝내므로 이 문장은 Tab·Esc에만 해당한다)* **일부 앱이 Enter/Tab/Esc 뒤 세션 종료를 요청하면 임시 영어도 끝날 수 있다.** 마지막 키 이후 commit 한 번을 무시하는 토큰은 다음 마우스·입력칸 이동을 잘못 무시할 수 있어 넣지 않았다. 이 제한과 같은 브라우저 프록시에서의 입력칸 이동은 실제 지원 앱에서 검증해야 한다. 정상적인 Space 종료와 안전 초기화는 구분한다.

입력 내용은 저장하거나 로그로 남기지 않고 클립보드·전역 이벤트 감시·추가 손쉬운 사용 권한을 사용하지 않는다. 활성화 callback에서 클라이언트의 커서/속성을 새로 읽지 않아 기존 Chromium 교착 방지 규칙을 보존한다.

검증(2026-10-25): `bash scripts/run_slash_tests.sh` **781/0**, `python3 scripts/run_controller_tests.py` **825/0・145시나리오**. 실제 컨트롤러 메서드와 가상 IMK 호스트에서 수정 전 새 검사 12건의 실패를 재현한 뒤 수정했다. 조회 불가/위치 미지원, 앞 이모지, 즉시 삭제, 중간 입력 후 삭제, 세 닫는 괄호와 수정키를 검사했다. 근거는 `.tmp/priority-work-2026-10-25/{controller-reproduction,slash-final,controller-final}.log`. 이 검사는 OS IMK 이벤트 라우팅을 대신하지 않는다. 실제 설치·지원 앱 검증 완료 전 #87은 OPEN.


설정/안내 실기 확인: 같은 앱의 설정 창에서 ON/OFF를 바꾸고 바로 안내6페이지로 돌아오면 안내문 상태가 늦게 갱신될 가능성이 있다. `OnboardingView.refresh`의 재조회 계기를 읽어 발견한 낮은 UI 확인 항목이며 실제 두 창 조작으로 재현하지 않았다. 입력기는 매 키마다 설정을 읽으므로 실제 영어 입력 OFF 실패로 확대하지 않는다.
