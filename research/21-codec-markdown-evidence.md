# Doc 21: Image and Markdown acceptance evidence

**Keep Serena's Swift codecs and Markdown subset.** Native defaults miss the proposed lossy
pixel limits. Fast sampling passes this corpus on one Mac. Swift Markdown preserves a link
that Studio must reject, and its tree needs a renderer for nested lists and tables. No
candidate is a package dependency. These probes extend the [image](21-native-library-trials.md)
and [Markdown](21-geometry-markdown-trials.md) trials on arm64 macOS 27.2, Swift 6.4.3.

## Exercise the app paths

Run from the checkout root. Neither suite requires the comparison libraries.

```zsh
swift test --scratch-path /tmp/serena-build-trials -j 2 --test-product SerenaImageTests
swift test --scratch-path /tmp/serena-build-trials -j 2 --test-product SerenaMarkdownTests
```

- `Image(encodedBytes:)`, `ImageFileCache`, and `PackageIconSynthesizer` call
  `ImageDecoder.decode`. `AsyncImage+Coalescer.swift` uses `ImageCache.decodeAsync`.
  [CodecTrialTests](../Tests/SerenaImageTests/CodecTrialTests.swift) compares that cache's
  standard backend with direct decoding, including rejection without caching. It doesn't run
  the file loader or package an icon.
- `StudioModel.activeMarkdownDocument` joins a prefix of `StudioFixtures.markdownChunks`
  with `\n`. The `.docs` branch in [StudioPanes.swift](../Examples/SerenaStudio/StudioPanes.swift)
  passes the whole string to `MarkdownView` each time. `handleMarkdownLink` records the URL
  and shows a toast. `StudioMarkdownBlocks.renderer` tries Mermaid diagrams and falls back
  to `CodeView`. `MarkdownParserAndViewTests` exercises link dispatch and a custom open-fence
  renderer in `SerenaAppHost`. `Phase41MarkdownMermaidTests` exercises diagram and code views.
  These are host tests, not a run of the Studio executable.

## Image gates and results

[CodecTrialFixtures.stills](../Tests/SerenaImageTests/CodecTrialFixtures.swift) fixes 18 inputs
(10,910 bytes concatenated in order, `ImageKey.lo` `5eea7257cfe9990c`). Compare each native
RGBA8 output to `ImageDecoder.decode` without target conversion. Require identical dimensions,
byte count, and every alpha byte. For lossless WebP require exact RGBA, including RGB under
zero alpha. Proposed **per-image** maximum / mean absolute channel errors on a 0–255 scale:
JPEG ≤2 / 0.05, lossy WebP ≤6 / 0.40. Average over all `4 × width × height` bytes, never
across files. These limits allow the measured rounding variation with fast chroma sampling;
they aren't permission to relax snapshot comparisons or accept an unreviewed outlier.

| Input | Default max / mean | Fast max / mean |
|---|---:|---:|
| 19×17 baseline grayscale | 0 / 0 | 0 / 0 |
| 19×17 baseline 4:4:4 | 2 / 0.01548 | 2 / 0.01548 |
| 19×17 baseline 4:2:2 | 6 / 1.77167 | 2 / 0.01238 |
| 19×17 baseline 4:2:0 | 8 / 2.18498 | 0 / 0 |
| 24×16 progressive, plain and three-part APP2 ICC | 9 / 2.58854 | 1 / 0.03125 |
| 16×16 VP8 quadrants, plain and VP8X ICCP + ALPH | 97 / 5.37012 | 0 / 0 |
| 20×18 VP8 complex | 15 / 3.37778 | 6 / 0.38264 |
| 12×8 VP8X VP8L with alpha | 0 / 0 | 0 / 0 |

Each baseline row covered restart intervals 0, 1, and 3 with identical results. Swift rejects
an out-of-sequence restart. Both native modes rejected the first-half and last-four-bytes-cut
versions of all 18 stills. With stop-on-warning, libjpeg-turbo also rejected all 14 JPEGs
missing only the two-byte EOI marker. Swift tests require these failures, including a COM
payload containing an apparent EOI. Check Display P3 conversion separately through
`ImageDecoder.decode(_:targetSize:targetColorSpace:)`, not in the raw native comparison.

For VP8X, reject duplicate headers, check the canvas and frame before decoding pixels, and
reject mismatches. Test both the 16,384 side limit and the 64,000,000 pixel limit without
allocating a large image. The animation fixture contains `ANIM` and two complete `ANMF` chunks.
`WebPAnimDecoderGetNext` produced frames at 100 and 200 ms. Reject the animation flag even with
a top-level VP8 or VP8L payload. Neither `decode` nor `decodeAnimated` may silently return a still.

## Studio prefix results

The timings use the two [Studio chunks](../Examples/SerenaStudio/StudioFixtures.swift) at
`0d295ad`, joined exactly as in Studio. The first prefix is 789 UTF-8 bytes and the full document
is 953. The finer replay uses prefixes of 32, 64, …, 928 bytes plus the complete ASCII document.
For delimiter stress, repeat `[a]((` 2,048 or 4,096 times and append `[ok](#x)`. Precompute all
strings. Parse each prefix afresh and accumulate top-level child counts to consume the results.

| Parser | Both Studio prefixes | 30 prefixes | 10,248 bytes | 20,488 bytes | Stripped bytes |
|---|---:|---:|---:|---:|---:|
| Fixture driver only | n/a | n/a | n/a | n/a | 52,792 |
| Serena `MarkdownParser.parse` | 24.5 | 241.1 | 61.8 | 121.1 | 90,896 |
| `cmark_parse_document`, flags 0 | 11.4 | 97.7 | 514.7 | 1,083.1 | 204,848 |
| Swift Markdown `Document(parsing:)` | 114.1 | 1,179.8 | 527.5 | 1,068.4 | 925,888 |

Times are median process CPU **microseconds per replay** (`CLOCK_PROCESS_CPUTIME_ID`), nine
batches after one warm-up batch. Divide each batch by 200, 25, 10, or 10 replays respectively.
These aren't frame times. The pair yields 25 flat Serena blocks versus 20 top-level children
for each tree. Direct cmark counts siblings and frees each document; no extensions or conversion
into Serena blocks. Swift Markdown includes its tree conversion and GFM extensions. No candidate
includes a Serena renderer, callbacks, or URL validation. Repeated full-prefix parsing costs the
sum of prefix lengths even if one parse is linear.

[MarkdownTrialTests](../Tests/SerenaMarkdownTests/MarkdownTrialTests.swift) pins incomplete links,
nested destinations, CRLF fences, rejected URLs, flat bullets, and literal pipe tables. Swift
Markdown's tree kept `[click](javascript:void(0))` as a link, an unfinished destination as text,
and an open Swift fence as code with a trailing newline. It returned nested list and table nodes.
Serena emits plain `click`, preserves the open code without adding a newline, and has no table
or nested-list blocks. Reconsider only with a concrete syntax requirement and a matching view
and accessibility model. Require safe preview at every prefix, including inner links after an
unmatched opening; validate URLs both in the adapter and in `MarkdownView.buildInlineRuns` for
caller-supplied blocks. Preserve keyboard and pointer activation, link values, and exact code
callbacks. Compare end-to-end prefix cost with the adapter enabled before adoption.

## Reproduce the comparison conditions

Use scratch copies of [libjpeg-turbo 2.1.5][jpeg], [libwebp 1.5.0][webp],
[swift-cmark][cmark], and [swift-markdown][md] at the linked commits. The following
commands assume sibling source directories `jpeg`, `webp`, `cmark`, and `swift-markdown`
under `$d`, outside the checkout. CMake 3.31.6 and SwiftPM built static objects on the host.

```zsh
cmake -S $d/jpeg -B $d/jb -DCMAKE_BUILD_TYPE=Release -DENABLE_SHARED=OFF
cmake --build $d/jb --target turbojpeg-static -j 2
cmake -S $d/webp -B $d/wb -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF
cmake --build $d/wb --target webpdecoder -j 2
cmake --build $d/wb --target webpdemux -j 2
swift build --package-path $d/cmark --scratch-path $d/cm-build -j 2 -c release --target cmark-gfm
SWIFTCI_USE_LOCAL_DEPS=1 swift build --package-path $d/swift-markdown \
  --scratch-path $d/build -j 2 -c release --target Markdown
```

| Scratch target | Cold build, s | Archive bytes | Stripped probe bytes |
|---|---:|---:|---:|
| C probe without a decoder | n/a | n/a | 33,704 |
| `turbojpeg-static` | 26.91 | 632,784 | 219,600 |
| `webpdecoder` | 14.65 | 333,832 | 233,696 |
| `cmark-gfm` | 8.52 | n/a | See prefix table |
| `Markdown` including cmark and extensions | 105.51 | n/a | See prefix table |

Each time is one wall-clock observation with an empty target build directory and concurrent
host load. Exclude downloads, extraction, CMake configuration (23.30 and 27.43 s respectively),
probe compilation, and linking the executable. Use SwiftPM's reported build times for the Swift
packages. The Markdown package built in Swift 5 mode with Sendable warnings. Don't subtract
these runs to estimate marginal app build time. No cold Studio build or packaged size claim.

For the scratch codec driver, compile the five Swift inputs `CodecTrialFixtures`,
`Phase40TestFixtures`, `Phase40TestBuilders`, `TestJPEGEncoder`, and `TestWebPEncoder` alongside
`main.swift` against the Debug `SerenaImage` target. Write each `bytes` array and its
`try ImageDecoder.decode(bytes).bytes` reference to separate files. Feed one encoded file per C
process, limiting inputs to 8 KiB and outputs to 32×32. Link with `clang -Os -Wl,-dead_strip`
and the corresponding archive. Require successful header reads, then:

- Call `tjDecompress2` with `TJPF_RGBA`, stride `4 * width`, `TJFLAG_STOPONWARNING`, and
  optionally `TJFLAG_FASTUPSAMPLE`.
- Check `WebPGetFeatures` and reject `has_animation` before `WebPDecode`. Use `MODE_RGBA`,
  external storage, stride `4 * width`, and `no_fancy_upsampling` set to 0 or 1. Verify animation
  separately with `webpdemux`.

For the prefix driver, compile the two `MarkdownParser*.swift` files with an optimized
`SerenaCore` module containing `String+ASCII.swift` only. Compile alternative drivers against
`cmark-gfm.o` alone or the `Markdown` target's complete Release object set. Use
`swiftc -j 2 -O -whole-module-optimization -Xlinker -dead_strip` and `strip` followed by `wc -c`
for all executable sizes. The bare Swift driver consumed UTF-8 counts instead of parsing.
The drivers were temporary. The pinned inputs and app-side assertions live in the checkout.

**Before changing defaults**, require owner-approved pixel limits, maintained source and notice
pins, verified static artifacts on every shipped architecture, audited typed lifetimes, stride
and internal allocation bounds, and regression tests against those exact binaries. Measure
cold builds, disabled-feature downloads, stripped and packaged slim and tooling apps, decode
latency, and peak allocations with and without each adapter. This run covers none of Windows,
musl, x86-64, shipping binary contents, or native production integration.

[jpeg]: https://github.com/libjpeg-turbo/libjpeg-turbo/tree/3b19db4e6e7493a748369974819b4c5fa84c7614
[webp]: https://github.com/webmproject/libwebp/tree/a4d7a715337ded4451fec90ff8ce79728e04126c
[cmark]: https://github.com/swiftlang/swift-cmark/tree/437611671145d47e6d9679761b8a5987766f4ae5
[md]: https://github.com/swiftlang/swift-markdown/tree/ea1d88be47afe8a731b3971d7b3fb7a3a6db1a5a
