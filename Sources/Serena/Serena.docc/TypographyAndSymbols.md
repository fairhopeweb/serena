# Typography, system fonts, and vector symbols

Render cross-platform OpenType typography, variable font axes, multilingual script fallback, full-color emoji, and optical-weight vector symbols in Serena views.

## Pure-Swift OpenType and SFNT engine

`SerenaText` decodes and shapes typography directly in pure Swift across macOS, Linux, and Windows:

- **Container formats**: Single-face TrueType (`.ttf`), PostScript OpenType CFF and CFF2 (`.otf`, including CID-keyed CJK fonts via `FDArray` and `FDSelect`), and font collections (`.ttc` and `.otc` via `SFNTParser`).
- **OpenType shaping**: The default Swift shaper uses `GDEF`, `GSUB`, and `GPOS` for glyph substitutions, Arabic joining, kerning, and mark positioning.
- **Variable fonts (`fvar`, `avar`, `gvar`, `HVAR`)**: Continuous weight (`wght`), width (`wdth`), optical size (`opsz`), italic (`ital`), and slant (`slnt`) instantiation through `FontVariationAxisTag` and `FontVariationCoord`. Variation instances share immutable font bytes while isolating glyph, outline, and shape caches via deterministic face IDs.
- **Color emoji and layered color glyphs**: Native decoding of Apple `sbix` PNG strikes, Google `CBDT`/`CBLC` bitmap strikes, and OpenType `COLR` v0/v1 + `CPAL` vector paint graphs. Decoded color glyphs stage into `ImageAtlas` (`PrimitiveKind.image`) inline alongside monochrome Windfoil glyph runs.
- **Bundled deterministic defaults**: Unspecified font families resolve deterministically to bundled SIL OFL **Inter v4.1** and **JetBrains Mono v2.304** (embedded zero-copy via C23 `#embed` in `BundledFonts`), keeping cross-platform layouts and golden snapshots reproducible.

## Register fonts and measure labels

Register the fonts your app distributes with `try FontRegistry.register(url: fontURL)`.
For bytes already in memory, use `try FontRegistry.register(data: bytes, name: "Workspace")`.
Registration parses the font on the calling thread. Existing windows observe the registry
generation and can use the face on their next layout pass.

```swift
let title = Font.custom("Workspace", size: 14)
    .variation(.weight, 450)
    .features(["liga": 0, "calt": 0])
    .monospacedDigit()

let label = Text("Day 14").font(title)
```

The size follows the environment's `textScale` in the range 0.5 through 3. Use
`Font.custom(_:fixedSize:)` for a fixed diagram scale. Use four-character OpenType
feature tags. A zero value disables a feature and `nil` restores the font default.

A reusable `TextMeasurer` owns its own shape and wrap caches. Measure text from a task
without opening a window. Span ranges use UTF-8 byte offsets into the original string.

```swift
let measurer = TextMeasurer()
let tag = "project-1234567890.branch"
let span = TextSpan(
    range: 0..<tag.utf8.count, fontSize: 14, fontFamily: "Workspace",
    layoutInsets: .init(leading: 4, trailing: 4), keepTogether: true,
    maxInlineWidth: 94, truncationMode: .middle
)
let metrics = measurer.measure(tag, spans: [span])
```

Use `metrics.wasTruncated` to offer the full label in a tooltip.

## Interactive text runs

An attachment reserves space at U+FFFC. The layout insets add horizontal advances on both
sides of the run. Its background can extend vertically without changing the line metrics.

```swift
let chip = StyledTextRun(
    "\u{FFFC}Workspace", link: "hub://workspace", keepTogether: true,
    maxInlineWidth: 260, truncationMode: .tail,
    attachment: .init(id: 4, width: 16, ascent: 14),
    background: .init(fill: .white, hoverFill: .black, cornerRadius: 5),
    selectionGranularity: .atomic, copyReplacement: "Workspace",
    attachmentImage: Image(systemName: "link"), linkID: "workspace"
)
let paragraph = Text(styledRuns: [chip], allowedSchemes: ["hub"])
```

Opt in to each custom URL scheme explicitly. Validate destinations in the app's link
handler, including file access within permitted directories. The sanitizer always rejects
`javascript:`, `vbscript:` and `data:`. Use the run's `onHover` callback to place a tooltip
relative to the visible fragment and `contextMenu` to provide actions for that link.

## Bidirectional text and complex scripts

Serena uses Unicode 17.0 data and the Unicode Bidirectional Algorithm (BiDi, UAX #9 revision 51)
to resolve paragraph direction, including isolates, numbers, and paired brackets. It wraps
text in logical order, then reorders each line for display. At a direction change or a soft
line break, one UTF-8 offset can have two visual caret positions. Selections and copied text
stay in logical order.

The resolver passes the Unicode 17.0 `BidiTest` and `BidiCharacterTest` cases for embedding
levels and visual order through rule L2. Those tests don't establish glyph coverage, mark
placement, or native input method behavior. Test wrapping, joining, and editing with your
app's fonts and input methods on each target platform.

### Choose a shaper

Swift is the default shaper on every platform. To request HarfBuzz for individual text runs,
set `SERENA_SHAPER=harfbuzz` when launching the app. Both shapers use Serena's paragraph
resolution and line ordering.

- **Default build:** On macOS and Linux, Serena looks for a HarfBuzz shared library. Windows
  has no default search paths. If the library is unavailable, Serena uses Swift.
- **Local static build:** Stage the pinned HarfBuzz 15.2.0 artifact at
  `.serena-native/CHarfBuzzBin.artifactbundle` in the Serena checkout and build with
  `SERENA_BUNDLED_HARFBUZZ=1`. This build setting is independent of SwiftPM traits. It
  requires a matching artifact variant and doesn't change the runtime default. With
  `SERENA_SHAPER=harfbuzz`, the app uses the linked library without probing the host.
  The linked adapter tests cover Apple silicon macOS, including Arabic, Hebrew, and
  Devanagari samples with specific Noto fonts.

If HarfBuzz can't shape a run, Serena falls back to Swift for that run. Neither shaper can
supply a glyph missing from all available fonts.

## Lazy system font discovery and FontResolutionPolicy

`SystemFontCatalog` indexes installed OS font directories (`.ttf`, `.otf`, `.ttc`, `.otc`) lazily using header-only SFNT metadata inspection, backed by `libfontconfig.so.1` on Linux/BSD and fast-path OS candidate tables on macOS and Windows. Unicode script classification resolves CJK, Arabic, Hebrew, Devanagari, Thai, Cyrillic, Greek, symbols, and emoji automatically when bundled fonts lack a scalar.

Control system font resolution with `FontResolutionPolicy`:

| Policy | Behavior | Recommended use |
| --- | --- | --- |
| `.bundledOnly` | Never scans OS font directories; renders exclusively with bundled and explicitly registered faces | Deterministic unit tests and hermetic CI golden snapshots |
| `.synchronous` | Resolves requested families and script/emoji fallbacks synchronously on first miss | Headless CLI captures (`--snap`) and one-shot offscreen renders |
| `.asyncNonBlocking` | Checks `SystemFontCatalog`'s in-memory LRU cache in `O(1)`, queues deduplicated loads on bounded I/O workers on a miss, and commits one refresh when loaded | Live desktop windows (`DesktopWindowLoop` default) |

`DesktopWindowLoop` defaults to `.asyncNonBlocking`, while `SerenaAppHost` and ``/SerenaTesting/HeadlessSession`` default to `.bundledOnly` for deterministic rendering unless configured via `fontResolutionPolicy:` or declaratively on any ``Window``, `WindowGroup`, or `NamedScene`:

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

## Optical-weight vector symbols and starter pack

`Image(systemName:)` resolves lazily during `AppActor` lowering against `@Environment(\.symbolCatalog)` (``SymbolCatalog``), adapting automatically to active typography and display density:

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
- **Licensing and reproducibility**: Distributed under the ISC License (verbatim notice in `docs/licenses/LUCIDE-LICENSE.txt`, including the MIT attribution for Feather-derived icons) and embedded through `CSerenaSymbols` and `SerenaSymbols`.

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
