import Foundation
import XCTest

/// A repository file for tests that read sources or fixtures. Cross-built test bundles run
/// where the compile-time `#filePath` does not exist (the Mac-built Windows run), so this
/// also tries the working directory and its parents, and skips when the file is not
/// shipped with the tests.
func repositoryFile(_ relativePath: String, sourceFile: String = #filePath) throws -> URL {
    var candidates = [URL(fileURLWithPath: sourceFile).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()]
    var directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
    for _ in 0..<6 {
        candidates.append(directory)
        directory = directory.deletingLastPathComponent()
    }
    for root in candidates {
        let url = root.appendingPathComponent(relativePath)
        if FileManager.default.fileExists(atPath: url.path) { return url }
    }
    throw XCTSkip("\(relativePath) is not available where these tests run; the source checkout runs them.")
}
