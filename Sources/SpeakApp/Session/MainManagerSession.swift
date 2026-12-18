import SpeakCore
import Foundation

enum SessionTriggerSource: Equatable {
  case hold
  case doubleTap
  case singleTap
  case uiButton
  case silenceDetection
  /// Started or stopped by hands-free dictation's voice-activity detector.
  case handsFree
  /// Started or stopped by an automation surface (Shortcuts / App Intents,
  /// the `speak` CLI, or the bundled MCP server).
  case automation

  var historyGesture: HistoryTrigger.HotKeyGesture {
    switch self {
    case .hold:
      return .hold
    case .doubleTap:
      return .doubleTap
    case .singleTap:
      return .singleTap
    case .uiButton:
      return .uiButton
    case .silenceDetection, .handsFree:
      return .uiButton  // Treat as UI-initiated for history purposes
    case .automation:
      return .automation  // Shortcuts / App Intents, kept distinct in history
    }
  }
}

/// When the "Getting ready" HUD is presented relative to the capture start
/// (#611). The panel renders on the main run loop, and the recorder start used
/// to queue behind that render. It is shown up front only when the start has
/// a slow live-input build (100-300 ms) to cover; otherwise it is presented
/// once the recorder start is in flight, so the two overlap.
enum StartingHUDTiming {
  static func presentsBeforeInputBuild(buildsInputNode: Bool, hasPrimedInput: Bool) -> Bool {
    buildsInputNode && !hasPrimedInput
  }
}

/// Wall-clock identity plus an optional monotonic hotkey checkpoint. UI and
/// programmatic starts deliberately omit the monotonic value so they never
/// enter the hotkey-to-capture percentile cohort.
struct SessionTriggerTiming: Equatable {
  let occurredAt: Date
  let hotKeyUptime: TimeInterval?
  /// Key-down of the press that became the gesture (a double tap's first
  /// press). Reported alongside, never instead of, the recognition-based
  /// `hotKeyUptime` cohort.
  var keyDownUptime: TimeInterval?

  static func recognisedHotKey(
    occurredAt: Date = Date(),
    uptime: TimeInterval = ProcessInfo.processInfo.systemUptime,
    keyDownUptime: TimeInterval? = nil
  ) -> SessionTriggerTiming {
    SessionTriggerTiming(occurredAt: occurredAt, hotKeyUptime: uptime, keyDownUptime: keyDownUptime)
  }

  static func nonHotKey(occurredAt: Date = Date()) -> SessionTriggerTiming {
    SessionTriggerTiming(occurredAt: occurredAt, hotKeyUptime: nil)
  }

  /// Key-down → `uptime`, when the trigger was a hotkey press.
  func keyDownMilliseconds(to uptime: TimeInterval?) -> Int? {
    guard let start = keyDownUptime, let uptime else { return nil }
    let interval = uptime - start
    guard interval >= 0 else { return nil }
    return Int((interval * 1000).rounded())
  }

  func milliseconds(to uptime: TimeInterval?) -> Int? {
    guard let start = self.hotKeyUptime, let uptime else { return nil }
    let interval = uptime - start
    guard interval >= 0 else { return nil }
    return Int((interval * 1000).rounded())
  }
}

final class ActiveSession {
  /// Only a newly started microphone dictation can satisfy a named automation wait.
  var isLocalAutomationCapture = false

  let id = UUID()
  let gesture: HistoryTrigger.HotKeyGesture
  /// What started this session. History only records the gesture, but the
  /// runtime needs the exact source: hands-free captures own their own stop
  /// rules, so level-based auto-stop must keep away from them.
  let trigger: SessionTriggerSource
  let captureSource: AudioCaptureSource
  let hotKeyDescription: String
  var recordingSummary: RecordingSummary?
  var transcriptionResult: TranscriptionResult?
  /// Bound only after this dictation's live startup succeeds while still current.
  var liveTranscriptSessionID: LiveTranscriptSessionID?
  private var failedLiveTranscript: String?

  enum FailureTranscriptPolicy: Equatable {
    case retainOwned
    case discard
  }

  /// Freeze raw text before cancellation resets the shared display. A failed
  /// partial is not a completed provider result and supplies no invented metadata.
  func retainFailedLiveTranscript(
    _ snapshot: LiveTranscriptSnapshot,
    policy: FailureTranscriptPolicy,
    mayTearDownCapture: Bool
  ) {
    guard policy == .retainOwned else { failedLiveTranscript = nil; return }
    guard mayTearDownCapture, transcriptionResult == nil,
      let liveTranscriptSessionID, snapshot.sessionID == liveTranscriptSessionID,
      !snapshot.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
    failedLiveTranscript = snapshot.text
  }
  var postProcessingOutcome: PostProcessingOutcome?
  var events: [HistoryEvent] = []
  var errors: [HistoryError] = []
  var networkExchanges: [HistoryNetworkExchange] = []
  var modelsUsed: Set<String> = []  // Deprecated: kept for backwards compatibility
  var modelUsages: [ModelUsage] = []
  var totalCost: Decimal = 0
  var costBreakdown: ChatCostBreakdown?
  var recordingStarted: Date
  var recordingEnded: Date?
  /// Latency checkpoints (issue #611): when the recorder actually began
  /// capturing, when the first live partial arrived, when the first character
  /// reached the target app, and when the user requested stop.
  var captureStarted: Date?
  var captureStartedUptime: TimeInterval?
  /// How long the recorder's `record()` took to prove capture (#611).
  var recorderOpenMilliseconds: Int?
  var firstPartialReceived: Date?
  var firstInsertion: Date?
  var stopRequested: Date?
  var transcriptionStarted: Date?
  var transcriptionEnded: Date?
  var postProcessingStarted: Date?
  var postProcessingEnded: Date?
  var outputDelivered: Date?
  var localDelivery: LocalDeliveryEvidence?
  var openingAudioDrops: Int?
  var outputMethod: HistoryTrigger.OutputMethod = .none
  var destination: String?
  var personalCorrections: PersonalLexiconHistorySummary?
  var lexiconContext: PersonalLexiconContext = .empty
  var diagnosticContext: HistoryDiagnosticContext?
  var outputTarget: TextOutputTarget?

  private let triggerTiming: SessionTriggerTiming

  var captureStartMilliseconds: Int? {
    self.triggerTiming.milliseconds(to: self.captureStartedUptime)
  }

  /// Key-down → capture start; nil unless a hotkey press started the session.
  var keyDownToCaptureMilliseconds: Int? {
    self.triggerTiming.keyDownMilliseconds(to: self.captureStartedUptime)
  }

  /// Key-down → `uptime`; nil unless a hotkey press started the session.
  func millisecondsSinceKeyDown(to uptime: TimeInterval) -> Int? {
    self.triggerTiming.keyDownMilliseconds(to: uptime)
  }

  /// - Parameter triggerTiming: wall time for history plus a monotonic uptime
  ///   only when a recognised hotkey initiated this session.
  init(
    gesture: HistoryTrigger.HotKeyGesture,
    hotKeyDescription: String,
    trigger: SessionTriggerSource = .uiButton,
    captureSource: AudioCaptureSource = .mic,
    triggerTiming: SessionTriggerTiming = .nonHotKey()
  ) {
    self.gesture = gesture
    self.trigger = trigger
    self.captureSource = captureSource
    self.hotKeyDescription = hotKeyDescription
    self.triggerTiming = triggerTiming
    self.recordingStarted = triggerTiming.occurredAt
  }

  func recordCostFragment(_ fragment: ChatCostBreakdown) {
    totalCost += fragment.totalCost
    costBreakdown = ChatCostBreakdown(
      inputTokens: (costBreakdown?.inputTokens ?? 0) + fragment.inputTokens,
      outputTokens: (costBreakdown?.outputTokens ?? 0) + fragment.outputTokens,
      totalCost: totalCost,
      currency: fragment.currency
    )
  }

  /// Latency intervals derived from this session's checkpoints (issue #611).
  private var latencyMetrics: SessionLatencyMetrics {
    SessionLatencyMetrics(
      captureStartMs: self.captureStartMilliseconds,
      firstPartialMs: SessionLatencyMetrics.milliseconds(
        from: self.captureStarted, to: self.firstPartialReceived
      ),
      firstInsertMs: SessionLatencyMetrics.milliseconds(
        from: self.captureStarted, to: self.firstInsertion ?? self.outputDelivered
      ),
      stopToFinalMs: SessionLatencyMetrics.milliseconds(
        from: self.stopRequested, to: self.outputDelivered
      )
    )
  }

  private var historyCost: HistoryCost? {
    guard totalCost > 0, let breakdown = costBreakdown else { return nil }
    return HistoryCost(total: totalCost, currency: breakdown.currency, breakdown: breakdown)
  }

  func buildHistoryItem(finalText: String?, source: HistoryItemSource? = nil) -> HistoryItem {
    let trigger = HistoryTrigger(
      gesture: gesture,
      hotKeyDescription: hotKeyDescription,
      outputMethod: outputMethod,
      destinationApplication: destination
    )
    let timestamps = PhaseTimestamps(
      recordingStarted: recordingStarted,
      recordingEnded: recordingEnded,
      transcriptionStarted: transcriptionStarted,
      transcriptionEnded: transcriptionEnded,
      postProcessingStarted: postProcessingStarted,
      postProcessingEnded: postProcessingEnded,
      outputDelivered: outputDelivered
    )
    let latency = self.latencyMetrics
    var item = HistoryItem(
      id: id,
      createdAt: recordingStarted,
      updatedAt: Date(),
      modelsUsed: Array(modelsUsed),
      modelUsages: modelUsages,
      rawTranscription: transcriptionResult?.text ?? failedLiveTranscript,
      postProcessedTranscription: postProcessingOutcome?.processed,
      recordingDuration: recordingSummary?.duration ?? 0,
      cost: historyCost,
      audioFileURL: recordingSummary?.url,
      networkExchanges: networkExchanges,
      events: events,
      phaseTimestamps: timestamps,
      trigger: trigger,
      personalCorrections: personalCorrections,
      errors: errors,
      source: source,
      postProcessingPrompt: postProcessingOutcome?.promptPayload,
      diagnosticContext: diagnosticContext,
      latency: latency.hasAnyInterval ? latency : nil
    )
    item.captureSource = captureSource
    item.localDelivery = localDelivery
    item.openingAudioDrops = openingAudioDrops
    return item
  }
}
