# Architecture

Understand Serena's two-actor execution model, linear `~Copyable` scene commits, 128-byte SDF uber-shader, Windfoil vector glyphs, and zero-allocation 120 Hz render path.

## Two-actor concurrency model

Serena isolates application state evaluation from frame pacing and GPU submission across dedicated execution lanes:

```text
  OS Main Thread (SDL3WindowHost / DesktopWindowLoop)
       │  bounded event slices · 0 GPU work when idle · < 1 ms wake via SDL3WakeHandle
       ▼
  @AppActor (SerenaAppHost · AppSession · ObservedSubtree · LayoutStore · TextSystem)
       │  linear ownership transfer: consuming SceneCommit: ~Copyable
       ▼
  @RenderActor (DedicatedThreadExecutor · RenderPipeline · MotionScene · ScrollPhysics)
       │  lock-free Live<T> sampling · UniqueArray<GPUInstance> · 1 command buffer / frame
       ▼
  GPU Backend (SerenaMetal on Apple · wgpu-native on Linux/Windows · SerenaRef CPU oracle)
```

- **OS main thread (``SDL3WindowHost`` and `DesktopWindowLoop`)**: Pumps native window, pointer, keyboard, IME, and resize events in bounded slices. When the UI is idle and no springs are active, the loop parks with zero commits and zero GPU submissions, waking in under 1 ms via the thread-safe wake handle.
- **``AppActor`` (aliased as ``UIActor`` in `SerenaUI`)**: Owns `@Observable` models, SE-0506 ``ObservedSubtree`` dirty tracking, ``LayoutStore`` (Flexbox, CSS Grid, Block, Absolute, and lazy ``LayoutExplanation``), `TextSystem`, ``SemanticTree``, ``FocusStateMachine``, and `AppHostInspectorAdapter`.
- **``RenderActor``**: Runs on a dedicated OS thread owned by ``DedicatedThreadExecutor`` (`pthread` and `pthread_cond` on Darwin, Linux Glibc/Musl, and Android; `CreateThread`, `SRWLOCK`, and `CONDITION_VARIABLE` on Windows). Owns ``RenderPipeline``, ``MotionScene`` analytic spring tracks and ``LoopTrack`` loops, ``ScrollPhysics``, lock-free ``Live`` and ``LiveBars`` sampling, `UniqueArray<GPUInstance>` encoding, and swapchain submission. Application-thread work on ``AppActor`` never blocks ``RenderActor`` animations or inertial scrolling.
- **Background `@concurrent` tasks and `ServiceGroup`**: Asynchronous image decoding (`ImageCache.decodeAsync`), lazy system font indexing (``SystemFontCatalog``), the embedded `SwiftNIO` inspector (`InspectorServer`), live token file watching (`HotTokenWatcherService`), and `Subprocess` 1.0 jobs (``/SerenaTesting/VideoRecorder`` with `ffmpeg`) run outside both UI actors with structured cancellation via `ServiceLifecycle`.

## Linear scene commits with ~Copyable

When ``AppActor`` finishes lowering dirty subtrees and solving layout, the host builds a ``SceneCommit`` (`~Copyable, Sendable`) carrying committed layout targets, hot/cold node payloads, glyph atlas snapshots, image atlas pages, Windfoil outline tables, and hit-test entries.

Because ``SceneCommit`` is noncopyable and transferred as `consuming SceneCommit`, Swift's ownership checker prevents ``AppActor`` from reading or mutating committed buffers after handoff. Ownership moves linearly to ``RenderActor`` without locks or defensive array copies.

For continuous 120 Hz updates that bypass view evaluation altogether, ``Live`` wraps a 128-bit `Synchronization.Atomic<WordPair>` slot supporting `Float`, `SIMD2<Float>`, `SIMD4<Float>`, and ``Color``. Updating a ``Live`` value normalizes `-0.0`, rejects `NaN`, clamps infinities, allocates zero heap memory, and feeds ``RenderActor`` directly through `.liveOffset(_:)`, `.liveColor(_:)`, or `.liveOpacity(_:)`. Similarly, ``LiveBars`` streams 16-band spectrum levels directly to ``LiveWaveformView``.

## 128-byte GPUInstance SDF uber-shader

Every visual element lowers into flat 128-byte `@frozen BitwiseCopyable` ``GPUInstance`` records paired with a 32-byte ``GlobalsUniform`` block (`viewport`, `splitTime`, and `flags`). Each ``GPUInstance`` holds eight 16-byte SIMD vectors with zero padding bytes:

| Field | Type | Purpose |
| --- | --- | --- |
| `rect` | `SIMD4<Float>` | `[x, y, width, height]` in device pixels |
| `radii` | `SIMD4<Float>` | Corner radii `[tl, tr, br, bl]` (negative selects continuous squircle curvature) |
| `fill` | `SIMD4<Float>` | Premultiplied linear RGBA fill color |
| `border` | `SIMD4<Float>` | Premultiplied linear RGBA border color or primitive-specific metadata |
| `params` | `SIMD4<Float>` | `[borderWidth, kind, shadowSigma, opacityOrGamma]` |
| `uv` | `SIMD4<Float>` | Atlas UV bounds, gradient stops, or per-side border widths |
| `clip` | `SIMD4<Float>` | Scissor/SDF clip rectangle `[x0, y0, x1, y1]` in device pixels |
| `fade` | `SIMD4<UInt32>` | Packed `Float16` soft-edge `.clipFade` widths, offsets, and clip corner radii |

Compile-time and test `MemoryLayout` checks verify ``GPUInstance`` and ``GlobalsUniform`` size, stride, and alignment against both MSL and WGSL vertex attributes so `Span<GPUInstance>` and `RawSpan` upload without serialization or per-instance conversion.

`GPUInstance.params.y` selects among 14 ``PrimitiveKind`` modes inside one instanced uber-quad pipeline: `rect`, `shadow` (analytic Gaussian rounded-box shadow), `glyph`, `insetShadow`, `verticalGradient`, `segment`, `triangle`, `image`, `layer`, `layerEnd`, `dashedBorder`, `radialGradient`, `effect` (``MeshGradient``, physical ``Glass`` smin refraction, glow, pulse, shimmer, grain, and custom shaders), and `backdropBlur`. Isolated layers and frosted blur regions render into linear `RGBA16Float` targets while damage tracking restricts unchanged regions with partial-damage scissors.

## Windfoil GPU outlines and typography

`SerenaText` renders resolution-independent text without platform text stacks:

- **Bundled and system fonts**: ``BundledFonts`` embeds SIL OFL `Inter` v4.1 and `JetBrains Mono` v2.304 (Regular and Bold) into `CSerenaFonts` via C23 `#embed`, parsed once by the pure-Swift ``SFNTParser`` and process-cached behind `Synchronization.Mutex`. ``SystemFontCatalog`` discovers installed OS fonts lazily without blocking frames, and pure-Swift OpenType `GSUB`/`GPOS`/`GDEF` shaping handles ligatures, kerning, mark positioning, BiDi, and Arabic joining alongside optional HarfBuzz shaping.
- **Windfoil outline compilation**: ``OutlineCompiler`` splits quadratic Bezier glyph contours at horizontal and vertical extrema into xy-monotone segments and packs horizontal bands (up to `maxBands = 64`, `targetPiecesPerBand = 10`, sorted by descending `maxX`) into packed outline storage.
- **GPU evaluation**: Shaders sample packed `RGBA32Uint` outline bands directly per pixel for crisp outlines at any scale or zoom level, alongside ``R8GlyphAtlas`` bitmap caching and optional dual-source LCD subpixel blending.

## Zero-allocation 120 Hz hot path

Serena designs render, layout, and motion hot paths around value types and explicit arenas:

- Swift 6.4 `UniqueArray`, `Span`, `RawSpan`, `InlineArray`, and `@frozen BitwiseCopyable` structs avoid Copy-on-Write checks and ARC traffic inside frame loops.
- `StylePatch` stores its style, visual, motion, semantic, scroll, and handler fields behind an 8-byte Copy-on-Write pointer, keeping deep view lowering well inside the 512 KB cooperative-thread stack limit in debug builds.
- ``AnimationStore`` packs active spring tracks into Structure-of-Arrays `UniqueArray` buffers, sampling 1,000 animated quads in sub-millisecond frame budgets without re-evaluating views.
- Modal, drag, press, hover, and timed interaction logic runs through ``StateMachine`` with monotonic ``Attempt`` fencing tokens and inline `Effects` rather than ad-hoc booleans.
- `SerenaPerf.AllocationGate` wraps platform heap counters (`malloc_zone_statistics` on macOS and `mallinfo2` on Linux via `CSerenaAlloc`) and gates CI on `blocksDelta <= 0 && bytesDelta <= 0` across 120 steady-state 120 Hz ticks. Runtime memory accounting tracks physical footprint and per-subsystem caches through ``ProcessMetrics`` and ``MemoryRegistry``.

## Zero legacy Apple frameworks and portable FoundationEssentials

No cross-platform Swift file in `Sources/` or `Examples/` imports `AppKit`, `UIKit`, `CoreGraphics`, `CoreText`, `CoreAnimation`, `QuartzCore`, `CoreFoundation`, `Cocoa`, `Combine`, `SwiftUI`, `Dispatch`, `ObjectiveC`, or bare unguarded `Foundation`. Concurrency, atomics, observation, and OS services come from the Swift 6.4 standard library, `Synchronization`, `Observation`, `swift-system`, the Swift-on-Server ecosystem (`SwiftNIO`, `ServiceLifecycle`, `Subprocess`, and `Logging` in opt-in products such as `SerenaInspector`, `SerenaAppTooling`, and `serena-cli`), and the built-in toolchain `FoundationEssentials` guarded as:

```swift
#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif
```

On Linux, Windows, Android, and Wasm, this guard links pure-Swift `FoundationEssentials` with zero `Dispatch`, `CoreFoundation`, or `libFoundationICU`; on Darwin it links OS `Foundation`. Apple platform framework imports are strictly confined to four isolated pure-Swift leaf targets (`SerenaMetal`, `SerenaMacWindow`, `SerenaMacShell`, and opt-in `SerenaMacWebView`) behind `#if os(macOS)` / `#if canImport(...)` guards, with zero Apple types exposed across `public` or `package` boundaries.

Every C ABI integration (`CWebGPU`, `CSDL3`, `CAccessKit`, `CSerenaFonts`, `CSerenaAlloc`) is isolated in a small internal target behind `@safe` Swift wrappers verified under `.strictMemorySafety()` and `.treatAllWarnings(as: .error)`.

## See also

- <doc:StateAndConcurrency>
- <doc:MetalAndGPUBackends>
- <doc:TroubleshootingAndPerformance>
