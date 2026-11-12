# ``PartySocket``

A reconnecting WebSocket client, with the options of PartySocket for JavaScript.

## Overview

``PartySocket/PartySocket`` connects to a PartyKit or PartyServer room and keeps the connection
alive: it backs off and retries when the connection drops, notices connections that went silent,
and rebuilds the request for every attempt so that an expired token can be replaced.

``ReconnectingWebSocket`` is the same client without the PartyKit URL scheme, for any other
WebSocket server.

```swift
let socket = PartySocket(.init(host: "party.example.com", room: "lobby"))

for await event in socket.events {
  switch event {
  case .open(let isReconnection):
    if isReconnection { await reloadState() }
  case .message(.text(let text)):
    handle(text)
  case .message(.data), .disconnected:
    break
  }
}
```

This is an unofficial client and is not affiliated with Cloudflare.

## Topics

### Connecting to a party

- ``PartySocket/PartySocket``
- ``PartySocketOptions``
- ``PartyFetchOptions``
- ``PartySocketError``

### Connecting to any server

- ``ReconnectingWebSocket``
- ``ReconnectionOptions``

### Following a connection

- ``WebSocketEvent``
- ``WebSocketMessage``
- ``SendOutcome``

### Deciding whether to reconnect

- <doc:DecidingWhetherToReconnect>
- ``Disconnection``
- ``ReconnectionDecision``

### Supplying a transport

- ``WebSocketTransport``
- ``WebSocketConnection``
- ``URLSessionWebSocketTransport``
- ``WebSocketHandshakeError``
- ``WebSocketCloseError``
