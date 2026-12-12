// swift-tools-version: 6.4

import PackageDescription

let settings: [SwiftSetting] = [
  .treatAllWarnings(as: .error),
  .strictMemorySafety(),
  .enableUpcomingFeature("ExistentialAny"),
  .enableUpcomingFeature("InternalImportsByDefault"),
  .enableUpcomingFeature("MemberImportVisibility"),
]

let package = Package(
  name: "API",
  platforms: [.macOS("27.0")],
  targets: [
    .executableTarget(name: "API", swiftSettings: settings),
    .testTarget(name: "APITests", dependencies: ["API"], swiftSettings: settings),
  ]
)
