import Foundation
import Testing

@testable import PartySocket

private let timeout = Duration.seconds(4)
private let uptime = Duration.seconds(5)
private let pingInterval = Duration.seconds(30)

@Suite struct ReconnectingWebSocketTests {
  /// A socket that starts closed, so that the test can subscribe before anything happens.
  private func makeSocket(
    _ transport: FakeTransport,
    hanging: Set<Duration> = [timeout, uptime],
    options: (inout ReconnectionOptions) -> Void = { _ in },
    shouldReconnect: @escaping ReconnectingWebSocket.ReconnectionPolicy = { _ in .reconnect }
  ) -> (ReconnectingWebSocket, FakeSleeper, EventLog) {
    var reconnection = ReconnectionOptions(startClosed: true, pingInterval: nil)
    options(&reconnection)
    let sleeper = FakeSleeper(hanging: hanging)
    let socket = ReconnectingWebSocket(
      options: reconnection,
      transport: transport,
      shouldReconnect: shouldReconnect,
      sleep: sleeper.sleep,
      request: { URLRequest(url: URL(string: "wss://example.com/parties/main/room")!) }
    )
    return (socket, sleeper, EventLog(socket))
  }

  @Test func opensAndDeliversMessages() async throws {
    let connection = FakeConnection()
    let (socket, _, log) = makeSocket(FakeTransport([.open(connection)]))
    await socket.connect()
    try await eventually { log.entries == ["open"] }
    #expect(await socket.readyState == .open)

    connection.deliver("hello")
    try await eventually { log.entries == ["open", "message:hello"] }

    await socket.send("hi")
    #expect(connection.sent == [.text("hi")])
  }

  @Test func backsOffLikePartySocket() async throws {
    let connection = FakeConnection()
    let transport = FakeTransport([.refuse(nil), .refuse(nil), .refuse(nil), .refuse(nil), .open(connection)])
    let (socket, sleeper, log) = makeSocket(transport)
    await socket.connect()
    try await eventually { log.entries.last == "open" }

    // The first attempt and the timeout watchdogs are not backoff delays.
    let backoff = sleeper.delays.filter { $0 != timeout && $0 != uptime }.map(\.seconds)
    let expected = [3, 3.9, 5.07, 6.591]
    #expect(backoff.count == expected.count)
    for (actual, wanted) in zip(backoff, expected) {
      #expect(abs(actual - wanted) < 0.0001)
    }
    #expect(await socket.retryCount == 4)
  }

  @Test func delayIsCappedAndStartsAtZero() {
    let options = ReconnectionOptions()
    #expect(options.delay(forAttempt: 0) == .zero)
    #expect(options.delay(forAttempt: 1) == .seconds(3))
    #expect(options.delay(forAttempt: 50) == .seconds(10))
  }

  @Test func reconnectsAfterTheServerCloses() async throws {
    let first = FakeConnection()
    let second = FakeConnection()
    let transport = FakeTransport([.open(first), .open(second)])
    let (socket, _, log) = makeSocket(transport)
    await socket.connect()
    try await eventually { log.entries == ["open"] }

    first.serverClose(code: 1012)
    try await eventually { log.entries == ["open", "disconnected:closed(1012):retry", "open"] }
    #expect(transport.requests.count == 2)

    // Nothing from the first connection can reach the socket any more.
    second.deliver("fresh")
    try await eventually { log.entries.last == "message:fresh" }
  }

  private func backoff(_ sleeper: FakeSleeper) -> [Double] {
    sleeper.delays.filter { $0 != timeout && $0 != uptime }.map { ($0.seconds * 1000).rounded() / 1000 }
  }

  @Test func shortLivedConnectionsKeepBackingOff() async throws {
    let first = FakeConnection()
    let transport = FakeTransport([.refuse(nil), .refuse(nil), .open(first), .open(FakeConnection())])
    // minUptime never elapses, so the open does not reset the retry count.
    let (socket, sleeper, log) = makeSocket(transport)
    await socket.connect()
    try await eventually { log.entries.last == "open" }
    first.breakConnection()
    try await eventually { log.entries.filter { $0 == "open" }.count == 2 }
    #expect(backoff(sleeper) == [3, 3.9, 5.07])
  }

  @Test func stableConnectionsStartOverAtTheMinimumDelay() async throws {
    let first = FakeConnection()
    let transport = FakeTransport([.refuse(nil), .refuse(nil), .open(first), .open(FakeConnection())])
    let (socket, sleeper, log) = makeSocket(transport, hanging: [timeout])
    await socket.connect()
    try await eventually { log.entries.last == "open" }
    try await eventually { await socket.retryCount == 0 }
    first.breakConnection()
    try await eventually { log.entries.filter { $0 == "open" }.count == 2 }
    #expect(backoff(sleeper) == [3, 3.9, 3])
  }

  @Test func policyCanStop() async throws {
    let transport = FakeTransport([.refuse(404), .open(FakeConnection())])
    let (socket, _, log) = makeSocket(
      transport,
      shouldReconnect: { disconnection in
        if case .handshakeFailed(statusCode: 404) = disconnection { return .stop }
        return .reconnect
      })
    await socket.connect()
    try await eventually { log.entries == ["disconnected:handshake(404):stop"] }
    try await Task.sleep(for: .milliseconds(20))
    #expect(transport.requests.count == 1)
    #expect(await socket.readyState == .closed)

    // The socket can be started again by hand.
    await socket.connect()
    try await eventually { log.entries.last == "open" }
  }

  @Test func policyCanChooseTheDelay() async throws {
    let transport = FakeTransport([.refuse(403), .open(FakeConnection())])
    let (socket, sleeper, log) = makeSocket(
      transport,
      shouldReconnect: { disconnection in
        if case .handshakeFailed(statusCode: 403) = disconnection { return .reconnectAfter(.seconds(60)) }
        return .reconnect
      })
    await socket.connect()
    try await eventually { log.entries.last == "open" }
    let backoff = sleeper.delays.filter { $0 != timeout && $0 != uptime }
    #expect(backoff == [.seconds(60)])
  }

  @Test func handshakeTimesOut() async throws {
    // The transport hangs, and the timeout is the only delay that elapses.
    let (socket, _, log) = makeSocket(FakeTransport(), hanging: [uptime, .seconds(3)])
    await socket.connect()
    try await eventually { log.entries == ["disconnected:timeout:retry"] }
    await socket.close()
  }

  @Test func givesUpAfterMaxRetries() async throws {
    let transport = FakeTransport([.refuse(nil), .refuse(nil), .refuse(nil)])
    let (socket, _, log) = makeSocket(transport, options: { $0.maxRetries = 1 })
    await socket.connect()
    try await eventually { log.entries.count == 2 }
    #expect(log.entries == ["disconnected:handshake(nil):retry", "disconnected:handshake(nil):stop"])
    try await Task.sleep(for: .milliseconds(20))
    #expect(transport.requests.count == 2)
  }

  @Test func queuesMessagesUntilOpen() async throws {
    let connection = FakeConnection()
    let (socket, _, log) = makeSocket(FakeTransport([.open(connection)]))
    await socket.send("a")
    await socket.send("b")
    await socket.connect()
    try await eventually { log.entries == ["open"] }
    #expect(connection.sent == [.text("a"), .text("b")])
  }

  @Test func dropsMessagesWhenQueueingIsOff() async throws {
    let connection = FakeConnection()
    let (socket, _, log) = makeSocket(FakeTransport([.open(connection)]), options: { $0.maxEnqueuedMessages = 0 })
    await socket.send("stale")
    await socket.connect()
    try await eventually { log.entries == ["open"] }
    #expect(connection.sent.isEmpty)
  }

  @Test func failedPingReconnects() async throws {
    let first = FakeConnection()
    first.failPings()
    let transport = FakeTransport([.open(first), .open(FakeConnection())])
    let (socket, _, log) = makeSocket(transport, options: { $0.pingInterval = pingInterval })
    await socket.connect()
    try await eventually { log.entries.filter { $0 == "open" }.count == 2 }
    #expect(first.closeCode == 1001)
    #expect(log.entries.contains("disconnected:closed(1001):retry"))
    await socket.close()
  }

  @Test func closeStopsEverything() async throws {
    let connection = FakeConnection()
    let transport = FakeTransport([.open(connection), .open(FakeConnection())])
    let (socket, _, log) = makeSocket(transport)
    await socket.connect()
    try await eventually { log.entries == ["open"] }

    await socket.close(code: 1000, reason: "bye")
    try await eventually { log.entries == ["open", "disconnected:closed(1000):stop"] }
    try await Task.sleep(for: .milliseconds(20))
    #expect(connection.closeCode == 1000)
    #expect(transport.requests.count == 1)
    #expect(log.entries.count == 2)
  }

  @Test func reconnectReplacesTheConnection() async throws {
    let first = FakeConnection()
    let second = FakeConnection()
    let (socket, _, log) = makeSocket(FakeTransport([.open(first), .open(second)]))
    await socket.connect()
    try await eventually { log.entries == ["open"] }

    await socket.reconnect()
    try await eventually { log.entries == ["open", "disconnected:closed(1000):stop", "open"] }
    #expect(first.closeCode == 1000)
    await socket.send("to the new one")
    #expect(second.sent == [.text("to the new one")])
    #expect(first.sent.isEmpty)
  }
}

@Suite struct PartySocketOptionsTests {
  @Test func buildsThePartyURL() {
    #expect(
      PartySocketOptions(host: "app.example.dev", room: "lobby").partyURL?.absoluteString
        == "wss://app.example.dev/parties/main/lobby")
    #expect(
      PartySocketOptions(host: "https://app.example.dev/", room: "lobby", party: "chat", path: "extra")
        .partyURL?.absoluteString == "wss://app.example.dev/parties/chat/lobby/extra")
    #expect(
      PartySocketOptions(host: "app.example.dev", room: "lobby", basePath: "ws/lobby")
        .partyURL?.absoluteString == "wss://app.example.dev/ws/lobby")
  }

  @Test func usesPlainWebSocketsLocally() {
    for host in ["localhost:8787", "127.0.0.1:8787", "192.168.1.5:8787", "10.0.0.2", "172.16.0.9"] {
      #expect(PartySocketOptions(host: host, room: "r").partyURL?.scheme == "ws")
    }
    #expect(PartySocketOptions(host: "172.32.0.1", room: "r").partyURL?.scheme == "wss")
    #expect(PartySocketOptions(host: "localhost:8787", room: "r", scheme: "wss").partyURL?.scheme == "wss")
  }

  @Test func requestCarriesIdQueryAndHeaders() async throws {
    let options = PartySocketOptions(
      host: "app.example.dev",
      room: "lobby",
      id: "client-1",
      query: { ["token": "abc"] },
      headers: { ["Authorization": "Bearer xyz"] }
    )
    let request = try await options.makeRequest()
    #expect(request.url?.absoluteString == "wss://app.example.dev/parties/main/lobby?_pk=client-1&token=abc")
    #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer xyz")
  }
}
