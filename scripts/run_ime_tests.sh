#!/bin/bash
# Standalone test runner for the IME composition core (no Xcode project needed).
# The composer layer is Foundation-only by design, so it compiles directly.
set -euo pipefail

cd "$(dirname "$0")/.."

# 2026-11-07 (#175): 표가 manifest와 맞는지, 입력기 리소스 설정이 맞는지, 번들 검증이 표 누락을 잡는지 본다.
python3 scripts/test_bundle_dictionaries.py

# 2026-11-07 (#178): 입력기 소스에 네트워크 API가 없는지(PRIVACY.md 2번의 약속), 번들 검증기가 입력기 바이너리의 네트워크 심볼을
# 실제로 잡는지(일부러 URLSession·소켓·Network.framework를 쓴 작은 실행 파일로 대조), 공개 문서의 상대 링크가 추적 파일을 가리키는지.
python3 scripts/test_ime_no_network.py
python3 scripts/check_doc_links.py
# 2026-11-12 (#228): 배포 스크립트의 정식 버전·빌드 번호·모드 값·공증 실패 안내 구간을 실제 bash로 돌린다(서명·공증 없음).
python3 scripts/test_build_release_gates.py
# 2026-11-12 (#228): 글꼴마다 OFL 사본이 짝으로 있는지 검사하는 함수의 대조군.
python3 scripts/test_font_licenses.py
# 2026-11-12 (#228): 문서 링크 검사기의 대조군(HTML 속성·참조식 링크까지).
python3 scripts/test_doc_links.py
# 2026-12-30 (#284): 지명·축구 추출기가 조회 실패 때 하나뿐인 원본을 덮어쓰지 않는지(가짜 curl, 네트워크 없음).
python3 scripts/test_extract_sports_geo.py
# 2026-12-30 (#284): 우리말샘 추출기가 줄어든 결과로 한국어 보호 사전을 바꾸지 않는지(작은 가짜 덤프).
python3 scripts/test_extract_korean_words.py

BIN="$(mktemp -d)/haneul_ime_tests"

swiftc -o "$BIN" \
  IMESources/HangulJamo.swift \
  IMESources/KeyboardLayout2Set.swift \
  IMESources/Contractions.swift \
  IMESources/AlphanumericWords.swift \
  IMESources/FileExtensions.swift \
  IMESources/MeasurementUnits.swift \
  IMESources/PhoneticDictionary.swift IMESources/EnglishParticleSplitter.swift IMESources/KoreanComposer.swift \
  IMESources/ManualToggle.swift \
  IMESources/EnglishDetector.swift \
  IMESources/KoreanDictionary.swift \
  IMESources/OrphanDecision.swift \
  IMESources/RevertKey.swift \
  IMESources/AutoConvertPolicy.swift \
  IMESources/PersonalDictionary.swift \
  Shared/RemovalPolicy.swift \
  Shared/InputInferencePolicy.swift \
  Sources/Install/InstallDecisions.swift \
  Sources/Settings/WordSuggestion.swift \
  Sources/Update/UpdateDecisions.swift \
  Tests/EnglishParticleTests.swift Tests/EnglishRulesTests.swift Tests/PhoneticTests.swift \
  Tests/ComposerTests.swift

"$BIN"
