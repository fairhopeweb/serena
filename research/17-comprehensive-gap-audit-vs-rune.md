# 17 — Comprehensive Gap Audit: Serena (`ba6e9e0`) vs. Rune (`879c62974`)

**Status:** Built & Verified (Phases 38–41)  
**Baselines Audited:** Serena `ba6e9e0` (baseline audit) -> Phases 38–41 closure vs. `../rune` `879c62974` (Rust, ~1.59M LOC across 30 crates)  
**Goal:** Produce an honest, empirical crate-by-crate comparison proving where Serena already leads Rune, cataloging every real capability gap where Rune is ahead (ranked P0–P2), root-causing our remaining Doc 13 benchmark gaps (`B1_5k` 4× RAM & `B6` 2.1× cold Metal launch), and laying out a pragmatic gap-closure plan without porting non-goals.

---

## 1. Full 30-Crate Mapping Matrix

| Rune Crate | Purpose & Key Evidence (`../rune/crates/`) | Serena Equivalent | Status |
| --- | --- | --- | --- |
| `procwatch` | `phys_footprint`/peak/RSS, per-thread CPU, counting allocator, external GPU/surface `Gauge`s + `unaccounted()` leak detector, watchdog, loopback JSON (`procwatch/src/lib.rs:1-158`) | `CSerenaAlloc` + `SerenaCore/ProcessMetrics.swift` (RSS only) + `SerenaPerf/AllocationGate.swift` | Partial |
| `rune` | Keyed `El` tree, `Runtime` (`CommitKind::Remount`, `memo`, `region_with`), precompiled `uber_native.metallib`, native OS shells across macOS/Windows/Linux (Wayland/X11/D-Bus)/Web/iOS/Android; native menu bar, tray, global shortcuts, file/message dialogs, drag-out, keychain, haptics, print, share, spotlight, `NativeView`, `SystemMaterial`, `subsecond` hot reload (`rune/src/lib.rs:8-160`, `platform.rs:1-91`) | `Serena`, `SerenaRuntime`, `SerenaUI`, `SerenaHost` (`SDL3` + `CSerenaMacScroll` + `WaylandLayerShellHost`), `SerenaA11y`, `SerenaTooling` | Partial |
| `rune-cli` | `new`, `dev` (`dx`/`subsecond` hot patching + restart), `check`, `doctor`, `capture inspect/diff/save`, `replay`, `inspect mcp` (`rune-cli/src/lib.rs:88-118`) | `SerenaCLI` (`package`, `init`, `dev`, `mcp`), `AppPackager` (`.app`/`.dmg`/sign/notarize, Linux/Windows bundles, dylib audit), `SerenaPlugin` | Partial |
| `rune-core` | OKLCH colors, tokens, themes, `Shape`/`Path`, `machine`, clocks, `task` (+ Web JSPI), `Tracked`/`Derived`, `Live`/`LiveText`/`LiveShape`, `Cold<T>` (`rune-core/src/lib.rs:6-85`) | `SerenaCore` (`Color`/OKLab, `Live<T>`, `StateMachine`+`Attempt`, `VirtualClock`, `Configuration`, `Logging`) + Swift 6.4 `@Observable`/`Task` + `SerenaUI` (`Theme`/`Path`) | Parity |
| `rune-edit` | Multi-caret, inline marks, sparse blocks, atomic pills, IME preedit/clauses, undo/redo + history JSON, HTML/plain codec, `zeroize` `SecretString`/`SecretInput`, `InputBudget`, `DisplayMap` (`rune-edit/src/lib.rs:1-160`) | `SerenaEdit/TextEdit.swift` (multi-caret, inline marks, atomic `.pill`, blocks, coalescing undo/redo, `IMEStateMachine`, HTML/plain codec) | Partial |
| `rune-fx` | 10 GPU effect layers (glow, pulse, electric, fire, motion blur, distortion, shimmer, sparkles, aurora, grain, lens) + 11 procedural fills (liquid metal, mesh gradient, dither, fluted glass, halftone, metaballs, swirl, voronoi, waves) (`rune-fx/src/lib.rs:1-85`) | None (`backdropBlur`, `layerBlur`, shadows, linear/radial/angular gradients only) | Missing |
| `rune-gpu` | Adapter selection, native Metal (`metal-backend`) w/ precompiled `builtin_native.metallib` + `MTLBinaryArchive`, HDR/EDR (`RGBA16Float`/`CAEDRMetadata`), DX12/D3D11, Vulkan/GLES/WebGPU/WebGL2, `GpuMemoryPolicy`, legacy Intel/WARP `present_policy` (`rune-gpu/src/lib.rs:1-125`) | `SerenaMetal` (pure-Swift native Metal, `MetalContext.swift:186-262`) + `SerenaGPU` (`wgpu-native`, `DamagePlanner`, `LayerPlanner`, `GPUProfiler`) | Partial |
| `rune-headless` | 36 unstyled WAI-ARIA behavioral state machines (`color_picker`, `combobox`, `date_time`, `dock`, `listbox`, `number_field`, `roving`, `sortable`, `swipe_row`, `table`, `tree`, `zoom_pan`, ...) (`rune-headless/src/lib.rs:15-50`) | `SerenaUI` protocol-based `ControlStyles` + declarative views + `SerenaKit` | Partial |
| `rune-highlights` | 80-language incremental syntax highlighter (`@pierre/highlights` lexers AOT-transpiled from Wasm to native Rust, Zed capture names, `StepBudget`) (`rune-highlights/src/lib.rs:1-54`) | `SerenaKit/CodeTokenizer.swift:7-53` (6 hand-written languages: Swift, Rust, TS, JSON, Markdown, Shell) | Partial |
| `rune-i18n` | Build-time zero-alloc message catalogs, `const fn` key checks, reactive `I18n`, ICU4X CLDR plural/number/list formatting, OS locale negotiation (`rune-i18n/src/lib.rs:1-51`) | None (CJK regional font preference only, `ScriptFallback.swift:119`) | Missing |
| `rune-image` | Off-thread cache, PNG/APNG/JPEG (incl. progressive)/GIF/WebP (lossy+lossless)/BMP/ICO/SVG/SVGZ/AVIF/JPEG XL, ICC->sRGB & Display P3/BT.2020 gamut, animated frames, linear mips, shelf atlas, OS app/FreeDesktop icons (`rune-image/src/lib.rs:1-145`) | `SerenaImage` (`@concurrent` `ImageCache`, `ImageAtlas`, `MipmapChain`, PNG, baseline `SOF0` JPEG, lossless `VP8L` WebP, SVG) | Partial |
| `rune-justify` | Knuth–Plass total-fit DP paragraph justification with fitness classes, emergency stretch, widow penalty, hanging punctuation (`rune-justify/src/lib.rs:1-100`) | `SerenaText/Justifier.swift:3-120` (`KnuthPlassJustifier` with fitness classes, emergency stretch, widow penalty, balanced ragged) | Parity |
| `rune-kit` | 160k LOC themed widget library (40+ widgets: folding/find `CodeEditor`, `AnsiLog`, `Markdown`+Math+Mermaid, `DatePicker`, `TimeField`, `ColorPicker`, `RangeSlider`, `NumberField`, `ShortcutRecorder`, `WheelPicker`, `Charts`, `ZoomPan`, `SwipeRow`, `Sortable`, `Menubar`, sheet detents, `RollingText`) (`rune-kit/src/lib.rs:18-280`) | `SerenaUI` SwiftUI controls + `SerenaKit` (`CodeView`, `SplitDiffView`, `MarkdownView`, `TreeView`, `VirtualizedTable`, `Accordion`, `Tabs`, `ToastStack`, `DropdownMenu`, `IconGlyphView`, 4.3k LOC) | Partial |
| `rune-knobs` | Visual in-app live-tuning overlay & push-over panel (`⌃⌥⌘K`), element-picker target button, presets, undo/redo, zero-cost compile-out (`rune-knobs/src/lib.rs:1-160`) | `SerenaInspector/InspectorKnobStore` + RPC `knob.list`/`knob.set` (no in-app visual UI panel) | Partial |
| `rune-light` | Real-time 2D SDF UI lighting engine: extruded slabs, half-res union SDF, sphere-traced soft shadows + god rays, 5-cascade 2D radiance cascades GI, GGX bevel specular, `GlassRenderer` refraction (`rune-light/src/lib.rs:1-63`) | None (flat backdrop blur / glass material tint in `MaterialsAndGlass.swift`) | Missing |
| `rune-mac` | macOS `NSWindow.setFrameAutosaveName`, native fullscreen toggle, quiet flicker-free relaunch (`rune-mac/src/lib.rs:1-144`) | None (`CSerenaMacScroll` handles trackpad scroll phases only) | Missing |
| `rune-media` | Hardware video/audio `Player` (`CVPixelBuffer` Metal, Media Foundation/D3D11/WASAPI, Linux dmabuf, Web `<video>`), `AudioClip` (MP3/AAC/OGG/Opus/FLAC/WAV), mic `Recorder`, duplex `Voice`, `Thumbnails` (`rune-media/src/lib.rs:1-68`) | None | Missing |
| `rune-mermaid` | Pure-Rust parser, layout engine, and animated streaming renderer for 15+ Mermaid diagram types (`rune-mermaid/src/lib.rs:1-106`) | None | Missing |
| `rune-motion` | Analytic springs, tweens, decay, keyframes, `AnimationStore` SoA, `Scene` (`Travel::Screen`, matched geometry, lazy track allocation), `Choreography`, `Stagger`, `PhaseAnimator`, `VelocityTracker`, `MotionTrace` (`rune-motion/src/lib.rs:1-155`, `scene.rs:283`) | `SerenaMotion` (`Spring`, `Curve`, `AnimationStore`, `MotionScene`, `ScrollPhysics`, `MotionTrace`) + `SerenaUI` running on dedicated `@RenderActor` thread | Partial |
| `rune-notify` | Cross-platform OS notifications w/ actions & inline reply: `UNUserNotificationCenter`, Windows Toast, Linux D-Bus + Flatpak XDG portal (`rune-notify/src/lib.rs:1-160`) | None | Missing |
| `rune-paint` | 128-byte device-pixel `Instance` ABI (14 kinds), `Globals`, `LayerSpec`, WGSL-derived constants (`rune-paint/src/lib.rs:1-64`) | `SerenaRender/GPUInstance.swift` (bit-exact 128-byte `GPUInstance`, 14 `PrimitiveKind`s, 32-byte `GlobalsUniform`) + `ShaderABIValidator` | Parity |
| `rune-perf` | Bounded local production diagnostics recorder, rolling histograms, automatic slow-frame/large-alloc incident files, `on_idle` hooks (`rune-perf/src/lib.rs:1-160`) | `SerenaPerf` (CI `BenchmarkRunner`, `AllocationGate`, GPU profiler) + `FrameProfilerRing` | Partial |
| `rune-perf-monitor` | Opt-in per-window live perf monitor + in-app `ui` HUD overlay, host spans, cache stats, memory history (`rune-perf-monitor/src/lib.rs:1-76`) | `FrameProfilerRing` + `SerenaInspector` `perf.metrics` RPC (no in-app HUD UI) | Partial |
| `rune-psychoscript` | Pure-Rust sandboxed JS/TS/JSX plugin VM (`@rune/ui` direct `El` builders, Promises, hot reload, native & Wasm) (`rune-psychoscript/src/lib.rs:1-151`) | None (pure Swift 6.4+ by design) | Missing |
| `rune-ref` | Scalar CPU reference oracle (`libm` determinism, `blame_pixel`, JSON replay; rejects image kind 7, backdrop blur kind 13, layer blur) (`rune-ref/src/lib.rs:1-145`) | `SerenaRef` (`TiledRasterizer`, `UberSDF`, `BlurFilters`, `PNGCodec`; **implements** CPU image, layer blur, and backdrop blur; lacks `blame_pixel`) | Parity |
| `rune-register` | Distributed static self-registration macros (`linkme` linker sections) (`rune-register/src/lib.rs:1-112`) | `SerenaTooling/SceneRegistry.swift` (explicit registration) | Partial |
| `rune-spell` | Cross-platform spellcheck (`NSSpellChecker`, `ISpellChecker`, Hunspell) w/ red squiggles & context-menu suggestions (`rune-spell/src/lib.rs:1-160`) | None | Missing |
| `rune-staging` | Reused mapped GPU staging chunks (`Staging`, `GrowBuffer`, `Readback`, `Direct`, D3D12 512B align) (`rune-staging/src/lib.rs:1-160`) | `SerenaGPU/StagingPool.swift` + `SerenaMetal/MetalResources.swift` (triple-buffered shared memory) | Parity |
| `rune-taffy` | Compact retained layout store (`RetainedSlot == 216 B`, `CompactStyle == 64 B`, `CompactCache == 96 B`) wrapping Taffy 0.15 full CSS Flexbox, Grid, and Block (`rune-taffy/src/lib.rs:1-47`, `store.rs:149`) | `SerenaLayout` (pure-Swift `UniqueArray` Flex/Grid/Block, `VariableHeightIndex`, `LayoutExplanation`) + `SerenaUI` (`Layout` protocol, `ViewThatFits`, `Grid`, `NavigationSplitView`, `Table`) | Partial |
| `rune-text` | Parley + fontique + skrifa + zeno, CoreGraphics-matched `AppleFontSmoothing` dilation, DirectWrite rasterizer, LCD subpixel AA, ICU4X segmentation, color emoji, SMIL animated SVG icons, Windfoil outlines (`rune-text/src/lib.rs:1-160`) | `SerenaText` (pure-Swift SFNT/TTC/CFF/CFF2/gvar/fvar/sbix/CBDT/COLR, Windfoil outlines, R8 atlas, optional `dlopen` `HarfBuzzBridge`, `KnuthPlassJustifier`, `SystemFontCatalog`) + `SymbolCatalog` (325 Lucide symbols) | Partial |

**Scorecard across 30 crates:** **5 Parity** (`rune-core`, `rune-justify`, `rune-paint`, `rune-ref`, `rune-staging`), **16 Partial**, **9 Missing** (`rune-fx`, `rune-i18n`, `rune-light`, `rune-mac`, `rune-media`, `rune-mermaid`, `rune-notify`, `rune-psychoscript`, `rune-spell`).

---

## 2. Where Serena Clearly Leads Rune (Verified by Code & Doc 13 Benchmarks)

1. **True Multi-Threaded `@AppActor` / `@RenderActor` Frame Pacing (`Doc 13 B5`):**
   - Rune's runtime is explicitly single-threaded (`../rune/ARCHITECTURE.md:5`). Under 25 ms app-thread CPU stalls every 50 ms at 120 Hz Metal, Serena holds **119.8 FPS with `0` dropped frames (`10.84 ms` p95)** vs. Rune's **76.6 FPS with `13` dropped frames (`34.79 ms` p95)** and SwiftUI's **87.9 FPS with `15` dropped frames (`26.26 ms` p95)**.
2. **SwiftUI-Ergonomic Declarative Primitives & Reactive Observation (`SerenaUI`):**
   - Custom multi-pass `Layout` protocol (`CustomLayout.swift:79-128`), adaptive `ViewThatFits`, declarative `Grid`/`GridRow`, `NavigationSplitView`, `@TableColumnBuilder` `Table`, and automatic SE-0506 `@Observable` + `ObservedSubtree` invalidation (zero manual `region_with` revision plumbing). On **B1 (5,000 stateful cards)**, Serena edges Rune on commit latency (**`5.284 ms` p50 / `5.384 ms` p95** vs. **`5.561 ms` / `5.999 ms`**).
   - Built-in zero-ARC `LayoutExplanation` (`LayoutStore.swift:23`) wired directly into `serena_layout_explain`.
3. **1M-Row Variable-Height List Memory Efficiency (`Doc 13 B3`):**
   - `SerenaLayout.VariableHeightIndex` uses **21% less RAM than Rune at 1,000,000 variable-height rows** (`85.9 MiB` vs. `108.5 MiB`), though Rune's `CommitKind::Remount` is 5.4× faster on jump latency (`0.185 ms` vs. `0.993 ms`).
4. **Zero-`wgpu` Native Metal on macOS & 46% Smaller Binary Size (`Doc 13 B4 & B6`):**
   - `SerenaMetal` ships with zero `wgpu-native`/Naga on macOS, matches/edges Rune's warm Metal throughput (**`0.99–1.00 ms` vs. `1.03 ms`**), and produces a **46% smaller stripped Release binary (`12.29 MiB` vs. `22.94 MiB`)**.
5. **Complete CPU Reference Oracle (`SerenaRef`):**
   - `SerenaRef/TiledRasterizer.swift:65-88` rasterizes `KIND_IMAGE`, Gaussian `layerBlur`, and dual-filter `KIND_BACKDROP_BLUR` on CPU, whereas `rune-ref/src/lib.rs:108, 139-141` rejects all three.
6. **Built-In App Bundling & Curated SF-Symbol-Compatible Starter Pack:**
   - `serena package` (`AppPackager`) ships macOS `.app`/`.dmg`/sign/notarize + Linux/Windows staging (`rune-cli` has no `package` command); `SerenaStarterSymbolPack` ships 325 ISC Lucide symbols + 565 SF Symbol aliases + dynamic `.circle`/`.square`/`.slash` synthesis out of the box.

---

## 3. Where Rune Clearly Leads Serena (Ranked by Real-World Impact)

### P0 — Production Blockers for Shipping Real Apps
1. **Native Desktop OS Shell Integration (`rune/src/*`, `rune-mac`, `rune-notify`):** Serena is missing native file Open/Save/Folder dialogs (`file_dialog.rs`), native menu bar (`native_menu.rs`) & OS context menus (`popup_menu.rs`), OS drag-and-drop **out** (`drag_out.rs`), system tray (`tray.rs`), global hotkeys (`shortcuts.rs`), OS notifications (`rune-notify`), `NSWindow` frame autosave / native fullscreen (`rune-mac`), behind-window `SystemMaterial` vibrancy, non-activating `NSPanel`, OS keychain, and `open_url`/`open_path`.
2. **Guaranteed Complex-Script Shaping & Native Font Smoothing (`rune-text`):** Serena's `HarfBuzzShaperBackend` (`HarfBuzzBridge.swift:108-114`, `ShaperBackend.swift:112-117`) depends on runtime `dlopen("libharfbuzz")` and **disables HarfBuzz whenever `sfnt.hasActiveVariations == true`**, degrading to `PureSwiftShaperBackend` (zero GSUB/GPOS shaping: broken Arabic joining, Indic conjuncts, ligatures, and GPOS kerning on stock macOS/Windows). Rune statically links Parley + ICU4X segmenters and reproduces CoreGraphics' `AppleFontSmoothing` dilation (`raster/macos/smoothing.rs`) and Windows DirectWrite rasterization.
3. **4× Memory Overhead on Large Non-Virtualized Trees & 2.1× Slower Cold Metal Start (root-caused in §4 below).**
4. **Mobile & Web Platform Targets (`rune/src/platform/{web,ios,android}`):** Rune ships working UIKit/iOS, JNI/Android, and Wasm32/WebGPU+WebGL2 shells; `SerenaHost` is desktop SDL3/Wayland only.

### P1 — High-Impact Quality, Content, & Layout Depth
5. **CSS Flexbox/Grid/Block Spec Coverage & `CommitKind::Remount` (`rune-taffy`, `remount.rs`):** Detailed in Doc 15; plus Rune's scroll-only `Remount` fast path (`B2`: `0.077 ms` vs. `0.158 ms`; `B3`: `0.185 ms` vs. `0.993 ms`) preserves focused offscreen inputs & selection.
6. **Image Codecs, Color Gamut, & HDR/EDR (`rune-image`, `rune-gpu`):** `SerenaImage` lacks progressive JPEG, lossy WebP (`VP8`), animated GIF/APNG, AVIF/JPEG XL, and embedded ICC/Display P3 gamut conversion; `SerenaMetal/MetalRenderer+Surface.swift:51` hardcodes `BGRA8Unorm` with no HDR/EDR (`RGBA16Float`/`CAEDRMetadata`).
7. **Widget Depth, Syntax Highlighting, Spellcheck, & i18n (`rune-kit`, `rune-highlights`, `rune-spell`, `rune-i18n`):** 80-language incremental syntax highlighting (vs. Serena's 6-language `CodeTokenizer.swift`), OS spellcheck (`NSSpellChecker`/`ISpellChecker`/Hunspell), `zeroize`-wiped `SecretString`, `DatePicker`, `ColorPicker`, `Combobox`, `NumberField`, `RangeSlider`, `ShortcutRecorder`, `Dock`, `Charts`, and ICU4X CLDR `rune-i18n`.

### P2 — Differentiated Rich Media, Effects, & DevTools
8. **Hardware Video/Audio/Voice (`rune-media`):** `CVPixelBuffer` Metal zero-copy video, compressed audio decoding, mic recording, duplex voice.
9. **Streaming Mermaid Diagrams & Animated SVG Icons (`rune-mermaid`, `rune-text/src/icon/anim`):** 15+ Mermaid diagram renderers + double-buffered SMIL monochrome icon animation.
10. **GPU Effects, Custom Shaders, & In-App DevTools (`rune-fx`, `rune-light`, `rune-knobs`, `rune-perf-monitor::ui`, `procwatch`):** Detailed in Doc 16, plus visual in-app knobs/perf HUD overlays and GPU byte-gauge leak detectors.

---

## 4. Deep Root-Cause Analysis: The 4× Memory Gap & Cold Metal Startup

### 4.1 Why Serena Uses `490.0 MiB` vs. Rune's `122.4 MiB` on `B1_5k` (25,051 Nodes)

In `Benchmarks/results/latest.json`, Serena's `B2` baseline (17 realized rows) is **`18.77 MiB`**, while `B1_1k` (5,021 nodes) jumps to **`107.47 MiB`** (`~18.1 KiB/node`) and `B1_5k` (25,051 nodes) jumps to **`490.00 MiB`** (`+471.2 MiB`, **`~19.3 KiB/node`** vs. Rune's **`~5.9 KiB/node`**). Neither harness allocates an offscreen framebuffer in B1 (`CommitWorkloads.swift:283-308`) — **100% of the `+471 MiB` is CPU-side retained state**:

1. **Eager 14-Track `AnimationStore` Allocation for Every Static Node (~160–200 MiB alone!):**
   - `MotionScene.mountNew(...)` (`Sources/SerenaMotion/MotionScene+Internal.swift:19-61`) unconditionally calls `store.setReturningTrackIndex(...)` for **all 14 properties** on **every mounted node**, even when `layoutCurve == .instant` and `transition == .identity`!
   - For 25,051 nodes, that allocates **`350,714` tracks**, doubling `AnimationStore`'s 11 SoA `UniqueArray` columns (`AnimationStore.swift:88-98`, including 104-byte `TrackSegment` + `PendingAnimation`) to **`524,288` capacity**, PLUS a `350,714`-entry `[TrackKey: Int32]` Swift `Dictionary`!
   - **Rune allocates `0` tracks until a property actually animates** (`../rune/crates/rune-motion/src/scene.rs:283`: `tracks: [Option<TrackId>; B]`).
2. **Five Simultaneous Full-Tree Retained Node Copies (~150–200 MiB):**
   - Copy 1 (`SerenaUI`): `SubtreeCacheStore` (`ObservationCache+Tables.swift:200-214`) retains full recursive `[LoweredNode]` trees + duplicated `CachedSubtreeTables.semanticSpecs` + `previousTablesByToken` (`AppHost.swift:59`).
   - Copy 2 (`AppSession`): `lastCommittedRoot: NodeDescriptor?` (`SerenaEngine.swift:111`) retains the entire 25,051-node tree.
   - Copy 3 (`AppSession` collect cache): `collectSubtreeCache` & `lastEmittedCollectEntries` (`SerenaEngine.swift:100, 103`) retain `targets`, `PresentedNodePayload`s (embedding `NodeVisual` + `128 B/glyph` `textInstances` + 4 canvas/clip dictionaries), and `hitEntries`.
   - Copy 4 (`AppSession` text caches): `emittedTextCacheByNodeID`, `previousTextByNodeID`, and `textByLayoutID` (`SerenaEngine.swift:107-109`) duplicate emitted glyph instances & specs atop `TextSystem`'s 48 MiB `TextLRUCache`.
   - Copy 5 (`RenderPipeline` on `@RenderActor`): `payloadsByID`, `lastPresentedByID`, `MotionScene.records`, and `latestHitEntries` (`SerenaEngine+RenderSide.swift:36-43`) hold a fifth full copy.
3. **Zero Hot/Cold Struct Splitting (No `Cold<T>` Boxing):**
   - Rune enforces strict cache-line budgets (`rune-taffy::RetainedSlot == 216 B` with `CompactStyle == 64 B` and `CompactCache == 96 B`; `rune::runtime::Node == 256 B` via `Cold<NodeCold>` and `Cold<VisualCold>`).
   - Serena puts 30 rare fields inline on `NodeVisual` (`RetainedNode.swift:42-119`), embeds full `CompactStyle` + `NodeVisual` + arrays + provenance on `NodeDescriptor` (`lines 269-333`), and allocates `~496 B` per `SerenaLayout.RetainedSlot` + `~48 B` eager `ExplanationRecord` (`2.5×` Rune's slot size).

### 4.2 Why Cold Metal Startup Is `40.1 ms` vs. Rune's `19.1 ms` (`Doc 13 B6`)

1. **Synchronous Runtime MSL Compilation via XPC `MTLCompilerService`:** `Sources/SerenaMetal/MetalContext.swift:141, 241-246` runs `device.makeLibrary(source: MetalShaders.unifiedMSLSource)` on every cold launch, compiling all shaders through Apple's XPC compiler front-end. Rune embeds precompiled `uber_native.metallib` / `builtin_native.metallib` (`rune/src/render/metallib.rs:32`, `rune-gpu/src/metal/builtin.rs:30-34`), loading AIR directly with zero XPC MSL parsing.
2. **No Persistent `MTLBinaryArchive`:** `MetalPipelineCache.swift:274-287` compiles pipelines from scratch every launch without `descriptor.binaryArchives` (Rune caches GPU ISA in `MTLBinaryArchive` keyed by `(device.name, OS build)`, `rune-gpu/src/metal/cache.rs:30-116`).

---

## 5. Prioritized Gap-Closure Plan & Explicit Non-Goals

### Phase A — Memory & Cold-Start Overhaul (Highest ROI Perf Win)
1. **Lazy Track Allocation in `SerenaMotion` (`MotionScene+Internal.swift`):** Allocate `AnimationStore` tracks on demand only when a property animates (expected savings: **~180–200 MiB** on `B1_5k`).
2. **Hot/Cold `Cold<T>` Boxing & Copy Deduplication (`SerenaRuntime`, `SerenaUI`, `SerenaLayout`):** Box cold `NodeVisual`/`NodeDescriptor`/grid fields, share/deduplicate emitted glyph instance buffers and `lastCommittedRoot`, and allocate `LayoutExplanation` lazily when requested (**target: `B1_5k` RSS `< 160 MiB`**, down from `490 MiB`).
3. **Precompiled `.metallib` + `MTLBinaryArchive` (`SerenaMetal`):** Embed precompiled macOS/iOS `.metallib` (keeping source fallback for dev) + persistent `MTLBinaryArchive` (**target: cold first Metal frame `< 22 ms`**, down from `40.1 ms`).
4. **Virtual-Scroll Remount Fast Path (`SerenaUI`/`SerenaRuntime`):** Mirror `CommitKind::Remount` for scroll-only `List` window shifts (**target: `B3` 1M-row jump `< 0.30 ms`**, down from `0.99 ms`).

### Phase B — Desktop OS Shell & Guaranteed Complex-Script Typography (P0)
5. **Native OS Shell Leaves (`SerenaHost`):** Native Open/Save/Folder file dialogs, native menu bar & OS context menus, OS file/text drag-out, OS notifications (`UNUserNotificationCenter`/WinRT Toast/D-Bus), macOS `NSWindow` frame autosave & native fullscreen, and `open_url`/`open_path`.
6. **Bundled Static HarfBuzz + Variable-Font Shaping + macOS Font Smoothing (`SerenaText`):** Ship a static HarfBuzz `.artifactbundle` (SE-0482 trait) + wire `hb_font_set_variations` so variable fonts and Arabic/Indic/ligatures shape reliably on every OS; implement CoreGraphics-matched `AppleFontSmoothing` dilation and ICU/OS script segmentation.

### Phase C — Rich Codecs, HDR, Developer Widgets, & i18n (P1)
7. **Image & Color Upgrade (`SerenaImage`, `SerenaMetal`):** Progressive JPEG, lossy WebP (`VP8`), animated GIF/APNG, ICC->sRGB/Display P3 gamut conversion, and HDR/EDR `CAMetalLayer` (`RGBA16Float`/`CAEDRMetadata`).
8. **Widget & Localization Depth (`SerenaKit`, `SerenaEdit`, `SerenaI18n`):** Expand syntax highlighting beyond 6 languages (to 50–80 languages), OS spellcheck (`NSSpellChecker`/`ISpellChecker`/Hunspell), `zeroize` `SecretString`, `DatePicker`/`ColorPicker`/`Combobox`/`NumberField`/`RangeSlider`/`ShortcutRecorder`/`Dock`/`Charts`, and compile-time CLDR `SerenaI18n`.

### Phase D — Platform Expansion & Differentiated Media (P2)
9. **Mobile/Web (`iOS`/`Android`/`Wasm32`), Hardware `SerenaMedia` (video/audio/mic), Streaming `SerenaMermaid` Diagrams, & Visual In-App `SerenaKnobs`/`PerfHUD` Overlay.**

### Explicit Non-Goals (Do Not Blindly Port)
- **`rune-psychoscript` (embedded JS/TS VM):** Serena's core thesis is pure Swift 6.4+ safety and ergonomics; do not maintain a custom JS engine unless a concrete sandboxed plugin use case requires it.
- **`rune-light` (2D radiance-cascades GI):** Impressive showcase tech, but far lower real-app ROI than OS dialogs, HarfBuzz bundling, font smoothing, and the 4× memory reduction (physical `LiquidGlass` refraction in Doc 16 captures the highest-value visual win).
- **`rune-register` (`linkme` linker magic):** Explicit Swift registration (`SceneRegistry`) avoids cross-platform linker fragility.

---

## 6. Post-Closure Summary & Empirical Results (Phases 38–41)

All four gap-closure phases from Section 5 have been implemented, independently audited (**Blockers: 0** across Phases 38–41), verified across macOS (`SERENA_REQUIRE_GPU=1`) and Linux `aarch64-swift-linux-musl` cross-compilation, and landed cleanly while preserving zero legacy Apple imports in Swift `Sources/`/`Examples/`, `.strictMemorySafety()`, `-warnings-as-errors`, and `0` steady-frame heap allocations:

- **Phase 38 (Phase A — Memory Overhaul, Cold Metal Startup, `CommitKind.remount`, `procwatch`, & `blamePixel`):**
  - Added 8-byte CoW `Cold<T>` boxing shrinking `NodeVisual` to **65 B** (`<= 80 B`) and `NodeDescriptor` to **240 B**, lazy `LayoutStore.explanations` (0 allocation until requested), 2-slot inline + lazy-overflow `MeasureCache` (`112 B`), `SharedGlyphInstances` deduplication, dense `PayloadTable`, `ProcessMetrics` (`physFootprintBytes`/`peakFootprintBytes`/`secureZero`), and `MemoryRegistry` (`unaccountedBytes()` leak gauge).
  - Added persistent atomic `MTLBinaryArchive` caching (`MetalBinaryArchiveCache` with Apple Silicon incremental fresh-archive rebuild) + `.metallib` loader (`MetalLibraryLoader` + `scripts/compile-metallib.sh`), virtual-scroll `CommitKind.remount` preserving offscreen focused `TextField` state, and deterministic `TiledRasterizer.blamePixel(x:y:)`.
  - **Empirical Release measurements (`serena-fw-bench`, Apple Silicon macOS):**
    - `B1_5k` (25,051 live nodes) `phys_footprint`: **`490.0 MiB` -> `195.95 MiB`** (**-60.0% / -294 MiB**, 2.5× lower).
    - `B3_1m` (1,000,000 variable-height rows) jump p50: **`0.993 ms` -> `0.691 ms`** (**-30.4% faster**) at `86.5 MiB` RSS.
    - `B6` (cold Metal first frame, 64 cards @ 2×) warm `MTLBinaryArchive`: **`40.1 ms` -> `36.9 ms`** (runtime MSL compilation without Xcode MetalToolchain; precompiled `.metallib` supported via `scripts/compile-metallib.sh`).
- **Phase 39 (Phase B — Native OS Shell Leaves & Guaranteed Complex-Script Typography):**
  - Added native file open/save/folder dialogs (`.fileImporter`/`.fileExporter`), native application menu bar & OS context menus (`.commands` / `CommandMenu`), file & text drag-out, actionable OS notifications with inline reply (with safe unbundled-CLI guard), window frame autosave & native fullscreen, scheme-safe `openURL`/`openPath`/`revealInFileManager`, and OS Keychain (`SecureCredentialStore`).
  - Added `hb_font_set_variations` variable-font HarfBuzz shaping, a pure-Swift OpenType `GSUB` + `GPOS` + `GDEF` shaping engine with UAX #9 Arabic contextual joining (`isol`/`init`/`medi`/`fina` + Lam-Alef) and UAX #29 grapheme/word/script segmentation (removing dependency on `libharfbuzz` for ligatures, GPOS kerning, marks, and Arabic on stock macOS/Windows), and CoreGraphics-matched `FontSmoothingMode` stem darkening + 5-tap FIR `LCDSubpixelFilter`.
- **Phase 40 (Phase C — Rich Image Codecs, HDR/EDR Metal, Security, Spellcheck, 56-Language Highlighter, Widgets, & `SerenaI18n`):**
  - Added progressive JPEG (`SOF2`), lossy WebP (`VP8` + `VP8X`/`ALPH`), animated GIF & APNG (`AnimatedImage`), ICC v2/v4 + Display P3/BT.2020 gamut conversion, and HDR/EDR `CAMetalLayer` (`.rgba16Float`, `kCGColorSpaceExtendedLinearSRGB`, `CAEDRMetadata`, EDR headroom queries).
  - Added zeroized `SecretString` + `InputBudget`, cross-platform `SpellChecker` (`NSSpellChecker` / `libhunspell` / Damerau-Levenshtein), a 56-case incremental line-state `CodeTokenizer` with `StepBudget`, pure-Swift developer widgets (`DatePicker`, `TimeField`, `ColorPicker`, `Combobox`, `NumberField`, `RangeSlider`, `ShortcutRecorder`, `LineChart`/`BarChart`/`AreaChart`/`Sparkline`, `ZoomPanView`, `DockWorkspace`), and zero-alloc CLDR `SerenaI18n` (`@Environment(\.i18n)`).
- **Phase 41 (Phase D — Diagnostics, Visual DevTools, Streaming `SerenaMermaid`, `SerenaMedia`, & Mobile/Web Hosts):**
  - Added `ProductionDiagnosticsRecorder` (64-bucket `RollingFrameHistogram`, bounded Codable incident ring, `onIdle` hooks, `0` steady-state allocs) + `PerfHUDOverlay` in `SerenaPerf`, and visual `KnobsHUDOverlay` (`⌃⌥⌘K`, search, presets, undo/redo, element picker) in `SerenaInspector`.
  - Added pure-Swift streaming `SerenaMermaid` supporting 10 diagram types integrated directly into `MarkdownView` (` ```mermaid ` blocks), `SerenaMedia` (WAV/AIFF, macOS `AVFoundation` C leaf, zero-alloc 16-band `AudioSpectrumAnalyzer` -> `LiveBars`, `MediaPlayer`, `AudioRecorder`, `DuplexVoiceSession`, `ThumbnailGenerator`, `VideoPlayerView`), and portable `MobileHostAdapter` (`iOS`/`Android`) + `WebHostAdapter` (`Wasm32`).
