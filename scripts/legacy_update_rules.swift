import Foundation

// 2026.11.17 앱의 업데이터가 새 ZIP을 받아들이는 규칙. **고치지 않는다.**
// 2026-12-30 (#305): 앱의 업데이트 코드는 OnePercent로 바뀌었지만, 이미 깔린 2026.11.17은 자기 코드로 새 ZIP을 받는다.
// 그 사용자가 남아 있는 동안 배포 ZIP은 이 규칙도 지나야 한다. 여기서 막히는 ZIP을 게시하면 그 사용자의 앱 안 업데이트가 끊긴다.
// 표시 아래는 태그 2026.11.17의 `Sources/Update/UpdateDecisions.swift`에서 그대로 떼어 왔다(주석이 가리키는 옛 파일은 이제 없다).
// 한 글자라도 바뀌면 scripts/test_update_zip_rules.py가 실패한다. 앱에는 들어가지 않고 check_update_zip.swift하고만 함께 컴파일한다.

/// 옛 코드가 다른 파일에서 가져다 쓰던 값.
enum AppMoveDecision { static let destinationName = "HaneulKeyboard.app" }
/// `UpdateDecision.maxAssetBytes`: 이보다 큰 ZIP은 새 버전으로 보지도 않는다.
let legacyMaxAssetBytes = 200 * 1024 * 1024
/// `UpdateDecision.assetName(forTag:)`: 이 이름이 아니면 "설치 파일이 아직 준비되지 않았다"고 한다.
func legacyAssetName(forTag tag: String) -> String { "HaneulKeyboard_\(tag).zip" }

// ===== 2026.11.17 =====
// MARK: - CalVer

/// 정식 배포는 0을 채운 `YYYY.MM.DD`, 핫픽스는 `YYYY.MM.DD_hotfixN`(N = 1, 2, …). 이전 설치본과의 비교를
/// 위해 2~3칸 숫자 파싱을 유지한다. 접미어가 있는 새 날짜는 달력 유효성도 검사하며,
/// 과거 숫자 버전은 독립된 정수로 비교한다. 실제 배포 날짜는 릴리스 체크리스트에서 확인한다.
/// 2026-11-04 (#131): 오너 결정으로 핫픽스에 번호를 붙인다(2026-10-10 합의는 `_hotfix` 하나·하루 1개였다).
/// 원래 판 날짜를 유지한 채 같은 판에 여러 번 낼 수 있다. 공개된 적 없는 맨 `_hotfix`는 받지 않는다.
struct CalVer: Equatable, Comparable, Sendable, CustomStringConvertible {
    let year: Int
    let release: Int
    /// 세 번째 칸: 정식 배포의 일(day), 이전 번호의 핫픽스. 없으면 0.
    let hotfix: Int
    /// `_hotfixN`의 N. 기본판은 0. 2026-11-04 (#131)
    let hotfixNumber: Int
    var isHotfix: Bool { hotfixNumber > 0 }
    /// 표시용 원문(`2026.08`). 비교에는 쓰지 않는다.
    let text: String

    static let hotfixMarker = "_hotfix"

    /// `_hotfix1`~`_hotfix999`(ASCII 숫자, 앞자리 0 없음)만 핫픽스 접미어로 인정하고 번호를 돌려준다.
    /// 맨 `_hotfix`·`_hotfix0`·`_hotfix01`·대문자·다른 숫자 체계는 nil.
    static func hotfixNumber(ofSuffix suffix: Substring) -> Int? {
        guard suffix.hasPrefix(hotfixMarker) else { return nil }
        let digits = suffix.dropFirst(hotfixMarker.count)
        guard (1...3).contains(digits.count), digits.first != "0",
              digits.allSatisfy({ $0.isASCII && $0.isNumber }),
              let number = Int(digits) else { return nil }
        return number
    }

    /// 허용: 숫자/점 2~3칸, 각 칸 1~6자리와 날짜 3칸에 붙는 `_hotfixN`. `v2026.08`·`2026`·`2026.08.1.2`·
    /// `2026..08`·`2026.-1`은 전부 nil.
    init?(_ text: String) {
        var numeric = Substring(text)
        var hotfixNumber = 0
        if let marker = text.range(of: Self.hotfixMarker) {
            guard let number = Self.hotfixNumber(ofSuffix: text[marker.lowerBound...]) else { return nil }
            hotfixNumber = number
            numeric = text[..<marker.lowerBound]
        }
        let isHotfix = hotfixNumber > 0
        let parts = numeric.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3 else { return nil }
        // 새 접미어는 날짜 3칸에만 쓴다. 과거 두 칸 번호는 그대로 유지한다.
        if isHotfix, parts.count != 3 { return nil }
        var numbers: [Int] = []
        for part in parts {
            guard !part.isEmpty, part.count <= 6,
                  part.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let n = Int(part) else { return nil }
            numbers.append(n)
        }
        if isHotfix {
            guard parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
                  numbers[0] > 0, (1...12).contains(numbers[1]), (1...31).contains(numbers[2]) else { return nil }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(secondsFromGMT: 0)!
            guard let date = calendar.date(from: DateComponents(year: numbers[0], month: numbers[1], day: numbers[2])) else { return nil }
            let resolved = calendar.dateComponents([.year, .month, .day], from: date)
            guard resolved.year == numbers[0], resolved.month == numbers[1], resolved.day == numbers[2] else { return nil }
        }
        year = numbers[0]
        release = numbers[1]
        hotfix = numbers.count == 3 ? numbers[2] : 0
        self.hotfixNumber = hotfixNumber
        self.text = text
    }

    static func == (a: CalVer, b: CalVer) -> Bool {
        a.year == b.year && a.release == b.release && a.hotfix == b.hotfix && a.hotfixNumber == b.hotfixNumber
    }

    /// 핫픽스 번호는 글자가 아니라 숫자로 비교한다(`_hotfix9` < `_hotfix10`).
    static func < (a: CalVer, b: CalVer) -> Bool {
        (a.year, a.release, a.hotfix, a.hotfixNumber) < (b.year, b.release, b.hotfix, b.hotfixNumber)
    }

    var description: String { text }
}

// MARK: - 업데이트 ZIP 상한 (2026-11-13 #226, 리뷰 security-overlap-C-2)

/// 내려받은 ZIP을 풀 때의 상한. 예전엔 내려받기(200MiB)만 막고 `ditto -x -k`는 크기·항목 수·시간 제한 없이 끝까지 푼 다음에야
/// 서명을 봤다. 공식 릴리스 자산이 바뀌어 압축률이 극단적인 파일이 올라오면 검증 전에 임시 폴더가 디스크를 채울 수 있었다.
/// 근거(2026-11-13 실측, 후보 111 `HaneulKeyboard_2026.9.zip`): 항목 221개, 풀린 크기 81,828,760바이트(압축 62,218,194),
/// `ditto -x -k` 0.20초, 풀린 뒤 디스크 항목 112개·약 80MB. 상한은 그 몇 배로 잡아 앱이 커져도 정상 업데이트를 막지 않게 했다.
struct ArchiveLimits: Equatable, Sendable {
    /// ZIP 목록의 항목 수와 푸는 동안 디스크에 생긴 항목 수의 상한. 실제 221개의 약 9배.
    var entries: Int
    /// 풀린 크기 합계의 상한. 실제 82MB의 약 6.5배, 내려받기 상한(200MiB)보다 커서 정상 압축률은 통과한다.
    var bytes: UInt64
    /// 푸는 시간의 상한. 실제 0.20초의 600배 — 느린 디스크에서도 정상 해제는 끝난다.
    var seconds: TimeInterval

    static let release = ArchiveLimits(entries: 2_000, bytes: 512 * 1024 * 1024, seconds: 120)
}

struct ZipEntry: Equatable, Sendable {
    let name: String
    let uncompressedSize: UInt64
}

struct ZipDirectoryLocation: Equatable, Sendable {
    let entries: Int
    let size: Int
    let offset: Int
}

/// ZIP의 중앙 디렉터리를 직접 읽어 풀기 전에 판단한다(외부 도구의 출력 형식에 기대지 않는다).
/// ⚠️ ZIP이 적은 '풀린 크기'는 믿을 수 없다. 2026-11-13 실측: 1,000바이트로 적힌 항목을 `ditto -x -k`가 64MiB 끝까지 풀었다.
/// 그래서 이 목록 검사는 정직한 큰 파일·이상한 경로를 미리 거르는 1차 관문이고, 실제 상한은 `Updater.extractGuarded`가
/// 푸는 동안 디스크에 쌓인 양·항목 수·시간을 지켜보며(`extractionProblem`) 넘는 순간 해제를 멈춘다.
/// ⚠️ 이름도 믿을 수 없다(2026-11-13 좁은 재검토 install P3-5 실측): `ditto -x -k`는 중앙 목록이 아니라 파일마다 붙은 머리글의 이름으로 푼다.
/// 목록에는 앱 안 이름을, 머리글에는 다른 이름을 적으면 목록 검사를 지나 앱 폴더 밖(추출 폴더 맨 위)에 풀린다. `..`·절대 경로는 ditto가 떼어 내
/// 추출 폴더 밖으로는 나가지 않는다. 그래서 풀고 난 뒤 맨 위가 앱 폴더 하나인지 `extractedTopLevelProblem`으로 다시 본다.
/// 배포 ZIP(`ditto -c -k --keepParent`)은 주석·ZIP64가 없고 모든 항목이 `HaneulKeyboard.app/` 아래다. 그 밖의 꼴은 거부한다(fail-closed).
/// 배포 스크립트도 만든 ZIP을 이 코드로 검사한다(`scripts/check_update_zip.swift`) — ZIP 만드는 방법이 바뀌어 현장 업데이트가 거부되는 일을 빌드에서 막는다.
enum UpdateArchive {
    /// 끝에서 읽을 바이트 수. 끝 레코드(22바이트)와 바로 앞 ZIP64 위치 레코드(20바이트)를 본다.
    static let tailBytes = 64
    /// 중앙 디렉터리를 읽는 상한. 실제 릴리스는 28,193바이트(항목 221개)다.
    static let maxDirectoryBytes = 4 * 1024 * 1024

    private static func u16(_ b: [UInt8], _ i: Int) -> Int { Int(b[i]) | Int(b[i + 1]) << 8 }
    private static func u32(_ b: [UInt8], _ i: Int) -> UInt32 {
        UInt32(b[i]) | UInt32(b[i + 1]) << 8 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 24
    }
    private static func signature(_ b: [UInt8], _ i: Int, _ third: UInt8, _ fourth: UInt8) -> Bool {
        i >= 0 && i + 4 <= b.count && b[i] == 0x50 && b[i + 1] == 0x4b && b[i + 2] == third && b[i + 3] == fourth
    }

    /// 파일 끝(`tail`)의 끝 레코드에서 중앙 디렉터리 위치를 읽는다. 주석이 붙었거나, 여러 디스크·ZIP64이거나,
    /// 중앙 디렉터리가 끝 레코드 바로 앞에 꼭 붙어 있지 않으면 nil.
    static func directoryLocation(tail: [UInt8], fileSize: Int) -> ZipDirectoryLocation? {
        guard tail.count >= 22, tail.count <= fileSize else { return nil }
        let index = tail.count - 22
        guard signature(tail, index, 0x05, 0x06), u16(tail, index + 20) == 0 else { return nil }
        if signature(tail, index - 20, 0x06, 0x07) { return nil }
        let disk = u16(tail, index + 4), directoryDisk = u16(tail, index + 6)
        let onDisk = u16(tail, index + 8), total = u16(tail, index + 10)
        let size = u32(tail, index + 12), offset = u32(tail, index + 16)
        guard disk == 0, directoryDisk == 0, onDisk == total, total != 0xffff,
              size != 0xffff_ffff, offset != 0xffff_ffff, Int(size) <= maxDirectoryBytes,
              Int(offset) + Int(size) == fileSize - 22 else { return nil }
        return ZipDirectoryLocation(entries: total, size: Int(size), offset: Int(offset))
    }

    /// 중앙 디렉터리의 항목 이름·풀린 크기. 형식이 어긋나거나(서명·길이·UTF-8) ZIP64 표시가 있거나 남는 바이트가 있으면 nil.
    static func entries(centralDirectory d: [UInt8], expectedCount: Int) -> [ZipEntry]? {
        var result: [ZipEntry] = []
        var position = 0
        for _ in 0..<expectedCount {
            guard position + 46 <= d.count, signature(d, position, 0x01, 0x02) else { return nil }
            let compressed = u32(d, position + 20), size = u32(d, position + 24)
            let nameLength = u16(d, position + 28)
            let next = position + 46 + nameLength + u16(d, position + 30) + u16(d, position + 32)
            guard compressed != 0xffff_ffff, size != 0xffff_ffff, u16(d, position + 34) == 0,
                  nameLength > 0, next <= d.count,
                  let name = String(bytes: d[(position + 46)..<(position + 46 + nameLength)], encoding: .utf8) else { return nil }
            result.append(ZipEntry(name: name, uncompressedSize: UInt64(size)))
            position = next
        }
        return position == d.count ? result : nil
    }

    /// 항목 이름이 `<앱>/` 아래의 평범한 상대 경로인가(`..`·`.`·빈 칸·역슬래시·NUL 없음). 폴더 항목의 끝 `/`는 허용한다.
    static func isInsideApp(_ name: String, appName: String = AppMoveDecision.destinationName) -> Bool {
        guard name.hasPrefix(appName + "/"), !name.contains("\\"), !name.contains("\0") else { return false }
        let parts = name.split(separator: "/", omittingEmptySubsequences: false)
        for (index, part) in parts.enumerated() {
            if part.isEmpty { if index == parts.count - 1 { continue }; return false }
            if part == "." || part == ".." { return false }
        }
        return true
    }

    /// 풀기 전 목록 판단. nil이면 풀어도 된다.
    static func problem(_ entries: [ZipEntry], limits: ArchiveLimits, appName: String = AppMoveDecision.destinationName) -> String? {
        guard !entries.isEmpty else { return "압축 파일이 비어 있음" }
        guard entries.count <= limits.entries else { return "항목이 너무 많음(\(entries.count)개, 최대 \(limits.entries)개)" }
        var total: UInt64 = 0
        for entry in entries {
            let (sum, overflow) = total.addingReportingOverflow(entry.uncompressedSize)
            guard !overflow, sum <= limits.bytes else { return "풀린 크기가 너무 큼(최대 \(limits.bytes / 1024 / 1024)MB)" }
            total = sum
            guard isInsideApp(entry.name, appName: appName) else { return "\(appName) 밖의 항목이 있음" }
        }
        return nil
    }

    /// 풀고 난 뒤 추출 폴더 맨 위 판단. 정확히 앱 폴더 하나여야 한다(숨은 파일 포함). nil이면 통과.
    /// 2026-11-13 (#226, 좁은 재검토 install P3-5): 목록 이름과 머리글 이름이 다른 ZIP을 여기서 거른다(위 enum 주석).
    static func extractedTopLevelProblem(_ names: [String], appName: String = AppMoveDecision.destinationName) -> String? {
        names == [appName] ? nil : "압축을 푼 맨 위에 \(appName) 말고 다른 항목이 있음(\(names.count)개)"
    }

    /// 푸는 동안의 판단. 디스크에 쌓인 양·항목 수·걸린 시간 중 하나라도 상한을 넘으면 멈출 이유를 돌려준다.
    static func extractionProblem(bytes: UInt64, items: Int, elapsed: TimeInterval, limits: ArchiveLimits) -> String? {
        if bytes > limits.bytes { return "풀린 크기가 상한을 넘음(최대 \(limits.bytes / 1024 / 1024)MB)" }
        if items > limits.entries { return "풀린 항목이 상한을 넘음(최대 \(limits.entries)개)" }
        if elapsed > limits.seconds { return "압축 해제가 \(Int(limits.seconds))초 안에 끝나지 않음" }
        return nil
    }
}
