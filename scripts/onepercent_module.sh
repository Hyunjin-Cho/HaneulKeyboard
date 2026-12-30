#!/bin/bash
# 2026-12-30 (#305): 시험이 쓸 OnePercent를 project.yml에 고정한 바로 그 커밋의 소스로 만든다. 앱 빌드(Xcode)와는 상관없다.
#   bash scripts/onepercent_module.sh <출력 폴더> [Debug]
# 출력: OnePercent.swiftmodule · libOnePercent.a · OnePercent_OnePercent.bundle(문구) · COMMIT · source/(소스)
# 소스는 .build/onepercent.git(커밋되지 않음)에 받아 둔다. 처음 한 번과 커밋이 바뀐 뒤에만 GitHub에 접속한다.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${1:?usage: onepercent_module.sh <output folder> [Debug]}"
CONFIGURATION="${2:-Release}"
fail() { echo "FAIL: OnePercent — $1" >&2; exit 1; }

# packages: 아래 OnePercent 한 묶음만 읽는다.
pin() { awk -v key="$1:" '/^packages:/{p=1;next} /^[^ #]/{p=0} p&&/^  OnePercent:/{o=1;next} p&&/^  [^ #]/{o=0} p&&o&&$1==key{print $2}' "$ROOT/project.yml" | tr -d '"'; }
URL="$(pin url)"; COMMIT="$(pin revision)"
[[ "$URL" == https://github.com/* ]] || fail "project.yml에서 주소를 읽지 못함: '$URL'"
[[ "$COMMIT" =~ ^[0-9a-f]{40}$ ]] || fail "project.yml의 revision이 커밋 번호 40자리가 아님: '$COMMIT'"

STORE="$ROOT/.build/onepercent.git"
mkdir -p "$ROOT/.build" "$OUT"
# 같은 폴더에서 두 시험이 함께 받으면 서로 깨진다.
exec 8>"$ROOT/.build/onepercent.lock"
/usr/bin/lockf -s -t 300 8 || fail "다른 시험이 받는 중이라 5분을 기다려도 끝나지 않음"
[[ -d "$STORE" ]] || git init -q --bare "$STORE"
git -C "$STORE" cat-file -e "$COMMIT^{commit}" 2>/dev/null \
  || git -C "$STORE" fetch -q --depth 1 --no-tags "$URL" "$COMMIT" || fail "$URL 에서 $COMMIT 을 받지 못함(네트워크 확인)"
exec 8>&-

# 풀어 놓은 파일로 트리 번호를 다시 계산해, 고정한 커밋의 트리와 같은지 본다.
SOURCE="$OUT/source"
rm -rf "$SOURCE"; mkdir -p "$SOURCE"
index="$(mktemp -u "$OUT/index.XXXXXX")"
at() { GIT_INDEX_FILE="$index" git --git-dir="$STORE" --work-tree="$SOURCE" -c core.bare=false -c core.excludesFile=/dev/null -c core.autocrlf=false "$@"; }
at read-tree "$COMMIT"
(cd "$SOURCE" && at checkout-index -q -a)
rm -f "$index"
(cd "$SOURCE" && at add -A -f .)
actual="$(at write-tree)"; expected="$(git -C "$STORE" rev-parse "$COMMIT^{tree}")"
rm -f "$index"
[[ "$actual" == "$expected" ]] || fail "소스가 고정한 커밋과 다름: $actual (기대 $expected)"

flags=(-enable-testing -swift-version 6)
[[ "$CONFIGURATION" == Debug ]] && flags+=(-D DEBUG)
(cd "$OUT" && swiftc "${flags[@]}" -target "$(uname -m)-apple-macos14.0" -parse-as-library -module-name OnePercent -static -emit-library \
  -emit-module -emit-module-path "$OUT/OnePercent.swiftmodule" -module-cache-path "$OUT/module-cache" \
  "$SOURCE"/Sources/OnePercent/*.swift -o "$OUT/libOnePercent.a")
rm -rf "$OUT/OnePercent_OnePercent.bundle"
cp -R "$SOURCE/Sources/OnePercent/Resources" "$OUT/OnePercent_OnePercent.bundle"
echo "$COMMIT" > "$OUT/COMMIT"
