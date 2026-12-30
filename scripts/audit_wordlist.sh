#!/bin/bash
# 영어 사전 후보 검역(스윕) — 실제 IME 코드를 컴파일해 "이 단어를 넣으면
# 실제로 뭐가 새로 변환되나"를 답한다 (scripts/WordlistAudit.swift 참조).
#
# 사용법:
#   scripts/audit_wordlist.sh --candidates 후보.txt --role broad|curated \
#       [--out audit.csv] [--base p1,p2] [--curated-base p1] [--korean-dict 경로]
#   scripts/audit_wordlist.sh --reachability 단어목록.txt [--out reach.csv] [--compound on|off]
#   scripts/audit_wordlist.sh --smoke
#
# 예시:
#   # NGSL 후보를 curated 역할로 검역 (Tier A/B가 리뷰 대상)
#   scripts/audit_wordlist.sh --candidates ~/Downloads/HaneulDictSources/english_common.candidates.txt \
#       --role curated --out /tmp/common_audit.csv
#   # 인명 후보를 broad 역할로 검역 (all_jamo 플래그 = 기본 제외 대상)
#   scripts/audit_wordlist.sh --candidates ~/Downloads/HaneulDictSources/english_names.candidates.txt \
#       --role broad --out /tmp/names_audit.csv
#   # 영어 top-100 기능어의 도달성 표 (and-class 구멍 자동 탐지)
#   scripts/audit_wordlist.sh --reachability /tmp/top100.txt --out /tmp/reach.csv
#
# 기본 베이스 사전 = 배포본과 같은 구성 (2026-11-07 #175): 시스템 web2 + 번들 표(english_bundled.txt)
# + manifest의 curated 사전. 표가 manifest와 어긋나면 검역 전에 실패한다.
#
# 종료 코드 (2026-12-30 #284, 리뷰 49): 0 = 검역 완료(Tier A·B는 사람이 본다), 3 = CSV는 다 썼지만 Tier F(검역 실패)가 있다,
# 그 밖 = 도구 오류(한국어 보호 사전을 못 읽음 등 — 이때는 --out 파일을 건드리지 않는다). Tier의 뜻은 WordlistAudit.swift 머리말.
set -euo pipefail

cd "$(dirname "$0")/.."

CANDIDATES=""
ROLE=""
OUT=""
OUT_DIR="${TMPDIR:-/tmp}"; OUT_DIR="${OUT_DIR%/}"   # --out이 없을 때 쓸 곳. 2026-12-30 (#313): 다른 계정도 쓰는 /tmp 대신 내 임시 폴더
REACH_FILE=""
SMOKE=0
KOREAN_DICT="Resources/IM/korean_words.txt"
BASE=""
CURATED_BASE=""
TABLE_ARGS=()
COMPOUND="on" # InputInferencePolicy.dictionaryCompoundDefault와 같은 제품 기본값

while [[ $# -gt 0 ]]; do
  case "$1" in
    --candidates)   CANDIDATES="$2"; shift 2 ;;
    --role)         ROLE="$2"; shift 2 ;;
    --out)          OUT="$2"; shift 2 ;;
    --reachability) REACH_FILE="$2"; shift 2 ;;
    --smoke)        SMOKE=1; shift ;;
    --korean-dict)  KOREAN_DICT="$2"; shift 2 ;;
    --base)         BASE="$2"; shift 2 ;;
    --curated-base) CURATED_BASE="$2"; shift 2 ;;
    --compound)     COMPOUND="$2"; shift 2 ;;
    *) echo "알 수 없는 인자: $1" >&2; exit 2 ;;
  esac
done
[[ "$COMPOUND" == "on" || "$COMPOUND" == "off" ]] || { echo "--compound는 on 또는 off만 가능" >&2; exit 2; }

# ── 기본 베이스 구성 ──
# (review-0712 P3-5) 목록을 여기 직접 적지 않고 dictionary/dict_manifest.tsv를
# 읽는다. 예전엔 런타임(EnglishDetector)·테스트·이 스크립트가 각자 목록을 들고
# 있어서, english_sports_geo.txt가 런타임에만 있고 검역에서는 빠져도 몰랐다.
MANIFEST="dictionary/dict_manifest.tsv"
# 2026-11-07 (#175): 번들 사전은 표에 합쳐져 있고 web2는 시스템 파일 그대로다(시스템 파일이라 manifest 밖).
# 표가 낡았으면 검역 결과가 거짓이 되므로 먼저 멈춘다.
if [[ -z "$BASE" ]]; then
  [[ -f "$MANIFEST" ]] || { echo "사전 manifest 없음: $MANIFEST" >&2; exit 2; }
  python3 scripts/build_english_table.py --check >/dev/null || exit 2
  TABLE_ARGS=(--bundled-table "Resources/IM/english_bundled.txt" --system-words "/usr/share/dict/words")
  MANIFEST_CURATED=""
  while IFS=$'\t' read -r name role _min _sample; do
    [[ -z "$name" || "$name" == \#* ]] && continue
    f="Resources/IM/$name.txt"
    [[ -f "$f" ]] || { echo "manifest에 적힌 사전이 없음: $f" >&2; exit 2; }
    [[ "$role" == "curated" ]] && MANIFEST_CURATED="${MANIFEST_CURATED:+$MANIFEST_CURATED,}$f"
  done < "$MANIFEST"
  BASE="$MANIFEST_CURATED"
  CURATED_BASE="${CURATED_BASE:-$MANIFEST_CURATED}"
elif [[ -z "$CURATED_BASE" ]]; then
  CURATED_BASE="Resources/IM/english_supplement.txt"
fi

# ── 컴파일 (run_ime_tests.sh 패턴 — 실제 IME 소스 그대로) ──
# 2026-09-23: PersonalDictionary.swift 추가 — #53(2026-09-21)부터 KoreanComposer가 참조하는데
#   이 목록만 안 고쳐서 검역이 컴파일 단계에서 죽고 있었다("cannot find 'PersonalDictionary'").
#   KoreanComposer가 새 파일의 타입을 쓰게 되면 run_ime_tests.sh 목록과 함께 여기도 고칠 것.
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
BIN="$WORK/wordlist_audit"
swiftc -O -module-cache-path "$WORK/module-cache" -o "$BIN" \
  Shared/InputInferencePolicy.swift \
  IMESources/ManualToggle.swift \
  IMESources/HangulJamo.swift \
  IMESources/KeyboardLayout2Set.swift \
  IMESources/Contractions.swift \
  IMESources/AlphanumericWords.swift \
  IMESources/FileExtensions.swift \
  IMESources/MeasurementUnits.swift \
  IMESources/PhoneticDictionary.swift IMESources/EnglishParticleSplitter.swift IMESources/KoreanComposer.swift \
  IMESources/EnglishDetector.swift \
  IMESources/KoreanDictionary.swift \
  IMESources/PersonalDictionary.swift \
  scripts/WordlistAudit.swift

# ── 스모크 테스트: 알려진 단어로 Tier 분류와 자모 플래그를 검증 ──
# 베이스를 web2 단독으로 고정해 향후 사전 머지와 무관하게 안정적으로 동작.
#   goawor(햄잭)  clean 6키 + 미등재 → curated 추가 시 무맥락 R5 신규 = Tier A
#   city(챠쇼)    clean 2음절 + 미등재 → curated 추가 시 무맥락 R5 신규 = Tier A
#   gown(해주)    clean + 우리말샘 등재(veto) → 변화 없음           = Tier C
#   nmn(ㅜㅡㅜ)   완성음절 0 → all_jamo ⚠️ 플래그 (names 제외 메커니즘)
if [[ "$SMOKE" == 1 ]]; then
  SMOKE_CAND="$WORK/smoke_candidates.txt"
  printf "goawor\ncity\ngown\nnmn\n" > "$SMOKE_CAND"
  SMOKE_BASE="/usr/share/dict/words"
  SMOKE_CURATED="Resources/IM/english_supplement.txt"
  "$BIN" scan --candidates "$SMOKE_CAND" --wordlists "$SMOKE_BASE,$SMOKE_CURATED" \
      --curated "$SMOKE_CURATED" --korean-dict "$KOREAN_DICT" --compound "$COMPOUND" > "$WORK/smoke_a.tsv"
  "$BIN" scan --candidates "$SMOKE_CAND" --wordlists "$SMOKE_BASE,$SMOKE_CURATED,$SMOKE_CAND" \
      --curated "$SMOKE_CURATED,$SMOKE_CAND" --korean-dict "$KOREAN_DICT" --compound "$COMPOUND" > "$WORK/smoke_b.tsv"
  "$BIN" merge "$WORK/smoke_a.tsv" "$WORK/smoke_b.tsv" --korean-dict "$KOREAN_DICT" > "$WORK/smoke.csv"

  fail=0
  # 2026-12-30 (#284, 리뷰 49): 실제로 치는 꼴(첫 글자 대문자·전체 대문자·숫자 뒤·조사)도 본다. 소문자 키열과 우리말 표제어는
  # 앞 검사와 같고, 여기서는 꼴마다 새로 바뀌는지와 등급을 함께 본다.
  #   goawor(햄잭)  네 꼴 모두 새로 바뀜 = A        qkdnl(바위)  표제어라 소문자는 그대로지만 Qkdnl(빠위)이 바뀜 = A
  #   gksmf(하늘)   표제어. 첫 자음 대문자(Gksmf)는 규칙대로 바뀜 = B + 보호 대상 표시
  printf "goawor\nqkdnl\ngksmf\n" > "$WORK/shape_words.txt"
  "$BIN" scan --candidates "$WORK/shape_words.txt" --wordlists "$SMOKE_CURATED" \
      --curated "$SMOKE_CURATED" --korean-dict "$KOREAN_DICT" > "$WORK/shape_a.tsv" 2> /dev/null
  "$BIN" scan --candidates "$WORK/shape_words.txt" --wordlists "$SMOKE_CURATED,$WORK/shape_words.txt" \
      --curated "$SMOKE_CURATED,$WORK/shape_words.txt" --korean-dict "$KOREAN_DICT" > "$WORK/shape_b.tsv" 2> /dev/null
  "$BIN" merge "$WORK/shape_a.tsv" "$WORK/shape_b.tsv" --korean-dict "$KOREAN_DICT" > "$WORK/shape.csv" 2> /dev/null \
      || { echo "SMOKE FAIL: 정상 후보의 검역이 실패로 끝남"; fail=1; }
  grep -q '^goawor,햄잭,clean,0,0,1,0,1,0,1,0,1,0,1,0,1,0,1,A,' "$WORK/shape.csv" || { echo "SMOKE FAIL: 대문자·숫자 뒤·조사 꼴을 못 봄"; fail=1; }
  grep -q '^qkdnl,바위,clean,1,0,0,0,0,0,0,0,1,0,1,0,0,0,0,A,.*빠위' "$WORK/shape.csv" || { echo "SMOKE FAIL: Shift로 글자가 달라지는 대문자 꼴이 Tier A 아님"; fail=1; }
  grep -q '^gksmf,하늘,clean,1,0,0,0,0,0,0,0,1,0,1,0,0,0,0,B,.*보호 대상' "$WORK/shape.csv" || { echo "SMOKE FAIL: 표제어의 대문자 변환을 표시하지 않음"; fail=1; }
  # 실패(F): 2차 결과에서 빠진 낱말, 2차에 사전으로 실리지 않은 낱말, 새로 바뀌는 표제어. CSV는 끝까지 쓰고 3으로 끝나야 한다.
  expect_failed() {   # $1 = 이름, $2 = 바꾼 2차 결과, $3 = F로 적혀야 할 낱말
    local status=0
    "$BIN" merge "$WORK/smoke_a.tsv" "$2" --korean-dict "$KOREAN_DICT" > "$WORK/failed.csv" 2> /dev/null || status=$?
    [[ "$status" == 3 && $(wc -l < "$WORK/failed.csv") -eq 5 ]] && grep -q "^$3,.*,F,\"검역 실패" "$WORK/failed.csv" \
      || { echo "SMOKE FAIL: $1 — 검역 실패로 끝나지 않음(exit $status)"; fail=1; }
  }
  sed '/^city/d' "$WORK/smoke_b.tsv" > "$WORK/missing_b.tsv"
  expect_failed "2차 결과에 없는 낱말" "$WORK/missing_b.tsv" city
  expect_failed "2차에 실리지 않은 후보" "$WORK/smoke_a.tsv" goawor
  awk -F'\t' -v OFS='\t' '$1 == "gown" { $5 = 1 } 1' "$WORK/smoke_b.tsv" > "$WORK/veto_b.tsv"
  expect_failed "새로 바뀌는 표제어" "$WORK/veto_b.tsv" gown
  # 두 결과의 줄 모양이 함께 깨지면 낱말이 비교에서 통째로 사라진다(예전엔 말없이 건너뛰었다).
  for pass in a b; do cut -f1-11 "$WORK/smoke_$pass.tsv" > "$WORK/narrow_$pass.tsv"; done
  if "$BIN" merge "$WORK/narrow_a.tsv" "$WORK/narrow_b.tsv" --korean-dict "$KOREAN_DICT" > /dev/null 2>&1; then
    echo "SMOKE FAIL: 모양이 다른 스캔 줄을 건너뜀"; fail=1
  fi
  # 한국어 보호 사전이 없거나 온전하지 않으면 입력기가 변환을 전부 끄므로 모든 후보가 안전해 보인다 — 멈춰야 한다(12-25 리뷰).
  # 영어 사전 경로가 틀려도 같다.
  sed 's/^# count: .*/# count: 1/' "$KOREAN_DICT" > "$WORK/broken_korean.txt"
  for bad in "$WORK/none.txt" "$WORK/broken_korean.txt"; do
    if "$BIN" scan --candidates "$SMOKE_CAND" --wordlists "$SMOKE_CURATED" --curated "$SMOKE_CURATED" --korean-dict "$bad" > /dev/null 2>&1 \
        || "$BIN" merge "$WORK/smoke_a.tsv" "$WORK/smoke_b.tsv" --korean-dict "$bad" > /dev/null 2>&1; then
      echo "SMOKE FAIL: 한국어 보호 사전을 못 읽어도 검역이 끝남($(basename "$bad"))"; fail=1
    fi
  done
  if "$BIN" scan --candidates "$SMOKE_CAND" --wordlists "$WORK/none.txt" --korean-dict "$KOREAN_DICT" > /dev/null 2>&1; then
    echo "SMOKE FAIL: 영어 사전을 못 읽어도 검역이 끝남"; fail=1
  fi
  grep -q '^goawor,햄잭,clean,0,0,1,.*,A,' "$WORK/smoke.csv" || { echo "SMOKE FAIL: goawor가 Tier A 아님"; fail=1; }
  grep -q '^city,챠쇼,clean,0,0,1,.*,A,' "$WORK/smoke.csv" || { echo "SMOKE FAIL: city가 Tier A 아님"; fail=1; }
  grep -q '^gown,해주,clean,1,.*,C,' "$WORK/smoke.csv" || { echo "SMOKE FAIL: gown이 Tier C(veto) 아님"; fail=1; }
  grep '^nmn,' "$WORK/smoke.csv" | grep -q '자모' || { echo "SMOKE FAIL: nmn에 전부-자모 플래그 없음"; fail=1; }
  # #77: 숫자/축약형은 이 검사기의 범위 밖이며 미도달 실패로 합산하지 않는다.
  printf "apple\ndon't\n800t\n" > "$WORK/reach_words.txt"
  "$BIN" reach --words "$WORK/reach_words.txt" --wordlists "$SMOKE_BASE,$SMOKE_CURATED" \
      --curated "$SMOKE_CURATED" --korean-dict "$KOREAN_DICT" > "$WORK/reach.csv" 2> "$WORK/reach.log"
  grep -q '미도달 0건 · 검사 불가 2건' "$WORK/reach.log" || { echo "SMOKE FAIL: 검사 범위 밖 입력을 미도달에 합산함"; fail=1; }
  grep -q '^800t,,unmappable,.*검사 범위 밖' "$WORK/reach.csv" || { echo "SMOKE FAIL: 숫자 이름 범위 안내 없음"; fail=1; }
  # 전체 단어가 미등재여도 정확히 등록된 두 단어 조합이면 제품 기본 ON에서만 도달한다.
  printf "silver\nfast\ninternational\ncommunication\n" > "$WORK/compound_parts.txt"
  printf "silverfast\ninternationalcommunication\naplle\n" > "$WORK/compound_words.txt"
  printf '%042d\n' 0 | tr '0' 's' >> "$WORK/compound_words.txt"
  for compound_policy in on off; do
    "$BIN" reach --words "$WORK/compound_words.txt" --wordlists "$WORK/compound_parts.txt" \
      --curated "$WORK/compound_parts.txt" --korean-dict "$KOREAN_DICT" --compound "$compound_policy" \
      > "$WORK/compound_$compound_policy.csv" 2> "$WORK/compound_$compound_policy.log"
  done
  grep -q '^silverfast,.*,[1],[1],[1],[1],' "$WORK/compound_on.csv" || { echo "SMOKE FAIL: 복합어 ON 실제 경로 미도달"; fail=1; }
  grep -q '^silverfast,.*,[0],[0],[0],[0],' "$WORK/compound_off.csv" || { echo "SMOKE FAIL: 복합어 OFF 비교 실패"; fail=1; }
  grep -q '^internationalcommunication,.*,[1],[1],[1],[1],' "$WORK/compound_on.csv" || { echo "SMOKE FAIL: 26키 정상 복합어 검사 누락"; fail=1; }
  grep -q '^internationalcommunication,.*,[0],[0],[0],[0],' "$WORK/compound_off.csv" || { echo "SMOKE FAIL: 26키 복합어 OFF 비교 실패"; fail=1; }
  grep -q '^s\{42\},,unmappable,' "$WORK/compound_on.csv" || { echo "SMOKE FAIL: 실제 조합 상한 spill 보호 실패"; fail=1; }
  grep -q '^aplle,.*,[0],[0],[0],[0],' "$WORK/compound_on.csv" || { echo "SMOKE FAIL: 미등록 오타 보존 실패"; fail=1; }
  # 복수형 fallback으로 이미 도달하는 단어에 복합어 진단을 잘못 붙이지 않는다.
  printf "hello\nworlds\n" > "$WORK/shadow_parts.txt"
  printf "helloworld\n" > "$WORK/shadow_base.txt"
  printf "helloworlds\n" > "$WORK/shadow_words.txt"
  "$BIN" reach --words "$WORK/shadow_words.txt" --wordlists "$WORK/shadow_parts.txt,$WORK/shadow_base.txt" \
    --curated "$WORK/shadow_parts.txt" --korean-dict "$KOREAN_DICT" --compound on \
    > "$WORK/shadow.csv" 2> "$WORK/shadow.log"
  grep -q '^helloworlds,.*도달:무맥락' "$WORK/shadow.csv" || { echo "SMOKE FAIL: 기존 복수형 경로 진단 오인"; fail=1; }
  # 2026-11-07 (#175): 기본 구성은 배포본과 같은 표·시스템 파일을 본다. 후보를 얹는 통로도 그 위에서 동작해야 한다.
  printf "apple\nplaylist\nzythum\nzqzqz\n" > "$WORK/table_words.txt"
  "$BIN" reach --words "$WORK/table_words.txt" --wordlists "$BASE" --curated "$CURATED_BASE" \
    --korean-dict "$KOREAN_DICT" ${TABLE_ARGS[@]+"${TABLE_ARGS[@]}"} > "$WORK/table.csv" 2> "$WORK/table.log"
  grep -q '^apple,.*,1,"도달' "$WORK/table.csv" || { echo "SMOKE FAIL: apple 미도달"; fail=1; }
  grep -q '^playlist,.*,1,"도달' "$WORK/table.csv" || { echo "SMOKE FAIL: 번들 표의 playlist 미도달"; fail=1; }
  grep -q '^zythum,.*,1,"도달' "$WORK/table.csv" || { echo "SMOKE FAIL: 시스템 파일의 zythum 미도달"; fail=1; }
  grep -q '^zqzqz,.*,0,"' "$WORK/table.csv" || { echo "SMOKE FAIL: 없는 낱말이 도달"; fail=1; }
  if [[ "$fail" == 0 ]]; then
    echo "SMOKE PASS: Tier/C-veto/자모/검사 범위/복합어 ON·OFF/미등록 오타 보존/번들 표·시스템 파일 정상"
    exit 0
  fi
  echo "── smoke.csv ──"; cat "$WORK/smoke.csv"
  exit 1
fi

# ── 도달성 모드 ──
if [[ -n "$REACH_FILE" ]]; then
  OUT="${OUT:-$OUT_DIR/haneul_reachability.csv}"
  "$BIN" reach --words "$REACH_FILE" --wordlists "$BASE" \
    --curated "$CURATED_BASE" --korean-dict "$KOREAN_DICT" --compound "$COMPOUND" ${TABLE_ARGS[@]+"${TABLE_ARGS[@]}"} > "$OUT"
  echo "도달성 표: $OUT"
  exit 0
fi

# ── 검역(이중 실행 diff) 모드 ──
[[ -n "$CANDIDATES" ]] || { echo "--candidates 또는 --reachability 또는 --smoke 필요" >&2; exit 2; }
[[ "$ROLE" == "broad" || "$ROLE" == "curated" ]] || { echo "--role broad|curated 필요" >&2; exit 2; }
[[ -f "$CANDIDATES" ]] || { echo "후보 파일 없음: $CANDIDATES" >&2; exit 2; }
OUT="${OUT:-$OUT_DIR/haneul_wordlist_audit.csv}"

# 정규화: 소문자·ASCII 알파벳만·3자+·중복 제거 (loadWords 필터와 일치 —
# 대문자 줄이 scan에선 평가되고 사전 로드에선 skip되는 불일치 방지)
NORM="$WORK/candidates.norm.txt"
tr '[:upper:]' '[:lower:]' < "$CANDIDATES" | grep -E '^[a-z]{3,}$' | sort -u > "$NORM" || true
TOTAL_IN=$(grep -cve '^[[:space:]]*$' -e '^#' "$CANDIDATES" || true)
TOTAL_NORM=$(wc -l < "$NORM" | tr -d ' ')
echo "후보 정규화: $TOTAL_IN → $TOTAL_NORM 단어 (소문자/알파벳만/3자+/중복 제거)"
[[ "$TOTAL_NORM" -gt 0 ]] || { echo "정규화 후 후보 0개" >&2; exit 2; }

# pass A: 후보 제외 (현재 베이스 그대로)
"$BIN" scan --candidates "$NORM" --wordlists "$BASE" \
    --curated "$CURATED_BASE" --korean-dict "$KOREAN_DICT" --compound "$COMPOUND" ${TABLE_ARGS[@]+"${TABLE_ARGS[@]}"} > "$WORK/pass_a.tsv"

# pass B: 후보 포함 (역할에 따라 broad만 또는 broad+curated)
B_WORDLISTS="$BASE,$NORM"
B_CURATED="$CURATED_BASE"
[[ "$ROLE" == "curated" ]] && B_CURATED="$CURATED_BASE,$NORM"
"$BIN" scan --candidates "$NORM" --wordlists "$B_WORDLISTS" \
    --curated "$B_CURATED" --korean-dict "$KOREAN_DICT" --compound "$COMPOUND" ${TABLE_ARGS[@]+"${TABLE_ARGS[@]}"} > "$WORK/pass_b.tsv"

# merge: diff + Tier + 휴리스틱 note → CSV. 도구 오류면 지난 결과 파일을 빈 파일로 덮지 않게, 다 쓴 뒤에 옮긴다.
STATUS=0
"$BIN" merge "$WORK/pass_a.tsv" "$WORK/pass_b.tsv" --korean-dict "$KOREAN_DICT" > "$WORK/audit.csv" || STATUS=$?
[[ "$STATUS" == 0 || "$STATUS" == 3 ]] || exit "$STATUS"
cp "$WORK/audit.csv" "$OUT"

echo "검역 결과: $OUT (role=$ROLE)"
echo "리뷰 안내: Tier A = 전수 리뷰(신호 없이 신규 변환) / B = 의심 note 우선(문맥·대문자에서만 변환) / C = 새로 바뀌는 우리말 없음"
if [[ "$STATUS" == 3 ]]; then
  echo "✗ 검역 실패(Tier F)가 있습니다 — CSV 맨 위 줄부터 확인하세요. 이 후보는 사전에 넣지 않습니다." >&2
  exit 3
fi
