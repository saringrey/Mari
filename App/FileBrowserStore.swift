import Foundation
import MariCore

/// One entry in the project tree. Reference type so expansion state and lazy
/// children are observable in place without rebuilding the whole tree.
@MainActor
@Observable
final class FileNode: Identifiable {
    let id: URL
    let url: URL
    let name: String
    let isDirectory: Bool
    var isExpanded = false
    var children: [FileNode]?

    init(entry: FileEntry) {
        self.id = entry.url
        self.url = entry.url
        self.name = entry.name
        self.isDirectory = entry.isDirectory
    }

    func loadChildrenIfNeeded() {
        guard isDirectory, children == nil else { return }
        children = FileTreeLoader.children(of: url).map(FileNode.init)
    }
}

/// Lazy project tree rooted at the harness project directory.
@MainActor
@Observable
final class FileBrowserStore {
    private(set) var rootURL: URL?
    private(set) var rootNodes: [FileNode] = []

    func setRoot(_ path: String?) {
        rootURL = path.map { URL(fileURLWithPath: $0, isDirectory: true) }
        reload()
    }

    func reload() {
        guard let rootURL else {
            rootNodes = []
            return
        }
        rootNodes = FileTreeLoader.children(of: rootURL).map(FileNode.init)
    }
}

struct FlatFileEntry: Identifiable {
    let id: URL
    let node: FileNode
    let depth: Int
}

@MainActor
func flattenVisibleFiles(_ nodes: [FileNode], depth: Int = 0) -> [FlatFileEntry] {
    var result: [FlatFileEntry] = []
    for node in nodes {
        result.append(FlatFileEntry(id: node.id, node: node, depth: depth))
        if node.isDirectory, node.isExpanded, let children = node.children {
            result.append(contentsOf: flattenVisibleFiles(children, depth: depth + 1))
        }
    }
    return result
}