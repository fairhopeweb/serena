# Packaging and distribution

Build, strip, audit, sign, and package standalone Serena applications for macOS, Linux, and Windows using SwiftPM traits, `serena.json`, and `AppPackager`.

## SwiftPM traits and binary artifacts

The root package selects native dependencies through SwiftPM traits. `serena-deps` provides
SDL3 and AccessKit artifacts. `serena-wgpu-deps` provides `wgpu-native`. These build settings
are separate from the runtime backend preference in <doc:MetalAndGPUBackends>.

A default trait doesn't guarantee a binary for every architecture. The Linux AccessKit bundle
contains only `x86_64-unknown-linux-gnu`, not `aarch64-unknown-linux-gnu`. Windows arm64
package naming doesn't imply bundled SDL3 or WebGPU support. See <doc:GettingStarted>.

| Trait | Default platforms | Purpose |
| --- | --- | --- |
| `SerenaMetal` | macOS, iOS | Native Apple Metal backend using system `Metal.framework` |
| `BundledWGPU` | Linux, Windows (opt-in on macOS) | Statically linked `wgpu-native` (Vulkan on Linux, D3D12/Vulkan on Windows, Metal HAL on macOS) |
| `BundledSDL3` | macOS, Linux, Windows | Statically linked lean video-only `SDL3` windowing, input, IME, and clipboard |
| `BundledAccessKit` | macOS, Linux, Windows | Statically linked `accesskit-c` for VoiceOver, AT-SPI/D-Bus, and Windows UI Automation |
| `traits: []` | Explicit opt-in | Disable Serena's default traits on a package dependency for a headless build |

Run the following from the Serena repository root. For a downstream app, configure Serena's
traits on the `.package` dependency in `Package.swift`. The `--traits` and
`--disable-default-traits` options to `serena dev` and `serena package` apply to the package
being built, as do `traits` and `disableDefaultTraits` in `serena.json`.

```bash
swift build --disable-default-traits --target SerenaUI
swift build --target Serena
swift build --target Serena --traits BundledWGPU,BundledSDL3,BundledAccessKit
```

## Declarative serena.json manifest

Place a `serena.json` manifest at your package root (auto-discovered by `serena package` or selected via `--manifest <path>`). Strict parsing rejects unknown keys, and CLI flags always override manifest values:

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

Run the package command on the target OS. Preview the plan with `--dry-run`. Substitute your
own product name, icon path, and signing identities. For notarization, configure a keychain
profile with `xcrun notarytool store-credentials` first. Only disable the SwiftPM plugin sandbox
for packages and plugins you trust.

Choose one invocation:

- Downstream package plugin: `swift package --allow-writing-to-package-directory serena [package] [flags]`
- Serena checkout: `swift run serena-cli package --package-path /path/to/app [flags]`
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

| Platform | `PackageFormat` values | Highlights |
| --- | --- | --- |
| Cross-platform | `single-binary` | Stripped native executable suited for CLI utilities and Homebrew formulae |
| macOS | `app` (default), `dmg`, `pkg` | Full `Info.plist` schema + `--info-plist` merge, optional `.xcassets` `Assets.car`, pure-Swift Retina `.icns`, dual-arch `lipo` verification on main binary and embedded dylibs, inside-out `codesign`, pre-DMG `.app` stapling, styled `.dmg`, and signed `.pkg` / Mac App Store sandbox signing |
| Linux | `tarball` (default), `appimage`, `deb`, `rpm`, `flatpak` | Swift `.deb` encoder, RPM via `rpmbuild -bb`, Flatpak manifest + AppStream `.metainfo.xml`, full `hicolor` icon pyramid (`16..512` PNG + `scalable/*.svg`), FreeDesktop `.desktop` with `StartupWMClass`, and `--static-swift-stdlib` or bundled Swift runtime `.so` libraries |
| Windows | `portable-win` (default), `msix`, `installer-win` | Architecture-aware naming (`x86_64` and `arm64`), pure-Swift multi-size `.ico` encoder + `.rc` `VERSIONINFO` / `llvm-rc` / `rc.exe` compilation, `PerMonitorV2` HiDPI + UTF-8 manifest, `--gui-subsystem`, RFC 3161 SHA-256 timestamped `signtool.exe` (`/tr /td SHA256`), MSIX `AppxManifest.xml` + `makeappx.exe`, and Inno Setup / NSIS installer generation |

### Linux packaging tools

- To link Swift statically, use `--static-swift-stdlib`. For `--binary`, run
  `swift build -c release --static-swift-stdlib` first. Packaging doesn't relink an existing executable.
- To bundle a dynamic Swift runtime, use the matching Swift toolchain and install `readelf`
  (binutils). The packager compares the runtime paths from `swiftc -print-target-info` with
  the libraries loaded by the executable.
- For `deb`, `rpm`, and `flatpak` packages with a dynamic Swift runtime, install `patchelf`
  or link the executable with an equivalent `RUNPATH`. Verification fails if the installed
  executable can't find the staged libraries without `LD_LIBRARY_PATH`.
- For an extracted `tarball`, launch the app through `AppRun`. It sets `LD_LIBRARY_PATH` to
  include the bundled libraries, so this launch path works without `patchelf`.
- `deb` builds the Debian archive in Swift without `dpkg-deb`.
- `rpm` stages an RPM build tree and writes a `.spec` file, then runs `rpmbuild -bb`. If the
  tool is missing, install `rpmbuild` on `PATH` and rerun packaging.
- `appimage` uses `appimagetool`. `flatpak` stages files and a manifest for a Flatpak build.

## Purity audits and third-party attribution

Release packaging strips local symbols by default (`--strip`) and verifies output integrity (`--verify`) through `DynamicDependencyAudit`:

- **macOS (`otool -L` and `codesign`)**: Confirms every linked library lives under `/System/Library/` or `/usr/lib/` (or bundle-relative `@rpath/` for explicitly embedded frameworks) and runs `codesign --verify --deep --strict` on signed bundles.
- **Linux (`ldd` and `readelf`)**: Checks dynamic Swift libraries against their staged copies.
  The packager accepts `libdispatch.so` only within the verified Swift runtime bundle. The
  Swift concurrency runtime and `libswiftDispatch.so` can depend on it. If the executable
  imports `libdispatch.so` directly, it must also import `libswiftDispatch.so`. The audit
  rejects unbundled Dispatch, full Foundation, Foundation ICU, and hard links to SDL3,
  WebGPU, AccessKit, Wayland, X11, or Vulkan.
- **Windows (`llvm-readobj --coff-imports` / `dumpbin /dependents`)**: Verifies only Windows system DLLs and staged Swift runtime DLLs are imported.

Review the notices for the libraries and assets in your build. Bundled fonts use SIL OFL 1.1.
Lucide `1.89.0` uses the ISC license, with an MIT notice for Feather-derived icons in
`docs/licenses/LUCIDE-LICENSE.txt`. For an attribution template, CLI flag tables, bundle layouts,
and signing recipes, see `docs/building-and-packaging.md` in the repository.
