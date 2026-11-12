import Foundation
import os

/// A WebSocket that reconnects on its own.
///
/// ```swift
/// let socket = ReconnectingWebSocket { URLRequest(url: url) }
/// for await event in socket.events {
///   if case .message(.text(let text)) = event { handle(text) }
/// }
/// ```
///
/// The request is built again for every attempt, so a token that has expired in the meantime
/// can be refreshed there.
///
/// `connect()`, `send(_:)`, `close(code:reason:)` and the other controls are synchronous and
/// can be called from any thread. They take effect in the order they were called.
public actor ReconnectingWebSocket {
  public enum ReadyState: Sendable {
    case connecting, open, closed
  }

  public typealias RequestProvider = @Sendable () async throws -> URLRequest
  /// Decides what to do after a disconnection. It may suspend, for example to refresh a token
  /// after the server answered 401, before the next attempt is made.
  public typealias ReconnectionPolicy = @Sendable (Disconnection) async -> ReconnectionDecision
  typealias Sleeper = @Sendable (Duration) async throws -> Void

  public private(set) var readyState: ReadyState = .closed
  /// How many attempts in a row have failed.
  public var retryCount: Int { max(attempt, 0) }

  private let options: ReconnectionOptions
  private let transport: any WebSocketTransport
  private let makeRequest: RequestProvider
  private let shouldReconnect: ReconnectionPolicy
  private let sleep: Sleeper

  private var attempt = -1
  /// Bumped whenever the caller closes or restarts the socket. Work that began under an older
  /// generation checks it after every suspension and stops, so a late callback from a previous
  /// connection can never touch the current one.
  private var generation = 0
  private var openSerial = 0
  private var runner: Task<Void, Never>?
  private var connection: (any WebSocketConnection)?
  private var queue: [WebSocketMessage] = []

  private enum Command: Sendable {
    case connect
    case close(code: Int, reason: String?)
    case reconnect(code: Int, reason: String?)
    case send(WebSocketMessage)
    case verifyConnection
  }
  /// Controls are funnelled through one stream so that they are applied in call order, which
  /// separate tasks hopping onto the actor would not guarantee.
  private nonisolated let commands: AsyncStream<Command>.Continuation
  private let observers = OSAllocatedUnfairLock(
    initialState: [UUID: AsyncStream<WebSocketEvent>.Continuation]())

  /// Creates a socket and, unless ``ReconnectionOptions/startClosed`` is set, starts connecting.
  ///
  /// - Parameters:
  ///   - options: How to reconnect.
  ///   - transport: What opens the connections.
  ///   - shouldReconnect: Called after every disconnection that this client did not ask for.
  ///     The default always reconnects.
  ///   - request: Builds the request for each attempt.
  public init(
    options: ReconnectionOptions = ReconnectionOptions(),
    transport: any WebSocketTransport = URLSessionWebSocketTransport.shared,
    shouldReconnect: @escaping ReconnectionPolicy = { _ in .reconnect },
    request: @escaping RequestProvider
  ) {
    self.init(
      options: options,
      transport: transport,
      shouldReconnect: shouldReconnect,
      sleep: { try await Task.sleep(for: $0) },
      request: request
    )
  }

  init(
    options: ReconnectionOptions,
    transport: any WebSocketTransport,
    shouldReconnect: @escaping ReconnectionPolicy,
    sleep: @escaping Sleeper,
    request: @escaping RequestProvider
  ) {
    self.options = options
    self.transport = transport
    self.makeRequest = request
    self.shouldReconnect = shouldReconnect
    self.sleep = sleep
    let (stream, commands) = AsyncStream.makeStream(of: Command.self)
    self.commands = commands
    Task { [weak self] in
      for await command in stream {
        guard let self else { return }
        await self.perform(command)
      }
    }
    if !options.startClosed {
      commands.yield(.connect)
    }
  }

  deinit {
    commands.finish()
    runner?.cancel()
    connection?.close(code: 1000, reason: nil)
  }

  // MARK: Observing

  /// The socket's events. Each access returns a new stream, and every stream receives every
  /// event from the moment it is created.
  public nonisolated var events: AsyncStream<WebSocketEvent> {
    AsyncStream { continuation in
      let id = UUID()
      observers.withLock { $0[id] = continuation }
      continuation.onTermination = { [observers] _ in
        observers.withLock { $0[id] = nil }
      }
    }
  }

  private func emit(_ event: WebSocketEvent) {
    let continuations = observers.withLock { Array($0.values) }
    for continuation in continuations {
      continuation.yield(event)
    }
  }

  // MARK: Controlling

  /// Starts connecting. Does nothing when the socket is already connecting or open.
  public nonisolated func connect() {
    commands.yield(.connect)
  }

  /// Closes the connection and stops reconnecting.
  public nonisolated func close(code: Int = 1000, reason: String? = nil) {
    commands.yield(.close(code: code, reason: reason))
  }

  /// Closes the connection, if any, and connects again from scratch.
  public nonisolated func reconnect(code: Int = 1000, reason: String? = nil) {
    commands.yield(.reconnect(code: code, reason: reason))
  }

  /// Sends a message, or keeps it for the next connection when none is open and
  /// ``ReconnectionOptions/maxEnqueuedMessages`` allows.
  public nonisolated func send(_ message: WebSocketMessage) {
    commands.yield(.send(message))
  }

  /// Sends a text message.
  public nonisolated func send(_ text: String) {
    send(.text(text))
  }

  /// Pings the server now instead of waiting for the next ``ReconnectionOptions/pingInterval``,
  /// and reconnects when no pong comes back. Useful when the app returns to the foreground and
  /// the connection may have died while it was away. Does nothing when no connection is open.
  public nonisolated func verifyConnection() {
    commands.yield(.verifyConnection)
  }

  private func perform(_ command: Command) {
    switch command {
    case .connect:
      startRunning()
    case .close(let code, let reason):
      stopRunning(code: code, reason: reason)
    case .reconnect(let code, let reason):
      stopRunning(code: code, reason: reason)
      startRunning()
    case .send(let message):
      if let connection, readyState == .open {
        connection.send(message)
      } else if queue.count < options.maxEnqueuedMessages,
        !options.enqueuesOnlyWhileConnecting || readyState == .connecting
      {
        queue.append(message)
      }
    case .verifyConnection:
      guard let connection, readyState == .open else { return }
      Task {
        do {
          try await connection.ping()
        } catch {
          connection.close(code: 1001, reason: "ping failed")
        }
      }
    }
  }

  private func startRunning() {
    guard runner == nil else { return }
    generation += 1
    attempt = -1
    // The first attempt starts without a delay, so the socket is connecting from this moment.
    // A message sent right after `connect()` must count as sent during the handshake.
    readyState = .connecting
    let generation = generation
    runner = Task { await self.run(generation) }
  }

  private func stopRunning(code: Int, reason: String?) {
    generation += 1
    runner?.cancel()
    runner = nil
    readyState = .closed
    if options.enqueuesOnlyWhileConnecting { queue = [] }
    if let connection {
      self.connection = nil
      connection.close(code: code, reason: reason)
      emit(.disconnected(.closed(code: code, reason: reason), willReconnect: false))
    }
  }

  // MARK: Running

  private func run(_ generation: Int) async {
    var overrideDelay: Duration?

    while generation == self.generation {
      guard attempt < options.maxRetries else { break }
      attempt += 1

      var delay = overrideDelay ?? options.delay(forAttempt: attempt)
      if overrideDelay == nil, let jitter = options.jitter {
        delay = .seconds(delay.seconds * Double.random(in: jitter))
      }
      overrideDelay = nil
      if delay > .zero {
        try? await sleep(delay)
        guard generation == self.generation else { return }
      }

      readyState = .connecting
      let disconnection = await connectAndReceive(generation)
      guard generation == self.generation else { return }

      connection = nil
      readyState = .closed
      if options.enqueuesOnlyWhileConnecting { queue = [] }
      let decision = await shouldReconnect(disconnection)
      guard generation == self.generation else { return }
      let willReconnect = decision != .stop && attempt < options.maxRetries
      emit(.disconnected(disconnection, willReconnect: willReconnect))

      switch decision {
      case .reconnect:
        break
      case .reconnectAfter(let delay):
        overrideDelay = delay
      case .stop:
        runner = nil
        return
      }
    }
    if generation == self.generation {
      runner = nil
      readyState = .closed
    }
  }

  /// Opens one connection and reads from it until it ends. Returns why it ended.
  private func connectAndReceive(_ generation: Int) async -> Disconnection {
    let connection: any WebSocketConnection
    do {
      let request = try await makeRequest()
      connection = try await openConnection(request)
    } catch let error as WebSocketHandshakeError {
      return .handshakeFailed(statusCode: error.statusCode)
    } catch is ConnectionTimeout {
      return .connectionTimedOut
    } catch {
      return .failed(error)
    }
    guard generation == self.generation else {
      connection.close(code: 1000, reason: nil)
      return .closed(code: 1000, reason: nil)
    }

    self.connection = connection
    readyState = .open
    openSerial += 1
    let serial = openSerial
    for message in queue {
      connection.send(message)
    }
    queue = []
    emit(.open)

    let uptime = Task { [sleep, options] in
      guard (try? await sleep(options.minUptime)) != nil else { return }
      self.acceptOpen(serial)
    }
    let ping = options.pingInterval.map { interval in
      Task { [sleep] in
        while !Task.isCancelled {
          guard (try? await sleep(interval)) != nil else { return }
          do {
            try await connection.ping()
          } catch {
            // No pong: the connection is gone even though no close was seen. Closing it
            // makes the pending receive fail, which starts the reconnection.
            if !Task.isCancelled { connection.close(code: 1001, reason: "ping failed") }
            return
          }
        }
      }
    }
    defer {
      uptime.cancel()
      ping?.cancel()
    }

    do {
      while true {
        let message = try await connection.receive()
        guard generation == self.generation else { return .closed(code: 1000, reason: nil) }
        emit(.message(message))
      }
    } catch let error as WebSocketCloseError {
      return .closed(code: error.code, reason: error.reason)
    } catch {
      return .failed(error)
    }
  }

  private func acceptOpen(_ serial: Int) {
    if serial == openSerial, readyState == .open {
      attempt = 0
    }
  }

  private struct ConnectionTimeout: Error {}

  private func openConnection(_ request: URLRequest) async throws -> any WebSocketConnection {
    try await withThrowingTaskGroup(of: (any WebSocketConnection).self) { [transport, sleep, options] group in
      group.addTask { try await transport.connect(request) }
      group.addTask {
        try await sleep(options.connectionTimeout)
        throw ConnectionTimeout()
      }
      defer { group.cancelAll() }
      guard let connection = try await group.next() else { throw ConnectionTimeout() }
      return connection
    }
  }
}
