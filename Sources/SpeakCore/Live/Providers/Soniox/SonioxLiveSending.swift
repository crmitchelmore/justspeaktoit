import Foundation

extension SonioxLiveClient {

    private enum Payload: Sendable { case config, audio(Int), finalize, endOfStream }

    /// Exactly one send is in flight. The configuration frame needs only the
    /// open socket; audio and the end-of-stream frame follow behind it.
    func pump(_ active: SonioxLiveRun) {
        guard isCurrent(active), !active.sending, active.didOpen,
              let connection = active.connection, let next = active.outgoing.first else { return }
        let message: StreamingWebSocketMessage
        let payload: Payload
        switch next {
        case .config(let json):
            message = .text(json)
            payload = .config
        case .audio(let data):
            guard active.configWrite == .sent else { return }
            message = .binary(data)
            payload = .audio(data.count)
            active.queuedAudioBytes -= data.count
            active.queuedAudioFrames -= 1
        case .finalize:
            guard active.configWrite == .sent else { return }
            message = .text(Self.finalizeJSON)
            payload = .finalize
        case .endOfStream:
            guard active.configWrite == .sent else { return }
            // Soniox ends a stream only on an empty *text* frame; an empty
            // binary frame is an empty audio chunk and never yields `finished`.
            message = .text("")
            payload = .endOfStream
            // The receive callback may run before the send completion. Mark
            // hand-off now; `finished` remains the success authority.
            active.endOfStreamSent = true
        }
        active.outgoing.removeFirst()
        active.sending = true
        active.sendID += 1
        let sendID = active.sendID
        connection.send(message) { [weak self, weak active] error in
            guard let self, let active else { return }
            self.synchronized { self.completeSend(error, payload: payload, sendID: sendID, active: active) }
        }
        // A finish is bounded by its own deadline, which returns what it has.
        after(sendTimeout, active) { client, active in
            if active.sending, active.sendID == sendID, active.phase != .finishing {
                client.fail(client.stalledError, active)
            }
        }
    }

    private func completeSend(_ error: Error?, payload: Payload, sendID: UInt64, active: SonioxLiveRun) {
        guard isCurrent(active), active.sending, active.sendID == sendID else { return }
        active.sending = false
        if case .audio(let bytes) = payload { active.budget.release(bytes) }
        // A spurious ENOTCONN on a send is ignored, as it always has been: the
        // receive side decides whether the socket is really gone.
        if let error, !WebSocketErrorFilter.isSpuriousDisconnect(error) {
            if case .config = payload {
                active.configWrite = .failed
                // A post-open rejection may be queued before this write failed.
                after(sendTimeout, active) { client, active in
                    if active.configWrite == .failed { client.fail(SonioxStreamingError.connectionFailed, active) }
                }
            } else {
                fail(mapTransportError(error), active)
            }
            return
        }
        if case .config = payload { active.configWrite = .sent }
        pump(active)
    }
}
