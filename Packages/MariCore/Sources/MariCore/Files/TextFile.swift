import Foundation

public enum TextFileError: Error, Equatable {
    case tooLarge(bytes: Int, limit: Int)
    case binary
    case notUTF8
}

/// Guarded text-file IO for the editor: size cap, binary sniff, strict UTF-8,
/// atomic writes. Refuses rather than silently mangling non-text content.
public enum TextFile {
    public static let maxBytes = 2_000_000

    public static func read(_ url: URL) throws -> String {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attrs[.size] as? NSNumber)?.intValue ?? 0
        guard size <= maxBytes else {
            throw TextFileError.tooLarge(bytes: size, limit: maxBytes)
        }
        let data = try Data(contentsOf: url)
        if data.prefix(8192).contains(0) {
            throw TextFileError.binary
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw TextFileError.notUTF8
        }
        return text
    }

    public static func write(_ text: String, to url: URL) throws {
        try Data(text.utf8).write(to: url, options: .atomic)
    }
}