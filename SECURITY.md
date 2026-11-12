# Security Policy

Please report vulnerabilities through [GitHub private vulnerability reporting](https://github.com/instantraaamen/swift-partysocket/security/advisories/new) rather than a public issue.

Tokens passed through `query` or `headers` are only placed on the connection request. The library does not log them or store them.
