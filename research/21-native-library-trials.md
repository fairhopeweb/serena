# Doc 21: Native text and image trials

**Decision:** Keep the Swift JPEG and WebP decoders. The [expanded image corpus](21-codec-markdown-evidence.md)
quantifies the effect of chroma sampling, sets per-image acceptance criteria, and exercises
truncation and animation rejection. A WebP sampling option alone changed the maximum difference
from 97 to 0 on one image. These trials don't justify a production codec dependency.

The baseline experiments below separate shaping from paragraph ordering. HarfBuzz changed
Devanagari glyphs and advances, but both shapers reversed digits in mixed Hebrew text. Test
these contracts independently. Doc 22 records the [pinned shaping adapter](22-static-shaping.md),
[desktop artifacts](22-harfbuzz.md), and [Unicode ordering and caret rules](22-bidi.md).

These are isolated measurements for [Doc 21](21-portability-and-concurrency-audit.md) at `91ce0bf`.
No package, dependency, or runtime changes. The Linux probes ran on arm64 Ubuntu 26.04.1 in the
`swift:6.4` image `10df901a5bd3` (Swift 6.4.3, Clang 21). ICU ran on arm64 macOS 27.2.

## Distribution and maintenance costs

The local, ignored `Package.resolved` selects `serena-deps` 0.1.2 and `serena-wgpu-deps` 0.1.1.
Their manifests expose checksummed SDL3, AccessKit, and WGPU binaries, **none of these candidates**.
The cached SDL3 bundle shows the SwiftPM path: schema 1.2 `staticLibrary` variants with headers and
module maps for arm64 and x86-64 macOS, aarch64 and x86-64 GNU/Linux, and x86-64 Windows MSVC.
Those five archives total 19,994,128 bytes uncompressed. That bundle has no musl variant.
Serena's HarfBuzz dynamic loader has Darwin and
Linux paths but no default Windows path (`HarfBuzzBridge.swift:197–209`).

| Linux probe | Archive bytes | Stripped ELF bytes | Delta vs empty |
|---|---:|---:|---:|
| Empty C main | 0 | 67,856 | 0 |
| HarfBuzz 12.3.2 | 2,807,712 | 791,024 | +723,168 |
| FriBidi 1.0.16 | 146,272 | 133,696 | +65,840 |
| libjpeg-turbo 2.1.5 (`libturbojpeg.a`) | 653,780 | 461,896 | +394,040 |
| libwebp 1.5.0 (`libwebpdecoder.a`) | 444,264 | 199,528 | +131,672 |

The deltas include probe code and ELF padding. They aren't Serena binary growth, download size,
or memory use. `readelf -d` showed no shared candidate library in these probes. Static HarfBuzz
still linked `libstdc++.so.6`, `libm.so.6`, and `libc.so.6`. The packaged dynamic HarfBuzz also
needed FreeType, GLib, and Graphite2. Compiling the upstream amalgamation took 13.855 s wall time
once, excluding extraction, archiving, and linking. No app cold-build or throughput claim.

`wc -l` counted 3,564 lines in `OpenType*.swift` plus `ArabicShaping.swift`, 561 in
`HarfBuzzBridge*.swift`, 1,488 in `JPEGDecoder*.swift`, and 2,760 in `WebPDecoder*.swift`.
These are maintenance surfaces, not deletion estimates. Keep font discovery, outlines, layout,
image bounds, color conversion, and deterministic snapshot encoding outside the native calls.

## Shaping and BiDi

The same scratch executable ran with `SERENA_SHAPER` unset and set to `harfbuzz`.
`TextSystem.defaultShaperBackend()` reported `PureSwift` and `HarfBuzz`, respectively.
`HarfBuzzDynamicLoader` found `libharfbuzz.so.0` 12.3.2 and `canShape` was true for each face.
A typed C probe called `hb_buffer_add_utf8`, set direction, guessed segment properties, and called
`hb_shape` with default features. It restored logical order for RTL like `ShaperBackend.swift:158`.
All six static and dynamic HarfBuzz runs agreed on glyph IDs, clusters, and rounded total advances.

At size 20, `glyph:offset+length` uses UTF-8 bytes from the Serena backend. The static probe checked
IDs and offsets, not derived lengths. Fonts were bundled Inter Regular and Noto Sans Regular
for Arabic, Devanagari, and Hebrew from Ubuntu `fonts-noto-core=20201225-2build1`.

| Text | Bytes | Swift | HarfBuzz | Advance, Swift / HB |
|---|---:|---|---|---|
| `AVATAR 123` | 10 | 10 glyphs | Same IDs and clusters | 113.15 / 113.15 |
| `a` + U+0301 | 3 | `508:0+3` | Same | 11.23 / 11.23 |
| `سلام` | 8 | `1077:0+2 705:2+4 769:6+2` | Same | 37.34 / 37.34 |
| `אב` | 4 | `3:0+2 12:2+2` | Same | 24.08 / 24.08 |
| `कि` | 6 | `25:0+3 67:3+3` | `607:0+6 25:0+0` | 20.42 / 20.42 |
| `क्षि` | 12 | `25:0+3 81:3+3 59:6+3 67:9+3` | `610:0+12 179:0+0` | 31.98 / 19.42 |

For BiDi, `TextSystem.layout` used a registered Hebrew fallback, automatic base direction, and no
wrap. Compare its first line's visual cluster offsets with `fribidi_log2vis` and ICU 79.1
`ubidi_setPara` / `ubidi_getVisualMap`, mapped back to UTF-8. All scalars here fit one UTF-16 unit.
The second input wraps `אב 12` in RLI (U+2067) and PDI (U+2069); maps include controls.

| Input | Serena, either backend | FriBidi and ICU |
|---|---|---|
| `A אב 12 B` (11 bytes) | `0 1 9 8 7 6 4 2 10` | `0 1 7 8 6 4 2 9 10` |
| With isolate (17 bytes) | `0 1 2 15 12 11 10 9 7 5 16` | `0 1 2 10 11 9 7 5 12 15 16` |

`TextShaper.swift:329–347` carries the last strong direction through ASCII digits.
`TextLayoutEngine+Finalize.swift:152–181` reverses the RTL group. FriBidi instead assigned level 2
to both digits. Use paragraph levels and per-wrapped-line reordering, not a shaper switch.
Check Unicode BiDi vectors, line boundaries, cluster caret stops, hit testing, and pinned snapshots.
FriBidi is an oracle here, not a redistribution choice (Ubuntu lists LGPL-2.1+). Evaluate SheenBidi
or ICU4X separately. Neither was run. ICU4C isn't ICU4X: on macOS the stripped `-dead_strip` ICU4C
static probe was 133,560 bytes vs 33,976 dynamic. `otool -L` showed only libc++ and libSystem in
the static probe. That result doesn't price Unicode data for other APIs.

## Image comparisons

`ImageDecoder.decode` routes both formats through `ImageTypes.swift:133–162` for callers including
`ImageFileCache` and `PackageIconSynthesizer`. The reference is Serena's decoded RGBA8, not the
uncompressed photograph. Each cell is maximum / mean absolute difference over all RGBA channels
on a 0–255 scale. Fast means `TJFLAG_FASTUPSAMPLE` or `no_fancy_upsampling = 1`.

| Input | Encoded bytes | Dimensions | Default | Fast |
|---|---:|---|---|---|
| `progressive10ScanJPEG` | 1,106 | 24×16 | 9 / 2.5885 | 1 / 0.0312 |
| `vp8QuadrantsWebP` | 108 | 16×16 | 97 / 5.3701 | 0 / 0 |
| `vp8Complex20x18WebP` | 418 | 20×18 | 15 / 3.3778 | 6 / 0.3826 |
| VP8X with lossless VP8L and alpha | 508 | 12×8 | 0 / 0 | 0 / 0 |

The first three are `Tests/SerenaImageTests/Phase40TestFixtures.swift` arrays. The fourth used
`TestWebPEncoder.encodeLossless` with `includeVP8X: true` and RGBA `(8x, 19y, 200, 2(x+12y))`.
It round-tripped exactly. Alpha matched throughout. Both Swift and native default sampling rejected
all eight truncated inputs (first half only and last four bytes removed for each fixture).

The C harness checked headers and restricted output to 32×32. `tjDecompress2` used `TJPF_RGBA`
and `TJFLAG_STOPONWARNING`. `WebPDecode` used `MODE_RGBA` and external storage.
A production adapter must check the `WebPGetFeatures` animation flag
before decoding, preserve the unsupported-animation policy, enforce 16,384 per side and 64 million
pixels before allocation, check strides and internal memory limits, and keep ICC conversion.
Still untested: baseline/subsampling and restart matrices, valid animations, VP8X ALPH, ICC,
large or malformed headers, and pinned cross-platform pixel tolerances.

## Commands and adoption gates

The scratch tree used `git archive 91ce0bf`, the local lockfile, and copies of cached SwiftPM
checkouts, repositories, workspace state, and artifacts. Both built offline in `/work/serena`
(exit 0, SwiftPM reported 16.35 s and 4.71 s). These commands used temporary harnesses
`Trial.swift`, `Native.c`, and `Check.c`, not repository test targets.

```bash
for t in SerenaText SerenaImage; do
  swift build -j 4 --scratch-path /work/b --force-resolved-versions \
    --disable-default-traits --target "$t"
done
cd /work
P=b/out/Products/Debug-linux-aarch64; S=b/checkouts/swift-system/Sources
swiftc -swift-version 6 -strict-memory-safety -warnings-as-errors -package-name serena \
  -I "$P" -I serena/Sources/CSerenaAlloc/include -I serena/Sources/CSerenaFonts/include \
  -I "$S/CSystem/include" -I "$S/CSystemStatFS" Trial.swift \
  serena/Tests/SerenaImageTests/{Phase40TestFixtures,TestWebPEncoder}.swift "$P"/*.o -o trial
L=/tmp/n/usr/lib/aarch64-linux-gnu; I=/tmp/n/usr/include; H=/work/harfbuzz-12.3.2/src
export LD_LIBRARY_PATH=$L
./trial
SERENA_SHAPER=harfbuzz ./trial
clang++ -std=c++17 -Os -fno-exceptions -fno-rtti -ffunction-sections -fdata-sections \
  -c "$H/harfbuzz.cc" -o /tmp/hb.o
ar rcs libhb.a /tmp/hb.o
flags=(-Os -ffunction-sections -fdata-sections -Wl,--gc-sections -s)
clang "${flags[@]}" Native.c -o empty
clang "${flags[@]}" -DHB -I"$H" Native.c libhb.a -lm -lstdc++ -o hbtest
clang "${flags[@]}" -DBIDI -I"$I/fribidi" Native.c "$L/libfribidi.a" -o bidi
clang "${flags[@]}" -DJPEG -I"$I" Native.c "$L/libturbojpeg.a" -lm -o jpegtest
clang "${flags[@]}" -DWEBP -I"$I" Native.c "$L/libwebpdecoder.a" -lm -o webptest
./hbtest; ./bidi; ./jpegtest; ./webptest
```

The macOS check used the same two BiDi strings and installed ICU4C:

```zsh
icu=/opt/homebrew/opt/icu4c
clang -Os -I$icu/include Check.c -L$icu/lib -licuuc -o icucheck
clang -Os -I$icu/include Check.c $icu/lib/libicu{uc,data}.a -lc++ -Wl,-dead_strip -o icustatic
./icucheck; ./icustatic
strip icustatic icucheck; wc -c icustatic icucheck; otool -L icustatic icucheck
```

Final compiles and runs exited 0. Ubuntu `apt-get download` and `dpkg-deb -x` supplied the scratch
files: `libharfbuzz0b=12.3.2-2`, `libfribidi-dev=1.0.16-5`, `libturbojpeg0-dev=1:2.1.5-4ubuntu4`,
and `libwebp-dev=1.5.0-0.1build1`. Ubuntu's `libharfbuzz-dev` had no `.a`.
`apt-get source --download-only harfbuzz=12.3.2-2` supplied `harfbuzz_12.3.2.orig.tar.xz`, SHA-256
`6f6db164359a2da5a84ef826615b448b33e6306067ad829d85d5b0bf936f1bb8`. Host `tar` extracted it
because the container lacked `xz`. No system package installation or production dependency.

Before changing defaults, require pinned sources, notices and update ownership, checksummed desktop
variants, audited C lifetimes behind typed Swift leaves, and tests of shipped binaries including
Windows. Measure slim and tooling app size, cold builds, disabled-trait downloads, latency, and
allocations. The scratch tests did not link static candidates into Serena or exercise Windows,
musl, x86-64, or a shipped application. Avoid maintaining two full shaping engines by default.
