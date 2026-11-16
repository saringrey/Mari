import Foundation
import MariCore

/// Tabs of open text files with dirty tracking and atomic saves.
/// Only files opened from the project tree can be edited, so every write
/// stays inside the workspace the user chose.
@MainActor
@Observable
final class FileEditorStore {
    struct OpenFile: Identifiable {
        let id: URL
        var text: String
        var originalText: String
        var isDirty: Bool { text != originalText }
        var name: String { id.lastPathComponent }
    }

    private(set) var openFiles: [OpenFile] = []
    var activeFileID: URL?
    var errorMessage: String?

    var activeFile: OpenFile? {
        openFiles.first { $0.id == activeFileID }
    }

    func open(_ url: URL) {
        errorMessage = nil
        if openFiles.contains(where: { $0.id == url }) {
            activeFileID = url
            return
        }
        do {
            let text = try TextFile.read(url)
            openFiles.append(OpenFile(id: url, text: text, originalText: text))
            activeFileID = url
        } catch let error as TextFileError {
            errorMessage = Self.message(for: error, name: url.lastPathComponent)
        } catch {
            errorMessage = "Could not read \(url.lastPathComponent): \(error.localizedDescription)"
        }
    }

    func updateText(_ id: URL, text: String) {
        guard let index = openFiles.firstIndex(where: { $0.id == id }) else { return }
        openFiles[index].text = text
    }

    func saveActive() {
        guard let file = activeFile, file.isDirty else { return }
        do {
            try TextFile.write(file.text, to: file.id)
            if let index = openFiles.firstIndex(where: { $0.id == file.id }) {
                openFiles[index].originalText = file.text
            }
        } catch {
            errorMessage = "Could not save \(file.name): \(error.localizedDescription)"
        }
    }

    func close(_ id: URL) {
        openFiles.removeAll { $0.id == id }
        if activeFileID == id {
            activeFileID = openFiles.last?.id
        }
    }

    private static func message(for error: TextFileError, name: String) -> String {
        switch error {
        case .tooLarge:
            return "\(name) is larger than 2 MB — open it in an external editor."
        case .binary:
            return "\(name) looks like a binary file."
        case .notUTF8:
            return "\(name) is not UTF-8 text."
        }
    }
}