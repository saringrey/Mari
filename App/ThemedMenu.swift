import SwiftUI
import AppKit

/// One row of a Mari menu. Menus are drawn by the app, in the theme, instead of by AppKit.
struct MenuEntry: Identifiable {
    enum Kind { case action, separator, header }

    let id = UUID()
    var kind: Kind = .action
    var title = ""
    var icon: String?
    var detail: String?
    var isChecked = false
    var isDisabled = false
    var isDestructive = false
    var action: @MainActor () -> Void = {}

    static func item(_ title: String, icon: String? = nil, detail: String? = nil, checked: Bool = false,
                     disabled: Bool = false, destructive: Bool = false,
                     action: @escaping @MainActor () -> Void) -> MenuEntry {
        MenuEntry(title: title, icon: icon, detail: detail, isChecked: checked, isDisabled: disabled,
                  isDestructive: destructive, action: action)
    }

    static var separator: MenuEntry { MenuEntry(kind: .separator) }
    static func header(_ title: String) -> MenuEntry { MenuEntry(kind: .header, title: title) }
}

/// Holds the menu a window is showing. One per window or sheet, installed by `menuHost()`.
@MainActor
@Observable
final class MenuPresenter {
    struct Presentation: Identifiable {
        let id = UUID()
        var entries: [MenuEntry]
        /// The control or click point the menu belongs to, in window coordinates.
        var anchor: CGRect
        var minWidth: CGFloat
    }

    var current: Presentation?

    func show(_ entries: [MenuEntry], anchor: CGRect, minWidth: CGFloat = 190) {
        guard !entries.isEmpty else { return }
        current = Presentation(entries: entries, anchor: anchor, minWidth: minWidth)
    }

    func dismiss() { current = nil }
}

private struct MenuCard: View {
    let presentation: MenuPresenter.Presentation
    let maxHeight: CGFloat
    let dismiss: () -> Void

    private var hasLeadingColumn: Bool {
        presentation.entries.contains { $0.isChecked || $0.icon != nil }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 1) {
                ForEach(presentation.entries) { entry in
                    switch entry.kind {
                    case .separator:
                        Rectangle().fill(Theme.hairline).frame(height: 1)
                            .padding(.vertical, 4).padding(.horizontal, 6)
                    case .header:
                        Text(entry.title)
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(Theme.textTertiary)
                            .padding(.horizontal, 9).padding(.top, 6).padding(.bottom, 2)
                    case .action:
                        MenuRow(entry: entry, hasLeadingColumn: hasLeadingColumn, dismiss: dismiss)
                    }
                }
            }
            .padding(5)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(minWidth: presentation.minWidth, maxWidth: 340)
        .frame(maxHeight: maxHeight)
        .fixedSize(horizontal: true, vertical: true)
        .background(Theme.panelRaised, in: Theme.controlShape)
        .overlay(Theme.controlShape.strokeBorder(Theme.glassBorder, lineWidth: 1))
        .shadow(color: .black.opacity(0.42), radius: 16, y: 7)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Menu")
    }
}

private struct MenuRow: View {
    let entry: MenuEntry
    let hasLeadingColumn: Bool
    let dismiss: () -> Void
    @State private var hovering = false

    var body: some View {
        Button {
            dismiss()
            entry.action()
        } label: {
            HStack(spacing: 8) {
                if hasLeadingColumn {
                    Image(systemName: entry.isChecked ? "checkmark" : (entry.icon ?? "circle"))
                        .font(.system(size: 10.5, weight: entry.isChecked ? .bold : .regular))
                        .opacity(entry.isChecked || entry.icon != nil ? 1 : 0)
                        .frame(width: 14)
                        .accessibilityHidden(true)
                }
                Text(entry.title).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 14)
                if let detail = entry.detail {
                    Text(detail).font(Theme.caption).foregroundStyle(Theme.textTertiary).lineLimit(1)
                }
            }
            .font(.system(size: 12.5))
            .foregroundStyle(foreground)
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(hovering && !entry.isDisabled ? Theme.selectedFill : .clear, in: Theme.rowShape)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(entry.isDisabled)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(entry.isChecked ? .isSelected : [])
    }

    private var foreground: Color {
        if entry.isDisabled { return Theme.textTertiary.opacity(0.7) }
        if entry.isDestructive { return Theme.danger }
        return Theme.text
    }
}

/// Draws the window's open menu above everything else and closes it on an outside click or Escape.
struct MenuHost: ViewModifier {
    @State private var presenter = MenuPresenter()
    @State private var cardSize = CGSize(width: 200, height: 120)

    func body(content: Content) -> some View {
        content
            .environment(presenter)
            .overlay {
                GeometryReader { proxy in
                    if let presentation = presenter.current {
                        let origin = proxy.frame(in: .global).origin
                        let anchor = presentation.anchor.offsetBy(dx: -origin.x, dy: -origin.y)
                        let fitsBelow = anchor.maxY + 4 + cardSize.height <= proxy.size.height - 8
                        let y = fitsBelow ? anchor.maxY + 4 : max(8, anchor.minY - 4 - cardSize.height)
                        let x = min(max(8, anchor.minX), max(8, proxy.size.width - cardSize.width - 8))
                        ZStack(alignment: .topLeading) {
                            Color.black.opacity(0.001)
                                .contentShape(Rectangle())
                                .onTapGesture { presenter.dismiss() }
                                .overlay { RightClickCatcher { _ in presenter.dismiss() } }
                                .accessibilityHidden(true)
                            MenuCard(presentation: presentation, maxHeight: max(120, proxy.size.height - 16)) {
                                presenter.dismiss()
                            }
                            .onGeometryChange(for: CGSize.self) { $0.size } action: { cardSize = $0 }
                            .offset(x: x, y: y)
                            .id(presentation.id)
                            .transition(.opacity)
                            Button("Close menu") { presenter.dismiss() }
                                .keyboardShortcut(.cancelAction)
                                .opacity(0)
                                .accessibilityHidden(true)
                        }
                    }
                }
                .animation(.easeOut(duration: 0.09), value: presenter.current?.id)
            }
    }
}

/// An invisible AppKit view that hears right-clicks (and Control-clicks) and nothing else,
/// so the SwiftUI control underneath keeps its ordinary clicks, hovers and drags.
struct RightClickCatcher: NSViewRepresentable {
    /// Receives the click point in window coordinates with a top-left origin.
    let onClick: @MainActor (CGPoint) -> Void

    func makeNSView(context: Context) -> CatcherView {
        let view = CatcherView()
        view.onClick = onClick
        return view
    }

    func updateNSView(_ nsView: CatcherView, context: Context) {
        nsView.onClick = onClick
    }

    final class CatcherView: NSView {
        var onClick: (@MainActor (CGPoint) -> Void)?

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let event = NSApp.currentEvent else { return nil }
            let isSecondary = event.type == .rightMouseDown
                || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
            return isSecondary ? super.hitTest(point) : nil
        }

        override func rightMouseDown(with event: NSEvent) { report(event) }

        override func mouseDown(with event: NSEvent) {
            if event.modifierFlags.contains(.control) { report(event) } else { super.mouseDown(with: event) }
        }

        private func report(_ event: NSEvent) {
            guard let window, let content = window.contentView else { return }
            let location = event.locationInWindow
            onClick?(CGPoint(x: location.x, y: content.bounds.height - location.y))
        }
    }
}

private struct ThemedContextMenu: ViewModifier {
    @Environment(MenuPresenter.self) private var presenter: MenuPresenter?
    let entries: () -> [MenuEntry]

    func body(content: Content) -> some View {
        content.overlay {
            RightClickCatcher { point in
                presenter?.show(entries(), anchor: CGRect(origin: point, size: .zero))
            }
        }
    }
}

extension View {
    /// Attach once per window or sheet that shows Mari menus.
    func menuHost() -> some View { modifier(MenuHost()) }

    /// A right-click menu drawn in the app's theme.
    func themedContextMenu(_ entries: @escaping () -> [MenuEntry]) -> some View {
        modifier(ThemedContextMenu(entries: entries))
    }
}

/// A button that opens a themed menu beneath itself.
struct MenuButton<Label: View>: View {
    var minWidth: CGFloat = 190
    let entries: () -> [MenuEntry]
    @ViewBuilder var label: () -> Label
    @Environment(MenuPresenter.self) private var presenter: MenuPresenter?
    @State private var frame = CGRect.zero

    var body: some View {
        Button {
            presenter?.show(entries(), anchor: frame, minWidth: minWidth)
        } label: {
            label().contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
    }
}
