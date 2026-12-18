import SpeakCore
@preconcurrency import AVFoundation
import Foundation
import Speech
import os.log

final class AppleSpeechAnalyzerLiveController: LiveTranscriptionController {
  weak var delegate: LiveTranscriptionSessionDelegate?
  private(set) var isRunning = false

  private let permissionsManager: PermissionsManager
  private let appSettings: AppSettings
  private let audioDeviceManager: AudioInputDeviceManager
  private var audioEngine = AVAudioEngine()
  var runningInput: AVAudioEngine { audioEngine }
  private var analyzerSession: Any?
  /// Identity of the analyzer run currently allowed to publish transcript text.
  /// See `LiveTranscriptionRun.Token`: the update handler is an argument to the
  /// session's initialiser, so it cannot capture the session it belongs to.
  private var activeRun: LiveTranscriptionRun.Token?
  private var audioConverter: Any?
  private var activePrimedInput: PrimedLiveInput?
  private var activeInputSession: AudioInputDeviceManager.SessionContext?
  private var currentLanguage: String?
  private var currentModel: String = AppleLocalModels.speechTranscriberModelID
  private var latestUpdate = LiveTranscriptionUpdate(text: "")

  init(
    permissionsManager: PermissionsManager,
    appSettings: AppSettings,
    audioDeviceManager: AudioInputDeviceManager
  ) {
    self.permissionsManager = permissionsManager
    self.appSettings = appSettings
    self.audioDeviceManager = audioDeviceManager
  }

  func configure(language: String?, model: String) {
    currentLanguage = language
    if AppleLocalModels.isSpeechAnalyzerModel(model) {
      currentModel = model
    }
  }

  func start() async throws {
    try await start(preRollBuffers: [])
  }

  func start(preRollBuffers: [AVAudioPCMBuffer], primedInput: PrimedLiveInput? = nil) async throws {
    guard await ensurePermissions() else {
      throw TranscriptionManagerError.permissionsMissing
    }
    guard #available(macOS 26.0, *) else {
      throw AppleLocalModelError.speechTranscriberUnavailable
    }

    let inputSession = await audioDeviceManager.beginUsingPreferredInput()
    audioEngine = LiveInputEngines.shared.makeEngine(preservingAdoptedTap: primedInput != nil)
    activePrimedInput = primedInput?.captures(using: audioEngine) == true ? primedInput : nil
    do {
      try await startSpeechAnalyzer(preRollBuffers: preRollBuffers)
      activeInputSession = inputSession
      latestUpdate = LiveTranscriptionUpdate(text: "")
      isRunning = true
    } catch {
      activePrimedInput?.stopConsuming()
      activePrimedInput = nil
      audioEngine.stop()
      audioEngine.inputNode.removeTap(onBus: 0)
      // The legacy Apple Speech fallback starts beside the running recorder;
      // give it this engine's already-built input node rather than letting it
      // build one there, which brings the Bluetooth start stall back.
      LiveInputEngines.shared.restore(audioEngine)
      await audioDeviceManager.endUsingPreferredInput(session: inputSession)
      throw error
    }
  }

  @available(macOS 26.0, *)
  // swiftlint:disable:next function_body_length
  private func startSpeechAnalyzer(preRollBuffers: [AVAudioPCMBuffer]) async throws {
    // Published before the session exists so the handler can never observe a
    // window in which this run is not yet the active one. The handler hops to
    // the main actor through an unstructured Task, so an update produced by the
    // previous recording can land after `stop()` has returned — and this
    // controller instance is reused across recordings, so it would repaint the
    // next recording's transcript (issue #668).
    let run = LiveTranscriptionRun.Token()
    activeRun = run
    let localeIdentifier = currentLanguage ?? appSettings.resolvedPreferredLocaleIdentifier
    let engine = AppleSpeechAnalyzerEngine(modelID: currentModel)
    // Set the analyzer up off this path while the microphone starts, as legacy
    // Apple Speech does with its recognition request (#614). Buffers captured
    // meanwhile wait in `relay` and reach the analyzer in order once it runs.
    let sessionTask = Task {
      try await AppleSpeechAnalyzerLiveSession(
        localeIdentifier: localeIdentifier,
        engine: engine
      ) { [weak self, weak run] update in
        Task { @MainActor [weak self, weak run] in
          guard let self,
            LiveTranscriptionRun.isCurrent(run, activeStream: self.activeRun)
          else { return }
          self.latestUpdate = LiveTranscriptionUpdate(
            text: update.text,
            isFinal: update.isFinal,
            confidence: update.confidence
          )
          self.delegate?.liveTranscriber(self, didUpdateWith: self.latestUpdate)
          self.delegate?.liveTranscriber(self, didUpdatePartial: update.text)
        }
      }
    }

    let inputNode = audioEngine.inputNode
    if activePrimedInput == nil {
      inputNode.removeTap(onBus: 0)
    }
    let inputFormat = inputNode.outputFormat(forBus: 0)
    guard audioInputFormatIsUsable(inputFormat) else {
      activeRun = nil
      await Self.discard(sessionTask)
      throw TranscriptionManagerError.noUsableAudioInput
    }
    let relay = LiveAudioRelay<AVAudioPCMBuffer>()
    do {
      let sendAudio: (AVAudioPCMBuffer) -> Void = { buffer in
        guard buffer.format.sampleRate == inputFormat.sampleRate,
          buffer.format.channelCount == inputFormat.channelCount else { return }
        relay.send(buffer)
      }
      let retainedTap = activePrimedInput?.startConsuming(
        preRollBuffers: preRollBuffers, inputFormat: inputFormat, using: sendAudio
      ) == true
      if !retainedTap {
        if activePrimedInput != nil {
          SpeakLogger.logger(category: "AudioInput").warning(
            "Primer tap format changed; replacing it with the current analyzer input format"
          )
          activePrimedInput?.stopConsuming()
          activePrimedInput = nil
          inputNode.removeTap(onBus: 0)
        }
        for buffer in preRollBuffers { sendAudio(buffer) }
        // ~21 ms at 48 kHz, as the legacy Apple Speech path, so the first words are not held for 85 ms.
        try inputNode.installTapSafely(onBus: 0, bufferSize: 1024, format: inputFormat) { buffer, _ in
          sendAudio(buffer)
        }
      }
      try await startAudioEngineAfterInputDeviceSettles(audioEngine)
      let session = try await sessionTask.value
      let converter = try AppleSpeechAudioConverter(
        sourceFormat: inputFormat,
        targetFormat: session.audioFormat
      )
      relay.attach { buffer in
        guard let converted = converter.convert(buffer) else { return }
        session.send(converted)
      }
      if relay.droppedCount > 0 {
        SpeakLogger.logger(category: "AudioInput").warning(
          "SpeechAnalyzer setup outlasted the start buffer; dropped \(relay.droppedCount) buffers"
        )
      }
      analyzerSession = session
      audioConverter = converter
    } catch {
      activeRun = nil
      relay.close()
      audioEngine.stop()
      inputNode.removeTap(onBus: 0)
      await Self.discard(sessionTask)
      throw error
    }
  }

  /// Cancels a session that is still being set up, or tears down one that is ready.
  @available(macOS 26.0, *)
  private static func discard(_ sessionTask: Task<AppleSpeechAnalyzerLiveSession, Error>) async {
    sessionTask.cancel()
    if let session = try? await sessionTask.value {
      await session.cancel()
    }
  }

  func stop() async {
    guard isRunning else { return }
    activePrimedInput?.stopConsuming()
    activePrimedInput = nil
    audioEngine.stop()
    audioEngine.inputNode.removeTap(onBus: 0)
    isRunning = false

    // Retired after `finish()` so a final flush the analyzer emits through the
    // update handler still counts towards this recording's result.
    defer {
      activeRun = nil
      analyzerSession = nil
      audioConverter = nil
    }

    if #available(macOS 26.0, *),
      let session = analyzerSession as? AppleSpeechAnalyzerLiveSession {
      do {
        let result = try await session.finish()
        delegate?.liveTranscriber(self, didFinishWith: result)
      } catch {
        delegate?.liveTranscriber(self, didFail: error)
      }
    } else {
      delegate?.liveTranscriber(
        self,
        didFinishWith: TranscriptionResult(
          text: latestUpdate.text,
          segments: [],
          confidence: latestUpdate.confidence,
          duration: 0,
          modelIdentifier: currentModel,
          cost: nil,
          rawPayload: nil,
          debugInfo: nil
        )
      )
    }

    await endActiveInputSession()
  }

  private func ensurePermissions() async -> Bool {
    let microphone = await permissionsManager.ensureGranted(.microphone)
    let speech = await permissionsManager.ensureGranted(.speechRecognition)
    return microphone.isGranted && speech.isGranted
  }

  private func endActiveInputSession() async {
    guard let activeInputSession else { return }
    self.activeInputSession = nil
    await audioDeviceManager.endUsingPreferredInput(session: activeInputSession)
  }
}
