import SwiftUI

/// 2026-12-31 (#355): 설정 카드 안에 놓는 목록. 높이는 쓰는 쪽이 `.frame(height:)`로 정하고, 넘치는 줄은 안에서 스크롤한다.
/// 시스템 `List`를 쓰지 않는 이유: macOS 27에서 `Form` 안의 `List`는 스크롤되지 않는다. 휠을 바깥 화면으로 넘겨 아홉째 줄부터 볼 수도 지울 수도 없었다(실측).
/// 테두리·줄무늬·줄 높이·여백은 그때까지 쓰던 `.listStyle(.bordered(alternatesRowBackgrounds: true))`를 화소로 재어 맞췄다.
/// 시트 안의 목록은 `Form` 밖이라 스크롤된다. 그쪽은 시스템 `List`를 그대로 쓴다.
struct SettingsList<Item: Hashable, Row: View>: View {
    let items: [Item]
    /// 2026-09-21 (#60): 빈 상태 문구도 목록 테두리 안에 넣는다. 비었다고 높이가 달라지면 화면이 덜컥거린다.
    let emptyText: String
    @ViewBuilder let row: (Item) -> Row
    @Environment(\.colorScheme) private var scheme
    /// 키보드로 옮긴 초점이 있는 줄(macOS의 `키보드 탐색`을 켠 경우).
    @FocusState private var focusedItem: Item?

    private static var frameShape: RoundedRectangle { RoundedRectangle(cornerRadius: 3) }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    if items.isEmpty {
                        line(striped: false) { Text(emptyText).settingsCaption() }
                    } else {
                        ForEach(Array(items.enumerated()), id: \.element) { index, item in
                            line(striped: !index.isMultiple(of: 2)) { row(item) }.focused($focusedItem, equals: item)
                        }
                    }
                }
            }
            // 초점이 간 줄을 가운데에 둔다. 앞뒤 줄까지 보여야 Tab이 이어진다. 보이지 않는 줄은 아직 만들어지지 않아 Tab이 목록을 건너뛴다(실측).
            .onChange(of: focusedItem) { _, item in if let item { proxy.scrollTo(item, anchor: .center) } }
        }
        // 넘치지 않는 목록 위에서 굴리면 설정 화면 전체가 움직인다.
        .scrollBounceBehavior(.basedOnSize)
        .clipShape(Self.frameShape)
        .overlay { Self.frameShape.stroke(.separator).allowsHitTesting(false) }
        // 카드(`HaneulSettingsSection`)가 주는 큰 글자·큰 버튼을 줄 안까지 들이지 않는다. 기호는 시스템 크기로 두고, 글자의 글꼴은 줄에서 글자마다 준다.
        .font(.body)
        .controlSize(.regular)
    }

    private func line<Content: View>(striped: Bool, @ViewBuilder content: () -> Content) -> some View {
        content()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .frame(minHeight: 24)
            .background(striped ? stripe : .clear)
    }

    private var stripe: Color {
        Color(nsColor: scheme == .dark ? NSColor.alternatingContentBackgroundColors[1] : .quaternarySystemFill)
    }
}
