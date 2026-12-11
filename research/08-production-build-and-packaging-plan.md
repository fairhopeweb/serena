# 08 — Production Build, SwiftPM Binary Distribution, & App Packaging Plan

This document captures our empirical Swift 6.4.3 SwiftPM investigation and specifies a concrete, two-phase architecture for **zero-setup downstream SwiftPM consumption** (Phase A) and **production standalone app packaging** (Phase B) across macOS, Linux, and Windows.

---

## 1. Executive Summary & Why the Current Setup Fails Downstream Consumers

### 1.1 Root Causes of Downstream Consumer Failure

Serena Phases 5–8 intentionally kept `CWebGPU`, `CSDL3`, and `CAccessKit` header-only with zero link-time dependencies, resolving native libraries at runtime via `dlopen`/`dlsym`:

- **`WebGPUDynamicLoader`** (`Sources/SerenaGPU/WebGPUDynamicLoader.swift`) searches `SERENA_WEBGPU_LIB`, `.serena-deps/webgpu/lib/libwgpu_native.{dylib,so}` (up to 4 parent directories from `cwd`), and standard system paths. Inside this repository, contributors run `./scripts/fetch-webgpu.sh` once to populate `.serena-deps/webgpu/`.
- **`SDL3LibraryDiscovery`** (`Sources/SerenaHost/SDL3DriverProcs.swift`) searches `SERENA_SDL3_LIB`, `.serena-deps/sdl3/lib/`, and hardcoded Homebrew/distro paths (`/opt/homebrew/opt/sdl3/lib/libSDL3.dylib`, `/usr/lib/x86_64-linux-gnu/libSDL3.so.0`).
- **`AccessKitLiveDriver`** (`Sources/SerenaA11y/AccessKitLiveDriver+Native.swift`) probes `SERENA_ACCESSKIT_LIB` and standard library search paths for `libaccesskit.{dylib,so}` / `accesskit.dll`.

That design works inside a local checkout of `serena`, **but breaks immediately for any downstream Swift developer** who adds Serena to their own `Package.swift` and runs `swift run`:

1. **SwiftPM never executes package shell scripts.** `scripts/fetch-webgpu.sh` is never invoked when resolving Serena as a package dependency. No `.serena-deps/` directory exists in the consumer's workspace, so `WebGPUDynamicLoader` fails to find `libwgpu_native` and **silently falls back to CPU `SerenaRef`** (`WebGPUBackendKind.softwareReference`).
2. **SDL3 is not installed on most developer or end-user machines.** On a fresh macOS machine without Homebrew `sdl3`, on Intel Macs, on Ubuntu/Fedora without `libsdl3-0`, or on Windows, `SDL3LibraryDiscovery.openFirstAvailable` throws `.libraryUnavailable` and the consumer's app **cannot open a native window at all**.
3. **Relocating a release binary fails.** Even if a developer manually installs `libwgpu_native.dylib` and `libSDL3.dylib` locally, copying `.build/release/MyApp` to another machine or bundling it into `MyApp.app` breaks at runtime because neither library is linked into or co-packaged with the executable.
4. **Private repository authentication blocks raw GitHub Release `.binaryTarget`s.** `vercel-labs/serena` is currently **private** (verified via `gh repo view vercel-labs/serena`), and SwiftPM's `.binaryTarget(url:checksum:)` downloader cannot authenticate against standard private GitHub Release asset URLs.

### 1.2 Architectural Verdict

Backed by seven empirical experiments on our local **Swift 6.4.3** toolchain (`--build-system swiftbuild` and `--build-system native`), Serena should adopt:

1. **Static C-ABI SE-0482 `.artifactbundle` binary targets (`schemaVersion: "1.2"`, `type: "staticLibrary"`)** for `wgpu-native`, lean video-only `SDL3`, and `accesskit-c` across macOS, Linux, and Windows — yielding **true single-binary `swift run` and `swift build -c release` executables** with zero `@rpath` hazards, zero `.dylib`/`.so` copying, and aggressive linker dead-stripping (34 MB `libwgpu_native.a` strips down to **5.7 MB** in a release executable).
2. **Public companion binary repositories (`swift-cloud/serena-deps` and `swift-cloud/serena-wgpu-deps`)** hosting only open-source third-party binaries (`wgpu-native` MIT/Apache-2.0, `SDL3` zlib, `accesskit-c` Apache-2.0/MIT) on public GitHub Releases — solving the private-repo SwiftPM download blocker AND enabling **package-level SwiftPM Trait pruning** so macOS/iOS downloads **0 bytes of `wgpu-native`** once `SerenaMetal` (Phase 12) activates, and headless/server/Wasm/Android builds download **0 bytes of desktop binaries** with `traits: []`.
3. **Direct compile-time static proc-table initialization** inside `@safe` bridge leaves with **`SERENA_WEBGPU_LIB` / `SERENA_SDL3_LIB` / `SERENA_ACCESSKIT_LIB` `dlopen` override first** — preserving mock-dylib unit tests and local driver overrides while keeping `--enable-dead-strip` safe.
4. **A first-class `serena package` CLI** (Phase B) turning `swift build -c release` into signed macOS `.app`/`.dmg` bundles, Linux self-contained binaries / AppImages, and Windows HiDPI portable bundles, backed by `docs/building-and-packaging.md`.

---

## 2. Empirical Findings on Swift 6.4.3 SwiftPM Binary Targets

All experiments below were executed directly against the local toolchain on **2026-12-06** in isolated `/tmp/serena-spm-spike-*` packages (cleaned up afterward).

### 2.1 Local Environment & On-Disk Binary Inspection

- **Toolchain:** `Apple Swift version 6.4.3 (swift-6.4.3-RELEASE)`, `Target: arm64-apple-macosx27.2.0`, `Swift Package Manager - Swift 6.4.3`.
- **Default Build System:** Swift 6.4.3 defaults to **`--build-system swiftbuild`** (Swift Build); `--build-system native` emits a deprecation warning. Every spike was verified under `swiftbuild`, with key spikes cross-checked under `native`.
- **Repository Visibility:** `gh repo view vercel-labs/serena --json nameWithOwner,isPrivate,visibility` -> `{"isPrivate":true,"nameWithOwner":"vercel-labs/serena","visibility":"PRIVATE"}`.
- **On-disk `.serena-deps/webgpu/lib/` (`wgpu-native v29.0.1.1`, MIT OR Apache-2.0):**
  - `libwgpu_native.a`: `34,356,312` bytes (`34 MB`, `current ar archive`).
  - `libwgpu_native.dylib`: `6,933,424` bytes (`6.9 MB`, `Mach-O 64-bit dynamically linked shared library arm64`).
  - `otool -L libwgpu_native.dylib`: `@rpath/libwgpu_native.dylib`, `libSystem.B.dylib`, `QuartzCore`, `Metal`, `Foundation`, `CoreFoundation`, `libobjc.A.dylib`, `libiconv.2.dylib`.
- **On-disk `/opt/homebrew/opt/sdl3/lib/` (`SDL3 3.4.22`, zlib):**
  - `libSDL3.0.dylib`: `2,522,352` bytes (`2.5 MB`, dynamic only — Homebrew does not install `libSDL3.a`).
  - `sdl3.pc` `Libs.private` (full default build with audio/joystick/camera/haptics): `CoreMedia`, `CoreVideo`, `Cocoa`, `UniformTypeIdentifiers` (weak), `IOKit`, `ForceFeedback`, `Carbon`, `CoreAudio`, `AudioToolbox`, `AVFoundation`, `Foundation`, `GameController`, `Metal`, `QuartzCore`, `CoreHaptics` (weak), `-lpthread -lm`.

### 2.2 Summary of Empirical Experiments (Experiments 1–7)

| # | Hypothesis Tested | Exact Command / Setup | Verified Swift 6.4.3 Result |
|---|---|---|---|
| **Exp 1** | SE-0482 `.artifactbundle` (`schemaVersion: "1.2"`, `type: "staticLibrary"`) wrapping real 34 MB `libwgpu_native.a` + multi-variant Linux stub on macOS | `swift run WGPUSpikeApp`, `swift build -c release`, `otool -L`, `swift package experimental-audit-binary-artifact` | **PASS (1.17s debug / 1.23s release).** `wgpuGetVersion = 0x1d000101`, `instance non-nil = true`. Minimal release binary: **2.6 MB** with zero non-OS dylibs (`Metal`, `QuartzCore`, `Foundation`, `libobjc`, `libSystem`, `libswiftCore`). `experimental-audit-binary-artifact` returned `error: experimental-audit-binary-artifact is not supported on Darwin and Windows platforms` (Linux-only). |
| **Exp 2** | `type: "dynamicLibrary"` in `.artifactbundle` wrapping `libwgpu_native.dylib` | `swift build --build-system swiftbuild` & `--build-system native` | **FAIL on both build systems:** `error: local binary target 'DynTest' ... does not contain a binary artifact.` Dynamic `.dylib`/`.so` C libraries are **not supported** in `.artifactbundle`. |
| **Exp 3A–3C** | Does `.when(platforms: [.linux])` skip **downloading** a remote `.binaryTarget(url:checksum:)` on macOS? (3A same pkg, 3B dep pkg, 3C separate binary pkg) | Remote `url: "https://127.0.0.1:19999/linux-only-wgpu.artifactbundle.zip"` gated by `condition: .when(platforms: [.linux])`; `swift build` / `swift run` | **NO — EAGERLY DOWNLOADS in all three cases (3A, 3B, 3C)!** Output: `Downloading binary artifact https://127.0.0.1:19999/...` -> connection refused. Confirmed in SwiftPM's `Workspace+BinaryArtifacts.swift` (`parseArtifacts` collects all `.binary` targets across all active dependency manifests before evaluating platform conditions). |
| **Exp 3D–3E** | Does a disabled Package Trait `.when(traits: ["WGPU"])` skip downloading a `.binaryTarget` declared in the **same** or **already-loaded** package? | Disabled trait `WGPU` gating `.target(name: "RemoteWGPU", condition: .when(traits: ["WGPU"]))` | **NO — EAGERLY DOWNLOADS (3D & 3E)!** Because the declaring package is still in `manifests.dependencies`, `parseArtifacts` downloads every `.binaryTarget` in it. |
| **Exp 3F** | Does `.when(platforms: [.linux])` prevent **compiling & linking** a Linux-only `.artifactbundle` on macOS? | Local Linux-only `CLinuxOnly` `.artifactbundle` gated by `.when(platforms: [.linux])`; `#if canImport(CLinuxOnly)` | **YES — PASS on both `swiftbuild` (0.78s) and `native` (1.34s).** Printed `OK: CLinuxOnly NOT compiled/linked on macOS!`. |
| **Exp 3G & 6B** | Does a **separate** `.package(...)` gated exclusively by a disabled Package Trait skip downloading its remote `.binaryTarget`? | `SerenaLike` depends on `serena-spm-spike-3g-bin` ONLY via `.product(..., condition: .when(traits: ["WGPU"]))` | **YES — 0 BYTES DOWNLOADED (0.77s build)!** Consumer built & ran cleanly without touching `https://127.0.0.1:19999/...`. Enabling `traits: ["WGPU"]` (Exp 6B) immediately triggered the download — proving exact package-level trait pruning! |
| **Exp 3H** | Does host `#if !os(macOS)` inside `Package.swift` skip downloading a Linux `.binaryTarget` on macOS? | Conditionally append `.binaryTarget(...)` inside `#if !os(macOS)` | **YES — 0 BYTES DOWNLOADED (0.79s build)!** Works cleanly for native host builds; requires a cross-compile opt-in when using `--swift-sdk` from macOS to Linux. |
| **Exp 4** | Static link size for Serena's full 41-proc WebGPU table, zip size, stripping, and `dlsym(RTLD_DEFAULT, ...)` under default `--enable-dead-strip` | `zip -qr`, `swift package compute-checksum`, `swift build -c release`, `strip -x`, `dlsym(RTLD_DEFAULT, ...)` | **Compressed macOS arm64 bundle: `11 MB`**. **Release binary: `6.8 MB` unstripped, `5.7 MB` stripped** (smaller than the `6.9 MB` standalone `.dylib`!). **Critical:** `dlsym(RTLD_DEFAULT, "wgpuDeviceCreateComputePipeline")` returned `false` (dead-stripped!), while referenced `wgpuGetVersion` returned `true`. Proves direct C symbol references are required. |
| **Exp 5A** | Downstream `MyConsumerApp` -> `SerenaLike` (with full Serena `coreSwiftSettings`: `.strictMemorySafety()`, `.treatAllWarnings(as: .error)`, `InternalImportsByDefault`, `MemberImportVisibility`) -> static `.artifactbundle`, plus binary relocation | `swift run`, `swift build -c release`, copy binary to `/tmp/shipped/`, execute from `/tmp`, run legacy-Apple-import grep | **PASS (0.58s debug / 1.21s release).** Transitive `linkerSettings` propagated to `MyConsumerApp` with zero flags in consumer `Package.swift`; relocated standalone binary ran cleanly from `/tmp`; legacy Apple import guard passed with zero matches in `Sources/`. |
| **Exp 5B** | Dynamic `.xcframework` wrapping `libwgpu_native.dylib` under Swift 6.4.3 default `swiftbuild` | `swift run DynXCApp`, `swift build -c release`, `otool -l` (`LC_RPATH`), relocation test | **CRASHED EVEN ON `swift run`!** `dyld: Library not loaded: @rpath/WGPUDyn.framework/WGPUDyn`. `swiftbuild` only emitted `LC_RPATH = /usr/lib/swift` and did not copy the dynamic framework alongside the executable. Relocated release binary failed identically. |
| **Exp 6A** | Swift Testing (`import Testing`) + `--build-system native` + Swift 6.4 `traits:` syntax (`.default(enabledTraits:)`, `swift package show-traits`) | `swift test`, `swift test --build-system native`, `swift package show-traits` | **PASS on both `swiftbuild` (2.49s) and `native` (3.82s).** `show-traits` cleanly reported `BundledWGPU ... (default)`. |
| **Exp 7** | Sharing ONE dependency package between an enabled binary target (`CSDLStub`) and a trait-disabled binary target (`CWGPURemote`) | `CombinedDeps` exposes both; `App7` enables `BundledSDL` only | **DOWNLOADED `CWGPURemote` ANYWAY!** Confirms SwiftPM prunes remote binary downloads at **`.package(...)` granularity**, not per-target within a loaded package. Therefore `wgpu-native` **must** live in a separate companion package (`serena-wgpu-deps`) from `SDL3`/`accesskit-c` (`serena-deps`) so macOS post-`SerenaMetal` truly downloads 0 bytes of `wgpu-native`. |

### 2.3 SwiftPM 6.4 Format Support Matrix Across Platforms

Per the official [SwiftPM Artifact Bundle Reference](https://docs.swift.org/main/documentation/packagemanagerdocs/artifactbundlereference/), [SE-0482](https://github.com/swiftlang/swift-evolution/blob/main/proposals/0482-swiftpm-static-library-binary-target-non-apple-platforms.md) (implemented in Swift 6.2+), and Experiments 1–6:

| `.binaryTarget` Format | macOS / iOS | Linux (`x86_64` / `aarch64`) | Windows (`x86_64`) | Verdict for Serena |
|---|---|---|---|---|
| `.artifactbundle` `type: "staticLibrary"` (`schemaVersion: "1.2"`) | **Supported** (Exp 1, 4, 5A, 6A) | **Supported** (SE-0482 primary target + `experimental-audit-binary-artifact`) | **Supported** (`.lib` via SE-0482) | **PRIMARY FORMAT.** Single cross-platform standard, zero `@rpath`, dead-stripped single executable. |
| `.artifactbundle` `type: "dynamicLibrary"` | **Rejected** (Exp 2) | **Rejected** (Exp 2; PR #8249 unmerged) | **Rejected** (use `experimentalWindowsDLL` if DLL needed) | **Do not use.** |
| `.xcframework` (static `.a`) | Supported | **Unsupported** (Apple-only) | **Unsupported** (Apple-only) | Unnecessary when SE-0482 `.artifactbundle` already works natively on macOS/iOS and unifies all platforms. (Reserve `.xcframework` only if an Apple-only binary Swift framework is ever needed for Xcode App Store distribution.) |
| `.xcframework` (dynamic `.framework`) | **Broken for CLI `swift run`** under `swiftbuild` (Exp 5B) + requires `Frameworks/` embedding & `@rpath` fixups | **Unsupported** | **Unsupported** | **Do not use.** |
| `.artifactbundleindex` (SE-0305) | Supported with caveats | Supported with caveats | Supported with caveats | **Defer for now.** Downloads only matching host triple, but suffers from re-extraction on every `swift package resolve` ([swift-package-manager#9976](https://github.com/swiftlang/swift-package-manager/issues/9976)), uses `hostToolchain.targetTriple` (hurts cross-compile), and hard-errors if host triple has no entry. Revisit once SwiftPM fixes #9976 and #9171. |

### 2.4 Static vs. Dynamic Linking Tradeoffs & Licensing

| Dimension | Static Linking (`.a` / `.lib` in `.artifactbundle`) — **Recommended** | Dynamic Linking (`.dylib` / `.so` / `.dll`) |
|---|---|---|
| **Downstream `swift run`** | **Zero setup, works everywhere** (Exp 5A) | Broken under `swiftbuild` `.xcframework` (Exp 5B); impossible via `.artifactbundle` on Linux (Exp 2) |
| **Shippable binary UX** | **Single executable** (`otool -L` / `ldd` show OS libs only) | Must ship sidecar `.dylib`/`.so`/`.dll`, manage `@rpath` / `$ORIGIN` / `codesign` for every library |
| **Release binary size** | **Smaller than shipping `.dylib`s!** Dead-stripping shrinks 34 MB `libwgpu_native.a` -> **5.7 MB** stripped (Exp 4) | Must ship full unstripped 6.9 MB `libwgpu_native.dylib` + 2.5 MB `libSDL3.dylib` (~9.4 MB sidecars) |
| **Incremental debug relink** | ~0.6–1.2s in Exp 1 & 5A (fast on `ld_prime` / `lld` / `mold`; zero archive re-extraction once cached) | Marginally faster link (~0.2s saved), outweighed by runtime loader fragility |
| **Licensing compliance** | **100% static-link friendly (ZERO LGPL!):** `wgpu-native` is **MIT OR Apache-2.0**, `SDL3` is **zlib**, `accesskit-c` is **Apache-2.0 OR MIT**. Ship attribution notices in `THIRD_PARTY_LICENSES.md`. | Same permissive licenses; no LGPL relinking obligation exists |
| **Runtime OS display/GPU flexibility** | **Fully preserved!** On Linux, both `libwgpu_native.a` (`ash`) and `libSDL3.a` (official [SDL3 Linux README](https://wiki.libsdl.org/SDL3/README-linux)) dynamically `dlopen` `libvulkan.so.1`, `libwayland-client.so.0`, `libX11.so.6`, `libxkbcommon.so.0`, and `libdecor-0.so.0` at runtime. | Identical runtime driver `dlopen` behavior |
| **Mock-dylib tests & custom driver dev** | **Preserved** via `SERENA_WEBGPU_LIB` / `SERENA_SDL3_LIB` / `SERENA_ACCESSKIT_LIB` checked *before* static proc table | Native via `dlopen` |

### 2.5 System Linker Dependencies & Serena's Zero-Legacy-Apple-Framework Rule

Static `.a` / `.lib` archives require explicit OS system libraries at link time (declared in `Package.swift` `linkerSettings` with strict `.when(platforms:)` guards):

| Library | macOS (`arm64` / `x86_64`) | Linux (`x86_64` / `aarch64`) | Windows (`x86_64`) |
|---|---|---|---|
| **`wgpu-native`** (`libwgpu_native.a` / `wgpu_native.lib`) | `Metal`, `QuartzCore`, `Foundation`, `objc` *(empirically verified Exp 1, 4, 5A)* | `m`, `dl`, `pthread` (`libvulkan.so.1` loaded dynamically by `ash`) | `d3dcompiler`, `ws2_32`, `userenv`, `bcrypt`, `ntdll`, `opengl32`, `propsys`, `runtimeobject` |
| **`SDL3` (lean video-only)** (`libSDL3.a` / `SDL3-static.lib`) | `Cocoa`, `AppKit`, `CoreFoundation`, `CoreGraphics`, `CoreVideo`, `CoreServices`, `Foundation`, `IOKit`, `Carbon`, `Metal`, `QuartzCore`, `UniformTypeIdentifiers`, `objc`, `iconv` *(exact set audited from `sdl3.pc` in CI; zero Audio/GameController/CoreHaptics/AVFoundation bloat)* | `m`, `dl`, `pthread` *(Wayland/X11/xkbcommon/dbus all `dlopen`'d at runtime!)* | `user32`, `gdi32`, `winmm`, `imm32`, `ole32`, `oleaut32`, `version`, `uuid`, `advapi32`, `setupapi`, `shell32`, `cfgmgr32` |
| **`accesskit-c`** (`libaccesskit.a` / `accesskit.lib`) | `AppKit`, `Foundation`, `CoreFoundation`, `objc`, `c++` *(from upstream `accesskit-config.cmake`)* | `m` *(pure-Rust `zbus` over D-Bus/AT-SPI; zero GTK/ATK C deps!)* | `bcrypt`, `ntdll`, `propsys`, `runtimeobject`, `uiautomationcore`, `userenv`, `ws2_32` |

**Compatibility with Serena's "Zero Legacy Apple UI Frameworks" invariant (`AGENTS.md`):**
- Serena's rule prohibits importing `AppKit`, `UIKit`, `CoreGraphics`, `CoreText`, `CoreAnimation`, `QuartzCore`, `Combine`, `SwiftUI`, `Foundation`, `Dispatch`, or `ObjectiveC` in any Swift source file under `Sources/` or `Examples/`.
- Today, `dlopen("libSDL3.dylib")` and `dlopen("libwgpu_native.dylib")` on macOS **already** load those exact OS frameworks into the process at runtime (`otool -L` proved `libSDL3.0.dylib` links `AppKit`/`Cocoa`/`CoreGraphics`/`Foundation` and `libwgpu_native.dylib` links `Metal`/`QuartzCore`/`Foundation`/`libobjc`).
- Placing `.linkedFramework(...)` entries exclusively inside isolated, platform-conditioned C-bridge targets (`SerenaWGPUBridge`, `SerenaSDL3Bridge`, `SerenaAccessKitBridge`) keeps **zero legacy Apple imports in Swift source** (verified by the Exp 5A legacy-import grep), keeps Linux/Windows/Android/Wasm builds 100% free of Apple framework flags, and lets **Phase 12 (`SerenaMetal`)** eliminate `wgpu-native` on macOS/iOS altogether.

### 2.6 Critical Gotcha: Private Repository (`vercel-labs/serena`) Binary Hosting

Because `vercel-labs/serena` is currently **PRIVATE**:
- SwiftPM's `.binaryTarget(url:checksum:)` uses plain HTTP(S) and **does not inherit SSH git credentials**.
- Standard GitHub Release download URLs (`https://github.com/vercel-labs/serena/releases/download/.../artifact.zip`) return **`404 Not Found`** for private repositories even when `~/.netrc` is configured with a PAT.
- The GitHub REST asset endpoint (`https://api.github.com/repos/.../releases/assets/<id>`) requires an `Accept: application/octet-stream` header that SwiftPM does not send (returning asset metadata JSON instead of the zip and triggering a checksum mismatch).

**Clean Resolution:**
- Publish the third-party open-source binary bundles in **public** GitHub repositories under `vercel-labs`:
  1. **`swift-cloud/serena-deps`** (public): hosts the GitHub Actions build/repackage pipeline, ALL release `.artifactbundle.zip` assets (with SHA-256 checksums and upstream license files), AND the SwiftPM manifest vending `CSDL3Bin` and `CAccessKitBin`.
  2. **`swift-cloud/serena-wgpu-deps`** (public): tiny manifest-only SwiftPM repository vending ONLY `CWGPUNativeBin`, pointing its `.binaryTarget(url:checksum:)` URLs at `swift-cloud/serena-deps`'s public GitHub Releases!
- **Why this solves two hard problems at once:**
  1. Zero `.netrc` / token hacks for private-repo consumers or CI runners, with zero Serena proprietary code exposed (only Apache-2.0/MIT/zlib upstream C/Rust binaries).
  2. Satisfies **Experiment 3G & Experiment 7**: because `CWGPUNativeBin` resides in its own `.package(...)`, disabling the `BundledWGPU` trait on macOS (post-`SerenaMetal`) or disabling all desktop traits on headless/Wasm/Android causes SwiftPM to **skip downloading `wgpu-native` completely (0 bytes)**.

---

## 3. Recommended Architecture (`wgpu-native`, `SDL3`, `accesskit-c`, & `SerenaMetal` Split)

### 3.1 Artifact Bundle Layout (`info.json` + Directory Tree)

Every binary dependency is packaged as a standard SE-0482 `.artifactbundle` zipped with deterministic timestamps/permissions (so `swift package compute-checksum` is reproducible).

#### Example: `SerenaWGPU.artifactbundle` (`wgpu-native v29.0.1.1`)

```text
SerenaWGPU.artifactbundle/
├── info.json
├── LICENSE-APACHE
├── LICENSE-MIT
├── include/
│   ├── module.modulemap
│   └── webgpu/
│       ├── webgpu.h
│       └── wgpu.h
├── macos-arm64/
│   └── lib/libwgpu_native.a
├── macos-x86_64/
│   └── lib/libwgpu_native.a
├── linux-x86_64/
│   └── lib/libwgpu_native.a
├── linux-aarch64/
│   └── lib/libwgpu_native.a
└── windows-x86_64/
    └── lib/wgpu_native.lib
```

**`SerenaWGPU.artifactbundle/include/module.modulemap`:**
```c
module CWGPUNativeBin {
  header "webgpu/webgpu.h"
  header "webgpu/wgpu.h"
  export *
}
```

**`SerenaWGPU.artifactbundle/info.json`:**
```json
{
  "schemaVersion": "1.2",
  "artifacts": {
    "wgpu-native": {
      "version": "29.0.1.1",
      "type": "staticLibrary",
      "variants": [
        {
          "path": "macos-arm64/lib/libwgpu_native.a",
          "supportedTriples": ["arm64-apple-macosx"],
          "staticLibraryMetadata": {
            "headerPaths": ["include"],
            "moduleMapPath": "include/module.modulemap"
          }
        },
        {
          "path": "macos-x86_64/lib/libwgpu_native.a",
          "supportedTriples": ["x86_64-apple-macosx"],
          "staticLibraryMetadata": {
            "headerPaths": ["include"],
            "moduleMapPath": "include/module.modulemap"
          }
        },
        {
          "path": "linux-x86_64/lib/libwgpu_native.a",
          "supportedTriples": ["x86_64-unknown-linux-gnu"],
          "staticLibraryMetadata": {
            "headerPaths": ["include"],
            "moduleMapPath": "include/module.modulemap"
          }
        },
        {
          "path": "linux-aarch64/lib/libwgpu_native.a",
          "supportedTriples": ["aarch64-unknown-linux-gnu"],
          "staticLibraryMetadata": {
            "headerPaths": ["include"],
            "moduleMapPath": "include/module.modulemap"
          }
        },
        {
          "path": "windows-x86_64/lib/wgpu_native.lib",
          "supportedTriples": ["x86_64-unknown-windows-msvc"],
          "staticLibraryMetadata": {
            "headerPaths": ["include"],
            "moduleMapPath": "include/module.modulemap"
          }
        }
      ]
    }
  }
}
```

#### Download-Size Optimization (Per-OS Bundles + Cross-Compile Escape Hatch)

Experiment 4 showed a single-architecture `libwgpu_native.a` compresses to **~11 MB** (all 5 architectures in one zip would be ~55 MB). Meanwhile, lean video-only `libSDL3.a` (~1.8 MB/arch) and `libaccesskit.a` (~1.8 MB/arch) are ~9 MB each even across all 5 architectures.

To keep developer downloads snappy (~11–22 MB instead of ~55 MB) **without breaking cross-compilation (`--swift-sdk`)**:
- The CI release workflow publishes **per-OS zips** (`SerenaWGPU-macos.artifactbundle.zip`, `SerenaWGPU-linux.artifactbundle.zip`, `SerenaWGPU-windows.artifactbundle.zip`) **plus** an all-platform zip (`SerenaWGPU-all.artifactbundle.zip`) on the same GitHub Release tag.
- `swift-cloud/serena-wgpu-deps/Package.swift` uses `#if os(macOS)` / `#if os(Linux)` / `#if os(Windows)` by default to pull only the host OS's ~11–22 MB archive, AND exposes an opt-in trait `AllPlatforms` (enabled automatically if a developer passes `--traits AllPlatforms` when cross-compiling via `--swift-sdk`) that points at `SerenaWGPU-all.artifactbundle.zip`!
- `SerenaSDL3.artifactbundle` and `SerenaAccessKit.artifactbundle` follow the exact same `schemaVersion: "1.2"` / `type: "staticLibrary"` structure (exposing `CSDL3Bin` with minimal `SDL3/SDL.h` + `SDL3/SDL_metal.h` headers, and `CAccessKitBin` with `accesskit.h`), and are small enough (~8–10 MB each across all 5 desktop architectures) to ship as a single multi-platform `.artifactbundle.zip` each.

> **Linux glibc compatibility rule (per SE-0482):** Build Linux `libSDL3.a` inside an oldest-supported-glibc container (`ubuntu:22.04` / `manylinux_2_28` / Amazon Linux 2023) so the resulting static archive links cleanly on Ubuntu 22.04, Ubuntu 24.04, Debian 12+, Fedora, and Arch without `GLIBC_2.38+` symbol errors. Run `swift package experimental-audit-binary-artifact` on every Linux artifact bundle in CI to verify zero unexpected undefined symbols!

### 3.2 Automated GitHub Actions Release Workflow (`.github/workflows/publish-binary-deps.yml`)

Hosted in **`swift-cloud/serena-deps`**, triggered manually (`workflow_dispatch` with pinned version inputs) or on version tag push (`deps-v*`):

```yaml
name: Publish Serena Binary Dependencies

on:
  workflow_dispatch:
    inputs:
      release_tag:
        description: "Release tag (e.g. deps-2026.12.0)"
        required: true
      wgpu_version:
        description: "Pinned gfx-rs/wgpu-native tag"
        default: "v29.0.1.1"
      sdl3_version:
        description: "Pinned libsdl-org/SDL tag"
        default: "release-3.4.22"
      accesskit_version:
        description: "Pinned AccessKit/accesskit-c tag"
        default: "v0.23.2"

permissions:
  contents: write

jobs:
  build-sdl3:
    strategy:
      fail-fast: true
      matrix:
        include:
          - id: macos-arm64
            os: macos-15
            triple: arm64-apple-macosx
            cmake_arch: arm64
          - id: macos-x86_64
            os: macos-15-intel
            triple: x86_64-apple-macosx
            cmake_arch: x86_64
          - id: linux-x86_64
            os: ubuntu-22.04
            triple: x86_64-unknown-linux-gnu
          - id: linux-aarch64
            os: ubuntu-22.04-arm
            triple: aarch64-unknown-linux-gnu
          - id: windows-x86_64
            os: windows-2022
            triple: x86_64-unknown-windows-msvc
    runs-on: ${{ matrix.os }}
    steps:
      - name: Install Linux SDL3 header-only build deps (runtime dlopen'd)
        if: runner.os == 'Linux'
        run: |
          sudo apt-get update -qq
          sudo apt-get install -y -qq cmake ninja-build pkg-config \
            libx11-dev libxext-dev libxrandr-dev libxcursor-dev libxfixes-dev \
            libxi-dev libxss-dev libxkbcommon-dev libwayland-dev wayland-protocols \
            libdecor-0-dev libdbus-1-dev libibus-1.0-dev
      - name: Fetch & verify pinned SDL3 source tarball
        run: ./scripts/fetch-sdl3-src.sh "${{ inputs.sdl3_version }}"
      - name: Build lean video-only static libSDL3.a / SDL3-static.lib
        run: |
          cmake -S sdl3-src -B sdl3-build -G Ninja \
            -DCMAKE_BUILD_TYPE=Release \
            -DSDL_STATIC=ON -DSDL_SHARED=OFF -DSDL_TEST_LIBRARY=OFF \
            -DSDL_VIDEO=ON -DSDL_RENDER=OFF -DSDL_GPU=OFF \
            -DSDL_AUDIO=OFF -DSDL_JOYSTICK=OFF -DSDL_HAPTIC=OFF \
            -DSDL_HIDAPI=OFF -DSDL_POWER=OFF -DSDL_SENSOR=OFF \
            -DSDL_CAMERA=OFF -DSDL_DIALOG=OFF -DSDL_TRAY=OFF \
            -DSDL_WAYLAND_SHARED=ON -DSDL_X11_SHARED=ON -DSDL_X11_XKBCOMMON_SHARED=ON
          cmake --build sdl3-build --parallel
          cmake --install sdl3-build --prefix "dist/${{ matrix.id }}"
      - uses: actions/upload-artifact@v4
        with:
          name: sdl3-${{ matrix.id }}
          path: dist/${{ matrix.id }}

  repackage-and-audit:
    needs: [build-sdl3]
    runs-on: ubuntu-24.04
    container:
      image: swift:6.4
    steps:
      - uses: actions/checkout@v4
      - uses: actions/download-artifact@v4
        with:
          path: artifacts/
      - name: Fetch & SHA-256 verify upstream wgpu-native & accesskit-c release archives
        run: |
          bash scripts/repackage-wgpu.sh "${{ inputs.wgpu_version }}" out/
          bash scripts/repackage-sdl3.sh "${{ inputs.sdl3_version }}" artifacts/ out/
          bash scripts/repackage-accesskit.sh "${{ inputs.accesskit_version }}" out/
      - name: Audit Linux static library ABI (SE-0482)
        run: |
          swift package experimental-audit-binary-artifact out/SerenaWGPU-linux.artifactbundle
          swift package experimental-audit-binary-artifact out/SerenaSDL3.artifactbundle
          swift package experimental-audit-binary-artifact out/SerenaAccessKit.artifactbundle
      - name: Zip deterministically, compute SwiftPM checksums, and publish GitHub Release
        env:
          GH_TOKEN: ${{ secrets.GITHUB_TOKEN }}
        run: |
          bash scripts/zip-and-checksum.sh out/ release-assets/
          gh release create "${{ inputs.release_tag }}" release-assets/* \
            --title "Serena Binary Dependencies (${{ inputs.release_tag }})" \
            --notes-file release-assets/CHECKSUMS.md
```

*Note on `experimental-audit-binary-artifact` for `libwgpu_native.a` / `libSDL3.a` / `libaccesskit.a`:* All three static archives on Linux depend only on `libc`/`libm`/`libdl`/`libpthread` (with `libvulkan.so.1`, Wayland, X11, and D-Bus loaded via `dlopen` or sockets), so the SE-0482 Linux audit passes cleanly and catches any accidental link regression (e.g., if a CMake flag accidentally linked `libX11` or `libwayland-client` directly instead of `SHARED=ON`!).

### 3.3 Exact `Package.swift` Target Graph & Traits (Pre- and Post-`SerenaMetal`)

#### Companion Packages

1. **`swift-cloud/serena-wgpu-deps/Package.swift`** (dedicated package for `wgpu-native` so package-level trait pruning works — Experiment 3G & 7):
```swift
// swift-tools-version: 6.4
import PackageDescription

let baseURL = "https://github.com/swift-cloud/serena-deps/releases/download/deps-2026.12.0"

// Host-scoped default keeps downloads ~11-22 MB; `AllPlatforms` trait enables `--swift-sdk` cross-compile.
#if os(macOS)
  let hostBundleURL = "\(baseURL)/SerenaWGPU-macos.artifactbundle.zip"
  let hostBundleChecksum = "<sha256-macos>"
#elseif os(Linux)
  let hostBundleURL = "\(baseURL)/SerenaWGPU-linux.artifactbundle.zip"
  let hostBundleChecksum = "<sha256-linux>"
#elseif os(Windows)
  let hostBundleURL = "\(baseURL)/SerenaWGPU-windows.artifactbundle.zip"
  let hostBundleChecksum = "<sha256-windows>"
#else
  let hostBundleURL = "\(baseURL)/SerenaWGPU-all.artifactbundle.zip"
  let hostBundleChecksum = "<sha256-all>"
#endif

let package = Package(
  name: "serena-wgpu-deps",
  products: [
    .library(name: "CWGPUNativeBin", targets: ["CWGPUNativeBin"]),
  ],
  targets: [
    .binaryTarget(
      name: "CWGPUNativeBin",
      url: hostBundleURL,
      checksum: hostBundleChecksum
    ),
  ]
)
```

2. **`swift-cloud/serena-deps/Package.swift`** (desktop windowing & accessibility static binaries):
```swift
// swift-tools-version: 6.4
import PackageDescription

let baseURL = "https://github.com/swift-cloud/serena-deps/releases/download/deps-2026.12.0"

let package = Package(
  name: "serena-deps",
  products: [
    .library(name: "CSDL3Bin", targets: ["CSDL3Bin"]),
    .library(name: "CAccessKitBin", targets: ["CAccessKitBin"]),
  ],
  targets: [
    .binaryTarget(
      name: "CSDL3Bin",
      url: "\(baseURL)/SerenaSDL3.artifactbundle.zip",
      checksum: "<sha256-sdl3>"
    ),
    .binaryTarget(
      name: "CAccessKitBin",
      url: "\(baseURL)/SerenaAccessKit.artifactbundle.zip",
      checksum: "<sha256-accesskit>"
    ),
  ]
)
```

#### Serena's `Package.swift` — Stage 1 (Before Phase 12 `SerenaMetal`)

```swift
// swift-tools-version: 6.4
// Excerpt showing traits, binary companion packages, and leaf bridge targets:

traits: [
  .default(enabledTraits: ["BundledWGPU", "BundledSDL3", "BundledAccessKit"]),
  .trait(
    name: "BundledWGPU",
    description: "Statically links prebuilt wgpu-native via SwiftPM binary target."
  ),
  .trait(
    name: "BundledSDL3",
    description: "Statically links prebuilt lean video-only SDL3 via SwiftPM binary target."
  ),
  .trait(
    name: "BundledAccessKit",
    description: "Statically links prebuilt accesskit-c via SwiftPM binary target."
  ),
],
dependencies: [
  // ... existing swift-nio, swift-service-lifecycle, swift-subprocess, swift-log, swift-syntax ...
  .package(url: "https://github.com/swift-cloud/serena-wgpu-deps.git", from: "0.1.0"),
  .package(url: "https://github.com/swift-cloud/serena-deps.git", from: "0.1.0"),
],
targets: [
  // Existing header-only CWebGPU stays intact for `dlopen` overrides & headless/Wasm builds.
  .target(name: "CWebGPU", publicHeadersPath: "include"),
  .target(
    name: "SerenaGPU",
    dependencies: [
      "CWebGPU",
      .product(
        name: "CWGPUNativeBin",
        package: "serena-wgpu-deps",
        condition: .when(platforms: [.macOS, .linux, .windows], traits: ["BundledWGPU"])
      ),
      "SerenaCore", "SerenaMotion", "SerenaRender", "SerenaRef",
    ],
    swiftSettings: coreSwiftSettings,
    linkerSettings: [
      // macOS/iOS wgpu-native Metal HAL system frameworks (removed on Apple once SerenaMetal lands)
      .linkedFramework("Metal", .when(platforms: [.macOS, .iOS])),
      .linkedFramework("QuartzCore", .when(platforms: [.macOS, .iOS])),
      .linkedFramework("Foundation", .when(platforms: [.macOS, .iOS])),
      .linkedLibrary("objc", .when(platforms: [.macOS, .iOS])),
      // Linux wgpu-native static archive deps (libvulkan.so.1 is dlopen'd at runtime)
      .linkedLibrary("m", .when(platforms: [.linux])),
      .linkedLibrary("dl", .when(platforms: [.linux])),
      .linkedLibrary("pthread", .when(platforms: [.linux])),
      // Windows wgpu-native D3D12/Vulkan HAL deps
      .linkedLibrary("d3dcompiler", .when(platforms: [.windows])),
      .linkedLibrary("ws2_32", .when(platforms: [.windows])),
      .linkedLibrary("userenv", .when(platforms: [.windows])),
      .linkedLibrary("bcrypt", .when(platforms: [.windows])),
      .linkedLibrary("ntdll", .when(platforms: [.windows])),
      .linkedLibrary("opengl32", .when(platforms: [.windows])),
      .linkedLibrary("propsys", .when(platforms: [.windows])),
      .linkedLibrary("runtimeobject", .when(platforms: [.windows])),
    ]
  ),
  .target(name: "CSDL3", publicHeadersPath: "include"),
  .target(
    name: "SerenaHost",
    dependencies: [
      "CSDL3",
      .product(
        name: "CSDL3Bin",
        package: "serena-deps",
        condition: .when(platforms: [.macOS, .linux, .windows], traits: ["BundledSDL3"])
      ),
      "SerenaCore", "SerenaLayout", "SerenaGPU", "SerenaRuntime",
    ],
    swiftSettings: coreSwiftSettings,
    linkerSettings: [
      // macOS lean video-only SDL3 system frameworks
      .linkedFramework("Cocoa", .when(platforms: [.macOS])),
      .linkedFramework("AppKit", .when(platforms: [.macOS])),
      .linkedFramework("CoreFoundation", .when(platforms: [.macOS])),
      .linkedFramework("CoreGraphics", .when(platforms: [.macOS])),
      .linkedFramework("CoreVideo", .when(platforms: [.macOS])),
      .linkedFramework("CoreServices", .when(platforms: [.macOS])),
      .linkedFramework("Foundation", .when(platforms: [.macOS])),
      .linkedFramework("IOKit", .when(platforms: [.macOS])),
      .linkedFramework("Carbon", .when(platforms: [.macOS])),
      .linkedFramework("Metal", .when(platforms: [.macOS])),
      .linkedFramework("QuartzCore", .when(platforms: [.macOS])),
      .linkedFramework("UniformTypeIdentifiers", .when(platforms: [.macOS])),
      .linkedLibrary("objc", .when(platforms: [.macOS])),
      .linkedLibrary("iconv", .when(platforms: [.macOS])),
      // Linux SDL3 (Wayland/X11/xkbcommon/libdecor are all dlopen'd dynamically)
      .linkedLibrary("m", .when(platforms: [.linux])),
      .linkedLibrary("dl", .when(platforms: [.linux])),
      .linkedLibrary("pthread", .when(platforms: [.linux])),
      // Windows SDL3
      .linkedLibrary("user32", .when(platforms: [.windows])),
      .linkedLibrary("gdi32", .when(platforms: [.windows])),
      .linkedLibrary("winmm", .when(platforms: [.windows])),
      .linkedLibrary("imm32", .when(platforms: [.windows])),
      .linkedLibrary("ole32", .when(platforms: [.windows])),
      .linkedLibrary("oleaut32", .when(platforms: [.windows])),
      .linkedLibrary("version", .when(platforms: [.windows])),
      .linkedLibrary("uuid", .when(platforms: [.windows])),
      .linkedLibrary("advapi32", .when(platforms: [.windows])),
      .linkedLibrary("setupapi", .when(platforms: [.windows])),
      .linkedLibrary("shell32", .when(platforms: [.windows])),
      .linkedLibrary("cfgmgr32", .when(platforms: [.windows])),
    ]
  ),
  .target(name: "CAccessKit", publicHeadersPath: "include"),
  .target(
    name: "SerenaA11y",
    dependencies: [
      "CAccessKit",
      .product(
        name: "CAccessKitBin",
        package: "serena-deps",
        condition: .when(platforms: [.macOS, .iOS, .linux, .windows], traits: ["BundledAccessKit"])
      ),
      "SerenaCore", "SerenaLayout",
    ],
    swiftSettings: coreSwiftSettings,
    linkerSettings: [
      .linkedFramework("AppKit", .when(platforms: [.macOS])),
      .linkedFramework("UIKit", .when(platforms: [.iOS])),
      .linkedFramework("Foundation", .when(platforms: [.macOS, .iOS])),
      .linkedFramework("CoreFoundation", .when(platforms: [.macOS, .iOS])),
      .linkedLibrary("objc", .when(platforms: [.macOS, .iOS])),
      .linkedLibrary("c++", .when(platforms: [.macOS, .iOS])),
      .linkedLibrary("m", .when(platforms: [.linux])),
      .linkedLibrary("bcrypt", .when(platforms: [.windows])),
      .linkedLibrary("ntdll", .when(platforms: [.windows])),
      .linkedLibrary("propsys", .when(platforms: [.windows])),
      .linkedLibrary("runtimeobject", .when(platforms: [.windows])),
      .linkedLibrary("uiautomationcore", .when(platforms: [.windows])),
      .linkedLibrary("userenv", .when(platforms: [.windows])),
      .linkedLibrary("ws2_32", .when(platforms: [.windows])),
    ]
  ),
]
```

> **Note on isolating `linkerSettings` when `Bundled*` traits are disabled:** In `PackageDescription`, `LinkerSetting` supports `.when(platforms:)` but not `.when(traits:)`. Therefore, in the final implementation we place each static library's `linkerSettings` on a tiny 1-file bridge target (`SerenaWGPUBridge`, `SerenaSDL3Bridge`, `SerenaAccessKitBridge`) that `SerenaGPU` / `SerenaHost` / `SerenaA11y` depend on with `condition: .when(traits: ["BundledWGPU"])` (etc.)! That guarantees **zero extra linker flags** when a consumer disables the corresponding trait (e.g., headless server, Wasm32, or macOS post-`SerenaMetal`).

#### Serena's `Package.swift` — Stage 2 (After Phase 12 `SerenaMetal` Replaces `wgpu-native` on Apple Platforms)

Once `SerenaMetal` lands on macOS/iOS, switching defaults takes **3 lines** in `Package.swift`:

```swift
#if os(macOS)
  let defaultTraits: Set<String> = ["SerenaMetal", "BundledSDL3", "BundledAccessKit"]
#else
  let defaultTraits: Set<String> = ["BundledWGPU", "BundledSDL3", "BundledAccessKit"]
#endif

traits: [
  .default(enabledTraits: defaultTraits),
  .trait(name: "SerenaMetal", description: "Native Apple Metal RenderBackend (macOS/iOS)."),
  .trait(name: "BundledWGPU", description: "Statically links prebuilt wgpu-native."),
  .trait(name: "BundledSDL3", description: "Statically links prebuilt lean video-only SDL3."),
  .trait(name: "BundledAccessKit", description: "Statically links prebuilt accesskit-c."),
],
```

**Verified result across every persona (proven by Experiments 3G, 3F, & 7):**
- **macOS/iOS app developer (default):** Builds `SerenaMetal` + static `SDL3` + static `accesskit-c`. SwiftPM **prunes `serena-wgpu-deps` completely -> 0 bytes of `wgpu-native` downloaded, 0 bytes linked, ~31 MiB RSS saved!**
- **macOS differential tester (`SerenaMetal` vs `wgpu-native`):** Runs `swift test --traits defaults,BundledWGPU` (or sets `traits: [.defaults, "BundledWGPU"]`) to link both backends side-by-side.
- **Linux / Windows app developer (default):** Automatically downloads and statically links `wgpu-native` + `SDL3` + `accesskit-c` with zero flags and zero setup scripts.
- **Headless server / Wasm32 / Android developer:** Declares `.package(url: ..., from: "0.2.0", traits: [])` -> **0 bytes of desktop binaries downloaded or linked!**

### 3.4 Clean Runtime Loader Transition (Static Default + `dlopen` Override)

Because Experiment 4 proved SwiftPM's default `--enable-dead-strip` strips unreferenced archive symbols (making `dlsym(RTLD_DEFAULT, ...)` return `nil`), each bridge leaf populates Serena's existing proc-table struct using **direct compile-time C function pointers** when the static binary module is present, while keeping `dlopen` first for explicit overrides and unit tests:

```swift
// Resolution priority (identical pattern across WebGPU, SDL3, and AccessKit):
// 1. Explicit override: `SERENA_WEBGPU_LIB` env var OR non-empty caller `searchPaths`
//    -> dlopen (preserves mock-dylib tests and developer custom builds).
// 2. Statically linked binary (`#if canImport(SerenaWGPUBridge)`):
//    -> `WebGPUDriverProcs.staticallyLinked()` referencing `&wgpuCreateInstance`, etc.
//    -> `WebGPULibraryBox.staticProcessImage` (no-op `deinit`, never calls `dlclose`).
//    -> Zero `dlopen`, dead-strip-safe, zero `@rpath`.
// 3. Dynamic discovery fallback (when consumer disabled `BundledWGPU` trait):
//    -> `.serena-deps/webgpu/lib/`, standard OS paths -> `dlopen`.
// 4. Safe graceful fallback:
//    -> `SerenaRef` software renderer (GPU), `.libraryUnavailable` (SDL3), no-op (AccessKit).
```

Key safety invariants preserved:
- `WebGPULibraryBox` / `SDL3LibraryBox` / `AccessKitLibraryBox` simply store `handle: UnsafeMutableRawPointer? = nil` for `.staticLinked` mode (`deinit` skips `dlclose` when `handle == nil`, `withExtendedLifetime(box)` remains a zero-cost no-op).
- Zero changes to any public API in `SerenaGPU`, `SerenaHost`, `SerenaA11y`, or `SerenaUI`.
- `CWebGPU` retains `#define WGPU_SKIP_DECLARATIONS 1` so there are zero header/symbol collisions; `SerenaWGPUBridge` imports `CWGPUNativeBin` privately (`internal import CWGPUNativeBin`) and converts the linked symbols into `SerenaGPU`'s proc table inside a single small `@safe` file (`< 180` lines).
- Likewise, `SerenaSDL3Bridge` privately imports `CSDL3Bin` (full SDL3 C declarations) and binds the exact 36 function pointers in `SDL3NativeProcs`; `SerenaAccessKitBridge` privately imports `CAccessKitBin` and binds `AccessKitNativeProcs`.

---

## 4. Phase A — Zero-Setup SwiftPM Binary Dependency Distribution

**Goal:** Any external Swift 6.4+ developer can run `swift package init`, add Serena to their `Package.swift`, and run `swift run` to get a **real hardware-accelerated GPU + live SDL3 desktop window + live AccessKit accessibility tree** on macOS, Linux, or Windows with **zero shell setup scripts, zero Homebrew installs, and zero `.dylib`/`.so` copying**.

### 4.1 Concrete Deliverables

1. **Public Binary Dependency Repositories & Release Pipeline (`swift-cloud/serena-deps` + `swift-cloud/serena-wgpu-deps`):**
   - Create public repo **`swift-cloud/serena-deps`** with `.github/workflows/publish-binary-deps.yml`, reproducible repackaging scripts (`scripts/repackage-wgpu.sh`, `scripts/repackage-sdl3.sh`, `scripts/repackage-accesskit.sh`, `scripts/zip-and-checksum.sh`), and `THIRD_PARTY_LICENSES.md`.
   - Build & verify pinned lean video-only `libSDL3.a` / `SDL3-static.lib` (`v3.4.22+`) on `ubuntu-22.04` (glibc floor), `macos-15` (`arm64` + `x86_64`), and `windows-2022`.
   - Repackage SHA-256-verified upstream `wgpu-native v29.0.1.1` and `accesskit-c v0.23.2` static archives into SE-0482 `schemaVersion: "1.2"` `.artifactbundle.zip` archives, gated by `swift package experimental-audit-binary-artifact` on Linux.
   - Publish initial tagged release (`deps-2026.12.0` -> semver `0.1.0`) in `swift-cloud/serena-deps` and matching manifest tag `0.1.0` in **`swift-cloud/serena-wgpu-deps`** (keeping `CWGPUNativeBin` in its own package for trait-level download pruning).

2. **Serena `Package.swift` Traits & Leaf Static Bridge Targets:**
   - Add Swift 6.4 package traits: `BundledWGPU`, `BundledSDL3`, `BundledAccessKit` (all enabled by default in Stage 1; `BundledWGPU` becomes Linux/Windows-only default in Stage 2 once `SerenaMetal` ships).
   - Add three thin `@safe` internal bridge targets (each `< 180` lines, compiling under full `coreSwiftSettings` with `.strictMemorySafety()` + `.treatAllWarnings(as: .error)` and zero legacy Apple Swift imports):
     - **`SerenaWGPUBridge`** (`Sources/SerenaWGPUBridge/`): depends on `CWGPUNativeBin` + `CWebGPU`, owns `wgpu-native` platform `linkerSettings`, exports an internal static proc-table provider (`SerenaWGPUStaticProcs`).
     - **`SerenaSDL3Bridge`** (`Sources/SerenaSDL3Bridge/`): depends on `CSDL3Bin` + `CSDL3`, owns lean video-only `SDL3` platform `linkerSettings`, exports `SerenaSDL3StaticProcs`.
     - **`SerenaAccessKitBridge`** (`Sources/SerenaAccessKitBridge/`): depends on `CAccessKitBin` + `CAccessKit`, owns `accesskit-c` platform `linkerSettings`, exports `SerenaAccessKitStaticProcs`.
   - Wire `SerenaGPU`, `SerenaHost`, and `SerenaA11y` to depend on their respective bridge targets with `condition: .when(platforms: [.macOS, .linux, .windows], traits: ["Bundled..."])`.

3. **Loader Resolution Upgrade (Static Default + Override Preserved):**
   - Update `WebGPUDynamicLoader` / `WebGPUDriverProcs+Loader.swift`, `SDL3DriverProcs.swift`, and `AccessKitLiveDriver+Native.swift` to follow the 4-tier resolution order from Section 3.4:
     1. Explicit env override (`SERENA_WEBGPU_LIB`, `SERENA_SDL3_LIB`, `SERENA_ACCESSKIT_LIB`) or non-empty caller `searchPaths` -> `dlopen`.
     2. Statically linked proc table (`#if canImport(SerenaWGPUBridge)` / `SerenaSDL3Bridge` / `SerenaAccessKitBridge`) -> direct function pointers, reporting `libraryPath = "<static:wgpu-native>"` (etc.) and `WebGPUBackendKind.wgpuNative`.
     3. Legacy `.serena-deps/` + system library `dlopen` search (when consumer disables `Bundled*` traits).
     4. Graceful fallback (`SerenaRef`, `.libraryUnavailable`, no-op a11y).
   - Keep `scripts/fetch-webgpu.sh` only as an optional local override script (documented for custom `wgpu-native` builds), **removing it from `.github/workflows/ci.yml`** and `README.md` Quick Start!

4. **CI & Standalone Downstream Consumer Verification Suite:**
   - Update `.github/workflows/ci.yml`:
     - Remove `bash scripts/fetch-webgpu.sh` from the Linux `swift:6.4` job — prove `swift test` passes with `SERENA_REQUIRE_GPU=1` purely via SwiftPM binary dependencies (only `libvulkan1` + `mesa-vulkan-drivers` Lavapipe ICD installed at OS level).
     - Add a **Downstream Consumer E2E job** (both macOS and Linux) that creates a fresh standalone Swift package outside Serena's git checkout (e.g., `/tmp/serena-consumer-smoke`), adds Serena as a `.package(path: ...)` dependency with **zero linker flags and zero setup scripts**, builds `-c release`, relocates the single binary to an empty temp directory, and asserts:
       - Real GPU backend active (`backendKind == .wgpuNative`, NOT `.softwareReference`), rendering a non-blank PNG matching `SerenaRef` (`maxChannelDelta <= 2`).
       - Real SDL3 window initialization works (`SDL_VIDEO_DRIVER=dummy` in CI, real Cocoa/Wayland locally) without Homebrew or `libsdl3-0` installed.
       - Real AccessKit adapter symbols resolve statically.
       - `otool -L` (macOS) / `ldd` (Linux) shows **zero** non-OS dynamic library paths (no `libwgpu_native`, no `libSDL3`, no `libaccesskit`, no `/opt/homebrew`, no `.serena-deps`).
     - Add a **Zero-Download Headless Trait job** (`swift build --disable-default-traits`) proving `SerenaCore` / `SerenaUI` / `SerenaRef` build cleanly with **0 bytes** of binary artifacts downloaded.

### 4.2 Phase A Hard Exit Gate

- Standalone downstream package in `/tmp/` referencing Serena with **zero setup scripts and zero custom linker flags** builds (`swift build -c release`), relocates to an empty directory, executes real GPU rendering (macOS Metal + Linux Lavapipe Vulkan) and SDL3 initialization (`SDL_VIDEO_DRIVER=dummy`), and passes `otool -L`/`ldd` single-binary purity audit.
- `swift test` passes 100% across all Serena test suites (including mock-dylib `AccessKit` & `SDL3` tests via explicit `searchPaths` override) under Swift 6.4 default `swiftbuild`.
- `swift build --disable-default-traits` builds core/headless targets with **0 bytes** of binary artifacts fetched.
- `swift format lint --strict`, `swift build`, `swift test`, and Linux `swift:6.4` CI are green without running `scripts/fetch-webgpu.sh`.

---

## 5. Phase B — Standalone App Packaging (`serena package`), `.app` / Single-Binary Distribution, & Consumer Docs

**Goal:** Give every Serena developer a turnkey, one-command path from `swift build -c release` to a **signed, notarizable macOS `.app`/`.dmg`**, a **self-contained Linux single binary / AppImage / `.tar.gz`**, or a **HiDPI-aware Windows portable bundle**, documented end-to-end in `docs/building-and-packaging.md`.

### 5.1 CLI Surface: `serena` Executable (`serena package`)

Introduce a lightweight executable product `serena` (backed by a `SerenaCLI` target using `SerenaTooling` + `Subprocess` 1.0, designed to host `serena package` in Phase B and later Phase 13's `serena dev` and `serena init`):

```bash
# Quick release packaging examples:
swift run serena package --product MyApp --format app --bundle-id com.acme.myapp --icon Assets/icon.png
swift run serena package --product MyApp --format dmg --bundle-id com.acme.myapp --sign "Developer ID Application: Acme Inc (TEAMID)" --notarize-profile acme-notary
swift run serena package --product MyApp --format appimage --icon Assets/icon.svg
swift run serena package --product MyApp --format portable-win --gui-subsystem
```

Core flags for `serena package`:
- `--product <name>` (default: auto-detect single executable product from `swift package dump-package`)
- `--format <single-binary|app|dmg|tarball|appimage|portable-win>`
- `--output <dir>` (default: `.serena-dist/`)
- `--bundle-id <reverse-dns>`, `--display-name <name>`, `--version <semver>`, `--build <number>`
- `--icon <path.png|svg|icns>` (uses `SerenaImage` SVG/PNG decoder to synthesize required icon sizes automatically!)
- `--strip` (default `true` for release packaging; runs `strip -x` on macOS, `strip --strip-unneeded` on Linux, and optional `--enable-experimental-strip-products`)
- `--universal` (macOS only: builds `arm64-apple-macosx` + `x86_64-apple-macosx` and combines via `lipo -create`)
- `--sign <identity|-|none>` (default `-` ad-hoc on macOS; optional Authenticode cert on Windows)
- `--entitlements <path.plist>`, `--notarize-profile <keychain-profile>`
- `--verify` (default `true`: audits `otool -L` / `ldd`, `codesign --verify --deep --strict`, and smoke-launches `--help` or `--snap`)

### 5.2 Platform Packaging Specifications

#### 5.2.1 macOS: Single Binary vs. `.app` Bundle & `.dmg`

1. **Single Static Binary (`swift build -c release` / `--format single-binary`):**
   - Because Phase A statically links `SDL3`, `accesskit-c`, and (pre-Phase 12) `wgpu-native` — and Phase 12 `SerenaMetal` uses system `Metal.framework` directly — `.build/release/MyApp` is already a **single self-contained Mach-O binary** (~6–10 MB pre-`SerenaMetal`, **~3–5 MB** post-`SerenaMetal`!).
   - Ideal for CLI tools, Homebrew formulae, and developer utilities launched from Terminal.
   - *Limitation of a bare binary on macOS:* macOS WindowServer treats non-bundled binaries as background/CLI processes unless packaged in an `.app` bundle (no Dock icon, no Cmd+Tab entry, no Spotlight/Finder double-click launch, no document associations or Info.plist metadata).

2. **macOS `.app` Bundle (`serena package --format app`):**
   Produces a standards-compliant bundle layout:
   ```text
   .serena-dist/MyApp.app/
   └── Contents/
       ├── Info.plist
       ├── PkgInfo                  # "APPL????"
       ├── MacOS/
       │   └── MyApp                # stripped arm64 (or universal lipo) Mach-O executable
       ├── Resources/
       │   ├── AppIcon.icns         # auto-generated from PNG/SVG (16..1024px @1x/@2x)
       │   └── *.bundle             # any SwiftPM target resource bundles copied from .build/release/
       └── Frameworks/              # EMPTY for pure-Serena apps! Populated ONLY if user links custom dylibs
   ```
   - **Generated `Contents/Info.plist` keys:**
     - `CFBundleExecutable`, `CFBundleIdentifier`, `CFBundleName`, `CFBundleDisplayName`, `CFBundlePackageType = APPL`, `CFBundleShortVersionString`, `CFBundleVersion`, `CFBundleIconFile = AppIcon`.
     - `LSMinimumSystemVersion = 27.0` (matching Serena's macOS 27.0 Swift 6.4 platform floor).
     - `NSHighResolutionCapable = true` (mandatory for crisp 2x Retina backing scale).
     - `NSSupportsAutomaticGraphicsSwitching = true` (prevents forcing discrete GPU on dual-GPU Macs).
   - **Resource & `@rpath` Audit (`--verify`):**
     - Scans `otool -L Contents/MacOS/MyApp`. For standard Serena apps, **zero non-`/System`/non-`/usr/lib` dylibs exist**, so `Contents/Frameworks/` stays empty and zero `install_name_tool` mutations are required.
     - If a downstream app explicitly depends on a third-party dynamic `.dylib`/`.framework`, `serena package` copies it into `Contents/Frameworks/`, rewrites install names to `@rpath/<lib>`, ensures `LC_RPATH` contains `@executable_path/../Frameworks` (via `install_name_tool -add_rpath`), and signs each embedded binary inside-out before signing the bundle!
     - Copies any SwiftPM `.bundle` resource bundles from `.build/release/` into `Contents/Resources/` (where `Bundle.module` searches first inside macOS `.app` bundles).
   - **Code Signing, Hardened Runtime, Notarization, & `.dmg`:**
     - **Local / Ad-hoc default (`--sign -`):** `codesign --force --deep --sign - MyApp.app` (required on Apple Silicon after stripping or modifying Mach-O headers).
     - **Distribution (`--sign "Developer ID Application: ..."`):** signs with `--options runtime --timestamp` and default hardened-runtime entitlements (`com.apple.security.network.client` opt-in, no JIT/unsigned-exec needed since Serena shaders are WGSL/MSL!).
     - **Notarization (`--notarize-profile <profile>`):** zips via `ditto -c -k --keepParent`, submits via `xcrun notarytool submit --keychain-profile <profile> --wait`, and staples via `xcrun stapler staple MyApp.app`.
     - **Disk Image (`--format dmg`):** stages `MyApp.app` + `/Applications` symlink into a read-only compressed `UDZO` `.dmg` via `hdiutil create -volname <Name> -srcfolder <stage> -ov -format UDZO`, and optionally signs + notarizes the `.dmg`.

#### 5.2.2 Linux: Self-Contained Binary, `.tar.gz`, & AppImage

1. **Dynamic Runtime Boundary Audit:**
   - A release Serena executable built with `swift build -c release` statically embeds `libwgpu_native.a`, `libSDL3.a`, and `libaccesskit.a`.
   - At runtime, it requires **only** standard distro OS libraries (`libc.so.6`, `libm.so.6`, `libdl.so.2`, `libpthread.so.0`, `libgcc_s.so.1`) plus runtime-loaded display/GPU drivers (`libvulkan.so.1` + user's GPU ICD or Lavapipe, `libwayland-client.so.0` or `libX11.so.6`, `libxkbcommon.so.0`).
   - **Swift Standard Library choice (explicitly documented & supported by `serena package`):**
     - **Option A — True single static-stdlib binary (`--static-swift-stdlib`):** passes `swift build -c release --static-swift-stdlib` so `libswiftCore.so` / `libswift_Concurrency.so` / `libswiftSynchronization.so` are linked into the single ELF executable -> ship ONE file!
     - **Option B — Sidecar Swift runtime (`--format tarball` / `--format appimage` default when dynamic stdlib is used):** copies required `libswift*.so` + `libBlocksRuntime.so` + `libdispatch.so` from the Swift toolchain into `lib/`, strips the executable, and sets ELF `RUNPATH` to `'$ORIGIN/../lib'` via `patchelf --set-rpath '$ORIGIN/../lib'` (or `-Xlinker -rpath -Xlinker '$ORIGIN/../lib'` at link time).

2. **Linux AppImage (`serena package --format appimage`) & Portable `.tar.gz` (`--format tarball`):**
   ```text
   MyApp.AppDir/
   ├── AppRun                                    # exec "$HERE/usr/bin/MyApp" "$@"
   ├── com.acme.myapp.desktop                    # FreeDesktop entry (Name, Exec, Icon, Categories)
   ├── com.acme.myapp.png                        # 256x256 icon rendered via SerenaImage
   └── usr/
       ├── bin/
       │   └── MyApp                             # stripped ELF with RUNPATH='$ORIGIN/../lib'
       ├── lib/                                  # Swift runtime .so files (empty if --static-swift-stdlib)
       └── share/
           ├── applications/com.acme.myapp.desktop
           └── icons/hicolor/256x256/apps/com.acme.myapp.png
   ```
   - Runs `ldd usr/bin/MyApp` audit verifying zero build-machine absolute paths (e.g., `/home/runner/...`, `.build/...`, `/usr/local/...`) and zero hard `NEEDED` entries on `libSDL3.so` / `libwgpu_native.so` / `libaccesskit.so` / `libwayland-client.so` / `libX11.so`.
   - Packages `MyApp.AppDir` into `MyApp-x86_64.AppImage` (via `appimagetool` if installed) or `MyApp-linux-x86_64.tar.gz` (always available, zero external tools required).

#### 5.2.3 Windows: Portable `.exe` Bundle & HiDPI Manifest

- `swift build -c release` statically links `wgpu_native.lib`, `SDL3-static.lib`, and `accesskit.lib` directly into `MyApp.exe`.
- **`serena package --format portable-win`** builds a self-contained folder + `.zip`:
  ```text
  MyApp-windows-x86_64/
  ├── MyApp.exe
  ├── MyApp.exe.manifest        # PerMonitorV2 HiDPI + UTF-8 code page + LongPathAware
  ├── swiftCore.dll             # plus required DLLs from Runtimes\<version>\usr\bin
  └── *.resources/              # any SwiftPM resource bundles
  ```
- The Swift 6.4.3 [installer layout](https://github.com/swiftlang/swift-installer-scripts/blob/swift-6.4.3-RELEASE/platforms/Windows/shared/shared.wxs) places `Platforms` and `Runtimes` under one installation root. Follow the executable's COFF imports through the [runtime DLL set](https://github.com/swiftlang/swift-installer-scripts/blob/swift-6.4.3-RELEASE/platforms/Windows/rtl/shared/lib/rtl.shared.lib.wxs). Only the [Swift dispatch overlay](https://github.com/swiftlang/swift-corelibs-libdispatch/blob/swift-6.4.3-RELEASE/src/swift/CMakeLists.txt) and [concurrency executor](https://github.com/swiftlang/swift/blob/swift-6.4.3-RELEASE/stdlib/public/Concurrency/CMakeLists.txt) may import `dispatch.dll`. `WindowsSwiftRuntimeTests` checks these edges, and Windows CI renders a Studio snapshot from the package with only Windows system directories on `PATH`.
- **Generated `MyApp.exe.manifest`:** declares `<dpiAwareness>PerMonitorV2</dpiAwareness>` (prevents blurry 100%-scaled Windows DWM stretching on 150%/200% displays), `<activeCodePage>UTF-8</activeCodePage>`, and `<longPathAware>true</longPathAware>`.
- **`--gui-subsystem` flag:** passes `-Xlinker /SUBSYSTEM:WINDOWS -Xlinker /ENTRY:mainCRTStartup` so double-clicking `MyApp.exe` opens only the Serena desktop window with no stray `cmd.exe` console window.
- Optional Authenticode signing via `signtool.exe` when `--sign` is specified.

### 5.3 Complete Outline for `docs/building-and-packaging.md`

1. **5-Minute Quick Start (`swift package init` -> Live GPU Window):**
   - Exact minimal `Package.swift` (`swift-tools-version: 6.4`, `.macOS("27.0")`, `.package(url: ..., from: "0.2.0")`) and 25-line `main.swift` (`SerenaAppRunner`).
   - Exact `swift run` command on macOS, Linux (noting only standard desktop Vulkan/Wayland/X11 user drivers — or `mesa-vulkan-drivers` in headless CI), and Windows.
2. **SwiftPM Traits & Dependency Matrix:**
   - Table of `SerenaMetal` (macOS/iOS default post-Phase 12), `BundledWGPU`, `BundledSDL3`, `BundledAccessKit`, and `traits: []` for headless servers / Wasm32 / Android (with exact download sizes and binary footprints).
   - How to opt into `BundledWGPU` on macOS for differential testing or `--swift-sdk` Linux cross-compilation.
3. **Release Builds & Size Optimization:**
   - `swift build -c release`, dead-stripping behavior, `--enable-experimental-strip-products`, `--static-swift-stdlib` on Linux, and expected stripped executable sizes (~3–6 MB).
4. **Packaging for End Users (`serena package`):**
   - **macOS:** single binary vs `.app` bundle, `Info.plist` anatomy, auto-icon generation from SVG/PNG, universal `arm64 + x86_64` builds, ad-hoc vs Developer ID signing, Hardened Runtime, `notarytool` notarization, and `.dmg` creation.
   - **Linux:** `--static-swift-stdlib` single binary vs `$ORIGIN/../lib` tarball vs AppImage + `.desktop` integration + `ldd` verification.
   - **Windows:** portable `.zip`, `PerMonitorV2` HiDPI manifest, `/SUBSYSTEM:WINDOWS`, Swift runtime DLL bundling, and Authenticode signing.
5. **Runtime Overrides & Troubleshooting:**
   - `SERENA_GPU_BACKEND=metal|wgpu|ref`, `SERENA_WEBGPU_LIB`, `SERENA_SDL3_LIB`, `SERENA_ACCESSKIT_LIB`, `SDL_VIDEO_DRIVER=wayland|x11|dummy`, and `SERENA_REQUIRE_GPU=1`.
   - Common diagnostics: missing Vulkan ICD on headless Linux (`mesa-vulkan-drivers`), macOS Gatekeeper quarantine on unsigned `.app` downloads, and private-mirror SwiftPM caching (`--cache-path`).
6. **Third-Party Static Library Licensing & Attribution:**
   - Exact license summary for bundled static libraries (`wgpu-native` MIT/Apache-2.0, `SDL3` zlib, `accesskit-c` Apache-2.0/MIT, Inter & JetBrains Mono SIL OFL 1.1) and ready-to-copy `THIRD_PARTY_LICENSES` notice.

### 5.4 Phase B Hard Exit Gate

- `swift run serena package --product serena-studio --format app` generates a valid, ad-hoc signed `SerenaStudio.app` on macOS that passes `codesign --verify --deep --strict`, `otool -L` purity check (zero external non-OS dylibs), valid `Info.plist` (`NSHighResolutionCapable`, `LSMinimumSystemVersion`), and launches cleanly from Finder/`open SerenaStudio.app` outside the repo directory.
- `swift run serena package --product serena-studio --format tarball` (and `--format appimage` when `appimagetool` is present) on Linux produces a relocatable bundle passing `ldd` purity check and executing cleanly from `/tmp/` with `SDL_VIDEO_DRIVER=dummy` + Lavapipe Vulkan.
- Windows manifest generator + portable bundle staging passes unit tests in `SerenaToolingTests` (and full Windows `.exe` smoke run in Windows CI).
- `docs/building-and-packaging.md` is verified step-by-step against a clean `/tmp/` starter project from `swift package init` -> `swift run` -> `serena package`.

---

## 6. Recommended Insertion Point in `PLAN.md`

### 6.1 Where Phase A and Phase B Slot Cleanly into Phases 9–13

Right now `PLAN.md` has Phases **9–13** (`9`: End-to-End Wiring & Visual Craft, `10`: SwiftUI-Grade Primitives & 1M-Row `List`, `11`: Live Desktop Soak & GPU Profiling, `12`: Native `SerenaMetal`, `13`: Multi-Platform CI, `serena dev`, & `v0.2` Release).

**Recommended Roadmap Ordering (Phases 9–15):**

| New Phase | Former Phase | Scope | Why Here? |
|---|---|---|---|
| **Phase 9** | Phase 9 *(in progress)* | End-to-End Engine Wiring & Visual Craft Polish (`Text(spans:)`, GPU `ImageView`/SVG icons, text hit-testing, GPU `ScrollFade`, live a11y) | Completes Phases 0–8 visual/wiring baseline already underway. |
| **Phase 10** *(NEW — Phase A)* | — | **Zero-Setup SwiftPM Binary Dependency Distribution** (`swift-cloud/serena-deps`, `swift-cloud/serena-wgpu-deps`, SE-0482 static `.artifactbundle`s, Traits, static proc-table bridges, zero-script CI & downstream consumer E2E test) | **Land immediately after Phase 9!** Unblocks every downstream SwiftPM consumer right away, removes `scripts/fetch-webgpu.sh` & Homebrew SDL3 friction *before* Phase 11–12 interactive testing, and establishes the `BundledWGPU` separate-package trait boundary that `SerenaMetal` will flip cleanly in Phase 13. |
| **Phase 11** | Phase 10 | SwiftUI-Grade Base Primitives, 1M-Row Variable-Height `List`, `ScrollView`, `Binding`/`EnvironmentValues`/`.task(id:)` | Benefits immediately from zero-setup builds for all demos & benchmarks. |
| **Phase 12** | Phase 11 | Live Interactive Desktop Soak, Multi-Window Shell, & GPU Profiling (`research/09-metal-backend-profile.md`) | Soak-tests the statically linked `SDL3` + `wgpu-native` production binary path before writing Metal. *(Note: profiling doc shifts to `research/09-metal-backend-profile.md` since this plan occupies `08`.)* |
| **Phase 13** | Phase 12 | Native Apple Metal Backend (`SerenaMetal`) **+ Apple `BundledWGPU` Default Cutover** | Flips macOS/iOS default traits from `BundledWGPU` -> `SerenaMetal` in 3 lines of `Package.swift`, immediately dropping macOS `wgpu-native` download to **0 bytes** and idle RSS to `<= 20 MiB`. |
| **Phase 14** *(NEW — Phase B)* | — | **Standalone App Packaging (`serena package`), `.app` / Single-Binary / AppImage / Windows Bundles, & `docs/building-and-packaging.md`** | **Land right after `SerenaMetal`!** `serena package --format app` ships lean native-Metal macOS `.app` bundles (~3–5 MB, zero `wgpu-native` baggage) alongside self-contained Linux/Windows bundles, and creates the `serena` CLI skeleton that Phase 15 extends with `serena dev` & `serena init`. |
| **Phase 15** | Phase 13 | Multi-Platform CI Matrix, `serena dev` Hot-Reload DX, DocC Reference, & `v0.2.0` Release Readiness | Runs full multi-platform CI (Linux, macOS, Windows, Android/Wasm32) including `serena package` smoke artifacts on every release tag, and ships `v0.2.0` with complete build/packaging docs. |

### 6.2 Key Integration Notes for `main`

- **Minimal disruption to Phase 9:** Zero overlap with active Phase 9 work (`SerenaText`, `SerenaRuntime`, `SerenaUI`, `SerenaKit`, `LiveWindowSession+A11y`).
- **One doc number adjustment:** In former Phase 11 (now Phase 12), rename the planned metal profiling report reference from `research/08-metal-backend-profile.md` to `research/09-metal-backend-profile.md` to avoid colliding with this document (`research/08-production-build-and-packaging-plan.md`).
- **One target budget addition in `PLAN.md`:** Add two measurable release gates to the Target Budgets table:
  - *Downstream consumer zero-setup build:* Clean `/tmp/` SwiftPM consumer package builds & runs real GPU + SDL3 with **0 setup scripts**, **0 non-OS dylibs**, and **0 bytes** of `wgpu-native` downloaded on macOS post-`SerenaMetal` (Phase 10 & Phase 13).
  - *Packaged release app bundle:* `serena package --format app` passes `codesign --verify --deep --strict` + `otool -L` purity; Linux tarball/AppImage passes `ldd` purity and launches relocated from `/tmp/` (Phase 14).

