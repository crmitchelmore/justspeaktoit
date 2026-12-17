import Foundation

/// The user's own start/stop cues, copied into app storage so the original
/// file can move or vanish. Files live only on this device: they are never
/// written to settings, so sync, configuration export and backups don't carry them.
///
/// Each cue is one file named `<cue>--<uuid>--<original name>`; a new import
/// gets a fresh name, so players caching by URL reload it.
public final class CustomRecordingSoundStore: @unchecked Sendable {
    /// Posted on the calling thread after a cue is installed or reset; `object` is the store.
    public static let didChange = Notification.Name("CustomRecordingSoundStore.didChange")

    public let directory: URL
    private let lock = NSLock()
    private var current: [RecordingFeedbackSound: URL] = [:]

    public init(directory: URL) {
        self.directory = directory
        current = Self.scan(directory)
    }

    /// `<Application Support>/<appFolder>/RecordingSounds`.
    public static func applicationSupport(appFolder: String) -> CustomRecordingSoundStore {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return CustomRecordingSoundStore(
            directory: base.appendingPathComponent(appFolder, isDirectory: true)
                .appendingPathComponent("RecordingSounds", isDirectory: true)
        )
    }

    public func url(for sound: RecordingFeedbackSound) -> URL? {
        lock.withLock { current[sound] }
    }

    public var overrides: [RecordingFeedbackSound: URL] {
        lock.withLock { current }
    }

    /// The name the user chose, for "Custom: chime.wav".
    public func displayName(for sound: RecordingFeedbackSound) -> String? {
        url(for: sound).map { Self.originalName(of: $0.lastPathComponent) ?? $0.lastPathComponent }
    }

    /// Copies an already validated `source` in as `sound`'s cue and removes the previous one.
    @discardableResult
    public func install(_ source: URL, for sound: RecordingFeedbackSound) throws -> URL {
        let manager = FileManager.default
        do {
            try manager.createDirectory(at: directory, withIntermediateDirectories: true)
            let name = "\(sound.rawValue)--\(UUID().uuidString)--\(Self.sanitised(source.lastPathComponent))"
            let destination = directory.appendingPathComponent(name)
            let partial = directory.appendingPathComponent(".\(name).partial")
            try? manager.removeItem(at: partial)
            try manager.copyItem(at: source, to: partial)
            try manager.moveItem(at: partial, to: destination)
            let previous = lock.withLock {
                defer { current[sound] = destination }
                return current[sound]
            }
            if let previous, previous != destination { try? manager.removeItem(at: previous) }
            notify()
            return destination
        } catch {
            throw CustomRecordingSoundError.storage(error.localizedDescription)
        }
    }

    /// Returns `sound` to the bundled profile.
    public func reset(_ sound: RecordingFeedbackSound) {
        let previous = lock.withLock { current.removeValue(forKey: sound) }
        guard let previous else { return }
        try? FileManager.default.removeItem(at: previous)
        notify()
    }

    private func notify() {
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    private static func scan(_ directory: URL) -> [RecordingFeedbackSound: URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        var found: [RecordingFeedbackSound: URL] = [:]
        for name in names.sorted() where !name.hasPrefix(".") {
            let sound = RecordingFeedbackSound.allCases.first { name.hasPrefix("\($0.rawValue)--") }
            guard let sound else { continue }
            let url = directory.appendingPathComponent(name)
            // An interrupted replace can leave two; keep one and drop the other.
            if let kept = found[sound] { try? FileManager.default.removeItem(at: kept) }
            found[sound] = url
        }
        return found
    }

    static func originalName(of storedName: String) -> String? {
        let parts = storedName.components(separatedBy: "--")
        guard parts.count >= 3 else { return nil }
        return parts.dropFirst(2).joined(separator: "--")
    }

    static func sanitised(_ name: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " ._-()"))
        let scalars = name.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        let cleaned = String(scalars).trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        let ext = (name as NSString).pathExtension.lowercased()
        let stem = String((cleaned as NSString).deletingPathExtension.prefix(60))
        let safeStem = stem.isEmpty ? "sound" : stem
        return ext.isEmpty ? safeStem : "\(safeStem).\(ext)"
    }
}
