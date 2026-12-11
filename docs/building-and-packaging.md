# Packaging recipes and platform reference

Start with the authoritative DocC guides for [creating an app](../Sources/Serena/Serena.docc/GettingStarted.md)
and [packaging and distribution](../Sources/Serena/Serena.docc/PackagingAndDistribution.md).
The latter describes `serena.json`, SwiftPM traits, output formats, and sandbox permissions.
Use this supplement to look up CLI flags, inspect a bundle, set up signing or CI caches, and
prepare third-party notices. For driver issues, see [troubleshooting](../Sources/Serena/Serena.docc/TroubleshootingAndPerformance.md).

In your app package, run `serena package --dry-run` to inspect the plan or `serena package --help`
for all options. From a Serena checkout, select the examples package explicitly when packaging
Studio on macOS:

```sh
swift run serena-cli package --package-path Examples --product serena-studio \
  --format app --bundle-id dev.serena.studio --dry-run
```

## CLI flag reference

| Flag | Values / syntax | Default | Description |
| --- | --- | --- | --- |
| `--product` | `<name>` | Auto-detected when the package defines a single executable product | Executable product to build and package |
| `--format` | `single-binary`, `app`, `dmg`, `pkg`, `tarball`, `appimage`, `deb`, `rpm`, `flatpak`, `portable-win`, `msix`, `installer-win` | Platform default (`app` on macOS, `tarball` on Linux, `portable-win` on Windows) | Output package format (12 total formats) |
| `--output` | `<dir>` | `.serena-dist/` | Destination directory for packaged artifacts |
| `--package-path` | `<dir>` | Current working directory | Path to the SwiftPM package root containing `Package.swift` |
| `--manifest` | `<path>` | Auto-discovered `<package-path>/serena.json` | Explicit path to a `serena.json` manifest |
| `--binary` | `<path>` | Built via `swift build -c release` | Reuse an existing compiled executable instead of invoking SwiftPM |
| `--traits` | `<list>` | Default package traits | Comma-separated SwiftPM traits to enable (repeatable) |
| `--disable-default-traits` | Boolean flag | Off | Pass `--disable-default-traits` to SwiftPM release builds |
| `--bundle-id` | `<reverse-dns>` | Derived from product name | Bundle identifier (`CFBundleIdentifier` on macOS, `.desktop` / AppStream ID on Linux) |
| `--display-name` | `<name>` | Product name | User-visible application name in Finder, Dock, desktop menus, and installers |
| `--version` | `<semver>` | `0.1.0` | Sets `CFBundleShortVersionString` / package version (use `serena version` or `serena --version` for CLI version) |
| `--build` | `<number>` | `1` | Build number (`CFBundleVersion`) |
| `--icon` | `<path>` | Built-in procedural icon | Source icon (`.icns`, `.ico`, `.png`, `.jpg`, `.webp`, or `.svg`); converted in pure Swift via `SerenaImage` |
| `--info-plist` | `<path.plist>` | None | macOS XML plist whose top-level keys merge into generated `Info.plist` |
| `--asset-catalog` | `<path.xcassets>` | None | Optional macOS `.xcassets` catalog compiled into `Assets.car` via `actool` |
| `--mas-profile` | `<path>` | None | Mac App Store `.provisionprofile` embedded into `Contents/embedded.provisionprofile` (requires sandboxed `--entitlements`) |
| `--installer-sign` | `<identity>` | None | macOS Developer ID Installer signing identity for `--format pkg` |
| `--sparkle-feed-url` | `<url>` | None | Sparkle auto-update appcast feed URL (`http`/`https`) |
| `--timestamp-url` | `<url>` | `http://timestamp.digicert.com` | RFC 3161 Authenticode timestamp server URL for Windows `signtool.exe` |
| `--strip` / `--no-strip` | Boolean flag | `--strip` | Strip debug and local symbols from the packaged executable |
| `--universal` | Boolean flag | Off | macOS only: build `arm64-apple-macosx` and `x86_64-apple-macosx` slices, merge with `lipo -create`, and verify dual-arch slices on main binary and embedded dylibs |
| `--static-swift-stdlib` | Boolean flag | Off | Linux only: pass `--static-swift-stdlib` to `swift build -c release` |
| `--gui-subsystem` | Boolean flag | Off | Windows only: link with `/SUBSYSTEM:WINDOWS /ENTRY:mainCRTStartup` to suppress the console window |
| `--sign` | `<identity\|-\|none>` | `-` (ad-hoc) on macOS, `none` elsewhere | Code-signing identity (`-` for macOS ad-hoc, Developer ID string, Windows Authenticode cert, or `none`) |
| `--entitlements` | `<path.plist>` | Minimal generated `<dict/>` plist for Developer ID; none for ad-hoc | macOS entitlements plist passed to `codesign` |
| `--notarize-profile` | `<keychain-profile>` | None | macOS `notarytool` keychain profile that submits and staples `.app`, `.dmg`, and `.pkg` artifacts |
| `--verify` / `--no-verify` | Boolean flag | `--verify` | Run dynamic dependency purity audit (`otool -L` / `ldd` / `llvm-readobj --coff-imports`), bundle structure checks, and signature verification |
| `--dry-run` | Boolean flag | Off | Print the resolved packaging plan and external commands without writing output |
| `-h`, `--help` | Boolean flag | Off | Print CLI usage and packaging flags and exit |

## macOS

### Single binary vs. `.app` bundle

`--format single-binary` produces a single stripped Mach-O executable suited for CLI utilities, Homebrew formulae, and terminal workflows.

For a desktop app, use `--format app` to include `Info.plist`, an icon, and bundled resources.
Use `--format dmg` to distribute the bundle on a disk image.

### `.app` bundle layout and `Info.plist` anatomy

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

### Pure-Swift `AppIcon.icns` synthesis

Pass a PNG, JPEG, WebP, or SVG source with `--icon Assets/icon.png` or `--icon Assets/icon.svg` (if omitted, Serena generates a built-in default icon). `serena package` decodes and resizes the artwork in pure Swift using `SerenaImage` and writes a multi-resolution `Contents/Resources/AppIcon.icns` (`16×16` through `1024×1024`, `@1x` and `@2x` icon chunks) without requiring `iconutil` or third-party tools. Passing an existing `.icns` file copies it directly after header validation.

### Universal `arm64` + `x86_64` binaries

Pass `--universal` with `--disable-sandbox` to compile both `arm64-apple-macosx` and `x86_64-apple-macosx` release slices and combine them with `lipo -create`:

```bash
swift package --disable-sandbox serena --product HelloSerena --format app --universal
```

`serena-deps` bundles both `arm64` and `x86_64` static archives for `SDL3` and `accesskit-c`, and `SerenaMetal` links system `Metal.framework` on both architectures.

### Code signing, Hardened Runtime, notarization, and `.dmg` creation

- **Ad-hoc signing (default `--sign -`)**: Signs inside-out (embedded `.dylib` libraries and `.bundle` resource bundles first, then the `.app` bundle via `codesign --force --sign - HelloSerena.app`, intentionally omitting `--deep` on signing while running `codesign --verify --deep --strict` during verification). When `--entitlements <path.plist>` is passed, `codesign` applies that entitlements plist to the `.app` bundle as well. Apple Silicon requires a valid signature (at minimum ad-hoc) after stripping or editing Mach-O segments.
- **Developer ID signing and Hardened Runtime**: Pass `--sign "Developer ID Application: Acme Inc (TEAMID)"`. `serena package` signs inside-out with `--options runtime --timestamp` (omitting `--deep` on signing), defaulting to a minimal generated Hardened Runtime entitlements plist (`<dict/>`) or applying the user-supplied `--entitlements <path.plist>` when provided (custom `--entitlements` also applies to ad-hoc signing). Because Serena compiles shaders through Apple Metal or `wgpu-native` drivers rather than runtime JIT execution, standard Serena apps do not need `com.apple.security.cs.allow-jit` or `com.apple.security.cs.allow-unsigned-executable-memory`.
- **Notarization and stapling**: Store App Store Connect credentials once in your login keychain:

  ```bash
  xcrun notarytool store-credentials acme-notary
  ```

  When `--notarize-profile acme-notary` is passed, `serena package` zips the signed bundle via `ditto -c -k --keepParent`, submits it with `xcrun notarytool submit --keychain-profile acme-notary --wait`, and attaches the ticket with `xcrun stapler staple`.

- **Disk images (`--format dmg`)**: When `--notarize-profile` is specified, `serena package` notarizes and staples the inner `HelloSerena.app` before running `hdiutil create` to include the ticket in the disk image. It then stages `HelloSerena.app` alongside a `/Applications` symlink, creates a compressed read-only `UDZO` image via `hdiutil create`, and signs and notarizes the `.dmg` itself.
- **Installer packages (`--format pkg`) and Mac App Store**: Produces a macOS component/product `.pkg` installer via `productbuild` (signed with `--installer-sign`), and supports `--mas-profile` + sandboxed `--entitlements` (`com.apple.security.app-sandbox`), `--info-plist` merging, `--asset-catalog` (`actool` -> `Assets.car`), and `--sparkle-feed-url`.

## Linux

### Single binary with `--static-swift-stdlib`

To link the Swift standard library statically on Linux:

```bash
swift package --disable-sandbox serena \
  --product HelloSerena --format single-binary --static-swift-stdlib
```

This flag doesn't remove the need for OS libraries or drivers. A desktop session still needs
Vulkan and Wayland or X11. Inspect the resulting executable with `ldd` on the target system.

### Relocatable `.tar.gz`, `AppImage`, `.deb`, `.rpm`, and `Flatpak`

Use `--static-swift-stdlib` for a verified standalone build when your toolchain's dynamic
`libswift_Concurrency.so` depends on `libdispatch.so`. This occurs in the ARM64 Swift 6.4.3
Linux image. If you supply `--binary`, build it with `swift build -c release --static-swift-stdlib`
first. Packaging a prebuilt executable cannot change how it was linked.

With dynamic linking, `serena package` bundles `libswift*.so`, `libBlocksRuntime.so`, and
`libFoundationEssentials.so`. When `patchelf` is available it sets ELF `RUNPATH` to
`$ORIGIN/../lib` (or `$ORIGIN/../lib/<Product>` for `.deb`/`.rpm`/`.flatpak`). Without it,
launch an extracted tarball through `AppRun` to locate the bundled libraries. Verification
still rejects forbidden dependencies, including transitive ones.

`serena package` supports five Linux distribution formats with a full FreeDesktop `hicolor` icon pyramid (`16x16` through `512x512` PNGs plus optional `scalable/apps/*.svg`), `.desktop` entries with `StartupWMClass`, and AppStream `.metainfo.xml` metadata:

```text
HelloSerena.AppDir/
├── AppRun                                    # exec "$HERE/usr/bin/HelloSerena" "$@"
├── com.acme.helloserena.desktop              # FreeDesktop entry (Name, Exec, Icon, Categories, StartupWMClass)
├── com.acme.helloserena.png                  # 256x256 PNG synthesized via SerenaImage
└── usr/
    ├── bin/
    │   └── HelloSerena                       # stripped ELF with RUNPATH='$ORIGIN/../lib'
    ├── lib/                                  # Swift runtime .so files (empty if --static-swift-stdlib)
    └── share/
        ├── applications/com.acme.helloserena.desktop
        ├── metainfo/com.acme.helloserena.metainfo.xml
        └── icons/hicolor/{16..512,scalable}/apps/com.acme.helloserena.{png,svg}
```

- `--format tarball` produces `<Name>-linux-<arch>.tar.gz` for extraction into a user-selected directory.
- `--format appimage` invokes `appimagetool` (when present on `PATH`) to build `<Name>-<arch>.AppImage`.
- `--format deb` encodes a spec-compliant Debian `.deb` binary package (`debian-binary`, `control.tar.gz`, `data.tar.gz`) in pure Swift with zero `dpkg-deb` requirement.
- `--format rpm` writes the `.spec` file and runs `rpmbuild -bb`. Install `rpmbuild` on `PATH` before packaging.
- `--format flatpak` generates a Flatpak manifest (`<bundle-id>.json`), staged `/app` tree, `.desktop`, and AppStream `.metainfo.xml`.
- With `--verify` enabled, `serena package` runs `ldd` through `DynamicDependencyAudit` to reject build-machine paths and strictly forbid `lib_FoundationICU`, `libFoundationInternationalization`, `libFoundation.so`, `libdispatch`, `libwgpu_native`, `libSDL3`, `libaccesskit`, `libvulkan`, `libwayland-client`, and `libX11`, while allowing `swiftly`-managed Swift runtime libraries.

## Windows

On `x86_64`, `swift build -c release` statically links `wgpu_native.lib`, `SDL3-static.lib`, and `accesskit.lib` into the executable. `serena package --format portable-win` stages the executable and its Swift runtime in `<App>-windows-<arch>/`, where `<arch>` is `x86_64` or `arm64`. On Windows, the packager also creates a `.zip` archive when `tar` is available:

```text
HelloSerena-windows-x86_64/
├── HelloSerena.exe
├── HelloSerena.exe.manifest      # PerMonitorV2 HiDPI + UTF-8 code page + longPathAware
├── HelloSerena.ico               # Pure-Swift multi-resolution .ico synthesized from --icon
├── HelloSerena.rc                # Windows VERSIONINFO + icon PE resource script (.res via llvm-rc/rc.exe)
├── swiftCore.dll                 # plus the other Swift runtime DLLs the app needs
└── *.resources/                  # SwiftPM target resource bundles, if any
```

Additional Windows formats include `--format msix` (stages `AppxManifest.xml`, scaled `Assets/` PNG logos, executable, and DLLs, invoking `makeappx.exe pack` on Windows) and `--format installer-win` (generates Inno Setup `.iss` / NSIS `.nsi` installer scripts and runs `iscc.exe` / `makensis.exe` when available).

### Application manifest (`PerMonitorV2`, UTF-8, `longPathAware`)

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

### Icons, PE resources, GUI subsystem, DLL audit, and RFC 3161 signing

- **Pure-Swift `.ico` and `.rc` / `.res` generation**: `PackageIconSynthesizer` encodes a multi-resolution `<Product>.ico` from `.ico`, `.png`, `.jpg`, `.webp`, or `.svg`, writes `<Product>.rc` (`VERSIONINFO` + icon resource), and compiles `<Product>.res` via `llvm-rc` or `rc.exe` on Windows when available.
- **Suppress the console window (`--gui-subsystem`)**: Passes `-Xlinker /SUBSYSTEM:WINDOWS -Xlinker /ENTRY:mainCRTStartup` so launching `HelloSerena.exe` from Explorer opens only the desktop window without a `cmd.exe` console.
- **Swift runtime DLLs**: The packager uses `SDKROOT` to locate `Runtimes\<version>\usr\bin` under the same Swift installation as `Platforms\<version>`. If that lookup fails, it checks `PATH` for a runtime under `%LOCALAPPDATA%\Programs\Swift` or `%ProgramFiles%\Swift`.
- **COFF import audit**: On Windows, verification requires `llvm-readobj --coff-imports` or `dumpbin /dependents`. The packager follows imports from the executable through the approved Swift runtime DLLs and copies them next to the executable. It rejects unresolved dependencies. The Swift concurrency runtime and dispatch overlay can require `dispatch.dll`, but the executable cannot import it directly. Check for `audit=pure` and `verify=verified` in the package summary. Without a COFF tool, `--no-verify` cannot determine whether the runtime needs `dispatch.dll` and can leave the package incomplete. Use verification for distribution.
- **RFC 3161 timestamped Authenticode signing**: Pass `--sign <cert-subject>` (and optional `--timestamp-url <url>`, defaulting to `http://timestamp.digicert.com`) to sign via `signtool.exe sign /fd SHA256 /tr <url> /td SHA256 /n <cert>` and verify with `signtool.exe verify /pa`.

## SwiftPM offline builds, CI caching, and private mirrors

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

## Third-party static library, font, and icon licensing

Check the components and versions in your resolved build before including these notices.
Include the licenses for the libraries and assets your application redistributes.

| Component | Version | License | Upstream repository | Source in Serena |
| --- | --- | --- | --- | --- |
| `wgpu-native` | `v29.0.1.1` | MIT OR Apache-2.0 | `https://github.com/gfx-rs/wgpu-native` | `swift-cloud/serena-wgpu-deps` (`BundledWGPU`) |
| `SDL3` | `3.4.22` (`release-3.4.22`) | zlib | `https://github.com/libsdl-org/SDL` | `swift-cloud/serena-deps` (`BundledSDL3`) |
| `accesskit-c` | `0.23.2` | Apache-2.0 OR MIT | `https://github.com/AccessKit/accesskit-c` | `swift-cloud/serena-deps` (`BundledAccessKit`) |
| Inter | `v4.1` | SIL OFL 1.1 | `https://github.com/rsms/inter` | `CSerenaFonts` (C23 `#embed`) |
| JetBrains Mono | `v2.304` | SIL OFL 1.1 | `https://github.com/JetBrains/JetBrainsMono` | `CSerenaFonts` (C23 `#embed`) |
| Lucide | `1.89.0` | ISC (Feather-derived icons MIT) | `https://github.com/lucide-icons/lucide` | `SerenaStarterSymbolPack` (`docs/licenses/LUCIDE-LICENSE.txt`) |

### Example attribution notice

Include the following notice (together with the full SIL Open Font License 1.1 text from `Sources/CSerenaFonts/fonts/Inter-LICENSE.txt` and `Sources/CSerenaFonts/fonts/JetBrainsMono-OFL.txt`, as required by OFL Condition 2, and the verbatim Lucide ISC/MIT notice from `docs/licenses/LUCIDE-LICENSE.txt`) in your application's `THIRD_PARTY_LICENSES.txt` or About screen:

```text
Third-Party Software, Font, and Icon Notices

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

6. Lucide Icons (1.89.0)
   Copyright (c) 2026 Lucide Icons and Contributors (https://github.com/lucide-icons/lucide)
   Licensed under the ISC License (portions derived from Feather Icons, Copyright (c) 2013-present
   Cole Bemis, licensed under the MIT License). Verbatim notice: docs/licenses/LUCIDE-LICENSE.txt.
```
