# Deciding whether to reconnect

Stop retrying when there is nothing to connect to, and slow down when the server asks.

## Overview

By default a socket reconnects after every disconnection it did not ask for. That is right for
a dropped network, and wrong in a few cases that are easy to miss:

- The room is gone. Retrying wakes the server every few seconds, for nothing.
- The server is refusing this client, for example because it is not allowed in yet. Retrying
  at the usual pace only adds load.
- The token expired. Every attempt fails until a new one is fetched.

The policy passed as `shouldReconnect` sees each ``Disconnection`` and returns a
``ReconnectionDecision``:

```swift
let socket = PartySocket(options) { disconnection in
  switch disconnection {
  case .handshakeFailed(statusCode: 404, _), .handshakeFailed(statusCode: 410, _):
    return .stop
  case .handshakeFailed(statusCode: 401, _):
    await session.refreshToken()
    return .reconnect
  case .handshakeFailed(statusCode: 429, retryAfter: let wait):
    return .reconnectAfter(wait ?? .seconds(60))
  case .closed(code: 4000..., _):
    return .stop
  default:
    return .reconnect
  }
}
```

The policy may suspend. The socket waits for it before the next attempt, so a token can be
refreshed in it.

### Fetch what was missed

WebSocket messages are not sent again. Whatever the server broadcast while the client was
disconnected is gone, so reload the state when ``WebSocketEvent/open(isReconnection:)`` reports
a reconnection.

### Keep stale messages out

Messages sent while disconnected are kept and sent on the next connection. When the server sends
the full state on connect, a message that was written against the old state can do harm. Set
``ReconnectionOptions/enqueuesOnlyWhileConnecting`` to keep only what is sent during a handshake,
or ``ReconnectionOptions/maxEnqueuedMessages`` to `0` to keep nothing.
