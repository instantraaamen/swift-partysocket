# Changelog

All notable changes to this project are documented in this file.
The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- `ReconnectingWebSocket`, with the reconnection options and defaults of PartySocket for JavaScript.
- `PartySocket` and `PartySocketOptions` for PartyKit and PartyServer URLs.
- A reconnection policy that can stop or choose the delay per disconnection.
- Keep-alive pings, delay jitter and per-attempt request headers for native clients.
- `enqueuesOnlyWhileConnecting` and `verifyConnection()`.
- `WebSocketTransport`, with a `URLSession` implementation.
