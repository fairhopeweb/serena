# Assets, fonts, symbols, and localization

Load local and SwiftPM-bundled images reliably across `.app`, Linux AppDir, and Windows bundles, choose fonts, extend `SymbolPack`, animate SMIL icons, and localize strings with `SerenaI18n`.

## Local and SwiftPM-bundled images

``Image`` loads PNG, baseline/progressive JPEG, lossy/lossless WebP, animated GIF, and vector SVG assets without requiring `Foundation.Bundle` in public UI signatures:

- **Direct filesystem paths**: Use `Image(filePath: "/path/to/photo.webp")` for user-selected or runtime-generated files.
- **SwiftPM target resources via ``ResourceBundleRef``**: Declare `resources: [.process("Resources")]` or `resources: [.copy("Assets")]` on the target in `Package.swift`, then pass `Bundle.module.resourceURL` into ``ResourceBundleRef`` (or locate a named bundle via ``BundleLocator``):

```swift
#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif
import Serena

struct HeroBanner: View {
  private static let assets = ResourceBundleRef(resourceURL: Bundle.module.resourceURL)

  var body: some View {
    if let assets = Self.assets {
      Image(named: "hero-banner", in: assets)
        .resizable()
        .aspectRatio(contentMode: .fit)
        .frame(height: 180)
    }
  }
}
```

`Image(named:in:)` probes `.png`, `.jpg`, `.jpeg`, `.webp`, `.gif`, and `.svg` automatically and selects `@2x` / `@3x` HiDPI variants when present.

`serena package` copies SwiftPM `.bundle` and `.resources` directories into these locations:

| Format | Bundle location |
| --- | --- |
| macOS `.app` | `<App>.app/Contents/Resources/` |
| Linux tarball or AppImage | `<AppDir>/usr/bin/`, beside the executable |
| Linux `deb` or `rpm` | `usr/lib/<product>/` in the staging tree |
| Linux `flatpak` | `lib/<product>/` in the staging tree |
| Windows `portable-win` | Beside the executable in the portable directory |

For `deb` and `rpm`, pass the installed bundle's parent directory to
`ResourceBundleRef.locate(named:in:)`. Debian packages install bundles in `/usr/lib/<product>/`.
The RPM spec uses `%{_libdir}/<product>/`, which depends on the distribution.

## Bundled and installed fonts

Unspecified families resolve to the bundled Inter and JetBrains Mono faces. To request an
installed font, set a font resolution policy and use the family name:

```swift
Text("Editorial")
  .font(.custom("Georgia", size: 24))
  .environment(\.fontResolutionPolicy, .synchronous)
```

Installed faces vary by system. Use `.bundledOnly` for repeatable tests. See
<doc:TypographyAndSymbols> for the system font policies and variable font support.

## SymbolPack, SerenaStarterSymbolPack, and AnimatedSymbolView

`Image(systemName:)` queries `@Environment(\.symbolCatalog)` (``SymbolCatalog``), which defaults to ``SerenaStarterSymbolPack`` (325 canonical Lucide `1.89.0` stroke/fill icons and 565 SF Symbol and Lucide aliases, distributed under the ISC License in `docs/licenses/LUCIDE-LICENSE.txt`).

- **Custom packs**: Conform to ``SymbolPack`` returning ``SymbolIcon`` SVG fragments and attach `.symbolPack(MyBrandPack())` to override or extend the catalog in any subtree.
- **SMIL animated icons**: Render bounded monochrome SMIL-animated SVG icons with ``AnimatedSymbolView`` (backed by double-buffered tile caching):

```swift
HStack(spacing: 12) {
  Image(systemName: "arrow.triangle.branch", size: 20)
    .foregroundStyle(theme.palette.accent)
  AnimatedSymbolView(symbol: .spinner, size: 20, color: theme.palette.accent)
}
```

## Localize strings with SerenaI18n

Add the `SerenaI18n` product and `import SerenaI18n` to use message catalogs, plural rules, and number, list, and relative-time formatting. Inject a locale and catalog at the root of your view tree:

```swift
let catalog = MessageCatalog(
  defaultLocale: .enUS,
  tables: [
    .en: MessageTable(
      plurals: [
        "items.count": PluralMessage(one: "{count} item", other: "{count} items")
      ]
    ),
    .fr: MessageTable(
      plurals: [
        "items.count": PluralMessage(one: "{count} élément", other: "{count} éléments")
      ]
    ),
  ]
)

let context = I18nContext(locale: .fr, catalog: catalog)

RootView()
  .i18n(context)
```

Inside descendant views, read `@Environment(\.i18n)` to look up messages by key (`MessageKey`). Applying `.i18n(context)` updates `@Environment(\.layoutDirection)` automatically whenever `context.isRightToLeft` is `true` (for example Arabic or Hebrew locales).

## See also

- <doc:TypographyAndSymbols>
- <doc:PrimitivesAndLists>
- <doc:PackagingAndDistribution>
