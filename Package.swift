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
    .library(name: "SerenaRuntime", targets: ["SerenaRuntime"]),
  ],
  dependencies: [
    // Phase 0 stays zero-external-dependency so core math, ABI, concurrency, and observation
    // spikes build in < 2 seconds on fresh Linux / macOS / Windows toolchains.
    // Phase 1+ will pull in the Swift-on-Server backbone as each layer lands:
    // - swift-system, swift-nio, async-http-client, swift-http-types, swift-service-lifecycle,
    //   swift-subprocess, swift-log, swift-metrics, swift-configuration
  ],
  targets: [
    // MARK: - Zero-dependency foundation layers

    .target(
      name: "SerenaCore",
      swiftSettings: coreSwiftSettings
    ),
    .target(
      name: "SerenaMotion",
      dependencies: ["SerenaCore"],
      swiftSettings: coreSwiftSettings
    ),
    .target(
      name: "SerenaLayout",
      dependencies: ["SerenaCore"],
      swiftSettings: coreSwiftSettings
    ),

    // MARK: - Renderer ABI & runtime

    .target(
      name: "SerenaRender",
      dependencies: ["SerenaCore"],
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
        "SerenaRuntime",
      ],
      swiftSettings: coreSwiftSettings
    ),

    // MARK: - Swift Testing suites & Phase 0 executable architecture spikes

    .testTarget(
      name: "SerenaCoreTests",
      dependencies: ["SerenaCore"],
      swiftSettings: coreSwiftSettings
    ),
    .testTarget(
      name: "SerenaMotionTests",
      dependencies: ["SerenaMotion", "SerenaCore"],
      swiftSettings: coreSwiftSettings
    ),
    .testTarget(
      name: "SerenaRenderTests",
      dependencies: ["SerenaRender", "SerenaCore"],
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
