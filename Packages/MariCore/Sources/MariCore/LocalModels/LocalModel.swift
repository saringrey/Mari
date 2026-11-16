import Foundation

/// A model that already lives on this Mac, found by `LocalModelScanner`.
public struct LocalModel: Sendable, Equatable, Identifiable, Codable {
    /// The program that can run the model.
    public enum Runtime: String, Sendable, Codable, CaseIterable {
        case ollama, llamaCpp, mlx

        public var displayName: String {
            switch self {
            case .ollama: return "Ollama"
            case .llamaCpp: return "llama.cpp"
            case .mlx: return "MLX"
            }
        }

        /// Executable looked up on disk to run this kind of model.
        public var executableName: String {
            switch self {
            case .ollama: return "ollama"
            case .llamaCpp: return "llama-server"
            case .mlx: return "mlx_lm.server"
            }
        }

        public var installHint: String {
            switch self {
            case .ollama: return "brew install ollama"
            case .llamaCpp: return "brew install llama.cpp"
            case .mlx: return "pip install mlx-lm"
            }
        }
    }

    /// Where the model was found.
    public enum Source: String, Sendable, Codable {
        case ollama, huggingFace, lmStudio, folder
    }

    public var id: String
    public var name: String
    public var publisher: String?
    public var runtime: Runtime
    public var source: Source
    /// GGUF file or MLX directory. `nil` for Ollama, which addresses models by name.
    public var path: String?
    public var ollamaName: String?
    public var sizeBytes: Int64
    public var quantization: String?
    public var parameterSize: String?
    /// Vision projector (mmproj) sitting next to a GGUF file.
    public var projectorPath: String?
    /// Short human label for the place it was found, e.g. "Hugging Face cache" or "~/Models".
    public var location: String

    public init(id: String, name: String, publisher: String? = nil, runtime: Runtime, source: Source,
                path: String? = nil, ollamaName: String? = nil, sizeBytes: Int64 = 0,
                quantization: String? = nil, parameterSize: String? = nil,
                projectorPath: String? = nil, location: String) {
        self.id = id
        self.name = name
        self.publisher = publisher
        self.runtime = runtime
        self.source = source
        self.path = path
        self.ollamaName = ollamaName
        self.sizeBytes = sizeBytes
        self.quantization = quantization
        self.parameterSize = parameterSize
        self.projectorPath = projectorPath
        self.location = location
    }

    /// "GGUF" / "MLX" / "Ollama" — the on-disk format people recognise.
    public var formatLabel: String {
        switch runtime {
        case .ollama: return "Ollama"
        case .llamaCpp: return "GGUF"
        case .mlx: return "MLX"
        }
    }

    public var sizeLabel: String {
        guard sizeBytes > 0 else { return "size unknown" }
        return ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
    }

    /// True when the weights alone are larger than ~85% of physical memory.
    public func exceedsMemory(physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory) -> Bool {
        guard sizeBytes > 0 else { return false }
        return Double(sizeBytes) > Double(physicalMemory) * 0.85
    }
}

/// Pulls a quantization tag and a parameter count out of a model's name.
public enum ModelNameParser {
    public static func quantization(in name: String) -> String? {
        let patterns = [
            #"(?i)\b(I?Q\d+(?:_[A-Z0-9]+)*)\b"#,     // Q4_K_M, IQ3_XS, Q8_0
            #"(?i)\b(B?F(?:P)?(?:16|32))\b"#,         // F16, BF16, FP16
            #"(?i)(\d{1,2})[-_ ]?bit\b"#,             // 4bit, 8-bit
        ]
        for (index, pattern) in patterns.enumerated() {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(name.startIndex..., in: name)
            guard let match = regex.firstMatch(in: name, range: range),
                  let captured = Range(match.range(at: 1), in: name) else { continue }
            let value = String(name[captured])
            return index == 2 ? "\(value)-bit" : value.uppercased()
        }
        return nil
    }

    public static func parameterSize(in name: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"(?i)(?<![A-Za-z0-9.])(\d+(?:\.\d+)?)([BM])(?![A-Za-z0-9])"#) else { return nil }
        let range = NSRange(name.startIndex..., in: name)
        guard let match = regex.firstMatch(in: name, range: range),
              let number = Range(match.range(at: 1), in: name),
              let unit = Range(match.range(at: 2), in: name) else { return nil }
        return "\(name[number])\(name[unit].uppercased())"
    }

    /// Parameter count in billions, e.g. "7B" → 7, "0.5B" → 0.5, "135M" → 0.135.
    /// Falls back to the product of an MoE prefix ("8x7B" → 56) when no total is named.
    public static func parameterCount(in name: String) -> Double? {
        let plain = #"(?i)(?<![A-Za-z0-9.])(\d+(?:\.\d+)?)([BM])(?![A-Za-z0-9])"#
        if let regex = try? NSRegularExpression(pattern: plain) {
            let range = NSRange(name.startIndex..., in: name)
            if let match = regex.firstMatch(in: name, range: range),
               let number = Range(match.range(at: 1), in: name),
               let unit = Range(match.range(at: 2), in: name),
               let value = Double(name[number]) {
                return name[unit].uppercased() == "M" ? value / 1000 : value
            }
        }
        let moe = #"(?i)(\d+(?:\.\d+)?)\s*[x×]\s*(\d+(?:\.\d+)?)\s*B"#
        if let regex = try? NSRegularExpression(pattern: moe) {
            let range = NSRange(name.startIndex..., in: name)
            if let match = regex.firstMatch(in: name, range: range),
               let experts = Range(match.range(at: 1), in: name),
               let each = Range(match.range(at: 2), in: name),
               let a = Double(name[experts]), let b = Double(name[each]) {
                return a * b
            }
        }
        return nil
    }

    /// Approximate bytes per parameter for a quantization, including overhead for scales
    /// and higher-precision embeddings. Used only to estimate size before the Hub reports it.
    public static func bytesPerParameter(quantization: String?) -> Double {
        guard let q = quantization?.lowercased() else { return 0.6 }
        if q.contains("16") { return 2.1 }
        if q.contains("8") { return 1.1 }
        if q.contains("6") { return 0.85 }
        if q.contains("5") { return 0.7 }
        if q.contains("4") { return 0.6 }
        if q.contains("3") { return 0.5 }
        if q.contains("2") { return 0.4 }
        return 0.6
    }
}
