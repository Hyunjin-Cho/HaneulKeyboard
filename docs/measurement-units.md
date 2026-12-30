# 단위 표기 지원 — 2026.9(55)

기준일: **2026-10-08** (2026-11-01 단독 `ml` 갱신 · 2026-11-07 단독 목록 갱신 #174 #178 · 2026-11-10 숫자 뒤 단위+조사·소문자 바이트 단위 #222 · 2026-11-13 단독 `rad` 제외·`kb`·`pb`·`nm`·`ok` 정정·지원 목록 재생성 #225 · 2026-12-30 선택으로 쓰인 숫자 뒤의 짧은 대답 #285 · 숫자에 붙는 말 확대 #294 · 숫자 뒤의 `fm` #315) · 티켓 [#82](https://github.com/Hyunjin-Cho/HaneulKeyboard/issues/82) · [#106](https://github.com/Hyunjin-Cho/HaneulKeyboard/issues/106) · **테스트 후보, 설치본 실기 확인 대기**.

## 사용 방법

한글 모드에서 `oz`, `km`, `kg` 등을 친 뒤 Space를 누른다. 반복 자모와 겹치는 `mm`(ㅡㅡ)은 `35mm` 또는 `35 mm`처럼 숫자와 함께 입력한다. `ml`은 2026-11-01(#106)부터 단독으로 쳐도 `ml`이 되고, `100ml`·`100 ml`도 종전대로 변환된다. `1.25ml`, `1.25 kg`도 지원한다. 영어로 전환할 때 대소문자·숫자·공백은 입력한 그대로 보존한다.

단위 기호를 환산하거나 철자를 교정하는 기능은 아니다. `mW`와 `MW`를 서로 바꾸지 않고, `um`을 `µm`으로 고치지 않는다.

## 검역 결과

최초 빌드 53의 **174개 표기**를 실제 제품 조합기에 통과시켰다. 아래 전후 표는 2026-10-07의 동일 표본 결과를 보존한 것이며, 기존 사전에서 이미 변환되는 항목도 포함한다.

| 입력 조건 | 변경 전 | 변경 후 |
|---|---:|---:|
| 단독 + 활성 경계 | 37 | 129 |
| `100` + 단위 | 37 | 169 |
| `100 ` + 단위 | 37 | 169 |
| `1.25` + 단위 | 37 | 169 |

조건: macOS 로컬 사전 + 번들 사전, 개인 사전 없음, 자동 변환 ON, 실제 키 대소문자 보존. 변경 전 코어는 `cdd26cdf87cea727c1604cc01dcae502191eecc1`의 KoreanComposer/EnglishDetector/PersonalDictionary, 변경 후는 2026-10-07 빌드 53의 로컬 변경이다. 전후에 동일한 174개 목록과 사전을 사용했다. 이 수치를 모든 국제 단위/모든 접두사 조합에 대한 완전 지원으로 해석하지 않는다.

근거: [변경 전 CSV](../dictionary/records/2026-10-07-unit-before.csv), [변경 후 CSV](../dictionary/records/2026-10-07-unit-audit.csv). 각 행에 한글 조합 결과, 한국어 사전 충돌 여부, 네 입력 조건의 실제 출력이 있다.

### 2026-10-08: 메가픽셀 약어 추가

빌드 54에는 `megapixel`이라는 긴 단어만 인식됐으며 `12mp`는 `12ㅡㅔ`, `12MP`는 `12ㅡㅖ`로 남았다. 빌드 55에서 `MeasurementUnits.symbols`에 **mp / MP / Mp**를 추가했다. `MP`, `Mp`는 제조사 표기 사례가 있고 소문자 `mp`는 사용자 요청에 따른 실용 입력 표기다. 출력 대소문자를 교정하지 않는다.

- 코어에서 `mp`, `MP`, `Mp`, `12mp`, `12MP`, `12Mp`, `12 mp`, `12 MP`, `12.5mp`, `12.5MP` 변환 확인.
- OFF·개인 사전 금지·전체 수량 되돌리기·뒤의 한국어 문맥 보호 확인.
- 최신 **177개 목록** 전수 결과: 단독 **132개**, 숫자 붙임/Space 1개/소수 조건 각각 **172개** 변환. 기존 보류 5개는 동일.
- 근거: [2026-10-08 CSV](../dictionary/records/2026-10-08-unit-audit.csv), `Tests/ComposerTests.swift` 메가픽셀 검사. 설치본 IMK 실기는 남아 있다.

### 2026-12-30: 숫자에 붙는 말 확대 (#294)

`1m`은 되는데 `100k`는 `100ㅏ`, `3D`는 `3ㅇ`, `5G는`은 `5Gsms`였다. 공개된 후기 50만 건에 나온 숫자+로마자 3,524건을 조합기에 넣어 보니 62.1%만 맞았고, 아래를 넣은 시제품에서는 96.2%가 맞았다(같은 후기를 보며 골랐으므로 실제보다 좋게 나온 값이다). 처음 보는 댓글 25만 개에서 새로 생긴 오변환은 2건이다(`69ㅈ`→`69w`, `ㅓㄴ`→`js`).

- **숫자 뒤**(붙임·한 칸 띄움): `k`·`M`·`p`·`P`·`D`·`G`, 대소문자를 다르게 쓴 `KG`·`KM`·`MM`, 전기·소리·네트워크·의료 단위.
- **붙여 쓸 때만**(`MeasurementUnits.attachedOnlySymbols`): `x`·`w`·`v`·`ti`·`ea`. 띄어 쓴 `3 ㅈ`·`2 ㅌ`은 초성체일 수 있다.
- **서수와 크기**(`MeasurementUnits.isOrdinalOrSize`): `1st`·`22nd`·`103rd`·`11th`는 숫자와 어미가 맞을 때만, `1920x1080`은 양쪽이 숫자일 때만. `3th`는 `3소`로 남는다.
- **영숫자 이름**(`AlphanumericWords.words`): `a4`·`h264`·`m4a`·`k8s`·`3de`·`co2` 등. 짧은 개발 낱말 `js`·`py`·`jq`·`nk`는 단독으로도 바뀐다(`EnglishDetector.shortWords`).
- **버전 표기**(`AlphanumericWords.isVersion`, 2026-12-30 #294): `v` 하나 뒤에 숫자가 1~4자리면 바뀐다. `v2`·`v001`·`V02`·`v001은`·`scene_v001`. `ㅍㅍ2`·`ㅍ12345`·`앞2`는 그대로다.
- **넣지 않은 것:** `b`(ㅠ)·`n`(ㅜ)은 우는 표정, `a`·`c`·`f`·`y`·`q`는 초성체와 구분되지 않는다. `tn`(수)·`wh`(조)·`ch`(초)·`ah`(모)·`db`(유)는 `10초`·`1유로`·`두부 2모`가 깨진다.
- 부작용: 숫자 4~9·0 뒤의 `소`가 홀로 있으면 서수로 읽힌다(`4소` → `4th`).
- 시험: `Tests/EnglishRulesTests.swift`의 `runQuantityWordTests`. 전수 결과: [2026-12-30 CSV](../dictionary/records/2026-12-30-unit-audit.csv).

### 2026-11-10: 숫자 뒤 단위 + 조사, 소문자 바이트 단위 (#222, 오너 결정 B안)

숫자 바로 뒤에 친 정확한 단위 기호는 뒤에 조사가 붙어도 단위로 본다. 예전엔 `16GB`는 바뀌는데 `16GB에`는 `16휴에`, `1TB에서`는 `1쓔에서`, `35mm는`은 `35ㅡㅡ는`이었고, `5m는`은 `5msms`처럼 쓰레기가 됐다. 이제 `16GB에`·`1TB에서`·`35mm는`·`100g을`·`5m는`·`60W야`·`100mm에`가 그대로 남는다. 2026-10-28(#101)의 "수량만으로 추론하지 않는다"를 이 경우만 뒤집은 것이다(단위가 아닌 숫자 접두어 `z9에`·`123에`는 그대로).

- 소문자 바이트 단위 `kb`·`mb`·`gb`·`tb`·`pb`를 단위로 넣되 숫자가 붙을 때만 바꾼다(`nm`과 같은 `quantityOnlySymbols`). `20mb`·`20mb예요`·`(20mb)는`·`16gb로`·`1tb에서`. 숫자 없는 `ㅡㅠ`(우는 표정)·`휴`·`슈`는 한글이다.
  - 2026-11-13 정정(#225): `kb`(ㅏㅠ)·`pb`(ㅔㅠ)는 이 절과 달리 **단독으로도 바뀐다.** 2026-11-08(#194) 오너 요청으로 짧은 단어 목록(`EnglishDetector.shortWords`, 모음으로 시작하는 R1 경로)에 들어가 있어 `quantityOnlySymbols`가 막는 단위 경로를 거치지 않는다. 오너 결정(가, 2026-11-12)으로 그대로 둔다. 단독으로 한글에 남는 것은 `nm`·`mb`·`gb`·`tb`다.
- `gb`=휴·`tb`=슈는 표제어지만 숫자에 **붙여 쓴** 경우에는 단위로 본다(오너 "숫자를 앞에 쓰고 뒤에 '슈'를 쓰는 일은 거의 없긴하거든"; 이 Mac 문서·오너 메시지에서 숫자+휴·슈 우리말 0건). 띄어 쓴 `20 휴`는 한글이다. 붙여 쓴 `3휴가`는 `3gb가`가 된다 — `휴가`·`휴일`만 막는 판을 시험해 보니 더 흔한 `16gb가`·`16gb일`이 깨져서 막지 않았다(Shift+Space로 되돌린다).
- 대문자로 친 `1TB`·`16GB`는 예전에도 단독으로는 바뀌었다. 이제 조사가 붙어도 바뀐다.
- 숫자 뒤 진짜 한글은 그대로다: `10이`(dl)·`3치`(cl)·`2자`(wk)·`5드`(em) — `allowsAfterQuantity`의 표제어 보호.
- 부작용: 숫자 + 자음 하나 + 조사(초성 줄임 `7ㅅ까지` = 7시까지)가 `7t까지`처럼 단위로 읽힌다. main도 `7ㅅ에`→`7tdp`처럼 일부는 이미 틀렸다. 이 Mac 문서·오너 메시지에서는 0건.
- 아직 안 되는 것: 소수 + 조사(`2.5GB예요`), 띄어 쓴 단위 + 조사(`20 mb예요`), 조사가 아닌 꼬리(`70mb정도`·`16gb짜리로`).
- 시험(main 6b927ba 대비): 활용형 8,130,696개·표제어 676,871개·흔한 영어 2,786개·오너 메시지 변화 0, 단위 182개 × 조사 418개 = 76,076건 중 18,476건이 새로 맞고 맞던 것이 깨진 것 0, 문서 속 단위 어절 97종이 새로 맞음.
- 근거: `EnglishParticleSplitter.prefixDecision`(숫자 분기), `MeasurementUnits.attachedOverKoreanWord`·`allowsAfterQuantity(attached:)`, `Tests/EnglishParticleTests.swift`의 `runQuantityUnitParticleTests`.

### 2026-11-10: 단위 뒤 '이다' 꼴 (#220)

`20MB예요`·`20MB라`·`10kg이에요`·`3km예요`가 `20ㅡㅠ예요`처럼 자모로 남았다. 영어+조사 목록에 '이다' 꼴이 없어서였다(`20MB는`·`10kg에`는 바뀌었다). 목록에 넣어 단위 뒤에서도 바뀐다. 같은 날 과거형(`20MB였어요`)·추측형(`10kg일걸요`)도 넣었고(41꼴), 3차로 연결·조건 꼴(`20MB면`·`10kg이지만`·`100ml이라면`)과 비표준 표기(`10kg이였어요`)까지 넣었다(79꼴). 범위·보호는 [입력 변환 규칙](input-conversion-rules.md)의 2026-11-10 보완 절과 같다.

- 숫자 덕에만 단위로 읽히는 표기(`16GB`의 `GB`=휴, `35mm`의 `mm`=ㅡㅡ)는 이때 조사가 붙으면 한글이었다(`16휴에`, `16휴예요`). 같은 날 #222(위 절)로 둘 다 바뀐다.
- 근거: `Tests/EnglishParticleTests.swift`의 `runCopulaParticleTests`.

### 2026-11-08: `nm`은 숫자가 붙을 때만 (#194)

오너 결정으로 단독 `nm`(`ㅜㅡ`)은 바꾸지 않는다. `10nm`·`10 nm`·`1.5nm`은 그대로 바뀐다. 구현은 `MeasurementUnits.quantityOnlySymbols`이고, 다른 단위의 단독 변환은 바꾸지 않았다.

### 2026-11-01: 단독 `ml` 변환 (#106)

오너 결정으로 `ㅢ` 단독도 `ml`로 바꾼다. 당시의 문맥 전용 목록(`contextOnlyShortWords`, 2026-11-07 #194에 목록째 없앴다)에서 `ml`을 빼서, 다른 짧은 단어(lg·pd)와 같은 R1(모음 시작) 경로로 변환된다. 단위 경로(`MeasurementUnits`)는 바꾸지 않았다.

- `ml`·`mL`은 단독, 두 칸 공백·줄바꿈·쉼표·`1.` 뒤에서도 변환된다. 자동 변환 OFF·앱별 OFF·개인 사전 금지(`ml`/`ㅢ`)·veto 사전 로드 실패에서는 `ㅢ`로 남는다.
- 단독 `ml`은 다른 영어 단어처럼 다음 단어에 영어 문맥을 넘긴다(mg와 같은 동작). 숫자 뒤의 `100ml`은 종전대로 문맥을 넘기지 않는다.
- `100ml에`는 이제 `mg`와 같이 영어+조사로 바뀐다(`100mg에`와 같은 결과).
- `ok`(ㅐㅏ)는 계속 영어 뒤에서만, `mm`(ㅡㅡ)·`cc`(ㅊㅊ)는 계속 단독 보호다. (2026-11-01 당시. `ok`는 2026-11-07 #194 오너 결정으로 문맥 전용 목록을 없애 단독으로도 바뀐다.)
- 근거: `Tests/ComposerTests.swift`의 `runDict106Tests`, `Tests/EnglishParticleTests.swift` #106 검사.

### 2026-12-30: 숫자 키가 선택으로 쓰이는 화면 (#285)

터미널의 `1. Yes / 2. No`처럼 숫자 키를 누르면 글자 대신 선택이 되는 화면에서, 고른 직후 친 대답 `ㅇ`이 `1d`의 `d`로 읽혀 `d`로 보내졌다. 입력기는 숫자가 글자로 들어갔는지와 상관없이 보낸 숫자를 기억했다가 다음 낱말 앞에 붙여 판정한다.

- 숫자를 보낸 뒤 커서가 그만큼 움직인 것이 확인되지 않으면, **한 자리 숫자** 뒤의 `d`(ㅇ)·`s`(ㄴ)·`g`(ㅎ)·`h`(ㅗ)·`mm`(ㅡㅡ)은 바꾸지 않는다. 그것만으로 대답이 되는 글자다(`MeasurementUnits.replyLookalikes`). 띄어 쓴 `1 ㅇ`도 같다.
- 확인되면 지금처럼 `3d`·`5s`·`8mm`으로 바꾼다. 커서 자리만 보고 글자는 읽지 않는다.
- 커서 자리를 제대로 알려 주지 않는 앱(Ghostty처럼 늘 같은 값)에서는 `3d`·`5s`가 한글로 남는다 — 받아들인 대가다. 두 자리 이상(`10g`·`35mm`), 소수(`1.5s`), 그 밖의 단위(`5kg`·`5m`), 개인 사전에 직접 넣은 이름(`3d`)은 그대로 바꾼다.
- 근거: `KoreanComposer.mayAnswerMenu`·`confirmSentDigits`, `Tests/InputControllerSessionTests.swift`의 `reviewMenuDigit`.

### 2026-12-30: 주파수 뒤의 `fm` (#315, 오너 결정)

`fm`(르)은 단독으로도 늘 영어였는데 `르 몽드`가 `fm 몽드`가 됐다. 이제 `fm`은 바로 앞이 영어이거나(`radio fm`) 조사·숫자가 바로 붙을 때(`fm은`·`fm24`)만 영어다. 숫자 뒤의 주파수는 단위로 본다.

- `91.9 fm`·`91.9fm`·`88.1 FM`은 영어다. `91.9fm에서`처럼 조사가 붙어도 같다.
- 숫자 뒤의 `르`를 한글로 치려던 것도 `fm`이 된다(`100 르`). 숫자 바로 뒤에 `르`만 치는 일은 거의 없다고 보고 받아들였다. 되돌리기는 변환 단축키다.
- 앞말을 보는 규칙 전체는 [입력 변환 규칙 모음](input-conversion-rules.md)의 2026-12-30 #315 표가 정본이다.
- 근거: `MeasurementUnits.symbols`, `EnglishDetector.koreanUnlessAfterEnglish`·`joinedAbbreviations`, `Tests/ComposerTests.swift`의 `runContextDecisionTests`.

## 한글 보호

- 단독 입력은 기존 반복 자모·얼굴 자모·한국어 사전·슬랭 보호를 통과해야 한다. `mm=ㅡㅡ`, `cc=ㅊㅊ`, `qt=ㅂㅅ`는 단독으로 강제 변환하지 않는다. `cm=츠`만 검역한 비단어 1음절 예외다. (`ml=ㅢ`은 2026-11-01 #106부터 단독 변환 — 위 절 참고)
- `cl=치`, `dl=이`, `dm=으`, `em=드`, `wk=자` 다섯 표기는 숫자 뒤에서도 기본적으로 보호한다. `10이`가 `10dl`로 바뀌지 않는다.
- `100GB`, `10dB`, `10dL`처럼 **정확한 단위 기호 + 한글 자모를 바꾸지 않는 대문자 키 + 수량**이 함께 있으면 한글 충돌을 통과시킨다. 소문자 `gb`, `db`, `dl`까지 넓히지 않는다. 두벌식 자모를 바꾸는 `QWERTOP` 대문자는 이 예외의 근거로 쓰지 않는다.
- 전체 수량 또는 단위 자체의 개인 사전 금지가 우선이다. `ml`이나 `ㅢ`를 금지하면 `100ml`도 변환하지 않는다. `1.5ml`을 되돌린 뒤 전체 항목으로 금지할 수도 있다.
- 자동 변환 OFF/앱별 OFF/한국어 사전 로드 실패/포커스 이동에서는 자동 변환하지 않는다. 수량 다음의 단위가 다음 한글 단어에 영어 문맥을 넘기지 않는다. 되돌렸다 다시 바꿀 때도 동일하다.

### 2026-11-13: 단독 `rad` 제외, `kb`·`pb` 단독 유지 (#225, 오너 결정)

- `rad`(ㄱㅁㅇ)은 단독으로 바꾸지 않는다. 오너: "rcs, rad는 뜻이 없으니 변경되면 안 된다" — `ㄱㅁㅇ`(고마워)을 초성체 보호(`protectedSlang`)에 넣었다. `sr`(ㄴㄱ)과 같은 방식이라 숫자 뒤(`3rad`·`3 rad`·`1.5rad`)는 그대로 바뀐다.
- `kb`·`pb`는 단독으로도 바뀐다(오너 결정 가). 위 2026-11-10 절의 '숫자가 붙을 때만'은 단위 경로의 설명이고, 두 표기는 짧은 단어 목록이 받는다. `nm`은 2026-11-08(#194)부터 숫자 뒤에서만이다.
- 시험: `Tests/EnglishRulesTests.swift`의 `runEnglishDictReview1112Tests`(F-2·F-3).

### 2026-11-07: 단독 `sr`·`ton` 제외, `GPa` 유지 (#174, 오너 결정)

- `sr`(ㄴㄱ)은 초성체 보호(`protectedSlang`), `ton`(새ㅜ)은 끝 모음 보호(`해ㅠ`류)에 걸려 **단독으로는 변환하지 않는다.** 숫자 뒤(`100sr`·`10 ton`)는 종전대로 변환된다.
- `GPa`는 단독 변환을 유지한다. 두벌식에서 다른 자모를 내는 Shift 키(Q W E R T O P)가 섞인 혼합 대문자를 영어 경로에서 막는 새 규칙(`englishCasing`)이 있지만, 등록된 단위 기호와 대소문자까지 같으면 이 차단을 건너뛴다.
- 단독 목록은 그 날짜의 `bash scripts/audit_units.sh` 출력(`standalone` 열)으로 만들었다. 이 도구는 2026-11-04 컨트롤러 변경(붙잡지 않은 숫자·소수점을 앱에 바로 보내고 보낸 숫자열만 기억)을 따라가지 않아 수량 열이 실제와 달랐고, 2026-11-07(#178)에 `Tests/ComposerTests.swift`의 `typeKeyViaController`와 같은 분배로 고쳤다. 고친 뒤 수량 열(`attached`·`spaced`·`decimal`)은 각각 172개로 2026-10-08 표본과 같다. 규칙은 [입력 변환 규칙 모음](input-conversion-rules.md).

## 지원 목록

목록과 개수는 바뀔 때마다 어긋나므로 **지금 값은 `bash scripts/audit_units.sh`로 확인한다**(열: `standalone`·`attached`·`spaced`·`decimal`). 아래는 2026-12-30(#294·#315) 그 출력으로 다시 만든 것이다.

단독 입력에서도 변환되는 표기(공식 기호와 실용 표기/별칭을 합한 입력 목록):

```text
acre angstrom arcmin arcsec atm bar bit bps Bq cal cd cfm
cGy cm dBFS dBi dBm dBu degC degF dpi EiB eV floz
fps ft gal Gbps gbps GeV GHz Ghz ghz GiB GPa gpm
GW GWh ha hPa hr Hz hz in inHg IOPS iops kat
KB kb Kbps kbps kBq kcal keV KG Kg kg kgf Khz
kHz khz KiB kJ kL kl KM Km km kmol kN kohm
kPa kV kVA KW kW kWh lb lbf lbs LKFS lm lpi
lpm LUFS lufs lx mA mAh MB mbar MBps Mbps mbps MBq
mcg MeV mg mGy mH MHz Mhz mhz mi MiB mil min
MJ mJ mL ml mmHg mmhg mmol MN mN Mohm mol MP
Mp mp MPa mrad mS ms mSv mT mV MVA MW mW
MWh mWh nA nF ng nmi nmol ns ohm oz Pa PB
pb PCS pcs pF PiB pm pmol ppb ppi ppm ppt ps
psi pt px rem rpm sqft sqm Sv Tbps tbps TeV TFLOPS
TiB Torr torr TW TWh uA uF ug uL ul um umol
us uSv vmax vmin Vpp yd yrs
```

숫자 뒤에서만 변환되는 표기(붙여 쓰거나 한 칸 띄운 것. 단독으로는 변환되지 않는다):

```text
A Ah AWG awg B bp C cc cL CM Cm D
d dB dBA deg dL EB F fm G g GB Gb GBq
GJ Gy H h hL hl IU iu J K k kA
kn kpa kts kv kva kw L l M m ma Mb
mb MM mm mo mpa N nf Nm nm P p pA
pf pp ppd ppl pts qt rad S s sec sr T
t TB Tb tbsp THz thz ton uf uJ uT uW V
VA vw W Wb Wh won XL XP yr ZB
```

숫자에 **붙여 쓸 때만** 변환되는 표기(`2x`·`100w`·`1080ti`·`20gb`. 띄어 쓴 `100 ㅈ`·`20 휴`는 한글이다):

```text
EA ea gb tb TI Ti ti v w X x
```

기본 자동 변환을 보류한 표기: `cl`, `dl`, `dm`, `em`, `wk`. 의도적인 변환은 기존 수동 단축키 또는 개인 사전으로 지정할 수 있다.

## 이번 범위의 경계

수량은 단어 시작의 정수 또는 소수 한 개다. 숫자와 단위 사이에는 Space 한 번까지 지원한다. 다른 글자·커서 이동·앱 이동·줄바꿈·두 번째 Space는 수량 문맥을 끊는다. 숫자를 붙잡는 길이도 기존 조합기 상한을 따른다.

`km/h`, `m2`, `m/s²`, `fl oz`처럼 구분자·지수·여러 단어로 구성된 표기 전체, 과학 표기법 `1e3ml`, 숫자 앞뒤에 다른 이름/한글 조사가 붙은 토큰은 이번 완전 지원 대상이 아니다. 이미 문서에 있는 텍스트나 붙여넣은 숫자를 거슬러 읽어 단위 문맥을 추정하지 않는다. 이번에 실제로 입력한 키만 사용한다.

## 코드와 재검증

- `IMESources/MeasurementUnits.swift`: 명시 목록, 정수/소수 판정, 숫자 조건의 한글 충돌 보호.
- `EnglishDetector.shouldConvert`: 기존 공통 보호 뒤의 단독 단위 판정.
- `KoreanComposer.handleDigit/commit/commitAlphanumeric`: 수량 버퍼, 경계, 개인 사전·되돌리기·문맥. (2026-11-13: 쓰이지 않던 `handleQuantityPoint`를 지웠다 — 소수점은 컨트롤러 `pointRunAfterSending`)
- `HaneulInputController.handle`: 실제 키 분배에 소수점 경로 연결. 기존 OFF/보안 입력/수동 키 경로 유지.
- `PersonalDictionary`: `1.5ml` 형식의 추가/금지 입력 검증. 임의 점 포함 이름은 허용하지 않음.
- `bash scripts/run_ime_tests.sh`: 2026-10-08 코어 **3,147 passed, 0 failed**. 기존 한글·숫자 제품명 회귀, 전체 단위의 수량/소수/OFF/금지, 메가픽셀 약어, 오류 사전, 편집·되돌리기와 아트 용어 검사.
- `bash scripts/run_onboarding_tests.sh`: 실제 NSTextView와 코어 연결 **49 passed, 0 failed**. OS의 IMK 연결 실기는 별도.
- `bash scripts/audit_units.sh > /tmp/haneul-unit-audit.csv`: 동일 목록 전수 검사 재생성. `audit_wordlist.sh --smoke`도 통과. (2026-11-07 #178: 이 도구의 키 분배를 현재 컨트롤러에 맞췄다 — 위 2026-11-07 절.)

## 단위 표기의 근거

`MP`와 `Mp`의 메가픽셀 표기 사례: [삼성 ISOCELL HP2](https://semiconductor.samsung.com/news-events/tech-blog/the-debut-of-the-isocell-hp2-with-the-galaxy-s23-ultra/), [ISOCELL Bright HMX](https://semiconductor.samsung.com/news-events/tech-blog/samsungs-isocell-bright-hmx-brings-the-high-performance-of-professional-cameras-to-the-smartphone/). 확인일 2026-10-08.

SI 기호와 접두사 표기는 [BIPM SI Brochure](https://www.bipm.org/en/web/guest/publications/si-brochure) 및 [NIST SI 단위·접두사 표](https://www.nist.gov/pml/special-publication-811/nist-guide-si-chapter-4-two-classes-si-units-and-si-prefixes)를 참고했다. 시간·리터·데시벨은 [NIST 비 SI 단위 안내](https://www.nist.gov/pml/special-publication-811/nist-guide-si-chapter-5-units-outside-si), ounce 등은 [NIST SP 811 변환 표](https://nvlpubs.nist.gov/nistpubs/Legacy/SP/nistspecialpublication811e2008.pdf)를 참고했다.

`KiB`, `MiB`, `GiB` 등의 표기는 [NIST 이진 접두사 안내](https://physics.nist.gov/cuu/Units/binary.html), `px`, `pt`, `em`, `rem`은 [W3C CSS 길이 단위](https://www.w3.org/TR/css-values-4/#lengths)를 참고했다. `um`, `ohm`, `floz`, `lbs`, `hr`, `wk`, 소문자 `hz` 계열, `bps` 계열, `fps`, `dpi`, `ppi` 등은 실용 ASCII 표기를 위한 입력 목록이며 전부 공식 SI 기호라는 뜻은 아니다. 표기별 한글 변환 허용 여부는 위 표준의 요구가 아니라 하늘키보드의 오변환 방지 정책이다.
