import CryptoKit
import Foundation
import Network
import Testing
import os

@testable import PartySocket

/// A WebSocket echo server on a local port. Sending it "close" makes it close the connection
/// with code 1001; anything else is echoed back.
final class EchoServer: @unchecked Sendable {
  private let listener: NWListener
  private let queue = DispatchQueue(label: "echo-server")
  private let paths = OSAllocatedUnfairLock(initialState: [String]())

  var requestedPaths: [String] { paths.withLock { $0 } }
  var port: UInt16 { listener.port?.rawValue ?? 0 }

  init() throws {
    let webSocket = NWProtocolWebSocket.Options()
    webSocket.autoReplyPing = true
    webSocket.setClientRequestHandler(queue) { [paths] _, headers in
      // The request line is not exposed, so the test sends the path again in a header.
      if let path = headers.first(where: { $0.name.lowercased() == "x-path" })?.value {
        paths.withLock { $0.append(path) }
      }
      return NWProtocolWebSocket.Response(status: .accept, subprotocol: nil)
    }
    let parameters = NWParameters.tcp
    parameters.defaultProtocolStack.applicationProtocols.insert(webSocket, at: 0)
    listener = try NWListener(using: parameters, on: .any)

    listener.newConnectionHandler = { [queue] connection in
      connection.start(queue: queue)
      Self.receive(on: connection)
    }
  }

  func start() async throws {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
      let resumed = OSAllocatedUnfairLock(initialState: false)
      listener.stateUpdateHandler = { state in
        let result: Result<Void, any Error>?
        switch state {
        case .ready: result = .success(())
        case .failed(let error): result = .failure(error)
        default: result = nil
        }
        guard let result, resumed.withLock({ done in defer { done = true }; return !done }) else { return }
        continuation.resume(with: result)
      }
      listener.start(queue: queue)
    }
  }

  func stop() {
    listener.cancel()
  }

  private static func receive(on connection: NWConnection) {
    connection.receiveMessage { data, context, _, error in
      guard error == nil, let data,
        let metadata = context?.protocolMetadata(definition: NWProtocolWebSocket.definition)
          as? NWProtocolWebSocket.Metadata
      else {
        connection.cancel()
        return
      }
      if metadata.opcode == .text {
        if String(decoding: data, as: UTF8.self) == "close" {
          let close = NWProtocolWebSocket.Metadata(opcode: .close)
          close.closeCode = .protocolCode(.goingAway)
          let context = NWConnection.ContentContext(identifier: "close", metadata: [close])
          connection.send(content: nil, contentContext: context, completion: .contentProcessed { _ in
            connection.cancel()
          })
          return
        }
        let reply = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "echo", metadata: [reply])
        connection.send(content: data, contentContext: context, completion: .idempotent)
      }
      receive(on: connection)
    }
  }
}

@Suite(.serialized) struct URLSessionTransportTests {
  private func options(port: UInt16) -> PartySocketOptions {
    PartySocketOptions(
      host: "127.0.0.1:\(port)",
      room: "lobby",
      id: "client-1",
      headers: { ["X-Path": "/parties/main/lobby"] },
      reconnection: ReconnectionOptions(
        minReconnectionDelay: .milliseconds(50),
        maxReconnectionDelay: .milliseconds(200),
        connectionTimeout: .seconds(2),
        startClosed: true,
        pingInterval: .milliseconds(100)
      )
    )
  }

  @Test func echoesReconnectsAndPings() async throws {
    let server = try EchoServer()
    try await server.start()
    defer { server.stop() }

    let transport = URLSessionWebSocketTransport()
    defer { transport.invalidate() }
    let socket = PartySocket(options(port: server.port), transport: transport)
    let log = EventLog(socket.socket)
    socket.connect()
    try await eventually { log.entries == ["open"] }

    socket.send("hello")
    try await eventually { log.entries == ["open", "message:hello"] }

    // Pings go out every 100 ms; a connection that survives several of them is being answered.
    try await Task.sleep(for: .milliseconds(350))
    #expect(log.entries == ["open", "message:hello"])

    socket.send("close")
    try await eventually { log.entries.filter { $0 == "open" }.count == 2 }
    #expect(log.entries.contains("disconnected:closed(1001):retry"))

    socket.send("again")
    try await eventually { log.entries.last == "message:again" }
    #expect(server.requestedPaths == ["/parties/main/lobby", "/parties/main/lobby"])

    socket.close()
    try await eventually { log.entries.last == "disconnected:closed(1000):stop" }
  }

  /// What a phone sees after it changed networks: the handshake was fine, and then nothing.
  @Test func reconnectsWhenTheServerGoesSilent() async throws {
    let listener = try NWListener(using: .tcp, on: .any)
    let ready = OSAllocatedUnfairLock(initialState: false)
    let connections = OSAllocatedUnfairLock(initialState: [NWConnection]())
    listener.stateUpdateHandler = { state in if case .ready = state { ready.withLock { $0 = true } } }
    listener.newConnectionHandler = { connection in
      connections.withLock { $0.append(connection) }
      connection.start(queue: .global())
      connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, _, _ in
        let request = String(decoding: data ?? Data(), as: UTF8.self)
        let key =
          request.components(separatedBy: "\r\n")
          .first { $0.lowercased().hasPrefix("sec-websocket-key:") }?
          .drop { $0 != ":" }.dropFirst().trimmingCharacters(in: .whitespaces) ?? ""
        let digest = Insecure.SHA1.hash(data: Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))
        let response =
          "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
          + "Sec-WebSocket-Accept: \(Data(digest).base64EncodedString())\r\n\r\n"
        // Nothing is read or written after this.
        connection.send(content: Data(response.utf8), completion: .idempotent)
      }
    }
    listener.start(queue: .global())
    defer {
      listener.cancel()
      connections.withLock { $0.forEach { $0.cancel() } }
    }
    try await eventually { ready.withLock { $0 } }

    let transport = URLSessionWebSocketTransport()
    defer { transport.invalidate() }
    var options = options(port: try #require(listener.port?.rawValue))
    options.reconnection.pongTimeout = .milliseconds(200)
    let socket = PartySocket(options, transport: transport)
    let log = EventLog(socket.socket)
    socket.connect()
    try await eventually { log.openIsReconnection.count >= 2 }
    #expect(log.entries.contains("disconnected:closed(1001):retry"))
    socket.close()
  }

  /// The header fields and the messages must not go to a host the app did not choose.
  @Test func doesNotFollowARedirect() async throws {
    let target = try EchoServer()
    try await target.start()
    defer { target.stop() }

    let listener = try NWListener(using: .tcp, on: .any)
    let ready = OSAllocatedUnfairLock(initialState: false)
    let location = "http://127.0.0.1:\(target.port)/elsewhere"
    listener.stateUpdateHandler = { state in if case .ready = state { ready.withLock { $0 = true } } }
    listener.newConnectionHandler = { connection in
      connection.start(queue: .global())
      connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { _, _, _, _ in
        let response = "HTTP/1.1 302 Found\r\nLocation: \(location)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
      }
    }
    listener.start(queue: .global())
    defer { listener.cancel() }
    try await eventually { ready.withLock { $0 } }

    let transport = URLSessionWebSocketTransport()
    defer { transport.invalidate() }
    let port = try #require(listener.port?.rawValue)
    let socket = PartySocket(options(port: port), transport: transport, shouldReconnect: { _ in .stop })
    let log = EventLog(socket.socket)
    socket.connect()
    try await eventually { log.entries == ["disconnected:handshake(302):stop"] }
    #expect(target.requestedPaths.isEmpty)
  }

  @Test func reportsARefusedConnection() async throws {
    // Nothing listens on the port once the server has stopped.
    let server = try EchoServer()
    try await server.start()
    let port = server.port
    server.stop()
    try await Task.sleep(for: .milliseconds(100))

    let transport = URLSessionWebSocketTransport()
    defer { transport.invalidate() }
    let socket = PartySocket(options(port: port), transport: transport, shouldReconnect: { _ in .stop })
    let log = EventLog(socket.socket)
    socket.connect()
    try await eventually { log.entries == ["disconnected:handshake(nil):stop"] }
  }
}
