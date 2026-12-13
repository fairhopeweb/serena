# Phase 55: Static shaping in SerenaText

**The private build selects a pinned HarfBuzz 15.2.0 only on request.** A staged artifact alone
never changes the default shaper. Test the linked Swift adapter separately from the
[standalone artifact proof](22-harfbuzz.md), which records build inputs, licenses, supported
triples, and checksums. Neither a successful C probe nor a host installation verifies the adapter.

## Run the adapter tests

From the repository root, [stage the local artifact](22-harfbuzz.md#reproduce-the-proof) using
the verified input cache. Keep the cache directory in `cache` for the Noto test faces. Run:

```bash
export SERENA_BUNDLED_HARFBUZZ=1 SERENA_HARFBUZZ_FONTS="$cache"
args=(--disable-default-traits)
if [[ $(uname -s) != Darwin ]]; then
  swift build "${args[@]}" --target SerenaTextTests-test-runner
  args+=(--skip-build)
fi
swift test "${args[@]}" --test-product SerenaTextTests --filter HarfBuzzStatic
```

Run the Windows commands in Git Bash from a Visual Studio developer shell. On Linux, selecting
only the test product builds a `.so` without a runner. Build the runner **target** explicitly.
Require seven passing tests in two suites; a zero-test run doesn't exercise the adapter.

`SERENA_BUNDLED_HARFBUZZ=1` adds the local SwiftPM binary target independently of the default
traits. A missing target variant or inaccessible `CHarfBuzzBin` module fails the build. The tests
require the pinned version and fonts. See the [input hashes](../scripts/harfbuzz/inputs.sha256)
for the exact Inter and Noto files. No system font lookup participates in these fixtures.

At runtime, [TextSystem](../Sources/SerenaText/System/TextSystem.swift) selects the Swift backend unless
`SERENA_SHAPER=harfbuzz`. With the build switch enabled, that request selects the static driver.
If shaping fails, the Swift backend handles the run without probing the host. Without the build
switch, the same explicit request can use a dynamically loaded library and falls back to Swift if
none is available. The tests inject the runtime setting into the production selection function.

## Linked results

All seven adapter tests passed on the [four hosted targets](22-harfbuzz.md#measurements) with
default traits disabled. The [workflow](../.github/workflows/shaping.yml) also requires the
standalone proof and checks the test summary for missing suites. On `arm64-apple-macosx` with
Swift 6.4.3, `nm` showed local definitions of `_hb_shape_full` and `_hb_version_string` in
`SerenaTextTests`. `otool -L` listed no shared HarfBuzz dependency. On that Mac, with
`SERENA_BUNDLED_HARFBUZZ` unset and default traits disabled, the selection, fallback and dynamic
loader tests also passed.

The synthetic variable face has a `wght` axis and a glyph with a 50-unit phantom point shift.
The same glyph advanced 600 units at weight 400, 550 at 900, and 600 on a second request for
400. The driver cached two fonts and reused the first one. HarfBuzz validates the complete
32-byte `maxp` version 1.0 table, including its 13 fields after the glyph count.

## What crosses the C boundary

[HarfBuzzStaticLoader](../Sources/SerenaText/Shaping/HarfBuzzBridge+Static.swift) accepts a borrowed
font span and copies its bytes into an owned HarfBuzz blob. The font retains its face, which
retains the blob. The cache keys the immutable font by identity or content, byte count, face
index, and variation coordinates. Each call retains its font through the shape operation, even
if a concurrent insert evicts it. Each buffer belongs to one call.

The driver sets an explicit UTF-8 length, direction, and language `und`, then asks HarfBuzz to
infer the script. The C module supplies `hb_variation_t`, `hb_glyph_info_t`, and
`hb_glyph_position_t`. The adapter checks the record counts and copies glyph and position fields
into Swift values before destroying the buffer. The
[FFI spike](../Tests/SerenaTextTests/Shaping/HarfBuzzStaticFFISpikeTests.swift)
checks embedded NULs, signed offsets, lifetime across eviction, invalid faces, and concurrency.

## Face lifetime during layout

The optimized Linux x86-64 [endurance build](https://github.com/vercel-labs/serena)
at `7841980` crashed during the first label measurement, before warm-up. The trace reached a
format 4 segment count during primary face lookup. All four embedded fonts contain a Unicode
format 12 table, which the [parser](../Sources/SerenaText/FontFormats/SFNTParserTables.swift)
prefers. The trace doesn't establish a malformed font, an ownership defect or a compiler bug.
This path uses the default Swift shaper, independently of the static HarfBuzz proof.

An [immutable face](../Sources/SerenaText/FontFormats/SFNTFontFace.swift) owns its parsed tables
and raw storage. Resolution and fallback pass a reference, not the table aggregate. Swift checks
`Sendable` conformance. A variable instance owns its coordinates; cache keys use the resolved
face ID, not object identity. Glyph decoding borrows bytes from a local array binding for the
entire call. The [tests](../Tests/SerenaTextTests/FontFormats/SFNTFontFaceTests.swift) measure
`Browse` on a fresh text system, assert exact Inter glyphs, cross to a bundled fallback and back,
and resolve synthetic format 4 and 12 faces after their input spans expire. The optimized arm64
macOS text run passed (152 discovered tests in 26 suites). At `39840f9`, the optimized
Linux x86-64 `SerenaSpikeTests` product passed the [full release soak](22-endurance.md#hosted-release-runs)
on Lavapipe. The run included first measurement and 705 measured cycles; it didn't need a
change to the cmap parser, an optimization exclusion or a debug fallback.

## Glyph fixtures

The table uses `ID:UTF8Offset+advance` in HarfBuzz output order. Advances are font units. Inter
uses 2,048 units per em and the Noto faces use 1,000. The
[adapter tests](../Tests/SerenaTextTests/Shaping/HarfBuzzStaticTests.swift)
also check the backend's logical cluster order and UTF-8 lengths at size 20.

| Text | Face | Glyphs |
|---|---|---|
| `a` + U+0301 | Inter Regular | `508:0+1150` |
| `q` + U+0301 | Inter Regular | `849:0+1254 1770:0+0` |
| `سلام` | Noto Sans Arabic | `770:6+484 705:2+599 1083:0+784` |
| `سَلَام` | Noto Sans Arabic | `770:10+484 292:4+0 705:4+599 292:0+0 1083:0+784` |
| `אב` | Noto Sans Hebrew | `12:2+572 3:0+632` |
| `कि` | Noto Sans Devanagari | `607:0+259 25:0+762` |
| `क्षि` | Noto Sans Devanagari | `610:0+259 179:0+712` |

The two Arabic marks have offsets `(260, 256)` and `(266, -126)` in output order. The acute
on `q` has offset `(-878, 0)`. Both Devanagari syllables start with the pre-base vowel sign in
glyph order. `क्षि` maps 12 UTF-8 bytes to one cluster and advances 971 units, or
19.42 at size 20. The shaper does not resolve paragraph levels or reorder wrapped lines. See the
[bidirectional layout work](22-pre-release-engineering-roadmap.md#55-text-shaping-and-input).
