#!/usr/bin/env bash
# build_notarize_install.sh — single-shot universal build → notarize → verify → optional install
# for HaneulKeyboard app/IME targets. Run on the Mac Studio (has Developer ID + notarytool profile).
#
# Usage (release — always this):
#   PACKAGE_ONLY=1 scripts/build_notarize_install.sh HaneulKeyboard
#   ZIP_ONLY=1 is retained as a compatibility alias; both create DMG + updater ZIP.
# Local signed installation candidate, preserving published packages and installed apps:
#   CANDIDATE_ONLY=1 scripts/build_notarize_install.sh HaneulKeyboard
#   Output: .build/candidates/<version>-b<build>/ (same public filenames).
# Local Developer ID build only; no notarization, packages, or installation:
#   LOCAL_BUILD_ONLY=1 scripts/build_notarize_install.sh HaneulKeyboard
#
# IME-only target (dev/test only — TIS registration debugging etc.), requires
# ALLOW_IME_TARGET=1:
#   ALLOW_IME_TARGET=1 scripts/build_notarize_install.sh HaneulKeyboardIM
#
# The script will:
#   1. Verify toolchain + credentials are present.
#   2. xcodegen → xcodebuild Release universal binary.
#   3. ditto → notarytool submit --wait → stapler.
#   4. Verify app/ZIP, build the drag installer DMG, sign/notarize/staple the DMG.
#   5. optionally sudo install to /Applications or /Library/Input Methods/.
#   6. Re-register with LaunchServices.
#   7. Restart the installed target process.
#   8. Unregister the .build/DerivedData build products from LaunchServices
#      (both ZIP_ONLY and install paths — 2026-09-21, #52).
#   9. Print next steps for picker verification.

set -euo pipefail

# >>> release gates (2026-11-12 #228 — scripts/test_build_release_gates.py가 이 구간을 떼어 시험한다)
# 리뷰 build-release-docs-F-1: 정식 배포 경로가 내부 후보 번호(2026.9)와 빌드 번호 상승을 사람 눈에만 맡겼다.
release_version_ok() {   # $1 = 공개 버전(접미어 포함). 0을 채운 실제 날짜 YYYY.MM.DD + 선택 _hotfix1~999 (#131)
    local v="$1" base
    [[ "$v" =~ ^[0-9]{4}\.[0-9]{2}\.[0-9]{2}(_hotfix[1-9][0-9]{0,2})?$ ]] || return 1
    base="${v%%_*}"
    [[ "$(/bin/date -j -f "%Y.%m.%d" "$base" "+%Y.%m.%d" 2>/dev/null)" == "$base" ]]
}
# 2026-12-30 (#317, 오너 결정): 미래 날짜를 막는다. 한번 공개하면 그 날짜가 될 때까지 새로 내는 판이 더 낮은 번호가 되어, 쓰던 사람에게 업데이트가 가지 않는다.
release_date_not_future() {   # $1 = 공개 버전(0을 채운 날짜, 접미어 포함), $2 = 오늘(YYYY.MM.DD). 오늘이거나 지난 날짜면 0.
    [[ ! "${1%%_*}" > "$2" ]]
}
release_build_increases() {   # $1 = 새 빌드 번호, $2 = 직전 공개 릴리스의 빌드 번호
    [[ "$1" =~ ^[0-9]+$ && "$2" =~ ^[0-9]+$ ]] && (( 10#$1 > 10#$2 ))
}
release_version_increases() {   # $1 = 새 공개 버전, $2 = 직전 공개 버전. 앱의 CalVer 비교(날짜 → 핫픽스 번호 순)와 같은 순서다. 같으면 1.
    [[ "$1" != "$2" && "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -1)" == "$1" ]]
}
# 2026-12-30 (#284, 리뷰 47): 직전 공개 릴리스를 로컬 태그가 아니라 원격 태그에서 찾는다. gh release create가 만든 태그는 받아 오기 전까지
# 로컬에 없어서, 낡은 저장소에서는 더 낮은 버전·빌드도 서명·공증까지 갔다. ls-remote는 읽기만 하므로 로컬 태그를 바꾸지 않는다.
latest_public_release() {   # $1 = 저장소. origin의 가장 높은 공개 태그(2026.07 · 2026.11.04 · …_hotfixN)와 커밋을 "태그 커밋"으로. 못 읽거나 없으면 1.
    local refs tag commit
    refs=$(git -C "$1" ls-remote --tags origin) || return 1
    tag=$(sed -nE 's#^[0-9a-f]+[[:space:]]+refs/tags/([0-9]{4}\.[0-9]{2}(\.[0-9]{2}(_hotfix[1-9][0-9]{0,2})?)?)$#\1#p' <<<"$refs" | sort -V | tail -1)
    [[ -n "$tag" ]] || return 1
    # 주석 달린 태그는 `태그^{}` 줄이 커밋이다. 가벼운 태그(gh release create)에는 그 줄이 없고 태그가 바로 커밋이다.
    commit=$(awk -v ref="refs/tags/$tag" '$2 == (ref "^{}") { peeled = $1 } $2 == ref { own = $1 } END { print (peeled ? peeled : own) }' <<<"$refs")
    printf '%s %s\n' "$tag" "$commit"
}
public_release_build() {   # $1 = 저장소, $2 = 공개 릴리스의 커밋. 그 커밋의 project.yml 빌드 번호. 못 찾으면 빈 값.
    { git -C "$1" show "$2:project.yml" 2>/dev/null || true; } \
        | sed -nE 's/^[[:space:]]*CURRENT_PROJECT_VERSION:[[:space:]]*"?([0-9]+)"?.*/\1/p' | head -1
}
release_follows_public() {   # $1 = 새 공개 버전, $2 = 새 빌드 번호, $3 = 저장소. 직전 공개 릴리스보다 버전과 빌드 번호가 둘 다 커야 0. 모르면 1.
    local last tag commit build
    last=$(latest_public_release "$3") || {
        echo "✗ 원격(origin)의 공개 릴리스 태그를 읽지 못했습니다 — 직전 공개 버전과 비교할 수 없어 멈춥니다. 네트워크와 'git ls-remote --tags origin'을 확인하세요." >&2
        return 1
    }
    tag="${last% *}"; commit="${last#* }"
    release_version_increases "$1" "$tag" || {
        echo "✗ 버전이 직전 공개 릴리스(${tag})보다 높지 않습니다: ${1} — 그대로 공개하면 새 버전으로 뜨지 않습니다. project.yml의 MARKETING_VERSION·HANEUL_RELEASE_SUFFIX를 확인하세요." >&2
        return 1
    }
    build=$(public_release_build "$3" "$commit") || true
    [[ -n "$build" ]] || {
        echo "✗ 직전 공개 릴리스 ${tag}의 빌드 번호를 읽지 못했습니다 — 그 커밋(${commit})이 이 저장소에 없을 수 있습니다. main을 최신으로 받은 뒤 다시 실행하세요." >&2
        return 1
    }
    release_build_increases "$2" "$build" || {
        echo "✗ 빌드 번호가 직전 공개 릴리스(${tag}, 빌드 ${build})보다 크지 않습니다: ${2} — 앱 안 업데이트가 거부됩니다. CURRENT_PROJECT_VERSION을 올리세요." >&2
        return 1
    }
    echo "  ✓ 직전 공개 릴리스 ${tag}(빌드 ${build})보다 높음: ${1}(빌드 ${2})"
}
# 리뷰 build-release-docs-F-3: `X=$(notarytool …)`가 set -e 아래 비-0이면 출력·제출 ID·안내 없이 스크립트가 끝났다.
notary_submit() {   # $1 = 올릴 파일, $2 = 이름(로그용). 출력은 늘 보여 주고, Accepted일 때만 0.
    local file="$1" label="$2" output rc=0 sid
    output=$(xcrun notarytool submit "$file" --keychain-profile "$NOTARY_PROFILE" --wait 2>&1) || rc=$?
    echo "$output" | sed 's/^/  /'
    if [[ $rc -eq 0 ]] && echo "$output" | grep -q "status: Accepted"; then return 0; fi
    echo "  ✗ $label notarization was not accepted (notarytool exit $rc)." >&2
    sid=$(echo "$output" | awk '/id:/ {print $2; exit}')
    if [[ -n "$sid" ]]; then
        echo "    Inspect: xcrun notarytool log $sid --keychain-profile \"$NOTARY_PROFILE\"" >&2
    else
        echo "    No submission ID — check the network, the '$NOTARY_PROFILE' keychain profile, and the message above." >&2
    fi
    return 1
}
# 2026-12-30 (#313, 보안 점검): XcodeGen은 .gitignore를 보지 않고 폴더째 싣는다. 무시되는 이름의 파일(메모·내려받은 소스)이 앱 폴더에 남아 있으면
# `git status`가 깨끗해도 앱에 실린다. 앱에 실리는 자리에서 커밋과 다른 것을 무시되는 것까지 모두 찍는다(Finder가 만드는 .DS_Store는 뺀다).
uncommitted_app_files() {   # $1 = 저장소. 비어 있으면 커밋한 그대로다. git이 실패하면 0이 아니다.
    git -C "$1" -c core.quotePath=false status --porcelain --ignored --untracked-files=all -- project.yml Sources Shared IMESources Resources LICENSES \
        LICENSE NOTICE ACKNOWLEDGEMENTS.md ':(exclude,glob)**/.DS_Store'
}
app_sources_are_committed() {   # $1 = 저장소. 앱에 실리는 자리가 커밋과 같을 때만 0.
    local extra
    extra=$(uncommitted_app_files "$1") || { echo "✗ git으로 앱 소스의 상태를 읽지 못해 멈춥니다: $1" >&2; return 1; }
    [[ -z "$extra" ]] && return 0
    echo "✗ 커밋에 없는 것이 앱에 실립니다. 지우거나 커밋한 뒤 다시 실행하세요(!!는 .gitignore에 걸려 git status에 안 보이는 파일):" >&2
    sed 's/^/    /' <<<"$extra" >&2
    return 1
}
# <<< release gates

# >>> mode flags (2026-11-12 #228, 리뷰 build-release-docs-F-2: PACKAGE_ONLY=true 같은 오타가 설치(sudo) 경로로 갔다)
for mode_flag in PACKAGE_ONLY ZIP_ONLY; do
    case "${!mode_flag:-0}" in
        0|1) ;;
        *) echo "$mode_flag must be 0 or 1." >&2; exit 2 ;;
    esac
done
# <<< mode flags

# >>> test-only switch (2026-12-30 #313): ZIP 관문을 느슨하게 하는 시험용 값이 셸에 남은 채로는 배포하지 않는다.
if [[ -n "${UPDATE_ZIP_CHECK_FLAGS:-}" ]]; then
    echo "UPDATE_ZIP_CHECK_FLAGS is only for scripts/test_update_zip_rules.py. Unset it and run again." >&2
    exit 2
fi
# <<< test-only switch

case "${LOCAL_BUILD_ONLY:-0}" in
    0) ;;
    1)
        if [[ "${CANDIDATE_ONLY:-0}" != "0" || "${PACKAGE_ONLY:-0}" != "0" || "${ZIP_ONLY:-0}" != "0" ]]; then
            echo "LOCAL_BUILD_ONLY cannot be combined with package/candidate modes." >&2
            exit 2
        fi
        ;;
    *) echo "LOCAL_BUILD_ONLY must be 0 or 1." >&2; exit 2 ;;
esac

case "${CANDIDATE_ONLY:-0}" in
    0) ;;
    1) export PACKAGE_ONLY=1 ;;
    *) echo "CANDIDATE_ONLY must be 0 or 1." >&2; exit 2 ;;
esac
# 2026-11-12 (#228): 예전 조건 `${PACKAGE_ONLY:-${ZIP_ONLY:-0}}`은 PACKAGE_ONLY=0 ZIP_ONLY=1이면 설치 경로로 갔다 — 둘 중 하나라도 1이면 포장만.
PACKAGE_MODE=0
if [[ "${PACKAGE_ONLY:-0}" == "1" || "${ZIP_ONLY:-0}" == "1" ]]; then PACKAGE_MODE=1; fi
# 2026-12-30 (#313): 내부 후보도 로컬 빌드도 아니면 정식 배포다(아래 버전 판정과 같은 기준). 정식은 커밋한 그대로를 빈 폴더에서 빌드한다.
OFFICIAL_BUILD=1
if [[ "${CANDIDATE_ONLY:-0}" == "1" || "${LOCAL_BUILD_ONLY:-0}" == "1" ]]; then OFFICIAL_BUILD=0; fi

TARGET="${1:-}"
if [[ -z "$TARGET" ]]; then
    echo "Usage: $0 <Target>  (release: HaneulKeyboard / IME-only dev-test: ALLOW_IME_TARGET=1 + target)"
    exit 2
fi

# (review0706 P2-1) 배포 정본은 항상 HaneulKeyboard(메인 앱)다 — IME
# (HaneulKeyboardIM) 단독 zip/설치본이 실수로 배포되면 아이콘·온보딩·설정·
# 제거 UX가 빠진 반쪽 배포물이 된다(과거 실제 발생, CLAUDE.md 참고). IME
# 단독 빌드는 개발/디버깅 용도로만 허용하고 명시 플래그 없이는 막는다.
if [[ "$TARGET" != "HaneulKeyboard" && "${ALLOW_IME_TARGET:-0}" != "1" ]]; then
    echo "✗ '$TARGET'은 배포 정본이 아닙니다 — 배포는 HaneulKeyboard만 쓰세요." >&2
    echo "  IME 단독 빌드가 정말 필요하면(개발/테스트 전용) ALLOW_IME_TARGET=1을 붙여 재실행하세요." >&2
    exit 2
fi
if [[ "$TARGET" != "HaneulKeyboard" ]]; then
    echo "⚠️  '$TARGET' 단독 빌드 — 테스트/개발 전용입니다. 이 산출물을 배포하지 마세요."
    echo
fi

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
NOTARY_PROFILE="haneul-notary"
DEVID_CERT_PATTERN="Developer ID Application: Hyunjin Cho"
# 2026-09-21 (#52): 설치 후 재등록(8.)·비정본 해제(8.5)·빌드 산출물 해제(unregister_build_products)가 같이 쓴다.
LSREG=/System/Library/Frameworks/CoreServices.framework/Versions/Current/Frameworks/LaunchServices.framework/Versions/Current/Support/lsregister
ZIP_VERIFY_EXTRACT_ROOT=""
PACKAGE_STAGE=""

cleanup_zip_verify_extract_root() {
    if [[ -n "${ZIP_VERIFY_EXTRACT_ROOT:-}" ]]; then
        rm -rf "$ZIP_VERIFY_EXTRACT_ROOT"
        ZIP_VERIFY_EXTRACT_ROOT=""
    fi
}

cleanup_package_stage() {
    cleanup_zip_verify_extract_root
    if [[ -n "${PACKAGE_STAGE:-}" ]]; then rm -rf "$PACKAGE_STAGE"; fi
}
trap cleanup_package_stage EXIT

# Main app vs IME bundle install destinations differ.
# - HaneulKeyboard (GUI menu-bar app): /Applications — required for stable
#   SMAppService.mainApp registration (login-at-start needs a known location).
# - *IM (input method bundles): /Library/Input Methods — where macOS TIS daemon
#   enumerates from.
case "$TARGET" in
    HaneulKeyboard) INSTALL_DIR="/Applications"; IS_MAIN_APP=1 ;;
    *)              INSTALL_DIR="/Library/Input Methods"; IS_MAIN_APP=0 ;;
esac

require_path() {
    local path="$1"
    local label="$2"
    if [[ ! -e "$path" ]]; then
        echo "  ✗ Missing $label: $path" >&2
        exit 1
    fi
}

verify_universal_binary() {
    local binary_path="$1"
    local label="$2"
    require_path "$binary_path" "$label"
    local archs
    archs=$(lipo -archs "$binary_path" 2>/dev/null || true)
    if [[ "$archs" != *"arm64"* || "$archs" != *"x86_64"* ]]; then
        echo "  ✗ $label is not universal (found: ${archs:-unknown})" >&2
        exit 1
    fi
    echo "  ✓ $label universal: $archs"
}

verify_codesign_bundle() {
    local app_path="$1"
    local label="$2"
    require_path "$app_path" "$label"
    if codesign --verify --strict --verbose=2 "$app_path" 2>&1 | sed 's/^/  /'; then
        echo "  ✓ $label codesign verified"
    else
        echo "  ✗ $label codesign verification failed" >&2
        exit 1
    fi
}

verify_gatekeeper_bundle() {
    local app_path="$1"
    local label="$2"
    require_path "$app_path" "$label"
    if spctl --assess --type execute --verbose "$app_path" 2>&1 | sed 's/^/  /'; then
        echo "  ✓ $label Gatekeeper accepts"
    else
        echo "  ✗ $label Gatekeeper rejects" >&2
        exit 1
    fi
}

verify_notice_resources() {
    local app_path="$1"
    local label="$2"
    python3 "$PROJECT_ROOT/scripts/verify_license_resources.py" "$app_path"
    echo "  ✓ $label includes current LICENSE + NOTICE + ACKNOWLEDGEMENTS.md + legacy MIT (and IME dictionaries)"
}

verify_embedded_helper_bundle() {
    local parent_app="$1"
    local label_prefix="$2"
    local helper_app="$parent_app/Contents/Helpers/HaneulKeyboardIM.app"
    local helper_exec="$helper_app/Contents/MacOS/HaneulKeyboardIM"
    if [[ ! -d "$helper_app" ]]; then
        if [[ "$IS_MAIN_APP" == "1" ]]; then
            echo "  ✗ Missing $label_prefix embedded helper: $helper_app" >&2
            exit 1
        fi
        return 0
    fi
    verify_universal_binary "$helper_exec" "$label_prefix embedded helper executable"
    verify_codesign_bundle "$helper_app" "$label_prefix embedded helper"
}

verify_release_artifacts() {
    local app_path="$1"
    local main_exec="$app_path/Contents/MacOS/$TARGET"
    echo "→ Universal binary gate"
    verify_universal_binary "$main_exec" "$TARGET executable"
    verify_embedded_helper_bundle "$app_path" "$TARGET"
    echo
}

# 앱 안 업데이트가 이 ZIP을 받아들일지 두 번 본다.
# 2026-11-13 (#226, 좁은 재검토 install P3-5): 이미 깔린 앱이 거부할 ZIP은 빌드에서 멈춘다.
# 2026-12-30 (#305): 2026.11.17까지의 앱은 얼려 둔 옛 규칙(scripts/legacy_update_rules.swift)으로, 그 뒤의 앱은 앱에 든 것과 같은
# 커밋의 onepercent-check로 본다. 옵션은 Sources/Update/HaneulUpdate.swift의 설정과 같은 값이다(Tests/HaneulUpdateTests.swift가 대조한다).
verify_update_zip_format() {
    local zip_path="$1"
    local work rc=0
    work="$(mktemp -d "/tmp/${TARGET}.zipformat.XXXXXX")"
    echo "→ In-app updater archive check"
    update_zip_checks "$zip_path" "$work" || rc=1
    rm -rf "$work"
    if [[ $rc -ne 0 ]]; then exit 1; fi
}

# >>> update zip checks (2026-12-30 #305 — scripts/test_update_zip_rules.py가 이 구간을 떼어 시험한다)
update_zip_checks() {   # $1 = HaneulKeyboard_<버전>.zip, $2 = 작업 폴더. UPDATE_ZIP_CHECK_FLAGS는 시험에서만 쓴다.
    local zip_path="$1" work="$2" name previous
    if ! xcrun swiftc -parse-as-library -target "$(uname -m)-apple-macos14.0" -module-cache-path "$work/module-cache" \
        "$PROJECT_ROOT/scripts/legacy_update_rules.swift" "$PROJECT_ROOT/scripts/check_update_zip.swift" \
        -o "$work/check_update_zip" >"$work/compile.log" 2>&1; then
        echo "  ✗ could not build scripts/check_update_zip.swift:"
        sed 's/^/    /' "$work/compile.log" | head -20
        return 1
    fi
    "$work/check_update_zip" "$zip_path" || return 1

    local module="$work/onepercent"
    if ! { bash "$PROJECT_ROOT/scripts/onepercent_module.sh" "$module" \
        && xcrun swiftc -swift-version 6 -target "$(uname -m)-apple-macos14.0" -module-cache-path "$work/module-cache" \
            -I "$module" -L "$module" -lOnePercent "$module/source/Sources/onepercent-check/main.swift" -o "$module/onepercent-check"; } \
        >"$work/compile.log" 2>&1; then
        echo "  ✗ could not build onepercent-check:"
        sed 's/^/    /' "$work/compile.log" | head -20
        return 1
    fi
    name="$(basename "$zip_path" .zip)"
    local options=(--zip "$zip_path" --tag "${name#HaneulKeyboard_}" --repository Hyunjin-Cho/HaneulKeyboard --team 6RH6FXY82P
        --bundle-id com.hyunjincho.haneulkeyboard --app-name HaneulKeyboard --scheme calendar --suffix-key HaneulReleaseSuffix
        --max-asset-mb 200 --max-metadata-kb 2048 --max-entries 2000 --max-unpacked-mb 512 --unpack-seconds 120)
    if release_version_ok "${name#HaneulKeyboard_}"; then
        previous="$(latest_public_release "$PROJECT_ROOT")" || { echo "  ✗ 원격(origin)의 공개 릴리스 태그를 읽지 못했습니다"; return 1; }
        options+=(--previous-version "${previous% *}" --previous-build "$(public_release_build "$PROJECT_ROOT" "${previous#* }")")
    fi
    "$module/onepercent-check" "${options[@]}" ${UPDATE_ZIP_CHECK_FLAGS:-} 2>&1 | sed 's/^/  /'
    return "${PIPESTATUS[0]}"
}
# <<< update zip checks

verify_final_zip_payload() {
    local zip_path="$1"
    local label="$2"
    # 앱 안 업데이트가 받는 것은 메인 앱 ZIP뿐이다(입력기 단독 개발 타깃은 업데이트 대상이 아니다).
    if [[ "$TARGET" == "HaneulKeyboard" ]]; then verify_update_zip_format "$zip_path"; fi
    cleanup_zip_verify_extract_root
    ZIP_VERIFY_EXTRACT_ROOT="$(mktemp -d "/tmp/${TARGET}.zipcheck.XXXXXX")"
    echo "→ Verify extracted $label"
    ditto -x -k "$zip_path" "$ZIP_VERIFY_EXTRACT_ROOT"
    # 앱 안 업데이트처럼 풀린 맨 위가 앱 폴더 하나인지 본다.
    local top_level
    top_level="$(ls -A "$ZIP_VERIFY_EXTRACT_ROOT")"
    if [[ "$top_level" != "$TARGET.app" ]]; then
        echo "  ✗ $label: extracted top level must be exactly $TARGET.app (found: $(printf '%s' "$top_level" | tr '\n' ' '))"
        cleanup_zip_verify_extract_root
        exit 1
    fi
    local extracted_app="$ZIP_VERIFY_EXTRACT_ROOT/$TARGET.app"
    require_path "$extracted_app" "$label app bundle"
    verify_codesign_bundle "$extracted_app" "$label app"
    verify_gatekeeper_bundle "$extracted_app" "$label app"
    verify_embedded_helper_bundle "$extracted_app" "$label app"
    verify_notice_resources "$extracted_app" "$label app"
    cleanup_zip_verify_extract_root
    echo
}

# 2026-09-21 (#52): xcodebuild가 끝나면 .build/DerivedData/Build/Products/Release/ 산출물
# (HaneulKeyboard.app · 그 안의 Contents/Helpers/HaneulKeyboardIM.app · 단독 HaneulKeyboardIM.app)이
# LaunchServices에 다시 등록돼 있는 것이 실측됐다(2026-09-20 Mac Studio). 그대로 두면
#   - IME가 메인 앱 후보를 LaunchServices(urlsForApplications)에서도 찾으므로 개발 머신에서는
#     앱을 휴지통에 버려도 산출물이 "살아 있는 복사본"으로 세어져 #32 자기 정리가 절대 발동하지
#     않고(리뷰 F-4), postinstall_probe.sh 4번이 ✗가 된다.
#   - 입력 소스 목록에 같은 이름이 줄줄이 생긴다(2026-06-06 학습).
# 그래서 ZIP_ONLY 경로와 설치 경로가 둘 다 마지막에 이 함수를 지나 "등록만" 뺀다 — 파일은 그대로
# 두어 다음 빌드에 쓰인다. (8.5는 설치 경로 전용 dedup이라 ZIP_ONLY 경로를 못 덮는다.)
# ⚠️ macOS 27부터 lsregister -u 는 미등록·부재 경로에 exit 1("failed to scan … -10814")을 낸다
# (2026-09-21 실측). "등록이 없음"은 원하는 상태이므로 비-0이어도 스크립트를 실패시키지 않고
# 결과만 한 줄씩 출력한다.
unregister_build_products() {
    local products_dir="$DERIVED/Build/Products/Release"
    local product
    echo "→ Unregister build products from LaunchServices (files are kept)"
    for product in \
        "$products_dir/HaneulKeyboard.app" \
        "$products_dir/HaneulKeyboard.app/Contents/Helpers/HaneulKeyboardIM.app" \
        "$products_dir/HaneulKeyboardIM.app"; do
        if "$LSREG" -u "$product" >/dev/null 2>&1; then
            echo "  ✓ unregistered: $product"
        else
            echo "  - not registered (or absent): $product"
        fi
    done
    echo
}

cd "$PROJECT_ROOT"

echo "════════════════════════════════════════════"
if [[ "${LOCAL_BUILD_ONLY:-0}" == "1" ]]; then
    echo "  Local signed build only: $TARGET (no notarization or install)"
else
    echo "  Build + Notarize + Install: $TARGET"
fi
echo "  Project: $PROJECT_ROOT"
echo "════════════════════════════════════════════"
echo

# ─── 1. Pre-flight checks ───────────────────────────
echo "→ Pre-flight"
command -v xcodegen >/dev/null || { echo "  ✗ xcodegen not installed (brew install xcodegen)"; exit 1; }
command -v xcodebuild >/dev/null || { echo "  ✗ xcodebuild not found"; exit 1; }
if [[ "$OFFICIAL_BUILD" == "1" ]]; then
    app_sources_are_committed "$PROJECT_ROOT" || exit 1
    echo "  ✓ App sources match commit $(git -C "$PROJECT_ROOT" rev-parse --short HEAD)"
fi
if [[ "$IS_MAIN_APP" == "1" && "${LOCAL_BUILD_ONLY:-0}" != "1" ]]; then bash scripts/package_dmg.sh --check-tools; fi

if ! security find-identity -p codesigning -v | grep -q "$DEVID_CERT_PATTERN"; then
    echo "  ✗ Developer ID Application cert missing in keychain ($DEVID_CERT_PATTERN)"
    echo "    This script must run on the Mac Studio where the cert is provisioned."
    exit 1
fi

if [[ "${LOCAL_BUILD_ONLY:-0}" != "1" ]]; then
    # 2026-11-13: 예전엔 어떤 실패든 "프로필 없음"이라고만 했다 — 실제로는 애플 계약 만료(HTTP 403)였다. notarytool의 말을 그대로 보여 준다.
    if ! notary_check=$(xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" 2>&1); then
        echo "  ✗ notarytool could not use keychain profile '$NOTARY_PROFILE':"
        printf '%s\n' "$notary_check" | head -5 | sed 's/^/    /'
        if grep -q "403" <<<"$notary_check"; then
            echo "    → Apple refused the request. Sign in at developer.apple.com/account and accept the pending agreement, then re-run."
        else
            echo "    If the profile is gone, re-create it: xcrun notarytool store-credentials \"$NOTARY_PROFILE\" --apple-id <email> --team-id 6RH6FXY82P"
        fi
        exit 1
    fi
fi
echo "  ✓ Toolchain + credentials OK"
echo

# ─── 2. xcodegen + build ────────────────────────────
echo "→ xcodegen generate"
xcodegen generate >/dev/null
echo

echo "→ xcodebuild Release ($TARGET)"
# (H-05) 결정적 산출물 경로 — 고정 -derivedDataPath를 써서 빌드와 설치가
# 정확히 같은 산출물을 가리키게 한다. 예전엔 DerivedData*를 와일드카드로
# 뒤져 `head -1`로 첫 결과를 골라, 옛 산출물(.noindex·다른 프로젝트 해시)이
# 섞이면 "방금 빌드"가 아닌 걸 notarize/install할 수 있었다.
DERIVED="$PROJECT_ROOT/.build/DerivedData"
if [[ "${CANDIDATE_ONLY:-0}" == "1" ]]; then DERIVED="$PROJECT_ROOT/.build/DerivedData-Candidate"; fi
if [[ "${LOCAL_BUILD_ONLY:-0}" == "1" ]]; then DERIVED="$PROJECT_ROOT/.build/DerivedData-Local"; fi
# 2026-12-30 (#313): Xcode는 이 폴더에 남은 패키지 사본(SourcePackages)을 다시 쓰고, 그 안의 파일이 고정한 커밋과 같은지는 보지 않는다.
if [[ "$OFFICIAL_BUILD" == "1" ]]; then rm -rf "$DERIVED"; fi
xcodebuild -scheme "$TARGET" -configuration Release -derivedDataPath "$DERIVED" -quiet build ARCHS='arm64 x86_64' ONLY_ACTIVE_ARCH=NO
echo "  ✓ Build succeeded"
echo

RELEASE_APP="$DERIVED/Build/Products/Release/$TARGET.app"
if [[ ! -d "$RELEASE_APP" ]]; then
    echo "  ✗ Could not locate $TARGET.app at $RELEASE_APP"
    exit 1
fi
echo "  → $RELEASE_APP"
echo

verify_release_artifacts "$RELEASE_APP"

if [[ "${LOCAL_BUILD_ONLY:-0}" == "1" ]]; then
    verify_codesign_bundle "$RELEASE_APP" "$TARGET local build"
    verify_notice_resources "$RELEASE_APP" "$TARGET local build"
    if [[ "$IS_MAIN_APP" == "1" ]]; then
        verify_notice_resources "$RELEASE_APP/Contents/Helpers/HaneulKeyboardIM.app" "local embedded helper"
    fi
    unregister_build_products
    echo "✓ Local signed build ready: $RELEASE_APP"
    echo "  Not notarized. No package, upload, or installation was performed."
    exit 0
fi

# >>> version gate (2026-12-30 #284 — scripts/test_build_release_gates.py가 이 구간을 가짜 defaults로 돌린다)
# 같은 공개 이름의 기존 결과물은 덮어쓰지 않는다. 후보는 별도 빌드/경로에서 만든다.
VERSION=$(defaults read "$RELEASE_APP/Contents/Info.plist" CFBundleShortVersionString)
RELEASE_SUFFIX=$(defaults read "$RELEASE_APP/Contents/Info.plist" HaneulReleaseSuffix 2>/dev/null || true)
# 2026-11-04 (#131): 핫픽스는 번호를 붙인다 — _hotfix1 ~ _hotfix999(앞자리 0 없음). 맨 _hotfix는 받지 않는다.
if [[ "$RELEASE_SUFFIX" != "" && ! "$RELEASE_SUFFIX" =~ ^_hotfix[1-9][0-9]{0,2}$ ]]; then
    echo "✗ Invalid release suffix: $RELEASE_SUFFIX" >&2
    exit 1
fi
VERSION="${VERSION}${RELEASE_SUFFIX}"
PACKAGE_OUTPUT_DIR="$PROJECT_ROOT"
if [[ "${CANDIDATE_ONLY:-0}" == "1" ]]; then
    BUILD_NUMBER=$(defaults read "$RELEASE_APP/Contents/Info.plist" CFBundleVersion)
    # 내부 후보 2칸(2026.9) 또는 0을 채운 날짜 3칸(2026.11.04, 핫픽스 _hotfixN) — 2026-11-04 (#131)
    [[ ( "$VERSION" =~ ^[0-9]{4}\.[0-9]{1,2}$ || "$VERSION" =~ ^[0-9]{4}\.[0-9]{2}\.[0-9]{2}(_hotfix[1-9][0-9]{0,2})?$ ) && "$BUILD_NUMBER" =~ ^[0-9]+$ ]] || {
        echo "✗ Invalid candidate version/build." >&2; exit 1;
    }
    PACKAGE_OUTPUT_DIR="$PROJECT_ROOT/.build/candidates/${VERSION}-b${BUILD_NUMBER}"
else
    # 2026-11-12 (#228, 리뷰 build-release-docs-F-1): 정식 배포 이름은 되돌릴 수 없다(같은 번호 재게시 금지) — 서명·공증 전에 막는다.
    release_version_ok "$VERSION" || {
        echo "✗ 정식 배포 버전은 0을 채운 실제 날짜 YYYY.MM.DD(핫픽스는 _hotfix1~)여야 합니다: '$VERSION'." >&2
        echo "  내부 후보(예: 2026.9)는 CANDIDATE_ONLY=1로 만드세요. project.yml의 MARKETING_VERSION·HANEUL_RELEASE_SUFFIX를 확인하세요." >&2
        exit 1
    }
    TODAY=$(/bin/date "+%Y.%m.%d")
    release_date_not_future "$VERSION" "$TODAY" || {
        echo "✗ 버전 날짜가 오늘(${TODAY})보다 뒤입니다: ${VERSION} — 그대로 공개하면 그날까지 새 판을 낼 수 없습니다. MARKETING_VERSION을 실제 배포 날짜로 고치세요." >&2
        echo "  미리 만들어 볼 때는 CANDIDATE_ONLY=1을 쓰고, 정식판은 배포하는 날 만드세요." >&2
        exit 1
    }
    BUILD_NUMBER=$(defaults read "$RELEASE_APP/Contents/Info.plist" CFBundleVersion)
    release_follows_public "$VERSION" "$BUILD_NUMBER" "$PROJECT_ROOT" || exit 1
fi
# <<< version gate
FINAL_ZIP="$PACKAGE_OUTPUT_DIR/${TARGET}_${VERSION}.zip"
FINAL_DMG="$PACKAGE_OUTPUT_DIR/${TARGET}_${VERSION}.dmg"
if [[ -e "$FINAL_ZIP" || ( "$IS_MAIN_APP" == "1" && -e "$FINAL_DMG" ) ]]; then
    echo "✗ Existing package for $VERSION; nothing overwritten. Confirm the release date/version first." >&2
    exit 1
fi
mkdir -p "$PROJECT_ROOT/.build"
mkdir -p "$PACKAGE_OUTPUT_DIR"
PACKAGE_STAGE=$(mktemp -d "$PROJECT_ROOT/.build/package.XXXXXX")

# ─── 3. Verify signing ──────────────────────────────
echo "→ Signing summary"
codesign -dvv "$RELEASE_APP" 2>&1 | grep -E "Authority|TeamIdentifier|Identifier|Sealed" | sed 's/^/  /'
echo

# ─── 4. Notarize ────────────────────────────────────
echo "→ Notarize (zip → submit --wait)"
ZIP="$PACKAGE_STAGE/notarization-upload.zip"
ditto -c -k --keepParent "$RELEASE_APP" "$ZIP"
notary_submit "$ZIP" "App" || exit 1
echo "  ✓ Accepted"
echo

# ─── 5. Staple ──────────────────────────────────────
echo "→ Staple notarization ticket"
xcrun stapler staple "$RELEASE_APP" | sed 's/^/  /'
echo

echo "→ Codesign gate after staple"
verify_codesign_bundle "$RELEASE_APP" "$TARGET app"
verify_embedded_helper_bundle "$RELEASE_APP" "$TARGET app"
echo

OUT="$PACKAGE_STAGE/${TARGET}_${VERSION}.zip"
echo "→ Package final distribution zip"
# 2026-12-30 (#305): 확장 속성은 `._` 파일로 들어가 항목만 늘리고, unzip으로 풀면 서명이 깨진다.
ditto -c -k --norsrc --keepParent "$RELEASE_APP" "$OUT"
echo "  ✓ Final zip created: $OUT"
echo

verify_final_zip_payload "$OUT" "final distribution zip"

# ─── 6. Gatekeeper check ────────────────────────────
echo "→ Gatekeeper assessment"
verify_gatekeeper_bundle "$RELEASE_APP" "$TARGET app"
echo

# ─── 6.25 First-install DMG (updater keeps using the ZIP above) ───
if [[ "$IS_MAIN_APP" == "1" ]]; then
    STAGED_DMG="$PACKAGE_STAGE/${TARGET}_${VERSION}.dmg"
    echo "→ Package Finder drag installer"
    bash scripts/package_dmg.sh "$RELEASE_APP" "$STAGED_DMG"
    codesign --force --timestamp --sign "$DEVID_CERT_PATTERN" "$STAGED_DMG"
    codesign --verify --strict "$STAGED_DMG"
    echo "→ Notarize DMG"
    notary_submit "$STAGED_DMG" "DMG" || { echo "✗ Packages remain unpublished." >&2; exit 1; }
    xcrun stapler staple "$STAGED_DMG"
    xcrun stapler validate "$STAGED_DMG"
    codesign --verify --strict "$STAGED_DMG"
    spctl --assess --type open --context context:primary-signature "$STAGED_DMG"
    DMGBUILD_TOOL="${DMGBUILD:-$PROJECT_ROOT/.tools/dmg/bin/dmgbuild}"
    "${DMGBUILD_PY:-${DMGBUILD_TOOL%/*}/python}" scripts/verify_dmg.py "$STAGED_DMG" "$RELEASE_APP"
fi

# 둘 다 검증한 뒤에만 설치용 DMG와 업데이트용 ZIP를 공개/후보 출력 경로에 내놓는다.
mv -n "$OUT" "$FINAL_ZIP"
[[ ! -e "$OUT" ]] || { echo "✗ ZIP appeared during packaging; nothing overwritten." >&2; exit 1; }
OUT="$FINAL_ZIP"
if [[ "$IS_MAIN_APP" == "1" ]]; then
    mv -n "$STAGED_DMG" "$FINAL_DMG"
    [[ ! -e "$STAGED_DMG" ]] || { echo "✗ DMG appeared during packaging; nothing overwritten." >&2; exit 1; }
    (cd "$PACKAGE_OUTPUT_DIR" && shasum -a 256 "$(basename "$FINAL_DMG")" > "$(basename "$FINAL_DMG").sha256")
    echo "  ✓ First-install DMG: $FINAL_DMG"
fi
(cd "$PACKAGE_OUTPUT_DIR" && shasum -a 256 "$(basename "$OUT")" > "$(basename "$OUT").sha256")

# ─── 6.5 PACKAGE_ONLY (legacy ZIP_ONLY): 배포 파일만 생성, 설치하지 않는다 ───
# 설치(sudo)는 건너뛴다 — 자격(notarytool profile)은 있으나 sudo 비번을
# 비대화형으로 넣을 수 없는 환경이나, 배포용 산출물만 필요할 때 쓴다.
# 결과물은 같은 공개 이름의 .dmg(첫 설치)와 .zip(앱 안 업데이트)다.
if [[ "$PACKAGE_MODE" == "1" ]]; then
    unregister_build_products   # 2026-09-21 (#52): 설치를 건너뛰어도 산출물 등록은 뺀다
    echo "════════════════════════════════════════════"
    if [[ "${CANDIDATE_ONLY:-0}" == "1" ]]; then
        echo "  ✅ 서명·공증·검증을 통과한 설치 테스트 후보 생성 (설치 skip)"
    else
        echo "  ✅ 서명·공증·검증을 통과한 배포 파일 생성 (설치 skip)"
    fi
    echo "  → $OUT"
    if [[ "$IS_MAIN_APP" == "1" ]]; then echo "  → $FINAL_DMG"; fi
    echo "════════════════════════════════════════════"
    exit 0
fi

# ─── 7. Stop any running instance ───────────────────
echo "→ Stop running $TARGET instance (if any)"
killall "$TARGET" 2>/dev/null && echo "  ✓ Stopped" || echo "  (none running)"
echo

# ─── 8. Install system-wide ─────────────────────────
INSTALL_PATH="$INSTALL_DIR/$TARGET.app"
STAGING_PATH="$INSTALL_DIR/.$TARGET.app.staging.$$"
echo "→ Install to $INSTALL_PATH (sudo)"
BAK=""
BAK_DIR=""
# (M-06) 정본 경로에 직접 복사하지 않는다. 같은 부모의 staging에 완전히
# 복사하고 검증한 뒤 rename해야, cp 실패 시 반쪽 앱이 정본으로 남지 않는다.
rollback_install() {
    local rc=$?
    trap - ERR
    echo "  ⚠ 설치 실패(rc=$rc) — partial 설치 제거" >&2
    sudo rm -rf "$STAGING_PATH" 2>/dev/null || true
    # (review-0712 P2-4) 정본은 "우리가 백업으로 치워둔 경우"에만 손댄다.
    # 백업 전 단계(staging 복사·검증)에서 실패했다면 기존 설치가 그대로
    # 멀쩡히 자리에 있으므로 지우면 안 된다.
    if [[ -n "$BAK" && -e "$BAK" ]]; then
        sudo rm -rf "$INSTALL_PATH" 2>/dev/null || true
        echo "  → 백업 복원: $BAK → $INSTALL_PATH" >&2
        sudo mv "$BAK" "$INSTALL_PATH" 2>/dev/null || true
    fi
    if [[ -n "$BAK_DIR" ]]; then rmdir "$BAK_DIR" 2>/dev/null || true; fi   # 비었을 때만 지워진다 — 못 되돌린 백업은 남는다
    return "$rc"
}
trap rollback_install ERR

# (review-0712 P2-4) staging 복사·검증을 "기존 설치를 치우기 전에" 끝낸다.
# 예전엔 정본을 먼저 /tmp로 옮긴 뒤 복사해서, cp·검증 도중 강제 종료나 전원
# 차단이 나면 정본 경로가 통째로 빈 채 남았다(IME가 사라짐). 이제 교체 직전
# 순간까지 기존 설치가 자리를 지킨다.
sudo rm -rf "$STAGING_PATH"
sudo cp -R "$RELEASE_APP" "$STAGING_PATH"
(
    verify_codesign_bundle "$STAGING_PATH" "$TARGET staged app"
    verify_embedded_helper_bundle "$STAGING_PATH" "$TARGET staged app"
    verify_notice_resources "$STAGING_PATH" "$TARGET staged app"
)
# #95: validate the existing product immediately before backup, not only the
# incoming staging bundle. An unknown app, broken link, or unreadable signature
# must stay untouched; rollback only removes our staging directory in this case.
if [[ "$IS_MAIN_APP" == "1" ]]; then
    EXPECTED_INSTALL_ID="com.hyunjincho.haneulkeyboard"
else
    EXPECTED_INSTALL_ID="com.hyunjincho.inputmethod.haneul"
fi
python3 "$PROJECT_ROOT/scripts/verify_install_destination.py" \
    "$INSTALL_PATH" "$STAGING_PATH" "$EXPECTED_INSTALL_ID"
if [[ -e "$INSTALL_PATH" || -L "$INSTALL_PATH" ]]; then
    # 백업은 반드시 Input Methods/Applications 폴더 "밖"(/tmp)으로 —
    # 같은 폴더의 .bak은 TIS/Spotlight가 또 하나의 앱으로 집어서
    # 유령 항목을 만든다(2026-06-06). /tmp는 재부팅 시 자동 청소.
    # 2026-12-30 (#313): 뻔한 이름(예전엔 프로세스 번호)은 다른 계정이 먼저 만들어 둘 수 있다 — 나만 쓰는 새 폴더 안에 둔다.
    BAK_DIR="$(mktemp -d "/tmp/$TARGET.app.bak.XXXXXX")"
    BAK="$BAK_DIR/$TARGET.app"
    echo "  → backing up existing → $BAK"
    sudo mv "$INSTALL_PATH" "$BAK"
fi
sudo mv "$STAGING_PATH" "$INSTALL_PATH"
echo "  ✓ Staged, verified, and atomically installed"
echo

echo "→ Re-register with LaunchServices (system domain)"
sudo "$LSREG" -f -R -trusted -domain system "$INSTALL_PATH"
echo "  ✓ Registered"
echo

# ─── 8.5 Dedup: 비정본 복사본 등록 해제 ──────────────
# 정본(/Library/Input Methods, /Applications) 외의 IME 복사본이
# LaunchServices에 등록돼 있으면 입력 소스 목록에 같은 이름이 줄줄이
# 생긴다(2026-06-06 학습: DerivedData 산출물, 임베드 복사본, user 도메인
# 이중 설치가 원인). 설치 때마다 자동 정리한다. 파일은 건드리지 않고
# 등록(DB)만 뺀다 — DerivedData 산출물은 다음 빌드에 그대로 쓰인다.
echo "→ Dedup: unregister non-canonical copies"
"$LSREG" -u "$RELEASE_APP" >/dev/null 2>&1 || true
"$LSREG" -u "$RELEASE_APP/Contents/Helpers/HaneulKeyboardIM.app" >/dev/null 2>&1 || true
"$LSREG" -u "$INSTALL_PATH/Contents/Helpers/HaneulKeyboardIM.app" >/dev/null 2>&1 || true
"$LSREG" -u "$HOME/Library/Input Methods/HaneulKeyboardIM.app" >/dev/null 2>&1 || true
echo "  ✓ Deduped (canonical registrations only)"
echo

# 설치와 등록이 모두 끝났으므로 이후 오류는 설치 rollback 대상이 아니다.
trap - ERR
if [[ -n "$BAK" ]]; then
    sudo rm -rf "$BAK_DIR"
    BAK=""
fi

# ─── 9. Launch the app ──────────────────────────────
if [[ "$IS_MAIN_APP" == "1" ]]; then
    echo "→ Launch main app via /usr/bin/open (GUI context for menu-bar icon + SMAppService)"
    open "$INSTALL_PATH"
    sleep 2
    if pgrep -x "$TARGET" >/dev/null; then
        echo "  ✓ Running (pid $(pgrep -x "$TARGET"))"
    else
        echo "  ⚠ Process not running — check Console for crash logs"
    fi
else
    echo "→ Launch $TARGET to register mach service"
    "$INSTALL_PATH/Contents/MacOS/$TARGET" &
    sleep 2
    if pgrep -x "$TARGET" >/dev/null; then
        echo "  ✓ Running (pid $(pgrep -x "$TARGET"))"
    else
        echo "  ⚠ Process not running — check Console for crash logs"
    fi
fi
echo

# ─── 10. TIS verify (optional script) ───────────────
# (review-0712 P2-3) 예전엔 /tmp/tis_verify.swift를 검증 없이 실행했다. /tmp는
# 누구나 파일을 만들 수 있어(sticky bit는 "남의 파일 삭제"만 막는다) 다른
# 프로세스가 심어둔 Swift 코드를 이 스크립트 권한으로 돌려줄 수 있었다.
# 이제 저장소 안의 스크립트만 실행한다 — 없으면 조용히 건너뛴다.
TIS_VERIFY="$PROJECT_ROOT/scripts/tis_verify.swift"
if [[ -f "$TIS_VERIFY" ]]; then
    echo "→ TIS verification via $TIS_VERIFY"
    swift "$TIS_VERIFY" "$TARGET" 2>&1 | sed 's/^/  /' || true
    echo
fi

# ─── 10.5 Unregister build products (#52) ───────────
# 2026-09-21: 8.5가 RELEASE_APP·임베드 IME는 이미 뺐지만, 단독 HaneulKeyboardIM.app은 안 뺐고
# ZIP_ONLY 경로와 같은 한 곳을 지나게 하려고 여기서 한 번 더 훑는다(멱등).
unregister_build_products

# ─── 11. Next steps ─────────────────────────────────
if [[ "$IS_MAIN_APP" == "1" ]]; then
cat <<EOF

════════════════════════════════════════════
  ✅ Build + notarize + install complete: $TARGET
════════════════════════════════════════════

Next steps (manual):
  1. Look for the HaneulKeyboard icon in the menu bar (top-right).
  2. Open Settings to verify any new UI/behavior under test.
  3. For login-item changes: System Settings → 일반 → 로그인 항목
     should now list "HaneulKeyboard" if default-on registration
     succeeded.

EOF
else
LANG_CAT=""
case "$TARGET" in
    HaneulKeyboardIM) LANG_CAT="한국어 (Korean)" ;;
    Test1IM|Test2IM|Test3IM) LANG_CAT="그리스어 (Greek)" ;;
esac

cat <<EOF

════════════════════════════════════════════
  ✅ Build + notarize + install complete: $TARGET
════════════════════════════════════════════

Next steps (manual):
  1. Open: System Settings → Keyboard → Input Sources → "+"
  2. Find "$LANG_CAT" category (or other if custom target)
  3. Look for the target's display name in the list
  4. If visible → hypothesis confirmed
  5. Report back to the Claude session with the result

EOF
fi
