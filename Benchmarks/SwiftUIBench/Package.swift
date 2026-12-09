// swift-tools-version: 6.4

import PackageDescription

let package = Package(
  name: "SwiftUIBench",
  platforms: [
    .macOS("27.0")
  ],
  products: [
    .executable(name: "swiftui-fw-bench", targets: ["SwiftUIBench"])
  ],
  targets: [
    .executableTarget(
      name: "SwiftUIBench",
      swiftSettings: [
        .treatAllWarnings(as: .error)
      ]
    )
  ]
)
