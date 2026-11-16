import SwiftUI
import AppKit

/// One turn in a conversation, shared by Chat and Agent.
///
/// The person's words sit in a soft bubble on the right. The reply runs as plain
/// text on the left under a small signature, so a long answer reads like a page
/// rather than a stack of boxes.
struct MessageRow: View {
    enum Speaker: Equatable {
        case person
        case assistant(name: String)
        case system
    }

    let speaker: Speaker
    let text: String
    var isStreaming = false
    var reasoning: String = ""

    var body: some View {
        switch speaker {
        case .person:
            HStack(spacing: 0) {
                Spacer(minLength: 72)
                Text(text)
                    .font(Theme.body)
                    .lineSpacing(3)
                    .foregroundStyle(Theme.text)
                    .textSelection(.enabled)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(Theme.selectedFill, in: bubble)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("You: \(text)")

        case .assistant(let name):
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    MariHeartMark(color: Theme.ornament, size: 13)
                    Text(name)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.textSecondary)
                }
                .accessibilityHidden(true)
                if !reasoning.isEmpty {
                    ReasoningBlock(text: reasoning, isStreaming: isStreaming && text.isEmpty)
                }
                if text.isEmpty && isStreaming {
                    TypingDots()
                } else {
                    ReplyText(text: text, isStreaming: isStreaming)
                }
            }
            .padding(.trailing, 40)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(name): \(text)")

        case .system:
            HStack(spacing: 8) {
                Image(systemName: "shield.lefthalf.filled")
                    .font(.caption2)
                Text(text)
                    .font(Theme.caption)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .foregroundStyle(Theme.textTertiary)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Theme.hoverFill, in: Theme.rowShape)
        }
    }

    private var bubble: RoundedRectangle {
        RoundedRectangle(cornerRadius: Theme.bubbleRadius, style: .continuous)
    }
}

/// Collapsible chain-of-thought shown above an agent reply while it reasons.
struct ReasoningBlock: View {
    let text: String
    var isStreaming = false
    @State private var expanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            Text(text)
                .font(Theme.monoSmall)
                .foregroundStyle(Theme.textTertiary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 6)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "brain")
                    .font(.caption2)
                Text(isStreaming ? "Thinking…" : "Thought process")
                    .font(Theme.caption)
                if isStreaming { ProgressView().controlSize(.mini) }
            }
            .foregroundStyle(Theme.textSecondary)
        }
        .tint(Theme.textTertiary)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Theme.hoverFill, in: Theme.rowShape)
        .onChange(of: isStreaming, initial: true) { _, streaming in
            if streaming { expanded = true }
        }
        .accessibilityLabel("Agent thought process")
    }
}

/// Three dots that breathe while a reply has started but no text has arrived yet.
struct TypingDots: View {
    @State private var phase = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 5) {
            ForEach(0..<3, id: \.self) { index in
                Circle()
                    .fill(Theme.textSecondary)
                    .frame(width: 5, height: 5)
                    .opacity(phase ? 1 : 0.3)
                    .animation(
                        reduceMotion ? nil : .easeInOut(duration: 0.7).repeatForever().delay(Double(index) * 0.18),
                        value: phase
                    )
            }
        }
        .frame(height: 18)
        .onAppear { phase = true }
        .accessibilityLabel("Writing")
    }
}

/// Round button that sits inside the composer.
struct ComposerCircleButton: View {
    enum Kind { case send, stop, tool }
    let systemName: String
    let label: String
    var kind: Kind = .tool
    var isEnabled = true
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: kind == .tool ? 12 : 12.5, weight: kind == .tool ? .medium : .bold))
                .foregroundStyle(foreground)
                .frame(width: 28, height: 28)
                .background(Circle().fill(fill))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .animation(Theme.quick, value: isEnabled)
        .accessibilityLabel(label)
        .help(label)
    }

    private var foreground: Color {
        switch kind {
        case .send: return isEnabled ? Theme.onAccent : Theme.text.opacity(0.35)
        case .stop: return Theme.onAccent
        case .tool: return hovering ? Theme.text : Theme.textSecondary
        }
    }

    private var fill: Color {
        switch kind {
        case .send: return isEnabled ? (hovering ? Theme.accentHover : Theme.accent) : Theme.text.opacity(0.16)
        case .stop: return Theme.danger.opacity(hovering ? 1 : 0.9)
        case .tool: return hovering ? Theme.selectedFill : Theme.glassFill
        }
    }
}

/// The message field shared by Chat and Agent: a glass well that grows with the
/// text, lights its edge while focused, and keeps its actions on the trailing side.
struct ComposerBar<Tools: View>: View {
    @Binding var text: String
    let placeholder: String
    /// A reply or task is in flight: the send button becomes Stop.
    var isBusy = false
    /// Sending is held for a reason other than an empty field.
    var isSendBlocked = false
    var sendLabel = "Send"
    var stopLabel = "Stop"
    let onSend: () -> Void
    let onStop: () -> Void
    @ViewBuilder var tools: () -> Tools
    @FocusState private var focused: Bool

    private var isEmpty: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField(placeholder, text: $text, axis: .vertical)
                .textFieldStyle(.plain)
                .font(Theme.mono)
                .foregroundStyle(Theme.text)
                .lineLimit(2...7)
                .focused($focused)
                .onSubmit(onSend)
            HStack(spacing: 8) {
                tools()
                Spacer(minLength: 8)
                if isBusy {
                    ComposerCircleButton(systemName: "stop.fill", label: stopLabel, kind: .stop, action: onStop)
                } else {
                    ComposerCircleButton(systemName: "arrow.up", label: "\(sendLabel) (⏎)", kind: .send,
                                         isEnabled: !isEmpty && !isSendBlocked, action: onSend)
                }
            }
        }
        .workspaceComposer(focused: focused)
    }
}

extension View {
    func workspaceComposer(focused: Bool) -> some View {
        self.padding(11)
            .background(Theme.backgroundDeep.opacity(0.88), in: Theme.cardShape)
            .overlay(Theme.cardShape.strokeBorder(Theme.accent.opacity(focused ? 0.55 : 0))
                .allowsHitTesting(false))
    }
}

extension ComposerBar where Tools == EmptyView {
    init(text: Binding<String>, placeholder: String, isBusy: Bool = false, isSendBlocked: Bool = false,
         sendLabel: String = "Send", stopLabel: String = "Stop",
         onSend: @escaping () -> Void, onStop: @escaping () -> Void) {
        self.init(text: text, placeholder: placeholder, isBusy: isBusy, isSendBlocked: isSendBlocked,
                  sendLabel: sendLabel, stopLabel: stopLabel, onSend: onSend, onStop: onStop) { EmptyView() }
    }
}

/// Centres conversation content on a comfortable reading measure.
struct ReadingColumn: ViewModifier {
    func body(content: Content) -> some View {
        content
            .frame(maxWidth: Theme.readingWidth)
            .frame(maxWidth: .infinity)
    }
}

extension View {
    func readingColumn() -> some View { modifier(ReadingColumn()) }
}

// MARK: - Reply formatting

/// A reply split into running text and fenced code, so code gets its own block.
enum ReplyBlock: Equatable {
    case prose(String)
    case code(language: String?, text: String)

    /// Splits on ``` fences. A fence left open (a reply still streaming) runs to the end.
    static func parse(_ text: String) -> [ReplyBlock] {
        var blocks: [ReplyBlock] = []
        var buffer: [Substring] = []
        var language: String?
        var inCode = false

        func flush() {
            let joined = buffer.joined(separator: "\n")
            buffer.removeAll()
            if inCode {
                blocks.append(.code(language: language, text: joined))
            } else if !joined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                blocks.append(.prose(joined.trimmingCharacters(in: .newlines)))
            }
        }

        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                flush()
                if inCode {
                    inCode = false
                    language = nil
                } else {
                    inCode = true
                    let name = trimmed.dropFirst(3).trimmingCharacters(in: .whitespaces)
                    language = name.isEmpty ? nil : name
                }
            } else {
                buffer.append(line)
            }
        }
        flush()
        return blocks
    }
}

/// Renders a reply: inline Markdown (bold, italic, `code`, links) in running text,
/// and fenced code in its own monospaced block. Anything that fails to parse is
/// shown exactly as written.
struct ReplyText: View {
    let text: String
    var isStreaming = false

    var body: some View {
        let blocks = ReplyBlock.parse(text)
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                let isLast = index == blocks.count - 1
                switch block {
                case .prose(let string):
                    Text(Self.inline(string, caret: isLast && isStreaming))
                        .font(Theme.body)
                        .lineSpacing(4)
                        .foregroundStyle(Theme.text)
                        .tint(Theme.accentBright)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                case .code(let language, let code):
                    CodeBlock(language: language, code: code + (isLast && isStreaming ? " ▌" : ""))
                }
            }
        }
    }

    static func inline(_ string: String, caret: Bool) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        var result = (try? AttributedString(markdown: string, options: options)) ?? AttributedString(string)
        for run in result.runs where run.inlinePresentationIntent?.contains(.code) == true {
            result[run.range].font = .system(.callout, design: .monospaced)
            result[run.range].backgroundColor = Theme.glassFill
        }
        if caret { result.append(AttributedString(" ▌")) }
        return result
    }
}

/// Fenced code: monospaced, scrolls sideways instead of wrapping, with a copy button.
struct CodeBlock: View {
    let language: String?
    let code: String
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(language ?? "code")
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(Theme.textTertiary)
                Spacer()
                Button(copied ? "Copied" : "Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                    copied = true
                    Task {
                        try? await Task.sleep(nanoseconds: 1_400_000_000)
                        copied = false
                    }
                }
                .buttonStyle(.mari(.quiet, size: .small))
                .accessibilityLabel("Copy code")
            }
            .padding(.leading, 12)
            .padding(.trailing, 4)
            .padding(.vertical, 2)
            Hairline()
            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(.system(.callout, design: .monospaced))
                    .lineSpacing(3)
                    .foregroundStyle(Theme.text.opacity(0.92))
                    .textSelection(.enabled)
                    .padding(12)
            }
        }
        .background(Theme.backgroundDeep.opacity(0.9), in: Theme.controlShape)
    }
}
