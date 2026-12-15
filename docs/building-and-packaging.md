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

Serena's macOS bundles contain both `arm64` and `x86_64` static archives for `SDL3` and
`accesskit-c`. `SerenaMetal` links the system `Metal.framework` on both architectures.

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

Package dynamic desktop apps on Linux using one of these formats. The required Swift runtime
libraries ship alongside the executable, including when using `--binary` or `--no-verify`.

For dynamic builds, install `nm`, `readelf`, and `ldd`. `serena package` follows ELF `DT_NEEDED`
entries and copies the required Swift libraries from the runtime directories reported by
`swiftc -print-target-info`. For desktop executables, the staged runtime closure can include
`libswift*.so`, `libBlocksRuntime.so`, `libFoundationEssentials.so`, `libFoundation.so`,
`libFoundationInternationalization.so`, `lib_FoundationICU.so`, and `libdispatch.so`.

The packager checks the ELF symbol table for both `SerenaDesktop.DesktopAppLauncher` and
`SerenaMainLoop.MainLoopOwner` before allowing a direct Foundation import. For `--binary`,
supply the SwiftPM output before manually stripping symbols. Serena's default `--strip` keeps
the metadata descriptors and accessors required for this check. A missing definition fails
staging even with `--no-verify`.

The packager checks these ELF `DT_NEEDED` edges across the staged closure.

- `libFoundation.so` may be imported directly by a desktop executable.
- `libFoundationInternationalization.so` may be imported by `libFoundation.so`, or directly by
  the executable alongside `libFoundation.so`.
- `lib_FoundationICU.so` may be imported only by `libFoundation.so` or
  `libFoundationInternationalization.so`, never directly by the executable.
- `libdispatch.so` may be imported by `libswift_Concurrency.so`, `libswiftDispatch.so`, or
  `libFoundation.so`. The executable can import `libdispatch.so` directly only when paired with
  `libswiftDispatch.so` or `libFoundation.so` whose own ELF `DT_NEEDED` imports require
  `libdispatch.so`.

For static linking, pass `--static-swift-stdlib`. If you also pass `--binary`, build the
executable with `swift build -c release --static-swift-stdlib` first. Packaging can't change
how a prebuilt executable was linked.

For dynamic `.deb`, `.rpm`, and Flatpak builds, install `patchelf` on `PATH` or supply a
binary with the equivalent ELF `RUNPATH` already set. These formats launch the executable
without `AppRun`. Verification clears `LD_LIBRARY_PATH`, so the executable must find the
staged libraries on its own.

| Format | `RUNPATH` set by `patchelf` |
| --- | --- |
| `.deb`, Flatpak | `$ORIGIN/../lib/<Product>` |
| `.rpm` | `$ORIGIN/../lib/<Product>:$ORIGIN/../lib64/<Product>` |
| Tarball, AppImage | `$ORIGIN/../lib` |

The RPM path includes both directories because `%{_libdir}` can point to `lib` or `lib64`.
Tarballs and AppImages can run without `patchelf` because `AppRun` adds the bundle's
`usr/lib` to `LD_LIBRARY_PATH`. After extracting a tarball, launch `AppRun` instead of
`usr/bin/<Product>`.

`serena package` supports five Linux distribution formats with a full FreeDesktop `hicolor` icon pyramid (`16x16` through `512x512` PNGs plus optional `scalable/apps/*.svg`), `.desktop` entries with `StartupWMClass`, and AppStream `.metainfo.xml` metadata:

```text
HelloSerena.AppDir/
├── AppRun                                    # exec "$HERE/usr/bin/HelloSerena" "$@"
├── com.acme.helloserena.desktop              # FreeDesktop entry (Name, Exec, Icon, Categories, StartupWMClass)
├── com.acme.helloserena.png                  # 256x256 PNG synthesized via SerenaImage
└── usr/
    ├── bin/
    │   └── HelloSerena                       # ELF executable launched by AppRun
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

With `--verify` enabled, the packager uses `ldd` to check that every library in the verified
runtime closure resolves to its exact path in the bundle. It rejects host runtime copies,
spoofed or path-qualified SONAMEs, unverified `libFoundation.so`,
`libFoundationInternationalization.so`, `lib_FoundationICU.so`, or `libdispatch.so` dependencies
outside a verified staged closure (including non-desktop consumers), build-machine paths, and
direct or transitive dependencies on `libwgpu_native`, `libSDL3`, `libaccesskit`, `libvulkan`,
`libwayland-client`, and `libX11`.

## Windows

Package Windows desktop executables on Windows using `portable-win`, `msix`, or `installer-win`.
The runtime DLLs must ship with the app. This also applies to `--binary` and `--no-verify`.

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
- **Swift runtime DLLs** come from `Runtimes\<version>\usr\bin` in the Swift installation named
  by `SDKROOT`. A missing SDK-matched runtime fails staging. If `SDKROOT` is unset, the packager
  searches `PATH` for an installed runtime under `%LOCALAPPDATA%\Programs\Swift` or
  `%ProgramFiles%\Swift`. Desktop apps using the main queue integration require the pinned
  Swift 6.4.3 x64 runtime. The packager checks the staged `dispatch.dll` SHA-256 via
  `certutil.exe`.
- **COFF import checks** run during staging for every Windows bundle format. Install
  `llvm-readobj` or `dumpbin`. The packager checks each PE image's architecture and follows
  the executable's imports recursively. It accepts `dispatch.dll` from `swiftDispatch.dll`
  and `swift_Concurrency.dll`. A direct executable import also requires the Swift overlay
  to import `dispatch.dll`. Full Foundation, ICU, path-qualified imports, unresolved DLLs,
  and dynamic links to SDL3, WebGPU, or AccessKit fail staging. With `--verify`, the final
  audit checks the signed executable's imports and compares every staged DLL byte for byte
  with the installed runtime. `--no-verify` skips this final audit and preserves the same
  runtime staging rules.
- **RFC 3161 timestamped Authenticode signing**: Pass `--sign <cert-subject>` (and optional `--timestamp-url <url>`, defaulting to `http://timestamp.digicert.com`) to sign via `signtool.exe sign /fd SHA256 /tr <url> /td SHA256 /n <cert>` and verify with `signtool.exe verify /pa`.

## SwiftPM offline builds, CI caching, and private mirrors

SwiftPM downloads native archives separately from Swift package source checkouts.
[Serena's native dependency release](https://github.com/vercel-labs/serena/releases/tag/deps-2026.12.3)
includes host-specific and multi-platform archives. The root [manifest](../Package.swift)
pins their SHA-256 checksums. For default builds, allow SDL3 and AccessKit downloads on
macOS, Linux and Windows. Linux and Windows also use `wgpu-native`. For macOS parity tests
and cross-compilation, see the [trait and download settings](../Sources/Serena/Serena.docc/PackagingAndDistribution.md#swiftpm-traits-and-binary-artifacts).

To skip native downloads for a headless build, run this from a Serena checkout.

```bash
SERENA_DISABLE_BUNDLED_DEPS=1 swift build --disable-default-traits --target SerenaUI
```

Swift source dependencies still need to resolve. Persist SwiftPM's cache between jobs
and use the same toolchain and target configuration when warming an offline build.

```bash
swift build --cache-path "$HOME/.cache/swiftpm"
```

Keep `Package.resolved` with the build inputs. Test the prepared cache offline before
relying on it. A lock file pins source versions without storing their contents.

To route the Serena source checkout through an internal mirror, configure SwiftPM in the
consuming package.

```bash
swift package config set-mirror \
  --original https://github.com/vercel-labs/serena.git \
  --mirror https://mirror.example.com/vercel-labs/serena.git
```

The mirror configuration applies to Git checkouts only. If access to GitHub Releases is
blocked, copy the exact `.artifactbundle.zip` files onto your internal artifact server
and point the mirrored Serena manifest there. Preserve the SHA-256 checksums.

## Third-party static library, font, and icon licensing

Use [Serena's third-party notices](../THIRD_PARTY_NOTICES.md) as a starting point for your
app's attribution. The `license` field in `serena.json` sets Linux package metadata. It
doesn't add license files to your app.

1. Check your resolved package versions, enabled traits, and bundled runtime libraries.
   Include statically linked components even if they don't appear in a dynamic dependency audit.
2. Collect the applicable license texts and notices, including both font licenses if you ship
   the bundled fonts. For Lucide `1.89.0`, keep the ISC and Feather MIT notices together in
   [`docs/licenses/LUCIDE-LICENSE.txt`](licenses/LUCIDE-LICENSE.txt).
3. Add the notices to your distribution, for example in a `THIRD_PARTY_LICENSES.txt` file
   or an About screen. Check that readers can open the full texts in the finished package
   without access to the source checkout.

### Example attribution notice

For an app that includes the starter icons, you can introduce the full Lucide license
text with this attribution:

```text
Lucide 1.89.0 (ISC)
Copyright (c) 2026 Lucide Icons and Contributors

Portions derived from Feather (MIT)
Copyright (c) 2013-present Cole Bemis
```
