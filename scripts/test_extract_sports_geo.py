#!/usr/bin/env python3
"""2026-12-30 (#284, 리뷰 46): extract_sports_geo.py가 조회에 실패했을 때 원본을 덮어쓰지 않는지 본다.

2026-12-30 (#285, 리뷰 45): 악센트 글자를 지우지 않고 영문 글자로 푸는지도 본다(Atlético → atletico. 예전엔 atltico).
배포 사전이 그 기록(dictionary/records/2026-12-30-sports-geo-accents.tsv)대로 고쳐져 있는지도 대조한다.

네트워크는 쓰지 않는다 — 가짜 curl을 PATH 앞에 두고 임시 원본 폴더에서만 돌린다(test_postinstall_probe.py와 같은 방식).
scripts/run_ime_tests.sh가 함께 돌린다.
"""
import importlib.util
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

sys.dont_write_bytecode = True
root = Path(__file__).resolve().parents[1]
SCRIPT = root / "scripts/extract_sports_geo.py"
OLD_RAW = "그날 결과\n하나뿐인 사본\n"
passed = 0


def check(condition, label, detail=""):
    global passed
    assert condition, (label, detail)
    passed += 1


# FAKE_BAD에 든 글자가 주소에 있으면 그 조회만 망가뜨린다. 부른 주소는 기록해 '조회 전에 멈췄는지'를 본다.
FAKE_CURL = """#!/bin/bash
url="${!#}"
echo "$url" >> "$FAKE_LOG"
if [[ -n "${FAKE_BAD:-}" && "$url" == *"$FAKE_BAD"* && ( -z "${FAKE_BAD_KIND:-}" || "$url" == *"$FAKE_BAD_KIND"* ) ]]; then
  case "$FAKE_HOW" in
    429) echo "<html>Too Many Requests</html>"; exit 0 ;;
    dead) exit 28 ;;
    cut) echo '{"results":{"bindings":[{"l":{"value":"Half'; exit 0 ;;
    empty) echo '{"results":{"bindings":[]}}'; exit 0 ;;
  esac
fi
if [[ "$url" == *P54* ]]; then label="Péter Fixturesson"; else label="Atlético Rovers"; fi
echo "{\\"results\\":{\\"bindings\\":[{\\"l\\":{\\"value\\":\\"$label\\"}}]}}"
"""


def make_source(work):
    source = Path(work, "source")
    geo = source / "geonames"
    geo.mkdir(parents=True)
    # admin1: 코드 \t 이름 \t ASCII 이름 \t id
    (geo / "admin1CodesASCII.txt").write_text(
        "US.CA\tCalifornia\tCalifornia\t1\nKR.11\tSeoul\tSeoul\t2\nMX.15\tMéxico\tMexico\t3\n", encoding="utf-8")
    row = ["0", "Springfield", "Springfield", "", "0", "0", "P", "PPL", "US", "", "", "", "", "", "60000", "", "", "", ""]
    small = ["1", "Tinyville", "Tinyville", "", "0", "0", "P", "PPL", "US", "", "", "", "", "", "20000", "", "", "", ""]
    (geo / "cities15000.txt").write_text("\t".join(row) + "\n" + "\t".join(small) + "\n", encoding="utf-8")
    return source


def run(work, source, *args, **fake):
    log = Path(work, "curl.log")
    log.write_text("")
    env = {**os.environ, "PATH": f"{Path(work, 'bin')}:{os.environ['PATH']}", "FAKE_LOG": str(log),
           "PYTHONDONTWRITEBYTECODE": "1", **fake}
    result = subprocess.run([sys.executable, str(SCRIPT), "--srcdir", str(source), *args],
                            capture_output=True, text=True, env=env)
    return result, len(log.read_text().splitlines())


with tempfile.TemporaryDirectory(prefix="haneul-sports-geo-") as work:
    bin_dir = Path(work, "bin"); bin_dir.mkdir()
    (bin_dir / "curl").write_text(FAKE_CURL); (bin_dir / "curl").chmod(0o755)
    source = make_source(work)
    raw = source / "sports_geo_raw.txt"

    def files():
        return sorted(p.name for p in source.iterdir())

    # 1) 모두 성공 → 다 쓴 파일 하나만 남는다
    result, calls = run(work, source)
    check(result.returncode == 0 and calls == 18, "정상 추출", (result.returncode, calls, result.stderr))
    football = {"atletico", "rovers", "peter", "fixturesson"}
    expected = {"california", "mexico", "springfield", "esc", "ctrl", "alt", "var", "ufc"} | football
    check(set(raw.read_text().split()) == expected, "정상 추출 내용", raw.read_text())
    check(files() == ["geonames", "sports_geo_raw.txt"], "정상 추출 뒤 임시 파일 없음", files())

    # 2) 조회가 하나라도 실패하면 아무것도 쓰지 않고 실패로 끝난다(클럽·선수 · 429 · 끊김 · 잘린 응답 · 0행)
    for how in ("429", "dead", "cut", "empty"):
        for kind in ("", "P54"):
            raw.write_text(OLD_RAW)
            result, _ = run(work, source, "--replace", FAKE_BAD="Q13394", FAKE_BAD_KIND=kind, FAKE_HOW=how)
            label = f"조회 실패({how}, {'선수' if kind else '클럽+선수'})"
            check(result.returncode == 1, f"{label}: 실패로 끝난다", (result.returncode, result.stderr[-300:]))
            check(raw.read_text() == OLD_RAW and files() == ["geonames", "sports_geo_raw.txt"], f"{label}: 원본 그대로", files())
            check("Ligue1" in result.stderr, f"{label}: 실패한 리그를 알린다", result.stderr[-300:])

    # 3) 원본이 이미 있으면 묻지 않고 바꾸지 않는다 — 조회 전에 멈춘다. --replace면 바꾼다.
    raw.write_text(OLD_RAW)
    result, calls = run(work, source)
    check(result.returncode == 2 and calls == 0 and raw.read_text() == OLD_RAW, "이미 있는 원본은 그대로", (result.returncode, calls))
    result, _ = run(work, source, "--replace")
    check(result.returncode == 0 and set(raw.read_text().split()) == expected, "--replace는 다 받은 뒤 바꾼다", result.stderr[-300:])

    # 4) --geonames-only는 축구 이름이 빠진 결과라 기본 경로에 쓰지 않는다
    raw.unlink()
    result, calls = run(work, source, "--geonames-only")
    check(result.returncode == 2 and calls == 0 and not raw.exists(), "--geonames-only는 --out 없이 쓰지 않는다", result.stderr[-300:])
    partial = Path(work, "geonames_only.txt")
    result, calls = run(work, source, "--geonames-only", "--out", str(partial))
    check(result.returncode == 0 and calls == 0 and set(partial.read_text().split()) == expected - football,
          "--geonames-only --out", (result.returncode, calls, result.stderr[-300:]))

    # 5) 쓰는 도중 멈춰도 원래 파일이 남고 임시 파일은 치운다
    spec = importlib.util.spec_from_file_location("extract_sports_geo", SCRIPT)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)

    def interrupted():
        yield "first"
        raise OSError("disk full")
    raw.write_text(OLD_RAW)
    try:
        module.write_words(str(raw), interrupted())
        stopped = False
    except OSError:
        stopped = True
    check(stopped and raw.read_text() == OLD_RAW and files() == ["geonames", "sports_geo_raw.txt"], "쓰다가 멈춰도 원본 그대로", files())
    # 6) 2026-12-30 (#285, 리뷰 45): 악센트는 떼고, 악센트로 풀리지 않는 글자는 영문에서 쓰는 꼴로 바꾼다
    for label, words in [
        ("Thomas Müller", ["thomas", "muller"]), ("Rhône-Alpes", ["rhone", "alpes"]), ("Me\u0301xico", ["mexico"]),
        ("Martin Ødegaard", ["martin", "odegaard"]), ("Łukasz Fabiański", ["lukasz", "fabianski"]),
        ("Kevin Großkreutz", ["kevin", "grosskreutz"]), ("Simon Kjær", ["simon", "kjaer"]), ("Sacré-Cœur", ["sacre", "coeur"]),
        ("Jóhann Guðmundsson", ["johann", "gudmundsson"]), ("Þórir", ["thorir"]), ("Đorđević", ["dordevic"]),
        ("Kenan Yıldız", ["kenan", "yildiz"]), ("İlkay", ["ilkay"]), ("Aaron O'Neill Jr.", ["aaron", "oneill", "jr"]),
    ]:
        check(module.toks(label) == words, f"악센트 풀기: {label}", module.toks(label))

    # 7) 2026-12-30 (#285): 배포 사전이 기록대로다 — 옛 원본(sports_geo_raw.txt)으로 다시 만들어 덮으면 깨진 낱말이 돌아온다
    shipped = {line for line in (root / "Resources/IM/english_sports_geo.txt").read_text(encoding="utf-8").splitlines() if line[:1] != "#"}
    record = [line.split("\t") for line in
              (root / "dictionary/records/2026-12-30-sports-geo-accents.tsv").read_text(encoding="utf-8").splitlines() if line[:1] != "#"][1:]
    check(len(record) > 1000, "악센트 기록을 읽었다", len(record))
    wrong = [row for row in record if row[2] not in module.toks(row[4]) or row[0] not in [re.sub("[^a-z]", "", t) for t in re.split("[ -]", row[4].lower())]]
    check(not wrong, "기록의 old·new가 이름표에서 옛 방식·지금 방식으로 나온 꼴이다", wrong[:5])
    back = sorted({row[0] for row in record if row[1] == "removed"} & shipped)
    check(not back, "뺀 깨진 낱말이 배포 사전에 없다", back[:8])
    gone = sorted({row[2] for row in record if row[3] in ("added", "already_listed")} - shipped)
    check(not gone, "바른 낱말이 배포 사전에 있다", gone[:8])
print(f"Sports/geo extractor: {passed} passed, 0 failed")
