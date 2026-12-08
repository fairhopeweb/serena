# 11 — Declarative `@main` `App` & `Scene` Entry-Point Plan (Phase 21)

This specification defines Serena's declarative `@main` application entry-point architecture (`App`, `Scene`, `SceneBuilder`, `Window`, `WindowGroup`, `NamedScene`, and opt-in `ToolingApp`), aligning every Serena executable and scaffolded project on modern Swift 6.4+ `@main` declarations while preserving OS Thread-0 windowing affinity and keeping the core `Serena` umbrella free of server/CLI dependencies.

**Baseline:** Builds on completed Phases 16–20 (`SerenaLogging`, `SerenaConfiguration`, unified `ServiceGroup`, synchronous `ArgumentParser` `SerenaLaunchOptions`, decoupled three-lane Thread-0 / `@AppActor` / `@RenderActor` loop with `AsyncStream<[HostEvent]>` and `Mutex<ShellControlSnapshot>`, pure-Swift `SerenaMetal`, and slim `Serena` umbrella).

---

## 1. Current Entry-Point Audit & Design Goals

### 1.1 Codebase Baseline

| Surface | Current entry-point pattern | Location |
| --- | --- | --- |
| Sample apps (`showcase`, `agent-workspace`, `studio`, `bench`) | Manual `@main struct ...App { static func main() ... }` or `ParsableCommand` | `Examples/*/*App.swift` |
| Tooling executables & plugins | Manual `@main struct ...` | `Sources/SerenaCLI/SerenaCLI.swift`, `Plugins/SerenaPlugin/SerenaPlugin.swift` |
| User guides | Manual `@main struct HelloSerenaApp { static func main() throws }` in `HelloSerena.swift` | `Sources/Serena/Serena.docc/GettingStarted.md`, `docs/building-and-packaging.md` |
| `serena init` scaffolder | Top-level executable statements in `Sources/<Name>/main.swift` | `Sources/SerenaTooling/ProjectScaffolder.swift:303`, `ProjectScaffolder+Templates.swift` |

Three concrete gaps remain:

1. **Scaffolder drift:** `serena init` still emits `Sources/<Name>/main.swift`. Because Swift forbids combining `main.swift` with `@main` in the same module (`'@main' attribute cannot be used in a module that contains top-level code`), scaffolded projects cannot adopt `@main` without deleting or renaming `main.swift` and inherit Swift 6 top-level global-variable isolation quirks.
2. **Launch boilerplate:** Every `@main` app manually writes `static func main() throws`, forwards `CommandLine.arguments`, maps scene arrays (`[AppSceneEntry]`), wires `InspectorKnobStore`, prints `result.standardOutput`, and formats runner errors.
3. **Slim-umbrella windowing gap:** `LiveWindowSession` resides in `SerenaTooling`, so even a shipping desktop app that does not want CLI capture flags or the JSON-RPC inspector must depend on `SerenaTooling` (`SwiftNIO`, `ServiceLifecycle`, `Subprocess`, `ArgumentParser`, `Configuration`) just to open a native window.

### 1.2 Design Goals

- Standardize every Serena executable, guide, and `serena init` template on `@main` (zero `main.swift` templates).
- Provide a SwiftUI-familiar declarative `App` + `Scene` protocol where `@main struct MyApp: App` (or `@AppActor @main final class MyApp: App`) synthesizes `static func main()` with zero launch boilerplate.
- Let shipping apps open live GPU windows with `import Serena` alone, keeping `SerenaTooling` strictly opt-in for CLI flags, headless capture, hot tokens, and live JSON-RPC inspection.
- Make every application's scene graph directly instantiable in-process by `HeadlessSession` and `Swift Testing` suites without spawning subprocesses.

---

## 2. Runtime & Swift 6.4 Compiler Invariants

### 2.1 Mandatory Synchronous OS Thread-0 `main()`

Desktop Serena applications **must** enter through a synchronous `static func main()` (or `static func main() throws`), never `static func main() async`:

- A Swift `static func main() async` entry point executes inside `swift_task_asyncMainDrainQueue()`, which spins a `CFRunLoop` / `dispatch_main` loop on OS Thread 0. On macOS, SDL3/Cocoa window activation invokes `CFRunLoopStop`, causing `swift_task_asyncMainDrainQueue()` to terminate the process prematurely.
- Keeping `extension App { public nonisolated static func main() throws }` synchronous guarantees SDL3 owns OS Thread 0 directly while `@AppActor`, `@RenderActor`, and `ServiceGroup` run concurrently off Thread 0.
- **CLI parser guardrail (`ArgumentParser`):** Headless CLIs (`serena-cli`, `serena-bench`) use `AsyncParsableCommand`. Windowed GUI applications (`SerenaAppRunner`, `SerenaStudio`, `ToolingApp`) must stay on synchronous `ParsableCommand` or synchronous `SerenaLaunchOptions.parseOrExit()` inside a synchronous `static func main()` so no GUI process ever enters `swift_task_asyncMainDrainQueue()`.

### 2.2 Verified Swift 6.4.3 Protocol Isolation Proof

`protocol App` mirrors `Sources/SerenaUI/View.swift`: the protocol inherits `SendableMetatype` (nonisolated), while only `init()` and `body` carry `@AppActor` isolation, and `main()` is `public nonisolated static`:

```swift
public protocol App: SendableMetatype {
  associatedtype Body: Scene

  @AppActor
  init()

  @SceneBuilder
  @AppActor
  var body: Body { get }
}

extension App {
  public nonisolated static func main() throws {
    let makeApp: @AppActor () -> Self = { Self() }
    try DesktopAppLauncher.launch(makeApp: makeApp)
  }
}
```

Verified directly against Swift 6.4.3 with full executable compilation and linking under Serena's complete strict flag set (`-swift-version 6 -strict-memory-safety -warnings-as-errors -enable-upcoming-feature ExistentialAny -enable-upcoming-feature InternalImportsByDefault -enable-upcoming-feature MemberImportVisibility -enable-upcoming-feature InferIsolatedConformances -enable-upcoming-feature NonisolatedNonsendingByDefault -enable-upcoming-feature ImmutableWeakCaptures -parse-as-library`):

1. `@main struct DemoApp: App` with stored `@AppActor` properties (`let model = CounterModel()`) synthesizes `@AppActor init()`, satisfies `nonisolated static func main()` from the protocol extension, and links cleanly with zero warnings.
2. `@AppActor @main final class ClassDemoApp: App` with explicit `init() {}` compiles and links cleanly under `InferIsolatedConformances` without isolation conflicts on `main()`.
3. `Self()` is never evaluated on OS Thread 0; `nonisolated static func main()` passes `{ Self() }` as an `@AppActor () -> Self` closure so all `@AppActor @Observable` models initialize strictly on `@AppActor`.

---

## 3. Core Declarative `App` & `Scene` API (`SerenaUI`)

All core entry-point protocols live in `SerenaUI` (re-exported by the slim `Serena` umbrella) with zero `SwiftNIO`, `ServiceLifecycle`, `Subprocess`, or `ArgumentParser` dependencies.

### 3.1 `Scene`, `PrimitiveScene`, & `SceneBuilder`

Mirroring `View` / `PrimitiveView` / `ViewBuilder` (`Sources/SerenaUI/View.swift`, `ViewBuilder.swift`):

```swift
public protocol Scene: SendableMetatype {
  associatedtype Body: Scene

  @SceneBuilder
  @AppActor
  var body: Body { get }
}

extension Never: Scene {
  public typealias Body = Never

  @AppActor
  public var body: Never {
    fatalError("Primitive SerenaUI scenes do not evaluate `body`.")
  }
}

public protocol PrimitiveScene: Scene where Body == Never {}

extension PrimitiveScene {
  @AppActor
  public var body: Never {
    fatalError("Primitive SerenaUI scenes do not evaluate `body`.")
  }
}

@resultBuilder
public enum SceneBuilder {
  public static func buildBlock() -> EmptyScene
  public static func buildBlock<Content: Scene>(_ content: Content) -> Content
  public static func buildBlock<First: Scene, Second: Scene, each Rest: Scene>(
    _ first: First,
    _ second: Second,
    _ rest: repeat each Rest
  ) -> TupleScene<First, Second, repeat each Rest>
  public static func buildOptional<Content: Scene>(_ component: Content?) -> OptionalScene<Content>
  public static func buildEither<First: Scene, Second: Scene>(
    first component: First
  ) -> ConditionalScene<First, Second>
  public static func buildEither<First: Scene, Second: Scene>(
    second component: Second
  ) -> ConditionalScene<First, Second>
}
```

Internal lowering uses a package-visible `SceneLowerable` protocol (`@AppActor func collectScenes(into catalog: inout SceneCatalog, environment: EnvironmentValues)`) with static dispatch and zero runtime reflection, extracting concrete `WindowDescriptor` and `NamedSceneDescriptor` entries from `app.body`. A lightweight `AnyView: PrimitiveView` in `SerenaUI` erases heterogeneous scene root types while preserving static type identity (`ObjectIdentifier`) in `StructuralPath`, allowing mixed `Window` and `NamedScene` declarations without manual wrapper enums.

### 3.2 Built-In Scenes & Scene Modifiers

| Primitive | Purpose | Key parameters / modifiers |
| --- | --- | --- |
| `Window<Content: View>` | Primary single-instance desktop window opened on launch | `title: String`, `id: String = "main"`, `width: Int = 1280`, `height: Int = 800`, `@ViewBuilder content: @escaping @AppActor () -> Content` |
| `WindowGroup<Content: View>` | Reusable window template supporting multiple live windows via `SDL3EventRouter` | `title: String`, `id: String = "main"`, `@ViewBuilder content: @escaping @AppActor () -> Content` |
| `NamedScene<Content: View>` | Named verification/preview scene selectable via `--scene <name>` and exported by `--list-scenes` | `name: String`, `description: String = ""`, `#fileID`/`#line`/`#column` provenance, `@ViewBuilder content: @escaping @AppActor () -> Content` |

Scene modifiers attach cleanly to any `Scene` via lightweight value wrappers:

- `.defaultSize(width:height:)` — overrides initial logical window dimensions.
- `.preferredTheme(_ theme: Theme)` / `.preferredColorScheme(_ scheme: ColorScheme)` — sets initial window/scene theme.
- `.presentMode(_ mode: SurfacePresentMode)` — configures swapchain presentation (`.fifo`, `.mailbox`, `.immediate`).
- `.environment(_ keyPath:, _ value:)` — injects scoped `EnvironmentValues` into every window/scene root in the subtree.

### 3.3 Usage Examples

**Minimal shipping app (`import Serena` only — zero tooling dependencies):**

```swift
import Observation
import Serena

@AppActor
@Observable
final class CounterModel {
  var count = 0
}

@main
struct HelloSerenaApp: App {
  let model = CounterModel()

  var body: some Scene {
    Window("Hello Serena", width: 800, height: 600) {
      CounterView(model: model)
    }
  }
}
```

**Class-based app (`@AppActor final class`):**

```swift
@AppActor
@main
final class WorkspaceApp: App {
  let model = WorkspaceModel()

  init() {}

  var body: some Scene {
    Window("Workspace", width: 1280, height: 800) {
      WorkspaceView(model: self.model)
    }
  }
}
```

---

## 4. Module Layering: Slim `Serena` vs. Opt-In `SerenaTooling`

### 4.1 Slim Core Runtime (`SerenaRuntime` + `SerenaUI` + `SerenaHost`)

Place the minimal Thread-0 desktop window driver (decoupled `AsyncStream<[HostEvent]>` + `Mutex<ShellControlSnapshot>` loop with zero-CPU idle wake via `WindowWakeHandle`, `SerenaAppHost`, `SDL3WindowHost`, and `AccessKitLiveDriver`) in `SerenaUI` as `DesktopAppLauncher` / `DesktopWindowLoop`, sharing `package enum MainThreadAwaiter` from `SerenaRuntime`:

- Zero dependency on `SwiftNIO`, `ServiceLifecycle`, `Subprocess`, `ArgumentParser`, `Configuration`, or `SerenaInspector`.
- `App.main()` delegates directly to `DesktopAppLauncher.launch(makeApp:)`, opening the declared `Window` / `WindowGroup` scenes on OS Thread 0.
- `DesktopWindowLoop` exposes lightweight lifecycle hooks (`onWindowReady`, `onShutdownRequested`, and external host attachment points) as `package` APIs so `SerenaTooling` layers on top cleanly.

### 4.2 Opt-In Tooling Runner (`SerenaTooling.ToolingApp`)

Applications that want built-in CLI flags (`--window`, `--headless`, `--snap`, `--tree`, `--script`, `--trace`, `--strip`, `--video`, `--scene`, `--list-scenes`, `--inspector-sock`, `--hot-tokens`, `--theme`, `--size`), `ServiceGroup` signal supervision, `SerenaLogging.bootstrapStandardError()`, and `InspectorKnobStore` hosting conform to `ToolingApp: App` (defined in `SerenaTooling`):

```swift
public struct ToolingLaunchContext: Sendable {
  public let args: CLIArgs
  public let isLiveWindowMode: Bool
}

public protocol ToolingApp: App {
  /// Optional extra CLI flags composed alongside `SerenaLaunchOptions` via `ArgumentParser`.
  associatedtype ExtraOptions: ParsableArguments = EmptyLaunchOptions

  /// Executable name shown in `--help` and summary output (defaults to `String(describing: Self.self)`).
  static var executableName: String { get }

  /// One-line description shown in `--help` output.
  static var abstract: String { get }

  /// Optional live knob store exposed to `InspectorServer`.
  @AppActor
  var knobs: InspectorKnobStore { get }

  /// Optional synchronous `@AppActor` initializer receiving parsed `ExtraOptions`.
  @AppActor
  init(options: ExtraOptions)

  /// Optional asynchronous `@AppActor` factory for startup probes (such as `SerenaStudio`'s
  /// live Git and loopback checks) executed off OS Thread 0 before opening the window.
  @AppActor
  static func makeApp(
    options: ExtraOptions,
    context: ToolingLaunchContext
  ) async throws -> Self

  /// Optional custom completion summary printed when `result.standardOutput` is empty.
  @AppActor
  func formatSummary(for result: AppRunResult) -> String?
}

extension ToolingApp {
  public static var executableName: String { String(describing: Self.self) }
  public static var abstract: String { "" }

  @AppActor
  public var knobs: InspectorKnobStore { InspectorKnobStore() }

  @AppActor
  public init(options: ExtraOptions) {
    self.init()
  }

  @AppActor
  public static func makeApp(
    options: ExtraOptions,
    context: ToolingLaunchContext
  ) async throws -> Self {
    Self(options: options)
  }

  @AppActor
  public func formatSummary(for result: AppRunResult) -> String? {
    nil
  }

  /// Synchronous Thread-0 entrypoint: bootstraps stderr logging, parses `SerenaLaunchOptions`
  /// + `ExtraOptions` synchronously via `ArgumentParser`, and dispatches live window or headless.
  public nonisolated static func main() throws {
    try SerenaAppRunner.launch(Self.self)
  }
}
```

Multi-scene example (`SerenaShowcaseApp` with zero manual `main()` boilerplate):

```swift
import Serena
import SerenaInspector
import SerenaTooling

@main
struct SerenaShowcaseApp: ToolingApp {
  static let executableName = "serena-showcase"
  let knobs = ShowcaseKnobs.makeStore()

  var body: some Scene {
    Window("Serena Showcase", width: 1280, height: 800) {
      ShowcaseView(model: ShowcaseModel.preset(for: "default", knobStore: knobs))
    }
    NamedScene("lights-on", description: "Light theme showcase") {
      ShowcaseView(model: ShowcaseModel.preset(for: "lights-on", knobStore: knobs))
    }
    NamedScene("dark-mode", description: "Dark theme showcase") {
      ShowcaseView(model: ShowcaseModel.preset(for: "dark-mode", knobStore: knobs))
    }
    NamedScene("primitives", description: "Shapes, Canvas, and Variable List") {
      PrimitivesShowcaseView(model: PrimitivesSceneModel())
    }
  }
}
```

### 4.3 Direct In-Process Testing & Headless Capture

Because every `App` is a concrete Swift type rather than top-level `main.swift` code, `SerenaTooling` exposes direct typed entry points for tests and automation:

```swift
// Resolve scene catalog without launching a window or subprocess
let descriptors = await AppSceneCatalog.descriptors(for: SerenaShowcaseApp.self)

// Run deterministic headless capture directly against an `App` type
let result = try await SerenaAppRunner.run(
  SerenaShowcaseApp.self,
  arguments: ["--scene", "dark-mode", "--snap", "/tmp/dark.png", "--settle"]
)
```

---

## 5. Multi-Window & Lifecycle Semantics

`SDL3EventRouter` (`Sources/SerenaHost/SDL3EventRouter.swift`) already routes events per `windowID` and fans out `.quit`, `.systemThemeChanged`, and `.clipboardUpdate` globally. `DesktopWindowLoop` leverages this directly when an `App.body` declares multiple `Window` scenes:

1. **Single Thread-0 pump:** Thread 0 creates one `SDL3WindowHost` per open `WindowDescriptor` and pumps `SDL3EventRouter` once per wake, forwarding per-window `[HostEvent]` batches to each window's `AsyncStream` consumer on `@AppActor`.
2. **Per-window `@AppActor` host, shared `@RenderActor`:** Each open window owns its own `SerenaAppHost` and `AccessKitLiveDriver` while sharing the dedicated `@RenderActor` thread for swapchain presentation.
3. **Window close vs. app exit:** Closing an individual window detaches its swapchain surface on `@RenderActor` before closing its `SDL3WindowHost` on Thread 0. The application exits cleanly when either the last open window closes or an OS `.quit` / `SIGINT` / `SIGTERM` shutdown request arrives.
4. **Reverse teardown order:** Background services (`ServiceGroup` / `InspectorServer` / `HotTokenWatcherService`) cancel first, then every swapchain surface detaches synchronously on `@RenderActor`, and finally OS windows close on Thread 0.

---

## 6. Execution Plan (Phase 21) & Exit Gates

**Target modules:** `SerenaRuntime`, `SerenaUI`, `SerenaTooling`, `Serena`, `Examples/`, `Sources/Serena/Serena.docc/`, `docs/`, `Tests/`.

### 6.1 Order of Work

1. **Scaffolder & Docs Alignment (`SerenaTooling`, `Serena.docc`, `docs/`):**
   - Update `ProjectScaffolder` (`Sources/SerenaTooling/ProjectScaffolder.swift` and `ProjectScaffolder+Templates.swift`) to emit `Sources/<Name>/<Name>App.swift` with `@main` for both `counter` and `workspace` templates (eliminating `main.swift` generation).
   - Update `SerenaDevAndMCPTests` and `SerenaDevAndMCPRegressionTests` to verify `<Name>App.swift` and `@main` compilation.
2. **Core `App`, `Scene`, `AnyView`, & Slim `DesktopWindowLoop` (`SerenaRuntime`, `SerenaUI`):**
   - Relocate `package enum MainThreadAwaiter` into `SerenaRuntime` so both `SerenaUI` and `SerenaTooling` share the Thread-0 synchronous latch cleanly.
   - Implement `AnyView`, `App`, `Scene`, `PrimitiveScene`, `SceneBuilder` (`TupleScene`, `EmptyScene`, `OptionalScene`, `ConditionalScene`), `Window`, `WindowGroup`, `NamedScene`, scene modifiers, and `SceneCatalog` lowering in `Sources/SerenaUI/`.
   - Extract the decoupled Thread-0 `DesktopWindowLoop` into `SerenaUI` (built on `AsyncStream` + `Mutex<ShellControlSnapshot>`) with `package` instrumentation hooks for `SerenaTooling`.
   - Support multi-window `Window` declarations via `SDL3EventRouter` with deterministic per-window teardown.
3. **`ToolingApp` & Sample Migration (`SerenaTooling`, `Examples/`):**
   - Implement `ToolingApp`, `ToolingLaunchContext`, `EmptyLaunchOptions`, synchronous `SerenaAppRunner.launch(_ appType:)` (composing `SerenaLaunchOptions` + `ExtraOptions` via synchronous `ArgumentParser` and invoking `makeApp(options:context:)` off Thread 0), and in-process `SerenaAppRunner.run(_ appType:arguments:)` / `AppSceneCatalog` helpers.
   - Migrate `SerenaShowcaseApp`, `SerenaAgentWorkspaceApp`, `SerenaStudioApp`, `ProjectScaffolder` templates, `GettingStarted.md`, and `docs/building-and-packaging.md` to declarative `@main` `App` / `ToolingApp` declarations, deleting all manual launch boilerplate.
4. **Spikes & Regression Tests (`Tests/`):**
   - Add an executable spike test in `Tests/SerenaSpikeTests/` verifying `struct: App`, `@AppActor final class: App`, `InferIsolatedConformances`, and synchronous Thread-0 `main()` execution without `@MainActor` / `swift_task_asyncMainDrainQueue()`.
   - Add `SerenaUITests` for `SceneBuilder` parameter packs, conditional/optional scenes, `.defaultSize`/`.preferredTheme`/`.environment` propagation, and multi-window lifecycle teardown.
   - Add `SerenaToolingTests` for `ToolingApp` scene discovery (`--list-scenes`, `--scene`), `ExtraOptions` CLI composition, headless `App` capture, and `serena init` end-to-end build verification.

### 6.2 Exit Gates

- Zero `main.swift` files or templates exist anywhere in `Sources/`, `Examples/`, `Tests/`, or `docs/`.
- A standalone executable depending solely on `.product(name: "Serena", package: "serena")` builds with zero `SwiftNIO`, `ServiceLifecycle`, `Subprocess`, or `ArgumentParser` dependencies and launches a live GPU window via `@main struct MyApp: App`.
- `serena-showcase`, `serena-agent-workspace`, and `serena-studio` use declarative `@main` `ToolingApp` structs with zero manual `static func main()` implementations and pass `--list-scenes`, `--scene`, `--snap`, `--tree`, `--window`, and `--inspector-sock` checks.
- `swift format lint --strict --recursive Sources Tests Examples Plugins Package.swift`, `swift build`, and `SERENA_REQUIRE_GPU=1 swift test` pass green across Linux (`swift:6.4` + Lavapipe Vulkan) and macOS (`Xcode 27` + `SerenaMetal`) automatic CI (with Windows CI available on demand via `.github/workflows/windows.yml`).
