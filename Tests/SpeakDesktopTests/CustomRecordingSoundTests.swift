import Foundation
import SpeakCore
import XCTest

final class CustomRecordingSoundTests: XCTestCase {
    func testValidate_AcceptsShortMonoAndStereoWithinLimits() throws {
        for channels in [1, 2] {
            let facts = CustomRecordingSoundFacts(
                fileExtension: "WAV", byteCount: 40_000, duration: 0.4, channelCount: channels
            )
            XCTAssertNil(try CustomRecordingSoundPolicy.validate(facts, host: .windows))
        }
    }

    func testValidate_AcceptsUpToTheCapWithANoteAboveTheRecommendation() throws {
        let facts = CustomRecordingSoundFacts(fileExtension: "m4a", byteCount: 30_000, duration: 2, channelCount: 2)
        let note = try XCTUnwrap(try CustomRecordingSoundPolicy.validate(facts, host: .apple))
        XCTAssertTrue(note.contains("Under 1 second"), note)
    }

    func testValidate_RejectsEachLimitWithItsOwnError() {
        let cases: [(CustomRecordingSoundFacts, CustomRecordingSoundHost, CustomRecordingSoundError)] = [
            (.init(fileExtension: "mp3", byteCount: 1_000, duration: 0.5, channelCount: 1), .linux,
             .unsupportedFormat(fileExtension: "mp3", host: .linux)),
            (.init(fileExtension: "flac", byteCount: 1_000, duration: 0.5, channelCount: 1), .android,
             .unsupportedFormat(fileExtension: "flac", host: .android)),
            (.init(fileExtension: "wav", byteCount: 0, duration: 0.5, channelCount: 1), .windows, .empty),
            (.init(fileExtension: "wav", byteCount: 1_048_577, duration: 0.5, channelCount: 1), .windows,
             .tooLarge(byteCount: 1_048_577)),
            (.init(fileExtension: "wav", byteCount: 1_000, duration: 0.01, channelCount: 1), .windows,
             .tooShort(duration: 0.01)),
            (.init(fileExtension: "wav", byteCount: 1_000, duration: 2.1, channelCount: 1), .windows,
             .tooLong(duration: 2.1)),
            (.init(fileExtension: "wav", byteCount: 1_000, duration: 0.5, channelCount: 6), .windows,
             .unsupportedChannels(6))
        ]
        for (facts, host, expected) in cases {
            XCTAssertThrowsError(try CustomRecordingSoundPolicy.validate(facts, host: host)) { error in
                XCTAssertEqual(error as? CustomRecordingSoundError, expected)
                XCTAssertFalse(error.localizedDescription.isEmpty)
            }
        }
    }

    func testGuidance_NamesFormatsLimitsAndDeviceLocalStorage() {
        XCTAssertEqual(
            CustomRecordingSoundPolicy.guidance(for: .apple),
            "Use a WAV, AIFF, CAF, M4A or MP3 file up to 2 seconds and 1 MB; under 1 second works best. "
                + "Trim leading silence and normalise the volume first. "
                + "Custom sounds stay on this device and aren't synced."
        )
        XCTAssertEqual(
            CustomRecordingSoundError.tooLong(duration: 3.24).localizedDescription,
            "This sound lasts 3.2 seconds. Keep it to 2 seconds or less so it never delays recording."
        )
    }

    /// Windows, Linux and Android show the guidance from native code; it must not drift from SpeakCore.
    func testNativeGuidance_MatchesTheSharedPolicy() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let sources: [(String, CustomRecordingSoundHost)] = [
            ("Sources/CLinuxSupport/LinuxWindowConfiguration.c", .linux),
            ("Sources/CWindowsSupport/WindowsConfiguration.cpp", .windows),
            ("android/app/src/main/java/com/justspeaktoit/android/settings/CustomRecordingSounds.kt", .android)
        ]
        for (path, host) in sources {
            let source = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
            // Join adjacent C string literals and Kotlin concatenations.
            let joined = source.replacingOccurrences(
                of: #""\s*(\+\s*)?L?""#, with: "", options: .regularExpression
            )
            XCTAssertTrue(joined.contains(CustomRecordingSoundPolicy.guidance(for: host)), path)
        }
    }

    func testWAVInspector_MeasuresDurationAndChannels() throws {
        let facts = try RecordingSoundWAVInspector.facts(of: Self.wav(frames: 24_000, channels: 2, rate: 48_000))
        XCTAssertEqual(facts.duration, 0.5, accuracy: 0.000_1)
        XCTAssertEqual(facts.channelCount, 2)
        XCTAssertEqual(facts.fileExtension, "wav")
    }

    func testWAVInspector_RejectsNonWAVAndCompressedWAV() {
        XCTAssertThrowsError(try RecordingSoundWAVInspector.facts(of: Data("ID3 not a wave".utf8)))
        XCTAssertThrowsError(try RecordingSoundWAVInspector.facts(of: Self.wav(frames: 10, channels: 1, format: 2)))
    }

    func testStore_CopiesReplacesAndResetsWithoutTouchingTheOriginal() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("My chime!.wav")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Self.wav(frames: 100, channels: 1).write(to: source)

        let store = CustomRecordingSoundStore(directory: directory.appendingPathComponent("RecordingSounds"))
        let first = try store.install(source, for: .start)
        XCTAssertNotEqual(first, source)
        XCTAssertEqual(store.displayName(for: .start), "My chime_.wav")
        let second = try store.install(source, for: .start)
        XCTAssertNotEqual(first, second, "A new import must get a new URL so players reload it.")
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.path))

        let reopened = CustomRecordingSoundStore(directory: store.directory)
        XCTAssertEqual(reopened.url(for: .start)?.lastPathComponent, second.lastPathComponent)
        XCTAssertNil(reopened.url(for: .stop))

        reopened.reset(.start)
        XCTAssertNil(reopened.url(for: .start))
        XCTAssertFalse(FileManager.default.fileExists(atPath: second.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
    }

    static func wav(frames: Int, channels: Int, rate: Int = 48_000, format: UInt16 = 1) -> Data {
        let blockAlign = channels * 2
        let dataSize = frames * blockAlign
        var data = Data("RIFF".utf8)
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        append(UInt32(36 + dataSize))
        data.append(contentsOf: Array("WAVEfmt ".utf8))
        append(UInt32(16))
        append(format)
        append(UInt16(channels))
        append(UInt32(rate))
        append(UInt32(rate * blockAlign))
        append(UInt16(blockAlign))
        append(UInt16(16))
        data.append(contentsOf: Array("data".utf8))
        append(UInt32(dataSize))
        data.append(Data(count: dataSize))
        return data
    }
}
