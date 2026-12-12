# 21: Canvas fill and Markdown feasibility

The [portability audit](21-portability-and-concurrency-audit.md) led to two different decisions:
resolve intersections and winding in the Swift tessellator, and keep the flat Markdown model.
The Canvas tests below exercise Serena's renderers on arm64 macOS with Swift 6.4.3. The
Markdown feasibility probe used the Debug modules at `91ce0bf`; the [expanded corpus](21-codec-markdown-evidence.md)
records the prefix measurements and production limits.

## Canvas: winding and intersection results

One fill includes every contour in the path. The Swift sweep splits bands at vertices and
crossings, then emits disjoint triangles for the selected winding rule. These are sums of
absolute triangle areas, so painting an overlap twice would increase the measured area.

| Contours | Nonzero area | Even-odd area |
|---|---:|---:|
| Square `[0,10]²` | 100 | 100 |
| Square plus `[3,7]²`, same direction | 100 | 84 |
| Square plus `[3,7]²`, opposite direction | 84 | 84 |
| Square plus `[5,15]²`, same direction | 175 | 150 |
| `(0,0) → (10,10) → (0,10) → (10,0)` | 50 | 50 |

`CanvasFillGeometryTests` checked point coverage against independent signed ray crossings.
`CanvasFillRenderingTests` rendered eleven paths with both rules at half opacity over clear.
Native Metal and WebGPU each matched SerenaRef within one RGBA8 level across all 90,112
pixels, including shared diagonals. Both macOS runs required hardware. WebGPU passed with the
`BundledWGPU` trait and separately with `SERENA_WEBGPU_LIB` pointing to a temporary dylib linked
from the same `wgpu-native` archive. Fractional rectangles, subpixel bands, a skewed ledge,
sloped sides and a one-ULP
sliver also passed. Paired triangles use `params.x` bit 4 and `uv.zw` for the fourth vertex,
so both evaluate the same exterior edges while only one owns the diagonal.

The 31- and 61-vertex even-odd stars generated 912 and 3,512 triangles. A 301-vertex
star exceeded the crossing budget and produced no partial mesh. The 4,096 disjoint squares
at a shared height generated 8,192 triangles. Per fill, the limits are
32,768 elements, 4,096 flattened points per contour, 16,384 total points, 2,097,152
candidate pairs, 32,768 crossings, 1,048,576 active-edge visits and 32,768 triangles.

## Markdown: keep the subset for Studio

The [Swift parser](../Sources/SerenaMarkdown/MarkdownParser.swift) produces flat blocks and inline runs.
The probe's unclosed Swift fence emitted `let x = 1` as code; `[click](javascript:void(0))`
emitted plain `click`. A nested bullet became a sibling, and a two-column pipe table became
one paragraph. A richer parser alone cannot display either structure in this model.

[Swift Markdown][swiftmd] provides a Swift tree over **both** cmark-gfm and its extensions.
Going directly to [cmark-gfm][cmark] avoids that Swift layer but requires managing parser
and tree lifetimes. Feeding chunks returns a document at `finish`, not a preview after each
chunk. Neither removes the need for a Serena adapter or URL policy.

Revisit only for a concrete syntax requirement. `MarkdownParserAndViewTests` and the
[prefix trials](21-codec-markdown-evidence.md) cover incomplete input and link policy.
Keep URL validation in both the parser and view, plus Studio's link and code callbacks.
Include cold builds and packaged size in any future parser comparison.

[swiftmd]: https://github.com/swiftlang/swift-markdown/blob/ea1d88be47af/Package.swift
[cmark]: https://github.com/swiftlang/swift-cmark/blob/437611671145/src/include/cmark-gfm.h
