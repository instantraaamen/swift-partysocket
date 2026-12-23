# Security Policy

Please report vulnerabilities through [GitHub private vulnerability reporting](https://github.com/instantraaamen/swift-partysocket/security/advisories/new) rather than a public issue.

Tokens passed through `query` or `headers` are only placed on the connection request. The library does not log them or store them. An error taken out of `Disconnection.failed` can contain the URL of the request, query included: log the `Disconnection` instead. The sessions of the system can store cookies, credentials and responses: a session you pass to `PartySocket.fetch` and the one behind `URLSessionWebSocketTransport` store what their configuration says. Pass an ephemeral configuration to the transport to keep all of that in memory.
