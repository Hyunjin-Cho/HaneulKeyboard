#!/bin/bash
# 2026-10-07 (#83): 업데이트·설치·제거를 가짜 HTTP 응답과 임시 폴더로 시험한다. 실제 설치본과 앱 설정은 건드리지 않는다.
set -euo pipefail
cd "$(dirname "$0")/.."
# 2026-11-13 (#226, 리뷰 install-update-F-5): 시험 설정 도메인을 고정 이름으로 바꿔(`TestPreferenceDomains`) 파일이 쌓이지 않는 대신,
# 같은 Mac에서 두 실행(다른 worktree 포함)이 겹치면 서로의 값을 지운다. 사용자 임시 폴더의 잠금 파일로 차례를 지킨다(최대 10분 기다림).
exec 9>"${TMPDIR:-/tmp}/haneul-updater-tests.lock"
if ! /usr/bin/lockf -s -t 600 9; then
  echo "다른 updater 시험이 10분 안에 끝나지 않아 실행하지 않았어요." >&2
  exit 75
fi
TEST_DIR="$(mktemp -d)"
# 시험을 담는 가짜 앱은 켜는 순간 LaunchServices에 등록된다. 지우기 전에 등록도 푼다(2026-12-30 #305).
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
trap '"$LSREGISTER" -u "$TEST_DIR/UpdaterTests.app" 2>/dev/null || true; rm -rf "$TEST_DIR"' EXIT
# 2026-11-13 (#226, 리뷰 install-update-F-6): 복구 도구를 scripts/uninstall.sh와 같은 파일 목록(그 스크립트에서 읽는다)으로 실제 컴파일하고,
# 지우지 않는 두 경로(--help → 0, 잘못된 옵션 → 64)만 실행한다. 관리자 삭제 스크립트를 함께 쓰므로 컴파일이 깨지면 여기서 드러난다.
cli_sources=()
while IFS= read -r source; do cli_sources+=("$source"); done < <(grep -o '\$ROOT_DIR/[^"]*\.swift' scripts/uninstall.sh | sed 's#\$ROOT_DIR/##')
if [[ "${#cli_sources[@]}" -lt 5 ]]; then echo "FAIL: uninstall.sh에서 복구 도구 파일 목록을 읽지 못함"; exit 1; fi
swiftc -parse-as-library -target "$(uname -m)-apple-macos14.0" -module-cache-path "$TEST_DIR/module-cache" "${cli_sources[@]}" -o "$TEST_DIR/uninstall-cli"
cli_help=0; "$TEST_DIR/uninstall-cli" --help > /dev/null || cli_help=$?
cli_bad=0; "$TEST_DIR/uninstall-cli" --unknown > /dev/null || cli_bad=$?
if [[ "$cli_help" -ne 0 || "$cli_bad" -ne 64 ]]; then
  echo "FAIL: 복구 도구 실행 (--help=$cli_help, 잘못된 옵션=$cli_bad)"
  echo "Recovery CLI: 0 passed, 1 failed"
  exit 1
fi
echo "Recovery CLI: 2 passed, 0 failed"
# 2026-12-30 (#305): 업데이트는 OnePercent가 한다. 앱이 쓰는 바로 그 커밋의 소스로 모듈을 만들어 우리 연결부와 함께 시험한다(처음 한 번은 GitHub에서 받는다).
# 앱처럼 한국어로 나오는지 보려고, project.yml과 같은 언어 선언을 한 가짜 앱 안에 넣고 영어 Mac인 것처럼 켠다.
APP="$TEST_DIR/UpdaterTests.app/Contents"
mkdir -p "$APP/MacOS" "$APP/Resources"
/usr/bin/plutil -create xml1 "$APP/Info.plist"
/usr/bin/plutil -insert CFBundleExecutable -string updater-tests "$APP/Info.plist"
/usr/bin/plutil -insert CFBundleDevelopmentRegion -string ko "$APP/Info.plist"
/usr/bin/plutil -insert CFBundleLocalizations -json '["ko"]' "$APP/Info.plist"
for configuration in Release Debug; do
MODULE="$TEST_DIR/onepercent-$configuration"
bash scripts/onepercent_module.sh "$MODULE" "$configuration"
rm -rf "$APP/Resources/OnePercent_OnePercent.bundle"
cp -R "$MODULE/OnePercent_OnePercent.bundle" "$APP/Resources/"
flags=(-parse-as-library)
if [[ "$configuration" == Debug ]]; then flags+=(-D DEBUG); fi
swiftc "${flags[@]}" -target "$(uname -m)-apple-macos14.0" -module-cache-path "$TEST_DIR/module-cache" -I "$MODULE" -L "$MODULE" -lOnePercent \
  Shared/RemovalPolicy.swift Shared/RemovalObservation.swift Shared/RemovalAdminScript.swift Sources/Install/RemovalMainAppOperations.swift Sources/App/ProductOperationGate.swift \
  Sources/Update/HaneulUpdate.swift Sources/Update/UpdateScreen.swift Sources/Update/UpdateInstaller.swift Shared/BundleTrust.swift Sources/Install/InstallDecisions.swift \
  Sources/Install/IMEInstaller.swift Sources/Install/InstallWork.swift Sources/Install/EnabledInputSourceList.swift Sources/Install/AppMover.swift Sources/Install/InputSourceSettings.swift Sources/Install/UninstallManager.swift Sources/Install/InputSwitcher.swift Sources/App/Logging.swift \
  IMESources/OrphanDecision.swift Sources/App/LoginItem.swift Sources/Install/InterruptedReplacement.swift Sources/Support/LaunchEnvironment.swift \
  scripts/RemovalCommand.swift Tests/UpdaterTests.swift Tests/HaneulUpdateTests.swift Tests/UpdateRelaunchTests.swift Tests/BundleTrustTests.swift Tests/UninstallTests.swift Tests/InputSourceSettingsTests.swift \
  Tests/InstallFlowTests.swift Tests/InputSourceActivationTests.swift Tests/InterruptedReplacementTests.swift -o "$APP/MacOS/updater-tests"
echo "$configuration"
"$APP/MacOS/updater-tests" -AppleLanguages "(en)"
done
# 이미 깔린 옛 앱(2026.11.17)도 새 ZIP을 받아들이는지 보는 관문의 시험.
python3 scripts/test_update_zip_rules.py "$TEST_DIR/onepercent-Release"
