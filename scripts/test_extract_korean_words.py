#!/usr/bin/env python3
"""2026-12-30 (#284, 리뷰 48): extract_korean_words.py가 줄어든 결과로 한국어 보호 사전을 바꾸지 않는지 본다.

원본 덤프(저장소 밖, 약 1.8GB)는 쓰지 않는다 — 작은 JSON 묶음을 임시 폴더에 만들고 경로·기준 상수만 바꿔 실제 main()을 돌린다.
scripts/run_ime_tests.sh가 함께 돌린다.
"""
import contextlib
import importlib.util
import io
import json
from pathlib import Path
import sys
import tempfile

sys.dont_write_bytecode = True
root = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("extract_korean_words", root / "scripts/extract_korean_words.py")
tool = importlib.util.module_from_spec(spec)
spec.loader.exec_module(tool)
passed = 0


def check(condition, label, detail=""):
    global passed
    assert condition, (label, detail)
    passed += 1


# 배포본과 같은 기준·머리말 — 상수를 바꾸기 전에 본다. 머리말이 어긋나면 다시 만들 때 라이선스 줄이 말없이 빠진다.
shipped = (root / "Resources/IM/korean_words.txt").read_text(encoding="utf-8")
shipped_words = tool.read_words(root / "Resources/IM/korean_words.txt")
check(Path(tool.OUT).resolve() == (root / "Resources/IM/korean_words.txt").resolve(), "기본 출력 = 번들 사전", tool.OUT)
check((tool.EXPECTED_FILES, tool.MAX_LOST_PERCENT, tool.MIN_WORDS) == (25, 1.0, 500_000), "기본 기준")
check(shipped.startswith(tool.header(len(shipped_words)) + "가\n"), "다시 만들어도 머리말이 지금 파일과 같다", shipped[:400])


def item(word, kind="일반어"):
    return {"wordinfo": {"word": word}, "senseinfo": {"type": kind}}


def syllables(n):
    """서로 다른 두 글자 낱말 n개(완성 음절)."""
    return [chr(0xAC00 + i // 100) + chr(0xAC00 + i % 100 * 28) for i in range(n)]


with tempfile.TemporaryDirectory(prefix="haneul-korean-words-") as work:
    source, target = Path(work, "dump"), Path(work, "out/korean_words.txt")
    source.mkdir(); target.parent.mkdir()
    tool.SRC_DIR, tool.OUT = str(source), str(target)
    tool.EXPECTED_FILES, tool.MIN_WORDS = 2, 50
    base = syllables(400)
    noise = [item("가다", "북한어"), item("가다", "방언"), item("가다", "방언"), item("나ㅏ"), item("가 나"), item("가·나"), item("3차"),
             item("가나다라마바사"), item(""), {"wordinfo": {"word": "다"}, "senseinfo": []}]

    def dump(first, second):
        for name, items in (("1_200.json", first), ("1_400.json", second)):
            Path(source, name).write_text(json.dumps({"channel": {"item": items}}, ensure_ascii=False), encoding="utf-8")

    def run(*args):
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            try:
                code = tool.main(list(args))
            except SystemExit as stop:   # argparse·sys.exit(글)도 실패로 센다
                code = stop.code if isinstance(stop.code, int) else 1
                err.write("" if isinstance(stop.code, int) else str(stop.code))
        return code or 0, out.getvalue() + err.getvalue()

    def previous(words):
        target.write_text(tool.header(len(words)) + "".join(w + "\n" for w in sorted(words)), encoding="utf-8")
        return target.read_bytes()

    def files():
        return sorted(p.name for p in target.parent.iterdir())

    first, second = [item(w) for w in base[:200]], [item(w) for w in base[200:]]

    # 1) 정상: 바뀐 파일의 내용·머리말, 이유별 개수
    previous(base)
    dump(first + noise, second + [item("가-나^다")])      # 결합 기호(^ -)는 예전처럼 떼고 넣는다
    code, out = run()
    check(code == 0, "정상 추출", out)
    check(target.read_text(encoding="utf-8") == tool.header(401) + "".join(w + "\n" for w in sorted(base + ["가나다"])), "정상 추출 내용")
    check(files() == ["korean_words.txt"], "임시 파일 없음", files())
    for reason, count in [("구분이 '방언'", 2), ("구분이 '북한어'", 1), ("구분이 '(없음)'", 1), ("7음절 이상", 1), ("띄어쓰기", 1),
                          ("숫자", 1), ("자모·옛한글", 1), ("그 밖의 글자", 1), ("빈 표제어", 1)]:
        check(any(line.split(":")[0].strip() == reason and line.rsplit(":", 1)[1].strip() == f"{count:,}개" for line in out.splitlines() if ":" in line),
              f"버린 이유: {reason} {count}개", out)
    check("사라진 낱말 0개" in out and "새 낱말 1개" in out, "직전 파일과 비교", out)

    # 2) 작은 마지막 파일이 빠졌다(사라진 비율 0.5%라 비율로는 못 잡는다) — 파일 수로 읽기 전에 멈춘다
    before = previous(base)
    dump(first + second[:-2], second[-2:])
    Path(source, "1_400.json").unlink()
    code, out = run()
    check(code != 0 and target.read_bytes() == before and "입력 JSON이 1개" in out and "2개여야" in out and "누적" not in out,
          "입력 파일 수가 다르면 바꾸지 않는다", out)

    # 3) 일부 파일의 형식이 바뀌었다(구분 칸이 사라짐) — 총수는 하한을 넘지만 절반이 사라진다
    dump(first, [{"wordinfo": {"word": w}, "sense": {"type": "일반어"}} for w in base[200:]])
    code, out = run()
    check(code != 0 and target.read_bytes() == before and files() == ["korean_words.txt"], "많이 사라지면 바꾸지 않는다", out)
    check("사라진 낱말 200개(50.00%)" in out and "(없음)" in out, "사라진 수와 이유를 보여 준다", out)

    # 4) 기준 근처: 400개 중 4개(1.00%)까지는 바꾸고 5개(1.25%)는 멈춘다. --max-lost로 넘길 수 있다.
    dump(first[4:], second)
    code, out = run()
    check(code == 0 and "사라진 낱말 4개(1.00%)" in out and base[0] in out, "1%까지는 바꾼다", out)
    before = previous(base)
    dump(first[5:], second)
    code, out = run()
    check(code != 0 and target.read_bytes() == before and "사라진 낱말 5개(1.25%)" in out, "1%를 넘으면 멈춘다", out)
    code, out = run("--max-lost", "2")
    check(code == 0 and len(tool.read_words(target)) == 395, "확인한 뒤 --max-lost로 바꾼다", out)

    # 5) 다른 곳에 써도 비교는 번들 사전과 한다(번들 사전은 그대로)
    before = previous(base)
    dump(first, second + [item("하늘")])
    other = Path(work, "preview.txt")
    code, out = run("--out", str(other))
    check(code == 0 and target.read_bytes() == before and "새 낱말 1개" in out and "하늘" in tool.read_words(other), "--out은 번들 사전을 건드리지 않는다", out)

    # 6) 하한과, 쓰다가 멈춘 경우
    tool.MIN_WORDS = 500
    code, out = run()
    check(code != 0 and target.read_bytes() == before, "최소 낱말 수보다 적으면 바꾸지 않는다", out)
    tool.MIN_WORDS = 50
    real_replace = tool.os.replace

    def broken(*_):
        raise OSError("disk full")
    tool.os.replace = broken
    try:
        run()
        stopped = False
    except OSError:
        stopped = True
    finally:
        tool.os.replace = real_replace
    check(stopped and target.read_bytes() == before and files() == ["korean_words.txt"], "쓰다가 멈춰도 원래 파일이 남고 임시 파일을 치운다", files())
print(f"Korean word extractor: {passed} passed, 0 failed")
