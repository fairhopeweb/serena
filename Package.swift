// swift-tools-version: 6.4

import PackageDescription

/// Shared Swift 6.4+ compiler settings enforced across every Serena module.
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
    .library(name: "SerenaGPU", targets: ["SerenaGPU"]),
    .library(name: "SerenaText", targets: ["SerenaText"]),
    .library(name: "SerenaRuntime", targets: ["SerenaRuntime"]),
    .library(name: "SerenaA11y", targets: ["SerenaA11y"]),
    .library(name: "SerenaEdit", targets: ["SerenaEdit"]),
    .library(name: "SerenaHost", targets: ["SerenaHost"]),
    .library(name: "SerenaUI", targets: ["SerenaUI"]),
  ],
  dependencies: [],
  targets: [
    // MARK: - Zero-dependency foundation layers

    .target(
      name: "SerenaCore",
      swiftSettings: coreSwiftSettings
    ),
    .target(
      name: "SerenaLayout",
      dependencies: ["SerenaCore"],
      swiftSettings: coreSwiftSettings
    ),
    .target(
      name: "SerenaMotion",
      dependencies: ["SerenaCore", "SerenaLayout"],
      swiftSettings: coreSwiftSettings
    ),

    // MARK: - Renderer ABI, CPU oracle, GPU pipeline, & text engine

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
      name: "SerenaGPU",
      dependencies: ["SerenaCore", "SerenaMotion", "SerenaRender", "SerenaRef"],
      swiftSettings: coreSwiftSettings
    ),
    .target(
      name: "SerenaText",
      dependencies: ["SerenaCore", "SerenaRender", "SerenaRef"],
      swiftSettings: coreSwiftSettings
    ),
    .target(
      name: "SerenaRuntime",
      dependencies: [
        "SerenaCore",
        "SerenaMotion",
        "SerenaLayout",
        "SerenaRender",
        "SerenaRef",
        "SerenaGPU",
        "SerenaText",
      ],
      swiftSettings: coreSwiftSettings
    ),

    // MARK: - Phase 3: Accessibility, rich text editing, & cross-platform host shell

    .target(
      name: "SerenaA11y",
      dependencies: ["SerenaCore", "SerenaLayout"],
      swiftSettings: coreSwiftSettings
    ),
    .target(
      name: "SerenaEdit",
      dependencies: ["SerenaCore", "SerenaText"],
      swiftSettings: coreSwiftSettings
    ),
    .target(
      name: "SerenaHost",
      dependencies: ["SerenaCore", "SerenaLayout", "SerenaRuntime"],
      swiftSettings: coreSwiftSettings
    ),
    .target(
      name: "SerenaUI",
      dependencies: [
        "SerenaCore",
        "SerenaLayout",
        "SerenaMotion",
        "SerenaRender",
        "SerenaText",
        "SerenaRuntime",
        "SerenaA11y",
        "SerenaEdit",
        "SerenaHost",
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
        "SerenaGPU",
        "SerenaText",
        "SerenaRuntime",
        "SerenaA11y",
        "SerenaEdit",
        "SerenaHost",
        "SerenaUI",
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
      name: "SerenaGPUTests",
      dependencies: ["SerenaGPU", "SerenaRef", "SerenaRender", "SerenaMotion", "SerenaCore"],
      swiftSettings: coreSwiftSettings
    ),
    .testTarget(
      name: "SerenaTextTests",
      dependencies: ["SerenaText", "SerenaRef", "SerenaRender", "SerenaCore"],
      swiftSettings: coreSwiftSettings
    ),
    .testTarget(
      name: "SerenaRuntimeTests",
      dependencies: [
        "SerenaRuntime",
        "SerenaRef",
        "SerenaText",
        "SerenaGPU",
        "SerenaLayout",
        "SerenaMotion",
        "SerenaCore",
      ],
      swiftSettings: coreSwiftSettings
    ),
    .testTarget(
      name: "SerenaA11yTests",
      dependencies: ["SerenaA11y", "SerenaLayout", "SerenaCore"],
      swiftSettings: coreSwiftSettings
    ),
    .testTarget(
      name: "SerenaEditTests",
      dependencies: ["SerenaEdit", "SerenaText", "SerenaCore"],
      swiftSettings: coreSwiftSettings
    ),
    .testTarget(
      name: "SerenaHostTests",
      dependencies: ["SerenaHost", "SerenaRuntime", "SerenaLayout", "SerenaCore"],
      swiftSettings: coreSwiftSettings
    ),
    .testTarget(
      name: "SerenaUITests",
      dependencies: [
        "SerenaUI",
        "SerenaHost",
        "SerenaEdit",
        "SerenaA11y",
        "SerenaRuntime",
        "SerenaRef",
        "SerenaText",
        "SerenaMotion",
        "SerenaLayout",
        "SerenaCore",
      ],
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
