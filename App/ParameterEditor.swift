import SwiftUI
import MariCore

/// A hint waiting to be drawn: what it says and where its badge sits.
struct HintRequest: Equatable {
    var title: String
    var text: String
    var anchor: Anchor<CGRect>

    static func == (lhs: HintRequest, rhs: HintRequest) -> Bool {
        lhs.title == rhs.title && lhs.text == rhs.text
    }
}

struct HintPreferenceKey: PreferenceKey {
    static let defaultValue: [HintRequest] = []
    static func reduce(value: inout [HintRequest], nextValue: () -> [HintRequest]) {
        value.append(contentsOf: nextValue())
    }
}

/// A setting's name followed by a small "?" that explains it. The hint shows on hover,
/// on click and on keyboard activation, and is read out by VoiceOver.
///
/// The bubble itself is drawn by `hintHost()` at the top of the window, so it is never
/// clipped by a scroll view and never takes focus or pointer events from the badge. It is
/// anchored to the label and badge together so it opens beside them, not over the name.
struct HintLabel<Label: View>: View {
    let title: String
    let text: String
    @ViewBuilder var label: Label

    @State private var isHovered = false
    @State private var isPinned = false
    @State private var pending: Task<Void, Never>?

    private var isShown: Bool { isHovered || isPinned }

    var body: some View {
        HStack(spacing: 6) {
            label
            badge
        }
        .anchorPreference(key: HintPreferenceKey.self, value: .bounds) { anchor in
            isShown ? [HintRequest(title: title, text: text, anchor: anchor)] : []
        }
    }

    private var badge: some View {
        Button {
            isPinned.toggle()
        } label: {
            Image(systemName: "questionmark")
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(isShown ? Theme.onAccent : Theme.textSecondary)
                .frame(width: 15, height: 15)
                .background(Circle().fill(isShown ? Theme.text : Theme.glassFill))
                .overlay(Circle().strokeBorder(Theme.glassBorder, lineWidth: 1))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            pending?.cancel()
            if inside {
                // A short pause so sweeping the pointer down a column of badges
                // does not flash every hint in turn.
                pending = Task {
                    try? await Task.sleep(nanoseconds: 180_000_000)
                    guard !Task.isCancelled else { return }
                    isHovered = true
                }
            } else {
                isHovered = false
                isPinned = false
            }
        }
        .accessibilityLabel("About \(title)")
        .accessibilityHint(text)
        #if DEBUG
        .onReceive(NotificationCenter.default.publisher(for: .mariDebugShowHint)) { note in
            isPinned = (note.object as? String) == title
        }
        #endif
    }
}

#if DEBUG
extension Notification.Name {
    static let mariDebugShowHint = Notification.Name("MariDebugShowHint")
    static let mariDebugSend = Notification.Name("MariDebugSend")
}
#endif

/// The hint bubble: a title and a sentence or two, beside the badge that asked for it.
private struct HintBubble: View {
    let request: HintRequest

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(request.title)
                .font(Theme.bodySmall.weight(.semibold))
                .foregroundStyle(Theme.text)
            Text(request.text)
                .font(Theme.caption)
                .foregroundStyle(Theme.text.opacity(0.78))
                .lineSpacing(2.5)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(Theme.panelInset)
        .frame(width: HintHost.bubbleWidth, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.cardRadius).fill(Theme.panelRaised))
        .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius).strokeBorder(Theme.glassBorder, lineWidth: 1))
        .shadow(color: .black.opacity(0.45), radius: 18, y: 8)
    }
}

/// Draws the active hint over everything in the window it is attached to.
struct HintHost: ViewModifier {
    static let bubbleWidth: CGFloat = 268
    @State private var bubbleHeight: CGFloat = 96

    func body(content: Content) -> some View {
        content.overlayPreferenceValue(HintPreferenceKey.self) { requests in
            GeometryReader { proxy in
                if let request = requests.last {
                    let label = proxy[request.anchor]
                    let gap: CGFloat = 12
                    // Open toward whichever side has room: right of the "?" in wide
                    // panes, left of the whole label in the right-hand inspector.
                    let fitsRight = label.maxX + gap + Self.bubbleWidth <= proxy.size.width - 8
                    let x = fitsRight ? label.maxX + gap : max(8, label.minX - gap - Self.bubbleWidth)
                    let y = min(max(8, label.midY - 22), max(8, proxy.size.height - bubbleHeight - 8))
                    HintBubble(request: request)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { bubbleHeight = $0 }
                        .offset(x: x, y: y)
                        .transition(.opacity)
                        .id(request.title)
                }
            }
            .allowsHitTesting(false)
            .animation(.easeOut(duration: 0.12), value: requests.last?.title)
        }
    }
}

extension View {
    /// Attach once per window or sheet that contains `HintLabel`s.
    func hintHost() -> some View { modifier(HintHost()) }
}

/// One setting: its name, a hint, the current value and a control to change it.
/// An unset value means "use the default" and is shown as such rather than as a number.
struct ParameterRow: View {
    let spec: ParameterSpec
    @Binding var value: Double?
    var compact = false
    /// Shown instead of the control when the current model ignores this setting.
    var unavailableNote: String?

    @State private var fieldText = ""
    @FocusState private var fieldFocused: Bool

    private var isUnavailable: Bool { unavailableNote != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 5 : 7) {
            HStack(spacing: 6) {
                HintLabel(title: spec.label, text: spec.hint) {
                    Text(spec.label)
                        .font(compact ? Theme.caption : Theme.bodySmall)
                        .foregroundStyle(isUnavailable ? Theme.textTertiary : Theme.text)
                }
                Spacer(minLength: 4)
                resetButton
                if spec.usesSlider {
                    Text(value.map(spec.format) ?? spec.unsetLabel)
                        .font(value == nil ? Theme.caption : Theme.monoSmall)
                        .foregroundStyle(value == nil ? Theme.textTertiary : Theme.accentBright)
                        .lineLimit(1)
                } else {
                    numberField
                }
            }
            if let unavailableNote {
                Text(unavailableNote)
                    .font(Theme.caption)
                    .foregroundStyle(Theme.textTertiary)
            } else if spec.usesSlider {
                Slider(
                    value: Binding(
                        get: { value ?? spec.suggested },
                        set: { value = spec.clamp(($0 / spec.step).rounded() * spec.step) }),
                    in: spec.range)
                    .controlSize(.small)
                    .tint(Theme.accentBright)
                    .opacity(value == nil ? 0.45 : 1)
                    .accessibilityLabel(spec.label)
                    .accessibilityValue(value.map(spec.format) ?? spec.unsetLabel)
            }
        }
        .onAppear { fieldText = value.map(spec.format) ?? "" }
        .onChange(of: value) { _, newValue in
            if !fieldFocused { fieldText = newValue.map(spec.format) ?? "" }
        }
    }

    private var numberField: some View {
        TextField(spec.unsetLabel, text: $fieldText)
            .textFieldStyle(.plain)
            .font(Theme.monoSmall)
            .foregroundStyle(Theme.text)
            .multilineTextAlignment(.trailing)
            .focused($fieldFocused)
            .frame(width: compact ? 96 : 130)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .fieldStyle(focused: fieldFocused)
            .disabled(isUnavailable)
            .onSubmit(commitField)
            .onChange(of: fieldFocused) { _, focused in
                if !focused { commitField() }
            }
            .accessibilityLabel(spec.label)
    }

    @ViewBuilder
    private var resetButton: some View {
        if value != nil {
            Button {
                value = nil
                fieldText = ""
            } label: {
                Image(systemName: "arrow.uturn.backward")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Use the default for \(spec.label.lowercased())")
            .accessibilityLabel("Reset \(spec.label)")
        }
    }

    /// Typed numbers are applied on Return or when focus leaves; anything unreadable clears the override.
    private func commitField() {
        let trimmed = fieldText.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "")
        if trimmed.isEmpty {
            value = nil
        } else if let number = Double(trimmed) {
            value = spec.clamp(number)
        }
        fieldText = value.map(spec.format) ?? ""
    }
}

/// The full set of reply settings. `compact` fits the 264pt inspector column.
struct ParameterEditor: View {
    @Environment(AppState.self) private var appState
    var compact = false
    /// Agent sessions take sampling from here but have their own brief, so the prompt is left out.
    var showsPrompt = true

    var body: some View {
        @Bindable var appState = appState
        let dialect = appState.chatDialect
        VStack(alignment: .leading, spacing: compact ? 12 : 16) {
            ForEach(SamplingKey.allCases, id: \.self) { key in
                ParameterRow(
                    spec: ParameterCatalog.spec(for: key),
                    value: Binding(
                        get: { appState.generation[key] },
                        set: { appState.generation[key] = $0 }),
                    compact: compact,
                    unavailableNote: dialect.supports(key) ? nil : "\(dialect.displayName) does not use this setting.")
            }

            if showsPrompt {
                textSetting(
                    label: "System prompt", hint: ParameterCatalog.systemPromptHint,
                    placeholder: GenerationParameters.defaultSystemPrompt,
                    text: $appState.generation.systemPrompt, lines: compact ? 2...5 : 3...8)
            }

            textSetting(
                label: "Stop sequences", hint: ParameterCatalog.stopHint,
                placeholder: "None",
                text: Binding(
                    get: { appState.generation.stop.joined(separator: ", ") },
                    set: { newValue in
                        appState.generation.stop = newValue
                            .split(separator: ",")
                            .map { $0.trimmingCharacters(in: .whitespaces) }
                            .filter { !$0.isEmpty }
                    }),
                lines: 1...2)

            if !appState.generation.isDefault {
                Button("Reset all to defaults") {
                    appState.generation = GenerationParameters()
                }
                .buttonStyle(.mari(.secondary, size: .small))
            }
        }
    }

    private func textSetting(label: String, hint: String, placeholder: String,
                             text: Binding<String>, lines: ClosedRange<Int>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HintLabel(title: label, text: hint) {
                Text(label)
                    .font(compact ? Theme.caption : Theme.bodySmall)
                    .foregroundStyle(Theme.text)
            }
            TextField(placeholder, text: text, axis: .vertical)
                .textFieldStyle(.plain)
                .font(compact ? Theme.caption : Theme.bodySmall)
                .foregroundStyle(Theme.text)
                .lineLimit(lines)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .fieldStyle()
                .accessibilityLabel(label)
        }
    }
}

/// Settings fixed when a local model is loaded (context length, GPU layers, keep-alive).
struct LoadOptionsEditor: View {
    @Environment(AppState.self) private var appState
    var compact = false

    var body: some View {
        let store = appState.local
        let keys = LoadKey.allCases.filter { key in
            !compact || appState.selectedLocalModel.map { key.applies(to: $0.runtime) } == true
        }
        VStack(alignment: .leading, spacing: 14) {
            if keys.isEmpty {
                Text("This runtime has no load parameters in Mari.")
                    .font(Theme.caption).foregroundStyle(Theme.textSecondary)
            }
            ForEach(keys, id: \.self) { key in
                ParameterRow(
                    spec: ParameterCatalog.spec(for: key),
                    value: Binding(
                        get: { store.loadOptions[key] },
                        set: { store.loadOptions[key] = $0 }),
                    compact: compact)
                if !compact {
                    Text(appliesTo(key))
                        .font(Theme.caption)
                        .foregroundStyle(Theme.textTertiary)
                        .padding(.top, -8)
                }
            }
        }
    }

    private func appliesTo(_ key: LoadKey) -> String {
        let names = LocalModel.Runtime.allCases.filter { key.applies(to: $0) }.map(\.displayName)
        return "Used by \(names.formatted(.list(type: .and)))."
    }
}
