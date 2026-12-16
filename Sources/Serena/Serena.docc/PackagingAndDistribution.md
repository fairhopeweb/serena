# Packaging and distribution

Build, strip, audit, sign, and package standalone Serena applications for macOS, Linux, and Windows using SwiftPM traits, `serena.json`, and `AppPackager`.

## SwiftPM traits and binary artifacts

Serena's `Package.swift` pins SDL3, AccessKit and `wgpu-native` to SHA-256 checksums
from [Serena's native dependency release](https://github.com/vercel-labs/serena/releases/tag/deps-2026.12.3).
SwiftPM downloads the archives for the build host and verifies them automatically.
A normal macOS build uses Metal and skips the WebGPU archive. Linux and Windows builds
download all three libraries by default.

SwiftPM traits control which libraries the build links. They are separate from the runtime
backend preference in <doc:MetalAndGPUBackends>.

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

SwiftPM fetches binary targets when it loads a manifest, even if no enabled trait
links them. Use an environment variable to control which archives the manifest declares.
Run these examples from the Serena repository root.

```bash
# Default desktop build for the current host
swift build --target Serena

# macOS only, with both Metal and WebGPU
SERENA_BUNDLED_WGPU=1 swift build --target Serena \
  --traits SerenaMetal,BundledWGPU,BundledSDL3,BundledAccessKit

# Headless build without native artifact downloads
SERENA_DISABLE_BUNDLED_DEPS=1 swift build --disable-default-traits --target SerenaUI
```

For a downstream app, configure traits on the Serena `.package` dependency in
`Package.swift`. For example, use `traits: []` and set `SERENA_DISABLE_BUNDLED_DEPS=1` when
building a headless consumer. SwiftPM still needs the Swift source packages. The
`--traits` and `--disable-default-traits` options to `serena dev` and `serena package` apply
to the package being built, as do `traits` and `disableDefaultTraits` in `serena.json`.

When the destination differs from the host, set `SERENA_ALL_PLATFORMS_DEPS=1` to fetch
multi-platform archives. Select the traits for your destination and supply a compatible
Swift SDK and linker. The archives cover only the architectures listed in <doc:GettingStarted>.

The optional static HarfBuzz build uses a separate local staging step. See
<doc:TypographyAndSymbols>.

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

# macOS universal, Developer ID signed, notarized .dmg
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
| macOS | `app` (default), `dmg`, `pkg` | Full `Info.plist` schema + `--info-plist` merge, optional `.xcassets` `Assets.car`, pure-Swift Retina `.icns`, dual-arch `lipo` verification on main binary and embedded dylibs, inside-out `codesign`, app and image stapling, styled `.dmg`, and signed `.pkg` / Mac App Store sandbox signing |
| Linux | `tarball` (default), `appimage`, `deb`, `rpm`, `flatpak` | Swift `.deb` encoder, RPM via `rpmbuild -bb`, Flatpak manifest + AppStream `.metainfo.xml`, full `hicolor` icon pyramid (`16..512` PNG + `scalable/*.svg`), FreeDesktop `.desktop` with `StartupWMClass`, and `--static-swift-stdlib` or bundled Swift runtime `.so` libraries |
| Windows | `portable-win` (default), `msix`, `installer-win` | Architecture-aware naming (`x86_64` and `arm64`), pure-Swift multi-size `.ico` encoder + `.rc` `VERSIONINFO` / `llvm-rc` / `rc.exe` compilation, `PerMonitorV2` HiDPI + UTF-8 manifest, `--gui-subsystem`, RFC 3161 SHA-256 timestamped `signtool.exe` (`/tr /td SHA256`), MSIX `AppxManifest.xml` + `makeappx.exe`, and Inno Setup / NSIS installer generation |

Windows desktop apps and dynamically linked Linux desktop apps require the target host's
bundle formats so the packager can inspect and stage their Swift runtime libraries. This
requirement applies to `--binary` and `--no-verify`. Use `portable-win` on Windows or `tarball`
on Linux for a portable distribution.

### Native frameworks, helpers and update feeds

A macOS app can stage dynamic frameworks, separately signed helpers and arbitrary
resource folders. These entries belong at the top level of `serena.json`.

```json
{
  "assetCatalog": "AppIcon.icon",
  "embeddedFrameworks": ["Vendor/Sparkle.framework"],
  "helperBinaries": [
    {"source":"Tools/runner","destination":"runner/bin/runner","entitlements":"Runner.plist"},
    {"source":"Tools/node","destination":"runner/bin/node",
     "preserveUpstreamSignature":{"expectedTeamID":"HX7739G8FX"}}
  ],
  "stagedResources": [{"source":"Assets/doc-renderer","destination":"doc-renderer"}],
  "sparkle": {
    "feedURL": "https://example.org/releases/appcast.xml",
    "publicEDKey": "YOUR_ED25519_PUBLIC_KEY",
    "enableAutomaticChecks": true,
    "automaticallyUpdate": false
  },
  "infoPlistEntries": {"NSAppTransportSecurity":{"NSAllowsLocalNetworking":true}},
  "dmgLayout": {
    "backgroundImage":"Assets/Install.png",
    "windowBounds":[120,120,600,360], "iconSize":96,
    "applicationPosition":[160,180], "applicationsPosition":[440,180]
  }
}
```

Frameworks go under `Contents/Frameworks`. Helper and resource destinations are relative
to `Contents/Resources`. Use the selected dynamic framework slice from an XCFramework.
A statically linked library needs no entry. The packager links the app's framework
search path, audits load commands per architecture and verifies each preserved helper's
signature and team. The Finder layout is generated directly on the staged volume.

Keep credentials outside every copied tree. For local builds, pass
`--local-dev-identity "Name of installed identity"` and optionally `--keychain /path/to/keychain`.
For distribution, pass `--sign` with your Developer ID identity. Choose either
`--notarize-profile` or all three of `--notarize-key /path/to/AuthKey.p8`,
`--notarize-key-id` and `--notarize-issuer`. A disk image goes to the notary service
once. The packager staples, validates and assesses both the output image and the
standalone app. Check the notary log included in a rejection before resubmitting.
On macOS SDK 27 or later, a prebuilt `--binary` must carry the active SDK version
in every slice. Omit `--binary` to let the packager link a SwiftPM product.

### A Sparkle adapter in the application

Keep the update controller in your application target. Supply a feed token at
runtime if the feed needs one. Both resources and property lists are readable by
anyone with a copy of the application.

```swift
import Serena
import Sparkle

@MainActor
final class AppUpdates {
  static let shared = AppUpdates()
  private var controller: SPUStandardUpdaterController?

  func start(bypass: String?) {
    guard controller == nil else { return }
    let updater = SPUStandardUpdaterController(
      startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil)
    if let bypass, !bypass.isEmpty {
      updater.updater.httpHeaders = ["x-vercel-protection-bypass": bypass]
    }
    controller = updater
    updater.startUpdater()
  }

  func check() { controller?.checkForUpdates(nil) }
}

@AppActor
func startUpdates(bypass: String?) async throws {
  try await MainThreadBridge.runAsync {
    AppUpdates.shared.start(bypass: bypass)
  }
}
```

Call `startUpdates` from a live macOS session when updates are enabled.
For native menu actions, capture `MainThreadBridge.currentSession` when registering the
handler in the live app task. Call `session.run { AppUpdates.shared.check() }` from the
handler. A callback from a closed launch will return `false` even if another app is running.

Every supported live desktop launch (macOS, Linux `x86_64` glibc, and Windows `x64`) services
`@MainActor` automatically from app resolution through shutdown. Application code can use
direct `await` calls into `@MainActor` SDKs as well as `MainThreadBridge.run` and
`MainThreadBridge.runAsync`. Outside an accepting session, `MainThreadBridge.run` returns
`false` and `MainThreadBridge.runAsync` throws `MainThreadBridge.Error.inactive`. Accepted
async work completes before the desktop session returns.

### Linux packaging tools

- To link Swift statically, use `--static-swift-stdlib`. For `--binary`, run
  `swift build -c release --static-swift-stdlib` first. Packaging doesn't relink an existing executable.
- To bundle a dynamic Swift runtime, use the matching Swift toolchain and install `nm` and
  `readelf` from binutils. The packager compares the runtime paths from `swiftc -print-target-info` with
  the libraries loaded by the executable. For desktop `--binary` builds, supply the unstripped
  SwiftPM output. The packager preserves and checks the linked desktop launcher and main loop
  metadata symbols before accepting full Foundation.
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
- **Linux (`ldd` and `readelf`)**: Walks ELF `DT_NEEDED` edges from the executable through the
  matching toolchain's runtime libraries (`swiftc -print-target-info`) and checks that each staged
  library resolves to its exact bundle path. Desktop executables can stage a verified
  `libFoundation.so`, `libFoundationInternationalization.so`, `lib_FoundationICU.so`, and
  `libdispatch.so` closure when provenance edges match: `lib_FoundationICU.so` may be imported
  only by `libFoundation.so` or `libFoundationInternationalization.so`,
  `libFoundationInternationalization.so` requires `libFoundation.so`, and direct
  `libdispatch.so` imports from the executable require `libswiftDispatch.so` or
  `libFoundation.so` whose own ELF imports require `libdispatch.so`. The audit rejects host
  copies, spoofed or path-qualified SONAMEs, direct ICU or unpaired Dispatch imports,
  unverified Foundation or Dispatch imports outside a verified staged closure (including
  non-desktop consumers), build-machine paths, and hard links to SDL3, WebGPU, AccessKit,
  Wayland, X11, or Vulkan.
- **Windows** requires `llvm-readobj` or `dumpbin` to stage portable, MSIX, and installer
  bundles even with `--no-verify`. The packager checks each PE image's architecture and
  stages the executable's recursive imports from the matching installed Swift runtime.
  Full Foundation and ICU imports are rejected. The Swift overlay and concurrency runtime
  may import `dispatch.dll`. Direct executable imports require a matching overlay import.
  The desktop main queue uses Swift 6.4.4 x64 and requires the pinned SHA-256 digest of
  `dispatch.dll`, checked with `certutil.exe`. Verification checks the executable after
  signing and compares each staged DLL with the exact installed file.

Review the notices for the libraries and assets in your build. Bundled fonts use SIL OFL 1.1.
Lucide `1.89.0` uses the ISC license, with an MIT notice for Feather-derived icons in
`docs/licenses/LUCIDE-LICENSE.txt`. For an attribution template, CLI flag tables, bundle layouts,
and signing recipes, see `docs/building-and-packaging.md` in the repository.
