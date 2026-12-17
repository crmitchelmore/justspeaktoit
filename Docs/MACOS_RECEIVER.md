# macOS local transport receiver

The iPhone and iPad app can send a finished transcript straight to a paired Mac
(#1640). In iOS Settings → Sync & Transfer → **Send to Mac** it finds Macs on the local
network over Bonjour, pairs with the six-digit code the Mac shows, and remembers
the Mac until the user forgets it. A History item's context menu then offers
**Send to Mac**, which delivers the text to the Mac and pastes it at the Mac's
cursor. Android does the same from Settings → **Send to Mac** and a History item's
**Send to Mac** button (see [Android sender](#android-sender)). Windows and Linux
senders remain open on #1640. Platform History
sync can use iCloud when enabled and CloudKit is available; it is separate from
insertion at a Mac's cursor.
Mac and iPhone now share one iCloud container; Mac/iPhone History sync stays
unqualified until the device checks for
[#1119](https://github.com/crmitchelmore/justspeaktoit/issues/1119) pass.
Physical iPhone Settings/Privacy and ordinary capture-to-History smoke for #952
remain open.

The retained components are:

- [`TransportServer`](../Sources/SpeakApp/Transport/TransportServer.swift): the
  user-enabled Mac WebSocket receiver and Bonjour advertiser.
- [`MacConnection`](../Sources/SpeakCore/Sync/Apple/MacConnection.swift): the shared protocol
  client. `deliverTranscript` sends one finished transcript and waits for the
  Mac's acknowledgement.
- [`SendToMacSender`](../Sources/SpeakCore/Sync/Apple/SendToMacSender.swift): the
  phone-side pairing and send state machine, with
  [`MacDiscovery`](../Sources/SpeakCore/Sync/Apple/MacDiscovery.swift) (Bonjour
  browsing) and
  [`KeychainSendToMacPairingStore`](../Sources/SpeakCore/Sync/Apple/SendToMacPairingStore.swift)
  (the paired Mac and its credential, in the Keychain). The iOS UI lives in
  `Sources/SpeakiOS/Views/Settings/SendToMacSettingsRows.swift`.
- [`AutomationServer`](../Sources/SpeakApp/Transport/AutomationServer.swift): a
  **separate**, user-enabled Unix-domain socket for the `speak` CLI and MCP. Those
  clients use `UnixSocketAutomationClient`, not `MacConnection` or Bonjour. See
  [automation](automation.md) for setup and access controls.

## Receiver and protocol

Mac Settings → General → **Send to Mac** controls the existing receiver through
`enableSendToMac`. Its pairing code, listener status and connected-device controls
pair the iPhone or iPad sender. `WireUp+SendToMac.swift` pastes each received
final transcript at the cursor through `SmartTextOutput` (the same path as a
finished Mac dictation, so it needs Accessibility permission) and starts the
listener only when its preference is enabled. The receiver ships only in the
direct (just-speak-to-it.thinkplay.chatgpt.site) Mac build; the Mac App Store build has none. Listener failure turns
that preference off. Automation has its own preference and listener lifecycle.

Both receiver and client use `SpeakTransportWire` in
[`TransportChannel.swift`](../Sources/SpeakCore/Sync/Apple/TransportChannel.swift):

| Item | Current contract |
| --- | --- |
| Transport | WebSocket over TCP via `NWProtocolWebSocket` |
| Protocol version | 2 (`SpeakTransportProtocolVersion`); v1 plaintext peers are refused |
| Discovery | Train-specific `SpeakTransportServiceType` Bonjour service |
| Endpoint | Bonjour service endpoint, or `ws://<host>:<port>/speak` |
| Encryption | X25519 key share each way, then ChaCha20-Poly1305 with HKDF-SHA256 keys from the X25519 secret and the pairing code (first pairing) or a per-device credential (later sessions) |
| Frame | One binary WebSocket message per sealed JSON `TransportMessage`, ISO8601 dates |
| Unauthenticated ceiling | 4 KiB |
| Authenticated ceiling | 1 MiB |

A bare host-and-port endpoint lacks the HTTP request line required for the
WebSocket handshake. The receiver accepts any request path.

### Encryption

[`TransportSecureSession.swift`](../Sources/SpeakCore/Sync/Apple/TransportSecureSession.swift)
defines the handshake, which `TransportChannel` runs before any message:

1. The client sends its protocol version and an ephemeral X25519 public key. This
   and the Mac's reply are the only plaintext frames. When pairing with the code
   it also sets `requestsCredential`; once paired it sends `credentialID` instead.
2. The Mac replies with its own ephemeral key. Both sides derive one key per
   direction with HKDF-SHA256 from the X25519 secret, a key HKDF-derived from the
   pairing code or the device credential, and a hash of both key-share frames.
3. The client sends a sealed "client finished" frame. The Mac checks it through
   `PairingManager.authorize(_:)`. A code-keyed frame is the pairing check and
   counts towards the lockout below; a credential-keyed frame is checked against
   that stored credential only.
4. The Mac answers with a sealed "server finished" frame, or, for a wrong code,
   an unknown credential or a lockout, a plaintext failure `authResult` that the
   client only ever reads as a refusal. After a code pairing that asked for one,
   "server finished" also carries a new device credential: a 16-byte id and a
   random 32-byte secret.

After that `send` and `receive` accept only sealed frames, and refuse to run
before the handshake. Nonces are per-direction frame counters, so a tampered,
replayed or reordered frame fails to open and closes the connection. Ephemeral
keys make every session's keys unique. The pairing code never crosses the wire.

A plaintext `hello` gets a plaintext error (a protocol-version mismatch for v1,
"requires an encrypted connection" for v2) and the connection closes. There is
no plaintext fallback: the iPhone sender shipped speaking v2, so no v1 peer needs one.

Device credentials (#1643): the code has six digits, and a device that
impersonates the Mac to the phone (for example by spoofing Bonjour) could test
every code offline against the phone's "client finished" frame. So the code is
used only once. After it, sessions are keyed with the credential the Mac issued,
which leaves an impostor nothing it can guess. `MacConnection` stores the
credential per Mac in a `TransportCredentialStore` (the iOS sender backs it with
the Keychain through `KeychainSendToMacPairingStore`, in its own Keychain item
that neither iCloud key sync nor the configuration QR code carries) and never
falls back to the code on its own: `SendToMacSender` does not even hold the code
after pairing, so when the Mac
refuses a revoked credential, the user must forget the Mac and pair again.

The Mac keeps up to 32 credentials beside the pairing code. Disconnect ends only
the current session. **Paired Devices** also lists offline devices, even with
the receiver off. Use the ID suffix to distinguish equal names. **Forget**
disconnects that device and revokes only its credentials. **Regenerate Code**
disconnects and forgets every device.
An unknown credential is refused without counting towards the lockout.

What is left: the first pairing is still exposed to an impostor present at that
moment, and to one that gets the user to pair again. A PAKE would close that, but
CryptoKit has none.

### Authentication

Inside the encrypted session the client sends `hello` and `authenticate` before
sending text. Protocol-version mismatch and transcript frames before
authentication are rejected; framing limits also apply inside
`NWProtocolWebSocket`. Codes are compared in constant time, and after five
consecutive wrong codes (counted across all connections) every attempt is refused
for a lockout that starts at 30 seconds and doubles per further failure up to an
hour. A correct code or regenerating the code clears it.

## Android sender

The Android app (`com.justspeaktoit.android.sendtomac`) is a Kotlin port of the
phone side, because Android cannot run SpeakCore's Swift sender:

- `MacDiscovery` browses the Stable service with `NsdManager` and resolves the
  chosen Mac's addresses when it connects; `WebSocketConnection` is a minimal
  RFC 6455 client for the Mac's `NWProtocolWebSocket` listener.
- `TransportCrypto` and `X25519` run the same v2 handshake, key schedule and
  ChaCha20-Poly1305 framing as `TransportSecureSession`; `SendToMacClient` runs
  hello, authentication and the one-chunk send as `MacConnection` does.
- `SendToMacPairingStore` keeps the paired Mac and its device credential in the
  app's Keystore-encrypted `SecretStore` (the store that holds API keys), which
  is never backed up and never exported by configuration transfer. The pairing
  code is never stored; a revoked credential fails until the user forgets the
  Mac and pairs again.

The constants (service types, labels, sizes, frame limits) come from
`android/app/src/main/assets/send_to_mac_protocol.json`, which
[`TransportProtocolConstants`](../Sources/SpeakCore/Sync/Transport/TransportProtocolConstants.swift)
and [`SendToMacProtocolAndroidExport`](../Sources/SpeakCore/Sync/Apple/SendToMacProtocolAndroidExport.swift)
generate with handshake and message test vectors from the real
`TransportSecureSession`. `SendToMacProtocolAndroidExportTests` fails when the
asset is stale; regenerate it with `scripts/update-android-assets`. On Android,
`SendToMacProtocolVectorTest` checks the key exchange, transcript hash, key
derivation, sealed frames and every message's JSON byte for byte, and
`SendToMacClientTest` replays the Mac's recorded side of a pairing and a send.

Android has no Alpha build of its own, so it sends `releaseTrain: stable` and
browses only `_speaktransport._tcp`: it pairs with the Stable Mac from
just-speak-to-it.thinkplay.chatgpt.site, and an Alpha Mac refuses it. At target SDK 36 it needs only
the `INTERNET` permission; targeting SDK 37 will add `ACCESS_LOCAL_NETWORK`.

## Existing coverage and remaining qualification

`TransportLoopbackTests` connects the actual `MacConnection` and `TransportServer`
on loopback. Its cases cover authenticated transcript delivery, wrong pairing
code, protocol mismatch, plaintext peers, peers without the pairing key, the
lockout through the encrypted handshake, oversized/pre-authentication frames,
disconnect, reconnection identity and listener restart.
`TransportSecureSessionTests` checks the handshake and framing byte by byte:
round trips, an eavesdropper who knows the code, injection without the key, and
tampered, replayed, reordered and cross-session frames. `SendToMacSenderLoopbackTests`
drives the phone-side `SendToMacSender` against the real receiver: pairing keeps
the credential, sending uses it and waits for the acknowledgement, a revoked
credential fails without re-pairing, and forgetting clears it.
`KeychainSendToMacPairingStoreTests` covers persistence. These are protocol
fixtures, not physical phone-to-Mac delivery or cursor-insertion evidence; that
is the `ios-send-to-mac` and `android-send-to-mac` manual checks. No fresh
build or test execution is claimed by this documentation correction.

For a manual receiver check, enable **Send to Mac** on the Mac and inspect its
listener status and pairing code, then pair from iOS Settings → Sync & Transfer →
Send to Mac (or Android Settings → Send to Mac) and send a History item. Use the independent
Automation settings for CLI/MCP checks; enabling the Bonjour receiver does not
enable automation.

Each send opens its own connection, authenticates with the credential, sends one
final chunk, waits up to five seconds for the Mac's acknowledgement and
disconnects. A Mac that is asleep, off the network or has the receiver off fails
the send after ten seconds with an error the user sees; nothing is queued or
retried. The iOS app declares `NSLocalNetworkUsageDescription` and only its
train's Bonjour service in `NSBonjourServices`; `verify-release-train-archive.py`
checks both.
