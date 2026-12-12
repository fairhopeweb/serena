// swift-tools-version: 6.4

import PackageDescription

let package = Package(
  name: "HarfBuzzProof",
  platforms: [.macOS("27.0")],
  targets: [
    .binaryTarget(name: "CHarfBuzzBin", path: "CHarfBuzzBin.artifactbundle"),
    .executableTarget(
      name: "Proof",
      dependencies: ["CHarfBuzzBin"],
      cSettings: [.unsafeFlags(["-Wall", "-Wextra", "-Werror"])],
      linkerSettings: [.linkedLibrary("m", .when(platforms: [.linux]))]
    ),
  ]
)
