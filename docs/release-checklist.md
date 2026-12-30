# HaneulKeyboard 릴리스 체크리스트

> **기준일:** 2026-12-30 (#284 배포 관문을 원격 태그 기준으로 고침, #305 업데이트 코드를 OnePercent로 바꾼 데 맞춤, #317 미래 날짜를 막음 · 2026-11-07 #178 관문을 로컬 검증으로 고침 · 2026-11-04 #131 버전 규칙 갱신 · 기존 #85 #72) · 정식 버전은 실제 배포 날짜를 0을 채운 `YYYY.MM.DD`로 쓰고, 핫픽스는 `_hotfix1`·`_hotfix2` 번호를 붙인다. 규칙의 근거는 줄번호 대신 **코드 심볼**로 적었다 — 그 심볼이 바뀌면 이 문서도 같이 고친다.

## 왜 이 문서가 있나

앱은 GitHub의 최신 릴리스 정보를 정해진 규칙으로 읽는다. 잘못된 버전·자산·응답은 오류 또는 설치 불가 상태가 되므로, 게시 전에 아래 규칙과 실제 업데이트 경로를 함께 확인한다.

**현재 후보는 이 문서에 적지 않는다.** 후보의 버전·빌드 번호는 `project.yml`(`MARKETING_VERSION`·`HANEUL_RELEASE_SUFFIX`·`CURRENT_PROJECT_VERSION`), 게시 상태는 `gh release list`, 열린 작업은 `gh issue list`, 최근 변경은 `git log --oneline -20`에서 확인한다. 세션 인계 문서와 남은 작업 기록은 공개되지 않는 곳(비공개 아카이브)에 있다(2026-11-04 #129, 2026-11-07 #178: 공개되지 않는 문서를 가리키던 링크를 걷었다). 당시 검증 근거인 빌드 68 기록도 같은 비공개 아카이브로 옮겼다(2026-11-08 #214).

**과거 상태 기록(당시 기준, 현재 합격 기준 아님):** 2026-10-18에는 빌드89 피드백의 로컬 코드 수정만 승인됐고 커밋·푸시·머지·태그·게시 승인은 없었다. 2026-10-25에는 슬래시·선택 원본3장·업데이트 알림 수정 후보93을 로컬 Developer ID로 빌드해 설치했고 공증·공개 배포는 보류였다. 체크박스는 실행 승인이나 현재 통과 표시가 아니다.

## 1. 반드시 지킬 규칙

새 ZIP은 두 앱이 받는다(2026-12-30 #305). 2026.11.17까지의 앱은 [`scripts/legacy_update_rules.swift`](../scripts/legacy_update_rules.swift)에 얼려 둔 규칙으로, 그 뒤의 앱은 OnePercent로 읽는다. OnePercent에 주는 값은 [`Sources/Update/HaneulUpdate.swift`](../Sources/Update/HaneulUpdate.swift)의 `configuration`, 쓰는 커밋은 `project.yml`에 있다. 옛 앱을 쓰는 사람이 남아 있는 동안은 두 규칙을 모두 지킨다. 아래 근거의 이름은 OnePercent의 것이다.

| 규칙 | 어기면 | 근거 |
|---|---|---|
| **태그 = 공개 버전** (`MARKETING_VERSION` + `HANEUL_RELEASE_SUFFIX`). 기본판 `2026.11.04`, 핫픽스 `2026.11.04_hotfix1`·`_hotfix2`. `v`·`-beta`·맨 `_hotfix` 금지 | 버전을 못 읽음 → 업데이트 없음 | `VersionScheme.calendar()`·`HaneulUpdate.releaseVersion(info:)`, 옛 앱 `CalVer` |
| **에셋 = 빌드 스크립트가 만든 `HaneulKeyboard_<태그>.zip` 그대로** (이름 변경 금지) | 받을 파일을 못 찾음 → 업데이트 없음 | `assetFileName(forTag:)`·`selectAsset` — 정확 일치. 옛 앱 `legacyAssetName(forTag:)` |
| **첫 설치 에셋 = `HaneulKeyboard_<태그>.dmg`**, 같은 버전 ZIP도 함께 게시 | DMG만 있으면 앱 안 업데이트 없음 | `scripts/package_dmg.sh`; `selectAsset` |
| **정식 릴리스**(draft·pre-release 아님)로 올리고 "Latest"로 둔다 | 앱이 보는 `/releases/latest`에 안 나옴 | `latestReleaseURL(repository:)`·`parseRelease(_:)` |
| **버전은 직전 릴리스보다 커야** 한다(같으면 안 됨) | 같은 번호 재게시는 업데이트로 안 잡힘 | `ReleaseDecision.availableUpdate` — 지금 버전 < 새 버전 |
| **빌드 번호(`CURRENT_PROJECT_VERSION`)도 커야** 한다 | 내려받은 뒤 설치 단계에서 거부 | `requireBuildIncrease` — 버전**과** 빌드 번호 둘 다 |
| 에셋은 **GitHub 릴리스에 직접 첨부**(외부 링크 금지) | 허용 호스트 밖이라 거부 | `allowedHosts` |
| ZIP 200 MiB 이하 / 릴리스 JSON 2 MiB 이하 | 수신 도중 중단·부분 ZIP 정리 | `Limits`, 옛 앱 `legacyMaxAssetBytes` |
| Developer ID 서명(Team은 `teamIdentifier`) + 애플 공증 | 설치 단계에서 거부, 기존 앱 유지 | OnePercent의 `BundleChecks`(애플 앵커 + Team, `codesign`, `spctl -a -t exec`) |

### 버전 번호 고르는 법

- **정식은 `연도.월.일`이고 0을 채운다**(2026-11-04 오너 재확인, #131). 11월 4일에 게시하면 `2026.11.04`다. 날짜는 예시이며 첫 정식 출시일은 아직 정하지 않았다. 2026-11-12(#228)부터 정식 경로(`CANDIDATE_ONLY` 없이)의 `build_notarize_install.sh`가 서명·공증 **전에** 0 채운 3칸 실제 날짜(+ `_hotfixN`)인지, 빌드 번호가 직전 공개 릴리스 태그의 `project.yml`보다 큰지 검사하고 아니면 멈춘다(내부 후보 `2026.9` 같은 두 칸 번호는 `CANDIDATE_ONLY=1`로만). 2026-12-30(#284)부터는 직전 공개 릴리스를 로컬 태그가 아니라 원격 태그(`git ls-remote`, 읽기만)에서 찾아 **버전과 빌드 번호가 둘 다** 큰지 본다. 원격을 못 읽거나 그 커밋이 저장소에 없으면 멈춘다(예전엔 경고만 했다). 같은 날(#317, 오너 결정)부터 날짜가 **만드는 날보다 뒤**여도 멈춘다. 미래 날짜로 공개하면 그날이 될 때까지 새로 내는 판이 더 낮은 번호가 되어 업데이트가 가지 않는다. 그래서 정식판은 배포하는 날 만든다. 검사 구간의 시험은 `scripts/test_build_release_gates.py`.
- 과거 `2026.01`~`2026.07`은 순번형 베타 이력이다. 기존 두 칸짜리 내부 설치본과 비교하기 위해 앱은 2~3칸을 모두 읽는다(`VersionScheme.calendar()`). 날짜 유효성을 검사하는 타입은 아니므로 게시자가 실제 날짜를 확인한다.
- **내부 확인용 빌드에 쓴 번호는 정식에 그대로 재사용하지 않는다.** 현재 버전은 `project.yml`, 설치본 버전은 `postinstall_probe.sh`로 읽고 새 번호가 더 큰지 확인한다. 예: `2026.9` → `2026.10.10`은 상승이다.
- **핫픽스는 `_hotfix1`, `_hotfix2` …처럼 번호를 붙인다**(2026-11-04 오너 결정, #131 — 2026-10-10의 `_hotfix` 하나 규칙을 바꿨다). 원래 판 날짜를 그대로 둔다. 예: `2026.11.04`의 첫 핫픽스는 며칠 뒤에 내도 `2026.11.04_hotfix1`이다. 번호는 1~999, 앞자리 0 없이 쓴다. Apple 표준 `CFBundleShortVersionString`은 숫자 날짜로 유지하고, `project.yml`의 `HANEUL_RELEASE_SUFFIX`에 `_hotfixN`을 넣어 서명된 `HaneulReleaseSuffix`에 저장한다. `HaneulUpdate.releaseVersion(info:)`가 화면에 쓰는 공개 버전을 만들고, `VersionScheme.calendar()`가 형식을 검사한다(2026-12-30 #305). 맨 `_hotfix`·`_hotfix0`·`_hotfix01`은 거부한다.
- 업데이트 순서는 기본판 → `_hotfix1` → `_hotfix2` … → 다음 날짜 기본판이다. 번호는 숫자로 비교한다(`_hotfix9` < `_hotfix10`). **이미 올린 같은 버전의 에셋을 바꿔치기하지 않는다.** 빌드 번호만 높여도 업데이트로 보지 않는다. 기본판은 하루 1개까지다(같은 날 두 번째 기본판은 내지 않고 핫픽스 번호로 낸다).
- 옛 앱과 새 앱이 버전을 똑같이 읽는지는 `Tests/LegacyUpdateRulesTests.swift`가, 배포 ZIP을 두 앱이 모두 받아들이는지는 `scripts/test_update_zip_rules.py`가 본다. 둘 다 `scripts/run_updater_tests.sh`가 돌린다(2026-12-30 #305).

## 2. 순서

### ① 준비

- [ ] 릴리스에 넣을 PR이 전부 main에 머지됐다.
- [ ] `git switch main && git pull` 뒤 `git status`가 깨끗하고, `git rev-parse HEAD`가 `git rev-parse origin/main`과 같다. — 빌드 스크립트는 작업 트리를 검사하지 않는다. 여기서 확인하지 않으면 태그가 가리키는 커밋과 실제로 빌드한 코드가 달라질 수 있다.
- [ ] **관문은 로컬 검증이다.** 이 체크리스트는 GitHub CI를 요구하지 않는다(2026-11-07 #178). CI는 2026-10-28에 껐다가 2026-12-30 오너 요청으로 다시 쓴다(#338). PR을 볼 때 돕는 검사이고, 로컬 검증을 대신하지 않는다. 아래 검사를 **현재 커밋(main HEAD)에서** 직접 돌려 전부 통과를 눈으로 확인한다. 하나라도 빠지면 게시하지 않는다.
- [ ] `git switch main && git pull` 뒤 `git status`가 깨끗하고, `git rev-parse HEAD`가 `git rev-parse origin/main`과 같다. — 빌드 스크립트는 정식 배포일 때 앱에 실리는 폴더가 커밋과 같은지만 본다(`app_sources_are_committed`, 2026-12-30 #313. `.gitignore`에 걸려 `git status`에 안 보이는 파일도 찾아 멈춘다). 그 커밋이 `origin/main`인지는 여기서 확인한다. 어긋나면 태그가 가리키는 커밋과 실제로 빌드한 코드가 달라질 수 있다.
- [ ] **직전 릴리스 뒤에 들어온 커밋을 하나씩 안다**(2026-12-30 #313): `git log <직전 태그>..HEAD --oneline`의 줄마다 PR 번호가 있고, 모르는 커밋이 없다.
- [ ] **마지막으로 보안을 점검한 커밋 뒤에 바뀐 파일을 본다**(2026-12-30 #313): `git diff <점검한 커밋>..HEAD --stat`. 키 입력·업데이트·설치와 제거·배포 스크립트가 바뀌었으면 그 부분을 다시 점검한다.
- [ ] **관문은 로컬 검증이다.** GitHub CI는 오너 결정(2026-10-28)으로 꺼 둔 상태이고 이 체크리스트는 CI를 요구하지 않는다(2026-11-07 #178: 'CI가 켜졌고 성공했다'는 항목이 오너 결정과 어긋나 고쳤다). 아래 검사를 **현재 커밋(main HEAD)에서** 직접 돌려 전부 통과를 눈으로 확인한다. 하나라도 빠지면 게시하지 않는다.
- [ ] `python3 scripts/audit_phonetic_dictionary.py` 통과.
- [ ] `bash scripts/run_ime_tests.sh` 출력이 ` 0 failed`로 끝난다. 이 스크립트가 먼저 `scripts/test_bundle_dictionaries.py`(사전 표·번들 설정), `scripts/test_ime_no_network.py`(입력기 소스·바이너리에 네트워크 코드 없음), `scripts/check_doc_links.py`(공개 문서의 깨진 링크)를 함께 돌린다.
- [ ] `bash scripts/run_input_inference_tests.sh` 통과. 외부 영어 문맥과 정확 복합어의 기본 ON·설정 OFF·한글/개인 사전 보호·미등록 오타 보존을 확인한다(#14/#24/#7).
- [ ] `python3 Tests/run_vocabulary_extension_tests.py` 통과. 사전 확장 출처·실제 입력 도달·한국어 보호를 확인하고 `audit_wordlist.sh`에서 제품 기본 복합어 ON과 `--compound off` 비교를 구분해 남긴다(#16/#17/#74/#77).
- [ ] 자체 상단 전환 팝업과 설정이 제거됐고, macOS 커서 옆 Caps Lock 표시는 별도로 실기 확인한다. R15 미해결 상태를 팝업 제거로 완료 처리하지 않는다(#81).
- [ ] `bash scripts/run_slash_tests.sh` 통과. 기본 ON·설정 OFF·일반 Space 복귀·입력칸 이동은 설치본에서도 확인한다(#87).
- [ ] **`bash scripts/run_updater_tests.sh`는 매번 필수다.** Release·Debug 두 번 다 `0 failed`여야 한다. 이 검사가 관문 목록에서 빠진 채 2026-11-06부터 조용히 깨져 있던 사고가 있었다(컴파일에 필요한 소스가 목록에서 빠져 있었다 — 2026-11-07 #172에서 고쳤다). 소스 파일을 새로 만들거나 옮긴 날에는 이 스크립트의 소스 목록도 같이 고친다.
- [ ] **`bash scripts/run_onboarding_tests.sh`도 매번 필수다.** 안내 입력 연습(`Tests/OnboardingPracticeTests.swift`), 메인 앱 화면 판단·설정 키·두루마리 자원(`Tests/AppUITests.swift`), 개인 사전 파일 내보내기·가져오기(`Tests/PersonalDictionaryFileTests.swift`, 2026-12-30 #291), 번들 자원이 코드나 JSON에서 참조되는지(`scripts/verify_bundle_resources.py`)를 함께 본다.
- [ ] `python3 scripts/run_controller_tests.py` 통과(입력 컨트롤러 시나리오).
- [ ] `bash scripts/audit_wordlist.sh --smoke` 통과(검역 스모크). 사전을 고쳤다면 `python3 scripts/build_english_table.py --check`도 통과해야 한다.
- [ ] **무서명 빌드**가 두 타깃 모두 통과한다: `xcodegen generate` 뒤 `xcodebuild -project HaneulKeyboard.xcodeproj -scheme HaneulKeyboard -configuration Release -derivedDataPath .tmp/dd CODE_SIGNING_ALLOWED=NO build`(Debug도 같은 명령으로 돌린다. 산출물은 `.gitignore`된 `.tmp/` 아래에 둔다). 빌드 산출물이 LaunchServices에 남으면 입력기 자기 정리와 설치본 확인을 꼬이게 할 수 있으니 끝나면 `lsregister -u <앱 경로>`로 앱과 내장 입력기의 등록을 지운다. 2026-11-07 이 명령 꼴로 Release·Debug 빌드와 번들 검증이 통과하는 것을 확인했다. 서명·공증은 아래 ③에서 따로 한다.
- [ ] `python3 scripts/test_postinstall_probe.py` 통과 — 실제 TIS 집계 블록의 enabled/disabled/없음/중복을 확인한다(2026-10-11 리뷰 F-2). 이 검사는 실제 설치 상태의 통과를 뜻하지 않는다.
- [ ] `python3 scripts/test_install_destination.py` 통과 — 설치 대상 검증(다른 제품 ID·신뢰할 수 없는 서명·심볼릭 링크 거부).
- [ ] `python3 scripts/test_uninstall.py` 통과 — Swift 공통 코드를 사용하는 CLI 진입점의 실패 전파를 확인한다. 실제 제품 순서의 실패/취소/재생성 시 데이터 보존, 실제 임시 파일·설정 검사는 `run_updater_tests.sh`에서 Debug/Release 모두 통과해야 한다(2026-10-11 승인 B안).
- [ ] README·설정·수동 검사 항목이 현재 코드와 맞는다. 설정의 자동 변환/단축키 변환 분류, 기본 ON/OFF, 7단계 안내, 철자 오류 보존을 확인한다. 로컬 검사와 최신 설치본 실기를 구분해 기록한다.

### ② 버전 올리기

- [ ] `project.yml`의 `MARKETING_VERSION`(날짜), `HANEUL_RELEASE_SUFFIX`(기본 빈 문자열 / 핫픽스 `_hotfix1`·`_hotfix2` …), `CURRENT_PROJECT_VERSION`(+1)을 확인한다. 공개 태그·ZIP 이름에는 접미어를 포함한다.
- [ ] **커밋·푸시·머지·태그는 먼저 사용자 승인을 받는다.** 이전 테스트 후보의 버전을 미래 날짜로 미리 바꾸지 않는다.

### ③ 빌드·서명·공증

- [ ] Apple로 앱을 전송하는 공증과 실제 설치는 사용자가 보류를 해제한 뒤 수행한다. 로컬 검토 ZIP에는 `NOT-NOTARIZED`를 표시하고 설치용 DMG와 구분한다.

- [ ] `python3 -m venv .tools/dmg` 후 `.tools/dmg/bin/python -m pip install --require-hashes -r scripts/requirements-dmg.txt`로 포장 도구 준비(2026-11-07 #176: 전이 의존성까지 버전과 해시를 고정했다 — 해시가 하나라도 안 맞으면 설치가 실패해야 정상이다). `PACKAGE_ONLY=1 bash scripts/build_notarize_install.sh HaneulKeyboard`로 첫 설치용 `HaneulKeyboard_<공개 버전>.dmg`와 업데이트용 `.zip`·각 `.sha256`을 만든다. 앱/DMG는 따로 서명·공증·staple·Gatekeeper, DMG는 원본 앱/배경/위치 대조, ZIP는 추출본 고지/서명 검사를 거친다. ZIP은 2026.11.17까지의 앱이 쓰는 얼린 규칙과 OnePercent의 `onepercent-check`로도 검사하고, 어느 한쪽이라도 거부하면 멈춘다(2026-12-30 #305). OnePercent 소스는 처음 한 번 GitHub에서 받으므로 인터넷이 필요하다. 설치는 하지 않는다. `ZIP_ONLY=1`은 호환 이름이다.
- [ ] **기존 같은 공개 이름 파일은 덮어쓰지 않는다.** 공증된 설치 테스트 후보는 `CANDIDATE_ONLY=1 bash scripts/build_notarize_install.sh HaneulKeyboard`로 `.build/candidates/<버전>-b<빌드>/`에 DMG·ZIP·체크섬을 만든다. 별도 DerivedData를 쓰고 설치는 건너뛴다. 정식 게시용은 `PACKAGE_ONLY=1`로 루트에 만든다. 무서명 화면 검사만 필요할 때는 `.tmp/`의 별도 preview 이름을 사용한다.
- [ ] 빌드 스크립트가 끝낸 번들을 `python3 scripts/verify_license_resources.py <앱 경로>`로 확인한다(스크립트가 자동으로도 돌린다). LICENSE·NOTICE·ACKNOWLEDGEMENTS.md·옛 MIT 고지가 현재 원문과 같고, 입력기에 사전 5개(`english_bundled.txt`·`english_common.txt`·`english_supplement.txt`·`korean_words.txt`·`phonetic_dictionary.json`)가 원본과 같은 바이트로 들어 있으며, 입력기 바이너리가 네트워크 심볼을 가져다 쓰지 않아야 통과한다. 2026-12-30(#284)부터는 그 밖의 자료 파일(끊긴 추출의 `.tmp`·web2 사본 등)이 입력기에 하나라도 더 실려 있으면 실패한다.
- 타겟은 항상 `HaneulKeyboard`(메인 앱)다. IME 단독 zip은 배포물이 아니다(스크립트가 막는다).

### ④ 설치·실기기 확인

- [ ] 기존 설치본을 앱의 **설정 → 앱 관리 → 하늘키보드 전체 제거…** 로 지운다.
- [ ] DMG를 더블클릭해 설치 화면에서 메인 앱을 Applications로 드래그한다. 복사 후 응용 프로그램 폴더의 앱을 실행하고 DMG를 꺼낸다. 사용자 소유 앱은 사용자가 선택한 업데이트를 암호 없이 설치하고 root 소유면 관리자 암호 창이 뜬다(OnePercent의 `ReplaceStrategy`). `ls -ld /Applications/HaneulKeyboard.app`으로 소유자를 확인한다.
- [ ] 앱 실행 → **설정 → 설치·업데이트 → 입력기 설치** → 시스템 설정에서 입력 소스 추가.
- [ ] `bash scripts/postinstall_probe.sh` 전 항목 ✓, 마지막 집계 ✗ 0, 종료코드 0. 입력 소스 disabled/없음/중복이면 실패로 집계한다.
- [ ] B안의 설치 → 입력기만 제거 → 재설치 → 전체 제거 → 재설치, 실패 시 재시도·Finder 자동 정리·업데이트 중복 방지 실기 기록을 남긴다. 이 검증 전에는 #90/#86을 닫지 않는다.
- [ ] [`docs/manual-test-checklist.md`](./manual-test-checklist.md)의 활성 절에서 이번 릴리스에 걸린 검사를 확인한다. 맨 아래 과거 후보별 기록의 빌드·디자인을 현재 합격 기준으로 사용하지 않는다.

### ⑤ 릴리스 노트

- [ ] 직전 릴리스 이후 머지된 PR·닫힌 티켓으로 초안을 쓴다(`git log <직전 태그>..HEAD --oneline` — 2026-12-30 #313: 스쿼시로 합쳐서 `--merges`를 붙이면 늘 0줄이다). 형식은 직전 릴리스 본문을 따른다: 요약 한 줄 → 지원 OS → 기능별 절 → 설치 → 개인정보 한 줄.
- 로컬 준비 초안: upcoming-release-draft-2026-10-14.md(비공개 아카이브 `untracked-docs/2026-11-04/`로 옮김, 2026-11-04 #129). 미커밋 후보를 근거로 작성했으므로 실제 설치 검증·머지·공개 날짜 확정 뒤 최종 릴리스와 다시 대조한다.
- [ ] 개인정보 문구는 [`PRIVACY.md`](../PRIVACY.md) 2·9번과 맞춘다. 2026.07 노트의 "네트워크 전송·저장 없음"은 이제 틀린 문장이다 — 업데이트 확인이 GitHub에 접속한다(보내는 데이터는 없고, 끌 수 있다).

### ⑥ 게시 — 🔴 오너가 직접

```bash
RELEASE_VERSION=2026.11.04   # 예시: 실제 배포 날짜(0 채움)이자 MARKETING_VERSION과 같은 값. 핫픽스면 2026.11.04_hotfix1
gh release create "$RELEASE_VERSION" "HaneulKeyboard_$RELEASE_VERSION.dmg" "HaneulKeyboard_$RELEASE_VERSION.dmg.sha256" \
  "HaneulKeyboard_$RELEASE_VERSION.zip" "HaneulKeyboard_$RELEASE_VERSION.zip.sha256" \
  --target "$(git rev-parse HEAD)" --title "$RELEASE_VERSION" --notes-file <노트 파일> --latest
```

- `--target`에는 **빌드한 커밋**을 준다(①에서 확인한 HEAD). `--target main`은 그사이 main이 움직이면 다른 커밋에 태그를 단다.
- `--draft`·`--prerelease`를 붙이지 않는다.
- 태그는 `gh release create`가 만드는 **이 릴리스 태그 하나만** 올라간다. `git push --tags`·`--follow-tags`처럼 태그를 한꺼번에 올리는 명령은 쓰지 않는다 — 로컬 `backup/*` 태그 일부에 공개하지 않기로 한 시스템 낱말 파일(web2) 사본이 들어 있다(2026-11-12 리뷰 build-release-docs-F-11, #228). 태그를 따로 올려야 하면 `git push origin <태그 이름>`으로 하나씩.

### ⑦ 게시 직후 확인

- [ ] 앱이 보는 그대로 확인한다:

  ```bash
  curl -s https://api.github.com/repos/Hyunjin-Cho/HaneulKeyboard/releases/latest \
    | python3 -c 'import sys,json; r=json.load(sys.stdin); print(r["tag_name"], [a["name"] for a in r["assets"]])'
  ```

  태그가 새 버전이고 `HaneulKeyboard_<태그>.dmg`·`.zip`·각 체크섬이 정확히 있어야 한다. 같은 버전(기본판·같은 번호 핫픽스)이 이미 있으면 재게시하지 않는다.
- [ ] **새 버전 알림·사용자 선택 설치 실전 확인 (2026-10-24)** — 직전 버전(업데이터가 들어 있는 빌드)을 설치한 Mac에서 설정 → 설치·업데이트 → `지금 확인` → 새 버전이 뜨는지 → `새 버전 설치` → 재실행 뒤 앱 버전이 바뀌고 IME도 새 빌드로 갱신됐는지(`bash scripts/postinstall_probe.sh` 1번).
- [ ] **앱과 같은 코드로 최신 릴리스를 받아 본다**(2026-12-30 #305). 올리고 1분쯤 뒤에 돌린다. 값은 `HaneulUpdate.configuration`과 같다:

  ```bash
  out="$PWD/.tmp/onepercent"; bash scripts/onepercent_module.sh "$out"
  xcrun swiftc -swift-version 6 -target "$(uname -m)-apple-macos14.0" -I "$out" -L "$out" -lOnePercent \
    "$out/source/Sources/onepercent-check/main.swift" -o "$out/onepercent-check"
  "$out/onepercent-check" --published --repository Hyunjin-Cho/HaneulKeyboard --team 6RH6FXY82P \
    --bundle-id com.hyunjincho.haneulkeyboard --app-name HaneulKeyboard --scheme calendar --suffix-key HaneulReleaseSuffix \
    --max-asset-mb 200 --max-metadata-kb 2048 --max-entries 2000 --max-unpacked-mb 512 --unpack-seconds 120
  ```

- [ ] 이상하면 **릴리스를 지우지 말고** 원인부터 본다. 지우고 다시 올리면 이미 받은 사람과 번호가 꼬인다.

### ⑧ 홍보 — 🔴 오너

- 2026.07 이하 사용자는 업데이터가 없는 버전이라 **이번 한 번은 직접 받아야** 한다. 그들에게 닿는 통로는 홍보뿐이다.

## 하지 말 것

- 태그에 `v` 붙이기 · zip 이름 바꾸기 · pre-release/draft로 올리기
- 게시된 정식 버전의 에셋 바꿔치기 — 새 버전 정책을 충족하는 번호로 게시
- 내부 빌드에 쓴 버전 번호로 릴리스하기
- 빌드한 커밋과 다른 커밋에 태그 달기
