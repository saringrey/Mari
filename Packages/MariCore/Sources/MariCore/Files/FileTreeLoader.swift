import Foundation

public struct FileEntry: Identifiable, Sendable, Equatable {
    public let id: URL
    public let url: URL
    public let name: String
    public let isDirectory: Bool

    public init(url: URL, name: String, isDirectory: Bool) {
        self.id = url
        self.url = url
        self.name = name
        self.isDirectory = isDirectory
    }
}

/// Directory listing for the project browser. Symlinks are never returned,
/// so the tree cannot escape the workspace; `.git` is hidden as noise.
public enum FileTreeLoader {
    public static func children(of url: URL) -> [FileEntry] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: url, includingPropertiesForKeys: keys, options: []
        ) else { return [] }

        let nodes: [FileEntry] = entries.compactMap { entry in
            guard let values = try? entry.resourceValues(forKeys: Set(keys)) else { return nil }
            if values.isSymbolicLink == true { return nil }
            let name = entry.lastPathComponent
            if name == ".git" { return nil }
            return FileEntry(url: entry, name: name, isDirectory: values.isDirectory == true)
        }
        return nodes.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }
}