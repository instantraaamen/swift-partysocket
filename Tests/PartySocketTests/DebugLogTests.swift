import Foundation
import Testing

@testable import PartySocket

/// The debug lines must not repeat the URL of a request: a token may be in its query.
@Suite struct DebugLogTests {
  @Test func aNetworkingErrorIsReducedToItsDomainAndCode() throws {
    let url = try #require(URL(string: "wss://party.example.com/parties/main/lobby?token=s3cret"))
    let error = URLError(
      .networkConnectionLost,
      userInfo: [
        NSURLErrorFailingURLErrorKey: url,
        NSURLErrorFailingURLStringErrorKey: url.absoluteString,
        NSLocalizedDescriptionKey: "The connection to \(url.absoluteString) was lost.",
      ])
    #expect("\(error)".contains("s3cret"))
    // However it is printed, on its own or inside the event.
    let event = WebSocketEvent.disconnected(.failed(error), willReconnect: true)
    #expect(!"\(Disconnection.failed(error))".contains("s3cret"))
    #expect(!String(reflecting: Disconnection.failed(error)).contains("s3cret"))
    #expect(!"\(event)".contains("s3cret"))

    let line = Disconnection.failed(error).description
    #expect(line == "failed(NSURLErrorDomain -1005)")
    #expect(!line.contains("s3cret"))
    #expect(!line.contains("party.example.com"))
  }

  /// `URLSession.shared` keeps the URL, the header fields and the response in a file.
  @Test func fetchHasNoCache() {
    #expect(PartySocket.fetchSession.configuration.urlCache == nil)
    #expect(PartySocket.fetchSession !== URLSession.shared)
  }

  @Test func theOtherDisconnectionsKeepWhatTheServerSaid() {
    #expect(
      Disconnection.handshakeFailed(statusCode: 401, retryAfter: nil).description
        == "handshakeFailed(401)")
    #expect(
      Disconnection.handshakeFailed(statusCode: 429, retryAfter: .seconds(30)).description
        == "handshakeFailed(429, retryAfter: 30.0 seconds)")
    #expect(
      Disconnection.handshakeFailed(statusCode: nil, retryAfter: nil).description
        == "handshakeFailed(no response)")
    #expect(Disconnection.connectionTimedOut.description == "connectionTimedOut")
    #expect(Disconnection.closed(code: 1000, reason: "ended").description == "closed(1000, ended)")
    #expect(Disconnection.closed(code: 1006, reason: nil).description == "closed(1006)")
  }
}
