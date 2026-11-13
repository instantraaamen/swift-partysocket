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
    // The plain description does repeat it, which is why it is not used.
    #expect("\(Disconnection.failed(error))".contains("s3cret"))

    let line = Disconnection.failed(error).logDescription
    #expect(line == "failed(NSURLErrorDomain -1005)")
    #expect(!line.contains("s3cret"))
    #expect(!line.contains("party.example.com"))
  }

  @Test func theOtherDisconnectionsKeepWhatTheServerSaid() {
    #expect(
      Disconnection.handshakeFailed(statusCode: 401, retryAfter: nil).logDescription
        == "handshakeFailed(401)")
    #expect(
      Disconnection.handshakeFailed(statusCode: 429, retryAfter: .seconds(30)).logDescription
        == "handshakeFailed(429, retryAfter: 30.0 seconds)")
    #expect(
      Disconnection.handshakeFailed(statusCode: nil, retryAfter: nil).logDescription
        == "handshakeFailed(no response)")
    #expect(Disconnection.connectionTimedOut.logDescription == "connectionTimedOut")
    #expect(Disconnection.closed(code: 1000, reason: "ended").logDescription == "closed(1000, ended)")
    #expect(Disconnection.closed(code: 1006, reason: nil).logDescription == "closed(1006)")
  }
}
