#if os(iOS)
import Foundation
import SpeakCore
import XCTest

@testable import SpeakiOSLib
@testable import SpeakiOSLlama

/// Downloaded cleanup models on iOS (issue #1650): the prompt roles, empty
/// input, verification, failures that keep the transcript, and RAM gating.
final class IOSLocalCleanupTests: XCTestCase {
    private final class FakeEngine: IOSLocalCleanupEngine, @unchecked Sendable {
        var reply = "Cleaned."
        var error: Error?
        private(set) var calls: [(system: String, user: String)] = []

        func complete(
            modelFile: URL, systemPrompt: String, userMessage: String, timeout: TimeInterval
        ) async throws -> String {
            calls.append((systemPrompt, userMessage))
            if let error { throw error }
            return reply
        }

        func releaseMemory() {}
    }

    func testPinnedDownload_retriesOnlyTransientFailuresAndStopsAfterTwoRetries() {
        XCTAssertTrue(IOSPinnedFileDownloader.shouldRetry(URLError(.timedOut), attempt: 0))
        XCTAssertTrue(IOSPinnedFileDownloader.shouldRetry(URLError(.networkConnectionLost), attempt: 1))
        XCTAssertFalse(IOSPinnedFileDownloader.shouldRetry(URLError(.networkConnectionLost), attempt: 2))
        XCTAssertFalse(IOSPinnedFileDownloader.shouldRetry(URLError(.cancelled), attempt: 0))
        XCTAssertFalse(IOSPinnedFileDownloader.shouldRetry(URLError(.serverCertificateUntrusted), attempt: 0))
        XCTAssertFalse(IOSPinnedFileDownloader.shouldRetry(IOSLocalCleanupError.downloadFailed("hash"), attempt: 0))
    }

    func testPinnedDownload_acceptsOnlyTrustedHTTPSRedirects() {
        let hosts = model.artifact.allowedHosts
        for host in ["huggingface.co", "cdn-lfs.huggingface.co", "cas-bridge.xethub.hf.co", "us.aws.cdn.hf.co"] {
            XCTAssertTrue(IOSPinnedFileDownloader.allowsRedirect(URL(string: "https://\(host)/file"), hosts: hosts))
        }
        for url in ["http://cdn.hf.co", "https://evilhf.co", "https://hf.co.evil.org", "https://cdn.hf.co:123",
                    "https://user@cdn.hf.co", "https://cdn.hf.co.example.com"] {
            XCTAssertFalse(IOSPinnedFileDownloader.allowsRedirect(URL(string: url), hosts: hosts))
        }
    }

    private var root: URL!
    private var engine: FakeEngine!
    private let model = LlamaCppModels.all.last!
    private let plenty: UInt64 = 8 << 30

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("IOSLocalCleanupTests-\(UUID())")
        engine = FakeEngine()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func cleanup(digest: String? = nil, memory: UInt64? = nil) -> IOSLocalCleanup {
        let engine = self.engine
        let sha = digest ?? model.artifact.sha256
        return IOSLocalCleanup(
            engine: { engine }, verifier: IOSPinnedWeightsVerifier { _ in sha },
            physicalMemory: memory ?? plenty, root: root, timeout: 5
        )
    }

    /// A sparse file of the pinned size; the fake digest stands in for SHA-256.
    private func installModel() throws {
        let file = IOSLocalCleanupModels.fileURL(for: model, root: root)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: file.path, contents: nil)
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: UInt64(model.artifact.byteCount))
        try handle.close()
    }

    func testClean_sendsPolicyAsSystemAndTranscriptAsUser() async throws {
        try installModel()
        let result = try await cleanup().clean("um hello", modelID: model.catalogueID)

        XCTAssertEqual(result, "Cleaned.")
        XCTAssertEqual(engine.calls.count, 1)
        XCTAssertTrue(engine.calls[0].system.hasPrefix(TranscriptCleanupPolicy.baseSystemPrompt))
        XCTAssertTrue(engine.calls[0].system.hasSuffix(LocalCleanupPrompt.engineConstraint))
        XCTAssertTrue(engine.calls[0].user.contains("um hello"))
        XCTAssertFalse(engine.calls[0].user.contains(TranscriptCleanupPolicy.baseSystemPrompt))
    }

    func testClean_emptyTranscriptStaysEmptyWithoutTheModel() async throws {
        let result = try await cleanup().clean("  ", modelID: model.catalogueID)

        XCTAssertEqual(result, "  ")
        XCTAssertTrue(engine.calls.isEmpty)
    }

    func testClean_missingOrMismatchedModelIsRefusedBeforeLoading() async throws {
        await assertThrows(.notDownloaded(model.displayName)) {
            try await self.cleanup().clean("hi", modelID: self.model.catalogueID)
        }
        try installModel()
        await assertThrows(.verificationFailed(model.displayName)) {
            try await self.cleanup(digest: "bad").clean("hi", modelID: self.model.catalogueID)
        }
        XCTAssertTrue(engine.calls.isEmpty)
    }

    func testClean_rejectsThinkingAndUnwrapsTranscriptObject() async throws {
        try installModel()
        engine.reply = "<think>Let me see</think>Hi."
        await assertThrows(.thinkingAloud(model.displayName)) {
            try await self.cleanup().clean("hi", modelID: self.model.catalogueID)
        }
        engine.reply = #"{"transcript": "Hi."}"#
        let result = try await cleanup().clean("hi", modelID: model.catalogueID)
        XCTAssertEqual(result, "Hi.")
    }

    func testCleanupAcceptsOnlyOneLeadingEmptyReasoningBlock() async throws {
        try installModel()
        engine.reply = "<think>\n\n</think>\n\nSend the report."
        let words = try await cleanup().clean("send the report", modelID: model.catalogueID)
        XCTAssertEqual(words, "Send the report.")
        engine.reply = " <think>  </think>\n" + #"{"transcript":"Hi."}"#
        let object = try await cleanup().clean("hi", modelID: model.catalogueID)
        XCTAssertEqual(object, "Hi.")
        for invalid in ["<think>draft</think>Hi", "Hi<think></think>", "<think></think><think></think>Hi", "<think>"] {
            engine.reply = invalid
            await assertThrows(.thinkingAloud(model.displayName)) {
                try await self.cleanup().clean("hi", modelID: self.model.catalogueID)
            }
        }
        engine.reply = "<think>\n</think>"
        await assertThrows(.noUsableAnswer(model.displayName)) {
            try await self.cleanup().clean("hi", modelID: self.model.catalogueID)
        }
    }

    func testOffered_upgradesRespectMemoryAndPreserveExistingSelections() {
        func offered(_ gibibytes: UInt64) -> Set<String> {
            Set(IOSLocalCleanupModels.offered(physicalMemory: gibibytes << 30).map(\.catalogueID))
        }
        let small: Set<String> = [
            "local/post-processing/qwen3.5-0.8b-q4", "local/post-processing/qwen3-0.6b-q4",
            "local/post-processing/smollm2-360m-instruct-q4"
        ]
        let medium = small.union(["local/post-processing/qwen3.5-2b-q4", "local/post-processing/qwen3-1.7b-q4"])
        XCTAssertEqual(offered(4), small)
        XCTAssertEqual(offered(5), medium)
        XCTAssertEqual(offered(7), medium.union(["local/post-processing/smollm3-3b-q4"]))
        XCTAssertEqual(Set(LlamaCppModels.all.map(\.catalogueID)), offered(8))
        XCTAssertEqual(Set(LlamaCppModels.all.map(\.artifact.filename)).count, LlamaCppModels.all.count)
        for entry in LlamaCppModels.all {
            XCTAssertEqual(entry.artifact.sha256.count, 64)
            XCTAssertEqual(entry.revision.count, 40)
            XCTAssertEqual(ModelCatalog.friendlyName(for: entry.catalogueID), entry.displayName)
            XCTAssertEqual(IOSLocalCleanupModels.model(for: entry.catalogueID), entry)
        }
    }

    func testEngineErrors_mapToReasonsThatKeepTheTranscript() {
        func mapped(_ failure: LlamaRuntimeFailure, _ stage: LlamaRuntimeError.Stage) -> IOSLocalCleanupError {
            LlamaRuntimeCleanupEngine.cleanupError(
                LlamaRuntimeError(stage: stage, failure: failure, code: failure.rawValue), name: "M"
            )
        }
        XCTAssertEqual(mapped(.timedOut, .complete), .timedOut("M"))
        XCTAssertEqual(mapped(.aborted, .load), .stopped("M"))
        XCTAssertEqual(mapped(.context, .load), .loadFailed("M"))
        XCTAssertEqual(mapped(.decode, .complete), .runtimeFailed("M", code: 4))
        XCTAssertTrue(IOSLocalCleanupError.timedOut("M").localizedDescription.contains("original transcript"))
    }

    private func assertThrows(
        _ expected: IOSLocalCleanupError, _ body: () async throws -> String, line: UInt = #line
    ) async {
        do {
            _ = try await body()
            XCTFail("Expected \(expected)", line: line)
        } catch {
            XCTAssertEqual(error as? IOSLocalCleanupError, expected, line: line)
        }
    }
}
#endif
