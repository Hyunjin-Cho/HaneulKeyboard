import SwiftUI

/// 2026-12-30 (#291): 개인 사전을 가져오기 전에 무엇이 몇 개 들어가는지 보여 주고 묻는 창. 전체 제거 확인 창(`RemovalSheets.swift`)과 같은 모양이다.
/// 남이 만든 파일일 수 있어 새로 들어갈 단어를 모두 보여 준다. 한국어의 자판 글자(`dkssud`)가 들어 있으면 한국어가 영어로 바뀐다.
/// 새로 넣을 단어가 없으면 물을 것이 없어 `확인`만 보인다.
struct PersonalDictionaryImportSheet: View {
    let preview: PersonalDictionaryFile.Merge
    let onCancel: () -> Void
    let onImport: () -> Void
    @Environment(\.colorScheme) private var scheme

    private var details: [String] {
        var lines: [String] = []
        if preview.existing > 0 { lines.append("이미 있는 단어 \(preview.existing)개는 그대로 둬요.") }
        if preview.skipped > 0 { lines.append("넣을 수 없는 \(preview.skipped)줄은 건너뛰어요.") }
        return lines
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: RemovalSheetLayout.titleGap) {
                Text(preview.added > 0 ? "단어 \(preview.added)개를 가져올까요?" : "새로 넣을 단어가 없어요")
                    .font(OnboardingRiso.titleFont(size: 22))
                    .foregroundStyle(OnboardingRiso.ink(for: scheme))
                if !details.isEmpty {
                    Text(details.joined(separator: "\n"))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if preview.added > 0 {
                List {
                    words("변환 추가", preview.addedForce)
                    words("변환 금지", preview.addedBlock)
                }
                .listStyle(.bordered(alternatesRowBackgrounds: true))
                .frame(height: 180)
            }
            HStack(spacing: 10) {
                Spacer()
                if preview.added > 0 {
                    Button("취소", action: onCancel)
                        .buttonStyle(OnboardingRisoButtonStyle(prominent: false))
                        .keyboardShortcut(.cancelAction)
                    Button("가져오기", action: onImport)
                        .buttonStyle(OnboardingRisoButtonStyle(prominent: true))
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button("확인", action: onCancel)
                        .buttonStyle(OnboardingRisoButtonStyle(prominent: true))
                        .keyboardShortcut(.defaultAction)
                }
            }
            .padding(.top, 6)
        }
        .font(AppFont.font(size: 14))
        .lineSpacing(AppFont.lineSpacing)
        .padding(.horizontal, 24).padding(.top, 22).padding(.bottom, 20)
        .frame(width: 420, alignment: .leading)
        .haneulWindowAppearance()
    }

    @ViewBuilder
    private func words(_ title: String, _ list: [String]) -> some View {
        if !list.isEmpty {
            // 목록 안에는 바깥의 글꼴이 이어지지 않는다.
            Section {
                ForEach(list, id: \.self) { Text($0).font(AppFont.font(size: 14)) }
            } header: {
                Text("\(title) \(list.count)개").font(AppFont.font(size: 13))
            }
        }
    }
}
