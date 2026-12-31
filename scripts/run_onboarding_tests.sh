#!/bin/bash
# 실제 AppKit 텍스트 클라이언트 회귀 검사. macOS에서 실행.
# 2026-11-07 (#177): 메인 앱 화면 쪽 판단·자원 검사(Tests/AppUITests.swift)와 번들 자원 대조(verify_bundle_resources.py)를 함께 돌린다.
set -euo pipefail
cd "$(dirname "$0")/.."
TEST_DIR=$(mktemp -d)
trap 'rm -rf "$TEST_DIR"' EXIT
swiftc -parse-as-library -o "$TEST_DIR/onboarding-tests" \
  Shared/InputInferencePolicy.swift \
  Sources/Onboarding/OnboardingPracticeField.swift Sources/Style/AppFont.swift \
  Sources/Onboarding/OnboardingPracticeProgress.swift \
  Sources/Onboarding/OnboardingPageNavigation.swift \
  IMESources/HangulJamo.swift IMESources/KeyboardLayout2Set.swift \
  IMESources/Contractions.swift IMESources/AlphanumericWords.swift IMESources/FileExtensions.swift IMESources/MeasurementUnits.swift \
  IMESources/PhoneticDictionary.swift IMESources/EnglishParticleSplitter.swift IMESources/KoreanComposer.swift IMESources/ManualToggle.swift \
  IMESources/EnglishDetector.swift IMESources/KoreanDictionary.swift \
  IMESources/PersonalDictionary.swift Tests/OnboardingPracticeTests.swift
"$TEST_DIR/onboarding-tests"

# 2026-12-30 (#291): 개인 사전 내보내기·가져오기 파일의 형식·합치기 규칙과 깨진 파일 처리. 파일은 임시 폴더에만 만든다.
swiftc -parse-as-library -o "$TEST_DIR/personal-dictionary-file-tests" \
  IMESources/PersonalDictionary.swift \
  Sources/Settings/PersonalDictionaryFile.swift \
  Tests/PersonalDictionaryFileTests.swift
"$TEST_DIR/personal-dictionary-file-tests"
# 2026-12-30: 안내 7페이지 손글씨가 아래 칸에 닿지 않는지 — 제품 화면을 그려 화소로 잰다(설치·입력 소스 쪽은 대역).
# 2026-12-31 (#356): 5페이지 연습 줄의 단축키 이름이 잘리지 않는지도 함께 잰다.
LAST_PAGE_DIR="$TEST_DIR/last-page"; mkdir "$LAST_PAGE_DIR"
swiftc -parse-as-library -o "$LAST_PAGE_DIR/tests" \
  Sources/Onboarding/*.swift Sources/Style/*.swift \
  Sources/App/AppUIDecisions.swift Sources/App/HaneulStatusIcon.swift \
  Shared/HaneulDefaultsKeys.swift Shared/InputInferencePolicy.swift Shared/SlashEnglishSession.swift \
  IMESources/{RevertKey,AutoConvertPolicy,HangulJamo,KeyboardLayout2Set,Contractions,AlphanumericWords,FileExtensions,MeasurementUnits,PhoneticDictionary}.swift \
  IMESources/{EnglishParticleSplitter,KoreanComposer,ManualToggle,EnglishDetector,KoreanDictionary,PersonalDictionary}.swift \
  Tests/OnboardingLastPageTests.swift
cp Resources/Onboarding/*.otf Resources/Onboarding/*.ttf Resources/MenuBar/*.png Resources/IM/phonetic_dictionary.json "$LAST_PAGE_DIR/"
"$LAST_PAGE_DIR/tests"
# 2026-12-31 (#355): 설정의 목록 네 개가 안에서 끝까지 스크롤되는지 — 제품 화면에 휠을 보내 잰다(저장소는 대역).
swiftc -parse-as-library -o "$TEST_DIR/settings-list-tests" \
  Sources/Settings/{PersonalDictionarySettingsSection,PersonalDictionaryFile,PersonalDictionaryImportSheet,PersonalDictionaryTab}.swift \
  Sources/Settings/{RevertKeySettingsSection,SettingsBrand,SettingsList,SlashEnglishSettingsSection,EnglishConversionSettingsTab}.swift \
  Sources/Settings/{WordSuggestion,WordSuggestionSettingsSection}.swift Sources/Style/*.swift Sources/App/AppUIDecisions.swift \
  Shared/{HaneulDefaultsKeys,InputInferencePolicy,SlashEnglishSession}.swift IMESources/{RevertKey,AutoConvertPolicy,PersonalDictionary}.swift \
  Tests/SettingsListTests.swift
"$TEST_DIR/settings-list-tests"
# 2026-12-30 (#316, 리뷰 2): 앱 번들이 지워진 뒤(전체 제거의 결과 창)에도 앱 글꼴이 제대로 나오는지. 글꼴 파일을 실행 파일 옆에 두었다 지운다.
swiftc -parse-as-library -o "$TEST_DIR/app-font-tests" Sources/Style/AppFont.swift Tests/AppFontTests.swift
"$TEST_DIR/app-font-tests"

# 상태 아이콘 메뉴·설정·안내의 문구 판단, defaults 키 고정, 두루마리 JSON 실제 디코드와 참조 PNG 존재(리뷰 app-ui-F-1·6·7·8).
# 제품이 쓰는 같은 소스(OnboardingScrollData.swift 등)를 그대로 컴파일한다.
swiftc -parse-as-library -o "$TEST_DIR/app-ui-tests" \
  Shared/HaneulDefaultsKeys.swift \
  Sources/App/AppUIDecisions.swift \
  Sources/Onboarding/OnboardingScrollData.swift \
  Tests/AppUITests.swift
"$TEST_DIR/app-ui-tests"

# 2026-12-30: 두루마리 넘김 박자 — 뒤로 갈 때 점프하는 사람만 화면 밖으로 밀렸다가 몰려 들어오지 않는지. 자원은 실행 파일 옆에서 읽는다.
swiftc -parse-as-library -o "$TEST_DIR/onboarding-scroll-tests" \
  Sources/Onboarding/OnboardingScroll.swift Sources/Onboarding/OnboardingScrollData.swift Sources/Onboarding/OnboardingStage.swift \
  Tests/OnboardingScrollTests.swift
cp Resources/Onboarding/Onboarding{Scroll,People}.json Resources/Onboarding/OnboardingPerson_*.png "$TEST_DIR/"
"$TEST_DIR/onboarding-scroll-tests"

# Resources/{Onboarding,Settings,MenuBar} 안의 모든 파일이 코드나 JSON에서 참조되는지(안 쓰는 자원이 번들에 실리지 않게 — 리뷰 app-ui-F-5).
python3 -I scripts/verify_bundle_resources.py
