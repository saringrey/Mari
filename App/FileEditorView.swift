import SwiftUI

/// Center-pane editor: open-file tab strip, plain text editor, save bar.
/// Replaces the chat/agent pane while any file is open; closing the last
/// tab returns to the workspace.
struct FileEditorView: View {
    @Environment(AppState.self) private var appState
    @State private var discardingFileID: URL?

    private var editor: FileEditorStore { appState.editor }

    var body: some View {
        VStack(spacing: 0) {
            tabStrip
            Hairline()
            if let file = editor.activeFile {
                textEditor(for: file)
                Hairline()
                saveBar(for: file)
            }
        }
        .background(Theme.background)
        .alert("Discard unsaved changes?", isPresented: discardBinding) {
            Button("Discard", role: .destructive) {
                if let id = discardingFileID { editor.close(id) }
                discardingFileID = nil
            }
            Button("Cancel", role: .cancel) { discardingFileID = nil }
        } message: {
            Text("\(discardingFileID?.lastPathComponent ?? "This file") has edits that have not been saved.")
        }
    }

    private var discardBinding: Binding<Bool> {
        Binding(
            get: { discardingFileID != nil },
            set: { if !$0 { discardingFileID = nil } }
        )
    }

    private var tabStrip: some View {
        HStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(editor.openFiles) { file in
                        tab(file)
                    }
                }
                .padding(.horizontal, 10)
            }
            if let error = editor.errorMessage {
                Text(error)
                    .font(Theme.caption)
                    .foregroundStyle(Theme.warning)
                    .lineLimit(1)
                    .padding(.trailing, 6)
                Button {
                    editor.errorMessage = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Theme.textTertiary)
                }
                .buttonStyle(.plain)
                .padding(.trailing, 10)
            }
        }
        .frame(height: 38)
        .background(Theme.backgroundDeep)
    }

    private func tab(_ file: FileEditorStore.OpenFile) -> some View {
        let isActive = file.id == editor.activeFileID
        return HStack(spacing: 6) {
            Button {
                editor.activeFileID = file.id
            } label: {
                HStack(spacing: 6) {
                    Circle()
                        .fill(file.isDirty ? Theme.ornament : .clear)
                        .frame(width: 5, height: 5)
                    Text(file.name)
                        .font(Theme.caption)
                        .foregroundStyle(isActive ? Theme.text : Theme.textSecondary)
                        .lineLimit(1)
                }
            }
            .buttonStyle(.plain)
            Button {
                if file.isDirty {
                    discardingFileID = file.id
                } else {
                    editor.close(file.id)
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(Theme.textTertiary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .rowHighlight(selected: isActive)
    }

    private func textEditor(for file: FileEditorStore.OpenFile) -> some View {
        let binding = Binding(
            get: { editor.activeFile?.text ?? file.text },
            set: { editor.updateText(file.id, text: $0) }
        )
        return TextEditor(text: binding)
            .font(Theme.mono)
            .foregroundStyle(Theme.text)
            .tint(Theme.accentBright)
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .padding(.horizontal, 8)
    }

    private func saveBar(for file: FileEditorStore.OpenFile) -> some View {
        HStack(spacing: 10) {
            Text(abbreviatePath(file.id.path))
                .font(Theme.monoSmall)
                .foregroundStyle(Theme.textTertiary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            Text(file.isDirty ? "Edited" : "Saved")
                .font(Theme.caption)
                .foregroundStyle(file.isDirty ? Theme.ornament : Theme.textTertiary)
            Button("Save") { editor.saveActive() }
                .buttonStyle(.mari(file.isDirty ? .primary : .secondary, size: .small))
                .disabled(!file.isDirty)
            .keyboardShortcut("s", modifiers: [.command])
            .help("Save (⌘S)")
        }
        .padding(.leading, Theme.contentInset)
        .padding(.trailing, Theme.panelInset)
        .padding(.vertical, 7)
        .background(Theme.backgroundDeep)
    }

    private func abbreviatePath(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path.hasPrefix(home) { return "~" + path.dropFirst(home.count) }
        return path
    }
}
