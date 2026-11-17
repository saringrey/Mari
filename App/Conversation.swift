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
    /// When to show the time beside the message, if the chat asks for it.
    var timestamp: Date? = nil

    var body: some View {
        switch speaker {
        case .person:
            VStack(alignment: .trailing, spacing: 3) {
                if let timestamp {
                    Text(timestamp, style: .time)
                        .font(Theme.caption)
                        .foregroundStyle(Theme.textTertiary)
                        .monospacedDigit()
                        .padding(.trailing, 4)
                }
                HStack(spacing: 0) {
                    Spacer(minLength: 72)
                    Text(text)
                        .font(Theme.body)
                        .lineSpacing(3)
                        .foregroundStyle(Theme.text)
                        .textSelection(.enabled)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background {
                            // Solid first, tint second: a translucent bubble over a moving
                            // background is what made both sides of the conversation shimmer.
                            ZStack {
                                bubble.fill(Theme.backgroundDeep)
                                bubble.fill(Theme.selectedFill)
                            }
                        }
                }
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
                    if let timestamp {
                        Text(timestamp, style: .time)
                            .font(Theme.caption)
                            .foregroundStyle(Theme.textTertiary)
                            .monospacedDigit()
                    }
                }
                .accessibilityHidden(true)
                if !reasoning.isEmpty {
                    ReasoningBlock(text: reasoning, isStreaming: isStreaming && text.isEmpty)
                }
                if text.isEmpty && isStreaming {
                    SiriWaveIndicator(width: 92, height: 22)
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

/// The message field shared by Chat and Agent: one soft outer card with a slow luminous
/// rim, attachment chips inside it, an inset field, then the tools, the model in use and
/// the send control along the bottom.
struct ComposerBar<Tools: View>: View {
    @Binding var text: String
    let placeholder: String
    /// A reply or task is in flight: the send button becomes Stop.
    var isBusy = false
    /// Sending is held for a reason other than an empty field.
    var isSendBlocked = false
    var sendLabel = "Send"
    var stopLabel = "Stop"
    /// When given, a + control attaches files and the chips sit inside the card.
    var attachments: Binding<[ComposerAttachment]>? = nil
    /// The model menu shown bottom-right, beside the send control.
    var modelSlot: AnyView? = nil
    let onSend: () -> Void
    let onStop: () -> Void
    @ViewBuilder var tools: () -> Tools
    @FocusState private var focused: Bool

    private var isEmpty: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (attachments?.wrappedValue.isEmpty ?? true)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let attachments, !attachments.wrappedValue.isEmpty {
                AttachmentChips(attachments: attachments)
            }
            TextField(placeholder, text: $text, axis: .vertical)
                .textFieldStyle(.plain)
                .font(Theme.mono)
                .foregroundStyle(Theme.text)
                .lineLimit(2...7)
                .focused($focused)
                .onSubmit(onSend)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(Theme.background.opacity(0.55),
                            in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Theme.text.opacity(focused ? 0.16 : 0.07), lineWidth: 1))
                .animation(Theme.quick, value: focused)
            HStack(spacing: 8) {
                if attachments != nil {
                    ComposerCircleButton(systemName: "plus", label: "Attach files") {
                        attachments?.wrappedValue.append(contentsOf: AttachmentPicker.choose())
                    }
                }
                tools()
                Spacer(minLength: 8)
                if let modelSlot { modelSlot }
                if isBusy {
                    CyberSendButton(kind: .stop, label: stopLabel, action: onStop)
                } else {
                    CyberSendButton(kind: .send, label: "\(sendLabel) (⏎)",
                                    isEnabled: !isEmpty && !isSendBlocked, action: onSend)
                }
            }
        }
        .composerCard(focused: focused)
    }
}

/// One corner radius for the composer card: the surface and its rim must agree.
private let composerCornerRadius: CGFloat = 26

extension View {
    /// The composer card's surface: near-black, deeply rounded, lit by its own slow rim.
    /// Chat, agent and setup composers all share it, so the chrome is described once.
    func composerCard(focused: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: composerCornerRadius, style: .continuous)
        return self
            .padding(12)
            // The tint sits behind the content: as an overlay, a filled shape takes every
            // click in the card, which left the field and its controls dead.
            .background {
                shape.fill(Theme.backgroundDeep)
                shape.fill(Theme.text.opacity(0.025))
            }
            .overlay(shape.strokeBorder(Theme.text.opacity(focused ? 0.10 : 0), lineWidth: 1)
                .allowsHitTesting(false))
            .perimeterGlow(cornerRadius: composerCornerRadius)
    }
}

/// A white band that travels slowly around a rounded panel, with a faint constant edge.
struct PerimeterGlow: ViewModifier {
    var cornerRadius: CGFloat = composerCornerRadius
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// An unfocused window is not being watched: the band holds its last frame instead of moving.
    @Environment(\.controlActiveState) private var controlActive

    func body(content: Content) -> some View {
        // Only the glow ignores the pointer. Applied to the whole modifier, it switched off
        // every field and button inside the composer.
        content.overlay { glow.allowsHitTesting(false) }
    }

    private var glow: some View {
        ZStack {
            if reduceMotion {
                shape.strokeBorder(.white.opacity(0.20), lineWidth: 1)
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 30, paused: controlActive != .key)) { context in
                    // Reduced before it reaches the gradient: the absolute clock is ~8e8 s, and
                    // the renderer's float maths cannot resolve a 4° step that far out — the
                    // band used to sit still because of exactly that.
                    let angle = (context.date.timeIntervalSinceReferenceDate * 8)
                        .truncatingRemainder(dividingBy: 360)
                    shape
                        .strokeBorder(
                            AngularGradient(
                                stops: [
                                    .init(color: .white.opacity(0.02), location: 0.0),
                                    .init(color: .white.opacity(0.12), location: 0.22),
                                    .init(color: .white.opacity(0.85), location: 0.32),
                                    .init(color: .white.opacity(0.12), location: 0.44),
                                    .init(color: .white.opacity(0.03), location: 0.70),
                                ],
                                center: .center, angle: .degrees(angle)),
                            lineWidth: 1.2)
                        .blur(radius: 1.6)
                        .opacity(0.9)
                }
                shape.strokeBorder(.white.opacity(0.07), lineWidth: 1)
            }
        }
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    }
}

extension View {
    func perimeterGlow(cornerRadius: CGFloat = composerCornerRadius) -> some View {
        modifier(PerimeterGlow(cornerRadius: cornerRadius))
    }
}

/// The send control: a compact slab with a glowing scanline frame on all four sides, a
/// dotted texture and a halo that blooms on hover.
struct CyberSendButton: View {
    enum Kind { case send, stop }
    var kind: Kind = .send
    var label = "Send"
    var isEnabled = true
    let action: () -> Void
    @State private var hovering = false

    private var tint: Color { kind == .stop ? Theme.danger : .white }
    private var caption: String { kind == .stop ? "STOP" : "SEND" }

    var body: some View {
        Button(action: action) {
            Text(caption)
                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                .tracking(1.9)
                .foregroundStyle(kind == .stop ? Theme.danger : Theme.text)
                .frame(width: 58, height: 26)
                .background(Theme.text.opacity(hovering && isEnabled ? 0.10 : 0.045),
                            in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .overlay { texture }
                .overlay { edgeFrame }
                .overlay { halo }
                .shadow(color: tint.opacity(hovering && isEnabled ? 0.55 : 0.20),
                        radius: hovering ? 12 : 5)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.4)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.25), value: hovering)
        .accessibilityLabel(label)
        .help(label)
    }

    /// Four gradient bars overhanging the slab: the scanline frame of the reference button.
    private var edgeFrame: some View {
        ZStack {
            HStack {
                bar(width: 1, height: 44, vertical: true)
                Spacer(minLength: 0)
                bar(width: 1, height: 44, vertical: true)
            }
            VStack {
                bar(width: 76, height: 1, vertical: false)
                Spacer(minLength: 0)
                bar(width: 76, height: 1, vertical: false)
            }
        }
        .opacity(hovering ? 1 : 0.5)
    }

    private func bar(width: CGFloat, height: CGFloat, vertical: Bool) -> some View {
        Rectangle()
            .fill(LinearGradient(colors: [tint.opacity(0), tint, tint.opacity(0)],
                                 startPoint: vertical ? .top : .leading,
                                 endPoint: vertical ? .bottom : .trailing))
            .frame(width: width, height: height)
            .shadow(color: tint.opacity(0.8), radius: 4)
    }

    private var texture: some View {
        Canvas { context, size in
            var y: CGFloat = 1
            while y < size.height {
                var x: CGFloat = 1
                while x < size.width {
                    context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: 1, height: 1)),
                                 with: .color(Theme.text))
                    x += 4
                }
                y += 4
            }
        }
        .opacity(0.10)
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        .allowsHitTesting(false)
    }

    private var halo: some View {
        Circle()
            .fill(RadialGradient(colors: [tint.opacity(0.18), tint.opacity(0)],
                                 center: .center, startRadius: 2, endRadius: 44))
            .frame(width: 96, height: 96)
            .opacity(hovering ? 1 : 0)
            .allowsHitTesting(false)
    }
}

extension ComposerBar where Tools == EmptyView {
    init(text: Binding<String>, placeholder: String, isBusy: Bool = false, isSendBlocked: Bool = false,
         sendLabel: String = "Send", stopLabel: String = "Stop",
         attachments: Binding<[ComposerAttachment]>? = nil,
         onSend: @escaping () -> Void, onStop: @escaping () -> Void) {
        self.init(text: text, placeholder: placeholder, isBusy: isBusy, isSendBlocked: isSendBlocked,
                  sendLabel: sendLabel, stopLabel: stopLabel, attachments: attachments,
                  onSend: onSend, onStop: onStop) { EmptyView() }
    }
}

// MARK: - Attachments

/// A file attached to a composer message. Text files carry their contents inline so the
/// model can read them in this turn; binary files are referenced by path for a tool to open.
struct ComposerAttachment: Identifiable, Equatable {
    let id = UUID()
    let path: String
    let byteCount: Int
    let text: String?
    let truncated: Bool

    var name: String { (path as NSString).lastPathComponent }

    init(url: URL) {
        path = url.path
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        byteCount = (attributes?[.size] as? NSNumber)?.intValue ?? 0
        let handle = try? FileHandle(forReadingFrom: url)
        let data = (try? handle?.read(upToCount: AttachmentPicker.inlineLimit + 1)) ?? nil
        try? handle?.close()
        if let data, let decoded = String(data: data.prefix(AttachmentPicker.inlineLimit), encoding: .utf8) {
            text = decoded
            truncated = byteCount > AttachmentPicker.inlineLimit
        } else {
            text = nil
            truncated = false
        }
    }

    var sizeLabel: String { ByteCountFormatter.string(fromByteCount: Int64(byteCount), countStyle: .file) }
}

enum AttachmentPicker {
    /// How much of a single text file is inlined. Larger files are cut and marked as truncated.
    static let inlineLimit = 96_000
    /// Total inline characters for one message, so a pile of files cannot flood the context.
    static let totalInlineLimit = 240_000

    static func choose() -> [ComposerAttachment] {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.message = "Attach files to this message."
        panel.prompt = "Attach"
        guard panel.runModal() == .OK else { return [] }
        return panel.urls.map(ComposerAttachment.init(url:))
    }

    /// The block appended below the user's words when the message is sent.
    static func contextBlock(_ attachments: [ComposerAttachment]) -> String {
        guard !attachments.isEmpty else { return "" }
        var block = "Attached files:"
        var budget = totalInlineLimit
        for attachment in attachments {
            block += "\n\n\(attachment.path)"
            guard let body = attachment.text, !body.isEmpty else {
                block += "\n(binary file — open it with a tool if you need it)"
                continue
            }
            guard budget > 0 else {
                block += "\n(not inlined — this message already carries a lot of text)"
                continue
            }
            let allowed = min(body.count, budget)
            budget -= allowed
            let language = (attachment.path as NSString).pathExtension
            block += "\n```\(language)\n\(body.prefix(allowed))"
            if attachment.truncated || allowed < body.count { block += "\n… (truncated)" }
            block += "\n```"
        }
        return block
    }
}

/// Removable chips for the files attached to a message.
struct AttachmentChips: View {
    @Binding var attachments: [ComposerAttachment]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(attachments) { attachment in
                    HStack(spacing: 6) {
                        Image(systemName: "doc").font(.system(size: 9.5))
                            .foregroundStyle(Theme.accentBright)
                        Text(attachment.name)
                            .font(Theme.caption)
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                            .frame(maxWidth: 180)
                        Text(attachment.sizeLabel)
                            .font(Theme.numeric)
                            .foregroundStyle(Theme.textTertiary)
                        Button {
                            attachments.removeAll { $0.id == attachment.id }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 8, weight: .bold))
                                .foregroundStyle(Theme.textTertiary)
                                .frame(width: 16, height: 16)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove \(attachment.name)")
                    }
                    .padding(.leading, 8)
                    .padding(.trailing, 4)
                    .padding(.vertical, 3)
                    .background(Theme.glassFill, in: Theme.pill)
                }
            }
            .padding(.vertical, 1)
        }
        .accessibilityLabel("\(attachments.count) file(s) attached")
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
