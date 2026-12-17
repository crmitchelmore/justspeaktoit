import Network
import XCTest

@testable import SpeakApp
@testable import SpeakCore

/// Drives the shipping `MacConnection` client against the shipping
/// `TransportServer` over a loopback socket.
///
/// Codable-only tests cannot see a framing mismatch: before issue #688 the two
/// sides agreed on every message shape and still could not exchange one byte,
/// because the phone spoke WebSocket and the Mac read a hand-rolled length
/// prefix. These tests connect the real endpoints, so that failure mode is
/// visible in CI.
///
/// The listener binds loopback with Bonjour and peer-to-peer switched off: the
/// tests need a socket, not the local network. A listener that never becomes
/// ready fails with its state so CI cannot silently skip a transport regression.
@MainActor
final class TransportLoopbackTests: XCTestCase {
    var server: TransportServer?
    /// Every key `PairingManager` keeps, restored after each test.
    private let pairingKeys = [
        "speakTransportPairingCode", "speakTransportPairedDevices", "speakTransportDeviceCredentials"
    ]
    private var savedValues: [String: Any] = [:]

    override func setUp() {
        super.setUp()
        let defaults = UserDefaults.standard
        for key in self.pairingKeys {
            self.savedValues[key] = defaults.object(forKey: key)
            defaults.removeObject(forKey: key)
        }
        // Also clears the in-memory attempt limiter, so one test's wrong codes
        // cannot lock out the next.
        _ = PairingManager.shared.regeneratePairingCode()
    }

    override func tearDown() {
        self.server?.stop()
        self.server = nil

        let defaults = UserDefaults.standard
        for key in self.pairingKeys {
            if let value = self.savedValues[key] {
                defaults.set(value, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
        }
        super.tearDown()
    }

    // MARK: - Happy path

    func testPairedDevice_authenticatesAndDeliversATranscript() async throws {
        let endpoint = try await self.startServer()
        let server = try XCTUnwrap(self.server)

        let delivery = self.expectation(description: "The Mac receives the transcript")
        let inbox = TranscriptInbox()
        server.onTranscriptReceived = { sessionId, text in
            inbox.record(sessionId: sessionId, text: text)
            delivery.fulfill()
        }

        let client = MacConnection()
        await client.connect(to: endpoint, named: "Test Mac", pairingCode: PairingManager.shared.pairingCode)

        XCTAssertEqual(client.state, .connected, "Authentication must succeed over the shared framing")
        XCTAssertEqual(client.connectedMacName, "Test Mac")

        try await client.sendSessionStart(sessionId: "session-1", model: "test-model")
        try await client.sendTranscript(sessionId: "session-1", text: "Hello Mac", isFinal: true)

        await self.fulfillment(of: [delivery], timeout: 5)
        XCTAssertEqual(inbox.text, "Hello Mac")
        XCTAssertEqual(inbox.sessionId, "session-1")
        // Auth sends its result before registering the device; the delivered
        // transcript, handled after it on the same connection, is the barrier.
        XCTAssertEqual(server.connectedDevices.count, 1, "The Mac must list the paired device")

        XCTAssertTrue(PairingManager.shared.isDevicePaired(id: DeviceIdentity.deviceId))
        client.disconnect()
    }

    // MARK: - Rejections

    func testMismatchedProtocolVersion_isRejectedWithTheTypedError() async throws {
        let endpoint = try await self.startServer()
        let server = try XCTUnwrap(self.server)

        let client = MacConnection(announcedProtocolVersion: SpeakTransportProtocolVersion + 1)
        await client.connect(to: endpoint, named: "Test Mac", pairingCode: PairingManager.shared.pairingCode)

        guard case .error(let message) = client.state else {
            XCTFail("Expected a rejection, got \(client.state)")
            return
        }
        XCTAssertTrue(message.contains("Protocol version mismatch"), "Unhelpful rejection: \(message)")
        XCTAssertTrue(message.contains("v\(SpeakTransportProtocolVersion)"), "Rejection omits the server version")
        XCTAssertTrue(server.connectedDevices.isEmpty, "A rejected client must not appear as connected")
    }

    func testWrongPairingCode_isRejectedAndNoDeviceIsPaired() async throws {
        let endpoint = try await self.startServer()
        let server = try XCTUnwrap(self.server)

        let client = MacConnection()
        await client.connect(to: endpoint, named: "Test Mac", pairingCode: "not-the-code")

        guard case .error(let message) = client.state else {
            XCTFail("Expected a rejection, got \(client.state)")
            return
        }
        XCTAssertEqual(message, "Invalid pairing code")
        XCTAssertTrue(server.connectedDevices.isEmpty)
        XCTAssertTrue(PairingManager.shared.pairedDevices.isEmpty)
    }

    func testOversizedHandshakeFrame_isRefusedBeforeAuthentication() async throws {
        let endpoint = try await self.startServer()
        let server = try XCTUnwrap(self.server)

        let channel = TransportChannel.connecting(to: endpoint, includesPeerToPeer: false)
        try await channel.start()
        // Raise only this end's ceiling: the Mac must hold its own line for a
        // peer that has not authenticated.
        await channel.admitSessionFrames()

        let padding = String(repeating: "n", count: TransportFrameLimit.handshake.maximumBytes)
        try await channel.sendPlaintext(.hello(HelloMessage(deviceName: padding, deviceId: "oversized-device")))

        let didClose = await self.waitForClosure(of: channel)
        XCTAssertTrue(didClose, "The Mac must hang up on an oversized handshake frame")
        XCTAssertTrue(server.connectedDevices.isEmpty)
    }

    func testTranscriptBeforeAuthentication_isDroppedAndTheConnectionCloses() async throws {
        let endpoint = try await self.startServer()
        let server = try XCTUnwrap(self.server)

        let inbox = TranscriptInbox()
        server.onTranscriptReceived = { sessionId, text in
            inbox.record(sessionId: sessionId, text: text)
        }

        let channel = TransportChannel.connecting(to: endpoint, includesPeerToPeer: false)
        defer { channel.close() }
        try await withHangGuard("start") { try await channel.start() }
        let code = PairingManager.shared.pairingCode
        try await withHangGuard("handshake") { try await channel.establishSecureSession(pairingCode: code) }
        let chunk = TranscriptChunkMessage(
            sessionId: "session-1",
            sequenceNumber: 1,
            text: "text from an unpaired device",
            isFinal: true
        )
        // The Mac may hang up while this frame is in flight; either outcome is fine.
        _ = try? await withHangGuard("send") { try await channel.send(.transcriptChunk(chunk)) }

        let didClose = await self.waitForClosure(of: channel)
        XCTAssertTrue(didClose, "The Mac must hang up on a session frame that arrives before authentication")
        XCTAssertNil(inbox.text, "Unauthenticated text must never reach the Mac's insertion point")
    }

    // MARK: - Connection ownership

    func testStop_closesAcceptedPeerBeforeAuthentication() async throws {
        let endpoint = try await self.startServer()
        let server = try XCTUnwrap(self.server)
        let channel = try await self.securedChannel(to: endpoint)
        defer { channel.close() }
        // The round trip proves the server owns this accepted channel before stop.
        try await self.ping(channel)

        server.stop()

        let didClose = await self.waitForClosure(of: channel)
        XCTAssertTrue(didClose, "An unpaired channel must not survive disabling Send to Mac")
        XCTAssertTrue(server.connectedDevices.isEmpty)
    }

    func testUnpairedPeerClaimingConnectedDeviceId_cannotRemovePairedDevice() async throws {
        let endpoint = try await self.startServer()
        let server = try XCTUnwrap(self.server)
        let paired = try await self.authenticatedChannel(to: endpoint, deviceId: "shared-id")
        defer { paired.close() }
        let unpaired = TransportChannel.connecting(to: endpoint, includesPeerToPeer: false)
        defer { unpaired.close() }
        try await unpaired.start()
        try await unpaired.sendPlaintext(.hello(HelloMessage(deviceName: "Unpaired", deviceId: "shared-id")))
        // The plaintext peer is refused, triggering its disconnect callback.
        _ = try? await unpaired.sendPlaintext(.sessionStart(SessionStartMessage(sessionId: "rejected", model: "test")))
        let didClose = await self.waitForClosure(of: unpaired)
        XCTAssertTrue(didClose)
        try await self.ping(paired)

        XCTAssertEqual(server.connectedDevices.map(\.id), ["shared-id"])
        server.disconnectDevice(id: "shared-id")
        let pairedClosed = await self.waitForClosure(of: paired)
        XCTAssertTrue(pairedClosed, "The paired channel must remain owned and disconnectable")
    }

    func testForgetDevice_closesOnlyTheChosenChannelAndDisconnectKeepsPairing() async throws {
        let endpoint = try await self.startServer()
        let server = try XCTUnwrap(self.server)
        let first = try await self.authenticatedChannel(to: endpoint, deviceId: "first")
        defer { first.close() }
        let second = try await self.authenticatedChannel(to: endpoint, deviceId: "second")
        defer { second.close() }
        XCTAssertEqual(server.pairedDevices, ["first": "Test Phone", "second": "Test Phone"])
        server.forgetDevice(id: "first")
        let closed = await self.waitForClosure(of: first)
        XCTAssertTrue(closed)
        try await self.ping(second)
        server.disconnectDevice(id: "second")
        XCTAssertTrue(server.connectedDevices.isEmpty)
        XCTAssertEqual(server.pairedDevices, ["second": "Test Phone"])
        server.forgetDevice(id: "second")
        XCTAssertTrue(PairingManager.shared.pairedDevices.isEmpty)
    }

    func testReconnectWithSameDeviceId_closesPreviousChannelAndKeepsReplacement() async throws {
        let endpoint = try await self.startServer()
        let server = try XCTUnwrap(self.server)
        let previous = try await self.authenticatedChannel(to: endpoint, deviceId: "reconnecting-id")
        defer { previous.close() }
        let replacement = try await self.authenticatedChannel(to: endpoint, deviceId: "reconnecting-id")
        defer { replacement.close() }

        let previousClosed = await self.waitForClosure(of: previous)
        XCTAssertTrue(previousClosed, "A reconnect must not orphan the old authenticated channel")
        try await self.ping(replacement)
        XCTAssertEqual(server.connectedDevices.map(\.id), ["reconnecting-id"])

        server.stop()
        let replacementClosed = await self.waitForClosure(of: replacement)
        XCTAssertTrue(replacementClosed)
    }

    func testAuthenticatedPeerCannotChangeDeviceIdentity() async throws {
        let endpoint = try await self.startServer()
        let server = try XCTUnwrap(self.server)
        let channel = try await self.authenticatedChannel(to: endpoint, deviceId: "original-id")
        defer { channel.close() }

        try await channel.send(.hello(HelloMessage(deviceName: "Changed", deviceId: "changed-id")))
        let didClose = await self.waitForClosure(of: channel)

        XCTAssertTrue(didClose, "An authenticated channel must not restart its handshake")
        XCTAssertTrue(server.connectedDevices.isEmpty)
        XCTAssertFalse(PairingManager.shared.isDevicePaired(id: "changed-id"))
    }

    func testImmediateRestart_ignoresPreviousListenerCancellation() async throws {
        _ = try await self.startServer()
        let server = try XCTUnwrap(self.server)
        server.stop()
        try server.start(on: .any, advertisesService: false)
        let endpoint = try await self.readyEndpoint(for: server)
        let channel = try await self.authenticatedChannel(to: endpoint, deviceId: "restarted-id")
        defer { channel.close() }

        XCTAssertTrue(server.isRunning, "The previous listener must not mark its replacement as stopped")
        server.stop()
        let didClose = await self.waitForClosure(of: channel)
        XCTAssertTrue(didClose)
    }
}

// MARK: - Helpers

extension TransportLoopbackTests {
    func startServer(configuredServer: TransportServer? = nil) async throws -> NWEndpoint {
        let server = configuredServer ?? TransportServer()
        self.server = server
        try server.start(on: .any, advertisesService: false)
        return try await self.readyEndpoint(for: server)
    }

    private func readyEndpoint(for server: TransportServer) async throws -> NWEndpoint {
        for _ in 0..<100 {
            if let port = server.port {
                return try XCTUnwrap(SpeakTransportWire.endpoint(host: "127.0.0.1", port: port))
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        throw NSError(domain: "TransportLoopbackTests", code: 3, userInfo: [
            NSLocalizedDescriptionKey: "Transport listener did not become ready within five seconds. "
                + "Running: \(server.isRunning); error: \(server.error?.localizedDescription ?? "none")."
        ])
    }

    /// A channel that finished the encrypted handshake but has not authenticated.
    func securedChannel(to endpoint: NWEndpoint) async throws -> TransportChannel {
        let channel = TransportChannel.connecting(to: endpoint, includesPeerToPeer: false)
        let pairingCode = PairingManager.shared.pairingCode
        do {
            try await withHangGuard("secure session") {
                try await channel.start()
                try await channel.establishSecureSession(pairingCode: pairingCode)
            }
            return channel
        } catch {
            channel.close()
            throw error
        }
    }

    func authenticatedChannel(to endpoint: NWEndpoint, deviceId: String) async throws -> TransportChannel {
        let channel = try await self.securedChannel(to: endpoint)
        do {
            try await channel.send(.hello(HelloMessage(deviceName: "Test Phone", deviceId: deviceId)))
            try await channel.send(.authenticate(AuthenticateMessage(pairingCode: PairingManager.shared.pairingCode)))
            let authenticated = try await withHangGuard("auth result") { () -> Bool in
                guard case .authResult(let result) = try await channel.receive() else { return false }
                return result.success
            }
            guard authenticated else {
                throw NSError(domain: "TransportLoopbackTests", code: 1)
            }
            try await self.ping(channel)
            return channel
        } catch {
            channel.close()
            throw error
        }
    }

    /// Every receive here is hang-guarded: a Network.framework receive can miss its completion, and an
    /// unguarded await then stalls the whole test run instead of failing this test.
    func ping(_ channel: TransportChannel) async throws {
        try await channel.send(.ping)
        let ponged = try await withHangGuard("pong") { () -> Bool in
            guard case .pong = try await channel.receive() else { return false }
            return true
        }
        guard ponged else {
            throw NSError(domain: "TransportLoopbackTests", code: 2)
        }
    }

    /// Waits for the Mac to hang up, and reports whether it did.
    ///
    /// The receive runs unstructured: a Network.framework receive registered
    /// against an already-cancelled connection may never complete, and a task
    /// group would wait for it forever (Release run 42016436414 hung ~30 min).
    func waitForClosure(
        of channel: TransportChannel, timeout: TimeInterval = 5, ignoringPongs: Bool = false
    ) async -> Bool {
        let closed = try? await withHangGuard("closure", seconds: timeout) { () -> Bool in
            do {
                while true {
                    let message = try await channel.receiveAnyMessage()
                    if ignoringPongs, case .pong = message { continue }
                    // A refusal is the Mac's last word before it hangs up.
                    if case .error = message { continue }
                    return false
                }
            } catch {
                return true
            }
        }
        channel.close()
        return closed ?? false
    }
}
