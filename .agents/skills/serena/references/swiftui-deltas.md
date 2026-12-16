# SwiftUI-to-Serena Parity & Deltas

Serena uses a SwiftUI-aligned declarative DSL, but its threading, modifier representation, state storage, font/image loading, and desktop daemon primitives are designed for portable Swift 6.4.4+ GPU rendering. Use this cheat sheet to avoid SwiftUI habits that do not match Serena.

## 1. Concurrency: `@AppActor` Instead of `@MainActor`

| Concern | SwiftUI | Serena |
| --- | --- | --- |
| View models & state | `@MainActor @Observable` | `@AppActor @Observable` (`@UIActor` is an alias for `@AppActor`) |
| OS window events | Main thread (`AppKit`/`UIKit`) | OS Thread 0 (`SDL3WindowHost` / `DesktopWindowLoop`) |
| Animations & GPU submit | Coupled to main thread / CoreAnimation | Dedicated OS thread `@RenderActor` (`DedicatedThreadExecutor`) |
| Thread handoff | Implicit main-thread sync | Linear ownership transfer via `consuming SceneCommit: ~Copyable` |
| Background work | `Task.detached` / GCD | Structured tasks, `@concurrent` for CPU work, and asynchronous I/O |

Keep Dispatch behind infrastructure boundaries. Use `@AppActor` for views and models.
A serial queue doesn't guarantee a dedicated thread. Don't block a cooperative worker on I/O.

## 2. Modifiers: Flat CoW `StylePatch` with Order Barriers

SwiftUI nests each modifier in a generic `ModifiedContent<Content, Modifier>`, which causes exponential Swift type-checker blowups on long chains.

Serena flattens commutative modifiers into a single 8-byte Copy-on-Write `StylePatch`, keeping 100-modifier chains fast to type-check. When modifier order affects visual output — such as `.padding(12).background(c1).padding(8).border(c2, width: 1)` or `.background(...).cornerRadius(...).shadow(...)` — Serena inserts an automatic order-preserving layer barrier so visual semantics match SwiftUI.

## 3. Zero-Macro Lazy `@State` & Scoped `ObservedSubtree`

- `@State` requires **zero `swift-syntax` macro plugins**. Its initializer accepts `@autoclosure @escaping @AppActor () -> Value` and binds lazily to a `StructuralPath` slot in `ViewStateStore`.
  ```swift
  struct CounterView: View {
    @State private var model = CounterModel()
    var body: some View { Text("\(model.count)") }
  }
  ```
- Use `@Bindable var model: MyModel` when passing an `@Observable` model into child views that need `$model.property` bindings.
- Wrap expensive or frequently invalidated subtrees in `ObservedSubtree { ... }` to isolate SE-0506 `Observation` tracking per branch so mutations elsewhere skip lowering.

## 4. `@Environment`: Key Paths & Type-Keyed `@Observable`

Serena supports both standard key-path reads and type-keyed `@Observable` injection:

```swift
// Inject on an ancestor view or scene:
RootView()
  .environment(appStore)
  .environment(\.fontResolutionPolicy, .asyncNonBlocking)

// Read inside descendants:
@Environment(AppStore.self) private var store
@Environment(\.theme) private var theme
@Environment(\.safeAreaInsets) private var safeArea
@Environment(\.displayRefreshHz) private var refreshHz
@Environment(\.openWindow) private var openWindow
@Environment(\.panelController) private var panelController
@Environment(\.togglePanel) private var togglePanel
@Environment(\.globalShortcuts) private var globalShortcuts
@Environment(\.i18n) private var i18n // Requires the SerenaI18n product and import.
```

## 5. Render-side `Live<T>` & `LiveBars`

Continuous animations (audio meters, scrubbers, live cursor tracking) should not trigger `@AppActor` view diffing or layout commits.

- **`Live<Value>`**: Lock-free 128-bit `Atomic<WordPair>` slot (`Float`, `SIMD2<Float>`, `SIMD4<Float>`, `Color`) that rejects `NaN`, clamps infinities, and normalizes `-0.0`.
  - Bind directly to `@RenderActor` via `.liveOffset(_:)`, `.liveColor(_:)`, or `.liveOpacity(_:)`, or pass `liveProgress:` into `Slider`.
- **`LiveBars` & `LiveWaveformView`**: Publish 16-band levels from your own audio or telemetry source without a new layout pass.

## 6. Fonts, `FontResolutionPolicy`, & Vector Symbols

- Unspecified font families resolve deterministically to bundled SIL OFL **Inter v4.1** and **JetBrains Mono v2.304**.
- Serena resolves bidirectional paragraphs and reorders each wrapped line independently of the
  shaper. Test complex scripts with your app's fonts and input methods. Swift shapes runs by
  default. Set `SERENA_SHAPER=harfbuzz` at launch to request HarfBuzz. Local static builds also
  require a staged artifact and `SERENA_BUNDLED_HARFBUZZ=1` at build time. See the
  [typography guide](../../../../Sources/Serena/Serena.docc/TypographyAndSymbols.md).
- Control OS system font discovery via `@Environment(\.fontResolutionPolicy)`:
  - `.bundledOnly` — Never scans OS font directories (default for `SerenaAppHost` and `HeadlessSession` tests).
  - `.synchronous` — Resolves system fonts/emoji synchronously on first miss (recommended for headless `--snap` scenes).
  - `.asyncNonBlocking` — `O(1)` cache hit with bounded background I/O for font discovery and loading (default for live `DesktopWindowLoop`).
- `Image(systemName:)` resolves against `SerenaStarterSymbolPack.shared` (325 canonical Lucide 1.89.0 icons + 565 SF Symbol/Lucide aliases). Supports `.font(...)`, `.imageScale(_:)`, `.symbolRenderingMode(.monochrome|.hierarchical|.palette|.multicolor)`, `.symbolVariant(_:)`, and custom `.symbolPack(_:)`.

## 7. `AsyncImageLoader` & Bundled Assets (`ResourceBundleRef`)

- **`AsyncImageLoader.default`** intentionally supports only `file://` URLs and `data:` URIs. Loading `http://` or `https://` throws `AsyncImageError.unsupportedURLScheme` unless you inject a custom loader:
  ```swift
  ContentView()
    .environment(\.asyncImageLoader, AsyncImageLoader { url in
      try await myHTTPClient.fetchBytes(url)
    })
  ```
- **Bundled images (`ResourceBundleRef`):** Avoid `Foundation.Bundle` in public UI APIs. Wrap SwiftPM resources via `ResourceBundleRef(resourceURL: Bundle.module.resourceURL)` or `ResourceBundleRef.locate(named:in:)`, then render with `Image(named: "logo", in: bundle)` (probes `.png`, `.jpg`, `.jpeg`, `.webp`, `.gif`, `.svg` and `@2x`/`@3x` automatically) or `Image(filePath: path)`.

## 8. Desktop Overlays, Menu Bar Extras, & Global Hotkeys

For Spotlight/Raycast-style command palettes or floating HUD daemons:

```swift
OverlayPanel(
  "Command Palette",
  id: "palette",
  width: 640,
  height: 420,
  overlaySpec: .commandPalette,
  behindWindowMaterial: .hudWindow,
  contentSizing: .fitHeight,
  initiallyVisible: false,
  transparent: true
) {
  PaletteView()
}
.behindWindowMaterial(.hudWindow, cornerRadius: 16)

MenuBarExtra(
  "Palette",
  id: "palette-tray",
  systemImage: "magnifyingglass",
  tooltip: "Open Palette (Cmd+Space)",
  menuItems: [
    SystemTrayMenuItem(id: "open", title: "Open Palette"),
    .separator(id: "sep"),
    SystemTrayMenuItem(id: "quit", title: "Quit"),
  ],
  panelID: "palette"
)
.daemonMode(true)
```

Inside `PaletteView`, read `@Environment(\.globalShortcuts)` (`GlobalShortcutCenter`) and `@Environment(\.togglePanel)` (`TogglePanelAction`) to register global hotkeys (`GlobalShortcut(key: .space, modifiers: [.meta])`) on `.onAppear`.

## 9. `App` vs. `ToolingApp`

| Capability | `@main struct MyApp: App` (`--slim`) | `@main struct MyApp: ToolingApp` (default) |
| --- | --- | --- |
| Executable dependencies | `Serena` only | `Serena` + `SerenaAppTooling` |
| Live GPU window | Yes | Yes |
| Built-in `--snap`/`--tree`/`--script`/`--strip` | No (use `SerenaTesting.HeadlessSession` in `Tests/`) | Yes |
| `serena dev` hot tokens & live inspector socket | No | Yes |
| `NamedScene` + `--scene` / `--list-scenes` | No | Yes |
| `--capture-fixture` / `--replay-fixture` | No | Yes, for trusted synthetic scenes |

## 10. Read-only code and diff views

Add the `SerenaCode` product and `import SerenaCode` for `CodeView` and `SplitDiffView`.
Use `CodeView(source, language: .swift, viewportHeight: 320, keyPrefix: "review")` for a
scrollable preview. The viewport virtualizes rows, not initial tokenization. Keep the view's
identity stable to reuse cached tokens across edits. `highlightedLines` and `onSelectLine`
use displayed line numbers, as do semantic IDs such as `review.line.1`. Use a distinct
`keyPrefix` for each preview.
