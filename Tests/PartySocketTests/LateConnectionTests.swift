import Foundation
import Testing
import os

@testable import PartySocket

/// Ignores cancellation and opens the connection only when it is told to.
private final class LateTransport: WebSocketTransport, Sendable {
  let connection = FakeConnection()
  private let gate = AsyncStream.makeStream(of: Void.self)
  private let attempts = OSAllocatedUnfairLock(initialState: 0)

  func openNow() { gate.continuation.finish() }

  func connect(_ request: URLRequest) async throws -> any WebSocketConnection {
    let attempt = attempts.withLock { attempts -> Int in
      attempts += 1
      return attempts
    }
    guard attempt == 1 else {
      try await Task.sleep(for: .seconds(3600))
      throw CancellationError()
    }
    let stream = gate.stream
    await Task.detached { for await _ in stream {} }.value
    return connection
  }
}

@Suite struct LateConnectionTests {
  /// The server would keep a connection nobody reads from until it notices by itself.
  @Test func closesAConnectionThatOpensAfterTheTimeout() async throws {
    let transport = LateTransport()
    let options = ReconnectionOptions(connectionTimeout: .milliseconds(20), startClosed: true)
    let socket = ReconnectingWebSocket(options: options, transport: transport) {
      URLRequest(url: URL(string: "ws://example.com")!)
    }
    socket.connect()
    try await Task.sleep(for: .milliseconds(100))
    transport.openNow()
    try await eventually { transport.connection.closeCode != nil }
    #expect(transport.connection.closeCode == 1000)
    socket.close()
  }
}
