import Foundation
import os

/// A transport backed by `URLSessionWebSocketTask`.
public final class URLSessionWebSocketTransport: NSObject, WebSocketTransport, URLSessionWebSocketDelegate,
  @unchecked Sendable
{
  private let pending = OSAllocatedUnfairLock(initialState: [Int: CheckedContinuation<Void, any Error>]())
  // Set once in `init`, after `super.init()`, because the session needs `self` as its delegate.
  private var session: URLSession!

  /// The transport sockets use unless they are given another one.
  public static let shared = URLSessionWebSocketTransport()

  /// Creates a transport.
  ///
  /// The transport owns a `URLSession`, which keeps it alive. Call ``invalidate()`` when you
  /// are done with a transport you created yourself. Most apps can use ``shared`` instead.
  public init(configuration: URLSessionConfiguration = .default) {
    super.init()
    session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
  }

  /// Releases the underlying session once its connections have finished.
  public func invalidate() {
    session.finishTasksAndInvalidate()
  }

  public func connect(_ request: URLRequest) async throws -> any WebSocketConnection {
    let task = session.webSocketTask(with: request)
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
        pending.withLock { $0[task.taskIdentifier] = continuation }
        task.resume()
      }
    } onCancel: {
      task.cancel()
    }
    return URLSessionWebSocketConnection(task: task)
  }

  private func finish(_ task: URLSessionTask, with result: Result<Void, any Error>) {
    let continuation = pending.withLock { $0.removeValue(forKey: task.taskIdentifier) }
    continuation?.resume(with: result)
  }

  public func urlSession(
    _ session: URLSession,
    webSocketTask: URLSessionWebSocketTask,
    didOpenWithProtocol protocol: String?
  ) {
    finish(webSocketTask, with: .success(()))
  }

  /// Refuses to follow a redirect, as a browser does. The header fields and every message would
  /// go to a host the app did not choose. The attempt fails with the status of the redirect.
  public func urlSession(
    _ session: URLSession,
    task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest,
    completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) {
    completionHandler(nil)
  }

  public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
    // Only reached before the handshake completes; afterwards nothing is pending.
    let response = task.response as? HTTPURLResponse
    let retryAfter = WebSocketHandshakeError.retryAfter(
      fromHeader: response?.value(forHTTPHeaderField: "Retry-After"))
    finish(
      task,
      with: .failure(
        WebSocketHandshakeError(statusCode: response?.statusCode, retryAfter: retryAfter, underlying: error)))
  }
}

final class URLSessionWebSocketConnection: WebSocketConnection, @unchecked Sendable {
  private let task: URLSessionWebSocketTask

  init(task: URLSessionWebSocketTask) {
    self.task = task
  }

  func send(_ message: WebSocketMessage) {
    let urlSessionMessage: URLSessionWebSocketTask.Message
    switch message {
    case .text(let text): urlSessionMessage = .string(text)
    case .data(let data): urlSessionMessage = .data(data)
    }
    task.send(urlSessionMessage) { _ in }
  }

  func receive() async throws -> WebSocketMessage {
    do {
      switch try await task.receive() {
      case .string(let text): return .text(text)
      case .data(let data): return .data(data)
      @unknown default: return .data(Data())
      }
    } catch {
      if task.closeCode != .invalid {
        throw WebSocketCloseError(
          code: task.closeCode.rawValue,
          reason: task.closeReason.flatMap { String(data: $0, encoding: .utf8) }
        )
      }
      throw error
    }
  }

  func ping() async throws {
    let resumed = OSAllocatedUnfairLock(initialState: false)
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
      task.sendPing { error in
        let isFirst = resumed.withLock { done -> Bool in
          defer { done = true }
          return !done
        }
        guard isFirst else { return }
        if let error {
          continuation.resume(throwing: error)
        } else {
          continuation.resume()
        }
      }
    }
  }

  func close(code: Int, reason: String?) {
    task.cancel(
      with: URLSessionWebSocketTask.CloseCode(rawValue: code) ?? .normalClosure,
      reason: reason.map { Data($0.utf8) }
    )
  }
}
