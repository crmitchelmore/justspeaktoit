import Foundation

extension AssemblyAILiveClient: OpeningAudioLossProviding {
    package var openingAudioDrops: Int { synchronized { run.openingAudioDrops } }
}

extension CartesiaLiveClient: OpeningAudioLossProviding {
    package var openingAudioDrops: Int { lock.withLock { run.openingAudioDrops } }
}

extension ElevenLabsLiveClient: OpeningAudioLossProviding {
    package var openingAudioDrops: Int {
        synchronized { run.openingAudioDrops + preroll.snapshot.droppedChunkCount }
    }
}
