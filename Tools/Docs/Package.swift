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
  name: "Docs",
  platforms: [.macOS("27.0")],
  targets: [
    .executableTarget(name: "Docs", swiftSettings: settings),
    .testTarget(name: "DocsTests", dependencies: ["Docs"], swiftSettings: settings),
  ]
)
