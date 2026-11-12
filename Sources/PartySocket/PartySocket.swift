import Foundation

/// Where a party lives and how to reach it. The names match PartySocket for JavaScript.
public struct PartySocketOptions: Sendable {
  /// The host of the server, with or without a scheme, such as `party.example.com`.
  public var host: String
  /// The room to connect to.
  public var room: String
  /// The party to connect to.
  public var party: String
  /// The first path component.
  public var prefix: String
  /// Replaces `<prefix>/<party>/<room>` entirely when set.
  public var basePath: String?
  /// Extra path after the room, without a leading slash.
  public var path: String?
  /// `ws` or `wss`. Defaults to `ws` for localhost and private addresses and `wss` otherwise.
  public var scheme: String?
  /// The connection id, sent as `_pk`. Reconnections keep it, so the server can recognise a
  /// returning client.
  public var id: String
  /// Query items for each attempt, for example a fresh token.
  public var query: @Sendable () async throws -> [String: String]
  /// Addition: header fields for each attempt, for example `Authorization`. Browsers cannot
  /// set headers on a WebSocket, native clients can.
  public var headers: @Sendable () async throws -> [String: String]
  public var reconnection: ReconnectionOptions

  public init(
    host: String,
    room: String,
    party: String = "main",
    prefix: String = "parties",
    basePath: String? = nil,
    path: String? = nil,
    scheme: String? = nil,
    id: String = UUID().uuidString.lowercased(),
    query: @escaping @Sendable () async throws -> [String: String] = { [:] },
    headers: @escaping @Sendable () async throws -> [String: String] = { [:] },
    reconnection: ReconnectionOptions = ReconnectionOptions()
  ) {
    self.host = host
    self.room = room
    self.party = party
    self.prefix = prefix
    self.basePath = basePath
    self.path = path
    self.scheme = scheme
    self.id = id
    self.query = query
    self.headers = headers
    self.reconnection = reconnection
  }

  /// The URL of the party, without a query.
  public var partyURL: URL? {
    var host = self.host
    for scheme in ["https://", "http://", "wss://", "ws://"] where host.hasPrefix(scheme) {
      host.removeFirst(scheme.count)
    }
    if host.hasSuffix("/") { host.removeLast() }

    let scheme = self.scheme ?? (Self.isLocal(host) ? "ws" : "wss")
    let base = basePath ?? "\(prefix)/\(party)/\(room)"
    let extra = path.map { "/\($0)" } ?? ""
    return URL(string: "\(scheme)://\(host)/\(base)\(extra)")
  }

  static func isLocal(_ host: String) -> Bool {
    if host.hasPrefix("localhost:") || host.hasPrefix("127.0.0.1:") || host.hasPrefix("192.168.")
      || host.hasPrefix("10.") || host.hasPrefix("[::ffff:7f00:1]:")
    {
      return true
    }
    let parts = host.split(separator: ".")
    if parts.count > 1, parts[0] == "172", let second = Int(parts[1]) {
      return (16...31).contains(second)
    }
    return false
  }

  /// Builds the request for one attempt.
  public func makeRequest() async throws -> URLRequest {
    guard let partyURL, var components = URLComponents(url: partyURL, resolvingAgainstBaseURL: false) else {
      throw URLError(.badURL)
    }
    let query = try await query()
    components.queryItems =
      [URLQueryItem(name: "_pk", value: id)]
      + query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
    guard let url = components.url else { throw URLError(.badURL) }

    var request = URLRequest(url: url)
    for (field, value) in try await headers() {
      request.setValue(value, forHTTPHeaderField: field)
    }
    return request
  }
}

/// A client for [PartyKit](https://github.com/cloudflare/partykit) and PartyServer rooms.
///
/// ```swift
/// let socket = PartySocket(.init(host: "party.example.com", room: "lobby"))
/// await socket.send("hello")
/// for await event in socket.events { ... }
/// ```
///
/// This is an unofficial client. It speaks plain WebSocket and adds reconnection, so it also
/// works against any other WebSocket server through ``ReconnectingWebSocket``.
public final class PartySocket: Sendable {
  /// The connection id, sent to the server as `_pk`.
  public let id: String
  public let room: String
  public let party: String
  /// The reconnecting socket underneath.
  public let socket: ReconnectingWebSocket

  public init(
    _ options: PartySocketOptions,
    transport: any WebSocketTransport = URLSessionWebSocketTransport(),
    shouldReconnect: @escaping ReconnectingWebSocket.ReconnectionPolicy = { _ in .reconnect }
  ) {
    id = options.id
    room = options.room
    party = options.party
    socket = ReconnectingWebSocket(
      options: options.reconnection,
      transport: transport,
      shouldReconnect: shouldReconnect,
      request: { try await options.makeRequest() }
    )
  }

  /// The socket's events. See ``ReconnectingWebSocket/events``.
  public var events: AsyncStream<WebSocketEvent> { socket.events }

  public func send(_ text: String) async { await socket.send(text) }
  public func send(_ message: WebSocketMessage) async { await socket.send(message) }
  public func connect() async { await socket.connect() }
  public func reconnect() async { await socket.reconnect() }
  public func close(code: Int = 1000, reason: String? = nil) async {
    await socket.close(code: code, reason: reason)
  }
}
