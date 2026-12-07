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

The generated manifest configures Swift 6.4, adds the `Serena` and `SerenaTooling` dependencies, and creates a starter entry point wired to `SerenaAppRunner`. Pass `--template workspace` for a multi-pane workspace starter or `--output <dir>` to customize the destination directory.

## Configure Package.swift manually

To add Serena to an existing executable package, create a Swift 6.4 manifest in `Package.swift`:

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
        .product(name: "SerenaTooling", package: "serena"),
      ]
    )
  ]
)
```

SwiftPM applies `platforms` on Darwin targets only. Linux and Windows Swift 6.4 toolchains provide `Synchronization`, `Observation`, `Span`, and `UniqueArray` directly in the standard library, so the same manifest builds without modification on macOS, Linux, and Windows.

The slim `Serena` umbrella product re-exports the 13 core UI framework modules (`SerenaCore` through `SerenaKit`) and builds with zero `swift-syntax`, `swift-nio`, `swift-service-lifecycle`, or `swift-subprocess` dependencies. Depend on `SerenaTooling` (and optionally `SerenaInspector` or `SerenaMacros`) when your target uses `SerenaAppRunner`, live JSON-RPC inspection, or compile-time macros. Shipping applications that embed `SerenaAppHost` directly without the tooling runner can depend on `Serena` alone (or narrower products such as `SerenaUI` and `SerenaKit`).

## Write your first view with SerenaAppRunner

Create `Sources/HelloSerena/HelloSerena.swift` using an `@AppActor` `@Observable` model, a declarative `View`, and a synchronous `@main` entry point calling `SerenaAppRunner.launch(executableName:makeRoot:)`:

```swift
import Observation
import Serena
import SerenaTooling

@AppActor
@Observable
final class CounterModel {
  var count = 0
}

struct CounterView: View {
  @Environment(\.theme) var theme
  let model: CounterModel

  var body: some View {
    VStack(alignment: .center, justify: .center, spacing: theme.spacing.md) {
      Text("Count: \(model.count)")
        .font(theme.typography.headline)
        .foregroundColor(theme.palette.foreground)
      Button("Increment") {
        model.count += 1
      }
      .id("increment-button")
    }
    .frame(width: .percent(1.0), height: .percent(1.0))
    .padding(theme.spacing.lg)
    .fill(theme.palette.canvas)
  }
}

@main
struct HelloSerenaApp {
  static func main() throws {
    let result = try SerenaAppRunner.launch(executableName: "HelloSerena") {
      CounterView(model: CounterModel())
    }
    if !result.standardOutput.isEmpty {
      print(result.standardOutput)
    }
  }
}
```

For multi-scene applications, pass an array of `AppSceneEntry` descriptors to `SerenaAppRunner.launch(scenes:arguments:executableName:knobs:)` so users and verification agents can list scenes with `--list-scenes` and launch any named scene with `--scene <name>`.

## Run interactively or headless

Launch a live GPU-rendered desktop window from the package directory:

```bash
swift run
```

Every executable driven by `SerenaAppRunner` also supports headless capture and deterministic verification out of the box. Capture a settled PNG snapshot and semantic accessibility tree without opening a window:

```bash
swift run HelloSerena --snap /tmp/hello.png --tree /tmp/hello.json --settle
```

Inspect all supported runtime flags with `swift run HelloSerena --help`. See <doc:AgentInspectionAndMCP> for script replay, live JSON-RPC inspection, and MCP integration.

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
