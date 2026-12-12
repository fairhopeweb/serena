# Doc 22: Static HarfBuzz validation

**The four-runner private proof passed.** [Run 49028628900](https://github.com/vercel-labs/serena)
at `b8b6c42` and [run 49031746487](https://github.com/vercel-labs/serena)
at `7054f39` verified HarfBuzz 15.2.0 on Apple silicon, AArch64 and x86-64 GNU/Linux, and x86-64
Windows. All four standalone programs matched seven runs by glyph ID, UTF-8 cluster, advance and
offset. All four Swift adapters passed seven tests with default traits disabled. Intel macOS
was not executed: this Mac can't run x86-64 code, and the Xcode 27 runner is arm64. Do not
infer support from another library's artifact manifest or substitute a host library. Public
distribution belongs to [Doc 23](23-going-public-and-self-hosted-binaries-plan.md).

## Reproduce the proof

From the repository root, use Bash, tar with xz support, `sha256sum` or `shasum`, and Swift 6.4
with `clang++` and `llvm-ar` (or Apple's `libtool` on macOS). Native builds use `otool` on macOS
and `readelf` on Linux. Only the fetch step needs authenticated `gh` and OpenSSL. In Actions,
give that step `GH_TOKEN`.

```bash
cache=$(mktemp -d)
bash scripts/harfbuzz/stage.sh --fetch-only "$cache"
bash scripts/harfbuzz/stage.sh "$cache" .serena-native
```

The first command after `mktemp` caches the source, Noto fonts, and their license. Copy the cache
and checkout to an offline host to run the last command. `--fetch` combines both steps. Every
run checks [the input hashes](../scripts/harfbuzz/inputs.sha256) before extraction. A corrupt
cache fails even with `--fetch`. Use a fresh output directory for each build. The script refuses
to overwrite `CHarfBuzzBin.artifactbundle` and only installs it after the proof passes.

To test Linux from another host, use a local `swift:6.4` image and a separate output directory:

```bash
bash scripts/harfbuzz/stage.sh --docker "$cache" "$cache/linux"
(cd "$cache/linux/CHarfBuzzBin.artifactbundle" && shasum -a 256 -c SHA256SUMS)
```

The host verifies and extracts the inputs. Docker runs the compiler, SwiftPM, and the executable
with `--network none --pull never --cpus=2`. It mounts only a temporary build directory. The
image used here had digest
`sha256:10df901a5bd38aaffcf9e321bf7370b7cba12dc1d7c4e878bc79f3b074b79ca7`.

The manual [shaping workflow](../.github/workflows/shaping.yml) shares the checked inputs as a
job artifact. To reproduce its Windows check, start an x64 Visual Studio developer shell with
Swift 6.4, `clang++`, `llvm-ar`, `dumpbin`, and Git for Windows on `PATH`. Download the input
artifact to `hb-cache` under `RUNNER_TEMP`. In PowerShell, run:

```powershell
$cache = Join-Path $env:RUNNER_TEMP 'hb-cache'
./scripts/harfbuzz/stage.ps1 -Cache $cache -Output .serena-native
$env:SERENA_BUNDLED_HARFBUZZ = '1'
$env:SERENA_HARFBUZZ_FONTS = $cache
swift build --disable-default-traits --target SerenaTextTests-test-runner
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
swift test --disable-default-traits --skip-build --test-product SerenaTextTests --filter HarfBuzzStatic
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
```

`-Fetch` lets the PowerShell wrapper populate the cache instead. It runs the same build and
comparison through Git Bash, using the MSVC ABI, DLL runtime, and `dumpbin /dependents`.
Record the job's archive checksum and size only after both the standalone and Serena tests pass.

## Link Serena locally

The root [manifest](../Package.swift) reads `SERENA_BUNDLED_HARFBUZZ=1` to include the local
SE-0482 binary target at `.serena-native/CHarfBuzzBin.artifactbundle`. This is a build-time
switch, independent of default traits. A normal build doesn't require the artifact. Setting the
switch doesn't change the default shaper: `TextSystem` uses Swift unless the app runs with
`SERENA_SHAPER=harfbuzz`. In the opted-in build, that request selects the static loader. In an
unstaged build, an explicit request can probe the host, which doesn't qualify as static proof.

```bash
SERENA_BUNDLED_HARFBUZZ=1 SERENA_HARFBUZZ_FONTS="$cache" \
  swift test --disable-default-traits --filter HarfBuzzStatic
env -u SERENA_BUNDLED_HARFBUZZ swift test --disable-default-traits --filter HarfBuzzStatic
```

[HarfBuzzStaticTests](../Tests/SerenaTextTests/Shaping/HarfBuzzStaticTests.swift) checks selection and,
when linked, the version, multilingual runs, logical cluster lengths, and variation coordinates.
The standalone proof has no external Swift packages. The root tests require Serena's usual
SwiftPM dependencies. Neither check resolves paragraph levels or reorders wrapped lines. See
[phase 55](22-pre-release-engineering-roadmap.md#55-text-shaping-and-input) for those tests.

## Inputs and redistribution

- [HarfBuzz 15.2.0](https://github.com/harfbuzz/harfbuzz/releases/tag/15.2.0): the 20,761,992-byte
  `harfbuzz-15.2.0.tar.xz` release asset has SHA-256
  `e2ec49090744383cdbe7df808c1cedaafba06a97be8dc4211fe546ba585f12cb`.
  Each bundle includes `COPYING` (Old MIT) and `src/ms-use/COPYING` (Microsoft MIT) as
  `licenses/HarfBuzz.txt` and `licenses/Microsoft-USE.txt`. Keep both notices with distributions.
- [Inter Regular](../Sources/CSerenaFonts/fonts/Inter-LICENSE.txt) from Serena and the hinted
  Noto Sans Arabic, Hebrew, and Devanagari Regular faces from [Noto][noto] use the SIL Open Font
  License 1.1. The cache includes `Noto-LICENSE`. No font is in the staged HarfBuzz bundle.

[noto]: https://github.com/notofonts/noto-fonts/tree/ffebf8c1ee449e544955a7e813c54f9b73848eac

## Measurements

The [build](../scripts/harfbuzz/build.sh) compiles upstream `src/harfbuzz.cc` with C++17,
`-Os`, `-fno-rtti`, `-fno-exceptions`, and `HB_NO_GETENV`. The hosted run used Clang 21 on
Linux and macOS, and Clang 19.1.5 with VS 2022 on Windows. Linux selects pthreads to
avoid the `std::mutex` dependency on `libstdc++`. `llvm-ar rcsD` writes a deterministic archive.
On a Mac without `llvm-ar`, the script uses `ZERO_AR_DATE=1 xcrun libtool -static -D`.
Each artifact advertises only its own Swift target triple. No musl variant is configured.

The [SwiftPM executable](../scripts/harfbuzz/Package.swift) imports the bundled C headers and
links the archive directly. [The probe](../scripts/harfbuzz/smoke.c) sets direction and language
`und`, guesses the script, and shapes `AVATAR 123`, `a` + U+0301, `سلام`, `بِ`, `אב`,
`कि`, and `क्षि`. In [the expected output](../scripts/harfbuzz/expected.txt), each name
precedes its units per em. Each glyph row gives `ID:UTF8Offset:xAdvance:yAdvance:xOffset:yOffset`
in HarfBuzz output order, with measurements in font units. The two glyphs of `क्षि` share
cluster zero and advance 971 units in total. The Arabic mark has offsets `(344, -211)`.

| Swift target | Archive bytes | Bundle bytes | Release proof bytes | Direct imports |
|---|---:|---:|---:|---|
| `arm64-apple-macosx` | 1,918,200 | 2,303,756 | 1,121,736 | `libSystem.B.dylib` |
| `aarch64-unknown-linux-gnu` | 3,403,100 | 3,788,677 | 1,353,024 | `libm.so.6`, `libc.so.6` |
| `x86_64-apple-macosx` | Not executed | | | |
| `x86_64-unknown-linux-gnu` | 3,219,860 | 3,605,434 | 1,187,448 | `libm.so.6`, `libc.so.6` |
| `x86_64-unknown-windows-msvc` | 3,431,466 | 3,817,047 | 1,158,656 | Kernel32, VCRuntime140, Windows CRT API sets |

For the hosted rows, add the archive byte count from the job log to the verified files in the
artifact plus `SHA256SUMS`. The workflow retains metadata and licenses, not libraries or headers.
The local header bytes matched all four manifests. The hosted Mac used Apple Swift 6.4.2, with
a 1,913,408-byte archive, 2,298,964-byte bundle and 1,070,376-byte proof. Its archive checksum
matches the Apple toolchain result below; its file-list checksum is
`b3952390b7e951248ef22f7a9373e3fd66cfff5fbaa917be904e73458d148004`.

Swift 6.4.3 ran on macOS 27.2.1 (SDK 27.2) and in the Linux container. Bundle sizes sum file
lengths including headers, module map, licenses, metadata, and `SHA256SUMS`. Proof sizes are
standalone executables, not estimates of Serena app growth. `otool -L` and `readelf -d` found
no dynamic HarfBuzz. A second local build in a fresh output directory produced a byte-identical
bundle on arm64 macOS and arm64 Linux (`diff -r`). The macOS proof executable varied by 16 bytes. A different
compiler, SDK, or archiver can change the archive bytes.

SHA-256 values, first for `libharfbuzz.a` (`harfbuzz.lib` on Windows), then for `SHA256SUMS`:

```text
arm64-apple-macosx
7e429e982246e50aa1d9e21c8e52bf59cff76e23896427f13f23eb4e29bd418b
e8e1ed875d8d3969609b495c21729bde04f810b7923cc50738c5e0b849680e70
aarch64-unknown-linux-gnu
ed75998069e0c399da34ee1e2be790fbc0707491c7282c0073a08dde3fadb1e5
3d7b023e6573981fe5cd754c549190698ed79d660a419bde6a2ac5e60c7cbfdf
x86_64-unknown-linux-gnu
e39e62eec3ae65e51e673b7e8b330f62de412b147f2d0694a0897cce387dc579
447198090b9ef4976a0094b53d1eeea9c09ff79ad4f8dc7811ee7be5c7a142a8
x86_64-unknown-windows-msvc
2c742c792aa32c3fc232662026df2a5b634bf2fec8ab536b5c35cb8bf08631e8
a9e0826524fda12110aa00db00835673c5f8ce01708d9d4e781fa36b5620ae22
```

To exercise both macOS tool fallbacks with Apple's Command Line Tools, run:

```bash
PATH=/usr/bin:/bin:/usr/sbin bash scripts/harfbuzz/stage.sh "$cache" "$cache/apple"
```

Apple Swift 6.4.2 passed all seven vectors using `shasum` and `libtool`. The 1,070,344-byte
proof imported only `libSystem.B.dylib`. The 1,913,408-byte archive had SHA-256
`4eb986e63a93b8dd4d805bfdab4fc081d5184a76ac72d1859147b6cca76408e5`.
