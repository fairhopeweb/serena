# 24: State-preserving live Swift hot reloading (`serena dev --hot`)

**Status:** Post-launch proposal. Start after [Doc 23: Public launch](23-going-public-and-self-hosted-binaries-plan.md).

**Baseline Audited:** Serena (`Sources/SerenaTooling/HotReloadHost.swift`, `DevRunner.swift`, `DevRunner+Loop.swift`, `Sources/SerenaUI/State.swift`, `AppHost.swift`, `DesktopWindowLoop.swift`, `Package.swift`)  
**Goal:** Deliver true sub-second, state-preserving live Swift hot reloading in `serena dev --hot` on macOS and Linux (with a clear Windows `LoadLibraryW` path), turning Serena's existing `DynamicViewReloader` and `StructuralPath`-keyed `ViewStateStore` into a first-class interactive and coding-agent superpower.

---

## 1. Executive Summary & Why Serena Can Do Hot Reload Better

Today, `serena dev` (`Sources/SerenaTooling/DevRunner+Loop.swift:48-52, 280-310`) polls `Sources/` every 250 ms: edits to `tokens.json` hot-reload in place via `TokenPatchLoader`, whereas any `.swift` edit compiles the full binary and restarts the child process via `SIGTERM`, losing window placement, scroll position, navigation stack, open popovers, and `@State`. Meanwhile, `DynamicViewReloader` (`Sources/SerenaTooling/HotReloadHost.swift:140-454`) — an isolated `@safe` `dlopen`/`dlsym`/`dlclose` loader with staged unique-path binary copies — is already built and tested, yet has **zero production callers**.

Compared to native-widget adapters like SwiftCrossUI (which must bridge Swift hot reload across native `AppKit`/`GTK` widget hierarchies and require `@HotReloadable`/`#hotReloadable` macros), Serena has four major structural advantages:

1. **Centralized host-owned state:** `@State` and `@FocusState` already live outside `View` structs inside `SerenaAppHost.subtreeCache.viewStateStore` (`Sources/SerenaUI/State.swift:178-212`), keyed by `StructuralPath`.
2. **Host-owned rendering & motion state:** The SDL3 window, Metal/WebGPU pipelines, glyph/image atlases, `ScrollView` offsets, `MotionScene` tracks, and `SerenaInspector` socket all live in the host runtime — never torn down on view reload.
3. **Zero native-widget reconciliation mismatch:** Swapping the root `AnyView` factory simply replaces `host.root` (`Sources/SerenaUI/AppHost.swift:19-23`), runs one incremental `@AppActor` commit, and transitions cleanly into the existing `@RenderActor` pipeline (even animating layout deltas smoothly if desired).
4. **Live MCP & agent loop synergy:** Coding agents connected to `serena dev --hot` over MCP (Doc 18) can edit Swift views and inspect updated pixels over the same persistent socket with zero window flicker, zero focus steal, and zero reconnect churn.

---

## 2. Solving the Hard Swift Systems & ABI Problems

Compiled Swift hot reloading fails in subtle ways if three runtime constraints are ignored. Serena's design solves each explicitly before writing tooling glue:

### 2.1 Avoiding Duplicate Swift Runtime Metadata (Single Shared `SerenaDevRuntime` Dylib)
**The trap:** If the host executable and the reloaded view `.dylib`/`.so` both statically link `SerenaUI` / `SerenaRuntime`, the process loads **two copies** of `SerenaUI`'s type metadata, protocol conformance tables, `@AppActor` executor singleton, and `EnvironmentValues` key IDs (`ObjectIdentifier`). Any `as?` cast, `AnyView` handoff, or `@AppActor` isolation check across the boundary will fail or corrupt state.

**The solution:**
- Introduce a dev-only dynamic library linkage mode controlled by `serena dev --hot` (via a SwiftPM trait / environment toggle, e.g. `SERENA_HOT_RELOAD_DYLIB=1`, kept strictly out of Release builds so production binaries remain statically linked and dead-stripped per Doc 08).
- Under `--hot`, `Serena` (`SerenaCore..SerenaKit`) builds once as a **single dynamic library** (`libSerena.dylib` / `libSerena.so`), and both:
  1. the lightweight host runner executable (owning `DesktopWindowLoop`, `SerenaAppHost`, `App` models, `SerenaInspector`, and GPU/SDL3 contexts), and
  2. the hot-reloaded user UI patch library (`lib<Product>HotPatch_<gen>.dylib` / `.so`)
  link dynamically against that exact same `libSerena` image.
- Result: One `AppActor`, one `EnvironmentValues` key space, one `View` protocol conformance table, and **incremental rebuilds only recompile changed user view files** (never re-linking `Serena`, `SDL3`, `wgpu-native`, or `AccessKit`).

### 2.2 Stable Cross-Dylib Entrypoint ABI (`@c` C-ABI Boundary)
To keep `.strictMemorySafety()` intact and avoid fragile Swift mangled-name lookups across builds:
- The hot-reload boundary exports a tiny, versioned C-ABI entrypoint (expanding on `HotReloadHost.swift:142-145`):
  ```c
  // Protocol version guard prevents ABI drift between host and patch dylib.
  int32_t serena_hot_reload_abi_version(void);
  int64_t serena_hot_reload_revision(void);

  // Returns an unmanaged retained box wrapping `HotReloadModuleEntry`
  // (factory closure `@AppActor (HotReloadContext) -> AnyView` + build metadata).
  void *serena_hot_reload_create_entry(void);
  ```
- On the Swift side, `DynamicViewReloader` validates `abi_version == currentABIVersion`, takes ownership of the `Unmanaged<HotReloadModuleEntry>` inside a single `@safe` leaf function, and pins the `LibraryHandle` alive for as long as any view or closure from that generation can still execute!

### 2.3 Safe Dylib Lifetime & No Use-After-`dlclose`
**The trap:** Calling `dlclose()` on generation `N-1` while a detached `Task`, `.task(id:)`, `@Observable` callback, or retained closure from generation `N-1` still points into its `__TEXT` segment crashes with `EXC_BAD_ACCESS` / `SIGSEGV`.

**The solution:**
- **Never eagerly `dlclose()` reloaded Swift dylibs during an active dev session** (or defer unload until a generation's refcount reaches zero after cancelling all `.task`s and completing a full commit + render drain).
- In practice, keeping generation handles in an append-only `loadedGenerations: [LibraryHandle]` table during a dev session (matching `InjectionIII` and Swift Bundler's safety model) costs only a few hundred KB of mapped code per reload, completely eliminates use-after-`dlclose` crashes, and automatically reclaims all memory when the dev session exits or performs a clean fallback restart (e.g., after an explicit reload-count ceiling such as 200 reloads or on host-model edits).
- Continue staging each reload to a unique temp path (`serena-hot-reload-<pid>-<gen>-<nonce>.dylib|.so` inside workspace `.serena/hot/`, cleaned up on exit) so `dyld` / `ld.so` never return a cached handle for an overwritten inode.

---

## 3. Two-Tier State Preservation Architecture

### Tier 1 — Host-Owned State Outside the Reload Boundary (100% Zero-Loss)
Anything owned outside the reloaded view target stays live in memory without serialization:
- Long-lived `@Observable` app models, services, network/DB handles, and `AppStorageStore` (Doc 19) injected via `.environment(model)`.
- Active `DesktopWindowLoop` windows, window frames, GPU pipelines, font/image/symbol caches, `ScrollView` scroll offsets, and `MotionScene` tracks.
- Active `SerenaInspector` UDS/TCP socket and connected MCP clients.

### Tier 2 — `ViewStateStore` Preservation Inside Reloaded Views
Inside a reloaded view dylib, Swift generates **new type metadata pointers** for any struct/enum declared inside that reloaded module, while stdlib and `Serena` types (`Int`, `Double`, `Bool`, `String`, `Color`, `Set<String>`, `UUID`, etc.) retain identical type metadata from the shared `libSerena` / Swift stdlib image!

Extend `ViewStateStore` (`Sources/SerenaUI/State.swift:178-212`) with a reload-aware `StateBox` protocol:
1. **Direct zero-copy adoption for stable-metadata types:** If `StateBox<Value>` matches the existing `Value.self` type metadata at `(StructuralPath, slot)` (true for all stdlib / `Serena` / host-module types), adopt the existing `StateBox<Value>` directly — preserving live `Observation` subscriptions and zero allocations.
2. **Automatic `Codable` JSON snapshot round-trip for user-defined types:** Before swapping to generation `N+1`, `ViewStateStore.captureReloadSnapshot()` encodes every `StateBox<Value>` whose `Value: Codable` into `[StateSlotKey: [UInt8]]` (keyed by `(StructuralPath, propertyName, slot)` using `FoundationEssentials` `JSONEncoder`). When generation `N+1` mounts its `@State` properties, any mismatched metadata slot attempts `JSONDecoder().decode(Value.self, from: bytes)` by property name first (so reordering `@State` properties preserves values!) and then by slot index.
3. **Graceful fallback on schema change:** If a user changes a `@State` property's type or deletes a required `Codable` field, decoding fails cleanly, logs a structured `hot_reload.state_reset` info line, and initializes the property with `makeInitial()` — never crashing.
4. **Identity-safe `@FocusState` & `NavigationPath`:** Back `@FocusState` restoration through the same `(StructuralPath, propertyName)` key so keyboard focus stays in the active `TextField` across code edits!

---

## 4. Zero-Macro Ergonomics (Plus Optional `@HotReloadable` Sugar)

Unlike SwiftCrossUI — which requires importing `SwiftBundlerRuntime` and annotating apps with `@HotReloadable` + `#hotReloadable` macros — Serena can make hot reload work with **zero macros required**:

### 4.1 Recommended Convention: Split App Shell vs. Reloadable UI Target (Auto-Scaffolded)
`serena init` (and `serena dev --hot`) supports two clean modes:
1. **Explicit Reloadable View Module (zero magic, fastest builds):**
   - `MyApp` executable target contains `@main struct MyApp: App`, persistent `@Observable` models, and `Window(...) { HotReloadRoot(id: "main") { ContentView() } }`.
   - `MyAppUI` library target contains views (`ContentView`, components, screens).
   - When `serena dev --hot` detects edits inside `MyAppUI`, it rebuilds **only `MyAppUI`** into a thin patch dylib (`< 400–800 ms` incremental Swift build), sends a `hot_reload.apply` RPC/signal to the running app, and swaps `HotReloadRoot` in place!
   - When `serena dev --hot` detects edits in `MyApp` (host models / `App` struct layout / `Package.swift`), it classifies the edit as a **structural host edit** and automatically triggers a clean, fast process restart — preventing memory-layout UB completely!
2. **Single-Target Zero-Config Mode (`serena dev --hot` on existing single-target apps):**
   - `serena dev --hot` inspects the package graph via `swift package dump-package`. If a view file is marked or sits inside a `HotReloadBoundary { ... }` closure (or uses opt-in `@HotReloadable` from `SerenaMacros`, Doc 19), `DevRunner` synthesizes a tiny hidden patch wrapper in `.serena/hot/PatchShim.swift`, compiles only the changed view sources against the host's `.swiftmodule`, and swaps the closure cleanly.
   - If an edit touches a host type's stored memory layout (detected via Swift compiler/AST diff or `swift-symbolgraph`/mangled layout hash), `DevRunner` safely falls back to cold restart and prints why (`"Host model layout changed — restarted cleanly in 1.1s"`).

---

## 5. `HotReloadMachine` State Machine, Native Watchers, & Error Overlay

Per `AGENTS.md` Invariant 5, hot-reload orchestration uses an explicit `SerenaCore.StateMachine` with `Attempt` fencing tokens rather than ad-hoc timers or booleans:

### 5.1 `HotReloadMachine` States & Transitions
- **States:** `.idle(generation: Int)` -> `.debouncing(attempt: Attempt, paths: [String])` -> `.building(attempt: Attempt, target: ReloadKind)` -> `.swapping(attempt: Attempt, dylibPath: String)` -> `.errorBanner(generation: Int, diagnostics: [BuildDiagnostic])` / `.restarting(attempt: Attempt)`.
- **Fencing (`Attempt`):** Saving a file while generation `N+1` is compiling cancels the in-flight `Subprocess` build immediately and bumps `Attempt`, discarding stale build outputs cleanly.
- **Native OS File Watching (aligning with Doc 18 Phase E):**
  - Upgrade `DevRunner+Loop.swift:49` from 250 ms polling walks to native OS event streams (`FSEvents`/`kqueue` on macOS, `inotify` on Linux, `ReadDirectoryChangesW` on Windows) with a 30 ms coalescing debounce for `< 50 ms` save-to-build-start latency.
  - Partition changes cleanly into 3 lanes:
    1. `tokens.json` -> instant `< 20 ms` `TokenPatchLoader` theme apply (zero compile).
    2. Reloadable view `.swift` files -> incremental dylib compile + in-place `SerenaAppHost` swap (`< 1 s`).
    3. Host `App`/model/`Package.swift`/C-leaf files -> graceful restart.

### 5.2 Non-Destructive In-Window Build Error Overlay
When a Swift edit fails to compile:
- The running app **stays alive at the last working generation** (preserving all live state).
- `DevRunner` pushes parsed compiler diagnostics (`file`, `line`, `column`, `message`) over the live inspector channel to the app.
- `SerenaAppHost` renders a sleek, dismissible floating diagnostic banner in the overlay layer (auto-clearing the instant the next build succeeds).

### 5.3 Live Inspector & Coding-Agent MCP Integration
Connect `serena dev --hot` directly into Doc 18's `SerenaInspector` & `MCPBridge`:
- **Persistent connection:** Because the app process never exits on view edits, `serena_capture_png`, `serena_tree_dump`, `serena_layout_explain`, and `serena_pick_pixel` work immediately with zero socket drop or reconnect delay.
- **New inspector / MCP events & tools:**
  - `hot_reload.apply` (internal RPC from `DevRunner` -> running app with staged dylib path + generation + diagnostics).
  - `serena_dev_status`: Returns current mode (`hot` / `restart`), active `generation`, last reload duration (`compileMs`, `swapMs`), preserved vs. reset `@State` count, and any active compiler diagnostics.
  - `serena_dev_reload`: Explicitly triggers a hot-reload or clean-restart cycle and awaits `generation` advancement (giving coding agents a deterministic barrier: edit file -> `serena_dev_reload` -> `serena_capture_png`).

---

## 6. Platform Support Matrix

| Platform | Dynamic Loader | File Watcher | Target Status |
| --- | --- | --- | --- |
| macOS (arm64 / x86_64) | `dlopen(..., RTLD_NOW \| RTLD_LOCAL)` + staged `.dylib` + ad-hoc `codesign -s -` on arm64 | `FSEvents` / `kqueue` | Phase A–B (Primary) |
| Linux (x86_64 / aarch64) | `dlopen(..., RTLD_NOW \| RTLD_LOCAL)` + staged `.so` + `$ORIGIN` rpath | `inotify` | Phase A–B (Primary) |
| Windows (x86_64) | `LoadLibraryW` / `GetProcAddress` + staged `.dll` (`DynamicViewReloader` Win32 branch) | `ReadDirectoryChangesW` | Phase D (Follow-up) |

> **macOS arm64 Note:** Apple Silicon enforces valid code signatures on `dlopen`'d `.dylib` files. After staging a copy to `.serena/hot/`, `DynamicViewReloader` / `DevRunner` must ensure the staged dylib carries a valid ad-hoc signature (`codesign --force --sign - <staged.dylib>`) before `dlopen` (avoiding `CS_INVALID` kills on macOS).

---

## 7. Prioritized Implementation Roadmap

### Phase A — Shared Dev Runtime Linkage & `ViewStateStore` Reload Snapshotting (P0)
- **Targets:** `Package.swift`, `Sources/SerenaUI/State.swift`, `Sources/SerenaUI/AppHost.swift`, `Sources/SerenaTooling/HotReloadHost.swift`
- Add dev-only dynamic library trait/mode (`SerenaHotReload`) exporting a single shared `Serena` image so host and patch dylibs share identical Swift metadata and `@AppActor`.
- Extend `StateBox` and `ViewStateStore` with `captureReloadSnapshot()` / `restoreFromReloadSnapshot()` (zero-copy direct adoption for stable metadata + `Codable` property-name round-trip + graceful `makeInitial()` fallback).
- Upgrade `DynamicViewReloader` with `abi_version` validation, `HotReloadModuleEntry` `@safe` unboxing, append-only dev-session generation pinning (zero use-after-`dlclose`), and macOS arm64 ad-hoc signing check.
- **Exit Gate:** Real in-process Swift Testing proof compiles a real temporary Swift patch dylib v1 -> loads into `SerenaAppHost` -> mutates `@State` (`Int` + custom `Codable` struct) -> compiles patch dylib v2 changing layout/text/colors -> swaps in place -> verifies updated pixels via `SerenaRef` + preserved `@State` + zero crashes on macOS and Linux CI.

### Phase B — `HotReloadMachine`, Native File Watchers, & `serena dev --hot` (P0)
- **Targets:** `Sources/SerenaTooling/DevRunner*`, `Sources/SerenaUI/DesktopWindowLoop*`, `Sources/SerenaInspector/`
- Implement `HotReloadMachine` (`SerenaCore.StateMachine` + `Attempt` fencing), native `FSEvents`/`inotify` watchers (`< 50 ms` debounce), and 3-lane change classification (tokens vs. hot-patch vs. host restart).
- Wire `hot_reload.apply` into `SerenaInspector` + `DesktopWindowLoop` (working for both slim `App` apps in dev mode and `ToolingApp`), plus the non-destructive in-window compiler error overlay banner.
- **Exit Gate:** End-to-end `serena dev --hot` integration test edits a Swift view file, completes reload in `< 1.5 s` warm without restarting PID or closing the window, verifies broken Swift shows the error banner without killing the app, and recovers cleanly on the next valid save.

### Phase C — Zero-Config Templates, Opt-In `@HotReloadable`, & MCP Agent Loop (P1)
- **Targets:** `Sources/SerenaTooling/ProjectScaffolder*`, `Sources/SerenaTooling/MCPBridge*`, `Sources/SerenaMacros/`
- Update `serena init` templates with clean host/UI boundary scaffolding ready for `serena dev --hot` out of the box (and optional `@HotReloadable` convenience macro in `SerenaMacros`).
- Wire `serena_dev_status` and `serena_dev_reload` into `MCPBridge` so coding agents get a deterministic edit -> hot-reload -> `serena_capture_png` loop over a single persistent socket.
- **Exit Gate:** Automated MCP agent-loop test runs edit -> `serena_dev_reload` -> `serena_capture_png` with unchanged child PID and verified visual delta.

### Phase D — Windows `LoadLibraryW` & `ReadDirectoryChangesW` Parity (P2)
- **Targets:** `Sources/SerenaTooling/HotReloadHost.swift`, `DevRunner*`
- Implement Win32 `LoadLibraryW`/`GetProcAddress` staging and `ReadDirectoryChangesW` watcher, plus Windows CI verification once Windows `swift test` execution (Doc 18 Phase C) is green.
- **Exit Gate:** Windows `DynamicViewReloader` v1 -> v2 swap test passes on Windows CI.
