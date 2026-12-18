import Foundation
import SpeakCore

/// What the user asked the `speak` binary to do.
///
/// Parsing is separated from execution so argument handling is testable without
/// a running app or a socket.
public enum CLIInvocation: Equatable {
    case help
    case version
    case mcpServer
    case run(CLIPlan)
}

/// Where `speak say` reads its text. Files and standard input are read by the
/// runner, not the parser, so parsing stays free of I/O.
public enum CLISpeechSource: Equatable {
    case inline(String)
    case file(String)
    case standardInput
}

/// A validated, transport-agnostic description of one CLI command.
public struct CLIPlan: Equatable {
    public var command: AutomationCommand
    public var path: String?
    public var limit: Int?
    public var timeout: TimeInterval?
    public var captureID: String?
    public var sinceID: String?
    public var json: Bool
    public var speechSource: CLISpeechSource?
    public var text: String?
    public var voice: String?
    public var play: Bool?
    public var provider: String?
    public var model: String?
    public var speed: Double?
    public var pitch: Double?
    public var quality: String?
    public var language: String?
    /// `speak config get|set`: see `CommandLineParser+Configuration`.
    public var keys: [String]?, prefix: String?, changes: [String: AnyCodable]?, dryRun: Bool?
    /// `speak listen --source mic|system|both`.
    public var source: String?

    public init(
        command: AutomationCommand,
        path: String? = nil,
        limit: Int? = nil,
        timeout: TimeInterval? = nil,
        json: Bool = false
    ) {
        self.init(command: command, path: path, limit: limit, timeout: timeout, json: json, captureID: nil)
    }

    public init(command: AutomationCommand, path: String? = nil, limit: Int? = nil,
                timeout: TimeInterval? = nil, json: Bool = false, captureID: String?, sinceID: String? = nil) {
        self.captureID = captureID
        self.sinceID = sinceID
        self.command = command
        self.path = path
        self.limit = limit
        self.timeout = timeout
        self.json = json
    }

    /// Builds the wire request. The id is injected so a retry can reuse one and
    /// tests can assert on a fixed value.
    public func request(id: String = UUID().uuidString) -> AutomationRequest {
        self.arguments.request(id: id, command: self.command)
    }
}

public struct CLIUsageError: Error, Equatable {
    public let message: String

    public init(message: String) {
        self.message = message
    }
}

/// Hand-rolled parser for the `speak` grammar.
///
/// Deliberately dependency-free: the CLI must stay a thin binary that ships in
/// the app bundle and via Homebrew without adding packages to the app graph.
public enum CommandLineParser {
    private static let awaitTimeoutHelp =
        "--timeout must be positive and at most \(Int(AutomationLimits.maxAwaitTimeout)) seconds."

    public static let usage = """
    speak — automation CLI for Just Speak To It

    USAGE
      speak capabilities [--json]
      speak transcribe <file> [--dry-run] [--json] [--timeout <seconds>]
      speak await --capture-id <uuid> [--since-id <uuid>] [--timeout <seconds>] [--json]
      speak listen [--source mic|system|both] [--json]
      speak stop [--capture-id <uuid>] [--json]
      speak history [--last <n>] [--metadata-only] [--json]
      speak say [<text>... | -f <file> | -] [-o <file>] [--play] [--json] [--timeout <seconds>]
                [--provider <id>] [--model <id>] [--voice <id|name>]
                [--speed <n>] [--pitch <semitones>] [--quality <q>] [--language <id>]
      speak voices [--provider <id>] [--json]
      speak status [--json]
      speak config get [<key>...] [--prefix <p>] [--json]
      speak config set <key>=<value>... [--dry-run] [--json]
      speak mcp
      speak --help | --version

    COMMANDS
      capabilities Report the running app's commands, audio sources, grants and limits.
      transcribe   Transcribe an audio file with the app's configured provider.
                   --dry-run checks local admission and setup only. No upload or History write.
      await        Await one identified active local Mac capture; never starts recording.
                   \(Self.awaitTimeoutHelp)
      listen       Start a dictation session in the running app.
      stop         Stop the active dictation session and print the transcript.
                   Use --capture-id from listen --json to avoid stopping a replacement.
      history      Print the most recent transcriptions (default \(AutomationLimits.defaultHistoryLimit)).
                   --metadata-only requests ID, date, status, duration and model without text.
      say          Speak text aloud, or save it as audio with -o (.wav, .mp3 or .m4a).
                   Text comes from the arguments, -f <file>, or standard input.
                   Uses the app's Voice settings; each flag overrides one setting
                   for this call only: --provider, --model and --voice pick the
                   voice. --speed, --pitch, --quality (standard|high|highest)
                   and --language tune it. Values are checked against what
                   the voice supports.
                   --voice system selects the on-device voice where available.
                   With no configured voice, say uses that same fallback where
                   available, or fails. Run `speak voices` to see your options.
                   --timeout covers synthesis and playback (default \(Int(AutomationLimits.speechTimeout)) seconds,
                   capped at \(Int(AutomationLimits.maxTimeout)) seconds).
                   -o writes without playing unless --play is given.
      voices       List the providers, voices and models say can use (* = app's voice).
      status       Report whether the app is reachable and dictating.
      config       Read settings (get) or change several at once (set). Values are
                   JSON (true, 1.2, "text") or plain text. set validates every
                   change and applies all or none; --dry-run only validates.
                   Writes need "Allow automation to change settings" in the app.
      mcp          Run a stdio MCP server exposing the same commands as tools.

    NOTES
      All commands talk to the running Just Speak To It app over a \(Self.localTransport),
      so API keys and provider configuration stay in the app. --json prints a
      stable, versioned envelope suitable for scripts and agents.

    EXIT CODES
      0 success   1 command failed   2 usage error   3 app not running
    """

    /// How `speak` reaches the app on this platform, named in the usage text.
    static var localTransport: String {
        #if os(Windows)
        "local named pipe"
        #else
        "local socket"
        #endif
    }

    /// Verbs that map straight onto a command. Table-driven so adding a verb
    /// is data, not another branch.
    private static let verbs: [String: AutomationCommand] = [
        "capabilities": .capabilities,
        "await": .awaitTranscript,
        "listen": .startDictation,
        "stop": .stopDictation,
        "history": .history,
        "status": .status,
        "voices": .listVoices
    ]

    /// Verbs with their own argument grammar.
    private static let customVerbs: [String: ([String]) throws -> CLIPlan] = [
        "transcribe": parseTranscribe,
        "say": parseSay,
        "config": parseConfig
    ]

    public static func parse(_ arguments: [String]) throws -> CLIInvocation {
        var remaining = arguments
        guard let verb = remaining.first else { return .help }
        remaining.removeFirst()

        switch verb {
        case "-h", "--help", "help":
            return .help
        case "-v", "--version", "version":
            return .version
        case "mcp":
            guard remaining.isEmpty else {
                throw CLIUsageError(
                    message: "`speak mcp` takes no options (got \(remaining.joined(separator: " ")))."
                )
            }
            return .mcpServer
        default:
            if let custom = self.customVerbs[verb] { return .run(try custom(remaining)) }
            return .run(try self.parseVerb(verb, arguments: remaining))
        }
    }

    private static func parseVerb(_ verb: String, arguments: [String]) throws -> CLIPlan {
        guard let command = self.verbs[verb] else {
            throw CLIUsageError(message: "Unknown command \"\(verb)\". Run `speak --help`.")
        }
        var plan = CLIPlan(command: command)
        try self.rejectPositional(&plan, arguments: arguments, allowed: self.options[command] ?? [], verb: verb)
        if command == .awaitTranscript, let invalid = plan.request().invalidAwaitArgument {
            throw CLIUsageError(message: self.awaitError(for: invalid))
        }
        if command == .stopDictation, let captureID = plan.captureID {
            guard UUID(uuidString: captureID) != nil else {
                throw CLIUsageError(message: "--capture-id must be a capture UUID.")
            }
            plan.command = .stopCapture
        }
        return plan
    }

    private static func awaitError(for argument: AutomationRequest.AwaitArgument) -> String {
        switch argument {
        case .captureID: "--capture-id is required and must be a capture UUID."
        case .sinceID: "--since-id must be a History UUID."
        case .timeout: self.awaitTimeoutHelp
        }
    }

    private static func parseTranscribe(_ arguments: [String]) throws -> CLIPlan {
        var plan = CLIPlan(command: .transcribeFile)
        let positional = try self.applyOptions(
            &plan,
            arguments: arguments,
            allowed: (self.options[.transcribeFile] ?? []).union([.dryRun])
        )
        guard let file = positional.first else {
            throw CLIUsageError(message: "`speak transcribe` requires an audio file path.")
        }
        guard positional.count == 1 else {
            throw CLIUsageError(
                message: "`speak transcribe` takes exactly one file path (got \(positional.count))."
            )
        }
        plan.path = self.absolutePath(for: file)
        if plan.dryRun == true {
            plan.command = .previewTranscription
            plan.dryRun = nil
        }
        return plan
    }
}

// MARK: - Options

extension CommandLineParser {
    enum Option: String, CaseIterable {
        case json = "--json"
        case timeout = "--timeout"
        case last = "--last"
        case captureID = "--capture-id"
        case sinceID = "--since-id"
        case voice = "--voice"
        case output = "--output"
        case play = "--play"
        case file = "--file"
        case provider = "--provider"
        case model = "--model"
        case speed = "--speed"
        case pitch = "--pitch"
        case quality = "--quality"
        case language = "--language"
        case prefix = "--prefix"
        case dryRun = "--dry-run"
        case metadataOnly = "--metadata-only"
        case source = "--source"

        init?(token: String) {
            switch token {
            case "-o": self = .output
            case "-f": self = .file
            default: self.init(rawValue: token)
            }
        }

        var takesValue: Bool {
            self != .json && self != .play && self != .dryRun && self != .metadataOnly
        }
    }

    private static func rejectPositional(
        _ plan: inout CLIPlan,
        arguments: [String],
        allowed: Set<Option>,
        verb: String
    ) throws {
        let positional = try self.applyOptions(&plan, arguments: arguments, allowed: allowed)
        guard positional.isEmpty else {
            throw CLIUsageError(
                message: "`speak \(verb)` takes no positional arguments (got \"\(positional[0])\")."
            )
        }
    }

    static func apply(option: Option, value: String, to plan: inout CLIPlan) throws {
        switch option {
        case .json, .play, .dryRun, .metadataOnly:
            break
        case .prefix:
            guard !value.isEmpty, value.count <= AutomationLimits.maxIdentifierLength else {
                throw CLIUsageError(message: "--prefix must be 1-\(AutomationLimits.maxIdentifierLength) characters.")
            }
            plan.prefix = value
        case .voice, .output, .file, .provider, .model, .speed, .pitch, .quality, .language:
            try self.applySpeech(option: option, value: value, to: &plan)
        case .timeout:
            guard let seconds = TimeInterval(value), seconds > 0 else {
                throw CLIUsageError(message: "--timeout must be a positive number of seconds.")
            }
            plan.timeout = seconds
        case .captureID:
            plan.captureID = value
        case .sinceID:
            plan.sinceID = value
        case .last:
            try self.applyLast(value, to: &plan)
        case .source:
            try self.applySource(value, to: &plan)
        }
    }

    private static func applyLast(_ value: String, to plan: inout CLIPlan) throws {
        guard let count = Int(value), count >= 1, count <= AutomationLimits.maxHistoryLimit else {
            throw CLIUsageError(
                message: "--last must be between 1 and \(AutomationLimits.maxHistoryLimit)."
            )
        }
        plan.limit = count
    }

    private static func applySource(_ value: String, to plan: inout CLIPlan) throws {
        guard let parsed = AudioCaptureSource(rawValue: value.lowercased()) else {
            let valid = AudioCaptureSource.allCases.map(\.rawValue).joined(separator: ", ")
            throw CLIUsageError(message: "--source must be one of: \(valid) (got \"\(value)\").")
        }
        plan.source = parsed.rawValue
    }

    /// The app resolves paths in its own working directory, so relative paths are
    /// expanded against the caller's cwd before they leave the CLI.
    static func absolutePath(
        for path: String,
        currentDirectory: String = FileManager.default.currentDirectoryPath
    ) -> String {
        #if os(Windows)
        return self.windowsAbsolutePath(
            for: path,
            currentDirectory: currentDirectory,
            homeDirectory: ProcessInfo.processInfo.environment["USERPROFILE"]
        )
        #else
        let expanded = NSString(string: path).expandingTildeInPath
        guard !expanded.hasPrefix("/") else { return expanded }
        return URL(fileURLWithPath: currentDirectory, isDirectory: true)
            .appendingPathComponent(expanded)
            .standardizedFileURL
            .path
        #endif
    }
}
