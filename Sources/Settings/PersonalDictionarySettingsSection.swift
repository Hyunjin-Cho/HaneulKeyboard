import AppKit
import SwiftUI
import Combine
import UniformTypeIdentifiers

/// 2026-09-21 (#53): 설정의 "개인 사전" — 변환 추가·변환 금지·최근 되돌린 변환.
///
/// 2026-09-21 (#60): 절 3개를 세로로 쌓던 것을 **절 1개 + 세그먼트 3칸**으로 바꿨다.
/// 세로로 쌓으면 `캡션+입력+목록120` × 2 + `캡션+목록150+버튼` ≈ 700pt라 탭 안에서 또 스크롤이
/// 생겼다. 한 번에 목록 하나만 보이므로 높이를 **220**으로 키울 수 있고(한 화면에 7~8행),
/// 세 목록의 높이가 모두 같아 세그먼트를 눌러도 화면이 위아래로 흔들리지 않는다.
/// 저장 로직·헬퍼(`load`/`addForce`/`addBlock`/`blockRecent`/…)는 **그대로**이고 화면만 바뀌었다.
///
/// 저장 규약(정본은 `IMESources/PersonalDictionary.swift` — 이 파일은 메인 앱 타겟에도
/// 컴파일돼 키 이름·정규화 규칙을 공유한다):
///   - force/block: 설정 앱이 쓰고 IME가 글자·경계 키마다 읽는다(`haneul.autoEnglishEnabled`
///     패턴). 저장 즉시 IME의 다음 키부터 반영 — 재시작 불필요.
///     2026-11-07 (#174) 오너 결정: force는 사용자가 적은 대소문자 그대로 저장하고 표시한다(QuickTime).
///   - recentReverts: **IME가 쓴다.** 설정 앱은 읽기와 삭제만 — "금지" 버튼의 항목 제거와
///     "최근 기록 지우기". "금지" 버튼이 두 프로세스가 같은 키를 쓰는 유일한 경우인데,
///     그 순간 IME가 새 기록을 얹으면 한쪽이 덮인다. 잃는 것은 설정값이 아니라 참고 기록
///     한 줄이라 허용한다(정합성 장치를 두면 IME 입력 경로가 무거워진다).
///
/// 2026-12-30 (#291): 변환 추가·변환 금지 목록을 txt 파일로 내보내고 가져온다. 파일 형식과 합치는 규칙은 `PersonalDictionaryFile.swift`,
/// 여기는 파일을 고르고 저장하는 일만 한다.
struct PersonalDictionarySettingsSection: View {
    var isSelected: Bool = true
    /// 세그먼트 3칸 — 한 번에 하나만 보인다. (2026-09-21, #60)
    enum ListKind: Hashable, CaseIterable {
        case force, block, recent
    }

    private static let imeDefaults = IMEDefaults.shared

    @State private var listKind: ListKind = .force
    @State private var force: [String] = []
    @State private var block: [String] = []
    @State private var recent: [RecentReverts.Entry] = []
    @State private var forceInput = ""
    @State private var blockInput = ""
    @State private var forceError: String?
    @State private var blockError: String?
    private struct Suggestion: Identifiable {
        let id = UUID()
        let entry: RecentReverts.Entry
    }
    @State private var suggestion: Suggestion?
    private struct PendingImport: Identifiable {
        let id = UUID()
        let contents: PersonalDictionaryFile.Contents
        let preview: PersonalDictionaryFile.Merge
    }
    @State private var pendingImport: PendingImport?
    @State private var fileError: String?

    var body: some View {
        Group {
            HaneulSettingsSection {
                Picker("개인 사전 목록", selection: $listKind) {
                    Text("변환 추가").tag(ListKind.force)
                    Text("변환 금지").tag(ListKind.block)
                    Text("되돌린 단어").tag(ListKind.recent)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityLabel("개인 사전 목록 선택")

                caption
                switch listKind {
                case .force: forceRows
                case .block: blockRows
                case .recent: recentRows
                }

                fileRow
            }
        }
        .onAppear(perform: load)
        .onChange(of: isSelected) { _, selected in
            if selected { load() }
        }
        // 되돌리기는 다른 앱에서 일어난다 — 설정 창으로 돌아온 순간 다시 읽어 최신을 보여준다.
        // (UserDefaults.didChangeNotification은 다른 프로세스의 변경에는 오지 않는다.)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            load()
        }
        // 2026-09-21 (#60): 탭을 옮겨 다니는 동안에도 최신 기록을 보여준다 — 창이 이미 활성인
        // 상태에서 탭만 바꾸면 didBecomeActive가 오지 않는다.
        .onChange(of: listKind) { _, _ in load() }
        .sheet(item: $suggestion) { draft in
            WordSuggestionSettingsSection(typed: draft.entry.hangul, expected: draft.entry.english, kind: .block)
        }
    }

    // MARK: - 세그먼트별 본문

    private static func captionText(_ kind: ListKind) -> String {
        switch kind {
        case .force: return "자동으로 안 바꾸는 영어 단어·제품명을 적어 두세요.\n한글 단어와 겹쳐도 영어로 바꿔요.\n변환 금지에도 있으면 금지가 먼저예요."
        case .block: return "자꾸 잘못 바꾸는 단어를 적어 두면 자동으로 바꾸지 않아요.\n영어(apple)로도, 화면에 보인 글자(메ㅔㅣㄷ)로도 적을 수 있어요."
        // 2026-12-30 (#287, 리뷰 11): 조사가 붙은 말(github에)은 그 꼴만 막는다(`RecentReverts.Entry.blockEntry`). 조사가 달라지면 또 바뀌는데 설명에 없었다.
        case .recent: return "자동으로 영어로 바꿨다가 직접 되돌린 단어예요. 이 Mac에만 최근 \(RecentReverts.maxCount)개까지 남아요.\n‘변환 금지 추가’를 누르면 다음부터 자동으로 바꾸지 않아요.\ngithub에처럼 조사까지 붙은 말은 그 글자 그대로일 때만 막아요."
        }
    }

    /// 세 설명을 겹쳐 두고 고른 것만 보인다 — 어느 칸이든 가장 큰 설명의 높이를 갖는다.
    /// 2026-12-31 (#345): 줄 수(`captionLines`)만 맞췄을 때는 글자에 따라 줄 높이가 달라 목록을 바꿀 때 아래가 조금씩 들썩였다(가상 Mac 실측).
    private var caption: some View {
        ZStack(alignment: .topLeading) {
            ForEach(ListKind.allCases, id: \.self) { kind in
                Text(Self.captionText(kind))
                    .settingsCaption()
                    .lineLimit(Self.captionLines, reservesSpace: true)
                    .opacity(kind == listKind ? 1 : 0)
                    .accessibilityHidden(kind != listKind)
            }
        }
    }

    @ViewBuilder
    private var forceRows: some View {
        addRow(
            text: $forceInput, prompt: "영어 단어·제품명 (예: apple, QuickTime)", error: forceError,
            fieldLabel: "변환 추가할 영어 단어",
            addLabel: "변환 추가 목록에 단어 추가", action: addForce)
        wordList(force, emptyText: "추가한 단어가 없어요.", remove: removeForce)
    }

    @ViewBuilder
    private var blockRows: some View {
        addRow(
            text: $blockInput, prompt: "영어 또는 화면에 보인 글자 (예: apple, 메ㅔㅣㄷ)", error: blockError,
            fieldLabel: "변환 금지할 단어",
            addLabel: "변환 금지 목록에 단어 추가", action: addBlock)
        wordList(block, emptyText: "금지한 단어가 없어요.", remove: removeBlock)
    }

    @ViewBuilder
    private var recentRows: some View {
        List {
            if recent.isEmpty {
                // 2026-11-08 (#209): 목록 행은 List에 준 글꼴을 따르지 않아 글자마다 준다.
                Text("되돌린 단어가 없어요.").settingsCaption()
            } else {
                ForEach(recent, id: \.self) { entry in
                    HStack {
                        Text(entry.hangul).font(SettingsTypography.body)
                        Image(systemName: "arrow.right")
                            .foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                        Text(entry.english).font(SettingsTypography.body)
                        Spacer()
                        Button(maru: "변환 금지 추가") { blockRecent(entry) }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .accessibilityLabel("\(entry.english) 변환 금지")
                        Button(maru: "제안…") { suggestRecent(entry) }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .accessibilityLabel("\(entry.english) 변환 금지 제안하기")
                    }
                    // 2026-11-13 (#227, 리뷰 app-ui-F-9): 줄을 한 요소로 합치면(.combine) VoiceOver가 두 버튼을 따로 누를 수 있는지 불확실했다.
                    // 줄은 묶음(.contain)으로 두고 이름만 붙인다 — 글자와 두 버튼(각자의 접근성 이름)이 따로 읽히고 따로 눌린다.
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("되돌린 단어 \(entry.hangul), \(entry.english)")
                }
            }
        }
        .listStyle(.bordered(alternatesRowBackgrounds: true))
        .font(SettingsTypography.body)
        .frame(height: Self.listHeight)

        // 2026-12-31 (#345): 이 줄은 다른 두 칸의 입력 줄과 높이가 같아야 한다(작은 단추라 6pt쯤 낮았다). 보이지 않는 입력 줄을 깔아 맞춘다.
        ZStack {
            addRow(text: .constant(""), prompt: "", error: nil, fieldLabel: "", addLabel: "", action: {})
                .hidden()
                .disabled(true)
                .accessibilityHidden(true)
            HStack {
                Spacer()
                Button(maru: "최근 기록 지우기", role: .destructive, action: clearRecent)
                    .controlSize(.small)
                    .disabled(recent.isEmpty)
            }
        }
    }

    // MARK: - 조각

    /// 세 목록의 높이는 **같아야 한다** — 세그먼트를 눌러도 아래 경계가 움직이지 않게. (#60)
    private static let listHeight: CGFloat = 220
    /// 2026-09-21 (#60): 캡션 줄 수도 고정한다. 목록 높이만 맞춰 놔도 캡션이 1줄·2줄로 갈리면
    /// 절 전체가 10pt씩 들썩인다(실측). 세 문구 모두 640pt 폭에서 2줄 안에 들어간다.
    /// 2026-11-08 (#209): 설명을 문장마다 줄로 나눠(최대 세 문장) 2줄이면 마지막 문장이 잘렸다.
    private static let captionLines = 3

    private func addRow(
        text: Binding<String>, prompt: String, error: String?, fieldLabel: String,
        addLabel: String, action: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                // 2026-09-21 (#60): `Form` 안에서 `TextField("...", text:)`의 첫 인자는
                // **왼쪽 라벨**로 붙어 입력칸을 반으로 줄인다. 시안 와이어프레임대로 안내 문구를
                // 칸 안 placeholder로 내리고, 이름은 접근성 라벨로 남긴다.
                TextField("", text: text, prompt: Text(prompt))
                    .font(SettingsTypography.body)
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    .onSubmit(action)
                    .accessibilityLabel(fieldLabel)
                Button(maru: "추가", action: action)
                    .disabled(text.wrappedValue.trimmingCharacters(in: .whitespaces).isEmpty)
                    .accessibilityLabel(addLabel)
            }
            if let error {
                Text(error)
                    .settingsError()
            }
        }
    }

    private func wordList(
        _ words: [String], emptyText: String, remove: @escaping (String) -> Void
    ) -> some View {
        // 2026-09-21 (#60): 빈 상태도 테두리 안 — 비었다고 높이가 줄면 세그먼트 전환에서 덜컥거린다.
        // 빈 상태 색은 `.tertiary` → `.secondary`(다크 모드 + 교대 행 배경에서 대비가 안 남았다).
        List {
            if words.isEmpty {
                Text(emptyText).settingsCaption()
            } else {
                ForEach(words, id: \.self) { word in
                    HStack {
                        Text(word).font(SettingsTypography.body)
                        Spacer()
                        Button {
                            remove(word)
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("\(word) 삭제")
                    }
                }
            }
        }
        .listStyle(.bordered(alternatesRowBackgrounds: true))
        .font(SettingsTypography.body)
        .frame(height: Self.listHeight)
    }

    /// 2026-12-30 (#291): 세 칸에 똑같이 보인다. 한 칸에서만 빼면 목록을 바꿀 때 아래 구획이 한 줄만큼 들썩인다(#60).
    /// 파일에 되돌린 단어는 들어가지 않아 무엇을 옮기는지 글로 적었다.
    private var fileRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("변환 추가와 변환 금지 목록을 파일로 옮겨요.")
                    .font(SettingsTypography.body)
                    .foregroundStyle(.secondary)
                Spacer()
                Button(maru: "내보내기...", action: exportFile)
                    .disabled(force.isEmpty && block.isEmpty)
                    .accessibilityLabel("개인 사전 내보내기")
                Button(maru: "가져오기...", action: chooseImportFile)
                    .accessibilityLabel("개인 사전 가져오기")
            }
            if let fileError {
                Text(fileError)
                    .font(SettingsTypography.body)
                    .foregroundStyle(FeedbackStatus.warning.adaptiveColor)
            }
        }
        // 제안 시트(위 `Group`)와 다른 뷰에 붙여 두 시트가 한 뷰에서 겹치지 않게 한다.
        .sheet(item: $pendingImport) { pending in
            PersonalDictionaryImportSheet(preview: pending.preview, onCancel: { pendingImport = nil }) {
                pendingImport = nil
                importWords(pending.contents)
            }
        }
    }

    // MARK: - 읽기

    private func load() {
        guard let defaults = Self.imeDefaults else { return }
        force = PersonalDictionary.storedForceEntries(in: defaults)
        block = PersonalDictionary.load(from: defaults).block.sorted()
        recent = RecentReverts.load(from: defaults).entries
    }

    // MARK: - 변환 추가

    private func addForce() {
        guard let updated = PersonalDictionary.addingForceEntry(forceInput, to: force) else {
            forceError = "영어 단어 하나만 띄어쓰기 없이 적어 주세요.\n숫자도 괜찮고, '는 한 번만 넣을 수 있어요.\n예: a7r, don't"
            return
        }
        forceError = nil
        forceInput = ""
        guard updated != force else { return }
        force = updated
        Self.imeDefaults?.set(force, forKey: PersonalDictionary.Keys.force)
    }

    private func removeForce(_ word: String) {
        force = PersonalDictionary.removingForceEntry(word, from: force)
        Self.imeDefaults?.set(force, forKey: PersonalDictionary.Keys.force)
    }

    // MARK: - 변환 금지

    private func addBlock() {
        guard let word = PersonalDictionary.normalizedBlockEntry(blockInput) else {
            blockError = "영어(apple)나 화면에 보인 글자(메ㅔㅣㄷ) 중 하나만 적어 주세요.\n섞거나 띄어 쓰면 안 돼요."
            return
        }
        blockError = nil
        blockInput = ""
        insertBlock(word)
    }

    private func insertBlock(_ word: String) {
        guard !block.contains(word) else { return }
        block = (block + [word]).sorted()
        Self.imeDefaults?.set(block, forKey: PersonalDictionary.Keys.block)
    }

    private func removeBlock(_ word: String) {
        block.removeAll { $0 == word }
        Self.imeDefaults?.set(block, forKey: PersonalDictionary.Keys.block)
    }

    // MARK: - 파일로 내보내기·가져오기 (#291)

    private func exportFile() {
        fileError = nil
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = PersonalDictionaryFile.defaultFileName
        guard panel.runModal() == .OK, let url = panel.url else { return }
        load()
        do {
            try PersonalDictionaryFile.text(force: force, block: block).write(to: url, atomically: true, encoding: .utf8)
        } catch {
            fileError = "파일을 저장하지 못했어요. 다른 폴더를 골라 주세요."
        }
    }

    private func chooseImportFile() {
        fileError = nil
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.plainText]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        switch PersonalDictionaryFile.read(url) {
        case .success(let contents):
            load()
            let preview = PersonalDictionaryFile.merge(contents, force: force, block: block)
            guard preview.fitsInFile else {
                fileError = PersonalDictionaryFile.ReadError.tooMany.message
                return
            }
            pendingImport = PendingImport(contents: contents, preview: preview)
        case .failure(let error):
            fileError = error.message
        }
    }

    /// 확인을 누른 순간에 저장된 목록을 다시 읽어 합친다. 창이 떠 있는 동안 목록이 바뀌었어도 그 단어를 잃지 않는다.
    private func importWords(_ contents: PersonalDictionaryFile.Contents) {
        load()
        let merged = PersonalDictionaryFile.merge(contents, force: force, block: block)
        if merged.force != force {
            force = merged.force
            Self.imeDefaults?.set(force, forKey: PersonalDictionary.Keys.force)
        }
        if merged.block != block {
            block = merged.block
            Self.imeDefaults?.set(block, forKey: PersonalDictionary.Keys.block)
        }
    }

    // MARK: - 최근 되돌린 변환

    /// "금지": 선택한 기록의 금지 키를 추가하고 해당 기록을 목록에서 뺀다 — 설정 앱이 recentReverts 키를
    /// 쓰는 유일한 자리(파일 상단 주석의 경쟁 허용 근거 참조).
    private func blockRecent(_ entry: RecentReverts.Entry) {
        guard let word = entry.blockEntry else { return }
        insertBlock(word)
        guard let defaults = Self.imeDefaults else { return }
        let updated = RecentReverts.load(from: defaults).removing(blockedBy: word)
        updated.save(to: defaults)
        recent = updated.entries
    }

    /// 2026-10-10 (#55): 항목을 제안 시트에 채운다. 이메일/GitHub는 시트에서 고른다.
    /// 되돌린 항목은 변환 금지 제안으로 시작하며 사용자가 종류를 바꿀 수 있다.
    private func suggestRecent(_ entry: RecentReverts.Entry) {
        suggestion = Suggestion(entry: entry)
    }

    private func clearRecent() {
        Self.imeDefaults?.removeObject(forKey: RecentReverts.key)
        recent = []
    }
}
