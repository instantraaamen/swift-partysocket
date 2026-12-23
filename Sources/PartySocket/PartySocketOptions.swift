import Foundation

/// What can go wrong when the address of a party is put together.
public enum PartySocketError: Error, Equatable, Sendable {
  /// ``PartySocketOptions/path`` starts with a slash. PartySocket for JavaScript rejects this
  /// too, because the slash is added for you.
  case pathStartsWithSlash
  /// The host, party, room and path do not form a URL, or the party or room name has a `.` or
  /// `..` between its slashes, which would lead to another path of the server.
  case invalidURL
}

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
  /// A host given with `wss://` or `https://` always gets `wss`.
  /// Called `protocol` in PartySocket for JavaScript.
  public var scheme: String?
  /// The connection id, sent as `_pk`. Reconnections keep it, so the server can recognise a
  /// returning client.
  public var id: String
  /// Query items for each attempt, for example a fresh token.
  public var query: @Sendable () async throws -> [String: String]
  /// The subprotocols to offer for each attempt, sent as `Sec-WebSocket-Protocol`.
  public var protocols: @Sendable () async throws -> [String]
  /// Whether to skip the warning for a party or room name that contains a slash.
  public var disableNameValidation: Bool
  /// Addition: header fields for each attempt, for example `Authorization`. Browsers cannot
  /// set headers on a WebSocket, native clients can.
  public var headers: @Sendable () async throws -> [String: String]
  /// How to reconnect. PartySocket for JavaScript takes these options at the top level.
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
    protocols: @escaping @Sendable () async throws -> [String] = { [] },
    disableNameValidation: Bool = false,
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
    self.protocols = protocols
    self.disableNameValidation = disableNameValidation
    self.headers = headers
    self.reconnection = reconnection
  }

  /// The URL of the room, without a query.
  public func roomURL() throws -> URL {
    try PartyAddress(
      host: host, room: room, party: party, prefix: prefix, basePath: basePath, path: path,
      scheme: scheme
    ).url(defaultScheme: "ws")
  }

  /// Builds the request for one attempt.
  public func makeRequest() async throws -> URLRequest {
    let url = try PartyAddress.appending(
      query: try await query(), defaults: [URLQueryItem(name: "_pk", value: id)], to: try roomURL())

    var request = URLRequest(url: url)
    for (field, value) in try await headers() {
      request.setValue(value, forHTTPHeaderField: field)
    }
    let protocols = try await protocols()
    if !protocols.isEmpty {
      request.setValue(protocols.joined(separator: ", "), forHTTPHeaderField: "Sec-WebSocket-Protocol")
    }
    return request
  }

  /// What PartySocket for JavaScript warns about on the console.
  var nameWarnings: [String] {
    guard !disableNameValidation else { return [] }
    var warnings: [String] = []
    if party.contains("/") {
      warnings.append(
        "PartySocket: the party name contains a forward slash, which may cause routing issues. "
          + "Use a name without slashes, or set disableNameValidation to silence this warning.")
    }
    if room.contains("/") {
      warnings.append(
        "PartySocket: the room name contains a forward slash, which may cause routing issues. "
          + "Use a name without slashes, or set disableNameValidation to silence this warning.")
    }
    return warnings
  }
}

/// Where to send an HTTP request to a party. The names match `PartyFetchOptions` in
/// PartySocket for JavaScript.
public struct PartyFetchOptions: Sendable {
  /// The host of the server, with or without a scheme.
  public var host: String
  /// The room to address.
  public var room: String
  /// The party to address.
  public var party: String
  /// The first path component.
  public var prefix: String
  /// Replaces `<prefix>/<party>/<room>` entirely when set.
  public var basePath: String?
  /// Extra path after the room, without a leading slash.
  public var path: String?
  /// `http` or `https`. Defaults to `http` for localhost and private addresses and `https`
  /// otherwise. A host given with `https://` or `wss://` always gets `https`. Called `protocol` in PartySocket for JavaScript.
  public var scheme: String?
  /// Query items for the request.
  public var query: @Sendable () async throws -> [String: String]

  public init(
    host: String,
    room: String,
    party: String = "main",
    prefix: String = "parties",
    basePath: String? = nil,
    path: String? = nil,
    scheme: String? = nil,
    query: @escaping @Sendable () async throws -> [String: String] = { [:] }
  ) {
    self.host = host
    self.room = room
    self.party = party
    self.prefix = prefix
    self.basePath = basePath
    self.path = path
    self.scheme = scheme
    self.query = query
  }

  /// Builds the request.
  public func makeRequest() async throws -> URLRequest {
    let base = try PartyAddress(
      host: host, room: room, party: party, prefix: prefix, basePath: basePath, path: path,
      scheme: scheme
    ).url(defaultScheme: "http")
    return URLRequest(url: try PartyAddress.appending(query: try await query(), defaults: [], to: base))
  }
}

/// The address rules shared by sockets and HTTP requests.
struct PartyAddress {
  var host: String
  var room: String
  var party: String
  var prefix: String
  var basePath: String?
  var path: String?
  var scheme: String?

  /// - Parameter defaultScheme: `ws` or `http`. An `s` is appended for hosts that are not local.
  func url(defaultScheme: String) throws -> URL {
    var host = self.host
    var asksForTLS = false
    for scheme in ["https://", "http://", "wss://", "ws://"] where host.hasPrefix(scheme) {
      host.removeFirst(scheme.count)
      asksForTLS = asksForTLS || scheme == "https://" || scheme == "wss://"
    }
    if host.hasSuffix("/") { host.removeLast() }

    if let path, path.hasPrefix("/") { throw PartySocketError.pathStartsWithSlash }

    let scheme = self.scheme ?? (!asksForTLS && Self.isLocal(host) ? defaultScheme : "\(defaultScheme)s")
    let base =
      try basePath.flatMap { $0.isEmpty ? nil : $0 }
      ?? "\(prefix.isEmpty ? "parties" : prefix)/\(Self.pathName(party))/\(Self.pathName(room))"
    let extra = path.flatMap { $0.isEmpty ? nil : "/\($0)" } ?? ""
    guard let url = URL(string: "\(scheme)://\(host)/\(base)\(extra)") else {
      throw PartySocketError.invalidURL
    }
    return url
  }

  /// A party or room name as it goes into the path.
  ///
  /// The name may come from a link that someone else wrote. Slashes and escapes stay as they
  /// are, as in PartySocket for JavaScript, but the name cannot climb out of its place in the
  /// path or cut the rest of it off.
  static func pathName(_ name: String) throws -> String {
    // Servers differ in when they undo escapes, so look at the name with all of them undone.
    // One at a time, because a broken escape elsewhere in the name makes Foundation give up.
    var decoded = name
    var previous: String
    repeat {
      previous = decoded
      for (escape, character) in [("%25", "%"), ("%2E", "."), ("%2F", "/"), ("%5C", "\\")] {
        decoded = decoded.replacingOccurrences(of: escape, with: character, options: .caseInsensitive)
      }
    } while decoded != previous
    let components = decoded.split(omittingEmptySubsequences: false) { $0 == "/" || $0 == "\\" }
    guard !components.contains(where: { $0 == "." || $0 == ".." }) else {
      throw PartySocketError.invalidURL
    }
    return name.replacingOccurrences(of: "?", with: "%3F").replacingOccurrences(of: "#", with: "%23")
  }

  /// Whether the host is this machine or an address of a private network. A name such as
  /// `10.example.com` is neither.
  static func isLocal(_ host: String) -> Bool {
    if host.hasPrefix("localhost:") || host.hasPrefix("127.0.0.1:") || host.hasPrefix("[::ffff:7f00:1]:") {
      return true
    }
    let address = host.prefix { $0 != ":" && $0 != "/" }
    let parts = address.split(separator: ".", omittingEmptySubsequences: false).map { part in
      part.utf8.allSatisfy { (48...57).contains($0) } ? UInt8(part) : nil
    }
    guard parts.count == 4, !parts.contains(nil), let first = parts[0], let second = parts[1] else { return false }
    switch first {
    case 10: return true
    case 172: return (16...31).contains(second)
    case 192: return second == 168
    default: return false
    }
  }

  /// What decides who receives a message: the address and the connection id.
  static func destination(of options: PartySocketOptions) -> [String?] {
    [
      options.host, options.room, options.party, options.prefix, options.basePath, options.path, options.scheme,
      options.id,
    ]
  }

  /// Appends `defaults` and then `query`, sorted by name so that the URL is stable.
  static func appending(query: [String: String], defaults: [URLQueryItem], to url: URL) throws -> URL {
    guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
      throw PartySocketError.invalidURL
    }
    let items = defaults + query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
    components.queryItems = items.isEmpty ? nil : items
    // A plus is allowed in a query, and most servers read it as a space. Tokens in base64 have it.
    components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
    guard let url = components.url else { throw PartySocketError.invalidURL }
    return url
  }
}
