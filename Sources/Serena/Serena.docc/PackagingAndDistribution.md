# Packaging and distribution

Build, strip, audit, sign, and package standalone Serena applications for macOS, Linux, and Windows using SwiftPM traits, `serena.json`, and `AppPackager`.

## SwiftPM traits and binary artifacts

Serena distributes prebuilt native C and Rust dependencies as SHA-256-verified SE-0482 `.artifactbundle` static libraries across `swift-cloud/serena-deps` (`CSDL3Bin`, `CAccessKitBin`) and `swift-cloud/serena-wgpu-deps` (`CWGPUNativeBin`). Keeping `wgpu-native` in a dedicated companion package allows SwiftPM trait pruning to skip downloading it when `BundledWGPU` is disabled.

| Trait | Default platforms | Purpose |
| --- | --- | --- |
| `SerenaMetal` | macOS, iOS | Native Apple Metal backend using system `Metal.framework` (`0 bytes` of `wgpu-native` downloaded) |
| `BundledWGPU` | Linux, Windows (opt-in on macOS) | Statically linked `wgpu-native v29.0.1.1` (Vulkan on Linux, D3D12/Vulkan on Windows, Metal HAL on macOS) |
| `BundledSDL3` | macOS, Linux, Windows | Statically linked lean video-only `SDL3 3.4.22` windowing, input, IME, and clipboard |
| `BundledAccessKit` | macOS, Linux, Windows | Statically linked `accesskit-c 0.23.2` for VoiceOver, AT-SPI/D-Bus, and Windows UI Automation |
| `traits: []` | Explicit opt-in | Pure-Swift builds (`0 bytes` downloaded) for headless servers, Android, Wasm32, and `--swift-sdk` cross-compilation |

Pass `--traits <list>` and `--disable-default-traits` directly to `swift build`, `serena dev`, or `serena package` (or declare `traits` and `disableDefaultTraits` in `serena.json`):

```bash
swift build --disable-default-traits --target SerenaUI
swift build --target Serena
serena package --disable-default-traits --traits BundledWGPU,BundledSDL3,BundledAccessKit
```

## Declarative serena.json manifest

Place a `serena.json` manifest at your package root (auto-discovered by ``/SerenaTooling/AppPackager`` or selected via `--manifest <path>`). Strict parsing rejects unknown keys, and CLI flags always override manifest values:

```json
{
  "name": "HelloSerena",
  "product": "HelloSerena",
  "displayName": "Hello Serena",
  "bundleId": "com.acme.helloserena",
  "version": "0.1.0",
  "build": "1",
  "icon": "Assets/icon.svg",
  "minimumOSVersion": "27.0",
  "category": "public.app-category.productivity",
  "desktopCategories": ["Utility"],
  "startupWMClass": "HelloSerena",
  "guiSubsystem": true
}
```

Additional supported keys cover macOS `urlSchemes`, `documentTypes`, `privacyDescriptions`, `lsUIElement`, `sparkle` (`feedURL`, `publicEDKey`), `entitlements`, `infoPlistMerge`, `assetCatalog`, `masProfile`, `installerSign`, `timestampURL`, Linux `summary`, `license`, `homepage`, SwiftPM `traits` / `disableDefaultTraits` / `staticSwiftStdlib`, and Windows `windowsPublisher` / `copyright`.

## Packaging with serena, serena-cli, or swift package serena

Invoke ``/SerenaTooling/AppPackager`` in whichever mode fits your environment:

- Downstream package plugin: `swift package --allow-writing-to-package-directory serena [package] [flags]`
- Serena checkout: `swift run serena-cli package [flags]`
- Preinstalled CLI on `PATH`: `serena package [flags]` (or `serena [flags]`, since `package` is the default subcommand)

```bash
# Default platform artifact inside the SwiftPM sandbox
swift package --allow-writing-to-package-directory serena

# macOS .app bundle with custom bundle ID and SVG icon (synthesized to Retina .icns)
swift package --allow-writing-to-package-directory serena \
  --product HelloSerena --format app \
  --bundle-id com.acme.helloserena --icon Assets/icon.svg

# macOS universal, Developer ID signed, notarized .dmg (staples .app before DMG creation)
swift package --disable-sandbox serena \
  --product HelloSerena --format dmg \
  --bundle-id com.acme.helloserena --display-name "Hello Serena" \
  --version 1.0.0 --build 1 --icon Assets/icon.svg --universal \
  --sign "Developer ID Application: Acme Inc (TEAMID)" \
  --notarize-profile acme-notary

# macOS installer package (.pkg)
swift package --disable-sandbox serena \
  --product HelloSerena --format pkg \
  --sign "Developer ID Application: Acme Inc (TEAMID)" \
  --installer-sign "Developer ID Installer: Acme Inc (TEAMID)"

# Linux .deb, .rpm, .appimage, .flatpak, or static-stdlib .tar.gz
swift package --allow-writing-to-package-directory serena --product HelloSerena --format deb
swift package --allow-writing-to-package-directory serena --product HelloSerena --format rpm
swift package --allow-writing-to-package-directory serena --product HelloSerena --format appimage
swift package --allow-writing-to-package-directory serena --product HelloSerena --format flatpak
swift package --disable-sandbox serena --product HelloSerena --format tarball --static-swift-stdlib

# Windows portable HiDPI bundle, MSIX, or Inno/NSIS installer staging
swift package --disable-sandbox serena \
  --product HelloSerena --format portable-win --gui-subsystem --icon Assets/icon.svg
```

Use `--allow-writing-to-package-directory` for sandboxed packaging (`.app`, `.tar.gz`, `.deb`, `.rpm`, `.flatpak`, `portable-win`, symbol stripping, purity audits, pure-Swift icon synthesis, and ad-hoc signing). Use `--disable-sandbox` when invoking macOS Keychain signing, `hdiutil`, `productbuild`, `actool`, `xcrun notarytool`, `--universal`, `--static-swift-stdlib`, or `--gui-subsystem`. Pass `--dry-run` to preview the resolved plan without mutating disk.

### All 12 supported PackageFormat values

| Platform | ``/SerenaTooling/PackageFormat`` values | Highlights |
| --- | --- | --- |
| Cross-platform | `single-binary` | Stripped native executable suited for CLI utilities and Homebrew formulae |
| macOS | `app` (default), `dmg`, `pkg` | Full `Info.plist` schema + `--info-plist` merge, optional `.xcassets` `Assets.car`, pure-Swift Retina `.icns`, dual-arch `lipo` verification on main binary and embedded dylibs, inside-out `codesign`, pre-DMG `.app` stapling, styled `.dmg`, and signed `.pkg` / Mac App Store sandbox signing |
| Linux | `tarball` (default), `appimage`, `deb`, `rpm`, `flatpak` | Pure-Swift `.deb` and `.rpm` encoders, Flatpak manifest + AppStream `.metainfo.xml`, full `hicolor` icon pyramid (`16..512` PNG + `scalable/*.svg`), FreeDesktop `.desktop` with `StartupWMClass`, and `--static-swift-stdlib` or bundled Swift runtime `.so` libraries |
| Windows | `portable-win` (default), `msix`, `installer-win` | Architecture-aware naming (`x86_64` and `arm64`), pure-Swift multi-size `.ico` encoder + `.rc` `VERSIONINFO` / `llvm-rc` / `rc.exe` compilation, `PerMonitorV2` HiDPI + UTF-8 manifest, `--gui-subsystem`, RFC 3161 SHA-256 timestamped `signtool.exe` (`/tr /td SHA256`), MSIX `AppxManifest.xml` + `makeappx.exe`, and Inno Setup / NSIS installer generation |

## Purity audits and third-party attribution

Release packaging strips local symbols by default (`--strip`) and verifies output integrity (`--verify`) through ``/SerenaTooling/DynamicDependencyAudit``:

- **macOS (`otool -L` and `codesign`)**: Confirms every linked library lives under `/System/Library/` or `/usr/lib/` (or bundle-relative `@rpath/` for explicitly embedded frameworks) and runs `codesign --verify --deep --strict` on signed bundles.
- **Linux (`ldd`)**: Accepts standard OS libraries plus `libswift*`, `libBlocksRuntime`, and `libFoundationEssentials` (including `swiftly`-managed toolchains), and strictly rejects `lib_FoundationICU`, `libFoundationInternationalization`, `libFoundation.so`, `libdispatch`, `libSDL3`, `libwgpu_native`, `libaccesskit`, `libwayland-client`, `libX11`, `libvulkan`, and build-machine paths.
- **Windows (`llvm-readobj --coff-imports` / `dumpbin /dependents`)**: Verifies only Windows system DLLs and staged Swift runtime DLLs are imported.
- **Permissive third-party licenses**: Bundled libraries and assets (`wgpu-native` MIT/Apache-2.0, `SDL3` zlib, `accesskit-c` Apache-2.0/MIT, Inter & JetBrains Mono SIL OFL 1.1, and Lucide `1.89.0` ISC with Feather MIT subset in `docs/licenses/LUCIDE-LICENSE.txt`) carry no GPL or LGPL relinking obligations.

## Complete packaging reference

For the full CLI flag reference, `serena.json` schema, `Info.plist` anatomy, Apple notarization setup, Linux `.deb`/`.rpm`/Flatpak details, Windows PE resource & signing setup, and ready-to-include license attribution notices (including Lucide `1.89.0` ISC), see `docs/building-and-packaging.md` in the Serena repository.
