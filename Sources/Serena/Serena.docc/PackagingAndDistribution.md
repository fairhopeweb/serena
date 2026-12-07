# Packaging and distribution

Build, strip, audit, sign, and package standalone Serena applications for macOS, Linux, and Windows using SwiftPM traits and `swift package serena`.

## SwiftPM traits and binary artifacts

Serena distributes prebuilt native C and Rust dependencies as SHA-256-verified SE-0482 `.artifactbundle` static libraries across `swift-cloud/serena-deps` (`CSDL3Bin`, `CAccessKitBin`) and `swift-cloud/serena-wgpu-deps` (`CWGPUNativeBin`). Keeping `wgpu-native` in a dedicated companion package allows SwiftPM trait pruning to skip downloading it when `BundledWGPU` is disabled.

| Trait | Default platforms | Purpose |
| --- | --- | --- |
| `SerenaMetal` | macOS, iOS | Native Apple Metal backend using system `Metal.framework` (`0 bytes` of `wgpu-native` downloaded) |
| `BundledWGPU` | Linux, Windows (opt-in on macOS) | Statically linked `wgpu-native v29.0.1.1` (Vulkan on Linux, D3D12/Vulkan on Windows, Metal HAL on macOS) |
| `BundledSDL3` | macOS, Linux, Windows | Statically linked lean video-only `SDL3 3.4.22` windowing, input, IME, and clipboard |
| `BundledAccessKit` | macOS, Linux, Windows | Statically linked `accesskit-c 0.23.2` for VoiceOver, AT-SPI/D-Bus, and Windows UI Automation |
| `traits: []` | Explicit opt-in | Pure-Swift builds (`0 bytes` downloaded) for headless servers, Android, Wasm32, and `--swift-sdk` cross-compilation |

To disable all desktop binary downloads for a pure-Swift target, or build only the slim `Serena` UI umbrella with zero `swift-syntax`/`swift-nio` dependencies:

```bash
swift build --disable-default-traits --target SerenaUI
swift build --target Serena
```

## Packaging with `swift package serena`

Serena provides a SwiftPM command plugin (`SerenaPlugin`, verb `serena`) and standalone `serena-cli` executable backed by `SerenaTooling.AppPackager`. Running `swift package serena` without a subcommand defaults to `package`:

```bash
# Default platform artifact inside the SwiftPM sandbox
swift package --allow-writing-to-package-directory serena

# macOS .app bundle with custom bundle ID and SVG icon (synthesized to Retina .icns)
swift package --allow-writing-to-package-directory serena \
  --product HelloSerena --format app \
  --bundle-id com.acme.helloserena --icon Assets/icon.svg

# macOS universal, Developer ID signed, notarized .dmg
swift package --disable-sandbox serena \
  --product HelloSerena --format dmg \
  --bundle-id com.acme.helloserena --display-name "Hello Serena" \
  --version 1.0.0 --build 1 --icon Assets/icon.svg --universal \
  --sign "Developer ID Application: Acme Inc (TEAMID)" \
  --notarize-profile acme-notary

# Linux AppImage and static-stdlib tarball
swift package --allow-writing-to-package-directory serena \
  --product HelloSerena --format appimage --icon Assets/icon.svg
swift package --disable-sandbox serena \
  --product HelloSerena --format tarball --static-swift-stdlib

# Windows portable HiDPI bundle without a console window
swift package --disable-sandbox serena \
  --product HelloSerena --format portable-win --gui-subsystem
```

Use `--allow-writing-to-package-directory` for standard sandboxed packaging (`.app`, `.tar.gz`, `portable-win`, symbol stripping, purity audits, pure-Swift icon synthesis, and ad-hoc signing). Use `--disable-sandbox` when invoking macOS Keychain signing (`--sign "Developer ID Application: ..."`), `hdiutil` `.dmg` creation, `xcrun notarytool` notarization, `--universal`, `--static-swift-stdlib`, or `--gui-subsystem`. Pass `--dry-run` to preview the resolved plan without mutating disk.

### Supported formats

| Platform | Formats | Highlights |
| --- | --- | --- |
| macOS | `app` (default), `dmg`, `single-binary` | Generates `Info.plist`, `PkgInfo`, and Retina `AppIcon.icns` in pure Swift from `.icns`, `.png`, `.jpg`, `.webp`, or `.svg`; copies SwiftPM `.bundle` resources; supports `--universal` (`lipo`), inside-out `codesign`, and `--notarize-profile` |
| Linux | `tarball` (default), `appimage`, `single-binary` | Produces relocatable `.tar.gz` archives or `.AppImage` bundles with `AppDir`, `.desktop`, and icon; supports `--static-swift-stdlib` or bundled Swift runtime `.so` libraries |
| Windows | `portable-win` (default), `single-binary` | Produces a portable directory with a `PerMonitorV2` HiDPI manifest, optional `--gui-subsystem` (`/SUBSYSTEM:WINDOWS`), and optional Authenticode signing |

## Purity audits and verification

Release packaging strips local symbols by default (`--strip`) and verifies output integrity (`--verify`):

- **macOS (`otool -L` and `codesign`)**: Confirms every linked library lives under `/System/Library/Frameworks/` or `/usr/lib/` (zero Homebrew or build-machine paths and zero external `libwgpu_native`, `libSDL3`, or `libaccesskit` dylibs) and runs `codesign --verify --deep --strict` on signed bundles.
- **Linux (`ldd`)**: Confirms only standard system libraries (and bundled Swift `.so` libraries when built without `--static-swift-stdlib`) appear as `NEEDED` entries. `wgpu-native` and `SDL3` open Vulkan, Wayland, and X11 via `dlopen` at runtime.

## Complete packaging reference

For the full CLI flag reference, `Info.plist` anatomy, Apple notarization credential setup, Linux desktop integration, Windows MSVC packaging, binary size breakdowns, and CI release workflows, see `docs/building-and-packaging.md` in the Serena repository.
