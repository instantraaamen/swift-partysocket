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
  /// Builds a request and says which destination it leads to.
  typealias AddressedRequestProvider = @Sendable () async throws -> (request: URLRequest, destination: Int)
  typealias Sleeper = @Sendable (Duration) async throws -> Void

  public private(set) var readyState: ReadyState = .closed
  /// How many attempts in a row have failed.
  public var retryCount: Int { max(attempt, 0) }

  private let options: ReconnectionOptions
  private let transport: any WebSocketTransport
  private let makeRequest: AddressedRequestProvider
  private let destination: @Sendable () -> Int
  private let shouldReconnect: ReconnectionPolicy
  private let sleep: Sleeper

  private var attempt = -1
  /// Bumped whenever the caller closes or restarts the socket. Work that began under an older
  /// generation checks it after every suspension and stops, so a late callback from a previous
  /// connection can never touch the current one.
  private var generation = 0
  private var openSerial = 0
  /// Whether `close()` was the last control, so that sends can be reported as going nowhere.
  private var hasOpened = false
  private var closeCalled = false
  private var didWarnAboutClosedSend = false
  private var runner: Task<Void, Never>?
  private var connection: (any WebSocketConnection)?
  /// The destination the current connection leads to. Destinations are numbered as they change.
  private var connectedDestination = 0
  private var queue: [(message: WebSocketMessage, destination: Int)] = []

  private enum Command: Sendable {
    case connect
    case close(code: Int, reason: String?)
    case reconnect(code: Int, reason: String?)
    case send(WebSocketMessage, destination: Int, CheckedContinuation<SendOutcome, Never>?)
    case verifyConnection
    case drain(CheckedContinuation<[WebSocketMessage], Never>)
  }
  /// Controls are funnelled through one stream so that they are applied in call order, which
  /// separate tasks hopping onto the actor would not guarantee.
  private nonisolated let commands: AsyncStream<Command>.Continuation
  private struct Observer: Sendable {
    weak var buffer: EventBuffer?
  }
  private let observers = OSAllocatedUnfairLock(initialState: [Observer]())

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
    self.init(
      options: options, transport: transport, shouldReconnect: shouldReconnect, sleep: sleep,
      destination: { 0 }, addressedRequest: { (try await request(), 0) })
  }

  /// - Parameter destination: The number of the destination that messages sent now are meant for.
  init(
    options: ReconnectionOptions,
    transport: any WebSocketTransport,
    shouldReconnect: @escaping ReconnectionPolicy,
    sleep: @escaping Sleeper = { try await Task.sleep(for: $0) },
    destination: @escaping @Sendable () -> Int,
    addressedRequest: @escaping AddressedRequestProvider
  ) {
    self.options = options
    self.transport = transport
    self.makeRequest = addressedRequest
    self.destination = destination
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
  ///
  /// Events wait in memory until they are read, so read them quickly and do slow work
  /// elsewhere. ``ReconnectionOptions/maxUnreadBytes`` says what happens to a stream that
  /// falls too far behind.
  public nonisolated var events: AsyncStream<WebSocketEvent> {
    // The stream owns the buffer. Once the stream is gone, so is the buffer.
    let buffer = EventBuffer()
    observers.withLock { observers in
      observers.removeAll { $0.buffer == nil }
      observers.append(Observer(buffer: buffer))
    }
    return AsyncStream(unfolding: { await buffer.next() }, onCancel: { buffer.cancel() })
  }

  /// - Returns: `false` when an observer had no room left for the event.
  @discardableResult
  private func emit(_ event: WebSocketEvent) -> Bool {
    let buffers = observers.withLock { $0.compactMap(\.buffer) }
    var fits = true
    for buffer in buffers where !buffer.append(event, limit: options.maxUnreadBytes) {
      fits = false
    }
    return fits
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
    commands.yield(.send(message, destination: destination(), nil))
  }

  /// Sends a message and reports what became of it.
  ///
  /// PartySocket for JavaScript returns this from `send` as a boolean. Use it when a message
  /// that could not be sent needs handling, for example rolling back an optimistic update.
  @discardableResult
  public nonisolated func sendReportingOutcome(_ message: WebSocketMessage) async -> SendOutcome {
    await withCheckedContinuation { continuation in
      if case .terminated = commands.yield(.send(message, destination: destination(), continuation)) {
        continuation.resume(returning: .dropped)
      }
    }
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

  /// Removes and returns the messages that were passed to `send(_:)` but are still waiting
  /// for a connection.
  ///
  /// Useful when a socket is being replaced: the new socket can send these messages instead
  /// of them being lost with the old one. Sends made before this call are taken into account,
  /// because the request goes through the same queue as they do.
  public nonisolated func drainQueuedMessages() async -> [WebSocketMessage] {
    await withCheckedContinuation { continuation in
      if case .terminated = commands.yield(.drain(continuation)) {
        continuation.resume(returning: [])
      }
    }
  }

  private func debug(_ message: @autoclosure () -> String) {
    options.debugLogger?(message())
  }

  private func perform(_ command: Command) {
    switch command {
    case .connect:
      closeCalled = false
      didWarnAboutClosedSend = false
      startRunning()
    case .close(let code, let reason):
      closeCalled = true
      stopRunning(code: code, reason: reason)
    case .reconnect(let code, let reason):
      closeCalled = false
      didWarnAboutClosedSend = false
      stopRunning(code: code, reason: reason)
      startRunning()
    case .send(let message, let destination, let continuation):
      let outcome = deliver(message, to: destination)
      continuation?.resume(returning: outcome)
    case .drain(let continuation):
      let drained = queue.map(\.message)
      queue = []
      continuation.resume(returning: drained)
    case .verifyConnection:
      guard let connection, readyState == .open else { return }
      Task { [sleep, options] in
        await Self.ping(connection, timeout: options.pongTimeout, sleep: sleep)
      }
    }
  }

  private func deliver(_ message: WebSocketMessage, to destination: Int) -> SendOutcome {
    if let connection, readyState == .open {
      if destination == connectedDestination {
        connection.send(message)
        return .sent
      }
      if destination < connectedDestination {
        // Sent before the destination changed, and overtaken by the new connection.
        debug("drop: meant for an earlier destination")
        return .dropped
      }
      // The destination has changed and the connection has not. The message waits for the next.
    }
    if closeCalled, !didWarnAboutClosedSend {
      // After `close()` the socket does not reconnect on its own, so this message only leaves
      // if `connect()` or `reconnect()` is called later. A send against a closed socket
      // usually means a stale reference is still in use.
      didWarnAboutClosedSend = true
      Self.logger.warning(
        "send() was called after close(). The message is only delivered if the socket is connected again.")
    }
    if queue.count < options.maxEnqueuedMessages,
      !options.enqueuesOnlyWhileConnecting || readyState == .connecting
    {
      debug("enqueue")
      queue.append((message, destination))
      return .enqueued
    }
    debug("drop: not connected")
    return .dropped
  }

  private static let logger = Logger(subsystem: "PartySocket", category: "ReconnectingWebSocket")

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
    var hasSkippedDelay = false

    while generation == self.generation {
      guard attempt < options.maxRetries else { break }
      attempt += 1

      var delay = overrideDelay ?? options.delay(forAttempt: attempt)
      if overrideDelay == nil, let jitter = options.jitter {
        delay = .seconds(delay.seconds * Double.random(in: jitter))
      }
      overrideDelay = nil
      debug("connect \(attempt), delay \(delay)")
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
      debug("disconnected: \(disconnection)")
      let decision = await shouldReconnect(disconnection)
      guard generation == self.generation else { return }
      let willReconnect = decision != .stop && attempt < options.maxRetries
      emit(.disconnected(disconnection, willReconnect: willReconnect))

      switch decision {
      case .reconnect:
        break
      case .reconnectAfter(let delay):
        // The attempt is 0 again once a connection has lasted.
        if delay <= .zero, hasSkippedDelay, attempt > 0 { break }
        hasSkippedDelay = delay <= .zero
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
    let destination: Int
    do {
      let request: URLRequest
      (request, destination) = try await makeRequest()
      connection = try await openConnection(request)
    } catch let error as WebSocketHandshakeError {
      return .handshakeFailed(statusCode: error.statusCode, retryAfter: error.retryAfter)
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
    connectedDestination = destination
    readyState = .open
    openSerial += 1
    let serial = openSerial
    for (message, intended) in queue where intended <= destination {
      if intended == destination {
        connection.send(message)
      } else {
        debug("drop: meant for an earlier destination")
      }
    }
    // What is meant for a later destination waits for the connection that leads there.
    queue.removeAll { $0.destination <= destination }
    debug("open")
    emit(.open(isReconnection: hasOpened))
    hasOpened = true

    let uptime = Task { [sleep, options] in
      guard (try? await sleep(options.minUptime)) != nil else { return }
      self.acceptOpen(serial)
    }
    let ping = options.pingInterval.map { interval in
      Task { [sleep, options] in
        while !Task.isCancelled {
          guard (try? await sleep(interval)) != nil else { return }
          guard await Self.ping(connection, timeout: options.pongTimeout, sleep: sleep) else { return }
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
        guard emit(.message(message)) else {
          debug("an observer has too many unread messages")
          connection.close(code: 1001, reason: "too many unread messages")
          return .failed(UnreadMessagesError())
        }
      }
    } catch let error as WebSocketCloseError {
      return .closed(code: error.code, reason: error.reason)
    } catch {
      return .failed(error)
    }
  }

  /// Pings, and closes the connection when no pong comes back in time.
  ///
  /// Without a pong the connection is gone even though no close was seen. Closing it makes the
  /// pending receive fail, which starts the reconnection. A ping on a connection that went
  /// silent neither returns nor fails, so the time limit does the closing itself.
  @discardableResult
  private static func ping(
    _ connection: any WebSocketConnection, timeout: Duration, sleep: @escaping Sleeper
  ) async -> Bool {
    let limit = Task {
      guard (try? await sleep(timeout)) != nil, !Task.isCancelled else { return }
      connection.close(code: 1001, reason: "no pong")
    }
    defer { limit.cancel() }
    do {
      try await connection.ping()
      return true
    } catch {
      if !Task.isCancelled { connection.close(code: 1001, reason: "ping failed") }
      return false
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
      let first = await group.nextResult()
      group.cancelAll()
      // Both can finish at the same moment. A connection that opened too late has no one to
      // read from it or to close it, and the server would keep it.
      while let late = await group.nextResult() {
        if case .success(let connection) = late { connection.close(code: 1000, reason: nil) }
      }
      guard let first else { throw ConnectionTimeout() }
      return try first.get()
    }
  }
}
