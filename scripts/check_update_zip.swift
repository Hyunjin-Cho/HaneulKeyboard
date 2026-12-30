// 2026-11-13 (#226, 좁은 재검토 install P3-5): 배포 스크립트가 만든 ZIP을 **이미 깔린 앱**의 규칙으로 본다.
// 앱은 배포 ZIP의 꼴(주석·ZIP64 없음, 모든 항목이 HaneulKeyboard.app/ 아래)에 묶여 있어서, ZIP 만드는 방법이 바뀌면 현장 업데이트가 거부된다.
// 그 어긋남을 빌드에서 멈추게 하는 관문이다. 사용: build_notarize_install.sh가 scripts/legacy_update_rules.swift와 함께 컴파일해 돌린다.
// 2026-12-30 (#305): 업데이트를 OnePercent로 바꾼 뒤로 이 관문은 2026.11.17까지의 앱을 맡는다(이름과 크기도 본다). 새 앱이 받을지는 onepercent-check가 본다.
// 종료 코드: 0 = 통과, 1 = 거부(이유 출력), 2 = 사용법 오류.
import Foundation

@main
enum CheckUpdateZip {
    static func main() {
        guard CommandLine.arguments.count == 2 else {
            FileHandle.standardError.write(Data("usage: check_update_zip <zip>\n".utf8))
            exit(2)
        }
        let url = URL(fileURLWithPath: CommandLine.arguments[1])
        func refuse(_ reason: String) -> Never {
            print("  ✗ update ZIP check: \(reason)")
            exit(1)
        }
        let name = url.lastPathComponent
        let tag = String(name.dropFirst("HaneulKeyboard_".count).dropLast(".zip".count))
        guard name == legacyAssetName(forTag: tag), CalVer(tag) != nil else {
            refuse("apps up to 2026.11.17 only take a ZIP named HaneulKeyboard_<version>.zip, not \(name)")
        }
        guard let data = FileManager.default.contents(atPath: url.path) else { refuse("cannot read \(url.path)") }
        guard data.count <= legacyMaxAssetBytes else {
            refuse("\(data.count) bytes is over the \(legacyMaxAssetBytes) byte limit of apps up to 2026.11.17")
        }
        let bytes = [UInt8](data)
        let tail = Array(bytes.suffix(UpdateArchive.tailBytes))
        guard let location = UpdateArchive.directoryLocation(tail: tail, fileSize: bytes.count),
              location.offset + location.size <= bytes.count,
              let entries = UpdateArchive.entries(centralDirectory: Array(bytes[location.offset..<(location.offset + location.size)]),
                                                  expectedCount: location.entries) else {
            refuse("apps up to 2026.11.17 cannot read this ZIP's directory (comment, ZIP64 or layout changed?)")
        }
        if let problem = UpdateArchive.problem(entries, limits: .release) {
            refuse("apps up to 2026.11.17 would refuse this ZIP — \(problem)")
        }
        print("  ✓ update ZIP check: \(entries.count) entries pass the archive check of apps up to 2026.11.17")
    }
}
