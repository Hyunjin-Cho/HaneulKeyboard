#!/usr/bin/env python3
"""2026-12-30 (#305): 배포 ZIP이 이미 깔린 2026.11.17 앱과 그다음 앱(OnePercent) 모두에게 받아들여지는지 보는 관문을 시험한다.

1. scripts/legacy_update_rules.swift의 얼린 부분이 태그 2026.11.17의 코드와 한 글자도 다르지 않은가.
2. 두 앱이 버전을 똑같이 읽는가(Tests/LegacyUpdateRulesTests.swift).
3. build_notarize_install.sh의 'update zip checks' 구간을 떼어 실제 bash로 돌려, 좋은 ZIP은 통과시키고 어긋난 ZIP은 어느 쪽이 거부하는가.
서명·공증은 보지 않는다(가짜 앱). scripts/run_updater_tests.sh가 함께 돌린다. 사용: python3 scripts/test_update_zip_rules.py <onepercent_module.sh의 출력 폴더>
"""
import hashlib
import os
import plistlib
import re
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
MODULE = Path(sys.argv[1]).resolve()
FROZEN_SHA256 = "30f11ac3d23b13373e1c68a61f24ec30e3dd02169af161f304cc43c8c9096da1"
passed = failed = 0


def check(condition, label, detail=""):
    global passed, failed
    if condition:
        passed += 1
    else:
        failed += 1
        print(f"FAIL: {label} {detail}")


# 1) 얼린 규칙
rules = (ROOT / "scripts/legacy_update_rules.swift").read_text(encoding="utf-8")
frozen = rules.split("// ===== 2026.11.17 =====\n", 1)[1]
check(hashlib.sha256(frozen.encode()).hexdigest() == FROZEN_SHA256, "얼린 규칙: 고치지 않음")
tagged = subprocess.run(["git", "-C", str(ROOT), "show", "2026.11.17:Sources/Update/UpdateDecisions.swift"], capture_output=True, text=True)
if tagged.returncode == 0:   # CI의 얕은 사본에는 태그가 없다. 그때는 위의 지문으로만 본다.
    old = tagged.stdout
    same = (old[old.index("// MARK: - CalVer"):old.index("// MARK: - 릴리스 정보")] + old[old.index("// MARK: - 업데이트 ZIP 상한"):]) == frozen
    check(same, "얼린 규칙: 태그 2026.11.17의 코드와 같음")
    check("static let maxAssetBytes = 200 * 1024 * 1024" in old and '"HaneulKeyboard_\\(tag).zip"' in old, "얼린 규칙: 크기 상한과 자산 이름")

script = (ROOT / "scripts/build_notarize_install.sh").read_text(encoding="utf-8")


def section(name):
    start = script.index(f"# >>> {name}")
    return script[start:script.index(f"# <<< {name}", start)]


with tempfile.TemporaryDirectory(prefix="haneul-zip-rules-") as scratch:
    work = Path(scratch)
    # 2) 버전 규칙
    parity = work / "parity"
    built = subprocess.run(["xcrun", "swiftc", "-parse-as-library", "-target", f"{os.uname().machine}-apple-macos14.0", "-module-cache-path", str(work / "cache"),
                            "-I", str(MODULE), "-L", str(MODULE), "-lOnePercent", str(ROOT / "scripts/legacy_update_rules.swift"),
                            str(ROOT / "Tests/LegacyUpdateRulesTests.swift"), "-o", str(parity)], capture_output=True, text=True)
    check(built.returncode == 0, "버전 규칙: 컴파일", built.stderr[-1500:])
    if built.returncode == 0:
        result = subprocess.run([str(parity)], capture_output=True, text=True)
        print(result.stdout.strip())
        check(result.returncode == 0, "버전 규칙: 두 앱이 똑같이 읽음")

    # 3) 배포 스크립트의 ZIP 검사
    def make_zip(folder, tag, version=None, build="999", identifier="com.hyunjincho.haneulkeyboard", name=None):
        source = work / folder / "HaneulKeyboard.app"
        (source / "Contents/MacOS").mkdir(parents=True)
        version, _, suffix = (version or tag).partition("_")
        (source / "Contents/Info.plist").write_bytes(plistlib.dumps({
            "CFBundleIdentifier": identifier, "CFBundlePackageType": "APPL", "CFBundleShortVersionString": version,
            "CFBundleVersion": build, "HaneulReleaseSuffix": f"_{suffix}" if suffix else ""}))
        (source / "Contents/MacOS/HaneulKeyboard").write_text("code")
        target = work / folder / (name or f"HaneulKeyboard_{tag}.zip")
        subprocess.run(["ditto", "-c", "-k", "--norsrc", "--keepParent", str(source), str(target)], check=True)
        return target

    def commented(path):
        with zipfile.ZipFile(path, "a") as archive:
            archive.comment = b"note"
        return path

    def with_outside_file(path):
        with zipfile.ZipFile(path, "a") as archive:
            archive.writestr("README.txt", "x")
        return path

    def mismatched_header(path):
        """목록에는 앱 안 이름, 파일 머리글에는 앱 밖 이름. 얼린 규칙의 목록 검사는 지나고 실제로 풀어 보는 쪽이 잡는다."""
        inside, outside = b"HaneulKeyboard.app/Contents/aaaaaaaa.txt", b"OUTSIDE_THE_APPLICATION_FOLDER_bbbbb.txt"
        assert len(inside) == len(outside)
        with zipfile.ZipFile(path, "a") as archive:
            archive.writestr(inside.decode(), "x")
        data = path.read_bytes()
        path.write_bytes(data.replace(inside, outside, 1))
        return path

    # 앞의 것이 모두 받아들일 때만 0이다. (이름, ZIP, 받아들이나, 이유에 있어야 할 글)
    OLD, NEW = "apps up to 2026.11.17", "onepercent"
    cases = [
        ("정식판", make_zip("ok", "2026.12.30"), True, None),
        ("핫픽스", make_zip("hotfix", "2026.12.30_hotfix1"), True, None),
        ("내부 후보", make_zip("candidate", "2026.9", build="50"), True, None),
        ("이름이 다른 ZIP", make_zip("name", "2026.12.30", name="HaneulKeyboard-2026.12.30.zip"), False, OLD),
        ("주석이 붙은 ZIP", commented(make_zip("comment", "2026.12.30")), False, OLD),
        ("앱 밖의 파일이 든 ZIP", with_outside_file(make_zip("outside", "2026.12.30")), False, OLD),
        ("이름과 다른 버전의 앱", make_zip("version", "2026.12.30", version="2026.12.29"), False, NEW),
        ("다른 앱", make_zip("identifier", "2026.12.30", identifier="com.example.other"), False, NEW),
        ("머리글 이름이 다른 ZIP", mismatched_header(make_zip("header", "2026.12.30")), False, NEW),
        ("직전 판보다 빌드 번호가 낮은 앱", make_zip("build", "2026.12.30", build="100"), False, NEW),
        ("직전 판보다 낮은 버전", make_zip("older", "2026.11.04"), False, NEW),
    ]
    # 모듈은 이미 만들어 두었으므로 다시 만들지 않는다. 나머지는 배포 때와 같은 글이다.
    prelude = ("set -euo pipefail\n" + section("release gates") + "\n" + section("update zip checks")
               + "\nlatest_public_release() { echo 2026.11.17 commit; }\npublic_release_build() { echo 118; }\n"
               + 'bash() { if [[ "$1" == */onepercent_module.sh ]]; then cp -R "$MODULE" "$2"; else command bash "$@"; fi; }\n')
    for index, (label, path, accepted, reason) in enumerate(cases):
        folder = work / f"check-{index}"
        folder.mkdir()
        run = subprocess.run(["/bin/bash", "-c", prelude + 'update_zip_checks "$1" "$2"', "_", str(path), str(folder)], capture_output=True, text=True,
                             env={**os.environ, "PROJECT_ROOT": str(ROOT), "MODULE": str(MODULE), "UPDATE_ZIP_CHECK_FLAGS": "--no-signature"})
        output = run.stdout + run.stderr
        old_side = "✓ update ZIP check" in output
        if accepted:
            check(run.returncode == 0 and old_side and "OK as far as checked" in output, f"ZIP 검사: {label} 통과", output)
        elif reason == OLD:
            check(run.returncode != 0 and not old_side and OLD in output, f"ZIP 검사: {label}은 옛 앱이 거부", output)
        else:
            check(run.returncode != 0 and old_side, f"ZIP 검사: {label}은 새 앱이 거부", output)
    check(re.search(r'^ditto -c -k --norsrc --keepParent "\$RELEASE_APP" "\$OUT"$', script, re.M) is not None, "배포 ZIP: 확장 속성을 넣지 않음")
    check('verify_update_zip_format "$zip_path"' in script and 'update_zip_checks "$zip_path" "$work" || rc=1' in script, "배포 스크립트: 만든 ZIP을 검사하고 거부되면 멈춤")

print(f"Update ZIP rules: {passed} passed, {failed} failed")
sys.exit(1 if failed else 0)
