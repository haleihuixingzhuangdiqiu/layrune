import SwiftUI
import FigmaWorkbenchCore

struct SectionInfoEditRequest: Identifiable, Sendable {
    let id = UUID()
    let moduleID: String
    let projectID: String
    let sourceTitle: String
    let localTitle: String
    let materialSummary: String

    static func validated(title: String, summary: String) throws -> (title: String, summary: String) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let summary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard title.unicodeScalars.count <= 160,
              !title.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) }) else {
            throw SectionInfoEditingError.invalidTitle
        }
        guard summary.unicodeScalars.count <= 4000,
              !summary.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) && $0 != "\n" && $0 != "\r" && $0 != "\t" }) else {
            throw SectionInfoEditingError.invalidSummary
        }
        return (title, summary)
    }
}

enum SectionInfoEditingError: LocalizedError {
    case projectChanged, unavailable, conflict, invalidTitle, invalidSummary
    var errorDescription: String? {
        switch self {
        case .projectChanged: return L10n.tr("项目已切换，请在目标项目重新打开编辑。", "The project changed. Reopen the editor in the intended project.")
        case .unavailable: return L10n.tr("此分区已不在当前资料中，请重新选择。", "This section is no longer available. Select it again.")
        case .conflict: return L10n.tr("标题或简介已有新修改，请重新打开编辑，避免覆盖。当前草稿仍保留。", "The title or summary changed since opening. Reopen to avoid overwriting it. Your draft is retained.")
        case .invalidTitle: return L10n.tr("标题须为单行，最多 160 字符；留空沿用 Figma 原名。", "Use a single-line title of up to 160 characters, or leave it empty for the Figma name.")
        case .invalidSummary: return L10n.tr("简介最多 4,000 字符，请移除不支持的控制字符。", "The summary supports up to 4,000 characters. Remove unsupported control characters.")
        }
    }
}

struct SectionInfoEditor: View {
    let request: SectionInfoEditRequest
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var summary: String
    @State private var saving = false
    @State private var saveError: String?
    @State private var confirmingDiscard = false
    private var isDirty: Bool { title != request.localTitle || summary != request.materialSummary }
    @FocusState private var titleFocused: Bool

    init(request: SectionInfoEditRequest) {
        self.request = request
        _title = State(initialValue: request.localTitle)
        _summary = State(initialValue: request.materialSummary)
    }
    private var validationError: String? {
        do { _ = try SectionInfoEditRequest.validated(title: title, summary: summary); return nil }
        catch { return error.localizedDescription }
    }
    private var projectChanged: Bool { model.selectedProjectID != request.projectID }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Label(L10n.tr("编辑分区资料", "Edit section details"), systemImage: "square.and.pencil")
                .font(.title2.weight(.semibold))
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(L10n.tr("Figma 原名", "Figma name")).font(.callout).foregroundStyle(.secondary)
                        Text(request.sourceTitle).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                    VStack(alignment: .leading, spacing: 7) {
                        HStack {
                            Text(L10n.tr("本地标题", "Local title")).font(.headline)
                            Spacer()
                            Button(L10n.tr("沿用 Figma 原名", "Use Figma name")) { title = "" }.disabled(saving)
                        }
                        TextField(request.sourceTitle, text: $title).textFieldStyle(.roundedBorder).focused($titleFocused)
                            .accessibilityLabel(L10n.tr("本地标题", "Local title"))
                        Text(L10n.tr("留空使用原名 · 最多 160 字符", "Empty uses the original name · Up to 160 characters"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    VStack(alignment: .leading, spacing: 7) {
                        HStack {
                            Text(L10n.tr("简介", "Summary")).font(.headline)
                            Spacer()
                            Text("\(summary.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.count) / 4,000")
                                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                        }
                        TextEditor(text: $summary).font(.body).frame(minHeight: 160, maxHeight: 260)
                            .padding(6).overlay(RoundedRectangle(cornerRadius: 7).stroke(Color(nsColor: .separatorColor)))
                            .accessibilityLabel(L10n.tr("分区简介", "Section summary"))
                    }
                    Text(L10n.tr("用于本地查找与 AI 交接，Figma 原稿保持不变。", "Used for local search and AI handoff; the Figma source stays unchanged."))
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }.disabled(saving || projectChanged)
            }
            if let error = projectChanged ? SectionInfoEditingError.projectChanged.localizedDescription : (validationError ?? saveError) {
                Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red)
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack {
                Button(L10n.tr("取消", "Cancel")) { if isDirty { confirmingDiscard = true } else { dismiss() } }.keyboardShortcut(.cancelAction).disabled(saving)
                Spacer()
                if saving { ProgressView().controlSize(.small) }
                Button(saving ? L10n.tr("保存中…", "Saving…") : L10n.tr("保存", "Save")) {
                    guard !saving else { return }
                    saving = true; saveError = nil
                    Task { @MainActor in
                        defer { saving = false }
                        if await model.saveSectionInfo(request, title: title, summary: summary) { dismiss() }
                        else { saveError = model.errorMessage ?? L10n.tr("暂时无法保存，请稍后重试。", "Could not save. Try again shortly.") }
                    }
                }.buttonStyle(FigmanPrimaryButtonStyle()).keyboardShortcut("s", modifiers: .command)
                    .disabled(saving || projectChanged || validationError != nil)
            }
        }.padding(24).figmanSheetFrame(width: 620, preferredHeight: 570)
            .interactiveDismissDisabled(saving || isDirty)
            .confirmationDialog(L10n.tr("丢弃未保存的修改？", "Discard unsaved changes?"), isPresented: $confirmingDiscard) {
                Button(L10n.tr("继续编辑", "Keep editing"), role: .cancel) {}
                Button(L10n.tr("丢弃修改", "Discard changes"), role: .destructive) { dismiss() }
            }
            .onAppear { titleFocused = true }
    }
}
