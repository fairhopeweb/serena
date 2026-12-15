# Serena development plan

Use the [DocC catalog](Sources/Serena/Serena.docc/Serena.md) for the current public API and
[architecture](ARCHITECTURE.md) for the source map.

## Before a stable release

Serena is pre-1.0. Use the main branch for development. Native dependency releases
pin static libraries independently of the framework version.

- Exercise native accessibility, input and lifecycle on real desktops. Verify frame times,
  GPU resource ownership and sustained memory use on supported hardware.
- Qualify the Windows main loop against the exact Swift runtime distributed with apps.
- Build generated projects, verify native artifacts and notices, and test packaged apps
  on machines without development tools before selecting a stable version.
- Run [cross-framework benchmarks](https://github.com/vercel-labs/serena-bench) separately
  from the in-package allocation and rendering checks.

## Architecture and repository boundaries

Keep the following checks independent so an app can use optional features
without adding them to every build:

- Keep `import Serena` limited to `SerenaCore`, `SerenaUI`, and `SerenaDesktop`. Check the
  [umbrella imports](Sources/Serena/Serena.swift) and build a consumer outside the root package.
- Build `SerenaUI` without the concrete host, SDL, or GPU implementations. Keep `SerenaTesting`
  independent of the inspector server and CLI orchestration in `SerenaCLIKit`. Build `serena-cli` without
  `SerenaTesting` or GPU backends.
- Audit platform-specific imports and strict memory safety at each native boundary. Exercise
  renderer fallback separately from hardware-dependent tests.
- Model timed transitions explicitly. Test cancellation, reentry, stale completions, and ownership
  transfer between `@AppActor` and `@RenderActor`.
- Build the [examples](Examples/Package.swift) as consumers. Keep the benchmark in the root package
  and test the [macro package](Macros/Package.swift) separately.
- Maintain public guides in DocC. Check example commands, product names, package formats, and links
  in `DocsVerificationTests` when changing any of them.

## Integration checks

Run from the repository root with Swift 6.4 or later. Review failing or skipped suites and record
which OS, traits, and adapter each run used.

```sh
swift format lint --strict --recursive Sources Tests Examples Plugins Macros Package.swift
swift build
swift test
SERENA_DISABLE_BUNDLED_DEPS=1 swift build --disable-default-traits --target SerenaUI
swift build --target SerenaTesting
swift build --package-path Examples
swift test --package-path Examples
swift test --package-path Macros
swift test --filter DocsVerificationTests
bash scripts/build-docs.sh --strict
swift format lint --strict --recursive Tools scripts research/22-bidi.swift
swift test --package-path Tools/Structure
swift run --package-path Tools/Structure check-structure "$PWD" --strict
swift test --package-path Tools/API
swift test --package-path Tools/Docs
bash scripts/check-api-fixture.sh
```

For source changes, compare exported API inventories with [the API tool](Tools/API) on one
host. The structure check requires an exact inventory of exceptions. After reducing a ceiling,
write `check-structure "$PWD" --inventory` to a temporary file, review it, and update
`scripts/structure-baseline.json`. CI rejects increases against the base revision.

On macOS or Linux, run `bash scripts/check-starters.sh` before shipping changes to `serena init`.
It creates temporary SwiftPM projects against this checkout, runs their generated tests, and
checks headless captures for the tooling templates. It builds and tests the slim counter
without launching its window.
This checks the local framework, not a published package or an installed CLI.

After `swift build --package-path Examples` on macOS or Linux, run
`bash scripts/check-scenes.sh <examples-bin-dir> [fresh-output-dir]` with the explicit `Examples`
binary directory (for example, from `swift build --package-path Examples --show-bin-path`). Pass
a non-existent directory as the optional second argument to keep the captured PNG and tree files;
omit it to delete them on exit. The script runs a headless semantic smoke check across all listed
scenes in the 10 example apps: valid `--list-scenes` catalogs, captures with `--settle`, PNG
framing (signature, nonzero `IHDR` dimensions, and `IEND`), non-empty visible trees, unique visible
`.id(...)` keys, and labeled visible interactive controls (warning on targets under 24 pt). It is
not a full visual oracle and does not inspect rendered pixels or layout appearance. The runnable
catalog always skips payload-only `WindowGroup(..., for:)` groups; a `NamedScene` preview is an
independent factory with synthetic data and does not exercise `openWindow` or the typed group.

On a host with a supported adapter (including Mesa Lavapipe on Linux), require the adapter in
GPU tests and profile a release build. Check the benchmark's `Adapter:` line for the backend it
used. Inspect the sample screenshot for layout, text, colors, and clipping:

```sh
# Linux uses the default WebGPU backend. On macOS, include both GPU backends for parity tests.
if [ "$(uname -s)" = Darwin ]; then
  SERENA_BUNDLED_WGPU=1 SERENA_REQUIRE_GPU=1 swift test --traits SerenaMetal,BundledWGPU,BundledSDL3,BundledAccessKit
else
  SERENA_REQUIRE_GPU=1 swift test
fi
swift run -c release serena-bench --samples 7 --check-alloc
swift run -c release serena-bench --gpu-profile --samples 30
swift run --package-path Examples serena-studio --scene diff-review --snap /tmp/studio.png --settle
```

On macOS with the Metal toolchain, run `swift run serena-metallib` and check the output against
[the Metal backend guide](Sources/Serena/Serena.docc/MetalAndGPUBackends.md). Review Linux and
macOS CI for the change and run Windows CI on demand for Windows-specific work.
