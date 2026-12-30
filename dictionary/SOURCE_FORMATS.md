# 영어 사전 소스 파일 형식 명세

> 영어 사전 현대화(ROADMAP 1순위)용 원본 데이터의 정확한 형식 기록.
> `scripts/build_english_wordlists.py`(코더 작성)가 이 명세를 참조해 파서를 맞춘다.
> 원본 저장 위치: `~/Downloads/HaneulDictSources/` (레포 밖 — 가공 결과만 리뷰 후 번들).
> 다운로드 일자: 2026-06-10. SHA-256은 아래 각 절에 기재.
> 2026-11-07 (#178): 사전을 고친 뒤 번들 표를 다시 만드는 절차를 아래 「사전을 고친 뒤 번들 표 다시 만들기」에 추가했다.
> 2026-11-13 (#225, 리뷰 english-dict-F-1·F-5): 'web2 빼기' 기준을 입력기와 맞췄다(§4 「web2 빼기 기준과 가공 레시피」), 지명·축구 사전 절(§5)을 더했고,
> 원본 폴더를 "통째로 지워도 된다"던 부록 문장을 고쳤다.
> 2026-12-30 (#284): 지명·축구 추출기가 조회 실패 때 원본을 덮어쓰지 않게 고친 내용을 §5에 적었다.

## 공통 주의

- **소스 1~3(NGSL·Census·SSA)은 모든 파일이 CRLF(`\r\n`) 줄바꿈** — 파서에서 `\r` strip 필수.
  **소스 4(SCOWL)는 LF(`\n`)** (tar.gz Unix EOL판으로 받았기 때문). 파서는 양쪽 다 안전하게
  `rstrip('\r\n')` 권장.
- 모든 파일 ASCII (BOM 없음, 비ASCII 문자 없음 확인됨). SCOWL은 diacritic strip 옵션으로 ASCII 보장.

---

## 1. NGSL 1.2 (New General Service List)

- 출처: 공식 사이트 직접 호스팅 `https://www.newgeneralservicelist.com/s/<파일명>`
  (Google Drive 아님 — Squarespace 자체 호스팅이라 CLI 직접 다운로드 가능했음)
- 라이선스: **CC BY-SA 4.0** (공식 페이지 명시: "Browne, C., Culligan, B., and Phillips, J. is
  licensed under a Creative Commons Attribution-ShareAlike 4.0 International License.")
- 인용: Browne, C., Culligan, B., & Phillips, J. (2013). *The New General Service List*.
  http://www.newgeneralservicelist.com
- 규모: **lemma 2,809개** (공식 발표 수치와 일치 확인). 굴절형 포함 시 10,126 형태
  (소문자화 중복 제거 후 10,121).

### 1a. `NGSL_12_stats.csv` — 빈도 통계 (★ 가공의 기준 파일로 추천)

```
Lemma,SFI Rank,SFI,Adjusted Frequency per Million (U)
the,1,87.85,60910
be,2,86.86,48575
```

- SHA-256: `2098bab8955a120a9766c6282a51d7d578c6cb0a7d946600d2ffb73ba25a0b44` (62,566 bytes)
- 헤더 1줄 + 데이터 2,809행 = 총 2,810줄.
- 컬럼: `Lemma`(소문자), `SFI Rank`(1~2809), `SFI`(Standard Frequency Index, float),
  `Adjusted Frequency per Million (U)`(정수).
- **빈도 내림차순 정렬** — top-N 컷이 필요하면 이 파일 한 장으로 충분.

### 1b. `NGSL_12_lemmatized_for_research.csv` — lemma + 전체 굴절형

```
a,an
abandon,abandons,abandoned,abandoning,abandonings
```

- SHA-256: `d814f2a0a3c61479a2c5ad037661719a0cc6e7dbcde31f181b54f12d0f1e11a4` (89,485 bytes)
- 구조: `##`로 시작하는 주석 15줄 → 빈 줄 1 → 데이터 2,809행. 알파벳순 정렬.
- 행 형식: `headword,굴절형1,굴절형2,...` — **행마다 컬럼 수 가변**. 헤더 행 없음.
- 주의: 연구용이라 실존 빈도가 극히 낮은 이론적 굴절형(`abandonings`, `abouts` 등)도 포함.
  broad 사전에 넣을 땐 그대로 써도 무방하나, curated에는 부적합.
- 주의: 동철이의어(homograph)는 별도 처리 없이 한 행 — found(FIND 과거형/설립하다) 등.

### 1c. `NGSL_12_lemmatized_for_teaching.csv` — lemma + 통용 굴절형 (curated 후보)

- SHA-256: `b54e297244988237457e04f823aa8dca68e3d646938dc76d383e099f04cb7666` (73,146 bytes)
- 구조: `##` 주석 12줄 → 빈 줄 1 → 데이터 2,809행. 형식은 1b와 동일(가변 컬럼).
- 1b와 차이: 실제로 쓰이는 굴절형만 수록 (`abandon,abandons,abandoned,abandoning` —
  `abandonings` 없음). 동철이의어는 여러 행에 중복 등장 가능 (found/left/mine 등).

### 1d. `NGSL_12_alphabetized_description.txt` — 단어 목록 + 1.01→1.2 변경 이력

- SHA-256: `8056a5252576ddc5a3c2e96b1422eb2bc7991bdc527ecb2e00181fadff51d9dc` (24,546 bytes)
- 구조: 1~18행 설명문+변경표(탭 구분) → 19행 빈 줄 → **20행부터 한 줄 1단어** 2,809개(알파벳순).
- lemma만 필요하면 이 파일이 가장 단순하나, 빈도가 없으므로 stats.csv 권장.

### 검증 결과 (2026-06-10)

| 단어 | NGSL 수록 | 비고 |
|---|---|---|
| city | ✅ (rank 269) | 사용자 보고 케이스 해결 |
| with | ✅ (rank 18) | |
| and | ✅ (rank 3) | |
| about | ✅ (rank 37) | |
| world | ✅ (rank 156) | |
| **playlist** | ❌ 없음 | 예상대로 — supplement 수동 추가 필요 |
| **internet** | ❌ 없음 | 의외 누락 — supplement 수동 추가 권장 |
| computer/email/online/website/video/music/movie | ✅ | 현대어 커버 양호 |

---

## 2. US Census 2010 성씨 (`census2010/Names_2010Census.csv`)

- 출처: `https://www2.census.gov/topics/genealogy/2010surnames/names.zip` (직링크 정상 동작)
- 라이선스: **Public Domain** (미 연방정부 저작물, 17 U.S.C. §105)
- zip SHA-256: `117c41cb4668727b7627b2845b6df3f83eb2a22a1813f42c0ff4bdcab86de135` (12,874,389 bytes)
- zip 내용: `Names_2010Census.csv`(9.4MB) + `Names_2010Census.xlsx`(11.5MB, 동일 데이터 Excel판
  — zip 안에 보존, CSV만 추출)

```
name,rank,count,prop100k,cum_prop100k,pctwhite,pctblack,pctapi,pctaian,pct2prace,pcthispanic
SMITH,1,2442977,828.19,828.19,70.9,23.11,0.5,0.89,2.19,2.4
```

- 헤더 1줄 + 데이터 162,254행. **마지막 행은 `ALL OTHER NAMES`(rank 0) 집계행 — 반드시 제외**
  → 실제 성씨 **162,253개**.
- `name`: **전부 대문자 A–Z만** (하이픈·공백·아포스트로피 없음 — 정규식 `^[A-Z]+$` 전수 통과).
- `count`: 2010년 인구. **100 이상만 공개** (min=100인 성씨 1,279개 / max=2,442,977 SMITH).
- 인종 비율 컬럼(pct*)에 `(S)`(suppressed) 문자열 존재 — 숫자 파싱 시 주의 (name/rank/count만
  쓰면 무관).
- count 분포 (top-N 컷 설계용):

| 컷 | 그 순위 성씨의 count |
|---|---|
| top 1,000 | ≥ 34,949 |
| top 10,000 | ≥ 3,224 |
| top 30,000 | ≥ 783 |
| top 50,000 | ≥ 419 |
| top 100,000 | ≥ 181 |
| 전체 162,253 | ≥ 100 |

---

## 3. SSA Baby Names (`ssa_names/yob1880.txt` ~ `yob2025.txt`)

- 출처: `https://www.ssa.gov/oact/babynames/names.zip`
  (⚠️ Akamai가 plain curl을 403 차단 — **Referer: `https://www.ssa.gov/oact/babynames/limits.html`
  헤더 + 브라우저 UA를 함께 보내야 통과**. 재현 시 참고.)
- 라이선스: **Public Domain** (미 연방정부 저작물)
- zip SHA-256: `cd78e975ed7bb358e018dd62fbe14ced89295e9581c49172ca4eedcb011b3724` (7,860,026 bytes)
- zip 내용: `yob1880.txt`~`yob2025.txt` 146개 + `NationalReadMe.pdf`(설명서) — txt만 추출.

```
Olivia,F,13544
Charlotte,F,13400
```

- **헤더 없음.** 컬럼: `이름,성별(F/M),해당 연도 출생 수`.
- 파일 내 정렬: **F 블록 전체 → M 블록 전체**, 각 블록 내 count 내림차순.
  (예: yob2025 = F 17,297행 + M 13,930행 = 31,227행)
- 이름: Capitalized(첫 글자만 대문자), **순수 알파벳만**(하이픈·공백 없음, `^[A-Za-z]+$` 전수
  통과), 길이 2~15자.
- **연간 출생 5명 미만 이름은 미수록** (privacy floor — 파일 내 min count=5).
- 같은 이름이 F/M 양쪽에 등장 가능 → 단어 목록 용도로는 이름 기준 합산 필요.
- 다년 집계 통계 (소문자화 dedup):

| 집계 범위 | 고유 이름 수 |
|---|---|
| 전체 1880–2025 | 105,966 |
| 최근 30년 1996–2025 | 80,329 |
| 전체 합산 count ≥ 1,000 | 11,872 |
| 전체 합산 count ≥ 10,000 | 2,808 |

---

## 4. SCOWL / ESDB size-70 미국식 단어 목록 (`SCOWL-wl/words.txt`)

> 사용자 결정(2026-06-10)으로 broad 사전 보강에 추가된 4번째 소스.

- 출처 (공식 커스텀 생성기, GET 파라미터가 곧 재현 레시피):
  `https://app.aspell.net/create?max_size=70&spelling=US&variant_level=0&diacritic=strip&encoding=utf-8&format=tar.gz&download=wordlist`
  - ⚠️ `special`(hacker·roman-numerals) 체크박스는 **파라미터를 아예 안 보내면 제외**됨
    (HTML 폼 규칙). 동봉 README에 `Special: <none>`으로 적용 확인.
- 버전: **ESDB Git Revision `94569af` (2026-05-11)** / App `4364246` (2026-05-29).
  2026년 2월부터 SCOWLv1이 **ESDB(English Speller Database, 구 SCOWLv2)**로 개편 —
  릴리스 번호 대신 git revision으로 식별. 같은 파라미터라도 revision이 다르면 내용이
  달라질 수 있으므로 재다운로드 시 동봉 README의 revision을 함께 기록할 것.
- 라이선스: **MIT-like** (동봉 README에 전문 수록) — `Copyright 2000-2026 by Kevin Atkinson`.
  "Permission to use, copy, modify, distribute, and sell ... provided that the above copyright
  notice appears in all copies ..." — 저작권 고지 유지 조건의 퍼미시브.
  - 2026-11-07: 허가 고지 원문은 공개 저장소 `Copyright` 파일에서 그대로 옮겨 `ACKNOWLEDGEMENTS.md`에 실었다(위 README 요약 대신).
  - 데이터 출처 고지: 대부분 Public Domain(12dicts·ENABLE2K 등) + **COCA 3-gram 파생 데이터
    포함**(원본 비공개지만 작성자 NDA 권리 내 사용 — 결과 wordlist 재배포는 위 라이선스로 허용 명시).
- tar.gz SHA-256: `a960df7ac6c3b80421b04c68a606604807beeb5efb724032bb4b5c1baa7cfdc9` (458,919 bytes,
  `scowl_wordlist_70_US.tar.gz`)
- 내용 3파일 (전수 확인 — 전부 텍스트, 실행물 없음): `SCOWL-wl/README`(생성 파라미터+라이선스),
  `SCOWL-wl/README_SCOWL.md`(ESDB 설명), `SCOWL-wl/words.txt`(단어 목록).
- words.txt SHA-256: `930b538f9ca80ca94b28aa621a1323e0518988c7c7c92c39444b6de584c9ee80` (1,625,746 bytes)

```
A
A's
AA
...
zymotic
zymurgy
```

- **헤더 없음, 한 줄 1단어, LF 줄바꿈**, 알파벳순(대문자 블록 우선). 빈 줄·중복 0.
- 문자 구성: **`^[A-Za-z']+$` 전수 통과** — 하이픈·공백·마침표·비ASCII 0개.
  (ESDB 본체는 복합어·trailing-dot 약어도 갖지만 wordlist 출력에는 미포함.)

| 통계 (2026-06-10) | 값 |
|---|---|
| 총 단어 | **167,335** |
| 소문자화 dedup | 164,462 |
| 아포스트로피 포함 (가공 시 제외 대상) | 22,718 (소유격 `'s`형 22,576 + I'm·don't류 축약 142) |
| 대문자 시작 (고유명사·약어) | 28,238 |
| 순수 소문자 `^[a-z]+$` | 127,002 |
| **web2(/usr/share/dict/words) 대비 신규** (소문자 비교, 아포스트로피 제외) | **75,665** (≈ 745KB, 실질 번들 증가분) |
| 〃 (아포스트로피 포함 전체) | 97,850 |

- 신규분의 상당수가 **굴절형**(boosts·reconnected·surfing — web2는 1934년판이라 굴절형 부재)
  → exact-match인 broad(MAIN) 경로에 특히 효과적.
- ⚠️ 신규분 중 2글자 이하 275개는 대부분 약어(ac·bb·cd·cm 등) — 가공 시 길이 필터 검토.

### web2 빼기 기준과 가공 레시피 (2026-11-13, #225 · 리뷰 english-dict-F-1)

`english_modern.txt`를 만든 명령은 스크립트로 남아 있지 않다. 머리말에 적힌 조건(소문자화, `^[a-z]{3,}$`, web2·번들 사전 빼기,
`scowl_exclusions_alljamo4.txt` 빼기)을 다시 할 때는 아래 기준을 따른다.

- **web2는 입력기가 실제로 읽는 줄만 뺀다.** 입력기(`EnglishDetector.isWordLine`)는 `/usr/share/dict/words`에서 첫 글자가 a-z인 줄만 읽는다
  (`January`·`Korean`·`David` 줄은 건너뛴다). 2026-06-10 가공은 web2를 전부 소문자로 바꿔 뺐기 때문에, web2에 대문자 줄로만 있는 낱말
  (january·korean·thai …)이 SCOWL에 있어도 "이미 있음"으로 빠져 어느 사전에도 들어가지 않았다. 인명 생성기
  (`build_english_wordlists.py`의 `already_present`)도 같은 이유로 2026-11-13에 고쳤다.
- 순서(SCOWL `words.txt` 기준):
  1. `'`가 든 줄을 버리고 소문자로 바꾼 뒤 `^[a-z]{3,}$`만 남긴다(SCOWL의 대문자 줄 `Aachen`도 `aachen`으로 들어온다).
  2. web2에서 `^[a-z][A-Za-z]{2,}$`인 줄만 소문자로 모아 뺀다(`python3 -c 'import sys; sys.path.insert(0, "scripts"); from pathlib import Path; from build_english_table import loader_words; print("\n".join(sorted(loader_words(Path("/usr/share/dict/words")))))'`).
  3. 번들 사전(manifest의 나머지)에 이미 있는 낱말을 뺀다(같은 필터).
  4. `dictionary/scowl_exclusions_alljamo4.txt`(≤4자모 전부-자모, 초성체 보호)를 뺀다.
  5. `scripts/audit_wordlist.sh --role broad`로 검역한 뒤 머지하고 「사전을 고친 뒤 번들 표 다시 만들기」를 따른다.
- ⚠️ 이 기준으로 다시 돌리면 web2에 대문자 줄로만 있던 낱말(고유명사)이 SCOWL에서 새로 들어온다. 몇 개가 늘어나는지는 SCOWL 원본이 이 Mac에
  없어 2026-11-13에 재지 못했다(확인 못 함) — 다시 받으면(위 URL·revision) 검역 결과로 수를 먼저 보고 머지 여부를 정한다.
  같은 날 닫힌 묶음(요일·달·나라·국적·언어) 102개만 손으로 넣었다: 깨진 한글형 94개는 `english_names_extra`, 멀쩡한 한글형 8개는
  `english_supplement`(기록: `dictionary/records/2026-11-13-closed-sets-audit.csv`).

### 현대어 검증 (2026-06-10)

| 단어 | SCOWL 70 | 비고 |
|---|---|---|
| **playlist / internet** | ✅ (+playlists) | NGSL 누락분 해결 — supplement 수동 추가 불필요해짐 |
| selfie / email / blog / online / website / app / podcast / emoji | ✅ 전부 (굴절형 selfies·emails·blogs·apps·podcasts·emojis 포함) | |
| city / with (sanity) | ✅ | |

---

## 5. 지명·축구 사전 — GeoNames + Wikidata (`english_sports_geo.txt`, 2026-11-13 기록 · #225)

> 2026-06-20에 만든 broad 전용 사전(처음 28,360낱말, 2026-12-30에 깨진 낱말을 고쳐 28,260낱말 — 아래 「악센트 글자」)이다. 만든 스크립트가 저장소 밖에만 있어서 2026-11-13에 `scripts/extract_sports_geo.py`로 옮겼고
> (원본 `~/Downloads/HaneulDictSources/extract_sports_geo.py`, SHA-256 `708c321ba5f5f2e7…` 아래 표), 그날 이 Mac에 남은 자료로 절차를 되짚었다.

- **GeoNames** — <https://www.geonames.org>, 라이선스 CC BY 4.0(고지: `ACKNOWLEDGEMENTS.md`).
  - 파일: `geonames/admin1CodesASCII.txt`(주·도 이름), `geonames/cities15000.txt`(인구 15,000+ 도시; 같은 폴더의 `cities15000.zip`을 푼 것).
  - 필터: 나라 코드 US·CA·MX·GB·FR·ES·IT 7개. 주·도는 전부, 도시는 인구(15번째 칸) 50,000 이상. 이름을 공백·하이픈으로 나눠 소문자 a-z만 남긴 토큰
    (2026-12-30 #285부터 악센트를 영문 글자로 푼 뒤에 거른다).
  - 받은 날짜: 파일 시각으로 `cities15000.txt` 2026-06-19, `admin1CodesASCII.txt` 2026-06-20(내려받은 기록은 따로 없다 — 시각 외에는 확인 못 함).
  - 2026-11-13 확인: 스크립트의 `--geonames-only`(네트워크 없음)로 다시 만든 토큰 2,231개(주·도 184 + 도시 2,105 + 약어 5)가 원본 `sports_geo_raw.txt`에 모두 들어 있다.
    2026-12-30: 고친 스크립트로는 2,228개이고, 원본에 없는 것은 악센트를 푼 `cote`·`ile`·`michoacan`·`rhone`·`yucatan` 다섯뿐이다.
- **Wikidata** — <https://www.wikidata.org>, 라이선스 CC0 1.0.
  - 질의: 9개 리그(Premier League·Championship·League One·Ligue 1·Ligue 2·La Liga·La Liga 2·Serie A·Serie B — QID는 스크립트의 `LEAGUES`)에 속한
    축구 클럽(`wdt:P31 wd:Q476028; wdt:P118 <리그>`)의 영어 이름표, 그 클럽에서 뛴 사람(`wdt:P54`)의 영어 이름표. 질의 끝점 `query.wikidata.org/sparql`.
  - 선수 토큰은 5글자이면서 두벌식 모음 키(yuiophjklbnm)로 시작하거나, 6글자 이상일 때만 넣었다(오너 결정 — 한국어 충돌을 구조적으로 피한다).
  - 질의한 날짜는 원본 파일 시각으로 2026-06-20이다. Wikidata는 계속 바뀌므로 다시 질의하면 결과가 달라진다. 그날 결과 그대로의 사본은
    `sports_geo_raw.txt`뿐이다(아래 SHA). 리그별 행 수 등 실행 기록은 남아 있지 않다(확인 못 함).
- 다시 뽑기(2026-12-30, #284): 스크립트는 조회가 하나라도 실패하면(429·시간 초과·잘린 응답·0행) 아무것도 쓰지 않고 1로 끝난다. 늘 임시 파일에 다 쓴 뒤
  바꾸고, 이미 있는 파일은 `--replace`를 줘야 바꾼다. `--geonames-only`는 축구 이름이 빠진 결과라 `--out`을 함께 줘야 한다.
  새로 뽑을 때는 `--out`으로 다른 이름에 쓰고 `sports_geo_raw.txt`와 견준다(예전엔 실패해도 성공으로 끝나며 이 파일을 덮어썼다).
  - 2026-12-30에 같은 질의를 다시 해 보니 6월에 만든 사전 28,360낱말 가운데 611개가 나오지 않았다. 지금 질의에 안 잡히는 클럽(그사이 리그를 떠났거나, FC Barcelona·Chelsea처럼
    분류 `P31`이 `Q476028`이 아닌 것), 지금 팀에 우선 순위가 매겨져 예전 소속이 가려진 선수, 영어 없이 공용(`mul`) 이름표만 있는 선수가 빠진다.
    새로 뽑은 결과로 바꾸려면 질의부터 고쳐야 한다.
  - 세리에 B 선수 질의는 네 번 모두 응답이 중간에 잘렸고(HTTP 200), 끝에 `ORDER BY ?l`을 붙이니 끝까지 왔다.
- **악센트 글자(2026-12-30, #285).** 처음 스크립트는 a-z가 아닌 글자를 통째로 지워서 Atlético를 `atltico`, México를 `mxico`로 만들었고 바른 `atletico`는 사전에 없었다.
  지금은 악센트를 떼고(NFKD), 그것으로 안 풀리는 ø·ð·đ·ł·ı·æ·œ·þ·ß는 영문에서 쓰는 꼴로 바꾼 뒤 거른다.
  - 배포 사전은 새로 뽑지 않고 깨진 낱말만 바꿨다. 이름표마다 옛 방식과 새 방식의 꼴을 만들어, 옛 꼴이 6월 원본(`sports_geo_raw.txt`)에 있는 것만 짝지었다.
    깨진 낱말 1,605개를 빼고 빠져 있던 바른 낱말 1,505개를 넣었다(251개는 이미 있었다). 낱말별 대응과 이유는 `dictionary/records/2026-12-30-sports-geo-accents.tsv`.
  - 옛 꼴이 다른 이름의 바른 꼴이기도 한 53개(`sergio` — Sergiño)와 실제로 치는 말인 `len`·`slavia`는 빼지 않았다.
    푼 꼴이 전부 자모인 120개(`muller`·`odegaard`)는 이 사전의 원래 기준대로 넣지 않았다.
  - 이름표를 끝내 못 찾은 낱말은 40개이고, 그중 깨진 꼴로 보이는 다섯(`hernnde`·`moutinh`·`piazn`·`trgu`·`trguer`)은 그대로 두었다.
- 뒤 단계: `scripts/audit_wordlist.sh --candidates sports_geo_raw.txt --role broad`로 검역한 뒤 `class`가 `all_jamo`(완성 음절 0)인 줄을 뺀다.
  2026-11-13 재현: 30,696줄 → 3글자 이상 30,657 → 전부-자모 2,297 제외 → 28,360낱말, 그날의 배포 파일 본문과 정확히 같다. 그 파일은 web2와 다른 번들 사전 다섯 개를
  기준으로 다시 검역해도 Tier A/B 0이었다(소문자로만 쳐 본 검역이다). 2026-12-30: 대문자·숫자 뒤·조사 붙은 꼴까지 치는 검역(#284)으로 고친 파일을 보면
  Tier F·A는 0이고, B는 첫 글자나 전체를 대문자로 칠 때만 영어로 바뀌는 낱말이다. web2·다른 사전과 겹치는 낱말을 빼는 단계는 없었다(2026-11-13 파일의 2,325낱말이 web2에도 있다).
- 같은 폴더의 `geonames/cities7_raw.txt`·`cities7_tokens.txt`는 어떤 단계의 파일인지 확인 못 함(스크립트가 읽지 않는다).

| 파일 (`~/Downloads/HaneulDictSources/`) | SHA-256 (2026-11-13) |
|---|---|
| `extract_sports_geo.py` (옮기기 전 원본) | `708c321ba5f5f2e726fe658fd72345782cfb3d9263134e66ee03350c8e15005c` |
| `sports_geo_raw.txt` | `7965937ce7bc7e84aa0d39ed0b85f142089407dff0e2118f6ce7a11044a6d950` |
| `geonames/admin1CodesASCII.txt` | `34784457b76b988a669dff7c3e4b104e4902c0875643cff019281ac79dfa2992` |
| `geonames/cities15000.txt` | `b749806e0837280701909b43fa0617799a6cf4c415b71ee760efa1a892ebf1bb` |
| `geonames/cities15000.zip` | `042b21ce08bd547f50f8623e465a8248352e0f4b8a92b9c5f42b74b35f5ea092` |

---

## 6. 자연물 이름 (`english_names_extra.txt`·`english_supplement.txt`, 2026-12-30 · #292)

과일·채소·꽃·나무·그 밖의 식물·포유류·새·파충류와 양서류·물고기와 바다 생물·곤충·공룡과 고생물·개와 고양이 품종 이름이다. 자동 생성이 아니라 **골라서 더한 목록**이라 다시 만드는 스크립트는 없다. 넣은 낱말과 이유는 [등록 기록](records/2026-12-30-words-registration.tsv)이 정본이다.

| 자료 | 쓴 곳 | 라이선스 |
|---|---|---|
| 영어 위키백과 목록 쪽(동식물·품종·고생물 속) | 이름 | CC BY-SA 4.0 |
| 영어 위키낱말사전 | 이름·철자 확인 | CC BY-SA 4.0 |
| 위키데이터(영어 이름표·언어판 수) | 이름·얼마나 알려졌는지 | CC0 1.0 |

- 이름의 철자만 여러 출처를 맞대어 골랐고, 정의·설명은 가져오지 않았다.
- 공룡과 고생물은 위키백과 언어판이 15개 이상인 속 이름까지 넣었다. 나머지는 전문가만 쓰는 이름이라 뺐다.
- 한글 꼴이 우리말과 같은 것은 넣지 않았다: `ant`(뭇)·`corn`(채구)·`duck`(여차)·`cod`(챙)·`cork`(채가)·`worm`(재그)·`clam`(치므). `shark`(놈가)는 넣고 복수 `sharks`(놈간)는 `두 놈간에`와 겹쳐 뺐다.
- 두 낱말로 쓰는 것이 표준인 이름(`guinea pig`)은 붙여 쓴 철자를 넣지 않았다. 띄어 치면 낱말마다 바뀐다.

## 가공 시 참고 (제안 — 결정은 리뷰에서)

- **curated(clean-hangul 경로)**: NGSL stats.csv 기준 top-N + teaching 굴절형. 한국어 충돌 스윕
  (우리말샘 veto 파이프라인 재사용) 필수.
- **broad(깨진-hangul 경로)**: NGSL 전체 굴절형(research) + Census top-N 성씨 + SSA 합산 상위
  이름 + **SCOWL 70/US**(아포스트로피 단어 제외·소문자 정규화 — web2 대비 +75,665어, §4).
  깨진 한글 경로는 구조적으로 안전하므로 폭넓게.
- Census는 대문자, SSA는 Capitalized → 양쪽 다 소문자 정규화 필요.
- `Resources/IM/english_names_extra.txt`: 위 두 소스(미국 중심)가 못 덮는 국제 유명인 단어 시드 50개 — 검역(전원 Tier C) 후 머지된 최종본 (초안 파일은 정리됨).
- 2026-11-07 (#174) 오너 결정: 수작업 약어 `ansi`·`goty`·`emtek`·`totp`·`algo`·`rhel`·`gorm`을 `english_supplement`(curated)에서 `english_names_extra`(broad)로 내렸다. 멀쩡한 한글형이 구어·이름과 겹쳤다. 기록: `2026-11-07-demote174-registration.tsv`, 도달성 전·후 `2026-11-07-demote174-reach-before.csv`·`-after.csv`.

## 사전을 고친 뒤 번들 표 다시 만들기 (2026-11-07, #175 · #178)

입력기는 번들 영어 사전 여섯 개(`dict_manifest.tsv`의 목록)를 하나씩 읽지 않고, 그것을 합쳐 정렬한 표 `Resources/IM/english_bundled.txt` 하나로 찾는다. 표는 **생성 파일**이라 손으로 고치지 않는다. 입력은 manifest에 적힌 번들 사전뿐이고, web2(`/usr/share/dict/words`)는 넣지 않는다(오너 결정 2026-11-07 — 입력기가 시스템 파일을 그 자리에서 매핑한다).

사전을 추가·삭제하거나 `build_english_wordlists.py`로 재생성해 머지한 **뒤에는 반드시** 이 순서로 한다.

1. 사전 `Resources/IM/<이름>.txt`를 고친다. 사전 목록 자체를 바꾸면 `dictionary/dict_manifest.tsv`부터 고친다(정본).
2. `python3 scripts/build_english_table.py` — 표를 다시 쓴다. 필터는 `EnglishDetector.isWordLine`과 같다(첫 글자 a-z, 3자 이상, ASCII 알파벳만, 소문자화). 머리말의 `# count:`는 낱말 수와 맞아야 한다.
3. `python3 scripts/build_english_table.py --check` — 표가 번들 사전 합집합과 다르면 실패한다(파일을 쓰지 않는다).
4. `bash scripts/run_ime_tests.sh`와 `bash scripts/audit_wordlist.sh --smoke` — 표가 어긋나거나 번들 설정이 어긋나면 둘 다 실패한다. `scripts/test_bundle_dictionaries.py`가 표 ⊆ 합집합과 합집합 ⊆ 표, `project.yml` 입력기 리소스의 제외 목록(= manifest의 broad 전용 사전)을 대조한다.
5. 빌드한 번들은 `python3 scripts/verify_license_resources.py <앱 경로>`로 확인한다. 표가 번들에서 빠지면 오류 없이 번들 사전 낱말이 변환되지 않는다.

표를 다시 만들지 않고 사전만 고쳐 커밋하면 변환이 조용히 옛 낱말로 남는다 — 그래서 시험이 막는다.

## 부록: exclusions 정본 위치 (2026-06-10)

검역 탈락 결정 기록의 정본은 이 폴더에 보존된다.
2026-11-13 정정(#225, 리뷰 english-dict-F-5): 예전엔 여기에 `~/Downloads/HaneulDictSources/`를 "통째로 지워도 된다"고 적었다. 그 폴더에는
지명·축구 사전의 생성 스크립트(유일한 사본이었다 — 이제 `scripts/extract_sports_geo.py`)와 그날 Wikidata 질의 결과(`sports_geo_raw.txt`,
다시 질의하면 달라진다)가 있었다. 지우지 않는다. NGSL·Census·SSA·SCOWL 원본은 2026-11-13 이 Mac에 없다 — 위 각 절의 URL과 SHA-256으로 다시 받는다.
- `dictionary/exclusions.txt` — theory(소대교 충돌) + 인명 전부-자모 2,685
- `dictionary/scowl_exclusions_alljamo4.txt` — SCOWL ≤4자모 전부-자모 826 (btw·lol류)
  - 2026-11-08 (#194): 오너 요청으로 bio와 쓰는 말 93개를 수작업 사전에 다시 넣었다. 재생성해도 제외 목록은 SCOWL diff에만 적용되므로 그대로 남는다. 기록: `dictionary/records/2026-11-08-shortwords-registration.tsv`, `exclusion_overlap_baseline.tsv`.
재생성 시: `build_english_wordlists.py --exclude dictionary/exclusions.txt`,
SCOWL diff에는 `comm -23 ... dictionary/scowl_exclusions_alljamo4.txt` (위 §4 레시피).

2026-11-07 (#174): 생성기는 NGSL·인명 후보에만 제외 목록을 적용한다. 배포 사전 전체와 제외 목록의 겹침은
`dictionary/exclusion_overlap_baseline.tsv`가 그날 값으로 고정하고, 새 겹침이 생기면 `scripts/run_ime_tests.sh`가 실패한다.
