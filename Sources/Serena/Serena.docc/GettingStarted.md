# Getting started

Create, run, live-reload, and package a standalone Serena application with Swift 6.4 and Swift Package Manager.

## Prerequisites

- **Swift 6.4 or later**: Confirm `swift --version` reports `6.4.x` (managed via `swiftly` or an official Swift toolchain).
- **macOS 27.0+**: Uses Apple Metal (`SerenaMetal`) plus statically linked `SDL3` and `accesskit-c`. No Homebrew packages or fetch scripts are needed.
- **Linux (`x86_64` or `aarch64`)**: Uses statically linked `wgpu-native` (Vulkan), `SDL3`, and `accesskit-c`. Desktop sessions open `libvulkan.so.1` and Wayland or X11 libraries at runtime. Headless CI containers need only `libvulkan1` and `mesa-vulkan-drivers` (Lavapipe).
- **Windows (`x86_64`)**: Uses statically linked `wgpu-native` (D3D12/Vulkan), `SDL3`, and `accesskit-c` linked against standard Windows SDK libraries.

## Scaffold a project with the Serena plugin

Any package that depends on Serena, or any machine with the `serena` CLI on `PATH`, can generate a starter executable package with `init` (`ProjectScaffolder`):

```bash
# Via the SwiftPM command plugin
swift package --allow-writing-to-package-directory serena init --name HelloSerena

# Or via the standalone serena CLI (templates: counter | workspace)
serena init --name HelloSerena --template counter
```

The generated manifest configures Swift 6.4, adds the `Serena` and `SerenaTooling` dependencies, and creates `Sources/HelloSerena/HelloSerenaApp.swift` with a declarative `@main` `ToolingApp` entry point and `tokens.json`. Pass `--template workspace` for a multi-pane workspace starter or `--output <dir>` to customize the destination directory.

## Configure Package.swift manually

To create a shipping desktop application with zero server or CLI dependencies, depend on the slim `Serena` product alone in `Package.swift`:

```swift
// swift-tools-version: 6.4
import PackageDescription

let package = Package(
  name: "HelloSerena",
  platforms: [
    .macOS("27.0"),
    .iOS("27.0"),
  ],
  dependencies: [
    .package(url: "https://github.com/vercel-labs/serena.git", from: "0.2.0")
  ],
  targets: [
    .executableTarget(
      name: "HelloSerena",
      dependencies: [
        .product(name: "Serena", package: "serena"),
      ]
    )
  ]
)
```

SwiftPM applies `platforms` on Darwin targets only. Linux and Windows Swift 6.4 toolchains provide `Synchronization`, `Observation`, `Span`, and `UniqueArray` directly in the standard library, so the same manifest builds without modification on macOS, Linux, and Windows.

The slim `Serena` umbrella product re-exports the 13 core UI framework modules (`SerenaCore` through `SerenaKit`) and opens live GPU windows via `App` and `Window` with zero `swift-nio`, `swift-service-lifecycle`, `swift-subprocess`, or `swift-argument-parser` dependencies. Add `.product(name: "SerenaTooling", package: "serena")` (and optionally `SerenaInspector`) when you want opt-in `ToolingApp` CLI capture flags, multi-scene `--scene` / `--list-scenes` routing, hot tokens, or live JSON-RPC inspection.

## Write a declarative App entry point

Create `Sources/HelloSerena/HelloSerenaApp.swift` using lazy `@State`, an `@AppActor` `@Observable` model, a declarative `View`, and a `@main` `App` conforming type. `App` provides a synchronous OS Thread-0 `main()` entry point automatically:

```swift
import Observation
import Serena

@AppActor
@Observable
final class CounterModel {
  var count = 0
}

struct CounterView: View {
  @Environment(\.theme) var theme
  @State private var model = CounterModel()

  var body: some View {
    VStack(alignment: .center, spacing: theme.spacing.md, justify: .center) {
      Text("Count: \(model.count)")
        .font(theme.typography.headline)
        .foregroundStyle(.primary)
      ProgressView(value: min(Double(max(model.count, 0)), 10.0), total: 10.0)
        .frame(width: 220)
      Button("Increment") {
        model.count += 1
      }
      .buttonStyle(.borderedProminent)
      .id("increment-button")
    }
    .padding(theme.spacing.lg)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(.regularMaterial)
  }
}

@main
struct HelloSerenaApp: App {
  var body: some Scene {
    Window("Hello Serena", width: 800, height: 600) {
      CounterView()
    }
  }
}
```

## Opt into ToolingApp for CLI capture, NamedScene, and inspection

When your target also depends on `SerenaTooling`, conform to `ToolingApp` instead of `App` to gain built-in CLI flags (`--window`, `--headless`, `--snap`, `--tree`, `--script`, `--trace`, `--hot-tokens`, `--inspector-sock`, `--scene`, `--list-scenes`, and `--help`) with zero manual `main()` code:

```swift
import Observation
import Serena
import SerenaTooling

@main
struct HelloSerenaApp: ToolingApp {
  static let executableName = "HelloSerena"

  var body: some Scene {
    Window("Hello Serena", width: 800, height: 600) {
      CounterView()
    }
    NamedScene("dark-preview", description: "Dark theme preview") {
      CounterView()
    }
    .preferredColorScheme(.dark)
  }
}
```

Any `App` or `ToolingApp` scene graph can also be inspected and rendered in-process inside `Swift Testing` suites via `AppSceneCatalog.descriptors(for:)` and `SerenaAppRunner.run(HelloSerenaApp.self, arguments: [...])`.

## Run interactively or headless

Launch a live GPU-rendered desktop window from the package directory:

```bash
swift run
```

Every `ToolingApp` executable also supports headless capture and deterministic verification out of the box. Capture a settled PNG snapshot and semantic accessibility tree without opening a window:

```bash
swift run HelloSerena --snap /tmp/hello.png --tree /tmp/hello.json --settle
```

Inspect all supported runtime flags with `swift run HelloSerena --help` or list declared scenes with `swift run HelloSerena --list-scenes`. See <doc:AgentInspectionAndMCP> for script replay, live JSON-RPC inspection, and MCP integration.

## Iterate with live reload

Start Serena's development loop via the SwiftPM command plugin or the `serena` CLI (`DevRunner`):

```bash
swift package --allow-writing-to-package-directory serena dev \
  --tokens tokens.json \
  --inspector-sock /tmp/serena.sock
```

`serena dev` watches `Sources` (customizable with repeatable `--watch <path>` and `--poll-ms <ms>`), applies live theme token patches via `TokenPatchLoader` (`--tokens`), rebuilds and relaunches across source edits, and binds a Unix domain inspector socket (default `/tmp/serena-dev-<pid>.sock`) exported through `SERENA_INSPECTOR_SOCK`. Pass `--once` for a single build-and-launch cycle, `--dry-run` to preview the plan, or `-- <app-arguments>...` to forward arguments to the executable.

## Package for distribution

Build a stripped, audited, platform-native release artifact directly through SwiftPM:

```bash
swift package --allow-writing-to-package-directory serena
```

Omitting a subcommand runs `package` by default, producing a `.app` bundle on macOS, a relocatable `.tar.gz` archive on Linux, or a `portable-win` directory on Windows. See <doc:PackagingAndDistribution> for code signing, notarization, AppImage bundling, and SwiftPM trait configuration.
