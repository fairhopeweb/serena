# 19 — App Glue, Lifecycle Environment, Scoped Native Surfaces, & Opt-In `@Entry` Macro Plan

**Status:** Built & Verified (Phases 46–49)  
**Baseline Audited:** Serena (`SerenaUI`, `SerenaHost`, `SerenaCore`, `SerenaA11y`, `SerenaTooling`, `CSerenaMacDesktop`, `SerenaMacros`, `Package.swift`)  
**Scope:** `@AppStorage`, deep links (`.onOpenURL`) + outbound `openURL` / `revealFile` + `AppMetadata`, `@Environment(\.scenePhase)` & `deviceClass`, scoped `NativeSurfaceView` / `WebView`, and opt-in `SerenaMacros` (`@Entry`)  
**Goal:** Close the highest-leverage everyday app-integration gaps identified in our cross-framework audit against SwiftCrossUI without compromising Serena's pure-Swift 6.4+ memory safety, zero-legacy-Apple-import policy, or macro-free default `import Serena` compile times.

---

## 1. Executive Summary & Architectural Principles

Serena's rendering, layout, virtualization, and verification stack already outpaces native-widget adapters on performance and visual fidelity, and Docs `15–18` cover layout/chrome fidelity, expressive motion/overlay panels, core OS dialogs/menus/HarfBuzz/memory, and packaging/docs/agent tooling. However, five practical pieces of everyday app glue are still absent from both the codebase and Docs `15–18`:

1. **Persistent preferences (`@AppStorage` + `AppStorageProvider`):** No declarative disk-backed preference property wrapper; apps must hand-roll file persistence.
2. **URL & file-manager shell integration (`.onOpenURL`, real `openURL`, `revealFile`, `AppMetadata`):** `OpenURLAction.default` (`Sources/SerenaUI/ControlStyles.swift:20`) is a no-op even on live desktop windows, incoming OS deep-link URLs cannot reach views, there is no `revealFile` action, and runtime apps cannot read `serena.json`/bundle metadata.
3. **Lifecycle & form-factor environment (`scenePhase`, `deviceClass`):** `EnvironmentValues` (`Sources/SerenaUI/EnvironmentValues.swift:25-37`) exposes `colorScheme`, `viewportSize`, and `safeAreaInsets`, but lacks `scenePhase` (`.active`/`.inactive`/`.background`) and `deviceClass` (`.desktop`/`.tablet`/`.phone`/`.tv`).
4. **Scoped native surface escape hatch (`NativeSurfaceView` + `WebView`):** No way to host a single native child surface (OAuth/billing `WebView`, PDF, map, platform video) inside a Serena layout rect.
5. **Opt-in `@Entry` macro (`SerenaMacros`):** Writing custom `EnvironmentValues` or `AppStorageValues` keys requires manual `EnvironmentKey` boilerplate, while default `import Serena` must remain `swift-syntax`-free.

### Non-Negotiable Invariants
- **Zero legacy Apple UI imports in Swift:** All Cocoa/Win32/WebKit/XDG/DBus interop lives inside small C/ObjC leaf targets (following `Sources/CSerenaMacScroll/` + `Sources/SerenaHost/SDL3WindowChrome.swift`) behind `@safe` pure-Swift wrappers and protocols.
- **Portable `FoundationEssentials` only:** `@AppStorage` never depends on `UserDefaults` / `CoreFoundation` / `libFoundationICU` on Linux or Windows.
- **Deterministic headless testability:** Every feature ships an explicit in-memory / mockable driver wired into `SerenaAppHost` and `HeadlessSession` so `Swift Testing` suites never spawn browsers, touch user home directories, or instantiate real OS webviews.
- **Zero-macro default build:** `@Entry` lives in an opt-in `SerenaMacros` library product (`swift-syntax` never enters the default `Serena` dependency graph).

---

## 2. `@AppStorage` & Pure-Swift `AppStorageProvider`

### 2.1 Current Gap
`SerenaUI/State.swift:175-287` provides `StructuralPath`-keyed `@State` and `@FocusState` backed by `@AppActor @Observable StateBox<Value>`, but there is no cross-launch preference persistence layer.

### 2.2 Public API Design (`SerenaUI`)
- **`AppStorageProvider` protocol (`Sendable`):**
  - `func loadRaw(forKey key: String) -> [UInt8]?`
  - `func saveRaw(_ bytes: [UInt8]?, forKey key: String) throws`
  - `func removeAll() throws`
- **Built-in providers (zero `UserDefaults` / zero `CoreFoundation`):**
  - `FileAppStorageProvider`: Atomic JSON store (`FoundationEssentials` `JSONEncoder`/`JSONDecoder` + write-temp-and-rename via `swift-system`) rooted in OS-standard preference directories resolved from `AppMetadata.identifier`:
    - macOS: `~/Library/Application Support/<identifier>/preferences.json`
    - Linux: `$XDG_CONFIG_HOME/<identifier>/preferences.json` (fallback `~/.config/<identifier>/preferences.json`)
    - Windows: `%APPDATA%\<identifier>\preferences.json`
  - `MemoryAppStorageProvider`: Deterministic `Mutex<[String: [UInt8]]>` store used automatically by `HeadlessSession` and `SerenaAppHost` tests (and injectable via `.appStorageProvider(_:)`).
- **`AppStorageKey` & `AppStorageValues`:** Typed key protocol mirroring `EnvironmentKey` (`associatedtype Value: Codable & Sendable & Equatable`, `static var key: String`, `static var defaultValue: Value`), enabling strongly typed `@AppStorage(\.sidebarWidth)` in addition to string keys `@AppStorage("sidebarWidth")`.
- **`@AppStorage<Value: Codable & Sendable>` property wrapper:**
  - Backed by a shared per-provider `@AppActor @Observable` `AppStorageStore` keyed by `(providerID, key)` so multiple views reading the same key stay synchronized automatically and trigger fine-grained SE-0506 `ObservedSubtree` invalidation on writes.
  - Projects `Binding<Value>` (`$setting`) for direct use with `Toggle`, `Slider`, `Picker`, and `TextField`.
  - Coalesces rapid disk flushes (e.g., dragging a `Slider` bound to `@AppStorage`) via a bounded debounce (e.g., 150 ms) plus an immediate flush on `scenePhase` -> `.background` and clean window teardown.
  - On decode failure or schema drift, logs a structured `swift-log` warning and safely returns `defaultValue` without corrupting sibling keys.
- **Environment wiring:** `@Environment(\.appStorageProvider)` + `.appStorageProvider(_:)`.

---

## 3. Deep Links (`.onOpenURL`), Live `openURL` / `revealFile`, & `AppMetadata`

### 3.1 Current Gap
- `Sources/SerenaUI/ControlStyles.swift:20` hardcodes `OpenURLAction.default = OpenURLAction { _ in }`, even inside live `DesktopWindowLoop` sessions.
- `Sources/SerenaHost/HostEvents.swift:292-306` has `fileDrop(FileDropEvent)` but no `openURL` host event.
- No OS `revealFile` action exists, and no runtime `AppMetadata` bridges Doc 18's `serena.json` / packaged `Info.plist` into `EnvironmentValues`.

### 3.2 Outbound `openURL` & `revealFile` (`SerenaHost` + `SerenaUI`)
- Keep `OpenURLAction.default` as a safe no-op for headless tests, and inject a live `DesktopShellActions` bridge inside `DesktopWindowLoop` (`Sources/SerenaUI/DesktopWindowLoop.swift`):
  - **Outbound `openURL(URL)`:** Validates `url` through `SerenaURLSanitizer` (allowing explicit app-declared schemes + `https`/`http`/`mailto`), then dispatches via thin OS leaves:
    - macOS: `serena_mac_open_url` (`NSWorkspace.sharedWorkspace.openURL:`) inside the macOS C/ObjC shell leaf.
    - Linux: `xdg-open` via `Subprocess` (or `org.freedesktop.portal.OpenURI` D-Bus call when sandboxed in Flatpak).
    - Windows: `ShellExecuteExW(L"open", ...)` in a thin Win32 C leaf.
  - **`RevealFileAction` (`@Environment(\.revealFile)`):** Highlights a local file path in the OS file manager (rejecting non-file URLs and NUL bytes):
    - macOS: `NSWorkspace.sharedWorkspace.activateFileViewerSelectingURLs:`.
    - Linux: `org.freedesktop.FileManager1.ShowItems` (fallback to `xdg-open` on the parent directory).
    - Windows: `SHOpenFolderAndSelectItems` / `explorer.exe /select,`.

### 3.3 Incoming Deep Links (`.onOpenURL(perform:)`)
- **Host event & OS ingress (`SerenaHost`):**
  - Add `HostEvent.openURL(String)` to `Sources/SerenaHost/HostEvents.swift:292`.
  - macOS: Install a `kInternetEventClass`/`kAEGetURL` Apple Event handler in the macOS C/ObjC leaf before `SDL` event pumping begins, buffering cold-launch URLs received prior to the first window frame and pushing them into a thread-safe queue woken via `SDL3WakeHandle`.
  - Linux / Windows: Parse URI arguments from launch `argv` matching declared `AppMetadata.urlSchemes`, plus optional single-instance local-socket / named-pipe handoff so clicking a second link focuses the running instance instead of spawning a duplicate process.
- **View & Scene Routing (`SerenaUI`):**
  - Add `View.onOpenURL(perform action: @escaping @AppActor (URL) -> Void)` backed by an internal preference/handler table collected during lowering (matching `PreferenceValues` in `Sources/SerenaUI/PreferencesAndModifiers.swift:69-102`).
  - Support `OpenURLAction.Result` (`.handled` / `.systemAction` / `.discarded`) and automatic bring-window-to-front on handled URLs.
  - Expose `SerenaAppHost.dispatchOpenURL(_ url: URL)` and `HeadlessSession.openURL(_ url: URL)` for deterministic unit tests.

### 3.4 Runtime `AppMetadata` (`SerenaCore` + `SerenaUI`)
- Add `public struct AppMetadata: Sendable, Equatable, Codable` (`identifier`, `displayName`, `version`, `build`, `urlSchemes: [String]`, `bundleResourceRoot: String?`).
- Resolved once at startup in `DesktopAppLauncher` from (in precedence order): explicit `App.metadata`, packaged `Info.plist` / `serena-metadata.json` beside the executable (emitted by Doc 18's `AppPackager`), or dev-mode `serena.json` in the workspace root, with a sensible fallback derived from `CommandLine.arguments[0]`.
- Exposed via `@Environment(\.appMetadata)` and consumed automatically by `FileAppStorageProvider` and deep-link validation.

---

## 4. Lifecycle & Form-Factor Environment (`scenePhase` & `deviceClass`)

### 4.1 Current Gap
- `HostEvent` (`Sources/SerenaHost/HostEvents.swift:299`) already receives `focusChange(Bool)`, and `LiveWindowSession+Loop.swift:59` detects minimized/zero-area paused surfaces (`hasSurfacePaused`), but neither is distilled into a SwiftUI-standard `@Environment(\.scenePhase)` value.
- `EnvironmentValues` has no `deviceClass` for adaptive desktop vs. touch/mobile layouts ahead of Doc 17/18 iOS & Android bring-up.

### 4.2 `ScenePhase` State Machine & Wiring
- Define `@frozen public enum ScenePhase: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable { case active, inactive, background }`.
- Add `HostEvent.scenePhaseChange(ScenePhase)` emitted by `SDL3EventTranslator` from real SDL3 window/application events (`SDL_EVENT_WINDOW_FOCUS_GAINED`, `SDL_EVENT_WINDOW_FOCUS_LOST`, `SDL_EVENT_WINDOW_MINIMIZED`, `SDL_EVENT_WINDOW_HIDDEN`, `SDL_EVENT_WINDOW_OCCLUDED`, `SDL_EVENT_WINDOW_RESTORED`, `SDL_EVENT_WINDOW_SHOWN`, `SDL_EVENT_WILL_ENTER_BACKGROUND`, `SDL_EVENT_DID_ENTER_FOREGROUND`).
- Model phase transitions through an explicit `ScenePhaseMachine: SerenaCore.StateMachine` (`focused`, `visible`, `occluded`, `minimized`, `appBackgrounded`) so redundant OS focus/minimize storms coalesce into exact edge transitions (`active -> inactive -> background`) and emit side effects (e.g., flushing `@AppStorage` on `.background`).
- Add `.scenePhase` to `EnvironmentKeyID` (`Sources/SerenaUI/EnvironmentValues.swift:25`) with full `EnvironmentAccessRecorder` tracking so views using `.onChange(of: scenePhase)` react without over-invalidating siblings.

### 4.3 `DeviceClass` & Adaptive Chrome
- Define `@frozen public enum DeviceClass: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable { case desktop, tablet, phone, tv }` and `@Environment(\.deviceClass)`.
- Defaults to `.desktop` on macOS/Linux/Windows; overridden automatically by future iOS/Android hosts and explicitly overridable via `.environment(\.deviceClass, .phone)` for responsive `HeadlessSession` golden tests and split-view collapse previews.

---

## 5. Scoped Native Surface Escape Hatch (`NativeSurfaceView` & `WebView`)

### 5.1 Design Philosophy & Boundaries
Serena will **never** wrap OS widget toolkits as rendering backends or leak native widget types (`NSButton`, `GtkWidget`, `HWND`) onto general `View` modifiers. However, real desktop apps occasionally need a single OS-provided embedded surface (OAuth/SSO sign-in, embedded documentation/HTML, payment flows, maps, or platform media).

We isolate this strictly inside a **scoped child-surface boundary**:
- A single `NativeSurfaceView` primitive reserves a layout rectangle in `SerenaLayout` (producing a zero-fill placeholder node with a unique `NativeSurfaceID`).
- After `@AppActor` layout completes, `SerenaAppHost` publishes a compact `[NativeSurfacePlacement]` table (`id`, logical `LayoutRect`, `clipRect`, `cornerRadius`, `opacity`, `isHidden`, `zOrderBlocked`) into `ShellControlStore` (`Sources/SerenaTooling/LiveWindowSession+Loop.swift:8` / `DesktopWindowLoop`).
- OS Thread 0 reconciles native child surfaces in `O(surfaces)` against the parent window (`NSWindow` on macOS via `SDL3WindowHost+Surface.swift:119`, `HWND` on Windows, `Gtk`/Wayland subsurface or X11 child window on Linux).

### 5.2 Z-Order & Overlay Safety Contract (Honest Trade-Off)
Native OS child views (`WKWebView`, `WebView2`, `WebKitGTK`) composite above the Metal/Vulkan swapchain in the OS window server, so Serena-rendered overlays (`.sheet`, `.popover`, `Menu`, `Picker(.menu)`) would otherwise render *behind* the native surface.

Serena solves this cleanly in two layers:
1. **Automatic occlusion detection on `@AppActor`:** When any Serena portal overlay (`collectedPresentationOverlays`) intersects an active `NativeSurfacePlacement.rect`, `@AppActor` marks `occludedByOverlay = true` (or captures a cached snapshot frame when the surface driver supports snapshot capture, compositing it as a normal `SerenaImage` texture while the modal/popover is open, then restoring the live native surface on dismiss).
2. **Clip-rect synchronization:** When inside a `ScrollView`, the native child view is clipped to the intersection of its layout rect and every enclosing clip ancestor, and hidden cleanly when scrolled completely out of view.

### 5.3 Public API (`SerenaHost` + `SerenaUI`)
- **`NativeSurfaceDriver` protocol (`SerenaHost`):** Thin OS-thread lifecycle (`create`, `updatePlacement`, `captureSnapshot`, `destroy`) behind opaque `NativeSurfaceHandle` values — zero legacy Apple types in Swift public APIs.
- **Built-in `WebView` (`SerenaUI`):**
  - `WebView(url: Binding<URL>)` and `WebView(html: String, baseURL: URL?)` with `WebViewConfiguration` (JS toggle, custom user agent, allowed navigation hosts, message bridge `onScriptMessage`).
  - **macOS:** Thin `CSerenaMacWebView` C/ObjC leaf hosting `WKWebView` attached to the SDL `NSWindow.contentView`, supporting `takeSnapshotWithConfiguration:` for seamless overlay occlusion.
  - **Linux:** Dynamic `dlopen` loader for `libwebkitgtk-6.0.so` / `libwebkit2gtk-4.1.so` (zero hard link dependency so stock Linux apps stay portable when `WebView` is unused), falling back to a clear diagnostic error state if WebKitGTK is absent.
  - **Windows:** Thin `CSerenaWinWebView` COM/C leaf wrapping the evergreen `WebView2Loader` runtime.
  - **Headless / `SerenaRef`:** Deterministic `HeadlessWebViewDriver` emitting a structured semantic node (`role: .webArea`, current URL/title) and crisp placeholder box so `HeadlessSession`, `PixelDiff`, and MCP visual tests run anywhere with zero browser binary dependency.
- **Extensible `NativeSurfaceRepresentable` (`SerenaUI`):** Escape hatch for power users embedding custom native subviews (maps, PDFKit, AVPlayer, custom Metal sub-layers) via a platform-specific plugin module without polluting `SerenaUI` with platform SDK imports.

---

## 6. Opt-In `@Entry` Macro (`SerenaMacros`)

### 6.1 Architectural Constraint: Macro-Free Default `Serena`
One of Serena's key advantages is that `import Serena` compiles without `swift-syntax` (`ARCHITECTURE.md:7`, `PLAN.md` Phase 17). That invariant remains strictly enforced:
- Default `Serena` and `SerenaUI` targets **never** depend on `swift-syntax`.
- Add a separate opt-in library product `.library(name: "SerenaMacros", targets: ["SerenaMacros"])` backed by `.macro(name: "SerenaMacrosPlugin", ...)`. Apps that want `@Entry` add `"SerenaMacros"` to their target dependencies; apps that prioritize minimal cold build times stay completely macro-free.
- Keep `swift-syntax` conditional or isolated to the `SerenaMacros` product so consumers importing only `Serena` never compile macro plugins (and evaluate SwiftPM package trait gating `EnableMacros` so `swift package resolve` avoids downloading `swift-syntax` unless requested).

### 6.2 Macro Scope & Expansion Rules
`@Entry` (`@attached(accessor) @attached(peer, names: prefixed(__Key_))`) supports extensions on:
1. **`EnvironmentValues`:**
   ```swift
   extension EnvironmentValues {
     @Entry var apiEndpoint: String = "https://api.example.com"
     @Entry var analyticsClient: AnalyticsClient?
   }
   ```
   Expands cleanly to a `private struct __Key_<name>: SerenaUI.EnvironmentKey` (respecting `InternalImportsByDefault`, `Sendable`, and optional `nil` defaults) plus `get { self[__Key_<name>.self] } set { self[__Key_<name>.self] = newValue }`.
2. **`AppStorageValues`:**
   ```swift
   extension AppStorageValues {
     @Entry var compactSidebar: Bool = false
   }
   ```
   Expands to a `private struct __Key_<name>: SerenaUI.AppStorageKey` with default storage key `"\(name)"` (or explicit `@Entry("custom.key")`) and typed subscript accessors.

### 6.3 Safety & Diagnostics
- Rejects non-stored declarations, `let` properties, computed properties, missing explicit type annotations when uninferable, and unsupported enclosing types with clear compile-time diagnostics.
- Generated code compiles cleanly under Serena's full compiler flags (`.strictMemorySafety()`, `.treatAllWarnings(as: .error)`, `ExistentialAny`, `InternalImportsByDefault`, `MemberImportVisibility`).

---

## 7. Prioritized Implementation Roadmap

### Phase A — `@AppStorage`, `AppMetadata`, `scenePhase`, & `deviceClass` (P0 — Highest ROI)
- **Targets:** `SerenaCore`, `SerenaHost`, `SerenaUI`, `SerenaTooling`
- Ship `AppMetadata`, `AppStorageProvider` (`FileAppStorageProvider` + `MemoryAppStorageProvider`), `AppStorageKey`/`AppStorageValues`, and `@AppStorage` with SE-0506 observation tracking and debounced/background atomic flushes.
- Ship `ScenePhase` + `ScenePhaseMachine`, `HostEvent.scenePhaseChange`, `SDL3EventTranslator` lifecycle mappings, and `DeviceClass` environment propagation.
- **Exit Gate:** `Swift Testing` suites verify atomic persistence, corruption recovery, cross-view `@AppStorage` reactivity, `ScenePhaseMachine` transition coalescing, and zero `libFoundationICU`/`libdispatch` linkage on Linux.

### Phase B — Deep Links (`.onOpenURL`) & Live OS `openURL` / `revealFile` (P0)
- **Targets:** `CSerenaMacScroll` (or `CSerenaMacShell`), `SerenaHost`, `SerenaUI`
- Wire `HostEvent.openURL`, macOS Apple Event `kAEGetURL` ingress, Linux/Windows URI launch forwarding, `View.onOpenURL(perform:)`, and live `DesktopWindowLoop` implementations of `openURL` and `revealFile` (guarded by `SerenaURLSanitizer`).
- **Exit Gate:** End-to-end `HeadlessSession.openURL` routing tests, sanitizer rejection tests (`javascript:`, NUL bytes, path traversal), and live macOS/Linux smoke tests for `openURL`, `revealFile`, and custom scheme deep links.

### Phase C — Opt-In `SerenaMacros` (`@Entry`) (P1)
- **Targets:** `Package.swift`, `Sources/SerenaMacros/`, `Sources/SerenaMacrosPlugin/`, `Tests/SerenaMacrosTests/`
- Implement `@Entry` for `EnvironmentValues` and `AppStorageValues` gated behind an opt-in product/trait so default `import Serena` stays 100% `swift-syntax`-free.
- **Exit Gate:** Macro expansion & diagnostic tests pass in Swift Testing; CI verifies `swift build --product Serena` does not compile `SerenaMacrosPlugin` or `swift-syntax`.

### Phase D — Scoped `NativeSurfaceView` & Cross-Platform `WebView` (P1) — **Built & Verified (Phase 49)**
- **Targets:** `SerenaA11y`, `CSerenaMacDesktop`, `SerenaHost`, `SerenaUI`, `SerenaTooling`
- Shipped `SemanticRole.webArea` (`ACCESSKIT_ROLE_WEB_VIEW = 132`), `NativeSurfaceDriver` / `WebViewDriver` (`EmbeddedSurfaceHandle`, `NativeSurfacePlacement`, `WebViewHostValidator`), macOS `WKWebView` leaf (`serena_mac_webview.m` with `CATransaction` clipping, weak-proxy `WKScriptMessageHandler`, and live RGBA8 snapshot capture), dynamic `dlopen` `LinuxWebKitGTKDriver`, dynamic `LoadLibraryW` `Win32WebViewDriver`, deterministic `HeadlessWebViewDriver`, `NativeSurfaceView` / `NativeSurfaceRepresentable` / `WebView` with `ScrollView` clipping & `.sheet`/`.popover` overlay occlusion snapshot compositing, and `NativeSurfaceReconciler` in `DesktopWindowLoop` / `LiveWindowSession` / `HeadlessSession`.

---

## 8. Closure Summary (Phases 46–49)

All four roadmap phases of Doc 19 are built, independently reviewed (`Blockers: 0`), and verified across macOS (`SerenaMetal`), Linux `aarch64-swift-linux-musl` cross-compilation, slim `Serena` umbrella purity (`0` `SwiftSyntax` / `SerenaMacros*` modules), and Release WMO `0`-alloc gates:

- **Phase 46 (Doc 19A, `2c7c8fc`):** `AppMetadata` + `CoreBoundedFileIO`, pure-Swift `AppStorageProvider` (`MemoryAppStorageProvider` + atomic `FileAppStorageProvider` with 8 MiB pre-validation & `MoveFileExW`/POSIX `rename`), `@AppStorage` with per-key `@Observable` cells, `ScenePhaseMachine`, `DeviceClass`, and `serena-metadata.json` packaging.
- **Phase 47 (Doc 19B, `ae2df09`):** macOS `kAEGetURL` Apple Event ingress leaf, `HostEvent.openURL`, `OpenURLValidator`, UID-scoped POSIX/Windows `SingleInstanceHandoff`, `OpenURLAction.Result`, `@Environment(\.revealFile)`, `View.onOpenURL(perform:)`, and `HeadlessSession.openURL`.
- **Phase 48 (Doc 19C, `7b044a1`):** Opt-in `SerenaMacros` + `SerenaMacrosPlugin` (`@Entry()` / `@Entry(_ key:)` for `EnvironmentValues` & `AppStorageValues`, `-default-isolation MainActor`-clean `private nonisolated struct` peer keys, Unicode scalar escaping, SE-0451 raw-identifier guards, and 28 pure Swift Testing tests).
- **Phase 49 (Doc 19D):** Scoped `NativeSurfaceView`, `NativeSurfaceRepresentable`, cross-platform `WebView` (`WKWebView` / dynamic WebKitGTK / dynamic WebView2 / `HeadlessWebViewDriver`), scroll clipping, overlay occlusion + RGBA8 snapshot compositing, and live/headless reconciliation.
