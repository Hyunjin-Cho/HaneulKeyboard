import Foundation

/// 2026-10-07 (#82): 키보드로 입력하는 단위 표기. 단위 환산/철자 교정은 하지 않는다.
/// 대소문자는 의미가 다를 수 있어 정확히 조회하고, 출력에는 원래 키열을 쓴다.
/// 공식 기호와 실용 ASCII 별칭을 구분한 근거/제외 기준: docs/measurement-units.md.
/// 2026-10-08: 메가픽셀의 실용 표기 mp/MP/Mp 추가. 입력 대소문자를 보존한다.
/// 2026-12-30 (#315): 주파수 뒤의 fm(`91.9 fm`·`91.9fm에서`) 추가. 단독 fm(르)은 이제 앞이 영어일 때만 바뀐다.
enum MeasurementUnits {
    static let symbols: Set<String> = Set("""
        m mm cm dm km um nm pm fm angstrom in ft yd mi nmi mil
        g kg mg ug ng oz lb lbs t ton
        L l ml mL cl cL dl dL hl hL kl kL ul uL cc pt qt gal floz
        s ms us ns ps min h hr d wk
        Hz kHz MHz GHz THz hz khz mhz ghz thz fps rpm
        K mol mmol umol nmol cd rad sr
        N mN kN MN Pa hPa kPa MPa GPa bar mbar psi atm Torr torr
        J mJ kJ MJ GJ cal kcal eV keV MeV GeV
        W mW kW MW GW Wh mWh kWh MWh
        A mA uA nA Ah mAh C V mV kV F uF nF pF ohm kohm Mohm S mS H mH
        Wb T mT lm lx Bq kBq MBq Gy mGy Sv mSv uSv kat ha acre
        bit B KB MB GB TB PB KiB MiB GiB TiB PiB kb mb gb tb pb
        bps kbps Mbps Gbps mbps gbps dpi ppi px mp MP Mp em rem dB dBA ppm ppb ppt
        k M p P D G x X w v ti Ti TI ea EA won
        KG Kg KM Km CM Cm MM kw KW mcg kgf lbf cGy pmol kmol
        VA kva kVA MVA kv ma pA kA uW uJ Nm uT mpa kpa TW TeV GWh TWh GBq Vpp uf nf pf IU iu mmHg mmhg inHg
        Mhz Ghz Khz Mb Gb Tb EB ZB EiB MBps Kbps Tbps tbps IOPS iops TFLOPS
        dBm dBi dBu dBFS LUFS lufs LKFS lpi ppd vw vmin vmax degC degF deg arcmin arcsec mrad
        sqft sqm cfm gpm lpm awg AWG sec mo yr yrs kn kts pcs PCS ppl pts pp bp tbsp XL XP
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    static func contains(_ raw: String) -> Bool { symbols.contains(raw) }

    /// 2026-11-08 오너 결정(#194): 숫자가 붙을 때만 바꾸는 단위. 단독 `nm`(ㅜㅡ)은 그대로 두고 `10nm`·`10 nm`·`1.5nm`은 바꾼다.
    /// 숫자 뒤 판정은 `allowsAfterQuantity`가 맡으므로 이 목록을 보지 않는다.
    /// 2026-11-10 오너 결정(#222): 소문자 바이트 단위(kb·mb·gb·tb·pb)도 이 단위 경로에서는 숫자가 붙을 때만 바꾼다. 단독 `ㅡㅠ`(우는 표정)·`휴`·`슈`는 그대로다.
    /// 2026-11-13 정정(#225, 리뷰 english-dict-F-3, 오너 결정 가 "kb·pb 단독 변환 유지"): 이 목록은 단위 경로만 막는다.
    /// kb(ㅏㅠ)·pb(ㅔㅠ)는 2026-11-08(#194) 짧은 단어 목록(`EnglishDetector.shortWords`, 모음으로 시작하는 R1 경로)에 있어 단독으로도 바뀐다.
    /// 그래서 실제로 단독이 한글로 남는 것은 nm·mb·gb·tb다(gb·tb는 표제어 휴·슈 veto, nm·mb는 이 목록). 시험이 이 겹침을 kb·pb로 고정한다.
    /// 지금 어느 단위가 단독·숫자 뒤에서 바뀌는지는 `bash scripts/audit_units.sh`로 확인한다(목록·개수를 문서에 박지 않는다).
    /// 2026-12-30 (#294): 새로 넣은 단위 중 한글 꼴이 표정·초성체·흔한 음절과 가까운 것도 숫자가 붙을 때만 바꾼다(ma=ㅡㅁ, sec=ㄴㄷㅊ, won=재ㅜ).
    static let quantityOnlySymbols: Set<String> = Set("""
        nm kb mb gb tb pb
        CM Cm MM kw kv kva VA ma pA kA uW uJ Nm uT mpa kpa uf nf pf IU iu Mb Gb Tb EB ZB
        ti Ti TI ea EA won ppd vw deg awg AWG sec mo yr yrs kn kts ppl pts pp bp XL XP
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    /// 2026-12-30 (#294): 숫자에 **붙여 쓸 때만** 단위로 보는 표기(`2x`·`100w`·`1080ti`·`3ea`). 띄어 쓴 `3 ㅈ`·`2 ㅌ`은 초성체일 수 있어 그대로 둔다.
    static let attachedOnlySymbols: Set<String> = ["x", "X", "w", "v", "ti", "Ti", "TI", "ea", "EA"]

    /// 2026-11-10 오너 결정(#222, "숫자를 앞에 쓰고 뒤에 '슈'를 쓰는 일은 거의 없긴하거든"): 소문자 gb·tb의 한글(휴·슈)은 표제어지만
    /// 숫자에 **붙여 쓴** 경우에는 바이트 단위로 본다(이 Mac 문서·오너 메시지에서 숫자+휴·슈 우리말 0건). 띄어 쓴 `20 휴`는 그대로다.
    /// 붙여 쓴 `3휴가`도 `3gb가`가 된다(Shift+Space로 되돌린다). 휴가·휴일만 막아 보면 더 흔한 `16gb가`·`16gb일`이 깨져서 막지 않았다(2026-11-10 시험).
    static let attachedOverKoreanWord: Set<String> = ["gb", "tb"]

    /// 2026-12-30 (#285): 한글로는 `ㅇ`·`ㄴ`·`ㅎ`·`ㅗ`·`ㅡㅡ` — 그것만으로 대답이 되는 글자와 자판이 같은 단위. 숫자 키가 선택으로 쓰이는 화면에서
    /// `1`로 고른 뒤 친 대답이 `1d`의 d로 바뀌었다. 숫자가 글자로 들어간 것이 확인되지 않은 한 자리 숫자 뒤에서는 바꾸지 않는다.
    static let replyLookalikes: Set<String> = ["d", "s", "g", "h", "mm"]

    /// 정수 또는 소수. 부호는 기존 구두점 경로에 남긴다. `1.`은 수량으로 확정하지 않는다.
    static func isQuantity(_ raw: String) -> Bool {
        let parts = raw.split(separator: ".", omittingEmptySubsequences: false)
        return (1...2).contains(parts.count) && parts.allSatisfy {
            !$0.isEmpty && $0.allSatisfy(AlphanumericWords.isDigit)
        }
    }

    static func splitQuantity(_ raw: String) -> (amount: String, unit: String)? {
        let amount = String(raw.prefix { AlphanumericWords.isDigit($0) || $0 == "." })
        let unit = String(raw.dropFirst(amount.count))
        guard isQuantity(amount), contains(unit) else { return nil }
        return (amount, unit)
    }

    /// 숫자가 있어도 `10이(dl)`·`3치(cl)`처럼 실제 한글은 보호한다.
    /// GB/dB/dL의 Shift처럼 한글 자모를 바꾸지 않는 명시적 대문자가 있으면
    /// 숫자 + 정확한 단위 기호를 영어 의도로 인정한다. QWERTOP Shift는 한글 의도다.
    /// `attached`: 숫자에 바로 붙여 친 단위인가(`20gb`). 띄어 쓴 단위(`20 gb`)는 false.
    static func allowsAfterQuantity(_ unit: String, hangul: String, attached: Bool = false) -> Bool {
        guard contains(unit), KoreanDictionary.isLoaded, attached || !attachedOnlySymbols.contains(unit) else { return false }
        return !KoreanDictionary.contains(hangul)
            || (attached && attachedOverKoreanWord.contains(unit))
            || unit.contains { $0.isUppercase && !"QWERTOP".contains($0) }
    }

    /// 2026-12-30 (#294): 서수(`1st`·`2nd`·`3rd`·`10th`)와 가로x세로(`1920x1080`·`4x4`). 숫자와 어미가 맞을 때만 받는다 —
    /// `th`를 단위 목록에 넣으면 `3소`가 `3th`가 된다. 11·12·13은 `th`만 맞다.
    static func isOrdinalOrSize(_ raw: String) -> Bool {
        let number = raw.prefix(while: AlphanumericWords.isDigit), tail = raw.dropFirst(number.count)
        guard let last = number.last, let mark = tail.first else { return false }
        if mark == "x" || mark == "X" {
            let height = tail.dropFirst()
            return !height.isEmpty && height.allSatisfy(AlphanumericWords.isDigit)
        }
        let teen = number.dropLast().last == "1"
        switch tail {
        case "st": return last == "1" && !teen
        case "nd": return last == "2" && !teen
        case "rd": return last == "3" && !teen
        case "th": return teen || !"123".contains(last)
        default: return false
        }
    }
}
