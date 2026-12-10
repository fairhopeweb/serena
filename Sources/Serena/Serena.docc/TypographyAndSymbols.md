# Typography, system fonts, and vector symbols

Render cross-platform OpenType typography, variable font axes, multilingual script fallback, full-color emoji, and optical-weight vector symbols in pure Swift 6.4+ with zero legacy Apple UI frameworks and zero ``GPUInstance`` ABI changes.

## Pure-Swift OpenType and SFNT engine

`SerenaText` decodes and shapes typography directly in pure Swift across macOS, Linux, and Windows:

- **Container formats**: Single-face TrueType (`.ttf`), PostScript OpenType CFF and CFF2 (`.otf`, including CID-keyed CJK fonts via `FDArray` and `FDSelect`), and font collections (`.ttc` and `.otc` via ``SFNTParser``).
- **Pure-Swift OpenType shaping**: Native `GDEF`, `GSUB` (Single, Multiple, Alternate, Ligature, Contextual, and Chaining Contextual lookups), `GPOS` (kerning, mark-to-base, mark-to-ligature, mark-to-mark), BiDi reordering, and Arabic positional joining (`isol`, `init`, `medi`, `fina`), paired with optional variable-font HarfBuzz shaping.
- **Variable fonts (`fvar`, `avar`, `gvar`, `HVAR`)**: Continuous weight (`wght`), width (`wdth`), optical size (`opsz`), italic (`ital`), and slant (`slnt`) instantiation through ``FontVariationAxisTag`` and ``FontVariationCoord``. Variation instances share immutable font bytes while isolating glyph, outline, and shape caches via deterministic face IDs.
- **Color emoji and layered color glyphs**: Native decoding of Apple `sbix` PNG strikes, Google `CBDT`/`CBLC` bitmap strikes, and OpenType `COLR` v0/v1 + `CPAL` vector paint graphs. Decoded color glyphs stage into ``ImageAtlas`` (`PrimitiveKind.image`) inline alongside monochrome Windfoil glyph runs with `maxChannelDelta <= 1` parity across `SerenaMetal`, `wgpu-native`, and `SerenaRef`.
- **Bundled deterministic defaults**: Unspecified font families resolve deterministically to bundled SIL OFL **Inter v4.1** and **JetBrains Mono v2.304** (embedded zero-copy via C23 `#embed` in ``BundledFonts``), keeping cross-platform layouts and golden snapshots reproducible.

## Lazy system font discovery and FontResolutionPolicy

``SystemFontCatalog`` indexes installed OS font directories (`.ttf`, `.otf`, `.ttc`, `.otc`) lazily using header-only SFNT metadata inspection, backed by `libfontconfig.so.1` on Linux/BSD and fast-path OS candidate tables on macOS and Windows. Unicode script classification resolves CJK, Arabic, Hebrew, Devanagari, Thai, Cyrillic, Greek, symbols, and emoji automatically when bundled fonts lack a scalar.

Control system font resolution with ``FontResolutionPolicy``:

| Policy | Behavior | Recommended use |
| --- | --- | --- |
| `.bundledOnly` | Never scans OS font directories; renders exclusively with bundled and explicitly registered faces | Deterministic unit tests and hermetic CI golden snapshots |
| `.synchronous` | Resolves requested families and script/emoji fallbacks synchronously on first miss | Headless CLI captures (`--snap`) and one-shot offscreen renders |
| `.asyncNonBlocking` | Checks ``SystemFontCatalog``'s in-memory LRU cache in `O(1)` (`0 ms` UI hitch), dispatches deduplicated `@concurrent` background loads on cold miss, and commits one refresh when loaded | Live desktop windows (`DesktopWindowLoop` default; opt-in on ``/SerenaTooling/LiveWindowSession``) |

`DesktopWindowLoop` defaults to `.asyncNonBlocking`, while `SerenaAppHost` and ``/SerenaTooling/LiveWindowSession`` default to `.bundledOnly` for deterministic rendering unless configured via `fontResolutionPolicy:` or declaratively on any ``Window``, `WindowGroup`, or `NamedScene`:

```swift
import Serena

@main
struct EditorialApp: App {
  var body: some Scene {
    Window("Editorial", width: 1280, height: 800) {
      TypographyView()
    }
    .environment(\.fontResolutionPolicy, .asyncNonBlocking)
  }
}
```

## SwiftUI-aligned Font API

Compose typefaces declaratively with `Font.Design` (`.default`, `.serif`, `.rounded`, `.monospaced`), `Font.Width` (`.compressed`, `.condensed`, `.standard`, `.expanded`), `Font.system(...)`, and `Font.custom(...)`:

```swift
VStack(alignment: .leading, spacing: 8) {
  Text("Editorial Headline")
    .font(.system(.title, design: .serif, weight: .bold))

  Text("Compressed Display")
    .font(.custom("SF Pro", size: 22).weight(.semiBold).width(.condensed))

  Text("Hello 🌍 🚀 日本語 العربية")
    .font(.system(size: 18, weight: .medium))
}
.fontDesign(.rounded)
.fontWidth(.standard)
```

Once resolved and cached, steady-state frames hit `TextSystem`'s `O(1)` font, shape, glyph, and image caches with zero per-frame heap allocations at 120 Hz.

## Optical-weight vector symbols and starter pack

`Image(systemName:)` resolves lazily during ``AppActor`` lowering against `@Environment(\.symbolCatalog)` (``SymbolCatalog``), adapting automatically to active typography and display density:

- **Font and scale adaptation**: When no explicit `size:` is provided, logical size tracks active `.font` size multiplied by `.imageScale(_:)` (`.small` `0.82x`, `.medium` `1.0x`, `.large` `1.28x`).
- **Optical stroke weighting**: `SymbolMetrics.opticalStrokeWidth(base:weight:logicalSize:)` scales SVG stroke width monotonically across `.thin` through `.black` (`100...900`) and compensates gently for small (`<= 12 pt`) vs. display (`>= 48 pt`) sizes.
- **Rendering modes**: Choose `.monochrome`, `.hierarchical`, `.palette` (paired with 2- or 3-style `.foregroundStyle(primary, secondary, tertiary)`), or `.multicolor` via `.symbolRenderingMode(_:)`.
- **Composable variants**: Apply `.symbolVariant(_:)` (`.none`, `.fill`, `.circle`, `.square`, `.rectangle`, `.slash`) or dot-suffix names (`"checkmark.circle.fill"`, `"star.circle"`). Explicit hand-tuned `.fill` and emblem variants take precedence; missing enclosure or slash variants are synthesized deterministically at matched stroke weight.
- **HiDPI caching, animated symbols, and raw SVG**: `SymbolRasterCache` caches 4x4 supersampled device-pixel rasters (`1x`/`2x`/`3x`) in a bounded LRU (`512` entries, `16 MiB`). Render SMIL-animated SVG symbols via ``AnimatedSymbolView`` or raw vector artwork via `Image(svg:name:viewBox:size:)`.

```swift
HStack(spacing: 12) {
  Image(systemName: "magnifyingglass")
    .font(.title2)
    .fontWeight(.bold)
    .imageScale(.large)

  Image(systemName: "checkmark.circle.fill", size: 28)
    .symbolRenderingMode(.palette)
    .foregroundStyle(.white, .green)

  Image(systemName: "star", size: 24)
    .symbolVariant(.circle.fill)
    .foregroundStyle(.yellow)
}
```

### Curated ISC Lucide 1.89.0 starter pack

`SymbolCatalog.default` ships with ``SerenaStarterSymbolPack`` (`packID: "serena.starter.lucide.1.89.0"`):

- **325 canonical symbols** (290 curated Lucide `1.89.0` 24x24 stroke icons across navigation, editing, files/code/git, alerts/security, media, typography/layout, communication, time/weather, charts/commerce, hardware, and window chrome, plus 35 explicit `.fill` and dual-layer palette-emblem variants) stored in **44.82 KB** of compact SVG fragments.
- **565 SF Symbol and Lucide name aliases** (`"magnifyingglass"`, `"gearshape"`, `"arrow.triangle.branch"`, `"doc.text"`, `"slider.horizontal.3"`, `"waveform.path.ecg"`, `"bell.badge"`, `"person.2"`, `"sun.max"`, and Lucide kebab-case names).
- **Licensing and reproducibility**: Distributed under the ISC License (verbatim notice in `docs/licenses/LUCIDE-LICENSE.txt`, including the MIT attribution for Feather-derived icons) and embedded directly as verified Swift data tables (`Sources/SerenaUI/StarterSymbolPack*.swift`).

### Extending or overriding with custom symbol packs

Implement ``SymbolPack`` and prepend it to any subtree with `.symbolPack(_:)` (or replace the stack via `.symbolCatalog(_:)`):

```swift
struct BrandSymbolPack: SymbolPack {
  let packID = "com.example.brand"

  private let icons: [String: SymbolIcon] = [
    "brand.prism": SymbolIcon(
      name: "brand.prism",
      svgBody: #"<polygon points="12,2 22,9 12,22 2,9" fill="currentColor" stroke="none"/>"#,
      isFilled: true,
      accessibilityLabel: "Brand Prism"
    ),
  ]

  func symbol(named name: String) -> SymbolIcon? { icons[name] }
  var allSymbolNames: [String] { icons.keys.sorted() }
}

HStack {
  Image(systemName: "brand.prism", size: 24)
  Image(systemName: "sparkles", size: 24)
}
.symbolPack(BrandSymbolPack())
```

See <doc:AssetsFontsAndSymbols> for bundled images, ``ResourceBundleRef``, and `SerenaI18n`.
