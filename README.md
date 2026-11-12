# swift-partysocket

A reconnecting WebSocket client for Swift, with the options of [PartySocket](https://docs.partykit.io/reference/partysocket-api/).

[日本語](README.ja.md)

[PartyKit](https://github.com/cloudflare/partykit) and PartyServer make real-time rooms on Cloudflare Durable Objects easy to write, and PartySocket is the client that keeps a browser connected to them. There is no such client for native apps, so an iOS app ends up writing its own receive loop, backoff, keep-alive and "is this callback from the old connection?" checks. This package is that part, written once and tested.

It is an unofficial client and is not affiliated with Cloudflare. It speaks plain WebSocket, so it works with any server.

## Installation

```swift
.package(url: "https://github.com/instantraaamen/swift-partysocket", from: "0.1.0")
```

## Usage

```swift
import PartySocket

let socket = PartySocket(.init(host: "party.example.com", room: "lobby"))

Task {
  for await event in socket.events {
    switch event {
    case .open:
      print("connected")
    case .message(.text(let text)):
      print("received", text)
    case .message(.data):
      break
    case .disconnected(let reason, let willReconnect):
      print("disconnected", reason, willReconnect)
    }
  }
}

socket.send("hello")
```

The socket connects to `wss://party.example.com/parties/main/lobby?_pk=<id>`, like PartySocket does. `party`, `prefix`, `basePath`, `path` and `id` are there too.

### Authentication

`query` and `headers` run before every attempt, so a token that expired while the app was in the background is refreshed on the way back:

```swift
PartySocketOptions(
  host: "party.example.com",
  room: "lobby",
  headers: { ["Authorization": "Bearer \(try await session.token())"] }
)
```

### Reconnection

`ReconnectionOptions` has the names and defaults of PartySocket for JavaScript:

| Option | Default |
|---|---|
| `minReconnectionDelay` | 3 s |
| `maxReconnectionDelay` | 10 s |
| `reconnectionDelayGrowFactor` | 1.3 |
| `minUptime` | 5 s |
| `connectionTimeout` | 4 s |
| `maxRetries` | unlimited |
| `maxEnqueuedMessages` | unlimited |
| `startClosed` | `false` |

and two additions for phones:

| Option | Default | |
|---|---|---|
| `pingInterval` | 30 s | A connection that went silent when the network changed is noticed when the pong does not come back. |
| `jitter` | none | A random factor on each delay, so that clients dropped together do not return together. |

Messages sent while disconnected are kept and sent on the next connection. If your server sends the full state on connect, set `enqueuesOnlyWhileConnecting` so that only messages sent during a handshake are kept, or `maxEnqueuedMessages` to `0` to keep none.

`connect()`, `send(_:)`, `close()` and `reconnect()` are synchronous, can be called from any thread, and take effect in call order. `verifyConnection()` pings at once, which is worth calling when the app returns to the foreground.

### Deciding whether to reconnect

Some disconnections should not be retried, and some should be retried slowly:

```swift
let socket = PartySocket(options) { disconnection in
  switch disconnection {
  case .handshakeFailed(statusCode: 404):
    return .stop                           // nothing to connect to
  case .handshakeFailed(statusCode: 429):
    return .reconnectAfter(.seconds(60))   // asked to slow down
  default:
    return .reconnect
  }
}
```

The closure can be `async`, so it can refresh a token after a 401 before the next attempt.

### Other servers

`ReconnectingWebSocket` takes a closure that builds the request, and nothing else about the URL:

```swift
let socket = ReconnectingWebSocket {
  var request = URLRequest(url: URL(string: "wss://example.com/socket")!)
  request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
  return request
}
```

### Testing

Connections are opened through the `WebSocketTransport` protocol. Pass your own implementation to drive a socket from a test without a network.

## Differences from PartySocket for JavaScript

- Events arrive as an `AsyncStream` instead of event listeners.
- `updateProperties` is not implemented; create a new socket for a different room.
- `PartySocket.fetch` is not implemented.

## License

MIT. See [LICENSE](LICENSE).
