#if os(iOS)
import Foundation

/// Validate the downloaded March 2026 Q8 bundles before handing them to Core ML.
/// An incomplete ML program can crash the Neural Engine loader instead of throwing.
public enum IOSCohereModelFiles {
    private enum Problem: LocalizedError {
        case program, weights, vocabulary

        var errorDescription: String? {
            let part: String
            switch self {
            case .program: part = "model files"
            case .weights: part = "weights"
            case .vocabulary: part = "vocabulary"
            }
            return "The Cohere \(part) download is damaged. Remove Cohere if installed, then download it again."
        }
    }

    public static func validate(in directory: URL, required: Set<String>) throws {
        let bundles = required.filter { $0.hasSuffix(".mlmodelc") && !$0.contains("/") }
        guard bundles.count == 2, required == bundles.union(["vocab.json"]) else { throw Problem.program }
        for name in bundles {
            try validateBundle(directory.appendingPathComponent(name))
        }

        let vocabulary = directory.appendingPathComponent("vocab.json")
        guard let data = contents(of: vocabulary),
              let tokens = try? JSONDecoder().decode([String: String].self, from: data),
              tokens.count == 16_384, tokens["3"] == "<|endoftext|>",
              (0..<tokens.count).allSatisfy({ tokens[String($0)] != nil }) else {
            throw Problem.vocabulary
        }
    }

    private static func validateBundle(_ bundle: URL) throws {
        guard isCompleteDirectory(bundle),
              fileSize(bundle.appendingPathComponent("coremldata.bin")) > 0,
              let data = contents(of: bundle.appendingPathComponent("model.mil")),
              let program = String(data: data, encoding: .utf8),
              program.hasPrefix("program("), program.last(where: { !$0.isWhitespace }) == "}" else {
            throw Problem.program
        }
        let weights = bundle.appendingPathComponent("weights")
        guard isCompleteDirectory(weights) else { throw Problem.weights }
        try validateProgram(program, weightBytes: fileSize(weights.appendingPathComponent("weight.bin")))
    }

    /// The encoder uses string/uint64 scalars and the decoder wraps them in rank-zero tensors.
    /// Both reference a single blob file, with a 64-byte header at every declared offset.
    /// Check the full tensor extent without mapping or reading the two gigabytes of weights.
    static func validateProgram(_ program: String, weightBytes: Int) throws {
        let pattern = #"tensor<(fp16|fp32|int8|int32), \[([0-9, ]+)\]>\(BLOBFILE\(path = "#
            + #"(?:tensor<string, \[\]>|string)\("@model_path/weights/weight\.bin"\), offset = "#
            + #"(?:tensor<uint64, \[\]>|uint64)\(([0-9]+)\)\)"#
        let source = program as NSString
        let range = NSRange(location: 0, length: source.length)
        guard let tensors = try? NSRegularExpression(pattern: pattern),
              let references = try? NSRegularExpression(pattern: "@model_path/") else { throw Problem.program }
        let matches = tensors.matches(in: program, range: range)
        guard !matches.isEmpty, matches.count == references.numberOfMatches(in: program, range: range) else {
            throw Problem.program
        }
        guard weightBytes >= 64 else { throw Problem.weights }
        for match in matches {
            guard let offset = Int(source.substring(with: match.range(at: 3))),
                  offset >= 64, offset <= weightBytes - 64 else { throw Problem.weights }
            // Divide available bytes instead of multiplying untrusted dimensions.
            var capacity = weightBytes - offset - 64
            let shape = source.substring(with: match.range(at: 2))
            for dimension in shape.components(separatedBy: ", ") {
                guard let extent = Int(dimension), extent > 0 else { throw Problem.program }
                capacity /= extent
            }
            let type = source.substring(with: match.range(at: 1))
            let width = type == "int8" ? 1 : (type == "fp16" ? 2 : 4)
            guard capacity >= width else { throw Problem.weights }
        }
    }

    private static func isCompleteDirectory(_ url: URL) -> Bool {
        let manager = FileManager.default
        guard let info = try? manager.attributesOfItem(atPath: url.path),
              info[.type] as? FileAttributeType == .typeDirectory,
              let entries = try? manager.contentsOfDirectory(atPath: url.path) else { return false }
        return !entries.contains { $0.hasSuffix(".partial") }
    }

    private static func fileSize(_ url: URL) -> Int {
        guard let info = try? FileManager.default.attributesOfItem(atPath: url.path),
              info[.type] as? FileAttributeType == .typeRegular else { return 0 }
        return (info[.size] as? NSNumber)?.intValue ?? 0
    }

    private static func contents(of url: URL) -> Data? {
        // The current program and vocabulary are each smaller than 3 MiB.
        guard (1...8_388_608).contains(fileSize(url)) else { return nil }
        return try? Data(contentsOf: url)
    }
}
#endif
