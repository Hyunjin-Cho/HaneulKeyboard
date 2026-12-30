import Foundation

/// 2026-12-30 (#304): 점 바로 뒤에서만 영어로 보는 파일 확장자(`파일.xml`·`scene.ma`). 단독으로 쳐도 안전한 확장자(txt·exr·png)는 사전에 있다.
/// 여기 있는 것은 단독이면 우리말과 겹친다: xml=틔, xls=틴, tif=샬(사람 이름), edl=ㄷ이, stl=ㄴ시. 그래서 점과 떨어지면 바꾸지 않는다.
/// 후보는 한글만 있는 후기·댓글 118만 줄에 넣어 보고 골랐다. so(내)·go(해)·sh(노)·ass는 점 뒤에서도 겹쳐 넣지 않는다.
enum FileExtensions {
    /// 지금 치는 낱말 바로 앞이 점인가, 그 점 앞은 무엇이었나.
    enum Position {
        case notAfterDot
        /// 점 앞이 한글·빈칸·기호(`파일.xml`, ` .xml`). `안녕..` 같은 말줄임 뒤는 여기 들지 않는다.
        case afterDot
        /// 점 앞이 영어·숫자(`scene.ma`, `shot010.ma`).
        case afterASCIIDot
    }

    static let afterDot: Set<String> = [
        "aaf", "acb", "aco", "aif", "amf", "arx", "ase", "caf", "cin", "dae", "dff", "docm", "edl", "eml", "eps", "hlsl", "ics", "idml",
        "iff", "jpe", "mdl", "mjs", "mra", "odp", "oga", "osl", "otl", "pbm", "pcx", "pgm", "pnm", "psb", "ptx", "rdc", "rtf", "sgi", "smi",
        "spp", "ssa", "stl", "tex", "tgz", "tif", "ttc", "vcf", "vob", "vtt", "xcf", "xls", "xlsm", "xml", "zst", "ztl",
    ]

    /// 한글 문장 끝의 점 뒤에도 나오는 꼴이라(`좋아요.ㅡㅠ`=mb, `청.산.규.리`=rb, `미쳤다.켁`=zpr) 점 앞이 영어·숫자일 때만 받는다.
    static let afterASCIIDot: Set<String> = [
        "cc", "cmd", "db", "eot", "gz", "ma", "mb", "pl", "rb", "rs", "sys", "ts", "tx", "wma", "xz", "zpr",
    ]

    /// 모두 소문자거나 모두 대문자일 때만 확장자로 본다. 섞인 것(`ㅖㄴㅠ`)은 Shift로 친 한글일 수 있다.
    static func matches(_ keys: String, at position: Position) -> Bool {
        guard position != .notAfterDot else { return false }
        let lowered = keys.lowercased()
        guard keys == lowered || keys == keys.uppercased() else { return false }
        return afterDot.contains(lowered) || (position == .afterASCIIDot && afterASCIIDot.contains(lowered))
    }
}
