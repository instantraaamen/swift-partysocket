import Foundation

/// A WebSocket message.
public enum WebSocketMessage: Equatable, Sendable {
  case text(String)
  case data(Data)
}

/// Thrown by ``WebSocketConnection/receive()`` when the peer closed the connection.
public struct WebSocketCloseError: Error, Equatable, Sendable {
  public var code: Int
  public var reason: String?

  public init(code: Int, reason: String? = nil) {
    self.code = code
    self.reason = reason
  }
}

/// Thrown by ``WebSocketTransport/connect(_:)`` when the connection could not be opened.
public struct WebSocketHandshakeError: Error, Sendable {
  /// The HTTP status the server answered with, when it answered at all.
  public var statusCode: Int?
  /// The `Retry-After` header of the answer, when there was one.
  public var retryAfter: Duration?
  public var underlying: (any Error)?

  public init(statusCode: Int?, retryAfter: Duration? = nil, underlying: (any Error)? = nil) {
    self.statusCode = statusCode
    self.retryAfter = retryAfter
    self.underlying = underlying
  }

  /// The longest wait read from a `Retry-After` header, in seconds.
  private static let longestRetryAfter: Double = 86_400

  /// Reads a `Retry-After` header, which is either a whole number of seconds or an HTTP date.
  ///
  /// Anything else is ignored. A wait of more than a day is returned as one day: the header
  /// comes from the server, and a `Duration` traps on a number too large for it.
  public static func retryAfter(fromHeader value: String?, now: Date = Date()) -> Duration? {
    guard let value = value?.trimmingCharacters(in: .whitespaces), !value.isEmpty else { return nil }
    // RFC 9110 allows digits only. `Double` on its own also reads "inf", "nan" and "1e30".
    if value.utf8.allSatisfy({ (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }) {
      return Double(value).map { .seconds(min($0, longestRetryAfter)) }
    }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(identifier: "GMT")
    formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
    guard let date = formatter.date(from: value) else { return nil }
    return .seconds(min(max(0, date.timeIntervalSince(now)), longestRetryAfter))
  }
}

/// Opens WebSocket connections. The default is ``URLSessionWebSocketTransport``; tests can
/// supply their own.
public protocol WebSocketTransport: Sendable {
  /// Opens a connection and returns once the handshake has completed.
  ///
  /// - Throws: ``WebSocketHandshakeError`` when the server refuses the upgrade.
  func connect(_ request: URLRequest) async throws -> any WebSocketConnection
}

/// One open WebSocket connection.
public protocol WebSocketConnection: Sendable {
  /// Queues a message. Messages go out in the order they were queued. A failure surfaces as an
  /// error from ``receive()``.
  func send(_ message: WebSocketMessage)

  /// Waits for the next message.
  ///
  /// - Throws: ``WebSocketCloseError`` when the peer closed the connection, or another error
  ///   when the connection broke.
  func receive() async throws -> WebSocketMessage

  /// Sends a ping and waits for the pong.
  func ping() async throws

  /// Closes the connection.
  func close(code: Int, reason: String?)
}
