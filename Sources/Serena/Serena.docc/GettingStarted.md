# Getting started

Create, run, iterate on, test, and package a standalone Serena application with Swift 6.4+ and Swift Package Manager.

## Prerequisites

- **Swift 6.4 or later**: Confirm `swift --version` reports `6.4.x` (managed via `swiftly` or an official Swift toolchain).
- **macOS 27.0+**: Uses native Apple Metal (`SerenaMetal`) plus statically linked `SDL3` and `accesskit-c`. No Homebrew packages or fetch scripts are required.
- **Linux (`x86_64` or `aarch64`)**: Uses statically linked `wgpu-native` (Vulkan), `SDL3`, and `accesskit-c`. Desktop sessions load `libvulkan.so.1` and Wayland or X11 client libraries at runtime. Headless CI containers need only `libvulkan1` and `mesa-vulkan-drivers` (Lavapipe).
- **Windows (`x86_64`, plus `arm64` packaging)**: Uses statically linked `wgpu-native` (D3D12/Vulkan), `SDL3`, and `accesskit-c` on `x86_64`, linked against standard Windows SDK libraries.

## CLI invocation options

Serena exposes the developer CLI in three equivalent ways:

- **Preinstalled `serena` binary on `PATH`** (from a release archive or local install): `serena <subcommand>`.
- **Inside a Serena repository checkout**: `swift run serena-cli <subcommand>` (`Package.swift` defines the `serena-cli` executable product).
- **Inside any downstream package depending on Serena**: `swift package --allow-writing-to-package-directory serena <subcommand>` via the `SerenaPlugin` SwiftPM command plugin.

Check the installed CLI version with `serena version` (or `swift run serena-cli version`).

## Scaffold an agent-ready project

Generate a complete starter package with `serena init` (`ProjectScaffolder`). Five templates are built in:

| Template | Layout and starter components |
| --- | --- |
| `counter` (default) | Centered reactive counter with ``ProgressView``, ``Button``, and semantic `.id(...)` hooks |
| `workspace` | Multi-pane agent workspace with sidebar, code/markdown preview, and inspector controls |
| `settings` | Native macOS/desktop settings window with sidebar categories and ``Form`` controls |
| `three-pane` | Three-column ``NavigationSplitView`` mail/client layout with virtualized list and detail pane |
| `spotlight-hud` | Floating translucent ``OverlayPanel`` command palette with ``MenuBarExtra`` daemon mode and ``GlobalShortcutCenter`` |

```bash
# Scaffold with a preinstalled serena binary
serena init HelloSerena --template workspace

# Or from inside a Serena checkout
swift run serena-cli init HelloSerena --template three-pane

# Or via the SwiftPM command plugin inside an existing package depending on Serena
swift package --allow-writing-to-package-directory serena init --name HelloSerena --template settings

# Minimize the executable dependency graph (Serena only in app target; SerenaTesting kept in Tests/)
serena init HelloSlimApp --template counter --slim
```

Each scaffolded project includes:

- `Package.swift` pinned to `branch: "main"` (override with `--serena-path <dir>` for local development or `--serena-version <semver>` once public semver tags are cut at launch).
- `serena.json` declarative packaging manifest.
- `tokens.json` live theme token overrides for `serena dev`.
- `.mcp.json` zero-config Model Context Protocol configuration pointing at `serena mcp`.
- `AGENTS.md` project invariants and verification checklist for coding agents.
- `.swift-format` and `.swift-version` (`6.4`).
- `Tests/<Name>Tests/` with a ready-to-run `Swift Testing` suite using ``/SerenaTesting/HeadlessSession`` and ``PixelDiff``.

## Configure Package.swift manually

To build a shipping desktop executable with zero server or CLI dependencies, depend solely on the slim `Serena` product. While Serena is pre-launch, pin dependencies to `branch: "main"` (public semver tags will be cut at public launch):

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
    .package(url: "https://github.com/vercel-labs/serena.git", branch: "main")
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

The slim `Serena` umbrella product re-exports the core UI framework modules (`SerenaCore` through `SerenaDesktop`, including `SerenaUI`) and opens live GPU windows via ``App`` and ``Window`` with zero `swift-nio`, `swift-service-lifecycle`, `swift-syntax`, or `swift-argument-parser` dependencies. Opt into specialized domain products (`SerenaCode`, `SerenaMarkdown`, `SerenaMermaid`, `SerenaI18n`, `SerenaWebView`) or the isolated `Macros/` sub-package (`SerenaMacros` `@Entry`) only when needed. Slim ``App`` executables also support lightweight dev-mode window overrides through ``SlimAppDevOverrides`` (`SERENA_DEV_TITLE`/`--title`, `SERENA_DEV_THEME`/`--theme light|dark`, and `SERENA_DEV_SIZE`/`--size <WxH>`, with CLI flags taking precedence over environment variables). Add `.product(name: "SerenaAppTooling", package: "serena")` (and optionally `SerenaInspector`) when you want opt-in ``/SerenaAppTooling/ToolingApp`` CLI capture flags, multi-scene `--scene` / `--list-scenes` routing, hot tokens, or live JSON-RPC inspection.

## Write a declarative App entry point

Create `Sources/HelloSerena/HelloSerenaApp.swift` using lazy ``State``, an ``AppActor`` `@Observable` model, a declarative ``View``, and a `@main` ``App`` conforming type. ``App`` provides a synchronous OS Thread-0 `main()` entry point automatically:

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
        .id("counter-value")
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

When your target also depends on `SerenaAppTooling`, conform to ``/SerenaAppTooling/ToolingApp`` instead of ``App`` to gain built-in CLI flags (`--window`, `--headless`, `--snap`, `--tree`, `--script`, `--trace`, `--strip`, `--video`, `--hot-tokens`, `--inspector-sock`, `--inspector-tcp`, `--scene`, `--list-scenes`, and `--help`) with zero manual `main()` code:

```swift
import Observation
import Serena
import SerenaAppTooling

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

Any ``App`` or ``/SerenaAppTooling/ToolingApp`` scene graph can also be inspected and rendered in-process inside `Swift Testing` suites via ``/SerenaTesting/HeadlessSession`` and ``/SerenaAppTooling/SerenaAppRunner``.

## Run interactively or headless

Launch a live GPU-rendered desktop window from the package directory:

```bash
swift run
```

Every ``/SerenaAppTooling/ToolingApp`` executable also supports headless capture and deterministic verification out of the box. Capture a settled PNG snapshot and semantic accessibility tree without opening a window:

```bash
swift run HelloSerena --snap /tmp/hello.png --tree /tmp/hello.json --settle
```

Inspect all supported runtime flags with `swift run HelloSerena --help` or list declared scenes with `swift run HelloSerena --list-scenes`. See <doc:AgentInspectionAndMCP> for script replay, live JSON-RPC inspection, and MCP integration, and <doc:ComingFromSwiftUI> for a SwiftUI parity cheat sheet.

## Iterate with serena dev

Start Serena's development loop via the SwiftPM command plugin, `swift run serena-cli dev`, or `serena dev`:

```bash
# Inside a downstream package (workspace-local .serena/dev.sock works inside the sandbox)
swift package --allow-writing-to-package-directory serena dev --tokens tokens.json

# Or with the installed CLI
serena dev --tokens tokens.json
```

`serena dev` watches `Sources/` (customizable with repeatable `--watch <path>`), applies live theme token patches via ``/SerenaAppTooling/TokenPatchLoader`` (`--tokens`), rebuilds and restarts the child executable on `.swift` edits, binds a workspace-local Unix domain inspector socket (`.serena/dev.sock`, with optional loopback TCP via `--inspector-tcp`), and records session metadata in `.serena/dev-session.json` so `serena mcp` discovers and reconnects automatically. Pass `--once` for a single build-and-launch cycle, `--dry-run` to preview the plan, `--traits` / `--disable-default-traits` to forward SwiftPM trait flags, or `-- <app-arguments>...` to forward arguments to the executable.

## Package for distribution

Build a stripped, audited, platform-native release artifact directly through SwiftPM using `serena.json` and CLI overrides:

```bash
swift package --allow-writing-to-package-directory serena
```

Omitting a subcommand runs `package` by default, producing a `.app` bundle on macOS, a relocatable `.tar.gz` archive on Linux, or a `portable-win` directory on Windows. See <doc:PackagingAndDistribution> for all 12 package formats, `serena.json`, code signing, notarization, and SwiftPM trait configuration.
