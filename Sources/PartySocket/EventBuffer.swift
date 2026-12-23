import Foundation
import os

/// The connection was closed because an observer of ``ReconnectingWebSocket/events`` had fallen
/// too far behind. See ``ReconnectionOptions/maxUnreadBytes``.
public struct UnreadMessagesError: Error, Equatable, Sendable {}

/// The events one observer has not read yet.
final class EventBuffer: Sendable {
  private struct State {
    /// Events in the order they are read, from the end. Refilled from `incoming`.
    var outgoing: [WebSocketEvent] = []
    var incoming: [WebSocketEvent] = []
    var unreadBytes = 0
    var waiter: CheckedContinuation<WebSocketEvent?, Never>?
    var isCancelled = false

    mutating func next() -> WebSocketEvent? {
      if outgoing.isEmpty {
        outgoing = incoming.reversed()
        incoming = []
      }
      let event = outgoing.popLast()
      if let event { unreadBytes -= EventBuffer.size(of: event) }
      return event
    }
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  /// Adds an event.
  ///
  /// - Returns: `false` when a message did not fit. The messages that were waiting are thrown
  ///   away with it, which frees their memory, and the other events are kept.
  func append(_ event: WebSocketEvent, limit: Int) -> Bool {
    let (waiter, fits) = state.withLock { state -> (CheckedContinuation<WebSocketEvent?, Never>?, Bool) in
      guard !state.isCancelled else { return (nil, true) }
      if let waiter = state.waiter {
        state.waiter = nil
        return (waiter, true)
      }
      let size = Self.size(of: event)
      if size > 0, state.unreadBytes > 0, size > limit - state.unreadBytes {
        state.outgoing.removeAll { Self.size(of: $0) > 0 }
        state.incoming.removeAll { Self.size(of: $0) > 0 }
        state.unreadBytes = 0
        return (nil, false)
      }
      state.incoming.append(event)
      state.unreadBytes += size
      return (nil, true)
    }
    waiter?.resume(returning: event)
    return fits
  }

  /// The next event, or `nil` once the task that reads has been cancelled.
  func next() async -> WebSocketEvent? {
    await withCheckedContinuation { continuation in
      let (event, isReady) = state.withLock { state -> (WebSocketEvent?, Bool) in
        if state.isCancelled { return (nil, true) }
        if let event = state.next() { return (event, true) }
        precondition(state.waiter == nil, "A stream of events can only be read by one task at a time.")
        state.waiter = continuation
        return (nil, false)
      }
      if isReady { continuation.resume(returning: event) }
    }
  }

  func cancel() {
    let waiter = state.withLock { state -> CheckedContinuation<WebSocketEvent?, Never>? in
      defer { state = State(isCancelled: true) }
      return state.waiter
    }
    waiter?.resume(returning: nil)
  }

  /// What a message counts for: its content and roughly what it takes to keep it. The other
  /// events are few and count for nothing.
  private static func size(of event: WebSocketEvent) -> Int {
    switch event {
    case .message(.text(let text)): return text.utf8.count + 64
    case .message(.data(let data)): return data.count + 64
    case .open, .disconnected: return 0
    }
  }
}
