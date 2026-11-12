// swift-tools-version: 6.0

import PackageDescription

let package = Package(
  name: "swift-partysocket",
  platforms: [
    .iOS(.v16),
    .macOS(.v13),
    .tvOS(.v16),
    .watchOS(.v9),
  ],
  products: [
    .library(name: "PartySocket", targets: ["PartySocket"])
  ],
  targets: [
    .target(name: "PartySocket"),
    .testTarget(name: "PartySocketTests", dependencies: ["PartySocket"]),
  ]
)
