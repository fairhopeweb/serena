# Phase 55: bidirectional text

SerenaText implements [UAX #9 revision 51](https://www.unicode.org/reports/tr9/tr9-51.html)
using Unicode 17.0.0 data. It does not link ICU, load a host bidi library, or need a network
connection at build or runtime. Both the Swift and HarfBuzz shapers receive the same logical
runs. HarfBuzz shapes individual runs; it does not resolve paragraph direction or wrapping.

## Boundaries

1. `TextShaper` retains UTF-8 offsets and Swift extended grapheme boundaries. P1 splits at
   `B`, not at every visual break. P2/P3 ignore isolate contents. `BidiParagraph` computes
   explicit status up to level 125 with separate overflow counts, connects isolating run
   sequences, then resolves weak, bracket, neutral and implicit levels. X9 characters don't
   influence the sequences; joining controls still reach the shaping backend.
2. Runs split at changes in resolved level, style and hard breaks. Font selection subdivides
   them further. HarfBuzz guesses script per script slice. Swift applies character-based L4
   substitution before font lookup; all 428 mirror substitutions preserve UTF-8 length. A
   mirrored glyph with no Unicode counterpart requires font-specific rendering, not a scalar
   substitution. Neither renderer can supply a glyph that its font set lacks.
3. Each shaped cluster owns its logical byte interval. Cluster boundaries merge backend
   ligatures and extended grapheme clusters. The layout engine wraps in logical order,
   including oversized words, and applies L1/L2 to each line. Directional controls participate
   in the algorithm but have no ink or width. The L3 positioning convention belongs to the
   backend: Swift's RTL mark offsets assume reversal; HarfBuzz's intra-cluster glyph order
   is already visual. Synthetic ellipses don't own bytes or participate in hit cells.
4. `TextCaret` stores a byte offset **and** an affinity. The trailing edge of `2` in
   `A אב 12 B` and the start of the following logical space both have offset 9 but distinct
   screen coordinates. The same distinction applies at a soft wrap. Hit testing and visual
   movement preserve affinity, while selections and clipboard slices remain logical UTF-8
   ranges. Shape and wrap cache identity compares exact UTF-8 bytes, not canonical equivalence.

## Reproducing the Unicode data and tests

Use the [Unicode Character Database release](https://www.unicode.org/Public/17.0.0/ucd/)
and the [Unicode License v3](../docs/licenses/UNICODE-LICENSE.txt). `@missing` defaults in
`extracted/DerivedBidiClass.txt` matter for unassigned code points. The Swift generator applies
those defaults before packing class runs. Bracket pairs and mirrored mappings are separate.
The tests embed a small fixed sample from each official corpus; the full tests are opt-in to
avoid shipping approximately 15 MB of fixtures. Verify the SHA-256 digests before using them.

| UCD file | SHA-256 |
| --- | --- |
| `DerivedBidiClass.txt` | `4867b4b7f0731ed1bfcd34cc6251211ff1542541fce0734b6fbda139ee80b3a4` |
| `BidiBrackets.txt` | `dadbaf38a0d0246e5b805bf8725cb81b7c621f93d030595635f5ba2c2f179428` |
| `BidiMirroring.txt` | `a2f16fb873ab4fcdf3221cb1a8a85a134ddd6ed03603181823ff5206af3741ce` |
| `BidiCharacterTest.txt` | `a3e6e905ab5afbe318a96df5401d0372a04cd73ef139ab5e3cf0ae241c255488` |
| `BidiTest.txt` | `888bdfc8090652272d1f859cdb00ae659e2dc6c26740be61ef1d03998a687620` |

```sh
ucd=$(mktemp -d)
for file in extracted/DerivedBidiClass BidiBrackets BidiMirroring BidiCharacterTest BidiTest; do
  curl -fsSL "https://www.unicode.org/Public/17.0.0/ucd/$file.txt" -o "$ucd/${file##*/}.txt"
done
shasum -a 256 "$ucd"/*.txt
swift research/22-bidi.swift "$ucd" > "$ucd/BidiData.swift"
swift format format --in-place "$ucd/BidiData.swift"
cmp "$ucd/BidiData.swift" Sources/SerenaText/Bidirectionality/BidiData.swift
SERENA_BIDI_UCD="$ucd" swift test --filter Bidi
```

The resolver passes 91,707 code point vectors in
[BidiCharacterTest](https://www.unicode.org/Public/17.0.0/ucd/BidiCharacterTest.txt) and
770,241 input/direction combinations in
[BidiTest](https://www.unicode.org/Public/17.0.0/ucd/BidiTest.txt). Both check levels, X9
removal and visual order through L2. Neither corpus tests multi-paragraph splitting, wrapping,
mark placement, glyph coverage, or live IME behavior. `BidiLayoutTests` and `BidiCaretTests`
exercise the layout and editing contracts separately. Native composition and static HarfBuzz
artifact verification are independent gates in the [roadmap](22-pre-release-engineering-roadmap.md).
