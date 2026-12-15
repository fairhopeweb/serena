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

func module(
  _ name: String, _ dependencies: [Target.Dependency] = [],
  linkerSettings: [LinkerSetting]? = nil
) -> Target {
  .target(
    name: name, dependencies: dependencies, swiftSettings: coreSwiftSettings,
    linkerSettings: linkerSettings
  )
}

func tests(_ name: String, _ dependencies: [Target.Dependency]) -> Target {
  .testTarget(name: name, dependencies: dependencies, swiftSettings: coreSwiftSettings)
}

func frameworks(_ names: [String], on platforms: Platform...) -> [LinkerSetting] {
  names.map { .linkedFramework($0, .when(platforms: platforms)) }
}

func libraries(_ names: [String], on platforms: Platform...) -> [LinkerSetting] {
  names.map { .linkedLibrary($0, .when(platforms: platforms)) }
}

let argumentParser = Target.Dependency.product(
  name: "ArgumentParser", package: "swift-argument-parser")
let logging = Target.Dependency.product(name: "Logging", package: "swift-log")
let configuration = Target.Dependency.product(name: "Configuration", package: "swift-configuration")
let nioCore = Target.Dependency.product(name: "NIOCore", package: "swift-nio")
let nioPosix = Target.Dependency.product(name: "NIOPosix", package: "swift-nio")
let lifecycle = Target.Dependency.product(
  name: "ServiceLifecycle", package: "swift-service-lifecycle")
let unixSignals = Target.Dependency.product(name: "UnixSignals", package: "swift-service-lifecycle")
let subprocess = Target.Dependency.product(name: "Subprocess", package: "swift-subprocess")
let systemPackage = Target.Dependency.product(name: "SystemPackage", package: "swift-system")

func bundled(_ name: String, _ trait: String, from package: String? = nil) -> Target.Dependency {
  let condition = TargetDependencyCondition.when(
    platforms: [.macOS, .linux, .windows], traits: [trait])
  if let package { return .product(name: name, package: package, condition: condition) }
  return .target(name: name, condition: condition)
}

func macOS(_ name: String) -> Target.Dependency {
  .target(name: name, condition: .when(platforms: [.macOS]))
}

let libraryNames = [
  "Serena", "SerenaCore", "SerenaMotion", "SerenaLayout", "SerenaRender",
  "SerenaUI", "SerenaDesktop", "SerenaCode", "SerenaMarkdown", "SerenaI18n", "SerenaMermaid",
  "SerenaWebView", "SerenaTesting", "SerenaAppTooling", "SerenaInspector", "SerenaPerf",
  "SerenaMetalInterop", "SerenaGPU", "SerenaImage", "SerenaCharts",
]

let stageHarfBuzz = Context.environment["SERENA_BUNDLED_HARFBUZZ"] == "1"
let package = Package(
  name: "Serena",
  // The Darwin deployment floors provide the Swift 6.4 ownership and observation APIs.
  platforms: [.macOS("27.0"), .iOS("27.0")],
  products: libraryNames.map { .library(name: $0, targets: [$0]) } + [
    .executable(name: "serena-cli", targets: ["serena-cli"]),
    .executable(name: "serena-metallib", targets: ["serena-metallib"]),
    .plugin(name: "SerenaPlugin", targets: ["SerenaPlugin"]),
    .executable(name: "serena-bench", targets: ["SerenaBench"]),
  ],
  traits: [
    .default(enabledTraits: defaultTraits),
    .trait(name: "WebKitPrivateSPI", description: "Use private WebKit configuration on macOS."),
    .trait(name: "SerenaMetal", description: "Native Metal rendering on macOS and iOS."),
    .trait(name: "BundledWGPU", description: "Statically linked wgpu-native binary."),
    .trait(name: "BundledSDL3", description: "Statically linked video-only SDL3 binary."),
    .trait(name: "BundledAccessKit", description: "Statically linked accesskit-c binary."),
  ],
  dependencies: [
    .package(url: "https://github.com/apple/swift-nio.git", from: "2.105.0"),
    .package(url: "https://github.com/swift-server/swift-service-lifecycle.git", from: "2.13.0"),
    .package(url: "https://github.com/swiftlang/swift-subprocess.git", from: "1.0.0", traits: []),
    .package(url: "https://github.com/apple/swift-system.git", from: "1.9.0"),
    .package(url: "https://github.com/apple/swift-collections.git", from: "1.7.0"),
    .package(url: "https://github.com/apple/swift-log.git", from: "1.17.0"),
    // Environment and in-memory providers only. The JSON trait links full Foundation on Linux.
    .package(url: "https://github.com/apple/swift-configuration.git", from: "1.6.0", traits: []),
    .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.8.0"),
    .package(url: "https://github.com/swift-cloud/serena-wgpu-deps.git", from: "0.1.1"),
    .package(url: "https://github.com/swift-cloud/serena-deps.git", from: "0.1.2"),
  ],
  targets: [
    .target(name: "CSerenaAlloc", publicHeadersPath: "include"),
    module(
      "SerenaCore",
      [
        "CSerenaAlloc",
        .product(name: "DequeModule", package: "swift-collections"),
        configuration,
        logging,
        .product(
          name: "SystemPackage",
          package: "swift-system",
          condition: .when(platforms: [.macOS, .iOS, .linux, .windows, .android])
        ),
      ]
    ),
    module("SerenaLayout"),
    module("SerenaMotion", ["SerenaCore", "SerenaLayout"]),

    // MARK: - Rendering, text, and images
    module("SerenaRender", ["SerenaCore"]),
    module("SerenaRef", ["SerenaCore", "SerenaRender"]),
    module(
      "SerenaMetal",
      ["SerenaCore", "SerenaRender"],
      linkerSettings: ["Metal", "QuartzCore", "CoreGraphics", "IOSurface"].map {
        .linkedFramework($0, .when(platforms: [.macOS, .iOS], traits: ["SerenaMetal"]))
      }
    ),
    module(
      "SerenaMetalInterop", ["SerenaCore", "SerenaRender", macOS("SerenaMetal")],
      linkerSettings: frameworks(["Metal", "IOSurface"], on: .macOS)
    ),
    .target(name: "CWebGPU", publicHeadersPath: "include"),
    .target(
      name: "CSerenaWGPUBridge",
      dependencies: [bundled("CWGPUNativeBin", "BundledWGPU", from: "serena-wgpu-deps")],
      publicHeadersPath: "include",
      linkerSettings: frameworks(["Metal", "QuartzCore", "Foundation"], on: .macOS, .iOS)
        + libraries(["objc"], on: .macOS, .iOS)
        + libraries(["m", "dl", "pthread"], on: .linux)
        + libraries(
          [
            "d3dcompiler", "ws2_32", "userenv", "bcrypt", "ntdll", "opengl32", "propsys",
            "runtimeobject",
          ], on: .windows)
    ),
    module(
      "SerenaGPU",
      [
        "CWebGPU",
        .target(
          name: "SerenaMetal",
          condition: .when(platforms: [.macOS, .iOS], traits: ["SerenaMetal"])
        ),
        bundled("CSerenaWGPUBridge", "BundledWGPU"),
        "SerenaCore", "SerenaRender", "SerenaRef",
      ]
    ),
    .target(name: "CSerenaFonts", exclude: ["fonts"], publicHeadersPath: "include"),
    .target(
      name: "SerenaText",
      dependencies: ["CSerenaFonts", "SerenaCore", "SerenaRender"]
        + (stageHarfBuzz ? ["CHarfBuzzBin"] : []),
      swiftSettings: coreSwiftSettings + (stageHarfBuzz ? [.define("BundledHarfBuzz")] : []),
      linkerSettings: stageHarfBuzz ? [.linkedLibrary("m", .when(platforms: [.linux]))] : []
    ),
    module("SerenaImage", ["SerenaCore", "SerenaRender"]),
    module(
      "SerenaRuntime",
      ["SerenaCore", "SerenaMotion", "SerenaLayout", "SerenaRender", "SerenaText", "SerenaImage"]),

    // MARK: - Accessibility, editing, and desktop hosts
    .target(name: "CAccessKit", publicHeadersPath: "include"),
    .target(
      name: "CSerenaAccessKitBridge",
      dependencies: [
        "CAccessKit",
        bundled("CAccessKitBin", "BundledAccessKit", from: "serena-deps"),
      ],
      publicHeadersPath: "include",
      linkerSettings: frameworks(["AppKit", "Foundation", "CoreFoundation"], on: .macOS)
        + libraries(["objc"], on: .macOS)
        + libraries(["m", "dl", "pthread"], on: .linux)
        + libraries(
          ["bcrypt", "ntdll", "propsys", "runtimeobject", "uiautomationcore", "userenv", "ws2_32"],
          on: .windows)
    ),
    module(
      "SerenaA11y",
      [
        "CAccessKit",
        bundled("CSerenaAccessKitBridge", "BundledAccessKit"),
        "SerenaCore", "SerenaLayout",
      ]
    ),
    module("SerenaEdit", ["SerenaCore", "SerenaText"]),
    .target(
      name: "CSDL3", publicHeadersPath: "include",
      linkerSettings: libraries(
        ["user32", "advapi32", "gdi32", "ole32", "uuid", "comctl32"], on: .windows)
        + libraries(["dl", "pthread"], on: .linux)
    ),
    .target(
      name: "CSerenaSDL3Bridge",
      dependencies: [bundled("CSDL3Bin", "BundledSDL3", from: "serena-deps")],
      publicHeadersPath: "include",
      linkerSettings: frameworks(
        [
          "Cocoa", "AppKit", "CoreFoundation", "CoreGraphics", "CoreVideo", "CoreServices",
          "Foundation", "IOKit", "Carbon", "Metal", "QuartzCore", "UniformTypeIdentifiers",
        ], on: .macOS)
        + libraries(["objc", "iconv"], on: .macOS)
        + libraries(["m", "dl", "pthread"], on: .linux)
        + libraries(
          [
            "user32", "gdi32", "winmm", "imm32", "ole32", "oleaut32", "version", "uuid", "advapi32",
            "setupapi", "shell32", "cfgmgr32",
          ], on: .windows)
    ),
    module("SerenaHostSPI", ["SerenaCore", "SerenaLayout"]),
    .target(name: "CSerenaMainLoopSignals", publicHeadersPath: "include"),
    .target(
      name: "CSerenaWindowsMainLoop", publicHeadersPath: "include",
      linkerSettings: libraries(["user32", "bcrypt"], on: .windows)
    ),
    module(
      "SerenaMainLoop",
      [
        "SerenaCore", "SerenaHostSPI",
        .target(name: "CSerenaMainLoopSignals", condition: .when(platforms: [.linux])),
        .target(name: "CSerenaWindowsMainLoop", condition: .when(platforms: [.windows])),
      ]
    ),
    module(
      "SerenaMacWindow",
      ["SerenaCore", "SerenaLayout", "SerenaHostSPI"],
      linkerSettings: frameworks(["AppKit", "QuartzCore"], on: .macOS)
    ),
    module(
      "SerenaMacShell",
      ["SerenaCore", "SerenaHostSPI", macOS("SerenaMacWindow")],
      linkerSettings: frameworks(
        [
          "AppKit", "Carbon", "Security", "UniformTypeIdentifiers", "UserNotifications",
          "AudioToolbox",
        ],
        on: .macOS)
    ),
    module(
      "SerenaMacWebView",
      ["SerenaCore", "SerenaLayout", "SerenaHostSPI", macOS("SerenaMacWindow")],
      linkerSettings: frameworks(["AppKit", "WebKit", "Network"], on: .macOS)
    ),
    module(
      "SerenaHost",
      [
        "CSDL3",
        bundled("CSerenaSDL3Bridge", "BundledSDL3"),
        "SerenaHostSPI", macOS("SerenaMacWindow"), "SerenaCore", "SerenaLayout",
      ]
    ),

    // MARK: - View composition and optional UI libraries
    .target(name: "CSerenaSymbols", exclude: ["data"], publicHeadersPath: "include"),
    module("SerenaSymbols", ["CSerenaSymbols"]),
    module(
      "SerenaUI",
      [
        "SerenaCore", "SerenaLayout", "SerenaMotion", "SerenaRender", "SerenaSymbols",
        "SerenaText", "SerenaImage", "SerenaRuntime", "SerenaA11y", "SerenaEdit",
        "SerenaHostSPI",
      ]
    ),
    module(
      "SerenaDesktop",
      [
        "SerenaCore", "SerenaLayout", "SerenaRender", "SerenaGPU", "SerenaText",
        "SerenaRuntime", "SerenaA11y", "SerenaHostSPI", "SerenaHost", "SerenaUI",
        macOS("SerenaMacShell"),
        .target(name: "SerenaMainLoop", condition: .when(platforms: [.linux, .windows])),
        subprocess,
      ],
      linkerSettings: libraries(["comdlg32", "shell32"], on: .windows)
    ),
    module("SerenaI18n", ["SerenaCore", "SerenaLayout", "SerenaUI"]),
    .target(
      name: "CSerenaWebView",
      linkerSettings: libraries(["dl"], on: .linux)
        + libraries(["ole32", "user32", "gdi32"], on: .windows)
    ),
    module(
      "SerenaWebView",
      [
        "SerenaCore", "SerenaLayout", "SerenaRuntime", "SerenaA11y", "SerenaHostSPI",
        "SerenaUI", "SerenaRender", macOS("SerenaMacWebView"),
        .target(name: "CSerenaWebView", condition: .when(platforms: [.linux, .windows])),
      ]
    ),
    module("SerenaCharts", ["SerenaCore", "SerenaLayout", "SerenaUI"]),
    module("SerenaMermaid", ["SerenaCore", "SerenaUI"]),
    module(
      "SerenaCode", ["SerenaCore", "SerenaLayout", "SerenaText", "SerenaRuntime", "SerenaUI"]),
    module(
      "SerenaMarkdown",
      ["SerenaCore", "SerenaLayout", "SerenaText", "SerenaRuntime", "SerenaUI"]
    ),

    // MARK: - Testing, inspection, and tooling
    module(
      "SerenaTesting",
      [
        "SerenaCore", "SerenaLayout", "SerenaMotion", "SerenaRender", "SerenaGPU",
        "SerenaRuntime", "SerenaA11y", "SerenaHostSPI", "SerenaUI",
      ]
    ),
    module(
      "SerenaInspector",
      [
        "SerenaCore", "SerenaLayout", "SerenaMotion", "SerenaRender", "SerenaRuntime",
        "SerenaA11y", "SerenaHostSPI", "SerenaUI", nioCore, nioPosix, lifecycle, logging,
      ]
    ),
    module("SerenaFileWatching", ["SerenaCore"]),
    module(
      "SerenaAppTooling",
      [
        "SerenaFileWatching", "SerenaCore", "SerenaRender", "SerenaRuntime", "SerenaHostSPI",
        "SerenaHost", "SerenaUI", "SerenaDesktop", "SerenaTesting", "SerenaInspector",
        subprocess, systemPackage, lifecycle, unixSignals, logging,
      ]
    ),
    module(
      "SerenaCLIKit",
      [
        "SerenaFileWatching", "SerenaCore", "SerenaRender", "SerenaImage", "SerenaInspector",
        argumentParser, nioCore, nioPosix, subprocess, systemPackage, lifecycle, unixSignals,
        logging,
      ]
    ),
    module("SerenaPerf", ["CSerenaAlloc", "SerenaCore", argumentParser, logging]),
    module("SerenaComparison", ["SerenaPerf", argumentParser, subprocess, systemPackage]),

    module("Serena", ["SerenaCore", "SerenaUI", "SerenaDesktop"]),
    .executableTarget(
      name: "serena-metallib",
      dependencies: ["SerenaCore", "SerenaMetal", argumentParser, subprocess],
      path: "Sources/SerenaMetallib",
      swiftSettings: coreSwiftSettings
    ),
    .executableTarget(
      name: "serena-cli",
      dependencies: [
        "SerenaCLIKit", "SerenaCore", "SerenaPerf", "SerenaComparison", argumentParser, logging,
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
        "SerenaPerf", "SerenaComparison", "SerenaMotion", "SerenaLayout", "SerenaRuntime",
        "SerenaGPU", "SerenaRender", "SerenaCore", "SerenaUI", argumentParser, logging,
      ],
      path: "Examples/SerenaBench",
      swiftSettings: coreSwiftSettings
    ),

    tests("SerenaCoreTests", ["SerenaCore", configuration, logging]),
    tests("SerenaMotionTests", ["SerenaMotion", "SerenaLayout", "SerenaCore"]),
    tests("SerenaLayoutTests", ["SerenaLayout", "SerenaCore"]),
    tests("SerenaRenderTests", ["SerenaRender", "SerenaCore"]),
    tests("SerenaRefTests", ["SerenaRef", "SerenaRender", "SerenaCore"]),
    tests("SerenaGPUTests", ["SerenaGPU", "SerenaRef", "SerenaRender", "SerenaCore", logging]),
    tests("SerenaTextTests", ["SerenaText", "SerenaRef", "SerenaRender", "SerenaCore"]),
    tests(
      "SerenaChartsTests",
      [
        "SerenaCharts", "SerenaCore", "SerenaLayout", "SerenaUI", "SerenaTesting", "SerenaGPU",
        "SerenaRender", "SerenaRuntime", "SerenaA11y", "SerenaRef",
      ]),
    tests("SerenaImageTests", ["SerenaImage", "SerenaRender"]),
    tests(
      "SerenaPerfTests",
      [
        "SerenaBench", "SerenaComparison", "SerenaPerf", "SerenaCore", "SerenaRuntime",
        argumentParser,
      ]
    ),
    tests(
      "SerenaRuntimeTests",
      [
        "SerenaRuntime", "SerenaRender", "SerenaRef", "SerenaText", "SerenaImage", "SerenaGPU",
        "SerenaLayout", "SerenaMotion", "SerenaCore",
      ]
    ),
    tests("SerenaA11yTests", ["SerenaA11y", "SerenaLayout", "SerenaCore"]),
    tests("SerenaEditTests", ["SerenaEdit", "SerenaText", "SerenaCore"]),
    tests("SerenaMainLoopTests", ["SerenaMainLoop", "SerenaHostSPI", "SerenaCore"]),
    tests(
      "SerenaHostTests",
      [
        "SerenaHost", "SerenaHostSPI", "CSDL3", "SerenaRuntime", "SerenaLayout", "SerenaCore",
        macOS("SerenaMacWindow"),
      ]),
    tests(
      "SerenaI18nTests", ["SerenaI18n", "SerenaCore", "SerenaUI", "SerenaGPU", "SerenaLayout"]),
    tests(
      "SerenaMermaidTests",
      ["SerenaMermaid", "SerenaCore", "SerenaUI", "SerenaGPU", "SerenaA11y", "SerenaRuntime"]),
    tests(
      "SerenaWebViewTests",
      [
        "SerenaWebView", "SerenaHostSPI", "SerenaUI", "SerenaDesktop", "SerenaHost",
        "SerenaRender", "SerenaRuntime", "SerenaA11y", "SerenaLayout", "SerenaCore",
        "SerenaTesting", "SerenaGPU",
      ]),
    tests(
      "SerenaDesktopTests",
      [
        "SerenaDesktop", "SerenaUI", "SerenaHostSPI", "SerenaHost", "SerenaA11y",
        "SerenaRuntime", "SerenaRender", "SerenaLayout", "SerenaCore", macOS("SerenaMacWindow"),
        macOS("SerenaMacShell"),
      ]),
    tests(
      "SerenaUITests",
      [
        "SerenaImage", "SerenaUI", "SerenaDesktop", "SerenaHost", "SerenaHostSPI", "SerenaEdit",
        "SerenaA11y", "SerenaRuntime", "SerenaGPU", "SerenaRender", "SerenaText",
        "SerenaMotion", "SerenaLayout", "SerenaCore",
      ]),
    tests(
      "SerenaCodeTests",
      [
        "SerenaCode", "SerenaUI", "SerenaRuntime", "SerenaGPU", "SerenaRender", "SerenaText",
        "SerenaLayout", "SerenaCore",
      ]),
    tests(
      "SerenaMarkdownTests",
      [
        "SerenaA11y", "SerenaHostSPI", "SerenaMarkdown", "SerenaMermaid", "SerenaCode",
        "SerenaUI", "SerenaRuntime", "SerenaGPU", "SerenaRender", "SerenaText", "SerenaLayout",
        "SerenaCore",
      ]
    ),
    tests(
      "SerenaInspectorTests",
      [
        "SerenaLayout", "SerenaInspector", "SerenaUI", "SerenaHostSPI", "SerenaA11y",
        "SerenaRuntime", "SerenaGPU", "SerenaRender", "SerenaCore", logging, nioCore, nioPosix,
        lifecycle,
      ]
    ),
    tests(
      "SerenaTestingTests",
      [
        "SerenaLayout", "SerenaMotion", "SerenaTesting", "SerenaAppTooling", "SerenaDesktop",
        "SerenaInspector", "SerenaUI", "SerenaHost", "SerenaHostSPI", "SerenaA11y",
        "SerenaRuntime", "SerenaGPU", "SerenaRender", "SerenaCore", "SerenaEdit", "SerenaText",
        "SerenaRef",
      ]
    ),
    tests(
      "SerenaCLIKitTests",
      [
        "SerenaFileWatching", "SerenaLayout", "SerenaCLIKit", "SerenaAppTooling",
        "SerenaTesting", "SerenaDesktop", "SerenaInspector", "SerenaUI", "SerenaHostSPI",
        "SerenaA11y", "SerenaRuntime", "SerenaGPU", "SerenaRender", "SerenaCore",
        argumentParser, logging, nioCore, lifecycle, subprocess, systemPackage,
      ]
    ),
    tests(
      "SerenaMetalTests", ["SerenaMetal", "SerenaGPU", "SerenaRef", "SerenaRender", "SerenaCore"]),

    // MARK: - Architecture and endurance probes
    .target(
      name: "SerenaEndurance",
      dependencies: [
        "SerenaCore", "SerenaHostSPI", "SerenaInspector", "SerenaRender", "SerenaRuntime",
        "SerenaTesting", "SerenaUI", nioCore,
      ],
      path: "Tests/SerenaEndurance",
      swiftSettings: coreSwiftSettings
    ),
    tests(
      "SerenaSpikeTests",
      [
        "CAccessKit", "SerenaEdit", "SerenaCore", "SerenaPerf", "SerenaUI", "SerenaDesktop",
        "SerenaWebView", "SerenaLayout", "SerenaCharts",
        "SerenaA11y", "SerenaMotion", "SerenaRender", "SerenaGPU", "SerenaRuntime",
        "SerenaEndurance", "SerenaText", "SerenaImage", "SerenaHost", "SerenaHostSPI",
        "SerenaTesting", "SerenaRef", "CSDL3", macOS("SerenaMetal"), macOS("SerenaMacWebView"),
        macOS("SerenaMacWindow"), macOS("SerenaMacShell"), macOS("SerenaMetalInterop"),
        nioCore, nioPosix,
      ]
    ),
  ]
    + (stageHarfBuzz
      ? [.binaryTarget(name: "CHarfBuzzBin", path: ".serena-native/CHarfBuzzBin.artifactbundle")]
      : []),
  swiftLanguageModes: [.v6]
)

@MainActor
func addProbe(_ key: String, _ name: String, _ path: String, _ deps: [Target.Dependency]) {
  guard Context.environment[key] == "1" else { return }
  package.targets.append(
    .executableTarget(
      name: name, dependencies: deps, path: "Tools/\(path)", swiftSettings: coreSwiftSettings))
}

addProbe("SERENA_ENDURANCE_PROBE", "serena-endurance", "Endurance", ["SerenaEndurance"])
if Context.environment["SERENA_LIFECYCLE_PROBE"] == "1" {
  package.targets.append(
    .target(
      name: "CSerenaWindowsProbe", dependencies: ["CSerenaWindowsMainLoop"],
      path: "Tools/WindowsMainLoopSpike", publicHeadersPath: "include"))
}
addProbe(
  "SERENA_LIFECYCLE_PROBE", "serena-lifecycle", "MainThreadLifecycleSpike",
  [
    "SerenaDesktop", "SerenaHost", "SerenaCore", "SerenaHostSPI", "SerenaUI",
    "SerenaRuntime", "SerenaAppTooling", macOS("SerenaMacWindow"),
    .target(name: "CSerenaWindowsProbe", condition: .when(platforms: [.windows])),
  ])
