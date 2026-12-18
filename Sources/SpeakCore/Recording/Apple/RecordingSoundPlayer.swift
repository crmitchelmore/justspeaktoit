import AVFoundation
import Foundation
import os.log

/// Plays short UI feedback sounds for recording start/stop.
///
/// Uses `AVAudioPlayer` under the hood. A cue the user imported into `customSounds`
/// replaces the bundled profile's file for that cue.
@MainActor
public final class RecordingSoundPlayer {
  public typealias RecordingSound = RecordingFeedbackSound
  public typealias SoundProfile = RecordingFeedbackProfile

  private let logger = SpeakLogger.logger(category: "RecordingSoundPlayer")

  public var profile: SoundProfile = RecordingFeedbackDefaults.profile {
    didSet {
      if profile != oldValue {
        players.removeAll()
        preload()
      }
    }
  }

  /// The user's own cues; `nil` plays only bundled sounds.
  public var customSounds: CustomRecordingSoundStore? {
    didSet {
      players.removeAll()
      preload()
    }
  }

  private var players: [RecordingSound: (url: URL, player: AVAudioPlayer)] = [:]

  public init() {}

  public init(customSounds: CustomRecordingSoundStore?) {
    self.customSounds = customSounds
  }

  /// Preloads the sound(s) so playback is instant.
  public func preload() {
    _ = player(for: .start)
    _ = player(for: .stop)
  }

  public func play(_ sound: RecordingSound, volume: Float = 1.0) {
    guard let player = player(for: sound) else {
      logger.debug("Recording sound missing for \(sound.rawValue)")
      return
    }

    // Restart from the beginning for reliable feedback.
    player.currentTime = 0
    player.volume = RecordingFeedbackDefaults.gain(for: volume)
    player.prepareToPlay()
    player.play()
  }

  #if os(iOS)
  /// Wait for actual playback, not the nominal file duration. An interrupted
  /// or stalled player must not resume after the input tap has been admitted.
  public func playBeforeCapture(volume: Float) async throws {
    try Task.checkCancellation()
    guard let player = player(for: .start) else { return }
    player.currentTime = 0
    player.volume = RecordingFeedbackDefaults.gain(for: volume)
    guard player.play() else { return }
    defer { player.stop() }
    let deadline = ContinuousClock.now.advanced(by: .seconds(CustomRecordingSoundPolicy.maximumDuration + 0.25))
    while player.isPlaying && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
  }

  public func stopAll() {
    for entry in players.values { entry.player.stop() }
  }
  #endif

  private func player(for sound: RecordingSound) -> AVAudioPlayer? {
    let custom = customSounds?.url(for: sound)
    let bundled = Bundle.main.url(forResource: resourceName(for: sound), withExtension: sound.fileExtension)
    guard let url = custom ?? bundled else { return nil }
    if let existing = players[sound], existing.url == url {
      return existing.player
    }

    do {
      let player = try AVAudioPlayer(contentsOf: url)
      player.numberOfLoops = 0
      player.prepareToPlay()
      players[sound] = (url, player)
      return player
    } catch {
      logger.warning("Failed to init AVAudioPlayer for \(url.lastPathComponent): \(error.localizedDescription)")
      // A custom file that no longer opens falls back to the bundled cue rather than silence.
      guard custom != nil, let bundled, let player = try? AVAudioPlayer(contentsOf: bundled) else { return nil }
      players[sound] = (bundled, player)
      return player
    }
  }

  private func resourceName(for sound: RecordingSound) -> String {
    profile.resourceName(for: sound)
  }
}
