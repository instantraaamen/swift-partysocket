import Foundation
import Testing
import os

@testable import PartySocket

extension PartySocketOptions {
  var roomURLString: String? { (try? roomURL())?.absoluteString }
  var roomURLScheme: String? { (try? roomURL())?.scheme }
}

/// Behaviour that is checked against PartySocket for JavaScript, option by option.
@Suite struct PartySocketParityTests {
  @Test func defaultsMatchTheJavaScriptClient() {
    let options = ReconnectionOptions()
    #expect(options.minReconnectionDelay == .seconds(3))
    #expect(options.maxReconnectionDelay == .seconds(10))
    #expect(options.reconnectionDelayGrowFactor == 1.3)
    #expect(options.minUptime == .seconds(5))
    #expect(options.connectionTimeout == .seconds(4))
    #expect(options.maxRetries == .max)
    #expect(options.maxEnqueuedMessages == .max)
    #expect(options.startClosed == false)
    // The additions change nothing unless they are asked for, except the keep-alive ping.
    #expect(options.enqueuesOnlyWhileConnecting == false)
    #expect(options.jitter == nil)
    #expect(options.debugLogger == nil)
  }

  @Test func delaysFollowTheJavaScriptFormula() {
    let options = ReconnectionOptions()
    // min * grow^(retry - 1), capped at max. Retry 0 is the first connection.
    let expected: [Double] = [0, 3, 3.9, 5.07, 6.591, 8.5683, 10, 10]
    for (attempt, seconds) in expected.enumerated() {
      #expect(abs(options.delay(forAttempt: attempt).seconds - seconds) < 0.0001)
    }
  }

  @Test func defaultsToTheMainPartyAndThePartiesPrefix() throws {
    let url = try PartySocketOptions(host: "app.example.dev", room: "lobby").roomURL()
    #expect(url.absoluteString == "wss://app.example.dev/parties/main/lobby")
  }

  @Test func rejectsAPathThatStartsWithASlash() {
    let options = PartySocketOptions(host: "app.example.dev", room: "lobby", path: "/extra")
    #expect(throws: PartySocketError.pathStartsWithSlash) { try options.roomURL() }
  }

  @Test func offersSubprotocols() async throws {
    let options = PartySocketOptions(host: "app.example.dev", room: "lobby", protocols: { ["v2", "v1"] })
    let request = try await options.makeRequest()
    #expect(request.value(forHTTPHeaderField: "Sec-WebSocket-Protocol") == "v2, v1")

    let none = try await PartySocketOptions(host: "app.example.dev", room: "lobby").makeRequest()
    #expect(none.value(forHTTPHeaderField: "Sec-WebSocket-Protocol") == nil)
  }

  @Test func warnsAboutSlashesInNames() {
    #expect(PartySocketOptions(host: "h", room: "lobby").nameWarnings.isEmpty)
    #expect(PartySocketOptions(host: "h", room: "a/b").nameWarnings.count == 1)
    #expect(PartySocketOptions(host: "h", room: "a/b", party: "c/d").nameWarnings.count == 2)
    #expect(PartySocketOptions(host: "h", room: "a/b", disableNameValidation: true).nameWarnings.isEmpty)
  }

  @Test func fetchAddressesThePartyOverHTTP() async throws {
    let remote = try await PartyFetchOptions(
      host: "app.example.dev", room: "lobby", party: "chat", path: "state", query: { ["since": "42"] }
    ).makeRequest()
    #expect(remote.url?.absoluteString == "https://app.example.dev/parties/chat/lobby/state?since=42")

    let local = try await PartyFetchOptions(host: "localhost:8787", room: "lobby").makeRequest()
    #expect(local.url?.absoluteString == "http://localhost:8787/parties/main/lobby")
  }

  @Test func updatePropertiesMovesTheNextConnection() async throws {
    let first = FakeConnection()
    let second = FakeConnection()
    let transport = FakeTransport([.open(first), .open(second)])
    let socket = PartySocket(
      PartySocketOptions(
        host: "app.example.dev", room: "lobby", id: "client-1",
        reconnection: ReconnectionOptions(startClosed: true, pingInterval: nil)),
      transport: transport
    )
    let log = EventLog(socket.socket)

    socket.connect()
    try await eventually { log.entries.filter { $0 == "open" }.count == 1 }
    #expect(socket.roomURL?.absoluteString == "wss://app.example.dev/parties/main/lobby")

    socket.updateProperties { $0.room = "garden" }
    #expect(socket.room == "garden")
    socket.reconnect()
    try await eventually { log.entries.filter { $0 == "open" }.count == 2 }

    #expect(
      transport.requests.map { $0.url?.absoluteString } == [
        "wss://app.example.dev/parties/main/lobby?_pk=client-1",
        "wss://app.example.dev/parties/main/garden?_pk=client-1",
      ])
  }

  /// PartySocket for JavaScript sends what was waiting for one room to the next one.
  @Test func aWaitingMessageDoesNotFollowToAnotherRoom() async throws {
    let connection = FakeConnection()
    let transport = FakeTransport([.open(connection)])
    let socket = PartySocket(
      PartySocketOptions(
        host: "app.example.dev", room: "lobby", id: "client-1",
        reconnection: ReconnectionOptions(startClosed: true, pingInterval: nil)),
      transport: transport)
    let log = EventLog(socket.socket)
    socket.send("for the lobby")
    socket.updateProperties { $0.room = "garden" }
    socket.send("for the garden")
    // A fresh token does not change who receives a message.
    socket.updateProperties { $0.query = { ["token": "fresh"] } }
    socket.connect()
    try await eventually { log.entries == ["open"] }
    #expect(connection.sent == [.text("for the garden")])
  }

  @Test func aMessageSentDuringTheHandshakeDoesNotFollowEither() async throws {
    let connection = FakeConnection()
    let transport = FakeTransport([.hang, .open(connection)])
    let socket = PartySocket(
      PartySocketOptions(
        host: "app.example.dev", room: "lobby",
        reconnection: ReconnectionOptions(startClosed: true, pingInterval: nil)),
      transport: transport)
    let log = EventLog(socket.socket)
    socket.connect()
    try await eventually { transport.requests.count == 1 }
    socket.send("for the lobby")
    socket.updateProperties { $0.room = "garden" }
    socket.reconnect()
    socket.send("for the garden")
    try await eventually { log.entries == ["open"] }
    try await eventually { connection.sent == [.text("for the garden")] }
  }

  /// Between the change and the reconnection the old connection is still open.
  @Test func aMessageForTheNextRoomDoesNotGoToThisOne() async throws {
    let first = FakeConnection()
    let second = FakeConnection()
    let socket = PartySocket(
      PartySocketOptions(
        host: "app.example.dev", room: "lobby",
        reconnection: ReconnectionOptions(startClosed: true, pingInterval: nil)),
      transport: FakeTransport([.open(first), .open(second)]))
    let log = EventLog(socket.socket)
    socket.connect()
    try await eventually { log.entries == ["open"] }
    socket.updateProperties { $0.room = "garden" }
    #expect(await socket.socket.sendReportingOutcome(.text("for the garden")) == .enqueued)
    socket.reconnect()
    try await eventually { second.sent == [.text("for the garden")] }
    #expect(first.sent.isEmpty)
  }

  @Test func drainsMessagesThatNeverLeft() async throws {
    let socket = ReconnectingWebSocket(
      options: ReconnectionOptions(startClosed: true, pingInterval: nil),
      transport: FakeTransport(),
      request: { URLRequest(url: URL(string: "wss://example.com/parties/main/room")!) }
    )
    socket.send("one")
    socket.send("two")
    #expect(await socket.drainQueuedMessages() == [.text("one"), .text("two")])
    #expect(await socket.drainQueuedMessages().isEmpty)
  }

  @Test func debugLoggerSeesTheSteps() async throws {
    let lines = OSAllocatedUnfairLock(initialState: [String]())
    let transport = FakeTransport([.open(FakeConnection())])
    let socket = ReconnectingWebSocket(
      options: ReconnectionOptions(
        startClosed: true, pingInterval: nil,
        debugLogger: { line in lines.withLock { $0.append(line) } }),
      transport: transport,
      request: { URLRequest(url: URL(string: "wss://example.com/parties/main/room")!) }
    )
    let log = EventLog(socket)
    socket.connect()
    try await eventually { log.entries.filter { $0 == "open" }.count == 1 }
    let seen = lines.withLock { $0 }
    #expect(seen.contains { $0.hasPrefix("connect 0") })
    #expect(seen.contains("open"))
  }

  @Test func sendReportsWhatBecameOfTheMessage() async throws {
    let connection = FakeConnection()
    let socket = ReconnectingWebSocket(
      options: ReconnectionOptions(maxEnqueuedMessages: 1, startClosed: true, pingInterval: nil),
      transport: FakeTransport([.open(connection)]),
      request: { URLRequest(url: URL(string: "wss://example.com/parties/main/room")!) }
    )
    let log = EventLog(socket)

    #expect(await socket.sendReportingOutcome(.text("one")) == .enqueued)
    #expect(await socket.sendReportingOutcome(.text("two")) == .dropped)

    socket.connect()
    try await eventually { log.entries == ["open"] }
    #expect(await socket.sendReportingOutcome(.text("three")) == .sent)
    #expect(connection.sent == [.text("one"), .text("three")])
  }
}

/// Requirements that came from running a real-time app on phones, each tied to an incident.
@Suite struct FieldRequirementTests {
  private func makeSocket(
    _ transport: FakeTransport,
    shouldReconnect: @escaping ReconnectingWebSocket.ReconnectionPolicy = { _ in .reconnect }
  ) -> (ReconnectingWebSocket, FakeSleeper, EventLog) {
    let sleeper = FakeSleeper(hanging: [.seconds(4), .seconds(5)])
    let socket = ReconnectingWebSocket(
      options: ReconnectionOptions(startClosed: true, pingInterval: nil),
      transport: transport,
      shouldReconnect: shouldReconnect,
      sleep: sleeper.sleep,
      request: { URLRequest(url: URL(string: "wss://example.com/parties/main/room")!) }
    )
    return (socket, sleeper, EventLog(socket))
  }

  /// State that the server sends once has to be fetched again after a reconnection, but not on
  /// the first connection, and never for an attempt that did not get through.
  @Test func openSaysWhetherItIsAReconnection() async throws {
    let first = FakeConnection()
    let transport = FakeTransport([.open(first), .refuse(503), .open(FakeConnection())])
    let (socket, _, log) = makeSocket(transport)

    socket.connect()
    try await eventually { log.openIsReconnection == [false] }
    first.breakConnection()

    try await eventually { log.openIsReconnection == [false, true] }
    #expect(log.entries == ["open", "disconnected:failed:retry", "disconnected:handshake(503):retry", "open"])
  }

  /// A server that asks clients to slow down should be obeyed instead of retried on a guess.
  @Test func policyCanFollowRetryAfter() async throws {
    let transport = FakeTransport([.refuseAskingToWait(429, .seconds(42)), .open(FakeConnection())])
    let (socket, sleeper, log) = makeSocket(
      transport,
      shouldReconnect: { disconnection in
        if case .handshakeFailed(statusCode: 429, retryAfter: let wait?) = disconnection {
          return .reconnectAfter(wait)
        }
        return .reconnect
      })

    socket.connect()
    try await eventually { log.entries.last == "open" }
    #expect(sleeper.delays.contains(.seconds(42)))
  }

  @Test func readsRetryAfterAsSecondsOrAsADate() {
    #expect(WebSocketHandshakeError.retryAfter(fromHeader: "120") == .seconds(120))
    #expect(WebSocketHandshakeError.retryAfter(fromHeader: nil) == nil)
    #expect(WebSocketHandshakeError.retryAfter(fromHeader: "soon") == nil)
    let now = Date(timeIntervalSince1970: 1_800_000_000)  // Fri, 15 Jan 2027 08:00:00 GMT
    #expect(
      WebSocketHandshakeError.retryAfter(fromHeader: "Fri, 15 Jan 2027 08:01:30 GMT", now: now) == .seconds(90))
    #expect(
      WebSocketHandshakeError.retryAfter(fromHeader: "Fri, 15 Jan 2027 07:00:00 GMT", now: now) == .zero)
  }

  /// `Double` reads all of these, and `Duration.seconds` traps on a value it cannot represent.
  /// A header sent by a server must not be able to stop the app.
  @Test(arguments: ["inf", "infinity", "nan", "1e400", "1e30", "-1", "+1", "1.5", "0x10", "\u{0661}\u{0662}"])
  func ignoresARetryAfterThatIsNotPlainDigits(header: String) {
    #expect(WebSocketHandshakeError.retryAfter(fromHeader: header) == nil)
  }

  @Test func capsRetryAfterAtOneDay() {
    #expect(WebSocketHandshakeError.retryAfter(fromHeader: "86400") == .seconds(86_400))
    #expect(WebSocketHandshakeError.retryAfter(fromHeader: "86401") == .seconds(86_400))
    // Long enough to be infinite as a `Double`.
    #expect(
      WebSocketHandshakeError.retryAfter(fromHeader: String(repeating: "9", count: 400)) == .seconds(86_400))
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    #expect(
      WebSocketHandshakeError.retryAfter(fromHeader: "Fri, 31 Dec 9999 23:59:59 GMT", now: now)
        == .seconds(86_400))
  }

  @Test func aDelayThatIsNotFiniteBecomesTheLongestDelay() {
    // 0 * infinity is not a number, and neither is anything grown by one.
    let fromZero = ReconnectionOptions(minReconnectionDelay: .zero)
    #expect(fromZero.delay(forAttempt: 2) == .zero)
    #expect(fromZero.delay(forAttempt: 10_000) == .seconds(10))
    #expect(ReconnectionOptions().delay(forAttempt: .max) == .seconds(10))
    for factor in [Double.infinity, -.infinity, .nan] {
      let options = ReconnectionOptions(reconnectionDelayGrowFactor: factor)
      #expect(options.delay(forAttempt: 2) == .seconds(10))
    }
    #expect(ReconnectionOptions(reconnectionDelayGrowFactor: -2).delay(forAttempt: 100) == .zero)
  }

  /// A message sent after `close()` must not bring the connection back. A late send after the
  /// user left a room once reconnected to it and kept them listed as a participant.
  @Test func aSendAfterCloseDoesNotReconnect() async throws {
    let transport = FakeTransport([.open(FakeConnection())])
    let (socket, _, log) = makeSocket(transport)

    socket.connect()
    try await eventually { log.entries == ["open"] }
    socket.close()
    #expect(await socket.sendReportingOutcome(.text("late")) == .enqueued)

    try await Task.sleep(for: .milliseconds(20))
    #expect(transport.requests.count == 1)
    #expect(await socket.readyState == .closed)
  }

  /// A connection that went silent when the network changed: the ping neither returns nor fails.
  @Test func aMissingPongReplacesTheConnection() async throws {
    let first = FakeConnection()
    first.goSilent()
    let sleeper = FakeSleeper(hanging: [.seconds(4), .seconds(5)], pongTimeoutElapses: true)
    let socket = ReconnectingWebSocket(
      options: ReconnectionOptions(startClosed: true, pingInterval: nil),
      transport: FakeTransport([.open(first), .open(FakeConnection())]),
      shouldReconnect: { _ in .reconnect }, sleep: sleeper.sleep,
      request: { URLRequest(url: URL(string: "wss://example.com/parties/main/room")!) })
    let log = EventLog(socket)
    socket.connect()
    try await eventually { log.entries == ["open"] }
    socket.verifyConnection()
    try await eventually { log.openIsReconnection == [false, true] }
    #expect(first.closeCode == 1001)
  }

  /// `Retry-After: 0`, followed as the README shows, asked the server again without a pause.
  @Test func aDelayOfZeroIsHonouredOnce() async throws {
    let transport = FakeTransport([
      .refuseAskingToWait(429, .zero), .refuseAskingToWait(429, .zero), .refuseAskingToWait(429, .zero),
      .open(FakeConnection()),
    ])
    let (socket, sleeper, log) = makeSocket(
      transport,
      shouldReconnect: { disconnection in
        if case .handshakeFailed(_, retryAfter: let wait?) = disconnection { return .reconnectAfter(wait) }
        return .reconnect
      })
    socket.connect()
    try await eventually { log.entries.last == "open" }
    let waits = sleeper.delays.filter { $0 != .seconds(4) && $0 != .seconds(5) }.map(\.seconds)
    #expect(waits.count == 2)
    #expect(waits.allSatisfy { $0 >= 3 })
  }

  /// A failed ping and a failed receive on the same connection must lead to one attempt, not two.
  @Test func aDeadConnectionIsReplacedOnce() async throws {
    let first = FakeConnection()
    let transport = FakeTransport([.open(first), .open(FakeConnection())])
    let (socket, _, log) = makeSocket(transport)

    socket.connect()
    try await eventually { log.entries == ["open"] }
    first.failPings()
    socket.verifyConnection()
    first.breakConnection()

    try await eventually { log.entries.filter { $0 == "open" }.count == 2 }
    try await Task.sleep(for: .milliseconds(20))
    #expect(transport.requests.count == 2)
  }
}
