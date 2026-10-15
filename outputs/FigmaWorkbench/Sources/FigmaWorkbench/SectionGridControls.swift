import SwiftUI
import FigmaWorkbenchCore

/// Local display settings only. The caller owns persistence and the measured layout.
struct SectionGridControls: View {
    @Binding var preferences: AppPreferences
    let layout: SectionGridLayout
    var onCommit: () -> Void

    @State private var isPresented = false
    @State private var hasUncommittedSize = false

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            Label(L10n.tr("布局", "Layout"), systemImage: "square.grid.2x2")
        }
        .buttonStyle(.bordered)
        .fixedSize()
        .help(L10n.tr("调整每行列数与卡片大小", "Adjust columns and card size"))
        .accessibilityValue(layoutSummary)
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            controls
                .onDisappear { commitPendingSize() }
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(L10n.tr("卡片布局", "Card layout"))
                .font(.headline)

            Picker(L10n.tr("每行列数", "Columns"), selection: columnBinding) {
                Text(L10n.tr("自动", "Automatic")).tag(0)
                ForEach(1...6, id: \.self) { count in
                    Text(L10n.tr("\(count) 列", "\(count) columns")).tag(count)
                }
            }
            .pickerStyle(.menu)

            if layout.isAutomatic {
                VStack(alignment: .leading, spacing: 8) {
                    Text(L10n.tr("卡片大小", "Card size"))
                        .font(.subheadline.weight(.medium))
                    Slider(value: cardWidthBinding,
                           in: SectionGridLayout.minimumCardWidth...SectionGridLayout.maximumPreferredCardWidth,
                           step: 20) { editing in
                        if !editing { commitPendingSize() }
                    }
                    .accessibilityLabel(L10n.tr("自动布局的卡片大小", "Card size in automatic layout"))
                    .accessibilityValue(L10n.tr("\(Int(layout.preferredCardWidth)) 点", "\(Int(layout.preferredCardWidth)) points"))
                    HStack {
                        Text(L10n.tr("小", "Small"))
                        Spacer()
                        Text(L10n.tr("大", "Large"))
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(layoutSummary)
                    .font(.subheadline.weight(.medium))
                    .monospacedDigit()
                Text(layout.isColumnCountReduced
                     ? L10n.tr("窗口较窄，已减少列数以保证内容可读。", "Fewer columns fit this window while keeping cards readable.")
                     : layout.isAutomatic
                     ? L10n.tr("卡片会填满可用宽度，随窗口自动排列。", "Cards fill the available width and adapt to the window.")
                     : L10n.tr("卡片宽度随窗口适配，窗口变窄时会减少列数。", "Card widths adapt to the window; narrow windows show fewer columns."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()
            Button(L10n.tr("恢复默认布局", "Restore default layout")) {
                preferences.sectionGridColumns = 0
                preferences.sectionCardWidth = SectionGridLayout.defaultCardWidth
                hasUncommittedSize = false
                onCommit()
            }
            .disabled(preferences.sectionGridColumns == 0 && preferences.sectionCardWidth == SectionGridLayout.defaultCardWidth)
        }
        .padding(18)
        .frame(width: 300, alignment: .leading)
    }

    private var layoutSummary: String {
        layout.isAutomatic
        ? L10n.tr("自动 · 当前 \(layout.effectiveColumns) 列", "Automatic · currently \(layout.effectiveColumns) columns")
        : L10n.tr("目标 \(layout.preferredColumns) 列 · 当前 \(layout.effectiveColumns) 列", "Target \(layout.preferredColumns) · currently \(layout.effectiveColumns) columns")
    }

    private var columnBinding: Binding<Int> {
        Binding(
            get: { SectionGridLayout.normalizedColumns(preferences.sectionGridColumns) },
            set: { value in
                preferences.sectionGridColumns = SectionGridLayout.normalizedColumns(value)
                hasUncommittedSize = false
                onCommit()
            }
        )
    }

    private var cardWidthBinding: Binding<Double> {
        Binding(
            get: { SectionGridLayout.normalizedCardWidth(preferences.sectionCardWidth) },
            set: { value in
                preferences.sectionCardWidth = SectionGridLayout.normalizedCardWidth(value)
                hasUncommittedSize = true
            }
        )
    }

    private func commitPendingSize() {
        guard hasUncommittedSize else { return }
        hasUncommittedSize = false
        onCommit()
    }
}
