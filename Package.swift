// swift-tools-version: 6.4

import PackageDescription

/// Shared Swift 6.4+ compiler settings enforced across every Serena module.
///
/// Design goals:
/// - Swift 6 strict concurrency + approachable concurrency (`NonisolatedNonsendingByDefault`)
/// - Opt-in strict memory safety (`strictMemorySafety()`) so every unsafe pointer / OS FFI call
///   must be explicitly audited and marked `unsafe`, mirroring Rust's `#![forbid(unsafe_code)]`
/// - Explicit existential syntax (`ExistentialAny`) and clean module hygiene
///   (`InternalImportsByDefault`, `MemberImportVisibility`)
let coreSwiftSettings: [SwiftSetting] = [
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
  name: "Serena",
  // Darwin minimum OS floors for Swift 6.4 stdlib Synchronization, Observation (SE-0506), Span,
  // InlineArray, and UniqueArray (SE-0527). Linux, Windows, Android, and Wasm ship these directly
  // in the Swift 6.4+ toolchain without OS-version floors.
  platforms: [
    .macOS("27.0"),
    .iOS("27.0"),
  ],
  products: [
    .library(name: "Serena", targets: ["Serena"]),
    .library(name: "SerenaCore", targets: ["SerenaCore"]),
    .library(name: "SerenaMotion", targets: ["SerenaMotion"]),
    .library(name: "SerenaLayout", targets: ["SerenaLayout"]),
    .library(name: "SerenaRender", targets: ["SerenaRender"]),
    .library(name: "SerenaRef", targets: ["SerenaRef"]),
    .library(name: "SerenaRuntime", targets: ["SerenaRuntime"]),
  ],
  dependencies: [],
  targets: [
    // MARK: - Zero-dependency foundation layers

    .target(
      name: "SerenaCore",
      swiftSettings: coreSwiftSettings
    ),
    .target(
      name: "SerenaMotion",
      dependencies: ["SerenaCore", "SerenaLayout"],
      swiftSettings: coreSwiftSettings
    ),
    .target(
      name: "SerenaLayout",
      dependencies: ["SerenaCore"],
      swiftSettings: coreSwiftSettings
    ),

    // MARK: - Renderer ABI, CPU reference oracle, & runtime

    .target(
      name: "SerenaRender",
      dependencies: ["SerenaCore"],
      swiftSettings: coreSwiftSettings
    ),
    .target(
      name: "SerenaRef",
      dependencies: ["SerenaCore", "SerenaRender"],
      swiftSettings: coreSwiftSettings
    ),
    .target(
      name: "SerenaRuntime",
      dependencies: [
        "SerenaCore",
        "SerenaMotion",
        "SerenaLayout",
        "SerenaRender",
      ],
      swiftSettings: coreSwiftSettings
    ),

    // MARK: - Umbrella framework module

    .target(
      name: "Serena",
      dependencies: [
        "SerenaCore",
        "SerenaMotion",
        "SerenaLayout",
        "SerenaRender",
        "SerenaRef",
        "SerenaRuntime",
      ],
      swiftSettings: coreSwiftSettings
    ),

    // MARK: - Swift Testing suites & executable architecture spikes

    .testTarget(
      name: "SerenaCoreTests",
      dependencies: ["SerenaCore"],
      swiftSettings: coreSwiftSettings
    ),
    .testTarget(
      name: "SerenaMotionTests",
      dependencies: ["SerenaMotion", "SerenaLayout", "SerenaCore"],
      swiftSettings: coreSwiftSettings
    ),
    .testTarget(
      name: "SerenaLayoutTests",
      dependencies: ["SerenaLayout", "SerenaCore"],
      swiftSettings: coreSwiftSettings
    ),
    .testTarget(
      name: "SerenaRenderTests",
      dependencies: ["SerenaRender", "SerenaCore"],
      swiftSettings: coreSwiftSettings
    ),
    .testTarget(
      name: "SerenaRefTests",
      dependencies: ["SerenaRef", "SerenaRender", "SerenaCore"],
      swiftSettings: coreSwiftSettings
    ),
    .testTarget(
      name: "SerenaSpikeTests",
      dependencies: ["Serena"],
      swiftSettings: coreSwiftSettings
    ),
  ],
  swiftLanguageModes: [.v6]
)
