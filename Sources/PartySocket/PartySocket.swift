import Foundation
import os

/// A client for [PartyKit](https://github.com/cloudflare/partykit) and PartyServer rooms.
///
/// ```swift
/// let socket = PartySocket(.init(host: "party.example.com", room: "lobby"))
/// socket.send("hello")
/// for await event in socket.events { ... }
/// ```
///
/// This is an unofficial client. It speaks plain WebSocket and adds reconnection, so it also
/// works against any other WebSocket server through ``ReconnectingWebSocket``.
public final class PartySocket: Sendable {
  /// The reconnecting socket underneath.
  public let socket: ReconnectingWebSocket

  private struct State: Sendable {
    var options: PartySocketOptions
    /// Goes up when the options lead somewhere else, so that a message is not delivered to a
    /// room it was not meant for.
    var destination = 0
  }
  private let state: OSAllocatedUnfairLock<State>

  /// Creates a socket and, unless ``ReconnectionOptions/startClosed`` is set, starts connecting.
  ///
  /// - Parameters:
  ///   - options: Where the party lives and how to reconnect to it.
  ///   - transport: What opens the connections.
  ///   - shouldReconnect: Called after every disconnection that this client did not ask for.
  ///     The default always reconnects.
  public init(
    _ options: PartySocketOptions,
    transport: any WebSocketTransport = URLSessionWebSocketTransport.shared,
    shouldReconnect: @escaping ReconnectingWebSocket.ReconnectionPolicy = { _ in .reconnect }
  ) {
    let state = OSAllocatedUnfairLock(initialState: State(options: options))
    self.state = state
    socket = ReconnectingWebSocket(
      options: options.reconnection,
      transport: transport,
      shouldReconnect: shouldReconnect,
      destination: { state.withLock { $0.destination } },
      addressedRequest: {
        let current = state.withLock { $0 }
        return (try await current.options.makeRequest(), current.destination)
      }
    )
    Self.warnAboutNames(in: options)
  }

  /// The connection id, sent to the server as `_pk`.
  public var id: String { state.withLock { $0.options.id } }
  /// The room this socket connects to.
  public var room: String { state.withLock { $0.options.room } }
  /// The party this socket connects to.
  public var party: String { state.withLock { $0.options.party } }
  /// The URL of the room, without the query. The same as `roomUrl` in PartySocket for
  /// JavaScript.
  public var roomURL: URL? { state.withLock { try? $0.options.roomURL() } }

  /// Changes where the socket connects to.
  ///
  /// The change applies to the next connection attempt. Call ``reconnect(code:reason:)`` to
  /// move an open socket over at once:
  ///
  /// ```swift
  /// socket.updateProperties { $0.room = "another-room" }
  /// socket.reconnect()
  /// ```
  ///
  /// A message only goes where the options led when it was sent. Messages that are still waiting
  /// when the address or the id changes are dropped at the next connection; take them out first
  /// with ``drainQueuedMessages()`` to send them again. Messages sent after the change wait for
  /// the next connection, also while the old one is still open.
  ///
  /// Changes to ``PartySocketOptions/reconnection`` are ignored; the reconnection options are
  /// fixed when the socket is created.
  public func updateProperties(_ update: @Sendable (inout PartySocketOptions) -> Void) {
    let updated = state.withLock { state -> PartySocketOptions in
      let previous = PartyAddress.destination(of: state.options)
      update(&state.options)
      if PartyAddress.destination(of: state.options) != previous { state.destination += 1 }
      return state.options
    }
    Self.warnAboutNames(in: updated)
  }

  /// The socket's events. See ``ReconnectingWebSocket/events``.
  public var events: AsyncStream<WebSocketEvent> { socket.events }

  /// Sends a text message. See ``ReconnectingWebSocket/send(_:)-(String)``.
  public func send(_ text: String) { socket.send(text) }
  /// Sends a message. See ``ReconnectingWebSocket/send(_:)-(WebSocketMessage)``.
  public func send(_ message: WebSocketMessage) { socket.send(message) }
  /// Starts connecting. See ``ReconnectingWebSocket/connect()``.
  public func connect() { socket.connect() }
  /// Closes the connection, if any, and connects again from scratch.
  public func reconnect(code: Int = 1000, reason: String? = nil) {
    socket.reconnect(code: code, reason: reason)
  }
  /// Closes the connection and stops reconnecting.
  public func close(code: Int = 1000, reason: String? = nil) { socket.close(code: code, reason: reason) }
  /// Pings the server now. See ``ReconnectingWebSocket/verifyConnection()``.
  public func verifyConnection() { socket.verifyConnection() }
  /// Removes and returns the messages that are waiting for a connection. See
  /// ``ReconnectingWebSocket/drainQueuedMessages()``.
  public func drainQueuedMessages() async -> [WebSocketMessage] { await socket.drainQueuedMessages() }

  private static let logger = Logger(subsystem: "PartySocket", category: "PartySocket")

  private static func warnAboutNames(in options: PartySocketOptions) {
    for warning in options.nameWarnings {
      logger.warning("\(warning, privacy: .public)")
    }
  }
}

extension PartySocket {
  /// The session ``fetch(_:session:configure:)`` uses unless it is given another one.
  ///
  /// `URLSession.shared` writes the URL with its query, the header fields and the response to a
  /// cache on disk. This one keeps cookies and credentials in memory and has no cache.
  public static let fetchSession: URLSession = {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.urlCache = nil
    return URLSession(configuration: configuration)
  }()

  /// Sends an HTTP request to a party, addressed the same way as a socket.
  ///
  /// ```swift
  /// let (data, response) = try await PartySocket.fetch(
  ///   .init(host: "party.example.com", room: "lobby")
  /// ) { request in
  ///   request.httpMethod = "POST"
  ///   request.httpBody = body
  /// }
  /// ```
  ///
  /// - Parameters:
  ///   - options: Where the party lives.
  ///   - session: The session that performs the request. The default stores nothing on disk and
  ///     does not share cookies with `URLSession.shared`.
  ///   - configure: Adjusts the request before it is sent, for example its method and body.
  /// - Returns: The body and the response.
  public static func fetch(
    _ options: PartyFetchOptions,
    session: URLSession = fetchSession,
    configure: (inout URLRequest) throws -> Void = { _ in }
  ) async throws -> (Data, URLResponse) {
    var request = try await options.makeRequest()
    try configure(&request)
    return try await session.data(for: request)
  }
}
