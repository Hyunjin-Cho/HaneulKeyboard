#!/usr/bin/env python3
"""2026-11-07 (#175): 빌드 없이 잡을 수 있는 번들 사전 사고를 여기서 막는다.

1. 번들 표가 번들 사전 합집합과 정확히 같은가. 오너 결정으로 web2 낱말은 저장소와 앱에 들어가면 안 된다.
2. project.yml의 입력기 리소스와 제외 목록이 dictionary/dict_manifest.tsv와 맞는가.
   표가 번들에서 빠지면 오류 없이 번들 사전 낱말이 변환되지 않는다.
3. scripts/verify_license_resources.py가 표 누락·낡은 사본을 거부하는가(가짜 번들로 확인한다).
   2026-11-07 (#178): 가짜 입력기에도 실제로 컴파일한 작은 실행 파일을 넣는다 — 검증기가 입력기 바이너리의 네트워크 심볼도 보기 때문이다.
4. 2026-12-30 (#284, 리뷰 53): Resources/IM 폴더와 입력기 번들에 정해진 이름 말고 다른 자료 파일이 없는가. project.yml이 폴더를 통째로 실어서
   끊긴 추출이 남긴 korean_words.txt.tmp나 web2 사본이 그대로 앱에 들어간다.
   2026-12-30 (#305): OnePercent의 한국어 문구·언어 선언·MIT 고지가 빠지거나 입력기에 들어간 것도 거부하는가.
scripts/run_ime_tests.sh가 함께 돌린다.
"""
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parents[1]
VERIFY = ROOT / "scripts/verify_license_resources.py"
sys.path.insert(0, str(ROOT / "scripts"))
from build_english_table import TABLE, bundled_words, manifest_rows  # noqa: E402
from verify_license_resources import FILES, IME_DICTIONARIES, ONEPERCENT_BUNDLE, check_onepercent_notice, stray_files  # noqa: E402
from test_ime_no_network import compile_benign, swiftc  # noqa: E402

failures = 0
checks = 0


def check(condition, label):
    global failures, checks
    checks += 1
    if not condition:
        failures += 1
        print(f"FAIL {label}")


def runtime_resources():
    """입력기 코드가 번들에서 이름으로 찾는 자료 파일 — 검증 목록과 견줄 독립된 근거다."""
    names = set()
    for source in sorted((ROOT / "IMESources").glob("*.swift")):
        text = source.read_text(encoding="utf-8")
        names |= {f"{name}.{kind}" for name, kind in
                  re.findall(r'forResource: "([^"]+)",\s*(?:ofType|withExtension): "([^"]+)"', text)}
        for listed in re.findall(r"static let curatedWordlistNames = \[([^\]]*)\]", text):
            names |= {f"{name}.txt" for name in re.findall(r'"([^"]+)"', listed)}
    return names


def check_table():
    lines = TABLE.read_text(encoding="ascii").splitlines()
    body = [line for line in lines if not line.startswith("#")]
    header = [line for line in lines if line.startswith("#")]
    allowed = bundled_words()
    foreign = sorted(set(body) - allowed)
    missing = sorted(allowed - set(body))
    check(not foreign, f"표 ⊆ 번들 사전 합집합: 번들 사전에 없는 낱말 {foreign[:10]}")
    check(not missing, f"번들 사전 합집합 ⊆ 표: 빠진 낱말 {missing[:10]}")
    check(body == sorted(set(body)), "표: 바이트 순 정렬, 중복 없음")
    check(f"# count: {len(body)}" in header, "표: count 머리글")
    check(any("NOT included" in line and "eb2" in line for line in header), "표 머리글: web2가 포함되지 않는다고 적는다")
    check(not (ROOT / "dictionary/web2_snapshot.txt").exists(), "저장소에 web2 사본을 두지 않는다")
    result = subprocess.run([sys.executable, str(ROOT / "scripts/build_english_table.py"), "--check"], capture_output=True, text=True)
    check(result.returncode == 0, "build_english_table.py --check 통과")


def ime_resource_block():
    """입력기 타깃의 `- path: Resources/IM` 항목에 딸린 줄들."""
    text = (ROOT / "project.yml").read_text(encoding="utf-8")
    target = text.split("\n  HaneulKeyboardIM:\n", 1)[1]
    target = target.split("\n    info:\n", 1)[0]
    match = re.search(r"\n( *)- path: Resources/IM\n((?:\1  .*\n|\1    .*\n)*)", target + "\n")
    return match.group(2) if match else None


def check_project():
    block = ime_resource_block()
    check(block is not None, "project.yml: 입력기 타깃에 Resources/IM 항목이 있다")
    if block is None:
        return
    check("buildPhase: resources" in block, "project.yml: Resources/IM이 리소스 단계다")
    excluded = set(re.findall(r"^\s*- (\S+)\s*$", block, re.M))
    rows = manifest_rows()
    broad_only = {f"{name}.txt" for name, role in rows if role == "broad"}
    curated = {f"{name}.txt" for name, role in rows if role == "curated"}
    check(bool(curated), "manifest: curated 사전이 있다")
    check(excluded == broad_only, f"project.yml: 제외 목록이 manifest의 broad 전용과 같다 ({sorted(excluded ^ broad_only)})")
    for name in sorted(IME_DICTIONARIES):
        check(name not in excluded, f"project.yml: 런타임이 읽는 {name}를 제외하지 않는다")
        check((ROOT / "Resources/IM" / name).is_file(), f"Resources/IM에 {name}가 있다")
    check(IME_DICTIONARIES == runtime_resources(),
          f"검증 목록이 입력기 코드가 번들에서 읽는 파일과 같다 ({sorted(IME_DICTIONARIES ^ runtime_resources())})")
    # XcodeGen은 .DS_Store만 스스로 건너뛰고 확장자가 낯선 파일·하위 폴더의 파일도 전부 싣는다(2026-12-30 생성한 프로젝트로 확인).
    stray = [name for name in stray_files(ROOT / "Resources/IM", IME_DICTIONARIES | excluded) if Path(name).name != ".DS_Store"]
    check(not stray, f"Resources/IM: 입력기 번들에 딸려 갈 정해지지 않은 파일이 없다 {stray[:8]}")
    # 메인 앱은 영어 사전을 싣지 않는다. 표를 메인 앱에 잘못 넣으면 번들만 커진다.
    app_target = (ROOT / "project.yml").read_text(encoding="utf-8").split("\n  HaneulKeyboardIM:\n", 1)[0]
    check("Resources/IM\n" not in app_target and "english_bundled" not in app_target, "project.yml: 메인 앱에 영어 표를 넣지 않는다")


def fake_ime(root, executable, drop=None, stale=None, extra=None):
    resources = root / "HaneulKeyboardIM.app/Contents/Resources"
    resources.mkdir(parents=True)
    macos = root / "HaneulKeyboardIM.app/Contents/MacOS"
    macos.mkdir(parents=True)
    shutil.copy2(executable, macos / "HaneulKeyboardIM")
    for name, source in FILES.items():
        (resources / name).write_bytes(source.read_bytes())
    for name in IME_DICTIONARIES:
        if name == drop:
            continue
        data = (ROOT / "Resources/IM" / name).read_bytes()
        (resources / name).write_bytes(b"# stale\n" + data if name == stale else data)
    # 그림과 언어 폴더는 이름을 대조하지 않는다 — 온전한 번들에도 있다.
    (resources / "haneul@2x.png").write_bytes(b"png")
    (resources / "ko.lproj").mkdir()
    (resources / "ko.lproj/InfoPlist.strings").write_text("", encoding="utf-8")
    if extra:
        (resources / extra).parent.mkdir(exist_ok=True)
        (resources / extra).write_text("가\n", encoding="utf-8")
    return root / "HaneulKeyboardIM.app"


def fake_app(root, executable, drop_license=None, language="ko", updater_text="ko.lproj", **ime):
    app = root / "HaneulKeyboard.app"
    resources = app / "Contents/Resources"
    resources.mkdir(parents=True)
    for name, source in FILES.items():
        (resources / name).write_bytes(source.read_bytes())
    # 2026-11-12 (#228): 메인 앱에는 글꼴 OFL 사본도 실린다(verify_license_resources가 같은 바이트인지 본다).
    for source in sorted((ROOT / "Resources/Onboarding").glob("*-OFL.txt")):
        if source.name != drop_license:
            (resources / source.name).write_bytes(source.read_bytes())
    # 2026-12-30 (#305): 업데이트 화면의 한국어 문구와 앱의 언어 선언. Xcode는 문구 묶음 안에 Contents/Resources를 만든다.
    (app / "Contents/Info.plist").write_bytes(plistlib.dumps({"CFBundleDevelopmentRegion": language, "CFBundleLocalizations": [language]}))
    text = resources / ONEPERCENT_BUNDLE / "Contents/Resources" / updater_text / "Localizable.strings"
    text.parent.mkdir(parents=True)
    text.write_text('"ui.cancel" = "취소";', encoding="utf-8")
    helpers = app / "Contents/Helpers"
    helpers.mkdir()
    fake_ime(helpers, executable, **ime)
    return app


def notice_accepted(text):
    try:
        check_onepercent_notice(text)
        return True
    except SystemExit:
        return False


def verifies(path):
    return subprocess.run([sys.executable, str(VERIFY), str(path)], capture_output=True, text=True).returncode == 0


def check_verifier():
    with tempfile.TemporaryDirectory(prefix="haneul-bundle-check-") as scratch:
        base = Path(scratch)

        def fresh(name):
            path = base / name
            path.mkdir()
            return path

        benign = compile_benign(base)
        networked = swiftc(base, "socket-binary", "import Darwin\nlet fd = socket(AF_INET, SOCK_STREAM, 0)\nprint(fd)\n")

        check(verifies(fake_ime(fresh("ok-ime"), benign)), "검증: 온전한 입력기 통과")
        check(verifies(fake_app(fresh("ok-app"), benign)), "검증: 온전한 앱 + 내장 입력기 통과")
        check(not verifies(fake_app(fresh("no-ofl-app"), benign, drop_license="MaruBuri-OFL.txt")), "검증: 앱에 글꼴 OFL 사본이 없으면 실패")
        check(not verifies(fake_ime(fresh("no-table"), benign, drop="english_bundled.txt")), "검증: 입력기에 표가 없으면 실패")
        check(not verifies(fake_app(fresh("no-table-app"), benign, drop="english_bundled.txt")), "검증: 내장 입력기에 표가 없으면 실패")
        check(not verifies(fake_ime(fresh("stale"), benign, stale="english_bundled.txt")), "검증: 낡은 표면 실패")
        check(not verifies(fake_ime(fresh("no-curated"), benign, drop="english_common.txt")), "검증: curated 사전이 없으면 실패")
        for index, extra in enumerate(["korean_words.txt.tmp", "web2_snapshot.txt", "words", "english_modern.txt", "old/backup.json"]):
            check(not verifies(fake_ime(fresh(f"extra-{index}"), benign, extra=extra)), f"검증: 입력기에 정해지지 않은 파일이 있으면 실패({extra})")
        check(not verifies(fake_app(fresh("extra-app"), benign, extra="korean_words.txt.tmp")), "검증: 내장 입력기에 남은 임시 파일이 있으면 실패")
        check(not verifies(fake_ime(fresh("networked"), networked)), "검증: 입력기 바이너리가 네트워크 심볼을 쓰면 실패")
        check(not verifies(fake_app(fresh("networked-app"), networked)), "검증: 내장 입력기 바이너리가 네트워크 심볼을 쓰면 실패")
        check(not verifies(fake_app(fresh("no-korean"), benign, updater_text="en.lproj")), "검증: 업데이트 화면의 한국어 문구가 없으면 실패")
        check(not verifies(fake_app(fresh("english-app"), benign, language="en")), "검증: 메인 앱이 한국어 앱이라고 알리지 않으면 실패")
        updater_in_ime = fake_app(fresh("updater-in-ime"), benign)
        shutil.copytree(updater_in_ime / "Contents/Resources" / ONEPERCENT_BUNDLE,
                        updater_in_ime / "Contents/Helpers/HaneulKeyboardIM.app/Contents/Resources" / ONEPERCENT_BUNDLE)
        check(not verifies(updater_in_ime), "검증: 입력기에 OnePercent가 들어가면 실패")
        thanks = FILES["ACKNOWLEDGEMENTS.md"].read_text(encoding="utf-8")
        check(notice_accepted(thanks), "검증: 감사의 글에 OnePercent의 MIT 고지")
        check(not notice_accepted(thanks.replace("### OnePercent\n", "### Other\n", 1)), "검증: 한쪽 언어에만 있으면 실패")
        check(not notice_accepted(thanks.replace("Copyright (c) 2026 Hyunjin Cho\n\nPermission", "Permission", 1)), "검증: 저작권 줄이 없으면 실패")
        # 2026-12-30 (#323): 아는 네트워크 이름이 없어도 쓰기로 한 목록에 없는 것(여기선 다른 프로그램을 켜는 posix_spawn)을 쓰면 거부한다.
        spawning = swiftc(base, "spawn-binary", "import Darwin\nvar child: pid_t = 0\nprint(posix_spawn(&child, \"/usr/bin/true\", nil, nil, nil, nil))\n")
        check(not verifies(fake_ime(fresh("spawning"), spawning)), "검증: 입력기 바이너리가 목록에 없는 것을 쓰면 실패")
        no_exe = fresh("no-exe")
        shutil.rmtree(fake_ime(no_exe, benign) / "Contents/MacOS")
        check(not verifies(no_exe / "HaneulKeyboardIM.app"), "검증: 입력기 실행 파일이 없으면 실패")


def check_generator_dedupe():
    """2026-11-13 (#225, 리뷰 english-dict-F-1): 생성기가 '이미 있는 낱말'로 세는 기준은 입력기와 같아야 한다.

    입력기는 시스템 낱말 파일에서 소문자로 시작하는 줄만 읽는다(January·David 줄은 건너뛴다). 생성기가 그 파일을 전부 소문자로 바꿔
    세면 january·david가 '이미 있음'으로 빠져 어느 사전에도 없게 된다.
    """
    try:
        import build_english_wordlists as gen
        already_present = gen.already_present
    except (ImportError, AttributeError) as error:
        check(False, f"생성기: already_present를 불러올 수 없다 ({error})")
        return
    with tempfile.TemporaryDirectory(prefix="haneul-dedupe-check-") as scratch:
        words = Path(scratch) / "words"
        words.write_text("January\nmarch\nMarch\nDavid\napple\nmarCh\nab\nO'brien\n", encoding="utf-8")
        present = already_present(set(), [str(words), str(Path(scratch) / "none.txt")])
        check(present == {"march", "apple"}, f"생성기: 시스템 파일은 소문자로 시작하는 줄만 '이미 있음'으로 센다 ({sorted(present)})")
        names = {"january", "david", "march", "apple", "smith"}
        check(names - present == {"january", "david", "smith"}, "생성기: 대문자 줄로만 있는 낱말은 중복 제거로 빠지지 않는다")
        check(already_present({"smith"}, [str(words)]) >= {"smith", "march"}, "생성기: NGSL은 그대로 '이미 있음'에 들어간다")


check_table()
check_project()
check_generator_dedupe()
check_verifier()
print(f"bundle dictionaries: {checks - failures} passed, {failures} failed")
sys.exit(1 if failures else 0)
