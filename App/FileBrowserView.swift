import SwiftUI

/// Project tree shown in the Agent inspector.
struct FileBrowserView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        let entries = flattenVisibleFiles(appState.files.rootNodes)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 1) {
                ForEach(entries) { entry in
                    FileRow(node: entry.node, depth: entry.depth)
                }
            }
            .padding(.horizontal, 8)
        }
        .frame(maxHeight: .infinity)
    }
}

private struct FileRow: View {
    @Environment(AppState.self) private var appState
    let node: FileNode
    let depth: Int

    var body: some View {
        Button {
            if node.isDirectory {
                node.isExpanded.toggle()
                node.loadChildrenIfNeeded()
            } else {
                appState.editor.open(node.url)
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: node.isDirectory ? (node.isExpanded ? "chevron.down" : "chevron.right") : "circle.fill")
                    .font(.system(size: node.isDirectory ? 8 : 3))
                    .foregroundStyle(Theme.textTertiary)
                    .frame(width: 10)
                Image(systemName: iconName)
                    .font(.system(size: 11))
                    .foregroundStyle(node.isDirectory ? Theme.eyebrow : Theme.textTertiary)
                    .frame(width: 14)
                Text(node.name)
                    .font(Theme.monoSmall)
                    .foregroundStyle(appState.editor.activeFileID == node.id ? Theme.text : Theme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .padding(.leading, CGFloat(depth) * 12)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .rowHighlight(selected: appState.editor.activeFileID == node.id)
        }
        .buttonStyle(.plain)
    }

    private var iconName: String {
        if node.isDirectory { return node.isExpanded ? "folder.fill" : "folder" }
        switch node.url.pathExtension.lowercased() {
        case "swift", "m", "mm", "h", "c", "cpp", "py", "rb", "go", "rs", "js", "ts", "tsx", "jsx", "sh", "zsh":
            return "chevron.left.forwardslash.chevron.right"
        case "json", "yml", "yaml", "toml", "plist", "xml":
            return "curlybraces"
        case "md", "txt", "rst":
            return "doc.text"
        case "png", "jpg", "jpeg", "gif", "heic", "svg", "ico":
            return "photo"
        default:
            return "doc"
        }
    }
}
