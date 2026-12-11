# Assets, fonts, symbols, and localization

Load local and SwiftPM-bundled images reliably across `.app`, Linux AppDir, and Windows bundles, register custom and variable fonts, extend `SymbolPack`, animate SMIL icons, and localize strings with `SerenaI18n`.

## Local and SwiftPM-bundled images

``Image`` loads PNG, baseline/progressive JPEG, lossy/lossless WebP, animated GIF, and vector SVG assets without requiring `Foundation.Bundle` in public UI signatures:

- **Direct filesystem paths**: Use `Image(filePath: "/path/to/photo.webp")` for user-selected or runtime-generated files.
- **SwiftPM target resources via ``ResourceBundleRef``**: Declare `.resources([.process("Resources")])` or `.copy("Assets")` in `Package.swift`, then pass `Bundle.module.resourceURL` into ``ResourceBundleRef`` (or locate a named bundle via ``BundleLocator``):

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

When packaging with `serena package` (`AppPackager`), SwiftPM `.bundle` and `.resources` directories are automatically copied into:

- **macOS**: `<App>.app/Contents/Resources/*.bundle`
- **Linux**: `<AppDir>/usr/share/*.resources` and alongside `usr/bin/`
- **Windows**: `<App>-windows-<arch>/*.resources`

``ResourceBundleRef`` and ``BundleLocator`` resolve all three layouts transparently.

## Bundled, custom, and variable fonts

Unspecified font families resolve to embedded SIL OFL **Inter v4.1** and **JetBrains Mono v2.304** (``BundledFonts``). To load custom `.ttf`, `.otf`, `.ttc`, or `.otc` files or instantiate continuous variable-font axes (`wght`, `wdth`, `opsz`, `ital`, `slnt`), parse faces with ``SFNTParser``, ``FontVariationAxisTag``, and ``FontVariationCoord``:

```swift
let face = try SFNTParser.parse(fontBytes)
let condensedBold = try face.instantiated(coords: [
  FontVariationCoord(tag: .weight, value: 700),
  FontVariationCoord(tag: .width, value: 85),
])
```

For installed OS typefaces and international script/emoji fallback, ``SystemFontCatalog`` discovers system fonts lazily according to `@Environment(\.fontResolutionPolicy)` (``FontResolutionPolicy``: `.bundledOnly`, `.synchronous`, or `.asyncNonBlocking`). See <doc:TypographyAndSymbols> for the full font and OpenType pipeline.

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

## Zero-allocation localization with SerenaI18n

`SerenaI18n` (opt-in library) provides pure-Swift CLDR localization, plural rules, number/date/relative-time formatting, and automatic RTL `layoutDirection` synchronization through `LocaleID`, `MessageCatalog`, and `I18nContext` (`@Environment(\.i18n)`):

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
        "items.count": PluralMessage(one: "{count} element", other: "{count} elements")
      ]
    ),
  ]
)

let context = I18nContext(locale: .fr, catalog: catalog)

RootView()
  .i18n(context)
```

Inside descendant views, read `@Environment(\.i18n)` to look up compile-time `StaticString` keys (`MessageKey`) with zero runtime ICU dependencies. Applying `.i18n(context)` updates `@Environment(\.layoutDirection)` automatically whenever `context.isRightToLeft` is `true` (for example Arabic or Hebrew locales).

## See also

- <doc:TypographyAndSymbols>
- <doc:PrimitivesAndLists>
- <doc:PackagingAndDistribution>
