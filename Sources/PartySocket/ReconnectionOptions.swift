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
  /// Addition: how long to wait for the pong before the connection counts as gone. This also
  /// applies to ``ReconnectingWebSocket/verifyConnection()``.
  public var pongTimeout: Duration
  /// Addition: how much an observer of ``ReconnectingWebSocket/events`` may leave unread, in
  /// bytes. The default is 64 MiB.
  ///
  /// Messages wait in memory until they are read. When an observer falls further behind than
  /// this, its unread messages are thrown away and the socket disconnects, for every observer,
  /// with ``UnreadMessagesError``. A message is always accepted when nothing else is waiting,
  /// whatever its size. The policy decides what happens next, as after any disconnection,
  /// and the next `open` with `isReconnection` is the moment to fetch what was missed.
  public var maxUnreadBytes: Int
  /// Receives a line for each step the socket takes: attempts, delays, opens, disconnections
  /// and queued or dropped messages. `nil` disables it. This stands in for `debug` and
  /// `debugLogger` in PartySocket for JavaScript.
  ///
  /// The lines never contain the URL, the query or the header fields of a request. An error
  /// is reduced to its domain and code, because the description of a networking error can
  /// repeat the URL it failed for, and with it a token passed in the query.
  public var debugLogger: (@Sendable (String) -> Void)?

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
    pingInterval: Duration? = .seconds(30),
    pongTimeout: Duration = .seconds(15),
    maxUnreadBytes: Int = 64 * 1024 * 1024,
    debugLogger: (@Sendable (String) -> Void)? = nil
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
    self.pongTimeout = pongTimeout
    self.maxUnreadBytes = maxUnreadBytes
    self.debugLogger = debugLogger
  }

  /// The delay before the given attempt, before jitter. Attempt 0 is the first connection;
  /// attempt 1 is the first retry, and also the retry after a connection that stayed open for
  /// ``minUptime``.
  public func delay(forAttempt attempt: Int) -> Duration {
    guard attempt > 0 else { return .zero }
    let seconds = minReconnectionDelay.seconds * pow(reconnectionDelayGrowFactor, Double(attempt - 1))
    // The power overflows to infinity after enough attempts, and zero times infinity is not a
    // number. `Duration` traps on both, and on a large negative number.
    guard seconds.isFinite else { return maxReconnectionDelay }
    return .seconds(min(max(seconds, 0), maxReconnectionDelay.seconds))
  }
}

/// Why a connection ended or could not be opened.
public enum Disconnection: Sendable {
  /// The server refused the upgrade, or could not be reached.
  ///
  /// `retryAfter` is the server's `Retry-After` header, when it sent one. A policy can hand it
  /// to ``ReconnectionDecision/reconnectAfter(_:)`` instead of guessing how long to wait.
  case handshakeFailed(statusCode: Int?, retryAfter: Duration?)
  /// The handshake did not complete within ``ReconnectionOptions/connectionTimeout``.
  case connectionTimedOut
  /// The connection was closed, by the server or by this client.
  case closed(code: Int, reason: String?)
  /// The connection broke.
  case failed(any Error)
}

extension Disconnection: CustomStringConvertible {
  /// A description that is safe to log: it cannot repeat the URL of the request.
  ///
  /// `URLError` and other networking errors carry the failing URL, query included. Printing the
  /// error of ``failed(_:)`` itself still shows it.
  public var description: String {
    switch self {
    case .handshakeFailed(let statusCode, let retryAfter):
      let status = statusCode.map(String.init) ?? "no response"
      return retryAfter.map { "handshakeFailed(\(status), retryAfter: \($0))" } ?? "handshakeFailed(\(status))"
    case .connectionTimedOut:
      return "connectionTimedOut"
    case .closed(let code, let reason):
      return reason.map { "closed(\(code), \($0))" } ?? "closed(\(code))"
    case .failed(let error):
      let error = error as NSError
      return "failed(\(error.domain) \(error.code))"
    }
  }
}

/// What to do after a ``Disconnection``.
public enum ReconnectionDecision: Equatable, Sendable {
  /// Reconnect with the usual backoff.
  case reconnect
  /// Reconnect after this delay instead of the backoff, for example when the server is
  /// refusing the client and hammering it would not help.
  ///
  /// A delay of zero is honoured once. If that attempt does not lead to a connection that lasts
  /// for ``ReconnectionOptions/minUptime``, the next one waits for the usual backoff, so that a
  /// server that sends `Retry-After: 0` is not asked again and again without a pause.
  case reconnectAfter(Duration)
  /// Stop. The socket stays closed until ``ReconnectingWebSocket/connect()`` is called.
  case stop
}

/// What a socket reports to its observers.
public enum WebSocketEvent: Sendable {
  /// The connection is open. Sent again after every reconnection.
  ///
  /// `isReconnection` is `false` for the first connection this socket opens and `true` for
  /// every one after it. Anything the server only sends once, or anything that was missed
  /// while disconnected, is worth fetching again when it is `true`.
  case open(isReconnection: Bool)
  case message(WebSocketMessage)
  /// The connection ended. `willReconnect` is `false` when the socket has stopped.
  case disconnected(Disconnection, willReconnect: Bool)
}

/// What became of a message passed to ``ReconnectingWebSocket/sendReportingOutcome(_:)``.
public enum SendOutcome: Equatable, Sendable {
  /// The message was handed to an open connection.
  case sent
  /// No connection was open. The message is kept and goes out when the next one opens.
  case enqueued
  /// No connection was open and the options do not allow keeping the message. It is lost.
  case dropped
}

extension Duration {
  var seconds: Double {
    Double(components.seconds) + Double(components.attoseconds) / 1e18
  }
}
