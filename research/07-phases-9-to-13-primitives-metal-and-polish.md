# 07 — Phases 9–13 Technical Spec: End-to-End Wiring, SwiftUI-Grade Primitives (`List`/`ScrollView`), GPU Profiling, & Native `SerenaMetal`

This document audits Serena's current `SerenaUI` / `SerenaKit` view surface after Phases 0–8 (`410/410` tests green on macOS Metal and Ubuntu Linux Vulkan Lavapipe) and specifies the architecture for **Phases 9–13**.

---

## 1. Current View & Primitive Inventory (Post-Phase 8)

### 1.1 `Sources/SerenaUI/` (16 Base Views)

| Category | Available Today | Notable Gaps Today |
|---|---|---|
| **Layout containers** | `Box`, `VStack`, `HStack`, `ZStack`, `GridView`, `OverlayView` | `Group`, `GeometryReader`, `.background {}` / `.overlay {}` builders, `.zIndex`, `.fixedSize`, `.layoutPriority`, `.safeAreaPadding` |
| **Structural / flow** | `EmptyView`, `TupleView<repeat each>`, `OptionalView`, `ConditionalView`, `ArrayView`, `ForEach`, `ObservedSubtree` | — |
| **Content & media** | `Text` (plain `String` only), `Spacer`, `Divider` | Rich `Text(spans: [TextSpan])`, `Image` / `ImageView` wired to GPU image atlas, `Label`, `Link`, `ProgressView` spinner, vector `Shape`s (`Rectangle`, `RoundedRectangle`, `Capsule`, `Circle`), `Canvas` |
| **Scrolling & lists** | `ScrollView` (eager children, basic `ScrollAxisLock`), `VirtualList` (fixed uniform `rowHeight`, manual `scrollOffset` & `viewportHeight` props) | Variable-height `List`, `LazyVStack`, `LazyHStack`, `LazyVGrid`, `Section(header:footer:)` + sticky headers, `ScrollPosition` / `ScrollViewReader` (`scrollTo`), `.onScrollGeometryChange`, built-in auto-hiding scrollbars, nested scroll handoff, snapping/paging |
| **Interactive controls** | `Button`, `Toggle`, `TextField` (single-line) | `Slider`, `Checkbox`, `RadioGroup`, `Picker` (`.segmented`/`.menu`/`.inline`), `Stepper`, multi-line `TextEditor`, `SecureField` |
| **State & lifecycle** | `@Observable` + `ObservedSubtree` (SE-0506), `Live<T>`, `TextFieldController`, `Theme` / internal `UIEnvironment` | `Binding<Value>`, extensible `EnvironmentKey` / `EnvironmentValues` / `@Environment`, `@FocusState` / `.focused`, `.onAppear` / `.onDisappear` / `.task(id:)` |

### 1.2 `Sources/SerenaKit/` (21 Composite Components)

- **Overlays:** `Popover`, `Tooltip`, `ModalDialog`, `DropdownMenu`, `ContextMenu`, `ToastStack` (+ `AnchorGeometry`).
- **Navigation & chrome:** `Tabs`, `SplitPane`, `Accordion`, `Scrollbar`, `ScrollFade`, `Badge`, `ProgressBar`, `Card`, `IconGlyphView` (currently letter-badge placeholder; SVG rasterization exists in `BuiltInIcon` / `SerenaImage` but is not yet wired to `GPUInstance.image`).
- **Data & developer widgets:** `VirtualizedTable`, `TreeView`, `CodeView`, `SplitDiffView`, `MarkdownView` (currently emit per-token `HStack`s due to plain-string `SerenaUI.Text`).

---

## 2. Phase 9 — End-to-End Wiring Architecture

### 2.1 Rich `Text(spans:)` Pipeline

`SerenaText.TextSystem` already shapes, wraps, and emits multi-span `[TextSpan]` layouts (`color`, `weight`, `italic`, `underline`, `strikethrough`). Wiring it end-to-end requires only three thin steps:
1. Add `public init(spans: [TextSpan], style: TextStyle? = nil, ...)` (and SwiftUI-style `+` concatenation `Text("foo").bold() + Text(" bar")`) to `SerenaUI.Text`.
2. Add `public var textSpans: [TextSpan]?` to `SerenaRuntime.NodeDescriptor` and forward to `TextSystem.measure(spans:...)` / `emitInstances(spans:...)` in `AppSession`.
3. Update `CodeView`, `SplitDiffView`, and `MarkdownView` in `SerenaKit` to emit single rich `Text(spans:)` lines/paragraphs — eliminating collapsed whitespace tokens, fixing inline Markdown wrapping, and dropping node counts by ~10×.

### 2.2 End-to-End GPU Image & SVG Icon Pipeline

1. Add `NodeImagePayload` (`ImageKey`, decoded `RGBA8Framebuffer` or atlas reference, `contentMode`, `tint`) to `SerenaRuntime.NodeVisual` / `SceneCommit`.
2. Own a `SerenaImage.ImageAtlas` inside `AppSession` (uploading dirty pages incrementally via `SerenaGPUBackend.registerImage` / `replaceImage` matching our zero-leak R8 glyph atlas pattern!) and emit `GPUInstance.image(...)` in `RenderPipeline+Encode.swift`.
3. Expose `SerenaUI.Image` (from bytes, `RGBA8Framebuffer`, or `BuiltInIcon` SVG) with `@concurrent` async decoding via `SerenaImage.ImageCache`, and upgrade `SerenaKit.IconGlyphView` to render real GPU-textured crisp SVGs at `deviceScale`.

### 2.3 Text Hit-Testing & GPU `ScrollFade`

- Add `TextLayout.hitTest(point: SIMD2<Float>) -> Int` (UTF-8 byte offset), `caretRect(forByteOffset:) -> LayoutRect`, and `selectionRects(for range: Range<Int>) -> [LayoutRect]` in `SerenaText`.
- Wire pointer `.down` / drag / double-click / triple-click on focused `TextField` / `TextEditor` / `CodeView` to `SerenaEdit.TextEdit` selections.
- Add `clipFade: SIMD4<Float>` (top/right/bottom/left fade widths in points) to `NodeVisual` / `StylePatch` -> packed f16 `GPUInstance.fade` so `ScrollFade` uses our uber-shader's existing analytic 4-edge soft clip fade at zero extra draw calls.

---

## 3. Phase 10 — SwiftUI-Grade Base Primitives, High-Performance `List`, & `ScrollView` 2.0

### 3.1 Variable-Height 1M-Row `List` & `LazyVStack` Architecture

Today's `VirtualList` requires a fixed uniform `rowHeight` and manual `scrollOffset`/`viewportHeight` props. Production SwiftUI-class `List` / `LazyVStack` solves variable heights at massive scale with zero frame drops:

```text
  1,000,000 Variable-Height Items
  ┌─────────────────────────────────────────────────────────────────────┐
  │ `VariableHeightIndex` (UniqueArray<Double> Fenwick Tree / BIT)      │
  │  • Unmeasured rows default to `estimatedRowHeight` (O(1) init!)     │
  │  • `offset(of index) -> Double`          O(log N) (~20 ops at 1M!)  │
  │  • `rowIndex(atOffset y) -> Int`         O(log N) binary lifting    │
  │  • `updateMeasuredHeight(at:height:)`    O(log N) + scroll-anchor   │
  └──────────────────────────┬──────────────────────────────────────────┘
                             │ Materialize ONLY [firstVisible - overscan ... lastVisible + overscan]
                             ▼ (~25–40 rows live in LayoutStore at any instant!)
  ┌─────────────────────────────────────────────────────────────────────┐
  │ `@RenderActor` 120 Hz Inertial Scroll (`ScrollPhysics` + `Live`)    │
  │  • Intra-window scroll shifts materialized rows purely on GPU       │
  │    -> **0 `@AppActor` view commits per frame at 120 Hz!**           │
  │  • Only notifies `@AppActor` when scroll approaches overscan edge   │
  │  • Pins active `Section` header rects in GPU coordinates at 120 Hz  │
  └─────────────────────────────────────────────────────────────────────┘
```

**Key invariants:**
- **Zero scroll jump on measurement:** When a row *above* the current anchor row measures taller/shorter than `estimatedRowHeight`, adjust `scrollOffset` atomically by `delta = measured - previous` so visible content stays pixel-locked on screen!
- **Auto-measured viewport:** `ScrollView` 2.0 and `List` read their resolved layout rect from `AppSession`'s retained `LayoutStore` (no manual `viewportHeight: 600` parameter required!).
- **`Double`-precision virtual coordinates:** Materialized rows position relative to the current viewport window in `Double`, avoiding `Float` 24-bit mantissa precision loss even at row `1_000_000` (`> 32,000,000 pt`).
- **Full keyboard & selection ergonomics:** `List(data, selection: $selectedIDs)` supports `Up`/`Down`, `Shift+Up/Down`, `PageUp`/`PageDown`, `Home`/`End`, `Cmd/Ctrl+A`, and `ScrollViewReader` `proxy.scrollTo(id, anchor: .top / .center / .bottom, animated: true)`.

### 3.2 `ScrollView` 2.0 Design

- `ScrollPosition` (`@AppActor @Observable` or value binding) supporting programmatic `scrollTo(id:)`, `scrollTo(edge:)`, and `scrollTo(y:)`.
- `ScrollViewReader { proxy in ... }` resolving target node IDs / `List` item indices cleanly (even for unmaterialized rows in a 1M-row `List` via `VariableHeightIndex.offset(of:)`!).
- `.onScrollGeometryChange(for:of:action:)` reporting `(contentOffset, contentSize, containerSize, visibleRect)` only when derived values change.
- `.scrollTargetBehavior(.paging / .viewAligned)` computing target snap offsets directly in `ScrollPhysics` projection (`DecayCurve.project`) so snapping is velocity-continuous with zero hitch!
- Built-in `.scrollIndicators(.automatic / .visible / .hidden)` driving auto-fading `Scrollbar` thumbs via `Live<Float>` + `MotionScene` opacity with zero view rebuilds.

### 3.3 Core SwiftUI Ergonomics Without SwiftUI's Compile-Time Traps

Keep Serena's flat non-generic `StylePatch` / `StyledView` advantage while adding the essential SwiftUI primitives:
- **`Binding<Value>`**: Tiny value struct `(get: @AppActor () -> Value, set: @AppActor (Value) -> Void)` with `@dynamicMemberLookup` key-path projection (`$model.isOn` via a lightweight `@Bindable` wrapper on `@Observable` classes!).
- **`EnvironmentValues` & `EnvironmentKey`**: Copy-on-write keyed storage dictionary inside `LoweringSession` propagated down subtrees via `.environment(\.key, value)` and read via `@Environment(\.key)` (preserving SE-0506 `ObservedSubtree` correctness by invalidating subtrees when an environment value they depend on changes!).
- **`@FocusState` / `.focused(_:equals:)`**: Connects directly to `SerenaA11y.FocusStateMachine` so declarative views read and drive focus without imperative `nodeID` plumbing.
- **`.onAppear` / `.onDisappear` / `.task(id:)`**: Reconciled cleanly in `AppSession` by diffing mounted `NodeID`s across commits! When a node with `.task(id:)` mounts (or its `Equatable` `id` changes), `AppSession` spawns a structured child `Task` tracked in `activeTasksByNodeID`; when the node unmounts or `id` changes, the prior `Task` is cancelled immediately!
- **Base Views & Shapes**: `Group`, `GeometryReader`, `.onGeometryChange`, `.background(alignment:)`, `.overlay(alignment:)`, `Slider`, `Checkbox`, `RadioGroup`, `Picker`, `Stepper`, `TextEditor`, `SecureField`, `Link`, `Label`, `ProgressView`, `Rectangle`, `RoundedRectangle`, `ContinuousRoundedRectangle`, `Circle`, `Capsule`, `Shape`, and `Canvas` (emitting `GPUInstance` primitives directly without intermediate layout nodes!).

---

## 4. Phases 11–12 — Profiling & Native Apple Metal (`SerenaMetal`)

### 4.1 Why Profile First (Phase 11)

Our Phase 7 `serena-bench -c release` run already revealed a telling signal on Apple Silicon:
- Pre-WebGPU RSS: **`5.42 MiB`**
- Post-`wgpu-native` init RSS: **`36.47 MiB`** (**~31 MiB** from `wgpu-native` + Naga!)
- Cold first frame: **`9.096 ms`** (largely `wgpu-native` adapter/device + Naga WGSL->MSL translation).

Phase 11 adds real WebGPU timestamp queries (`wgpuRenderPassEncoderWriteTimestamp`) and live `perf.metrics` RPC inspection under real interactive 120 Hz desktop workloads (`serena-studio`, 1,000 spring quads, 1M-row `List` scroll) so Phase 12 optimizes measured bottlenecks rather than guesses.

### 4.2 `SerenaMetal` Architecture (Phase 12)

Following `../rune/research/34-own-gpu-plan.md` while honoring Serena's zero-legacy-Apple-framework boundary:
- Strictly gated to `#if os(macOS) || os(iOS)` inside an optional `SerenaMetal` target implementing `SerenaRender.RenderBackend` — zero impact on Linux, Windows, Android, or Wasm32 builds!
- Zero `AppKit`, `UIKit`, `CoreGraphics`, or `CoreText` imports — talks exclusively to Metal (`MTLDevice`, `MTLCommandQueue`, `MTLRenderPipelineState`, `MTLBuffer` `MTLStorageModeShared` unified memory, `CAMetalLayer` pointer handed from `SDL_Metal_GetLayer`).
- Ships precompiled `.metallib` (or cached `MTLBinaryArchive`) matching our exact 128-byte `GPUInstance` and 32-byte `GlobalsUniform` ABI: **1 `MTLCommandBuffer` per frame**, **0 staging copies** on Apple Silicon unified memory, **0 Naga runtime translation**, verified pixel-for-pixel (`maxChannelDelta <= 1`) against `SerenaRef` and `wgpu-native`.

---

## 5. Phase 13 — Multi-Platform CI, `serena dev`, & `v0.2` Readiness

- Expand `.github/workflows/ci.yml` to Linux `x86_64` (Lavapipe + `swiftlint --strict` + release `serena-bench --check-alloc`), macOS `arm64` (`SerenaMetal` + `wgpu-native` + `SDL3`), Windows `x86_64` (`DedicatedThreadExecutor+Windows.swift`), and Android/Wasm32 core cross-compile checks.
- Build `serena dev` CLI tying together `< 50 ms` token hot-reload, `< 500 ms` staged `@c` dylib view reload, and an auto-bound `SERENA_INSPECTOR_SOCK` + MCP stdio bridge for agent-in-the-loop UI development.
