import Foundation

/// How a socket reconnects. The names and defaults match PartySocket for JavaScript, with a
/// few additions for mobile clients that are marked below.
public struct ReconnectionOptions: Sendable {
  /// The delay before the first retry. Only the very first connection is immediate.
  public var minReconnectionDelay: Duration
  /// The longest delay between attempts.
  public var maxReconnectionDelay: Duration
  /// How much the delay grows with each failed attempt.
  public var reconnectionDelayGrowFactor: Double
  /// How long a connection must stay open before the retry count starts over. A server that
  /// accepts and immediately drops connections keeps backing off because of this.
  public var minUptime: Duration
  /// How long to wait for the handshake.
  public var connectionTimeout: Duration
  /// How many times in a row to retry before giving up.
  public var maxRetries: Int
  /// How many messages to keep while disconnected, to send once the connection opens. Set to
  /// `0` when the server sends the full state on connect and stale messages would do harm.
  public var maxEnqueuedMessages: Int
  /// Whether to wait for ``ReconnectingWebSocket/connect()`` instead of connecting on creation.
  public var startClosed: Bool

  /// Addition: only keep messages that are sent while a handshake is in flight, and drop them
  /// if that attempt fails. Messages sent while the socket is waiting to retry are dropped.
  /// This suits servers that send the full state on connect: a message sent just before the
  /// connection opens still arrives, and nothing stale is replayed after an outage.
  public var enqueuesOnlyWhileConnecting: Bool

  /// Addition: a random factor each delay is multiplied by, so that many clients dropped at
  /// once do not all come back in the same instant. `nil` disables it.
  public var jitter: ClosedRange<Double>?
  /// Addition: how often to ping the server. A connection that has gone silent, which is
  /// common when a phone changes networks, is noticed when the pong does not arrive. `nil`
  /// disables it.
  public var pingInterval: Duration?

  public init(
    minReconnectionDelay: Duration = .seconds(3),
    maxReconnectionDelay: Duration = .seconds(10),
    reconnectionDelayGrowFactor: Double = 1.3,
    minUptime: Duration = .seconds(5),
    connectionTimeout: Duration = .seconds(4),
    maxRetries: Int = .max,
    maxEnqueuedMessages: Int = .max,
    startClosed: Bool = false,
    enqueuesOnlyWhileConnecting: Bool = false,
    jitter: ClosedRange<Double>? = nil,
    pingInterval: Duration? = .seconds(30)
  ) {
    self.minReconnectionDelay = minReconnectionDelay
    self.maxReconnectionDelay = maxReconnectionDelay
    self.reconnectionDelayGrowFactor = reconnectionDelayGrowFactor
    self.minUptime = minUptime
    self.connectionTimeout = connectionTimeout
    self.maxRetries = maxRetries
    self.maxEnqueuedMessages = maxEnqueuedMessages
    self.startClosed = startClosed
    self.enqueuesOnlyWhileConnecting = enqueuesOnlyWhileConnecting
    self.jitter = jitter
    self.pingInterval = pingInterval
  }

  /// The delay before the given attempt, before jitter. Attempt 0 is the first connection;
  /// attempt 1 is the first retry, and also the retry after a connection that stayed open for
  /// ``minUptime``.
  public func delay(forAttempt attempt: Int) -> Duration {
    guard attempt > 0 else { return .zero }
    let seconds = minReconnectionDelay.seconds * pow(reconnectionDelayGrowFactor, Double(attempt - 1))
    return .seconds(min(seconds, maxReconnectionDelay.seconds))
  }
}

/// Why a connection ended or could not be opened.
public enum Disconnection: Sendable {
  /// The server refused the upgrade, or could not be reached.
  case handshakeFailed(statusCode: Int?)
  /// The handshake did not complete within ``ReconnectionOptions/connectionTimeout``.
  case connectionTimedOut
  /// The connection was closed, by the server or by this client.
  case closed(code: Int, reason: String?)
  /// The connection broke.
  case failed(any Error)
}

/// What to do after a ``Disconnection``.
public enum ReconnectionDecision: Equatable, Sendable {
  /// Reconnect with the usual backoff.
  case reconnect
  /// Reconnect after this delay instead of the backoff, for example when the server is
  /// refusing the client and hammering it would not help.
  case reconnectAfter(Duration)
  /// Stop. The socket stays closed until ``ReconnectingWebSocket/connect()`` is called.
  case stop
}

/// What a socket reports to its observers.
public enum WebSocketEvent: Sendable {
  /// The connection is open. Sent again after every reconnection.
  case open
  case message(WebSocketMessage)
  /// The connection ended. `willReconnect` is `false` when the socket has stopped.
  case disconnected(Disconnection, willReconnect: Bool)
}

extension Duration {
  var seconds: Double {
    Double(components.seconds) + Double(components.attoseconds) / 1e18
  }
}
