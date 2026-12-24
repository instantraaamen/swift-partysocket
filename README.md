# swift-partysocket

[![Swift versions](https://img.shields.io/endpoint?url=https%3A%2F%2Fswiftpackageindex.com%2Fapi%2Fpackages%2Finstantraaamen%2Fswift-partysocket%2Fbadge%3Ftype%3Dswift-versions)](https://swiftpackageindex.com/instantraaamen/swift-partysocket)
[![Platforms](https://img.shields.io/endpoint?url=https%3A%2F%2Fswiftpackageindex.com%2Fapi%2Fpackages%2Finstantraaamen%2Fswift-partysocket%2Fbadge%3Ftype%3Dplatforms)](https://swiftpackageindex.com/instantraaamen/swift-partysocket)

A reconnecting WebSocket client for Swift, with the options of [PartySocket](https://docs.partykit.io/reference/partysocket-api/).

[日本語](README.ja.md)

[PartyKit](https://github.com/cloudflare/partykit) and PartyServer make real-time rooms on Cloudflare Durable Objects easy to write, and PartySocket is the client that keeps a browser connected to them. There is no such client for native apps, so an iOS app ends up writing its own receive loop, backoff, keep-alive and "is this callback from the old connection?" checks. This package is that part, written once and tested.

It is an unofficial client and is not affiliated with Cloudflare. It speaks plain WebSocket, so it works with any server.

This is what the [example app](Examples/PartySocketExample) logs when its server is stopped for about twenty seconds and started again. The socket keeps trying, a little more slowly each time, and says so when it is back:

```
13:13:37.813 open(isReconnection: false)
13:13:37.831 message: {"type":"hello","id":"7f942da3-…","room":"lobby"}
13:13:43.660 disconnected: failed(NSPOSIXErrorDomain 57), willReconnect: true
13:13:46.753 disconnected: handshakeFailed(no response), willReconnect: true
13:13:50.720 disconnected: handshakeFailed(no response), willReconnect: true
13:13:56.113 disconnected: handshakeFailed(no response), willReconnect: true
13:14:03.179 open(isReconnection: true)
13:14:03.329 message: {"type":"hello","id":"7f942da3-…","room":"lobby"}
```

## Installation

```swift
.package(url: "https://github.com/instantraaamen/swift-partysocket", from: "0.2.0")
```

## Usage

```swift
import PartySocket

let socket = PartySocket(.init(host: "party.example.com", room: "lobby"))

Task {
  for await event in socket.events {
    switch event {
    case .open(let isReconnection):
      print(isReconnection ? "reconnected" : "connected")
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

### Names from a link

A room name often comes from an invitation. A name that would climb to another path of the server, such as `../admin`, is refused, but a slash is allowed: `lobby/admin` is a path below the room. Check the name yourself if your server has paths there. `basePath`, `path` and `prefix` are used as they are and must not come from someone else.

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

and four additions:

| Option | Default | |
|---|---|---|
| `pingInterval` | 30 s | A connection that went silent when the network changed is noticed when the pong does not come back. |
| `pongTimeout` | 15 s | How long to wait for that pong. |
| `jitter` | none | A random factor on each delay, so that clients dropped together do not return together. |
| `maxUnreadBytes` | 64 MiB | An observer of `events` that falls further behind loses its unread messages, and the socket reconnects. |

Messages sent while disconnected are kept and sent on the next connection. If your server sends the full state on connect, set `enqueuesOnlyWhileConnecting` so that only messages sent during a handshake are kept, or `maxEnqueuedMessages` to `0` to keep none.

`connect()`, `send(_:)`, `close()` and `reconnect()` are synchronous, can be called from any thread, and take effect in call order. `verifyConnection()` pings at once, which is worth calling when the app returns to the foreground.

### Deciding whether to reconnect

Some disconnections should not be retried, and some should be retried slowly:

```swift
let socket = PartySocket(options) { disconnection in
  switch disconnection {
  case .handshakeFailed(statusCode: 404, _):
    return .stop                           // nothing to connect to
  case .handshakeFailed(statusCode: 429, retryAfter: let wait):
    return .reconnectAfter(wait ?? .seconds(60))   // asked to slow down
  default:
    return .reconnect
  }
}
```

The closure can be `async`, so it can refresh a token after a 401 before the next attempt.

### After a reconnection

`.open(isReconnection: true)` is the moment to fetch whatever was missed. WebSocket messages are not sent again, so anything the server broadcast while the phone was offline is gone:

```swift
case .open(let isReconnection):
  if isReconnection { await reloadState() }
```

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

## Coming from PartySocket for JavaScript

The table follows `packages/partysocket` in [cloudflare/partykit](https://github.com/cloudflare/partykit). Where a name differs, it is because of a Swift convention or a reserved word.

### Options

| JavaScript | Swift | |
|---|---|---|
| `host`, `room`, `party`, `prefix`, `basePath`, `path`, `id` | the same names on `PartySocketOptions` | `room` is required; change it later with `updateProperties`. |
| `protocol` | `scheme` | `protocol` is a keyword in Swift. |
| `protocols` | `protocols` | Sent as `Sec-WebSocket-Protocol`. |
| `query` | `query` | A closure that may be `async` and may throw. |
| `disableNameValidation` | `disableNameValidation` | The warning goes to the unified log. |
| `minReconnectionDelay`, `maxReconnectionDelay`, `reconnectionDelayGrowFactor`, `minUptime`, `connectionTimeout`, `maxRetries`, `maxEnqueuedMessages`, `startClosed` | the same names on `ReconnectionOptions` | Same defaults. Times are `Duration`s. |
| `shouldReconnectOnClose` | the `shouldReconnect` policy | Sees failed handshakes and timeouts as well, and can pick the delay. |
| `debug`, `debugLogger` | `debugLogger` | Logging is on when a logger is set. |
| `WebSocket` | the `transport` parameter | |
| – | `headers` | Addition. Browsers cannot set headers on a WebSocket. |
| – | `pingInterval`, `pongTimeout`, `jitter`, `enqueuesOnlyWhileConnecting`, `maxUnreadBytes` | Additions. See [Reconnection](#reconnection). |

### Methods and properties

| JavaScript | Swift | |
|---|---|---|
| `send(data)` returning a boolean | `send(_:)`, or `await sendReportingOutcome(_:)` | `send` returns at once. The outcome is `.sent`, `.enqueued` or `.dropped`. |
| `close(code, reason)` | `close(code:reason:)` | |
| `reconnect(code, reason)` | `reconnect(code:reason:)` | |
| `updateProperties(options)` | `updateProperties { $0.room = "…" }` | Applies to the next attempt. Messages still waiting for the old address or id are not sent to the new one; take them out with `drainQueuedMessages()` first. Reconnection options are fixed at creation. |
| `drainQueuedMessages()` | `await drainQueuedMessages()` | |
| `PartySocket.fetch(options, init)` | `try await PartySocket.fetch(options) { request in … }` | |
| `id`, `room`, `name` | `id`, `room`, `party` | |
| `roomUrl` | `roomURL` | |
| `readyState`, `retryCount` | `await socket.socket.readyState`, `retryCount` | There is no `closing` state. |
| `addEventListener("open" \| "message" \| "close" \| "error")` | `for await event in socket.events` | `.open(isReconnection:)`, `.message`, `.disconnected(_:willReconnect:)`. |
| – | `verifyConnection()` | Addition. Pings at once. |
| `binaryType`, `bufferedAmount`, `extensions`, `protocol`, `url` | – | Not provided. Messages are `.text` or `.data`. |

The React hooks (`usePartySocket`, `useWebSocket`) have no counterpart.

### Behaviour that is the same

- The first connection is immediate. The first retry waits `minReconnectionDelay`, and each one after that waits `reconnectionDelayGrowFactor` times longer, up to `maxReconnectionDelay`.
- A connection has to stay open for `minUptime` before the delays start over.
- `reconnect()` starts over without a delay.
- Messages sent while disconnected are kept, up to `maxEnqueuedMessages`, and sent before `open` is reported.
- After `close()`, nothing reconnects until `connect()` or `reconnect()` is called. A `send` after `close()` is kept, and logs a warning once.

These are pinned by `PartySocketParityTests`, and `Scripts/integration-test.sh` runs the client against a real PartyServer room.

## License

MIT. See [LICENSE](LICENSE).
