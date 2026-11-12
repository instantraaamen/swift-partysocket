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
  public var underlying: (any Error)?

  public init(statusCode: Int?, underlying: (any Error)? = nil) {
    self.statusCode = statusCode
    self.underlying = underlying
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
