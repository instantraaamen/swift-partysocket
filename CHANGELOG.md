# Changelog

All notable changes to this project are documented in this file.
The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.2.1] - 2026-12-27

### Fixed

- A connection that opened just as `connectionTimeout` ran out was neither used nor closed, so the server kept it. It is closed now.

## [0.2.0] - 2026-12-24

### Added

- An example app, `Examples/PartySocketExample`, that shows the events of a connection as it drops and comes back.
- `Disconnection.description`, which does not repeat the URL of the request.
- `PartySocket.fetchSession`, the session `PartySocket.fetch` uses by default.
- `ReconnectionOptions.maxUnreadBytes` and `UnreadMessagesError`.
- `ReconnectionOptions.pongTimeout`, 15 seconds by default.

### Changed

- `PartySocket.fetch` no longer uses `URLSession.shared` by default, but a session without a cache. It does not share cookies with `URLSession.shared` either; pass `session: .shared` for the behaviour of 0.1.0.
- A `Disconnection` prints as a short text. For `.failed` that is the domain and the code of the error, without its message.
- `Retry-After` is read as RFC 9110 defines it, as digits or an HTTP date. A fraction such as `1.5` is ignored. A wait of more than a day is returned as one day.
- A redirect in answer to the handshake is not followed. The attempt fails with `.handshakeFailed(statusCode: 302, …)`, or whatever the status was.
- A party or room name with a `.` or `..` between its slashes, escaped or not, is refused with `PartySocketError.invalidURL`. A `?` or `#` in a name is escaped instead of ending the path.
- A host given with `wss://` or `https://` gets TLS even when it is local. Pass `ws://`, or no scheme, for a local server without it.
- Messages that are waiting for a connection are dropped when `updateProperties` has changed the address or the id. PartySocket for JavaScript sends them to the new room. Call `drainQueuedMessages()` before the change to keep them. Messages sent after the change wait for the next connection instead of going out on the old one.
- An observer of `events` that leaves more than 64 MiB unread loses its unread messages, and the socket reconnects. Before, they were kept without a limit.

### Fixed

- Printing the reason of a `.disconnected` event, as the README does, could write the query of the request to the log, and with it a token.
- `PartySocket.fetch` left the query, the header fields and the response in the cache on disk.
- A `Retry-After` header such as `inf` or `1e30` stopped the app.
- `ReconnectionOptions.delay(forAttempt:)` trapped when the delay was not a finite number, for example with a `minReconnectionDelay` of zero after a few thousand attempts. It now returns `maxReconnectionDelay`.
- A connection that went silent was not noticed: a ping without a pong waited for ever. It is closed after `pongTimeout`, and the socket reconnects.
- A policy that followed `Retry-After: 0` reconnected without a pause for as long as the server sent it. A delay of zero is honoured once, and then the backoff applies.
- A `+` in a query value is escaped. Servers read it as a space, which broke tokens in base64.
- A host name that begins like a private address, such as `10.example.com`, was reached without TLS.

## [0.1.0] - 2026-11-13

### Added

- `ReconnectingWebSocket`, with the reconnection options and defaults of PartySocket for JavaScript.
- `PartySocket` and `PartySocketOptions` for PartyKit and PartyServer URLs.
- A reconnection policy that can stop or choose the delay per disconnection.
- Keep-alive pings, delay jitter and per-attempt request headers for native clients.
- `enqueuesOnlyWhileConnecting` and `verifyConnection()`.
- `WebSocketTransport`, with a `URLSession` implementation.
- `protocols`, `disableNameValidation`, `updateProperties`, `drainQueuedMessages()`, `roomURL` and `PartySocket.fetch`, as in PartySocket for JavaScript.
- `debugLogger`, in place of `debug` and `debugLogger`. Its lines never contain the URL, query or header fields of a request.
- `.open(isReconnection:)`, so that state can be fetched again after a reconnection only.
- `sendReportingOutcome(_:)`, which reports whether a message was sent, kept or dropped.
- `Retry-After` is passed to the reconnection policy with a refused handshake.
- A warning, logged once, when `send` is called after `close()`.
- An integration test against a real PartyServer room (`Scripts/integration-test.sh`).

[Unreleased]: https://github.com/instantraaamen/swift-partysocket/compare/0.2.1...HEAD
[0.2.1]: https://github.com/instantraaamen/swift-partysocket/compare/0.2.0...0.2.1
[0.2.0]: https://github.com/instantraaamen/swift-partysocket/compare/0.1.0...0.2.0
[0.1.0]: https://github.com/instantraaamen/swift-partysocket/releases/tag/0.1.0
