#!/usr/bin/env python3
"""북미/유럽 지명(GeoNames CC-BY) + 9리그 축구 클럽·선수(Wikidata CC0) 토큰 추출.
검역(audit) 전 raw 후보 단어를 생성한다. Resources/IM/english_sports_geo.txt의 출처 스크립트.

2026-11-13 (#225, 리뷰 english-dict-F-5): 저장소 밖 `~/Downloads/HaneulDictSources/extract_sports_geo.py`
(2026-06-20, SHA-256 708c321b...8e15005c)를 옮겼다. 추출 규칙은 그대로이고 바꾼 것은 셋이다.
  - 경로를 인자로 받는다(--srcdir). 원본 데이터는 지금처럼 저장소 밖에 둔다.
  - Wikidata 요청의 User-Agent에서 개인 연락처를 뺐다(공개 저장소). 연락처가 필요하면
    실행할 때 환경 변수 HANEUL_DICT_USER_AGENT로 준다.
  - 모듈을 불러오기만 해서는 아무것도 하지 않게 main()으로 감쌌다. --geonames-only는 네트워크 없이
    GeoNames 부분만 다시 만든다(2026-11-13 이 Mac에서 원본 sports_geo_raw.txt에 모두 들어 있는 것을 확인했다).

⚠️ 네트워크: Wikidata SPARQL(query.wikidata.org)에 질의한다(시스템 curl). 시험·빌드에서 돌리지 않는다.
2026-12-30 (#284, 리뷰 46): 조회가 하나라도 실패하면(0행 포함) 아무것도 쓰지 않고 1로 끝난다. 예전엔 실패를 찍기만 하고 선수·구단이
빠진 결과로 하나뿐인 sports_geo_raw.txt를 덮어썼다. 이미 있는 파일은 --replace를 줘야 바꾸고, 다 쓴 임시 파일로만 바꾼다.
시험은 scripts/test_extract_sports_geo.py(가짜 curl, 네트워크 없음).
2026-12-30 (#285, 리뷰 45): 악센트 글자를 지우지 않고 영문 글자로 푼다(toks). 토큰을 만드는 규칙이 바뀐 것은 이것뿐이다.

선수 필터(사용자 결정): 토큰이 (정확히 5자 & 두벌식 모음키 yuiophjklbnm 시작)
또는 (6자 이상)일 때만 채택 — 모음 시작/긴 길이로 한국어 충돌을 구조적으로 회피.

뒤 단계(이 스크립트 밖, 절차 정본은 dictionary/SOURCE_FORMATS.md §5):
  scripts/audit_wordlist.sh --candidates <srcdir>/sports_geo_raw.txt --role broad --out <csv>
  → class가 all_jamo(완성 음절 0)인 줄을 뺀 나머지가 english_sports_geo.txt 본문이다.
    2026-12-30 (#285)부터 배포 파일은 거기서 악센트가 지워진 낱말만 바른 꼴로 바꾼 것이다(dictionary/records/2026-12-30-sports-geo-accents.tsv).
  → 그 뒤 scripts/build_english_table.py로 번들 표를 다시 만든다.

사용:
  scripts/extract_sports_geo.py --out <새 파일>                  # 기본 --srcdir ~/Downloads/HaneulDictSources
  scripts/extract_sports_geo.py --geonames-only --out <새 파일>  # 네트워크 없이 GeoNames 부분만
"""
import argparse
import json
import os
import re
import subprocess
import sys
import unicodedata
import urllib.parse

UA = os.environ.get("HANEUL_DICT_USER_AGENT", "HaneulKeyboard-dict/1.0")
COUNTRIES = {"US", "CA", "MX", "GB", "FR", "ES", "IT"}
LEAGUES = {
    "PL": "Q9448", "Championship": "Q19510", "LeagueOne": "Q19565",
    "Ligue1": "Q13394", "Ligue2": "Q217374",
    "LaLiga": "Q324867", "LaLiga2": "Q35615",
    "SerieA": "Q15804", "SerieB": "Q194052",
}
VOWEL = set("yuiophjklbnm")  # 두벌식에서 모음인 키들
ABBREV = {"esc", "ctrl", "alt", "var", "ufc"}
# 악센트를 떼는 것(NFKD)으로 풀리지 않는 글자 — 영문 기사에서 쓰는 꼴로 바꾼다(Ødegaard → odegaard, Solskjær → solskjaer).
LETTERS = str.maketrans({"ø": "o", "ð": "d", "đ": "d", "ł": "l", "ı": "i", "æ": "ae", "œ": "oe", "þ": "th", "ß": "ss"})


def sparql(q):
    # macOS Python의 SSL 인증서 이슈 회피 — 시스템 curl로 호출.
    url = "https://query.wikidata.org/sparql?" + urllib.parse.urlencode({"query": q, "format": "json"})
    r = subprocess.run(
        ["curl", "-s", "-H", f"User-Agent: {UA}", "-H", "Accept: application/json", url],
        capture_output=True, text=True, timeout=180,
    )
    return json.loads(r.stdout)["results"]["bindings"]


def toks(label):
    """이름표를 공백·하이픈으로 나눠 소문자 a-z만 남긴다.

    2026-12-30 (#285, 리뷰 45): 악센트 글자를 지우지 않고 영문 글자로 푼 뒤에 거른다. 예전엔 é·ü·ø를 통째로 지워
    Atlético가 atltico, Müller가 mller가 됐고 바른 atletico·muller는 사전에 없었다.
    """
    out = []
    for t in re.split(r"[ \-]", label.lower()):
        t = re.sub(r"[^a-z]", "", unicodedata.normalize("NFKD", t.translate(LETTERS)))
        if t:
            out.append(t)
    return out


def geonames(geo):
    states, cities = set(), set()
    # 1) GeoNames 주/도
    with open(f"{geo}/admin1CodesASCII.txt", encoding="utf-8") as f:
        for line in f:
            c = line.rstrip("\n").split("\t")
            if len(c) >= 2 and c[0].split(".")[0] in COUNTRIES:
                states.update(toks(c[1]))
    # 2) GeoNames 도시 (인구 5만+)
    with open(f"{geo}/cities15000.txt", encoding="utf-8") as f:
        for line in f:
            c = line.split("\t")
            if len(c) >= 15 and c[8] in COUNTRIES and c[14].isdigit() and int(c[14]) >= 50000:
                cities.update(toks(c[2]))
    return states, cities


def wikidata():
    clubs, players, failures = set(), set(), []
    # 3) Wikidata 9리그 클럽
    for name, qid in LEAGUES.items():
        q = f'SELECT DISTINCT ?l WHERE {{ ?c wdt:P31 wd:Q476028; wdt:P118 wd:{qid}; rdfs:label ?l. FILTER(LANG(?l)="en") }}'
        try:
            rows = sparql(q)
            if not rows:
                raise ValueError("0행")
            for r in rows:
                clubs.update(toks(r["l"]["value"]))
            print(f"  클럽 {name}: {len(rows)} clubs", file=sys.stderr)
        except Exception as e:
            print(f"  클럽 {name} 실패: {e}", file=sys.stderr)
            failures.append(f"클럽 {name}")
    # 4) Wikidata 9리그 선수 (필터)
    for name, qid in LEAGUES.items():
        q = f'SELECT DISTINCT ?l WHERE {{ ?c wdt:P31 wd:Q476028; wdt:P118 wd:{qid}. ?p wdt:P54 ?c; wdt:P31 wd:Q5; rdfs:label ?l. FILTER(LANG(?l)="en") }}'
        try:
            rows = sparql(q)
            if not rows:
                raise ValueError("0행")
            for r in rows:
                for t in toks(r["l"]["value"]):
                    if (len(t) == 5 and t[0] in VOWEL) or len(t) >= 6:
                        players.add(t)
            print(f"  선수 {name}: {len(rows)} rows", file=sys.stderr)
        except Exception as e:
            print(f"  선수 {name} 실패: {e}", file=sys.stderr)
            failures.append(f"선수 {name}")
    return clubs, players, failures


def write_words(path, words):
    """임시 파일에 다 쓴 뒤 바꾼다 — 도중에 멈춰도 원래 파일이 남는다."""
    tmp = path + ".tmp"
    try:
        with open(tmp, "w", encoding="utf-8") as w:
            for word in words:
                w.write(word + "\n")
            w.flush()
            os.fsync(w.fileno())
        os.replace(tmp, path)
    finally:
        if os.path.exists(tmp):
            os.remove(tmp)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--srcdir", default=os.path.expanduser("~/Downloads/HaneulDictSources"),
                    help="원본 폴더 (geonames/ 하위 폴더를 읽고 sports_geo_raw.txt를 쓴다)")
    ap.add_argument("--out", help="출력 파일 (기본: <srcdir>/sports_geo_raw.txt)")
    ap.add_argument("--geonames-only", action="store_true", help="네트워크 없이 GeoNames 부분(+약어)만 (--out 필요)")
    ap.add_argument("--replace", action="store_true", help="출력 파일이 이미 있어도 바꾼다")
    args = ap.parse_args()

    geo = os.path.join(args.srcdir, "geonames")
    out = args.out or os.path.join(args.srcdir, "sports_geo_raw.txt")
    if args.geonames_only and not args.out:
        ap.error("--geonames-only는 --out과 함께 쓴다 — 축구 이름이 빠진 결과라 기본 경로에 두지 않는다")
    if os.path.exists(out) and not args.replace:
        ap.error(f"이미 있는 파일: {out} — 다시 질의하면 결과가 달라진다. --out으로 새 이름을 주거나, 바꿀 때만 --replace를 준다")
    states, cities = geonames(geo)
    clubs, players, failures = (set(), set(), []) if args.geonames_only else wikidata()
    if failures:
        print(f"\n조회 실패 {len(failures)}건({', '.join(failures)}) — 아무것도 쓰지 않았다: {out}", file=sys.stderr)
        return 1

    allwords = states | cities | clubs | players | ABBREV
    write_words(out, sorted(allwords))

    print("\n=== 추출 완료 ===")
    print(f"  주/도:{len(states)}  도시:{len(cities)}  클럽토큰:{len(clubs)}  선수토큰:{len(players)}  약어:{len(ABBREV)}")
    print(f"  합집합(중복제거): {len(allwords)}")
    print(f"  → {out}")


if __name__ == "__main__":
    sys.exit(main())
