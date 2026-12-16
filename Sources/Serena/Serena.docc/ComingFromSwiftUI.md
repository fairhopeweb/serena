# Coming from SwiftUI

Map SwiftUI habits to Serena's Swift 6.4.4+ runtime, threading model, modifier barriers, reactive state wrappers, and desktop scene types.

## Concurrency and actor isolation

Serena separates OS window event pumping, application state evaluation, and GPU submission into three execution lanes:

| Concern | SwiftUI | Serena |
| --- | --- | --- |
| View models and UI state | `@MainActor @Observable` | `AppActor` (`@AppActor @Observable`; ``UIActor`` is an alias) |
| OS window and input events | Main thread (`AppKit`/`UIKit`) | OS Thread 0 (`SDL3WindowHost` / `DesktopWindowLoop`) |
| Animations and GPU submission | Main thread / Core Animation | Dedicated OS thread `RenderActor` (`DedicatedThreadExecutor`) |
| Cross-actor commit transfer | Implicit main-thread sync | Linear ownership via `consuming` `SceneCommit` (`~Copyable`) |
| Background work | `Task.detached` / GCD | Structured tasks, `@concurrent` for CPU work, and asynchronous I/O |

Use `@AppActor` for view state that Serena reads synchronously. Existing `@MainActor` stores
and native SDKs can keep their isolation. The desktop event loop services `@MainActor`
automatically. Call into those APIs with `await` and pass `Sendable` snapshots back to view
state. See <doc:StateAndConcurrency>.

```swift
import Observation
import Serena

@AppActor
@Observable
final class WorkspaceModel {
  var selectedTab: String = "overview"
  var count: Int = 0
}
```

## Flat StylePatch modifiers with automatic order barriers

SwiftUI wraps every modifier in a nested generic `ModifiedContent<Content, Modifier>`, which can slow Swift type-checking on long modifier chains.

Serena flattens commutative modifiers into a single 8-byte Copy-on-Write `StylePatch`. When modifier order changes visual output, Serena inserts an automatic order-preserving layer barrier so visual semantics match SwiftUI:

```swift
Text("Status")
  .padding(horizontal: 10, vertical: 6)
  .background(theme.palette.surfaceElevated)
  .cornerRadius(8)
  .padding(4)
  .border(theme.palette.border, width: 1)
```

## Macro-free lazy @State and @Environment(Model.self)

- **Zero-macro lazy ``State``**: ``State`` requires no `swift-syntax` macro plugin. Its initializer captures `@autoclosure @AppActor () -> Value` and binds lazily to a `StructuralPath` slot in `ViewStateStore`, initializing once per mounted view identity.
- **Type-keyed ``Environment``**: Inject `@AppActor @Observable` models with `.environment(model)` and read them with `@Environment(Model.self)`, alongside key-path values such as `@Environment(\.theme)`, `@Environment(\.colorScheme)`, `@Environment(\.dismiss)`, and, with `SerenaI18n` imported, `@Environment(\.i18n)`.
- **Scoped updates with ``ObservedSubtree``**: Wrap heavy branches in ``ObservedSubtree`` so SE-0506 `Observation` invalidates only the subtree reading a mutated property.

```swift
struct DetailPane: View {
  @Environment(WorkspaceModel.self) private var workspace
  @Environment(\.theme) private var theme

  var body: some View {
    ObservedSubtree {
      Text("Selected: \(workspace.selectedTab)")
        .foregroundStyle(theme.palette.foreground)
    }
  }
}
```

## Render-side updates with Live and LiveBars

High-frequency telemetry, audio meters, and scrubbers should not trigger `AppActor` view diffing on every display refresh.

- **``Live``**: A lock-free 128-bit atomic slot supporting `Float`, `SIMD2<Float>`, `SIMD4<Float>`, and ``Color``. Write from any thread and bind directly to `RenderActor` with `.liveOffset(_:)`, `.liveColor(_:)`, or `.liveOpacity(_:)`, or pass a `Live<Float>` to `Slider`.
- **``LiveBars`` and ``LiveWaveformView``**: Stream 16-band spectrum levels straight into the GPU shader with zero `AppActor` commits.

## FontResolutionPolicy and AsyncImageLoader

Two defaults differ intentionally from Apple-platform SwiftUI so tests and CI remain deterministic and free of hidden network calls:

- **`FontResolutionPolicy`**: Unspecified font families resolve to bundled SIL OFL Inter v4.1 and JetBrains Mono v2.304. ``/SerenaTesting/HeadlessSession`` and `SerenaAppHost` default to `.bundledOnly` for hermetic golden snapshots, while live desktop windows default to `.asyncNonBlocking` (`O(1)` LRU lookup in `SystemFontCatalog` with bounded background I/O). Set `.environment(\.fontResolutionPolicy, .synchronous)` when headless `--snap` runs need OS script or emoji fallback.
- **``AsyncImageLoader``**: `AsyncImageLoader.default` supports `file://` URLs and `data:` URIs only. Loading `http://` or `https://` throws ``AsyncImageError`` (`.unsupportedURLScheme`) until you inject a custom loader via `.environment(\.asyncImageLoader, ...)`:

```swift
ContentView()
  .environment(\.asyncImageLoader, AsyncImageLoader { url in
    try await myHTTPClient.fetchBytes(url)
  })
```

## Choosing App vs. ToolingApp

| Capability | ``App`` (`Serena` only, `serena init --slim`) | ``/SerenaAppTooling/ToolingApp`` (`Serena` + `SerenaAppTooling`) |
| --- | --- | --- |
| Executable dependencies | Slim `Serena` umbrella only | `Serena` plus `SerenaAppTooling` (`SerenaInspector`, `ServiceLifecycle`) |
| Live GPU desktop window | Yes | Yes |
| Lightweight dev overrides | Yes via ``SlimAppDevOverrides`` (`SERENA_DEV_TITLE`/`--title`, `SERENA_DEV_THEME`/`--theme`, `SERENA_DEV_SIZE`/`--size`) | Yes (full `CLIArgs`) |
| Built-in `--snap`, `--tree`, `--script`, `--strip` | No (use ``/SerenaTesting/HeadlessSession`` in `Tests/`) | Yes |
| `serena dev` hot tokens and inspector socket | No | Yes |
| `NamedScene`, `--scene`, and `--list-scenes` | No | Yes |

Use ``/SerenaAppTooling/ToolingApp`` during development and autonomous agent verification, or choose `--slim` ``App`` when minimizing the shipping executable dependency graph while keeping ``/SerenaTesting/HeadlessSession`` in your test target.

## See also

- <doc:LayoutAndStyling>
- <doc:StateAndConcurrency>
- <doc:AssetsFontsAndSymbols>
