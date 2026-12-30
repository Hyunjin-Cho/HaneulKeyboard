import Foundation

/// 2026-12-30 (#291): 개인 사전 내보내기·가져오기 파일의 형식. 화면과 UserDefaults에 기대지 않아 `Tests/PersonalDictionaryFileTests.swift`가 직접 부른다.
/// 메인 앱에만 들어간다 — 입력기(IME)에는 파일을 읽는 코드를 넣지 않는다.
///
/// 형식: UTF-8, 줄바꿈 LF. `#`으로 시작하는 줄은 설명이고, `[변환 추가]`·`[변환 금지]` 아래에 한 줄에 한 단어를 적는다.
/// 단어 검사·중복 정리는 전부 `PersonalDictionary`의 함수를 부른다. 여기에 규칙을 따로 만들면 화면에서 못 넣는 단어가 파일로 들어온다.
enum PersonalDictionaryFile {
    static let defaultFileName = "하늘키보드 개인 사전.txt"
    static let forceHeader = "변환 추가"
    static let blockHeader = "변환 금지"

    /// 파일 하나의 크기 상한 128KB. 영어 단어 약 14,000개(한 줄 9바이트)다.
    /// 입력기는 글자마다 이 목록을 다시 읽는다. 2026-12-30 실측(M1 Max, -O): 1,000개(8KB) 0.16ms, 10,000개(87KB) 2.6ms,
    /// 25,000개(219KB) 9.3ms, 100,000개(878KB) 47ms. 타자가 느려지기 전에서 끊었다.
    static let maxBytes = 128 * 1024

    enum ReadError: Error, CaseIterable {
        case unreadable, tooLarge, notText, notDictionary

        var message: String {
            switch self {
            case .unreadable: return "파일을 읽지 못했어요."
            case .tooLarge: return "파일이 너무 커서 가져오지 못했어요."
            case .notText: return "글자가 깨진 파일이라 가져오지 못했어요."
            case .notDictionary: return "하늘키보드 개인 사전 파일이 아니에요."
            }
        }
    }

    /// 파일에서 읽은 것. 단어는 검사를 통과한 줄 그대로다(정규화는 합칠 때 `PersonalDictionary`가 한다).
    struct Contents: Equatable {
        var force: [String] = []
        var block: [String] = []
        /// 묶음 제목이 없거나 모르는 묶음에 있거나 규칙에 안 맞아 넣지 못하는 줄. 빈 줄과 `#` 줄은 세지 않는다.
        var skippedLines = 0
    }

    /// 합친 결과. 파일의 단어 줄은 `added`·`existing`·`Contents.skippedLines` 중 정확히 하나로 센다.
    struct Merge: Equatable {
        let force: [String]
        let block: [String]
        /// 목록에 새로 생기는 항목.
        let added: Int
        /// 이미 있어서 그대로 두는 줄(파일 안에서 되풀이된 줄 포함).
        let existing: Int
        let skipped: Int
    }

    // MARK: - 내보내기

    /// 같은 목록이면 넣은 순서와 상관없이 바이트까지 같은 글을 만든다. 날짜·컴퓨터 이름은 넣지 않는다.
    static func text(force: [String], block: [String]) -> String {
        var lines = [
            "# 하늘키보드 개인 사전",
            "# 한 줄에 한 단어씩 적어요.",
            "# 설정의 개인 사전에서 ‘가져오기...’로 불러올 수 있어요.",
        ]
        lines += ["", "[\(forceHeader)]"] + PersonalDictionary.forceEntries(force)
        lines += ["", "[\(blockHeader)]"] + blockEntries(block)
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: - 가져오기

    /// 고른 파일을 상한까지만 읽는다. 큰 파일을 통째로 메모리에 올리지 않고, 폴더·장치 파일은 열지 않는다.
    static func read(_ url: URL) -> Result<Contents, ReadError> {
        let file = url.resolvingSymlinksInPath()
        guard (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
              let handle = try? FileHandle(forReadingFrom: file) else { return .failure(.unreadable) }
        defer { try? handle.close() }
        do {
            return parse(try handle.read(upToCount: maxBytes + 1) ?? Data())
        } catch {
            return .failure(.unreadable)
        }
    }

    static func parse(_ data: Data) -> Result<Contents, ReadError> {
        guard data.count <= maxBytes else { return .failure(.tooLarge) }
        let bom = Data([0xEF, 0xBB, 0xBF])
        let body = data.starts(with: bom) ? data.dropFirst(bom.count) : data
        // 깨진 자리는 �로 바뀌므로 바이트가 달라진다. Foundation의 `String(bytes:encoding:)`은 BOM을 스스로 떼기도 해서 쓰지 않는다.
        let text = String(decoding: body, as: UTF8.self)
        guard !body.contains(0), text.utf8.elementsEqual(body) else { return .failure(.notText) }

        enum Section { case force, block, unknown }
        var section = Section.unknown
        var foundHeader = false
        var contents = Contents()
        // LF·CRLF·CR을 모두 줄바꿈으로 본다. CRLF 사이의 빈 줄은 아래에서 함께 걸러진다.
        for raw in text.unicodeScalars.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            let trimmed = String(raw).trimmingCharacters(in: .whitespacesAndNewlines)
            guard let first = trimmed.unicodeScalars.first, first != "#" else { continue }
            // 결합 문자가 든 줄은 제목도 단어도 될 수 없다. 규칙이 아니라 시간 때문에 먼저 비운다 — 결합 문자가 수만 개 붙은 줄은
            // 비교·정규화가 제곱으로 느려져 창이 멈춘다(2026-12-30 실측: 3만 개에 2.8초). NFD로 풀린 한글 자모는 결합 문자(ccc)가 아니다.
            let line = trimmed.unicodeScalars.contains { $0.properties.canonicalCombiningClass != .notReordered } ? "" : trimmed
            // `[`로 시작하는 단어는 없다. 제목을 잘못 고쳤을 때(`[변환 금지`) 아래 단어가 앞 묶음으로 들어가지 않게 모르는 묶음으로 본다.
            if first == "[" {
                // String의 ==는 NFC·NFD를 같은 글자로 본다.
                switch line {
                case "[\(forceHeader)]": section = .force
                case "[\(blockHeader)]": section = .block
                default:
                    section = .unknown
                    contents.skippedLines += 1
                    continue
                }
                foundHeader = true
                continue
            }
            switch section {
            case .force where PersonalDictionary.normalizedForceEntry(line) != nil: contents.force.append(line)
            case .block where PersonalDictionary.normalizedBlockEntry(line) != nil: contents.block.append(line)
            default: contents.skippedLines += 1
            }
        }
        return foundHeader ? .success(contents) : .failure(.notDictionary)
    }

    /// 지금 목록에 파일의 단어를 더한다. 있던 단어는 지우지 않는다.
    ///   - 추가와 금지에 모두 있는 단어는 화면에서 넣을 때처럼 양쪽에 다 둔다. 판정은 금지가 먼저다(`PersonalDictionary.decision`).
    ///   - 대소문자만 다른 단어는 `forceEntries`의 규칙을 따른다: 있던 대문자 표기(QuickTime)를 지키고, 소문자뿐이었으면 파일의 대문자 표기를 더한다.
    static func merge(_ contents: Contents, force: [String], block: [String]) -> Merge {
        let currentForce = PersonalDictionary.forceEntries(force)
        let currentBlock = blockEntries(block)
        let mergedForce = PersonalDictionary.forceEntries(currentForce + contents.force)
        let mergedBlock = blockEntries(currentBlock + contents.block)
        let added = Set(mergedForce).subtracting(currentForce).count + Set(mergedBlock).subtracting(currentBlock).count
        return Merge(force: mergedForce, block: mergedBlock, added: added,
                     existing: contents.force.count + contents.block.count - added, skipped: contents.skippedLines)
    }

    /// 변환 금지 목록의 정리: 화면이 저장하는 것과 같은 정규화·중복 제거·정렬.
    private static func blockEntries(_ raw: [String]) -> [String] {
        Set(raw.compactMap(PersonalDictionary.normalizedBlockEntry)).sorted()
    }
}
