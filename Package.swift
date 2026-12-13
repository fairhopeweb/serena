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

#if os(macOS) || os(iOS)
  let defaultTraits: Set<String> = ["SerenaMetal", "BundledSDL3", "BundledAccessKit"]
#else
  let defaultTraits: Set<String> = ["BundledWGPU", "BundledSDL3", "BundledAccessKit"]
#endif

/// Helper for standard Swift Testing targets sharing `coreSwiftSettings`.
func serenaTestTarget(_ name: String, _ dependencies: [Target.Dependency]) -> Target {
  .testTarget(name: name, dependencies: dependencies, swiftSettings: coreSwiftSettings)
}

let stageHarfBuzz = Context.environment["SERENA_BUNDLED_HARFBUZZ"] == "1"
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
    .library(name: "SerenaUI", targets: ["SerenaUI"]),
    .library(name: "SerenaDesktop", targets: ["SerenaDesktop"]),
    .library(name: "SerenaCode", targets: ["SerenaCode"]),
    .library(name: "SerenaMarkdown", targets: ["SerenaMarkdown"]),
    .library(name: "SerenaI18n", targets: ["SerenaI18n"]),
    .library(name: "SerenaMermaid", targets: ["SerenaMermaid"]),
    .library(name: "SerenaWebView", targets: ["SerenaWebView"]),
    .library(name: "SerenaTesting", targets: ["SerenaTesting"]),
    .library(name: "SerenaAppTooling", targets: ["SerenaAppTooling"]),
    .library(name: "SerenaInspector", targets: ["SerenaInspector"]),
    .library(name: "SerenaPerf", targets: ["SerenaPerf"]),
    .executable(name: "serena-cli", targets: ["serena-cli"]),
    .executable(name: "serena-metallib", targets: ["serena-metallib"]),
    .plugin(name: "SerenaPlugin", targets: ["SerenaPlugin"]),
    .executable(name: "serena-bench", targets: ["SerenaBench"]),
  ],
  traits: [
    .default(enabledTraits: defaultTraits),
    .trait(
      name: "SerenaMetal",
      description:
        "Enables the native Apple Metal GPU backend on macOS/iOS without wgpu-native/Naga."
    ),
    .trait(
      name: "BundledWGPU",
      description: "Statically links prebuilt wgpu-native via SwiftPM SE-0482 binary target."
    ),
    .trait(
      name: "BundledSDL3",
      description:
        "Statically links prebuilt lean video-only SDL3 via SwiftPM SE-0482 binary target."
    ),
    .trait(
      name: "BundledAccessKit",
      description: "Statically links prebuilt accesskit-c via SwiftPM SE-0482 binary target."
    ),
  ],
  dependencies: [
    .package(url: "https://github.com/apple/swift-nio.git", from: "2.105.0"),
    .package(url: "https://github.com/swift-server/swift-service-lifecycle.git", from: "2.13.0"),
    .package(url: "https://github.com/swiftlang/swift-subprocess.git", from: "1.0.0", traits: []),
    .package(url: "https://github.com/apple/swift-system.git", from: "1.9.0"),
    .package(url: "https://github.com/apple/swift-log.git", from: "1.17.0"),
    // Environment and in-memory providers only. The JSON trait links full Foundation on Linux.
    .package(url: "https://github.com/apple/swift-configuration.git", from: "1.6.0", traits: []),
    .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.8.0"),
    .package(url: "https://github.com/swift-cloud/serena-wgpu-deps.git", from: "0.1.1"),
    .package(url: "https://github.com/swift-cloud/serena-deps.git", from: "0.1.2"),
  ],
  targets: [
    // MARK: - Core foundation layers

    .target(name: "CSerenaAlloc", publicHeadersPath: "include"),
    .target(
      name: "SerenaCore",
      dependencies: [
        "CSerenaAlloc",
        .product(name: "Configuration", package: "swift-configuration"),
        .product(name: "Logging", package: "swift-log"),
        .product(
          name: "SystemPackage",
          package: "swift-system",
          condition: .when(platforms: [.macOS, .iOS, .linux, .windows, .android])
        ),
      ],
      swiftSettings: coreSwiftSettings
    ),
    .target(name: "SerenaLayout", swiftSettings: coreSwiftSettings),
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
      name: "SerenaMetal",
      dependencies: [
        "SerenaCore",
        "SerenaRender",
      ],
      swiftSettings: coreSwiftSettings,
      linkerSettings: [
        .linkedFramework("Metal", .when(platforms: [.macOS, .iOS], traits: ["SerenaMetal"])),
        .linkedFramework("QuartzCore", .when(platforms: [.macOS, .iOS], traits: ["SerenaMetal"])),
        .linkedFramework(
          "CoreGraphics", .when(platforms: [.macOS, .iOS], traits: ["SerenaMetal"])
        ),
      ]
    ),
    .target(name: "CWebGPU", publicHeadersPath: "include"),
    .target(
      name: "CSerenaWGPUBridge",
      dependencies: [
        .product(
          name: "CWGPUNativeBin",
          package: "serena-wgpu-deps",
          condition: .when(platforms: [.macOS, .linux, .windows], traits: ["BundledWGPU"])
        )
      ],
      publicHeadersPath: "include",
      linkerSettings: [
        .linkedFramework("Metal", .when(platforms: [.macOS, .iOS])),
        .linkedFramework("QuartzCore", .when(platforms: [.macOS, .iOS])),
        .linkedFramework("Foundation", .when(platforms: [.macOS, .iOS])),
        .linkedLibrary("objc", .when(platforms: [.macOS, .iOS])),
        .linkedLibrary("m", .when(platforms: [.linux])),
        .linkedLibrary("dl", .when(platforms: [.linux])),
        .linkedLibrary("pthread", .when(platforms: [.linux])),
        .linkedLibrary("d3dcompiler", .when(platforms: [.windows])),
        .linkedLibrary("ws2_32", .when(platforms: [.windows])),
        .linkedLibrary("userenv", .when(platforms: [.windows])),
        .linkedLibrary("bcrypt", .when(platforms: [.windows])),
        .linkedLibrary("ntdll", .when(platforms: [.windows])),
        .linkedLibrary("opengl32", .when(platforms: [.windows])),
        .linkedLibrary("propsys", .when(platforms: [.windows])),
        .linkedLibrary("runtimeobject", .when(platforms: [.windows])),
      ]
    ),
    .target(
      name: "SerenaGPU",
      dependencies: [
        "CWebGPU",
        .target(
          name: "SerenaMetal",
          condition: .when(platforms: [.macOS, .iOS], traits: ["SerenaMetal"])
        ),
        .target(
          name: "CSerenaWGPUBridge",
          condition: .when(platforms: [.macOS, .linux, .windows], traits: ["BundledWGPU"])
        ),
        "SerenaCore",
        "SerenaRender",
        "SerenaRef",
      ],
      swiftSettings: coreSwiftSettings
    ),
    .target(name: "CSerenaFonts", exclude: ["fonts"], publicHeadersPath: "include"),
    .target(
      name: "SerenaText",
      dependencies: ["CSerenaFonts", "SerenaCore", "SerenaRender"]
        + (stageHarfBuzz ? ["CHarfBuzzBin"] : []),
      swiftSettings: coreSwiftSettings + (stageHarfBuzz ? [.define("BundledHarfBuzz")] : []),
      linkerSettings: stageHarfBuzz ? [.linkedLibrary("m", .when(platforms: [.linux]))] : []
    ),
    .target(
      name: "SerenaImage",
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
        "SerenaText",
        "SerenaImage",
      ],
      swiftSettings: coreSwiftSettings
    ),

    // MARK: - Phase 3: Accessibility, editing, host shell, & Swifty reactive UI

    .target(name: "CAccessKit", publicHeadersPath: "include"),
    .target(
      name: "CSerenaAccessKitBridge",
      dependencies: [
        "CAccessKit",
        .product(
          name: "CAccessKitBin",
          package: "serena-deps",
          condition: .when(platforms: [.macOS, .linux, .windows], traits: ["BundledAccessKit"])
        ),
      ],
      publicHeadersPath: "include",
      linkerSettings: [
        .linkedFramework("AppKit", .when(platforms: [.macOS])),
        .linkedFramework("Foundation", .when(platforms: [.macOS])),
        .linkedFramework("CoreFoundation", .when(platforms: [.macOS])),
        .linkedLibrary("objc", .when(platforms: [.macOS])),
        .linkedLibrary("m", .when(platforms: [.linux])),
        .linkedLibrary("dl", .when(platforms: [.linux])),
        .linkedLibrary("pthread", .when(platforms: [.linux])),
        .linkedLibrary("bcrypt", .when(platforms: [.windows])),
        .linkedLibrary("ntdll", .when(platforms: [.windows])),
        .linkedLibrary("propsys", .when(platforms: [.windows])),
        .linkedLibrary("runtimeobject", .when(platforms: [.windows])),
        .linkedLibrary("uiautomationcore", .when(platforms: [.windows])),
        .linkedLibrary("userenv", .when(platforms: [.windows])),
        .linkedLibrary("ws2_32", .when(platforms: [.windows])),
      ]
    ),
    .target(
      name: "SerenaA11y",
      dependencies: [
        "CAccessKit",
        .target(
          name: "CSerenaAccessKitBridge",
          condition: .when(platforms: [.macOS, .linux, .windows], traits: ["BundledAccessKit"])
        ),
        "SerenaCore",
        "SerenaLayout",
      ],
      swiftSettings: coreSwiftSettings
    ),
    .target(
      name: "SerenaEdit",
      dependencies: ["SerenaCore", "SerenaText"],
      swiftSettings: coreSwiftSettings
    ),
    .target(name: "CSDL3", publicHeadersPath: "include"),
    .target(
      name: "CSerenaSDL3Bridge",
      dependencies: [
        .product(
          name: "CSDL3Bin",
          package: "serena-deps",
          condition: .when(platforms: [.macOS, .linux, .windows], traits: ["BundledSDL3"])
        )
      ],
      publicHeadersPath: "include",
      linkerSettings: [
        .linkedFramework("Cocoa", .when(platforms: [.macOS])),
        .linkedFramework("AppKit", .when(platforms: [.macOS])),
        .linkedFramework("CoreFoundation", .when(platforms: [.macOS])),
        .linkedFramework("CoreGraphics", .when(platforms: [.macOS])),
        .linkedFramework("CoreVideo", .when(platforms: [.macOS])),
        .linkedFramework("CoreServices", .when(platforms: [.macOS])),
        .linkedFramework("Foundation", .when(platforms: [.macOS])),
        .linkedFramework("IOKit", .when(platforms: [.macOS])),
        .linkedFramework("Carbon", .when(platforms: [.macOS])),
        .linkedFramework("Metal", .when(platforms: [.macOS])),
        .linkedFramework("QuartzCore", .when(platforms: [.macOS])),
        .linkedFramework("UniformTypeIdentifiers", .when(platforms: [.macOS])),
        .linkedLibrary("objc", .when(platforms: [.macOS])),
        .linkedLibrary("iconv", .when(platforms: [.macOS])),
        .linkedLibrary("m", .when(platforms: [.linux])),
        .linkedLibrary("dl", .when(platforms: [.linux])),
        .linkedLibrary("pthread", .when(platforms: [.linux])),
        .linkedLibrary("user32", .when(platforms: [.windows])),
        .linkedLibrary("gdi32", .when(platforms: [.windows])),
        .linkedLibrary("winmm", .when(platforms: [.windows])),
        .linkedLibrary("imm32", .when(platforms: [.windows])),
        .linkedLibrary("ole32", .when(platforms: [.windows])),
        .linkedLibrary("oleaut32", .when(platforms: [.windows])),
        .linkedLibrary("version", .when(platforms: [.windows])),
        .linkedLibrary("uuid", .when(platforms: [.windows])),
        .linkedLibrary("advapi32", .when(platforms: [.windows])),
        .linkedLibrary("setupapi", .when(platforms: [.windows])),
        .linkedLibrary("shell32", .when(platforms: [.windows])),
        .linkedLibrary("cfgmgr32", .when(platforms: [.windows])),
      ]
    ),
    .target(
      name: "SerenaHostSPI",
      dependencies: ["SerenaCore", "SerenaLayout"],
      swiftSettings: coreSwiftSettings
    ),
    .target(
      name: "SerenaMacWindow",
      dependencies: ["SerenaCore", "SerenaLayout", "SerenaHostSPI"],
      swiftSettings: coreSwiftSettings,
      linkerSettings: [
        .linkedFramework("AppKit", .when(platforms: [.macOS])),
        .linkedFramework("QuartzCore", .when(platforms: [.macOS])),
      ]
    ),
    .target(
      name: "SerenaMacShell",
      dependencies: [
        "SerenaCore", "SerenaHostSPI",
        .target(name: "SerenaMacWindow", condition: .when(platforms: [.macOS])),
      ],
      swiftSettings: coreSwiftSettings,
      linkerSettings: [
        .linkedFramework("AppKit", .when(platforms: [.macOS])),
        .linkedFramework("Carbon", .when(platforms: [.macOS])),
        .linkedFramework("Security", .when(platforms: [.macOS])),
        .linkedFramework("UniformTypeIdentifiers", .when(platforms: [.macOS])),
        .linkedFramework("UserNotifications", .when(platforms: [.macOS])),
      ]
    ),
    .target(
      name: "SerenaMacWebView",
      dependencies: [
        "SerenaCore", "SerenaLayout", "SerenaHostSPI",
        .target(name: "SerenaMacWindow", condition: .when(platforms: [.macOS])),
      ],
      swiftSettings: coreSwiftSettings,
      linkerSettings: [
        .linkedFramework("AppKit", .when(platforms: [.macOS])),
        .linkedFramework("WebKit", .when(platforms: [.macOS])),
      ]
    ),
    .target(
      name: "SerenaHost",
      dependencies: [
        "CSDL3",
        .target(
          name: "CSerenaSDL3Bridge",
          condition: .when(platforms: [.macOS, .linux, .windows], traits: ["BundledSDL3"])
        ),
        "SerenaHostSPI",
        .target(
          name: "SerenaMacWindow",
          condition: .when(platforms: [.macOS])
        ),
        "SerenaCore",
        "SerenaLayout",
      ],
      swiftSettings: coreSwiftSettings
    ),
    .target(name: "CSerenaSymbols", exclude: ["data"], publicHeadersPath: "include"),
    .target(
      name: "SerenaSymbols",
      dependencies: ["CSerenaSymbols"],
      swiftSettings: coreSwiftSettings
    ),
    .target(
      name: "SerenaUI",
      dependencies: [
        "SerenaCore",
        "SerenaLayout",
        "SerenaMotion",
        "SerenaRender",
        "SerenaSymbols",
        "SerenaText",
        "SerenaImage",
        "SerenaRuntime",
        "SerenaA11y",
        "SerenaEdit",
        "SerenaHostSPI",
      ],
      swiftSettings: coreSwiftSettings
    ),
    .target(
      name: "SerenaDesktop",
      dependencies: [
        "SerenaCore",
        "SerenaLayout",
        "SerenaRender",
        "SerenaGPU",
        "SerenaText",
        "SerenaRuntime",
        "SerenaA11y",
        "SerenaHostSPI",
        "SerenaHost",
        "SerenaUI",
        .target(
          name: "SerenaMacShell",
          condition: .when(platforms: [.macOS])
        ),
        .product(name: "Subprocess", package: "swift-subprocess"),
      ],
      swiftSettings: coreSwiftSettings,
      linkerSettings: [
        .linkedLibrary("comdlg32", .when(platforms: [.windows])),
        .linkedLibrary("shell32", .when(platforms: [.windows])),
      ]
    ),
    .target(
      name: "SerenaI18n",
      dependencies: ["SerenaCore", "SerenaLayout", "SerenaUI"],
      swiftSettings: coreSwiftSettings
    ),
    .target(
      name: "SerenaWebView",
      dependencies: [
        "SerenaCore",
        "SerenaLayout",
        "SerenaRuntime",
        "SerenaA11y",
        "SerenaHostSPI",
        "SerenaUI",
        .target(
          name: "SerenaMacWebView",
          condition: .when(platforms: [.macOS])
        ),
      ],
      swiftSettings: coreSwiftSettings
    ),
    .target(
      name: "SerenaMermaid",
      dependencies: ["SerenaCore", "SerenaUI"],
      swiftSettings: coreSwiftSettings
    ),
    .target(
      name: "SerenaCode",
      dependencies: [
        "SerenaCore",
        "SerenaLayout",
        "SerenaText",
        "SerenaRuntime",
        "SerenaUI",
      ],
      swiftSettings: coreSwiftSettings
    ),
    .target(
      name: "SerenaMarkdown",
      dependencies: [
        "SerenaCore",
        "SerenaLayout",
        "SerenaText",
        "SerenaRuntime",
        "SerenaUI",
      ],
      swiftSettings: coreSwiftSettings
    ),

    // MARK: - Testing, App Tooling, Live Inspector, & Internal CLI Kit

    .target(
      name: "SerenaTesting",
      dependencies: [
        "SerenaCore",
        "SerenaLayout",
        "SerenaMotion",
        "SerenaRender",
        "SerenaGPU",
        "SerenaRuntime",
        "SerenaA11y",
        "SerenaHostSPI",
        "SerenaUI",
      ],
      swiftSettings: coreSwiftSettings
    ),
    .target(
      name: "SerenaInspector",
      dependencies: [
        "SerenaCore",
        "SerenaLayout",
        "SerenaMotion",
        "SerenaRender",
        "SerenaRuntime",
        "SerenaA11y",
        "SerenaHostSPI",
        "SerenaUI",
        .product(name: "NIOCore", package: "swift-nio"),
        .product(name: "NIOPosix", package: "swift-nio"),
        .product(name: "ServiceLifecycle", package: "swift-service-lifecycle"),
        .product(name: "Logging", package: "swift-log"),
      ],
      swiftSettings: coreSwiftSettings
    ),
    .target(
      name: "SerenaFileWatching",
      dependencies: ["SerenaCore"],
      swiftSettings: coreSwiftSettings
    ),
    .target(
      name: "SerenaAppTooling",
      dependencies: [
        "SerenaFileWatching",
        "SerenaCore",
        "SerenaRender",
        "SerenaRuntime",
        "SerenaHostSPI",
        "SerenaHost",
        "SerenaUI",
        "SerenaDesktop",
        "SerenaTesting",
        "SerenaInspector",
        .product(name: "Subprocess", package: "swift-subprocess"),
        .product(name: "SystemPackage", package: "swift-system"),
        .product(name: "ServiceLifecycle", package: "swift-service-lifecycle"),
        .product(name: "UnixSignals", package: "swift-service-lifecycle"),
        .product(name: "Logging", package: "swift-log"),
      ],
      swiftSettings: coreSwiftSettings
    ),
    .target(
      name: "SerenaCLIKit",
      dependencies: [
        "SerenaFileWatching",
        "SerenaCore",
        "SerenaRender",
        "SerenaImage",
        "SerenaInspector",
        .product(name: "ArgumentParser", package: "swift-argument-parser"),
        .product(name: "NIOCore", package: "swift-nio"),
        .product(name: "NIOPosix", package: "swift-nio"),
        .product(name: "Subprocess", package: "swift-subprocess"),
        .product(name: "SystemPackage", package: "swift-system"),
        .product(name: "ServiceLifecycle", package: "swift-service-lifecycle"),
        .product(name: "UnixSignals", package: "swift-service-lifecycle"),
        .product(name: "Logging", package: "swift-log"),
      ],
      swiftSettings: coreSwiftSettings
    ),

    // MARK: - Phase 7: Performance & allocation gates

    .target(
      name: "SerenaPerf",
      dependencies: [
        "CSerenaAlloc",
        "SerenaCore",
        .product(name: "ArgumentParser", package: "swift-argument-parser"),
        .product(name: "Logging", package: "swift-log"),
      ],
      swiftSettings: coreSwiftSettings
    ),

    // MARK: - Umbrella framework module

    .target(
      name: "Serena",
      dependencies: ["SerenaCore", "SerenaUI", "SerenaDesktop"],
      swiftSettings: coreSwiftSettings
    ),

    // MARK: - CLI, command plugin, and benchmarks

    .executableTarget(
      name: "serena-metallib",
      dependencies: [
        "SerenaCore", "SerenaMetal",
        .product(name: "ArgumentParser", package: "swift-argument-parser"),
        .product(name: "Subprocess", package: "swift-subprocess"),
      ],
      path: "Sources/SerenaMetallib",
      swiftSettings: coreSwiftSettings
    ),
    .executableTarget(
      name: "serena-cli",
      dependencies: [
        "SerenaCLIKit",
        "SerenaCore",
        .product(name: "ArgumentParser", package: "swift-argument-parser"),
        .product(name: "Logging", package: "swift-log"),
      ],
      path: "Sources/SerenaCLI",
      swiftSettings: coreSwiftSettings
    ),
    .plugin(
      name: "SerenaPlugin",
      capability: .command(
        intent: .custom(
          verb: "serena",
          description: "Package and manage Serena apps (defaults to `package`)."
        ),
        permissions: [
          .writeToPackageDirectory(
            reason: "Write packaged app bundles into the package output directory."
          )
        ]
      ),
      dependencies: ["serena-cli"],
      path: "Plugins/SerenaPlugin"
    ),
    .executableTarget(
      name: "SerenaBench",
      dependencies: [
        "SerenaPerf", "SerenaMotion", "SerenaLayout", "SerenaRuntime", "SerenaGPU",
        "SerenaRender", "SerenaCore", "SerenaUI",
        .product(name: "ArgumentParser", package: "swift-argument-parser"),
        .product(name: "Logging", package: "swift-log"),
      ],
      path: "Examples/SerenaBench",
      swiftSettings: coreSwiftSettings
    ),

    // MARK: - Swift Testing suites & executable architecture spikes

    serenaTestTarget(
      "SerenaCoreTests",
      [
        "SerenaCore",
        .product(name: "Configuration", package: "swift-configuration"),
        .product(name: "Logging", package: "swift-log"),
      ]
    ),
    serenaTestTarget("SerenaMotionTests", ["SerenaMotion", "SerenaLayout", "SerenaCore"]),
    serenaTestTarget("SerenaLayoutTests", ["SerenaLayout", "SerenaCore"]),
    serenaTestTarget("SerenaRenderTests", ["SerenaRender", "SerenaCore"]),
    serenaTestTarget("SerenaRefTests", ["SerenaRef", "SerenaRender", "SerenaCore"]),
    serenaTestTarget(
      "SerenaGPUTests",
      [
        "SerenaGPU", "SerenaRef", "SerenaRender", "SerenaCore",
        .product(name: "Logging", package: "swift-log"),
      ]
    ),
    serenaTestTarget("SerenaTextTests", ["SerenaText", "SerenaRef", "SerenaRender", "SerenaCore"]),
    serenaTestTarget("SerenaImageTests", ["SerenaImage", "SerenaRender"]),
    serenaTestTarget(
      "SerenaPerfTests",
      [
        "SerenaBench", "SerenaPerf", "SerenaCore",
        "SerenaRuntime",
        .product(name: "ArgumentParser", package: "swift-argument-parser"),
      ]
    ),
    serenaTestTarget(
      "SerenaRuntimeTests",
      [
        "SerenaRuntime", "SerenaRender", "SerenaRef", "SerenaText", "SerenaImage",
        "SerenaGPU", "SerenaLayout", "SerenaMotion", "SerenaCore",
      ]
    ),
    serenaTestTarget("SerenaA11yTests", ["SerenaA11y", "SerenaLayout", "SerenaCore"]),
    serenaTestTarget("SerenaEditTests", ["SerenaEdit", "SerenaText", "SerenaCore"]),
    serenaTestTarget(
      "SerenaHostTests",
      [
        "SerenaHost", "SerenaHostSPI", "CSDL3", "SerenaRuntime",
        "SerenaLayout", "SerenaCore",
        .target(name: "SerenaMacWindow", condition: .when(platforms: [.macOS])),
      ]
    ),
    serenaTestTarget(
      "SerenaI18nTests", ["SerenaI18n", "SerenaCore", "SerenaUI", "SerenaGPU", "SerenaLayout"]),
    serenaTestTarget(
      "SerenaMermaidTests",
      ["SerenaMermaid", "SerenaCore", "SerenaUI", "SerenaGPU", "SerenaA11y", "SerenaRuntime"]
    ),
    serenaTestTarget(
      "SerenaWebViewTests",
      [
        "SerenaWebView", "SerenaHostSPI", "SerenaUI", "SerenaDesktop", "SerenaHost",
        "SerenaRender", "SerenaRuntime", "SerenaA11y", "SerenaLayout", "SerenaCore",
        "SerenaTesting", "SerenaGPU",
      ]
    ),
    serenaTestTarget(
      "SerenaDesktopTests",
      [
        "SerenaDesktop", "SerenaUI", "SerenaHostSPI", "SerenaHost", "SerenaA11y",
        "SerenaRuntime", "SerenaRender",
        "SerenaLayout", "SerenaCore",
        .target(name: "SerenaMacWindow", condition: .when(platforms: [.macOS])),
        .target(name: "SerenaMacShell", condition: .when(platforms: [.macOS])),
      ]
    ),
    serenaTestTarget(
      "SerenaUITests",
      [
        "SerenaImage",
        "SerenaUI", "SerenaDesktop", "SerenaHost", "SerenaHostSPI", "SerenaEdit",
        "SerenaA11y", "SerenaRuntime", "SerenaGPU", "SerenaRender", "SerenaText",
        "SerenaMotion", "SerenaLayout", "SerenaCore",
      ]
    ),
    serenaTestTarget(
      "SerenaCodeTests",
      [
        "SerenaCode", "SerenaUI", "SerenaRuntime", "SerenaGPU", "SerenaRender",
        "SerenaText", "SerenaLayout", "SerenaCore",
      ]
    ),
    serenaTestTarget(
      "SerenaMarkdownTests",
      [
        "SerenaA11y", "SerenaHostSPI",
        "SerenaMarkdown", "SerenaMermaid", "SerenaCode", "SerenaUI", "SerenaRuntime", "SerenaGPU",
        "SerenaRender", "SerenaText", "SerenaLayout", "SerenaCore",
      ]
    ),
    serenaTestTarget(
      "SerenaInspectorTests",
      [
        "SerenaLayout",
        "SerenaInspector", "SerenaUI", "SerenaHostSPI", "SerenaA11y",
        "SerenaRuntime", "SerenaGPU", "SerenaRender", "SerenaCore",
        .product(name: "Logging", package: "swift-log"),
        .product(name: "NIOCore", package: "swift-nio"),
        .product(name: "NIOPosix", package: "swift-nio"),
        .product(name: "ServiceLifecycle", package: "swift-service-lifecycle"),
      ]
    ),
    serenaTestTarget(
      "SerenaTestingTests",
      [
        "SerenaLayout", "SerenaMotion",
        "SerenaTesting", "SerenaAppTooling", "SerenaDesktop", "SerenaInspector", "SerenaUI",
        "SerenaHost", "SerenaHostSPI", "SerenaA11y", "SerenaRuntime", "SerenaGPU",
        "SerenaRender", "SerenaCore", "SerenaEdit", "SerenaText",
      ]
    ),
    serenaTestTarget(
      "SerenaCLIKitTests",
      [
        "SerenaFileWatching",
        "SerenaLayout",
        "SerenaCLIKit", "SerenaAppTooling", "SerenaTesting", "SerenaDesktop", "SerenaInspector",
        "SerenaUI", "SerenaHostSPI", "SerenaA11y", "SerenaRuntime", "SerenaGPU",
        "SerenaRender", "SerenaCore",
        .product(name: "ArgumentParser", package: "swift-argument-parser"),
        .product(name: "Logging", package: "swift-log"),
        .product(name: "NIOCore", package: "swift-nio"),
        .product(name: "ServiceLifecycle", package: "swift-service-lifecycle"),
        .product(name: "Subprocess", package: "swift-subprocess"),
        .product(name: "SystemPackage", package: "swift-system"),
      ]
    ),
    serenaTestTarget(
      "SerenaMetalTests", ["SerenaMetal", "SerenaGPU", "SerenaRef", "SerenaRender", "SerenaCore"]
    ),
    .target(
      name: "SerenaEndurance",
      dependencies: [
        "SerenaCore", "SerenaHostSPI", "SerenaInspector", "SerenaRender", "SerenaRuntime",
        "SerenaTesting", "SerenaUI", .product(name: "NIOCore", package: "swift-nio"),
      ],
      path: "Tests/SerenaEndurance",
      swiftSettings: coreSwiftSettings
    ),
    serenaTestTarget(
      "SerenaSpikeTests",
      [
        "SerenaCore", "SerenaUI", "SerenaDesktop", "SerenaWebView", "SerenaLayout", "SerenaA11y",
        "SerenaMotion", "SerenaRender", "SerenaGPU", "SerenaRuntime", "SerenaEndurance",
        "SerenaText", "SerenaImage", "SerenaHost", "SerenaHostSPI", "SerenaTesting",
        .target(name: "SerenaMacWebView", condition: .when(platforms: [.macOS])),
        .target(name: "SerenaMacWindow", condition: .when(platforms: [.macOS])),
        .target(name: "SerenaMacShell", condition: .when(platforms: [.macOS])),
      ]
    ),
  ]
    + (stageHarfBuzz
      ? [.binaryTarget(name: "CHarfBuzzBin", path: ".serena-native/CHarfBuzzBin.artifactbundle")]
      : []),
  swiftLanguageModes: [.v6]
)

if Context.environment["SERENA_ENDURANCE_PROBE"] == "1" {
  package.targets.append(
    .executableTarget(
      name: "serena-endurance", dependencies: ["SerenaEndurance"],
      path: "Tools/Endurance", swiftSettings: coreSwiftSettings
    )
  )
}
