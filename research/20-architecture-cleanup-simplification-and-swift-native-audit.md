# 20 — Full-Repository Architecture Cleanup, Simplification, & Swift-Native Audit

**Status:** Implemented locally; integration and hardware gates remain open. See the [execution record](#11-execution-record).
**Baseline Audited:** `vercel-labs/serena` (`03484c9`, Doc 19 Phase 49 complete), Swift `6.4.3`, `1,056` Swift files (`362,791` LOC across `36` source targets, `23` test targets, `8` example apps) + `16,595` LOC of C/ObjC (`38` `.h`/`.c`/`.m` files, incl. `6,582` LOC of MRC Objective-C/C stubs across `CSerenaMacDesktop` `5,926` LOC + `CSerenaMacScroll` `656` LOC)  
**Execution Sequencing:** Doc 19 Complete (`03484c9`) -> **Land Doc 20 (this cleanup)** -> Land Doc 21 (`0.1.0` Public Launch under `vercel-labs/serena` + `CHarfBuzzBin`) -> Land Doc 22 (`0.2.0` Live Hot Reload)  
**Goal:** Ruthlessly remove dead code, simulated/fake stubs, duplicated subsystems, **all Objective-C**, non-Swift repository baggage, inverted module boundaries, and God-objects before freezing the `0.1.0` public surface (Doc 21) and building `0.2.0` live hot reloading (Doc 22).

---

## 1. Executive Summary

Rapid execution across Phases 0–48 proved Serena's core thesis—a zero-legacy-Swift, multi-threaded GPU UI engine with 0-alloc steady frames and native agent verification—but accumulated substantial structural debt across four dimensions: **inverted module boundaries**, **parallel/duplicated subsystems**, **dead or deceptive placeholder drivers**, and **non-Swift repository baggage**.

### 1.1 Audit Scorecard

| Audit Dimension | Measured Baseline | Key Findings | Direct Reduction / Impact |
| --- | --- | --- | --- |
| **Memory Safety & Honesty (P0)** | `6,582` LOC MRC ObjC/C stubs + `~1,950` LOC Swift C-FFI glue; `48` `@unchecked Sendable` | Off-main-thread UAF in `shortcuts.m`/`tray.m`/`panel.m`; MRC `NSImage` leak in `tray.m`; 9/10 `.m` files lack `@try/@catch`; nested `NSRunLoop` spin in `serena_mac_webview.m:479-487`; Linux tray/shortcuts & Windows credential store silently fake success; `SerenaMedia` has 0 speaker output & 0 real mic driver | **0 `.m` files left** (`~7,000` LOC deleted by replacing MRC ObjC + C-FFI glue with `~1.5k` LOC of pure-Swift macOS leaf targets); eliminates all P0 crashes, leaks, and fake drivers |
| **Dead & Zero-Caller Code** | `~13,500+` LOC in `Sources/` | `SerenaMedia` (2.6k), `WaylandLayerShellHost*` (1.7k), `SerenaEdit/HTML*` (1.1k), `SpellChecker*` (0.8k), `MobileHostAdapter`/`WebHostAdapter` (1.1k), `EmbeddedVectorFont` (0.8k), `StagingPool` shadow machinery (0.75k), `PixelBlame` (0.6k), `KnobsHUDOverlay` (0.5k), `APNGDecoder`/`MipmapChain` (0.7k), `UnicodeSegmentation` (0.3k), `DynamicViewReloader` (0.36k), `PackageOptions+PluginRouting` (0.29k), 14/28 `SerenaKit` views | **~10,000–13,500 LOC** deleted outright (pre-1.0 rule) |
| **Duplicated Subsystems** | `~9,200+` LOC in `Sources/` | Two 3-lane desktop window loops (`DesktopWindowLoop` 3.3k vs stale `LiveWindowSession` 2.7k); 8 `SerenaKit` vs `SerenaUI` widget families; `SerenaGPU` vs `SerenaMetal` planners (1.2k); `ZlibInflater` copy-paste (0.33k); 11 `dlopen`/`LoadLibrary` loaders; 5 LRU caches; 5 file-I/O wrappers; 6 `Any*Style` boxes; 6 ObjC ring-buffer loops; `TokenPatch` vs `InspectorThemeOverrides`; `ContactStrip` & newline framing dupes | **~6,700–8,200 LOC** eliminated via single-source consolidation |
| **Inverted Boundaries** | `11` targets depend on `SerenaRef`; `12` Apple frameworks in `CSerenaMacDesktop`; `16` modules `@_exported` in `Serena` | Every production binary links the 6k-LOC CPU rasterizer (`SerenaRef`), `WebKit` (via `DesktopShellRuntime` + `CSerenaMacDesktop`), `AVFoundation`, `SerenaMermaid` (4k), `SerenaMedia` (2.6k), and `SerenaKit` (9.6k); `SerenaHost` depends on `SerenaRuntime` & `SerenaGPU` for 3 tiny structs; every downstream `Tests/` target builds 24.5k LOC of `SerenaTooling` (incl. 9.4k packagers & `_NIOFileSystem`) | **-22.9k LOC** off downstream test graphs; **-22k+ LOC** off default `import Serena` graph; zero unsolicited `WebKit`/`AVFoundation` linkage |
| **God-Objects (`+Extension` Slicing)** | Max file `548` LOC, yet 4 types span `4k–7.3k` LOC each | `SerenaAppHost` (18 files, 7,286 LOC, 62+ fields), `RenderPipeline` (14 files, 5,740 LOC, 47 fields), `AppSession` (12 files, 4,305 LOC, 49 fields + global `activeLayoutSession`), `StylePatch` + `EnvironmentValues` (4,339 LOC duplicating 16 typography fields), `StarterSymbolPack` (2,963 LOC generated Swift `switch`es) | Clean collaborator decomposition + C23 `#embed` binary symbol table (**-2,800 LOC**) |
| **State Machine Discipline (Invariant 5)** | Only `12` `StateMachine` conformances repo-wide (`3` dead) | **0** `StateMachine`s in `SerenaUI` (66k LOC), `SerenaTooling` (24.5k LOC), `SerenaInspector` (4.7k LOC), `SerenaRuntime` (14k LOC); `23` ad-hoc boolean/timestamp/lock clusters (incl. `WebView+Controller.AsyncBridgeState`); `ProgressView` uses 60 Hz `Task.sleep` polling | Ergonomic `StateMachine` refinement + migration of 15+ core interactive/async loops |
| **Swift 6.4+ & Ecosystem Hygiene** | `6,546` `public` vs `733` `package` decls; `225` libc imports; `1` underscored SPI (`_NIOFileSystem`) | Per-commit `Mirror(reflecting:)` in `State.swift:300`; per-lookup env rebuild in `SerenaConfiguration.current`; `1,486` LOC raw POSIX/Win32 sockets in `SingleInstanceHandoff`; `0` `Span`/`InlineArray` in `SerenaImage`; `75` `any FontFace` in `SerenaText`; `~2,200` LOC manual `[String: JSONValue]` instead of `Codable` | **55–65% reduction** in `public` API bloat; removes `_NIOFileSystem`; adopts `swift-system`/`Codable`/`Span`/`InlineArray` while keeping `Serena` umbrella 100% NIO-free |
| **Non-Swift Repo Baggage** | Rust `Cargo.lock` (`3,706` LOC), Python (`327` LOC), Perl (`95` LOC), dead shell scripts, `8` root example products | `Benchmarks/RuneBench` (Rust/Cargo), `Benchmarks/run.sh` (embedded Python), `.github/workflows/ci.yml` (95-line Perl guard), dead `scripts/fetch-webgpu.sh`, `scripts/compile-metallib.sh` regex-scraping Swift source, 2 colliding `SerenaBench` apps, 8 example executables polluting root `Package.swift` (pulling `NIOHTTP1`) | 100% Swift repository; moves **10,642 LOC** of `Examples/` out of root manifest; enforces import policy on macOS/Linux/Windows via `swift test` |

### 1.2 Why Land Doc 20 First (`19 -> 20 -> 21 -> 22`)

1. **Protects Doc 21 (`0.1.0` Public Launch under `vercel-labs/serena`):** Going public freezes external expectations around `Package.swift` products, `public` symbols in DocC, linked system frameworks, and truthful documentation. Fixing the ObjC MRC UAFs, silent fake-success OS drivers, `_NIOFileSystem` SPI dependency, Rust/Python/Perl baggage, and 6,546-symbol `public` surface *before* tagging `0.1.0` prevents immediate post-launch breaking changes—and landing Doc 21 directly after Doc 20 lets `D2` (`CHarfBuzzBin.artifactbundle.zip`) ship cleanly inside Doc 21's self-hosted `publish-binary-deps.yml` without churning the retiring `swift-cloud/serena-deps` repo.
2. **Unblocks Doc 22 (`0.2.0` Live Hot Reloading):** Deferring `serena dev --hot` to `0.2.0` lets `0.1.0` ship with rock-solid `serena dev` (native file watcher + instant `tokens.json` reload + `DevLoopMachine` rebuild/restart + auto-reconnecting MCP), while ensuring Doc 22 builds against **one** unified `SerenaDesktop` window loop, a **slim** `Serena` umbrella (making shared dev `libSerena.dylib` linking 2–3× faster), a single `@safe DynamicLibrary` leaf, cached `@State` binding, and `Macros/Package.swift`.

### 1.3 What Is Working Well (Patterns to Preserve)

Not everything is broken—several subsystems set the bar that the rest of the repository should converge toward:
- **`SerenaLayout` (`25` files, `8,835` LOC):** Cleanest module in the repo—zero C OS imports, zero `any` existentials, zero `@unchecked Sendable`, genuine zero-ARC `UniqueArray` arenas and 4-slot `InlineArray` `MeasureCacheRing`.
- **`SDL3EventRouter` (`Sources/SerenaHost/SDL3EventRouter.swift`):** Lock-safe, bounded ring-inbox with sticky `.quit`/`.windowCloseRequested` overflow preservation.
- **Compiler & test rigor:** Universal Swift 6 mode, `.strictMemorySafety()`, `.treatAllWarnings(as: .error)`, all six Swift 6.4 upcoming features, exclusive `Swift Testing` usage, and `SerenaGPU`'s SE-0386 `package` visibility discipline (`257` `package` vs `100` `public`).

---

## 2. Critical Safety, Correctness, & Honesty Defects (P0)

These defects represent real crash hazards, memory leaks, hot-path regressions, or production code that silently lies about behavior. Every item in §2 is P0 regardless of broader refactoring choices.

### 2.1 Objective-C MRC Memory Safety & C-ABI Hazards (`CSerenaMacDesktop` + `CSerenaMacScroll` -> Replace with Pure Swift)

SwiftPM compiles `Sources/CSerenaMacDesktop/` (`17` files, `5,926` LOC) and `Sources/CSerenaMacScroll/` (`3` files, `656` LOC) **without `-fobjc-arc`** (`Package.swift:378-408`), making every `#if !__has_feature(objc_arc)` Manual Reference Counting (MRC) branch the live compiled code. Direct inspection of all `11` `.m` files confirms **zero method swizzling, zero `objc_msgSend`, and zero private ObjC SPIs**—even `NSGlassEffectView` and `NSWindow.displayLink` are first-class typed Swift APIs on macOS 27.

Rather than patching MRC bugs and maintaining `6,582` LOC of ObjC/C stubs plus `~1,950` LOC of Swift `Unsafe*Pointer` C-FFI marshalling (`CStringArena`, `NativeHandleLease`, `MacWakeCallbackBox`, `MacWebViewDriver`), **Serena eliminates 100% of Objective-C from the repository** by rewriting the surviving macOS OS-shell glue in pure Swift 6.4 inside capability-scoped macOS-only Swift leaf targets (following the exact `SerenaMetal` precedent established in Doc 10; see §3.1 Inversion 4). Every defect below disappears at compile time under Swift ARC, `@MainActor`, `Mutex`, and `Sendable`:

| # | Defect in Current MRC ObjC | Exact Evidence | How Pure-Swift Leaf Rewrite Eliminates It |
| --- | --- | --- | --- |
| **S1** | **Off-main-thread `destroy` causes guaranteed UAF** | `serena_mac_shortcuts.m:504-508`, `serena_mac_tray.m:324-329`, `serena_mac_panel.m:431-434` (`if (!handle \|\| ![NSThread isMainThread]) return;`) paired with `MacDesktopServicesBridge.swift:155-160` releasing `Unmanaged<MacWakeCallbackBox>` unconditionally | Swift ARC + `@safe` Thread-0 trampoline (`pthread_main_np() != 0` -> `MainActor.assumeIsolated`, else `CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopCommonModes, ...)` + `CFRunLoopWakeUp` for fire-and-forget teardown; never `Task { @MainActor in ... }` while Thread 0 is parked in `MainThreadAwaiter` or after `SDL_WaitEventTimeout` exits) |
| **S2** | **Missing wake-callback quiescing barrier** | `serena_mac_shortcuts.m:136-139`, `serena_mac_tray.m:43-46` unlock `st->mutex` and invoke `wake(wakeCtx)` with zero `activeWakeCallbacks` counter/condvar (unlike `serena_mac_shell.m:182-190`) | Native Swift `Mutex` + `@Sendable () -> Void` closures (ARC keeps closure state alive automatically; zero `pthread_cond_t` quiesce boilerplate) |
| **S3** | **MRC `NSImage` memory leak on every RGBA tray update** | `serena_mac_tray.m:158-162` returns `+1` retained `[[NSImage alloc] initWithSize:...]` and `serena_mac_tray.m:190-193` passes it to `[button setImage:img]` without `serena_drop_local(img)` | Swift ARC manages `NSImage` / `NSBitmapImageRep` automatically with zero manual `retain`/`release` |
| **S4** | **Uncaught `NSException` unwinding across C ABI** | 9 of 10 `.m` files in `CSerenaMacDesktop` (incl. untyped KVC `[backdrop setValue:@(safeR) forKey:@"cornerRadius"]` at `serena_mac_panel.m:484`, `UNUserNotificationCenter`, `WKWebView`) and `serena_mac_scroll.m` have zero `@try/@catch` | Direct typed macOS 27 Swift APIs (`NSGlassEffectView.cornerRadius`—verified via `swiftc -typecheck` under `coreSwiftSettings`; zero `NSClassFromString`, zero KVC, zero C-ABI boundary) |
| **S5** | **MRC unretained `targetWindow` dangling pointer** | `serena_mac_panel.m:42,175-181` stores raw unretained `NSWindow *targetWindow` under MRC and sends `[win setIgnoresMouseEvents:]` outside `st->mutex` | Swift `weak var targetWindow: NSWindow?` with safe optional binding |
| **S6** | **Phase 49 `serena_mac_webview.m` nested runloop spin & MRC/WebKit bloat** | `serena_mac_webview.m:479-502` spins `[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode ...]` synchronously on Thread 0 (or blocks `NSCondition` up to 15 s off-main) during snapshot capture, compiles under MRC without `@try/@catch`, and lives inside `CSerenaMacDesktop` (forcing `WebKit` linkage on every macOS app; note `03484c9` already fixed atomic `b->destroyed` & off-main `CFRunLoopPerformBlock` teardown) | Change `NativeSurfaceDriver.captureSnapshot` (`Sources/SerenaHost/NativeSurface.swift:165-169`) to `async` across all 4 drivers (`MacWebViewDriver`, `LinuxWebKitGTKDriver`, `Win32WebViewDriver`, `HeadlessWebViewDriver`), calling `await webView.takeSnapshot(configuration:)` in opt-in `SerenaMacWebView` with `Mutex`-isolated state (zero nested runloop spinning, zero unsolicited `WebKit` linkage) |
| **S7** | **Deprecated `CVDisplayLink` + extra OS thread** | `serena_mac_displaylink.m:17-18,127-147` silences `-Wdeprecated-declarations` to use `CVDisplayLink` (deprecated macOS 14) on a `.macOS("27.0")` package (`Package.swift:76`), spawning an extra pipe + `pthread` | Per-window Thread-0 `NSWindow.displayLink(target:selector:)` attached in `.common` RunLoop mode once a window attaches (start/stop marshalled from `@RenderActor` via `CFRunLoopPerformBlock` + `CFRunLoopWakeUp`; timer fallback when windowless or on headless CI). Spike-verify live-resize & menu-tracking cadence in `SerenaSpikeTests` per Invariant 7 (retaining pure-Swift `CoreVideo` `CVDisplayLink` only if `.common`-mode `CADisplayLink` drops frames during modal tracking). |

### 2.2 Deceptive Production Drivers Faking Success

Production factories must **never** return fake success (`true`, `.delivered`, volatile in-memory storage) when an OS integration is unimplemented.

| Component | Exact Evidence | Deceptive Behavior | Concrete Fix |
| --- | --- | --- | --- |
| **`LinuxSystemTrayDriver`** | `Sources/SerenaHost/SystemTray.swift:433-461` | Checks `getenv("DBUS_SESSION_BUS_ADDRESS") != nil`, stores spec in a Swift `Mutex` dict, returns `true`; `drainEvents()` unconditionally returns `[]`; **zero D-Bus calls** | Replace with `UnsupportedSystemTrayDriver` returning `false` until real `org.kde.StatusNotifierWatcher` D-Bus integration exists |
| **`LinuxGlobalShortcutDriver`** | `Sources/SerenaHost/GlobalShortcutDrivers.swift:254-315` | `dlopen("libX11.so.6")` + `dlsym("XGrabKey")` then immediately `dlclose`; `registerChord` inserts into a dict and returns `true`; `drainNativeEvents()` returns `[]` | Replace with `UnsupportedGlobalShortcutDriver` returning `false` until real X11/XDG GlobalShortcuts portal integration exists |
| **Windows Default Factories** | `SystemTray.swift:102-104`, `GlobalShortcutDrivers.swift:35-37`, `OSNotifications.swift:109-111`, `KeychainStore.swift:86-88` | Return `MockSystemTrayDriver()`, `MockGlobalShortcutDriver()` (ignoring unused `Win32OverlaySupport.swift:171-192`!), `MockOSNotificationDriver()`, and **`InMemoryCredentialStore()`** (silently losing passwords on exit!) | Return explicit `.unsupported` / `.unavailable` drivers on unimplemented platforms; wire `Win32OverlaySupport` or delete it; keep `Mock*` strictly for tests |
| **`SerenaMedia`** | `Sources/SerenaMedia/MediaPlayer.swift:299-342`, `AudioRecorder.swift:20-109`, `VideoPlayerView.swift:30-54`, `serena_mac_media.m:13,44-95,316-370` | **Zero speaker output** on any OS; **zero real mic driver** (`MockAudioInputDriver` is the only conformance); `VideoPlayerView` never schedules `advance(by:)` so Play freezes on frame 0; macOS `VideoPlayerView.body` blocks `@UIActor` on `NSCondition` up to 10 s recreating `AVURLAsset` + `AVAssetReader` per frame; non-macOS draws a procedural gradient bar | **Locked (`D1`):** Delete `SerenaMedia` + `serena_mac_media.m` outright until real cross-platform audio output, mic capture, and async video playback are built |

### 2.3 Hot-Path Runtime, Concurrency, & Correctness Bugs

1. **Per-frame shadow CPU work in `SerenaGPUBackend.prepareFrame` (`Sources/SerenaGPU/WebGPUBackend.swift:451-498`):**
   Every live frame `memcpy`s `GlobalsUniform` + all `N` 128-byte `GPUInstance`s into `StagingPool`, flushes `[StagedCopy]`, allocates `Dictionary`/`Set`/`[GPUDrawCall]`/`[GPULayerPass]`/`[GPUBindGroupDescriptor]` (`WebGPUBackend+PassEncoding.swift:191-425`), stores them in `lastFramePlan`, and immediately retires the staging chunk (`WebGPUBackend.swift:405`). **Neither `WebGPURenderer` nor `MetalRenderer` ever reads `stagingPool`, `stagedCopies`, `bindGroups`, `layerPasses`, or `drawCalls`**—both upload directly from `Span<GPUInstance>` and re-derive pass ranges. Deleting this dead Phase-2 theater saves **~750 LOC**, a full-scene `memcpy`, and 5+ heap allocations on every render frame.
2. **`Mirror(reflecting:)` on every composite view commit (`Sources/SerenaUI/State.swift:298-317`):**
   `LoweringSession.bindCompositeState` runs `Mirror(reflecting: value)` and boxes every stored property into `Any` on **every commit** of every composite `View` whose `MemoryLayout<T>.size > 0`—even views holding zero `@State`/`@FocusState` properties. Cache per-type (`ObjectIdentifier(T.self)`) bindable-property presence (or field extractors) once per `View` type so 95%+ of composite views skip reflection completely.
3. **Indeterminate `ProgressView` spins a 60 Hz `Task.sleep` polling task (`Sources/SerenaUI/Controls+ProgressView.swift:375-415`):**
   `IndeterminateLiveDrivers` launches an infinite `@concurrent` `while !Task.isCancelled { try await Task.sleep(for: .milliseconds(16)) }` loop—violating Serena's zero-polling 120 Hz `@RenderActor` motion architecture even though `StylePatchStorage.loopSpecs` (`StylePatch+Storage.swift:24`) already drives `LoopTrack` natively on `@RenderActor`. Replace with `LoopSpec` and delete `IndeterminateLiveDrivers`.
4. **`SerenaConfiguration.current` rebuilds & sorts the full environment on every lookup (`Sources/SerenaCore/SerenaConfiguration.swift:24-26,146-182`):**
   Every read constructs a new `NormalizedEnvironmentProvider(environment: ProcessInfo.processInfo.environment)`, sorting all environment keys and executing 3 normalization passes. Meanwhile, `SerenaMetal/MetalContext.swift:313` bypasses `SerenaConfiguration` with raw `ProcessInfo.processInfo.environment` (breaking `SerenaConfiguration.withValues` in tests). Cache the default provider or do direct O(1) lookup, and route `SerenaMetal` through `SerenaConfiguration`.
5. **Unbounded memory leaks in `TextSystem` (`Sources/SerenaText/TextSystem.swift:130-131,181,190,193,302-333`):**
   - When any variable font is registered, `FontResolveKey` keys on `fontSize.bitPattern` + `variationCoords` and stores every instantiated `SFNTFontFace` permanently in both `resolvedFontsCache` and `facesByID` with **zero eviction** (animating a variable axis leaks indefinitely).
   - `compiledOutlines`, `outlineStore`, and `packedOutlineStore` grow without bound for the lifetime of `TextSystem`.
   - `BuiltInIcon`'s `IconRasterCache` (`Sources/SerenaUI/BuiltInIcon.swift:226-271`) is also an unbounded `Mutex<Dictionary>` (eliminated when `BuiltInIcon` is deleted).
6. **Concurrency soundness hole in `EnvironmentObjectBox` (`Sources/SerenaUI/EnvironmentValues+Objects.swift:46-54`):**
   `EnvironmentObjectBox: @unchecked Sendable` wraps an arbitrary `let object: AnyObject`, allowing non-`Sendable` `@Observable` instances to cross actor boundaries inside `EnvironmentValues: Sendable`. Split a `Sendable` `EnvironmentSnapshot` (for cross-actor window config) from an `@AppActor`-isolated `EnvironmentValues`, eliminating `EnvironmentObjectBox: @unchecked Sendable`, `EnvironmentValues.Storage: @unchecked Sendable`, and the per-read `Mutex` in `EnvironmentAccessRecorder` (`State.swift:8-81`).
7. **Torn `(value, version)` atomics in `Live<T>` (`Sources/SerenaCore/Live.swift:135-136,223-227`):**
   `storage: Atomic<WordPair>` and `generation: Atomic<UInt64>` are separate atomics, so concurrent readers can observe a new value with an old version or vice-versa. Clarify monotonic dirty-hint semantics (or seqlock-bump) and deduplicate the 3× copy-pasted wake-observer machinery across `Live<T>`, `LiveUniforms`, and `LiveBars`.
8. **Silent mixed-language formatting bug & missing features in `SerenaI18n` (`Sources/SerenaI18n/Formatters+RelativeTime.swift:43-135`):**
   `directionPattern` supports 12 languages, but `localizedUnit` only implements 7 and falls back to English—emitting `"3 days fa"` (Italian), `"há 3 days"` (Portuguese), `"3 days geleden"` (Dutch), `"3 days 전"` (Korean), and `"قبل 3 days"` (Arabic). `LocaleID.systemLocale()` (`LocaleID.swift:193-210`) only checks POSIX `LC_*`/`LANG` env vars (always `.enUS` in macOS Finder `.app` launches and Windows), and `Serena.md:39` claims date formatting that does not exist.
9. **Factual documentation drift:**
   - `README.md:132,213`, `PackagingAndDistribution.md:99`, and `docs/building-and-packaging.md:581` claim `.rpm` uses a "pure-Swift encoder", whereas `AppPackager+LinuxFormats.swift:227-233` shells out to `rpmbuild -bb`.
   - `Serena.docc/Architecture.md:69` claims modal, drag, press, hover, and timed UI interactions run through `StateMachine`, whereas `SerenaUI` defines zero `StateMachine`s and `HoverDelayMachine`/`PressRepeatMachine` have zero production callers.
   - `Serena.docc/Serena.md:20` calls `Serena` the "slim core UI umbrella" while re-exporting all 16 modules (including `SerenaMermaid`, `SerenaMedia`, `SerenaGPU`, `SerenaHost`, `SerenaKit`).

---

## 3. Architectural Boundary Crossings & Target Graph Redesign

Auditing `Package.swift` and the full cross-module `import` matrix exposed **six structural boundary violations** where low-level layers depend upward, optional domains pollute core targets, or unrelated lifecycles are fused into monoliths.

### 3.1 Five Structural Dependency Inversions

#### Inversion 1: Eleven Targets Depend on `SerenaRef` (the 6,023-LOC CPU Software Rasterizer)
`Package.swift:186,244,256,261,271,450,470,489` links `SerenaRef` (`TiledRasterizer`, `UberSDF`, `EffectEvaluator`, `BlurFilters`, `PixelBlame`) into `SerenaMetal`, `SerenaGPU`, `SerenaText`, `SerenaImage`, `SerenaRuntime`, `SerenaUI`, `SerenaMedia`, and `SerenaKit` (**87 `import SerenaRef` sites**), plus `Sources/SerenaTooling/ProjectScaffolder.swift:2` accidentally executes **`@_exported public import SerenaRef`**!

- **Actual symbols imported:** `SerenaUI`/`SerenaKit`/`SerenaMedia` import **only `RGBA8Framebuffer`**. `SerenaMetal`/`SerenaImage`/`SerenaText` import **zero rasterizer functions**—only `RGBA8Framebuffer`, `LinearFramebuffer`, `PixelRect`, `GlyphPage`, `ImagePage`, `WindfoilOutlineStore`, `QuadraticOutlinePiece`, and `PNGCodec` (plus one misplaced 3-line helper `TextSystem.installResources(into: inout SerenaRefBackend)` at `Sources/SerenaText/TextSystem+Emission.swift:301` and one static helper `UberSDF.packFade` at `Sources/SerenaRuntime/RenderPipeline+Media.swift:26`).
- **First-principles fix:** Promote `SerenaRender` (currently 2 files / 586 LOC) to own the shared pixel, atlas, outline, fade, and PNG/DEFLATE ABI types (`RGBA8Framebuffer`, `LinearFramebuffer`, `PixelRect`, `PixelDiff`, `GlyphPage`, `ImagePage`, `AtlasDirtyRect`, `WindfoilOutlineStore`, `QuadraticOutlinePiece`, `GPUInstance.packFade`, plus `DeflateCodec` + `PNGCodec`—~980 LOC needing only `RGBA8Framebuffer`, so `SerenaText`, `SerenaImage`, `SerenaRuntime`, `SerenaTesting`, `SerenaInspector`, and `SerenaCLIKit` all share PNG/DEFLATE directly via `SerenaRender` with zero `SerenaText -> SerenaImage` bloat!). **Remove `SerenaRef` from all non-GPU production targets** (`SerenaMetal`, `SerenaText`, `SerenaImage`, `SerenaRuntime`, `SerenaUI`, `SerenaCode`, `SerenaMarkdown`), leaving `SerenaRef` strictly as an opt-in CPU fallback/test oracle consumed only by `SerenaGPU` and `SerenaTesting`.

#### Inversion 2: `SerenaHost` Depends Upward on `SerenaRuntime` & `SerenaGPU`
In `Package.swift:428-429`, the OS windowing/host layer (`SerenaHost`) depends on `SerenaRuntime` and `SerenaGPU`—inverting the entire engine stack—for **literally three tiny value structs**:
1. `SerenaHost -> SerenaRuntime`: Imported in **1 file** (`Sources/SerenaHost/InteractionMachines.swift:2`) solely for `NodeID` (a `UInt64` wrapper), where 3 of 4 machines are dead and `DragMachine` belongs in `SerenaUI`.
2. `SerenaHost -> SerenaGPU`: Across all `20` `SerenaHost` files importing `SerenaGPU` (including WIP Phase 49 `NativeSurface.swift` / `*WebViewDriver.swift`), **zero GPU APIs are called**—every reference is to `NativeSurfaceHandle` and `NativeSurfaceDescriptor` (`Sources/SerenaGPU/WebGPUSurface.swift:11,33`), which are pure OS window-handle descriptors (`NSView`/`CAMetalLayer`/`wl_surface`/`HWND`).
- **First-principles fix:** Move `NodeID`, `NativeSurfaceHandle`, and `NativeSurfaceDescriptor` into `SerenaCore`, and move `DragMachine` into `SerenaUI`. Also move the 4 Linux `Subprocess`-backed desktop shell drivers (`FileDialog+Drivers`, `KeychainStore`, `OSDesktopServices`, `OSNotifications`) and default OS-shell factories out of `SerenaHost` into `SerenaDesktop` (leaving `SerenaHost` with pure protocols + deterministic mock/unsupported defaults). **`SerenaHost` drops `SerenaRuntime`, `SerenaGPU`, and `Subprocess` completely.**

#### Inversion 3: `SerenaGPU -> SerenaMetal` Forces 1,213 LOC of Mirrored Types & Per-Frame Allocations
Because `SerenaGPU` depends on `SerenaMetal` (`Package.swift:235`), `SerenaMetal` cannot reference `LayerPlanner`, `DamagePlanner`, `PinnedSpanPlanner`, `GPUClock`, `GPUHardwareRenderer`, or `GPUSubmitTimings` from `SerenaGPU`. As a result:
- `Sources/SerenaMetal/MetalTypes.swift` (`405` LOC) mirrors `SerenaGPU`'s planning/status types 1:1.
- `Sources/SerenaMetal/MetalBounds.swift` (`363` LOC) copy-pastes `GPUClock`, `PinnedSpanPlanner`, `DamagePlanner.cullInstances`, and `LayerPlanner` bounds math.
- `Sources/SerenaGPU/MetalBackendBridge.swift` (`445` LOC) translates every type back and forth per frame, heap-allocating `[MetalLayerScope]` (`:314-361`) on every frame with isolated layers.
- `WebGPURenderer*.swift` (`2,825` LOC) and `MetalRenderer*.swift` (`1,982` LOC) duplicate identical layer-scope pass traversal, dual-filter blur chains, effect backdrop capture, and partial-damage scissor loops.
- **First-principles fix:** Move backend-agnostic GPU planners & renderer contracts (`LayerPlanner`, `DamagePlanner`, `PinnedSpanPlanner`, `GPUClock`, `GPUHardwareRenderer`, `RenderPipelineBackend`, `SurfacePresentMode`, `SurfaceFrameStatus`, `GPUSubmitTimings`) into `SerenaRender`. Both `SerenaMetal` and `SerenaGPU` conform directly—deleting **~1,000+ LOC** and zeroing out per-frame bridge allocations—and `SerenaRuntime.RenderPipeline` accepts `any RenderPipelineBackend` (1 call per frame), completely decoupling both `SerenaRuntime` and `SerenaUI` from `SerenaGPU` and `SerenaRef`!

#### Inversion 4: `CSerenaMacDesktop` 12-Framework ObjC Kitchen Sink & Orphaned `CSerenaMacScroll` -> Zero Objective-C via Isolated Pure-Swift macOS Leaf Targets
`Sources/CSerenaMacDesktop/` (`17` files, `5,926` LOC) and `Sources/CSerenaMacScroll/` (`3` files, `656` LOC) accumulated **`6,582` LOC of MRC Objective-C, C headers, and non-macOS `*_stub.c` files** plus **`~1,950` LOC of Swift C-FFI pointer glue** (`CStringArena`, `NativeHandleLease`, `MacWakeCallbackBox`, `MacWebViewDriver`) purely to work around the literal CI grep banning Apple imports in `*.swift`—yet it still linked **12 Apple frameworks** (`AppKit`, `AVFoundation`, `Carbon`, `CoreGraphics`, `CoreMedia`, `CoreVideo`, `Foundation`, `QuartzCore`, `Security`, `UniformTypeIdentifiers`, `UserNotifications`, `WebKit`) into `SerenaHost`, `SerenaMetal`, `SerenaMedia`, and every macOS binary:
- `SerenaMetal` (`Package.swift:188`) already bridges `CAMetalLayer` in pure Swift (`MetalLayerBridge.swift:66-75`) yet pulled the entire 5,926-LOC ObjC target solely for 3 lines of `CGColorSpace`/`EDRMetadata` configuration in `serena_mac_hdr_spell.m:47-133`.
- `CSerenaMacScroll` (`656` LOC) duplicated `serena_mac_objc_internal.h` verbatim while scattering `NSWindow` chrome across `scroll.m`, `panel.m`, and `shell.m`.
- `Sources/CSerenaMacDesktop/serena_mac_webview.m` (`547` LOC) + `MacWebViewDriver.swift` (`447` LOC) + `DesktopShellRuntime.swift:19,49` (`WebViewDriverFactory.makeLiveDefault()`) unconditionally instantiate `MacWebViewDriver` and force `WebKit` linkage into every macOS app.
- Note on Linux/Windows WebView drivers (`03484c9`): `LinuxWebKitGTKDriver.swift` (`174` LOC) and `Win32WebViewDriver.swift` (`171` LOC) are honest probe-only unavailable drivers (throwing `.unavailable(...)` on `createWebView`, unlike `LinuxSystemTrayDriver`), but add 2 more hand-rolled `dlopen`/`LoadLibraryExW` implementations (`11` copies repo-wide) and belong inside opt-in `SerenaWebView` using `SerenaCore.DynamicLibrary`.

**First-principles fix (extending the `SerenaMetal` pure-Swift leaf precedent from Doc 10 with strictly acyclic SPI ownership):**
Delete `CSerenaMacDesktop` and `CSerenaMacScroll` completely (**0 `.m` files, 0 `*_stub.c` files, 0 `cserena_mac_*.h` headers**), delete dead `serena_mac_media.m` + `NSSpellChecker`, place tiny pure-Swift OS-leaf SPI protocols (including generic `NativeSurfaceDriver`/`NativeSurfacePlacement`/`NativeSurfaceSnapshot`) in **`SerenaHostSPI`** (below both `SerenaHost` and the macOS Swift leaves so the graph `SerenaHost -> SerenaMacWindow? -> SerenaHostSPI` is strictly acyclic), and replace the surviving macOS OS-shell glue with **`~1,400–1,600` LOC of pure Swift 6.4**:
- **`SerenaMetal` (existing Apple GPU leaf):** Add `caLayer.colorspace` / `wantsExtendedDynamicRangeContent` / `edrMetadata` directly in `MetalLayerBridge.swift` (~35 LOC, `Metal` + `QuartzCore` + `CoreGraphics` for `CGColorSpace` only; zero `AppKit`, zero `WebKit`, zero `AVFoundation`). Move `queryEDRHeadroom()` off `MetalSurface` into `SerenaHost`/`SerenaMacWindow` (`DisplayEnvironmentInfo`) and update `Phase40MetalHDREDRTests.swift:38`.
- **`SerenaMacWindow` (`#if os(macOS)`, ~400 LOC, depends on `SerenaHostSPI`):** Scroll-phase `NSEvent` monitor, `NSWindow` titlebar/safe-area/live-resize + autosave/fullscreen (`setWindowFrameAutosaveName`, `toggleWindowFullScreen`, `isWindowFullScreen`), `NSPanel`/`NSGlassEffectView`/`NSVisualEffectView`, per-window `.common`-mode `NSWindow.displayLink`, and `NSScreen` EDR headroom query (`AppKit`, `QuartzCore` only).
- **`SerenaMacShell` (`#if os(macOS)`, ~900 LOC, depends on `SerenaHostSPI`, wired in `SerenaDesktop`):** `NSOpenPanel`/`NSSavePanel`, `NSMenu`, `NSStatusBar` tray, `Carbon.HIToolbox.RegisterEventHotKey`, `UNUserNotificationCenter`, Keychain `SecItem*`, `NSWorkspace.open`/`activateFileViewerSelecting`, and `NSAppleEventManager` `kAEGetURL` (`AppKit`, `Carbon.HIToolbox`, `Security`, `UniformTypeIdentifiers`, `UserNotifications`).
- **`SerenaWebView` + `SerenaMacWebView` (strictly opt-in):** Keep generic `NativeSurfaceView` / `NativeSurfaceRepresentable` / `NativeSurfaceReconciler` / `AppHost+NativeSurfaces` in `SerenaUI`, while moving all `WebView*` types (`WebView`, `WebViewController`, `WebViewDriver`, `WebViewHostValidator`, `HeadlessWebViewDriver`, `LinuxWebKitGTKDriver`, `Win32WebViewDriver`, `@Environment(\.webViewDriver)`, `.onScriptMessage` — `2,304` LOC) into opt-in `SerenaWebView` backed by macOS-only `SerenaMacWebView` (~200 LOC pure Swift `WKWebView` + async `await webView.takeSnapshot(configuration:)`; `AppKit` + `WebKit` only). Remove `webViewDriver` from `DesktopShellRuntime.swift:19,49,56`, `SerenaAppHost.start`, and `HeadlessSession.init` (`SerenaWebView` resolves its platform default lazily in `WebViewDriverKey.defaultValue`, overridden in tests via `.webViewDriver(HeadlessWebViewDriver())`) so apps never importing `SerenaWebView` compile zero WebView code and link zero `WebKit`.

**Strict Invariant 1 enforcement (stronger than before):**
- Every cross-platform module (`SerenaCore`, `SerenaRender`, `SerenaHostSPI`, `SerenaRef`, `SerenaLayout`, `SerenaMotion`, `SerenaGPU`, `SerenaText`, `SerenaImage`, `SerenaRuntime`, `SerenaA11y`, `SerenaEdit`, `SerenaHost`, `SerenaUI`, `SerenaDesktop`, `SerenaCode`, `SerenaMarkdown`, `SerenaMermaid`, `SerenaI18n`, `SerenaTesting`, `SerenaInspector`, `SerenaAppTooling`, `SerenaCLIKit`, and all `Examples/`) remains **100% free of Apple framework imports**—enforced across macOS, Linux, and Windows by our pure-Swift `Swift Testing` import-policy audit (landed in Phase B).
- Even inside the 4 macOS-only Swift leaves, **`SwiftUI`, `UIKit`, `CoreText`, `Combine`, and `Dispatch` remain strictly forbidden** (use Swift Concurrency + the `@safe` `pthread_main_np`/`CFRunLoopPerformBlock` Thread-0 trampoline + `Mutex`), **zero Apple types may ever appear in `public` or `package` signatures** (every leaf implements pure-Swift protocols defined in `SerenaHostSPI`), and every target is gated with `.when(platforms: [.macOS])` in `Package.swift` + `#if os(macOS) && canImport(...)` so Linux/Windows/Wasm builds stay 100% pure Swift with zero C stub files.
- **Net savings:** Deletes **`~8,100` LOC** of MRC ObjC, C stubs, C headers, and Swift C-FFI marshalling and replaces it with **`~1,500` LOC** of ARC-safe Swift (`-6,500` LOC net, ~150+ fewer `Unsafe*Pointer` sites in `SerenaHost`).

#### Inversion 5: Bloated `Serena` Umbrella, `SerenaKit -> SerenaMermaid`, & `SerenaUI -> SerenaI18n`
- `Sources/Serena/Serena.swift:1-16` blindly executes `@_exported public import` on **all 16 modules**, dumping `6,546` `public` declarations (internal engine types like `SFNTParser`, `SDL3WindowHost`, `AccessKitAdapter`, `MermaidParser`, `AudioRecorder`, `SyntaxPalette`) into every app's global scope and forcing every app to compile `SerenaMermaid` (`4,043` LOC), `SerenaMedia` (`2,637` LOC), `SerenaI18n` (`2,024` LOC), and `SerenaKit` (`9,625` LOC incl. `3,235` LOC of 56-language syntax highlighters).
- `Sources/SerenaKit/MarkdownView.swift:89-95` (**7 lines**) is the sole reason `SerenaKit` depends on `SerenaMermaid` (`4,043` LOC). Injecting a `codeBlockRenderer` closure/environment hook severs `SerenaMarkdown -> SerenaMermaid` instantly.
- `Sources/SerenaUI/I18nEnvironment.swift:2,20-74` is the sole reason `SerenaUI` depends on `SerenaI18n` (`Package.swift:446`). Moving `I18nEnvironment.swift` into `SerenaI18n` and rewriting `View.locale(_:)` / `View.i18n(_:)` on top of public `EnvironmentKey` + `View.environment` / `transformEnvironment` (zero `internal` `LoweringSession` access) cleanly flips the edge to `SerenaI18n -> [SerenaCore, SerenaUI]`.
- `Package.swift:481-499` lists **3 completely unimported** dependencies on `SerenaKit` (`SerenaI18n`, `SerenaRender`, `SerenaEdit`) and **1 unimported** dependency on `SerenaMedia` (`SerenaImage` at `Package.swift:471`).
- **First-principles fix:** Slim `Serena` to export only the app-facing UI contract (`SerenaCore`, `SerenaUI`, `SerenaDesktop`, and curated `SerenaLayout`/`SerenaMotion` value types). Keep `SerenaCode`, `SerenaMarkdown`, `SerenaMermaid`, `SerenaI18n`, `SerenaWebView`, and low-level engine layers (`SerenaGPU`, `SerenaHost`, `SerenaRuntime`, `SerenaText`, `SerenaImage`, `SerenaA11y`, `SerenaEdit`) as explicit opt-in imports.

### 3.2 `SerenaTooling` Kitchen-Sink Decomposition & Unified Desktop Window Loop

`Sources/SerenaTooling/` (`67` files, `24,489` LOC) conflates five unrelated lifecycles:

| Subsystem Inside `SerenaTooling` | Files | LOC | % | True Consumer |
| --- | ---: | ---: | ---: | --- |
| Packaging (`AppPackager*`, `PackageArtifacts*`, `PackageOptions*`, `IconSynthesizer*`, `AppManifest`, `PureArchiveEncoder`, `DynamicDependencyAudit`) | 25 | 9,403 | 38.4% | `serena-cli` ONLY |
| `MCPBridge*` | 7 | 2,631 | 10.7% | `serena-cli` ONLY |
| `LiveWindowSession*` (stale fork of `DesktopWindowLoop*`) | 5 | 2,567 | 10.5% | **DELETE** |
| `AppRunner*` / `ToolingApp` / `CLIArgs` / `LaunchOptions` | 8 | 2,291 | 9.4% | `ToolingApp` binaries |
| `DevRunner*` + `NativeFileWatcher*` | 9 | 3,224 | 13.2% | `serena-cli` ONLY |
| `ProjectScaffolder*` | 5 | 1,672 | 6.8% | `serena-cli` ONLY |
| Headless Testing (`HeadlessSession`, `ScriptReplay`, `TokenPatch`, `VideoRecorder`, `ContactStrip`, `FileIO`, `HotReloadHost`, `MotionAuditReport`) | 8 | 2,701 | 11.0% | `Tests/` + `ToolingApp` |

Because `SerenaTooling` is one public `.library`:
1. Every downstream app's unit test target wanting only `HeadlessSession` (`523` LOC) must compile **24,489 LOC** and pull `SwiftNIO`, `_NIOFileSystem` (underscored private SPI!), `ServiceLifecycle`, `UnixSignals`, `Subprocess`, and `ArgumentParser`.
2. **`LiveWindowSession*` (`2,567` LOC) duplicates `Sources/SerenaUI/DesktopWindowLoop*` (`3,198` LOC) line-for-line** (`500` verbatim identical normalized lines across channels, A11y bridge, worker loops, and geometry sync) AND has rotted behind `DesktopWindowLoop`: because all 7 UI `Examples/*` conform to `ToolingApp`, every sample app runs the stale single-window fork—silently dropping multi-window `openWindow`, `OverlayPanel`, `MenuBarExtra`, `windowDragRegions`, `KeyframeAnimator` stepping, `withAnimation` completions, and `.asyncNonBlocking` default fonts, while still executing the legacy `@MainActor` 8 ms `Task.sleep` polling loop (`LiveWindowSession.swift:411`).

**First-principles fix:**
1. Extract `DesktopWindowLoop*` + `DesktopAppLauncher` + `DesktopShell*` + `extension App { public nonisolated static func main() throws }` (`Sources/SerenaUI/AppAndScene.swift:30-33`, `4,151` LOC total) out of `SerenaUI` into **`SerenaDesktop`** (re-exported by `Serena` so `@main struct MyApp: App` works unchanged under `import Serena`, and moving launcher tests from `SerenaUITests` to `SerenaDesktopTests`). `SerenaUI` drops `SerenaGPU`, `SerenaRef`, raw `pthread_cond_t`, and desktop host orchestration completely.
2. Add a small `package` hook protocol (`DesktopLoopHooks`) to `SerenaDesktop` for optional inspector attachment, hot-token reload, and `ServiceGroup` shutdown—then **delete `LiveWindowSession*` (`-2,567` LOC) outright**.
3. Split `SerenaTooling` into three clean targets:
   - **`SerenaTesting`** (public `.library`, ~1,500 LOC): `HeadlessSession`, `ScriptReplay`, `MotionAuditReport`, `ContactStripComposer`, `TokenPatch` — **zero** `SwiftNIO`, `ServiceLifecycle`, `Subprocess`, `ArgumentParser`, or `_NIOFileSystem` (verified once Linux `Subprocess` shell drivers move from `SerenaHost` to `SerenaDesktop`).
   - **`SerenaAppTooling`** (public `.library`, ~2,000 LOC): `ToolingApp`, `SerenaAppRunner` (delegating live windows to `SerenaDesktop`), `SerenaLaunchOptions`, `VideoRecorder`.
   - **`SerenaCLIKit`** (internal target—**not** a public `.library` product!): `DevRunner`, `NativeFileWatcher`, `MCPServerBridge`, `ProjectScaffolder`, `AppPackager` + `AppManifest`, backing `serena-cli`.
4. Move `SerenaPerf`'s `serena-bench` workloads (`SerenaBenchmarks*`, `BenchCLIOptions` — `2,165` LOC) out of the `SerenaPerf` library product into the single surviving pure-Swift benchmark executable target, keeping `SerenaPerf` as a tiny allocation/profiling library (`~400` LOC).

### 3.3 Target Module Graph (Strictly Acyclic Layered DAG)

```text
Layer 0 — Leaf Core, Shared Render ABI, & Host SPI (zero GPU/OS-window/UI deps)
  SerenaCore    (Color, Live<T>, StateMachine, VirtualClock, SerenaConfiguration, SerenaLogging,
                 NodeID, NativeSurfaceHandle/Descriptor, @safe DynamicLibrary, portable math,
                 LRUCache, OSConditionLock, #if !os(WASI) swift-system bounded file IO)
  SerenaRender  (128B GPUInstance, 32B GlobalsUniform, RGBA8/LinearFramebuffer, GlyphPage/ImagePage,
                 AtlasDirtyRect, WindfoilOutlineStore, DeflateCodec + PNGCodec, SurfacePresentMode,
                 LayerPlanner, DamagePlanner, PinnedSpanPlanner, GPUClock, GPUHardwareRenderer,
                 RenderPipelineBackend, SurfaceLifecycle)
  SerenaHostSPI -> [SerenaCore, SerenaLayout]  (pure-Swift protocols for OS window/shell/webview leaves)

Layer 1 — Pure Engine Subsystems & Platform Leaves (parallel, ZERO SerenaRef / ZERO circular edges!)
  SerenaLayout    -> [SerenaCore]
  SerenaMotion    -> [SerenaCore, SerenaLayout]
  SerenaImage     -> [SerenaCore, SerenaRender]   (JPEG/WebP/GIF/SVG/ICC; reuses SerenaRender.PNGCodec)
  SerenaText      -> [SerenaCore, SerenaRender, CSerenaFonts]  (uses SerenaRender.PNGCodec directly!)
  SerenaEdit      -> [SerenaCore, SerenaText]
  SerenaA11y      -> [SerenaCore, SerenaLayout, CAccessKit, CSerenaAccessKitBridge]
  SerenaMacWindow -> [SerenaCore, SerenaLayout, SerenaHostSPI]  (#if os(macOS): AppKit + QuartzCore ONLY)
  SerenaHost      -> [SerenaCore, SerenaLayout, SerenaHostSPI, CSDL3, CSerenaSDL3Bridge, SerenaMacWindow?]
                     (ZERO SerenaRuntime, ZERO SerenaGPU, ZERO Subprocess, ZERO SwiftNIO!)

Layer 2 — GPU Backends & Two-Actor Runtime
  SerenaMetal     -> [SerenaCore, SerenaRender]                 (pure Swift Metal/QuartzCore/CGColorSpace; ZERO ObjC / SerenaRef!)
  SerenaRef       -> [SerenaCore, SerenaRender]                 (CPU oracle/fallback ONLY)
  SerenaGPU       -> [SerenaCore, SerenaRender, SerenaMetal?, SerenaRef, CWebGPU, CSerenaWGPUBridge]
  SerenaRuntime   -> [SerenaCore, SerenaRender, SerenaLayout, SerenaMotion, SerenaText, SerenaImage]
                     (depends on RenderPipelineBackend protocol in SerenaRender — ZERO SerenaGPU / ZERO SerenaRef!)

Layer 3 — Declarative UI & Unified Desktop Runtime
  SerenaUI        -> [SerenaCore, SerenaRender, SerenaLayout, SerenaMotion, SerenaText, SerenaImage,
                      SerenaEdit, SerenaA11y, SerenaHost, SerenaRuntime, CSerenaSymbols]
                     (ZERO SerenaGPU, ZERO SerenaRef, ZERO SerenaI18n, ZERO unsafe, ZERO Darwin/Glibc/WinSDK!)
  SerenaMacShell  -> [SerenaCore, SerenaLayout, SerenaHostSPI]  (#if os(macOS): AppKit/Carbon/Security/UTType/UserNotifications)
  SerenaDesktop   -> [SerenaUI, SerenaHost, SerenaHostSPI, SerenaGPU, SerenaRuntime, SerenaA11y,
                      Subprocess?, SerenaMacShell?]
                     (ONE window/daemon loop + App.main() + OS-shell driver factories; ZERO SwiftNIO!)
  Serena          -> (slim umbrella: SerenaCore + SerenaUI + SerenaDesktop)

Layer 4 — Strictly Opt-In Add-Ons (NOT re-exported by Serena!)
  SerenaCode      (CodeView, SplitDiffView, CodeTokenizer)      -> [SerenaUI]
  SerenaMarkdown  (MarkdownView w/ pluggable codeBlockRenderer) -> [SerenaUI]
  SerenaMermaid   (MermaidDiagramView plugin for MarkdownView)  -> [SerenaUI]
  SerenaI18n      (LocaleID, PluralRules, MessageCatalog + env) -> [SerenaCore, SerenaUI]
  SerenaMacWebView-> [SerenaCore, SerenaLayout, SerenaHostSPI]  (#if os(macOS): AppKit + WebKit ONLY)
  SerenaWebView   (WebView + SerenaMacWebView? / WebKitGTK)     -> [SerenaUI, SerenaHost, SerenaHostSPI, SerenaMacWebView?]

Isolated Companion Package (outside root Package.swift — zero swift-syntax resolution for default builds)
  Macros/Package.swift (SerenaMacros + SerenaMacrosPlugin: Phase 48 @Entry preserved here & expanded with @HotReloadable in Doc 22)

Layer 5 — Testing, Live Inspection, & CLI (completely outside Serena)
  SerenaTesting    -> [SerenaUI, SerenaRender, SerenaRef, SerenaRuntime, SerenaA11y, SerenaHost]
                      (ZERO SwiftNIO, ZERO Subprocess, ZERO ServiceLifecycle, ZERO ArgumentParser!)
  SerenaInspector  -> [SerenaTesting, NIOCore, NIOPosix, ServiceLifecycle, Logging]
  SerenaAppTooling -> [SerenaDesktop, SerenaInspector, ArgumentParser, Subprocess, ServiceLifecycle]
  SerenaCLIKit     -> [SerenaInspector, ArgumentParser, NIOCore, NIOPosix, Subprocess, SystemPackage, ServiceLifecycle]
  serena-cli       -> [SerenaCLIKit]
  SerenaPlugin     -> [serena-cli]  (thin ~80-LOC forwarder)
```

---

## 4. Dead Code, Dead Ends, & Duplicated Subsystems Ledger

Per `AGENTS.md` (Pre-1.0 API Evolution): **delete dead code and obsolete tests outright rather than carrying speculative scaffolding or parallel implementations.**

### 4.1 Confirmed Dead / Zero-Production-Caller Code (~13,500+ LOC)

| Priority | Module | Files / Symbols (`file:line`) | LOC | Prod Callers (`Sources/` + `Examples/`) | Action |
| --- | --- | --- | ---: | ---: | --- |
| **P0** | `SerenaMedia` | All 9 Swift files + `serena_mac_media.m` (`Sources/SerenaMedia/*`) | 3,146 | 0 (only `Serena.swift:10`) | **Locked (`D1`):** Delete outright in Phase B (alongside `CSerenaMacDesktop`) until real audio output & mic capture exist |
| **P0** | `SerenaGPU` | `StagingPool.swift` (minus 25-LOC row pad) + `WebGPUBackend+PassEncoding.swift` unused `drawCalls`/`bindGroups`/`layerPasses` | ~750 | 0 GPU consumers | Delete shadow frame staging & dead `DirectStagingWriter` |
| **P0** | `SerenaTooling` | `PackageOptions+PluginRouting.swift:1-286` (verbatim copy of `SerenaPlugin.swift`) | 286 | 0 (test mirror only) | Delete; slim `SerenaPlugin.swift` (-334 LOC) to forward directly to `serena-cli` |
| **P0** | `SerenaMacros` | `SerenaMacros/Entry.swift` + `SerenaMacrosPlugin/*` (`@Entry` only) | 714 | 0 (`Tests/` only) | **Locked (`D3`):** Move Phase 48 `SerenaMacros` + `SerenaMacrosTests` into isolated `Macros/Package.swift` (removes `swift-syntax` from root `Package.swift` while preserving `@Entry` for Doc 22) |
| **P1** | `SerenaHost` | `WaylandLayerShellHost*.swift` (3 files) + `WaylandWireProtocol.swift` (incl. `X11OverrideRedirectFallbackSpec`) | 1,655 | 0 | Delete or quarantine in external branch until `SDL3WindowHost` actually wires it |
| **P1** | `SerenaEdit` | `TextEdit+HTML*.swift` (4 files: `HTML`, `HTMLCodec`, `HTMLParser`, `HTMLScanner`) | 1,142 | 0 | Delete until rich-text HTML clipboard is wired into `SerenaUI` |
| **P1** | `SerenaHost` | `WebHostAdapter.swift` (542) + `MobileHostAdapter.swift` (540) — pure in-memory simulators | 1,082 | 0 | Delete simulated mock adapters (zero JS/Wasm/iOS/Android interop) |
| **P1** | `SerenaPerf` | `ProductionDiagnostics.swift` (540) + `PerfHUDOverlay.swift` (349) | 889 | 0 | Wire into `SerenaDesktop`/`SerenaInspector` (plus GPU `MemoryRegistry` gauges) or delete |
| **P1** | `SerenaHost` | `SpellChecker.swift` (360) + `+Hunspell.swift` (211) + `+Lexicon.swift` (242 hardcoded 800-word English list) | 813 | 0 | Delete `SpellChecker+Lexicon.swift` immediately; delete or defer OS spellcheck until `TextEdit`/`SerenaUI` consumes it |
| **P1** | `SerenaText` | `EmbeddedVectorFont.swift` + `EmbeddedVectorGlyphs.swift` (ASCII stick-figure fallback superseded by `#embed` Inter/JBMono) | 807 | 0 | Delete; enables replacing `75` `any FontFace` existentials with concrete `SFNTFontFace` |
| **P1** | `SerenaRef` | `PixelBlame.swift` (354) + `PixelBlame+Layers.swift` (223) | 577 | 0 | Wire into `SerenaInspector`/`SerenaTesting` per `TestingAndVerification.md:76` or move to test-only |
| **P1** | `SerenaInspector` | `KnobsHUDOverlay.swift` | 517 | 0 | Wire into `SerenaAppTooling` (`⌃⌥⌘K`) or delete |
| **P1** | `SerenaImage` | `APNGDecoder.swift` (473) + `MipmapChain.swift` (237) + unwired `AnimatedImage` playback | 710 | 0 | Delete `MipmapChain.swift`; either wire `AnimatedImage` into `SerenaUI.Image` or delete `APNGDecoder` |
| **P1** | `SerenaEdit` | `SecretString.swift` (307) + `SpellCheckSpan.swift` (101) + `InputBudget.swift` (102) | 510 | 0 (`SecureField` uses `String`) | Delete `SpellCheckSpan`/`InputBudget`; either wire `SecretString` into `SecureField` or delete |
| **P1** | `SerenaHost` | `InteractionMachines.swift` (`HoverDelayMachine`, `PressRepeatMachine`, `OverlayPresenceMachine`) + `Win32OverlaySupport.swift` (245) + `DragOut.swift` (155) | ~820 | 0 | Delete dead machines & `DragOut`; wire `Win32OverlaySupport` into Windows drivers or delete |
| **P1** | `SerenaTooling` | `HotReloadHost.swift:93-454` (`DynamicViewReloader` Phase-4 `dlopen` stub) | 362 | 0 | Delete ahead of Doc 22's `@c` `HotReloadModuleEntry` redesign |
| **P1** | `SerenaText` | `UnicodeSegmentation.swift` (311; stdlib `String` already implements UAX #29) | 311 | 0 | Delete; keep only `splitScriptRuns` merged with `ScriptFallback` |
| **P1** | `SerenaGPU` | `ShaderABIValidator.swift` (298) + `GPUTestEnvironment.swift` (15) + `WebGPUProcTable`/`ProbeResult` | ~350 | 0 (tests only) | Move test helpers out of production `SerenaGPU` into `SerenaGPUTests` |
| **P2** | `SerenaA11y` | `SemanticTreeDiff.swift` | 174 | 0 | Wire incremental AccessKit diffing or delete |
| **P2** | `SerenaMotion`/`UI` | `ScalarTrack` (`Spring.swift:131`), `SerenaTheme` alias (`EnvironmentValues.swift:8`), `UIActor` alias inconsistency, `Cold.swift:92-94` dead branch | ~120 | 0 | Delete dead aliases/types; standardize on `@AppActor` |
| **P2** | `SerenaKit` | 14 of 28 public views uncalled outside tests (`BarChart`/`LineChart`/`AreaChart`, `ColorPicker`, `DatePicker`, `TimeField`, `RangeSlider`, `ShortcutRecorder`, `Combobox`, `NumberField`, `ZoomPanView`, `DockWorkspace`, plus duplicates in §4.2) | ~3,500+ | 0 | Prune speculative widgets or move domain packages (`SerenaCharts`, `SerenaDock`) out of core |

### 4.2 Massive Cross-Module Duplications (~9,000+ LOC)

| Priority | Duplicated Concept | Locations | Est. Savings | Consolidation Target |
| --- | --- | --- | ---: | --- |
| **P0** | **Desktop 3-lane window loop** | `SerenaTooling/LiveWindowSession*` (2,567) vs `SerenaUI/DesktopWindowLoop*` (3,198) | **-2,567 LOC** | Single `SerenaDesktop` loop with `DesktopLoopHooks` |
| **P0** | **`SerenaKit` vs `SerenaUI` (8 widget families)** | `VirtualizedTable`/`Table`, `TreeView`/`OutlineGroup`, `Tabs`/`TabView`, `SplitPane`/`NavigationSplitView`, `Accordion`/`DisclosureGroup`, `DropdownMenu`/`Menu`, `ScrollFade`/`.scrollEdgeEffectStyle`, `IconGlyphView`+`BuiltInIcon`+`IconRasterCache`/`Image(systemName:)` | **-2,100 LOC** | Delete all 8 older `SerenaKit` duplicates & `BuiltInIcon`; migrate `Examples/SerenaStudio` |
| **P0** | **`SerenaGPU` vs `SerenaMetal` planners & bridge** | `MetalTypes.swift` (405) + `MetalBounds.swift` (363) + `MetalBackendBridge.swift` (445) vs `SerenaGPU` planners | **-1,000+ LOC** | Shared planners & `GPUHardwareRenderer` in `SerenaRender` |
| **P0** | **DEFLATE / Zlib / CRC32 / Adler32** | `SerenaImage/ZlibInflater.swift` (333) copy-pasted from `SerenaRef/DeflateCodec.swift` (538); CRC32/Adler32 repeated in `APNGDecoder` & `PureArchiveEncoder` | **-400 LOC** | Move `DeflateCodec` + `PNGCodec` into `SerenaRender` (expose `package`), delete `ZlibInflater.swift` |
| **P1** | **11× `dlopen` / `LoadLibraryW` dynamic loaders** | `SDL3DriverProcs`, `SDL3AndWaylandBridge`, `WaylandLayerShellHost+Live`, `GlobalShortcutDrivers`, `SpellChecker+Hunspell`, `LinuxWebKitGTKDriver`, `Win32WebViewDriver`, `AccessKitLiveDriver+Native`, `WebGPUDynamicLoader`, `HarfBuzzBridge`, `FontconfigBridge`, `HotReloadHost`, `DedicatedThreadExecutor` | **-650 LOC** | Single `@safe SerenaCore.DynamicLibrary` leaf |
| **P1** | **16 duplicated typography fields + 6 `Any*Style` boxes** | `StylePatchStorage` vs `EnvironmentValues.Storage`; `ControlStyles*.swift` (1,066 LOC) | **-1,450 LOC** | Keep inherited typography in `EnvironmentValues`; generic `ErasedControlStyle<Config, Kind>` |
| **P1** | **5× competing file-I/O utilities** | `SerenaCore/CoreBoundedFileIO` (183), `SerenaInspector/BoundedFileReader` (267), `SerenaTooling/FileIO` (252), `SerenaTooling/PackageFileSystem` (426), `SerenaUI/ImageFileCache` raw POSIX, plus `_NIOFileSystem` | **-500 LOC** | One `package` `swift-system` `FileDescriptor` bounded reader + `FoundationEssentials.FileManager` |
| **P1** | **5× independent LRU caches** | `TextLRUCache` (O(1)), `ImageCache` (O(n) scan), `AnimatedIconTileCache` (O(n) array shift), `SystemFontCatalog` (tick scan), `HarfBuzzDynamicLoader` (O(n) `min(by:)`) | **-250 LOC** | One O(1) `SerenaCore.LRUCache<Key, Value>` |
| **P1** | **`TokenPatch`, `ContactStrip`, & newline framing** | `TokenPatch` (367) vs `InspectorThemeOverrides` (481); `ContactStripComposer` (216) vs `InspectorVisualAuditCodec`; `MCPBridge+IO` vs `InspectorFraming` | **-560 LOC** | Single source of truth in `SerenaTesting` / `SerenaInspector` |
| **P1** | **3× `Live<T>` wake-observer machinery + 6-dict `LiveWakeRegistry`** | `Live.swift`, `LiveEffects.swift` (`LiveUniforms`, `LiveBars`), `LiveWakeRegistry.swift` (247) | **-350 LOC** | Collapse `LiveUniforms` into `Live<SIMD4<Float>>`; shared `LiveWakeSource` protocol |
| **P0** | **ObjC MRC shims + C stubs + Swift C-FFI glue + `OSConditionLock`** | `CSerenaMacDesktop` (5,926) + `CSerenaMacScroll` (656) + `~1,950` LOC Swift pointer glue (`CStringArena`, `NativeHandleLease`, `MacWakeCallbackBox`, `MacWebViewDriver`); `DedicatedThreadExecutor` vs `MainThreadAwaiter` vs `DaemonWakeGate` vs `serena_ak_condvar` | **-7,100 LOC** | Rewrite surviving macOS OS glue in pure Swift 6.4 (`SerenaMacWindow`, `SerenaMacShell`, `SerenaMacWebView`, `SerenaMetal`) + one `SerenaCore.OSConditionLock` (**0 `.m` files**) |
| **P2** | **Split `List` dual engine & minor dupes** | `ListAndLazyStacks+Selection` vs `+DeclarativeSelection`; `UnicodeScript` vs `FontScript`; `AtlasDirtyRect` vs `ImageAtlasDirtyRect`; 5× `trimWhitespace` (incl. `WebViewDriver.swift:280-292`); 15+ C-math `#if canImport` blocks | **-700 LOC** | Unify onto single representations in `SerenaCore`/`SerenaRender`/`SerenaUI` |

### 4.3 Deep Subsystem Audits: `SerenaText` & `SerenaImage`

- **`SerenaText` Split-Brain Shaping (`4,191` LOC overlapping):**
  `TextSystem.defaultShaperBackend()` (`TextSystem.swift:197-199`) silently picks `HarfBuzzShaperBackend` via `dlopen` if `/opt/homebrew/lib/libharfbuzz.dylib` or `libharfbuzz.so.0` happens to exist on the machine, and silently falls back to `PureSwiftShaperBackend` on clean end-user Macs and all Windows machines (`HarfBuzzBridge.swift:220-233`). Meanwhile, `PureSwiftShaperBackend` (`OpenTypeLayoutTables*` 1,997 LOC + `OpenTypeShaper*` 1,298 LOC + `ArabicShaping` 269 LOC) lacks Indic/Southeast-Asian syllable reordering, `TextShaper.resolveScalarDirections` (`TextShaper.swift:329-348`) is a 20-line heuristic rather than UAX #9 BiDi (misordering numbers/punctuation in RTL runs), and `HarfBuzzBridge+Cache.swift:189-197` hardcodes raw 20-byte struct offsets via `loadUnaligned`. **Pick one deterministic shaper** (§9 Decision 2).
- **`SerenaImage` Pure-Swift Codecs (`7,128` LOC) & Duplicate 2D Vector Rasterizers:**
  `JPEGDecoder` (`1,489` LOC) lacks EXIF orientation, `SOF1`, and CMYK; `WebPDecoder` (`2,760` LOC) lacks animated WebP; `SVGRasterizer` (`2,391` LOC) + `AnimatedSVG*` (`892` LOC) lack gradients, `<defs>`, `<use>`, `<clipPath>`, and `<mask>` (it is an icon rasterizer masquerading as a general `.svg` decoder), while `SerenaText/SFNTColorRasterizer*.swift` (`972` LOC) implements a **second** 2D vector + gradient CPU rasterizer for COLRv0/v1, and `SerenaUI/Symbols.swift:121-150` duplicates byte-level `<svg>` scanning. Consolidate SVG tag parsing into `SerenaImage`, document icon-subset scope honestly, and modernize decoder hot loops to `Span<UInt8>` + `InlineArray<64, ...>` (§7.3).

---

## 5. God-Objects & First-Principles Abstraction Redesign

Every Swift source file currently satisfies the `< 550` LOC cap (`max = 548` LOC), **yet that rule was satisfied mechanically via horizontal `+Extension` slicing** rather than decomposing cohesive types. Four God-objects alone span **`19,010` LOC across `49` files**:

| God-Object | Files | Total LOC | Stored Fields | Diagnosis | First-Principles Decomposition |
| --- | ---: | ---: | ---: | --- | --- |
| **`SerenaAppHost`** (`SerenaUI/AppHost*.swift` incl. Phase 49 `AppHost+NativeSurfaces` + `Gestures+AppHost`, `ScrollView+AppHost`, `SwipeActions+Host`) | 18 | 7,286 | 62 (+ `NativeSurfaceHostState`) | Fuses 12 subsystems: lowering, semantic tree, focus, lifecycle tasks, system fonts, geometry/preferences, native surfaces (Phase 49 cleanly grouped into `NativeSurfaceHostState`), 5 competing pointer pipelines, 2 text selection engines, window chrome/deep links, presentations, motion/storage flushes | Split into owned `@AppActor` collaborators (matching Phase 49's `NativeSurfaceHostState` pattern): `PointerArena` (unifying drag/gesture/tap/swipe/selection), `TextSelectionCoordinator`, `LifecycleCoordinator`, `GeometryPreferenceStore`, `CommitTableIndex`, leaving `SerenaAppHost` as a ~600-LOC orchestrator |
| **`RenderPipeline`** (`SerenaRuntime/RenderPipeline+*.swift` + `SerenaEngine+RenderSide`) | 14 | 5,740 | 47 | Fuses 8 `@RenderActor` subsystems: scroll physics/gestures/bars (1,505 LOC), instance encoding + 8 scratch buffers (3,012 LOC), incremental patching, GPU surface lifecycle, motion, hit-test rebuild, live wake, profiling | Split into 4 owned `@RenderActor` components: `ScrollCoordinator`, `SceneEncoder` (owns all 8 scratch arenas), `RetainedSceneTree`, and a thin ~400-LOC `RenderPipeline` |
| **`AppSession`** (`SerenaRuntime/SerenaEngine*.swift`) | 12 | 4,305 | 49 + global `static var activeLayoutSession` (`SerenaEngine.swift:141`) | Fuses 9 `@AppActor` subsystems: layout arena, triple-tier text cache, text transition diffing (410 LOC), image atlas, subtree reconcile cache (1,026 LOC), matched geometry solver, selection highlights, snapshots, metrics | Extract `SubtreeReconcileCache`, `AppTextEmitter`, `AppImageManager`, `MatchedGeometrySolver`; thread layout session explicitly into `CustomLayoutBox` to eliminate global `static var activeLayoutSession` |
| **`StylePatch` + `EnvironmentValues`** (`SerenaUI/StylePatch*.swift` + `EnvironmentValues*.swift`) | 12 | 4,339 | 70 fields + 42 built-in env keys | `StylePatchStorage` (70 fields + 128-bit manual bitmask + 75-line `copy()`) duplicates 16 typography/foreground fields verbatim with `EnvironmentValues.Storage` (which hardcodes 42 keys 3 separate times); `AppStorage.swift:32-47` uses a `@TaskLocal` dummy-getter hack to probe key names | Keep inherited text/foreground styling strictly in `EnvironmentValues`; keep only ~8 hot env keys as dedicated slots (demote ~34 cold style/config keys to standard `EnvironmentKey` storage); decompose `StylePatch` into 4 lazy sub-structs (`LayoutPatch`, `VisualPatch`, `SemanticsPatch`, `InteractionPatch`) |

### Additional First-Principles Abstraction Fixes

1. **`StarterSymbolPack*.swift` (`12` files, `2,963` LOC of generated Swift `switch` statements):**
   `StarterSymbolPack+Dispatch.swift:27-42` linearly cascades across ~30 chunked string `switch` functions (~900 cases) compiled straight into `SerenaUI`, hurting clean compile times and binary size. Pack the 290 icons + 35 filled variants + 565 aliases into a single sorted binary table embedded via C23 `#embed` (matching `CSerenaFonts`) in a tiny `CSerenaSymbols` leaf with O(log N) binary search—**deleting ~2,800 LOC of generated Swift from `SerenaUI`**.
2. **One `PointerArena` Instead of 5 Competing Interaction Pipelines:**
   A single pointer event in `SerenaAppHost` currently navigates `DragMachine`, `GestureHostState` + 5 mutable `*GestureRecognizer` classes, `tapTrackerByNodeID`, `activeSwipePointerCandidates`/`SwipeRowState`, and two separate text selection drag states (`textSelectionDragState` + `readOnlyTextSelection`)—requiring ad-hoc cross-cancellation (`SwipeActions+Host.swift:98` cancelling `AppHost.dragState`). Unify pointer capture and gesture preemption into one `StateMachine`-backed `PointerArena`.
3. **`RetainedNode` Double-Nested `Cold<Cold<...>>` & 40-Argument Initializer:**
   `Sources/SerenaRuntime/RetainedNode+DescriptorCold.swift:46-47` nests `Cold<NodeDescriptorCold>` -> `Cold<NodeDescriptorText>` + `Cold<NodeDescriptorExtras>` (2 heap allocations + 2 CoW checks per text/scroll node), while `NodeVisual.init` (`RetainedNode.swift:61-102`) takes 40 parameters copied across `NodeDescriptor` -> `PresentedNodePayload` -> `EmitContext`. Flatten to single-level `Cold` boxing with grouped sub-structs (`ShadowStyle`, `TransformStyle`, `LiveVisualBindings`).
4. **`MotionScene` 40-Case Unrolled Boilerplate (`Sources/SerenaMotion/`):**
   `MotionProperty` (`AnimationStore.swift:26-66`) duplicates 40-way switches across `commit`, `tick`, `resolve`, and `MotionTrace.recordFrame` (`MotionTrace.swift:66-93`). Drive `commit`/`resolve`/`trace` from compact lane-descriptor tables (scalar, `SIMD2`, `SIMD4`).
5. **High-Level GPU Frame-Pass Executor Duplication (`WebGPURenderer` 2,825 LOC vs `MetalRenderer` 1,982 LOC):**
   Once shared planners live in `SerenaRender` (§3.1), lift the shared layer-scope traversal, dual-filter blur downsample/upsample schedule, effect backdrop capture, and partial-damage scissor loop behind a minimal backend command-encoder interface so `SerenaMetal` and `SerenaGPU` implement only resource creation and low-level GPU pass commands.

---

## 6. State Machine Management Audit (`AGENTS.md` Invariant 5)

`AGENTS.md` Invariant 5 mandates explicit `SerenaCore.StateMachine`s with `Attempt` fencing and inline `Effects<Effect>`, never ad-hoc boolean/timestamp clusters. Yet across **`356,708` LOC**, there are only **`12` conformances**—**3 of which are dead (`HoverDelayMachine`, `PressRepeatMachine`, `OverlayPresenceMachine`)**, and **0 exist in `SerenaUI`, `SerenaRuntime`, `SerenaTooling`, or `SerenaInspector`**.

### 6.1 Root Cause in `SerenaCore.StateMachine` Itself (`Sources/SerenaCore/StateMachine.swift`)

Why did implementers avoid `StateMachine`? Inspecting `StateMachine.swift:118-128` exposes two concrete ergonomic flaws:
1. **Forced `sequence: inout AttemptSequence` parameter on every machine:** Purely synchronous machines (scroll gestures, scrollbar fading, pointer capture, surface recovery, parser modes) must still accept `inout AttemptSequence` and force callers to maintain dummy sequence state.
2. **Missing `StateMachineRunner` / effect-drain driver:** Because `StateMachine` is a stateless static namespace protocol, every caller hand-writes `state`, `sequence`, and a re-entrant `while !queue.isEmpty` loop (`WebGPUBackend+PassEncoding.swift:448-492` spends 45 lines just to step `ShaderVariantMachine` synchronously—rendering `ShaderVariantMachine`'s `Attempt` tokens completely dead!).
3. **Discarded effects & dead fencing tokens in existing conformances:**
   - `MediaPlayer` (`MediaPlayer.swift:140,210,307`) and `DuplexVoiceSession` (`DuplexVoiceSession.swift:262-302`) discard emitted `Effects` and never check `playbackAttempt` / `activeAttempt`.
   - `DisplayLinkPacer.swift:480-481` discards `.updateTargetFPS` (`case .updateTargetFPS: break`) and executes `.startDisplayLink`/`.stopDisplayLink` *outside* the state lock (`:450-462`), allowing out-of-order hardware start/stop races.

**Fix `SerenaCore.StateMachine` first:** Provide both `PureStateMachine` (no `AttemptSequence` required) and `FencedStateMachine` (or store `AttemptSequence` inside `State` when async fencing is needed) plus a small inline `StateMachineRunner<M>` helper so adopting a state machine takes 10 lines instead of 60.

### 6.2 Inventory of 23 Ad-Hoc State Clusters Requiring Migration

| Priority | Module & Location | Ad-Hoc State Cluster | Target `StateMachine` |
| --- | --- | --- | --- |
| **P0** | `SerenaRuntime`: `RetainedNode+Scroll.swift:127-140`, `RenderPipeline+ScrollGesture.swift:1-533`, `SerenaEngine+RenderSide.swift:26-32` | **4 tangled scroll engines** with 10 booleans + 4 timestamps (`isActive`, `hasExplicitPhase`, `hasNativePhases`, `hasEnteredDrag`, `isOSMomentumActive`, `suppressOSMomentum`, `hasOSMomentumVelocity`, `lastDeltaTimestamp`, `lastEventTimestamp`, `isDragging`) | `ScrollInteractionMachine` (`idle`, `mayBegin`, `dragging(source:)`, `osMomentum`, `inertialDecay`, `springSnap`, `rubberBandBounce`) |
| **P0** | `SerenaUI`: `Gestures+Recognizers.swift:53-532`, `AppHost.swift:94`, `SwipeActions.swift:18-25`, `AppHost+ReadOnlySelection.swift:33-48` | 5 mutable gesture classes (`active`, `isTerminal`, `hasRecognized`, `lastTapTime` w/ hardcoded `0.45s`), duplicate `tapTrackerByNodeID`, 6-field `SwipeRowState`, separate read-only/editable text selection drag states | `PointerArenaMachine` + pure gesture recognizer `StateMachine`s |
| **P0** | `SerenaText`: `TextSystem.swift:183-189`, `TextSystem+SystemFonts.swift:164-199` | **7 parallel `Set`s** (`pending*`, `suppressed*`, `inFlight*`, `resolved*`, `failed*`) with **zero `Attempt` fencing**—policy/catalog/locale changes allow stale background completions to install wrong fonts | `FontLoadMachine` fenced by monotonic `Attempt` |
| **P1** | `SerenaRuntime`: `RenderPipeline+ScrollBars.swift:15-48` | `ScrollBarOverlayPhase` + 4 ad-hoc timing/sync fields (`needsPhaseStartSync`, `phaseStartTimestamp`, `transitionStartOpacity`, `lastActiveTimestamp`) | `ScrollBarFadeMachine` (`hidden`, `fadingIn`, `holding`, `fadingOut`) |
| **P1** | `SerenaGPU` / `SerenaMetal` / `SerenaDesktop`: `WebGPUSurface.swift:109`, `MetalRenderer+Surface.swift:10`, `DesktopWindowLoop+Channels.swift` | 7 scattered surface/reconfigure booleans (`isConfigured`, `needsFreshPresent`, `hasRetainedMainTarget`, `hasSurfacePaused`, `pendingReconfigure`, `reconfigureRetryCount`) | Shared `SurfaceLifecycleMachine` in `SerenaRender` |
| **P1** | `SerenaUI`: `Presentations+Portal.swift:39-45` & `Controls+PickerMenuKeyboard.swift:7-17` | `wasPresented` + `didFireDismissForCurrentSession`; `typeaheadBuffer` + `lastTypeaheadTimestamp` (`<= 0.6s`) | `PresentationSessionMachine` & `TypeaheadSelectionMachine` |
| **P1** | `SerenaTooling`: `MCPBridge+Transport.swift:120-393` | Hand-rolled generation counters, `isClosed`, continuation maps, imperative exponential `Task.sleep` retry loop | `MCPConnectionMachine` (`disconnected`, `connecting(Attempt)`, `backoff(Attempt)`, `connected`, `closed`) |
| **P1** | `SerenaTooling`: `DevRunner+Loop.swift:15-25,185-386` | Nested `while !Task.isCancelled` loops + stringly-typed JSON status (`"building"`, `"build_failed"`, `"running"`) | `DevLoopMachine` (aligning directly with Doc 22's `HotReloadMachine`) + typed `DevSessionStatus` enum |
| **P1** | `SerenaInspector`: `InspectorServer.swift:39-183` & `InspectorClient.swift:127-194` | Dual `Mutex` state structs (`BindState` + `ConnectionState`) with 4 repeated cancellation branches; ad-hoc pending request flags | `InspectorServerMachine` & `InspectorClientState` enum |
| **P1** | `SerenaHost`: `DisplayLinkPacer.swift:286-295,450-484` & `SingleInstanceHandoff+POSIXServer.swift:14-25` | Ad-hoc wrapper fields around `DisplayLinkStateMachine` (`baseHostOffsetSeconds` unread, unlocked hardware start/stop); 6-boolean lifecycle cluster in POSIX/Windows handoff | Single lock-serialized `DisplayLinkPacer` + `SingleInstanceServerMachine` (using `swift-system` `FileDescriptor` + `OSConditionLock`, keeping `SerenaHost` 100% NIO-free) |
| **P2** | `SerenaRuntime`/`Metal`/`A11y`/`Host`/`Tooling`/`WebView` | `DedicatedThreadExecutor` 5-boolean thread lifecycle; `MetalBinaryArchiveCache` `flushScheduled` + 3 generation counters; `AccessKitNativeOpCoordinator` dual `isClosed` locks; `SDL3EventTranslator` drop/scroll cluster; `NativeFileWatcher` debounce/fallback flags; `WebView+Controller.swift:8-15` `AsyncBridgeState` (`generation`, `inFlight`, `hasLoadErrorResult`, pending handles) | Monotonic lifecycle enums / `StateMachine`s |

---

## 7. Modern Swift 6.4+ Best Practices & Swift-Ecosystem Alignment

### 7.1 Ecosystem Package Alignment (`Package.resolved` Already Pins These!)

Serena already resolves Apple's and Swift-on-Server's official packages in `Package.resolved`, yet multiple modules hand-roll POSIX/Win32 C code or import underscored private SPIs instead:

| Package / Capability | Current Anti-Pattern | Target Swift-Native Replacement |
| --- | --- | --- |
| **`_NIOFileSystem`** (`Package.swift:540`) | Underscored, unstable private SPI pulled into `SerenaTooling` (and every test target!) for just **2 call sites** (`AppRunner+Launch.swift:81` 25 ms poll, `DevRunner.swift:374` dir walk) | **Remove `_NIOFileSystem` completely.** Use `NativeFileWatcher` in `HotTokenWatcherService` (killing the 40 Hz idle wakeup!) and `FoundationEssentials.FileManager` offloaded via `@concurrent` in `DevRunner`. |
| **`swift-system`** (`1.9.0`, already resolved) | 5 competing file-I/O wrappers (`CoreBoundedFileIO`, `BoundedFileReader`, `FileIO`, `PackageFileSystem`, `ImageFileCache` raw POSIX) repeating `#if canImport(Darwin/Glibc/Musl/WinSDK)` | One small `package` `BoundedFileIO` in `SerenaCore` (guarded `#if !os(WASI)` for Wasm portability) built on `SystemPackage.FileDescriptor`/`FilePath` + `FoundationEssentials.FileManager`. |
| **Slim-Umbrella UDS (`SingleInstanceHandoff`)** | `SingleInstanceHandoff+POSIX*.swift` (`692` LOC of raw `socket`/`bind`/`listen`/`poll`/`pthread_create`/`pthread_cond_t`) | **Do NOT add `NIOPosix` to `SerenaHost`** (preserves `.github/workflows/ci.yml:153-162`'s zero-`NIOCore` slim umbrella invariant). Simplify `SingleInstanceHandoff+POSIX*` onto `SystemPackage.FileDescriptor` + a minimal `@safe` POSIX UDS leaf + shared `SerenaCore.OSConditionLock` + `SingleInstanceServerMachine` (~350 LOC removed). |
| **`swift-configuration`** (`1.6.0`, already resolved) | `SerenaConfiguration.current` sorts entire env on every call; `SerenaMetal/MetalContext.swift:313` & `SerenaHost/{SystemTray,GlobalShortcutDrivers}.swift` bypass it with raw `ProcessInfo.environment`/`getenv` | Fix `SerenaConfiguration.current` caching/O(1) lookup; route **all** env reads in `SerenaMetal` and `SerenaHost` through `SerenaConfiguration` (0 raw `getenv` in `Sources/`). |
| **`swift-log`** (`1.17.2`, already resolved) | Zero logging in `SerenaUI`, `SerenaHost`, `SerenaRuntime`, `SerenaMetal`, `SerenaText`, `SerenaImage`, `SerenaA11y` (silent fallbacks when shaders/fonts/drivers fail) | Emit structured `Logger.current` warnings on OS driver fallbacks, cache evictions, shader archive misses, and decode errors across runtime/host modules. |
| **`swift-argument-parser`** (`1.8.2`, already resolved) | `SerenaCLISupport.swift:54-137` scrapes `ArgumentParser`'s English error strings byte-by-byte; `SerenaLaunchOptions.swift:49-93` parses numeric/enum flags as raw `String?`; `SerenaPlugin.swift` + `PackageOptions+PluginRouting.swift` hand-roll 600 LOC of duplicate flag parsing | Use native typed `@Option` (`Double?`, `Int?`, `ExpressibleByArgument`) + `ValidationError`; delete `ArgumentParserErrorMapper` (84 LOC) and `PackageOptions+PluginRouting.swift` (286 LOC). |
| **`FoundationEssentials` `Codable`** | `~2,229` LOC of manual `[String: JSONValue]` dictionary building/destructuring across `InspectorProtocol`, `AppHostInspectorAdapter+Parsing`, `MCPBridge*`, and double-parsing in `AppManifest.swift:237-330`; `SemanticTreeJSON.swift:129-134` calls `JSONEncoder().encode(text)` once per string field | Use typed `Codable` structs for inspector/MCP/manifest payloads (~800–1,000 LOC cut, or evaluate `modelcontextprotocol/swift-sdk` per `PLAN.md:385`); encode `SemanticTree` in a single `JSONEncoder.encode` pass. |
| **Portable Math (`swift-numerics` `RealModule` or `SerenaCore.Math`)** | `100+` `#if canImport(Darwin) ... #elseif canImport(Glibc) ... #elseif canImport(ucrt)` blocks across `SerenaRef`, `SerenaUI`, `SerenaMotion`, `SerenaImage`, `SerenaText`, `SerenaGPU`, `SerenaMedia`, `SerenaKit` just for `sin`/`cos`/`exp`/`log`/`pow`/`atan2` (and even `sqrt`, which is stdlib `.squareRoot()`!) | Centralize portable scalar math once in `SerenaCore` (or adopt Apple's `swift-numerics` `RealModule`), bringing `SerenaUI`, `SerenaKit`, `SerenaMotion`, `SerenaImage`, and `SerenaRef` to **0** raw C OS imports. |
| **`swift-collections`** (`1.7.7`, already resolved!) | 5 hand-rolled LRU caches (`O(n)` dictionary/array scans in 4 of 5!) and hand-rolled ring buffers | Consolidate onto one O(1) `SerenaCore.LRUCache` (and optionally `Deque`/`OrderedDictionary` from `swift-collections`, which is already resolved in `Package.resolved`). |

### 7.2 Concurrency, FFI, & Memory Safety Cleanup

- **Consolidate 11 `dlopen`/`LoadLibraryW`/`LoadLibraryExW` implementations** (incl. Phase 49 `LinuxWebKitGTKDriver` & `Win32WebViewDriver`) into one `@safe SerenaCore.DynamicLibrary` leaf (~650 LOC removed, 5+ `@unchecked Sendable` types removed). Evaluate removing dynamic `dlopen` fallback in `AccessKitLiveDriver+Native.swift` (`548` LOC) where `BundledAccessKit` statically links by default (and eliminate raw Rust `#[repr(C)]` offset assumptions against mismatched dynamic `libaccesskit`).
- **Eliminate unnecessary `@unchecked Sendable` (`48` -> target `< 20`):**
  - Remove `EnvironmentObjectBox`, `WebViewScriptMessageBox` (`WebView.swift:20-26`), `EnvironmentValues.Storage` (§2.3), `MobileHostAdapter`/`WebHostAdapter` (deleted), `SingleInstancePOSIXCore` (simplified onto `OSConditionLock` + `FileDescriptor`), `DaemonWakeGate` (shared `OSConditionLock`), `SDL3DynamicLoader` (already immutable `Sendable`), `FontconfigDynamicLoader` (move `cachedConfig` into instance `Mutex`), and 5+ duplicated library boxes.
- **Eliminate busy-spin `sched_yield()` loops** (`MacDesktopServicesBridge.swift:150-154`, `OpenURLIngress.swift:212-214`) and unify `DedicatedThreadExecutor`, `MainThreadAwaiter`, `DaemonWakeGate`, and `serena_ak_condvar` onto one internal `@safe SerenaCore.OSConditionLock` primitive.
- **Eliminate `Task.detached` (`14` -> target `<= 3`) & polling `Task.sleep` (`15` -> target `<= 3`):**
  - Deleting `LiveWindowSession*` removes `4` `Task.detached` and `3` `Task.sleep` calls.
  - Fixing `ProgressView` -> `LoopTrack` removes `2` 60 Hz `Task.sleep` calls.
  - Wiring `HotTokenWatcherService` -> `NativeFileWatcher` removes the 25 ms `Task.sleep` poll.
  - Converting `DesktopWindowLoop` workers and `MetalBinaryArchiveCache` / `AppStorageProvider+File` debouncers to structured/cancelled `Task` handles removes the remaining unstructured detached tasks.
- **Fix stack-unbounded recursive C-string marshalling** in `Sources/SerenaHost/SystemTray.swift:347-370` (use existing `CStringArena`) and replace the 29-line manual 128-element `CChar` tuple (`SystemTray.swift:399-427`) with `SerenaMacTrayEvent()`.

### 7.3 `Span`, `InlineArray`, Existentials, & `public` vs `package` Surface Hygiene

- **`SerenaImage` (`0` `Span`, `0` `InlineArray` across `11,107` LOC):** Convert decoder entry points & bit readers from `[UInt8]` to `Span<UInt8>` (eliminating per-chunk copies like `APNGDecoder.swift:97`), and replace heap-allocated 64-element `[Int]`/`[Double]`/`[UInt8]` arrays in `JPEGDecoder+IDCT.swift:66-74` with stack `InlineArray<64, ...>`.
- **`SerenaText` (`75` `any` existentials):** Once dead `EmbeddedVectorFont` is deleted, `SFNTFontFace` is the sole `FontFace` implementation—replacing `any FontFace` with concrete `SFNTFontFace` eliminates 60+ existential boxes on every shaping/emission call.
- **`SerenaGPU` (`any GPUHardwareRenderer`):** Replace existential with a closed 2-case enum (`.metal(MetalRenderer)` / `.webGPU(WebGPURenderer)`).
- **`SerenaUI` (`265` `any`, `150` `AnyView`):** Collapse the 6 copy-pasted `Any*Style` boxes (`ControlStyles*.swift`, `1,066` LOC) into one generic `ErasedControlStyle` (~450 LOC saved), and convert non-recursive internal `AnyView` helpers to `@ViewBuilder` `some View`.
- **Slash `public` API surface bloat (`6,546` `public` vs `733` `package` declarations):**

| Module | Current `public` | Current `package` | Internal Plumbing to Demote to `package`/`internal` | Target `public` Cut |
| --- | ---: | ---: | --- | ---: |
| `SerenaUI` | 1,781 | 362 | Internal modifier backing views (`ClipShapeView`, `MaskLayerView`, `TransitionView`, `SwipeActionsView`, `GlassEffectView`, `LoopEffectView`, `MatchedGeometryView`, `OverlayView`, `ValueAnimationView`), `NodeID`/`LayoutRect`-taking host helpers, `AlignItems`/`JustifyContent` CSS enums on `HStack`/`VStack` | **-45% to -55%** |
| `SerenaHost` | 793 | 127 | Internal SDL3/Wayland/Mac/Win32 bridge types, mock drivers, low-level event translators | **-65% to -75%** |
| `SerenaText` | 550 | 0 | `SFNTParser`, `OpenType*`, `HarfBuzz*`, `Fontconfig*`, `OutlineCompiler`, `ShapeCacheKey`, `WrapCacheKey`, `POSIXFontDirectoryScanner` | **-75% to -80%** |
| `SerenaRuntime` | 442 | 6 | `PresentedNodePayload`, `SharedGlyphInstances`, `ScrollSpec`, `HitTransform`, `HitClip`, `CommitLifecycleDiff`, `CustomLayoutBox`, `ScrollBarOverlayState` | **-70% to -80%** |
| `SerenaKit` | 492 | 0 | Internal controllers/tokenizers/deleted duplicate widgets | **-60% to -75%** |
| `SerenaMotion`/`Layout`/`Ref`/`Metal`/`Image` | 1,095 | 3 | Internal SoA stores, rasterizer tiles, Metal backend internals, codec internals (`JPEGDecoder`/`WebPDecoder`/`ICCProfileParser`) | **-65% to -75%** |
| `SerenaTooling` -> `SerenaCLIKit` | 556 | 0 | Entire CLI/packager/scaffolder/MCP/dev surface becomes internal to `SerenaCLIKit` | **-80%+** |

---

## 8. Swift-Native Repository Hygiene & Non-Swift Tooling Removal

Serena's goal is a clean, **100% Swift-native** repository leaning on SwiftPM, `Swift Testing`, `swift format`, `docc`, and community Swift packages—not a polyglot collection of Rust, Python, Perl, and fragile shell scripts.

| Priority | Artifact | Current State | Swift-Native Action |
| --- | --- | --- | --- |
| **P0** | **Root `Package.swift` Example Products (`Package.swift:96-103,645-679`)** | Declares all **8 example apps** (`10,642` LOC) as public root `.executable` products and pulls **`NIOHTTP1`** into the root manifest solely for `Examples/SerenaStudio/StudioServices+Loopback.swift` | Move all UI example apps into a dedicated **`Examples/Package.swift`** (depending on `..`). Root `Package.swift` ships only framework libraries, `serena-cli`, and `SerenaPlugin`, eliminating `NIOHTTP1` from root resolution and speeding up default `swift build`. |
| **P1** | **`Benchmarks/RuneBench/` + `Benchmarks/run.sh` + Dual `SerenaBench`** | Ships **Rust `Cargo.toml` + `3,706`-line `Cargo.lock` + `1,074` LOC `.rs`** hardcoded to `../../../rune/crates/rune`; **`Benchmarks/run.sh`** embeds a **`327`-line `python3` script** (despite commit `2c7c8fc` claiming "zero-Python repo"!); commits `70.4 KB` machine-specific `results/latest.json`; maintains **two colliding `SerenaBench` harnesses** (`Examples/SerenaBench` vs `Benchmarks/SerenaBench`) | **Locked (`D5`):** Move cross-framework comparison harnesses (`Benchmarks/{RuneBench,SwiftUIBench,run.sh,results}`) into a dedicated companion **`serena-bench`** repository so the core Serena repo has zero Rust/Cargo/Python files (also resolving Doc 21 §6 Decision 1). Consolidate onto **one** pure-Swift internal benchmark harness. |
| **P1** | **95-Line Embedded Perl Import Guard (`.github/workflows/ci.yml:32-129`)** | Runs `find ... \| xargs -0 perl -e '...'` only on Linux CI—skipped on macOS, Windows, and local `swift test` | Replace with a fast pure-Swift `Swift Testing` audit test (matching `Phase45DocsVerificationTests`), enforcing zero legacy Apple imports, portable `FoundationEssentials`, and zero `Darwin/Glibc/WinSDK` in `SerenaUI` automatically on **macOS, Linux, and Windows** via `swift test`. |
| **P1** | **Dead `scripts/fetch-webgpu.sh` (`71` LOC)** | Obsolete pre-SE-0482 dynamic downloader with 0 callers anywhere in CI, code, or active docs | **Delete immediately.** |
| **P2** | **Brittle `scripts/compile-metallib.sh` (`209` LOC)** | Embeds two inline `swift -` scripts that regex-scrape Swift multiline string literals out of 9 hardcoded `MetalShaders*.swift` paths and reimplement FNV-1a-64 | Replace with a tiny Swift command (or `serena metallib` subcommand / SwiftPM plugin) that imports `SerenaMetal.MetalShaders.unifiedMSLSource` directly—zero fragile regex scraping. |
| **P2** | **`scripts/build-docs.sh` (`312` LOC) vs `vercel.json` & `.spi.yml`** | Duplicates all Vercel route/header JSON rules from `vercel.json:4-67` inside an inline heredoc (`:253-308`); `.spi.yml` builds `[Serena, SerenaTooling]` while `build-docs.sh` builds `[Serena, SerenaInspector, SerenaTooling, SerenaPerf]` | Generate `.vercel/output/config.json` from `vercel.json` (or fold DocC build into `serena-cli`/Swift script); align `.spi.yml` to `[Serena, SerenaTesting, SerenaInspector]` after target split. |
| **P2** | **Documentation Duplication & Drift** | `docs/building-and-packaging.md` (`793` LOC / `48.9 KB`) duplicates `Serena.docc/PackagingAndDistribution.md` (`113` LOC); `llms.txt`, `llms-full.txt`, `.agents/skills/serena/`, `README.md`, `ARCHITECTURE.md`, and `ProjectScaffolder+AgentFiles.swift` manually repeat module maps and invariants (`ARCHITECTURE.md:10` already drifted—missing 4 examples and citing `LiveWindowSession`) | Establish `Sources/Serena/Serena.docc/` as single source of truth; fix `.rpm`/`SerenaI18n`/`StateMachine`/umbrella factual errors; trim duplicated prose in `docs/building-and-packaging.md` and validate key claims in `Phase45DocsVerificationTests`. |
| **P2** | **`PureArchiveEncoder.swift` (`514` LOC) & `PackageArtifacts+PlistParser.swift` (`375` LOC)** | Hand-rolls UNCOMPRESSED STORED-block gzip (`.deb` archives aren't even compressed!), RFC 1321 MD5 (`:417-513`), and a full XML 1.0 plist parser while still shelling out to `tar -czf` and `rpmbuild` | Evict all 9,403 LOC of packaging into internal `SerenaCLIKit`; use real DEFLATE compression (reusing `SerenaRender.DeflateCodec` or `tar`); spike-verify `FoundationEssentials.PropertyListDecoder` on Linux `swift:6.4` (Invariant 7) before replacing `PackageArtifacts+PlistParser.swift`. |

---

## 9. Locked Architectural Decisions

All seven architectural scope decisions are locked for Doc 20 execution:

| # | Decision | Locked Choice | Rationale & Impact |
| --- | --- | --- | --- |
| **D1** | **`SerenaMedia` (`2,637` LOC + `510` LOC ObjC)** | **Delete outright** until real cross-platform audio output, real mic capture, and async video playback are built | Eliminates zero-caller simulated media subsystem and stops linking `AVFoundation`/`CoreMedia` into macOS binaries (`-3,146` LOC). |
| **D2** | **`SerenaText` Split-Brain Shaping (`4,191` LOC)** | **Bundle HarfBuzz statically via SE-0482 `.artifactbundle` (freestanding `-fno-rtti -fno-exceptions`), preserve a tiny `cmap`/`hmtx` fallback for `--disable-default-traits`, and delete `3,564` LOC of partial pure-Swift OpenType shaping + fragile `dlopen` offset FFI** | Guarantees identical multilingual/Indic/Arabic glyph shaping across macOS, Linux, and Windows while removing ~3.5k LOC. **Sequencing & BiDi note:** In Doc 20 Phase C, eliminate the silent runtime Homebrew `dlopen` split-brain immediately and preserve a minimal `cmap`/`hmtx` fallback for `--disable-default-traits`; then publish `CHarfBuzzBin.artifactbundle.zip` in Doc 21 Stage 1's self-hosted `publish-binary-deps.yml` (zero churn on retiring `swift-cloud/serena-deps`), flip `SerenaText` to static HarfBuzz, delete `OpenTypeLayoutTables*`/`OpenTypeShaper*`, and land real UAX #9 BiDi run segmentation (since HarfBuzz does not implement BiDi). |
| **D3** | **`SerenaMacros` & `swift-syntax` (`714` LOC, 0 callers)** | **Move Phase 48 `SerenaMacros` + `SerenaMacrosPlugin` + `SerenaMacrosTests` out of root `Package.swift` into an isolated `Macros/Package.swift` sub-package** (removing `swift-syntax` from root `Package.swift` resolution) | SwiftPM 6.4 clones `.package(url: ...swift-syntax...)` even behind a trait. Isolating `Macros/Package.swift` preserves Phase 48's `@Entry` work cleanly for Doc 22 (`@HotReloadable` + `@Entry`) while removing `swift-syntax` completely from default consumer resolution. |
| **D4** | **`SerenaKit` Future (`9,625` LOC)** | **Dissolve `SerenaKit`**: delete all 8 duplicate widget families + `BuiltInIcon`/`IconRasterCache`, promote mature exercised form controls (`ColorPicker`, `DatePicker`) to `SerenaUI` where warranted, and split domain engines into opt-in **`SerenaCode`** (`CodeView`/`SplitDiffView`/`CodeTokenizer`) and **`SerenaMarkdown`** (`MarkdownView` w/ pluggable `codeBlockRenderer`) | Ends the redundant `SerenaKit` vs `SerenaUI` split forever and removes `SerenaMermaid` (4k LOC) and 56-language tokenizers (3.2k LOC) from default `import Serena`. |
| **D5** | **Cross-Framework `Benchmarks/` (`RuneBench` Rust + Python `run.sh`)** | **Move `Benchmarks/{RuneBench,SwiftUIBench,run.sh,results}` into a dedicated `serena-bench` companion repository**; keep one pure-Swift `serena-bench` target for CI's `--check-alloc` gate | Achieves a 100% Swift repository (0 Rust/Cargo/Python) and resolves Doc 21 §6 Decision 1 (`../rune` references) cleanly. |
| **D6** | **Packaging Format Scope in `SerenaCLIKit` (`9,403` LOC)** | **Keep all 12 packaging formats isolated inside internal `SerenaCLIKit`** (not a public `.library`), fixing uncompressed STORED-block `.deb` gzip and `.rpm` documentation accuracy | Removes all `9,403` LOC of packaging from downstream consumer and unit-test builds while preserving Doc 18's full distribution matrix for `serena-cli`. |
| **D7** | **All Objective-C (`CSerenaMacDesktop` + `CSerenaMacScroll`, `6,613` LOC + `~1,500` LOC C-FFI glue)** | **Delete 100% of Objective-C (`0` `.m` files, `0` `*_stub.c` files)** and rewrite surviving macOS OS-shell glue in pure Swift 6.4 inside capability-scoped macOS-only leaf targets (`SerenaMacWindow`, `SerenaMacShell`, opt-in `SerenaMacWebView` implementing `SerenaHostSPI`, plus ~35 LOC in `SerenaMetal`) | Eliminates **~6,500 LOC** net, eradicates all MRC UAFs/leaks/`NSException`/unretained-pointer bugs at compile time under Swift ARC + `@safe` Thread-0 trampoline (`pthread_main_np` / `CFRunLoopPerformBlock`) + `Mutex`, enforces capability-scoped Apple framework linkage, and keeps every cross-platform module 100% Apple-framework-free (verified via local `swiftc -typecheck` under `coreSwiftSettings`). |

---

## 10. Phased Execution Roadmap (Landing Before Doc 21 `0.1.0` & Doc 22 `0.2.0`)

Structured for Serena's **Orchestrator -> Parallel Subagent Implementers -> Independent Read-Only Reviewers** workflow (`AGENTS.md`), with strictly non-overlapping directory scopes per implementer and hard exit gates at every phase boundary.

### Phase A — P0 Swift Hot-Path, Concurrency, & Honesty Fixes (Zero API Restructuring Yet)
- **Scopes:**
  - *Implementer A1 (`Sources/SerenaHost/`):* Replace deceptive Linux/Windows fake-success drivers (`LinuxSystemTrayDriver`, `LinuxGlobalShortcutDriver`, Windows `Mock*` and volatile `InMemoryCredentialStore`) with honest `Unsupported*` drivers returning `false`/`.unsupported`/`.unavailable`.
  - *Implementer A2 (`Sources/SerenaGPU/`, `Sources/SerenaCore/`, `Sources/SerenaMetal/`, `Sources/SerenaText/`, `Sources/SerenaI18n/`):* Delete shadow `StagingPool` chunk machinery + unused `GPUFramePlan` per-frame arrays (`~750` LOC); cache/optimize `SerenaConfiguration.current` and route `SerenaMetal` through `SerenaConfiguration`; bound `TextSystem` `resolvedFontsCache`/`facesByID`/`compiledOutlines`; fix `SerenaI18n` `Formatters+RelativeTime.swift:111-135` 5 missing language unit tables.
  - *Implementer A3 (`Sources/SerenaUI/`):* Cache per-type `ViewStateBindableProperty` metadata to eliminate per-commit `Mirror(reflecting:)` in `State.swift:300`; replace `Controls+ProgressView.swift:375-415` 60 Hz `Task.sleep` with `LoopSpec` on `@RenderActor`; fix `EnvironmentObjectBox: @unchecked Sendable` soundness hole.
- **Exit Gate:** `swift format lint --strict`, `SERENA_REQUIRE_GPU=1 swift test`, `serena-bench --check-alloc` (0 cumulative + 0 net allocs, plus measurable frame-time reduction from deleting shadow `StagingPool` + `Mirror`), regression tests for every P0 fix (Linux/Windows honest unsupported status, `SerenaI18n` all 12 locales, bounded `TextSystem` caches), green Linux `swift:6.4` CI.

### Phase B — Target Graph Inversion Fixes, 100% Objective-C Elimination, & CI Guard Modernization
- **Scopes:**
  - *Orchestrator (`Package.swift`, `Sources/Serena/Serena.swift`, `AGENTS.md`, `.github/workflows/ci.yml`, `scripts/build-docs.sh`, `.spi.yml`, `Serena.docc/`, `Examples/*` manifest deps):*
    - Rewire the strictly acyclic DAG (§3.3) with `SerenaHostSPI`, `SerenaDesktop`, `SerenaTesting`, `SerenaAppTooling`, and internal `SerenaCLIKit`.
    - Replace `.github/workflows/ci.yml:32-129`'s 95-line Perl script **in Phase B** with the pure-Swift `Swift Testing` import-policy audit codifying the 4 macOS-only Swift leaf allowlists (`SerenaMetal`, `SerenaMacWindow`, `SerenaMacShell`, `SerenaMacWebView`) while keeping all cross-platform modules 100% Apple-framework-free and banning `SwiftUI`/`UIKit`/`CoreText`/`Combine`/`Dispatch` repo-wide.
    - Update `scripts/build-docs.sh`, `.spi.yml`, `Phase45DocsVerificationTests`, affected `Serena.docc/` `/SerenaTooling/` & `SerenaMedia` links, and all 7 UI `Examples/*` (`SerenaTooling` -> `SerenaAppTooling`) in the same commit so Linux CI's `build-docs.sh --strict` stays green.
  - *Implementer B1 (`SerenaCore`, `SerenaRender`, `SerenaRef`, `SerenaImage`, `SerenaMetal`, `SerenaGPU`, `SerenaRuntime`):* Move `NodeID`, `NativeSurfaceHandle`, `NativeSurfaceDescriptor`, `@safe DynamicLibrary`, `LRUCache`, `OSConditionLock`, `#if !os(WASI)` `BoundedFileIO` (`swift-system`), and portable scalar math into `SerenaCore`. Promote `SerenaRender` to own `RGBA8Framebuffer`, `LinearFramebuffer`, `GlyphPage`, `ImagePage`, `AtlasDirtyRect`, `WindfoilOutlineStore`, `DeflateCodec` + `PNGCodec`, `SurfacePresentMode`, `LayerPlanner`, `DamagePlanner`, `PinnedSpanPlanner`, `GPUClock`, `GPUHardwareRenderer`, and `RenderPipelineBackend`. Delete `SerenaImage/ZlibInflater.swift` (`-333` LOC) and `MetalBounds.swift` + redundant `MetalTypes`/`MetalBackendBridge` translation (`-1,000+` LOC). Add `CAMetalLayer` `CGColorSpace`/EDR setup directly in `SerenaMetal/MetalLayerBridge.swift` (~35 LOC), move `queryEDRHeadroom()` off `MetalSurface` into `SerenaHost`/`SerenaMacWindow` (updating `Phase40MetalHDREDRTests.swift:38`), wire `RenderPipeline` to `RenderPipelineBackend` (decoupling `SerenaRuntime` and `SerenaUI` from `SerenaGPU` and `SerenaRef`), and remove `SerenaRef` from `SerenaMetal`, `SerenaText`, `SerenaImage`, `SerenaRuntime`, `SerenaUI`, and `SerenaKit`.
  - *Implementer B2 (`SerenaHostSPI`, `SerenaMacWindow`, `SerenaMacShell`, `SerenaWebView`, `SerenaMacWebView`, `SerenaHost`, `SerenaMedia` deletion):* **Delete `Sources/CSerenaMacDesktop/` (`5,926` LOC), `Sources/CSerenaMacScroll/` (`656` LOC), `Sources/SerenaMedia/` (`2,637` LOC, `D1`), `SpellChecker*` (`813` LOC), `DragOut` (`155` LOC), and `~1,950` LOC of Swift C-FFI pointer glue (`CStringArena`, `NativeHandleLease`, `MacWakeCallbackBox`, `MacWebViewDriver.swift` `447` LOC).** Implement pure-Swift 6.4 macOS leaf targets against `SerenaHostSPI` (`SerenaMacWindow` ~400 LOC incl. window autosave/fullscreen, typed `NSGlassEffectView`, per-window `.common`-mode `NSWindow.displayLink` + spike proof in `SerenaSpikeTests`; `SerenaMacShell` ~900 LOC; opt-in `SerenaWebView` + `SerenaMacWebView` ~200 LOC moving `WebView*` out of `SerenaHost`/`SerenaUI`, removing `webViewDriver` from `DesktopShellRuntime`/`SerenaAppHost.start`/`HeadlessSession.init`, making `NativeSurfaceDriver.captureSnapshot` `async` with `await webView.takeSnapshot(configuration:)`, and migrating `Phase49*` WebView tests) using the `@safe` `pthread_main_np` / `CFRunLoopPerformBlock` Thread-0 trampoline. Move default OS-shell factories + the 4 Linux `Subprocess`-backed shell drivers into `SerenaDesktop`. Remove `SerenaRuntime`, `SerenaGPU`, and `Subprocess` from `SerenaHost`. Replace all 11 `dlopen`/`LoadLibraryW`/`LoadLibraryExW` copies with `SerenaCore.DynamicLibrary`.
  - *Implementer B3 (`SerenaUI`, `SerenaDesktop`, `SerenaI18n`, `SerenaTooling`, `SerenaInspector`):* Extract `DesktopWindowLoop*`, `DesktopAppLauncher`, `DesktopShell*`, and `extension App { public nonisolated static func main() throws }` (`AppAndScene.swift:30-33`) out of `SerenaUI` into `SerenaDesktop` (moving launcher tests to `SerenaDesktopTests`) with `DesktopLoopHooks`; **delete `Sources/SerenaTooling/LiveWindowSession*.swift` (`-2,567` LOC)** and route `ToolingApp` onto `SerenaDesktop`. Move `I18nEnvironment.swift` from `SerenaUI` into `SerenaI18n` using public `EnvironmentKey` + `View.environment` (flipping `SerenaI18n -> SerenaUI`). Split `SerenaTooling` into `SerenaTesting`, `SerenaAppTooling`, and internal `SerenaCLIKit`; remove `_NIOFileSystem` from `Package.swift`; remove accidental `@_exported public import SerenaRef` from `ProjectScaffolder.swift:2`; deduplicate `TokenPatch`, `ContactStripComposer`, and `InspectorFraming`.
- **Exit Gate:** **Zero `.m` files and zero `*_stub.c` files anywhere in the repository**; `otool -L` proves a default `import Serena` macOS app links **zero `WebKit`, `AVFoundation`, or `CoreMedia`**; `swift build --target SerenaTesting` compiles **zero `NIOCore`, `Subprocess`, `ArgumentParser`, or `ServiceLifecycle`** `.swiftmodule`s; `swift build --target SerenaUI` compiles **zero `SerenaGPU` or `SerenaRef`** `.swiftmodule`s; `swift build --target Serena` compiles **zero `NIOCore` or `ServiceLifecycle`** `.swiftmodule`s; off-main-thread teardown, DisplayLink live-resize, and RGBA tray stress tests pass under Swift ARC; Linux & macOS CI (including `build-docs.sh --strict`) 100% green.

### Phase C — Dead Code & Duplicate Subsystem Purge
- **Scopes:**
  - *Implementer C1 (`SerenaHost`, `SerenaEdit`, `SerenaA11y`):* Delete `MobileHostAdapter`, `WebHostAdapter`, `WaylandLayerShellHost*`/`WaylandWireProtocol`, dead `InteractionMachines`, `SerenaEdit/TextEdit+HTML*`, `SpellCheckSpan`, `InputBudget`, `SemanticTreeDiff`; simplify `SingleInstanceHandoff+POSIX*` onto `SystemPackage.FileDescriptor` + `SerenaCore.OSConditionLock` + `SingleInstanceServerMachine` (zero `NIOPosix` in `SerenaHost`); replace `SemanticTreeJSON` per-string `JSONEncoder` with single-pass `Encodable`.
  - *Implementer C2 (`SerenaText`, `SerenaImage`, `SerenaMermaid`, `SerenaI18n`):* Delete `EmbeddedVectorFont*` (`-807` LOC) and replace `75` `any FontFace` with concrete `SFNTFontFace`; delete `UnicodeSegmentation.swift` (`-311` LOC) and unify script tables; delete `MipmapChain.swift` (`-237` LOC) and unwired `APNGDecoder` (or wire); execute **`D2` Step 1** (eliminate silent runtime Homebrew `dlopen` split-brain, preserve minimal `cmap`/`hmtx` fallback for `--disable-default-traits`, and swap to static SE-0482 `CHarfBuzzBin` + delete `3,564` LOC partial pure-Swift OpenType shaping once `CHarfBuzzBin` is published in `serena-deps 0.1.3` or Doc 21's `publish-binary-deps.yml`, with UAX #9 BiDi tracked explicitly); invert `MarkdownView` -> `SerenaMermaid` via pluggable `codeBlockRenderer` hook and remove `SerenaMermaid`/`SerenaI18n` from default `Serena` umbrella.
  - *Implementer C3 (`SerenaKit` -> `SerenaCode`/`SerenaMarkdown`, `SerenaUI`, `Macros/Package.swift`, `SerenaPerf`, `SerenaInspector`, `SerenaCLIKit`, `Examples/*`, `Serena.docc/`):* Execute **`D4`** (delete all 8 duplicate `SerenaKit` widget families + `BuiltInIcon`/`IconRasterCache` `-2,100` LOC, dissolve `SerenaKit` into `SerenaUI` + opt-in `SerenaCode`/`SerenaMarkdown`, migrate `Examples/*` & DocC links); execute **`D3`** (move Phase 48 `SerenaMacros` + `SerenaMacrosTests` into isolated `Macros/Package.swift` and remove `swift-syntax` from root `Package.swift`); delete dead `DynamicViewReloader` (`-362` LOC), `PackageOptions+PluginRouting` (`-286` LOC, slim `SerenaPlugin.swift` `-334` LOC), `ShaderABIValidator`/`GPUTestEnvironment` out of prod `SerenaGPU`, and `ScalarTrack`/`SerenaTheme`; wire or delete `KnobsHUDOverlay`, `PerfHUDOverlay`/`ProductionDiagnostics`, `PixelBlame`; move `serena-bench` workloads out of `SerenaPerf` library into the single surviving `serena-bench` executable target (keeping `ci.yml`'s `--check-alloc` step green).
- **Exit Gate:** Net reduction of **>22,000 LOC** in `Sources/` (including ObjC elimination from Phase B), zero dead `Package.swift` target dependencies, zero `swift-syntax` in root `Package.swift`, `build-docs.sh --strict` + full test suite + all `Examples/` apps green.

### Phase D — God-Object Decomposition, State Machine Migration, & Symbol Pack `#embed`
- **Scopes:**
  - *Implementer D1 (`SerenaCore`, `SerenaRuntime`):* Refine `SerenaCore.StateMachine` (`PureStateMachine` + `StateMachineRunner`); decompose `RenderPipeline` (`5.7k` LOC) into `ScrollCoordinator` (with `ScrollInteractionMachine` + `ScrollBarFadeMachine`), `SceneEncoder`, `RetainedSceneTree`, and thin `RenderPipeline`; decompose `AppSession` (`4.3k` LOC) into `SubtreeReconcileCache`, `AppTextEmitter`, `AppImageManager`, `MatchedGeometrySolver` (deleting global `static var activeLayoutSession`); flatten `RetainedNode` double-`Cold` and simplify `MotionScene` lane tables.
  - *Implementer D2 (`SerenaUI`, `CSerenaSymbols`):* Decompose `SerenaAppHost` (`6.7k` LOC) into `PointerArena` (`StateMachine`-backed), `TextSelectionCoordinator`, `LifecycleCoordinator`, `GeometryPreferenceStore`, `CommitTableIndex`; split `StylePatch` into 4 lazy sub-structs & remove 16 duplicated typography fields; demote ~34 cold `EnvironmentValues` keys onto `EnvironmentKey`; collapse 6 `Any*Style` boxes; convert `StarterSymbolPack*.swift` (`2,963` LOC) to C23 `#embed` binary table in `CSerenaSymbols`.
  - *Implementer D3 (`SerenaText`, `SerenaImage`, `SerenaCLIKit`, `SerenaInspector`):* Adopt `FontLoadMachine` (`Attempt`-fenced) in `TextSystem`, `MCPConnectionMachine`/`DevLoopMachine`/`FileWatcherMachine` in `SerenaCLIKit`, `InspectorServerMachine`/`Codable` payloads in `SerenaInspector`; modernize `SerenaImage` hot decoders to `Span<UInt8>` + `InlineArray<64, ...>`; delete `ArgumentParserErrorMapper` and adopt typed `ArgumentParser` options; fix `.deb` real DEFLATE compression in `SerenaCLIKit` (`D6`) and spike-verify `FoundationEssentials.PropertyListDecoder` on Linux `swift:6.4` before retiring `PackageArtifacts+PlistParser.swift`.
- **Exit Gate:** Zero God-types exceeding ~1,500 LOC across extensions; `SerenaUI` contains **0** `unsafe` keywords and **0** `Darwin`/`Glibc`/`Musl`/`WinSDK`/`ucrt` imports; every timed/modal/retry loop uses `SerenaCore.StateMachine`; `0` cumulative steady-frame allocations preserved.

### Phase E — `public` -> `package` Surface Lockdown & Umbrella Slimming
- **Scopes:**
  - All modules: systematically demote internal cross-module types from `public` to `package` (or `internal`), stripping `SourceProvenance` clutter from user-facing signatures where appropriate, and slimming `Sources/Serena/Serena.swift` to export only the clean app-facing contract (`SerenaCore`, `SerenaUI`, `SerenaDesktop`).
- **Exit Gate:** `public` declaration count across `Sources/` reduced by **>= 50%** (from `6,546` to `< 3,200`); strict DocC build (`--warnings-as-errors`) passes cleanly with clean landing pages.

### Phase F — 100% Swift-Native Repo Hygiene, Examples Extraction, `serena-bench` Split, & Truthful Docs
- **Scopes:**
  - *Orchestrator & Implementer F1:* Move the 7 UI `Examples/` apps into `Examples/Package.swift` (removing UI example products & `NIOHTTP1` from root `Package.swift`; keep a single internal `serena-bench` executable target or invoke via `--package-path Examples` and update `.github/workflows/ci.yml:164-177,211-221` for `serena-bench --check-alloc` and `serena-studio` `.app` packaging); execute **`D5`** (extract cross-framework `Benchmarks/{RuneBench,SwiftUIBench,run.sh,results}` into the dedicated `serena-bench` companion repo); delete `scripts/fetch-webgpu.sh`; replace `scripts/compile-metallib.sh`'s regex scraping with a Swift command importing `SerenaMetal`; deduplicate `scripts/build-docs.sh` vs `vercel.json` and align `.spi.yml`; update `README.md`, `ARCHITECTURE.md`, `PLAN.md`, `Serena.docc/`, `docs/`, `llms.txt`, `llms-full.txt`, and `.agents/skills/serena/` to match the cleaned architecture with zero factual drift.
- **Exit Gate:** **Zero `.m`, `.rs`, `Cargo.toml`, `Cargo.lock`, embedded Python, or Perl files anywhere in the repository**; root `swift build`, `SERENA_REQUIRE_GPU=1 swift test`, `Examples/` build, `Macros/` test, `scripts/build-docs.sh --strict`, and Linux `swift:6.4` + macOS CI 100% green. Serena is now clean, minimal, 100% Swift-native, and ready for Doc 21 (`0.1.0` Public Launch + `CHarfBuzzBin`) followed by Doc 22 (`0.2.0` Live Hot Reload).

## 11. Execution record

Sections 1–10 describe the baseline, decisions, and planned gates. Use the
[architecture map](../ARCHITECTURE.md) for current module ownership and the
[integration checks](../PLAN.md#integration-checks) to reproduce local verification.

- **Boundaries:** `Serena` exports `SerenaCore`, `SerenaUI`, and `SerenaDesktop`.
  The seven apps in [Examples](../Examples/Package.swift) compile as external consumers.
  [Macros](../Macros/Package.swift) owns SwiftSyntax. The Swift allocation benchmark stays
  in the root package; cross-framework comparisons live in the local `serena-bench` sibling.
- **State and ownership:** Frame encoding, retained nodes, scroll handling, and app-side
  reconciliation have separate owners. Font loads and asynchronous services fence stale
  completions. The CLI and app tooling share native file watching, including atomic saves.
  Bounded reads and dynamic library handles live in `SerenaCore`.
- **Source audit:** The `Sources/` change from `03484c9` removes over 30,000 net lines of
  Swift, C, Objective-C, and headers, counting added files. The declaration count below is
  2,538 against 6,689 at that revision. It measures selected declaration forms, not all
  exported symbols. The source audit also counts 18 `@unchecked Sendable` conformances and
  three `Task.detached` sites. There are no Objective-C sources or C stubs.

```sh
pattern='^[[:space:]]*public (struct|enum|class|protocol|func|var|let|typealias|actor) '
git grep -hE "$pattern" 03484c9 -- 'Sources/*.swift' | wc -l
git grep --untracked -hE "$pattern" -- 'Sources/*.swift' | wc -l
```

The [Linux property-list spike](20-property-list-decoder-spike.md) shows why packaging
keeps its strict XML parser. Swift shaping is deterministic by default; dynamic HarfBuzz
requires `SERENA_SHAPER=harfbuzz`. Static HarfBuzz distribution and full bidirectional
run segmentation belong to Doc 21.

**Local verification (Swift 6.4.3):** The default macOS suite, the required Metal + WebGPU
suite, and the required Linux Lavapipe suite passed. Both release checks measured zero net
bytes over 120 ticks. macOS also measured zero cumulative allocations; Linux does not expose
that counter. All five starter templates passed their tests in default and slim modes.
The slim executable's `otool -L` output excluded WebKit, AVFoundation, and CoreMedia. Strict DocC conversion, the macro
suite, external consumer tests, and signed Studio app verification passed.

The ARM64 Linux toolchain's `libswift_Concurrency.so` has a `DT_NEEDED` dependency on
`libdispatch.so`. The Linux packaging check builds with `--static-swift-stdlib` and keeps
the strict `ldd` audit. The SwiftPM plugin produced a verified release tarball; its extracted
`AppRun --help` succeeded. Configuration uses only environment and in-memory providers, so
it does not need the JSON provider's full Foundation dependency.

**Open gates:** A [live display-link run](macos-window-display-link.md) requires a desktop
with an active screen clock. Local ARM64 Linux tests use Lavapipe with `BundledSDL3` and
`BundledWGPU`; the bundled Linux AccessKit artifact targets x86-64. These runs do not
substitute for the Linux and macOS GitHub Actions jobs on the submitted revision.

