# 14 — Cross-Platform System Fonts, Color Emoji, & Vector Symbols Plan (Phases 27–30)

**Status:** Built & Verified  
**Scope:** `SerenaText`, `SerenaImage`, `SerenaRuntime`, `SerenaUI`, `SerenaSymbols` (starter pack), `Examples/`, `Sources/Serena/Serena.docc/`, `Tests/`  
**Goal:** Bring Serena's typography and vector iconography to full cross-platform parity with Rune (`../rune/crates/rune-text/`) and SwiftUI ergonomics — supporting any installed OS font (`.ttf`, `.otf` CFF/CFF2, `.ttc`/`.otc` collections, variable fonts, CJK scripts, and color emoji) with non-blocking lazy loading, plus SF-Symbols-grade optical-weight vector symbols backed by a curated ISC-licensed Lucide starter pack and pluggable `SymbolPack` architecture — in pure Swift 6.4+ with zero legacy Apple frameworks and zero `GPUInstance` ABI changes.

---

## 1. Current Baseline & Gap Analysis

### 1.1 System Fonts & Typography (`Sources/SerenaText/`)

| Capability | Current Serena (`9dcfbf3`) | Rune (`rune-text` @ `879c62974`) | Target (Phases 27–28) |
| --- | --- | --- | --- |
| Bundled default fonts | Inter v4.1 + JetBrains Mono v2.304 (Regular/Bold via C23 `#embed`) | Bundled UI + mono + embedded fallback | Retained as deterministic default when no explicit family is requested |
| Container formats | Single-face TrueType `.ttf` (`glyf`/`loca`) | `.ttf`, `.otf` (CFF/CFF2), `.ttc`, `.otc` | Pure-Swift `.ttf`, `.otf` (CFF/CFF2), `.ttc`, `.otc` |
| Variable fonts | Static faces only | `fvar`/variation coords keyed per glyph | Pure-Swift `fvar`/`avar`/`gvar`/`HVAR` + variation coords in glyph/shape/outline keys |
| Color emoji & layered color glyphs | None (monochrome R8 / Windfoil outlines only) | Color tables + emoji fallback | Pure-Swift `sbix` (PNG), `CBDT`/`CBLC` (PNG/BGRA), and `COLR` v0/v1 + `CPAL` via `SerenaRef.PNGCodec` + `ImageAtlas` |
| OS font discovery | Manual `FontDiscovery` (`.ttf`-only scan + Fontconfig) + explicit `registerFont` | Automatic lazy background loading by family & script/fallback (CoreText, DirectWrite, Fontconfig, Android XML) | Pure-Swift lazy `SystemFontCatalog` (`.ttf`/`.otf`/`.ttc`/`.otc` across macOS, Linux Fontconfig + dirs, Windows, Android) with zero `CoreText` imports |
| Loading latency | Synchronous on caller | Non-blocking worker thread + live window invalidation | `@concurrent` non-blocking load + frame invalidation in live hosts; deterministic `.synchronous` / `.bundledOnly` policies for snapshots/tests |
| Script & CJK fallback | Manual `registerFallbackFont` | Automatic per-script fallback (`PingFang.ttc`, `Hiragino Sans GB.ttc`, `msyh.ttc`, `NotoSansCJK`, emoji) | Automatic Unicode script classification (`Han`/`Kana`/`Hangul`/`Arabic`/`Hebrew`/`Devanagari`/`Thai`/`Emoji`/`Symbols`) + OS fast-path fallbacks |

### 1.2 Vector Symbols & Icons (`Sources/SerenaImage/`, `Sources/SerenaUI/`)

| Capability | Current Serena (`9dcfbf3`) | Rune (`rune-text/src/icon.rs`) | SwiftUI (SF Symbols) | Target (Phases 29–30) |
| --- | --- | --- | --- | --- |
| Vector rasterizer | Pure-Swift 4×4 supersampled `SVGRasterizer` (`SerenaImage`) | `zeno` SVG rasterizer cached in atlas at device pixels | CoreGraphics / SF Symbols font | `SVGRasterizer` with optical stroke scaling, round caps/joins, multi-layer palette/hierarchical tinting, and HiDPI atlas caching |
| Built-in symbols | 23 hand-authored 24×24 SVG icons (`BuiltInIcon`) | App-supplied `Icon { name, view, body }` + `set_icon_swap` | Proprietary Apple SF Symbols | **Curated ~220-icon ISC-licensed Lucide starter pack** (~30–40 KB compact path data) indexed by **~450+ SF Symbol & Lucide names** |
| Optical weight & font scaling | Fixed `size: Float = 16` baked in `Image(systemName:)` `init` | Explicit pixel size + `stroke_scale` | Adapts to `.font`, `.fontWeight`, `.imageScale` | Lazy lowering adapts to `.font`, `.fontWeight`, `.imageScale`, and `session.scale` (1x/2x/3x HiDPI) |
| Rendering modes & variants | `.original` / `.template` only | Monochrome tint or full-color SVG | `.monochrome`, `.hierarchical`, `.palette`, `.multicolor`, `.symbolVariant` | Full `.symbolRenderingMode`, 2/3-style `.foregroundStyle`, `.symbolVariant(.fill/.circle/.square/.slash)`, + `Image(svg:)` |
| Extensibility | Closed `BuiltInIcon` enum | Global `set_icon_swap` hook | Asset catalog custom symbols | Layered `@Environment(\.symbolCatalog)` + `SymbolPack` protocol (custom/Lucide/Phosphor/brand packs override or extend starter pack) |

---

## 2. Architectural Design Decisions & Invariants

1. **Zero Legacy Apple Frameworks (`AGENTS.md` Invariant #1):**
   - Never import `CoreText`, `CoreGraphics`, `AppKit`, `UIKit`, or unguarded `Foundation`.
   - On macOS, OS font discovery reads `/System/Library/Fonts`, `/System/Library/Fonts/Supplemental`, `/Library/Fonts`, and `~/Library/Fonts` directly via guarded `FoundationEssentials` `FileManager` + ultra-fast SFNT/TTC metadata header parsing (reading only `name`, `OS/2`, `head`, `fvar`, and `cmap`/`sbix`/`COLR`/`CBDT` directory tags — zero full-file decoding during indexing).
   - On Linux/BSD, `libfontconfig.so.1` (`FontconfigDynamicLoader`) handles both family and charset/script queries first, falling back to bounded directory scanning across `/usr/share/fonts`, `/usr/local/share/fonts`, and `~/.local/share/fonts`.
   - On Windows, scans `%WINDIR%\Fonts` and `%LOCALAPPDATA%\Microsoft\Windows\Fonts` with direct fast-path checks for standard system faces (`segoeui.ttf`, `seguiemj.ttf`, `msyh.ttc`, `consola.ttf`, `georgia.ttf`).
2. **Zero `GPUInstance` ABI or Shader Breaking Changes:**
   - `MemoryLayout<GPUInstance>.size == 128` stays untouched across `SerenaRender`, `SerenaRef`, `SerenaGPU` (WGSL), and `SerenaMetal` (MSL).
   - **CFF/CFF2 `.otf` outlines & variable-font `gvar` contours** emit exact `QuadraticSegment` arrays into the existing `WindfoilOutlineStore` + `R8GlyphAtlas` (`PrimitiveKind.glyph`).
   - **Color emoji (`sbix`, `CBDT`/`CBLC`, `COLR`+`CPAL`)** decode/rasterize to premultiplied/straight `RGBA8Framebuffer` via existing `SerenaRef.PNGCodec` and pure-Swift 4×4 supersampled vector rasterization, then stage into `SerenaRuntime`'s existing `ImageAtlas` (`PrimitiveKind.image`) in exact inline run order — guaranteed `maxChannelDelta <= 1` across Apple Metal, bundled `wgpu-native`, and `SerenaRef`.
3. **Deterministic Default Rendering & Zero-Allocation Steady Frames:**
   - Unspecified font families continue resolving deterministically to bundled `Inter` / `JetBrains Mono` so cross-platform UIs and golden visual tests remain pixel-consistent across macOS, Linux, and Windows.
   - Automatic OS lookup activates on:
     - Explicit font family or design (`.font(.custom("Menlo", size: 14))`, `.fontFamily("Georgia")`, `.font(.system(.body, design: .serif))`, `.font(.system(.body, design: .rounded))`, `.font(.system(.body, design: .default))` when opted into system sans via `FontResolutionPolicy`), or
     - Missing-glyph script/emoji fallback whenever bundled fonts return `.notdef` (glyph ID `0`) for a non-whitespace scalar (CJK, Arabic, Hebrew, Devanagari, Thai, Emoji, Math/Symbols).
   - Once resolved and cached, steady-state frames hit `TextSystem`'s `O(1)` `resolvedFontsCache`, `TextLRUCache`, `R8GlyphAtlas`, and `ImageAtlas` with **0 allocations per 120 Hz frame** (`serena-bench --check-alloc` invariant preserved).
4. **Compact Environment & Binary Budgets:**
   - `MemoryLayout<EnvironmentValues>.size == MemoryLayout<Int>.size` (8 bytes) and `MemoryLayout<EnvironmentDependency>.size <= 32` remain strictly enforced; all new symbol/font environment properties (`imageScale`, `symbolRenderingMode`, `symbolVariant`, `symbolCatalog`, `fontDesign`, `fontWidth`, secondary/tertiary foreground styles) live inside `EnvironmentValues.Storage`.
   - The curated starter symbol pack (~220 Lucide ISC 24×24 icons) stores compact path/shape fragments (`~30–45 KB` total, `< 0.4%` of Release binary size) with zero runtime network or filesystem I/O.
5. **Licensing Hygiene:**
   - Every icon in the curated starter pack uses **Lucide**'s ISC-licensed artwork (100% compatible with Serena's Apache-2.0 license), with verbatim ISC license & attribution checked in at `Sources/SerenaUI/Symbols/LUCIDE-LICENSE.txt` (or `Sources/SerenaSymbols/LUCIDE-LICENSE.txt`) and noted in `README.md`.
   - A reproducible build-time script (`scripts/generate_starter_symbols.py`) pins the exact Lucide version/tag, verifies every icon through `SVGRasterizer`, and generates the compact Swift data tables cleanly under the 550-line file cap.

---

## 3. Phased Implementation Roadmap (Phases 27–30)

### Phase 27 — Pure-Swift OpenType/SFNT Engine: `.ttc`/`.otc`, `.otf` CFF/CFF2, Variable Fonts, & Color Emoji

**Target Modules:** `Sources/SerenaText/`, `Sources/SerenaRuntime/`, `Tests/SerenaTextTests/`, `Tests/SerenaRuntimeTests/`, `Tests/SerenaSpikeTests/`

#### Deliverables
1. **TrueType/OpenType Collections (`.ttc` / `.otc`) & Fast Metadata Scanner (`SFNTCollection.swift`, `SFNTParser.swift`):**
   - Parse `ttcf` (`0x74746366`) header v1.0 & v2.0 (table directory offset array, strict bounds & duplicate-offset validation).
   - Expose `SFNTParser.faceCount(in:)`, `SFNTParser.parseFace(_:index:)`, and `SFNTParser.parseCollection(_:)`.
   - Add `SFNTParser.inspectMetadata(_:)` (and collection metadata iterator) reading only `head`, `OS/2`, `name` (preferring typographic family ID 16 / subfamily ID 17 with fallback to ID 1 / ID 2), `post` (`isFixedPitch`), `fvar` axis ranges, and color-table presence flags (`sbix`, `CBDT`, `COLR`) without decoding `glyf`/`CFF`/`cmap` payloads.
   - Extend `SFNTParser` signature validation to accept OpenType CFF (`0x4F54544F` = `"OTTO"`), TrueType (`0x00010000`, `"true"`), and collections (`"ttcf"`).
2. **PostScript CFF & CFF2 `.otf` Outline Decoder (`SFNTCFFDecoder.swift`, `SFNTCFFCharString.swift`):**
   - Pure-Swift `CFF ` (v1) and `CFF2` table parser:
     - INDEX reader (1/2/3/4-byte offsets), DICT operand decoder (integers + BCD reals), String INDEX (standard strings `0...390` + custom strings), Top DICT, Private DICT, Global Subr INDEX, Local Subr INDEX, and CharStrings INDEX.
     - CID-keyed `.otf` support via `FDArray` + `FDSelect` (formats 0, 3, and 4) for CJK `.otf` fonts (e.g., `NotoSansCJK-*.otf`).
   - Bounded Type 2 / CFF2 CharString VM:
     - Path operators (`rmoveto`, `hmoveto`, `vmoveto`, `rlineto`, `hlineto`, `vlineto`, `rrcurveto`, `hhcurveto`, `hvcurveto`, `vhcurveto`, `vvcurveto`, `rcurveline`, `rlinecurve`, `flex`, `flex1`, `hflex`, `hflex1`), subroutines (`callsubr`, `callgsubr`, `return`), hints (skipped safely while maintaining width-pop semantics), `endchar` (including standard-encoding seac fallback rejection/guard), and CFF2 `vsindex`/`blend` variation deltas.
     - Safety caps: max subr call depth `16`, max operand stack `513`, max steps `8_192`, finite coordinate guards.
   - Exact adaptive cubic-to-quadratic Bézier conversion (`<= 0.25` font-unit chord error, max subdivision depth `6`) emitting `[[QuadraticSegment]]` directly into `WindfoilOutlineStore` + `R8GlyphAtlas`.
3. **Variable Fonts (`SFNTVariations.swift`, `FontMetrics.swift`, `TextSystem*.swift`):**
   - Add `@frozen public struct FontVariationAxisTag: BitwiseCopyable, Sendable, Equatable, Hashable` (4-byte OpenType tag: `.weight` `"wght"`, `.width` `"wdth"`, `.opticalSize` `"opsz"`, `.italic` `"ital"`, `.slant` `"slnt"`) and `@frozen public struct FontVariationCoord: BitwiseCopyable, Sendable, Equatable, Hashable`.
   - Parse `fvar` (axes + named instances), `avar` (piecewise-linear normalized axis mapping), `gvar` (shared/private point numbers, packed deltas, tuple scalar evaluation, and TrueType IUP interpolation for untouched points), and `HVAR` (`ItemVariationStore` + `DeltaSetIndexMap` advance-width deltas).
   - Expose `SFNTFontFace.variationAxes`, `SFNTFontFace.instantiated(coords:)` (producing a lightweight variation instance sharing immutable table bytes with a deterministic `faceID` derived from `(baseFaceID, quantizedCoords)` so `GlyphKey`, `OutlineCacheKey`, and `ShapeCacheKey` isolate every weight/width cleanly with zero table duplication).
   - Wire `TextStyle.fontWidth` / `TextStyle.weight` / `TextStyle.fontSize` (`opsz`) into automatic variable-font instantiation inside `TextSystem.resolveFont`.
4. **Color Emoji & Layered Color Glyphs (`SFNTColorGlyphs.swift`, `TextSystem+Emission.swift`, `SerenaEngine+Media.swift`):**
   - `ColorGlyphBitmap`: `@AppActor`/`Sendable` decoded `RGBA8Framebuffer` + bearing `(offsetX, offsetY)` + scaled target size + `ImageKey`.
   - **`sbix` decoder:** Selects smallest strike `ppem >= targetPx` (or largest available), decodes `"png "` payloads via `SerenaRef.PNGCodec.decode` (following `"dupe"` indirection with cycle guard), scales cleanly to exact glyph metrics.
   - **`CBLC`/`CBDT` decoder:** Selects best bitmap strike and decodes PNG formats `17`/`18`/`19` (and raw BGRA formats where present) via `SerenaRef.PNGCodec.decode`.
   - **`COLR` v0/v1 + `CPAL` decoder:** Parses palette entries (`CPAL`, supporting dark/light palette selection), `COLR` v0 flat `BaseGlyphRecord` layers, and `COLR` v1 paint graphs (`PaintColrLayers`, `PaintGlyph`, `PaintSolid`, `PaintLinearGradient`, `PaintRadialGradient`, `PaintTransform`, `PaintTranslate`, `PaintScale`, `PaintRotate`, `PaintSkew`, `PaintComposite`, cycle-guarded at depth `32`), rasterizing layers in linear light into straight-sRGB `RGBA8Framebuffer` using pure-Swift 4×4 supersampled polygon/quadratic coverage.
   - **Zero-ABI-change emission:** `TextSystem.emitInstances` (and `SerenaEngine+Media.swift` `emitLocalTextInstances`) stages decoded color glyphs into `ImageAtlas` and emits `GPUInstance.image(...)` inline alongside `PrimitiveKind.glyph` monochrome runs (and exposes a `ColorGlyphSink` / `[StagedColorGlyph]` output so standalone `TextSystem` + `SerenaRef` tests render color emoji identically to GPU `AppSession`).
5. **Executable Spike & Unit Tests:**
   - `Tests/SerenaSpikeTests/SystemFontFormatSpikeTests.swift`: synthetic deterministic `.ttc`, CFF `.otf`, variable `fvar`/`gvar`/`HVAR`, `sbix` PNG, `CBDT`/`CBLC` PNG, and `COLR` v0/v1 + `CPAL` round-trips (plus opportunistic real macOS `Helvetica.ttc`, `Menlo.ttc`, `SFNS.ttf`, and `Apple Color Emoji.ttc` proofs when installed).
   - `Tests/SerenaTextTests/SFNTCollectionAndCFFTests.swift`, `SFNTVariableFontTests.swift`, `SFNTColorGlyphTests.swift`.
   - `Tests/SerenaRuntimeTests/ColorEmojiPipelineTests.swift`: end-to-end GPU (`SerenaMetal` + `wgpu`) vs. `SerenaRef` pixel parity (`maxChannelDelta <= 1`) rendering mixed monochrome text + color emoji inline.

**Phase 27 Exit Gate:**
- Synthetic + real OS `.ttc`, `.otf` (CFF/CFF2), variable (`wght` 100..900), `sbix`, `CBDT`/`CBLC`, and `COLR`+`CPAL` glyphs decode cleanly with zero crashes on malformed fuzz inputs.
- `MemoryLayout<GPUInstance>.size == 128`, `maxChannelDelta <= 1` on inline color emoji across Metal, WebGPU, and `SerenaRef`.
- Strict lint, Linux `aarch64-swift-linux-musl` cross-compile, and `SERENA_REQUIRE_GPU=1 swift test` pass green.

---

### Phase 28 — Lazy On-Demand `SystemFontCatalog`, Async Non-Blocking Resolution, & Script/Emoji Fallback

**Target Modules:** `Sources/SerenaText/`, `Sources/SerenaRuntime/`, `Sources/SerenaUI/`, `Tests/SerenaTextTests/`, `Tests/SerenaRuntimeTests/`, `Tests/SerenaUITests/`

#### Deliverables
1. **Cross-Platform Metadata-Only `SystemFontCatalog` (`SystemFontCatalog.swift`, `FontDiscovery.swift`, `FontconfigBridge.swift`):**
   - Expand `POSIXFontDirectoryScanner` and `FontDiscovery` to scan `.ttf`, `.otf`, `.ttc`, `.otc` across standard OS directories (including `/System/Library/Fonts/Supplemental` on macOS and `/system/fonts` on Android).
   - Extend `FontconfigDynamicLoader` (`libfontconfig.so.1`) to resolve any `.ttf`/`.otf`/`.ttc`/`.otc` path AND face index (`FC_INDEX`), plus codepoint/script queries (`FcCharSet` match) on Linux/BSD.
   - Build a process-shared, `Synchronization.Mutex`-guarded `SystemFontCatalog`:
     - Lazily scans OS font headers via `SFNTParser.inspectMetadata` on first miss (never touching disk at startup when only bundled fonts are used).
     - Indexes faces by normalized family name, typographic family name, alias table (`"system"`, `"sans-serif"`, `"serif"`, `"monospace"`, `"ui-rounded"`, `"emoji"`), weight/width/style, and `hasColorTable`.
     - Bounded LRU cache of parsed `SFNTFontFace`s (default cap: `64` faces / `128 MiB` backing bytes) shared across windows and `TextSystem` instances.
2. **Script Classification & Fast-Path Fallback (`ScriptFallback.swift`):**
   - Pure-Swift Unicode scalar script classifier (`Han`, `Hiragana`/`Katakana`, `Hangul`, `Arabic`, `Hebrew`, `Devanagari`, `Thai`, `Cyrillic`, `Greek`, `Emoji`/`ExtendedPictographic`, `Math`/`Symbols`, `Other`).
   - Per-OS direct fast-path candidate filenames checked before full directory indexing (so hitting a single emoji or CJK character resolves in `< 1 ms` without scanning 300 font files!):
     - macOS: `Apple Color Emoji.ttc`, `Hiragino Sans GB.ttc`, `ヒラギノ角ゴシック W3.ttc`, `AppleSDGothicNeo.ttc`, `GeezaPro.ttc`, `ArialHB.ttc`, `Kohinoor.ttc`, `Apple Symbols.ttf`, `SFNS.ttf`, `SFNSMono.ttf`, `Menlo.ttc`, `Georgia.ttf`, `HelveticaNeue.ttc`, `SFNSRounded.ttf`.
     - Linux: Fontconfig `FcFontMatch` by family/charset + `NotoColorEmoji.ttf`, `NotoSansCJK-Regular.ttc`, `DejaVuSans.ttf`, `LiberationSans-Regular.ttf`.
     - Windows: `seguiemj.ttf`, `msyh.ttc`, `segoeui.ttf`, `consola.ttf`, `georgia.ttf`, `seguisym.ttf`.
   - Locale-aware CJK ordering (`zh-Hans`, `zh-Hant`, `ja`, `ko`) and emoji presentation handling (`VS16` `U+FE0F`, `VS15` `U+FE0E`, skin-tone modifiers, ZWJ sequences).
3. **Non-Blocking Async Font Loading & Resolution Policies (`TextSystem.swift`, `SerenaEngine.swift`, `AppHost.swift`):**
   - `public enum FontResolutionPolicy: UInt8, BitwiseCopyable, Sendable, Equatable`:
     - `.bundledOnly` — hermetic mode (never inspects OS font directories; ideal for deterministic golden pixel tests).
     - `.synchronous` — resolves and parses requested system/fallback faces immediately on miss (ideal for headless CLI captures & single-shot renders).
     - `.asyncNonBlocking` — checks `SystemFontCatalog` in-memory cache in `O(1)`; on cold miss, renders immediately with bundled/fallback face (`0 ms` `@AppActor` disk I/O hitch), schedules `@concurrent` background load, registers the loaded face on `@AppActor`, bumps `registryGeneration`, invalidates caches, and triggers a single re-commit!
   - Deduplicate in-flight loads per `(family/script, weight, style)` and negatively cache confirmed misses so missing families never re-scan disk.
   - Default policy: `SerenaAppHost` uses `.asyncNonBlocking` for live windows and `.synchronous` for headless one-shot renders when explicitly requested (while `TextSystem()` defaults to `.bundledOnly` unless configured or enabled on `AppSession`/`SerenaAppHost`, keeping existing hermetic unit tests 100% deterministic!).
4. **SwiftUI-Aligned `Font.Design`, `Font.Width`, & `.font(.custom(...))` (`Sources/SerenaUI/Font.swift`, `EnvironmentValues*.swift`, `Primitives+Content.swift`):**
   - Add `Font.Design` (`.default`, `.serif`, `.rounded`, `.monospaced`) and `Font.Width` (`.compressed`, `.condensed`, `.standard`, `.expanded`).
   - Add `Font.system(_ style: TextStyleRole, design: Font.Design? = nil, weight: FontWeight? = nil)`, `Font.system(size: Float, weight: FontWeight = .regular, design: Font.Design = .default)`, `Font.custom(_ name: String, size: Float)`, `Font.custom(_ name: String, fixedSize: Float)`, plus `.fontDesign(_:)` and `.fontWidth(_:)` environment modifiers.
   - Wire `Font.Design` cleanly onto `TextStyle.fontFamily` (`"serif"`, `"ui-rounded"`, `"monospace"`) and `Font.Width` onto variable-font `wdth` axis coordinates!

**Phase 28 Exit Gate:**
- `Text("Hello 🌍 日本語 العربية").font(.system(size: 16))` and `Text("Code").font(.custom("Menlo", size: 13))` automatically resolve & render without manual `registerFont` calls (verified with deterministic mock font directories on all platforms + live macOS system fonts).
- `@AppActor` frame time during cold `.asyncNonBlocking` font miss stays `< 1 ms` with zero synchronous file I/O on the UI thread, followed by automatic re-render once background load finishes.
- `serena-bench --check-alloc` maintains `cumulativeAllocations == 0` on 120 Hz steady frames.

---

### Phase 29 — Vector Symbol Engine (`SymbolIcon`, `SymbolPack`, Optical Weight Scaling, `.imageScale`, `.symbolRenderingMode`, & HiDPI Atlas Caching)

**Target Modules:** `Sources/SerenaImage/`, `Sources/SerenaUI/`, `Tests/SerenaImageTests/`, `Tests/SerenaUITests/`

#### Deliverables
1. **`SVGRasterizer` Symbol Fidelity Upgrades (`Sources/SerenaImage/SVGRasterizer*.swift`):**
   - Add `public struct SVGRasterOptions: Sendable, Equatable`:
     - `strokeWidthOverride: Float?` / `strokeWidthScale: Float` (optical weight scaling),
     - `currentColor: SIMD4<Float>` (linear RGBA for `currentColor` stroke/fill resolution),
     - `secondaryColor: SIMD4<Float>?` & `tertiaryColor: SIMD4<Float>?` (mapped to `data-layer="secondary"` / `data-layer="tertiary"` or `opacity < 1` hierarchical elements),
     - `preserveMulticolor: Bool`.
   - Verify and tighten `SVGRasterizer+Raster.swift` / `SVGRasterizer+Shapes.swift` for Lucide-style icons:
     - Crisp `stroke-linecap="round"` / `"square"` / `"butt"` and `stroke-linejoin="round"` / `"bevel"` / `"miter"`,
     - `<rect rx="..." ry="...">` rounded rectangles, `<circle>`, `<ellipse>`, `<line>`, `<polyline>`, `<polygon>`, `<path>` (including arc `A`/`a` commands used heavily in Lucide!), `<g>`, `opacity`, and `transform`,
     - Sub-pixel-clean 4×4 supersampling at 12px..96px (`1x`/`2x`/`3x` HiDPI).
2. **`SymbolIcon`, `SymbolPack`, & Layered `SymbolCatalog` (`Sources/SerenaUI/Symbols.swift`, `Symbols+Catalog.swift`, `EnvironmentValues+Symbols.swift`):**
   - `public struct SymbolIcon: Sendable, Equatable, Hashable`:
     - `name: String` (canonical name),
     - `viewBox: SIMD4<Float>` (default `[0, 0, 24, 24]`),
     - `svgBody: String` (inner SVG elements or full `<svg>`),
     - `defaultStrokeWidth: Float` (default `2.0`),
     - `isFilled: Bool`, `isMulticolor: Bool`,
     - `accessibilityLabel: String`.
   - `public protocol SymbolPack: Sendable`:
     - `var packID: String { get }`
     - `func symbol(named name: String) -> SymbolIcon?`
     - `var allSymbolNames: [String] { get }`
   - `public struct SymbolCatalog: Sendable, Equatable` holding an ordered stack of packs (custom packs prepend over the built-in starter pack) with O(1) lookup and automatic `.fill` / `.circle` / `.square` / `.slash` variant resolution:
     - First checks exact name in all packs (`"bell.fill"`, `"checkmark.circle.fill"`).
     - When `.symbolVariant` requests `.circle` or `.square` (or a name ends in `.circle` / `.square` / `.slash`) and no hand-tuned variant exists, deterministically composes the base icon inside a 24×24 circle/square ring (or diagonal slash mask) at matched stroke weight — giving instant coverage for thousands of variant combinations!
   - Expose `@Environment(\.symbolCatalog)` + `.symbolCatalog(_:)` + `.symbolPack(_:)` modifiers (stored in `EnvironmentValues.Storage`, preserving 8-byte `EnvironmentValues` and `<= 32`-byte `EnvironmentDependency`).
3. **SF-Symbols-Compatible Modifiers & Lazy HiDPI `Image` Lowering (`Sources/SerenaUI/Image.swift`, `Symbols+RasterCache.swift`, `EnvironmentValues+Symbols.swift`):**
   - `public enum ImageScale: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable`: `.small` (`0.82×`), `.medium` (`1.0×`), `.large` (`1.28×`) + `.imageScale(_:)`.
   - `public enum SymbolRenderingMode: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable`: `.monochrome`, `.hierarchical`, `.palette`, `.multicolor` + `.symbolRenderingMode(_:)`.
   - `public struct SymbolVariant: OptionSet, BitwiseCopyable, Sendable, Equatable, Hashable`: `.none`, `.fill`, `.circle`, `.square`, `.rectangle`, `.slash` + `.symbolVariant(_:)`.
   - Multi-style `.foregroundStyle(_ primary:, _ secondary:)` and `.foregroundStyle(_ primary:, _ secondary:, _ tertiary:)` for `.palette` rendering!
   - **Lazy `Image(systemName:)` / `Image(symbol:)` / `Image(svg:name:)` lowering:**
     - `Image(systemName:)` stores a lightweight `SymbolSource` (resolved lazily during `Image.lower(in:session:)` rather than eagerly rasterizing a 16pt framebuffer in `init`!).
     - Automatically computes logical size from active `session.environment.font` size (default `16 pt`) × `imageScale` multiplier (unless explicit `size:` or `.frame(width:height:)` is set).
     - Computes optical stroke width from active `session.environment.fontWeight` / `isBold` (`ultraLight` `1.25`, `thin` `1.4`, `light` `1.65`, `regular` `2.0`, `medium` `2.15`, `semiBold` `2.3`, `bold` `2.5`, `heavy` `2.75`, `black` `2.9`) scaled gently for display size.
     - Rasterizes at exact `ceil(logicalSize * session.scale)` physical pixels (`1x`/`2x`/`3x` Retina) through a bounded LRU `SymbolRasterCache` (default `512` entries, `16 MiB` budget) keyed by `(packID, name, pixelW, pixelH, strokeBits, renderingMode, paletteColors, variant)`.
     - Preserve `BuiltInIcon` enum mapped directly onto the unified `SymbolCatalog` (zero duplicated SVG strings).

**Phase 29 Exit Gate:**
- `Image(systemName: "magnifyingglass").font(.title).fontWeight(.bold).imageScale(.large)` rasterizes at exact HiDPI device pixels with visibly thicker strokes than `.fontWeight(.light)` (verified by ink-coverage assertions in `SerenaUITests`).
- `.symbolRenderingMode(.monochrome / .hierarchical / .palette / .multicolor)` and `.symbolVariant(.fill / .circle / .square / .slash)` produce distinct verified pixels across `SerenaRef` and `SerenaMetal`.
- Custom `SymbolPack` injected via `.symbolPack(...)` overrides and extends `Image(systemName:)` cleanly, and `Image(svg:name:)` renders arbitrary SVGs on demand.
- `MemoryLayout<EnvironmentValues>.size == 8` and `MemoryLayout<EnvironmentDependency>.size <= 32` remain green.

---

### Phase 30 — Curated Lucide Starter Pack (~220 Symbols, ~450+ SF Symbol Aliases), Visual Showcase, & Documentation

**Target Modules:** `scripts/generate_starter_symbols.py`, `Sources/SerenaUI/Symbols/` (or `Sources/SerenaSymbols/` re-exported by `SerenaUI` & `Serena`), `Examples/SerenaShowcase/`, `Sources/Serena/Serena.docc/`, `README.md`, `research/README.md`, `PLAN.md`, `Tests/`

#### Deliverables
1. **Reproducible Curated Lucide Starter Pack (`~220` ISC-Licensed 24×24 Symbols):**
   - Add `scripts/generate_starter_symbols.py` targeting a pinned official Lucide release tag (`lucide-icons/lucide`, ISC License):
     - Selects ~220 high-frequency desktop/app UI icons across all 12 categories:
       1. *Navigation & Arrows (~28):* chevrons, arrows, corner arrows, refresh/rotate, undo/redo, external-link, home, compass, menu, sidebar-left/right, panel-bottom, maximize/minimize, move.
       2. *Actions & Editing (~28):* plus, minus, x, check, copy, clipboard, scissors, pencil, trash-2, archive, download, upload, share, save, filter, sliders-horizontal, search, zoom-in/out, pin, bookmark, flag, tag, link, unlink, paperclip.
       3. *Files, Code, & Git (~26):* file, file-text, file-code, file-plus, folder, folder-open, folder-plus, git-branch, git-commit-horizontal, git-merge, git-pull-request, git-compare, terminal, code, braces, bug, cpu, database, server, globe, wifi, cloud, cloud-upload, cloud-download, hard-drive, package.
       4. *Status, Alerts, & Security (~20):* info, circle-alert, triangle-alert, circle-check, circle-x, circle-help, shield, shield-check, shield-alert, lock, unlock, key, eye, eye-off, bell, bell-off, flame, zap, sparkles, check-check.
       5. *Media & Playback (~20):* play, pause, square, skip-back, skip-forward, rewind, fast-forward, repeat, shuffle, volume-2, volume-1, volume-x, mic, mic-off, video, camera, image, music, film, headphones.
       6. *Layout, Views, & Typography (~20):* list, layout-grid, columns-2, rows-2, table, kanban, layers, align-left/center/right/justify, bold, italic, underline, strikethrough, heading, quote, type, hash, at-sign.
       7. *Users, Communication, & Social (~18):* user, users, user-plus, mail, inbox, send, message-square, message-circle, phone, heart, star, thumbs-up, thumbs-down, award, smile, frown, bell-ring, circle-user.
       8. *Time, Calendar, & Weather (~14):* clock, timer, calendar, calendar-days, history, alarm-clock, map-pin, map, navigation, sun, moon, sunrise, cloud-sun, thermometer.
       9. *Charts, Data, & Commerce (~14):* chart-bar, chart-line, chart-pie, trending-up, trending-down, activity, gauge, credit-card, shopping-cart, receipt, wallet, percent, dollar-sign, briefcase.
       10. *Settings, Tools, & Hardware (~18):* settings, wrench, hammer, palette, paintbrush, pipette, printer, monitor, laptop, smartphone, tablet, keyboard, mouse, battery, bluetooth, usb, power, log-out, log-in.
       11. *Window & Keyboard Chrome (~12):* ellipsis, ellipsis-vertical, grip-vertical, grip-horizontal, command, option, delete, corner-up-left, chevrons-up-down, circle-dot, square-check, circle.
       12. *Explicit Filled & Emblem Variants (~16):* clean `.fill` variants (`star.fill`, `heart.fill`, `bookmark.fill`, `bell.fill`, `folder.fill`, `play.fill`, `circle.fill`, `square.fill`, `checkmark.circle.fill`, `xmark.circle.fill`, `exclamationmark.triangle.fill`, `info.circle.fill`, `plus.circle.fill`, `minus.circle.fill`, `lock.fill`, `pin.fill`).
     - Strips redundant `<svg ...>` outer attributes so each entry stores only its minimal inner SVG fragment (total payload `~30–45 KB`), split cleanly across `< 550`-line generated Swift files (or compact UTF-8 table) with `LUCIDE-LICENSE.txt` committed alongside.
     - Maps **~450+ canonical SF Symbol names** (`"magnifyingglass"`, `"gearshape"`, `"doc.text"`, `"arrow.triangle.branch"`, `"bell.badge"`, `"person.2"`, `"trash"`, `"square.and.arrow.up"`, `"chevron.up.chevron.down"`, `"ellipsis"`, `"slider.horizontal.3"`, `"waveform.path.ecg"`, `"sparkles"`, `"moon.stars"`, `"sun.max"`, ...) **AND** Lucide kebab-case names (`"search"`, `"settings"`, `"file-text"`, `"git-branch"`, ...) onto the starter pack.
2. **Every-Icon Rasterization & Visual Verification Gate:**
   - Automated test iterating **100% of `SerenaStarterSymbolPack.shared.allSymbolNames`** (and every SF Symbol alias), rasterizing each at `24×24 @ 2x` via `SVGRasterizer`, asserting zero parse errors, non-empty ink coverage, and bounded memory/speed (`< 50 ms` for batch smoke).
   - Add a **Typography & Symbols** showcase scene in `Examples/SerenaShowcase/` rendering:
     - Variable font weights (`100...900`), system serif/rounded/mono designs, multilingual + color emoji text,
     - Curated starter symbols across optical weights, `.imageScale`, `.symbolRenderingMode`, `.symbolVariant`, and custom `Image(svg:)`.
   - Render a real GPU PNG (`docs/assets/showcase-typography-symbols.png` or verified artifact) and visually inspect it to confirm razor-sharp rendering.
3. **Documentation & Public Polish:**
   - Add/update `Sources/Serena/Serena.docc/TypographyAndSymbols.md` (linked from `Serena.md`), update `README.md` (mentioning full OpenType/variable/emoji font support + built-in ~220-symbol ISC starter pack + `SymbolPack` + Lucide ISC license attribution), `CHANGELOG.md`, `research/README.md`, and `PLAN.md`.

**Phase 30 Exit Gate:**
- `>= 200` curated ISC Lucide symbols + `>= 400` SF Symbol & Lucide aliases pass 100% rasterization verification.
- Release binary growth from starter pack stays `< 250 KB` (measured via stripped `serena-showcase` / `serena-fw-bench`).
- Full local verification: `swift format lint --strict`, Linux `aarch64-swift-linux-musl` cross-compile, Release WMO + `serena-bench --check-alloc` (`0` steady-frame allocations), `SERENA_REQUIRE_GPU=1 swift test` across all test targets, and visually verified GPU showcase screenshot.

---

## 4. Verification Matrix (Across Phases 27–30)

| Gate | Command / Check | Requirement |
| --- | --- | --- |
| Formatting & hygiene | `swift format lint --strict --recursive Sources Tests Examples Plugins Package.swift` + structural audit | Exit `0`; files `< 550` lines, types `< 350`, funcs `< 80`, cols `<= 100` |
| Import policy | CI import-policy guard (zero legacy Apple imports; guarded `FoundationEssentials` only) | Exit `0` (zero `CoreText`/`CoreGraphics`/`AppKit`) |
| Linux portability | `swift build --disable-default-traits --swift-sdk aarch64-swift-linux-musl` | Exit `0` under `.strictMemorySafety()` + `-warnings-as-errors` |
| ABI & layout budgets | `ShaderABIValidator`, `EnvironmentValues`, `EnvironmentDependency` tests | `GPUInstance == 128B`, `EnvironmentValues == 8B`, `EnvironmentDependency <= 32B` |
| GPU / Ref pixel parity | `SERENA_REQUIRE_GPU=1 swift test --traits SerenaMetal,BundledWGPU,BundledSDL3,BundledAccessKit` | Exit `0`; `maxChannelDelta <= 1` on CFF, variable, color emoji, and symbols |
| Steady-frame 0-alloc | `.build/release/serena-bench --samples 2 --check-alloc --json` | `allPassed == true`, `cumulativeAllocations == 0` |
| Every-symbol integrity | `StarterSymbolPackTests` | 100% of curated icons + aliases parse, rasterize non-empty, zero errors |
