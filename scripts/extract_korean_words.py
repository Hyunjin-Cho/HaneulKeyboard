#!/usr/bin/env python3
"""우리말샘 JSON 덤프에서 한글 표제어만 추출해 IME 번들용 단어 목록을 만든다.

입력: 전체 내려받기 JSON 25개 (channel.item[].wordinfo.word / senseinfo)
출력: Resources/IM/korean_words.txt — 한 줄당 단어 1개, 헤더에 출처/라이선스.

필터 기준 (보수적 — '진짜 한국어 단어' veto 용도):
  - 표제어 정리: 결합 기호 ^(띄어쓰기), -(접사 경계) 제거
  - 전부 완성 한글 음절(가-힣)로만 구성된 것만 (자모 표제어 ㄱ, ㄱㄴㄷ-순 등 제외)
  - 구분(type)이 '일반어'인 것만 (방언/옛말/북한어 제외 — veto는 현대 표준어 기준)
  - 길이 1~6음절 (영타 충돌 단어는 짧음 — 7+ 제외로 9.5만 절감)

2026-12-30 (#284, 리뷰 48): 버린 표제어를 이유별로 세고, 지금 번들 사전에서 사라지는 낱말 수를 보여 준다. 입력 파일 수가 다르거나
사라지는 낱말이 1%를 넘으면 아무것도 바꾸지 않고 1로 끝난다. 예전엔 총수만 찍어서, 50만 개만 넘으면 17만여 개가 사라져도 사전을 바꿔 썼다.
기준 1%의 근거(2026-06-03 덤프로 잰 값): 5만 개짜리 파일이 하나 빠지면 3.3~4.6%, 마지막 작은 파일은 0.1%가 사라진다 — 작은 쪽은 파일 수로 잡는다.
시험은 scripts/test_extract_korean_words.py(작은 가짜 덤프).

사용:
  python3 scripts/extract_korean_words.py                  # 검사를 지나면 번들 사전을 바꾼다
  python3 scripts/extract_korean_words.py --out <다른 파일>  # 번들 사전은 두고 결과만 만든다(비교는 번들 사전과 한다)
새 덤프를 받으면 아래 SRC_DIR·DUMP_DATE·EXPECTED_FILES를 함께 고친다.

데이터 라이선스: 국립국어원 우리말샘, CC-BY-SA 2.0 KR.
"""
import argparse
import collections
import json
import glob
import os
import re
import sys

SRC_DIR = os.path.expanduser("~/Downloads/전체 내려받기_우리말샘_json_20260603")
DUMP_DATE = "2026-06-03"
EXPECTED_FILES = 25
OUT = os.path.join(os.path.dirname(__file__), "..", "Resources", "IM", "korean_words.txt")

# 1~6음절: 영타 충돌(veto 대상) 단어는 전부 짧다 — 영어 키 시퀀스가
# 한글 7음절 이상으로 조합되는 일은 사실상 없음. 7+ 제외로 9.5만 개 절감.
HANGUL = re.compile(r"[가-힣]{1,6}")

# (H-04) 최소 엔트리 검증 — 우리말샘 일반어/완성한글 1~6음절은 60만+개다.
# 이보다 적으면 입력 손상·부분 다운로드로 보고 운영 파일을 건드리지 않는다.
MIN_WORDS = 500_000
MAX_LOST_PERCENT = 1.0


def drop_reason(word, kind):
    """버리는 이유. 남기는 낱말이면 None."""
    if kind != "일반어":
        return f"구분이 '{kind or '(없음)'}'"
    if HANGUL.fullmatch(word):
        return None
    if not word:
        return "빈 표제어"
    if re.fullmatch(r"[가-힣]+", word):
        return "7음절 이상"
    if re.search(r"\s", word):
        return "띄어쓰기"
    if re.search(r"[0-9]", word):
        return "숫자"
    if re.search(r"[\u1100-\u11ff\u3130-\u318f\ua960-\ua97f\ud7b0-\ud7ff]", word):
        return "자모·옛한글"
    return "그 밖의 글자"


def extract(files):
    words, total, dropped = set(), 0, collections.Counter()
    for path in files:
        with open(path, encoding="utf-8") as fp:
            data = json.load(fp)
        for item in data["channel"]["item"]:
            total += 1
            wi = item.get("wordinfo", {})
            word = (wi.get("word") or "").replace("^", "").replace("-", "")
            si = item.get("senseinfo", {})
            reason = drop_reason(word, si.get("type", "") if isinstance(si, dict) else "")
            if reason:
                dropped[reason] += 1
            else:
                words.add(word)
        print(f"  {os.path.basename(path)}: 누적 {len(words):,}개", flush=True)
    return words, total, dropped


def read_words(path):
    with open(path, encoding="utf-8") as fp:
        return {line for line in fp.read().split("\n") if line and not line.startswith("#")}


def header(count):
    return (f"# count: {count}\n"
            "# 우리말샘 표제어 (국립국어원, CC-BY-SA 2.0 KR) — 일반어/완성한글만\n"
            f"# 출처: https://opendict.korean.go.kr (전체 내려받기 {DUMP_DATE})\n"
            "# 이 데이터 파일은 CC-BY-SA 2.0 KR 라이선스를 따릅니다 (앱 코드는 Apache-2.0; NOTICE 참고).\n"
            "# License deed: https://creativecommons.org/licenses/by-sa/2.0/kr/\n")


def write_words(path, words):
    # (H-04) 원자적 쓰기: 임시 파일에 쓰고 fsync 후 rename — 생성이 중단돼도
    # 운영 사전이 절반만 쓰인 상태로 남지 않는다. 헤더의 count로 런타임이 로드 시
    # 실제 개수와 대조해 부분 손상을 fail-closed로 잡는다.
    tmp = path + ".tmp"
    try:
        with open(tmp, "w", encoding="utf-8") as out:
            out.write(header(len(words)))
            for w in sorted(words):
                out.write(w + "\n")
            out.flush()
            os.fsync(out.fileno())
        os.replace(tmp, path)
    finally:
        if os.path.exists(tmp):
            os.remove(tmp)


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--out", default=OUT, help="출력 파일 (기본: 번들 사전 Resources/IM/korean_words.txt)")
    ap.add_argument("--max-lost", type=float, default=MAX_LOST_PERCENT, metavar="퍼센트",
                    help=f"지금 번들 사전에서 사라져도 되는 비율 (기본 {MAX_LOST_PERCENT}). 사라진 낱말을 확인한 뒤에만 올린다")
    args = ap.parse_args(argv)

    files = sorted(glob.glob(os.path.join(SRC_DIR, "*.json")))
    if len(files) != EXPECTED_FILES:
        sys.exit(f"입력 JSON이 {len(files)}개 — {EXPECTED_FILES}개여야 한다: {SRC_DIR} (쓰기 중단)")
    words, total, dropped = extract(files)

    previous = read_words(OUT) if os.path.exists(OUT) else set()
    lost, added = sorted(previous - words), len(words - previous)
    lost_percent = 100 * len(lost) / len(previous) if previous else 0.0
    kept = total - sum(dropped.values())
    print(f"\n표제어 {total:,}개 중 버린 것 {total - kept:,}개")
    for reason, count in dropped.most_common():
        print(f"  {reason}: {count:,}개")
    print(f"남긴 것 {kept:,}개 → 서로 다른 낱말 {len(words):,}개")
    print(f"지금 번들 사전 {len(previous):,}개와 비교 — 사라진 낱말 {len(lost):,}개({lost_percent:.2f}%), 새 낱말 {added:,}개")
    if lost:
        print(f"  사라진 낱말 예: {' '.join(lost[:20])}")

    if len(words) < MIN_WORDS:
        sys.exit(f"추출 {len(words):,}개 < 최소 {MIN_WORDS:,}개 — 입력 손상/불완전으로 간주, 쓰기 중단")
    if lost_percent > args.max_lost:
        sys.exit(f"사라진 낱말이 {args.max_lost:g}%를 넘는다 — 덤프 누락이나 형식 변경을 확인할 것, 쓰기 중단 "
                 "(맞는 변화면 --max-lost로 기준을 올린다)")

    os.makedirs(os.path.dirname(os.path.abspath(args.out)), exist_ok=True)
    write_words(args.out, words)
    size_mb = os.path.getsize(args.out) / 1024 / 1024
    print(f"\n완료: 표제어 {total:,}개 중 {len(words):,}개 추출 → {args.out} ({size_mb:.1f} MB)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
