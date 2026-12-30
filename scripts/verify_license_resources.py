#!/usr/bin/env python3
"""2026-10-10: 배포 앱/내장·단독 IME의 고지 원문 누락·오래된 사본을 거부한다.
2026-11-07 (#175): 입력기가 런타임에 읽는 사전도 같은 방식으로 본다. 표가 빠지면 오류 없이 번들 사전 낱말이 변환되지 않는다.
2026-11-07 (#178, 리뷰 security-overlap-F-4): 입력기 바이너리가 네트워크 심볼·프레임워크를 가져다 쓰지 않는지 `nm -u`·`otool -L`로 본다.
PRIVACY.md 2번의 '입력기에는 네트워크 코드가 없다'는 약속을 빌드된 결과물에서 기계로 지키는 자리다."""
import argparse
import re
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
FILES = {
    "LICENSE": ROOT / "LICENSE",
    "NOTICE": ROOT / "NOTICE",
    "ACKNOWLEDGEMENTS.md": ROOT / "ACKNOWLEDGEMENTS.md",
    "HaneulKeyboard-MIT-legacy.txt": ROOT / "LICENSES/HaneulKeyboard-MIT-legacy.txt",
}
# 입력기 번들에 있어야 하는 사전. 메인 앱은 영어 사전을 싣지 않는다.
IME_DICTIONARIES = {
    "english_bundled.txt", "english_common.txt", "english_supplement.txt",
    "korean_words.txt", "phonetic_dictionary.json",
}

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

# 2026-12-30 (#323): 위 두 그물은 아는 이름만 잡는다. 입력기가 쓰는 것은 몇 가지뿐이라, 거꾸로 '쓰기로 한 것'을 적어 두고 목록에 없는 것이 하나라도
# 생기면 거부한다. 다른 프로그램을 켜거나(posix_spawn) 말을 거는(NSXPCConnection) 길과 이름으로 찾아 쓰는 길(dlopen·NSClassFromString)도 걸린다.
# 걸렸다고 잘못은 아니다. 무엇에 쓰는지 보고, 친 글자를 밖으로 내보낼 길이 아니면 여기에 더한다.
IME_LIBRARY = re.compile(r"/System/Library/Frameworks/(?:AppKit|Carbon|CoreFoundation|CoreGraphics|CoreServices|Foundation|InputMethodKit|Security)"
                         r"\.framework/|/usr/lib/swift/|/usr/lib/lib(?:System\.B|objc\.A)\.dylib$")
IME_NAMES = set("""
    IMKInputController IMKServer NSApplication NSArray NSAttributedString NSBundle NSColor NSDictionary NSFileManager NSLock NSNumber NSObject
    NSPipe NSPropertyListSerialization NSString NSTask NSUserDefaults OS_dispatch_queue _TtCs12_SwiftObject
    IsSecureEventInputEnabled LSCopyApplicationURLsForBundleIdentifier
    TISCopyCurrentKeyboardInputSource TISCreateInputSourceList TISDisableInputSource TISGetInputSourceProperty TISSelectInputSource
    kTISCategoryKeyboardInputSource kTISPropertyBundleID kTISPropertyInputSourceCategory kTISPropertyInputSourceID kTISPropertyInputSourceIsASCIICapable
    kTISPropertyInputSourceIsEnabled kTISPropertyInputSourceIsSelectCapable kTISPropertyInputSourceIsSelected kTISPropertyInputSourceType
    kTISTypeKeyboardInputMethodModeEnabled kTISTypeKeyboardInputMode kTISTypeKeyboardLayout
    SecCodeCopySigningInformation SecRequirementCreateWithString SecStaticCodeCheckValidity SecStaticCodeCreateWithPath kSecCodeInfoTeamIdentifier
    CFBooleanGetValue CFErrorGetCode CFStringConvertEncodingToNSStringEncoding CGRectEqualToRect CGRectGetHeight
    NSCocoaErrorDomain NSPOSIXErrorDomain NSFileSystemFileNumber NSFileSystemNumber NSFileType NSFileTypeDirectory NSFileTypeSymbolicLink
    NSMarkedClauseSegmentAttributeName NSUnderlineColorAttributeName NSUnderlineStyleAttributeName
    _Block_copy _Block_release _NSConcreteStackBlock __chkstk_darwin __stack_chk_fail __stack_chk_guard _objc_empty_cache _os_log_impl os_log_type_enabled
    bzero exit malloc_size memcpy memmove memset
    objc_allocWithZone objc_msgSend objc_msgSendSuper2 objc_opt_self objc_release objc_retain objc_retainAutoreleasedReturnValue
""".split())
# Swift 쪽 이름은 컴파일러 판마다 달라 목록으로 두지 않고, 주소를 파일 경로가 아닌 방법으로 만드는 것만 본다. 주소가 모두 파일이면 `Data(contentsOf:)`도 파일만 읽는다.
SWIFT_OUTSIDE = re.compile(r"^_\$s10Foundation3URLV(?!15fileURLWithPath).*f[Cc]$|^_\$s10Foundation3URLVSe|URLComponents|^_\$s3XPC")


def _run(tool: str, executable: Path) -> list[str]:
    flag = "-u" if tool == "nm" else "-L"
    result = subprocess.run([tool, flag, str(executable)], capture_output=True, text=True)
    if result.returncode != 0:
        raise SystemExit(f"FAIL: `{tool} {flag}`를 실행하지 못했다: {executable}: {result.stderr.strip()[:200]}")
    return result.stdout.splitlines()


def code_elsewhere(executable: Path) -> list[str]:
    """2026-12-30 (#323): 코드가 옆 파일에 있으면 아래 두 검사는 껍데기만 보게 된다(Xcode의 Debug 빌드, project.yml의 ENABLE_DEBUG_DYLIB)."""
    return sorted(path.name for path in executable.parent.glob("*.debug.dylib"))


def unexpected_imports(executable: Path) -> list[str]:
    """입력기가 쓰기로 한 목록에 없는 이름·라이브러리."""
    found = {line.strip().split(" (")[0] for line in _run("otool", executable) if line.startswith("\t")}
    found = {library for library in found if not IME_LIBRARY.match(library)}
    for line in _run("nm", executable):
        symbol = line.strip()
        if not symbol or symbol.endswith(":"):
            continue
        if symbol.startswith(("_$s", "_swift_", "__swift")):
            if SWIFT_OUTSIDE.search(symbol):
                found.add(symbol)
        elif re.sub(r"^_(?:OBJC_(?:META)?CLASS_\$_)?", "", symbol) not in IME_NAMES:
            found.add(symbol)
    return sorted(found)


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
        executable = app / "Contents/MacOS/HaneulKeyboardIM"
        if not executable.is_file():
            raise SystemExit(f"FAIL: missing IME executable: {executable}")
        elsewhere = code_elsewhere(executable)
        if elsewhere:
            raise SystemExit(f"FAIL: 입력기의 코드가 실행 파일이 아니라 옆 파일에 있어 검사할 수 없다: {elsewhere}")
        found = network_findings(executable)
        if found:
            raise SystemExit(f"FAIL: 입력기 바이너리가 네트워크 심볼·라이브러리를 쓴다: {found[:8]}")
        extra = unexpected_imports(executable)
        if extra:
            raise SystemExit(f"FAIL: 입력기가 쓰기로 한 목록(IME_NAMES·IME_LIBRARY)에 없는 것을 쓴다: {extra[:8]}")
    print(f"PASS: current LICENSE + NOTICE + acknowledgements + legacy MIT: {app}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("apps", nargs="+", type=Path)
    args = parser.parse_args()
    if b"Apache License" not in FILES["LICENSE"].read_bytes():
        raise SystemExit("FAIL: expected Apache License")
    for app in args.apps:
        verify(app)
