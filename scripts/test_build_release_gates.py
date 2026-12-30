#!/usr/bin/env python3
"""2026-11-12 (#228): build_notarize_install.sh의 'release gates'·'mode flags' 구간을 떼어 실제 bash로 돌린다.
서명·공증·설치는 하지 않는다(가짜 xcrun · 임시 git 저장소만).
2026-12-30 (#317): 미래 날짜 버전을 막는지 본다.
2026-12-30 (#284, 리뷰 47): 직전 공개 릴리스를 원격 태그에서 읽는 관문을 로컬 bare 저장소(origin)로 시험하고, 버전 판정 구간('version gate')도
가짜 defaults로 돌린다. 네트워크는 쓰지 않는다."""
from datetime import date, timedelta
from pathlib import Path
import os
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "scripts/build_notarize_install.sh").read_text()


def section(name):
    start = source.index(f"# >>> {name}")
    return source[start:source.index(f"# <<< {name}", start)]


gates, flags, version_gate = section("release gates"), section("mode flags"), section("version gate")
passed = 0


def bash(script, env=None, check_rc=None):
    result = subprocess.run(["/bin/bash", "-c", "set -euo pipefail\n" + script], capture_output=True, text=True,
                            env={**os.environ, **(env or {})})
    return result


# 1) 공개 버전 형식 (리뷰 build-release-docs-F-1)
for version, ok in [("2026.11.04", True), ("2026.11.04_hotfix1", True), ("2026.12.31_hotfix12", True),
                    ("2026.9", False), ("2026.11.4", False), ("2026.02.30", False), ("2026.13.01", False),
                    ("2026.11.04_hotfix", False), ("2026.11.04_hotfix01", False), ("2026.11.04_beta1", False), ("", False)]:
    r = bash(gates + f'\nrelease_version_ok "{version}" && echo YES || echo NO')
    assert r.stdout.strip() == ("YES" if ok else "NO"), (version, r.stdout, r.stderr)
    passed += 1

# 1-1) 미래 날짜 (2026-12-30 #317) — 오늘과 지난 날짜, 옛 판의 핫픽스는 되고 내일부터는 안 된다
for version, today, ok in [("2026.12.30", "2026.12.30", True), ("2026.12.29", "2026.12.30", True), ("2026.11.17_hotfix3", "2026.12.30", True),
                           ("2026.12.30_hotfix1", "2026.12.30", True), ("2026.12.31", "2026.12.30", False), ("2027.01.01", "2026.12.31", False),
                           ("2027.12.30", "2026.12.30", False), ("2026.12.31_hotfix1", "2026.12.30", False), ("2027.01.01", "2027.01.01", True)]:
    r = bash(gates + f'\nrelease_date_not_future "{version}" "{today}" && echo YES || echo NO')
    assert r.stdout.strip() == ("YES" if ok else "NO"), (version, today, r.stdout, r.stderr)
    passed += 1

# 2) 빌드 번호 상승
for new, old, ok in [("112", "111", True), ("111", "111", False), ("50", "111", False), ("0112", "111", True),
                     ("", "111", False), ("abc", "1", False)]:
    r = bash(gates + f'\nrelease_build_increases "{new}" "{old}" && echo YES || echo NO')
    assert r.stdout.strip() == ("YES" if ok else "NO"), (new, old, r.stdout, r.stderr)
    passed += 1

# 2-1) 공개 버전 순서 — 앱의 CalVer 비교(날짜 → 핫픽스 번호 순)와 같아야 한다 (2026-12-30 #284, 리뷰 47)
for new, old, ok in [("2026.12.30", "2026.11.17", True), ("2026.11.17", "2026.11.17", False), ("2026.11.10", "2026.11.17", False),
                     ("2026.11.17_hotfix1", "2026.11.17", True), ("2026.11.17", "2026.11.17_hotfix1", False),
                     ("2026.11.17_hotfix10", "2026.11.17_hotfix9", True), ("2026.11.17_hotfix2", "2026.11.17_hotfix10", False),
                     ("2026.11.18", "2026.11.17_hotfix3", True), ("2026.11.17_hotfix4", "2026.12.01", False), ("2027.01.01", "2026.07", True)]:
    r = bash(gates + f'\nrelease_version_increases "{new}" "{old}" && echo YES || echo NO')
    assert r.stdout.strip() == ("YES" if ok else "NO"), (new, old, r.stdout, r.stderr)
    passed += 1

# 3) 직전 공개 릴리스는 원격 태그에서 읽는다 (2026-12-30 #284, 리뷰 47). 로컬 bare 저장소를 origin으로 쓴다.
# 예전엔 로컬 태그만 봐서, gh release create가 만든 태그를 받아 오지 않은 저장소에서는 낮은 버전·빌드도 통과했다.
with tempfile.TemporaryDirectory(prefix="haneul-release-gates-") as work:
    def git(repo, *args):
        return subprocess.run(["git", "-c", "user.name=test", "-c", "user.email=test@example.invalid", "-c", "init.defaultBranch=main",
                               "-c", "commit.gpgsign=false", "-c", "tag.gpgsign=false", "-C", str(repo), *args],
                              check=True, capture_output=True, text=True).stdout
    origin, publisher, local = Path(work, "origin.git"), Path(work, "publisher"), Path(work, "local")
    for path in (origin, publisher):
        path.mkdir()
    git(origin, "init", "-q", "--bare"); git(publisher, "init", "-q"); git(publisher, "remote", "add", "origin", str(origin))

    def commit(build, message):
        Path(publisher, "project.yml").write_text(f'settings:\n  base:\n    CURRENT_PROJECT_VERSION: "{build}"\n')
        git(publisher, "add", "project.yml"); git(publisher, "commit", "-q", "-m", message)

    def publish(tag, build, *tag_args):
        """다른 곳에서 게시한 릴리스 — origin에만 태그가 생긴다."""
        commit(build, tag); git(publisher, "tag", *tag_args, tag); git(publisher, "push", "-q", "origin", "HEAD:refs/heads/main", f"refs/tags/{tag}")

    def pull():
        """main만 받는다(태그는 받지 않는다) — 로컬 태그가 낡은 상태."""
        git(local, "fetch", "-q", "--no-tags", "origin", "main"); git(local, "merge", "-q", "--ff-only", "FETCH_HEAD")

    def follows(version, build, repo=None):
        r = bash(gates + f'\nrelease_follows_public "{version}" "{build}" "{repo or local}"')
        return r.returncode, r.stdout + r.stderr

    def expect(name, result, rc, *words):
        global passed
        code, out = result
        assert code == rc and all(word in out for word in words), (name, code, out)
        passed += 1

    publish("2026.07", "49")
    git(work, "clone", "-q", "-b", "main", str(origin), str(local))
    # 공개 이름이 아닌 태그는 순서에 끼지 않는다.
    commit("999", "backup"); git(publisher, "tag", "backup/2099-01-01-x"); git(publisher, "tag", "v2099.01.01"); git(publisher, "tag", "2099.1.1")
    git(publisher, "push", "-q", "origin", "refs/tags/backup/2099-01-01-x", "refs/tags/v2099.01.01", "refs/tags/2099.1.1")
    publish("2026.11.17", "118")

    # 직전 릴리스의 커밋이 아직 이 저장소에 없다 → 빌드 번호를 모르니 멈춘다.
    expect("낡은 저장소", follows("2026.12.30", "119"), 1, "2026.11.17", "빌드 번호를 읽지 못했습니다")
    pull()
    tags_before = git(local, "for-each-ref")
    assert "2026.11.17" not in git(local, "tag", "--list"), "전제: 로컬 태그는 낡았다"
    expect("정상", follows("2026.12.30", "119"), 0, "2026.11.17")
    expect("이른 날짜", follows("2026.11.10", "119"), 1, "버전이 직전", "(2026.11.17)", ": 2026.11.10 ")
    expect("이미 공개한 버전", follows("2026.11.17", "119"), 1, "버전이 직전", ": 2026.11.17 ")
    expect("같은 빌드", follows("2026.12.30", "118"), 1, "빌드 번호가 직전", "빌드 118)", ": 118 ")
    expect("낮은 빌드", follows("2026.12.30", "100"), 1, "빌드 번호가 직전", ": 100 ")
    expect("원래 판 날짜의 핫픽스", follows("2026.11.17_hotfix1", "119"), 0)
    assert git(local, "for-each-ref") == tags_before, "로컬 태그·브랜치를 바꾸지 않는다"
    passed += 1

    publish("2026.11.17_hotfix9", "127"); publish("2026.11.17_hotfix10", "128"); pull()
    expect("핫픽스 번호는 숫자로", follows("2026.11.17_hotfix11", "129"), 0, "2026.11.17_hotfix10")
    expect("핫픽스 역행", follows("2026.11.17_hotfix2", "129"), 1, "_hotfix10")
    # 주석 달린 태그: 태그 개체는 로컬에 없어도 커밋(^{} 줄)으로 읽는다.
    publish("2026.12.24", "130", "-a", "-m", "annotated"); pull()
    expect("주석 달린 태그", follows("2026.12.30", "131"), 0, "2026.12.24", "130")
    expect("주석 달린 태그 — 낮은 빌드", follows("2026.12.30", "130"), 1, "빌드 번호가 직전", "빌드 130)")

    # 원격을 못 읽거나 공개 태그가 없으면 멈춘다(예전엔 경고만 하고 계속했다).
    offline = Path(work, "offline"); git(work, "clone", "-q", "-b", "main", str(origin), str(offline))
    git(offline, "remote", "set-url", "origin", str(Path(work, "gone.git")))
    assert "2026.12.24" in git(offline, "tag", "--list"), "전제: 로컬 태그는 있다"
    expect("원격 조회 실패", follows("2026.12.30", "131", offline), 1, "태그를 읽지 못했습니다")
    bare = Path(work, "untagged.git"); bare.mkdir(); git(bare, "init", "-q", "--bare")
    git(publisher, "push", "-q", str(bare), "HEAD:refs/heads/main", "refs/tags/backup/2099-01-01-x")
    git(offline, "remote", "set-url", "origin", str(bare))
    expect("원격에 공개 태그 없음", follows("2026.12.30", "131", offline), 1, "태그를 읽지 못했습니다")
    git(offline, "remote", "set-url", "origin", str(Path(work, "gone.git")))

    # 3-1) 버전 판정 구간을 통째로: 정식 경로는 위 관문을 지나고, 내부 후보(CANDIDATE_ONLY=1)는 예전처럼 원격을 묻지 않는다.
    bin_dir = Path(work, "bin"); bin_dir.mkdir()
    (bin_dir / "defaults").write_text('#!/bin/bash\ncase "$3" in\n  CFBundleShortVersionString) echo "$FAKE_VERSION" ;;\n'
                                      '  HaneulReleaseSuffix) [[ -n "$FAKE_SUFFIX" ]] && echo "$FAKE_SUFFIX" ;;\n  CFBundleVersion) echo "$FAKE_BUILD" ;;\nesac\n')
    (bin_dir / "defaults").chmod(0o755)

    def gate(version, build, suffix="", candidate="0", repo=None):
        r = bash(gates + "\n" + version_gate + '\necho "VERSION=$VERSION DIR=${PACKAGE_OUTPUT_DIR#"$PROJECT_ROOT"}"',
                 env={"PATH": f"{bin_dir}:{os.environ['PATH']}", "FAKE_VERSION": version, "FAKE_SUFFIX": suffix, "FAKE_BUILD": build,
                      "CANDIDATE_ONLY": candidate, "RELEASE_APP": "/nonexistent.app", "PROJECT_ROOT": str(repo or local)})
        return r.returncode, r.stdout + r.stderr
    expect("정식", gate("2026.12.30", "131"), 0, "VERSION=2026.12.30 DIR=\n")
    expect("정식 핫픽스", gate("2026.12.24", "131", suffix="_hotfix1"), 0, "VERSION=2026.12.24_hotfix1 DIR=\n")
    expect("정식 — 이른 날짜", gate("2026.12.23", "131"), 1, "버전이 직전", ": 2026.12.23 ")
    expect("정식 — 낮은 빌드", gate("2026.12.30", "129"), 1, "빌드 번호가 직전", ": 129 ")
    # 오늘은 되고 내일은 안 된다(2026-12-30 #317). 자정을 넘겨도 흔들리지 않게 이틀 뒤를 쓴다.
    today, later = (f"{date.today() + timedelta(days=n):%Y.%m.%d}" for n in (0, 2))
    expect("정식 — 오늘", gate(today, "131"), 0, f"VERSION={today} DIR=\n")
    expect("정식 — 미래 날짜", gate(later, "131"), 1, "오늘(", f": {later} ", "CANDIDATE_ONLY=1")
    expect("정식 — 미래 날짜의 핫픽스", gate(later, "131", suffix="_hotfix1"), 1, "오늘(", f": {later}_hotfix1 ")
    expect("후보 — 미래 날짜", gate(later, "131", candidate="1"), 0, f"DIR=/.build/candidates/{later}-b131\n")
    expect("정식 — 두 칸 내부 번호", gate("2026.9", "131"), 1, "CANDIDATE_ONLY=1")
    expect("정식 — 원격 조회 실패", gate("2026.12.30", "131", repo=offline), 1, "태그를 읽지 못했습니다")
    expect("후보 — 두 칸 내부 번호, 원격 없음", gate("2026.9", "131", candidate="1", repo=offline), 0, "VERSION=2026.9 DIR=/.build/candidates/2026.9-b131\n")
    expect("후보 — 이미 공개한 날짜 번호, 원격 없음", gate("2026.11.17", "119", candidate="1", repo=offline), 0, "DIR=/.build/candidates/2026.11.17-b119\n")
    expect("후보 — 틀린 번호", gate("2026.11.4", "119", candidate="1"), 1, "Invalid candidate")

    # 4) 공증 실패 안내 (리뷰 build-release-docs-F-3): 비-0 종료여도 출력·제출 ID·로그 명령을 보여 주고 1을 돌려준다
    for name, body in [("fail_with_id", 'echo "  id: 1234-abcd"; echo "  status: Invalid"; exit 1'),
                       ("fail_no_id", 'echo "Error: HTTP 401"; exit 69'),
                       ("accepted", 'echo "  id: 5555"; echo "  status: Accepted"; exit 0'),
                       ("invalid_rc0", 'echo "  id: 7777"; echo "  status: Invalid"; exit 0')]:
        tool = bin_dir / "xcrun"
        tool.write_text("#!/bin/bash\n" + body + "\n"); tool.chmod(0o755)
        r = bash(gates + '\nNOTARY_PROFILE=haneul-notary\nnotary_submit /dev/null "App" && echo RC0 || echo RC1',
                 env={"PATH": f"{bin_dir}:{os.environ['PATH']}"})
        out = r.stdout + r.stderr
        if name == "accepted":
            assert "RC0" in r.stdout and "status: Accepted" in out, (name, out)
        else:
            assert "RC1" in r.stdout, (name, out)
            assert "not accepted" in out, (name, out)
            if name == "fail_no_id":
                assert "HTTP 401" in out and "No submission ID" in out, (name, out)
            else:
                assert "notarytool log" in out and ("1234-abcd" in out or "7777" in out), (name, out)
        passed += 1

# 5) PACKAGE_ONLY·ZIP_ONLY 값 (리뷰 build-release-docs-F-2)
for env, rc in [({"PACKAGE_ONLY": "1"}, 0), ({"PACKAGE_ONLY": "0"}, 0), ({"ZIP_ONLY": "1"}, 0), ({}, 0),
                ({"PACKAGE_ONLY": "true"}, 2), ({"PACKAGE_ONLY": "yes"}, 2), ({"ZIP_ONLY": "2"}, 2), ({"PACKAGE_ONLY": " 1"}, 2)]:
    clean = {k: v for k, v in os.environ.items() if k not in ("PACKAGE_ONLY", "ZIP_ONLY")}
    r = subprocess.run(["/bin/bash", "-c", "set -euo pipefail\n" + flags + "\necho OK"], capture_output=True, text=True,
                       env={**clean, **env})
    assert r.returncode == rc, (env, r.returncode, r.stdout, r.stderr)
    passed += 1
mode = source[source.index("PACKAGE_MODE=0"):source.index("\n", source.index('then PACKAGE_MODE=1; fi'))]
for env, expected in [({"PACKAGE_ONLY": "0", "ZIP_ONLY": "1"}, "1"), ({"PACKAGE_ONLY": "1"}, "1"), ({}, "0"), ({"ZIP_ONLY": "0"}, "0")]:
    clean = {k: v for k, v in os.environ.items() if k not in ("PACKAGE_ONLY", "ZIP_ONLY")}
    r = subprocess.run(["/bin/bash", "-c", mode + '\necho "$PACKAGE_MODE"'], capture_output=True, text=True, env={**clean, **env})
    assert r.stdout.strip() == expected, (env, r.stdout, r.stderr)
    passed += 1
assert 'if [[ "$PACKAGE_MODE" == "1" ]]; then' in source and 'if [[ "${PACKAGE_ONLY:-${ZIP_ONLY:-0}}" == "1" ]]' not in source
assert source.count('notary_submit "$') == 2 and "SUBMIT_OUTPUT=$(" not in source and "DMG_SUBMIT=$(" not in source
passed += 2

# 6) 정식 배포는 커밋한 그대로만 싣는다 (2026-12-30 #313): 무시되는 이름의 파일은 `git status`에 안 보여도 XcodeGen이 앱에 싣는다
with tempfile.TemporaryDirectory(prefix="haneul-release-sources-") as work:
    repo = Path(work, "repo"); repo.mkdir()

    def run_git(*args):
        return subprocess.run(["git", "-c", "user.name=test", "-c", "user.email=test@example.invalid", "-c", "commit.gpgsign=false", "-C", str(repo), *args],
                              check=True, capture_output=True, text=True).stdout
    run_git("init", "-q")
    for path in ["project.yml", "Sources/App/Main.swift", "Shared/Trust.swift", "IMESources/Detector.swift", "Resources/IM/words.txt", "LICENSES/old.txt",
                 "LICENSE", "NOTICE", "ACKNOWLEDGEMENTS.md", "docs/guide.md"]:
        Path(repo, path).parent.mkdir(parents=True, exist_ok=True); Path(repo, path).write_text("committed\n")
    Path(repo, ".gitignore").write_text(".DS_Store\n*.local\nreview-*.md\nreferences/\n.build/\n")
    run_git("add", "."); run_git("commit", "-q", "-m", "first")

    def committed(expected, *words, at=repo):
        global passed
        r = bash(gates + f'\napp_sources_are_committed "{at}"')
        assert (r.returncode == 0) == expected and all(word in r.stderr for word in words) and (r.stderr == "") == expected, (words, r.returncode, r.stdout, r.stderr)
        passed += 1
    committed(True)
    for path in ["docs/new.md", ".build/leftover.swift", "Resources/.DS_Store", "Sources/App/.DS_Store", "Resources/한글 폴더/.DS_Store"]:   # 앱에 안 실리는 것
        Path(repo, path).parent.mkdir(parents=True, exist_ok=True); Path(repo, path).write_text("x\n")
    committed(True)
    for path in ["Sources/App/Debug.local", "IMESources/review-1.md", "Shared/references/Other.swift", "Resources/IM/메모.local", "Sources/New.swift",
                 "Resources/IM/words.txt.tmp", "Resources/x.DS_Store"]:
        extra = Path(repo, path); extra.parent.mkdir(parents=True, exist_ok=True); extra.write_text("x\n")
        if ".local" in path or "review-" in path or "references" in path:
            assert path not in run_git("status", "--porcelain", "--untracked-files=all"), ("전제: git status에는 안 보인다", path)
        committed(False, path, "커밋에 없는 것이")
        extra.unlink()
    committed(True)
    Path(repo, "Sources/App/Main.swift").write_text("changed\n"); committed(False, "Sources/App/Main.swift")
    run_git("add", "."); committed(False, "Sources/App/Main.swift"); run_git("commit", "-q", "-m", "second"); committed(True)
    Path(repo, "NOTICE").unlink(); committed(False, "NOTICE")
    committed(False, "상태를 읽지 못해", at=Path(work))

official = source[source.index("OFFICIAL_BUILD=1"):source.index("\n", source.index("then OFFICIAL_BUILD=0; fi"))]
for env, expected in [({"PACKAGE_ONLY": "1"}, "1"), ({}, "1"), ({"CANDIDATE_ONLY": "1", "PACKAGE_ONLY": "1"}, "0"), ({"LOCAL_BUILD_ONLY": "1"}, "0"), ({"CANDIDATE_ONLY": "0"}, "1")]:
    clean = {k: v for k, v in os.environ.items() if k not in ("PACKAGE_ONLY", "CANDIDATE_ONLY", "LOCAL_BUILD_ONLY")}
    r = subprocess.run(["/bin/bash", "-c", "set -euo pipefail\n" + official + '\necho "$OFFICIAL_BUILD"'], capture_output=True, text=True, env={**clean, **env})
    assert r.stdout.strip() == expected, (env, r.stdout, r.stderr)
    passed += 1
check_at, clean_at = source.index('app_sources_are_committed "$PROJECT_ROOT" || exit 1'), source.index('if [[ "$OFFICIAL_BUILD" == "1" ]]; then rm -rf "$DERIVED"; fi')
assert check_at < source.index("\nxcodegen generate") < source.index('DERIVED="$PROJECT_ROOT/.build/DerivedData"') < clean_at < source.index("\nxcodebuild -scheme"), "순서"
passed += 1

# 7) ZIP 관문의 시험용 스위치가 셸에 남아 있으면 배포하지 않는다 (2026-12-30 #313)
for value, rc in [(None, 0), ("", 0), ("--skip-signature", 2)]:
    clean = {k: v for k, v in os.environ.items() if k != "UPDATE_ZIP_CHECK_FLAGS"}
    r = subprocess.run(["/bin/bash", "-c", "set -euo pipefail\n" + section("test-only switch") + "\necho OK"], capture_output=True, text=True,
                       env=clean if value is None else {**clean, "UPDATE_ZIP_CHECK_FLAGS": value})
    assert r.returncode == rc and ("OK" in r.stdout) == (rc == 0), (value, r.returncode, r.stdout, r.stderr)
    passed += 1
print(f"Build release gates: {passed} passed, 0 failed")
