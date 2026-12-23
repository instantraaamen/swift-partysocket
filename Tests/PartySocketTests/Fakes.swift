import Foundation
import os

@testable import PartySocket

final class FakeConnection: WebSocketConnection, @unchecked Sendable {
  struct State {
    var sent: [WebSocketMessage] = []
    var closeCode: Int?
    var pingError: (any Error)?
    var pings = 0
    var isSilent = false
  }

  let state = OSAllocatedUnfairLock(initialState: State())
  private let stream: AsyncThrowingStream<WebSocketMessage, any Error>
  private let continuation: AsyncThrowingStream<WebSocketMessage, any Error>.Continuation
  private let iterator: OSAllocatedUnfairLock<AsyncThrowingStream<WebSocketMessage, any Error>.Iterator?>

  init() {
    (stream, continuation) = AsyncThrowingStream.makeStream()
    iterator = OSAllocatedUnfairLock(uncheckedState: stream.makeAsyncIterator())
  }

  var sent: [WebSocketMessage] { state.withLock { $0.sent } }
  var closeCode: Int? { state.withLock { $0.closeCode } }

  func send(_ message: WebSocketMessage) {
    state.withLock { $0.sent.append(message) }
  }

  func receive() async throws -> WebSocketMessage {
    // Only one receiver runs at a time, so taking the iterator out and putting it back is safe.
    var local = iterator.withLockUnchecked { value -> AsyncThrowingStream<WebSocketMessage, any Error>.Iterator in
      defer { value = nil }
      return value!
    }
    defer { iterator.withLockUnchecked { [local] in $0 = local } }
    guard let message = try await local.next() else { throw WebSocketCloseError(code: 1006) }
    return message
  }

  func ping() async throws {
    let (error, isSilent) = state.withLock { state -> ((any Error)?, Bool) in
      state.pings += 1
      return (state.pingError, state.isSilent)
    }
    if isSilent { try await Task.sleep(for: .seconds(3600)) }
    if let error { throw error }
  }

  func close(code: Int, reason: String?) {
    state.withLock { $0.closeCode = code }
    continuation.finish(throwing: WebSocketCloseError(code: code, reason: reason))
  }

  // What the server does.
  func deliver(_ text: String) { continuation.yield(.text(text)) }
  func serverClose(code: Int, reason: String? = nil) {
    continuation.finish(throwing: WebSocketCloseError(code: code, reason: reason))
  }
  func breakConnection() { continuation.finish(throwing: URLError(.networkConnectionLost)) }
  func goSilent() { state.withLock { $0.isSilent = true } }
  func failPings() { state.withLock { $0.pingError = URLError(.timedOut) } }
}

final class FakeTransport: WebSocketTransport, @unchecked Sendable {
  enum Outcome {
    case open(FakeConnection)
    case refuse(Int?)
    case refuseAskingToWait(Int, Duration)
    case hang
  }

  private let state = OSAllocatedUnfairLock(initialState: (outcomes: [Outcome](), requests: [URLRequest]()))

  init(_ outcomes: [Outcome] = []) {
    state.withLock { $0.outcomes = outcomes }
  }

  var requests: [URLRequest] { state.withLock { $0.requests } }

  /// Once the scripted outcomes run out, every further attempt hangs.
  func connect(_ request: URLRequest) async throws -> any WebSocketConnection {
    let outcome = state.withLock { state -> Outcome in
      state.requests.append(request)
      return state.outcomes.isEmpty ? .hang : state.outcomes.removeFirst()
    }
    switch outcome {
    case .open(let connection):
      return connection
    case .refuse(let status):
      throw WebSocketHandshakeError(statusCode: status)
    case .refuseAskingToWait(let status, let retryAfter):
      throw WebSocketHandshakeError(statusCode: status, retryAfter: retryAfter)
    case .hang:
      try await Task.sleep(for: .seconds(3600))
      throw CancellationError()
    }
  }
}

/// Returns at once for most delays and records them. Delays listed in `hanging` never elapse.
final class FakeSleeper: @unchecked Sendable {
  private let state = OSAllocatedUnfairLock(initialState: [Duration]())
  let hanging: Set<Duration>

  /// The time limit for a pong only elapses in tests that ask for it.
  init(hanging: Set<Duration>, pongTimeoutElapses: Bool = false) {
    self.hanging = pongTimeoutElapses ? hanging : hanging.union([ReconnectionOptions().pongTimeout])
  }

  var delays: [Duration] { state.withLock { $0 } }

  func sleep(_ duration: Duration) async throws {
    state.withLock { $0.append(duration) }
    if hanging.contains(duration) {
      try await Task.sleep(for: .seconds(3600))
    } else {
      await Task.yield()
    }
  }
}

/// Collects the events of a socket.
final class EventLog: @unchecked Sendable {
  private let state = OSAllocatedUnfairLock(initialState: [String]())
  private let reconnections = OSAllocatedUnfairLock(initialState: [Bool]())
  private var task: Task<Void, Never>?

  init(_ socket: ReconnectingWebSocket) {
    let events = socket.events
    task = Task { [state, reconnections] in
      for await event in events {
        if case .open(let isReconnection) = event {
          reconnections.withLock { $0.append(isReconnection) }
        }
        state.withLock { $0.append(Self.describe(event)) }
      }
    }
  }

  deinit { task?.cancel() }

  var entries: [String] { state.withLock { $0 } }
  /// `isReconnection` of every `open` event, in order.
  var openIsReconnection: [Bool] { reconnections.withLock { $0 } }

  static func describe(_ event: WebSocketEvent) -> String {
    switch event {
    case .open:
      return "open"
    case .message(.text(let text)):
      return "message:\(text)"
    case .message(.data(let data)):
      return "data:\(data.count)"
    case .disconnected(let disconnection, let willReconnect):
      let cause: String
      switch disconnection {
      case .handshakeFailed(let status, _): cause = "handshake(\(status.map(String.init) ?? "nil"))"
      case .connectionTimedOut: cause = "timeout"
      case .closed(let code, _): cause = "closed(\(code))"
      case .failed: cause = "failed"
      }
      return "disconnected:\(cause):\(willReconnect ? "retry" : "stop")"
    }
  }
}

struct Timeout: Error {}

/// Polls until `condition` holds.
func eventually(_ condition: @Sendable () async -> Bool) async throws {
  for _ in 0..<2000 {
    if await condition() { return }
    try await Task.sleep(for: .milliseconds(1))
  }
  throw Timeout()
}
