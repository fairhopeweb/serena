// swift-tools-version: 6.4

import PackageDescription

let benchSwiftSettings: [SwiftSetting] = [
  .treatAllWarnings(as: .error),
  .strictMemorySafety(),
  .enableUpcomingFeature("ExistentialAny"),
  .enableUpcomingFeature("InternalImportsByDefault"),
  .enableUpcomingFeature("MemberImportVisibility"),
  .enableUpcomingFeature("InferIsolatedConformances"),
  .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
  .enableUpcomingFeature("ImmutableWeakCaptures"),
]

let package = Package(
  name: "SerenaBenchHarness",
  platforms: [
    .macOS("27.0")
  ],
  products: [
    .executable(name: "serena-fw-bench", targets: ["serena-fw-bench"])
  ],
  dependencies: [
    .package(path: "../..")
  ],
  targets: [
    .executableTarget(
      name: "serena-fw-bench",
      dependencies: [
        .product(name: "Serena", package: "Serena")
      ],
      path: "Sources/SerenaBench",
      swiftSettings: benchSwiftSettings
    )
  ]
)
