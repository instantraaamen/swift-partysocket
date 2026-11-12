import Foundation
import Testing

@testable import PartySocket

private let integrationHost = ProcessInfo.processInfo.environment["PARTYSOCKET_INTEGRATION_HOST"]

/// Talks to a real PartyServer room. Run `Scripts/integration-test.sh`, which starts the
/// server and sets `PARTYSOCKET_INTEGRATION_HOST`; without it the suite is skipped.
@Suite(.enabled(if: integrationHost != nil, "Set PARTYSOCKET_INTEGRATION_HOST to run against a PartyServer."))
struct PartyServerIntegrationTests {
  private struct Hello: Decodable, Equatable {
    var type: String
    var id: String
    var room: String
  }

  private func hellos(in log: EventLog) -> [Hello] {
    log.entries.compactMap { entry in
      guard entry.hasPrefix("message:{") else { return nil }
      return try? JSONDecoder().decode(Hello.self, from: Data(entry.dropFirst("message:".count).utf8))
    }
  }

  private func makeSocket(room: String, id: String) -> PartySocket {
    PartySocket(
      PartySocketOptions(
        host: integrationHost!, room: room, id: id,
        reconnection: ReconnectionOptions(
          minReconnectionDelay: .milliseconds(100), minUptime: .milliseconds(50), startClosed: true))
    )
  }

  @Test func theServerSeesTheRoomAndTheConnectionId() async throws {
    let socket = makeSocket(room: "lobby", id: "client-1")
    let log = EventLog(socket.socket)
    socket.connect()

    try await eventually { hellos(in: log) == [Hello(type: "hello", id: "client-1", room: "lobby")] }
    socket.close()
  }

  @Test func echoesMessagesSentBeforeAndAfterTheConnectionOpens() async throws {
    let socket = makeSocket(room: "echo", id: "client-2")
    let log = EventLog(socket.socket)
    socket.connect()
    socket.send("early")

    try await eventually { log.entries.contains("message:early") }
    socket.send("late")
    try await eventually { log.entries.contains("message:late") }
    socket.close()
  }

  @Test func reconnectsWithTheSameIdAfterTheServerClosesTheConnection() async throws {
    let socket = makeSocket(room: "flaky", id: "client-3")
    let log = EventLog(socket.socket)
    socket.connect()
    try await eventually { hellos(in: log).count == 1 }

    socket.send("close")

    try await eventually { hellos(in: log).count == 2 }
    #expect(log.entries.contains("disconnected:closed(4000):retry"))
    #expect(hellos(in: log).allSatisfy { $0.id == "client-3" && $0.room == "flaky" })
    socket.close()
  }

  @Test func updatePropertiesMovesTheSocketToAnotherRoom() async throws {
    let socket = makeSocket(room: "first", id: "client-4")
    let log = EventLog(socket.socket)
    socket.connect()
    try await eventually { hellos(in: log).map(\.room) == ["first"] }

    socket.updateProperties { $0.room = "second" }
    socket.reconnect()

    try await eventually { hellos(in: log).map(\.room) == ["first", "second"] }
    socket.close()
  }

  @Test func fetchReachesTheSameRoomOverHTTP() async throws {
    struct Reply: Decodable, Equatable {
      var room: String
      var method: String
    }
    let (data, response) = try await PartySocket.fetch(
      PartyFetchOptions(host: integrationHost!, room: "over-http")
    ) { $0.httpMethod = "POST" }

    #expect((response as? HTTPURLResponse)?.statusCode == 200)
    #expect(try JSONDecoder().decode(Reply.self, from: data) == Reply(room: "over-http", method: "POST"))
  }

  @Test func aPartyThatDoesNotExistRefusesTheHandshake() async throws {
    let socket = PartySocket(
      PartySocketOptions(
        host: integrationHost!, room: "lobby", party: "missing",
        reconnection: ReconnectionOptions(startClosed: true)),
      shouldReconnect: { _ in .stop }
    )
    let log = EventLog(socket.socket)
    socket.connect()

    try await eventually { log.entries.contains { $0.hasPrefix("disconnected:handshake(") } }
    // PartyServer answers 400 for a party it has no binding for.
    #expect(log.entries == ["disconnected:handshake(400):stop"])
  }
}
