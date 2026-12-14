# Serena development plan

Use the [DocC catalog](Sources/Serena/Serena.docc/Serena.md) for the current public API and
[architecture](ARCHITECTURE.md) for the source map.

## Release order

1. Complete the [pre-release engineering roadmap](research/22-pre-release-engineering-roadmap.md)
   while Serena is private. All twelve phases (50–61) are required. Start with native accessibility,
   cached subtree correctness, GPU resource ownership, and code hygiene. Record evidence for each
   phase before moving to the [release review](research/22-pre-release-engineering-roadmap.md#release-review).
2. After sign-off, follow the [public launch runbook](research/23-going-public-and-self-hosted-binaries-plan.md).
   Repository visibility, version selection, binary hosting, and publication belong to that plan.
3. Evaluate [state-preserving Swift hot reload](research/24-live-swift-hot-reloading-plan.md)
   after the first public release.

## Architecture and repository boundaries

Follow the [architecture audit](research/20-architecture-cleanup-simplification-and-swift-native-audit.md)
when changing package boundaries. Keep these checks independent so an app can use optional features
without adding them to every build:

- Keep `import Serena` limited to `SerenaCore`, `SerenaUI`, and `SerenaDesktop`. Check the
  [umbrella imports](Sources/Serena/Serena.swift) and build a consumer outside the root package.
- Build `SerenaUI` without the concrete host, SDL, or GPU implementations. Keep `SerenaTesting`
  independent of the inspector server and CLI orchestration in `SerenaCLIKit`. Build `serena-cli` without
  `SerenaTesting` or GPU backends. See the [portability and concurrency audit](research/21-portability-and-concurrency-audit.md).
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
swift build --disable-default-traits --target SerenaUI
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

For source changes, compare [exported API inventories](research/22-public-api.md) on one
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
  SERENA_REQUIRE_GPU=1 swift test --traits SerenaMetal,BundledWGPU,BundledSDL3,BundledAccessKit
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

## Design work by area

Use the [research index](research/README.md) for the full set of designs and measured experiments.
These are the main references for planning a change:

| Area | Design references |
| --- | --- |
| Execution and rendering | [Actors and executors](research/02-concurrency-actors-and-executors.md), [GPU and C interop](research/03-gpu-rendering-and-c-interop.md), [Metal profiling](research/09-metal-backend-profile.md) |
| Declarative UI | [App and scene](research/11-declarative-app-and-scene-entrypoint-plan.md), [primitives](research/12-swiftui-api-parity-and-primitives-plan.md), [lifecycle and native surfaces](research/19-app-glue-lifecycle-native-surfaces-and-entry-macro-plan.md) |
| Visual fidelity | [Fonts and symbols](research/14-system-fonts-and-vector-symbols-plan.md), [layout](research/15-layout-engine-and-desktop-app-fidelity-audit.md), [motion](research/16-animation-motion-and-expressive-ui-audit.md) |
| Performance | [Benchmark methodology](research/13-cross-framework-benchmark-plan.md), [gap analysis](research/17-comprehensive-gap-audit-vs-rune.md) |
| Developer experience | [Packaging and agent workflows](research/18-production-packaging-docs-and-agent-readiness-plan.md), [distribution planning](research/23-going-public-and-self-hosted-binaries-plan.md), [hot reload proposal](research/24-live-swift-hot-reloading-plan.md) |
