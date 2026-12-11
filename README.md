# Serena

**A native, GPU-rendered, multi-threaded cross-platform UI framework written in Swift 6.4+.**

Serena brings a familiar SwiftUI-style declarative API (`@main App`, `@State`, `@Observable`, `@Environment`, `NavigationStack`, `List`, `Table`, `Canvas`, `withAnimation`, `Gesture`) to **macOS, Linux, and Windows** — built from scratch on its own pure-Swift layout engine, SDF GPU renderer, typography pipeline, and dedicated render thread, with **zero legacy Apple UI frameworks** (`AppKit`, `UIKit`, `CoreGraphics`, `CoreText`, `CoreAnimation`, `Combine`, `SwiftUI`, `Dispatch`, or Objective-C bridges).

Every Serena app also runs headlessly out of the box: render pixel-exact PNGs, export semantic accessibility trees, record videos, or drive live windows over JSON-RPC and MCP.

<p align="center">
  <img src="docs/assets/launcher-raycast.png" alt="Serena Launcher — Raycast-class floating Liquid Glass command palette with MeshGradient refraction, instant calculator banner, springy matchedGeometryEffect selection pill, and Actions popover" width="51%">
  <img src="docs/assets/voice-hud-hex.png" alt="Serena Voice HUD — Hex-class 120 Hz floating voice-to-text pill HUD with GlassEffectContainer smin smooth-union Liquid Glass, zero-commit 16-bar LiveWaveformView, aura mic orb, and live transcript chip" width="47%">
</p>

<p align="center">
  <img src="docs/assets/mail-mimestream.png" alt="Serena Mail — Mimestream-grade 3-pane macOS Mail client with unified titlebar, search tokens, resizable split panes, selectable text, and glyph-accurate inline links" width="54%">
  <img src="docs/assets/settings-macos.png" alt="Serena Settings — macOS System Settings replica with continuous-squircle icon badges, inset grouped Form cards, visual Appearance selector, accent swatches, ticked Slider, Stepper, and portal Picker" width="44%">
</p>

<p align="center">
  <img src="docs/assets/studio-diff-review.png" alt="Serena Studio — syntax-highlighted split diff, file tree, tabs, and workspace health in dark mode" width="100%">
</p>

<p align="center">
  <img src="docs/assets/studio-light.png" alt="Serena Studio in light mode" width="49%">
  <img src="docs/assets/showcase-primitives.png" alt="Serena UI controls, GPU vector shapes, Canvas telemetry, and 1M-row variable-height list" width="49%">
</p>

<p align="center">
  <img src="docs/assets/showcase-typography-symbols.png" alt="Serena Typography & Vector Symbols — variable fonts, color emoji, optical-weight symbols, rendering modes, and curated Lucide starter pack" width="100%">
</p>

<p align="center">
  <img src="docs/assets/workspace-agent.png" alt="Serena Agent Workspace — diff review and 50,000-row streaming tool log" width="100%">
</p>

---

## Familiar SwiftUI-Style Code, Zero Boilerplate

A complete native desktop app depends only on `Serena` — no `AppKit`, no `SwiftUI`, no `swift-syntax` macro plugins, and no `main.swift`:

```swift
import Serena

struct CounterView: View {
  @State private var count = 0

  var body: some View {
    VStack(spacing: 16) {
      Text("Count: \(count)")
        .fontWeight(.bold)
        .fontSize(28)
        .foregroundStyle(.primary)

      HStack(spacing: 12) {
        Button("Decrement") { count -= 1 }
          .buttonStyle(.bordered)
        Button("Increment") { count += 1 }
          .buttonStyle(.borderedProminent)
      }
    }
    .padding(24)
    .background(.regularMaterial)
    .cornerRadius(16)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

@main
struct HelloSerenaApp: App {
  var body: some Scene {
    Window("Hello Serena", width: 640, height: 420) {
      CounterView()
    }
  }
}
```

---

## Why Serena?

- **True three-lane multi-threaded rendering:** OS Thread 0 owns platform events (`SDL3`), `@AppActor` owns `@Observable` state, layout, and text shaping, and `@RenderActor` runs on a dedicated POSIX/Win32 OS thread (`DedicatedThreadExecutor`) stepping 120 Hz springs, scroll physics, `Live<T>` atomics, and GPU submission. When the app thread stalls for 25 ms doing real CPU work, animations keep running at **120 FPS with 0 dropped frames**.
- **Built for modern Swift 6.4+:** Every module compiles with Swift 6 strict concurrency, `.strictMemorySafety()`, and `-warnings-as-errors`, leaning on `UniqueArray`, `InlineArray`, `Span`, `BitwiseCopyable` structs, 128-bit `Atomic<WordPair>`, cross-platform `Observation` (SE-0506), and guarded `FoundationEssentials`.
- **No compile-time modifier cliffs:** View modifiers flatten into an 8-byte Copy-on-Write `StylePatch` with order-preserving layer barriers instead of deeply nested `ModifiedContent<...>` generic types. A 100-modifier view chain type-checks in **~145 ms** instead of timing out the Swift compiler.
- **Native Metal on Apple, WebGPU everywhere else:** On macOS/iOS, `SerenaMetal` speaks directly to `Metal` and `CAMetalLayer` in pure Swift (`0` Objective-C, `0` `wgpu-native` download). On Linux and Windows, Serena ships prebuilt, SHA-256-verified static `wgpu-native` (Vulkan / D3D12), `SDL3`, and `accesskit-c` SwiftPM artifacts — zero setup scripts required.
- **Agent-native by construction:** Every view carries `#fileID:#line` source provenance, a live `SemanticTree` + `AccessKit` accessibility graph, deterministic `VirtualClock` testing, headless PNG/tree capture, a live UDS/TCP JSON-RPC inspector, and a built-in stdio MCP server (`serena mcp`).

---

## Benchmarks: Serena vs. Rune vs. SwiftUI

Measured in Release mode across **5 alternating rounds** on **Apple M5 Pro** (18 cores, 48 GiB, macOS `27.2.1`, Swift `6.4.3`, Rust `1.100.0`, Rune `dev` `879c62974` with `metal-backend`, Serena `SerenaMetal`). All outliers retained. Full methodology, raw JSON, and reproduction scripts live in [`research/13-cross-framework-benchmark-plan.md`](research/13-cross-framework-benchmark-plan.md) and [`Benchmarks/`](Benchmarks/).

| Workload | Serena (Swift 6.4) | Rune (Rust) | SwiftUI (macOS) |
| --- | --- | --- | --- |
| **5,000 stateful cards** (1 leaf mutating/frame) | `5.28 ms` p50 (`5.38` p95) | `5.56 ms` p50 (`6.00` p95) | `64.91 ms` p50 (`67.46` p95) |
| **1,000 stateful cards** (1 leaf mutating/frame) | `2.04 ms` p50 (`2.40` p95) | `0.76 ms` p50 (`0.89` p95) | `4.92 ms` p50 (`5.38` p95) |
| **3,000-row streaming chat commit** (tail streaming) | `0.158 ms` p50 (`18.8 MiB`) | `0.077 ms` p50 (`7.0 MiB`) | `0.413 ms` p50 (`20.5 MiB`) |
| **100,000 variable-height list** (40 random jumps) | `0.98 ms` p50 (`22.3 MiB`) | `0.18 ms` p50 (`17.5 MiB`) | `28.60 ms` p50 (`606.8 MiB`) |
| **1,000,000 variable-height list** (40 random jumps) | `0.99 ms` p50 (`85.9 MiB`) | `0.19 ms` p50 (`108.5 MiB`) | `TIMEOUT (>20 s, 5.62 GiB)` |
| **1,000 animated springs** (real Metal `2560×1600`, warm) | `0.99 ms` (`~995 FPS`) | `1.03 ms` (`~960 FPS`) | `0.61 ms` (`Canvas`) |
| **120 Hz Metal under 25 ms app-thread CPU stalls** | `119.8 FPS` · `0` dropped (`10.8 ms` p95) | `76.6 FPS` · `13` dropped (`34.8 ms` p95) | `87.9 FPS` · `15` dropped (`26.3 ms` p95) |
| **Cold first Metal frame** | `40.1 ms` | `19.1 ms` | `83.8 ms` |
| **Stripped Release binary size** | `12.29 MiB` | `22.94 MiB` | `0.23 MiB` (links OS frameworks) |
| **100-modifier chain compile time** | `145.8 ms` | `67.7 ms` | `FAILED (type-checker timeout)` |
| **120 Hz steady-frame heap allocations** (`serena-bench`) | `0` cumulative allocs (`0 B`) | — | — |

Key takeaways:
- **Multi-threading in practice:** Under 25 ms app-thread CPU stalls, Serena's dedicated `@RenderActor` thread sustains **119.8 FPS with 0 dropped frames**, while single-threaded Rune (`76.6 FPS`, 13 dropped) and `@MainActor`-coupled SwiftUI (`87.9 FPS`, 15 dropped) drop frames on every stall.
- **Large trees & 1M-row lists:** At 5,000 stateful nodes, Serena is **12.3× faster than SwiftUI** and slightly faster than Rune (`5.28 ms` vs. `5.56 ms`). At 1,000,000 variable-height rows, Serena jumps in **0.99 ms** using **85.9 MiB** (21% less memory than Rune; SwiftUI times out at 5.62 GiB).
- **Honest trade-offs:** Rust/Rune still leads on small-tree per-commit CPU overhead (`77 µs` vs. `158 µs` on streaming chat) and cold Metal startup (`19.1 ms` vs. `40.1 ms`), and SwiftUI's `Canvas` leads on warmed 2D draw throughput and dynamic OS-framework binary size.

Reproduce locally:

```zsh
./Benchmarks/run.sh --rune-path ../rune --rounds 5
```

---

## Feature Surface

| Area | Highlights |
| --- | --- |
| **App, Scenes, & State** | `@main App`, `SceneBuilder`, `Window`, `WindowGroup` (incl. parameterized `for:`), `OverlayPanel` (non-activating translucent floating panels, behind-window materials, `ContentSizing`), `MenuBarExtra` + `.daemonMode(true)`, `GlobalShortcutCenter` (chord hotkeys + hold-to-talk), `NamedScene`, `.windowStyle`/`.windowToolbarStyle`/`.windowMinSize`/`.windowDragRegion()`, `@Environment(\.openWindow)`, `\.panelController`, `\.scenePhase` (`ScenePhaseMachine`), `\.deviceClass`, `\.appMetadata`, `\.revealFile`, `\.webViewDriver`, pure-Swift `@AppStorage` (`AppStorageProvider`, zero `UserDefaults`), `.onOpenURL` + `OpenURLAction.Result` + `SingleInstanceHandoff`, lazy `@State` (zero macros), opt-in `SerenaMacros` `@Entry`, `@Binding`, `@Bindable`, `@Environment` (key-path, `safeAreaInsets`, `displayRefreshHz`, & type-keyed `@Observable`), `@FocusState`, `@Namespace`, `ObservedSubtree`, `PreferenceKey`, `ViewModifier`, `.task(id:)`, `.onChange(of:)` |
| **Layout & Virtualization** | Pure-Swift Taffy-grade Flexbox & CSS Grid (`GridView`, `minmax()`, `fit-content()`, `repeat(auto-fill)`), text baselines (`.firstTextBaseline`/`.lastTextBaseline`), `LayoutDirection` RTL mirroring, true `.fixedSize`/`.layoutPriority`, `VStack`/`HStack`/`ZStack`, `Grid`/`GridRow`, `ViewThatFits`, single-pass custom `Layout`/`AnyLayout`, `GeometryReader`, `.safeAreaInset`/`.containerRelativeFrame`/`.contentMargins`, `ScrollView` with `ScrollPosition`, `@ViewBuilder List` (`.listStyle(.sidebar/.inset/.insetGrouped/.plain)` + `.listRowSeparator*`) & 1M-row auto-measured Fenwick-tree `List`, `LazyVStack`/`LazyHStack`/`LazyVGrid`/`LazyHGrid`, sticky `Section` headers |
| **Controls & Chrome** | `Button`, `Toggle`, `TextField`, `TextEditor` (`Binding<String>`, `Binding<AttributedString>`, `TextFieldController`), `SecureField`, portal-routed `Picker(.menu)` + `.tag(_:)`, generic ticked `Slider` (with `Live<Float>`), `Stepper`, `LabeledContent`, `Label`, `Link` + glyph-accurate inline `StyledTextRun` links & `.textSelection(.enabled)`, `ProgressView`, Form-adaptive controls (`FormStyle` & `ControlSize`), global outset keyboard focus rings, `.cursor(_:)`, style protocols via `@Environment`, `NavigationStack`, resizable point-constrained `NavigationSplitView`, `TabView`, `Form`, `DisclosureGroup`, `OutlineGroup`, `ContentUnavailableView`, `Menu`, `Table` |
| **Presentations & Interaction** | Auto-anchored `.sheet`, `.popover`, `.alert`, `.confirmationDialog`, `.inspector`, `.contextMenu`, `.help`, tokenized `.searchable(text:tokens:)`, `.toolbar`, composable `Gesture` (`Tap`, `LongPress`, `Drag`, `Magnify`, `Rotate`), `.keyboardShortcut`, `.draggable`/`.dropDestination`, `.reorderContainer`, trackpad & pointer `.swipeActions` |
| **Graphics, Text, & Motion** | 128-byte SDF uber-shader + 256-byte `GPUEffectPayload` across `SerenaMetal` (MSL + persistent `MTLBinaryArchive` + HDR/EDR `.rgba16Float`), `wgpu-native` (Vulkan/D3D12), and `SerenaRef` (`blamePixel` CPU oracle), physical `LiquidGlass` (Snell refraction, Fresnel rim, Cauchy dispersion, pointer specular, `GlassEffectContainer` `smin` smooth-union), `MeshGradient`, `.glowEffect`/`.pulseEffect`/`.shimmerEffect`/`.grainEffect`, custom `.shaderEffect`/`.layerEffect`, multi-stop linear/radial/angular gradients, 2D transforms with inverse hit-testing, `.clipShape`/`.mask`, Bézier `Path` + `Canvas`, `AsyncImage` (PNG/APNG, baseline & progressive JPEG, lossless & lossy VP8 WebP, animated GIF, SVG, ICC/Display P3 gamut), 120 Hz `DisplayLinkPacer` & `TimelineView`, zero-commit `Live<T>`/`LiveUniforms`/`LiveBars`/`LiveWaveformView`, pure-Swift `.ttf`/`.otf`/`.ttc`/`.otc` + variable fonts + OpenType `GSUB`/`GPOS`/Arabic shaping + CoreGraphics-matched `FontSmoothingMode` + color emoji + `SystemFontCatalog`, optical-weight vector symbols + Lucide starter pack + monochrome SMIL `AnimatedSymbolView`, full-channel `MotionScene` (`withAnimation` completions, `PhaseAnimator`, `KeyframeAnimator`, `VelocityTracker`, per-digit `.contentTransition(.numericText())`) |
| **OS Shell, Media, i18n, & Kit** | Scoped `NativeSurfaceView` / `NativeSurfaceRepresentable` & cross-platform `WebView` (macOS `WKWebView`, dynamic Linux WebKitGTK, dynamic Windows WebView2, deterministic `HeadlessWebViewDriver`, scroll clipping & `.sheet`/`.popover` snapshot occlusion), native file open/save/folder dialogs (`.fileImporter`/`.fileExporter`), native menu bar & OS context menus (`.commands`/`CommandMenu`), file/text drag-out, actionable OS notifications, Keychain (`SecureCredentialStore`), OS spellcheck, zeroized `SecretString`, zero-alloc CLDR `SerenaI18n` (`@Environment(\.i18n)`), `SerenaMedia` (WAV/AIFF, `AVFoundation` C leaf, 16-band FFT -> `LiveBars`, `MediaPlayer`, `AudioRecorder`, `VideoPlayerView`), streaming 10-diagram `SerenaMermaid` in `MarkdownView`, 56-language incremental `CodeView`, `SplitDiffView`, `DatePicker`, `TimeField`, `ColorPicker`, `Combobox`, `NumberField`, `RangeSlider`, `ShortcutRecorder`, `Charts`, `ZoomPanView`, `DockWorkspace`, `VirtualizedTable`, `TreeView`, `Tabs`, `SplitPane`, `Accordion`, `ToastStack`, portable `MobileHostAdapter` (`iOS`/`Android`) & `WebHostAdapter` (`Wasm32`) |
| **Tooling, Diagnostics, & MCP** | `serena init` (5 archetypes + `--slim`, `serena.json`, `.mcp.json`, `AGENTS.md`, starter `Swift Testing` suite), `serena dev` (`< 50 ms` native `kqueue`/`inotify`/`FindFirstChangeNotificationW` watcher + hot tokens), `serena package` (12 formats: macOS `.app`/`.dmg`/`.pkg`/MAS/Sparkle, Linux pure-Swift `.deb`/`.rpm`/Flatpak/AppStream/`.tar.gz`/`.AppImage`, Windows pure-Swift `.ico`/`.rc`/`.msix`/Inno/NSIS/`portable-win`), `serena mcp` (multimodal `type: "image"` MCP v2 with 23 annotated tools, `resources/*`, `prompts/*`, `.serena/dev-session.json` auto-discovery, backoff reconnect), `llms.txt`, `.agents/skills/serena/SKILL.md`, `ToolingApp`, `HeadlessSession`, `SerenaInspector` UDS/TCP JSON-RPC, visual `KnobsHUDOverlay` (`⌃⌥⌘K`), `ProductionDiagnosticsRecorder` & `PerfHUDOverlay` |

---

## Quick Start

### Requirements

- **Swift 6.4+** (pinned in `.swift-version`, managed via [`swiftly`](https://swiftlang.github.io/swiftly/))
- **Zero manual native dependency installs** — Serena automatically resolves prebuilt static SwiftPM binary artifacts (`SerenaMetal` on macOS/iOS; `wgpu-native`, `SDL3`, and `accesskit-c` across macOS, Linux, and Windows).

### Add Serena to an existing Swift package

```swift
// swift-tools-version: 6.4
import PackageDescription

let package = Package(
  name: "MyApp",
  platforms: [.macOS("27.0")],
  dependencies: [
    .package(url: "https://github.com/vercel-labs/serena.git", branch: "main"),
  ],
  targets: [
    .executableTarget(
      name: "MyApp",
      dependencies: [
        .product(name: "Serena", package: "serena"),
        // Optional: add SerenaTooling for CLI capture flags, NamedScene, and live inspection
        // .product(name: "SerenaTooling", package: "serena"),
      ]
    ),
  ]
)
```

### Run from this repository

```zsh
git clone https://github.com/vercel-labs/serena.git
cd serena

# Build and run the full GPU-verified test suite (1,050+ Swift Testing checks)
swift build
SERENA_REQUIRE_GPU=1 swift test

# Launch live desktop sample apps
swift run serena-launcher --window
swift run serena-voice-hud --window
swift run serena-mail --window
swift run serena-settings --window
swift run serena-studio --window --live-git
swift run serena-showcase --window --inspector-sock /tmp/serena.sock

# Headless agent capture (works on macOS, Linux, and CI without a display)
swift run serena-launcher --scene palette-dark --theme dark --size 1080x700 --snap /tmp/launcher.png --settle
swift run serena-voice-hud --scene recording-dark --theme dark --size 960x540 --snap /tmp/voice-hud.png --settle
swift run serena-mail --scene inbox-dark --theme dark --size 1280x800 --snap /tmp/mail.png --settle
swift run serena-settings --scene appearance-light --theme light --size 980x720 --snap /tmp/settings.png --settle
swift run serena-studio --scene diff-review --snap /tmp/studio.png --tree /tmp/studio.json --settle
swift run serena-showcase --scene primitives --snap /tmp/showcase.png --settle

# Scaffold a new app, run hot-reload dev loop, or bundle a standalone release app
swift package --allow-writing-to-package-directory serena init --name HelloSerena
swift package --allow-writing-to-package-directory serena dev --product serena-studio
swift package --allow-writing-to-package-directory serena --product serena-studio

# Release zero-allocation benchmark gate
swift run -c release serena-bench --samples 7 --check-alloc

# Pure-Swift headless build (0 bytes of native binary artifacts downloaded)
swift build --disable-default-traits --target SerenaUI
```

---

## Platform Support & Swift 6.4 Traits

| Platform | Default GPU Backend | Windowing & A11y | Packaging Output |
| --- | --- | --- | --- |
| **macOS (arm64 / x86_64)** | `SerenaMetal` (native Swift Metal) | Bundled static `SDL3` + `accesskit-c` | Signed `.app` / `.dmg` / `.pkg` / MAS with Retina `.icns` |
| **Linux (x86_64 / arm64)** | `BundledWGPU` (`wgpu-native` Vulkan) | Bundled static `SDL3` (Wayland/X11) + `accesskit-c` | Pure-Swift `.deb` / `.rpm` / Flatpak / `.tar.gz` / `.AppImage` |
| **Windows (x86_64; arm64 packaging)** | `BundledWGPU` (`wgpu-native` D3D12/Vulkan) | Bundled static `SDL3` (Win32) + `accesskit-c` | Pure-Swift `.ico` / `portable-win` / `.msix` / Inno & NSIS installers |
| **Headless / Pure Swift** | `SerenaRef` CPU SDF rasterizer (`traits: []`) | `HeadlessHost` | Zero binary artifacts downloaded |

---

## Architecture & Documentation

- **[`llms.txt`](llms.txt)** & **[`llms-full.txt`](llms-full.txt)** — Token-efficient documentation maps for coding agents, paired with the installable **[`.agents/skills/serena/SKILL.md`](.agents/skills/serena/SKILL.md)** skill.
- **[`ARCHITECTURE.md`](ARCHITECTURE.md)** — Module dependency graph, C-ABI leaf boundaries, three-lane threading model, and strict safety invariants.
- **[`Sources/Serena/Serena.docc/GettingStarted.md`](Sources/Serena/Serena.docc/GettingStarted.md)** & **[`ComingFromSwiftUI.md`](Sources/Serena/Serena.docc/ComingFromSwiftUI.md)** — Onboarding tutorial, `@main App` vs. `ToolingApp`, and SwiftUI parity cheat sheet.
- **[`Sources/Serena/Serena.docc/Serena.md`](Sources/Serena/Serena.docc/Serena.md)** — Combined DocC documentation catalog curating all 15 guides (`LayoutAndStyling`, `StateAndConcurrency`, `AnimationsAndGestures`, `GraphicsMaterialsAndEffects`, `TestingAndVerification`, `AssetsFontsAndSymbols`, `TroubleshootingAndPerformance`, `PrimitivesAndLists`, `TypographyAndSymbols`, `MetalAndGPUBackends`, `AgentInspectionAndMCP`, `PackagingAndDistribution`).
- **[`docs/building-and-packaging.md`](docs/building-and-packaging.md)** — SwiftPM traits, `serena.json` app manifest, cross-platform compilation, and standalone app distribution (`swift package serena`).
- **[`research/13-cross-framework-benchmark-plan.md`](research/13-cross-framework-benchmark-plan.md)** — Serena vs. Rune vs. SwiftUI benchmark methodology, raw data, and analysis.
- **[`research/README.md`](research/README.md)** — All 21 architecture specifications and empirical verification spikes.
- **[`CHANGELOG.md`](CHANGELOG.md)** — Release history and recent additions.
- **[`AGENTS.md`](AGENTS.md)** — Engineering invariants and agent orchestration workflow.

---

## License

Serena is licensed under the **[Apache License, Version 2.0](LICENSE)**.

Bundled fallback fonts in `Sources/CSerenaFonts/fonts/` (**Inter** and **JetBrains Mono**) are distributed under the SIL Open Font License 1.1 ([`Inter-LICENSE.txt`](Sources/CSerenaFonts/fonts/Inter-LICENSE.txt), [`JetBrainsMono-OFL.txt`](Sources/CSerenaFonts/fonts/JetBrainsMono-OFL.txt)).

Curated starter vector symbols in `SerenaStarterSymbolPack` are derived from **Lucide** (`1.89.0`) under the ISC License ([`docs/licenses/LUCIDE-LICENSE.txt`](docs/licenses/LUCIDE-LICENSE.txt)).

