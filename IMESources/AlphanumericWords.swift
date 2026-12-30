import Foundation

/// 2026-10-06 (#5): 오너가 지정한 영숫자 이름. 패턴 추론 없이 전체 일치만 허용한다.
/// 조회는 소문자, 출력은 조합기가 보관한 실제 키열(Shift 포함)을 사용한다.
enum AlphanumericWords {
    /// 2026-12-30 (#294): 종이 크기·코덱·파일 형식·3D 프로그램·흔한 표기를 더했다. `3소`·`5시`처럼 우리말이 되는 꼴은 넣지 않는다.
    static let words: Set<String> = Set("""
        800t t800 a24 a16z a7r
        a3 a4 a5 b4 b5 h264 h265 m4a m4v m2ts bz2 cr2 cr3 r3d
        3de 3de4 tde4 3dequalizer 3dequalizer4 3ds c4d cinema4d k8s n8n v0 1v1 co2 h2o
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    private static let prefixes: Set<String> = Set(words.flatMap { word in
        (1...word.count).map { String(word.prefix($0)) }
    })

    static func isDigit(_ c: Character) -> Bool { c.isASCII && c.isNumber }
    static func contains(_ keys: String) -> Bool { words.contains(keys.lowercased()) || isVersion(keys) }
    static func hasPrefix(_ keys: String) -> Bool { prefixes.contains(keys.lowercased()) || isVersion(keys) }

    /// 버전 표기(v2·v001). 2026-12-30 (#294): 장면 파일 이름에 늘 붙는 말인데 `ㅍ001`로 남았다. ㅍ 하나 뒤에 숫자가 붙는 우리말은 없다.
    private static func isVersion(_ keys: String) -> Bool {
        (2...5).contains(keys.count) && (keys.first == "v" || keys.first == "V") && keys.dropFirst().allSatisfy(isDigit)
    }
}
