import AppKit
import CoreText
import SwiftUI

/// 2026-11-08 오너(#209): 앱 글자를 전부 마루부리(네이버, 공개 글꼴)로 맞춘다.
/// 고운바탕은 뺐다 — 큰 제목에서는 멋있지만 작은 머리글에서 둔하고, 시스템 고딕 내용과 부딪혔다("명조체로 전부 다").
/// 굵기는 Regular·SemiBold·Bold 셋만 넣는다(공식 OTF, 합쳐 약 2MB). 라이선스 `Resources/Onboarding/MaruBuri-OFL.txt`.
/// 이 앱 프로세스에만 등록한다. 파일을 못 읽으면 시스템 명조로 물러난다.
/// 아이콘(SF Symbols) 크기 지정과 안내 화면 속 macOS 메뉴바 흉내(시계)는 시스템 글꼴을 그대로 쓴다.
enum AppFont {
    enum Weight { case regular, semibold, bold }

    /// 2026-12-30 (#316, 리뷰 2): 이름을 적어 두고 쓸 때마다 찾는 대신 글꼴을 쥐고 있는다. 전체 제거의 결과 창은 앱 번들이 지워진 뒤에 그려지는데,
    /// 그때 이름으로 다시 찾으면 엉뚱한 글꼴이 나와 글자가 모두 네모(`?`)가 될 수 있었다(시험으로 재현). 쥐고 있던 글꼴은 파일이 없어져도 그대로 그려진다.
    private static let faces: [Weight: CTFont] = {
        var out: [Weight: CTFont] = [:]
        for (weight, file) in [(Weight.regular, "MaruBuri-Regular"), (.semibold, "MaruBuri-SemiBold"), (.bold, "MaruBuri-Bold")] {
            guard let url = Bundle.main.url(forResource: file, withExtension: "otf") else { continue }
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            if let descriptor = (CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor])?.first {
                out[weight] = CTFontCreateWithFontDescriptor(descriptor, 14, nil)
            }
        }
        return out
    }()

    /// 시스템 굵기를 세 굵기로 접는다: 보통 이하 → Regular, medium·semibold → SemiBold, bold 이상 → Bold.
    static func weight(_ w: Font.Weight) -> Weight {
        if w == .bold || w == .heavy || w == .black { return .bold }
        if w == .medium || w == .semibold { return .semibold }
        return .regular
    }

    /// 2026-11-08 오너(#209): 마루부리는 줄 사이가 좁아 두 줄 설명이 붙어 보였다(3pt로도 "왜 이렇게 가깝지"). 여러 줄 글은 이 간격을 쓴다.
    static let lineSpacing: CGFloat = 6

    static func font(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        if let face = faces[Self.weight(weight)] { return Font(CTFontCreateCopyWithAttributes(face, size, nil, nil)) }
        return .system(size: size, weight: weight, design: .serif)
    }

    static func nsFont(size: CGFloat, weight: Font.Weight = .regular) -> NSFont {
        if let face = faces[Self.weight(weight)] { return CTFontCreateCopyWithAttributes(face, size, nil, nil) }
        return NSFont.systemFont(ofSize: size)
    }
}

extension Button where Label == Text {
    /// 2026-11-08 (#209): 시스템 버튼(.bordered 등)은 환경 글꼴을 따르지 않는다. 글자에 마루부리를 직접 준다.
    init(maru title: String, size: CGFloat = 14, role: ButtonRole? = nil, action: @escaping () -> Void) {
        self.init(role: role, action: action) { Text(title).font(AppFont.font(size: size)) }
    }
}
