import AppKit
import SwiftUI

/// Keep sheet controls inside the visible screen without imposing a taller minimum.
@MainActor
private struct FigmanSheetFrame: ViewModifier {
    let width: CGFloat
    let preferredHeight: CGFloat
    @State private var visibleScreenHeight: CGFloat?

    private func currentScreenHeight() -> CGFloat? {
        (NSApp?.keyWindow?.screen ?? NSScreen.main)?.visibleFrame.height
    }

    private var height: CGFloat {
        guard let available = visibleScreenHeight ?? currentScreenHeight() else { return preferredHeight }
        return min(preferredHeight, max(1, available - 80))
    }

    func body(content: Content) -> some View {
        content
            .frame(width: width, height: height)
            .onAppear { visibleScreenHeight = currentScreenHeight() }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeScreenNotification)) { _ in
                visibleScreenHeight = currentScreenHeight()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
                visibleScreenHeight = currentScreenHeight()
            }
    }
}

extension View {
    @MainActor
    func figmanSheetFrame(width: CGFloat, preferredHeight: CGFloat) -> some View {
        modifier(FigmanSheetFrame(width: width, preferredHeight: preferredHeight))
    }
}
