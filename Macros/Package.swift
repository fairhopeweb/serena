// swift-tools-version: 6.4

import CompilerPluginSupport
import PackageDescription

/// Shared Swift 6.4.4+ compiler settings matching the root Serena package.
let macroSwiftSettings: [SwiftSetting] = [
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
  name: "SerenaMacros",
  platforms: [
    .macOS("27.0"),
    .iOS("27.0"),
  ],
  products: [
    .library(name: "SerenaMacros", targets: ["SerenaMacros"])
  ],
  dependencies: [
    .package(name: "Serena", path: ".."),
    .package(url: "https://github.com/swiftlang/swift-syntax.git", from: "604.0.0"),
  ],
  targets: [
    .macro(
      name: "SerenaMacrosPlugin",
      dependencies: [
        .product(name: "SwiftDiagnostics", package: "swift-syntax"),
        .product(name: "SwiftSyntax", package: "swift-syntax"),
        .product(name: "SwiftSyntaxBuilder", package: "swift-syntax"),
        .product(name: "SwiftSyntaxMacros", package: "swift-syntax"),
        .product(name: "SwiftCompilerPlugin", package: "swift-syntax"),
      ],
      swiftSettings: macroSwiftSettings
    ),
    .target(
      name: "SerenaMacros",
      dependencies: [
        "SerenaMacrosPlugin",
        .product(name: "SerenaUI", package: "Serena"),
      ],
      swiftSettings: macroSwiftSettings
    ),
    .testTarget(
      name: "SerenaMacrosTests",
      dependencies: [
        "SerenaMacros",
        "SerenaMacrosPlugin",
        .product(name: "SerenaUI", package: "Serena"),
        .product(name: "SerenaCore", package: "Serena"),
        .product(name: "SwiftDiagnostics", package: "swift-syntax"),
        .product(name: "SwiftParser", package: "swift-syntax"),
        .product(name: "SwiftSyntax", package: "swift-syntax"),
        .product(name: "SwiftSyntaxMacroExpansion", package: "swift-syntax"),
        .product(name: "SwiftSyntaxMacros", package: "swift-syntax"),
      ],
      swiftSettings: macroSwiftSettings
    ),
  ],
  swiftLanguageModes: [.v6]
)
