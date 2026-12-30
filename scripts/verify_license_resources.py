#!/usr/bin/env python3
"""2026-10-10: 배포 앱/내장·단독 IME의 고지 원문 누락·오래된 사본을 거부한다.
2026-11-07 (#175): 입력기가 런타임에 읽는 사전도 같은 방식으로 본다. 표가 빠지면 오류 없이 번들 사전 낱말이 변환되지 않는다.
2026-11-07 (#178, 리뷰 security-overlap-F-4): 입력기 바이너리가 네트워크 심볼·프레임워크를 가져다 쓰지 않는지 `nm -u`·`otool -L`로 본다.
PRIVACY.md 2번의 '입력기에는 네트워크 코드가 없다'는 약속을 빌드된 결과물에서 기계로 지키는 자리다.
2026-12-30 (#284, 리뷰 53): 입력기에 정해진 고지·사전 말고 다른 자료 파일이 더 실려 있어도 거부한다.
2026-12-30 (#305): 업데이트를 맡는 OnePercent가 메인 앱에만, 한국어 문구·MIT 고지와 함께 들어 있는지 본다."""
import argparse
import plistlib
import re
import subprocess
from pathlib import Path

from build_english_table import TABLE, manifest_rows

ROOT = Path(__file__).resolve().parents[1]
FILES = {
    "LICENSE": ROOT / "LICENSE",
    "NOTICE": ROOT / "NOTICE",
    "ACKNOWLEDGEMENTS.md": ROOT / "ACKNOWLEDGEMENTS.md",
    "HaneulKeyboard-MIT-legacy.txt": ROOT / "LICENSES/HaneulKeyboard-MIT-legacy.txt",
}
# 입력기 번들에 있어야 하는 사전. 메인 앱은 영어 사전을 싣지 않는다.
# 2026-12-30 (#284): 영어 쪽은 정본(dictionary/dict_manifest.tsv)에서 가져온다 — 합친 표와, 런타임이 따로 읽는 curated 사전.
# 입력기 코드가 실제로 읽는 이름과 같은지는 scripts/test_bundle_dictionaries.py가 대조한다.
IME_DICTIONARIES = {f"{name}.txt" for name, role in manifest_rows() if role == "curated"} \
    | {TABLE.name, "korean_words.txt", "phonetic_dictionary.json"}


def stray_files(folder: Path, expected: set[str]) -> list[str]:
    """2026-12-30 (#284, 리뷰 53): 폴더에 있는 파일 중 정해진 이름이 아닌 것(그림 .png와 언어 폴더 *.lproj는 보지 않는다).

    project.yml이 Resources/IM 폴더를 통째로 실어서 끊긴 추출이 남긴 korean_words.txt.tmp나 web2 사본이 그대로 앱에 들어간다.
    확장자로 고르면 .tmp나 확장자 없는 사본(words)을 놓치므로 파일 이름을 전부 견준다.
    """
    names = [path.relative_to(folder) for path in folder.rglob("*") if not path.is_dir()]
    return sorted(str(name) for name in names
                  if str(name) not in expected and name.suffix != ".png" and not name.parts[0].endswith(".lproj"))

# 2026-11-07 (#178): 알려진 네트워크 API가 입력기 실행 파일의 미해결 심볼(`nm -u`)에 있으면 거부한다.
# 이것은 알려진 이름을 지키는 그물이지 증명이 아니다 — dlsym 같은 동적 경로나 이름을 모르는 API는 못 잡는다.
# Foundation 안의 `URL`·`Data(contentsOf:)`(파일 읽기)는 네트워크 심볼이 아니라서 넣지 않았다.
NETWORK_SYMBOL = re.compile(
    r"URLSession|URLRequest|URLConnection|URLProtocol|NSURLDownload|"      # NSURLSession·Swift URLSession 등
    r"CFNetwork|CFHTTP|CFSocket|CFStreamCreatePairWithSocket|CFHost|CFNetService|"
    r"NWConnection|NWListener|NWEndpoint|NWBrowser|NWPathMonitor|\$s7Network|^_nw_|"   # Network.framework
    r"WKWebView|SCNetworkReachability|DNSService|NSNetService|"
    r"getaddrinfo|getnameinfo|gethostby|"
    r"^_(?:socket|connect|bind|listen|accept|sendto|sendmsg|recvfrom|recvmsg)$"        # BSD 소켓
)
# 직접 링크한 프레임워크·라이브러리(`otool -L`). Foundation·AppKit이 안쪽에서 CFNetwork를 끌고 오는 것은 직접 링크가 아니라 여기 안 잡힌다.
NETWORK_LIBRARY = re.compile(r"/(?:Network|CFNetwork|WebKit)\.framework/|libswiftNetwork")


def _run(tool: str, executable: Path) -> list[str]:
    flag = "-u" if tool == "nm" else "-L"
    result = subprocess.run([tool, flag, str(executable)], capture_output=True, text=True)
    if result.returncode != 0:
        raise SystemExit(f"FAIL: `{tool} {flag}`를 실행하지 못했다: {executable}: {result.stderr.strip()[:200]}")
    return result.stdout.splitlines()


def network_findings(executable: Path) -> list[str]:
    """실행 파일이 가져다 쓰는 네트워크 심볼·라이브러리 목록. 도구가 실패하거나 심볼을 하나도 못 읽으면 SystemExit(닫힌 실패)."""
    symbols = [line.strip() for line in _run("nm", executable)]
    names = [line for line in symbols if line and not line.endswith(":")]
    if not names:
        raise SystemExit(f"FAIL: 미해결 심볼을 하나도 읽지 못했다(Mach-O가 아니거나 비었다): {executable}")
    found = sorted({line for line in names if NETWORK_SYMBOL.search(line)})
    libraries = sorted({line.strip().split(" (")[0] for line in _run("otool", executable)
                        if NETWORK_LIBRARY.search(line)})
    return found + libraries


# OnePercent의 문구 묶음(SwiftPM이 만드는 이름). 빠지면 업데이트 화면의 글이 영어로 나온다.
ONEPERCENT_BUNDLE = "OnePercent_OnePercent.bundle"
ONEPERCENT_NOTICE = "### OnePercent\n"
MIT_NOTICE = ("Copyright (c) 2026 Hyunjin Cho\n\nPermission is hereby granted, free of charge,",
              "The above copyright notice and this permission notice shall be included in all\ncopies or substantial portions of the Software.",
              'THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND')


def check_onepercent_notice(text: str) -> None:
    """감사의 글의 한국어·영어 절에 OnePercent의 저작권 줄과 MIT 허가 문구가 모두 있는지."""
    sections = [part.split("\n### ", 1)[0] for part in text.split(ONEPERCENT_NOTICE)[1:]]
    if len(sections) != 2 or not all(line in section for section in sections for line in MIT_NOTICE):
        raise SystemExit("FAIL: ACKNOWLEDGEMENTS.md의 한국어·영어 절에 OnePercent의 MIT 고지가 없다")


def verify_onepercent(app: Path) -> None:
    """메인 앱: 한국어 문구가 들어 있고 앱이 한국어 앱이라고 알려야 한다. 입력기에는 없어야 한다."""
    if app.name == "HaneulKeyboardIM.app":
        if any(app.rglob(ONEPERCENT_BUNDLE)):
            raise SystemExit(f"FAIL: 입력기에 OnePercent가 들어 있다: {app}")
        return
    bundle = app / "Contents/Resources" / ONEPERCENT_BUNDLE
    korean = [path for path in bundle.rglob("Localizable.strings") if path.parent.name == "ko.lproj"]
    if len(korean) != 1 or korean[0].stat().st_size == 0:
        raise SystemExit(f"FAIL: missing OnePercent Korean text: {bundle}")
    info_path = app / "Contents/Info.plist"
    info = plistlib.loads(info_path.read_bytes()) if info_path.is_file() else {}
    if info.get("CFBundleDevelopmentRegion") != "ko" or info.get("CFBundleLocalizations") != ["ko"]:
        raise SystemExit(f"FAIL: 메인 앱이 한국어 앱이라고 알리지 않는다(업데이트 화면이 영어로 나온다): {info_path}")


def verify(app: Path) -> None:
    resources = app / "Contents/Resources"
    for name, source in FILES.items():
        target = resources / name
        if not target.is_file() or target.read_bytes() != source.read_bytes():
            raise SystemExit(f"FAIL: missing/stale notice: {target}")
    if app.name == "HaneulKeyboard.app":
        # 2026-11-12 (#228, 리뷰 build-release-docs-F-5): 앱에 싣는 글꼴마다 OFL 사본도 같은 바이트로 실렸는지.
        for source in sorted((ROOT / "Resources/Onboarding").glob("*-OFL.txt")):
            target = resources / source.name
            if not target.is_file() or target.read_bytes() != source.read_bytes():
                raise SystemExit(f"FAIL: missing/stale font license: {target}")
    verify_onepercent(app)
    helper = app / "Contents/Helpers/HaneulKeyboardIM.app"
    if app.name == "HaneulKeyboard.app" and not helper.is_dir():
        raise SystemExit(f"FAIL: missing embedded IME: {helper}")
    if helper.is_dir():
        verify(helper)
    if app.name == "HaneulKeyboardIM.app":
        for name in sorted(IME_DICTIONARIES):
            target = resources / name
            if not target.is_file() or target.read_bytes() != (ROOT / "Resources/IM" / name).read_bytes():
                raise SystemExit(f"FAIL: missing/stale dictionary: {target}")
        stray = stray_files(resources, set(FILES) | IME_DICTIONARIES)
        if stray:
            raise SystemExit(f"FAIL: 입력기에 정해지지 않은 파일이 실렸다: {stray[:8]} ({resources})")
        executable = app / "Contents/MacOS/HaneulKeyboardIM"
        if not executable.is_file():
            raise SystemExit(f"FAIL: missing IME executable: {executable}")
        found = network_findings(executable)
        if found:
            raise SystemExit(f"FAIL: 입력기 바이너리가 네트워크 심볼·라이브러리를 쓴다: {found[:8]}")
    print(f"PASS: current LICENSE + NOTICE + acknowledgements + legacy MIT: {app}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("apps", nargs="+", type=Path)
    args = parser.parse_args()
    if b"Apache License" not in FILES["LICENSE"].read_bytes():
        raise SystemExit("FAIL: expected Apache License")
    check_onepercent_notice(FILES["ACKNOWLEDGEMENTS.md"].read_text(encoding="utf-8"))
    for app in args.apps:
        verify(app)
