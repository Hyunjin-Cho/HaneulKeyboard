#!/usr/bin/env python3
"""2026-11-07 (#178, 리뷰 security-overlap-F-4): 입력기에 네트워크 코드가 없다는 약속(PRIVACY.md 2번)을 기계로 지킨다.

입력기는 앱 샌드박스도 네트워크 차단도 없는 일반 프로세스라, 막는 것은 '코드가 없다'는 사실뿐이다. 그 사실이 조용히 깨지는 것을 두 곳에서 잡는다.

1. 소스: project.yml의 입력기 타깃이 컴파일하는 소스(IMESources/·Shared/ — 2026-11-17 #267부터 이 두 폴더뿐)에
   알려진 네트워크 API 이름이 없다. 주석은 보지 않는다.
2. 바이너리: 빌드된 입력기의 `nm -u`·`otool -L`에 네트워크 심볼·프레임워크가 없다 — 이 검사는 scripts/verify_license_resources.py가
   번들 검증 때 한다. 여기서는 그 검사기가 진짜로 잡는지 실제 컴파일한 작은 실행 파일(URLSession·BSD 소켓·Network.framework를 일부러 쓴
   것)로 대조군을 돌린다. 대조군이 통과하면(= 못 잡으면) 이 시험이 실패한다.
3. 2026-12-30 (#323): 위 둘은 아는 이름만 잡는다. 입력기 소스를 여기서 통째로 컴파일해, 쓰는 프레임워크·클래스·C 함수가 모두
   verify_license_resources.py의 '쓰기로 한 것' 목록에 있는지 본다. 배포 때의 번들 검증도 같은 목록을 쓴다. 다른 프로그램을 켜는 곳은
   lsregister 한 곳뿐이어야 한다.

셋 다 그물이지 증명은 아니다. 장기 대책(App Sandbox)은 하지 않기로 했다.
scripts/run_ime_tests.sh가 함께 돌린다.

사용: python3 scripts/test_ime_no_network.py            # 저장소 루트
      python3 scripts/test_ime_no_network.py --root DIR  # 소스 검사만 다른 트리에서(일부러 넣은 줄이 잡히는지 손으로 볼 때)
"""
import argparse
import re
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
import verify_license_resources as verify  # noqa: E402

SOURCE_SUFFIXES = {".swift", ".m", ".mm", ".h", ".c", ".cc", ".cpp"}
# 소스 단계의 알려진 네트워크 API 이름. 식별자라서 주석을 걷어낸 글에서 찾는다.
SOURCE_NETWORK = re.compile(
    r"\b(?:URLSession\w*|URLRequest|NSURLRequest|NSMutableURLRequest|URLConnection|NSURLConnection|NSURLSession\w*|URLProtocol|NSURLProtocol|"
    r"NWConnection|NWListener|NWBrowser|NWEndpoint|NWPathMonitor|CFNetwork\w*|CFHTTP\w*|CFSocket\w*|CFHost\w*|CFNetService\w*|"
    r"CFStreamCreatePairWithSocket\w*|getStreamsToHost\w*|NSNetService\w*|NetService\w*|WKWebView|SCNetworkReachability\w*|"
    r"DNSService\w*|getaddrinfo|getnameinfo|gethostby\w*)\b"
    r"|\bimport\s+(?:Network|WebKit|CFNetwork|MultipeerConnectivity|GameKit)\b"
    r"|\bsocket\s*\("
    r"|\bURL\s*\(\s*string\s*:"
    r"|\bhttps?://"
)
# 줄 주석의 `//`는 줄 처음이나 공백 뒤에서만 센다 — 문자열 속 `https://`의 `//`가 뒤를 통째로 지우면 http 주소를 놓친다.
COMMENTS = re.compile(r"/\*.*?\*/|(?:(?<=\s)|^)//[^\n]*", re.S | re.M)

failures = 0
checks = 0


def check(condition, label):
    global failures, checks
    checks += 1
    if not condition:
        failures += 1
        print(f"FAIL {label}")


def ime_source_paths(root: Path):
    """project.yml의 입력기 타깃 sources 중 리소스 단계가 아닌 경로."""
    text = (root / "project.yml").read_text(encoding="utf-8")
    block = text.split("\n  HaneulKeyboardIM:\n", 1)[1].split("\n    info:\n", 1)[0]
    block = block.split("\n    sources:\n", 1)[1]
    paths = []
    for entry in re.split(r"\n      - path: ", "\n" + block)[1:]:
        lines = entry.splitlines()
        if not any("buildPhase: resources" in line for line in lines[1:]):
            paths.append(lines[0].strip())
    return paths


def source_files(root: Path, paths):
    files = []
    for relative in paths:
        target = root / relative
        if target.is_dir():
            files += sorted(p for p in target.rglob("*") if p.is_file() and p.suffix in SOURCE_SUFFIXES)
        elif target.is_file():
            files.append(target)
    return files


def source_findings(text: str):
    return sorted({m.group(0) for m in SOURCE_NETWORK.finditer(COMMENTS.sub("", text))})


def check_sources(root: Path):
    paths = ime_source_paths(root)
    # 2026-11-17 (#267): BundleTrust를 Shared로 옮겨 입력기 소스가 정확히 두 폴더가 됐다. 다른 경로가 끼면 실패한다.
    check(sorted(paths) == ["IMESources", "Shared"], f"project.yml: 입력기 소스는 IMESources·Shared 둘뿐이다 ({paths})")
    # 2026-12-30 (#323): Debug 빌드가 코드를 옆 파일로 빼면 번들 검사가 껍데기만 본다.
    target = (root / "project.yml").read_text(encoding="utf-8").split("\n  HaneulKeyboardIM:\n", 1)[1].split("\nschemes:\n", 1)[0]
    check('\n        ENABLE_DEBUG_DYLIB: "NO"\n' in target, "project.yml: 입력기는 Debug에서도 코드를 실행 파일 하나에 담는다")
    files = source_files(root, paths)
    check(len(files) > 20, f"입력기 소스 파일을 찾았다 ({len(files)}개)")
    for path in files:
        found = source_findings(path.read_text(encoding="utf-8", errors="replace"))
        check(not found, f"입력기 소스에 네트워크 API가 없다: {path.relative_to(root)} → {found}")


def check_launches(root: Path):
    """2026-12-30 (#323): 목록에 NSTask가 있는 까닭은 하나, 시스템 등록을 푸는 lsregister다. 다른 프로그램(curl 등)을 켜면 약속이 무너진다."""
    code = "\n".join(COMMENTS.sub("", path.read_text(encoding="utf-8", errors="replace"))
                     for path in source_files(root, ime_source_paths(root)))
    check(len(re.findall(r"\b(?:Process|NSTask)\b", code)) == 1, "입력기가 다른 프로그램을 켜는 곳은 한 곳이다")
    check(re.findall(r"\b(?:executableURL|launchPath)\b[^;\n]*", code) == ["executableURL = URL(fileURLWithPath: lsregister)"]
          and code.count('let lsregister = "/System/Library/Frameworks/CoreServices.framework/') == 1, "켜는 것은 macOS의 lsregister다")


def compile_universal(output: Path, module: str, sources, flags=()):
    """배포본처럼 Apple silicon용과 Intel용을 따로 컴파일해 한 파일로 합친다. sources는 프로세서 이름 → 소스 경로 목록. 실패한 쪽의 오류를 돌려준다."""
    def build(arch: str):
        return subprocess.run(["swiftc", *flags, "-target", f"{arch}-apple-macos14.0", "-module-name", module, "-module-cache-path", f"{output}-cache-{arch}",
                               "-o", f"{output}-{arch}", *sources[arch]], capture_output=True, text=True)
    with ThreadPoolExecutor() as pool:
        errors = [result.stderr.strip()[:300] or "이유를 적지 않음" for result in pool.map(build, sources) if result.returncode != 0]
    if not errors:
        merged = subprocess.run(["lipo", "-create", *(f"{output}-{arch}" for arch in sources), "-output", str(output)], capture_output=True, text=True)
        errors = [merged.stderr.strip()[:300]] if merged.returncode != 0 else []
    return errors


def check_ime_binary(root: Path):
    """2026-12-30 (#323): 배포할 때만 보던 것을 평소에도 본다. Release처럼 최적화해 두 프로세서용(#342)을 함께 컴파일한다(10초 남짓)."""
    with tempfile.TemporaryDirectory(prefix="haneul-ime-") as scratch:
        output = Path(scratch) / "HaneulKeyboardIM"
        sources = [str(path) for path in source_files(root, ime_source_paths(root)) if path.suffix == ".swift"]
        errors = compile_universal(output, output.name, {"arm64": sources, "x86_64": sources}, ["-O", "-wmo"])
        check(not errors, f"입력기 컴파일: {errors}")
        if not errors:
            check(not verify.network_findings(output), "입력기 바이너리에 네트워크 심볼이 없다")
            extra = verify.unexpected_imports(output)
            check(not extra, f"입력기가 쓰기로 한 목록(verify_license_resources.py의 IME_NAMES·IME_LIBRARY)에 없는 것을 쓴다: {extra}")


def check_source_controls():
    """검사기가 실제로 잡는지: 일부러 넣은 줄은 잡고, 주석 속 이름과 파일 읽기는 잡지 않는다."""
    for label, code in [
        ("URLSession", "let t = URLSession.shared.dataTask(with: u)"),
        ("NSURLConnection", "let c = NSURLConnection(request: r, delegate: nil)"),
        ("Network 가져오기", "import Network"),
        ("NWConnection", "let c = NWConnection(host: h, port: p, using: .tcp)"),
        ("BSD socket", "let fd = socket(AF_INET, SOCK_STREAM, 0)"),
        ("getaddrinfo", "getaddrinfo(host, nil, nil, &res)"),
        ("URL(string:)", 'let u = URL(string: "x")'),
        ("http 주소", 'let s = "https://example.invalid"'),
        ("CFHTTP", "CFHTTPMessageCreateRequest(nil, m, u, v)"),
    ]:
        check(bool(source_findings(code)), f"대조군(잡혀야 함): {label}")
    for label, code in [
        ("줄 주석 속 이름", "// URLSession은 쓰지 않는다 https://example.invalid"),
        ("블록 주석 속 이름", "/* URLSession\n socket(...) */ let x = 1"),
        ("파일 URL 읽기", "let d = try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe)"),
        ("낱말 일부", "let sessionURLSessionless = 1"),
    ]:
        check(not source_findings(code), f"대조군(안 잡혀야 함): {label}")


def swiftc(directory: Path, name: str, code: str, *flags: str) -> Path:
    source = directory / f"{name}.swift"
    source.write_text(code, encoding="utf-8")
    output = directory / name
    result = subprocess.run(
        ["swiftc", "-module-cache-path", str(directory / "module-cache"), *flags, "-o", str(output), str(source)],
        capture_output=True, text=True)
    if result.returncode != 0:
        print(f"FAIL 대조군 컴파일 실패 {name}: {result.stderr.strip()[:300]}")
        sys.exit(1)
    return output


def compile_benign(directory: Path) -> Path:
    """네트워크를 쓰지 않는 작은 실행 파일. 가짜 번들(scripts/test_bundle_dictionaries.py)도 이 파일을 쓴다."""
    return swiftc(directory, "benign", 'import Foundation\nprint(URL(fileURLWithPath: "/tmp").path)\n')


# 2026-12-30 (#323): 아는 네트워크 이름은 하나도 없지만 글자를 밖으로 내보낼 수 있는 길들. 컴파일만 하고 실행하지 않는다.
OTHER_WAYS_OUT = """import AppKit
import XPC
let text = CommandLine.arguments[0]
print(URL.init(string: text) as Any, URLComponents(string: text)?.url as Any, NSURL(string: text) as Any)
print(NSWorkspace.shared, NSPasteboard.general, NSAppleScript(source: text) as Any, NSXPCConnection(serviceName: text))
print(InputStream(fileAtPath: text) as Any, DistributedNotificationCenter.default(), NSUbiquitousKeyValueStore.default)
print(NSClassFromString(text) as Any, dlopen(text, RTLD_NOW) as Any, xpc_dictionary_create_empty())
var child: pid_t = 0
print(posix_spawn(&child, text, nil, nil, nil, nil))
"""
OTHER_NAMES = """NSURL NSWorkspace NSPasteboard NSAppleScript NSXPCConnection NSInputStream NSDistributedNotificationCenter NSUbiquitousKeyValueStore
    NSClassFromString dlopen xpc_dictionary_create_empty posix_spawn""".split()


def check_other_ways_out(directory: Path, benign: Path):
    check(verify.unexpected_imports(benign) == [], "목록 대조군(안 걸려야 함): 파일 주소만 쓰는 실행 파일")
    executable = swiftc(directory, "other-ways-out", OTHER_WAYS_OUT, "-lcurl")
    check(verify.network_findings(executable) == [], "목록 대조군: 아는 이름의 그물에는 걸리지 않는 길들이다")
    found = verify.unexpected_imports(executable)
    names = {re.sub(r"^_(?:OBJC_CLASS_\$_)?", "", symbol) for symbol in found}
    for name in OTHER_NAMES:
        check(name in names, f"목록 대조군(걸려야 함): {name} → {found}")
    for label, pattern in [("URL(string:)", r"3URLV6string.*fC$"), ("URLComponents", "URLComponentsV"), ("libcurl", r"^/usr/lib/libcurl")]:
        check(any(re.search(pattern, symbol) for symbol in found), f"목록 대조군(걸려야 함): {label} → {found}")


def check_binaries():
    with tempfile.TemporaryDirectory(prefix="haneul-nonet-") as scratch:
        directory = Path(scratch)
        benign = compile_benign(directory)
        check(verify.network_findings(benign) == [], "바이너리 대조군(안 잡혀야 함): 네트워크 없는 실행 파일")
        check_other_ways_out(directory, benign)
        check(verify.code_elsewhere(benign) == [], "바이너리 대조군(안 걸려야 함): 코드가 한 파일에 있는 실행 파일")
        (directory / "benign.debug.dylib").write_bytes(b"")
        check(verify.code_elsewhere(benign) == ["benign.debug.dylib"], "바이너리 대조군(걸려야 함): 코드를 옆 파일에 둔 실행 파일")
        controls = {
            "URLSession": ("import Foundation\nlet u = URL(string: \"https://example.invalid\")!\n"
                           "let t = URLSession.shared.dataTask(with: u)\nprint(t)\n", None),
            "BSD socket": ("import Darwin\nlet fd = socket(AF_INET, SOCK_STREAM, 0)\nprint(fd)\n", "_socket"),
            "Network.framework": ("import Network\nlet c = NWConnection(host: \"example.invalid\", port: 80, using: .tcp)\n"
                                  "print(c)\n", None),
        }
        for label, (code, expected) in controls.items():
            executable = swiftc(directory, label.replace(" ", "-").replace(".", ""), code)
            found = verify.network_findings(executable)
            check(bool(found), f"바이너리 대조군(잡혀야 함): {label} → {found[:3]}")
            if expected:
                check(expected in found, f"바이너리 대조군: {label}에서 {expected}를 찾는다 → {found[:5]}")
        # 2026-12-30 (#342): 두 프로세서용을 합친 파일은 어느 쪽에만 있어도 잡아야 한다. 고치기 전에는 지금 Mac에 맞는 쪽만 봤다.
        quiet, talks = directory / "quiet.swift", directory / "talks.swift"
        quiet.write_text("import Darwin\nprint(getpid())\n", encoding="utf-8")
        talks.write_text(controls["BSD socket"][0], encoding="utf-8")
        for arch in ("arm64", "x86_64"):
            both = directory / f"only-{arch}"
            errors = compile_universal(both, "control", {other: [str(talks if other == arch else quiet)] for other in ("arm64", "x86_64")})
            check(not errors, f"두 프로세서용 대조군 컴파일: {errors}")
            check(not errors and "_socket" in verify.network_findings(both), f"바이너리 대조군(잡혀야 함): {arch} 쪽에만 있는 BSD socket")
            check(not errors and "_socket" in verify.unexpected_imports(both), f"목록 대조군(걸려야 함): {arch} 쪽에만 있는 BSD socket")
        # Mach-O가 아닌 파일은 조용히 통과하지 않고 실패해야 한다(닫힌 실패).
        fake = directory / "not-macho"
        fake.write_text("hello\n", encoding="utf-8")
        try:
            verify.network_findings(fake)
            check(False, "Mach-O가 아닌 파일은 실패해야 한다")
        except SystemExit:
            check(True, "Mach-O가 아닌 파일은 실패한다")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--root", type=Path, default=ROOT, help="소스 검사에 쓸 트리(기본: 저장소 루트)")
    args = parser.parse_args()
    check_sources(args.root)
    check_launches(args.root)
    check_ime_binary(args.root)
    check_source_controls()
    check_binaries()
    print(f"ime no network: {checks - failures} passed, {failures} failed")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
