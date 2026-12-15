#if os(iOS)
import Foundation
import XCTest
@testable import SpeakiOSLib

final class IOSCohereModelFilesTests: XCTestCase {
    private let encoder = "cohere_encoder.mlmodelc"
    private let decoder = "cohere_decoder_cache_external_v3.mlmodelc"
    private var root: URL!
    private var required: Set<String> { [encoder, decoder, "vocab.json"] }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("Cohere-\(UUID())")
        for name in [encoder, decoder] {
            let bundle = root.appendingPathComponent(name)
            let weights = bundle.appendingPathComponent("weights")
            try FileManager.default.createDirectory(at: weights, withIntermediateDirectories: true)
            try Data([1]).write(to: bundle.appendingPathComponent("coremldata.bin"))
            try Data(count: 144).write(to: weights.appendingPathComponent("weight.bin"))
            let blob = #"tensor<fp32, [2, 2]>(BLOBFILE(path = string("@model_path/weights/weight.bin"), "#
                + "offset = uint64(64)))"
            try Data("program(1.3) {\(blob)}\n".utf8).write(to: bundle.appendingPathComponent("model.mil"))
        }
        var tokens = Dictionary(uniqueKeysWithValues: (0..<16_384).map { (String($0), "token") })
        tokens["3"] = "<|endoftext|>"
        try JSONEncoder().encode(tokens).write(to: root.appendingPathComponent("vocab.json"))
    }

    override func tearDownWithError() throws {
        if let root { try FileManager.default.removeItem(at: root) }
    }

    func testCompleteModel_passesAndTruncatedWeightsStayOnDisk() throws {
        try IOSCohereModelFiles.validate(in: root, required: required)
        let file = root.appendingPathComponent(encoder + "/weights/weight.bin")
        try Data(count: 143).write(to: file)
        assertInvalid()
        XCTAssertEqual(try Data(contentsOf: file).count, 143)
    }

    func testIncompleteProgramOrMissingCoreMLData_isRefused() throws {
        let bundle = root.appendingPathComponent(decoder)
        let program = bundle.appendingPathComponent("model.mil")
        let original = try Data(contentsOf: program)
        try original.dropLast(2).write(to: program)
        assertInvalid()
        try original.write(to: program)
        try FileManager.default.removeItem(at: bundle.appendingPathComponent("coremldata.bin"))
        assertInvalid()
    }

    func testPendingTransferAndMalformedVocabulary_areRefused() throws {
        let partial = root.appendingPathComponent(encoder + "/weights/weight.bin.partial")
        try Data([1]).write(to: partial)
        assertInvalid()
        try FileManager.default.removeItem(at: partial)
        try Data(#"{"0":"<unk>"}"#.utf8).write(to: root.appendingPathComponent("vocab.json"))
        assertInvalid()
    }

    func testMarchEncoderAndV3Decoder_lastTensorMustFit() throws {
        // Actual final declarations from the March 2026 Q8 programs. No large fixture files required.
        let lastEncoder = #"tensor<fp32, [1280]>(BLOBFILE(path = string("@model_path/weights/weight.bin"), "#
            + "offset = uint64(1881959488)))"
        let lastDecoder = #"tensor<fp16, [16384]>(BLOBFILE(path = tensor<string, []>("#
            + #""@model_path/weights/weight.bin"), "#
            + "offset = tensor<uint64, []>(304420288)))"
        for (declaration, size) in [(lastEncoder, 1_881_964_672), (lastDecoder, 304_453_120)] {
            try IOSCohereModelFiles.validateProgram(declaration, weightBytes: size)
            XCTAssertThrowsError(try IOSCohereModelFiles.validateProgram(declaration, weightBytes: size - 1))
        }
    }

    func testNanoV3EncoderAndV4Decoder_lastTensorMustFit() throws {
        // The final tensor in each published Q8 program reaches the end of its own weight file.
        for (extent, offset, size) in [(1024, 359_975_616, 359_977_728), (16384, 167_948_288, 167_981_120)] {
            let blob = "tensor<fp16, [\(extent)]>(BLOBFILE(path = tensor<string, []>("
                + #""@model_path/weights/weight.bin"), "#
                + "offset = tensor<uint64, []>(\(offset))))"
            try IOSCohereModelFiles.validateProgram(blob, weightBytes: size)
            XCTAssertThrowsError(try IOSCohereModelFiles.validateProgram(blob, weightBytes: size - 1))
        }
    }

    func testMalformedOffsetsAndUnexpectedWeightPaths_areRefused() {
        let blob = #"tensor<int8, [1]>(BLOBFILE(path = string("@model_path/weights/weight.bin"), offset = uint64(64)))"#
        for invalid in [
            blob.replacingOccurrences(of: "weights/weight.bin", with: "../other.bin"),
            blob.replacingOccurrences(of: "(64)", with: "(\(Int.max))"),
            blob.replacingOccurrences(of: "[1]", with: "[\(Int.max), 2]")
        ] {
            XCTAssertThrowsError(try IOSCohereModelFiles.validateProgram(blob + invalid, weightBytes: 1_024))
        }
    }

    private func assertInvalid(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try IOSCohereModelFiles.validate(in: root, required: required), file: file, line: line) {
            XCTAssertTrue($0.localizedDescription.contains("Cohere"), file: file, line: line)
            XCTAssertFalse($0.localizedDescription.contains(self.root.path), file: file, line: line)
        }
    }
}
#endif
