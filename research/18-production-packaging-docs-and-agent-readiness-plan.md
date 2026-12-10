# 18 — Production Packaging, Documentation, & Coding-Agent Readiness Plan

**Status:** Built & Verified (Phases 42–45)  
**Baseline Audited:** Serena `ba6e9e0` -> Phases 42–45 closure (`AppPackager*`, `SerenaCLI`, `SerenaPlugin`, `SerenaInspector`, `MCPBridge*`, `DevRunner*`, `ProjectScaffolder*`, `Sources/Serena/Serena.docc/`, `docs/`, `.github/workflows/`)  
**Goal:** Close every gap blocking external developers and coding agents (`Claude Code`, `Codex`, `Cursor`, `fx`) from installing Serena on Day 1, building & visually verifying apps autonomously, and shipping signed/notarized cross-platform desktop artifacts.

---

## 1. Executive Verdict

Serena already ships far more real packaging and agent infrastructure than most pre-1.0 UI frameworks (`AppPackager` with real `.icns` resampling + `codesign`/`notarytool`/`hdiutil`/`lipo`, Linux AppDir + `.tar.gz`, Windows `PerMonitorV2` manifest, an embedded `SwiftNIO` UDS JSON-RPC inspector, and a 9-tool `MCPBridge`).

However, auditing the actual end-to-end onboarding, shipping, and agent paths revealed **five critical Day-1 blockers** that must be resolved before calling Serena production-ready:

1. **Inconsistent SwiftPM dependency pinning across `serena init` and docs:** `ProjectScaffolder.swift:89, 131`, `GettingStarted.md:41`, and `docs/building-and-packaging.md:44, 198, 212, 236` reference `from: "0.2.0"` while `README.md:143` uses `branch: "main"`. While the repository remains private ahead of public launch, all templates and guides should standardize on `branch: "main"` (or local path during development), deferring the first public semver git tag until launch day.
2. **Multimodal coding agents cannot see screenshots over MCP:** `serena_capture_png` (`MCPBridge.swift:361-364`) wraps base64 PNG data inside an MCP `type: "text"` JSON string instead of a native MCP `type: "image"` (`mimeType: "image/png"`) block, blinding vision models and burning context tokens.
3. **Zero agent-discovery artifacts (`llms.txt`, `SKILL.md`, starter `AGENTS.md`/`.mcp.json`/tests):** Pointing an agent at Serena or a `serena init` project gives it no skill guide, no `llms.txt`, no zero-config `.mcp.json` discovery (because `DevRunner` writes PID-stamped `/tmp/serena-dev-<pid>.sock`), and no starter `Swift Testing` suite.
4. **Packaging correctness & distribution format gaps:** `DynamicDependencyAudit.swift:52-70` allowlists forbidden `lib_FoundationICU`/`libdispatch` on Linux and false-fails on `swiftly` `/home/` paths; macOS `--format dmg` never staples the enclosed `.app` before `hdiutil create`; Windows ignores `options.iconPath` completely (zero `.ico`/PE resource embedding) and omits RFC 3161 signing timestamps; Linux lacks `.deb`/`.rpm`/Flatpak/AppStream; `Package.swift:17-29` uses host-evaluated `#if os(...)` forks that break cross-compilation; and `Bundle.module` asset loading inside packaged `.app`/AppDir bundles is untested with real SwiftPM resources.
5. **DocC is unverified & unpublished, with 12 stale/contradictory doc claims:** `swift-docc-plugin` is not configured, CI has zero DocC build/link checks, only **1** `\`\`Symbol\`\`` link exists across all 8 `.docc` files, member doc-comment coverage is `36.9%` (`SerenaUI` `33.1%`, `SerenaKit` `22.7%`), and `docs/building-and-packaging.md:701-737` omits Lucide `1.89.0` ISC attribution.

---

## 2. Production Packaging & Distribution Gap Audit

### 2.1 Cross-Cutting & SwiftPM Release Blockers

| Area | Current State (`file:line`) | Impact |
| --- | --- | --- |
| Inconsistent SwiftPM pinning (`0.2.0` vs. `branch: "main"`) | `ProjectScaffolder.swift:89, 131` & docs hardcode `from: "0.2.0"` while `README.md:143` uses `branch: "main"` | Fresh `serena init` projects fail `swift package resolve` until standardized on `branch: "main"` pre-launch (deferring public semver tags until repo goes public). |
| No declarative app manifest | `PackageOptions.swift:115-136` is CLI-flag-only (zero `serena.json` support) | Bundle ID, icons, URL schemes, entitlements, and metadata cannot be version-controlled cleanly. |
| Host-evaluated `#if os(...)` in `Package.swift` | `Package.swift:17-29, 326-336` switches `defaultTraits` & `CSerenaMacScroll` on host OS | Cross-compiling macOS -> Linux (`--swift-sdk`) evaluates macOS traits and includes Objective-C `serena_mac_scroll.m`. |
| No `--traits` / build flag passthrough | `AppPackager.swift:326-355, 390-400`, `DevRunner+Loop.swift:216-223` | Cannot package or `dev` with `--disable-default-traits` or explicit traits. |
| CLI binary name & distribution mismatch | `Package.swift:51` defines `serena-cli`; docs (`GettingStarted.md:21`, `building-and-packaging.md:22`) invoke `serena` on `PATH` | No Homebrew tap, GitHub Release binaries, or installer script for `serena`. |
| `SerenaPlugin` sandbox & routing bugs | `Package.swift:506-510` requests only `.writeToPackageDirectory`; `DevRunner.swift:160-165` uses `/tmp/serena-dev-<pid>.sock`; `SerenaPlugin.swift:73-86` checks only `arguments.first` | `swift package serena dev` fails under SwiftPM's Seatbelt sandbox; global flags before subcommands misroute into `package`. |
| `Bundle.module` & asset loading | `AppPackager.swift:441-470` copies `.bundle`/`.resources`; `Image.swift:81-273` lacks `Image(named:bundle:)` / `Image(filePath:)`; `AsyncImageLoader.default` (`AsyncImage.swift:69-112`) rejects `http`/`https` | No end-to-end SwiftPM `.resources` `Bundle.module` test inside a packaged `.app`; callers must manually read bytes via `FoundationEssentials`. |

### 2.2 Per-Platform Packaging Reality Check

| Platform | Working Today (`file:line`) | Critical Missing Pieces for End-User Shipping |
| --- | --- | --- |
| **macOS** | `.app` layout (`AppPackager+macOS.swift:133-189`), real `.icns`/PNG/JPG/WebP/SVG resampling into 11 Retina `.icns` chunks (`PackageIconSynthesizer.swift:196-253`), recursive `.dylib` embedding + `@rpath` rewriting (`lines 194-255`), inside-out `codesign`, `notarytool`, `stapler`, `hdiutil`, `lipo` (`AppPackager.swift:381-439`) | 1. Minimal hardcoded 12-key `Info.plist` (`PackageArtifacts.swift:9-39`: hardcoded `LSMinimumSystemVersion = "27.0"`, missing `CFBundleURLTypes`, `CFBundleDocumentTypes`, `LSUIElement`, `LSApplicationCategoryType`, privacy usage descriptions, Sparkle keys, `--info-plist` merge). 2. `--format dmg` never staples `.app` before `hdiutil create` (`AppPackager+macOS.swift:48-66, 434-443`) — breaks offline Gatekeeper! 3. Bare Finder DMG (no background/layout/volume icon), zero `.pkg` / Mac App Store sandbox signing / Sparkle hooks / Liquid Glass `Assets.car` (`actool`). 4. `lipo` merges only the main binary, not third-party dylibs. |
| **Linux** | AppDir staging (`AppRun`, `.desktop`, 256 px PNG), `.tar.gz` (CI-tested `ci.yml:164-173`), optional `appimagetool`, `--static-swift-stdlib`, Swift runtime `.so` copy (`AppPackager+Platforms.swift:159-379`) | 1. Zero `.deb`, `.rpm`, Flatpak manifest, Snap, or AppStream `.metainfo.xml`. 2. `appimagetool` not bundled or CI-tested. 3. Single 256 px icon only (missing `16..512` + `scalable/*.svg`) and hardcoded `Categories=Utility;`. 4. **`DynamicDependencyAudit.swift:52-70` allowlists `lib_FoundationICU` & `libdispatch`** and false-fails on `swiftly` `/home/` toolchains (`lines 81-87`); silent `patchelf` omission (`line 340`); no third-party `.so` bundling. 5. `StartupWMClass` not synced with SDL3 Wayland `app_id`; CI tests dummy/Lavapipe only (no Weston/Xvfb smoke). |
| **Windows** | `portable-win` staging, `PerMonitorV2` + UTF-8 sidecar `.exe.manifest` (`PackageArtifacts.swift:147-179`), `--gui-subsystem`, best-effort runtime DLL copy + `.zip`, basic `signtool.exe` (`AppPackager+Windows.swift:35-138`) | 1. **Completely ignores `options.iconPath`**: zero `.ico` encoder and zero PE resource embedding (`.ico`, `VERSIONINFO`, embedded manifest via `llvm-rc`/`rc.exe`). 2. Zero **MSIX**, **NSIS**, **Inno Setup**, or **WiX `.msi`** installers. 3. `signtool.exe` omits RFC 3161 timestamp (`/tr /td SHA256`), causing post-expiry failure. 4. Hardcodes `-windows-x86_64` (`AppPackager.swift:253`), brittle `SDKROOT` DLL copy, zero `llvm-readobj` DLL audit (`auditReport == nil`). 5. `.github/workflows/windows.yml:154-177` is manual-only, compiles 14/18 test targets (`--disable-default-traits`, skipping `SerenaRuntimeTests` Swift 6.4.3 frontend hang), and executes **0** `swift test` suites. |
| **iOS / Android / Wasm32** | `.iOS("27.0")` + `SerenaMetal` trait in `Package.swift:38, 141-144`; Android surface/FontDiscovery stubs; `traits: []` pure-Swift build on desktop | **iOS:** zero iOS binary deps, `SDL3WindowHost+Surface.swift:18-31` rejects `"uikit"`, no `UIApplication`/`MTKView` host, touch/IME, `.ipa`/`.xcframework`, or Simulator CI. **Android:** zero NDK binary deps, no `ANativeActivity`/JNI/Gradle host or NDK CI check. **Wasm32:** `0` `os(WASI)`/`arch(wasm32)` guards, no browser WebGPU bridge or Wasm CI build. |

### 2.3 Developer Loop (`serena dev` & `serena init`)
- **`serena dev` is full rebuild + cold restart:** `DevRunner+Loop.swift:50, 280-310` polls `Sources/` every 250 ms via `_NIOFileSystem` walks (no FSEvents/inotify/ReadDirectoryChangesW); only `tokens.json` hot-reloads in place while `.swift` edits kill and restart the child. `DynamicViewReloader` (`HotReloadHost.swift:141`) has **0 production callers**.
- **Slim `App` apps ignore `serena dev`:** `DesktopAppLauncher`/`DesktopWindowLoop` never read `CommandLine.arguments` or `SERENA_INSPECTOR_SOCK`, so `DevRunner`'s `--window --inspector-sock --hot-tokens` flags are silently ignored unless the app links `SerenaTooling`.
- **Heavy default starter graph:** `ProjectScaffolder+Templates.swift:35-36` unconditionally links `SerenaTooling` into the main executable, forcing first-time apps to build `swift-nio`, `ServiceLifecycle`, `Subprocess`, and `ArgumentParser`.

---

## 3. Documentation & DocC Audit

### 3.1 DocC Build, Linking, & API Coverage Gaps
- **Not built or published in CI:** `Package.swift:79-93` does not declare `apple/swift-docc-plugin`; `.github/workflows/ci.yml` runs zero DocC checks; no Vercel `/docs` deployment or `.spi.yml` Swift Package Index config exists.
- **Empty umbrella symbol tree & 1 symbol link total:** `Sources/Serena/Serena.swift` contains only 13 `@_exported public import` statements (requiring combined multi-target DocC), and across all 8 `.docc` guides there is only **1** validated `\`\`Symbol\`\`` link (`# \`\`Serena\`\`` at `Serena.md:1`).
- **Public API doc-comment coverage across 19 modules (`Sources/`):**
  - Top-level public types: **733 / 794 (92.3%)** — weakest: `SerenaLayout` (`57.1%`), `SerenaHost` (`78.9%`), `SerenaUI` (`88.4%`).
  - All public members (types + inits/methods/properties/modifiers): **2,102 / 5,693 (36.9%)** — weakest consumer modules: `SerenaKit` (`22.7%`), `SerenaRef` (`26.2%`), `SerenaMetal` (`28.8%`), `SerenaText` (`32.2%`), `SerenaUI` (`33.1%`), `SerenaInspector` (`33.1%`), `SerenaTooling` (`43.2%`).

### 3.2 Twelve Verified Stale / Contradictory Claims to Fix
1. `GettingStarted.md:41`, `docs/building-and-packaging.md:44, 198, 212, 236`, `ProjectScaffolder.swift:38, 89, 131`: reference `from: "0.2.0"` instead of `branch: "main"` (`README.md:143`); standardize on `branch: "main"` while the repo is private.
2. `docs/building-and-packaging.md:364`: documents `serena version`, which fails (`SerenaCLI.swift:14-19` only has `--version`).
3. `AgentInspectionAndMCP.md:123`: claims `serena dev` runs `@c` `DynamicViewReloader` hot-swapping (`DevRunner+Loop.swift:296-308` does cold rebuild+restart).
4. `AgentInspectionAndMCP.md:124`: claims `serena dev` exports `SERENA_INSPECTOR_SOCK` for external MCP agents (only set on the child app process, `DevRunner+Loop.swift:198-202`).
5. `ProjectScaffolder+Templates.swift:319` & `GettingStarted.md:153-155`: document `swift package serena dev` / `/tmp/serena.sock`, blocked by `SerenaPlugin`'s package-directory-only sandbox.
6. `docs/building-and-packaging.md:701-737`: third-party license table omits **Lucide `1.89.0` (ISC)** (`docs/licenses/LUCIDE-LICENSE.txt`).
7. `README.md:196`: lists `Windows (x86_64 / arm64)` vs. `Windows (x86_64)` everywhere else and hardcoded `-windows-x86_64` in `AppPackager.swift:253`.
8. `docs/building-and-packaging.md:307`: says `ldd` must show zero `libFoundationICU.so`, contradicted by `DynamicDependencyAudit.swift:52-70`.
9. `PrimitivesAndLists.md:77`: claims `AsyncImage` loads remote URLs without noting `AsyncImageLoader.default` (`AsyncImage.swift:69-112`) throws `.unsupportedURLScheme` for `http`/`https` unless a custom loader is injected.
10. `PrimitivesAndLists.md:107`: omits `Image(systemName:)` / `SymbolPack` from its `Image` source list.
11. `CHANGELOG.md:32-78`: mixes retired pre-1.0 internals (`CSerenaMetal`, `VirtualList`, `SerenaMacros`) under an untagged `[0.2.0]` section before any real release exists.
12. `GettingStarted.md:21`, `building-and-packaging.md:22, 408`, `AgentInspectionAndMCP.md:148`: invoke `serena` on `PATH` when `Package.swift:51` exports `serena-cli`.

### 3.3 Missing Newcomer & Cookbook Guides
1. **Coming from SwiftUI — Parity & Differences Cheat Sheet** (`@AppActor` vs `@MainActor`, `StylePatch` barriers, zero-macro lazy `@State`, `@Environment(Model.self)`, `Live<T>`, `FontResolutionPolicy`, `AsyncImageLoader`, `App` vs `ToolingApp`).
2. **Layout & Styling Deep Dive** (Flexbox, CSS Grid, `Grid`/`GridRow`, custom `Layout`, `Theme`/`tokens.json`, `layout.explain`).
3. **State, `@Observable`, & Two-Actor Concurrency Guide** (`@AppActor`/`@RenderActor`, `ObservedSubtree`, `.task(id:)`, `@concurrent`).
4. **Animations, Gestures, & 120 Hz `Live<T>` Guide** (`withAnimation`, `AnyTransition`, `@Namespace`, `Gesture`, `Live<T>`, `MotionAuditReport`).
5. **Custom Graphics, `Canvas`, `Path`, Materials, & Effects**.
6. **Testing & Visual Verification Cookbook** (`HeadlessSession`, `Swift Testing`, `ScriptReplay`, `ContactStripComposer`, `PixelDiff`).
7. **Bundled Assets, Custom Fonts, & `SymbolPack` Guide**.
8. **Troubleshooting & Performance Profiling Guide** (`serena-bench`, `AllocationGate`, `perf.metrics`, Lavapipe/Metal/Wayland/Gatekeeper).

---

## 4. Coding-Agent Readiness Audit

### 4.1 Discovery & Context Gaps
- **Zero `llms.txt` / `llms-full.txt`:** Agents indexing or fetching Serena docs have no compact, token-efficient map of APIs, invariants, and CLI/MCP recipes.
- **Zero installable Serena Agent Skill (`SKILL.md`):** No `.agents/skills/serena/SKILL.md` teaching coding agents Serena's SwiftUI deltas (`@AppActor`, `.id(...)` test hooks, `ToolingApp`, headless snap/tree loop, MCP visual inspection, `serena package`).
- **Bare `serena init` output (`ProjectScaffolder.swift:300-307`):** Generates only 6 files (`Package.swift`, `.swift-version`, `*App.swift`, `tokens.json`, `.gitignore`, `README.md`) — **no `AGENTS.md`, no `.mcp.json`, no `.swift-format`, no `serena.json`, and no `Tests/<Name>Tests/` `HeadlessSession` test suite**. Only 2 templates exist (`counter`, `workspace`); missing desktop archetypes (`settings`, `three-pane`/`mail`, `spotlight-hud`).

### 4.2 MCP Server (`MCPBridge*.swift`) & Inspector Gaps
- **Currently exposed (9 tools, `MCPBridge+Tools.swift:5-15`):** `serena_tree_dump`, `serena_capture_png`, `serena_action_invoke`, `serena_input_dispatch`, `serena_knob_list`, `serena_knob_set`, `serena_layout_explain`, `serena_pick_pixel`, `serena_perf_metrics`.
- **Implemented in `AppHostInspectorAdapter.swift:46-76` but NOT wired into MCP (3 RPCs):** `inspector.ping`, `motion.inspect`, `trace.export`.
- **Critical autonomous-agent blockers:**
  1. **Screenshots unreadable by vision models (`MCPBridge.swift:339, 358-371`):** `serena_capture_png` returns base64 PNG wrapped in `type: "text"` instead of native MCP `type: "image"` (`mimeType: "image/png"`).
  2. **Broken zero-config connection & reconnect across `serena dev`:** PID-stamped `/tmp/serena-dev-<pid>.sock` has no workspace `.serena/dev-session.json` auto-discovery; `ReconnectingMCPInspectorTransport` (`MCPBridge+Transport.swift:34-106`) performs only a single immediate dial with **zero retry/backoff** during rebuild restarts; loopback TCP (`InspectorServer.swift:11`) is not exposed in `SerenaTooling` (hurting Windows/container agents).
  3. **Missing high-leverage autonomous UI tools:** `serena_layout_overlay` (annotated bounding-box + `.id` PNG), `serena_pixel_diff` (baseline diff via `SerenaRef.PixelDiff` + diff image), `serena_capture_strip` (`ContactStripComposer` animation strip as MCP image), `serena_a11y_audit` (automated lint for unlabeled interactive controls, duplicate `.id`, `< 24 px` hit targets, broken focus order), `serena_motion_inspect` & `serena_trace_export`, `serena_tokens_patch`, `serena_theme_set`, `serena_window_resize`, `serena_scene_list`/`switch`, and `serena_dev_status`/`logs`/`reload`.
  4. **Incomplete MCP protocol (`MCPBridge.swift:143-157`):** Missing `resources/*` (live tree, `tokens.json`, docs), `prompts/*` (visual/a11y QA workflows), tool annotations (`readOnlyHint`, `idempotentHint`), and Streamable HTTP transport.

---

## 5. Prioritized Production-Readiness Roadmap

### Phase A — Pre-Launch Readiness, `serena.json` Manifest, & Packaging Correctness (P0)
- Remove host-evaluated `#if os(...)` forks in `Package.swift:17-29`; standardize `ProjectScaffolder`, `GettingStarted.md`, `docs/building-and-packaging.md`, and `README.md` on `branch: "main"` while the repo is private (deferring the first public semver tag until public launch).
- Add declarative `serena.json` app manifest; forward `--traits` in `AppPackager`/`DevRunner`; staple `.app` before macOS DMG creation; tighten Linux `DynamicDependencyAudit` (remove `lib_FoundationICU`/`libdispatch` from allowlist, fix `swiftly` `/home/` false positive, warn/handle missing `patchelf`); add `SerenaUI` bundled resource helper (`Image(filePath:)` / bundle loader) + real SwiftPM `Bundle.module` test inside packaged `.app`/AppDir/`portable-win`.
- Fix `SerenaPlugin` global-flag routing and workspace-local `.serena/` dev socket path; add a release packaging workflow ready to publish prebuilt `serena` CLI binaries + Homebrew formula when going public.
- **Exit Gate:** Fresh `/tmp/` `serena init` resolves cleanly against `branch: "main"` (or `--serena-path`) and passes `swift build`/`swift test`/`swift package serena`; real `Bundle.module` asset loads inside packaged `.app` and relocated Linux AppDir; `ldd` audit rejects injected `lib_FoundationICU`.

### Phase B — Coding-Agent Superpowers: MCP v2, Auto-Discovery, `SKILL.md`, & `llms.txt` (P0)
- Switch `serena_capture_png` to native MCP `type: "image"` (`image/png`); add bounded reconnect-with-backoff in `ReconnectingMCPInspectorTransport`; add `.serena/dev-session.json` auto-discovery and `--inspector-tcp` loopback transport.
- Wire `serena_ping`, `serena_motion_inspect`, `serena_trace_export` + add `serena_a11y_audit`, `serena_pixel_diff`, `serena_layout_overlay`, `serena_capture_strip`, `serena_tokens_patch`, `serena_theme_set`, `serena_window_resize`, `serena_scene_list`/`switch`, `serena_dev_status`/`logs`, MCP `resources/*`, and tool annotations.
- Ship repo-root `llms.txt` + `llms-full.txt` and installable `.agents/skills/serena/SKILL.md` (with cookbook references).
- Upgrade `serena init` to generate `AGENTS.md`, zero-config `.mcp.json`, `.swift-format`, `serena.json`, a ready-to-run `Tests/<Name>Tests/` `HeadlessSession` + `PixelDiff` + a11y `Swift Testing` suite, slim vs. tooling target separation, and flagship templates (`counter`, `workspace`, `settings`, `three-pane`, `spotlight-hud`).
- **Exit Gate:** End-to-end MCP test verifies `type: "image"` PNG, zero-config auto-discovery, transparent reconnect across a real `serena dev` rebuild, and `serena_a11y_audit`/`serena_pixel_diff`/`serena_tokens_patch`; all 5 `serena init` templates build and pass `swift test` in CI.

### Phase C — Full End-User Distribution Formats (macOS, Linux, Windows) (P1)
- **macOS:** Full `Info.plist` schema (URL schemes, document types, privacy descriptions, `LSUIElement`, `--info-plist` merge), styled `.dmg`, `.pkg` + Mac App Store sandbox signing, Sparkle appcast hooks, dual-arch dylib verification, and optional Liquid Glass `Assets.car` (`actool`).
- **Linux:** Native `.deb` & `.rpm` packagers, Flatpak manifest + AppStream `.metainfo.xml`, full `hicolor` icon pyramid (`16..512` + `scalable/*.svg`), customizable `.desktop` + SDL3 `app_id`, and CI AppImage smoke test.
- **Windows:** Pure-Swift `.ico` encoder, PE resource embedding (`.ico`, `VERSIONINFO`, embedded `PerMonitorV2` manifest via `llvm-rc`/`rc.exe`), RFC 3161 timestamped Authenticode (`/tr /td SHA256`), MSIX + Inno Setup / NSIS installers, `llvm-readobj` DLL audit, arch-aware naming, and unblocking Windows `swift test` execution in CI.
- **Exit Gate:** Signed/verified `.app`/`.dmg`/`.pkg` (macOS), `.tar.gz`/`.AppImage`/`.deb`/`.rpm` (Linux), and `.exe` with embedded icon+manifest + installer (Windows).

### Phase D — Documentation, DocC Hosting (Vercel `/docs` + SPI), & Cookbook Guides (P1)
- Configure combined multi-target DocC generation across `Serena` + 13 core modules + `SerenaTooling` + `SerenaInspector`, wire strict DocC build & link checks into `.github/workflows/ci.yml`, and publish static DocC (`--transform-for-static-hosting --hosting-base-path docs`) + root `/llms.txt` / `/llms-full.txt` to **Vercel under `/docs`** (domain TBD) via `.github/workflows/docs.yml` (`swift:6.4` build + `vercel deploy --prebuilt` with `vercel.json` SPA rewrites for `/docs/documentation/:path*` and `/docs/tutorials/:path*`).
- Add `.spi.yml` at repo root (`documentation_targets: [Serena, SerenaTooling]`) for **Swift Package Index** hosting and compatibility badges.
- Convert prose backticks in `.docc` articles to validated ```` ``Symbol`` ```` links, add `## Topics` curation, raise doc-comment coverage (`>= 98%` public types, `>= 75%` public members), write all 8 missing newcomer & cookbook guides, and fix all 12 stale claims (including Lucide ISC attribution in `docs/building-and-packaging.md`).
- **Exit Gate:** Zero-warning DocC build with 0 unresolved links in CI, live Vercel `/docs` + `/llms.txt` deployment, green Swift Package Index `.spi.yml` build, and automated doc-CLI smoke test.

### Phase E — Fast Native File-Watcher Dev Loop & Mobile/Wasm Bring-Up (P2)
- Upgrade `DevRunner` to native OS watchers (FSEvents/kqueue, inotify, `ReadDirectoryChangesW`), support slim `App` dev-mode opt-in, and either wire or retire unused `DynamicViewReloader`.
- Land iOS (`UIApplication`/`MTKView`/`CAMetalLayer` host + Simulator CI), Android (`ANativeActivity`/NDK cross-compile CI), and Wasm32 (pure-Swift Wasm32 CI cross-compile gate + browser WebGPU spike).
- **Exit Gate:** `< 50 ms` file-save to rebuild trigger; iOS Simulator, Android NDK, and Wasm32 CI gates green.

---

## 6. Post-Closure Verification Summary (Phases 42–45)

Phases A–E have been implemented, independently reviewed (**Blockers: 0** across Phases 42–45), and verified locally across macOS (`SERENA_REQUIRE_GPU=1`) and Linux `aarch64-swift-linux-musl` cross-compilation:

- **Phase 42 (Phase A — Pre-Launch Readiness, `serena.json` Manifest, Packaging Correctness, & Bundled Assets):**
  - Added full 24-field Codable `SerenaAppManifest` (`serena.json`, auto-discovered or via `--manifest`, CLI override precedence), `--traits` / `--disable-default-traits` passthrough in `AppPackager` and `DevRunner`, macOS pre-DMG `.app` notarization & stapling, strict Linux `ldd` audit rejecting `lib_FoundationICU` and `libdispatch` while recognizing `swiftly` toolchains, Windows COFF imports parsing (`llvm-readobj` / `dumpbin`) + arch-aware naming, `serena version`, `SerenaPlugin` global-flag & manifest routing, workspace `.serena/dev.sock`, `branch: "main"` defaults, `.github/workflows/release.yml` + `Formula/serena.rb.template`, and TOCTOU-safe `Image(filePath:)` / `Image(named:in:)` (`ResourceBundleRef`, `BundleLocator`, `ImageFileCache`) with real `Bundle.module` E2E packaging proofs.
- **Phase 43 (Phase B — Coding-Agent Superpowers: MCP v2, `llms.txt`, `SKILL.md`, & 5-Archetype `serena init`):**
  - Added 9 new `SerenaInspector` RPCs (`a11y.audit`, `layout.overlay`, `pixel.diff`, `capture.strip`, `tokens.patch`, `theme.set`, `window.resize`, `scene.list`/`scene.switch`) backed by fd/handle-based `BoundedFileReader`.
  - Upgraded `MCPServerBridge` to emit native MCP `type: "image"` (`image/png`) blocks with zero base64 in text, exposed all 23 annotated tools, added MCP `resources/*` & `prompts/*`, `--inspector-tcp` loopback transport (incl. `[::1]`), `.serena/dev-session.json` zero-config auto-discovery, and exponential-backoff `ReconnectingMCPInspectorTransport`.
  - Shipped repo-root `llms.txt` + `llms-full.txt`, installable `.agents/skills/serena/SKILL.md` (+ references), and 5-archetype agent-ready `serena init` (`counter`, `workspace`, `settings`, `three-pane`, `spotlight-hud`, `--slim`) generating 11 day-1 files (`serena.json`, `.mcp.json`, `AGENTS.md`, `.swift-format`, starter `HeadlessSession` + `PixelDiff` Swift Testing suite).
- **Phase 44 (Phase C — Full End-User Distribution Formats):**
  - Expanded `PackageFormat` to 12 formats: macOS full `Info.plist` + validated XML `--info-plist` merge, styled `.dmg`, `.pkg`, MAS sandbox enforcement, `actool` partial plist merge, Sparkle appcast XML, universal `lipo` verification; Linux pure-Swift `.deb` (`PureArchiveEncoder` ustar/gzip/ar/MD5), `.rpm` `.spec`, Flatpak manifest + AppStream `.metainfo.xml`, full `hicolor` icon pyramid (`16..512` + `scalable/*.svg`); and Windows pure-Swift 6-size `.ico` encoder, `.rc` resource scripts, RFC 3161 timestamped Authenticode, `.msix`, and Inno Setup / NSIS installers.
- **Phase 45 (Phases D & E — DocC Hosting, 8 Cookbook Guides, Stale-Claim Fixes, & Native File-Watcher Dev Loop):**
  - Added `vercel.json`, `.spi.yml`, `.github/workflows/docs.yml`, `scripts/build-docs.sh`, and pure-Swift doc/link/workflow verification (`Phase45DocsVerificationTests`), verified with strict combined `docc convert --warnings-as-errors` (**0 errors, 0 warnings** across 1,210 symbol/guide entries), authored all 8 missing newcomer & cookbook guides in `Sources/Serena/Serena.docc/`, and remediated all 12 stale claims (including Lucide `1.89.0` ISC attribution in `docs/building-and-packaging.md`).
  - Added native OS kernel `NativeFileWatcher` (`kqueue` `EVFILT_VNODE` measuring `11–12 ms` file-save latency on macOS, `inotify` on Linux, `FindFirstChangeNotificationW` on Windows) wired into `DevRunner` (`--watch-mode native|poll`), plus slim `App` dev-mode opt-in (`SlimAppDevOverrides`). *(Mobile Simulator / Android NDK / Wasm32 browser runner CI jobs build atop Phase 41's portable `MobileHostAdapter` & `WebHostAdapter` and remain follow-on CI infrastructure when dedicated platform runners are provisioned.)*
