# 23 — Canvas fill and Markdown feasibility

[Audit](23-portability-and-concurrency-audit.md) follow-up, `91ce0bf`, Swift 6.4.3, macOS arm64.
A standalone Swift probe used the checkout's Debug modules. The candidate comparisons below
are source reviews, not integrations, performance measurements or cross-platform results.

## Canvas: a fill rule needs all contours at once

`GraphicsContext.fill` discards `style` (`SerenaUI/CanvasView.swift:69`). Passing it through
alone cannot work: `PathTessellator.swift:25–29,168–172` clips each contour separately,
reverses negative winding and rejects zero signed area. `SerenaRuntime/CanvasEmitter.swift:176`
gets individual triangles, not a group to combine. Skipping an inner contour cannot subtract
it from an already filled outer square. `SerenaImage/SVGRasterizer+Raster.swift:398–422`
computes winding per pixel sample, not a mesh.

For each row, close each contour in one `Path`, call `fill` once per fresh context with
`.color(.black)` and both `FillStyle(eoFill:)` values. Sum `abs(cross(b-a,c-a))/2` over the
emitted triangles. This counts overdraw, not screen pixels. Expected areas count each filled
region once, including with translucent paint.

| Contours | Measured nonzero | Measured even-odd | Expected nonzero | Expected even-odd |
|---|---:|---:|---:|---:|
| Square `[0,10]²` | 100 | 100 | 100 | 100 |
| Square plus `[3,7]²`, same direction | 116 | 116 | 100 | 84 |
| Square plus `[3,7]²`, opposite direction | 116 | 116 | 84 | 84 |
| Square plus `[5,15]²`, same direction | 200 | 200 | 175 | 150 |
| `(0,0) → (10,10) → (0,10) → (10,0)` | 0 | 0 | 50 | 50 |

Defer a runtime patch. A complete fix must split intersections and classify regions across
all flattened contours. Keep stroke emission separate; antialiasing is a renderer decision.
If native dependencies become acceptable, compare:

- [libtess2][tess]: add all contours, select `TESS_WINDING_ODD` or `TESS_WINDING_NONZERO`,
  request triangles with `TESS_POLYGONS` and size 3. The C wrapper must handle allocation
  failure, input limits (±2²³) and generated vertices. Upstream notes [minimal upkeep][care].
- [Lyon][lyon]: `FillOptions` defaults to intersection handling and even-odd fill;
  explicitly select nonzero for Serena's default. Requires a Rust build and Swift bridge.

Require coverage checks inside and outside each hole and overlap, not area alone. Compare
translucent output on CPU and GPU and bound triangle growth on dense intersecting paths.

## Markdown: keep the subset for Studio

The 502 lines in `SerenaMarkdown/MarkdownParser*.swift` produce flat blocks and inline runs.
The probe's unclosed Swift fence emitted `let x = 1` as code; `[click](javascript:void(0))`
emitted plain `click`. A nested bullet became a sibling, and a two-column pipe table became
one paragraph. A richer parser alone cannot display either structure in this model.

[Swift Markdown][swiftmd] provides a Swift tree over **both** cmark-gfm and its extensions.
Going directly to [cmark-gfm][cmark] avoids that Swift layer but requires managing parser
and tree lifetimes. Feeding chunks returns a document at `finish`, not a preview after each
chunk. Neither removes the need for a Serena adapter or URL policy.

Only revisit for a concrete syntax requirement. Compare partial prefixes, unsafe links and
adversarial delimiters against `MarkdownParserAndViewTests`. Preserve the second URL check
in `MarkdownView.swift:310` and Studio's link and code callbacks (`StudioPanes.swift:310–315`).
Measure repeated prefix parsing, cold builds and packaged size before taking a dependency.

[tess]: https://github.com/memononen/libtess2/blob/8dbd6483e920/Include/tesselator.h
[care]: https://github.com/memononen/libtess2/tree/8dbd6483e920
[lyon]: https://github.com/nical/lyon/blob/2b484f04b017/crates/tessellation/src/lib.rs
[swiftmd]: https://github.com/swiftlang/swift-markdown/blob/ea1d88be47af/Package.swift
[cmark]: https://github.com/swiftlang/swift-cmark/blob/437611671145/src/include/cmark-gfm.h
