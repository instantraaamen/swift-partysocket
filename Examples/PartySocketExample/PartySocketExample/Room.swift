import Foundation
import PartySocket

/// One room, and what happened to the connection to it.
@MainActor
final class Room: ObservableObject {
  enum Status: String {
    case connecting = "Connecting"
    case open = "Open"
    case waiting = "Waiting to reconnect"
    case closed = "Closed"
  }

  struct Line: Identifiable {
    let id: Int
    let time: Date
    let text: String
  }

  @Published private(set) var status = Status.connecting
  @Published private(set) var lines: [Line] = []

  let host: String
  private let socket: PartySocket

  init(host: String, room: String) {
    self.host = host

    // The socket starts connecting here, and keeps the room connected from now on.
    socket = PartySocket(.init(host: host, room: room)) { disconnection in
      switch disconnection {
      case .handshakeFailed(statusCode: 404, _):
        return .stop  // nothing to connect to
      case .handshakeFailed(statusCode: 429, retryAfter: let wait):
        return .reconnectAfter(wait ?? .seconds(60))  // asked to slow down
      default:
        return .reconnect
      }
    }

    let events = socket.events
    Task { [weak self] in
      for await event in events {
        self?.handle(event)
      }
    }
  }

  private func handle(_ event: WebSocketEvent) {
    switch event {
    case .open(let isReconnection):
      status = .open
      log("open(isReconnection: \(isReconnection))")
      // A real app fetches what it missed here when `isReconnection` is true. Messages that
      // the server sent while the connection was down are not sent again.
    case .message(.text(let text)):
      log("message: \(text)")
    case .message(.data(let data)):
      log("message: \(data.count) bytes")
    case .disconnected(let disconnection, let willReconnect):
      status = willReconnect ? .waiting : .closed
      log("disconnected: \(Self.describe(disconnection)), willReconnect: \(willReconnect)")
    }
  }

  // MARK: What the buttons do

  func send(_ text: String) {
    Task {
      // `socket.send(text)` is enough when the outcome does not matter.
      let outcome = await socket.socket.sendReportingOutcome(.text(text))
      log("send \"\(text)\": \(outcome)")
    }
  }

  /// The example server closes the connection with code 4000 when it receives "close".
  func askServerToClose() {
    send("close")
  }

  func reconnect() {
    status = .connecting
    log("reconnect()")
    socket.reconnect()
  }

  func close() {
    log("close()")
    socket.close()
  }

  func connect() {
    status = .connecting
    log("connect()")
    socket.connect()
  }

  /// Called when the app returns to the foreground. The connection may have died while the
  /// app was away, and a ping finds that out now instead of at the next `pingInterval`.
  func verifyConnection() {
    socket.verifyConnection()
  }

  // MARK: The log

  private func log(_ text: String) {
    let line = Line(id: lines.count, time: Date(), text: text)
    lines.append(line)
    // Also on the console, so that `xcrun simctl launch --console` shows the same log.
    print(Self.clock.string(from: line.time), text)
  }

  static let clock: DateFormatter = {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "HH:mm:ss.SSS"
    return formatter
  }()

  private static func describe(_ disconnection: Disconnection) -> String {
    switch disconnection {
    case .handshakeFailed(let statusCode, _):
      return "handshakeFailed(\(statusCode.map(String.init) ?? "no response"))"
    case .connectionTimedOut:
      return "connectionTimedOut"
    case .closed(let code, let reason):
      return reason.map { "closed(\(code), \($0))" } ?? "closed(\(code))"
    case .failed(let error):
      let error = error as NSError
      return "failed(\(error.domain) \(error.code))"
    }
  }
}
