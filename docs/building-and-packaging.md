# Building and packaging Serena applications

Serena is a Swift 6.4+ GPU-rendered UI framework that builds standalone desktop applications across macOS, Linux, and Windows through Swift Package Manager (SwiftPM). Default desktop builds resolve native rendering, windowing, accessibility, and bundled fonts automatically without shell setup scripts or system package managers.

## 5-minute quick start

This walkthrough creates a Swift 6.4 executable package, adds Serena as a dependency, and launches a live GPU-rendered desktop window.

### Prerequisites

- **Swift 6.4 or later** (`swift --version` reporting `6.4.x`), installed via `swiftly` or an official Swift toolchain.
- **macOS 27.0+**: Uses Apple Metal (`SerenaMetal`) plus statically linked `SDL3` and `accesskit-c`. No Homebrew packages or setup scripts are needed.
- **Linux (`x86_64` or `aarch64`)**: Uses statically linked `wgpu-native` (Vulkan), `SDL3`, and `accesskit-c`. Desktop sessions load `libvulkan.so.1` and Wayland or X11 client libraries at runtime (`dlopen`). Headless CI containers need only `libvulkan1` and `mesa-vulkan-drivers` (Lavapipe software Vulkan).
- **Windows (`x86_64`)**: Uses statically linked `wgpu-native` (D3D12/Vulkan), `SDL3`, and `accesskit-c` linked against standard Windows SDK libraries.

### 1. Initialize the package

Create a starter Serena package with `serena init` (which generates `Sources/HelloSerena/HelloSerenaApp.swift` and `tokens.json`) or initialize an empty SwiftPM executable package manually:

```bash
# Starter template with ToolingApp and tokens.json
serena init --name HelloSerena --template counter

# Or create an executable package manually
mkdir HelloSerena && cd HelloSerena
swift package init --type executable --name HelloSerena
```

### 2. Configure `Package.swift`

For a shipping desktop application with zero server or CLI dependencies, depend solely on the slim `Serena` product:

```swift
// swift-tools-version: 6.4
import PackageDescription

let package = Package(
  name: "HelloSerena",
  platforms: [
    .macOS("27.0"),
    .iOS("27.0"),
  ],
  dependencies: [
    .package(url: "https://github.com/vercel-labs/serena.git", from: "0.2.0")
  ],
  targets: [
    .executableTarget(
      name: "HelloSerena",
      dependencies: [
        .product(name: "Serena", package: "serena"),
      ]
    )
  ]
)
```

SwiftPM applies `platforms` on Darwin targets only. Linux and Windows Swift 6.4 toolchains ship the required `Synchronization`, `Observation`, `Span`, and `UniqueArray` standard library APIs directly without OS-version floors, so this manifest builds unmodified on macOS, Linux, and Windows.

Serena exports the slim `Serena` core UI umbrella (re-exporting the 13 core UI modules `SerenaCore` through `SerenaKit` with zero `swift-nio`, `swift-service-lifecycle`, `swift-subprocess`, or `swift-argument-parser` dependencies), granular core libraries (`SerenaCore`, `SerenaMotion`, `SerenaLayout`, `SerenaRender`, `SerenaUI`, `SerenaKit`), opt-in developer/agent/benchmark libraries (`SerenaInspector`, `SerenaTooling`, `SerenaPerf`), the SwiftPM command plugin (`SerenaPlugin`, verb `serena`), and executables (`serena-cli`, `serena-showcase`, `serena-agent-workspace`, `serena-studio`, `serena-bench`). `SerenaMetal` and `SerenaRef` are internal rendering backend targets selected and linked automatically by `SerenaGPU` and `SerenaRuntime` based on active SwiftPM traits.

### 3. Write `Sources/HelloSerena/HelloSerenaApp.swift`

Declare a zero-boilerplate `@main` `App` entry point using `import Serena` alone (`App` synthesizes a synchronous OS Thread-0 `main()` entry point that opens every declared `Window` scene):

```swift
import Observation
import Serena

@AppActor
@Observable
final class CounterModel {
  var count = 0
}

struct CounterView: View {
  @Environment(\.theme) var theme
  @State private var model = CounterModel()

  var body: some View {
    VStack(alignment: .center, spacing: theme.spacing.md, justify: .center) {
      Text("Count: \(model.count)")
        .font(theme.typography.headline)
        .foregroundStyle(.primary)
      ProgressView(value: min(Double(max(model.count, 0)), 10.0), total: 10.0)
        .frame(width: 220)
      Button("Increment") {
        model.count += 1
      }
      .buttonStyle(.borderedProminent)
    }
    .padding(theme.spacing.lg)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(.regularMaterial)
  }
}

@main
struct HelloSerenaApp: App {
  var body: some Scene {
    Window("Hello Serena", width: 800, height: 600) {
      CounterView()
    }
  }
}
```

#### Opt-in `ToolingApp` for CLI flags, `NamedScene`, and live inspection

Add `.product(name: "SerenaTooling", package: "serena")` to your executable target and conform to `ToolingApp` when you want built-in CLI flags (`--window`, `--headless`, `--snap`, `--tree`, `--scene`, `--list-scenes`, `--theme light|dark`, `--size WxH`, `--hot-tokens`, `--inspector-sock`, and `--help`) with zero manual `main()` code:

```swift
import Serena
import SerenaTooling

@main
struct HelloSerenaApp: ToolingApp {
  static let executableName = "HelloSerena"

  var body: some Scene {
    Window("Hello Serena", width: 800, height: 600) {
      CounterView()
    }
    NamedScene("dark-preview", description: "Dark semantic theme preview") {
      CounterView()
    }
    .preferredColorScheme(.dark)
  }
}
```

### 4. Build and run

Run the application from the package directory:

```bash
swift run
```

Platform runtime behavior on `swift run`:

- **macOS**: Compiles `SerenaMetal`, downloads `CSDL3Bin` and `CAccessKitBin` from `swift-cloud/serena-deps`, downloads `0 bytes` of `wgpu-native`, and opens a native Metal window.
- **Linux desktop**: Downloads `CWGPUNativeBin`, `CSDL3Bin`, and `CAccessKitBin`, links them statically, and opens a Vulkan-rendered Wayland or X11 window.
- **Linux headless CI**: Install the Lavapipe Vulkan ICD and capture a PNG and accessibility tree without a display server:

  ```bash
  sudo apt-get update && sudo apt-get install -y --no-install-recommends \
    libvulkan1 mesa-vulkan-drivers
  swift run HelloSerena --snap /tmp/hello.png --tree /tmp/hello.json --settle
  ```

- **Windows**: Downloads the Windows MSVC static artifact bundles, links them statically into `HelloSerena.exe`, and opens a D3D12/Vulkan desktop window.

## SwiftPM traits and binary dependency matrix

Serena distributes prebuilt native C/Rust dependencies as SHA-256-verified SE-0482 `.artifactbundle` static libraries (`schemaVersion: "1.2"`, `type: "staticLibrary"`) across two public companion SwiftPM repositories:

- `swift-cloud/serena-deps`: Vends `CSDL3Bin` (lean video-only `SDL3` `3.4.22` across 5 desktop triples) and `CAccessKitBin` (`accesskit-c` `0.23.2`, host-scoped per OS).
- `swift-cloud/serena-wgpu-deps`: Vends `CWGPUNativeBin` (`wgpu-native` `v29.0.1.1`, host-scoped per OS). Keeping `wgpu-native` in its own SwiftPM package lets SwiftPM trait pruning skip downloading `wgpu-native` completely whenever `BundledWGPU` is disabled.

### Trait matrix

| Trait | Default on | Companion package and product | Binary artifact footprint | Purpose |
| --- | --- | --- | --- | --- |
| `SerenaMetal` | macOS, iOS | System `Metal.framework` (no binary download) | 0 bytes of `wgpu-native` downloaded | Native Apple Metal backend with `MTLStorageModeShared` buffers and direct MSL shaders |
| `BundledWGPU` | Linux, Windows (opt-in on macOS) | `swift-cloud/serena-wgpu-deps` (`CWGPUNativeBin`) | ~11–21 MiB compressed per host OS (`21.0 MiB` on macOS); ~5.7 MiB dead-stripped in release binary | Statically linked `wgpu-native v29.0.1.1` (Vulkan on Linux, D3D12/Vulkan on Windows, Metal HAL on macOS) |
| `BundledSDL3` | macOS, Linux, Windows | `swift-cloud/serena-deps` (`CSDL3Bin`) | Multi-arch bundle (~23 MiB unpacked across 5 triples) | Statically linked lean video-only `SDL3 3.4.22` windowing, input, IME, clipboard, and surface extraction |
| `BundledAccessKit` | macOS, Linux, Windows | `swift-cloud/serena-deps` (`CAccessKitBin`) | Per-OS bundle (~20 MiB unpacked on macOS arm64 + x86_64) | Statically linked `accesskit-c 0.23.2` for VoiceOver, AT-SPI/D-Bus, and Windows UI Automation |
| `traits: []` | None (explicit opt-in) | None | 0 bytes of desktop binaries downloaded | Pure-Swift headless servers, Wasm32, Android, or custom system-library builds |

### Native Metal vs. `wgpu-native` on Apple Silicon

Measured with `swift run -c release serena-bench --gpu-profile --samples 30` on Apple M5 Pro (`arm64-apple-macosx27.2.0`, Swift 6.4.3, `800×600` linear `RGBA16Float` targets):

| Metric | `SerenaMetal` (macOS default) | `wgpu-native` (`BundledWGPU` Metal HAL) | Difference |
| --- | --- | --- | --- |
| Default macOS `serena-wgpu-deps` download | 0 bytes | 21.0 MiB | -21.0 MiB |
| Pre-GPU to post-GPU init RSS | 7.22 to 25.41 MiB (+18.19 MiB) | 7.23 to 33.55 MiB (+26.31 MiB) | -8.14 MiB |
| Final RSS after 3 workloads | 49.42 MiB | 55.92 MiB | -6.50 MiB |
| Cold init + first frame (warm OS Metal cache) | 24.459 ms | 33.387 ms | -26.7% |
| `multi_layer_studio_ui` p50 | 1.723 ms | 3.457 ms | 2.0x faster |
| `thousand_animated_quads_gpu` p50 | 2.197 ms | 3.582 ms | 1.6x faster |
| `variable_list_1m_gpu_scroll` p50 | 0.693 ms | 2.029 ms | 2.9x faster |

### Enabling `BundledWGPU` on macOS

To link `wgpu-native` alongside `SerenaMetal` on macOS (for example, to run differential rendering checks or switch backends via `SERENA_GPU_BACKEND=wgpu`), enable all four desktop traits:

```bash
swift test --traits SerenaMetal,BundledWGPU,BundledSDL3,BundledAccessKit
```

In a downstream `Package.swift`:

```swift
dependencies: [
  .package(
    url: "https://github.com/vercel-labs/serena.git",
    from: "0.2.0",
    traits: ["SerenaMetal", "BundledWGPU", "BundledSDL3", "BundledAccessKit"]
  )
]
```

### Zero-binary builds for headless servers, Wasm32, and Android

Disable all default traits to prune `serena-deps` and `serena-wgpu-deps` completely (`0 bytes` of desktop binary artifacts downloaded and zero desktop C-bridge linker flags emitted):

```swift
dependencies: [
  .package(
    url: "https://github.com/vercel-labs/serena.git",
    from: "0.2.0",
    traits: []
  )
]
```

From the command line inside a package:

```bash
swift build --disable-default-traits --target SerenaUI
```

With `traits: []`, Serena compiles pure-Swift core, layout, text, image, UI, and `SerenaRef` software rendering modules cleanly. On desktop hosts, you can still point `SERENA_WEBGPU_LIB`, `SERENA_SDL3_LIB`, or `SERENA_ACCESSKIT_LIB` at external shared libraries at runtime. On macOS, native trackpad scroll capture lives in the dedicated `CSerenaMacScroll` leaf target so precise scroll phases and momentum continue working even when `BundledSDL3` is disabled and SDL3 is loaded dynamically.

### Cross-compiling with `--swift-sdk`

`serena-wgpu-deps` and `CAccessKitBin` select the host operating system's artifact bundle automatically (`SerenaWGPU-<os>.artifactbundle.zip` and `SerenaAccessKit-<os>.artifactbundle.zip`) based on the build host. `CSDL3Bin` (`SerenaSDL3.artifactbundle.zip`) contains all five desktop triples (`macos-arm64`, `macos-x86_64`, `linux-x86_64`, `linux-aarch64`, and `windows-x86_64`) in a single archive.

When cross-compiling to a different operating system with SwiftPM's `--swift-sdk` flag (for example, building a Linux binary on macOS), disable `BundledWGPU` and `BundledAccessKit` so SwiftPM does not link host-OS static archives into a foreign target:

```swift
dependencies: [
  .package(
    url: "https://github.com/vercel-labs/serena.git",
    from: "0.2.0",
    traits: []
  )
]
```

Or pass `--disable-default-traits` (or explicit cross-safe traits such as `--traits BundledSDL3`) when invoking `swift build`:

```bash
swift build -c release \
  --swift-sdk x86_64-swift-linux-gnu \
  --disable-default-traits
```

Provide the target platform's `wgpu-native` shared library at runtime via `SERENA_WEBGPU_LIB` (and optional `SERENA_SDL3_LIB` / `SERENA_ACCESSKIT_LIB`), or build natively on the target OS in CI when you want statically bundled `wgpu-native` and `accesskit-c` archives linked into the executable.

## Release builds and binary size optimization

Build optimized executables with:

```bash
swift build -c release
```

### Linker dead-stripping and symbol stripping

SwiftPM enables dead-stripping in release builds. Serena's internal static bridge targets (`CSerenaWGPUBridge`, `CSerenaSDL3Bridge`, `CSerenaAccessKitBridge`) reference each required C entry point directly at compile time rather than relying on `dlsym(RTLD_DEFAULT, ...)`. The linker keeps every symbol Serena calls and strips unreferenced object code from the static archives. For example, a `34 MB` `libwgpu_native.a` archive strips down to `~5.7 MB` in a stripped release executable.

To strip local symbols and debug metadata during the build, pass SwiftPM's experimental strip flag:

```bash
swift build -c release --enable-experimental-strip-products
```

You can also strip a release binary after building (performed automatically by `serena package` unless `--no-strip` is passed):

```bash
# macOS (re-sign ad-hoc on Apple Silicon after modifying Mach-O segments)
strip -x .build/release/HelloSerena
codesign --force --sign - .build/release/HelloSerena

# Linux
strip --strip-unneeded .build/release/HelloSerena
```

### Static Swift standard library on Linux

By default on Linux, release executables dynamically link `libswiftCore.so`, `libswift_Concurrency.so`, and companion toolchain shared libraries. To produce one self-contained Linux ELF file with no sidecar Swift `.so` files, pass `--static-swift-stdlib`:

```bash
swift build -c release --static-swift-stdlib
```

### Verifying single-binary purity

Run `otool -L` on macOS or `ldd` on Linux to confirm that no build-machine paths or third-party dynamic libraries leaked into the executable.

On macOS:

```bash
otool -L .build/release/HelloSerena
```

Every linked entry must reside under `/System/Library/Frameworks/` or `/usr/lib/` (for example, `Metal`, `QuartzCore`, `AppKit`, `Cocoa`, `CoreGraphics`, `/usr/lib/libSystem.B.dylib`, and `/usr/lib/swift/libswiftCore.dylib`). Zero entries should reference `/opt/homebrew/`, `.serena-deps/`, `libwgpu_native.dylib`, `libSDL3.dylib`, or `libaccesskit.dylib`.

On Linux:

```bash
ldd .build/release/HelloSerena
```

Expected entries are standard system libraries (`libc.so.6`, `libm.so.6`, `libdl.so.2`, `libpthread.so.0`, `libgcc_s.so.1`, plus `libswift*.so` and `libFoundationEssentials.so` when built without `--static-swift-stdlib`). No `NEEDED` entries should appear for `libFoundationICU.so`, `libwgpu_native.so`, `libSDL3.so`, `libaccesskit.so`, `libvulkan.so.1`, `libwayland-client.so`, or `libX11.so`: `wgpu-native` and `SDL3` open Vulkan, Wayland, X11, and `xkbcommon` via `dlopen` at runtime.

### Portable `FoundationEssentials` and `SerenaMetal` import policy

Serena enforces strict cross-platform import hygiene across `Sources/` and `Examples/`:

- **Zero legacy Apple frameworks**: Swift sources do not import `AppKit`, `UIKit`, `CoreGraphics`, `CoreText`, `CoreAnimation`, `QuartzCore`, `Combine`, `SwiftUI`, `Dispatch`, `ObjectiveC`, or bare unguarded `Foundation`.
- **Portable `FoundationEssentials`**: Where foundation utilities (such as `ProcessInfo` or JSON/file helpers) are needed, Swift sources use the built-in toolchain module guarded as:

  ```swift
  #if canImport(FoundationEssentials)
    internal import FoundationEssentials
  #else
    internal import Foundation
  #endif
  ```

  This links pure-Swift `FoundationEssentials` on Linux, Windows, Android, and Wasm with zero `Dispatch`, `CoreFoundation`, or `libFoundationICU`, while linking OS `Foundation` on macOS and iOS.
- **`SerenaMetal` isolation**: Native Swift `import Metal` and `import QuartzCore` (for `CAMetalLayer` and `CAMetalDrawable`) are permitted strictly inside the Apple-only `SerenaMetal` target behind `#if canImport(Metal)` and `#if canImport(QuartzCore)`. macOS trackpad scroll interop lives in `CSerenaMacScroll`.

### Realistic release binary sizes

Executable size depends on which Serena products your target imports and whether `BundledWGPU` is linked:

| Artifact or component | Unstripped release size | Stripped release size | Notes |
| --- | --- | --- | --- |
| Embedded typography (`CSerenaFonts`) | ~1.35 MB | ~1.35 MB | Inter Regular/Bold (~813 KB) + JetBrains Mono Regular/Bold (~538 KB) embedded via C23 `#embed` |
| `BundledWGPU` static contribution (`libwgpu_native.a`) | ~6.8 MB | ~5.7 MB | Dead-stripped from 34 MB archive (Linux/Windows default, opt-in on macOS) |
| Full flagship `serena-studio` (macOS `arm64`, `SerenaMetal`) | 19 MB | 11 MB | Links `Serena`, `SerenaTooling`, `SerenaInspector` (`SwiftNIO`), `Subprocess`, static `SDL3`, `accesskit-c`, and fonts |
| `serena-bench` (macOS `arm64`, `SerenaMetal`) | 22 MB | 14 MB | Links `SerenaPerf`, `Serena`, static `SDL3`, `accesskit-c`, and fonts |

Because the slim `Serena` umbrella excludes `SerenaInspector`, `SerenaTooling`, and `SerenaPerf`, targets depending only on `Serena` (or narrower products such as `SerenaUI` and `SerenaKit`) build with zero `swift-nio`, `swift-service-lifecycle`, `swift-subprocess`, or `swift-argument-parser` dependencies. Add `SerenaTooling` or `SerenaInspector` only to targets that embed `ToolingApp`, `SerenaAppRunner`, or the live JSON-RPC inspector.

## Packaging for end users (`swift package serena`)

Serena exposes a SwiftPM Command Plugin (`SerenaPlugin`, custom verb `serena`) that packages release builds into platform-native distributables, synthesizes icons, fixes up any optional third-party dynamic libraries, signs artifacts, and runs purity verification checks. Any downstream Swift package depending on Serena can run `swift package serena` directly with zero extra `Package.swift` target configuration.

### SwiftPM command plugin workflow

The `package` subcommand is optional and runs by default when omitted:

```bash
# Interactive terminal (SwiftPM prompts once for write permission)
swift package serena
swift package serena --format app --version 1.2.0
swift package --disable-sandbox serena --format dmg --version 1.2.0

# Non-interactive / CI
swift package --allow-writing-to-package-directory serena
swift package --allow-writing-to-package-directory serena \
  --format app --bundle-id com.acme.myapp --icon Assets/icon.svg
```

Explicit subcommands work identically:

```bash
swift package --allow-writing-to-package-directory serena package --format app
swift package --allow-writing-to-package-directory serena version
swift package --allow-writing-to-package-directory serena help
```

#### Sandbox permissions

| SwiftPM permission flag | When to use |
| --- | --- |
| `--allow-writing-to-package-directory` | Standard release builds, symbol stripping, `otool -L` / `ldd` audits, pure-Swift icon synthesis, `.app` / `.tar.gz` / `portable-win` bundling, and ad-hoc macOS signing (`--sign -`) inside the SwiftPM sandbox |
| `--disable-sandbox` | macOS Developer ID Keychain signing (`--sign "Developer ID Application: ..."`), `hdiutil` disk image creation (`--format dmg`), `xcrun notarytool` notarization (`--notarize-profile`), and specialized build flags (`--universal`, `--static-swift-stdlib`, `--gui-subsystem`) |

Common end-to-end packaging commands:

```bash
# macOS .app bundle (ad-hoc signed inside the SwiftPM sandbox)
swift package --allow-writing-to-package-directory serena \
  --product HelloSerena --format app \
  --bundle-id com.acme.helloserena --icon Assets/icon.png

# macOS universal, Developer ID signed, notarized .dmg for public distribution
swift package --disable-sandbox serena \
  --product HelloSerena --format dmg \
  --bundle-id com.acme.helloserena --display-name "Hello Serena" \
  --version 1.0.0 --build 1 --icon Assets/icon.svg --universal \
  --sign "Developer ID Application: Acme Inc (TEAMID)" \
  --notarize-profile acme-notary

# Linux relocatable AppImage and static-stdlib tarball
swift package --allow-writing-to-package-directory serena \
  --product HelloSerena --format appimage --icon Assets/icon.svg
swift package --disable-sandbox serena \
  --product HelloSerena --format tarball --static-swift-stdlib

# Windows portable HiDPI bundle without a console window
swift package --disable-sandbox serena \
  --product HelloSerena --format portable-win --gui-subsystem
```

### Direct `serena` CLI alternative

Inside the Serena repository checkout or when using a preinstalled `serena` binary on `PATH`, you can invoke the `serena` executable directly with the same subcommands and flags:

```bash
swift run serena-cli package --product serena-studio --format app --bundle-id dev.serena.studio
serena package --product HelloSerena --format tarball --static-swift-stdlib
```

### CLI flag reference

| Flag | Values / syntax | Default | Description |
| --- | --- | --- | --- |
| `--product` | `<name>` | Auto-detected when the package defines a single executable product | Executable product to build and package |
| `--format` | `single-binary`, `app`, `dmg`, `tarball`, `appimage`, `portable-win` | Platform default (`app` on macOS, `tarball` on Linux, `portable-win` on Windows) | Output package format |
| `--output` | `<dir>` | `.serena-dist/` | Destination directory for packaged artifacts |
| `--package-path` | `<dir>` | Current working directory | Path to the SwiftPM package root containing `Package.swift` |
| `--binary` | `<path>` | Built via `swift build -c release` | Reuse an existing compiled executable instead of invoking SwiftPM |
| `--bundle-id` | `<reverse-dns>` | Derived from product name | Bundle identifier (`CFBundleIdentifier` on macOS, `.desktop` ID on Linux) |
| `--display-name` | `<name>` | Product name | User-visible application name in Finder, Dock, desktop menus, and `.dmg` volume |
| `--version` | `<semver>` (or no other arguments) | `0.1.0` | With no other arguments, prints the CLI version; `--version <semver>` sets `CFBundleShortVersionString` / manifest version when packaging |
| `--build` | `<number>` | `1` | Build number (`CFBundleVersion`) |
| `--icon` | `<path>` | Built-in procedural icon | Source icon (`.icns`, `.png`, `.jpg`, `.webp`, or `.svg`); raster and SVG inputs are converted in pure Swift via `SerenaImage` |
| `--strip` / `--no-strip` | Boolean flag | `--strip` | Strip debug and local symbols from the packaged executable |
| `--universal` | Boolean flag | Off | macOS only: build `arm64-apple-macosx` and `x86_64-apple-macosx` slices and merge with `lipo -create` |
| `--static-swift-stdlib` | Boolean flag | Off | Linux only: pass `--static-swift-stdlib` to `swift build -c release` |
| `--gui-subsystem` | Boolean flag | Off | Windows only: link with `/SUBSYSTEM:WINDOWS /ENTRY:mainCRTStartup` to suppress the console window |
| `--sign` | `<identity\|-\|none>` | `-` (ad-hoc) on macOS, `none` elsewhere | Code-signing identity (`-` for macOS ad-hoc, Developer ID string, Windows Authenticode cert, or `none`) |
| `--entitlements` | `<path.plist>` | Minimal generated `<dict/>` plist for Developer ID; none for ad-hoc | macOS entitlements plist passed to `codesign`: defaults to a minimal generated Hardened Runtime entitlements plist (`<dict/>`) for Developer ID signing, or applies the user-supplied entitlements plist for both Developer ID and ad-hoc signing when provided |
| `--notarize-profile` | `<keychain-profile>` | None | macOS `notarytool` keychain profile that submits and staples `.app` and `.dmg` artifacts |
| `--verify` / `--no-verify` | Boolean flag | `--verify` | Run the dynamic dependency purity audit (`otool -L` / `ldd`), bundle structure checks, and `codesign --verify --deep --strict` on signed macOS bundles (does not execute the packaged GUI app automatically) |
| `--dry-run` | Boolean flag | Off | Print the resolved packaging plan and external commands without writing output |
| `-h`, `--help` | Boolean flag | Off | Print CLI usage and packaging flags and exit |

### macOS

#### Single binary vs. `.app` bundle

`--format single-binary` produces a single stripped Mach-O executable suited for CLI utilities, Homebrew formulae, and terminal workflows.

For end-user desktop applications, package an `.app` bundle (`--format app`) or disk image (`--format dmg`). macOS WindowServer treats an unbundled executable as a background CLI process: it receives no Dock icon, does not appear in Cmd+Tab, cannot be launched by double-clicking in Finder or Spotlight, and has no `Info.plist` metadata.

#### `.app` bundle layout and `Info.plist` anatomy

`serena package --format app` produces a standard macOS bundle:

```text
.serena-dist/HelloSerena.app/
└── Contents/
    ├── Info.plist
    ├── PkgInfo                  # "APPL????"
    ├── MacOS/
    │   └── HelloSerena          # stripped arm64 or universal Mach-O executable
    ├── Resources/
    │   ├── AppIcon.icns         # synthesized from PNG or SVG, or copied .icns
    │   └── *.bundle             # SwiftPM target resource bundles copied from .build/release/
    └── Frameworks/              # empty for standard Serena apps; populated only for custom dylibs
```

Generated `Contents/Info.plist` keys:

- `CFBundleExecutable`, `CFBundleIdentifier`, `CFBundleName`, `CFBundleDisplayName`, `CFBundlePackageType` (`APPL`), `CFBundleShortVersionString`, `CFBundleVersion`, and `CFBundleIconFile` (`AppIcon`).
- `NSHighResolutionCapable = true`: Enables 2x Retina backing scale so Serena renders at native physical pixel resolution.
- `LSMinimumSystemVersion = 27.0`: Matches Serena's macOS 27.0 platform floor.
- `NSSupportsAutomaticGraphicsSwitching = true`: Prevents macOS from forcing discrete GPUs on dual-GPU Macs.

Any SwiftPM `.bundle` resource bundles in `.build/release/` are copied into `Contents/Resources/`, where `Bundle.module` searches first inside macOS `.app` bundles.

For standard Serena apps, `Contents/Frameworks/` remains empty because `SDL3` and `accesskit-c` are linked statically and `SerenaMetal` uses system `Metal.framework`. If your application explicitly links third-party standalone `.dylib` libraries (including transitive non-OS `.dylib` dependencies), `serena package` embeds them into `Contents/Frameworks/`, rewrites install names to `@rpath/<library>`, adds `@executable_path/../Frameworks` to `LC_RPATH`, and signs embedded `.dylib` libraries and resource bundles inside-out before signing the `.app` bundle.

#### Pure-Swift `AppIcon.icns` synthesis

Pass a PNG, JPEG, WebP, or SVG source with `--icon Assets/icon.png` or `--icon Assets/icon.svg` (if omitted, Serena generates a built-in default icon). `serena package` decodes and resizes the artwork in pure Swift using `SerenaImage` and writes a multi-resolution `Contents/Resources/AppIcon.icns` (`16×16` through `1024×1024`, `@1x` and `@2x` icon chunks) without requiring `iconutil` or third-party tools. Passing an existing `.icns` file copies it directly after header validation.

#### Universal `arm64` + `x86_64` binaries

Pass `--universal` with `--disable-sandbox` to compile both `arm64-apple-macosx` and `x86_64-apple-macosx` release slices and combine them with `lipo -create`:

```bash
swift package --disable-sandbox serena --product HelloSerena --format app --universal
```

`serena-deps` bundles both `arm64` and `x86_64` static archives for `SDL3` and `accesskit-c`, and `SerenaMetal` links system `Metal.framework` on both architectures.

#### Code signing, Hardened Runtime, notarization, and `.dmg` creation

- **Ad-hoc signing (default `--sign -`)**: Signs inside-out (embedded `.dylib` libraries and `.bundle` resource bundles first, then the `.app` bundle via `codesign --force --sign - HelloSerena.app`, intentionally omitting `--deep` on signing while running `codesign --verify --deep --strict` during verification). When `--entitlements <path.plist>` is passed, `codesign` applies that entitlements plist to the `.app` bundle as well. Apple Silicon requires a valid signature (at minimum ad-hoc) after stripping or editing Mach-O segments.
- **Developer ID signing and Hardened Runtime**: Pass `--sign "Developer ID Application: Acme Inc (TEAMID)"`. `serena package` signs inside-out with `--options runtime --timestamp` (omitting `--deep` on signing), defaulting to a minimal generated Hardened Runtime entitlements plist (`<dict/>`) or applying the user-supplied `--entitlements <path.plist>` when provided (custom `--entitlements` also applies to ad-hoc signing). Because Serena compiles shaders through Apple Metal or `wgpu-native` drivers rather than runtime JIT execution, standard Serena apps do not need `com.apple.security.cs.allow-jit` or `com.apple.security.cs.allow-unsigned-executable-memory`.
- **Notarization and stapling**: Store App Store Connect credentials once in your login keychain:

  ```bash
  xcrun notarytool store-credentials acme-notary \
    --apple-id "dev@acme.com" \
    --team-id "TEAMID" \
    --password "app-specific-password"
  ```

  When `--notarize-profile acme-notary` is passed, `serena package` zips the signed bundle via `ditto -c -k --keepParent`, submits it with `xcrun notarytool submit --keychain-profile acme-notary --wait`, and attaches the ticket with `xcrun stapler staple`.

- **Disk images (`--format dmg`)**: Stages `HelloSerena.app` alongside a `/Applications` symlink, builds a compressed read-only `UDZO` disk image via `hdiutil create -volname "Hello Serena" -srcfolder <stage> -ov -format UDZO`, and signs and notarizes the `.dmg` when `--sign` and `--notarize-profile` are specified.

### Linux

#### Single binary with `--static-swift-stdlib`

To ship a single ELF binary on Linux with zero sidecar `.so` files:

```bash
swift package --disable-sandbox serena \
  --product HelloSerena --format single-binary --static-swift-stdlib
```

`serena-deps` compiles Linux static archives (`libSDL3.a`, `libaccesskit.a`, and `libwgpu_native.a`) against an Ubuntu 22.04 glibc baseline so binaries link and run across Ubuntu 22.04+, Debian 12+, Fedora, and Arch. End-user machines need standard OS system libraries (`libc`, `libm`, `libdl`, `libpthread`) and desktop Vulkan + Wayland or X11 drivers, which are loaded dynamically at runtime.

#### Relocatable `.tar.gz` and `AppImage`

When building with the dynamic Swift standard library (default when `--static-swift-stdlib` is omitted), `serena package` bundles the required Swift toolchain runtime libraries (`libswiftCore.so`, `libswift_Concurrency.so`, `libswiftSynchronization.so`, `libFoundationEssentials.so`, `libBlocksRuntime.so`, `libdispatch.so`) alongside the stripped executable and sets ELF `RUNPATH` to `'$ORIGIN/../lib'`. Moving the extracted tarball or `AppImage` anywhere on the filesystem preserves library lookup.

`serena package --format appimage` stages a FreeDesktop-compliant `AppDir`:

```text
HelloSerena.AppDir/
├── AppRun                                    # exec "$HERE/usr/bin/HelloSerena" "$@"
├── com.acme.helloserena.desktop              # FreeDesktop entry (Name, Exec, Icon, Categories)
├── com.acme.helloserena.png                  # 256x256 PNG synthesized via SerenaImage
└── usr/
    ├── bin/
    │   └── HelloSerena                       # stripped ELF with RUNPATH='$ORIGIN/../lib'
    ├── lib/                                  # Swift runtime .so files (empty if --static-swift-stdlib)
    └── share/
        ├── applications/com.acme.helloserena.desktop
        └── icons/hicolor/256x256/apps/com.acme.helloserena.png
```

- `--format tarball` always produces `<Name>-linux-<arch>.tar.gz` with no external packaging tools required.
- `--format appimage` invokes `appimagetool` (when present on `PATH`) to build `<Name>-<arch>.AppImage`.
- With `--verify` enabled, `serena package` runs `ldd` on `usr/bin/<Product>` to reject build-machine absolute paths (such as `/home/`, `.build/`, or `/usr/local/`) and verify zero hard `NEEDED` entries on `libwgpu_native.so`, `libSDL3.so`, `libaccesskit.so`, `libwayland-client.so`, or `libX11.so`.

### Windows

`swift build -c release` statically links `wgpu_native.lib`, `SDL3-static.lib`, and `accesskit.lib` directly into the `.exe`. `serena package --format portable-win` stages the self-contained `<App>-windows-x86_64/` directory (copying Swift runtime DLLs from `%SDKROOT%\..\Runtimes\` on Windows hosts when available and producing a `.zip` archive on Windows hosts):

```text
HelloSerena-windows-x86_64/
├── HelloSerena.exe
├── HelloSerena.exe.manifest      # PerMonitorV2 HiDPI + UTF-8 code page + longPathAware
├── swiftCore.dll                 # plus Swift runtime DLLs from %SDKROOT%\..\Runtimes\ (Windows hosts, when available)
└── *.resources/                  # SwiftPM target resource bundles, if any
```

#### Application manifest (`PerMonitorV2`, UTF-8, `longPathAware`)

`serena package` generates `<Product>.exe.manifest` so Windows renders at native per-monitor DPI instead of DWM bitmap upscaling, uses UTF-8 for narrow C APIs, and supports paths longer than 260 characters:

```xml
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<assembly xmlns="urn:schemas-microsoft-com:asm.v1" manifestVersion="1.0">
  <assemblyIdentity
    version="1.0.0.0"
    processorArchitecture="*"
    name="com.acme.helloserena"
    type="win32"/>
  <description>Hello Serena</description>
  <application xmlns="urn:schemas-microsoft-com:asm.v3">
    <windowsSettings>
      <dpiAware xmlns="http://schemas.microsoft.com/SMI/2005/WindowsSettings">true/pm</dpiAware>
      <dpiAwareness xmlns="http://schemas.microsoft.com/SMI/2016/WindowsSettings">PerMonitorV2</dpiAwareness>
      <longPathAware xmlns="http://schemas.microsoft.com/SMI/2016/WindowsSettings">true</longPathAware>
      <activeCodePage xmlns="http://schemas.microsoft.com/SMI/2019/WindowsSettings">UTF-8</activeCodePage>
    </windowsSettings>
  </application>
</assembly>
```

#### GUI subsystem, Swift runtime DLLs, and Authenticode signing

- **Suppress the console window (`--gui-subsystem`)**: Passes `-Xlinker /SUBSYSTEM:WINDOWS -Xlinker /ENTRY:mainCRTStartup` so launching `HelloSerena.exe` from Explorer opens only the desktop window without a `cmd.exe` console.
- **Swift runtime DLLs and `.zip` archive**: On Windows hosts, copies available Swift runtime DLLs from `%SDKROOT%\..\Runtimes\` next to `HelloSerena.exe` so end-user machines do not need a Swift toolchain installed, and packages the staged `<App>-windows-x86_64/` directory into a `.zip` archive.
- **Authenticode signing**: Pass `--sign <cert-subject-or-thumbprint>` to sign `HelloSerena.exe` via `signtool.exe`.

## Runtime environment variables and troubleshooting

### Environment variables

Serena resolves native WebGPU, SDL3, and AccessKit libraries in four tiers:

1. Explicit `SERENA_*_LIB` environment variable (or caller-provided `searchPaths`) via `dlopen`.
2. Statically linked bundled archive when the corresponding `Bundled*` SwiftPM trait is enabled.
3. Workspace `.serena-deps/` and standard system shared library search paths via `dlopen`.
4. Safe fallback (`SerenaRef` software renderer for GPU, unavailable error for SDL3 live windowing, or no-op bridge for AccessKit).

| Variable | Values | Default | Effect |
| --- | --- | --- | --- |
| `SERENA_GPU_BACKEND` | `metal`, `wgpu` (alias `webgpu`), `ref` (aliases `reference`, `software`) | Automatic (`SerenaMetal` on Apple when enabled, then `wgpu-native`, then `SerenaRef`) | Selects the active rendering backend at runtime without rebuilding |
| `SERENA_WEBGPU_LIB` | File path to `libwgpu_native.{dylib,so}`, `wgpu_native.dll`, or Dawn | Unset | Forces `dlopen` of the specified WebGPU shared library ahead of the statically bundled archive |
| `SERENA_SDL3_LIB` | File path to `libSDL3.{dylib,so.0}` or `SDL3.dll` | Unset | Forces `dlopen` of the specified SDL3 shared library ahead of the statically bundled archive |
| `SERENA_ACCESSKIT_LIB` | File path to `libaccesskit.{dylib,so}` or `accesskit.dll` | Unset | Forces `dlopen` of the specified `accesskit-c` shared library ahead of the statically bundled archive |
| `SDL_VIDEO_DRIVER` | `wayland`, `x11`, `dummy` (Linux); `cocoa` (macOS); `windows` (Windows) | Auto-detected by SDL3 | Forces a specific SDL3 video driver; use `dummy` in headless CI without a display server |
| `SERENA_REQUIRE_GPU` | `1`, `true`, `TRUE` | Unset | Requires hardware or Lavapipe GPU initialization in GPU test suites and fails instead of falling back to `SerenaRef` |

Set `SERENA_HEADLESS=1` (or pass `--headless`) to prevent `SerenaAppRunner` from opening a window even when SDL3 is available.

### Troubleshooting

#### Missing Vulkan ICD on headless Linux or containers

**Symptom**: On a Linux server or CI container, the app falls back to `SerenaRef`, or `SERENA_REQUIRE_GPU=1 swift test` fails reporting that no hardware GPU adapter is available.

**Diagnosis**: Check whether the Vulkan loader and an ICD manifest are present:

```bash
ldconfig -p | grep libvulkan
ls /usr/share/vulkan/icd.d/
```

If either command returns empty output, the host lacks a Vulkan loader or ICD.

**Fix**: Install the Vulkan loader and Mesa Lavapipe software Vulkan driver:

```bash
# Debian / Ubuntu
sudo apt-get update && sudo apt-get install -y --no-install-recommends \
  libvulkan1 mesa-vulkan-drivers

# Fedora
sudo dnf install -y vulkan-loader mesa-vulkan-drivers
```

When running SDL3 tests without Wayland or X11, also set `SDL_VIDEO_DRIVER=dummy`.

**Verification**:

```bash
SERENA_REQUIRE_GPU=1 SDL_VIDEO_DRIVER=dummy swift test --filter SerenaGPUTests
```

#### macOS Gatekeeper quarantine on unsigned `.app` transfers

**Symptom**: After downloading or transferring an unsigned or ad-hoc-signed `.app` or `.dmg` to another Mac, Gatekeeper blocks launch with an unverified developer or damaged bundle dialog.

**Diagnosis**: Check whether macOS attached the quarantine extended attribute:

```bash
xattr -l HelloSerena.app
```

Presence of `com.apple.quarantine` confirms Gatekeeper is blocking an unnotarized downloaded bundle.

**Fix**:

- For trusted internal testing on your own machine, clear the quarantine attribute:

  ```bash
  xattr -dr com.apple.quarantine HelloSerena.app
  ```

- For external end-user distribution, sign with a Developer ID certificate and notarize with `swift package --disable-sandbox serena --sign "Developer ID Application: ..." --notarize-profile <profile>`. Verify Gatekeeper acceptance with:

  ```bash
  spctl -a -vvv -t exec HelloSerena.app
  ```

#### SwiftPM offline builds, CI caching, and private mirrors

**Symptom**: Ephemeral CI runners redownload artifact bundles on every job, or firewalled build machines fail to fetch packages and release assets from `github.com`.

**Diagnosis**: Inspect whether SwiftPM is recreating `.build/` without a shared cache or failing HTTPS fetches to `github.com/swift-cloud/serena-deps`.

**Fix**:

- Persist SwiftPM's download cache across runs and CI jobs with `--cache-path`:

  ```bash
  swift build --cache-path "$HOME/.cache/swiftpm"
  ```

- For air-gapped environments, resolve once on a connected build machine with `--cache-path`, copy the cache directory and `Package.resolved` to the offline host, and build with `--only-use-versions-from-resolved-file`.
- To route Git clones through an internal mirror, configure SwiftPM mirrors:

  ```bash
  swift package config set-mirror \
    --original https://github.com/vercel-labs/serena.git \
    --mirror https://mirror.internal/vercel-labs/serena.git
  swift package config set-mirror \
    --original https://github.com/swift-cloud/serena-deps.git \
    --mirror https://mirror.internal/swift-cloud/serena-deps.git
  swift package config set-mirror \
    --original https://github.com/swift-cloud/serena-wgpu-deps.git \
    --mirror https://mirror.internal/swift-cloud/serena-wgpu-deps.git
  ```

  If outbound access to GitHub Releases is also blocked, host the `.artifactbundle.zip` assets on your internal artifact server and point the mirrored `serena-deps` and `serena-wgpu-deps` manifests at those URLs with identical SHA-256 checksums.

- For server or non-desktop targets that do not need windowing or `wgpu-native`, declare `traits: []` on the `serena` dependency so SwiftPM skips desktop binary downloads completely.

## Third-party static library and font licensing

Every prebuilt static library and embedded font shipped with Serena uses a permissive license compatible with static linking in both commercial and open-source standalone executables. None of the bundled components carry GPL or LGPL relinking requirements.

| Component | Version | License | Upstream repository | Source in Serena |
| --- | --- | --- | --- | --- |
| `wgpu-native` | `v29.0.1.1` | MIT OR Apache-2.0 | `https://github.com/gfx-rs/wgpu-native` | `swift-cloud/serena-wgpu-deps` (`BundledWGPU`) |
| `SDL3` | `3.4.22` (`release-3.4.22`) | zlib | `https://github.com/libsdl-org/SDL` | `swift-cloud/serena-deps` (`BundledSDL3`) |
| `accesskit-c` | `0.23.2` | Apache-2.0 OR MIT | `https://github.com/AccessKit/accesskit-c` | `swift-cloud/serena-deps` (`BundledAccessKit`) |
| Inter | `v4.1` | SIL OFL 1.1 | `https://github.com/rsms/inter` | `CSerenaFonts` (C23 `#embed`) |
| JetBrains Mono | `v2.304` | SIL OFL 1.1 | `https://github.com/JetBrains/JetBrainsMono` | `CSerenaFonts` (C23 `#embed`) |

### Ready-to-include attribution notice

Include the following notice (together with the full SIL Open Font License 1.1 text from `Sources/CSerenaFonts/fonts/Inter-LICENSE.txt` and `Sources/CSerenaFonts/fonts/JetBrainsMono-OFL.txt`, as required by OFL Condition 2) in your application's `THIRD_PARTY_LICENSES.txt` or About screen:

```text
Third-Party Software and Font Notices

This application embeds or statically links the following open-source components:

1. wgpu-native (v29.0.1.1)
   https://github.com/gfx-rs/wgpu-native
   Dual-licensed under the MIT License and the Apache License, Version 2.0.

2. Simple DirectMedia Layer (SDL3, release-3.4.22)
   https://github.com/libsdl-org/SDL
   Licensed under the zlib License.

3. AccessKit C bindings (accesskit-c, 0.23.2)
   https://github.com/AccessKit/accesskit-c
   Dual-licensed under the Apache License, Version 2.0 and the MIT License.

4. Inter Font Software (v4.1)
   Copyright (c) 2016 The Inter Project Authors (https://github.com/rsms/inter)
   Licensed under the SIL Open Font License, Version 1.1 (https://scripts.sil.org/OFL).

5. JetBrains Mono Font Software (v2.304)
   Copyright 2020 The JetBrains Mono Project Authors (https://github.com/JetBrains/JetBrainsMono)
   Licensed under the SIL Open Font License, Version 1.1 (https://scripts.sil.org/OFL).
```
