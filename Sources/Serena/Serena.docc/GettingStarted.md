# Getting started

Create a desktop app from a local Serena checkout, test it, and capture its first frame.

## Requirements and platform support

Use Swift Package Manager with Swift 6.4.4 or later. With Swiftly, run `swiftly install 6.4.4`
and check `swift --version` from the repository root. Xcode 27.3 includes Swift 6.4.4.

SwiftPM needs access to the package dependencies and native binary artifacts from
[Serena releases](https://github.com/vercel-labs/serena/releases). Serena is pre-1.0.
Build the CLI and app from the same checkout to keep their APIs in sync.

| Desktop target | Requirements and defaults | Verification |
| --- | --- | --- |
| macOS 27.0+ | macOS 27 SDK and Metal | Automatic builds and tests with Swift 6.4.4 on Xcode 27, including WebGPU parity tests |
| Linux x86_64 (glibc) | WebGPU via Vulkan (`libvulkan.so.1`), X11 or XWayland with bundled SDL3 | Automatic builds and tests with Mesa Lavapipe |
| Linux arm64 (`aarch64`) | SDL3 and WebGPU binaries, but no bundled AccessKit | The default desktop dependency set is incomplete |
| Windows x86_64 | Swift 6.4.4 x64 runtime, Visual Studio C++ tools, Windows SDK, WebGPU via D3D12 or Vulkan | Manual CLI, rendering, portable bundle, benchmark, and named-pipe handoff checks. CI compiles selected test targets, not the full suite |
| Windows arm64 | No bundled SDL3 or WebGPU | Packaging recognizes arm64, but CI doesn't build or run desktop apps for it |

Native Wayland requires a Wayland-enabled SDL3. Set `SERENA_SDL3_LIB` to the shared library's
absolute path. See <doc:TroubleshootingAndPerformance> for driver selection.

For headless Vulkan tests on Debian or Ubuntu without a physical GPU, install `libvulkan1`
and `mesa-vulkan-drivers`. See <doc:MetalAndGPUBackends> for renderer selection and
<doc:PackagingAndDistribution> for SwiftPM traits. Serena handles bidirectional text layout
with either the default Swift shaper or optional HarfBuzz. For multilingual apps, see
<doc:TypographyAndSymbols> and test your fonts and input methods on each target platform.

## Create and test a counter app

1. Start at the Serena checkout root in a POSIX shell or PowerShell. Make sure the sibling
   directory `../HelloSerena` doesn't exist. `--serena-path "$PWD"` tells SwiftPM to use
   the current checkout as a local dependency.

   ```sh
   swift run serena-cli init HelloSerena --template counter --serena-path "$PWD" --output ../HelloSerena
   cd ../HelloSerena
   ```

2. Run the generated test. It presses **Increment**, checks that the pixels change, and
   looks for `Count: 1` in the semantic tree.

   ```sh
   swift test
   ```

3. Capture a fresh instance of the app without opening a window.

   ```sh
   swift run HelloSerena --headless --settle --snap counter.png --tree counter.json
   ```

   Open `counter.png` and look for `Count: 0`. The semantic tree in `counter.json` includes
   the ID `increment-button`. For a live window, run `swift run HelloSerena --window`.
   Edit `Sources/HelloSerena/HelloSerenaApp.swift` to change the view.

## Choose a CLI and template

From the Serena checkout root, point the CLI at the app you created:

| Task | Command |
| --- | --- |
| Check prerequisites | `swift run serena-cli doctor --package-path ../HelloSerena` |
| Start live development | `swift run serena-cli dev --package-path ../HelloSerena` |
| Connect an MCP client to that session | `swift run serena-cli mcp --workspace ../HelloSerena` |
| Preview the package plan | `swift run serena-cli package --package-path ../HelloSerena --dry-run` |

From the app directory, use the SwiftPM plugin for development and packaging as shown below.
Examples that use `serena <subcommand>` assume an executable named `serena` on `PATH`.

### Diagnose setup issues

Run `serena doctor` in the app directory to check the Swift toolchain, local package paths,
`serena.json`, desktop driver and renderer settings, and packaging tools. It evaluates
`Package.swift` with `swift package dump-package` without resolving remote dependencies or
building the app. Pass `--manifest` to select another manifest or `--format` to check a
specific package format instead of the host default.

For CI, `serena doctor --json` writes a report to standard output even when a check fails.
Inspect `checks` for each status, message, and suggested `remedy` when available. Errors set
`ok` to `false` and cause exit status `1`. Warnings alone don't fail the command. A passing
report doesn't test the display or GPU. Launch the counter with `--window` and check the
active renderer in the running app.

### Choose a starter

Pass one of these names to `serena init --template`:

| Template | Layout and starter components |
| --- | --- |
| `counter` (default) | Centered reactive counter with ``ProgressView``, ``Button``, and semantic `.id(...)` hooks |
| `workspace` | Multi-pane agent workspace with sidebar, code/markdown preview, and inspector controls |
| `settings` | Native macOS/desktop settings window with sidebar categories and ``Form`` controls |
| `three-pane` | Three-column ``NavigationSplitView`` mail/client layout with virtualized list and detail pane |
| `spotlight-hud` | Floating translucent ``OverlayPanel`` command palette with ``MenuBarExtra`` daemon mode and `GlobalShortcutCenter` |

The default executable uses ``/SerenaAppTooling/ToolingApp``. Pass `--slim` to generate
an ``App`` that depends only on `Serena`. The test target still supports headless tests,
but the slim executable doesn't accept `--snap` or `--tree`.

Each generated project includes:

- `Package.swift` with a local dependency when you pass `--serena-path`. Otherwise the CLI tracks `branch: "main"` unless you specify a version floor with `--serena-version`.
- `serena.json` declarative packaging manifest.
- `tokens.json` live theme token overrides for `serena dev`.
- `.mcp.json` for Model Context Protocol clients. It expects `serena` on `PATH`.
- `AGENTS.md` project invariants and verification checklist for coding agents.
- `.swift-format` and `.swift-version` (`6.4.4`).
- `Tests/<Name>Tests/` with a ready-to-run `Swift Testing` suite using ``/SerenaTesting/HeadlessSession`` and `SerenaRender.PixelDiff`.

## Configure Package.swift manually

If you used the CLI, keep the generated manifest and entry point. To create a package by
hand, use the following `Package.swift` and `App` example. This manifest tracks the
`main` branch and links the desktop framework without the inspector server or CLI.

```swift
// swift-tools-version: 6.4
import PackageDescription

let package = Package(
  name: "HelloSerena",
  platforms: [
    .macOS("27.0"),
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

The `.macOS("27.0")` entry sets the macOS deployment target. On Linux and Windows, check
that the bundled libraries cover your architecture before using the default traits.

`import Serena` re-exports only `SerenaCore`, `SerenaUI`, and `SerenaDesktop`. The `App`
entry point supports `--title`, `--theme light|dark`, and `--size <WxH>` window overrides.
These flags take precedence over `SERENA_DEV_TITLE`, `SERENA_DEV_THEME`, and `SERENA_DEV_SIZE`.
For capture and inspection, add `.product(name: "SerenaAppTooling", package: "serena")` to
the executable target. See <doc:TestingAndVerification> for test target dependencies.

## Write a declarative App entry point

Create `Sources/HelloSerena/HelloSerenaApp.swift` using lazy ``State``, an `AppActor` `@Observable` model, a declarative ``View``, and a `@main` ``App`` conforming type. ``App`` provides a synchronous OS Thread-0 `main()` entry point automatically:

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
    VStack(spacing: theme.spacing.md, contentAlignment: .center) {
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

When your target also depends on `SerenaAppTooling`, conform to ``/SerenaAppTooling/ToolingApp``
instead of ``App`` to capture screenshots, run scripts, and inspect live windows. Use
`NamedScene` to expose a specific view for `--scene` and `--list-scenes`. To reproduce a
failure with `--capture-fixture` and `--replay-fixture`, see <doc:TestingAndVerification>.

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

For a live window, use the `@main` entry point above or call `SerenaAppRunner.launch` from a
synchronous `main()` on the main thread. SDL uses that thread to create windows, pump events,
and close them. Don't call `launch` from a Swift task.

`ToolingApp.makeApp(options:context:)` constructs the live app synchronously on `@AppActor`.
The main thread waits for scene construction. Start asynchronous work in a view's `.task`
so it can use the active window. For data you need before a headless capture, implement
`makeHeadlessApp(options:context:) async throws -> Self`. Its default implementation calls
`makeApp`. Help skips construction, and `--list-scenes` uses the synchronous factory.

For in-process inspection and rendering in Swift Testing, use ``/SerenaTesting/HeadlessSession`` or the async `run` methods on ``/SerenaAppTooling/SerenaAppRunner``. These methods run headlessly even when a display is available. They handle informational commands such as `--help` and `--list-scenes` first, then reject `--window` for execution.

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

From the app directory, start Serena's development loop with one of these commands:

```bash
# Inside a downstream package (workspace-local .serena/dev.sock works inside the sandbox)
swift package --allow-writing-to-package-directory serena dev --tokens tokens.json

# Or with the installed CLI
serena dev --tokens tokens.json
```

For a `ToolingApp`, `serena dev` watches `Sources/` (customizable with repeatable `--watch <path>`), applies live theme token patches via ``/SerenaAppTooling/TokenPatchLoader`` (`--tokens`), rebuilds and restarts the child executable on `.swift` edits, configures a workspace-local Unix domain inspector socket (`.serena/dev.sock`, with optional loopback TCP via `--inspector-tcp`), and records session metadata in `.serena/dev-session.json` so `serena mcp` discovers and reconnects automatically. Pass `--once` for a single build-and-launch cycle, `--dry-run` to preview the plan, `--traits` / `--disable-default-traits` to forward SwiftPM trait flags, or `-- <app-arguments>...` to forward arguments to the executable.

## Package for distribution

Build a stripped, audited, platform-native release artifact directly through SwiftPM using `serena.json` and CLI overrides:

```bash
swift package --allow-writing-to-package-directory serena
```

Omitting a subcommand runs `package` by default, producing a `.app` bundle on macOS, a relocatable `.tar.gz` archive on Linux, or a `portable-win` directory on Windows. See <doc:PackagingAndDistribution> for all 12 package formats, `serena.json`, code signing, notarization, and SwiftPM trait configuration.
