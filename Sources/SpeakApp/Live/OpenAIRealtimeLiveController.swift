import AVFoundation
import Foundation
import SpeakCore
import os.log

// swiftlint:disable file_length

// MARK: - OpenAI Realtime Live Controller

/// Wraps `OpenAIRealtimeLiveTranscriber` to conform to
/// `LiveTranscriptionController`. Uses the shared macOS capture pattern:
/// captures audio, resamples to PCM16 / 24 kHz, forwards to the WebSocket,
/// and on stop sends `input_audio_buffer.commit` and waits up to the
/// per-model `postStopFinalizeBudget` for the final completed event.
@MainActor
// swiftlint:disable:next type_body_length
final class OpenAIRealtimeLiveController: NSObject, LiveTranscriptionController, ExternalAudioFeedAccepting {
  weak var delegate: LiveTranscriptionSessionDelegate?
  private(set) var isRunning: Bool = false

  private let appSettings: AppSettings
  private let permissionsManager: PermissionsManager
  private let audioDeviceManager: AudioInputDeviceManager
  private let secureStorage: SecureAppStorage
  private var transcriber: OpenAIRealtimeLiveTranscriber?
  private var currentModel: String?
  private var currentLanguage: String?
  private var externalAudioFeed: SystemAudioLiveFeed?
  private var activeInputSession: AudioInputDeviceManager.SessionContext?
  private var audioEngine = AVAudioEngine()
  var runningInput: AVAudioEngine { audioEngine }
  private let logger = SpeakLogger.logger(category: "OpenAIRealtimeLiveController")
  private let audioProcessor = OpenAIRealtimeAudioProcessor(targetSampleRate: 24_000)
  private var hasFinished: Bool = false

  private let targetSampleRate: Double = 24_000
  private var targetFormat: AVAudioFormat?
  private var streamingStartTime: Date?
  /// Map item_id → committed final transcript. OpenAI Realtime emits one
  /// `…completed` event per conversation item; deltas accumulate into
  /// `currentDeltasByItem` until we see `.completed`.
  private var finalsByItem: [String: String] = [:]
  private var itemOrder: [String] = []
  private var currentDeltasByItem: [String: String] = [:]
  /// Item IDs that were completed *before* the user pressed stop. Used to
  /// guard the stop continuation: we only resume on a *new* completion
  /// (i.e. one not in this set) so a stale `.completed` for an earlier
  /// segment doesn't cause us to close the socket before the final
  /// commit-triggered completion arrives.
  private var preStopCompletedItemIDs: Set<String> = []
  private var stopContinuation: CheckedContinuation<Void, Never>?
  private var stopGeneration = LiveTranscriptionStopGeneration()

  init(
    appSettings: AppSettings,
    permissionsManager: PermissionsManager,
    audioDeviceManager: AudioInputDeviceManager,
    secureStorage: SecureAppStorage
  ) {
    self.appSettings = appSettings
    self.permissionsManager = permissionsManager
    self.audioDeviceManager = audioDeviceManager
    self.secureStorage = secureStorage
  }

  func configure(language: String?, model: String) {
    currentModel = model
    currentLanguage = language
    logger.info("Configured OpenAI Realtime with model: \(model)")
  }

  func setExternalAudioFeed(_ feed: SystemAudioLiveFeed?) {
    externalAudioFeed = feed
  }

  // swiftlint:disable:next function_body_length
  func start() async throws {
    try await ensureMicrophonePermissionIfNeeded()
    let apiKey = try await openAIAPIKey()
    await preparePreferredInputIfNeeded()
    resetSessionState()

    do {
      let inputFormat = try prepareInputFormatIfNeeded()
      guard let outputFormat = AVAudioFormat(
        commonFormat: .pcmFormatInt16,
        sampleRate: targetSampleRate,
        channels: 1,
        interleaved: true
      ) else {
        throw OpenAIRealtimeError.encodingFailed
      }
      targetFormat = outputFormat

      let provider = OpenAIRealtimeTranscriptionProvider()
      let modelID = currentModel ?? appSettings.liveTranscriptionModel
      let realtimeName = OpenAIRealtimeTranscriptionProvider.realtimeModelName(from: modelID)
      let newTranscriber = provider.createLiveTranscriber(
        apiKey: apiKey,
        model: realtimeName,
        language: currentLanguage.map(\.localeLanguageCode),
        // OpenAI Realtime's transcription `prompt` is a glossary-style
        // bias — use the AssemblyAI keyterms list as a comma-joined hint.
        // We deliberately do *not* forward the post-processing system prompt
        // here; that's still applied later by PostProcessingManager.
        prompt: trimmedKeytermsPrompt(),
        sampleRate: 24_000
      )
      transcriber = newTranscriber

      newTranscriber.start(
        onEvent: { [weak self, weak newTranscriber] event in
          Task { @MainActor [weak self, weak newTranscriber] in
            guard let self else { return }
            // Cached controllers are reused between recordings, so a message
            // queued by the previous stream can land here after the next
            // recording started. Only the current stream owns this state.
            guard LiveTranscriptionRun.isCurrent(newTranscriber, activeStream: self.transcriber) else { return }
            self.handleEvent(event)
          }
        },
        onError: { [weak self, weak newTranscriber] error in
          Task { @MainActor [weak self, weak newTranscriber] in
            guard let self else { return }
            guard LiveTranscriptionRun.isCurrent(newTranscriber, activeStream: self.transcriber) else { return }
            // NOTE: we no longer drop errors that arrive before isRunning
            // flips true. WebSocket failures during the connecting window
            // (invalid API key, 401, DNS, etc.) used to be swallowed,
            // leaving the user with a session that ran locally but never
            // produced text. Surface them via the delegate.
            self.delegate?.liveTranscriber(self, didFail: error)
          }
        }
      )

      guard let transcriber else { throw OpenAIRealtimeError.encodingFailed }

      // Lost capture audio reaches the owner like a socket failure: once, with
      // the transcript so far left on screen as recovery text.
      audioProcessor.setRunning(true) { [weak self, weak transcriber] error in
        Task { @MainActor [weak self, weak transcriber] in
          guard let self, LiveTranscriptionRun.isCurrent(transcriber, activeStream: self.transcriber) else { return }
          self.delegate?.liveTranscriber(self, didFail: error)
        }
      }
      try await attachAudioInput(inputFormat: inputFormat, outputFormat: outputFormat, transcriber: transcriber)
      isRunning = true
      streamingStartTime = Date()
    } catch {
      await cleanupAfterFailedStart()
      throw error
    }
  }

  private func ensureMicrophonePermissionIfNeeded() async throws {
    guard externalAudioFeed?.source.includesMicrophone != false else { return }
    guard await ensurePermissions() else {
      throw TranscriptionManagerError.microphonePermissionMissing
    }
  }

  private func preparePreferredInputIfNeeded() async {
    guard externalAudioFeed == nil else { return }
    let sessionContext = await audioDeviceManager.beginUsingPreferredInput()
    activeInputSession = sessionContext
    audioEngine = LiveInputEngines.shared.makeEngine()
  }

  private func resetSessionState() {
    transcriber = nil
    targetFormat = nil
    finalsByItem = [:]
    itemOrder = []
    currentDeltasByItem = [:]
    preStopCompletedItemIDs = []
    streamingStartTime = nil
    hasFinished = false
    stopContinuation = nil
    isRunning = false
  }

  private func prepareInputFormatIfNeeded() throws -> AVAudioFormat? {
    guard externalAudioFeed == nil else { return nil }
    let inputNode = audioEngine.inputNode
    inputNode.removeTap(onBus: 0)
    let format = inputNode.outputFormat(forBus: 0)
    guard audioInputFormatIsUsable(format) else {
      throw TranscriptionManagerError.noUsableAudioInput
    }
    return format
  }

  private func attachAudioInput(
    inputFormat: AVAudioFormat?,
    outputFormat: AVAudioFormat,
    transcriber: OpenAIRealtimeLiveTranscriber
  ) async throws {
    let processor = audioProcessor
    let log = logger
    if let externalAudioFeed {
      externalAudioFeed.attach { buffer in
        processor.handleAudioTap(
          buffer,
          inputFormat: buffer.format,
          outputFormat: outputFormat,
          transcriber: transcriber,
          logger: log
        )
      }
      return
    }
    guard let inputFormat else { return }
    let inputNode = audioEngine.inputNode
    try inputNode.installTapSafely(onBus: 0, bufferSize: 1024, format: inputFormat) { buffer, _ in
      processor.handleAudioTap(
        buffer,
        inputFormat: inputFormat,
        outputFormat: outputFormat,
        transcriber: transcriber,
        logger: log
      )
    }
    try await startAudioEngineAfterInputDeviceSettles(audioEngine)
  }

  func stop() async {
    guard isRunning else { return }
    guard !hasFinished else { return }
    hasFinished = true

    if let feed = externalAudioFeed {
      feed.close()
      externalAudioFeed = nil
    } else {
      audioEngine.stop()
      audioEngine.inputNode.removeTap(onBus: 0)
    }
    isRunning = false

    // Snapshot which item ids have already finalised before stop. Any
    // .completed that arrives during the stop wait must be for a *new* item
    // id (the one created by our explicit commit) before we treat it as
    // the trigger to resume early.
    preStopCompletedItemIDs = Set(finalsByItem.keys)

    if let transcriber {
      // 1. Make sure the OpenAI session has acknowledged our config so any
      //    pre-ready buffered audio has somewhere correct to land.
      let sessionReady = await transcriber.awaitSessionReady(timeout: 1.0)
      // 2. Flush local resampler tail into the transcriber (which will send
      //    immediately now that the session is ready, or buffer briefly if
      //    the readiness timeout lapsed).
      audioProcessor.drainConverterTail()
      audioProcessor.flushPendingAudio(to: transcriber)
      // 3. Await all pending audio appends so the server has the full tail.
      await transcriber.waitForPendingSends()
      audioProcessor.setRunning(false)
      await applyLiveStopGrace(appSettings.liveStopGracePeriod)
      // 4. Commit; the commit send is also tracked by pendingSendGroup.
      transcriber.commitInputBuffer()
      // 5. Await the commit send completion before starting the finalize
      //    budget — otherwise the budget can elapse before the server has
      //    even seen our commit.
      await transcriber.waitForPendingSends()

      // 6. Wait for a *new* `.completed` event triggered by our commit, or
      //    the model-specific finalize budget, whichever comes first.
      //    Skip the wait entirely when the session never became ready —
      //    no audio was ever processed and no `.completed` will arrive.
      let budget = appSettings.liveModelCapabilities.postStopFinalizeBudget
      if budget > 0, sessionReady {
        let generation = stopGeneration.begin()
        await withCheckedContinuation { continuation in
          stopContinuation = continuation
          Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(budget))
            guard let self,
              self.stopGeneration.isCurrent(generation),
              let cont = self.stopContinuation
            else { return }
            self.stopContinuation = nil
            cont.resume()
          }
        }
      }

      transcriber.stop()
    } else {
      audioProcessor.setRunning(false)
    }

    let result = buildFinalResult()
    delegate?.liveTranscriber(self, didFinishWith: result)

    await endActiveInputSession()
    transcriber = nil
  }

  // MARK: - Event handling

  private func handleEvent(_ event: OpenAIRealtimeLiveTranscriber.Event) {
    switch event {
    case .sessionCreated:
      logger.info("OpenAI Realtime session created (awaiting config ack)")
    case .sessionReady:
      logger.info("OpenAI Realtime session ready (config applied)")
    case .delta(let text, let itemId):
      let key = itemId.isEmpty ? "_pending" : itemId
      if currentDeltasByItem[key] == nil, finalsByItem[key] == nil {
        itemOrder.append(key)
      }
      currentDeltasByItem[key, default: ""].append(text)
      delegate?.liveTranscriber(self, didUpdatePartial: composedTranscript())
    case .completed(let transcript, let itemId):
      let key = itemId.isEmpty ? "_pending" : itemId
      let isNewItem = !preStopCompletedItemIDs.contains(key)
      if currentDeltasByItem[key] == nil, finalsByItem[key] == nil {
        itemOrder.append(key)
      }
      finalsByItem[key] = transcript
      currentDeltasByItem.removeValue(forKey: key)
      delegate?.liveTranscriber(self, didUpdatePartial: composedTranscript())

      // Resume the stop continuation only on a NEW completion — one that
      // wasn't already final before stop fired. Stale completions for
      // earlier items must not race the final commit.
      if hasFinished, isNewItem, let continuation = stopContinuation {
        stopContinuation = nil
        continuation.resume()
      }
    }
  }

  private func composedTranscript() -> String {
    var pieces: [String] = []
    for key in itemOrder {
      if let final = finalsByItem[key], !final.isEmpty {
        pieces.append(final)
      } else if let delta = currentDeltasByItem[key], !delta.isEmpty {
        pieces.append(delta)
      }
    }
    return pieces.joined(separator: " ")
  }

  // MARK: - Result building

  private func buildFinalResult() -> TranscriptionResult {
    let text = composedTranscript()
    let segments: [TranscriptionSegment] = itemOrder.compactMap { key in
      guard let final = finalsByItem[key], !final.isEmpty else { return nil }
      return TranscriptionSegment(startTime: 0, endTime: 0, text: final)
    }

    let streamingDuration: TimeInterval
    if let startTime = streamingStartTime {
      streamingDuration = Date().timeIntervalSince(startTime)
    } else {
      streamingDuration = 0
    }

    return TranscriptionResult(
      text: text,
      segments: segments,
      confidence: nil,
      duration: streamingDuration,
      modelIdentifier: currentModel ?? "openai/gpt-realtime-whisper-streaming",
      cost: nil,
      rawPayload: nil,
      debugInfo: nil
    )
  }

  // MARK: - Cleanup

  private func cleanupAfterFailedStart() async {
    if let feed = externalAudioFeed {
      feed.close()
      externalAudioFeed = nil
    } else {
      audioEngine.stop()
      audioEngine.inputNode.removeTap(onBus: 0)
    }
    isRunning = false
    audioProcessor.setRunning(false)
    transcriber?.stop()
    transcriber = nil
    targetFormat = nil
    streamingStartTime = nil
    finalsByItem = [:]
    itemOrder = []
    currentDeltasByItem = [:]
    preStopCompletedItemIDs = []
    stopContinuation = nil
    await endActiveInputSession()
  }

  private func endActiveInputSession() async {
    guard let session = activeInputSession else { return }
    activeInputSession = nil
    await audioDeviceManager.endUsingPreferredInput(session: session)
  }

  private func ensurePermissions() async -> Bool {
    // Remote streaming providers only need microphone access; speech recognition
    // permission is exclusive to the on-device Apple transcriber.
    let microphone = await permissionsManager.request(.microphone)
    return microphone.isGranted
  }

  private func trimmedKeytermsPrompt() -> String? {
    let raw = appSettings.assemblyAIKeyterms.trimmingCharacters(in: .whitespacesAndNewlines)
    return raw.isEmpty ? nil : raw
  }

  private func openAIAPIKey() async throws -> String {
    do {
      let apiKey = try await secureStorage.secret(identifier: "openai.apiKey")
      guard !apiKey.isEmpty else { throw OpenAIRealtimeError.missingAPIKey }
      return apiKey
    } catch let error as SecureAppStorageError {
      if case .valueNotFound = error {
        throw OpenAIRealtimeError.missingAPIKey
      }
      throw error
    } catch {
      throw error
    }
  }
}

// MARK: - Audio Processor

/// PCM16 audio resampler that batches frames into ≥50 ms chunks and forwards
/// them to the OpenAI Realtime WebSocket. Uses the same retained-converter
/// pattern as `SharedClientAudioProcessor`; OpenAI's 24 kHz framing stays here.
private final class OpenAIRealtimeAudioProcessor: @unchecked Sendable {
  private let queue = DispatchQueue(label: "com.speak.app.openairealtime.audioProcessing")
  private let copyBufferPool = LivePCMBufferPool(
    maximumBuffers: 4,
    tapBufferSize: 1024,
    label: "openai-realtime"
  )

  private var isRunning: Bool = false
  private let conversion = LivePCM16Conversion()
  private var conversionFailure: LivePCMConversionFailureReport?
  private var framer: LivePCMChunkFramer

  init(targetSampleRate: Int) {
    framer = LivePCMChunkFramer(sampleRate: targetSampleRate)
  }

  /// Starting arms `onConversionFailure` for the run's first conversion failure.
  func setRunning(_ running: Bool, onConversionFailure: (@Sendable (Error) -> Void)? = nil) {
    queue.sync {
      isRunning = running
      conversionFailure = running ? onConversionFailure.map(LivePCMConversionFailureReport.init) : nil
      if !running {
        conversion.reset()
        copyBufferPool.removeAll()
        framer.reset()
      }
    }
  }

  /// Flushes the retained resampler's trailing frames into the framer so
  /// the final flush sends them (issue #849). The converter is finished once
  /// drained, so the cache releases it rather than reusing it.
  func drainConverterTail() {
    queue.sync {
      guard let tail = conversion.drainPCM16() else { return }
      framer.append(tail)
    }
  }

  func flushPendingAudio(to transcriber: OpenAIRealtimeLiveTranscriber) {
    queue.sync {
      for chunk in framer.takeAll() {
        transcriber.sendAudio(chunk)
      }
    }
  }

  func handleAudioTap(
    _ buffer: AVAudioPCMBuffer,
    inputFormat: AVAudioFormat,
    outputFormat: AVAudioFormat,
    transcriber: OpenAIRealtimeLiveTranscriber,
    logger: Logger
  ) {
    guard let copied = copyBufferPool.copy(buffer) else { return }
    queue.async { [weak self] in
      guard let self else { return }
      defer { self.copyBufferPool.recycle(copied) }
      guard self.isRunning else { return }
      self.processAndSendAudio(
        copied, from: inputFormat, to: outputFormat,
        transcriber: transcriber, logger: logger
      )
    }
  }

  private func processAndSendAudio(
    _ buffer: AVAudioPCMBuffer,
    from inputFormat: AVAudioFormat,
    to outputFormat: AVAudioFormat,
    transcriber: OpenAIRealtimeLiveTranscriber,
    logger: Logger
  ) {
    do {
      framer.append(try conversion.pcm16(from: buffer, to: outputFormat))
    } catch {
      guard let report = conversionFailure else { return }
      conversionFailure = nil
      logger.error("Audio conversion failed: \(error.localizedDescription, privacy: .public)")
      report(error)
      return
    }

    for chunk in framer.takeFullChunks() {
      transcriber.sendAudio(chunk)
    }
  }
}
