// swift-tools-version: 6.4

import CompilerPluginSupport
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

let cSerenaMacDesktopObjCSources: [String] = [
  "serena_mac_panel.m",
  "serena_mac_shortcuts.m",
  "serena_mac_tray.m",
  "serena_mac_displaylink.m",
  "serena_mac_shell.m",
  "serena_mac_dialogs_menus.m",
  "serena_mac_hdr_spell.m",
  "serena_mac_media.m",
  "serena_mac_open_url.m",
  "serena_mac_webview.m",
]

let cSerenaMacDesktopStubSources: [String] = [
  "serena_mac_desktop_stub.c",
  "serena_mac_open_url_stub.c",
  "serena_mac_webview_stub.c",
]

#if os(macOS)
  let cSerenaMacScrollSources: [String] = ["serena_mac_scroll.m"]
  let cSerenaMacScrollExclude: [String] = ["serena_mac_scroll_stub.c"]
  let cSerenaMacDesktopSources: [String] = cSerenaMacDesktopObjCSources
  let cSerenaMacDesktopExclude: [String] = cSerenaMacDesktopStubSources
#else
  let cSerenaMacScrollSources: [String] = ["serena_mac_scroll_stub.c"]
  let cSerenaMacScrollExclude: [String] = ["serena_mac_scroll.m"]
  let cSerenaMacDesktopSources: [String] = cSerenaMacDesktopStubSources
  let cSerenaMacDesktopExclude: [String] = cSerenaMacDesktopObjCSources
#endif

/// Helper for standard declarative sample app executables.
func exampleAppTarget(_ name: String) -> Target {
  .executableTarget(
    name: name,
    dependencies: ["Serena", "SerenaTooling", "SerenaInspector"],
    path: "Examples/\(name)",
    swiftSettings: coreSwiftSettings
  )
}

/// Helper for standard Swift Testing targets sharing `coreSwiftSettings`.
func serenaTestTarget(_ name: String, _ dependencies: [Target.Dependency]) -> Target {
  .testTarget(name: name, dependencies: dependencies, swiftSettings: coreSwiftSettings)
}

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
    .library(name: "SerenaKit", targets: ["SerenaKit"]),
    .library(name: "SerenaI18n", targets: ["SerenaI18n"]),
    .library(name: "SerenaMedia", targets: ["SerenaMedia"]),
    .library(name: "SerenaMermaid", targets: ["SerenaMermaid"]),
    .library(name: "SerenaMacros", targets: ["SerenaMacros"]),
    .library(name: "SerenaInspector", targets: ["SerenaInspector"]),
    .library(name: "SerenaTooling", targets: ["SerenaTooling"]),
    .library(name: "SerenaPerf", targets: ["SerenaPerf"]),
    .executable(name: "serena-cli", targets: ["serena-cli"]),
    .plugin(name: "SerenaPlugin", targets: ["SerenaPlugin"]),
    .executable(name: "serena-showcase", targets: ["SerenaShowcase"]),
    .executable(name: "serena-agent-workspace", targets: ["SerenaAgentWorkspace"]),
    .executable(name: "serena-studio", targets: ["SerenaStudio"]),
    .executable(name: "serena-mail", targets: ["SerenaMail"]),
    .executable(name: "serena-settings", targets: ["SerenaSettings"]),
    .executable(name: "serena-launcher", targets: ["SerenaLauncher"]),
    .executable(name: "serena-voice-hud", targets: ["SerenaVoiceHUD"]),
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
    .package(
      url: "https://github.com/apple/swift-configuration.git",
      from: "1.6.0",
      traits: ["JSON", "Logging", "CommandLineArguments"]
    ),
    .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.8.0"),
    .package(url: "https://github.com/swiftlang/swift-syntax.git", from: "604.0.0"),
    .package(url: "https://github.com/swift-cloud/serena-wgpu-deps.git", from: "0.1.1"),
    .package(url: "https://github.com/swift-cloud/serena-deps.git", from: "0.1.2"),
  ],
  targets: [
    // MARK: - Core foundation layers

    .target(
      name: "CSerenaAlloc",
      publicHeadersPath: "include"
    ),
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
      name: "SerenaMetal",
      dependencies: [
        "SerenaCore",
        "SerenaRender",
        .target(
          name: "CSerenaMacDesktop",
          condition: .when(platforms: [.macOS])
        ),
      ],
      swiftSettings: coreSwiftSettings,
      linkerSettings: [
        .linkedFramework("Metal", .when(platforms: [.macOS, .iOS], traits: ["SerenaMetal"])),
        .linkedFramework("QuartzCore", .when(platforms: [.macOS, .iOS], traits: ["SerenaMetal"])),
      ]
    ),
    .target(
      name: "CWebGPU",
      publicHeadersPath: "include"
    ),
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
        .product(name: "Logging", package: "swift-log"),
      ],
      swiftSettings: coreSwiftSettings
    ),
    .target(
      name: "CSerenaFonts",
      exclude: ["fonts"],
      publicHeadersPath: "include"
    ),
    .target(
      name: "SerenaText",
      dependencies: ["CSerenaFonts", "SerenaCore", "SerenaRender"],
      swiftSettings: coreSwiftSettings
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
        "SerenaGPU",
        "SerenaText",
        "SerenaImage",
      ],
      swiftSettings: coreSwiftSettings
    ),

    // MARK: - Phase 3: Accessibility, editing, host shell, & Swifty reactive UI

    .target(
      name: "CAccessKit",
      publicHeadersPath: "include"
    ),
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
    .target(
      name: "CSDL3",
      publicHeadersPath: "include"
    ),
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
      name: "CSerenaMacScroll",
      exclude: cSerenaMacScrollExclude,
      sources: cSerenaMacScrollSources,
      publicHeadersPath: "include",
      linkerSettings: [
        .linkedFramework("AppKit", .when(platforms: [.macOS])),
        .linkedFramework("Foundation", .when(platforms: [.macOS])),
        .linkedLibrary("objc", .when(platforms: [.macOS])),
      ]
    ),
    .target(
      name: "CSerenaMacDesktop",
      exclude: cSerenaMacDesktopExclude,
      sources: cSerenaMacDesktopSources,
      publicHeadersPath: "include",
      linkerSettings: [
        .linkedFramework("AppKit", .when(platforms: [.macOS])),
        .linkedFramework("AVFoundation", .when(platforms: [.macOS])),
        .linkedFramework("Carbon", .when(platforms: [.macOS])),
        .linkedFramework("CoreGraphics", .when(platforms: [.macOS])),
        .linkedFramework("CoreMedia", .when(platforms: [.macOS])),
        .linkedFramework("CoreVideo", .when(platforms: [.macOS])),
        .linkedFramework("Foundation", .when(platforms: [.macOS])),
        .linkedFramework("QuartzCore", .when(platforms: [.macOS])),
        .linkedFramework("Security", .when(platforms: [.macOS])),
        .linkedFramework("UniformTypeIdentifiers", .when(platforms: [.macOS])),
        .linkedFramework("UserNotifications", .when(platforms: [.macOS])),
        .linkedFramework("WebKit", .when(platforms: [.macOS])),
        .linkedLibrary("objc", .when(platforms: [.macOS])),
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
        .target(
          name: "CSerenaMacScroll",
          condition: .when(platforms: [.macOS])
        ),
        .target(
          name: "CSerenaMacDesktop",
          condition: .when(platforms: [.macOS])
        ),
        .product(name: "Subprocess", package: "swift-subprocess"),
        "SerenaCore",
        "SerenaLayout",
      ],
      swiftSettings: coreSwiftSettings,
      linkerSettings: [
        .linkedLibrary("comdlg32", .when(platforms: [.windows])),
        .linkedLibrary("shell32", .when(platforms: [.windows])),
      ]
    ),
    .target(
      name: "SerenaI18n",
      dependencies: ["SerenaCore"],
      swiftSettings: coreSwiftSettings
    ),
    .target(
      name: "SerenaUI",
      dependencies: [
        "SerenaCore",
        "SerenaI18n",
        "SerenaLayout",
        "SerenaMotion",
        "SerenaRender",
        "SerenaGPU",
        "SerenaText",
        "SerenaImage",
        "SerenaRuntime",
        "SerenaA11y",
        "SerenaEdit",
        "SerenaHost",
      ],
      swiftSettings: coreSwiftSettings
    ),
    .target(
      name: "SerenaMermaid",
      dependencies: ["SerenaCore", "SerenaUI"],
      swiftSettings: coreSwiftSettings
    ),
    .target(
      name: "SerenaMedia",
      dependencies: [
        "SerenaCore",
        "SerenaRender",
        "SerenaImage",
        "SerenaUI",
        .target(
          name: "CSerenaMacDesktop",
          condition: .when(platforms: [.macOS])
        ),
      ],
      swiftSettings: coreSwiftSettings
    ),
    .target(
      name: "SerenaKit",
      dependencies: [
        "SerenaCore",
        "SerenaI18n",
        "SerenaMermaid",
        "SerenaLayout",
        "SerenaMotion",
        "SerenaRender",
        "SerenaText",
        "SerenaImage",
        "SerenaRuntime",
        "SerenaA11y",
        "SerenaEdit",
        "SerenaHost",
        "SerenaUI",
      ],
      swiftSettings: coreSwiftSettings
    ),

    // MARK: - Phase 4: Swift-on-Server Live Agent Inspector & Tooling

    .target(
      name: "SerenaInspector",
      dependencies: [
        "SerenaCore",
        "SerenaLayout",
        "SerenaMotion",
        "SerenaRender",
        "SerenaRuntime",
        "SerenaA11y",
        "SerenaHost",
        "SerenaUI",
        .product(name: "NIOCore", package: "swift-nio"),
        .product(name: "NIOPosix", package: "swift-nio"),
        .product(name: "ServiceLifecycle", package: "swift-service-lifecycle"),
        .product(name: "Logging", package: "swift-log"),
      ],
      swiftSettings: coreSwiftSettings
    ),
    .target(
      name: "SerenaTooling",
      dependencies: [
        "SerenaCore",
        "SerenaLayout",
        "SerenaMotion",
        "SerenaRender",
        "SerenaGPU",
        "SerenaImage",
        "SerenaRuntime",
        "SerenaA11y",
        "SerenaHost",
        "SerenaUI",
        "SerenaInspector",
        .product(name: "ArgumentParser", package: "swift-argument-parser"),
        .product(name: "NIOCore", package: "swift-nio"),
        .product(name: "NIOPosix", package: "swift-nio"),
        .product(name: "_NIOFileSystem", package: "swift-nio"),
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
        "SerenaLayout",
        "SerenaMotion",
        "SerenaRender",
        "SerenaGPU",
        "SerenaText",
        "SerenaImage",
        "SerenaRuntime",
        "SerenaUI",
        .product(name: "ArgumentParser", package: "swift-argument-parser"),
        .product(name: "Logging", package: "swift-log"),
      ],
      swiftSettings: coreSwiftSettings
    ),

    // MARK: - Umbrella framework module

    .target(
      name: "Serena",
      dependencies: [
        "SerenaCore",
        "SerenaI18n",
        "SerenaMedia",
        "SerenaMermaid",
        "SerenaMotion",
        "SerenaLayout",
        "SerenaRender",
        "SerenaGPU",
        "SerenaText",
        "SerenaImage",
        "SerenaRuntime",
        "SerenaA11y",
        "SerenaEdit",
        "SerenaHost",
        "SerenaUI",
        "SerenaKit",
      ],
      swiftSettings: coreSwiftSettings
    ),

    // MARK: - Opt-in macro library (isolated from slim `Serena` umbrella)

    .macro(
      name: "SerenaMacrosPlugin",
      dependencies: [
        .product(name: "SwiftDiagnostics", package: "swift-syntax"),
        .product(name: "SwiftSyntax", package: "swift-syntax"),
        .product(name: "SwiftSyntaxBuilder", package: "swift-syntax"),
        .product(name: "SwiftSyntaxMacros", package: "swift-syntax"),
        .product(name: "SwiftCompilerPlugin", package: "swift-syntax"),
      ],
      swiftSettings: coreSwiftSettings
    ),
    .target(
      name: "SerenaMacros",
      dependencies: ["SerenaMacrosPlugin", "SerenaUI"],
      swiftSettings: coreSwiftSettings
    ),

    // MARK: - CLI, Command Plugin, & Sample Apps

    .executableTarget(
      name: "serena-cli",
      dependencies: [
        "SerenaTooling",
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
    exampleAppTarget("SerenaShowcase"),
    exampleAppTarget("SerenaAgentWorkspace"),
    .executableTarget(
      name: "SerenaStudio",
      dependencies: [
        "Serena",
        "SerenaTooling",
        "SerenaInspector",
        .product(name: "ArgumentParser", package: "swift-argument-parser"),
        .product(name: "Logging", package: "swift-log"),
        .product(name: "NIOCore", package: "swift-nio"),
        .product(name: "NIOHTTP1", package: "swift-nio"),
        .product(name: "NIOPosix", package: "swift-nio"),
        .product(name: "ServiceLifecycle", package: "swift-service-lifecycle"),
        .product(name: "Subprocess", package: "swift-subprocess"),
        .product(name: "SystemPackage", package: "swift-system"),
      ],
      path: "Examples/SerenaStudio",
      swiftSettings: coreSwiftSettings
    ),
    exampleAppTarget("SerenaMail"),
    exampleAppTarget("SerenaSettings"),
    exampleAppTarget("SerenaLauncher"),
    exampleAppTarget("SerenaVoiceHUD"),
    .executableTarget(
      name: "SerenaBench",
      dependencies: [
        "SerenaPerf",
        "Serena",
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
        "SerenaGPU", "SerenaRef", "SerenaRender", "SerenaMotion", "SerenaCore",
        .product(name: "Configuration", package: "swift-configuration"),
        .product(name: "Logging", package: "swift-log"),
      ]
    ),
    serenaTestTarget("SerenaTextTests", ["SerenaText", "SerenaRef", "SerenaRender", "SerenaCore"]),
    serenaTestTarget(
      "SerenaImageTests", ["SerenaImage", "SerenaRef", "SerenaRender", "SerenaCore"]
    ),
    serenaTestTarget(
      "SerenaPerfTests",
      [
        "SerenaPerf", "SerenaCore", "SerenaMotion", "SerenaLayout", "SerenaRender",
        "SerenaGPU", "SerenaRuntime", "SerenaUI",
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
        "SerenaHost", "CSDL3", "SerenaGPU", "SerenaRender", "SerenaRuntime", "SerenaLayout",
        "SerenaCore",
      ]
    ),
    serenaTestTarget("SerenaI18nTests", ["SerenaI18n", "SerenaCore", "SerenaUI"]),
    serenaTestTarget("SerenaMermaidTests", ["SerenaMermaid", "SerenaCore", "SerenaUI"]),
    serenaTestTarget(
      "SerenaMediaTests",
      ["SerenaMedia", "SerenaCore", "SerenaRender", "SerenaImage", "SerenaUI"]
    ),
    serenaTestTarget(
      "SerenaUITests",
      [
        "SerenaUI", "SerenaI18n", "SerenaHost", "SerenaEdit", "SerenaA11y", "SerenaRuntime",
        "SerenaGPU", "SerenaRender", "SerenaRef", "SerenaText", "SerenaMotion", "SerenaLayout",
        "SerenaCore",
      ]
    ),
    serenaTestTarget(
      "SerenaKitTests",
      [
        "SerenaKit", "SerenaI18n", "SerenaUI", "SerenaImage", "SerenaHost", "SerenaA11y",
        "SerenaEdit", "SerenaRuntime", "SerenaRender", "SerenaRef", "SerenaCore",
      ]
    ),
    serenaTestTarget(
      "SerenaInspectorTests",
      [
        "SerenaInspector", "SerenaUI", "SerenaHost", "SerenaA11y", "SerenaRuntime",
        "SerenaRender", "SerenaRef", "SerenaCore",
        .product(name: "Logging", package: "swift-log"),
        .product(name: "NIOCore", package: "swift-nio"),
        .product(name: "NIOPosix", package: "swift-nio"),
        .product(name: "ServiceLifecycle", package: "swift-service-lifecycle"),
      ]
    ),
    serenaTestTarget(
      "SerenaToolingTests",
      [
        "SerenaTooling", "SerenaInspector", "SerenaUI", "SerenaHost", "SerenaA11y",
        "SerenaRuntime", "SerenaGPU", "SerenaRender", "SerenaRef", "SerenaCore",
        .product(name: "ArgumentParser", package: "swift-argument-parser"),
        .product(name: "Configuration", package: "swift-configuration"),
        .product(name: "Logging", package: "swift-log"),
        .product(name: "NIOCore", package: "swift-nio"),
        .product(name: "NIOPosix", package: "swift-nio"),
        .product(name: "ServiceLifecycle", package: "swift-service-lifecycle"),
        .product(name: "Subprocess", package: "swift-subprocess"),
        .product(name: "SystemPackage", package: "swift-system"),
      ]
    ),
    serenaTestTarget(
      "SerenaMetalTests", ["SerenaMetal", "SerenaGPU", "SerenaRef", "SerenaRender", "SerenaCore"]
    ),
    serenaTestTarget(
      "SerenaMacrosTests",
      [
        "SerenaMacros", "SerenaMacrosPlugin", "SerenaUI", "SerenaCore",
        .product(name: "SwiftDiagnostics", package: "swift-syntax"),
        .product(name: "SwiftParser", package: "swift-syntax"),
        .product(name: "SwiftSyntax", package: "swift-syntax"),
        .product(name: "SwiftSyntaxMacroExpansion", package: "swift-syntax"),
        .product(name: "SwiftSyntaxMacros", package: "swift-syntax"),
      ]
    ),
    serenaTestTarget("SerenaSpikeTests", ["Serena"]),
  ],
  swiftLanguageModes: [.v6]
)
